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

function parseDetails(raw) {
  var tempC = -1
  var topCpu = []
  var topRam = []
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
          label: cpuVal.toFixed(1) + "%"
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
          label: formatMemShort(rssKb)
        })
      }
    }
  }

  return {
    tempC: tempC,
    topCpu: topCpu,
    topRam: topRam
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
    clampNumber: clampNumber
  }
}
