#!/bin/bash
# shellcheck disable=SC2016  # jq 필터 안의 $변수는 jq 가 푼다 — 작은따옴표가 의도다
# SessionStart 훅(matcher startup|resume) — Codex 자동 업그레이드 상태를 세션 첫머리에 한 줄로 알린다.
# 자동 업그레이드 본체(codex-auto-update.sh)가 남긴 ~/.claude/auto-update.status 를 **읽기만** 한다.
# 네트워크 없음 · 항상 exit 0 · 정상이면 출력 없음. 형식 계약: Vault plans/2026-10-20-auto-update.schema.md.
#
# 알리는 조건(하나라도 있으면 {"systemMessage": "…"} 한 줄):
#   · broken 이 남음 / cli.result = fail(미해결 실패 — CLI 단계가 ok 로 끝나야 지워진다)
#   · 마지막 성공(last_success_at, 없으면 conf.installed_at)이 3일 초과 — 단 지금 실행 중(state=running)이고
#     같은 PID·시작시각의 프로세스가 살아 있고 RUN_MAX_SECS 안이면 억제(그 실행이 곧 결과를 낸다)
#   · 새 표준: standards.behind 중 >0 — "마지막 확인 시 N커밋" + 그 기기의 받는 명령
#   · conf 는 있는데 status 가 없거나 깨짐("확인 불가")
# conf 도 status 도 없으면(미설치 기기) 조용히 끝난다.
#
# RUN_MAX_SECS 는 본체의 단계 마감 합(최악 ≈ 35분)보다 커야 한다 — 본체 마감을 늘리면 여기도 본다.
# 시각 해석은 jq 안에서(소수초·Z·±HH:MM 오프셋 모두) — 셸 date 는 맥·윈도우 문법이 달라 쓰지 않는다.
set -euo pipefail

CONF="$HOME/.claude/auto-update.conf"
STATUS="$HOME/.claude/auto-update.status"
RUN_MAX_SECS=3600
STALE_SECS=$((3 * 86400))

# 본체의 owner 계약과 같은 PID·시작 epoch 확인. 남은 running 이나 재사용된 PID 는 억제 근거가 아니다.
run_alive() {
  local owner pid epoch actual s btime hz
  owner=$(jq -b -r '.run.id // empty' "$STATUS") || return 1
  [[ "$owner" =~ ^[1-9][0-9]*-[1-9][0-9]*$ ]] || return 1
  epoch=${owner%-*}
  pid=${owner##*-}
  kill -0 "$pid" 2>/dev/null || return 1
  if [ -r "/proc/$pid/stat" ]; then
    s=$(cat "/proc/$pid/stat") || return 1
    s=${s##*) }
    # shellcheck disable=SC2086  # /proc stat 의 3번째 필드부터 의도적 단어 분리.
    set -- $s
    btime=$(awk '$1 == "btime" {print $2}' /proc/stat) || return 1
    hz=$(getconf CLK_TCK) || return 1
    [ -n "$btime" ] && [ -n "$hz" ] || return 1
    actual=$(( btime + ${20} / hz ))
  else
    s=$(LC_ALL=C ps -o lstart= -p "$pid") || return 1
    s="${s%"${s##*[! ]}"}"
    actual=$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$s" +%s) || return 1
  fi
  [ "$(( actual - epoch ))" -le 2 ] && [ "$(( epoch - actual ))" -le 2 ]
}

main() {
  local conf_json alive=false
  if [ ! -f "$CONF" ] && [ ! -f "$STATUS" ]; then
    return 0
  fi
  if [ ! -f "$STATUS" ] || ! jq -e 'type == "object"' "$STATUS" >/dev/null 2>&1; then
    jq -b -n -c '{systemMessage: "[auto-update] Codex 자동 업그레이드 상태 확인 불가 — ~/.claude/auto-update.status 가 없거나 깨짐(로그 ~/.claude/auto-update.log, bin/auto-update status)"}'
    return 0
  fi
  conf_json=$(jq -b -c 'if type == "object" then . else {} end' "$CONF" 2>/dev/null || echo '{}')
  if run_alive 2>/dev/null; then alive=true; fi

  jq -b -c --argjson conf "$conf_json" --argjson alive "$alive" --argjson runmax "$RUN_MAX_SECS" --argjson stale "$STALE_SECS" '
    # ISO8601 → epoch. 소수초를 버리고 Z 또는 ±HH:MM(±HHMM) 오프셋을 반영한다. 해석 불가면 null.
    def epoch:
      if type != "string" then null else
        (capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:?[0-9]{2})$") // null) as $c
        | if $c == null then null else
            (($c.d + "Z") | fromdateiso8601) as $t
            | if $c.z == "Z" then $t else
                ($c.z | gsub(":"; "")) as $z
                | (($z[1:3] | tonumber) * 3600 + ($z[3:5] | tonumber) * 60) as $off
                | if ($z[0:1] == "-") then $t + $off else $t - $off end
              end
          end
      end;
    . as $s
    | now as $now
    | [
        (if $s.broken != null then
           "Codex 자동 업그레이드 중단(broken): \($s.broken.reason // "사유 없음") — 해제: bin/auto-update clear-broken"
         else empty end),
        (if $s.broken == null and ($s.cli.result // "") == "fail" then
           "Codex 자동 업그레이드 실패: \($s.cli.reason // "사유 없음") (로그 \($s.cli.log // "~/.claude/auto-update.log"))"
         else empty end),
        ((($s.last_success_at // $conf.installed_at) | epoch) as $ref
         | (($s.run.started_at // null) | epoch) as $start
         | if $ref == null or ($now - $ref) <= $stale then empty
           elif ($s.state == "running" and $alive and $start != null and ($now - $start) < $runmax) then empty
           else "Codex 자동 업그레이드: 마지막 성공 \((($now - $ref) / 86400) | floor)일 전 (bin/auto-update status)" end),
        ([($s.standards.behind // {}) | to_entries[] | select((.value | type) == "number" and .value > 0)
          | "\(.key) \(.value)커밋"] as $b
         | if ($b | length) == 0 then empty else
             "새 표준 있음(마지막 확인 시 \($b | join(", ")) — 미러는 global 변경만 셈) — "
             + (if $conf.platform == "windows" then "git pull && bin/deploy --global"
                elif $conf.platform == "darwin" then "git pull && bin/mirror pull && bin/deploy --global"
                else "맥: git pull && bin/mirror pull && bin/deploy --global / 윈도우: git pull && bin/deploy --global" end)
           end)
      ]
    | if length == 0 then empty else {systemMessage: ("[auto-update] " + join(" · "))} end
  ' "$STATUS"
}

main || true
exit 0
