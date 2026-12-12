@echo off
title BOSE Wi-Fi Auto Login
set "BOSE_SELF=%~f0"
start "" conhost.exe --headless powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -Command "try { & ([ScriptBlock]::Create(((Get-Content -LiteralPath $env:BOSE_SELF -Raw) -split '::PS(?:BEGIN)')[1])) } catch { Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'BOSE Wi-Fi Setup error') }"
exit
::PSBEGIN
$global:Sw = [System.Diagnostics.Stopwatch]::StartNew()
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$global:Tm = @{ assemblies = $global:Sw.ElapsedMilliseconds }

$global:Dir      = Join-Path $env:LOCALAPPDATA 'BOSE-WiFi-Login'
$global:TaskName = 'BOSE WiFi Auto Login'
$global:RunKey   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$global:RunName  = 'BOSEWiFiLogin'
$global:Conhost  = Join-Path $env:WINDIR 'System32\conhost.exe'
$global:InstallWarn = ''

# ---------------------------------------------------------------------------
# Files that get installed on the friend's laptop
# ---------------------------------------------------------------------------
$global:LoginScript = @'
param([switch]$Manual, [switch]$Startup, [string]$ResultFile)

$global:PortalHost = '172.16.30.200'
$global:PortalPort = 8090
$global:Portal     = "https://$($global:PortalHost):$($global:PortalPort)"
$global:Here       = $PSScriptRoot
$global:Self       = $PSCommandPath
$global:PauseFile  = Join-Path $PSScriptRoot 'paused.txt'
$global:LastMsg    = ''
$global:LastStatus = ''
$global:Answered   = $false
$global:TrustReady = $false

# Only needed for the portal's self-signed certificate; set up lazily so the
# every-5-minutes check stays fast and does not compile anything when online.
function global:Enable-TrustAll {
    if ($global:TrustReady) { return }
    try {
        if (-not ('TrustAllCertsPolicy' -as [type])) {
            Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; }
}
"@
        }
        [System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
    } catch { }
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls
    } catch { }
    $global:TrustReady = $true
}

function global:New-Result($ok, $state, $title, $msg) {
    return @{ ok = $ok; state = $state; title = $title; msg = $msg }
}

function global:Test-Internet {
    try {
        $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 4
        if ([string]$r.Content -match 'Microsoft Connect Test') { return $true }
    } catch { }
    try {
        $r = Invoke-WebRequest -Uri 'http://connectivitycheck.gstatic.com/generate_204' -UseBasicParsing -TimeoutSec 4
        if ($r.StatusCode -eq 204) { return $true }
    } catch { }
    return $false
}

# True only when the hostel login page can be reached (works for Wi-Fi and cable,
# and does not depend on reading the Wi-Fi name, which Windows may hide).
function global:Test-Portal {
    $c = $null
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $iar = $c.BeginConnect($global:PortalHost, $global:PortalPort, $null, $null)
        $ok = $iar.AsyncWaitHandle.WaitOne(2500)
        if ($ok) { try { $c.EndConnect($iar) } catch { $ok = $false } }
        return [bool]$ok
    } catch { return $false }
    finally { if ($c) { try { $c.Close() } catch { } } }
}

function global:ConvertTo-FormBody($pairs) {
    $parts = foreach ($k in $pairs.Keys) {
        [uri]::EscapeDataString([string]$k) + '=' + [uri]::EscapeDataString([string]$pairs[$k])
    }
    return ($parts -join '&')
}

function global:Invoke-PortalLogin($u, $p) {
    Enable-TrustAll
    $global:LastMsg = ''; $global:LastStatus = ''; $global:Answered = $false
    $body = ConvertTo-FormBody ([ordered]@{
        mode        = '191'
        username    = $u
        password    = $p
        a           = [string][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        producttype = '0'
    })
    try {
        $resp = Invoke-WebRequest -Uri "$($global:Portal)/login.xml" -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing -TimeoutSec 10
        $c = $resp.Content
        if ($c -is [byte[]]) { $c = [System.Text.Encoding]::UTF8.GetString($c) }
        $c = [string]$c
        if ($c -match '(?s)<status>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</status>')   { $global:LastStatus = $Matches[1].Trim(); $global:Answered = $true }
        if ($c -match '(?s)<message>(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?</message>') { $global:LastMsg    = $Matches[1].Trim(); $global:Answered = $true }
    } catch {
        $global:Answered = $false
    }
}

# After the portal rejects a login, stay quiet for 30 minutes in background mode
# so a wrong password is never retried every 5 minutes (could lock the account).
function global:Test-Paused {
    if (-not (Test-Path $global:PauseFile)) { return $false }
    $age = (Get-Date) - (Get-Item $global:PauseFile).LastWriteTime
    return ($age.TotalMinutes -lt 30)
}
function global:Set-Paused($why) { try { Set-Content -Path $global:PauseFile -Value $why } catch { } }
function global:Clear-Paused { Remove-Item $global:PauseFile -Force -ErrorAction SilentlyContinue }

function global:Get-StoredCredential {
    return (Import-Clixml (Join-Path $global:Here 'creds.xml'))
}

# Small run log next to this script, so it is possible to see what happened at sign-in:
#   Get-Content "$env:LOCALAPPDATA\BOSE-WiFi-Login\run.log" -Tail 20
function global:Write-RunLog($msg) {
    try {
        $f = Join-Path $global:Here 'run.log'
        Add-Content -Path $f -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg)
        $lines = @(Get-Content -Path $f -ErrorAction SilentlyContinue)
        if ($lines.Count -gt 300) { $lines | Select-Object -Last 150 | Set-Content -Path $f }
    } catch { }
}

$global:TraceOn = $false
function global:Write-Trace($m) { if ($global:TraceOn) { Write-RunLog $m } }

function global:Invoke-Main([bool]$IsManual, [int]$Tries = 0, [bool]$AtSignIn = $false) {
    try {
        if (Test-Internet) {
            Write-Trace 'internet already working, nothing to do'
            Clear-Paused
            return (New-Result $true 'ok' 'Already online' 'Your internet is working.')
        }
        # A sign-in run (once per start-up) and a manual run ignore the 30-minute pause; the 5-minute task obeys it
        if ((-not $IsManual) -and (-not $AtSignIn) -and (Test-Paused)) {
            Write-Trace 'skipped: paused after an earlier rejected login'
            return (New-Result $false 'info' 'Paused' 'The last login was rejected. Waiting before trying again.')
        }

        # Right after joining the network the portal may need a few seconds to answer
        # (at sign-in the Wi-Fi can take a minute to connect, so startup mode waits much longer)
        if ($Tries -le 0) { $Tries = 5; if ($IsManual) { $Tries = 2 } }
        $reach = $false
        $waited = $false
        Write-Trace ('looking for the hostel login page (up to {0} checks, 3 s apart)' -f $Tries)
        for ($i = 0; $i -lt $Tries; $i++) {
            if (Test-Portal) { $reach = $true; break }
            $waited = $true
            if ($i -lt ($Tries - 1)) { Start-Sleep -Seconds 3 }
        }
        if ($reach) { Write-Trace ('login page reachable after {0} check(s)' -f ($i + 1)) }
        if (-not $reach) {
            Write-Trace 'login page never became reachable (not connected to the hostel network?)'
            return (New-Result $false 'info' 'Hostel network not found' 'Cannot reach the login page. Connect to the hostel Wi-Fi first, then try again.')
        }

        # Someone else (e.g. the 5-minute task) may have logged in while we were waiting
        if ($waited -and (Test-Internet)) {
            Clear-Paused
            return (New-Result $true 'ok' 'Already online' 'Your internet is working.')
        }

        $cred = Get-StoredCredential
        $u = $cred.UserName
        $p = $cred.GetNetworkCredential().Password

        for ($i = 0; $i -lt 3; $i++) {
            Invoke-PortalLogin $u $p
            Write-Trace ('login attempt {0}: answered={1} status=[{2}] message=[{3}]' -f ($i + 1), $global:Answered, $global:LastStatus, $global:LastMsg)
            if ($global:LastStatus -match '(?i)^live$') {
                Clear-Paused
                return (New-Result $true 'ok' 'Connected!' 'You are online.')
            }
            if ($global:Answered) {
                # The portal answered but did not let us in: do not hammer it
                Start-Sleep -Seconds 2
                if (Test-Internet) { Clear-Paused; return (New-Result $true 'ok' 'Connected!' 'You are online.') }
                $m = $global:LastMsg
                if (-not $m) { $m = 'The login page did not accept the login.' }
                Write-Trace 'the portal refused the login; background retries pause for 30 minutes'
                Set-Paused $m
                return (New-Result $false 'bad' 'Login was rejected' "The portal said: $m")
            }
            Start-Sleep -Seconds 3
        }
        return (New-Result $false 'bad' 'No reply' 'The login page did not answer. Try again in a moment.')
    } catch {
        return (New-Result $false 'bad' 'Something went wrong' $_.Exception.Message)
    }
}

