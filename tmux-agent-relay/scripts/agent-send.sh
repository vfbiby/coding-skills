#!/usr/bin/env bash
# 往另一个 Agent 的输入框发一条消息并回车，然后确认它开始干活。
# 用法: agent-send.sh [-f] <pane> <message>
#   -f  不检查状态，强制发送（默认只在 idle 时发，working/limit/popup 时拒绝）
# 消息会被压成一行（换行在两家 TUI 里都可能提前提交）。
# 退出码: 0 已发出且看到 working；1 状态不允许；2 发出但没看到开始干活
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
force=0
[ "${1:-}" = "-f" ] && { force=1; shift; }
pane="${1:?用法: agent-send.sh [-f] <pane> <message>}"
msg="${2:?缺少消息}"
msg="$(printf '%s' "$msg" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g')"

IFS=$'\t' read -r state agent detail < <("$here/agent-state.sh" "${pane}")
if [ "$force" = 0 ] && [ "${state}" != idle ]; then
  echo "未发送：${pane} 当前状态 ${state}${detail:+（${detail}）}" >&2; exit 1
fi

tmux send-keys -t "${pane}" -l "$msg"
sleep 1
tmux send-keys -t "${pane}" Enter

for _ in $(seq 1 15); do
  sleep 1
  IFS=$'\t' read -r state agent detail < <("$here/agent-state.sh" "${pane}")
  if [ "${state}" = working ]; then echo "已发送，${pane}（${agent}）开始干活"; exit 0; fi
done
echo "已发送，但 15 秒内没看到 ${pane} 进入 working（当前 ${state}）" >&2
exit 2
