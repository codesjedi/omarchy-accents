#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libevdev/libevdev-uinput.h>
#include <libevdev/libevdev.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#ifndef PLUGIN_ID
#define PLUGIN_ID "codesjedi.accents"
#endif

#define MAX_KBDS 16
#define MAX_ITEMS 9
#define MAX_CHAR_BYTES 32
#define MAX_ENTRIES 128

typedef struct {
    char base;
    int count;
    char items[MAX_ITEMS][MAX_CHAR_BYTES];
} AccentEntry;

typedef struct {
    int fd;
    char path[512];
    struct libevdev *dev;
} KbdDevice;

typedef enum {
    ST_IDLE = 0,
    ST_ARMED = 1,
    ST_POPUP = 2
} DaemonState;

static volatile sig_atomic_t g_running = 1;

static KbdDevice g_kbds[MAX_KBDS];
static int g_kbd_count = 0;
static struct libevdev_uinput *g_uinput = NULL;
static int g_inotify_fd = -1;
static int g_sock_fd = -1;
static char g_sock_path[108] = {0};
static char g_config_path[512] = {0};
static char g_insert_script[512] = {0};

static AccentEntry g_entries[MAX_ENTRIES];
static int g_entry_count = 0;
static int g_hold_ms = 300;
static int g_popup_timeout_ms = 6000;

static DaemonState g_state = ST_IDLE;
static bool g_paused = false;

static bool g_lshift = false, g_rshift = false;
static bool g_lctrl = false, g_rctrl = false;
static bool g_lalt = false, g_ralt = false;
static bool g_lmeta = false, g_rmeta = false;
static bool g_caps_on = false;
static bool g_shift_suppressed = false;
static uint8_t g_swallow_up[KEY_MAX + 1] = {0};

static unsigned int g_active_code = 0;
static const AccentEntry *g_active_entry = NULL;
static int g_popup_selected = 0;
static int64_t g_deadline_ms = 0;

static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
}

static void on_signal(int sig) {
    (void)sig;
    g_running = 0;
}

static bool shift_held(void) { return g_lshift || g_rshift; }
static bool non_shift_mod_held(void) {
    return g_lctrl || g_rctrl || g_lalt || g_ralt || g_lmeta || g_rmeta;
}

static void emit_ev(unsigned int type, unsigned int code, int value) {
    if (!g_uinput) return;
    libevdev_uinput_write_event(g_uinput, type, code, value);
}

static void emit_key_sync(unsigned int code, int value) {
    emit_ev(EV_KEY, code, value);
    emit_ev(EV_SYN, SYN_REPORT, 0);
}

static void spawn_detached(char *const argv[]) {
    pid_t pid = fork();
    if (pid == 0) {
        signal(SIGCHLD, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        execvp(argv[0], argv);
        _exit(127);
    }
}

static void json_escape(const char *src, char *dst, size_t dst_sz) {
    size_t j = 0;
    for (size_t i = 0; src[i] && j + 2 < dst_sz; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '"' || c == '\\') {
            if (j + 2 >= dst_sz) break;
            dst[j++] = '\\';
            dst[j++] = (char)c;
        } else if (c >= 0x20) {
            dst[j++] = (char)c;
        }
    }
    dst[j] = '\0';
}

static void shell_show_popup(const AccentEntry *entry, int selected) {
    char payload[1024];
    char base_str[2] = { entry->base, '\0' };
    char base_esc[8];
    json_escape(base_str, base_esc, sizeof(base_esc));

    int pos = snprintf(payload, sizeof(payload), "{\"base\":\"%s\",\"selected\":%d,\"items\":[",
                       base_esc, selected);
    for (int i = 0; i < entry->count && pos < (int)sizeof(payload) - 16; i++) {
        char item_esc[MAX_CHAR_BYTES * 2];
        json_escape(entry->items[i], item_esc, sizeof(item_esc));
        pos += snprintf(payload + pos, sizeof(payload) - (size_t)pos, "%s\"%s\"",
                        i > 0 ? "," : "", item_esc);
    }
    snprintf(payload + pos, sizeof(payload) - (size_t)pos, "]}");

    char *argv[] = { "omarchy-shell", "-q", PLUGIN_ID, "show", payload, NULL };
    spawn_detached(argv);
}

