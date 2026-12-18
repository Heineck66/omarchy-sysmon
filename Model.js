function localPath(url) {
  var raw = String(url || "")
  if (raw.indexOf("file://") === 0) {
    return decodeURIComponent(raw.slice(7))
  }
  return raw
}

function parseCpuFields(parts, includeIoWait) {
  if (!parts || parts.length < 5) return null
  var idleVal = Number(parts[4])
  var iowaitVal = parts.length > 5 ? Number(parts[5]) : 0
  if (!isFinite(idleVal)) return null
  if (!isFinite(iowaitVal)) iowaitVal = 0

  var total = 0
  for (var i = 1; i < parts.length; i++) {
    var v = Number(parts[i])
    if (isFinite(v)) total += v
  }
  if (!(total > 0)) return null

  return {
    idle: includeIoWait ? idleVal : (idleVal + iowaitVal),
    total: total
  }
}

function parseProcStat(raw, includeIoWait) {
  var aggregate = { idle: -1, total: -1 }
  var cores = []
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (!line) continue
    if (line.indexOf("cpu") !== 0) {
      if (aggregate.total >= 0) break
      continue
    }
    var parts = line.split(/\s+/)
    var parsed = parseCpuFields(parts, !!includeIoWait)
    if (!parsed) continue
    if (parts[0] === "cpu") {
      aggregate = parsed
    } else if (/^cpu\d+$/.test(parts[0])) {
      cores.push({
        id: parts[0],
        idle: parsed.idle,
        total: parsed.total
      })
    }
  }
  return {
    aggregate: aggregate,
    cores: cores
  }
}

function parseProcMeminfo(raw) {
  var memTotal = -1
  var memAvail = -1
  var memFree = -1
  var buffers = 0
  var cached = 0
  var swapTotal = 0
  var swapFree = 0

  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var match = lines[i].match(/^(\w+):\s+(\d+)/)
    if (!match) continue
    var key = match[1]
    var val = Number(match[2])
    if (!isFinite(val)) continue
    if (key === "MemTotal") memTotal = val
    else if (key === "MemAvailable") memAvail = val
    else if (key === "MemFree") memFree = val
    else if (key === "Buffers") buffers = val
    else if (key === "Cached") cached = val
    else if (key === "SwapTotal") swapTotal = val
    else if (key === "SwapFree") swapFree = val
  }

  if (!(memTotal > 0)) {
    return {
      usedKb: -1,
      totalKb: -1,
      availKb: -1,
      ramPercent: 0,
      swapUsedKb: 0,
      swapTotalKb: 0,
      swapPercent: 0
    }
  }

  var avail = memAvail >= 0 ? memAvail : Math.max(0, memFree + buffers + cached)
  var used = Math.max(0, memTotal - avail)
  var ramPercent = Math.max(0, Math.min(100, (used / memTotal) * 100))
  var swapUsed = swapTotal > 0 ? Math.max(0, swapTotal - swapFree) : 0
  var swapPercent = swapTotal > 0 ? Math.max(0, Math.min(100, (swapUsed / swapTotal) * 100)) : 0

  return {
    usedKb: used,
    totalKb: memTotal,
    availKb: avail,
    ramPercent: ramPercent,
    swapUsedKb: swapUsed,
    swapTotalKb: swapTotal,
    swapPercent: swapPercent
  }
}

function parseLoadAvg(raw) {
  var parts = String(raw || "").trim().split(/\s+/)
  if (parts.length < 3) return ""
  var a = Number(parts[0])
  var b = Number(parts[1])
  var c = Number(parts[2])
  if (!isFinite(a) || !isFinite(b) || !isFinite(c)) return ""
  return a.toFixed(2) + " " + b.toFixed(2) + " " + c.toFixed(2)
}

function cpuPercent(prevIdle, prevTotal, idle, total) {
  if (!(prevTotal >= 0) || !(total > prevTotal)) return -1
  var idleDelta = idle - prevIdle
  var totalDelta = total - prevTotal
  if (!(totalDelta > 0)) return -1
  var used = 1 - idleDelta / totalDelta
  if (used < 0) used = 0
  if (used > 1) used = 1
  return used * 100
}

function computeCorePercents(prevCores, nextCores) {
  if (!Array.isArray(prevCores) || !Array.isArray(nextCores) || prevCores.length === 0 || prevCores.length !== nextCores.length) {
    return { percents: [], peak: 0 }
  }
  var percents = []
  var peak = 0
  for (var i = 0; i < nextCores.length; i++) {
    var pct = cpuPercent(prevCores[i].idle, prevCores[i].total, nextCores[i].idle, nextCores[i].total)
    if (pct < 0) pct = 0
    percents.push(pct)
    if (pct > peak) peak = pct
  }
  return { percents: percents, peak: peak }
}

