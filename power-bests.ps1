# 30-day power bests (5 s, 30 s, 1 min, 5 min, 20 min).
# The history comes from the ride files the game saves on this PC (Documents\TPVirtual\...\FITFiles): they are only
# read here, never sent anywhere. A small summary per ride is kept in power-bests.txt next to the widget.
Add-Type -ReferencedAssemblies ([Windows.FrameworkElement].Assembly.Location), ([Windows.UIElement].Assembly.Location), ([Windows.Threading.Dispatcher].Assembly.Location), 'System.Xaml' @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;

public static class TpvFit {
    public static readonly int[] Windows = { 5, 30, 60, 300, 1200 };

    // One power value per second (0 where there is none), from the "record" messages of a FIT file.
    public static int[] ReadPowerSeconds(string path) {
        byte[] b = File.ReadAllBytes(path);
        if (b.Length < 14 || b[8] != '.' || b[9] != 'F' || b[10] != 'I' || b[11] != 'T') return new int[0];
        int headerSize = b[0];
        long dataSize = BitConverter.ToUInt32(b, 4);
        long end = Math.Min(b.Length, headerSize + dataSize);
        var defs = new Dictionary<int, int[][]>();   // local type -> fields {num, size}; [0] = {global, bigEndian, devBytes}
        var times = new List<long>(); var powers = new List<int>();
        long lastTime = 0;
        int p = headerSize;
        while (p < end) {
            int h = b[p++];
            if ((h & 0x80) != 0) {
                int local = (h >> 5) & 3, offset = h & 0x1F;
                long t = (lastTime & ~0x1FL) + offset;
                if (offset < (lastTime & 0x1F)) t += 0x20;
                lastTime = t;
                if (!defs.ContainsKey(local)) return Seconds(times, powers);
                p = ReadData(b, p, defs[local], ref lastTime, times, powers, true);
            } else if ((h & 0x40) != 0) {
                int local = h & 0x0F; bool dev = (h & 0x20) != 0;
                if (p + 5 > end) break;
                bool big = b[p + 1] == 1;
                int global = big ? (b[p + 2] << 8 | b[p + 3]) : (b[p + 3] << 8 | b[p + 2]);
                int n = b[p + 4]; p += 5;
                var def = new int[n + 1][];
                for (int i = 0; i < n; i++) { def[i + 1] = new[] { (int)b[p], (int)b[p + 1] }; p += 3; }
                int devBytes = 0;
                if (dev) { int m = b[p++]; for (int i = 0; i < m; i++) { devBytes += b[p + 1]; p += 3; } }
                def[0] = new[] { global, big ? 1 : 0, devBytes };
                defs[local] = def;
            } else {
                int local = h & 0x0F;
                if (!defs.ContainsKey(local)) break;
                p = ReadData(b, p, defs[local], ref lastTime, times, powers, false);
            }
            if (p < 0) break;
        }
        return Seconds(times, powers);
    }

    static long Read(byte[] b, int p, int size, bool big) {
        long v = 0;
        for (int i = 0; i < size && i < 8; i++) v |= (long)b[p + (big ? size - 1 - i : i)] << (8 * i);
        return v;
    }

    static int ReadData(byte[] b, int p, int[][] def, ref long lastTime, List<long> times, List<int> powers, bool compressed) {
        int global = def[0][0]; bool big = def[0][1] == 1;
        long time = compressed ? lastTime : -1; int power = -1;
        for (int i = 1; i < def.Length; i++) {
            int num = def[i][0], size = def[i][1];
            if (p + size > b.Length) return -1;
            if (num == 253 && size == 4) { time = Read(b, p, 4, big); lastTime = time; }
            else if (global == 20 && num == 7 && size == 2) { long v = Read(b, p, 2, big); if (v != 0xFFFF) power = (int)v; }
            p += size;
        }
        p += def[0][2];
        if (global == 20 && time >= 0) { times.Add(time); powers.Add(power); }
        return p;
    }

    static int[] Seconds(List<long> times, List<int> powers) {
        if (times.Count == 0) return new int[0];
        long first = times[0], last = times[times.Count - 1];
        if (last < first || last - first > 12 * 3600) last = first + Math.Min(12 * 3600, Math.Max(0, last - first));
        int[] s = new int[(int)(last - first) + 1];
        for (int i = 0; i < times.Count; i++) {
            long k = times[i] - first;
            if (k < 0 || k >= s.Length) continue;
            int v = powers[i];
            if (v > 0 && v <= 2500) s[k] = Math.Max(s[k], v);
        }
        return s;
    }

