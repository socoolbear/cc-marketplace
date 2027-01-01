#!/usr/bin/env python3
"""끝난 세션 닫기 시험 — child-session close-session.py (예약 · 풀기 · 목록) 와 restart-sessions restart.py 의 --close --forget.

    python3 tests/close_session_test.py

시험마다 HOME · 상태 폴더 · tmux 서버 (tmux -L) 를 따로 두고, 세션은 이름이 claude 인 가짜 프로세스와 가짜 세션 상태 파일로 만든다.
스크립트가 부르는 tmux 는 $TMUX 로 그 서버만 가리킨다 — 열려 있는 실제 세션 · pane 은 건드리지 않는다.
"""
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import pty
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SKILLS = Path(__file__).resolve().parent.parent / "skills"
CLOSER = SKILLS / "child-session" / "scripts" / "close-session.py"
SPAWN = SKILLS / "child-session" / "scripts" / "spawn.sh"
RESTART = SKILLS / "restart-sessions" / "scripts" / "restart.py"
CLEARED_ENV = ("TMUX", "TMUX_PANE", "HC_TERMINAL_ID", "CLAUDE_PID", "CLAUDE_CODE_SESSION_ID", "CHILD_SESSION_MAIN", "CHILD_SESSION_DEPTH",
               "CHILD_SESSION_COORDINATOR", "XDG_STATE_HOME")
# 닫지 않는 것을 볼 때 기다리는 시간 — 조용한 시간 (1초) 과 확인 간격 (0.2초) 보다 넉넉하게
HOLD_SECONDS = 4
CLOSE_TIMEOUT = 25


def isAlive(pid):
    # 시험이 직접 띄운 프로세스는 끝나도 거둘 때까지 좀비로 남는다
    state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()

    return bool(state) and not state.startswith("Z")


def waitUntil(condition, timeout=CLOSE_TIMEOUT):
    deadline = time.time() + timeout

    while time.time() < deadline:
        if condition():
            return True

        time.sleep(0.1)

    return False


class Lab:
    """시험 하나의 격리된 장비 — HOME · tmux 서버 · 메인 세션 m."""

    def __init__(self):
        self.root = Path(tempfile.mkdtemp(prefix="cs-")).resolve()
        self.sessions = self.root / ".claude" / "sessions"
        self.sessions.mkdir(parents=True)
        self.socketName = f"cs-{uuid.uuid4().hex[:8]}"
        self.checks = []
        self.processes = []
        self.claude = self.root / "bin" / "claude"
        self.claude.parent.mkdir()
        # 시스템 셸은 macOS 가 환경 변수를 가려 세션 구조를 읽지 못한다 — 가려지지 않는 실행 파일을 쓴다
        self.claude.symlink_to(sys.executable)
        self.env = {key: value for key, value in os.environ.items() if key not in CLEARED_ENV}
        self.env.update(HOME=str(self.root), PATH=f"{self.claude.parent}:{os.environ['PATH']}")
        self.tmux("new-session", "-d", "-s", "lab", "-x", "200", "-y", "60", "sleep 600")
        socketPath = self.tmux("display", "-p", "#{socket_path}")
        self.env["TMUX"] = f"{socketPath},0,0"
        self.worktree = self.root / "repo"
        subprocess.run(["git", "init", "-q", str(self.worktree)], check=True, env=self.env)
        self.main = self.openSession("m", promptedAt=self.now(-100))

    def now(self, offset=0):
        return int((time.time() + offset) * 1000)

    def tmux(self, *args):
        return subprocess.run(["tmux", "-L", self.socketName, "-f", "/dev/null", *args], capture_output=True, text=True, env=self.env).stdout.strip()

    def openSession(self, name, sessionId=None, env=None, window=False, **fields):
        """새 pane (window=True 면 새 window) 에 가짜 claude 를 띄우고 상태 파일을 쓴다. 기본은 100초 전부터 idle.
        이름이 m- 로 시작하면 메인 m 의 하위 세션이다 (spawn.sh 가 넘기는 환경 변수)."""
        env = {**({"CHILD_SESSION_MAIN": "m", "CHILD_SESSION_DEPTH": "1"} if name.startswith("m-") else {}), **(env or {})}
        pidFile = self.root / f"pid-{uuid.uuid4().hex}"
        code = f"import os,time; open({str(pidFile)!r}, 'w').write(str(os.getpid())); time.sleep(600)"
        envArgs = [part for key, value in env.items() for part in ("-e", f"{key}={value}")]
        place = ["new-window", "-d"] if window else ["split-window", "-d", "-t", "lab:0"]
        pane = self.tmux(*place, *envArgs, "-P", "-F", "#{pane_id}", f"{shlex.quote(str(self.claude))} -c {shlex.quote(code)}; exec sleep 600")
        self.tmux("select-layout", "-t", "lab:0", "tiled")

        if not waitUntil(lambda: pidFile.exists() and pidFile.read_text()):
            raise RuntimeError(f"가짜 세션이 뜨지 않음: {name}")

        session = {"pid": int(pidFile.read_text()), "sessionId": sessionId or str(uuid.uuid4()), "name": name, "kind": "interactive",
                   "cwd": str(self.root), "startedAt": self.now(-1000), "status": "idle", "statusUpdatedAt": self.now(-100), "tmux": f"lab:@0.{pane}"}
        session.update(fields)
        self.write(session)

        return session

    def write(self, session, **fields):
        session.update(fields)
        path = self.sessions / f"{session['pid']}.json"
        temporary = path.with_suffix(".tmp")
        temporary.write_text(json.dumps(session))
        temporary.replace(path)

    def paneOf(self, session):
        return session["tmux"].rpartition(".")[2]

    def hasPane(self, session):
        return self.paneOf(session) in self.tmux("list-panes", "-a", "-F", "#{pane_id}").split()

    def call(self, script, *args, caller=None, **env):
        caller = caller or self.main
        callEnv = {**self.env, "CLAUDE_PID": str(caller["pid"]), "CLAUDE_CODE_SESSION_ID": caller["sessionId"], **env}
        result = subprocess.run([sys.executable, str(script), *args], capture_output=True, text=True, env=callEnv, cwd=self.root)

        return result.returncode, result.stdout + result.stderr

    def schedule(self, session, *args, quiet="1", limit="600", worktree=True, **options):
        folder = ["--worktree", str(self.worktree)] if worktree else []

        return self.call(CLOSER, "schedule", "--session", session["sessionId"], *folder, "--quiet-seconds", quiet, "--limit-seconds", limit,
                         "--poll-seconds", "0.2", *args, **options)

    def answer(self, session=None):
        """메인이 완료 안내를 담은 답을 마치고, 일꾼들이 그것을 봄."""
        self.write(session or self.main, status="idle", statusUpdatedAt=self.now())
        waitUntil(lambda: all(record.get("answeredAt") or record["state"] != "waiting" for record in self.reservations()))

    def prompt(self):
        """메인이 답을 마친 뒤 사용자가 메인에 입력함."""
        self.answer()
        time.sleep(0.05)
        self.write(self.main, promptedAt=self.now())

    def folder(self, session):
        return self.root / ".local/state/claude-sessions/closing" / session["sessionId"]

    def reservations(self):
        return [json.loads(path.read_text()) for path in self.root.glob(".local/state/claude-sessions/closing/*/reservation.json")]

    def reservation(self, session):
        return json.loads((self.folder(session) / "reservation.json").read_text())

    def check(self, label, actual, expected=True):
        self.checks.append((label, actual, expected))

    def checkHeld(self, label, session, reason):
        """닫지 않고, 그 까닭이 reason 때문임을 본다."""
        time.sleep(HOLD_SECONDS)
        found = self.reservation(session)
        self.check(f"닫지 않음: {label}", [isAlive(session["pid"]), self.hasPane(session), reason in (found["reason"] or "")], [True, True, True])

    def checkClosed(self, label, session):
        closed = waitUntil(lambda: self.reservation(session)["state"] == "closed")
        self.check(f"닫음: {label}", [closed, isAlive(session["pid"]), self.hasPane(session)], [True, False, False])

    def cleanup(self):
        for folder in self.root.glob(".local/state/claude-sessions/closing/*/"):
            subprocess.run(["pkill", "-KILL", "-f", f"close-session.py watch {folder.name}"], env={**os.environ, "LC_ALL": "C"})

        for process in self.processes:
            process.kill()
            process.wait()

        # tmux 는 서버가 끝나도 소켓 파일을 남긴다
        socketPath = self.tmux("display-message", "-p", "#{socket_path}").strip()
        self.tmux("kill-server")

        if socketPath:
            Path(socketPath).unlink(missing_ok=True)

        shutil.rmtree(self.root, ignore_errors=True)


