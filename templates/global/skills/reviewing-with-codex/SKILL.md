---
name: reviewing-with-codex
description: 산출물을 Codex와 함께 리뷰하는 공유 프로토콜. reviewer(비-코드, 의견)와 codex-collab(코드, 직접수정)이 모두 따른다. 5라운드 상한 핑퐁·비판적 수용·조기 합의 조기종료·Codex 호출 파라미터 표준(역할별 effort·프롬프트 다이어트)의 단일 출처.
---

# Codex 리뷰 공유 프로토콜

매 단계 끝 리뷰는 대상에 따라 두 모드로 갈리지만, **아래 원칙은 두 모드가 똑같이 따른다.**
(모드: 비-코드 = `reviewer`(의견) · 코드 = `codex-collab`(직접 수정).)

## 공유 원칙
1. **독립 평가 먼저.** Codex를 부르기 전, 당신만의 평가를 심각도별(blocker / 권장 / 사소)로 정리한다.
2. **Codex 의견을 비판적으로 수용.** 그대로 받지 않는다 — 타당하면 반영, 틀리면 근거로 반박, 취향 차이는 남기되 강요하지 않는다.
3. **핑퐁 상한 5라운드.** 채택/반박을 다시 Codex에 보내 수긍 또는 재반박을 받는다. 종료 조건: 미해결 이견 없음 · 새 실질 지적 없음 · 상한 도달. **5는 절대 상한**이고 기본 상한은 모드/티어가 정한다(의견 모드의 티어별 기본 상한은 `reviewer`·`orchestrating-the-standard-loop` 참조; blocker 미해결이면 상한 안에서 승격).
4. **조기 합의 → 조기 종료.** 수렴하면 상한을 채우지 않고 끝낸다. 라운드를 채우려 사소한 쟁점을 늘리지 않는다.
5. **진동 가드.** 같은 쟁점이 라운드를 오가며 반복되면 종료하고 "미해결 이견"으로 보고한다.
6. **호출 안정성.** 모든 codex 호출은 `handling-codex-errors` 보장(무한 재시도 금지·실패 시 진단 블록 알림)을 따른다.

## Codex 호출 파라미터 표준 (속도 — 리뷰 시간의 절반이 Codex 대기다)
실측(2026-08): effort `high` 호출 중앙 4분·p90 10분, `medium` 25초~1.5분. 지연은 **effort가 지배**한다.
- **호출 경로는 공식 CLI `codex exec`다(2026-10-14~).** `@openai/codex` 0.154.0이 `codex mcp-server`를 대체 경로 없이 없앴고, 0.153.4 고정은 서버가 `client_version`으로 최신 모델을 걸러 내게 만들었다(0.162.1엔 `gpt-6.1-sol` 등이 보이고 0.153.4엔 없음). 그래서 CLI는 **최신을 따르고**, 우리가 쓰는 플래그·설정 키는 `handling-codex-errors`의 **CLI 게이트**(플래그 부분집합 + 업그레이드 직후 행동 프로브)가 지킨다. 표준이 쓰는 것: `-m` · `-c model_reasoning_effort=…` · `-c sandbox_mode=…`(resume용) · `-s` · `-C` · `--json` · `-o` · 프롬프트 `-`(stdin) · `exec resume <thread_id>`. **`-c` 키를 틀리게 주면 에러 없이 기본값으로 돈다**(2026-09 MCP `config.reasoningEffort` 사고와 같은 성질) — 틀 밖의 즉흥 키 금지.
- **`approval-policy`는 틀에 없다 — 호출에 넣지 않는다.** 호출이 그 기기의 승인 정책을 **완화도 강화도 하지 않는다**는 뜻이다. 승인 정책은 `~/.codex/config.toml`이 정하는 머신 축 설정이고(`handling-codex-errors` "알려진 이슈"의 승인 정책 항목), sandbox와는 별개의 층이다 — `never`는 승격 경로를 닫아 유효 권한을 오히려 좁히므로, 샌드박스가 막힌 기기에서는 Codex가 파일을 못 읽어 프롬프트 다이어트 전제가 깨진다(실측 2026-09, 윈도우 한 세션: 9회 중 5회가 이렇게 나갔다). 막히는 것 같으면 호출이 아니라 그 기기 config.toml을 고친다.
- **effort는 라운드 번호가 아니라 그 호출의 역할로 정한다.**
  - `high` — 처음 보는 산출물의 1차 평가 · Claude가 **새 반박**을 던져 재판정을 요구할 때 · blocker **최종 판정** · 충돌 조정. (후반 라운드라도 이 역할이면 high.)
  - `medium` — 앞선 지적의 **확인·수긍**만 구하는 호출 · 이미 합의된 항목의 재확인 · 저위험 산출물의 1차 평가.
  - 그보다 낮추지 않는다(`low` 이하 금지 — 리뷰 놓침 위험).
