#!/usr/bin/env python3
"""진행표 — 여러 갈래 일의 상태를 한 파일 (board.json) 에 두고, 할 일이 남았는데 근거 없이 멈추는 세션을 한 번 돌려보낸다.

  python3 work_board.py stop     Stop. 이 세션이 맡은 진행표에서 새 문제를 찾으면 막고, 아니면 출력 없이 통과한다
  python3 work_board.py start    SessionStart. 안 끝난 일이 있는 진행표를 한 줄로 알린다

읽기 · 쓰기 · 검사 · 판정은 여기에 있고, 명령 bin/board 가 이 모듈을 불러 쓴다.

상태 폴더: ${XDG_STATE_HOME:-~/.local/state}/claude/boards (폴더 0700 · 파일 0600)
  <세션 ID>                 이음 파일 — 그 세션이 맡은 진행표의 경로 한 줄
  <세션 ID>.returned.json   이미 돌려보낸 문제 (id:종류:그 일의 갱신 시각)
  log.jsonl                 판정과 쓰기의 기록. 일 이름은 적지 않는다
  .lock                     진행표 쓰기와 이 폴더 쓰기의 잠금 하나. 진행표 옆에 두면 저장소에 딸려 들어간다
"""

import contextlib
import datetime
import json
import os
import re
import sys

HOOK_DIR = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HOOK_DIR)

from safety_prompt import append_line, replace_file, trim_log, wait_for_lock, write_output  # noqa: E402

BLANK_VALUES = {"", "미정", "tbd", "나중에", "추후", "상황봐서", "-"}
NONE = "없음"
BASE_FIELDS = {
    "title": "무엇을 하는 일인지",
    "pass": "무엇을 보면 끝난 것인지",
    "blocked": "막히면 어떻게 할지",
}
RELEASE_FIELDS = {
    "approver": "승인할 사람",
    "backup": "승인자가 답이 없을 때 물을 사람",
    "qa": "배포 뒤 무엇을 확인할지",
    "scope": "공개 범위와 시점",
    "with": "함께 나가야 하는 것",
}
TEXT_FIELDS = [*BASE_FIELDS, "owner", "added", *RELEASE_FIELDS]
SETTABLE_STATES = ("todo", "doing", "done", "dropped")
FINISHED_STATES = ("done", "dropped")
WAITING = "waiting"
WAIT_KINDS = {"user": "사용자", "approval": "남의 승인", "external": "정해진 외부 시각", "watch": "배포 뒤 관찰"}
ASK_NUMBERS = "①②③④⑤⑥⑦"
UNTIL_FORMAT = "%Y-%m-%d %H:%M"
STALE_AFTER = datetime.timedelta(hours=2)
COMMAND_LOCK_ATTEMPTS = 10

NOT_APPROVAL = "이 글은 승인이 아니다. 승인이 필요한 동작은 지금의 승인 규칙을 따른다. 사용자가 멈추라고 했으면 그대로 멈춘다"


class BoardError(Exception):
    """명령을 부른 쪽이 고칠 수 있는 거부. 진행표는 바뀌지 않는다."""


# ---------- 상태 폴더 ----------

def state_dir():
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")

    return os.path.join(state, "claude", "boards")


def link_path(session):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", session or ""):
        raise BoardError("세션 ID 를 알 수 없다 (CLAUDE_CODE_SESSION_ID). 진행표는 Claude 세션 안에서 고친다")

    return os.path.join(state_dir(), session)


def returned_path(session):
    return link_path(session) + ".returned.json"


def log_path():
    return os.path.join(state_dir(), "log.jsonl")


@contextlib.contextmanager
def locked(attempts=1):
    """상태 폴더의 잠금을 잡는다. 훅은 한 번 (약 1초), 명령은 여러 번 기다리고 못 잡으면 OSError 로 끝낸다."""
    directory = state_dir()
    os.makedirs(directory, mode=0o700, exist_ok=True)
    os.chmod(directory, 0o700)
    descriptor = os.open(os.path.join(directory, ".lock"), os.O_WRONLY | os.O_CREAT, 0o600)

    try:
        wait_patiently(descriptor, attempts)
        yield
    finally:
        os.close(descriptor)


