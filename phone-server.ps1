# Phone screen: the widget serves a small page on the home Wi-Fi (nothing goes to the internet).
# A phone or tablet on the same network opens it from a QR code; the page asks for the latest values twice a second.
Add-Type -ReferencedAssemblies 'System.Net', 'System.Net.Primitives' @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public sealed class TpvPhoneServer {
    TcpListener listener;
    volatile string data = "{}";
    byte[] page = new byte[0];
    public int Port { get; private set; }
    public bool Running { get; private set; }
    public string Error { get; private set; }
    long lastRequest;
    public int Requests;

    public bool Start(int port, string html) {
        Stop();
        page = Encoding.UTF8.GetBytes(html ?? "");
        try {
            listener = new TcpListener(IPAddress.Any, port);
            listener.Start();
        } catch (Exception e) {
            Error = e.Message;
            listener = null;
            return false;
        }
        Port = port;
        Running = true;
        Error = null;
        Thread thread = new Thread(Loop) { IsBackground = true, Name = "TPV phone screen" };
        thread.Start();
        return true;
    }

    public void Stop() {
        Running = false;
        try { if (listener != null) listener.Stop(); } catch { }
        listener = null;
    }

    public void SetData(string json) { data = json ?? "{}"; }

    // The last ride highlights card (PNG).
    volatile byte[] image;
    public void SetImage(byte[] png) { image = png; }

    // Buttons pressed on the phone (music only), handled by the widget's timer.
    readonly ConcurrentQueue<string> commands = new ConcurrentQueue<string>();
    public string NextCommand() { string c; return commands.TryDequeue(out c) ? c : null; }

    // Seconds since a phone last asked for values (a large number when none did).
    public double SecondsSinceRequest {
        get { long t = Interlocked.Read(ref lastRequest); return t == 0 ? 1e9 : (DateTime.UtcNow.Ticks - t) / 1e7; }
    }

    void Loop() {
        TcpListener own = listener;
        while (Running && own != null) {
            TcpClient client;
            try { client = own.AcceptTcpClient(); } catch { break; }
            ThreadPool.QueueUserWorkItem(_ => Serve(client));
        }
    }

    void Serve(TcpClient client) {
        try {
            using (client) {
                client.ReceiveTimeout = 3000;
                client.SendTimeout = 3000;
                NetworkStream stream = client.GetStream();
                byte[] buffer = new byte[8192];
                int read = 0;
                while (read < buffer.Length) {
                    int n = stream.Read(buffer, read, buffer.Length - read);
                    if (n <= 0) break;
                    read += n;
                    if (Encoding.ASCII.GetString(buffer, 0, read).Contains("\r\n\r\n")) break;
                }
                string request = Encoding.ASCII.GetString(buffer, 0, read);
                string[] first = request.Split(new[] { "\r\n" }, StringSplitOptions.None)[0].Split(' ');
                string path = first.Length > 1 ? first[1] : "/";
                int q = path.IndexOf('?');
                string query = q >= 0 ? path.Substring(q + 1) : "";
                if (q >= 0) path = path.Substring(0, q);
                byte[] body; string type; string status = "200 OK";
                if (path == "/data") {
                    body = Encoding.UTF8.GetBytes(data);
                    type = "application/json; charset=utf-8";
                    Interlocked.Exchange(ref lastRequest, DateTime.UtcNow.Ticks);
                    Interlocked.Increment(ref Requests);
                } else if (path == "/highlight.png") {
                    byte[] img = image;
                    if (img != null) { body = img; type = "image/png"; }
                    else { body = Encoding.UTF8.GetBytes("Not found"); type = "text/plain"; status = "404 Not Found"; }
                } else if (path == "/music") {
                    string action = query.StartsWith("a=") ? query.Substring(2) : "";
                    bool known = action == "previous" || action == "toggle" || action == "next";
                    if (known && commands.Count < 5) commands.Enqueue(action);
                    body = Encoding.UTF8.GetBytes(known ? "ok" : "unknown");
                    type = "text/plain";
                    if (!known) status = "400 Bad Request";
                } else if (path == "/" || path == "/index.html") {
                    body = page;
                    type = "text/html; charset=utf-8";
                } else if (path == "/manifest.json") {
                    body = Encoding.UTF8.GetBytes("{\"name\":\"TPV Widget\",\"short_name\":\"TPV Widget\",\"start_url\":\"/\",\"display\":\"fullscreen\",\"orientation\":\"any\",\"background_color\":\"#0B1A52\",\"theme_color\":\"#0B1A52\"}");
                    type = "application/manifest+json";
                } else {
                    body = Encoding.UTF8.GetBytes("Not found");
                    type = "text/plain";
                    status = "404 Not Found";
                }
                string head = "HTTP/1.1 " + status + "\r\nContent-Type: " + type + "\r\nContent-Length: " + body.Length + "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
                byte[] headBytes = Encoding.ASCII.GetBytes(head);
                stream.Write(headBytes, 0, headBytes.Length);
                stream.Write(body, 0, body.Length);
            }
        } catch { }
    }

    // The PC's addresses on its local networks, the one with a gateway (the home router) first.
    public static string[] LocalAddresses() {
        List<KeyValuePair<int, string>> found = new List<KeyValuePair<int, string>>();
        foreach (NetworkInterface nic in NetworkInterface.GetAllNetworkInterfaces()) {
            if (nic.OperationalStatus != OperationalStatus.Up || nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            IPInterfaceProperties props = nic.GetIPProperties();
            bool gateway = props.GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any));
            string description = (nic.Description + " " + nic.Name).ToLowerInvariant();
            bool virtualNic = description.Contains("virtual") || description.Contains("vmware") || description.Contains("hyper-v") || description.Contains("vpn") || description.Contains("tap") || description.Contains("wsl");
            foreach (UnicastIPAddressInformation a in props.UnicastAddresses) {
                if (a.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                byte[] b = a.Address.GetAddressBytes();
                bool privateNet = b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168);
                if (!privateNet) continue;
                int rank = (gateway ? 0 : 2) + (virtualNic ? 4 : 0) + (b[0] == 192 ? 0 : 1);
                found.Add(new KeyValuePair<int, string>(rank, a.Address.ToString()));
            }
        }
        return found.OrderBy(p => p.Key).Select(p => p.Value).Distinct().ToArray();
    }
}

// QR code, byte mode, error correction L, versions 1 to 5 (up to 106 characters): enough for a local address.
public static class TpvQr {
    static readonly int[] DataCodewords = { 0, 19, 34, 55, 80, 108 };
    static readonly int[] EccCodewords = { 0, 7, 10, 15, 20, 26 };