function formatGib(kb, wholeIfLarge) {
  var g = kb / 1024 / 1024
  if (wholeIfLarge && g >= 10) return String(Math.round(g))
  var rounded = Math.round(g * 10) / 10
  if (Math.abs(rounded - Math.round(rounded)) < 0.05) return String(Math.round(rounded))
  return rounded.toFixed(1)
}

function formatGibFixed(kb) {
  var g = kb / 1024 / 1024
  if (g >= 100) return String(Math.round(g))
  return g.toFixed(1)
}

function formatRam(usedKb, totalKb, showTotal) {
  if (!(usedKb >= 0) || !(totalKb > 0)) return ""
  var usedStr = formatGibFixed(usedKb)
  if (showTotal === true) {
    return usedStr + "/" + formatGib(totalKb, true) + "G"
  }
  return usedStr + "G"
}

function formatRamPair(usedKb, totalKb) {
  if (!(usedKb >= 0) || !(totalKb > 0)) return ""
  return formatGibFixed(usedKb) + " / " + formatGib(totalKb, true) + " GiB"
}

function ramProbeText(totalKb, showTotal) {
  var totalG = totalKb > 0 ? (totalKb / 1024 / 1024) : 32
  var usedSample = totalG >= 100 ? "999" : "99.9"
  if (showTotal === true) {
    return usedSample + "/" + formatGib(totalKb > 0 ? totalKb : 32 * 1024 * 1024, true) + "G"
  }
  return usedSample + "G"
}

function formatMemShort(kb) {
  if (!(kb >= 0)) return "0M"
  var mb = kb / 1024
  if (mb >= 1024) return (mb / 1024).toFixed(1) + "G"
  return Math.round(mb) + "M"
}

function pressureState(percent, warnThreshold, urgentThreshold) {
  var p = Number(percent)
  var warn = isFinite(Number(warnThreshold)) ? Number(warnThreshold) : 80
  var urgent = isFinite(Number(urgentThreshold)) ? Number(urgentThreshold) : 90
  if (!isFinite(p)) return "normal"
  if (p >= urgent) return "urgent"
  if (p >= warn) return "warn"
  return "normal"
}

function sanitizeLabel(text, maxLen) {
  var limit = maxLen > 0 ? maxLen : 24
  var cleaned = String(text || "")
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .trim()
  if (cleaned.length > limit) return cleaned.slice(0, limit - 1) + "…"
  return cleaned
}

function nonNeg(value) {
  var n = Number(value)
  if (!isFinite(n) || n < 0) return 0
  return n
}

function attachShares(rows, metricKey) {
  var maxVal = 0
  for (var i = 0; i < rows.length; i++) {
    var v = nonNeg(rows[i][metricKey])
    if (v > maxVal) maxVal = v
  }
  for (var j = 0; j < rows.length; j++) {
    var cur = nonNeg(rows[j][metricKey])
    rows[j].share = maxVal > 0 ? Math.min(1, cur / maxVal) : 0
  }
  return rows
}