def testClose(lab):
    child = lab.openSession("m-a")
    sibling = lab.openSession("m-b")
    code, output = lab.schedule(child)
    lab.check("예약 출력에 남기는 법 · 다시 여는 법", [code, "cancel --keep --session" in output, f"claude --resume {child['sessionId']}" in output], [0, True, True])
    reopenLine = next(line for line in output.splitlines() if "claude --resume" in line)
    lab.check("다시 여는 명령이 하위 세션 환경 변수를 넘김", ["CHILD_SESSION_MAIN=m " in reopenLine, "CHILD_SESSION_DEPTH=1 " in reopenLine], [True, True])
    lab.checkHeld("완료 안내 뒤 사용자가 메인에 아직 입력하지 않음", child, "입력하길 기다림")
    lab.prompt()
    lab.checkClosed("입력 뒤 조용하면", child)
    lab.check("옆 세션과 메인은 그대로", [lab.hasPane(sibling), isAlive(sibling["pid"]), isAlive(lab.main["pid"])], [True, True, True])
    lab.check("목록에 닫힘과 다시 여는 법", all(text in lab.call(CLOSER, "list")[1] for text in ("m-a: 닫힘", "claude --resume")))


def testWindow(lab):
    child = lab.openSession("m-w", window=True)
    lab.schedule(child)
    lab.prompt()
    lab.checkClosed("자기 window 로 뜬 세션", child)


def testBusy(lab):
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("일하는 중", child, "busy")
    lab.write(child, status="idle", statusUpdatedAt=lab.now())
    lab.checkClosed("일이 끝나고 조용해진 뒤", child)


def testWorksAgain(lab):
    child = lab.openSession("m-a")
    lab.schedule(child, quiet="6")
    lab.prompt()
    time.sleep(4)
    lab.write(child, status="busy", statusUpdatedAt=lab.now())
    time.sleep(0.5)
    lab.write(child, status="idle", statusUpdatedAt=lab.now())
    # 사용자 입력부터만 세면 이 기다림 (4초) 안에 닫힌다 (4 + 0.5 + 4 > 6)
    lab.checkHeld("기다리는 중 다시 일하면 처음부터 셈", child, "조용한 시간")
    lab.checkClosed("다시 일한 뒤 조용해지면", child)


