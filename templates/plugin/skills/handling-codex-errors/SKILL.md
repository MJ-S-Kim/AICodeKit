---
name: handling-codex-errors
description: Codex를 호출(Bash `codex exec` — 표준 틀은 reviewing-with-codex)하는 모든 작업에서 사용. 호출 실패 시 재시도 사다리, 에러 분류, 에스컬레이션, 알려진 이슈 플레이북의 단일 출처.
---

# Codex 호출 에러 처리 (단일 출처)

모든 Codex 호출(`codex exec`)은 실패·지연할 수 있다. codex를 호출하는 에이전트/워크플로우는 **이 프로토콜을 모든 호출에 적용**한다 — 임기응변·조용한 생략 금지. (각 에이전트는 이 내용을 중복 기재하지 말고 이 스킬을 따른다 — 서브에이전트는 frontmatter `skills:`로 사전 로드하고, 컨텍스트에 없으면 이 파일을 직접 Read 해서 적용한다.)

**폴백은 호출자가 정한다.** 이 프로토콜은 "재시도→분류→복구→에스컬레이션"까지만 규정하고, UNAVAILABLE 이후 무엇을 할지(예: reviewer는 Claude 단독 리뷰, codex-collab은 머지 보류)는 각 에이전트의 책임이다.

## 보장 (이 스킬의 핵심 약속 — 어기지 말 것)
- **무한 재시도 금지.** 한 호출당 사다리는 최대 5회(즉시 1 + 백오프 3 + 복구 1)에서 반드시 멈춘다.
- **조용한 진행 금지.** 사다리를 소진하면 '잘 되는 척' 다음 작업으로 넘어가지 않는다. 즉시 멈추고 진단 블록을 리포트 최상단에 띄워 사용자에게 알린다.
- **무응답(행)도 실패로 취급.** 영원히 기다리지 않는다 — 마감 래퍼가 끊는다.
- **수치 상한 580초.** 표준 틀은 `~/.claude/hooks/codex-run.sh 580 --run … codex exec …`로 감싸 마감 초과 시 **프로세스 그룹째 종료**하고 124를 낸다. Bash 도구의 `timeout`만으론 안 된다 — 초과 시 프로세스를 죽이지 않고 백그라운드로 옮긴다. Bash `timeout: 600000`은 래퍼보다 길게. 124 = `server_down`. 마감을 넘는 호출은 정상이 아니라 축소 재시도(effort↓·입력↓) 대상이다. Bash 도구가 "moved to the background"를 보고했다면 틀을 어긴 것이고 프로세스가 살아 있을 수 있다 — 결과를 쓰지 말고 멈춘다.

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
    if cat == "permission_denied":     # 실행 전 거부 — 사다리·복구 모두 밖
        emit diagnosis_block(cat, attempts)
        return MISCONFIGURED           # 고쳐 재시도하면 보호 장치 우회로 읽힌다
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
| `permission_denied` | Codex 호출 **자체가 실행 전에** 거부됨 — 명령이 돌지 않아 `rc`·`OUT=` 출력이 없고, 도구 결과가 거부 사유를 준다(auto 모드 분류기·플러그인 훅·권한 규칙. 예: `Permission … denied by …`) | **재시도 없음 · 사다리 밖.** 명령을 바꿔(프롬프트를 파일로, 샌드박스 낮춤 등) 다시 내면 보호 장치 우회로 읽힌다. 즉시 `MISCONFIGURED`로 멈추고 거부 사유를 진단 블록에 옮긴다(이메일·경로 속 사용자명 같은 개인정보는 가린다). 먼저 호출이 `reviewing-with-codex`의 단일 명령 틀이었는지(허용 규칙이 맞는 모양인지)·프롬프트 위생을 지켰는지 적는다 — 사용자가 고친 뒤 재개. |
| `auth` | "not logged in", "token expired", "unauthorized", "401" | `codex login status`. 로그아웃이면 즉시 에스컬레이트: "터미널에서 `codex login` 후 재개." 재시도 없음. |
| `rate_limit` | "429", "rate limit", "quota", "too many requests", "usage limit" | 30s 후 1회 재시도. 계속 실패 시 "잠시 후 재개" 에스컬레이트. |
| `input_size` | "context length", "token limit", "too long", "payload too large" | 입력 축소: 요약 + 핵심 부분만. 1회 재시도. |
| `server_down` | `rc=124`(마감 초과) · `rc=127`/"command not found"(CLI 없음) · `ECONNREFUSED`/`ENOTFOUND`/network 문구 | ① **먼저 축소 재시도 1회** — effort↓·입력↓(124는 대개 서버가 아니라 이 호출이 무거운 것). ② 127/CLI 없음이면 `codex --version`·PATH 확인 후 에스컬레이트(설치·게이트 문제 — 아래 "CLI 게이트"). ③ 축소 호출도 **5회 상한에 포함**. |
| `model_unsupported` | "not supported", "is not supported when using Codex", "model" + ("invalid_request"/"400") | **모델도 CLI도 최신을 따른다** — CLI가 오래되면 서버가 새 모델을 안 내려준다(`client_version` 필터). 모델 결정의 SSOT는 `~/.claude/hooks/codex-model.sh`(1순위 `~/.codex/models_cache.json`의 프런티어 모델 — 리뷰엔 능력 최상위, 사용자 결정 · 못 쓰면 `config.toml` 폴백, stderr 1줄). 거부되면 ① 스크립트 출력이 비어 있었을 때만 `-m` 없이 1회 ② 수동 지정이 필요하면 오케스트레이터가 모델을 넘긴다 ③ 캐시의 `client_version`이 설치 CLI보다 낮거나 CLI가 오래됐으면 **업그레이드 + CLI 게이트**(아래), 아니면 에스컬레이트("`codex login status` 점검"). 원하는 모델이 안 잡히면 아래 "새 모델 등록". **모델 이름**을 config·스킬에 영구 고정하지 말 것. |
| `transient` | 위에 안 걸린 0이 아닌 `rc` | 사다리 재시도만. 보통 2~3회 내 해결. |
| `malformed` (마지막) | 위 어디에도 안 걸렸는데 성공 계약 위반: `rc=0`이지만 최상위 `turn.completed`가 없거나 `turn.failed`/`error`가 있음(알려진 문구 없음) · 이번 시도의 `last.md`가 비었음 · 답이 엉뚱/프롬프트 불일치 | 더 구체적으로 1회 재프롬프트. 그래도면 "결과 불충분"으로 표기(소프트 실패, 에스컬레이트 안 함). **CLI를 올린 직후 반복되면** 이벤트 형식이 바뀐 것일 수 있다 — CLI 게이트 2층(행동 프로브)부터. |

