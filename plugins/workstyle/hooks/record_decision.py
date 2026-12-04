#!/usr/bin/env python3
"""결정 질문 기록 훅 — AskUserQuestion 의 질문 · 선택지 · 추천 · 답을 한 줄씩 남긴다.

부르는 쪽은 record-decision.sh (python3 이 없으면 여기까지 오지 않는다). 첫 인자가 이벤트다.

  pre     PreToolUse    — 질문마다 "asked" 줄을 쓰고, 답을 기다리는 표시 (pending) 를 둔다
  post    PostToolUse   — 질문마다 "answered" 줄을 쓰고 pending 을 지운다
  prompt  UserPromptSubmit — pending 이 남아 있으면 (Esc 거절 · 「Chat about this」 는 PostToolUse 가 오지 않는다)
                          대화 기록에서 어느 쪽인지 보고 "declined" 줄을 쓴다. 「Chat about this」 면 이어 쓴 글을
                          500자까지 답으로 남기고, Esc 거절이면 글은 남기지 않는다 (질문과 무관한 글 · 붙여 넣은 값일 수 있다)

기록 위치: cwd 에서 위로 올라가며 taskspace 워크스페이스 (.bares/ 또는 repos.txt, 그리고 tasks/) 를 찾아
<워크스페이스>/.decide/log/<날짜>-<session_id>.jsonl. 없으면 <상태 폴더>/log/. git · 네트워크는 쓰지 않는다.
무엇이 실패해도 조용히 끝난다 (세션을 막지 않는다).
"""

import hashlib
import json
import os
import re
import sys
import time
from datetime import datetime

SCHEMA = 1
CLARIFY_TEXT_MAX = 500
PENDING_STALE_SECONDS = 2 * 24 * 3600
TRANSCRIPT_TAIL_BYTES = 512 * 1024

# ① ~ ⑳ → 1 ~ 20. 「꼭 묻는 목록」 은 ① ~ ⑦ 이지만 번호 자체는 넓게 읽고 판정은 리포트가 한다
CIRCLED = {chr(0x2460 + i): i + 1 for i in range(20)}
RECOMMENDED = re.compile(r"\((recommended|추천)\)|추천안?\s*\)?\s*$", re.IGNORECASE)


def state_dir():
    if os.environ.get("DECIDE_STATE_DIR"):
        return os.environ["DECIDE_STATE_DIR"]

    base = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")

    return os.path.join(base, "decide")


def find_workspace(cwd):
    """위로 올라가며 taskspace 워크스페이스 루트를 찾는다. 코드 repo worktree 안에서 열린 세션도 워크스페이스로 간다"""
    path = os.path.abspath(cwd or ".")

    while True:
        marked = os.path.isdir(os.path.join(path, ".bares")) or os.path.isfile(os.path.join(path, "repos.txt"))

        if marked and os.path.isdir(os.path.join(path, "tasks")):
            return path

        parent = os.path.dirname(path)

        if parent == path:
            return None

        path = parent


def workstyle_hash():
    """설치본 폴더 이름이 커밋 해시다 (workstyle 은 version 을 두지 않는다). 아니면 None"""
    root = os.environ.get("CLAUDE_PLUGIN_ROOT", "")
    name = os.path.basename(os.path.normpath(root)) if root else ""

    return name if re.fullmatch(r"[0-9a-f]{7,40}", name) else None


def ask_number(header):
    text = (header or "").lstrip()

    return CIRCLED.get(text[:1])


def recommended_labels(options):
    return [o.get("label", "") for o in options if RECOMMENDED.search(o.get("label", ""))]


def split_answer(answer, labels, multi):
    """답 글을 (고른 선택지들, 선택지 밖 글들) 로 나눈다. 여러 개 선택은 ", " 로 이어 오므로 쉼표 든 선택지도 맞춰 본다"""
    if answer is None:
        return [], []

    if not multi:
        return ([answer], []) if answer in labels else ([], [answer])

    parts = answer.split(", ")
    chosen, extra = [], []
    i = 0

    while i < len(parts):
        for j in range(len(parts), i, -1):
            candidate = ", ".join(parts[i:j])

            if candidate in labels:
                chosen.append(candidate)
                i = j
                break
        else:
            extra.append(parts[i])
            i += 1

    return chosen, extra


def answer_type(chosen, extra, recommended):
    if not chosen and extra:
        return "own_text"

    if chosen and extra:
        return "mixed"

    if not chosen:
        return "none"

    if not recommended:
        return "no_rec"

    if set(chosen) == set(recommended):
        return "rec"

    return "partial_rec" if set(chosen) & set(recommended) else "other_option"


def now_iso():
    return datetime.now().astimezone().isoformat(timespec="seconds")


def base_record(event, payload, index, question, where):
    options = [{"label": o.get("label", ""), "description": o.get("description", "")} for o in question.get("options") or []]
    text = question.get("question", "")
    root, cwd = where

    return {
        "v": SCHEMA,
        "event": event,
        "ts": now_iso(),
        "session_id": payload.get("session_id"),
        "tool_use_id": payload.get("tool_use_id"),
        "q_index": index,
        "workspace": os.path.basename(root) if root else None,
        "cwd": os.path.relpath(cwd, root) if root else cwd,
        "q_hash": hashlib.sha1(text.encode("utf-8")).hexdigest()[:12],
        "header": question.get("header", ""),
        "ask_no": ask_number(question.get("header")),
        "question": text,
        "options": options,
        "multi": bool(question.get("multiSelect")),
        "recommended": recommended_labels(options),
        "workstyle": workstyle_hash(),
    }


