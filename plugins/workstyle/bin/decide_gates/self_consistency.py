"""같은 엔진 n 회 · m 회 일치 조건 (자리만 — 기본 꺼짐).

질문과 선택지만 엔진에 n 번 따로 보여 주고 고른 번호를 받는다. m 번 이상 추천과 같으면 자동 찬성, 아니면 질문.
같은 모델의 일치는 정답을 보장하지 않으므로 (일치해도 틀리는 비율이 큼) 단독으로 쓰지 않고, 싼 갈림 탐지기로만 본다.

  - 리포트에 --engine 을 줄 때만 엔진을 부른다 (오프라인 · 쌓인 기록에만). 아니면 판단 보류
  - 설정: engine (명령, 기본 "claude -p --model haiku"), n (기본 5), m (기본 n), timeout (초, 기본 60)
  - 결과는 <상태 폴더>/cache/self-consistency.jsonl 에 (질문 해시, 선택지 해시, 엔진, n) 으로 남겨 다시 부르지 않는다
  - 지시문은 플러그인 prompts/self-consistency.md
"""

import hashlib
import json
import os
import re
import shlex
import subprocess

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PROMPT_FILE = os.path.join(PLUGIN_ROOT, "prompts", "self-consistency.md")
DEFAULT_ENGINE = "claude -p --model haiku"
RECOMMENDED_MARK = re.compile(r"\s*\((recommended|추천)\)", re.IGNORECASE)


def cache_file():
    base = os.environ.get("DECIDE_STATE_DIR") or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state"), "decide")

    return os.path.join(base, "cache", "self-consistency.jsonl")


def cached_picks(key):
    try:
        with open(cache_file(), encoding="utf-8") as f:
            for line in f:
                entry = json.loads(line)

                if entry.get("key") == key:
                    return entry["picks"]
    except (OSError, ValueError):
        return None

    return None


def remember(key, picks):
    path = cache_file()
    os.makedirs(os.path.dirname(path), exist_ok=True)

    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps({"key": key, "picks": picks}, ensure_ascii=False) + "\n")


def build_prompt(record):
    with open(PROMPT_FILE, encoding="utf-8") as f:
        template = f.read()

    lines = []

    # 추천 표시는 지운다 — 보이면 엔진이 그대로 베낀다
    for number, option in enumerate(record.get("options") or [], start=1):
        label = RECOMMENDED_MARK.sub("", option.get("label", ""))
        lines.append(f"{number}. {label} — {option.get('description', '')}")

    options = "\n".join(lines)

    return template.replace("{{question}}", record.get("question", "")).replace("{{options}}", options)


def ask_engine(command, prompt, timeout):
    result = subprocess.run(shlex.split(command), input=prompt, capture_output=True, text=True, timeout=timeout)
    match = re.search(r"\d+", result.stdout)

    return int(match.group(0)) if match else None


def judge(record, config, engine):
    if not engine:
        return "abstain", "엔진 안 부름 (--engine 없음)"

    recommended = record.get("recommended") or []
    labels = [o.get("label", "") for o in record.get("options") or []]

    if len(recommended) != 1 or record.get("multi"):
        return "abstain", "추천이 하나가 아님"

    command = config.get("engine") or DEFAULT_ENGINE
    count = int(config.get("n", 5))
    needed = int(config.get("m", count))
    # 질문 글이 같아도 선택지가 다르면 다른 질문이다
    options_hash = hashlib.sha1("\n".join(labels).encode("utf-8")).hexdigest()[:12]
    key = f"{record.get('q_hash')}|{options_hash}|{command}|{count}"
    picks = cached_picks(key)

    if picks is None:
        prompt = build_prompt(record)
        picks = [ask_engine(command, prompt, int(config.get("timeout", 60))) for _ in range(count)]
        remember(key, picks)

    target = labels.index(recommended[0]) + 1
    agreed = sum(1 for pick in picks if pick == target)
    evidence = f"{agreed}/{count} 추천과 같음"

    return ("approve", evidence) if agreed >= needed else ("ask", evidence)