function parseDetails(raw) {
  var tempC = -1
  var topCpu = []
  var topRam = []
  var topBoth = []
  var pidCounts = {}
  var lines = String(raw || "").split("\n")

  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line) continue
    var parts = line.split("\t")
    if (parts[0] === "temp" && parts.length >= 2) {
      var t = Number(parts[1])
      if (isFinite(t) && t > 0 && t < 150) tempC = t
    } else if (parts[0] === "topcpu" && parts.length >= 3 && topCpu.length < 5) {
      var cpuVal = Number(parts[1])
      var cpuName = sanitizeLabel(parts.slice(2).join(" "), 24)
      if (isFinite(cpuVal) && cpuName !== "") {
        topCpu.push({
          name: cpuName,
          value: cpuVal,
          label: cpuVal.toFixed(1) + "%",
          pids: 1,
          share: 0
        })
      }
    } else if (parts[0] === "topram" && parts.length >= 4 && topRam.length < 5) {
      var rssKb = Number(parts[1])
      var memPct = Number(parts[2])
      var ramName = sanitizeLabel(parts.slice(3).join(" "), 24)
      if (isFinite(rssKb) && ramName !== "") {
        topRam.push({
          name: ramName,
          value: isFinite(memPct) ? memPct : 0,
          rssKb: Math.max(0, rssKb),
          label: formatMemShort(rssKb),
          pids: 1,
          share: 0
        })
      }
    } else if (parts[0] === "topboth" && parts.length >= 5 && topBoth.length < 5) {
      var bCpu = Number(parts[1])
      var bRss = Number(parts[2])
      var bMem = Number(parts[3])
      var bName = sanitizeLabel(parts.slice(4).join(" "), 24)
      if (isFinite(bCpu) && isFinite(bRss) && bName !== "") {
        var safeCpu = Math.max(0, bCpu)
        var safeRss = Math.max(0, bRss)
        var safeMem = isFinite(bMem) && bMem >= 0 ? bMem : 0
        topBoth.push({
          name: bName,
          value: safeCpu + safeMem,
          cpu: safeCpu,
          rssKb: safeRss,
          label: Math.round(safeCpu) + "% · " + formatMemShort(safeRss),
          pids: 1,
          share: 0
        })
      }
    } else if (parts[0] === "proccount" && parts.length >= 3) {
      var pCount = Math.round(Number(parts[1]))
      var pName = sanitizeLabel(parts.slice(2).join(" "), 24)
      if (isFinite(pCount) && pCount > 1 && pName !== "") {
        pidCounts[pName] = pCount
      }
    }
  }

  if (topBoth.length === 0 && (topCpu.length > 0 || topRam.length > 0)) {
    var byName = {}
    var merged = []
    for (var cIdx = 0; cIdx < topCpu.length; cIdx++) {
      var cItem = topCpu[cIdx]
      byName[cItem.name] = {
        name: cItem.name,
        cpu: nonNeg(cItem.value),
        rssKb: 0,
        memPct: 0
      }
      merged.push(byName[cItem.name])
    }
    for (var rIdx = 0; rIdx < topRam.length; rIdx++) {
      var rItem = topRam[rIdx]
      if (!byName[rItem.name]) {
        byName[rItem.name] = {
          name: rItem.name,
          cpu: 0,
          rssKb: nonNeg(rItem.rssKb),
          memPct: nonNeg(rItem.value)
        }
        merged.push(byName[rItem.name])
      } else {
        byName[rItem.name].rssKb = nonNeg(rItem.rssKb)
        byName[rItem.name].memPct = nonNeg(rItem.value)
      }
    }
    merged.sort(function(a, b) {
      return (b.cpu + b.memPct) - (a.cpu + a.memPct)
    })
    for (var mIdx = 0; mIdx < merged.length && mIdx < 5; mIdx++) {
      var m = merged[mIdx]
      topBoth.push({
        name: m.name,
        value: m.cpu + m.memPct,
        cpu: m.cpu,
        rssKb: m.rssKb,
        label: Math.round(m.cpu) + "% · " + formatMemShort(m.rssKb),
        pids: 1,
        share: 0
      })
    }
  }

  var lists = [topCpu, topRam, topBoth]
  for (var l = 0; l < lists.length; l++) {
    for (var k = 0; k < lists[l].length; k++) {
      var nKey = lists[l][k].name
      if (pidCounts[nKey]) lists[l][k].pids = pidCounts[nKey]
    }
  }

  attachShares(topCpu, "value")
  attachShares(topRam, "rssKb")
  attachShares(topBoth, "value")

  return {
    tempC: tempC,
    topCpu: topCpu,
    topRam: topRam,
    topBoth: topBoth
  }
}

function historyRanges(historyDays, historyEnabled) {
  var ranges = [
    { id: "now", windowSec: 0, days: 0, labelKey: "rangeNow" }
  ]
  if (historyEnabled === false) return ranges

  var days = Math.round(clampNumber(historyDays, 7, 1, 90))
  ranges.push({ id: "1h", windowSec: 3600, days: 0, labelKey: "range1h" })
  ranges.push({ id: "24h", windowSec: 86400, days: 1, labelKey: "range24h" })
  if (days > 7) {
    ranges.push({ id: "7d", windowSec: 7 * 86400, days: 7, labelKey: "rangeDays" })
  }
  if (days > 1) {
    ranges.push({ id: days + "d", windowSec: days * 86400, days: days, labelKey: "rangeDays" })
  }
  return ranges
}