# Helper mode used by the popup: do the work, write the answer to a file, exit.
if ($ResultFile) {
    $global:TraceOn = $true
    $r = Invoke-Main $true
    Write-RunLog ("manual run: {0} - {1}" -f $r.title, $r.msg)
    $json = $r | ConvertTo-Json -Compress
    Set-Content -Path ($ResultFile + '.tmp') -Value $json -Encoding UTF8
    Move-Item -Path ($ResultFile + '.tmp') -Destination $ResultFile -Force
    exit
}

# Quiet background mode: -Startup (at sign-in, waits up to ~75 s for the Wi-Fi) or the 5-minute / network-change task
if (-not $Manual) {
    if ($Startup) {
        $global:TraceOn = $true
        # Only one sign-in run at a time (the Startup entry and the sign-in task can both fire)
        $mx = $null
        $have = $true
        try {
            $mx = New-Object System.Threading.Mutex -ArgumentList $false, 'Local\BOSEWiFiLoginStartup'
            try { $have = $mx.WaitOne(0) } catch { $have = $true }
        } catch { $mx = $null }
        if (-not $have) { Write-RunLog 'sign-in run skipped: another sign-in run is already active'; exit }
        Write-RunLog ('sign-in run started (pid {0}); waiting up to ~75 s for the hostel network' -f $PID)
        $r = Invoke-Main $false 25 $true
        Write-RunLog ("sign-in run finished: {0} - {1}" -f $r.title, $r.msg)
        try { if ($mx) { $mx.ReleaseMutex() } } catch { }
    } else {
        $r = Invoke-Main $false
        if ($r.title -ne 'Already online') { Write-RunLog ("background run: {0} - {1}" -f $r.title, $r.msg) }
    }
    exit
}

# ---- Manual mode: smooth popup window (the work runs in a helper process) ----
# Start the helper NOW, so the login runs while this window is still loading
$global:tmp = Join-Path $env:TEMP ('bose-login-' + [guid]::NewGuid().ToString('N') + '.json')
$global:proc = $null
$global:startErr = $null
try {
    $conhost = Join-Path $env:WINDIR 'System32\conhost.exe'
    $argLine = "--headless powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -File `"$($global:Self)`" -ResultFile `"$($global:tmp)`""
    $global:proc = Start-Process -FilePath $conhost -ArgumentList $argLine -PassThru
} catch { $global:startErr = $_.Exception.Message }
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="400" SizeToContent="Height" WindowStartupLocation="CenterScreen"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" Topmost="True" ShowInTaskbar="False" UseLayoutRounding="True"
        FontFamily="Segoe UI Variable Display, Segoe UI">
  <Window.Resources>
    <LinearGradientBrush x:Key="Accent" StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#3B82F6" Offset="0"/>
      <GradientStop Color="#06B6D4" Offset="1"/>
    </LinearGradientBrush>
    <Style x:Key="Pill" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="{StaticResource Accent}"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="16,12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="13" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
              <Border.RenderTransform>
                <ScaleTransform x:Name="sc" ScaleX="1" ScaleY="1"/>
              </Border.RenderTransform>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleX" To="1.03" Duration="0:0:0.14"/>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleY" To="1.03" Duration="0:0:0.14"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.18"/>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.18"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.85"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid Margin="22">
    <Grid.RenderTransform>
      <TranslateTransform x:Name="CardShift" X="0" Y="0"/>
    </Grid.RenderTransform>
    <Border Margin="3" CornerRadius="24" Background="#000000" IsHitTestVisible="False">
      <Border.Effect>
        <DropShadowEffect BlurRadius="34" ShadowDepth="9" Direction="270" Opacity="0.55" Color="#000000"/>
      </Border.Effect>
      <Border.CacheMode>
        <BitmapCache/>
      </Border.CacheMode>
    </Border>
    <Border x:Name="Card" CornerRadius="24" BorderBrush="#1F2B45" BorderThickness="1">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#121C33" Offset="0"/>
          <GradientStop Color="#0A111F" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      
      <StackPanel Margin="32,34,32,30">
        <Grid Width="92" Height="92" HorizontalAlignment="Center">
          <Ellipse Width="84" Height="84" Stroke="#1E293B" StrokeThickness="4" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          <Canvas x:Name="SpinHost" Width="84" Height="84" HorizontalAlignment="Center" VerticalAlignment="Center">
            <Path x:Name="Spin" Data="M42,2 A40,40 0 0 1 82,42" Stroke="#38BDF8" StrokeThickness="4" StrokeStartLineCap="Round" StrokeEndLineCap="Round">
              <Path.RenderTransform>
                <RotateTransform x:Name="SpinRot" Angle="0" CenterX="42" CenterY="42"/>
              </Path.RenderTransform>
            </Path>
          </Canvas>
          <Border x:Name="ResBadge" Width="84" Height="84" CornerRadius="42" Opacity="0" Background="#22C55E" HorizontalAlignment="Center" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5">
            <Border.RenderTransform>
              <ScaleTransform x:Name="ResScale" ScaleX="0.4" ScaleY="0.4"/>
            </Border.RenderTransform>
            <TextBlock x:Name="ResIcon" Text="" FontFamily="Segoe UI Symbol" FontSize="40" FontWeight="Bold" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
        </Grid>
        <TextBlock x:Name="Title" Text="Connecting..." FontSize="22" FontWeight="Bold" Foreground="#F8FAFC" HorizontalAlignment="Center" Margin="0,22,0,6"/>
        <TextBlock x:Name="Msg" Text="Logging you in to the hostel Wi-Fi" FontSize="13.5" Foreground="#94A3B8" TextWrapping="Wrap" TextAlignment="Center"/>
        <Button x:Name="Ok" Content="OK" Style="{StaticResource Pill}" Visibility="Collapsed" Margin="0,24,0,0"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
