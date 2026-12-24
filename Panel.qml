import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Docker containers for the bar, grouped by Compose project. It runs `docker ps` to list
// them and only acts when asked: start, stop, unpause, restart, logs. Nothing is ever removed.
//
//   bar icon     : left click opens the list, right click refreshes
//   switch       : start / stop a container or a whole project (Enter or Space)
//   project row  : click or Left / Right folds it
//   row icons    : logs (o), restart (t), copy address (c)
Panel {
  id: root
  moduleName: "io.github.andriar.conduit-docker"
  ipcTarget: "io.github.andriar.conduit-docker"

  readonly property int refreshSec: Math.max(3, Number(setting("refreshIntervalSec", 10)) || 10)
  property bool loaded: false
  property bool available: false
  property var info: Model.parse("")
  property var items: []
  property var memo: Model.memory()
  property string busyKey: ""
  property string busyVerb: ""
  property string armed: ""
  property string errorText: ""
  property string noteText: ""
  property int cursor: -1
  property string failure: ""
  // A refresh the person asked for turns the button; background polls turn nothing.
  property bool asked: false
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property string confirmStop: String(setting("confirmStop", "prod"))

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  // Words are set in a sans; ports and measurements keep the bar's monospace.
  readonly property string fontFamily: "Adwaita Sans"
  readonly property string monoFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string i18nDir: String(Qt.resolvedUrl("i18n")).replace(/^qs:\/\//, "")
  Commons.Translations { id: strings; directory: root.i18nDir }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: {
    if (!opened) return
    cursor = -1; armed = ""; errorText = ""; noteText = ""
    memo = Model.memory()
    relayout()
    refresh()
  }

  function refresh() { if (!ps.running) ps.running = true }
  function refreshNow() { asked = true; refresh() }
  function count(key, n) { return strings.tn(key, n).arg(Commons.I18n.formatNumber(n)) }
  function relayout() { items = Model.layout(info.rows, memo) }
  function keyOf(item) { return item.type === "row" ? item.id : item.key }
  // Everything in a project is busy while the project is.
  function isBusy(item) {
    return busyKey !== "" && (busyKey === keyOf(item) || busyKey === "p:" + item.project)
  }

  function run(item, verb) {
    if (!item || item.bucket || item.type === "section" || action.running) return
    var want = verb + ":" + keyOf(item)
    if (Model.needsConfirm(item, verb, confirmStop) && armed !== want) {
      armed = want
      disarm.restart()
      return
    }
    armed = ""; errorText = ""; noteText = ""
    busyKey = keyOf(item); busyVerb = verb
    action.name = item.name
    action.command = Model.argvFor(item, verb)
    action.running = true
  }
  function flip(item) {
    if (!item) return
    if (item.bucket) fold(item, !item.expanded)
    else run(item, Model.verbFor(item))
  }
  function fold(item, open) {
    if (!item || item.type !== "group") return
    memo.expanded[item.key] = open
    relayout()
  }
  function logs(item) {
    if (!item || item.type !== "row") return
    Quickshell.execDetached(["omarchy-launch-tui", "bash", "-c",
      'docker logs -f --tail 200 "$1" 2>&1; echo; read -rsn1 -p "Press any key to close"', "_", item.id])
    close()
  }
  function copyAddress(item) {
    if (!item || item.type !== "row" || !item.port) return
    Quickshell.execDetached(["wl-copy", item.address])
    noteText = strings.t("copied").arg(item.address)
    noteTimer.restart()
  }

  Timer { id: noteTimer; interval: 3000; onTriggered: root.noteText = "" }
  Timer { id: disarm; interval: 4000; onTriggered: root.armed = "" }

  readonly property string summary: {
    if (!loaded) return strings.t("loading")
    if (!available) return strings.t("unavailable")
    if (info.total === 0) return strings.t("empty")
    var parts = [count("running", info.running)]
    if (info.unhealthy > 0) parts.push(count("unhealthy", info.unhealthy))
    return parts.join(" · ")
  }
  // What a section label says.
  function sectionName(name) { return strings.t("section." + name) }
  // The second line of a container. The port is drawn apart, in monospace.
  function detailOf(item) {
    if (item.attention && item.kind === "unhealthy" && item.state === "running") return strings.t("row.unhealthy")
    if (item.attention && Model.crashed(item)) return strings.t("row.crashed").arg(item.status.replace(/^Exited \(\d+\) /, ""))
    return item.status
  }

  // Bar marks, 14 x 14 square dots: containers stacked on a hull, their outlines when nothing
  // runs, an exclamation mark for a fault.
  readonly property var markPattern: info.unhealthy > 0
    ? ["......##......", "......##......", "......##......", "......##......", "......##......", "......##......", "......##......",
       "......##......", "..............", "..............", "......##......", "......##......", "..............", ".............."]
    : info.running > 0
      ? ["..............", ".....####.....", ".....####.....", ".....####.....", "..............", "####.####.####", "####.####.####",
         "####.####.####", "..............", "##############", "##############", ".############.", "..##########..", ".............."]
      : ["..............", "..............", "..............", "..............", "..............", "####.####.####", "#..#.#..#.#..#",
         "####.####.####", "..............", "##############", "#............#", ".#..........#.", "..##########..", ".............."]

  Process {
    id: ps
    command: ["timeout", "8", "docker", "ps", "-a", "--format",
      "{{.ID}}\t{{.State}}\t{{.Status}}\t{{.Names}}\t{{.Label \"com.docker.compose.project\"}}\t{{.Ports}}"]
    stdout: StdioCollector { id: psOut; waitForEnd: true }
    stderr: StdioCollector { id: psErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.asked = false
      // Let the collector finish before reading it.
      Qt.callLater(function() {
        root.available = exitCode === 0
        root.info = Model.parse(exitCode === 0 ? psOut.text : "")
        root.failure = exitCode === 0 ? "" : Model.reason(psErr.text)
        root.loaded = true
        root.relayout()
      })
    }
  }

  Process {
    id: action
    property string name: ""
    // Away from any compose file, so `compose -p` acts on the project by its labels alone.
    workingDirectory: "/"
    stderr: StdioCollector { id: actionErr; waitForEnd: true }
    onExited: function(exitCode) {
      Qt.callLater(function() {
        if (exitCode !== 0) {
          var why = Model.reason(actionErr.text)
          root.errorText = strings.t("fail." + root.busyVerb).arg(action.name) + (why ? ": " + why : "")
        }
        root.busyKey = ""
        root.refresh()
      })
    }
  }

  Timer {
    interval: (root.opened ? 3 : root.refreshSec) * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    useActiveColor: false
    iconComponent: Component {
      ConduitDotMatrix {
        pattern: root.markPattern
        pitch: 1
        dotSize: 1
        square: true
        unlit: "transparent"
        lit: button.foreground
      }
    }
    // The counts do not fit on a vertical bar; they stay in the tooltip.
    labelText: {
      if (root.vertical || !root.available || root.info.running + root.info.unhealthy === 0) return ""
      var label = Commons.I18n.formatNumber(root.info.running)
      if (root.info.unhealthy > 0) label += " · " + Commons.I18n.formatNumber(root.info.unhealthy)
      return label
    }
    opacity: !root.available || root.busyKey !== "" ? 0.5 : (root.info.running > 0 ? 1.0 : 0.7)
    tooltipText: "Conduit · " + root.summary
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refreshNow()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    padding: Style.space(24)
    contentWidth: panel.fittedContentWidth(Style.space(432))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(552))

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        if (blank.needed) { blank.actionFocused = true; return }
        if (dy === 0) { root.fold(root.items[root.cursor], dx > 0); return }
        root.armed = ""
        root.cursor = Model.step(root.items, root.cursor, dy)
        list.positionViewAtIndex(root.cursor, ListView.Contain)
      }
      onActivateRequested: blank.needed ? blank.activate() : root.flip(root.items[root.cursor])
      onTextKey: function(t) {
        var item = root.items[root.cursor]
        if (t === "r") root.refreshNow()
        else if (t === "o") root.logs(item)
        else if (t === "t" && item && (item.type === "group" || item.on)) root.run(item, "restart")
        else if (t === "c") root.copyAddress(item)
      }

      Column {
        id: column
        width: parent.width
        // The panel's padding is the only inset: everything starts at the same edge.
        spacing: Style.space(18)

        Item {
          width: parent.width
          height: refreshButton.implicitHeight

          Text {
            id: title
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("title")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Math.round(Style.font.title * 1.2)
            font.weight: Font.DemiBold
          }

          // How many run, out of how many there are.
          ConduitDotNumeral {
            id: count
            anchors.left: title.right
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            slots: String(Math.min(99, root.info.running)).length
            pitch: Style.space(5)
            lit: root.foreground
            text: String(Math.min(99, root.info.running))
            visible: !blank.needed
          }
          Text {
            anchors.left: count.right
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            visible: !blank.needed
            textFormat: Text.PlainText
            text: strings.t("of.running").arg(Commons.I18n.formatNumber(root.info.total))
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          ConduitIconButton {
            id: refreshButton
            anchors.right: parent.right
            anchors.rightMargin: -(width - Style.space(18)) / 2
            anchors.verticalCenter: parent.verticalCenter
            icon: "refresh"
            tooltipText: strings.t("tip.refresh")
            foreground: root.foreground
            fontFamily: root.fontFamily
            busy: root.asked && ps.running
            onClicked: root.refreshNow()
          }
        }

        ConduitEmptyState {
          id: blank
          onVisibleChanged: actionFocused = false
          readonly property bool needed: !root.loaded || !root.available || root.info.total === 0
          visible: needed
          width: parent.width
          kind: !root.loaded ? "loading" : !root.available ? "error" : "empty"
          icon: root.available ? "server" : "cloud-off"
          title: root.summary
          hint: root.available ? strings.t("empty.hint")
            : strings.t("unavailable.hint") + (root.failure ? "\n\n" + root.failure : "")
          actionText: kind === "error" ? strings.t("retry") : ""
          ambient: root.opened
          foreground: root.foreground
          fontFamily: root.fontFamily
          onAction: root.refreshNow()
        }

        Text {
          visible: !blank.needed && text !== ""
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          text: root.errorText !== "" ? root.errorText : root.noteText
          color: root.errorText !== "" ? root.foreground : root.dim
          font.bold: root.errorText !== ""
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        ListView {
          id: list
          visible: !blank.needed
          // The hover fill reaches 12 px past the text, so the list does too.
          x: -Style.space(12)
          width: parent.width + Style.space(24)
          height: Math.min(contentHeight, Style.space(456))
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          // A count, not the array, so a poll does not rebuild rows and lose the scroll position.
          model: root.items.length
          // A changed count sends the view back to the top: bring the keyboard's row back into sight.
          onCountChanged: if (root.cursor >= 0) Qt.callLater(function() { list.positionViewAtIndex(root.cursor, ListView.Contain) })

          delegate: Item {
            id: row
            required property int index
            readonly property var item: root.items[index] || ({ type: "row", id: "", name: "", status: "", project: "", port: "", kind: "stopped", on: false, depth: 0 })
            readonly property bool label: item.type === "section"
            readonly property bool group: item.type === "group"
            readonly property bool bucket: group && item.bucket === true
            readonly property bool busy: !label && root.isBusy(item)
            readonly property bool hot: !label && (rowHover.hovered || root.cursor === index)
            readonly property bool fault: !label && (group ? false : item.attention === true || item.kind === "unhealthy")
            readonly property string key: root.keyOf(item)
            readonly property bool asking: root.armed === "stop:" + key || root.armed === "restart:" + key
            // Where the text starts: a mark takes 24 px, and rows inside a project sit 24 px further in.
            readonly property int indent: Style.space(12) + Style.space(24) * (1 + (item.depth || 0))

            width: ListView.view.width
            height: label ? (index === 0 ? Style.space(24) : Style.space(42)) : Style.space(48)

            ConduitSectionLabel {
              visible: row.label
              x: Style.space(12)
              anchors.bottom: parent.bottom
              text: row.label ? root.sectionName(row.item.name) : ""
              foreground: root.foreground
              font.family: root.fontFamily
            }

            Rectangle {
              visible: !row.label
              anchors.fill: parent
              radius: Style.space(12)
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, row.hot ? 0.07 : 0)
              Behavior on color { ColorAnimation { duration: Style.duration(90) } }
            }

            HoverHandler { id: rowHover }
            MouseArea {
              anchors.fill: parent
              enabled: row.group
              cursorShape: row.group ? Qt.PointingHandCursor : Qt.ArrowCursor
              onClicked: root.fold(row.item, !row.item.expanded)
            }

            Item {
              visible: !row.label
              anchors.left: parent.left
              anchors.leftMargin: row.indent - Style.space(24)
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(12)
              height: width

              ConduitStatusLED {
                anchors.fill: parent
                visible: row.busy || row.fault
                size: parent.width
                ink: root.foreground
                signal: root.urgent
                state_: row.busy ? "connecting" : "fault"
                ambient: root.opened
              }
              ConduitDotIcon {
                anchors.centerIn: parent
                visible: row.group && !row.busy
                name: row.item.expanded ? "chevron-down" : "chevron-right"
                small: true
                pitch: 2
                lit: root.dim
                unlit: "transparent"
              }
            }

            Column {
              visible: !row.label
              anchors.left: parent.left
              anchors.leftMargin: row.indent
              anchors.right: controls.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter

              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: row.bucket ? strings.t("stopped.title") : row.item.name || ""
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.weight: Font.Medium
              }
              Row {
                width: parent.width

                Text {
                  id: detail
                  textFormat: Text.PlainText
                  width: Math.min(implicitWidth, parent.width - port.width)
                  elide: Text.ElideRight
                  text: {
                    if (row.label) return ""
                    if (root.armed === "stop:" + row.key) return strings.t("confirm.stop")
                    if (root.armed === "restart:" + row.key) return strings.t("confirm.restart")
                    if (root.busyKey === row.key) return strings.t("busy." + root.busyVerb)
                    if (row.bucket) return root.count("stopped.count", row.item.total)
                    if (row.group) return strings.t("group.count").arg(Commons.I18n.formatNumber(row.item.running)).arg(Commons.I18n.formatNumber(row.item.total))
                    return root.detailOf(row.item)
                  }
                  color: row.asking ? root.foreground : root.dim
                  font.bold: row.asking
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
                Text {
                  id: port
                  visible: text !== ""
                  anchors.baseline: detail.baseline
                  textFormat: Text.PlainText
                  text: !row.group && !row.label && row.item.port && !row.asking && !row.busy ? " · :" + row.item.port : ""
                  width: visible ? implicitWidth : 0
                  color: root.dim
                  font.family: root.monoFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }
            }

            Row {
              id: controls
              anchors.right: parent.right
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)

              // A row shows its switch; the other actions come with hover or the keyboard.
              ConduitIconButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: row.hot && !row.group && row.item.port !== ""
                icon: "copy"
                tooltipText: strings.t("tip.copy")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.copyAddress(row.item)
              }
              ConduitIconButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: row.hot && !row.group
                icon: "terminal"
                tooltipText: strings.t("tip.logs")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.logs(row.item)
              }
              ConduitIconButton {
                readonly property bool restarting: row.busy && root.busyVerb === "restart"
                anchors.verticalCenter: parent.verticalCenter
                visible: restarting || (row.hot && !row.bucket && row.item.on === true)
                busy: restarting
                enabled: restarting || root.busyKey === ""
                icon: "refresh"
                tooltipText: strings.t("tip.restart")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.run(row.item, "restart")
              }
              ConduitSwitch {
                anchors.verticalCenter: parent.verticalCenter
                visible: !row.label && !row.bucket
                checked: row.item.on === true
                busy: row.busy
                enabled: root.busyKey === ""
                opacity: enabled || row.busy ? 1 : 0.45
                foreground: root.foreground
                onToggled: root.flip(row.item)
              }
            }
          }
        }

        Text {
          readonly property int hidden: root.info.total - root.info.rows.length
          visible: hidden > 0
          textFormat: Text.PlainText
          text: root.count("more", hidden)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }
    }
  }
}