function formatDurationShort(seconds) {
  var s = Math.round(Number(seconds))
  if (!isFinite(s) || s <= 0) return "0s"
  if (s < 60) return s + "s"
  var totalMin = Math.round(s / 60)
  if (totalMin < 60) return totalMin + "m"
  var totalHours = Math.floor(s / 3600)
  if (totalHours < 24) {
    var remMin = Math.floor((s % 3600) / 60)
    return remMin > 0 ? (totalHours + "h " + remMin + "m") : (totalHours + "h")
  }
  var days = Math.floor(totalHours / 24)
  var remHours = totalHours % 24
  return remHours > 0 ? (days + "d " + remHours + "h") : (days + "d")
}

function formatHistoryRow(item, mode, peakPrefix) {
  var pk = peakPrefix ? String(peakPrefix) : "pk"
  if (mode === "cpu") {
    return nonNeg(item.avgCpuPct).toFixed(1) + "% · " + formatDurationShort(item.cpuSec)
  }
  if (mode === "ram") {
    return formatMemShort(nonNeg(item.avgRssKb)) + " · " + pk + " " + formatMemShort(nonNeg(item.peakRssKb))
  }
  return Math.round(nonNeg(item.avgCpuPct)) + "% · " + formatMemShort(nonNeg(item.avgRssKb))
}

function parseHistory(raw, peakPrefix) {
  var meta = {
    samples: 0,
    observedSec: 0,
    avgSysCpuPct: 0,
    avgMemUsedKb: 0,
    avgMemTotalKb: 0,
    oldestTs: 0,
    newestTs: 0
  }
  var topCpu = []
  var topRam = []
  var topBoth = []
  var lines = String(raw || "").split("\n")

  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line) continue
    var parts = line.split("\t")
    var tag = parts[0]

    if (tag === "meta" && parts.length >= 8) {
      meta.samples = Math.round(nonNeg(parts[1]))
      meta.observedSec = nonNeg(parts[2])
      meta.avgSysCpuPct = Math.min(100, nonNeg(parts[3]))
      meta.avgMemUsedKb = nonNeg(parts[4])
      meta.avgMemTotalKb = nonNeg(parts[5])
      meta.oldestTs = nonNeg(parts[6])
      meta.newestTs = nonNeg(parts[7])
    } else if ((tag === "cpu" || tag === "ram" || tag === "both") && parts.length >= 8) {
      var target = tag === "cpu" ? topCpu : (tag === "ram" ? topRam : topBoth)
      if (target.length >= 15) continue
      var name = sanitizeLabel(parts[1], 24)
      if (name === "") continue
      var avgCpuPct = Math.min(100, nonNeg(parts[2]))
      var cpuSec = nonNeg(parts[3])
      var avgRssKb = nonNeg(parts[4])
      var peakRssKb = Math.max(avgRssKb, nonNeg(parts[5]))
      var avgMemPct = Math.min(100, nonNeg(parts[6]))
      var pids = Math.max(1, Math.round(nonNeg(parts[7])))
      var row = {
        name: name,
        avgCpuPct: avgCpuPct,
        cpuSec: cpuSec,
        avgRssKb: avgRssKb,
        peakRssKb: peakRssKb,
        avgMemPct: avgMemPct,
        bothScore: avgCpuPct + avgMemPct,
        pids: pids,
        share: 0,
        label: ""
      }
      row.label = formatHistoryRow(row, tag, peakPrefix)
      target.push(row)
    }
  }

  attachShares(topCpu, "cpuSec")
  attachShares(topRam, "avgRssKb")
  attachShares(topBoth, "bothScore")

  return {
    meta: meta,
    topCpu: topCpu,
    topRam: topRam,
    topBoth: topBoth
  }
}

function clampNumber(value, fallback, minVal, maxVal) {
  var n = Number(value)
  if (!isFinite(n)) n = fallback
  if (n < minVal) return minVal
  if (n > maxVal) return maxVal
  return n
}

if (typeof module !== "undefined") {
  module.exports = {
    localPath: localPath,
    parseProcStat: parseProcStat,
    parseProcMeminfo: parseProcMeminfo,
    parseLoadAvg: parseLoadAvg,
    cpuPercent: cpuPercent,
    computeCorePercents: computeCorePercents,
    formatRam: formatRam,
    formatRamPair: formatRamPair,
    formatGib: formatGib,
    formatGibFixed: formatGibFixed,
    ramProbeText: ramProbeText,
    formatMemShort: formatMemShort,
    pressureState: pressureState,
    sanitizeLabel: sanitizeLabel,
    parseDetails: parseDetails,
    historyRanges: historyRanges,
    formatDurationShort: formatDurationShort,
    formatHistoryRow: formatHistoryRow,
    parseHistory: parseHistory,
    clampNumber: clampNumber
  }
}
