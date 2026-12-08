#!/usr/bin/env python3
"""열어 둔 Claude Code 세션을 닫고 같은 자리 (tmux pane · Herdr 터미널) 에서 같은 인자 + --resume 으로 다시 연다.

usage: restart.py [--all] [--only NAME]... [--prefix NAME]... [--dry-run] [--timeout SEC]

- 대상: ~/.claude/sessions/<pid>.json 에 적힌 살아 있는 interactive 세션 중 tmux pane 이나 Herdr 터미널에 있는 것.
  기본은 실행 중인 버전이 설치된 버전 (`claude --version`) 과 다른 세션만, --all 이면 전부.
  --only (이름이 같은 세션) · --prefix (이름이 NAME 이거나 NAME- 로 시작하는 세션 — 한 세션과 그 하위 세션) 로 고르면
  버전과 상관없이 고른 세션 전부다.
- 닫기: 세션 상태가 idle 일 때만 닫는다 (busy · waiting 은 턴이 끝날 때까지 기다린다). --timeout 을 넘기면 남은 세션은 두고 끝낸다.
  이 명령을 부른 세션 (조상 claude) 은 맨 마지막에 닫는다. 이름이 '<자기 이름>-' 로 시작하는 대상이 아직 닫히지 않은 세션은
  그 세션들이 닫힌 뒤에 닫는다 (child-session 손자 → 조율 하위 세션 → 메인 순) — 다시 열린 부모가 아직 닫히지 않은 옛 하위 세션을 다시 떴다고 읽지 않게.
- 기록: 닫기 전에 세션 ID · cwd · 실행 인자 · 넘길 환경 변수 · 자리를 상태 폴더의 plan.json 에 적는다 (도중에 끊겨도 손으로 다시 열 수 있게).
- 실행: 계획을 출력한 뒤 새 프로세스 세션으로 떼어 낸 일꾼이 닫기·다시 열기를 한다 (부른 세션이 닫혀도 계속 돈다). 진행은 log 파일에.
- 다시 열기: tmux 는 닫기 전에 pane 에 remain-on-exit 를 걸고 respawn-pane 으로 같은 pane 에 다시 띄운다.
  Herdr 는 claude 가 끝난 뒤 터미널에 남은 셸에 hc send 로 명령을 친다.
- 이어가기: 상태 폴더의 pause/<세션 이름>.md (멈춘 지점 기록, 이름이 없으면 세션 ID) 가 있는 세션만 그 기록을 이번 실행 폴더로 옮기고
  기록 경로를 담은 이어가기 지시 (references/resume-prompt.txt) 를 첫 프롬프트로 넘긴다. 기록이 없는 세션은 프롬프트 없이 연다.

출력: 대상 목록과 상태 폴더 경로. 종료코드: 0 시작함 (또는 dry-run) · 1 대상 없음 · 2 인자 오류
"""
import argparse
import ctypes
import ctypes.util
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

SESSIONS_DIR = Path.home() / ".claude" / "sessions"
STATE_ROOT = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "claude-sessions"
# 닫기 전에 세션마다 남기는 멈춘 지점 기록 (<세션 이름>.md) — 있으면 다시 열 때 이어가기 지시를 넘긴다
PAUSE_DIR = STATE_ROOT / "pause"
RESUME_PROMPT_FILE = Path(__file__).resolve().parent.parent / "references" / "resume-prompt.txt"
POLL_SECONDS = 2
EXIT_WAIT_SECONDS = 15
REOPEN_WAIT_SECONDS = 60
# 세션 상태 (~/.claude/sessions/<pid>.json 의 status). idle 일 때만 닫는다 — 나머지는 닫으면 일을 잃는다
WAIT_REASONS = {
    "busy": "턴 · 백그라운드 서브에이전트가 끝나길",  # 서브에이전트가 도는 동안은 턴을 끝낸 뒤에도 busy 다
    "shell": "백그라운드 작업 (닫으면 함께 끝남) 이 끝나길",
    "waiting": "사용자 답 (권한·질문) 을",
}
LONG_WAIT_STATUSES = {"shell", "waiting"}

