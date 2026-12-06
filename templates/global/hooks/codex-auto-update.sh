#!/bin/bash
# shellcheck disable=SC2016  # jq 필터 안의 $변수는 jq 가 푼다 — 작은따옴표가 의도다
# Codex CLI 자동 업그레이드 — 예약 작업 본체(맥 launchd · 윈도우 작업 스케줄러가 매일 05:00·로그인 때 부른다).
# 설치·해제는 Obsidian_setting 의 `bin/auto-update`(install·uninstall·status·run·unskip·clear-broken)가 한다.
# 명세: Vault plans/2026-10-20-auto-update.md("리뷰 보완 — 구현 사양" 절 우선) · 파일 형식·종료코드:
#       plans/2026-10-20-auto-update.schema.md — 두 저장소가 같은 계약을 따르므로 형식을 여기서 바꾸지 않는다.
#
# 두 단계는 서로 독립이다.
#   ① CLI 단계 — 미검증이면 프로브만 재시도, 검증됐으면 "발표 후 24시간 지난 최신 안정 버전"으로 올리고
#      플래그 게이트(lib/codex-gate.sh) → 행동 프로브(codex-probe.sh). 프로브 종료코드로 롤백·skip 을 가른다.
#   ② 새 표준 확인 — conf 의 저장소들을 fetch 해 뒤처진 커밋 수만 적는다(작업트리·Vault 에 쓰지 않는다).
#      CLI 단계가 최신·held·skip·broken·비정상 종료여도 돈다.
# 결과는 상태 파일(~/.claude/auto-update.status)에 남고, SessionStart 훅(auto-update-status.sh)이 읽는다.
#
# 상태 규칙(요약 — 판단 근거는 각 함수 주석):
#   · state = 이번 실행의 결과(broken 이 있으면 broken). cli.result 는 "미해결 실패"를 들고 있는 칸이라
#     held·skipped 는 이전 fail 을 지우지 않는다 — CLI 단계가 ok 로 끝나야 지워진다.
#   · last_success_at = CLI 단계가 ok(최신·검증됨)로 끝난 시각. held 는 시도 시각만 바꾼다.
#
# 테스트 주입(가짜 npm/codex 로 검증할 때만 — 평소엔 비워 둔다):
#   AU_NPM    npm 실행 파일(기본: conf .bin.npm)
#   AU_CODEX  codex 실행 파일(기본: conf .bin.codex). 이름이 codex 여야 한다 — 그 디렉터리를 PATH 맨 앞에
#             넣어 게이트·프로브가 같은 codex 를 보게 한다.
#   AU_PROBE  프로브 스크립트(기본: ~/.claude/hooks/codex-probe.sh). 식별자(sha256)도 이 파일로 계산한다.
#   AU_NOTIFY OS 알림 대신 부를 명령. 인자: <제목> <본문>.
#   AU_NOW    24시간 판정에 쓸 "지금"(ISO8601). 상태 파일의 시각은 실제 시각 그대로다.
#
# 본문을 main 함수로 감싸 맨 끝에서 부른다 — deploy 의 `cp -p` 가 실행 중인 이 파일을 같은 inode 로 덮으면
# bash 가 읽던 위치가 어긋나 깨질 수 있다(부분 완화: 함수 정의는 시작 때 다 읽힌다). 그래도 깨지면
# 다음 실행이 남은 running 을 fail(중단됨)로 정리한다.
# 이식성: macOS 기본 bash 3.2(연관배열·mapfile 없음). jq 는 -b(윈도우 jq.exe CRLF 방지).
set -euo pipefail

CLAUDE_DIR="$HOME/.claude"
CONF="$CLAUDE_DIR/auto-update.conf"
STATUS="$CLAUDE_DIR/auto-update.status"
LOCK="$CLAUDE_DIR/auto-update.lock"
LOG="$CLAUDE_DIR/auto-update.log"
HOOKS="$CLAUDE_DIR/hooks"
STAMP_VER="$HOME/.codex/.standard-verified-version"
STAMP_PROBE="$HOME/.codex/.standard-verified-probe"
PKG="@openai/codex"

# 단계별 마감(초) — 전부 codex-run.sh 가 프로세스 그룹째 끊는다. 별도 전체 감시 프로세스는 두지 않는다:
# 실행당 호출 수가 유한해 전체 상한 = 마감의 합(최악 ≈ 35분: 프로브 2회×2호출×120 을 두 번, npm 설치·
# 롤백 각 300, 조회·fetch). auto-update-status.sh 의 RUN_MAX_SECS(3600)는 이 합보다 커야 한다 — 여기를
# 늘리면 거기도 본다.
T_VERSION=30
T_NPM_VIEW=90
T_NPM_INSTALL=300
T_FETCH=60
LOG_MAX_BYTES=262144    # 넘으면 .1~.3 으로 mv 회전(rm 금지 규칙)

RUN_ID=""
RUN_DIR=""
PLATFORM=""
LOCK_HELD=0
STATUS_OK=0
OUTCOME=""              # 이번 실행의 CLI 결과: ok|fail|held|skipped|broken
STAGE_RC=0

# ── 공통 ─────────────────────────────────────────────────────────────────────────

now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

log() { printf '%s %s\n' "$(now_iso)" "$*" >>"$LOG"; }

