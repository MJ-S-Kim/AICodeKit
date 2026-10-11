---
name: handling-codex-errors
description: Codex MCP 도구(mcp__codex-cli__codex)를 호출하는 모든 작업에서 사용. 호출 실패 시 재시도 사다리, 에러 분류, 에스컬레이션, 알려진 이슈 플레이북의 단일 출처.
---

# Codex 호출 에러 처리 (단일 출처)

모든 codex MCP 호출은 간헐적으로 불안정하다. codex를 호출하는 에이전트/워크플로우는 **이 프로토콜을 모든 호출에 적용**한다 — 임기응변·조용한 생략 금지. (각 에이전트는 이 내용을 중복 기재하지 말고 이 스킬을 따른다 — 서브에이전트는 frontmatter `skills:`로 사전 로드하고(2026-08 실측 동작 확인), 컨텍스트에 없으면 이 파일을 직접 Read 해서 적용한다.)

**폴백은 호출자가 정한다.** 이 프로토콜은 "재시도→분류→복구→에스컬레이션"까지만 규정하고, UNAVAILABLE 이후 무엇을 할지(예: reviewer는 Claude 단독 리뷰, codex-collab은 머지 보류)는 각 에이전트의 책임이다.

## 보장 (이 스킬의 핵심 약속 — 어기지 말 것)
- **무한 재시도 금지.** 한 호출당 사다리는 최대 5회(즉시 1 + 백오프 3 + 복구 1)에서 반드시 멈춘다.
- **조용한 진행 금지.** 사다리를 소진하면 '잘 되는 척' 다음 작업으로 넘어가지 않는다. 즉시 멈추고 진단 블록을 리포트 최상단에 띄워 사용자에게 알린다.
- **무응답(행)도 실패로 취급.** 호출이 응답 없이 멈춘 듯하면 server_down으로 분류해 등록 확인→에스컬레이트. 영원히 기다리지 않는다.
- **수치 상한.** 블로킹 MCP 호출은 에이전트가 스스로 끊지 못하므로 `~/.claude/settings.json` `env`의 `MCP_TOOL_TIMEOUT=900000`(15분)이 상한이다(기본 ≈28h). **이 값은 `settings.hooks.json` 스니펫을 병합한 기기에서만 걸린다** — 병합은 settings.json 보호 규칙 때문에 자동이 아니다. 안 걸린 기기는 사실상 상한이 없다. `check-standards`가 병합 여부를 본다. 타임아웃 에러 = `server_down`. 15분을 넘는 호출은 정상이 아니라 축소 재시도(effort↓·입력↓) 대상이다.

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
        # 같은 인자로 다시 부르면 같은 벽을 친다. 타임아웃 1회 = 최대 15분이라
        # 무변경 반복은 최악 60분을 태운다. 축소해서 딱 1회만 다시 본다.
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

