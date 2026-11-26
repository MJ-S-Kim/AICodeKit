#!/bin/bash
# Codex 호출용 모델을 자동으로 정한다 — reviewer/codex-collab이 매번 config.toml을 뒤지며
# 생각하지 않게(실측 30/41회) 하고, 상수 고정(모델 갱신 때마다 손봐야 함)도 피한다.
# 사용: model="$(~/.claude/hooks/codex-model.sh)"
# 출력 계약: 성공 = stdout 한 줄 · 후보 없음 = 빈 출력 · 진단은 전부 stderr · 종료 코드는 항상 0.
#
# ── 출처 1순위: ~/.codex/models_cache.json ──────────────────────────────────────────
# codex 가 계정의 가용 모델을 직접 받아 적는 캐시다. 손 등록이 필요 없다.
#   · 후보는 visibility == "list" 만. hide(고속·퇴역·내부용 — 2026-10 기준 gpt-reserve·
#     gpt-5.5·codex-auto-review)는 버전이 높아도 뺀다.
#   · 1차 — 프런티어 규칙: list 후보 중 description 이 대소문자 무시로 "frontier" 또는
#     "most capable"을 포함하는
#     모델이 있으면 그중에서 고른다(순위는 아래 버전 규칙과 같다).
#     왜: 사용자 의도는 "리뷰엔 능력 최상위"다. 버전 규칙만 쓰면 0.162.1 캐시에서
#     gpt-6.1-sol("Latest workhorse", priority 1)이 gpt-6-astra("Frontier intelligence…")를
#     이긴다 — 주력형이 새 세대 번호를 먼저 받기 때문이다. 캐시에 "프런티어"를 뜻하는 구조
#     필드는 없고(priority 도 6.1-sol 이 1위라 못 가린다) 설명 문자열뿐이라 거기에 기댄다.
#     실패 모드: OpenAI 가 설명 문구를 바꾸면 매칭이 0개가 되어 버전 규칙으로 떨어진다 — 그때
#     stderr 에 "프런티어 표기 없음"이 찍혀 리포트로 옮겨진다(조용히 바뀌지 않는다).
#     실제로 2026-11(CLI 0.172.0) 카탈로그에서 "frontier"가 사라지고 최상위가 "Our most capable
#     model…"(gpt-6.2-astra)로 바뀌어 이 경보가 났다 → 키워드에 "most capable"을 더했다.
#     또 바뀌면 같은 경보가 나니 그때 키워드만 고친다(구조 필드가 생기기 전까진 이게 최소다).
#     프런티어 경로의 stderr: 매칭 2개 이상(선택은 순위대로) · 고른 프런티어의 major 가 list 전체
#     최고 major 보다 낮음(새 세대 프런티어가 아직 표기 전일 수 있다). 이 경로에선 아래
#     "버전 1위 ≠ priority 1위" 경고를 내지 않는다 — 프런티어는 원래 priority 1위가 아닐 수 있어
#     오탐이다.
#   · 2차 — 버전 규칙(프런티어 매칭 0개일 때): 이름 버전 최고 → 같으면 priority 가 작은 쪽
#     (OpenAI 정렬. 같은 세대 안에선 주력 < 균형 < 고속 순으로 작다 — 5.6 계열이 sol 5 · terra 8 ·
#     luna 9) → 그래도 같으면 C 로케일 이름이 큰 쪽.
#     이름만 비교하면 5.6 세대에서 terra(균형급)가 잡힌다 — priority 동점 규칙이 그걸 막는다.
#   · 버전 규칙 경로에서 버전 1위와 priority 1위(list 중)가 다르면 stderr 경고 한 줄(선택은 버전
#     규칙 그대로). 새 세대의 고속형이 먼저 나와 상위 모델을 밀어내는 경우를 조용히 넘기지 않는다.
#   · 버전 숫자가 없는 list 이름은 건너뛰고 stderr 한 줄 — 새 플래그십이 숫자 없는 이름이면
#     옛 모델이 나오므로 시끄럽게 한다(프런티어 표기가 있어도 숫자가 없으면 후보가 아니다).
#   · 갱신: MCP 호출(2026-10-09 맥미니 실측)과 `codex exec`(2026-10-14 실측) 둘 다 호출 도중
#     캐시를 갱신한다(fetched_at 전진). TTL 성 갱신으로 보이고 TTL 은 1~23분 사이, 정확값은
#     미측정. 그래서 새 모델은 캐시에 반영된 뒤의 **다음 헬퍼 실행**부터 잡힌다(갱신 간격 안에선
#     여러 호출이 지나도 그대로이고, 호출자는 한 리뷰 동안 처음 고른 값을 재사용한다).
#   · 대가: 이 경로에선 config.toml 의 최상위 model 키가 무시된다. 그 키는 핀이 아니라 "최신
#     후보 보충" 수단이었고 캐시가 그 역할을 대신한다. 특정 모델을 강제하려면 호출 측의
#     "오케스트레이터가 넘긴 모델 우선"을 쓴다(env 오버라이드는 두지 않는다).
#
# ── 폴백: ~/.codex/config.toml (현행 규칙 그대로) ───────────────────────────────────
# 캐시 파일 없음 · jq 없음 · jq 실패(부분 출력이 있어도 통째로 버린다) · 버전 숫자 있는 list
# 후보 0개 — 이 넷이면 stderr 에 이유를 한 줄 남기고 config.toml 의 두 곳을 합친 후보에서 고른다:
#   ① [tui.model_availability_nux] 의 키들 — codex CLI 내부 UI 키(새 모델 안내를 봤는지 기록)라
#      "계정 가용 모델" 계약이 아니고, 저절로 최신이 되지 않는다(성공한 `codex exec --model` 이
#      기록을 남기는지는 기기를 가린다 — 절차는 handling-codex-errors "새 모델 등록").
#   ② 최상위(첫 [section] 헤더 이전) model 키의 값 — nux 섹션이 아예 없는 기기(윈도우 Codex
#      데스크톱 앱 형태, 2026-09-08)를 위해 후보로 더한다.
# 둘 다 비면 빈 출력이 되고, 호출 측 폴백 사슬로 넘어간다:
#   빈 출력 → model 미지정(CLI default) → 그래도 거부 → MISCONFIGURED 로 에스컬레이트.
# jq 는 이 저장소의 하드 의존이지만 이 헬퍼에선 소프트 의존이다(없으면 폴백).
#
# ── 버전 규칙 (두 출처 공통, pick_best 하나로) ───────────────────────────────────────
# 버전은 이름에 처음 나오는 숫자다. minor 가 없으면 0: gpt-5.6-sol → 5.6 / gpt-6-astra → 6.0 /
# gpt-7 → 7.0. minor 는 수치 비교라 6.10 > 6.9 다. 한계: 날짜형 이름(gpt-2026-01-01 류)은 첫
# 숫자가 커서 무조건 1위가 된다 — 그런 이름이 list 에 나타나면 이 규칙을 다시 본다.
#
# ── CLI 버전 스탬프 (경고만) ─────────────────────────────────────────────────────────
# ~/.codex/.standard-verified-version 이 있고 그 내용이 지금 `codex --version` 출력과 다르면
# stderr 경고 한 줄. 스탬프는 행동 프로브(플래그는 같은데 -c 키 의미가 바뀌어 조용히 기본값으로
# 도는 사고를 잡는 수동 점검)를 통과한 버전이다 — 다르면 그 점검을 안 한 CLI 로 돌고 있다는 뜻.
# 차단하지 않는다(경고는 리포트로 옮겨진다). 파일이 없거나 codex 가 없으면 조용히 건너뛴다.
#
# 이식성: awk 구문(LC_ALL=C 접두, [[:space:]], match+RSTART/RLENGTH, split(s, part, /\./), (#.*)?)
# 은 전부 POSIX 범위라 one-true-awk(맥 /usr/bin/awk)와 gawk(윈도우 Git Bash) 양쪽에서 돈다.
# **이 제약 안에서 고친다**: gawk 전용 확장(gensub, 배열 정렬, \\y 등)을 쓰면 맥에서 조용히 깨진다.
# sort -V 는 macOS 에 없어 쓰지 않는다.
set -euo pipefail

