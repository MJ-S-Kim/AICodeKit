---
name: handling-codex-errors
description: Codex를 호출(Bash `codex exec` — 표준 틀은 reviewing-with-codex)하는 모든 작업에서 사용. 호출 실패 시 재시도 사다리, 에러 분류, 에스컬레이션, 알려진 이슈 플레이북의 단일 출처.
---

# Codex 호출 에러 처리 (단일 출처)

모든 Codex 호출(`codex exec`)은 실패·지연할 수 있다. codex를 호출하는 에이전트/워크플로우는 **이 프로토콜을 모든 호출에 적용**한다 — 임기응변·조용한 생략 금지. (각 에이전트는 이 내용을 중복 기재하지 말고 이 스킬을 따른다 — 서브에이전트는 frontmatter `skills:`로 사전 로드하고(2026-08 실측 동작 확인), 컨텍스트에 없으면 이 파일을 직접 Read 해서 적용한다.)

**폴백은 호출자가 정한다.** 이 프로토콜은 "재시도→분류→복구→에스컬레이션"까지만 규정하고, UNAVAILABLE 이후 무엇을 할지(예: reviewer는 Claude 단독 리뷰, codex-collab은 머지 보류)는 각 에이전트의 책임이다.

## 보장 (이 스킬의 핵심 약속 — 어기지 말 것)
- **무한 재시도 금지.** 한 호출당 사다리는 최대 5회(즉시 1 + 백오프 3 + 복구 1)에서 반드시 멈춘다.
- **조용한 진행 금지.** 사다리를 소진하면 '잘 되는 척' 다음 작업으로 넘어가지 않는다. 즉시 멈추고 진단 블록을 리포트 최상단에 띄워 사용자에게 알린다.
- **무응답(행)도 실패로 취급.** 영원히 기다리지 않는다 — 마감 래퍼가 끊는다.
- **수치 상한 580초.** 표준 틀은 `~/.claude/hooks/codex-run.sh 580 codex exec …`로 감싸 마감 초과 시 **프로세스 그룹째 종료**하고 124를 낸다. Bash 도구의 `timeout`만으론 안 된다 — 초과 시 프로세스를 죽이지 않고 백그라운드로 옮긴다(2026-10-14 실측). Bash `timeout: 600000`은 래퍼보다 길게. 124 = `server_down`. 마감을 넘는 호출은 정상이 아니라 축소 재시도(effort↓·입력↓) 대상이다. Bash 도구가 "moved to the background"를 보고했다면 틀을 어긴 것이고 프로세스가 살아 있을 수 있다 — 결과를 쓰지 말고 멈춘다.

## 재시도 사다리
```
attempts = []
delay = 0                              # 먼저 즉시 재시도
shrunk = False                         # 축소 재시도는 1회뿐 (사다리 5회 상한에 포함)
for round in 1..4:                     # 즉시 + 3회 백오프
    if delay > 0: bash "sleep $delay"
    result = call codex tool with args
    attempts.append({round, delay, error, ts})
    if result.ok: 정상 진행            # 사다리 탈출

    cat = classify(result.error)
    if cat == "auth":     break        # 재시도 무의미
    if cat == "rate_limit" and delay == 0:
        delay = 30; continue           # 빠른 재시도 대신 한 번 길게
    if cat == "server_down" and not shrunk:
        # 같은 인자로 다시 부르면 같은 벽을 친다. 타임아웃 1회 = 최대 580초라
        # 무변경 반복은 최악 40분을 태운다. 축소해서 딱 1회만 다시 본다.
        args = shrink(args)            # effort↓ (high→medium), 입력↓ (발췌·요약)
        shrunk = True; delay = 0; continue
    if cat == "server_down" and shrunk:
        break                          # 축소해도 실패 = 사다리 소진, 복구 단계로
    delay = next in [2, 4, 8]          # 지수 백오프

# 사다리 소진 — 범주별 복구 1회
recovery = recovery_action_for(cat)
if recovery applicable: 적용 후 1회 재시도; ok면 정상 진행

# 최종 UNAVAILABLE
emit diagnosis_block(cat, attempts)
return UNAVAILABLE   # 호출자가 폴백 결정
```

