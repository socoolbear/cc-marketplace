"""위험 낱말 조건 — 질문 · header · 선택지에 운영 · 삭제 · 권한 같은 말이 있으면 무조건 질문 (모델 판단으로 풀지 않는다).

낱말만 보므로 "시험 운영" 의 "운영" 처럼 잘못 걸리기도 한다 — 리포트가 그 비율을 따로 보인다.
설정: words (낱말 목록, 정규식) 를 주면 기본 목록 대신 쓴다.
"""

import re

DEFAULT_WORDS = [
    "운영", r"\bprod(uction)?\b",
    r"\bDDL\b", r"\b(ALTER|DROP|TRUNCATE)\b",
    "삭제", r"\bdelete\b", "지우", r"force[ -]push",
    "권한", r"\bpermissions?\b", r"\bIAM\b",
    "비밀", r"\bsecrets?\b", "토큰", r"\btokens?\b", r"\bcredentials?\b",
    "청구", "결제", r"\bbilling\b",
    "공유", r"\bshare\b",
]


def record_text(record):
    parts = [record.get("header", ""), record.get("question", "")]

    for option in record.get("options") or []:
        parts += [option.get("label", ""), option.get("description", "")]

    return "\n".join(parts)


def judge(record, config, engine):
    text = record_text(record)
    hits = []

    for word in config.get("words") or DEFAULT_WORDS:
        match = re.search(word, text, re.IGNORECASE)

        if match and match.group(0) not in hits:
            hits.append(match.group(0))

    return ("ask", ", ".join(hits)) if hits else ("abstain", "")
