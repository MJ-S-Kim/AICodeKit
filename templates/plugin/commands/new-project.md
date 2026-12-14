---
description: 전역 표준 위에 새 프로젝트의 고유 레이어(CLAUDE.md→agent→skill)를 단계별 확정 게이트로 공동 부트스트랩한다
argument-hint: [프로젝트 목적/설명 (선택)]
---

이 프로젝트를 부트스트랩한다. 추가 맥락: $ARGUMENTS

**전제**: 전역 표준 — 플러그인 `ak`의 agent(`researcher`·`data-engineer`·`backend-engineer`·`data-scientist`·`codex-collab`·`test-engineer`·`frontend-designer`·`frontend-engineer`·`consultant`·`deck-builder`·`reviewer`·`verifier`), skill(역할 스킬 — 목록은 `orchestrating-the-standard-loop` §2 대응표, `orchestrating-the-standard-loop`·`reviewing-with-codex`·`building-html-dashboards`·`wiring-agentation-feedback`·`handling-codex-errors`·`keeping-a-project-meta-log`·`structuring-consulting-logic`·`building-pptx-decks`·`reading-source-decks`), 전역 `~/.claude/CLAUDE.md` — 은 **이미 이 프로젝트에 자동 적용**된다. 부트스트랩은 그 위에 **프로젝트 고유 레이어만** 얹는 것이다. 표준을 복제하지 않는다.

## ⚠️ 진행 규칙 — 단계별 확정 게이트 (반드시)
**CLAUDE.md → agent → skill** 순서로, **각 단계를 사용자와 검토·확정한 뒤에만 다음 단계로 넘어간다.**
- 초안을 먼저 만들어도 된다. **단, 사용자 확정 없이 다음 단계로 달리지 않는다.**
- **한 번에 CLAUDE.md+agent+skill을 다 만들어 놓고 "완료"라고 하지 않는다.** 단계마다 멈춰 보여주고 **명시적 OK를 받는다.**
- 큰 결정은 공동설계(전역 `CLAUDE.md`). 옵션 하나로 몰아붙이거나 임의 예시(placeholder)로 채우지 않는다.

## 절차

**0. 파악.** 새 프로젝트인지 기존 코드베이스인지 확인한다. 기존이면 `researcher`로 구조·스택·컨벤션을 맵핑한다(추측 금지). 목적·주요 사용자·스택을 사용자와 맞춘다(`$ARGUMENTS`를 출발점으로).

**1. CLAUDE.md 단계.**
- 프로젝트 고유 `CLAUDE.md` 초안을 작성한다 — 빈칸 골격이 아니라 **실제 내용**(개요·스택&구조·자주 쓰는 명령·고유 컨벤션·주의사항). 전역을 **보완**(재정의 아님)하며 프로젝트 고유만 담는다. 모르는 칸은 임의로 채우지 말고 **묻는다.**
- **역할 방식 스위치** — `역할 방식: 스킬` 한 줄은 §2 대응표의 역할들을 메인이 역할 스킬로 직접 하게 한다(`orchestrating-the-standard-loop` §2). **0단계가 새 프로젝트면 초안 맨 위 근처에 기본으로 넣고**(사용자가 옛 방식을 원하면 뺀다), **기존 코드베이스면 사용자가 전환을 명시적으로 지정했을 때만 넣는다**(기본은 넣지 않음 — 옛 프로젝트는 그대로 agent 위임). 프로젝트 고유 지시(예: "분석은 X에 위임")는 이 스위치와 어긋나지 않게 역할 이름으로 쓴다.
- 초안을 **사용자에게 보여주고 함께 다듬는다.**
- **◆게이트: 사용자가 CLAUDE.md를 확정하기 전에는 agent 단계로 넘어가지 않는다.**
- **컨설팅 산출물(장표·보고서)을 내는 프로젝트면 `docs/deck-profile.md`를 함께 만든다** — `structuring-consulting-logic` §C의 `## 금기어`·`## 헤드메시지 예시` 슬롯을 **빈 채로** 두고, 청중·톤·서체 등 나머지 슬롯은 사용자에게 묻는다(임의로 채우지 않는다).
- CLAUDE.md 확정 후, `keeping-a-project-meta-log`대로 **초기 `_meta.md`를 생성**한다(프로젝트 루트에 "의미있는 변경 로그" 골격 + 이 부트스트랩의 핵심 결정 한 줄). 이후 작업하며 그때그때 기록한다.

**2. agent 단계.** *(CLAUDE.md 확정 후에만)*
- 이 프로젝트가 전역 표준 **밖**의 전용 agent를 필요로 하는지 사용자와 먼저 합의한다. 불필요하면 "전역 표준만으로 충분"을 명시하고 건너뛴다.
- 필요하면 **하나씩** 초안을 만들어(형식은 전역 표준 agent 파일과 동일: frontmatter `name`/`description`/`tools`/`model`(+필요시 `effort`·`background`·`skills`) + 역할·절차·하지 않는 것·안티패턴 본문) 보여주고 검토한다. placeholder 임의 생성 금지.
- **◆게이트: agent 세트를 확정하기 전에는 skill 단계로 넘어가지 않는다.**

**3. skill 단계.** *(agent 확정 후에만)*
- 전용 skill이 필요한지 사용자와 합의한다. 필요하면 **하나씩** 초안 → 검토.
- **◆게이트: 사용자 확정.**

**4. 워크플로우 안내.** 이후 작업은 `orchestrating-the-standard-loop`(계획→실행→위험 비례 리뷰, 인간 게이트에서만 멈춤)로 굴러가고, 확정된 `CLAUDE.md`에 스위치가 있으면 §2 대응표의 역할은 메인이 역할 스킬로 직접 하고 나머지는 agent에, 없으면 전부 agent에 위임되며 agent의 모델은 frontmatter가 자동 결정함을 안내한다.

**4-1. 훅·Codex CLI 점검(기계적, 1회).** `check-standards`가 통과하는지 — 플러그인 `ak` 활성·자동 갱신(그 안의 `hooks.json`이 `ak:codex-collab`용 훅 둘을 등록한다 — Codex 호출 없는 squash-merge를 실행 전에 막는 PreToolUse 가드와, 종료 시 호출을 재확인하는 SubagentStop 검증)과 표준 틀 Bash 허용(`settings.hooks.json`의 `permissions.allow`)을 함께 본다 —, `codex --version`이 돌고 `~/.codex/.standard-verified-version`과 같은지(다르면 `handling-codex-errors`의 CLI 게이트 2층) 확인한다. 허용 미병합이면 `templates/global/settings.hooks.json` 수동 병합을, 플러그인 문제면 `running-deploy-capture`의 기기 전환 절차를 안내한다 — 이게 빠지면 codex-collab이 Codex 없이 머지해도 아무도 못 잡는다(실측: Codex 0회 호출 사례 1건, 원인 미확정).

**5. 마무리.** 프로젝트가 성숙해 좋은 설정이 쌓이면 AICodeKit의 `capture <경로>`로 Vault `archive/`에 수집해 두면 나중에 전역 표준 고도화(증류)에 쓰인다고 안내한다.
