import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var shell: null
  property var manifest: null

  property bool opened: false
  property string baseKey: ""
  property var items: []
  property int selectedIndex: 0
  property int hoveredIndex: -1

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

  function showPayload(payloadJson) {
    try {
      var parsed = JSON.parse(payloadJson || "{}")
      var list = Array.isArray(parsed.items) ? parsed.items : []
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
  }

  function close() {
    root.opened = false
    root.hoveredIndex = -1
  }

  function commitByClick(index) {
    if (index < 0 || index >= root.items.length) return
    root.close()
    Quickshell.execDetached([root.pluginDir + "accents-ctl.sh", "commit", String(index)])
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
    shownKeyboardFocus: WlrKeyboardFocus.None
    WlrLayershell.namespace: "codesjedi-accents"
    mask: Region { item: root.opened ? card : null }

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
              onClicked: root.commitByClick(pill.index)
            }
          }
        }
      }
    }
  }
}