def testDirty(lab):
    child = lab.openSession("m-a")
    (lab.worktree / "new.txt").write_text("x")
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("커밋 안 한 변경", child, "커밋 안 한 변경")
    (lab.worktree / "new.txt").unlink()
    lab.checkClosed("변경이 없어진 뒤 (예약은 끝나지 않고 기다림)", child)


def testBackgroundWork(lab):
    child = lab.openSession("m-a", status="shell")
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("백그라운드 작업", child, "shell")
    lab.write(child, status="waiting", statusUpdatedAt=lab.now(-50))
    lab.checkHeld("사용자 답을 기다림", child, "waiting")


def testPaneReused(lab):
    child = lab.openSession("m-a")
    other = lab.openSession("other")
    lab.write(child, tmux=other["tmux"])
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("상태 파일의 pane 에 다른 세션이 떠 있음", child, "자리 (pane")
    lab.check("그 pane 의 다른 세션도 그대로", [isAlive(other["pid"]), lab.hasPane(other)], [True, True])


def testSessionIdChanged(lab):
    child = lab.openSession("m-a")
    original = dict(child)
    lab.schedule(child, quiet="2")
    lab.write(child, sessionId=str(uuid.uuid4()))
    lab.prompt()
    lab.checkHeld("같은 pane 의 세션 ID 가 바뀜", original, "다른 대화로 바뀜")


def testStateFileMissing(lab):
    child = lab.openSession("m-a")
    lab.schedule(child, quiet="2")
    (lab.sessions / f"{child['pid']}.json").unlink()
    lab.prompt()
    lab.checkHeld("상태 파일 없음", child, "확인할 수 없음")
    lab.check("떠 있지 않은 세션은 예약하지 않음", lab.schedule(child)[0], 3)


def testStatusTimeMissing(lab):
    child = lab.openSession("m-a", statusUpdatedAt=None)
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("상태가 바뀐 시각을 모름", child, "조용한 시간")


def testCancel(lab):
    first = lab.openSession("m-a")
    second = lab.openSession("m-b")
    lab.schedule(first, quiet="2")
    lab.schedule(second, quiet="2")
    lab.check("부른 세션 자신의 예약을 풂", "m-a" in lab.call(CLOSER, "cancel", "--reason", "남겨 둠", caller=first)[1])
    lab.check("--all 은 남은 것 모두", "m-b" in lab.call(CLOSER, "cancel", "--all")[1])
    lab.prompt()
    lab.checkHeld("풀기 (자기 예약)", first, "남겨 둠")
    lab.checkHeld("풀기 (--all)", second, "")
    lab.schedule(first)
    lab.prompt()
    lab.checkClosed("푼 뒤 다시 예약하면", first)


def testLimit(lab):
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child, limit="2")
    lab.prompt()
    lab.checkHeld("상한을 넘김", child, "상한을 넘김 — busy")
    lab.write(child, status="idle", statusUpdatedAt=lab.now(-50))
    time.sleep(1)
    lab.check("상한을 넘긴 예약은 나중에 조용해져도 닫지 않음", [lab.reservation(child)["state"], isAlive(child["pid"])], ["kept", True])


def writeRestartPlan(lab, child, **target):
    """restart-sessions 가 그 세션을 닫았다 다시 연 기록 (restart.py 가 쓰는 plan.json 꼴)."""
    path = lab.root / ".local/state/claude-sessions/restart-20270101-000000/plan.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"targets": [{"sessionId": child["sessionId"], "pid": child["pid"], **target}]}))


def testReopened(lab):
    """restart-sessions 로 다시 열려 pid · pane 이 바뀌고, 메인은 /clear 로 세션 ID 가 바뀜."""
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    writeRestartPlan(lab, child, state="closing")
    os.kill(child["pid"], signal.SIGKILL)
    time.sleep(1)
    lab.check("restart-sessions 가 다시 여는 동안 예약을 끝내지 않음", lab.reservation(child)["state"], "waiting")
    reopened = lab.openSession("m-a", sessionId=child["sessionId"], window=True)
    writeRestartPlan(lab, child, state="reopened", newPid=reopened["pid"])
    lab.write(lab.main, sessionId=str(uuid.uuid4()))
    lab.check("메인이 /clear 한 뒤에도 목록에 나옴", "m-a: 닫기 예약됨" in lab.call(CLOSER, "list")[1])
    lab.prompt()
    lab.checkClosed("다시 열려 바뀐 pid · pane 을 따라가 닫음", reopened)
    lab.check("옛 pane 은 건드리지 않음", lab.hasPane(child))


def testReopenedByHand(lab):
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    os.kill(child["pid"], signal.SIGKILL)
    reopened = lab.openSession("m-a", sessionId=child["sessionId"], window=True)
    lab.prompt()
    lab.checkHeld("닫힌 뒤 손으로 다시 연 세션 (예약이 끝남)", reopened, "세션이 끝났거나")
    lab.check("대상이 사라지면 예약이 끝남", lab.reservation(child)["state"], "ended")


