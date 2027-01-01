#!/usr/bin/env python3
"""열어 둔 Claude Code 세션을 닫고 같은 자리 (tmux pane · Herdr 터미널) 에서 같은 인자 + --resume 으로 다시 연다.

usage: restart.py [--model ALIAS] [--dry-run] [--timeout SEC]
       restart.py (--outdated | --all | --only NAME... | --prefix NAME...) [--model ALIAS] [--dry-run] [--timeout SEC]
       restart.py --prefix NAME --close [--model ALIAS] [--dry-run] [--timeout SEC]
       restart.py --prefix NAME --close --forget (--worktree PATH... | --no-worktree) [--dry-run] [--timeout SEC]
       restart.py --parked
       restart.py --reopen [NAME] [--model ALIAS] [--dry-run] [--timeout SEC]

- 인자 없이: 이 명령을 부른 세션의 묶음만 다룬다. 묶음 이름은 하위 세션이면 $CHILD_SESSION_MAIN, 아니면 부른 세션 이름,
  이름이 없으면 태스크 폴더 (.../tasks/<ID> → task-<ID>). 그 이름으로 닫아 둔 묶음이 있으면 그 묶음을 다시 열고 (--reopen),
  없으면 그 묶음 (--prefix <묶음>) 을 닫았다 다시 연다. 다른 묶음 세션은 잡지 않는다.
- 대상: ~/.claude/sessions/<pid>.json 에 적힌 살아 있는 interactive 세션 중 tmux pane 이나 Herdr 터미널에 있는 것.
  --outdated 는 장비 전체에서 실행 중인 버전이 설치된 버전 (`claude --version`) 과 다른 세션, --all 은 전부.
  --only (이름이 같은 세션) · --prefix (이름이 NAME 이거나 NAME- 로 시작하는 세션 — 한 세션과 그 하위 세션) 로 고르면
  버전과 상관없이 고른 세션 전부다 (--outdated 와 함께 주면 그 가운데 버전이 다른 세션).
- 닫기: 세션 상태가 idle 일 때만 닫는다 (busy · waiting 은 턴이 끝날 때까지 기다린다). --timeout 을 넘기면 남은 세션은 두고 끝낸다.
  이 명령을 부른 세션 (조상 claude) 은 맨 마지막에 닫는다. 이름이 '<자기 이름>-' 로 시작하는 대상이 아직 닫히지 않은 세션은
  그 세션들이 닫힌 뒤에 닫는다 (child-session 손자 → 조율 하위 세션 → 메인 순) — 다시 열린 부모가 아직 닫히지 않은 옛 하위 세션을 다시 떴다고 읽지 않게.
- 기록: 닫기 전에 세션 ID · cwd · 실행 인자 · 넘길 환경 변수 · 자리를 상태 폴더의 plan.json 에 적는다 (도중에 끊겨도 손으로 다시 열 수 있게).
- 실행: 계획을 출력한 뒤 새 프로세스 세션으로 떼어 낸 일꾼이 닫기·다시 열기를 한다 (부른 세션이 닫혀도 계속 돈다). 진행은 log 파일에.
- 다시 열기: tmux 는 닫기 전에 pane 에 remain-on-exit 를 걸고 respawn-pane 으로 같은 pane 에 다시 띄운다.
  window 에 붙여 둔 이름 (자동 이름이 꺼진 것) 은 다시 연 세션이 보인 뒤 되돌린다 — 세션을 띄운 셸 함수가 끝나며 자동 이름을 켜도 셸 이름 (zsh) 이 되지 않게.
  Herdr 는 claude 가 끝난 뒤 터미널에 남은 셸에 hc send 로 명령을 친다.
- 모델 (--model): 고른 세션들의 다시 열 인자의 --model 값을 ALIAS 로 바꾼다 (없으면 붙인다). 주지 않으면 원래 인자 그대로이되,
  Fable 쉼 (fable-paused-until) 이 켜져 있으면 다시 열 때 인자의 --model fable 을 opus 로 바꾼다 (--close 로 닫아 두는 기록은 원래 인자 —
  다시 여는 때의 스위치를 따른다. DeepSeek 으로 붙을 세션 · --model 이 없는 인자는 그대로).
- DeepSeek 모드: 다시 열 인자의 deepseek.json --settings (래퍼가 붙인 것) 를 빼고 지금 스위치 (use-deepseek · CLAUDE_USE_DEEPSEEK) 가
  켜져 있을 때만 다시 붙인다. 래퍼가 합친 임시 파일은 deepseek 키를 뺀 사본으로 바꾸고, 꺼져 있으면 --model deepseek-* 는 opus 로.
- 이어가기: 상태 폴더의 pause/<세션 이름>.md (멈춘 지점 기록, 이름이 없으면 세션 ID) 가 있는 세션만 그 기록을 이번 실행 폴더로 옮기고
  기록 경로를 담은 이어가기 지시 (references/resume-prompt.txt) 를 첫 프롬프트로 넘긴다. 기록이 없는 세션은 프롬프트 없이 연다.
  기록을 쓴 뒤에도 세션이 일했으면 (대화 기록 파일이 기록보다 STALE_RECORD_SECONDS 넘게 뒤에 고쳐짐) 낡은 기록으로 보고
  pause-stale/ 로 옮겨 두며 지시 없이 연다 — 이미 지난 지점으로 돌아가 팀원 · 감시 명령을 다시 띄우지 않게.

닫아 두기 (--close): 같은 대상 · 순서 · 기다림으로 닫되 다시 열지 않는다. 하위 세션 pane 은 닫고 메인 pane 에는 셸과 다시 여는 법을 남긴다.
  상태 폴더의 parked/<묶음 이름>/ 에 bundle.json (세션마다 이름 · 세션 ID · cwd · 다시 열 인자 · 환경 변수 · 부모 · 자리) 과
  pause/ (멈춘 지점 기록) 을 남긴다. tmux 만 (Herdr 세션이 있으면 거절).
끝난 묶음 닫기 (--close --forget): 닫아 둔 묶음 (parked/) 에 남기지 않는다 — 다음 재시작 때 다시 열리지 않는다. 사용자가 이 세션을 정리하라고 했을 때만.
  하위 세션 (환경 변수 CHILD_SESSION_MAIN 이 NAME 인 것) 과 메인이 모두 비었는지 (idle · 커밋 안 한 변경 · 팀원) 먼저 보고, 하나라도 걸리면
  아무것도 닫지 않는다 (종료코드 3). 부른 세션이 답을 마치고 READ_SECONDS 동안 조용하면 다시 확인한 뒤 하위 세션 → 메인 순으로 닫고 pane 도 닫는다.
  그 사이 사용자가 말을 걸거나 걸리는 것이 생기면 닫지 않고 그 pane 에 tmux 알림을 띄운다. Herdr 는 claude 만 끝내고 터미널은 남긴다.
다시 열기 (--reopen): tmux 안에서 메인 → 하위 세션 → 손자 순으로 새 window · pane 을 만들어 --resume 으로 연다
  (닫을 때의 pane 은 없다고 본다). 다 열리면 parked/<묶음 이름>/ 을 이번 실행 폴더 (restart-<시각>/) 로 옮긴다.
  일부만 열렸으면 그대로 두고, 다시 실행하면 이미 떠 있는 세션은 넘어간다.
  이름을 주지 않으면 닫아 둔 묶음 가운데 이미 다 떠 있는 것을 빼고 하나면 그것을, 여럿이면 목록만 찍고 멈춘다 (종료코드 4).
  같은 이름의 세션이 이 명령을 부른 세션이면 막지 않는다 — 일꾼이 부른 세션이 idle 이 되길 기다려 닫고 그 pane 에 그 세션을 연다.
  그 window 의 주인 (메인 · 자기 window) 이면 새 window 로 열 때와 같이 window 이름을 세션 이름으로 붙인다.

출력: 대상 목록과 상태 폴더 경로. 종료코드: 0 시작함 (또는 dry-run) · 1 대상 없음 · 2 인자 오류 ·
3 멈춤 (닫아 둔 같은 이름 · Herdr 세션 · tmux 밖 · 대화 기록 없음 · 같은 이름이 떠 있음 · 일부만 열림 · 묶음 이름을 정하지 못함) ·
4 고를 것 (이름 없는 --reopen 의 후보가 여럿 — 목록을 보고 --reopen NAME 으로 다시)
"""
import argparse
import ctypes
import ctypes.util
import itertools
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
# 닫아 둔 묶음 (--close) — parked/<묶음 이름>/bundle.json · pause/
PARKED_ROOT = STATE_ROOT / "parked"
# 대화 기록 파일 (~/.claude/projects/<프로젝트>/<세션 ID>.jsonl) — 없으면 --resume 으로 열 수 없다
PROJECTS_DIR = Path.home() / ".claude" / "projects"
# 이어가기 지시 · 닫아 둔 묶음을 열 때의 덧붙임 — 둘 다 첫 줄은 여는 문장, 나머지는 본문 (닫아 둔 묶음은 여는 문장을 바꾼다)
RESUME_PROMPT_FILE = Path(__file__).resolve().parent.parent / "references" / "resume-prompt.txt"
REOPEN_NOTE_FILE = Path(__file__).resolve().parent.parent / "references" / "reopen-note.txt"
# 다시 열 때 한 window 에 세션 pane 말고 둘 pane 수 — child-session spawn.sh 와 같다 (더 나누면 폭이 좁아짐)
MAX_SIDE_PANES = 3
EXIT_STOPPED = 3
EXIT_CHOOSE = 4
POLL_SECONDS = 2
EXIT_WAIT_SECONDS = 15
# 멈춘 지점 기록을 쓴 뒤 이만큼 넘게 대화가 이어졌으면 낡은 기록으로 본다 — 기록을 쓰고 [멈춤 완료] · dry-run · 실행까지 몇 분은 걸린다
STALE_RECORD_SECONDS = 600
# 셸 안에서 돈 claude 가 끝난 뒤 셸이 프롬프트를 다시 그릴 때까지
SHELL_PROMPT_SECONDS = 1
REOPEN_WAIT_SECONDS = 60
# 세션 상태 (~/.claude/sessions/<pid>.json 의 status). idle 일 때만 닫는다 — 나머지는 닫으면 일을 잃는다
WAIT_REASONS = {
    "busy": "턴 · 백그라운드 서브에이전트가 끝나길",  # 서브에이전트가 도는 동안은 턴을 끝낸 뒤에도 busy 다
    "shell": "백그라운드 작업 (닫으면 함께 끝남) 이 끝나길",
    "waiting": "사용자 답 (권한·질문) 을",
}
LONG_WAIT_STATUSES = {"shell", "waiting"}
# 끝난 묶음을 닫을 때 (--forget) 사용자가 마지막 답을 읽을 틈 · 닫지 못한 이유를 tmux 알림으로 띄워 두는 시간
READ_SECONDS = 60
NOTICE_MILLISECONDS = 60000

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
# DeepSeek 모드 (dotfiles 의 claude 래퍼 · ds 스위치) — 스위치 파일이 있으면 래퍼가 deepseek.json 을 --settings 로 붙여 띄운다.
# 띄운 뒤의 실행 인자에는 그 --settings 가 남으므로, 다시 열 때는 그 인자를 빼고 지금 스위치가 켜져 있을 때만 다시 붙인다
DEEPSEEK_SWITCH_FILE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "claude" / "use-deepseek"
DEEPSEEK_SETTINGS = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "claude" / "deepseek.json"
# 래퍼가 호출자의 --settings 와 deepseek.json 을 합쳐 TMPDIR 에 만드는 파일의 이름 앞부분 (하루 지나면 래퍼가 지운다)
DEEPSEEK_MERGED_PREFIX = "claude-deepseek-settings."
# 합친 파일에서 deepseek.json 의 키를 뺀 설정 (<세션 ID>.json) — 호출자가 준 다른 설정 (플러그인 켜기 등) 을 살린다
DEEPSEEK_STRIPPED_DIR = STATE_ROOT / "settings-without-deepseek"
DEEPSEEK_FALLBACK_MODEL = "opus"
# Fable 쉼 — 사용자가 Fable 재충전을 기다리며 fable off 로 켜 두는 스위치 파일 (첫 줄: 끝나는 epoch 초).
# child-session spawn.sh 의 fable_paused_until 과 같은 규칙 — 고칠 때 함께
FABLE_PAUSE_FILE = Path(os.environ.get("CLAUDE_FABLE_PAUSE_FILE")
                        or Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "claude" / "fable-paused-until")
