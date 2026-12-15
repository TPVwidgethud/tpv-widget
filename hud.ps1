# Game HUD mode: one transparent, click-through layer over the game window, laid out like the game's own HUD
# (stats top left, power in the middle, map top right, groups and nearest riders on the right, road profile at
# the bottom). It follows the window's size and shape; everything is drawn for 1920 x 1010 and scaled.
Add-Type -ReferencedAssemblies ([Windows.FrameworkElement].Assembly.Location), ([Windows.UIElement].Assembly.Location), ([Windows.Threading.Dispatcher].Assembly.Location), 'System.Xaml', 'System.Drawing' @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Runtime.InteropServices;
using System.Text;
using System.Reflection;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

// ---- the game's virtual gear keys: + and - pressed while the game is in front (its log, which has the gear, is locked during a ride).
// Only those keys are looked at; nothing else typed is kept. Own thread, so a busy widget never slows the keyboard.
// The tactical position as the game itself shows it (user: set by the Kickr Bike's buttons, which never reach the
// keyboard, and the game puts it back to the middle by itself after a while). Top left, under the gear box, the game
// draws a small navy box with two arrows only while LEFT or RIGHT is on; the active arrow is white, the other grey.
// The game window alone is copied (PrintWindow: the HUD over it is not in the copy) twice a second while Active.
// Side: -1 left, 0 middle, 1 right, -2 unknown (no game window, copy failed, not riding).
public static class TpvTacticReader {
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RC r);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    struct RC { public int L, T, R, B; }
    public static volatile bool Active;
    public static volatile int Side = -2;
    public static volatile int[] GamePids = new int[0];
    public static volatile string LastError;
    static Thread thread;
    static System.Drawing.Bitmap bmp;
    static readonly object gate = new object();
    public static void Start() {
        lock (gate) {
            if (thread != null) return;
            thread = new Thread(Loop) { IsBackground = true, Name = "TPV tactic reader", Priority = ThreadPriority.BelowNormal };
            thread.Start();
        }
    }
    static void Loop() {
        while (true) {
            try { Side = Active ? ReadOnce() : -2; } catch (Exception x) { Side = -2; LastError = x.Message; }
            Thread.Sleep(500);
        }
    }
    static IntPtr GameWindow() {
        foreach (int pid in GamePids) {
            try { using (System.Diagnostics.Process p = System.Diagnostics.Process.GetProcessById(pid)) { if (p.MainWindowHandle != IntPtr.Zero) return p.MainWindowHandle; } } catch { }
        }
        return IntPtr.Zero;
    }
    // Places measured on a 2560 x 1440 game window; the game's panels scale with its height.
    static System.Drawing.Rectangle Sc(int x0, int y0, int x1, int y1, double k) {
        int a = (int)Math.Round(x0 * k), b = (int)Math.Round(y0 * k);
        return new System.Drawing.Rectangle(a, b, Math.Max(2, (int)Math.Round(x1 * k) - a), Math.Max(2, (int)Math.Round(y1 * k) - b));
    }
    public static int ReadOnce() {
        IntPtr h = GameWindow();
        if (h == IntPtr.Zero || IsIconic(h)) return -2;
        RC r;
        if (!GetClientRect(h, out r)) return -2;
        int w = r.R - r.L, hh = r.B - r.T;
        if (w < 400 || hh < 300) return -2;
        if (bmp == null || bmp.Width != w || bmp.Height != hh) { if (bmp != null) bmp.Dispose(); bmp = new System.Drawing.Bitmap(w, hh, System.Drawing.Imaging.PixelFormat.Format32bppRgb); }
        using (System.Drawing.Graphics g = System.Drawing.Graphics.FromImage(bmp)) {
            IntPtr dc = g.GetHdc();
            bool ok;
            try { ok = PrintWindow(h, dc, 3); } finally { g.ReleaseHdc(dc); }
            if (!ok) return -2;
        }
        double k = hh / 1440.0;
        System.Drawing.Rectangle box = Sc(545, 180, 715, 232, k), left = Sc(560, 185, 620, 225, k), right = Sc(640, 185, 700, 225, k);
        System.Drawing.Imaging.BitmapData d = bmp.LockBits(new System.Drawing.Rectangle(0, 0, w, hh), System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppRgb);
        try {
            int n, navy, bright, nl, nr, bl, br, x, ml, mr;
            Count(d, box, out n, out navy, out bright, out x);
            // A black copy (game not drawn) or no navy box: the middle, unless nothing was drawn at all.
            if (n == 0) return -2;
            if (navy < n * 0.55) return AllDark(d, box) ? -2 : 0;
            Count(d, left, out nl, out x, out bl, out ml);
            Count(d, right, out nr, out x, out br, out mr);
            LastLeft = ml; LastRight = mr;
            // The active arrow shrinks and fades from white (255) to the grey of the other one (about 120) as its time
            // runs out (user; measured over 40 s), then the box goes: whichever arrow is lighter is the one on.
            if (ml > mr + 10) return -1;
            if (mr > ml + 10) return 1;
            return 0;
        } finally { bmp.UnlockBits(d); }
    }
    public static volatile int LastLeft, LastRight;
    static void Count(System.Drawing.Imaging.BitmapData d, System.Drawing.Rectangle a, out int n, out int navy, out int bright, out int max) {
        n = 0; navy = 0; bright = 0; max = 0;
        byte[] row = new byte[a.Width * 4];
        for (int y = a.Top; y < a.Bottom && y < d.Height; y += 1) {
            Marshal.Copy(new IntPtr(d.Scan0.ToInt64() + (long)y * d.Stride + a.Left * 4), row, 0, row.Length);
            for (int i = 0; i < a.Width; i += 1) {
                int b = row[i * 4], g = row[i * 4 + 1], r = row[i * 4 + 2], l = (r + g + b) / 3;
                n++;
                if (l > max) max = l;
                if (l > 150) bright++;
                else if (b > r + 40 && l < 110) navy++;
            }
        }
    }
    static bool AllDark(System.Drawing.Imaging.BitmapData d, System.Drawing.Rectangle a) {
        System.Drawing.Rectangle big = new System.Drawing.Rectangle(0, 0, Math.Min(d.Width, a.Right * 3), Math.Min(d.Height, a.Bottom * 3));
        byte[] row = new byte[big.Width * 4];
        for (int y = 0; y < big.Height; y += 8) {
            Marshal.Copy(new IntPtr(d.Scan0.ToInt64() + (long)y * d.Stride), row, 0, row.Length);
            for (int i = 0; i < big.Width; i += 8) if (row[i * 4] + row[i * 4 + 1] + row[i * 4 + 2] > 30) return false;
        }
        return true;
    }
}

public static class TpvGearKeys {
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr mod, uint thread);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint type);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr w, l; public uint time; public int x, y; }
    static HookProc keep;
    static System.Threading.Thread thread;
    static int delta;
    static readonly bool[] down = new bool[256];
    public static volatile int[] GamePids = new int[0];
    public static int Presses;
    public static volatile bool Hooked;
    // The tactical position: the game's left / right arrows (help.trainingpeaks.com: one press moves you left or
    // right of the automatic line). -1 left, 0 automatic line, 1 right: from one side the opposite arrow brings you back
    // to the middle (user). SideSeq counts the presses; Side is put back to 0 by the widget between rides.
    public static volatile int Side, SideSeq;
    public static void Start() {
        if (thread != null) return;
        thread = new System.Threading.Thread(() => {
            keep = Hook;
            IntPtr h = SetWindowsHookEx(13, keep, GetModuleHandle(null), 0);
            if (h == IntPtr.Zero) return;
            Hooked = true;
            MSG m;
            while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { }
        });
        thread.IsBackground = true;
        thread.Start();
    }
    // +1 / -1 per press (not per auto-repeat), only while the game is the front window.
    static IntPtr Hook(int code, IntPtr w, IntPtr l) {
        try {
            if (code >= 0) {
                int msg = w.ToInt32();
                uint vk = (uint)Marshal.ReadInt32(l), flags = (uint)Marshal.ReadInt32(l, 8);
                if (vk < 256 && (flags & 0x10) == 0) {
                    bool press = msg == 0x100 || msg == 0x104, release = msg == 0x101 || msg == 0x105;
                    if (release) down[vk] = false;
                    else if (press && !down[vk]) {
                        down[vk] = true;
                        int step = Step(vk);
                        if (step != 0 && GameInFront()) { System.Threading.Interlocked.Add(ref delta, step); System.Threading.Interlocked.Increment(ref Presses); }
                        else if ((vk == 0x25 || vk == 0x27) && GameInFront()) { int dir = vk == 0x25 ? -1 : 1; Side = Side == -dir ? 0 : dir; SideSeq++; }
                    }
                }
            }
        } catch { }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }
    // Numpad + / -, the main keyboard + / - keys, and whatever key writes + or - on this keyboard layout (AZERTY: 6 writes -).
    static int Step(uint vk) {
        if (vk == 0x6B || vk == 0xBB) return 1;
        if (vk == 0x6D || vk == 0xBD) return -1;
        if (vk >= 0x30 && vk <= 0x39 || vk >= 0xBA && vk <= 0xDF) {
            uint c = MapVirtualKey(vk, 2) & 0xFFFF;
            if (c == '+') return 1;
            if (c == '-') return -1;
        }
        return 0;
    }
    static bool GameInFront() {
        uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid);
        foreach (int g in GamePids) if (g == (int)pid) return true;
        return false;
    }
    // The presses counted since the last call.
    public static int StepOf(uint vk) { return Step(vk); }
    public static int Take() { return System.Threading.Interlocked.Exchange(ref delta, 0); }
}

public static class TpvHudNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);

    // The game's drawing area in screen pixels: x, y, width, height (null when it cannot be read).
    public static int[] ClientArea(IntPtr h) {
        RECT r; POINT p = new POINT();
        if (h == IntPtr.Zero || !GetClientRect(h, out r) || !ClientToScreen(h, ref p)) return null;
        return new[] { p.X, p.Y, r.Right - r.Left, r.Bottom - r.Top };
    }
    public static uint ForegroundProcess() { uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); return pid; }

    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int n);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);

    // The game's main window: among the visible top-level windows of its processes, the Unity render window,
    // else the largest one (launcher, splash and dialog windows are smaller or owned).
    public static IntPtr FindGameWindow(int[] pids) {
        IntPtr best = IntPtr.Zero; double bestScore = 0;
        var set = new HashSet<int>(pids ?? new int[0]);
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (!set.Contains((int)pid) || !IsWindowVisible(h) || GetWindow(h, 4) != IntPtr.Zero) return true;
            int[] a = ClientArea(h);
            if (a == null || a[2] < 200 || a[3] < 150) return true;
            StringBuilder sb = new StringBuilder(256); GetClassName(h, sb, 256);
            double score = (double)a[2] * a[3] + (sb.ToString() == "UnityWndClass" ? 1e12 : 0);
            if (score > bestScore) { bestScore = score; best = h; }
            return true;
        }, IntPtr.Zero);
        return best;
    }

    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out int v, int n);

    // True when the game is the front window of its screen: no other program's ordinary window lies over it
    // (topmost bars and overlays, click-through windows, hidden or cloaked windows and the widget's own don't count).
    public static bool GameUncovered(IntPtr game, int[] pids, int mine) {
        RECT g;
        if (game == IntPtr.Zero || !GetWindowRect(game, out g)) return false;
        double ga = Math.Max(1.0, (double)(g.Right - g.Left) * (g.Bottom - g.Top));
        var set = new HashSet<int>(pids ?? new int[0]);
        int n = 0;
        for (IntPtr h = GetWindow(game, 3); h != IntPtr.Zero && n < 2000; h = GetWindow(h, 3), n++) {
            if (!IsWindowVisible(h) || IsIconic(h)) continue;
            uint pid; GetWindowThreadProcessId(h, out pid);
            if ((int)pid == mine || set.Contains((int)pid)) continue;
            int ex = GetWindowLong(h, -20);
            if ((ex & 0x8) != 0 || (ex & 0x20) != 0) continue;          // topmost, click-through
            int cloaked;
            if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) continue;
            RECT r;
            if (!GetWindowRect(h, out r)) continue;
            double w = Math.Min(r.Right, g.Right) - Math.Max(r.Left, g.Left), hh = Math.Min(r.Bottom, g.Bottom) - Math.Max(r.Top, g.Top);
            if (w > 0 && hh > 0 && w * hh > ga * 0.05) return false;
        }
        return true;
    }

    // Puts the HUD exactly over that area, in screen pixels, topmost, without taking the focus.
    public static void PlaceOver(IntPtr hud, int[] a) {
        RECT r;
        if (GetWindowRect(hud, out r) && r.Left == a[0] && r.Top == a[1] && r.Right - r.Left == a[2] && r.Bottom - r.Top == a[3]) return;
        SetWindowPos(hud, new IntPtr(-1), a[0], a[1], a[2], a[3], 0x0010 | 0x0200);
    }
    public static void PlaceAt(IntPtr h, int[] a) {
        RECT r;
        if (GetWindowRect(h, out r) && r.Left == a[0] && r.Top == a[1] && r.Right - r.Left == a[2] && r.Bottom - r.Top == a[3]) return;
        SetWindowPos(h, IntPtr.Zero, a[0], a[1], a[2], a[3], 0x0010 | 0x0004 | 0x0200);
    }
}

// ---- the minimap's motion: the positions the game gives, and where to draw you between them ----
public sealed class TpvMapMotion {
    static readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    public static double Now { get { return clock.Elapsed.TotalSeconds; } }
    readonly object gate = new object();
    const int N = 8;
    readonly double[] t = new double[N], x = new double[N], z = new double[N], h = new double[N];
    int count;
    double interval = 0.3;
    public void Reset() { lock (gate) count = 0; }
    // age: how old the position already is (the game wrote it that many seconds ago).
    public void Add(double px, double pz, double ph, double age) {
        double at = Now - Math.Max(0, Math.Min(1, age));
        lock (gate) {
            if (count > 0) {
                double last = t[count - 1];
                if (at < last + 0.02) at = last + 0.02;
                double d = at - last;
                if (d > 3) count = 0; else interval += (Math.Min(d, 1.5) - interval) * 0.2;
            }
            if (count == N) { Array.Copy(t, 1, t, 0, N - 1); Array.Copy(x, 1, x, 0, N - 1); Array.Copy(z, 1, z, 0, N - 1); Array.Copy(h, 1, h, 0, N - 1); count--; }
            t[count] = at; x[count] = px; z[count] = pz; h[count] = ph; count++;
        }
    }
    static double Wrap(double a) { while (a > Math.PI) a -= 2 * Math.PI; while (a < -Math.PI) a += 2 * Math.PI; return a; }
    // A little in the past (about one gap between two positions): always between two known positions, so no jumps.
    public bool Pose(double now, out double px, out double pz, out double ph) {
        lock (gate) {
            px = pz = ph = 0;
            if (count == 0) return false;
            double tr = now - Math.Max(0.15, Math.Min(1.5, interval * 1.3));
            if (count == 1 || tr <= t[0]) { int k = count == 1 ? 0 : 0; px = x[k]; pz = z[k]; ph = h[k]; return true; }
            int i = count - 1;
            if (tr >= t[i]) {
                // Late position: go on at the last speed for a moment.
                double dd = Math.Max(1e-6, t[i] - t[i - 1]), ahead = Math.Min(tr - t[i], 0.6);
                px = x[i] + (x[i] - x[i - 1]) / dd * ahead; pz = z[i] + (z[i] - z[i - 1]) / dd * ahead; ph = h[i];
                return true;
            }
            while (i > 1 && tr < t[i - 1]) i--;
            double f = (tr - t[i - 1]) / Math.Max(1e-6, t[i] - t[i - 1]);
            px = x[i - 1] + (x[i] - x[i - 1]) * f; pz = z[i - 1] + (z[i] - z[i - 1]) * f; ph = h[i - 1] + Wrap(h[i] - h[i - 1]) * f;
            return true;
        }
    }
}

// Everything the minimap shows, drawn once (frozen, so another thread can use it).
public sealed class TpvMapScene {
    public Drawing Under, Scene, Over, Bg;
    public Rect BgRect;
    public double BgPpm = 1;
    public Geometry Clip;
    public double K, Cx, Cy, Opacity = 1, BaseX, BaseZ;
    public bool HasPose;
    public double[] OtherX = new double[0], OtherZ = new double[0];
    public bool[] OtherMate = new bool[0];
    public Brush Gold, Mate;
}

// Draws a scene at the eased position: the map turns and slides under the arrow.
public sealed class TpvMapPainter {
    double px = double.NaN, pz, ph, lastT = double.NaN;
    double[] ox = new double[0], oz = new double[0];
    Drawing bgFor;
    ImageSource bgImg;
    static double Wrap(double a) { while (a > Math.PI) a -= 2 * Math.PI; while (a < -Math.PI) a += 2 * Math.PI; return a; }
    static ImageSource RenderBg(TpvMapScene s) {
        int n = (int)Math.Min(2048, Math.Ceiling(s.BgRect.Width * s.BgPpm));
        if (n < 2) return null;
        double ppm = n / s.BgRect.Width;
        DrawingVisual v = new DrawingVisual();
        using (DrawingContext dc = v.RenderOpen()) {
            dc.PushTransform(new MatrixTransform(new Matrix(ppm, 0, 0, ppm, -s.BgRect.X * ppm, -s.BgRect.Y * ppm)));
            dc.DrawDrawing(s.Bg);
            dc.Pop();
        }
        RenderTargetBitmap rtb = new RenderTargetBitmap(n, n, 96, 96, PixelFormats.Pbgra32);
        rtb.Render(v);
        rtb.Freeze();
        return rtb;
    }
    // Where it last drew you: no new frame is needed while this does not change.
    public double LastX = double.NaN, LastZ, LastH;
    public void Paint(DrawingContext dc, TpvMapScene s, TpvMapMotion mo, Matrix outer) {
        if (s == null) return;
        double now = TpvMapMotion.Now, dt = double.IsNaN(lastT) ? 1 : Math.Max(0, Math.Min(0.5, now - lastT));
        lastT = now;
        dc.PushTransform(new MatrixTransform(outer));
        dc.PushOpacity(s.Opacity);
        if (s.Under != null) dc.DrawDrawing(s.Under);
        if (s.Bg != null && !ReferenceEquals(bgFor, s.Bg)) { bgImg = RenderBg(s); bgFor = s.Bg; }
        double x, z, hd;
        if (s.HasPose && s.Scene != null && mo.Pose(now, out x, out z, out hd)) {
            if (double.IsNaN(px) || Math.Abs(x - px) + Math.Abs(z - pz) > 200) { px = x; pz = z; ph = hd; }
            else {
                double a = 1 - Math.Exp(-dt / 0.05);
                px += (x - px) * a; pz += (z - pz) * a;
                ph += Wrap(hd - ph) * (1 - Math.Exp(-dt / 0.25));
            }
            double k = s.K, c = Math.Cos(ph), sn = Math.Sin(ph);
            Matrix m = new Matrix(1, 0, 0, 1, -px, -pz);
            m.Append(new Matrix(k * c, -k * sn, -k * sn, -k * c, s.Cx, s.Cy));
            dc.PushClip(s.Clip);
            dc.PushTransform(new MatrixTransform(m));
            if (s.Bg != null && bgImg != null) dc.DrawImage(bgImg, s.BgRect);
            dc.DrawDrawing(s.Scene);
            LastX = px; LastZ = pz; LastH = ph;
            int n = Math.Min(s.OtherX.Length, s.OtherZ.Length);
            if (ox.Length != n) { ox = new double[n]; oz = new double[n]; for (int i = 0; i < n; i++) ox[i] = double.NaN; }
            double sx = px - s.BaseX, sz = pz - s.BaseZ, b = 1 - Math.Exp(-dt / 0.3);
            Pen ring = new Pen(Brushes.Black, 1.5 / k);
            for (int i = 0; i < n; i++) {
                double tx = s.OtherX[i] + sx, tz = s.OtherZ[i] + sz;
                if (double.IsNaN(tx) || double.IsNaN(tz)) continue;
                if (double.IsNaN(ox[i]) || Math.Abs(tx - ox[i]) + Math.Abs(tz - oz[i]) > 200) { ox[i] = tx; oz[i] = tz; }
                else { ox[i] += (tx - ox[i]) * b; oz[i] += (tz - oz[i]) * b; }
                bool mate = i < s.OtherMate.Length && s.OtherMate[i];
                dc.DrawEllipse(mate ? s.Mate : s.Gold, ring, new Point(ox[i], oz[i]), 6 / k, 6 / k);
            }
            dc.Pop(); dc.Pop();
        }
        if (s.Over != null) dc.DrawDrawing(s.Over);
        dc.Pop(); dc.Pop();
    }
}

// The minimap's own small window, on its own thread: drawn by the CPU, click-through, about 30 images a second.
public sealed class TpvMapWindow {
    sealed class Place { public TpvMapScene Scene; public int X, Y, W, H; public Matrix ToDev; public bool Visible; }
    volatile Place place = new Place();
    readonly TpvMapMotion motion;
    readonly TpvMapPainter painter = new TpvMapPainter();
    public volatile bool Failed;
    Window win;
    MapCanvas canvas;
    IntPtr hwnd;
    Place shown;
    TpvMapScene lastScene;
    double lastTop;
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
    public TpvMapWindow(TpvMapMotion m) {
        motion = m;
        Thread th = new Thread(Run) { IsBackground = true, Name = "TPV map" };
        th.SetApartmentState(ApartmentState.STA);
        th.Start();
    }
    // Where and what to show, in screen pixels (called from the HUD's thread).
    public void Show(TpvMapScene s, int x, int y, int w, int h, Matrix toDev) {
        Place p = place;
        if (p.Visible && p.Scene == s && p.X == x && p.Y == y && p.W == w && p.H == h && p.ToDev == toDev) return;
        place = new Place { Scene = s, X = x, Y = y, W = w, H = h, ToDev = toDev, Visible = true };
    }
    public void Hide() { if (place.Visible) place = new Place(); }
    sealed class MapCanvas : FrameworkElement {
        public TpvMapWindow Owner;
        protected override void OnRender(DrawingContext dc) { Owner.Paint(dc); }
    }
    void Run() {
        try {
            win = new Window { WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, ShowInTaskbar = false, Topmost = true, ShowActivated = false, ResizeMode = ResizeMode.NoResize, Focusable = false, IsHitTestVisible = false, Title = "TPV Widget map", Left = -20000, Top = -20000, Width = 50, Height = 50 };
            canvas = new MapCanvas { Owner = this };
            win.Content = canvas;
            win.SourceInitialized += (s, e) => {
                hwnd = new System.Windows.Interop.WindowInteropHelper(win).Handle;
                // Click-through, never takes the focus, not in Alt+Tab.
                SetWindowLong(hwnd, -20, GetWindowLong(hwnd, -20) | 0x20 | 0x80 | 0x80000 | 0x08000000);
                System.Windows.Interop.HwndSource src = System.Windows.Interop.HwndSource.FromHwnd(hwnd);
                if (src != null) src.CompositionTarget.RenderMode = System.Windows.Interop.RenderMode.SoftwareOnly;
            };
            win.Show();
            win.Hide();
            DispatcherTimer frames = new DispatcherTimer(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(33) };
            frames.Tick += OnFrame;
            frames.Start();
            Dispatcher.Run();
        } catch { Failed = true; }
    }
    void OnFrame(object sender, EventArgs e) {
        try {
            Place p = place;
            if (!p.Visible || p.Scene == null || p.W < 10 || p.H < 10) { if (win.IsVisible) win.Hide(); shown = null; return; }
            double now = TpvMapMotion.Now;
            if (!win.IsVisible) { win.Show(); shown = null; }
            if (shown == null || p.X != shown.X || p.Y != shown.Y || p.W != shown.W || p.H != shown.H || now - lastTop > 1) {
                SetWindowPos(hwnd, new IntPtr(-1), p.X, p.Y, p.W, p.H, 0x0010);
                lastTop = now;
            }
            bool same = shown != null && ReferenceEquals(p, shown) && p.Scene == lastScene;
            double mx, mz, mh;
            if (same && motion.Pose(now, out mx, out mz, out mh) && !double.IsNaN(painter.LastX) && Math.Abs(mx - painter.LastX) + Math.Abs(mz - painter.LastZ) < 0.05 && Math.Abs(mh - painter.LastH) < 0.002) return;
            shown = p;
            lastScene = p.Scene;
            canvas.InvalidateVisual();
        } catch { }
    }
    void Paint(DrawingContext dc) {
        Place p = shown;
        if (p == null || p.Scene == null) return;
        PresentationSource ps = PresentationSource.FromVisual(canvas);
        double dpi = ps != null && ps.CompositionTarget != null ? ps.CompositionTarget.TransformToDevice.M11 : 1;
        Matrix outer = p.ToDev;
        outer.Scale(1 / dpi, 1 / dpi);
        painter.Paint(dc, p.Scene, motion, outer);
    }
}

