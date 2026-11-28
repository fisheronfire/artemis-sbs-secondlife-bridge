#!/usr/bin/env bash
set -euo pipefail
ST="$1"
DIR="/opt/stations/$ST"
source "$DIR/station.env"

WINEPREFIX="$DIR/pfx" wineserver -k 2>/dev/null || true
rm -f "/tmp/.X${DISP_NUM}-lock" "/tmp/.X11-unix/X${DISP_NUM}"

Xvfb ":${DISP_NUM}" -screen 0 1024x768x24 -ac +extension GLX +render -noreset >/dev/null 2>&1 &
for _ in $(seq 1 30); do
  if xwininfo -root -display ":${DISP_NUM}" >/dev/null 2>&1; then break; fi
  sleep 0.2
done

export DISPLAY=":${DISP_NUM}"
export WINEARCH=win32
export WINEPREFIX="$DIR/pfx"
export WINEDLLOVERRIDES="d3dx9_43=n,b;d3dcompiler_43=n,b;mscoree=d;mshtml=d;winemenubuilder.exe=d;winedbg.exe=d"
export LP_NUM_THREADS=1
export WINEDEBUG=-all

# Strip Alt/Mod1 so Second Life Alt+Click camera zoom never leaves Alt stuck down in X11
xmodmap -e "clear mod1" -e "keycode 64 = NoSymbol" -e "keycode 108 = NoSymbol" 2>/dev/null || true
x11vnc -display ":${DISP_NUM}" -rfbport "$VNC_PORT" -localhost -forever -shared -noxdamage -clear_all -rfbauth /opt/stations/vnc.pass >/dev/null 2>&1 &
websockify --web=/usr/share/novnc "$WEB_PORT" "127.0.0.1:${VNC_PORT}" >/dev/null 2>&1 &

cd "$DIR"
exec wine Artemis.exe