FABLE_PAUSE_MODEL = "opus"
# 아직 닫지 않은 대상의 상태
OPEN_STATES = ("pending", "waiting")
# 자리 종류 (닫아 둘 때 적고 다시 열 때 그대로 만든다)
SEAT_LABELS = {"main": "메인 (새 window)", "window": "자기 window", "pane": "{owner} window 의 pane"}


def log(message):
    print(f"{datetime.now():%H:%M:%S} {message}", flush=True)


def run(args, check=False):
    # ps 는 긴 실행 인자를 글자 중간에서 자를 수 있다 — 깨진 바이트로 죽지 않게
    return subprocess.run(args, capture_output=True, text=True, errors="replace", check=check)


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


def makeRunDir():
    """이번 실행 폴더 (restart-<시각>) 를 새로 만든다. 같은 초에 부른 다른 실행이 먼저 만들었으면 -2 · -3 … 을 붙인다 —
    함께 쓰면 plan.json 을 덮어쓰고, 묶음 기록을 옮기지 못한다. 있는지 미리 보지 않고 만들기가 실패하는지로 가려 사이에 틈이 없다."""
    STATE_ROOT.mkdir(parents=True, exist_ok=True)
    baseName = f"restart-{datetime.now():%Y%m%d-%H%M%S}"

    for number in itertools.count(1):
        runDir = STATE_ROOT / (baseName if number == 1 else f"{baseName}-{number}")

        try:
            runDir.mkdir()
        except FileExistsError:
            continue

        return runDir


def movePauseRecord(recordName, stateDir):
    """멈춘 지점 기록을 이번 실행 폴더로 옮겨 새 경로를 돌려준다 — 다음 실행 때 옛 기록이 지시로 넘어가지 않게. 없으면 None."""
    record = pauseRecordPath(recordName)

    if not record.is_file():
        return None

    destination = stateDir / "pause" / record.name
    destination.parent.mkdir(parents=True, exist_ok=True)
    record.replace(destination)

    return str(destination)


def readLastActivity(sessionId):
    """세션의 마지막 활동 시각 — 대화 기록 파일 (~/.claude/projects/*/<세션 ID>.jsonl) 의 수정 시각. 없으면 None."""
    times = [path.stat().st_mtime for path in PROJECTS_DIR.glob(f"*/{sessionId}.jsonl")]

    return max(times) if times else None


def isStaleRecord(recordPath, lastActivity):
    """멈춘 지점 기록을 쓴 뒤에도 세션이 STALE_RECORD_SECONDS 넘게 일했는지."""
    if lastActivity is None:
        return False

    return lastActivity - Path(recordPath).stat().st_mtime > STALE_RECORD_SECONDS


def takePauseRecord(target, stateDir, lastActivity):
    """닫힌 세션의 멈춘 지점 기록을 stateDir 로 옮겨 이어가기 지시에 쓸 경로를 돌려준다. 낡은 기록은 pause-stale/ 로 옮겨
    target["staleRecord"] 에 적고 None (지시 없이 연다 — 이미 지난 지점으로 돌아가지 않게). 기록이 없으면 None."""
    record = pauseRecordPath(target["recordName"])

    if not record.is_file() or not isStaleRecord(record, lastActivity):
        return movePauseRecord(target["recordName"], stateDir)

    destination = stateDir / "pause-stale" / record.name
    destination.parent.mkdir(parents=True, exist_ok=True)
    record.replace(destination)
    target["staleRecord"] = str(destination)
    log(f"{target['name']}: 멈춘 지점 기록을 쓴 뒤에도 세션이 일해 낡은 기록으로 봄 — 이어가기 지시 없이 엶 ({destination})")

    return None


def readPromptParts(path):
    """지시문 파일의 (여는 문장, 본문) — 첫 줄이 여는 문장이고, 각각 한 줄로 편다."""
    opening, _, body = path.read_text().partition("\n")

    return " ".join(opening.split()), " ".join(body.split())


def buildResumePrompt(recordPath, note=None):
    """이어가기 지시 — references 의 지시문에 기록 경로를 넣는다. note (닫아 둔 묶음의 여는 문장, 본문) 가 있으면
    여는 문장을 그것으로 바꾸고 본문을 뒤에 덧붙인다."""
    opening, body = readPromptParts(RESUME_PROMPT_FILE)
    prompt = body.replace("{record}", recordPath)

    if not note:
        return f"{opening} {prompt}"

    return f"{note[0]} {prompt} {note[1]}"


def readReopenNote(closedAt):
    """닫아 둔 묶음을 열 때의 (여는 문장, 본문) — 본문에 닫은 시각을 넣는다 (닫힌 동안의 커밋은 git status 에 나오지 않는다)."""
    opening, body = readPromptParts(REOPEN_NOTE_FILE)

    return opening, body.replace("{closedAt}", closedAt)


def buildReopenCommand(name):
    return f"python3 {shlex.quote(os.path.abspath(__file__))} --reopen {shlex.quote(name)}"


def buildParkedNotice(name):
    """메인이 닫힌 뒤 그 pane 에 남길 안내 — Claude Code 가 찍는 '이 세션만 다시 여는 명령' 을 따르면 메인만 지시 없이 열린다."""
    return "\n".join([
        f"[restart-sessions] 묶음 {name} 을 닫아 두었습니다 (하위 세션 포함). 다시 열기 — 둘 중 하나:",
        f"  1. 이 셸에서: {buildReopenCommand(name)}",
        f"  2. tmux 안의 Claude 세션 (같은 이름 {name} 으로 새로 띄운 세션도 됨) 에서: \"{name} 묶음 다시 열어줘\"",
        "위에 claude --resume … 이 보이면 메인 하나만 이어가기 지시 없이 엽니다 — 쓰지 않습니다.",
    ])


def writeToPane(pane, text):
    """pane 의 터미널에 글을 찍는다 — 셸에 명령을 치지 않으므로 아무것도 실행되지 않는다. 터미널이 없으면 False.
    없는 경로는 만들지 않고 (O_CREAT 없음), 일꾼 (새 프로세스 세션) 이 그 터미널을 제어 터미널로 잡지 않게 O_NOCTTY."""
    tty = tmuxValue(pane, "#{pane_tty}")

    if not tty:
        return False

    try:
        with os.fdopen(os.open(tty, os.O_WRONLY | os.O_APPEND | os.O_NOCTTY), "w") as terminal:
            terminal.write("\r\n" + text.replace("\n", "\r\n") + "\r\n")
    except OSError:
        return False

    return True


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


