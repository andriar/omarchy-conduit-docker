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
  property var memo: ({ order: [], expanded: {} })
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
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string i18nDir: String(Qt.resolvedUrl("i18n")).replace(/^qs:\/\//, "")
  Commons.Translations { id: strings; directory: root.i18nDir }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: {
    if (!opened) return
    cursor = -1; armed = ""; errorText = ""; noteText = ""
    memo = { order: [], expanded: {} }
    relayout()
    refresh()
  }

  function refresh() { if (!ps.running) ps.running = true }
  function refreshNow() { asked = true; refresh() }
  function count(key, n) { return strings.tn(key, n).arg(Commons.I18n.formatNumber(n)) }
  function relayout() { items = Model.layout(info.rows, memo) }
  function keyOf(item) { return item.type === "group" ? item.key : item.id }
  // Everything in a project is busy while the project is.
  function isBusy(item) {
    return busyKey !== "" && (busyKey === keyOf(item) || busyKey === "p:" + item.project)
  }

  function run(item, verb) {
    if (!item || action.running) return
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
  function flip(item) { if (item) run(item, Model.verbFor(item)) }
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
  // The popup already shows the running count as a numeral, so its line does not repeat it.
  readonly property string subline: {
    if (!loaded || !available || info.total === 0) return summary
    var parts = [count("total", info.total)]
    if (info.unhealthy > 0) parts.push(count("unhealthy", info.unhealthy))
    return parts.join(" · ")
  }

  // Bar marks, 6 x 6: stacked containers on a hull; an exclamation mark for a fault.
  readonly property var markPattern: info.unhealthy > 0
    ? ["..##..", "..##..", "..##..", "......", "..##..", "..##.."]
    : info.running > 0
      ? ["..##..", "..##..", "##..##", "##..##", "......", "######"]
      : ["......", "......", ".#..#.", "......", "......", "######"]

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
        pitch: 2
        dotSize: 2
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
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(640))

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        var n = root.items.length
        if (n === 0) { blank.actionFocused = true; return }
        if (dy === 0) { root.fold(root.items[root.cursor], dx > 0); return }
        root.armed = ""
        root.cursor = Math.max(0, Math.min(n - 1, root.cursor + dy))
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
        spacing: Style.space(8)
        property int inset: Style.space(10)

        Item {
          width: parent.width
          height: Math.max(title.implicitHeight, refreshButton.implicitHeight) + Style.space(2)

          Text {
            id: title
            anchors.left: parent.left
            anchors.leftMargin: column.inset
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("title")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
          }

          ConduitDotNumeral {
            anchors.left: title.right
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            slots: String(Math.min(99, root.info.running)).length
            pitch: Style.space(3)
            lit: root.foreground
            text: String(Math.min(99, root.info.running))
            visible: root.info.running > 0
          }

          ConduitIconButton {
            id: refreshButton
            anchors.right: parent.right
            anchors.rightMargin: column.inset - Style.space(4)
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
          visible: !blank.needed
          textFormat: Text.PlainText
          width: parent.width
          leftPadding: column.inset
          rightPadding: column.inset
          wrapMode: Text.WordWrap
          text: root.errorText !== "" ? root.errorText : root.noteText !== "" ? root.noteText : root.subline
          color: root.errorText !== "" ? root.foreground : root.dim
          font.bold: root.errorText !== ""
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        ListView {
          id: list
          visible: !blank.needed
          width: parent.width
          height: Math.min(contentHeight, Style.space(500))
          clip: true
          spacing: Style.space(2)
          boundsBehavior: Flickable.StopAtBounds
          // A count, not the array, so a poll does not rebuild rows and lose the scroll position.
          model: root.items.length

          delegate: Rectangle {
            id: row
            required property int index
            readonly property var item: root.items[index] || ({ type: "row", id: "", name: "", status: "", project: "", port: "", kind: "stopped", on: false })
            readonly property bool group: item.type === "group"
            readonly property bool nested: !group && item.project !== ""
            readonly property bool busy: root.isBusy(item)
            readonly property bool hot: rowHover.hovered || root.cursor === index
            readonly property bool fault: group ? item.unhealthy > 0 : item.kind === "unhealthy"
            readonly property string key: root.keyOf(item)

            width: ListView.view.width
            height: Style.space(group ? 48 : 46)
            radius: Style.cornerRadius
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, hot ? 0.06 : 0)
            border.width: root.cursor === index ? 2 : 0
            border.color: root.foreground
            Behavior on color { ColorAnimation { duration: Style.duration(90) } }

            HoverHandler { id: rowHover }
            MouseArea {
              anchors.fill: parent
              enabled: row.group
              cursorShape: row.group ? Qt.PointingHandCursor : Qt.ArrowCursor
              onClicked: root.fold(row.item, !row.item.expanded)
            }

            Item {
              id: mark
              anchors.left: parent.left
              anchors.leftMargin: column.inset + (row.nested ? Style.space(20) : 0)
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(14)
              height: width

              ConduitStatusLED {
                anchors.fill: parent
                visible: !row.group || row.busy || row.fault
                size: parent.width
                ink: root.foreground
                signal: root.urgent
                state_: row.busy ? "connecting" : row.fault ? "fault" : row.item.on ? "up" : "down"
                ambient: root.opened
              }
              ConduitDotIcon {
                anchors.centerIn: parent
                visible: row.group && !row.busy && !row.fault
                name: row.item.expanded ? "chevron-down" : "chevron-right"
                small: true
                pitch: 2
                lit: root.foreground
                unlit: "transparent"
              }
            }

            Column {
              anchors.left: mark.right
              anchors.leftMargin: Style.space(10)
              anchors.right: controls.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: row.item.name
                color: row.item.on ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: row.group || row.fault
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                readonly property bool asking: root.armed === "stop:" + row.key || root.armed === "restart:" + row.key
                text: {
                  if (root.armed === "stop:" + row.key) return strings.t("confirm.stop")
                  if (root.armed === "restart:" + row.key) return strings.t("confirm.restart")
                  if (root.busyKey === row.key) return strings.t("busy." + root.busyVerb)
                  if (row.group) {
                    var t = strings.t("group.count").arg(Commons.I18n.formatNumber(row.item.running)).arg(Commons.I18n.formatNumber(row.item.total))
                    return row.item.unhealthy > 0 ? t + " · " + root.count("unhealthy", row.item.unhealthy) : t
                  }
                  return row.item.port ? ":" + row.item.port + " · " + row.item.status : row.item.status
                }
                color: asking || row.fault ? root.foreground : root.dim
                font.bold: asking
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            Row {
              id: controls
              anchors.right: parent.right
              anchors.rightMargin: column.inset
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)

              // Row actions show for the row in use, and always for a faulty one.
              ConduitIconButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: !row.group && row.hot && row.item.port !== ""
                size: Style.space(28)
                icon: "copy"
                tooltipText: strings.t("tip.copy")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.copyAddress(row.item)
              }
              ConduitIconButton {
                anchors.verticalCenter: parent.verticalCenter
                visible: !row.group && (row.hot || row.fault)
                size: Style.space(28)
                icon: "terminal"
                tooltipText: strings.t("tip.logs")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.logs(row.item)
              }
              ConduitIconButton {
                readonly property bool restarting: row.busy && root.busyVerb === "restart"
                anchors.verticalCenter: parent.verticalCenter
                visible: restarting || (row.item.on && (row.hot || row.fault))
                busy: restarting
                enabled: restarting || root.busyKey === ""
                size: Style.space(28)
                icon: "refresh"
                tooltipText: strings.t("tip.restart")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.run(row.item, "restart")
              }
              ConduitSwitch {
                anchors.verticalCenter: parent.verticalCenter
                checked: row.item.on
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
          leftPadding: column.inset
          text: root.count("more", hidden)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }
    }
  }
}