## 에러 분류 (최근 에러 메시지를 위→아래 첫 일치로)
| 범주 | 감지(부분일치) | 복구 |
|---|---|---|
| `auth` | "not logged in", "token expired", "unauthorized", "401" | `codex login status`. 로그아웃이면 즉시 에스컬레이트: "터미널에서 `codex login` 후 재개." 재시도 없음. |
| `rate_limit` | "429", "rate limit", "quota", "too many requests" | 30s 후 1회 재시도. 계속 실패 시 "잠시 후 재개" 에스컬레이트. |
| `input_size` | "context length", "token limit", "too long", "payload too large" | 입력 축소: 요약 + 핵심 부분만. 1회 재시도. |
| `server_down` | 타임아웃, 무응답, `ECONNREFUSED`, `EPIPE`, `ENOTFOUND` | ① **먼저 축소 재시도 1회** — effort↓·입력↓. 타임아웃은 대개 서버가 아니라 이 호출이 무거운 것이고, 그게 `보장`의 "15분 초과 = 축소 대상"이다. ② 축소해도 실패하거나 `EPIPE`류 전송 장애면 **`claude mcp get codex-cli`**(셸). 이건 **진단일 뿐 복구가 아니다** — "새 프로세스를 띄울 수 있는가"이지 현재 세션 채널의 핑이 아니고, 같은 채널을 확인할 방법은 없다. **Connected를 "세션 채널만 stale"의 확정 근거로 쓰지 않는다**(정황일 뿐). Connected → "Claude Code 재시작" 안내를 담아 에스컬레이트 / 실패 → 등록·기동 장애로 에스컬레이트. **그중 `codex-cli`가 `CONNECTION_CLOSED`면 CLI 버전을 먼저 본다** — `codex --help | grep mcp-server`가 비면 그 버전엔 서브커맨드가 없는 것이다(0.155.1 실측). 증상이 헷갈린다: 인식 못 한 `mcp-server`를 **프롬프트로 삼아 TUI를 띄우려다** `Error: stdin is not a terminal`로 죽어 서버 크래시처럼 보인다. 복구는 `npm i -g @openai/codex@0.153.4`(호환 상한 — `Obsidian_setting/CLAUDE.md` 기기 표). ③ 축소 호출도 **5회 상한에 포함**한다. (`claude mcp list`는 전 서버 헬스체크라 느리다. `codex mcp`는 Codex 자신의 MCP 클라이언트 관리라 무관 — 혼동 주의.) |
| `malformed` | 응답 비어있음/엉뚱함/프롬프트 불일치 | 더 구체적으로 1회 재프롬프트. 그래도면 "결과 불충분"으로 표기(소프트 실패, 에스컬레이트 안 함). |
| `model_unsupported` | "not supported", "is not supported when using Codex", "model" + ("invalid_request"/"400") | **모델은 항상 최신 · CLI는 호환 상한 고정 — 둘을 섞지 않는다.** 모델 결정의 SSOT는 `~/.claude/hooks/codex-model.sh`다. 첫 호출부터 `model="$(~/.claude/hooks/codex-model.sh)"`로 부른다. 1순위 출처는 codex가 스스로 갱신하는 **`~/.codex/models_cache.json`**(노출 모델 중 버전 최고 → 같은 버전이면 `priority` 작은 쪽)이고, 그걸 못 쓰면 `~/.codex/config.toml`(nux 항목 ∪ 최상위 `model` 키)로 폴백한다(stderr에 이유 1줄; 둘 다 없으면 빈 값=CLI default). 캐시 경로에선 손 등록이 필요 없다 — 캐시에 새 모델이 안 보일 때와 폴백 기기만 아래 "새 모델 등록". 그래도 거부되면 ① 스크립트 출력이 비어 있었을 때만 `model` 미지정으로 1회(값을 줬는데 거부됐으면 낭비 왕복이라 건너뛴다) ② 수동 지정이 필요하면 오케스트레이터가 모델을 넘긴다(`reviewer`·`reviewing-with-codex`의 "넘긴 값 우선") ③ 에스컬레이트("`codex login`/`codex doctor`로 auth 점검" 안내 — **`codex update`는 권하지 않는다**: CLI는 아래 상한에 고정이다). **모델 이름**을 config·스킬에 영구 고정하지 말 것 — 단 이건 모델 얘기다. `@openai/codex` **CLI 버전은 반대로 호환 상한에 고정**한다(0.153.4 — 위 `server_down` 참조). |
| `transient` | 그 외(MCP `-32600`, `-32603` 등) | 사다리 재시도만. 보통 2~3회 내 해결. |

## 에스컬레이션 형식 (UNAVAILABLE 시 리포트 **최상단**)
```
## Codex 호출 불가 — 진단
- 범주: <auth|rate_limit|input_size|server_down|malformed|model_unsupported|transient>
- 마지막 에러: <원문, -32600 같은 코드 포함>
- 시도: <각 round/delay/error/timestamp>
- 시도한 복구: <동작과 결과>
- 다음 단계: <사용자가 할 구체적 한 줄>
- 폴백: <호출자가 택한 폴백 — 예: Claude 단독 완료 / 머지 보류>
```

## 게이트 2층 — 등록(자동) · 스키마(수동)