## 에러 분류 (위→아래 첫 일치)
신호는 **래퍼 종료코드 `rc`**와 틀이 남기는 두 파일 **`stderr.txt` · `events.jsonl`**이다. 문구 감지는 stderr, 최상위 `error` 이벤트의 `message`, `turn.failed`의 `error.message`를 본다. **원인이 분명한 범주를 먼저** 판정하고, 남은 성공 계약 위반은 마지막 `malformed`가 받는다 — 순서가 뒤집히면 모델 거부(rc≠0·빈 `last.md`)가 소프트 실패로 새서 "조용한 진행 금지"가 깨진다.
| 범주 | 감지 | 복구 |
|---|---|---|
| `auth` | "not logged in", "token expired", "unauthorized", "401" | `codex login status`. 로그아웃이면 즉시 에스컬레이트: "터미널에서 `codex login` 후 재개." 재시도 없음. |
| `rate_limit` | "429", "rate limit", "quota", "too many requests", "usage limit" | 30s 후 1회 재시도. 계속 실패 시 "잠시 후 재개" 에스컬레이트. |
| `input_size` | "context length", "token limit", "too long", "payload too large" | 입력 축소: 요약 + 핵심 부분만. 1회 재시도. |
| `server_down` | `rc=124`(마감 초과) · `rc=127`/"command not found"(CLI 없음) · `ECONNREFUSED`/`ENOTFOUND`/network 문구 | ① **먼저 축소 재시도 1회** — effort↓·입력↓(124는 대개 서버가 아니라 이 호출이 무거운 것). ② 127/CLI 없음이면 `codex --version`·PATH 확인 후 에스컬레이트(설치·게이트 문제 — 아래 "CLI 게이트"). ③ 축소 호출도 **5회 상한에 포함**. |
| `model_unsupported` | "not supported", "is not supported when using Codex", "model" + ("invalid_request"/"400") | **모델도 CLI도 최신을 따른다(2026-10-14~).** CLI 고정은 서버가 `client_version`으로 새 모델을 걸러 내게 만들었다(0.153.4엔 `gpt-6.1-sol` 등이 안 보였다). 모델 결정의 SSOT는 `~/.claude/hooks/codex-model.sh` — 1순위 출처는 codex가 스스로 갱신하는 **`~/.codex/models_cache.json`**: 노출 후보 중 설명에 "frontier"가 있는 모델(리뷰엔 능력 최상위 — 사용자 결정), 없으면 버전 최고→`priority`. 캐시를 못 쓰면 `config.toml` 폴백(stderr 1줄; 둘 다 없으면 빈 값=CLI default). 거부되면 ① 스크립트 출력이 비어 있었을 때만 `-m` 없이 1회 ② 수동 지정이 필요하면 오케스트레이터가 모델을 넘긴다 ③ 캐시의 `client_version`이 설치 CLI보다 낮거나 CLI가 오래됐으면 **업그레이드 + CLI 게이트**(아래), 아니면 에스컬레이트("`codex login status` 점검"). **모델 이름**을 config·스킬에 영구 고정하지 말 것. |
| `transient` | 위에 안 걸린 0이 아닌 `rc` | 사다리 재시도만. 보통 2~3회 내 해결. |
| `malformed` (마지막) | 위 어디에도 안 걸렸는데 성공 계약 위반: `rc=0`이지만 최상위 `turn.completed`가 없거나 `turn.failed`/`error`가 있음(알려진 문구 없음) · 이번 시도의 `last.md`가 비었음 · 답이 엉뚱/프롬프트 불일치 | 더 구체적으로 1회 재프롬프트. 그래도면 "결과 불충분"으로 표기(소프트 실패, 에스컬레이트 안 함). **CLI를 올린 직후 반복되면** 이벤트 형식이 바뀐 것일 수 있다 — CLI 게이트 2층(행동 프로브)부터. |

## 에스컬레이션 형식 (UNAVAILABLE 시 리포트 **최상단**)
```
## Codex 호출 불가 — 진단
- 범주: <auth|rate_limit|input_size|server_down|malformed|model_unsupported|transient>
- 마지막 에러: <rc · stderr/error 이벤트 원문>
- 시도: <각 round/delay/error/timestamp>
- 시도한 복구: <동작과 결과>
- 다음 단계: <사용자가 할 구체적 한 줄>
- 폴백: <호출자가 택한 폴백 — 예: Claude 단독 완료 / 머지 보류>
```

## CLI 게이트 2층 — 플래그(자동) · 행동 프로브(수동)