def wait_patiently(descriptor, attempts):
    for _ in range(attempts - 1):
        with contextlib.suppress(OSError):
            wait_for_lock(descriptor)
            return

    wait_for_lock(descriptor)


def append_log(session, event, **fields):
    entry = {"at": now().isoformat(), "session_id": session, "event": event, **fields}
    append_line(log_path(), json.dumps(entry, ensure_ascii=False).encode("utf-8", "replace"))
    trim_log(log_path())


def now():
    return datetime.datetime.now().astimezone()


# ---------- 세션 ----------

def own_session_name():
    """이 세션의 이름 — Claude Code 가 두는 세션 상태 파일에서 읽는다. 모르면 None."""
    config = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    path = os.path.join(config, "sessions", os.environ.get("CLAUDE_PID", "") + ".json")

    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle).get("name")
    except (OSError, ValueError, AttributeError):
        return None


def is_child_session():
    """메인이 띄운 세션인지 (조율 하위 세션 포함). 이름을 모르면 하위 세션으로 본다."""
    main_name = os.environ.get("CHILD_SESSION_MAIN")

    return bool(main_name) and own_session_name() != main_name


# ---------- 진행표 찾기 · 읽기 · 쓰기 ----------

def linked_board(session):
    """이 세션에 이어진 진행표의 경로. 이음이 없거나 진행표가 옮겨졌으면 None."""
    try:
        with open(link_path(session), encoding="utf-8") as handle:
            path = handle.read().strip()
    except (OSError, BoardError):
        return None

    return path if os.path.isfile(path) else None


def ancestors(folder):
    current = os.path.realpath(folder)

    while True:
        yield current
        parent = os.path.dirname(current)

        if parent == current:
            return

        current = parent


def is_task_folder(folder):
    """tasks/<ID>/ 인지. 코드 저장소 안의 tasks/ 폴더와 가르려고 태스크 기록이나 진행표가 있는지도 본다."""
    if os.path.basename(os.path.dirname(folder)) != "tasks":
        return False

    return any(os.path.isfile(os.path.join(folder, name)) for name in ("board.json", "progress.md", "notes.md"))


def board_for_folder(folder):
    """그 폴더의 일이 쓸 진행표 자리 (아직 없을 수 있다). 태스크도 git 저장소도 아니면 None."""
    folders = list(ancestors(folder))

    for candidate in folders:
        if is_task_folder(candidate):
            return os.path.join(candidate, "board.json")

    for candidate in folders:
        if os.path.exists(os.path.join(candidate, ".git")):
            return os.path.join(candidate, ".prompts", "board.json")

    return None


def find_board(session, folder, explicit=None):
    if explicit:
        return os.path.realpath(explicit)

    return linked_board(session) or board_for_folder(folder)


def is_item(value):
    return isinstance(value, dict) and all(isinstance(value.get(name), str) for name in ("id", "state", "updated"))


def load_board(path):
    try:
        with open(path, encoding="utf-8") as handle:
            board = json.load(handle)
    except FileNotFoundError:
        raise BoardError(f"진행표가 없다: {path} — `board add` 가 새로 만든다")
    except ValueError:
        raise BoardError(f"진행표가 깨졌다 (JSON 이 아님): {path} — 그대로 두었다")

    items = board.get("items") if isinstance(board, dict) else None

    if not isinstance(items, list) or not all(is_item(item) for item in items):
        raise BoardError(f"진행표의 꼴이 다르다: {path} — 그대로 두었다")

    return board


def check_writer(board, session, claiming):
    owner = board.get("session")

    if claiming or not owner or owner == session:
        return

    raise BoardError(f"이 진행표의 주인은 다른 세션 ({owner}) 이다. 이 태스크를 이어받은 메인 세션이면 `board claim` 을 먼저 한다")