    // Best average power over each window, in watts (0 when the ride is shorter).
    public static double[] Bests(int[] seconds) {
        double[] best = new double[Windows.Length];
        long[] sum = new long[seconds.Length + 1];
        for (int i = 0; i < seconds.Length; i++) sum[i + 1] = sum[i] + seconds[i];
        for (int w = 0; w < Windows.Length; w++) {
            int n = Windows[w];
            for (int i = n; i <= seconds.Length; i++) best[w] = Math.Max(best[w], (sum[i] - sum[i - n]) / (double)n);
        }
        return best;
    }
}

// The 30-day bests from the ride files, worked out in the background.
public sealed class TpvBests {
    public double[] Best = new double[5];
    public DateTime[] BestDate = new DateTime[5];
    public int Rides;
    // Each ride of the 30 days: file name and its bests.
    public List<KeyValuePair<string, double[]>> Files = new List<KeyValuePair<string, double[]>>();
    public volatile bool Done;
    public volatile bool Running;
    public string Error;

    public static DateTime RideDate(FileInfo f) {
        // Name: <id>_yyyyMMdd_HHmmss_...fit, in UTC.
        string[] parts = Path.GetFileNameWithoutExtension(f.Name).Split('_');
        DateTime d;
        if (parts.Length >= 3 && DateTime.TryParseExact(parts[1] + parts[2], "yyyyMMddHHmmss", CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out d)) return d;
        return f.LastWriteTime;
    }

    public void Start(string documents, string cachePath, int days) {
        if (Running) return;
        Running = true;
        new Thread(() => { try { Scan(documents, cachePath, days); } catch (Exception e) { Error = e.Message; } finally { Running = false; Done = true; } }) { IsBackground = true, Priority = ThreadPriority.BelowNormal, Name = "TPV bests" }.Start();
    }

    void Scan(string documents, string cachePath, int days) {
        CultureInfo inv = CultureInfo.InvariantCulture;
        var cache = new Dictionary<string, string[]>();
        if (File.Exists(cachePath)) {
            foreach (string line in File.ReadAllLines(cachePath)) {
                string[] f = line.Split('|');
                if (f.Length == 8) cache[f[0]] = f;
            }
        }
        DateTime from = DateTime.Now.AddDays(-days);
        var files = new List<FileInfo>();
        string root = Path.Combine(documents, "TPVirtual");
        if (Directory.Exists(root)) {
            foreach (string dir in Directory.GetDirectories(root)) {
                string fit = Path.Combine(dir, "FITFiles");
                if (Directory.Exists(fit)) files.AddRange(new DirectoryInfo(fit).GetFiles("*.fit"));
            }
        }
        double[] best = new double[5]; DateTime[] when = new DateTime[5];
        var lines = new List<string>();
        int rides = 0;
        var perFile = new List<KeyValuePair<string, double[]>>();
        foreach (FileInfo f in files) {
            DateTime date = RideDate(f);
            if (date < from) continue;
            double[] b;
            string[] c;
            if (cache.TryGetValue(f.Name, out c) && c[1] == f.Length.ToString(inv)) {
                b = new double[5];
                for (int i = 0; i < 5; i++) b[i] = double.Parse(c[3 + i], inv);
            } else {
                try { b = TpvFit.Bests(TpvFit.ReadPowerSeconds(f.FullName)).Select(v => Math.Round(v, 1)).ToArray(); } catch { continue; }
                Thread.Sleep(5);
            }
            lines.Add(f.Name + "|" + f.Length.ToString(inv) + "|" + date.ToString("yyyy-MM-dd HH:mm", inv) + "|" + string.Join("|", b.Select(v => Math.Round(v, 1).ToString(inv))));
            if (b[0] > 0) rides++;
            perFile.Add(new KeyValuePair<string, double[]>(f.Name, b));
            for (int i = 0; i < 5; i++) if (b[i] > best[i]) { best[i] = b[i]; when[i] = date; }
        }
        try { File.WriteAllLines(cachePath, lines); } catch { }
        Best = best; BestDate = when; Rides = rides; Files = perFile;
    }
}

// Rolling averages of the ride in progress: one value per second, the last 20 minutes kept.
public sealed class TpvBestTracker {
    readonly double[] buffer = new double[1200];
    readonly double[] sums = new double[5];
    readonly Stopwatch clock = Stopwatch.StartNew();
    long count;
    double binSum; int binCount; long second = -1;

    public void Reset() { Array.Clear(buffer, 0, buffer.Length); Array.Clear(sums, 0, sums.Length); count = 0; binSum = 0; binCount = 0; second = -1; }

