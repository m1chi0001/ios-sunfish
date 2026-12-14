<#
.SYNOPSIS
    Automatycznie podpina Google Pixel 4a (fastboot / ADB / iOS USB-ECM) do WSL2 przez usbipd-win.
.DESCRIPTION
    Wymaga zainstalowanego usbipd-win oraz uprawnień Administratora dla operacji `usbipd bind`.
    W trybie -Watch skrypt monitoruje magistralę USB co kilka sekund i po każdym restarcie telefonu
    (Android -> Fastboot -> iOS USB-ECM) automatycznie przekazuje urządzenie do wskazanej dystrybucji WSL2.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\wsl-attach-pixel.ps1 -Watch
#>

[CmdletBinding()]
param(
    [switch]$Watch,
    [string]$Distro = "Ubuntu",
    [int]$IntervalSec = 2,
    [switch]$ListOnly
)

$ErrorActionPreference = "Stop"

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-UsbipdPath {
    $cmd = Get-Command "usbipd" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = "C:\Program Files\usbipd-win\usbipd.exe"
    if (Test-Path $fallback) { return $fallback }
    return $null
}

function Get-PixelDevices {
    param([string]$UsbipdExe)
    $raw = & $UsbipdExe list 2>&1
    $results = @()
    $inPersisted = $false
    foreach ($line in $raw) {
        $text = [string]$line
        if ($text -match '^\s*Persisted:') {
            $inPersisted = $true
            continue
        }
        if ($inPersisted -or $text -match '^\s*$') { continue }
        # Typical format: BUSID  VID:PID    DEVICE                                                        STATE
        if ($text -match '^\s*(\d+-\d+(?:\.\d+)?)\s+([0-9a-fA-F]{4}:[0-9a-fA-F]{4})\s+(.+?)\s{2,}(Not shared|Shared|Attached)\s*$') {
            $busId = $Matches[1]
            $vidPid = $Matches[2].ToLower()
            $desc = $Matches[3].Trim()
            $state = $Matches[4].Trim()

            $isPixel = ($vidPid -match '^18d1:(4ee0|4ee1|4ee2|4ee7|4ee8|d001|d00d)$') -or
                       ($vidPid -match '^05ac:') -or
                       ($vidPid -match '^1209:0001$') -or
                       ($desc -match 'Pixel|Google|Fastboot|Android Bootloader|ADB|CDC|ECM|RNDIS|Sunfish|Sweet iOS|USB Ethernet')
            if ($isPixel) {
                $results += [PSCustomObject]@{
                    BusId  = $busId
                    VidPid = $vidPid
                    Device = $desc
                    State  = $state
                }
            }
        }
    }
    return $results
}

$usbipd = Get-UsbipdPath
if (-not $usbipd) {
    Write-Host "[!] Nie znaleziono usbipd-win." -ForegroundColor Red
    Write-Host "    Zainstaluj go w PowerShell (jako Administrator):" -ForegroundColor Yellow
    Write-Host "    winget install --exact --id dorssel.usbipd-win" -ForegroundColor Cyan
    exit 1
}

if ($ListOnly) {
    $found = Get-PixelDevices -UsbipdExe $usbipd
    if ($found.Count -eq 0) {
        Write-Host "Brak wykrytych urządzeń Pixel / Fastboot / iOS USB." -ForegroundColor Yellow
    } else {
        $found | Format-Table -AutoSize
    }
    exit 0
}

$isAdmin = Test-IsAdmin
if (-not $isAdmin) {
    Write-Host "[UWAGA] Brak uprawnień Administratora. Jeśli urządzenie ma stan 'Not shared', 'usbipd bind' nie zadziała." -ForegroundColor Yellow
}

function Invoke-AttachPass {
    $devs = Get-PixelDevices -UsbipdExe $usbipd
    if ($devs.Count -eq 0) {
        return $false
    }
    foreach ($d in $devs) {
        if ($d.State -eq "Attached") {
            continue
        }
        Write-Host ("[{0}] Wykryto {1} ({2}) [{3}] -> {4}" -f (Get-Date -Format "HH:mm:ss"), $d.BusId, $d.VidPid, $d.State, $d.Device) -ForegroundColor Cyan
        if ($d.State -eq "Not shared") {
            if (-not $isAdmin) {
                Write-Host "    Pominięto bind (uruchom PowerShell jako Administrator)." -ForegroundColor Red
                continue
            }
            & $usbipd bind --busid $d.BusId | Out-Null
        }
        & $usbipd attach --wsl $Distro --busid $d.BusId
        if ($LASTEXITCODE -eq 0) {
            Write-Host ("    Podpięto {0} do WSL2 ({1})." -f $d.BusId, $Distro) -ForegroundColor Green
        } else {
            Write-Host ("    Nie udało się podpiąć {0} (kod {1})." -f $d.BusId, $LASTEXITCODE) -ForegroundColor Red
        }
    }
    return $true
}

if (-not $Watch) {
    if (-not (Invoke-AttachPass)) {
        Write-Host "Nie znaleziono Pixel 4a (sprawdź kabel USB i tryb Fastboot/ADB)." -ForegroundColor Yellow
        exit 1
    }
    exit 0
}

Write-Host "Monitoruję USB dla Pixel 4a -> WSL2 ($Distro). Naciśnij Ctrl+C aby przerwać." -ForegroundColor Green
while ($true) {
    try {
        Invoke-AttachPass | Out-Null
    } catch {
        Write-Host ("[{0}] Błąd podczas skanowania: {1}" -f (Get-Date -Format "HH:mm:ss"), $_.Exception.Message) -ForegroundColor Yellow
    }
    Start-Sleep -Seconds $IntervalSec
}