    public static bool[,] Encode(string text) {
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        int version = 1;
        while (version <= 5 && 4 + 8 + 8 * bytes.Length > DataCodewords[version] * 8) version++;
        if (version > 5) throw new ArgumentException("Text too long for the QR code");
        int capacity = DataCodewords[version];
        List<bool> bits = new List<bool>();
        Action<int, int> add = (value, count) => { for (int i = count - 1; i >= 0; i--) bits.Add(((value >> i) & 1) != 0); };
        add(4, 4);
        add(bytes.Length, 8);
        foreach (byte b in bytes) add(b, 8);
        add(0, Math.Min(4, capacity * 8 - bits.Count));
        while (bits.Count % 8 != 0) bits.Add(false);
        List<byte> data = new List<byte>();
        for (int i = 0; i < bits.Count; i += 8) { int v = 0; for (int j = 0; j < 8; j++) v = (v << 1) | (bits[i + j] ? 1 : 0); data.Add((byte)v); }
        for (int pad = 0; data.Count < capacity; pad++) data.Add((byte)(pad % 2 == 0 ? 0xEC : 0x11));
        byte[] ecc = ReedSolomon(data.ToArray(), EccCodewords[version]);
        byte[] all = data.Concat(ecc).ToArray();

        int size = 17 + 4 * version;
        bool[,] modules = new bool[size, size];
        bool[,] function = new bool[size, size];
        Action<int, int, bool> set = (x, y, dark) => { modules[y, x] = dark; function[y, x] = true; };
        for (int i = 0; i < size; i++) { set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0); }
        foreach (int[] corner in new[] { new[] { 3, 3 }, new[] { size - 4, 3 }, new[] { 3, size - 4 } }) {
            for (int dy = -4; dy <= 4; dy++) for (int dx = -4; dx <= 4; dx++) {
                int xx = corner[0] + dx, yy = corner[1] + dy;
                if (xx < 0 || yy < 0 || xx >= size || yy >= size) continue;
                int dist = Math.Max(Math.Abs(dx), Math.Abs(dy));
                set(xx, yy, dist != 2 && dist != 4);
            }
        }
        if (version >= 2) {
            int p = size - 7;
            for (int dy = -2; dy <= 2; dy++) for (int dx = -2; dx <= 2; dx++) set(p + dx, p + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
        }
        DrawFormat(modules, function, size, 0);

        int bit = 0;
        for (int right = size - 1; right >= 1; right -= 2) {
            if (right == 6) right = 5;
            for (int vert = 0; vert < size; vert++) {
                for (int j = 0; j < 2; j++) {
                    int x = right - j;
                    bool upward = ((right + 1) & 2) == 0;
                    int y = upward ? size - 1 - vert : vert;
                    if (!function[y, x] && bit < all.Length * 8) {
                        modules[y, x] = ((all[bit >> 3] >> (7 - (bit & 7))) & 1) != 0;
                        bit++;
                    }
                }
            }
        }

        bool[,] best = null;
        int bestPenalty = int.MaxValue;
        for (int mask = 0; mask < 8; mask++) {
            bool[,] candidate = (bool[,])modules.Clone();
            for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) {
                if (function[y, x]) continue;
                bool invert;
                switch (mask) {
                    case 0: invert = (x + y) % 2 == 0; break;
                    case 1: invert = y % 2 == 0; break;
                    case 2: invert = x % 3 == 0; break;
                    case 3: invert = (x + y) % 3 == 0; break;
                    case 4: invert = (x / 3 + y / 2) % 2 == 0; break;
                    case 5: invert = x * y % 2 + x * y % 3 == 0; break;
                    case 6: invert = (x * y % 2 + x * y % 3) % 2 == 0; break;
                    default: invert = ((x + y) % 2 + x * y % 3) % 2 == 0; break;
                }
                if (invert) candidate[y, x] = !candidate[y, x];
            }
            DrawFormat(candidate, function, size, mask);
            int penalty = Penalty(candidate, size);
            if (penalty < bestPenalty) { bestPenalty = penalty; best = candidate; }
        }
        return best;
    }

    static void DrawFormat(bool[,] m, bool[,] function, int size, int mask) {
        int data = (1 << 3) | mask;   // error correction L = 01
        int rem = data;
        for (int i = 0; i < 10; i++) rem = (rem << 1) ^ (((rem >> 9) & 1) * 0x537);
        int bits = ((data << 10) | rem) ^ 0x5412;
        Action<int, int, int> put = (x, y, i) => { m[y, x] = ((bits >> i) & 1) != 0; function[y, x] = true; };
        for (int i = 0; i <= 5; i++) put(8, i, i);
        put(8, 7, 6); put(8, 8, 7); put(7, 8, 8);
        for (int i = 9; i < 15; i++) put(14 - i, 8, i);
        for (int i = 0; i < 8; i++) put(size - 1 - i, 8, i);
        for (int i = 8; i < 15; i++) put(8, size - 15 + i, i);
        m[size - 8, 8] = true; function[size - 8, 8] = true;
    }

    static int Penalty(bool[,] m, int size) {
        int score = 0, dark = 0;
        for (int pass = 0; pass < 2; pass++) {
            for (int a = 0; a < size; a++) {
                int run = 1;
                for (int b = 1; b < size; b++) {
                    bool same = pass == 0 ? m[a, b] == m[a, b - 1] : m[b, a] == m[b - 1, a];
                    if (same) { run++; if (run == 5) score += 3; else if (run > 5) score++; } else run = 1;
                }
            }
        }
        for (int y = 0; y < size - 1; y++) for (int x = 0; x < size - 1; x++) {
            bool c = m[y, x];
            if (c == m[y, x + 1] && c == m[y + 1, x] && c == m[y + 1, x + 1]) score += 3;
        }
        foreach (bool v in m) if (v) dark++;
        int total = size * size;
        score += (Math.Abs(dark * 20 - total * 10) + total - 1) / total * 10;
        return score;
    }

    static byte[] ReedSolomon(byte[] data, int degree) {
        byte[] divisor = new byte[degree];
        divisor[degree - 1] = 1;
        int root = 1;
        for (int i = 0; i < degree; i++) {
            for (int j = 0; j < degree; j++) {
                divisor[j] = Multiply(divisor[j], root);
                if (j + 1 < degree) divisor[j] ^= divisor[j + 1];
            }
            root = Multiply(root, 2);
        }
        byte[] result = new byte[degree];
        foreach (byte b in data) {
            int factor = b ^ result[0];
            Array.Copy(result, 1, result, 0, degree - 1);
            result[degree - 1] = 0;
            for (int i = 0; i < degree; i++) result[i] ^= Multiply(divisor[i], factor);
        }
        return result;
    }

    static byte Multiply(int x, int y) {
        int z = 0;
        for (int i = 7; i >= 0; i--) {
            z = (z << 1) ^ ((z >> 7) * 0x11D);
            z ^= ((y >> i) & 1) * x;
        }
        return (byte)z;
    }
}
'@

# The QR code as a picture for the menu (black on white, with the quiet zone the scanners need).
function New-QrImage([string]$Text, [int]$Pixel = 5) {
    $m = [TpvQr]::Encode($Text)
    $size = $m.GetLength(0)
    $border = 4
    $visual = New-Object Windows.Media.DrawingVisual
    $dc = $visual.RenderOpen()
    $full = ($size + 2 * $border) * $Pixel
    $dc.DrawRectangle([Windows.Media.Brushes]::White, $null, [Windows.Rect]::new(0, 0, $full, $full))
    for ($y = 0; $y -lt $size; $y++) {
        for ($x = 0; $x -lt $size; $x++) {
            if ($m[$y, $x]) { $dc.DrawRectangle([Windows.Media.Brushes]::Black, $null, [Windows.Rect]::new(($x + $border) * $Pixel, ($y + $border) * $Pixel, $Pixel, $Pixel)) }
        }
    }
    $dc.Close()
    $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap $full, $full, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual)
    $bmp.Freeze()
    return $bmp
}