rotate_log() {
  local size
  [ -f "$LOG" ] || return 0
  size=$(wc -c <"$LOG" | tr -d ' ')
  [ "$size" -gt "$LOG_MAX_BYTES" ] || return 0
  if [ -f "$LOG.2" ]; then mv -f "$LOG.2" "$LOG.3"; fi
  if [ -f "$LOG.1" ]; then mv -f "$LOG.1" "$LOG.2"; fi
  mv -f "$LOG" "$LOG.1"
}

sha256_of() { perl -MDigest::SHA -e 'print Digest::SHA->new(256)->addfile($ARGV[0])->hexdigest' "$1"; }

# 윈도우는 rename 이 잠깐 실패할 수 있다(백신·인덱서가 파일을 잡음) — 짧게 재시도.
mv_retry() {
  local i
  for i in 1 2 3; do
    if mv -f "$1" "$2" 2>/dev/null; then return 0; fi
    [ "$i" -eq 3 ] || sleep 1
  done
  mv -f "$1" "$2"
}

# 상태 파일 읽기/쓰기. 쓰기는 같은 디렉터리 임시파일 → mv(원자적). 락을 쥔 단일 작성자라 임시파일
# 이름은 고정해도 된다. 사용: st_get [--arg k v …] '<jq 필터>' · st_set '<jq 필터>' [--arg k v …]
st_get() { jq -b -r "$@" "$STATUS"; }
st_set() {
  local filter="$1"
  shift
  # if/|| 로 부른 함수 안에서는 errexit 가 꺼진다. 상태를 못 썼으면 설치를 계속하면 안 된다.
  jq -b "$@" "$filter" "$STATUS" >"$STATUS.tmp" || exit "$?"
  mv_retry "$STATUS.tmp" "$STATUS" || exit "$?"
}
conf_get() { jq -b -r "$1" "$CONF"; }

set_outcome() { printf '%s' "$1" >"$RUN_DIR/outcome"; }

# 프로세스 시작시각(epoch 초) — 락 소유자 확인용(PID 재사용을 가린다).
#   /proc/<pid>/stat 이 있으면(리눅스·윈도우 Git Bash/MSYS): 부팅시각(/proc/stat btime) + starttime(22번째
#   필드, 부팅 후 틱)/CLK_TCK. 없으면(맥): ps lstart 를 C 로케일로 받아 date -j 로 epoch 화.
#   윈도우 경로는 미실측 — 틀리면 살아 있는 락도 죽은 것으로 보여 회수된다(아래 락 코너와 같은 영향).
proc_start_epoch() {
  local pid="$1" s btime hz
  if [ -r "/proc/$pid/stat" ]; then
    s=$(cat "/proc/$pid/stat")
    s=${s##*) }     # 2번째 필드 comm 은 공백을 품을 수 있다 — 닫는 괄호 뒤(3번째 필드)부터 센다
    # shellcheck disable=SC2086  # 의도적 단어 분리
    set -- $s
    btime=$(awk '$1 == "btime" {print $2}' /proc/stat)
    hz=$(getconf CLK_TCK)
    [ -n "$btime" ] && [ -n "$hz" ] || return 1
    echo "$(( btime + ${20} / hz ))"
  else
    s=$(LC_ALL=C ps -o lstart= -p "$pid") || return 1
    s="${s%"${s##*[! ]}"}"   # 뒤 공백 제거(date 가 경고를 낸다)
    LC_ALL=C date -j -f '%a %b %d %T %Y' "$s" +%s
  fi
}

# ── 락 ───────────────────────────────────────────────────────────────────────────
# mkdir 락 + owner 파일(`<시작 epoch초>-<PID>` 한 줄 — bin/auto-update 도 같은 형식으로 읽는다).
# epoch 은 이 프로세스의 실제 시작시각이다(date 가 아니라 proc_start_epoch $$ — `bash -lc` 가 프로필을
# 읽느라 늦게 스크립트를 시작해도 같은 기준으로 비교된다). PID 가 살아 있고 그 시작시각이 ±2초 안이면
# 살아 있는 락, 아니면(죽음·재사용·owner 없음·형식 불일치) 회수한다.
# 코너: 두 실행이 같은 죽은 락을 같은 순간 회수하면 둘 다 들어갈 수 있다(05:00 와 로그인 실행이 겹치고
# 직전 실행이 비정상 종료한 경우만). owner 없는 락도 회수하므로 mkdir 직후·owner 쓰기 전의 실행과도
# 같은 창이 있다. 영향: npm 전역 설치가 겹칠 수 있다. 창이 마이크로초 단위라 수용한다.
lock_owner_alive() {   # <owner 문자열>
  local owner="$1" pid epoch actual
  [[ "$owner" =~ ^[1-9][0-9]*-[1-9][0-9]*$ ]] || return 1
  epoch=${owner%-*}
  pid=${owner##*-}
  kill -0 "$pid" 2>/dev/null || return 1
  actual=$(proc_start_epoch "$pid" 2>/dev/null) || return 1
  [ "$(( actual - epoch ))" -le 2 ] && [ "$(( epoch - actual ))" -le 2 ]
}

acquire_lock() {
  local owner
  if ! mkdir "$LOCK" 2>/dev/null; then
    owner=$(cat "$LOCK/owner" 2>/dev/null || true)
    if lock_owner_alive "$owner"; then
      return 1
    fi
    log "stale lock reclaimed (owner '${owner:-none}')"
    if [ -f "$LOCK/owner" ]; then mv -f "$LOCK/owner" "$LOCK.prev-owner"; fi
    rmdir "$LOCK" 2>/dev/null || return 1
    mkdir "$LOCK" 2>/dev/null || return 1
  fi
  printf '%s\n' "$RUN_ID" >"$LOCK/owner"
}

release_lock() {
  [ "$LOCK_HELD" -eq 1 ] || return 0
  mv -f "$LOCK/owner" "$LOCK.prev-owner" 2>/dev/null || true
  rmdir "$LOCK" 2>/dev/null || true
  LOCK_HELD=0
}

# ── 알림 ─────────────────────────────────────────────────────────────────────────
# 실패·broken·호환성 롤백 때만. 같은 키는 한 번만(notified 맵 — CLI 단계 ok 가 비운다).
# 종료코드 0 이 화면 표시를 보장하지 않는다(LaunchAgent·GPO·집중 모드) — 그래서 세션 훅이 본선이고,
# 여기서는 "호출 실패"만 로그에 남긴다. 호출이 실패하면 notified 에 적지 않아 다음 실행이 다시 시도한다.
os_notify() {
  local title="$1" msg="$2"
  if [ -n "${AU_NOTIFY:-}" ]; then
    "$AU_NOTIFY" "$title" "$msg"
    return
  fi
  case "$PLATFORM" in
    darwin)
      # 인자로 넘겨 AppleScript 문자열 이스케이프를 피한다.
      osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
        -e 'end run' "$title" "$msg"
      ;;
    windows)
      # powershell.exe(5.1 고정) 기본 토스트. 한글은 -EncodedCommand(UTF-16LE base64) — node 로 만든다.
      powershell.exe -NoProfile -NonInteractive -EncodedCommand "$(node -e '
        const [t, m] = process.argv.slice(1).map(s => s.replace(/\x27/g, "\x27\x27"));
        const ps = [
          "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null",
          "$x = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)",
          "$e = $x.GetElementsByTagName(\x27text\x27)",
          "$e.Item(0).AppendChild($x.CreateTextNode(\x27" + t + "\x27)) > $null",
          "$e.Item(1).AppendChild($x.CreateTextNode(\x27" + m + "\x27)) > $null",
          "$id = \x27{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe\x27",
          "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($id).Show([Windows.UI.Notifications.ToastNotification]::new($x))"
        ].join("\n");
        process.stdout.write(Buffer.from(ps, "utf16le").toString("base64"));' "$title" "$msg")"
      ;;
    *) return 1 ;;
  esac
}

