---
name: building-html-dashboards
description: self-contained 인터랙티브 HTML 대시보드/리포트를 만들 때 사용. 외부 의존 0·단일 파일·더블클릭으로 열림. Plotly 임베드, 경량 인터랙티브 테이블, updatemenus 인터랙션 표준 기법.
---

# Self-contained HTML 대시보드 빌드

산출물은 **더블클릭만 하면 열리는 자기완결 HTML 파일** — 인터넷·서버·DB 없이 작동. 자료분석 결과를 비전문가에게 전달하는 기본 형식.

## 핵심 제약
1. **외부 자원 의존 0** — CDN·외부 이미지·API 호출 금지. 전부 인라인.
2. **단일 파일** — `.html` 하나로 끝(같이 보낼 폴더 없음).
3. **크기 관리** — 이메일 첨부 가능하게 작게(보통 ≤5MB).
4. **현대 브라우저**(최근 2년 Chrome/Edge/Safari). IE 호환 무시.

## Plotly 차트 인라인 임베드
첫 차트만 plotly.js 인라인, 이후는 `False`:
```python
import plotly.io as pio
main = pio.to_html(fig_main, include_plotlyjs='inline', full_html=False, div_id='main',
                   config={'displaylogo': False, 'responsive': True})
sub1 = pio.to_html(fig_sub1, include_plotlyjs=False, full_html=False, div_id='sub1')
```
- 용량 크면 `plotly.js full`(~3.5MB) 대신 `basic`(~1.5MB) 사용을 명시.

## 템플릿 주입
jinja2(또는 f-string)로 fragment·데이터·디자인토큰을 단일 HTML에 주입:
```python
html = template.render(title=..., meta=..., chart_main=main, chart_sub1=sub1,
                       table_data_json=json.dumps(rows, ensure_ascii=False))
output_path.write_text(html, encoding='utf-8')
```

## 인터랙티브 테이블
- 행 수가 적으면(수백 행) **순수 JS ~50줄**로 검색·정렬 직접 구현(의존성 0) 권장:
```html
<input id="search" placeholder="검색"><table id="tbl"></table>
<script>const rows = {{ table_data_json | safe }}; /* render + filter on input */</script>
```
- 무거운 기능이 필요하면 DataTables를 **인라인 vendor**(다운로드해 임베드)로. CDN 금지.

## 인터랙션 (Plotly updatemenus)
토글/드롭다운은 서버 없이 클라이언트에서:
```python
fig.update_layout(updatemenus=[dict(type='buttons', buttons=[
    dict(label='A', method='update', args=[{'visible': [True, False]}]),
    dict(label='B', method='update', args=[{'visible': [False, True]}]),
])])
```
(드롭다운은 `type='dropdown'`.)

## 크기·검증
```bash
wc -c output/*.html        # 크기 확인
```
브라우저로 열어 확인(사용자에게 요청): 차트 렌더 · 인터랙션(토글/드롭다운/hover) · 검색·정렬 · **오프라인(DevTools→Network→Offline)에서도 열림**.

## agentation 피드백
프론트 작업에는 `wiring-agentation-feedback` skill로 리뷰 코멘트 수집 오버레이를 함께 붙인다. 단, **오버레이는 dev 프리뷰에만** 얹고 최종 산출 HTML(배포본)엔 포함하지 않는다.
