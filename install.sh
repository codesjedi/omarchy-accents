#!/bin/bash
# Build omarchy-accentsd, configure udev input permissions, and enable the user service.
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAEMON_SRC="$PLUGIN_DIR/daemon/omarchy-accentsd.c"
DAEMON_BIN="$PLUGIN_DIR/daemon/omarchy-accentsd"
UDEV_SCRIPT="$PLUGIN_DIR/daemon/install-udev.sh"
UDEV_RULE="/etc/udev/rules.d/70-omarchy-accents.rules"
SERVICE_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SERVICE_FILE="$SERVICE_DIR/omarchy-accentsd.service"
PLUGIN_ID="codesjedi.accents"

for tool in gcc pkg-config wl-copy wl-paste; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Missing required tool: $tool" >&2
    echo "Install dependencies on Arch/Omarchy: sudo pacman -S --needed gcc pkgconf libevdev wl-clipboard wtype" >&2
    exit 1
  fi
done

if ! pkg-config --exists libevdev; then
  echo "Missing libevdev headers. Install with: sudo pacman -S --needed libevdev" >&2
  exit 1
fi

chmod +x "$PLUGIN_DIR/insert-accent.sh" "$PLUGIN_DIR/accents-ctl.sh" "$UDEV_SCRIPT"

echo "Building omarchy-accentsd..."
# shellcheck disable=SC2046
gcc -O2 -Wall -Wextra -Werror \
  -DPLUGIN_ID="\"$PLUGIN_ID\"" \
  "$DAEMON_SRC" \
  $(pkg-config --cflags --libs libevdev) \
  -o "$DAEMON_BIN.new"
mv "$DAEMON_BIN.new" "$DAEMON_BIN"

if [[ ! -f "$UDEV_RULE" ]] || [[ "${1:-}" == "--force-udev" ]]; then
  echo "Installing udev rule for keyboard and uinput access..."
  if [[ -t 0 && -t 1 ]]; then
    sudo "$UDEV_SCRIPT"
  else
    cmd=("$UDEV_SCRIPT")
    omarchy-shell -q omarchy.polkit expect "${cmd[*]}" "Grant keyboard and uinput access for Omarchy Accents" || true
    pkexec "${cmd[@]}"
  fi
fi

echo "Installing systemd user service..."
mkdir -p "$SERVICE_DIR"
cat <<EOF >"$SERVICE_FILE"
[Unit]
Description=Omarchy Accents press-and-hold daemon
After=graphical-session.target
PartOf=graphical-session.target
ConditionEnvironment=WAYLAND_DISPLAY
ConditionPathExists=$DAEMON_BIN

[Service]
Type=simple
ExecStart=$DAEMON_BIN
Restart=on-failure
RestartSec=2

[Install]
WantedBy=graphical-session.target
EOF

systemctl --user daemon-reload
systemctl --user enable omarchy-accentsd.service >/dev/null
systemctl --user restart omarchy-accentsd.service

if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin enable "$PLUGIN_ID" >/dev/null 2>&1 || true
fi

sleep 0.3
echo "Done! Status: $("$PLUGIN_DIR/accents-ctl.sh" status 2>/dev/null || echo 'starting...')"
