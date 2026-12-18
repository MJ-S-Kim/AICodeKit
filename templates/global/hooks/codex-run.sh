#!/bin/bash
# 마감 래퍼 — 명령을 새 프로세스 그룹에서 돌리고, 마감을 넘기면 그룹째 끝낸다.
# 사용: codex-run.sh <마감초> <명령> [인자…]   예) codex-run.sh 580 codex exec … -
#       codex-run.sh <마감초> --run [--cd <디렉터리>] <명령> [인자…]   ← Codex 호출 표준 틀(2026-12-18~)
#
# --run 모드 (왜: 권한 허용 규칙 `Bash(~/.claude/hooks/codex-run.sh:*)`는 명령이 이 래퍼로 **시작하는
# 단일 명령**일 때만 맞는다. 옛 틀은 `cd … && OUT=$(mktemp -d) && codex-run.sh … > "$OUT/…"; jq …`라
# 복합 명령이어서 규칙이 한 번도 적용되지 않았고, 매 호출이 auto 모드 분류기 판정을 받았다 —
# 2026-12-18 gallery-crm에서 분류기가 Codex 호출을 거부했다. 출력 폴더·리다이렉트·후처리를 래퍼가
# 맡으면 호출이 `codex-run.sh …` 한 줄(+ 프롬프트 heredoc)로 끝나 규칙이 걸린다.)
#   · 시도마다 새 출력 폴더 `mktemp -d "${TMPDIR:-/tmp}/codex-run.XXXXXX"`를 만들고, 인자 안의 `@OUT@`를
#     그 경로로 바꾼다(예: `-o @OUT@/last.md`).
#   · `--cd`가 있으면 그 디렉터리에서 실행한다(`codex exec resume`은 cwd를 잇지 않는다).
#   · stdin(프롬프트 heredoc)은 그대로 명령에 넘기고, stdout → `@OUT@/events.jsonl`, stderr → `@OUT@/stderr.txt`.
#   · 끝나면 판정 재료를 stdout에 찍는다: `rc=… OUT=…`, thread_id, `turns: completed= failed_or_error= unparsed_lines=`,
#     file_change 수, error 문구(최대 3), `verdict=ok|fail|판정 불가`, (rc≠0 또는 stderr가 있으면) stderr 끝 20줄,
#     last.md 본문. 종료 코드는 명령의 것 그대로(아래 계약과 같다).
# 출력 계약:
#   · (옛 모드) stdin·stdout·stderr 는 손대지 않고 그대로 통과한다(자식이 그대로 물려받는다).
#   · 정상 종료면 명령의 종료 코드 그대로. 신호로 죽었으면 128+신호번호(셸 관례).
#   · 마감 초과면 그룹 전체에 TERM → 3초 → KILL, 종료 코드 124(GNU timeout 관례).
#   · 래퍼 자신의 실패(인자 오류·fork·그룹 생성 실패)는 125, 명령 실행 불가는 127.
#
# 왜 필요한가 (2026-10-14 맥미니 실측): Claude Code Bash 도구의 `timeout`은 프로세스를 죽이지
# 않는다 — 초과하면 명령을 백그라운드로 옮겨 계속 돌린다(20초 타임아웃 뒤 `codex exec` 생존 확인).
# 그래서 Bash `timeout`만으로는 마감이 걸리지 않고, 끊긴 줄 안 호출이 뒤에서 작업트리를 계속
# 고칠 수 있다. 마감은 이 래퍼가 스스로 건다 — 호출자는 마감을 Bash `timeout` 안쪽으로 준다.
# 새 프로세스 그룹인 이유: `codex exec`는 자식 프로세스(셸·도구)를 띄우므로 리더만 죽이면 자식이
# 남는다. 그룹째 신호를 보내야 다 끝난다(15초 강제 시험에서 codex exec·자식 모두 종료 확인).
#
# macOS 에는 `timeout`·`setsid`가 없어 시스템 기본 perl 로 구현한다.
# 윈도우(Git Bash 번들 perl)에서 fork·setpgrp·그룹 kill 이 같은 의미로 도는지는 미확인이다.
set -euo pipefail