static void shell_select_popup(int selected) {
    char idx_buf[16];
    snprintf(idx_buf, sizeof(idx_buf), "%d", selected);
    char *argv[] = { "omarchy-shell", "-q", PLUGIN_ID, "select", idx_buf, NULL };
    spawn_detached(argv);
}

static void shell_close_popup(void) {
    char *argv[] = { "omarchy-shell", "-q", PLUGIN_ID, "close", NULL };
    spawn_detached(argv);
}

static void commit_accent_char(const char *utf8_char) {
    if (!utf8_char || !utf8_char[0]) return;

    // Release virtual Shift before BackSpace + paste so Shift doesn't alter paste shortcut.
    if (g_lshift) {
        emit_key_sync(KEY_LEFTSHIFT, 0);
        g_shift_suppressed = true;
    }
    if (g_rshift) {
        emit_key_sync(KEY_RIGHTSHIFT, 0);
        g_shift_suppressed = true;
    }

    emit_key_sync(KEY_BACKSPACE, 1);
    usleep(10000);
    emit_key_sync(KEY_BACKSPACE, 0);
    usleep(15000);

    char *argv[] = { g_insert_script, (char *)utf8_char, NULL };
    spawn_detached(argv);
}

static void close_popup_state(void) {
    if (g_state == ST_POPUP) {
        shell_close_popup();
    }
    g_state = ST_IDLE;
    g_active_code = 0;
    g_active_entry = NULL;
    g_popup_selected = 0;
    g_deadline_ms = 0;
}

static const AccentEntry *find_entry(char base) {
    for (int i = 0; i < g_entry_count; i++) {
        if (g_entries[i].base == base) return &g_entries[i];
    }
    return NULL;
}

static char keycode_to_us_char(unsigned int code, bool shift, bool caps) {
    bool upper = shift ^ caps;
    switch (code) {
        case KEY_A: return upper ? 'A' : 'a';
        case KEY_B: return upper ? 'B' : 'b';
        case KEY_C: return upper ? 'C' : 'c';
        case KEY_D: return upper ? 'D' : 'd';
        case KEY_E: return upper ? 'E' : 'e';
        case KEY_F: return upper ? 'F' : 'f';
        case KEY_G: return upper ? 'G' : 'g';
        case KEY_H: return upper ? 'H' : 'h';
        case KEY_I: return upper ? 'I' : 'i';
        case KEY_J: return upper ? 'J' : 'j';
        case KEY_K: return upper ? 'K' : 'k';
        case KEY_L: return upper ? 'L' : 'l';
        case KEY_M: return upper ? 'M' : 'm';
        case KEY_N: return upper ? 'N' : 'n';
        case KEY_O: return upper ? 'O' : 'o';
        case KEY_P: return upper ? 'P' : 'p';
        case KEY_Q: return upper ? 'Q' : 'q';
        case KEY_R: return upper ? 'R' : 'r';
        case KEY_S: return upper ? 'S' : 's';
        case KEY_T: return upper ? 'T' : 't';
        case KEY_U: return upper ? 'U' : 'u';
        case KEY_V: return upper ? 'V' : 'v';
        case KEY_W: return upper ? 'W' : 'w';
        case KEY_X: return upper ? 'X' : 'x';
        case KEY_Y: return upper ? 'Y' : 'y';
        case KEY_Z: return upper ? 'Z' : 'z';
        case KEY_1: return shift ? '!' : '1';
        case KEY_2: return shift ? '@' : '2';
        case KEY_3: return shift ? '#' : '3';
        case KEY_4: return shift ? '$' : '4';
        case KEY_5: return shift ? '%' : '5';
        case KEY_6: return shift ? '^' : '6';
        case KEY_7: return shift ? '&' : '7';
        case KEY_8: return shift ? '*' : '8';
        case KEY_9: return shift ? '(' : '9';
        case KEY_0: return shift ? ')' : '0';
        case KEY_SLASH: return shift ? '?' : '/';
        case KEY_APOSTROPHE: return shift ? '"' : '\'';
        case KEY_GRAVE: return shift ? '~' : '`';
        case KEY_MINUS: return shift ? '_' : '-';
        case KEY_EQUAL: return shift ? '+' : '=';
        case KEY_COMMA: return shift ? '<' : ',';
        case KEY_DOT: return shift ? '>' : '.';
        case KEY_SEMICOLON: return shift ? ':' : ';';
        default: return 0;
    }
}

