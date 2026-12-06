# Ride highlights: when the game writes the ride file at the end of a session, the ride is summed up on a card
# (shown on the PC and the phone, and saved as a picture in Documents\TPVirtual\Highlights). Nothing leaves the PC.
Add-Type -ReferencedAssemblies ([Windows.FrameworkElement].Assembly.Location), ([Windows.UIElement].Assembly.Location), ([Windows.Threading.Dispatcher].Assembly.Location), 'System.Xaml' @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Media;

public sealed class TpvRide {
    public DateTime Start;
    public int Elapsed, Moving;
    public double DistanceKm, AscentM, AvgSpeed, AvgPower, NormPower, IntensityFactor, Tss, Kj, MaxPower;
    public double AvgHr = double.NaN, MaxHr = double.NaN, AvgCadence = double.NaN;
    public double[] Bests = new double[5];
    public double[] Zones = new double[7];
    public double WbalMinPct = double.NaN; public int WbalMinAt;
    public int LongestAboveCp; public double LongestAboveCpWatts;
    public double[] PowerBins = new double[0], AltBins = new double[0];
    public bool HasPower;

    static readonly double[] ZoneLimits = { 0.55, 0.75, 0.90, 1.05, 1.20, 1.50 };

    // Everything is read from the ride file: one value per second.
    public static TpvRide FromFit(string path, double ftp, double cp, double wPrime) {
        byte[] b = File.ReadAllBytes(path);
        if (b.Length < 14 || b[8] != '.' || b[9] != 'F' || b[10] != 'I' || b[11] != 'T') return null;
        int headerSize = b[0];
        long end = Math.Min(b.Length, headerSize + (long)BitConverter.ToUInt32(b, 4));
        var defs = new Dictionary<int, int[][]>();
        var recs = new List<double[]>();          // time, power, hr, cad, speed, alt, dist
        double sessDist = double.NaN, sessAscent = double.NaN;
        long lastTime = 0;
        int p = headerSize;
        while (p < end) {
            int h = b[p++];
            int local; bool compressed = false;
            if ((h & 0x80) != 0) {
                local = (h >> 5) & 3; int offset = h & 0x1F;
                long t = (lastTime & ~0x1FL) + offset;
                if (offset < (lastTime & 0x1F)) t += 0x20;
                lastTime = t; compressed = true;
            } else if ((h & 0x40) != 0) {
                local = h & 0x0F; bool dev = (h & 0x20) != 0;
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
                continue;
            } else local = h & 0x0F;
            if (!defs.ContainsKey(local)) break;
            int[][] d = defs[local];
            int gnum = d[0][0]; bool be = d[0][1] == 1;
            double[] r = { compressed ? lastTime : -1, double.NaN, double.NaN, double.NaN, double.NaN, double.NaN, double.NaN };
            for (int i = 1; i < d.Length; i++) {
                int num = d[i][0], size = d[i][1];
                if (p + size > b.Length) return null;
                long v = 0; bool invalid = true;
                for (int k = 0; k < size && k < 8; k++) { int by = b[p + (be ? size - 1 - k : k)]; v |= (long)by << (8 * k); if (by != 0xFF) invalid = false; }
                p += size;
                if (num == 253 && size == 4) { lastTime = v; r[0] = v; continue; }
                if (invalid) continue;
                if (gnum == 20) {
                    if (num == 7 && size == 2) r[1] = v;
                    else if (num == 3 && size == 1) r[2] = v;
                    else if (num == 4 && size == 1) r[3] = v;
                    else if ((num == 6 && size == 2) || (num == 73 && size == 4)) r[4] = v / 1000.0;
                    else if ((num == 2 && size == 2) || (num == 78 && size == 4)) r[5] = v / 5.0 - 500;
                    else if (num == 5 && size == 4) r[6] = v / 100.0;
                } else if (gnum == 18) {
                    if (num == 9 && size == 4) sessDist = v / 100.0;
                    else if (num == 22 && size == 2) sessAscent = v;
                }
            }
            p += d[0][2];
            if (gnum == 20 && r[0] >= 0) recs.Add(r);
        }
        if (recs.Count < 2) return null;
        long first = (long)recs[0][0], last = (long)recs[recs.Count - 1][0];
        int n2 = (int)Math.Max(1, Math.Min(12 * 3600, last - first + 1));
        double[][] s = new double[7][];
        for (int c = 1; c < 7; c++) { s[c] = new double[n2]; for (int i = 0; i < n2; i++) s[c][i] = double.NaN; }
        foreach (double[] r in recs) {
            long k = (long)r[0] - first;
            if (k < 0 || k >= n2) continue;
            for (int c = 1; c < 7; c++) if (!double.IsNaN(r[c])) s[c][k] = r[c];
        }
        var ride = new TpvRide();
        ride.Start = new DateTime(1989, 12, 31, 0, 0, 0, DateTimeKind.Utc).AddSeconds(first).ToLocalTime();
        ride.Elapsed = n2;
        int[] power = new int[n2];
        for (int i = 0; i < n2; i++) { double v = s[1][i]; power[i] = double.IsNaN(v) || v > 2500 ? 0 : (int)v; }
        ride.HasPower = power.Any(v => v > 0);
        // Moving: speed above 1 km/h, or pedalling when the speed is missing.
        int moving = 0;
        for (int i = 0; i < n2; i++) { double v = s[4][i]; if ((!double.IsNaN(v) && v > 0.3) || (double.IsNaN(v) && power[i] > 0)) moving++; }
        ride.Moving = Math.Max(1, moving);
        double distMin = double.NaN, distMax = double.NaN;
        for (int i = 0; i < n2; i++) { double v = s[6][i]; if (double.IsNaN(v)) continue; if (double.IsNaN(distMin) || v < distMin) distMin = v; if (double.IsNaN(distMax) || v > distMax) distMax = v; }
        double meters = !double.IsNaN(sessDist) && sessDist > 0 ? sessDist : (double.IsNaN(distMax) ? 0 : distMax - distMin);
        ride.DistanceKm = meters / 1000;
        ride.AvgSpeed = meters / ride.Moving * 3.6;
        if (!double.IsNaN(sessAscent) && sessAscent > 0) ride.AscentM = sessAscent;
        else {
            double gain = 0, lastAlt = double.NaN;
            for (int i = 0; i < n2; i++) { double a = s[5][i]; if (double.IsNaN(a)) continue; if (double.IsNaN(lastAlt)) lastAlt = a; else if (a > lastAlt + 0.5) { gain += a - lastAlt; lastAlt = a; } else if (a < lastAlt - 0.5) lastAlt = a; }
            ride.AscentM = gain;
        }
        double sum = 0; double max = 0;
        foreach (int v in power) { sum += v; if (v > max) max = v; }
        ride.AvgPower = sum / n2; ride.MaxPower = max; ride.Kj = sum / 1000;
        double sum4 = 0; int cnt4 = 0; double roll = 0;
        for (int i = 0; i < n2; i++) {
            roll += power[i]; if (i >= 30) roll -= power[i - 30];
            if (i >= 29) { double a = roll / 30; sum4 += a * a * a * a; cnt4++; }
        }
        ride.NormPower = cnt4 > 0 ? Math.Pow(sum4 / cnt4, 0.25) : ride.AvgPower;
        if (ftp > 0) {
            ride.IntensityFactor = ride.NormPower / ftp;
            ride.Tss = n2 * ride.NormPower * ride.IntensityFactor / (ftp * 3600) * 100;
            foreach (int v in power) { int z = 0; while (z < 6 && v >= ZoneLimits[z] * ftp) z++; ride.Zones[z]++; }
        }
        int[] windows = { 5, 30, 60, 300, 1200 };
        long[] cum = new long[n2 + 1];
        for (int i = 0; i < n2; i++) cum[i + 1] = cum[i] + power[i];
        for (int wi = 0; wi < 5; wi++) {
            int len = windows[wi];
            for (int i = len; i <= n2; i++) ride.Bests[wi] = Math.Max(ride.Bests[wi], (cum[i] - cum[i - len]) / (double)len);
        }
        double hrSum = 0, hrMax = 0, cadSum = 0; int hrN = 0, cadN = 0;
        for (int i = 0; i < n2; i++) {
            double hr = s[2][i], cad = s[3][i];
            if (!double.IsNaN(hr) && hr > 30 && hr < 240) { hrSum += hr; hrN++; if (hr > hrMax) hrMax = hr; }
            if (!double.IsNaN(cad) && cad > 0 && cad < 250) { cadSum += cad; cadN++; }
        }
        if (hrN > 60) { ride.AvgHr = hrSum / hrN; ride.MaxHr = hrMax; }
        if (cadN > 60) ride.AvgCadence = cadSum / cadN;
        // W'bal (CP model), the lowest point of the ride.
        if (cp > 0 && wPrime > 0) {
            double w = wPrime, low = wPrime; int at = 0;
            for (int i = 0; i < n2; i++) {
                if (power[i] > cp) w -= power[i] - cp; else w += (cp - power[i]) * (wPrime - w) / wPrime;
                if (w < low) { low = w; at = i; }
            }
            ride.WbalMinPct = 100 * Math.Max(0, low) / wPrime; ride.WbalMinAt = at;
            // Longest stretch with the 10 s average at or above CP.
            double r10 = 0; int run = 0; double runSum = 0;
            for (int i = 0; i < n2; i++) {
                r10 += power[i]; if (i >= 10) r10 -= power[i - 10];
                if (i >= 9 && r10 / 10 >= cp) { run++; runSum += power[i]; if (run > ride.LongestAboveCp) { ride.LongestAboveCp = run; ride.LongestAboveCpWatts = runSum / run; } }
                else { run = 0; runSum = 0; }
            }
        }
        int bins = 150;
        ride.PowerBins = new double[bins]; ride.AltBins = new double[bins];
        for (int k = 0; k < bins; k++) {
            int a = (int)((long)k * n2 / bins), z = (int)Math.Max(a + 1, (long)(k + 1) * n2 / bins);
            double ps = 0, al = 0; int an = 0;
            for (int i = a; i < z && i < n2; i++) { ps += power[i]; double v = s[5][i]; if (!double.IsNaN(v)) { al += v; an++; } }
            ride.PowerBins[k] = ps / Math.Max(1, z - a);
            ride.AltBins[k] = an > 0 ? al / an : double.NaN;
        }
        return ride;
    }
}