def findDirtyWorktree(worktrees):
    """닫으면 안 되는 첫 작업 폴더의 사유 — 커밋 안 한 변경이 있거나 확인할 수 없음. 모두 비었으면 None."""
    for worktree in worktrees:
        result = run(["git", "--no-optional-locks", "-C", worktree, "status", "--porcelain"])

        if result.returncode != 0:
            return f"git status 를 확인할 수 없음 ({worktree})"

        if result.stdout.strip():
            return f"커밋 안 한 변경이 있음 ({worktree})"

    return None


def readFlagValue(argv, flag):
    """실행 인자에서 flag 의 값 (값 · = 꼴). 첫 지시 (-- 뒤) 는 보지 않는다. 없으면 None."""
    for index, token in enumerate(argv):
        if token == "--":
            return None

        if token == flag and index + 1 < len(argv):
            return argv[index + 1]

        if token.startswith(f"{flag}="):
            return token.split("=", 1)[1]

    return None


def findTeammateBlocker(sessionId):
    """이 세션이 리드인 팀원이 살아 있거나 있는지 확인할 수 없으면 그 사유. 없으면 None. 팀원은 세션 상태 파일을 쓰지 않고
    실행 인자 (--team-name) 로만 보인다. 리드 (--parent-session-id) 를 알 수 없는 팀원은 이 세션의 것일 수 있다고 본다."""
    listing = run(["ps", "-axww", "-o", "pid=,args="])

    if listing.returncode != 0 or not listing.stdout.strip():
        return "팀원이 있는지 확인할 수 없음"

    for line in listing.stdout.splitlines():
        pid, _, command = line.strip().partition(" ")

        if "--team-name" not in command:
            continue

        procArgs = readProcArgs(int(pid))

        if not procArgs:
            # 막 끝나는 프로세스는 잠깐 살아 있는 채로 인자만 읽히지 않는다
            time.sleep(0.5)
            procArgs = readProcArgs(int(pid))

        if not procArgs and isAlive(int(pid)):
            return "팀원이 있는지 확인할 수 없음"

        if not procArgs or not readFlagValue(procArgs[0], "--team-name"):
            continue

        if readFlagValue(procArgs[0], "--parent-session-id") in (None, sessionId):
            return "팀원이 남아 있음"

    return None


def findWatcherBlocker(pane, seconds):
    """누군가 이 pane 을 띄워 두고 seconds 안에 키를 쳤으면 (읽는 중 · 보내지 않은 초안) 그 사유. 확인할 수 없어도 사유를 낸다.
    client_activity 는 접속 단위라 그 접속이 지금 보는 pane 과 함께 본다."""
    listing = run(["tmux", "list-clients", "-F", "#{pane_id} #{client_activity}"])

    if listing.returncode != 0:
        return "누가 이 pane 을 보고 있는지 확인할 수 없음"

    for line in listing.stdout.splitlines():
        shownPane, _, activity = line.partition(" ")

        if shownPane == pane and time.time() - int(activity or 0) < seconds:
            return "사용자가 이 pane 을 보고 있음"

    return None


def isQuiet(info, seconds):
    """상태가 바뀐 지 seconds 가 지났는지. 시각을 모르면 False."""
    updatedAt = info.get("statusUpdatedAt")

    return bool(updatedAt) and time.time() - updatedAt / 1000 >= seconds


def findCloseBlocker(info, worktrees):
    """끝난 세션을 지금 닫으면 안 되는 사유. 없으면 None. child-session 의 close-session.py 도 쓴다."""
    status = info.get("status")

    if status != "idle":
        return f"{status} — {WAIT_REASONS.get(status, '상태가 idle 이 되길')} 기다림"

    return findTeammateBlocker(info["sessionId"]) or findDirtyWorktree(worktrees)


def taskBundleName(cwd):
    """태스크 폴더 (.../tasks/<ID>, 그 아래 포함) 의 세션 이름 task-<ID> — taskspace 가 태스크 세션에 붙이는 이름. 아니면 None."""
    parts = Path(cwd).parts

    for index, part in enumerate(parts[:-1]):
        if part == "tasks":
            return f"task-{parts[index + 1]}"

    return None


def ownBundleName(sessionName, childMain, cwd):
    """부른 세션의 묶음 이름과 그 근거 — 하위 세션이면 메인 ($CHILD_SESSION_MAIN), 아니면 자기 이름, 이름이 없으면 태스크 폴더."""
    if childMain:
        return childMain, "하위 세션의 메인 ($CHILD_SESSION_MAIN)"

    if sessionName:
        return sessionName, "부른 세션 이름"

    taskName = taskBundleName(cwd)

    if taskName:
        return taskName, f"태스크 폴더 ({cwd})"

    return None, None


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


def collectSessions(args, installedVersion, ownPid, parking=False):
    """고른 세션의 다시 열 대상. parking (--close) 이면 Fable 쉼을 적용하지 않는다 — 닫아 둔 기록은 다시 여는 때의 스위치를 따른다."""
    panes = listTmuxPanes()
    # 버전은 --outdated 일 때만 본다 — 이름으로 고른 세션은 규칙 · 플러그인 갱신만 적용할 때도 다시 열게
    checksVersion = args.outdated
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

        if targets[-1]["pauseRecord"] and isStaleRecord(targets[-1]["pauseRecord"], readLastActivity(info["sessionId"])):
            targets[-1]["staleRecord"] = targets[-1]["pauseRecord"]
            targets[-1]["pauseRecord"] = None

        applyDeepseekSwitch(targets[-1], info["sessionId"])

        if args.model:
            applyModel(targets[-1], args.model)
        elif not parking:
            applyFablePause(targets[-1])

        targets[-1]["command"] = buildCommand(targets[-1], info["sessionId"])

    return orderTargets(targets), skipped


def buildCommand(target, sessionId, note=None):
    envPrefix = ["env"] + [f"{key}={value}" for key, value in sorted(target["env"].items())] if target["env"] else []
    # 값을 여러 개 받는 플래그 (--add-dir 등) 가 지시를 먹지 않게 -- 로 끊는다
    prompt = ["--", buildResumePrompt(target["pauseRecord"], note)] if target.get("pauseRecord") else []

    return shlex.join(envPrefix + ["claude", "--resume", sessionId] + target["resumeArgs"] + prompt)


def savePlan(planPath, plan):
    temporary = planPath.with_suffix(".tmp")
    temporary.write_text(json.dumps(plan, ensure_ascii=False, indent=2))
    temporary.replace(planPath)


def describe(target):
    place = target["place"]
    where = f"tmux {place['pane']}" if place["kind"] == "tmux" else f"herdr {place['terminal']}"
    changeMark = describeChanges(target)
    selfMark = " (이 명령을 부른 세션 — 맨 마지막)" if target["self"] else ""
    status = readStatus(target)
    waitMark = f" · 지금 {status} — {WAIT_REASONS.get(status, '상태가 idle 이 되길')} 기다린 뒤 닫음" if status != "idle" and not target["self"] else ""

    return f"{target['name']} · {target['version']} · {where} · {target['sessionId']}{changeMark}{selfMark}{waitMark}"


def describeRecord(target):
    if target.get("staleRecord"):
        return f"멈춘 지점 기록이 낡음 (쓴 뒤에도 세션이 일함) — 이어가기 지시 없이 엶: {target['staleRecord']}"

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

    windowName = None

    if place["kind"] == "tmux":
        # claude 가 끝나며 pane 이 닫히지 않게 (claude 를 바로 실행한 pane) 잡아 두고 같은 pane 에 다시 띄운다
        run(["tmux", "set-option", "-p", "-t", place["pane"], "remain-on-exit", "on"])
        windowName = readFixedWindowName(place["pane"])

    # 마지막 활동은 닫기 전에 읽는다 — 끝나며 대화 기록 파일에 쓰는 것이 있어도 낡은 기록으로 보지 않게
    lastActivity = readLastActivity(sessionId)
    os.kill(target["pid"], signal.SIGTERM)

    if not waitForExit(target["pid"]):
        target["state"] = "failed: 종료되지 않음"
        return

    # 닫힌 뒤에 기록을 옮기고 그 경로로 지시를 만든다 (닫히기 전에 세션이 기록을 고쳐 써도 마지막 것을 넘기게)
    target["pauseRecord"] = takePauseRecord(target, planPath.parent, lastActivity)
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
            if windowName:
                renameWindow(place["pane"], windowName)

            target["state"] = "reopened"
            target["newPid"] = reopened["pid"]
            target["newVersion"] = reopened.get("version")
            return

        time.sleep(1)

    target["state"] = "failed: 다시 연 세션이 보이지 않음"


def tmuxValue(pane, formatText):
    """tmux pane 의 값 하나 (#{window_id} 등). 못 읽으면 빈 문자열."""
    return run(["tmux", "display", "-p", "-t", pane, formatText]).stdout.strip()