static bool is_modifier_code(unsigned int code) {
    return code == KEY_LEFTSHIFT || code == KEY_RIGHTSHIFT ||
           code == KEY_LEFTCTRL || code == KEY_RIGHTCTRL ||
           code == KEY_LEFTALT || code == KEY_RIGHTALT ||
           code == KEY_LEFTMETA || code == KEY_RIGHTMETA;
}

static void update_modifier(unsigned int code, int value) {
    bool down = (value != 0);
    switch (code) {
        case KEY_LEFTSHIFT:
            g_lshift = down;
            if (!down && !g_rshift) g_shift_suppressed = false;
            break;
        case KEY_RIGHTSHIFT:
            g_rshift = down;
            if (!down && !g_lshift) g_shift_suppressed = false;
            break;
        case KEY_LEFTCTRL: g_lctrl = down; break;
        case KEY_RIGHTCTRL: g_rctrl = down; break;
        case KEY_LEFTALT: g_lalt = down; break;
        case KEY_RIGHTALT: g_ralt = down; break;
        case KEY_LEFTMETA: g_lmeta = down; break;
        case KEY_RIGHTMETA: g_rmeta = down; break;
        case KEY_CAPSLOCK:
            // Omarchy maps Shift+CapsLock to Compose without toggling CapsLock.
            if (value == 1 && !shift_held()) g_caps_on = !g_caps_on;
            break;
        default: break;
    }
}

static void maybe_restore_suppressed_shift(void) {
    if (!g_shift_suppressed) return;
    g_shift_suppressed = false;
    if (g_lshift) emit_key_sync(KEY_LEFTSHIFT, 1);
    if (g_rshift) emit_key_sync(KEY_RIGHTSHIFT, 1);
}