// The ride's power over time, coloured by zone, over a faint elevation silhouette.
public sealed class TpvHighlightChart : FrameworkElement {
    static readonly string[] ZoneColors = { "#8A8F9A", "#2F6FD6", "#3DA62E", "#C8A400", "#D0620F", "#D42A20", "#9B55C4" };
    static readonly double[] ZoneLimits = { 0.55, 0.75, 0.90, 1.05, 1.20, 1.50 };
    double[] power = new double[0], alt = new double[0];
    double ftp;
    public void SetData(double[] p, double[] a, double f) { power = p ?? new double[0]; alt = a ?? new double[0]; ftp = f; InvalidateVisual(); }
    static Brush B(string c, byte alpha = 255) { var col = (Color)ColorConverter.ConvertFromString(c); col.A = alpha; var br = new SolidColorBrush(col); br.Freeze(); return br; }
    protected override void OnRender(DrawingContext dc) {
        double w = ActualWidth, h = ActualHeight;
        if (w < 2 || h < 2) return;
        dc.DrawRoundedRectangle(B("#060E30", 110), null, new Rect(0, 0, w, h), 14, 14);
        int n = power.Length;
        if (n == 0) return;
        double bw = w / n;
        double lo = double.MaxValue, hi = double.MinValue;
        foreach (double a in alt) if (!double.IsNaN(a)) { lo = Math.Min(lo, a); hi = Math.Max(hi, a); }
        if (hi > lo) {
            double range = Math.Max(30, hi - lo);
            var g = new StreamGeometry();
            using (var c = g.Open()) {
                c.BeginFigure(new Point(0, h), true, true);
                for (int i = 0; i < alt.Length; i++) { double a = double.IsNaN(alt[i]) ? lo : alt[i]; c.LineTo(new Point(i * bw + bw / 2, h - 6 - (a - lo) / range * h * 0.55), true, false); }
                c.LineTo(new Point(w, h), true, false);
            }
            g.Freeze();
            dc.DrawGeometry(B("#FFFFFF", 28), null, g);
        }
        double top = Math.Max(ftp * 1.6, power.Max() * 1.05);
        if (top <= 0) return;
        for (int i = 0; i < n; i++) {
            double v = power[i]; if (v <= 0) continue;
            int z = 0; if (ftp > 0) while (z < 6 && v >= ZoneLimits[z] * ftp) z++;
            double bh = Math.Min(1, v / top) * (h - 10);
            dc.DrawRectangle(B(ZoneColors[z], 235), null, new Rect(i * bw, h - bh, Math.Max(1, bw - 0.6), bh));
        }
        if (ftp > 0) {
            double y = h - ftp / top * (h - 10);
            var pen = new Pen(B("#FFFFFF", 150), 2) { DashStyle = new DashStyle(new double[] { 4, 4 }, 0) };
            dc.DrawLine(pen, new Point(0, y), new Point(w, y));
            var ft = new FormattedText("FTP", System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface("Segoe UI Semibold"), 18, B("#FFFFFF", 190), 1.0);
            dc.DrawText(ft, new Point(8, y - 24));
        }
    }
}
'@