cache="$HOME/.codex/models_cache.json"
cfg="$HOME/.codex/config.toml"

# 입력: 한 줄에 "priority<TAB>이름[<TAB>프런티어여부(1/0)]" (priority 가 비면 매우 큰 값 = 동점;
# 셋째 칸은 캐시 경로만 준다). 출력: 최고 하나 또는 빈 출력.
# warn=1(캐시 경로)일 때만 프런티어 규칙을 쓰고 숫자 없는 이름 · 버전/priority 불일치 등을 stderr 로
# 알린다 — 폴백 경로는 현행과 같이 조용하다(priority 가 전부 같아 불일치도 생기지 않는다).
pick_best() {
  LC_ALL=C awk -v warn="$1" '
    BEGIN { FS = "\t"; ERR = "/dev/stderr" }
    # (major, minor, prio, name) 이 현재 1위 (bm, bn, bp, bnm) 보다 앞서는가 — 버전 최고 → priority
    # 작은 쪽 → 이름 큰 쪽. 전체 1위와 프런티어 1위가 같은 순위를 쓰도록 한 곳에 둔다.
    function better(major, minor, prio, name, bm, bn, bp, bnm) {
      return major > bm || (major == bm && (minor > bn ||
             (minor == bn && (prio < bp || (prio == bp && name > bnm)))))
    }
    {
      name = $2
      if (name == "") next
      prio = ($1 == "") ? 999999 : $1 + 0

      # list 중 priority 1위 (불일치 경고용). 숫자 없는 이름도 포함한다 — 그게 1위면 알릴 일이다.
      # 불일치 = 버전 1위보다 priority 가 **엄격히** 작은 후보가 있을 때(END 의 bprio != ptop).
      # priority 동점이면 버전 1위도 공동 1위라 밀려난 게 아니므로 경고하지 않는다 — pname 의
      # 이름 동점 처리는 메시지에 찍을 이름을 고정할 뿐 판정에 쓰지 않는다.
      if (!pfound || prio < ptop || (prio == ptop && name > pname)) {
        pfound = 1; ptop = prio; pname = name
      }

      if (!match(name, /[0-9]+(\.[0-9]+)?/)) {
        if (warn) print "codex-model: 버전 숫자 없는 list 모델 건너뜀: " name > ERR
        next
      }
      n = split(substr(name, RSTART, RLENGTH), part, /\./)
      major = part[1] + 0
      minor = (n > 1) ? part[2] + 0 : 0
      if (!found || better(major, minor, prio, name, bmaj, bmin, bprio, bname)) {
        found = 1; bmaj = major; bmin = minor; bprio = prio; bname = name
      }
      if (warn && $3 == "1") {
        fcount++
        if (fcount == 1 || better(major, minor, prio, name, fmaj, fmin, fprio, fname)) {
          fmaj = major; fmin = minor; fprio = prio; fname = name
        }
      }
    }
    END {
      if (!found) exit
      if (fcount > 0) {
        if (fcount > 1)
          print "codex-model: 프런티어 표기 모델 " fcount "개 — 순위대로 " fname " 선택" > ERR
        if (fmaj < bmaj)
          print "codex-model: 프런티어 " fname "(major " fmaj ") < list 최고 major " bmaj \
                " — 새 세대 프런티어가 아직 표기 전일 수 있음" > ERR
        print fname
        exit
      }
      if (warn)
        print "codex-model: 프런티어 표기 없음 — 버전 규칙으로" > ERR
      if (warn && bprio != ptop)
        print "codex-model: 버전 1위 " bname "(priority " bprio ") ≠ priority 1위 " pname \
              "(priority " ptop ") — 버전 규칙대로 " bname " 선택" > ERR
      print bname
    }
  '
}