// ---- what the widget hands to the HUD: plain values only, never a screen object, so the HUD can draw on its own
// thread. The widget fills one TpvHudData, then TpvHudLink.Commit() publishes a copy of it; the HUD side takes the
// newest with Take() and applies it. Nothing here ever waits on the HUD: a stuck HUD only leaves its copy untaken.
public sealed class TpvHudData {
    public const int Modules = 19;
    public bool[] Show = { true, true, true, true, true, true, true, true, true, true, true, true, false, false, true, true, true, true, true };
    public double[] Size = Ones(), SizeW = Ones(), SizeH = Ones(), OffX = new double[Modules], OffY = new double[Modules];
    static double[] Ones() { double[] a = new double[Modules]; for (int i = 0; i < Modules; i++) a[i] = 1; return a; }
    public bool Live;
    public string AlertText, AlertSub;
    public bool AlertFast;
    public string PhraseText;
    public Brush PhraseBrush;
    public string BoxLabel, BoxValue, BoxNote;
    public string[] StatLabels = { "TIME", "RIDE", "DIST", "SPEED", "CLIMB", "AVG", "TSS", "WORK" };
    public string[] StatValues = new string[8], StatUnits = new string[8];
    public string[] StripLabels = new string[16], StripValues = new string[16], StripUnits = new string[16];
    public string StripWatch = "", StripEvent = "";
    // The game info line: label (may be empty) and value, most important first.
    public string[] InfoLabels = new string[0], InfoValues = new string[0];
    public bool[] Retired = new bool[Modules];
    public string Hr, HrSub, Power, PowerSub, Cadence, CadenceSub;
    public double PowerNow = double.NaN, Ftp = 250, HrNow = double.NaN, HrMax = 185, WbalPct = double.NaN;
    public string WbalText;
    public double WindFrom = double.NaN, WindKmh, SlopeNow = double.NaN;
    public string GroupsTop, ResultsFooter, ProfileText;
    // Best efforts: 30-day best (Ref), best of this ride (Ride), now (Now), in watts (NaN or 0 = unknown); Date of the best.
    public string[] BestLabels = { "5 S", "30 S", "1 MIN", "5 MIN", "20 MIN" }, BestDate = new string[5];
    public double[] BestRef = new double[5], BestRide = new double[5], BestNow = new double[5];
    public bool[] BestRecord = new bool[5];
    public string BestNote;
    public sealed class Group { public string Label, Sub, After, Trend, Leader; public int Size, Tone; public bool Mine; }
    public sealed class Result { public string Pos, Name, Country, Time; public bool Me; }
    public List<Group> Groups = new List<Group>();
    public List<Result> Results = new List<Result>();
    public double[] ProfH, ProfS;
    public double ProfPast, ProfAhead;
    public double[] MarkM = new double[0];
    public string[] MarkName = new string[0];
    // How many layout changes made on the HUD (move, size, hide) the widget had taken when it filled this.
    public long LayoutSeq;
    // Not riding (game menus, pen before the start, no data): only WaitText at the top.
    public bool Waiting;
    public string WaitText;
    // The bars at the bottom of the top panel (user's choice).
    public bool BarWbal = true, BarDraft = true, BarBrake = true;
    // Next climb (module 18): On = a climb within 20 km; In = riding it. Dist to its foot, Len / Gain what is left (whole climb before it),
    // Avg / Max slope in %, Next = slope of the next 200 m (NaN off it), Slopes every Step m from its foot, Done = m of it ridden,
    // Eta = seconds to the top at Watts (NaN = unknown).
    public bool ClimbOn, ClimbIn;
    public double ClimbDist, ClimbLen, ClimbAvg, ClimbGain, ClimbMax, ClimbNext = double.NaN, ClimbDone, ClimbStep = 50, ClimbEta = double.NaN, ClimbWatts;
    public double[] ClimbSlopes = new double[0];

    public void ClearGroups() { Groups.Clear(); }
    // tone: 0 neutral, 1 good for you (green), 2 bad for you (orange).
    public void AddGroup(string label, string sub, int size, bool mine, string after, string trend, int tone, string leader = "") { Groups.Add(new Group { Label = label, Sub = sub, Size = size, Mine = mine, After = after, Trend = trend, Tone = tone, Leader = leader }); }
    public void ClearResults() { Results.Clear(); }
    public void AddResult(string pos, string name, string country, string time, bool me) { Results.Add(new Result { Pos = pos, Name = name, Country = country, Time = time, Me = me }); }
    public void SetProfile(double[] heights, double[] slopes, double past, double ahead) { ProfH = heights; ProfS = slopes; ProfPast = past; ProfAhead = ahead; }
    public void SetMarks(double[] meters, string[] names) { MarkM = meters ?? new double[0]; MarkName = names ?? new string[0]; }

    // A copy the widget may go on changing without touching it.
    public TpvHudData Copy() {
        TpvHudData c = (TpvHudData)MemberwiseClone();
        c.Show = (bool[])Show.Clone(); c.Size = (double[])Size.Clone(); c.SizeW = (double[])SizeW.Clone(); c.SizeH = (double[])SizeH.Clone();
        c.OffX = (double[])OffX.Clone(); c.OffY = (double[])OffY.Clone();
        c.StatLabels = Dup(StatLabels); c.StatValues = Dup(StatValues); c.StatUnits = Dup(StatUnits);
        c.StripLabels = Dup(StripLabels); c.StripValues = Dup(StripValues); c.StripUnits = Dup(StripUnits);
        c.InfoLabels = Dup(InfoLabels); c.InfoValues = Dup(InfoValues); c.Retired = (bool[])Retired.Clone();
        c.Groups = new List<Group>(Groups); c.Results = new List<Result>(Results);
        c.ProfH = ProfH == null ? null : (double[])ProfH.Clone(); c.ProfS = ProfS == null ? null : (double[])ProfS.Clone();
        c.MarkM = (double[])MarkM.Clone(); c.MarkName = Dup(MarkName);
        c.BestLabels = Dup(BestLabels); c.BestDate = Dup(BestDate); c.BestRecord = (bool[])BestRecord.Clone();
        c.BestRef = (double[])BestRef.Clone(); c.BestRide = (double[])BestRide.Clone(); c.BestNow = (double[])BestNow.Clone();
        c.ClimbSlopes = ClimbSlopes == null ? new double[0] : (double[])ClimbSlopes.Clone();
        // A brush belongs to the thread that made it, unless frozen.
        if (PhraseBrush != null && !PhraseBrush.IsFrozen) { Brush b = PhraseBrush.CloneCurrentValue(); b.Freeze(); c.PhraseBrush = b; }
        return c;
    }
    static string[] Dup(string[] a) { return a == null ? null : (string[])a.Clone(); }
}

// One hand-over: the newest data (null if none since the last one), the gauge calls since then, the draft / brake bars.
public sealed class TpvHudUpdate {
    public TpvHudData Data;
    public List<TpvHudLink.DialCall> Calls = new List<TpvHudLink.DialCall>();
    public bool HasBar, BarEstimated;
    public double BarDraft, BarBrake;
}

public sealed class TpvHudLink {
    public sealed class DialCall { public int Module; public string Method; public object[] Args; }
    // What the widget fills (its own, never handed over as is).
    public readonly TpvHudData Data = new TpvHudData();
    readonly object gate = new object();
    TpvHudData pending;
    readonly List<DialCall> calls = new List<DialCall>();
    bool barNew, barEst;
    double barDraft, barBrake;
    public int Commits, Takes;

    // Publishes a copy of Data; an older copy not taken yet is simply replaced.
    public void Commit() {
        TpvHudData c = Data.Copy();
        lock (gate) { pending = c; Commits++; }
    }
    // A call on one of the gauges shown in the HUD (modules 11 to 14), e.g. Dial(12, "SetValues", w, ftp, avg, wkg).
    // Only the last call of each kind is kept until the HUD takes it, in the order they came.
    public void Dial(int module, string method, params object[] args) {
        object[] a = new object[args == null ? 0 : args.Length];
        for (int i = 0; i < a.Length; i++) a[i] = Plain(args[i]);
        lock (gate) {
            for (int i = calls.Count - 1; i >= 0; i--) if (calls[i].Module == module && calls[i].Method == method) calls.RemoveAt(i);
            calls.Add(new DialCall { Module = module, Method = method, Args = a });
            if (calls.Count > 64) calls.RemoveAt(0);
        }
    }
    // PowerShell may hand a value over wrapped: keep only the value itself.
    static object Plain(object v) {
        if (v == null) return null;
        PropertyInfo p = v.GetType().FullName == "System.Management.Automation.PSObject" ? v.GetType().GetProperty("BaseObject") : null;
        return p != null ? p.GetValue(v, null) : v;
    }
    public void SetDraftBrake(double draftPercent, double brakePercent, bool brakeEstimated) {
        lock (gate) { barDraft = draftPercent; barBrake = brakePercent; barEst = brakeEstimated; barNew = true; }
    }
    // HUD side: everything new since the last call, or null.
    public TpvHudUpdate Take() {
        lock (gate) {
            if (pending == null && calls.Count == 0 && !barNew) return null;
            TpvHudUpdate u = new TpvHudUpdate { Data = pending, HasBar = barNew, BarDraft = barDraft, BarBrake = barBrake, BarEstimated = barEst };
            u.Calls.AddRange(calls);
            pending = null; calls.Clear(); barNew = false; Takes++;
            return u;
        }
    }
}

// ---- the HUD on its own thread ----
// Its window, its place over the game and its drawing never wait on the widget, and the widget never waits on it:
// data comes through TpvHudLink, the widget's few orders (Wanted, SetEditing, Select) are plain fields read at the
// HUD's next tick, and what the rider does on the HUD (move, size, hide, select, done) comes back as events in a
// queue. Errors on the HUD's thread are caught and handed to the widget's log; after 10 in 10 s the HUD stops
// (Failed) rather than take the widget down.
public sealed class TpvHudHost {
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
    readonly TpvHudLink link;
    readonly Type[] gauges;
    readonly int mine = System.Diagnostics.Process.GetCurrentProcess().Id;
    // gauges: the types shown as modules 11 to 14 (W'bal gauge, power, draft / brake, wind); the HUD makes its own.
    public TpvHudHost(TpvHudLink link, Type[] gauges) { this.link = link; this.gauges = gauges ?? new Type[0]; }

    // ---- set by the widget ----
    public volatile bool Wanted;
    // Tests only: a window standing for the game's.
    public IntPtr TestGame = IntPtr.Zero;
    volatile bool wantEditing;
    int wantSelected = int.MinValue;
    public void SetEditing(bool on) { wantEditing = on; }
    public void Select(int module) { Interlocked.Exchange(ref wantSelected, module); }
    // Tests only: makes the HUD's thread hang for ms milliseconds, or fail once when ms < 0.
    public void TestFault(int ms) {
        Session c = current;
        if (c == null) return;
        c.Disp.BeginInvoke(new Action(() => { if (ms < 0) throw new InvalidOperationException("test fault"); System.Threading.Thread.Sleep(ms); }));
    }

    // ---- read by the widget ----
    public volatile bool Running, Visible, Failed;
    public volatile int[] GamePids = new int[0];
    public volatile int Selected = -1;
    public volatile int Ticks, Errors;
    long beat, layoutTaken;
    // When the HUD last ticked (UTC ticks): a stuck HUD shows here.
    public long Beat { get { return Interlocked.Read(ref beat); } }
    public long LayoutTaken { get { return Interlocked.Read(ref layoutTaken); } }
    readonly ConcurrentQueue<string> events = new ConcurrentQueue<string>(), errors = new ConcurrentQueue<string>();
    TpvHudData layout = new TpvHudData();
    public bool TryEvent(out string e) {
        if (!events.TryDequeue(out e)) return false;
        if (e == "moved" || e == "resized" || e == "show") Interlocked.Increment(ref layoutTaken);
        return true;
    }
    public bool TryError(out string e) { return errors.TryDequeue(out e); }
    // The places, sizes and parts shown, as the HUD had them at its last event.
    public TpvHudData LayoutCopy() { return Volatile.Read(ref layout); }

    // ---- starting and stopping ----
    sealed class Session {
        public int Gen;
        public Dispatcher Disp;
        public TpvHud Hud;
        public Window Win, MenuWin, ShrinkWin;
        public IntPtr Hwnd, Game, MenuHwnd, ShrinkHwnd;
        public int[] Area;
        public DateTime GameAt = DateTime.MinValue;
        public bool Editing, EditLeft;
        public string ApplyError;
    }
    readonly object gate = new object();
    int gen;
    Session current;
    long layoutSent;
    readonly Queue<DateTime> recent = new Queue<DateTime>();

    public void Start() {
        lock (gate) {
            if (Running) return;
            Running = true; Visible = false; Failed = false;
            int g = ++gen;
            System.Threading.Thread t = new System.Threading.Thread(() => Run(g)) { IsBackground = true, Name = "TPV HUD" };
            t.SetApartmentState(ApartmentState.STA);
            t.Start();
        }
    }
    public void Stop() {
        Dispatcher dd = null;
        lock (gate) { Running = false; Visible = false; if (current != null) { dd = current.Disp; current = null; } }
        if (dd != null) { try { dd.BeginInvokeShutdown(DispatcherPriority.Normal); } catch { } }
    }

    void Run(int g) {
        Session s = new Session { Gen = g, Disp = Dispatcher.CurrentDispatcher };
        lock (gate) { if (!Running || g != gen) return; current = s; }
        try {
            s.Disp.UnhandledException += (o, e) => { e.Handled = true; Fail(s, e.Exception); };
            Build(s);
            DispatcherTimer timer = new DispatcherTimer(DispatcherPriority.Normal, s.Disp) { Interval = TimeSpan.FromMilliseconds(50) };
            timer.Tick += (o, e) => { try { Tick(s); } catch (Exception x) { Fail(s, x); } };
            timer.Start();
            Dispatcher.Run();
        } catch (Exception x) { Fail(s, x); }
        finally {
            try { if (s.Win != null) s.Win.Close(); } catch { }
            lock (gate) { if (current == s) { current = null; Running = false; Visible = false; } }
        }
    }

    void Build(Session s) {
        TpvHud hud = new TpvHud();
        hud.IsHitTestVisible = false;
        hud.LayoutSent = layoutSent;
        for (int i = 0; i < gauges.Length && i < 4; i++) if (gauges[i] != null) hud.Host(11 + i, (FrameworkElement)Activator.CreateInstance(gauges[i]));
        hud.Moved += (o, e) => LayoutEvent(s, "moved");
        hud.Resized += (o, e) => LayoutEvent(s, "resized");
        hud.ShowChanged += (o, e) => LayoutEvent(s, "show");
        hud.SelectedChanged += (o, e) => { Selected = hud.Selected; events.Enqueue("selected"); };
        hud.Done += (o, e) => events.Enqueue("done");
        hud.MenuAsked += (o, e) => events.Enqueue("menu");
        Window w = new Window {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, ShowInTaskbar = false,
            Topmost = true, ShowActivated = false, ResizeMode = ResizeMode.NoResize, Focusable = false, IsHitTestVisible = false,
            Title = "TPV Widget HUD", Left = -20000, Top = -20000, Width = 100, Height = 100
        };
        w.Content = hud;
        w.Show();
        s.Hwnd = new System.Windows.Interop.WindowInteropHelper(w).Handle;
        // Drawn by the CPU: drawn by the graphics card, this full-screen see-through window waited behind the game's frames.
        try { System.Windows.Interop.HwndSource.FromHwnd(s.Hwnd).CompositionTarget.RenderMode = System.Windows.Interop.RenderMode.SoftwareOnly; } catch { }
        s.Hud = hud; s.Win = w;
        BuildMenuButton(s);
        s.Editing = wantEditing;
        ApplyEditing(s);
    }

    // The HUD lets every click through to the game: its menu button (drawn by the HUD) is made clickable by this
    // small, almost see-through window put over it. It never takes the focus, so the game stays in front.
    static readonly Brush MenuBtnIdle = Frozen(Color.FromArgb(1, 0, 0, 0)), MenuBtnHot = Frozen(Color.FromArgb(60, 255, 255, 255)), MenuBtnEdge = Frozen(Color.FromArgb(255, 0xFF, 0xD5, 0x4A));
    static Brush Frozen(Color c) { SolidColorBrush b = new SolidColorBrush(c); b.Freeze(); return b; }
    void BuildMenuButton(Session s) {
        s.MenuWin = BuildHotButton(s, "menu", () => events.Enqueue("menu"), out s.MenuHwnd);
        // The reduce button (user): folds the HUD into a small pill at the top; its SHOW button unfolds it.
        s.ShrinkWin = BuildHotButton(s, "reduce", () => { s.Hud.Collapsed = !s.Hud.Collapsed; s.Hud.Refresh(); }, out s.ShrinkHwnd);
    }
    Window BuildHotButton(Session s, string what, Action click, out IntPtr hwnd) {
        System.Windows.Controls.Border bb = new System.Windows.Controls.Border {
            Background = MenuBtnIdle, BorderBrush = Brushes.Transparent, BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(5), Cursor = Cursors.Hand
        };
        bb.MouseEnter += (o, e) => { bb.Background = MenuBtnHot; bb.BorderBrush = MenuBtnEdge; };
        bb.MouseLeave += (o, e) => { bb.Background = MenuBtnIdle; bb.BorderBrush = Brushes.Transparent; };
        bb.MouseLeftButtonUp += (o, e) => { bb.Background = MenuBtnIdle; bb.BorderBrush = Brushes.Transparent; click(); };
        Window mb = new Window {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, ShowInTaskbar = false,
            Topmost = true, ShowActivated = false, ResizeMode = ResizeMode.NoResize, Focusable = false, Owner = s.Win,
            Title = "TPV Widget HUD " + what + " button", Left = -20000, Top = -20000, Width = 30, Height = 30, Content = bb
        };
        mb.Show();
        hwnd = new System.Windows.Interop.WindowInteropHelper(mb).Handle;
        SetWindowLongPtr(hwnd, -20, new IntPtr(GetWindowLongPtr(hwnd, -20).ToInt64() | 0x80 | 0x8000000));
        mb.Hide();
        return mb;
    }
    // Over the HUD's menu button, in screen pixels; hidden while editing (the HUD then takes the mouse) or with no button.
    void PlaceMenuButton(Session s) {
        PlaceHotButton(s, s.MenuWin, s.MenuHwnd, s.Hud.MenuHot);
        PlaceHotButton(s, s.ShrinkWin, s.ShrinkHwnd, s.Hud.ShrinkHot);
    }
    void PlaceHotButton(Session s, Window win, IntPtr hwnd, Rect r) {
        if (win == null) return;
        PresentationSource ps = s.Win.IsVisible ? PresentationSource.FromVisual(s.Hud) : null;
        if (!Visible || s.Editing || r.IsEmpty || s.Area == null || ps == null || ps.CompositionTarget == null) { if (win.IsVisible) win.Hide(); return; }
        Matrix d = ps.CompositionTarget.TransformToDevice;
        int[] a = { s.Area[0] + (int)Math.Round(r.X * d.M11), s.Area[1] + (int)Math.Round(r.Y * d.M22), Math.Max(8, (int)Math.Round(r.Width * d.M11)), Math.Max(8, (int)Math.Round(r.Height * d.M22)) };
        if (!win.IsVisible) win.Show();
        TpvHudNative.PlaceAt(hwnd, a);
    }

    void LayoutEvent(Session s, string name) {
        TpvHud h = s.Hud;
        TpvHudData l = new TpvHudData();
        Array.Copy(h.Show, l.Show, TpvHud.Modules); Array.Copy(h.Size, l.Size, TpvHud.Modules);
        Array.Copy(h.SizeW, l.SizeW, TpvHud.Modules); Array.Copy(h.SizeH, l.SizeH, TpvHud.Modules);
        Array.Copy(h.OffX, l.OffX, TpvHud.Modules); Array.Copy(h.OffY, l.OffY, TpvHud.Modules);
        Volatile.Write(ref layout, l);
        layoutSent++;
        h.LayoutSent = layoutSent;
        events.Enqueue(name);
    }

    void Tick(Session s) {
        Interlocked.Exchange(ref beat, DateTime.UtcNow.Ticks);
        Ticks++;
        if (wantEditing != s.Editing) { s.Editing = wantEditing; ApplyEditing(s); }
        int sel = Interlocked.Exchange(ref wantSelected, int.MinValue);
        if (sel != int.MinValue) { s.Hud.Selected = sel; s.Hud.Refresh(); }
        Place(s);
        TpvHudUpdate u = link.Take();
        if (u != null) {
            s.Hud.Apply(u);
            if (s.Hud.ApplyError != null && s.Hud.ApplyError != s.ApplyError) { s.ApplyError = s.Hud.ApplyError; Report("apply error: " + s.ApplyError); }
        }
        PlaceMenuButton(s);
    }

    // While editing the HUD takes the mouse; otherwise every click goes through to the game.
    void ApplyEditing(Session s) {
        s.EditLeft = false;
        s.Hud.Editing = s.Editing;
        s.Hud.IsHitTestVisible = s.Editing;
        s.Win.IsHitTestVisible = s.Editing;
        ClickThrough(s.Hwnd, !s.Editing);
        s.Hud.Refresh();
    }
    static void ClickThrough(IntPtr h, bool on) {
        long style = GetWindowLongPtr(h, -20).ToInt64() | 0x80 | 0x80000 | 0x8000000;
        if (on) style |= 0x20; else style &= ~0x20L;
        SetWindowLongPtr(h, -20, new IntPtr(style));
    }

    // Over the game's drawing area, in its size and shape; shown while the game is the front window of its screen,
    // even when another screen has the focus; hidden when the game is minimized or another program covers it.
    void Place(Session s) {
        IntPtr g = FindGame(s);
        int[] area = g != IntPtr.Zero && !TpvHudNative.IsIconic(g) ? TpvHudNative.ClientArea(g) : null;
        int front = (int)TpvHudNative.ForegroundProcess();
        int[] pids = GamePids;
        bool gameFront = Array.IndexOf(pids, front) >= 0;
        // The widget's menu never takes the focus, so the game may stay in front while editing: editing ends when the
        // game comes back to the front after another program was there.
        if (s.Editing) {
            if (gameFront) { if (s.EditLeft) { s.EditLeft = false; events.Enqueue("editend"); } }
            else if (front != mine) s.EditLeft = true;
        }
        bool show = Wanted && area != null && area[2] >= 200 && area[3] >= 150 && (gameFront || front == mine || TpvHudNative.GameUncovered(g, pids, mine));
        s.Area = area;
        if (!show) { if (s.Win.IsVisible) s.Win.Hide(); Visible = false; return; }
        if (!s.Win.IsVisible) s.Win.Show();
        // In screen pixels, whatever the Windows zoom of the screen the game is on.
        TpvHudNative.PlaceOver(s.Hwnd, area);
        Visible = true;
    }