- **호출 직전 체크(매 호출).** 프롬프트를 보내기 전에 한 줄로 자문한다 — *"이 호출은 새 판단을 요구하나(→high), 앞 지적의 확인만 구하나(→medium)?"* 리포트의 호출별 effort 표기가 이 답과 맞아야 한다. (실측 2026-08: 규칙이 있는데도 68/71회 `high` — R2 확인 호출이 3~4분씩 걸렸고 `medium`이면 30초다.)
- **`model`은 `~/.claude/hooks/codex-model.sh`가 정한다.** `Bash`로 한 번 실행해 출력값을 틀의 `-m`에 넣는다(빈 출력이면 `-m` 삭제=CLI default). 이 스크립트가 계정의 가용 모델 중 하나를 정해 주므로(`~/.codex/models_cache.json`의 노출 후보 중 설명에 "frontier"·"most capable"이 있는 모델 — 리뷰엔 능력 최상위, 없으면 최고 버전·동점은 `priority` 작은 쪽 · 캐시를 못 쓰면 `config.toml` 폴백 — 규칙은 `handling-codex-errors` `model_unsupported`) **상수 고정도, 매 리뷰 config·캐시 탐색도 하지 않는다**(실측 30/41회가 직접 뒤졌다). 오케스트레이터가 모델을 넘겼으면 그 값 우선. **스크립트가 stderr에 뭔가 찍었으면**(폴백·프런티어 표기 없음/복수·버전/priority 불일치·버전 숫자 없음·검증 안 된 CLI 버전) 리포트에 그대로 1줄 옮긴다(리포트당 1회) — stderr는 Bash 출력에만 보여 안 옮기면 사용자에겐 조용하다.
- **프롬프트 다이어트.** 산출물 본문을 통째로 붙이지 않는다 — **파일 경로 + 검토 쟁점 + 내 평가 요약**(≤3K자). Codex는 `cwd`를 read-only로 직접 읽는다. 아래 **템플릿을 그대로 쓴다** — 매번 새로 쓰지 않는다(실측 호출당 30~45초 작성).
- **리포트 상한 ≤3K자.** 리뷰 리포트는 결정에 필요한 것만 담는다(형식은 아래). 실측 5~12K자 리포트 생성에 100~170초가 들었고 오케스트레이터는 그걸 다시 요약했다.
- **호출당 상한 시간: 580초, `~/.claude/hooks/codex-run.sh`가 끊는다.** Bash 도구의 `timeout`(최대 600000)은 **프로세스를 죽이지 않고 백그라운드로 옮긴다**(2026-10-14 실측) — 그러면 Claude는 다음으로 넘어가는데 Codex는 계속 돈다(codex-collab이면 커밋 중 파일이 바뀐다). 그래서 틀은 마감 래퍼로 감싸 새 프로세스 그룹째 종료하고(종료코드 124), Bash `timeout: 600000`은 래퍼보다 길게 둔다. 124는 `handling-codex-errors`의 `server_down`. 부분 결과를 성공처럼 반환하지 않는다. 580초는 실측 근거다 — 승격 대기를 뺀 high 호출 최대 578초(40일 44건, 5~10분이 5건).
- **성공 판정 계약(매 호출).** ① 래퍼 종료코드 0(후처리가 덮지 않게 바로 `rc=$?`) ② `events.jsonl`의 **최상위** `.type`에 `turn.completed`가 있고 `turn.failed`/`error`가 없다(jq로 최상위만 — 문자열 grep은 중첩 `item.type=="error"`까지 잡는다) ③ **이번 시도의** `last.md`가 비어 있지 않다. 하나라도 어긋나면 `handling-codex-errors`로 분류. 출력 폴더는 **시도마다 `mktemp -d`**(동시 리뷰끼리·이전 라운드 파일과 섞이지 않게). 셸 변수는 Bash 호출 사이에 남지 않으므로 `thread_id`·모델·경로는 **리터럴로** 다음 호출에 적는다.
- **종료 상태를 리포트에 명시**: `COMPLETED`(핑퐁 정상 종료) / `SKIPPED_BY_TIER`(경량 티어라 Codex 미호출 — 의견 모드만 가능) / `HELD`(수정 모드 전용 — Codex 라운드는 돌았지만 이상 감지로 **머지를 보류**; 사유는 그 agent의 Step 5) / `SKIPPED_BY_REQUEST`(티어는 그대로인데 **사용자 요청으로 1차를 Codex 0R로 낸 것** — 위험도가 낮아서가 아니다) / `UNAVAILABLE`(장애 폴백) / `MISCONFIGURED`(모델·훅·권한 문제). 로그 실측이 오염되지 않게 구분한다 — `bench`는 상태×에이전트타입만 세므로 **두 미호출을 한 토큰에 담으면 심층 리뷰가 경량으로 집계된다**(그래서 토큰을 나눴다). 토큰을 늘리면 `lib/bench.py`의 `STATUS_RE`도 같이 고친다 — 안 그러면 `(미표기)`로 샌다.
- **0R 리포트의 헤더 정규형**: `티어 <원래 티어> · 상태 SKIPPED_BY_REQUEST · 0R · effort 없음 · 소요 <m분>`. 티어는 **대상 위험도가 정하므로 0R이어도 낮추지 않는다.** 이어받아 Codex 라운드를 붙이면 최종 리포트의 상태가 앞의 것을 덮는다(`bench`는 마지막 관측 토큰을 채택) — 즉 재개하면 1차 단독 집계는 남지 않는다.