static void handle_key_event(unsigned int code, int value) {
    if (code > KEY_MAX) return;

    if (is_modifier_code(code)) {
        bool was_suppressed = g_shift_suppressed && (code == KEY_LEFTSHIFT || code == KEY_RIGHTSHIFT);
        update_modifier(code, value);
        if (was_suppressed && value == 0) {
            return;
        }
        emit_key_sync(code, value);
        return;
    }

    if (code == KEY_CAPSLOCK) {
        update_modifier(code, value);
        if (g_state == ST_ARMED && value == 1) {
            g_state = ST_IDLE;
            g_active_code = 0;
            g_active_entry = NULL;
        } else if (g_state == ST_POPUP && value == 1) {
            close_popup_state();
        }
        emit_key_sync(code, value);
        return;
    }

    if (g_paused) {
        if (g_state != ST_IDLE) close_popup_state();
        if (value == 0 && g_swallow_up[code]) {
            g_swallow_up[code] = 0;
            return;
        }
        emit_key_sync(code, value);
        return;
    }

    // Handle active POPUP state first.
    if (g_state == ST_POPUP && g_active_entry) {
        if (code == g_active_code && (value == 2 || value == 0)) {
            if (value == 0) g_swallow_up[code] = 0;
            return;
        }
        if (value == 0 && g_swallow_up[code]) {
            g_swallow_up[code] = 0;
            return;
        }
        if (value == 2 && g_swallow_up[code]) {
            return;
        }
        if (value == 1) {
            if (!non_shift_mod_held() && code >= KEY_1 && code <= KEY_9) {
                int idx = (int)(code - KEY_1);
                if (idx < g_active_entry->count) {
                    char chosen[MAX_CHAR_BYTES];
                    snprintf(chosen, sizeof(chosen), "%s", g_active_entry->items[idx]);
                    g_swallow_up[code] = 1;
                    close_popup_state();
                    commit_accent_char(chosen);
                    return;
                }
            }
            if (!non_shift_mod_held() && code == KEY_LEFT) {
                g_swallow_up[code] = 1;
                g_popup_selected = (g_popup_selected - 1 + g_active_entry->count) % g_active_entry->count;
                g_deadline_ms = now_ms() + g_popup_timeout_ms;
                shell_select_popup(g_popup_selected);
                return;
            }
            if (!non_shift_mod_held() && code == KEY_RIGHT) {
                g_swallow_up[code] = 1;
                g_popup_selected = (g_popup_selected + 1) % g_active_entry->count;
                g_deadline_ms = now_ms() + g_popup_timeout_ms;
                shell_select_popup(g_popup_selected);
                return;
            }
            if (!non_shift_mod_held() && (code == KEY_ENTER || code == KEY_KPENTER || code == KEY_SPACE)) {
                char chosen[MAX_CHAR_BYTES];
                snprintf(chosen, sizeof(chosen), "%s", g_active_entry->items[g_popup_selected]);
                g_swallow_up[code] = 1;
                close_popup_state();
                commit_accent_char(chosen);
                return;
            }
            if (!non_shift_mod_held() && code == KEY_ESC) {
                g_swallow_up[code] = 1;
                close_popup_state();
                return;
            }
            // Any other key (including desktop shortcuts) dismisses popup and falls through cleanly.
            close_popup_state();
        } else {
            emit_key_sync(code, value);
            return;
        }
    }

    // Handle ARMED state (waiting for holdMs).
    if (g_state == ST_ARMED) {
        if (code == g_active_code) {
            if (value == 2) return;
            if (value == 0) {
                g_swallow_up[code] = 0;
                g_state = ST_IDLE;
                g_active_code = 0;
                g_active_entry = NULL;
                g_deadline_ms = 0;
                return;
            }
        }
        if (value == 1) {
            g_state = ST_IDLE;
            g_active_code = 0;
            g_active_entry = NULL;
            g_deadline_ms = 0;
        }
    }

    // Swallow release/repeat of previously synthetic-released keys.
    if (g_swallow_up[code]) {
        if (value == 0) {
            g_swallow_up[code] = 0;
            return;
        }
        if (value == 2) {
            return;
        }
    }

    // IDLE handling for new key presses.
    if (value == 1) {
        maybe_restore_suppressed_shift();

        if (!non_shift_mod_held()) {
            char ch = keycode_to_us_char(code, shift_held(), g_caps_on);
            const AccentEntry *entry = ch ? find_entry(ch) : NULL;
            if (entry && entry->count > 0) {
                // Zero latency: emit base character immediately (DOWN + UP so Hyprland never repeats it).
                emit_key_sync(code, 1);
                emit_key_sync(code, 0);
                g_swallow_up[code] = 1;
                g_state = ST_ARMED;
                g_active_code = code;
                g_active_entry = entry;
                g_deadline_ms = now_ms() + g_hold_ms;
                return;
            }
        }
    }

    emit_key_sync(code, value);
}