`mcp__codex-cli__codex`의 **인자 이름은 그 별명 뒤에 실제로 붙은 프로그램이 정한다.** `codex-cli`는 우리가 붙인 등록 이름일 뿐이다. 모르는 키는 에러 없이 무시되므로, 실체나 스키마가 어긋나면 호출이 실패하지 않고 **조용히 기본값으로 돈다** — 리뷰가 겉보기엔 정상인데 의도한 effort로 안 돌고, `cwd`도 안 먹는다(실측 2026-09).

**1층 · 등록 게이트 (자동, 코드)** — `codex-cli`가 공식 `codex mcp-server` 형태로 등록돼 있는지 본다. `bin/deploy --global`의 preflight와 `bin/check-standards`가 같은 구현을 부른다 — **`Obsidian_setting` 저장소 코드가 그 기기에 `git pull`된 뒤부터 활성이다.** Vault `templates/`와 저장소 코드는 배포 경로가 달라 원자적이지 않다. 2026-09-06 이전엔 이 층이 없어서 맥은 서드파티 래퍼, 윈도우는 공식으로 **갈라진 채 양쪽 다 정상으로 보였다.**

**2층 · 스키마 게이트 (수동, 아래)** — **`@openai/codex` 버전 상승 또는 등록 실체 변경 직후 1회, 기기마다.** 표준이 쓰는 키가 도구 정의에 다 있는지 본다.

**두 층의 순서가 중요하다.** 아래 프로브는 `codex mcp-server`를 직접 띄우는데, **그게 곧 등록된 실체라는 보장은 1층이 준다.** 1층 없이 2층만 돌리면 아무도 안 쓰는 서버를 검사하게 된다 — 그게 2026-09-06에 실제로 벌어진 일이다. 1층이 실패하면 2층 결과는 의미가 없다.

아래 프로브는 codex를 MCP 서버로 띄워 도구 정의를 받아 **표준이 쓰는 키가 다 있는지**만 본다. 상위 버전이 키를 **추가**하는 것은 정상이므로 완전일치가 아니라 **부분집합**으로 검사한다 — 그래야 CLI 상한이 올라갈 때 키가 늘어난 것만으로 게이트가 닫히지 않는다. 통과하면 조용히 끝나고, 실패하면 비-0으로 죽는다(fail-closed).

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
- **`codex mcp-server`는 0.153.4에서 deprecated 경고를 낸다**(실측 2026-09-06). 경고는 **stderr**라 위 파서(`2>/dev/null`)를 깨지 않고, `codex --help`상 여전히 유일한 정식 stdio 진입점이다(`codex mcp`는 Codex 자신의 MCP 클라이언트 관리, `app-server`는 experimental). **일몰 조건** — ① help에서 사라짐 ② 실행 실패 ③ 안정판 대체 stdio 진입점 등장. 셋 중 하나가 오면 진입점을 바꾸고 등록 게이트의 identity 검사도 같이 고친다.
- **FAIL이면 표준을 쓰기 전에 멈춘다.** `reviewing-with-codex`의 틀 A/B를 새 스키마에 맞게 고치고, 그 수정을 `mirror push`한 뒤 배포한다. **에이전트가 즉흥으로 키를 바꿔 부르지 않는다** — 그게 2026-09 사고의 원인이다.

## 새 모델 등록 — 캐시에 안 보일 때 · 폴백 기기만

**보통은 할 일이 없다.** `codex-model.sh`는 `~/.codex/models_cache.json`을 1순위로 읽고, 그 파일은 codex가 MCP 호출 중에도 스스로 갱신한다(2026-10-09 맥미니 실측 — 일정 간격(1~23분 사이, 미측정)이 지난 뒤의 호출에서 갱신). 새 모델은 **캐시에 반영된 뒤 다음 헬퍼 실행부터** 잡힌다 — 갱신 간격 안에선 여러 호출이 지나도 그대로이고, 호출자는 한 리뷰 동안 처음 고른 값을 재사용한다.

**`deploy --global`이 먼저다.** `codex-model.sh` 자체가 Vault 표준이라, 옛 스크립트가 깔린 기기에서는 캐시가 맞아도 옛 값이 나온다.

