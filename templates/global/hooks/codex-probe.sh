#!/bin/bash
# 행동 프로브 — CLI 게이트 2층을 코드로 옮긴 것(SSOT: 이 파일). 스킬 handling-codex-errors 는 여기를 가리킨다.
# 사용: ~/.claude/hooks/codex-probe.sh        (인자 없음. 실제 Codex 를 두 번 부른다 — 계정 사용량이 든다)
# 부르는 곳: 사람(@openai/codex 를 올린 직후 1회, 기기마다) · codex-auto-update.sh(업그레이드 직후·미검증일 때).
#
# 무엇을 보나 — 플래그가 그대로여도 `-c` 키 이름·의미가 바뀌면 CLI 는 에러 없이 기본값으로 돈다
# (2026-09 MCP `config.reasoningEffort` 사고와 같은 성질). 그래서 **실제 기본값과 다른** 값을 exec·resume
# 에 각각 주고, 세션 로그의 turn_context 에 그 값이 실제로 적용됐는지 본다.
# effort 는 2027-01-01 부터 `--effort` 플래그다(0.180.0 이 `-c model_reasoning_effort` 를 deprecated 로 경고).
# 모르는 플래그는 CLI 가 거부하므로(→ 10) "조용히 무시" 위험은 resume 의 `-c sandbox_mode` 에 남는다 —
# 그래도 플래그 이름이 남은 채 의미가 바뀔 수 있어 effort 적용값 대조는 그대로 둔다.
#   · 모델 A·B: models_cache 의 list 후보 중 config.toml 최상위 model(기본 모델)을 뺀 **끝의 두 개**.
#     CLI 내장 기본값은 설정에 안 보여 목록 앞쪽 최신 모델일 수 있다 — 2026-10-19 0.163.0 첫 프로브에서
#     A 가 기본값 gpt-6-astra 와 같아 exec -m 확인이 변별력을 잃었다.
#   · effort: exec=low · resume=medium (서로 다르게 — resume 이 설정을 이어받아도 구별된다).
#   · 샌드박스: 둘 다 read-only. exec·resume 모두 기본값이 workspace-write 라(2026-10-14 실측, 신뢰된
#     저장소 기준) 유일한 안전한 비기본값이다. 언젠가 resume 이 설정을 **잇게** 바뀌면 resume 샌드박스
#     확인은 변별력을 잃는다 — 그때도 resume -m(B≠A) 확인은 유효하다.
#   · cwd: exec 은 -C <D>(부모 cwd 와 다른 새 git 저장소), resume 은 `cd <D>` 로. 기대값 = pwd -P 로 정규화한 D.
#
# 종료 코드(계약 — 스키마 plans/2026-10-20-auto-update.schema.md, 본체가 이 값으로 롤백을 가른다):
#   0  통과 → 스탬프 2개 갱신(~/.codex/.standard-verified-version = `codex --version` 한 줄 · 형식 불변,
#      codex-model.sh 가 소비 / ~/.codex/.standard-verified-probe = 이 파일의 sha256)
#   10 호환성 실패 — 적용값이 기대값과 다름 · CLI 가 플래그를 거부함
#   20 검증 불가 — auth·rate_limit·network 문구, 또는 선택 모델이 계정에서 안 됨(긍정 증거가 있을 때만)
#   21 마감 — codex-run.sh 124(마감 내 미완료)
#   30 원인 불명/형식 변화 — 이벤트 누락·turn_context 필드 빔·세션 파일 못 찾음 등. **빈 결과는 실패다.**
# stdout 마지막 줄 = `PROBE <코드> <한 줄 사유>`. 메시지는 ASCII — 윈도우 콘솔(cp949)에서 한글이 깨진다.
#
# 이식성: macOS 기본 bash 3.2 에서 돈다(mapfile·연관배열 없음). jq 는 -b(윈도우 jq.exe 의 CRLF 방지).
# 윈도우: turn_context.cwd 는 네이티브 경로(C:\...)로 찍힌다(2026-11-02 실측) — cygpath -w 로 기대값을 바꾼다.
set -euo pipefail

HOOKS="$HOME/.claude/hooks"
CODEX_DIR="$HOME/.codex"
DEADLINE=120            # 호출당 마감(초). "Reply with exactly: OK" 한 턴이 이보다 길면 정상이 아니다.
PROMPT='Reply with exactly: OK'

done_with() {   # <코드> <사유>
  trap - EXIT
  printf 'PROBE %s %s\n' "$1" "$2"
  exit "$1"
}

# 파일 I/O·도구 실행 실패도 계약 밖 종료코드로 새지 않게 한다.
trap 'done_with 30 "probe ended unexpectedly (rc=$?)"' EXIT