// --- Minimal JSON config loader for accents.json ---
static const char *skip_ws(const char *p) {
    while (*p && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
    return p;
}

static bool parse_json_string(const char **pp, char *out, size_t out_sz) {
    const char *p = skip_ws(*pp);
    if (*p != '"') return false;
    p++;
    size_t j = 0;
    while (*p && *p != '"') {
        if (*p == '\\') {
            p++;
            if (!*p) return false;
            if (*p == 'u' && isxdigit((unsigned char)p[1]) && isxdigit((unsigned char)p[2]) &&
                isxdigit((unsigned char)p[3]) && isxdigit((unsigned char)p[4])) {
                char hex[5] = { p[1], p[2], p[3], p[4], 0 };
                unsigned int cp = (unsigned int)strtoul(hex, NULL, 16);
                p += 5;
                if (cp < 0x80 && j + 1 < out_sz) {
                    out[j++] = (char)cp;
                } else if (cp < 0x800 && j + 2 < out_sz) {
                    out[j++] = (char)(0xC0 | (cp >> 6));
                    out[j++] = (char)(0x80 | (cp & 0x3F));
                } else if (j + 3 < out_sz) {
                    out[j++] = (char)(0xE0 | (cp >> 12));
                    out[j++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                    out[j++] = (char)(0x80 | (cp & 0x3F));
                }
                continue;
            }
            char c = *p++;
            if (j + 1 < out_sz) out[j++] = c;
        } else {
            if (j + 1 < out_sz) out[j++] = *p;
            p++;
        }
    }
    if (*p != '"') return false;
    out[j] = '\0';
    *pp = p + 1;
    return true;
}

static void load_config(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "omarchy-accentsd: cannot open config %s: %s\n", path, strerror(errno));
        return;
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > 65536) {
        fclose(f);
        return;
    }
    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(f);
        return;
    }
    size_t rd = fread(buf, 1, (size_t)sz, f);
    buf[rd] = '\0';
    fclose(f);

    g_entry_count = 0;
    g_hold_ms = 300;
    g_popup_timeout_ms = 6000;

    const char *p = strstr(buf, "\"holdMs\"");
    if (p) {
        p = strchr(p, ':');
        if (p) {
            int v = atoi(p + 1);
            if (v >= 120 && v <= 1500) g_hold_ms = v;
        }
    }
    p = strstr(buf, "\"popupTimeoutMs\"");
    if (p) {
        p = strchr(p, ':');
        if (p) {
            int v = atoi(p + 1);
            if (v >= 1000 && v <= 30000) g_popup_timeout_ms = v;
        }
    }

    p = strstr(buf, "\"keys\"");
    if (p) {
        p = strchr(p, '{');
        if (p) {
            p++;
            while (*p) {
                p = skip_ws(p);
                if (*p == '}') break;
                if (*p == ',') { p++; continue; }
                char key_str[16];
                if (!parse_json_string(&p, key_str, sizeof(key_str))) break;
                p = skip_ws(p);
                if (*p != ':') break;
                p = skip_ws(p + 1);
                if (*p != '[') break;
                p++;

                AccentEntry entry;
                memset(&entry, 0, sizeof(entry));
                entry.base = key_str[0];

                while (*p) {
                    p = skip_ws(p);
                    if (*p == ']') { p++; break; }
                    if (*p == ',') { p++; continue; }
                    char val[MAX_CHAR_BYTES];
                    if (!parse_json_string(&p, val, sizeof(val))) break;
                    if (entry.count < MAX_ITEMS && val[0]) {
                        snprintf(entry.items[entry.count], MAX_CHAR_BYTES, "%s", val);
                        entry.count++;
                    }
                }
                if (entry.base && entry.count > 0 && g_entry_count < MAX_ENTRIES) {
                    g_entries[g_entry_count++] = entry;
                }
            }
        }
    }

    free(buf);
    fprintf(stderr, "omarchy-accentsd: loaded %d accent keys (holdMs=%d)\n", g_entry_count, g_hold_ms);
}

// --- Device management ---
static bool is_our_or_virtual_name(const char *name) {
    if (!name) return true;
    return strcasestr(name, "Omarchy Accents") != NULL ||
           strcasestr(name, "fcitx") != NULL ||
           strcasestr(name, "virtual") != NULL ||
           strcasestr(name, "wtype") != NULL;
}

static bool is_real_keyboard(struct libevdev *dev) {
    const char *name = libevdev_get_name(dev);
    if (is_our_or_virtual_name(name)) return false;
    if (!libevdev_has_event_type(dev, EV_KEY)) return false;
    return libevdev_has_event_code(dev, EV_KEY, KEY_A) &&
           libevdev_has_event_code(dev, EV_KEY, KEY_Z) &&
           libevdev_has_event_code(dev, EV_KEY, KEY_SPACE) &&
           libevdev_has_event_code(dev, EV_KEY, KEY_ENTER);
}