1. **헬퍼 실행**: `~/.claude/hooks/codex-model.sh` — 원하는 모델이 나오면 **끝이다.** stderr에 `config.toml 폴백`이 찍혔으면 괄호 안 이유로 가른다:
   - `파일 없음`·`jq 없음`·`jq 실패` → 그 기기는 캐시를 못 쓴다. 아래 "폴백 기기" 절.
   - `버전 숫자 있는 list 후보 0개` → 캐시는 읽혔다. list가 비었거나 모델 이름이 버전 규칙에 안 맞는 것이니 2번의 캐시 진단으로 간다. config 손 등록으로 메우지 않는다.
2. 안 나오면 캐시에 그 모델이 있는지 본다: `jq -r '.fetched_at, (.models[] | [.slug, .visibility, .priority] | @tsv)' ~/.codex/models_cache.json`
   - **없다** → 아직 갱신 전이다. `codex exec --model <이름> "Reply with exactly: OK"`는 갱신 **시도**일 뿐이다(`codex exec`가 캐시를 갱신하는지는 미실측 — 실측은 MCP 경로만). `400 … not supported`면 그 계정이 못 쓰는 모델이다 — 멈춘다. 성공했으면 **시간을 두고**(갱신 간격) Codex를 다시 호출한 뒤 `fetched_at`·후보·헬퍼 출력을 재확인한다 — 기다리기만 하거나 헬퍼만 다시 돌려서는 갱신되지 않는다. 그래도 없으면 오케스트레이터가 모델을 넘겨 쓰고, 캐시가 왜 안 따라오는지는 따로 진단한다.
   - **있는데 `visibility`가 `hide`** → 의도된 배제다(고속·퇴역·내부용). 꼭 써야 하면 오케스트레이터가 모델을 넘긴다.
   - **있고 `list`인데 안 뽑혔다** → 선택 순위에서 졌다: 버전이 낮거나, 같은 버전에서 `priority`·이름 비교로 밀렸거나, 이름에 버전 숫자가 없다. 앞의 둘은 경고 없이 일어날 수 있다(경고는 "버전 1위 ≠ priority 1위"와 "버전 숫자 없음" 두 종류뿐). 규칙 문제면 스크립트를 고친다 — 기기에서 손으로 메우지 않는다.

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

