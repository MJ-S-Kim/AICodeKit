---
name: handling-codex-errors
description: Codex MCP 도구(mcp__codex-cli__codex / review / ping)를 호출하는 모든 작업에서 사용. 호출 실패 시 재시도 사다리, 에러 분류, 에스컬레이션, 알려진 이슈 플레이북의 단일 출처.
---

# Codex 호출 에러 처리 (단일 출처)

모든 codex MCP 호출은 간헐적으로 불안정하다. codex를 호출하는 에이전트/워크플로우는 **이 프로토콜을 모든 호출에 적용**한다 — 임기응변·조용한 생략 금지. (각 에이전트는 이 내용을 중복 기재하지 말고 이 스킬을 따른다 — 서브에이전트는 frontmatter `skills:`로 사전 로드하고(2026-08 실측 동작 확인), 컨텍스트에 없으면 이 파일을 직접 Read 해서 적용한다.)

**폴백은 호출자가 정한다.** 이 프로토콜은 "재시도→분류→복구→에스컬레이션"까지만 규정하고, UNAVAILABLE 이후 무엇을 할지(예: reviewer는 Claude 단독 리뷰, codex-collab은 머지 보류)는 각 에이전트의 책임이다.

## 보장 (이 스킬의 핵심 약속 — 어기지 말 것)
- **무한 재시도 금지.** 한 호출당 사다리는 최대 5회(즉시 1 + 백오프 3 + 복구 1)에서 반드시 멈춘다.
- **조용한 진행 금지.** 사다리를 소진하면 '잘 되는 척' 다음 작업으로 넘어가지 않는다. 즉시 멈추고 진단 블록을 리포트 최상단에 띄워 사용자에게 알린다.
- **무응답(행)도 실패로 취급.** 호출이 응답 없이 멈춘 듯하면 server_down으로 분류해 ping→에스컬레이트. 영원히 기다리지 않는다.
- **수치 상한.** 블로킹 MCP 호출은 에이전트가 스스로 끊지 못하므로 `~/.claude/settings.json` `env`의 `MCP_TOOL_TIMEOUT=900000`(15분)이 상한이다(기본 ≈28h). **이 값은 `settings.hooks.json` 스니펫을 병합한 기기에서만 걸린다** — 병합은 settings.json 보호 규칙 때문에 자동이 아니다. 안 걸린 기기는 사실상 상한이 없다. `check-standards`가 병합 여부를 본다. 타임아웃 에러 = `server_down`. 15분을 넘는 호출은 정상이 아니라 축소 재시도(effort↓·입력↓) 대상이다.

## 재시도 사다리
```
attempts = []
delay = 0                              # 먼저 즉시 재시도
for round in 1..4:                     # 즉시 + 3회 백오프
    if delay > 0: bash "sleep $delay"
    result = call codex tool with args
    attempts.append({round, delay, error, ts})
    if result.ok: 정상 진행            # 사다리 탈출

    cat = classify(result.error)
    if cat == "auth":     break        # 재시도 무의미
    if cat == "rate_limit" and delay == 0:
        delay = 30; continue           # 빠른 재시도 대신 한 번 길게
    if cat == "session_bug":
        args = drop_sessionId(args); delay = 2; continue

    delay = next in [2, 4, 8]          # 지수 백오프

# 사다리 소진 — 범주별 복구 1회
recovery = recovery_action_for(cat)
if recovery applicable: 적용 후 1회 재시도; ok면 정상 진행

# 최종 UNAVAILABLE
emit diagnosis_block(cat, attempts)
return UNAVAILABLE   # 호출자가 폴백 결정
```