# 스탬프 대조(위 "CLI 버전 스탬프"). 전부 if 조건 안이라 codex --version 이 실패해도 set -e 가
# 스크립트를 죽이지 않는다(종료 코드 0 계약).
stamp="$HOME/.codex/.standard-verified-version"
if [ -f "$stamp" ] && command -v codex >/dev/null 2>&1; then
  if cur="$(codex --version 2>/dev/null)" && verified="$(cat "$stamp")" && [ "$cur" != "$verified" ]; then
    echo "codex-model: codex 버전($cur)이 행동 프로브 통과 버전($verified)과 다름 — 행동 프로브를 다시 돌리고 스탬프 갱신" >&2
  fi
fi

reason=""
if [ ! -f "$cache" ]; then
  reason="파일 없음"
elif ! command -v jq >/dev/null 2>&1; then
  reason="jq 없음"
# 출력 전체를 변수에 받은 뒤 종료 코드로 판정한다 — 부분 출력 후 실패해도 그 출력은 쓰지 않는다.
# if 조건 안이라 set -e 가 폴백 전에 스크립트를 죽이지 않는다.
# 셋째 칸: description 에 "frontier"·"most capable"(대소문자 무시)이 있으면 1. description 이 없거나 문자열이 아니면 0.
elif ! list="$(jq -r '.models[]? | select(.visibility == "list")
    | "\(.priority // 999999)\t\(.slug)\t\(if ((.description | type) == "string" and (.description | test("frontier|most capable"; "i"))) then 1 else 0 end)"' "$cache" 2>/dev/null)"; then
  reason="jq 실패"