"@
$global:w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
$global:wi = @{}
foreach ($n in 'Card','CardShift','Spin','SpinRot','SpinHost','ResBadge','ResScale','ResIcon','Title','Msg','Ok') { $global:wi[$n] = $global:w.FindName($n) }
$global:conv = New-Object System.Windows.Media.BrushConverter
$global:Done = $false

function global:Wa($target, $prop, $from, $to, $ms, $delay, $ease) {
    try {
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation
        if ($null -ne $from) { $a.From = [double]$from }
        $a.To = [double]$to
        $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds($ms))
        if ($delay) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
        if ($ease) { $a.EasingFunction = $ease }
        $target.BeginAnimation($prop, $a)
        return $a
    } catch { return $null }
}

function global:Close-Smooth {
    if ($global:Closing) { return }
    $global:Closing = $true
    [void](Wa $global:w ([System.Windows.UIElement]::OpacityProperty) $null 0 150 0 $null)
    $global:clT = New-Object System.Windows.Threading.DispatcherTimer
    $global:clT.Interval = [TimeSpan]::FromMilliseconds(170)
    $global:clT.Add_Tick({ $global:clT.Stop(); try { $global:w.Close() } catch { } })
    $global:clT.Start()
}

function global:Show-Result($r) {
    if ($global:Done) { return }
    $global:Done = $true
    try { $global:poll.Stop() } catch { }
    $color = '#3B82F6'; $icon = 'i'
    if ($r.state -eq 'ok')  { $color = '#22C55E'; $icon = [string][char]0x2713 }
    if ($r.state -eq 'bad') { $color = '#EF4444'; $icon = [string][char]0x2715 }
    $global:wi.ResBadge.Background = $global:conv.ConvertFromString($color)
    $global:wi.ResIcon.Text = $icon
    $global:wi.Title.Text = [string]$r.title
    $global:wi.Msg.Text   = [string]$r.msg
    $op = [System.Windows.UIElement]::OpacityProperty
    $out = New-Object System.Windows.Media.Animation.CubicEase; $out.EasingMode = 'EaseOut'
    $back = New-Object System.Windows.Media.Animation.BackEase; $back.EasingMode = 'EaseOut'; $back.Amplitude = 0.7
    [void](Wa $global:wi.SpinHost $op $null 0 180 0 $null)
    [void](Wa $global:wi.ResBadge $op 0 1 220 120 $null)
    [void](Wa $global:wi.ResScale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 0.4 1 520 120 $back)
    [void](Wa $global:wi.ResScale ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 0.4 1 520 120 $back)
    [void](Wa $global:wi.Title $op 0 1 300 200 $null)
    [void](Wa $global:wi.Msg $op 0 1 300 260 $null)
    if ($r.ok) {
        $global:closeT = New-Object System.Windows.Threading.DispatcherTimer
        $global:closeT.Interval = [TimeSpan]::FromMilliseconds(2600)
        $global:closeT.Add_Tick({ $global:closeT.Stop(); Close-Smooth })
        $global:closeT.Start()
    } else {
        $global:wi.Ok.Opacity = 0
        $global:wi.Ok.Visibility = 'Visible'
        [void](Wa $global:wi.Ok $op 0 1 300 360 $null)
        $x = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
        $x.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(360))
        foreach ($p in @(@(0,0), @(60,-8), @(120,8), @(190,-5), @(260,4), @(360,0))) {
            $kf = New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame
            $kf.Value = [double]$p[1]
            $kf.KeyTime = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($p[0]))
            [void]$x.KeyFrames.Add($kf)
        }
        try { $global:wi.CardShift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $x) } catch { }
    }
}

$global:wi.Ok.Add_Click({ Close-Smooth })
$global:wi.Card.Add_MouseLeftButtonDown({ try { $global:w.DragMove() } catch { } })

$global:w.Opacity = 0
$global:wi.CardShift.Y = 14
$global:w.Add_ContentRendered({
    $op = [System.Windows.UIElement]::OpacityProperty
    $out = New-Object System.Windows.Media.Animation.CubicEase; $out.EasingMode = 'EaseOut'
    $ok1 = Wa $global:w $op 0 1 240 0 $null
    if (-not $ok1) { $global:w.Opacity = 1 }
    [void](Wa $global:wi.CardShift ([System.Windows.Media.TranslateTransform]::YProperty) 14 0 380 0 $out)
    try {
        $spin = New-Object System.Windows.Media.Animation.DoubleAnimation
        $spin.From = 0; $spin.To = 360
        $spin.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(950))
        $spin.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $global:wi.SpinRot.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $spin)
    } catch { }

    if ($global:startErr) {
        Show-Result @{ ok = $false; state = 'bad'; title = 'Could not start'; msg = $global:startErr }
        return
    }
    $global:ticks = 0
    $global:poll = New-Object System.Windows.Threading.DispatcherTimer
    $global:poll.Interval = [TimeSpan]::FromMilliseconds(250)
    $global:poll.Add_Tick({
        $global:ticks++
        if (Test-Path $global:tmp) {
            try {
                $r = (Get-Content -Path $global:tmp -Raw | ConvertFrom-Json)
                Remove-Item $global:tmp -Force -ErrorAction SilentlyContinue
                Show-Result $r
                return
            } catch { }
        }
        if ($global:proc -and $global:proc.HasExited -and $global:ticks -gt 8 -and -not (Test-Path $global:tmp)) {
            Show-Result @{ ok = $false; state = 'bad'; title = 'Something went wrong'; msg = 'The login helper stopped unexpectedly. Try again.' }
            return
        }
        if ($global:ticks -gt 360) {
            Show-Result @{ ok = $false; state = 'bad'; title = 'Taking too long'; msg = 'No answer after 90 seconds. Try again in a moment.' }
        }
    })
    $global:poll.Start()
})
[void]$global:w.ShowDialog()
exit
'@

$global:UninstallBat = @'
@echo off
schtasks /Delete /TN "BOSE WiFi Auto Login" /F >nul 2>&1
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v BOSEWiFiLogin /f >nul 2>&1
powershell -NoProfile -Command "Remove-Item ([Environment]::GetFolderPath('Desktop') + '\BOSE WiFi Login.lnk') -ErrorAction SilentlyContinue; Remove-Item ([Environment]::GetFolderPath('Startup') + '\BOSE WiFi Auto Login.lnk') -ErrorAction SilentlyContinue"
echo BOSE Wi-Fi Auto Login has been removed.
(goto) 2>nul & rmdir /s /q "%~dp0"
'@

