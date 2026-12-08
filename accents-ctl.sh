#!/bin/bash
# Control CLI for omarchy-accentsd (toggle | pause | resume | status | reload | commit <idx>)
set -euo pipefail

sock="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/omarchy-accentsd.sock"
if [[ ! -S "$sock" ]]; then
  echo "omarchy-accentsd is not running" >&2
  exit 1
fi

cmd="${*:-status}"
python3 - "$sock" "$cmd" <<'PY'
import socket, sys
sock_path, msg = sys.argv[1], sys.argv[2]
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
    s.settimeout(1.0)
    s.connect(sock_path)
    s.sendall((msg + "\n").encode("utf-8"))
    data = s.recv(4096).decode("utf-8", errors="replace").strip()
    if data:
        print(data)
PY
