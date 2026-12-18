const assert = require("assert")
const fs = require("fs")
const os = require("os")
const path = require("path")
const { execFileSync } = require("child_process")

const rootDir = path.resolve(__dirname, "..")
const Model = require(path.join(rootDir, "Model.js"))

// 1. localPath URL conversion
assert.strictEqual(Model.localPath("file:///home/user/my%20plugin/details.sh"), "/home/user/my plugin/details.sh")
assert.strictEqual(Model.localPath("/plain/path/details.sh"), "/plain/path/details.sh")

// 2. /proc/stat parsing & iowait handling
const sampleStat1 = "cpu  100 0 50 800 50 0 0 0\ncpu0 50 0 25 400 25 0 0 0\ncpu1 50 0 25 400 25 0 0 0\n"
const sampleStat2 = "cpu  200 0 100 1500 50 0 0 0\ncpu0 140 0 60 400 25 0 0 0\ncpu1 60 0 40 1100 25 0 0 0\n"
const sNoIo = Model.parseProcStat(sampleStat1, false)
const sWithIo = Model.parseProcStat(sampleStat1, true)
assert.strictEqual(sNoIo.aggregate.idle, 850)
assert.strictEqual(sWithIo.aggregate.idle, 800)

const s2 = Model.parseProcStat(sampleStat2, false)
const aggPct = Model.cpuPercent(sNoIo.aggregate.idle, sNoIo.aggregate.total, s2.aggregate.idle, s2.aggregate.total)
assert.ok(aggPct > 15 && aggPct < 25, "expected ~17.6% aggregate CPU, got " + aggPct)

const coreRes = Model.computeCorePercents(sNoIo.cores, s2.cores)
assert.strictEqual(coreRes.percents.length, 2)
assert.ok(coreRes.peak > 90, "peak core should catch single-core saturation: " + coreRes.peak)

// 3. /proc/meminfo parsing
const sampleMem = [
  "MemTotal:       16777216 kB",
  "MemFree:         2097152 kB",
  "MemAvailable:    8388608 kB",
  "SwapTotal:       4194304 kB",
  "SwapFree:        3145728 kB"
].join("\n")
const mem = Model.parseProcMeminfo(sampleMem)
assert.strictEqual(mem.usedKb, 8388608)
assert.strictEqual(mem.totalKb, 16777216)
assert.strictEqual(Math.round(mem.ramPercent), 50)
assert.strictEqual(mem.swapUsedKb, 1048576)
assert.strictEqual(Math.round(mem.swapPercent), 25)

// 4. Fixed-width jitter-free RAM formatting
assert.strictEqual(Model.formatRam(16 * 1024 * 1024, 64 * 1024 * 1024, false), "16.0G")
assert.strictEqual(Model.formatRam(15.9 * 1024 * 1024, 64 * 1024 * 1024, false), "15.9G")
assert.strictEqual(Model.formatRam(16 * 1024 * 1024, 64 * 1024 * 1024, true), "16.0/64G")
assert.strictEqual(Model.ramProbeText(64 * 1024 * 1024, false), "99.9G")
assert.strictEqual(Model.ramProbeText(64 * 1024 * 1024, true), "99.9/64G")

// 5. Pressure thresholds
assert.strictEqual(Model.pressureState(45, 80, 90), "normal")
assert.strictEqual(Model.pressureState(80, 80, 90), "warn")
assert.strictEqual(Model.pressureState(90, 80, 90), "urgent")

// 6. Load average parsing
assert.strictEqual(Model.parseLoadAvg("1.24 1.18 0.95 2/912 12345\n"), "1.24 1.18 0.95")

// 7. Control-char & length sanitization for untrusted process names
const dirty = Model.parseDetails("temp\t62.4\ntopcpu\t12.3\t<img src=x>\x07evil\ntopram\t524288\t3.2\t" + "a".repeat(40) + "\n")
assert.strictEqual(dirty.tempC, 62.4)
assert.strictEqual(dirty.topCpu[0].name, "<img src=x>evil")
assert.strictEqual(dirty.topRam[0].name.length, 24)
assert.strictEqual(dirty.topRam[0].label, "512M")

// 8. Live Linux /proc & details.sh smoke check
if (fs.existsSync("/proc/stat") && fs.existsSync("/proc/meminfo")) {
  const liveStat = Model.parseProcStat(fs.readFileSync("/proc/stat", "utf8"), false)
  assert.ok(liveStat.aggregate.total > 0)
  assert.ok(liveStat.cores.length > 0)

  const liveMem = Model.parseProcMeminfo(fs.readFileSync("/proc/meminfo", "utf8"))
  assert.ok(liveMem.totalKb > 0)

  const rawDetails = execFileSync("bash", [path.join(rootDir, "details.sh")], { encoding: "utf8" })
  const parsedDetails = Model.parseDetails(rawDetails)
  assert.ok(parsedDetails.topCpu.length > 0)
  assert.ok(parsedDetails.topRam.length > 0)
  assert.ok(parsedDetails.topBoth.length > 0)
}

