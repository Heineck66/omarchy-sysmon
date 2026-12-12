const assert = require("assert")
const fs = require("fs")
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
}

console.log("ok: all Model.js tests passed")