alert() {   # <중복 방지 키> <본문>
  local key="$1" msg="$2"
  if [ -n "$(st_get --arg k "$key" '.notified[$k] // empty' 2>/dev/null || true)" ]; then
    log "alert suppressed (already notified: $key)"
    return 0
  fi
  if os_notify "Codex 자동 업그레이드" "$msg" >>"$LOG" 2>&1; then
    st_set '.notified[$k] = $t' --arg k "$key" --arg t "$(now_iso)"
  else
    log "OS notification call failed (key $key)"
  fi
}

# ── CLI 단계 기록 헬퍼 ───────────────────────────────────────────────────────────

cli_fail() {   # <kind> <중복 방지 키 버전> <사유>
  st_set '.cli.result = "fail" | .cli.kind = $k | .cli.reason = $m | .cli.log = $l' \
    --arg k "$1" --arg m "$3" --arg l "$LOG"
  log "CLI fail [$1]: $3"
  alert "$1:$2" "$3"
  set_outcome fail
}

# 건너뜀 — 이전 미해결 실패(fail)는 지우지 않는다. 사유는 로그와(이전이 fail 이 아니면) 상태에.
cli_skipped() {
  log "CLI skipped: $1"
  if [ "$(st_get '.cli.result // ""')" != fail ]; then
    st_set '.cli.result = "skipped" | .cli.kind = null | .cli.reason = $m | .cli.log = $l' --arg m "$1" --arg l "$LOG"
  fi
  set_outcome skipped
}

cli_ok() {   # <설치 버전> <사유>
  st_set '.cli.result = "ok" | .cli.kind = null | .cli.reason = $m | .cli.log = $l | .cli.installed = $v
          | .cli.verified = true | .cli.unknown_streak = 0 | .last_success_at = $t | .notified = {}' \
    --arg m "$2" --arg l "$LOG" --arg v "$1" --arg t "$(now_iso)"
  log "CLI ok: $2"
  set_outcome ok
}

# ── CLI 단계 도구 ────────────────────────────────────────────────────────────────

codex_version_line() { "$HOOKS/codex-run.sh" "$T_VERSION" codex --version 2>/dev/null; }

# "codex-cli 0.163.0" → 0.163.0 (실패·형식 불일치면 빈 값)
ver_of() { printf '%s\n' "$1" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true; }

ver_ge() {   # <a> <b> : a ≥ b (x.y.z 수치 비교)
  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 <<<"$1"
  IFS=. read -r b1 b2 b3 <<<"$2"
  (( a1 > b1 || (a1 == b1 && (a2 > b2 || (a2 == b2 && a3 >= b3))) ))
}

# 지금 설치된 codex 가 "이 버전 + 이 프로브"로 검증됐는가 — 스탬프 2개가 둘 다 맞아야 한다.
is_verified() {
  local line="$1"
  [ -f "$STAMP_VER" ] && [ -f "$STAMP_PROBE" ] \
    && [ "$(cat "$STAMP_VER")" = "$line" ] && [ "$(cat "$STAMP_PROBE")" = "$PROBE_ID" ]
}

