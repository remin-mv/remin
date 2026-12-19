#!/bin/bash
# Remin agent installer for a Vast.ai host PC (Ubuntu / Debian).
#   First PC:        bash install.sh
#   Your other PCs:  bash install.sh --join '<pairing link from the first PC>'
#   Remove:          bash install.sh --uninstall
# What it changes on this PC (and nothing else):
#   /opt/remin/remin_agent.py            the agent
#   /etc/systemd/system/remin-agent.service   keeps it running after a reboot
#   /etc/sudoers.d/remin                 lets the agent run ONLY: nvidia-smi power limit, docker ps/stop/start of Vast containers
# The agent starts in WATCH-ONLY mode. No warranty - use at your own risk.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
USERNAME=$(id -un)
[ "$USERNAME" = root ] && { echo "Run this as your normal user, not as root (it asks for sudo when needed)."; exit 1; }

if [ "$1" = "--uninstall" ]; then
  sudo systemctl disable --now remin-agent 2>/dev/null || true
  sudo rm -f /etc/systemd/system/remin-agent.service /etc/sudoers.d/remin
  sudo rm -rf /opt/remin; sudo systemctl daemon-reload
  echo "Remin agent removed. Your settings are still in ~/.config/remin (delete that folder too if you want)."
  exit 0
fi
JOIN=""; [ "$1" = "--join" ] && JOIN="$2"

echo "== 1/6 checks"
command -v python3 >/dev/null || { echo "python3 is missing: sudo apt install python3"; exit 1; }
NVSMI=$(command -v nvidia-smi) || { echo "nvidia-smi not found - is the NVIDIA driver installed?"; exit 1; }
DOCKER=$(command -v docker) || { echo "docker not found - this does not look like a Vast host."; exit 1; }
[ -f "$HERE/remin_agent.py" ] || { echo "remin_agent.py must be next to this installer."; exit 1; }
python3 "$HERE/remin_agent.py" --once || true

echo; echo "== 2/6 install the agent (asks for your sudo password)"
sudo mkdir -p /opt/remin
sudo install -m 755 "$HERE/remin_agent.py" /opt/remin/remin_agent.py

echo "== 3/6 narrow permissions"
TMP=$(mktemp)
rules() {
cat <<S
# Remin agent: only these commands, nothing else.
$USERNAME ALL=(root) NOPASSWD: $NVSMI -i [0-9]* -pl [0-9]*
$USERNAME ALL=(root) NOPASSWD: $DOCKER ps *
$USERNAME ALL=(root) NOPASSWD: $DOCKER stop C.[0-9]*
$USERNAME ALL=(root) NOPASSWD: $DOCKER start C.[0-9]*
S
}
# The agent reads the container list every 15 s: keep that one read-only command out of the system log.
{ rules; echo "Cmnd_Alias REMIN_READ = $DOCKER ps *"; echo "Defaults!REMIN_READ !syslog, !pam_session"; } > "$TMP"
if ! sudo visudo -cf "$TMP" >/dev/null 2>&1; then rules > "$TMP"; fi
sudo visudo -cf "$TMP" >/dev/null || { echo "permission file did not validate - nothing installed"; rm -f "$TMP"; exit 1; }
sudo install -m 440 -o root -g root "$TMP" /etc/sudoers.d/remin; rm -f "$TMP"

echo "== 4/6 port"
sudo systemctl stop remin-agent 2>/dev/null || true      # a reinstall: free our own port first
PORT=""
for P in 8790 8795 8796 8797 8798; do
  if ! ss -ltn 2>/dev/null | grep -q ":$P "; then PORT=$P; break; fi
done
[ -n "$PORT" ] || { echo "no free port found (8790, 8795-8798)"; exit 1; }
[ "$PORT" = 8790 ] || echo "   8790 is in use on this PC - using $PORT"
python3 /opt/remin/remin_agent.py --port $PORT
[ -n "$JOIN" ] && python3 /opt/remin/remin_agent.py --join "$JOIN"

echo "== 5/6 start and keep running"
sudo tee /etc/systemd/system/remin-agent.service >/dev/null <<U
[Unit]
Description=Remin agent (watch-only until control is switched on in the app)
After=network-online.target docker.service
Wants=network-online.target

[Service]
User=$USERNAME
ExecStart=/usr/bin/env python3 /opt/remin/remin_agent.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
U
sudo systemctl daemon-reload
sudo systemctl enable --now remin-agent >/dev/null 2>&1
sleep 2; systemctl is-active --quiet remin-agent && echo "   running" || { echo "   NOT running - see: journalctl -u remin-agent -n 20"; exit 1; }

echo "== 6/6 optional extras"
command -v qrencode >/dev/null || { read -r -p "Install 'qrencode' to show the QR code here? [Y/n] " A; [ "$A" = n ] || sudo apt-get install -y -q qrencode >/dev/null 2>&1 || echo "   could not install qrencode - use the link instead"; }
if ! command -v tailscale >/dev/null; then
  echo "Tailscale lets the app reach this PC away from home (free, no router changes). Without it the app works on your home network only."
  read -r -p "Install Tailscale now? [y/N] " A
  if [ "$A" = y ]; then curl -fsSL https://tailscale.com/install.sh | sh && sudo tailscale up && sudo systemctl restart remin-agent; fi
fi

echo
if [ -n "$JOIN" ]; then
  echo "Done. This PC uses the same pairing code as your first PC: it appears in the app by itself within a minute (same home network)."
else
  python3 /opt/remin/remin_agent.py --pair
  echo; echo "More PCs? On each one run:  bash install.sh --join '<the link above>'"
fi
