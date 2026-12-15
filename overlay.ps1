# Always-on-top, click-through overlay for TrainingPeaks Virtual.
# Ctrl+Alt+F1 / F2 / F3: previous track / play-pause / next track | Ctrl+Alt+F7: reset braking score | Ctrl+Alt+F8: edit layout | Ctrl+Alt+F9: show/hide | Ctrl+Alt+F10: quit | Ctrl+Alt+F11: HUD menu
param(
    [string]$FocusFile = "$([Environment]::GetFolderPath('MyDocuments'))\TPVirtual\Broadcast\focus.json",
    # Power above this share of FTP while the game brakes counts as pedaling too hard.
    [double]$FtpPercent = 33,
    # Leave at 0 to read the FTP configured in TPVirtual.
    [double]$FtpWatts = 0,
    # CP and W' are only known for this rider, so W'bal is only computed for them.
    # Empty: the account logged into TPVirtual, read from its log.
    [string]$MyRiderName = '',
    # Leave empty to follow the route named in the TPVirtual log.
    [string]$RouteOverride = '',
    # Only the HUD on the game: no widget window, an icon by the clock for the settings.
    [switch]$HudOnly
)

$ErrorActionPreference = 'Stop'
$logPath = Join-Path $PSScriptRoot 'overlay.log'
$posPath = Join-Path $PSScriptRoot 'overlay-position.json'
$settingsPath = Join-Path $PSScriptRoot 'overlay-settings.json'

$mutex = New-Object System.Threading.Mutex($false, 'Local\TpvOverlayWidget')
if (-not $mutex.WaitOne(0)) {
    try {
        $ask = New-Object System.Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, $(if ($HudOnly) { 'Local\TpvOverlayHudOnly' } else { 'Local\TpvOverlayShowWidget' }))
        [void]$ask.Set(); $ask.Dispose()
    } catch { }
    exit 0
}
$askHudOnly = New-Object System.Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, 'Local\TpvOverlayHudOnly')
$askWidget = New-Object System.Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, 'Local\TpvOverlayShowWidget')
$tray = $null

try {
    # Normal priority: the widget's own work is small (well under one core), and below normal every click on it
    # waited behind the game's threads. Its heavy background work (30-day bests) runs on a lower-priority thread.
    [Diagnostics.Process]::GetCurrentProcess().PriorityClass = [Diagnostics.ProcessPriorityClass]::Normal
    . (Join-Path $PSScriptRoot 'brake-score.ps1')
    . (Join-Path $PSScriptRoot 'wbal.ps1')
    . (Join-Path $PSScriptRoot 'durability.ps1')
    . (Join-Path $PSScriptRoot 'race-data.ps1')
    . (Join-Path $PSScriptRoot 'tactics.ps1')
    . (Join-Path $PSScriptRoot 'ride-stats.ps1')
    . (Join-Path $PSScriptRoot 'corner-coach.ps1')
    $coachPath = Join-Path $PSScriptRoot 'coach-library.json'
    $coachEpoch = Get-Date
    $logDirectory = "$([Environment]::GetFolderPath('MyDocuments'))\TPVirtual\LogFiles"
    $gameRouteDirectory = "$env:USERPROFILE\AppData\LocalLow\indieVelo Ltd\TPVirtual\cdn\route"
    $learnedRouteDirectory = Join-Path $PSScriptRoot 'routes'
    # Event routes fetched from tpvirtualhub.com when the event opens. Nothing is kept: the temporary
    # folder is emptied at start and whenever the route changes.
    $eventRouteDirectory = Join-Path ([IO.Path]::GetTempPath()) 'TPVWidget-event-route'
    try { if (Test-Path -LiteralPath $eventRouteDirectory) { Remove-Item -LiteralPath $eventRouteDirectory -Recurse -Force -Confirm:$false -ErrorAction Stop } } catch { }
    $wProfile = Get-WPrimeProfile "$([Environment]::GetFolderPath('MyDocuments'))\TPVirtual\LogFiles"
    $ftpFromLogs = $FtpWatts -le 0
    if ($FtpWatts -le 0) {
        $FtpWatts = Get-ConfiguredFtp "$([Environment]::GetFolderPath('MyDocuments'))\TPVirtual\LogFiles"
        if (-not $FtpWatts) { $FtpWatts = 250 }
    }
    if (-not $MyRiderName) {
        $found = Get-OwnRiderName $logDirectory
        if ($found) { $MyRiderName = $found }
    }
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TpvNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll", EntryPoint="GetWindowLongPtrW")] public static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint="SetWindowLongPtrW")] public static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
}
'@

    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Widget TPVirtual" Width="440" Height="640"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
        FontFamily="Segoe UI" Foreground="#FFFFFF">
  <Window.Resources>
    <Style x:Key="Tile" TargetType="Border">
      <Setter Property="Background" Value="#A60A1440"/>
      <Setter Property="CornerRadius" Value="7"/>
      <Setter Property="Padding" Value="9,5,9,7"/>
      <Setter Property="Margin" Value="3,0"/>
    </Style>
    <Style x:Key="TileLabel" TargetType="TextBlock">
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Foreground" Value="#9DBBFF"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="TileValue" TargetType="TextBlock">
      <Setter Property="FontSize" Value="20"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>
    <Style x:Key="GapValue" TargetType="TextBlock">
      <Setter Property="FontSize" Value="20"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>
    <Style x:Key="BarValue" TargetType="TextBlock">
      <Setter Property="FontSize" Value="18"/>
      <Setter Property="FontWeight" Value="Bold"/>
    </Style>
    <Style x:Key="RowValue" TargetType="TextBlock">
      <Setter Property="FontSize" Value="16"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="TextAlignment" Value="Right"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>
    <Style x:Key="Track" TargetType="Border">
      <Setter Property="Height" Value="12"/>
      <Setter Property="CornerRadius" Value="6"/>
      <Setter Property="Background" Value="#3D4A6E"/>
      <Setter Property="ClipToBounds" Value="True"/>
    </Style>
    <LinearGradientBrush x:Key="BarBrush" StartPoint="0,0" EndPoint="1,0">
      <GradientStop Color="#EF8A52" Offset="0"/>
      <GradientStop Color="#E7C03F" Offset="0.42"/>
      <GradientStop Color="#DEE034" Offset="0.67"/>
      <GradientStop Color="#68DF31" Offset="1"/>
    </LinearGradientBrush>
  </Window.Resources>
  <Border x:Name="Panel" CornerRadius="10" BorderThickness="1.5" BorderBrush="#804F76F5">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#E0122A78" Offset="0"/>
        <GradientStop Color="#E00B1A52" Offset="0.55"/>
        <GradientStop Color="#E03A2358" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Grid>
      <Grid.RowDefinitions><RowDefinition Height="30"/><RowDefinition Height="*"/></Grid.RowDefinitions>
      <Border Background="#D91C3490" CornerRadius="8.5,8.5,0,0" Height="30" Padding="12,0">
        <TextBlock x:Name="RiderText" Text="Waiting for rider" FontSize="13" FontWeight="Bold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </Border>
      <Grid x:Name="BlockHost" Grid.Row="1" Margin="7,5,7,5">
        <Border x:Name="WbalSection" Style="{StaticResource Tile}" Margin="0,0,0,6">
          <StackPanel>
            <DockPanel x:Name="WbalHeader" Margin="0,0,0,4">
              <TextBlock x:Name="WbalText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
              <TextBlock Text="W'BAL" Style="{StaticResource TileLabel}"/>
              <TextBlock x:Name="WbalHint" Text="" FontSize="14" Foreground="#FFB27A" FontWeight="Bold" Margin="10,0,0,0" VerticalAlignment="Center"/>
            </DockPanel>
            <Border x:Name="WbalBar" Style="{StaticResource Track}">
              <Border x:Name="WbalFill" Background="#68DF31" CornerRadius="6" RenderTransformOrigin="0,0.5">
                <Border.RenderTransform><ScaleTransform ScaleX="0"/></Border.RenderTransform>
              </Border>
            </Border>
          </StackPanel>
        </Border>
          <Border x:Name="Power30Tile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="POWER 30S" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="Power30Text" Text="--" Style="{StaticResource TileValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="VamTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="VAM 30S" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="VamText" Text="--" Style="{StaticResource TileValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="IntensityTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="INTENSITY" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="IntensityText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="WkgTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="W/KG 30S" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="WkgText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="KjTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="WORK ABOVE FTP" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="KjText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="WbalMinTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="W'BAL MIN" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="WbalMinText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="WdropTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="W'BAL DROP" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="WdropText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="ViTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="VARIABILITY (VI)" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="ViText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="CoastTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="COASTING" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="CoastText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
        <Border x:Name="ZonesSection" Style="{StaticResource Tile}" Margin="0,0,0,6">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <TextBlock x:Name="ZonesText" DockPanel.Dock="Right" Text="--" FontSize="16" FontWeight="Bold"/>
              <TextBlock Text="TIME IN ZONES" Style="{StaticResource TileLabel}"/>
            </DockPanel>
            <Border Style="{StaticResource Track}">
              <Grid><Grid.ColumnDefinitions><ColumnDefinition x:Name="Zone1" Width="0*"/><ColumnDefinition x:Name="Zone2" Width="0*"/><ColumnDefinition x:Name="Zone3" Width="0*"/><ColumnDefinition x:Name="Zone4" Width="0*"/><ColumnDefinition x:Name="Zone5" Width="0*"/><ColumnDefinition x:Name="Zone6" Width="0*"/><ColumnDefinition x:Name="Zone7" Width="0*"/></Grid.ColumnDefinitions><Border Grid.Column="0" Background="#6B6F78"/><Border Grid.Column="1" Background="#2F6FD6"/><Border Grid.Column="2" Background="#3DA62E"/><Border Grid.Column="3" Background="#C8A400"/><Border Grid.Column="4" Background="#D0620F"/><Border Grid.Column="5" Background="#A81D16"/><Border Grid.Column="6" Background="#7B3FA0"/></Grid>
            </Border>
          </StackPanel>
        </Border>
          <Border x:Name="DraftTile" Style="{StaticResource Tile}">
            <StackPanel>
              <DockPanel Margin="0,0,0,4">
                <TextBlock x:Name="DraftText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
                <TextBlock Text="DRAFT" Style="{StaticResource TileLabel}"/>
              </DockPanel>
              <Border Style="{StaticResource Track}">
                <Border x:Name="DraftFill" Background="{StaticResource BarBrush}" CornerRadius="6" RenderTransformOrigin="0,0.5">
                  <Border.RenderTransform><ScaleTransform ScaleX="0"/></Border.RenderTransform>
                </Border>
              </Border>
            </StackPanel>
          </Border>
          <Border x:Name="BrakeTile" Style="{StaticResource Tile}">
            <StackPanel>
              <DockPanel Margin="0,0,0,4">
                <TextBlock x:Name="BrakeText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
                <TextBlock Text="BRAKE" Style="{StaticResource TileLabel}"/>
              </DockPanel>
              <Border Style="{StaticResource Track}">
                <Border x:Name="BrakeFill" Background="{StaticResource BarBrush}" CornerRadius="6" RenderTransformOrigin="0,0.5">
                  <Border.RenderTransform><ScaleTransform ScaleX="0"/></Border.RenderTransform>
                </Border>
              </Border>
            </StackPanel>
          </Border>
          <Border x:Name="AheadTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="AHEAD" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="AheadText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
          <Border x:Name="BehindTile" Style="{StaticResource Tile}">
            <StackPanel>
              <TextBlock Text="BEHIND" Style="{StaticResource TileLabel}"/>
              <Viewbox StretchDirection="DownOnly" HorizontalAlignment="Left"><TextBlock x:Name="BehindText" Text="--" Style="{StaticResource GapValue}"/></Viewbox>
            </StackPanel>
          </Border>
            <Border x:Name="SegmentBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid x:Name="SegmentRow" Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock x:Name="SegmentLabel" Text="LAP / CLIMB" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="SegmentText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="BestsBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid x:Name="BestsRow" Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="BEST EFFORTS" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="BestsText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="Best30Block" Style="{StaticResource Tile}" Padding="9,3"><Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="56"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid.RowDefinitions><RowDefinition Height="22"/><RowDefinition Height="28"/><RowDefinition Height="28"/><RowDefinition Height="28"/><RowDefinition Height="28"/><RowDefinition Height="28"/></Grid.RowDefinitions>
              <TextBlock Grid.ColumnSpan="2" Text="30-DAY BESTS" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <TextBlock x:Name="Best30Note" Grid.ColumnSpan="2" Text="" FontSize="11" Foreground="#9DBBFF" HorizontalAlignment="Right" VerticalAlignment="Center"/>
              <TextBlock Grid.Row="1" Text="5 S" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Grid x:Name="Best30Track1" Grid.Row="1" Grid.Column="1" Margin="0,3,0,3">
                <Border CornerRadius="5" Background="#1E2A5A"/>
                <Border x:Name="Best30Fill1" CornerRadius="5" HorizontalAlignment="Left" Width="0" Background="#2F5BD6"/>
                <Border x:Name="Best30Now1" Width="3" HorizontalAlignment="Left" Background="#FFFFFF" Opacity="0.9" Visibility="Collapsed"/>
                <TextBlock x:Name="Best30Ride1" Margin="7,0,0,0" FontSize="12.5" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                <TextBlock x:Name="Best30Ref1" Margin="0,0,7,0" FontSize="12.5" FontWeight="SemiBold" Foreground="#C5D3F5" VerticalAlignment="Center" HorizontalAlignment="Right"/>
                <TextBlock x:Name="Best30Text1" Visibility="Collapsed"/>
              </Grid>
              <TextBlock Grid.Row="2" Text="30 S" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Grid x:Name="Best30Track2" Grid.Row="2" Grid.Column="1" Margin="0,3,0,3">
                <Border CornerRadius="5" Background="#1E2A5A"/>
                <Border x:Name="Best30Fill2" CornerRadius="5" HorizontalAlignment="Left" Width="0" Background="#2F5BD6"/>
                <Border x:Name="Best30Now2" Width="3" HorizontalAlignment="Left" Background="#FFFFFF" Opacity="0.9" Visibility="Collapsed"/>
                <TextBlock x:Name="Best30Ride2" Margin="7,0,0,0" FontSize="12.5" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                <TextBlock x:Name="Best30Ref2" Margin="0,0,7,0" FontSize="12.5" FontWeight="SemiBold" Foreground="#C5D3F5" VerticalAlignment="Center" HorizontalAlignment="Right"/>
                <TextBlock x:Name="Best30Text2" Visibility="Collapsed"/>
              </Grid>
              <TextBlock Grid.Row="3" Text="1 MIN" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Grid x:Name="Best30Track3" Grid.Row="3" Grid.Column="1" Margin="0,3,0,3">
                <Border CornerRadius="5" Background="#1E2A5A"/>
                <Border x:Name="Best30Fill3" CornerRadius="5" HorizontalAlignment="Left" Width="0" Background="#2F5BD6"/>
                <Border x:Name="Best30Now3" Width="3" HorizontalAlignment="Left" Background="#FFFFFF" Opacity="0.9" Visibility="Collapsed"/>
                <TextBlock x:Name="Best30Ride3" Margin="7,0,0,0" FontSize="12.5" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                <TextBlock x:Name="Best30Ref3" Margin="0,0,7,0" FontSize="12.5" FontWeight="SemiBold" Foreground="#C5D3F5" VerticalAlignment="Center" HorizontalAlignment="Right"/>
                <TextBlock x:Name="Best30Text3" Visibility="Collapsed"/>
              </Grid>
              <TextBlock Grid.Row="4" Text="5 MIN" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Grid x:Name="Best30Track4" Grid.Row="4" Grid.Column="1" Margin="0,3,0,3">
                <Border CornerRadius="5" Background="#1E2A5A"/>
                <Border x:Name="Best30Fill4" CornerRadius="5" HorizontalAlignment="Left" Width="0" Background="#2F5BD6"/>
                <Border x:Name="Best30Now4" Width="3" HorizontalAlignment="Left" Background="#FFFFFF" Opacity="0.9" Visibility="Collapsed"/>
                <TextBlock x:Name="Best30Ride4" Margin="7,0,0,0" FontSize="12.5" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                <TextBlock x:Name="Best30Ref4" Margin="0,0,7,0" FontSize="12.5" FontWeight="SemiBold" Foreground="#C5D3F5" VerticalAlignment="Center" HorizontalAlignment="Right"/>
                <TextBlock x:Name="Best30Text4" Visibility="Collapsed"/>
              </Grid>
              <TextBlock Grid.Row="5" Text="20 MIN" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Grid x:Name="Best30Track5" Grid.Row="5" Grid.Column="1" Margin="0,3,0,3">
                <Border CornerRadius="5" Background="#1E2A5A"/>
                <Border x:Name="Best30Fill5" CornerRadius="5" HorizontalAlignment="Left" Width="0" Background="#2F5BD6"/>
                <Border x:Name="Best30Now5" Width="3" HorizontalAlignment="Left" Background="#FFFFFF" Opacity="0.9" Visibility="Collapsed"/>
                <TextBlock x:Name="Best30Ride5" Margin="7,0,0,0" FontSize="12.5" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                <TextBlock x:Name="Best30Ref5" Margin="0,0,7,0" FontSize="12.5" FontWeight="SemiBold" Foreground="#C5D3F5" VerticalAlignment="Center" HorizontalAlignment="Right"/>
                <TextBlock x:Name="Best30Text5" Visibility="Collapsed"/>
              </Grid>
            </Grid></Border>
            <Border x:Name="ClimbBlock" Style="{StaticResource Tile}" Padding="9,3"><StackPanel><Grid x:Name="ClimbRow" Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="NEXT CLIMB" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="ClimbText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid>
            <Image x:Name="ClimbProfile" Height="40" Stretch="Fill" Margin="0,1,0,4" Visibility="Collapsed"/></StackPanel></Border>
            <Border x:Name="KeyBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid x:Name="KeyRow" Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock x:Name="KeyLabel" Text="FINISH" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="KeyText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="CoachBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid x:Name="CoachRow" Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="CORNER" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="CoachText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="MissedBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid x:Name="MissedRow" Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="MISSED" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="MissedText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="AttackBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="ATTACK" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="AttackText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="GroupsBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid.RowDefinitions><RowDefinition Height="28"/><RowDefinition Height="19"/><RowDefinition Height="28"/><RowDefinition Height="19"/></Grid.RowDefinitions>
              <TextBlock Text="GROUP AHEAD" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Viewbox Grid.Row="0" Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="GroupAheadText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
              <Viewbox Grid.Row="1" Grid.ColumnSpan="2" StretchDirection="DownOnly" HorizontalAlignment="Right" VerticalAlignment="Top" Height="17"><TextBlock x:Name="GroupAheadDetail" Text="" FontSize="13" FontWeight="SemiBold"/></Viewbox>
              <TextBlock Grid.Row="2" Text="GROUP BEHIND" Style="{StaticResource TileLabel}" VerticalAlignment="Center"/>
              <Viewbox Grid.Row="2" Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="GroupBehindText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
              <Viewbox Grid.Row="3" Grid.ColumnSpan="2" StretchDirection="DownOnly" HorizontalAlignment="Right" VerticalAlignment="Top" Height="17"><TextBlock x:Name="GroupBehindDetail" Text="" FontSize="13" FontWeight="SemiBold"/></Viewbox>
            </Grid></Border>
            <Border x:Name="PullBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="AT THE FRONT" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="PullText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="TeamBlock" Style="{StaticResource Tile}" Padding="9,3"><Grid Height="28">
              <Grid.ColumnDefinitions><ColumnDefinition Width="96"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="TEAM" Style="{StaticResource TileLabel}"/>
              <Viewbox Grid.Column="1" StretchDirection="DownOnly" HorizontalAlignment="Right"><TextBlock x:Name="TeamText" Text="--" Style="{StaticResource RowValue}"/></Viewbox>
            </Grid></Border>
            <Border x:Name="MusicBlock" Style="{StaticResource Tile}" Padding="9,3">
              <Border.Resources>
                <Style x:Key="MusicButton" TargetType="Button">
                  <Setter Property="Foreground" Value="#FFFFFF"/>
                  <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
                  <Setter Property="FontSize" Value="13"/>
                  <Setter Property="Width" Value="32"/>
                  <Setter Property="Height" Value="24"/>
                  <Setter Property="Margin" Value="4,0,0,0"/>
                  <Setter Property="Focusable" Value="False"/>
                  <Setter Property="Template">
                    <Setter.Value>
                      <ControlTemplate TargetType="Button">
                        <Border x:Name="Face" Background="#334F76F5" BorderBrush="#664F76F5" BorderThickness="1" CornerRadius="5">
                          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Face" Property="Background" Value="#884F76F5"/></Trigger>
                          <Trigger Property="IsPressed" Value="True"><Setter TargetName="Face" Property="Background" Value="#CC4F76F5"/></Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Setter.Value>
                  </Setter>
                </Style>
              </Border.Resources>
              <Grid x:Name="MusicRow" Height="28">
                <Grid.ColumnDefinitions><ColumnDefinition Width="58"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <TextBlock Text="MUSIC" Style="{StaticResource TileLabel}"/>
                <TextBlock x:Name="MusicText" Grid.Column="1" Text="--" Style="{StaticResource RowValue}" FontSize="14" TextAlignment="Left" Margin="0,0,4,0"/>
                <StackPanel x:Name="MusicButtons" Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                  <Button x:Name="MusicPrev" AutomationProperties.Name="Previous track" ToolTip="Previous (Ctrl+Alt+F1)" Content="&#xE892;" Style="{StaticResource MusicButton}"/>
                  <Button x:Name="MusicPlay" AutomationProperties.Name="Play or pause" ToolTip="Play / pause (Ctrl+Alt+F2)" Content="&#xE768;" Style="{StaticResource MusicButton}"/>
                  <Button x:Name="MusicNext" AutomationProperties.Name="Next track" ToolTip="Next (Ctrl+Alt+F3)" Content="&#xE893;" Style="{StaticResource MusicButton}"/>
                </StackPanel>
              </Grid>
            </Border>
        <Border x:Name="ScoreSection" Style="{StaticResource Tile}" Margin="0">
          <StackPanel>
            <DockPanel>
              <TextBlock x:Name="ScoreText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
              <TextBlock Text="BRAKING SCORE" Style="{StaticResource TileLabel}"/>
            </DockPanel>
            <TextBlock x:Name="ScoreDetail" Text="No braking" FontSize="13" Foreground="#C5D3F5" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Border>
        <Border x:Name="WbalGaugeBlock" Tag="fill" Style="{StaticResource Tile}"><Border x:Name="WbalGaugeHost"/></Border>
        <Border x:Name="PowerDialBlock" Tag="fill" Style="{StaticResource Tile}"><Border x:Name="PowerDialHost"/></Border>
        <Border x:Name="DraftDialBlock" Tag="fill" Style="{StaticResource Tile}"><Border x:Name="DraftDialHost"/></Border>
        <Border x:Name="WindDialBlock" Tag="fill" Style="{StaticResource Tile}"><Border x:Name="WindDialHost"/></Border>
        <Border x:Name="WbalChartBlock" Tag="fill" Style="{StaticResource Tile}">
          <Grid>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
            <DockPanel Margin="0,0,0,4">
              <TextBlock x:Name="WbalChartText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
              <TextBlock Text="W'BAL  RACE" TextTrimming="CharacterEllipsis" Style="{StaticResource TileLabel}"/>
            </DockPanel>
            <Border x:Name="WbalChartHost" Grid.Row="1" MinHeight="92"/>
          </Grid>
        </Border>
        <Border x:Name="PowerChartBlock" Tag="fill" Style="{StaticResource Tile}">
          <Grid>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
            <DockPanel Margin="0,0,0,4">
              <TextBlock x:Name="PowerChartText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
              <TextBlock Text="POWER  5 MIN" TextTrimming="CharacterEllipsis" Style="{StaticResource TileLabel}"/>
            </DockPanel>
            <Border x:Name="PowerChartHost" Grid.Row="1" MinHeight="92"/>
          </Grid>
        </Border>
        <Border x:Name="RouteChartBlock" Tag="fill" Style="{StaticResource Tile}">
          <Grid>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
            <DockPanel Margin="0,0,0,4">
              <TextBlock x:Name="RouteChartText" DockPanel.Dock="Right" Text="--" Style="{StaticResource BarValue}"/>
              <TextBlock x:Name="RouteChartTitle" Text="ROUTE  5000 M" TextTrimming="CharacterEllipsis" Style="{StaticResource TileLabel}"/>
            </DockPanel>
            <Border x:Name="RouteChartHost" Grid.Row="1" MinHeight="92"/>
          </Grid>
        </Border>
      </Grid>
    </Grid>
  </Border>
</Window>
'@

    # A message loop instead of ShowDialog: hiding a modal window would end it,
    # and a modal window would disable the menu button.
    $app = New-Object Windows.Application
    $app.ShutdownMode = 'OnExplicitShutdown'
    $window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $ui = @{}
    foreach ($n in 'Panel','WbalChartBlock','PowerChartBlock','RouteChartBlock','WbalChartText','PowerChartText','RouteChartText','RouteChartTitle','WbalChartHost','PowerChartHost','RouteChartHost','BlockHost','SegmentBlock','BestsBlock','ClimbBlock','KeyBlock','CoachBlock','MissedBlock','RiderText','BrakeText','BrakeFill','DraftText','DraftFill','ScoreText','ScoreDetail','WbalText','WbalHint','WbalFill','AheadText','BehindText','ClimbText','KeyLabel','KeyText','WbalSection','ScoreSection','IntensityTile','WkgTile','KjTile','WbalMinTile','IntensityText','WkgText','KjText','WbalMinText','WdropTile','WdropText','WbalGaugeBlock','WbalGaugeHost','PowerDialBlock','PowerDialHost','DraftDialBlock','DraftDialHost','WindDialBlock','WindDialHost','SegmentRow','SegmentLabel','SegmentText','BestsRow','BestsText','Best30Block','Best30Note','Best30Text1','Best30Text2','Best30Text3','Best30Text4','Best30Text5','Best30Track1','Best30Fill1','Best30Now1','Best30Ride1','Best30Ref1','Best30Track2','Best30Fill2','Best30Now2','Best30Ride2','Best30Ref2','Best30Track3','Best30Fill3','Best30Now3','Best30Ride3','Best30Ref3','Best30Track4','Best30Fill4','Best30Now4','Best30Ride4','Best30Ref4','Best30Track5','Best30Fill5','Best30Now5','Best30Ride5','Best30Ref5','ViTile','CoastTile','ViText','CoastText','ZonesSection','ZonesText','Zone1','Zone2','Zone3','Zone4','Zone5','Zone6','Zone7','Power30Tile','VamTile','DraftTile','BrakeTile','AheadTile','BehindTile','Power30Text','VamText','ClimbRow','KeyRow','CoachRow','MissedRow','CoachText','MissedText','AttackBlock','AttackText','GroupsBlock','GroupAheadText','GroupBehindText','GroupAheadDetail','GroupBehindDetail','PullBlock','PullText','TeamBlock','TeamText','MusicBlock','MusicText','MusicButtons','MusicPrev','MusicPlay','MusicNext','ClimbProfile') { $ui[$n] = $window.FindName($n) }
    $brakeScale = $ui.BrakeFill.RenderTransform
    $draftScale = $ui.DraftFill.RenderTransform
    $wbalScale = $ui.WbalFill.RenderTransform

    # Compiled so that per-frame work never runs through the PowerShell interpreter.
    Add-Type -ReferencedAssemblies ([Windows.Media.ScaleTransform].Assembly.Location), ([Windows.Threading.Dispatcher].Assembly.Location), 'System.Xaml' @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Windows.Media;
using System.Windows.Threading;
public sealed class TpvGauge {
    static readonly List<TpvGauge> All = new List<TpvGauge>();
    static readonly Stopwatch Clock = new Stopwatch();
    // A fixed 30 fps instead of following the display, to leave the CPU and GPU to the game.
    static readonly DispatcherTimer Frames = CreateFrames();
    static bool running;
    static DispatcherTimer CreateFrames() {
        DispatcherTimer timer = new DispatcherTimer(DispatcherPriority.Normal);
        timer.Interval = TimeSpan.FromMilliseconds(33);
        timer.Tick += OnFrame;
        return timer;
    }
    readonly ScaleTransform transform;
    readonly double smoothTime;
    double value, velocity, target;
    public bool InstantRise { get; set; }
    public TpvGauge(ScaleTransform transform, double smoothTime) {
        this.transform = transform;
        this.smoothTime = smoothTime;
        All.Add(this);
    }
    public void SetTarget(double next) {
        target = Math.Max(0, Math.Min(1, next));
        if (InstantRise && target > value) {
            value = target;
            velocity = 0;
            transform.ScaleX = value;
            return;
        }
        if (!running && Math.Abs(target - value) > 0.0005) {
            running = true;
            Clock.Restart();
            Frames.Start();
        }
    }
    // Critically damped spring: speed stays continuous when a new value arrives mid-motion.
    bool Step(double dt) {
        double omega = 2 / smoothTime, x = omega * dt;
        double decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x);
        double change = value - target, temp = (velocity + omega * change) * dt;
        velocity = (velocity - omega * temp) * decay;
        value = target + (change + temp) * decay;
        bool settled = Math.Abs(value - target) < 0.0005 && Math.Abs(velocity) < 0.002;
        if (settled) { value = target; velocity = 0; }
        transform.ScaleX = Math.Max(0, Math.Min(1, value));
        return settled;
    }
    static void OnFrame(object sender, EventArgs e) {
        double dt = Math.Min(0.1, Clock.Elapsed.TotalSeconds);
        Clock.Restart();
        if (dt <= 0) return;
        bool settled = true;
        foreach (TpvGauge gauge in All) settled &= gauge.Step(dt);
        if (settled) {
            // No work at all while nothing moves.
            Frames.Stop();
            running = false;
        }
    }
}
'@
    . (Join-Path $PSScriptRoot 'block-panel.ps1')
    $blocks = New-Object TpvBlockPanel
    . (Join-Path $PSScriptRoot 'trend-chart.ps1')
    . (Join-Path $PSScriptRoot 'road-memory.ps1')
    . (Join-Path $PSScriptRoot 'route-locator.ps1')
    . (Join-Path $PSScriptRoot 'wbal-gauge.ps1')
    . (Join-Path $PSScriptRoot 'dial-gauges.ps1')
    . (Join-Path $PSScriptRoot 'phone-server.ps1')
    . (Join-Path $PSScriptRoot 'power-bests.ps1')
    . (Join-Path $PSScriptRoot 'highlight.ps1')
    . (Join-Path $PSScriptRoot 'hud.ps1')
    $hudCount = [TpvHud]::Modules
    # The game HUD is still being worked on: only offered when hud-on.txt sits next to the program (not in the shared package).
    $hudFeature = (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'hud-on.txt')) -or $HudOnly
    $powerDial = New-Object TpvPowerDial
    $draftDial = New-Object TpvDraftBrakeDial
    $windDial = New-Object TpvWindDial
    $wbalDial = New-Object TpvWbalGauge
    # What the widget hands to the game HUD: plain values only ($hudData), published by Send-HudFrame.
    $hudLink = New-Object TpvHudLink
    $hudData = $hudLink.Data
    # The HUD itself: its own thread, window and drawing; the gauges it shows (modules 11 to 14) are its own copies,
    # fed through $hudLink.Dial while the HUD is on.
    $hudHost = [TpvHudHost]::new($hudLink, [type[]]@([TpvWbalGauge], [TpvPowerDial], [TpvDraftBrakeDial], [TpvWindDial]))
    $roads = New-Object TpvRoadMemory
    $roadPath = Join-Path $PSScriptRoot 'road-memory.csv'
    [void]$roads.Load($roadPath)
    $wbalChart = [TpvTrendChart]::new(1200, $false, $true)
    $powerChart = [TpvTrendChart]::new(300, $true)
    $routeChart = New-Object TpvRouteChart
    $ui.WbalChartHost.Child = $wbalChart
    $ui.PowerChartHost.Child = $powerChart
    $ui.RouteChartHost.Child = $routeChart
    $ui.WbalGaugeHost.Child = $wbalDial
    $ui.PowerDialHost.Child = $powerDial
    $ui.DraftDialHost.Child = $draftDial
    $ui.WindDialHost.Child = $windDial
    # Key, element, width in columns. The list order is the default layout.
    $blockItems = @(
        @('wbalgauge', 'WbalGaugeBlock', 2), @('powerdial', 'PowerDialBlock', 2), @('draftdial', 'DraftDialBlock', 2), @('winddial', 'WindDialBlock', 2), @('wbal', 'WbalSection', 2), @('power30', 'Power30Tile', 1), @('vam', 'VamTile', 1),
        @('intensity', 'IntensityTile', 1), @('wkg', 'WkgTile', 1), @('kjftp', 'KjTile', 1), @('wbalmin', 'WbalMinTile', 1), @('wdrop', 'WdropTile', 1),
        @('vi', 'ViTile', 1), @('coast', 'CoastTile', 1), @('zones', 'ZonesSection', 2),
        @('draft', 'DraftTile', 1), @('brake', 'BrakeTile', 1), @('ahead', 'AheadTile', 1), @('behind', 'BehindTile', 1),
        @('segment', 'SegmentBlock', 2), @('bests', 'BestsBlock', 2), @('best30', 'Best30Block', 2), @('climb', 'ClimbBlock', 2), @('key', 'KeyBlock', 2),
        @('coach', 'CoachBlock', 2), @('missed', 'MissedBlock', 2), @('score', 'ScoreSection', 2),
        @('wbalchart', 'WbalChartBlock', 2), @('powerchart', 'PowerChartBlock', 2), @('routechart', 'RouteChartBlock', 2),
        @('attack', 'AttackBlock', 2), @('groups', 'GroupsBlock', 2), @('pull', 'PullBlock', 2), @('team', 'TeamBlock', 2),
        @('music', 'MusicBlock', 2)
    )
    $defaultOrder = [string[]]@($blockItems | ForEach-Object { $_[0] })
    $ui.BlockHost.Children.Clear()
    foreach ($item in $blockItems) { $blocks.AddBlock($item[0], $ui[$item[1]], $item[2]) }
    [void]$ui.BlockHost.Children.Add($blocks)

    # Braking appears at once and fades briefly; draft follows the game directly; W'bal can glide.
    $brakeGauge = [TpvGauge]::new($brakeScale, 0.09)
    $brakeGauge.InstantRise = $true
    $draftGauge = [TpvGauge]::new($draftScale, 0.02)
    $wbalGauge = [TpvGauge]::new($wbalScale, 0.30)
    $wbalGreen = [Windows.Media.BrushConverter]::new().ConvertFromString('#68DF31')
    $wbalYellow = [Windows.Media.BrushConverter]::new().ConvertFromString('#E7C03F')
    $wbalOrange = [Windows.Media.BrushConverter]::new().ConvertFromString('#EF8A52')
    $moveBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFFFFF')
    $panelBorder = $ui.Panel.BorderBrush
    $st = @{ hwnd=[IntPtr]::Zero; move=$false; target=0.0; draftTarget=0.0; score=(New-BrakeScore); wbal=$(if ($wProfile) { New-WBal $wProfile.wPrime } else { $null }); wbalTarget=0.0; ftpRider=$null; ftpTss=$null; ftpEstimate=$null; limit=($FtpWatts * $FtpPercent / 100); gapAhead=(New-GapTrend); gapBehind=(New-GapTrend); routeName=$null; routeChecked=[datetime]::MinValue; profile=$null; profileSaved=(Get-Date); lastFocus=$null; power5=(New-PowerWindow 5); power30=(New-PowerWindow 30); vam=(New-VamWindow 30); ride=(New-RideStats); coach=(New-CoachState $FtpWatts); coachSaved=(Get-Date); alertHwnd=[IntPtr]::Zero; alertText=''; display=@{}; preset=$null; hidden=$false; scale=1.0; partCount=1; zonesAt=[datetime]::MinValue; roadVersion=-1; dataState=''; focusStamp=[int64]0; gameHwnd=[IntPtr]::Zero; gameChecked=[datetime]::MinValue; editSeen=(Get-Date); escDown=$false; confirm=$null; errorCount=0; chartRider=$null; chartTime=$null; routeKey=$null; chartsAdded=$false; dpi=1.0; edit=$null; keepMenu=$false; drag=$null; handleHwnd=[IntPtr]::Zero; menuHwnd=[IntPtr]::Zero; tick=0; keys=@{} }
    $inv = [Globalization.CultureInfo]::InvariantCulture

    # One failing event is logged and the widget keeps running.
    $app.add_DispatcherUnhandledException({
        $args[1].Handled = $true
        if ($st.errorCount -ge 20) { return }
        $st.errorCount++
        # Where it happened: the script line when PowerShell knows it.
        $where = ''
        try { $x = $args[1].Exception; while ($x -and -not $x.ErrorRecord -and $x.InnerException) { $x = $x.InnerException }; if ($x.ErrorRecord) { $ii = $x.ErrorRecord.InvocationInfo; $where = " | line $($ii.ScriptLineNumber): $(([string]$ii.Line).Trim())" } } catch { }
        try { "recovered error $(Get-Date -Format s): $($args[1].Exception.Message)$where" | Out-File -LiteralPath $logPath -Append -Encoding utf8 } catch { }
    })

    function Write-FileSafely([string]$Path, [string]$Text) {
        # The previous version stays as .bak, and a crash cannot leave a half-written file.
        $temp = "$Path.tmp"
        [IO.File]::WriteAllText($temp, $Text)
        if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($temp, $Path, "$Path.bak") } else { [IO.File]::Move($temp, $Path) }
    }

    function Read-JsonSafely([string]$Path) {
        foreach ($candidate in $Path, "$Path.bak") {
            if (-not (Test-Path -LiteralPath $candidate)) { continue }
            try {
                $value = [IO.File]::ReadAllText($candidate) | ConvertFrom-Json
                if ($null -ne $value) { return $value }
            } catch { }
        }
        return $null
    }

    Read-CoachLibrary $st.coach $coachPath
    $st.coach.mass = Get-CoachRiderMass $logDirectory
    $coachDefaultBrush = $ui.CoachText.Foreground
    $alertFastBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#EF8A52')
    $alertHardBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#FF3B30')

    function Set-ClickThrough([bool]$enabled, [IntPtr]$Hwnd = $st.hwnd) {
        $WS_EX_TRANSPARENT = 0x20; $WS_EX_TOOLWINDOW = 0x80; $WS_EX_LAYERED = 0x80000; $WS_EX_NOACTIVATE = 0x8000000
        $style = $WS_EX_TOOLWINDOW -bor $WS_EX_LAYERED -bor $WS_EX_NOACTIVATE -bor [int64][TpvNative]::GetWindowLongPtr($Hwnd, -20)
        if ($enabled) { $style = $style -bor $WS_EX_TRANSPARENT } else { $style = $style -band (-bnot [int64]$WS_EX_TRANSPARENT) }
        [void][TpvNative]::SetWindowLongPtr($Hwnd, -20, [IntPtr]$style)
    }

    function Get-StartPosition {
        $p = Read-JsonSafely $posPath
        if ($p -and $null -ne $p.x -and $null -ne $p.y) { return @([int]$p.x, [int]$p.y) }
        $game = Get-Process | Where-Object { $_.ProcessName -match 'TPVirtual|TrainingPeaks' -and $_.ProcessName -notmatch 'Launcher' -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if ($game) {
            $r = New-Object TpvNative+RECT
            if ([TpvNative]::GetWindowRect($game.MainWindowHandle, [ref]$r)) {
                return @([int](($r.Left + $r.Right) / 2 - 220), [int]($r.Bottom - 420))
            }
        }
        return @(100, 100)
    }

    function Test-Hotkey([int]$vk) {
        $down = (([TpvNative]::GetAsyncKeyState(0x11) -band 0x8000) -ne 0) -and (([TpvNative]::GetAsyncKeyState(0x12) -band 0x8000) -ne 0) -and (([TpvNative]::GetAsyncKeyState($vk) -band 0x8000) -ne 0)
        $was = [bool]$st.keys[$vk]
        $st.keys[$vk] = $down
        return ($down -and -not $was)
    }

    # The event the game is showing, as long as it keeps writing its file.
    function Get-LiveEvent {
        try {
            $path = Join-Path (Split-Path -Parent $FocusFile) 'event.json'
            $info = New-Object IO.FileInfo $path
            if (-not $info.Exists -or ([datetime]::UtcNow - $info.LastWriteTimeUtc).TotalSeconds -gt 20) { return $null }
            $parsed = (Read-SharedText $path) | ConvertFrom-Json
            $entry = @($parsed)[0]
            if (-not $entry -or -not $entry.route) { return $null }
            return @{ name = [string]$entry.name; route = [string]$entry.route; distance = [double]$entry.distance }
        } catch { return $null }
    }

    function Clear-EventRoute {
        try { Get-ChildItem -LiteralPath $eventRouteDirectory -File -ErrorAction Stop | Remove-Item -Force -Confirm:$false -ErrorAction Stop } catch { }
        $st.routeIndex = $null
    }

    # In its own hidden process: the widget never waits for the network.
    function Start-RouteFetch($LiveEvent, [string]$Route) {
        try {
            New-Item -ItemType Directory -Force $eventRouteDirectory | Out-Null
            $request = Join-Path $eventRouteDirectory 'request.json'
            $json = @{ eventName = $LiveEvent.name; routeName = $Route; ids = @(Get-LoggedEventIds $logDirectory); outDirectory = $eventRouteDirectory } | ConvertTo-Json
            [IO.File]::WriteAllText($request, $json)
            $fetcher = Join-Path $PSScriptRoot 'route-fetch.ps1'
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$fetcher`"", '-RequestFile', "`"$request`""
        } catch { }
    }

    function Update-RouteProfile {
        $now = Get-Date
        if (($now - $st.routeChecked).TotalSeconds -lt 5) { return }
        $st.routeChecked = $now
        # The event names its route from the start; the game log is only readable outside a session.
        $liveEvent = Get-LiveEvent
        $route = $(if ($RouteOverride) { $RouteOverride } elseif ($liveEvent) { $liveEvent.route } else { Get-ActiveRoute $logDirectory })
        if ($route -ne $st.routeName) {
            Save-RouteProfile $st.profile $learnedRouteDirectory
            $st.routeName = $route
            $st.profile = $null
            $st.routeFetchCount = 0
            $st.routeFetchAt = $null
            Clear-EventRoute
            Reset-Tactics $st.tactics
        }
        if (-not $route -or $route -match '(?i)^free ride$') { return }
        # A route file is final; a learned profile only waits for one.
        if ($st.profile -and $st.profile.source -eq 'game') { return }
        $routeFile = Find-GameRouteFile $gameRouteDirectory $route
        if (-not $routeFile) { $routeFile = Find-CachedRoute $eventRouteDirectory $route }
        if ($routeFile) {
            $game = $null
            try { $game = Import-GameRoute $routeFile $route } catch { }
            if ($game) {
                Save-RouteProfile $st.profile $learnedRouteDirectory
                $st.profile = Expand-RouteLaps $game $(if ($liveEvent) { $liveEvent.distance } else { 0 })
                $st.routeKey = $null
                $st.routeIndex = $null
                return
            }
        }
        if (-not $st.profile) { $st.profile = Read-LearnedRoute $learnedRouteDirectory $route }
        # Tried again every minute, five times at most, while the event is open.
        if ($liveEvent -and [int]$st.routeFetchCount -lt 5 -and ($null -eq $st.routeFetchAt -or ((Get-Date) - $st.routeFetchAt).TotalSeconds -ge 60)) {
            $st.routeFetchCount = [int]$st.routeFetchCount + 1
            $st.routeFetchAt = Get-Date
            Start-RouteFetch $liveEvent $route
        }
    }

    function Set-AlertText([string]$Text) {
        if ($st.move) { return }
        if ($st.hidden -or -not $st.display['alerts']) { $Text = '' }
        if ($Text -eq $st.alertText -or $st.alertHwnd -eq [IntPtr]::Zero) { return }
        $st.alertText = $Text
        if (-not $Text) { $alertLabel.Text = ''; $alertReason.Text = ''; if ($hudHost) { $hudData.AlertText = ''; $hudData.AlertSub = ''; Send-HudFrame }; return }
        $joke = $Text
        if ($st.display['jokes'] -and $alertJokes.ContainsKey($Text)) {
            $choices = @($alertJokes[$Text] | Where-Object { $_ -ne $st.lastJoke })
            if ($choices.Count) { $joke = $choices[(Get-Random -Maximum $choices.Count)] }
        }
        $st.lastJoke = $joke
        $alertLabel.Text = $joke
        $alertReason.Text = $(if ($joke -ne $Text) { $Text } else { '' })
        $brush = $(if ($Text -eq 'TOO FAST') { $alertFastBrush } else { $alertHardBrush })
        $alertLabel.Foreground = $brush
        $alertReason.Foreground = $brush
        if ($st.hudOn -and $st.hudShow[10] -and $hudHost.Visible) {
            $hudData.AlertText = $joke; $hudData.AlertSub = $alertReason.Text; $hudData.AlertFast = ($Text -eq 'TOO FAST'); Send-HudFrame
            $alertLabel.Text = ''; $alertReason.Text = ''
            return
        }
        if ($hudHost) { $hudData.AlertText = ''; $hudData.AlertSub = '' }
        if ($st.hudOnly) { $alertLabel.Text = ''; $alertReason.Text = ''; return }
        Set-AlertFontSizes ($joke -ne $Text)
        Set-AlertPlacement
    }

    function Set-AlertFontSizes([bool]$WithReason) {
        $alertLabel.FontSize = $(if ($WithReason) { 56 } else { 64 }) * [double]$st.alertScale
        $alertReason.FontSize = 24 * [double]$st.alertScale
    }

    # The chosen spot is kept relative to the game window, so it follows the game when it moves.
    [xml]$partyXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Widget record" AutomationProperties.Name="Widget record" Width="900" Height="480"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" FontFamily="Segoe UI">
  <Grid x:Name="PartyGrid">
    <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" Margin="0,0,0,40">
      <StackPanel.Effect><DropShadowEffect Color="#000000" BlurRadius="16" ShadowDepth="0" Opacity="1"/></StackPanel.Effect>
      <TextBlock Text="NEW 30-DAY BEST" FontSize="50" FontWeight="Black" Foreground="#FFD54A" HorizontalAlignment="Center"/>
      <TextBlock x:Name="PartyLines" Text="" FontSize="36" FontWeight="Bold" Foreground="#FFFFFF" HorizontalAlignment="Center" TextAlignment="Center"/>
    </StackPanel>
  </Grid>
</Window>
'@
    $party = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $partyXaml))
    $partyLines = $party.FindName('PartyLines')
    $confetti = New-Object TpvConfetti
    [void]$party.FindName('PartyGrid').Children.Insert(0, $confetti)
    $st.partyHwnd = [IntPtr]::Zero
    $party.add_SourceInitialized({
        $st.partyHwnd = (New-Object Windows.Interop.WindowInteropHelper($party)).Handle
        $style = 0x20 -bor 0x80 -bor 0x80000 -bor 0x8000000 -bor [int64][TpvNative]::GetWindowLongPtr($st.partyHwnd, -20)
        [void][TpvNative]::SetWindowLongPtr($st.partyHwnd, -20, [IntPtr]$style)
    })

    function Set-AlertPlacement {
        if ($st.alertHwnd -eq [IntPtr]::Zero) { return }
        $alert.UpdateLayout()
        $area = Get-PlacementArea
        $r = Get-WindowBounds $st.alertHwnd
        $width = $r.Right - $r.Left
        $height = $r.Bottom - $r.Top
        $x = [int]($area.Left + [double]$st.alertX * $area.Width - $width / 2)
        $y = [int]($area.Top + [double]$st.alertY * $area.Height - $height / 2)
        # Only kept fully on its screen: near the edge of the game window, or outside it, is allowed.
        $screen = [Windows.Forms.Screen]::FromPoint((New-Object Drawing.Point ([int]($x + $width / 2)), ([int]($y + $height / 2)))).WorkingArea
        $x = [math]::Max($screen.Left, [math]::Min($x, $screen.Right - $width))
        $y = [math]::Max($screen.Top, [math]::Min($y, $screen.Bottom - $height))
        [void][TpvNative]::SetWindowPos($st.alertHwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011)
    }

    function Save-AlertPlacement {
        $area = Get-PlacementArea
        $r = Get-WindowBounds $st.alertHwnd
        if ($area.Width -le 0 -or $area.Height -le 0) { return }
        $st.alertX = [math]::Max(-1.0, [math]::Min(2.0, (($r.Left + $r.Right) / 2 - $area.Left) / $area.Width))
        $st.alertY = [math]::Max(-1.0, [math]::Min(2.0, (($r.Top + $r.Bottom) / 2 - $area.Top) / $area.Height))
        Save-WidgetSettings
    }

    function Set-AlertScale([double]$Scale) {
        $st.alertScale = [math]::Round([math]::Max(0.4, [math]::Min(3.0, $Scale)), 1)
        $bannerLabel.Text = "$([int](100 * $st.alertScale)) %"
        if ($alertLabel.Text) {
            # The size changes around the spot where the banner is now.
            $area = Get-PlacementArea
            $r = Get-WindowBounds $st.alertHwnd
            if ($area.Width -gt 0 -and $area.Height -gt 0) {
                $st.alertX = (($r.Left + $r.Right) / 2 - $area.Left) / $area.Width
                $st.alertY = (($r.Top + $r.Bottom) / 2 - $area.Top) / $area.Height
            }
            Set-AlertFontSizes ([bool]$alertReason.Text)
            Set-AlertPlacement
        }
    }

    # In Edit layout a sample banner can be dragged and resized with the mouse wheel.
    function Show-AlertPreview([bool]$On) {
        if ($st.alertHwnd -eq [IntPtr]::Zero) { return }
        if ($On) {
            $alertLabel.Text = 'BRAKES ARE ALLOWED'
            $alertReason.Text = 'TOO HARD  |  drag to move'
            $alertSizeButtons.Visibility = 'Visible'
            $alertLabel.Foreground = $alertHardBrush
            $alertReason.Foreground = $alertHardBrush
            $alertFrame.Background = $alertEditBackground
            $alertFrame.BorderBrush = $moveBrush
            Set-ClickThrough $false $st.alertHwnd
            Set-AlertFontSizes $true
            Set-AlertPlacement
            $st.alertText = '#preview'
        } else {
            $alertFrame.Background = [Windows.Media.Brushes]::Transparent
            $alertSizeButtons.Visibility = 'Collapsed'
            $alertFrame.BorderBrush = [Windows.Media.Brushes]::Transparent
            Set-ClickThrough $true $st.alertHwnd
            $alertLabel.Text = ''
            $alertReason.Text = ''
            $st.alertText = ''
        }
    }

    function Update-CoachDisplay($d, [bool]$IsMe) {
        try {
            if (-not $IsMe -or $d.latitude -isnot [ValueType] -or $d.longitude -isnot [ValueType]) {
                # Only the rider's own passes may teach the coach.
                Clear-CoachTrack $st.coach
                $ui.CoachText.Text = '--'
                $ui.CoachText.Foreground = $coachDefaultBrush
                $ui.MissedText.Text = '--'
                Set-AlertText ''
                $st.coachBanner = ''
                return
            }
            $time = ((Get-Date) - $coachEpoch).TotalSeconds
            $speed = [double]$d.speed / 1000
            $power = [double]$d.power
            $brake = [double]$st.brakeUsed
            $slope = $(if ($d.slope -is [ValueType]) { [double]$d.slope } else { 0.0 })
            [void](Add-CoachSample $st.coach $time ([double]$d.latitude) ([double]$d.longitude) $speed $power $brake $slope)
            $advice = Get-CoachAdvice $st.coach $speed $power $brake
            $ui.CoachText.Text = Format-CoachAdvice $advice
            $ui.CoachText.Foreground = $(if ($advice.status -eq 'ease') { $alertFastBrush } else { $coachDefaultBrush })
            $ui.MissedText.Text = Format-CoachMissed $st.coach
            $flag = Update-CoachFlag $st.coach $advice $time $brake
            if ($flag.fast -and -not $flag.hard) {
                $ui.CoachText.Text = 'too fast  |  ' + $ui.CoachText.Text
                $ui.CoachText.Foreground = $alertFastBrush
            }
            $st.coachBanner = Format-CoachBanner $flag
            Set-AlertText $st.coachBanner
            if (((Get-Date) - $st.coachSaved).TotalSeconds -ge 60) {
                Save-CoachLibrary $st.coach $coachPath
                $st.coachSaved = Get-Date
            }
        } catch { <# Keep the widget running if one data point is unusable. #> }
    }

    function Update-RouteChart([double]$Position, $Profile = $st.profile) {
        $size = [double]$Profile.bucket
        $k = [int][math]::Floor($Position / $size)
        $key = "$($Profile.route)|$k"
        # Rebuilt only when the rider enters a new stretch of road.
        if ($st.routeKey -ne $key) {
            $st.routeKey = $key
            $first = $k - [int][math]::Ceiling($routeChart.Ahead * 0.1 / $size)
            $count = [int][math]::Ceiling($routeChart.Ahead * 1.1 / $size) + 2
            $gradients = New-Object 'double[]' $count
            for ($i = 0; $i -lt $count; $i++) {
                $bucketKey = $first + $i
                $gradients[$i] = $(if ($Profile.slopes.ContainsKey($bucketKey)) { [double]$Profile.slopes[$bucketKey] } else { [double]::NaN })
            }
            $routeChart.SetProfile($gradients, $first * $size, $size)
        }
        $routeChart.SetPosition($Position)
        $ui.RouteChartText.Text = "+$([int][math]::Round($routeChart.GainAhead)) m"
    }

    function Format-ChartSpan([double]$Seconds) {
        $minutes = [int][math]::Floor($Seconds / 60)
        if ($minutes -lt 60) { return "$minutes min" }
        return '{0} h {1:00}' -f [math]::Floor($minutes / 60), ($minutes % 60)
    }

    function Update-RoadDisplay {
        # Rebuilt only when the rider reaches a new 50 m stretch.
        if ($roads.Version -ne $st.roadVersion) {
            $st.roadVersion = $roads.Version
            $st.routeKey = $null
            $st.roadPast = [int][math]::Ceiling($routeChart.Ahead * 0.1 / 50) + 1
            if (($st.display['routechart'] -or $st.phoneOn -or $st.hudOn)) { $routeChart.SetProfile($roads.Gradients($st.roadPast, $st.roadPast + [int][math]::Ceiling($routeChart.Ahead / 50) + 2), 0, 50) }
            if ($st.display['climb'] -or $st.phoneOn -or $st.hudOn) {
                $ahead = $roads.AheadSlopes(401)
                $known = @{}
                for ($i = 0; $i -lt $ahead.Length; $i++) {
                    if ([double]::IsNaN($ahead[$i])) { break }
                    $known[$i] = $ahead[$i]
                }
                $learnedRoute = @{ bucket = 50; slopes = $known; source = 'learned' }
                $learnedClimb = $(if ($known.Count -lt 2) { $null } else { Get-NextClimb $learnedRoute $roads.Traveled })
                Update-ClimbProfile $learnedRoute $learnedClimb $roads.Traveled
                $ui.ClimbText.Text = $(if ($known.Count -lt 2) { 'Learning this road' } else { Format-Climb $learnedClimb })
            }
        }
        $routeChart.SetPosition(50 * [int]$st.roadPast + $roads.Traveled)
        $ui.RouteChartText.Text = $(if ($roads.KnownAhead -lt 2) { 'Learning this road' } else { "+$([int][math]::Round($routeChart.GainAhead)) m" })
    }

    function Clear-RouteChart([string]$Message = 'No route data') {
        $st.roadVersion = -1
        $st.routeKey = $null
        $routeChart.ClearProfile()
        $ui.RouteChartText.Text = $Message
    }

    # Outside events, or when the game log cannot be read, the GPS position is matched to the game's route files.
    function Get-LocatedRoute($d) {
        if ($d.latitude -isnot [ValueType] -or $d.longitude -isnot [ValueType]) { return $null }
        $lat = [double]$d.latitude * 180 / 2147483648
        $lon = [double]$d.longitude * 180 / 2147483648
        if ($st.locator) {
            $along = $st.locator.Locate($lat, $lon)
            if (-not [double]::IsNaN($along)) {
                $st.locateMiss = 0
                $reverse = $st.locator.Reversed
                $locatedProfile = $(if ($reverse) { $st.locatedReverse } else { $st.locatedForward })
                $unit = [double]$locatedProfile.length / $(if ($st.locator.Loop) { 3 } else { 1 })
                return @{ profile = $locatedProfile; position = [math]::Max(0.0, $(if ($reverse) { $unit - $along } else { $along })) }
            }
            # Off this route for 30 s: another route may be ridden now.
            $st.locateMiss = [int]$st.locateMiss + 1
            if ($st.locateMiss -lt 30) { return $null }
            $st.locator = $null
        }
        if ($null -ne $st.locateTried -and ((Get-Date) - $st.locateTried).TotalSeconds -lt 10) { return $null }
        $st.locateTried = Get-Date
        if ($null -eq $st.routeIndex) { $st.routeIndex = @(Read-GameRouteIndex $gameRouteDirectory) + @(Read-GameRouteIndex $eventRouteDirectory) }
        foreach ($entry in $st.routeIndex) {
            if ([math]::Abs($entry.lat - $lat) -gt 0.3 -or [math]::Abs($entry.lon - $lon) -gt 0.4) { continue }
            try {
                $j = [IO.File]::ReadAllText($entry.path, [Text.Encoding]::UTF8) | ConvertFrom-Json
                $points = Get-GameRoutePoints $j
                $xs = [double[]]@($points | ForEach-Object { $_[0] })
                $zs = [double[]]@($points | ForEach-Object { $_[2] })
                $locator = [TpvRouteLocator]::new($entry.name, [double]$j.latMid, [double]$j.lonMid, $xs, $zs, [bool](-not $j.metrics.isPointToPoint))
                if ([double]::IsNaN($locator.Locate($lat, $lon))) { continue }
                $game = Import-GameRoute $entry.path $entry.name
                if (-not $game) { continue }
                $st.locatedForward = New-LocatedProfile $game $locator.Loop $false
                $st.locatedReverse = New-LocatedProfile $game $locator.Loop $true
                $st.locator = $locator
                $st.locateMiss = 0
                return $null
            } catch { }
        }
        return $null
    }

    $st.tactics = New-TacticsState
    $st.lastAttack = $null
    $st.entries = $null
    $st.entriesAt = [datetime]::MinValue

    # The gap and the group in big; the trend (closing, catch in...) on a smaller line under it, so a long text stays readable.
    function Set-GroupText($Main, $Detail, [string]$Full, $Group) {
        $head = $(if ($Group) { "$(Format-Seconds $Group.gap)  ($($Group.name))" } else { $Full })
        if (-not $Full.StartsWith($head)) { $head = $Full }
        $Main.Text = $head
        $Detail.Text = ($Full.Substring($head.Length).Trim() -replace '\s{2,}', ' · ')
    }

    function Update-Tactics($d, [datetime]$Now) {
        $dir = Split-Path -Parent $FocusFile
        $me = [string]$d.name
        $near = $null; $groups = $null
        try { $near = (Read-SharedText (Join-Path $dir 'nearest.json')) | ConvertFrom-Json } catch { }
        try { $groups = (Read-SharedText (Join-Path $dir 'groups.json')) | ConvertFrom-Json; Repair-GroupGaps $groups } catch { }
        $speed = $(if ($d.speed -is [ValueType]) { [double]$d.speed / 1000 } else { 0.0 })
        $gaps = $null
        if ($groups -and $near) { $gaps = Get-GroupGaps $groups $near $me }
        # Without groups (free ride): the riders within 2 s of you.
        $size = $(if ($gaps) { [int]$gaps.size } elseif ($near) { @($near | Where-Object { $_ -and $_.timeGap -is [ValueType] -and [math]::Abs([double]$_.timeGap) -le 2000 }).Count } else { 1 })

        if ($d.draft -is [ValueType]) { Update-Pull $st.tactics ([double]$d.draft) $speed $size $Now }
        if ($st.display['pull'] -or $st.phoneOn -or $st.hudOn) {
            $ui.PullText.Text = Format-Pull $st.tactics $size
            $ui.PullText.Foreground = $(if ($size -ge 2 -and $st.tactics.pull -ge 60) { $alertHardBrush } elseif ($size -ge 2 -and $st.tactics.pull -ge 30) { $wbalOrange } else { $valueWhite })
        }

        # Attacks are only shown in their own block.
        if ($near -and ($st.display['attack'] -or $st.phoneOn -or $st.hudOn)) {
            $attack = Find-Attack $st.tactics $near $me $Now
            if ($attack) { $st.lastAttack = @{ text = Format-Attack $attack; at = $Now } }
        }
        if ($st.display['attack'] -or $st.phoneOn -or $st.hudOn) {
            $fresh = $st.lastAttack -and ($Now - $st.lastAttack.at).TotalSeconds -lt 15
            $ui.AttackText.Text = $(if ($fresh) { $st.lastAttack.text } elseif ($near) { 'Quiet' } else { '--' })
            $ui.AttackText.Foreground = $(if ($fresh) { $alertHardBrush } else { $valueWhite })
        }

        if ($st.display['groups'] -or $st.phoneOn -or $st.hudOn) {
            if ($gaps) {
                $aheadRate = Update-GroupTrend $st.tactics.ahead $gaps.ahead $Now
                $behindRate = Update-GroupTrend $st.tactics.behind $gaps.behind $Now
                Set-GroupText $ui.GroupAheadText $ui.GroupAheadDetail (Format-GroupLine $gaps.ahead $aheadRate $true $speed) $gaps.ahead
                Set-GroupText $ui.GroupBehindText $ui.GroupBehindDetail (Format-GroupLine $gaps.behind $behindRate $false $speed) $gaps.behind
                # Green when it goes your way, orange when it does not.
                $ui.GroupAheadText.Foreground = $(if ($null -eq $aheadRate -or [math]::Abs($aheadRate) -lt 0.5) { $valueWhite } elseif ($aheadRate -lt 0) { $wbalGreen } else { $wbalOrange })
                $ui.GroupAheadDetail.Foreground = $ui.GroupAheadText.Foreground
                $ui.GroupBehindText.Foreground = $(if ($null -eq $behindRate -or [math]::Abs($behindRate) -lt 0.5) { $valueWhite } elseif ($behindRate -gt 0) { $wbalGreen } else { $wbalOrange })
                $ui.GroupBehindDetail.Foreground = $ui.GroupBehindText.Foreground
            } else {
                $ui.GroupAheadText.Text = '--'; $ui.GroupBehindText.Text = '--'
                $ui.GroupAheadDetail.Text = ''; $ui.GroupBehindDetail.Text = ''
                $ui.GroupAheadText.Foreground = $valueWhite; $ui.GroupBehindText.Foreground = $valueWhite
            }
        }

        if ($st.display['team'] -or $st.phoneOn -or $st.hudOn) {
            if (-not $st.entries -or ($Now - $st.entriesAt).TotalSeconds -ge 30) {
                try { $st.entries = (Read-SharedText (Join-Path $dir 'entries.json')) | ConvertFrom-Json; $st.entriesAt = $Now } catch { }
            }
            $team = [string]$d.teamCode
            $ui.TeamText.Text = $(if (-not $team) { 'No team' } else { Format-Teammates (Get-Teammates $near $groups $st.entries $me $team $(if ($gaps) { $gaps.mine } else { $null })) })
        }
    }

    function Update-RaceInfo($d) {
        $now = Get-Date
        # The list of nearby riders is only read when a gap is displayed.
        if ($st.display['ahead'] -or $st.display['behind'] -or $st.phoneOn -or $st.hudOn) {
            try {
                $parsed = (Read-SharedText (Join-Path (Split-Path -Parent $FocusFile) 'nearest.json')) | ConvertFrom-Json
                $gaps = Get-NearestGaps $parsed ([string]$d.name)
                $aheadTrend = Update-GapTrend $st.gapAhead $gaps.aheadRider $gaps.ahead $now
                $behindTrend = Update-GapTrend $st.gapBehind $gaps.behindRider $gaps.behind $now
                $ui.AheadText.Text = Format-GapLine $gaps.ahead $aheadTrend $gaps.hasAhead
                $ui.BehindText.Text = Format-GapLine $gaps.behind $behindTrend $gaps.hasBehind
            } catch { <# File is being rewritten: keep the previous values. #> }
        }
        if ($st.display['attack'] -or $st.display['groups'] -or $st.display['pull'] -or $st.display['team'] -or $st.phoneOn -or $st.hudOn) {
            try { Update-Tactics $d $now } catch { }
        }
        try {
            # The game locks its log during a ride: the last known route stays in use.
            try { Update-RouteProfile } catch { }
            if ($st.profile -and $d.eventDistanceDone -is [ValueType] -and ([double]$d.eventDistanceDone -gt 0 -or ($st.profile.source -eq 'game' -and [double]$d.eventDistanceTotal -gt 0))) {
                if ($d.slope -is [ValueType]) { Add-RouteSample $st.profile ([double]$d.eventDistanceDone) ([double]$d.slope) }
                $routeDone = [double]$d.eventDistanceDone
                # The game's distance drifts ahead of the road (about 1 %): the GPS position on the same route corrects it.
                if ($routeDone -gt 0 -and $st.profile.source -eq 'game') {
                    [void](Get-LocatedRoute $d)
                    if ($st.locator -and (Test-SameRouteName $st.locator.Name $st.routeName) -and $d.latitude -is [ValueType]) {
                        $along = $st.locator.Locate([double]$d.latitude * 180 / 2147483648, [double]$d.longitude * 180 / 2147483648)
                        $lap = [double]$st.locator.Length
                        if (-not [double]::IsNaN($along) -and $lap -gt 0) {
                            $laps = [math]::Max(0, [math]::Round(($routeDone - $along) / $lap))
                            $routeDone = $laps * $lap + $along
                        }
                    }
                }
                $st.lastRouteDone = $routeDone
                $routeClimb = Get-NextClimb $st.profile ([math]::Max(0.0, $routeDone))
                Update-ClimbProfile $st.profile $routeClimb ([math]::Max(0.0, $routeDone))
                $ui.ClimbText.Text = Format-Climb $routeClimb
                if ($st.profile.ContainsKey('length') -and $routeDone -ge [double]$st.profile['length']) {
                    Clear-RouteChart 'Route ended'
                } elseif (($st.display['routechart'] -or $st.phoneOn -or $st.hudOn)) {
                    Update-RouteChart $routeDone
                }
            } elseif ($located = Get-LocatedRoute $d) {
                $st.roadVersion = -1
                $routeClimb = Get-NextClimb $located.profile $located.position
                Update-ClimbProfile $located.profile $routeClimb $located.position
                $ui.ClimbText.Text = Format-Climb $routeClimb
                if (($st.display['routechart'] -or $st.phoneOn -or $st.hudOn)) { Update-RouteChart $located.position $located.profile }
            } elseif ($roads.HasPosition) {
                # Outside an event the game gives no route position: use the learned roads.
                Update-RoadDisplay
            } else {
                $ui.ClimbText.Text = '--'
                Update-ClimbProfile $null $null 0
                Clear-RouteChart 'No position'
            }
            $key = Get-KeyPoint $d
            if ($key) {
                $ui.KeyLabel.Text = $key.label
                $ui.KeyText.Text = Format-Distance $key.meters
            } else {
                $ui.KeyLabel.Text = 'FINISH'
                $ui.KeyText.Text = '--'
            }
            if (($now - $st.profileSaved).TotalSeconds -ge 30) {
                Save-RouteProfile $st.profile $learnedRouteDirectory
                if ($roads.Dirty) { $roads.Save($roadPath) }
                $st.profileSaved = $now
            }
        } catch { }
    }

    function Show-BrakeScore {
        $who = $st.score.rider
        $ftpLabel = $(if (Test-OwnRider) {
                if ($st.ftpForced -gt 0) { "FTP $([int]$st.ftpForced) (set)" } elseif ($st.ownFtpEstimate) { "FTP ~$([int][math]::Round($st.ownFtpEstimate))" } else { "FTP $([int]$FtpWatts)" }
            } elseif ($st.ftpEstimate) { "FTP ~$([int][math]::Round($st.ftpEstimate))" } else { "FTP ? (yours until known)" })
        if ($who -eq $MyRiderName -and $st.fatigueShown -ge 1) { $ftpLabel += "  |  CP -$($st.fatigueShown) % (fatigue)" }
        if (-not $st.move) { $ui.RiderText.Text = $(if ($st.dataState -ne 'live') { 'Waiting for game data' } elseif ($who) { "$who  |  $ftpLabel" } else { 'Waiting for rider' }) }
        $session = $st.coach.session
        if ($who -and $who -ne $MyRiderName) {
            $ui.ScoreText.Text = '--'
            $ui.ScoreDetail.Text = 'Your rider only'
        } elseif ($session.corners -le 0) {
            $ui.ScoreText.Text = '--'
            $ui.ScoreDetail.Text = 'No braked corner yet'
        } else {
            $clean = $session.corners - $session.bad
            $ui.ScoreText.Text = "$([int][math]::Round(100 * $clean / $session.corners)) %"
            $ui.ScoreDetail.Text = "$clean clean / $($session.corners) corners"
        }
    }

    # Window and tile backgrounds keep their colors; only how much of the game shows through changes.
    function Set-BackgroundOpacity([int]$Percent) {
        $st.bgOpacity = [math]::Max(30, [math]::Min(100, $Percent))
        $level = $st.bgOpacity / 100
        foreach ($part in $parts) {
            if (-not $part.rootBase) {
                $base = $part.root.Background.CloneCurrentValue()
                foreach ($stop in $base.GradientStops) { $stop.Color = [Windows.Media.Color]::FromArgb(255, $stop.Color.R, $stop.Color.G, $stop.Color.B) }
                $part.rootBase = $base
            }
            $rootBrush = $part.rootBase.Clone()
            $rootBrush.Opacity = $level
            $rootBrush.Freeze()
            $part.root.Background = $rootBrush
        }
        $tileBrush = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0x0A, 0x14, 0x40))
        $tileBrush.Opacity = [math]::Min(1.0, 0.74 * $level)
        $tileBrush.Freeze()
        $tileStyle = $window.FindResource('Tile')
        foreach ($part in $parts) {
            foreach ($child in $part.panel.Children) { if ($child -is [Windows.Controls.Border] -and [object]::ReferenceEquals($child.Style, $tileStyle)) { $child.Background = $tileBrush } }
        }
        $bgLabel.Text = "$($st.bgOpacity) %"
    }

    # ---------- 2. values colored by state ----------
    function New-FrozenBrush([string]$Color) { $b = [Windows.Media.BrushConverter]::new().ConvertFromString($Color); $b.Freeze(); return $b }
    $valueWhite = New-FrozenBrush '#FFFFFF'
    $valueGrey = New-FrozenBrush '#8C9AC0'
    $valueGreen = New-FrozenBrush '#68DF31'
    $valueAmber = New-FrozenBrush '#FFB23F'
    $valueRed = New-FrozenBrush '#FF5A4F'
    # Game zone colors, brightened so that they read on the dark tiles. Zone 1 stays white.
    $zoneBrushes = @($valueWhite, (New-FrozenBrush '#5AA0FF'), (New-FrozenBrush '#4FD13E'), (New-FrozenBrush '#F2CC2E'), (New-FrozenBrush '#FF8A3D'), (New-FrozenBrush '#FF5A4F'), (New-FrozenBrush '#C98BFF'))
    function Get-ZoneBrush([double]$Watts, [double]$Ftp) {
        if ($Ftp -le 0 -or [double]::IsNaN($Watts)) { return $valueWhite }
        $ratio = $Watts / $Ftp
        $zone = 0
        foreach ($limit in 0.55, 0.75, 0.90, 1.05, 1.20, 1.50) { if ($ratio -ge $limit) { $zone++ } }
        return $zoneBrushes[$zone]
    }
    function Get-WbalBrush([double]$Percent) { if ($Percent -lt 25) { return $valueRed } elseif ($Percent -lt 50) { return $valueAmber } else { return $valueWhite } }

    function Update-DataOpacity {
        $opacity = $(if ($st.move -or $st.dataState -eq 'live') { 1.0 } else { 0.45 })
        foreach ($part in $parts) { $part.root.Opacity = $opacity }
    }

    function Set-DataState([string]$State) {
        if ($State -eq $st.dataState) { return }
        $st.dataState = $State
        Update-DataOpacity
        if ($State -ne 'live' -and -not $st.move) { $ui.RiderText.Text = 'Waiting for game data' }
    }

    function Update-Data {
        try {
            $info = New-Object IO.FileInfo $FocusFile
            if (-not $info.Exists) {
                $st.lastFocus = $null
                $st.target = 0
                Set-AlertText ''
                Set-DataState 'waiting'
                return
            }
            $age = ([datetime]::UtcNow - $info.LastWriteTimeUtc).TotalSeconds
            if ($age -gt 2) {
                # Old data must never leave a braking alert on screen.
                $st.lastFocus = $null
                $st.target = 0
                Set-AlertText ''
            }
            Set-DataState $(if ($age -gt 5) { 'waiting' } else { 'live' })
            # Nothing new in the file: no parsing.
            if ($info.LastWriteTimeUtc.Ticks -eq $st.focusStamp) { return }
            $s = [IO.File]::Open($FocusFile, 'Open', 'Read', 'ReadWrite,Delete')
            try { $text = (New-Object IO.StreamReader($s, [Text.Encoding]::UTF8, $true)).ReadToEnd() } finally { $s.Dispose() }
            if (-not $text.Trim()) { return }
            $d = @($text | ConvertFrom-Json)[0]
            $st.focusStamp = $info.LastWriteTimeUtc.Ticks
            if ($age -le 2) { $st.lastFocus = $d }
            # Assumption to confirm on a real ride: brakeStrength ranges from 0 to 100.
            if ($d.brakeStrength -is [ValueType]) {
                $pct = [math]::Max(0, [math]::Min(100, [double]$d.brakeStrength))
                $st.target = $(if ($age -le 2) { $pct / 100 } else { 0 })
                $ui.BrakeText.Text = ([math]::Round($pct)).ToString($inv) + ' %'
            }
            # Live samples plateau at 100, so the bar uses a 0-100 scale.
            if ($d.draft -is [ValueType]) {
                $draftPct = [math]::Max(0, [math]::Min(100, [double]$d.draft))
                $st.draftTarget = $draftPct / 100
                $ui.DraftText.Text = ([math]::Round([double]$d.draft)).ToString($inv) + ' %'
                $ui.DraftText.Foreground = $(if ($draftPct -lt 5) { $valueGrey } elseif ($draftPct -lt 40) { $valueWhite } else { $valueGreen })
            }
            if ($age -le 2 -and $d.brakeStrength -is [ValueType] -and $d.power -is [ValueType]) {
                $rider = [string]$d.name
                if (-not $script:MyRiderName -and $rider) { $script:MyRiderName = $rider }
                if ($st.ftpRider -ne $rider) {
                    $st.ftpRider = $rider
                    $st.ftpTss = $null
                    $st.ftpEstimate = $null
                }
                # Refresh only when the integer TSS changes, so the threshold does not flicker.
                if ($d.tss -is [ValueType] -and $d.nrmPower -is [ValueType] -and $d.time -is [ValueType] -and $st.ftpTss -ne $d.tss) {
                    $previousTss = $st.ftpTss
                    $st.ftpTss = $d.tss
                    # The game rounds TSS down: when it steps up by one, the real TSS is exactly the new whole
                    # number, which gives the rider's FTP from the first minutes of the ride.
                    $estimate = $null
                    if ($null -ne $previousTss -and [int]$d.tss -eq [int]$previousTss + 1) { $estimate = Get-FtpAtTssStep ([double]$d.tss) ([double]$d.nrmPower) ([double]$d.time) }
                    # Otherwise (rider just selected): the real TSS lies between the shown value and the next one.
                    if (-not $estimate -and $null -eq $st.ftpEstimate) { $estimate = Get-EstimatedFtp ([double]$d.tss + 0.5) ([double]$d.nrmPower) ([double]$d.time) }
                    if ($estimate) {
                        $st.ftpEstimate = $estimate
                        if ([string]$rider -eq [string]$script:MyRiderName) { $st.ownFtpEstimate = $estimate }
                    }
                }
                $ftpUsed = Get-FtpUsed
                $st.limit = $ftpUsed * $FtpPercent / 100
                $st.brakeUsed = [double]$d.brakeStrength
                if ($rider -eq $MyRiderName -and $d.speed -is [ValueType]) {
                    $brakeSlope = $(if ($d.slope -is [ValueType]) { [double]$d.slope } else { 0.0 })
                    $st.brakeUsed = Get-CoachBrakeSignal $st.coach ((Get-Date) - $coachEpoch).TotalSeconds ([double]$d.speed / 1000) ([double]$d.power) $brakeSlope ([double]$d.brakeStrength)
                    if (-not $st.coach.realBrakeSeen) {
                        $ui.BrakeText.Text = $(if ($st.brakeUsed -gt 0) { 'ON (est.)' } else { 'off (est.)' })
                        $st.target = $(if ($st.brakeUsed -gt 0) { 1.0 } else { 0.0 })
                    }
                }
                Update-BrakeScore $st.score $rider ([double]$st.brakeUsed) ([double]$d.power) (Get-Date) $st.limit
                $power30Result = Update-PowerWindow $st.power30 $rider ([double]$d.power) (Get-Date)
                $st.hudP30 = $(if ($power30Result) { [double]$power30Result.average } else { 0.0 })
                $power5Result = Update-PowerWindow $st.power5 $rider ([double]$d.power) (Get-Date)
                $wbalPower = $(if ($power5Result) { [double]$power5Result.average } else { [double]$d.power })
                $ui.Power30Text.Text = Format-PowerWindow $power30Result 30
                $power30Brush = $(if ($power30Result) { Get-ZoneBrush ([double]$power30Result.average) ([double]$ftpUsed) } else { $valueWhite })
                $ui.Power30Text.Foreground = $power30Brush
                if ($d.altitude -is [ValueType] -and $d.speed -is [ValueType] -and $d.slope -is [ValueType]) {
                    # The value is always computed; only the moment it is shown depends on the setting.
                    $vamResult = Update-VamWindow $st.vam $rider ([double]$d.altitude) ([double]$d.speed / 1000) ([double]$d.slope) (Get-Date)
                    if ($null -eq $st.vamShownAt -or $st.vamShownRider -ne $rider -or ((Get-Date) - $st.vamShownAt).TotalSeconds -ge [double]$st.vamRefresh - 0.1) {
                        $ui.VamText.Text = Format-Vam $vamResult 30
                        $st.vamShownAt = Get-Date
                        $st.vamShownRider = $rider
                    }
                } else {
                    $ui.VamText.Text = '--'
                    $st.vamShownAt = $null
                }
                # Durability: the ride's work comes from the game (average power x time), so a restart of the
                # widget keeps it; your best efforts are recorded by the work done when they started.
                $cpNow = Get-CpUsed
                $fatigue = 1.0
                if ($rider -eq $MyRiderName) {
                    $durNow = Get-Date
                    if ($d.time -is [ValueType] -and $null -ne $st.durGameTime -and $d.time -lt $st.durGameTime) {
                        Save-DurabilityProfile $st.durProfile $st.durRide $st.durPath
                        $st.durRide = New-DurabilityRide
                        $st.durEstimate = Get-DurabilityEstimate $st.durProfile
                    }
                    if ($d.time -is [ValueType]) { $st.durGameTime = $d.time }
                    $durDt = $(if ($null -ne $st.durLast) { ($durNow - $st.durLast).TotalSeconds } else { 0.0 })
                    $st.durLast = $durNow
                    $st.rideWork = $(if ($d.avgPower -is [ValueType] -and $d.time -is [ValueType]) { [double]$d.avgPower * [double]$d.time } else { [double]$st.durRide.work })
                    Add-DurabilitySample $st.durRide ([double]$d.power) $durDt $st.rideWork
                    # A ride clock going backwards is a new ride: new rolling averages.
                    if ($d.time -is [ValueType] -and $null -ne $st.bestGameTime -and $d.time -lt $st.bestGameTime) { $bestTracker.Reset(); for ($b = 0; $b -lt 5; $b++) { $st.inRecord[$b] = $false; $st.rideMax[$b] = 0 } }
                    if ($d.time -is [ValueType]) { $st.bestGameTime = $d.time }
                    Update-PowerRecords ([double]$d.power)
                    if ($st.durRide.changed -and ($durNow - $st.durSavedAt).TotalSeconds -ge 60) {
                        Save-DurabilityProfile $st.durProfile $st.durRide $st.durPath
                        $st.durSavedAt = $durNow
                        $st.durEstimate = Get-DurabilityEstimate $st.durProfile
                    }
                    $fatigue = Get-FatigueFactor $st.rideWork (Get-DurabilityRate)
                    $cpNow = (Get-CpUsed) * $fatigue
                } else {
                    $st.durLast = $null
                }
                $st.fatigue = $fatigue
                $fatiguePct = [int][math]::Round(100 * (1 - $fatigue))
                if ($fatiguePct -ne $st.fatigueShown) { $st.fatigueShown = $fatiguePct; Show-BrakeScore }
                if ($st.wbal -and $rider -eq $MyRiderName) {
                    # The ride clock going backwards means a new ride: start with a full W'.
                    if ($d.time -is [ValueType] -and $null -ne $st.wbal.gameTime -and $d.time -lt $st.wbal.gameTime) { Reset-WBal $st.wbal; $wbalChart.Clear() }
                    if ($d.time -is [ValueType]) { $st.wbal.gameTime = $d.time }
                    Update-WBal $st.wbal ([double]$d.power) $cpNow (Get-Date) $fatigue (Get-RecoveryFactor $st.wbal.deepEfforts)
                    if ($st.wbal.tooPessimistic) {
                        $st.wbal.tooPessimistic = $false
                        if ($st.durForced -lt 0) { Add-DurabilityCorrection $st.durProfile; Save-DurabilityProfile $st.durProfile $null $st.durPath; $st.durEstimate = Get-DurabilityEstimate $st.durProfile }
                    }
                    $wPct = 100 * $st.wbal.value / $st.wbal.wPrime
                    $st.wbalTarget = $wPct / 100
                    $ui.WbalText.Text = ([math]::Round($wPct)).ToString($inv) + ' %  ' + ($st.wbal.value / 1000).ToString('0.0', $inv) + ' kJ'
                    $ui.WbalText.Foreground = Get-WbalBrush $wPct
                    $ui.WbalChartText.Foreground = Get-WbalBrush $wPct
                    $ui.WdropText.Text = Format-WDrop $st.wbal
                    $gaugeStart = $(if ($null -ne $st.wbal.effortStart) { 100 * [double]$st.wbal.effortStart / $st.wbal.wPrime } else { [double]::NaN })
                    # The time left follows the 5 s average power and changes at most once per second, so that it can be read.
                    if ($wbalPower -gt $cpNow) {
                        if ($null -eq $st.emptyAt -or ((Get-Date) - $st.emptyAt).TotalSeconds -ge [double]$st.emptyRefresh - 0.05) {
                            $left = $st.wbal.value / ($wbalPower - $cpNow)
                            if ($left -ge 60) { $left = 5 * [math]::Round($left / 5) }
                            $st.emptyText = Format-BrakeTime $left
                            $st.emptySeconds = $left
                            $st.emptyWatts = [int](5 * [math]::Round($wbalPower / 5))
                            $st.emptyAt = Get-Date
                        }
                    } else {
                        $st.emptyAt = $null
                    }
                    $st.phraseWanted = Get-WbalPhrase $wPct
                    $gaugeStatus = $(if ($null -ne $st.emptyAt) { "EMPTY IN $($st.emptyText) at $($st.emptyWatts) W" } elseif ($wPct -lt 99.5) { 'RECOVERING' } else { 'FULL' })
                    $wbalDial.SetValues([double]$wPct, [double]($st.wbal.value / 1000), [double](100 * $st.wbal.lowest / $st.wbal.wPrime), [double]($st.wbal.drop / 1000), [double]($st.wbal.maxDrop / 1000), [double]$gaugeStart, [string]$gaugeStatus)
                    if ($st.hudOn) { $hudLink.Dial(11, 'SetValues', [double]$wPct, [double]($st.wbal.value / 1000), [double](100 * $st.wbal.lowest / $st.wbal.wPrime), [double]($st.wbal.drop / 1000), [double]($st.wbal.maxDrop / 1000), [double]$gaugeStart, [string]$gaugeStatus) }
                    # Below CP W' refills toward what fatigue allows; "full" = 95 % of that, at the 5 s average power.
                    $capJ = [double]$st.wbal.wPrime * $fatigue
                    if ($null -ne $st.emptyAt) {
                        $st.fullAt = $null; $st.fullSeconds = [double]::NaN
                    } elseif ($st.wbal.value -ge 0.95 * $capJ) {
                        $st.fullAt = $null; $st.fullSeconds = 0.0
                    } elseif ($wbalPower -lt $cpNow - 1) {
                        if ($null -eq $st.fullAt -or ((Get-Date) - $st.fullAt).TotalSeconds -ge [double]$st.emptyRefresh - 0.05) {
                            $tau = $capJ / ((Get-RecoveryFactor $st.wbal.deepEfforts) * ($cpNow - $wbalPower))
                            $full = $tau * [math]::Log(($capJ - $st.wbal.value) / (0.05 * $capJ))
                            if ($full -ge 60) { $full = 5 * [math]::Round($full / 5) }
                            $st.fullSeconds = [math]::Min([double]5999, $full)
                            $st.fullAt = Get-Date
                        }
                    } else {
                        $st.fullAt = $null; $st.fullSeconds = [double]::NaN
                    }
                    $emptySeconds = $(if ($null -ne $st.emptyAt) { [double]$st.emptySeconds } else { [double]::NaN })
                    # What you can still hold: CP now plus the W' left spread over the time.
                    $hold1 = 5 * [math]::Round(($cpNow + $st.wbal.value / 60) / 5)
                    $hold5 = 5 * [math]::Round(($cpNow + $st.wbal.value / 300) / 5)
                    $wbalDial.SetContext([double](100 * $fatigue), $emptySeconds, [double]$st.emptyWatts, [double]$st.fullSeconds, [double]$hold1, [double]$hold5, [bool]$st.display['wbaldetails'])
                    if ($st.hudOn) { $hudLink.Dial(11, 'SetContext', [double](100 * $fatigue), $emptySeconds, [double]$st.emptyWatts, [double]$st.fullSeconds, [double]$hold1, [double]$hold5, [bool]$st.display['wbaldetails']) }
                    $wbalDial.SetBlink([bool]((Get-Date).Millisecond -lt 500))
                    if ($st.hudOn) { $hudLink.Dial(11, 'SetBlink', [bool]((Get-Date).Millisecond -lt 500)) }
                    $st.phoneWbal = [ordered]@{
                        pct = [math]::Round($wPct, 1); kj = [math]::Round($st.wbal.value / 1000, 1); cap = [math]::Round(100 * $fatigue, 1)
                        empty = $(if ([double]::IsNaN($emptySeconds)) { $null } else { [math]::Round($emptySeconds) }); emptyW = [int]$st.emptyWatts
                        full = $(if ([double]::IsNaN([double]$st.fullSeconds)) { $null } else { [math]::Round([double]$st.fullSeconds) }); hold1 = [int]$hold1; hold5 = [int]$hold5; low = [math]::Round(100 * $st.wbal.lowest / $st.wbal.wPrime, 1)
                    }
                    $ui.WbalFill.Background = $(if ($wPct -lt 25) { $wbalOrange } elseif ($wPct -lt 50) { $wbalYellow } else { $wbalGreen })
                    $ui.WbalHint.Text = $(if ($null -ne $st.emptyAt) { "empty in $($st.emptyText)" } else { '' })
                } else {
                    if ($st.wbal) { $st.wbal.last = $null }
                    $st.wbalTarget = 0
                    $ui.WbalText.Text = '--'
                    $ui.WbalText.Foreground = $valueWhite
                    $ui.WbalChartText.Foreground = $valueWhite
                    $ui.WdropText.Text = '--'
                    $wbalDial.ShowMessage('Your rider only')
                    if ($st.hudOn) { $hudLink.Dial(11, 'ShowMessage', 'Your rider only') }
                    $st.phoneWbal = $null
                    $st.phraseWanted = ''
                    $ui.WbalHint.Text = ''
                }
                try {
                    $isMe = ($rider -eq $MyRiderName)
                    $rideWbal = $(if ($isMe -and $st.wbal) { 100 * $st.wbal.value / $st.wbal.wPrime } else { $null })
                    $rideSlope = $(if ($d.slope -is [ValueType]) { [double]$d.slope } else { 0.0 })
                    $rideSpeed = $(if ($d.speed -is [ValueType]) { [double]$d.speed / 1000 } else { 0.0 })
                    $rideAltitude = $(if ($null -ne $st.vam.unit -and $d.altitude -is [ValueType]) { [double]$d.altitude / $st.vam.unit } else { $null })
                    Update-RideStats $st.ride $rider ([double]$d.power) $ftpUsed $rideWbal $d.time $d.eventLapsDone $d.eventLapsTotal $rideSlope $rideSpeed $rideAltitude (Get-Date)
                    # The weight in the log is the user's, so W/kg is only shown for them.
                    $riderKg = $(if ($isMe) { $st.coach.mass - 8 } else { $null })
                    $ui.IntensityText.Text = Format-RideIntensity $d.nrmPower $ftpUsed
                    $ui.WkgText.Text = Format-RideWkg $power30Result $riderKg
                    $ui.WkgText.Foreground = $(if ($null -ne $riderKg) { $power30Brush } else { $valueWhite })
                    $dialAverage = $(if ($power30Result) { [double]$power30Result.average } else { [double]::NaN })
                    $dialWkg = $(if ($null -ne $riderKg -and $riderKg -gt 0 -and -not [double]::IsNaN($dialAverage)) { $dialAverage / $riderKg } else { [double]::NaN })
                    if ($st.display['powerdial'] -or $st.hudOn) { $powerDial.SetValues([double]$d.power, [double]$ftpUsed, [double]$dialAverage, [double]$dialWkg); if ($st.hudOn) { $hudLink.Dial(12, 'SetValues', [double]$d.power, [double]$ftpUsed, [double]$dialAverage, [double]$dialWkg) } }
                    $st.phoneDial = @{ avg30 = $(if ([double]::IsNaN($dialAverage)) { $null } else { [math]::Round($dialAverage) }); wkg = $(if ([double]::IsNaN($dialWkg)) { $null } else { [math]::Round($dialWkg, 2) }) }
                    $ui.KjText.Text = Format-RideKj $st.ride
                    $ui.WbalMinText.Text = Format-RideWbalMin $st.ride
                    $ui.BestsText.Text = Format-RideBests $st.ride
                    $ui.ViText.Text = Format-RideVi $d.nrmPower $d.avgPower
                    $ui.CoastText.Text = Format-RideCoast $st.ride
                    $ui.ZonesText.Text = Format-RideZones $st.ride ([double]$d.power) $ftpUsed
                    # Resizing seven columns costs a layout pass, so the bar refreshes every 2 s.
                    if ($st.display['zones'] -and ((Get-Date) - $st.zonesAt).TotalSeconds -ge 2) {
                        $st.zonesAt = Get-Date
                        for ($z = 0; $z -lt 7; $z++) { $ui["Zone$($z + 1)"].Width = [Windows.GridLength]::new($st.ride.zones[$z], [Windows.GridUnitType]::Star) }
                    }
                    $segment = Get-RideSegment $st.ride
                    $ui.SegmentLabel.Text = $segment.label
                    $ui.SegmentText.Text = $segment.text
                    # A new rider or a ride clock going backwards starts new curves.
                    if ($st.chartRider -ne $rider -or ($d.time -is [ValueType] -and $null -ne $st.chartTime -and [double]$d.time -lt $st.chartTime)) {
                        $st.chartRider = $rider
                        $powerChart.Clear()
                    }
                    if ($d.time -is [ValueType]) { $st.chartTime = [double]$d.time }
                    $powerChart.Reference = $ftpUsed
                    $powerChart.Feed([double]$d.power)
                    $ui.PowerChartText.Text = "$([int][math]::Round([double]$d.power)) W"
                    if ($null -ne $rideWbal) {
                        $wbalChart.Feed([double]$rideWbal)
                        $ui.WbalChartText.Text = "$([int][math]::Round([double]$rideWbal)) %  |  $(Format-ChartSpan $wbalChart.CoveredSeconds)"
                    } else {
                        $ui.WbalChartText.Text = 'Your rider only'
                    }
                } catch { <# One unusable data point must not stop the other displays. #> }
                if ($rider -eq $MyRiderName -and $d.latitude -is [ValueType] -and $d.longitude -is [ValueType] -and $d.slope -is [ValueType]) {
                    [void]$roads.Feed([double]$d.latitude, [double]$d.longitude, [double]$d.slope)
                } else {
                    $roads.Lose()
                }
                Update-CoachDisplay $d ($rider -eq $MyRiderName)
                Show-BrakeScore
            }
        } catch { <# File is being rewritten: keep the previous values. #> }
    }

    $window.add_SourceInitialized({
        $st.hwnd = (New-Object Windows.Interop.WindowInteropHelper($window)).Handle
        Set-ClickThrough $true
        $pos = Get-StartPosition
        [void][TpvNative]::SetWindowPos($st.hwnd, [IntPtr](-1), $pos[0], $pos[1], 0, 0, 0x0011)
        $r = New-Object TpvNative+RECT
        [void][TpvNative]::GetWindowRect($st.hwnd, [ref]$r)
        # The log of the previous session stays available after a problem.
        if (Test-Path -LiteralPath $logPath) { try { Copy-Item -LiteralPath $logPath -Destination (Join-Path $PSScriptRoot 'overlay.previous.log') -Force } catch { } }
        "started $(Get-Date -Format s) rect=$($r.Left),$($r.Top),$($r.Right),$($r.Bottom)" | Out-File -LiteralPath $logPath -Encoding utf8
    })

    [xml]$handleXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Widget handle" AutomationProperties.Name="Widget handle" Width="24" Height="24"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize">
  <Button x:Name="HandleButton" AutomationProperties.Name="Widget menu" ToolTip="Click: menu | Drag: move"
          Content="&#x2630;" FontFamily="Segoe UI Symbol" FontSize="13" Foreground="#F4F6FB" Cursor="SizeAll">
    <Button.Template>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="#E63F66F5" CornerRadius="5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#5C80FF"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Button.Template>
  </Button>
</Window>
'@

    [xml]$menuXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Widget menu panel" AutomationProperties.Name="Widget menu panel" Width="262" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
        FontFamily="Segoe UI" Foreground="#F4F6FB">
  <Window.Resources>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#F4F6FB"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Margin" Value="2,3"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style TargetType="RepeatButton">
      <Setter Property="Foreground" Value="#F4F6FB"/>
      <Setter Property="FontSize" Value="16"/>
      <Setter Property="Margin" Value="2"/>
      <Setter Property="Delay" Value="350"/>
      <Setter Property="Interval" Value="110"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RepeatButton">
            <Border x:Name="Bg" Background="#24408F" CornerRadius="5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#5C80FF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#F4F6FB"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Margin" Value="2"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bg" Background="#24408F" CornerRadius="5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#5C80FF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="ValueBox" TargetType="TextBox">
      <Setter Property="Foreground" Value="#F4F6FB"/>
      <Setter Property="Background" Value="#1A2E6E"/>
      <Setter Property="BorderBrush" Value="#4F76F5"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CaretBrush" Value="#FFFFFF"/>
      <Setter Property="SelectionBrush" Value="#5C80FF"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="TextAlignment" Value="Center"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Margin" Value="3,2"/>
      <Setter Property="Cursor" Value="IBeam"/>
    </Style>
  </Window.Resources>
  <Border Background="#F50B1A52" BorderBrush="#4F76F5" BorderThickness="1.5" CornerRadius="10" Padding="10">
    <DockPanel>
    <!-- Stays visible while the menu scrolls. -->
    <Grid x:Name="MenuHeader" DockPanel.Dock="Top" Margin="0,0,0,6" Background="Transparent" Cursor="SizeAll" ToolTip="Drag to move the menu. Double-click: back beside the widget">
      <TextBlock Text="SETTINGS" FontSize="13" FontWeight="Bold" VerticalAlignment="Center" Margin="2,0,0,0"/>
      <Button x:Name="CloseMenuButton" AutomationProperties.Name="Close settings" ToolTip="Close" Content="&#x2715;" FontFamily="Segoe UI Symbol" FontSize="14" Width="34" Height="28" HorizontalAlignment="Right"/>
    </Grid>
    <UniformGrid x:Name="TabGrid" DockPanel.Dock="Top" Rows="1" Columns="5" Height="30" Margin="0,0,0,8">
      <Button Tag="display" AutomationProperties.Name="Tab display" Content="DISPLAY" FontSize="10.5"/>
      <Button Tag="layout" AutomationProperties.Name="Tab layout" Content="LAYOUT" FontSize="10.5"/>
      <Button Tag="rider" AutomationProperties.Name="Tab rider" Content="RIDER" FontSize="10.5"/>
      <Button Tag="hud" AutomationProperties.Name="Tab game HUD" Content="HUD" FontSize="10.5"/>
      <Button Tag="other" AutomationProperties.Name="Tab other" Content="OTHER" FontSize="10.5"/>
    </UniformGrid>
    <ScrollViewer VerticalScrollBarVisibility="Auto" Focusable="False">
    <StackPanel>
      <StackPanel x:Name="TabDisplay">
      <DockPanel Margin="2,0,0,4">
        <TextBlock Text="PROFILE" FontSize="12" FontWeight="Bold" VerticalAlignment="Center"/>
      </DockPanel>
      <UniformGrid x:Name="ProfileGrid" Rows="2" Columns="3" Height="58" Margin="0,0,0,4" ToolTip="Each profile keeps its own displayed items, layout, parts, block sizes, position and background. Changes are saved in the selected profile.">
        <Button Tag="Race" AutomationProperties.Name="Profile Race" Content="Race" FontSize="11"/>
        <Button Tag="Climb" AutomationProperties.Name="Profile Climb" Content="Climb" FontSize="11"/>
        <Button Tag="Training" AutomationProperties.Name="Profile Training" Content="Training" FontSize="11"/>
        <Button Tag="Stream" AutomationProperties.Name="Profile Stream" Content="Stream" FontSize="11"/>
        <Button Tag="Minimal" AutomationProperties.Name="Profile Minimal" Content="Minimal" FontSize="11"/>
        <Button Tag="" AutomationProperties.Name="No profile" Content="Off" FontSize="11"/>
      </UniformGrid>
      <TextBlock x:Name="ProfileHint" Text="" FontSize="10" Foreground="#9DBBFF" TextWrapping="Wrap" Margin="2,0,0,8"/>
      <TextBlock Text="DISPLAY" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <StackPanel x:Name="DisplayList" Margin="0,0,0,8"/>
      </StackPanel>
      <StackPanel x:Name="TabLayout" Visibility="Collapsed">
      <TextBlock Text="POSITION" FontSize="12" FontWeight="Bold" Margin="2,0,0,5"/>
      <UniformGrid x:Name="PresetGrid" Rows="3" Columns="3" Height="114" Margin="0,0,0,7">
        <Button Tag="TL" AutomationProperties.Name="Top left" Content="&#x2196;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="TC" AutomationProperties.Name="Top center" Content="&#x2191;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="TR" AutomationProperties.Name="Top right" Content="&#x2197;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="ML" AutomationProperties.Name="Middle left" Content="&#x2190;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="MC" AutomationProperties.Name="Center" Content="&#x25CF;" FontFamily="Segoe UI Symbol" FontSize="12"/>
        <Button Tag="MR" AutomationProperties.Name="Middle right" Content="&#x2192;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="BL" AutomationProperties.Name="Bottom left" Content="&#x2199;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="BC" AutomationProperties.Name="Bottom center" Content="&#x2193;" FontFamily="Segoe UI Symbol" FontSize="16"/>
        <Button Tag="BR" AutomationProperties.Name="Bottom right" Content="&#x2198;" FontFamily="Segoe UI Symbol" FontSize="16"/>
      </UniformGrid>
      <TextBlock Text="SIZE" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Grid Height="30" Margin="0,0,0,8">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/><ColumnDefinition Width="58"/></Grid.ColumnDefinitions>
        <Button x:Name="SmallerButton" AutomationProperties.Name="Smaller" Content="&#x2212;" FontSize="16"/>
        <TextBlock x:Name="ScaleLabel" Grid.Column="1" Text="" FontSize="11" FontWeight="SemiBold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        <Button x:Name="LargerButton" Grid.Column="2" AutomationProperties.Name="Larger" Content="+" FontSize="16"/>
        <Button x:Name="ResetSizeButton" Grid.Column="3" AutomationProperties.Name="Fit height" Content="Fit" FontSize="11"/>
      </Grid>
      <TextBlock Text="PARTS" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <UniformGrid x:Name="PartsGrid" Rows="1" Columns="3" Height="30" Margin="0,0,0,8">
        <Button Tag="1" AutomationProperties.Name="One part" Content="1"/>
        <Button Tag="2" AutomationProperties.Name="Two parts" Content="2"/>
        <Button Tag="3" AutomationProperties.Name="Three parts" Content="3"/>
      </UniformGrid>
      <TextBlock Text="BACKGROUND" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Grid x:Name="BgRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="Click or hold">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="BgLessButton" AutomationProperties.Name="More transparent" Content="&#x2212;"/>
        <TextBlock x:Name="BgLabel" Grid.Column="1" Text="90 %" FontSize="12" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        <RepeatButton x:Name="BgMoreButton" Grid.Column="2" AutomationProperties.Name="More opaque" Content="+"/>
      </Grid>
      <Button x:Name="EditButton" AutomationProperties.Name="Edit layout" Content="Edit layout" Height="27"/>
      <Button x:Name="LockButton" AutomationProperties.Name="Lock positions" ToolTip="Unlocked: drag the menu button or a part's grip to move it. Locked: nothing moves by accident" Content="Lock positions" Height="27"/>
      <Button x:Name="ResetLayoutButton" AutomationProperties.Name="Reset layout" Content="Reset layout" Height="27"/>
      <TextBlock Text="Edit layout: drag blocks between parts, drag the corner of a block (or - / +) = its size, x = remove it, double-click a block for a full row, right-click a gauge or graph to put two on one line, drag the braking banner to place it (- / + on it = size), edges resize, title bars move and snap. Esc = done." FontSize="10" Foreground="#9DBBFF" TextWrapping="Wrap" Margin="2,6,0,0"/>
      </StackPanel>
      <StackPanel x:Name="TabRider" Visibility="Collapsed">
      <DockPanel Margin="2,0,0,4">
        <Button x:Name="FtpAutoButton" DockPanel.Dock="Right" Height="22" Padding="10,0" AutomationProperties.Name="FTP from TPV" ToolTip="Back to the value from TPV" Content="AUTO" FontSize="11"/>
        <TextBlock Text="FTP" FontSize="12" FontWeight="Bold" VerticalAlignment="Center"/>
      </DockPanel>
      <Grid x:Name="FtpRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="AUTO = the FTP TPV uses. - / + forces a value (1 W steps). Type a value in the middle, or click or hold - / +">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="FtpLessButton" AutomationProperties.Name="Lower FTP" Content="&#x2212;"/>
        <TextBox x:Name="FtpLabel" Grid.Column="1" Text="AUTO" Style="{StaticResource ValueBox}" ToolTip="Click and type a value, Enter to keep it, Esc to cancel"/>
        <RepeatButton x:Name="FtpMoreButton" Grid.Column="2" AutomationProperties.Name="Raise FTP" Content="+"/>
      </Grid>
      <DockPanel Margin="2,0,0,4">
        <Button x:Name="WPrimeAutoButton" DockPanel.Dock="Right" Height="22" Padding="10,0" AutomationProperties.Name="W' from TPV" ToolTip="Back to the value from TPV" Content="AUTO" FontSize="11"/>
        <TextBlock Text="W' (kJ)" FontSize="12" FontWeight="Bold" VerticalAlignment="Center"/>
      </DockPanel>
      <Grid x:Name="WPrimeRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="AUTO = the W' TPV estimated. - / + forces a value (0.1 kJ steps). Type a value in the middle, or click or hold - / +">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="WPrimeLessButton" AutomationProperties.Name="Lower W'" Content="&#x2212;"/>
        <TextBox x:Name="WPrimeLabel" Grid.Column="1" Text="AUTO" Style="{StaticResource ValueBox}" ToolTip="Click and type a value, Enter to keep it, Esc to cancel"/>
        <RepeatButton x:Name="WPrimeMoreButton" Grid.Column="2" AutomationProperties.Name="Raise W'" Content="+"/>
      </Grid>
      <DockPanel Margin="2,0,0,4">
        <Button x:Name="CpAutoButton" DockPanel.Dock="Right" Height="22" Padding="10,0" AutomationProperties.Name="CP from TPV" ToolTip="Back to the value from TPV" Content="AUTO" FontSize="11"/>
        <TextBlock Text="CP (W'BAL)" FontSize="12" FontWeight="Bold" VerticalAlignment="Center"/>
      </DockPanel>
      <Grid x:Name="CpRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="AUTO = the CP TPV estimated, used for W'bal. - / + forces a value (1 W steps). Type a value in the middle, or click or hold - / +">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="CpLessButton" AutomationProperties.Name="Lower CP" Content="&#x2212;"/>
        <TextBox x:Name="CpLabel" Grid.Column="1" Text="AUTO" Style="{StaticResource ValueBox}" ToolTip="Click and type a value, Enter to keep it, Esc to cancel"/>
        <RepeatButton x:Name="CpMoreButton" Grid.Column="2" AutomationProperties.Name="Raise CP" Content="+"/>
      </Grid>
      <DockPanel Margin="2,0,0,4">
        <Button x:Name="DurAutoButton" DockPanel.Dock="Right" Height="22" Padding="10,0" AutomationProperties.Name="Durability learned" ToolTip="Back to the value learned from your rides" Content="AUTO" FontSize="11"/>
        <TextBlock Text="FATIGUE (% / 1000 kJ)" FontSize="12" FontWeight="Bold" VerticalAlignment="Center"/>
      </DockPanel>
      <Grid x:Name="DurRow" Height="30" Margin="0,0,0,4" Background="Transparent" ToolTip="How much CP and W' fall for each 1000 kJ of the ride, after the first 1000 kJ. AUTO = learned from your own rides. - / + forces a value (0.5 % steps). Type a value in the middle">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="DurLessButton" AutomationProperties.Name="Less fatigue" Content="&#x2212;"/>
        <TextBox x:Name="DurLabel" Grid.Column="1" Text="AUTO" Style="{StaticResource ValueBox}" ToolTip="Click and type a value in %, Enter to keep it, Esc to cancel"/>
        <RepeatButton x:Name="DurMoreButton" Grid.Column="2" AutomationProperties.Name="More fatigue" Content="+"/>
      </Grid>
      <DockPanel Margin="2,0,0,10">
        <Button x:Name="DurResetButton" DockPanel.Dock="Right" Height="22" Padding="8,0" Margin="6,0,0,0" VerticalAlignment="Top" AutomationProperties.Name="Reset learning" ToolTip="Forget what was learned from your rides (click twice)" Content="Reset learning" FontSize="11"/>
        <TextBlock x:Name="DurInfo" FontSize="10" Foreground="#9DBBFF" TextWrapping="Wrap"/>
      </DockPanel>
      <Button x:Name="AllAutoButton" AutomationProperties.Name="All values from TPV" Content="All AUTO (values from TPV)" Height="27" Margin="2,0,2,10"/>
      <TextBlock Text="Click a value to type it (Enter = keep, Esc = cancel). The game loses the keyboard while you type: click back in the game afterwards." FontSize="10" Foreground="#9DBBFF" TextWrapping="Wrap" Margin="2,0,0,8"/>
      <TextBlock Text="W'BAL TIME REFRESH" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Grid x:Name="EmptyRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="How often the time left on W'bal changes. Click or hold">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="EmptyLessButton" AutomationProperties.Name="Refresh time left faster" Content="&#x2212;"/>
        <TextBlock x:Name="EmptyLabel" Grid.Column="1" Text="1 s" FontSize="12" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        <RepeatButton x:Name="EmptyMoreButton" Grid.Column="2" AutomationProperties.Name="Refresh time left slower" Content="+"/>
      </Grid>
      </StackPanel>
      <StackPanel x:Name="TabHud" Visibility="Collapsed"/>
      <StackPanel x:Name="TabOther" Visibility="Collapsed">
      <TextBlock Text="BANNER SIZE" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Grid x:Name="BannerRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="Edit layout: drag the banner to place it">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="BannerLessButton" AutomationProperties.Name="Smaller banner" Content="&#x2212;"/>
        <TextBlock x:Name="BannerLabel" Grid.Column="1" Text="100 %" FontSize="12" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        <RepeatButton x:Name="BannerMoreButton" Grid.Column="2" AutomationProperties.Name="Larger banner" Content="+"/>
      </Grid>
      <TextBlock Text="ROUTE AHEAD" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Grid x:Name="SpanRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="Click or hold">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="SpanLessButton" AutomationProperties.Name="Shorter route view" Content="&#x2212;"/>
        <TextBlock x:Name="SpanLabel" Grid.Column="1" Text="5000 m" FontSize="12" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        <RepeatButton x:Name="SpanMoreButton" Grid.Column="2" AutomationProperties.Name="Longer route view" Content="+"/>
      </Grid>
      <TextBlock Text="VAM REFRESH" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <UniformGrid x:Name="VamRefreshGrid" Rows="1" Columns="5" Height="30" Margin="0,0,0,2">
        <Button Tag="0" AutomationProperties.Name="VAM refresh live" Content="Live" FontSize="11"/>
        <Button Tag="1" AutomationProperties.Name="VAM refresh 1 second" Content="1 s" FontSize="11"/>
        <Button Tag="2" AutomationProperties.Name="VAM refresh 2 seconds" Content="2 s" FontSize="11"/>
        <Button Tag="5" AutomationProperties.Name="VAM refresh 5 seconds" Content="5 s" FontSize="11"/>
        <Button Tag="10" AutomationProperties.Name="VAM refresh 10 seconds" Content="10 s" FontSize="11"/>
      </UniformGrid>
      <Grid x:Name="VamFreeRow" Height="30" Margin="0,0,0,8" Background="Transparent" ToolTip="Click or hold">
        <Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="44"/></Grid.ColumnDefinitions>
        <RepeatButton x:Name="VamSlowerButton" AutomationProperties.Name="VAM refresh faster" Content="&#x2212;"/>
        <TextBlock x:Name="VamRefreshLabel" Grid.Column="1" Text="Live" FontSize="12" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        <RepeatButton x:Name="VamFasterButton" Grid.Column="2" AutomationProperties.Name="VAM refresh slower" Content="+"/>
      </Grid>
      <TextBlock Text="RIDE HIGHLIGHTS" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Button x:Name="HighlightButton" AutomationProperties.Name="Last ride highlights" Content="Last ride highlights" Height="27"/>
      <TextBlock x:Name="HighlightInfo" FontSize="10" Foreground="#9DBBFF" TextWrapping="Wrap" Margin="2,2,0,10" Text="A summary card of each ride, shown when the game writes the ride file. Saved in Documents\TPVirtual\Highlights."/>
      <TextBlock Text="PHONE SCREEN" FontSize="12" FontWeight="Bold" Margin="2,0,0,4"/>
      <Button x:Name="PhoneButton" AutomationProperties.Name="Phone screen" Content="Show on my phone" Height="27"/>
      <Border x:Name="PhonePanel" Visibility="Collapsed" Background="White" CornerRadius="6" Padding="4" HorizontalAlignment="Center" Margin="0,6,0,4">
        <Image x:Name="PhoneQr" Width="170" Height="170" RenderOptions.BitmapScalingMode="NearestNeighbor"/>
      </Border>
      <TextBlock x:Name="PhoneInfo" FontSize="10" Foreground="#9DBBFF" TextWrapping="Wrap" Margin="2,0,0,10"/>
      <Button x:Name="ToggleButton" AutomationProperties.Name="Toggle widget" Content="Hide widget" Height="27"/>
      <Button x:Name="ResetButton" AutomationProperties.Name="Reset score" Content="Reset score + W'bal" Height="27"/>
      <Button x:Name="QuitButton" AutomationProperties.Name="Close widget" Content="Close widget" Height="27"/>
      </StackPanel>
    </StackPanel>
    </ScrollViewer>
    </DockPanel>
  </Border>
</Window>
'@

    [xml]$alertXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Widget alert" AutomationProperties.Name="Widget alert" SizeToContent="WidthAndHeight"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" FontFamily="Segoe UI">
  <Border x:Name="AlertFrame" CornerRadius="10" BorderThickness="2" BorderBrush="Transparent" Background="Transparent">
  <StackPanel Margin="24,8">
    <StackPanel.Effect><DropShadowEffect Color="#000000" BlurRadius="14" ShadowDepth="0" Opacity="1"/></StackPanel.Effect>
    <TextBlock x:Name="AlertLabel" Text="" FontSize="56" FontWeight="Black" HorizontalAlignment="Center"/>
    <TextBlock x:Name="AlertReason" Text="" FontSize="24" FontWeight="Bold" HorizontalAlignment="Center" Margin="0,-4,0,0"/>
    <StackPanel x:Name="AlertSizeButtons" Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,6,0,0" Visibility="Collapsed">
      <Button x:Name="AlertSmaller" Content="&#x2212;" Width="54" Height="34" Margin="4,0" FontSize="20" FontWeight="Bold" Foreground="#FFFFFF" Background="#CC24408F" BorderBrush="#FFFFFF" Cursor="Hand"/>
      <Button x:Name="AlertLarger" Content="+" Width="54" Height="34" Margin="4,0" FontSize="20" FontWeight="Bold" Foreground="#FFFFFF" Background="#CC24408F" BorderBrush="#FFFFFF" Cursor="Hand"/>
    </StackPanel>
  </StackPanel>
  </Border>
</Window>
'@
    $alert = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $alertXaml))
    $alertLabel = $alert.FindName('AlertLabel')
    $alertReason = $alert.FindName('AlertReason')
    $alertFrame = $alert.FindName('AlertFrame')
    $alertSizeButtons = $alert.FindName('AlertSizeButtons')
    # Where the banner goes, as shares of the game window: its center. Size: 1 = default.
    $st.alertX = 0.5
    $st.alertY = 0.28
    $st.alertScale = 1.0
    $alertEditBackground = [Windows.Media.BrushConverter]::new().ConvertFromString('#80101830')
    $alert.add_SourceInitialized({
        $st.alertHwnd = (New-Object Windows.Interop.WindowInteropHelper($alert)).Handle
        # Tool window, layered, no-activate and click-through: it never interferes with the game.
        $style = 0x20 -bor 0x80 -bor 0x80000 -bor 0x8000000 -bor [int64][TpvNative]::GetWindowLongPtr($st.alertHwnd, -20)
        [void][TpvNative]::SetWindowLongPtr($st.alertHwnd, -20, [IntPtr]$style)
    })
    # Friendly enough for any video platform; a different one each time.
    $alertJokes = @{
        'TOO FAST' = @('BRAKES ARE ALLOWED', 'THIS CORNER IS REAL', 'EASY THERE, ROCKET', 'THE GRASS IS WAITING', 'NOT A STRAIGHT LINE!')
        'TOO HARD' = @('EASE OFF, HERO', 'GENTLE ON THE LEVERS', 'SMOOTH IS FAST', 'NOT AN EMERGENCY STOP', "SQUEEZE, DON'T GRAB")
    }
    $st.lastJoke = ''

    # ---------- W'bal phrase, in big under the part of the widget that shows W'bal ----------
    [xml]$phraseXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        Title="Widget phrase" AutomationProperties.Name="Widget phrase" SizeToContent="WidthAndHeight"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" FontFamily="Segoe UI">
  <TextBlock Name="PhraseLabel" Text="" FontSize="30" FontWeight="Black" Margin="12,2">
    <TextBlock.Effect><DropShadowEffect Color="#000000" BlurRadius="12" ShadowDepth="0" Opacity="1"/></TextBlock.Effect>
  </TextBlock>
</Window>
"@
    $phrase = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $phraseXaml))
    $phraseLabel = $phrase.FindName('PhraseLabel')
    $st.phraseHwnd = [IntPtr]::Zero
    $st.phraseWanted = ''
    $st.phraseShown = ''
    $phrase.add_SourceInitialized({
        $st.phraseHwnd = (New-Object Windows.Interop.WindowInteropHelper($phrase)).Handle
        $style = 0x20 -bor 0x80 -bor 0x80000 -bor 0x8000000 -bor [int64][TpvNative]::GetWindowLongPtr($st.phraseHwnd, -20)
        [void][TpvNative]::SetWindowLongPtr($st.phraseHwnd, -20, [IntPtr]$style)
    })
    $phraseLevels = @(
        @{ from = 80; text = 'FRESH LEGS'; brush = (New-FrozenBrush '#68DF31') },
        @{ from = 60; text = 'ALL GOOD... FOR NOW'; brush = (New-FrozenBrush '#B4DC38') },
        @{ from = 40; text = 'STARTING TO STING'; brush = (New-FrozenBrush '#E7C03F') },
        @{ from = 20; text = 'WILL YOU SURVIVE?'; brush = (New-FrozenBrush '#EF8A52') },
        @{ from = -1; text = 'RUNNING ON FUMES'; brush = (New-FrozenBrush '#FF3B30') }
    )
    function Get-WbalPhrase([double]$Percent) {
        foreach ($level in $phraseLevels) { if ($Percent -ge $level.from) { return $level } }
        return $phraseLevels[-1]
    }

    # Shown, hidden and placed once per second, and at once when the level changes.
    function Sync-WbalPhrase {
        if ($st.phraseHwnd -eq [IntPtr]::Zero) { return }
        $wanted = $(if ($st.hidden -or -not $st.display['wbaltalk'] -or $st.dataState -ne 'live') { $null } else { $st.phraseWanted })
        $text = $(if ($wanted) { $wanted.text } else { '' })
        if ($hudHost) {
            $inHud = $st.hudOn -and $st.hudShow[15] -and $hudHost.Visible
            $hudText = $(if ($inHud) { $text } else { '' })
            if ($hudData.PhraseText -ne $hudText) { $hudData.PhraseText = $hudText; if ($wanted) { $hudData.PhraseBrush = $wanted.brush }; Send-HudFrame }
            if ($inHud) { $text = '' }
        }
        if ($st.hudOnly) { $text = '' }
        if ($text -ne $st.phraseShown) {
            $st.phraseShown = $text
            $phraseLabel.Text = $text
            if ($wanted) { $phraseLabel.Foreground = $wanted.brush }
        }
        if (-not $text) { return }
        $phraseHost = $parts[0]
        foreach ($key in 'wbalgauge', 'wbal', 'wbalchart') {
            if (-not $st.display[$key]) { continue }
            $found = $parts | Where-Object { $_.active -and @($_.panel.GetOrder()) -contains $key } | Select-Object -First 1
            if ($found) { $phraseHost = $found; break }
        }
        $hostHwnd = $(if ($phraseHost.id -eq 0) { $st.hwnd } else { $phraseHost.hwnd })
        $phraseLabel.FontSize = 30 * [math]::Max([double]0.7, [math]::Min([double]2, $phraseHost.panel.Zoom))
        $phrase.UpdateLayout()
        $box = Get-WindowBounds $hostHwnd
        $own = Get-WindowBounds $st.phraseHwnd
        $x = [int]($box.Left + (($box.Right - $box.Left) - ($own.Right - $own.Left)) / 2)
        $y = [int]$box.Bottom + 2
        if ($x -ne $own.Left -or $y -ne $own.Top) { [void][TpvNative]::SetWindowPos($st.phraseHwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011) }
    }

    $handle = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $handleXaml))
    $handleButton = $handle.FindName('HandleButton')
    $menu = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $menuXaml))
    $toggleButton = $menu.FindName('ToggleButton')

    function Set-ToolWindow([IntPtr]$Hwnd) {
        # Tool window + no-activate: clicking the menu never takes focus from the game.
        $style = 0x80 -bor 0x8000000 -bor [int64][TpvNative]::GetWindowLongPtr($Hwnd, -20)
        [void][TpvNative]::SetWindowLongPtr($Hwnd, -20, [IntPtr]$style)
    }

    function Get-WindowBounds([IntPtr]$Hwnd) {
        $r = New-Object TpvNative+RECT
        [void][TpvNative]::GetWindowRect($Hwnd, [ref]$r)
        return $r
    }

    # The game's client area in screen pixels and its HUD scale, or $null.
    function Get-GameArea {
        $gw = [TpvHudNative]::FindGameWindow($hudHost.GamePids)
        $ca = $(if ($gw -ne [IntPtr]::Zero) { [TpvHudNative]::ClientArea($gw) } else { $null })
        if (-not $ca -or $ca[2] -lt 200 -or $ca[3] -lt 150) { return $null }
        return @{ x = $ca[0]; y = $ca[1]; w = $ca[2]; h = $ca[3]; k = [math]::Min($ca[3] / 1010, $ca[2] / 1500) }
    }
    # The game's menus during a ride open from its bottom left corner (mouse) or with Esc (ride review) / A (pairing);
    # the game writes nothing about them anywhere readable. So a menu starts when the mouse moves in that corner, or on
    # Esc / A with the game active (clicks on the game never count); it lasts while the mouse keeps moving over the game,
    # until 2 s without any of them.
    # Only moving the mouse over the game does not start one (the user found the HUD shrinking with menus closed).
    function Test-GameMenu {
        $now = [DateTime]::UtcNow
        if ($null -eq $st.gameMenuAt) { $st.gameMenuAt = [DateTime]::MinValue }
        if (-not $st.gameAreaAt -or ($now - $st.gameAreaAt).TotalSeconds -ge 2) { $st.gameArea = Get-GameArea; $st.gameAreaAt = $now }
        $ga = $st.gameArea
        $inMenu = ($now - $st.gameMenuAt).TotalSeconds -lt 2
        $c = New-Object TpvNative+POINT
        [void][TpvNative]::GetCursorPos([ref]$c)
        $moved = $null -ne $st.menuCursor -and ($c.X -ne $st.menuCursor[0] -or $c.Y -ne $st.menuCursor[1])
        $st.menuCursor = @($c.X, $c.Y)
        $onGame = $ga -and $c.X -ge $ga.x -and $c.X -lt $ga.x + $ga.w -and $c.Y -ge $ga.y -and $c.Y -lt $ga.y + $ga.h
        if ($onGame -and $menu.IsVisible -and $st.menuHwnd -ne [IntPtr]::Zero) { $r = Get-WindowBounds $st.menuHwnd; if ($c.X -ge $r.Left -and $c.X -lt $r.Right -and $c.Y -ge $r.Top -and $c.Y -lt $r.Bottom) { $onGame = $false } }
        $corner = $onGame -and $moved -and $c.X -lt $ga.x + $ga.w * 0.2 -and $c.Y -ge $ga.y + $ga.h * 0.75
        # Low bit: pressed since the last look (this runs twice a second).
        $gameActive = @($hudHost.GamePids) -contains [int][TpvHudNative]::ForegroundProcess()
        $key = ''
        foreach ($vk in 0x1B, 0x41) { if (([TpvNative]::GetAsyncKeyState($vk) -band 0x8001) -ne 0 -and $gameActive) { $key = $(if ($vk -eq 0x1B) { 'Esc' } else { 'A' }) } }
        $why = $(if ($key) { "key $key" } elseif ($onGame -and $corner) { 'mouse in the bottom left corner' } elseif ($onGame -and $inMenu -and $moved) { 'mouse moving in the menu' } else { '' })
        if ($why) {
            if (-not $inMenu) { try { "hud game menu $(Get-Date -Format s): $why (cursor $($c.X),$($c.Y), game $($ga.x),$($ga.y) $($ga.w)x$($ga.h))" | Out-File -LiteralPath $logPath -Append -Encoding utf8 } catch { } }
            $st.gameMenuAt = $now
        }
        return ($now - $st.gameMenuAt).TotalSeconds -lt 2
    }
    function Set-MenuPosition {
        if ($st.menuHwnd -eq [IntPtr]::Zero) { return }
        if ($st.menuOverGame) {
            $ga = Get-GameArea
            if ($ga) {
                # Left side under the top panel unless moved (then where it was put, relative to the game).
                $at = $(if ($st.menuGamePos) { $st.menuGamePos } else { @(14, 272) })
                $x = [int]($ga.x + [double]$at[0] * $ga.k); $y = [int]($ga.y + [double]$at[1] * $ga.k)
                $x = [math]::Max($ga.x, [math]::Min($x, $ga.x + $ga.w - 120)); $y = [math]::Max($ga.y, [math]::Min($y, $ga.y + $ga.h - 120))
                $menu.MaxHeight = [math]::Max(200, ($ga.y + $ga.h - $y - 8) / $st.dpi)
                [void][TpvNative]::SetWindowPos($st.menuHwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011)
                return
            }
        }
        $h = Get-WindowBounds $st.handleHwnd
        $m = Get-WindowBounds $st.menuHwnd
        $mw = $m.Right - $m.Left
        $mh = $m.Bottom - $m.Top
        if ($st.menuPos) {
            # Where you put it, kept on the screen it is on.
            $area = [Windows.Forms.Screen]::FromPoint([Drawing.Point]::new([int]$st.menuPos[0] + 20, [int]$st.menuPos[1] + 10)).WorkingArea
            $x = [math]::Max([int]$area.Left, [math]::Min([int]$st.menuPos[0], [int]$area.Right - $mw))
            $y = [math]::Max([int]$area.Top, [math]::Min([int]$st.menuPos[1], [int]$area.Bottom - [math]::Min($mh, 200)))
            [void][TpvNative]::SetWindowPos($st.menuHwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011)
            return
        }
        if ($st.hudOnly) {
            $area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
            [void][TpvNative]::SetWindowPos($st.menuHwnd, [IntPtr](-1), [int]($area.Right - $mw - 8), [int][math]::Max($area.Top, $area.Bottom - $mh - 8), 0, 0, 0x0011)
            return
        }
        $area = [Windows.Forms.Screen]::FromHandle($st.handleHwnd).WorkingArea
        $x = [math]::Max([int]$area.Left, [int]($h.Right - $mw))
        $y = $h.Bottom + 4
        if ($y + $mh -gt $area.Bottom) { $y = $h.Top - $mh - 4 }
        if ($y -lt $area.Top) { $y = [int]$area.Top }
        [void][TpvNative]::SetWindowPos($st.menuHwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011)
    }

    function Set-AttachedPosition {
        $r = Get-WindowBounds $st.hwnd
        [void][TpvNative]::SetWindowPos($st.handleHwnd, [IntPtr](-1), ($r.Right - 27), ($r.Top + 3), 0, 0, 0x0011)
        if ($menu.Visibility -eq 'Visible') {
            if ($st.keepMenu) {
                # Moving the widget raised it: put the menu back on top without moving it.
                [void][TpvNative]::SetWindowPos($st.menuHwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0013)
            } else {
                Set-MenuPosition
            }
        }
    }

    function Set-WidgetPosition([int]$X, [int]$Y) {
        [void][TpvNative]::SetWindowPos($st.hwnd, [IntPtr](-1), $X, $Y, 0, 0, 0x0011)
        Set-AttachedPosition
    }

    function Save-WidgetPosition {
        $r = Get-WindowBounds $st.hwnd
        Write-FileSafely $posPath (@{ x = $r.Left; y = $r.Top } | ConvertTo-Json)
    }

    function Get-GameWindow {
        if ($st.gameHwnd -ne [IntPtr]::Zero -and [TpvNative]::IsWindow($st.gameHwnd)) { return $st.gameHwnd }
        $st.gameHwnd = [IntPtr]::Zero
        $now = Get-Date
        if (($now - $st.gameChecked).TotalSeconds -lt 15) { return [IntPtr]::Zero }
        $st.gameChecked = $now
        $game = Get-Process | Where-Object { $_.ProcessName -match 'TPVirtual|TrainingPeaks' -and $_.ProcessName -notmatch 'Launcher' -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if ($game) { $st.gameHwnd = $game.MainWindowHandle }
        return $st.gameHwnd
    }

    function Get-PlacementArea {
        $gameHwnd = Get-GameWindow
        if ($gameHwnd -ne [IntPtr]::Zero) {
            $g = Get-WindowBounds $gameHwnd
            $rect = New-Object Drawing.Rectangle $g.Left, $g.Top, ($g.Right - $g.Left), ($g.Bottom - $g.Top)
            $area = [Drawing.Rectangle]::Intersect($rect, [Windows.Forms.Screen]::FromHandle($gameHwnd).WorkingArea)
            if (-not $area.IsEmpty) { return $area }
        }
        return [Windows.Forms.Screen]::FromHandle($st.hwnd).WorkingArea
    }

    function Move-WidgetToPreset([string]$Preset) {
        $st.preset = $Preset
        $window.UpdateLayout()
        $area = Get-PlacementArea
        $r = Get-WindowBounds $st.hwnd
        $w = $r.Right - $r.Left
        $h = $r.Bottom - $r.Top
        $margin = 16
        $y = switch ($Preset[0]) {
            'T' { $area.Top + $margin }
            'M' { $area.Top + [int](($area.Height - $h) / 2) }
            default { $area.Bottom - $h - $margin }
        }
        $x = switch ($Preset[1]) {
            'L' { $area.Left + $margin }
            'C' { $area.Left + [int](($area.Width - $w) / 2) }
            default { $area.Right - $w - $margin }
        }
        Set-WidgetPosition $x $y
        Save-WidgetPosition
        Save-WidgetSettings
    }

    function Switch-WidgetVisibility {
        $st.hidden = -not $st.hidden
        $toggleButton.Content = $(if ($st.hidden) { 'Show widget' } else { 'Hide widget' })
        Update-PanelVisibility
    }

    function Test-SideHidden {
        if ($st.hidden -or $st.hudOnly) { return $true }
        return [bool]($st.hudOn -and -not $st.hudSideWidgets -and -not $st.move -and $hudHost.Visible)
    }
    function Update-PanelVisibility {
        # Hide the content only: the windows stay in place and clicks still pass through them.
        $hideAll = Test-SideHidden
        foreach ($part in $parts) {
            if (-not $part.active) { continue }
            $show = (-not $hideAll) -and ($st.move -or $part.panel.VisibleCount -gt 0)
            $part.root.Visibility = $(if ($show) { 'Visible' } else { 'Hidden' })
        }
    }
    $displayItems = @(
        @{ group = 'GAUGES'; key = 'wbalgauge'; label = "W'bal" },
        @{ group = 'GAUGES'; key = 'wbaldetails'; label = "W'bal details" },
        @{ group = 'GAUGES'; key = 'powerdial'; label = 'Power' },
        @{ group = 'GAUGES'; key = 'draftdial'; label = 'Draft / brake' },
        @{ group = 'GAUGES'; key = 'winddial'; label = 'Wind' },
        @{ group = 'POWER'; key = 'wbal'; label = "W'bal bar" },
        @{ group = 'POWER'; key = 'wbalmin'; label = "W'bal min" },
        @{ group = 'POWER'; key = 'wdrop'; label = "W'bal drop" },
        @{ group = 'POWER'; key = 'wbaltalk'; label = "W'bal phrases" },
        @{ group = 'POWER'; key = 'power30'; label = 'Power 30s' },
        @{ group = 'POWER'; key = 'wkg'; label = 'W/kg 30s' },
        @{ group = 'POWER'; key = 'intensity'; label = 'Intensity / NP' },
        @{ group = 'POWER'; key = 'vi'; label = 'Variability' },
        @{ group = 'POWER'; key = 'kjftp'; label = 'Work above FTP' },
        @{ group = 'POWER'; key = 'zones'; label = 'Time in zones' },
        @{ group = 'POWER'; key = 'bests'; label = 'Best efforts' },
        @{ group = 'POWER'; key = 'best30'; label = '30-day bests' },
        @{ group = 'POWER'; key = 'bestparty'; label = 'Record confetti' },
        @{ group = 'POWER'; key = 'highlights'; label = 'Ride highlights at the end' },
        @{ group = 'POWER'; key = 'coast'; label = 'Coasting' },
        @{ group = 'BRAKING + DRAFT'; key = 'draft'; label = 'Draft' },
        @{ group = 'BRAKING + DRAFT'; key = 'brake'; label = 'Brake' },
        @{ group = 'BRAKING + DRAFT'; key = 'score'; label = 'Braking score' },
        @{ group = 'BRAKING + DRAFT'; key = 'coach'; label = 'Next corner' },
        @{ group = 'BRAKING + DRAFT'; key = 'missed'; label = 'Missed brakes' },
        @{ group = 'BRAKING + DRAFT'; key = 'alerts'; label = 'Too fast / hard' },
        @{ group = 'BRAKING + DRAFT'; key = 'jokes'; label = 'Funny brake text' },
        @{ group = 'RACE + ROUTE'; key = 'ahead'; label = 'Ahead' },
        @{ group = 'RACE + ROUTE'; key = 'behind'; label = 'Behind' },
        @{ group = 'RACE + ROUTE'; key = 'climb'; label = 'Next climb' },
        @{ group = 'RACE + ROUTE'; key = 'vam'; label = 'VAM 30s' },
        @{ group = 'RACE + ROUTE'; key = 'segment'; label = 'Lap / climb' },
        @{ group = 'RACE + ROUTE'; key = 'key'; label = 'Finish / point' },
        @{ group = 'GRAPHS'; key = 'wbalchart'; label = "W'bal" },
        @{ group = 'GRAPHS'; key = 'powerchart'; label = 'Power' },
        @{ group = 'GRAPHS'; key = 'routechart'; label = 'Route' },
        @{ group = 'TACTICS'; key = 'attack'; label = 'Attacks' },
        @{ group = 'TACTICS'; key = 'groups'; label = 'Groups ahead / behind' },
        @{ group = 'TACTICS'; key = 'pull'; label = 'Time at the front' },
        @{ group = 'TACTICS'; key = 'team'; label = 'Teammates' },
        @{ group = 'GAME HUD'; key = 'hud'; label = 'Game HUD layout (full window)' },
        @{ group = 'MUSIC'; key = 'music'; label = 'Music controls' },
        @{ group = 'MUSIC'; key = 'musictitle'; label = 'Song title' }
    )
    if (-not $hudFeature) { $displayItems = @($displayItems | Where-Object { $_.key -ne 'hud' }) }

    function Update-SizeLabel { $scaleLabel.Text = "$([int]$parts[0].width) x $([int]$parts[0].height)" }

    function Get-MouseScreen {
        $c = New-Object TpvNative+POINT
        [void][TpvNative]::GetCursorPos([ref]$c)
        return [Windows.Point]::new($c.X, $c.Y)
    }

    function Get-PartOf($Sender) {
        foreach ($candidate in $parts) { if ([object]::ReferenceEquals($candidate.window, $Sender)) { return $candidate } }
        return $null
    }

    function Get-PartAt([Windows.Point]$Screen) {
        foreach ($candidate in $parts) {
            if (-not $candidate.active) { continue }
            $r = Get-WindowBounds $candidate.hwnd
            if ($Screen.X -ge $r.Left -and $Screen.X -lt $r.Right -and $Screen.Y -ge $r.Top -and $Screen.Y -lt $r.Bottom) { return $candidate }
        }
        return $null
    }

    function Get-PartChromeHeight($Part) {
        # The title bar of a separate part only exists while editing.
        if ($Part.id -gt 0 -and $st.move) { return $Part.chromeH + 24 }
        return $Part.chromeH
    }

    function Set-PartSize($Part, [double]$Width, [double]$Height) {
        $area = [Windows.Forms.Screen]::FromHandle($Part.hwnd).WorkingArea
        $Part.width = [math]::Round([math]::Max([double]$Part.minW, [math]::Min([double]($area.Width / $st.dpi), $Width)))
        $Part.height = [math]::Round([math]::Max([double]$Part.minH, [math]::Min([double]($area.Height / $st.dpi), $Height)))
        $Part.window.Width = $Part.width
        $Part.window.Height = $Part.height
    }

    function Resize-WidgetParts([double]$Factor) {
        foreach ($part in $parts) { if ($part.active) { Set-PartSize $part ($part.width * $Factor) ($part.height * $Factor) } }
        Update-SizeLabel
        # Keep the menu still so that repeated clicks on + or - stay on the button.
        $st.keepMenu = $true
        try { Set-DisplayLayout } finally { $st.keepMenu = $false }
    }

    function Set-FittedHeight {
        foreach ($part in $parts) {
            if (-not $part.active) { continue }
            $part.panel.Refresh()
            $part.window.UpdateLayout()
            Set-PartSize $part $part.width ($part.panel.FitHeight($part.width - $part.chromeW) + (Get-PartChromeHeight $part))
        }
        Update-SizeLabel
        $st.keepMenu = $true
        try { Set-DisplayLayout } finally { $st.keepMenu = $false }
    }

    function Show-Part($Part) {
        $Part.active = $true
        $Part.window.Show()
        if (-not $Part.width) { $Part.width = 320 }
        if (-not $Part.height) { $Part.height = 240 }
        Set-PartSize $Part $Part.width $Part.height
        if ($null -eq $Part.x -or $null -eq $Part.y) {
            # A new part opens in the first free spot around the existing windows.
            $area = [Windows.Forms.Screen]::FromHandle($st.hwnd).WorkingArea
            $pw = [int]($Part.width * $st.dpi)
            $ph = [int]($Part.height * $st.dpi)
            $others = New-Object System.Collections.ArrayList
            foreach ($other in $parts) { if ($other.active -and $other.id -ne $Part.id) { [void]$others.Add((Get-WindowBounds $other.hwnd)) } }
            $spots = New-Object System.Collections.ArrayList
            foreach ($o in $others) {
                [void]$spots.Add([int[]]@(($o.Right + 8), $o.Top))
                [void]$spots.Add([int[]]@(($o.Left - $pw - 8), $o.Top))
                [void]$spots.Add([int[]]@($o.Left, ($o.Bottom + 8)))
                [void]$spots.Add([int[]]@($o.Left, ($o.Top - $ph - 8)))
            }
            $Part.x = [int]$area.Left + 16
            $Part.y = [int]$area.Top + 16
            foreach ($spot in $spots) {
                if ($spot[0] -lt $area.Left -or $spot[1] -lt $area.Top -or $spot[0] + $pw -gt $area.Right -or $spot[1] + $ph -gt $area.Bottom) { continue }
                $free = $true
                foreach ($o in $others) {
                    if ($spot[0] -lt $o.Right -and $spot[0] + $pw -gt $o.Left -and $spot[1] -lt $o.Bottom -and $spot[1] + $ph -gt $o.Top) { $free = $false; break }
                }
                if ($free) { $Part.x = $spot[0]; $Part.y = $spot[1]; break }
            }
        }
        [void][TpvNative]::SetWindowPos($Part.hwnd, [IntPtr](-1), [int]$Part.x, [int]$Part.y, 0, 0, 0x0011)
        $Part.bar.Visibility = $(if ($st.move) { 'Visible' } else { 'Collapsed' })
        Set-ClickThrough (-not $st.move) $Part.hwnd
        $Part.root.BorderBrush = $(if ($st.move) { $moveBrush } else { $panelBorder })
    }

    function Set-PartsOnScreen {
        foreach ($part in $parts) {
            if ($part.id -eq 0 -or -not $part.active) { continue }
            $r = Get-WindowBounds $part.hwnd
            $area = [Windows.Forms.Screen]::FromHandle($part.hwnd).WorkingArea
            $x = [math]::Max([int]$area.Left, [math]::Min([int]($area.Right - ($r.Right - $r.Left)), [int]$r.Left))
            $y = [math]::Max([int]$area.Top, [math]::Min([int]($area.Bottom - ($r.Bottom - $r.Top)), [int]$r.Top))
            if ($x -ne $r.Left -or $y -ne $r.Top) { [void][TpvNative]::SetWindowPos($part.hwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011) }
        }
    }

    function Update-PartButtons {
        foreach ($button in $partsGrid.Children) {
            $on = ([int]$button.Tag -eq $st.partCount)
            $button.FontWeight = $(if ($on) { 'Bold' } else { 'Normal' })
            $button.Foreground = $(if ($on) { $partActiveBrush } else { $moveBrush })
        }
    }

    function Set-PartCount([int]$Count) {
        $st.partCount = [math]::Max(1, [math]::Min(3, $Count))
        foreach ($part in $parts) {
            if ($part.id -eq 0) { continue }
            if ($part.id -lt $st.partCount) {
                if (-not $part.active) { Show-Part $part }
            } elseif ($part.active) {
                # Closing a part never loses a block: they all return to the main part.
                $part.panel.MoveAllTo($blocks)
                $part.active = $false
                $part.window.Hide()
            }
        }
        Update-PartButtons
        Set-DisplayLayout
        Save-WidgetSettings
    }

    function Clear-Confirm {
        if (-not $st.confirm) { return }
        $st.confirm.button.Content = $st.confirm.label
        $st.confirm.button.Foreground = $moveBrush
        $st.confirm = $null
    }

    function Test-Confirmed($Button) {
        $now = Get-Date
        $same = $st.confirm -and [object]::ReferenceEquals($st.confirm.button, $Button) -and $now -lt $st.confirm.until
        Clear-Confirm
        if ($same) { return $true }
        $st.confirm = @{ button = $Button; label = $Button.Content; until = $now.AddSeconds(4) }
        $Button.Content = 'Click again to confirm'
        $Button.Foreground = $partActiveBrush
        return $false
    }

    function Get-SnapOffset([int]$Low, [int]$High, [int[]]$LowTargets, [int[]]$HighTargets) {
        $best = 0
        $distance = [int](13 * $st.dpi)
        foreach ($t in $LowTargets) { $delta = $t - $Low; if ([math]::Abs($delta) -lt $distance) { $best = $delta; $distance = [math]::Abs($delta) } }
        foreach ($t in $HighTargets) { $delta = $t - $High; if ([math]::Abs($delta) -lt $distance) { $best = $delta; $distance = [math]::Abs($delta) } }
        return $best
    }

    function Set-PartSnapped($Part) {
        # A window dropped near a screen edge or another part lines up with it.
        $r = Get-WindowBounds $Part.hwnd
        $area = [Windows.Forms.Screen]::FromHandle($Part.hwnd).WorkingArea
        $gap = [int](6 * $st.dpi)
        $lefts = @([int]$area.Left); $rights = @([int]$area.Right); $tops = @([int]$area.Top); $bottoms = @([int]$area.Bottom)
        foreach ($other in $parts) {
            if (-not $other.active -or $other.id -eq $Part.id) { continue }
            $o = Get-WindowBounds $other.hwnd
            $lefts += @([int]$o.Left, [int]($o.Right + $gap)); $rights += @([int]$o.Right, [int]($o.Left - $gap))
            $tops += @([int]$o.Top, [int]($o.Bottom + $gap)); $bottoms += @([int]$o.Bottom, [int]($o.Top - $gap))
        }
        $dx = Get-SnapOffset $r.Left $r.Right $lefts $rights
        $dy = Get-SnapOffset $r.Top $r.Bottom $tops $bottoms
        if ($dx -ne 0 -or $dy -ne 0) { [void][TpvNative]::SetWindowPos($Part.hwnd, [IntPtr](-1), ($r.Left + $dx), ($r.Top + $dy), 0, 0, 0x0011) }
    }

    function Complete-LayoutEdit {
        if (-not $st.edit) { return }
        $e = $st.edit
        $st.edit = $null
        $e.source.window.ReleaseMouseCapture()
        if ($e.kind -eq 'block') {
            $e.part.panel.EndDrag()
            Update-PanelVisibility
        } elseif ($e.kind -eq 'stretch') {
            $e.part.panel.EndStretch()
        } else {
            $e.part.width = [math]::Round($e.part.window.ActualWidth)
            $e.part.height = [math]::Round($e.part.window.ActualHeight)
            $e.part.window.Width = $e.part.width
            $e.part.window.Height = $e.part.height
            if ($e.part.id -eq 0) {
                $st.preset = $null
                Update-SizeLabel
                Save-WidgetPosition
            }
        }
        Save-WidgetSettings
    }

    function Get-EditZone($Target, $Point) {
        $zone = ''
        if ($Point.Y -lt 9) { $zone += 'T' } elseif ($Point.Y -gt $Target.ActualHeight - 9) { $zone += 'B' }
        if ($Point.X -lt 9) { $zone += 'L' } elseif ($Point.X -gt $Target.ActualWidth - 9) { $zone += 'R' }
        return $zone
    }

    # Same kind in this part first, then same kind in another part, then any block here.
    function Switch-GraphPair($Part, [Windows.Point]$Point) {
        $graphKey = $Part.panel.GraphKeyAt($Point)
        if (-not $graphKey) { return }
        $paired = $Part.panel.ToggleBeside($graphKey, $true)
        if (-not $paired) {
            foreach ($otherPart in $parts) {
                if (-not $otherPart.active -or $otherPart.id -eq $Part.id) { continue }
                $otherGraph = $otherPart.panel.FreeGraphKey($graphKey)
                if (-not $otherGraph) { continue }
                $otherPart.panel.MoveBlockTo($otherGraph, $Part.panel)
                $paired = $Part.panel.ToggleBeside($graphKey, $true)
                break
            }
        }
        if (-not $paired) { $paired = $Part.panel.ToggleBeside($graphKey, $false) }
        if ($paired) { Save-WidgetSettings } else { $ui.RiderText.Text = 'Check a second gauge or graph in the menu' }
    }

    function Switch-EditMode {
        $st.move = -not $st.move
        Complete-LayoutEdit
        $st.editSeen = Get-Date
        foreach ($part in $parts) {
            if (-not $part.active) { continue }
            Set-ClickThrough (-not $st.move) $part.hwnd
            $part.panel.HideBadge()
            $part.root.BorderBrush = $(if ($st.move) { $moveBrush } else { $panelBorder })
            $part.window.Cursor = $null
            if ($part.bar) { $part.bar.Visibility = $(if ($st.move) { 'Visible' } else { 'Collapsed' }) }
        }
        $editButton.Content = $(if ($st.move) { 'Finish editing' } else { 'Edit layout' })
        Update-PanelVisibility
        Update-DataOpacity
        if ($st.move) { $ui.RiderText.Text = 'EDIT: drag the corner of a block or - / + = its size | x = remove | double-click = full row | right-click = 2 per line | Esc' } else { Show-BrakeScore }
        Show-AlertPreview $st.move
    }

    function Update-VamRefreshButtons {
        foreach ($button in $vamRefreshGrid.Children) {
            $on = ([double]$button.Tag -eq [double]$st.vamRefresh)
            $button.FontWeight = $(if ($on) { 'Bold' } else { 'Normal' })
            $button.Foreground = $(if ($on) { $partActiveBrush } else { $moveBrush })
        }
        $vamRefreshLabel.Text = $(if ($st.vamRefresh -le 0) { 'Live' } else { ([double]$st.vamRefresh).ToString('0.#', [Globalization.CultureInfo]::InvariantCulture) + ' s' })
    }

    # 100 m steps up to 1000 m, 250 m up to 3000 m, 500 m up to 10 000 m, then 1000 m up to 20 000 m.
    function Step-RouteSpan([int]$Direction) {
        $v = [double]$st.routeSpan
        $steps = @(@(1000, 100), @(3000, 250), @(10000, 500), @(20000, 1000))
        if ($Direction -gt 0) {
            $size = 1000; foreach ($pair in $steps) { if ($v -lt $pair[0]) { $size = $pair[1]; break } }
            $next = ([math]::Floor($v / $size + 0.000001) + 1) * $size
        } else {
            $size = 1000; foreach ($pair in $steps) { if ($v -le $pair[0]) { $size = $pair[1]; break } }
            $next = ([math]::Ceiling($v / $size - 0.000001) - 1) * $size
        }
        Set-RouteSpan $next
    }

    # Live, then half seconds up to 5 s, then whole seconds up to 30 s.
    function Set-EmptyRefresh([double]$Seconds) {
        $st.emptyRefresh = [math]::Max(0.0, [math]::Min(30.0, $Seconds))
        $st.emptyAt = $null
        $emptyLabel.Text = $(if ($st.emptyRefresh -le 0) { 'Live' } else { ([double]$st.emptyRefresh).ToString('0.#', [Globalization.CultureInfo]::InvariantCulture) + ' s' })
    }

    function Step-EmptyRefresh([int]$Direction) {
        $v = [double]$st.emptyRefresh
        if ($Direction -gt 0) {
            $next = $(if ($v -lt 5) { [math]::Floor($v * 2 + 0.000001) / 2 + 0.5 } else { [math]::Floor($v + 0.000001) + 1 })
        } else {
            $next = $(if ($v -le 5) { [math]::Ceiling($v * 2 - 0.000001) / 2 - 0.5 } else { [math]::Ceiling($v - 0.000001) - 1 })
        }
        Set-EmptyRefresh $next
    }

    function Set-RouteSpan([double]$Meters) {
        $st.routeSpan = [math]::Max(500, [math]::Min(20000, [math]::Round($Meters)))
        $routeChart.Ahead = $st.routeSpan
        $text = ([int]$st.routeSpan).ToString([Globalization.CultureInfo]::InvariantCulture)
        $spanLabel.Text = "$text m"
        $ui.RouteChartTitle.Text = "ROUTE  $text M"
        # The profile is rebuilt for the new distance at the next update.
        $st.routeKey = $null
        $st.roadVersion = -1
    }

    function Set-VamRefresh([double]$Seconds) {
        $st.vamRefresh = [math]::Max([double]0, [math]::Min([double]60, $Seconds))
        $st.vamShownAt = $null
        Update-VamRefreshButtons
    }

    # Half-second steps up to 10 s, then one-second steps up to 60 s.
    function Step-VamRefresh([int]$Direction) {
        $v = [double]$st.vamRefresh
        if ($Direction -gt 0) {
            $next = $(if ($v -lt 10) { [math]::Floor($v * 2 + 0.000001) / 2 + 0.5 } else { [math]::Floor($v + 0.000001) + 1 })
        } else {
            $next = $(if ($v -le 10) { [math]::Ceiling($v * 2 - 0.000001) / 2 - 0.5 } else { [math]::Ceiling($v - 0.000001) - 1 })
        }
        Set-VamRefresh $next
    }

    $st.ftpForced = 0.0
    $st.ownFtpEstimate = $null
    $st.wForced = 0.0
    $st.cpForced = 0.0
    # Durability: -1 = AUTO (learned from your rides), else a fraction per 1000 kJ. durability.json is personal.
    $st.durForced = -1.0
    $st.hudShow = [bool[]]@($true, $true, $true, $true, $true, $true, $true, $true, $true, $true, $true, $true, $false, $false, $true, $true, $true, $true, $true)
    $st.hudSize = [double[]](@(1.0) * $hudCount)
    $st.hudOffX = [double[]]::new($hudCount); $st.hudOffY = [double[]]::new($hudCount); $st.hudW = [double[]](@(1.0) * $hudCount); $st.hudH = [double[]](@(1.0) * $hudCount)
    $st.hudStats = [string[]]@('time', 'ride', 'dist', 'speed', 'climb', 'avgspeed', 'tss', 'work')
    $st.hudStrip = [string[]]@('next', 'draft', 'wkg', 'brake', 'torque', 'headwind', 'zone', 'ahead', 'behind', '', '', '', '', '', '', '')
    $st.hudSat = $true
    $st.hudInfoOff = [string[]]@()
    $st.hudBarsOff = [string[]]@()
    $st.hudSideWidgets = $true
    $st.hudOnly = [bool]$HudOnly
    $st.sideHiddenNow = $false
    # ---- 30-day power bests, from the game's ride files on this PC ----
    $bests = New-Object TpvBests
    $bestTracker = New-Object TpvBestTracker
    $st.bestsCache = Join-Path $PSScriptRoot 'power-bests.txt'
    $st.sessionBest = New-Object 'double[]' 5
    $st.rideMax = New-Object 'double[]' 5
    $st.inRecord = New-Object 'bool[]' 5
    $st.recordFrom = New-Object 'double[]' 5
    $st.recordParty = New-Object 'int[]' 5
    $st.party = $null
    $st.partyId = 0
    $st.partyShown = $false
    $st.bestGameTime = $null
    $st.bestsScanAt = Get-Date
    $bestNames = @('5 S', '30 S', '1 MIN', '5 MIN', '20 MIN')
    $bests.Start([Environment]::GetFolderPath('MyDocuments'), $st.bestsCache, 30)
    function Get-Best30([int]$i) { return [math]::Max([double]$bests.Best[$i], [double]$st.sessionBest[$i]) }
    function Update-PowerRecords([double]$Power) {
        $bestTracker.Feed($Power)
        $cur = $bestTracker.Current()
        for ($i = 0; $i -lt 5; $i++) {
            $v = [double]$cur[$i]
            if ([double]::IsNaN($v)) { continue }
            if ($v -gt $st.rideMax[$i]) { $st.rideMax[$i] = $v }
            $ref = Get-Best30 $i
            if ($v -gt $ref + 0.5) {
                $st.sessionBest[$i] = $v
                $crossing = -not $st.inRecord[$i]
                if ($crossing) { $st.inRecord[$i] = $true; $st.recordFrom[$i] = $ref }
                # Only a real history is beaten (never on the very first ride), and once per effort.
                if ($bests.Done -and $bests.Rides -gt 0 -and $st.recordFrom[$i] -gt 0) {
                    if ($crossing -or ($st.party -and $st.recordParty[$i] -eq $st.party.id)) { Add-RecordToParty $i $v $st.recordFrom[$i] }
                }
            } elseif ($v -lt $ref - 0.5) {
                $st.inRecord[$i] = $false
            }
        }
    }
    function Add-RecordToParty([int]$i, [double]$Watts, [double]$From) {
        $now = Get-Date
        $p = $st.party
        if (-not $p) {
            $st.partyId++
            $p = @{ id = $st.partyId; items = [ordered]@{}; startedAt = $now; updatedAt = $now; burst = $true }
            $st.party = $p
        }
        if (-not $p.items.Contains($bestNames[$i])) { $p.burst = $true }
        $p.items[$bestNames[$i]] = @{ watts = [int][math]::Round($Watts); gain = [int][math]::Round($Watts - $From) }
        $p.updatedAt = $now
        $st.recordParty[$i] = $p.id
    }
    function Get-PartyLines {
        return @(foreach ($k in $st.party.items.Keys) { $r = $st.party.items[$k]; "$k  $($r.watts) W  (+$($r.gain) W)" })
    }
    function Update-RecordParty {
        $p = $st.party
        if ($p -and (((Get-Date) - $p.updatedAt).TotalSeconds -gt 6 -or ((Get-Date) - $p.startedAt).TotalSeconds -gt 20)) { $st.party = $null; $p = $null }
        $show = $p -and $st.display['bestparty'] -and -not $st.hidden
        if (-not $show) {
            if ($st.partyShown) { $party.Hide(); $st.partyShown = $false }
            return
        }
        $partyLines.Text = (Get-PartyLines) -join "`n"
        if (-not $st.partyShown) {
            $party.Show()
            $st.partyShown = $true
            $area = Get-PlacementArea
            $r = Get-WindowBounds $st.partyHwnd
            $x = [int]($area.Left + $area.Width / 2 - ($r.Right - $r.Left) / 2)
            $y = [int]($area.Top + 0.32 * $area.Height - ($r.Bottom - $r.Top) / 2)
            [void][TpvNative]::SetWindowPos($st.partyHwnd, [IntPtr](-1), $x, [math]::Max([int]$area.Top, $y), 0, 0, 0x0011)
        }
        if ($p.burst) { $p.burst = $false; $party.UpdateLayout(); $confetti.Burst() }
    }
    function Update-Best30Display {
        $cur = $bestTracker.Current()
        $inv = [Globalization.CultureInfo]::InvariantCulture
        for ($i = 0; $i -lt 5; $i++) {
            $ref = Get-Best30 $i
            $box = $ui["Best30Text$($i + 1)"]
            if ($ref -le 0) { $box.Text = '--'; $ui["Best30Fill$($i + 1)"].Width = 0; $ui["Best30Ride$($i + 1)"].Text = ''; $ui["Best30Ref$($i + 1)"].Text = '--'; $ui["Best30Now$($i + 1)"].Visibility = 'Collapsed'; continue }
            $when = $(if ($st.sessionBest[$i] -ge [double]$bests.Best[$i] -and $st.sessionBest[$i] -gt 0) { 'today' } else { $bests.BestDate[$i].ToString('d MMM', $inv) })
            $ride = $(if ($st.rideMax[$i] -gt 0) { "  |  ride $([int][math]::Round(100 * $st.rideMax[$i] / $ref)) %" } else { '' })
            $now = $(if (-not [double]::IsNaN([double]$cur[$i])) { "  |  now $([int][math]::Round(100 * $cur[$i] / $ref)) %" } else { '' })
            $box.Text = "$([int][math]::Round($ref)) W  |  $when$ride$now"
            $box.Foreground = $(if ($st.inRecord[$i] -and $st.recordFrom[$i] -gt 0) { $recordBrush } else { $valueWhite })
            # The gauge: filled to this ride's best in % of the 30-day best (gold at a new best), white mark = now.
            $n = $i + 1
            $tw = [double]$ui["Best30Track$n"].ActualWidth
            $rp = $(if ($st.rideMax[$i] -gt 0) { $st.rideMax[$i] / $ref } else { 0 })
            $ui["Best30Fill$n"].Width = [math]::Max(0, $tw * [math]::Min(1, $rp))
            $ui["Best30Fill$n"].Background = $(if ($rp -ge 0.995) { $recordBrush } else { $best30FillBrush })
            $ui["Best30Ride$n"].Text = $(if ($st.rideMax[$i] -gt 0) { "$([int][math]::Round($st.rideMax[$i])) W  $([int][math]::Round(100 * $rp)) %" } else { '' })
            $ui["Best30Ride$n"].Foreground = $(if ($rp -ge 0.995) { $best30DarkBrush } else { $valueWhite })
            $ui["Best30Ref$n"].Text = "$([int][math]::Round($ref)) W  $when"
            if (-not [double]::IsNaN([double]$cur[$i]) -and $tw -gt 0) {
                $ui["Best30Now$n"].Margin = [Windows.Thickness]::new([math]::Max(0, $tw * [math]::Min(1, $cur[$i] / $ref) - 1.5), 0, 0, 0)
                $ui["Best30Now$n"].Visibility = 'Visible'
            } else { $ui["Best30Now$n"].Visibility = 'Collapsed' }
        }
        $ui.Best30Note.Text = $(if (-not $bests.Done) { 'reading your rides...' } elseif ($bests.Error) { 'ride files unreadable' } elseif ($bests.Rides -eq 0) { 'no ride in 30 days yet' } else { "$($bests.Rides) rides" })
    }
    $recordBrush = New-FrozenBrush '#FFD54A'
    # ---- the next climb's profile, under NEXT CLIMB: one 50 m slice per slope colour, white line = you while on it ----
    $st.climbKey = ''
    $climbBrushes = @(@(3, '#68DF31'), @(6, '#FFD54A'), @(9, '#EF8A52'), @(12, '#E5484D'), @(999, '#A23BEC')) | ForEach-Object { @{ max = $_[0]; brush = (New-FrozenBrush $_[1]) } }
    function Get-ClimbBrush([double]$Slope) { foreach ($c in $climbBrushes) { if ($Slope -lt $c.max) { return $c.brush } }; return $climbBrushes[-1].brush }
    function New-ClimbProfileImage($Slopes, [int]$From, [int]$To, [double]$Size, [double]$Position) {
        $w = 300.0; $h = 40.0
        $n = $To - $From + 1
        $e = New-Object 'double[]' ($n + 1)
        for ($i = 0; $i -lt $n; $i++) { $sl = $(if ($Slopes.ContainsKey($From + $i)) { [double]$Slopes[$From + $i] } else { 0 }); $e[$i + 1] = $e[$i] + $sl * $Size / 100 }
        $lo = ($e | Measure-Object -Minimum).Minimum; $hi = ($e | Measure-Object -Maximum).Maximum
        $range = [math]::Max(15, $hi - $lo)
        $group = New-Object Windows.Media.DrawingGroup
        $dc = $group.Open()
        $dc.DrawRectangle([Windows.Media.Brushes]::Transparent, $null, [Windows.Rect]::new(0, 0, $w, $h))
        $line = New-Object Windows.Media.StreamGeometry
        $lc = $line.Open()
        for ($i = 0; $i -lt $n; $i++) {
            $x0 = $w * $i / $n; $x1 = $w * ($i + 1) / $n
            $y0 = $h - 2 - ($h - 6) * ($e[$i] - $lo) / $range; $y1 = $h - 2 - ($h - 6) * ($e[$i + 1] - $lo) / $range
            $g = New-Object Windows.Media.StreamGeometry
            $c = $g.Open()
            $c.BeginFigure([Windows.Point]::new($x0, $h), $true, $true)
            $c.LineTo([Windows.Point]::new($x0, $y0), $false, $false); $c.LineTo([Windows.Point]::new($x1, $y1), $false, $false); $c.LineTo([Windows.Point]::new($x1, $h), $false, $false)
            $c.Close(); $g.Freeze()
            $sl = $(if ($Slopes.ContainsKey($From + $i)) { [double]$Slopes[$From + $i] } else { 0 })
            $dc.DrawGeometry((Get-ClimbBrush $sl), $null, $g)
            if ($i -eq 0) { $lc.BeginFigure([Windows.Point]::new($x0, $y0), $false, $false) }
            $lc.LineTo([Windows.Point]::new($x1, $y1), $true, $true)
        }
        $lc.Close(); $line.Freeze()
        $dc.DrawGeometry($null, (New-Object Windows.Media.Pen([Windows.Media.Brushes]::White, 1.2)), $line)
        $at = $Position - $From * $Size
        if ($at -ge 0 -and $at -le $n * $Size) {
            $x = $w * $at / ($n * $Size)
            $dc.DrawRectangle([Windows.Media.Brushes]::White, $null, [Windows.Rect]::new([math]::Max(0, $x - 1.5), 0, 3, $h))
        }
        $dc.Close(); $group.Freeze()
        $img = New-Object Windows.Media.DrawingImage($group); $img.Freeze()
        return $img
    }
    # The next climb for the game HUD (module 18): plain numbers, the HUD formats them.
    $st.hudP30 = 0.0
    $st.hudClimbEtaKey = ''; $st.hudClimbEta = [double]::NaN
    function Set-HudClimb($RouteData, $Climb, [double]$Position) {
        if (-not $hudData) { return }
        if (-not $RouteData -or -not $Climb -or $Climb.status -ne 'found' -or -not $Climb.ContainsKey('from')) { $hudData.ClimbOn = $false; return }
        $size = [double]$RouteData.bucket
        $k0 = [int][math]::Round([double]$Climb.from / $size); $k1 = [int][math]::Round([double]$Climb.to / $size) - 1
        if ($k1 -lt $k0 -or $size -le 0) { $hudData.ClimbOn = $false; return }
        $n = $k1 - $k0 + 1
        $sl = New-Object 'double[]' $n
        for ($k = $k0; $k -le $k1; $k++) { $sl[$k - $k0] = $(if ($RouteData.slopes.ContainsKey($k)) { [double]$RouteData.slopes[$k] } else { 0.0 }) }
        $in = [bool]$Climb.inClimb
        $done = $(if ($in) { [math]::Max(0.0, [math]::Min($n * $size, $Position - $k0 * $size)) } else { 0.0 })
        $i0 = [int][math]::Min($n - 1, [math]::Floor($done / $size))
        $max = 0.0; for ($i = $i0; $i -lt $n; $i++) { if ($sl[$i] -gt $max) { $max = $sl[$i] } }
        $next = [double]::NaN
        if ($in) {
            $sum = 0.0; $len = 0.0; $at = $done
            while ($len -lt 200 -and $at -lt $n * $size) { $i = [int][math]::Floor($at / $size); $part = [math]::Min(200 - $len, ($i + 1) * $size - $at); $sum += $sl[$i] * $part; $len += $part; $at += $part }
            if ($len -gt 0) { $next = $sum / $len }
        }
        # Time to the top at the 30 s power: v from P = v * m g (slope + rolling) + 0.5 CdA rho v^3, slice by slice.
        $mass = [double]$st.coach.mass; $watts = [double]$st.hudP30
        $eta = [double]::NaN
        if ($mass -gt 30 -and $watts -ge 80) {
            $key = "$k0|$k1|$([int]($done / 25))|$([int]($watts / 5))|$([int]$mass)"
            if ($key -ne $st.hudClimbEtaKey) {
                $t = 0.0
                for ($i = $i0; $i -lt $n; $i++) {
                    $part = $(if ($i -eq $i0) { ($i + 1) * $size - $done } else { $size })
                    $f = $mass * 9.81 * ($sl[$i] / 100 + 0.004)
                    $lo = 0.3; $hi = 30.0
                    for ($j = 0; $j -lt 22; $j++) { $v = ($lo + $hi) / 2; if ($v * $f + 0.2 * $v * $v * $v -gt $watts) { $hi = $v } else { $lo = $v } }
                    $t += $part / $lo
                }
                $st.hudClimbEtaKey = $key; $st.hudClimbEta = $t
            }
            $eta = [double]$st.hudClimbEta
        }
        $hudData.ClimbSlopes = $sl; $hudData.ClimbStep = $size; $hudData.ClimbDone = $done
        $hudData.ClimbIn = $in; $hudData.ClimbDist = [double]$Climb.distance; $hudData.ClimbLen = [double]$Climb.length
        $hudData.ClimbAvg = [double]$Climb.average; $hudData.ClimbGain = [double]$Climb.gain; $hudData.ClimbMax = $max; $hudData.ClimbNext = $next
        $hudData.ClimbEta = $eta; $hudData.ClimbWatts = $(if ([double]::IsNaN($eta)) { 0.0 } else { $watts })
        $hudData.ClimbOn = $true
    }
    function Update-ClimbProfile($RouteData, $Climb, [double]$Position) {
        try { Set-HudClimb $RouteData $Climb $Position } catch { if ($hudData) { $hudData.ClimbOn = $false } }
        $img = $ui.ClimbProfile
        if (-not $img) { return }
        if (-not $RouteData -or -not $Climb -or $Climb.status -ne 'found' -or -not $Climb.ContainsKey('from')) {
            if ($img.Visibility -ne 'Collapsed') { $img.Visibility = 'Collapsed'; $img.Source = $null }
            $st.climbKey = ''
            return
        }
        $size = [double]$RouteData.bucket
        $k0 = [int][math]::Round([double]$Climb.from / $size); $k1 = [int][math]::Round([double]$Climb.to / $size) - 1
        if ($k1 -lt $k0) { return }
        $key = "$k0|$k1|$([int][math]::Floor($Position / 10))"
        if ($key -ne $st.climbKey) {
            $st.climbKey = $key
            try { $img.Source = New-ClimbProfileImage $RouteData.slopes $k0 $k1 $size $Position } catch { $img.Source = $null }
        }
        if ($img.Visibility -ne 'Visible') { $img.Visibility = 'Visible' }
    }
    $best30FillBrush = New-FrozenBrush '#2F5BD6'
    $best30DarkBrush = New-FrozenBrush '#06103A'

    $st.durPath = Join-Path $PSScriptRoot 'durability.json'
    $st.durProfile = Read-DurabilityProfile $st.durPath
    $st.durRide = New-DurabilityRide
    $st.durEstimate = Get-DurabilityEstimate $st.durProfile
    $st.durSavedAt = Get-Date
    $st.durLast = $null
    $st.durGameTime = $null
    $st.rideWork = 0.0
    $st.fatigue = 1.0
    $st.fatigueShown = $null
    $st.durResetArmed = $null
    function Get-DurabilityRate { if ($st.durForced -ge 0) { return [double]$st.durForced } return [double]$st.durEstimate.rate }
    function Step-ForcedDurability([int]$Direction) {
        $from = [math]::Round((Get-DurabilityRate) * 200) / 200
        $st.durForced = [math]::Max([double]0, [math]::Min([double]0.10, $from + 0.005 * $Direction))
        Update-ForceLabels
    }
    function Reset-Durability {
        $st.durProfile = @{ rides = @(); adjust = 0.0 }
        $st.durRide = New-DurabilityRide
        Save-DurabilityProfile $st.durProfile $null $st.durPath
        $st.durEstimate = Get-DurabilityEstimate $st.durProfile
        Update-ForceLabels
    }
    function Get-FtpAtTssStep([double]$Tss, [double]$NormalizedPower, [double]$Seconds) {
        if ($Tss -lt 1 -or $Seconds -lt 60 -or $NormalizedPower -le 0) { return $null }
        $ftp = $NormalizedPower * [math]::Sqrt(100 * $Seconds / (3600 * $Tss))
        if ($ftp -lt 80 -or $ftp -gt 700) { return $null }
        return $ftp
    }

    # The settings only ever hold your own values: AUTO is your FTP (TPV's estimate while you are shown,
    # else the FTP configured in TPV), never another rider's.
    function Test-OwnRider { return (-not $st.ftpRider) -or ([string]$st.ftpRider -eq [string]$script:MyRiderName) }
    function Get-AutoFtp { if ($st.ownFtpEstimate) { return [double]$st.ownFtpEstimate } return [double]$FtpWatts }
    function Get-OwnFtp { if ($st.ftpForced -gt 0) { return [double]$st.ftpForced } return (Get-AutoFtp) }
    # FTP for the rider on screen: yours, or another rider's own estimate (only for that rider's zones).
    function Get-FtpUsed {
        if (Test-OwnRider) { return (Get-OwnFtp) }
        if ($st.ftpEstimate) { return [double]$st.ftpEstimate }
        return (Get-OwnFtp)
    }
    # CP stays TPV's (your logs); without it, your own FTP stands in.
    function Get-CpUsed {
        if ($st.cpForced -gt 0) { return [double]$st.cpForced }
        if ($wProfile) { return [double]$wProfile.cp }
        return (Get-OwnFtp)
    }

    # CP, W' and the configured FTP again whenever the game starts or closes (user: CP updated in TrainingPeaks).
    # The game takes them from the account when it starts but keeps its log locked until it closes: the newest
    # readable log is the last finished game run (a warm-up in its own game run counts).
    $st.gameRunKey = $null
    function Update-GameProfile {
        $runs = @([Diagnostics.Process]::GetProcessesByName('TPVirtual'))
        $key = $(if ($runs.Count) { ($runs | ForEach-Object { try { "$($_.Id)@$($_.StartTime.Ticks)" } catch { "$($_.Id)" } }) -join ',' } else { 'none' })
        foreach ($r in $runs) { $r.Dispose() }
        if ($key -eq $st.gameRunKey) { return }
        $first = $null -eq $st.gameRunKey
        $st.gameRunKey = $key
        if ($first) { return }
        $p = Get-WPrimeProfile $logDirectory
        $changed = @()
        if ($p -and (-not $script:wProfile -or [double]$p.cp -ne [double]$script:wProfile.cp -or [double]$p.wPrime -ne [double]$script:wProfile.wPrime)) {
            $changed += "CP $([int]$p.cp) W, W' $([int]$p.wPrime) J"
            $script:wProfile = $p
            if ($st.wForced -le 0) { Set-WPrimeUsed ([double]$p.wPrime) }
        }
        if ($ftpFromLogs) {
            $f = Get-ConfiguredFtp $logDirectory
            if ($f -and [double]$f -ne [double]$script:FtpWatts) { $changed += "configured FTP $([int]$f) W"; $script:FtpWatts = [double]$f }
        }
        if ($changed.Count) {
            try { "game profile $(Get-Date -Format s): $($changed -join ', ')" | Out-File -LiteralPath $logPath -Append -Encoding utf8 } catch { }
            try { Update-ForceLabels } catch { }
        }
    }

    # W' changed during a ride: W'bal keeps its percentage.
    function Set-WPrimeUsed([double]$Joules) {
        if ($Joules -le 0) { if ($st.wbal -and -not $wProfile) { $st.wbal = $null; $st.wbalTarget = 0.0 }; if (-not $wProfile) { return }; $Joules = [double]$wProfile.wPrime }
        if (-not $st.wbal) { $st.wbal = New-WBal $Joules; return }
        $old = [double]$st.wbal.wPrime
        if ($old -le 0 -or [math]::Abs($old - $Joules) -lt 1) { return }
        $k = $Joules / $old
        $st.wbal.wPrime = $Joules
        $st.wbal.value = [double]$st.wbal.value * $k
        $st.wbal.lowest = [double]$st.wbal.lowest * $k
    }

    function Update-ForceLabels {
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $ftpLabelText = $(if ($st.ftpForced -gt 0) { "$([int]$st.ftpForced) W SET" } else { "AUTO $([int][math]::Round((Get-AutoFtp))) W" })
        if (-not $forceFtpLabel.IsKeyboardFocused -and $forceFtpLabel.Text -ne $ftpLabelText) { $forceFtpLabel.Text = $ftpLabelText }
        $autoW = $(if ($wProfile) { ([double]$wProfile.wPrime / 1000).ToString('0.0', $inv) + ' kJ' } else { 'none yet' })
        $wLabelText = $(if ($st.wForced -gt 0) { ([double]$st.wForced / 1000).ToString('0.0', $inv) + ' kJ SET' } else { "AUTO $autoW" })
        if (-not $forceWLabel.IsKeyboardFocused -and $forceWLabel.Text -ne $wLabelText) { $forceWLabel.Text = $wLabelText }
        $cpLabelText = $(if ($st.cpForced -gt 0) { "$([int]$st.cpForced) W SET" } elseif ($wProfile) { "AUTO $([int][double]$wProfile.cp) W" } else { 'AUTO = FTP' })
        if (-not $forceCpLabel.IsKeyboardFocused -and $forceCpLabel.Text -ne $cpLabelText) { $forceCpLabel.Text = $cpLabelText }
        $forceCpLabel.Foreground = $(if ($st.cpForced -gt 0) { $wbalOrange } else { [Windows.Media.Brushes]::White })
        $forceFtpLabel.Foreground = $(if ($st.ftpForced -gt 0) { $wbalOrange } else { [Windows.Media.Brushes]::White })
        $forceWLabel.Foreground = $(if ($st.wForced -gt 0) { $wbalOrange } else { [Windows.Media.Brushes]::White })
        $durLabelText = $(if ($st.durForced -ge 0) { (100 * $st.durForced).ToString('0.0', $inv) + ' % SET' } else { 'AUTO ' + (100 * $st.durEstimate.rate).ToString('0.0', $inv) + ' %' })
        if (-not $forceDurLabel.IsKeyboardFocused -and $forceDurLabel.Text -ne $durLabelText) { $forceDurLabel.Text = $durLabelText }
        $forceDurLabel.Foreground = $(if ($st.durForced -ge 0) { $wbalOrange } else { [Windows.Media.Brushes]::White })
        $learnedText = $(if ($st.durEstimate.rides -gt 0) { "Learned from $($st.durEstimate.rides) ride$(if ($st.durEstimate.rides -gt 1) { 's' }) (your rides alone: $((100 * $st.durEstimate.learned).ToString('0.0', $inv)) %)." } else { 'Default 3 % until your rider has done efforts after 1000 kJ.' })
        $nowText = $(if ($st.fatigue -lt 0.995) { " Now: CP and W' -$([int][math]::Round(100 * (1 - $st.fatigue))) % after $([int]($st.rideWork / 1000)) kJ." } else { " Now: $([int]($st.rideWork / 1000)) kJ, no fatigue yet (starts after 1000 kJ)." })
        $menu.FindName('DurInfo').Text = $learnedText + $nowText
        if ($st.durResetArmed -and ((Get-Date) - $st.durResetArmed).TotalSeconds -gt 4) { $st.durResetArmed = $null; $menu.FindName('DurResetButton').Content = 'Reset learning' }
    }

    function Step-ForcedFtp([int]$Direction) {
        $from = $(if ($st.ftpForced -gt 0) { [double]$st.ftpForced } else { [math]::Round((Get-AutoFtp)) })
        $st.ftpForced = [math]::Max(50, [math]::Min(1000, $from + $Direction))
        Update-ForceLabels
        Show-BrakeScore
    }

    function Step-ForcedWPrime([int]$Direction) {
        $auto = $(if ($wProfile) { [double]$wProfile.wPrime } else { 20000.0 })
        $from = $(if ($st.wForced -gt 0) { [double]$st.wForced } else { 100 * [math]::Round($auto / 100) })
        $st.wForced = [math]::Max(5000, [math]::Min(60000, $from + 100 * $Direction))
        Set-WPrimeUsed $st.wForced
        Update-ForceLabels
    }

    function Step-ForcedCp([int]$Direction) {
        $auto = $(if ($wProfile) { [double]$wProfile.cp } else { Get-OwnFtp })
        $from = $(if ($st.cpForced -gt 0) { [double]$st.cpForced } else { [math]::Round($auto) })
        $st.cpForced = [math]::Max(50, [math]::Min(1000, $from + $Direction))
        Update-ForceLabels
    }

    # ---- tabs ----
    $st.menuTab = 'display'
    function Set-MenuTab([string]$Name) {
        if ($Name -notin 'display', 'layout', 'rider', 'hud', 'other' -or ($Name -eq 'hud' -and -not $hudFeature)) { $Name = 'display' }
        $st.menuTab = $Name
        foreach ($pair in @(@('display', 'TabDisplay'), @('layout', 'TabLayout'), @('rider', 'TabRider'), @('hud', 'TabHud'), @('other', 'TabOther'))) {
            $menu.FindName($pair[1]).Visibility = $(if ($pair[0] -eq $Name) { 'Visible' } else { 'Collapsed' })
        }
        if ($Name -eq 'hud' -and (Get-Command Update-HudTab -ErrorAction SilentlyContinue)) { Update-HudTab }
        foreach ($button in $menu.FindName('TabGrid').Children) {
            $on = ([string]$button.Tag -eq $Name)
            $button.FontWeight = $(if ($on) { 'Bold' } else { 'Normal' })
            $button.Foreground = $(if ($on) { $partActiveBrush } else { $moveBrush })
        }
    }

    # ---- layout profiles: each keeps its displayed items, layout, parts, block sizes, position and background ----
    $st.profiles = [ordered]@{}
    $st.layoutProfile = ''
    $st.applyingProfile = $false
    function Get-LayoutSnapshot {
        $extra = @()
        foreach ($part in $parts) {
            if ($part.id -eq 0) { continue }
            if ($part.active) { $r = Get-WindowBounds $part.hwnd; $part.x = [int]$r.Left; $part.y = [int]$r.Top }
            $extra += @{ x = $part.x; y = $part.y; width = $part.width; height = $part.height; order = @($part.panel.GetOrder()) }
        }
        $full = @(); $beside = @(); $grow = @()
        foreach ($part in $parts) { $full += @($part.panel.GetFullKeys()); $beside += @($part.panel.GetBesideKeys()); $grow += @($part.panel.GetGrowList()) }
        $display = @{}
        foreach ($key in @($st.display.Keys)) { $display[$key] = [bool]$st.display[$key] }
        $main = Get-WindowBounds $st.hwnd
        return @{ display = $display; partCount = $st.partCount; extra = $extra; order = @($blocks.GetOrder()); fullRow = $full; besideRow = $beside; blockSize = $grow
                  width = $parts[0].width; height = $parts[0].height; preset = $st.preset; x = [int]$main.Left; y = [int]$main.Top; bgOpacity = $st.bgOpacity }
    }

    function Use-LayoutProfile($Saved) {
        $st.applyingProfile = $true
        try {
            foreach ($item in $displayItems) { $value = $Saved.display.($item.key); if ($null -ne $value) { $st.display[$item.key] = [bool]$value } }
            foreach ($part in $parts) { if ($part.id -gt 0) { $part.panel.MoveAllTo($blocks) } }
            $count = [math]::Max(1, [math]::Min(3, [int]$Saved.partCount))
            $extras = @($Saved.extra)
            for ($i = 1; $i -lt $parts.Count; $i++) {
                $part = $parts[$i]
                if ($i -lt $count) {
                    $one = $(if ($i - 1 -lt $extras.Count) { $extras[$i - 1] } else { $null })
                    if ($one) {
                        if ($null -ne $one.x) { $part.x = [int]$one.x }
                        if ($null -ne $one.y) { $part.y = [int]$one.y }
                        if ($one.width) { $part.width = [double]$one.width }
                        if ($one.height) { $part.height = [double]$one.height }
                        foreach ($key in @($one.order)) { if ($key) { $blocks.MoveBlockTo([string]$key, $part.panel) } }
                        $part.panel.SetOrder([string[]]@($one.order | Where-Object { $_ }))
                    }
                    if ($part.active) {
                        Set-PartSize $part $part.width $part.height
                        [void][TpvNative]::SetWindowPos($part.hwnd, [IntPtr](-1), [int]$part.x, [int]$part.y, 0, 0, 0x0011)
                    } else { Show-Part $part }
                } elseif ($part.active) {
                    $part.active = $false
                    $part.window.Hide()
                }
            }
            $st.partCount = $count
            if ($Saved.order) { $blocks.SetOrder([string[]]@($Saved.order)) }
            foreach ($one in $parts) {
                $one.panel.SetFullKeys([string[]]@($Saved.fullRow | Where-Object { $_ }))
                $one.panel.SetBesideKeys([string[]]@($Saved.besideRow | Where-Object { $_ }))
                $one.panel.SetGrowList([string[]]@($Saved.blockSize | Where-Object { $_ }))
            }
            if ($Saved.width -and $Saved.height) { Set-PartSize $parts[0] ([double]$Saved.width) ([double]$Saved.height) }
            if ($null -ne $Saved.bgOpacity) { Set-BackgroundOpacity ([int]$Saved.bgOpacity) }
            $st.preset = $(if ($Saved.preset) { [string]$Saved.preset } else { $null })
            if (-not $st.preset -and $null -ne $Saved.x -and $null -ne $Saved.y) { Set-WidgetPosition ([int]$Saved.x) ([int]$Saved.y); Save-WidgetPosition }
            foreach ($grid in $displayList.Children) {
                if ($grid -isnot [Windows.Controls.Primitives.UniformGrid]) { continue }
                foreach ($box in $grid.Children) { $box.IsChecked = [bool]$st.display[[string]$box.Tag] }
            }
            Update-PartButtons
            Set-DisplayLayout
            Update-SizeLabel
        } finally { $st.applyingProfile = $false }
    }

    function Update-ProfileButtons {
        foreach ($button in $menu.FindName('ProfileGrid').Children) {
            $on = ([string]$button.Tag -eq [string]$st.layoutProfile)
            $button.FontWeight = $(if ($on) { 'Bold' } else { 'Normal' })
            $button.Foreground = $(if ($on) { $partActiveBrush } else { $moveBrush })
        }
        $menu.FindName('ProfileHint').Text = $(if ($st.layoutProfile) { "Profile $($st.layoutProfile): your changes are kept in it." } else { 'No profile: choose one to keep a layout for races, climbs, streams...' })
    }

    # The profile left keeps the layout as it is now; an empty profile starts from the current layout.
    function Select-LayoutProfile([string]$Name) {
        if ($st.layoutProfile -and $st.layoutProfile -ne $Name) { $st.profiles[$st.layoutProfile] = Get-LayoutSnapshot }
        if ($Name -and $st.profiles.Contains($Name)) { Use-LayoutProfile $st.profiles[$Name] }
        $st.layoutProfile = $Name
        if ($Name -and -not $st.profiles.Contains($Name)) { $st.profiles[$Name] = Get-LayoutSnapshot }
        Update-ProfileButtons
        Save-WidgetSettings
    }

    # ---- typed rider values ----
    function Enable-MenuTyping {
        if (-not $st.menuHwnd -or $st.menuTyping) { return }
        $st.menuTyping = $true
        $style = [int64][TpvNative]::GetWindowLongPtr($st.menuHwnd, -20) -band (-bnot [int64]0x8000000)
        [void][TpvNative]::SetWindowLongPtr($st.menuHwnd, -20, [IntPtr]$style)
        [void]$menu.Activate()
    }
    function Disable-MenuTyping {
        if (-not $st.menuTyping) { return }
        $st.menuTyping = $false
        Set-ToolWindow $st.menuHwnd
    }
    function Get-RiderValueText([string]$Which) {
        $inv = [Globalization.CultureInfo]::InvariantCulture
        switch ($Which) {
            'ftp' { return ([int][math]::Round((Get-OwnFtp))).ToString($inv) }
            'cp' { return ([int][math]::Round((Get-CpUsed))).ToString($inv) }
            'w' { $j = $(if ($st.wbal) { [double]$st.wbal.wPrime } elseif ($wProfile) { [double]$wProfile.wPrime } else { 20000.0 }); return ($j / 1000).ToString('0.0', $inv) }
            'dur' { return (100 * (Get-DurabilityRate)).ToString('0.0', $inv) }
        }
    }
    # Accepts "390", "390 W", "31", "31.5", "31,5 kJ" or "31000": out of range or unreadable keeps the value as it was.
    function Set-RiderValue([string]$Which, [string]$Text) {
        $clean = ($Text -replace '[^\d.,]', '').Replace(',', '.')
        $value = 0.0
        if ([double]::TryParse($clean, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$value)) {
            switch ($Which) {
                'ftp' { if ($value -ge 50 -and $value -le 1000) { $st.ftpForced = [math]::Round($value); Show-BrakeScore } }
                'cp' { if ($value -ge 50 -and $value -le 1000) { $st.cpForced = [math]::Round($value) } }
                'w' {
                    $joules = $(if ($value -lt 100) { $value * 1000 } else { $value })
                    if ($joules -ge 5000 -and $joules -le 60000) { $st.wForced = [math]::Round($joules / 100) * 100; Set-WPrimeUsed $st.wForced }
                }
                'dur' { if ($value -ge 0 -and $value -le 10) { $st.durForced = [math]::Round($value * 10) / 1000 } }
            }
        }
        Update-ForceLabels
        Save-WidgetSettings
    }

    function Read-WidgetSettings {
        # Shown at first start; a setting saved later always wins.
        $firstStart = 'wbalgauge', 'power30', 'wkg', 'vam', 'draft', 'brake', 'coach', 'climb', 'routechart', 'alerts', 'jokes', 'wbaltalk', 'music', 'musictitle', 'winddial', 'attack', 'groups', 'pull', 'team', 'bestparty', 'highlights'
        foreach ($item in $displayItems) { $st.display[$item.key] = ($firstStart -contains $item.key) }
        $saved = Read-JsonSafely $settingsPath
        if (-not $saved) { return }
        try {
            foreach ($item in $displayItems) {
                $value = $saved.display.($item.key)
                if ($null -ne $value) { $st.display[$item.key] = [bool]$value }
            }
            # Added in 2.6: on for everyone until switched off.
            if ($null -eq $saved.display.bestparty) { $st.display['bestparty'] = $true }
            # Added in 2.7.1.
            if ($null -eq $saved.display.highlights) { $st.display['highlights'] = $true }
            # The game HUD layout: modules shown, their sizes, and the values in the stats and the strip.
            if ($saved.hudShow -and @($saved.hudShow).Count -ge 10) { $i = 0; foreach ($v in @($saved.hudShow)) { if ($i -lt $hudCount) { $st.hudShow[$i] = [bool]$v }; $i++ } }
            if ($saved.hudSize -and @($saved.hudSize).Count -ge 10) { $i = 0; foreach ($v in @($saved.hudSize)) { if ($i -lt $hudCount) { $st.hudSize[$i] = [math]::Max(0.5, [math]::Min(2.0, [double]$v)) }; $i++ } }
            if ($saved.hudW -and $saved.hudH) {
                $i = 0; foreach ($v in @($saved.hudW)) { if ($i -lt $hudCount) { $st.hudW[$i] = [math]::Max(0.4, [math]::Min(3.0, [double]$v)) }; $i++ }
                $i = 0; foreach ($v in @($saved.hudH)) { if ($i -lt $hudCount) { $st.hudH[$i] = [math]::Max(0.4, [math]::Min(3.0, [double]$v)) }; $i++ }
            }
            if ($saved.hudOffX -and $saved.hudOffY) {
                $i = 0; foreach ($v in @($saved.hudOffX)) { if ($i -lt $hudCount) { $st.hudOffX[$i] = [math]::Max(-1920, [math]::Min(1920, [double]$v)) }; $i++ }
                $i = 0; foreach ($v in @($saved.hudOffY)) { if ($i -lt $hudCount) { $st.hudOffY[$i] = [math]::Max(-1010, [math]::Min(1010, [double]$v)) }; $i++ }
            }
            if ($saved.hudStats -and @($saved.hudStats).Count -eq 8) { $st.hudStats = [string[]]@($saved.hudStats | ForEach-Object { [string]$_ }) }
            if ($null -ne $saved.hudSat) { $st.hudSat = [bool]$saved.hudSat }
            if ($null -ne $saved.hudInfoOff) { $st.hudInfoOff = [string[]]@(@($saved.hudInfoOff) | ForEach-Object { [string]$_ }) }
            if ($null -ne $saved.hudBarsOff) { $st.hudBarsOff = [string[]]@(@($saved.hudBarsOff) | ForEach-Object { [string]$_ }) }
            if ($null -ne $saved.hudSide) { $st.hudSideWidgets = [bool]$saved.hudSide }
            if ($saved.hudStrip -and @($saved.hudStrip).Count -ge 5) { $i = 0; foreach ($v in @($saved.hudStrip)) { if ($i -lt 16) { $st.hudStrip[$i] = [string]$v }; $i++ } }
            if ($null -ne $saved.vamRefresh -and [double]$saved.vamRefresh -ge 0 -and [double]$saved.vamRefresh -le 60) { $st.vamRefresh = [double]$saved.vamRefresh }
            if ($null -ne $saved.ftpForced -and [double]$saved.ftpForced -ge 50 -and [double]$saved.ftpForced -le 1000) { $st.ftpForced = [double]$saved.ftpForced }
            if ($null -ne $saved.cpForced -and [double]$saved.cpForced -ge 50 -and [double]$saved.cpForced -le 1000) { $st.cpForced = [double]$saved.cpForced }
            if ($null -ne $saved.durForced -and [double]$saved.durForced -ge 0 -and [double]$saved.durForced -le 0.10) { $st.durForced = [double]$saved.durForced }
            if ($null -ne $saved.wForced -and [double]$saved.wForced -ge 5000 -and [double]$saved.wForced -le 60000) { $st.wForced = [double]$saved.wForced }
            if ($null -ne $saved.emptyRefresh -and [double]$saved.emptyRefresh -ge 0 -and [double]$saved.emptyRefresh -le 30) { $st.emptyRefresh = [double]$saved.emptyRefresh }
            if ($null -ne $saved.alertScale -and [double]$saved.alertScale -ge 0.4 -and [double]$saved.alertScale -le 3) { $st.alertScale = [double]$saved.alertScale }
            if ($null -ne $saved.alertX -and [double]$saved.alertX -ge -1 -and [double]$saved.alertX -le 2) { $st.alertX = [double]$saved.alertX }
            if ($null -ne $saved.alertCenterY -and [double]$saved.alertCenterY -ge -1 -and [double]$saved.alertCenterY -le 2) { $st.alertY = [double]$saved.alertCenterY }
            elseif ($null -ne $saved.alertY -and [double]$saved.alertY -ge 0 -and [double]$saved.alertY -le 1) { $st.alertY = [math]::Min(1.0, [double]$saved.alertY + 0.06) }
            if ($null -ne $saved.routeSpan -and [double]$saved.routeSpan -ge 500 -and [double]$saved.routeSpan -le 20000) { $st.routeSpan = [double]$saved.routeSpan }
            if ($null -ne $saved.bgOpacity -and [int]$saved.bgOpacity -ge 30 -and [int]$saved.bgOpacity -le 100) { $st.bgOpacity = [int]$saved.bgOpacity }
            if ($saved.preset) { $st.preset = [string]$saved.preset }
            if ($saved.profiles) { foreach ($property in $saved.profiles.PSObject.Properties) { $st.profiles[$property.Name] = $property.Value } }
            if ($saved.profile) { $st.layoutProfile = [string]$saved.profile }
            if ($saved.menuTab) { $st.menuTab = [string]$saved.menuTab }
            if ($saved.menuPos -and @($saved.menuPos).Count -eq 2) { $st.menuPos = @([int]$saved.menuPos[0], [int]$saved.menuPos[1]) }
            if ($saved.menuGamePos -and @($saved.menuGamePos).Count -eq 2) { $st.menuGamePos = @([double]$saved.menuGamePos[0], [double]$saved.menuGamePos[1]) }
            if ($null -ne $saved.partsLocked) { $st.partsLocked = [bool]$saved.partsLocked }
            if ($null -ne $saved.phoneOn) { $st.phoneWanted = [bool]$saved.phoneOn }
            if ($saved.scale) { $st.scale = [double]$saved.scale }
            if ($saved.width) { $parts[0].width = [double]$saved.width }
            if ($saved.height) { $parts[0].height = [double]$saved.height }
            if ($saved.partCount) { $st.partCount = [math]::Max(1, [math]::Min(3, [int]$saved.partCount)) }
            $savedParts = @($saved.extra)
            for ($i = 1; $i -lt $st.partCount -and $i -le $savedParts.Count; $i++) {
                $one = $savedParts[$i - 1]
                if ($null -eq $one) { continue }
                if ($null -ne $one.x) { $parts[$i].x = [int]$one.x }
                if ($null -ne $one.y) { $parts[$i].y = [int]$one.y }
                if ($one.width) { $parts[$i].width = [double]$one.width }
                if ($one.height) { $parts[$i].height = [double]$one.height }
                foreach ($key in @($one.order)) { if ($key) { $blocks.MoveBlockTo([string]$key, $parts[$i].panel) } }
                $parts[$i].panel.SetOrder([string[]]@($one.order | Where-Object { $_ }))
            }
            if ($null -eq $saved.display.wbalchart) {
                $st.chartsAdded = $true
                $st.partCount = 3
                foreach ($key in 'wbalchart', 'powerchart', 'routechart') { $blocks.MoveBlockTo($key, $parts[2].panel) }
                if (-not $parts[2].width) { $parts[2].width = 420 }
                if (-not $parts[2].height) { $parts[2].height = 430 }
            }
            if ($saved.order) { $blocks.SetOrder([string[]]@($saved.order)) }
            if ($null -eq $saved.display.wdrop) {
                foreach ($one in $parts) {
                    $keys = @($one.panel.GetOrder() | Where-Object { $_ -ne 'wdrop' })
                    $at = [array]::IndexOf([string[]]$keys, 'wbalmin')
                    if ($at -lt 0) { continue }
                    $blocks.MoveBlockTo('wdrop', $one.panel)
                    $sorted = @($keys[0..$at]) + 'wdrop'
                    if ($at + 1 -lt $keys.Count) { $sorted += @($keys[($at + 1)..($keys.Count - 1)]) }
                    $one.panel.SetOrder([string[]]$sorted)
                    break
                }
            }
            if ($null -eq $saved.display.wbalgauge) {
                $st.chartsAdded = $true
                foreach ($one in $parts) {
                    $keys = @($one.panel.GetOrder() | Where-Object { $_ -ne 'wbalgauge' })
                    $at = [array]::IndexOf([string[]]$keys, 'wbal')
                    if ($at -lt 0) { continue }
                    $blocks.MoveBlockTo('wbalgauge', $one.panel)
                    $sorted = @()
                    if ($at -gt 0) { $sorted += @($keys[0..($at - 1)]) }
                    $sorted += 'wbalgauge'
                    $sorted += @($keys[$at..($keys.Count - 1)])
                    $one.panel.SetOrder([string[]]$sorted)
                    break
                }
                foreach ($key in 'wbal', 'wbalmin', 'wdrop') { $st.display[$key] = $false }
            }
            # The first time, each dial is placed next to the values it groups, still hidden.
            foreach ($placement in @(@('powerdial', 'power30'), @('draftdial', 'draft'))) {
                if ($null -ne $saved.display.($placement[0])) { continue }
                $st.chartsAdded = $true
                foreach ($one in $parts) {
                    $keys = @($one.panel.GetOrder() | Where-Object { $_ -ne $placement[0] })
                    $at = [array]::IndexOf([string[]]$keys, $placement[1])
                    if ($at -lt 0) { continue }
                    $blocks.MoveBlockTo($placement[0], $one.panel)
                    $sorted = @()
                    if ($at -gt 0) { $sorted += @($keys[0..($at - 1)]) }
                    $sorted += $placement[0]
                    $sorted += @($keys[$at..($keys.Count - 1)])
                    $one.panel.SetOrder([string[]]$sorted)
                    break
                }
            }
            if ($saved.fullRow) { foreach ($one in $parts) { $one.panel.SetFullKeys([string[]]@($saved.fullRow)) } }
            if ($saved.besideRow) { foreach ($one in $parts) { $one.panel.SetBesideKeys([string[]]@($saved.besideRow)) } }
            if ($saved.blockSize) { foreach ($one in $parts) { $one.panel.SetGrowList([string[]]@($saved.blockSize)) } }
        } catch { <# Unreadable settings: keep the defaults. #> }
    }

    function Save-WidgetSettings {
        if ($st.applyingProfile) { return }
        if ($st.layoutProfile) { $st.profiles[$st.layoutProfile] = Get-LayoutSnapshot }
        $extra = @()
        foreach ($part in $parts) {
            if ($part.id -eq 0) { continue }
            if ($part.active) {
                $r = Get-WindowBounds $part.hwnd
                $part.x = [int]$r.Left
                $part.y = [int]$r.Top
            }
            $extra += @{ x = $part.x; y = $part.y; width = $part.width; height = $part.height; order = @($part.panel.GetOrder()) }
        }
        $fullRow = @()
        $besideRow = @()
        $blockSize = @()
        foreach ($part in $parts) { $fullRow += @($part.panel.GetFullKeys()); $besideRow += @($part.panel.GetBesideKeys()); $blockSize += @($part.panel.GetGrowList()) }
        $json = @{ profiles = $st.profiles; profile = $st.layoutProfile; menuTab = $st.menuTab; menuPos = $st.menuPos; menuGamePos = $st.menuGamePos; partsLocked = [bool]$st.partsLocked; phoneOn = [bool]$st.phoneWanted; blockSize = $blockSize; ftpForced = $st.ftpForced; wForced = $st.wForced; cpForced = $st.cpForced; durForced = $st.durForced; emptyRefresh = $st.emptyRefresh; alertX = $st.alertX; alertCenterY = $st.alertY; alertScale = $st.alertScale; routeSpan = $st.routeSpan; bgOpacity = $st.bgOpacity; vamRefresh = $st.vamRefresh; hudShow = @($st.hudShow); hudSize = @($st.hudSize); hudOffX = @($st.hudOffX); hudOffY = @($st.hudOffY); hudW = @($st.hudW); hudH = @($st.hudH); hudSat = [bool]$st.hudSat; hudSide = [bool]$st.hudSideWidgets; hudStats = @($st.hudStats); hudStrip = @($st.hudStrip); hudInfoOff = @($st.hudInfoOff); hudBarsOff = @($st.hudBarsOff); fullRow = $fullRow; besideRow = $besideRow; display = $st.display; preset = $st.preset; width = $parts[0].width; height = $parts[0].height; order = @($blocks.GetOrder()); partCount = $st.partCount; extra = $extra } | ConvertTo-Json -Depth 8
        Write-FileSafely $settingsPath $json
    }

    function Set-DisplayLayout {
        # Room for the fixed-size menu button.
        $ui.RiderText.Margin = [Windows.Thickness]::new(0, 0, 24, 0)
        foreach ($item in $blockItems) {
            $ui[$item[1]].Visibility = $(if ($st.display[$item[0]]) { 'Visible' } else { 'Collapsed' })
        }
        foreach ($part in $parts) { if ($part.active) { $part.panel.Refresh() } }
        Update-PanelVisibility
        $window.UpdateLayout()
        if ($st.preset) {
            Move-WidgetToPreset $st.preset
        } else {
            # A larger widget must stay inside the screen.
            $r = Get-WindowBounds $st.hwnd
            $area = [Windows.Forms.Screen]::FromHandle($st.hwnd).WorkingArea
            # Also brings it back when the screen it was saved on is no longer connected.
            $x = [math]::Max([int]$area.Left, [math]::Min([int]($area.Right - ($r.Right - $r.Left)), [int]$r.Left))
            $y = [math]::Max([int]$area.Top, [math]::Min([int]($area.Bottom - ($r.Bottom - $r.Top)), [int]$r.Top))
            Set-WidgetPosition $x $y
        }
        Set-PartsOnScreen
    }

    function Reset-WidgetStats {
        Reset-BrakeScore $st.score
        Reset-CoachSession $st.coach
        if ($st.wbal) { Reset-WBal $st.wbal }
        Reset-RideStats $st.ride
        Reset-Tactics $st.tactics
        $wbalChart.Clear()
        $powerChart.Clear()
        Show-BrakeScore
    }

    $handle.add_SourceInitialized({
        $st.handleHwnd = (New-Object Windows.Interop.WindowInteropHelper($handle)).Handle
        Set-ToolWindow $st.handleHwnd
    })
    $menu.add_SourceInitialized({
        $st.menuHwnd = (New-Object Windows.Interop.WindowInteropHelper($menu)).Handle
        Set-ToolWindow $st.menuHwnd
    })
    # Moving the menu by its title bar (the menu never takes the focus, so it follows the cursor itself).
    $menuHeader = $menu.FindName('MenuHeader')
    $menuHeader.add_MouseLeftButtonDown({
        if ($args[1].ClickCount -eq 2) { if ($st.menuOverGame) { $st.menuGamePos = $null } else { $st.menuPos = $null }; $st.menuDrag = $null; Set-MenuPosition; Save-WidgetSettings; return }
        $c = New-Object TpvNative+POINT
        [void][TpvNative]::GetCursorPos([ref]$c)
        $r = Get-WindowBounds $st.menuHwnd
        $st.menuDrag = @{ x = $c.X; y = $c.Y; left = $r.Left; top = $r.Top }
        [void]$args[0].CaptureMouse()
        $args[1].Handled = $true
    })
    $menuHeader.add_MouseMove({
        if (-not $st.menuDrag) { return }
        $c = New-Object TpvNative+POINT
        [void][TpvNative]::GetCursorPos([ref]$c)
        [void][TpvNative]::SetWindowPos($st.menuHwnd, [IntPtr](-1), ($st.menuDrag.left + $c.X - $st.menuDrag.x), ($st.menuDrag.top + $c.Y - $st.menuDrag.y), 0, 0, 0x0011)
    })
    $menuHeader.add_MouseLeftButtonUp({
        if (-not $st.menuDrag) { return }
        $st.menuDrag = $null
        $args[0].ReleaseMouseCapture()
        $r = Get-WindowBounds $st.menuHwnd
        $ga = $(if ($st.menuOverGame) { Get-GameArea } else { $null })
        if ($ga) { $st.menuGamePos = @([math]::Round(($r.Left - $ga.x) / $ga.k), [math]::Round(($r.Top - $ga.y) / $ga.k)) }
        else { $st.menuPos = @([int]$r.Left, [int]$r.Top) }
        Save-WidgetSettings
    })

    $handleButton.add_PreviewMouseLeftButtonDown({
        $c = New-Object TpvNative+POINT
        [void][TpvNative]::GetCursorPos([ref]$c)
        $r = Get-WindowBounds $st.hwnd
        $st.drag = @{ startX = $c.X; startY = $c.Y; windowX = $r.Left; windowY = $r.Top; moved = $false }
    })
    $handleButton.add_PreviewMouseMove({
        if ($st.drag -and $args[1].LeftButton -eq 'Pressed' -and -not $st.partsLocked) {
            $c = New-Object TpvNative+POINT
            [void][TpvNative]::GetCursorPos([ref]$c)
            $dx = $c.X - $st.drag.startX
            $dy = $c.Y - $st.drag.startY
            if ($st.drag.moved -or [math]::Abs($dx) -gt 3 -or [math]::Abs($dy) -gt 3) {
                $st.drag.moved = $true
                Set-WidgetPosition ($st.drag.windowX + $dx) ($st.drag.windowY + $dy)
            }
        }
    })
    $handleButton.add_PreviewMouseLeftButtonUp({
        if ($st.drag -and $st.drag.moved) {
            # A free position replaces the preset.
            $st.preset = $null
            Save-WidgetPosition
            Save-WidgetSettings
            # A drag must not also count as a click that opens the menu.
            $args[1].Handled = $true
            $handleButton.ReleaseMouseCapture()
        }
        $st.drag = $null
    })
    $menu.FindName('CloseMenuButton').add_Click({ $menu.Hide() })
    $handleButton.add_Click({
        if ($menu.Visibility -eq 'Visible') {
            $menu.Hide()
        } else {
            # The whole menu stays reachable on a small screen: it scrolls instead.
            $st.menuOverGame = $false
            $menu.MaxHeight = [Windows.Forms.Screen]::FromHandle($st.handleHwnd).WorkingArea.Height / $st.dpi - 8
            $menu.Show()
            Set-MenuPosition
        }
    })

    foreach ($presetButton in $menu.FindName('PresetGrid').Children) {
        $presetButton.add_Click({
            Move-WidgetToPreset ([string]$args[0].Tag)
            $menu.Hide()
        })
    }
    [xml]$partXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Widget part" Width="320" Height="240"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
        FontFamily="Segoe UI" Foreground="#FFFFFF">
  <Border x:Name="Root" CornerRadius="10" BorderThickness="1.5" BorderBrush="#804F76F5">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#E0122A78" Offset="0"/>
        <GradientStop Color="#E00B1A52" Offset="0.55"/>
        <GradientStop Color="#E03A2358" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Grid>
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
      <Border x:Name="Bar" Background="#D91C3490" CornerRadius="8.5,8.5,0,0" Height="24" Padding="10,0" Visibility="Collapsed">
        <TextBlock x:Name="BarText" FontSize="11" FontWeight="Bold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </Border>
      <Grid x:Name="PartHost" Grid.Row="1" Margin="5"/>
    </Grid>
  </Border>
</Window>
"@
    $partActiveBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFD34D')
    $partsGrid = $menu.FindName('PartsGrid')
    $vamRefreshGrid = $menu.FindName('VamRefreshGrid')
    $vamRefreshLabel = $menu.FindName('VamRefreshLabel')
    $bgLabel = $menu.FindName('BgLabel')
    $spanLabel = $menu.FindName('SpanLabel')
    $bannerLabel = $menu.FindName('BannerLabel')
    $emptyLabel = $menu.FindName('EmptyLabel')
    $st.emptyRefresh = 1.0
    $st.routeSpan = 5000
    $st.bgOpacity = 90
    $st.vamRefresh = 0.0
    $st.vamShownAt = $null
    $st.vamShownRider = $null
    $parts = @(@{ id = 0; window = $window; root = $ui.Panel; panel = $blocks; bar = $null; hwnd = [IntPtr]::Zero; active = $true; x = $null; y = $null; width = $null; height = $null; minW = 220; minH = 150; chromeW = 17; chromeH = 43; top = 33 })
    foreach ($id in 1..2) {
        $partWindow = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $partXaml))
        $partWindow.Title = "Widget part $($id + 1)"
        $partWindow.FindName('BarText').Text = "PART $($id + 1)  |  double-click = full row  |  right-click gauge/graph = 2 per line"
        $partPanel = New-Object TpvBlockPanel
        [void]$partWindow.FindName('PartHost').Children.Add($partPanel)
        $partHwnd = (New-Object Windows.Interop.WindowInteropHelper($partWindow)).EnsureHandle()
        Set-ClickThrough $true $partHwnd
        $parts += @{ id = $id; window = $partWindow; root = $partWindow.FindName('Root'); panel = $partPanel; bar = $partWindow.FindName('Bar'); hwnd = $partHwnd; active = $false; x = $null; y = $null; width = $null; height = $null; minW = 160; minH = 90; chromeW = 13; chromeH = 13; top = 26 }
    }

    # ---- grips: parts 2 and 3 move by dragging their own small button, without opening the menu ----
    [xml]$gripXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Part grip" Width="24" Height="24"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize">
  <Button x:Name="GripButton" Content="&#x2725;" FontFamily="Segoe UI Symbol" FontSize="14" Foreground="#F4F6FB" Cursor="SizeAll">
    <Button.Template>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="#B33F66F5" CornerRadius="5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#5C80FF"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Button.Template>
  </Button>
</Window>
"@
    foreach ($part in $parts) {
        if ($part.id -eq 0) { continue }
        $gripWindow = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $gripXaml))
        $gripWindow.Title = "Part $($part.id + 1) grip"
        $gripButton = $gripWindow.FindName('GripButton')
        $gripButton.Tag = $part.id
        $gripButton.ToolTip = "Drag: move part $($part.id + 1)"
        [Windows.Automation.AutomationProperties]::SetName($gripButton, "Move part $($part.id + 1)")
        $part.grip = $gripWindow
        $part.gripHwnd = (New-Object Windows.Interop.WindowInteropHelper($gripWindow)).EnsureHandle()
        Set-ToolWindow $part.gripHwnd
        $part.gripAt = ''
        $gripButton.add_PreviewMouseLeftButtonDown({
            $c = New-Object TpvNative+POINT
            [void][TpvNative]::GetCursorPos([ref]$c)
            Start-PartDrag ([int]$args[0].Tag) $c.X $c.Y
            [void]$args[0].CaptureMouse()
            $args[1].Handled = $true
        })
        $gripButton.add_PreviewMouseMove({
            if ($st.partDrag -and $args[1].LeftButton -eq 'Pressed') {
                $c = New-Object TpvNative+POINT
                [void][TpvNative]::GetCursorPos([ref]$c)
                Move-PartDrag $c.X $c.Y
            }
        })
        $gripButton.add_PreviewMouseLeftButtonUp({
            $args[0].ReleaseMouseCapture()
            Stop-PartDrag
            $args[1].Handled = $true
        })
    }

    function Start-PartDrag([int]$Id, [int]$X, [int]$Y) {
        $part = $parts[$Id]
        if (-not $part.active) { return }
        $r = Get-WindowBounds $part.hwnd
        $st.partDrag = @{ part = $part; startX = $X; startY = $Y; left = [int]$r.Left; top = [int]$r.Top; moved = $false }
    }

    function Move-PartDrag([int]$X, [int]$Y) {
        $d = $st.partDrag
        if (-not $d) { return }
        $dx = $X - $d.startX; $dy = $Y - $d.startY
        if (-not $d.moved -and [math]::Abs($dx) -le 2 -and [math]::Abs($dy) -le 2) { return }
        $d.moved = $true
        [void][TpvNative]::SetWindowPos($d.part.hwnd, [IntPtr](-1), ($d.left + $dx), ($d.top + $dy), 0, 0, 0x0011)
        Update-PartGrips
    }

    function Stop-PartDrag {
        $d = $st.partDrag
        $st.partDrag = $null
        if (-not $d -or -not $d.moved) { return }
        Set-PartsOnScreen
        Update-PartGrips
        Save-WidgetSettings
    }

    # On every part, while the mouse is over it: a + button (add an item to that part) and, on parts 2 and 3,
    # the grip that moves it. The parts let clicks through, so the cursor position is checked instead.
    function Get-PartHwnd($Part) { if ($Part.id -eq 0) { return $st.hwnd } return $Part.hwnd }
    function Test-Near($C, [int]$X, [int]$Y) { return ($C.X -ge $X - 6 -and $C.X -lt $X + 30 -and $C.Y -ge $Y - 6 -and $C.Y -lt $Y + 30) }
    function Update-PartGrips {
        $c = New-Object TpvNative+POINT
        [void][TpvNative]::GetCursorPos([ref]$c)
        $now = Get-Date
        foreach ($part in $parts) {
            if (-not $part.plus) { continue }
            if (-not $part.active -or (Test-SideHidden)) {
                if ($part.grip -and $part.grip.IsVisible) { $part.grip.Hide() }
                if ($part.plus.IsVisible) { $part.plus.Hide() }
                $part.gripAt = ''; $part.plusAt = ''
                continue
            }
            $r = Get-WindowBounds (Get-PartHwnd $part)
            # Just above the corner, so they cover nothing; inside it when the part touches the top of the screen.
            $above = ($r.Top - 26) -ge [Windows.Forms.Screen]::FromHandle((Get-PartHwnd $part)).Bounds.Top
            if ($part.id -eq 0) {
                # Part 1 already has the menu button inside its corner.
                if ($above) { $px = $r.Right - 26; $py = $r.Top - 26 } else { $px = $r.Right - 55; $py = $r.Top + 3 }
                $gx = $null; $gy = $null
            } else {
                $gx = $r.Right - 26
                $gy = $(if ($above) { $r.Top - 26 } else { $r.Top + 3 })
                $px = $gx - 28; $py = $gy
            }
            $over = $c.X -ge $r.Left -and $c.X -lt $r.Right -and $c.Y -ge $r.Top -and $c.Y -lt $r.Bottom
            $over = $over -or (Test-Near $c $px $py) -or ($null -ne $gx -and (Test-Near $c $gx $gy))
            if ($over -or ($st.partDrag -and $st.partDrag.part.id -eq $part.id) -or ($st.pickerPart -and $st.pickerPart.id -eq $part.id)) { $part.gripSeen = $now }
            # Stays a moment after the mouse leaves, so the buttons can be reached from the part.
            $show = $part.gripSeen -and ($now - $part.gripSeen).TotalSeconds -lt 1.0
            if ($show) {
                if (-not $part.plus.IsVisible) { $part.plus.Show(); $part.plusAt = '' }
                if ("$px,$py" -ne $part.plusAt) { $part.plusAt = "$px,$py"; [void][TpvNative]::SetWindowPos($part.plusHwnd, [IntPtr](-1), $px, $py, 0, 0, 0x0011) }
            } elseif ($part.plus.IsVisible) { $part.plus.Hide() }
            if ($part.grip) {
                if ($show -and -not $st.partsLocked) {
                    if (-not $part.grip.IsVisible) { $part.grip.Show(); $part.gripAt = '' }
                    if ("$gx,$gy" -ne $part.gripAt) { $part.gripAt = "$gx,$gy"; [void][TpvNative]::SetWindowPos($part.gripHwnd, [IntPtr](-1), $gx, $gy, 0, 0, 0x0011) }
                } elseif ($part.grip.IsVisible) { $part.grip.Hide() }
            }
        }
        # The list closes once the mouse has been away from it and from its + for a moment.
        if ($st.pickerPart) {
            $pr = Get-WindowBounds $st.pickerHwnd
            $onList = $c.X -ge $pr.Left - 8 -and $c.X -lt $pr.Right + 8 -and $c.Y -ge $pr.Top - 8 -and $c.Y -lt $pr.Bottom + 8
            $pb = Get-WindowBounds $st.pickerPart.plusHwnd
            if ($onList -or (Test-Near $c $pb.Left $pb.Top)) { $st.pickerSeen = $now }
            elseif (($now - $st.pickerSeen).TotalSeconds -gt 1.2) { Hide-AddPicker }
        }
    }

    # ---- + : add an item to a part ----
    [xml]$plusXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add to part" Width="24" Height="24"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize">
  <Button x:Name="PlusButton" Content="+" FontFamily="Segoe UI" FontWeight="Bold" FontSize="18" Foreground="#FFFFFF" Cursor="Hand" Padding="0,-3,0,0">
    <Button.Template>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bg" Background="#D9289A4A" CornerRadius="5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#3CC46A"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Button.Template>
  </Button>
</Window>
"@
    foreach ($part in $parts) {
        $plusWindow = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $plusXaml))
        $plusWindow.Title = "Add to part $($part.id + 1)"
        $plusButton = $plusWindow.FindName('PlusButton')
        $plusButton.Tag = $part.id
        $plusButton.ToolTip = "Add an item to part $($part.id + 1)"
        [Windows.Automation.AutomationProperties]::SetName($plusButton, "Add an item to part $($part.id + 1)")
        $part.plus = $plusWindow
        $part.plusHwnd = (New-Object Windows.Interop.WindowInteropHelper($plusWindow)).EnsureHandle()
        Set-ToolWindow $part.plusHwnd
        $part.plusAt = ''
        $plusButton.add_Click({
            $part = $parts[[int]$args[0].Tag]
            if ($st.pickerPart -and $st.pickerPart.id -eq $part.id) { Hide-AddPicker } else { Show-AddPicker $part }
        })
    }

    [xml]$pickerXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add an item" Width="268" SizeToContent="Height" MaxHeight="520"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
        FontFamily="Segoe UI" Foreground="#FFFFFF">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Margin" Value="2"/>
      <Setter Property="Height" Value="26"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bg" Background="#1C3490" CornerRadius="5" Padding="8,0">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#3F66F5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border Background="#F20E1F5C" CornerRadius="9" BorderBrush="#9D4F76F5" BorderThickness="1.5" Padding="8,7,8,8">
    <DockPanel>
      <TextBlock x:Name="PickTitle" DockPanel.Dock="Top" FontSize="12" FontWeight="Bold" Foreground="#FFD34D" Margin="2,0,0,4"/>
      <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel x:Name="PickList"/></ScrollViewer>
    </DockPanel>
  </Border>
</Window>
"@
    $picker = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $pickerXaml))
    $st.pickerHwnd = (New-Object Windows.Interop.WindowInteropHelper($picker)).EnsureHandle()
    Set-ToolWindow $st.pickerHwnd
    $st.pickerPart = $null
    $st.pickerSeen = Get-Date
    $pickList = $picker.FindName('PickList')
    $blockKeys = @($blockItems | ForEach-Object { $_[0] })

    # The items that are blocks and are not shown yet, by menu group.
    function Show-AddPicker($Part) {
        $pickList.Children.Clear()
        $picker.FindName('PickTitle').Text = "ADD TO PART $($Part.id + 1)"
        $groupGrid = $null; $lastGroup = ''; $count = 0
        foreach ($item in $displayItems) {
            if ($blockKeys -notcontains $item.key -or $st.display[$item.key]) { continue }
            if ($item.group -ne $lastGroup) {
                $lastGroup = $item.group
                $title = New-Object Windows.Controls.TextBlock
                $title.Text = $item.group; $title.FontSize = 10; $title.FontWeight = 'Bold'
                $title.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#9DBBFF')
                $title.Margin = [Windows.Thickness]::new(2, 6, 0, 1)
                [void]$pickList.Children.Add($title)
                $groupGrid = New-Object Windows.Controls.Primitives.UniformGrid
                $groupGrid.Columns = 2
                [void]$pickList.Children.Add($groupGrid)
            }
            $button = New-Object Windows.Controls.Button
            $button.Content = '+  ' + $item.label
            $button.Tag = $item.key
            $button.add_Click({
                $target = $st.pickerPart
                Hide-AddPicker
                if ($target) { Add-DisplayItem ([string]$args[0].Tag) $target }
            })
            [void]$groupGrid.Children.Add($button)
            $count++
        }
        if ($count -eq 0) {
            $none = New-Object Windows.Controls.TextBlock
            $none.Text = 'Everything is already shown.'; $none.Margin = [Windows.Thickness]::new(2, 4, 0, 2); $none.FontSize = 12
            [void]$pickList.Children.Add($none)
        }
        $st.pickerPart = $Part
        $st.pickerSeen = Get-Date
        $picker.Show()
        $picker.UpdateLayout()
        # Under the + button, kept on the screen.
        $pb = Get-WindowBounds $Part.plusHwnd
        $w = [int]($picker.ActualWidth * $st.dpi); $h = [int]($picker.ActualHeight * $st.dpi)
        $area = [Windows.Forms.Screen]::FromHandle($Part.plusHwnd).WorkingArea
        $x = [math]::Max([int]$area.Left, [math]::Min([int]($area.Right - $w), [int]($pb.Right - $w)))
        $y = $pb.Bottom + 4
        if ($y + $h -gt $area.Bottom) { $y = [math]::Max([int]$area.Top, [int]($pb.Top - $h - 4)) }
        [void][TpvNative]::SetWindowPos($st.pickerHwnd, [IntPtr](-1), $x, $y, 0, 0, 0x0011)
    }

    function Hide-AddPicker {
        $st.pickerPart = $null
        if ($picker.IsVisible) { $picker.Hide() }
    }

    # The menu's tick boxes follow items added or removed on the widget itself.
    function Sync-DisplayChecks {
        $st.applyingProfile = $true
        try {
            foreach ($grid in $displayList.Children) {
                if ($grid -isnot [Windows.Controls.Primitives.UniformGrid]) { continue }
                foreach ($box in $grid.Children) { $box.IsChecked = [bool]$st.display[[string]$box.Tag] }
            }
        } finally { $st.applyingProfile = $false }
    }

    function Add-DisplayItem([string]$Key, $Part) {
        if (-not $Key) { return }
        $st.display[$Key] = $true
        # Wherever the block was kept, it now goes to this part.
        foreach ($owner in $parts) {
            if ($owner.id -ne $Part.id -and @($owner.panel.GetOrder()) -contains $Key) { $owner.panel.MoveBlockTo($Key, $Part.panel) }
        }
        Sync-DisplayChecks
        Set-DisplayLayout
        Save-WidgetSettings
    }

    function Remove-DisplayItem([string]$Key) {
        if (-not $Key) { return }
        $st.display[$Key] = $false
        foreach ($one in $parts) { $one.panel.HideBadge() }
        Sync-DisplayChecks
        Set-DisplayLayout
        Save-WidgetSettings
    }
    $st.partDrag = $null   # no part being dragged
    $st.partsLocked = $false
    $lockButton = $menu.FindName('LockButton')
    function Update-LockButton {
        $lockButton.Content = $(if ($st.partsLocked) { 'Locked: click to unlock' } else { 'Lock positions' })
        $lockButton.Foreground = $(if ($st.partsLocked) { $wbalOrange } else { $moveBrush })
        $handleButton.ToolTip = $(if ($st.partsLocked) { 'Click: menu (positions locked)' } else { 'Click: menu | Drag: move' })
        $handleButton.Cursor = $(if ($st.partsLocked) { [Windows.Input.Cursors]::Hand } else { [Windows.Input.Cursors]::SizeAll })
    }
    $lockButton.add_Click({ $st.partsLocked = -not $st.partsLocked; Update-LockButton; Update-PartGrips; Save-WidgetSettings })
    Update-LockButton
    Read-WidgetSettings
    Update-LockButton
    Update-VamRefreshButtons
    Set-BackgroundOpacity $st.bgOpacity
    Set-RouteSpan $st.routeSpan
    Set-AlertScale $st.alertScale
    Set-EmptyRefresh $st.emptyRefresh
    $forceFtpLabel = $menu.FindName('FtpLabel')
    $forceWLabel = $menu.FindName('WPrimeLabel')
    $forceCpLabel = $menu.FindName('CpLabel')
    $forceDurLabel = $menu.FindName('DurLabel')
    $menu.FindName('DurLessButton').add_Click({ Step-ForcedDurability -1 })
    $menu.FindName('DurMoreButton').add_Click({ Step-ForcedDurability 1 })
    $menu.FindName('DurAutoButton').add_Click({ $st.durForced = -1.0; Update-ForceLabels; Save-WidgetSettings })
    $menu.FindName('DurResetButton').add_Click({
        if ($st.durResetArmed -and ((Get-Date) - $st.durResetArmed).TotalSeconds -le 4) {
            $st.durResetArmed = $null
            $args[0].Content = 'Reset learning'
            Reset-Durability
        } else {
            $st.durResetArmed = Get-Date
            $args[0].Content = 'Sure? Click again'
        }
    })
    if ($st.wForced -gt 0) { Set-WPrimeUsed $st.wForced }
    Update-ForceLabels
    $menu.FindName('FtpLessButton').add_Click({ Step-ForcedFtp -1 })
    $menu.FindName('FtpMoreButton').add_Click({ Step-ForcedFtp 1 })
    $menu.FindName('FtpAutoButton').add_Click({ $st.ftpForced = 0.0; Update-ForceLabels; Show-BrakeScore; Save-WidgetSettings })
    $menu.FindName('WPrimeLessButton').add_Click({ Step-ForcedWPrime -1 })
    $menu.FindName('WPrimeMoreButton').add_Click({ Step-ForcedWPrime 1 })
    $menu.FindName('WPrimeAutoButton').add_Click({ $st.wForced = 0.0; Set-WPrimeUsed 0; Update-ForceLabels; Save-WidgetSettings })
    $menu.FindName('CpLessButton').add_Click({ Step-ForcedCp -1 })
    $menu.FindName('AllAutoButton').add_Click({
        $st.ftpForced = 0.0; $st.wForced = 0.0; $st.cpForced = 0.0; $st.durForced = -1.0
        Set-WPrimeUsed 0
        Update-ForceLabels; Show-BrakeScore; Save-WidgetSettings
    })
    foreach ($typed in @(@('FtpLabel', 'ftp'), @('WPrimeLabel', 'w'), @('CpLabel', 'cp'), @('DurLabel', 'dur'))) {
        $box = $menu.FindName($typed[0])
        $box.Tag = $typed[1]
        # The menu never takes the keyboard from the game, except while a value is being typed.
        $box.add_PreviewMouseLeftButtonDown({
            if ($args[0].IsKeyboardFocused) { return }
            Enable-MenuTyping
            [void]$args[0].Focus()
            [void][Windows.Input.Keyboard]::Focus($args[0])
            $args[1].Handled = $true
        })
        $box.add_GotKeyboardFocus({ $args[0].Text = Get-RiderValueText ([string]$args[0].Tag); $args[0].SelectAll() })
        $box.add_PreviewKeyDown({
            if ($args[1].Key -eq 'Return') { $st.riderCommit = $true; [void][Windows.Input.Keyboard]::ClearFocus(); $args[1].Handled = $true }
            elseif ($args[1].Key -eq 'Escape') { $st.riderCommit = $false; [void][Windows.Input.Keyboard]::ClearFocus(); $args[1].Handled = $true }
        })
        $box.add_LostKeyboardFocus({
            $commit = $st.riderCommit -ne $false
            $st.riderCommit = $null
            if ($commit) { Set-RiderValue ([string]$args[0].Tag) $args[0].Text } else { Update-ForceLabels }
            Disable-MenuTyping
        })
    }
    $menu.add_IsVisibleChanged({ if (-not $menu.IsVisible) { [void][Windows.Input.Keyboard]::ClearFocus(); Disable-MenuTyping } })
    foreach ($tabButton in $menu.FindName('TabGrid').Children) { $tabButton.add_Click({ Set-MenuTab ([string]$args[0].Tag); Save-WidgetSettings }) }
    foreach ($profileButton in $menu.FindName('ProfileGrid').Children) { $profileButton.add_Click({ Select-LayoutProfile ([string]$args[0].Tag) }) }
    Set-MenuTab $st.menuTab
    Update-ProfileButtons
    $menu.FindName('CpMoreButton').add_Click({ Step-ForcedCp 1 })
    $menu.FindName('CpAutoButton').add_Click({ $st.cpForced = 0.0; Update-ForceLabels; Save-WidgetSettings })
    foreach ($forceStep in 'FtpLessButton', 'FtpMoreButton', 'WPrimeLessButton', 'WPrimeMoreButton', 'CpLessButton', 'CpMoreButton', 'DurLessButton', 'DurMoreButton') { $menu.FindName($forceStep).add_PreviewMouseLeftButtonUp({ Save-WidgetSettings }) }
    $menu.FindName('EmptyLessButton').add_Click({ Step-EmptyRefresh -1 })
    $menu.FindName('EmptyMoreButton').add_Click({ Step-EmptyRefresh 1 })
    foreach ($emptyStep in 'EmptyLessButton', 'EmptyMoreButton') { $menu.FindName($emptyStep).add_PreviewMouseLeftButtonUp({ Save-WidgetSettings }) }
    $menu.FindName('BannerLessButton').add_Click({ Set-AlertScale ($st.alertScale - 0.1) })
    $menu.FindName('BannerMoreButton').add_Click({ Set-AlertScale ($st.alertScale + 0.1) })
    foreach ($bannerStep in 'BannerLessButton', 'BannerMoreButton') { $menu.FindName($bannerStep).add_PreviewMouseLeftButtonUp({ Save-WidgetSettings }) }
    $alert.add_MouseLeftButtonDown({
        if (-not $st.move) { return }
        $st.editSeen = Get-Date
        try { $alert.DragMove() } catch { }
        Save-AlertPlacement
    })
    foreach ($sizeButton in @(@('AlertSmaller', -0.1), @('AlertLarger', 0.1))) {
        $alert.FindName($sizeButton[0]).Tag = $sizeButton[1]
        $alert.FindName($sizeButton[0]).add_Click({
            if (-not $st.move) { return }
            $st.editSeen = Get-Date
            Set-AlertScale ($st.alertScale + [double]$args[0].Tag)
            Save-WidgetSettings
        })
    }
    $alert.add_MouseWheel({        if (-not $st.move) { return }
        $st.editSeen = Get-Date
        Set-AlertScale ($st.alertScale + $(if ($args[1].Delta -gt 0) { 0.1 } else { -0.1 }))
        Save-WidgetSettings
    })
    $menu.FindName('SpanLessButton').add_Click({ Step-RouteSpan -1 })
    $menu.FindName('SpanMoreButton').add_Click({ Step-RouteSpan 1 })
    foreach ($spanStep in 'SpanLessButton', 'SpanMoreButton') { $menu.FindName($spanStep).add_PreviewMouseLeftButtonUp({ Save-WidgetSettings }) }
    $menu.FindName('BgLessButton').add_Click({ Set-BackgroundOpacity ($st.bgOpacity - 10) })
    $menu.FindName('BgMoreButton').add_Click({ Set-BackgroundOpacity ($st.bgOpacity + 10) })
    foreach ($bgStep in 'BgLessButton', 'BgMoreButton') { $menu.FindName($bgStep).add_PreviewMouseLeftButtonUp({ Save-WidgetSettings }) }
    foreach ($vamButton in $vamRefreshGrid.Children) {
        $vamButton.add_Click({
            Set-VamRefresh ([double]$args[0].Tag)
            Save-WidgetSettings
        })
    }
    $menu.FindName('VamSlowerButton').add_Click({ Step-VamRefresh -1 })
    $menu.FindName('VamFasterButton').add_Click({ Step-VamRefresh 1 })
    # Saved when the button is released, so that holding it does not write the file repeatedly.
    foreach ($vamStep in 'VamSlowerButton', 'VamFasterButton') { $menu.FindName($vamStep).add_PreviewMouseLeftButtonUp({ Save-WidgetSettings }) }
    $displayList = $menu.FindName('DisplayList')
    $menuGroup = $null
    $groupGrid = $null
    $groupBrush = [Windows.Media.BrushConverter]::new().ConvertFromString('#9DBBFF')
    foreach ($item in $displayItems) {
        if ($item.group -ne $menuGroup) {
            $menuGroup = $item.group
            $groupTitle = New-Object Windows.Controls.TextBlock
            $groupTitle.Text = $menuGroup
            $groupTitle.FontSize = 10
            $groupTitle.FontWeight = 'Bold'
            $groupTitle.Foreground = $groupBrush
            $groupTitle.Margin = [Windows.Thickness]::new(2, 5, 0, 1)
            [void]$displayList.Children.Add($groupTitle)
            $groupGrid = New-Object Windows.Controls.Primitives.UniformGrid
            $groupGrid.Columns = 2
            [void]$displayList.Children.Add($groupGrid)
        }
        $box = New-Object Windows.Controls.CheckBox
        $box.Content = $item.label
        $box.Tag = $item.key
        $box.IsChecked = [bool]$st.display[$item.key]
        $onToggle = {
            if ($st.applyingProfile) { return }
            $st.display[[string]$args[0].Tag] = [bool]$args[0].IsChecked
            Set-DisplayLayout
            Save-WidgetSettings
        }
        $box.add_Checked($onToggle)
        $box.add_Unchecked($onToggle)
        [void]$groupGrid.Children.Add($box)
    }
    $scaleLabel = $menu.FindName('ScaleLabel')
    $editButton = $menu.FindName('EditButton')
    $editButton.add_Click({ Switch-EditMode; $menu.Hide() })
    foreach ($partButton in $partsGrid.Children) {
        $partButton.add_Click({
            $count = [int]$args[0].Tag
            Set-PartCount $count
            # A new part starts empty, so editing opens right away to fill it.
            if ($count -gt 1 -and -not $st.move) { Switch-EditMode }
            $menu.Hide()
        })
    }
    $menu.FindName('ResetLayoutButton').add_Click({ if (Test-Confirmed $args[0]) { Set-PartCount 1; $blocks.SetFullKeys([string[]]@()); foreach ($one in $parts) { $one.panel.SetGrowList([string[]]@()) }; $blocks.SetOrder($defaultOrder); Set-FittedHeight; Save-WidgetSettings } })
    $menu.FindName('SmallerButton').add_Click({ Resize-WidgetParts 0.9; Save-WidgetSettings })
    $menu.FindName('LargerButton').add_Click({ Resize-WidgetParts 1.1; Save-WidgetSettings })
    $menu.FindName('ResetSizeButton').add_Click({ Set-FittedHeight; Save-WidgetSettings })
    $toggleButton.add_Click({ Switch-WidgetVisibility })
    $menu.FindName('ResetButton').add_Click({ if (Test-Confirmed $args[0]) { Reset-WidgetStats; $menu.Hide() } })
    # ---- phone screen: a page on the home Wi-Fi, opened from a QR code ----
    $phone = New-Object TpvPhoneServer
    $st.phoneOn = $false
    $st.phoneUrl = ''
    $phoneButton = $menu.FindName('PhoneButton')
    $phonePanel = $menu.FindName('PhonePanel')
    $phoneInfo = $menu.FindName('PhoneInfo')
    $hudModuleNames = [TpvHud]::Names
    # The minimap and the nearest riders list are retired: the game's own ones stay, ours cost too much.
    # Retired: the minimap and nearest riders (6, 8; the game shows its own), and the parts now inside the top panel
    # (stats 0, gear box 1, power 3, W'bal bar 4, draft / brake bars 16).
    $hudRetired = @(0, 1, 3, 4, 6, 8, 16)
    $hudInfoNames = [ordered]@{ name = 'Event name / FREE RIDE'; type = 'Event type'; pos = 'Position / riders'; lap = 'Lap'; next = 'Next point'; groups = 'Groups'; route = 'Route'; dist = 'Distance'; elev = 'Elevation'; watching = 'WATCHING (other rider)'; nextevent = 'EVENT STARTS IN' }
    $hudValueNames = [ordered]@{ '' = '(empty)'; time = 'Time of day'; ride = 'Ride time'; dist = 'Distance'; speed = 'Speed'; climb = 'Climbed'; avgspeed = 'Average speed'; tss = 'TSS'; work = 'Work (kJ)'
        next = 'Next point / finish'; finish = 'To the finish'; draft = 'Draft'; wkg = 'W/kg'; brake = 'Brake'; torque = 'Torque'; power = 'Power'; avgpower = 'Average power'; np = 'Normalized power'
        maxpower = 'Max power'; hr = 'Heart rate'; cadence = 'Cadence'; slope = 'Slope'; wbal = "W'bal %"; lap = 'Lap'; gear = 'Virtual gear'; tactic = 'Tactical position'; power30 = 'Power 30 s'; vam = 'VAM 30 s'; ahead = 'Gap ahead'; behind = 'Gap behind'
        avgcad = 'Average cadence'; maxcad = 'Max cadence'; avghr = 'Average heart rate'; maxhr = 'Max heart rate'; pctftp = 'Power % FTP'; zone = 'Power zone'; ifactor = 'Intensity factor (IF)'
        wbalkj = "W'bal kJ"; wind = 'Wind speed'; headwind = 'Head / tail wind'; alt = 'Altitude'; pos = 'Position'; eventdist = 'Event distance done'; progress = 'Event progress %'; eta = 'Time to the finish'
        pb0 = '30-day best 5 s + ride %'; pb1 = '30-day best 30 s + ride %'; pb2 = '30-day best 1 min + ride %'; pb3 = '30-day best 5 min + ride %'; pb4 = '30-day best 20 min + ride %' }
    function New-HudTitle([string]$Text) {
        $tb = New-Object Windows.Controls.TextBlock
        $tb.Text = $Text; $tb.FontSize = 12; $tb.FontWeight = 'Bold'; $tb.Margin = [Windows.Thickness]::new(2, 8, 0, 4)
        return $tb
    }
    function New-HudChoice([string]$Selected, [string]$List, [int]$Index) {
        $box = New-Object Windows.Controls.ComboBox
        $box.Height = 24; $box.FontSize = 11; $box.Margin = [Windows.Thickness]::new(1)
        foreach ($k in $hudValueNames.Keys) {
            $item = New-Object Windows.Controls.ComboBoxItem
            $item.Content = $hudValueNames[$k]; $item.Tag = $k
            [void]$box.Items.Add($item)
            if ($k -eq $Selected) { $box.SelectedItem = $item }
        }
        $box.Tag = "$List|$Index"
        $box.add_SelectionChanged({
            $parts = ([string]$args[0].Tag).Split('|')
            $key = [string]$args[0].SelectedItem.Tag
            if ($parts[0] -eq 'stats') { $st.hudStats[[int]$parts[1]] = $key } else { $st.hudStrip[[int]$parts[1]] = $key }
            Save-WidgetSettings
        })
        return $box
    }
    $st.hudUi = $null
    $st.hudSyncing = $false
    $hudBrushes = @{ hot = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFD54A'); dark = [Windows.Media.BrushConverter]::new().ConvertFromString('#06103A'); soft = [Windows.Media.BrushConverter]::new().ConvertFromString('#9DBBFF') }
    function New-HudButton([string]$Text) {
        $btn = New-Object Windows.Controls.Button
        $btn.Height = 28; $btn.Margin = [Windows.Thickness]::new(1, 2, 1, 2); $btn.Content = $Text; $btn.FontSize = 11
        return $btn
    }
    function Set-HudHot($Button, [bool]$Hot) {
        if ($Hot) { $Button.Background = $hudBrushes.hot; $Button.Foreground = $hudBrushes.dark; $Button.FontWeight = 'Bold' }
        else { $Button.ClearValue([Windows.Controls.Control]::BackgroundProperty); $Button.ClearValue([Windows.Controls.Control]::ForegroundProperty); $Button.ClearValue([Windows.Controls.Control]::FontWeightProperty) }
    }
    # One small "- 100 % +" with its name above, for the selected part.
    function New-HudStepper([string]$Name, [string]$Key, [double]$Low, [double]$High) {
        $box = New-Object Windows.Controls.StackPanel
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Name; $title.FontSize = 9.5; $title.HorizontalAlignment = 'Center'; $title.Foreground = $hudBrushes.soft
        $row = New-Object Windows.Controls.Grid
        foreach ($wd in '22', '*', '22') { $c = New-Object Windows.Controls.ColumnDefinition; $c.Width = [Windows.GridLengthConverter]::new().ConvertFromString($wd); $row.ColumnDefinitions.Add($c) }
        $value = New-Object Windows.Controls.TextBlock
        $value.FontSize = 11; $value.FontWeight = 'Bold'; $value.HorizontalAlignment = 'Center'; $value.VerticalAlignment = 'Center'
        [Windows.Controls.Grid]::SetColumn($value, 1)
        foreach ($pair in @(@([string][char]0x2212, 0, -0.05), @('+', 2, 0.05))) {
            $btn = New-Object Windows.Controls.Primitives.RepeatButton
            $btn.Content = $pair[0]; $btn.Height = 24; $btn.Delay = 400; $btn.Interval = 120; $btn.Padding = [Windows.Thickness]::new(0)
            $btn.Tag = @{ key = $Key; step = [double]$pair[2]; value = $value; low = $Low; high = $High }
            $btn.add_Click({
                $tag = $args[0].Tag
                $arr = $st[$tag.key]
                $arr[$st.hudPick] = [math]::Round([math]::Max($tag.low, [math]::Min($tag.high, $arr[$st.hudPick] + $tag.step)), 2)
                $tag.value.Text = "$([int][math]::Round(100 * $arr[$st.hudPick])) %"
                $st.hudSizeChanged = $true
                if ($hudHost) { Update-HudData }
            })
            [Windows.Controls.Grid]::SetColumn($btn, [int]$pair[1])
            [void]$row.Children.Add($btn)
        }
        [void]$row.Children.Add($value)
        [void]$box.Children.Add($title); [void]$box.Children.Add($row)
        $box.Margin = [Windows.Thickness]::new(1, 0, 1, 0)
        $st.hudUi.steppers += @{ key = $Key; value = $value }
        return $box
    }
    # The values the stats and the top strip show: only built the first time they are opened (many lists).
    function Build-HudValues {
        $p = $st.hudUi.values
        $p.Children.Clear()
        [void]$p.Children.Add((New-HudTitle 'INFO LINE  (top of the panel; cut at the right when too long)'))
        $grid = New-Object Windows.Controls.Primitives.UniformGrid
        $grid.Columns = 2
        foreach ($k in $hudInfoNames.Keys) {
            $c = New-Object Windows.Controls.CheckBox
            $c.Content = $hudInfoNames[$k]; $c.Tag = $k; $c.IsChecked = $st.hudInfoOff -notcontains $k; $c.FontSize = 10.5; $c.Margin = [Windows.Thickness]::new(1, 2, 1, 2)
            $c.add_Click({
                $k = [string]$args[0].Tag
                $st.hudInfoOff = [string[]]@(@($st.hudInfoOff) | Where-Object { $_ -ne $k })
                if (-not $args[0].IsChecked) { $st.hudInfoOff = [string[]]@(@($st.hudInfoOff) + $k) }
                Save-WidgetSettings; if ($hudHost) { Update-HudData }
            })
            [void]$grid.Children.Add($c)
        }
        [void]$p.Children.Add($grid)
        [void]$p.Children.Add((New-HudTitle 'BARS  (bottom of the panel; the others widen)'))
        $grid = New-Object Windows.Controls.Primitives.UniformGrid
        $grid.Columns = 3
        foreach ($k in 'wbal', 'draft', 'brake') {
            $c = New-Object Windows.Controls.CheckBox
            $c.Content = @{ wbal = "W'bal"; draft = 'Draft'; brake = 'Brake' }[$k]; $c.Tag = $k; $c.IsChecked = $st.hudBarsOff -notcontains $k; $c.FontSize = 10.5; $c.Margin = [Windows.Thickness]::new(1, 2, 1, 2)
            $c.add_Click({
                $k = [string]$args[0].Tag
                $st.hudBarsOff = [string[]]@(@($st.hudBarsOff) | Where-Object { $_ -ne $k })
                if (-not $args[0].IsChecked) { $st.hudBarsOff = [string[]]@(@($st.hudBarsOff) + $k) }
                Save-WidgetSettings; if ($hudHost) { Update-HudData }
            })
            [void]$grid.Children.Add($c)
        }
        [void]$p.Children.Add($grid)
        [void]$p.Children.Add((New-HudTitle 'STATS, TOP LEFT  (8 places; (empty) = left out, the others widen)'))
        $grid = New-Object Windows.Controls.Primitives.UniformGrid
        $grid.Columns = 2
        for ($i = 0; $i -lt 8; $i++) { [void]$grid.Children.Add((New-HudChoice ([string]$st.hudStats[$i]) 'stats' $i)) }
        [void]$p.Children.Add($grid)
        [void]$p.Children.Add((New-HudTitle 'TOP STRIP  (up to 16 places, left to right; (empty) = left out)'))
        $grid = New-Object Windows.Controls.Primitives.UniformGrid
        $grid.Columns = 2
        for ($i = 0; $i -lt 16; $i++) { [void]$grid.Children.Add((New-HudChoice ([string]$st.hudStrip[$i]) 'strip' $i)) }
        [void]$p.Children.Add($grid)
        $st.hudUi.valuesBuilt = $true
    }
    if (-not $hudFeature) {
        $tabGrid = $menu.FindName('TabGrid')
        foreach ($c in @($tabGrid.Children)) { if ([string]$c.Tag -eq 'hud') { $c.Visibility = 'Collapsed' } }
        $tabGrid.Columns = 4
    }
    function Build-HudTab {
        $panel = $menu.FindName('TabHud')
        $panel.Children.Clear()
        $ui = @{ steppers = @(); checks = @(); valuesBuilt = $false }
        $st.hudUi = $ui
        # On / off, and the widgets beside it.
        $top = New-Object Windows.Controls.Primitives.UniformGrid
        $top.Columns = 2
        $ui.on = New-HudButton ''
        $ui.on.ToolTip = 'A full HUD over the game window, placed like the game''s own'
        $ui.on.add_Click({ $st.display['hud'] = -not $st.display['hud']; Save-WidgetSettings; Update-HudTab; Sync-DisplayChecks })
        $ui.side = New-HudButton ''
        $ui.side.ToolTip = 'While the HUD is on the game: keep your usual widgets beside it, or only the HUD'
        $ui.side.add_Click({ $st.hudSideWidgets = -not $st.hudSideWidgets; Save-WidgetSettings; Update-PanelVisibility; $st.sideHiddenNow = Test-SideHidden; Update-HudTab })
        [void]$top.Children.Add($ui.on); [void]$top.Children.Add($ui.side)
        [void]$panel.Children.Add($top)
        # Editing right on the game (the how-to shows on the game itself).
        $ui.edit = New-HudButton ''
        $ui.edit.Height = 32; $ui.edit.FontSize = 12
        $ui.edit.ToolTip = 'On the game: drag = move, yellow edges = width / height, right-click = hide / show, double-click = as it was'
        $ui.edit.add_Click({ Set-HudEditing (-not $st.hudEditing); Update-HudTab })
        [void]$panel.Children.Add($ui.edit)
        # The selected part: the last one clicked on the game, or picked here.
        $ui.pick = New-Object Windows.Controls.ComboBox
        $ui.pick.Height = 26; $ui.pick.Margin = [Windows.Thickness]::new(1, 6, 1, 2); $ui.pick.FontSize = 11
        $ui.pick.ToolTip = 'The part to set: click one on the game while editing, or pick it here'
        for ($i = 0; $i -lt $hudCount; $i++) { $pi = New-Object Windows.Controls.ComboBoxItem; $pi.Content = $hudModuleNames[$i]; if ($hudRetired -contains $i) { $pi.Visibility = 'Collapsed' }; [void]$ui.pick.Items.Add($pi) }
        $ui.pick.add_SelectionChanged({
            if ($st.hudSyncing -or $args[0].SelectedIndex -lt 0) { return }
            $st.hudPick = $args[0].SelectedIndex
            $hudHost.Select($st.hudPick)
            Update-HudTab
        })
        [void]$panel.Children.Add($ui.pick)
        $steps = New-Object Windows.Controls.Primitives.UniformGrid
        $steps.Columns = 3
        [void]$steps.Children.Add((New-HudStepper 'SIZE' 'hudSize' 0.5 2.0))
        [void]$steps.Children.Add((New-HudStepper 'WIDTH' 'hudW' 0.4 3.0))
        [void]$steps.Children.Add((New-HudStepper 'HEIGHT' 'hudH' 0.4 3.0))
        [void]$panel.Children.Add($steps)
        $acts = New-Object Windows.Controls.Primitives.UniformGrid
        $acts.Columns = 2
        $ui.vis = New-HudButton ''
        $ui.vis.add_Click({ $st.hudShow[$st.hudPick] = -not $st.hudShow[$st.hudPick]; Save-WidgetSettings; if ($hudHost) { Update-HudData }; Update-HudTab })
        $back = New-HudButton 'As it was'
        $back.ToolTip = 'This part back to its usual place, size and shape'
        $back.add_Click({ $i = $st.hudPick; $st.hudSize[$i] = 1.0; $st.hudW[$i] = 1.0; $st.hudH[$i] = 1.0; $st.hudOffX[$i] = 0; $st.hudOffY[$i] = 0; $st.hudSizeChanged = $true; if ($hudHost) { Update-HudData }; Update-HudTab })
        [void]$acts.Children.Add($ui.vis); [void]$acts.Children.Add($back)
        [void]$panel.Children.Add($acts)
        $sat = New-Object Windows.Controls.CheckBox
        $sat.Content = "Map: the game's island picture (else satellite)"; $sat.IsChecked = [bool]$st.hudSat; $sat.FontSize = 11; $sat.Margin = [Windows.Thickness]::new(2, 4, 0, 2)
        $sat.add_Click({ $st.hudSat = [bool]$args[0].IsChecked; Save-WidgetSettings })
        [void]$panel.Children.Add($sat)
        # Folded sections: every part (ticked when shown), and the values shown.
        $folds = New-Object Windows.Controls.Primitives.UniformGrid
        $folds.Columns = 2; $folds.Margin = [Windows.Thickness]::new(0, 4, 0, 0)
        $ui.partsBtn = New-HudButton ''
        $ui.partsBtn.add_Click({ $st.hudPartsOpen = -not $st.hudPartsOpen; Update-HudTab })
        $ui.valuesBtn = New-HudButton ''
        $ui.valuesBtn.add_Click({ $st.hudValuesOpen = -not $st.hudValuesOpen; if ($st.hudValuesOpen -and -not $st.hudUi.valuesBuilt) { Build-HudValues }; Update-HudTab })
        [void]$folds.Children.Add($ui.partsBtn); [void]$folds.Children.Add($ui.valuesBtn)
        [void]$panel.Children.Add($folds)
        $ui.parts = New-Object Windows.Controls.StackPanel
        $list = New-Object Windows.Controls.Primitives.UniformGrid
        $list.Columns = 2
        for ($i = 0; $i -lt $hudCount; $i++) {
            $check = New-Object Windows.Controls.CheckBox
            $check.Content = $hudModuleNames[$i]; $check.Tag = $i; if ($hudRetired -contains $i) { $check.Visibility = 'Collapsed' }; $check.FontSize = 10.5; $check.Margin = [Windows.Thickness]::new(1, 2, 1, 2)
            $check.add_Click({ $st.hudShow[[int]$args[0].Tag] = [bool]$args[0].IsChecked; $st.hudPick = [int]$args[0].Tag; Save-WidgetSettings; if ($hudHost) { Update-HudData }; Update-HudTab })
            [void]$list.Children.Add($check)
            $ui.checks += $check
        }
        [void]$ui.parts.Children.Add($list)
        $reset = New-HudButton 'Reset the whole HUD to the game''s layout'
        $reset.Margin = [Windows.Thickness]::new(1, 8, 1, 2)
        $reset.add_Click({
            if (-not (Test-Confirmed $args[0])) { return }
            $st.hudShow = [bool[]]@($true, $true, $true, $true, $true, $true, $true, $true, $true, $true, $true, $true, $false, $false, $true, $true, $true, $true, $true)
            $st.hudSize = [double[]](@(1.0) * $hudCount)
            $st.hudOffX = [double[]]::new($hudCount); $st.hudOffY = [double[]]::new($hudCount); $st.hudW = [double[]](@(1.0) * $hudCount); $st.hudH = [double[]](@(1.0) * $hudCount)
            $st.hudStats = [string[]]@('time', 'ride', 'dist', 'speed', 'climb', 'avgspeed', 'tss', 'work')
            $st.hudStrip = [string[]]@('next', 'draft', 'wkg', 'brake', 'torque', 'headwind', 'zone', 'ahead', 'behind', '', '', '', '', '', '', '')
            $st.hudSat = $true
            $st.hudInfoOff = [string[]]@()
            $st.hudBarsOff = [string[]]@()
            Save-WidgetSettings; if ($hudHost) { Update-HudData }
            if ($st.hudUi.valuesBuilt) { Build-HudValues }
            Update-HudTab
        })
        [void]$ui.parts.Children.Add($reset)
        [void]$panel.Children.Add($ui.parts)
        $ui.values = New-Object Windows.Controls.StackPanel
        [void]$panel.Children.Add($ui.values)
        if ($st.hudValuesOpen) { Build-HudValues }
    }
    # Only texts and states change: fast enough to run on every click or wheel step.
    function Update-HudTab {
        if (-not $st.hudUi) { Build-HudTab }
        $ui = $st.hudUi
        if ($null -eq $st.hudPick -or $st.hudPick -lt 0 -or $st.hudPick -ge $hudCount) { $st.hudPick = 3 }
        $st.hudSyncing = $true
        try {
            $ui.on.Content = $(if ($st.display['hud']) { 'HUD: ON' } else { 'HUD: OFF' }); Set-HudHot $ui.on ([bool]$st.display['hud'])
            $ui.side.Content = $(if ($st.hudSideWidgets) { 'Widgets: SHOWN' } else { 'Widgets: HIDDEN' })
            $ui.edit.Content = $(if ($st.hudEditing) { 'DONE EDITING' } else { 'EDIT THE HUD ON THE GAME' }); Set-HudHot $ui.edit ([bool]$st.hudEditing)
            if ($ui.pick.SelectedIndex -ne [int]$st.hudPick) { $ui.pick.SelectedIndex = [int]$st.hudPick }
            foreach ($sp in $ui.steppers) { $sp.value.Text = "$([int][math]::Round(100 * $st[$sp.key][$st.hudPick])) %" }
            $ui.vis.Content = $(if ($st.hudShow[$st.hudPick]) { 'Hide it' } else { 'Show it' })
            for ($i = 0; $i -lt $hudCount; $i++) { $ui.checks[$i].IsChecked = [bool]$st.hudShow[$i] }
            $ui.partsBtn.Content = "ALL PARTS  $(if ($st.hudPartsOpen) { [char]0x25B4 } else { [char]0x25BE })"; Set-HudHot $ui.partsBtn ([bool]$st.hudPartsOpen)
            $ui.valuesBtn.Content = "VALUES  $(if ($st.hudValuesOpen) { [char]0x25B4 } else { [char]0x25BE })"; Set-HudHot $ui.valuesBtn ([bool]$st.hudValuesOpen)
            $ui.parts.Visibility = $(if ($st.hudPartsOpen) { 'Visible' } else { 'Collapsed' })
            $ui.values.Visibility = $(if ($st.hudValuesOpen) { 'Visible' } else { 'Collapsed' })
        } finally { $st.hudSyncing = $false }
    }

    Update-HudTab

    # ---- game HUD: drawn on its own thread by $hudHost (hud.ps1, TpvHudHost). The widget hands it its data through
    # $hudLink and gets back what the rider did on it as events (Receive-HudEvents); it never waits on the HUD. ----
    $st.hudEditing = $false
    $st.hudOn = $false
    $st.hudNear = $null; $st.hudGroups = $null; $st.hudResults = $null; $st.hudResultsAt = [datetime]::MinValue
    $st.hudBibs = @{}; $st.hudBibsAt = [datetime]::MinValue; $st.hudError = ''; $st.hudTrends = @{}
    $st.hudEvent = $null; $st.hudEventAt = [datetime]::MinValue
    # Publishes a copy of $hudData; the HUD takes it on its own thread.
    function Send-HudFrame { $hudLink.Commit() }
    # While editing, the HUD takes the mouse (it is click-through otherwise).
    function Set-HudOnly([bool]$On) {
        if ($On -and -not $hudFeature) { return }
        $st.hudOnly = $On
        if ($On) {
            $st.hidden = $false
            if (-not $st.display['hud']) { $st.display['hud'] = $true; Save-WidgetSettings; Sync-DisplayChecks }
        }
        $handle.Visibility = $(if ($On) { 'Hidden' } else { 'Visible' })
        if ($menu.IsVisible) { $menu.Hide() }
        $st.sideHiddenNow = Test-SideHidden; Update-PanelVisibility
        Sync-WbalPhrase
        if ($st.trayWidget) { $st.trayWidget.Checked = -not $On }
    }
    # Says the HUD runs: a small pill at the top of the main screen for 5 s (Windows may silence notifications,
    # and the tray icon is often hidden), and the Windows notification too.
    function Show-TrayNote([string]$Title) {
        $more = 'Shows over the game once you ride  |  Menu: Ctrl+Alt+F11 over the game, or the HUD icon near the clock'
        try {
            if ($st.noteWin) { $st.noteWin.Close() }
            $w = New-Object Windows.Window
            $w.WindowStyle = 'None'; $w.AllowsTransparency = $true; $w.Background = [Windows.Media.Brushes]::Transparent
            $w.Topmost = $true; $w.ShowInTaskbar = $false; $w.ShowActivated = $false; $w.Focusable = $false; $w.ResizeMode = 'NoResize'
            $w.SizeToContent = 'WidthAndHeight'; $w.Title = 'TPV HUD note'
            $bd = New-Object Windows.Controls.Border
            $bd.Background = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(11, 26, 82))
            $bd.BorderBrush = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(47, 91, 214)); $bd.BorderThickness = 2
            $bd.CornerRadius = 10; $bd.Padding = [Windows.Thickness]::new(22, 10, 22, 12)
            $sp = New-Object Windows.Controls.StackPanel
            $t1 = New-Object Windows.Controls.TextBlock; $t1.Text = $Title.ToUpperInvariant(); $t1.FontSize = 20; $t1.FontWeight = 'Bold'; $t1.Foreground = [Windows.Media.Brushes]::White; $t1.HorizontalAlignment = 'Center'
            $t2 = New-Object Windows.Controls.TextBlock; $t2.Text = $more; $t2.FontSize = 13; $t2.FontWeight = 'SemiBold'; $t2.Margin = [Windows.Thickness]::new(0, 4, 0, 0); $t2.HorizontalAlignment = 'Center'
            $t2.Foreground = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(157, 187, 255))
            [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2); $bd.Child = $sp; $w.Content = $bd
            $w.Left = -20000; $w.Top = -20000
            $w.Show()
            $wa = [Windows.SystemParameters]::WorkArea
            $w.Left = $wa.Left + ($wa.Width - $w.ActualWidth) / 2; $w.Top = $wa.Top + 24
            $st.noteWin = $w
            $tm = New-Object Windows.Threading.DispatcherTimer
            $tm.Interval = [TimeSpan]::FromSeconds(5)
            $tm.Tag = $w
            $tm.add_Tick({ $args[0].Stop(); try { $args[0].Tag.Close() } catch { }; if ($st.noteWin -eq $args[0].Tag) { $st.noteWin = $null } })
            $tm.Start()
        } catch { }
        if ($tray) { try { $tray.ShowBalloonTip(5000, $Title, $more, [Windows.Forms.ToolTipIcon]::Info) } catch { } }
    }
    function Open-HudSettings([switch]$OverGame) {
        $st.menuOverGame = [bool]$OverGame -or $st.hudOnly
        $menu.MaxHeight = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea.Height / $st.dpi - 8
        Set-MenuTab 'hud'
        $menu.Show()
        Set-MenuPosition
    }
    function Set-HudEditing([bool]$On) {
        $st.hudEditing = $On
        $hudHost.SetEditing($On)
        if ($On -and -not $st.display['hud']) { $st.display['hud'] = $true; Save-WidgetSettings; Sync-DisplayChecks }
        if (-not $On) { $st.hudSizeChanged = $true }
    }
    # What the rider did on the HUD, and the HUD's errors, handled on the widget's own thread.
    function Receive-HudEvents {
        $e = $null
        while ($hudHost.TryEvent([ref]$e)) {
            $lay = $hudHost.LayoutCopy()
            switch ($e) {
                'moved' { for ($i = 0; $i -lt $hudCount; $i++) { $st.hudOffX[$i] = $lay.OffX[$i]; $st.hudOffY[$i] = $lay.OffY[$i]; $st.hudW[$i] = $lay.SizeW[$i]; $st.hudH[$i] = $lay.SizeH[$i] }; $st.hudSizeChanged = $true; foreach ($l in $st.hudShapeLabels) { $l.Text = "$([int][math]::Round(100 * $st[$l.Tag][$st.hudPick])) %" } }
                'resized' { for ($i = 0; $i -lt $hudCount; $i++) { $st.hudSize[$i] = $lay.Size[$i] }; $st.hudSizeChanged = $true; Update-HudTab }
                'show' { for ($i = 0; $i -lt $hudCount; $i++) { $st.hudShow[$i] = [bool]$lay.Show[$i] }; Save-WidgetSettings; Update-HudTab }
                'selected' { if ($hudHost.Selected -ge 0) { $st.hudPick = $hudHost.Selected; Update-HudTab } }
                'done' { Set-HudEditing $false; Update-HudTab }
                'menu' { if ($menu.IsVisible) { $menu.Hide() } else { Open-HudSettings -OverGame } }
                'editend' { if ($st.hudEditing) { Set-HudEditing $false; Update-HudTab } }
            }
        }
        $m = $null
        while ($hudHost.TryError([ref]$m)) { try { "hud thread $m" | Out-File -LiteralPath $logPath -Append -Encoding utf8 } catch { } }
    }

    function Format-HudGap([double]$Seconds) {
        $sign = $(if ($Seconds -lt 0) { '-' } else { '+' })
        $a = [int][math]::Round([math]::Abs($Seconds))
        return '{0}{1}:{2:00}' -f $sign, [math]::Floor($a / 60), ($a % 60)
    }
    function Format-HudGroupGap([double]$Ms) {
        $a = [math]::Max(0, $Ms / 1000)
        if ($a -lt 60) { return "$([int][math]::Round($a)) s" }
        return '{0}:{1:00}' -f [math]::Floor($a / 60), ([int][math]::Round($a) % 60)
    }

    # A group keeps its key while it lives: its leader, else the range of groups it gathers.
    function Get-HudGroupKey($g) {
        if ($g.isPeloton) { return 'peloton' }
        if ([string]$g.leader -and [int]$g.groupNum2 -le 0) { return [string]$g.leader }
        return "g$([int]$g.groupNum1)-$([int]$g.groupNum2)"
    }

    # Once a second: the riders, groups, entries and results the game shares.
    function Update-HudRace {
        $dir = Split-Path -Parent $FocusFile
        $now = Get-Date
        if (($now - $st.hudEventAt).TotalSeconds -ge 5) {
            $st.hudEventAt = $now
            $st.hudEvent = $null
            try {
                $path = Join-Path $dir 'event.json'
                $info = New-Object IO.FileInfo $path
                # Only while the game keeps writing it: the file stays after the event.
                if ($info.Exists -and ([datetime]::UtcNow - $info.LastWriteTimeUtc).TotalSeconds -le 20) {
                    $x = (Read-SharedText $path) | ConvertFrom-Json
                    $e = @($x)[0]
                    if ($e -and $e.name) { $st.hudEvent = @{ name = [string]$e.name; type = [string]$e.type; route = [string]$e.route; distance = [double]$e.distance; height = [double]$e.height } }
                }
            } catch { }
        }
        # ConvertFrom-Json hands a JSON list over as one object: kept in a variable first, then listed.
        try { $x = (Read-SharedText (Join-Path $dir 'nearest.json')) | ConvertFrom-Json; $st.hudNear = @($x) } catch { $st.hudNear = $null }
        try { $x = (Read-SharedText (Join-Path $dir 'groups.json')) | ConvertFrom-Json; $st.hudGroups = @($x); Repair-GroupGaps $st.hudGroups } catch { $st.hudGroups = $null }
        if (($now - $st.hudBibsAt).TotalSeconds -ge 30) {
            $st.hudBibsAt = $now
            try {
                $x = (Read-SharedText (Join-Path $dir 'entries.json')) | ConvertFrom-Json; $entries = @($x)
                $bibs = @{}
                foreach ($e in $entries) { if ($e -and $e.name) { $bibs[[string]$e.name] = [string]$e.bibNum } }
                $st.hudBibs = $bibs
            } catch { }
        }
        if (($now - $st.hudResultsAt).TotalSeconds -ge 5) {
            $st.hudResultsAt = $now
            try { $x = (Read-SharedText (Join-Path $dir 'resultsIndv.json')) | ConvertFrom-Json; $st.hudResults = @($x | Where-Object { $_ -and [double]$_.time -gt 0 }) } catch { $st.hudResults = $null }
        }
        # The gap of every group to you, and how it moves (s/min over the last 90 s).
        $f = $st.lastFocus
        $list = @($st.hudGroups | Where-Object { $_ -and $_.timeGap1 -is [ValueType] })
        $near = @($st.hudNear | Where-Object { $_ -and $_.timeGap -is [ValueType] })
        $gaps = $(if ($f -and $list.Count -and $near.Count) { Get-GroupGaps $list $near ([string]$f.name) } else { $null })
        if (-not $gaps) { $st.hudTrends.Clear(); return }
        $seen = @{}
        foreach ($g in $list) {
            $key = Get-HudGroupKey $g
            $seen[$key] = $true
            if (-not $st.hudTrends.ContainsKey($key)) { $st.hudTrends[$key] = @{ key = ''; samples = (New-Object System.Collections.ArrayList); rate = $null } }
            $tr = $st.hudTrends[$key]
            $lead = [double]$g.timeGap1
            # A group ahead is measured to its last rider, one behind to its first.
            $edge = $(if ($lead -lt $gaps.mine -and [int]$g.groupNum2 -gt 0) { [double]$g.timeGap2 } else { $lead })
            $tr.rate = Update-GroupTrend $tr @{ key = $key; gap = [math]::Abs($edge - $gaps.mine) / 1000 } $now
        }
        foreach ($k in @($st.hudTrends.Keys)) { if (-not $seen[$k]) { $st.hudTrends.Remove($k) } }
    }

    function Set-HudBests {
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $cur = $bestTracker.Current()
        for ($i = 0; $i -lt 5; $i++) {
            $ref = Get-Best30 $i
            $hudData.BestRef[$i] = $ref
            $hudData.BestRide[$i] = [double]$st.rideMax[$i]
            $hudData.BestNow[$i] = [double]$cur[$i]
            $hudData.BestRecord[$i] = [bool]($st.inRecord[$i] -and $st.recordFrom[$i] -gt 0)
            $hudData.BestDate[$i] = $(if ($ref -le 0) { '' } elseif ($st.sessionBest[$i] -ge [double]$bests.Best[$i] -and $st.sessionBest[$i] -gt 0) { 'today' } else { $bests.BestDate[$i].ToString('d MMM', $inv) })
        }
        $hudData.BestNote = $(if (-not $bests.Done) { 'reading rides...' } elseif ($bests.Error) { 'files unreadable' } elseif ($bests.Rides -eq 0) { 'no ride yet' } else { "$($bests.Rides) rides" })
    }
    function Update-HudData {
        $f = $st.lastFocus
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $hudData.Live = ($st.dataState -eq 'live')
        $hudData.LayoutSeq = $hudHost.LayoutTaken
        # The HUD keeps its own newest places while a part is being dragged on it (TpvHud.Apply).
        for ($i = 0; $i -lt $hudCount; $i++) { $hudData.Retired[$i] = $hudRetired -contains $i; $hudData.Show[$i] = [bool]$st.hudShow[$i] -and $hudRetired -notcontains $i; $hudData.Size[$i] = [double]$st.hudSize[$i]; $hudData.OffX[$i] = [double]$st.hudOffX[$i]; $hudData.OffY[$i] = [double]$st.hudOffY[$i]; $hudData.SizeW[$i] = [double]$st.hudW[$i]; $hudData.SizeH[$i] = [double]$st.hudH[$i] }
        Set-HudBests
        # Riding: the ride clock or the wheel turns, or (event warm-up on the grid: clock and speed stay at 0) power or
        # cadence, or the game writes the event's file.
        $pos = { param($v) ($v -is [ValueType]) -and [double]$v -gt 0 }
        $riding = $st.dataState -eq 'live' -and $f -and ((& $pos $f.time) -or (& $pos $f.speed) -or (& $pos $f.power) -or (& $pos $f.cadence) -or $null -ne $st.hudEvent)
        # Tactical position from the arrow keys pressed in the game (its log is locked during a ride); back to the
        # automatic line between rides.
        [TpvGearKeys]::GamePids = $hudHost.GamePids
        # First the game's own indicator (read off its window: the Kickr Bike's buttons never reach the keyboard, and the
        # game goes back to the middle by itself); the arrow keys only when it cannot be read.
        [TpvTacticReader]::GamePids = $hudHost.GamePids
        [TpvTacticReader]::Active = [bool]$riding
        $seen = $(if ($riding) { [TpvTacticReader]::Side } else { -2 })
        if (-not $riding) { [TpvGearKeys]::Side = 0; $st.tacticSeq = [TpvGearKeys]::SideSeq; if ($st.logTactic -notlike 'TURN*') { $st.logTactic = '' } }
        elseif ($seen -ne -2) {
            $st.logTactic = $(if ($seen -lt 0) { "$([char]0x25C0) LEFT" } elseif ($seen -gt 0) { "RIGHT $([char]0x25B6)" } else { '' })
            [TpvGearKeys]::Side = $seen; $st.tacticSeq = [TpvGearKeys]::SideSeq
        }
        elseif ([TpvGearKeys]::SideSeq -ne $st.tacticSeq) {
            $st.tacticSeq = [TpvGearKeys]::SideSeq
            $st.logTactic = $(if ([TpvGearKeys]::Side -lt 0) { "$([char]0x25C0) LEFT" } elseif ([TpvGearKeys]::Side -gt 0) { "RIGHT $([char]0x25B6)" } else { '' })
        }
        $menuSeen = Test-GameMenu
        $inMenu = $riding -and -not $st.hudEditing -and $menuSeen
        $hudData.Waiting = -not $riding -or $inMenu
        $hudData.WaitText = $(if ($inMenu) { 'TPV HUD  -  GAME MENU' } elseif ($st.dataState -ne 'live') { 'TPV HUD  -  WAITING FOR THE GAME' } else { 'TPV HUD  -  READY, WAITING FOR THE RIDE' })
        if (-not $riding) { $hudData.StripEvent = $(if ($st.hudInfoOff -contains 'nextevent') { '' } else { Format-NextEvent }) }
        if (-not $f) { Send-HudFrame; return }
        function N($v) { if ($v -is [ValueType]) { return [double]$v } return [double]::NaN }
        function I($v) { $x = N $v; if ([double]::IsNaN($x)) { return '--' } return ([int][math]::Round($x)).ToString($inv) }
        $time = N $f.time; $dist = N $f.distance; $speedMs = (N $f.speed) / 1000; $kmh = $speedMs * 3.6
        $power = N $f.power; $cad = N $f.cadence; $kg = [double]$st.coach.mass - 8
        $key = Get-KeyPoint $f
        function D([double]$m) { if ([double]::IsNaN($m) -or $m -lt 0) { return @('--', '') } if ($m -ge 1000) { return @(($m / 1000).ToString('0.0', $inv), 'km') } return @(([int]$m).ToString($inv), 'm') }
        $laps = [int](N $f.eventLapsTotal)
        $lapText = $(if ($laps -gt 1) { "$([math]::Min($laps, [math]::Max(1, [int](N $f.eventLapsDone) + 1)))/$laps" } else { '' })
        $fin = $(if ((N $f.eventDistanceTotal) -gt 0) { D ([math]::Max(0, (N $f.eventDistanceTotal) - (N $f.eventDistanceDone))) } else { @('--', '') })
        $next = $(if ($key) { D $key.meters } else { @('--', '') })
        $ftpNow = [double](Get-FtpUsed)
        # Every value the stats and the strip can show: label, value, unit.
        $v = @{
            time = @('TIME', (Get-Date).ToString('HH:mm'), '')
            ride = @('RIDE', $(if ($time -ge 0) { Format-RideDuration $time } else { '--' }), '')
            dist = @('DIST', $(if ($dist -ge 0) { ($dist / 1000).ToString('0.0', $inv) } else { '--' }), 'km')
            speed = @('SPEED', $(if ($kmh -ge 0) { ([int][math]::Round($kmh)).ToString($inv) } else { '--' }), 'km/h')
            climb = @('CLIMB', (I $f.height), 'm')
            avgspeed = @('AVG', $(if ($time -gt 0 -and $dist -gt 0) { ($dist / $time * 3.6).ToString('0.0', $inv) } else { '--' }), 'km/h')
            tss = @('TSS', (I $f.tss), '')
            work = @('WORK', (I $f.calories), 'kJ')
            next = @($(if ($key) { $key.label } else { 'NEXT POINT' }), $next[0], $next[1])
            finish = @('TO FINISH', $fin[0], $fin[1])
            draft = @('DRAFT', (I $f.draft), '%')
            wkg = @('W/KG', $(if ($kg -gt 30 -and $power -ge 0) { ($power / $kg).ToString('0.0', $inv) } else { '--' }), '')
            brake = @('BRAKE', (I $f.brakeStrength), '%')
            torque = @('TORQUE', $(if ($cad -gt 0 -and $power -ge 0) { ([int][math]::Round($power / ($cad * 2 * [math]::PI / 60))).ToString($inv) } else { '0' }), 'Nm')
            power = @('POWER', (I $f.power), 'W')
            avgpower = @('AVG POWER', (I $f.avgPower), 'W')
            np = @('NP', (I $f.nrmPower), 'W')
            maxpower = @('MAX POWER', (I $f.maxPower), 'W')
            hr = @('HR', $(if ((N $f.heartrate) -gt 0) { I $f.heartrate } else { '--' }), 'bpm')
            cadence = @('CADENCE', (I $f.cadence), 'rpm')
            slope = @('SLOPE', (I $f.slope), '%')
            wbal = @("W'BAL", $(if ($st.wbal -and $st.wbal.wPrime -gt 0) { ([int][math]::Round(100 * [double]$st.wbal.value / [double]$st.wbal.wPrime)).ToString($inv) } else { '--' }), '%')
            lap = @('LAP', $(if ($lapText) { $lapText } else { '--' }), '')
            gear = @('GEAR', $(if ($st.logGear) { $st.logGear } else { '--' }), '')
            tactic = @('TACTIC', $(if ($st.logTactic) { $st.logTactic } else { 'AUTO' }), '')
            power30 = @('POWER 30S', [string]$ui.Power30Text.Text, '')
            vam = @('VAM 30S', [string]$ui.VamText.Text, '')
            ahead = @('AHEAD', [string]$ui.AheadText.Text, '')
            behind = @('BEHIND', [string]$ui.BehindText.Text, '')
            avgcad = @('AVG CAD', (I $f.avgCadence), 'rpm')
            maxcad = @('MAX CAD', (I $f.maxCadence), 'rpm')
            avghr = @('AVG HR', $(if ((N $f.avgHeartrate) -gt 0) { I $f.avgHeartrate } else { '--' }), 'bpm')
            maxhr = @('MAX HR', $(if ((N $f.maxHeartrate) -gt 0) { I $f.maxHeartrate } else { '--' }), 'bpm')
            pctftp = @('% FTP', $(if ($ftpNow -gt 0 -and $power -ge 0) { ([int][math]::Round(100 * $power / $ftpNow)).ToString($inv) } else { '--' }), '%')
            zone = @('ZONE', $(if ($ftpNow -gt 0 -and $power -ge 0) { $z = 100 * $power / $ftpNow; 'Z' + $(if ($z -lt 55) { 1 } elseif ($z -lt 75) { 2 } elseif ($z -lt 90) { 3 } elseif ($z -lt 105) { 4 } elseif ($z -lt 120) { 5 } elseif ($z -lt 150) { 6 } else { 7 }) } else { '--' }), '')
            ifactor = @('IF', $(if ($ftpNow -gt 0 -and (N $f.nrmPower) -gt 0) { ((N $f.nrmPower) / $ftpNow).ToString('0.00', $inv) } else { '--' }), '')
            wbalkj = @("W'BAL", $(if ($st.wbal -and $st.wbal.wPrime -gt 0) { ([double]$st.wbal.value / 1000).ToString('0.0', $inv) } else { '--' }), 'kJ')
            wind = @('WIND', $(if ((N $f.windSpeed) -ge 0) { ([int][math]::Round((N $f.windSpeed) / 1000 * 3.6)).ToString($inv) } else { '--' }), 'km/h')
            headwind = @($(if ([math]::Cos((N $f.windAngle) * [math]::PI / 180) -ge 0) { 'HEADWIND' } else { 'TAILWIND' }), $(if ((N $f.windSpeed) -ge 0) { ([int][math]::Round([math]::Abs((N $f.windSpeed) / 1000 * 3.6 * [math]::Cos((N $f.windAngle) * [math]::PI / 180)))).ToString($inv) } else { '--' }), 'km/h')
            alt = @('ALTITUDE', $(if ($f.altitude -is [ValueType]) { ([int][math]::Round((N $f.altitude) / 100)).ToString($inv) } else { '--' }), 'm')
            pos = @('POSITION', $(if ((N $f.eventPosition) -gt 0) { I $f.eventPosition } else { '--' }), '')
            eventdist = @('EVENT DIST', $(if ((N $f.eventDistanceDone) -gt 0) { ((N $f.eventDistanceDone) / 1000).ToString('0.0', $inv) } else { '--' }), 'km')
            progress = @('PROGRESS', $(if ((N $f.eventDistanceTotal) -gt 0) { ([int][math]::Min(100, [math]::Floor(100 * (N $f.eventDistanceDone) / (N $f.eventDistanceTotal)))).ToString($inv) } else { '--' }), '%')
            eta = @('TO FINISH', $(if ((N $f.eventDistanceTotal) -gt 0 -and $kmh -gt 5) { Format-RideDuration ([math]::Max(0, (N $f.eventDistanceTotal) - (N $f.eventDistanceDone)) / ($kmh / 3.6)) } else { '--' }), '')
        }
        for ($pi = 0; $pi -lt 5; $pi++) {
            $ref = Get-Best30 $pi
            $v["pb$pi"] = @("BEST $($bestNames[$pi]) $(if ($ref -gt 0) { "$([int][math]::Round($ref)) W" } else { '--' })", $(if ($ref -gt 0 -and $st.rideMax[$pi] -gt 0) { ([int][math]::Round(100 * $st.rideMax[$pi] / $ref)).ToString($inv) } else { '--' }), '%')
        }
        $lab = New-Object 'string[]' 8; $val = New-Object 'string[]' 8; $uni = New-Object 'string[]' 8
        for ($i = 0; $i -lt 8; $i++) { $c = $v[[string]$st.hudStats[$i]]; if ($c) { $lab[$i] = $c[0]; $val[$i] = $c[1]; $uni[$i] = $c[2] } }
        $hudData.StatLabels = $lab; $hudData.StatValues = $val; $hudData.StatUnits = $uni
        $lab = New-Object 'string[]' 16; $val = New-Object 'string[]' 16; $uni = New-Object 'string[]' 16
        for ($i = 0; $i -lt 16; $i++) { $c = $v[[string]$st.hudStrip[$i]]; if ($c) { $lab[$i] = $c[0]; $val[$i] = $c[1]; $uni[$i] = $c[2] } }
        $hudData.StripLabels = $lab; $hudData.StripValues = $val; $hudData.StripUnits = $uni
        # The line under the strip: "WATCHING name" when the game shows another rider, and your next event.
        Update-GameAccount
        $focusName = ([string]$f.name).Trim()
        $hudData.StripWatch = $(if ($st.hudInfoOff -notcontains 'watching' -and $st.ownName -and $focusName -and $focusName -ne $st.ownName) { $focusName } else { '' })
        $hudData.StripEvent = $(if ($st.hudInfoOff -contains 'nextevent') { '' } else { Format-NextEvent })
        $hudData.BarWbal = $st.hudBarsOff -notcontains 'wbal'; $hudData.BarDraft = $st.hudBarsOff -notcontains 'draft'; $hudData.BarBrake = $st.hudBarsOff -notcontains 'brake'
        # The game info line: the event, the race and the next point, most important first (cut at the right when too long).
        $il = New-Object System.Collections.Generic.List[string]; $iv = New-Object System.Collections.Generic.List[string]
        function Add-Info([string]$Key, [string]$Label, [string]$Value) { if ($Value -and $st.hudInfoOff -notcontains $Key) { $il.Add($Label); $iv.Add($Value) } }
        $inEvent = (N $f.eventDistanceTotal) -gt 0
        $ev = $st.hudEvent
        if ($inEvent) {
            if ($ev) { Add-Info name '' $ev.name.ToUpperInvariant(); Add-Info type '' $ev.type.ToUpperInvariant() } else { Add-Info name '' 'EVENT' }
            $riders = [math]::Max($st.hudBibs.Count, @($st.hudNear).Count)
            if ((N $f.eventPosition) -gt 0) { Add-Info pos 'POS' $(if ($riders -gt 0) { "$(I $f.eventPosition) / $riders" } else { I $f.eventPosition }) }
            elseif ($riders -gt 0) { Add-Info pos 'RIDERS' "$riders" }
            if ($laps -gt 1) { Add-Info lap 'LAP' $lapText }
            if ($key) { Add-Info next $key.label "$($next[0]) $($next[1])" }
            $gc = @($st.hudGroups | Where-Object { $_ }).Count
            if ($gc -gt 0) { Add-Info groups 'GROUPS' "$gc" }
            if ($ev -and $ev.route) { Add-Info route 'ROUTE' $ev.route }
            if ($ev -and $ev.distance -gt 0) { Add-Info dist 'DIST' "$(($ev.distance / 1000).ToString('0.0', $inv)) km" }
            if ($ev -and $ev.height -gt 0) { Add-Info elev 'ELEV' "$([int]$ev.height) m" }
        } else {
            Add-Info name '' 'FREE RIDE'
            if ($st.routeName) { Add-Info route 'ROUTE' ([string]$st.routeName) }
            if ($key) { Add-Info next $key.label "$($next[0]) $($next[1])" }
        }
        $hudData.InfoLabels = $il.ToArray(); $hudData.InfoValues = $iv.ToArray()
        # The box: virtual gear once you shift, else the lap in a race of several laps; the tactical choice under it.
        if ($st.logGear) { $hudData.BoxLabel = 'GEAR'; $hudData.BoxValue = $st.logGear }
        elseif ($lapText) { $hudData.BoxLabel = 'LAP'; $hudData.BoxValue = $lapText }
        else { $hudData.BoxLabel = 'TACTICS'; $hudData.BoxValue = '' }
        $hudData.BoxNote = $st.logTactic
        $hr = N $f.heartrate
        $hudData.Hr = $(if ($hr -gt 0) { I $hr } else { '--' }); $hudData.HrSub = $(if ($hr -gt 0) { "$(I $f.avgHeartrate) / $(I $f.maxHeartrate)" } else { '' })
        $hudData.Power = I $f.power; $hudData.PowerSub = "$(I $f.avgPower) / $(I $f.nrmPower) / $(I $f.maxPower)"
        $hudData.Cadence = I $f.cadence; $hudData.CadenceSub = "$(I $f.avgCadence) / $(I $f.maxCadence)"
        $hudData.PowerNow = $power; $hudData.Ftp = [double](Get-FtpUsed); $hudData.HrNow = $hr
        $mx = N $f.maxHeartrate; $hudData.HrMax = $(if ($mx -gt 175) { $mx } else { 175 })
        if ($st.wbal -and $st.wbal.wPrime -gt 0) {
            $pct = 100 * [double]$st.wbal.value / [double]$st.wbal.wPrime
            $hudData.WbalPct = $pct; $hudData.WbalText = "$([int][math]::Round($pct)) %  $(([double]$st.wbal.value / 1000).ToString('0.0', $inv)) kJ"
        } else { $hudData.WbalPct = [double]::NaN }
        $hudData.WindFrom = N $f.windAngle; $hudData.WindKmh = (N $f.windSpeed) / 1000 * 3.6; $hudData.SlopeNow = N $f.slope

        $me = [string]$f.name
        $near = @($st.hudNear | Where-Object { $_ -and $_.timeGap -is [ValueType] })
        # The minimap and the nearest riders are retired: no longer fed.

        # Groups, front to back, yours in blue.
        $hudData.ClearGroups()
        $list = @($st.hudGroups | Where-Object { $_ -and $_.timeGap1 -is [ValueType] })
        # Only in an event (user's choice), the same test as the info line.
        if ($hudData.Show[7] -and $list.Count -and $inEvent) {
            $gaps = $(if ($near.Count) { Get-GroupGaps $list $near $me } else { $null })
            $lead = { param($g) $v = [double]$g.timeGap1; if ($v -ge 65535000) { 0.0 } else { $v } }
            $mineAt = -1
            if ($gaps) { for ($i = 0; $i -lt $list.Count; $i++) { if ((& $lead $list[$i]) -le $gaps.mine + 500) { $mineAt = $i } } }
            # Only the groups that matter (user: limit them smartly), 5 at most: the leaders, the one ahead of you, yours,
            # the one behind, and the peloton (else the biggest group). Unknown own group: the first three and the peloton.
            $big = -1
            for ($i = 0; $i -lt $list.Count; $i++) { if ($list[$i].isPeloton) { $big = $i } }
            if ($big -lt 0) { $max = -1; for ($i = 0; $i -lt $list.Count; $i++) { if ([int]$list[$i].size -gt $max) { $max = [int]$list[$i].size; $big = $i } } }
            $want = $(if ($mineAt -ge 0) { @(0, ($mineAt - 1), $mineAt, ($mineAt + 1), $big) } else { @(0, 1, 2, $big) })
            $sel = @($want | Where-Object { $_ -ge 0 -and $_ -lt $list.Count } | Sort-Object -Unique)
            for ($k = 0; $k -lt $sel.Count; $k++) {
                $i = $sel[$k]
                $nx = $(if ($k -lt $sel.Count - 1) { $sel[$k + 1] } else { -1 })
                $g = $list[$i]
                $label = $(if ($g.isPeloton) { 'Peloton' } elseif ([int]$g.groupNum2 -gt 0) { "Groups $([int]$g.groupNum1)-$([int]$g.groupNum2)" } else { "Group $([int]$g.groupNum1)" })
                $sub = $(if ($i -eq 0) { 'leading' } else { "@ $(Format-HudGroupGap (& $lead $g))" })
                # Gap to the next group shown (the hidden ones between included).
                $after = ''
                if ($nx -ge 0) {
                    $end = $(if ([int]$g.groupNum2 -gt 0) { [double]$g.timeGap2 } else { & $lead $g })
                    $after = "+$(Format-HudGroupGap ((& $lead $list[$nx]) - $end))"
                }
                # Trend to you: green when it goes your way, orange when it does not.
                $trend = ''; $tone = 0
                $tr = $st.hudTrends[(Get-HudGroupKey $g)]
                if ($mineAt -ge 0 -and $i -ne $mineAt -and $tr -and $null -ne $tr.rate) {
                    $r = [double]$tr.rate; $rt = [math]::Abs($r).ToString('0.0', $inv)
                    if ([math]::Abs($r) -lt 0.5) { $trend = 'stable' }
                    elseif ($i -lt $mineAt) { if ($r -lt 0) { $trend = "closing $rt s/min"; $tone = 1 } else { $trend = "pulling away $rt"; $tone = 2 } }
                    else { if ($r -lt 0) { $trend = "coming $rt s/min"; $tone = 2 } else { $trend = "dropping $rt s/min"; $tone = 1 } }
                }
                $hudData.AddGroup($label, $sub, [int]$g.size, ($i -eq $mineAt), $after, $trend, $tone, [string]$g.leader)
            }
            $fin = $(if ([double](N $f.eventDistanceTotal) -gt 0) { [math]::Max(0, (N $f.eventDistanceTotal) - (N $f.eventDistanceDone)) } else { -1 })
            $hudData.GroupsTop = $(if ($fin -ge 0) { "Finish $(($fin / 1000).ToString('0.0', $inv)) km" } else { '' })
        }

        # Finish results, during an event once riders have finished.
        $hudData.ClearResults()
        if ($hudData.Show[5] -and [double](N $f.eventDistanceTotal) -gt 0 -and $st.hudResults.Count) {
            $rows = @($st.hudResults | Sort-Object { [int]$_.position })
            $show = @($rows | Select-Object -First 3) + @($rows | Select-Object -Skip 3 | Where-Object { [string]$_.name -eq $me })
            foreach ($r in $show) {
                $t = $(if ([int]$r.position -eq 1) { Format-RideDuration ([double]$r.time / 1000) } else { '+' + ([double]$r.deltaTime / 1000).ToString('0.0', $inv) + ' s' })
                $hudData.AddResult("$([int]$r.position)", [string]$r.name, [string]$r.country, $t, ([string]$r.name -eq $me))
            }
            $left = $st.hudBibs.Count - $rows.Count
            $hudData.ResultsFooter = $(if ($left -gt 0) { "+$left still to finish" } else { '' })
        }

        # Road profile, with the riders near you on it.
        if ($hudData.Show[9] -and $routeChart.HasProfile) {
            $hudData.SetProfile($routeChart.Sample(160, $false), $routeChart.Sample(160, $true), $routeChart.PastMeters, $routeChart.Ahead)
            $marks = @($near | Where-Object { [string]$_.name -ne $me -and -not $_.isEliminated } | ForEach-Object { @{ m = [double]$_.timeGap / 1000 * [math]::Max(2, $speedMs); n = $(if ($_.teamCode) { "$($_.name) - $($_.teamCode)" } else { [string]$_.name }) } } | Where-Object { $_.m -ge -$routeChart.PastMeters -and $_.m -le $routeChart.Ahead } | Sort-Object { [math]::Abs($_.m) } | Select-Object -First 5)
            $hudData.SetMarks([double[]]@($marks | ForEach-Object { $_.m }), [string[]]@($marks | ForEach-Object { $_.n }))
            $hudData.ProfileText = [string]$ui.RouteChartText.Text
        } else { $hudData.SetProfile($null, $null, 0, 0) }
        Send-HudFrame
    }

    $st.ownName = ''; $st.nextEventAt = $null; $st.nextEventId = ''; $st.eventNames = @{}; $st.eventNameTask = $null; $st.acctScan = @{}; $st.acctAt = [datetime]::MinValue
    # The game's log time "[7/12/2026 18:15:14.792]": day or month first depends on the PC, so the reading nearest the file's own date wins.
    function ConvertFrom-GameLogTime([string]$Text, [datetime]$FileTime) {
        $best = $null
        foreach ($fmt in 'd/M/yyyy HH:mm:ss.fff', 'M/d/yyyy HH:mm:ss.fff') {
            $t = [datetime]::MinValue
            if ([datetime]::TryParseExact($Text, $fmt, [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$t) -and $t -le $FileTime.AddMinutes(5)) {
                if (-not $best -or $t -gt $best) { $best = $t }
            }
        }
        return $best
    }
    # Every 30 s: your account name ("remembered account ... (Name)") and "Next event is ... - pen closes in N seconds".
    # Stays on this PC: never sent anywhere.
    # The game's virtual gear: the last one its log wrote (it is kept from one ride to the next), then the + / - presses
    # counted while the game is in front, since its log is locked during a ride; back on the log's own value once it can be read.
    $st.vgear = 0; $st.vgearTotal = 0; $st.vgearSession = ''; $st.vgearAt = [datetime]::MinValue
    function Update-VirtualGear {
        [TpvGearKeys]::GamePids = $hudHost.GamePids
        if (((Get-Date) - $st.vgearAt).TotalSeconds -ge 2) {
            $st.vgearAt = Get-Date
            $dir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TPVirtual\LogFiles'
            $files = @(Get-ChildItem -LiteralPath $dir -Filter 'playerlog*.txt' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
            if ($files.Count) {
                $newest = $files[0]
                $locked = $false
                $gear = $null
                foreach ($file in $files) {
                    $text = $null
                    try { $text = [IO.File]::ReadAllText($file.FullName) } catch { if ($file -eq $newest) { $locked = $true } }
                    if ($null -eq $text) { continue }
                    $m = [regex]::Matches($text, 'Virtual Gear(?: [+-]\d+)?:\s*(-?\d+)\s*/\s*(\d+)')
                    if ($m.Count) { $gear = $m[$m.Count - 1]; break }
                }
                $session = "$($newest.FullName)|$($newest.CreationTimeUtc.Ticks)|$locked"
                if ($gear -and (-not $locked -or $session -ne $st.vgearSession)) {
                    # Log readable: its value. New ride (log just locked): start from the last value written.
                    $st.vgear = [int]$gear.Groups[1].Value; $st.vgearTotal = [int]$gear.Groups[2].Value; $st.vgearBase = $st.vgear
                    [void][TpvGearKeys]::Take()
                }
                $st.vgearSession = $session
            }
        }
        if ($st.vgearTotal -gt 0) {
            $st.vgear = [math]::Max(-$st.vgearTotal, [math]::Min($st.vgearTotal, $st.vgear + [TpvGearKeys]::Take()))
            # Shown signed, as the game counts it (user: 3/26 = +3): 0, +3, -1...
            $d = [int]$st.vgear
            $st.logGear = $(if ($d -gt 0) { "+$d" } elseif ($d -lt 0) { "$d" } else { '0' })
        }
    }
    function Update-GameAccount {
        if (((Get-Date) - $st.acctAt).TotalSeconds -lt 30) { return }
        $st.acctAt = Get-Date
        $dir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TPVirtual\LogFiles'
        $name = ''; $when = $null; $whenFound = $false
        foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter 'playerlog*.txt' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
            $key = "$($file.LastWriteTime.Ticks)|$($file.Length)"
            $hit = $st.acctScan[$file.FullName]
            if (-not $hit -or $hit.key -ne $key) {
                $text = $null
                try { $text = [IO.File]::ReadAllText($file.FullName) } catch { }
                if ($null -eq $text) { continue }
                $hit = @{ key = $key; name = ''; at = $null; has = $false; id = '' }
                $m = [regex]::Matches($text, '(?m)remembered account \w+ \((.+?)\)\r?$')
                if ($m.Count) { $hit.name = $m[$m.Count - 1].Groups[1].Value.Trim() }
                $m = [regex]::Matches($text, '(?m)^\[([\d/]+ [\d:.]+)\] Next event is (\d+)/\d+ - pen closes in\s+(\d+) seconds')
                if ($m.Count) {
                    $hit.has = $true
                    $last = $m[$m.Count - 1]
                    $hit.id = $last.Groups[2].Value
                    $t = ConvertFrom-GameLogTime $last.Groups[1].Value $file.LastWriteTime
                    if ($t) { $hit.at = $t.AddSeconds([double]$last.Groups[3].Value) }
                }
                $st.acctScan[$file.FullName] = $hit
            }
            if (-not $name -and $hit.name) { $name = $hit.name }
            if (-not $whenFound -and $hit.has) { $when = $hit.at; $whenFound = $true; $eventId = $hit.id }
            if ($name -and $whenFound) { break }
        }
        if ($name) { $st.ownName = $name }
        $st.nextEventAt = $when
        $st.nextEventId = $(if ($whenFound) { [string]$eventId } else { '' })
    }
    # The coming event's name: the game's logs only give its id, its public page on tpvirtualhub.com gives the name
    # (page title "<name> - TrainingPeaks Virtual Hub"). Only the event id is sent; read in the background, once per id
    # (again after 10 min if it failed).
    function Get-EventName([string]$Id) {
        if (-not $Id) { return '' }
        $task = $st.eventNameTask
        if ($task -and $task.t.IsCompleted) {
            $name = ''
            if (-not $task.t.IsFaulted -and -not $task.t.IsCanceled) {
                $m = [regex]::Match([string]$task.t.Result, '<title>\s*(.*?)\s*</title>', 'Singleline')
                if ($m.Success) { $name = ([Net.WebUtility]::HtmlDecode($m.Groups[1].Value) -replace '\s*-\s*TrainingPeaks Virtual Hub\s*$', '').Trim() }
                if ($name -match '^(TrainingPeaks Virtual Hub|404|Not found)') { $name = '' }
            }
            $st.eventNames[$task.id] = @{ name = $name; at = Get-Date }
            try { $task.c.Dispose() } catch { }
            $st.eventNameTask = $null
        }
        $known = $st.eventNames[$Id]
        if ($known -and ($known.name -or ((Get-Date) - $known.at).TotalMinutes -lt 10)) { return [string]$known.name }
        if (-not $st.eventNameTask) {
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                $c = New-Object Net.WebClient
                $c.Encoding = [Text.Encoding]::UTF8
                $c.Headers['User-Agent'] = 'TPVWidget/1.0 (event name)'
                $st.eventNameTask = @{ id = $Id; c = $c; t = $c.DownloadStringTaskAsync("https://tpvirtualhub.com/$Id") }
            } catch { $st.eventNames[$Id] = @{ name = ''; at = Get-Date } }
        }
        return ''
    }
    function Format-NextEvent {
        $at = $st.nextEventAt
        if (-not $at) { return '' }
        $left = $at - (Get-Date)
        # Only in the last 25 minutes, when the game shows its JOIN button.
        if ($left.TotalSeconds -le 0 -or $left.TotalMinutes -gt 25) { return '' }
        $name = Get-EventName $st.nextEventId
        if ($name.Length -gt 42) { $name = $name.Substring(0, 40).TrimEnd() + '...' }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $day = $(if ($at.Date -eq (Get-Date).Date) { '' } elseif ($at.Date -eq (Get-Date).Date.AddDays(1)) { 'tomorrow ' } else { $at.ToString('ddd ', $inv) })
        $in = $(if ($left.TotalHours -lt 1) { '{0}:{1:00}' -f [int][math]::Floor($left.TotalMinutes), $left.Seconds }
                elseif ($left.TotalHours -lt 24) { '{0} h {1:00}' -f [int][math]::Floor($left.TotalHours), $left.Minutes }
                else { '{0} d {1} h' -f [int][math]::Floor($left.TotalDays), $left.Hours })
        return "$(if ($name) { $name.ToUpperInvariant() } else { 'EVENT' }) STARTS IN $in  ($day$($at.ToString('HH:mm', $inv)))"
    }
    $st.logPath = ''; $st.logPos = 0L; $st.logGear = ''; $st.logTactic = ''; $st.logLocked = $false
    function Update-GameLog {
        $dir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TPVirtual\LogFiles'
        $file = Get-ChildItem -LiteralPath $dir -Filter 'playerlog*.txt' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $file) { return }
        if ($file.FullName -ne $st.logPath -or $file.Length -lt $st.logPos) { $st.logPath = $file.FullName; $st.logPos = 0L; $st.logGear = ''; $st.logTactic = '' }
        if ($file.Length -eq $st.logPos) { return }
        try {
            $fs = [IO.File]::Open($file.FullName, 'Open', 'Read', 'ReadWrite,Delete')
            try { [void]$fs.Seek($st.logPos, 'Begin'); $text = (New-Object IO.StreamReader($fs)).ReadToEnd(); $st.logPos = $fs.Length } finally { $fs.Dispose() }
            $st.logLocked = $false
        } catch { $st.logLocked = $true; return }
        # "Virtual Gear +1: 4 / 26" when shifting (the line at the start of a ride alone does not mean you shift).
        foreach ($m in [regex]::Matches($text, 'Virtual Gear [+-]\d+:\s*(\d+)\s*/\s*(\d+)|Player selected to (move|turn) (left|right)|Player moved from road')) {
            if ($m.Groups[1].Success) { $st.logGear = "$($m.Groups[1].Value)/$($m.Groups[2].Value)" }
            elseif ($m.Groups[3].Success) {
                $side = $m.Groups[4].Value.ToUpperInvariant()
                $st.logTactic = $(if ($m.Groups[3].Value -eq 'move') { if ($side -eq 'LEFT') { "$([char]0x25C0) LEFT" } else { "RIGHT $([char]0x25B6)" } } else { "TURN $side" })
            }
            elseif ($st.logTactic -like 'TURN*') { $st.logTactic = '' }
        }
    }

    function Update-Hud {
        try {
            $st.hudOn = [bool]$st.display['hud'] -and $hudFeature
            $sideHidden = Test-SideHidden
            if ($sideHidden -ne $st.sideHiddenNow) { $st.sideHiddenNow = $sideHidden; Update-PanelVisibility }
            if ($st.hudSizeChanged -and $st.tick % 20 -eq 4) { $st.hudSizeChanged = $false; Save-WidgetSettings }
            Receive-HudEvents
            if (-not $st.hudOn) { if ($hudHost.Running) { $hudHost.Stop() }; $hudHost.Failed = $false; return }
            if (-not $hudHost.Running) {
                # Stopped after too many errors: stays off until the HUD is turned off and on again.
                if ($hudHost.Failed) { return }
                $hudHost.Start()
                try { [TpvGearKeys]::Start() } catch { }
                try { [TpvTacticReader]::Start() } catch { }
                $hudHost.SetEditing([bool]$st.hudEditing)
            }
            $hudHost.Wanted = -not $st.hidden
            if (-not $hudHost.Visible) { return }
            if ($st.tick % 20 -lt 10) { Update-HudRace; if ($st.hudShow[1] -or $st.hudStats -contains 'gear' -or $st.hudStrip -contains 'gear') { Update-GameLog; Update-VirtualGear } }
            Update-HudData
        } catch {
            if ($st.hudError -ne $_.Exception.Message) {
                $st.hudError = $_.Exception.Message
                try { "hud error $(Get-Date -Format s): $($_.Exception.Message) $($_.InvocationInfo.ScriptLineNumber)" | Out-File -LiteralPath $logPath -Append -Encoding utf8 } catch { }
            }
        }
    }

    # ---- ride highlights: a card when the game writes the ride file at the end of a session ----
    $st.hlSeen = @{}
    $st.hlPending = $null
    $st.hlId = ''
    $st.hlFresh = $false
    $st.hlPng = $null
    $st.hlPath = ''
    $st.hlRoute = ''
    $st.hlWindow = $null
    $st.hlBase = @{ moving = 0.0; sheltered = 0.0; front = 0.0; corners = 0; bad = 0 }
    $st.hlDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TPVirtual\Highlights'
    $st.hlRoot = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TPVirtual'
    Add-Type @'
using System.IO;
public sealed class TpvFolderWatch {
    readonly FileSystemWatcher watcher;
    volatile bool changed = true;
    public TpvFolderWatch(string root, string filter) {
        watcher = new FileSystemWatcher(root, filter) { IncludeSubdirectories = true, NotifyFilter = NotifyFilters.FileName | NotifyFilters.Size | NotifyFilters.LastWrite };
        FileSystemEventHandler on = (s, e) => changed = true;
        watcher.Created += on; watcher.Changed += on; watcher.Renamed += (s, e) => changed = true;
        watcher.Error += (s, e) => changed = true;
        watcher.EnableRaisingEvents = true;
    }
    // True once after something changed in the folder.
    public bool Take() { if (!changed) return false; changed = false; return true; }
}
'@
    $st.hlWatch = $null
    try { if (Test-Path -LiteralPath $st.hlRoot) { $st.hlWatch = New-Object TpvFolderWatch($st.hlRoot, '*.fit') } } catch { $st.hlWatch = $null }
    $st.hlFullScan = Get-Date
    function Get-RideFiles {
        $root = $st.hlRoot
        if (-not (Test-Path -LiteralPath $root)) { return @() }
        try { return @(Get-ChildItem -Path (Join-Path $root '*\FITFiles\*.fit') -File -ErrorAction Stop) } catch { return @() }
    }
    # Files already there when the widget starts are not summed up again; the last card is shown on the phone.
    foreach ($f in (Get-RideFiles)) { $st.hlSeen[$f.FullName] = $f.Length }
    try {
        $lastCard = Get-ChildItem -LiteralPath $st.hlDir -Filter '*.png' -File -ErrorAction Stop | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($lastCard) { $st.hlPng = [IO.File]::ReadAllBytes($lastCard.FullName); $st.hlPath = $lastCard.FullName; $st.hlId = $lastCard.Name; $phone.SetImage($st.hlPng) }
    } catch { }

    # What the widget saw during the ride, since the last card: time at the front, wheels, corners.
    function Get-HighlightFacts($Ride, $Records, $Prior, [double]$Cp) {
        $facts = New-Object System.Collections.ArrayList
        $names = @('5 s', '30 s', '1 min', '5 min', '20 min')
        $beaten = for ($i = 0; $i -lt 5; $i++) { if ($Records[$i]) { "$($names[$i]) $([int][math]::Round($Ride.Bests[$i])) W (was $([int][math]::Round($Prior[$i])))" } }
        if ($beaten) { [void]$facts.Add("New 30-day best: $(@($beaten) -join ', ')") }
        if ($Ride.WbalMinPct -lt 60) { [void]$facts.Add("Lowest W'bal $([int][math]::Round($Ride.WbalMinPct)) % at $(Format-RideDuration $Ride.WbalMinAt)") }
        if ($Ride.LongestAboveCp -ge 20) { [void]$facts.Add("Longest effort above CP ($([int][math]::Round($Cp)) W): $(Format-RideDuration $Ride.LongestAboveCp) at $([int][math]::Round($Ride.LongestAboveCpWatts)) W") }
        $tac = $st.tactics; $b = $st.hlBase
        function Get-Delta($Now, $Base) { if ([double]$Now -ge [double]$Base) { return [double]$Now - [double]$Base } return [double]$Now }
        $moving = Get-Delta $tac.moving $b.moving
        if ($moving -ge 60) {
            $front = Get-Delta $tac.front $b.front
            $wheels = [int][math]::Round(100 * (Get-Delta $tac.sheltered $b.sheltered) / $moving)
            [void]$facts.Add("At the front $(Format-RideDuration $front)  |  in the wheels $wheels %")
        }
        $session = $st.coach.session
        $corners = [int](Get-Delta $session.corners $b.corners)
        if ($corners -gt 0) {
            $bad = [int][math]::Min($corners, (Get-Delta $session.bad $b.bad))
            [void]$facts.Add("Braking score $([int][math]::Round(100 * ($corners - $bad) / $corners)) %  ($bad missed of $corners corners)")
        }
        return , $facts.ToArray()
    }

    function New-RideHighlight([IO.FileInfo]$File) {
        $ftp = Get-OwnFtp
        $cp = Get-CpUsed
        $wp = $(if ($st.wbal) { [double]$st.wbal.wPrime } elseif ($wProfile) { [double]$wProfile.wPrime } else { 20000.0 })
        $ride = [TpvRide]::FromFit($File.FullName, $ftp, $cp, $wp)
        if ($ride.Elapsed -lt 180 -or $ride.AvgPower -le 0) { return $false }
        # 30-day bests beaten: against the other rides of the 30 days.
        $prior = New-Object 'double[]' 5
        $history = 0
        foreach ($e in @($bests.Files)) {
            if ($e.Key -eq $File.Name) { continue }
            if ($e.Value[0] -gt 0) { $history++ }
            for ($i = 0; $i -lt 5; $i++) { if ($e.Value[$i] -gt $prior[$i]) { $prior[$i] = $e.Value[$i] } }
        }
        $records = New-Object 'bool[]' 5
        for ($i = 0; $i -lt 5; $i++) { $records[$i] = $history -gt 0 -and $ride.Bests[$i] -ge $prior[$i] + 1 }
        $facts = Get-HighlightFacts $ride $records $prior $cp
        $title = $(if ($st.hlRoute) { $st.hlRoute } else { 'Ride' })
        $card = New-HighlightCard $ride $title $ftp $records $facts
        $png = ConvertTo-HighlightPng $card
        $tac = $st.tactics; $session = $st.coach.session
        $st.hlBase = @{ moving = [double]$tac.moving; sheltered = [double]$tac.sheltered; front = [double]$tac.front; corners = [int]$session.corners; bad = [int]$session.bad }
        $path = ''
        try {
            [void](New-Item -ItemType Directory -Force -Path $st.hlDir)
            $safe = ($title -replace '[\\/:*?"<>|]', '').Trim()
            $path = Join-Path $st.hlDir "$($ride.Start.ToString('yyyy-MM-dd HHmm')) $safe.png"
            [IO.File]::WriteAllBytes($path, $png)
        } catch { $path = '' }
        $st.hlPng = $png; $st.hlPath = $path; $st.hlId = "$($File.Name)-$($File.Length)"; $st.hlFresh = $true
        $phone.SetImage($png)
        if ($st.display['highlights']) { Show-RideHighlight }
        return $true
    }

    function Show-RideHighlight {
        if (-not $st.hlPng) { return }
        if ($st.hlWindow) { try { $st.hlWindow.Close() } catch { } }
        $st.hlWindow = New-HighlightWindow $st.hlPng $(if ($st.hlPath) { $st.hlPath } else { $st.hlDir })
        $st.hlWindow.Show()
    }

    # Every 5 s: a new or grown ride file, unchanged for 20 s and not while riding, gets its card.
    function Update-HighlightWatch {
        try {
            if ($st.dataState -eq 'live' -and $st.routeName) { $st.hlRoute = [string]$st.routeName }
            # Only listed when the folder watcher saw a change, while a new file is settling, or every 10 minutes.
            $changed = $(if ($st.hlWatch) { $st.hlWatch.Take() } else { $true })
            if (-not $changed -and -not $st.hlPending -and ((Get-Date) - $st.hlFullScan).TotalMinutes -lt 10) { return }
            $st.hlFullScan = Get-Date
            $new = @(Get-RideFiles | Where-Object { $st.hlSeen[$_.FullName] -ne $_.Length } | Sort-Object LastWriteTime)
            if (-not $new.Count) { $st.hlPending = $null; return }
            $f = $new[0]
            if (-not $st.hlPending -or $st.hlPending.path -ne $f.FullName -or $st.hlPending.size -ne $f.Length) { $st.hlPending = @{ path = $f.FullName; size = $f.Length; since = Get-Date }; return }
            if (((Get-Date) - $st.hlPending.since).TotalSeconds -lt 20) { return }
            $riding = $st.dataState -eq 'live' -and $st.lastFocus -and $st.lastFocus.power -is [ValueType] -and [double]$st.lastFocus.power -gt 0
            if ($riding -and $new.Count -lt 2) { return }
            if (-not $bests.Done -or $bests.Running) { return }
            $st.hlSeen[$f.FullName] = $f.Length; $st.hlPending = $null
            if (New-RideHighlight $f) {
                # The new ride counts in the 30-day bests from now on.
                $st.bestsScanAt = Get-Date
                $bests.Start([Environment]::GetFolderPath('MyDocuments'), $st.bestsCache, 30)
            }
        } catch {
            try { "highlight error $(Get-Date -Format s): $($_.Exception.Message)" | Out-File -LiteralPath $logPath -Append -Encoding utf8 } catch { }
        }
    }

    $menu.FindName('HighlightButton').add_Click({
        try {
            if (-not $st.hlPng) {
                $f = Get-RideFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if (-not $f -or -not (New-RideHighlight $f)) { $menu.FindName('HighlightInfo').Text = 'No ride file yet: ride once, then try again.'; return }
                $st.hlFresh = $false
                if ($st.display['highlights']) { return }
            }
            Show-RideHighlight
        } catch {
            $menu.FindName('HighlightInfo').Text = "Could not make the card: $($_.Exception.Message)"
        }
    })

    function Update-PhoneInfo {
        if (-not $st.phoneOn) {
            $phoneButton.Content = 'Show on my phone'
            $phonePanel.Visibility = 'Collapsed'
            $phoneInfo.Text = 'Shows the widget on a phone or tablet on the same Wi-Fi. Nothing goes to the internet.'
            return
        }
        $phoneButton.Content = 'Stop the phone screen'
        $seen = $phone.SecondsSinceRequest
        $state = $(if ($seen -lt 3) { 'A phone is connected.' } else { 'Waiting for a phone...' })
        $phoneInfo.Text = "Scan with the phone's camera (same Wi-Fi as this PC), or open $($st.phoneUrl)`n$state If it never connects: allow TPV Widget / PowerShell on private networks when Windows asks."
    }
    function Start-PhoneScreen {
        $addresses = @([TpvPhoneServer]::LocalAddresses())
        if (-not $addresses.Count) {
            $st.phoneOn = $false; Update-PhoneInfo
            $phoneInfo.Text = 'No home network found: connect this PC to your Wi-Fi or router first.'
            return
        }
        if (-not $phone.Start(8780, $script:PhonePage)) {
            $st.phoneOn = $false; Update-PhoneInfo
            $phoneInfo.Text = "The phone screen could not start: $($phone.Error)"
            return
        }
        $st.phoneOn = $true
        $st.phoneWanted = $true
        $st.phoneUrl = "http://$($addresses[0]):8780/"
        $menu.FindName('PhoneQr').Source = New-QrImage $st.phoneUrl 6
        $phonePanel.Visibility = 'Visible'
        Update-PhoneInfo
    }
    function Stop-PhoneScreen {
        $phone.Stop()
        $st.phoneOn = $false
        $st.phoneWanted = $false
        Update-PhoneInfo
    }
    # What the page shows, about four times a second.
    # Every value the PC widget shows, sent as text with its color.
    $phoneTexts = @('RiderText', 'WbalText', 'WbalHint', 'WbalMinText', 'WdropText', 'Power30Text', 'WkgText', 'IntensityText', 'ViText', 'KjText',
        'ZonesText', 'BestsText', 'CoastText', 'DraftText', 'BrakeText', 'ScoreText', 'ScoreDetail', 'CoachText', 'MissedText', 'AheadText',
        'BehindText', 'ClimbText', 'VamText', 'SegmentLabel', 'SegmentText', 'KeyLabel', 'KeyText', 'WbalChartText', 'PowerChartText',
        'RouteChartText', 'AttackText', 'GroupAheadText', 'GroupBehindText', 'GroupAheadDetail', 'GroupBehindDetail', 'PullText', 'TeamText', 'MusicText',
        'Best30Note', 'Best30Text1', 'Best30Text2', 'Best30Text3', 'Best30Text4', 'Best30Text5')
    function Get-PhoneColor($Element) {
        $b = $Element.Foreground
        if ($b -is [Windows.Media.SolidColorBrush]) { $c = $b.Color; return '#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B }
        return '#FFFFFF'
    }
    # What the page shows, four times a second; the graphs once a second.
    function Update-PhoneData {
        $f = $st.lastFocus
        $texts = @{}
        foreach ($n in $phoneTexts) { $e = $ui[$n]; if ($e) { $texts[$n] = @([string]$e.Text, (Get-PhoneColor $e)) } }
        $data = [ordered]@{
            live = ($st.dataState -eq 'live')
            rider = $(if ($f) { [string]$f.name } else { '' })
            power = $(if ($f -and $f.power -is [ValueType]) { [double]$f.power } else { $null })
            ftp = [math]::Round((Get-FtpUsed))
            wbal = $st.phoneWbal
            dial = $st.phoneDial
            draft = @{ draft = [math]::Round(100 * [double]$st.draftTarget, 1); brake = [math]::Round(100 * [double]$st.target, 1); est = [bool](-not $st.coach.realBrakeSeen) }
            wind = $(if ($f -and $f.windAngle -is [ValueType] -and $f.windSpeed -is [ValueType]) { @{ angle = [double]$f.windAngle; speed = [double]$f.windSpeed / 1000 } } else { $null })
            bars = @{ wbal = $(if ($st.phoneWbal) { $st.phoneWbal.pct } else { $null }); draft = [math]::Round(100 * [double]$st.draftTarget, 1); brake = [math]::Round(100 * [double]$st.target, 1) }
            zones = @(foreach ($z in $st.ride.zones) { [math]::Round([double]$z) })
            banner = [string]$st.coachBanner
            party = $(if ($st.party) { @{ id = $st.party.id; lines = @(Get-PartyLines) } } else { $null })
            hl = $(if ($st.hlPng) { @{ id = [string]$st.hlId; fresh = [bool]$st.hlFresh } } else { $null })
            t = $texts
            route = '@@PROFILE@@'
        }
        $withCharts = ($st.tick % 20 -eq 2)
        if ($withCharts) { $data.charts = '@@CHARTS@@' }
        $json = ($data | ConvertTo-Json -Compress -Depth 5).Replace('"@@PROFILE@@"', $routeChart.PhoneProfile(90))
        if ($withCharts) { $json = $json.Replace('"@@CHARTS@@"', '{"wbal":' + $wbalChart.PhoneSeries(300) + ',"power":' + $powerChart.PhoneSeries(300) + '}') }
        $phone.SetData($json)
    }
    $phoneButton.add_Click({ if ($st.phoneOn) { Stop-PhoneScreen } else { Start-PhoneScreen }; Save-WidgetSettings })
    if ($st.phoneWanted) { Start-PhoneScreen } else { Update-PhoneInfo }
    $menu.FindName('QuitButton').add_Click({ if (Test-Confirmed $args[0]) { $app.Shutdown() } })

    foreach ($mousePart in $parts) {
        $mousePart.window.add_PreviewMouseLeftButtonDown({
            if (-not $st.move) { return }
            $part = Get-PartOf $args[0]
            $p = $args[1].GetPosition($part.window)
            $zone = Get-EditZone $part.window $p
            if ($zone) {
                $c = Get-MouseScreen
                $r = Get-WindowBounds $part.hwnd
                $st.edit = @{ kind = 'size'; part = $part; source = $part; zone = $zone; x = $c.X; y = $c.Y; left = $r.Left; top = $r.Top; right = $r.Right; bottom = $r.Bottom }
                [void]$part.window.CaptureMouse()
            } elseif ($p.Y -lt $part.top) {
                $part.window.DragMove()
                Set-PartSnapped $part
                if ($part.id -eq 0) {
                    $st.preset = $null
                    Set-AttachedPosition
                    Save-WidgetPosition
                }
                Save-WidgetSettings
            } elseif ($part.panel.BeginStretch($args[1].GetPosition($part.panel))) {
                # The corner handle of the block under the mouse: stretch or shrink it.
                $st.edit = @{ kind = 'stretch'; part = $part; source = $part }
                [void]$part.window.CaptureMouse()
            } elseif (($badgeHit = $part.panel.HitBadge($args[1].GetPosition($part.panel))) -ne 0) {
                # The size badge of the block under the mouse: - / + its size, x removes it.
                if ($badgeHit -eq 8) { Remove-DisplayItem $part.panel.BadgeKey }
                elseif ($part.panel.StepBadge($badgeHit)) { Save-WidgetSettings }
            } elseif ($args[1].ClickCount -eq 2) {
                if ($part.panel.ToggleFullAt($args[1].GetPosition($part.panel))) { Save-WidgetSettings }
            } elseif ($part.panel.BeginDrag($args[1].GetPosition($part.panel))) {
                $st.edit = @{ kind = 'block'; part = $part; source = $part }
                [void]$part.window.CaptureMouse()
            }
            $args[1].Handled = $true
        })
        $mousePart.window.add_PreviewMouseRightButtonDown({
            if (-not $st.move -or $st.edit) { return }
            $st.editSeen = Get-Date
            $part = Get-PartOf $args[0]
            Switch-GraphPair $part $args[1].GetPosition($part.panel)
            $args[1].Handled = $true
        })
        $mousePart.window.add_PreviewMouseMove({
            if (-not $st.move) { return }
            $st.editSeen = Get-Date
            if (-not $st.edit) {
                $part = Get-PartOf $args[0]
                $zone = Get-EditZone $part.window $args[1].GetPosition($part.window)
                if ($zone) { $part.panel.HideBadge() } else { $part.panel.ShowBadgeAt($args[1].GetPosition($part.panel)) }
                $part.window.Cursor = switch ($zone) {
                    { $_ -in 'T', 'B' } { [Windows.Input.Cursors]::SizeNS; break }
                    { $_ -in 'L', 'R' } { [Windows.Input.Cursors]::SizeWE; break }
                    { $_ -in 'TL', 'BR' } { [Windows.Input.Cursors]::SizeNWSE; break }
                    { $_ -in 'TR', 'BL' } { [Windows.Input.Cursors]::SizeNESW; break }
                    default { [Windows.Input.Cursors]::SizeAll }
                }
                if (-not $zone -and $part.panel.HitStretch($args[1].GetPosition($part.panel))) { $part.window.Cursor = [Windows.Input.Cursors]::SizeNWSE }
                return
            }
            $c = Get-MouseScreen
            $e = $st.edit
            if ($e.kind -eq 'stretch') {
                $e.part.panel.StretchTo($e.part.panel.PointFromScreen($c))
                return
            }
            if ($e.kind -eq 'block') {
                # The block follows the cursor into whichever part it is over.
                $over = Get-PartAt $c
                if ($over -and $over.id -ne $e.part.id) {
                    $over.panel.AdoptDrag($e.part.panel, $over.panel.PointFromScreen($c))
                    $e.part = $over
                }
                $e.part.panel.DragTo($e.part.panel.PointFromScreen($c))
                return
            }
            $minW = [int]($e.part.minW * $st.dpi); $minH = [int]($e.part.minH * $st.dpi)
            $l = $e.left; $t = $e.top; $rr = $e.right; $b = $e.bottom
            if ($e.zone -match 'L') { $l = [math]::Min($e.left + $c.X - $e.x, $e.right - $minW) }
            if ($e.zone -match 'R') { $rr = [math]::Max($e.right + $c.X - $e.x, $e.left + $minW) }
            if ($e.zone -match 'T') { $t = [math]::Min($e.top + $c.Y - $e.y, $e.bottom - $minH) }
            if ($e.zone -match 'B') { $b = [math]::Max($e.bottom + $c.Y - $e.y, $e.top + $minH) }
            [void][TpvNative]::SetWindowPos($e.part.hwnd, [IntPtr]::Zero, [int]$l, [int]$t, [int]($rr - $l), [int]($b - $t), 0x0014)
            if ($e.part.id -eq 0) { Set-AttachedPosition }
        })
        $mousePart.window.add_PreviewMouseLeftButtonUp({
            if (-not $st.edit) { return }
            Complete-LayoutEdit
            $args[1].Handled = $true
        })
        # Alt-Tab during a drag must not leave the widget stuck in the middle of it.
        $mousePart.window.add_LostMouseCapture({
            if ($st.edit -and [object]::ReferenceEquals($st.edit.source.window, $args[0])) { Complete-LayoutEdit }
        })
    }
    # Music: the media session Windows shows in its volume flyout (YouTube or YouTube Music in a browser,
    # Spotify...). Loaded only once the block or a shortcut is used. Nothing leaves the PC.
    $music = @{ loaded = $false; failed = $false; asTask = $null; propsType = $null; managerTask = $null; manager = $null; propsTask = $null; propsAt = [datetime]::MinValue; title = ''; artist = ''; session = '' }
    $musicPlayGlyph = [string][char]0xE768
    $musicPauseGlyph = [string][char]0xE769
    $st.musicHotHwnd = [IntPtr]::Zero

    function Initialize-Music {
        if ($music.loaded -or $music.failed) { return }
        try {
            Add-Type -AssemblyName System.Runtime.WindowsRuntime
            $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager,Windows.Media.Control,ContentType=WindowsRuntime]
            $music.propsType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties,Windows.Media.Control,ContentType=WindowsRuntime]
            $music.asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
            $music.managerTask = $music.asTask.MakeGenericMethod($managerType).Invoke($null, @($managerType::RequestAsync()))
            # Answers in a few milliseconds; waited for once so that the first shortcut already works.
            [void]$music.managerTask.Wait(1000)
            $music.loaded = $true
        } catch { $music.failed = $true }
    }

    function Get-MusicSession {
        Initialize-Music
        if ($music.failed) { return $null }
        if (-not $music.manager) {
            if (-not $music.managerTask -or -not $music.managerTask.IsCompleted) { return $null }
            if ($music.managerTask.IsFaulted) { $music.failed = $true; return $null }
            $music.manager = $music.managerTask.Result
        }
        try { return $music.manager.GetCurrentSession() } catch { return $null }
    }

    function Invoke-Music([string]$Action) {
        try {
            $session = Get-MusicSession
            if (-not $session) { return }
            # Not waited for: the widget never blocks on the player.
            switch ($Action) {
                'previous' { [void]$session.TrySkipPreviousAsync() }
                'toggle' { [void]$session.TryTogglePlayPauseAsync() }
                'next' { [void]$session.TrySkipNextAsync() }
            }
            $music.propsAt = [datetime]::MinValue
        } catch { }
    }

    function Update-Music {
        try {
            $session = Get-MusicSession
            if (-not $session) {
                $text = $(if ($music.failed) { 'Not available' } else { 'No music' })
                if ($ui.MusicText.Text -ne $text) { $ui.MusicText.Text = $text }
                $ui.MusicPlay.Content = $musicPlayGlyph
                return
            }
            $playing = ([string]$session.GetPlaybackInfo().PlaybackStatus) -eq 'Playing'
            $glyph = $(if ($playing) { $musicPauseGlyph } else { $musicPlayGlyph })
            if ([string]$ui.MusicPlay.Content -ne $glyph) { $ui.MusicPlay.Content = $glyph }
            $id = [string]$session.SourceAppUserModelId
            if ($music.propsTask) {
                if ($music.propsTask.IsCompleted) {
                    if (-not $music.propsTask.IsFaulted -and $music.propsTask.Result) {
                        $music.title = [string]$music.propsTask.Result.Title
                        $music.artist = [string]$music.propsTask.Result.Artist
                    }
                    $music.propsTask = $null
                }
            } elseif (((Get-Date) - $music.propsAt).TotalSeconds -ge 2 -or $id -ne $music.session) {
                if ($id -ne $music.session) { $music.title = ''; $music.artist = '' }
                $music.session = $id
                $music.propsAt = Get-Date
                $music.propsTask = $music.asTask.MakeGenericMethod($music.propsType).Invoke($null, @($session.TryGetMediaPropertiesAsync()))
            }
            if (-not $st.display['musictitle']) { $text = $(if ($playing) { 'Playing' } else { 'Paused' }) }
            elseif (-not $music.title) { $text = '--' }
            elseif ($music.artist) { $text = "$($music.title) - $($music.artist)" }
            else { $text = $music.title }
            if ($ui.MusicText.Text -ne $text) { $ui.MusicText.Text = $text }
        } catch { }
    }

    # The widget lets clicks through to the game; only the music buttons take them, while the mouse is on them.
    function Update-MusicHitTest {
        $want = $false
        $hwnd = [IntPtr]::Zero
        if (-not $st.move -and -not (Test-SideHidden) -and $st.display['music'] -and $ui.MusicButtons.IsVisible) {
            $source = [Windows.PresentationSource]::FromVisual($ui.MusicButtons)
            if ($source) {
                $hwnd = $source.Handle
                $a = $ui.MusicButtons.PointToScreen([Windows.Point]::new(0, 0))
                $b = $ui.MusicButtons.PointToScreen([Windows.Point]::new($ui.MusicButtons.ActualWidth, $ui.MusicButtons.ActualHeight))
                $c = Get-MouseScreen
                $want = $c.X -ge $a.X - 3 -and $c.X -le $b.X + 3 -and $c.Y -ge $a.Y - 3 -and $c.Y -le $b.Y + 3
            }
        }
        if ($st.musicHotHwnd -ne [IntPtr]::Zero -and (-not $want -or $hwnd -ne $st.musicHotHwnd)) {
            # Edit mode sets every window itself.
            if (-not $st.move) { Set-ClickThrough $true $st.musicHotHwnd }
            $st.musicHotHwnd = [IntPtr]::Zero
        }
        if ($want -and $st.musicHotHwnd -eq [IntPtr]::Zero) {
            Set-ClickThrough $false $hwnd
            $st.musicHotHwnd = $hwnd
        }
    }

    $ui.MusicPrev.add_Click({ if (-not $st.move) { Invoke-Music 'previous' } })
    $ui.MusicPlay.add_Click({ if (-not $st.move) { Invoke-Music 'toggle' } })
    $ui.MusicNext.add_Click({ if (-not $st.move) { Invoke-Music 'next' } })

    # The default Background priority starves the timer while frames are being rendered.
    # Below input in the UI queue: clicks, the menu and dragging are always handled first.
    $timer = New-Object Windows.Threading.DispatcherTimer ([Windows.Threading.DispatcherPriority]::Background)
    $timer.Interval = [TimeSpan]::FromMilliseconds(50)
    $timer.add_Tick({
        $st.tick++
        if (Test-Hotkey 0x79) { $app.Shutdown(); return }
        if ($hudFeature -and (Test-Hotkey 0x7A)) { if ($menu.IsVisible) { $menu.Hide() } else { Open-HudSettings -OverGame } }
        if ($st.tick % 10 -eq 3) {
            # A second launch of the HUD: say it already runs (nothing else shows it while the game is closed).
            if ($askHudOnly.WaitOne(0)) { $was = [bool]$st.hudOnly; Set-HudOnly $true; Show-TrayNote $(if ($was) { 'TPV HUD is already running' } else { 'TPV HUD is running' }) }
            if ($askWidget.WaitOne(0)) { Set-HudOnly $false }
            # The tray icon's tooltip tells the HUD's state.
            if ($tray) {
                $state = $(if (-not $st.display['hud']) { 'TPV HUD - off' } elseif ($hudHost -and $hudHost.Failed) { 'TPV HUD - stopped after errors' } elseif (-not ($hudHost -and $hudHost.Running)) { 'TPV HUD - starting' } elseif ($hudHost.Visible) { 'TPV HUD - on, over the game' } else { 'TPV HUD - on, waiting for the game' })
                if ($tray.Text -ne $state) { $tray.Text = $state }
            }
        }
        if ($st.tick % 100 -eq 41) { try { Update-GameProfile } catch { } }
        if (Test-Hotkey 0x76) { Reset-WidgetStats }
        if (Test-Hotkey 0x78) { Switch-WidgetVisibility }
        if (Test-Hotkey 0x77) { Switch-EditMode }
        if (Test-Hotkey 0x70) { Invoke-Music 'previous' }
        if (Test-Hotkey 0x71) { Invoke-Music 'toggle' }
        if (Test-Hotkey 0x72) { Invoke-Music 'next' }
        if ($st.tick % 2 -eq 0 -and -not $st.partDrag) { Update-PartGrips }
        if ($st.tick % 40 -eq 7) { foreach ($part in $parts) { if ($part.gripHwnd -and $part.active) { [void][TpvNative]::SetWindowPos($part.gripHwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0013) } } }
        if ($st.display['music']) { Update-MusicHitTest }
        if ($st.tick % 10 -eq 5 -and (($st.display['music'] -and -not $st.hidden) -or $st.phoneOn -or $st.hudOn)) { Update-Music }
        if ($st.move) {
            $esc = ([TpvNative]::GetAsyncKeyState(0x1B) -band 0x8000) -ne 0
            if ($esc -and -not $st.escDown) { Switch-EditMode }
            $st.escDown = $esc
            # Edit mode captures clicks, so it never stays on by accident.
            if ($st.move -and -not $st.edit -and $st.tick % 20 -eq 0 -and ((Get-Date) - $st.editSeen).TotalSeconds -ge 120) { Switch-EditMode }
        }
        if ($st.confirm -and (Get-Date) -ge $st.confirm.until) { Clear-Confirm }
        Update-Data
        if ($st.tick % 20 -eq 0 -and $st.lastFocus) { Update-RaceInfo $st.lastFocus }
        if ($st.tick % 20 -eq 10) { Sync-WbalPhrase }
        if ($st.tick % 2 -eq 1 -and ($st.party -or $st.partyShown)) { Update-RecordParty }
        if ($st.tick % 100 -eq 37) { Update-HighlightWatch }
        if ($st.tick % 10 -eq 4) { Update-Hud }
        if ($st.tick % 20 -eq 17) {
            Update-Best30Display
            # New ride files: read again every 5 minutes outside a ride.
            if (-not $bests.Running -and $st.dataState -ne 'live' -and ((Get-Date) - $st.bestsScanAt).TotalMinutes -ge 5) {
                $st.bestsScanAt = Get-Date
                $bests.Start([Environment]::GetFolderPath('MyDocuments'), $st.bestsCache, 30)
            }
        }
        if ($st.tick % 20 -eq 15 -and $menu.IsVisible) { Update-ForceLabels }
        if ($st.phoneOn -and $st.tick % 5 -eq 2) {
            # Music buttons pressed on the phone.
            for ($c = $phone.NextCommand(); $c; $c = $phone.NextCommand()) { Invoke-Music $c }
            Update-PhoneData
        }
        if ($st.phoneOn -and $st.tick % 20 -eq 12 -and $menu.IsVisible) { Update-PhoneInfo }
        if ($st.tick % 20 -eq 5) {
            $settingsNow = "$($st.ftpForced)|$($st.wForced)|$($st.cpForced)|$($st.durForced)|$($st.emptyRefresh)|$($st.alertScale)|$($st.routeSpan)|$($st.bgOpacity)|$($st.vamRefresh)"
            if ($null -eq $st.settingsSaved) { $st.settingsSaved = $settingsNow }
            elseif ($settingsNow -ne $st.settingsSaved) { $st.settingsSaved = $settingsNow; Save-WidgetSettings }
        }
        $brakeGauge.SetTarget($st.target)
        $draftGauge.SetTarget($st.draftTarget)
        if ($st.display['draftdial'] -or $st.hudOn) { $draftDial.SetValues([double](100 * $st.draftTarget), [double](100 * $st.target), [bool](-not $st.coach.realBrakeSeen)); if ($st.hudOn -and $st.tick % 2 -eq 0) { $hudLink.Dial(13, 'SetValues', [double](100 * $st.draftTarget), [double](100 * $st.target), [bool](-not $st.coach.realBrakeSeen)); $hudLink.SetDraftBrake([double](100 * $st.draftTarget), [double](100 * $st.target), [bool](-not $st.coach.realBrakeSeen)) } }
        $wbalGauge.SetTarget($st.wbalTarget)
        # The game gives where the wind comes from, clockwise from the rider's heading, and its speed in mm/s.
        if (($st.display['winddial'] -or $st.hudOn) -and $st.tick % 2 -eq 0) {
            $f = $st.lastFocus
            if ($f -and $f.windAngle -is [ValueType] -and $f.windSpeed -is [ValueType]) { $windDial.SetValues([double]$f.windAngle, [double]$f.windSpeed / 1000); if ($st.hudOn) { $hudLink.Dial(14, 'SetValues', [double]$f.windAngle, [double]$f.windSpeed / 1000) }; } else { $windDial.Clear(); if ($st.hudOn) { $hudLink.Dial(14, 'Clear') }; }
        }
    })

    Update-Data
    $window.Show()
    $alert.Show()
    $phrase.Show()
    $handle.Show()
    # Window.Show() applies its own default location, so place the widget afterwards.
    $startPosition = Get-StartPosition
    Set-WidgetPosition $startPosition[0] $startPosition[1]
    $st.dpi = [Windows.PresentationSource]::FromVisual($window).CompositionTarget.TransformToDevice.M11
    $parts[0].hwnd = $st.hwnd
    if (-not $parts[0].width) { $parts[0].width = 440 * $st.scale }
    Update-PartButtons
    Set-DisplayLayout
    if ($parts[0].height) {
        Set-PartSize $parts[0] $parts[0].width $parts[0].height
        Update-SizeLabel
        Set-DisplayLayout
    } else {
        $window.Width = $parts[0].width
        $window.UpdateLayout()
        Set-FittedHeight
    }
    foreach ($part in $parts) { if ($part.id -gt 0 -and $part.id -lt $st.partCount) { Show-Part $part } }
    Set-DisplayLayout
    if ($st.chartsAdded) { Save-WidgetSettings }
    if ($hudFeature) {
        $bmp = New-Object Drawing.Bitmap 32, 32
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
        $g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(47, 91, 214))), 0, 0, 31, 31)
        $sf = New-Object Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
        $g.DrawString('HUD', (New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)), [Drawing.Brushes]::White, (New-Object Drawing.RectangleF(0, 0, 32, 32)), $sf)
        $g.Dispose()
        $tray = New-Object Windows.Forms.NotifyIcon
        $tray.Icon = [Drawing.Icon]::FromHandle($bmp.GetHicon())
        $tray.Text = 'TPV HUD'
        $trayMenu = New-Object Windows.Forms.ContextMenuStrip
        [void]$trayMenu.Items.Add('HUD settings', $null, { Open-HudSettings })
        [void]$trayMenu.Items.Add('Edit the HUD on the game', $null, { if (-not $st.display['hud']) { $st.display['hud'] = $true; Save-WidgetSettings; Sync-DisplayChecks }; Set-HudEditing $true })
        [void]$trayMenu.Items.Add('-')
        $st.trayWidget = New-Object Windows.Forms.ToolStripMenuItem 'Show the TPV widget'
        $st.trayWidget.Checked = -not $st.hudOnly
        $st.trayWidget.add_Click({ Set-HudOnly (-not $st.hudOnly) })
        [void]$trayMenu.Items.Add($st.trayWidget)
        [void]$trayMenu.Items.Add('-')
        [void]$trayMenu.Items.Add('Quit', $null, { $app.Shutdown() })
        $tray.ContextMenuStrip = $trayMenu
        $tray.add_MouseDoubleClick({ Open-HudSettings })
        $tray.Visible = $true
    }
    if ($st.hudOnly) { Set-HudOnly $true; Show-TrayNote 'TPV HUD is running' }
    $timer.Start()
    [void]$app.Run()
    $timer.Stop()
    if ($tray) { $tray.Visible = $false; $tray.Dispose(); $tray = $null }
    Save-RouteProfile $st.profile $learnedRouteDirectory
    try { if ($roads.Dirty) { $roads.Save($roadPath) } } catch { }
    Save-CoachLibrary $st.coach $coachPath
} catch {
    $inner = $_.Exception.InnerException; $trace = $(if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.ScriptStackTrace } else { $_.ScriptStackTrace })
    "error $(Get-Date -Format s): $($_ | Out-String)`n$trace" | Out-File -LiteralPath $logPath -Append -Encoding utf8
} finally {
    if ($tray) { $tray.Visible = $false; $tray.Dispose() }
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
