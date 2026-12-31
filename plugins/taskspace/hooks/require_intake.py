"""태스크를 새로 열거나 재개할 때 task-intake 스킬을 거치게 한다.

이 세션에서 task-intake 를 부른 적이 없는데 taskspace 로 new · resume 을 하려 하면 거절한다.
taskspace 워크스페이스 밖, 이미 있는 태스크에 repo 를 더하는 new, TASKSPACE_DIRECT=1 을 붙인 명령은 통과시킨다.
"""
import json
import os
import re
import sys

COMMAND = re.compile(r"taskspace\.sh[\"']?\s+(new|resume)\s+[\"']?([A-Za-z0-9][A-Za-z0-9._-]*)")
OPEN_ARGS = re.compile(r"^\s*(new|resume)\b|새 태스크|태스크\s*(를\s*)?열|재개")
SLASH_INTAKE = re.compile(r"<command-name>/?(taskspace:)?task-intake</command-name>")
REASON = (
    "태스크를 열거나 재개할 때는 taskspace:task-intake 스킬을 먼저 부른다. "
    "그 스킬이 맡을 태스크를 찾거나 재개 · 생성하고 전용 세션에 넘긴다 — 이 세션에서는 수정 · 배포를 이어가지 않는다. "
    "사용자가 폴더 · worktree 만 만들라고 분명히 말한 경우에만 명령 앞에 TASKSPACE_DIRECT=1 을 붙인다."
)


def find_root(start):
    folder = os.environ.get("TASKSPACE_ROOT") or start
    while folder:
        if os.path.isdir(os.path.join(folder, ".bares")) or os.path.isfile(os.path.join(folder, "repos.txt")):
            return folder
        parent = os.path.dirname(folder)
        if parent == folder:
            return None
        folder = parent
    return None


def opens_task(event, root):
    tool_input = event.get("tool_input") or {}

    if event.get("tool_name") == "Skill":
        is_taskspace = tool_input.get("skill") in ("taskspace", "taskspace:taskspace")
        return is_taskspace and bool(OPEN_ARGS.search(str(tool_input.get("args") or "")))

    command = str(tool_input.get("command") or "")

    if "TASKSPACE_DIRECT=1" in command:
        return False

    for action, task_id in COMMAND.findall(command):
        adds_repo = action == "new" and os.path.isdir(os.path.join(root, "tasks", task_id))
        if not adds_repo:
            return True

    return False


def is_intake_call(block):
    if not isinstance(block, dict) or block.get("type") != "tool_use" or block.get("name") != "Skill":
        return False

    return (block.get("input") or {}).get("skill") in ("task-intake", "taskspace:task-intake")


def called_intake(transcript_path):
    with open(transcript_path, encoding="utf-8", errors="ignore") as transcript:
        for line in transcript:
            if "task-intake" not in line:
                continue

            try:
                content = (json.loads(line).get("message") or {}).get("content")
            except ValueError:
                continue

            if isinstance(content, str) and SLASH_INTAKE.search(content):
                return True
            if isinstance(content, list) and any(is_intake_call(block) for block in content):
                return True

    return False


def main():
    event = json.load(sys.stdin)
    root = find_root(event.get("cwd") or os.getcwd())

    if root is None or not opens_task(event, root) or called_intake(event["transcript_path"]):
        return

    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": REASON,
    }}, ensure_ascii=False))


if __name__ == "__main__":
    main()