if [ "$#" -lt 2 ] || ! [[ "$1" =~ ^[1-9][0-9]*$ ]]; then
  echo "사용: codex-run.sh <마감초(양의 정수)> <명령> [인자…]" >&2
  exit 125
fi

RUNNER='
  use strict;
  use warnings;

  my $secs = shift @ARGV;
  my $pid = fork();
  if (!defined $pid) { print STDERR "codex-run: fork 실패: $!\n"; exit 125; }
  if ($pid == 0) {
    if (!setpgrp(0, 0)) { print STDERR "codex-run: 그룹 생성 실패: $!\n"; exit 125; }
    # 블록 형식 exec — 인자가 하나뿐이어도 셸 해석 없이 그대로 실행한다.
    # perl 자체 경고는 끄고 아래 한 줄로 알린다(실패 메시지 중복 방지).
    no warnings "exec";
    exec { $ARGV[0] } @ARGV;
    print STDERR "codex-run: 실행 불가: $ARGV[0]: $!\n";
    exit 127;
  }
  # 부모에서도 그룹을 만든다 — 자식의 setpgrp 보다 kill -$pid 가 먼저 와도 그룹이 있도록.
  # 자식이 이미 exec 했으면 실패(EACCES)하지만 그때는 자식이 이미 그룹을 만든 뒤라 무해하다.
  setpgrp($pid, $pid);

  # 그룹 전체를 끝내고 $code 로 종료한다. 리더가 먼저 나가도 손자가 남을 수 있어 KILL 은 무조건.
  sub finish {
    my ($sig, $code) = @_;
    # 종료 사유는 먼저 받은 신호로 고정한다. 남은 알람·추가 신호가 유예를 끊거나
    # finish 를 중첩 호출해 종료 코드를 바꾸지 않도록 정리 중에는 무시한다.
    $SIG{$_} = "IGNORE" for qw(ALRM INT TERM HUP);
    alarm 0;
    kill $sig, -$pid;
    sleep 3;
    kill "KILL", -$pid;
    waitpid($pid, 0);
    exit $code;
  }
  $SIG{ALRM} = sub { finish("TERM", 124) };
  # 래퍼 자신이 신호를 받으면 그룹에도 전한다 — 새 그룹이라 터미널·상위가 보낸 신호가 자식에게
  # 저절로 가지 않는다. 안 전하면 래퍼만 죽고 codex 가 고아로 남는다.
  $SIG{INT}  = sub { finish("INT",  130) };
  $SIG{TERM} = sub { finish("TERM", 143) };
  $SIG{HUP}  = sub { finish("HUP",  129) };

  alarm $secs;
  waitpid($pid, 0);
  alarm 0;
  my $st = $?;
  exit(($st & 127) ? 128 + ($st & 127) : $st >> 8);
'

if [ "$2" != "--run" ]; then
  exec perl -e "$RUNNER" "$@"
fi

# ---- --run 모드 ----
secs=$1
shift 2
cd_dir=""
if [ "${1:-}" = "--cd" ]; then
  if [ "$#" -lt 2 ]; then echo "codex-run: --cd 뒤에 디렉터리가 없다" >&2; exit 125; fi
  cd_dir=$2
  shift 2
  if [ -z "$cd_dir" ]; then echo "codex-run: --cd 값이 비었다" >&2; exit 125; fi
fi
if [ "$#" -lt 1 ]; then
  echo "사용: codex-run.sh <마감초> --run [--cd <디렉터리>] <명령> [인자…]" >&2
  exit 125
fi
# cd를 먼저 — 실패하면 빈 출력 폴더를 남기지 않는다.
if [ -n "$cd_dir" ]; then
  cd "$cd_dir" || { echo "codex-run: cd 실패: $cd_dir" >&2; exit 125; }