gate_ok() (
  # 공유 게이트의 --help 호출에도 마감을 건다. 함수 덮어쓰기는 이 서브셸에만 적용된다.
  # shellcheck disable=SC2329  # source 한 codex_gate_check 가 간접 호출한다.
  codex() { "$HOOKS/codex-run.sh" "$T_VERSION" "$CODEX" "$@"; }
  codex_gate_check >>"$LOG" 2>&1
)

# grep -q 를 파이프 끝에 두지 않는다 — 첫 일치에서 grep 이 끝나면 앞 명령이 SIGPIPE 를 받고 pipefail 이
# 파이프 전체를 실패(141)로 만들어 "실행 중"을 "아님"으로 뒤집는다(검증 중 실제로 겪음). 출력을 먼저 받는다.
codex_exec_running() {
  local procs
  case "$PLATFORM" in
    darwin)
      # pgrep -f 는 윈도우 Git Bash 에 없고 맥에선 패턴 해석이 다르다 — ps 출력을 그대로 본다.
      procs=$(ps -axo command=)
      grep -Eq '(^|[/\\ ])codex(\.js|\.exe)?"? +exec( |$)' <<<"$procs"
      ;;
    windows)
      procs=$(powershell.exe -NoProfile -NonInteractive -Command \
        "Get-CimInstance Win32_Process | Where-Object { \$_.CommandLine -match 'codex(\.exe|\.js)?\"?\s+exec(\s|\$)' } | Select-Object -First 1 -ExpandProperty ProcessId" \
        2>>"$LOG")
      grep -q '[0-9]' <<<"$procs"
      ;;
  esac
}

# 프로브 1회. PROBE_RC(0/10/20/21/30 — 계약 밖 코드는 30) · PROBE_REASON 을 남긴다.
run_probe() {
  local out="$RUN_DIR/probe.out"
  PROBE_RC=0
  "$PROBE" >"$out" 2>&1 || PROBE_RC=$?
  cat "$out" >>"$LOG"
  PROBE_REASON=$({ grep '^PROBE ' "$out" || true; } | tail -n 1 | cut -d' ' -f3-)
  case "$PROBE_RC" in
    0 | 10 | 20 | 21 | 30) ;;
    *) PROBE_REASON="probe exited $PROBE_RC outside the contract: ${PROBE_REASON:-no PROBE line}"; PROBE_RC=30 ;;
  esac
  if [ -z "$PROBE_REASON" ]; then
    PROBE_REASON="probe gave no PROBE line (rc=$PROBE_RC)"
    PROBE_RC=30
  fi
  log "probe rc=$PROBE_RC: $PROBE_REASON"
}

# 호환성 실패(10)는 제한된 재시도(2회)에도 재현될 때만 확정한다 — 두 번째 결과로 판정.
probe_with_retry() {
  run_probe
  if [ "$PROBE_RC" -eq 10 ]; then
    log "probe 10 - retrying once to confirm"
    run_probe
  fi
}

add_skip() {   # <버전> <사유>
  st_set '.skip = (((.skip // []) | map(select(.version != $v or .probe_id != $p))) + [{version: $v, probe_id: $p, reason: $r, at: $t}])' \
    --arg v "$1" --arg p "$PROBE_ID" --arg r "$2" --arg t "$(now_iso)"
}

# 직전 버전으로 되돌린다. 복원 판정 = 게이트 통과 + 실제 `codex --version` = prev(npm 종료코드가 아니다).
# 실패하면 broken — 이후 업그레이드는 사람이 `bin/auto-update clear-broken` 할 때까지 멈춘다.
rollback() {   # <prev> <왜>
  local prev="$1" why="$2" line now
  log "rollback to $prev ($why)"
  "$HOOKS/codex-run.sh" "$T_NPM_INSTALL" "$NPM" i -g "$PKG@$prev" >>"$LOG" 2>&1 || true
  line=$(codex_version_line || true)
  now=$(ver_of "$line")
  if [ "$now" = "$prev" ] && gate_ok; then
    if is_verified "$line"; then
      st_set '.cli.installed = $v | .cli.verified = true' --arg v "$prev"
    else
      st_set '.cli.installed = $v | .cli.verified = false' --arg v "$prev"
    fi
    return 0
  fi
  local reason="$why — $prev 로 되돌리기 실패(지금: ${now:-codex 실행 불가}). 수동 복구 후 bin/auto-update clear-broken"
  st_set '.broken = {since: $t, reason: $r} | .cli.result = "broken" | .cli.kind = "rollback_failed"
          | .cli.reason = $r | .cli.log = $l | .cli.installed = (if $n == "" then null else $n end) | .cli.verified = false' \
    --arg t "$(now_iso)" --arg r "$reason" --arg l "$LOG" --arg n "$now"
  log "BROKEN: $reason"
  alert "broken" "$reason"
  set_outcome broken
  return 1
}

