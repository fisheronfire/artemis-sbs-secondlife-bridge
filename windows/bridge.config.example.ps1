# Copy to bridge.config.ps1 and fill in your Proxmox host, LXC IDs, and token.
@{
    ProxmoxHost  = 'root@192.168.0.2'
    MediaLxcId   = 104
    StationLxcId = 105
    BridgeToken  = 'change_me_bridge_token'
    ObsExe       = 'C:\Program Files\obs-studio\bin\64bit\obs64.exe'
    AllStations  = @('helm', 'weapons', 'engineering', 'science', 'comms', 'captmap', 'data')
}