static bool has_kbd_path(const char *path) {
    for (int i = 0; i < g_kbd_count; i++) {
        if (strcmp(g_kbds[i].path, path) == 0) return true;
    }
    return false;
}

static bool any_key_down(struct libevdev *dev) {
    for (unsigned int code = KEY_ESC; code <= KEY_MICMUTE; code++) {
        if (libevdev_has_event_code(dev, EV_KEY, code) &&
            libevdev_get_event_value(dev, EV_KEY, code) > 0) {
            return true;
        }
    }
    return false;
}

static void add_keyboard(const char *path) {
    if (g_kbd_count >= MAX_KBDS || has_kbd_path(path)) return;

    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return;

    struct libevdev *dev = NULL;
    if (libevdev_new_from_fd(fd, &dev) < 0) {
        close(fd);
        return;
    }

    if (!is_real_keyboard(dev)) {
        libevdev_free(dev);
        close(fd);
        return;
    }

    for (int tries = 0; tries < 20 && any_key_down(dev); tries++) {
        usleep(50000);
        struct input_event ev;
        while (libevdev_next_event(dev, LIBEVDEV_READ_FLAG_NORMAL, &ev) == LIBEVDEV_READ_STATUS_SUCCESS) {}
    }

    if (libevdev_grab(dev, LIBEVDEV_GRAB) < 0) {
        fprintf(stderr, "omarchy-accentsd: failed to grab %s (%s): %s\n",
                path, libevdev_get_name(dev), strerror(errno));
        libevdev_free(dev);
        close(fd);
        return;
    }

    if (libevdev_has_event_code(dev, EV_LED, LED_CAPSL)) {
        g_caps_on = libevdev_get_event_value(dev, EV_LED, LED_CAPSL) > 0;
    }

    KbdDevice *slot = &g_kbds[g_kbd_count++];
    slot->fd = fd;
    slot->dev = dev;
    snprintf(slot->path, sizeof(slot->path), "%s", path);

    fprintf(stderr, "omarchy-accentsd: grabbed %s (%s)\n", path, libevdev_get_name(dev));
}

static void remove_keyboard(int idx) {
    if (idx < 0 || idx >= g_kbd_count) return;
    fprintf(stderr, "omarchy-accentsd: removed %s\n", g_kbds[idx].path);
    libevdev_grab(g_kbds[idx].dev, LIBEVDEV_UNGRAB);
    libevdev_free(g_kbds[idx].dev);
    close(g_kbds[idx].fd);
    for (int i = idx; i < g_kbd_count - 1; i++) {
        g_kbds[i] = g_kbds[i + 1];
    }
    g_kbd_count--;
}

static void scan_keyboards(void) {
    DIR *dir = opendir("/dev/input");
    if (!dir) return;
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (strncmp(ent->d_name, "event", 5) != 0) continue;
        char path[512];
        snprintf(path, sizeof(path), "/dev/input/%s", ent->d_name);
        add_keyboard(path);
    }
    closedir(dir);
}

static bool create_uinput_keyboard(void) {
    struct libevdev *vdev = libevdev_new();
    if (!vdev) return false;

    libevdev_set_name(vdev, "Omarchy Accents Virtual Keyboard");
    libevdev_enable_event_type(vdev, EV_KEY);
    libevdev_enable_event_type(vdev, EV_SYN);
    for (unsigned int code = 1; code < KEY_MAX; code++) {
        if (code >= BTN_MISC && code < KEY_OK) continue;
        libevdev_enable_event_code(vdev, EV_KEY, code, NULL);
    }

    int rc = libevdev_uinput_create_from_device(vdev, LIBEVDEV_UINPUT_OPEN_MANAGED, &g_uinput);
    libevdev_free(vdev);
    if (rc < 0) {
        fprintf(stderr, "omarchy-accentsd: cannot create uinput device: %s\n", strerror(-rc));
        return false;
    }
    return true;
}