# 프로브 결과 처리(업그레이드 직후, 또는 우리가 올리고 아직 검증 못 한 버전의 재검증).
# 0 = 통과(호출자가 이어 간다) · 그 밖 = 결과를 기록했으니 단계 종료. 반환: 0 통과 / 1 종료.
handle_probe() {   # <대상 버전> <prev>
  local target="$1" prev="$2" streak
  case "$PROBE_RC" in
    0)
      st_set '.cli.verified = true | .cli.unknown_streak = 0'
      return 0
      ;;
    20)
      cli_fail unverifiable "$target" "$target 검증 불가(Codex 에 못 닿음) — 롤백 안 함, 다음 실행에 재프로브: $PROBE_REASON"
      ;;
    21)
      cli_fail deadline "$target" "$target 프로브가 마감 내 미완료 — 롤백 안 함, 다음 실행에 재프로브: $PROBE_REASON"
      ;;
    10)
      if rollback "$prev" "$target 호환성 실패"; then
        add_skip "$target" "호환성 실패(2회 재현): $PROBE_REASON"
        cli_fail incompatible "$target" "$target 호환성 실패 — $prev 로 되돌림, skip 등록. 표준 틀 점검 필요: $PROBE_REASON"
      fi
      ;;
    *)
      # 원인 불명 단발 실패 — 롤백하고 기록만. 같은 목표로 연속 2회면 skip(제한된 재시도에도 재현).
      if rollback "$prev" "$target 원인 불명 프로브 실패"; then
        streak=$(( $(st_get '.cli.unknown_streak // 0') + 1 ))
        st_set '.cli.unknown_streak = $n' --argjson n "$streak"
        if [ "$streak" -ge 2 ]; then
          add_skip "$target" "원인 불명 $streak 회 연속: $PROBE_REASON"
          cli_fail unknown "$target" "$target 원인 불명 실패 $streak 회 연속 — $prev 로 되돌림, skip 등록: $PROBE_REASON"
        else
          cli_fail unknown "$target" "$target 원인 불명 실패 — $prev 로 되돌림(skip 안 함, 다음 실행에 재시도): $PROBE_REASON"
        fi
      fi
      ;;
  esac
  return 1
}

# 24시간 판정 — npm 메타데이터의 time 에서 안정 버전 키만(x.y.z — created·modified·-darwin 등 플랫폼
# 키·프리릴리스가 다 빠진다), 발표 후 24시간 지난 것 중 최고, 단 dist-tags.latest 이하. 시각은 node 날짜
# 파서로(ISO 소수초·Z 를 셸 date 로 이식성 있게 못 다룬다). 후보 없으면 빈 출력.
pick_target() {   # <npm view json 파일>
  node -e '
    const fs = require("fs");
    const meta = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const now = process.argv[2] ? Date.parse(process.argv[2]) : Date.now();
    if (Number.isNaN(now)) throw new Error("bad AU_NOW");
    const re = /^(\d+)\.(\d+)\.(\d+)$/;
    const key = v => v.match(re).slice(1).map(Number);
    const cmp = (a, b) => { const x = key(a), y = key(b); for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] - y[i]; return 0; };
    const latest = (meta["dist-tags"] || {}).latest;
    if (!latest || !re.test(latest)) process.exit(0);
    let best = "";
    for (const [v, t] of Object.entries(meta.time || {})) {
      if (!re.test(v) || cmp(v, latest) > 0) continue;
      const ts = Date.parse(t);
      if (Number.isNaN(ts) || now - ts < 24 * 3600 * 1000) continue;
      if (!best || cmp(v, best) > 0) best = v;
    }
    if (best) process.stdout.write(best + "\n");
  ' "$1" "${AU_NOW:-}"
}

# ── CLI 단계 ─────────────────────────────────────────────────────────────────────

# 예약 실행 환경 대조 — install 이 기록한 경로·npm 전역 prefix 와 다르면 fail(env_mismatch).
# prefix 가 다르면 npm i -g 가 지금 쓰는 codex 가 아닌 곳에 설치한다.
check_env() {
  local repo name path prefix
  repo=$(conf_get '.repo_dir // empty')
  if [ -z "$repo" ] || [ ! -f "$repo/lib/codex-gate.sh" ] || [ ! -f "$repo/lib/common.sh" ]; then
    cli_fail env_mismatch "env" "conf repo_dir 에 lib/codex-gate.sh 가 없음(${repo:-빈 값}) — Obsidian_setting 경로 확인 후 bin/auto-update install"
    return 1
  fi
  # shellcheck disable=SC1091
  . "$repo/lib/common.sh"
  # shellcheck disable=SC1091
  . "$repo/lib/codex-gate.sh"
  for name in node jq git; do
    path=$(conf_get ".bin.$name // empty")
    if [ -z "$path" ] || [ ! -x "$path" ]; then
      cli_fail env_mismatch "env" "conf 의 $name 경로가 실행 불가(${path:-빈 값}) — bin/auto-update install 다시"
      return 1
    fi
  done
  for path in "$CODEX" "$NPM"; do
    if [ ! -x "$path" ]; then
      cli_fail env_mismatch "env" "실행 불가: $path — bin/auto-update install 다시"
      return 1
    fi
  done
  prefix=$("$HOOKS/codex-run.sh" "$T_VERSION" "$NPM" prefix -g 2>>"$LOG" || true)
  if [ "$prefix" != "$(conf_get '.npm_prefix // empty')" ]; then
    cli_fail env_mismatch "env" "npm 전역 prefix 가 기록과 다름(지금 '${prefix}') — bin/auto-update install 다시"
    return 1
  fi
}