def testUnrelatedTarget(lab):
    """관계없는 메인 세션과 다른 메인의 하위 세션은 예약하지 않고, 예약한 뒤라도 닫지 않는다."""
    unrelated = lab.openSession("proj")
    foreign = lab.openSession("proj-a", env={"CHILD_SESSION_MAIN": "proj", "CHILD_SESSION_DEPTH": "1"})
    lab.check("관계없는 세션은 예약하지 않음", [lab.schedule(unrelated)[0], lab.schedule(foreign)[0]], [3, 3])
    child = lab.openSession("m-a")
    lab.schedule(child, quiet="2")
    waitUntil(lambda: lab.reservation(child).get("workerPid"))
    lab.call(CLOSER, "cancel", caller=child)
    forged = {**lab.reservation(child), "sessionId": unrelated["sessionId"], "pid": unrelated["pid"], "state": "waiting", "token": "forged"}
    lab.folder(unrelated).mkdir()
    (lab.folder(unrelated) / "reservation.json").write_text(json.dumps(forged))
    lab.processes.append(subprocess.Popen([sys.executable, str(CLOSER), "watch", unrelated["sessionId"], "forged"], env=lab.env,
                                          stdout=subprocess.DEVNULL))
    lab.prompt()
    lab.checkHeld("닫기 직전에도 이 메인의 하위 세션이 아님", unrelated, "하위 세션인지 확인할 수 없음")


def testNotice(lab):
    """메인의 입력 가운데 사용자가 안내를 보고 친 것만 센다."""
    child = lab.openSession("m-a")
    lab.write(lab.main, status="busy", statusUpdatedAt=lab.now())
    lab.schedule(child)
    lab.write(lab.main, promptedAt=lab.now())
    lab.checkHeld("메인이 답하는 중에 친 입력", child, "입력하길 기다림")
    lab.answer()
    lab.checkHeld("답하는 중에 친 입력은 답이 끝난 뒤에도 세지 않음", child, "입력하길 기다림")
    os.kill(lab.main["pid"], signal.SIGKILL)
    lab.main = lab.openSession("m", sessionId=lab.main["sessionId"], window=True, startedAt=lab.now(-2), promptedAt=lab.now(), status="busy")
    lab.checkHeld("메인이 다시 열리며 받은 첫 지시", child, "입력하길 기다림")
    lab.write(lab.main, startedAt=lab.now(-100), promptedAt=lab.now())
    lab.checkClosed("다시 열린 메인에 사용자가 입력한 뒤", child)


@contextlib.contextmanager
def typingIn(lab, session):
    """tmux 접속 하나가 그 pane 을 띄워 두고 보내지 않은 초안을 쓴다. 돌려준 함수를 부르면 손을 멈춘다 (접속은 남는다)."""
    lab.tmux("select-window", "-t", lab.paneOf(session))
    lab.tmux("select-pane", "-t", lab.paneOf(session))
    clientPid, terminal = pty.fork()

    if clientPid == 0:
        os.environ.pop("TMUX", None)
        os.environ["TERM"] = "xterm"
        os.execvp("tmux", ["tmux", "-L", lab.socketName, "attach"])

    stopped = threading.Event()

    def readTerminal():
        with contextlib.suppress(OSError):
            while os.read(terminal, 9999):
                pass

    def typeDraft():
        while not stopped.wait(0.2):
            os.write(terminal, b"x")

    threading.Thread(target=readTerminal, daemon=True).start()
    typing = threading.Thread(target=typeDraft, daemon=True)
    typing.start()

    def stopTyping():
        stopped.set()
        typing.join()

    try:
        waitUntil(lambda: lab.paneOf(session) in lab.tmux("list-clients", "-F", "#{pane_id}"))
        yield stopTyping
    finally:
        stopTyping()
        os.kill(clientPid, signal.SIGKILL)
        os.waitpid(clientPid, 0)


def testWatched(lab):
    child = lab.openSession("m-a", window=True)

    with typingIn(lab, child) as stopTyping:
        # client_activity 는 초 단위라 조용한 시간을 넉넉히
        lab.schedule(child, quiet="3")
        lab.prompt()
        time.sleep(2)
        lab.checkHeld("보고 있는 pane 에 초안을 쓰는 중", child, "보고 있음")
        stopTyping()
        lab.checkClosed("보고만 있고 키를 치지 않은 지 오래되면", child)


def testKeep(lab):
    child = lab.openSession("m-a")
    lab.schedule(child, quiet="600")
    lab.call(CLOSER, "cancel", "--keep", "--reason", "남겨 둬", caller=child)
    code, output = lab.schedule(child)
    lab.check("남겨 두라고 한 세션은 다음 예약을 거절", [code, "직접 말했을 때만 --override-keep" in output, lab.reservation(child)["state"]], [3, True, "cancelled"])
    lab.prompt()
    lab.checkHeld("남겨 두라고 함", child, "남겨 둬")
    lab.check("닫으라고 하면 (--override-keep) 예약함", lab.schedule(child, "--override-keep")[0], 0)
    lab.prompt()
    lab.checkClosed("남김을 덮어쓴 예약", child)
    early = lab.openSession("m-b")
    lab.call(CLOSER, "cancel", "--keep", "--session", early["sessionId"])
    lab.check("예약하기 전에 남겨 두라고 해도 지킴", lab.schedule(early)[0], 3)
    lab.call(CLOSER, "cancel", "--override-keep", "--session", early["sessionId"])
    lab.check("바로 닫으며 남김을 지우면 다시 열었을 때 예약함", lab.schedule(early)[0], 0)


def testBrokenRecord(lab):
    child = lab.openSession("m-a")
    lab.schedule(child)
    (lab.folder(child) / "reservation.json").write_text("{깨짐")
    output = lab.call(CLOSER, "list")[1]
    lab.check("깨진 예약 기록이 목록에 드러남", ["깨져" in output, child["sessionId"] in output], [True, True])
    time.sleep(HOLD_SECONDS)
    lab.check("닫지 않음: 깨진 예약 기록", isAlive(child["pid"]))


