#!/usr/bin/env bash
# Persistent X-day CPU and RAM process history collector and query tool.
# Uses only base Linux/Omarchy utilities (bash, awk, flock, date, getconf).

set -u

STATE_DIR="${OMASYS_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/omasys/history}"
LOCK_FILE="$STATE_DIR/collector.lock"
PREV_FILE="$STATE_DIR/prev_state.tsv"
MAINT_FILE="$STATE_DIR/.maint_ts"

clamp_int() {
  local raw="${1:-}" fallback="$2" min="$3" max="$4"
  if [[ ! "$raw" =~ ^-?[0-9]+$ ]]; then
    printf '%s\n' "$fallback"
    return
  fi
  if (( raw < min )); then
    printf '%s\n' "$min"
  elif (( raw > max )); then
    printf '%s\n' "$max"
  else
    printf '%s\n' "$raw"
  fi
}

now_epoch() {
  local raw="${OMASYS_NOW_EPOCH:-}"
  if [[ "$raw" =~ ^[0-9]+$ ]] && (( raw > 0 )); then
    printf '%s\n' "$raw"
  else
    date +%s
  fi
}

compact_day_file() {
  local file="$1"
  local tmp="${file}.tmp.$$"
  if awk -F'\t' '
    $1 == "S" && NF >= 7 {
      ts = $2 + 0
      h = int(ts / 3600) * 3600
      s_cnt[h] += 1
      s_dt[h] += $3 + 0
      s_cpu[h] += $4 + 0
      s_used[h] += $5 + 0
      s_tot[h] += $6 + 0
      s_nc[h] = $7 + 0
      hours[h] = 1
      next
    }
    $1 == "SH" && NF >= 8 {
      h = $2 + 0
      s_cnt[h] += $3 + 0
      s_dt[h] += $4 + 0
      s_cpu[h] += $5 + 0
      s_used[h] += $6 + 0
      s_tot[h] += $7 + 0
      s_nc[h] = $8 + 0
      hours[h] = 1
      next
    }
    $1 == "P" && NF >= 6 {
      ts = $2 + 0
      h = int(ts / 3600) * 3600
      c = $3
      key = h SUBSEP c
      p_cpu[key] += $4 + 0
      rss = $5 + 0
      p_rss[key] += rss
      if (rss > p_peak[key]) p_peak[key] = rss
      p_seen[key] += 1
      pids = $6 + 0
      if (pids > p_pids[key]) p_pids[key] = pids
      p_keys[key] = 1
      next
    }
    $1 == "PH" && NF >= 8 {
      h = $2 + 0
      c = $3
      key = h SUBSEP c
      p_cpu[key] += $4 + 0
      p_rss[key] += $5 + 0
      pk = $6 + 0
      if (pk > p_peak[key]) p_peak[key] = pk
      p_seen[key] += $7 + 0
      pids = $8 + 0
      if (pids > p_pids[key]) p_pids[key] = pids
      p_keys[key] = 1
      next
    }
    END {
      for (h in hours) {
        nc = s_nc[h] > 0 ? s_nc[h] : 1
        printf "SH\t%.0f\t%d\t%.0f\t%.4f\t%.0f\t%.0f\t%d\n", h, s_cnt[h], s_dt[h], s_cpu[h], s_used[h], s_tot[h], nc
      }
      for (key in p_keys) {
        split(key, parts, SUBSEP)
        h = parts[1]
        c = parts[2]
        printf "PH\t%.0f\t%s\t%.4f\t%.0f\t%.0f\t%d\t%d\n", h, c, p_cpu[key], p_rss[key], p_peak[key], p_seen[key], p_pids[key]
      }
    }
  ' "$file" >"$tmp"; then
    mv -f "$tmp" "$file"
  else
    rm -f "$tmp"
  fi
}