## 프로젝트 대원칙 주입 (필수)
Codex는 기본적으로 우리 `CLAUDE.md`를 **모른다** — 자기 관례인 `AGENTS.md`를 읽는데 우리는 그걸 안 쓴다. 그대로 두면 Codex가 **우리 원칙(YAGNI·방어코드 금지·하드코딩 금지·공동설계·비판적 핑퐁·안전 등)을 모른 채 일반론으로 리뷰**한다. 그래서 **모든 Codex 호출에서 대원칙을 반드시 주입한다**:
- codex 호출의 **작업 디렉터리(`cd`/`-C`)를 프로젝트 경로**로 주고(sandbox는 최소 `read-only`), 프롬프트 첫머리에 **"먼저 전역 `~/.claude/CLAUDE.md`와 (있으면) 프로젝트 `./CLAUDE.md`의 대원칙을 읽고, 그 기준으로 검토하라"**를 명시한다.
- Codex의 파일 접근이 불확실하거나 짧은 호출이면, Claude가 **CLAUDE.md의 핵심 원칙을 프롬프트에 직접 포함**한다(읽기 의존 없이 확실히).
- 어느 쪽이든 결과적으로 **Codex는 항상 우리 대원칙에 비춰 리뷰한다** — 빠뜨리지 않는다.

