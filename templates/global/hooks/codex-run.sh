#!/bin/bash
# 마감 래퍼 — 명령을 새 프로세스 그룹에서 돌리고, 마감을 넘기면 그룹째 끝낸다.
# 사용: codex-run.sh <마감초> <명령> [인자…]   예) codex-run.sh 580 codex exec … -
# 출력 계약:
#   · stdin·stdout·stderr 는 손대지 않고 그대로 통과한다(자식이 그대로 물려받는다).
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

exec perl -e '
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
' "$@"
