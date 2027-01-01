#!/usr/bin/env python3
"""끝난 세션 닫기 시험 — child-session close-session.py (예약 · 풀기 · 목록) 와 restart-sessions restart.py 의 --close --forget.

    python3 tests/close_session_test.py

시험마다 HOME · 상태 폴더 · tmux 서버 (tmux -L) 를 따로 두고, 세션은 이름이 claude 인 가짜 프로세스와 가짜 세션 상태 파일로 만든다.
스크립트가 부르는 tmux 는 $TMUX 로 그 서버만 가리킨다 — 열려 있는 실제 세션 · pane 은 건드리지 않는다.
"""
import contextlib
import importlib.util
import io
import json
import os
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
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
        """새 pane (window=True 면 새 window) 에 가짜 claude 를 띄우고 상태 파일을 쓴다. 기본은 100초 전부터 idle."""
        pidFile = self.root / f"pid-{uuid.uuid4().hex}"
        code = f"import os,time; open({str(pidFile)!r}, 'w').write(str(os.getpid())); time.sleep(600)"
        envArgs = [part for key, value in (env or {}).items() for part in ("-e", f"{key}={value}")]
        place = ["new-window", "-d"] if window else ["split-window", "-d", "-t", "lab:0"]
        pane = self.tmux(*place, *envArgs, "-P", "-F", "#{pane_id}", f"{shlex.quote(str(self.claude))} -c {shlex.quote(code)}; exec sleep 600")
        self.tmux("select-layout", "-t", "lab:0", "tiled")

        if not waitUntil(lambda: pidFile.exists() and pidFile.read_text()):
            raise RuntimeError(f"가짜 세션이 뜨지 않음: {name}")

        session = {"pid": int(pidFile.read_text()), "sessionId": sessionId or str(uuid.uuid4()), "name": name, "kind": "interactive",
                   "cwd": str(self.root), "status": "idle", "statusUpdatedAt": self.now(-100), "tmux": f"lab:@0.{pane}"}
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

    def prompt(self, session=None):
        """사용자가 그 세션에 입력함."""
        self.write(session or self.main, promptedAt=self.now(1))

    def reservation(self, session):
        return json.loads((self.root / ".local/state/claude-sessions/closing" / session["sessionId"] / "reservation.json").read_text())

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
        for path in self.root.glob(".local/state/claude-sessions/closing/*/reservation.json"):
            workerPid = json.loads(path.read_text()).get("workerPid")

            if workerPid and isAlive(workerPid):
                os.kill(workerPid, signal.SIGKILL)

        for process in self.processes:
            process.kill()
            process.wait()

        self.tmux("kill-server")
        shutil.rmtree(self.root, ignore_errors=True)


def testClose(lab):
    child = lab.openSession("m-a")
    sibling = lab.openSession("m-b")
    code, output = lab.schedule(child)
    lab.check("예약 출력에 남기는 법 · 다시 여는 법", [code, "cancel --session" in output, f"claude --resume {child['sessionId']}" in output], [0, True, True])
    lab.checkHeld("완료 안내 뒤 사용자가 메인에 아직 입력하지 않음", child, "입력하길 기다림")
    lab.prompt()
    lab.checkClosed("입력 뒤 조용하면", child)
    lab.check("옆 세션과 메인은 그대로", [lab.hasPane(sibling), isAlive(sibling["pid"]), isAlive(lab.main["pid"])], [True, True, True])
    lab.check("목록에 닫힘과 다시 여는 법", all(text in lab.call(CLOSER, "list")[1] for text in ("m-a: 닫힘", "claude --resume")))


def testWindowAndNow(lab):
    child = lab.openSession("m-w", window=True)
    lab.schedule(child, "--now")
    lab.checkClosed("자기 window 로 뜬 세션 · --now 는 입력을 기다리지 않음", child)


def testBusy(lab):
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("일하는 중", child, "busy")
    lab.write(child, status="idle", statusUpdatedAt=lab.now())
    lab.checkClosed("일이 끝나고 조용해진 뒤", child)


def testWorksAgain(lab):
    child = lab.openSession("m-a")
    lab.schedule(child, quiet="7")
    lab.prompt()
    time.sleep(3)
    lab.write(child, status="busy", statusUpdatedAt=lab.now())
    time.sleep(1)
    lab.write(child, status="idle", statusUpdatedAt=lab.now())
    # 앞서 잰 시간을 이어 세면 이 기다림 안에 닫힌다 (3 + 1 + 4 > 7)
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
    lab.checkHeld("같은 pane 의 세션 ID 가 바뀜", original, "떠 있지 않음")


def testStateFileMissing(lab):
    child = lab.openSession("m-a")
    lab.schedule(child, quiet="2")
    (lab.sessions / f"{child['pid']}.json").unlink()
    lab.prompt()
    lab.checkHeld("상태 파일 없음", child, "떠 있지 않음")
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


