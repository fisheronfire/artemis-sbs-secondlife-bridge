# Artemis SBS ↔ Second Life Bridge

Run a full multi-crew **Artemis Spaceship Bridge Simulator** bridge inside **Second Life** with:
- **Live DMX Lighting & Hazard FX** (`sl_bridge_lights.lsl`): Ambient & Red-Alert room lighting, hull-damage sparks/smoke/fire emitters, directional shield indicators, and impact sound cues driven over Art-Net UDP by Artemis Bridge Tools.
- **Sub-Second Main Screen Viewscreen**: OBS Studio (WHIP NVENC) → MediaMTX WebRTC/LL-HLS → Second Life Media-on-a-Prim (MOAP).
- **7 Interactive In-World Bridge Consoles** (`helm`, `weapons`, `engineering`, `science`, `comms`, `captmap`, `data`): Headless Wine + Xvfb + x11vnc + hardened noVNC (`sl_station_console.lsl`) so SL crewmates can operate consoles directly in-world with zero local Artemis install.

See [docs/architecture.md](docs/architecture.md) for the full system diagram.

---

## Repository Layout

| Path | Purpose |
|---|---|
| `deploy/proxmox-setup.sh` | Provisions Proxmox LXC `artemis-mediamtx` & `artemis-stations` from `deploy/.env` |
| `server/artnet_to_sl.py` | Art-Net UDP `:6454` → persistent SL HTTPS bridge + `/register` + `/player` |
| `server/patch_artemis.py` | Patches `Artemis.exe` startup race under headless Wine/Xvfb (`0x004C1230`) |
| `server/console.html` | Borderless noVNC wrapper (blocks SL `Alt+Click` zoom modifier + 4s auto-reconnect) |
| `server/run-station.sh` | Per-station `Xvfb` + `Wine` + `x11vnc` + `websockify` runner |
| `lsl/sl_bridge_lights.lsl` | Second Life linkset lighting, particles, shields, and hit-audio receiver |
| `lsl/sl_station_console.lsl` | Second Life MOAP interactive station console + seated camera script |
| `windows/bridge.ps1` | Windows controller (`start`, `stop`, `toggle`, `status`, `demo`, `stations`) |
| `windows/dmx/` | 9-channel Artemis Bridge Tools `DMXcommands-default.xml` & `DmxDevices.xml.example` |

---

## Quick Start

### 1. Proxmox Containers
1. Tar your clean Steam Artemis folder on Windows:
   ```powershell
   tar.exe -cf artemis_clean.tar -C "E:\SteamLibrary\steamapps\common\Artemis" .
   scp artemis_clean.tar root@PROXMOX_IP:/tmp/
   ```
2. On your Proxmox host, configure `deploy/.env` and run:
   ```bash
   cp deploy/.env.example deploy/.env
   nano deploy/.env
   bash deploy/proxmox-setup.sh /tmp/artemis_clean.tar
   ```
3. Reserve static DHCP leases for both LXCs in your router and forward:
   - **Media LXC:** `TCP 8888–8890`, `UDP 8189`
   - **Stations LXC:** `TCP 6081–6087`
   - *(Optional)* **Windows PC:** `C:\Windows\System32\drivers\etc\hosts` → `<MEDIA_LXC_IP> your-domain.duckdns.org` if your router lacks NAT hairpinning.

### 2. Windows PC (Artemis + DMX + OBS)
1. Install **Artemis Bridge Tools** (`HookArtemis.bat`) against your Artemis folder.
2. Copy `windows/dmx/DMXcommands-default.xml` and `windows/dmx/DmxDevices.xml.example` (as `DmxDevices.xml`, with your Media LXC IP) into `%LocalAppData%\ArtemisBridgeTools\`.
3. Copy `windows/bridge.config.example.ps1` → `windows/bridge.config.ps1` and fill in your Proxmox host & token.
4. In OBS Studio, point **WHIP** to `http://<MEDIA_LXC_IP>:8889/mainscreen/whip` (0 B-frames, NVENC).
5. Double-click `windows/Toggle Artemis Bridge.bat` to start/stop everything.

### 3. Second Life Prims
1. **Lighting & FX Linkset:** Drop `lsl/sl_bridge_lights.lsl` into your bridge root prim, set `SHARED_TOKEN` and `REGISTER_URL`, and name child prims `ambient_light`, `ambient_strip`, `alert_light`, `alert_strip`, `spark_emitter`, `smoke_emitter`, `fire_emitter`, `shield_front`, `shield_rear`.
2. **Main Viewscreen:** Point a 16:9 prim's MOAP URL to `http://your-domain.duckdns.org:8890/player`.
3. **Station Consoles:** Drop `lsl/sl_station_console.lsl` into 7 console prims, set `HOST` and `VNC_TOKEN`, and set each prim's **Description** to `helm`, `weapons`, `engineering`, `science`, `comms`, `captmap`, or `data` (`1.5s` owner long-click binds the screen mesh face).