## 에러 분류 (최근 에러 메시지를 위→아래 첫 일치로)
| 범주 | 감지(부분일치) | 복구 |
|---|---|---|
| `auth` | "not logged in", "token expired", "unauthorized", "401" | `codex login status`. 로그아웃이면 즉시 에스컬레이트: "터미널에서 `codex login` 후 재개." 재시도 없음. |
| `rate_limit` | "429", "rate limit", "quota", "too many requests" | 30s 후 1회 재시도. 계속 실패 시 "잠시 후 재개" 에스컬레이트. |
| `session_bug` | "session"/"sessionId" 포함, 또는 이전 sessionId 무시됨 | sessionId 제거 후 재시도. 이후 매 호출에 전체 컨텍스트 전달(#92). |
| `input_size` | "context length", "token limit", "too long", "payload too large" | 입력 축소: 요약 + 핵심 부분만. 1회 재시도. |
| `server_down` | 타임아웃, 무응답, `ECONNREFUSED`, `EPIPE`, `ENOTFOUND` | `mcp__codex-cli__ping`. 핑도 실패면 서버 다운 → "Claude Code 재시작/`claude mcp list` 확인" 에스컬레이트. |
| `malformed` | 응답 비어있음/엉뚱함/프롬프트 불일치 | 더 구체적으로 1회 재프롬프트. 그래도면 "결과 불충분"으로 표기(소프트 실패, 에스컬레이트 안 함). |
| `model_unsupported` | "not supported", "is not supported when using Codex", "model" + ("invalid_request"/"400") | **버전 핀 금지 · 항상 최신 — 모델 결정의 SSOT는 `~/.claude/hooks/codex-model.sh`다.** 첫 호출부터 `model="$(~/.claude/hooks/codex-model.sh)"`로 부른다(스크립트가 `~/.codex/config.toml` `[tui.model_availability_nux]`의 최고 버전을 출력; 목록이 없으면 빈 값=CLI default). 이 목록은 codex가 새 모델을 알릴 때 자동 갱신되므로 상위 모델이 뜨면 그 순간부터 자동 승계 — 손볼 것 없음. 그래도 거부되면 ① 스크립트 출력이 비어 있었을 때만 `model` 미지정으로 1회(값을 줬는데 거부됐으면 낭비 왕복이라 건너뛴다) ② 에스컬레이트("`codex update`/`codex doctor`로 CLI·auth 갱신" 안내). 특정 버전을 config·스킬에 영구 고정하지 말 것. |
| `transient` | 그 외(MCP `-32600`, `-32603` 등) | 사다리 재시도만. 보통 2~3회 내 해결. |

## 에스컬레이션 형식 (UNAVAILABLE 시 리포트 **최상단**)
```
## Codex 호출 불가 — 진단
- 범주: <auth|rate_limit|session_bug|input_size|server_down|malformed|model_unsupported|transient>
- 마지막 에러: <원문, -32600 같은 코드 포함>
- 시도: <각 round/delay/error/timestamp>
- 시도한 복구: <동작과 결과>
- 다음 단계: <사용자가 할 구체적 한 줄>
- 폴백: <호출자가 택한 폴백 — 예: Claude 단독 완료 / 머지 보류>
```

## 스키마 게이트 — codex-cli를 올린 직후 1회 (기기마다)

`mcp__codex-cli__codex`의 **인자 이름은 codex-cli 패키지가 정한다.** 모르는 키는 에러 없이 무시되므로, 스키마가 바뀌면 호출이 실패하지 않고 **조용히 기본값으로 돈다** — 리뷰가 겉보기엔 정상인데 의도한 effort로 안 돈다(실측 2026-09). 그래서 버전을 올린 기기는 표준을 쓰기 전에 이 게이트를 통과시킨다.

아래 프로브는 codex를 MCP 서버로 띄워 도구 정의를 받아 **표준이 쓰는 키가 다 있는지**만 본다. 상위 버전이 키를 **추가**하는 것은 정상이므로 완전일치가 아니라 **부분집합**으로 검사한다 — 그래야 "버전 핀 금지·항상 최신"과 충돌하지 않는다. 통과하면 조용히 끝나고, 실패하면 비-0으로 죽는다(fail-closed).

```sh
printf '%s\n' \
 '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"probe","version":"0"}}}' \
 '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
 '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
 | codex mcp-server 2>/dev/null \
 | python3 -c '
import sys, json
NEED = {"prompt", "model", "cwd", "sandbox", "config"}
for line in sys.stdin:
    try: d = json.loads(line)
    except ValueError: continue
    for t in (d.get("result") or {}).get("tools") or []:
        if t["name"] != "codex": continue
        s = t.get("inputSchema") or {}
        props = s.get("properties") or {}
        missing = sorted(NEED - set(props))
        # a new *required* arg would break every existing call, so catch it too
        newreq = sorted(set(s.get("required") or []) - {"prompt"})
        cfg = (props.get("config") or {}).get("type")
        problems = []
        if missing: problems.append("missing keys: %s" % missing)
        if newreq:  problems.append("new required args: %s" % newreq)
        if cfg != "object": problems.append("config is not an object: %r" % cfg)
        if problems:
            print("SCHEMA GATE FAIL:", " / ".join(problems)); sys.exit(1)
        print("SCHEMA GATE OK"); sys.exit(0)
sys.exit("SCHEMA GATE FAIL: no codex tool definition (server not running, or version problem)")
'
```

메시지를 ASCII로만 쓴 이유가 있다 — 윈도우 콘솔은 기본이 cp949라 한글·em dash를 찍으면 `UnicodeEncodeError`가 나고, 실패 사유 대신 트레이스백이 뜬다(실측 2026-09). 종료 코드는 그래도 비-0이라 게이트는 닫히지만, 사람이 이유를 못 읽는다.

- **OK면** 그대로 쓴다.
- **FAIL이면 표준을 쓰기 전에 멈춘다.** `reviewing-with-codex`의 틀 A/B를 새 스키마에 맞게 고치고, 그 수정을 `mirror push`한 뒤 배포한다. **에이전트가 즉흥으로 키를 바꿔 부르지 않는다** — 그게 2026-09 사고의 원인이다.

## 알려진 codex-mcp-server 이슈 (발견 시 한 줄씩 추가)
- **#161 — `-32600`**: `transient`로 분류, 사다리 재시도로 보통 해결. 만성화 시 codex-mcp-server 버전 고정 권장.
- **#92 — `sessionId` 무시**: `session_bug`로 분류. 세션 연속성에 의존하지 말고 매 호출 전체 컨텍스트 전달. 첫 관찰 후 args에서 sessionId 제거.
- **#62 — codex 도구가 다른 MCP 서버를 못 봄**: codex가 다른 MCP를 호출하는 워크플로우에서만 문제. 보통 무관.
- **모델 미지원 (ChatGPT 계정, 2026-06-04 관찰 · 2026-07-14 갱신)**: `400 invalid_request "The '<model>' model is not supported when using Codex with a ChatGPT account"`. CLI default 가 `gpt-5.3-codex` 로 갱신됐는데 이 ChatGPT 플랜은 미지원(5.1-codex/5-codex/4o 도 거부). `model_unsupported` 로 분류·복구. **버전 핀 대신** `codex-model.sh`(nux 최고버전, 2026-08-27부터 첫 호출에 사용). 2026-07-14 기준 이 계정 가용: `gpt-5.5`, `gpt-5.6-sol`(최신). 새 모델이 nux에 뜨면 자동 승계.
- **윈도우 — 샌드박스가 셸 실행을 통째로 차단 (2026-09-01 실측)**: restricted-token 샌드박스가 자식 프로세스 생성을 거부한다 (`CreateProcess ... Rejected("... blocked by policy")`). `read-only`에서도 **파일 읽기가 안 된다** — `disk-full-read-access`를 줘도 같고, `workspace-write`는 윈도우에서 `read-only`로 강등된다. 맥은 정상이라 플랫폼 한정. `transient` 아님 — 재시도해도 안 낫는다.
  - **해결 — 윈도우 필수 · 맥 불필요**(맥은 샌드박스가 정상이라 이 증상이 없다. 머신 축이므로 Vault가 나르지 않는다 — 해당 기기에서 손으로 넣는다): `~/.codex/config.toml`에 `approval_policy = "on-request"` + `approvals_reviewer = "auto_review"`. 샌드박스가 막으면 승인 요청으로 올라가고 그것을 **사람 대신 모델이 심사**한다 — 팝업이 없어 무인 실행에서 승인 대기 타임아웃(`server_down`)이 나지 않고, `danger-full-access`처럼 심사를 통째로 없애지도 않는다. CLI `--approve-for-me`와 같은 조합이지만 그 플래그는 `codex exec` 전용이라 **MCP 서버 경로에는 config로 박아야** 걸린다(MCP 실측: 팝업 없이 파일 읽기 성공, 19초).
  - **`approval_policy = "never"`로 도망가지 말 것**: 팝업은 사라지지만 Codex가 눈이 멀어 `reviewing-with-codex`의 프롬프트 다이어트(Codex가 `cwd`에서 직접 읽는다) 전제가 깨진다. 그 상태로 리뷰해야 하면 소형 산출물은 본문 인라인, 대형은 Claude가 발췌 요약해 넘긴다.
- **(빈칸 — 발견 시 추가)**: 패턴, 범주, 우회법.
