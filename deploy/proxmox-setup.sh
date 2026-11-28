#!/usr/bin/env bash
# Provision Proxmox LXC 104 (MediaMTX + Lights + Socket Proxy) and LXC 105 (7x Wine Artemis Stations).
# Usage: cp deploy/.env.example deploy/.env && edit deploy/.env && bash deploy/proxmox-setup.sh /path/to/artemis_clean.tar
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
ARTEMIS_TAR="${1:-}"

if [ ! -f "$ENV_FILE" ]; then
  echo "Missing $ENV_FILE. Copy deploy/.env.example to deploy/.env and configure it." >&2
  exit 1
fi
if [ -z "$ARTEMIS_TAR" ] || [ ! -f "$ARTEMIS_TAR" ]; then
  echo "Usage: $0 /path/to/artemis_clean.tar (tar of your Steam Artemis directory)" >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$ENV_FILE"

echo "==> Creating LXC $LXC_MEDIA_ID (artemis-mediamtx)..."
pct create "$LXC_MEDIA_ID" "$DEBIAN_TEMPLATE" \
  --hostname artemis-mediamtx --cores 4 --memory 2048 --swap 512 \
  --storage "$PVE_STORAGE" --rootfs "${PVE_STORAGE}:8" \
  --net0 name=eth0,bridge=vmbr0,ip=dhcp --onboot 1 --unprivileged 1 --features nesting=1
pct start "$LXC_MEDIA_ID"
sleep 5

pct exec "$LXC_MEDIA_ID" -- bash -s <<'EOF'
set -euo pipefail
apt-get update && apt-get install -y curl python3 ca-certificates
mkdir -p /opt/artemis-bridge /etc/mediamtx
MEDIAMTX_VER="v1.12.2"
curl -fsSL "https://github.com/bluenviron/mediamtx/releases/download/${MEDIAMTX_VER}/mediamtx_${MEDIAMTX_VER}_linux_amd64.tar.gz" \
  | tar -xz -C /usr/local/bin mediamtx
EOF

pct push "$LXC_MEDIA_ID" "$REPO_ROOT/server/artnet_to_sl.py" /opt/artemis-bridge/artnet_to_sl.py
pct push "$LXC_MEDIA_ID" "$REPO_ROOT/server/duckdns.sh" /opt/artemis-bridge/duckdns.sh
pct push "$LXC_MEDIA_ID" "$REPO_ROOT/server/mediamtx.yml.example" /etc/mediamtx/mediamtx.yml
pct push "$LXC_MEDIA_ID" "$REPO_ROOT/server/systemd/artemis-lights.service" /etc/systemd/system/artemis-lights.service

pct exec "$LXC_MEDIA_ID" -- bash -s <<EOF
set -euo pipefail
chmod 755 /opt/artemis-bridge/artnet_to_sl.py /opt/artemis-bridge/duckdns.sh
printf '%s' "$BRIDGE_TOKEN" > /opt/artemis-bridge/bridge.token
printf '%s' "$DUCKDNS_DOMAIN" > /opt/artemis-bridge/duckdns.domain
printf '%s' "$DUCKDNS_TOKEN" > /opt/artemis-bridge/duckdns.token
chmod 600 /opt/artemis-bridge/*.token
touch /opt/artemis-bridge/sl_url.txt

cat > /etc/systemd/system/mediamtx.service <<'UNIT'
[Unit]
Description=MediaMTX WebRTC/LL-HLS Server
After=network-online.target

[Service]
ExecStart=/usr/local/bin/mediamtx /etc/mediamtx/mediamtx.yml
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
UNIT

echo "*/5 * * * * root /opt/artemis-bridge/duckdns.sh >/dev/null 2>&1" > /etc/cron.d/duckdns
systemctl daemon-reload
systemctl enable --now mediamtx artemis-lights
EOF

echo "==> Creating LXC $LXC_STATIONS_ID (artemis-stations)..."
pct create "$LXC_STATIONS_ID" "$DEBIAN_TEMPLATE" \
  --hostname artemis-stations --cores 20 --memory 12288 --swap 512 \
  --storage "$PVE_STORAGE" --rootfs "${PVE_STORAGE}:12" \
  --net0 name=eth0,bridge=vmbr0,ip=dhcp --onboot 1 --unprivileged 1 --features nesting=1
pct start "$LXC_STATIONS_ID"
sleep 5

pct push "$LXC_STATIONS_ID" "$ARTEMIS_TAR" /tmp/artemis_clean.tar
pct push "$LXC_STATIONS_ID" "$REPO_ROOT/server/console.html" /tmp/console.html
pct push "$LXC_STATIONS_ID" "$REPO_ROOT/server/patch_artemis.py" /tmp/patch_artemis.py
pct push "$LXC_STATIONS_ID" "$REPO_ROOT/server/run-station.sh" /tmp/run-station.sh
pct push "$LXC_STATIONS_ID" "$REPO_ROOT/server/systemd/artemis-station@.service" /etc/systemd/system/artemis-station@.service

pct exec "$LXC_STATIONS_ID" -- bash -s <<EOF
set -euo pipefail
dpkg --add-architecture i386
apt-get update
apt-get install -y wine wine32 xvfb x11vnc websockify novnc python3 x11-utils x11-xserver-utils