    public void Feed(double watts) {
        if (double.IsNaN(watts) || watts < 0 || watts > 2500) watts = 0;
        long now = (long)Math.Floor(clock.Elapsed.TotalSeconds);
        if (second < 0) second = now;
        if (now > second) {
            Push(binCount > 0 ? binSum / binCount : 0);
            // Seconds without any data (game paused, file not written) count as zero.
            for (long s = second + 1; s < now && s < second + 1200; s++) Push(0);
            second = now; binSum = 0; binCount = 0;
        }
        binSum += watts; binCount++;
    }

    void Push(double v) {
        int slot = (int)(count % buffer.Length);
        for (int w = 0; w < 5; w++) {
            int n = TpvFit.Windows[w];
            sums[w] += v;
            if (count >= n) sums[w] -= buffer[(int)((count - n) % buffer.Length)];
        }
        buffer[slot] = v;
        count++;
    }

    // Current average over each window (NaN until the window is full).
    public double[] Current() {
        double[] r = new double[5];
        for (int w = 0; w < 5; w++) r[w] = count >= TpvFit.Windows[w] ? Math.Max(0, sums[w] / TpvFit.Windows[w]) : double.NaN;
        return r;
    }
}

// Confetti falling over the game for a few seconds.
public sealed class TpvConfetti : FrameworkElement {
    sealed class Piece { public double X, Y, Vx, Vy, Angle, Spin, W, H; public Brush Brush; }
    static readonly string[] Colors = { "#68DF31", "#E7C03F", "#EF8A52", "#FF3B30", "#4F76F5", "#C98BFF", "#FFFFFF", "#5AE0E0" };
    readonly List<Piece> pieces = new List<Piece>();
    readonly Random random = new Random();
    readonly DispatcherTimer timer;
    readonly Stopwatch clock = new Stopwatch();
    double lastTime;
    public double Seconds = 4.5;
    public bool Running { get { return timer.IsEnabled; } }

    public TpvConfetti() {
        timer = new DispatcherTimer(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(33) };
        timer.Tick += (s, e) => Step();
        IsHitTestVisible = false;
    }

    public void Burst() {
        double w = Math.Max(200, ActualWidth), h = Math.Max(150, ActualHeight);
        for (int i = 0; i < 160; i++) {
            Brush brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(Colors[random.Next(Colors.Length)]));
            brush.Freeze();
            // Most shoot up from below the message; a third rain down from the top.
            bool rain = i % 3 == 0;
            pieces.Add(new Piece {
                X = w * (0.05 + 0.9 * random.NextDouble()), Y = rain ? -20 - h * 0.5 * random.NextDouble() : h * (0.65 + 0.3 * random.NextDouble()),
                Vx = (random.NextDouble() - 0.5) * (rain ? 120 : 600), Vy = rain ? 40 * random.NextDouble() : -450 - 450 * random.NextDouble(),
                Angle = random.NextDouble() * 360, Spin = (random.NextDouble() - 0.5) * 900,
                W = 7 + 7 * random.NextDouble(), H = 4 + 5 * random.NextDouble(), Brush = brush
            });
        }
        clock.Restart(); lastTime = 0;
        timer.Start();
    }

    void Step() {
        double now = clock.Elapsed.TotalSeconds, dt = Math.Min(0.05, now - lastTime);
        lastTime = now;
        foreach (Piece p in pieces) {
            // Paper in the air: light gravity, strong drag, a little sway.
            p.Vy += 320 * dt; p.Vx *= 1 - 1.5 * dt; p.Vy *= 1 - 2.2 * dt;
            p.X += (p.Vx + 35 * Math.Sin(now * 3 + p.Spin)) * dt; p.Y += p.Vy * dt; p.Angle += p.Spin * dt;
        }
        pieces.RemoveAll(p => p.Y > ActualHeight + 30);
        if (now > Seconds || pieces.Count == 0) { pieces.Clear(); timer.Stop(); }
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc) {
        double fade = Math.Max(0, Math.Min(1, (Seconds - lastTime) / 1.0));
        if (fade < 1) dc.PushOpacity(fade);
        foreach (Piece p in pieces) {
            dc.PushTransform(new RotateTransform(p.Angle, p.X, p.Y));
            dc.DrawRectangle(p.Brush, null, new Rect(p.X - p.W / 2, p.Y - p.H / 2, p.W, p.H));
            dc.Pop();
        }
        if (fade < 1) dc.Pop();
    }
}
'@
