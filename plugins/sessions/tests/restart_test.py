#!/usr/bin/env python3
"""restart-sessions restart.py 시험 — 다시 열 인자 만들기 · 넘길 환경 변수 · 이름으로 고르기 · 닫는 순서 · 멈춘 지점 기록과 이어가기 지시 · 실행 인자 읽기.

    python3 tests/restart_test.py

살아 있는 세션으로 손 시험을 할 때 (시험용 세션을 띄워 닫고 다시 열기):
- 시험 중 Herdr 정리 명령 (`hc kill` · `hc rm`) 금지. 2026-12-02 시험 터미널 하나에 `hc kill` · `hc rm` 을 쓴 직후
  Herdr 의 terminals.json 이 비워져 사용자의 다른 Herdr 세션까지 모두 끝났다 (원인 미확정). 시험 터미널은
  그 안의 claude pid 만 SIGTERM 하고 터미널은 사용자에게 닫게 한다
- 시험 대상은 --only <시험 세션 이름> 으로 좁힌다. 사용자가 쓰는 세션은 닫지 않는다
"""
import argparse
import importlib.util
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "skills" / "restart-sessions" / "scripts" / "restart.py"
spec = importlib.util.spec_from_file_location("restart", SCRIPT)
restart = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restart)

passed = 0
failed = 0


def check(label, actual, expected):
    global passed, failed

    if actual == expected:
        passed += 1
        print(f"ok   {label}")
        return

    failed += 1
    print(f"FAIL {label} — {actual!r} != {expected!r}")


def pickedNames(names, only=(), prefix=()):
    args = argparse.Namespace(only=list(only), prefix=list(prefix))

    return [name for name in names if restart.isPicked(name, args)]


check("첫 지시 (-- 뒤) 는 뺌",
      restart.buildResumeArgs(["claude", "-n", "x", "--dangerously-skip-permissions", "--", "브리프를 읽고 따르세요"]),
      ["-n", "x", "--dangerously-skip-permissions"])
check("--resume <id> 는 빼고 공백 든 값은 그대로",
      restart.buildResumeArgs(["claude", "-n", "t", "--settings", "/a b/s.json", "--append-system-prompt-file", "r.md",
                               "--resume", "b9fa7b41-fb1f-4cc5-8cf0-dc796ce253c6"]),
      ["-n", "t", "--settings", "/a b/s.json", "--append-system-prompt-file", "r.md"])
check("위치 인자 첫 지시는 뺌 (값 플래그 뒤는 값)",
      restart.buildResumeArgs(["claude", "--model", "opus", "안녕 시작해"]),
      ["--model", "opus"])
check("값 여러 개 플래그는 다음 플래그까지",
      restart.buildResumeArgs(["claude", "--add-dir", "d1", "d2", "-c", "--permission-mode", "plan"]),
      ["--add-dir", "d1", "d2", "--permission-mode", "plan"])
check("대화를 고르는 플래그는 뺌 (= 꼴 · 선택 값 포함)",
      restart.buildResumeArgs(["claude", "--resume=abc", "-w", "feat", "--fork-session", "--session-id", "u", "-n", "y"]),
      ["-n", "y"])
check("--resume 뒤에 값이 없으면 다음 플래그는 남김",
      restart.buildResumeArgs(["claude", "--resume", "--dangerously-skip-permissions"]),
      ["--dangerously-skip-permissions"])
check("--plugin-url 은 값 하나 — 뒤의 첫 지시를 값으로 먹지 않음",
      restart.buildResumeArgs(["claude", "--plugin-url", "https://example.com/p.zip", "안녕 시작해"]),
      ["--plugin-url", "https://example.com/p.zip"])
check("child-session 이 띄운 자식 — 모델 · 이름 · 권한은 그대로, 재개 ID 와 첫 지시는 뺌",
      restart.buildResumeArgs(["claude", "--resume", "sid", "-n", "p-s", "--model", "fable", "--dangerously-skip-permissions",
                               "--", "다시 열었습니다"]),
      ["-n", "p-s", "--model", "fable", "--dangerously-skip-permissions"])