def testRescheduled(lab):
    """다시 예약하면 앞 일꾼은 물러난다."""
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    waitUntil(lambda: lab.reservation(child).get("workerPid"))
    firstPid = lab.reservation(child)["workerPid"]
    lab.schedule(child)
    lab.check("다시 예약하면 앞 일꾼이 끝남", waitUntil(lambda: not isAlive(firstPid), 5))


def testLock(lab):
    """일꾼이 기록을 고치는 동안 (잠금을 쥔 동안) 풀기가 끼어들지 않는다."""
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)

    with open(lab.folder(child).parent / "lock", "w") as lockFile:
        fcntl.flock(lockFile, fcntl.LOCK_EX)
        cancelling = subprocess.Popen([sys.executable, str(CLOSER), "cancel", "--all"], env=lab.env, stdout=subprocess.DEVNULL)
        time.sleep(2)
        lab.check("잠금을 쥔 동안 풀기가 기다림", [cancelling.poll(), lab.reservation(child)["state"]], [None, "waiting"])

    cancelling.wait()
    lab.check("잠금이 풀리면 풀림", lab.reservation(child)["state"], "cancelled")


def testGitUnreadable(lab):
    child = lab.openSession("m-a")
    lab.schedule(child, "--worktree", str(lab.root / "gone"))
    lab.prompt()
    lab.checkHeld("git status 를 확인할 수 없음", child, "확인할 수 없음")


def startTeammate(lab, *args):
    lab.processes.append(subprocess.Popen([str(lab.claude), "-c", "import time; time.sleep(600)", "--team-name", "t", *args], env=lab.env))


def testTeammate(lab):
    child = lab.openSession("m-a")
    startTeammate(lab, "--parent-session-id", child["sessionId"])
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("팀원이 남음", child, "팀원")
    lab.processes[0].kill()
    lab.processes[0].wait()
    lab.checkClosed("팀원이 끝난 뒤", child)


def testLiveChild(lab):
    child = lab.openSession("m-a")
    grandchild = lab.openSession("m-a-x", env={"CHILD_SESSION_DEPTH": "2"})
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("하위 세션이 남음", child, "하위 세션이 남아")
    os.kill(grandchild["pid"], signal.SIGKILL)
    lab.checkClosed("하위 세션이 닫힌 뒤", child)
    first = lab.openSession("m-b")
    sibling = lab.openSession("m-b-c")
    lab.schedule(first)
    lab.prompt()
    lab.checkClosed("이름만 겹치는 형제가 떠 있음", first)
    lab.check("그 형제는 그대로", isAlive(sibling["pid"]))


def testCoordinatorParent(lab):
    """조율 하위 세션이 건 예약은 사용자가 대화하는 메인의 입력을 본다."""
    coordinator = lab.openSession("m-c")
    child = lab.openSession("m-c-x", env={"CHILD_SESSION_DEPTH": "2"})
    lab.schedule(child, caller=coordinator, CHILD_SESSION_MAIN="m")
    lab.write(coordinator, statusUpdatedAt=lab.now(), promptedAt=lab.now(1))
    lab.checkHeld("조율 하위 세션에만 입력이 옴", child, "보고 m 에")
    lab.prompt()
    lab.checkClosed("메인에 입력이 온 뒤", child)


def testArguments(lab):
    child = lab.openSession("m-a")
    lab.check("작업 폴더를 말하지 않으면 예약하지 않음", lab.schedule(child, worktree=False)[0], 2)
    lab.check("자기 세션은 예약하지 않음", lab.schedule(child, caller=child)[0], 3)
    lab.schedule(child, quiet="600")
    waitUntil(lambda: lab.reservation(child).get("workerPid"))
    workerPid = lab.reservation(child)["workerPid"]
    os.kill(workerPid, signal.SIGKILL)
    waitUntil(lambda: not isAlive(workerPid))
    lab.check("지켜보던 프로세스가 죽은 예약이 드러남", "예약이 끊김" in lab.call(CLOSER, "list")[1])


def testSpawnResumeCancels(lab):
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    transcript = lab.root / ".claude" / "projects" / "p" / f"{child['sessionId']}.jsonl"
    transcript.parent.mkdir(parents=True)
    transcript.touch()
    (lab.root / "brief.md").write_text("# 브리프\n")
    # 가짜 claude 는 실행 인자를 알아듣지 못하고 바로 끝난다 — 여기서는 예약이 풀리는 것만 본다
    subprocess.run(["bash", str(SPAWN), "--parent", "m", "--suffix", "a", "--brief", str(lab.root / "brief.md"), "--cwd", str(lab.root),
                    "--resume", child["sessionId"]], capture_output=True, env={**lab.env, "TMUX_PANE": lab.paneOf(lab.main)})
    found = lab.reservation(child)
    lab.check("후속 문의로 다시 열면 옛 예약이 풀림", [found["state"], found["reason"]], ["cancelled", "후속 문의로 다시 엶"])


def writeFakeHerdr(lab, session):
    """foreground 가 그 세션인 hc — 부른 인자를 적는다."""
    fake = lab.claude.parent / "hc"
    fake.write_text(f"#!/bin/sh\necho \"$*\" >> {shlex.quote(str(lab.root / 'hc.log'))}\necho '{{\"foreground\": {{\"pid\": {session['pid']}}}}}'\n")
    fake.chmod(0o755)


