#!/usr/bin/env python3
"""restart-sessions restart.py 시험 — 다시 열 인자 만들기 · 넘길 환경 변수 · 실행 인자 읽기.

    python3 tests/restart_test.py

살아 있는 세션으로 손 시험을 할 때 (시험용 세션을 띄워 닫고 다시 열기):
- 시험 중 Herdr 정리 명령 (`hc kill` · `hc rm`) 금지. 2026-12-02 시험 터미널 하나에 `hc kill` · `hc rm` 을 쓴 직후
  Herdr 의 terminals.json 이 비워져 사용자의 다른 Herdr 세션까지 모두 끝났다 (원인 미확정). 시험 터미널은
  그 안의 claude pid 만 SIGTERM 하고 터미널은 사용자에게 닫게 한다
- 시험 대상은 --only <시험 세션 이름> 으로 좁힌다. 사용자가 쓰는 세션은 닫지 않는다
"""
import importlib.util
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
check("넘길 환경 변수는 띄운 쪽이 붙인 CLAUDE_*·ANTHROPIC_* 만",
      restart.pickCarriedEnv({"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1", "ANTHROPIC_MODEL": "m", "CLAUDECODE": "1",
                              "CLAUDE_CODE_ENTRYPOINT": "cli", "PATH": "/bin", "HC_TERMINAL_ID": "t1"}),
      {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1", "ANTHROPIC_MODEL": "m"})
check("다시 열 명령은 셸 인용",
      restart.buildCommand({"env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}, "resumeArgs": ["-n", "a b"]}, "sid"),
      "env CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 claude --resume sid -n 'a b'")
check("환경 변수가 없으면 env 를 붙이지 않음",
      restart.buildCommand({"env": {}, "resumeArgs": []}, "sid"),
      "claude --resume sid")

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