# Startup launcher: the Startup-folder shortcut points at THIS script (not at conhost.exe),
# so Windows lists it as "BOSE WiFi Auto Login". It starts the hidden login and closes at once.
$global:StartCmd = @'
@echo off
rem Starts BOSE Wi-Fi Auto Login at sign-in without showing a window.
echo %date% %time%  sign-in launcher started by Windows>>"%~dp0run.log"
start "" /min "%SystemRoot%\System32\conhost.exe" --headless powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -File "%~dp0login.ps1" -Startup
exit
'@

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function global:New-AppBitmap {
    Add-Type -AssemblyName System.Drawing
    $s = 256
    $bmp = New-Object System.Drawing.Bitmap -ArgumentList $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([System.Drawing.Color]::Transparent)
    $r = 56; $d = $r * 2
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $d, $d, 180, 90)
    $path.AddArc($s - $d - 1, 0, $d, $d, 270, 90)
    $path.AddArc($s - $d - 1, $s - $d - 1, $d, $d, 0, 90)
    $path.AddArc(0, $s - $d - 1, $d, $d, 90, 90)
    $path.CloseFigure()
    $rect = New-Object System.Drawing.Rectangle -ArgumentList 0, 0, $s, $s
    $c1 = [System.Drawing.Color]::FromArgb(255, 59, 130, 246)
    $c2 = [System.Drawing.Color]::FromArgb(255, 6, 182, 212)
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush -ArgumentList $rect, $c1, $c2, ([single]45)
    $g.FillPath($brush, $path)
    $pen = New-Object System.Drawing.Pen -ArgumentList ([System.Drawing.Color]::White), ([single]20)
    $pen.StartCap = 'Round'
    $pen.EndCap = 'Round'
    $cx = 128; $cy = 188
    foreach ($rad in 42, 84, 126) {
        $g.DrawArc($pen, ($cx - $rad), ($cy - $rad), (2 * $rad), (2 * $rad), 225, 90)
    }
    $g.FillEllipse([System.Drawing.Brushes]::White, ($cx - 15), ($cy - 15), 30, 30)
    $g.Dispose()
    return ,$bmp
}

function global:Get-PngBytes($bmp) {
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    return ,($ms.ToArray())
}

function global:ConvertTo-ImageSource($bytes) {
    $bi = New-Object System.Windows.Media.Imaging.BitmapImage
    $bi.BeginInit()
    $bi.StreamSource = New-Object System.IO.MemoryStream -ArgumentList (,$bytes)
    $bi.CacheOption = 'OnLoad'
    $bi.EndInit()
    $bi.Freeze()
    return $bi
}

function global:Get-IcoBytes($png) {
    # ICO header (6 bytes) + one directory entry (16 bytes) + the PNG data.
    # Plain byte arrays and Stream.Write(array, offset, count): no overload guessing.
    $hdr = [byte[]](0,0, 1,0, 1,0, 0,0,0,0, 1,0, 32,0) + [BitConverter]::GetBytes([UInt32]$png.Length) + [BitConverter]::GetBytes([UInt32]22)
    $ms = New-Object System.IO.MemoryStream
    $ms.Write($hdr, 0, $hdr.Length)
    $ms.Write($png, 0, $png.Length)
    return ,($ms.ToArray())
}

# Small log so a problem can be diagnosed: %TEMP%\BOSE-WiFi-Setup.log
function global:Write-Log($msg) {
    try {
        Add-Content -Path (Join-Path $env:TEMP 'BOSE-WiFi-Setup.log') -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg)
    } catch { }
}

# ---- animation helpers (every animation is optional: a failure never breaks the app) ----
function global:New-Ease($kind, $mode) {
    $e = New-Object ("System.Windows.Media.Animation.$kind")
    $e.EasingMode = $mode
    return $e
}

function global:Anim($target, $prop, $from, $to, $ms, $delay, $ease) {
    try {
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation
        if ($null -ne $from) { $a.From = [double]$from }
        $a.To = [double]$to
        $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds($ms))
        if ($delay) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
        if ($ease) { $a.EasingFunction = $ease }
        $target.BeginAnimation($prop, $a)
        return $a
    } catch { return $null }
}

function global:Shake {
    try {
        $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
        $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(380))
        foreach ($p in @(@(0,0), @(60,-9), @(120,9), @(190,-6), @(260,4), @(380,0))) {
            $kf = New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame
            $kf.Value = [double]$p[1]
            $kf.KeyTime = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($p[0]))
            [void]$a.KeyFrames.Add($kf)
        }
        $global:ui.CardShift.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $a)
    } catch { }
}

function global:Close-Smooth {
    if ($global:Closing) { return }
    $global:Closing = $true
    [void](Anim $global:win ([System.Windows.UIElement]::OpacityProperty) $null 0 150 0 $null)
    # Close on a plain timer: an animation's Completed callback is not reliable from PowerShell
    $global:clT = New-Object System.Windows.Threading.DispatcherTimer
    $global:clT.Interval = [TimeSpan]::FromMilliseconds(170)
    $global:clT.Add_Tick({ $global:clT.Stop(); try { $global:win.Close() } catch { } })
    $global:clT.Start()
}

# One Wi-Fi arc: dim -> bright three times, then stays bright
function global:Pulse($el, $delay) {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(1500))
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    foreach ($p in @(@(0,0.2), @(300,1), @(600,0.2), @(900,1), @(1200,0.2), @(1500,1))) {
        $kf = New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame
        $kf.Value = [double]$p[1]
        $kf.KeyTime = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($p[0]))
        [void]$a.KeyFrames.Add($kf)
    }
    $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
}

function global:Show-All {
    # Safety net: whatever the animations did, make everything visible
    try {
        $global:win.Opacity = 1
        $global:ui.CardShift.Y = 0
        foreach ($item in $global:Stagger) { $item.El.Opacity = 1; $item.Tt.Y = 0 }
        foreach ($n in 'Arc1','Arc2','Arc3') { $global:ui[$n].Opacity = 1 }
    } catch { }
}

function global:Play-Intro {
    try {
        $op  = [System.Windows.UIElement]::OpacityProperty
        $out = New-Ease 'CubicEase' 'EaseOut'
        $a = Anim $global:win $op 0 1 180 0 $null
        if (-not $a) { $global:win.Opacity = 1 }
        [void](Anim $global:ui.CardShift ([System.Windows.Media.TranslateTransform]::YProperty) 16 0 300 0 $out)
        foreach ($item in $global:Stagger) {
            [void](Anim $item.El $op 0 1 260 (30 + 30 * $item.I) $null)
            [void](Anim $item.Tt ([System.Windows.Media.TranslateTransform]::YProperty) 12 0 320 (30 + 30 * $item.I) $out)
        }
        $i = 0
        foreach ($n in 'Arc1','Arc2','Arc3') { Pulse $global:ui[$n] (120 + 180 * $i); $i++ }
        [void](Anim $global:ui.LogoGlow $op 0 0.75 800 100 $null)
    } catch {
        Write-Log ('intro animation failed: ' + $_.Exception.Message)
        Show-All
    }
    # If anything above silently did not run, show everything after 1.8 s anyway
    $global:safeT = New-Object System.Windows.Threading.DispatcherTimer
    $global:safeT.Interval = [TimeSpan]::FromMilliseconds(1800)
    $global:safeT.Add_Tick({ $global:safeT.Stop(); Show-All })
    $global:safeT.Start()
}

function global:Play-Done {
    try {
        $op   = [System.Windows.UIElement]::OpacityProperty
        $sx   = [System.Windows.Media.ScaleTransform]::ScaleXProperty
        $sy   = [System.Windows.Media.ScaleTransform]::ScaleYProperty
        $back = New-Ease 'BackEase' 'EaseOut'; $back.Amplitude = 0.7
        $out  = New-Ease 'CubicEase' 'EaseOut'
        $fade = Anim $global:ui.DonePanel $op 0 1 300 0 $null
        if (-not $fade) { $global:ui.DonePanel.Opacity = 1 }
        [void](Anim $global:ui.BadgeScale $sx 0.2 1 560 60 $back)
        [void](Anim $global:ui.BadgeScale $sy 0.2 1 560 60 $back)
        [void](Anim $global:ui.Ring $op 0.7 0 900 260 $null)
        [void](Anim $global:ui.RingScale $sx 1 1.55 900 260 $out)
        [void](Anim $global:ui.RingScale $sy 1 1.55 900 260 $out)
    } catch {
        Write-Log ('done animation failed: ' + $_.Exception.Message)
        $global:ui.DonePanel.Opacity = 1
    }
}