# 실패한 호출을 분류한다. 긍정 증거가 있는 것만 20/10 으로, 나머지는 30(분류 기본값 — 리뷰 보완 사양).
# 인자: <rc> <events.jsonl> <stderr 파일> <라벨>
classify_failure() {
  local rc="$1" ev="$2" err="$3" label="$4" msgs model
  if [ "$rc" -eq 124 ]; then
    done_with 21 "$label: no completion within ${DEADLINE}s (codex-run.sh 124)"
  fi
  # stderr + 최상위 error 이벤트의 message + turn.failed 의 error.message. 형식이 깨진 줄은 건너뛴다.
  msgs="$(cat "$err" 2>/dev/null || true)
$(jq -b -R -r 'fromjson? | select(type == "object")
    | if .type == "error" then (.message // empty)
      elif .type == "turn.failed" then (.error.message // empty)
      else empty end' "$ev" 2>/dev/null || true)"
  if grep -Eiq 'not logged in|token expired|unauthorized|(^|[^0-9])401([^0-9]|$)|(^|[^0-9])429([^0-9]|$)|rate limit|quota|too many requests|usage limit|ECONNREFUSED|ENOTFOUND|ECONNRESET|ETIMEDOUT|network|error sending request|stream disconnected' <<<"$msgs"; then
    done_with 20 "$label: auth/rate_limit/network: $(printf '%s' "$msgs" | tr '\n' ' ' | LC_ALL=C tr -cd '\40-\176' | cut -c1-160)"
  fi
  # model_unsupported 는 "선택 모델이 이 계정에서 안 된다"가 분명할 때만 계정 문제(20)로 본다.
  model="$model_a"
  if [ "$label" = resume ]; then model="$model_b"; fi
  if grep -Fq -- "$model" <<<"$msgs" && \
    grep -Eiq "model.*(not supported.*(account|api key)|does not exist|not found|do not have access)" <<<"$msgs"; then
    done_with 20 "$label: model unavailable for this account: $(printf '%s' "$msgs" | tr '\n' ' ' | LC_ALL=C tr -cd '\40-\176' | cut -c1-160)"
  fi
  # clap(인자 파서) 거부 = 표준 틀이 쓰는 플래그·서브커맨드가 없어졌다.
  if grep -Eiq 'unexpected argument|unrecognized subcommand|invalid value for|unknown option' <<<"$msgs"; then
    done_with 10 "$label: CLI rejected a flag the standard uses: $(printf '%s' "$msgs" | tr '\n' ' ' | LC_ALL=C tr -cd '\40-\176' | cut -c1-160)"
  fi
  done_with 30 "$label: failed (rc=$rc) without a known cause or turn.completed event"
}

# 호출 성공 계약: rc 0 · 최상위 turn.completed 있음 · 최상위 turn.failed/error 없음.
# 문자열 grep 이 아니라 jq 로 최상위 .type 만 본다(중첩 item.type=="error" 를 잡지 않게).
call_ok() {   # <rc> <events.jsonl>
  local types
  [ "$1" -eq 0 ] || return 1
  types="$(jq -b -R -r 'fromjson? | select(type == "object") | .type // empty' "$2" 2>/dev/null || true)"
  grep -qx 'turn.completed' <<<"$types" || return 1
  ! grep -Eqx 'turn.failed|error' <<<"$types"
}

for tool in codex jq git perl; do
  command -v "$tool" >/dev/null 2>&1 || done_with 30 "'$tool' not found on PATH"
done
[ -x "$HOOKS/codex-run.sh" ] || done_with 30 "$HOOKS/codex-run.sh missing (deploy --global first)"

ver_line="$("$HOOKS/codex-run.sh" 30 codex --version 2>/dev/null)" || done_with 30 "'codex --version' failed"
[ -n "$ver_line" ] || done_with 30 "'codex --version' printed nothing"

# 기본 모델 = config.toml 최상위(첫 [section] 앞) model 키. 없으면 빈 값(아무것도 빼지 않는다).
def=""
if [ -f "$CODEX_DIR/config.toml" ]; then
  def="$(awk -F'"' '/^\[/{exit} /^[[:space:]]*model[[:space:]]*=/{print $2}' "$CODEX_DIR/config.toml")"
fi
[ -f "$CODEX_DIR/models_cache.json" ] || done_with 30 "models_cache.json missing - cannot choose probe models"
pair="$(jq -b -r --arg d "$def" '[.models[]? | select(.visibility == "list" and .slug != $d) | .slug] | .[-2:] | join(" ")' \
  "$CODEX_DIR/models_cache.json" 2>/dev/null)" || done_with 30 "models_cache.json unreadable (format change?)"
model_a="${pair%% *}"
model_b="${pair##* }"
if [ -z "$model_a" ] || [ "$model_a" = "$model_b" ]; then
  done_with 30 "need two list models other than the default (got '$pair')"
fi

# D = 대상 저장소(새 git 저장소, 물리 경로로 정규화) · W = 출력과 exec 의 부모 cwd(D 와 달라야 -C 가 검증된다).
dir_d="$(cd "$(mktemp -d)" && pwd -P)"
git -C "$dir_d" init -q
dir_w="$(mktemp -d)"
expect_cwd="$dir_d"
if command -v cygpath >/dev/null 2>&1; then
  expect_cwd="$(cygpath -w "$dir_d")"   # 윈도우: codex 는 네이티브 경로를 적는다(미실측)
fi
echo "probe: $ver_line  A=$model_a B=$model_b  D=$dir_d  out=$dir_w"

# 1) 새 스레드 — exec 쪽 플래그(-m · --effort · -s · -C)
rc=0
(cd "$dir_w" && printf '%s\n' "$PROMPT" | "$HOOKS/codex-run.sh" "$DEADLINE" codex exec -m "$model_a" \
  --effort low -s read-only -C "$dir_d" --json - >"$dir_w/e1.jsonl" 2>"$dir_w/s1.txt") || rc=$?
call_ok "$rc" "$dir_w/e1.jsonl" || classify_failure "$rc" "$dir_w/e1.jsonl" "$dir_w/s1.txt" "exec"
thread="$(jq -b -R -n -r '[inputs | fromjson? | select(type == "object" and .type == "thread.started") | .thread_id // empty]
  | first // empty' "$dir_w/e1.jsonl")"
[ -n "$thread" ] || done_with 30 "exec: no thread.started/thread_id in events (format change?)"

# 2) 같은 스레드 resume — resume 은 아무것도 잇지 않으므로(2026-10-14 실측) 모델·effort·샌드박스를 다 준다.
rc=0
(cd "$dir_d" && printf '%s\n' "$PROMPT" | "$HOOKS/codex-run.sh" "$DEADLINE" codex exec resume "$thread" -m "$model_b" \
  --effort medium -c sandbox_mode='"read-only"' --json - >"$dir_w/e2.jsonl" 2>"$dir_w/s2.txt") || rc=$?
call_ok "$rc" "$dir_w/e2.jsonl" || classify_failure "$rc" "$dir_w/e2.jsonl" "$dir_w/s2.txt" "resume"

# 3) 세션 로그의 turn_context 대조. 파일은 정확히 하나여야 한다.
shopt -s nullglob
files=("$CODEX_DIR"/sessions/*/*/*/*"$thread".jsonl)
shopt -u nullglob
[ "${#files[@]}" -eq 1 ] || done_with 30 "session log for thread $thread: found ${#files[@]} files (expected 1)"

# sandbox_policy 는 객체({type}) 또는 문자열일 수 있다. 빠진 필드는 빈 칸으로 남겨 아래에서 실패시킨다.
# @tsv 가 아니라 join("\t") — @tsv 는 \ 를 \\ 로 이스케이프해 윈도우 cwd(C:\...)가 기대값과 어긋난다
# (2026-11-02 윈도우 첫 실행에서 값은 다 맞는데 10 으로 떨어졌다). 필드에 탭이 들어갈 일은 없다.
got=()
while IFS= read -r line; do
  got+=("$line")
done < <(jq -b -R -r 'fromjson? | select(type == "object" and .type == "turn_context") | .payload
    | [(.model // ""), (.effort // ""),
       ((if (.sandbox_policy | type) == "object" then .sandbox_policy.type else .sandbox_policy end) // "" | tostring),
       (.cwd // "")] | join("\t")' "${files[0]}" 2>/dev/null || true)

exp1="$(printf '%s\t%s\t%s\t%s' "$model_a" low read-only "$expect_cwd")"
exp2="$(printf '%s\t%s\t%s\t%s' "$model_b" medium read-only "$expect_cwd")"
for line in "${got[@]+"${got[@]}"}"; do
  echo "turn_context: $line"
done
echo "expect:       $exp1"
echo "expect:       $exp2"

[ "${#got[@]}" -eq 2 ] || done_with 30 "turn_context lines: ${#got[@]} (expected 2 - field names or log format changed?)"
for line in "${got[@]}"; do
  case "$line" in
    $'\t'* | *$'\t' | *$'\t\t'*) done_with 30 "empty field in turn_context (field names changed?): $line" ;;
  esac
done
[ "${got[0]}" = "$exp1" ] || done_with 10 "exec values not applied: got [${got[0]}] expected [$exp1]"
[ "${got[1]}" = "$exp2" ] || done_with 10 "resume values not applied: got [${got[1]}] expected [$exp2]"

# 통과 — 스탬프 2개. 버전 스탬프 형식은 불변(`codex --version` 한 줄).
printf '%s\n' "$ver_line" >"$CODEX_DIR/.standard-verified-version"
perl -MDigest::SHA -e 'print Digest::SHA->new(256)->addfile($ARGV[0])->hexdigest, "\n"' "${BASH_SOURCE[0]}" \
  >"$CODEX_DIR/.standard-verified-probe"
done_with 0 "$ver_line: exec and resume applied model/effort/sandbox/cwd as given"
