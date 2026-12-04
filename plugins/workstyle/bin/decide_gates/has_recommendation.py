"""추천 조건 — 하나만 고르는 질문에 추천이 정확히 하나면 자동 찬성 (그 추천으로 정함), 아니면 질문.

자동으로 정할 대상이 있어야 「자동」 이 나오므로, 다른 조건이 모두 판단 보류일 때 바탕이 되는 조건이다.
"""


def judge(record, config, engine):
    recommended = record.get("recommended") or []

    if record.get("multi"):
        return "ask", "여러 개 선택"

    if len(recommended) != 1:
        return "ask", f"추천 {len(recommended)}개"

    return "approve", recommended[0]