else
  best="$(printf '%s\n' "$list" | pick_best 1)"
  if [ -n "$best" ]; then
    printf '%s\n' "$best"
    exit 0
  fi
  reason="버전 숫자 있는 list 후보 0개"
fi
echo "codex-model: models_cache.json 사용 불가($reason) — config.toml 폴백" >&2

if [ ! -f "$cfg" ]; then
  exit 0
fi

# config.toml 에서 후보 이름만 뽑아(priority 없음) pick_best 로 넘긴다.
#  - [tui.model_availability_nux] 안에서는 **키**가 모델 이름이다. 따옴표가 있을 수도
#    ("gpt-5.6-sol" = 2) 없을 수도(gpt-6-astra = 1) 있다 — 둘 다 받는다.
#  - 최상위에서는 이름이 정확히 model 인 키의 **값**이다. model_reasoning_effort 를 오인하지 않게
#    키 이름을 정확히 맞춘다. 값의 따옴표는 "…" 도 '…'(TOML 리터럴 문자열) 도 받고, 없으면
#    공백·주석 앞까지 자른다. [desktop] 처럼 섹션 안에 있는 model 키는 최상위가 아니라 잡지 않는다.
LC_ALL=C awk '
  BEGIN { top = 1; SQ = sprintf("%c", 39) }
  # [section] 헤더를 만나면 최상위 구간이 끝난다. 그 줄이 nux 섹션인지에 따라 수집이 갈린다.
  /^[[:space:]]*\[/ {
    top = 0
    insec = ($0 ~ /^[[:space:]]*\[tui\.model_availability_nux\][[:space:]]*(#.*)?$/)
    next
  }
  {
    if ($0 ~ /^[[:space:]]*#/ || $0 !~ /=/) next

    if (insec) {
      name = $0
      sub(/=.*$/, "", name)
      gsub(/"/, "", name)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
    } else if (top && $0 ~ /^[[:space:]]*(model|"model")[[:space:]]*=/) {
      name = $0
      sub(/^[^=]*=/, "", name)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
      q = substr(name, 1, 1)
      if (q == "\"" || q == SQ) {
        name = substr(name, 2)
        p = index(name, q)
        if (p > 0) name = substr(name, 1, p - 1)
      } else {
        sub(/[[:space:]#].*$/, "", name)
      }
    } else next

    print "\t" name
  }
' "$cfg" | pick_best 0
