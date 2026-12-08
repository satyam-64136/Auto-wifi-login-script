@echo off
title BOSE Wi-Fi Auto Login - Setup
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([ScriptBlock]::Create(((Get-Content -LiteralPath '%~f0' -Raw) -split '::PS(?:BEGIN)')[1]))"
echo.
pause
exit /b
::PSBEGIN
$ErrorActionPreference = 'Stop'
$dir  = Join-Path $env:LOCALAPPDATA 'BOSE-WiFi-Login'
$task = 'BOSE WiFi Auto Login'

Write-Host ''
Write-Host '=== BOSE Wi-Fi Auto Login - Setup ===' -ForegroundColor Cyan
Write-Host 'Enter your own Wi-Fi login. It is stored encrypted on this laptop only.'
Write-Host ''
$user = Read-Host 'Username'
$pass = Read-Host 'Password' -AsSecureString
if (-not $user -or $pass.Length -eq 0) {
    Write-Host 'Username and password are required. Run setup again.' -ForegroundColor Red
    return
}

New-Item -ItemType Directory -Force -Path $dir | Out-Null

# 1) Save credentials (encrypted with Windows DPAPI: only this user on this PC can read them)
New-Object System.Management.Automation.PSCredential($user, $pass) | Export-Clixml -Path (Join-Path $dir 'creds.xml')

# 2) The login script
$loginScript = @'
param([switch]$Manual)

$Ssid   = 'BOSE'
$Portal = 'https://172.16.30.200:8090'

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

function Show($text) {
    if ($Manual) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($text, 'BOSE Wi-Fi Login')
    }
}

function Get-CurrentSsid {
    $line = netsh wlan show interfaces | Select-String '^\s*SSID\s*:\s*(.+)$' | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Trim() }
    return $null
}

function Test-Internet {
    try {
        $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 5
        return ($r.Content -match 'Microsoft Connect Test')
    } catch { return $false }
}

$script:lastMsg = ''
function Invoke-PortalLogin($u, $p) {
    $body = @{
        mode        = '191'
        username    = $u
        password    = $p
        a           = [string][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        producttype = '0'
    }
    try {
        $resp = Invoke-WebRequest -Uri "$Portal/login.xml" -Method Post -Body $body -UseBasicParsing -TimeoutSec 10
        if ($resp.Content -match '<message><!\[CDATA\[(.*?)\]\]></message>') { $script:lastMsg = $Matches[1] }
        elseif ($resp.Content -match '<message>(.*?)</message>') { $script:lastMsg = $Matches[1] }
    } catch {
        $script:lastMsg = 'Could not reach the login page.'
    }
}

if ((Get-CurrentSsid) -ne $Ssid) { Show "You are not connected to $Ssid."; exit }
if (Test-Internet) { Show 'You are already online.'; exit }

$cred = Import-Clixml (Join-Path $PSScriptRoot 'creds.xml')
$u = $cred.UserName
$p = $cred.GetNetworkCredential().Password

$ok = $false
for ($i = 0; $i -lt 3 -and -not $ok; $i++) {
    Invoke-PortalLogin $u $p
    Start-Sleep -Seconds 3
    if (Test-Internet) { $ok = $true } else { Start-Sleep -Seconds 4 }
}

if ($ok) { Show 'Connected! Internet is working.' }
else     { Show "Login did not work. Portal said: $($script:lastMsg)" }
'@
Set-Content -Path (Join-Path $dir 'login.ps1') -Value $loginScript -Encoding UTF8

# 3) Hidden launcher (no black window)
$vbs = @'
Set sh = CreateObject("WScript.Shell")
folder = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
extra = ""
If WScript.Arguments.Count > 0 Then extra = " -Manual"
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & folder & "\login.ps1""" & extra, 0, False
'@
Set-Content -Path (Join-Path $dir 'run.vbs') -Value $vbs -Encoding ASCII

# 4) Uninstaller
$unin = @'
@echo off
schtasks /Delete /TN "BOSE WiFi Auto Login" /F >nul 2>&1
powershell -NoProfile -Command "Remove-Item ([Environment]::GetFolderPath('Desktop') + '\BOSE WiFi Login.lnk') -ErrorAction SilentlyContinue"
echo BOSE Wi-Fi Auto Login has been removed.
(goto) 2>nul & rmdir /s /q "%~dp0"
'@
Set-Content -Path (Join-Path $dir 'Uninstall.bat') -Value $unin -Encoding ASCII

# 5) Scheduled task: at logon + when a network connects + every 5 minutes (catches timeouts)
$me   = "$env:USERDOMAIN\$env:USERNAME"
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
try {
    Register-ScheduledTask -TaskName $task -Xml $xml -Force | Out-Null
} catch {
    Write-Host "Could not create the automatic task: $($_.Exception.Message)" -ForegroundColor Red
    return
}

# 6) Desktop shortcut for manual login
$desktop = [Environment]::GetFolderPath('Desktop')
$ws = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut((Join-Path $desktop 'BOSE WiFi Login.lnk'))
$lnk.TargetPath = 'wscript.exe'
$lnk.Arguments = "//B //Nologo `"$vbsPath`" manual"
$lnk.IconLocation = 'shell32.dll,14'
$lnk.Save()

Write-Host ''
Write-Host 'Setup complete!' -ForegroundColor Green
Write-Host ' - It now logs you in automatically when you connect to BOSE.'
Write-Host ' - If you ever get disconnected, double-click "BOSE WiFi Login" on your desktop.'
Write-Host " - To remove it, run Uninstall.bat in: $dir"
Write-Host ''
Write-Host 'Testing a login now...'
Start-Process -FilePath 'wscript.exe' -ArgumentList "//B //Nologo `"$vbsPath`" manual"