function ConvertTo-XmlText([string]$Text) { return [Security.SecurityElement]::Escape($Text) }

function Format-RideDuration([double]$Seconds) {
    $t = [int][math]::Round($Seconds)
    if ($t -ge 3600) { return '{0}:{1:00}:{2:00}' -f [math]::Floor($t / 3600), [math]::Floor(($t % 3600) / 60), ($t % 60) }
    return '{0}:{1:00}' -f [math]::Floor($t / 60), ($t % 60)
}

# The card, as WPF elements: rendered to a picture, and shown in the window.
function New-HighlightCard($Ride, [string]$Title, [double]$Ftp, $Records, $Facts) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $en = [Globalization.CultureInfo]::GetCultureInfo('en-GB')
    function Tile([string]$Label, [string]$Value, [string]$Unit) {
        $u = $(if ($Unit) { "<Run Text=`" $(ConvertTo-XmlText $Unit)`" FontSize=`"24`" Foreground=`"#C5D3F5`" FontWeight=`"SemiBold`"/>" } else { '' })
        return "<Border Background=`"#26FFFFFF`" CornerRadius=`"18`" Padding=`"18,12`" Margin=`"7`"><StackPanel><TextBlock Text=`"$(ConvertTo-XmlText $Label)`" FontSize=`"19`" FontWeight=`"Bold`" Foreground=`"#9DBBFF`"/><Viewbox StretchDirection=`"DownOnly`" HorizontalAlignment=`"Left`" Height=`"56`"><TextBlock FontSize=`"44`" FontWeight=`"Bold`" Foreground=`"#FFFFFF`"><Run Text=`"$(ConvertTo-XmlText $Value)`"/>$u</TextBlock></Viewbox></StackPanel></Border>"
    }
    function Row($Tiles) { return "<UniformGrid Columns=`"$($Tiles.Count)`">$($Tiles -join '')</UniformGrid>" }
    $hr = $(if ([double]::IsNaN($Ride.AvgHr)) { Tile 'HEART RATE' '--' '' } else { Tile 'HEART RATE' "$([int][math]::Round($Ride.AvgHr)) / $([int]$Ride.MaxHr)" 'bpm' })
    $cad = $(if ([double]::IsNaN($Ride.AvgCadence)) { Tile 'CADENCE' '--' '' } else { Tile 'CADENCE' "$([int][math]::Round($Ride.AvgCadence))" 'rpm' })
    $rows = @(
        (Row @((Tile 'DURATION' (Format-RideDuration $Ride.Moving) ''), (Tile 'DISTANCE' $Ride.DistanceKm.ToString('0.0', $inv) 'km'), (Tile 'ELEVATION' "$([int][math]::Round($Ride.AscentM))" 'm'), (Tile 'AVG SPEED' $Ride.AvgSpeed.ToString('0.0', $inv) 'km/h'))),
        (Row @((Tile 'AVG POWER' "$([int][math]::Round($Ride.AvgPower))" 'W'), (Tile 'NORMALIZED' "$([int][math]::Round($Ride.NormPower))" 'W'), (Tile 'INTENSITY' $Ride.IntensityFactor.ToString('0.00', $inv) ''), (Tile 'TSS' "$([int][math]::Round($Ride.Tss))" ''))),
        (Row @((Tile 'WORK' "$([int][math]::Round($Ride.Kj))" 'kJ'), (Tile 'MAX POWER' "$([int][math]::Round($Ride.MaxPower))" 'W'), $hr, $cad))
    )
    # Time in zones: a bar with the share of each zone.
    $zoneColors = '#8A8F9A', '#2F6FD6', '#3DA62E', '#C8A400', '#D0620F', '#D42A20', '#9B55C4'
    $total = [math]::Max(1, ($Ride.Zones | Measure-Object -Sum).Sum)
    $cols = ''; $cells = ''; $labels = ''
    for ($z = 0; $z -lt 7; $z++) {
        $share = [double]$Ride.Zones[$z] / $total
        $cols += "<ColumnDefinition Width=`"$($share.ToString('0.0000', $inv))*`"/>"
        $cells += "<Border Grid.Column=`"$z`" Background=`"$($zoneColors[$z])`"/>"
        $text = $(if ($share -ge 0.06) { "Z$($z + 1) $([int][math]::Round(100 * $share)) %" } else { '' })
        $labels += "<TextBlock Grid.Row=`"1`" Grid.Column=`"$z`" Text=`"$text`" FontSize=`"17`" FontWeight=`"SemiBold`" Foreground=`"#C5D3F5`" HorizontalAlignment=`"Center`" Margin=`"0,6,0,0`"/>"
    }
    $zonesXaml = "<Grid Margin=`"7,10,7,0`"><Grid.RowDefinitions><RowDefinition Height=`"18`"/><RowDefinition Height=`"Auto`"/></Grid.RowDefinitions><Grid.ColumnDefinitions>$cols</Grid.ColumnDefinitions>$cells$labels</Grid>"
    # Best efforts: gold when a 30-day best was beaten in this ride.
    $names = '5 S', '30 S', '1 MIN', '5 MIN', '20 MIN'
    $bestTiles = for ($i = 0; $i -lt 5; $i++) {
        $v = [double]$Ride.Bests[$i]
        $value = $(if ($v -gt 0) { "$([int][math]::Round($v))" } else { '--' })
        $gold = $Records -and $Records[$i]
        $border = $(if ($gold) { 'BorderBrush="#FFD54A" BorderThickness="3" Background="#33FFD54A"' } else { 'Background="#26FFFFFF"' })
        $tag = $(if ($gold) { '<TextBlock Text="30-DAY BEST" FontSize="15" FontWeight="Black" Foreground="#FFD54A" HorizontalAlignment="Center" Margin="0,2,0,0"/>' } else { '<TextBlock Text=" " FontSize="15"/>' })
        "<Border $border CornerRadius=`"18`" Padding=`"8,10`" Margin=`"7`"><StackPanel><TextBlock Text=`"$($names[$i])`" FontSize=`"19`" FontWeight=`"Bold`" Foreground=`"#9DBBFF`" HorizontalAlignment=`"Center`"/><TextBlock FontSize=`"40`" FontWeight=`"Bold`" Foreground=`"$(if ($gold) { '#FFD54A' } else { '#FFFFFF' })`" HorizontalAlignment=`"Center`"><Run Text=`"$value`"/><Run Text=`" W`" FontSize=`"22`" Foreground=`"#C5D3F5`"/></TextBlock>$tag</StackPanel></Border>"
    }
    $factsXaml = ($Facts | ForEach-Object { "<TextBlock Margin=`"7,5`" FontSize=`"27`" Foreground=`"#FFFFFF`" TextWrapping=`"Wrap`"><Run Text=`"$([char]0x25B8)  `" Foreground=`"#FFD54A`"/><Run Text=`"$(ConvertTo-XmlText $_)`"/></TextBlock>" }) -join ''
    $factsBlock = $(if ($Facts) { "<TextBlock Text=`"HIGHLIGHTS`" FontSize=`"22`" FontWeight=`"Bold`" Foreground=`"#9DBBFF`" Margin=`"7,22,7,4`"/>$factsXaml" } else { '' })
    $date = $Ride.Start.ToString('dddd d MMMM yyyy  ·  HH:mm', $en)
    $xaml = @"
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1080" Padding="40,40,40,30" TextOptions.TextFormattingMode="Ideal" UseLayoutRounding="True">
  <Border.Background>
    <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#122A78" Offset="0"/><GradientStop Color="#0B1A52" Offset="0.55"/><GradientStop Color="#3A2358" Offset="1"/>
    </LinearGradientBrush>
  </Border.Background>
  <StackPanel TextElement.FontFamily="Segoe UI">
    <TextBlock Text="RIDE HIGHLIGHTS" FontSize="26" FontWeight="Black" Foreground="#FFD54A" Margin="7,0"/>
    <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left" Margin="7,2,7,0"><TextBlock Text="$(ConvertTo-XmlText $Title)" FontSize="54" FontWeight="Black" Foreground="#FFFFFF"/></Viewbox>
    <TextBlock Text="$(ConvertTo-XmlText $date)" FontSize="25" Foreground="#C5D3F5" Margin="7,0,7,14"/>
    $($rows -join "`n    ")
    <TextBlock Text="POWER" FontSize="22" FontWeight="Bold" Foreground="#9DBBFF" Margin="7,18,7,6"/>
    <Border x:Name="ChartHost" Height="230" Margin="7,0"/>
    $zonesXaml
    <TextBlock Text="BEST EFFORTS" FontSize="22" FontWeight="Bold" Foreground="#9DBBFF" Margin="7,22,7,0"/>
    <UniformGrid Columns="5">$($bestTiles -join '')</UniformGrid>
    $factsBlock
    <TextBlock Text="TPV Widget" FontSize="18" Foreground="#809DBBFF" HorizontalAlignment="Right" Margin="7,18,7,0"/>
  </StackPanel>
</Border>
"@
    $card = [Windows.Markup.XamlReader]::Parse($xaml)
    $chart = New-Object TpvHighlightChart
    $chart.SetData($Ride.PowerBins, $Ride.AltBins, $Ftp)
    $card.FindName('ChartHost').Child = $chart
    return $card
}

# Renders the card to PNG bytes.
function ConvertTo-HighlightPng($Card) {
    $Card.Measure([Windows.Size]::new(1080, [double]::PositiveInfinity))
    $height = [math]::Ceiling($Card.DesiredSize.Height)
    $Card.Arrange([Windows.Rect]::new(0, 0, 1080, $height))
    $Card.UpdateLayout()
    $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap 1080, ([int]$height), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($Card)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $ms = New-Object IO.MemoryStream
    $enc.Save($ms)
    return , $ms.ToArray()
}

function ConvertTo-HighlightImage([byte[]]$Png) {
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $img.StreamSource = New-Object IO.MemoryStream (, $Png)
    $img.EndInit()
    $img.Freeze()
    return $img
}

# The card in a window on the PC: Close, or open the folder where the pictures are kept.
function New-HighlightWindow([byte[]]$Png, [string]$Path) {
    $img = ConvertTo-HighlightImage $Png
    $maxH = [Windows.SystemParameters]::WorkArea.Height * 0.9 - 70
    $h = [math]::Min($maxH, $img.PixelHeight)
    $w = [math]::Round($h * $img.PixelWidth / [math]::Max(1, $img.PixelHeight))
    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Ride highlights - TPV Widget" SizeToContent="WidthAndHeight" ResizeMode="NoResize" WindowStartupLocation="CenterScreen"
        Topmost="True" ShowActivated="False" Background="#0B1A52" WindowStyle="ToolWindow">
  <StackPanel>
    <Image x:Name="Card" Width="$w" Height="$([math]::Round($h))" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="10,8">
      <Button x:Name="FolderButton" Content="Open folder" Padding="14,5" Margin="0,0,8,0"/>
      <Button x:Name="CloseButton" Content="Close" Padding="14,5" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
"@
    $win = [Windows.Markup.XamlReader]::Parse($xaml)
    $win.FindName('Card').Source = $img
    $win.FindName('CloseButton').add_Click({ param($s) [Windows.Window]::GetWindow($s).Close() })
    $win.FindName('FolderButton').Tag = $Path
    $win.FindName('FolderButton').add_Click({
        param($s)
        $p = [string]$s.Tag
        if ($p -and (Test-Path -LiteralPath $p)) { Start-Process explorer.exe "/select,`"$p`"" }
        elseif ($p) { $dir = Split-Path $p; if (Test-Path -LiteralPath $dir) { Start-Process explorer.exe "`"$dir`"" } }
    })
    return $win
}