    // Always the game's main window: looked for again every 3 s, so the HUD follows it if the game changes window.
    IntPtr FindGame(Session s) {
        if (TestGame != IntPtr.Zero) {
            uint pid; TpvHudNative.GetWindowThreadProcessId(TestGame, out pid);
            if (GamePids.Length != 1 || GamePids[0] != (int)pid) GamePids = new[] { (int)pid };
            return TestGame;
        }
        DateTime now = DateTime.UtcNow;
        if ((now - s.GameAt).TotalSeconds < 3 && (s.Game == IntPtr.Zero || TpvHudNative.IsWindow(s.Game))) return s.Game;
        s.GameAt = now;
        List<int> ids = new List<int>();
        foreach (System.Diagnostics.Process p in System.Diagnostics.Process.GetProcesses()) {
            try {
                string n = p.ProcessName;
                if ((n.IndexOf("TPVirtual", StringComparison.OrdinalIgnoreCase) >= 0 || n.IndexOf("TrainingPeaks", StringComparison.OrdinalIgnoreCase) >= 0) && n.IndexOf("Launcher", StringComparison.OrdinalIgnoreCase) < 0) ids.Add(p.Id);
            } catch { } finally { p.Dispose(); }
        }
        int[] a = ids.ToArray();
        GamePids = a;
        s.Game = a.Length > 0 ? TpvHudNative.FindGameWindow(a) : IntPtr.Zero;
        return s.Game;
    }

    void Report(string text) { if (errors.Count < 50) errors.Enqueue(DateTime.Now.ToString("s", CultureInfo.InvariantCulture) + " " + text); }
    void Fail(Session s, Exception e) {
        Errors++;
        string at = e.StackTrace ?? "";
        int nl = at.IndexOf('\n');
        Report(e.GetType().Name + ": " + e.Message + " | " + (nl > 0 ? at.Substring(0, nl) : at).Trim());
        DateTime now = DateTime.UtcNow;
        recent.Enqueue(now);
        while (recent.Count > 0 && (now - recent.Peek()).TotalSeconds > 10) recent.Dequeue();
        if (recent.Count >= 10) {
            recent.Clear();
            Failed = true;
            Report("too many errors: the HUD stops (turn it off and on again to retry)");
            Dispatcher dd = null;
            lock (gate) { if (current == s) { current = null; Running = false; Visible = false; dd = s.Disp; } }
            try { if (s.Win != null) s.Win.Hide(); } catch { }
            if (dd != null) dd.BeginInvokeShutdown(DispatcherPriority.Normal);
        }
    }
}