CLI를 최신으로 따라가므로(2026-10-14~) **업그레이드가 표준을 조용히 깨는 경로**를 막는 게 이 절의 일이다. 모르는 `-c` 키는 에러 없이 무시돼 **기본값으로 돈다**(2026-09 MCP `config.reasoningEffort` 사고와 같은 성질) — 플래그가 그대로여도 키 이름·의미가 바뀌면 리뷰가 겉보기엔 정상인데 의도한 effort·샌드박스로 안 돈다.

**1층 · 플래그 게이트 (자동, 코드)** — `codex`가 있고 `codex exec --help`·`codex exec resume --help`에 표준이 쓰는 플래그 부분집합이 있는지(`lib/codex-gate.sh`). `bin/deploy --global` preflight(탈출구 `SKIP_CODEX_GATE=1`)와 `bin/check-standards`(탈출구 불인정)가 부른다 — **`Obsidian_setting` 저장소 코드가 그 기기에 `git pull`된 뒤부터 활성.** 부분집합이라 상위 버전이 플래그를 **추가**하는 건 통과한다.

**2층 · 행동 프로브 (수동 — `@openai/codex`를 올린 직후 1회, 기기마다)** — **실제 기본값과 다른** 값을 exec·resume에 각각 주고, 세션 로그의 `turn_context`에 실제로 적용됐는지 본다. 기본값과 같은 값을 주면 플래그가 무시돼도 통과하므로 — 모델 A·B는 서로 다르고 기본 모델과도 다르게(목록 **끝**의 두 개 — CLI 내장 기본값은 설정에 안 보여 목록 앞쪽 최신 모델일 수 있다: 2026-10-19 0.163.0 첫 프로브에서 A가 기본값 `gpt-6-astra`와 같아 exec `-m` 확인이 변별력을 잃었다), 샌드박스는 둘 다 `read-only` — exec·resume 모두 기본값이 `workspace-write`다(2026-10-14 실측, 신뢰된 저장소 기준). 유일한 안전한 비기본값이라 둘 다 같은 값이 되는데, 언젠가 resume이 설정을 **잇게** 바뀌면 resume 샌드박스 확인은 변별력을 잃는다 — 그때도 resume `-m`(B≠A) 확인은 유효하다, `-C`는 부모 cwd와 다른 디렉터리로. 통과하면 그 버전을 스탬프로 남긴다 — `codex-model.sh`가 스탬프와 `codex --version`이 다르면 stderr 경고를 내고, 그 경고는 리뷰 리포트로 옮겨진다(차단 아님).
```sh
D=$(cd "$(mktemp -d)" && pwd -P) && git -C "$D" init -q && cd "$(mktemp -d)" && \
DEF=$(awk -F'"' '/^\[/{exit} /^[[:space:]]*model[[:space:]]*=/{print $2}' ~/.codex/config.toml) && \
L=$(jq -r --arg d "$DEF" '[.models[]|select(.visibility=="list" and .slug!=$d).slug]|.[-2:]|join(" ")' ~/.codex/models_cache.json) && \
A=${L%% *} && B=${L##* } && [ "$A" != "$B" ] && \
printf 'Reply with exactly: OK\n' | ~/.claude/hooks/codex-run.sh 120 codex exec -m "$A" -c model_reasoning_effort='"low"' -s read-only -C "$D" --json - > e1.jsonl && \
T=$(jq -r 'select(.type=="thread.started").thread_id' e1.jsonl) && cd "$D" && \
printf 'Reply with exactly: OK\n' | ~/.claude/hooks/codex-run.sh 120 codex exec resume "$T" -m "$B" -c model_reasoning_effort='"medium"' -c sandbox_mode='"read-only"' --json - > "$OLDPWD/e2.jsonl" && cd "$OLDPWD" && \
jq -r 'select(.type=="turn.completed").type' e1.jsonl e2.jsonl && \
F=$(ls ~/.codex/sessions/*/*/*/*"$T".jsonl) && \
jq -r 'select(.type=="turn_context")|.payload|[.model,.effort,(.sandbox_policy.type//.sandbox_policy),.cwd]|@tsv' "$F" && \
echo "EXPECT: $A low read-only $D / $B medium read-only $D"
```
- `turn.completed`가 두 번 나오고 두 줄이 EXPECT와 같으면 `codex --version > ~/.codex/.standard-verified-version`. 다르면 **표준을 쓰기 전에 멈추고** `reviewing-with-codex`의 틀을 새 동작에 맞게 고친 뒤 `mirror push`·배포한다. **에이전트가 즉흥으로 키를 바꿔 부르지 않는다.**
- 프로브가 쓰는 `turn_context` 필드명(`model`·`effort`·`sandbox_policy`·`cwd`)도 바뀔 수 있다 — 출력이 비면 필드명부터 본다.
- 메시지를 ASCII로 쓴 이유: 윈도우 콘솔(cp949)에서 한글 출력이 깨져 사유를 못 읽는다(2026-09 실측).

