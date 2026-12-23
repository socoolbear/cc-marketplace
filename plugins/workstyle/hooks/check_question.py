"""결정 질문 검사 — ⑤ · ⑥ 질문에 찾아본 근거 세 줄이 없으면 한 번 돌려보낼 이유를 만든다 (record_decision.py 의 pre 가 부른다).

대상은 header 가 ⑤ (구조적 결정) · ⑥ (정책 · 범위 결정) 으로 시작하는 질문뿐이다. 승인 (①②③④⑦) 과 번호 없는 질문은 보지 않는다.
한 번만 막는다: 돌려보낼 때 세션별 표시 파일을 두고, 같은 세션의 바로 다음 질문은 내용과 상관없이 통과시키며 표시를 지운다.
표시를 쓰지 못하면 돌려보내지 않는다 — 표시가 없으면 다음 질문도 막혀 끝없이 되풀이된다.
"""

import os
import re
import time

CHECKED_HEADERS = ("⑤", "⑥")
EVIDENCE_NAMES = ("찾은 곳", "추정한 의도", "못 정한 이유")
# 목록 표시 (-) · 굵은 글씨 (**) 를 둘러도 같은 줄로 본다. 콜론 뒤 글은 같은 줄에 있어야 한다
EVIDENCE_LINES = {name: re.compile(rf"^[ \t>*-]*{name}[ \t*]*[:：][ \t*]*[^\s*]", re.MULTILINE) for name in EVIDENCE_NAMES}
MARK_FRESH_SECONDS = 30 * 60

REASON = """⑤ · ⑥ 질문에 찾아본 근거가 없어 한 번 돌려보냅니다.

빠진 줄:
{missing}

묻기 전에 이 순서로 찾으세요.
1. 원문 · 상위 이슈와 그 안의 링크
2. 전에 한 방식 (코드 · 지난 태스크 기록)
3. Notion · Slack · Jira 등 연결된 도구 검색

찾아서 답이 나오거나, 의도로 정할 수 있고 되돌릴 수 있으면 묻지 말고 정해서 진행하고 턴 끝에 "정한 것: …" 으로 알리세요.
그래도 남으면 question 글에 아래 세 줄을 넣어 다시 물으세요. 찾지 않고 줄만 채우지 마세요.
찾은 곳: <찾아본 곳과 나온 것>
추정한 의도: <요청한 사람이 바란 것으로 보이는 것>
못 정한 이유: <찾아도 정할 수 없는 까닭>"""


def find_missing(questions):
    """근거가 모자란 질문마다 {"q_index", "header", "missing"} 하나"""
    shortages = []

    for i, question in enumerate(questions):
        header = (question.get("header") or "").strip()

        if not header.startswith(CHECKED_HEADERS):
            continue

        text = question.get("question") or ""
        missing = [name for name in EVIDENCE_NAMES if not EVIDENCE_LINES[name].search(text)]

        if missing:
            shortages.append({"q_index": i, "header": header, "missing": missing})

    return shortages


def take_mark(path):
    """바로 앞 질문을 돌려보냈다는 표시를 지우고, 있었으면 True. 오래된 표시는 없던 것으로 본다"""
    try:
        age = time.time() - os.path.getmtime(path)
    except FileNotFoundError:
        return False

    os.remove(path)

    return age < MARK_FRESH_SECONDS


def leave_mark(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)

    with open(path, "w", encoding="utf-8"):
        pass


def check_question(questions, mark_path):
    """돌려보낼 질문이면 모자란 것 목록 (표시를 남긴 뒤), 통과면 빈 목록. 검사하다 난 오류는 모두 통과"""
    try:
        if take_mark(mark_path):
            return []

        shortages = find_missing(questions)

        if shortages:
            leave_mark(mark_path)
    except Exception:  # noqa: BLE001 — 검사가 고장 나도 질문을 막지 않는다
        return []

    return shortages


def deny_output(shortages):
    """PreToolUse 거절 응답"""
    missing = "\n".join(f"- {s['header']}: {' · '.join(s['missing'])}" for s in shortages)

    return {"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": REASON.format(missing=missing),
    }}
