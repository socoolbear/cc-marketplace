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
import contextlib
import importlib.util
import io
import json
import os
import shlex
import signal
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

# 사용자 tmux 안에서 돌려도 그 tmux 를 가리키지 않게 — tmux 안인 경우는 아래에서 가짜 값으로 따로 본다
os.environ.pop("TMUX", None)
os.environ.pop("TMUX_PANE", None)
# 하위 세션 안에서 돌려도 인자 없는 실행의 묶음 이름이 바뀌지 않게
os.environ.pop("CHILD_SESSION_MAIN", None)

SCRIPT = Path(__file__).resolve().parent.parent / "skills" / "restart-sessions" / "scripts" / "restart.py"
spec = importlib.util.spec_from_file_location("restart", SCRIPT)
restart = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restart)

# Fable 쉼 스위치 파일 — 시험마다 이 임시 경로에 쓰고 지운다 (실제 사용자 스위치를 읽지 않게)
fablePauseDir = tempfile.TemporaryDirectory()
restart.FABLE_PAUSE_FILE = Path(fablePauseDir.name) / "fable-paused-until"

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
check("--model: 다시 열 인자의 --model 값을 바꿈 (값 · = 꼴), 없으면 끝에 붙임",
      [restart.replaceModel(["-n", "m", "--model", "fable", "--dangerously-skip-permissions"], "opus"),
       restart.replaceModel(["--model=fable", "-n", "m"], "opus"),
       restart.replaceModel(["-n", "m"], "opus")],
      [["-n", "m", "--model", "opus", "--dangerously-skip-permissions"], ["--model=opus", "-n", "m"],
       ["-n", "m", "--model", "opus"]])
modelSamples = [{"resumeArgs": ["--model", "fable"]}, {"resumeArgs": []}, {"resumeArgs": ["--model", "opus"]}]
for modelSample in modelSamples:
    restart.applyModel(modelSample, "opus")
check("--model: 대상 목록에 보일 구절",
      [modelSample["modelChange"] for modelSample in modelSamples],
      ["모델 fable → opus", "모델 (실행 인자에 없음 — 저장된 모델) → opus", "모델 opus 그대로"])


def deepseekTarget(resumeArgs, env=None):
    return {"env": env or {}, "resumeArgs": resumeArgs}


# DeepSeek 스위치 — 띄울 때 래퍼가 붙인 --settings 를 빼고 지금 스위치가 켜져 있을 때만 다시 붙인다
with tempfile.TemporaryDirectory() as workDir:
    workRoot = Path(workDir)
    restart.DEEPSEEK_SWITCH_FILE = workRoot / "use-deepseek"
    restart.DEEPSEEK_SETTINGS = workRoot / "deepseek.json"
    restart.DEEPSEEK_STRIPPED_DIR = workRoot / "stripped"
    restart.DEEPSEEK_SETTINGS.write_text(json.dumps({
        "model": "deepseek-flash", "apiKeyHelper": "helper",
        "env": {"ANTHROPIC_BASE_URL": "https://example.com/anthropic", "ANTHROPIC_MODEL": "deepseek-flash"}}))
    deepseekPath = str(restart.DEEPSEEK_SETTINGS)
    machinePath = str(workRoot / "machine.json")

    offSample = deepseekTarget(["--model", "opus", "-n", "t", "--dangerously-skip-permissions", "--settings", deepseekPath,
                                "--settings", machinePath])
    restart.applyDeepseekSwitch(offSample, "sid")
    check("꺼짐: deepseek.json --settings 만 빼고 다른 --settings 는 남김",
          [offSample["resumeArgs"], offSample["deepseekChange"]],
          [["--model", "opus", "-n", "t", "--dangerously-skip-permissions", "--settings", machinePath],
           "DeepSeek 설정 뺌 (스위치 꺼짐)"])

    offEqualsSample = deepseekTarget([f"--settings={deepseekPath}", "--model", "deepseek-flash[1m]", "-n", "t"])
    restart.applyDeepseekSwitch(offEqualsSample, "sid")
    check("꺼짐: --settings= 꼴도 빼고 DeepSeek 전용 모델은 opus 로",
          [offEqualsSample["resumeArgs"], offEqualsSample["deepseekChange"]],
          [["--model", "opus", "-n", "t"], "DeepSeek 설정 뺌 (스위치 꺼짐) · 모델 deepseek-flash[1m] → opus"])

    plainSample = deepseekTarget(["--model", "opus", "-n", "t"])
    restart.applyDeepseekSwitch(plainSample, "sid")
    check("꺼짐: DeepSeek 인자가 없으면 그대로",
          [plainSample["resumeArgs"], plainSample["deepseekChange"]], [["--model", "opus", "-n", "t"], None])

    mergedPath = workRoot / "claude-deepseek-settings.AbC123"
    mergedPath.write_text(json.dumps({
        "enabledPlugins": {"p@m": True}, "model": "deepseek-flash", "apiKeyHelper": "helper",
        "env": {"ANTHROPIC_BASE_URL": "https://example.com/anthropic", "ANTHROPIC_MODEL": "deepseek-flash", "OWN": "1"}}))
    mergedSample = deepseekTarget(["-n", "t", "--settings", str(mergedPath)])
    restart.applyDeepseekSwitch(mergedSample, "sid-merged")
    strippedPath = restart.DEEPSEEK_STRIPPED_DIR / "sid-merged.json"
    check("꺼짐: 래퍼가 합친 파일은 deepseek 키를 뺀 사본으로 바꿈 (호출자 설정은 살림)",
          [mergedSample["resumeArgs"], json.loads(strippedPath.read_text()), oct(strippedPath.stat().st_mode & 0o777)],
          [["-n", "t", "--settings", str(strippedPath)], {"enabledPlugins": {"p@m": True}, "env": {"OWN": "1"}}, "0o600"])

    goneSample = deepseekTarget(["-n", "t", "--settings", str(workRoot / "claude-deepseek-settings.gone")])
    restart.applyDeepseekSwitch(goneSample, "sid-gone")
    check("꺼짐: 합친 파일이 지워졌으면 그 --settings 를 뺌",
          goneSample["resumeArgs"], ["-n", "t"])

    restart.DEEPSEEK_SWITCH_FILE.touch()
    onSample = deepseekTarget(["--model", "opus", "-n", "t", "--settings", machinePath])
    restart.applyDeepseekSwitch(onSample, "sid")
    check("켜짐: 없으면 deepseek.json 을 앞에 붙이고 다른 --settings 는 남김",
          [onSample["resumeArgs"], onSample["deepseekChange"]],
          [["--settings", deepseekPath, "--model", "opus", "-n", "t", "--settings", machinePath],
           "DeepSeek 설정 붙임 (스위치 켜짐)"])

    onAgainSample = deepseekTarget(["-n", "t", "--settings", deepseekPath])
    restart.applyDeepseekSwitch(onAgainSample, "sid")
    restart.applyDeepseekSwitch(onAgainSample, "sid")
    check("켜짐: 이미 있으면 하나만 (닫아 둘 때 · 다시 열 때 두 번 맞춰도)",
          [onAgainSample["resumeArgs"], onAgainSample["deepseekChange"]], [["--settings", deepseekPath, "-n", "t"], None])

    envOffSample = deepseekTarget(["-n", "t", "--settings", deepseekPath], {"CLAUDE_USE_DEEPSEEK": "0"})
    restart.applyDeepseekSwitch(envOffSample, "sid")
    check("넘길 환경 변수 CLAUDE_USE_DEEPSEEK=0 은 켜진 스위치보다 앞섬 (래퍼와 같은 규칙)",
          envOffSample["resumeArgs"], ["-n", "t"])

    restart.DEEPSEEK_SWITCH_FILE.unlink()
    envOnSample = deepseekTarget(["-n", "t"], {"CLAUDE_USE_DEEPSEEK": "1"})
    restart.applyDeepseekSwitch(envOnSample, "sid")
    check("넘길 환경 변수 CLAUDE_USE_DEEPSEEK=1 은 꺼진 스위치보다 앞섬",
          envOnSample["resumeArgs"], ["--settings", deepseekPath, "-n", "t"])

    restart.DEEPSEEK_SETTINGS.unlink()
    noSettingsSample = deepseekTarget(["-n", "t"], {"CLAUDE_USE_DEEPSEEK": "1"})
    restart.applyDeepseekSwitch(noSettingsSample, "sid")
    check("deepseek.json 이 없으면 켜져 있어도 붙이지 않음 (래퍼도 원래 Claude 로 띄움)",
          noSettingsSample["resumeArgs"], ["-n", "t"])