# 값을 하나 받는 플래그
VALUE_FLAGS = {
    "-n", "--name", "--settings", "--append-system-prompt", "--append-system-prompt-file", "--system-prompt",
    "--system-prompt-file", "--model", "--permission-mode", "--agent", "--agents", "--effort", "--fallback-model",
    "--setting-sources", "--session-id", "--debug-file", "--output-format", "--input-format", "--json-schema",
    "--max-budget-usd", "--autocompact", "--permission-prompts", "--remote-control-session-name-prefix",
    "--environment", "--system-prompt-snapshot", "--plugin-dir", "--plugin-url",
}
# 값을 여러 개 받는 플래그 (다음 '-' 로 시작하는 인자까지)
VARIADIC_FLAGS = {
    "--add-dir", "--allowedTools", "--allowed-tools", "--disallowedTools", "--disallowed-tools", "--mcp-config",
    "--betas", "--file", "--tools",
}
# 값을 받을 수도 있는 플래그
OPTIONAL_VALUE_FLAGS = {
    "-r", "--resume", "-d", "--debug", "--remote-control", "--cloud", "--from-pr", "--prompt-suggestions",
    "--teleport", "-w", "--worktree",
}
# 다시 열 때 버리는 플래그 — 대화를 고르거나 새로 만드는 것 (다시 열 때는 --resume <세션 ID> 하나로 정한다)
DROPPED_FLAGS = {
    "-r", "--resume", "-c", "--continue", "--session-id", "--fork-session", "--from-pr", "--teleport", "--cloud",
    "-w", "--worktree", "--tmux", "--bg", "--background", "-p", "--print",
}
# 실행 인자와 함께 넘기는 환경 변수 — claude 를 띄운 쪽이 명령 앞에 붙인 것 (zsh 함수 등). claude 가 자기 자식에게 주는 값은 뺀다
CARRIED_ENV = re.compile(r"^(CLAUDE_|ANTHROPIC_)")
NOT_CARRIED_ENV = {
    "CLAUDECODE", "CLAUDE_PID", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION",
    "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_PROJECT_DIR", "CLAUDE_ENV_FILE", "CLAUDE_PLUGIN_ROOT",
}
# 접두사와 상관없이 넘기는 환경 변수 — child-session spawn.sh 가 자식에 넘기는 세션 링크와 세션 구조 (깊이 · 조율 여부 · 메인 이름).
# respawn-pane 은 띄울 때 준 값을 물려주지 않는다 — 세션 구조가 빠지면 다시 연 조율 하위 세션이 하위 세션을 띄우지 못한다
CARRIED_ENV_NAMES = {"STATUSLINE_LINK_URL", "CHILD_SESSION_DEPTH", "CHILD_SESSION_COORDINATOR", "CHILD_SESSION_MAIN"}
# 아직 닫지 않은 대상의 상태
OPEN_STATES = ("pending", "waiting")


def log(message):
    print(f"{datetime.now():%H:%M:%S} {message}", flush=True)


def run(args, check=False):
    return subprocess.run(args, capture_output=True, text=True, check=check)


def readInstalledVersion():
    claudePath = shutil.which("claude")

    if not claudePath:
        return None

    output = run([claudePath, "--version"]).stdout.strip()

    return output.split()[0] if output else None


