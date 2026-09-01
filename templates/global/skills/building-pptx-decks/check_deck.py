#!/usr/bin/env python3
"""장표 서식 하드룰 기계 검사 (building-pptx-decks §A-8).

렌더보다 먼저 돌린다. 여기서 잡히는 위반은 전부 파일을 열기 전엔 안 보이고
렌더해야 드러나는 종류라, 눈으로 확인하기 전에 걸러내는 것이 목적이다.

하드룰은 **신규·수정 도형에만** 적용되므로, 기존 덱을 수정할 때는
--only-slides 로 손댄 장에 한정한다. 전체를 걸면 기존 위반이 전부 잡힌다.

사용:
    python3 check_deck.py deck.pptx --sizes 9,10,11,12
    python3 check_deck.py deck.pptx --sizes 9,10,11,12 --only-slides 3,4
    python3 check_deck.py deck.pptx --banned docs/deck-profile.md   # 프로필 '## 금기어' 절의 표현이 본문에 있으면 위반 (전체 장)
    python3 check_deck.py --banned docs/deck-profile.md --text spec.md  # 마크다운·텍스트 문안도 같은 파서로 검사
종료 코드: 위반 있으면 1. 프로필·'## 금기어' 절이 없으면 2 (설정 오류는 조용히 통과시키지 않는다).
"""
import argparse
import sys

from lxml import etree
from pptx import Presentation

A_NS = "http://schemas.openxmlformats.org/drawingml/2006/main"


def walk(shapes):
    """그룹 안의 도형까지 재귀 순회. 그룹을 안 펴면 위반이 통째로 빠진다."""
    for sh in shapes:
        inner = getattr(sh, "shapes", None)
        if inner is not None:
            yield from walk(inner)
        else:
            yield sh


def is_textbox(el):
    """<p:cNvSpPr txBox="1"> = add_textbox 로 만든 텍스트 전용 도형."""
    return any(
        c.get("txBox") == "1" for c in el.iter() if c.tag.endswith("}cNvSpPr")
    )


def bbox(sh):
    try:
        if sh.left is None or sh.width is None:
            return None
        return (sh.left, sh.top, sh.left + sh.width, sh.top + sh.height)
    except (AttributeError, TypeError):
        return None


def intersects(a, b):
    return a and b and a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]


def load_banned(profile_path):
    """덱 프로필의 '## 금기어' 절에서 검사 대상 표현을 뽑는다 (structuring-consulting-logic §C-1).

    줄 형식: `- <표현> — <사유> / 대체: <대체어>`. 첫 ' — ' 앞이 표현이다.
    사용자가 명시적으로 금지한 말은 산문 규칙만으로는 재발을 못 막았으므로 여기서 기계로 잡는다.
    """
    banned, in_section, found = [], False, False
    try:
        fh = open(profile_path, encoding="utf-8")
    except OSError as e:
        _die(f"덱 프로필을 열 수 없음: {e}")
    with fh:
        for line in fh:
            if line.startswith("## "):
                # 제목이 정확히 '## 금기어'일 때만. 부분일치로 하면 "## 워딩 원칙 (금기어 검사 밖)" 같은
                # 절이 딸려 들어와 원칙 문장이 통째로 금기어가 된다(실제로 났던 오탐).
                in_section = line.strip() == "## 금기어"
                found = found or in_section
                continue
            if in_section and line.startswith("- "):
                term = line[2:].split(" — ", 1)[0].strip().strip("`")
                if term:
                    banned.append(term)
    if not found:
        _die(f"{profile_path}에 '## 금기어' 절이 없음")
    return banned


def _die(msg):
    """설정 오류(프로필 없음·절 없음)는 위반(1)과 구분해 2로 시끄럽게 끝낸다 — 조용한 통과가 가장 위험하다."""
    print(f"! {msg} — 금기어 검사 불가 (exit 2)")
    sys.exit(2)


def scan_text_file(path, banned):
    """마크다운·텍스트 문안 검사. pptx 와 같은 금기어 목록·같은 부분일치 규칙을 쓴다."""
    violations = []
    with open(path, encoding="utf-8") as fh:
        for no, line in enumerate(fh, start=1):
            for term in banned:
                if term in line:
                    violations.append((no, "금기어", f"'{term}' ← {line.strip()[:40]}"))
    return violations