def testHerdr(lab):
    child = lab.openSession("m-a", env={"HC_TERMINAL_ID": "t9"}, tmux="")
    writeFakeHerdr(lab, child)
    lab.schedule(child)
    lab.prompt()
    closed = waitUntil(lambda: lab.reservation(child)["state"] == "closed")
    calls = (lab.root / "hc.log").read_text().split("\n")
    lab.check("닫음: Herdr 는 claude 만 끝내고 터미널은 남김 (hc 는 get 만)",
              [closed, isAlive(child["pid"]), {line.split()[0] for line in calls if line}, "t9 은 남음" in lab.reservation(child)["reason"]],
              [True, False, {"get"}, True])


def forget(lab, *args, **options):
    return lab.call(RESTART, "--prefix", "m", "--close", "--forget", "--worktree", str(lab.worktree), "--read-seconds", "2", "--timeout", "30", *args, **options)


def openBundleChild(lab, **fields):
    return lab.openSession("m-a", **fields)


def readForgetLog(lab):
    return "".join(path.read_text() for path in lab.root.glob(".local/state/claude-sessions/restart-*/log"))


def testForget(lab):
    child = openBundleChild(lab)
    other = lab.openSession("m-two", env={"CHILD_SESSION_MAIN": "m-two"})
    lab.write(lab.main, status="busy", statusUpdatedAt=lab.now())
    code, output = forget(lab)
    time.sleep(HOLD_SECONDS)
    lab.check("메인 닫기: 닫지 않을 수 있음을 알림", ["조건이 맞으면" in output, "백그라운드 명령이 남아 있거나" in output], [True, True])
    lab.check("메인 닫기: 답하는 동안은 아무것도 닫지 않음", [code, isAlive(lab.main["pid"]), isAlive(child["pid"])], [0, True, True])
    lab.write(lab.main, status="idle", statusUpdatedAt=lab.now())
    closed = waitUntil(lambda: "끝 — 모두 닫음" in readForgetLog(lab))
    lab.check("메인 닫기: 답이 끝나면 하위 세션과 메인을 닫음",
              [closed, isAlive(child["pid"]), isAlive(lab.main["pid"]), lab.hasPane(child), lab.hasPane(lab.main)], [True, False, False, False, False])
    log = readForgetLog(lab)
    lab.check("메인 닫기: 하위 세션부터", 0 <= log.find("m-a: closed") < log.find("m: closed"))
    lab.check("메인 닫기: 닫아 둔 묶음에 남지 않음", list(lab.root.glob(".local/state/claude-sessions/parked/*")), [])
    lab.check("메인 닫기: 이름만 비슷한 세션은 두고 알림", [isAlive(other["pid"]), "두는 세션: m-two" in output], [True, True])


def testForgetBlocked(lab):
    child = openBundleChild(lab, status="shell")
    (lab.worktree / "new.txt").write_text("x")
    code, output = forget(lab)
    lab.check("메인 닫기: 남은 것이 있으면 닫지 않고 모두 알림", [code, "m-a: shell" in output, "커밋 안 한 변경" in output], [3, True, True])
    (lab.worktree / "new.txt").unlink()
    lab.write(child, status="idle")
    lab.check("메인 닫기: 하위 세션이 부르면 거절", forget(lab, caller=child, CHILD_SESSION_DEPTH="1")[0], 3)
    lab.write(lab.main, status="idle", statusUpdatedAt=lab.now(2))
    forget(lab)
    time.sleep(1)
    lab.write(lab.main, promptedAt=lab.now())
    stopped = waitUntil(lambda: "닫지 않음: 사용자가 다시 말을 걺" in readForgetLog(lab))
    lab.check("메인 닫기: 그 사이 말을 걸면 닫지 않음", [stopped, isAlive(child["pid"]), isAlive(lab.main["pid"])], [True, True, True])


def testForgetChangedLater(lab):
    child = openBundleChild(lab)
    lab.write(lab.main, statusUpdatedAt=lab.now(1))
    forget(lab)
    (lab.worktree / "new.txt").write_text("x")
    stopped = waitUntil(lambda: "닫지 않음: m-a: 커밋 안 한 변경" in readForgetLog(lab))
    lab.check("메인 닫기: 답하는 사이 걸리는 것이 생기면 닫지 않음", [stopped, isAlive(child["pid"]), isAlive(lab.main["pid"])], [True, True, True])


def testForgetBackground(lab):
    child = openBundleChild(lab)
    lab.write(lab.main, status="busy", statusUpdatedAt=lab.now())
    forget(lab)
    lab.write(lab.main, status="shell", statusUpdatedAt=lab.now())
    stopped = waitUntil(lambda: "닫지 않음: 백그라운드 작업이 남아 있음" in readForgetLog(lab))
    lab.check("메인 닫기: 답이 끝나도 백그라운드 명령이 남으면 닫지 않음", [stopped, isAlive(child["pid"]), isAlive(lab.main["pid"])], [True, True, True])


def testForgetWatched(lab):
    child = openBundleChild(lab)

    with typingIn(lab, child):
        code, output = forget(lab)

    lab.check("메인 닫기: 하위 세션 pane 에 초안을 쓰는 중이면 닫지 않음", [code, "m-a: 사용자가 이 pane 을 보고 있음" in output], [3, True])
    lab.check("메인 닫기: 그때 둘 다 그대로", [isAlive(child["pid"]), isAlive(lab.main["pid"])], [True, True])


