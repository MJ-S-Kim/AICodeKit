---
name: wiring-agentation-feedback
description: 프론트엔드(React 앱 / 정적 HTML 대시보드)에 agentation 피드백 오버레이를 사전 통합하고 mcp__agentation__* 로 리뷰 코멘트를 수집할 때 사용. 프론트 작업이면 무조건 적용. iframe 함정·dev 래퍼·MCP 수집 흐름의 단일 출처.
---

# agentation 피드백 사전 통합 (단일 출처)

프론트 산출물에 [agentation](https://www.agentation.com/) 오버레이를 붙여, 사용자가 **UI 위에서 직접 리뷰 코멘트를 달면** `mcp__agentation__*` 로 수집·환류한다. 비전문 사용자도 직관적으로 피드백을 줄 수 있게 하는 **사용성 보조 장치**다.

**프론트 작업이면 항상 이 skill을 적용한다.** agentation 없이 "프론트 완료" 선언 금지.

## ⚠️ 가장 흔한 함정 — iframe 금지

agentation 오버레이는 부모 document에서 `document.elementFromPoint()`로 hover 요소를 찾는다. 대시보드를 **iframe**에 넣으면 `elementFromPoint()`가 `<iframe>`만 반환해 **내부 요소(SVG 점·표 셀·카드)에 주석을 못 단다.** → 반드시 **오버레이와 콘텐츠를 같은 document**에 둔다. 아래 두 패턴 다 이 원칙을 지킨다.

## Case A — React/SPA 앱
가장 단순. 루트에 `<Agentation />` 한 줄:
```bash
npm i agentation@^3
```
```tsx
import { Agentation } from 'agentation';
export default function App() {
  return (<div>{/* ...앱... */}<Agentation endpoint="http://localhost:4747" /></div>);
}
```

## Case B — 정적 HTML 대시보드 (주 케이스)

`output/dashboard.html`은 **자기완결로 유지**(agentation 미포함, `building-html-dashboards` 참조)하고, **별도 `frontend/` dev 래퍼**에서만 오버레이를 얹는다. Vite 미들웨어가 dashboard.html을 **agentation과 같은 document**로 서빙한다(iframe 안 씀).

`frontend/package.json`:
```json
{
  "name": "dashboard-dev",
  "private": true,
  "scripts": { "dev": "vite --port 5173" },
  "dependencies": { "agentation": "^3.0.2", "react": "^18.3.1", "react-dom": "^18.3.1" },
  "devDependencies": { "@vitejs/plugin-react": "^4.3.4", "typescript": "^5.7.2", "vite": "^5.4.11" }
}
```

`frontend/vite.config.ts` — dashboard.html을 같은 document로 주입하는 dev 플러그인:
```ts
import { defineConfig, Plugin } from 'vite';
import react from '@vitejs/plugin-react';
import path from 'path';
import fs from 'fs';

const DASHBOARD_PATH = path.resolve(__dirname, '../output/dashboard.html'); // 실제 산출물 경로로

function extractBetween(html: string, open: string, close: string): string {
  const s = html.indexOf(open), e = html.lastIndexOf(close);
  return s === -1 || e === -1 ? '' : html.slice(s + open.length, e);
}

function injectDashboardPlugin(): Plugin {
  return {
    name: 'inject-dashboard',
    apply: 'serve', // dev 전용 — build에는 절대 안 들어감
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        const pathname = (req.url ?? '/').split('?')[0];
        if (!['/', '/dashboard', '/dashboard.html'].includes(pathname)) return next();
        let raw: string;
        try { raw = fs.readFileSync(DASHBOARD_PATH, 'utf-8'); }
        catch { res.writeHead(503).end(`dashboard.html not found at ${DASHBOARD_PATH}`); return; }
        const composed = `<!DOCTYPE html><html lang="ko"><head>
${extractBetween(raw, '<head>', '</head>')}
</head><body>
${extractBetween(raw, '<body>', '</body>')}
<script type="module" src="/src/agentation-mount.ts"></script>
</body></html>`;
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' }).end(composed);
      });
    },
  };
}

export default defineConfig({ plugins: [react(), injectDashboardPlugin()], server: { port: 5173 } });
```

`frontend/src/agentation-mount.ts` — **`.ts`(JSX 아님)**: react 플러그인 preamble 요구를 피함:
```ts
import React from 'react';
import { createRoot } from 'react-dom/client';
import { Agentation } from 'agentation';

function mount(): void {
  const c = document.createElement('div');
  c.id = '__agentation-root';
  c.setAttribute('data-feedback-toolbar', 'true'); // 툴바 자기주석 방지
  document.body.appendChild(c);
  createRoot(c).render(
    React.createElement(Agentation, { endpoint: 'http://localhost:4747' })
  );
}
document.readyState === 'loading'
  ? document.addEventListener('DOMContentLoaded', mount)
  : mount();
```

실행: `cd frontend && npm i && npm run dev` → `http://localhost:5173` 에서 대시보드 위에 오버레이. **프로덕션 `output/dashboard.html`은 절대 수정 안 함**(file:// 로 그대로 열림).

## 코멘트 수집·환류 (MCP)

오버레이는 코멘트를 agentation 서버(기본 `localhost:4747`)로 보낸다. `mcp__agentation__*`로 수집한다 — **서버가 내는 도구 이름 자체가 `agentation_`으로 시작하므로 전체 이름은 `mcp__agentation__agentation_get_pending` 꼴이다**(agentation-mcp 1.2.0 실측). 접두어를 빼고 쓰면 도구를 못 찾는다:
- `agentation_list_sessions` / `agentation_get_session` — 세션 확인
- `agentation_get_pending` / `agentation_get_all_pending` — 미처리 주석(코멘트) 가져오기
- `agentation_watch_annotations` — 새 주석 대기. **`frontend-engineer`의 도구 목록에는 일부러 넣지 않았다.** 자체 상한이 있어(기본 120초·최대 300초, agentation-mcp 1.2.0 실측) 무한정 멈추지는 않지만, 이 표준은 **수집 타이밍을 사용자 체크포인트에 두는 설계**다 — 오지 않을 피드백을 동기 대기하는 대신 `get_pending` 폴링으로 가져온다. watch가 나은 건 사람 개입 없이 도는 자동 환류 루프인데, 그건 이 스킬이 명시적으로 배제한 범위다(아래 "흐름(lightweight)").
- `agentation_reply` / `agentation_resolve` / `agentation_acknowledge` / `agentation_dismiss` — 응답·처리

### 도구 계약 게이트 — agentation-mcp를 올린 직후 1회 (기기마다)

도구 **이름이 곧 계약**이다. `frontend-engineer`의 frontmatter allowlist가 이 이름들로 걸려 있어, 패키지가 이름을 바꾸면 에이전트가 도구를 통째로 못 쓴다. 버전을 올린 기기는 아래를 통과시킨다(fail-closed, ASCII 출력 — 이유는 `handling-codex-errors`의 스키마 게이트와 같다).

```sh
printf '%s\n' \
 '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"probe","version":"0"}}}' \
 '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
 '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
 | agentation-mcp server --mcp-only 2>/dev/null \
 | python3 -c '
import sys, json
NEED = {"agentation_get_pending","agentation_get_all_pending","agentation_get_session",
        "agentation_list_sessions","agentation_reply","agentation_resolve",
        "agentation_acknowledge","agentation_dismiss"}
for line in sys.stdin:
    try: d = json.loads(line)
    except ValueError: continue
    tools = (d.get("result") or {}).get("tools")
    if not tools: continue
    missing = sorted(NEED - {t["name"] for t in tools})
    if missing:
        print("AGENTATION GATE FAIL: missing tools:", missing); sys.exit(1)
    print("AGENTATION GATE OK"); sys.exit(0)
sys.exit("AGENTATION GATE FAIL: no tool list returned")
'
```

`--mcp-only`를 쓰는 이유: 그냥 `server`로 띄우면 HTTP 4747도 함께 열려, 이미 오버레이 서버가 돌고 있는 기기에서 포트가 충돌한다. 게이트는 도구 목록만 보면 된다.

FAIL이면 이 스킬의 도구 이름 목록과 `frontend-engineer`의 frontmatter를 새 이름으로 함께 고친 뒤 `mirror push`한다.

**흐름(lightweight)**: 오버레이로 코멘트 수집 → `get_pending`으로 가져와 **사용자에게 정리해 보여줌** → 사용자 검토 → 코멘트 반영해 산출물 **수동 갱신** → `resolve`. 자동 환류·룰엔진·이상탐지 등으로 키우지 않는다(단순·직관 우선, out-of-scope).

## 체크리스트
- [ ] iframe 안 씀 (오버레이·콘텐츠 같은 document)
- [ ] 프로덕션 산출 HTML엔 agentation 미포함 (dev 래퍼에만)
- [ ] `agentation-mount.ts`는 `.ts` (JSX 아님)
- [ ] 코멘트 수집 후 사용자에게 정리해 보여주고 수동 환류
