import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Ui

Panel {
  id: root
  moduleName: "kr4nk.openwrt"
  ipcTarget: "kr4nk.openwrt"

  property string routerHost: "192.168.1.1"
  property string routerUser: "root"
  property string sessionToken: ""
  property int scanIntervalSec: 3
  property bool notifyNewClients: true
  property var knownClients: ({})

  property string searchFilter: ""
  property string tagFilter: ""

  property bool scanning: false
  property bool scanDone: false
  property string scanError: ""
  property double lastScan: 0
  property int clockTick: 0
  property int cursor: 0
  property bool cursorActive: false
  property bool fieldEditing: false

  property bool credModalOpen: false
  property bool rebootConfirmOpen: false

  property string boardName: ""
  property string boardModel: ""
  property string boardRelease: ""
  property string boardKernel: ""
  property int uptimeSec: 0
  property int memoryPct: 0
  property string memoryText: ""
  property string loadAvg: ""
  property real load1: 0
  property int clientCount: 0
  property real wanTrafficRate: 0
  property real wanRxRate: 0
  property real wanTxRate: 0
  property bool logFetching: false
  property bool logRefreshQueued: false

  property var lastWanRx: 0
  property var lastWanTx: 0
  property var lastTrafficTime: 0
  property real rxPeak: 1
  property real txPeak: 1

  readonly property int sparkMax: 40

  ListModel { id: memoryHistModel }
  ListModel { id: loadHistModel }
  ListModel { id: wanRxHistModel }
  ListModel { id: wanTxHistModel }
  ListModel { id: logModel }

  property string wanIp: ""
  property bool wanUp: false
  property int wanUptimeSec: 0
  property real wanRxBytes: 0
  property real wanTxBytes: 0
  property string wanDevice: ""

  readonly property int rowHeight: Style.space(66)
  readonly property int logRowH: Style.space(22)
  readonly property int maxVisibleRows: 5
  readonly property int listViewportHeight: filteredClientsModel.count === 0
    ? Style.space(46)
    : Math.min(filteredClientsModel.count, maxVisibleRows) * rowHeight

  readonly property int contentHeight: {
    var heroH = Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroCount.implicitHeight)
    var tabs = Style.space(24) + Style.space(8)
    var mainViewH = 0

    if (root.tagFilter === "system") {
      mainViewH = Style.space(175)
    } else if (root.tagFilter === "wan") {
      mainViewH = Style.space(140)
    } else if (root.tagFilter === "wireless") {
      mainViewH = Math.max(1, radiosModel.count) * Style.space(64)
    } else if (root.tagFilter === "clients") {
      var searchH = Style.space(30) + Style.space(8)
      mainViewH = searchH + root.listViewportHeight
    } else if (root.tagFilter === "log") {
      mainViewH = Style.space(26) + Style.space(320)
    } else {
      // "All" view: clean status overview with graphs (3 cards, 8px gaps)
      mainViewH = Style.space(140) * 3 + Style.space(8) * 2
    }

    return heroH + Style.space(8) + Style.space(24) + Style.space(8) + tabs + mainViewH + Style.space(8) + Style.space(34) * 2 + Style.space(6) + Style.space(20)
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property var netPhrases: [
    "Querying ubus message bus",
    "Checking router pulse",
    "OpenWrt guard on duty",
    "Monitoring 192.168.1.1",
    "Talking to uhttpd-mod-ubus",
    "Wireless & WAN heartbeat"
  ]

  property int phraseIndex: 0
  readonly property int phraseCount: netPhrases.length
  readonly property string quirkyPhrase: netPhrases[phraseIndex % phraseCount]

  onOpenedChanged: {
    if (!root.opened) {
      root.credModalOpen = false
      root.rebootConfirmOpen = false
      if (root.searchFilter !== "") root.searchFilter = ""
      if (root.tagFilter !== "") root.tagFilter = ""
    }
  }

  function ago(ms, tick) {
    if (ms <= 0) return "never"
    var s = Math.floor((Date.now() - ms) / 1000)
    if (s < 5) return "just now"
    if (s < 60) return s + "s ago"
    var m = Math.floor(s / 60)
    if (m < 60) return m + "m ago"
    var h = Math.floor(m / 60)
    if (h < 24) return h + "h ago"
    return Math.floor(h / 24) + "d ago"
  }

  function formatDuration(sec) {
    if (!sec || sec <= 0) return "0s"
    var d = Math.floor(sec / 86400)
    var h = Math.floor((sec % 86400) / 3600)
    var m = Math.floor((sec % 3600) / 60)
    var s = Math.floor(sec % 60)
    var parts = []
    if (d > 0) parts.push(d + "d")
    if (h > 0) parts.push(h + "h")
    if (m > 0) parts.push(m + "m")
    if (parts.length === 0 || (d === 0 && h === 0 && m < 5)) parts.push(s + "s")
    return parts.join(" ")
  }

  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "0 B"
    var k = 1024
    var sizes = ["B", "KB", "MB", "GB", "TB"]
    var i = Math.floor(Math.log(bytes) / Math.log(k))
    return parseFloat((bytes / Math.pow(k, i)).toFixed(1)) + " " + sizes[i]
  }

  function pushSample(model, value) {
    var key = "mem"
    var peakProp = ""
    if (model === loadHistModel) key = "load"
    else if (model === wanRxHistModel) { key = "rx"; peakProp = "rxPeak" }
    else if (model === wanTxHistModel) { key = "tx"; peakProp = "txPeak" }
    var nv
    if (key === "mem") {
      nv = value
    } else if (key === "load") {
      nv = Math.max(0, Math.min(100, (value / 4) * 100))
    } else {
      if (value > root[peakProp]) root[peakProp] = value
      nv = Math.max(0, Math.min(100, (value / Math.max(1, root[peakProp])) * 100))
    }
    model.append({ v: value, n: nv })
    while (model.count > root.sparkMax) model.remove(0)
  }

  function logColor(sev) {
    sev = sev || "info"
    if (sev.indexOf("err") >= 0 || sev.indexOf("crit") >= 0 || sev.indexOf("emerg") >= 0 || sev.indexOf("alert") >= 0) return "#ff8080"
    if (sev.indexOf("warn") >= 0) return "#ffd166"
    if (sev.indexOf("notice") >= 0) return "#8ecae6"
    if (sev.indexOf("auth") >= 0) return "#95d5b2"
    return Util.alpha(root.bar.foreground, 0.6)
  }

  function memColor(pct) {
    if (pct >= 90) return "#ff8080"
    if (pct >= 75) return "#ffd166"
    return "#7fd1a0"
  }

  function loadColor(v) {
    if (v >= 2.0) return "#ff8080"
    if (v >= 1.0) return "#ffd166"
    return "#7fd1a0"
  }

  ListModel { id: clientsModel }
  ListModel { id: filteredClientsModel }
  ListModel { id: radiosModel }

  onSearchFilterChanged: root.applyClientFilter()
  onTagFilterChanged: {
    root.applyClientFilter()
    if (root.tagFilter === "log") root.fetchLog()
  }

  function copyText(text) {
    if (!text) return
    Quickshell.execDetached(["wl-copy", "--", text])
  }

  function parseFetchData(raw) {
    root.scanning = false
    root.scanDone = true
    root.lastScan = Date.now()

    try {
      var data = JSON.parse(raw || "{}")
      if (data.error) {
        root.scanError = String(data.error)
        return
      }
      root.scanError = ""

      if (data.token) root.sessionToken = data.token

      // Board
      if (data.board) {
        root.boardName = data.board.hostname || data.board.system || "OpenWrt"
        var modelObj = data.board.model
        root.boardModel = (typeof modelObj === "object" ? modelObj.name : modelObj) || "Router"
        if (data.board.release) {
          root.boardRelease = data.board.release.description || data.board.release.version || ""
          root.boardKernel = data.board.release.target || ""
        }
      }

      // Info
      if (data.info) {
        root.uptimeSec = data.info.uptime || 0
        if (data.info.load && data.info.load.length >= 3) {
          root.load1 = data.info.load[0] / 65536
          root.loadAvg = root.load1.toFixed(2) + ", " +
                         (data.info.load[1] / 65536).toFixed(2) + ", " +
                         (data.info.load[2] / 65536).toFixed(2)
        }
        if (data.info.memory) {
          var memTotal = data.info.memory.total || 1
          var memFree = (data.info.memory.free || 0) + (data.info.memory.buffered || 0) + (data.info.memory.cached || 0)
          var memUsed = memTotal - memFree
          root.memoryPct = Math.round((memUsed / memTotal) * 100)
          root.memoryText = root.formatBytes(memUsed) + " / " + root.formatBytes(memTotal)
          root.pushSample(memoryHistModel, root.memoryPct)
        } else {
          root.pushSample(memoryHistModel, root.memoryPct)
        }
        root.pushSample(loadHistModel, root.load1)
      }

      // Network / WAN
      if (data.network && Array.isArray(data.network)) {
        var wanFound = false
        for (var i = 0; i < data.network.length; i++) {
          var iface = data.network[i]
          if (iface.interface === "wan" || iface.interface === "wan6") {
            root.wanUp = !!iface.up
            root.wanDevice = iface.device || iface.l3_device || ""
            root.wanUptimeSec = iface.uptime || 0
            if (iface["ipv4-address"] && iface["ipv4-address"].length > 0) {
              root.wanIp = iface["ipv4-address"][0].address || ""
            }
            if (iface.stats) {
              root.wanRxBytes = iface.stats.rx_bytes || 0
              root.wanTxBytes = iface.stats.tx_bytes || 0
            }
            wanFound = true
            if (iface.interface === "wan") break
          }
        }
      }

      // WAN byte counters come from luci-rpc getNetworkDevices (network.interface
      // dump has no stats on this box). Fall back to interface stats if present.
      if (data.devstats && data.devstats.rx_bytes !== undefined) {
        root.wanRxBytes = data.devstats.rx_bytes || 0
        root.wanTxBytes = data.devstats.tx_bytes || 0
      } else {
        for (var w = 0; data.network && w < data.network.length; w++) {
          var wif = data.network[w]
          if ((wif.interface === "wan" || wif.interface === "wan6") && wif.stats) {
            root.wanRxBytes = wif.stats.rx_bytes || 0
            root.wanTxBytes = wif.stats.tx_bytes || 0
            break
          }
        }
      }

      // WAN traffic rate (bytes per second) from deltas between polls.
      var now = Date.now()
      if (root.lastTrafficTime > 0) {
        var dt = (now - root.lastTrafficTime) / 1000
        if (dt > 0) {
          var dRx = Math.max(0, root.wanRxBytes - root.lastWanRx)
          var dTx = Math.max(0, root.wanTxBytes - root.lastWanTx)
          root.wanRxRate = Math.round(dRx / dt)
          root.wanTxRate = Math.round(dTx / dt)
          root.wanTrafficRate = root.wanRxRate + root.wanTxRate
          root.pushSample(wanRxHistModel, root.wanRxRate)
          root.pushSample(wanTxHistModel, root.wanTxRate)
        }
      } else {
        root.pushSample(wanRxHistModel, 0)
        root.pushSample(wanTxHistModel, 0)
      }
      root.lastWanRx = root.wanRxBytes
      root.lastWanTx = root.wanTxBytes
      root.lastTrafficTime = now

      // Wireless
      radiosModel.clear()
      if (data.radios && Array.isArray(data.radios)) {
        for (var r = 0; r < data.radios.length; r++) {
          var rData = data.radios[r]
          radiosModel.append({
            radio: rData.name || ("radio" + r),
            ssid: rData.ssid || rData.name || ("radio" + r),
            disabled: !!rData.disabled,
            band: rData.band || "radio",
            channel: String(rData.channel || "auto"),
            clients: rData.clients || 0
          })
        }
      }

      // Leases / Clients
      clientsModel.clear()
      var freshClients = []
      if (data.leases && Array.isArray(data.leases)) {
        for (var l = 0; l < data.leases.length; l++) {
          var lease = data.leases[l]
          var ip = lease.ip || ""
          var mac = lease.mac || ""
          var name = lease.name || ""
          var expiry = lease.expires || 0
          if (!ip) continue

          var clientItem = { ip: ip, mac: mac, name: name, expiry: expiry }
          clientsModel.append(clientItem)
          freshClients.push(clientItem)

          if (root.notifyNewClients && root.lastScan > 0 && root.knownClients[ip] === undefined) {
            var cLabel = name ? name + " (" + ip + ")" : ip
            Quickshell.execDetached(["notify-send", "--app-name=OpenWrt", "--icon=network-wireless", "New device connected", cLabel + "\nMAC: " + mac])
          }
        }
      }
      for (var k = 0; k < freshClients.length; k++) {
        root.knownClients[freshClients[k].ip] = true
      }
      root.clientCount = clientsModel.count

      root.applyClientFilter()

    } catch (e) {
      root.scanError = "Parse error: " + e
    }
  }

  function applyClientFilter() {
    var q = root.searchFilter.trim().toLowerCase()
    filteredClientsModel.clear()
    for (var i = 0; i < clientsModel.count; i++) {
      var e = clientsModel.get(i)
      if (q === "") {
        filteredClientsModel.append(e)
      } else {
        var hay = ((e.name || "") + " " + (e.ip || "") + " " + (e.mac || "")).toLowerCase()
        if (hay.indexOf(q) !== -1) filteredClientsModel.append(e)
      }
    }
  }

  function runFetch() {
    if (root.scanning) return
    root.scanning = true
    root.scanError = ""
    var script = "/home/kr4nk/.config/omarchy/plugins/kr4nk.openwrt/ubus_fetch.sh '" + root.routerHost + "' '" + root.routerUser + "' '' '" + root.sessionToken + "'"
    fetchProc.command = ["bash", "-c", script]
    fetchProc.running = true
  }

  function fetchLog() {
    if (root.logFetching) return
    root.logFetching = true
    var script = "/home/kr4nk/.config/omarchy/plugins/kr4nk.openwrt/ubus_log.sh '" + root.routerHost + "' '" + root.routerUser + "' '' '" + root.sessionToken + "'"
    logProc.command = ["bash", "-c", script]
    logProc.running = true
  }

  function parseLogData(raw) {
    root.logFetching = false
    try {
      var rows = JSON.parse(raw || "[]")
      if (!Array.isArray(rows)) return
      logModel.clear()
      for (var i = 0; i < rows.length; i++) {
        logModel.append({ text: rows[i].text || "", severity: rows[i].severity || "info" })
      }
      logScroll.contentY = logScroll.contentHeight
    } catch (e) {}
  }

  function toggleWifi(radio, isDisabled) {
    var newDisabled = isDisabled ? "0" : "1"
    var script = "/home/kr4nk/.config/omarchy/plugins/kr4nk.openwrt/ubus_action.sh toggle_wifi '" + root.routerHost + "' '" + root.routerUser + "' '' '" + root.sessionToken + "' '" + radio + "' '" + newDisabled + "'"
    actionProc.command = ["bash", "-c", script]
    actionProc.running = true
  }

  function rebootRouter() {
    var script = "/home/kr4nk/.config/omarchy/plugins/kr4nk.openwrt/ubus_action.sh reboot '" + root.routerHost + "' '" + root.routerUser + "' '' '" + root.sessionToken + "'"
    actionProc.command = ["bash", "-c", script]
    actionProc.running = true
  }

  function saveCredentials(user, pass) {
    root.routerUser = user || "root"
    var escPass = (pass || "").replace(/'/g, "'\\''")
    var debugScript = "printf 'user=%s passlen=%d\\n' '" + root.routerUser + "' '" + (pass || "").length + "' > $HOME/.config/omarchy/plugins/kr4nk.openwrt/creddebug.log"
    saveCredProc.command = ["bash", "-c", debugScript]
    saveCredProc.running = true
    var storeScript = "echo -n '" + escPass + "' | secret-tool store --label='OpenWrt Router' application kr4nk.openwrt username '" + root.routerUser + "'"
    credStoreProc.command = ["bash", "-c", storeScript]
    credStoreProc.running = true
  }

  function parseSettings(text) {
    try {
      var data = JSON.parse(text || "{}")
      if (data.scanInterval > 0) root.scanIntervalSec = data.scanInterval
      if (data.notifyNewClients !== undefined) root.notifyNewClients = !!data.notifyNewClients
      if (data.routerHost) root.routerHost = data.routerHost
      if (data.routerUser) root.routerUser = data.routerUser
    } catch (e) {}
  }

  function saveSettings() {
    var payload = JSON.stringify({
      scanInterval: root.scanIntervalSec,
      notifyNewClients: root.notifyNewClients,
      routerHost: root.routerHost,
      routerUser: root.routerUser
    })
    saveSettingsProc.command = ["bash", "-c", "cat > ~/.config/omarchy/plugins/kr4nk.openwrt/settings.json << 'WRTJSON'\n" + payload + "\nWRTJSON"]
    saveSettingsProc.running = true
  }

  Process {
    id: fetchProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parseFetchData(text)
    }
  }

  Process {
    id: actionProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: function(text) {
        root.runFetch()
      }
    }
  }

  Process {
    id: saveCredProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: function() {
        root.sessionToken = ""
        root.runFetch()
      }
    }
  }

  Process {
    id: credStoreProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector { waitForEnd: true }
  }

  Process {
    id: saveSettingsProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector { waitForEnd: true }
  }

  Process {
    id: loadSettingsProc
    command: ["bash", "-c", "cat ~/.config/omarchy/plugins/kr4nk.openwrt/settings.json 2>/dev/null"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parseSettings(text)
    }
  }

  Process {
    id: logProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parseLogData(text)
    }
  }

  Timer {
    id: scanTimer
    interval: root.scanIntervalSec * 1000
    repeat: true
    triggeredOnStart: true
    running: root.opened
    onTriggered: root.runFetch()
  }

  Timer {
    id: logTimer
    interval: 10000
    repeat: true
    running: root.opened && root.tagFilter === "log"
    onTriggered: root.fetchLog()
  }

  Timer {
    id: clockTimer
    interval: 5000
    repeat: true
    running: true
    onTriggered: root.clockTick++
  }

  Timer {
    id: phraseTimer
    interval: 3000
    running: root.opened
    repeat: true
    onTriggered: phraseSwap.restart()
  }

  SequentialAnimation {
    id: phraseSwap
    PropertyAnimation {
      target: heroStatus; property: "opacity"
      to: 0.0; duration: 180; easing.type: Easing.OutQuad
    }
    ScriptAction {
      script: root.phraseIndex = (root.phraseIndex + 1) % root.phraseCount
    }
    PropertyAnimation {
      target: heroStatus; property: "opacity"
      to: 1.0; duration: 260; easing.type: Easing.InQuad
    }
  }

  Component.onCompleted: {
    loadSettingsProc.running = true
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\uE863"
    fontSize: Style.bar.iconFont * 1.8
    opticalSize: Style.bar.iconCanvas * 1.6
    slotSize: Style.bar.iconSlot + Style.space(5)
    tooltipText: root.scanError !== "" ? "OpenWrt: " + root.scanError : "OpenWrt Router (" + root.routerHost + ")"
    onPressed: function(b) {
      root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(root.contentHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: intervalDropdown.popupOpen || root.fieldEditing || root.credModalOpen || root.rebootConfirmOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      ConfirmDialog {
        id: rebootConfirm
        anchors.fill: parent
        opened: root.rebootConfirmOpen
        z: 20
        message: "Are you sure you want to reboot the OpenWrt router at " + root.routerHost + "?"
        confirmText: "Reboot"
        cancelText: "Cancel"
        onCanceled: root.rebootConfirmOpen = false
        onConfirmed: {
          root.rebootConfirmOpen = false
          root.rebootRouter()
        }
      }

      Rectangle {
        id: credModal
        visible: root.credModalOpen
        anchors.fill: parent
        z: 30
        color: Util.alpha(root.foreground, 0.95)
        radius: Style.cornerRadius

        Column {
          anchors.centerIn: parent
          width: parent.width - Style.space(32)
          spacing: Style.space(12)

          Text {
            text: "Router Credentials"
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          Text {
            text: "Stored securely in system keyring (secret-tool)"
            color: Util.alpha(root.bar.foreground, 0.7)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }

          Row {
            spacing: Style.space(8)
            Text {
              width: Style.space(70)
              text: "Username"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              anchors.verticalCenter: parent.verticalCenter
            }
            Rectangle {
              width: Style.space(200)
              height: Style.space(28)
              radius: Style.cornerRadius * 0.5
              color: Util.alpha(root.foreground, 0.1)
              TextInput {
                id: userIn
                anchors.fill: parent
                anchors.margins: Style.space(4)
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                text: root.routerUser
                selectByMouse: true
                verticalAlignment: Text.AlignVCenter
                onActiveFocusChanged: root.fieldEditing = activeFocus
              }
            }
          }

          Row {
            spacing: Style.space(8)
            Text {
              width: Style.space(70)
              text: "Password"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              anchors.verticalCenter: parent.verticalCenter
            }
            Rectangle {
              width: Style.space(200)
              height: Style.space(28)
              radius: Style.cornerRadius * 0.5
              color: Util.alpha(root.foreground, 0.1)
              TextInput {
                id: passIn
                anchors.fill: parent
                anchors.margins: Style.space(4)
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                echoMode: TextInput.Password
                selectByMouse: true
                verticalAlignment: Text.AlignVCenter
                onActiveFocusChanged: root.fieldEditing = activeFocus
              }
            }
          }

          Row {
            spacing: Style.space(12)
            anchors.horizontalCenter: parent.horizontalCenter

            Button {
              text: "Save to Keyring"
              onClicked: {
                root.credModalOpen = false
                root.saveCredentials(userIn.text, passIn.text)
              }
            }

            Button {
              text: "Cancel"
              onClicked: root.credModalOpen = false
            }
          }
        }
      }

      Column {
        anchors.fill: parent
        anchors.margins: Style.space(10)
        spacing: Style.space(8)

        // Hero Section
        Item {
          width: parent.width
          height: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroCount.implicitHeight)

          Text {
            id: heroIcon
    text: "\uE863"
            color: root.scanError !== "" ? Qt.rgba(0.9, 0.3, 0.3, 1) : root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.space(28)
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(10)
            anchors.right: heroCount.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              width: parent.width
              elide: Text.ElideRight
              text: root.boardName !== "" ? root.boardName + " (" + root.routerHost + ")" : "OpenWrt Router"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }

            Text {
              id: heroStatus
              width: parent.width
              elide: Text.ElideRight
              text: root.scanError !== "" ? root.scanError : root.quirkyPhrase
              color: root.scanError !== "" ? Qt.rgba(0.9, 0.3, 0.3, 1) : Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
            }
          }

          Item { anchors.fill: parent }

          Column {
            id: heroCount
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter

            Text {
              text: root.wanUp ? (root.wanIp || "UP") : "DOWN"
              color: root.wanUp ? Qt.rgba(0.2, 0.8, 0.4, 1) : Qt.rgba(0.9, 0.3, 0.3, 1)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
              horizontalAlignment: Text.AlignRight
            }

            Text {
              text: root.uptimeSec > 0 ? "up " + root.formatDuration(root.uptimeSec) : "last " + root.ago(root.lastScan, root.clockTick)
              color: Util.alpha(root.bar.foreground, 0.6)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              horizontalAlignment: Text.AlignRight
            }
          }
        }

        // Tabs Row
        Row {
          width: parent.width
          height: Style.space(24)
          spacing: Style.space(4)

          Repeater {
            model: ["All", "System", "WAN", "Wireless", "Clients", "Log"]
            delegate: Rectangle {
              readonly property string tKey: modelData.toLowerCase() === "all" ? "" : modelData.toLowerCase()
              width: tabLbl.implicitWidth + Style.space(16)
              height: parent.height
              radius: Style.cornerRadius * 0.5
              color: root.tagFilter === tKey
                ? Util.alpha(root.bar.foreground, 0.25)
                : Util.alpha(root.foreground, 0.06)
              border.width: 1
              border.color: root.tagFilter === tKey
                ? root.bar.foreground
                : Util.alpha(root.bar.foreground, 0.2)

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.tagFilter = tKey
              }

              Text {
                id: tabLbl
                anchors.centerIn: parent
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                text: modelData
              }
            }
          }
        }

        // Main Content Area
        Column {
          width: parent.width
          spacing: Style.space(8)

          // ---- Status Overview (All / start page) ----
          Column {
            width: parent.width
            spacing: Style.space(8)
            visible: root.tagFilter === ""

            // Memory graph card
            Rectangle {
              width: parent.width
              height: Style.space(140)
              radius: Style.cornerRadius
              color: Util.alpha(root.foreground, 0.06)
              border.width: 1
              border.color: Util.alpha(root.foreground, 0.10)

              Column {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(6)

                Row {
                  width: parent.width
                  spacing: Style.space(8)
                  Text {
                    text: "Memory"
                    color: root.bar.foreground
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                  Item { width: 1; height: 1 }
                  Text {
                    text: root.memoryPct + "%  ·  " + root.memoryText
                    color: Util.alpha(root.bar.foreground, 0.6)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                Item {
                  id: memSpark
                  width: parent.width
                  height: Style.space(96)
                  clip: true

                  Repeater {
                    model: memoryHistModel
                    delegate: Rectangle {
                      required property int index
                      required property real n
                      readonly property real barW: memSpark.width / Math.max(1, memoryHistModel.count)
                      x: index * barW
                      y: memSpark.height - height
                      width: barW
                      height: Math.max(1, memSpark.height * Math.max(0.02, n / 100))
                      color: Util.alpha(root.bar.foreground, 0.7)
                    }
                  }
                }
              }
            }

            // Load graph card
            Rectangle {
              width: parent.width
              height: Style.space(140)
              radius: Style.cornerRadius
              color: Util.alpha(root.foreground, 0.06)
              border.width: 1
              border.color: Util.alpha(root.foreground, 0.10)

              Column {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(6)

                Row {
                  width: parent.width
                  spacing: Style.space(8)
                  Text {
                    text: "Load"
                    color: root.bar.foreground
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                  Item { width: 1; height: 1 }
                  Text {
                    text: root.loadAvg
                    color: Util.alpha(root.bar.foreground, 0.6)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                Item {
                  id: loadSpark
                  width: parent.width
                  height: Style.space(96)
                  clip: true

                  Repeater {
                    model: loadHistModel
                    delegate: Rectangle {
                      required property int index
                      required property real n
                      readonly property real barW: loadSpark.width / Math.max(1, loadHistModel.count)
                      x: index * barW
                      y: loadSpark.height - height
                      width: barW
                      height: Math.max(1, loadSpark.height * Math.max(0.02, n / 100))
                      color: Util.alpha(root.bar.foreground, 0.7)
                    }
                  }
                }
              }
            }

            // WAN traffic graph card (inbound / outbound)
            Rectangle {
              width: parent.width
              height: Style.space(140)
              radius: Style.cornerRadius
              color: Util.alpha(root.foreground, 0.06)
              border.width: 1
              border.color: Util.alpha(root.foreground, 0.10)

              Column {
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(4)

                Row {
                  width: parent.width
                  spacing: Style.space(8)
                  Text {
                    text: "WAN traffic"
                    color: root.bar.foreground
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                  Item { width: 1; height: 1 }
                  Text {
                    text: root.formatBytes(root.wanTrafficRate) + "/s"
                    color: Util.alpha(root.bar.foreground, 0.6)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                // Inbound (RX) band
                Row {
                  width: parent.width
                  height: Style.space(40)
                  spacing: Style.space(8)
                  Text {
                    id: rxLbl
                    text: "\u25B2 In " + root.formatBytes(root.wanRxRate) + "/s"
                    color: "lightgreen"
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    verticalAlignment: Text.AlignVCenter
                  }
                  Item {
                    id: rxSpark
                    width: parent.width - (rxLbl.implicitWidth + Style.space(8))
                    height: parent.height
                    clip: true
                    Repeater {
                      model: wanRxHistModel
                      delegate: Rectangle {
                        required property int index
                        required property real n
                        readonly property real barW: rxSpark.width / Math.max(1, wanRxHistModel.count)
                        x: index * barW
                        y: rxSpark.height - height
                        width: barW
                        height: Math.max(1, rxSpark.height * Math.max(0.03, n / 100))
                        color: Util.alpha("lightgreen", 0.8)
                      }
                    }
                  }
                }

                // Outbound (TX) band
                Row {
                  width: parent.width
                  height: Style.space(40)
                  spacing: Style.space(8)
                  Text {
                    id: txLbl
                    text: "\u25BC Out " + root.formatBytes(root.wanTxRate) + "/s"
                    color: "lightyellow"
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    verticalAlignment: Text.AlignVCenter
                  }
                  Item {
                    id: txSpark
                    width: parent.width - (txLbl.implicitWidth + Style.space(8))
                    height: parent.height
                    clip: true
                    Repeater {
                      model: wanTxHistModel
                      delegate: Rectangle {
                        required property int index
                        required property real n
                        readonly property real barW: txSpark.width / Math.max(1, wanTxHistModel.count)
                        x: index * barW
                        y: txSpark.height - height
                        width: barW
                        height: Math.max(1, txSpark.height * Math.max(0.03, n / 100))
                        color: Util.alpha("lightyellow", 0.8)
                      }
                    }
                  }
                }
              }
            }
          }

          // System Card
          Rectangle {
            visible: root.tagFilter === "system"
            width: parent.width
            height: Style.space(175)
            radius: Style.cornerRadius
            color: Util.alpha(root.foreground, 0.06)
            border.width: 1
            border.color: Util.alpha(root.foreground, 0.10)

            Column {
              anchors.fill: parent
              anchors.margins: Style.space(8)
              spacing: Style.space(2)

              Text {
                text: "SYSTEM STATUS"
                color: Util.alpha(root.bar.foreground, 0.6)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              Text {
                text: "Model: " + (root.boardModel || "OpenWrt Router")
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
                font.bold: true
              }

              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  width: Style.space(60)
                  color: Util.alpha(root.bar.foreground, 0.55)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: "Release"
                }
                Text {
                  width: parent.width - Style.space(60) - parent.spacing
                  elide: Text.ElideRight
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: root.boardRelease || "N/A"
                }
              }

              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  width: Style.space(60)
                  color: Util.alpha(root.bar.foreground, 0.55)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: "Kernel"
                }
                Text {
                  width: parent.width - Style.space(60) - parent.spacing
                  elide: Text.ElideRight
                  color: Util.alpha(root.bar.foreground, 0.85)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: root.boardKernel || "N/A"
                }
              }

              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  width: Style.space(60)
                  color: Util.alpha(root.bar.foreground, 0.55)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: "Memory"
                }
                Text {
                  width: parent.width - Style.space(60) - parent.spacing
                  elide: Text.ElideRight
                  color: root.memoryText !== "" ? root.memColor(root.memoryPct) : Util.alpha(root.bar.foreground, 0.85)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: root.memoryText !== ""
                  text: root.memoryText !== "" ? root.memoryText + "  (" + root.memoryPct + "%)" : "N/A"
                }
              }

              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  width: Style.space(60)
                  color: Util.alpha(root.bar.foreground, 0.55)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: "Load"
                }
                Text {
                  width: parent.width - Style.space(60) - parent.spacing
                  elide: Text.ElideRight
                  color: root.loadColor(root.load1)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  text: root.loadAvg || "N/A"
                }
              }

              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  width: Style.space(60)
                  color: Util.alpha(root.bar.foreground, 0.55)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: "Uptime"
                }
                Text {
                  width: parent.width - Style.space(60) - parent.spacing
                  elide: Text.ElideRight
                  color: Util.alpha(root.bar.foreground, 0.9)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  text: root.formatDuration(root.uptimeSec)
                }
              }
            }
          }

          // WAN Card
          Rectangle {
            visible: root.tagFilter === "wan"
            width: parent.width
            height: root.tagFilter === "wan" ? Style.space(140) : Style.space(80)
            radius: Style.cornerRadius
            color: Util.alpha(root.foreground, 0.06)
            border.width: 1
            border.color: Util.alpha(root.foreground, 0.10)

            Column {
              anchors.fill: parent
              anchors.margins: Style.space(8)
              spacing: Style.space(4)

              Item {
                width: parent.width
                height: Style.space(20)
                Text {
                  text: "WAN INTERFACE (" + (root.wanDevice || "wan") + ")"
                  color: Util.alpha(root.bar.foreground, 0.6)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  text: root.wanUp ? "CONNECTED" : "DISCONNECTED"
                  color: root.wanUp ? Qt.rgba(0.2, 0.8, 0.4, 1) : Qt.rgba(0.9, 0.3, 0.3, 1)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              Text {
                text: "IP Address: " + (root.wanIp || "None") + "   ·   WAN Uptime: " + root.formatDuration(root.wanUptimeSec)
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Text {
                text: "Traffic: RX " + root.formatBytes(root.wanRxBytes) + "   ·   TX " + root.formatBytes(root.wanTxBytes)
                color: Util.alpha(root.bar.foreground, 0.8)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          // Wireless Radios Section
          Column {
            visible: root.tagFilter === "wireless"
            width: parent.width
            spacing: Style.space(4)

            Repeater {
              model: radiosModel
              delegate: Rectangle {
                readonly property color statusColor: disabled ? "#e06c6c" : "#7fd1a0"
                width: parent.width
                height: Style.space(64)
                radius: Style.cornerRadius
                color: Util.alpha(root.foreground, 0.06)
                border.width: 1
                border.color: Util.alpha(root.foreground, 0.10)

                Row {
                  anchors.fill: parent
                  anchors.margins: Style.space(8)
                  spacing: Style.space(8)

                  // Color-coded status indicator
                  Rectangle {
                    width: Style.space(8)
                    height: Style.space(30)
                    radius: Style.cornerRadius * 0.5
                    color: statusColor
                    anchors.verticalCenter: parent.verticalCenter
                  }

                  Column {
                    width: parent.width - Style.space(8) - parent.spacing - actionBtn.width - parent.spacing
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(3)

                    Text {
                      width: parent.width
                      elide: Text.ElideRight
                      color: disabled ? Util.alpha(root.bar.foreground, 0.55) : root.bar.foreground
                      font.family: root.bar.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: true
                      text: ssid
                    }

                    Row {
                      width: parent.width
                      spacing: Style.space(10)

                      Text {
                        color: Util.alpha(root.bar.foreground, 0.7)
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        text: "Ch " + channel + " · " + band
                      }

                      Text {
                        color: "#8ecae6"
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        text: (clients > 0 ? "● " : "○ ") + clients + " client" + (clients === 1 ? "" : "s")
                      }
                    }
                  }

                  Button {
                    id: actionBtn
                    width: Style.space(64)
                    height: Style.space(26)
                    anchors.verticalCenter: parent.verticalCenter
                    text: disabled ? "Enable" : "Disable"
                    fontSize: Style.font.caption
                    onClicked: root.toggleWifi(radio, disabled)
                  }
                }
              }
            }
          }

          // Clients Section
          Column {
            visible: root.tagFilter === "clients"
            width: parent.width
            spacing: Style.space(4)

            // Search input when in Clients tab
            Rectangle {
              visible: root.tagFilter === "clients"
              width: parent.width
              height: Style.space(30)
              radius: Style.cornerRadius * 0.8
              color: Util.alpha(root.foreground, 0.08)
              border.width: 1
              border.color: searchIn.activeFocus ? root.bar.foreground : Util.alpha(root.foreground, 0.15)

              TextInput {
                id: searchIn
                anchors.fill: parent
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                verticalAlignment: Text.AlignVCenter
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                text: root.searchFilter
                onTextChanged: root.searchFilter = text
                onActiveFocusChanged: root.fieldEditing = activeFocus
              }
            }

            Flickable {
              width: parent.width
              height: root.listViewportHeight
              clip: true
              contentHeight: filteredClientsModel.count * root.rowHeight
              flickableDirection: Flickable.VerticalFlick
              boundsBehavior: Flickable.StopAtBounds

              Column {
                width: parent.width
                spacing: 0

                Repeater {
                  model: filteredClientsModel
                  delegate: Rectangle {
                    required property int index
                    required property string ip
                    required property string mac
                    required property string name
                    required property int expiry

                    width: parent.width
                    height: root.rowHeight
                    radius: Style.cornerRadius
                    color: cHovered ? Util.alpha(root.foreground, 0.16) : Util.alpha(root.foreground, 0.06)
                    border.width: 1
                    border.color: Util.alpha(root.foreground, 0.10)

                    property bool cHovered: false

                    MouseArea {
                      anchors.fill: parent
                      hoverEnabled: true
                      onContainsMouseChanged: parent.cHovered = containsMouse
                    }

                    Column {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(10)
                      anchors.rightMargin: Style.space(8)
                      anchors.topMargin: Style.space(7)
                      anchors.bottomMargin: Style.space(7)
                      spacing: Style.space(4)

                      // Header: device name, elided
                      Text {
                        width: parent.width
                        elide: Text.ElideRight
                        color: root.bar.foreground
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        font.bold: true
                        text: name !== "" ? name : ip
                      }

                      // IP row: label + value + copy button
                      Row {
                        width: parent.width
                        spacing: Style.space(5)

                        Text {
                          width: Style.space(34)
                          color: Util.alpha(root.bar.foreground, 0.55)
                          font.family: root.bar.fontFamily
                          font.pixelSize: Style.font.caption
                          verticalAlignment: Text.AlignVCenter
                          text: "IP"
                        }
                        Text {
                          width: parent.width - Style.space(34) - ipCopyBtn.width - parent.spacing * 2
                          elide: Text.ElideRight
                          verticalAlignment: Text.AlignVCenter
                          color: root.bar.foreground
                          font.family: root.bar.fontFamily
                          font.pixelSize: Style.font.caption
                          text: ip
                        }
                        Button {
                          id: ipCopyBtn
                          text: "copy"
                          height: Style.space(20)
                          horizontalPadding: Style.space(6)
                          fontSize: Style.font.caption
                          onClicked: root.copyText(ip)
                        }
                      }

                      // MAC row: label + value + copy button
                      Row {
                        width: parent.width
                        spacing: Style.space(5)

                        Text {
                          width: Style.space(34)
                          color: Util.alpha(root.bar.foreground, 0.55)
                          font.family: root.bar.fontFamily
                          font.pixelSize: Style.font.caption
                          verticalAlignment: Text.AlignVCenter
                          text: "MAC"
                        }
                        Text {
                          width: parent.width - Style.space(34) - macCopyBtn.width - parent.spacing * 2
                          elide: Text.ElideMiddle
                          verticalAlignment: Text.AlignVCenter
                          color: Util.alpha(root.bar.foreground, 0.85)
                          font.family: root.bar.fontFamily
                          font.pixelSize: Style.font.caption
                          text: mac
                        }
                        Button {
                          id: macCopyBtn
                          text: "copy"
                          height: Style.space(20)
                          horizontalPadding: Style.space(6)
                          fontSize: Style.font.caption
                          onClicked: root.copyText(mac)
                        }
                      }
                    }
                  }
                }
              }
            }
          }

          // Log Section
          Column {
            visible: root.tagFilter === "log"
            width: parent.width
            spacing: Style.space(6)

            Row {
              width: parent.width
              spacing: Style.space(8)
              Text {
                text: "SYSTEM LOG"
                color: Util.alpha(root.bar.foreground, 0.6)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
              Item { width: 1; height: 1 }
              Text {
                text: root.logFetching ? "Reading..." : logModel.count + " lines"
                color: Util.alpha(root.bar.foreground, 0.6)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Flickable {
              id: logScroll
              width: parent.width
              height: Style.space(320)
              clip: true
              contentHeight: logModel.count * logRowH
              flickableDirection: Flickable.VerticalFlick
              boundsBehavior: Flickable.StopAtBounds

              Column {
                width: parent.width
                spacing: 0

                Repeater {
                  model: logModel
                  delegate: Rectangle {
                    required property int index
                    required property string text
                    required property string severity
                    width: parent.width
                    height: logRowH
                    color: index % 2 === 0 ? Util.alpha(root.foreground, 0.04) : Util.alpha(root.foreground, 0.06)

                    Text {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(8)
                      anchors.rightMargin: Style.space(8)
                      verticalAlignment: Text.AlignVCenter
                      elide: Text.ElideRight
                      color: root.logColor(severity)
                      font.family: root.bar.fontFamily
                      font.pixelSize: Style.font.caption
                      text: model.text
                    }
                  }
                }
              }
            }
          }
        }

        // Bottom Bar
        Column {
          width: parent.width
          spacing: Style.space(6)

          // Row 1: primary actions
          Row {
            width: parent.width
            height: Style.space(34)
            spacing: Style.space(6)

            Button {
              id: fetchBtn
              text: root.scanning ? "Polling..." : "Refresh"
              enabled: !root.scanning
              width: Style.space(92)
              height: parent.height
              onClicked: root.runFetch()
            }

            Button {
              text: "Credentials"
              height: parent.height
              width: parent.width - fetchBtn.width - parent.spacing
              onClicked: root.credModalOpen = true
            }
          }

          // Row 2: reboot, notify toggle, interval
          Row {
            width: parent.width
            height: Style.space(34)
            spacing: Style.space(6)

            Button {
              text: "Reboot"
              height: parent.height
              width: Style.space(64)
              onClicked: root.rebootConfirmOpen = true
            }

            Toggle {
              id: notifyTgl
              label: "notify"
              checked: root.notifyNewClients
              width: Style.space(78)
              height: parent.height
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              titleSize: Style.font.caption
              onClicked: {
                root.notifyNewClients = !root.notifyNewClients
                root.saveSettings()
              }
            }

            Item {
              width: Math.max(0, parent.width - Style.space(64) - notifyTgl.width - intervalDropdown.width - parent.spacing * 2)
              height: 1
            }

            Dropdown {
              id: intervalDropdown
              label: ""
              showLabel: false
              width: Style.space(95)
              height: parent.height
              options: [
                { value: "3", label: "3 s" },
                { value: "15", label: "15 s" },
                { value: "30", label: "30 s" },
                { value: "60", label: "1 min" },
                { value: "120", label: "2 min" }
              ]
              value: String(root.scanIntervalSec)
              onChanged: function(v) {
                root.scanIntervalSec = parseInt(v)
                scanTimer.interval = root.scanIntervalSec * 1000
                root.saveSettings()
              }
            }
          }
        }
      }
    }
  }
}