def readFixedWindowName(pane):
    """pane 이 든 window 에 붙여 둔 이름 — 자동 이름 (automatic-rename) 이거나 pane 을 모르면 None."""
    if not pane:
        return None

    return tmuxValue(pane, "#{?automatic-rename,,#{window_name}}") or None


def renameWindow(pane, name):
    """다시 띄운 pane 의 window 이름을 되돌린다. 세션을 띄운 셸 함수가 claude 가 끝난 뒤 자동 이름 (automatic-rename) 을 다시 켜면
    window 이름이 claude 를 감싼 셸 이름 (zsh) 이 된다 — 그 함수가 끝난 뒤 (다시 연 세션이 보인 뒤) 에 부른다."""
    run(["tmux", "rename-window", "-t", pane, name])


def closeTarget(target, planPath, plan):
    """닫아 두기 — 닫고 다시 열지 않는다. 하위 세션 pane 은 닫고, 메인 pane 에는 셸을 남긴다."""
    target["state"] = "closing"
    savePlan(planPath, plan)
    pane = target["place"].get("pane")
    keepsShell = target["seat"]["kind"] == "main"
    # claude 가 pane 의 첫 프로세스면 끝날 때 pane 도 닫힌다 — 잡아 두고 셸을 새로 띄운다
    ownsPane = keepsShell and tmuxValue(pane, "#{pane_pid}") == str(target["pid"])

    if ownsPane:
        run(["tmux", "set-option", "-p", "-t", pane, "remain-on-exit", "on"])

    lastActivity = readLastActivity(target["sessionId"])
    os.kill(target["pid"], signal.SIGTERM)

    if not waitForExit(target["pid"]):
        target["state"] = "failed: 종료되지 않음"
        return

    target["pauseRecord"] = takePauseRecord(target, planPath.parent, lastActivity)
    target["state"] = "closed"

    # Herdr 터미널은 닫지 않는다 — hc kill · hc rm 직후 다른 세션까지 끝난 적이 있다 (원인 미확정)
    if not pane:
        target["shell"] = f"Herdr 터미널 {target['place']['terminal']} 은 남음"
        return

    if not keepsShell:
        run(["tmux", "kill-pane", "-t", pane])
        return

    notice = buildParkedNotice(plan["name"])

    # claude 가 끝나고 원래 셸로 돌아간 pane — 셸이 프롬프트를 그린 뒤 터미널에 안내를 찍는다
    if not ownsPane:
        time.sleep(SHELL_PROMPT_SECONDS)
        written = writeToPane(pane, notice)
        target["shell"] = "메인 pane 에 셸이 남음 · " + ("다시 여는 법을 찍음" if written else "다시 여는 법을 찍지 못함")
        return

    shell = os.environ.get("SHELL", "/bin/zsh")
    command = f"printf '%s\\n' {shlex.quote(notice)}; exec {shlex.quote(shell)}"
    result = run(["tmux", "respawn-pane", "-k", "-t", pane, "-c", target["cwd"], command])
    run(["tmux", "set-option", "-p", "-u", "-t", pane, "remain-on-exit"])
    target["shell"] = "메인 pane 에 셸을 새로 띄우고 다시 여는 법을 찍음" if result.returncode == 0 else "셸을 띄우지 못해 메인 pane 이 빈 채로 남음"


def readStatus(target):
    return (readSessionFile(target["pid"]) or {}).get("status")


def waitForReader(target, plan):
    """부른 세션이 답을 마치고 사용자가 읽을 틈이 지나길 기다린다. 닫지 않을 사유, 없으면 None."""
    deadline = time.time() + plan["timeout"]

    while time.time() < deadline:
        info = readSessionFile(target["pid"])

        if not info or info.get("sessionId") != target["sessionId"]:
            return "부른 세션을 찾지 못함"

        if info.get("promptedAt") != plan["promptedAt"]:
            return "사용자가 다시 말을 걺"

        if info.get("status") == "shell":
            return "백그라운드 작업이 남아 있음"

        pane = target["place"].get("pane")
        isRead = info.get("status") == "idle" and isQuiet(info, plan["readSeconds"])

        if isRead and not (pane and findWatcherBlocker(pane, plan["readSeconds"])):
            return None

        time.sleep(min(POLL_SECONDS, plan["readSeconds"]))

    return "제한 시간 안에 답이 끝나지 않음"


def findTargetBlocker(target, worktrees):
    info = readSessionFile(target["pid"])

    if not info or info.get("sessionId") != target["sessionId"] or not isAlive(target["pid"]):
        return "세션을 확인할 수 없음"

    pane = target["place"].get("pane")
    watcher = findWatcherBlocker(pane, READ_SECONDS) if pane else None

    return watcher or findCloseBlocker(info, worktrees)


def closeForgotten(planPath, plan):
    """--forget 의 일꾼 — 모두 비었을 때만 하위 세션 → 메인 순으로 닫는다. 닫지 않은 사유, 다 닫았으면 None."""
    caller = next(target for target in plan["targets"] if target["self"])
    problem = waitForReader(caller, plan)

    if problem:
        return problem

    for target in plan["targets"]:
        problem = findTargetBlocker(target, plan["worktrees"])

        if problem:
            return f"{target['name']}: {problem}"

    for target in plan["targets"]:
        # 앞 세션을 닫는 사이 다시 일하기 시작했을 수 있다
        problem = findTargetBlocker(target, [])

        if problem:
            return f"{target['name']}: {problem}"

        closeTarget(target, planPath, plan)
        savePlan(planPath, plan)
        log(f"{target['name']}: {target['state']}{' · ' + target['shell'] if target.get('shell') else ''}")

        if target["state"] != "closed":
            return f"{target['name']}: {target['state']}"

    return None


def workForget(planPath, plan):
    log(f"시작 — 끝난 묶음 {plan['name']} 닫기, 대상 {len(plan['targets'])}개")
    problem = closeForgotten(planPath, plan)
    savePlan(planPath, plan)

    if not problem:
        log("끝 — 모두 닫음")
        return

    log(f"끝 — 닫지 않음: {problem}")
    mainPane = plan["targets"][-1]["place"].get("pane")

    if mainPane:
        run(["tmux", "display-message", "-d", str(NOTICE_MILLISECONDS), "-t", mainPane, f"세션을 닫지 않았습니다 — {problem}"])


def work(planPath):
    plan = json.loads(planPath.read_text())

    if plan.get("mode") == "forget":
        workForget(planPath, plan)
        return

    if plan.get("mode") == "reopen":
        log(f"시작 — 닫아 둔 묶음 {plan['name']} 다시 열기 (부른 세션 자리에 엶), 제한 {plan['timeout']}초")
        openBundle(plan)
        return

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

            if not isAlive(target["pid"]) and plan.get("mode") == "close":
                target["pauseRecord"] = takePauseRecord(target, planPath.parent, readLastActivity(target["sessionId"]))
                target["state"] = "closed"
                log(f"{target['name']}: 이미 종료됨 — 닫아 둔 것으로 적음")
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

            if plan.get("mode") == "close":
                log(f"{target['name']}: 닫음 (다시 열지 않음)")
                closeTarget(target, planPath, plan)
                log(f"{target['name']}: {target['state']}{' · ' + target['shell'] if target.get('shell') else ''}")
                continue

            log(f"{target['name']}: 닫고 다시 엶")
            restartTarget(target, planPath, plan)
            log(f"{target['name']}: {target['state']}{' · ' + str(target.get('newVersion')) if target.get('newVersion') else ''}")

        savePlan(planPath, plan)
        time.sleep(POLL_SECONDS)

    for target in plan["targets"]:
        if target["state"] not in OPEN_STATES:
            continue

        target["state"] = f"skipped: 제한 시간 넘음 ({target.get('lastStatus')})"

        if plan.get("mode") == "close":
            log(f"{target['name']}: 제한 시간 안에 {target.get('lastStatus')} 가 끝나지 않아 닫지 않고 두었음")
            continue

        log(f"{target['name']}: 제한 시간 안에 {target.get('lastStatus')} 가 끝나지 않아 두었음 — 손으로 다시 열려면 닫은 뒤: "
            f"{buildCommand(target, target['sessionId'])}")

    if plan.get("mode") == "close":
        plan["closedAt"] = f"{datetime.now():%Y-%m-%d %H:%M:%S}"
        savePlan(planPath, plan)
        closed = sum(target["state"] == "closed" for target in plan["targets"])
        log(f"끝 — 닫아 둠 {closed}/{len(plan['targets'])} · 다시 열기: --reopen {plan['name']}")
        return

    savePlan(planPath, plan)
    reopened = sum(target["state"] == "reopened" for target in plan["targets"])
    log(f"끝 — 다시 엶 {reopened}/{len(plan['targets'])}")


def findParentName(name, names):
    """child-session 이름은 <부모>-<접미사> — 묶음 안에서 '<이름>-' 로 시작하는 가장 긴 이름이 부모."""
    parents = [other for other in names if name.startswith(f"{other}-")]

    return max(parents, key=len) if parents else None


def assignSeats(targets, bundleName):
    """닫아 둘 때 세션마다 부모와 자리 종류를 적는다. 한 window 에서 이름이 가장 짧은 세션 (조상) 이 그 window 의 주인이다."""
    names = [target["name"] for target in targets]

    for target in targets:
        target["window"] = tmuxValue(target["place"]["pane"], "#{window_id}")

    for target in targets:
        target["parent"] = findParentName(target["name"], names)
        owner = min((other for other in targets if other["window"] == target["window"]), key=lambda other: len(other["name"]))

        if target["name"] == bundleName:
            target["seat"] = {"kind": "main"}
        elif owner is target:
            target["seat"] = {"kind": "window"}
        else:
            target["seat"] = {"kind": "pane", "owner": owner["name"]}


