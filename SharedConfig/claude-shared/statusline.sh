#!/bin/bash
# Status line: the profile (with more than one), the active model (and effort
# level, when reported), then directory, branch, context usage and cost.
# Input fields verified against code.claude.com/docs/en/statusline.

set -uo pipefail
input=$(cat)
command -v jq >/dev/null 2>&1 || { echo ""; exit 0; }

MODEL=$(printf '%s' "$input" | jq -r '.model.display_name // "?"')
DIR=$(printf '%s' "$input"   | jq -r '.workspace.current_dir // .cwd // ""')
PCT=$(printf '%s' "$input"   | jq -r '.context_window.used_percentage // empty' | cut -d. -f1)
COST=$(printf '%s' "$input"  | jq -r '.cost.total_cost_usd // empty')
EFFORT=$(printf '%s' "$input" | jq -r '.effort.level // empty' 2>/dev/null)

# Claude Profile Switcher starts each profile with its own folder.
PROFILE=""
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
  PROFILE=$(jq -r --arg dir "$CLAUDE_CONFIG_DIR" \
    'select((.profiles | length) > 1) | .profiles[] | select(.cliPath == $dir) | .name' \
    "$HOME/.config/claude-profile-switcher/dispatcher.json" 2>/dev/null | tr -d '\\')

  # The app shows how much of the plan's limits is used. Only Claude Code knows,
  # and it tells status lines. A session that was idle for a while repeats its
  # old values; those must not replace what another session saved since.
  LIMITS=$(printf '%s' "$input" | jq -c '.rate_limits // empty' 2>/dev/null)
  if [ -n "$LIMITS" ]; then
    USAGE="$CLAUDE_CONFIG_DIR/.claude-profile-usage.json"
    SESSION=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null | tr -cd 'A-Za-z0-9-')
    LAST="${TMPDIR:+${SESSION:+$TMPDIR/claude-profile-usage-$SESSION}}"
    if [ -z "$LAST" ] || [ "$LIMITS" != "$(cat "$LAST" 2>/dev/null)" ] ||
      [ "$LIMITS" = "$(jq -c '.rate_limits' "$USAGE" 2>/dev/null)" ]; then
      # Written in one go, so the app never sees half a file.
      if TMP=$(mktemp "$USAGE.XXXXXX" 2>/dev/null); then
        printf '{"read_at":%s,"rate_limits":%s}\n' "$(date +%s)" "$LIMITS" > "$TMP" && mv -f "$TMP" "$USAGE"
      fi
      [ -n "$LAST" ] && printf '%s\n' "$LIMITS" > "$LAST"
    fi
  fi
fi

DIM=$'\033[2m'; RESET=$'\033[0m'
BOLD=$'\033[1m'; ORANGE=$'\033[38;5;209m'; BLUE=$'\033[38;5;75m'

parts="${BOLD}${BLUE}${MODEL}${RESET}"
[ -n "$PROFILE" ] && parts="${BOLD}${PROFILE}${RESET} ${DIM}·${RESET} $parts"
[ -n "${EFFORT:-}" ] && parts="$parts ${DIM}${EFFORT}${RESET}"

if [ -n "$DIR" ]; then
  parts="$parts ${DIM}·${RESET} $(basename "$DIR")"
  BRANCH=$(git -C "$DIR" rev-parse --abbrev-ref HEAD 2>/dev/null)
  [ -n "$BRANCH" ] && parts="$parts ${DIM}(${BRANCH})${RESET}"
fi

# Context usage is only shown once it starts to matter. Thresholds are tuned
# for a 1M window: 25% is already ~250k tokens, which is where occupancy starts
# to cost both quality (attention dilution) and money (resent every turn).
if [ -n "${PCT:-}" ] && [ "$PCT" -ge 25 ] 2>/dev/null; then
  if [ "$PCT" -ge 50 ]; then parts="$parts ${DIM}·${RESET} ${ORANGE}${PCT}% ctx${RESET}"
  else parts="$parts ${DIM}· ${PCT}% ctx${RESET}"; fi
fi

if [ -n "${COST:-}" ]; then
  C=$(printf '%.2f' "$COST" 2>/dev/null) && [ "$C" != "0.00" ] && parts="$parts ${DIM}· \$${C}${RESET}"
fi

printf '%b\n' "$parts"
