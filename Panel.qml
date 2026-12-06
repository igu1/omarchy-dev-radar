import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Dev Radar: a compact developer menu bar item.
//
// Bar: a code glyph with how many AI agents and dev servers are running; it
// turns the urgent color when an agent has stopped working and waits for you.
// Panel: folding sections for AI agents, pull requests, git repos, dev
// servers, Docker and local databases, and new agent sessions. Each section
// shows a one-line summary when folded and opens by itself when something
// needs attention. Data comes from radar.py as JSON and is always rendered as
// plain text; actions run as argument lists, never through a shell.
Panel {
  id: root

  moduleName: "eesa.devradar"
  ipcTarget: "eesa.devradar"

  // ---------- Settings ----------
  readonly property bool showCount: setting("showCount", true) === true
  readonly property bool notify: setting("notify", true) === true
  readonly property bool demoMode: setting("demo", false) === true
  readonly property int intervalSec: Math.max(2, Number(setting("interval", 5)) || 5)
  readonly property int githubSec: Math.max(0, Number(setting("github", 120)) || 0)
  readonly property string projectsSetting: String(setting("projectsDir", "~/Work") || "~/Work")
  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string projectsDir: projectsSetting.replace(/^~(?=\/|$)/, home)
  readonly property string script: Qt.resolvedUrl("radar.py").toString().replace(/^file:\/\//, "")

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // ---------- Data ----------
  property var agents: []
  property var servers: []
  property var repos: []
  property var prs: ({ state: "off", mine: [], review: [] })
  property var containers: []
  property var services: []
  property var installed: []
  property string dockerState: "missing"
  property string lan: ""
  property bool loaded: false

  // ---------- UI state ----------
  property bool showAll: false
  property string portFilter: ""
  property string target: ""          // folder for new agent sessions; "" = projectsDir
  property string armed: ""           // destructive action waiting for its second click
  property var folds: ({})            // section -> folded, once the user has toggled it
  property var agentStates: ({})      // pid -> last seen state
  property var attention: ({})        // pid -> true while an agent waits for you
  property bool unseen: false         // attention the user hasn't opened the panel for

  readonly property int attentionCount: Object.keys(attention).length
  readonly property int activeCount: agents.length + servers.length
  readonly property string barLabel: showCount && activeCount > 0 && !button.vertical ? String(activeCount) : ""

  readonly property var visibleServers: {
    var f = portFilter.trim().toLowerCase()
    if (f === "") return servers
    return servers.filter(function(s) {
      return String(s.port).indexOf(f) === 0 || String(s.name).toLowerCase().indexOf(f) >= 0
          || String(s.project).toLowerCase().indexOf(f) >= 0
    })
  }
  readonly property var repoAlerts: repos.filter(function(r) { return r.changed > 0 || r.ahead > 0 || r.behind > 0 })
  readonly property var recentRepos: repos.slice(0, 5)
  // Pull requests that matter most first; the panel lists only a few of them.
  readonly property int prLimit: 4
  readonly property var prRows: {
    function rank(p) {
      if (p.forReview) return 0
      if (p.checks === "FAILURE" || p.checks === "ERROR") return 1
      if (p.review === "CHANGES_REQUESTED") return 2
      if (p.checks === "PENDING" || p.checks === "EXPECTED") return 3
      return 4
    }
    var all = (prs.review || []).map(function(p) { return Object.assign({ forReview: true }, p) })
      .concat((prs.mine || []).map(function(p) { return Object.assign({ forReview: false }, p) }))
    return all.map(function(p, i) { return { p: p, i: i } })
      .sort(function(a, b) { return rank(a.p) - rank(b.p) || a.i - b.i })
      .map(function(x) { return x.p })
  }
  readonly property int prFailing:(prs.mine || []).filter(function(p) { return p.checks === "FAILURE" || p.checks === "ERROR" }).length
  readonly property int prChanges: (prs.mine || []).filter(function(p) { return p.review === "CHANGES_REQUESTED" }).length

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function t(key) { return strings.t(key) }
  function tn(key, n) { return strings.tn(key, n).arg(Commons.I18n.formatNumber(n)) }

  // ---------- Formatting ----------
  function duration(sec) {
    sec = Math.max(0, Math.round(Number(sec) || 0))
    if (sec < 60) return sec + "s"
    if (sec < 3600) return Math.floor(sec / 60) + "m"
    var h = Math.floor(sec / 3600)
    var m = Math.floor((sec % 3600) / 60)
    return m > 0 ? h + "h " + m + "m" : h + "h"
  }

  function join(parts) { return parts.filter(function(p) { return p !== "" && p !== undefined && p !== null }).join("  ·  ") }

  function gitLine(g) {
    if (!g) return ""
    var parts = [String.fromCodePoint(0xe725) + " " + g.branch]
    parts.push(g.changed > 0 ? tn("git.changed", g.changed) : t("git.clean"))
    if (g.ahead > 0) parts.push("↑" + g.ahead)
    if (g.behind > 0) parts.push("↓" + g.behind)
    return join(parts)
  }

  function checkGlyph(state) {
    if (state === "SUCCESS") return String.fromCodePoint(0xf00c)
    if (state === "FAILURE" || state === "ERROR") return String.fromCodePoint(0xf00d)
    if (state === "PENDING" || state === "EXPECTED") return String.fromCodePoint(0xf017)
    return "·"
  }

  function reviewText(p) {
    if (p.draft) return t("pr.draft")
    if (p.review === "APPROVED") return t("pr.approved")
    if (p.review === "CHANGES_REQUESTED") return t("pr.changes")
    if (p.review === "REVIEW_REQUIRED") return t("pr.needsReview")
    return ""
  }

  // ---------- Sections ----------
  function folded(key, autoOpen) {
    return folds[key] !== undefined ? folds[key] : !autoOpen
  }

  function toggleFold(key, autoOpen) {
    var next = Object.assign({}, folds)
    next[key] = !folded(key, autoOpen)
    folds = next
  }

  readonly property string agentsSummary: {
    if (agents.length === 0) return t("agents.none")
    var working = agents.filter(function(a) { return a.state === "working" }).length
    return join([
      attentionCount > 0 ? tn("agents.needYou", attentionCount) : "",
      working > 0 ? tn("agents.working", working) : "",
      agents.length - working - attentionCount > 0 ? tn("agents.idle", agents.length - working - attentionCount) : ""
    ])
  }

  readonly property string prSummary: join([
    tn("pr.open", (prs.mine || []).length),
    (prs.review || []).length > 0 ? tn("pr.toReview", prs.review.length) : "",
    prFailing > 0 ? tn("pr.failing", prFailing) : ""
  ])

  readonly property string repoSummary: {
    var ahead = repos.filter(function(r) { return r.ahead > 0 }).length
    var behind = repos.filter(function(r) { return r.behind > 0 }).length
    var dirty = repos.filter(function(r) { return r.changed > 0 }).length
    if (ahead + behind + dirty === 0) return tn("repos.count", repos.length)
    return join([dirty > 0 ? tn("repos.dirty", dirty) : "", ahead > 0 ? tn("repos.toPush", ahead) : "",
                 behind > 0 ? tn("repos.toPull", behind) : ""])
  }

  readonly property string dockerSummary: join([
    dockerState === "running" ? tn("containers.count", containers.length)
      : (dockerState === "stopped" ? t("containers.daemonOff") : ""),
    services.filter(function(s) { return s.up }).map(function(s) { return s.name }).join(", ")
  ])

  readonly property string summary: join([
    agents.length > 0 ? tn("agents.count", agents.length) : "",
    tn("servers.count", servers.length),
    (prs.mine || []).length > 0 ? tn("pr.open", prs.mine.length) : ""
  ])

  // ---------- Data loading ----------
  function parse(raw) {
    try {
      var data = JSON.parse(raw)
      return data && typeof data === "object" ? data : null
    } catch (e) {
      return null
    }
  }

  function command(brief) {
    var cmd = ["python3", "-I", root.script, "--projects", root.projectsDir, "--github", String(root.githubSec)]
    if (root.demoMode) cmd.push("--demo")
    if (root.showAll || root.portFilter.trim() !== "") cmd.push("--all")
    if (brief) cmd.push("--brief")
    return cmd
  }

  function refresh(full) {
    var proc = full ? fullProc : briefProc
    if (proc.running) return
    proc.command = command(!full)
    proc.running = true
  }

  function apply(data, full) {
    if (!data) return
    if (Array.isArray(data.agents)) trackAgents(data.agents)
    root.servers = Array.isArray(data.servers) ? data.servers : []
    if (!full) return
    root.repos = Array.isArray(data.repos) ? data.repos : []
    root.prs = data.prs && typeof data.prs === "object" ? data.prs : { state: "off", mine: [], review: [] }
    root.containers = Array.isArray(data.containers) ? data.containers : []
    root.services = Array.isArray(data.services) ? data.services : []
    root.installed = Array.isArray(data.installed) ? data.installed : []
    root.dockerState = String(data.docker || "missing")
    root.lan = /^\d{1,3}(\.\d{1,3}){3}$/.test(String(data.lan || "")) ? String(data.lan) : ""
    root.loaded = true
  }

  // An agent that worked for a while and then went quiet is waiting for you,
  // unless its terminal is the window you're looking at.
  function trackAgents(list) {
    var states = {}
    var next = {}
    var fresh = []
    for (var i = 0; i < list.length; i++) {
      var a = list[i]
      var pid = String(a.pid)
      states[pid] = a.state
      if (a.state === "working" || a.focused) continue
      if (root.attention[pid]) next[pid] = true
      else if (root.agentStates[pid] === "working" && Number(a.streak) >= 10) {
        next[pid] = true
        fresh.push(a)
      }
    }
    if (root.demoMode) {
      for (var j = 0; j < list.length; j++)
        if (list[j].state === "waiting") next[String(list[j].pid)] = true
    }
    root.agentStates = states
    root.attention = next
    root.agents = list
    if (fresh.length > 0) {
      if (!root.opened) root.unseen = true
      for (var k = 0; k < fresh.length; k++) notifyAgent(fresh[k])
    }
    if (Object.keys(next).length === 0) root.unseen = false
  }

  function plain(text) {
    return String(text || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  }

  function notifyAgent(a) {
    if (!root.notify || root.demoMode) return
    notifyProc.command = ["notify-send", "-a", "Dev Radar", "-u", "normal",
                          plain(t("notify.title").arg(a.agent)), plain(t("notify.body").arg(a.project))]
    notifyProc.running = true
  }

  // ---------- Actions ----------
  function validPort(p) { var n = Number(p); return Number.isInteger(n) && n > 0 && n < 65536 }
  function validPid(p) { var n = Number(p); return Number.isInteger(n) && n > 1 }
  function validWindow(w) { return /^0x[0-9a-f]+$/.test(String(w || "")) }
  function validContainer(id) { return /^[0-9a-f]{6,64}$/.test(String(id || "")) }

  function run(argv) {
    if (root.demoMode || actionProc.running) return
    actionProc.command = argv
    actionProc.running = true
  }

  // Destructive actions need a second click within a few seconds.
  function confirmed(key) {
    if (root.armed === key) {
      root.armed = ""
      return true
    }
    root.armed = key
    disarm.restart()
    return false
  }

  function focusWindow(address) {
    if (!validWindow(address)) return
    run(["hyprctl", "dispatch", "hl.dsp.focus({ window = \"address:" + address + "\" })"])
    root.close()
  }

  function focusAgent(a) {
    var next = Object.assign({}, root.attention)
    delete next[String(a.pid)]
    root.attention = next
    focusWindow(a.window)
  }

  function launch(dir, argv) {
    if (root.demoMode || !dir || launchProc.running) return
    launchProc.workingDirectory = String(dir)
    launchProc.command = ["omarchy-launch-tui"].concat(argv)
    launchProc.running = true
    root.close()
  }

  function startAgent(cmd) {
    if (!/^[a-z0-9][a-z0-9-]*$/.test(String(cmd))) return
    launch(root.target !== "" ? root.target : root.projectsDir, [String(cmd)])
  }

  function review(path) { if (path) launch(path, ["lazygit"]) }

  function openPort(port) {
    if (!validPort(port) || root.demoMode) return
    Qt.openUrlExternally("http://localhost:" + Number(port))
    root.close()
  }

  function copyUrl(port, onLan) {
    if (!validPort(port)) return
    run(["wl-copy", "http://" + (onLan && root.lan !== "" ? root.lan : "localhost") + ":" + Number(port)])
  }

  function stopServer(s) {
    if (validPid(s.pid) && confirmed("pid:" + s.pid)) run(["kill", String(Number(s.pid))])
  }

  function containerAction(c, action) {
    if (!validContainer(c.id)) return
    if (action === "logs") {
      launch(root.home, ["docker", "logs", "-f", "--tail", "200", String(c.id)])
      return
    }
    if (confirmed(action + ":" + c.id)) run(["docker", action, String(c.id)])
  }

  function gitSync(r, action) {
    if (root.demoMode || !r.path || gitProc.running) return
    gitProc.label = r.name
    gitProc.action = action
    gitProc.command = action === "push"
      ? ["git", "-C", String(r.path), "push"]
      : ["git", "-C", String(r.path), "pull", "--ff-only"]
    gitProc.running = true
  }

  function openPr(p) {
    if (root.demoMode || !/^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+$/.test(String(p.url))) return
    Qt.openUrlExternally(String(p.url))
    root.close()
  }

  onOpenedChanged: {
    if (!opened) return
    armed = ""
    unseen = false
    refresh(true)
  }
  onShowAllChanged: refresh(true)
  onPortFilterChanged: refreshSoon.restart()
  onDemoModeChanged: refresh(true)
  Component.onCompleted: refresh(true)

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

  Process { id: actionProc; onExited: refreshSoon.restart() }
  Process { id: launchProc }
  Process { id: notifyProc }

  Process {
    id: gitProc
    property string label: ""
    property string action: ""
    environment: ({ GIT_TERMINAL_PROMPT: "0" })
    onExited: function(code) {
      notifyProc.command = ["notify-send", "-a", "Dev Radar",
                            root.plain(root.t(code === 0 ? "git.ok." + action : "git.fail." + action).arg(label))]
      notifyProc.running = true
      refreshSoon.restart()
    }
  }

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
    active: root.unseen && root.attentionCount > 0
    slotSize: Style.bar.iconSlot + (root.barLabel !== "" ? Math.ceil(labelMetrics.advanceWidth) + Style.space(6) : 0)
    tooltipText: root.opened ? "" : (root.attentionCount > 0 ? root.agentsSummary
                                     : (root.activeCount > 0 ? root.summary : root.t("tooltip.idle")))
    onPressed: function(b) {
      if (b === Qt.RightButton) root.bar.run("omarchy-launch-or-focus-tui btop")
      else root.toggle()
    }
  }

  // ---------- Building blocks ----------
  component Caption: Text {
    textFormat: Text.PlainText
    color: root.fg
    opacity: 0.6
    elide: Text.ElideRight
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  component Label: Text {
    textFormat: Text.PlainText
    color: root.fg
    elide: Text.ElideRight
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component Icon: Button {
    property int glyph: 0
    property bool danger: false
    iconText: String.fromCodePoint(glyph)
    iconSize: Style.font.bodySmall
    text: ""
    horizontalPadding: Style.space(7)
    verticalPadding: Style.space(4)
    foreground: danger ? root.urgent : root.fg
    fontFamily: root.fontFamily
    bordered: true
  }

  component Chip: Button {
    fontSize: Style.font.caption
    foreground: root.fg
    fontFamily: root.fontFamily
    horizontalPadding: Style.space(8)
    verticalPadding: Style.space(3)
    bordered: true
  }

  // A section header: title, summary (shown while folded) and a chevron.
  component Section: Column {
    id: section
    property string key: ""
    property string title: ""
    property string summaryText: ""
    property bool autoOpen: false
    property bool shown: true
    readonly property bool isFolded: root.folded(key, autoOpen)
    default property alias body: bodyColumn.data

    visible: shown
    width: parent ? parent.width : 0
    spacing: Style.space(8)

    PanelSeparator { width: parent.width; foreground: root.fg }

    Item {
      width: parent.width
      implicitHeight: Math.max(header.implicitHeight, summaryLabel.implicitHeight) + Style.space(2)

      PanelSectionHeader {
        id: header
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: section.title
        foreground: root.fg
        fontFamily: root.fontFamily
      }

      Caption {
        id: summaryLabel
        anchors.left: header.right
        anchors.leftMargin: Style.space(10)
        anchors.right: chevron.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        horizontalAlignment: Text.AlignRight
        text: section.summaryText
      }

      Text {
        id: chevron
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: String.fromCodePoint(0xf078)
        rotation: section.isFolded ? -90 : 0
        color: root.fg
        opacity: headerMouse.containsMouse ? 1 : 0.5
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        Behavior on rotation { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
      }

      MouseArea {
        id: headerMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.toggleFold(section.key, section.autoOpen)
      }
    }

    Column {
      id: bodyColumn
      visible: !section.isFolded
      width: parent.width
      spacing: Style.space(10)
    }
  }

  // A two-line row: title line, caption line, buttons on the right.
  component Row2: Item {
    id: row2
    property string title: ""
    property string tag: ""
    property string tagText: ""
    property bool tagUrgent: false
    property string caption: ""
    property bool captionUrgent: false
    property string dot: ""            // "", "attention", "working", "idle"
    property string hoverText: ""
    property bool clickable: false
    default property alias buttons: buttonRow.data
    signal clicked()

    width: parent ? parent.width : 0
    implicitHeight: Math.max(info.implicitHeight, buttonRow.implicitHeight)

    Text {
      id: dotText
      visible: row2.dot !== ""
      anchors.left: parent.left
      anchors.top: info.top
      textFormat: Text.PlainText
      text: row2.dot === "idle" ? "○" : "●"
      color: row2.dot === "attention" ? root.urgent : root.fg
      opacity: row2.dot === "working" ? 0.85 : (row2.dot === "idle" ? 0.45 : 1)
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall

      SequentialAnimation on opacity {
        running: row2.dot === "working" && Style.duration(1000) > 0
        loops: Animation.Infinite
        NumberAnimation { to: 0.25; duration: 700; easing.type: Easing.InOutSine }
        NumberAnimation { to: 0.85; duration: 700; easing.type: Easing.InOutSine }
      }
    }

    Column {
      id: info
      anchors.left: row2.dot !== "" ? dotText.right : parent.left
      anchors.leftMargin: row2.dot !== "" ? Style.space(8) : 0
      anchors.right: buttonRow.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Row {
        width: parent.width
        spacing: Style.space(8)

        Text {
          id: titleText
          width: Math.min(implicitWidth, parent.width - (tagLabel.visible ? tagLabel.implicitWidth + parent.spacing : 0))
          textFormat: Text.PlainText
          text: row2.title
          color: root.fg
          elide: Text.ElideRight
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
        }

        Text {
          id: tagLabel
          visible: row2.tagText !== ""
          anchors.baseline: titleText.baseline
          textFormat: Text.PlainText
          text: row2.tagText
          color: row2.tagUrgent ? root.urgent : root.fg
          opacity: row2.tagUrgent ? 1 : 0.7
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: row2.tagUrgent
        }
      }

      Caption {
        visible: row2.caption !== ""
        width: parent.width
        text: row2.caption
        color: row2.captionUrgent ? root.urgent : root.fg
        opacity: row2.captionUrgent ? 0.95 : 0.6
        elide: Text.ElideMiddle
      }
    }

    MouseArea {
      anchors.fill: info
      enabled: row2.clickable || row2.hoverText !== ""
      hoverEnabled: true
      cursorShape: row2.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: if (row2.clickable) row2.clicked()
      onContainsMouseChanged: {
        if (!root.bar || row2.hoverText === "") return
        if (containsMouse) root.bar.showTooltip(info, row2.hoverText)
        else root.bar.hideTooltip(info)
      }
    }

    Row {
      id: buttonRow
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(4)
    }
  }

  // ---------- Panel ----------
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      // Let typing reach the port finder instead of moving the cursor (h j k l).
      blocked: filterField.activeFocus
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
          spacing: Style.space(10)

          // ---------- Header ----------
          Item {
            width: parent.width
            implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

            Text {
              id: heroIcon
              textFormat: Text.PlainText
              text: button.text
              color: root.attentionCount > 0 ? root.urgent : root.fg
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
                text: root.t("title") + (root.demoMode ? "  ·  " + root.t("demo") : "")
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
              }

              Caption {
                width: parent.width
                text: (root.loaded ? root.summary : root.t("loading")).toUpperCase()
                font.bold: true
                font.letterSpacing: 1.1
              }
            }
          }

          // ---------- AI agents ----------
          Section {
            key: "agents"
            title: root.t("agents.header")
            summaryText: root.agentsSummary
            autoOpen: root.agents.length > 0

            Caption { visible: root.agents.length === 0; text: root.t("agents.none") }

            Repeater {
              model: root.agents

              Row2 {
                required property var modelData
                readonly property bool needsYou: !!root.attention[String(modelData.pid)]
                dot: needsYou ? "attention" : (modelData.state === "working" ? "working" : "idle")
                title: String(modelData.project || "")
                tagText: needsYou ? root.t("agents.waiting") : String(modelData.agent || "")
                tagUrgent: needsYou
                caption: root.join([
                  modelData.git ? root.gitLine(modelData.git) : String(modelData.cwd || ""),
                  root.duration(modelData.uptime),
                  modelData.state === "working" ? Commons.I18n.formatNumber(Number(modelData.cpu) || 0, 0) + "%" : "",
                  modelData.mem ? Commons.I18n.formatNumber(modelData.mem) + " MB" : ""
                ])
                hoverText: root.join([String(modelData.agent || ""), String(modelData.cwd || "")])
                clickable: root.validWindow(modelData.window)
                onClicked: root.focusAgent(modelData)

                Icon {
                  visible: !!modelData.git && !!modelData.path
                  glyph: 0xf1d3 // git
                  tooltipText: root.t("action.review")
                  onClicked: root.review(modelData.path)
                }
                Icon {
                  visible: root.validWindow(modelData.window)
                  glyph: 0xf2d0 // window
                  tooltipText: root.t("action.focus")
                  onClicked: root.focusAgent(modelData)
                }
              }
            }
          }

          // ---------- Pull requests ----------
          Section {
            key: "prs"
            shown: root.prs.state === "ok" || root.prs.state === "error"
            title: root.t("pr.header")
            summaryText: root.prs.state === "error" ? root.t("pr.error") : root.prSummary
            autoOpen: root.prFailing > 0 || root.prChanges > 0 || (root.prs.review || []).length > 0

            Caption {
              visible: root.prs.state === "error" || ((root.prs.mine || []).length + (root.prs.review || []).length) === 0
              text: root.prs.state === "error" ? root.t("pr.error") : root.t("pr.none")
            }

            Repeater {
              model: root.prRows.slice(0, root.prLimit)

              Row2 {
                required property var modelData
                readonly property bool forReview: modelData.forReview === true
                readonly property bool failing: modelData.checks === "FAILURE" || modelData.checks === "ERROR"
                title: root.checkGlyph(modelData.checks) + "  " + String(modelData.title || "")
                tagText: forReview ? String.fromCodePoint(0xf06e) + " " + root.t("pr.reviewYou") : ""
                tagUrgent: forReview
                caption: root.join([String(modelData.repo || "") + "#" + modelData.number, root.reviewText(modelData)])
                captionUrgent: failing || modelData.review === "CHANGES_REQUESTED"
                hoverText: String(modelData.title || "")
                clickable: true
                onClicked: root.openPr(modelData)
              }
            }

            Caption {
              visible: root.prRows.length > root.prLimit
              text: root.t("pr.more").arg(root.prRows.length - root.prLimit)
              color: moreMouse.containsMouse ? root.fg : root.fg
              opacity: moreMouse.containsMouse ? 1 : 0.6

              MouseArea {
                id: moreMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: { root.close(); Qt.openUrlExternally("https://github.com/pulls") }
              }
            }
          }

          // ---------- Git repos ----------
          Section {
            key: "repos"
            shown: root.repos.length > 0
            title: root.t("repos.header")
            summaryText: root.repoSummary
            autoOpen: root.repos.some(function(r) { return r.ahead > 0 || r.behind > 0 })

            Caption { visible: root.repoAlerts.length === 0; text: root.t("repos.allClean") }

            Repeater {
              model: root.repoAlerts

              Row2 {
                required property var modelData
                title: String(modelData.name || "")
                caption: root.gitLine(modelData)
                hoverText: String(modelData.cwd || "")
                clickable: !!modelData.path
                onClicked: root.review(modelData.path)

                Icon {
                  visible: modelData.behind > 0
                  glyph: 0xf063 // arrow down
                  tooltipText: root.t("action.pull")
                  onClicked: root.gitSync(modelData, "pull")
                }
                Icon {
                  visible: modelData.ahead > 0 || (!modelData.upstream && modelData.changed === 0)
                  glyph: 0xf062 // arrow up
                  tooltipText: root.t("action.push")
                  onClicked: root.gitSync(modelData, "push")
                }
                Icon {
                  glyph: 0xf1d3 // git
                  tooltipText: root.t("action.review")
                  onClicked: root.review(modelData.path)
                }
              }
            }
          }

          // ---------- Dev servers ----------
          Section {
            key: "servers"
            title: root.t("servers.header")
            summaryText: root.servers.length > 0 ? root.tn("servers.listening", root.servers.length) : root.t("servers.none")
            autoOpen: root.servers.length > 0

            Row {
              width: parent.width
              spacing: Style.space(6)

              TextField {
                id: filterField
                width: parent.width - allChip.width - parent.spacing
                placeholderText: root.t("servers.find")
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                verticalPadding: Style.space(4)
                foreground: root.fg
                onTextChanged: root.portFilter = text
              }

              Chip {
                id: allChip
                anchors.verticalCenter: filterField.verticalCenter
                text: root.t("servers.all")
                active: root.showAll
                onClicked: root.showAll = !root.showAll
              }
            }

            Caption { visible: root.visibleServers.length === 0; text: root.t("servers.none") }

            Repeater {
              model: root.visibleServers

              Row2 {
                required property var modelData
                title: ":" + modelData.port + "  " + String(modelData.name || "")
                tagText: modelData.public ? root.t("servers.lan") : ""
                tagUrgent: modelData.public === true
                caption: root.join([String(modelData.project || ""), String(modelData.cwd || "")])
                hoverText: String(modelData.cmd || "")
                clickable: true
                onClicked: root.openPort(modelData.port)

                Icon {
                  glyph: 0xf08e // external link
                  tooltipText: root.t("action.open")
                  onClicked: root.openPort(modelData.port)
                }
                Icon {
                  glyph: 0xf0c5 // copy
                  tooltipText: modelData.public && root.lan !== "" ? root.t("action.copyLan") : root.t("action.copy")
                  onClicked: root.copyUrl(modelData.port, false)
                  onRightClicked: root.copyUrl(modelData.port, true)
                }
                Icon {
                  visible: root.validWindow(modelData.window)
                  glyph: 0xf120 // terminal
                  tooltipText: root.t("action.terminal")
                  onClicked: root.focusWindow(modelData.window)
                }
                Icon {
                  glyph: root.armed === "pid:" + modelData.pid ? 0xf00c : 0xf04d // check / stop
                  danger: root.armed === "pid:" + modelData.pid
                  tooltipText: root.armed === "pid:" + modelData.pid ? root.t("action.confirm") : root.t("action.stop")
                  onClicked: root.stopServer(modelData)
                }
              }
            }
          }

          // ---------- Docker & databases ----------
          Section {
            key: "docker"
            shown: root.dockerState !== "missing" || root.services.length > 0
            title: root.t("containers.header")
            summaryText: root.dockerSummary
            autoOpen: false

            Flow {
              visible: root.services.length > 0
              width: parent.width
              spacing: Style.space(12)

              Repeater {
                model: root.services

                Label {
                  required property var modelData
                  text: (modelData.up ? "● " : "○ ") + modelData.name + "  :" + modelData.port
                  opacity: modelData.up ? 1 : 0.45
                  font.pixelSize: Style.font.caption
                }
              }
            }

            Caption {
              visible: root.dockerState === "stopped" || (root.dockerState === "running" && root.containers.length === 0)
              text: root.dockerState === "stopped" ? root.t("containers.daemonOff") : root.t("containers.none")
            }

            Repeater {
              model: root.dockerState === "running" ? root.containers : []

              Row2 {
                required property var modelData
                title: modelData.project ? modelData.project + " › " + (modelData.service || modelData.name) : String(modelData.name || "")
                caption: root.join([String(modelData.image || ""), String(modelData.status || "")])
                hoverText: String(modelData.ports || "")

                Icon {
                  glyph: 0xf15c // file text
                  tooltipText: root.t("action.logs")
                  onClicked: root.containerAction(modelData, "logs")
                }
                Icon {
                  glyph: root.armed === "restart:" + modelData.id ? 0xf00c : 0xf021 // check / refresh
                  danger: root.armed === "restart:" + modelData.id
                  tooltipText: root.armed === "restart:" + modelData.id ? root.t("action.confirm") : root.t("action.restart")
                  onClicked: root.containerAction(modelData, "restart")
                }
                Icon {
                  glyph: root.armed === "stop:" + modelData.id ? 0xf00c : 0xf04d // check / stop
                  danger: root.armed === "stop:" + modelData.id
                  tooltipText: root.armed === "stop:" + modelData.id ? root.t("action.confirm") : root.t("action.stop")
                  onClicked: root.containerAction(modelData, "stop")
                }
              }
            }
          }

          // ---------- New agent session ----------
          Section {
            key: "new"
            shown: root.installed.length > 0
            title: root.t("new.header")
            summaryText: root.t("new.in").arg(root.target !== "" ? root.target.replace(root.home, "~") : root.projectsSetting)
            autoOpen: false

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Chip {
                text: root.projectsSetting
                active: root.target === ""
                onClicked: root.target = ""
              }

              Repeater {
                model: root.recentRepos

                Chip {
                  required property var modelData
                  text: String(modelData.name || "")
                  active: root.target !== "" && root.target === modelData.path
                  onClicked: root.target = String(modelData.path || "")
                }
              }
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: root.installed

                Button {
                  required property var modelData
                  iconText: String.fromCodePoint(0xf067) // plus
                  iconSize: Style.font.caption
                  text: String(modelData.name || modelData.cmd)
                  fontSize: Style.font.caption
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(4)
                  bordered: true
                  onClicked: root.startAgent(modelData.cmd)
                }
              }
            }
          }

          // ---------- Footer ----------
          PanelSeparator { width: parent.width; foreground: root.fg }

          Row {
            id: footer
            width: parent.width
            spacing: Style.space(6)
            readonly property real cell: (width - spacing * 2) / 3

            Button {
              width: footer.cell
              iconText: String.fromCodePoint(0xf080)
              iconSize: Style.font.bodySmall
              text: root.t("footer.activity")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.fontFamily
              bordered: true
              onClicked: { root.close(); root.bar.run("omarchy-launch-or-focus-tui btop") }
            }

            Button {
              width: footer.cell
              iconText: String.fromCodePoint(0xf09b)
              iconSize: Style.font.bodySmall
              text: root.t("footer.github")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.fontFamily
              bordered: true
              onClicked: { root.close(); Qt.openUrlExternally("https://github.com/pulls") }
            }

            Button {
              width: footer.cell
              iconText: String.fromCodePoint(0xf021)
              iconSize: Style.font.bodySmall
              text: root.t("footer.refresh")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.fontFamily
              bordered: true
              onClicked: root.refresh(true)
            }
          }
        }
      }
    }
  }
}