function global:Switch-ToDone {
    try {
        $global:ui.FormPanel.Visibility = 'Hidden'
        $global:ui.DonePanel.Opacity = 0
        $global:ui.DonePanel.Visibility = 'Visible'
        Play-Done
    } catch {
        Write-Log ('switch failed: ' + $_.Exception.Message)
        $global:ui.FormPanel.Visibility = 'Hidden'
        $global:ui.DonePanel.Visibility = 'Visible'
        $global:ui.DonePanel.Opacity = 1
    }
}

# Fade the form out, then (on a plain timer, not an animation callback) show the success panel
function global:Show-Done($title, $text, $showTest) {
    $global:ui.DoneTitle.Text = $title
    $global:ui.DoneText.Text = $text
    if ($showTest) { $global:ui.BtnTest.Visibility = 'Visible' } else { $global:ui.BtnTest.Visibility = 'Collapsed' }
    [void](Anim $global:ui.FormPanel ([System.Windows.UIElement]::OpacityProperty) 1 0 170 0 $null)
    $global:swT = New-Object System.Windows.Threading.DispatcherTimer
    $global:swT.Interval = [TimeSpan]::FromMilliseconds(210)
    $global:swT.Add_Tick({ $global:swT.Stop(); Switch-ToDone })
    $global:swT.Start()
}

