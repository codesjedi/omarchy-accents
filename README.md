# Omarchy Accents (`codesjedi.accents`)

macOS-style **press-and-hold accent picker** for [Omarchy](https://omarchy.org/) (Hyprland + Quickshell).

![Omarchy Accents preview](preview.png)

Hold a vowel or supported key on a US keyboard to open a native Omarchy-themed pill overlay and pick an accented character — with **zero typing latency**, **zero root privileges**, **no udev rules or daemons**, and full support across browsers, Electron apps, terminals, GTK, Qt, and XWayland.

Ships with **Spanish & Guaraní** characters by default (`á ã é ẽ í ĩ ó õ ú ũ ü ý ỹ ñ g̃ ¿ ¡`) and is fully customizable for any language via `accents.json`.

## Default Characters (Spanish & Guaraní)

Works with **Shift** and **Caps Lock** for uppercase too:

| Hold key | Options |
|---|---|
| `a` / `A` | `1` **á** · `2` **ã** (`Á`, `Ã`) |
| `e` / `E` | `1` **é** · `2` **ẽ** (`É`, `Ẽ`) |
| `i` / `I` | `1` **í** · `2` **ĩ** (`Í`, `Ĩ`) |
| `o` / `O` | `1` **ó** · `2` **õ** (`Ó`, `Õ`) |
| `u` / `U` | `1` **ú** · `2` **ũ** · `3` **ü** (`Ú`, `Ũ`, `Ü`) |
| `y` / `Y` | `1` **ý** · `2` **ỹ** (`Ý`, `Ỹ`) |
| `n` / `N` | `1` **ñ** (`Ñ`) |
| `g` / `G` | `1` **g̃** (`G̃`) |
| `!` (`Shift+1`) | `1` **¡** |
| `?` (`Shift+/`) | `1` **¿** |

## Usage

- **Hold** a configured key → opens the floating accent pill right before key auto-repeat starts.
- **Select** by pressing `1`–`9` (works even while `Shift` is still held), moving with `←` / `→` / `Tab` + `Enter` / `Space`, or clicking a pill.
- **Cancel** with `Esc`, clicking outside, or just keep typing (your next character is forwarded cleanly).
- **Shortcuts safe:** holding `Ctrl`, `Alt`, `Super`, or `AltGr` never triggers the picker, and Omarchy's `Shift + Caps Lock` Compose key keeps working normally.

## Install

```bash
omarchy plugin add https://github.com/codesjedi/omarchy-accents.git --enable
```

Active immediately on enable — no restart, no logout, no root privileges, and no edits to your Hyprland config files.

### External dependencies (preinstalled on Omarchy)
- `wl-clipboard` (`wl-copy`, `wl-paste`)
- `wtype` (fallback paste helper)
- Hyprland Lua (`hyprctl`) & `omarchy-shell` (Quickshell)

## Customize Characters, Timing, or Excluded Apps

Edit `~/.config/omarchy/plugins/codesjedi.accents/accents.json` (changes auto-reload live, or run `omarchy-shell codesjedi.accents reload`):

- `holdMs`: hold delay in ms (automatically capped slightly below Hyprland's `input.repeat_delay` so auto-repeat never leaks into the app; raise `repeat_delay` in `~/.config/hypr/input.lua` if you want a longer hold).
- `excludeClasses`: array of Lua window-class patterns where the picker should never trigger (e.g. games or VMs).
- `keys`: map of single ASCII keys (including uppercase and `!` / `?`) to up to 9 UTF-8 strings (combining sequences like `g̃` are fully supported).

### Example: Full macOS-style Latin set
```json
{
  "holdMs": 220,
  "popupTimeoutMs": 6000,
  "excludeClasses": [],
  "keys": {
    "a": ["á", "à", "â", "ä", "ã", "å"],
    "A": ["Á", "À", "Â", "Ä", "Ã", "Å"],
    "e": ["é", "è", "ê", "ë"],
    "E": ["É", "È", "Ê", "Ë"],
    "i": ["í", "ì", "î", "ï"],
    "I": ["Í", "Ì", "Î", "Ï"],
    "o": ["ó", "ò", "ô", "ö", "õ"],
    "O": ["Ó", "Ò", "Ô", "Ö", "Õ"],
    "u": ["ú", "ü", "ù", "û"],
    "U": ["Ú", "Ü", "Ù", "Û"],
    "n": ["ñ"],
    "N": ["Ñ"],
    "c": ["ç"],
    "C": ["Ç"],
    "!": ["¡"],
    "?": ["¿"]
  }
}
```

## Pause / Resume

```bash
omarchy-shell codesjedi.accents toggle
omarchy-shell codesjedi.accents status
```

## Uninstall

```bash
omarchy plugin remove codesjedi.accents
```

Disabling or removing the plugin automatically unbinds all dynamic Hyprland listeners and leaves your configuration untouched.

## How It Works

1. On startup (and after any Hyprland config reload), `Accents.qml` loads `hypr/accents.lua` into Hyprland via `hyprctl eval`.
2. `hypr/accents.lua` registers non-consuming key listeners (`non_consuming = true`) for configured keys and tracks presses/releases via `hl.on("input.keyboard.key", ...)`. Normal typing passes through untouched with 0ms latency.
3. If a configured key is held without `Ctrl`/`Alt`/`Super`/`AltGr` until the hold timer fires, Hyprland emits a `codesjedi-accents>>` event.
4. `Accents.qml` opens a themed `OverlayWindow`, lets you pick a variant, closes, sends `BackSpace`, and inserts the chosen UTF-8 character via `wl-copy --sensitive` + Omarchy's `o.universal_paste` while preserving your prior plain-text clipboard and keeping clipboard history clean.

## License

MIT