def audit(path, allowed_sizes, only_slides, banned=()):
    violations = []   # 하드 위반 — 종료 코드 1
    warnings = []     # 인벤토리 경고 — 새 크기 도입 알림, 종료 코드에 영향 없음
    prs = Presentation(path)

    checked = 0
    for idx, slide in enumerate(prs.slides, start=1):
        # 금기어는 손댄 장이 아니라 전달물 전체가 위험 범위라 --only-slides 와 무관하게 본다.
        if banned:
            for sh in walk(slide.shapes):
                text = "".join(t.text or "" for t in sh._element.iter(f"{{{A_NS}}}t")).strip()
                for term in banned:
                    if term in text:
                        violations.append((idx, "금기어", f"{sh.name}: '{term}' ← {text[:30]}"))
        if only_slides and idx not in only_slides:
            continue
        checked += 1

        items = []
        for sh in walk(slide.shapes):
            el = sh._element
            xml = etree.tostring(el)
            text = "".join(t.text or "" for t in el.iter(f"{{{A_NS}}}t")).strip()
            items.append(
                {
                    "name": getattr(sh, "shape_name", None) or sh.name,
                    "text": text,
                    "textbox": is_textbox(el),
                    # solidFill/blipFill 이 있으면 '채운 도형' — 글상자를 얹는 바탕이 된다
                    "filled": b"<a:solidFill" in xml or b"blipFill" in xml,
                    "box": bbox(sh),
                }
            )

            if b"outerShdw" in xml:
                violations.append((idx, "그림자", f"{sh.name}: outerShdw"))

            if is_textbox(el) and text:
                violations.append((idx, "글상자", f"{sh.name}: {text[:30]}"))

            # defRPr(문단 기본 서식)에 박힌 크기도 실제로 렌더되므로 같이 본다.
            for rpr in list(el.iter(f"{{{A_NS}}}rPr")) + list(el.iter(f"{{{A_NS}}}defRPr")):
                sz = rpr.get("sz")
                if not sz:
                    continue
                pt = int(sz) / 100
                # 반포인트는 상황과 무관하게 위반. 크기 '집합'은 역할(본문/제목/거버닝)에
                # 따라 달라지므로 하드 위반이 아니라 인벤토리 경고로만 보고한다.
                if pt != int(pt):
                    violations.append(
                        (idx, "반포인트", f"{sh.name}: {pt:g}pt")
                    )
                elif allowed_sizes and pt not in allowed_sizes:
                    warnings.append((idx, pt, sh.name))

        # 가장 심한 형태: 텍스트 글상자가 채움 도형 위에 얹힌 것.
        # 단순 bbox 교차는 의도적 겹침(배지+제목 등)까지 잡아 노이즈가 크므로
        # '글상자 ∩ 채움 도형' 으로 좁힌다 (실측: 6~21쌍 → 1~19건으로 판별력 확보).
        for it in items:
            if not (it["textbox"] and it["text"]):
                continue
            for other in items:
                if other is it or other["textbox"] or not other["filled"]:
                    continue
                if intersects(it["box"], other["box"]):
                    violations.append(
                        (idx, "얹힘", f"{it['name']} 위 {other['name']}")
                    )
                    break

    # 검사한 장이 0이면 --only-slides 번호가 틀린 것 — 성공처럼 보이지 않게 드러낸다.
    print(f"검사 대상 {checked}장 / 전체 {len(prs.slides._sldIdLst)}장" + (f" · 금기어 {len(banned)}개 (전체 장 검사)" if banned else ""))
    return violations, warnings


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("pptx", nargs="?", help="검사할 .pptx (--text 만 쓸 때는 생략)")
    ap.add_argument("--sizes", help="덱 프로필의 허용 폰트 크기, 쉼표 구분 (예: 9,10,11,12)")
    ap.add_argument("--only-slides", help="검사할 슬라이드 번호, 쉼표 구분 (신규·수정한 장만)")
    ap.add_argument("--banned", help="덱 프로필 경로 — '## 금기어' 절의 표현을 본문에서 찾으면 위반")
    ap.add_argument("--text", help="pptx 대신 검사할 마크다운·텍스트 파일 (--banned 필수)")
    args = ap.parse_args()
    if not args.pptx and not args.text:
        ap.error("pptx 경로 또는 --text 가 필요합니다")
    if args.text and not args.banned:
        ap.error("--text 는 --banned 와 함께 씁니다")

    sizes = {float(s) for s in args.sizes.split(",")} if args.sizes else set()
    only = {int(s) for s in args.only_slides.split(",")} if args.only_slides else set()

    banned = load_banned(args.banned) if args.banned else []

    if args.text:
        rows = scan_text_file(args.text, banned)
        print(f"금기어 {len(banned)}개로 {args.text} 검사")
        if not rows:
            print("✓ 금기어 없음")
            return 0
        print(f"\n✗ 금기어 {len(rows)}건")
        for no, _, detail in rows:
            print(f"    L{no}  {detail}")
        return 1

    violations, warnings = audit(args.pptx, sizes, only, banned)

    if warnings:
        # 역할(제목·거버닝 등)에 따라 본문 집합 밖 크기를 쓰는 것은 정상이다.
        # 다만 조용히 늘어나면 크기가 난립하므로 인벤토리로 드러내 확인받는다.
        inv = sorted({pt for _, pt, _ in warnings})
        print(f"! 본문 집합 밖 크기 {len(warnings)}건: {', '.join(f'{p:g}pt' for p in inv)}")
        for slide, pt, name in warnings[:5]:
            print(f"    s{slide}  {name}: {pt:g}pt")
        if len(warnings) > 5:
            print(f"    … 외 {len(warnings) - 5}건")
        print("  → 제목·거버닝 등 역할이 다르면 정상입니다. 새로 도입한 크기면 덱 프로필에 추가하세요.")

    if not violations:
        print("✓ 하드룰 위반 없음")
        return 0

    by_kind = {}
    for slide, kind, detail in violations:
        by_kind.setdefault(kind, []).append((slide, detail))
    for kind, rows in by_kind.items():
        print(f"\n✗ {kind} {len(rows)}건")
        for slide, detail in rows[:10]:
            print(f"    s{slide}  {detail}")
        if len(rows) > 10:
            print(f"    … 외 {len(rows) - 10}건")
    print(f"\n총 {len(violations)}건")
    return 1


if __name__ == "__main__":
    sys.exit(main())
