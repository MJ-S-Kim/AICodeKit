# CLI 게이트 2층 — 플래그(자동) · 행동 프로브(스크립트)

`handling-codex-errors`의 참조 파일. `@openai/codex`를 올린 직후, 또는 CLI 형식 변화가 의심될 때 읽는다.

CLI를 최신으로 따라가므로(2026-10-14~) **업그레이드가 표준을 조용히 깨는 경로**를 막는 게 이 절의 일이다. 모르는 `-c` 키는 에러 없이 무시돼 **기본값으로 돈다**(2026-09 MCP `config.reasoningEffort` 사고와 같은 성질) — 플래그가 그대로여도 키 이름·의미가 바뀌면 리뷰가 겉보기엔 정상인데 의도한 설정으로 안 돈다. 표준이 지금 `-c`로 주는 건 resume의 `sandbox_mode`뿐이다(effort는 2027-01-01부터 `--effort` 플래그 — 모르는 플래그는 CLI가 거부한다). 플래그도 이름은 그대로 의미가 바뀔 수 있어 프로브는 effort 적용값도 대조한다.

**1층 · 플래그 게이트 (자동, 코드)** — `codex`가 있고 `codex exec --help`·`codex exec resume --help`에 표준이 쓰는 플래그 부분집합이 있는지(`lib/codex-gate.sh`). `bin/deploy --global` preflight(탈출구 `SKIP_CODEX_GATE=1`)와 `bin/check-standards`(탈출구 불인정)가 부른다 — **`Obsidian_setting` 저장소 코드가 그 기기에 `git pull`된 뒤부터 활성.** 부분집합이라 상위 버전이 플래그를 **추가**하는 건 통과한다.

**2층 · 행동 프로브 (`@openai/codex`를 올린 직후 1회, 기기마다 — 자동 업그레이드가 설치된 기기에선 `codex-auto-update.sh`가 대신 돌린다)** — **실제 기본값과 다른** 값을 exec·resume에 각각 주고, 세션 로그의 `turn_context`에 실제로 적용됐는지 본다. 기본값과 같은 값을 주면 플래그가 무시돼도 통과하므로 모델 A·B는 서로 다르고 기본 모델과도 다르게(목록 **끝**의 두 개 — CLI 내장 기본값은 설정에 안 보여 목록 앞쪽 최신 모델일 수 있다: 2026-10-19 0.163.0 첫 프로브에서 A가 기본값과 같아 exec `-m` 확인이 변별력을 잃었다), 샌드박스는 둘 다 `read-only`(exec·resume 기본값이 `workspace-write` — 2026-10-14 실측), `-C`는 부모 cwd와 다른 디렉터리로 준다. 선택 근거·한계는 스크립트 머리 주석이 단일 출처다.

**`~/.claude/hooks/codex-probe.sh`를 돌린다**(인자 없음, 실제 Codex 2회 호출). 기대값 비교까지 스스로 하고 **통과 시 스탬프 2개를 갱신**한다 — `~/.codex/.standard-verified-version`(`codex --version` 한 줄 · `codex-model.sh`가 이것과 현재 버전이 다르면 stderr 경고 → 리뷰 리포트로 옮겨짐, 차단 아님)과 `~/.codex/.standard-verified-probe`(프로브 파일의 sha256 — 프로브가 바뀌면 재검증 대상). 마지막 줄 `PROBE <코드> <사유>`, 종료코드:
- `0` 통과 · `10` 호환성 실패(적용값 불일치·플래그 거부) · `20` 검증 불가(auth·rate_limit·network·모델 계정 불가 — 긍정 증거가 있을 때만) · `21` 마감(124) · `30` 원인 불명/형식 변화(이벤트 누락·`turn_context` 필드 빔 등 — **빈 결과는 실패**).
- `10`이면 **표준을 쓰기 전에 멈추고** `reviewing-with-codex`의 틀을 새 동작에 맞게 고친 뒤 `mirror push`·배포한다(자동 업그레이드는 2회 재현 시 직전 버전으로 롤백하고 skip에 올린다). `30`이면 필드명·이벤트 형식 변화부터 본다. **에이전트가 즉흥으로 키를 바꿔 부르지 않는다.**
- 메시지를 ASCII로 쓴 이유: 윈도우 콘솔(cp949)에서 한글 출력이 깨져 사유를 못 읽는다(2026-09 실측).
