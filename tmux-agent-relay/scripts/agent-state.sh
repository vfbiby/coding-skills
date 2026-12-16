#!/usr/bin/env bash
# 判断一个 tmux pane 里的 Agent（Codex / Claude Code）当前处于什么状态。
# 用法: agent-state.sh <pane>        例: agent-state.sh mt9:6.1
# 输出一行: <state>\t<agent>\t<detail>
#   state: working | idle | limit | popup | gone
#   agent: codex | claude | unknown
#   detail: limit 时为恢复时间（原文），其余为空
# 只看屏幕底部，历史里残留的旧"额度用完"不算数。
set -euo pipefail
pane="${1:?用法: agent-state.sh <pane>}"

if [ -z "$(tmux display-message -p -t "$pane" '#{pane_id}' 2>/dev/null || true)" ]; then
  printf 'gone\tunknown\t\n'; exit 0
fi
cmd="$(tmux display-message -p -t "$pane" '#{pane_current_command}' 2>/dev/null || true)"
screen="$(tmux capture-pane -p -t "$pane" 2>/dev/null || true)"
bottom="$(printf '%s\n' "$screen" | { grep -v '^[[:space:]]*$' || true; } | tail -n 14)"

agent=unknown
case "$cmd" in
  codex*) agent=codex ;;
  claude*) agent=claude ;;
  *)
    if grep -q 'Ask Codex to do anything\|for agents · ? for shortcuts' <<<"$screen"; then agent=codex
    elif grep -q 'shift+tab to cycle\|? for shortcuts' <<<"$screen"; then agent=claude
    fi ;;
esac
[ "$agent" = unknown ] && [ -z "$screen" ] && { printf 'gone\tunknown\t\n'; exit 0; }

# 1) 选项弹窗（两家都有：编号选项 + 回车选择提示）
if grep -qE 'enter select · esc back|Enter to (confirm|select)|Esc to cancel|❯ *[0-9]+\.' <<<"$bottom"; then
  printf 'popup\t%s\t\n' "$agent"; exit 0
fi
# 2) 正在干活
if grep -qE 'esc to interrupt|Esc to interrupt' <<<"$bottom"; then
  printf 'working\t%s\t\n' "$agent"; exit 0
fi
# 3) 额度用完（只看底部；Codex 状态栏 5h 0% left 也算）
limit_line="$(grep -E "hit your usage limit|usage limit reached|limit reached|5-hour limit|Weekly limit" <<<"$bottom" | tail -n1 || true)"
# Codex 状态栏若显示 5h N% left 且 N>0，说明额度已恢复，屏上残留的旧提示不算
left="$(grep -oE '5h [0-9]+% left' <<<"$bottom" | tail -n1 | sed -E 's/^5h ([0-9]+)% left$/\1/' || true)"
if [ -n "$left" ] && [ "$left" -gt 0 ]; then limit_line=""; fi
if [ -n "$limit_line" ] || [ "$left" = 0 ]; then
  reset="$(grep -oE '(try again at|resets?( at)?) [0-9]{1,2}(:[0-9]{2})? ?([AaPp][Mm])?' <<<"$(printf '%s\n%s' "$limit_line" "$bottom")" | tail -n1 | sed -E 's/^(try again at|resets?( at)?) //')"
  printf 'limit\t%s\t%s\n' "$agent" "$reset"; exit 0
fi
printf 'idle\t%s\t\n' "$agent"
