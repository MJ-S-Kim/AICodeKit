#!/bin/bash
# Codex 호출용 모델을 자동으로 정한다 — reviewer/codex-collab이 매번 config.toml을 뒤지며
# 생각하지 않게(실측 30/41회) 하고, 상수 고정(모델 갱신 때마다 손봐야 함)도 피한다.
#
# 출처: ~/.codex/config.toml 의 [tui.model_availability_nux]. 주의 — 이것은 codex CLI의
# 내부 UI 키(새 모델 안내를 봤는지 기록)이지 "계정 가용 모델" 계약이 아니다. 다만 이 계정은
# CLI default 모델을 400으로 거부하고(handling-codex-errors 참조) 이 키 말고는 가용 목록이
# 없어 차선으로 쓴다. codex가 이 키를 없애면 빈 출력이 되고, 호출 측 폴백 사슬로 넘어간다:
#   빈 출력 → model 미지정(CLI default) → 그래도 거부 → MISCONFIGURED 로 에스컬레이트.
# 사용: model="$(~/.claude/hooks/codex-model.sh)"
set -euo pipefail

cfg="$HOME/.codex/config.toml"
if [ ! -f "$cfg" ]; then
  exit 0
fi

# 섹션 안의 "gpt-5.6-sol" = 1 같은 줄에서 따옴표 안 이름만 뽑아, 이름의 첫 major.minor 로 정렬해
# 최고 버전을 낸다 (macOS sort 에 -V 가 없어 수치 키로 정렬). 버전 숫자 없는 이름은 건너뛴다.
sed -n '/^\[tui\.model_availability_nux\]/,/^\[/p' "$cfg" \
  | awk -F'"' '/^"/{print $2}' \
  | while IFS= read -r m; do
      v="$(printf '%s' "$m" | sed -E 's/^[^0-9]*([0-9]+)\.([0-9]+).*$/\1 \2/')"
      case "$v" in
        *[!0-9\ ]*|"") continue ;;
      esac
      printf '%s %s\n' "$v" "$m"
    done \
  | sort -k1,1n -k2,2n \
  | tail -n 1 \
  | awk '{print $3}'