# Fable 쉼 — 켜져 있으면 다시 열 인자의 --model fable 을 opus 로. 지난 시각 · 깨진 파일 · 없음 · --model 없는 인자 · DeepSeek 은 그대로
def fableAfterPause(pauseText, resumeArgs, env=None):
    """pauseText 를 스위치 파일에 쓰고 (None 이면 지움) applyFablePause 를 거친 다시 열 인자와 바뀐 구절."""
    if pauseText is None:
        restart.FABLE_PAUSE_FILE.unlink(missing_ok=True)
    else:
        restart.FABLE_PAUSE_FILE.write_text(pauseText)

    target = {"env": env or {}, "resumeArgs": resumeArgs}
    restart.applyFablePause(target)

    return [target["resumeArgs"], target.get("fableChange")]


pauseUntil = int(time.time()) + 600
pauseText = f"{pauseUntil}\nmanual\n"
pauseMark = f"(Fable 쉼 {datetime.fromtimestamp(pauseUntil):%H:%M} 까지)"
check("Fable 쉼: 앞으로의 시각이면 --model fable 을 opus 로 · 바뀐 것을 구절로",
      fableAfterPause(pauseText, ["-n", "t", "--model", "fable"]),
      [["-n", "t", "--model", "opus"], f"모델 fable → opus {pauseMark}"])
check("Fable 쉼: --model= 꼴도 바꿈",
      fableAfterPause(pauseText, ["--model=fable", "-n", "t"]),
      [["--model=opus", "-n", "t"], f"모델 fable → opus {pauseMark}"])
check("Fable 쉼: fable 이 아닌 모델은 그대로",
      fableAfterPause(pauseText, ["--model", "sonnet"]), [["--model", "sonnet"], None])
check("Fable 쉼: --model 이 없는 인자는 그대로 (붙이지 않음 — 켜진 뒤 바꾼 모델은 알 수 없다)",
      fableAfterPause(pauseText, ["-n", "t"]), [["-n", "t"], None])
check("Fable 쉼: 지난 시각이면 그대로",
      fableAfterPause(f"{int(time.time()) - 5}", ["--model", "fable"]), [["--model", "fable"], None])
check("Fable 쉼: 스위치 파일이 깨졌으면 그대로",
      fableAfterPause("garbage\n", ["--model", "fable"]), [["--model", "fable"], None])
check("Fable 쉼: 스위치 파일이 없으면 그대로",
      fableAfterPause(None, ["--model", "fable"]), [["--model", "fable"], None])
realDeepseekSettings = restart.DEEPSEEK_SETTINGS
restart.DEEPSEEK_SETTINGS = Path(fablePauseDir.name) / "deepseek.json"
restart.DEEPSEEK_SETTINGS.write_text("{}")
check("Fable 쉼: DeepSeek 으로 붙을 세션은 그대로",
      fableAfterPause(pauseText, ["--model", "fable"], {"CLAUDE_USE_DEEPSEEK": "1"}), [["--model", "fable"], None])
restart.DEEPSEEK_SETTINGS.unlink()
restart.DEEPSEEK_SETTINGS = realDeepseekSettings
restart.FABLE_PAUSE_FILE.unlink(missing_ok=True)

check("대상 목록에 보일 변화 구절은 DeepSeek · Fable 쉼 · 모델 순",
      restart.describeChanges({"deepseekChange": "D", "fableChange": "F", "modelChange": "M"}), " · D · F · M")
