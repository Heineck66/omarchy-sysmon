import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "github.heineck66.omasys"

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property int sampleCount: Math.round(Model.clampNumber(setting("sampleCount", 16), 16, 6, 32))
  readonly property int sampleInterval: Math.round(Model.clampNumber(setting("sampleInterval", 1000), 1000, 250, 10000))
  readonly property bool showTotal: setting("showTotal", false) === true
  readonly property bool showRamBar: setting("showRamBar", true) !== false
  readonly property bool includeIoWait: setting("includeIoWait", false) === true
  readonly property real cpuWarnPercent: Model.clampNumber(setting("cpuWarnPercent", 75), 75, 10, 99)
  readonly property real cpuUrgentPercent: Model.clampNumber(setting("cpuUrgentPercent", 90), 90, cpuWarnPercent, 100)
  readonly property real ramWarnPercent: Model.clampNumber(setting("ramWarnPercent", 80), 80, 10, 99)
  readonly property real ramUrgentPercent: Model.clampNumber(setting("ramUrgentPercent", 90), 90, ramWarnPercent, 100)
  readonly property bool historyEnabled: setting("historyEnabled", true) !== false
  readonly property int historyDays: Math.round(Model.clampNumber(setting("historyDays", 7), 7, 1, 90))
  readonly property int historyIntervalSec: Math.round(Model.clampNumber(setting("historyIntervalSec", 60), 60, 15, 300))

  readonly property int barWidth: 3
  readonly property int barGap: 1
  readonly property int barRadius: Style.cornerRadius > 0 ? 1 : 0
  readonly property string detailsScriptPath: Model.localPath(Qt.resolvedUrl("details.sh"))
  readonly property string historyScriptPath: Model.localPath(Qt.resolvedUrl("history.sh"))

  property real cpuPercent: 0
  property real peakCorePercent: 0
  property bool cpuReady: false
  property var corePercents: []
  property var prevCores: []
  property int prevIdle: -1
  property int prevTotal: -1
  property var samples: []

  property real memUsedKb: -1
  property real memTotalKb: -1
  property real ramPercent: 0
  property real swapUsedKb: 0
  property real swapTotalKb: 0
  property real swapPercent: 0
  property string ramLabel: ""
  property string ramDetailLabel: ""
  property string swapDetailLabel: ""

  property string loadAvg: ""
  property real cpuTempC: -1
  property var topCpu: []
  property var topRam: []
  property var topBoth: []
  property bool detailsLoaded: false

  property bool popupOpen: false
  property string processTab: "cpu"
  property string timeRange: "now"
  property var historyMeta: ({ samples: 0, observedSec: 0, avgSysCpuPct: 0, avgMemUsedKb: 0, avgMemTotalKb: 0, oldestTs: 0, newestTs: 0 })
  property var historyCpu: []
  property var historyRam: []
  property var historyBoth: []
  property bool historyLoaded: false
  property bool historyQueryPending: false
  property bool clearArmed: false

  readonly property var availableRanges: Model.historyRanges(historyDays, historyEnabled)
  readonly property int selectedWindowSec: {
    for (var i = 0; i < availableRanges.length; i++) {
      if (availableRanges[i].id === timeRange) return availableRanges[i].windowSec
    }
    return 0
  }

  readonly property color fg: bar ? bar.barForeground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color warning: Commons.Color.warning
  readonly property color track: Util.alpha(fg, 0.14)
  readonly property color popupFg: Commons.Color.popups.text
  readonly property color popupMuted: Util.alpha(popupFg, 0.62)
  readonly property color popupTrack: Util.alpha(popupFg, 0.12)

  readonly property string cpuState: Model.pressureState(cpuPercent, cpuWarnPercent, cpuUrgentPercent)
  readonly property string ramState: Model.pressureState(ramPercent, ramWarnPercent, ramUrgentPercent)
  readonly property color cpuAccentColor: cpuState === "urgent" ? urgent : (cpuState === "warn" ? warning : fg)
  readonly property color ramColor: ramState === "urgent" ? urgent : (ramState === "warn" ? warning : fg)
  readonly property color popupCpuColor: cpuState === "urgent" ? urgent : (cpuState === "warn" ? warning : popupFg)
  readonly property color popupRamColor: ramState === "urgent" ? urgent : (ramState === "warn" ? warning : popupFg)
  readonly property color activeShareColor: processTab === "cpu"
    ? (cpuState === "normal" ? Util.alpha(popupFg, 0.55) : popupCpuColor)
    : (processTab === "ram"
        ? (ramState === "normal" ? Util.alpha(popupFg, 0.55) : popupRamColor)
        : Util.alpha(popupFg, 0.55))

  readonly property int chartInnerWidth: sampleCount * barWidth + (sampleCount - 1) * barGap

  readonly property string tooltipText: {
    if (popupOpen) return ""
    var cpu = cpuReady ? Math.round(cpuPercent) + "%" : "…"
    if (cpuReady && peakCorePercent >= cpuPercent + 15)
      cpu += " (" + strings.t("peak").arg(Math.round(peakCorePercent)) + ")"
    var ram = ramDetailLabel !== ""
      ? ramDetailLabel + " (" + Math.round(ramPercent) + "%)"
      : "…"
    var lines = [strings.t("cpu") + " " + cpu, strings.t("tabRam") + " " + ram]
    if (swapTotalKb > 0 && swapUsedKb > 0)
      lines.push(strings.t("swap") + " " + swapDetailLabel)
    lines.push(strings.t("tooltipHint"))
    return lines.join("\n")
  }

  function initSamples() {
    var arr = []
    for (var i = 0; i < root.sampleCount; i++) arr.push(0)
    root.samples = arr
  }

  function barColorFor(fraction, recency) {
    var pct = fraction * 100
    if (pct >= root.cpuUrgentPercent) return root.urgent
    if (pct >= root.cpuWarnPercent) return root.warning
    var baseAlpha = pct >= 50 ? 0.85 : 0.52
    return Util.alpha(root.fg, baseAlpha * recency)
  }

  function popupBarColorFor(pct) {
    if (pct >= root.cpuUrgentPercent) return root.urgent
    if (pct >= root.cpuWarnPercent) return root.warning
    return Util.alpha(root.popupFg, pct >= 50 ? 0.88 : 0.50)
  }

  function refreshBar() {
    statFile.reload()
    meminfoFile.reload()
    if (root.popupOpen) loadavgFile.reload()
  }

  function refreshDetails() {
    if (!root.popupOpen) return
    loadavgFile.reload()
    if (!detailsProc.running && root.detailsScriptPath !== "") detailsProc.running = true
  }

  function recordHistory() {
    if (!root.historyEnabled || root.historyScriptPath === "") return
    if (historyRecordProc.running) return
    historyRecordProc.command = [
      "bash",
      root.historyScriptPath,
      "record",
      String(root.historyIntervalSec),
      String(root.historyDays)
    ]
    historyRecordProc.running = true
  }

  function refreshHistory() {
    if (!root.popupOpen || root.timeRange === "now" || !root.historyEnabled) return
    if (root.historyScriptPath === "" || root.selectedWindowSec <= 0) return
    if (historyQueryProc.running) {
      historyQueryPending = true
      return
    }
    historyQueryPending = false
    historyQueryProc.command = [
      "bash",
      root.historyScriptPath,
      "query",
      String(root.selectedWindowSec),
      "6"
    ]
    historyQueryProc.running = true
  }

  function selectTimeRange(rangeId) {
    if (timeRange === rangeId) return
    timeRange = rangeId
    clearArmed = false
    clearResetTimer.stop()
    if (rangeId === "now") {
      refreshDetails()
    } else {
      historyLoaded = false
      refreshHistory()
    }
  }

  function rangeLabel(rangeObj) {
    if (!rangeObj) return ""
    if (rangeObj.labelKey === "rangeDays") return strings.t("rangeDays").arg(rangeObj.days)
    return strings.t(rangeObj.labelKey)
  }

  function handleClearClick() {
    if (!clearArmed) {
      clearArmed = true
      clearResetTimer.restart()
      return
    }
    clearArmed = false
    clearResetTimer.stop()
    if (!historyClearProc.running && root.historyScriptPath !== "") {
      historyClearProc.command = ["bash", root.historyScriptPath, "clear"]
      historyClearProc.running = true
    }
  }

  function close() {
    clearArmed = false
    clearResetTimer.stop()
    popupOpen = false
  }

  function togglePopup() {
    if (popupOpen) {
      popupOpen = false
      return
    }
    if (ramState !== "normal" && cpuState === "normal") processTab = "ram"
    else if (cpuState !== "normal" && ramState === "normal") processTab = "cpu"
    popupOpen = true
  }

  function openBtop() {
    if (root.bar) root.bar.run("omarchy-launch-or-focus-tui btop")
  }

  function pushSample(value) {
    var next = root.samples.slice()
    while (next.length < root.sampleCount) next.unshift(0)
    while (next.length > root.sampleCount) next.shift()
    if (next.length >= root.sampleCount) next.shift()
    next.push(Util.clamp(value, 0, 1))
    root.samples = next
  }

  function ingestStat(raw) {
    var parsed = Model.parseProcStat(raw, root.includeIoWait)
    if (parsed.aggregate.idle < 0 || parsed.aggregate.total < 0) return

    var percent = Model.cpuPercent(prevIdle, prevTotal, parsed.aggregate.idle, parsed.aggregate.total)
    var coreResult = Model.computeCorePercents(prevCores, parsed.cores)

    prevIdle = parsed.aggregate.idle
    prevTotal = parsed.aggregate.total
    prevCores = parsed.cores

    if (percent < 0) return

    cpuPercent = percent
    if (coreResult.percents.length > 0) {
      corePercents = coreResult.percents
      peakCorePercent = coreResult.peak
    }
    cpuReady = true
    pushSample(percent / 100)
  }

  function ingestMeminfo(raw) {
    var mem = Model.parseProcMeminfo(raw)
    if (mem.usedKb < 0 || mem.totalKb <= 0) return
    memUsedKb = mem.usedKb
    memTotalKb = mem.totalKb
    ramPercent = mem.ramPercent
    swapUsedKb = mem.swapUsedKb
    swapTotalKb = mem.swapTotalKb
    swapPercent = mem.swapPercent
    ramLabel = Model.formatRam(mem.usedKb, mem.totalKb, root.showTotal)
    ramDetailLabel = Model.formatRamPair(mem.usedKb, mem.totalKb)
    swapDetailLabel = mem.swapTotalKb > 0 ? Model.formatRamPair(mem.swapUsedKb, mem.swapTotalKb) : ""
  }

  function ingestDetails(raw) {
    var parsed = Model.parseDetails(raw)
    cpuTempC = parsed.tempC
    topCpu = parsed.topCpu
    topRam = parsed.topRam
    topBoth = parsed.topBoth
    detailsLoaded = true
  }

  function ingestHistory(raw) {
    var parsed = Model.parseHistory(raw, strings.t("peakShort"))
    historyMeta = parsed.meta
    historyCpu = parsed.topCpu
    historyRam = parsed.topRam
    historyBoth = parsed.topBoth
    historyLoaded = true
  }

  onAvailableRangesChanged: {
    var found = false
    for (var i = 0; i < availableRanges.length; i++) {
      if (availableRanges[i].id === timeRange) {
        found = true
        break
      }
    }
    if (!found) {
      timeRange = "now"
      clearArmed = false
      clearResetTimer.stop()
    }
  }

  onShowTotalChanged: {
    if (memUsedKb >= 0 && memTotalKb > 0)
      ramLabel = Model.formatRam(memUsedKb, memTotalKb, root.showTotal)
  }

  onSampleCountChanged: {
    var next = root.samples.slice()
    while (next.length < root.sampleCount) next.unshift(0)
    while (next.length > root.sampleCount) next.shift()
    root.samples = next
  }

  onPopupOpenChanged: {
    if (popupOpen) {
      refreshDetails()
      if (timeRange !== "now") refreshHistory()
    } else {
      clearArmed = false
      clearResetTimer.stop()
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component.onCompleted: {
    initSamples()
    refreshBar()
  }

  Timer {
    interval: root.cpuReady ? root.sampleInterval : 400
    running: true
    repeat: true
    triggeredOnStart: false
    onTriggered: root.refreshBar()
  }

  Timer {
    interval: 2000
    running: root.popupOpen
    repeat: true
    triggeredOnStart: false
    onTriggered: root.refreshDetails()
  }

  Timer {
    id: historySeedTimer
    interval: 5000
    running: root.historyEnabled
    repeat: false
    onTriggered: root.recordHistory()
  }

  Timer {
    id: historyRecordTimer
    interval: root.historyIntervalSec * 1000
    running: root.historyEnabled
    repeat: true
    triggeredOnStart: false
    onTriggered: root.recordHistory()
  }

  Timer {
    id: clearResetTimer
    interval: 4000
    running: false
    repeat: false
    onTriggered: root.clearArmed = false
  }

  FileView {
    id: statFile
    path: "/proc/stat"
    printErrors: false
    onLoaded: root.ingestStat(text())
  }

  FileView {
    id: meminfoFile
    path: "/proc/meminfo"
    printErrors: false
    onLoaded: root.ingestMeminfo(text())
  }

  FileView {
    id: loadavgFile
    path: "/proc/loadavg"
    printErrors: false
    onLoaded: root.loadAvg = Model.parseLoadAvg(text())
  }

  Process {
    id: detailsProc
    command: ["bash", root.detailsScriptPath]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.ingestDetails(text)
    }
  }

  Process {
    id: historyRecordProc
    running: false
    command: []
    onExited: function() {
      if (root.popupOpen && root.timeRange !== "now") root.refreshHistory()
    }
  }

  Process {
    id: historyQueryProc
    running: false
    command: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.ingestHistory(text)
    }
    onExited: function() {
      if (root.historyQueryPending) {
        root.historyQueryPending = false
        root.refreshHistory()
      }
    }
  }

  Process {
    id: historyClearProc
    running: false
    command: []
    onExited: function() {
      root.historyMeta = { samples: 0, observedSec: 0, avgSysCpuPct: 0, avgMemUsedKb: 0, avgMemTotalKb: 0, oldestTs: 0, newestTs: 0 }
      root.historyCpu = []
      root.historyRam = []
      root.historyBoth = []
      root.historyLoaded = true
      root.clearArmed = false
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelVisible: false
    hasVisualContent: true
    horizontalMargin: 7
    verticalPadding: 6
    fixedWidth: vertical ? -1 : content.implicitWidth + scaledHorizontalMargin * 2
    fixedHeight: vertical ? content.implicitHeight + scaledVerticalPadding * 2 : -1
    tooltipText: root.tooltipText
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.close()
        root.openBtop()
      } else if (mouseButton === Qt.LeftButton) {
        root.togglePopup()
      }
    }

    Item {
      id: content
      anchors.centerIn: parent
      scale: button.pressScale
      implicitWidth: root.vertical ? verticalLayout.implicitWidth : layout.implicitWidth
      implicitHeight: root.vertical ? verticalLayout.implicitHeight : layout.implicitHeight

      readonly property int rowHeight: Math.max(Style.bar.iconCanvas, Style.font.body)

      component PlainBarText: Text {
        textFormat: Text.PlainText
        color: root.fg
        font.family: button.fontFamily
        font.pixelSize: Style.font.body
        renderType: Text.NativeRendering
        height: content.rowHeight
        verticalAlignment: Text.AlignVCenter
      }

      component MeterIcon: Item {
        property string text: ""
        property color iconColor: root.fg
        implicitWidth: Style.bar.iconCanvas
        implicitHeight: Style.bar.iconCanvas
        width: implicitWidth
        height: implicitHeight

        OpticalGlyph {
          anchors.fill: parent
          text: parent.text
          fontFamily: button.fontFamily
          fontSize: Style.bar.iconFont
          color: parent.iconColor
        }
      }

      PlainBarText {
        id: ramWidthProbe
        visible: false
        text: Model.ramProbeText(root.memTotalKb, root.showTotal)
      }

      Row {
        id: layout
        visible: !root.vertical
        height: content.rowHeight
        spacing: Style.space(8)
        anchors.centerIn: parent

        Row {
          spacing: Style.space(4)
          height: content.rowHeight

          MeterIcon {
            text: ""
            iconColor: root.cpuAccentColor
            anchors.verticalCenter: parent.verticalCenter
          }

          Item {
            id: chart
            width: root.chartInnerWidth + 2
            height: content.rowHeight - 2
            anchors.verticalCenter: parent.verticalCenter

            Rectangle {
              anchors.fill: parent
              radius: root.barRadius
              color: root.track
            }

            Row {
              anchors.fill: parent
              anchors.margins: 1
              spacing: root.barGap

              Repeater {
                model: root.sampleCount

                Item {
                  required property int index
                  readonly property real sampleValue: index < root.samples.length ? root.samples[index] : 0
                  readonly property real recency: 0.55 + 0.45 * ((index + 1) / Math.max(1, root.sampleCount))
                  width: root.barWidth
                  height: parent.height

                  Rectangle {
                    width: parent.width
                    height: Math.max(1, Math.round(parent.height * parent.sampleValue))
                    anchors.bottom: parent.bottom
                    radius: root.barRadius
                    color: root.barColorFor(parent.sampleValue, parent.recency)

                    Behavior on height {
                      NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
                    }
                  }
                }
              }
            }
          }
        }

        Row {
          spacing: Style.space(4)
          height: content.rowHeight

          MeterIcon {
            text: "󰘚"
            iconColor: root.ramColor
            anchors.verticalCenter: parent.verticalCenter
          }

          Item {
            width: Math.max(ramText.implicitWidth, ramWidthProbe.implicitWidth)
            height: content.rowHeight
            anchors.verticalCenter: parent.verticalCenter

            PlainBarText {
              id: ramText
              width: parent.width
              height: root.showRamBar ? parent.height - 3 : parent.height
              text: root.ramLabel !== "" ? root.ramLabel : "—.-G"
              color: root.ramColor
              horizontalAlignment: Text.AlignLeft
              anchors.top: parent.top
            }

            Rectangle {
              visible: root.showRamBar
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.bottom: parent.bottom
              anchors.bottomMargin: 1
              height: 2
              radius: root.barRadius
              color: root.track

              Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.max(1, Math.round(parent.width * Util.clamp(root.ramPercent / 100, 0, 1)))
                radius: parent.radius
                color: root.ramState === "normal" ? Util.alpha(root.fg, 0.50) : root.ramColor

                Behavior on width {
                  NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                }
              }
            }
          }
        }
      }

      Column {
        id: verticalLayout
        visible: root.vertical
        spacing: Style.space(4)
        anchors.centerIn: parent

        MeterIcon {
          text: ""
          iconColor: root.cpuAccentColor
          anchors.horizontalCenter: parent.horizontalCenter
        }

        Item {
          width: content.rowHeight - 2
          height: root.chartInnerWidth + 2
          anchors.horizontalCenter: parent.horizontalCenter

          Rectangle {
            anchors.fill: parent
            radius: root.barRadius
            color: root.track
          }

          Column {
            anchors.fill: parent
            anchors.margins: 1
            spacing: root.barGap

            Repeater {
              model: root.sampleCount

              Item {
                required property int index
                readonly property real sampleValue: index < root.samples.length ? root.samples[index] : 0
                readonly property real recency: 0.55 + 0.45 * ((index + 1) / Math.max(1, root.sampleCount))
                width: parent.width
                height: root.barWidth

                Rectangle {
                  height: parent.height
                  width: Math.max(1, Math.round(parent.width * parent.sampleValue))
                  anchors.left: parent.left
                  radius: root.barRadius
                  color: root.barColorFor(parent.sampleValue, parent.recency)

                  Behavior on width {
                    NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
                  }
                }
              }
            }
          }
        }

        MeterIcon {
          text: "󰘚"
          iconColor: root.ramColor
          anchors.horizontalCenter: parent.horizontalCenter
        }

        PlainBarText {
          text: root.ramLabel !== "" ? root.ramLabel : "—.-G"
          color: root.ramColor
          width: parent.width
          height: Style.font.body
          horizontalAlignment: Text.AlignHCenter
        }
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(350))
    contentHeight: popup.fittedContentHeight(popupColumn.implicitHeight)

    Column {
      id: popupColumn
      width: parent.width
      spacing: Style.space(12)

      // ---------- Header: title + temp & load avg ----------
      Item {
        width: parent.width
        implicitHeight: Math.max(headerTitle.implicitHeight, headerMeta.implicitHeight)

        Text {
          id: headerTitle
          textFormat: Text.PlainText
          text: strings.t("title")
          color: root.popupFg
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          id: headerMeta
          textFormat: Text.PlainText
          text: {
            var bits = []
            if (root.cpuTempC > 0) bits.push(Math.round(root.cpuTempC) + "°C")
            if (root.loadAvg !== "") bits.push(root.loadAvg)
            return bits.join(" · ")
          }
          color: root.popupMuted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      // ---------- CPU & per-core distribution ----------
      Column {
        width: parent.width
        spacing: Style.space(6)

        Item {
          width: parent.width
          implicitHeight: Math.max(cpuHeader.implicitHeight, cpuReadout.implicitHeight)

          PanelSectionHeader {
            id: cpuHeader
            text: root.corePercents.length > 0
              ? strings.t("cpuThreads").arg(root.corePercents.length)
              : strings.t("cpu")
            foreground: root.popupFg
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Row {
            id: cpuReadout
            spacing: Style.space(6)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter

            Text {
              visible: root.cpuReady && root.peakCorePercent >= root.cpuPercent + 15
              textFormat: Text.PlainText
              text: strings.t("peak").arg(Math.round(root.peakCorePercent))
              color: root.peakCorePercent >= root.cpuUrgentPercent ? root.urgent : root.popupMuted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              anchors.verticalCenter: parent.verticalCenter
            }

            Text {
              textFormat: Text.PlainText
              text: root.cpuReady ? (Math.round(root.cpuPercent) + "%") : "…"
              color: root.popupCpuColor
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              font.bold: true
              anchors.verticalCenter: parent.verticalCenter
            }
          }
        }

        Rectangle {
          width: parent.width
          height: Style.space(34)
          radius: Style.cornerRadius > 0 ? Math.min(4, Style.cornerRadius) : 0
          color: root.popupTrack

          Row {
            anchors.fill: parent
            anchors.margins: Style.space(3)
            spacing: root.corePercents.length > 16 ? 1 : 2

            Repeater {
              model: root.corePercents.length

              Item {
                required property int index
                readonly property real pct: index < root.corePercents.length ? root.corePercents[index] : 0
                readonly property int gapCount: Math.max(0, root.corePercents.length - 1)
                readonly property real gapSize: root.corePercents.length > 16 ? 1 : 2
                width: Math.max(2, (parent.width - gapCount * gapSize) / Math.max(1, root.corePercents.length))
                height: parent.height

                Rectangle {
                  width: parent.width
                  height: Math.max(2, Math.round(parent.height * Util.clamp(parent.pct / 100, 0, 1)))
                  anchors.bottom: parent.bottom
                  radius: root.barRadius
                  color: root.popupBarColorFor(parent.pct)

                  Behavior on height {
                    NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                  }
                }
              }
            }
          }
        }
      }

      // ---------- Memory & Swap ----------
      Column {
        width: parent.width
        spacing: Style.space(6)

        Item {
          width: parent.width
          implicitHeight: Math.max(memHeader.implicitHeight, memReadout.implicitHeight)

          PanelSectionHeader {
            id: memHeader
            text: strings.t("memory")
            foreground: root.popupFg
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            id: memReadout
            textFormat: Text.PlainText
            text: root.ramDetailLabel !== ""
              ? (root.ramDetailLabel + " · " + Math.round(root.ramPercent) + "%")
              : "…"
            color: root.popupRamColor
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: root.ramState !== "normal"
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Rectangle {
          width: parent.width
          height: Style.space(6)
          radius: Style.cornerRadius > 0 ? height / 2 : 0
          color: root.popupTrack

          Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: Math.max(parent.height, Math.round(parent.width * Util.clamp(root.ramPercent / 100, 0, 1)))
            radius: parent.radius
            color: root.ramState === "normal" ? Util.alpha(root.popupFg, 0.78) : root.popupRamColor

            Behavior on width {
              NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
            }
          }
        }

        Column {
          visible: root.swapTotalKb > 0
          width: parent.width
          spacing: Style.space(4)

          Item {
            width: parent.width
            implicitHeight: Math.max(swapLabel.implicitHeight, swapVal.implicitHeight)

            Text {
              id: swapLabel
              textFormat: Text.PlainText
              text: strings.t("swap")
              color: root.popupMuted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
            }

            Text {
              id: swapVal
              textFormat: Text.PlainText
              text: root.swapDetailLabel + " · " + Math.round(root.swapPercent) + "%"
              color: root.popupMuted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          Rectangle {
            width: parent.width
            height: Style.space(3)
            radius: Style.cornerRadius > 0 ? height / 2 : 0
            color: root.popupTrack

            Rectangle {
              anchors.left: parent.left
              anchors.top: parent.top
              anchors.bottom: parent.bottom
              width: root.swapUsedKb > 0
                ? Math.max(2, Math.round(parent.width * Util.clamp(root.swapPercent / 100, 0, 1)))
                : 0
              radius: parent.radius
              color: root.swapPercent >= 70 ? root.warning : Util.alpha(root.popupFg, 0.45)

              Behavior on width {
                NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
              }
            }
          }
        }
      }

      PanelSeparator {
        foreground: root.popupFg
      }

      // ---------- Top Processes / Historical Consumers ----------
      Column {
        width: parent.width
        spacing: Style.space(6)

        Item {
          width: parent.width
          implicitHeight: Math.max(procHeader.implicitHeight, tabRow.implicitHeight)

          PanelSectionHeader {
            id: procHeader
            text: root.timeRange === "now" ? strings.t("topProcesses") : strings.t("topConsumers")
            foreground: root.popupFg
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Row {
            id: tabRow
            spacing: Style.space(4)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter

            Button {
              text: strings.t("tabCpu")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(2)
              selected: root.processTab === "cpu"
              bordered: true
              foreground: root.popupFg
              onClicked: root.processTab = "cpu"
            }

            Button {
              text: strings.t("tabRam")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(2)
              selected: root.processTab === "ram"
              bordered: true
              foreground: root.popupFg
              onClicked: root.processTab = "ram"
            }

            Button {
              text: strings.t("tabBoth")
              fontSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(2)
              selected: root.processTab === "both"
              bordered: true
              foreground: root.popupFg
              onClicked: root.processTab = "both"
            }
          }
        }

        Row {
          visible: root.historyEnabled
          width: parent.width
          spacing: Style.space(4)

          Repeater {
            model: root.availableRanges

            Button {
              required property var modelData
              text: root.rangeLabel(modelData)
              fontSize: Style.font.caption
              horizontalPadding: Style.space(7)
              verticalPadding: Style.space(2)
              selected: root.timeRange === modelData.id
              bordered: true
              foreground: root.popupFg
              onClicked: root.selectTimeRange(modelData.id)
            }
          }
        }

        Item {
          visible: root.timeRange !== "now"
          width: parent.width
          implicitHeight: Math.max(historySummary.implicitHeight, clearHistoryBtn.visible ? clearHistoryBtn.implicitHeight : 0)

          Text {
            id: historySummary
            textFormat: Text.PlainText
            text: {
              if (!root.historyLoaded) return strings.t("sampling")
              if (root.historyMeta.samples <= 0) {
                return strings.t("collectingHistory").arg(Model.formatDurationShort(root.historyIntervalSec))
              }
              return strings.t("trackedSummary")
                .arg(Model.formatDurationShort(root.historyMeta.observedSec))
                .arg(Math.round(root.historyMeta.avgSysCpuPct))
                .arg(Model.formatMemShort(root.historyMeta.avgMemUsedKb))
            }
            color: root.popupMuted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
            anchors.left: parent.left
            anchors.right: clearHistoryBtn.visible ? clearHistoryBtn.left : parent.right
            anchors.rightMargin: clearHistoryBtn.visible ? Style.space(6) : 0
            anchors.verticalCenter: parent.verticalCenter
          }

          Button {
            id: clearHistoryBtn
            visible: root.historyLoaded && root.historyMeta.samples > 0
            text: root.clearArmed ? strings.t("confirmClear") : strings.t("clearHistory")
            fontSize: Style.font.caption
            horizontalPadding: Style.space(6)
            verticalPadding: Style.space(1)
            bordered: true
            selected: root.clearArmed
            foreground: root.clearArmed ? root.urgent : root.popupMuted
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            onClicked: root.handleClearClick()
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(5)

          readonly property var rows: {
            if (root.timeRange === "now") {
              if (root.processTab === "ram") return root.topRam
              if (root.processTab === "both") return root.topBoth
              return root.topCpu
            }
            if (root.processTab === "ram") return root.historyRam
            if (root.processTab === "both") return root.historyBoth
            return root.historyCpu
          }

          Text {
            visible: parent.rows.length === 0
            textFormat: Text.PlainText
            text: {
              if (root.timeRange === "now") {
                return root.detailsLoaded ? strings.t("noProcessData") : strings.t("sampling")
              }
              if (!root.historyLoaded) return strings.t("sampling")
              return root.historyMeta.samples > 0 ? strings.t("noProcessData") : strings.t("noHistoryData")
            }
            color: root.popupMuted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }

          Repeater {
            model: parent.rows

            Column {
              required property var modelData
              width: parent.width
              spacing: Style.space(2)

              Item {
                width: parent.width
                implicitHeight: Math.max(procName.implicitHeight, procMetric.implicitHeight)

                Text {
                  id: procName
                  textFormat: Text.PlainText
                  text: modelData.pids > 1 ? (modelData.name + " (×" + modelData.pids + ")") : modelData.name
                  color: root.popupFg
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                  anchors.left: parent.left
                  anchors.right: procMetric.left
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  id: procMetric
                  textFormat: Text.PlainText
                  text: modelData.label
                  color: root.popupMuted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                }
              }

              Rectangle {
                width: parent.width
                height: 2
                radius: root.barRadius
                color: root.popupTrack

                Rectangle {
                  anchors.left: parent.left
                  anchors.top: parent.top
                  anchors.bottom: parent.bottom
                  width: modelData.share > 0
                    ? Math.max(2, Math.round(parent.width * Util.clamp(modelData.share, 0, 1)))
                    : 0
                  radius: parent.radius
                  color: root.activeShareColor

                  Behavior on width {
                    NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                  }
                }
              }
            }
          }
        }
      }

      // ---------- Footer action ----------
      Button {
        width: parent.width
        text: strings.t("openBtop")
        iconText: ""
        bordered: true
        foreground: root.popupFg
        onClicked: {
          root.close()
          root.openBtop()
        }
      }
    }
  }
}