$script:PhonePage = @'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#0B1A52">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<link rel="manifest" href="/manifest.json">
<title>TPV Widget</title>
<style>
  :root { --bg: #0B1A52; --card: #142A78; --track: #3D4A6E; --label: #9DBBFF; --soft: #C5D3F5;
          --green: #68DF31; --yellow: #E7C03F; --orange: #EF8A52; --red: #FF3B30; --blue: #4F76F5; }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  html, body { margin: 0; height: 100%; width: 100%; overflow: hidden; background: var(--bg); color: #fff; font-family: "Segoe UI", Roboto, system-ui, sans-serif; }
  body { background: transparent; }
  /* Keeps the phone awake: a silent video the colour of the page plays behind it. */
  #wakeVideo { position: fixed; inset: 0; width: 100%; height: 100%; object-fit: cover; z-index: -1; pointer-events: none; }
  #wakeHint { position: fixed; left: 50%; bottom: calc(52px + env(safe-area-inset-bottom)); transform: translateX(-50%); z-index: 5; background: #E7C03F; color: #0B1A52;
              font-weight: 800; font-size: 14px; padding: 8px 14px; border-radius: 999px; white-space: nowrap; box-shadow: 0 4px 14px #0008; }
  #party { position: fixed; inset: 0; z-index: 8; pointer-events: none; display: none; }
  #party.on { display: block; }
  #party canvas { position: absolute; inset: 0; width: 100%; height: 100%; }
  #party .msg { position: absolute; left: 6%; right: 6%; top: 26%; text-align: center; background: #0B1A52E0; border: 3px solid #FFD54A; border-radius: 18px; padding: 14px 10px;
                box-shadow: 0 10px 40px #000a; }
  #party .msg .t { color: #FFD54A; font-weight: 900; font-size: clamp(22px, 8vw, 54px); letter-spacing: .5px; }
  #party .msg .l { font-weight: 800; font-size: clamp(18px, 6.5vw, 40px); line-height: 1.25; }
  #hl { position: fixed; inset: 0; z-index: 9; background: #0B1A52F2; display: none; flex-direction: column; padding: max(8px, env(safe-area-inset-top)) 0 max(6px, env(safe-area-inset-bottom)); }
  #hl.on { display: flex; }
  #hl .top { display: flex; align-items: center; justify-content: space-between; padding: 0 12px 8px; font-weight: 900; color: #FFD54A; font-size: 16px; }
  #hl .scroll { flex: 1; overflow-y: auto; overflow-x: hidden; min-width: 0; width: 100%; padding: 0 8px; -webkit-overflow-scrolling: touch; }
  #hl img, .hlbox img { width: 100%; max-width: 100%; height: auto; display: block; border-radius: 10px; }
  .hlbox { flex: 1; overflow-y: auto; overflow-x: hidden; min-height: 0; min-width: 0; width: 100%; margin-top: 4px; }
  .hlbox .none { color: var(--label); font-size: 14px; padding-top: 8px; }
  .b30 { flex: 1; display: grid; grid-template-columns: auto minmax(0, 1fr); align-content: space-evenly; column-gap: 10px; min-height: 0; }
  .b30 .k { font-weight: 700; color: var(--label); font-size: clamp(11px, min(9cqh, 4cqw), 22px); align-self: center; }
  .b30 .v { font-weight: 700; font-size: clamp(12px, min(11cqh, 5.2cqw), 34px); text-align: right; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  body { display: flex; flex-direction: column; padding: max(8px, env(safe-area-inset-top)) 0 max(4px, env(safe-area-inset-bottom)); gap: 8px; }
  button { font-family: inherit; }
  header { display: flex; align-items: center; gap: 8px; font-weight: 700; font-size: 14px; min-width: 0; padding: 0 12px; }
  header .who { flex: 1; min-width: 0; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  header .state { font-size: 12px; color: var(--label); white-space: nowrap; }
  .tool { border: 1px solid #4F76F580; background: #4F76F533; color: #fff; border-radius: 8px; font-weight: 700; font-size: 14px; padding: 6px 10px; }
  .tool.main { background: var(--blue); }
  /* Screens side by side: swipe left or right to move between them. */
  #screens { flex: 1; display: flex; overflow-x: auto; overflow-y: hidden; scroll-snap-type: x mandatory; scrollbar-width: none; min-height: 0; }
  #screens::-webkit-scrollbar { display: none; }
  .screen { flex: 0 0 100%; width: 100%; scroll-snap-align: start; scroll-snap-stop: always; padding: 0 12px; display: flex; flex-direction: column; gap: 8px; min-height: 0; min-width: 0; }
  .grid { flex: 1; display: grid; gap: 10px; min-height: 0; min-width: 0; }
  .empty { flex: 1; display: flex; align-items: center; justify-content: center; text-align: center; color: var(--label); font-size: 15px; padding: 20px; }
  .item { position: relative; background: var(--card); border-radius: 14px; padding: 8px 12px; display: flex; flex-direction: column; min-height: 0; min-width: 0; overflow: hidden; container-type: size; }
  .lbl { font-size: 12px; font-weight: 700; color: var(--label); letter-spacing: .5px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; flex: none; }
  .val { flex: 1; display: flex; align-items: center; min-height: 0; font-weight: 700; line-height: 1.1; overflow: hidden; overflow-wrap: anywhere;
         font-size: clamp(15px, min(34cqh, 12cqw), 110px); }
  .val.long { font-size: clamp(14px, min(24cqh, 7.5cqw), 70px); }
  .sub { flex: none; font-size: clamp(11px, min(12cqh, 4.5cqw), 26px); color: var(--soft); font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .item svg { flex: 1 1 0; display: block; width: 100%; min-height: 0; }
  .bar { flex: none; height: clamp(10px, 14cqh, 40px); border-radius: 999px; background: var(--track); overflow: hidden; margin: 2px 0 4px; display: flex; }
  .bar > div { height: 100%; }
  .row2 { flex: none; display: flex; justify-content: space-around; text-align: center; }
  .row2 .k { font-size: clamp(10px, 8cqh, 14px); font-weight: 700; color: var(--label); }
  .row2 .v { font-size: clamp(14px, min(14cqh, 7cqw), 34px); font-weight: 700; }
  .lines { flex: 1; display: grid; grid-template-rows: 1fr 1fr; min-height: 0; }
  .lines > div { display: flex; flex-direction: column; justify-content: center; min-height: 0; overflow: hidden; }
  .lines .dt { font-weight: 600; font-size: clamp(11px, min(9cqh, 4.5cqw), 30px); opacity: .9; line-height: 1.15; }
  .lines .dt:empty { display: none; }
  .lines .v { font-weight: 700; font-size: clamp(13px, min(15cqh, 6.5cqw), 60px); overflow-wrap: anywhere; line-height: 1.1; }
  .banner { flex: 1; display: flex; align-items: center; justify-content: center; text-align: center; border-radius: 10px; font-weight: 800;
            font-size: clamp(16px, min(40cqh, 12cqw), 110px); color: var(--label); }
  .banner.on { background: var(--red); color: #fff; }
  .music { flex: none; display: flex; gap: 8px; justify-content: center; }
  .music button { flex: 1; max-width: 120px; border: 1px solid #4F76F580; background: #4F76F533; color: #fff; border-radius: 10px; font-size: clamp(16px, 18cqh, 34px); padding: 4px 0; }
  .off { opacity: .45; }
  nav { display: flex; padding: 0 8px; overflow-x: auto; scrollbar-width: none; }
  nav::-webkit-scrollbar { display: none; }
  nav button { flex: 1 0 auto; border: none; background: transparent; color: var(--label); font: 700 13px "Segoe UI", Roboto, system-ui, sans-serif; letter-spacing: .5px;
               padding: 10px 8px 6px; border-bottom: 3px solid transparent; white-space: nowrap; }
  nav button.on { color: #fff; border-bottom-color: #fff; }
  nav button.hidden { opacity: .45; text-decoration: line-through; }
  /* Edit mode */
  .edit-bar { display: none; flex: none; gap: 6px; align-items: center; flex-wrap: wrap; }
  body.editing .edit-bar { display: flex; }
  .edit-bar .name { flex: 1; min-width: 90px; font-size: 16px; font-weight: 800; padding: 6px 10px; border-radius: 8px; background: #ffffff14; border: 1px dashed #9DBBFF80; color: #fff; text-align: left; }
  .tools { display: none; position: absolute; top: 4px; right: 4px; gap: 4px; z-index: 2; }
  body.editing .tools { display: flex; }
  body.editing .item { outline: 2px dashed #9DBBFF90; outline-offset: -2px; }
  .tools button { width: 34px; height: 34px; border-radius: 8px; border: none; background: #0B1A52E6; color: #fff; font-size: 17px; font-weight: 800; padding: 0; }
  .tools button.x { background: #FF3B30; }
  .add { display: none; flex: none; border: 2px dashed #68DF31; background: #68DF3122; color: #fff; border-radius: 12px; font-size: 16px; font-weight: 800; padding: 10px; }
  body.editing .add { display: block; }
  #picker { position: fixed; inset: 0; background: #000000B0; display: none; align-items: flex-end; justify-content: center; z-index: 10; }
  #picker.open { display: flex; }
  #picker .sheet { background: #10205F; width: 100%; max-width: 640px; max-height: 85%; overflow-y: auto; border-radius: 16px 16px 0 0; padding: 14px 14px calc(14px + env(safe-area-inset-bottom)); }
  #picker h3 { margin: 0 0 6px; font-size: 16px; }
  #picker .g { font-size: 12px; font-weight: 700; color: var(--label); margin: 12px 0 6px; letter-spacing: .5px; }
  #picker .opts { display: flex; flex-wrap: wrap; gap: 6px; }
  #picker .opts button { border: 1px solid #4F76F580; background: #4F76F533; color: #fff; border-radius: 999px; padding: 8px 12px; font-size: 14px; font-weight: 600; }
  #picker .opts button.have { opacity: .5; }
</style>
</head>
<body>
<header>
  <span class="who" id="rider">TPV Widget</span><span class="state" id="state">connecting...</span>
  <button class="tool" id="resetBtn" style="display:none">Reset</button>
  <button class="tool" id="editBtn" aria-label="Edit the screens">&#9998;</button>
</header>
<div id="screens"></div>
<nav id="nav"></nav>
<div id="picker"><div class="sheet" id="pickerSheet"></div></div>
<div id="party"><canvas id="partyCanvas"></canvas><div class="msg"><div class="t">NEW 30-DAY BEST</div><div class="l" id="partyLines"></div></div></div>
<div id="hl"><div class="top"><span>RIDE HIGHLIGHTS</span><button class="tool main" id="hlClose">Close</button></div><div class="scroll"><img id="hlImg" alt="Ride highlights"></div></div>
<div id="wakeHint">Tap the screen once to keep it on</div>
<video id="wakeVideo" playsinline loop preload="auto" src="data:video/webm;base64,GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAAKFEU2bdLpNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIHWTbuMU6uEElTDZ1OsggEoTbuMU6uEHFO7a1OsggJv7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmsCrXsYMPQkBNgIxMYXZmNjMuMS4xMDJXQYxMYXZmNjMuMS4xMDJEiYhAr0AAAAAAABZUrmvNrgEAAAAAAABE14EBc8WI2YKHyK+MWbacgQAitZyDdW5kiIEAhoVWX1ZQOIOBASPjg4QdzWUA4IawgRC6gRBV7oEA7AEAAAAAAAACAAASVMNn13Nzn2PAgGfImUWjh0VOQ09ERVJEh4xMYXZmNjMuMS4xMDJzc7JjwItjxYjZgofIr4xZtmfIoUWjiERVUkFUSU9ORIeTMDA6MDA6MDQuMDAwMDAwMDAwAB9DtnVA5eeBAKO5gQAAgLACAJ0BKhAAEAAARwiFhYiFhIgBohATrVAfwBBn7iD+/1zg//eM/3Gf7jP/l9/+FW4Yhk6Ao5aBAfQA0QEAARANEADAAMLBf6AAQAAAo5aBA+gA0QEAARANEADAAMLBf6AAQAAAo5aBBdwA0QEAARANEADAAMLBf6AAQAAAo5aBB9AA0QEAARANEADAAMLBf6AAQAAAo5aBCcQA0QEAARANEADAAMLBf6AAQAAAo5aBC7gA0QEAARANEADAAMLBf6AAQAAAo5WBDawAsQEAARANEKMAAwsF/oABAAAcU7trkbuPs4EAt4r3gQHxggGE8IED"></video>
<script>
const $ = id => document.getElementById(id);
const esc = s => String(s == null ? '' : s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

// ---- everything the PC widget can show ----
const CATALOG = [
  ['GAUGES', 'wbalgauge', "W'bal gauge", 'wbalgauge'],
  ['GAUGES', 'powerdial', 'Power', 'powerdial'],
  ['GAUGES', 'draftdial', 'Draft / brake', 'draftdial'],
  ['GAUGES', 'winddial', 'Wind', 'wind'],
  ['POWER', 'wbal', "W'bal bar", 'bar', "W'BAL", 'WbalText', 'wbal'],
  ['POWER', 'wbalmin', "W'bal min", 'text', "W'BAL MIN", 'WbalMinText'],
  ['POWER', 'wdrop', "W'bal drop", 'text', "W'BAL DROP", 'WdropText'],
  ['POWER', 'power30', 'Power 30s', 'text', 'POWER 30S', 'Power30Text'],
  ['POWER', 'wkg', 'W/kg 30s', 'text', 'W/KG 30S', 'WkgText'],
  ['POWER', 'intensity', 'Intensity / NP', 'text', 'INTENSITY', 'IntensityText'],
  ['POWER', 'vi', 'Variability', 'text', 'VARIABILITY (VI)', 'ViText'],
  ['POWER', 'kjftp', 'Work above FTP', 'text', 'WORK ABOVE FTP', 'KjText'],
  ['POWER', 'zones', 'Time in zones', 'zones'],
  ['POWER', 'bests', 'Best efforts', 'text', 'BEST EFFORTS', 'BestsText'],
  ['POWER', 'best30', '30-day bests', 'best30'],
  ['POWER', 'coast', 'Coasting', 'text', 'COASTING', 'CoastText'],
  ['BRAKING + DRAFT', 'draft', 'Draft', 'bar', 'DRAFT', 'DraftText', 'draft'],
  ['BRAKING + DRAFT', 'brake', 'Brake', 'bar', 'BRAKE', 'BrakeText', 'brake'],
  ['BRAKING + DRAFT', 'score', 'Braking score', 'text', 'BRAKING SCORE', 'ScoreText', 'ScoreDetail'],
  ['BRAKING + DRAFT', 'coach', 'Next corner', 'text', 'NEXT CORNER', 'CoachText'],
  ['BRAKING + DRAFT', 'missed', 'Missed brakes', 'text', 'MISSED BRAKES', 'MissedText'],
  ['BRAKING + DRAFT', 'alerts', 'Too fast / hard', 'banner'],
  ['RACE + ROUTE', 'ahead', 'Ahead', 'text', 'AHEAD', 'AheadText'],
  ['RACE + ROUTE', 'behind', 'Behind', 'text', 'BEHIND', 'BehindText'],
  ['RACE + ROUTE', 'climb', 'Next climb', 'text', 'NEXT CLIMB', 'ClimbText'],
  ['RACE + ROUTE', 'vam', 'VAM 30s', 'text', 'VAM 30S', 'VamText'],
  ['RACE + ROUTE', 'segment', 'Lap / climb', 'text', '@SegmentLabel', 'SegmentText'],
  ['RACE + ROUTE', 'key', 'Finish / point', 'text', '@KeyLabel', 'KeyText'],
  ['GRAPHS', 'wbalchart', "W'bal graph", 'chart', "W'BAL", 'WbalChartText', 'wbal'],
  ['GRAPHS', 'powerchart', 'Power graph', 'chart', 'POWER', 'PowerChartText', 'power'],
  ['GRAPHS', 'routechart', 'Route profile', 'profile', 'ROUTE', 'RouteChartText'],
  ['TACTICS', 'attack', 'Attacks', 'text', 'ATTACK', 'AttackText'],
  ['TACTICS', 'groups', 'Groups ahead / behind', 'groups'],
  ['TACTICS', 'pull', 'Time at the front', 'text', 'AT THE FRONT', 'PullText'],
  ['TACTICS', 'team', 'Teammates', 'text', 'TEAM', 'TeamText'],
  ['MUSIC', 'music', 'Music', 'music'],
  ['OTHER', 'highlight', 'Last ride highlights', 'highlight']
];
const CAT = {};
for (const c of CATALOG) CAT[c[1]] = { group: c[0], key: c[1], name: c[2], type: c[3], label: c[4], text: c[5], extra: c[6] };

const DEFAULT = [
  { name: "W'BAL", items: [{ k: 'wbalgauge', s: 2 }, { k: 'powerdial', s: 2 }] },
  { name: 'GAPS', items: [{ k: 'ahead', s: 1 }, { k: 'behind', s: 1 }, { k: 'groups', s: 2 }] },
  { name: 'ROUTE', items: [{ k: 'key', s: 1 }, { k: 'routechart', s: 3 }, { k: 'climb', s: 1 }] },
  { name: 'COACH', items: [{ k: 'coach', s: 2 }, { k: 'missed', s: 1 }, { k: 'alerts', s: 1 }] }
];
function store(key, value) { try { localStorage.setItem(key, value); } catch (e) {} }
function load(key) { try { return localStorage.getItem(key); } catch (e) { return null; } }
let screensCfg;
try { screensCfg = JSON.parse(load('tpvScreens2')); } catch (e) { screensCfg = null; }
if (!Array.isArray(screensCfg) || !screensCfg.length) screensCfg = JSON.parse(JSON.stringify(DEFAULT));
screensCfg.forEach(s => { s.items = (s.items || []).filter(i => CAT[i.k]); });
function saveCfg() { store('tpvScreens2', JSON.stringify(screensCfg)); }
let editing = false, lastData = null;

// ---- drawing helpers ----
function arcPath(from, to, r = 80) {
  from = Math.max(0, Math.min(1, from)); to = Math.max(0, Math.min(1, to));
  if (to - from < 0.002) return '';
  const p = s => { const a = Math.PI * (1 - s); return [100 + r * Math.cos(a), 110 - r * Math.sin(a)]; };
  const [x1, y1] = p(from), [x2, y2] = p(to);
  return `M ${x1.toFixed(1)} ${y1.toFixed(1)} A ${r} ${r} 0 0 1 ${x2.toFixed(1)} ${y2.toFixed(1)}`;
}
function level(p) { return p >= 50 ? 'var(--green)' : p >= 25 ? 'var(--yellow)' : p >= 10 ? 'var(--orange)' : 'var(--red)'; }
function clock(s) { s = Math.max(0, Math.round(s)); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); }
const zoneColors = ['#8A8F9A', '#2F6FD6', '#3DA62E', '#C8A400', '#D0620F', '#D42A20', '#9B55C4'], zoneLimits = [0.55, 0.75, 0.90, 1.05, 1.20, 1.50];
const zoneOf = share => { let z = 0; while (z < 6 && share >= zoneLimits[z]) z++; return z; };
const slopeColors = ['#4F76F5', '#3DA62E', '#E7C03F', '#EF8A52', '#E0352B'];
const slopeColor = s => slopeColors[s < 0 ? 0 : s < 3 ? 1 : s < 6 ? 2 : s < 9 ? 3 : 4];
const color = c => c && c !== '#FFFFFF' ? c : '';
function txt(d, name) { const t = d && d.t && d.t[name]; return t ? t[0] : ''; }
function tcol(d, name) { const t = d && d.t && d.t[name]; return t ? color(t[1]) : ''; }
const track = '<path d="M 20 110 A 80 80 0 0 1 180 110" fill="none" stroke="var(--track)" stroke-width="16" stroke-linecap="round"/>';

// ---- one renderer per kind of block: build() once, update() with each new set of values ----
const R = {
  text: {
    build: (el, c) => { el.innerHTML = `<div class="lbl"></div><div class="val">--</div>${c.extra ? '<div class="sub"></div>' : ''}`; },
    update: (el, c, d) => {
      el.querySelector('.lbl').textContent = c.label[0] === '@' ? (txt(d, c.label.slice(1)) || c.name.toUpperCase()) : c.label;
      const v = el.querySelector('.val'), value = txt(d, c.text) || '--';
      v.textContent = value; v.style.color = tcol(d, c.text); v.classList.toggle('long', value.length > 14);
      if (c.extra) el.querySelector('.sub').textContent = txt(d, c.extra);
    }
  },
  bar: {
    build: el => { el.innerHTML = '<div class="lbl"></div><div class="val">--</div><div class="bar"><div></div></div>'; },
    update: (el, c, d) => {
      el.querySelector('.lbl').textContent = c.label + (c.key === 'wbal' && txt(d, 'WbalHint') ? '  ' + txt(d, 'WbalHint') : '');
      const v = el.querySelector('.val'); v.textContent = txt(d, c.text) || '--'; v.style.color = tcol(d, c.text);
      const pct = d && d.bars ? d.bars[c.extra] : null, fill = el.querySelector('.bar > div');
      fill.style.width = (pct == null ? 0 : Math.max(0, Math.min(100, pct))) + '%';
      fill.style.background = c.key === 'wbal' ? level(pct || 0) : 'linear-gradient(90deg, #EF8A52, #E7C03F 42%, #DEE034 67%, #68DF31)';
    }
  },
  zones: {
    build: el => { el.innerHTML = '<div class="lbl">TIME IN ZONES</div><div class="val">--</div><div class="bar"></div>'; },
    update: (el, c, d) => {
      el.querySelector('.val').textContent = txt(d, 'ZonesText') || '--';
      const z = (d && d.zones) || [], total = z.reduce((a, b) => a + b, 0);
      el.querySelector('.bar').innerHTML = total > 0 ? z.map((v, i) => `<div style="width:${(100 * v / total).toFixed(2)}%;background:${zoneColors[i]}"></div>`).join('') : '';
    }
  },
  groups: {
    build: el => { el.innerHTML = '<div class="lines"><div><div class="lbl">GROUP AHEAD</div><div class="v a">--</div><div class="dt ad"></div></div><div><div class="lbl">GROUP BEHIND</div><div class="v b">--</div><div class="dt bd"></div></div></div>'; },
    update: (el, c, d) => {
      for (const [cls, name] of [['a', 'GroupAhead'], ['b', 'GroupBehind']]) {
        const v = el.querySelector('.' + cls), dt = el.querySelector('.' + cls + 'd'), col = tcol(d, name + 'Text');
        v.textContent = txt(d, name + 'Text') || '--'; v.style.color = col;
        dt.textContent = txt(d, name + 'Detail'); dt.style.color = col;
      }
    }
  },
  banner: {
    build: el => { el.innerHTML = '<div class="lbl">TOO FAST / HARD</div><div class="banner">OK</div>'; },
    update: (el, c, d) => { const b = el.querySelector('.banner'), text = d && d.banner; b.textContent = text || 'OK'; b.classList.toggle('on', !!text); }
  },
  highlight: {
    build: el => {
      el.innerHTML = '<div class="lbl">LAST RIDE</div><div class="hlbox"><div class="none">No ride yet: the card comes when the game saves the ride.</div></div>';
      el.querySelector('.hlbox').onclick = () => { if (!editing && lastData && lastData.hl) openHighlight(lastData.hl.id); };
    },
    update: (el, c, d) => {
      const box = el.querySelector('.hlbox'), id = d && d.hl ? d.hl.id : '';
      if (!id || box.dataset.id === id) return;
      box.dataset.id = id;
      box.innerHTML = '<img alt="Last ride highlights" src="/highlight.png?v=' + encodeURIComponent(id) + '">';
    }
  },
  best30: {
    build: el => {
      el.innerHTML = '<div class="lbl">30-DAY BESTS <span class="note" style="float:right;font-weight:600"></span></div><div class="b30">' +
        ['5 S', '30 S', '1 MIN', '5 MIN', '20 MIN'].map((k, i) => `<div class="k">${k}</div><div class="v" data-i="${i + 1}">--</div>`).join('') + '</div>';
    },
    update: (el, c, d) => {
      el.querySelector('.note').textContent = txt(d, 'Best30Note');
      el.querySelectorAll('.b30 .v').forEach(v => { const n = 'Best30Text' + v.dataset.i; v.textContent = txt(d, n) || '--'; v.style.color = tcol(d, n); });
    }
  },
  music: {
    build: el => {
      el.innerHTML = '<div class="lbl">MUSIC</div><div class="val long">--</div><div class="music"><button data-a="previous">&#9198;</button><button data-a="toggle">&#9199;</button><button data-a="next">&#9197;</button></div>';
      el.querySelectorAll('.music button').forEach(b => b.onclick = () => { if (!editing) fetch('/music?a=' + b.dataset.a, { cache: 'no-store' }).catch(() => {}); });
    },
    update: (el, c, d) => { el.querySelector('.val').textContent = txt(d, 'MusicText') || '--'; }
  },
  wbalgauge: {
    build: el => {
      el.innerHTML = `<div class="lbl">W'BAL</div><svg viewBox="0 0 200 128" preserveAspectRatio="xMidYMid meet">${track}
        <path class="cap" fill="none" stroke="#FF6A5A" stroke-opacity=".7" stroke-width="16" stroke-dasharray="3 4"/>
        <path class="arc" fill="none" stroke="var(--green)" stroke-width="16" stroke-linecap="round"/>
        <line class="low" stroke="#FF3B30" stroke-width="3"/>
        <text class="big" x="100" y="86" text-anchor="middle" font-size="38" font-weight="700" fill="#fff">--</text>
        <text class="small" x="100" y="106" text-anchor="middle" font-size="12" font-weight="600" fill="var(--soft)"></text>
        <text class="st" x="100" y="124" text-anchor="middle" font-size="12" font-weight="700" fill="var(--green)"></text></svg>
        <div class="row2"><div><div class="k">MAX 1 MIN</div><div class="v h1">--</div></div><div><div class="k">MAX 5 MIN</div><div class="v h5">--</div></div></div>`;
    },
    update: (el, c, d) => {
      const w = d && d.wbal, q = s => el.querySelector(s);
      el.classList.toggle('off', !w);
      if (!w) { q('.big').textContent = '--'; q('.small').textContent = 'your rider only'; q('.st').textContent = ''; q('.arc').setAttribute('d', ''); q('.cap').setAttribute('d', ''); q('.low').setAttribute('x1', -10); q('.low').setAttribute('x2', -10); return; }
      const col = level(w.pct);
      q('.arc').setAttribute('d', arcPath(0, w.pct / 100)); q('.arc').setAttribute('stroke', col);
      q('.cap').setAttribute('d', w.cap < 99.5 ? arcPath(w.cap / 100, 1) : '');
      if (w.low != null && w.low < w.pct - 0.5) {
        const a = Math.PI * (1 - Math.max(0, Math.min(1, w.low / 100)));
        const l = q('.low'); l.setAttribute('x1', (100 + 70 * Math.cos(a)).toFixed(1)); l.setAttribute('y1', (110 - 70 * Math.sin(a)).toFixed(1)); l.setAttribute('x2', (100 + 90 * Math.cos(a)).toFixed(1)); l.setAttribute('y2', (110 - 90 * Math.sin(a)).toFixed(1));
      } else { q('.low').setAttribute('x1', -10); q('.low').setAttribute('x2', -10); }
      if (w.empty != null) {
        q('.big').textContent = clock(w.empty); q('.big').setAttribute('fill', w.empty <= 30 ? 'var(--red)' : 'var(--orange)');
        q('.small').textContent = Math.round(w.pct) + ' %  ' + w.kj.toFixed(1) + ' kJ';
        q('.st').textContent = 'TO EMPTY AT ' + w.emptyW + ' W'; q('.st').setAttribute('fill', 'var(--orange)');
      } else {
        q('.big').textContent = Math.round(w.pct) + ' %'; q('.big').setAttribute('fill', col);
        q('.small').textContent = w.kj.toFixed(1) + ' kJ';
        q('.st').textContent = w.full == null ? 'HOLDING' : w.full <= 0 ? (w.cap < 99.5 ? 'FULL (MAX ' + Math.round(w.cap) + ' %)' : 'FULL') : 'FULL IN ' + clock(w.full);
        q('.st').setAttribute('fill', w.full == null ? 'var(--soft)' : 'var(--green)');
      }
      q('.h1').textContent = w.hold1 + ' W'; q('.h5').textContent = w.hold5 + ' W';
    }
  },
  powerdial: {
    build: el => {
      el.innerHTML = `<div class="lbl">POWER</div><svg viewBox="0 0 200 128" preserveAspectRatio="xMidYMid meet">${track}
        <path class="arc" fill="none" stroke="#5AA0FF" stroke-width="16" stroke-linecap="round"/>
        <text class="big" x="100" y="88" text-anchor="middle" font-size="40" font-weight="700" fill="#fff">--</text>
        <text class="small" x="100" y="108" text-anchor="middle" font-size="13" font-weight="600" fill="var(--soft)"></text>
        <text class="avg" x="100" y="125" text-anchor="middle" font-size="11" font-weight="600" fill="var(--label)"></text></svg>`;
    },
    update: (el, c, d) => {
      const q = s => el.querySelector(s);
      if (!d || d.power == null) { q('.big').textContent = '--'; q('.small').textContent = ''; q('.avg').textContent = ''; q('.arc').setAttribute('d', ''); return; }
      const share = d.ftp ? d.power / d.ftp : 0;
      q('.big').textContent = Math.round(d.power) + ' W';
      q('.small').textContent = d.ftp ? Math.round(100 * share) + ' % FTP' : '';
      q('.avg').textContent = (d.dial && d.dial.avg30 != null ? '30 s ' + Math.round(d.dial.avg30) + ' W' : '') + (d.dial && d.dial.wkg != null ? '  ·  ' + d.dial.wkg.toFixed(1) + ' W/kg' : '');
      q('.arc').setAttribute('d', arcPath(0, share / 2)); q('.arc').setAttribute('stroke', zoneColors[zoneOf(share)]);
    }
  },
  draftdial: {
    build: el => {
      el.innerHTML = `<div class="lbl">DRAFT / BRAKE</div><svg viewBox="0 0 200 128" preserveAspectRatio="xMidYMid meet">${track}
        <path d="M 44 110 A 56 56 0 0 1 156 110" fill="none" stroke="var(--track)" stroke-width="12" stroke-linecap="round"/>
        <path class="draft" fill="none" stroke="var(--green)" stroke-width="16" stroke-linecap="round"/>
        <path class="brake" fill="none" stroke="var(--red)" stroke-width="12" stroke-linecap="round"/>
        <text class="dv" x="100" y="92" text-anchor="middle" font-size="26" font-weight="700" fill="#fff">--</text>
        <text class="bv" x="100" y="112" text-anchor="middle" font-size="12" font-weight="700" fill="var(--soft)"></text></svg>`;
    },
    update: (el, c, d) => {
      const g = d && d.draft, q = s => el.querySelector(s);
      if (!g) return;
      q('.draft').setAttribute('d', arcPath(0, g.draft / 100));
      q('.brake').setAttribute('d', arcPath(0, g.brake / 100, 56));
      q('.dv').textContent = Math.round(g.draft) + ' %';
      q('.bv').textContent = 'BRAKE ' + (g.est ? (g.brake > 0 ? 'ON (est.)' : 'off (est.)') : Math.round(g.brake) + ' %');
    }
  },
  wind: {
    build: el => {
      el.innerHTML = `<div class="lbl">WIND</div><svg viewBox="0 0 200 160" preserveAspectRatio="xMidYMid meet">
        <circle cx="100" cy="80" r="62" fill="none" stroke="var(--track)" stroke-width="6"/>
        <path d="M 100 58 L 112 92 L 100 84 L 88 92 Z" fill="#fff"/>
        <g class="arrow"><path d="M 100 4 L 100 30" stroke="#5AA0FF" stroke-width="7" stroke-linecap="round"/><path d="M 88 26 L 100 42 L 112 26 Z" fill="#5AA0FF"/></g>
        <text class="sp" x="100" y="130" text-anchor="middle" font-size="18" font-weight="700" fill="#fff" dy="22">--</text></svg>`;
    },
    update: (el, c, d) => {
      const w = d && d.wind, q = s => el.querySelector(s);
      if (!w) { q('.sp').textContent = '--'; q('.arrow').setAttribute('opacity', 0); return; }
      q('.arrow').setAttribute('opacity', 1);
      q('.arrow').setAttribute('transform', `rotate(${w.angle.toFixed(0)} 100 80)`);
      const a = ((w.angle % 360) + 360) % 360, kind = a < 45 || a > 315 ? 'headwind' : a > 135 && a < 225 ? 'tailwind' : 'crosswind';
      q('.sp').textContent = (w.speed * 3.6).toFixed(0) + ' km/h  ' + kind;
    }
  },
  chart: {
    build: el => { el.innerHTML = '<div class="lbl"></div><svg viewBox="0 0 300 100" preserveAspectRatio="none"></svg><div class="sub"></div>'; },
    update: (el, c, d) => {
      el.querySelector('.lbl').textContent = c.label;
      el.querySelector('.sub').textContent = txt(d, c.text);
      const s = d && d.charts && d.charts[c.extra], svg = el.querySelector('svg');
      if (!s || !s.v || s.v.length < 2) { svg.innerHTML = ''; return; }
      const power = c.extra === 'power', n = s.v.length, cap = s.whole ? n : Math.max(n, s.cap || n);
      const top = power ? Math.max(1, (s.ref || 300) * 1.8) : 100;
      const x = i => (cap - n + i) * 300 / (cap - 1), y = v => 100 - Math.max(0, Math.min(1, v / top)) * 96;
      let out = '';
      for (let i = 0; i < n - 1; i++) {
        const a = s.v[i], b = s.v[i + 1];
        if (a == null || b == null) continue;
        const col = power ? zoneColors[zoneOf(a / (s.ref || 1))] : (a >= 50 ? '#68DF31' : a >= 25 ? '#E7C03F' : '#EF8A52');
        out += `<polygon points="${x(i).toFixed(1)},${y(a).toFixed(1)} ${x(i + 1).toFixed(1)},${y(b).toFixed(1)} ${x(i + 1).toFixed(1)},100 ${x(i).toFixed(1)},100" fill="${col}" fill-opacity=".55" stroke="${col}" stroke-width=".6"/>`;
      }
      if (power && s.ref) out += `<line x1="0" x2="300" y1="${y(s.ref).toFixed(1)}" y2="${y(s.ref).toFixed(1)}" stroke="#fff" stroke-dasharray="4 4" stroke-opacity=".6" vector-effect="non-scaling-stroke"/>`;
      svg.innerHTML = out;
    }
  },
  profile: {
    build: el => { el.innerHTML = '<div class="lbl">ROUTE</div><svg viewBox="0 0 300 90" preserveAspectRatio="none"></svg><div class="sub"></div>'; },
    update: (el, c, d) => {
      const note = txt(d, 'RouteChartText');
      el.querySelector('.sub').textContent = note && note[0] === '+' ? 'Climbing ahead: ' + note : note;
      const p = d && d.route, svg = el.querySelector('svg');
      const known = p && p.pts ? p.pts.filter(v => v) : [];
      if (!known.length) { svg.innerHTML = ''; return; }
      const low = Math.min(...known.map(v => v[0])), high = Math.max(...known.map(v => v[0]));
      const range = Math.max(30, high - low), floor = low - (range - (high - low)) / 2;
      const n = p.pts.length, y = e => 87 - (e - floor) / range * 78, x = k => k * 300 / (n - 1), here = p.past / (p.past + p.ahead) * 300;
      let out = '';
      for (let k = 0; k < n - 1; k++) {
        const a = p.pts[k], b = p.pts[k + 1];
        if (!a || !b) continue;
        const col = slopeColor(a[1]), dim = x(k + 1) <= here + 0.1 ? ' opacity=".3"' : '';
        out += `<polygon points="${x(k).toFixed(1)},${y(a[0]).toFixed(1)} ${x(k + 1).toFixed(1)},${y(b[0]).toFixed(1)} ${x(k + 1).toFixed(1)},90 ${x(k).toFixed(1)},90" fill="${col}" stroke="${col}" stroke-width=".8"${dim}/>`;
      }
      out += `<line x1="${here.toFixed(1)}" y1="0" x2="${here.toFixed(1)}" y2="90" stroke="#fff" stroke-width="1.5" vector-effect="non-scaling-stroke"/>`;
      svg.innerHTML = out;
    }
  }
};

// ---- screens ----
const screensEl = $('screens');
function landscape() { return window.innerWidth > window.innerHeight; }
function visibleIndexes() { return screensCfg.map((s, i) => i).filter(i => editing || !screensCfg[i].hidden); }
function layoutGrid(grid, items) {
  const cols = landscape() && items.length > 1 ? 2 : 1, rows = [];
  for (let i = 0; i < items.length; i += cols) rows.push(Math.max(...items.slice(i, i + cols).map(it => it.s || 1)));
  grid.style.gridTemplateColumns = `repeat(${cols}, minmax(0, 1fr))`;
  grid.style.gridTemplateRows = rows.map(r => `minmax(0, ${r}fr)`).join(' ');
}
let rendered = false;
function render() {
  // The first time, the screen seen last; afterwards, the one on show.
  const keep = rendered ? current() : Number(load('tpvScreen') || 0);
  rendered = true;
  screensEl.innerHTML = '';
  const shown = visibleIndexes();
  if (!shown.length) { screensCfg.forEach(s => s.hidden = false); return render(); }
  for (const si of shown) {
    const cfg = screensCfg[si], sec = document.createElement('section');
    sec.className = 'screen' + (cfg.hidden ? ' off' : '');
    sec.innerHTML = `<div class="edit-bar"><button class="name">${esc(cfg.name)} &#9998;</button><button class="tool" data-a="left">&#9664;</button><button class="tool" data-a="right">&#9654;</button><button class="tool" data-a="hide">${cfg.hidden ? 'Show' : 'Hide'}</button><button class="tool" data-a="del">&#128465;</button></div>`;
    const grid = document.createElement('div'); grid.className = 'grid';
    if (!cfg.items.length) grid.innerHTML = '<div class="empty">Empty screen.<br>Tap &#9998; then + Add a block.</div>';
    cfg.items.forEach((it, ii) => {
      const c = CAT[it.k], el = document.createElement('div');
      el.className = 'item'; el.dataset.k = it.k;
      R[c.type].build(el, c);
      const tools = document.createElement('div'); tools.className = 'tools';
      tools.innerHTML = '<button data-a="up">&#9650;</button><button data-a="down">&#9660;</button><button data-a="less">&minus;</button><button data-a="more">+</button><button class="x" data-a="x">&times;</button>';
      tools.onclick = e => { const a = e.target.dataset.a; if (a) itemAction(si, ii, a); };
      el.appendChild(tools);
      grid.appendChild(el);
    });
    layoutGrid(grid, cfg.items);
    sec.appendChild(grid);
    const add = document.createElement('button'); add.className = 'add'; add.textContent = '+ Add a block';
    add.onclick = () => openPicker(si);
    sec.appendChild(add);
    sec.querySelector('.name').onclick = () => { const n = prompt('Screen name', cfg.name); if (n && n.trim()) { cfg.name = n.trim().slice(0, 16).toUpperCase(); saveCfg(); render(); } };
    sec.querySelector('.edit-bar').addEventListener('click', e => { const a = e.target.dataset.a; if (a) screenAction(si, a); });
    screensEl.appendChild(sec);
  }
  const nav = $('nav'); nav.innerHTML = '';
  shown.forEach((si, i) => {
    const b = document.createElement('button'); b.textContent = screensCfg[si].name;
    if (screensCfg[si].hidden) b.classList.add('hidden');
    b.onclick = () => goTo(i, true);
    nav.appendChild(b);
  });
  if (editing) {
    const b = document.createElement('button'); b.textContent = '+ SCREEN';
    b.onclick = () => { screensCfg.push({ name: 'SCREEN ' + (screensCfg.length + 1), items: [] }); saveCfg(); render(); goTo(visibleIndexes().length - 1, true); };
    nav.appendChild(b);
  }
  const target = Math.max(0, Math.min(keep, shown.length - 1));
  goTo(target, false);
  requestAnimationFrame(() => { if (current() !== target) goTo(target, false); });
  if (lastData) update(lastData);
}
function current() { return Math.round(screensEl.scrollLeft / Math.max(1, screensEl.clientWidth)); }
function goTo(i, smooth) { screensEl.scrollTo({ left: i * screensEl.clientWidth, behavior: smooth ? 'smooth' : 'auto' }); markNav(i); }
function markNav(i = current()) {
  [...$('nav').children].forEach((b, k) => b.classList.toggle('on', k === i));
  const on = $('nav').children[i]; if (on && on.scrollIntoView) on.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  store('tpvScreen', String(i));
}
screensEl.addEventListener('scroll', () => { clearTimeout(markNav.t); markNav.t = setTimeout(() => markNav(), 80); });
let lastLandscape = landscape();
window.addEventListener('resize', () => {
  if (landscape() !== lastLandscape) { lastLandscape = landscape(); render(); }
  goTo(Number(load('tpvScreen') || 0), false);
});
function itemAction(si, ii, a) {
  const items = screensCfg[si].items, it = items[ii];
  if (a === 'x') items.splice(ii, 1);
  else if (a === 'less') it.s = Math.max(1, (it.s || 1) - 1);
  else if (a === 'more') it.s = Math.min(5, (it.s || 1) + 1);
  else if (a === 'up' && ii > 0) [items[ii - 1], items[ii]] = [items[ii], items[ii - 1]];
  else if (a === 'down' && ii < items.length - 1) [items[ii + 1], items[ii]] = [items[ii], items[ii + 1]];
  saveCfg(); render();
}
function screenAction(si, a) {
  const pos = visibleIndexes().indexOf(si);
  if (a === 'left' && si > 0) { [screensCfg[si - 1], screensCfg[si]] = [screensCfg[si], screensCfg[si - 1]]; saveCfg(); render(); goTo(pos - 1, false); return; }
  if (a === 'right' && si < screensCfg.length - 1) { [screensCfg[si + 1], screensCfg[si]] = [screensCfg[si], screensCfg[si + 1]]; saveCfg(); render(); goTo(pos + 1, false); return; }
  if (a === 'hide') { screensCfg[si].hidden = !screensCfg[si].hidden; }
  if (a === 'del') {
    if (screensCfg.length <= 1) { alert('Keep at least one screen.'); return; }
    if (!confirm('Delete the screen "' + screensCfg[si].name + '"?')) return;
    screensCfg.splice(si, 1);
  }
  saveCfg(); render();
}
function openPicker(si) {
  const have = new Set(screensCfg[si].items.map(i => i.k));
  let html = `<h3>Add to ${esc(screensCfg[si].name)}</h3>`, group = '';
  for (const c of CATALOG) {
    if (c[0] !== group) { html += (group ? '</div>' : '') + `<div class="g">${c[0]}</div><div class="opts">`; group = c[0]; }
    html += `<button data-k="${c[1]}" class="${have.has(c[1]) ? 'have' : ''}">${esc(c[2])}</button>`;
  }
  html += '</div><div style="margin-top:14px;text-align:right"><button class="tool" id="pickerClose">Close</button></div>';
  $('pickerSheet').innerHTML = html;
  $('picker').classList.add('open');
  $('pickerSheet').onclick = e => {
    const k = e.target.dataset.k;
    if (e.target.id === 'pickerClose') { $('picker').classList.remove('open'); return; }
    if (!k) return;
    const t = CAT[k].type;
    screensCfg[si].items.push({ k, s: ['wbalgauge', 'powerdial', 'draftdial', 'wind', 'chart', 'profile'].includes(t) ? 2 : 1 });
    saveCfg(); $('picker').classList.remove('open'); render();
  };
}
$('picker').onclick = e => { if (e.target.id === 'picker') $('picker').classList.remove('open'); };
$('editBtn').onclick = () => {
  editing = !editing;
  document.body.classList.toggle('editing', editing);
  $('editBtn').innerHTML = editing ? 'Done' : '&#9998;';
  $('editBtn').classList.toggle('main', editing);
  $('resetBtn').style.display = editing ? '' : 'none';
  render();
};
$('resetBtn').onclick = () => { if (confirm('Go back to the four starting screens?')) { screensCfg = JSON.parse(JSON.stringify(DEFAULT)); saveCfg(); render(); goTo(0, false); } };

// ---- live values ----
function update(d) {
  for (const el of screensEl.querySelectorAll('.item')) {
    const c = CAT[el.dataset.k];
    try { R[c.type].update(el, c, d); } catch (e) {}
  }
}
let failures = 0, charts = null;
async function tick() {
  try {
    const r = await fetch('/data', { cache: 'no-store' });
    const d = await r.json();
    failures = 0;
    if (d.charts) charts = d.charts; else d.charts = charts;
    lastData = d;
    $('state').textContent = d.live ? 'live' : 'waiting for the game';
    $('rider').textContent = txt(d, 'RiderText') || d.rider || 'TPV Widget';
    update(d);
    showHighlight(d.hl);
    showParty(d.party);
  } catch (e) {
    if (++failures >= 3) $('state').textContent = 'PC not reachable';
  }
}
render();
setInterval(tick, 500);
tick();
// Keeps the screen on while the page is shown, where the phone allows it.
// ---- the ride highlights card, shown once when a ride ends ----
function openHighlight(id) {
  $('hlImg').src = '/highlight.png?v=' + encodeURIComponent(id);
  $('hl').classList.add('on');
  store('tpvHl', id);
}
function showHighlight(h) {
  if (h && h.fresh && h.id !== load('tpvHl') && !$('hl').classList.contains('on')) openHighlight(h.id);
}
$('hlClose').onclick = () => $('hl').classList.remove('on');
// ---- confetti when you beat one of your 30-day bests ----
let partyId = null, pieces = [], partyRunning = false;
function showParty(p) {
  const box = $('party');
  if (!p) { if (box.classList.contains('on') && !partyRunning) box.classList.remove('on'); partyId = null; return; }
  $('partyLines').innerHTML = p.lines.map(esc).join('<br>');
  box.classList.add('on');
  if (p.id !== partyId) { partyId = p.id; burst(); }
}
function burst() {
  const cv = $('partyCanvas'), w = cv.width = window.innerWidth, h = cv.height = window.innerHeight;
  const colors = ['#68DF31', '#E7C03F', '#EF8A52', '#FF3B30', '#4F76F5', '#C98BFF', '#FFFFFF', '#5AE0E0'];
  for (let i = 0; i < 150; i++) pieces.push({ x: w * (0.05 + 0.9 * Math.random()), y: i % 3 ? h * (0.7 + 0.3 * Math.random()) : -20 - h * 0.4 * Math.random(),
    vx: (Math.random() - 0.5) * w * (i % 3 ? 1.2 : 0.2), vy: i % 3 ? -h * (0.9 + 0.9 * Math.random()) : 0,
    a: Math.random() * 6.3, va: (Math.random() - 0.5) * 16, s: 6 + 8 * Math.random(), c: colors[i % colors.length] });
  if (!partyRunning) { partyRunning = true; let last = performance.now(), start = last; requestAnimationFrame(function step(now) {
    const dt = Math.min(0.05, (now - last) / 1000); last = now;
    const ctx = cv.getContext('2d'); ctx.clearRect(0, 0, w, h);
    for (const q of pieces) { q.vy += h * 0.5 * dt; q.vx *= 1 - 1.5 * dt; q.vy *= 1 - 2 * dt; q.x += (q.vx + 30 * Math.sin(now / 300 + q.va)) * dt; q.y += q.vy * dt; q.a += q.va * dt;
      ctx.save(); ctx.translate(q.x, q.y); ctx.rotate(q.a); ctx.fillStyle = q.c; ctx.fillRect(-q.s / 2, -q.s / 4, q.s, q.s / 2); ctx.restore(); }
    pieces = pieces.filter(q => q.y < h + 20);
    if (pieces.length && now - start < 6000) requestAnimationFrame(step);
    else { pieces = []; ctx.clearRect(0, 0, w, h); partyRunning = false; if (partyId === null) $('party').classList.remove('on'); }
  }); }
}

// ---- keeping the screen on ----
// The browser's own "keep awake" only works on secure (https) pages, which a page from the PC on the home Wi-Fi is not.
// So a silent video (no sound track at all, so it never stops your music) plays behind the page: a playing video keeps
// the screen on. Phones only start a video after a touch, hence the one tap.
let wakeOn = false;
async function keepAwake() {
  try { if ('wakeLock' in navigator && window.isSecureContext) { await navigator.wakeLock.request('screen'); wakeOn = true; } } catch (e) {}
  const v = $('wakeVideo');
  try { v.muted = false; v.volume = 1; await v.play(); wakeOn = true; } catch (e) {
    // Without a touch yet, it can only start muted: the next tap turns it into the real thing.
    try { v.muted = true; await v.play(); } catch (e2) {}
  }
  $('wakeHint').style.display = wakeOn ? 'none' : '';
}
document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') { wakeOn = false; keepAwake(); } });
['pointerdown', 'touchend', 'click'].forEach(ev => document.addEventListener(ev, () => { if (!wakeOn || $('wakeVideo').paused) keepAwake(); }, { passive: true }));
$('wakeVideo').addEventListener('pause', () => { if (document.visibilityState === 'visible') { wakeOn = false; $('wakeHint').style.display = ''; } });
keepAwake();
</script>
</body>
</html>
'@
