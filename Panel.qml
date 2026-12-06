import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Dev Radar: a compact developer menu bar item.
// Bar: a code glyph plus how many local dev servers are listening.
// Panel: each server (port, process, project folder) with Open / Stop, and
// running Docker containers with Stop. Data comes from radar.py as JSON and is
// always rendered as plain text.
Panel {
  id: root

  moduleName: "eesa.devradar"
  ipcTarget: "eesa.devradar"

  readonly property bool showCount: setting("showCount", true) === true
  readonly property int intervalSec: Math.max(2, Number(setting("interval", 5)) || 5)
  readonly property string script: Qt.resolvedUrl("radar.py").toString().replace(/^file:\/\//, "")

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : "#e06c75"
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string projectsDir: {
    var dir = String(setting("projectsDir", "~/Work") || "~/Work")
    return dir.replace(/^~(?=\/|$)/, Quickshell.env("HOME") || "")
  }

  property bool showAll: false
  property var servers: []
  property var agents: []
  property var installed: []
  property var containers: []
  property string dockerState: "missing"
  property bool loaded: false
  property string armed: ""

  readonly property int activeCount: servers.length + agents.length
  readonly property string barLabel: showCount && activeCount > 0 && !button.vertical ? String(activeCount) : ""
  readonly property string summary: {
    var parts = []
    parts.push(strings.tn("agents.count", agents.length).arg(Commons.I18n.formatNumber(agents.length)))
    parts.push(strings.tn("servers.count", servers.length).arg(Commons.I18n.formatNumber(servers.length)))
    if (dockerState === "running")
      parts.push(strings.tn("containers.count", containers.length).arg(Commons.I18n.formatNumber(containers.length)))
    return parts.join(" · ")
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function parse(raw) {
    try {
      var data = JSON.parse(raw)
      return data && typeof data === "object" ? data : null
    } catch (e) {
      return null
    }
  }

  function apply(data, full) {
    if (!data) return
    root.servers = Array.isArray(data.servers) ? data.servers : []
    if (full || !root.opened) root.agents = Array.isArray(data.agents) ? data.agents : []
    if (full) {
      root.installed = Array.isArray(data.installed) ? data.installed : []
      root.containers = Array.isArray(data.containers) ? data.containers : []
      root.dockerState = String(data.docker || "missing")
      root.loaded = true
    }
  }

  function command(brief) {
    var cmd = ["python3", "-I", root.script]
    if (root.showAll) cmd.push("--all")
    if (brief) cmd.push("--brief")
    return cmd
  }

  function refresh(full) {
    var proc = full ? fullProc : briefProc
    if (proc.running) return
    proc.command = command(!full)
    proc.running = true
  }

  function validPort(p) { var n = Number(p); return Number.isInteger(n) && n > 0 && n < 65536 }
  function validPid(p) { var n = Number(p); return Number.isInteger(n) && n > 1 }

  function openPort(port) {
    if (!validPort(port)) return
    Qt.openUrlExternally("http://localhost:" + Number(port))
    root.close()
  }

  // Destructive actions need a second click within a few seconds.
  function confirmOr(key, run) {
    if (root.armed !== key) {
      root.armed = key
      disarm.restart()
      return
    }
    root.armed = ""
    run()
  }

  function stopServer(s) {
    if (!validPid(s.pid)) return
    confirmOr("pid:" + s.pid, function() {
      actionProc.command = ["kill", String(Number(s.pid))]
      actionProc.running = true
    })
  }

  function stopContainer(c) {
    var id = String(c.id || "")
    if (!/^[0-9a-f]{6,64}$/.test(id)) return
    confirmOr("docker:" + id, function() {
      actionProc.command = ["docker", "stop", id]
      actionProc.running = true
    })
  }

  // ---------- Vibe coding actions ----------
  function focusAgent(a) {
    var address = String(a.window || "")
    if (!/^0x[0-9a-f]+$/.test(address)) return
    actionProc.command = ["hyprctl", "dispatch", "hl.dsp.focus({ window = \"address:" + address + "\" })"]
    actionProc.running = true
    root.close()
  }

  function launchIn(dir, cmd) {
    if (!/^[a-z0-9][a-z0-9-]*$/.test(String(cmd)) || !dir || launchProc.running) return
    launchProc.workingDirectory = String(dir)
    launchProc.command = ["omarchy-launch-tui", String(cmd)]
    launchProc.running = true
    root.close()
  }

  function reviewChanges(a) {
    if (!a.path || !a.git) return
    launchIn(a.path, "lazygit")
  }

  onOpenedChanged: if (opened) { armed = ""; refresh(true) }
  onShowAllChanged: refresh(true)
  Component.onCompleted: refresh(false)

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: briefProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.apply(root.parse(text), false) }
  }

  Process {
    id: fullProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.apply(root.parse(text), true) }
  }

  Process {
    id: actionProc
    onExited: refreshSoon.restart()
  }

  Process { id: launchProc }

  Timer { id: refreshSoon; interval: 600; onTriggered: root.refresh(true) }
  Timer { id: disarm; interval: 4000; onTriggered: root.armed = "" }

  Timer {
    interval: root.intervalSec * 1000
    running: !root.opened
    repeat: true
    onTriggered: root.refresh(false)
  }

  Timer {
    interval: 2000
    running: root.opened
    repeat: true
    onTriggered: root.refresh(true)
  }

  TextMetrics {
    id: labelMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.bar.iconFont
    text: root.barLabel
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: String.fromCodePoint(0xf121) // nf-fa-code
    labelText: root.barLabel
    slotSize: Style.bar.iconSlot + (root.barLabel !== "" ? Math.ceil(labelMetrics.advanceWidth) + Style.space(6) : 0)
    tooltipText: root.opened ? "" : (root.activeCount > 0 ? root.summary : strings.t("tooltip.idle"))
    onPressed: function(b) {
      if (b === Qt.RightButton) root.bar.run("omarchy-launch-or-focus-tui btop")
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
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) { if (dy !== 0) flick.flickBy(dy) }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        function flickBy(dy) {
          contentY = Math.max(0, Math.min(contentHeight - height, contentY + dy * Style.space(40)))
        }

        Column {
          id: column
          width: flick.width
          spacing: Style.space(12)

          // ---------- Header ----------
          Item {
            width: parent.width
            implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

            Text {
              id: heroIcon
              textFormat: Text.PlainText
              text: button.text
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
            }

            Column {
              id: heroLabels
              anchors.left: heroIcon.right
              anchors.leftMargin: Style.space(14)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                textFormat: Text.PlainText
                text: strings.t("title")
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
              }

              Text {
                textFormat: Text.PlainText
                text: root.loaded ? root.summary.toUpperCase() : strings.t("loading")
                color: Qt.darker(root.fg, 1.4)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1.1
                elide: Text.ElideRight
                width: parent.width
              }
            }
          }

          // ---------- Vibe coding: running AI agents ----------
          PanelSeparator { width: parent.width; foreground: root.fg }

          PanelSectionHeader {
            text: strings.t("agents.header")
            foreground: root.fg
            fontFamily: root.fontFamily
          }

          Text {
            visible: root.agents.length === 0
            textFormat: Text.PlainText
            text: strings.t("agents.none")
            color: root.fg
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Repeater {
            model: root.agents

            delegate: Item {
              id: arow
              required property var modelData
              readonly property var git: modelData.git || null
              width: column.width
              implicitHeight: Math.max(aInfo.implicitHeight, aButtons.implicitHeight)

              Column {
                id: aInfo
                anchors.left: parent.left
                anchors.right: aButtons.left
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)

                Row {
                  spacing: Style.space(8)

                  Text {
                    id: aProject
                    textFormat: Text.PlainText
                    text: String(arow.modelData.project || "")
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }

                  Text {
                    anchors.baseline: aProject.baseline
                    textFormat: Text.PlainText
                    text: String(arow.modelData.agent || "")
                    color: root.fg
                    opacity: 0.75
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: arow.git
                    ? String.fromCodePoint(0xe725) + " " + arow.git.branch + "  ·  "
                      + (arow.git.changed > 0
                         ? strings.tn("agents.changed", arow.git.changed).arg(Commons.I18n.formatNumber(arow.git.changed))
                         : strings.t("agents.clean"))
                    : String(arow.modelData.cwd || "")
                  color: arow.git && arow.git.changed > 0 ? root.urgent : root.fg
                  opacity: arow.git && arow.git.changed > 0 ? 0.9 : 0.6
                  elide: Text.ElideMiddle
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              MouseArea {
                anchors.fill: aInfo
                enabled: !!arow.modelData.window
                cursorShape: Qt.PointingHandCursor
                onClicked: root.focusAgent(arow.modelData)
              }

              Row {
                id: aButtons
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)

                Button {
                  visible: !!arow.git
                  text: strings.t("review")
                  fontSize: Style.font.caption
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  bordered: true
                  onClicked: root.reviewChanges(arow.modelData)
                }

                Button {
                  visible: !!arow.modelData.window
                  text: strings.t("focus")
                  fontSize: Style.font.caption
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  bordered: true
                  onClicked: root.focusAgent(arow.modelData)
                }
              }
            }
          }

          // ---------- Dev servers ----------
          PanelSeparator { width: parent.width; foreground: root.fg }

          PanelSectionHeader {
            text: strings.t("servers.header")
            foreground: root.fg
            fontFamily: root.fontFamily
          }

          Text {
            visible: root.servers.length === 0
            textFormat: Text.PlainText
            text: strings.t("servers.none")
            color: root.fg
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Repeater {
            model: root.servers

            delegate: Item {
              id: srow
              required property var modelData
              readonly property string key: "pid:" + modelData.pid
              width: column.width
              implicitHeight: Math.max(sInfo.implicitHeight, sButtons.implicitHeight)

              Column {
                id: sInfo
                anchors.left: parent.left
                anchors.right: sButtons.left
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)

                Row {
                  spacing: Style.space(8)

                  Text {
                    textFormat: Text.PlainText
                    text: ":" + srow.modelData.port
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }

                  Text {
                    anchors.baseline: parent.children[0].baseline
                    textFormat: Text.PlainText
                    text: String(srow.modelData.name || "")
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }

                  Text {
                    visible: srow.modelData.public === true
                    anchors.baseline: parent.children[0].baseline
                    textFormat: Text.PlainText
                    text: strings.t("lan")
                    color: root.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                }

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: srow.modelData.project ? srow.modelData.project + "  ·  " + srow.modelData.cwd : String(srow.modelData.cwd || "")
                  color: root.fg
                  opacity: 0.6
                  elide: Text.ElideMiddle
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              MouseArea {
                anchors.fill: sInfo
                cursorShape: Qt.PointingHandCursor
                hoverEnabled: true
                onClicked: root.openPort(srow.modelData.port)
                onContainsMouseChanged: {
                  if (!root.bar) return
                  if (containsMouse) root.bar.showTooltip(sInfo, String(srow.modelData.cmd || ""))
                  else root.bar.hideTooltip(sInfo)
                }
              }

              Row {
                id: sButtons
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)

                Button {
                  text: strings.t("open")
                  fontSize: Style.font.caption
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  bordered: true
                  onClicked: root.openPort(srow.modelData.port)
                }

                Button {
                  text: root.armed === srow.key ? strings.t("confirm") : strings.t("stop")
                  fontSize: Style.font.caption
                  foreground: root.armed === srow.key ? root.urgent : root.fg
                  fontFamily: root.fontFamily
                  bordered: true
                  active: root.armed === srow.key
                  onClicked: root.stopServer(srow.modelData)
                }
              }
            }
          }

          // ---------- Docker ----------
          PanelSeparator {
            width: parent.width
            foreground: root.fg
            visible: root.dockerState !== "missing"
          }

          PanelSectionHeader {
            visible: root.dockerState !== "missing"
            text: strings.t("containers.header")
            foreground: root.fg
            fontFamily: root.fontFamily
          }

          Text {
            visible: root.dockerState === "stopped" || (root.dockerState === "running" && root.containers.length === 0)
            textFormat: Text.PlainText
            text: root.dockerState === "stopped" ? strings.t("containers.stopped") : strings.t("containers.none")
            color: root.fg
            opacity: 0.6
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Repeater {
            model: root.dockerState === "running" ? root.containers : []

            delegate: Item {
              id: crow
              required property var modelData
              readonly property string key: "docker:" + modelData.id
              width: column.width
              implicitHeight: Math.max(cInfo.implicitHeight, cStop.implicitHeight)

              Column {
                id: cInfo
                anchors.left: parent.left
                anchors.right: cStop.left
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: String(crow.modelData.name || "")
                  color: root.fg
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                }

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: [crow.modelData.image, crow.modelData.status, crow.modelData.ports].filter(function(x) { return !!x }).join("  ·  ")
                  color: root.fg
                  opacity: 0.6
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              Button {
                id: cStop
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.armed === crow.key ? strings.t("confirm") : strings.t("stop")
                fontSize: Style.font.caption
                foreground: root.armed === crow.key ? root.urgent : root.fg
                fontFamily: root.fontFamily
                bordered: true
                active: root.armed === crow.key
                onClicked: root.stopContainer(crow.modelData)
              }
            }
          }

          // ---------- New agent session ----------
          PanelSeparator {
            width: parent.width
            foreground: root.fg
            visible: root.installed.length > 0
          }

          Item {
            visible: root.installed.length > 0
            width: parent.width
            implicitHeight: newHeader.implicitHeight

            PanelSectionHeader {
              id: newHeader
              anchors.left: parent.left
              text: strings.t("new.header")
              foreground: root.fg
              fontFamily: root.fontFamily
            }

            Text {
              anchors.right: parent.right
              anchors.left: newHeader.right
              anchors.leftMargin: Style.space(10)
              anchors.verticalCenter: newHeader.verticalCenter
              horizontalAlignment: Text.AlignRight
              textFormat: Text.PlainText
              text: strings.t("new.in").arg(String(root.setting("projectsDir", "~/Work") || "~/Work"))
              color: root.fg
              opacity: 0.6
              elide: Text.ElideLeft
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          Flow {
            id: launchFlow
            visible: root.installed.length > 0
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.installed

              Button {
                required property var modelData
                text: String(modelData.name || modelData.cmd)
                fontSize: Style.font.caption
                foreground: root.fg
                fontFamily: root.fontFamily
                bordered: true
                onClicked: root.launchIn(root.projectsDir, modelData.cmd)
              }
            }
          }

          // ---------- Footer ----------
          PanelSeparator { width: parent.width; foreground: root.fg }

          Row {
            id: footer
            width: parent.width
            spacing: Style.space(6)
            readonly property real cell: (width - spacing) / 2

            Button {
              width: footer.cell
              iconText: String.fromCodePoint(0xf0c9) // list
              iconSize: Style.font.body
              text: strings.t("showAll")
              fontSize: Style.font.bodySmall
              foreground: root.fg
              fontFamily: root.fontFamily
              bordered: true
              active: root.showAll
              onClicked: root.showAll = !root.showAll
            }

            Button {
              width: footer.cell
              iconText: String.fromCodePoint(0xf080) // bar chart
              iconSize: Style.font.body
              text: strings.t("activity")
              fontSize: Style.font.bodySmall
              foreground: root.fg
              fontFamily: root.fontFamily
              bordered: true
              onClicked: { root.close(); root.bar.run("omarchy-launch-or-focus-tui btop") }
            }
          }
        }
      }
    }
  }
}