def log_path(root, session_id):
    folder = os.path.join(root, ".decide", "log") if root else os.path.join(state_dir(), "log")
    safe_session = re.sub(r"[^A-Za-z0-9_-]", "_", session_id or "unknown")

    return os.path.join(folder, f"{time.strftime('%Y-%m-%d')}-{safe_session}.jsonl")


def append(path, records):
    if not records:
        return

    os.makedirs(os.path.dirname(path), exist_ok=True)
    data = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in records).encode("utf-8")
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)

    try:
        os.write(fd, data)
    finally:
        os.close(fd)


def pending_path(session_id):
    safe_session = re.sub(r"[^A-Za-z0-9_-]", "_", session_id or "unknown")

    return os.path.join(state_dir(), "pending", f"{safe_session}.json")


def load_pending(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_pending(path, pending):
    if not pending:
        try:
            os.remove(path)
        except OSError:
            pass
        return

    os.makedirs(os.path.dirname(path), exist_ok=True)
    temp = f"{path}.{os.getpid()}"

    with open(temp, "w", encoding="utf-8") as f:
        json.dump(pending, f, ensure_ascii=False)

    os.replace(temp, path)


def drop_stale_pending():
    folder = os.path.join(state_dir(), "pending")

    try:
        names = os.listdir(folder)
    except OSError:
        return

    limit = time.time() - PENDING_STALE_SECONDS

    for name in names:
        path = os.path.join(folder, name)

        try:
            if os.path.getmtime(path) < limit:
                os.remove(path)
        except OSError:
            pass


def questions_of(payload):
    tool_input = payload.get("tool_input") or {}

    return tool_input.get("questions") or []


def on_pre(payload):
    root = find_workspace(payload.get("cwd"))
    where = (root, os.path.abspath(payload.get("cwd") or "."))
    records = [base_record("asked", payload, i, q, where) for i, q in enumerate(questions_of(payload))]

    if not records:
        return

    path = log_path(root, payload.get("session_id"))
    append(path, records)

    drop_stale_pending()
    pending_file = pending_path(payload.get("session_id"))
    pending = load_pending(pending_file)
    pending[payload.get("tool_use_id") or "unknown"] = {"log": path, "records": records}
    save_pending(pending_file, pending)


def on_post(payload):
    root = find_workspace(payload.get("cwd"))
    where = (root, os.path.abspath(payload.get("cwd") or "."))
    response = payload.get("tool_response") if isinstance(payload.get("tool_response"), dict) else {}
    tool_input = payload.get("tool_input") or {}
    answers = response.get("answers") or tool_input.get("answers") or {}
    annotations = response.get("annotations") or tool_input.get("annotations") or {}
    records = []

    for i, question in enumerate(questions_of(payload)):
        record = base_record("answered", payload, i, question, where)
        answer = answers.get(question.get("question", ""))
        labels = [o["label"] for o in record["options"]]
        chosen, extra = split_answer(answer, labels, record["multi"])
        note = (annotations.get(question.get("question", "")) or {}).get("notes")

        record.update({
            "answer": answer,
            "answer_labels": chosen,
            "answer_type": answer_type(chosen, extra, record["recommended"]),
        })

        if note:
            record["notes"] = note

        records.append(record)

    pending_file = pending_path(payload.get("session_id"))
    pending = load_pending(pending_file)
    entry = pending.pop(payload.get("tool_use_id") or "unknown", None)
    path = entry["log"] if entry else log_path(root, payload.get("session_id"))
    append(path, records)
    save_pending(pending_file, pending)


def decline_kind(transcript_path, tool_use_id):
    """대화 기록 끝에서 이 질문의 tool_result 를 찾아 「Chat about this」 (clarify) 인지 Esc 거절 (declined) 인지 본다"""
    try:
        size = os.path.getsize(transcript_path)

        with open(transcript_path, "rb") as f:
            f.seek(max(0, size - TRANSCRIPT_TAIL_BYTES))
            tail = f.read().decode("utf-8", errors="replace")
    except (OSError, TypeError):
        return "declined"

    for line in reversed(tail.splitlines()):
        if tool_use_id not in line or '"tool_result"' not in line:
            continue

        return "clarify" if "clarify these questions" in line else "declined"

    return "declined"


def on_prompt(payload):
    pending_file = pending_path(payload.get("session_id"))
    pending = load_pending(pending_file)

    if not pending:
        return

    prompt = payload.get("prompt") or ""

    for tool_use_id, entry in pending.items():
        kind = decline_kind(payload.get("transcript_path"), tool_use_id)
        records = []

        for asked in entry.get("records", []):
            record = dict(asked, event="declined", ts=now_iso())
            text = prompt[:CLARIFY_TEXT_MAX] if kind == "clarify" else None
            record.update({"answer": text, "answer_labels": [], "answer_type": kind})
            records.append(record)

        append(entry.get("log") or log_path(None, payload.get("session_id")), records)

    save_pending(pending_file, {})


def main():
    event = sys.argv[1] if len(sys.argv) > 1 else ""
    payload = json.load(sys.stdin)

    if event in ("pre", "post") and payload.get("tool_name") not in (None, "AskUserQuestion"):
        return

    {"pre": on_pre, "post": on_post, "prompt": on_prompt}.get(event, lambda _: None)(payload)


if __name__ == "__main__":
    try:
        main()
    except Exception:  # noqa: BLE001 — 기록은 덤이다. 어떤 실패도 세션을 막지 않는다
        pass

    sys.exit(0)