## 에스컬레이션 형식 (UNAVAILABLE·MISCONFIGURED 시 리포트 **최상단**)
```
## Codex 호출 불가 — 진단
- 범주: <permission_denied|auth|rate_limit|input_size|server_down|malformed|model_unsupported|transient>
- 마지막 에러: <rc · stderr/error 이벤트 원문>
- 시도: <각 round/delay/error/timestamp>
- 시도한 복구: <동작과 결과>
- 다음 단계: <사용자가 할 구체적 한 줄>
- 폴백: <호출자가 택한 폴백 — 예: Claude 단독 완료 / 머지 보류>
```

## CLI 게이트 2층 · 새 모델 등록 · 알려진 이슈 — 필요할 때만 Read

평소 호출에는 필요 없다. 해당 상황에서만 이 스킬 폴더의 참조 파일을 Read한다.

- **CLI 게이트 2층** — `@openai/codex`를 올린 직후, 프로브(`codex-probe.sh`)가 0 이외로 끝났을 때, 또는 이벤트 형식·`-c` 키 의미 변화가 의심될 때: `${CLAUDE_PLUGIN_ROOT}/skills/handling-codex-errors/cli-gate.md`. 핵심: 모르는 `-c` 키는 에러 없이 무시돼 **기본값으로 돈다** — 프로브(`~/.claude/hooks/codex-probe.sh`)가 `10`이면 표준을 쓰기 전에 멈추고, **에이전트가 즉흥으로 키를 바꿔 부르지 않는다.**
- **새 모델 등록** — `codex-model.sh`가 원하는 모델을 안 내놓을 때(캐시 미반영·폴백 기기): `${CLAUDE_PLUGIN_ROOT}/skills/handling-codex-errors/model-registration.md`.
- **알려진 이슈** — 분류표로 안 풀리는 증상, 승인 정책·샌드박스 등 기기 설정 문제(예: 승격 거절·윈도우 셸 차단), **새 기기 설정 시**(`~/.codex/config.toml` 승인 키 두 개는 전 기기 필수): `${CLAUDE_PLUGIN_ROOT}/skills/handling-codex-errors/known-issues.md`. 새 이슈는 그 파일에 플랫폼 조건을 붙여 한 줄씩 추가한다.
