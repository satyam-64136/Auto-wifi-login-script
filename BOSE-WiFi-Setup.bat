@echo off
title BOSE Wi-Fi Auto Login
powershell -NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -Command "try { & ([ScriptBlock]::Create(((Get-Content -LiteralPath '%~f0' -Raw) -split '::PS(?:BEGIN)')[1])) } catch { Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'BOSE Wi-Fi Setup error') }"
exit /b
::PSBEGIN
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xml, System.Drawing, System.Windows.Forms

$global:Dir      = Join-Path $env:LOCALAPPDATA 'BOSE-WiFi-Login'
$global:TaskName = 'BOSE WiFi Auto Login'

# ---------------------------------------------------------------------------
# Files that get installed on the friend's laptop
# ---------------------------------------------------------------------------
$global:LoginScript = @'
param([switch]$Manual)

$global:Ssid   = 'BOSE'
$global:Portal = 'https://172.16.30.200:8090'
$global:LastMsg = ''

try {
    Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; }
}
"@
} catch { }
[System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls

function global:Get-CurrentSsid {
    $line = netsh wlan show interfaces | Select-String '^\s*SSID\s*:\s*(.+)$' | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Trim() }
    return $null
}

function global:Test-Internet {
    try {
        $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 5
        return ($r.Content -match 'Microsoft Connect Test')
    } catch { return $false }
}

