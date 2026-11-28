# Artemis SBS ↔ Second Life Bridge Architecture

```mermaid
flowchart TB
    subgraph WIN["Windows Gaming PC (Artemis Server + OBS)"]
        BAT["Toggle Artemis Bridge.bat / bridge.ps1"]
        ART_SRV["Artemis.exe (Server TCP :2010 + 3D Main Screen)"]
        ABT["Artemis Bridge Tools (ftd2xx.dll + DMXcommands + DmxDevices)"]
        OBS["OBS Studio (WHIP NVENC 1080p60, 0 B-frames)"]
        HOSTS["Windows hosts Split-DNS (your-domain.duckdns.org -> LXC Media IP)"]

        ART_SRV -->|"Game Events"| ABT
        ART_SRV -->|"Window Capture"| OBS
    end

    subgraph PVE["Proxmox VE Host"]
        subgraph LXC_MEDIA["LXC Media: artemis-mediamtx"]
            MTX["mediamtx.service (WebRTC :8889 + UDP :8189, LL-HLS :8888)"]
            PY["artemis-lights.service (artnet_to_sl.py - UDP :6454, HTTP :8890)"]
            PROXY["systemd-socket-proxyd (TCP :6081-6087 -> LXC Stations)"]
            DDNS["duckdns.sh (5-min IP updater cron)"]
        end

        subgraph LXC_STATIONS["LXC Stations: artemis-stations"]
            WINE["7x Isolated Stations: Xvfb + Wine Artemis.exe + x11vnc + noVNC (:6081-6087)"]
        end
    end

    subgraph NET["Router & DuckDNS"]
        FWD_MEDIA["Forwards -> LXC Media (TCP 8888-8890, UDP 8189)"]
        FWD_ST["Forwards -> LXC Stations (TCP 6081-6087)"]
    end

    subgraph SL["Second Life Bridge"]
        subgraph SIM["SL Region Server (LSL Engine)"]
            LSL_LIGHT["sl_bridge_lights.lsl (Ambient/Alert Lights, Sparks, Smoke, Fire, Shields, Hit Audio)"]
        end

        subgraph VIEWERS["Crew SL Viewers (CEF Media-on-a-Prim)"]
            MOAP_MAIN["Main Viewscreen Prim (Live 16:9 WebRTC Stream)"]
            MOAP_ST["7x Station Console Prims (sl_station_console.lsl)"]
        end
    end

    BAT -.->|"SSH start / stop / demo"| PVE
    BAT -.->|"Launch / Close"| OBS
    ABT -->|"Art-Net OpDmx UDP :6454 (9 ch)"| PY
    OBS -->|"WHIP Ingest (:8889/mainscreen/whip)"| MTX
    WINE <-->|"LAN Artemis Protocol (TCP :2010)"| ART_SRV
    HOSTS -.->|"Local LAN Bypass"| LXC_MEDIA
    PROXY -->|"Forwards local :6081-6087"| WINE

    LSL_LIGHT -->|"Auto-Register Cap URL (POST :8890/register)"| FWD_MEDIA
    FWD_MEDIA --> PY
    PY -->|"Persistent HTTPS POST (9-ch CSV ?token=...)"| LSL_LIGHT

    MTX <-->|"WebRTC Video + Audio (:8889 / UDP :8189)"| FWD_MEDIA
    FWD_MEDIA <--> MOAP_MAIN
    WINE <-->|"Interactive HTML5 VNC Canvas (:6081-6087)"| FWD_ST
    FWD_ST <-->|"Live Screen + Single-Click / Drag Input"| MOAP_ST
```
