# Game HUD mode: one transparent, click-through layer over the game window, laid out like the game's own HUD
# (stats top left, power in the middle, map top right, groups and nearest riders on the right, road profile at
# the bottom). It follows the window's size and shape; everything is drawn for 1920 x 1010 and scaled.
Add-Type -ReferencedAssemblies ([Windows.FrameworkElement].Assembly.Location), ([Windows.UIElement].Assembly.Location), ([Windows.Threading.Dispatcher].Assembly.Location), 'System.Xaml' @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

// ---- the game's virtual gear keys: + and - pressed while the game is in front (its log, which has the gear, is locked during a ride).
// Only those keys are looked at; nothing else typed is kept. Own thread, so a busy widget never slows the keyboard.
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

public sealed class TpvHud : FrameworkElement {
    public const double RefW = 1920, RefH = 1010;
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    static readonly Typeface Bold = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
    static readonly Typeface Semi = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
    static readonly Typeface Black = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Black, FontStretches.Normal);
    static Brush B(string c, byte a = 255) { Color col = (Color)ColorConverter.ConvertFromString(c); col.A = a; SolidColorBrush b = new SolidColorBrush(col); b.Freeze(); return b; }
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
    public const int Modules = 17;
    public bool[] Show = { true, true, true, true, true, true, true, true, true, true, true, false, false, false, false, true, true };
    public double[] Size = Ones(), SizeW = Ones(), SizeH = Ones();
    static double[] Ones() { double[] a = new double[Modules]; for (int i = 0; i < Modules; i++) a[i] = 1; return a; }
    // The W'bal phrase and its colour.
    public string PhraseText;
    public Brush PhraseBrush;
    public double[] OffX = new double[Modules], OffY = new double[Modules];
    public static readonly string[] Names = { "Stats + zone bars", "Gear / lap + tactics", "Top strip", "Power, HR, cadence", "W'bal", "Finish results", "Map + wind + slope", "Groups", "Nearest riders", "Road profile", "Coach alerts (BRAKES...)", "W'bal gauge", "Power dial", "Draft / brake dial", "Wind dial", "W'bal phrase", "Draft / brake bars" };
    // The coach's message (BRAKES ARE ALLOWED...) and the reason under it; fast = orange, else red.
    public string AlertText, AlertSub;
    public bool AlertFast;
    // Up to 8 stats and 5 strip cells; an empty label leaves the cell empty.
    public string BoxLabel, BoxValue, BoxNote;
    public bool Live;
    public string[] StatLabels = { "TIME", "RIDE", "DIST", "SPEED", "CLIMB", "AVG", "TSS", "WORK" };
    public string[] StatValues = new string[8], StatUnits = new string[8];
    public string[] StripLabels = new string[16], StripValues = new string[16], StripUnits = new string[16];
    // The strip: one place per value chosen (empty ones are left out), 111 px each, centered; the line under it at least 557 wide.
    int StripCount { get { int n = 0; for (int i = 0; i < StripLabels.Length; i++) if (!string.IsNullOrEmpty(StripLabels[i])) n++; return Math.Max(1, n); } }
    // The strip fills the width left between the parts on the left (stats, gear box) and the game's own map (its left edge,
    // in reference pixels from the right side of the game window); set by Layout in the strip's own design pixels.
    public double StripRightRef = 1372;
    double stripA = 683, stripB = 1240;
    Rect StripRect() { return new Rect(stripA, 14, stripB - stripA, 56); }
    Rect StripBarRect() { return new Rect(stripA, 74, stripB - stripA, 24); }
    void FitStrip(double w, double s) {
        double left = 14 * s;
        if (Show[0]) left = Math.Max(left, Bounds[0].Right);
        if (Show[1]) left = Math.Max(left, Bounds[1].Right);
        left += 10 * s;
        double right = w - (RefW - StripRightRef) * s;
        Matrix inv = mat[2];
        if (!inv.HasInverse) return;
        inv.Invert();
        double a = inv.Transform(new Point(left, 0)).X, b = inv.Transform(new Point(right, 0)).X;
        if (b - a < 300) { a = 683; b = 1240; }
        stripA = a; stripB = b;
    }
    // The line under the strip: who you watch (when it is not you) and your next event.
    public string StripWatch = "", StripEvent = "";
    bool HasStripBar { get { return !string.IsNullOrEmpty(StripWatch) || !string.IsNullOrEmpty(StripEvent); } }
    public string Hr, HrSub, Power, PowerSub, Cadence, CadenceSub;
    public double PowerNow = double.NaN, Ftp = 250, HrNow = double.NaN, HrMax = 185, WbalPct = double.NaN;
    public string WbalText;
    public double WindFrom = double.NaN, WindKmh, SlopeNow = double.NaN;

    sealed class GroupRow { public string Label, Sub, After, Trend; public int Size, Tone; public bool Mine; }
    sealed class RiderRow { public string Bib, Name, Country, Speed, Gap, Team; public int Tone; public bool Me, Mate; }
    sealed class ResultRow { public string Pos, Name, Country, Time; public bool Me; }
    readonly List<GroupRow> groups = new List<GroupRow>();
    readonly List<RiderRow> riders = new List<RiderRow>();
    readonly List<ResultRow> results = new List<ResultRow>();
    public string RidersMore, ResultsFooter, GroupsTop;

    public void ClearGroups() { groups.Clear(); }
    // tone: 0 neutral, 1 good for you (green), 2 bad for you (orange).
    public void AddGroup(string label, string sub, int size, bool mine, string after, string trend, int tone) { groups.Add(new GroupRow { Label = label, Sub = sub, Size = size, Mine = mine, After = after, Trend = trend, Tone = tone }); }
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
        bool show = !MapOff && Show[6] && ActualWidth >= 100 && ActualHeight >= 100;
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

    public void Refresh() {
        drawVersion++;
        mapDirty = true;
        for (int m = 0; m < Modules; m++) {
            if (hosted[m] == null) continue;
            Visibility v = Show[m] ? Visibility.Visible : Visibility.Collapsed;
            if (hosted[m].Visibility != v) hosted[m].Visibility = v;
            hosted[m].Opacity = Live || Editing ? 1 : 0.55;
        }
        if (!Editing) Cursor = null;
        Relayout();
    }
    void Relayout() { InvalidateMeasure(); InvalidateArrange(); InvalidateVisual(); }

    // ---- gauges of the widget, shown as HUD modules 11 to 14 ----
    static readonly double[] HostW = { 320, 240, 240, 240 };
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
        hostedSize[m] = new System.Windows.Size(HostW[m - 11], 168);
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
    public event EventHandler Moved, Resized, ShowChanged, SelectedChanged, Done, RiderClicked;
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
    Rect doneRect = Rect.Empty;
    void Select(int m) { if (Selected != m) { Selected = m; Fire(SelectedChanged); } }
    // A hidden part under the mouse (shown as a dashed frame while editing).
    int GhostAt(Point p) {
        for (int m = Modules - 1; m >= 0; m--) { if (Show[m]) continue; Rect r = Bounds[m]; if (r.Width >= 4 && r.Height >= 4 && r.Contains(p)) return m; }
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
        for (int m = Modules - 1; m >= 0; m--) { if (!Show[m]) continue; Rect r = Bounds[m]; r.Inflate(6, 6); if (r.Contains(p)) return m; }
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
        drag = m; dragMode = EdgeAt(Bounds[m], p); dragFrom = p; dragBounds = Bounds[m];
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
            Cursor = doneRect.Contains(p) || g >= 0 ? Cursors.Hand : m < 0 ? null : CursorFor(EdgeAt(Bounds[m], p));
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
    // Mouse wheel over a module: its size, 50 to 200 %.
    protected override void OnPreviewMouseWheel(MouseWheelEventArgs e) {
        if (!Editing) return;
        e.Handled = true;
        int m = ModuleAt(e.GetPosition(this));
        if (m < 0) return;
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
    static readonly int[] Group = { 0, 0, 1, 1, 1, 0, 2, 2, 2, 3, 1, 0, 0, 0, 0, 0, 1 };
    readonly Matrix[] mat = new Matrix[Modules];
    public readonly Rect[] Bounds = new Rect[Modules];

    // The area each module is designed in (reference pixels of its own anchor group).
    Rect MapRect() { return new Rect(1905 - 490 * WX(6), 14, 490 * WX(6), 246 * HY(6)); }
    bool HasMapBar { get { return !string.IsNullOrEmpty(MapTitle) || !string.IsNullOrEmpty(MapSub); } }
    Rect DesignRect(int m) {
        switch (m) {
            case 0: return new Rect(14, 14, 356, 238);
            case 1: return new Rect(380, 14, 124, string.IsNullOrEmpty(BoxNote) ? 90 : 120);
            case 2: { Rect a = StripRect(); if (HasStripBar) a.Union(StripBarRect()); return a; }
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
            default: return new Rect(0, 0, HostW[m - 11] * WX(m), 168 * HY(m));
        }
    }

    // Module m designed at anchor (ax, ay), scaled by its size, with that anchor at (nx, ny) plus its offset.
    void Put(int m, double ax, double ay, double nx, double ny, double w, double h, double s, int g = -1) {
        double kx = K(m) * SX(m), ky = K(m) * SY(m);
        Matrix mm = new Matrix(kx, 0, 0, ky, nx + OffX[m] - ax * kx, ny + OffY[m] - ay * ky);
        if (g < 0) g = Group[m];
        mm.Append(new Matrix(s, 0, 0, s, g == 0 ? 0 : g == 2 ? w - RefW * s : w / 2 - RefW / 2 * s, g == 3 ? h - RefH * s : 0));
        mat[m] = mm;
        Rect r = DesignRect(m);
        r.Transform(mm);
        Bounds[m] = r;
    }

    void Layout(double w, double h) {
        double s = ScaleFor(w, h);
        // Left side: stats, the gear / tactics box beside them, results under them; the gauges lower down.
        double statsW = Show[0] ? 356 * K(0) * SX(0) + 10 : 0, statsH = Show[0] ? 238 * K(0) * SY(0) + 60 : 0;
        Put(0, 14, 14, 14, 14, w, h, s);
        Put(1, 380, 14, 14 + statsW, 14, w, h, s);
        Put(5, 14, 312, 14, 14 + statsH, w, h, s);
        Put(11, 0, 0, 14, 600, w, h, s);
        Put(12, 0, 0, 344, 600, w, h, s);
        Put(13, 0, 0, 14, 830, w, h, s);
        Put(14, 0, 0, 594, 600, w, h, s);
        // Middle: strip, then power / HR / cadence, then W'bal, stacked; the coach's alerts below them.
        double y = 14;
        Put(2, 961.5, 14, 961.5, y, w, h, s); FitStrip(w, s);
        Put(2, 961.5, 14, 961.5, y, w, h, s); if (Show[2]) y += (HasStripBar ? 84 : 56) * K(2) * SY(2) + 4;
        Put(3, 960, 74, 960, y, w, h, s); if (Show[3]) y += 104 * K(3) * SY(3) + 6;
        Put(4, 960, 184, 960, y, w, h, s);
        double wbalBottom = y + 30 * K(4) * SY(4);
        double barTop = Show[4] ? wbalBottom + 4 : y, barH = Show[16] ? 30 * K(16) * SY(16) + 4 : 0;
        Put(16, 960, 220, 960, barTop, w, h, s);
        Put(10, 960, 295, 960, 295 + barH, w, h, s);
        // The W'bal phrase: under the W'bal gauge when it is shown (it follows it), else under the W'bal bar (and the draft bars).
        if (Show[11]) Put(15, 0, 0, 14 + OffX[11] + HostW[0] * WX(11) * K(11) / 2, 600 + OffY[11] + 168 * HY(11) * K(11) + 4, w, h, s, 0);
        else if (Show[16]) Put(15, 0, 0, 960 + OffX[16], barTop + OffY[16] + barH + 2, w, h, s, 1);
        else Put(15, 0, 0, 960 + OffX[4], wbalBottom + OffY[4] + 6, w, h, s, 1);
        // Right side: map, then the nearest riders on the edge and the groups beside them.
        double below = Show[6] ? 14 + (246 * HY(6) + (HasMapBar ? 36 : 0)) * K(6) : 14;
        Put(6, 1905, 14, 1905, 14, w, h, s);
        double ridersLeft = Show[8] ? 1905 - 278 * K(8) * SX(8) : 1905;
        Put(8, 1905, 368, 1905, below + 108, w, h, s);
        Put(7, 1618, 372, ridersLeft - 9, below + 112, w, h, s);
        // Bottom: the road profile.
        Put(9, 960, 1010, 960, 1010, w, h, s);
        for (int m = 11; m < 15; m++) hostedSize[m] = new System.Windows.Size(HostW[m - 11] * WX(m), 168 * HY(m));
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
                case 2: DrawStrip(dc); break;
                case 3: DrawMain(dc); break;
                case 4: DrawWbal(dc); break;
                case 5: DrawResults(dc); break;
                case 7: DrawGroups(dc); break;
                case 8: DrawRiders(dc); break;
                case 9: DrawProfile(dc); break;
                case 10: DrawAlert(dc); break;
                case 15: DrawPhrase(dc); break;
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
        RedrawMap();
        RedrawDraftBar();
        DrawEditLayer(w, h);
    }

    void DrawEditLayer(double w, double h) {
        using (DrawingContext dc = editLayer.RenderOpen()) {
            if (!Editing) { doneRect = Rect.Empty; return; }
            // Hidden parts: a dashed frame where they would be; click (or right-click) to bring one back.
            for (int m = 0; m < Modules; m++) {
                if (Show[m]) continue;
                Rect r = Bounds[m];
                if (r.Width < 4 || r.Height < 4) continue;
                dc.DrawRectangle(m == ghostHover ? GhostHot : null, GhostPen, r);
                dc.DrawText(Ft(Names[m] + "  (hidden: click to show)", 12, Soft, Semi), new Point(r.X + 5, r.Y + 4));
            }
            for (int m = 0; m < Modules; m++) {
                if (!Show[m]) continue;
                Rect r = Bounds[m];
                bool hot = m == drag || (drag < 0 && m == hover);
                dc.DrawRectangle(hot ? EditHot : EditFill, hot || m == Selected ? HotPen : EditPen, r);
                // Handles: right edge = width, bottom edge = height, corner = both.
                dc.DrawRoundedRectangle(Gold, null, new Rect(r.Right - 4, r.Top + r.Height / 2 - 20, 8, 40), 3, 3);
                dc.DrawRoundedRectangle(Gold, null, new Rect(r.Left + r.Width / 2 - 20, r.Bottom - 4, 40, 8), 3, 3);
                dc.DrawRectangle(Gold, null, new Rect(r.Right - 7, r.Bottom - 7, 14, 14));
                string shape = Math.Abs(SizeW[m] - 1) > 0.005 || Math.Abs(SizeH[m] - 1) > 0.005 ? "   W " + Math.Round(100 * SizeW[m]).ToString(Inv) + " %  H " + Math.Round(100 * SizeH[m]).ToString(Inv) + " %" : "";
                FormattedText f = Ft(Names[m] + "   " + Math.Round(100 * Size[m]).ToString(Inv) + " %" + shape, 13, hot ? DarkText : White, Bold);
                Rect lab = new Rect(r.X + 3, r.Y + 3, f.WidthIncludingTrailingWhitespace + 10, 20);
                dc.DrawRoundedRectangle(hot ? Gold : Mine, null, lab, 4, 4);
                dc.DrawText(f, new Point(lab.X + 5, lab.Y + 1));
            }
            FormattedText ht = Ft("EDITING THE HUD:   drag = move   |   yellow edges = width / height   |   wheel = size   |   right-click = hide / show   |   double-click = as it was", 15, White, Bold);
            FormattedText dt = Ft("DONE", 16, DarkText, Bold);
            double bw = ht.WidthIncludingTrailingWhitespace + dt.Width + 64;
            Rect hb = new Rect(w / 2 - bw / 2, h * 0.55, bw, 38);
            dc.DrawRoundedRectangle(PanelDark, HelpPen, hb, 8, 8);
            dc.DrawText(ht, new Point(hb.X + 12, hb.Y + 9));
            doneRect = new Rect(hb.Right - dt.Width - 34, hb.Y + 5, dt.Width + 28, 28);
            dc.DrawRoundedRectangle(Gold, null, doneRect, 6, 6);
            dc.DrawText(dt, new Point(doneRect.X + 14, doneRect.Y + 4));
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
            dc.DrawRoundedRectangle(Gold, null, n, 6, 6);
            Text(dc, BoxNote, n.X + n.Width / 2, n.Y + 3, 18, B("#06103A"), Black, 1, n.Width - 8);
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

    void DrawStrip(DrawingContext dc) {
        Rect t = StripRect();
        PanelRect(dc, t);
        int n = StripCount, k = 0;
        double cw = t.Width / n;
        for (int i = 0; i < StripLabels.Length; i++) {
            if (string.IsNullOrEmpty(StripLabels[i])) continue;
            double x = t.X + k * cw;
            if (k > 0) dc.DrawRectangle(Line, null, new Rect(x, t.Y + 8, 1, t.Height - 16));
            Text(dc, StripLabels[i], x + 10, t.Y + 3, 13, Label, Bold, 0, cw - 14);
            ValueUnit(dc, StripValues[i], StripUnits[i], x + 10, t.Y + 48, 28, White, 0, cw - 16);
            k++;
        }
        if (HasStripBar) {
            Rect b = StripBarRect();
            PanelRect(dc, b, PanelDark);
            bool both = !string.IsNullOrEmpty(StripWatch) && !string.IsNullOrEmpty(StripEvent);
            if (!string.IsNullOrEmpty(StripWatch)) {
                double x = b.X + 10;
                x += Text(dc, "WATCHING", x, b.Y + 4, 12, Label, Bold) + 6;
                Text(dc, StripWatch, x, b.Y + 2, 15, Gold, Bold, 0, (both ? b.Width * 0.5 : b.Width - 20) - (x - b.X));
            }
            if (!string.IsNullOrEmpty(StripEvent)) {
                if (both) Text(dc, StripEvent, b.Right - 10, b.Y + 3, 14, Soft, Semi, 2, b.Width * 0.46);
                else Text(dc, StripEvent, b.X + b.Width / 2, b.Y + 3, 14, Soft, Semi, 1, b.Width - 20);
            }
        }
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
            if (!Show[16] || ActualWidth < 100 || ActualHeight < 100) return;
            dc.PushOpacity(Live || Editing ? 1 : 0.55);
            dc.PushTransform(new MatrixTransform(mat[16]));
            DrawDraftBar(dc);
            dc.Pop(); dc.Pop();
        }
    }
    // Orange with no shelter, yellow at 25 %, lime at 50 %, green from 75 % (as on the draft dial).
    static readonly Brush[] DraftTone = { B("#EF8A52"), B("#E7C03F"), B("#B4DC38"), B("#68DF31") };
    static readonly Brush BrakeRed = B("#FF3B30");
    void DrawDraftBar(DrawingContext dc) {
        Rect b = new Rect(745, 220, 430, 30);
        PanelRect(dc, b);
        // Draft, left half.
        Text(dc, "DRAFT", b.X + 10, b.Y + 6, 14, Label, Bold);
        Rect bar = new Rect(b.X + 64, b.Y + 8, 92, 14);
        dc.DrawRoundedRectangle(Line, null, bar, 7, 7);
        double dp = double.IsNaN(barDraft) ? 0 : Math.Max(0, Math.Min(100, barDraft));
        Brush db = DraftTone[dp >= 75 ? 3 : dp >= 50 ? 2 : dp >= 25 ? 1 : 0];
        if (dp > 0.5) dc.DrawRoundedRectangle(db, null, new Rect(bar.X, bar.Y, Math.Max(bar.Height, bar.Width * dp / 100), bar.Height), 7, 7);
        Text(dc, double.IsNaN(barDraft) ? "--" : Math.Round(dp).ToString(Inv) + " %", b.X + 210, b.Y + 4, 16, double.IsNaN(barDraft) ? Soft : db, Bold, 2, 52);
        dc.DrawRectangle(Line, null, new Rect(b.X + 216, b.Y + 6, 1, b.Height - 12));
        // Braking, right half: the game's braking strength (ON / OFF when it is only guessed).
        Text(dc, "BRAKE", b.X + 226, b.Y + 6, 14, Label, Bold);
        Rect bb = new Rect(b.X + 282, b.Y + 8, 92, 14);
        dc.DrawRoundedRectangle(Line, null, bb, 7, 7);
        double kp = Math.Max(0, Math.Min(100, barBrake));
        bool on = kp > 0.5;
        if (on) dc.DrawRoundedRectangle(BrakeRed, null, new Rect(bb.X, bb.Y, barEstimated ? bb.Width : Math.Max(bb.Height, bb.Width * kp / 100), bb.Height), 7, 7);
        Text(dc, on ? (barEstimated ? "ON" : Math.Round(kp).ToString(Inv) + " %") : "OFF", b.Right - 10, b.Y + 4, 16, on ? BrakeRed : Soft, Bold, 2, 52);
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
    void DrawGroups(DrawingContext dc) {
        if (groups.Count == 0) return;
        double top = 372, rowH = Math.Min(70, 440.0 / groups.Count) * HY(7), bx = 1452, bw = 54, bh = Math.Min(48, rowH - 10);
        double panelX = 1262, panelW = bx + bw + 112 - panelX;
        if (!string.IsNullOrEmpty(GroupsTop)) {
            TextS(dc, GroupsTop, bx - 12, top - 34, 18, White, Bold, 2);
        }
        dc.DrawRectangle(B("#FFFFFF", 120), null, new Rect(bx + bw / 2 - 1, top + bh / 2, 2, rowH * (groups.Count - 1)));
        for (int i = 0; i < groups.Count; i++) {
            GroupRow g = groups[i];
            double y = top + i * rowH;
            dc.DrawRoundedRectangle(g.Mine ? Mine : Box, new Pen(B("#000000", 120), 1), new Rect(bx, y, bw, bh), 5, 5);
            Text(dc, g.Size.ToString(Inv), bx + bw / 2, y + bh / 2 - 15, 24, White, Bold, 1, bw - 6);
            TextS(dc, g.Label, bx - 12, y + 1, 18, White, Bold, 2, 150);
            TextS(dc, g.Sub, bx - 12, y + 23, 17, Soft, Semi, 2, 150);
            if (!string.IsNullOrEmpty(g.Trend)) TextS(dc, g.Trend, bx - 12, y + 43, 15, g.Tone == 1 ? Mate : g.Tone == 2 ? Faster : Soft, Bold, 2, 170);
            if (!string.IsNullOrEmpty(g.After) && i < groups.Count - 1) {
                Rect lab = new Rect(bx + bw + 10, y + bh + (rowH - bh) / 2 - 12, 92, 26);
                dc.DrawRoundedRectangle(Panel, null, lab, 5, 5);
                Text(dc, g.After, lab.X + lab.Width / 2, lab.Y + 2, 17, White, Bold, 1, 88);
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