# ---------------------------------------------------------------------------
# Background worker: all the slow Windows work happens here, never on the UI thread
# ---------------------------------------------------------------------------
$global:Worker = {
    param($action, $p)
    $ErrorActionPreference = 'Stop'
    $res = @{ ok = $true; warn = ''; error = ''; task = $false; startup = $false; signin = $false; wifi = '' }
    try {
        $dir = $p.Dir
        $lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'BOSE WiFi Login.lnk'

        if ($action -eq 'install') {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null

            # Credentials, encrypted with Windows DPAPI (only this user on this PC can read them)
            New-Object System.Management.Automation.PSCredential -ArgumentList $p.User, $p.Sec | Export-Clixml -Path (Join-Path $dir 'creds.xml')

            Set-Content -Path (Join-Path $dir 'login.ps1') -Value $p.LoginText -Encoding UTF8
            Set-Content -Path (Join-Path $dir 'Uninstall.bat') -Value $p.UninText -Encoding ASCII
            [System.IO.File]::WriteAllBytes((Join-Path $dir 'icon.ico'), $p.IcoBytes)
            Remove-Item (Join-Path $dir 'run.vbs') -Force -ErrorAction SilentlyContinue
            Remove-Item (Join-Path $dir 'paused.txt') -Force -ErrorAction SilentlyContinue

            $loginPath = Join-Path $dir 'login.ps1'
            $hl  = "--headless powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -File `"$loginPath`""
            $hlx = [System.Security.SecurityElement]::Escape($hl)
            $cx  = [System.Security.SecurityElement]::Escape($p.Conhost)
            $me  = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $mex = [System.Security.SecurityElement]::Escape($me)

            # Start at every sign-in: a shortcut in the Startup folder. It appears in
            # Settings > Apps > Startup as "BOSE WiFi Auto Login" and needs no admin rights.
            $startDir = [Environment]::GetFolderPath('Startup')
            $startLnk = Join-Path $startDir 'BOSE WiFi Auto Login.lnk'
            New-Item -ItemType Directory -Force -Path $startDir | Out-Null
            $wsh = New-Object -ComObject WScript.Shell
            $cmdPath = Join-Path $dir 'BOSE WiFi Auto Login.cmd'
            Set-Content -Path $cmdPath -Value $p.StartCmd -Encoding ASCII
            $sl = $wsh.CreateShortcut($startLnk)
            $sl.TargetPath = $cmdPath
            $sl.Arguments = ''
            $sl.WorkingDirectory = $dir
            $sl.IconLocation = (Join-Path $dir 'icon.ico') + ',0'
            $sl.Description = 'Logs in to the hostel Wi-Fi automatically'
            $sl.WindowStyle = 7
            $sl.Save()
            if (-not (Test-Path $startLnk)) { throw 'Could not create the startup entry.' }
            $res.startup = $true
            # remove the old registry startup entry from earlier versions (it would run a second copy)
            Remove-ItemProperty -Path $p.RunKey -Name $p.RunName -ErrorAction SilentlyContinue

            # Start when a network connects, and every 5 minutes (catches portal time-outs)
            $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-NetworkProfile'] and EventID=10000]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT2M</Interval>
      </Repetition>
      <StartBoundary>2024-01-01T00:00:00</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$mex</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <Enabled>true</Enabled>
    <Hidden>true</Hidden>
    <ExecutionTimeLimit>PT4M</ExecutionTimeLimit>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$cx</Command>
      <Arguments>$hlx</Arguments>
    </Exec>
  </Actions>
</Task>
"@
            try {
                Register-ScheduledTask -TaskName $p.TaskName -Xml $xml -Force | Out-Null
                $res.task = [bool](Get-ScheduledTask -TaskName $p.TaskName -ErrorAction SilentlyContinue)
            } catch {
                $res.warn = 'Windows would not allow the background reconnect task on this laptop, so auto login runs when you sign in. If you ever lose connection, use the desktop shortcut.'
            }

            # A second, independent sign-in trigger (20 s after sign-in). If Windows refuses it, the Startup entry still works.
            $hlsx = [System.Security.SecurityElement]::Escape("$hl -Startup")
            $xml2 = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$mex</UserId>
      <Delay>PT20S</Delay>
    </LogonTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$mex</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <Enabled>true</Enabled>
    <Hidden>true</Hidden>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$cx</Command>
      <Arguments>$hlsx</Arguments>
    </Exec>
  </Actions>
</Task>
"@
            try {
                Register-ScheduledTask -TaskName ($p.TaskName + ' (sign-in)') -Xml $xml2 -Force | Out-Null
                $res.signin = [bool](Get-ScheduledTask -TaskName ($p.TaskName + ' (sign-in)') -ErrorAction SilentlyContinue)
            } catch { }

            # Best effort: make Windows join BOSE by itself when the laptop starts (needs the BOSE profile to exist)
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $o = & netsh wlan set profileparameter name=BOSE connectionmode=auto 2>&1 | Out-String
                $res.wifi = $o.Trim()
            } catch { $res.wifi = 'not changed' }
            $ErrorActionPreference = $prevEap

            if ($p.Shortcut) {
                $ws = New-Object -ComObject WScript.Shell
                $lnk = $ws.CreateShortcut($lnkPath)
                $lnk.TargetPath = $p.Conhost
                $lnk.Arguments = "$hl -Manual"
                $lnk.IconLocation = (Join-Path $dir 'icon.ico') + ',0'
                $lnk.Description = 'Log in to the hostel Wi-Fi'
                $lnk.Save()
            } elseif (Test-Path $lnkPath) {
                Remove-Item $lnkPath -Force -ErrorAction SilentlyContinue
            }
        } else {
            Unregister-ScheduledTask -TaskName $p.TaskName -Confirm:$false -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskName ($p.TaskName + ' (sign-in)') -Confirm:$false -ErrorAction SilentlyContinue
            Remove-ItemProperty -Path $p.RunKey -Name $p.RunName -ErrorAction SilentlyContinue
            Remove-Item (Join-Path ([Environment]::GetFolderPath('Startup')) 'BOSE WiFi Auto Login.lnk') -Force -ErrorAction SilentlyContinue
            Remove-Item $lnkPath -Force -ErrorAction SilentlyContinue
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch {
        $res.ok = $false
        $res.error = $_.Exception.Message
    }
    return $res
}

function global:Start-Work($action, $p) {
    Write-Log "work started: $action"
    try {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'STA'
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript($global:Worker.ToString()).AddArgument($action).AddArgument($p)
        $global:Job = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke(); Action = $action; Ticks = 0 }
    } catch {
        Finish-Work $action @{ ok = $false; error = $_.Exception.Message; warn = '' }
        return
    }
    $global:workT = New-Object System.Windows.Threading.DispatcherTimer
    $global:workT.Interval = [TimeSpan]::FromMilliseconds(150)
    $global:workT.Add_Tick({ Poll-Work })
    $global:workT.Start()
}

function global:Poll-Work {
    $j = $global:Job
    $j.Ticks = $j.Ticks + 1
    $dots = '.' * ($j.Ticks % 4)
    if ($j.Action -eq 'install') { $global:ui.BtnInstall.Content = 'Installing' + $dots }
    else { $global:ui.BtnUninstall.Content = 'Removing' + $dots }

    if ($j.H.IsCompleted) {
        $global:workT.Stop()
        $res = @{ ok = $false; error = 'The installer returned no result.'; warn = '' }
        try {
            $out = $j.PS.EndInvoke($j.H)
            foreach ($o in $out) {
                $b = $o.psobject.BaseObject
                if ($b -is [hashtable]) { $res = $b }
            }
            if ((-not $res.ok) -and (-not $res.error) -and $j.PS.Streams.Error.Count -gt 0) {
                $res.error = [string]$j.PS.Streams.Error[0]
            }
        } catch {
            $res = @{ ok = $false; error = $_.Exception.Message; warn = '' }
        }
        try { $j.PS.Dispose(); $j.RS.Close(); $j.RS.Dispose() } catch { }
        Finish-Work $j.Action $res
    } elseif ($j.Ticks -gt 400) {
        $global:workT.Stop()
        Finish-Work $j.Action @{ ok = $false; error = 'This is taking too long. Close the window and try again.'; warn = '' }
    }
}

function global:Finish-Work($action, $res) {
    Write-Log ("work finished: {0} ok={1} error=[{2}] warn=[{3}]" -f $action, $res.ok, $res.error, $res.warn)
    if ($res.ok) {
        if ($action -eq 'install') {
            $msg = 'It will now log you in automatically every time you start the laptop and whenever you connect to the hostel Wi-Fi. If you ever get disconnected, use the BOSE WiFi Login shortcut on your desktop.'
            if ($res.warn) { $msg = $msg + "`n`nNote: " + $res.warn }
            if ($res.wifi -and ($res.wifi -notmatch '(?i)updated|success')) { $msg = $msg + "`n`nTip: connect to BOSE once and tick Connect automatically, so Windows joins it by itself when the laptop starts." }
            Show-Done 'All set!' $msg $true
        } else {
            Show-Done 'Removed' 'BOSE Wi-Fi Auto Login has been removed from this laptop.' $false
        }
        return
    }
    $global:ui.Err.Text = 'Something went wrong: ' + $res.error
    $global:ui.Err.Visibility = 'Visible'
    $global:ui.BtnInstall.IsEnabled = $true
    $global:ui.BtnUninstall.IsEnabled = $true
    $global:ui.BtnInstall.Content = 'Try again'
    $global:ui.BtnUninstall.Content = 'Uninstall from this laptop'
    Shake
}

# ---------------------------------------------------------------------------
# The window
# ---------------------------------------------------------------------------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="BOSE Wi-Fi Auto Login" Width="480" SizeToContent="Height"
        WindowStartupLocation="CenterScreen" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="NoResize" UseLayoutRounding="True"
        FontFamily="Segoe UI Variable Display, Segoe UI">
  <Window.Resources>
    <LinearGradientBrush x:Key="Accent" StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#3B82F6" Offset="0"/>
      <GradientStop Color="#06B6D4" Offset="1"/>
    </LinearGradientBrush>
    <LinearGradientBrush x:Key="CardBg" StartPoint="0,0" EndPoint="0,1">
      <GradientStop Color="#121C33" Offset="0"/>
      <GradientStop Color="#0A111F" Offset="1"/>
    </LinearGradientBrush>
    <RadialGradientBrush x:Key="TopGlow" Center="0.25,0" GradientOrigin="0.25,0" RadiusX="0.85" RadiusY="1">
      <GradientStop Color="#403B82F6" Offset="0"/>
      <GradientStop Color="#003B82F6" Offset="1"/>
    </RadialGradientBrush>

    <Style x:Key="BtnBase" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="16,13"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="13" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
              <Border.RenderTransform>
                <ScaleTransform x:Name="sc" ScaleX="1" ScaleY="1"/>
              </Border.RenderTransform>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleX" To="1.02" Duration="0:0:0.14"/>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleY" To="1.02" Duration="0:0:0.14"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.18"/>
                      <DoubleAnimation Storyboard.TargetName="sc" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.18"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="{StaticResource Accent}"/>
    </Style>
    <Style x:Key="Secondary" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#1B2740"/>
      <Setter Property="Foreground" Value="#CBD5E1"/>
    </Style>
    <Style x:Key="Danger" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="#2A1218"/>
      <Setter Property="Foreground" Value="#F87171"/>
    </Style>
    <Style x:Key="Ghost" TargetType="Button" BasedOn="{StaticResource BtnBase}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#64748B"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Padding" Value="10,6"/>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Foreground" Value="#F8FAFC"/>
        </Trigger>
      </Style.Triggers>
    </Style>

    <Style x:Key="FieldText" TargetType="TextBox">
      <Setter Property="Foreground" Value="#F1F5F9"/>
      <Setter Property="CaretBrush" Value="#38BDF8"/>
      <Setter Property="SelectionBrush" Value="#2563EB"/>
      <Setter Property="FontSize" Value="14.5"/>
      <Setter Property="Padding" Value="14,12"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="bd" Background="#0D1628" BorderBrush="#243047" BorderThickness="1" CornerRadius="13">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="#38BDF8"/>
                <Setter TargetName="bd" Property="Background" Value="#101B31"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="FieldPass" TargetType="PasswordBox">
      <Setter Property="Foreground" Value="#F1F5F9"/>
      <Setter Property="CaretBrush" Value="#38BDF8"/>
      <Setter Property="SelectionBrush" Value="#2563EB"/>
      <Setter Property="FontSize" Value="14.5"/>
      <Setter Property="Padding" Value="14,12"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="PasswordBox">
            <Border x:Name="bd" Background="#0D1628" BorderBrush="#243047" BorderThickness="1" CornerRadius="13">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="#38BDF8"/>
                <Setter TargetName="bd" Property="Background" Value="#101B31"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Check" TargetType="CheckBox">
      <Setter Property="Foreground" Value="#CBD5E1"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Border x:Name="box" Width="21" Height="21" CornerRadius="7" BorderThickness="1.5" BorderBrush="#334155" Background="#0D1628" VerticalAlignment="Center">
                <Path x:Name="tick" Data="M4,9.5 L7.8,13.2 L14.5,5.5" Stroke="White" StrokeThickness="2.2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Opacity="0"/>
              </Border>
              <ContentPresenter Margin="11,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="Background" Value="#2563EB"/>
                <Setter TargetName="box" Property="BorderBrush" Value="#38BDF8"/>
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="tick" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="tick" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.1"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#64748B"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="22">
    <Grid.RenderTransform>
      <TranslateTransform x:Name="CardShift" X="0" Y="0"/>
    </Grid.RenderTransform>
    <Border Margin="3" CornerRadius="24" Background="#000000" IsHitTestVisible="False">
      <Border.Effect>
        <DropShadowEffect BlurRadius="34" ShadowDepth="9" Direction="270" Opacity="0.55" Color="#000000"/>
      </Border.Effect>
      <Border.CacheMode>
        <BitmapCache/>
      </Border.CacheMode>
    </Border>
    <Border x:Name="Card" CornerRadius="24" Background="{StaticResource CardBg}" BorderBrush="#1F2B45" BorderThickness="1">
      
      <Grid>
        <Border Height="190" VerticalAlignment="Top" CornerRadius="24,24,0,0" Background="{StaticResource TopGlow}" IsHitTestVisible="False"/>
        <StackPanel>
          <Grid x:Name="Header" Background="Transparent" Margin="30,28,30,0">
            <StackPanel Orientation="Horizontal">
              <Grid Width="68" Height="68">
                <Ellipse x:Name="LogoGlow" Width="96" Height="96" Opacity="0.5" HorizontalAlignment="Center" VerticalAlignment="Center">
                  <Ellipse.Fill>
                    <RadialGradientBrush>
                      <GradientStop Color="#8038BDF8" Offset="0"/>
                      <GradientStop Color="#0038BDF8" Offset="1"/>
                    </RadialGradientBrush>
                  </Ellipse.Fill>
                </Ellipse>
                <Border Width="64" Height="64" CornerRadius="20" Background="{StaticResource Accent}" HorizontalAlignment="Center" VerticalAlignment="Center">
                  <Canvas Width="64" Height="64">
                    <Path x:Name="Arc3" Data="M10.79,24.79 A30,30 0 0 1 53.21,24.79" Stroke="White" StrokeThickness="4.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                    <Path x:Name="Arc2" Data="M17.86,31.86 A20,20 0 0 1 46.14,31.86" Stroke="White" StrokeThickness="4.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                    <Path x:Name="Arc1" Data="M24.93,38.93 A10,10 0 0 1 39.07,38.93" Stroke="White" StrokeThickness="4.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                    <Ellipse Canvas.Left="28.5" Canvas.Top="42.5" Width="7" Height="7" Fill="White"/>
                  </Canvas>
                </Border>
              </Grid>
              <StackPanel Margin="18,0,0,0" VerticalAlignment="Center">
                <TextBlock Text="BOSE Wi-Fi" Foreground="#F8FAFC" FontSize="25" FontWeight="Bold"/>
                <TextBlock x:Name="Sub" Text="Sign in once. Stay connected." Foreground="#94A3B8" FontSize="13" Margin="0,2,0,0" TextWrapping="Wrap" MaxWidth="250"/>
              </StackPanel>
            </StackPanel>
            <Button x:Name="BtnClose" Content="&#x2715;" Style="{StaticResource Ghost}" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-12,-16,0"/>
          </Grid>

          <Grid>
          <StackPanel x:Name="FormPanel" Margin="30,24,30,30">
            <TextBlock Text="Enter your hostel Wi-Fi login. It is stored encrypted on this laptop and never leaves it." Foreground="#94A3B8" FontSize="13" TextWrapping="Wrap" LineHeight="19"/>
            <TextBlock Text="USERNAME" Margin="0,22,0,8" Foreground="#64748B" FontSize="11" FontWeight="SemiBold"/>
            <TextBox x:Name="User" Style="{StaticResource FieldText}"/>
            <TextBlock Text="PASSWORD" Margin="0,18,0,8" Foreground="#64748B" FontSize="11" FontWeight="SemiBold"/>
            <PasswordBox x:Name="Pass" Style="{StaticResource FieldPass}"/>
            <CheckBox x:Name="ChkShortcut" Style="{StaticResource Check}" Content="Add a shortcut to my desktop" IsChecked="True" Margin="0,20,0,0"/>
            <TextBlock x:Name="Err" Foreground="#F87171" FontSize="12.5" TextWrapping="Wrap" Margin="0,14,0,0" Visibility="Collapsed"/>
            <Button x:Name="BtnInstall" Content="Install and connect" Style="{StaticResource Primary}" Margin="0,24,0,0"/>
            <Button x:Name="BtnUninstall" Content="Uninstall from this laptop" Style="{StaticResource Danger}" Margin="0,10,0,0" Visibility="Collapsed"/>
          </StackPanel>

          <StackPanel x:Name="DonePanel" Margin="30,28,30,30" Visibility="Hidden" VerticalAlignment="Center">
            <Grid Width="116" Height="116" HorizontalAlignment="Center">
              <Ellipse Width="116" Height="116" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False">
                <Ellipse.Fill>
                  <RadialGradientBrush>
                    <GradientStop Color="#5022C55E" Offset="0.45"/>
                    <GradientStop Color="#0022C55E" Offset="1"/>
                  </RadialGradientBrush>
                </Ellipse.Fill>
              </Ellipse>
              <Ellipse x:Name="Ring" Width="86" Height="86" Stroke="#22C55E" StrokeThickness="2" Opacity="0" HorizontalAlignment="Center" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5">
                <Ellipse.RenderTransform>
                  <ScaleTransform x:Name="RingScale" ScaleX="1" ScaleY="1"/>
                </Ellipse.RenderTransform>
              </Ellipse>
              <Border Width="80" Height="80" CornerRadius="40" HorizontalAlignment="Center" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#22C55E" Offset="0"/>
                    <GradientStop Color="#10B981" Offset="1"/>
                  </LinearGradientBrush>
                </Border.Background>
                <Border.RenderTransform>
                  <ScaleTransform x:Name="BadgeScale" ScaleX="1" ScaleY="1"/>
                </Border.RenderTransform>
                <Canvas Width="80" Height="80">
                  <Path Data="M24,41 L35,52 L57,29" Stroke="White" StrokeThickness="6" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
                </Canvas>
              </Border>
            </Grid>
            <TextBlock x:Name="DoneTitle" Text="All set!" FontSize="24" FontWeight="Bold" Foreground="#F8FAFC" HorizontalAlignment="Center" Margin="0,18,0,8"/>
            <TextBlock x:Name="DoneText" TextWrapping="Wrap" TextAlignment="Center" Foreground="#94A3B8" FontSize="13.5" LineHeight="20"/>
            <Button x:Name="BtnTest" Content="Test login now" Style="{StaticResource Primary}" Margin="0,24,0,0"/>
            <Button x:Name="BtnDone" Content="Close" Style="{StaticResource Secondary}" Margin="0,10,0,0"/>
          </StackPanel>
          </Grid>
        </StackPanel>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

$global:win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
$global:Tm.xaml = $global:Sw.ElapsedMilliseconds
$global:ui = @{}
foreach ($n in 'Header','Sub','User','Pass','ChkShortcut','Err','BtnInstall','BtnUninstall','BtnClose','FormPanel','DonePanel','DoneTitle','DoneText','BtnTest','BtnDone','CardShift','LogoGlow','Arc1','Arc2','Arc3','BadgeScale','Ring','RingScale') {
    $global:ui[$n] = $global:win.FindName($n)
}

# The icon is drawn just after the window appears (keeps startup fast)
$global:IconBytes = $null
$global:IcoBytes  = $null
function global:Ensure-Icon {
    if ($global:IcoBytes) { return }
    $global:IconBytes = Get-PngBytes (New-AppBitmap)
    $global:IcoBytes  = Get-IcoBytes $global:IconBytes
    try { $global:win.Icon = ConvertTo-ImageSource $global:IconBytes } catch { }
}

# A problem inside any handler must never freeze the window: log it and carry on
$global:win.Dispatcher.Add_UnhandledException({
    param($sender, $e)
    Write-Log ('UI error: ' + $e.Exception.Message)
    $e.Handled = $true
})

$global:ui.Header.Add_MouseLeftButtonDown({ try { $global:win.DragMove() } catch { } })
$global:ui.BtnClose.Add_Click({ Close-Smooth })
$global:ui.BtnDone.Add_Click({ Close-Smooth })
$global:win.Add_ContentRendered({
    $global:Tm.shown = $global:Sw.ElapsedMilliseconds
    try { [void]$global:ui.User.Focus() } catch { }
    Play-Intro
    $global:icT = New-Object System.Windows.Threading.DispatcherTimer
    $global:icT.Interval = [TimeSpan]::FromMilliseconds(60)
    $global:icT.Add_Tick({
        $global:icT.Stop()
        try { Ensure-Icon } catch { Write-Log ('icon failed: ' + $_.Exception.Message) }
        Write-Log ('startup ms: assemblies={0} xaml={1} window-shown={2} icon-ready={3}' -f $global:Tm.assemblies, $global:Tm.xaml, $global:Tm.shown, $global:Sw.ElapsedMilliseconds)
    })
    $global:icT.Start()
})

$global:ui.BtnInstall.Add_Click({
    if (-not $global:ui.BtnInstall.IsEnabled) { return }
    try {
        $u = $global:ui.User.Text.Trim()
        $pw = $global:ui.Pass.SecurePassword
        if (-not $u -or $pw.Length -eq 0) {
            $global:ui.Err.Text = 'Please enter both your username and password.'
            $global:ui.Err.Visibility = 'Visible'
            Shake
            return
        }
        $global:ui.Err.Visibility = 'Collapsed'
        $global:ui.BtnInstall.IsEnabled = $false
        $global:ui.BtnUninstall.IsEnabled = $false
        $global:ui.BtnInstall.Content = 'Installing'
        Ensure-Icon
        Start-Work 'install' @{
            Dir       = $global:Dir
            User      = $u
            Sec       = $pw
            Shortcut  = [bool]$global:ui.ChkShortcut.IsChecked
            LoginText = $global:LoginScript
            UninText  = $global:UninstallBat
            StartCmd  = $global:StartCmd
            IcoBytes  = $global:IcoBytes
            Conhost   = $global:Conhost
            RunKey    = $global:RunKey
            RunName   = $global:RunName
            TaskName  = $global:TaskName
        }
    } catch {
        Write-Log ('install click failed: ' + $_.Exception.Message)
        $global:ui.Err.Text = 'Something went wrong: ' + $_.Exception.Message
        $global:ui.Err.Visibility = 'Visible'
        $global:ui.BtnInstall.IsEnabled = $true
        $global:ui.BtnUninstall.IsEnabled = $true
        $global:ui.BtnInstall.Content = 'Try again'
    }
})

$global:ui.Pass.Add_KeyDown({
    if ($_.Key -eq 'Return') {
        $global:ui.BtnInstall.RaiseEvent((New-Object System.Windows.RoutedEventArgs -ArgumentList ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }
})

$global:ui.BtnUninstall.Add_Click({
    if (-not $global:ui.BtnUninstall.IsEnabled) { return }
    try {
        $global:ui.Err.Visibility = 'Collapsed'
        $global:ui.BtnInstall.IsEnabled = $false
        $global:ui.BtnUninstall.IsEnabled = $false
        $global:ui.BtnUninstall.Content = 'Removing'
        Start-Work 'uninstall' @{
            Dir      = $global:Dir
            RunKey   = $global:RunKey
            RunName  = $global:RunName
            TaskName = $global:TaskName
        }
    } catch {
        Write-Log ('uninstall click failed: ' + $_.Exception.Message)
        $global:ui.Err.Text = 'Something went wrong: ' + $_.Exception.Message
        $global:ui.Err.Visibility = 'Visible'
        $global:ui.BtnInstall.IsEnabled = $true
        $global:ui.BtnUninstall.IsEnabled = $true
        $global:ui.BtnUninstall.Content = 'Uninstall from this laptop'
    }
})

$global:ui.BtnTest.Add_Click({
    try {
        $loginPath = Join-Path $global:Dir 'login.ps1'
        Start-Process -FilePath $global:Conhost -ArgumentList "--headless powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -File `"$loginPath`" -Manual"
    } catch { Write-Log ('test click failed: ' + $_.Exception.Message) }
})

