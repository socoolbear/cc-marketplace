"""「꼭 묻는 목록」 번호 조건 — header 의 번호 (오프라인 분류가 있으면 그것) 가 ask 목록에 들면 질문.

설정: ask (질문으로 보낼 번호 목록, 기본 ① ② ③ ④ ⑦). ⑤ 구조 · ⑥ 정책 범위는 기본으로 판단 보류 —
그 안에서 되돌릴 수 있는 것이 자동 후보가 될 수 있는지를 보려는 것.
"""

DEFAULT_ASK = [1, 2, 3, 4, 7]


def judge(record, config, engine):
    number = record["ask_no_judged"] if "ask_no_judged" in record else record.get("ask_no")

    if number in (config.get("ask") or DEFAULT_ASK):
        return "ask", f"번호 {number}"

    return "abstain", f"번호 {number}" if number else "번호 없음"
