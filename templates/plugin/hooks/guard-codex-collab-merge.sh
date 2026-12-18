#!/bin/bash
# PreToolUse(Bash) hook — registered by the ak plugin's hooks/hooks.json with matcher
# "Bash". Blocks the codex-collab agent's squash-merge into the default branch unless
# the agent's own transcript already shows a real Codex call.
#
# Why PreToolUse and not only the SubagentStop check (verify-codex-collab.sh):
#   1. codex-collab merges in Step 4, *before* it stops, so SubagentStop can only
#      object after the merge commit already exists on the default branch.
#   2. When the agent runs in the background (run_in_background), its result has
#      already been handed over when SubagentStop fires, so its exit 2 changes
#      nothing (measured 2026-12-06).
# PreToolUse exit 2 prevents the Bash call from running and feeds stderr to the
# agent, in the foreground and the background alike. verify-codex-collab.sh stays
# as the second line of defense.
#
# Fast path: matcher "Bash" means this runs on EVERY Bash call of EVERY session where
# the plugin is on. So the first test is a raw-string match on the payload — no jq —
# and anything that is not a codex-collab subagent exits 0 there. That keeps
# ordinary sessions unaffected even on machines without jq, and costs only a bash
# start-up per call. Inside a JSON string every `"` is escaped, so the pattern
# `"agent_type": "ak:codex-collab"` cannot be produced by command text (e.g. a grep
# for the agent name); only the real top-level key matches. The main session's
# payload has no agent_type key at all. Breaks if Claude Code stops sending
# agent_type for subagents: the guard then passes silently (SubagentStop remains).
#
# Transcript location: payloads carry no agent_transcript_path (Claude Code 2.1.346);
# transcript_path is the MAIN session's JSONL, where subagent tool calls are never
# written. The subagent's JSONL is derived as
#   <dir of transcript_path>/<session_id>/subagents/agent-<agent_id>.jsonl
# which is an UNDOCUMENTED convention (observed 9/9, foreground and background; the
# earlier tool_use events are already on disk at PreToolUse time). If a future
# version provides agent_transcript_path it is used instead. If the convention
# changes and that key is still absent, the derived file is missing, this hook
# fails closed, and EVERY codex-collab merge is blocked and reported HELD/
# MISCONFIGURED until this derivation is updated — loud, never a silent pass.
# No other agent and no main-session command is affected by that breakage.
#
# Fail-closed: anything that prevents a decision (jq missing, unparsable payload,
# missing field, missing filter or transcript, read error) blocks with exit 2, as
# does a transcript with zero Codex calls.
# `set -e` is deliberately omitted for the same reason as in verify-codex-collab.sh:
# jq is expected to return non-zero here and each such exit must be classified, not
# collapsed into a bare exit 1.
set -uo pipefail

COLLAB_AGENT='ak:codex-collab'
SUBAGENT_TRANSCRIPT_PREFIX='subagents/agent-'

input="$(cat)"

agent_re="\"agent_type\"[[:space:]]*:[[:space:]]*\"$COLLAB_AGENT\""
if ! [[ $input =~ $agent_re ]]; then
  exit 0
fi

# The reader of this stderr is the codex-collab agent. It must not "fix" a block by
# landing the changes another way, so the instruction is explicit. $1 = reason,
# $2 = status to report (HELD: no Codex call; MISCONFIGURED: could not decide).
block() {
  printf '[merge guard] codex-collab squash-merge blocked: %s\n' "$1" >&2
  printf 'Do NOT put the changes into the default branch any other way (cherry-pick,\n' >&2
  printf 'direct commit, reset, etc.). Stop, report %s, and relay the [merge guard]\n' "$2" >&2
  printf 'line above to the user verbatim.\n' >&2
  exit 2
}

undecidable() {
  block "$1" MISCONFIGURED
}

if ! command -v jq >/dev/null 2>&1; then
  undecidable "jq is not on PATH, so the hook payload cannot be parsed."
fi

# Top-level string field of the payload, empty if absent. -b keeps a native
# Windows jq.exe from appending CR, which would make "ak:codex-collab\r" compare
# unequal below — a silent pass.
field() {
  printf '%s' "$input" | jq -b -r --arg k "$1" '.[$k] // empty'
}

# Exact check — the raw match above is only a pre-filter.
if ! agent_type="$(field agent_type)"; then
  undecidable "jq failed to parse the PreToolUse payload."
fi
if [ "$agent_type" != "$COLLAB_AGENT" ]; then
  exit 0
fi

if ! command="$(printf '%s' "$input" | jq -b -er '.tool_input.command | strings')" || [ -z "$command" ]; then
  undecidable "expected a nonempty string in tool_input.command."
fi

# Join continuations for the pre-filter too, even if one splits a word.
# Pass the original command to jq so it can identify heredoc bodies first.
case "${command//\\$'\n'/}" in
  *merge*--squash*) ;;
  *) exit 0 ;;
esac

filter="$(dirname "${BASH_SOURCE[0]}")/codex-calls.jq"
if [ ! -f "$filter" ]; then
  undecidable "the shared filter is missing: $filter"
fi

# What is a target — and why a Codex call never is — is defined in codex-calls.jq
# (command mode), next to the Codex-call detector it reuses. Only a real
# `git ... merge ... --squash` outside heredoc bodies goes on to the transcript check.
if ! kind="$(jq -b -n -r --arg command "$command" -f "$filter")"; then
  undecidable "jq failed to classify the command with $filter."
fi
case "$kind" in
  codex-call|other) exit 0 ;;
  squash-merge) ;;
  *) undecidable "unexpected command class from $filter: $kind" ;;
esac

if ! transcript="$(field agent_transcript_path)"; then
  undecidable "jq failed to read agent_transcript_path."
fi
if [ -z "$transcript" ]; then
  if ! { main_transcript="$(field transcript_path)" \
           && session_id="$(field session_id)" \
           && agent_id="$(field agent_id)"; }; then
    undecidable "jq failed to read transcript_path/session_id/agent_id."
  fi
  if [ -z "$main_transcript" ] || [ -z "$session_id" ] || [ -z "$agent_id" ]; then
    undecidable "the payload lacks transcript_path, session_id or agent_id, so the subagent transcript cannot be located."
  fi
  # Strip the file name with either separator: Windows payloads may use backslashes.
  transcript="${main_transcript%[/\\]*}/$session_id/$SUBAGENT_TRANSCRIPT_PREFIX$agent_id.jsonl"
fi
if [ ! -f "$transcript" ]; then
  undecidable "the subagent transcript is missing: $transcript (derivation convention changed?)"
fi

calls="$(jq -R -r -f "$filter" "$transcript" | wc -l)" || undecidable "the transcript could not be read: $transcript"

if [ "$calls" -gt 0 ]; then
  exit 0
fi

block "the agent's transcript shows no Codex call (neither mcp__codex-cli__codex nor a Bash run of \`codex-run.sh <deadline> [--run …] codex exec\`), so this merge would claim a collaboration that never happened." HELD