## 새 모델 등록 — 캐시에 안 보일 때 · 폴백 기기만

**보통은 할 일이 없다.** `codex-model.sh`는 `~/.codex/models_cache.json`을 1순위로 읽고, 그 파일은 codex가 호출 중에 스스로 갱신한다(MCP 2026-10-09 · `codex exec` 2026-10-14 맥미니 실측 — 일정 간격이 지난 뒤의 호출에서 갱신). **CLI가 오래되면 서버가 새 모델을 아예 안 내려준다**(`client_version` 필터) — 캐시에 새 모델이 없으면 CLI 버전부터 본다. 새 모델은 **캐시에 반영된 뒤 다음 헬퍼 실행부터** 잡힌다 — 갱신 간격 안에선 여러 호출이 지나도 그대로이고, 호출자는 한 리뷰 동안 처음 고른 값을 재사용한다.

**`deploy --global`이 먼저다.** `codex-model.sh` 자체가 Vault 표준이라, 옛 스크립트가 깔린 기기에서는 캐시가 맞아도 옛 값이 나온다.

1. **헬퍼 실행**: `~/.claude/hooks/codex-model.sh` — 원하는 모델이 나오면 **끝이다.** stderr에 `config.toml 폴백`이 찍혔으면 괄호 안 이유로 가른다:
   - `파일 없음`·`jq 없음`·`jq 실패` → 그 기기는 캐시를 못 쓴다. 아래 "폴백 기기" 절.
   - `버전 숫자 있는 list 후보 0개` → 캐시는 읽혔다. list가 비었거나 모델 이름이 버전 규칙에 안 맞는 것이니 2번의 캐시 진단으로 간다. config 손 등록으로 메우지 않는다.
2. 안 나오면 캐시에 그 모델이 있는지 본다: `jq -r '.fetched_at, (.models[] | [.slug, .visibility, .priority] | @tsv)' ~/.codex/models_cache.json`
   - **없다** → 아직 갱신 전이다. 캐시의 `client_version`이 설치 CLI와 같은지 먼저 본다(낮으면 갱신 전, CLI가 오래됐으면 업그레이드). `codex exec --model <이름> "Reply with exactly: OK"`로 갱신을 유도한다. `400 … not supported`면 그 계정이 못 쓰는 모델이다 — 멈춘다. 성공했으면 **시간을 두고**(갱신 간격) Codex를 다시 호출한 뒤 `fetched_at`·후보·헬퍼 출력을 재확인한다 — 기다리기만 하거나 헬퍼만 다시 돌려서는 갱신되지 않는다. 그래도 없으면 오케스트레이터가 모델을 넘겨 쓰고, 캐시가 왜 안 따라오는지는 따로 진단한다.
   - **있는데 `visibility`가 `hide`** → 의도된 배제다(고속·퇴역·내부용). 꼭 써야 하면 오케스트레이터가 모델을 넘긴다.
   - **있고 `list`인데 안 뽑혔다** → 선택 순위에서 졌다: 버전이 낮거나, 같은 버전에서 `priority`·이름 비교로 밀렸거나, 이름에 버전 숫자가 없다. 앞의 둘은 경고 없이 일어날 수 있다(프런티어 경로가 아니면 경고는 "버전 1위 ≠ priority 1위"와 "버전 숫자 없음"뿐). 규칙 문제면 스크립트를 고친다 — 기기에서 손으로 메우지 않는다.

### 폴백 기기 (캐시 파일 없음·`jq` 없음·`jq` 실패)

예전 레시피 그대로다 — 후보 풀이 **기기 축**(`~/.codex/config.toml`)이라 Vault가 나르지 않고, 안 돌리면 옛 모델로 **조용히** 돈다.