> 대상은 **등록된 실체**다. 공식 서버의 `serverInfo.name`도 문자열이 `codex-mcp-server`라 이름만으로는 서드파티 패키지와 구분되지 않는다 — 항목마다 어느 쪽인지 밝혀 적는다.
- **2026-09-06 공식 전환으로 tuannvm 서드파티 래퍼 전용 플레이북(#161·#92·#62)을 제거했다.** 그 번호를 공식 `codex-reply` 동작에 전용하지 말 것 — 래퍼는 같은 도구의 `sessionId`, 공식은 별도 도구+conversationId로 구조가 다르고 우리 표준은 둘 다 쓰지 않는다.
- **[공식 `@openai/codex`] 모델 미지원 (ChatGPT 계정, 2026-06-04 관찰 · 2026-07-14 · 2026-09-22 · 2026-10-09 갱신)**: `400 invalid_request "The '<model>' model is not supported when using Codex with a ChatGPT account"`. CLI default 가 `gpt-5.3-codex` 로 갱신됐는데 이 ChatGPT 플랜은 미지원(5.1-codex/5-codex/4o 도 거부). `model_unsupported` 로 분류·복구. **버전 핀 대신** `codex-model.sh`(후보 풀 최고버전, 2026-08-27부터 첫 호출에 사용). 2026-10-09 기준 이 계정 노출 모델: `gpt-6-astra`(최신) · `gpt-5.6-sol`/`terra`/`luna` (숨김: `gpt-reserve`·`gpt-5.5`·`codex-auto-review`). 새 모델은 `models_cache.json`에 `list`로, 버전 숫자가 있는 이름으로 들어와 선택 순위 1위가 되면 자동 승계된다(2026-10-09부터; 그 밖의 경우와 폴백 기기는 위 "새 모델 등록").
- **[공식 `@openai/codex`] 윈도우 — 샌드박스가 셸 실행을 통째로 차단 (2026-09-01 실측)**: restricted-token 샌드박스가 자식 프로세스 생성을 거부한다 (`CreateProcess ... Rejected("... blocked by policy")`). `read-only`에서도 **파일 읽기가 안 된다** — `disk-full-read-access`를 줘도 같고, `workspace-write`는 윈도우에서 `read-only`로 강등된다. 맥은 정상이라 플랫폼 한정. `transient` 아님 — 재시도해도 안 낫는다.
  - **해결 — 전 기기 필수**(윈도우는 이 증상 때문에, 그 밖의 기기는 테스트·작업공간 밖 캐시 쓰기 승격 때문에(2026-10-12 전엔 `codex-collab`의 `codex:` 커밋도 원인이었다) — 바로 아래 항목, 맥미니 실측·맥북 미실측. 머신 축이므로 Vault가 나르지 않는다 — 해당 기기에서 손으로 넣는다): `~/.codex/config.toml`에 `approval_policy = "on-request"` + `approvals_reviewer = "auto_review"`. 샌드박스가 막으면 승인 요청으로 올라가고 그것을 **사람 대신 모델이 심사**한다 — 팝업이 없어 무인 실행에서 승인 대기 타임아웃(`server_down`)이 나지 않는다. **샌드박스 범위는 그대로 두고 승격 심사만 모델에 맡기는 것**이다(sandbox와 승인 정책은 별개 층). **대가**: 승인된 승격 명령은 샌드박스 밖에서 돈다 — push 금지 같은 규칙은 프롬프트 지시로 지켜질 뿐 이 설정이 기술적으로 막지 않는다. CLI `--approve-for-me`와 같은 조합이지만 그 플래그는 `codex exec` 전용이라 **MCP 서버 경로에는 config로 박아야** 걸린다(MCP 실측: 팝업 없이 파일 읽기 성공, 19초).
  - **`approval_policy = "never"`로 도망가지 말 것**: 팝업은 사라지지만 Codex가 눈이 멀어 `reviewing-with-codex`의 프롬프트 다이어트(Codex가 `cwd`에서 직접 읽는다) 전제가 깨진다. 그 상태로 리뷰해야 하면 소형 산출물은 본문 인라인, 대형은 Claude가 발췌 요약해 넘긴다.
- **[공식 `@openai/codex`] 샌드박스가 정상인 기기 — `workspace-write`의 `.git`·작업공간 밖 쓰기가 승격 팝업으로 온다 (2026-09-29 맥미니 실측)**: Claude Code에 `MCP server "codex-cli" requests your input`이 뜬다. `workspace-write`도 **`.git`은 읽기 전용**이고(`.git/index.lock` 차단) 작업공간 밖 캐시(예: `uv` 캐시)도 막히므로, Codex의 `git` 쓰기나 테스트 실행이 `require_escalated`로 올라간다. **2026-10-12부터 `codex-collab`은 Codex에게 커밋을 시키지 않는다**(커밋은 Claude — 승격 대기가 30일간 ≈45분, 900초 타임아웃 3회 전부 `git add`/`commit` 승인 대기였다). 그래서 남은 주원인은 테스트·작업공간 밖 캐시다(`uv` 캐시 승인 606초 실측) — 승인 키는 여전히 필요하다. 승인 키가 없을 때 세션 로그상 정책은 `on-request`였고(맥미니) 그게 **사람에게** 묻는다(Codex 로그 `~/.codex/sessions/<날짜>/*.jsonl`에서 `require_escalated`·`justification`으로 확인). `settings.json`의 `mcp__codex-cli__codex` 허용은 Claude 쪽 도구 권한이라 **이 팝업과 무관하다**.
  - 해결은 위와 같다 — `approvals_reviewer = "auto_review"`. 맥미니에서 **MCP 서버 재시작 없이** 다음 호출에 적용된 사례 1회 관측(스크래치 저장소에서 `.git` 쓰기 승격이 `auto_review`로 심사돼 커밋 성공, 팝업 없음). 확인은 "창이 안 뜬다"로 하지 않는다 — 승격이 안 생긴 라운드도 창이 안 뜬다. **실제 승격 요청 → `auto_review` 심사 → 작업 성공**을 로그로 본다.
- **(빈칸 — 발견 시 추가)**: 패턴, 범주, 우회법.
