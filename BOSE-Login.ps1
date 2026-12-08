# BOSE hostel Wi-Fi auto login (Sophos / Cyberoam captive portal)
# Usage:
#   BOSE-Login.ps1          -> log in once and exit
#   BOSE-Login.ps1 -Watch   -> run in background, re-login whenever internet drops

param([switch]$Watch)

# ====== EDIT THESE ======
$Username = "1000028314"
$Password = "Satyam@56"
$Ssid     = "BOSE"
$Portal   = "https://172.16.30.200:8090"
# ========================

# Portal uses a self-signed certificate, so skip validation for this script only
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

function Get-CurrentSsid {
    $line = netsh wlan show interfaces | Select-String '^\s*SSID\s*:\s*(.+)$' | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Trim() }
    return $null
}

function Test-Internet {
    try {
        $r = Invoke-WebRequest -Uri "http://www.msftconnecttest.com/connecttest.txt" -UseBasicParsing -TimeoutSec 5
        return ($r.Content -match "Microsoft Connect Test")
    } catch { return $false }
}

function Invoke-PortalLogin {
    $body = @{
        mode        = "191"
        username    = $Username
        password    = $Password
        a           = [string][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        producttype = "0"
    }
    try {
        $resp = Invoke-WebRequest -Uri "$Portal/login.xml" -Method Post -Body $body -UseBasicParsing -TimeoutSec 10
        $msg = ""
        if ($resp.Content -match "<message><!\[CDATA\[(.*?)\]\]></message>") { $msg = $Matches[1] }
        elseif ($resp.Content -match "<message>(.*?)</message>") { $msg = $Matches[1] }
        if (-not $msg) { $msg = "(no message returned)" }
        Write-Host "[$(Get-Date -Format HH:mm:ss)] Portal says: $msg"
        return $true
    } catch {
        Write-Host "[$(Get-Date -Format HH:mm:ss)] Could not reach portal: $($_.Exception.Message)"
        return $false
    }
}

function Connect-Once {
    for ($i = 1; $i -le 3; $i++) {
        if (Invoke-PortalLogin) {
            Start-Sleep -Seconds 2
            if (Test-Internet) { Write-Host "Internet is working."; return $true }
        }
        Start-Sleep -Seconds 3
    }
    Write-Host "Login did not give internet access."
    return $false
}

if ($Watch) {
    while ($true) {
        if ((Get-CurrentSsid) -eq $Ssid) {
            if (-not (Test-Internet)) { [void](Connect-Once) }
        }
        Start-Sleep -Seconds 30
    }
} else {
    [void](Connect-Once)
}