check("대상 목록에 보일 변화 구절은 DeepSeek · 모델 순",
      restart.describeChanges({"deepseekChange": "DeepSeek 설정 뺌 (스위치 꺼짐)", "modelChange": "모델 fable → opus"}),
      " · DeepSeek 설정 뺌 (스위치 꺼짐) · 모델 fable → opus")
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
    check("재시작 지시는 같은 자리에서 다시 열었다는 문장으로 시작",
          commandParts[6].startswith("restart-sessions 재시작으로 이 세션을 닫았다가 같은 자리에서 다시 열었습니다. 멈춘 지점 기록 "),
          True)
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


# ---------------------------------------------------------------- 닫아 두기 · 다시 열기
# 상태 · 세션 · 대화 기록 폴더는 임시 폴더로 바꾸고, tmux 호출은 가짜로 받아 적기만 한다 (실제 tmux · 세션을 건드리지 않는다)

def startDetachedSleep():
    """우리 자식이 아닌 sleep — 끝나면 바로 거둬져 (좀비가 남지 않아) 닫힘을 볼 수 있다."""
    output = subprocess.run(["/bin/sh", "-c", "sleep 60 >/dev/null 2>&1 & echo $!"], capture_output=True, text=True).stdout

    return int(output.strip())


def writeSessionFile(pid, name, sessionId, pane="%0"):
    (restart.SESSIONS_DIR / f"{pid}.json").write_text(json.dumps(
        {"pid": pid, "name": name, "sessionId": sessionId, "kind": "interactive", "status": "idle", "tmux": f"s:1.{pane}"}))


def parkTarget(pid, name, pane):
    return {"pid": pid, "name": name, "sessionId": f"sid-{name}", "cwd": str(workRoot), "env": {},
            "resumeArgs": ["-n", name, "--model", "fable"], "place": {"kind": "tmux", "pane": pane}, "self": False,
            "recordName": name, "state": "pending", "version": "1"}


tmuxCalls = []
fakeDisplay = {}
fakePaneCounter = [100]
realRun = restart.run


def fakeRun(args, check=False):
    if args[0] != "tmux":
        return realRun(args, check)

    tmuxCalls.append(args)
    stdout = ""

    if args[1] == "display":
        stdout = fakeDisplay.get((args[-2], args[-1]), "s")
    elif args[1] in ("new-window", "split-window"):
        fakePaneCounter[0] += 1
        stdout = f"%{fakePaneCounter[0]}"

    return subprocess.CompletedProcess(args, 0, stdout=stdout, stderr="")


def captureOutput(function, *arguments):
    buffer = io.StringIO()

    with contextlib.redirect_stdout(buffer):
        code = function(*arguments)

    return code, buffer.getvalue()


def tmuxCommands(subcommand):
    return [call for call in tmuxCalls if call[1] == subcommand]


