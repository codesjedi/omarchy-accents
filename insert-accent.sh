#!/bin/bash
# Insert an accented character into the currently focused Wayland/XWayland window
# without polluting Omarchy's clipboard history, and restore prior plain-text clipboard.
set -eu

char="${1:-}"
[[ -n "$char" ]] || exit 0

lock_file="${XDG_RUNTIME_DIR:-/tmp}/omarchy-accents-insert.lock"
exec 9>"$lock_file"
flock -w 1 9 || true

# Preserve existing plain-text clipboard (up to 256 KB) if no image payload is held.
prev_file=""
types=$(timeout 0.12 wl-paste --list-types 2>/dev/null || true)
if [[ -n "$types" ]] && \
   grep -qxE 'text/plain(;charset=utf-8)?|UTF8_STRING' <<<"$types" && \
   ! grep -q '^image/' <<<"$types"; then
  tmp=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/omarchy-accents-clip.XXXXXX")
  if timeout 0.12 wl-paste --no-newline --type 'text/plain;charset=utf-8' >"$tmp" 2>/dev/null || \
     timeout 0.12 wl-paste --no-newline --type 'text/plain' >"$tmp" 2>/dev/null; then
    size=$(stat -c%s "$tmp" 2>/dev/null || echo 0)
    if (( size > 0 && size <= 262144 )); then
      prev_file="$tmp"
    else
      rm -f "$tmp"
    fi
  else
    rm -f "$tmp"
  fi
fi

cleanup() {
  [[ -n "$prev_file" ]] && rm -f "$prev_file"
}
trap cleanup EXIT

# Close lock fd (9>&-) before wl-copy forks its background clipboard server.
# --sensitive sets x-kde-passwordManagerHint so Omarchy clipboard history ignores it.
printf '%s' "$char" | wl-copy --sensitive 9>&- >/dev/null 2>&1

# Give Chromium/Electron a moment to receive the Wayland selection offer event.
sleep 0.04

# Paste using Omarchy's universal paste (Ctrl+Shift+V in terminals, Ctrl+V everywhere else).
if ! hyprctl dispatch 'o.universal_paste' 9>&- >/dev/null 2>&1; then
  wtype -M shift -k Insert -m shift 9>&- 2>/dev/null || true
fi

# Wait for the target app to finish reading the clipboard before restoring previous text.
sleep 0.18

if [[ -n "$prev_file" ]]; then
  wl-copy --sensitive <"$prev_file" 9>&- >/dev/null 2>&1 || true
else
  wl-copy --clear 9>&- >/dev/null 2>&1 || true
fi