def readProcArgs(pid):
    """macOS KERN_PROCARGS2 로 실행 인자와 환경 변수를 그대로 읽는다 (ps 출력은 공백이 든 인자를 가르지 못한다)."""
    if sys.platform.startswith("linux"):
        return readLinuxProcArgs(pid)

    libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(0)

    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        return None

    buffer = ctypes.create_string_buffer(size.value)

    if libc.sysctl(mib, 3, buffer, ctypes.byref(size), None, 0) != 0:
        return None

    raw = buffer.raw[:size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    position = raw.index(b"\0", 4)

    while position < len(raw) and raw[position] == 0:
        position += 1

    parts = raw[position:].split(b"\0")
    texts = [part.decode("utf-8", "replace") for part in parts]
    argv = texts[:argc]
    env = {}

    for text in texts[argc:]:
        if not text:
            break

        key, _, value = text.partition("=")
        env[key] = value

    return argv, env


def readLinuxProcArgs(pid):
    try:
        argv = Path(f"/proc/{pid}/cmdline").read_bytes().decode("utf-8", "replace").split("\0")[:-1]
        envText = Path(f"/proc/{pid}/environ").read_bytes().decode("utf-8", "replace")
    except OSError:
        return None

    env = dict(item.partition("=")[::2] for item in envText.split("\0") if "=" in item)

    return argv, env


def buildResumeArgs(argv):
    """원래 실행 인자에서 첫 지시 (-- 뒤 · 위치 인자) 와 대화를 고르는 플래그를 빼고 claude 뒤에 붙일 인자를 돌려준다."""
    kept = []
    index = 1

    while index < len(argv):
        token = argv[index]
        index += 1

        if token == "--":
            break

        if not token.startswith("-"):
            continue  # 첫 지시 (위치 인자)

        flag = token.split("=", 1)[0]
        values = []

        if "=" not in token and flag in VALUE_FLAGS and index < len(argv):
            values = [argv[index]]
            index += 1
        elif "=" not in token and flag in VARIADIC_FLAGS:
            while index < len(argv) and not argv[index].startswith("-"):
                values.append(argv[index])
                index += 1
        elif "=" not in token and flag in OPTIONAL_VALUE_FLAGS and index < len(argv) and not argv[index].startswith("-"):
            values = [argv[index]]
            index += 1

        if flag not in DROPPED_FLAGS:
            kept += [token] + values

    return kept


def isCarriedEnv(key):
    if key in CARRIED_ENV_NAMES:
        return True

    return CARRIED_ENV.match(key) is not None and key not in NOT_CARRIED_ENV


def pickCarriedEnv(env):
    return {key: value for key, value in env.items() if isCarriedEnv(key)}


def matchesPrefix(name, prefixes):
    """이름이 접두사와 같거나 '<접두사>-' 로 시작하는지 — 한 세션과 그 하위 세션 (child-session 이름은 <부모>-<접미사>)."""
    return any(name == prefix or name.startswith(f"{prefix}-") for prefix in prefixes)


def isPicked(name, args):
    """--only · --prefix 로 고른 세션인지. 둘 다 없으면 모두 고른 것으로 본다."""
    if not args.only and not args.prefix:
        return True

    return name in args.only or matchesPrefix(name, args.prefix)


def isDescendantName(name, ancestorName):
    """child-session 이름은 <부모>-<접미사> 라 하위 세션 · 그 하위 세션은 '<부모 이름>-' 로 시작한다."""
    return name.startswith(f"{ancestorName}-")


def countDescendants(target, targets):
    return sum(isDescendantName(other["name"], target["name"]) for other in targets)


def isOpenDescendant(other, target):
    """other 가 target 의 하위 세션이고 아직 닫지 않았는지. 이 명령을 부른 세션은 늘 맨 마지막이라 기다리지 않는다 (서로 기다리지 않게)."""
    if other["self"] or other["state"] not in OPEN_STATES:
        return False

    return isDescendantName(other["name"], target["name"])


def hasOpenDescendant(target, targets):
    """이름이 '<이 세션 이름>-' 로 시작하는 대상 가운데 아직 닫지 않은 것이 있는지."""
    return any(isOpenDescendant(other, target) for other in targets)


def orderTargets(targets):
    """닫는 순서 — 하위 세션이 적은 (깊은) 세션부터, 이 명령을 부른 세션은 맨 마지막."""
    return sorted(targets, key=lambda target: (target["self"], countDescendants(target, targets)))


def recordNameOf(info):
    """멈춘 지점 기록의 파일 이름 — 세션 이름 (claude -n), 없으면 세션 ID."""
    return info.get("name") or info["sessionId"]


def pauseRecordPath(recordName):
    return PAUSE_DIR / f"{recordName}.md"


def findPauseRecord(recordName):
    record = pauseRecordPath(recordName)

    return str(record) if record.is_file() else None


def movePauseRecord(recordName, stateDir):
    """멈춘 지점 기록을 이번 실행 폴더로 옮겨 새 경로를 돌려준다 — 다음 실행 때 옛 기록이 지시로 넘어가지 않게. 없으면 None."""
    record = pauseRecordPath(recordName)

    if not record.is_file():
        return None

    destination = stateDir / "pause" / record.name
    destination.parent.mkdir(parents=True, exist_ok=True)
    record.replace(destination)

    return str(destination)


def buildResumePrompt(recordPath):
    """이어가기 지시 — references 의 지시문에 기록 경로를 넣고 한 줄로 편다."""
    template = " ".join(RESUME_PROMPT_FILE.read_text().split())

    return template.replace("{record}", recordPath)


def isAlive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True

    return True


def readSessionFile(pid):
    try:
        return json.loads((SESSIONS_DIR / f"{pid}.json").read_text())
    except (OSError, ValueError):
        return None


def listTmuxPanes():
    if not shutil.which("tmux"):
        return {}

    output = run(["tmux", "list-panes", "-a", "-F", "#{pane_id} #{pane_pid}"]).stdout

    return {line.split()[0]: int(line.split()[1]) for line in output.splitlines() if len(line.split()) == 2}


def readParentPid(pid):
    output = run(["ps", "-o", "ppid=", "-p", str(pid)]).stdout.strip()

    return int(output) if output.isdigit() else None


def isDescendant(pid, ancestorPid):
    depth = 0

    while pid and pid > 1 and depth < 20:
        if pid == ancestorPid:
            return True

        pid = readParentPid(pid)
        depth += 1

    return False


def findOwnClaudePid():
    """이 명령을 부른 claude 세션 — $CLAUDE_PID, 없으면 조상 프로세스에서 이름이 claude 인 것."""
    pid = os.environ.get("CLAUDE_PID", "")

    if pid.isdigit() and isAlive(int(pid)):
        return int(pid)

    pid = os.getppid()
    depth = 0

    while pid and pid > 1 and depth < 20:
        command = run(["ps", "-o", "comm=", "-p", str(pid)]).stdout.strip()

        if os.path.basename(command) == "claude":
            return pid

        pid = readParentPid(pid)
        depth += 1

    return None


def locateSession(info, env, panes):
    """세션이 떠 있는 자리 — tmux pane 이나 Herdr 터미널. 둘 다 아니면 None (Remote Control 로만 붙은 세션 등)."""
    pid = info["pid"]
    tmuxPane = (info.get("tmux") or "").rpartition(".")[2]

    if tmuxPane in panes and isDescendant(pid, panes[tmuxPane]):
        return {"kind": "tmux", "pane": tmuxPane}

    terminal = env.get("HC_TERMINAL_ID")

    if terminal and shutil.which("hc"):
        detail = run(["hc", "get", terminal, "--json"]).stdout

        try:
            foreground = json.loads(detail).get("foreground") or {}
        except ValueError:
            foreground = {}

        # spawn.sh 로 띄운 터미널은 foreground 가 claude 를 감싼 sh 다
        if foreground.get("pid") and isDescendant(pid, foreground["pid"]):
            return {"kind": "herdr", "terminal": terminal}

    return None


def collectSessions(args, installedVersion, ownPid):
    panes = listTmuxPanes()
    # 이름으로 고른 세션은 버전과 상관없이 대상이다 — 규칙 · 플러그인 갱신만 적용할 때도 고른 세션을 다시 열게
    checksVersion = not (args.all or args.only or args.prefix)
    targets = []
    skipped = []

    for path in sorted(SESSIONS_DIR.glob("*.json")):
        info = readSessionFile(path.stem)

        if not info or info.get("kind") != "interactive" or not isAlive(info.get("pid", 0)):
            continue

        name = info.get("name") or info["sessionId"][:8]

        if not isPicked(name, args):
            continue

        if checksVersion and info.get("version") == installedVersion:
            skipped.append(f"{name} (이미 {installedVersion})")
            continue

        procArgs = readProcArgs(info["pid"])

        if not procArgs:
            skipped.append(f"{name} (실행 인자를 읽지 못함)")
            continue

        argv, env = procArgs
        place = locateSession(info, env, panes)

        if not place:
            skipped.append(f"{name} (pane·Herdr 터미널 없음)")
            continue

        targets.append({
            "pid": info["pid"],
            "name": name,
            "sessionId": info["sessionId"],
            "cwd": info["cwd"],
            "version": info.get("version"),
            "argv": argv,
            "resumeArgs": buildResumeArgs(argv),
            "env": pickCarriedEnv(env),
            "place": place,
            "self": info["pid"] == ownPid,
            "recordName": recordNameOf(info),
            "pauseRecord": findPauseRecord(recordNameOf(info)),
            "state": "pending",
        })
        targets[-1]["command"] = buildCommand(targets[-1], info["sessionId"])

    return orderTargets(targets), skipped


def buildCommand(target, sessionId):
    envPrefix = ["env"] + [f"{key}={value}" for key, value in sorted(target["env"].items())] if target["env"] else []
    # 값을 여러 개 받는 플래그 (--add-dir 등) 가 지시를 먹지 않게 -- 로 끊는다
    prompt = ["--", buildResumePrompt(target["pauseRecord"])] if target.get("pauseRecord") else []

    return shlex.join(envPrefix + ["claude", "--resume", sessionId] + target["resumeArgs"] + prompt)


def savePlan(planPath, plan):
    temporary = planPath.with_suffix(".tmp")
    temporary.write_text(json.dumps(plan, ensure_ascii=False, indent=2))
    temporary.replace(planPath)


def describe(target):
    place = target["place"]
    where = f"tmux {place['pane']}" if place["kind"] == "tmux" else f"herdr {place['terminal']}"
    selfMark = " (이 명령을 부른 세션 — 맨 마지막)" if target["self"] else ""
    status = readStatus(target)
    waitMark = f" · 지금 {status} — {WAIT_REASONS.get(status, '상태가 idle 이 되길')} 기다린 뒤 닫음" if status != "idle" and not target["self"] else ""

    return f"{target['name']} · {target['version']} · {where} · {target['sessionId']}{selfMark}{waitMark}"


def describeRecord(target):
    if target.get("pauseRecord"):
        return f"멈춘 지점 기록 있음 — 이어가기 지시를 넘김: {target['pauseRecord']}"

    return f"멈춘 지점 기록 없음 — 지시 없이 엶 ({pauseRecordPath(target['recordName'])})"


def waitForExit(pid):
    deadline = time.time() + EXIT_WAIT_SECONDS

    while time.time() < deadline:
        if not isAlive(pid):
            return True

        time.sleep(0.2)

    os.kill(pid, signal.SIGKILL)
    time.sleep(0.5)

    return not isAlive(pid)


def findReopened(sessionId, oldPid):
    """같은 세션 ID 로 새로 뜬 claude 의 pid."""
    for path in SESSIONS_DIR.glob("*.json"):
        info = readSessionFile(path.stem)

        if info and info.get("sessionId") == sessionId and info.get("pid") != oldPid and isAlive(info.get("pid", 0)):
            return info

    return None


def restartTarget(target, planPath, plan):
    info = readSessionFile(target["pid"]) or {}
    sessionId = info.get("sessionId") or target["sessionId"]  # /clear 등으로 바뀌었으면 지금 값
    target["sessionId"] = sessionId
    target["command"] = buildCommand(target, sessionId)
    target["state"] = "closing"
    savePlan(planPath, plan)
    place = target["place"]
    shell = os.environ.get("SHELL", "/bin/zsh")

    if place["kind"] == "tmux":
        # claude 가 끝나며 pane 이 닫히지 않게 (claude 를 바로 실행한 pane) 잡아 두고 같은 pane 에 다시 띄운다
        run(["tmux", "set-option", "-p", "-t", place["pane"], "remain-on-exit", "on"])

    os.kill(target["pid"], signal.SIGTERM)

    if not waitForExit(target["pid"]):
        target["state"] = "failed: 종료되지 않음"
        return

    # 닫힌 뒤에 기록을 옮기고 그 경로로 지시를 만든다 (닫히기 전에 세션이 기록을 고쳐 써도 마지막 것을 넘기게)
    target["pauseRecord"] = movePauseRecord(target["recordName"], planPath.parent)
    target["command"] = buildCommand(target, sessionId)
    savePlan(planPath, plan)

    if place["kind"] == "tmux":
        result = run(["tmux", "respawn-pane", "-k", "-t", place["pane"], "-c", target["cwd"],
                      f"{target['command']}; exec {shlex.quote(shell)}"])
        run(["tmux", "set-option", "-p", "-u", "-t", place["pane"], "remain-on-exit"])
    else:
        time.sleep(1)  # claude 가 끝난 뒤 셸 프롬프트가 뜰 때까지
        result = run(["hc", "send", "--force", place["terminal"], f"cd {shlex.quote(target['cwd'])} && {target['command']}"])

    if result.returncode != 0:
        target["state"] = f"failed: 다시 열지 못함 — {result.stderr.strip()}"
        return

    deadline = time.time() + REOPEN_WAIT_SECONDS

    while time.time() < deadline:
        reopened = findReopened(sessionId, target["pid"])

        if reopened:
            target["state"] = "reopened"
            target["newPid"] = reopened["pid"]
            target["newVersion"] = reopened.get("version")
            return

        time.sleep(1)

    target["state"] = "failed: 다시 연 세션이 보이지 않음"


def readStatus(target):
    return (readSessionFile(target["pid"]) or {}).get("status")


def work(planPath):
    plan = json.loads(planPath.read_text())
    deadline = time.time() + plan["timeout"]
    log(f"시작 — 대상 {len(plan['targets'])}개, 제한 {plan['timeout']}초")

    while time.time() < deadline:
        pending = [target for target in plan["targets"] if target["state"] in OPEN_STATES]

        if not pending:
            break

        # 이 명령을 부른 세션은 곧 끝날 턴 (busy) 이 남은 다른 세션이 없을 때 닫는다 —
        # 백그라운드 작업 (shell) · 사용자 답 (waiting) 을 기다리는 세션 때문에 몇 시간씩 묶이지 않게
        busyOthers = [target for target in pending if not target["self"] and readStatus(target) not in LONG_WAIT_STATUSES]

        for target in pending:
            if target["self"] and busyOthers:
                continue

            # 하위 세션이 남아 있으면 그 세션들이 닫히고 다시 열린 뒤에 닫는다
            if not target["self"] and hasOpenDescendant(target, plan["targets"]):
                continue

            if not isAlive(target["pid"]):
                target["state"] = "skipped: 이미 종료됨"
                log(f"{target['name']}: 이미 종료돼 다시 열지 않음")
                continue

            status = readStatus(target)

            if status != "idle":
                if target.get("lastStatus") != status:
                    log(f"{target['name']}: {status} — {WAIT_REASONS.get(status, '상태가 idle 이 되길')} 기다림")

                target["state"] = "waiting"
                target["lastStatus"] = status
                continue

            log(f"{target['name']}: 닫고 다시 엶")
            restartTarget(target, planPath, plan)
            log(f"{target['name']}: {target['state']}{' · ' + str(target.get('newVersion')) if target.get('newVersion') else ''}")

        savePlan(planPath, plan)
        time.sleep(POLL_SECONDS)

    for target in plan["targets"]:
        if target["state"] in OPEN_STATES:
            target["state"] = f"skipped: 제한 시간 넘음 ({target.get('lastStatus')})"
            log(f"{target['name']}: 제한 시간 안에 {target.get('lastStatus')} 가 끝나지 않아 두었음 — 손으로 다시 열려면 닫은 뒤: "
                f"{buildCommand(target, target['sessionId'])}")

    savePlan(planPath, plan)
    reopened = sum(target["state"] == "reopened" for target in plan["targets"])
    log(f"끝 — 다시 엶 {reopened}/{len(plan['targets'])}")


def startWorker(planPath, logPath):
    """새 프로세스 세션으로 떼어 낸다 — 이 명령을 부른 세션이 닫혀도 일꾼은 남는다."""
    with open(logPath, "a") as logFile:
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "--work", str(planPath)],
                         stdin=subprocess.DEVNULL, stdout=logFile, stderr=subprocess.STDOUT, start_new_session=True)