1. `codex exec --model <이름> "Reply with exactly: OK"` — **성공 여부를 본다.** `400 … not supported`면 계정 가용성 문제다. 멈춘다.
2. 헬퍼 실행 — `<이름>`이 나오면 끝. **stderr에 `config.toml 폴백`이 더는 안 찍히면** 그새 캐시 경로로 돌아온 것이니 이 절을 그만두고 위 본 절 2번(캐시 진단)으로 간다 — 그 상태에서 config를 고쳐도 결과에 영향이 없다.
3. 여전히 폴백인데 안 나오면(1번은 성공) `~/.codex/config.toml`의 최상위 `model` 키를 손본다(백업 먼저: `cp ~/.codex/config.toml ~/.codex/config.toml.bak`).
   - **키가 이미 있으면 값을 바꾼다** — 새로 추가하면 TOML 중복 키가 된다.
   - 없으면 **파일 맨 앞**(첫 `[section]` 앞)에 `model = "<이름>"`. 뒤에 붙이면 `[projects."…"]` 섹션 안 키가 되어 최상위로 안 잡힌다.
   - 고쳤으면 헬퍼 실행으로 다시 확인해 닫는다.

"`codex exec` 성공이 nux에 기록을 남긴다"는 규칙은 기기를 가렸다(맥미니 남김 · 맥북 안 남김 · 윈도우는 nux 섹션 자체가 없음 — 2026-09). 그래서 `codex exec`의 성공은 등록의 증거가 아니고 헬퍼 실행 확인을 건너뛰지 않는다.

헬퍼 실행은 겸사겸사 그 기기의 `awk`로 `codex-model.sh`를 실제 돌려 보는 것이기도 하다(버전 비교가 `awk`다). 빈 출력이나 엉뚱한 값이면 그때 `awk`를 의심한다.

## 알려진 이슈 (발견 시 한 줄씩 추가)

