#!/usr/bin/env bash
# On-demand detail snapshot for the popup card (runs only while popup is open).

read_cpu_temp() {
  local hw name input val
  for hw in /sys/class/hwmon/hwmon*; do
    [[ -r "$hw/name" ]] || continue
    read -r name <"$hw/name" 2>/dev/null || continue
    case "$name" in
      coretemp|k10temp|zenpower|fam15h_power|amdgpu)
        for input in "$hw"/temp*_input; do
          [[ -r "$input" ]] || continue
          read -r val <"$input" 2>/dev/null || continue
          if [[ "$val" =~ ^[0-9]+$ ]] && (( val > 0 )); then
            awk -v v="$val" 'BEGIN { printf "temp\t%.1f\n", v / 1000 }'
            return 0
          fi
        done
        ;;
    esac
  done

  local tz type
  for tz in /sys/class/thermal/thermal_zone*; do
    [[ -r "$tz/type" && -r "$tz/temp" ]] || continue
    read -r type <"$tz/type" 2>/dev/null || continue
    case "$type" in
      x86_pkg_temp|TCPU|acpitz)
        read -r val <"$tz/temp" 2>/dev/null || continue
        if [[ "$val" =~ ^[0-9]+$ ]] && (( val > 0 )); then
          awk -v v="$val" 'BEGIN { printf "temp\t%.1f\n", v / 1000 }'
          return 0
        fi
        ;;
    esac
  done
}

read_cpu_temp

ncores="$(nproc 2>/dev/null || echo 1)"
[[ "$ncores" =~ ^[0-9]+$ ]] && (( ncores > 0 )) || ncores=1

ps -eo pid=,pcpu=,rss=,pmem=,comm= 2>/dev/null | awk -v self="$$" -v ncores="$ncores" '
  NF >= 5 {
    pid = $1
    pct = $2 + 0
    rss = $3 + 0
    pmem = $4 + 0
    $1 = ""; $2 = ""; $3 = ""; $4 = ""
    sub(/^[ \t]+/, "")
    if (pid == self || $0 == "ps" || $0 == "awk" || $0 == "") next
    gsub(/[\000-\037\177]/, "")
    sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "")
    if ($0 == "") next
    cpu[$0] += pct
    mem_rss[$0] += rss
    mem_pct[$0] += pmem
    pids[$0] += 1
    comms[$0] = 1
  }
  END {
    for (k = 1; k <= 5; k++) {
      best = ""; best_v = -1
      for (c in comms) {
        if (c in used_cpu) continue
        if (cpu[c] > best_v) { best_v = cpu[c]; best = c }
      }
      if (best == "") break
      used_cpu[best] = 1
      emitted[best] = 1
      printf "topcpu\t%.1f\t%s\n", cpu[best], best
    }

    for (k = 1; k <= 5; k++) {
      best = ""; best_v = -1
      for (c in comms) {
        if (c in used_ram) continue
        if (mem_rss[c] > best_v) { best_v = mem_rss[c]; best = c }
      }
      if (best == "") break
      used_ram[best] = 1
      emitted[best] = 1
      printf "topram\t%.0f\t%.1f\t%s\n", mem_rss[best], mem_pct[best], best
    }

    for (k = 1; k <= 5; k++) {
      best = ""; best_v = -1
      for (c in comms) {
        if (c in used_both) continue
        score = (cpu[c] / ncores) + mem_pct[c]
        if (score > best_v) { best_v = score; best = c }
      }
      if (best == "") break
      used_both[best] = 1
      emitted[best] = 1
      printf "topboth\t%.1f\t%.0f\t%.1f\t%s\n", cpu[best], mem_rss[best], mem_pct[best], best
    }

    for (c in emitted) {
      if (pids[c] > 1) {
        printf "proccount\t%d\t%s\n", pids[c], c
      }
    }
  }
'
