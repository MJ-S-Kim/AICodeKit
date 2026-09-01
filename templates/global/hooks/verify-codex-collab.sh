#!/bin/bash
# SubagentStop hook for the codex-collab agent (registered with matcher "codex-collab").
# Verifies the agent actually engaged Codex, i.e. emitted real mcp__codex-cli__codex
# tool_use events. Without those, the collaboration loop never happened.
#
# Fail-closed: every path where the check cannot be decided blocks (exit 2) rather
# than passing. A silent pass asserts dual-AI authorship that never occurred, which
# is the exact failure this hook exists to catch.
# `set -e` is deliberately omitted: jq is expected to return non-zero here and each
# such exit must be classified, not collapsed into a bare exit 1.
set -uo pipefail

# Uniform "cannot decide" exit. The reader of this stderr is the subagent, not a
# human, so the instruction has to be something the agent can actually act on:
# stop and report. Installing tools or fixing the harness is not its call.
block() {
  printf '[verification] codex-collab could not be verified: %s\n' "$1" >&2
  printf 'This is a harness/environment fault, not a task failure. Do NOT retry the\n' >&2
  printf 'task; stop and report this line to the user verbatim.\n' >&2
  exit 2
}

input="$(cat)"

# Re-entry guard, and it must come first: it has to work even when jq is missing,
# so it matches the raw payload instead of parsing it.
# SubagentStop's exit 2 does not end the subagent — it feeds stderr back and makes
# it continue. When the blocking condition is one the agent cannot satisfy (jq
# absent, transcript unreadable), blocking again would loop forever. Claude Code
# sets stop_hook_active on the re-entry, so the second pass always lets it stop.
# This is the one place the hook cannot stay fail-closed: the hook protocol offers
# no other way out, so an unverifiable run ends up reported rather than enforced.
case "$input" in
  *'"stop_hook_active":true'*|*'"stop_hook_active": true'*)
    printf '[verification] already blocked once; letting the agent stop to avoid a hook loop.\n' >&2
    exit 0
    ;;
esac

if ! command -v jq >/dev/null 2>&1; then
  block "jq is not on PATH, so the hook payload cannot be parsed."
fi

# agent_transcript_path is the subagent's own JSONL. transcript_path is the MAIN
# session's, and subagent tool calls are never written there — grepping that one
# was the original defect: the check could not see a real call even in principle,
# and passed instead on any stray mention of the tool name elsewhere in the session.
if ! transcript="$(printf '%s' "$input" | jq -r '.agent_transcript_path // empty')"; then
  block "jq failed to parse the SubagentStop payload."
fi

if [ -z "$transcript" ]; then
  block "the SubagentStop payload carried no agent_transcript_path."
fi

if [ ! -f "$transcript" ]; then
  block "agent_transcript_path points to a missing file: $transcript"
fi

# Count real tool_use events, not the tool name as text: the name appears in
# prompts, file contents and agent specs, so a substring match always passes.
# `fromjson? // empty` skips unparsable lines. The transcript is append-only and
# still being written while this hook runs, so only the final line can be partial;
# a blanket skip is therefore not a guard against some other corruption.
calls="$(jq -R -r '
  fromjson? // empty
  | select(.type == "assistant")
  | .message.content[]?
  | select(.type == "tool_use" and .name == "mcp__codex-cli__codex")
  | .name
' "$transcript" | wc -l)" || block "the transcript could not be read: $transcript"

if [ "$calls" -gt 0 ]; then
  exit 0
fi

cat >&2 <<'EOF'
[verification] codex-collab agent finished without any mcp__codex-cli__codex tool call.
This agent must engage Codex as a co-author through at least one iteration round.
Either: (a) re-run with proper invocation of mcp__codex-cli__codex per the agent spec,
or (b) if the task was trivial enough to skip collaboration, the user should have used
no agent at all.
EOF
exit 2