run_maintenance() {
  local now="$1" retention_days="$2"
  local last_maint=0 last_ret=0
  if [[ -r "$MAINT_FILE" ]]; then
    IFS=$'\t' read -r last_maint last_ret <"$MAINT_FILE" 2>/dev/null || true
    [[ "$last_maint" =~ ^[0-9]+$ ]] || last_maint=0
    [[ "$last_ret" =~ ^[0-9]+$ ]] || last_ret=0
  fi

  if (( last_maint > 0 && now >= last_maint && (now - last_maint) < 3600 && last_ret == retention_days )); then
    return 0
  fi

  local yesterday_utc prune_before_utc f base day
  yesterday_utc="$(date -u -d "@$((now - 86400))" +%Y-%m-%d)"
  prune_before_utc="$(date -u -d "@$((now - (retention_days + 1) * 86400))" +%Y-%m-%d)"

  shopt -s nullglob
  for f in "$STATE_DIR"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].tsv; do
    base="${f##*/}"
    day="${base%.tsv}"
    if [[ "$day" < "$prune_before_utc" ]]; then
      rm -f "$f"
      continue
    fi
    if [[ "$day" < "$yesterday_utc" ]]; then
      if grep -q $'^[SP]\t' "$f" 2>/dev/null; then
        compact_day_file "$f"
      fi
    fi
  done
  shopt -u nullglob

  local maint_tmp="${MAINT_FILE}.tmp.$$"
  printf '%s\t%s\n' "$now" "$retention_days" >"$maint_tmp" && mv -f "$maint_tmp" "$MAINT_FILE"
}