def readModel(resumeArgs):
    """다시 열 인자의 --model 값 (없으면 None — 대화가 저장된 모델로 열린다)."""
    for index, token in enumerate(resumeArgs):
        if token == "--model" and index + 1 < len(resumeArgs):
            return resumeArgs[index + 1]

        if token.startswith("--model="):
            return token.split("=", 1)[1]

    return None


def replaceModel(resumeArgs, model):
    """다시 열 인자의 --model 값을 model 로 바꾼다 (--model 값 · --model=값 꼴). 없으면 끝에 붙인다."""
    replaced = []
    found = False
    index = 0

    while index < len(resumeArgs):
        token = resumeArgs[index]
        index += 1

        if token == "--model" and index < len(resumeArgs):
            replaced += ["--model", model]
            found = True
            index += 1
            continue

        if token.startswith("--model="):
            replaced.append(f"--model={model}")
            found = True
            continue

        replaced.append(token)

    return replaced if found else replaced + ["--model", model]


def applyModel(target, model):
    """--model: 다시 열 인자의 모델을 model 로 바꾸고 바뀐 것을 대상 목록에 보일 구절로 적는다."""
    before = readModel(target["resumeArgs"])
    target["resumeArgs"] = replaceModel(target["resumeArgs"], model)

    if before == model:
        target["modelChange"] = f"모델 {model} 그대로"
        return

    target["modelChange"] = f"모델 {before or '(실행 인자에 없음 — 저장된 모델)'} → {model}"


def usesDeepseek(env):
    """다시 열 세션이 DeepSeek 으로 붙을지 — 래퍼와 같은 규칙: 넘길 환경 변수 CLAUDE_USE_DEEPSEEK 가 1 · 0 이면 그 값, 아니면 스위치 파일."""
    override = env.get("CLAUDE_USE_DEEPSEEK")

    if override in ("0", "1"):
        return override == "1" and DEEPSEEK_SETTINGS.is_file()

    return DEEPSEEK_SWITCH_FILE.is_file() and DEEPSEEK_SETTINGS.is_file()


def isMergedDeepseekSettings(value):
    return Path(value).name.startswith(DEEPSEEK_MERGED_PREFIX)


def isDeepseekSettings(value):
    """--settings 값이 deepseek.json 이거나 래퍼가 그것과 합친 파일인지 (인라인 JSON 은 아님)."""
    if value.startswith("{"):
        return False

    return os.path.realpath(value) == os.path.realpath(DEEPSEEK_SETTINGS) or isMergedDeepseekSettings(value)


def removeKeys(settings, removed):
    """settings 에서 removed 에 있는 키를 뺀다 — 둘 다 객체인 키는 안으로 들어가 빼고, 남은 것이 없으면 키째 뺀다."""
    kept = {}

    for key, value in settings.items():
        if key not in removed:
            kept[key] = value
            continue

        if not isinstance(value, dict) or not isinstance(removed[key], dict):
            continue

        inner = removeKeys(value, removed[key])

        if inner:
            kept[key] = inner

    return kept


