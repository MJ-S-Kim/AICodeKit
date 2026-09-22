#!/bin/bash
# Codex 호출용 모델을 자동으로 정한다 — reviewer/codex-collab이 매번 config.toml을 뒤지며
# 생각하지 않게(실측 30/41회) 하고, 상수 고정(모델 갱신 때마다 손봐야 함)도 피한다.
#
# 출처는 ~/.codex/config.toml 의 두 곳이고, 둘을 합친 후보에서 최고 버전 하나를 고른다:
#   ① [tui.model_availability_nux] 의 키들. 주의 — 이것은 codex CLI의 내부 UI 키(새 모델
#      안내를 봤는지 기록)이지 "계정 가용 모델" 계약이 아니다. 다만 이 계정은 CLI default
#      모델을 400으로 거부하고(handling-codex-errors 참조) 이 스크립트가 아는 목록이 이것
#      뿐이라 차선으로 쓴다. (2026-09-22: ~/.codex/models_cache.json 이 계정의 실제 가용
#      모델을 codex 가 직접 갱신해 담는 더 나은 출처로 확인됐다 — 전환은 아직 안 했다.)
#   ② 최상위(첫 [section] 헤더 이전) model 키의 값 — 그 기기의 실효 기본 모델.
# ②가 있는 이유 (2026-09-08 윈도우 실측): Codex 데스크톱 앱이 관리하는 config.toml 은
# [desktop]·[plugins.*] 구조라 nux 섹션이 아예 생기지 않는다 — `codex exec --model` 을
# 성공시켜도 안 생겼다(맥미니에서는 그 한 줄로 기록된다). 그런 기기에서는 ①만으로 영구히
# 빈 출력이라, 결과 모델은 맞아도 리뷰 리포트·bench 에 무엇으로 돌았는지 안 남는다.
# 폴백 분기가 아니라 후보를 하나 더한 것이므로, nux 가 있는 기기에서도 최상위 model 이 더
# 최신이면 그걸 집는다. 둘 다 비면 빈 출력이 되고, 호출 측 폴백 사슬로 넘어간다:
#   빈 출력 → model 미지정(CLI default) → 그래도 거부 → MISCONFIGURED 로 에스컬레이트.
#
# 갱신 조건 (실측 2026-09-07) — 목록은 저절로 최신이 되지 않는다. 관찰한 것만 적는다:
#   · 이미 목록에 있는 모델로 MCP 호출을 여러 번 해도 안 바뀐다 (mtime 그대로).
#   · 없는 모델로 호출해 400 으로 실패하면 안 바뀐다 (`--model __probe__`).
#   · **목록에 없던 모델로 성공하면 그때 기록된다** — `codex exec --model gpt-6-astra` 성공
#     직후 `gpt-6-astra = 1` 이 추가됐다(따옴표 없이! 그래서 이 스크립트는 두 표기를 다 받는다).
#   · TUI 경로는 확인하지 않았다. 기존 항목들의 값이 2 인 걸 보면 그쪽에서 온 듯하지만 미검증이다.
#   · **위 규칙은 기기를 가린다** (2026-09-22 맥북 실측). 같은 0.153.4, nux 섹션도 있는데
#     `codex exec --model gpt-6-astra` 가 성공했는데도 항목이 안 붙었다. 원인은 못 밝혔다.
# 따라서 `codex exec` 한 번은 **시도**이지 등록의 보장이 아니다. 성공해도 이 스크립트의 출력으로
# 반드시 확인하고, 안 잡혔으면 ② 최상위 model 키를 손으로 넣는다(있으면 교체) — 절차와 기기별
# 실측은 handling-codex-errors 스킬의 "새 모델 등록"이 단일 출처다. 어느 쪽도 안 하면 이
# 스크립트는 조용히 옛 모델을 계속 낸다. config.toml 은 머신 축이라 Vault 가 나르지 않는다.
#
# 이식성: 버전 비교에 쓰는 awk 구문(LC_ALL=C 접두, [[:space:]], match+RSTART/RLENGTH,
# split(s, part, /\./), (#.*)? )은 전부 POSIX awk 범위다. gawk 는 그 상위집합이라 one-true-awk
# (맥)와 gawk 5.3.2(윈도우 Git Bash) 양쪽에서 돈다 — 실행 검증도 두 계열 다 마쳤다.
# **이 제약 안에서 고친다**: gawk 전용 확장(gensub, 배열 정렬, \\y 등)을 쓰면 맥에서 조용히 깨진다.
# 사용: model="$(~/.claude/hooks/codex-model.sh)"
set -euo pipefail

cfg="$HOME/.codex/config.toml"
if [ ! -f "$cfg" ]; then
  exit 0
fi

# 후보를 두 곳에서 모아 같은 비교 규칙으로 최고 버전 하나만 낸다.
#  - [tui.model_availability_nux] 안에서는 **키**가 모델 이름이다. 키는 따옴표가 있을 수도
#    ("gpt-5.6-sol" = 2) 없을 수도(gpt-6-astra = 1) 있다 — 둘 다 받는다.
#  - 최상위에서는 이름이 정확히 model 인 키의 **값**이 모델 이름이다. model_reasoning_effort
#    를 모델로 오인하지 않게 키 이름을 정확히 맞춘다. 값의 따옴표는 "…" 도 '…'(TOML 리터럴
#    문자열, 이 파일에서 실제로 쓰인다) 도 받고, 없으면 공백·주석 앞까지 자른다.
#    [desktop] 처럼 섹션 안에 있는 model 키는 최상위가 아니므로 잡지 않는다.
#  - 버전은 이름에 처음 나오는 숫자다. minor 가 붙어 있지 않으면 0 으로 본다:
#    gpt-5.6-sol → 5.6 / gpt-6-astra → 6.0 / gpt-6.1-sol → 6.1 / gpt-7 → 7.0.
#    그래서 6.0 > 5.6 이 성립한다 — 예전엔 major.minor 만 인식해 점 없는 이름을 통째로 버렸고,
#    그 탓에 gpt-6-astra 가 떠도 5.x 에 조용히 고정됐다.
#  - 숫자가 전혀 없는 이름(codex-preview 등)은 건너뛴다.
#  - 동점 규칙: major·minor 가 같으면 이름이 C 로케일 문자열로 더 큰 쪽을 고른다. 파일 등장
#    순서에 의존하지 않으므로 같은 목록이면 몇 번을 돌려도 같은 값이 나온다.
# 비교는 awk 안에서 수치로 한다. sort -V 는 macOS 에 없어 쓰지 않는다.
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

    if (!match(name, /[0-9]+(\.[0-9]+)?/)) next
    n = split(substr(name, RSTART, RLENGTH), part, /\./)
    major = part[1] + 0
    minor = (n > 1) ? part[2] + 0 : 0
    if (!found || major > bmaj ||
        (major == bmaj && (minor > bmin || (minor == bmin && name > bname)))) {
      found = 1; bmaj = major; bmin = minor; bname = name
    }
  }
  END { if (found) print bname }
' "$cfg"
