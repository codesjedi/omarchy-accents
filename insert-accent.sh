#!/bin/bash
# Replace the previously typed base character (or insert without deleting when --keep-base is passed)
# using wl-copy --sensitive + Omarchy's o.universal_paste, restoring prior plain-text clipboard.
set -eu

keep_base=0
if [[ "${1:-}" == "--keep-base" ]]; then
  keep_base=1
  shift
fi

char="${1:-}"
[[ -n "$char" ]] || exit 0

runtime_dir="${XDG_RUNTIME_DIR:-}"
if [[ -n "$runtime_dir" && -d "$runtime_dir" ]]; then
  exec 9>"$runtime_dir/codesjedi-accents-insert.lock"
  flock -w 1 9 || true
fi

# Give Hyprland a moment to return keyboard focus to the app after the overlay closes.
sleep 0.035

# Delete the base letter that was typed when the hold started.
if (( ! keep_base )); then
  hyprctl dispatch 'hl.dsp.send_key_state({ key = "BackSpace", state = "down" })' 9>&- >/dev/null 2>&1 || true
  sleep 0.025
  hyprctl dispatch 'hl.dsp.send_key_state({ key = "BackSpace", state = "up" })' 9>&- >/dev/null 2>&1 || true
  sleep 0.025
fi

# Preserve existing plain-text clipboard (up to 256 KB) if no image payload is held.
prev_file=""
if [[ -n "$runtime_dir" && -d "$runtime_dir" ]]; then
  types=$(timeout 0.12 wl-paste --list-types 2>/dev/null || true)
  if [[ -n "$types" ]] && \
     grep -qxE 'text/plain(;charset=utf-8)?|UTF8_STRING' <<<"$types" && \
     ! grep -q '^image/' <<<"$types"; then
    tmp=$(mktemp "$runtime_dir/codesjedi-accents-clip.XXXXXX")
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