def parseArgs():
    parser = argparse.ArgumentParser(description="Claude Code 세션을 닫고 같은 자리에서 resume 으로 다시 연다")
    parser.add_argument("--all", action="store_true", help="버전과 상관없이 전부")
    parser.add_argument("--only", action="append", default=[], metavar="NAME",
                        help="이 이름의 세션만, 버전과 상관없이 (여러 번)")
    parser.add_argument("--prefix", action="append", default=[], metavar="NAME",
                        help="이름이 NAME 이거나 NAME- 로 시작하는 세션 (한 세션과 그 하위 세션), 버전과 상관없이 (여러 번)")
    parser.add_argument("--dry-run", action="store_true", help="대상과 다시 열 명령만 출력")
    parser.add_argument("--timeout", type=int, default=3600, help="세션이 idle 이 되길 기다리는 최대 초 (기본 3600)")
    parser.add_argument("--work", metavar="PLAN", help=argparse.SUPPRESS)

    return parser.parse_args()


def main():
    args = parseArgs()

    if args.work:
        work(Path(args.work))
        return 0

    installedVersion = readInstalledVersion()

    if not installedVersion:
        print("claude 를 PATH 에서 찾지 못했습니다", file=sys.stderr)
        return 2

    targets, skipped = collectSessions(args, installedVersion, findOwnClaudePid())
    print(f"설치된 버전: {installedVersion}")

    for line in skipped:
        print(f"  두는 세션: {line}")

    if not targets:
        print("다시 열 세션이 없습니다")
        return 1

    for target in targets:
        print(f"  다시 열 세션: {describe(target)}")

        print(f"    {describeRecord(target)}")

        if args.dry_run:
            print(f"    {buildCommand(target, target['sessionId'])}")

    if args.dry_run:
        return 0

    stateDir = STATE_ROOT / f"restart-{datetime.now():%Y%m%d-%H%M%S}"
    stateDir.mkdir(parents=True, exist_ok=True)
    planPath = stateDir / "plan.json"
    logPath = stateDir / "log"
    savePlan(planPath, {"installedVersion": installedVersion, "timeout": args.timeout, "targets": targets})
    startWorker(planPath, logPath)
    print(f"시작했습니다 — idle 인 세션부터 닫고 다시 엽니다. 진행: {logPath} · 기록: {planPath}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
