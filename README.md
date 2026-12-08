# Omarchy Accents (`codesjedi.accents`)

macOS-style **press-and-hold accent picker** for [Omarchy](https://omarchy.org/) (Hyprland + Quickshell).

![Omarchy Accents preview](preview.png)

Hold a vowel or supported key on a US keyboard for `300ms` to open a native Omarchy-themed pill overlay and pick an accented character — with **zero typing latency** for normal typing and full support across browsers, Electron apps, terminals, GTK, Qt, and XWayland.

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

- **Hold** a configured key (~300ms) → opens the floating accent pill (without stealing window focus).
- **Select** by pressing `1`–`9`, moving with `←` / `→` + `Enter` / `Space`, or clicking a pill.
- **Cancel** with `Esc` or simply keep typing (your next key passes straight through).
- **Shortcuts safe:** holding `Ctrl`, `Alt`, or `Super` always bypasses the picker, and Omarchy's `Shift + Caps Lock` Compose key keeps working normally.

## Install

```bash
omarchy plugin add https://github.com/codesjedi/omarchy-accents.git --enable
~/.config/omarchy/plugins/codesjedi.accents/install.sh
```

`install.sh` will:
1. Compile the lightweight C `evdev`/`uinput` daemon (`daemon/omarchy-accentsd`, ~800 KB RAM, hotplug-aware for external keyboards).
2. Install `/etc/udev/rules.d/70-omarchy-accents.rules` using `TAG+="uaccess"` so it works immediately in your current session (no logout or reboot required).
3. Install and enable the `omarchy-accentsd.service` systemd user unit.

### Dependencies (already preinstalled on Omarchy)
`gcc`, `pkgconf`, `libevdev`, `wl-clipboard`, `wtype`

## Customize Characters or Hold Delay

Edit `~/.config/omarchy/plugins/codesjedi.accents/accents.json` and reload live:

```bash
~/.config/omarchy/plugins/codesjedi.accents/accents-ctl.sh reload
```

### Example: Full macOS-style Latin set
```json
{
  "holdMs": 300,
  "popupTimeoutMs": 6000,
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

## Pause / Resume (e.g. for Gaming)

```bash
~/.config/omarchy/plugins/codesjedi.accents/accents-ctl.sh toggle
~/.config/omarchy/plugins/codesjedi.accents/accents-ctl.sh status
```

## Uninstall

```bash
~/.config/omarchy/plugins/codesjedi.accents/uninstall.sh --remove-udev
omarchy plugin remove codesjedi.accents
```

## How It Works

1. `omarchy-accentsd` grabs physical keyboards via `libevdev` and forwards events through a `uinput` virtual keyboard.
2. When a configured key is pressed without `Ctrl`/`Alt`/`Super`, it emits the base character immediately (`DOWN` + `UP`, zero latency, no auto-repeat) and starts a `holdMs` timer.
3. If held past `holdMs`, it opens the `codesjedi.accents` Quickshell `OverlayWindow` via `omarchy-shell` IPC with `WlrKeyboardFocus.None` so the focused app never loses focus.
4. When a character is chosen, it emits `BackSpace` and inserts the UTF-8 character (including combining sequences like `g̃`) via `wl-copy --sensitive` + Omarchy's `o.universal_paste`, then restores your previous plain-text clipboard without polluting clipboard history.

## License

MIT
