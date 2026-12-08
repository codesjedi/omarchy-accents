import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var shell: null
  property var manifest: null

  property bool opened: false
  property bool paused: false
  property string baseKey: ""
  property var items: []
  property int selectedIndex: 0
  property int hoveredIndex: -1

  property int holdMs: 220
  property int popupTimeoutMs: 6000
  property var excludeClasses: []
  property var keyMap: ({})
  property bool configLoaded: false

  readonly property string pluginDir: {
    var url = String(Qt.resolvedUrl("."))
    return url.indexOf("file://") === 0 ? url.slice(7) : url
  }
  readonly property int padX: Style.space(12)
  readonly property int padY: Style.space(10)
  readonly property int pillGap: Style.space(6)
  readonly property int pillWidth: Style.space(46)
  readonly property int pillHeight: Style.space(56)

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function luaString(str) {
    return JSON.stringify(String(str || ""))
  }

  function luaStringArray(arr) {
    if (!Array.isArray(arr) || arr.length === 0) return "{}"
    var parts = []
    for (var i = 0; i < arr.length; i++) {
      parts.push(luaString(arr[i]))
    }
    return "{" + parts.join(",") + "}"
  }

  function installHyprBridge() {
    if (!root.configLoaded) return
    var keyNames = Object.keys(root.keyMap || {})
    var snippet =
      "_G.__codesjedi_accents_cfg = {" +
      " hold_ms = " + Math.max(120, Math.floor(root.holdMs)) + "," +
      " paused = " + (root.paused ? "true" : "false") + "," +
      " keys = " + luaString(keyNames.join(",")) + "," +
      " exclude_classes = " + luaStringArray(root.excludeClasses) +
      " }; dofile(" + luaString(root.pluginDir + "hypr/accents.lua") + ")"
    Quickshell.execDetached(["hyprctl", "eval", snippet])
  }

  function teardownHyprBridge() {
    Quickshell.execDetached([
      "hyprctl", "eval",
      "if _G.__codesjedi_accents and _G.__codesjedi_accents.stop then _G.__codesjedi_accents.stop() end"
    ])
  }

  function parseConfig(raw) {
    try {
      var parsed = JSON.parse(raw || "{}")
      var nextMap = {}
      if (parsed.keys && typeof parsed.keys === "object") {
        var keys = Object.keys(parsed.keys)
        for (var i = 0; i < keys.length; i++) {
          var k = keys[i]
          var vals = parsed.keys[k]
          if (k.length === 1 && Array.isArray(vals) && vals.length > 0) {
            var clean = []
            for (var j = 0; j < vals.length && j < 9; j++) {
              clean.push(String(vals[j]))
            }
            nextMap[k] = clean
          }
        }
      }
      root.keyMap = nextMap
      if (typeof parsed.holdMs === "number" && parsed.holdMs >= 120 && parsed.holdMs <= 1500) {
        root.holdMs = Math.floor(parsed.holdMs)
      }
      if (typeof parsed.popupTimeoutMs === "number" && parsed.popupTimeoutMs >= 1000 && parsed.popupTimeoutMs <= 30000) {
        root.popupTimeoutMs = Math.floor(parsed.popupTimeoutMs)
      }
      root.excludeClasses = Array.isArray(parsed.excludeClasses) ? parsed.excludeClasses.map(String) : []
      root.configLoaded = true
      root.installHyprBridge()
    } catch (e) {
      console.warn("codesjedi.accents: failed to parse accents.json:", e)
    }
  }

  function showForBase(base) {
    var list = root.keyMap[base]
    if (!Array.isArray(list) || list.length === 0) return
    root.baseKey = base
    root.items = list
    root.selectedIndex = 0
    root.hoveredIndex = -1
    root.opened = true
    timeoutTimer.restart()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function showPayload(payloadJson) {
    try {
      var parsed = JSON.parse(payloadJson || "{}")
      var list = Array.isArray(parsed.items) ? parsed.items : []
      if (list.length === 0 && parsed.base) {
        showForBase(String(parsed.base))
        return
      }
      if (list.length === 0) {
        close()
        return
      }
      var clean = []
      for (var i = 0; i < list.length && i < 9; i++) {
        clean.push(String(list[i]))
      }
      var idx = typeof parsed.selected === "number" ? Math.floor(parsed.selected) : 0
      if (idx < 0 || idx >= clean.length) idx = 0

      root.baseKey = parsed.base ? String(parsed.base).slice(0, 4) : ""
      root.items = clean
      root.selectedIndex = idx
      root.hoveredIndex = -1
      root.opened = true
      timeoutTimer.restart()
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    } catch (e) {
      close()
    }
  }

  function open(payloadJson) {
    showPayload(payloadJson)
  }

  function setSelected(indexStr) {
    if (!root.opened || root.items.length === 0) return
    var idx = parseInt(indexStr, 10)
    if (isNaN(idx)) return
    if (idx < 0) idx = 0
    if (idx >= root.items.length) idx = root.items.length - 1
    root.selectedIndex = idx
    timeoutTimer.restart()
  }

  function moveSelection(delta) {
    if (!root.opened || root.items.length === 0) return
    var n = root.items.length
    root.selectedIndex = (root.selectedIndex + delta + n) % n
    root.hoveredIndex = -1
    timeoutTimer.restart()
  }

  function close() {
    root.opened = false
    root.hoveredIndex = -1
    timeoutTimer.stop()
  }

  function commitIndex(index) {
    if (index < 0 || index >= root.items.length) return
    var chosen = root.items[index]
    root.close()
    Quickshell.execDetached([root.pluginDir + "insert-accent.sh", chosen])
  }

  function setPaused(nextPaused) {
    root.paused = !!nextPaused
    if (root.paused) root.close()
    Quickshell.execDetached([
      "hyprctl", "eval",
      "if _G.__codesjedi_accents and _G.__codesjedi_accents.set_paused then _G.__codesjedi_accents.set_paused(" + (root.paused ? "true" : "false") + ") end"
    ])
  }

  Component.onDestruction: root.teardownHyprBridge()

  FileView {
    id: configView
    path: root.pluginDir + "accents.json"
    watchChanges: true
    onLoaded: root.parseConfig(text())
    onFileChanged: reload()
  }

  Timer {
    id: timeoutTimer
    interval: root.popupTimeoutMs
    onTriggered: root.close()
  }

  Timer {
    id: reloadBridgeTimer
    interval: 250
    onTriggered: root.installHyprBridge()
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!event) return
      var name = String(event.name || "")
      if (name === "configreloaded") {
        reloadBridgeTimer.restart()
        return
      }
      if (name === "custom" && !root.paused) {
        var raw = String(event.data || "")
        var prefix = "codesjedi-accents>>"
        if (raw.indexOf(prefix) === 0) {
          try {
            var payload = JSON.parse(raw.slice(prefix.length))
            if (payload.base) {
              root.showForBase(String(payload.base))
            }
          } catch (e) {}
        }
      }
    }
  }

  ShellIpc {
    target: "codesjedi.accents"
    function show(payloadJson: string): string {
      root.showPayload(payloadJson)
      return "ok"
    }
    function select(indexStr: string): string {
      root.setSelected(indexStr)
      return "ok"
    }
    function close(): string {
      root.close()
      return "ok"
    }
    function toggle(): string {
      root.setPaused(!root.paused)
      return root.paused ? "paused" : "active"
    }
    function pause(): string {
      root.setPaused(true)
      return "paused"
    }
    function resume(): string {
      root.setPaused(false)
      return "active"
    }
    function reload(): string {
      configView.reload()
      return "ok"
    }
    function status(): string {
      return (root.paused ? "paused" : "active") + " keys=" + Object.keys(root.keyMap || {}).length + " holdMs=" + root.holdMs
    }
    function state(): string {
      return root.opened ? "open" : "closed"
    }
    function ping(): string {
      return "ok"
    }
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    shownKeyboardFocus: WlrKeyboardFocus.Exclusive
    WlrLayershell.namespace: "codesjedi-accents"

    MouseArea {
      anchors.fill: parent
      onClicked: root.close()
    }

    Item {
      id: keyCatcher
      focus: true

      Keys.onPressed: function(event) {
        if (!root.opened) return

        // Ignore auto-repeat while the user is still holding the trigger key.
        if (event.isAutoRepeat) {
          event.accepted = true
          return
        }

        // Ignore standalone modifier keys.
        if (event.key === Qt.Key_Shift || event.key === Qt.Key_Control ||
            event.key === Qt.Key_Alt || event.key === Qt.Key_Meta ||
            event.key === Qt.Key_CapsLock || event.key === Qt.Key_AltGr) {
          event.accepted = true
          return
        }

        var nonShiftMod = (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) !== 0
        if (nonShiftMod) {
          root.close()
          return
        }

        // Physical number row (XKB keycodes 10..18 = keys 1..9, even with Shift held).
        var numIdx = -1
        if (event.nativeScanCode >= 10 && event.nativeScanCode <= 18) {
          numIdx = event.nativeScanCode - 10
        } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
          numIdx = event.key - Qt.Key_1
        }
        if (numIdx >= 0 && numIdx < root.items.length) {
          event.accepted = true
          root.commitIndex(numIdx)
          return
        }

        if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab) {
          event.accepted = true
          root.moveSelection(-1)
          return
        }
        if (event.key === Qt.Key_Right || event.key === Qt.Key_Tab) {
          event.accepted = true
          root.moveSelection(1)
          return
        }
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
          event.accepted = true
          root.commitIndex(root.selectedIndex)
          return
        }
        if (event.key === Qt.Key_Escape) {
          event.accepted = true
          root.close()
          return
        }
        if (event.key === Qt.Key_Backspace) {
          event.accepted = true
          root.close()
          Quickshell.execDetached([
            "bash", "-c",
            "sleep 0.035 && hyprctl dispatch 'hl.dsp.send_key_state({ key = \"BackSpace\", state = \"down\" })' >/dev/null 2>&1 && sleep 0.025 && hyprctl dispatch 'hl.dsp.send_key_state({ key = \"BackSpace\", state = \"up\" })' >/dev/null 2>&1"
          ])
          return
        }

        // Any other printable key dismisses the popup and forwards that character.
        event.accepted = true
        var typed = String(event.text || "")
        root.close()
        if (typed.length > 0 && typed.charCodeAt(0) >= 32) {
          Quickshell.execDetached([root.pluginDir + "insert-accent.sh", "--keep-base", typed])
        }
      }
    }

    BorderSurface {
      id: card
      width: card.borderLeft + root.padX * 2 + pillRow.implicitWidth + card.borderRight
      height: card.borderTop + root.padY * 2 + pillRow.implicitHeight + card.borderBottom
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(67)
      color: Util.alpha(Commons.Color.background, 0.97)
      borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))
      radius: Style.cornerRadius

      opacity: root.opened ? 1 : 0
      scale: root.opened ? 1 : 0.96

      Behavior on opacity {
        NumberAnimation {
          duration: Style.duration(root.opened ? 140 : 100)
          easing.type: Easing.OutCubic
        }
      }
      Behavior on scale {
        NumberAnimation {
          duration: Style.duration(root.opened ? 140 : 100)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      Row {
        id: pillRow
        anchors.centerIn: parent
        spacing: root.pillGap

        Repeater {
          model: root.items

          delegate: Rectangle {
            id: pill
            required property int index
            required property string modelData

            readonly property bool active: index === root.selectedIndex || index === root.hoveredIndex

            width: root.pillWidth
            height: root.pillHeight
            radius: Math.max(Style.space(4), Style.cornerRadius - Style.space(2))
            color: active
              ? Commons.Color.accent
              : Util.alpha(Commons.Color.popups.text, 0.08)
            border.width: active ? 0 : 1
            border.color: Util.alpha(Commons.Color.popups.border, 0.35)

            Column {
              anchors.centerIn: parent
              spacing: Style.space(2)

              Text {
                anchors.horizontalCenter: parent.horizontalCenter
                textFormat: Text.PlainText
                text: pill.modelData
                font.family: Style.font.family
                font.pixelSize: Style.font.display
                font.bold: true
                color: pill.active
                  ? Commons.Color.background
                  : Commons.Color.popups.text
              }

              Text {
                anchors.horizontalCenter: parent.horizontalCenter
                textFormat: Text.PlainText
                text: Commons.I18n.formatNumber(pill.index + 1)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: pill.active
                color: pill.active
                  ? Util.alpha(Commons.Color.background, 0.85)
                  : Util.alpha(Commons.Color.popups.text, 0.55)
              }
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onEntered: root.hoveredIndex = pill.index
              onExited: if (root.hoveredIndex === pill.index) root.hoveredIndex = -1
              onClicked: root.commitIndex(pill.index)
            }
          }
        }
      }
    }
  }
}
