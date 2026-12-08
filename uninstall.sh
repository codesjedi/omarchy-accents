#!/bin/bash
# Stop and remove the omarchy-accentsd user service (and optionally udev rules).
set -euo pipefail

SERVICE_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/omarchy-accentsd.service"

systemctl --user disable --now omarchy-accentsd.service 2>/dev/null || true
rm -f "$SERVICE_FILE"
systemctl --user daemon-reload

if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin disable codesjedi.accents 2>/dev/null || true
fi

if [[ "${1:-}" == "--remove-udev" ]]; then
  if [[ -t 0 && -t 1 ]]; then
    sudo rm -f /etc/udev/rules.d/70-omarchy-accents.rules /etc/modules-load.d/omarchy-accents.conf
    sudo udevadm control --reload-rules
  else
    echo "Run interactively to remove /etc/udev/rules.d/70-omarchy-accents.rules with sudo." >&2
  fi
fi

echo "Stopped and removed omarchy-accentsd service."
echo "To also delete the plugin folder: omarchy plugin remove codesjedi.accents"
