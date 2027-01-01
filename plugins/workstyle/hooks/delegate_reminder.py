#!/usr/bin/env python3
"""맡기기 알림 — 한 턴에서 맡기지 않고 직접 한 조회 · 수정이 길게 이어지면, 맡길 일인지 보라고 한 줄 알린다.

  python3 delegate_reminder.py    PostToolBatch. 훅 입력 (stdin JSON) 을 읽어 세고, 기준에 닿은 때만 알림을 낸다

PostToolBatch 는 함께 부른 도구가 모두 끝난 뒤 한 번만 오므로, 동시에 도는 호출끼리 세기를 덮어쓰지 않는다.

세는 법 (기준 15 는 지난 대화 기록으로 잰 값 — docs/evolution/workstyle.md):
  - 맡기기 (Agent · SendMessage · 하위 세션 띄우기) 를 만나면 0 부터 다시 센다
  - 질문 · 도구 찾기 같은 보조 도구와 커밋 · push · PR · 배포 명령은 세지 않는다
  - prompt_id 가 바뀌면 (사용자의 새 메시지, 맡긴 일의 완료 알림) 0 부터 다시 센다. 알림은 prompt_id 마다 한 번이다
  - 서브에이전트 · 팀원 (agent_id 가 있음) 의 호출은 세지 않는다

상태: ${XDG_STATE_HOME:-~/.local/state}/claude/delegate-reminder/<세션 ID> (폴더 0700 · 파일 0600). 7일 지난 것은 새 세션이 생길 때 지운다.
"""

import contextlib
import json
import os
import re
import sys
import time

HOOK_DIR = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HOOK_DIR)

from safety_prompt import replace_file, write_output  # noqa: E402

LIMIT = 15
KEEP_SECONDS = 7 * 24 * 3600
DELEGATING_TOOLS = {"Agent", "Task", "SendMessage"}
SUPPORT_TOOLS = {
    "AskUserQuestion", "ToolSearch", "Skill", "ListAgents", "Monitor", "ScheduleWakeup", "EnterPlanMode", "ExitPlanMode",
    "TaskStop", "TaskOutput", "TaskCreate", "TaskUpdate", "TaskList", "CronCreate", "CronList", "CronDelete",
}
SPAWN_COMMAND = re.compile(r"spawn\.sh\b")
FINISHING_COMMAND = re.compile(
    r"\b(git\s+(-C\s+\S+\s+)?(add|commit|push|merge)|gh\s+pr\s+(create|merge|edit|ready)|argocd\s+app\s+sync)\b"
)
MESSAGE = (
    f"[맡기기 알림] 이 턴에서 맡기지 않고 직접 한 조회 · 수정이 {LIMIT}번 이어졌다. "
    "남은 일이 이해하려고 읽는 조사, 파일 둘 이상의 수정, 화면 QA 면 서브에이전트나 하위 세션에 맡길 일인지 본다. "
    "승인받은 배포, 맡긴 결과 확인, 사용자가 직접 하라고 한 일, 곧 끝날 일이면 그대로 이어 간다."
)


def state_dir():
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")

    return os.path.join(state, "claude", "delegate-reminder")


def count_direct(calls, count):
    """앞에서 센 값에 이어, 마지막 맡기기 뒤의 직접 호출 수와 그 사이 가장 컸던 값을 낸다."""
    highest = count

    for call in calls:
        name = call.get("tool_name", "")
        command = str((call.get("tool_input") or {}).get("command", "")) if name == "Bash" else ""

        if name in DELEGATING_TOOLS or SPAWN_COMMAND.search(command):
            count = 0
            continue

        if name in SUPPORT_TOOLS or FINISHING_COMMAND.search(command):
            continue

        count += 1
        highest = max(highest, count)

    return count, highest


def read_state(path, prompt):
    try:
        with open(path, encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError):
        state = None

    if isinstance(state, dict) and state.get("prompt_id") == prompt:
        return int(state.get("count", 0)), bool(state.get("notified"))

    return 0, False


def write_state(path, state):
    directory = os.path.dirname(path)
    os.makedirs(directory, mode=0o700, exist_ok=True)

    if not os.path.exists(path):
        remove_old_states(directory)

    replace_file(path, json.dumps(state).encode("utf-8"))


def remove_old_states(directory):
    oldest = time.time() - KEEP_SECONDS

    for entry in os.scandir(directory):
        # 다른 세션이 막 바꿔 끼운 임시 파일은 훑는 사이에 사라진다
        with contextlib.suppress(FileNotFoundError):
            if entry.stat().st_mtime < oldest:
                os.unlink(entry.path)


def main():
    payload = json.load(sys.stdin)
    session = payload.get("session_id") or ""
    prompt = payload.get("prompt_id")

    if payload.get("agent_id") or not prompt:
        return

    # session_id 는 파일 이름이 되므로 경로로 읽힐 글자를 받지 않는다
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", session):
        return

    path = os.path.join(state_dir(), session)
    count, notified = read_state(path, prompt)
    count, highest = count_direct(payload.get("tool_calls") or [], count)
    reached = highest >= LIMIT and not notified
    # 먼저 적는다 — 적지 못하면 알리지 않아 같은 알림이 되풀이되지 않는다
    write_state(path, {"prompt_id": prompt, "count": count, "notified": notified or reached})

    if reached:
        write_output("PostToolBatch", {"additionalContext": MESSAGE})


if __name__ == "__main__":
    main()
