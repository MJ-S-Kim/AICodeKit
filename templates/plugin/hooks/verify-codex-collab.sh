#!/bin/bash
# SubagentStop hook for the codex-collab agent — registered by the ak plugin's hooks/hooks.json
# with matcher "ak:codex-collab" (exact match: a bare "codex-collab" never fires for the plugin agent).
# Verifies the agent actually engaged Codex, i.e. emitted at least one real tool_use
# that calls Codex. Without one, the collaboration loop never happened.
# Two call paths count, because during the MCP -> `codex exec` migration machines are
# mixed (a machine on the old standard still calls MCP, one on the new standard runs
# the CLI) and either is a genuine attempt:
#   - legacy: an mcp__codex-cli__codex tool_use;
#   - CLI:    a Bash tool_use whose command *executes* the standard frame
#             `codex-run.sh <deadline> codex exec ...` (resume included).
# Scope is unchanged: this counts attempts only. Whether a round succeeded is the
# agent's responsibility, not this hook's.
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
#
# The CLI path is matched on the Bash command, and a bare "codex exec" substring is
# not enough: it also appears in heredoc prompt bodies, in grep/cat of the specs, and
# in `codex exec --help`. So a command counts only when, after heredoc bodies are
# dropped, the wrapper sits at a command position (line start or right after ; & | ( )
# and is followed by `<digits> codex exec`, without --help/-h in that command.
# Backslash-newline continuations are joined before matching.
# Accepted wrapper paths: ~/.claude/hooks/,
# $HOME/.claude/hooks/ (or ${HOME}, optionally double-quoted), or any absolute path
# ending in /.claude/hooks/. This is a line scanner, not a shell parser: a quoted
# string that itself contains "; ~/.claude/hooks/codex-run.sh 1 codex exec" would
# still count. That only matters for deliberately contrived commands, and a false
# pass there is far cheaper than a real parser in a fail-closed hook.
# Help detection is lexical too: --help/-h inside an inline quoted prompt may
# reject a real call. The standard stdin/heredoc prompt frame avoids that ambiguity.
calls="$(jq -R -r '
  # Drop heredoc bodies. Each `<<WORD` / `<<-WORD` / `<<'"'"'WORD'"'"'` / `<<"WORD"` on a
  # line queues a delimiter; following lines are body until a line equals the
  # delimiter (leading tabs stripped for <<-). `<<<` here-strings are not heredocs.
  def strip_heredocs:
    reduce split("\n")[] as $l ({out: [], q: []};
      if (.q | length) > 0 then
        (if .q[0].dash then ($l | sub("^\t+"; "")) else $l end) as $t
        | if $t == .q[0].w then .q |= .[1:] else . end
      else
        .out += [$l]
        | .q = [ $l | scan("(?<!<)<<(?!<)(-?)[ \t]*(?:\"([^\"]*)\"|'"'"'([^'"'"']*)'"'"'|([^ \t;&|<>()\"'"'"']+))")
                 | {dash: (.[0] == "-"), w: (.[1] // .[2] // .[3])} ]
      end)
    | .out | join("\n");

  fromjson? // empty
  | select(.type == "assistant")
  | .message.content[]?
  | select(.type == "tool_use")
  | select(
      .name == "mcp__codex-cli__codex"
      or (.name == "Bash"
          and ((.input.command? // "") | type == "string")
          and (.input.command | strip_heredocs | gsub("\\\\\n"; "")
               # Oniguruma here anchors ^/$ to the whole string only, hence the explicit \n.
               | test("(^|\n|[;&|(])[ \t]*(~|\"?(\\$HOME|\\$\\{HOME\\}|/[^ \t;&|()]*)?)/\\.claude/hooks/codex-run\\.sh\"?[ \t]+[0-9]+[ \t]+codex[ \t]+exec(?![^\n;&|]*[ \t][\"'"'"']?(--help|-h)[\"'"'"']?([ \t\n;&|()<>]|$))([ \t\n]|$)")))
    )
  | .name
' "$transcript" | wc -l)" || block "the transcript could not be read: $transcript"

if [ "$calls" -gt 0 ]; then
  exit 0
fi

cat >&2 <<'EOF'
[verification] codex-collab agent finished without any Codex call (neither an
mcp__codex-cli__codex tool call nor a Bash run of `codex-run.sh <deadline> codex exec`).
This agent must engage Codex as a co-author through at least one iteration round.
Either: (a) re-run with a proper Codex invocation per the agent spec,
or (b) if the task was trivial enough to skip collaboration, the user should have used
no agent at all.
EOF
exit 2