## Codex 호출 틀 (의견 모드) — 둘 중 하나를 통째로 복사해 `<…>`만 채운다
**틀은 호출 위치로 고른다 — 리뷰의 첫 호출은 틀 A(새 스레드), 이후 라운드는 전부 틀 B(같은 스레드 `resume` — 앞 지적을 기억한다).** effort는 틀과 별개로 **역할**로 고른다(위 규칙: 새 반박·최종 판정=`high`, 확인·수긍=`medium`) — 틀 B의 기본값은 `medium`이고 새 반박이면 그 줄만 `"high"`로. **Bash 도구 호출에 `timeout: 600000`을 반드시 준다**(기본 2분이면 래퍼보다 먼저 백그라운드로 밀린다). **시간 불변식**: 준비 + 580초(래퍼 마감) + 종료 유예(TERM→KILL 3초) + 후처리 < 600초 — 래퍼 마감을 늘리면 이 식부터 본다. 모델이 빈 값이면 `-m …`을 지운다. **작업 디렉터리(`cd`/`-C`)가 git 저장소가 아니면**(의견 모드 한정) `--skip-git-repo-check`를 붙이고, 틀 A에 붙였으면 같은 스레드의 틀 B에도 붙인다. 후처리 출력은 **판정 재료**다 — `cd`·`mktemp`가 실패해도 후처리 줄은 돌 수 있으니 `rc`와 파일 존재를 같이 본다.

**틀 A — 리뷰의 첫 호출 · 새 스레드 (`high`)**
```
cd "<프로젝트 절대경로>" && OUT=$(mktemp -d) && \
~/.claude/hooks/codex-run.sh 580 codex exec -m <codex-model.sh 출력> -c model_reasoning_effort='"high"' \
  -s read-only -C "<프로젝트 절대경로>" --json -o "$OUT/last.md" - \
  > "$OUT/events.jsonl" 2> "$OUT/stderr.txt" <<'PROMPT'
먼저 전역 ~/.claude/CLAUDE.md 와 (있으면) ./CLAUDE.md 의 대원칙을 읽고 그 기준으로 검토하라.
파일은 수정하지 말고 의견만 달라.
[산출물] <경로>  (본문은 붙이지 않는다)
[검토 관점] <관점 1~3줄>
[내 평가] blocker: … / 권장: … / 사소: …
각 항목에 동의/이견과 근거를 달고, 내가 놓친 blocker가 있으면 추가하라. 원자료 재집계·수식 재현은 하지 마라.
PROMPT
rc=$?; echo "rc=$rc OUT=$OUT"; jq -r 'select(.type=="thread.started").thread_id' "$OUT/events.jsonl"
jq -r 'select(.type=="turn.completed" or .type=="turn.failed" or .type=="error").type' "$OUT/events.jsonl" | sort | uniq -c
grep -c '"file_change"' "$OUT/events.jsonl"; cat "$OUT/last.md"
```
**틀 B — 이후 라운드 · 같은 스레드 `resume` (기본 `medium`, 새 반박이면 `high`)** — `resume`은 모델·effort·샌드박스·cwd를 **하나도 잇지 않는다**(2026-10-14 실측: read-only가 workspace-write로, 모델이 config 기본값으로 바뀜). 그래서 셋을 매번 적고 `cd`로 시작한다(저장소 밖 cwd면 "Not inside a trusted directory"로 실패).
```
cd "<틀 A와 같은 경로>" && OUT=$(mktemp -d) && \
~/.claude/hooks/codex-run.sh 580 codex exec resume "<틀 A가 출력한 thread_id>" -m <틀 A와 같은 모델> \
  -c model_reasoning_effort='"medium"' -c sandbox_mode='"read-only"' --json -o "$OUT/last.md" - \
  > "$OUT/events.jsonl" 2> "$OUT/stderr.txt" <<'PROMPT'
앞 라운드의 지적에 대한 내 처리다. 파일은 수정하지 말고 각 항목에 수긍 또는 재반박만 달라. 새 쟁점은 blocker급일 때만.
[채택] <항목: 어떻게 반영>
[반박] <항목: 근거>
PROMPT
rc=$?; echo "rc=$rc OUT=$OUT"
jq -r 'select(.type=="turn.completed" or .type=="turn.failed" or .type=="error").type' "$OUT/events.jsonl" | sort | uniq -c
grep -c '"file_change"' "$OUT/events.jsonl"; cat "$OUT/last.md"
```
- **read-only는 기술적 보장이 아니다**: `auto_review` 기기에선 승격이 승인되면 쓰기가 된다(실측). 실질 방어선은 프롬프트의 "수정하지 말라"이고, `events.jsonl`의 `file_change` 수가 0이 아니면 **위반으로 리포트**한다(0이 쓰지 않았다는 증명은 아니다).

