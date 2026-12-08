-- Hyprland Lua press-and-hold detector for codesjedi.accents.
-- Loaded into Hyprland via `hyprctl eval` by Accents.qml; no /dev/input, uinput,
-- udev rules, or root privileges required. Reloading is idempotent and stop()
-- cleanly unbinds everything when the plugin is disabled or removed.

local prev = rawget(_G, "__codesjedi_accents")
if prev and type(prev.stop) == "function" then
  prev.stop()
end

local cfg = rawget(_G, "__codesjedi_accents_cfg") or {}

local EVENT_PREFIX = "codesjedi-accents>>"
local MIN_DELAY_MS = 120
local REPEAT_LEAD_MS = 55

local BLOCKING_MODS = {
  "Control_L", "Control_R",
  "Alt_L", "Alt_R",
  "Super_L", "Super_R",
  "Meta_L", "Meta_R",
  "ISO_Level3_Shift",
}

local M = {
  binds = {},
  subscriptions = {},
  paused = cfg.paused == true,
}
_G.__codesjedi_accents = M

local pending = nil
local last_pressed_keycode = nil

local function compute_delay()
  local repeat_delay = tonumber(hl.get_config("input.repeat_delay")) or 250
  local max_safe = math.max(MIN_DELAY_MS, repeat_delay - REPEAT_LEAD_MS)
  local wanted = tonumber(cfg.hold_ms) or 0
  if wanted > 0 then
    return math.max(MIN_DELAY_MS, math.min(max_safe, math.floor(wanted)))
  end
  return max_safe
end

local function any_mod_down(mods)
  for _, sym in ipairs(mods) do
    if hl.is_key_down(sym) then
      return true
    end
  end
  return false
end

local function shift_down()
  return hl.is_key_down("Shift_L") or hl.is_key_down("Shift_R")
end

local function caps_lock_on()
  for _, dev in ipairs(hl.get_devices() or {}) do
    if dev.main and dev.caps_lock ~= nil then
      return dev.caps_lock == true
    end
  end
  for _, dev in ipairs(hl.get_devices() or {}) do
    if dev.caps_lock == true then
      return true
    end
  end
  return false
end

local function window_excluded(win)
  if not win then
    return false
  end
  local cls = win.class or ""
  for _, pattern in ipairs(cfg.exclude_classes or {}) do
    local ok, matched = pcall(string.find, cls, pattern)
    if ok and matched then
      return true
    end
  end
  return false
end

local function cancel()
  pending = nil
  if M.timer then
    M.timer:set_enabled(false)
  end
end

local function fire()
  if M.timer then
    M.timer:set_enabled(false)
  end
  local hold = pending
  pending = nil
  if not hold or M.paused then
    return
  end
  if not hl.is_key_down(hold.bind_key) or any_mod_down(BLOCKING_MODS) then
    return
  end
  if window_excluded(hl.get_active_window()) then
    return
  end

  local payload = string.format('{"base":"%s"}', hold.base)
  hl.dispatch(hl.dsp.event(EVENT_PREFIX .. payload))
end

local function arm(bind_key, base_char)
  if M.paused or any_mod_down(BLOCKING_MODS) then
    cancel()
    return
  end
  pending = {
    bind_key = bind_key,
    base = base_char,
    keycode = last_pressed_keycode,
  }
  M.timer:set_timeout(compute_delay())
  M.timer:set_enabled(true)
end

local function on_key(keycode, _, state)
  if state == 1 then
    last_pressed_keycode = keycode
    if pending and pending.keycode ~= keycode then
      cancel()
    end
  elseif pending and pending.keycode == keycode then
    cancel()
  end
end

M.timer = hl.timer(fire, { timeout = 1000, type = "repeat" })
M.timer:set_enabled(false)

table.insert(M.subscriptions, hl.on("input.keyboard.key", on_key))
table.insert(M.subscriptions, hl.on("window.active", cancel))

-- Build a lookup of configured keys from cfg.keys (comma-separated single ASCII keys).
local configured = {}
for key in (cfg.keys or ""):gmatch("[^,]+") do
  configured[key] = true
end

-- Bind lowercase letters that have either lowercase or uppercase entries.
local bound_letters = {}
for k, _ in pairs(configured) do
  if #k == 1 and k:match("%a") then
    local lower = k:lower()
    if not bound_letters[lower] then
      bound_letters[lower] = true
      local upper = k:upper()
      table.insert(M.binds, hl.bind(lower, function()
        local is_upper = shift_down() ~= caps_lock_on()
        local chosen = is_upper and upper or lower
        if configured[chosen] then
          arm(lower, chosen)
        end
      end, {
        non_consuming = true,
        ignore_mods = true,
        description = "Accents hold: " .. lower,
      }))
    end
  end
end

-- Support shifted punctuation on US keyboards (! = Shift+1, ? = Shift+/).
if configured["!"] then
  table.insert(M.binds, hl.bind("1", function()
    if shift_down() then
      arm("1", "!")
    end
  end, {
    non_consuming = true,
    ignore_mods = true,
    description = "Accents hold: !",
  }))
end

if configured["?"] then
  table.insert(M.binds, hl.bind("slash", function()
    if shift_down() then
      arm("slash", "?")
    end
  end, {
    non_consuming = true,
    ignore_mods = true,
    description = "Accents hold: ?",
  }))
end

function M.set_paused(flag)
  M.paused = flag == true
  if M.paused then
    cancel()
  end
end

function M.stop()
  cancel()
  for _, bind in ipairs(M.binds) do
    pcall(function() bind:remove() end)
  end
  for _, sub in ipairs(M.subscriptions) do
    pcall(function() sub:remove() end)
  end
  M.binds = {}
  M.subscriptions = {}
  _G.__codesjedi_accents = nil
end