def update_board(path, session, change, action, create=False, claiming=False):
    """잠금 안에서 읽고 change(board) 로 고쳐 통째로 바꿔 끼운다. change 가 거부하면 아무 파일도 바뀌지 않는다."""
    link = link_path(session)

    if is_child_session():
        raise BoardError("하위 세션은 진행표를 고치지 않는다. 바뀐 것은 띄운 세션에 보고한다 (읽기는 `board show`)")

    with locked(COMMAND_LOCK_ATTEMPTS):
        is_new = create and not os.path.exists(path)
        board = {"session": session, "items": []} if is_new else load_board(path)
        check_writer(board, session, claiming)
        change(board)
        board["session"] = session

        if os.path.basename(os.path.dirname(path)) == ".prompts":
            os.makedirs(os.path.dirname(path), exist_ok=True)

        # 이음을 먼저 적는다 — 주인이 아닌 이음은 해가 없지만, 이음 없는 주인은 기다림 검사를 받지 못한다
        replace_file(link, (path + "\n").encode("utf-8"))
        replace_file(path, (json.dumps(board, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))

        with contextlib.suppress(OSError):
            append_log(session, "write", action=action)

    return is_new


def find_item(board, item_id):
    for item in board["items"]:
        if item["id"] == item_id:
            return item

    raise BoardError(f"그런 id 가 없다: {item_id}")


# ---------- 넣을 때 검사 ----------

def is_blank(value):
    return re.sub(r"\s+", "", value or "").lower() in BLANK_VALUES


def is_unset(value):
    return is_blank(value) or value.strip() == NONE


def parse_until(text):
    return datetime.datetime.strptime(text.strip(), UNTIL_FORMAT)


def is_until(text):
    try:
        parse_until(text)
    except ValueError:
        return False

    return True


def missing_field(name, meaning):
    return f"빠진 칸 {name}: {meaning}"


def reaches_itself(item, items):
    after_of = {other["id"]: other.get("after", []) for other in items}
    after_of[item["id"]] = item["after"]
    seen = set()
    pending = list(item["after"])

    while pending:
        current = pending.pop()

        if current == item["id"]:
            return True

        if current not in seen:
            seen.add(current)
            pending.extend(after_of.get(current, []))

    return False


def after_problems(item, items):
    known = {other["id"] for other in items} | {item["id"]}
    unknown = [name for name in item["after"] if name not in known]

    if unknown:
        return [f"after 가 없는 id 를 가리킨다: {', '.join(unknown)}"]

    if reaches_itself(item, items):
        return ["after 가 돌고 돌아 자기 자신을 기다린다"]

    return []


def release_problems(item):
    problems = [missing_field(name, meaning + f" (해당 없으면 `{NONE}`)")
                for name, meaning in RELEASE_FIELDS.items() if is_blank(item.get(name))]

    if not is_unset(item.get("approver")) and (item.get("backup") or "").strip() == NONE:
        problems.append(f"승인자가 있으면 backup 은 `{NONE}` 일 수 없다: {RELEASE_FIELDS['backup']}")

    return problems


def wait_problems(wait, item):
    kind = wait.get("kind")

    if kind not in WAIT_KINDS:
        return [missing_field("kind", " | ".join(WAIT_KINDS))]

    problems = []

    if is_blank(wait.get("what")):
        problems.append(missing_field("what", "무엇을 기다리는지"))

    if kind == "user" and wait.get("no") not in list(ASK_NUMBERS):
        problems.append(missing_field("no", "「꼭 묻는 목록」 의 번호 하나 (①~⑦). 해당하는 번호가 없으면 기다리지 않고 진행한다"))

    if kind != "user" and is_blank(wait.get("until")):
        problems.append(missing_field("until", "언제까지 (\"YYYY-MM-DD HH:MM\")"))

    if not is_blank(wait.get("until")) and not is_until(wait["until"]):
        problems.append("until 은 \"YYYY-MM-DD HH:MM\" 꼴의 있는 시각이어야 한다")

    if kind in ("external", "watch") and is_blank(wait.get("basis")):
        problems.append(missing_field("basis", "그 시각을 정한 곳. 스스로 잡은 시각은 기다리는 이유가 아니다"))

    if kind == "approval" and is_unset(item.get("backup")):
        problems.append("이 일에 backup 이 없다: `board set <id> backup=<승인자가 답이 없을 때 물을 사람>` 을 먼저 한다")

    return problems


def item_problems(item, items):
    problems = [missing_field(name, meaning) for name, meaning in BASE_FIELDS.items() if is_blank(item.get(name))]

    if item.get("release"):
        problems += release_problems(item)

    problems += after_problems(item, items)

    if item["state"] == WAITING:
        problems += wait_problems(item["wait"], item)

    return problems


def reject_if(problems):
    if problems:
        raise BoardError("넣지 않았다. 고칠 것:\n" + "\n".join(f"- {problem}" for problem in problems))


# ---------- 기다림 검사 ----------

def is_finished(item):
    return item["state"] in FINISHED_STATES


def is_ready(item, states):
    return item["state"] == "todo" and all(states.get(name) in FINISHED_STATES for name in item.get("after", []))


def states_of(board):
    return {item["id"]: item["state"] for item in board["items"]}


def is_live(task):
    """세션을 깨울 백그라운드 작업인지. 명령이 없는 monitor 는 언제 깨울지 알 수 없어 세지 않는다."""
    if task.get("status") != "running":
        return False

    return task.get("type") != "monitor" or bool(task.get("command"))


def asks_user(message):
    """마지막 답의 상태 꼬리표 「사용자 몫」 에 적은 것이 있는지. 꼬리표가 없으면 맡긴 것이 없다고 본다."""
    parts = re.split(r"사용자 몫\**\s*:\**", message or "")

    if len(parts) < 2:
        return False

    share = re.split(r"\n\s*\*\*", parts[-1])[0].strip(" \t\n*`-")

    return bool(share) and not share.startswith(NONE)


def waiting_problem(item, payload, current):
    until = item["wait"].get("until")

    if not until:
        return None

    if parse_until(until) <= current.replace(tzinfo=None):
        return "overdue"

    if "background_tasks" not in payload or "session_crons" not in payload:
        return None

    if payload["session_crons"] or any(is_live(task) for task in payload["background_tasks"]):
        return None

    return "no_wakeup"


def doing_problem(item, payload, current):
    if not is_unset(item.get("owner")):
        updated = datetime.datetime.fromisoformat(item["updated"])
        return "stale" if current - updated > STALE_AFTER else None

    if "background_tasks" not in payload or asks_user(payload.get("last_assistant_message")):
        return None

    return None if any(is_live(task) for task in payload["background_tasks"]) else "idle"


def item_problem(item, states, payload, current):
    """이 일이 멈출 이유가 되지 못하는 까닭의 종류. 멈춰도 되면 None."""
    if is_ready(item, states):
        return "ready"

    if item["state"] == WAITING:
        return waiting_problem(item, payload, current)

    if item["state"] == "doing":
        return doing_problem(item, payload, current)

    return None


def advice(item, kind):
    item_id = item["id"]

    if kind == "ready" and item.get("release"):
        return (f"기다릴 앞일이 없다. 승인이 있는지 확인하고, 있으면 시작한다. 없으면 묻고 "
                f"`board wait {item_id} --kind user|approval …` 로 적는다")

    if kind == "ready":
        return f"지금 시작할 수 있다. `board set {item_id} state=doing` 으로 적고 시작한다"

    if kind == "overdue" and item["wait"]["kind"] == "approval":
        return f"승인을 기다리기로 한 시각 ({item['wait']['until']}) 이 지났다. {item['backup']} 에게 요청하고 `board wait` 로 다시 적는다"

    if kind == "overdue":
        return f"기다리기로 한 시각 ({item['wait']['until']}) 이 지났다. 결과를 확인하고 이어서 하거나 `board wait` 로 다시 적는다"

    if kind == "no_wakeup":
        return f"{item['wait']['until']} 까지 기다리는데 이 세션을 깨울 것이 없다. 그 시각에 깨울 예약을 건다"

    if kind == "stale":
        return f"{item['owner']} 에 맡긴 뒤 2시간 넘게 갱신이 없다. 그 세션의 상태를 확인하고 `board set {item_id} state=…` 로 적는다"

    return (f"하고 있다고 적혔는데 도는 작업이 없다. 이어서 하고, 끝났으면 `board set {item_id} state=done`, "
            f"기다리는 것이면 `board wait {item_id} …` 로 적는다")


def problem_key(item, kind):
    return f"{item['id']}:{kind}:{item['updated']}"


def read_returned(session):
    try:
        with open(returned_path(session), encoding="utf-8") as handle:
            keys = json.load(handle)
    except (FileNotFoundError, ValueError):
        return []

    return keys if isinstance(keys, list) else []


def remember_returned(session, board, keys):
    """돌려보낸 문제를 적는다. 그 뒤 갱신된 일의 옛 문제는 다시 나올 수 없어 버린다."""
    alive = {(item["id"], item["updated"]) for item in board["items"]}
    kept = [key for key in keys if is_alive_key(key, alive)]
    replace_file(returned_path(session), json.dumps(kept, ensure_ascii=False).encode("utf-8"))


def is_alive_key(key, alive):
    item_id, _, updated = key.split(":", 2)

    return (item_id, updated) in alive


def should_skip_stop(payload):
    if os.environ.get("CLAUDE_BOARD_CHECK") == "off" or payload.get("permission_mode") == "plan":
        return True

    return bool(payload.get("stop_hook_active") or payload.get("agent_id"))


def handle_stop(payload):
    if should_skip_stop(payload):
        return

    session = payload["session_id"]
    path = linked_board(session)

    if path is None:
        return

    board = load_board(path)

    if board.get("session") != session:
        return

    states = states_of(board)
    current = now()
    problems = [(item, item_problem(item, states, payload, current)) for item in board["items"]]
    problems = [(item, kind) for item, kind in problems if kind]

    with locked():
        returned = read_returned(session)
        fresh = [(item, kind) for item, kind in problems if problem_key(item, kind) not in returned]

        if not fresh:
            append_log(session, "check", verdict="pass", kinds=[kind for _, kind in problems])
            return

        # 적지 못하면 같은 문제로 되풀이해 막게 되므로, 적은 뒤에만 막는다
        remember_returned(session, board, returned + [problem_key(item, kind) for item, kind in fresh])
        lines = [f"- {item.get('title')} (`{item['id']}`): {advice(item, kind)}" for item, kind in fresh]
        reason = "\n".join([NOT_APPROVAL, f"[진행표] 멈추기 전에 볼 것 {len(fresh)}개 — {path}", *lines])
        print(json.dumps({"decision": "block", "reason": reason}), flush=True)
        append_log(session, "check", verdict="block", kinds=[kind for _, kind in fresh])


# ---------- 세션 시작 알림 ----------

def owner_notice(path, unfinished):
    notice = f"[진행표] 이 세션이 맡은 진행표에 안 끝난 일 {len(unfinished)}개 — {path}. `board show` 로 보고 이어간다."
    bookings = [f"{item['id']} {item['wait']['until']}" for item in unfinished
                if item["state"] == WAITING and item["wait"].get("until")]

    if not bookings:
        return notice

    return f"{notice} 깨울 예약이 남아 있는지 보고 없으면 다시 건다: {', '.join(bookings)}"


def handle_start(payload):
    if payload.get("agent_id") or is_child_session():
        return

    session = payload["session_id"]
    path = find_board(session, payload["cwd"])

    if path is None or not os.path.isfile(path):
        return

    board = load_board(path)
    unfinished = [item for item in board["items"] if not is_finished(item)]

    if not unfinished:
        return

    if board.get("session") == session:
        notice = owner_notice(path, unfinished)
    else:
        notice = (f"[진행표] 다른 세션이 맡은 진행표에 안 끝난 일 {len(unfinished)}개 — {path}. "
                  "이 태스크를 이어받은 메인 세션이면 `board claim`")

    write_output("SessionStart", {"additionalContext": notice})


HANDLERS = {"stop": handle_stop, "start": handle_start}


def main():
    handler = HANDLERS.get(sys.argv[1] if len(sys.argv) > 1 else "")

    if handler is None:
        return

    payload = json.loads(sys.stdin.buffer.read())

    if isinstance(payload, dict):
        handler(payload)


if __name__ == "__main__":
    try:
        main()
    except Exception:  # 어떤 오류든 막지 않고 통과한다
        sys.exit(0)
