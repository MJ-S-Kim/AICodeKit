#!/bin/bash
# SubagentStop hook for codex-collab agent.
# Verifies the agent actually engaged Codex (called mcp__codex-cli__codex).
# Without that call, the collaboration loop didn't happen.

set -u

input="$(cat)"
transcript="$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null)"

if [ -z "$transcript" ] || [ ! -f "$transcript" ]; then
  exit 0
fi

if grep -q 'mcp__codex-cli__codex' "$transcript" 2>/dev/null; then
  exit 0
fi

cat >&2 <<'EOF'
[verification] codex-collab agent finished without calling mcp__codex-cli__codex.
This agent must engage Codex as a co-author through at least one iteration round.
Either: (a) re-run with proper invocation of mcp__codex-cli__codex per the agent spec,
or (b) if the task was trivial enough to skip collaboration, the user should have used
no agent at all.
EOF
exit 2
