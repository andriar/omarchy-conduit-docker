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
  readonly property color dim: Qt.tint(Commons.Color.background, Qt.alpha(foreground, 0.65))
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
    if (!item || item.bucket || action.running) return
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
  // The status of a container. The port is drawn apart, in monospace.
  function detailOf(item) {
    if (item.attention && item.kind === "unhealthy" && item.state === "running") return strings.t("row.unhealthy")
    if (item.attention && Model.crashed(item)) return strings.t("row.crashed").arg(Model.short(item.status).replace(/^Exited \(\d+\) /, ""))
    return Model.short(item.status)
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
    padding: Style.space(15)
    contentWidth: panel.fittedContentWidth(Style.space(351))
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
        spacing: Style.space(12)

        Item {
          id: header
          width: parent.width
          height: Style.space(33)

          Text {
            id: title
            anchors.left: parent.left
            anchors.leftMargin: Style.space(3)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("title")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Math.round(Style.font.title * 1.2)
            font.weight: Font.DemiBold
          }
          Text {
            anchors.left: title.right
            anchors.leftMargin: Style.space(9)
            anchors.right: refreshButton.left
            anchors.baseline: title.baseline
            visible: !blank.needed
            textFormat: Text.PlainText
            elide: Text.ElideRight
            text: strings.t("group.count").arg(Commons.I18n.formatNumber(root.info.running)).arg(Commons.I18n.formatNumber(root.info.total))
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
          }
          ConduitIconButton {
            id: refreshButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            icon: "refresh"
            tooltipText: strings.t("tip.refresh")
            foreground: root.foreground
            fontFamily: root.fontFamily
            busy: root.asked && ps.running
            onClicked: root.refreshNow()
          }
        }

        Item {
          visible: blank.needed
          width: parent.width
          height: blank.implicitHeight

          ConduitSurface { anchors.fill: parent; foreground: root.foreground }
          ConduitEmptyState {
            id: blank
            onVisibleChanged: actionFocused = false
            readonly property bool needed: !root.loaded || !root.available || root.info.total === 0
            width: parent.width
            kind: !root.loaded ? "loading" : !root.available ? "error" : "empty"
            glyph: root.available ? "0" : "!"
            glyphColor: root.available ? root.foreground : root.urgent
            title: root.summary
            hint: root.available ? strings.t("empty.hint")
              : strings.t("unavailable.hint") + (root.failure ? "\n\n" + root.failure : "")
            actionText: kind === "error" ? strings.t("retry") : ""
            ambient: root.opened
            foreground: root.foreground
            fontFamily: root.fontFamily
            onAction: root.refreshNow()
          }
        }

        ListView {
          id: list
          visible: !blank.needed
          width: parent.width
          // What the header and the message below leave of the popup.
          height: Math.min(contentHeight, Style.space(522) - header.height - column.spacing
            - (strip.visible ? strip.height + column.spacing : 0) - (more.visible ? more.height + column.spacing : 0))
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          // A count, not the array, so a poll does not rebuild rows and lose the scroll position.
          model: root.items.length
          // A changed count sends the view back to the top: bring the keyboard's row back into sight.
          onCountChanged: if (root.cursor >= 0) Qt.callLater(function() { list.positionViewAtIndex(root.cursor, ListView.Contain) })

          delegate: Item {
            id: slot
            required property int index
            readonly property var item: root.items[index] || ({ type: "row", id: "", name: "", status: "", project: "", port: "", kind: "stopped", on: false, depth: 0, first: true, last: true })
            readonly property bool group: item.type === "group"
            readonly property bool bucket: group && item.bucket === true
            readonly property bool attention: !group && item.attention === true
            readonly property string key: root.keyOf(item)
            readonly property bool busy: root.isBusy(item)
            readonly property bool asking: root.armed === "stop:" + key || root.armed === "restart:" + key
            readonly property bool restarting: root.armed === "restart:" + key || (busy && root.busyVerb === "restart")
            readonly property bool hot: rowHover.hovered || root.cursor === index
            // While it asks or works, the status line has the row; the other actions step aside.
            readonly property bool held: asking || root.busyKey === key
            readonly property bool acting: hot && !held
            readonly property int gap: item.first && index > 0 ? Style.space(6) : 0
            readonly property string status: {
              if (root.armed === "stop:" + key) return strings.t("confirm.stop")
              if (root.armed === "restart:" + key) return strings.t("confirm.restart")
              if (root.busyKey === key) return strings.t("busy." + root.busyVerb)
              if (bucket) return root.count("stopped.count", item.total)
              if (group) return strings.t("group.count").arg(Commons.I18n.formatNumber(item.running)).arg(Commons.I18n.formatNumber(item.total))
              return root.detailOf(item)
            }
            readonly property string port: !group && item.port && !held ? ":" + item.port : ""

            width: ListView.view.width
            height: gap + (attention ? Style.space(45) : group ? Style.space(39) : Style.space(33))

            Item {
              id: row
              anchors.fill: parent
              anchors.topMargin: slot.gap

              ConduitSurface {
                anchors.fill: parent
                first: slot.item.first === true
                last: slot.item.last === true
                hot: slot.hot
                selected: root.cursor === slot.index
                foreground: root.foreground
              }
              HoverHandler { id: rowHover }
              MouseArea {
                anchors.fill: parent
                enabled: slot.group
                cursorShape: slot.group ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: root.fold(slot.item, !slot.item.expanded)
              }

              // The mark: a fault, the fold of a project, or work going on.
              Item {
                id: mark
                x: Style.space(12) + Style.space(18) * Math.max(0, (slot.item.depth || 0) - (slot.group ? 0 : 1))
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(17)
                height: width

                ConduitStatusLED {
                  anchors.centerIn: parent
                  visible: slot.busy
                  size: Style.space(12)
                  ink: root.foreground
                  state_: "connecting"
                  ambient: root.opened && slot.busy
                }
                ConduitIcon {
                  anchors.centerIn: parent
                  visible: !slot.busy && (slot.group || slot.attention || slot.item.kind === "unhealthy")
                  name: slot.group ? (slot.item.expanded ? "chevron-down" : "chevron-right") : "alert"
                  color: slot.group ? root.dim : root.urgent
                }
              }

              // What needs attention gets two lines, everything else one.
              Column {
                id: two
                visible: slot.attention
                anchors.left: mark.right
                anchors.leftMargin: Style.space(12)
                anchors.right: controls.left
                anchors.rightMargin: Style.space(9)
                anchors.verticalCenter: parent.verticalCenter

                Item {
                  width: parent.width
                  height: faultName.implicitHeight
                  Text {
                    id: faultName
                    textFormat: Text.PlainText
                    width: Math.min(implicitWidth, parent.width - (faultProject.text !== "" ? Math.min(faultProject.implicitWidth, parent.width / 3) + Style.space(6) : 0))
                    elide: Text.ElideRight
                    text: slot.item.name || ""
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.subtitle
                  }
                  Text {
                    id: faultProject
                    anchors.left: faultName.right
                    anchors.leftMargin: Style.space(6)
                    anchors.right: parent.right
                    anchors.baseline: faultName.baseline
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    text: slot.item.project || ""
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                }
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  elide: Text.ElideRight
                  text: slot.status + (slot.port ? " · " + slot.port : "")
                  color: slot.asking ? root.foreground : root.dim
                  font.weight: slot.asking ? Font.DemiBold : Font.Normal
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }
              }

              Text {
                id: name
                visible: !slot.attention
                anchors.left: mark.right
                anchors.leftMargin: Style.space(12)
                anchors.verticalCenter: parent.verticalCenter
                // A project's count follows its name; a container's status sits at the right.
                readonly property real room: controls.x - Style.space(9) - x
                width: Math.min(implicitWidth, room - (meta.visible ? meta.width + Style.space(9) : 0))
                textFormat: Text.PlainText
                elide: Text.ElideRight
                text: slot.bucket ? strings.t("stopped.title") : slot.item.name || ""
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtitle
                font.weight: slot.group ? Font.Medium : Font.Normal
              }
              Text {
                id: meta
                visible: !slot.attention && (slot.group || !slot.acting)
                x: slot.group ? name.x + name.width + Style.space(9) : controls.x - Style.space(9) - width
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, name.room * 0.65)
                textFormat: Text.PlainText
                elide: Text.ElideRight
                text: (slot.port ? slot.port + " · " : "") + slot.status
                color: slot.asking ? root.foreground : root.dim
                font.weight: slot.asking ? Font.DemiBold : Font.Normal
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              Row {
                id: controls
                anchors.right: parent.right
                anchors.rightMargin: Style.space(12)
                anchors.verticalCenter: parent.verticalCenter

                // A row shows its switch; the other actions come with hover or the keyboard. Restart keeps its
                // place next to the switch, so no other button ever lands where it was.
                ConduitIconButton {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: slot.acting && !slot.group && slot.item.port !== ""
                  size: Style.space(26)
                  icon: "copy"
                  tooltipText: strings.t("tip.copy")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.copyAddress(slot.item)
                }
                ConduitIconButton {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: slot.acting && !slot.group
                  size: Style.space(26)
                  icon: "terminal"
                  tooltipText: strings.t("tip.logs")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.logs(slot.item)
                }
                Item {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: slot.restarting || (slot.acting && !slot.bucket)
                  width: Style.space(26)
                  height: width
                  ConduitIconButton {
                    readonly property bool working: slot.busy && root.busyVerb === "restart"
                    visible: slot.item.on === true || working
                    size: parent.width
                    busy: working
                    active: root.armed === "restart:" + slot.key
                    enabled: working || root.busyKey === ""
                    icon: "restart"
                    tooltipText: strings.t("tip.restart")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.run(slot.item, "restart")
                  }
                }
                Item { width: Style.space(6); height: 1 }
                ConduitSwitch {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: !slot.bucket
                  checked: slot.item.on === true
                  busy: slot.busy
                  enabled: root.busyKey === ""
                  opacity: enabled || slot.busy ? 1 : 0.45
                  foreground: root.foreground
                  onToggled: root.flip(slot.item)
                }
              }
            }
          }
        }

        Text {
          id: more
          readonly property int hidden: root.info.total - root.info.rows.length
          visible: hidden > 0
          leftPadding: Style.space(3)
          textFormat: Text.PlainText
          text: root.count("more", hidden)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        // What went wrong, or what was just copied. It stays put while the list scrolls.
        Item {
          id: strip
          visible: !blank.needed && (root.errorText !== "" || root.noteText !== "")
          width: parent.width
          height: Math.max(Style.space(24), message.implicitHeight)

          ConduitIcon {
            id: stripMark
            visible: root.errorText !== ""
            x: Style.space(3)
            anchors.verticalCenter: parent.verticalCenter
            name: "alert"
            color: root.urgent
          }
          Text {
            id: message
            anchors.left: stripMark.visible ? stripMark.right : parent.left
            anchors.leftMargin: stripMark.visible ? Style.space(9) : Style.space(3)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            maximumLineCount: 4
            elide: Text.ElideRight
            text: root.errorText !== "" ? root.errorText : root.noteText
            color: root.errorText !== "" ? root.foreground : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
        }
      }
    }
  }
}