cmd_record() {
  local interval_sec retention_days now today_utc clk_tck page_kb day_file prev_tmp
  interval_sec="$(clamp_int "${1:-60}" 60 15 300)"
  retention_days="$(clamp_int "${2:-7}" 7 1 90)"

  mkdir -p "$STATE_DIR"
  exec 9>"$LOCK_FILE"
  flock -n 9 || exit 0

  now="$(now_epoch)"
  today_utc="$(date -u -d "@$now" +%Y-%m-%d)"
  clk_tck="$(getconf CLK_TCK 2>/dev/null || echo 100)"
  [[ "$clk_tck" =~ ^[0-9]+$ ]] && (( clk_tck > 0 )) || clk_tck=100
  local page_size
  page_size="$(getconf PAGESIZE 2>/dev/null || echo 4096)"
  [[ "$page_size" =~ ^[0-9]+$ ]] && (( page_size >= 1024 )) || page_size=4096
  page_kb="$(( page_size / 1024 ))"

  day_file="$STATE_DIR/${today_utc}.tsv"
  prev_tmp="${PREV_FILE}.tmp.$$"
  rm -f "$prev_tmp"

  shopt -s nullglob
  local proc_files=(/proc/[0-9]*/stat)
  shopt -u nullglob

  if (( ${#proc_files[@]} > 0 )); then
    printf '%s\n' "${proc_files[@]}" | awk \
      -v now="$now" \
      -v interval_sec="$interval_sec" \
      -v clk_tck="$clk_tck" \
      -v page_kb="$page_kb" \
      -v self_pid="$$" \
      -v prev_file="$PREV_FILE" \
      -v prev_tmp="$prev_tmp" \
      -v day_file="$day_file" \
      '
      BEGIN {
        cur_btime = 0
        cur_idle = 0
        cur_total = 0
        ncores = 0
        while ((getline sline < "/proc/stat") > 0) {
          if (sline ~ /^cpu[ \t]/) {
            n = split(sline, sf, /[ \t]+/)
            if (n >= 5) {
              idle_v = sf[5] + 0
              iow_v = (n >= 6) ? (sf[6] + 0) : 0
              cur_idle = idle_v + iow_v
              cur_total = 0
              for (i = 2; i <= n; i++) cur_total += sf[i] + 0
            }
          } else if (sline ~ /^cpu[0-9]+[ \t]/) {
            ncores++
          } else if (sline ~ /^btime[ \t]/) {
            split(sline, bf, /[ \t]+/)
            cur_btime = bf[2] + 0
          }
        }
        close("/proc/stat")
        if (ncores < 1) ncores = 1

        mem_total = 0
        mem_avail = -1
        mem_free = 0
        buffers = 0
        cached = 0
        while ((getline mline < "/proc/meminfo") > 0) {
          if (mline ~ /^MemTotal:/) { split(mline, mf, /[ \t]+/); mem_total = mf[2] + 0 }
          else if (mline ~ /^MemAvailable:/) { split(mline, mf, /[ \t]+/); mem_avail = mf[2] + 0 }
          else if (mline ~ /^MemFree:/) { split(mline, mf, /[ \t]+/); mem_free = mf[2] + 0 }
          else if (mline ~ /^Buffers:/) { split(mline, mf, /[ \t]+/); buffers = mf[2] + 0 }
          else if (mline ~ /^Cached:/) { split(mline, mf, /[ \t]+/); cached = mf[2] + 0 }
        }
        close("/proc/meminfo")
        avail = (mem_avail >= 0) ? mem_avail : (mem_free + buffers + cached)
        if (avail < 0) avail = 0
        mem_used_kb = mem_total - avail
        if (mem_used_kb < 0) mem_used_kb = 0

        prev_ts = 0
        prev_btime = 0
        prev_idle = 0
        prev_total = 0
        prev_count = 0
        while ((getline pline < prev_file) > 0) {
          np = split(pline, pf, "\t")
          if (pf[1] == "#" && np >= 5) {
            prev_ts = pf[2] + 0
            prev_btime = pf[3] + 0
            prev_idle = pf[4] + 0
            prev_total = pf[5] + 0
          } else if (np >= 3) {
            prev_ticks[pf[1] SUBSEP pf[2]] = pf[3] + 0
            prev_count++
          }
        }
        close(prev_file)

        dedup = 0
        if (prev_btime == cur_btime && prev_ts > 0 && now >= prev_ts && (now - prev_ts) < (interval_sec - 5)) {
          dedup = 1
          exit 0
        }

        dt = now - prev_ts
        valid = (prev_ts > 0 && prev_btime == cur_btime && dt > 0 && dt <= (interval_sec * 3))
        printf "#\t%d\t%d\t%.0f\t%.0f\n", now, cur_btime, cur_idle, cur_total > prev_tmp
      }
      {
        if (dedup) next
        path = $0
        if ((getline line < path) <= 0) {
          close(path)
          next
        }
        close(path)
        if (!match(line, /\(.*\)/)) next

        pid = substr(line, 1, RSTART - 1)
        gsub(/[ \t]+/, "", pid)
        if (pid == "" || pid == self_pid) next

        comm = substr(line, RSTART + 1, RLENGTH - 2)
        rest = substr(line, RSTART + RLENGTH)
        sub(/^[ \t]+/, "", rest)
        nf = split(rest, f, " ")
        if (nf < 22) next

        utime = f[12] + 0
        stime = f[13] + 0
        st = f[20] + 0
        rss_pages = f[22] + 0
        ticks = utime + stime

        printf "%s\t%.0f\t%.0f\n", pid, st, ticks > prev_tmp

        gsub(/[\000-\037\177]/, "", comm)
        gsub(/^[ \t]+|[ \t]+$/, "", comm)
        if (length(comm) > 32) comm = substr(comm, 1, 32)
        if (comm == "") next

        if (valid) {
          key = pid SUBSEP sprintf("%.0f", st)
          if (key in prev_ticks) {
            delta = ticks - prev_ticks[key]
            if (delta < 0) delta = 0
          } else if (prev_count > 0 && (cur_btime + (st / clk_tck)) >= (prev_ts - 2)) {
            delta = ticks
            max_d = dt * clk_tck * ncores
            if (delta > max_d) delta = max_d
          } else {
            delta = 0
          }

          csec = delta / clk_tck
          rkb = rss_pages * page_kb
          if (rkb < 0) rkb = 0
          if (csec > 0 || rkb > 0) {
            g_cpu[comm] += csec
            g_rss[comm] += rkb
            g_pids[comm] += 1
            comms[comm] = 1
          }
        }
      }
      END {
        if (dedup) exit 0
        close(prev_tmp)
        if (!valid || !(mem_total > 0)) exit 0

        td = cur_total - prev_total
        idl = cur_idle - prev_idle
        sys_cpu_pct = (td > 0) ? (1 - idl / td) * 100 : 0
        if (sys_cpu_pct < 0) sys_cpu_pct = 0
        if (sys_cpu_pct > 100) sys_cpu_pct = 100

        # Select union of top 15 by CPU time and top 15 by RSS.
        for (k = 1; k <= 15; k++) {
          best = ""
          best_v = 0
          for (c in comms) {
            if (c in picked_cpu) continue
            if (g_cpu[c] > best_v) {
              best_v = g_cpu[c]
              best = c
            }
          }
          if (best == "") break
          picked_cpu[best] = 1
          keep[best] = 1
        }

        for (k = 1; k <= 15; k++) {
          best = ""
          best_v = 0
          for (c in comms) {
            if (c in picked_rss) continue
            if (g_rss[c] > best_v) {
              best_v = g_rss[c]
              best = c
            }
          }
          if (best == "") break
          picked_rss[best] = 1
          keep[best] = 1
        }

        printf "S\t%d\t%d\t%.2f\t%.0f\t%.0f\t%d\n", now, dt, sys_cpu_pct, mem_used_kb, mem_total, ncores >> day_file
        for (c in keep) {
          printf "P\t%d\t%s\t%.4f\t%.0f\t%d\n", now, c, g_cpu[c], g_rss[c], g_pids[c] >> day_file
        }
        close(day_file)
      }
      '
  fi

  if [[ -f "$prev_tmp" ]]; then
    mv -f "$prev_tmp" "$PREV_FILE"
  fi

  run_maintenance "$now" "$retention_days"
}

cmd_query() {
  local window_sec limit now cutoff cutoff_date today_date
  window_sec="$(clamp_int "${1:-86400}" 86400 60 7776000)"
  limit="$(clamp_int "${2:-6}" 6 1 20)"

  if [[ ! -d "$STATE_DIR" ]]; then
    printf 'meta\t0\t0\t0\t0\t0\t0\t0\n'
    return 0
  fi

  now="$(now_epoch)"
  cutoff="$(( now - window_sec ))"
  (( cutoff < 0 )) && cutoff=0
  cutoff_date="$(date -u -d "@$cutoff" +%Y-%m-%d)"
  today_date="$(date -u -d "@$now" +%Y-%m-%d)"

  local files=() f base day
  shopt -s nullglob
  for f in "$STATE_DIR"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].tsv; do
    base="${f##*/}"
    day="${base%.tsv}"
    if [[ ! "$day" < "$cutoff_date" && ! "$day" > "$today_date" ]]; then
      files+=("$f")
    fi
  done
  shopt -u nullglob

  if (( ${#files[@]} == 0 )); then
    printf 'meta\t0\t0\t0\t0\t0\t0\t0\n'
    return 0
  fi

  awk -F'\t' -v cutoff="$cutoff" -v limit="$limit" '
    $1 == "S" && NF >= 7 {
      ts = $2 + 0
      if (ts < cutoff) next
      dt = $3 + 0
      nc = ($7 + 0 > 0) ? ($7 + 0) : 1
      total_samples += 1
      observed_sec += dt
      observed_core_sec += dt * nc
      sys_cpu_sum += $4 + 0
      mem_used_sum += $5 + 0
      mem_total_sum += $6 + 0
      if (oldest_ts == 0 || ts < oldest_ts) oldest_ts = ts
      if (ts > newest_ts) newest_ts = ts
      next
    }
    $1 == "SH" && NF >= 8 {
      hts = $2 + 0
      if (hts < cutoff) next
      cnt = $3 + 0
      dt = $4 + 0
      nc = ($8 + 0 > 0) ? ($8 + 0) : 1
      total_samples += cnt
      observed_sec += dt
      observed_core_sec += dt * nc
      sys_cpu_sum += $5 + 0
      mem_used_sum += $6 + 0
      mem_total_sum += $7 + 0
      if (oldest_ts == 0 || hts < oldest_ts) oldest_ts = hts
      if (hts > newest_ts) newest_ts = hts
      next
    }
    $1 == "P" && NF >= 6 {
      ts = $2 + 0
      if (ts < cutoff) next
      c = $3
      if (c == "") next
      cpu_sec[c] += $4 + 0
      rss = $5 + 0
      rss_sum[c] += rss
      if (rss > rss_peak[c]) rss_peak[c] = rss
      seen[c] += 1
      pids = $6 + 0
      if (pids > max_pids[c]) max_pids[c] = pids
      comms[c] = 1
      next
    }
    $1 == "PH" && NF >= 8 {
      hts = $2 + 0
      if (hts < cutoff) next
      c = $3
      if (c == "") next
      cpu_sec[c] += $4 + 0
      rss_sum[c] += $5 + 0
      pk = $6 + 0
      if (pk > rss_peak[c]) rss_peak[c] = pk
      seen[c] += $7 + 0
      pids = $8 + 0
      if (pids > max_pids[c]) max_pids[c] = pids
      comms[c] = 1
      next
    }
    END {
      if (!(total_samples > 0)) {
        printf "meta\t0\t0\t0\t0\t0\t0\t0\n"
        exit 0
      }

      avg_sys_cpu = sys_cpu_sum / total_samples
      avg_mem_used = mem_used_sum / total_samples
      avg_mem_total = mem_total_sum / total_samples

      printf "meta\t%d\t%.0f\t%.2f\t%.0f\t%.0f\t%.0f\t%.0f\n", total_samples, observed_sec, avg_sys_cpu, avg_mem_used, avg_mem_total, oldest_ts, newest_ts

      for (c in comms) {
        c_pct[c] = (observed_core_sec > 0) ? ((cpu_sec[c] / observed_core_sec) * 100) : 0
        if (c_pct[c] > 100) c_pct[c] = 100
        r_avg[c] = rss_sum[c] / total_samples
        r_pct[c] = (avg_mem_total > 0) ? ((r_avg[c] / avg_mem_total) * 100) : 0
        if (r_pct[c] > 100) r_pct[c] = 100
        b_score[c] = c_pct[c] + r_pct[c]
      }

      for (k = 1; k <= limit; k++) {
        best = ""; best_v = 0
        for (c in comms) {
          if (c in used_cpu) continue
          if (cpu_sec[c] > best_v) { best_v = cpu_sec[c]; best = c }
        }
        if (best == "") break
        used_cpu[best] = 1
        printf "cpu\t%s\t%.2f\t%.2f\t%.0f\t%.0f\t%.2f\t%d\n", best, c_pct[best], cpu_sec[best], r_avg[best], rss_peak[best], r_pct[best], max_pids[best]
      }

      for (k = 1; k <= limit; k++) {
        best = ""; best_v = 0
        for (c in comms) {
          if (c in used_ram) continue
          if (r_avg[c] > best_v) { best_v = r_avg[c]; best = c }
        }
        if (best == "") break
        used_ram[best] = 1
        printf "ram\t%s\t%.2f\t%.2f\t%.0f\t%.0f\t%.2f\t%d\n", best, c_pct[best], cpu_sec[best], r_avg[best], rss_peak[best], r_pct[best], max_pids[best]
      }

      for (k = 1; k <= limit; k++) {
        best = ""; best_v = 0
        for (c in comms) {
          if (c in used_both) continue
          if (b_score[c] > best_v) { best_v = b_score[c]; best = c }
        }
        if (best == "") break
        used_both[best] = 1
        printf "both\t%s\t%.2f\t%.2f\t%.0f\t%.0f\t%.2f\t%d\n", best, c_pct[best], cpu_sec[best], r_avg[best], rss_peak[best], r_pct[best], max_pids[best]
      }
    }
  ' "${files[@]}"
}

cmd_clear() {
  if [[ ! -d "$STATE_DIR" ]]; then
    return 0
  fi
  exec 9>"$LOCK_FILE"
  flock 9 || exit 1

  shopt -s nullglob
  local f
  for f in "$STATE_DIR"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].tsv; do
    rm -f "$f"
  done
  shopt -u nullglob
  rm -f "$PREV_FILE" "$MAINT_FILE"
}

case "${1:-}" in
  record) shift; cmd_record "$@" ;;
  query)  shift; cmd_query "$@" ;;
  clear)  cmd_clear ;;
  *)
    echo "Usage: history.sh <record [interval_sec] [retention_days] | query [window_sec] [limit] | clear>" >&2
    exit 2
    ;;
esac