fi
tmp_root=${TMPDIR:-/tmp}
out=$(mktemp -d "${tmp_root%/}/codex-run.XXXXXX") || { echo "codex-run: 출력 폴더 생성 실패" >&2; exit 125; }
args=()
for a in "$@"; do args+=("${a//@OUT@/$out}"); done

# perl 마감 실행기를 자식으로 띄운다(exec가 아니다 — 끝난 뒤 판정 재료를 찍어야 하므로). 그래서 래퍼가
# 받은 신호를 실행기에 전해야 한다: 실행기가 그 신호로 그룹 전체를 끝내고 128+신호로 나간다.
# 비대화형 셸의 백그라운드 작업은 stdin이 /dev/null이 되므로 `<&0`으로 프롬프트를 명시적으로 넘긴다.
perl -e "$RUNNER" "$secs" "${args[@]}" <&0 >"$out/events.jsonl" 2>"$out/stderr.txt" &
pid=$!
trap 'kill -s TERM "$pid" 2>/dev/null || true' TERM
trap 'kill -s INT "$pid" 2>/dev/null || true' INT
trap 'kill -s HUP "$pid" 2>/dev/null || true' HUP
rc=0
wait "$pid" || rc=$?
# 트랩이 wait를 끊었으면(>128) 실행기가 그룹을 정리하고 나갈 때까지 다시 기다려 진짜 종료 코드를 받는다.
while kill -0 "$pid" 2>/dev/null; do
  rc=0
  wait "$pid" || rc=$?
done
trap - TERM INT HUP

ev="$out/events.jsonl"
last_ok=0
[ -s "$out/last.md" ] && last_ok=1
echo "rc=$rc OUT=$out"
# 판정 재료 — 최상위 .type만 센다(중첩 item.type=="error"를 잡지 않게). JSON이 아닌 줄은 건너뛰되 **세어서**
# 찍는다: 깨진 줄 뒤의 error/turn.failed를 놓친 채 성공으로 읽히지 않게, 하나라도 있으면 verdict를 ok로 두지 않는다.
# jq가 없거나 실패하면 성공이 아니라 "판정 불가"다(codex-probe.sh와 같은 읽기 방식: -b·-R·fromjson?).
if command -v jq >/dev/null 2>&1 && summary=$(jq -b -R -n -r --argjson rc "$rc" --argjson last "$last_ok" '
    [inputs | select(length > 0) | (fromjson? // {"__unparsed": true})] as $all
    | ($all | map(select(type == "object" and (has("__unparsed") | not)))) as $ev
    | (($all | length) - ($ev | length)) as $bad
    | ([$ev[] | select(.type == "turn.completed")] | length) as $done
    | ([$ev[] | select(.type == "turn.failed" or .type == "error")] | length) as $fail
    | "thread_id=" + ([$ev[] | select(.type == "thread.started") | .thread_id // empty][0] // ""),
      "turns: completed=\($done) failed_or_error=\($fail) unparsed_lines=\($bad)",
      "file_change=" + ([$ev[] | select((.item | type) == "object" and .item.type == "file_change")] | length | tostring),
      ( [ ($ev[] | select(.type == "error") | .message // empty),
          ($ev[] | select(.type == "turn.failed") | (.error | objects | .message) // empty) ]
        | .[:3][] | "error_message: " + (tostring | .[:300]) ),
      "verdict=" + (if $rc == 0 and $done > 0 and $fail == 0 and $bad == 0 and $last == 1 then "ok" else "fail" end)
  ' "$ev"); then
  printf '%s\n' "$summary"
else
  echo "verdict=판정 불가 (jq 없음 또는 events.jsonl 읽기 실패)"
fi
if [ "$rc" -ne 0 ] || [ -s "$out/stderr.txt" ]; then
  echo "--- stderr (끝 20줄)"
  tail -n 20 "$out/stderr.txt" || true
fi
echo "--- last.md"
if [ -s "$out/last.md" ]; then cat "$out/last.md"; else echo "(비어 있음 — 성공 판정 실패)"; fi
exit "$rc"