public sealed class TpvHud : FrameworkElement {
    public const double RefW = 1920, RefH = 1010;
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    static readonly Typeface Bold = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
    static readonly Typeface Semi = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
    static readonly Typeface Black = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Black, FontStretches.Normal);
    static Brush B(string c, byte a = 255) { Color col = (Color)ColorConverter.ConvertFromString(c); col.A = a; SolidColorBrush b = new SolidColorBrush(col); b.Freeze(); return b; }
    static readonly Brush PanelSolid = B("#0B1A52");
    static readonly Brush Panel = B("#0B1A52", 205), PanelDark = B("#060E30", 215), Line = B("#3D4A6E", 200), Label = B("#9DBBFF"), Soft = B("#C5D3F5"), White = Brushes.White;
    static readonly Brush Mine = B("#2F5BD6", 235), Box = B("#16245E", 235), Gold = B("#FFD54A"), Faster = B("#EF8A52"), Slower = B("#7FB0FF"), Mate = B("#68DF31");
    static readonly string[] ZoneColors = { "#8A8F9A", "#2F6FD6", "#3DA62E", "#C8A400", "#D0620F", "#D42A20", "#9B55C4" };
    static readonly double[] ZoneLimits = { 0.55, 0.75, 0.90, 1.05, 1.20, 1.50 };
    static readonly string[] HrColors = { "#8A8F9A", "#2F6FD6", "#3DA62E", "#C8A400", "#D0620F", "#D42A20" };
    static readonly double[] HrLimits = { 0.60, 0.70, 0.80, 0.90, 0.95 };
    static readonly string[] SlopeColors = { "#4F76F5", "#3DA62E", "#E7C03F", "#EF8A52", "#E0352B" };
    static readonly Brush[] Zone = new Brush[7], HrZone = new Brush[6], Slope = new Brush[5];
    static TpvHud() {
        for (int i = 0; i < 7; i++) Zone[i] = B(ZoneColors[i]);
        for (int i = 0; i < 6; i++) HrZone[i] = B(HrColors[i]);
        for (int i = 0; i < 5; i++) Slope[i] = B(SlopeColors[i], 235);
    }

    // ---- what is shown (set by the widget) ----
    // Modules: 0 stats + zone bars, 1 gear / tactics box, 2 top strip, 3 power / HR / cadence, 4 W'bal, 5 finish results,
    // 6 map, 7 groups, 8 nearest riders, 9 road profile, 10 coach alerts (BRAKES...), 11 W'bal gauge, 12 power dial,
    // 13 draft / brake dial, 14 wind dial, 15 W'bal phrase (FRESH LEGS...), 16 draft / brake bars. Each can be hidden, has its own size
    // (1 = as designed), width and height (SizeW / SizeH, 1 = as designed) and can be moved: OffX / OffY, in
    // reference pixels from its usual place.
    public const int Modules = 19;
    public bool[] Show = { true, true, true, true, true, true, true, true, true, true, true, true, false, false, true, true, true, true, true };
    public double[] Size = Ones(), SizeW = Ones(), SizeH = Ones();
    static double[] Ones() { double[] a = new double[Modules]; for (int i = 0; i < Modules; i++) a[i] = 1; return a; }
    // The W'bal phrase and its colour.
    public string PhraseText;
    public Brush PhraseBrush;
    public double[] OffX = new double[Modules], OffY = new double[Modules];
    public static readonly string[] Names = { "Stats + zone bars", "Gear / lap + tactics", "Top panel", "Power, HR, cadence", "W'bal", "Finish results", "Map + wind + slope", "Groups", "Nearest riders", "Road profile", "Coach alerts (BRAKES...)", "W'bal gauge", "Power dial", "Draft / brake dial", "Wind dial", "W'bal phrase", "Draft / brake bars", "Best efforts (30 days)", "Next climb" };
    // The coach's message (BRAKES ARE ALLOWED...) and the reason under it; fast = orange, else red.
    public string AlertText, AlertSub;
    public bool AlertFast;
    // Up to 8 stats and 5 strip cells; an empty label leaves the cell empty.
    public string BoxLabel, BoxValue, BoxNote;
    public bool Live;
    public string[] StatLabels = { "TIME", "RIDE", "DIST", "SPEED", "CLIMB", "AVG", "TSS", "WORK" };
    public string[] StatValues = new string[8], StatUnits = new string[8];
    public string[] StripLabels = new string[16], StripValues = new string[16], StripUnits = new string[16];
    // The strip: one place per value chosen (empty ones are left out).
    int StripCount { get { int n = 0; for (int i = 0; i < StripLabels.Length; i++) if (!string.IsNullOrEmpty(StripLabels[i])) n++; return Math.Max(1, n); } }
    // The top panel (module 2) fills the game window from its left edge to the game's own minimap (its left edge,
    // in reference pixels from the right side of the window), as tall as that minimap. Holds the game info line,
    // the stats, power / HR / cadence, the gear box, the strip, the W'bal bar and the draft / brake bars.
    public const double PanelRightRef = 1404, PanelH = 244;
    double panelW = 1376;
    // Who you watch (when it is not you) and your next event, at the right of the info line.
    public string StripWatch = "", StripEvent = "";
    public string[] InfoLabels = new string[0], InfoValues = new string[0];
    // Parts whose content now lives elsewhere: never drawn, nor offered while editing.
    public bool[] Retired = new bool[Modules];
    public string Hr, HrSub, Power, PowerSub, Cadence, CadenceSub;
    public double PowerNow = double.NaN, Ftp = 250, HrNow = double.NaN, HrMax = 185, WbalPct = double.NaN;
    public string WbalText;
    public double WindFrom = double.NaN, WindKmh, SlopeNow = double.NaN;
    public bool Waiting;
    public string WaitText;
    public bool BarWbal = true, BarDraft = true, BarBrake = true;
    // Next climb (module 18): On = a climb within 20 km; In = riding it. Dist to its foot, Len / Gain what is left (whole climb before it),
    // Avg / Max slope in %, Next = slope of the next 200 m (NaN off it), Slopes every Step m from its foot, Done = m of it ridden,
    // Eta = seconds to the top at Watts (NaN = unknown).
    public bool ClimbOn, ClimbIn;
    public double ClimbDist, ClimbLen, ClimbAvg, ClimbGain, ClimbMax, ClimbNext = double.NaN, ClimbDone, ClimbStep = 50, ClimbEta = double.NaN, ClimbWatts;
    public double[] ClimbSlopes = new double[0];
    public string[] BestLabels = new string[5], BestDate = new string[5];
    public double[] BestRef = new double[5], BestRide = new double[5], BestNow = new double[5];
    public bool[] BestRecord = new bool[5];
    public string BestNote;

    sealed class GroupRow { public string Label, Sub, After, Trend, Leader; public int Size, Tone; public bool Mine; }
    sealed class RiderRow { public string Bib, Name, Country, Speed, Gap, Team; public int Tone; public bool Me, Mate; }
    sealed class ResultRow { public string Pos, Name, Country, Time; public bool Me; }
    readonly List<GroupRow> groups = new List<GroupRow>();
    readonly List<RiderRow> riders = new List<RiderRow>();
    readonly List<ResultRow> results = new List<ResultRow>();
    public string RidersMore, ResultsFooter, GroupsTop;

    public void ClearGroups() { groups.Clear(); }
    // tone: 0 neutral, 1 good for you (green), 2 bad for you (orange).
    public void AddGroup(string label, string sub, int size, bool mine, string after, string trend, int tone, string leader = "") { groups.Add(new GroupRow { Label = label, Sub = sub, Size = size, Mine = mine, After = after, Trend = trend, Tone = tone, Leader = leader }); }
    public void ClearRiders() { riders.Clear(); }
    public void AddRider(string bib, string name, string country, string speed, string gap, string team, int tone, bool me, bool mate) {
        riders.Add(new RiderRow { Bib = bib, Name = name, Country = country, Speed = speed, Gap = gap, Team = team, Tone = tone, Me = me, Mate = mate });
    }
    public void ClearResults() { results.Clear(); }
    public void AddResult(string pos, string name, string country, string time, bool me) { results.Add(new ResultRow { Pos = pos, Name = name, Country = country, Time = time, Me = me }); }

    // ---- map: meters east (x) and north (z) ----
    StreamGeometry road;
    readonly List<Point> trail = new List<Point>();
    double meX = double.NaN, meZ = double.NaN, heading;
    double[] otherX = new double[0], otherZ = new double[0];
    bool[] otherMate = new bool[0];
    public double MapMetersAcross = 1400;

    public void SetRoute(double[] xs, double[] zs) {
        mapDirty = true; bgDirty = true;
        if (xs == null || zs == null || xs.Length < 2) { road = null; return; }
        StreamGeometry g = new StreamGeometry();
        using (StreamGeometryContext c = g.Open()) {
            c.BeginFigure(new Point(xs[0], zs[0]), false, false);
            for (int i = 1; i < xs.Length; i++) c.LineTo(new Point(xs[i], zs[i]), true, true);
        }
        g.Freeze();
        road = g;
    }
    public void ClearTrail() { trail.Clear(); meX = double.NaN; motion.Reset(); mapDirty = true; }
    // Without a route file: a point "meters" along the road from you, read on your own trail.
    // Behind: back along the trail. Ahead: on an earlier lap of the trail passing near you, else straight on (250 m at most).
    public double[] PointFromMe(double meters) {
        if (double.IsNaN(meX) || trail.Count < 2) return null;
        int last = trail.Count - 1;
        if (meters <= 0) return Walk(last, -meters, -1);
        int best = -1; double bd = 25;
        for (int i = 0; i < last; i++) {
            if (Along(i, last) < 300) break;
            double dd = Dist(trail[i], meX, meZ);
            if (dd < bd) { bd = dd; best = i; }
        }
        if (best >= 0) { double[] q = Walk(best, meters, 1); if (q != null) return q; }
        if (meters > 250) return null;
        return new[] { meX + Math.Sin(heading) * meters, meZ + Math.Cos(heading) * meters };
    }
    double Along(int a, int b) { double t = 0; for (int i = a; i < b && t < 1e9; i++) t += Dist(trail[i], trail[i + 1].X, trail[i + 1].Y); return t; }
    double[] Walk(int from, double meters, int dir) {
        double left = meters;
        for (int i = from; i + dir >= 0 && i + dir < trail.Count; i += dir) {
            double seg = Dist(trail[i], trail[i + dir].X, trail[i + dir].Y);
            if (seg >= left) { double k = seg <= 0 ? 0 : left / seg; return new[] { trail[i].X + (trail[i + dir].X - trail[i].X) * k, trail[i].Y + (trail[i + dir].Y - trail[i].Y) * k }; }
            left -= seg;
        }
        return null;
    }


    // ---- the minimap: drawn here into a scene when something changes (4 times a second while riding), shown
    // smoothly by its own window (TpvMapWindow). While editing, or without that window, drawn in this layer. ----
    public bool MapOff = true;
    public bool SmoothMap = true;
    // How old the next position given to SetMe is, in seconds (the game wrote it that long ago).
    public double SampleAge;
    readonly TpvMapMotion motion = new TpvMapMotion();
    readonly TpvMapPainter layerPainter = new TpvMapPainter();
    TpvMapWindow mapWin;
    TpvMapScene mapScene;
    bool mapDirty = true, layerDrawn, bgDirty = true, bgSat;
    Drawing bgDrawing;
    double bgX, bgZ, bgHalf;
    double othersBaseX, othersBaseZ;
    readonly DrawingVisual mapLayer = new DrawingVisual();
    DispatcherTimer mapTimer;
    public void StartMapWindow() { if (mapWin == null && !MapOff) mapWin = new TpvMapWindow(motion); }
    void MapTick(object sender, EventArgs e) {
        if (!IsVisible) { if (mapWin != null) mapWin.Hide(); return; }
        RedrawMap();
    }
    void RedrawMap() {
        bool show = !MapOff && Show[6] && !Shrunk && ActualWidth >= 100 && ActualHeight >= 100;
        bool rebuilt = false;
        if (show && (mapDirty || mapScene == null)) { mapScene = BuildMapScene(); mapDirty = false; rebuilt = true; }
        bool own = show && IsVisible && mapWin != null && !mapWin.Failed && !Editing && PresentationSource.FromVisual(this) != null;
        if (own) {
            Rect b = Bounds[6];
            b.Inflate(2, 2);
            Point tl = PointToScreen(b.TopLeft), br = PointToScreen(b.BottomRight);
            Matrix toDev = mat[6];
            toDev.Translate(-b.Left, -b.Top);
            toDev.Scale((br.X - tl.X) / b.Width, (br.Y - tl.Y) / b.Height);
            toDev.Translate(tl.X - Math.Round(tl.X), tl.Y - Math.Round(tl.Y));
            mapWin.Show(mapScene, (int)Math.Round(tl.X), (int)Math.Round(tl.Y), (int)Math.Ceiling(br.X - tl.X) + 1, (int)Math.Ceiling(br.Y - tl.Y) + 1, toDev);
            if (layerDrawn) { using (mapLayer.RenderOpen()) { } layerDrawn = false; }
            return;
        }
        if (mapWin != null) mapWin.Hide();
        if (!show) { if (layerDrawn) { using (mapLayer.RenderOpen()) { } layerDrawn = false; } return; }
        // In this layer: still while editing (only when it changed), moving otherwise.
        if (Editing && layerDrawn && !rebuilt) return;
        using (DrawingContext dc = mapLayer.RenderOpen()) layerPainter.Paint(dc, mapScene, motion, mat[6]);
        layerDrawn = true;
    }
    static Drawing FrozenDrawing(DrawingGroup g) { if (g.CanFreeze) g.Freeze(); return g; }
    public void SetMe(double x, double z) {
        if (double.IsNaN(x) || double.IsNaN(z)) { if (!double.IsNaN(meX)) { meX = double.NaN; motion.Reset(); mapDirty = true; } SampleAge = 0; return; }
        if (!double.IsNaN(meX) && Math.Abs(x - meX) + Math.Abs(z - meZ) < 0.01) { SampleAge = 0; return; }
        if (!double.IsNaN(meX) && Math.Abs(x - meX) + Math.Abs(z - meZ) > 80) { trail.Clear(); motion.Reset(); }
        meX = x; meZ = z;
        if (trail.Count == 0 || Dist(trail[trail.Count - 1], x, z) >= 3) { trail.Add(new Point(x, z)); if (trail.Count > 3000) trail.RemoveRange(0, 500); }
        // Heading: from the last 15 m ridden.
        for (int i = trail.Count - 2; i >= 0; i--) {
            if (Dist(trail[i], x, z) >= 15) { heading = Math.Atan2(x - trail[i].X, z - trail[i].Y); break; }
        }
        motion.Add(x, z, heading, SampleAge);
        SampleAge = 0;
        mapDirty = true;
    }
    static double Dist(Point p, double x, double z) { return Math.Sqrt((p.X - x) * (p.X - x) + (p.Y - z) * (p.Y - z)); }
    // ---- satellite background: the game's own picture tiles (tiles\map and tiles\tex under its data folder),
    // z / x / y.raw like web map tiles, 512 x 512 RGB565, first row = south. Only the places the game has loaded.
    public string TileRoot;
    public bool Satellite = true;
    double origLat = double.NaN, origLon;
    const double Mpd = 6371000 * Math.PI / 180;
    static readonly Brush SatDim = B("#000000", 95);
    // Where map meter (0, 0) is: the route file's reference point, or where your own trail started.
    public void SetMapOrigin(double lat, double lon) { if (lat != origLat || lon != origLon) bgDirty = true; origLat = lat; origLon = lon; }
    sealed class Tile { public volatile BitmapSource Img; public bool Missing; public long Used; public string Path; public int Px; }
    readonly Dictionary<string, Tile> tiles = new Dictionary<string, Tile>();
    readonly Queue<Tile> toLoad = new Queue<Tile>();
    bool loaderBusy;
    long useTick;

    Tile GetTile(string folder, int z, int x, int y) {
        string key = folder + "/" + z + "/" + x + "/" + y;
        Tile t;
        if (tiles.TryGetValue(key, out t)) { t.Used = ++useTick; return t; }
        string path = System.IO.Path.Combine(TileRoot, folder, z.ToString(Inv), x.ToString(Inv), y.ToString(Inv) + ".raw");
        bool exists = false;
        try { exists = File.Exists(path); } catch { }
        // Every tile ends up about 3.4 m per pixel: finer zoom levels are shrunk while loaded.
        t = new Tile { Used = ++useTick, Missing = !exists, Path = path, Px = z > 14 ? 512 >> Math.Min(3, z - 14) : 512 };
        tiles[key] = t;
        if (exists) {
            lock (toLoad) {
                toLoad.Enqueue(t);
                if (!loaderBusy) { loaderBusy = true; ThreadPool.QueueUserWorkItem(LoadTiles); }
            }
        }
        if (tiles.Count > 700) {
            List<KeyValuePair<string, Tile>> all = new List<KeyValuePair<string, Tile>>(tiles);
            all.Sort((a, b) => a.Value.Used.CompareTo(b.Value.Used));
            for (int i = 0; i < 250; i++) tiles.Remove(all[i].Key);
        }
        return t;
    }

    void LoadTiles(object state) {
        int done = 0;
        while (true) {
            Tile t;
            lock (toLoad) { if (toLoad.Count == 0) { loaderBusy = false; break; } t = toLoad.Dequeue(); }
            try {
                byte[] raw = File.ReadAllBytes(t.Path);
                if (raw.Length != 512 * 512 * 2) { t.Missing = true; continue; }
                int n = t.Px, f = 512 / n;
                byte[] px = new byte[n * n * 4];
                for (int row = 0; row < n; row++) {
                    for (int col = 0; col < n; col++) {
                        int r = 0, g = 0, b = 0;
                        for (int dy = 0; dy < f; dy++) {
                            int o = ((row * f + dy) * 512 + col * f) * 2;
                            for (int dx = 0; dx < f; dx++, o += 2) {
                                int v = raw[o] | (raw[o + 1] << 8);
                                r += (v >> 11) & 31; g += (v >> 5) & 63; b += v & 31;
                            }
                        }
                        int cnt = f * f, q = (row * n + col) * 4;
                        px[q] = (byte)(b * 255 / (31 * cnt)); px[q + 1] = (byte)(g * 255 / (63 * cnt)); px[q + 2] = (byte)(r * 255 / (31 * cnt)); px[q + 3] = 255;
                    }
                }
                BitmapSource img = BitmapSource.Create(n, n, 96, 96, PixelFormats.Bgr32, null, px, n * 4);
                img.Freeze();
                t.Img = img;
            } catch { t.Missing = true; }
            if (++done % 6 == 0) Dispatcher.BeginInvoke(new Action(() => { bgDirty = true; InvalidateVisual(); }));
        }
        Dispatcher.BeginInvoke(new Action(() => { bgDirty = true; InvalidateVisual(); }));
    }

    static readonly string[] TileFolders = { "map", "tex" };
    static readonly int[] TileZooms = { 14, 15, 16, 13, 12, 11 };
    static double TileLon(int x, int z) { return x / Math.Pow(2, z) * 360 - 180; }
    static double TileLat(int y, int z) { double n = Math.PI * (1 - 2 * y / Math.Pow(2, z)); return Math.Atan(Math.Sinh(n)) * 180 / Math.PI; }

    // Draws, in map meters, the pictures around (meX, meZ) within radius meters: zoom 14 if the game has it,
    // else its finer tiles, else a coarser tile under them.
    void DrawSatellite(DrawingContext dc, double radius) {
        double cosO = Math.Cos(origLat * Math.PI / 180);
        double lat = origLat + meZ / Mpd, lon = origLon + meX / (Mpd * cosO);
        double dLat = radius / Mpd, dLon = radius / (Mpd * Math.Cos(lat * Math.PI / 180));
        double n14 = Math.Pow(2, 14);
        Func<double, int> tx = lo => (int)Math.Floor((lo + 180) / 360 * n14);
        Func<double, int> ty = la => { double r = la * Math.PI / 180; return (int)Math.Floor((1 - Math.Log(Math.Tan(r) + 1 / Math.Cos(r)) / Math.PI) / 2 * n14); };
        int x0 = tx(lon - dLon), x1 = tx(lon + dLon), y0 = ty(lat + dLat), y1 = ty(lat - dLat);
        if (x1 - x0 > 6 || y1 - y0 > 6) return;
        List<int[]> draw = new List<int[]>();
        HashSet<string> seen = new HashSet<string>();
        for (int x = x0; x <= x1; x++) {
            for (int y = y0; y <= y1; y++) {
                foreach (int z in TileZooms) {
                    bool full = false;
                    for (int fi = 0; fi < 2 && !full; fi++) {
                        if (z >= 14) {
                            int c = 1 << (z - 14), found = 0;
                            for (int i = 0; i < c; i++) for (int j = 0; j < c; j++) {
                                Tile tt = GetTile(TileFolders[fi], z, x * c + i, y * c + j);
                                if (!tt.Missing) { found++; if (seen.Add(fi + "/" + z + "/" + (x * c + i) + "/" + (y * c + j))) draw.Add(new[] { z, fi, x * c + i, y * c + j }); }
                            }
                            if (found == c * c) full = true;
                        } else {
                            int sh = 14 - z;
                            Tile tt = GetTile(TileFolders[fi], z, x >> sh, y >> sh);
                            if (!tt.Missing) { full = true; if (seen.Add(fi + "/" + z + "/" + (x >> sh) + "/" + (y >> sh))) draw.Add(new[] { z, fi, x >> sh, y >> sh }); }
                        }
                    }
                    if (full) break;
                }
            }
        }
        // Coarse first, finer on top.
        draw.Sort((a, b) => a[0].CompareTo(b[0]));
        foreach (int[] e in draw) {
            Tile tt = GetTile(TileFolders[e[1]], e[0], e[2], e[3]);
            BitmapSource img = tt.Img;
            if (img == null) continue;
            int z = e[0];
            double xw = (TileLon(e[2], z) - origLon) * Mpd * cosO, xe = (TileLon(e[2] + 1, z) - origLon) * Mpd * cosO;
            double zn = (TileLat(e[3], z) - origLat) * Mpd, zs = (TileLat(e[3] + 1, z) - origLat) * Mpd;
            // A hair larger, so no seam shows between tiles.
            dc.DrawImage(img, new Rect(xw - 0.3, zs - 0.3, xe - xw + 0.6, zn - zs + 0.6));
        }
        dc.DrawRectangle(SatDim, null, new Rect(meX - radius, meZ - radius, 2 * radius, 2 * radius));
    }

    // ---- the game's own made-up worlds, drawn from its files (worldmap folder, built on this PC) ----
    sealed class World { public string Png, Roads; public double Lat, Lon, Half; public BitmapSource Img; public StreamGeometry Net; public bool Tried; }
    readonly List<World> worlds = new List<World>();
    public void AddWorld(string png, string roads, double lat, double lon, double half) { worlds.Add(new World { Png = png, Roads = roads, Lat = lat, Lon = lon, Half = half }); }
    World WorldHere() {
        if (double.IsNaN(origLat) || double.IsNaN(meX)) return null;
        double lat = origLat + meZ / Mpd, lon = origLon + meX / (Mpd * Math.Cos(origLat * Math.PI / 180));
        foreach (World w in worlds) {
            double dx = (lon - w.Lon) * Mpd * Math.Cos(w.Lat * Math.PI / 180), dz = (lat - w.Lat) * Mpd;
            if (Math.Abs(dx) < w.Half && Math.Abs(dz) < w.Half) return w;
        }
        return null;
    }
    static void LoadWorld(World w) {
        w.Tried = true;
        try {
            BitmapImage bi = new BitmapImage();
            bi.BeginInit(); bi.CacheOption = BitmapCacheOption.OnLoad; bi.UriSource = new Uri(w.Png); bi.EndInit();
            // Stored north up; the map's meters go north up too, so the picture is turned upside down once here.
            TransformedBitmap tb = new TransformedBitmap(bi, new ScaleTransform(1, -1));
            tb.Freeze();
            w.Img = tb;
        } catch { }
        try {
            StreamGeometry g = new StreamGeometry();
            using (StreamGeometryContext c = g.Open()) {
                foreach (string line in File.ReadLines(w.Roads)) {
                    string[] q = line.Trim().Split(' ');
                    if (q.Length < 4) continue;
                    c.BeginFigure(new Point(double.Parse(q[0], Inv), double.Parse(q[1], Inv)), false, false);
                    for (int i = 2; i + 1 < q.Length; i += 2) c.LineTo(new Point(double.Parse(q[i], Inv), double.Parse(q[i + 1], Inv)), true, true);
                }
            }
            g.Freeze();
            w.Net = g;
        } catch { }
    }
    // Draws the world under you (picture, then all its roads like the game's map). False when you are not in one.
    bool DrawWorld(DrawingContext dc, double px) {
        World w = WorldHere();
        if (w == null) return false;
        if (!w.Tried) LoadWorld(w);
        double ox = (w.Lon - origLon) * Mpd * Math.Cos(origLat * Math.PI / 180), oz = (w.Lat - origLat) * Mpd;
        // Open sea around the island's square.
        dc.DrawRectangle(B("#1C5696"), null, new Rect(ox - 4 * w.Half, oz - 4 * w.Half, 8 * w.Half, 8 * w.Half));
        if (w.Img != null) dc.DrawImage(w.Img, new Rect(ox - w.Half, oz - w.Half, 2 * w.Half, 2 * w.Half));
        if (w.Net != null) {
            dc.PushTransform(new TranslateTransform(ox, oz));
            dc.DrawGeometry(null, new Pen(B("#000000", 90), 11 * px) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, w.Net);
            dc.DrawGeometry(null, new Pen(B("#3E4148"), 8 * px) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, w.Net);
            dc.Pop();
        }
        return true;
    }
    // The route you are on and what is left of it, top left of the map.
    public string MapTitle, MapSub;

    public void SetOthers(double[] xs, double[] zs, bool[] mates) { otherX = xs ?? new double[0]; otherZ = zs ?? new double[0]; otherMate = mates ?? new bool[otherX.Length]; othersBaseX = meX; othersBaseZ = meZ; mapDirty = true; }

    // ---- road profile at the bottom ----
    double[] profH, profS; double profPast, profAhead;
    double[] markM = new double[0]; string[] markName = new string[0];
    public string ProfileText;
    public void SetProfile(double[] heights, double[] slopes, double past, double ahead) { profH = heights; profS = slopes; profPast = past; profAhead = ahead; }
    public void SetMarks(double[] meters, string[] names) { markM = meters ?? new double[0]; markName = names ?? new string[0]; }

    // Folded by its reduce button (user): only a small pill at the top, until SHOW. Not while editing or waiting.
    public bool Collapsed;
    bool Shrunk { get { return Collapsed && !Editing && !Waiting; } }
    public void Refresh() {
        drawVersion++;
        mapDirty = true;
        for (int m = 0; m < Modules; m++) {
            if (hosted[m] == null) continue;
            Visibility v = Show[m] && !(Waiting && !Editing) && !Shrunk ? Visibility.Visible : Visibility.Collapsed;
            if (hosted[m].Visibility != v) hosted[m].Visibility = v;
            hosted[m].Opacity = Live || Editing ? 1 : 0.55;
        }
        if (!Editing) Cursor = null;
        Relayout();
    }
    void Relayout() { InvalidateMeasure(); InvalidateArrange(); InvalidateVisual(); }

    // ---- taking what the widget handed over (TpvHudLink.Take) ----
    public string ApplyError;
    public int Applied;
    public long LayoutSent;
    public void Apply(TpvHudUpdate u) {
        if (u == null) return;
        TpvHudData d = u.Data;
        if (d != null) {
            // Not while a part is being dragged on the game, nor before the widget has taken the last change made
            // on the HUD: the HUD has the newest place.
            if (!Dragging && d.LayoutSeq >= LayoutSent) {
                Array.Copy(d.Show, Show, Math.Min(d.Show.Length, Modules)); Array.Copy(d.Size, Size, Math.Min(d.Size.Length, Modules));
                Array.Copy(d.SizeW, SizeW, Math.Min(d.SizeW.Length, Modules)); Array.Copy(d.SizeH, SizeH, Math.Min(d.SizeH.Length, Modules));
                Array.Copy(d.OffX, OffX, Math.Min(d.OffX.Length, Modules)); Array.Copy(d.OffY, OffY, Math.Min(d.OffY.Length, Modules));
            }
            Live = d.Live;
            AlertText = d.AlertText; AlertSub = d.AlertSub; AlertFast = d.AlertFast;
            PhraseText = d.PhraseText; if (d.PhraseBrush != null) PhraseBrush = d.PhraseBrush;
            BoxLabel = d.BoxLabel; BoxValue = d.BoxValue; BoxNote = d.BoxNote;
            StatLabels = d.StatLabels; StatValues = d.StatValues; StatUnits = d.StatUnits;
            StripLabels = d.StripLabels; StripValues = d.StripValues; StripUnits = d.StripUnits;
            StripWatch = d.StripWatch ?? ""; StripEvent = d.StripEvent ?? "";
            InfoLabels = d.InfoLabels ?? new string[0]; InfoValues = d.InfoValues ?? new string[0];
            Array.Copy(d.Retired, Retired, Math.Min(d.Retired.Length, Modules));
            Hr = d.Hr; HrSub = d.HrSub; Power = d.Power; PowerSub = d.PowerSub; Cadence = d.Cadence; CadenceSub = d.CadenceSub;
            PowerNow = d.PowerNow; Ftp = d.Ftp; HrNow = d.HrNow; HrMax = d.HrMax; WbalPct = d.WbalPct; WbalText = d.WbalText;
            WindFrom = d.WindFrom; WindKmh = d.WindKmh; SlopeNow = d.SlopeNow;
            Waiting = d.Waiting; WaitText = d.WaitText;
            BarWbal = d.BarWbal; BarDraft = d.BarDraft; BarBrake = d.BarBrake;
            BestLabels = d.BestLabels; BestDate = d.BestDate; BestRef = d.BestRef; BestRide = d.BestRide; BestNow = d.BestNow; BestRecord = d.BestRecord; BestNote = d.BestNote;
            ClimbOn = d.ClimbOn; ClimbIn = d.ClimbIn; ClimbDist = d.ClimbDist; ClimbLen = d.ClimbLen; ClimbAvg = d.ClimbAvg; ClimbGain = d.ClimbGain; ClimbMax = d.ClimbMax;
            ClimbNext = d.ClimbNext; ClimbDone = d.ClimbDone; ClimbStep = d.ClimbStep; ClimbEta = d.ClimbEta; ClimbWatts = d.ClimbWatts; ClimbSlopes = d.ClimbSlopes ?? new double[0];
            groups.Clear();
            foreach (TpvHudData.Group g in d.Groups) groups.Add(new GroupRow { Label = g.Label, Sub = g.Sub, Size = g.Size, Mine = g.Mine, After = g.After, Trend = g.Trend, Tone = g.Tone, Leader = g.Leader });
            GroupsTop = d.GroupsTop;
            results.Clear();
            foreach (TpvHudData.Result r in d.Results) results.Add(new ResultRow { Pos = r.Pos, Name = r.Name, Country = r.Country, Time = r.Time, Me = r.Me });
            ResultsFooter = d.ResultsFooter;
            SetProfile(d.ProfH, d.ProfS, d.ProfPast, d.ProfAhead); SetMarks(d.MarkM, d.MarkName); ProfileText = d.ProfileText;
        }
        foreach (TpvHudLink.DialCall c in u.Calls) {
            if (c.Module < 0 || c.Module >= Modules || hosted[c.Module] == null) continue;
            try { CallOn(hosted[c.Module], c.Method, c.Args); }
            catch (Exception e) { ApplyError = c.Method + " on " + c.Module + ": " + (e.InnerException ?? e).Message; }
        }
        if (d != null) { Refresh(); Applied++; }
        if (u.HasBar) SetDraftBrake(u.BarDraft, u.BarBrake, u.BarEstimated);
    }
    static readonly Dictionary<string, MethodInfo> dialMethods = new Dictionary<string, MethodInfo>();
    static void CallOn(object target, string name, object[] args) {
        Type t = target.GetType();
        string key = t.FullName + "." + name + "/" + args.Length;
        MethodInfo mi;
        if (!dialMethods.TryGetValue(key, out mi)) {
            foreach (MethodInfo m in t.GetMethods(BindingFlags.Public | BindingFlags.Instance)) if (m.Name == name && m.GetParameters().Length == args.Length) { mi = m; break; }
            dialMethods[key] = mi;
        }
        if (mi == null) throw new MissingMethodException(key);
        ParameterInfo[] ps = mi.GetParameters();
        object[] a = new object[args.Length];
        for (int i = 0; i < a.Length; i++) {
            Type pt = ps[i].ParameterType;
            object v = args[i];
            if (v == null) a[i] = pt.IsValueType ? Activator.CreateInstance(pt) : null;
            else if (pt.IsInstanceOfType(v)) a[i] = v;
            else a[i] = Convert.ChangeType(v, pt, Inv);
        }
        mi.Invoke(target, a);
    }

    // ---- gauges of the widget, shown as HUD modules 11 to 14 ----
    static readonly double[] HostW = { 320, 240, 240, 236 }, HostH = { 168, 168, 168, 88 };
    readonly FrameworkElement[] hosted = new FrameworkElement[Modules];
    readonly System.Windows.Size[] hostedSize = new System.Windows.Size[Modules];
    readonly List<Visual> kids = new List<Visual>();
    // Frames and names of the modules while they are moved, above everything.
    readonly DrawingVisual editLayer = new DrawingVisual();
    public TpvHud() {
        kids.Add(mapLayer); AddVisualChild(mapLayer);
        kids.Add(barLayer); AddVisualChild(barLayer);
        kids.Add(editLayer); AddVisualChild(editLayer);
        // Only places the map's window and redraws its scene when something changed: the window moves it itself.
        mapTimer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(100) };
        mapTimer.Tick += MapTick;
        mapTimer.Start();
    }
    public void Host(int m, FrameworkElement e) {
        if (m < 11 || m >= Modules || e == null || hosted[m] != null) return;
        hosted[m] = e;
        hostedSize[m] = new System.Windows.Size(HostW[m - 11], HostH[m - 11]);
        if (m == 14) { FieldInfo f = e.GetType().GetField("NoTitle"); if (f != null) f.SetValue(e, true); }
        e.Visibility = Show[m] ? Visibility.Visible : Visibility.Collapsed;
        kids.Insert(kids.Count - 1, e);
        AddVisualChild(e);
        InvalidateMeasure();
    }
    protected override int VisualChildrenCount { get { return kids.Count; } }
    protected override Visual GetVisualChild(int i) { return kids[i]; }
    protected override System.Windows.Size MeasureOverride(System.Windows.Size available) {
        for (int m = 0; m < Modules; m++) if (hosted[m] != null) hosted[m].Measure(hostedSize[m]);
        return new System.Windows.Size(0, 0);
    }
    protected override System.Windows.Size ArrangeOverride(System.Windows.Size final) {
        Layout(final.Width, final.Height);
        for (int m = 0; m < Modules; m++) {
            if (hosted[m] == null) continue;
            hosted[m].Arrange(new Rect(hostedSize[m]));
            hosted[m].RenderTransform = new MatrixTransform(mat[m]);
        }
        return final;
    }

    // ---- moving the modules with the mouse (only while Editing; the HUD is click-through otherwise) ----
    // Drag inside = move; drag the right edge = width, the bottom edge = height, the corner = both.
    public bool Editing;
    public event EventHandler Moved, Resized, ShowChanged, SelectedChanged, Done, MenuAsked, RiderClicked;
    // Nearest riders: the line clicked and the watched rider's line.
    public int ClickedRow = -1, MeRow = -1;
    int hoverRow = -1;
    static readonly Pen HoverPen = FrozenPen(B("#FFD54A"), 2.5, false);
    public void ClearHover() { if (hoverRow >= 0) { hoverRow = -1; InvalidateVisual(); } }
    int RiderAt(Point p) {
        if (!Show[8] || riders.Count == 0) return -1;
        Matrix inv = mat[8];
        if (!inv.HasInverse) return -1;
        inv.Invert();
        Point q = inv.Transform(p);
        if (q.X < 1627 || q.X > 1905) return -1;
        int i = (int)Math.Floor((q.Y - 392) / 56);
        return i >= 0 && i < riders.Count ? i : -1;
    }
    // The nearest riders' list on screen, in screen pixels (left, top, right, bottom), or null.
    public int[] RidersScreen() {
        if (!Show[8] || riders.Count == 0 || PresentationSource.FromVisual(this) == null) return null;
        Rect b = Bounds[8];
        Point a = PointToScreen(b.TopLeft), c = PointToScreen(b.BottomRight);
        return new[] { (int)a.X, (int)a.Y, (int)c.X, (int)c.Y };
    }
    // The part the menu edits: the last one clicked on the game.
    public int Selected = -1;
    int drag = -1, hover = -1, ghostHover = -1, dragMode;
    Rect doneRect = Rect.Empty, menuRect = Rect.Empty;
    // The menu button: in the panel's design space (infoMenu), on the waiting pill (waitMenu); MenuHot = where it is now.
    Rect infoMenu = Rect.Empty, waitMenu = Rect.Empty;
    public Rect MenuHot { get; private set; }
    // The reduce button in the panel (infoShrink), or SHOW on the folded pill; ShrinkHot = where it is now.
    Rect infoShrink = Rect.Empty, shrunkShow = Rect.Empty, shrunkMenu = Rect.Empty;
    public Rect ShrinkHot { get; private set; }
    void Select(int m) { if (Selected != m) { Selected = m; Fire(SelectedChanged); } }
    // A hidden part under the mouse (shown as a dashed frame while editing).
    int GhostAt(Point p) {
        for (int m = Modules - 1; m >= 0; m--) { if (Show[m] || Retired[m]) continue; Rect r = Bounds[m]; if (r.Width >= 4 && r.Height >= 4 && r.Contains(p)) return m; }
        return -1;
    }
    void SetShown(int m, bool on) { Show[m] = on; Select(m); Refresh(); Fire(ShowChanged); }
    protected override void OnPreviewMouseRightButtonDown(MouseButtonEventArgs e) {
        if (!Editing) return;
        e.Handled = true;
        Point p = e.GetPosition(this);
        int m = ModuleAt(p);
        if (m >= 0) { SetShown(m, false); return; }
        int g = GhostAt(p);
        if (g >= 0) SetShown(g, true);
    }
    protected override void OnPreviewMouseRightButtonUp(MouseButtonEventArgs e) { if (Editing) e.Handled = true; }
    Point dragFrom;
    double dragX, dragY, dragW, dragH;
    Rect dragBounds;
    void Fire(EventHandler h) { if (h != null) h(this, EventArgs.Empty); }
    int ModuleAt(Point p) {
        for (int m = Modules - 1; m >= 0; m--) { if (!Show[m] || (gaugesIn && (m == 11 || m == 17)) || (m == 18 && ClimbInBanner)) continue; Rect r = Bounds[m]; r.Inflate(6, 6); if (r.Contains(p)) return m; }
        return -1;
    }
    static int EdgeAt(Rect r, Point p) {
        int mode = 0;
        if (Math.Abs(p.X - r.Right) <= 14 && p.Y >= r.Top - 6 && p.Y <= r.Bottom + 6) mode |= 1;
        if (Math.Abs(p.Y - r.Bottom) <= 14 && p.X >= r.Left - 6 && p.X <= r.Right + 6) mode |= 2;
        return mode;
    }
    static Cursor CursorFor(int mode) { return mode == 3 ? Cursors.SizeNWSE : mode == 1 ? Cursors.SizeWE : mode == 2 ? Cursors.SizeNS : Cursors.SizeAll; }
    protected override void OnPreviewMouseLeftButtonDown(MouseButtonEventArgs e) {
        if (!Editing) {
            int row = RiderAt(e.GetPosition(this));
            if (row >= 0) { ClickedRow = row; MeRow = riders.FindIndex(x => x.Me); e.Handled = true; Fire(RiderClicked); }
            return;
        }
        e.Handled = true;
        Point p = e.GetPosition(this);
        if (doneRect.Contains(p)) { Fire(Done); return; }
        if (menuRect.Contains(p)) { Fire(MenuAsked); return; }
        int m = ModuleAt(p);
        if (m < 0) { int g = GhostAt(p); if (g >= 0) SetShown(g, true); return; }
        Select(m);
        if (e.ClickCount == 2) {
            // Double-click: back to its usual place and shape.
            OffX[m] = 0; OffY[m] = 0; SizeW[m] = 1; SizeH[m] = 1; drag = -1;
            Relayout();
            Fire(Moved);
            return;
        }
        drag = m; dragMode = m == 2 ? 0 : EdgeAt(Bounds[m], p); dragFrom = p; dragBounds = Bounds[m];
        dragX = OffX[m]; dragY = OffY[m]; dragW = SizeW[m]; dragH = SizeH[m];
        CaptureMouse();
        InvalidateVisual();
    }
    protected override void OnPreviewMouseMove(MouseEventArgs e) {
        if (!Editing) { int row = RiderAt(e.GetPosition(this)); Cursor = row >= 0 ? Cursors.Hand : null; if (row != hoverRow) { hoverRow = row; InvalidateVisual(); } return; }
        Point p = e.GetPosition(this);
        if (drag < 0) {
            int m = ModuleAt(p);
            int g = m < 0 && !doneRect.Contains(p) ? GhostAt(p) : -1;
            Cursor = doneRect.Contains(p) || menuRect.Contains(p) || g >= 0 ? Cursors.Hand : m < 0 ? null : CursorFor(m == 2 ? 0 : EdgeAt(Bounds[m], p));
            if (m != hover || g != ghostHover) { hover = m; ghostHover = g; InvalidateVisual(); }
            return;
        }
        double w = ActualWidth, h = ActualHeight, s = ScaleFor(w, h);
        if (s <= 0) return;
        if (dragMode == 0) {
            OffX[drag] = Math.Round(Math.Max(-RefW, Math.Min(RefW, dragX + (p.X - dragFrom.X) / s)));
            OffY[drag] = Math.Round(Math.Max(-RefH, Math.Min(RefH, dragY + (p.Y - dragFrom.Y) / s)));
        } else {
            // The left and top edges stay where they are.
            if ((dragMode & 1) != 0) SizeW[drag] = Math.Round(Math.Max(0.4, Math.Min(3, dragW * Math.Max(20, dragBounds.Width + p.X - dragFrom.X) / Math.Max(1, dragBounds.Width))), 2);
            if ((dragMode & 2) != 0) SizeH[drag] = Math.Round(Math.Max(0.4, Math.Min(3, dragH * Math.Max(16, dragBounds.Height + p.Y - dragFrom.Y) / Math.Max(1, dragBounds.Height))), 2);
            Layout(w, h);
            if ((dragMode & 1) != 0) OffX[drag] += (dragBounds.Left - Bounds[drag].Left) / s;
            if ((dragMode & 2) != 0) OffY[drag] += (dragBounds.Top - Bounds[drag].Top) / s;
        }
        Relayout();
    }
    protected override void OnPreviewMouseLeftButtonUp(MouseButtonEventArgs e) {
        if (drag < 0) return;
        drag = -1;
        e.Handled = true;
        ReleaseMouseCapture();
        InvalidateVisual();
        Fire(Moved);
    }
    protected override void OnLostMouseCapture(MouseEventArgs e) {
        base.OnLostMouseCapture(e);
        if (drag >= 0) { drag = -1; InvalidateVisual(); }
    }
    // The mouse wheel no longer changes a size (user's choice): sizes are set in the widget's HUD menu.
    public bool WheelSizes;
    protected override void OnPreviewMouseWheel(MouseWheelEventArgs e) {
        if (!WheelSizes) return;
        if (!Editing) return;
        e.Handled = true;
        int m = ModuleAt(e.GetPosition(this));
        if (m < 0 || m == 2) return;
        Select(m);
        Size[m] = Math.Round(Math.Max(0.5, Math.Min(2.0, Size[m] + (e.Delta > 0 ? 0.05 : -0.05))), 2);
        Relayout();
        if (Resized != null) Resized(this, EventArgs.Empty);
    }

    // ---- drawing helpers ----
    static FormattedText Ft(string s, double size, Brush b, Typeface t) {
#pragma warning disable 618
        return new FormattedText(s ?? "", Inv, FlowDirection.LeftToRight, t, size, b);
#pragma warning restore 618
    }
    // align: 0 left, 1 center, 2 right; shrinks the text to fit maxWidth. Returns the width drawn.
    static double Text(DrawingContext dc, string s, double x, double y, double size, Brush b, Typeface t, int align = 0, double maxWidth = 0) {
        if (string.IsNullOrEmpty(s)) return 0;
        FormattedText f = Ft(s, size, b, t);
        if (maxWidth > 0 && f.WidthIncludingTrailingWhitespace > maxWidth) { double h0 = f.Height; f = Ft(s, Math.Max(6, size * maxWidth / f.WidthIncludingTrailingWhitespace), b, t); y += (h0 - f.Height) / 2; }
        double w = f.WidthIncludingTrailingWhitespace;
        double left = align == 0 ? x : align == 1 ? x - w / 2 : x - w;
        dc.DrawText(f, new Point(left, y));
        return w;
    }
    // A value with its unit after it, right edge at x (align 2) or left edge (align 0) or centered (1).
    static void ValueUnit(DrawingContext dc, string value, string unit, double x, double baseline, double size, Brush b, int align, double maxWidth = 0) {
        FormattedText v = Ft(value ?? "--", size, b, Bold), u = Ft(string.IsNullOrEmpty(unit) ? "" : " " + unit, size * 0.55, Soft, Semi);
        double total = v.WidthIncludingTrailingWhitespace + u.WidthIncludingTrailingWhitespace, k = 1;
        if (maxWidth > 0 && total > maxWidth) {
            k = maxWidth / total;
            v = Ft(value ?? "--", size * k, b, Bold); u = Ft(string.IsNullOrEmpty(unit) ? "" : " " + unit, size * 0.55 * k, Soft, Semi);
            total = v.WidthIncludingTrailingWhitespace + u.WidthIncludingTrailingWhitespace;
        }
        double left = align == 0 ? x : align == 1 ? x - total / 2 : x - total;
        dc.DrawText(v, new Point(left, baseline - v.Baseline));
        dc.DrawText(u, new Point(left + v.WidthIncludingTrailingWhitespace, baseline - u.Baseline));
    }
    // ---- country flags, drawn (Windows shows no flag emoji) ----
    static readonly Dictionary<string, string> Flags = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) { { "ALB", "h #E41E20" }, { "ALG", "v #006233 #FFFFFF" }, { "AND", "v #10069F #FEDF00 #D0103A" }, { "ARE", "h #00732F #FFFFFF #000000" }, { "ARG", "h #74ACDF #FFFFFF #74ACDF" }, { "ARM", "h #D90012 #0033A0 #F2A800" }, { "AUS", "au #00008B #FFFFFF" }, { "AUT", "h #ED2939 #FFFFFF #ED2939" }, { "AZE", "h #00B5E2 #EF3340 #509E2F" }, { "BAN", "d #006A4E #F42A41 -0.05" }, { "BEL", "v #000000 #FDDA24 #EF3340" }, { "BGD", "d #006A4E #F42A41 -0.05" }, { "BGR", "h #FFFFFF #00966E #D62612" }, { "BLR", "h #C8313E #C8313E #4AA657" }, { "BOL", "h #D52B1E #F9E300 #007934" }, { "BRA", "bra" }, { "BUL", "h #FFFFFF #00966E #D62612" }, { "CAN", "can" }, { "CHE", "x #DA291C #FFFFFF" }, { "CHI", "cn #FFFFFF #D52B1E #0039A6" }, { "CHL", "cn #FFFFFF #D52B1E #0039A6" }, { "CHN", "chn" }, { "CIV", "v #F77F00 #FFFFFF #009E60" }, { "CMR", "v #007A5E #CE1126 #FCD116" }, { "COL", "h #FCD116 #FCD116 #003893 #CE1126" }, { "CRC", "h #002B7F #FFFFFF #CE1126 #CE1126 #FFFFFF #002B7F" }, { "CRI", "h #002B7F #FFFFFF #CE1126 #CE1126 #FFFFFF #002B7F" }, { "CRO", "h #FF0000 #FFFFFF #171796" }, { "CUB", "t #002A8F #FFFFFF #002A8F #FFFFFF #002A8F #CF142B" }, { "CYP", "h #FFFFFF" }, { "CZE", "t #FFFFFF #D7141A #11457E" }, { "DEN", "n #C8102E #FFFFFF" }, { "DEU", "h #000000 #DD0000 #FFCE00" }, { "DNK", "n #C8102E #FFFFFF" }, { "DZA", "v #006233 #FFFFFF" }, { "ECU", "h #FFDD00 #FFDD00 #034EA2 #EF3340" }, { "EGY", "h #CE1126 #FFFFFF #000000" }, { "ENG", "+ #FFFFFF #CE1124" }, { "ERI", "h #12AD2B #EA0437 #4189DD" }, { "ESP", "h #AA151B #F1BF00 #F1BF00 #AA151B" }, { "EST", "h #0072CE #000000 #FFFFFF" }, { "ETH", "h #078930 #FCDD09 #DA121A" }, { "FIN", "n #FFFFFF #002F6C" }, { "FRA", "v #0055A4 #FFFFFF #EF4135" }, { "FRO", "n #FFFFFF #0065BD #EF303E" }, { "GAB", "h #009E60 #FCD116 #3A75C4" }, { "GBR", "uj" }, { "GEO", "+ #FFFFFF #FF0000" }, { "GER", "h #000000 #DD0000 #FFCE00" }, { "GHA", "h #CE1126 #FCD116 #006B3F" }, { "GIN", "v #CE1126 #FCD116 #009460" }, { "GRC", "h #0D5EAF #FFFFFF #0D5EAF #FFFFFF #0D5EAF #FFFFFF #0D5EAF #FFFFFF #0D5EAF" }, { "GRE", "h #0D5EAF #FFFFFF #0D5EAF #FFFFFF #0D5EAF #FFFFFF #0D5EAF #FFFFFF #0D5EAF" }, { "GTM", "v #4997D0 #FFFFFF #4997D0" }, { "GUA", "v #4997D0 #FFFFFF #4997D0" }, { "HKG", "h #DE2910" }, { "HRV", "h #FF0000 #FFFFFF #171796" }, { "HUN", "h #CD2A3E #FFFFFF #436F4D" }, { "IDN", "h #FF0000 #FFFFFF" }, { "INA", "h #FF0000 #FFFFFF" }, { "IND", "h #FF9933 #FFFFFF #138808" }, { "IRI", "h #239F40 #FFFFFF #DA0000" }, { "IRL", "v #169B62 #FFFFFF #FF883E" }, { "IRN", "h #239F40 #FFFFFF #DA0000" }, { "ISL", "n #02529C #FFFFFF #DC1E35" }, { "ISR", "h #FFFFFF #0038B8 #FFFFFF #FFFFFF #0038B8 #FFFFFF" }, { "ITA", "v #009246 #FFFFFF #CE2B37" }, { "JPN", "d #FFFFFF #BC002D" }, { "KAZ", "d #00AFCA #FEC50C" }, { "KEN", "h #000000 #BB0000 #006600" }, { "KOR", "d #FFFFFF #CD2E3A" }, { "KSA", "h #006C35" }, { "LAT", "h #9E3039 #9E3039 #FFFFFF #9E3039 #9E3039" }, { "LIE", "h #002B7F #CE1126" }, { "LTU", "h #FDB913 #006A44 #C1272D" }, { "LUX", "h #EF3340 #FFFFFF #00A3E0" }, { "LVA", "h #9E3039 #9E3039 #FFFFFF #9E3039 #9E3039" }, { "MAR", "star #C1272D #006233" }, { "MAS", "cn #CC0001 #FFFFFF #010066" }, { "MCO", "h #CE1126 #FFFFFF" }, { "MDA", "v #0046AE #FFD200 #CC092F" }, { "MEX", "v #006847 #FFFFFF #CE1126" }, { "MGL", "v #C4272F #015197 #C4272F" }, { "MLI", "v #14B53A #FCD116 #CE1126" }, { "MLT", "v #FFFFFF #CF142B" }, { "MNG", "v #C4272F #015197 #C4272F" }, { "MON", "h #CE1126 #FFFFFF" }, { "MYS", "cn #CC0001 #FFFFFF #010066" }, { "NED", "h #AE1C28 #FFFFFF #21468B" }, { "NGA", "v #008751 #FFFFFF #008751" }, { "NLD", "h #AE1C28 #FFFFFF #21468B" }, { "NOR", "n #BA0C2F #FFFFFF #00205B" }, { "NZL", "au #00247D #CC142B" }, { "PAK", "v #FFFFFF #01411C #01411C #01411C" }, { "PAR", "h #D52B1E #FFFFFF #0038A8" }, { "PER", "v #D91023 #FFFFFF #D91023" }, { "PHI", "t #0038A8 #CE1126 #FFFFFF" }, { "PHL", "t #0038A8 #CE1126 #FFFFFF" }, { "PLW", "d #4AADD6 #FFDE00 -0.05" }, { "POL", "h #FFFFFF #DC143C" }, { "POR", "v #006600 #006600 #FF0000 #FF0000 #FF0000" }, { "PRT", "v #006600 #006600 #FF0000 #FF0000 #FF0000" }, { "PRY", "h #D52B1E #FFFFFF #0038A8" }, { "ROU", "v #002B7F #FCD116 #CE1126" }, { "RSA", "t #E03C31 #FFFFFF #007749 #FFFFFF #001489 #000000" }, { "RUS", "h #FFFFFF #0039A6 #D52B1E" }, { "RWA", "h #00A1DE #00A1DE #FAD201 #20603D" }, { "SAU", "h #006C35" }, { "SCO", "s #005EB8 #FFFFFF" }, { "SEN", "v #00853F #FDEF42 #E31B23" }, { "SGP", "h #EF3340 #FFFFFF" }, { "SLE", "h #1EB53A #FFFFFF #0072C6" }, { "SLO", "h #FFFFFF #005DA4 #ED1C24" }, { "SMR", "h #FFFFFF #5EB6E4" }, { "SRB", "h #C6363C #0C4076 #FFFFFF" }, { "SUI", "x #DA291C #FFFFFF" }, { "SVK", "h #FFFFFF #0B4EA2 #EE1C25" }, { "SVN", "h #FFFFFF #005DA4 #ED1C24" }, { "SWE", "n #006AA7 #FECC00" }, { "TCD", "v #002664 #FECB00 #C60C30" }, { "THA", "h #A51931 #F4F5F8 #2D2A4A #2D2A4A #F4F5F8 #A51931" }, { "TPE", "cn #FE0000 #FE0000 #000095" }, { "TUN", "d #E70013 #FFFFFF" }, { "TUR", "star #E30A17 #FFFFFF" }, { "TWN", "cn #FE0000 #FE0000 #000095" }, { "UAE", "h #00732F #FFFFFF #000000" }, { "UKR", "h #0057B7 #FFD700" }, { "URU", "h #FFFFFF #0038A8 #FFFFFF #0038A8 #FFFFFF" }, { "URY", "h #FFFFFF #0038A8 #FFFFFF #0038A8 #FFFFFF" }, { "USA", "usa" }, { "UZB", "h #0099B5 #FFFFFF #1EB53A" }, { "VEN", "h #FFCC00 #00247D #CF142B" }, { "VIE", "star #DA251D #FFFF00" }, { "VNM", "star #DA251D #FFFF00" }, { "WAL", "h #FFFFFF #00B140" }, { "YEM", "h #CE1126 #FFFFFF #000000" }, { "ZAF", "t #E03C31 #FFFFFF #007749 #FFFFFF #001489 #000000" } };
    static readonly Dictionary<string, Brush> FlagBrushes = new Dictionary<string, Brush>();
    static Brush FB(string c) { Brush b; if (!FlagBrushes.TryGetValue(c, out b)) { b = B(c); FlagBrushes[c] = b; } return b; }
    static void Poly(DrawingContext dc, Brush b, params Point[] pts) {
        StreamGeometry g = new StreamGeometry();
        using (StreamGeometryContext c = g.Open()) { c.BeginFigure(pts[0], true, true); for (int i = 1; i < pts.Length; i++) c.LineTo(pts[i], true, false); }
        g.Freeze();
        dc.DrawGeometry(b, null, g);
    }
    static void Star(DrawingContext dc, Brush b, double cx, double cy, double rad) {
        Point[] pts = new Point[10];
        for (int i = 0; i < 10; i++) { double a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 == 0 ? rad : rad * 0.42; pts[i] = new Point(cx + rr * Math.Cos(a), cy + rr * Math.Sin(a)); }
        Poly(dc, b, pts);
    }
    static void UnionJack(DrawingContext dc, Rect r) {
        dc.DrawRectangle(FB("#012169"), null, r);
        dc.PushClip(new RectangleGeometry(r));
        double t = r.Height;
        Pen white = new Pen(Brushes.White, t * 0.2), red = new Pen(FB("#C8102E"), t * 0.07);
        dc.DrawLine(white, r.TopLeft, r.BottomRight); dc.DrawLine(white, r.BottomLeft, r.TopRight);
        dc.DrawLine(red, r.TopLeft, r.BottomRight); dc.DrawLine(red, r.BottomLeft, r.TopRight);
        dc.DrawRectangle(Brushes.White, null, new Rect(r.X + r.Width / 2 - t * 0.17, r.Y, t * 0.34, t));
        dc.DrawRectangle(Brushes.White, null, new Rect(r.X, r.Y + t / 2 - t * 0.17, r.Width, t * 0.34));
        dc.DrawRectangle(FB("#C8102E"), null, new Rect(r.X + r.Width / 2 - t * 0.1, r.Y, t * 0.2, t));
        dc.DrawRectangle(FB("#C8102E"), null, new Rect(r.X, r.Y + t / 2 - t * 0.1, r.Width, t * 0.2));
        dc.Pop();
    }
    static readonly Pen FlagEdge = FlagPen();
    static Pen FlagPen() { Pen p = new Pen(B("#000000", 150), 0.8); p.Freeze(); return p; }
    static bool DrawFlag(DrawingContext dc, string code, Rect r) {
        string spec;
        if (string.IsNullOrEmpty(code) || !Flags.TryGetValue(code.Trim(), out spec)) return false;
        string[] p = spec.Split(' ');
        double x = r.X, y = r.Y, w = r.Width, h = r.Height;
        dc.PushClip(new RectangleGeometry(r));
        switch (p[0]) {
            case "h": { int n = p.Length - 1; for (int i = 0; i < n; i++) dc.DrawRectangle(FB(p[i + 1]), null, new Rect(x, y + h * i / n, w, h / n + 0.5)); break; }
            case "v": { int n = p.Length - 1; for (int i = 0; i < n; i++) dc.DrawRectangle(FB(p[i + 1]), null, new Rect(x + w * i / n, y, w / n + 0.5, h)); break; }
            case "n": {
                dc.DrawRectangle(FB(p[1]), null, r);
                double cx = x + w * 0.37, th = h * 0.26;
                dc.DrawRectangle(FB(p[2]), null, new Rect(cx - th / 2, y, th, h)); dc.DrawRectangle(FB(p[2]), null, new Rect(x, y + h / 2 - th / 2, w, th));
                if (p.Length > 3) { double t2 = th * 0.5; dc.DrawRectangle(FB(p[3]), null, new Rect(cx - t2 / 2, y, t2, h)); dc.DrawRectangle(FB(p[3]), null, new Rect(x, y + h / 2 - t2 / 2, w, t2)); }
                break;
            }
            case "+": {
                dc.DrawRectangle(FB(p[1]), null, r);
                double th = h * 0.22;
                dc.DrawRectangle(FB(p[2]), null, new Rect(x + w / 2 - th / 2, y, th, h)); dc.DrawRectangle(FB(p[2]), null, new Rect(x, y + h / 2 - th / 2, w, th));
                break;
            }
            case "x": {
                dc.DrawRectangle(FB(p[1]), null, r);
                double th = h * 0.2, l = h * 0.62;
                dc.DrawRectangle(FB(p[2]), null, new Rect(x + w / 2 - th / 2, y + h / 2 - l / 2, th, l)); dc.DrawRectangle(FB(p[2]), null, new Rect(x + w / 2 - l / 2, y + h / 2 - th / 2, l, th));
                break;
            }
            case "s": {
                dc.DrawRectangle(FB(p[1]), null, r);
                Pen pen = new Pen(FB(p[2]), h * 0.2);
                dc.DrawLine(pen, r.TopLeft, r.BottomRight); dc.DrawLine(pen, r.BottomLeft, r.TopRight);
                break;
            }
            case "d": {
                dc.DrawRectangle(FB(p[1]), null, r);
                double dx = p.Length > 3 ? double.Parse(p[3], Inv) : 0;
                dc.DrawEllipse(FB(p[2]), null, new Point(x + w * (0.5 + dx), y + h / 2), h * 0.3, h * 0.3);
                break;
            }
            case "star": { dc.DrawRectangle(FB(p[1]), null, r); Star(dc, FB(p[2]), x + w / 2, y + h / 2, h * 0.34); break; }
            case "t": {
                int n = p.Length - 2;
                for (int i = 0; i < n; i++) dc.DrawRectangle(FB(p[i + 1]), null, new Rect(x, y + h * i / n, w, h / n + 0.5));
                Poly(dc, FB(p[p.Length - 1]), new Point(x, y), new Point(x + w * 0.45, y + h / 2), new Point(x, y + h));
                break;
            }
            case "cn": {
                dc.DrawRectangle(FB(p[1]), null, new Rect(x, y, w, h / 2 + 0.5)); dc.DrawRectangle(FB(p[2]), null, new Rect(x, y + h / 2, w, h / 2));
                dc.DrawRectangle(FB(p[3]), null, new Rect(x, y, w * 0.42, h / 2 + 0.5));
                break;
            }
            case "uj": UnionJack(dc, r); break;
            case "au": {
                dc.DrawRectangle(FB(p[1]), null, r);
                UnionJack(dc, new Rect(x, y, w / 2, h / 2));
                Brush sb = FB(p[2]);
                Star(dc, Brushes.White, x + w * 0.25, y + h * 0.76, h * 0.14);
                Star(dc, sb, x + w * 0.75, y + h * 0.25, h * 0.09); Star(dc, sb, x + w * 0.88, y + h * 0.5, h * 0.09);
                Star(dc, sb, x + w * 0.64, y + h * 0.55, h * 0.09); Star(dc, sb, x + w * 0.75, y + h * 0.82, h * 0.09);
                break;
            }
            case "usa": {
                for (int i = 0; i < 13; i++) dc.DrawRectangle(i % 2 == 0 ? FB("#B22234") : Brushes.White, null, new Rect(x, y + h * i / 13, w, h / 13 + 0.3));
                dc.DrawRectangle(FB("#3C3B6E"), null, new Rect(x, y, w * 0.42, h * 7 / 13));
                break;
            }
            case "can": {
                dc.DrawRectangle(FB("#FF0000"), null, r);
                dc.DrawRectangle(Brushes.White, null, new Rect(x + w * 0.25, y, w * 0.5, h));
                Star(dc, FB("#FF0000"), x + w / 2, y + h * 0.52, h * 0.32);
                break;
            }
            case "chn": {
                dc.DrawRectangle(FB("#DE2910"), null, r);
                Brush yb = FB("#FFDE00");
                Star(dc, yb, x + w * 0.17, y + h * 0.27, h * 0.18);
                Star(dc, yb, x + w * 0.33, y + h * 0.1, h * 0.06); Star(dc, yb, x + w * 0.4, y + h * 0.2, h * 0.06);
                Star(dc, yb, x + w * 0.4, y + h * 0.35, h * 0.06); Star(dc, yb, x + w * 0.33, y + h * 0.45, h * 0.06);
                break;
            }
            case "bra": {
                dc.DrawRectangle(FB("#009C3B"), null, r);
                Poly(dc, FB("#FFDF00"), new Point(x + w * 0.08, y + h / 2), new Point(x + w / 2, y + h * 0.1), new Point(x + w * 0.92, y + h / 2), new Point(x + w / 2, y + h * 0.9));
                dc.DrawEllipse(FB("#002776"), null, new Point(x + w / 2, y + h / 2), h * 0.22, h * 0.22);
                break;
            }
        }
        dc.Pop();
        dc.DrawRectangle(null, FlagEdge, r);
        return true;
    }
    // The flag, else the country code; right-aligned at x when right is true. Returns the width used.
    static double FlagOrCode(DrawingContext dc, string code, double x, double y, double w, double h, bool right) {
        if (DrawFlag(dc, code, new Rect(right ? x - w : x, y, w, h))) return w;
        return Text(dc, code, x, y + 1, 12, Gold, Bold, right ? 2 : 0);
    }

    static void PanelRect(DrawingContext dc, Rect r, Brush b = null) { dc.DrawRoundedRectangle(b ?? Panel, null, r, 8, 8); }
    static int ZoneOf(double share) { int z = 0; while (z < 6 && share >= ZoneLimits[z]) z++; return z; }
    static int HrZoneOf(double share) { int z = 0; while (z < 5 && share >= HrLimits[z]) z++; return z; }
    static int SlopeOf(double s) { return s < 0 ? 0 : s < 3 ? 1 : s < 6 ? 2 : s < 9 ? 3 : 4; }

    double K(int m) { return Math.Max(0.4, Math.Min(2.5, Size[m])); }
    double WX(int m) { return Math.Max(0.4, Math.Min(3, SizeW[m])); }
    double HY(int m) { return Math.Max(0.4, Math.Min(3, SizeH[m])); }
    static bool RealX(int m) { return m == 6 || m == 9 || m == 10 || (m >= 11 && m <= 15); }
    static bool RealY(int m) { return m == 6 || m == 7 || m == 9 || (m >= 11 && m <= 14); }
    double SX(int m) { return RealX(m) ? 1 : WX(m); }
    double SY(int m) { return RealY(m) ? 1 : HY(m); }
    static double ScaleFor(double w, double h) { return Math.Min(h / RefH, w / 1500); }

    // ---- layout: where each module goes, in window pixels ----
    // Anchor groups: 0 left edge, 1 middle, 2 right edge, 3 bottom middle.
    static readonly int[] Group = { 0, 0, 1, 1, 1, 0, 2, 2, 2, 3, 1, 0, 0, 0, 2, 0, 1, 0, 4 };
    readonly Matrix[] mat = new Matrix[Modules];
    public readonly Rect[] Bounds = new Rect[Modules];

    // The area each module is designed in (reference pixels of its own anchor group).
    Rect MapRect() { return new Rect(1905 - 490 * WX(6), 14, 490 * WX(6), 246 * HY(6)); }
    bool HasMapBar { get { return !string.IsNullOrEmpty(MapTitle) || !string.IsNullOrEmpty(MapSub); } }
    Rect DesignRect(int m) {
        switch (m) {
            case 0: return new Rect(14, 14, 356, 238);
            case 1: return new Rect(380, 14, 124, string.IsNullOrEmpty(BoxNote) ? 90 : 120);
            case 2: return new Rect(14, 14, panelW, PanelH);
            case 3: return new Rect(745, 74, 430, 104);
            case 4: return new Rect(745, 184, 430, 30);
            case 5: return new Rect(14, 312, 280, 26 + 23 * Math.Max(1, results.Count) + (string.IsNullOrEmpty(ResultsFooter) ? 4 : 24));
            case 6: { Rect mr = MapRect(); if (HasMapBar) mr.Height += 36; return mr; }
            case 7: {
                int n = Math.Max(2, groups.Count);
                double rowH = Math.Min(70, 440.0 / n) * HY(7), bh = Math.Min(48, rowH - 10), extra = string.IsNullOrEmpty(GroupsTop) ? 10 : 42;
                return new Rect(1262, 372 - extra, 356, rowH * (n - 1) + bh + extra + 10);
            }
            case 8: return new Rect(1627, 368, 278, 24 + 56 * Math.Max(1, riders.Count) + (string.IsNullOrEmpty(RidersMore) ? 4 : 22));
            case 9: return new Rect(960 - 630 * WX(9), 1010 - 64 * HY(9), 1260 * WX(9), 64 * HY(9));
            case 10: return new Rect(960 - 400 * WX(10), 236, 800 * WX(10), 118);
            case 15: return new Rect(-200 * WX(15), 0, 400 * WX(15), 46);
            case 16: return new Rect(745, 220, 430, 30);
            case 18: return new Rect(14, 868, 300, 128);
            case 17: return gaugesIn ? new Rect(14, 410, BestInW, GaugesInH) : new Rect(14, 410, 320 * WX(17), BestH * HY(17));
            case 11: if (gaugesIn) return new Rect(0, 0, GaugeInW, GaugesInH); goto default;
            default: return new Rect(0, 0, HostW[m - 11] * WX(m), HostH[m - 11] * HY(m));
        }
    }

    // Module m designed at anchor (ax, ay), scaled by its size, with that anchor at (nx, ny) plus its offset.
    void Put(int m, double ax, double ay, double nx, double ny, double w, double h, double s, int g = -1) {
        double kx = K(m) * SX(m), ky = K(m) * SY(m);
        Matrix mm = new Matrix(kx, 0, 0, ky, nx + OffX[m] - ax * kx, ny + OffY[m] - ay * ky);
        if (g < 0) g = Group[m];
        // Groups: 0 left, 1 middle, 2 right, 3 bottom middle, 4 bottom left.
        mm.Append(new Matrix(s, 0, 0, s, g == 0 || g == 4 ? 0 : g == 2 ? w - RefW * s : w / 2 - RefW / 2 * s, g == 3 || g == 4 ? h - RefH * s : 0));
        mat[m] = mm;
        Rect r = DesignRect(m);
        r.Transform(mm);
        Bounds[m] = r;
    }

    void Layout(double w, double h) {
        double s = ScaleFor(w, h);
        // Left side: stats, the gear / tactics box beside them, results under them; the gauges lower down.
        double statsW = Show[0] ? 356 * K(0) * SX(0) + 10 : 0, statsH = Show[2] ? PanelH + 10 : Show[0] ? 238 * K(0) * SY(0) + 60 : 0;
        Put(0, 14, 14, 14, 14, w, h, s);
        Put(1, 380, 14, 14 + statsW, 14, w, h, s);
        Put(5, 14, 312, 14, 14 + statsH, w, h, s);
        Put(11, 0, 0, 14, 600, w, h, s);
        Put(12, 0, 0, 344, 600, w, h, s);
        Put(13, 0, 0, 14, 830, w, h, s);
        Put(14, HostW[3] * WX(14), 0, 1901, 18, w, h, s);
        Put(17, 14, 410, 14, 410, w, h, s);
        // Bottom left: the next climb.
        Put(18, 14, 996, 14, 996, w, h, s);
        // Top: the panel, from the left edge to the game's map; it moves (offset) but its size follows the window.
        panelW = Math.Max(600, (w - (RefW - PanelRightRef) * s) / s - 14);
        Matrix pm = new Matrix(1, 0, 0, 1, OffX[2], OffY[2]);
        pm.Append(new Matrix(s, 0, 0, s, 0, 0));
        mat[2] = pm;
        Rect pr = DesignRect(2); pr.Transform(pm); Bounds[2] = pr;
        bool inNow = Show[2] && (Show[11] || Show[17]) && panelW >= 1100;
        if (inNow != gaugesIn) { gaugesIn = inNow; drawVersion++; }
        // Under it, in the middle: the W'bal phrase (unless under its gauge), then the coach's alerts.
        double y = Show[2] ? 14 + PanelH + 8 + OffY[2] : 14;
        Put(3, 960, 74, 960, y, w, h, s); Put(4, 960, 184, 960, y, w, h, s); Put(16, 960, 220, 960, y, w, h, s);
        if (Show[11] && !gaugesIn) Put(15, 0, 0, 14 + OffX[11] + HostW[0] * WX(11) * K(11) / 2, 600 + OffY[11] + 168 * HY(11) * K(11) + 4, w, h, s, 0);
        else { Put(15, 0, 0, 960, y, w, h, s, 1); if (Show[15]) y += 46 * K(15) + 4; }
        Put(10, 960, 236, 960, y, w, h, s);
        // Right side: map, then the nearest riders on the edge and the groups beside them.
        double below = Show[6] ? 14 + (246 * HY(6) + (HasMapBar ? 36 : 0)) * K(6) : 14 + PanelH - 60;
        Put(6, 1905, 14, 1905, 14, w, h, s);
        double ridersLeft = Show[8] || Retired[8] ? 1905 - 278 * K(8) * SX(8) : 1905;
        Put(8, 1905, 368, 1905, below + 108, w, h, s);
        Put(7, 1618, 372, ridersLeft - 9, below + 112, w, h, s);
        // Bottom: the road profile.
        Put(9, 960, 1010, 960, 1010, w, h, s);
        for (int m = 11; m < 15; m++) hostedSize[m] = new System.Windows.Size(HostW[m - 11] * WX(m), HostH[m - 11] * HY(m));
        if (gaugesIn) {
            // Best efforts first, then the W'bal gauge (user's order).
            double gx = 14 + Gap;
            Matrix bm = new Matrix(1, 0, 0, 1, gx - 14, GaugesInTop - 410); bm.Append(pm); mat[17] = bm;
            Rect br = DesignRect(17); br.Transform(bm); Bounds[17] = br;
            if (Show[17]) gx += BestInW + Gap;
            if (Show[11]) {
                hostedSize[11] = new System.Windows.Size(GaugeInW, GaugesInH);
                Matrix gm = new Matrix(1, 0, 0, 1, gx, GaugesInTop); gm.Append(pm); mat[11] = gm;
                Rect gr = new Rect(0, 0, GaugeInW, GaugesInH); gr.Transform(gm); Bounds[11] = gr;
            }
        }
    }

    static readonly Brush GhostHot = B("#FFFFFF", 40);
    static readonly Pen GhostPen = FrozenPen(B("#C5D3F5", 170), 1.5, true);
    static readonly Brush EditShade = B("#000000", 80), EditFill = B("#2F5BD6", 45), EditHot = B("#FFD54A", 55), DarkText = B("#06103A");
    static readonly Pen EditPen = FrozenPen(White, 2, true), HotPen = FrozenPen(B("#FFD54A"), 3, false), HelpPen = FrozenPen(B("#FFD54A"), 2, false);
    static Pen FrozenPen(Brush b, double t, bool dashed) { Pen p = new Pen(b, t); if (dashed) p.DashStyle = DashStyles.Dash; p.Freeze(); return p; }

    // ---- each part drawn once, in its design coordinates, until new values come (Refresh) or its shape changes ----
    long drawVersion;
    readonly Drawing[] drawn = new Drawing[Modules];
    readonly long[] drawnVersion = new long[Modules];
    readonly double[] drawnW = new double[Modules], drawnH = new double[Modules];
    readonly bool[] drawnEdit = new bool[Modules];
    public bool Dragging { get { return drag >= 0; } }
    Drawing ModuleDrawing(int m) {
        if (drawn[m] != null && drawnVersion[m] == drawVersion && drawnW[m] == SizeW[m] && drawnH[m] == SizeH[m] && drawnEdit[m] == Editing) return drawn[m];
        DrawingGroup g = new DrawingGroup();
        using (DrawingContext dc = g.Open()) {
            switch (m) {
                case 0: DrawStats(dc); DrawBars(dc); break;
                case 1: DrawBox(dc); break;
                case 2: DrawPanel(dc); break;
                case 3: DrawMain(dc); break;
                case 4: DrawWbal(dc); break;
                case 5: DrawResults(dc); break;
                case 7: DrawGroups(dc); break;
                case 8: DrawRiders(dc); break;
                case 9: DrawProfile(dc); break;
                case 10: DrawAlert(dc); break;
                case 15: DrawPhrase(dc); break;
                case 17: DrawBests(dc); break;
                case 18: DrawClimb(dc); break;
                default: PanelRect(dc, DesignRect(m), PanelDark); break;
            }
        }
        if (g.CanFreeze) g.Freeze();
        drawn[m] = g; drawnVersion[m] = drawVersion; drawnW[m] = SizeW[m]; drawnH[m] = SizeH[m]; drawnEdit[m] = Editing;
        return g;
    }

    protected override void OnRender(DrawingContext dc) {
        double w = ActualWidth, h = ActualHeight;
        if (w < 100 || h < 100) { using (DrawingContext e = editLayer.RenderOpen()) { } return; }
        if (Waiting && !Editing) {
            Layout(w, h);
            DrawWait(dc, w, h);
            MenuHot = waitMenu; ShrinkHot = Rect.Empty;
            using (DrawingContext e = editLayer.RenderOpen()) { }
            doneRect = Rect.Empty; menuRect = Rect.Empty;
            RedrawDraftBar();
            return;
        }
        if (Shrunk) {
            Layout(w, h);
            DrawShrunk(dc, w, h);
            MenuHot = shrunkMenu; ShrinkHot = shrunkShow;
            using (DrawingContext e = editLayer.RenderOpen()) { }
            doneRect = Rect.Empty; menuRect = Rect.Empty;
            RedrawMap(); RedrawDraftBar();
            return;
        }
        Layout(w, h);
        if (Editing) dc.DrawRectangle(EditShade, null, new Rect(0, 0, w, h));
        dc.PushOpacity(Live || Editing ? 1 : 0.55);
        for (int m = 0; m < Modules; m++) {
            if (!Show[m]) continue;
            dc.PushTransform(new MatrixTransform(mat[m]));
            if (m != 6 && m != 16) dc.DrawDrawing(ModuleDrawing(m)); // 6 and 16: their own layers
            dc.Pop();
        }
        // The nearest rider under the mouse (click = watch that rider).
        if (!Editing && hoverRow >= 0 && hoverRow < riders.Count && Show[8]) {
            dc.PushTransform(new MatrixTransform(mat[8]));
            dc.DrawRoundedRectangle(null, HoverPen, new Rect(1629, 392 + hoverRow * 56, 274, 54), 4, 4);
            dc.Pop();
        }
        dc.Pop();
        if (Show[2] && !infoMenu.IsEmpty) { Rect mr = infoMenu; mr.Transform(mat[2]); MenuHot = mr; } else MenuHot = Rect.Empty;
        if (Show[2] && !infoShrink.IsEmpty) { Rect sr = infoShrink; sr.Transform(mat[2]); ShrinkHot = sr; } else ShrinkHot = Rect.Empty;
        RedrawMap();
        RedrawDraftBar();
        DrawEditLayer(w, h);
    }
    static readonly Pen MenuIconPen = FrozenPen(White, 2.4, false);
    // Three bars in a small blue button.
    static void MenuIcon(DrawingContext dc, Rect r) {
        dc.DrawRoundedRectangle(Mine, null, r, 5, 5);
        double x0 = r.X + r.Width * 0.27, x1 = r.Right - r.Width * 0.27, cy = r.Y + r.Height / 2, g = r.Height * 0.2;
        for (int i = -1; i <= 1; i++) dc.DrawLine(MenuIconPen, new Point(x0, cy + i * g), new Point(x1, cy + i * g));
    }

    // A chevron in a small blue button: up = reduce the HUD, down = show it again.
    static void ChevronIcon(DrawingContext dc, Rect r, bool down) {
        dc.DrawRoundedRectangle(Mine, null, r, 5, 5);
        double cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2, dx = r.Width * 0.22, dy = r.Height * 0.12 * (down ? 1 : -1);
        dc.DrawLine(MenuIconPen, new Point(cx - dx, cy - dy), new Point(cx, cy + dy));
        dc.DrawLine(MenuIconPen, new Point(cx, cy + dy), new Point(cx + dx, cy - dy));
    }
    // The folded HUD: a small pill where the panel's buttons were (the menu button stays in place), SHOW just left of it.
    void DrawShrunk(DrawingContext dc, double w, double h) {
        double s = ScaleFor(w, h);
        FormattedText a = Ft("TPV HUD", 14, Soft, Bold), k = Ft("SHOW", 12, White, Bold);
        double gap = 14, sw = 26 + 4 + k.WidthIncludingTrailingWhitespace + 10;
        Rect r = new Rect(0, 0, 12 + a.WidthIncludingTrailingWhitespace + gap + sw + 6 + 26 + 4, 34);
        Rect anchor = Rect.Empty;
        if (Show[2] && !infoMenu.IsEmpty) { anchor = infoMenu; anchor.Transform(mat[2]); }
        Matrix t = anchor.IsEmpty ? new Matrix(s, 0, 0, s, w / 2 - r.Width / 2 * s, 8 * s)
            : new Matrix(s, 0, 0, s, anchor.Right + 4 * s - r.Width * s, anchor.Y - 4 * s);
        dc.PushTransform(new MatrixTransform(t));
        dc.PushOpacity(0.9);
        PanelRect(dc, r, PanelDark);
        double x = 12;
        dc.DrawText(a, new Point(x, 8)); x += a.WidthIncludingTrailingWhitespace + gap;
        Rect kb = new Rect(x, 4, sw, 26);
        dc.DrawRoundedRectangle(Mine, null, kb, 5, 5);
        ChevronIcon(dc, new Rect(kb.X, kb.Y, 26, 26), true);
        dc.DrawText(k, new Point(kb.X + 28, 10));
        Rect mb = new Rect(kb.Right + 6, 4, 26, 26);
        MenuIcon(dc, mb);
        dc.Pop(); dc.Pop();
        shrunkShow = kb; shrunkShow.Transform(t);
        shrunkMenu = mb; shrunkMenu.Transform(t);
    }

    // The short message shown instead of the HUD while not riding: top middle, with the next event if any.
    void DrawWait(DrawingContext dc, double w, double h) {
        double s = ScaleFor(w, h);
        dc.PushTransform(new MatrixTransform(s, 0, 0, s, w / 2 - RefW / 2 * s, 0));
        FormattedText a = Ft(string.IsNullOrEmpty(WaitText) ? "TPV HUD" : WaitText, 16, White, Bold);
        FormattedText e = string.IsNullOrEmpty(StripEvent) ? null : Ft(StripEvent, 16, Gold, Bold);
        FormattedText k = Ft("MENU", 12, White, Bold);
        double gap = 22, bw = 26 + 6 + k.WidthIncludingTrailingWhitespace + 10, tw = a.WidthIncludingTrailingWhitespace + (e == null ? 0 : gap + e.WidthIncludingTrailingWhitespace) + gap + bw;
        Rect r = new Rect(960 - tw / 2 - 16, 14, tw + 32, 36);
        dc.PushOpacity(0.9);
        PanelRect(dc, r, PanelDark);
        double x = r.X + 16;
        dc.DrawText(a, new Point(x, r.Y + 7)); x += a.WidthIncludingTrailingWhitespace + gap;
        if (e != null) { dc.DrawText(e, new Point(x, r.Y + 7)); x += e.WidthIncludingTrailingWhitespace + gap; }
        Rect kb = new Rect(x - 4, r.Y + 5, bw, 26);
        dc.DrawRoundedRectangle(Mine, null, kb, 5, 5);
        MenuIcon(dc, new Rect(kb.X, kb.Y, 26, 26));
        dc.DrawText(k, new Point(kb.X + 32, r.Y + 11));
        dc.Pop(); dc.Pop();
        waitMenu = new Rect(w / 2 - RefW / 2 * s + kb.X * s, kb.Y * s, kb.Width * s, kb.Height * s);
    }

    void DrawEditLayer(double w, double h) {
        using (DrawingContext dc = editLayer.RenderOpen()) {
            if (!Editing) { doneRect = Rect.Empty; menuRect = Rect.Empty; return; }
            // Hidden parts: a dashed frame where they would be; click (or right-click) to bring one back.
            for (int m = 0; m < Modules; m++) {
                if (Show[m] || Retired[m]) continue;
                Rect r = Bounds[m];
                if (r.Width < 4 || r.Height < 4) continue;
                dc.DrawRectangle(m == ghostHover ? GhostHot : null, GhostPen, r);
                dc.DrawText(Ft(Names[m] + "  (hidden: click to show)", 12, Soft, Semi), new Point(r.X + 5, r.Y + 4));
            }
            for (int m = 0; m < Modules; m++) {
                if (!Show[m] || (m == 18 && ClimbInBanner)) continue;
                Rect r = Bounds[m];
                bool hot = m == drag || (drag < 0 && m == hover);
                dc.DrawRectangle(hot ? EditHot : EditFill, hot || m == Selected ? HotPen : EditPen, r);
                // Handles: right edge = width, bottom edge = height, corner = both (not on the panel: its size follows the game's map).
                if (m != 2) {
                    dc.DrawRoundedRectangle(Gold, null, new Rect(r.Right - 4, r.Top + r.Height / 2 - 20, 8, 40), 3, 3);
                    dc.DrawRoundedRectangle(Gold, null, new Rect(r.Left + r.Width / 2 - 20, r.Bottom - 4, 40, 8), 3, 3);
                    dc.DrawRectangle(Gold, null, new Rect(r.Right - 7, r.Bottom - 7, 14, 14));
                }
                string shape = Math.Abs(SizeW[m] - 1) > 0.005 || Math.Abs(SizeH[m] - 1) > 0.005 ? "   W " + Math.Round(100 * SizeW[m]).ToString(Inv) + " %  H " + Math.Round(100 * SizeH[m]).ToString(Inv) + " %" : "";
                FormattedText f = Ft(Names[m] + "   " + Math.Round(100 * Size[m]).ToString(Inv) + " %" + shape, 13, hot ? DarkText : White, Bold);
                Rect lab = new Rect(r.X + 3, r.Y + 3, f.WidthIncludingTrailingWhitespace + 10, 20);
                dc.DrawRoundedRectangle(hot ? Gold : Mine, null, lab, 4, 4);
                dc.DrawText(f, new Point(lab.X + 5, lab.Y + 1));
            }
            FormattedText ht = Ft("EDITING THE HUD:   drag = move   |   yellow edges = width / height   |   right-click = hide / show   |   double-click = as it was", 15, White, Bold);
            FormattedText dt = Ft("DONE", 16, DarkText, Bold), mt = Ft("MENU", 16, White, Bold);
            double bw = ht.WidthIncludingTrailingWhitespace + dt.Width + mt.Width + 104;
            Rect hb = new Rect(w / 2 - bw / 2, h * 0.55, bw, 38);
            dc.DrawRoundedRectangle(PanelDark, HelpPen, hb, 8, 8);
            dc.DrawText(ht, new Point(hb.X + 12, hb.Y + 9));
            doneRect = new Rect(hb.Right - dt.Width - 34, hb.Y + 5, dt.Width + 28, 28);
            dc.DrawRoundedRectangle(Gold, null, doneRect, 6, 6);
            dc.DrawText(dt, new Point(doneRect.X + 14, doneRect.Y + 4));
            menuRect = new Rect(doneRect.X - mt.Width - 38, hb.Y + 5, mt.Width + 28, 28);
            dc.DrawRoundedRectangle(Mine, null, menuRect, 6, 6);
            dc.DrawText(mt, new Point(menuRect.X + 14, menuRect.Y + 4));
        }
    }

    // The coach's alert, big, outlined in black so it reads on any background.
    static readonly Brush AlertHard = B("#FF3B30"), AlertFastBrush = B("#EF8A52");
    void DrawAlert(DrawingContext dc) {
        string t = AlertText, sub = AlertSub;
        bool fast = AlertFast;
        if (string.IsNullOrEmpty(t)) { if (!Editing) return; t = "BRAKES ARE ALLOWED"; sub = "TOO HARD"; fast = false; }
        Brush b = fast ? AlertFastBrush : AlertHard;
        bool two = !string.IsNullOrEmpty(sub);
        Outlined(dc, t, 960, two ? 244 : 254, two ? 56 : 64, b, Black, 790 * WX(10));
        if (two) Outlined(dc, sub, 960, 318, 24, b, Bold, 790 * WX(10));
    }

    // The W'bal phrase (FRESH LEGS... RUNNING ON FUMES), centered under the W'bal gauge.
    void DrawPhrase(DrawingContext dc) {
        string t = PhraseText;
        Brush b = PhraseBrush ?? Mate;
        if (string.IsNullOrEmpty(t)) { if (!Editing) return; t = "FRESH LEGS"; b = Mate; }
        Outlined(dc, t, 0, 2, 30, b, Black, 390 * WX(15));
    }
    static void Outlined(DrawingContext dc, string s, double x, double y, double size, Brush b, Typeface tf, double maxW) {
        for (int i = 0; i < 8; i++) {
            double a = i * Math.PI / 4;
            Text(dc, s, x + 2.5 * Math.Cos(a), y + 2.5 * Math.Sin(a), size, Brushes.Black, tf, 1, maxW);
        }
        Text(dc, s, x, y, size, b, tf, 1, maxW);
    }

    void DrawStats(DrawingContext dc) {
        Rect r = new Rect(14, 14, 356, 170);
        PanelRect(dc, r);
        for (int i = 0; i < 8; i++) {
            int col = i % 2, row = i / 2;
            double x = r.X + col * 178, y = r.Y + row * 42.5;
            if (row > 0) dc.DrawRectangle(Line, null, new Rect(x + 6, y, 166, 1));
            if (string.IsNullOrEmpty(StatLabels[i])) continue;
            Text(dc, StatLabels[i], x + 10, y + 13, 13, Label, Bold, 0, 54);
            ValueUnit(dc, StatValues[i], StatUnits[i], x + 170, y + 34, 30, White, 2, 104);
        }
        dc.DrawRectangle(Line, null, new Rect(r.X + 178, r.Y + 6, 1, r.Height - 12));
    }

    // Gear (or lap) on top, the tactical choice (move left / right, next junction) under it.
    void DrawBox(DrawingContext dc) {
        if (string.IsNullOrEmpty(BoxValue) && string.IsNullOrEmpty(BoxNote)) return;
        Rect l = new Rect(380, 14, 124, string.IsNullOrEmpty(BoxNote) ? 90 : 120);
        PanelRect(dc, l);
        Text(dc, BoxLabel, l.X + l.Width / 2, l.Y + 6, 15, Label, Bold, 1, 112);
        Text(dc, string.IsNullOrEmpty(BoxValue) ? "--" : BoxValue, l.X + l.Width / 2, l.Y + 26, 40, White, Bold, 1, 112);
        if (!string.IsNullOrEmpty(BoxNote)) {
            Rect n = new Rect(l.X + 6, l.Y + 84, l.Width - 12, 30);
            dc.DrawRoundedRectangle(Mine, null, n, 6, 6);
            Text(dc, BoxNote, n.X + n.Width / 2, n.Y + 3, 18, White, Black, 1, n.Width - 8);
        }
    }

    void DrawBars(DrawingContext dc) {
        Rect r = new Rect(14, 190, 356, 62);
        PanelRect(dc, r);
        // Power: 0 to 160 % of FTP, by zone.
        double x0 = r.X + 46, bw = r.Width - 60;
        Text(dc, "W", r.X + 14, r.Y + 6, 17, Label, Bold);
        double prev = 0;
        for (int z = 0; z < 7; z++) {
            double next = z < 6 ? ZoneLimits[z] / 1.6 : 1;
            dc.DrawRoundedRectangle(Zone[z], null, new Rect(x0 + prev * bw + 1.5, r.Y + 12, Math.Max(1, (next - prev) * bw - 3), 9), 4.5, 4.5);
            prev = next;
        }
        if (!double.IsNaN(PowerNow) && Ftp > 0) Marker(dc, x0 + Math.Min(1, PowerNow / Ftp / 1.6) * bw, r.Y + 7, 19);
        // Heart rate: 50 to 100 % of the highest heart rate known.
        Text(dc, "HR", r.X + 10, r.Y + 34, 16, Label, Bold);
        prev = 0;
        for (int z = 0; z < 6; z++) {
            double next = z < 5 ? (HrLimits[z] - 0.5) / 0.5 : 1;
            dc.DrawRoundedRectangle(HrZone[z], null, new Rect(x0 + prev * bw + 1.5, r.Y + 40, Math.Max(1, (next - prev) * bw - 3), 9), 4.5, 4.5);
            prev = next;
        }
        if (!double.IsNaN(HrNow) && HrNow > 0 && HrMax > 0) Marker(dc, x0 + Math.Max(0, Math.Min(1, (HrNow / HrMax - 0.5) / 0.5)) * bw, r.Y + 35, 19);
    }
    static void Marker(DrawingContext dc, double x, double y, double hgt) {
        dc.DrawRoundedRectangle(Brushes.Black, null, new Rect(x - 3, y - 1, 6, hgt + 2), 3, 3);
        dc.DrawRoundedRectangle(White, null, new Rect(x - 2, y, 4, hgt), 2, 2);
    }

    void DrawResults(DrawingContext dc) {
        if (results.Count == 0) return;
        double rowH = 23, top = 312;
        Rect r = new Rect(14, top, 280, 26 + rowH * results.Count + (string.IsNullOrEmpty(ResultsFooter) ? 4 : 24));
        PanelRect(dc, r);
        Text(dc, "FINISH RESULTS", r.X + r.Width / 2, top + 4, 15, Label, Bold, 1);
        double y = top + 26;
        foreach (ResultRow x in results) {
            if (x.Me) dc.DrawRectangle(Mine, null, new Rect(r.X + 2, y, r.Width - 4, rowH - 1));
            dc.DrawRoundedRectangle(Box, null, new Rect(r.X + 6, y + 2, 26, rowH - 5), 3, 3);
            Text(dc, x.Pos, r.X + 19, y + 2, 14, White, Bold, 1, 24);
            FlagOrCode(dc, x.Country, r.X + 38, y + 3, 26, 16, false);
            Text(dc, x.Name, r.X + 72, y + 1, 15, White, Semi, 0, 120);
            Text(dc, x.Time, r.X + r.Width - 8, y + 2, 14, White, Bold, 2, 80);
            y += rowH;
        }
        if (!string.IsNullOrEmpty(ResultsFooter)) Text(dc, ResultsFooter, r.X + r.Width / 2, y + 1, 15, Soft, Semi, 1);
    }

    // ---- module 2: the top panel ----
    const double InfoH = 30, MidH = 104, StripH = 52, BarH = 30, Gap = 6;
    // The W'bal gauge and the best efforts sit in the panel (left, under the info line) when shown with it.
    public const double GaugeInW = 220, BestInW = 280, GaugesInH = MidH + Gap + StripH + Gap + BarH;
    bool gaugesIn;
    double GaugesInTop { get { return 14 + Gap + InfoH + Gap; } }
    double GaugeZone { get { return gaugesIn ? (Show[11] ? GaugeInW + Gap : 0) + (Show[17] ? BestInW + Gap : 0) : 0; } }
    // The bottom row: W'bal on the left, draft and / or braking on the right; one bar alone takes the whole row.
    double RowY { get { return 14 + Gap + InfoH + Gap + MidH + Gap + StripH + Gap; } }
    double RowL { get { return 14 + Gap + GaugeZone; } }
    double RowR { get { return 14 + panelW - Gap; } }
    bool AnyBar { get { return BarWbal || BarDraft || BarBrake; } }
    Rect BarsRect() {
        if (!BarDraft && !BarBrake) return Rect.Empty;
        if (!BarWbal) return new Rect(RowL, RowY, RowR - RowL, BarH);
        double w = BarDraft && BarBrake ? 430 : 215;
        return new Rect(RowR - w, RowY, w, BarH);
    }
    void DrawPanel(DrawingContext dc) {
        double X = 14, Y = 14, W = panelW;
        // Opaque (user's choice): the game's own HUD no longer shows through the top panel.
        PanelRect(dc, new Rect(X, Y, W, PanelH), PanelSolid);
        Rect info = new Rect(X + Gap, Y + Gap, W - 2 * Gap, InfoH);
        DrawInfo(dc, info);
        // Stats | power, HR, cadence | gear or lap with the tactical choice.
        double top = info.Bottom + Gap;
        bool box = !string.IsNullOrEmpty(BoxValue) || !string.IsNullOrEmpty(BoxNote);
        // With the gauges in, power / HR / cadence and the box are drawn smaller (same look, scaled).
        double L = X + Gap + GaugeZone, mk = gaugesIn ? 330.0 / 430 : 1;
        double boxW = box ? (gaugesIn ? 100 : 124) : 0, mainW = 430 * mk;
        Rect stats = new Rect(L, top, X + W - Gap - L - mainW - Gap - (box ? boxW + Gap : 0), MidH);
        DrawStatsIn(dc, stats);
        Rect main = new Rect(stats.Right + Gap, top, mainW, MidH);
        dc.PushTransform(new TranslateTransform(main.X, main.Y + (MidH - 104 * mk) / 2));
        dc.PushTransform(new ScaleTransform(mk, mk));
        dc.PushTransform(new TranslateTransform(-745, -74));
        DrawMain(dc);
        dc.Pop(); dc.Pop(); dc.Pop();
        if (box) {
            double bh = string.IsNullOrEmpty(BoxNote) ? 90 : 120;
            dc.PushTransform(new TranslateTransform(main.Right + Gap, top));
            dc.PushTransform(new ScaleTransform(boxW / 124, MidH / bh));
            dc.PushTransform(new TranslateTransform(-380, -14));
            DrawBox(dc);
            dc.Pop(); dc.Pop(); dc.Pop();
        }
        // No bar at all: the strip takes their row too.
        Rect strip = new Rect(L, main.Bottom + Gap, X + W - Gap - L, StripH + (AnyBar ? 0 : Gap + BarH));
        DrawStripIn(dc, strip);
        if (BarWbal) {
            Rect bars = BarsRect();
            DrawWbalIn(dc, new Rect(L, RowY, (bars.IsEmpty ? RowR : bars.X - Gap) - L, BarH));
        }
    }

    // ---- module 17: best efforts of the last 30 days ----
    // A bar per duration: filled to this ride's best in % of the 30-day best (gold at a new best), white mark = now.
    const double BestH = 34 + 5 * 26 + 6;
    static readonly Brush BestFill = B("#2F5BD6"), BestDark = B("#06103A");
    // Same size always (user's choice), but muted while you are far from your bests: it lights up when an effort in
    // progress passes 95 % of the 30-day best of its duration (that line highlighted), and a beaten best stays gold
    // with NEW BEST for 30 s.
    const double BestWake = 0.95;
    readonly DateTime[] bestHold = new DateTime[5];
    static readonly Brush BestHot = B("#2F5BD6", 110); static readonly Pen BestGoldPen = FrozenPen(B("#FFD54A"), 2, false);
    void DrawBests(DrawingContext dc) {
        double W = gaugesIn ? BestInW : 320 * WX(17), H = gaugesIn ? GaugesInH : BestH * HY(17), x0 = 14, y0 = 410;
        DateTime t = DateTime.UtcNow;
        bool[] hot = new bool[5], fresh = new bool[5];
        bool awake = Editing;
        for (int i = 0; i < 5; i++) {
            double rf0 = BestRef != null && i < BestRef.Length ? BestRef[i] : 0, now0 = BestNow != null && i < BestNow.Length ? BestNow[i] : double.NaN;
            if (BestRecord != null && i < BestRecord.Length && BestRecord[i]) bestHold[i] = t.AddSeconds(30);
            fresh[i] = bestHold[i] > t;
            hot[i] = fresh[i] || (!double.IsNaN(rf0) && rf0 > 0 && !double.IsNaN(now0) && now0 / rf0 >= BestWake);
            awake |= hot[i];
        }
        PanelRect(dc, new Rect(x0, y0, W, H));
        // A climb found (user): only the two efforts closest to their best, the next climb under them.
        bool climb = ClimbInBanner && ClimbNear;
        int[] rows = { 0, 1, 2, 3, 4 };
        if (climb) {
            double[] score = new double[5];
            for (int i = 0; i < 5; i++) {
                double rf1 = BestRef != null && i < BestRef.Length ? BestRef[i] : 0;
                double rd1 = BestRide != null && i < BestRide.Length ? BestRide[i] : double.NaN, nw1 = BestNow != null && i < BestNow.Length ? BestNow[i] : double.NaN;
                double best = Math.Max(double.IsNaN(rd1) ? 0 : rd1, double.IsNaN(nw1) ? 0 : nw1);
                score[i] = fresh[i] ? 3 : hot[i] ? 2 : rf1 > 0 ? Math.Min(1.5, best / rf1) : -1;
            }
            int a = 0; for (int i = 1; i < 5; i++) if (score[i] > score[a]) a = i;
            int b = a == 0 ? 1 : 0; for (int i = 0; i < 5; i++) if (i != a && score[i] > score[b]) b = i;
            rows = new int[] { Math.Min(a, b), Math.Max(a, b) };
        }
        if (!awake) dc.PushOpacity(0.4);
        Text(dc, "BEST EFFORTS", x0 + 10, y0 + 7, 13, Label, Bold);
        Text(dc, "30 DAYS", x0 + 104, y0 + 8, 11, Soft, Semi);
        if (!string.IsNullOrEmpty(BestNote)) Text(dc, BestNote, x0 + W - 10, y0 + 8, 11, Soft, Semi, 2, W - 170);
        double rh = climb ? 26 : (H - 40) / 5, barX = x0 + 58, barW = Math.Max(40, W - 58 - 118);
        for (int ri = 0; ri < rows.Length; ri++) {
            int i = rows[ri];
            double y = y0 + (climb ? 30 : 34) + ri * rh;
            if (hot[i] && !Editing) dc.DrawRoundedRectangle(fresh[i] ? null : BestHot, fresh[i] ? BestGoldPen : null, new Rect(x0 + 4, y + 1, W - 8, rh - 2), 5, 5);
            string lab = BestLabels != null && i < BestLabels.Length ? BestLabels[i] : "";
            Text(dc, lab, x0 + 10, y + rh / 2 - 9, 13, Label, Bold, 0, 44);
            Rect bar = new Rect(barX, y + rh / 2 - 8, barW, 16);
            dc.DrawRoundedRectangle(Line, null, bar, 4, 4);
            double rf = BestRef != null && i < BestRef.Length ? BestRef[i] : 0;
            if (double.IsNaN(rf) || rf <= 0) { Text(dc, "--", x0 + W - 10, y + rh / 2 - 10, 15, Soft, Bold, 2); continue; }
            double ride = BestRide[i], now = BestNow[i];
            double rp = !double.IsNaN(ride) && ride > 0 ? ride / rf : 0;
            bool gold = rp >= 0.995;
            if (rp > 0) dc.DrawRoundedRectangle(gold ? Gold : BestFill, null, new Rect(bar.X, bar.Y, Math.Max(8, bar.Width * Math.Min(1, rp)), bar.Height), 4, 4);
            if (rp > 0) Text(dc, Math.Round(ride).ToString("0", Inv) + " W  " + Math.Round(100 * rp).ToString("0", Inv) + " %", bar.X + 6, bar.Y, 12, gold ? BestDark : White, Bold, 0, bar.Width - 10);
            if (!double.IsNaN(now) && now > 0) dc.DrawRectangle(White, null, new Rect(bar.X + Math.Max(0, bar.Width * Math.Min(1, now / rf) - 1.5), bar.Y - 3, 3, bar.Height + 6));
            bool rec = BestRecord != null && i < BestRecord.Length && BestRecord[i];
            Text(dc, Math.Round(rf).ToString("0", Inv) + " W", x0 + W - 52, y + rh / 2 - 11, 17, rec ? Gold : White, Bold, 2, 64);
            string dt = fresh[i] ? "NEW BEST" : BestDate != null && i < BestDate.Length ? BestDate[i] : "";
            Text(dc, dt, x0 + W - 10, y + rh / 2 - 7, fresh[i] ? 10 : 11, rec || fresh[i] ? Gold : Soft, fresh[i] ? Bold : Semi, 2, 46);
        }
        if (!awake) dc.Pop();
        if (climb) DrawClimbIn(dc, new Rect(x0 + 4, y0 + 86, W - 8, H - 90), PanelDark);
    }

    // The game info line: the event, the race, the next point on the left; who you watch and the next event on the right.
    void DrawInfo(DrawingContext dc, Rect b) {
        PanelRect(dc, b, PanelDark);
        bool editingSample = Editing && InfoValues.Length == 0 && string.IsNullOrEmpty(StripWatch) && string.IsNullOrEmpty(StripEvent);
        string[] labs = editingSample ? new[] { "", "", "POS", "LAP", "NEXT POINT" } : InfoLabels;
        string[] vals = editingSample ? new[] { "EVENT NAME", "SCRATCH RACE", "12 / 118", "1/3", "1.2 km" } : InfoValues;
        // Right side first: it is never cut. At the far right, the menu button.
        infoMenu = new Rect(b.Right - 3 - (b.Height - 4), b.Y + 2, b.Height - 4, b.Height - 4);
        MenuIcon(dc, infoMenu);
        infoShrink = new Rect(infoMenu.X - 6 - infoMenu.Width, infoMenu.Y, infoMenu.Width, infoMenu.Height);
        ChevronIcon(dc, infoShrink, false);
        double right = infoShrink.X - 12;
        if (!string.IsNullOrEmpty(StripEvent)) right -= Text(dc, StripEvent, right, b.Y + 5, 15, Gold, Bold, 2, b.Width * 0.4) + 18;
        if (!string.IsNullOrEmpty(StripWatch)) {
            right -= Text(dc, StripWatch, right, b.Y + 4, 16, White, Bold, 2, b.Width * 0.3) + 6;
            right -= Text(dc, "WATCHING", right, b.Y + 8, 12, Label, Bold, 2) + 18;
        }
        double x = b.X + 10;
        for (int i = 0; i < vals.Length && i < labs.Length; i++) {
            if (string.IsNullOrEmpty(vals[i])) continue;
            FormattedText lf = string.IsNullOrEmpty(labs[i]) ? null : Ft(labs[i], 12, Label, Bold);
            FormattedText vf = Ft(vals[i], i == 0 ? 16 : 15, White, i == 0 ? Black : Bold);
            double need = (lf == null ? 0 : lf.WidthIncludingTrailingWhitespace + 5) + vf.WidthIncludingTrailingWhitespace;
            if (x + need > right) break;
            if (x > b.X + 10) { dc.DrawEllipse(Soft, null, new Point(x - 9, b.Y + b.Height / 2), 2, 2); }
            if (lf != null) { dc.DrawText(lf, new Point(x, b.Y + 8)); x += lf.WidthIncludingTrailingWhitespace + 5; }
            dc.DrawText(vf, new Point(x, b.Y + (i == 0 ? 4 : 5)));
            x += vf.WidthIncludingTrailingWhitespace + 18;
        }
    }

    // The stats chosen (empty places left out), on two rows (one row for 1 or 2): fewer stats, wider cells.
    void DrawStatsIn(DrawingContext dc, Rect r) {
        PanelRect(dc, r, PanelDark);
        List<int> used = new List<int>();
        for (int i = 0; i < StatLabels.Length && i < 8; i++) if (!string.IsNullOrEmpty(StatLabels[i])) used.Add(i);
        if (used.Count == 0) return;
        int rows = used.Count <= 2 ? 1 : 2, cols = (used.Count + rows - 1) / rows;
        double cw = r.Width / cols, rh = r.Height / rows, vs = rows == 1 ? 42 : 30, ls = rows == 1 ? 14 : 13;
        for (int k = 0; k < used.Count; k++) {
            int i = used[k], col = k % cols, row = k / cols;
            double x = r.X + col * cw, y = r.Y + row * rh;
            if (col > 0) dc.DrawRectangle(Line, null, new Rect(x, y + 8, 1, rh - 16));
            if (row > 0 && col == 0) dc.DrawRectangle(Line, null, new Rect(r.X + 6, y, r.Width - 12, 1));
            Text(dc, StatLabels[i], x + 10, y + 5, ls, Label, Bold, 0, cw - 20);
            ValueUnit(dc, StatValues[i], StatUnits[i], x + cw - 10, y + rh - (rows == 1 ? 12 : 6), vs, White, 2, cw - 20);
        }
    }

    void DrawStripIn(DrawingContext dc, Rect t) {
        PanelRect(dc, t, PanelDark);
        int n = StripCount, k = 0;
        double cw = t.Width / n;
        // Values centred when the strip is taller (no bars under it).
        t = new Rect(t.X, t.Y + (t.Height - StripH) / 2, t.Width, StripH);
        for (int i = 0; i < StripLabels.Length; i++) {
            if (string.IsNullOrEmpty(StripLabels[i])) continue;
            double x = t.X + k * cw;
            if (k > 0) dc.DrawRectangle(Line, null, new Rect(x, t.Y + 8, 1, t.Height - 16));
            Text(dc, StripLabels[i], x + 10, t.Y + 3, 13, Label, Bold, 0, cw - 14);
            ValueUnit(dc, StripValues[i], StripUnits[i], x + 10, t.Y + 45, 28, White, 0, cw - 16);
            k++;
        }
    }

    void DrawWbalIn(DrawingContext dc, Rect b) {
        PanelRect(dc, b, PanelDark);
        Text(dc, "W'BAL", b.X + 10, b.Y + 6, 14, Label, Bold);
        if (double.IsNaN(WbalPct)) { Text(dc, "--", b.Right - 10, b.Y + 4, 16, Soft, Bold, 2); return; }
        Rect bar = new Rect(b.X + 64, b.Y + 8, Math.Max(40, b.Width - 64 - 160), 14);
        dc.DrawRoundedRectangle(Line, null, bar, 7, 7);
        double p = Math.Max(0, Math.Min(100, WbalPct));
        Brush wb = p >= 50 ? B("#68DF31") : p >= 25 ? B("#E7C03F") : p >= 10 ? B("#EF8A52") : B("#FF3B30");
        if (p > 0) dc.DrawRoundedRectangle(wb, null, new Rect(bar.X, bar.Y, Math.Max(bar.Height, bar.Width * p / 100), bar.Height), 7, 7);
        Text(dc, WbalText, b.Right - 10, b.Y + 4, 16, White, Bold, 2, 150);
    }

    void DrawMain(DrawingContext dc) {
        Rect m = new Rect(745, 74, 430, 104);
        PanelRect(dc, m);
        Brush pb = White;
        if (!double.IsNaN(PowerNow) && Ftp > 0 && PowerNow > 0) pb = ZoneOf(PowerNow / Ftp) >= 4 ? Zone[ZoneOf(PowerNow / Ftp)] : White;
        ValueUnit(dc, Hr, "", m.X + 65, m.Y + 52, 42, White, 1, 120);
        Text(dc, "bpm", m.X + 65, m.Y + 54, 15, Soft, Semi, 1);
        Text(dc, HrSub, m.X + 65, m.Y + 78, 16, Soft, Semi, 1, 120);
        ValueUnit(dc, Power, "W", m.X + 215, m.Y + 68, 64, pb, 1, 170);
        Text(dc, PowerSub, m.X + 215, m.Y + 78, 16, Soft, Semi, 1, 170);
        ValueUnit(dc, Cadence, "", m.X + 365, m.Y + 52, 42, White, 1, 120);
        Text(dc, "rpm", m.X + 365, m.Y + 54, 15, Soft, Semi, 1);
        Text(dc, CadenceSub, m.X + 365, m.Y + 78, 16, Soft, Semi, 1, 120);
    }

    // ---- module 16: draft and braking, two bars side by side under the W'bal bar ----
    double barDraft = double.NaN, barBrake;
    bool barEstimated;
    readonly DrawingVisual barLayer = new DrawingVisual();
    public void SetDraftBrake(double draftPercent, double brakePercent, bool brakeEstimated) {
        bool same = (double.IsNaN(barDraft) ? double.IsNaN(draftPercent) : Math.Abs(barDraft - draftPercent) < 0.5) && Math.Abs(barBrake - brakePercent) < 0.5 && barEstimated == brakeEstimated;
        if (same) return;
        barDraft = draftPercent; barBrake = brakePercent; barEstimated = brakeEstimated;
        if (IsVisible) RedrawDraftBar();
    }
    void RedrawDraftBar() {
        using (DrawingContext dc = barLayer.RenderOpen()) {
            if (!Show[2] || (Waiting && !Editing) || Shrunk || ActualWidth < 100 || ActualHeight < 100) return;
            Rect r = BarsRect();
            if (r.IsEmpty) return;
            dc.PushOpacity(Live || Editing ? 1 : 0.55);
            dc.PushTransform(new MatrixTransform(mat[2]));
            DrawDraftBar(dc, r);
            dc.Pop(); dc.Pop();
        }
    }
    // Orange with no shelter, yellow at 25 %, lime at 50 %, green from 75 % (as on the draft dial).
    static readonly Brush[] DraftTone = { B("#EF8A52"), B("#E7C03F"), B("#B4DC38"), B("#68DF31") };
    static readonly Brush BrakeRed = B("#FF3B30");
    void DrawDraftBar(DrawingContext dc, Rect b) {
        PanelRect(dc, b, PanelDark);
        Rect dr = b, br = b;
        if (BarDraft && BarBrake) { dr = new Rect(b.X, b.Y, b.Width / 2, b.Height); br = new Rect(dr.Right, b.Y, b.Width / 2, b.Height); dc.DrawRectangle(Line, null, new Rect(dr.Right, b.Y + 6, 1, b.Height - 12)); }
        if (BarDraft) {
            double dp = double.IsNaN(barDraft) ? 0 : Math.Max(0, Math.Min(100, barDraft));
            Brush db = DraftTone[dp >= 75 ? 3 : dp >= 50 ? 2 : dp >= 25 ? 1 : 0];
            BarSegment(dc, dr, "DRAFT", dp > 0.5 ? dp : 0, db, double.IsNaN(barDraft) ? "--" : Math.Round(dp).ToString(Inv) + " %", double.IsNaN(barDraft) ? Soft : db);
        }
        if (BarBrake) {
            // The game's braking strength (ON / OFF when it is only guessed).
            double kp = Math.Max(0, Math.Min(100, barBrake));
            bool on = kp > 0.5;
            BarSegment(dc, br, "BRAKE", on ? (barEstimated ? 100 : kp) : 0, BrakeRed, on ? (barEstimated ? "ON" : Math.Round(kp).ToString(Inv) + " %") : "OFF", on ? BrakeRed : Soft);
        }
    }
    // Label, bar filled to pct, value at the right.
    void BarSegment(DrawingContext dc, Rect s, string label, double pct, Brush fill, string value, Brush valueBrush) {
        Text(dc, label, s.X + 10, s.Y + 6, 14, Label, Bold);
        Rect bar = new Rect(s.X + 66, s.Y + 8, Math.Max(30, s.Width - 66 - 70), 14);
        dc.DrawRoundedRectangle(Line, null, bar, 7, 7);
        if (pct > 0) dc.DrawRoundedRectangle(fill, null, new Rect(bar.X, bar.Y, Math.Max(bar.Height, bar.Width * pct / 100), bar.Height), 7, 7);
        Text(dc, value, s.Right - 10, s.Y + 4, 16, valueBrush, Bold, 2, 60);
    }

    void DrawWbal(DrawingContext dc) {
        if (!double.IsNaN(WbalPct)) {
            Rect b = new Rect(745, 184, 430, 30);
            PanelRect(dc, b);
            Text(dc, "W'BAL", b.X + 10, b.Y + 6, 14, Label, Bold);
            Rect bar = new Rect(b.X + 64, b.Y + 8, 220, 14);
            dc.DrawRoundedRectangle(Line, null, bar, 7, 7);
            double p = Math.Max(0, Math.Min(100, WbalPct));
            Brush wb = p >= 50 ? B("#68DF31") : p >= 25 ? B("#E7C03F") : p >= 10 ? B("#EF8A52") : B("#FF3B30");
            if (p > 0) dc.DrawRoundedRectangle(wb, null, new Rect(bar.X, bar.Y, Math.Max(bar.Height, bar.Width * p / 100), bar.Height), 7, 7);
            Text(dc, WbalText, b.Right - 10, b.Y + 4, 16, White, Bold, 2, 130);
        }
    }

    // A wind dial (set by the widget), drawn into a picture for the map when the wind changes.
    public FrameworkElement MapDial;
    static readonly Brush MapDialBack = B("#060E30", 175);
    ImageSource dialImg;
    double dialKeyA = double.NaN, dialKeyB, dialKeyS;
    ImageSource MapDialImage(Size size) {
        double sc = Math.Max(1, Math.Sqrt(mat[6].M11 * mat[6].M11 + mat[6].M12 * mat[6].M12)) * 1.5;
        double ka = Math.Round(WindFrom / 4), kb = Math.Round(WindKmh);
        if (dialImg != null && ka == dialKeyA && kb == dialKeyB && sc == dialKeyS) return dialImg;
        try {
            MapDial.Width = size.Width; MapDial.Height = size.Height;
            MapDial.Measure(size);
            MapDial.Arrange(new Rect(size));
            MapDial.UpdateLayout();
            RenderTargetBitmap rtb = new RenderTargetBitmap((int)Math.Ceiling(size.Width * sc), (int)Math.Ceiling(size.Height * sc), 96 * sc, 96 * sc, PixelFormats.Pbgra32);
            rtb.Render(MapDial);
            rtb.Freeze();
            dialImg = rtb; dialKeyA = ka; dialKeyB = kb; dialKeyS = sc;
        } catch { }
        return dialImg;
    }

    TpvMapScene BuildMapScene() {
        TpvMapScene sc = new TpvMapScene();
        Rect r = MapRect();
        sc.K = 490 / MapMetersAcross; sc.Cx = r.X + r.Width / 2; sc.Cy = r.Y + r.Height * 0.62;
        sc.Opacity = Live || Editing ? 1 : 0.55;
        sc.HasPose = !double.IsNaN(meX);
        sc.Gold = Gold; sc.Mate = Mate;
        DrawingGroup under = new DrawingGroup();
        using (DrawingContext dc = under.Open()) dc.DrawRoundedRectangle(PanelDark, new Pen(B("#9DBBFF", 90), 1.5), r, 10, 10);
        sc.Under = FrozenDrawing(under);
        RectangleGeometry clip = new RectangleGeometry(r, 10, 10);
        clip.Freeze();
        sc.Clip = clip;
        double cx = sc.Cx, cy = sc.Cy;
        if (sc.HasPose) {
            double px = 1 / sc.K;
            // How far the map can show from you, in meters, plus a margin: the picture is made again before it runs out.
            double view = Math.Sqrt(Math.Pow(r.Width / 2, 2) + Math.Pow(r.Height * 0.62, 2)) / sc.K;
            bool sat = Satellite;
            if (bgDrawing == null || bgDirty || bgSat != sat || Math.Abs(meX - bgX) > 400 || Math.Abs(meZ - bgZ) > 400 || bgHalf < view + 450) {
                bgX = meX; bgZ = meZ; bgSat = sat; bgDirty = false; bgHalf = view + 600;
                DrawingGroup bg = new DrawingGroup();
                using (DrawingContext dc = bg.Open()) {
                    bool inWorld = sat && DrawWorld(dc, px);
                    if (!inWorld && sat && !string.IsNullOrEmpty(TileRoot) && !double.IsNaN(origLat)) DrawSatellite(dc, bgHalf * 1.42);
                    if (road != null) {
                        dc.DrawGeometry(null, new Pen(B("#000000", 140), 13 * px) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, road);
                        dc.DrawGeometry(null, new Pen(B("#8A93AD"), 9 * px) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, road);
                    }
                    // Keeps the picture's square even where nothing is drawn.
                    dc.DrawRectangle(Brushes.Transparent, null, new Rect(bgX - bgHalf, bgZ - bgHalf, 2 * bgHalf, 2 * bgHalf));
                }
                bgDrawing = FrozenDrawing(bg);
            }
            sc.Bg = bgDrawing;
            sc.BgRect = new Rect(bgX - bgHalf, bgZ - bgHalf, 2 * bgHalf, 2 * bgHalf);
            // Sharp enough on screen: the map's size on screen, with a margin for high-DPI screens.
            double onScreen = Math.Sqrt(mat[6].M11 * mat[6].M11 + mat[6].M12 * mat[6].M12);
            sc.BgPpm = sc.K * Math.Max(0.5, onScreen) * 1.5;
            DrawingGroup scene = new DrawingGroup();
            using (DrawingContext dc = scene.Open()) {
                // Your recent trail (the last 1.5 km), drawn each frame.
                int from = Math.Max(0, trail.Count - 500);
                if (trail.Count - from > 1) {
                    StreamGeometry g = new StreamGeometry();
                    using (StreamGeometryContext gc = g.Open()) {
                        gc.BeginFigure(trail[from], false, false);
                        for (int i = from + 1; i < trail.Count; i++) gc.LineTo(trail[i], true, true);
                    }
                    g.Freeze();
                    dc.DrawGeometry(null, new Pen(road != null ? B("#4F76F5", 200) : B("#8A93AD"), (road != null ? 4 : 9) * px) { LineJoin = PenLineJoin.Round }, g);
                }
            }
            sc.Scene = FrozenDrawing(scene);
            sc.OtherX = (double[])otherX.Clone(); sc.OtherZ = (double[])otherZ.Clone(); sc.OtherMate = (bool[])otherMate.Clone();
            sc.BaseX = othersBaseX; sc.BaseZ = othersBaseZ;
        }
        DrawingGroup over = new DrawingGroup();
        using (DrawingContext dc = over.Open()) {
            if (sc.HasPose) {
                // You: an arrow pointing up (the map turns with you).
                StreamGeometry a = new StreamGeometry();
                using (StreamGeometryContext gc = a.Open()) {
                    gc.BeginFigure(new Point(cx, cy - 16), true, true);
                    gc.LineTo(new Point(cx + 12, cy + 12), true, true);
                    gc.LineTo(new Point(cx, cy + 5), true, true);
                    gc.LineTo(new Point(cx - 12, cy + 12), true, true);
                }
                a.Freeze();
                dc.DrawGeometry(White, new Pen(Brushes.Black, 2), a);
            } else {
                Text(dc, "Map: waiting for your position", cx, cy - 10, 16, Soft, Semi, 1);
            }
        if (HasMapBar) {
            Rect bar = new Rect(r.X, r.Bottom + 4, r.Width, 32);
            PanelRect(dc, bar);
            double subW = string.IsNullOrEmpty(MapSub) ? 0 : Text(dc, MapSub, bar.Right - 12, bar.Y + 4, 18, Gold, Bold, 2, 150);
            Text(dc, MapTitle, bar.X + 12, bar.Y + 4, 18, White, Bold, 0, bar.Width - 36 - subW);
        }
        // Wind, top right: the wind dial (where it blows from, head / cross / tail).
        if (MapDial != null && !double.IsNaN(WindFrom)) {
            Rect wr = new Rect(r.Right - 242, r.Y + 6, 236, 88);
            dc.DrawRoundedRectangle(MapDialBack, null, wr, 8, 8);
            ImageSource wi = MapDialImage(wr.Size);
            if (wi != null) dc.DrawImage(wi, wr);
        }
        if (!double.IsNaN(SlopeNow)) {
            Brush sb = Slope[SlopeOf(SlopeNow)];
            ValueUnit(dc, Math.Round(SlopeNow).ToString(Inv), "%", r.Right - 12, r.Bottom - 12, 44, SlopeNow >= 3 ? sb : White, 2);
        }
        }
        sc.Over = FrozenDrawing(over);
        return sc;
    }

    // Text with a dark shadow, readable straight on the game.
    static readonly Brush TextShadow = B("#000000", 190);
    static double TextS(DrawingContext dc, string s, double x, double y, double size, Brush b, Typeface t, int align = 0, double maxWidth = 0) {
        Text(dc, s, x + 1.5, y + 1.5, size, TextShadow, t, align, maxWidth);
        return Text(dc, s, x, y, size, b, t, align, maxWidth);
    }
    // Compact since 2026-12-10 (user: too wide and imposing): narrower, lower rows, lighter panel; still the rider at
    // the front of each group (the game's "leader"). Right edge just left of the game's own Nearest Riders list.
    static readonly Brush GroupsPanel = B("#0B1A52", 165);
    // Short texts (user: limit the characters): "W. Shannon", 14 characters at most.
    static string ShortName(string n) {
        if (string.IsNullOrEmpty(n)) return n;
        n = n.Trim();
        if (n.Length > 12) {
            string[] w = n.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            if (w.Length > 1) n = w[0].Substring(0, 1) + ". " + w[w.Length - 1];
        }
        return n.Length > 14 ? n.Substring(0, 13) + "\u2026" : n;
    }
    // The trend as the change of the gap per minute: "-2.4 s/min" closing / coming, "+1.1 s/min" pulling away /
    // dropping, "=" stable (the colour still says good or bad).
    static string ShortTrend(string t) {
        if (string.IsNullOrEmpty(t)) return t;
        if (t == "stable") return "= stable";
        System.Text.RegularExpressions.Match m = System.Text.RegularExpressions.Regex.Match(t, @"^(closing|coming|pulling away|dropping)\s+([\d.]+)");
        if (!m.Success) return t;
        bool shrinking = m.Groups[1].Value == "closing" || m.Groups[1].Value == "coming";
        return (shrinking ? "\u2212" : "+") + m.Groups[2].Value + " s/min";
    }
    // ---- next climb (module 18): before it, how far its foot is; on it, what is left; a profile coloured by slope ----
    static readonly Brush[] ClimbBrush = { B("#68DF31"), B("#FFD54A"), B("#EF8A52"), B("#E5484D"), B("#A23BEC") };
    static Brush SlopeBrush(double s) { return s < 3 ? ClimbBrush[0] : s < 6 ? ClimbBrush[1] : s < 9 ? ClimbBrush[2] : s < 12 ? ClimbBrush[3] : ClimbBrush[4]; }
    static string ClimbKm(double m) { return m < 1000 ? (Math.Round(m / 10) * 10).ToString("0", Inv) + " m" : (m / 1000).ToString("0.0", Inv) + " km"; }
    // In the banner (user): under the best efforts, only while a climb is found; else its own module at the bottom left.
    bool ClimbInBanner { get { return gaugesIn && Show[17] && Show[18]; } }
    // Shown only from 1 km before its foot (user), and while on it.
    const double ClimbShowFrom = 1000;
    bool ClimbNear { get { return ClimbOn && (ClimbIn || ClimbDist <= ClimbShowFrom); } }
    void DrawClimb(DrawingContext dc) {
        if (ClimbInBanner || (!ClimbNear && !Editing)) return;
        DrawClimbIn(dc, new Rect(14, 868, 300, 128), Panel);
    }
    void DrawClimbIn(DrawingContext dc, Rect R, Brush bg) {
        bool sample = !ClimbNear;
        double k = R.Height / 128;
        double[] sl = sample ? new double[] { 2, 4, 5, 7, 6, 9, 11, 8, 6, 4 } : (ClimbSlopes ?? new double[0]);
        bool inIt = !sample && ClimbIn, alert = !sample && !ClimbIn && ClimbDist <= 500;
        dc.DrawRoundedRectangle(alert ? Mine : bg, null, R, 8 * k, 8 * k);
        double x0 = R.X + 12 * k, xr = R.Right - 12 * k;
        Text(dc, inIt ? "CLIMBING" : "NEXT CLIMB", x0, R.Y + 10 * k, 14 * k, alert ? White : Label, Bold);
        string head = sample ? "IN 2.3 km" : inIt ? ClimbKm(ClimbLen) + " TO TOP" : "IN " + ClimbKm(ClimbDist);
        Text(dc, head, xr, R.Y + 3 * k, 22 * k, White, Bold, 2, R.Width * 0.6);
        string sub = sample ? "1.8 km · 6.4 % · +115 m"
            : inIt ? "+" + ClimbGain.ToString("0", Inv) + " m left · avg " + ClimbAvg.ToString("0.0", Inv) + " %"
            : ClimbKm(ClimbLen) + " · " + ClimbAvg.ToString("0.0", Inv) + " % · +" + ClimbGain.ToString("0", Inv) + " m";
        Text(dc, sub, x0, R.Y + 33 * k, 18 * k, White, Bold, 0, xr - x0);
        Rect P = new Rect(x0, R.Y + 60 * k, xr - x0, 40 * k);
        int n = sl.Length;
        if (n > 0) {
            double[] el = new double[n + 1];
            for (int i = 0; i < n; i++) el[i + 1] = el[i] + Math.Max(0, sl[i]);
            double top = Math.Max(1e-6, el[n]), bw = P.Width / n;
            double doneX = sample ? P.X + P.Width * 0.35 : P.X + P.Width * Math.Max(0, Math.Min(1, ClimbDone / (n * ClimbStep)));
            bool mark = inIt || sample;
            for (int i = 0; i < n; i++) {
                double xa = P.X + i * bw, xb = Math.Min(P.Right, xa + bw + 0.6);
                double ya = P.Bottom - 4 - (P.Height - 4) * el[i] / top, yb = P.Bottom - 4 - (P.Height - 4) * el[i + 1] / top;
                StreamGeometry g = new StreamGeometry();
                using (StreamGeometryContext c = g.Open()) {
                    c.BeginFigure(new Point(xa, P.Bottom), true, true);
                    c.LineTo(new Point(xa, ya), false, false); c.LineTo(new Point(xb, yb), false, false); c.LineTo(new Point(xb, P.Bottom), false, false);
                }
                g.Freeze();
                bool past = mark && xa + bw <= doneX;
                if (past) dc.PushOpacity(0.35);
                dc.DrawGeometry(SlopeBrush(sl[i]), null, g);
                if (past) dc.Pop();
            }
            if (mark) dc.DrawRectangle(White, null, new Rect(doneX - 1, P.Y - 2, 2, P.Height + 2));
        }
        double ty = R.Y + 104 * k, fs = 15 * k;
        if (inIt) { if (!double.IsNaN(ClimbNext)) Text(dc, "NEXT 200 m  " + ClimbNext.ToString("0", Inv) + " %", x0, ty, fs, SlopeBrush(ClimbNext), Bold); }
        else { double mx = sample ? 11 : ClimbMax; Text(dc, "MAX " + mx.ToString("0", Inv) + " %", x0, ty, fs, SlopeBrush(mx), Bold); }
        double eta = sample ? 400 : ClimbEta, wt = sample ? 285 : ClimbWatts;
        if (!double.IsNaN(eta) && eta > 0) {
            int sec = (int)Math.Round(eta);
            Text(dc, "~" + (sec / 60) + ":" + (sec % 60).ToString("00") + (wt > 0 ? " @ " + wt.ToString("0", Inv) + " W" : ""), xr, ty, fs, Soft, Bold, 2);
        }
    }

    void DrawGroups(DrawingContext dc) {
        if (groups.Count == 0) return;
        // Narrow and tall (user): name, front rider, gap and trend each on their own short line.
        const double TW = 140, bw = 54, labW = 74;
        double top = 372, rowH = Math.Min(104, 560.0 / groups.Count) * HY(7), bx = 1622 - 2 - labW - 6 - bw, bh = Math.Min(50, rowH - 10);
        // Rows closer together (more groups, or a lower height chosen): the texts shrink with them, never overlap.
        double fk = Math.Max(0.55, Math.Min(1, rowH / 92.0));
        // Background only behind the texts (user): one snug box per text block, no big panel.
        if (!string.IsNullOrEmpty(GroupsTop)) {
            double gw = Ft(GroupsTop, 19, White, Bold).WidthIncludingTrailingWhitespace;
            dc.DrawRoundedRectangle(GroupsPanel, null, new Rect(bx - 10 - gw - 7, top - 34, gw + 14, 30), 6, 6);
            TextS(dc, GroupsTop, bx - 10, top - 31, 19, White, Bold, 2);
        }
        dc.DrawRectangle(B("#FFFFFF", 110), null, new Rect(bx + bw / 2 - 1, top + bh / 2, 2, rowH * (groups.Count - 1)));
        for (int i = 0; i < groups.Count; i++) {
            GroupRow g = groups[i];
            double y = top + i * rowH, ty = y;
            dc.DrawRoundedRectangle(g.Mine ? Mine : Box, new Pen(B("#000000", 120), 1), new Rect(bx, y, bw, bh), 5, 5);
            double nk = Math.Min(1, bh / 50);
            {
                string ln = string.IsNullOrEmpty(g.Leader) ? "" : ShortName(g.Leader), tr = string.IsNullOrEmpty(g.Trend) ? "" : ShortTrend(g.Trend);
                double mw = Ft(g.Label ?? "", 21 * fk, White, Bold).WidthIncludingTrailingWhitespace;
                if (ln != "") mw = Math.Max(mw, Ft(ln, 17 * fk, White, Semi).WidthIncludingTrailingWhitespace);
                mw = Math.Max(mw, Ft(g.Sub ?? "", 17 * fk, Soft, Bold).WidthIncludingTrailingWhitespace);
                if (tr != "") mw = Math.Max(mw, Ft(tr, 15 * fk, Soft, Bold).WidthIncludingTrailingWhitespace);
                mw = Math.Min(TW, mw);
                double th = (24 + (ln != "" ? 20 : 0) + 20 + (tr != "" ? 18 : 0)) * fk;
                dc.DrawRoundedRectangle(GroupsPanel, null, new Rect(bx - 10 - mw - 7, y - 3, mw + 14, th + 4), 6, 6);
            }
            Text(dc, g.Size.ToString(Inv), bx + bw / 2, y + bh / 2 - 17 * nk, 28 * nk, White, Bold, 1, bw - 4);
            TextS(dc, g.Label, bx - 10, ty, 21 * fk, White, Bold, 2, TW); ty += 24 * fk;
            if (!string.IsNullOrEmpty(g.Leader)) { TextS(dc, ShortName(g.Leader), bx - 10, ty, 17 * fk, White, Semi, 2, TW); ty += 20 * fk; }
            TextS(dc, g.Sub, bx - 10, ty, 17 * fk, Soft, Bold, 2, TW); ty += 20 * fk;
            if (!string.IsNullOrEmpty(g.Trend)) TextS(dc, ShortTrend(g.Trend), bx - 10, ty, 15 * fk, g.Tone == 1 ? Mate : g.Tone == 2 ? Faster : Soft, Bold, 2, TW);
            if (!string.IsNullOrEmpty(g.After) && i < groups.Count - 1) {
                Rect lab = new Rect(bx + bw + 6, y + bh + (rowH - bh) / 2 - 13, labW, 26);
                dc.DrawRoundedRectangle(PanelDark, null, lab, 5, 5);
                Text(dc, g.After, lab.X + labW / 2, lab.Y + 3, 16, White, Bold, 1, labW - 4);
            }
        }
    }

    void DrawRiders(DrawingContext dc) {
        if (riders.Count == 0) return;
        double top = 368, rowH = 56;
        Rect r = new Rect(1627, top, 278, 24 + rowH * riders.Count + (string.IsNullOrEmpty(RidersMore) ? 4 : 22));
        PanelRect(dc, r);
        Text(dc, "NEAREST RIDERS", r.X + r.Width / 2, top + 3, 15, Label, Bold, 1);
        double y = top + 24;
        foreach (RiderRow x in riders) {
            if (x.Me) dc.DrawRectangle(Mine, null, new Rect(r.X + 2, y, r.Width - 4, rowH - 2));
            else dc.DrawRectangle(Line, null, new Rect(r.X + 6, y + rowH - 2, r.Width - 12, 1));
            bool hasBib = !string.IsNullOrEmpty(x.Bib);
            if (hasBib) {
                dc.DrawRoundedRectangle(x.Mate ? B("#3DA62E") : B("#5AE0E0", 220), null, new Rect(r.X + 6, y + 5, 34, 20), 3, 3);
                Text(dc, x.Bib, r.X + 23, y + 5, 14, B("#06103A"), Bold, 1, 32);
            }
            double cw = FlagOrCode(dc, x.Country, r.Right - 8, y + 6, 27, 18, true);
            Text(dc, x.Name, r.Right - 14 - cw, y + 2, 19, x.Mate && !x.Me ? Mate : White, Bold, 2, r.Width - (hasBib ? 64 : 22) - cw);
            Brush sp = x.Tone == 1 ? Faster : x.Tone == 2 ? Slower : White;
            ValueUnit(dc, x.Speed, "km/h", r.X + 8, y + 50, 25, sp, 0, 110);
            Text(dc, x.Gap, r.X + 165, y + 30, 17, White, Bold, 1, 80);
            Text(dc, x.Team, r.Right - 8, y + 31, 15, White, Bold, 2, 60);
            y += rowH;
        }
        if (!string.IsNullOrEmpty(RidersMore)) Text(dc, RidersMore, r.X + r.Width / 2, y, 15, Soft, Semi, 1);
    }

    void DrawProfile(DrawingContext dc) {
        if (profH == null || profH.Length < 2) return;
        Rect r = DesignRect(9);
        Rect plot = new Rect(r.X, r.Y + 20, r.Width, Math.Max(10, r.Height - 38));
        dc.DrawRoundedRectangle(PanelDark, null, new Rect(r.X, plot.Y - 2, r.Width, r.Bottom - plot.Y + 2), 4, 4);
        double low = double.MaxValue, high = double.MinValue;
        foreach (double v in profH) if (!double.IsNaN(v)) { low = Math.Min(low, v); high = Math.Max(high, v); }
        if (low > high) return;
        double range = Math.Max(15, high - low);
        int n = profH.Length;
        for (int i = 0; i + 1 < n; i++) {
            if (double.IsNaN(profH[i]) || double.IsNaN(profH[i + 1])) continue;
            double x1 = plot.X + plot.Width * i / (n - 1), x2 = plot.X + plot.Width * (i + 1) / (n - 1);
            double y1 = plot.Bottom - (profH[i] - low) / range * plot.Height, y2 = plot.Bottom - (profH[i + 1] - low) / range * plot.Height;
            StreamGeometry g = new StreamGeometry();
            using (StreamGeometryContext c = g.Open()) {
                c.BeginFigure(new Point(x1, plot.Bottom), true, true);
                c.LineTo(new Point(x1, y1), true, false); c.LineTo(new Point(x2, y2), true, false); c.LineTo(new Point(x2, plot.Bottom), true, false);
            }
            g.Freeze();
            double sl = profS != null && i < profS.Length && !double.IsNaN(profS[i]) ? profS[i] : 0;
            dc.DrawGeometry(Slope[SlopeOf(sl)], null, g);
        }
        // Distance marks under it, from you.
        double span = profPast + profAhead;
        double step = profAhead <= 600 ? 100 : profAhead <= 1500 ? 250 : profAhead <= 3000 ? 500 : profAhead <= 6000 ? 1000 : 2000;
        for (double m = 0; m <= profAhead + 0.1; m += step) {
            double x = plot.X + plot.Width * (m + profPast) / span;
            dc.DrawRectangle(Soft, null, new Rect(x - 0.5, plot.Bottom, 1, 4));
            string lab = m >= 1000 ? (m / 1000).ToString("0.#", Inv) + " km" : m.ToString("0", Inv) + " m";
            Text(dc, lab, x, plot.Bottom + 2, 13, White, Semi, m == 0 ? 0 : 1);
        }
        // You and the riders near you.
        double meXp = plot.X + plot.Width * profPast / span;
        for (int i = 0; i < markM.Length && i < markName.Length; i++) {
            double m = markM[i];
            if (m < -profPast || m > profAhead) continue;
            double x = plot.X + plot.Width * (m + profPast) / span;
            dc.DrawRectangle(Gold, null, new Rect(x - 1, plot.Y - 4, 2, plot.Height + 4));
            FormattedText f = Ft(markName[i], 13, White, Bold);
            Rect box = new Rect(x - f.Width / 2 - 4, r.Y, f.Width + 8, 18);
            dc.DrawRoundedRectangle(Panel, null, box, 3, 3);
            dc.DrawText(f, new Point(box.X + 4, box.Y + 0.5));
        }
        StreamGeometry me = new StreamGeometry();
        using (StreamGeometryContext c = me.Open()) {
            c.BeginFigure(new Point(meXp, plot.Y + 4), true, true);
            c.LineTo(new Point(meXp - 9, plot.Y - 10), true, true); c.LineTo(new Point(meXp + 9, plot.Y - 10), true, true);
        }
        me.Freeze();
        dc.DrawGeometry(White, new Pen(Brushes.Black, 1.5), me);
        if (!string.IsNullOrEmpty(ProfileText)) Text(dc, ProfileText, r.Right - 6, r.Y, 14, White, Bold, 2);
    }
}
'@
