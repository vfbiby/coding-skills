#!/usr/bin/env bash
# 列出所有 tmux pane 里跑着的 Codex / Claude Code，以及各自状态。
# 用法: agent-panes.sh [关键词]   关键词可选：只列屏幕内容里含该词的 pane（用来认出"那个窗口"）
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
needle="${1:-}"
self="${TMUX_PANE:-}"
tmux list-panes -a -F '#{pane_id} #{session_name}:#{window_index}.#{pane_index} #{window_name} #{pane_current_command}' |
while read -r pid target wname cmd; do
  case "$cmd" in codex*|claude*|node*) ;; *) continue ;; esac
  if [ -n "$needle" ] && ! tmux capture-pane -p -t "$target" -S -200 | grep -qF -- "$needle"; then continue; fi
  IFS=$'\t' read -r state agent detail < <("$here/agent-state.sh" "$target")
  [ "$agent" = unknown ] && continue
  mark=""; [ "$pid" = "$self" ] && mark=" (自己)"
  printf '%-14s %-6s %-8s %-10s %s%s\n' "$target" "$agent" "$state" "${detail:--}" "$wname" "$mark"
done