with tempfile.TemporaryDirectory() as workDir:
    workRoot = Path(workDir)
    restart.STATE_ROOT = workRoot / "state"
    restart.PAUSE_DIR = restart.STATE_ROOT / "pause"
    restart.PARKED_ROOT = restart.STATE_ROOT / "parked"
    restart.SESSIONS_DIR = workRoot / "sessions"
    restart.PROJECTS_DIR = workRoot / "projects"
    restart.POLL_SECONDS = 0.1
    restart.run = fakeRun
    for folder in (restart.PAUSE_DIR, restart.SESSIONS_DIR, restart.PROJECTS_DIR / "p"):
        folder.mkdir(parents=True)

    # 묶음 m — m (메인, claude 가 pane 의 첫 프로세스) · m-a (메인 window 의 pane) · m-c (자기 window) · m-c-x (m-c window 의 pane)
    pids = {name: startDetachedSleep() for name in ("m", "m-a", "m-c", "m-c-x")}
    panes = {"m": "%1", "m-a": "%2", "m-c": "%3", "m-c-x": "%4"}
    parkTargets = [parkTarget(pids[name], name, panes[name]) for name in ("m", "m-a", "m-c", "m-c-x")]
    for name, pane in panes.items():
        writeSessionFile(pids[name], name, f"sid-{name}", pane)
        fakeDisplay[(pane, "#{window_id}")] = "@1" if name in ("m", "m-a") else "@2"
        fakeDisplay[(pane, "#{pane_pid}")] = str(pids[name]) if name == "m" else "1"
    (restart.PAUSE_DIR / "m.md").write_text("# m 기록")
    (restart.PAUSE_DIR / "m-c-x.md").write_text("# m-c-x 기록")

    restart.assignSeats(parkTargets, "m")
    check("닫아 둘 때 자리 종류 — 메인 · 메인 window 의 pane · 자기 window · 조율 window 의 pane",
          [(target["name"], restart.describeSeat(target["seat"]), target["parent"]) for target in parkTargets],
          [("m", "메인 (새 window)", None), ("m-a", "m window 의 pane", "m"), ("m-c", "자기 window", "m"),
           ("m-c-x", "m-c window 의 pane", "m-c")])

    bundleDir = restart.PARKED_ROOT / "m"
    bundleDir.mkdir(parents=True)
    bundlePath = bundleDir / "bundle.json"
    restart.savePlan(bundlePath, {"mode": "close", "name": "m", "startedAt": "2026-12-08 10:00:00", "closedAt": None,
                                  "timeout": 30, "targets": parkTargets})
    with contextlib.redirect_stdout(io.StringIO()):
        restart.work(bundlePath)
    bundle = json.loads(bundlePath.read_text())
    check("--close: 모두 닫음", [target["state"] for target in bundle["targets"]], ["closed"] * 4)
    check("--close: 하위 세션 pane 만 닫음", sorted(call[-1] for call in tmuxCommands("kill-pane")), ["%2", "%3", "%4"])
    check("--close: 다시 열지 않음 (세션을 --resume 으로 띄우는 tmux 호출 없음)",
          [call for call in tmuxCalls if any("--resume sid-" in part for part in call)], [])
    mainTarget = next(target for target in bundle["targets"] if target["name"] == "m")
    respawned = [call[-1] for call in tmuxCommands("respawn-pane")]
    check("--close: 메인 pane 에는 다시 여는 법을 찍고 셸을 새로 띄움",
          [len(respawned), respawned[0].startswith("printf "), "묶음 m 을 닫아 두었습니다" in respawned[0],
           "--reopen m" in respawned[0], "claude --resume … 이 보이면 메인 하나만" in respawned[0],
           respawned[0].endswith(f"; exec {shlex.quote(os.environ.get('SHELL', '/bin/zsh'))}"), mainTarget.get("shell")],
          [1, True, True, True, True, True, "메인 pane 에 셸을 새로 띄우고 다시 여는 법을 찍음"])
    printed = subprocess.run(["/bin/sh", "-c", respawned[0].rpartition("; exec ")[0]], capture_output=True, text=True).stdout
    check("--close: 찍는 명령이 셸에서 안내 네 줄을 그대로 냄", printed, restart.buildParkedNotice("m") + "\n")
    check("--close: 기록을 묶음 폴더로 옮김",
          [sorted(path.name for path in (bundleDir / "pause").iterdir()), list(restart.PAUSE_DIR.iterdir())],
          [["m-c-x.md", "m.md"], []])
    check("--close: 닫은 시각 · 모델 · 부모 · 자리를 bundle.json 에",
          [bool(bundle["closedAt"]), bundle["targets"][0]["seat"]["kind"] in ("main", "pane", "window"),
           all("parent" in target and "resumeArgs" in target and "env" in target for target in bundle["targets"])],
          [True, True, True])

    # claude 가 셸 안에서 돈 메인 — 끝나면 원래 셸로 돌아가므로 셸을 띄우지 않고 그 pane 의 터미널에 안내만 찍는다
    restart.SHELL_PROMPT_SECONDS = 0
    fakeTty = workRoot / "fake-tty"
    fakeTty.write_text("")
    shellMain = parkTarget(startDetachedSleep(), "s", "%9")
    shellMain["seat"] = {"kind": "main"}
    fakeDisplay[("%9", "#{pane_pid}")] = "1"
    fakeDisplay[("%9", "#{pane_tty}")] = str(fakeTty)
    tmuxCalls.clear()
    restart.closeTarget(shellMain, workRoot / "s-plan.json", {"name": "s", "targets": [shellMain]})
    check("--close (셸 안의 메인): 셸을 띄우지 않고 터미널에 다시 여는 법을 찍음",
          [tmuxCommands("respawn-pane"), tmuxCommands("set-option"), shellMain["shell"], "--reopen s" in fakeTty.read_text(),
           b"\r\n" in fakeTty.read_bytes()],
          [[], [], "메인 pane 에 셸이 남음 · 다시 여는 법을 찍음", True, True])
    fakeDisplay[("%9", "#{pane_tty}")] = str(workRoot / "no-such-tty")
    check("--close: 터미널이 없으면 찍지 않고 파일도 만들지 않음",
          [restart.writeToPane("%9", "x"), (workRoot / "no-such-tty").exists()], [False, False])

    code, output = captureOutput(restart.closeBundle, argparse.Namespace(prefix=["m"], only=[], all=False, outdated=False, dry_run=False, timeout=10))
    check("--close: 같은 이름으로 닫아 둔 묶음이 있으면 멈춤 (종료코드 3)", [code, "이미 있습니다" in output], [3, True])
    with contextlib.redirect_stderr(io.StringIO()):
        code = restart.closeBundle(argparse.Namespace(prefix=["m", "n"], only=[], all=False, outdated=False, dry_run=True, timeout=10))
    check("--close: --prefix 하나만", code, 2)

    code, output = captureOutput(restart.listParked)
    check("--parked: 이름 · 닫은 시각 · 세션 수 · 메인 작업 디렉토리",
          [code, output.startswith("m · 닫은 시각 "), f"세션 4개 · {workRoot}" in output], [0, True, True])

    # 다시 열기 — 대화 기록 파일 · 떠 있는 세션 확인
    for pidFile in restart.SESSIONS_DIR.iterdir():
        pidFile.unlink()
    for name in panes:
        (restart.PROJECTS_DIR / "p" / f"sid-{name}.jsonl").write_text("")

    code, output = captureOutput(restart.reopenBundle, "m", True)
    lines = [line.strip() for line in output.splitlines()]
    check("--reopen --dry-run: 여는 순서 · 자리 (메인 → 하위 세션 → 손자)",
          [line.split(" · ")[0:2] for line in lines if line[:1].isdigit()],
          [["1. m", "메인 (새 window)"], ["2. m-a", "m window 의 pane"], ["3. m-c", "자기 window"],
           ["4. m-c-x", "m-c window 의 pane"]])
    commandLines = [line for line in lines if line.startswith("claude --resume")]
    check("--reopen --dry-run: 명령 — --resume + 이름 · 모델, 기록이 있는 세션만 이어가기 지시",
          [len(commandLines), commandLines[0].startswith("claude --resume sid-m -n m --model fable --"),
           "--" in shlex.split(commandLines[1])],
          [4, True, False])
    reopenPrompt = shlex.split(commandLines[0])[-1]
    check("--reopen: 지시는 새 자리에 다시 열었다는 문장으로 시작 (같은 자리 문장은 없음)",
          [reopenPrompt.startswith("닫아 둔 묶음을 새 자리에 다시 열었습니다. 멈춘 지점 기록 "), "같은 자리에서" in reopenPrompt],
          [True, False])
    check("--reopen: 닫은 시각 뒤의 커밋을 보라는 말에 bundle.json 의 닫은 시각이 들어감",
          [f'git log --since="{bundle["closedAt"]}"' in reopenPrompt, "{closedAt}" in reopenPrompt], [True, False])
    check("--reopen --dry-run: 아무것도 바꾸지 않음", [bundleDir.exists(), tmuxCommands("new-window")], [True, []])

    code, output = captureOutput(restart.reopenBundle, "m", True, "opus")
    lines = [line.strip() for line in output.splitlines()]
    check("--reopen --model --dry-run: 목록에 모델 바뀜 · 명령에 바뀐 모델 · 묶음 기록은 그대로",
          [sum("모델 fable → opus" in line for line in lines if line[:1].isdigit()),
           all("--model opus" in line and "--model fable" not in line for line in lines if line.startswith("claude --resume")),
           all(target["resumeArgs"][-1] == "fable" for target in json.loads(bundlePath.read_text())["targets"])],
          [4, True, True])

    (restart.PROJECTS_DIR / "p" / "sid-m-a.jsonl").unlink()
    code, output = captureOutput(restart.reopenBundle, "m", True)
    check("--reopen: 대화 기록 파일이 없으면 그 세션 이름을 내고 멈춤", [code, "m-a: 대화 기록 파일이 이 장비에 없음" in output], [3, True])
    (restart.PROJECTS_DIR / "p" / "sid-m-a.jsonl").write_text("")

    writeSessionFile(os.getpid(), "m-c", "다른-세션")
    code, output = captureOutput(restart.reopenBundle, "m", True)
    check("--reopen: 같은 이름의 세션이 떠 있으면 멈춤", [code, "m-c: 같은 이름의 세션이 이미 떠 있음" in output], [3, True])
    code, output = captureOutput(restart.reopenBundle, "m", True, None, os.getppid())
    check("--reopen: 같은 이름의 세션이 부른 세션이 아니면 부른 세션이 있어도 멈춤",
          [code, "m-c: 같은 이름의 세션이 이미 떠 있음" in output], [3, True])
    (restart.SESSIONS_DIR / f"{os.getpid()}.json").unlink()

    code, output = captureOutput(restart.reopenBundle, "m", False)
    check("--reopen: tmux 밖이면 거절", [code, "tmux 안에서만" in output], [3, True])

    # 일부만 열린 뒤 다시 실행 — 실제로 열지 않고 tmux 호출 · 세션 확인을 가짜로
    os.environ["TMUX"] = "/tmp/fake,1,0"
    os.environ["TMUX_PANE"] = "%0"
    tmuxCalls.clear()
    restart.waitForSession = lambda sessionId: sessionId != "sid-m-c-x"
    code, output = captureOutput(restart.reopenBundle, "m", False)
    newWindows = tmuxCommands("new-window")
    splits = tmuxCommands("split-window")
    check("--reopen: 메인 · 자기 window 는 새 window (이름은 세션 이름)",
          [[call[call.index("-n") + 1] for call in newWindows], all("; exec " in call[-1] for call in newWindows)],
          [["m", "m-c"], True])
    check("--reopen: pane 이던 세션은 주인 window 의 새 pane 으로 (첫 pane 은 오른쪽)",
          [[call[call.index("-t") + 1] for call in splits], [call[2:4] for call in splits]],
          [["%101", "%103"], [["-d", "-h"], ["-d", "-h"]]])
    check("--reopen: 일부만 열리면 종료코드 3 · 묶음 기록은 그대로",
          [code, "안 열린 세션: m-c-x" in output, bundleDir.exists()], [3, True, True])

    for name, pane in (("m", "%101"), ("m-a", "%102"), ("m-c", "%103")):
        writeSessionFile(os.getpid() if name == "m" else startDetachedSleep(), name, f"sid-{name}", pane)
    tmuxCalls.clear()
    restart.waitForSession = lambda sessionId: True
    code, output = captureOutput(restart.reopenBundle, "m", False)
    check("--reopen 다시: 이미 떠 있는 세션은 넘어가고 나머지만 엶",
          [code, output.count("이미 떠 있음 — 넘어감"), len(tmuxCommands("new-window")),
           [call[call.index("-t") + 1] for call in tmuxCommands("split-window")]],
          [0, 3, 0, ["%103"]])
    movedBundles = list(restart.STATE_ROOT.glob("restart-*/parked/bundle.json"))
    # 앞의 일부만 열린 실행도 기록을 제 폴더에 복사해 둔다 — 두 실행의 초가 다르면 사본이 둘이므로, 묶음이 옮겨 간 폴더의 것만 본다
    check("--reopen: 다 열리면 묶음 기록을 이번 실행 폴더로 옮김",
          [bundleDir.exists(), [(bundle.parent.parent / "pause" / "m-c-x.md").exists() for bundle in movedBundles]],
          [False, [True]])

    # --model 로 고른 세션 — 가짜 세션 (실행 인자에 --model fable 이 든 프로세스) 을 가짜 pane 에 둔다
    modelSession = subprocess.Popen(["/bin/sh", "-c", "sleep 30; :", "--model", "fable"])
    time.sleep(0.3)
    (restart.SESSIONS_DIR / f"{modelSession.pid}.json").write_text(json.dumps(
        {"pid": modelSession.pid, "name": "model-probe", "sessionId": "sid-model-probe", "kind": "interactive",
         "status": "idle", "tmux": "s:1.%50", "cwd": str(workRoot), "version": "1"}))
    realListTmuxPanes = restart.listTmuxPanes
    restart.listTmuxPanes = lambda: {"%50": modelSession.pid}
    modelArgs = argparse.Namespace(only=["model-probe"], prefix=[], all=False, outdated=False, model="opus", dry_run=True, timeout=10)
    modelTargets, _ = restart.collectSessions(modelArgs, None, None)
    check("--model: 고른 세션의 다시 열 명령 모델을 바꾸고 목록에 바뀐 것이 보임",
          [len(modelTargets), modelTargets[0]["command"], "모델 fable → opus" in restart.describe(modelTargets[0])],
          [1, "claude --resume sid-model-probe --model opus", True])
    modelArgs.model = None
    modelTargets, _ = restart.collectSessions(modelArgs, None, None)
    check("--model 없으면 원래 인자 그대로", [modelTargets[0]["command"], "modelChange" in modelTargets[0]],
          ["claude --resume sid-model-probe --model fable", False])
    modelArgs = argparse.Namespace(only=[], prefix=["model-probe"], all=False, outdated=False, model="opus", dry_run=True, timeout=10)
    code, output = captureOutput(restart.closeBundle, modelArgs)
    check("--close --model --dry-run: 목록에 모델 바뀜 · 묶음 기록은 만들지 않음",
          [code, "모델 fable → opus" in output, (restart.PARKED_ROOT / "model-probe").exists()], [0, True, False])

    # Fable 쉼 — 바로 닫았다 여는 실행은 opus 로, --close 의 기록은 fable 그대로 (다시 여는 때의 스위치를 따른다)
    restart.FABLE_PAUSE_FILE.write_text(pauseText)
    modelArgs = argparse.Namespace(only=["model-probe"], prefix=[], all=False, outdated=False, model=None, dry_run=True, timeout=10)
    modelTargets, _ = restart.collectSessions(modelArgs, None, None)
    check("Fable 쉼: 다시 열 명령은 opus · 목록에 쉼으로 바뀐 것이 보임",
          [modelTargets[0]["command"], f"모델 fable → opus {pauseMark}" in restart.describe(modelTargets[0])],
          ["claude --resume sid-model-probe --model opus", True])
    modelArgs.model = "fable"
    modelTargets, _ = restart.collectSessions(modelArgs, None, None)
    check("Fable 쉼: 사용자가 --model 을 주면 그 값 (쉼 중에도 fable 로 다시 열기)",
          [modelTargets[0]["command"], "fableChange" in modelTargets[0]], ["claude --resume sid-model-probe --model fable", False])
    parkArgs = argparse.Namespace(only=[], prefix=["model-probe"], all=False, outdated=False, model=None, dry_run=False, timeout=10)
    realStartWorker = restart.startWorker
    restart.startWorker = lambda planPath, logPath: None
    code, output = captureOutput(restart.closeBundle, parkArgs)
    restart.startWorker = realStartWorker
    parkedProbe = json.loads((restart.PARKED_ROOT / "model-probe" / "bundle.json").read_text())["targets"][0]
    check("Fable 쉼 중 --close: 닫아 두는 기록에는 fable 을 남김",
          [code, parkedProbe["resumeArgs"], "Fable 쉼" in output], [0, ["--model", "fable"], False])
    restart.listTmuxPanes = realListTmuxPanes
    (restart.SESSIONS_DIR / f"{modelSession.pid}.json").unlink()
    modelSession.kill()
    modelSession.wait()

    # 닫아 둔 묶음을 다시 열 때는 여는 때의 스위치를 따른다
    (restart.PROJECTS_DIR / "p" / "sid-model-probe.jsonl").write_text("")
    code, output = captureOutput(restart.reopenBundle, "model-probe", True)
    check("Fable 쉼 중 --reopen: fable 기록을 opus 로 열고 목록에 보임",
          [code, "claude --resume sid-model-probe --model opus" in output, f"모델 fable → opus {pauseMark}" in output],
          [0, True, True])
    code, output = captureOutput(restart.reopenBundle, "model-probe", True, "fable")
    check("Fable 쉼 중 --reopen --model fable: 그 값으로 엶",
          [code, "claude --resume sid-model-probe --model fable" in output, "Fable 쉼" in output], [0, True, False])
    restart.FABLE_PAUSE_FILE.unlink()
    code, output = captureOutput(restart.reopenBundle, "model-probe", True)
    check("쉼이 끝난 뒤 --reopen: 기록의 fable 그대로",
          [code, "claude --resume sid-model-probe --model fable" in output, "Fable 쉼" in output], [0, True, False])
    shutil.rmtree(restart.PARKED_ROOT / "model-probe")
    (restart.PROJECTS_DIR / "p" / "sid-model-probe.jsonl").unlink()


    # ------------------------------------------------------------ 인자 없는 실행 · 부른 세션 자리 · 이름 없는 --reopen · 낡은 기록
    def writeLiveSession(pid, name, sessionId, pane, status="idle"):
        (restart.SESSIONS_DIR / f"{pid}.json").write_text(json.dumps(
            {"pid": pid, "name": name, "sessionId": sessionId, "kind": "interactive", "status": status,
             "tmux": f"s:1.{pane}", "cwd": str(workRoot), "version": "1"}))

    def parkBundle(name, members):
        """닫아 둔 묶음 — 첫 이름이 메인 (새 window), 나머지는 메인 window 의 pane. 대화 기록 파일도 만든다."""
        targets = [parkTarget(0, member, "%0") for member in members]

        for target in targets:
            target["seat"] = {"kind": "main"} if target["name"] == name else {"kind": "pane", "owner": name}
            target["parent"] = None if target["name"] == name else name
            (restart.PROJECTS_DIR / "p" / f"{target['sessionId']}.jsonl").write_text("")

        (restart.PARKED_ROOT / name).mkdir(parents=True)
        restart.savePlan(restart.PARKED_ROOT / name / "bundle.json", {"mode": "close", "name": name, "startedAt": "2026-12-08 10:00:00",
                                                                     "closedAt": "2026-12-08 10:05:00", "timeout": 30, "targets": targets})

    def ownArgs(dryRun=True):
        return argparse.Namespace(only=[], prefix=[], all=False, outdated=False, model=None, dry_run=dryRun, timeout=10)

    check("묶음 이름: 하위 세션은 $CHILD_SESSION_MAIN · 아니면 자기 이름 · 이름이 없으면 태스크 폴더 · 그 밖은 정하지 못함",
          [restart.ownBundleName("m-x", "m", "/w")[0], restart.ownBundleName("task-A", None, "/w/tasks/B")[0],
           restart.ownBundleName(None, None, "/w/tasks/A/repo")[0], restart.ownBundleName(None, None, "/w/other")[0]],
          ["m", "task-A", "task-A", None])

    # 떠 있는 세션: task-A (부른 세션) · task-A-y (그 하위 세션) · task-B · task-B-z (다른 묶음) · task-AB (이름만 비슷)
    livePanes = {}
    livePids = {}
    for index, name in enumerate(["task-A", "task-A-y", "task-B", "task-B-z", "task-AB"]):
        livePids[name] = startDetachedSleep()
        livePanes[f"%{60 + index}"] = livePids[name]
        writeLiveSession(livePids[name], name, f"live-{name}", f"%{60 + index}")
    callerPid = livePids["task-A"]
    restart.listTmuxPanes = lambda: dict(livePanes)
    realFindOwnClaudePid = restart.findOwnClaudePid
    restart.findOwnClaudePid = lambda: callerPid
    realReadInstalledVersion = restart.readInstalledVersion
    restart.readInstalledVersion = lambda: "2"

    # 낡은 기록 — task-A-y 는 기록을 쓴 뒤 한 시간 더 일함 (대화 기록 파일이 지금), task-A 는 기록 뒤 바로 멈춤
    (restart.PAUSE_DIR / "task-A-y.md").write_text("# 낡은 기록")
    (restart.PAUSE_DIR / "task-A.md").write_text("# 새 기록")
    (restart.PROJECTS_DIR / "p" / "live-task-A-y.jsonl").write_text("")
    (restart.PROJECTS_DIR / "p" / "live-task-A.jsonl").write_text("")
    hourAgo = time.time() - 3600
    os.utime(restart.PAUSE_DIR / "task-A-y.md", (hourAgo, hourAgo))
    os.utime(restart.PROJECTS_DIR / "p" / "live-task-A.jsonl", (hourAgo, hourAgo))

    code, output = captureOutput(restart.restartOwnBundle, ownArgs())
    restartLines = [line.strip() for line in output.splitlines() if line.strip().startswith("다시 열 세션: ")]
    check("인자 없이: 부른 세션의 묶음만 (다른 묶음 · 이름만 비슷한 세션은 잡지 않음), 부른 세션은 맨 마지막",
          [code, "부른 세션의 묶음: task-A — 부른 세션 이름" in output,
           [line.split(" · ")[0].removeprefix("다시 열 세션: ") for line in restartLines]],
          [0, True, ["task-A-y", "task-A"]])
    staleLine = next(line for line in output.splitlines() if "task-A-y.md" in line)
    commandLines = [line.strip() for line in output.splitlines() if line.strip().startswith("claude --resume")]
    check("낡은 기록: 목록에 낡음 표시 · 그 세션 명령에는 이어가기 지시 없음 · 새 기록은 그대로 넘김",
          [staleLine.strip().startswith("멈춘 지점 기록이 낡음"), "--" in shlex.split(commandLines[0]), "--" in shlex.split(commandLines[1])],
          [True, False, True])

    os.environ["CHILD_SESSION_MAIN"] = "task-B"
    code, output = captureOutput(restart.restartOwnBundle, ownArgs())
    os.environ.pop("CHILD_SESSION_MAIN")
    check("인자 없이 하위 세션이 부르면 메인 ($CHILD_SESSION_MAIN) 묶음",
          [code, "부른 세션의 묶음: task-B — 하위 세션의 메인" in output,
           sorted(line.strip().split(" · ")[0].removeprefix("다시 열 세션: ") for line in output.splitlines() if "다시 열 세션: " in line)],
          [0, True, ["task-A", "task-B", "task-B-z"]])

    staleTarget = {"name": "task-A-y", "recordName": "task-A-y"}
    with contextlib.redirect_stdout(io.StringIO()):
        taken = restart.takePauseRecord(staleTarget, workRoot / "stale-run", time.time())
    freshTarget = {"name": "task-A", "recordName": "task-A"}
    freshTaken = restart.takePauseRecord(freshTarget, workRoot / "stale-run", hourAgo + 60)
    check("낡은 기록: 닫을 때 pause-stale/ 로 옮겨 지시에 쓰지 않음 · 새 기록은 pause/ 로 옮겨 씀 · 활동을 모르면 낡지 않음",
          [taken, Path(staleTarget["staleRecord"]).parent.name, (restart.PAUSE_DIR / "task-A-y.md").exists(),
           Path(freshTaken).parent.name, restart.isStaleRecord(freshTaken, None)],
          [None, "pause-stale", False, "pause", False])

    # 자기 이름으로 닫아 둔 묶음 — 부른 세션 task-A 가 그 메인과 이름이 같다 (같은 이름으로 새로 띄운 세션)
    parkBundle("task-A", ["task-A", "task-A-x"])
    code, output = captureOutput(restart.restartOwnBundle, ownArgs())
    reopenLines = [line.strip() for line in output.splitlines() if line.strip()[:1].isdigit()]
    check("인자 없이 · 자기 이름으로 닫아 둔 묶음이 있으면 그 묶음을 다시 엶 (재시작이 아님)",
          [code, "닫아 둔 묶음이 있어 그 묶음을 다시 엽니다" in output, "다시 열 세션: " in output,
           [line.split(" · ")[0] for line in reopenLines]],
          [0, True, False, ["1. task-A", "2. task-A-x"]])
    check("같은 이름 세션이 부른 세션이면 멈추지 않고 메인 자리는 부른 pane",
          ["멈춤" in output, "이 명령을 부른 세션 자리 (%60)" in reopenLines[0]], [False, True])

    startedPlans = []
    realStartWorker = restart.startWorker
    restart.startWorker = lambda planPath, logPath: startedPlans.append(planPath)
    tmuxCalls.clear()
    code, output = captureOutput(restart.restartOwnBundle, ownArgs(dryRun=False))
    restart.startWorker = realStartWorker
    check("부른 세션 자리: 바로 열지 않고 일꾼에 맡김 (부른 세션이 턴을 끝내야 닫힘)",
          [code, len(startedPlans), json.loads(startedPlans[0].read_text())["mode"], tmuxCommands("respawn-pane"),
           tmuxCommands("new-window"), restart.isAlive(callerPid)],
          [0, 1, "reopen", [], [], True])

    reopenPlan = json.loads(startedPlans[0].read_text())
    mainReopen = reopenPlan["targets"][0]
    writeLiveSession(callerPid, "task-A", "live-task-A", "%60", status="busy")
    restart.POLL_SECONDS = 0.05
    with contextlib.redirect_stdout(io.StringIO()):
        waited = restart.replaceCaller(mainReopen, "true", 0.3)
    check("부른 세션 자리: 부른 세션이 busy 면 닫지 않고 기다림 (제한 시간을 넘기면 실패로)",
          [waited, restart.isAlive(callerPid), tmuxCommands("respawn-pane")],
          [(None, "제한 시간 안에 부른 세션이 idle 이 되지 않음"), True, []])

    writeLiveSession(callerPid, "task-A", "live-task-A", "%60", status="idle")
    with contextlib.redirect_stdout(io.StringIO()):
        restart.work(startedPlans[0])
    opened = [call for call in tmuxCalls if call[1] in ("respawn-pane", "split-window", "new-window")]
    check("부른 세션 자리: idle 이 되면 부른 세션을 닫고 그 pane 에 메인을 연 뒤 하위 세션을 그 옆 pane 으로",
          [restart.isAlive(callerPid), [(call[1], call[call.index("-t") + 1]) for call in opened],
           opened[0][-1].startswith("claude --resume sid-task-A -n task-A"), (restart.PARKED_ROOT / "task-A").exists()],
          [False, [("respawn-pane", "%60"), ("split-window", "%60")], True, False])
    check("부른 세션 자리: 메인을 연 window 에 세션 이름을 다시 붙임 (세션을 띄운 셸 함수가 자동 이름을 켜도 zsh 가 되지 않게)",
          [call[2:] for call in tmuxCommands("rename-window")], [["-t", "%60", "task-A"]])

    # 같은 자리 다시 열기 — window 에 붙여 둔 이름은 다시 연 세션이 보인 뒤 되돌리고, 자동 이름이면 건드리지 않는다
    nameFormat = "#{?automatic-rename,,#{window_name}}"
    for pane, fixedName in (("%91", "task-R"), ("%92", "")):
        tmuxCalls.clear()
        fakeDisplay[(pane, nameFormat)] = fixedName
        restartPid = startDetachedSleep()
        restartTarget = parkTarget(restartPid, f"task-R{pane}", pane)
        writeSessionFile(restartPid, restartTarget["name"], restartTarget["sessionId"], pane)
        writeSessionFile(os.getpid(), restartTarget["name"], restartTarget["sessionId"], pane)
        restartPlanPath = workRoot / f"restart{pane}" / "plan.json"
        restartPlanPath.parent.mkdir()
        restart.restartTarget(restartTarget, restartPlanPath, {"targets": [restartTarget]})
        (restart.SESSIONS_DIR / f"{os.getpid()}.json").unlink()
        check(f"같은 자리 다시 열기 ({'붙여 둔 이름' if fixedName else '자동 이름'}): window 이름",
              [restartTarget["state"], [call[2:] for call in tmuxCommands("rename-window")]],
              ["reopened", [["-t", pane, fixedName]] if fixedName else []])

    # 이름 없는 --reopen — 다 떠 있는 묶음은 후보에서 빼고, 하나면 열고 여럿이면 목록 · 종료코드 4
    parkBundle("task-P", ["task-P", "task-P-x"])
    parkBundle("task-Q", ["task-Q"])
    code, output = captureOutput(restart.reopenUnnamed, True)
    check("이름 없는 --reopen: 후보가 여럿이면 목록만 찍고 종료코드 4",
          [code, "task-P · 닫은 시각 2026-12-08 10:05:00 · 세션 2개" in output, "task-Q · 닫은 시각" in output, "1. " in output],
          [restart.EXIT_CHOOSE, True, True, False])
    writeLiveSession(startDetachedSleep(), "task-Q", "sid-task-Q", "%70")
    code, output = captureOutput(restart.reopenUnnamed, True)
    check("이름 없는 --reopen: 이미 다 떠 있는 묶음은 빼고 남은 하나를 엶",
          [code, "닫아 둔 묶음 task-P 을 다시 엽니다" in output, [line.strip().split(" · ")[0] for line in output.splitlines() if line.strip()[:1].isdigit()]],
          [0, True, ["1. task-P", "2. task-P-x"]])

    # 같은 초에 부른 실행 — 시계를 고정해 실행 폴더 이름 (restart-<시각>) 이 늘 겹치게 한다
    class FrozenClock(datetime):
        @classmethod
        def now(cls, tz=None):
            return cls(2026, 12, 8, 11, 0, 0)

    realClock = restart.datetime
    restart.datetime = FrozenClock
    parkBundle("same-1", ["same-1"])
    parkBundle("same-2", ["same-2"])
    codes = [captureOutput(restart.reopenBundle, name, False)[0] for name in ("same-1", "same-2")]
    runDirs = [restart.STATE_ROOT / name for name in ("restart-20261208-110000", "restart-20261208-110000-2")]
    check("같은 초에 다른 묶음을 다시 열어도 실행 폴더가 따로 — 묶음 기록이 저마다 옮겨짐",
          [codes, [json.loads((runDir / "parked" / "bundle.json").read_text())["name"] for runDir in runDirs],
           [(restart.PARKED_ROOT / name).exists() for name in ("same-1", "same-2")]],
          [[0, 0], ["same-1", "same-2"], [False, False]])

    startedPlans = []
    restart.startWorker = lambda planPath, logPath: startedPlans.append(planPath)
    for name in ("task-B", "task-AB"):
        sameArgs = argparse.Namespace(only=[name], prefix=[], all=False, outdated=False, model=None, dry_run=False, timeout=10)
        captureOutput(restart.restartPicked, sameArgs, None)
    restart.startWorker = realStartWorker
    check("같은 초에 재시작을 두 번 불러도 plan.json 을 덮어쓰지 않음",
          [[target["name"] for target in json.loads(planPath.read_text())["targets"]] for planPath in startedPlans],
          [["task-B"], ["task-AB"]])

    with ThreadPoolExecutor(max_workers=8) as pool:
        madeDirs = list(pool.map(lambda _: restart.makeRunDir(), range(40)))
    check("한꺼번에 만들어도 실행 폴더가 겹치지 않음", [len(set(madeDirs)), all(madeDir.is_dir() for madeDir in madeDirs)], [40, True])
    restart.datetime = realClock

    restart.readInstalledVersion = realReadInstalledVersion
    restart.findOwnClaudePid = realFindOwnClaudePid
    restart.listTmuxPanes = realListTmuxPanes

    os.environ.pop("TMUX")
    os.environ.pop("TMUX_PANE")
    restart.run = realRun
    for pidFile in restart.SESSIONS_DIR.iterdir():
        stalePid = json.loads(pidFile.read_text())["pid"]
        if stalePid != os.getpid() and restart.isAlive(stalePid):
            os.kill(stalePid, signal.SIGTERM)

fablePauseDir.cleanup()
print(f"통과 {passed} · 실패 {failed}")
sys.exit(1 if failed else 0)