# 미검증 설치 버전 처리 — 업그레이드 없이 프로브만. 반환 0 = 검증됨(업그레이드 판단으로 진행) / 1 = 종료.
#   · 우리가 올리고 아직 검증 못 한 버전(cli.target = 설치 버전, prev 있음): 업그레이드 직후와 같은 처리
#     (롤백·skip 포함). 원래 prev 는 이 재검증이 끝날 때까지 그대로 둔다.
#   · 그 밖(사람이 손으로 설치·프로브가 바뀜): 롤백할 대상이 없으니 실패만 기록한다.
reverify() {   # <설치 버전> <codex --version 한 줄>
  local installed="$1" target prev verified_line
  target=$(st_get '.cli.target // empty')
  prev=$(st_get '.cli.prev // empty')
  verified_line=$(cat "$STAMP_VER" 2>/dev/null || true)
  log "installed $installed is not verified by the current probe - probing without upgrade"
  probe_with_retry
  # 성공한 업그레이드도 target/prev 를 남긴다. 버전 스탬프가 이미 맞으면 프로브 변경일 뿐,
  # 검증을 못 마친 설치가 아니므로 예전 prev 로 롤백하지 않는다.
  if [ "$target" = "$installed" ] && [ -n "$prev" ] && [ "$prev" != "$installed" ] && [ "$verified_line" != "$2" ]; then
    handle_probe "$installed" "$prev"
    return
  fi
  if [ "$PROBE_RC" -eq 0 ]; then
    st_set '.cli.verified = true | .cli.unknown_streak = 0'
    return 0
  fi
  local kind
  case "$PROBE_RC" in
    10) kind=incompatible ;;
    20) kind=unverifiable ;;
    21) kind=deadline ;;
    *) kind=unknown ;;
  esac
  cli_fail "$kind" "$installed" "설치된 $installed 이 행동 프로브 미통과(자동 업그레이드한 버전이 아니라 롤백 안 함) — 표준 틀·설치 점검 필요: $PROBE_REASON"
  return 1
}