def testReopened(lab):
    """restart-sessions 로 다시 열려 pid · pane 이 바뀌고, 메인은 /clear 로 세션 ID 가 바뀜."""
    child = lab.openSession("m-a", status="busy")
    lab.schedule(child)
    os.kill(child["pid"], signal.SIGKILL)
    reopened = lab.openSession("m-a", sessionId=child["sessionId"], window=True)
    lab.write(lab.main, sessionId=str(uuid.uuid4()))
    lab.check("메인이 /clear 한 뒤에도 목록에 나옴", "m-a: 닫기 예약됨" in lab.call(CLOSER, "list")[1])
    lab.prompt()
    lab.checkClosed("다시 열려 바뀐 pid · pane 을 따라가 닫음", reopened)
    lab.check("옛 pane 은 건드리지 않음", lab.hasPane(child))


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
    grandchild = lab.openSession("m-a-x")
    lab.schedule(child)
    lab.prompt()
    lab.checkHeld("하위 세션이 남음", child, "하위 세션이 남아")
    os.kill(grandchild["pid"], signal.SIGKILL)
    lab.checkClosed("하위 세션이 닫힌 뒤", child)


def testCoordinatorParent(lab):
    """조율 하위 세션이 건 예약은 사용자가 대화하는 메인의 입력을 본다."""
    coordinator = lab.openSession("m-c")
    child = lab.openSession("m-c-x")
    lab.schedule(child, caller=coordinator, CHILD_SESSION_MAIN="m")
    lab.write(coordinator, promptedAt=lab.now(1))
    lab.checkHeld("조율 하위 세션에만 입력이 옴", child, "사용자가 m 에")
    lab.prompt()
    lab.checkClosed("메인에 입력이 온 뒤", child)


def testArguments(lab):
    child = lab.openSession("m-a")
    lab.check("작업 폴더를 말하지 않으면 예약하지 않음", lab.schedule(child, worktree=False)[0], 2)
    lab.check("자기 세션은 예약하지 않음", lab.schedule(child, caller=child)[0], 3)
    lab.schedule(child, "--now", quiet="600")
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
    return lab.openSession("m-a", env={"CHILD_SESSION_MAIN": "m"}, **fields)


def readForgetLog(lab):
    return "".join(path.read_text() for path in lab.root.glob(".local/state/claude-sessions/restart-*/log"))


def testForget(lab):
    child = openBundleChild(lab)
    other = lab.openSession("m-two")
    lab.write(lab.main, status="busy", statusUpdatedAt=lab.now())
    code, output = forget(lab)
    time.sleep(HOLD_SECONDS)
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
    lab.prompt()
    stopped = waitUntil(lambda: "닫지 않음: 사용자가 다시 말을 걺" in readForgetLog(lab))
    lab.check("메인 닫기: 그 사이 말을 걸면 닫지 않음", [stopped, isAlive(child["pid"]), isAlive(lab.main["pid"])], [True, True, True])


def testForgetChangedLater(lab):
    child = openBundleChild(lab)
    lab.write(lab.main, statusUpdatedAt=lab.now(1))
    forget(lab)
    (lab.worktree / "new.txt").write_text("x")
    stopped = waitUntil(lambda: "닫지 않음: m-a: 커밋 안 한 변경" in readForgetLog(lab))
    lab.check("메인 닫기: 답하는 사이 걸리는 것이 생기면 닫지 않음", [stopped, isAlive(child["pid"]), isAlive(lab.main["pid"])], [True, True, True])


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


def checkSleep():
    """잠들었다 깨면 조용한 시간을 다시 센다 — 일꾼의 반복을 가짜 시계로 돌린다. (라벨, 실제, 기대)."""
    spec = importlib.util.spec_from_file_location("closer", CLOSER)
    closer = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(closer)
    clock = FakeClock(sleepAt=10)
    reservation = {"scheduledAt": clock.time(), "limitSeconds": closer.LIMIT_SECONDS, "pollSeconds": closer.POLL_SECONDS, "token": "t",
                   "quietSeconds": closer.QUIET_SECONDS, "noticedAt": clock.time(), "now": False, "noticeName": "m", "name": "m-a", "worktrees": []}
    closedAt = []
    closer.time = clock
    closer.updateWaiting = lambda sessionId, token, changes: None if closedAt else dict(reservation)
    closer.closeSession = lambda reservation, info: closedAt.append(clock.time())
    closer.hasLiveChild = lambda name: False
    closer.restart.findReopened = lambda sessionId, oldPid: {"status": "idle", "name": "m-a"}
    closer.restart.isQuiet = lambda info, seconds: True
    closer.restart.findCloseBlocker = lambda info, worktrees: None

    with contextlib.redirect_stdout(io.StringIO()):
        closer.watch("s", "t")

    waited = closedAt[0] - clock.wokeAt

    return ("잠들었다 깨면 조용한 시간을 처음부터 셈", closer.QUIET_SECONDS <= waited <= closer.QUIET_SECONDS + 2 * closer.POLL_SECONDS, True)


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

    if not shutil.which("tmux"):
        print(f"건너뜀 tmux 가 없어 세션을 띄우는 시험 {len(tests)}개")
        tests = []

    with ThreadPoolExecutor(max_workers=8) as pool:
        checks = [check for result in pool.map(runTest, tests) for check in result]

    checks.append(checkSleep())
    failed = 0

    for label, actual, expected in checks:
        if actual == expected:
            print(f"ok   {label}")
            continue

        failed += 1
        print(f"FAIL {label} — {actual!r} != {expected!r}")

    print(f"통과 {len(checks) - failed} · 실패 {failed}")

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