// 9. parseDetails topboth, proccount, share normalization & fallback
const richDetails = Model.parseDetails([
  "temp\t55.2",
  "topcpu\t40.0\tchromium",
  "topcpu\t20.0\tcode",
  "topram\t2097152\t12.5\tchromium",
  "topram\t1048576\t6.2\tcode",
  "topboth\t40.0\t2097152\t12.5\tchromium",
  "topboth\t20.0\t1048576\t6.2\tcode",
  "proccount\t14\tchromium",
  "proccount\t5\tcode"
].join("\n"))
assert.strictEqual(richDetails.topCpu[0].pids, 14)
assert.strictEqual(richDetails.topCpu[0].share, 1)
assert.strictEqual(richDetails.topCpu[1].share, 0.5)
assert.strictEqual(richDetails.topRam[0].pids, 14)
assert.strictEqual(richDetails.topBoth[0].label, "40% · 2.0G")
assert.strictEqual(richDetails.topBoth[0].pids, 14)
assert.ok(dirty.topBoth.length > 0, "fallback topBoth should synthesize when topboth lines are absent")

// 10. historyRanges generation
assert.deepStrictEqual(
  Model.historyRanges(7, false).map(function(r) { return r.id }),
  ["now"]
)
assert.deepStrictEqual(
  Model.historyRanges(1, true).map(function(r) { return r.id }),
  ["now", "1h", "24h"]
)
assert.deepStrictEqual(
  Model.historyRanges(3, true).map(function(r) { return r.id }),
  ["now", "1h", "24h", "3d"]
)
assert.deepStrictEqual(
  Model.historyRanges(7, true).map(function(r) { return r.id }),
  ["now", "1h", "24h", "7d"]
)
assert.deepStrictEqual(
  Model.historyRanges(30, true).map(function(r) { return r.id }),
  ["now", "1h", "24h", "7d", "30d"]
)

// 11. formatDurationShort
assert.strictEqual(Model.formatDurationShort(0), "0s")
assert.strictEqual(Model.formatDurationShort(42), "42s")
assert.strictEqual(Model.formatDurationShort(60), "1m")
assert.strictEqual(Model.formatDurationShort(1080), "18m")
assert.strictEqual(Model.formatDurationShort(3600), "1h")
assert.strictEqual(Model.formatDurationShort(11520), "3h 12m")
assert.strictEqual(Model.formatDurationShort(86400), "1d")
assert.strictEqual(Model.formatDurationShort(367200), "4d 6h")

// 12. parseHistory sanitization, bounds & formatting
const histParsed = Model.parseHistory([
  "meta\t120\t7200\t22.5\t8388608\t16777216\t1700000000\t1700007200",
  "cpu\t<img src=x>\x07evil\t15.40\t3600\t2097152\t3145728\t12.5\t9",
  "cpu\tnode\t7.70\t1800\t524288\t1048576\t3.1\t2",
  "ram\tchromium\t4.20\t600\t4194304\t6291456\t25.0\t18",
  "ram\tbadnum\tNaN\t-5\t1048576\t524288\t-1\t0",
  "both\tchromium\t14.4\t2400\t4194304\t6291456\t25.0\t18"
].join("\n"), "pk")
assert.strictEqual(histParsed.meta.samples, 120)
assert.strictEqual(histParsed.meta.observedSec, 7200)
assert.strictEqual(histParsed.topCpu[0].name, "<img src=x>evil")
assert.strictEqual(histParsed.topCpu[0].label, "15.4% · 1h")
assert.strictEqual(histParsed.topCpu[0].share, 1)
assert.strictEqual(histParsed.topCpu[1].share, 0.5)
assert.strictEqual(histParsed.topRam[0].label, "4.0G · pk 6.0G")
assert.strictEqual(histParsed.topRam[0].pids, 18)
assert.strictEqual(histParsed.topRam[1].avgCpuPct, 0)
assert.strictEqual(histParsed.topRam[1].peakRssKb, 1048576)
assert.strictEqual(histParsed.topRam[1].pids, 1)
assert.strictEqual(histParsed.topBoth[0].label, "14% · 4.0G")

const emptyHist = Model.parseHistory("meta\t0\t0\t0\t0\t0\t0\t0\n")
assert.strictEqual(emptyHist.meta.samples, 0)
assert.strictEqual(emptyHist.topCpu.length, 0)

