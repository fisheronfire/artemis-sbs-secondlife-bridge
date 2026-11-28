param(
    [ValidateSet('start', 'stop', 'restart', 'status', 'toggle', 'demo', 'stations')]
    [string]$Action = 'status',
    [string]$Url = '',
    [string]$Stations = ''
)

$ErrorActionPreference = 'Stop'

$ConfigPath = Join-Path $PSScriptRoot 'bridge.config.ps1'
if (-not (Test-Path $ConfigPath)) {
    throw "Missing $ConfigPath. Copy bridge.config.example.ps1 to bridge.config.ps1 and fill in your settings."
}
$Cfg = & $ConfigPath

$ProxmoxHost  = $Cfg.ProxmoxHost
$LxcId        = [int]$Cfg.MediaLxcId
$StationLxcId = [int]$Cfg.StationLxcId
$BridgeToken  = $Cfg.BridgeToken
$ObsExe       = $Cfg.ObsExe
$AllStations  = @($Cfg.AllStations)
$UrlFile      = Join-Path $PSScriptRoot 'sl_url.txt'

if ($Url) {
    $clean = $Url.Trim()
    Set-Content -Path $UrlFile -Value $clean -Encoding ascii
    & ssh -o BatchMode=yes $ProxmoxHost "pct exec $LxcId -- bash -c 'printf ""%s\n"" ""$clean"" > /opt/artemis-bridge/sl_url.txt'"
}

function Resolve-StationUnits([string]$spec) {
    if (-not $spec) { return @() }
    $items = @($spec -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
    if ($items -contains 'all') { $items = $AllStations }
    return @($items | ForEach-Object { "artemis-station@$_" })
}

function Get-LocalArtNetProcs {
    Get-CimInstance Win32_Process -Filter "Name LIKE 'python%'" |
        Where-Object { $_.CommandLine -like '*artnet_to_sl.py*' }
}

function Get-ProxmoxStates {
    $unitList = ($AllStations | ForEach-Object { "artemis-station@$_" }) -join ' '
    $out = (& ssh -o BatchMode=yes $ProxmoxHost "pct exec $LxcId -- systemctl is-active mediamtx artemis-lights; pct exec $StationLxcId -- systemctl is-active $unitList" 2>$null)
    $lines = @($out -split "`r?`n" | Where-Object { $_ })
    $activeStations = @()
    for ($i = 0; $i -lt $AllStations.Count; $i++) {
        if ($lines.Count -gt (2 + $i) -and $lines[2 + $i].Trim() -eq 'active') {
            $activeStations += $AllStations[$i]
        }
    }
    return @{
        MediaMtx = if ($lines.Count -ge 1) { $lines[0].Trim() } else { 'unknown' }
        Lights   = if ($lines.Count -ge 2) { $lines[1].Trim() } else { 'unknown' }
        Stations = $activeStations
    }
}

function Stop-Bridge {
    & ssh -o BatchMode=yes $ProxmoxHost "pct exec $LxcId -- systemctl stop mediamtx artemis-lights; pct exec $StationLxcId -- systemctl stop 'artemis-station@*' || true"

    foreach ($proc in @(Get-LocalArtNetProcs)) {
        Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
    }

    foreach ($obs in @(Get-Process -Name 'obs64' -ErrorAction SilentlyContinue)) {
        $null = $obs.CloseMainWindow()
        $deadline = (Get-Date).AddSeconds(3)
        while (-not $obs.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 200
            $obs.Refresh()
        }
        if (-not $obs.HasExited) {
            Stop-Process -Id $obs.Id -Force -ErrorAction SilentlyContinue
        }
    }
}

function Start-Bridge {
    & ssh -o BatchMode=yes $ProxmoxHost "pct exec $LxcId -- systemctl start mediamtx artemis-lights"

    $units = Resolve-StationUnits $Stations
    if ($units.Count -gt 0) {
        $unitStr = $units -join ' '
        & ssh -o BatchMode=yes $ProxmoxHost "pct exec $StationLxcId -- systemctl start $unitStr"
    }

    if (-not (Get-Process -Name 'obs64' -ErrorAction SilentlyContinue) -and (Test-Path $ObsExe)) {
        Start-Process -FilePath $ObsExe -ArgumentList '--startstreaming' -WorkingDirectory (Split-Path $ObsExe) | Out-Null
    }
}

function Show-Status {
    $pve = Get-ProxmoxStates
    $obsProcs = @(Get-Process -Name 'obs64' -ErrorAction SilentlyContinue)
    $obsState = if ($obsProcs.Count -gt 0) { "running (PID $($obsProcs.Id -join ', '))" } else { 'stopped' }
    $stState = if ($pve.Stations.Count -gt 0) { "active ($($pve.Stations -join ', '))" } else { 'stopped' }

    Write-Host "MediaMTX (Proxmox LXC $LxcId):       $($pve.MediaMtx)"
    Write-Host "Artemis Lights (Proxmox LXC $LxcId): $($pve.Lights)"
    Write-Host "Stations (Proxmox LXC $StationLxcId):       $stState"
    Write-Host "OBS Studio (obs64):                 $obsState"
}

switch ($Action) {
    'start'    { Start-Bridge }
    'stop'     { Stop-Bridge }
    'restart'  { Stop-Bridge; Start-Sleep -Seconds 1; Start-Bridge }
    'stations' {
        $spec = if ($Stations) { $Stations } else { 'all' }
        $unitStr = (Resolve-StationUnits $spec) -join ' '
        & ssh -o BatchMode=yes $ProxmoxHost "pct exec $StationLxcId -- systemctl start $unitStr"
    }
    'toggle'   {
        $pve = Get-ProxmoxStates
        $anyRunning = ($pve.MediaMtx -eq 'active') -or ($pve.Lights -eq 'active') -or ($pve.Stations.Count -gt 0) -or (Get-LocalArtNetProcs) -or (Get-Process -Name 'obs64' -ErrorAction SilentlyContinue)
        if ($anyRunning) {
            Write-Host 'Stopping Artemis Bridge...'
            Stop-Bridge
        } else {
            Write-Host 'Starting Artemis Bridge...'
            Start-Bridge
        }
    }
    'demo'     { & ssh -o BatchMode=yes $ProxmoxHost "pct exec $LxcId -- /usr/bin/python3 /opt/artemis-bridge/artnet_to_sl.py --url-file /opt/artemis-bridge/sl_url.txt --token $BridgeToken --demo" }
    'status'   { }
}

Show-Status
