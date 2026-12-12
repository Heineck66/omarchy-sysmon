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

ps -eo pid=,pcpu=,comm= --sort=-pcpu 2>/dev/null | awk -v self="$$" '
  NF >= 3 {
    pid = $1
    pct = $2
    $1 = ""; $2 = ""
    sub(/^[ \t]+/, "")
    if (pid == self || $0 == "ps" || $0 == "awk") next
    count++
    if (count <= 5) printf "topcpu\t%s\t%s\n", pct, $0
  }
'

ps -eo rss=,pmem=,comm= --sort=-rss 2>/dev/null | awk '
  NR <= 5 && NF >= 3 {
    rss = $1
    pmem = $2
    $1 = ""; $2 = ""
    sub(/^[ \t]+/, "")
    printf "topram\t%s\t%s\t%s\n", rss, pmem, $0
  }
'