check("resume 이 되찾지 않는 실행 인자 (공식 문서 sessions 목록) 는 모두 다시 넘김",
      restart.buildResumeArgs(["claude", "--add-dir", "d1", "--settings", "s.json", "--mcp-config", "m.json",
                               "--plugin-dir", "p", "--fallback-model", "sonnet", "--allowedTools", "Bash", "Read",
                               "--disallowedTools", "Write", "--tools", "Bash", "--", "첫 지시"]),
      ["--add-dir", "d1", "--settings", "s.json", "--mcp-config", "m.json", "--plugin-dir", "p", "--fallback-model",
       "sonnet", "--allowedTools", "Bash", "Read", "--disallowedTools", "Write", "--tools", "Bash"])
check("넘길 환경 변수는 띄운 쪽이 붙인 CLAUDE_*·ANTHROPIC_* 와 세션 링크만",
      restart.pickCarriedEnv({"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1", "ANTHROPIC_MODEL": "m", "CLAUDECODE": "1",
                              "CLAUDE_CODE_ENTRYPOINT": "cli", "PATH": "/bin", "HC_TERMINAL_ID": "t1",
                              "STATUSLINE_LINK_URL": "https://example.com/x"}),
      {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1", "ANTHROPIC_MODEL": "m", "STATUSLINE_LINK_URL": "https://example.com/x"})
check("child-session 의 세션 구조 세 변수도 넘김 (빠지면 다시 연 조율 하위 세션이 하위 세션을 못 띄움)",
      restart.pickCarriedEnv({"CHILD_SESSION_DEPTH": "1", "CHILD_SESSION_COORDINATOR": "1", "CHILD_SESSION_MAIN": "m",
                              "CHILD_SESSION_OTHER": "x"}),
      {"CHILD_SESSION_DEPTH": "1", "CHILD_SESSION_COORDINATOR": "1", "CHILD_SESSION_MAIN": "m"})
check("다시 열 명령은 셸 인용",
      restart.buildCommand({"env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}, "resumeArgs": ["-n", "a b"]}, "sid"),
      "env CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 claude --resume sid -n 'a b'")
check("환경 변수가 없으면 env 를 붙이지 않음",
      restart.buildCommand({"env": {}, "resumeArgs": []}, "sid"),
      "claude --resume sid")

sessionNames = ["task-1", "task-1-settle", "task-1-qa-db", "task-10", "task-10-x", "other"]
check("--prefix 는 그 이름과 '<이름>-' 로 시작하는 하위 세션만 (task-10 은 아님)",
      pickedNames(sessionNames, prefix=["task-1"]),
      ["task-1", "task-1-settle", "task-1-qa-db"])
check("--prefix 여러 번 · --only 와 함께 쓰면 어느 하나에 맞는 세션",
      pickedNames(sessionNames, only=["other"], prefix=["task-10"]),
      ["task-10", "task-10-x", "other"])
check("--only 는 이름이 같은 세션만",
      pickedNames(sessionNames, only=["task-1"]),
      ["task-1"])
check("고르지 않으면 모두",
      pickedNames(sessionNames),
      sessionNames)


def orderTarget(name, isSelf=False, state="pending"):
    return {"name": name, "self": isSelf, "state": state}


# 닫는 순서 — 손자 → 조율 하위 세션 → 메인, 이 명령을 부른 세션은 맨 마지막
tree = [orderTarget("m", isSelf=True), orderTarget("m-coord"), orderTarget("m-coord-a"), orderTarget("m-plain"),
        orderTarget("m-coord-b")]
check("닫는 순서는 하위 세션이 적은 세션부터, 부른 세션은 맨 마지막",
      [target["name"] for target in restart.orderTargets(tree)],
      ["m-coord-a", "m-plain", "m-coord-b", "m-coord", "m"])
check("하위 세션이 남아 있으면 기다림",
      restart.hasOpenDescendant(orderTarget("m-coord"), [orderTarget("m-coord-a", state="waiting"), orderTarget("m-coord")]),
      True)
check("하위 세션이 닫혔거나 (reopened · skipped · failed) 없으면 기다리지 않음",
      [restart.hasOpenDescendant(orderTarget("m-coord"), [orderTarget("m-coord-a", state="reopened"),
                                                          orderTarget("m-coord-b", state="failed: 종료되지 않음")]),
       restart.hasOpenDescendant(orderTarget("m-coord"), [orderTarget("m-coordx", state="pending")])],
      [False, False])
check("이 명령을 부른 세션이 하위 세션이면 기다리지 않음 (부른 세션은 늘 맨 마지막 — 서로 기다리지 않게)",
      restart.hasOpenDescendant(orderTarget("m-coord"), [orderTarget("m-coord-a", isSelf=True)]),
      False)

# 멈춘 지점 기록 · 이어가기 지시 — 기록 폴더는 임시 폴더로 바꿔 사용자 상태 폴더를 건드리지 않는다
check("기록 파일 이름은 세션 이름, 이름이 없으면 세션 ID 전체",
      [restart.recordNameOf({"name": "p-s", "sessionId": "sid-1"}), restart.recordNameOf({"sessionId": "sid-1"})],
      ["p-s", "sid-1"])

with tempfile.TemporaryDirectory() as workDir:
    restart.PAUSE_DIR = Path(workDir) / "pause"
    stateDir = Path(workDir) / "restart-1"
    restart.PAUSE_DIR.mkdir()
    (restart.PAUSE_DIR / "p-s.md").write_text("# 기록")
    resting = {"env": {}, "resumeArgs": ["--add-dir", "d1"], "recordName": "idle-one",
               "pauseRecord": restart.findPauseRecord("idle-one")}
    working = {"env": {}, "resumeArgs": ["--add-dir", "d1"], "recordName": "p-s",
               "pauseRecord": restart.findPauseRecord("p-s")}

    check("기록이 없는 세션은 지시 없이 엶", restart.buildCommand(resting, "sid"), "claude --resume sid --add-dir d1")
    commandParts = shlex.split(restart.buildCommand(working, "sid"))
    check("기록이 있는 세션은 -- 뒤에 이어가기 지시 하나 (값 여러 개 플래그와 끊김)",
          [commandParts[:6], len(commandParts)], [["claude", "--resume", "sid", "--add-dir", "d1", "--"], 7])
    check("지시에 기록 경로가 들어가고 자리표시자는 남지 않음",
          [str(restart.PAUSE_DIR / "p-s.md") in commandParts[6], "{record}" in commandParts[6], "\n" in commandParts[6]],
          [True, False, False])
    check("dry-run 표시 — 기록 유무가 보임",
          [restart.describeRecord(working).startswith("멈춘 지점 기록 있음"),
           restart.describeRecord(resting).startswith("멈춘 지점 기록 없음")],
          [True, True])

    moved = restart.movePauseRecord("p-s", stateDir)
    check("다시 열 때 기록을 이번 실행 폴더로 옮김", [moved, (restart.PAUSE_DIR / "p-s.md").exists(), Path(moved).read_text()],
          [str(stateDir / "pause" / "p-s.md"), False, "# 기록"])
    check("옮긴 뒤에는 다음 실행이 기록을 찾지 않음", restart.findPauseRecord("p-s"), None)
    check("기록이 없으면 옮기지 않음", restart.movePauseRecord("idle-one", stateDir), None)

# 실제 프로세스의 실행 인자를 공백 그대로 읽는지
process = subprocess.Popen(["/bin/sh", "-c", "sleep 30; :", "공백 든 인자", "--flag"])
time.sleep(0.3)
procArgs = restart.readProcArgs(process.pid)
process.kill()
process.wait()
check("실행 인자를 공백 그대로 읽음", procArgs and procArgs[0][-2:], ["공백 든 인자", "--flag"])

# 환경 변수 — macOS 는 Apple 서명 바이너리 (/bin/sh 등) 의 환경 변수를 숨기므로 임시 서명한 복사본으로 본다 (claude 는 Apple 서명이 아니다)
with tempfile.TemporaryDirectory() as workDir:
    sleepCopy = Path(workDir) / "sleep"
    shutil.copy("/bin/sleep", sleepCopy)

    if sys.platform == "darwin":
        subprocess.run(["codesign", "-s", "-", "-f", str(sleepCopy)], capture_output=True)

    process = subprocess.Popen([str(sleepCopy), "30"], env={"CLAUDE_CODE_X": "a b", "PATH": "/usr/bin:/bin"})
    time.sleep(0.3)
    procArgs = restart.readProcArgs(process.pid)
    process.kill()
    process.wait()

check("환경 변수를 공백 그대로 읽음", procArgs and procArgs[1].get("CLAUDE_CODE_X"), "a b")

print(f"통과 {passed} · 실패 {failed}")
sys.exit(1 if failed else 0)