def testForgetOther(lab):
    other = lab.openSession("proj")
    args = ("--prefix", "proj", "--close", "--forget", "--no-worktree", "--read-seconds", "1")
    codes = [lab.call(RESTART, *args)[0], lab.call(RESTART, *args, caller={"pid": 99999999, "sessionId": "none"})[0]]
    time.sleep(HOLD_SECONDS)
    lab.check("메인 닫기: 다른 묶음이거나 부른 세션을 찾지 못하면 거절", [codes, isAlive(other["pid"])], [[3, 3], True])
    # 하위 세션 m-a 는 --prefix m 의 대상에 들지만 그 묶음의 메인이 아니다
    child = openBundleChild(lab)
    code, _ = forget(lab, caller=child, CHILD_SESSION_DEPTH="")
    time.sleep(HOLD_SECONDS)
    lab.check("메인 닫기: 깊이를 모르는 하위 세션이 메인의 묶음을 부르면 거절", [code, isAlive(child["pid"]), isAlive(lab.main["pid"])], [3, True, True])


class FakeClock:
    """쉬면 그만큼 가는 시계. sleepAt 번째 쉼에서 장비가 8시간 잠든다."""

    def __init__(self, sleepAt):
        self.current = 1_000_000.0
        self.sleepAt = sleepAt
        self.count = 0
        self.wokeAt = None

    def time(self):
        return self.current

    def sleep(self, seconds):
        self.count += 1
        self.current += seconds

        if self.count == self.sleepAt:
            self.current += 8 * 3600
            self.wokeAt = self.current


