#!/bin/bash
# Codex 호출용 모델을 자동으로 정한다 — reviewer/codex-collab이 매번 config.toml을 뒤지며
# 생각하지 않게(실측 30/41회) 하고, 상수 고정(모델 갱신 때마다 손봐야 함)도 피한다.
#
# 출처: ~/.codex/config.toml 의 [tui.model_availability_nux]. 주의 — 이것은 codex CLI의
# 내부 UI 키(새 모델 안내를 봤는지 기록)이지 "계정 가용 모델" 계약이 아니다. 다만 이 계정은
# CLI default 모델을 400으로 거부하고(handling-codex-errors 참조) 이 키 말고는 가용 목록이
# 없어 차선으로 쓴다. codex가 이 키를 없애면 빈 출력이 되고, 호출 측 폴백 사슬로 넘어간다:
#   빈 출력 → model 미지정(CLI default) → 그래도 거부 → MISCONFIGURED 로 에스컬레이트.
#
# 갱신 조건 (실측 2026-09-07) — 이 목록은 **codex TUI를 띄울 때만** 기록된다. MCP 호출로도
# `codex exec` 로도 갱신되지 않는다: `@openai/codex` 를 0.153.4 로 올리고 MCP를 여러 번 부르고
# `codex exec` 까지 돌렸지만 ~/.codex/config.toml 의 mtime 이 8월 28일 그대로였다. 따라서
# **기기마다 `codex` 를 한 번 띄웠다 나와야** 새 모델이 목록에 들어온다 — 안 그러면 이 스크립트는
# 조용히 옛 모델을 계속 낸다. config.toml 은 머신 축이라 Vault 가 나르지 않는다(기기별로 각자).
# 사용: model="$(~/.claude/hooks/codex-model.sh)"
set -euo pipefail

cfg="$HOME/.codex/config.toml"
if [ ! -f "$cfg" ]; then
  exit 0
fi

# 섹션 안의 키에서 모델 이름을 뽑아 최고 버전 하나만 낸다.
#  - 키는 따옴표가 있을 수도("gpt-5.6-sol" = 2) 없을 수도(gpt-6-astra = 1) 있다 — 둘 다 받는다.
#  - 버전은 이름에 처음 나오는 숫자다. minor 가 붙어 있지 않으면 0 으로 본다:
#    gpt-5.6-sol → 5.6 / gpt-6-astra → 6.0 / gpt-6.1-sol → 6.1 / gpt-7 → 7.0.
#    그래서 6.0 > 5.6 이 성립한다 — 예전엔 major.minor 만 인식해 점 없는 이름을 통째로 버렸고,
#    그 탓에 gpt-6-astra 가 떠도 5.x 에 조용히 고정됐다.
#  - 숫자가 전혀 없는 이름(codex-preview 등)은 건너뛴다.
#  - 동점 규칙: major·minor 가 같으면 이름이 C 로케일 문자열로 더 큰 쪽을 고른다. 파일 등장
#    순서에 의존하지 않으므로 같은 목록이면 몇 번을 돌려도 같은 값이 나온다.
#  - 다음 [section] 헤더를 만나면 수집을 멈춘다 — 섹션 이름을 모델로 오인하지 않게.
# 비교는 awk 안에서 수치로 한다. sort -V 는 macOS 에 없어 쓰지 않는다.
LC_ALL=C awk '
  /^[[:space:]]*\[/ {
    insec = ($0 ~ /^[[:space:]]*\[tui\.model_availability_nux\][[:space:]]*(#.*)?$/)
    next
  }
  {
    if (!insec || $0 ~ /^[[:space:]]*#/ || $0 !~ /=/) next
    name = $0
    sub(/=.*$/, "", name)
    gsub(/"/, "", name)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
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