// --- Control Unix socket ---
static void setup_control_socket(void) {
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    if (!runtime || !runtime[0]) runtime = "/tmp";
    snprintf(g_sock_path, sizeof(g_sock_path), "%s/omarchy-accentsd.sock", runtime);
    unlink(g_sock_path);

    g_sock_fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (g_sock_fd < 0) return;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", g_sock_path);

    if (bind(g_sock_fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 ||
        listen(g_sock_fd, 8) < 0) {
        close(g_sock_fd);
        g_sock_fd = -1;
        return;
    }
    chmod(g_sock_path, 0600);
}

static void handle_socket_client(void) {
    int cfd = accept4(g_sock_fd, NULL, NULL, SOCK_CLOEXEC);
    if (cfd < 0) return;

    char buf[256];
    ssize_t n = read(cfd, buf, sizeof(buf) - 1);
    if (n > 0) {
        buf[n] = '\0';
        while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) buf[--n] = '\0';

        char reply[128] = "ok\n";
        if (strncmp(buf, "commit ", 7) == 0) {
            int idx = atoi(buf + 7);
            if (g_state == ST_POPUP && g_active_entry && idx >= 0 && idx < g_active_entry->count) {
                char chosen[MAX_CHAR_BYTES];
                snprintf(chosen, sizeof(chosen), "%s", g_active_entry->items[idx]);
                close_popup_state();
                commit_accent_char(chosen);
            }
        } else if (strcmp(buf, "toggle") == 0) {
            g_paused = !g_paused;
            if (g_paused) close_popup_state();
            snprintf(reply, sizeof(reply), "%s\n", g_paused ? "paused" : "active");
        } else if (strcmp(buf, "pause") == 0) {
            g_paused = true;
            close_popup_state();
            snprintf(reply, sizeof(reply), "paused\n");
        } else if (strcmp(buf, "resume") == 0) {
            g_paused = false;
            snprintf(reply, sizeof(reply), "active\n");
        } else if (strcmp(buf, "reload") == 0) {
            close_popup_state();
            load_config(g_config_path);
            snprintf(reply, sizeof(reply), "reloaded %d keys\n", g_entry_count);
        } else if (strcmp(buf, "status") == 0) {
            snprintf(reply, sizeof(reply), "%s keyboards=%d keys=%d holdMs=%d\n",
                     g_paused ? "paused" : "active", g_kbd_count, g_entry_count, g_hold_ms);
        } else {
            snprintf(reply, sizeof(reply), "unknown command\n");
        }
        (void)write(cfd, reply, strlen(reply));
    }
    close(cfd);
}

static void handle_inotify(void) {
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    bool rescan = false;
    for (;;) {
        ssize_t len = read(g_inotify_fd, buf, sizeof(buf));
        if (len <= 0) break;
        const char *ptr = buf;
        while (ptr < buf + len) {
            const struct inotify_event *ev = (const struct inotify_event *)ptr;
            if (ev->len > 0 && strncmp(ev->name, "event", 5) == 0) rescan = true;
            ptr += sizeof(struct inotify_event) + ev->len;
        }
    }
    if (rescan) {
        usleep(100000);
        scan_keyboards();
    }
}