// 13. End-to-end history.sh integration tests in isolated temp directory
if (fs.existsSync("/proc/stat") && fs.existsSync("/proc/meminfo")) {
  const histScript = path.join(rootDir, "history.sh")
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "omasys-hist-test-"))
  const runHist = function(args, nowEpoch) {
    const env = Object.assign({}, process.env, { OMASYS_STATE_DIR: tmpDir })
    if (nowEpoch !== undefined) env.OMASYS_NOW_EPOCH = String(nowEpoch)
    return execFileSync("bash", [histScript].concat(args), { encoding: "utf8", env: env })
  }

  try {
    const baseEpoch = 1766000000 // 2025-12-17T19:33:20Z

    // 13a. First record seeds prev_state.tsv without writing a bogus sample
    runHist(["record", "60", "7"], baseEpoch)
    assert.ok(fs.existsSync(path.join(tmpDir, "prev_state.tsv")))
    const qSeed = Model.parseHistory(runHist(["query", "3600", "6"], baseEpoch))
    assert.strictEqual(qSeed.meta.samples, 0)

    // 13b. Second record 60s later writes a complete sample
    runHist(["record", "60", "7"], baseEpoch + 60)
    const qOne = Model.parseHistory(runHist(["query", "3600", "6"], baseEpoch + 60))
    assert.strictEqual(qOne.meta.samples, 1)
    assert.strictEqual(qOne.meta.observedSec, 60)
    assert.ok(qOne.topRam.length > 0, "expected topRam rows after first real sample")
    assert.ok(qOne.topBoth.length > 0, "expected topBoth rows after first real sample")

    // 13c. Immediate duplicate call (multi-monitor dedup) does not double-record
    runHist(["record", "60", "7"], baseEpoch + 65)
    const qDedup = Model.parseHistory(runHist(["query", "3600", "6"], baseEpoch + 65))
    assert.strictEqual(qDedup.meta.samples, 1)

    // 13d. Suspend/sleep gap reseeds cleanly without writing a skewed sample
    runHist(["record", "60", "7"], baseEpoch + 5000)
    const qSleep = Model.parseHistory(runHist(["query", "86400", "6"], baseEpoch + 5000))
    assert.strictEqual(qSleep.meta.samples, 1)
    runHist(["record", "60", "7"], baseEpoch + 5060)
    const qPostSleep = Model.parseHistory(runHist(["query", "86400", "6"], baseEpoch + 5060))
    assert.strictEqual(qPostSleep.meta.samples, 2)

    // 13e. Multi-day compaction and retention pruning
    const threeDaysAgoTs = baseEpoch - 3 * 86400
    const threeDaysAgoFile = path.join(tmpDir, new Date(threeDaysAgoTs * 1000).toISOString().slice(0, 10) + ".tsv")
    const twelveDaysAgoTs = baseEpoch - 12 * 86400
    const twelveDaysAgoFile = path.join(tmpDir, new Date(twelveDaysAgoTs * 1000).toISOString().slice(0, 10) + ".tsv")

    fs.writeFileSync(threeDaysAgoFile, [
      "S\t" + threeDaysAgoTs + "\t60\t20.00\t4194304\t16777216\t4",
      "P\t" + threeDaysAgoTs + "\tmyheavyapp\t120.0000\t3145728\t6",
      "S\t" + (threeDaysAgoTs + 60) + "\t60\t30.00\t6291456\t16777216\t4",
      "P\t" + (threeDaysAgoTs + 60) + "\tmyheavyapp\t60.0000\t5242880\t8"
    ].join("\n") + "\n")
    fs.writeFileSync(twelveDaysAgoFile, "S\t" + twelveDaysAgoTs + "\t60\t10.00\t1048576\t16777216\t4\n")
    fs.rmSync(path.join(tmpDir, ".maint_ts"), { force: true })

    // Trigger maintenance via record
    runHist(["record", "60", "7"], baseEpoch + 5120)
    assert.strictEqual(fs.existsSync(twelveDaysAgoFile), false, "file older than retention_days should be pruned")
    assert.strictEqual(fs.existsSync(threeDaysAgoFile), true, "file within retention_days should remain")
    const compactedContent = fs.readFileSync(threeDaysAgoFile, "utf8")
    assert.ok(/^SH\t/m.test(compactedContent), "old day file should be compacted to SH rows")
    assert.ok(/^PH\t/m.test(compactedContent), "old day file should be compacted to PH rows")
    assert.ok(!/^[SP]\t/m.test(compactedContent), "raw S/P rows should be replaced after compaction")

    // Query across 7d combines compacted 3-day-old file + today's raw samples
    const q7d = Model.parseHistory(runHist(["query", String(7 * 86400), "6"], baseEpoch + 5120))
    assert.strictEqual(q7d.meta.samples, 5)
    const heavyCpu = q7d.topCpu.find(function(r) { return r.name === "myheavyapp" })
    assert.ok(heavyCpu, "compacted myheavyapp should appear in 7d CPU results")
    assert.strictEqual(Math.round(heavyCpu.cpuSec), 180)
    assert.strictEqual(heavyCpu.peakRssKb, 5242880)
    assert.strictEqual(heavyCpu.pids, 8)

    // 13f. Clear wipes stored history cleanly
    runHist(["clear"])
    const qCleared = Model.parseHistory(runHist(["query", String(7 * 86400), "6"], baseEpoch + 5120))
    assert.strictEqual(qCleared.meta.samples, 0)
    assert.strictEqual(qCleared.topCpu.length, 0)
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }
}

console.log("ok: all Model.js and history.sh tests passed")