function global:Invoke-PortalLogin($u, $p) {
    $body = @{
        mode        = '191'
        username    = $u
        password    = $p
        a           = [string][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        producttype = '0'
    }
    try {
        $resp = Invoke-WebRequest -Uri "$($global:Portal)/login.xml" -Method Post -Body $body -UseBasicParsing -TimeoutSec 10
        if ($resp.Content -match '<message><!\[CDATA\[(.*?)\]\]></message>') { $global:LastMsg = $Matches[1] }
        elseif ($resp.Content -match '<message>(.*?)</message>') { $global:LastMsg = $Matches[1] }
    } catch {
        $global:LastMsg = 'Could not reach the login page.'
    }
}

function global:Invoke-Main {
    try {
        if ((Get-CurrentSsid) -ne $global:Ssid) {
            return @{ ok = $false; state = 'info'; title = 'Not on BOSE'; msg = 'Connect to the BOSE Wi-Fi first, then try again.' }
        }
        if (Test-Internet) {
            return @{ ok = $true; state = 'ok'; title = 'Already online'; msg = 'Your internet is working.' }
        }
        $cred = Import-Clixml (Join-Path $PSScriptRoot 'creds.xml')
        $u = $cred.UserName
        $p = $cred.GetNetworkCredential().Password
        for ($i = 0; $i -lt 3; $i++) {
            Invoke-PortalLogin $u $p
            Start-Sleep -Seconds 3
            if (Test-Internet) {
                return @{ ok = $true; state = 'ok'; title = 'Connected!'; msg = 'You are online.' }
            }
            Start-Sleep -Seconds 4
        }
        $m = $global:LastMsg
        if (-not $m) { $m = 'No reply from the login page.' }
        return @{ ok = $false; state = 'bad'; title = 'Login did not work'; msg = "The portal said: $m" }
    } catch {
        return @{ ok = $false; state = 'bad'; title = 'Something went wrong'; msg = $_.Exception.Message }
    }
}

if (-not $Manual) { [void](Invoke-Main); exit }

# ---- Manual mode: small popup window ----
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xml
$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="390" SizeToContent="Height" WindowStartupLocation="CenterScreen"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" Topmost="True" FontFamily="Segoe UI" ShowInTaskbar="False">
  <Border Margin="16" CornerRadius="18" Background="White">
    <Border.Effect><DropShadowEffect BlurRadius="24" ShadowDepth="0" Opacity="0.4"/></Border.Effect>
    <StackPanel Margin="28,28,28,24">
      <Border x:Name="Badge" Width="64" Height="64" CornerRadius="32" Background="#DBEAFE" HorizontalAlignment="Center">
        <TextBlock x:Name="Icon" Text="&#x2022;&#x2022;&#x2022;" FontSize="26" FontWeight="Bold" Foreground="#2563EB" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
      <TextBlock x:Name="Title" Text="Connecting..." FontSize="20" FontWeight="Bold" Foreground="#111827" HorizontalAlignment="Center" Margin="0,14,0,4"/>
      <TextBlock x:Name="Msg" Text="Logging you in to BOSE Wi-Fi" FontSize="13" Foreground="#4B5563" TextWrapping="Wrap" TextAlignment="Center"/>
      <Button x:Name="Ok" Content="OK" Visibility="Collapsed" Margin="0,18,0,0" Padding="16,10" FontSize="14" FontWeight="SemiBold" Foreground="White" Background="#2563EB" BorderThickness="0" Cursor="Hand"/>
    </StackPanel>
  </Border>
</Window>
"@
$global:w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
$global:wi = @{}
foreach ($n in 'Badge','Icon','Title','Msg','Ok') { $global:wi[$n] = $global:w.FindName($n) }
$global:conv = New-Object System.Windows.Media.BrushConverter
$global:wi.Ok.Add_Click({ $global:w.Close() })
$global:w.Add_ContentRendered({
    $r = Invoke-Main
    $bg = '#DBEAFE'; $fg = '#2563EB'; $ic = 'i'
    if ($r.state -eq 'ok')  { $bg = '#DCFCE7'; $fg = '#16A34A'; $ic = [string][char]0x2713 }
    if ($r.state -eq 'bad') { $bg = '#FEE2E2'; $fg = '#DC2626'; $ic = [string][char]0x2715 }
    $global:wi.Badge.Background = $global:conv.ConvertFromString($bg)
    $global:wi.Icon.Foreground  = $global:conv.ConvertFromString($fg)
    $global:wi.Icon.Text  = $ic
    $global:wi.Title.Text = $r.title
    $global:wi.Msg.Text   = $r.msg
    if ($r.ok) {
        $global:t = New-Object System.Windows.Threading.DispatcherTimer
        $global:t.Interval = [TimeSpan]::FromSeconds(3)
        $global:t.Add_Tick({ $global:t.Stop(); $global:w.Close() })
        $global:t.Start()
    } else {
        $global:wi.Ok.Visibility = 'Visible'
    }
})
[void]$global:w.ShowDialog()
'@

$global:VbsScript = @'
Set sh = CreateObject("WScript.Shell")
folder = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
extra = ""
If WScript.Arguments.Count > 0 Then extra = " -Manual"
sh.Run "powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & folder & "\login.ps1""" & extra, 0, False
'@

$global:UninstallBat = @'
@echo off
schtasks /Delete /TN "BOSE WiFi Auto Login" /F >nul 2>&1
powershell -NoProfile -Command "Remove-Item ([Environment]::GetFolderPath('Desktop') + '\BOSE WiFi Login.lnk') -ErrorAction SilentlyContinue"
echo BOSE Wi-Fi Auto Login has been removed.
(goto) 2>nul & rmdir /s /q "%~dp0"
'@

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function global:New-AppBitmap {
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
    $c1 = [System.Drawing.Color]::FromArgb(255, 37, 99, 235)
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

function global:Save-Ico($bytes, $path) {
    $fs = [System.IO.File]::Create($path)
    $bw = New-Object System.IO.BinaryWriter -ArgumentList $fs
    $bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]1)
    $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([UInt16]1); $bw.Write([UInt16]32)
    $bw.Write([UInt32]$bytes.Length); $bw.Write([UInt32]22)
    $bw.Write($bytes)
    $bw.Close(); $fs.Close()
}

function global:Flush-UI {
    $global:win.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
}

function global:Do-Install($user, $sec, $shortcut) {
    $dir = $global:Dir
    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    # Credentials, encrypted with Windows DPAPI (only this user on this PC can read them)
    New-Object System.Management.Automation.PSCredential -ArgumentList $user, $sec | Export-Clixml -Path (Join-Path $dir 'creds.xml')

    Set-Content -Path (Join-Path $dir 'login.ps1') -Value $global:LoginScript -Encoding UTF8
    Set-Content -Path (Join-Path $dir 'run.vbs') -Value $global:VbsScript -Encoding ASCII
    Set-Content -Path (Join-Path $dir 'Uninstall.bat') -Value $global:UninstallBat -Encoding ASCII
    Save-Ico $global:IconBytes (Join-Path $dir 'icon.ico')

    $me = "$env:USERDOMAIN\$env:USERNAME"
    $vbsPath = Join-Path $dir 'run.vbs'
    $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$me</UserId>
    </LogonTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[Provider[@Name='Microsoft-Windows-NetworkProfile'] and EventID=10000]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT5M</Interval>
      </Repetition>
      <StartBoundary>2024-01-01T00:00:00</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$me</UserId>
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
    <ExecutionTimeLimit>PT2M</ExecutionTimeLimit>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>wscript.exe</Command>
      <Arguments>//B //Nologo "$vbsPath"</Arguments>
    </Exec>
  </Actions>
</Task>
"@
    Register-ScheduledTask -TaskName $global:TaskName -Xml $xml -Force | Out-Null

    $lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'BOSE WiFi Login.lnk'
    if ($shortcut) {
        $ws = New-Object -ComObject WScript.Shell
        $lnk = $ws.CreateShortcut($lnkPath)
        $lnk.TargetPath = 'wscript.exe'
        $lnk.Arguments = "//B //Nologo `"$vbsPath`" manual"
        $lnk.IconLocation = (Join-Path $dir 'icon.ico') + ',0'
        $lnk.Description = 'Log in to BOSE Wi-Fi'
        $lnk.Save()
    } elseif (Test-Path $lnkPath) {
        Remove-Item $lnkPath -Force -ErrorAction SilentlyContinue
    }
}

function global:Do-Uninstall {
    Unregister-ScheduledTask -TaskName $global:TaskName -Confirm:$false -ErrorAction SilentlyContinue
    $lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'BOSE WiFi Login.lnk'
    Remove-Item $lnkPath -Force -ErrorAction SilentlyContinue
    Remove-Item $global:Dir -Recurse -Force -ErrorAction SilentlyContinue
}

function global:Show-Done($title, $text, $showTest) {
    $global:ui.DoneTitle.Text = $title
    $global:ui.DoneText.Text = $text
    if ($showTest) { $global:ui.BtnTest.Visibility = 'Visible' } else { $global:ui.BtnTest.Visibility = 'Collapsed' }
    $global:ui.FormPanel.Visibility = 'Collapsed'
    $global:ui.DonePanel.Visibility = 'Visible'
}

# ---------------------------------------------------------------------------
# The window
# ---------------------------------------------------------------------------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="BOSE Wi-Fi Auto Login" Width="470" SizeToContent="Height"
        WindowStartupLocation="CenterScreen" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="NoResize" FontFamily="Segoe UI">
  <Window.Resources>
    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="#2563EB"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="16,11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="10" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Secondary" TargetType="Button" BasedOn="{StaticResource Primary}">
      <Setter Property="Background" Value="#F3F4F6"/>
      <Setter Property="Foreground" Value="#374151"/>
    </Style>
    <Style x:Key="Danger" TargetType="Button" BasedOn="{StaticResource Primary}">
      <Setter Property="Background" Value="#FEF2F2"/>
      <Setter Property="Foreground" Value="#DC2626"/>
    </Style>
    <Style x:Key="Ghost" TargetType="Button" BasedOn="{StaticResource Primary}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="FontSize" Value="16"/>
      <Setter Property="Padding" Value="10,4"/>
    </Style>
    <Style x:Key="Field" TargetType="Border">
      <Setter Property="Background" Value="#F9FAFB"/>
      <Setter Property="BorderBrush" Value="#D1D5DB"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="9"/>
      <Setter Property="Padding" Value="10,8"/>
    </Style>
    <Style x:Key="Plain" TargetType="TextBox">
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Padding" Value="2"/>
    </Style>
  </Window.Resources>
  <Border Margin="16" CornerRadius="18" Background="White">
    <Border.Effect>
      <DropShadowEffect BlurRadius="24" ShadowDepth="0" Opacity="0.4"/>
    </Border.Effect>
    <StackPanel>
      <Border x:Name="Header" CornerRadius="18,18,0,0" Padding="26,22">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#2563EB" Offset="0"/>
            <GradientStop Color="#06B6D4" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <Grid>
          <StackPanel Orientation="Horizontal">
            <Image x:Name="Logo" Width="54" Height="54"/>
            <StackPanel Margin="14,0,30,0" VerticalAlignment="Center">
              <TextBlock Text="BOSE Wi-Fi Auto Login" Foreground="White" FontSize="20" FontWeight="Bold"/>
              <TextBlock x:Name="Sub" Text="Connect once. Never type your password again." Foreground="#E0F2FE" FontSize="12.5" Margin="0,3,0,0" TextWrapping="Wrap"/>
            </StackPanel>
          </StackPanel>
          <Button x:Name="BtnClose" Content="&#x2715;" Style="{StaticResource Ghost}" Foreground="White" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-14,-16,0"/>
        </Grid>
      </Border>

      <StackPanel x:Name="FormPanel" Margin="26,22,26,26">
        <TextBlock Text="Enter your hostel Wi-Fi login. It is saved encrypted on this laptop only and never leaves it." Foreground="#4B5563" TextWrapping="Wrap" FontSize="13"/>
        <TextBlock Text="Username" Margin="0,16,0,5" Foreground="#374151" FontWeight="SemiBold" FontSize="12.5"/>
        <Border Style="{StaticResource Field}">
          <TextBox x:Name="User" Style="{StaticResource Plain}"/>
        </Border>
        <TextBlock Text="Password" Margin="0,14,0,5" Foreground="#374151" FontWeight="SemiBold" FontSize="12.5"/>
        <Border Style="{StaticResource Field}">
          <PasswordBox x:Name="Pass" BorderThickness="0" Background="Transparent" FontSize="14" Padding="2"/>
        </Border>
        <CheckBox x:Name="ChkShortcut" Content="Add a shortcut to my desktop" IsChecked="True" Margin="0,16,0,0" Foreground="#374151" FontSize="13"/>
        <TextBlock x:Name="Err" Foreground="#DC2626" FontSize="12.5" TextWrapping="Wrap" Margin="0,12,0,0" Visibility="Collapsed"/>
        <Button x:Name="BtnInstall" Content="Install and connect" Style="{StaticResource Primary}" Margin="0,20,0,0"/>
        <Button x:Name="BtnUninstall" Content="Uninstall from this laptop" Style="{StaticResource Danger}" Margin="0,10,0,0" Visibility="Collapsed"/>
      </StackPanel>

      <StackPanel x:Name="DonePanel" Margin="26,28,26,26" Visibility="Collapsed">
        <Border Width="64" Height="64" CornerRadius="32" Background="#DCFCE7" HorizontalAlignment="Center">
          <TextBlock Text="&#x2713;" FontSize="34" FontWeight="Bold" Foreground="#16A34A" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <TextBlock x:Name="DoneTitle" Text="All set!" FontSize="20" FontWeight="Bold" Foreground="#111827" HorizontalAlignment="Center" Margin="0,14,0,6"/>
        <TextBlock x:Name="DoneText" TextWrapping="Wrap" TextAlignment="Center" Foreground="#4B5563" FontSize="13"/>
        <Button x:Name="BtnTest" Content="Test login now" Style="{StaticResource Primary}" Margin="0,20,0,0"/>
        <Button x:Name="BtnDone" Content="Close" Style="{StaticResource Secondary}" Margin="0,10,0,0"/>
      </StackPanel>
    </StackPanel>
  </Border>
</Window>
'@

$global:win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
$global:ui = @{}
foreach ($n in 'Header','Logo','Sub','User','Pass','ChkShortcut','Err','BtnInstall','BtnUninstall','BtnClose','FormPanel','DonePanel','DoneTitle','DoneText','BtnTest','BtnDone') {
    $global:ui[$n] = $global:win.FindName($n)
}

$global:IconBytes = Get-PngBytes (New-AppBitmap)
$imgSrc = ConvertTo-ImageSource $global:IconBytes
$global:ui.Logo.Source = $imgSrc
$global:win.Icon = $imgSrc

$global:ui.Header.Add_MouseLeftButtonDown({ try { $global:win.DragMove() } catch { } })
$global:ui.BtnClose.Add_Click({ $global:win.Close() })
$global:ui.BtnDone.Add_Click({ $global:win.Close() })
$global:win.Add_ContentRendered({ [void]$global:ui.User.Focus() })

$global:ui.BtnInstall.Add_Click({
    $u = $global:ui.User.Text.Trim()
    $p = $global:ui.Pass.SecurePassword
    if (-not $u -or $p.Length -eq 0) {
        $global:ui.Err.Text = 'Please enter both your username and password.'
        $global:ui.Err.Visibility = 'Visible'
        return
    }
    $global:ui.Err.Visibility = 'Collapsed'
    $global:ui.BtnInstall.IsEnabled = $false
    $global:ui.BtnInstall.Content = 'Installing...'
    Flush-UI
    try {
        Do-Install $u $p ([bool]$global:ui.ChkShortcut.IsChecked)
        Show-Done 'All set!' 'You will now be logged in automatically whenever you connect to BOSE. If you ever get disconnected, use the BOSE WiFi Login shortcut on your desktop.' $true
    } catch {
        $global:ui.Err.Text = 'Setup failed: ' + $_.Exception.Message
        $global:ui.Err.Visibility = 'Visible'
        $global:ui.BtnInstall.IsEnabled = $true
        $global:ui.BtnInstall.Content = 'Try again'
    }
})

$global:ui.Pass.Add_KeyDown({
    if ($_.Key -eq 'Return') {
        $global:ui.BtnInstall.RaiseEvent((New-Object System.Windows.RoutedEventArgs -ArgumentList ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }
})

$global:ui.BtnUninstall.Add_Click({
    Do-Uninstall
    Show-Done 'Removed' 'BOSE Wi-Fi Auto Login has been removed from this laptop.' $false
})

$global:ui.BtnTest.Add_Click({
    $vbsPath = Join-Path $global:Dir 'run.vbs'
    Start-Process -FilePath 'wscript.exe' -ArgumentList "//B //Nologo `"$vbsPath`" manual"
})

# Already installed? Offer update / uninstall.
$existing = Get-ScheduledTask -TaskName $global:TaskName -ErrorAction SilentlyContinue
if ($existing) {
    $global:ui.Sub.Text = 'Already installed on this laptop. Enter new details to update, or uninstall.'
    $global:ui.BtnInstall.Content = 'Update my login'
    $global:ui.BtnUninstall.Visibility = 'Visible'
}

[void]$global:win.ShowDialog()
