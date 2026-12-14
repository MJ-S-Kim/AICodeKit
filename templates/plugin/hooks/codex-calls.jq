# Shared Codex-call detector for the codex-collab hooks — the single definition of
# "this transcript shows a real Codex call". Used by verify-codex-collab.sh
# (SubagentStop) and guard-codex-collab-merge.sh (PreToolUse); keep it in one place
# so the two checks cannot drift apart.
#
# Invocation: jq -R -r -f codex-calls.jq <transcript.jsonl>
# (-R: each JSONL line arrives as a raw string so a partial line can be skipped.)
# Output: one line per counted call (the tool name). Callers count lines.
#
# Two call paths count, because during the MCP -> `codex exec` migration machines are
# mixed (a machine on the old standard still calls MCP, one on the new standard runs
# the CLI) and either is a genuine attempt:
#   - legacy: an mcp__codex-cli__codex tool_use;
#   - CLI:    a Bash tool_use whose command *executes* the standard frame
#             `codex-run.sh <deadline> codex exec ...` (resume included).
# This counts attempts only — whether a round succeeded is the agent's call.
#
# Count real tool_use events, not the tool name as text: the name appears in
# prompts, file contents and agent specs, so a substring match always passes.
# `fromjson? // empty` skips unparsable lines. The transcript is append-only and
# still being written while the hooks run, so only the final line can be partial;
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

# Drop heredoc bodies. Each `<<WORD` / `<<-WORD` / `<<'WORD'` / `<<"WORD"` on a
# line queues a delimiter; following lines are body until a line equals the
# delimiter (leading tabs stripped for <<-). `<<<` here-strings are not heredocs.
def strip_heredocs:
  reduce split("\n")[] as $l ({out: [], q: []};
    if (.q | length) > 0 then
      (if .q[0].dash then ($l | sub("^\t+"; "")) else $l end) as $t
      | if $t == .q[0].w then .q |= .[1:] else . end
    else
      .out += [$l]
      | .q = [ $l | scan("(?<!<)<<(?!<)(-?)[ \t]*(?:\"([^\"]*)\"|'([^']*)'|([^ \t;&|<>()\"']+))")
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
             | test("(^|\n|[;&|(])[ \t]*(~|\"?(\\$HOME|\\$\\{HOME\\}|/[^ \t;&|()]*)?)/\\.claude/hooks/codex-run\\.sh\"?[ \t]+[0-9]+[ \t]+codex[ \t]+exec(?![^\n;&|]*[ \t][\"']?(--help|-h)[\"']?([ \t\n;&|()<>]|$))([ \t\n]|$)")))
  )
| .name