def readJson(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return None


def writeSettingsWithoutDeepseek(mergedPath, sessionId):
    """래퍼가 합친 설정에서 deepseek.json 의 키를 뺀 파일을 쓰고 경로를 돌려준다. 읽지 못하거나 남는 것이 없으면 None.
    deepseek.json 이 덮어쓴 호출자 값 (같은 키) 은 되살리지 못한다."""
    merged = readJson(mergedPath)
    deepseek = readJson(DEEPSEEK_SETTINGS)

    if not isinstance(merged, dict) or not isinstance(deepseek, dict):
        return None

    kept = removeKeys(merged, deepseek)

    if not kept:
        return None

    path = DEEPSEEK_STRIPPED_DIR / f"{sessionId}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(kept, ensure_ascii=False, indent=2))
    path.chmod(0o600)

    return str(path)


def replaceSettings(resumeArgs, convert):
    """다시 열 인자의 --settings 값 (--settings 값 · --settings=값 꼴) 을 convert(값) 으로 바꾼다. None 이면 그 인자를 뺀다."""
    replaced = []
    index = 0

    while index < len(resumeArgs):
        token = resumeArgs[index]
        index += 1

        if token == "--settings" and index < len(resumeArgs):
            value = convert(resumeArgs[index])
            index += 1
            replaced += ["--settings", value] if value else []
            continue

        if token.startswith("--settings="):
            value = convert(token.split("=", 1)[1])
            replaced += [f"--settings={value}"] if value else []
            continue

        replaced.append(token)

    return replaced


def applyDeepseekSwitch(target, sessionId):
    """다시 열 인자의 DeepSeek 설정을 지금 스위치에 맞춘다 — 띄울 때 래퍼가 붙인 --settings 를 빼고 (합친 파일은 deepseek 키를 뺀 사본으로),
    켜져 있으면 deepseek.json 을 다시 붙인다. 꺼져 있으면 DeepSeek 전용 모델 (--model deepseek-*) 도 opus 로 바꾼다. 바뀐 것은 대상 목록에 보일 구절로 적는다."""
    stripped = []

    def stripDeepseek(value):
        if not isDeepseekSettings(value):
            return value

        stripped.append(value)

        return writeSettingsWithoutDeepseek(value, sessionId) if isMergedDeepseekSettings(value) else None

    resumeArgs = replaceSettings(target["resumeArgs"], stripDeepseek)
    hadDeepseek = bool(stripped)

    if usesDeepseek(target["env"]):
        target["resumeArgs"] = ["--settings", str(DEEPSEEK_SETTINGS)] + resumeArgs
        target["deepseekChange"] = None if hadDeepseek else "DeepSeek 설정 붙임 (스위치 켜짐)"
        return

    changes = ["DeepSeek 설정 뺌 (스위치 꺼짐)"] if hadDeepseek else []
    model = readModel(resumeArgs)

    if model and model.startswith("deepseek"):
        resumeArgs = replaceModel(resumeArgs, DEEPSEEK_FALLBACK_MODEL)
        changes.append(f"모델 {model} → {DEEPSEEK_FALLBACK_MODEL}")

    target["resumeArgs"] = resumeArgs
    target["deepseekChange"] = " · ".join(changes) or None


def readFablePauseUntil():
    """Fable 쉼이 켜져 있으면 끝나는 epoch 초, 아니면 None (파일 없음 · 지난 시각 · 깨짐)."""
    try:
        lines = FABLE_PAUSE_FILE.read_text().splitlines()
    except (OSError, ValueError):
        return None

    if not lines or not re.fullmatch(r"[0-9]+", lines[0]):
        return None

    pausedUntil = int(lines[0])

    return pausedUntil if pausedUntil > time.time() else None


def isFableModel(model):
    return bool(model) and "fable" in model


def applyFablePause(target):
    """Fable 쉼이 켜져 있으면 다시 열 인자의 --model fable 을 opus 로 바꾸고 바뀐 것을 대상 목록에 보일 구절로 적는다.
    --model 이 없는 인자 (켜진 뒤 /model 로 바꾼 세션 — 모델을 알 수 없다) 와 DeepSeek 으로 붙을 세션은 그대로 둔다."""
    model = readModel(target["resumeArgs"])

    if not isFableModel(model) or usesDeepseek(target["env"]):
        return

    pausedUntil = readFablePauseUntil()

    if not pausedUntil:
        return

    target["resumeArgs"] = replaceModel(target["resumeArgs"], FABLE_PAUSE_MODEL)
    target["fableChange"] = f"모델 {model} → {FABLE_PAUSE_MODEL} (Fable 쉼 {datetime.fromtimestamp(pausedUntil):%H:%M} 까지)"


def describeChanges(target):
    """대상 목록에 붙일 다시 열 인자 변화 (DeepSeek 스위치 · Fable 쉼 · --model)."""
    return "".join(f" · {target[key]}" for key in ("deepseekChange", "fableChange", "modelChange") if target.get(key))


def findParkedRecord(target, bundleDir):
    record = bundleDir / "pause" / f"{target['recordName']}.md"

    return str(record) if record.is_file() else None


def describeSeat(seat):
    return SEAT_LABELS[seat["kind"]].format(owner=seat.get("owner"))


def closeBundle(args):
    """--close: 묶음을 닫아 두고 parked/<묶음 이름>/ 에 다시 열 기록을 남긴다."""
    if len(args.prefix) != 1 or args.only or args.all or args.outdated:
        print("--close 는 --prefix <묶음 이름> 하나와 씁니다 (--only · --all · --outdated 와 함께 쓰지 않음)", file=sys.stderr)
        return 2

    name = args.prefix[0]
    bundleDir = PARKED_ROOT / name

    if bundleDir.exists():
        print(f"같은 이름으로 닫아 둔 묶음이 이미 있습니다: {bundleDir} — 먼저 다시 열거나 (--reopen {name}) 정리하세요")
        return EXIT_STOPPED

    targets, skipped = collectSessions(args, None, findOwnClaudePid(), parking=True)

    for line in skipped:
        print(f"  두는 세션: {line}")

    herdr = [target["name"] for target in targets if target["place"]["kind"] != "tmux"]

    if herdr:
        print(f"Herdr 터미널의 세션은 닫아 두기를 지원하지 않습니다: {', '.join(herdr)}")
        return EXIT_STOPPED

    if not targets:
        print("닫아 둘 세션이 없습니다")
        return 1

    assignSeats(targets, name)

    for target in targets:
        target["model"] = readModel(target["resumeArgs"])
        print(f"  닫아 둘 세션: {describe(target)} · {describeSeat(target['seat'])}")
        print(f"    다시 열 때: {describeRecord(target)}")

    if args.dry_run:
        return 0

    bundleDir.mkdir(parents=True)
    bundlePath = bundleDir / "bundle.json"
    startedAt = f"{datetime.now():%Y-%m-%d %H:%M:%S}"
    savePlan(bundlePath, {"mode": "close", "name": name, "startedAt": startedAt, "closedAt": None,
                          "timeout": args.timeout, "targets": targets})
    startWorker(bundlePath, bundleDir / "log")
    print(f"닫기 시작했습니다 — idle 인 세션부터 닫고 다시 열지 않습니다. 진행: {bundleDir / 'log'} · 기록: {bundlePath}")
    print(f"다시 열기: tmux 안의 셸에서 {buildReopenCommand(name)}, 또는 tmux 안의 Claude 세션 (같은 이름 {name} 으로 새로 띄운 세션도 됨) "
          f"에서 \"{name} 묶음 다시 열어줘\" (플러그인을 갱신하면 이 스크립트 경로가 바뀝니다 — 그때는 Claude 세션에서 부르세요)")

    return 0


def forgetBundle(args):
    """--close --forget: 끝난 묶음을 닫고 다시 열 기록 (parked/) 을 남기지 않는다."""
    if len(args.prefix) != 1 or args.only or args.all or args.outdated:
        print("--close --forget 은 --prefix <묶음 이름> 하나와 씁니다", file=sys.stderr)
        return 2

    if bool(args.worktree) == args.no_worktree:
        print("이 묶음이 고친 작업 폴더를 --worktree <경로> 로 모두 주거나, 없으면 --no-worktree 를 주세요", file=sys.stderr)
        return 2

    if os.environ.get("CHILD_SESSION_DEPTH", "0") not in ("", "0"):
        print("하위 세션은 스스로 닫지 않습니다 — 부모에게 [확인 끝] 을 보내세요")
        return EXIT_STOPPED

    name = args.prefix[0]
    ownPid = findOwnClaudePid()
    callerInfo = (readSessionFile(ownPid) if ownPid else None) or {}

    if callerInfo.get("name") != name:
        print(f"닫지 않았습니다 — 부른 세션 ({callerInfo.get('name') or '찾지 못함'}) 이 {name} 이 아닙니다. 자기 묶음만 닫습니다")
        return EXIT_STOPPED

    picked, skipped = collectSessions(args, None, ownPid, parking=True)

    if not any(target["self"] for target in picked):
        print("닫지 않았습니다 — 부른 세션의 자리 (pane · 터미널) 를 확인할 수 없습니다")
        return EXIT_STOPPED

    # 이름만 비슷한 다른 메인 세션 (app 과 app-two) 을 닫지 않게 하위 세션은 환경 변수로 가린다
    targets = [target for target in picked if target["self"] or target["env"].get("CHILD_SESSION_MAIN") == name]
    worktrees = [os.path.abspath(worktree) for worktree in args.worktree]

    for target in picked:
        if target not in targets:
            print(f"  두는 세션: {target['name']} (이 묶음의 하위 세션이 아님)")

    problems = [f"자리를 알 수 없는 세션: {line}" for line in skipped]
    dirty = findDirtyWorktree(worktrees)

    if dirty:
        problems.append(dirty)

    for target in targets:
        target["seat"] = {"kind": "pane"}
        # 부른 세션은 지금 답하는 중이라 상태는 일꾼이 답이 끝난 뒤에 본다
        blocker = findTeammateBlocker(target["sessionId"]) if target["self"] else findTargetBlocker(target, [])
        print(f"  닫을 세션: {describe(target)} · 다시 열기: cd {shlex.quote(target['cwd'])} && claude --resume {target['sessionId']}")

        if blocker:
            problems.append(f"{target['name']}: {blocker}")

    if problems:
        print("닫지 않았습니다 — 남은 것:")
        print("\n".join(f"  {problem}" for problem in problems))
        return EXIT_STOPPED

    if args.dry_run:
        return 0

    runDir = makeRunDir()
    planPath = runDir / "plan.json"
    savePlan(planPath, {"mode": "forget", "name": name, "timeout": args.timeout, "worktrees": worktrees, "readSeconds": args.read_seconds,
                        "promptedAt": callerInfo.get("promptedAt"), "targets": targets})
    startWorker(planPath, runDir / "log")
    # 부른 세션은 지금 일하는 중 (busy) 이라 백그라운드 명령이 남았는지는 답이 끝나야 보인다
    print(f"조건이 맞으면 닫습니다 — 답이 끝나고 {args.read_seconds}초 동안 조용할 때. 백그라운드 명령이 남아 있거나 그 사이 말을 걸면 닫지 않습니다. "
          f"진행: {runDir / 'log'}")

    return 0


def readBundle(bundlePath):
    try:
        return json.loads(bundlePath.read_text())
    except (OSError, ValueError):
        return None


def findMainTarget(bundle):
    mains = [target for target in bundle["targets"] if target.get("seat", {}).get("kind") == "main"]

    return mains[0] if mains else min(bundle["targets"], key=lambda target: len(target["name"]))


def listParkedBundles():
    readBundles = [readBundle(path) for path in sorted(PARKED_ROOT.glob("*/bundle.json"))]

    return [bundle for bundle in readBundles if bundle and bundle.get("targets")]


def describeBundle(bundle):
    """닫아 둔 묶음 한 줄 — 이름 · 닫은 시각 · 세션 수 · 메인의 작업 디렉토리."""
    closedAt = bundle.get("closedAt") or f"닫는 중 (시작 {bundle.get('startedAt')})"

    return f"{bundle['name']} · 닫은 시각 {closedAt} · 세션 {len(bundle['targets'])}개 · {findMainTarget(bundle)['cwd']}"


def listParked():
    """--parked: 닫아 둔 묶음 목록."""
    bundles = listParkedBundles()

    if not bundles:
        print("닫아 둔 묶음이 없습니다")
        return 1

    for bundle in bundles:
        print(describeBundle(bundle))

    return 0


def listRunningSessions():
    """살아 있는 interactive 세션을 이름별로."""
    running = {}

    for path in SESSIONS_DIR.glob("*.json"):
        info = readSessionFile(path.stem)

        if not info or info.get("kind") != "interactive" or not isAlive(info.get("pid", 0)):
            continue

        running[info.get("name") or info["sessionId"][:8]] = info

    return running


def hasTranscript(sessionId):
    return any(PROJECTS_DIR.glob(f"*/{sessionId}.jsonl"))


def countAncestors(target, targets):
    return sum(target["name"].startswith(f"{other['name']}-") for other in targets)


def isBundleOpen(bundle, running):
    """닫아 둔 묶음의 세션이 모두 같은 세션 ID 로 이미 떠 있는지 (손으로 다 열었거나 다시 열기가 끝난 뒤 기록만 남은 것)."""
    return all((running.get(target["name"]) or {}).get("sessionId") == target["sessionId"] for target in bundle["targets"])


def paneOf(info):
    """세션 상태 파일의 tmux 자리 (s:1.%3) 에서 pane id. 없으면 None."""
    return (info.get("tmux") or "").rpartition(".")[2] or None


def checkReopen(targets, running, ownPid=None):
    """다시 열기 전 확인 — 멈출 사유 목록. 같은 세션 ID 로 이미 떠 있는 세션은 넘어갈 것으로 적는다.
    같은 이름으로 떠 있는 것이 이 명령을 부른 세션이면 막지 않고 target["caller"] 에 그 pid · pane 을 적는다 (그 자리에 연다)."""
    problems = []

    for target in targets:
        live = running.get(target["name"])
        target["alreadyOpen"] = bool(live) and live.get("sessionId") == target["sessionId"]
        target.pop("caller", None)

        if target["alreadyOpen"]:
            continue

        if live and ownPid and live.get("pid") == ownPid:
            target["caller"] = {"pid": ownPid, "pane": paneOf(live) or os.environ.get("TMUX_PANE")}
        elif live:
            problems.append(f"{target['name']}: 같은 이름의 세션이 이미 떠 있음 (세션 ID {live.get('sessionId')})")

        if not hasTranscript(target["sessionId"]):
            problems.append(f"{target['name']}: 대화 기록 파일이 이 장비에 없음 ({PROJECTS_DIR}/*/{target['sessionId']}.jsonl)")

        if not Path(target["cwd"]).is_dir():
            problems.append(f"{target['name']}: 작업 디렉토리가 없음 ({target['cwd']})")

    return problems


def listSidePanes(anchorPane):
    """anchor 와 같은 window 의 다른 pane 을 키 큰 순서로."""
    output = run(["tmux", "list-panes", "-t", anchorPane, "-F", "#{pane_height} #{pane_id}"]).stdout
    panes = [line.split() for line in output.splitlines() if len(line.split()) == 2 and line.split()[1] != anchorPane]

    return [pane for _, pane in sorted(panes, key=lambda pair: -int(pair[0]))]


def openWindow(tmuxSession, name, cwd, command):
    result = run(["tmux", "new-window", "-d", "-t", f"{tmuxSession}:", "-n", name, "-c", cwd, "-P", "-F", "#{pane_id}", command])

    return result.stdout.strip() if result.returncode == 0 else None


def openPaneBeside(anchorPane, cwd, command):
    """child-session spawn.sh 와 같은 꼴 — 첫 pane 은 anchor 오른쪽, 그다음은 가장 키 큰 다른 pane 을 위아래로 나누고 높이를 고르게.
    자리가 다 찼으면 None (호출 쪽이 새 window 로)."""
    sidePanes = listSidePanes(anchorPane)

    if len(sidePanes) >= MAX_SIDE_PANES:
        return None

    split = ["-h", "-t", anchorPane] if not sidePanes else ["-v", "-t", sidePanes[0]]
    result = run(["tmux", "split-window", "-d"] + split + ["-c", cwd, "-P", "-F", "#{pane_id}", command])

    if result.returncode != 0:
        return None

    if sidePanes:
        run(["tmux", "select-layout", "-E", "-t", result.stdout.strip()])

    return result.stdout.strip()


def waitForSession(sessionId):
    deadline = time.time() + REOPEN_WAIT_SECONDS

    while time.time() < deadline:
        if findReopened(sessionId, None):
            return True

        time.sleep(1)

    return False


def copyParkedRecord(target, bundleDir, stateDir):
    """닫아 둘 때 옮겨 둔 기록을 이번 실행 폴더에 복사해 그 경로를 돌려준다 (묶음 폴더를 옮긴 뒤에도 지시의 경로가 살아 있게)."""
    record = findParkedRecord(target, bundleDir)

    if not record:
        return None

    destination = stateDir / "pause" / Path(record).name
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(record, destination)

    return str(destination)


def waitForIdle(pid, timeout):
    """세션이 idle 이 되거나 끝나길 기다린다. 제한 시간 안에 되면 True."""
    deadline = time.time() + timeout
    lastStatus = None

    while time.time() < deadline:
        status = (readSessionFile(pid) or {}).get("status")

        if not isAlive(pid) or status == "idle":
            return True

        if status != lastStatus:
            log(f"부른 세션: {status} — {WAIT_REASONS.get(status, '상태가 idle 이 되길')} 기다림")
            lastStatus = status

        time.sleep(POLL_SECONDS)

    return False


def replaceCaller(target, command, timeout):
    """이 명령을 부른 세션이 idle 이 되길 기다려 닫고 그 pane 에 command 를 띄운다. (pane, 실패 사유)."""
    caller = target["caller"]

    if not caller.get("pane"):
        return None, "부른 세션의 tmux pane 을 찾지 못함"

    if not waitForIdle(caller["pid"], timeout):
        return None, "제한 시간 안에 부른 세션이 idle 이 되지 않음"

    # 부른 세션이 pane 의 첫 프로세스여도 pane 이 닫히지 않게 잡아 두고 같은 pane 에 띄운다 (restartTarget 과 같은 꼴)
    run(["tmux", "set-option", "-p", "-t", caller["pane"], "remain-on-exit", "on"])

    if isAlive(caller["pid"]):
        os.kill(caller["pid"], signal.SIGTERM)

    if not waitForExit(caller["pid"]):
        return None, "부른 세션이 종료되지 않음"

    result = run(["tmux", "respawn-pane", "-k", "-t", caller["pane"], "-c", target["cwd"], command])
    run(["tmux", "set-option", "-p", "-u", "-t", caller["pane"], "remain-on-exit"])

    if result.returncode != 0:
        return None, f"부른 세션 자리에 다시 열지 못함 — {result.stderr.strip()}"

    return caller["pane"], None


def describeReopenState(target):
    if target["alreadyOpen"]:
        return "이미 떠 있음 — 넘어감"

    if target.get("caller"):
        return f"이 명령을 부른 세션 자리 ({target['caller']['pane']}) — 부른 세션이 idle 이 되면 닫고 그 자리에 엶 · {describeRecord(target)}"

    return describeRecord(target)


def reopenBundle(name, dryRun, model=None, ownPid=None, timeout=3600):
    """--reopen: 닫아 둔 묶음을 tmux 의 새 window · pane 으로 다시 연다 (메인 → 하위 세션 → 손자). model 을 주면 묶음 전부의 모델을 바꾼다.
    같은 이름으로 떠 있는 세션이 이 명령을 부른 세션 (ownPid) 이면 일꾼이 그 세션이 idle 이 되길 기다려 닫고 그 pane 에 연다."""
    bundleDir = PARKED_ROOT / name
    bundlePath = bundleDir / "bundle.json"
    bundle = readBundle(bundlePath)

    if not bundle:
        print(f"닫아 둔 묶음이 없습니다: {bundlePath} (목록: --parked)")
        return EXIT_STOPPED

    inTmux = bool(os.environ.get("TMUX") and os.environ.get("TMUX_PANE"))

    if not inTmux and not dryRun:
        print("tmux 안에서만 다시 엽니다 — tmux 세션 안의 Claude 세션이나 셸에서 부르세요")
        return EXIT_STOPPED

    targets = sorted(bundle["targets"], key=lambda target: (countAncestors(target, bundle["targets"]), target["name"]))

    # 닫아 둔 사이에 스위치가 바뀌었을 수 있다 — 여는 때의 스위치로 다시 맞춘다
    for target in targets:
        applyDeepseekSwitch(target, target["sessionId"])

    if model:
        for target in targets:
            applyModel(target, model)
    else:
        for target in targets:
            applyFablePause(target)

    problems = checkReopen(targets, listRunningSessions(), ownPid)

    for problem in problems:
        print(f"  멈춤: {problem}")

    if problems:
        print("아무것도 열지 않았습니다 — 위 사유를 푼 뒤 다시 실행하세요")
        return EXIT_STOPPED

    # 닫는 중에 멈춘 묶음은 닫은 시각이 없다 — 닫기 시작한 시각 (더 이르다) 으로 본다
    note = readReopenNote(bundle.get("closedAt") or bundle.get("startedAt") or "")

    if dryRun:
        if not inTmux:
            print("  (tmux 밖 — 실제로 열 때는 tmux 안에서 부릅니다)")

        for order, target in enumerate(targets, 1):
            target["pauseRecord"] = findParkedRecord(target, bundleDir)
            changeMark = describeChanges(target) if not target["alreadyOpen"] else ""
            print(f"  {order}. {target['name']} · {describeSeat(target['seat'])} · {describeReopenState(target)}{changeMark}")

            if not target["alreadyOpen"]:
                print(f"    {buildCommand(target, target['sessionId'], note)}")

        return 0

    stateDir = makeRunDir()
    plan = {"mode": "reopen", "name": name, "bundleDir": str(bundleDir), "stateDir": str(stateDir), "note": list(note),
            "tmuxSession": tmuxValue(os.environ["TMUX_PANE"], "#{session_name}"), "timeout": timeout, "targets": targets}
    caller = next((target for target in targets if target.get("caller")), None)

    if not caller:
        return openBundle(plan)

    # 부른 세션은 이 명령이 끝나고 턴을 마쳐야 닫을 수 있다 — 떼어 낸 일꾼이 기다렸다 닫고 연다.
    # 여는 순서는 그대로 (메인 → 하위 세션) — 부른 세션과 다시 연 세션이 같은 이름으로 함께 떠 있지 않게 (하위 세션의 보고가 엉뚱한 쪽으로 가지 않게)
    planPath = stateDir / "plan.json"
    savePlan(planPath, plan)
    startWorker(planPath, stateDir / "log")
    print(f"이 명령을 부른 세션이 묶음의 {caller['name']} 와 이름이 같습니다 — 이 세션이 턴을 끝내 idle 이 되면 일꾼이 닫고 "
          f"그 pane ({caller['caller']['pane']}) 에 {caller['name']} 를 엽니다. 나머지 세션은 여는 순서대로 그 뒤에. 진행: {stateDir / 'log'}")

    return 0


def openBundle(plan):
    """닫아 둔 묶음의 세션을 순서대로 연다 — reopenBundle 이 바로, 또는 부른 세션을 갈아 끼울 때 일꾼이 부른다."""
    bundleDir = Path(plan["bundleDir"])
    bundlePath = bundleDir / "bundle.json"
    stateDir = Path(plan["stateDir"])
    targets = plan["targets"]
    note = tuple(plan["note"])
    shell = os.environ.get("SHELL", "/bin/zsh")
    running = listRunningSessions()
    anchors = {}  # 세션 이름 → 그 세션의 pane (그 세션 window 에 pane 으로 여는 세션의 기준)

    for target in targets:
        if target["alreadyOpen"]:
            anchors[target["name"]] = paneOf(running.get(target["name"]) or {})
            print(f"  {target['name']}: 이미 떠 있음 — 넘어감")
            continue

        target["pauseRecord"] = copyParkedRecord(target, bundleDir, stateDir)
        command = f"{buildCommand(target, target['sessionId'], note)}; exec {shlex.quote(shell)}"
        seat = target["seat"]
        pane = None
        reason = "window · pane 을 만들지 못함"
        windowName = None

        if target.get("caller"):
            # 부른 세션의 window 를 그대로 쓴다 — window 주인이면 새 window 로 열 때 (-n) 와 같은 세션 이름을 붙인다
            windowName = target["name"] if seat["kind"] != "pane" else readFixedWindowName(target["caller"].get("pane"))
            pane, reason = replaceCaller(target, command, plan["timeout"])
        elif seat["kind"] == "pane" and anchors.get(seat["owner"]):
            pane = openPaneBeside(anchors[seat["owner"]], target["cwd"], command)

        # 부른 세션 자리를 못 쓰면 새 window 로 열지 않는다 — 부른 세션이 남아 있으면 같은 이름이 둘이 된다
        if not pane and not target.get("caller"):
            pane = openWindow(plan["tmuxSession"], target["name"], target["cwd"], command)

        if not pane:
            target["state"] = f"failed: {reason}"
            print(f"  {target['name']}: {target['state']}")
            continue

        anchors[target["name"]] = pane
        target["state"] = "reopened" if waitForSession(target["sessionId"]) else "failed: 다시 연 세션이 보이지 않음"

        if windowName:
            renameWindow(pane, windowName)

        print(f"  {target['name']}: {target['state']} · {pane}")

    savePlan(bundlePath, {**(readBundle(bundlePath) or {}), "targets": targets})
    left = [target["name"] for target in targets if not target["alreadyOpen"] and target.get("state") != "reopened"]

    if left:
        print(f"일부만 열렸습니다 — 안 열린 세션: {', '.join(left)}. 다시 실행하면 이미 떠 있는 세션은 넘어갑니다")
        return EXIT_STOPPED

    bundleDir.replace(stateDir / "parked")
    print(f"다 열었습니다 — 기록은 {stateDir / 'parked'} 로 옮겼습니다")

    return 0


def reopenUnnamed(dryRun, model=None, ownPid=None, timeout=3600):
    """이름 없는 --reopen — 닫아 둔 묶음 가운데 이미 다 떠 있는 것을 빼고, 하나면 열고 여럿이면 목록만 찍고 멈춘다."""
    running = listRunningSessions()
    candidates = [bundle for bundle in listParkedBundles() if not isBundleOpen(bundle, running)]

    if not candidates:
        print("다시 열 닫아 둔 묶음이 없습니다 (세션이 모두 떠 있는 묶음은 뺌)")
        return 1

    if len(candidates) > 1:
        print("닫아 둔 묶음이 여럿입니다 — 열 묶음을 골라 --reopen <이름> 으로 다시 실행하세요:")

        for bundle in candidates:
            print(f"  {describeBundle(bundle)}")

        return EXIT_CHOOSE

    print(f"닫아 둔 묶음 {candidates[0]['name']} 을 다시 엽니다")

    return reopenBundle(candidates[0]["name"], dryRun, model, ownPid, timeout)


def startWorker(planPath, logPath):
    """새 프로세스 세션으로 떼어 낸다 — 이 명령을 부른 세션이 닫혀도 일꾼은 남는다."""
    with open(logPath, "a") as logFile:
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "--work", str(planPath)],
                         stdin=subprocess.DEVNULL, stdout=logFile, stderr=subprocess.STDOUT, start_new_session=True)