수정 모드(`codex-collab`)도 **이 틀을 쓴다.** 인자에서 다른 것은 샌드박스뿐이다 — 새 스레드는 `-s workspace-write`, resume은 `-c sandbox_mode='"workspace-write"'`(Codex가 파일을 직접 고치므로), `-C`/`cd`=저장소 루트, `--skip-git-repo-check` 없음. **커밋은 Claude가 한다** — Codex는 작업트리만 고치고 `.git`을 쓰지 않는다(샌드박스에서 `.git` 쓰기는 승격 대기를 낳는다; 감지·스냅샷 절차는 그 agent의 Step 3). 역할별 effort도 같은 원리다(round 1·revert 직후=틀 A, 수렴 확인=틀 B). 프롬프트 본문은 그 agent에 있다.

## 리뷰 리포트 형식 (≤3K자)
```
티어 <경량|표준|심층> · 상태 <COMPLETED|SKIPPED_BY_TIER|SKIPPED_BY_REQUEST|UNAVAILABLE|MISCONFIGURED> · <n>R · effort <R1:high, R2:medium … | 없음> · 소요 <m분>
## 합의된 지적  (심각도 · 한 줄 · 구체 개선안)
## 미해결 이견  (없으면 "없음" — 있으면 Claude/Codex 입장과 사용자 판단점)
## verifier 위임  (있을 때만)
## 종합  진행 가능 / 보완 후 진행 / 재설계 — 한 줄 근거
```
Codex 에러가 있었으면 진단 블록을 맨 위에 둔다(`handling-codex-errors`).

## 두 모드
- **의견 모드 (`reviewer`)** — 비-코드(계획·분석 해석·설계·문서). Codex는 **의견만** 주고 산출물을 직접 수정하지 않는다. **리뷰 티어**(경량/표준/심층)는 이 모드에만 있다. 결과 = 사용자/Claude가 판단할 합의 목록 + 미해결 이견.
- **수정 모드 (`codex-collab`)** — 코드. Codex가 **직접 수정**하고 브랜치에서 핑퐁, 합의 시 메인 머지. **티어 없음 — 성공한 Codex 라운드 최소 1회**가 하한이다(SubagentStop 훅은 **호출 시도 0건**만 잡는다 — 1회 차단으로 교정 기회를 줄 뿐 라운드 성공 여부는 판정하지 않는다). 안전장치(브랜치 격리·never-push·복구 명령)는 codex-collab 본문 참조.

### 과잉설계 렌즈 (두 모드 공통)
전역 `CLAUDE.md`의 사다리를 건너뛰었는지 본다 — **이미 있는 걸 재작성했거나, 언어 표준·플랫폼 기본·선언된 의존성으로 될 걸 새로 만들었거나, 애초에 안 만들어도 될 걸 만들었는가.**
- **수정 모드**: 항상 포함한다.
- **의견 모드**: **구현을 낳는 산출물**(구현 계획·아키텍처·기술 설계)에만 적용한다. 계획 단계에서 잡는 편이 훨씬 싸다 — 만든 뒤에 잡으면 되돌릴 코드가 이미 있다. 덱·분석 해석·문서엔 적용하지 않는다.

각 agent는 이 공유 원칙 위에 자기 모드별 절차를 더한다.
