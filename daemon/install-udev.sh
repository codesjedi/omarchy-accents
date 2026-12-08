#!/bin/bash
set -euo pipefail

install -d -m 0755 /etc/modules-load.d /etc/udev/rules.d

cat <<'EOF' >/etc/modules-load.d/omarchy-accents.conf
uinput
EOF

cat <<'EOF' >/etc/udev/rules.d/70-omarchy-accents.rules
# Allow the active desktop session user to read keyboards and emit virtual keys for codesjedi.accents
ACTION=="add|change", SUBSYSTEM=="misc", KERNEL=="uinput", TAG+="uaccess"
ACTION=="add|change", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_KEYBOARD}=="1", TAG+="uaccess"
EOF

chmod 0644 /etc/modules-load.d/omarchy-accents.conf /etc/udev/rules.d/70-omarchy-accents.rules

modprobe uinput || true
udevadm control --reload-rules
udevadm trigger --subsystem-match=misc --sysname-match=uinput
udevadm trigger --subsystem-match=input --property-match=ID_INPUT_KEYBOARD=1
udevadm settle