# Already installed? (registry only: instant, unlike asking Task Scheduler)
$hasStartup = $false
try { $hasStartup = Test-Path (Join-Path ([Environment]::GetFolderPath('Startup')) 'BOSE WiFi Auto Login.lnk') } catch { }
$existing = $null
try { $existing = Get-ItemProperty -Path $global:RunKey -Name $global:RunName -ErrorAction Stop } catch { }
if ($hasStartup -or $existing) {
    if ($hasStartup) { $global:ui.Sub.Text = 'Installed and set to start with Windows. Update your login or uninstall.' }
    else { $global:ui.Sub.Text = 'Installed, but not set to start with Windows. Press Update to fix that.' }
    $global:ui.BtnInstall.Content = 'Update my login'
    $global:ui.BtnUninstall.Visibility = 'Visible'
}

# Prepare the staggered entrance (Show-All makes everything visible if animations are unavailable)
$global:Stagger = @()
try {
    $global:win.Opacity = 0
    $global:ui.CardShift.Y = 16
    foreach ($n in 'Arc1','Arc2','Arc3') { $global:ui[$n].Opacity = 0.2 }
    $i = 0
    foreach ($child in $global:ui.FormPanel.Children) {
        $tt = New-Object System.Windows.Media.TranslateTransform
        $tt.Y = 12
        $child.RenderTransform = $tt
        $child.Opacity = 0
        $global:Stagger += [pscustomobject]@{ El = $child; Tt = $tt; I = $i }
        $i++
    }
} catch {
    Write-Log ('entrance setup failed: ' + $_.Exception.Message)
    $global:win.Opacity = 1
}

Write-Log 'setup window opened'
[void]$global:win.ShowDialog()
# Let an install that is still running finish, then end the process so no PowerShell icon lingers
try { if ($global:Job -and -not $global:Job.H.IsCompleted) { [void]$global:Job.H.AsyncWaitHandle.WaitOne(30000) } } catch { }
Write-Log 'setup window closed'
exit