int main(int argc, char **argv) {
    char plugin_dir[384];
    const char *xdg = getenv("XDG_CONFIG_HOME");
    const char *home = getenv("HOME");
    if (xdg && xdg[0]) {
        snprintf(plugin_dir, sizeof(plugin_dir), "%s/omarchy/plugins/%s", xdg, PLUGIN_ID);
    } else if (home && home[0]) {
        snprintf(plugin_dir, sizeof(plugin_dir), "%s/.config/omarchy/plugins/%s", home, PLUGIN_ID);
    } else {
        fprintf(stderr, "omarchy-accentsd: neither XDG_CONFIG_HOME nor HOME is set\n");
        return 1;
    }

    if (argc >= 2) {
        snprintf(g_config_path, sizeof(g_config_path), "%s", argv[1]);
    } else {
        snprintf(g_config_path, sizeof(g_config_path), "%s/accents.json", plugin_dir);
    }
    if (argc >= 3) {
        snprintf(g_insert_script, sizeof(g_insert_script), "%s", argv[2]);
    } else {
        snprintf(g_insert_script, sizeof(g_insert_script), "%s/insert-accent.sh", plugin_dir);
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGHUP, on_signal);
    signal(SIGCHLD, SIG_IGN);

    load_config(g_config_path);

    if (!create_uinput_keyboard()) {
        return 1;
    }

    setup_control_socket();

    g_inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (g_inotify_fd >= 0) {
        inotify_add_watch(g_inotify_fd, "/dev/input", IN_CREATE | IN_ATTRIB | IN_MOVED_TO);
    }

    scan_keyboards();

    while (g_running) {
        struct pollfd fds[MAX_KBDS + 2];
        int nfds = 0;
        int sock_idx = -1, inotify_idx = -1;

        if (g_sock_fd >= 0) {
            sock_idx = nfds;
            fds[nfds].fd = g_sock_fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }
        if (g_inotify_fd >= 0) {
            inotify_idx = nfds;
            fds[nfds].fd = g_inotify_fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }
        int kbd_start = nfds;
        for (int i = 0; i < g_kbd_count; i++) {
            fds[nfds].fd = g_kbds[i].fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }

        int timeout = 1000;
        if (g_state == ST_ARMED || g_state == ST_POPUP) {
            int64_t rem = g_deadline_ms - now_ms();
            timeout = rem > 0 ? (int)rem : 0;
        }

        int ret = poll(fds, (nfds_t)nfds, timeout);
        if (ret < 0) {
            if (errno == EINTR) continue;
            break;
        }

        if (g_state == ST_ARMED && g_active_entry && now_ms() >= g_deadline_ms) {
            g_state = ST_POPUP;
            g_popup_selected = 0;
            g_deadline_ms = now_ms() + g_popup_timeout_ms;
            shell_show_popup(g_active_entry, g_popup_selected);
        } else if (g_state == ST_POPUP && now_ms() >= g_deadline_ms) {
            close_popup_state();
        }

        if (ret == 0) continue;

        if (sock_idx >= 0 && (fds[sock_idx].revents & POLLIN)) {
            handle_socket_client();
        }
        if (inotify_idx >= 0 && (fds[inotify_idx].revents & POLLIN)) {
            handle_inotify();
        }

        for (int i = g_kbd_count - 1; i >= 0; i--) {
            short re = fds[kbd_start + i].revents;
            if (re & (POLLERR | POLLHUP | POLLNVAL)) {
                remove_keyboard(i);
                continue;
            }
            if (!(re & POLLIN)) continue;

            struct input_event ev;
            for (;;) {
                int rc = libevdev_next_event(g_kbds[i].dev, LIBEVDEV_READ_FLAG_NORMAL, &ev);
                if (rc == LIBEVDEV_READ_STATUS_SUCCESS) {
                    if (ev.type == EV_KEY) {
                        handle_key_event(ev.code, ev.value);
                    }
                } else if (rc == LIBEVDEV_READ_STATUS_SYNC) {
                    while (libevdev_next_event(g_kbds[i].dev, LIBEVDEV_READ_FLAG_SYNC, &ev) == LIBEVDEV_READ_STATUS_SYNC) {
                        if (ev.type == EV_KEY) handle_key_event(ev.code, ev.value);
                    }
                } else if (rc == -EAGAIN) {
                    break;
                } else {
                    remove_keyboard(i);
                    break;
                }
            }
        }
    }

    close_popup_state();
    while (g_kbd_count > 0) remove_keyboard(g_kbd_count - 1);
    if (g_uinput) libevdev_uinput_destroy(g_uinput);
    if (g_inotify_fd >= 0) close(g_inotify_fd);
    if (g_sock_fd >= 0) {
        close(g_sock_fd);
        unlink(g_sock_path);
    }
    return 0;
}