mkdir -p /opt/artemis-base /opt/stations
tar -xf /tmp/artemis_clean.tar -C /opt/artemis-base
rm -f /tmp/artemis_clean.tar
[ -f /opt/artemis-base/ftd2xx-orig.dll ] && cp -f /opt/artemis-base/ftd2xx-orig.dll /opt/artemis-base/ftd2xx.dll
[ -f /opt/artemis-base/dat/DMXcommands-orig.xml ] && cp -f /opt/artemis-base/dat/DMXcommands-orig.xml /opt/artemis-base/dat/DMXcommands.xml
rm -f /opt/artemis-base/ajdmx.dll /opt/artemis-base/abt-win10.dll /opt/artemis-base/ArtemisMissionLogger.exe

python3 /tmp/patch_artemis.py /opt/artemis-base/Artemis.exe
mv -f /tmp/console.html /usr/share/novnc/console.html
mv -f /tmp/run-station.sh /opt/stations/run-station.sh
chmod 755 /opt/stations/run-station.sh
rm -f /tmp/patch_artemis.py

x11vnc -storepasswd "$VNC_TOKEN" /opt/stations/vnc.pass >/dev/null 2>&1

# Pre-build 32-bit Wine prefix template
rm -rf /opt/wine-template
Xvfb :99 -screen 0 1024x768x24 -ac >/dev/null 2>&1 &
XPID=\$!
sleep 1
DISPLAY=:99 WINEARCH=win32 WINEPREFIX=/opt/wine-template WINEDLLOVERRIDES="mscoree=d;mshtml=d;winemenubuilder.exe=d" wineboot -i >/dev/null 2>&1 || true
wineserver -k >/dev/null 2>&1 || true
kill "\$XPID" 2>/dev/null || true

python3 - <<'PY'
import os, shutil
stations = [
    ("helm", 1, "clientHelm"),
    ("weapons", 2, "clientWeapon"),
    ("engineering", 3, "clientEngineer"),
    ("science", 4, "clientScience"),
    ("comms", 5, "clientComms"),
    ("captmap", 6, "clientCaptMap"),
    ("data", 7, "clientData"),
]
base_ini = open("/opt/artemis-base/artemis.ini", "rb").read().decode("latin1").splitlines()
host_ip = "${BRIDGE_SUBNET_HOST_ARTEMIS}"

for st, disp, lock_key in stations:
    d = f"/opt/stations/{st}"
    os.makedirs(d, exist_ok=True)
    for name in os.listdir("/opt/artemis-base"):
        if name == "artemis.ini":
            continue
        dst = os.path.join(d, name)
        if not os.path.exists(dst):
            os.symlink(os.path.join("/opt/artemis-base", name), dst)
    out = []
    for line in base_ini:
        s = line.strip()
        if s.startswith((";gameWindowWidth=", "gameWindowWidth=")): out.append("gameWindowWidth=1024")
        elif s.startswith((";gameWindowHeight=", "gameWindowHeight=")): out.append("gameWindowHeight=768")
        elif s.startswith((";gameWindowMode=", "gameWindowMode=")): out.append("gameWindowMode=1")
        elif s.startswith((";clientSide=", "clientSide=")): out.append("clientSide=1")
        elif s.startswith((f";{lock_key}=", f"{lock_key}=")): out.append(f"{lock_key}=1")
        elif s.startswith((";forceAddress=", "forceAddress=")): out.append(f"forceAddress={host_ip}")
        elif s.startswith("useJoystick="): out.append("useJoystick=0")
        elif s.startswith("showVisTab="): out.append("showVisTab=0")
        elif s.startswith("helmShipEditing="): out.append("helmShipEditing=0")
        elif s.startswith("allowOptionButton="): out.append("allowOptionButton=0")
        elif s.startswith("damageEffectType="): out.append("damageEffectType=0")
        else: out.append(line)
    open(f"{d}/artemis.ini", "wb").write(("\r\n".join(out) + "\r\n").encode("latin1"))
    if not os.path.exists(f"{d}/pfx"):
        shutil.copytree("/opt/wine-template", f"{d}/pfx", symlinks=True)
    open(f"{d}/station.env", "w").write(f"STATION={st}\nDISP_NUM={disp}\nVNC_PORT={5900+disp}\nWEB_PORT={6080+disp}\n")
PY

systemctl daemon-reload
systemctl enable --now artemis-station@helm artemis-station@weapons artemis-station@engineering artemis-station@science artemis-station@comms artemis-station@captmap artemis-station@data
EOF

ST_IP="$(pct exec "$LXC_STATIONS_ID" -- hostname -I | tr ' ' '\n' | grep -E '^[0-9]+\.' | head -n1)"
pct exec "$LXC_MEDIA_ID" -- bash -s <<EOF
set -euo pipefail
for port in 6081 6082 6083 6084 6085 6086 6087; do
  cat > "/etc/systemd/system/station-proxy-\${port}.socket" <<SOCK
[Unit]
Description=Station Console Socket Proxy (\${port})

[Socket]
ListenStream=\${port}

[Install]
WantedBy=sockets.target
SOCK
  cat > "/etc/systemd/system/station-proxy-\${port}.service" <<SVC
[Unit]
Description=Station Console Proxy to ${ST_IP}:\${port}
Requires=station-proxy-\${port}.socket
After=station-proxy-\${port}.socket

[Service]
ExecStart=/lib/systemd/systemd-socket-proxyd ${ST_IP}:\${port}
SVC
done
systemctl daemon-reload
for port in 6081 6082 6083 6084 6085 6086 6087; do
  systemctl enable --now "station-proxy-\${port}.socket"
done
EOF

echo "Done! Reserve DHCP IPs for LXC $LXC_MEDIA_ID and LXC $LXC_STATIONS_ID in your router, and forward TCP 6081-6087, 8888-8890, and UDP 8189."