def loadScript(path):
    spec = importlib.util.spec_from_file_location(path.stem.replace("-", "_"), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    return module


def watchWithClock(clock, sleepAtCheck=None, noticedAt=0, blockedUntil=0):
    """일꾼의 반복을 가짜 시계로 돌려 끝난 꼴을 돌려준다 — (닫은 시각, 남긴 사유). sleepAtCheck 번째 확인 도중에 8시간 잠들고,
    noticedAt 초 뒤에 사용자가 안내를 보며, blockedUntil 초까지는 커밋 안 한 변경이 있다."""
    closer = loadScript(CLOSER)
    startedAt = clock.time()
    reservation = {"scheduledAt": startedAt, "limitSeconds": closer.LIMIT_SECONDS, "pollSeconds": closer.POLL_SECONDS, "token": "t",
                   "quietSeconds": closer.QUIET_SECONDS, "noticeName": "m", "name": "m-a", "worktrees": [], "pid": 1, "state": "waiting"}
    ended = []
    checks = []

    def update(sessionId, token, changes):
        if changes.get("state"):
            ended.append((None, changes["reason"]))

        reservation.update(changes)

        return None if ended else dict(reservation)

    def findBlocker(info, worktrees):
        checks.append(clock.time())

        if len(checks) == sleepAtCheck:
            clock.current += 8 * 3600
            clock.wokeAt = clock.current

        return "커밋 안 한 변경" if clock.time() < startedAt + blockedUntil else None

    closer.time = clock
    closer.updateWaiting = update
    closer.readNotice = lambda found: {"noticedAt": startedAt + noticedAt} if clock.time() >= startedAt + noticedAt else {}
    closer.findTarget = lambda found: ({"status": "idle", "name": "m-a"}, None)
    closer.closeSession = lambda found, info: ended.append((clock.time(), None))
    closer.hasLiveChild = lambda info: False
    closer.restart.isQuiet = lambda info, seconds: True
    closer.restart.findCloseBlocker = findBlocker

    with contextlib.redirect_stdout(io.StringIO()):
        closer.watch("s", "t")

    return ended[0]


def checkClock():
    """시계에 기댄 것 — 잠자기와 상한. [(라벨, 실제, 기대)]."""
    quiet = 1800
    atRest = FakeClock(sleepAt=10)
    closedAt, _ = watchWithClock(atRest)
    atCheck = FakeClock(sleepAt=-1)
    closedAfterCheck, _ = watchWithClock(atCheck, sleepAtCheck=1)
    friday = FakeClock(sleepAt=10)
    monday = 3 * 86400
    seenOnMonday = watchWithClock(friday, noticedAt=monday)
    blocked = FakeClock(sleepAt=10)
    limited = watchWithClock(blocked, blockedUntil=10 * 86400)
    unseen = FakeClock(sleepAt=-1)
    neverSeen = watchWithClock(unseen, noticedAt=30 * 86400)

    return [
        ("쉬는 동안 잠들었다 깨면 조용한 시간을 처음부터 셈", quiet <= closedAt - atRest.wokeAt <= quiet + 30, True),
        ("확인하는 동안 잠들었다 깨도 처음부터 셈", quiet <= closedAfterCheck - atCheck.wokeAt <= quiet + 30, True),
        ("사흘 뒤에 안내를 봐도 그때부터 세어 닫음", monday + quiet <= (seenOnMonday[0] or 0) - 1_000_000 <= monday + quiet + 30, True),
        ("상한은 안내를 본 뒤 깨어 있던 하루", [limited[0], "상한을 넘김" in limited[1],
                                  86400 + 8 * 3600 <= blocked.time() - 1_000_000 <= 86400 + 8 * 3600 + 60], [None, True, True]),
        ("안내를 끝내 보지 않으면 이레 뒤 남김", [neverSeen[0], "보지 않은 채" in neverSeen[1]], [None, True]),
    ]


def checkLastLook():
    """닫기 직전에 다시 보는 것 — 상태가 바뀜 · 예약이 풀림. [(라벨, 실제, 기대)]."""
    closer = loadScript(CLOSER)
    closed = []
    info = {"pid": 1, "sessionId": "s", "name": "m-a", "status": "idle"}
    reservation = {"sessionId": "s", "token": "t", "name": "m-a"}
    closer.findSeat = lambda found, seen: ({"kind": "tmux", "pane": "%1"}, None)
    closer.restart.closeTarget = lambda target, path, plan: closed.append(target) or target.update(state="closed")
    closer.finish = lambda *args: None
    closer.updateWaiting = lambda *args: dict(reservation)
    closer.restart.readSessionFile = lambda pid: {**info, "status": "busy"}
    changed = closer.closeSession(reservation, info)
    closer.restart.readSessionFile = lambda pid: dict(info)
    closer.updateWaiting = lambda *args: None
    cancelled = closer.closeSession(reservation, info)
    closedEarly = len(closed)
    closer.updateWaiting = lambda *args: dict(reservation)
    closer.closeSession(reservation, info)

    return [
        ("닫기 직전에 상태가 바뀌었거나 예약이 풀렸으면 닫지 않음", [changed, cancelled, closedEarly], ["닫기 직전에 세션 상태가 바뀜", None, 0]),
        ("둘 다 그대로면 닫음", len(closed), 1),
    ]


def checkForgetLastLook():
    """--forget 이 하위 세션을 닫는 사이 메인이 다시 일하기 시작하면 메인은 닫지 않는다."""
    restart = loadScript(RESTART)
    status = {"m-a": None, "m": None}
    closed = []
    restart.waitForReader = lambda target, plan: None
    restart.findTargetBlocker = lambda target, worktrees: status[target["name"]]
    restart.savePlan = lambda path, plan: None

    def closeTarget(target, path, plan):
        closed.append(target["name"])
        target["state"] = "closed"
        status["m"] = "busy"

    restart.closeTarget = closeTarget
    targets = [{"name": "m-a", "self": False, "state": "pending"}, {"name": "m", "self": True, "state": "pending"}]

    with contextlib.redirect_stdout(io.StringIO()):
        problem = restart.closeForgotten(Path("plan.json"), {"targets": targets, "worktrees": []})

    return [("메인 닫기: 앞 세션을 닫는 사이 다시 일하면 거기서 멈춤", [closed, problem], [["m-a"], "m: busy"])]


def checkTeammates():
    """팀원을 가리지 못할 때 — 리드를 모름 · ps 실패 · 인자를 못 읽음. [(라벨, 실제, 기대)]."""
    restart = loadScript(RESTART)
    remains, unknown = "팀원이 남아 있음", "팀원이 있는지 확인할 수 없음"

    def look(returncode, output, argv, alive=True):
        restart.run = lambda args, check=False: subprocess.CompletedProcess(args, returncode, output, "")
        restart.readProcArgs = lambda pid: (argv, {}) if argv else None
        restart.isAlive = lambda pid: alive

        return restart.findTeammateBlocker("s")

    def lookTwice():
        reads = [None, (["claude", "--team-name", "t", "--parent-session-id", "other"], {})]
        restart.readProcArgs = lambda pid: reads.pop(0)

        return restart.findTeammateBlocker("s")

    line = "77 claude --team-name t\n"
    restart.time = FakeClock(sleepAt=-1)

    return [
        ("팀원: 리드를 모르면 남은 것으로 봄", look(0, line, ["claude", "--team-name", "t"]), remains),
        ("팀원: 다른 세션의 팀원은 막지 않음", look(0, line, ["claude", "--team-name", "t", "--parent-session-id", "other"]), None),
        ("팀원: ps 가 실패하면 확인할 수 없음", [look(1, "", None), look(0, "", None)], [unknown, unknown]),
        ("팀원: 살아 있는데 인자를 못 읽으면 확인할 수 없음", look(0, line, None), unknown),
        ("팀원: 처음에만 인자를 못 읽으면 다시 읽은 값으로 봄", lookTwice(), None),
        ("팀원: 그 사이 끝난 프로세스는 막지 않음", look(0, line, None, alive=False), None),
        ("보고 있는 사람을 확인할 수 없으면 닫지 않음", "확인할 수 없음" in (look(1, "", None) and restart.findWatcherBlocker("%1", 1)), True),
    ]


def runTest(test):
    lab = Lab()

    try:
        test(lab)
    except Exception as error:
        lab.check(f"{test.__name__} 이 끝까지 돎", repr(error), None)
    finally:
        lab.cleanup()

    return lab.checks


def main():
    tests = [value for name, value in globals().items() if name.startswith("test") and callable(value)]

    skipped = 0

    if not shutil.which("tmux"):
        skipped = len(tests)
        tests = []

    with ThreadPoolExecutor(max_workers=8) as pool:
        checks = [check for result in pool.map(runTest, tests) for check in result]

    checks += checkClock() + checkLastLook() + checkForgetLastLook() + checkTeammates()
    failed = 0

    for label, actual, expected in checks:
        if actual == expected:
            print(f"ok   {label}")
            continue

        failed += 1
        print(f"FAIL {label} — {actual!r} != {expected!r}")

    print(f"통과 {len(checks) - failed} · 실패 {failed}")

    if skipped:
        print(f"건너뜀 {skipped}개 — tmux 가 없어 세션을 띄우는 시험을 돌지 못함")

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
