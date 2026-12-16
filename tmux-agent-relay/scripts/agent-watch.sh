#!/usr/bin/env bash
# 脱离会话的督工循环：不依赖调度方自己的定时器（Codex 没有 cron；Claude 的 CronCreate 关窗即失效）。
# 用法: agent-watch.sh <pane> [选项]
#   --start HH:MM        到这个时间才开始（默认立刻）
#   --until "YYYY-MM-DD HH:MM"  到点退出（默认 12 小时后）
#   --every 秒           巡查间隔（默认 900）
#   --msg 文本           对方停下（idle）时发的话（默认"继续"）
#   --max-nudges N       最多推几次（默认 40），防止对方真做完了还被一直推
#   --log 文件           日志（默认 $TMPDIR/agent-watch-<pane>.log）
# 规则：working 不打扰；limit 记下恢复时间，等过了再发；popup 记日志不乱按（交给有判断力的调度方）；
#       idle 发 --msg；gone 退出。
# 建议用 nohup 起：nohup agent-watch.sh mt9:6.1 --msg '继续…' >/dev/null 2>&1 &
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pane="${1:?用法: agent-watch.sh <pane> [选项]}"; shift
start=""; until_ts=$(( $(date +%s) + 43200 )); every=900; msg="继续"; max=40
log="${TMPDIR:-/tmp}/agent-watch-${pane//[:.]/-}.log"
while [ $# -gt 0 ]; do
  case "$1" in
    --start) start="$2"; shift 2 ;;
    --until) until_ts=$(date -j -f "%Y-%m-%d %H:%M" "$2" +%s); shift 2 ;;
    --every) every="$2"; shift 2 ;;
    --msg) msg="$2"; shift 2 ;;
    --max-nudges) max="$2"; shift 2 ;;
    --log) log="$2"; shift 2 ;;
    *) echo "未知参数 $1" >&2; exit 2 ;;
  esac
done
say() { echo "$(date '+%F %T') $*" >> "$log"; }
to_epoch() { # "4:17 AM" / "2pm" / "14:26" -> 今天（已过则明天）该时刻的秒数；解析不了回 0
  local t h m ap ts
  t="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
  if [[ "$t" =~ ^([0-9]{1,2})(:([0-9]{2}))?(am|pm)?$ ]]; then
    h=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[3]:-0})); ap="${BASH_REMATCH[4]}"
    [ "$ap" = pm ] && [ "$h" -lt 12 ] && h=$((h + 12))
    [ "$ap" = am ] && [ "$h" -eq 12 ] && h=0
    ts=$(date -j -f "%Y-%m-%d %H:%M:%S" "$(date +%F) $(printf '%02d:%02d:00' "$h" "$m")" +%s)
    [ "$ts" -lt "$(date +%s)" ] && ts=$((ts + 86400))
    echo "$ts"
  else
    echo 0
  fi
}
if [ -n "${start}" ]; then
  s=$(to_epoch "${start}"); say "等待到 ${start} 开始"
  while [ "$(date +%s)" -lt "$s" ]; do sleep 30; done
fi
say "开始督工 ${pane}，每 ${every}s，消息：${msg}"
nudges=0; resume_at=0
while [ "$(date +%s)" -lt "$until_ts" ]; do
  IFS=$'\t' read -r state agent detail < <("$here/agent-state.sh" "${pane}")
  now=$(date +%s)
  case "$state" in
    gone) say "pane 不在了，退出"; exit 0 ;;
    working) say "working" ;;
    popup) say "popup：有选项弹窗，未自动处理" ;;
    limit)
      if [ -n "${detail}" ]; then resume_at=$(( $(to_epoch "${detail}") + 120 )); fi
      say "limit，恢复时间 ${detail:-未知}" ;;
    idle)
      if [ "$resume_at" -gt "$now" ]; then say "idle 但未到恢复时间，等待"
      elif [ "${nudges}" -ge "${max}" ]; then say "已推 ${max} 次，停止"; exit 0
      else
        nudges=$((nudges+1))
        if "$here/agent-send.sh" "${pane}" "${msg}" >>"$log" 2>&1; then say "已推第 ${nudges} 次"
        else say "第 ${nudges} 次发送后未确认开始干活"; fi
      fi ;;
  esac
  # 有已知恢复时间时，睡到恢复点（不超过 every 的 4 倍），否则按 every
  sl=${every}
  if [ "$state" = limit ] && [ "$resume_at" -gt "$now" ]; then
    sl=$(( resume_at - now )); [ "$sl" -gt $((every*4)) ] && sl=$((every*4))
  fi
  sleep "$sl"
done
say "到截止时间，退出"