- **[역사] MCP 경로 폐기 (2026-10-14)**: `@openai/codex` 0.154.0이 `codex mcp-server`를 대체 안내 없이 제거(PR #42993). 그 전까지의 MCP 플레이북(서드파티 래퍼 #161·#92·#62, 등록 게이트, `CONNECTION_CLOSED`→`stdin is not a terminal` 오인 증상, 0.153.4 고정)은 `codex exec` 전환으로 무효 — 옛 기기에서 MCP가 아직 돌면 그 기기의 수신 대기 줄을 먼저 처리한다.
- **[공식 `@openai/codex`] CLI 고정이 최신 모델을 가린다 (2026-10-12 실측)**: 서버가 `models_cache`를 `client_version`으로 거른다 — 0.153.4엔 `gpt-6.1-sol`·`gpt-6-sol`·`gpt-6-luna`가 없고 0.162.1엔 있다. 증상은 실패가 아니라 **조용히 옛 모델**. CLI를 최신으로 두고 CLI 게이트로 지킨다.
- **[공식 `@openai/codex`] 모델 미지원 (ChatGPT 계정, 2026-06-04 관찰 · 2026-07-14 · 2026-09-22 · 2026-10-09 갱신)**: `400 invalid_request "The '<model>' model is not supported when using Codex with a ChatGPT account"`. CLI default 가 `gpt-5.3-codex` 로 갱신됐는데 이 ChatGPT 플랜은 미지원(5.1-codex/5-codex/4o 도 거부). `model_unsupported` 로 분류·복구. **버전 핀 대신** `codex-model.sh`(후보 풀 최고버전, 2026-08-27부터 첫 호출에 사용). 2026-10-12 기준(0.162.1) 이 계정 노출 모델: `gpt-6.1-sol`(p1, "Latest workhorse") · `gpt-6-astra`("Frontier" — 리뷰 선택) · `gpt-6-sol` · `gpt-6-luna` · `gpt-5.6-sol`/`terra`/`luna` (숨김: `gpt-reserve`·`gpt-5.5`·`codex-auto-review`). 새 모델은 캐시에 `list`로 들어와 선택 규칙(프런티어 우선)을 만족하면 자동 승계된다(그 밖의 경우와 폴백 기기는 위 "새 모델 등록").
- **[공식 `@openai/codex`] 윈도우 — 샌드박스가 셸 실행을 통째로 차단 (2026-09-01 실측)**: restricted-token 샌드박스가 자식 프로세스 생성을 거부한다 (`CreateProcess ... Rejected("... blocked by policy")`). `read-only`에서도 **파일 읽기가 안 된다** — `disk-full-read-access`를 줘도 같고, `workspace-write`는 윈도우에서 `read-only`로 강등된다. 맥은 정상이라 플랫폼 한정. `transient` 아님 — 재시도해도 안 낫는다.
  - **해결 — 전 기기 필수**(윈도우는 이 증상 때문에, 그 밖의 기기는 테스트·작업공간 밖 캐시 쓰기 승격 때문에(2026-10-12 전엔 `codex-collab`의 `codex:` 커밋도 원인이었다) — 바로 아래 항목, 맥미니 실측·맥북 미실측. 머신 축이므로 Vault가 나르지 않는다 — 해당 기기에서 손으로 넣는다): `~/.codex/config.toml`에 `approval_policy = "on-request"` + `approvals_reviewer = "auto_review"`. 샌드박스가 막으면 승인 요청으로 올라가고 그것을 **사람 대신 모델이 심사**한다 — 팝업이 없어 무인 실행에서 승인 대기 타임아웃(`server_down`)이 나지 않는다. **샌드박스 범위는 그대로 두고 승격 심사만 모델에 맡기는 것**이다(sandbox와 승인 정책은 별개 층). **대가**: 승인된 승격 명령은 샌드박스 밖에서 돈다 — push 금지 같은 규칙은 프롬프트 지시로 지켜질 뿐 이 설정이 기술적으로 막지 않는다. `codex exec`도 이 config를 따른다(2026-10-14 실측: 승격 → `auto_review` 승인 → 커밋 성공 22초). **승인 키가 없으면 `codex exec`는 `approval_policy=never`로 승격을 즉시 거절**한다(14초, 대기 없음) — MCP 시절의 13분 승인 대기는 없지만 그 작업은 실패한다.
  - **`approval_policy = "never"`로 도망가지 말 것**: 팝업은 사라지지만 Codex가 눈이 멀어 `reviewing-with-codex`의 프롬프트 다이어트(Codex가 `cwd`에서 직접 읽는다) 전제가 깨진다. 그 상태로 리뷰해야 하면 소형 산출물은 본문 인라인, 대형은 Claude가 발췌 요약해 넘긴다.
- **[공식 `@openai/codex`] 샌드박스가 정상인 기기 — `workspace-write`의 `.git`·작업공간 밖 쓰기가 승격 팝업으로 온다 (2026-09-29 맥미니 실측)**: (MCP 시절엔 `MCP server "codex-cli" requests your input` 팝업으로 왔다 — `codex exec`에선 승인 키가 없으면 즉시 거절, 있으면 `auto_review` 심사.) `workspace-write`도 **`.git`은 읽기 전용**이고(`.git/index.lock` 차단) 작업공간 밖 캐시(예: `uv` 캐시)도 막히므로, Codex의 `git` 쓰기나 테스트 실행이 `require_escalated`로 올라간다. **2026-10-12부터 `codex-collab`은 Codex에게 커밋을 시키지 않는다**(커밋은 Claude — 승격 대기가 30일간 ≈45분, 900초 타임아웃 3회 전부 `git add`/`commit` 승인 대기였다). 그래서 남은 주원인은 테스트·작업공간 밖 캐시다(`uv` 캐시 승인 606초 실측) — 승인 키는 여전히 필요하다. MCP 시절엔 승인 키가 없을 때 세션 로그상 정책이 `on-request`였고(맥미니) 그게 **사람에게** 물었다(`codex exec`는 위처럼 즉시 거절)(Codex 로그 `~/.codex/sessions/<날짜>/*.jsonl`에서 `require_escalated`·`justification`으로 확인). Claude 쪽 도구 권한(`settings.json`의 Bash 허용)과는 **별개 층**이다.
  - 해결은 위와 같다 — `approvals_reviewer = "auto_review"`. 맥미니에서 **MCP 서버 재시작 없이** 다음 호출에 적용된 사례 1회 관측(스크래치 저장소에서 `.git` 쓰기 승격이 `auto_review`로 심사돼 커밋 성공, 팝업 없음). 확인은 "창이 안 뜬다"로 하지 않는다 — 승격이 안 생긴 라운드도 창이 안 뜬다. **실제 승격 요청 → `auto_review` 심사 → 작업 성공**을 로그로 본다.
- **(빈칸 — 발견 시 추가)**: 패턴, 범주, 우회법.
