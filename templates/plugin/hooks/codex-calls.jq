# Shared command classifier for the codex-collab hooks — the single definition of
# "this is a real Codex call" (and of the squash-merge the guard gates). Used by
# verify-codex-collab.sh (SubagentStop) and guard-codex-collab-merge.sh (PreToolUse);
# keep it in one place so the checks cannot drift apart. Two modes in one file
# (no jq modules, so no -L search path to get wrong):
#
# Transcript mode — jq -R -r -f codex-calls.jq <transcript.jsonl>
#   (-R: each JSONL line arrives as a raw string so a partial line can be skipped.)
#   Output: one line per counted call (the tool name). Callers count lines.
# Command mode — jq -n -r --arg command <bash command> -f codex-calls.jq
#   Output: exactly one of codex-call | squash-merge | other.
#
# Two call paths count, because during the MCP -> `codex exec` migration machines are
# mixed (a machine on the old standard still calls MCP, one on the new standard runs
# the CLI) and either is a genuine attempt:
#   - legacy: an mcp__codex-cli__codex tool_use;
#   - CLI:    a Bash tool_use whose command *executes* the standard frame
#             `codex-run.sh <deadline> [--run [--cd <dir>]] codex exec ...` (resume included;
#             `--run` is the single-command frame since 2026-12-18 — see codex-run.sh).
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
# and is followed by `<digits> [--run [--cd <dir>]] codex exec`, without --help/-h in that command.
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
# The merge check skips quoted text and comments before looking for <<.
# Keep the Codex detector's original scan in both modes for verify parity.
def strip_heredocs($skip):
  reduce split("\n")[] as $l ({out: [], q: []};
    if (.q | length) > 0 then
      (if .q[0].dash then ($l | sub("^\t+"; "")) else $l end) as $t
      | if $t == .q[0].w then .q |= .[1:] else . end
    else
      .out += [$l]
      | .q = [ $l | scan("\($skip)(?<!<)<<(?!<)(-?)[ \t]*(?:\"([^\"]*)\"|'([^']*)'|([^ \t;&|<>()\"']+))")
               | select(.[0] != null)
               | {dash: (.[0] == "-"), w: (.[1] // .[2] // .[3])} ]
    end)
  | .out | join("\n");

# Heredoc bodies dropped, backslash-newline continuations joined.
def flat($skip): strip_heredocs($skip) | gsub("\\\\\n"; "");

def codex_call:
  flat("")
  # Oniguruma here anchors ^/$ to the whole string only, hence the explicit \n.
  | test("(^|\n|[;&|(])[ \t]*(~|\"?(\\$HOME|\\$\\{HOME\\}|/[^ \t;&|()]*)?)/\\.claude/hooks/codex-run\\.sh\"?[ \t]+[0-9]+[ \t]+(--run[ \t]+(--cd[ \t]+(\"[^\"\n]*\"|'[^'\n]*'|[^ \t\n;&|()\"']+)[ \t]+)?)?codex[ \t]+exec(?![^\n;&|]*[ \t][\"']?(--help|-h)[\"']?([ \t\n;&|()<>]|$))([ \t\n]|$)");

# Match whole shell words, including mixed quoting (-c user.name="A B") and
# escaped spaces. Only options taking a separate value may consume the next
# word: in "git --no-pager grep merge --squash", grep is the subcommand.
def squash_merge:
  def token($s): "(?:\($s)|'\($s)'|\"\($s)\")";
  # Allow a command argument inside a captured merge, e.g. $(git rev-parse ...).
  "\\$\\((?:[^()]|\\([^()]*\\))*\\)" as $substitution
  | "\"(?>\($substitution)|\\\\.|[^\"\\\\])*\"" as $double
  | "'[^']*'|(?<![^ \t\n;&|()])#[^\n]*|\\\\." as $literal
  # A search for "<<EOF" must not hide a merge on a later line.
  | flat("\($literal)|\($double)|")
  | "(?:'[^']*'|\($double)|\\\\.|\($substitution)|[<>]&|&>|[^ \t\n;&|()\"'\\\\])" as $part
  | "(?:-[Cc]|--(?:git-dir|work-tree|namespace|config-env|shallow-file|super-prefix|attr-source))" as $takes_value
  | ("(?:^|\n|[;&|(])[ \t]*"
     + "(?:(?:[A-Za-z_][A-Za-z0-9_]*=\($part)*|if|then|elif|else|do|while|until|!|\\{|command|exec|env|time|sudo|nohup)[ \t]+)*"
     + token("(?:[^ \t\n;&|()\"']*/)?git")
     + "(?:[ \t]+(?:\($takes_value)[ \t]+\($part)+|(?!\($takes_value)[ \t])-\($part)+))*"
     + "[ \t]+\(token("merge"))(?:[ \t]+(?!#)\($part)+)*"
     + "[ \t]+\(token("--squash"))(?=[ \t\n;&|()<>]|$)") as $merge
  # Skip comments and quoted examples, but check substitutions in double
  # quotes, e.g. out="$(git -C "$root" merge --squash topic)". Lexical only:
  # deeper nesting can hide a merge. --squ is out of scope.
  | any(scan("(\($merge))|\($literal)|(\($double))");
        .[0] != null or (.[1] != null and (.[1] | any(scan($substitution); test($merge)))));

if $ARGS.named.command != null then
  # Codex calls take precedence over the entire command, including an inline
  # prompt or a merge chained after the call.
  $ARGS.named.command
  | if codex_call then "codex-call" elif squash_merge then "squash-merge" else "other" end
else
  fromjson? // empty
  | select(.type == "assistant")
  | .message.content[]?
  | select(.type == "tool_use")
  | select(
      .name == "mcp__codex-cli__codex"
      or (.name == "Bash"
          and ((.input.command? // "") | type == "string")
          and (.input.command | codex_call))
    )
  | .name
end