upgrade() {   # <prev(검증된 설치 버전)> <목표>
  local prev="$1" target="$2" npm_rc=0 line now old_target
  old_target=$(st_get '.cli.target // empty')
  # prev·target 을 npm 전에 적어 둔다 — 중간에 죽어도 다음 실행이 "우리가 올리던 버전"을 안다.
  # 목표가 바뀌면 원인 불명 연속 횟수는 새로 센다.
  st_set '.cli.prev = $p | .cli.target = $t | .cli.verified = false
          | .cli.unknown_streak = (if $o == $t then (.cli.unknown_streak // 0) else 0 end)' \
    --arg p "$prev" --arg t "$target" --arg o "$old_target"
  log "upgrade $prev -> $target"
  "$HOOKS/codex-run.sh" "$T_NPM_INSTALL" "$NPM" i -g "$PKG@$target" >>"$LOG" 2>&1 || npm_rc=$?
  line=$(codex_version_line || true)
  now=$(ver_of "$line")

  if [ "$npm_rc" -ne 0 ] || [ "$now" != "$target" ]; then
    # npm 부분 실패: 기존 그대로면 fail, 바뀌었거나 파손이면 prev 로 복원(실패 시 broken).
    if [ "$now" = "$prev" ] && gate_ok; then
      st_set '.cli.installed = $v | .cli.verified = true' --arg v "$prev"
      cli_fail install_failed "$target" "npm i -g $PKG@$target 실패(rc=$npm_rc, 지금 ${now:-?}) — 기존 $prev 그대로. 권한 오류면 sudo 말고 npm prefix 를 점검"
      return 0
    fi
    if rollback "$prev" "npm i -g $PKG@$target 실패(rc=$npm_rc)로 설치가 바뀌거나 파손(지금 ${now:-codex 실행 불가})"; then
      cli_fail install_failed "$target" "npm i -g $PKG@$target 실패(rc=$npm_rc) — 설치가 바뀌어 $prev 로 복원"
    fi
    return 0
  fi
  st_set '.cli.installed = $v' --arg v "$target"

  # 1층(플래그)도 help 실행 자체가 일시 실패할 수 있다 — 두 번 실패할 때만 skip 한다.
  if ! gate_ok && ! gate_ok; then
    if rollback "$prev" "$target 플래그 게이트 실패"; then
      add_skip "$target" "플래그 게이트 실패(2회 재현, 로그 참조)"
      cli_fail incompatible "$target" "$target 플래그 게이트 실패 — $prev 로 되돌림, skip 등록. 표준 틀 점검 필요(로그 참조)"
    fi
    return 0
  fi

  probe_with_retry
  if handle_probe "$target" "$prev"; then
    cli_ok "$target" "$prev → $target 업그레이드·프로브 통과"
  fi
}

cli_stage() {
  local line installed meta target

  if [ "$(st_get '.broken != null')" = true ]; then
    log "CLI: broken since $(st_get '.broken.since // "?"') - upgrades stopped until 'bin/auto-update clear-broken'"
    set_outcome broken
    return 0
  fi
  check_env || return 0

  line=$(codex_version_line || true)
  installed=$(ver_of "$line")
  if [ -z "$installed" ]; then
    cli_fail env_mismatch "codex" "codex --version 실패(출력 '${line}') — codex 설치 점검"
    return 0
  fi
  if is_verified "$line"; then
    st_set '.cli.installed = $v | .cli.verified = true' --arg v "$installed"
  else
    st_set '.cli.installed = $v | .cli.verified = false' --arg v "$installed"
    # 재검증 실패도 롤백(npm 설치)으로 이어질 수 있으므로 사용자 exec 와 겹치지 않게 한다.
    if codex_exec_running; then
      log "CLI held: codex exec is running - retry verification next run"
      set_outcome held
      return 0
    fi
    reverify "$installed" "$line" || return 0
    # reverify 가 롤백 없이 통과했어야 여기 온다 — 설치 버전은 그대로다.
  fi

  meta="$RUN_DIR/npm-view.json"
  if ! "$HOOKS/codex-run.sh" "$T_NPM_VIEW" "$NPM" view "$PKG" time dist-tags --json >"$meta" 2>>"$LOG"; then
    cli_skipped "npm 메타데이터 조회 실패"
    return 0
  fi
  if ! target=$(pick_target "$meta" 2>>"$LOG"); then
    cli_skipped "npm 메타데이터 해석 실패"
    return 0
  fi
  if [ -z "$target" ]; then
    cli_skipped "발표 후 24시간 지난 안정 버전 없음"
    return 0
  fi
  if ver_ge "$installed" "$target"; then
    st_set '.cli.target = $t' --arg t "$target"
    cli_ok "$installed" "$installed 최신(목표 $target)·검증됨"
    return 0
  fi
  if [ -n "$(st_get --arg v "$target" '.skip // [] | map(select(.version == $v)) | .[].probe_id' | grep -Fx "$PROBE_ID" || true)" ]; then
    cli_skipped "목표 $target 은 skip 목록(같은 프로브) — bin/auto-update unskip $target 로 해제"
    return 0
  fi
  if codex_exec_running; then
    log "CLI held: codex exec is running - retry next run"
    set_outcome held
    return 0
  fi
  upgrade "$installed" "$target"
}

# ── 새 표준 확인 단계 ────────────────────────────────────────────────────────────
# fetch 만 한다(.git 의 ref 는 갱신된다 — 수용). 프롬프트로 멈추지 않게 GIT_TERMINAL_PROMPT=0·
# GCM_INTERACTIVE=false(윈도우 GCM; 다른 곳에선 무해), SSH 는 기존 sshCommand 를 **보존해** BatchMode 를
# 덧붙인다(대체하면 윈도우 한글 홈 우회 설정이 날아간다). 실패는 standards.error 에 기록만 한다.
# fetch 가 실패해도 남은 원격 추적 ref 로 센 값을 적는다 — 훅 문구가 "마지막 확인 시"인 이유.
standards_stage() {
  local n i name dir branch remote ssh cnt errs="" behind='{}' pathspec
  n=$(conf_get '.standards_repos // [] | length')
  for ((i = 0; i < n; i++)); do
    name=$(conf_get ".standards_repos[$i].name")
    dir=$(conf_get ".standards_repos[$i].dir")
    branch=$(conf_get ".standards_repos[$i].branch // \"main\"")
    if [ ! -d "$dir" ]; then
      errs="$errs$name: 경로 없음; "
      continue
    fi
    if ! remote=$(git -C "$dir" config --get "branch.$branch.remote"); then
      errs="$errs$name: $branch 의 upstream 없음; "
      continue
    fi
    ssh="${GIT_SSH_COMMAND:-$(git -C "$dir" config --get core.sshCommand || echo ssh)}"
    if ! GIT_SSH_COMMAND="$ssh -o BatchMode=yes" "$HOOKS/codex-run.sh" "$T_FETCH" \
      git -C "$dir" fetch --quiet "$remote" >>"$LOG" 2>&1; then
      errs="$errs$name: fetch 실패; "
    fi
    # 미러는 templates/global 변경만 센다 — templates/plugin 은 플러그인 자동 업데이트로 이미 받으므로
    # 세면 받을 것도 없는데 "deploy 하라"는 알림이 뜬다. 이름으로 고르는 상수라 conf 갱신이 필요 없다.
    pathspec=()
    if [ "$name" = "templates-mirror" ]; then pathspec=(-- templates/global); fi
    if cnt=$(git -C "$dir" rev-list --count "refs/heads/$branch..$branch@{upstream}" ${pathspec[@]+"${pathspec[@]}"} 2>>"$LOG"); then
      behind=$(jq -b -c -n --argjson b "$behind" --arg k "$name" --argjson v "$cnt" '$b + {($k): $v}')
    else
      errs="$errs$name: 커밋 수 계산 실패; "
    fi
  done
  st_set '.standards.checked_at = $t | .standards.behind = ((.standards.behind // {}) + $b)
          | .standards.error = (if $e == "" then null else $e end)' \
    --arg t "$(now_iso)" --argjson b "$behind" --arg e "${errs%; }"
  log "standards: behind=$behind${errs:+ errors: $errs}"
}

# ── 실행 골격 ────────────────────────────────────────────────────────────────────

# 단계를 서브셸에서 set -e 를 켠 채 돌린다. `( … ) || …` 꼴은 서브셸 안의 set -e 까지 꺼 버리므로
# set +e 로 감싸고 안에서 다시 켠다. 이 함수도 조건식 없이 호출해야 한다.
# 결과는 STAGE_RC 로 돌려줘 부모의 errexit 를 다시 켜도 비정상 종료를 처리할 수 있게 한다.
run_isolated() {
  set +e
  (
    set -e
    "$@"
  )
  STAGE_RC=$?
  set -e
}

on_exit() {
  local rc=$?
  set +e
  if [ "$STATUS_OK" -eq 1 ]; then
    if [ -z "$OUTCOME" ]; then
      OUTCOME=fail
      # broken·미해결 실패를 덮지 않는다 — broken 이 기록돼 있으면 그대로 둔다.
      if [ "$(st_get '.cli.result == "broken" or .cli.result == "fail"')" != true ]; then
        st_set '.cli.result = "fail" | .cli.kind = "unknown" | .cli.reason = $m | .cli.log = $l' \
          --arg m "자동 업그레이드 실행이 중간에 끝남(rc=$rc) — 로그 확인" --arg l "$LOG"
      fi
      log "run ended abnormally (rc=$rc)"
    fi
    st_set '.state = (if .broken != null then "broken" else $o end)' --arg o "$OUTCOME"
    log "=== run $RUN_ID end: $(st_get '.state')"
  fi
  release_lock
}

main() {
  local rc out
  export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=false
  case "$(uname -s)" in
    Darwin) PLATFORM=darwin ;;
    MINGW* | MSYS* | CYGWIN*) PLATFORM=windows ;;
    *) PLATFORM=other ;;
  esac
  mkdir -p "$CLAUDE_DIR"
  rotate_log
  RUN_ID="$(proc_start_epoch $$)-$$"
  if ! acquire_lock; then
    log "another run holds the lock ($(cat "$LOCK/owner" 2>/dev/null || true)) - skipping without touching status"
    exit 0
  fi
  LOCK_HELD=1
  trap on_exit EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  trap 'exit 129' HUP
  RUN_DIR=$(mktemp -d)
  log "=== run $RUN_ID start (pid $$)"

  # 상태 파일: 없으면 골격(install 이 보통 pending 으로 만든다). 깨졌으면 skip·broken 을 모르는 채
  # 업그레이드할 수 없으니 쓰지 않고 멈춘다 — 훅이 "확인 불가"로 알린다.
  if [ ! -f "$STATUS" ]; then
    printf '%s\n' '{"version":1,"state":"pending","skip":[],"broken":null,"notified":{}}' >"$STATUS.tmp"
    mv_retry "$STATUS.tmp" "$STATUS"
  fi
  if ! jq -e 'type == "object"' "$STATUS" >/dev/null 2>&1; then
    log "status file is not valid JSON - stopping without writing it"
    os_notify "Codex 자동 업그레이드" "상태 파일이 깨져 실행을 멈춤: $STATUS" >>"$LOG" 2>&1 || true
    exit 0
  fi
  STATUS_OK=1

  # 남은 running = 지난 실행이 trap 없이 죽었다(전원·KILL·배포 중 덮어쓰기). fail(중단됨)으로 정리한다.
  if [ "$(st_get '.state // ""')" = running ] && [ "$(st_get '.cli.result // ""')" != broken ]; then
    st_set '.cli.result = "fail" | .cli.kind = "unknown" | .cli.reason = $m | .cli.log = $l' \
      --arg m "이전 실행($(st_get '.run.id // "?"'))이 중단됨 — 로그 확인" --arg l "$LOG"
    log "previous run left state=running - recorded as fail"
  fi
  st_set '.state = "running" | .run = {id: $id, pid: $pid, started_at: $t} | .last_attempt_at = $t' \
    --arg id "$RUN_ID" --argjson pid "$$" --arg t "$(now_iso)"

  if [ ! -f "$CONF" ] || ! jq -e 'type == "object"' "$CONF" >/dev/null 2>&1; then
    st_set '.cli.result = "fail" | .cli.kind = "env_mismatch" | .cli.reason = $m | .cli.log = $l' \
      --arg m "auto-update.conf 없음/깨짐(미설치) — bin/auto-update install" --arg l "$LOG"
    alert "env_mismatch:conf" "auto-update.conf 없음/깨짐(미설치) — bin/auto-update install"
    OUTCOME=fail
    exit 0
  fi

  CODEX="${AU_CODEX:-$(conf_get '.bin.codex // empty')}"
  NPM="${AU_NPM:-$(conf_get '.bin.npm // empty')}"
  PROBE="${AU_PROBE:-$HOOKS/codex-probe.sh}"
  PROBE_ID=$(sha256_of "$PROBE")
  # launchd·작업 스케줄러는 셸 프로필을 안 읽는다 — 기록한 도구 경로를 PATH 앞에 둔다.
  # codex 디렉터리가 맨 앞이어야 게이트(command -v codex)·프로브가 같은 codex 를 본다.
  local bin
  for bin in "$(conf_get '.bin.git // empty')" "$(conf_get '.bin.jq // empty')" "$(conf_get '.bin.node // empty')" "$NPM" "$CODEX"; do
    if [ -n "$bin" ]; then PATH="$(dirname "$bin"):$PATH"; fi
  done
  export PATH

  run_isolated cli_stage
  rc=$STAGE_RC
  out=$(cat "$RUN_DIR/outcome" 2>/dev/null || true)
  if [ "$rc" -ne 0 ] || [ -z "$out" ]; then
    log "CLI stage ended abnormally (rc=$rc)"
    if [ "$(st_get '.cli.result // ""')" != broken ]; then
      if [ "$(st_get '.cli.result // ""')" != fail ]; then
        st_set '.cli.result = "fail" | .cli.kind = "unknown" | .cli.reason = $m | .cli.log = $l' \
          --arg m "CLI 단계가 비정상 종료(rc=$rc) — 로그 확인" --arg l "$LOG"
      fi
      alert "unknown:stage" "CLI 단계가 비정상 종료(rc=$rc) — 로그 $LOG"
      out=fail
    else
      out=broken
    fi
  fi
  OUTCOME="$out"

  run_isolated standards_stage
  rc=$STAGE_RC
  if [ "$rc" -ne 0 ]; then
    st_set '.standards.error = $e' --arg e "새 표준 확인 단계가 비정상 종료(rc=$rc)"
    log "standards stage ended abnormally (rc=$rc)"
  fi
}

main "$@"