def parseArgs():
    parser = argparse.ArgumentParser(description="Claude Code 세션을 닫고 같은 자리에서 resume 으로 다시 연다")
    parser.add_argument("--outdated", action="store_true",
                        help="장비 전체에서 실행 중인 버전이 설치된 버전과 다른 세션 (새 버전 적용)")
    parser.add_argument("--all", action="store_true", help="버전과 상관없이 전부")
    parser.add_argument("--only", action="append", default=[], metavar="NAME",
                        help="이 이름의 세션만, 버전과 상관없이 (여러 번)")
    parser.add_argument("--prefix", action="append", default=[], metavar="NAME",
                        help="이름이 NAME 이거나 NAME- 로 시작하는 세션 (한 세션과 그 하위 세션), 버전과 상관없이 (여러 번)")
    parser.add_argument("--model", metavar="ALIAS",
                        help="고른 세션을 이 모델로 다시 엶 — 다시 열 인자의 --model 값을 바꾸거나 붙임 (--close · --reopen 에도)")
    parser.add_argument("--dry-run", action="store_true", help="대상과 다시 열 명령만 출력")
    parser.add_argument("--timeout", type=int, default=3600, help="세션이 idle 이 되길 기다리는 최대 초 (기본 3600)")
    parser.add_argument("--close", action="store_true",
                        help="--prefix 로 고른 묶음을 닫아 두기만 하고 다시 열지 않음 (기록은 parked/<묶음 이름>/)")
    parser.add_argument("--forget", action="store_true",
                        help="--close 와 함께: 끝난 묶음을 닫고 닫아 둔 묶음에 남기지 않음 (다음 재시작 때 다시 열지 않음)")
    parser.add_argument("--worktree", action="append", default=[], metavar="PATH",
                        help="--forget 에서 커밋 안 한 변경이 없는지 볼 작업 폴더 (여러 번)")
    parser.add_argument("--no-worktree", action="store_true", help="--forget 에서 볼 작업 폴더가 없음")
    parser.add_argument("--read-seconds", type=int, default=READ_SECONDS, help=argparse.SUPPRESS)
    parser.add_argument("--parked", action="store_true", help="닫아 둔 묶음 목록")
    parser.add_argument("--reopen", nargs="?", const="", metavar="NAME",
                        help="닫아 둔 묶음을 tmux 의 새 window · pane 으로 다시 엶 (이름이 없으면 후보가 하나일 때만, 여럿이면 종료코드 4)")
    parser.add_argument("--work", metavar="PLAN", help=argparse.SUPPRESS)

    return parser.parse_args()


def isWaitingToReopen(bundle):
    """닫아 둔 묶음 기록이 있고 그 세션이 아직 다 떠 있지는 않은지 (다 떠 있으면 기록만 남은 것)."""
    if not bundle or not bundle.get("targets"):
        return False

    return not isBundleOpen(bundle, listRunningSessions())


def restartOwnBundle(args):
    """인자 없는 실행 — 부른 세션의 묶음만. 그 이름으로 닫아 둔 묶음이 있으면 다시 열고, 없으면 그 묶음을 닫았다 다시 연다."""
    ownPid = findOwnClaudePid()
    ownInfo = (readSessionFile(ownPid) if ownPid else None) or {}
    name, source = ownBundleName(ownInfo.get("name"), os.environ.get("CHILD_SESSION_MAIN"), ownInfo.get("cwd") or os.getcwd())

    if not name:
        print("부른 세션의 묶음 이름을 정하지 못했습니다 (세션 이름 · $CHILD_SESSION_MAIN · 태스크 폴더 모두 없음) — "
              "--prefix <이름> 으로 고르거나, 장비 전체의 새 버전 적용이면 --outdated")
        return EXIT_STOPPED

    print(f"부른 세션의 묶음: {name} — {source}")
    bundle = readBundle(PARKED_ROOT / name / "bundle.json")

    if isWaitingToReopen(bundle):
        print(f"이 이름으로 닫아 둔 묶음이 있어 그 묶음을 다시 엽니다 ({describeBundle(bundle)})")
        return reopenBundle(name, args.dry_run, args.model, ownPid, args.timeout)

    args.prefix = [name]
    # 이름 없는 세션이 태스크 폴더 이름으로 고른 묶음에도 부른 세션은 넣는다
    ownName = ownInfo.get("name") or (ownInfo.get("sessionId") or "")[:8]

    if ownName and not matchesPrefix(ownName, args.prefix):
        args.only = [ownName]

    return restartPicked(args, ownPid)


def restartPicked(args, ownPid):
    """고른 세션 (--outdated · --all · --only · --prefix) 을 닫았다 다시 연다."""
    installedVersion = readInstalledVersion()

    if not installedVersion and args.outdated:
        print("claude 를 PATH 에서 찾지 못했습니다", file=sys.stderr)
        return 2

    targets, skipped = collectSessions(args, installedVersion, ownPid)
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

    stateDir = makeRunDir()
    planPath = stateDir / "plan.json"
    logPath = stateDir / "log"
    savePlan(planPath, {"installedVersion": installedVersion, "timeout": args.timeout, "targets": targets})
    startWorker(planPath, logPath)
    print(f"시작했습니다 — idle 인 세션부터 닫고 다시 엽니다. 진행: {logPath} · 기록: {planPath}")

    return 0


def main():
    args = parseArgs()

    if args.work:
        work(Path(args.work))
        return 0

    if args.parked:
        return listParked()

    if args.reopen == "":
        return reopenUnnamed(args.dry_run, args.model, findOwnClaudePid(), args.timeout)

    if args.reopen:
        return reopenBundle(args.reopen, args.dry_run, args.model, findOwnClaudePid(), args.timeout)

    if args.forget and not args.close:
        print("--forget 은 --close 와 함께 씁니다", file=sys.stderr)
        return 2

    if args.forget:
        return forgetBundle(args)

    if args.close:
        return closeBundle(args)

    if not (args.outdated or args.all or args.only or args.prefix):
        return restartOwnBundle(args)

    return restartPicked(args, findOwnClaudePid())


if __name__ == "__main__":
    sys.exit(main())
