#!/usr/bin/env python3
"""Fable 쉼 자동 켜기 — StopFailure 훅 입력 (stdin JSON) 을 읽어, Fable 세션이 한도 오류로 멈췄으면 스위치 파일을 켠다.

스위치 파일: $CLAUDE_FABLE_PAUSE_FILE > ${XDG_STATE_HOME:-~/.local/state}/claude/fable-paused-until
  첫 줄: 쉼이 끝나는 epoch 초, 둘째 줄: 켠 쪽 (auto). 읽는 쪽 (dotfiles 의 claude 함수 · sessions spawn.sh ·
  taskspace task-intake · statusline) 은 앞으로의 시각일 때만 fable 대신 opus 로 띄운다.

판단 (문서: StopFailure 입력에는 오류 종류 `error` 만 있고 모델 · 재충전 시각은 없다):
  - error 가 rate_limit · billing_error 가 아니면 아무것도 하지 않는다
  - 세션 모델은 대화 기록 (transcript_path) 의 마지막 실제 답 (message.model, "<synthetic>" 제외) 에서 읽고,
    답이 하나도 없으면 (첫 요청부터 실패) 조상 claude 프로세스의 `--model` 인자에서 읽는다 (몇 대까지 볼지
    $CLAUDE_FABLE_PAUSE_MAX_ANCESTORS, 기본 6 — 시험은 0 으로 끈다). fable 이 아니면 아무것도 하지 않는다
  - 끝나는 시각은 지금 + $CLAUDE_FABLE_PAUSE_AUTO_HOURS (기본 5) 시간. 이미 더 늦게 켜져 있으면 줄이지 않는다
  - 켠 일은 스위치 파일 옆 fable-pause.log 에 한 줄 남긴다 (실제 한도 오류가 어떤 error 값으로 오는지 보려고)
실패는 조용히 넘어간다.
"""

import json
import os
import subprocess
import sys
import time

TRIGGER_ERRORS = {"rate_limit", "billing_error"}
TAIL_BYTES = 2 * 1024 * 1024
MAX_ANCESTORS = 6


def pause_file():
    explicit = os.environ.get("CLAUDE_FABLE_PAUSE_FILE")
    if explicit:
        return explicit
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")
    return os.path.join(state, "claude", "fable-paused-until")


def model_from_transcript(path):
    if not path or not os.path.isfile(path):
        return ""
    with open(path, "rb") as handle:
        handle.seek(0, os.SEEK_END)
        size = handle.tell()
        handle.seek(max(0, size - TAIL_BYTES))
        lines = handle.read().splitlines()
    for raw in reversed(lines):
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        if entry.get("type") != "assistant":
            continue
        model = (entry.get("message") or {}).get("model") or ""
        if model and model != "<synthetic>":
            return model
    return ""


def model_from_args(args):
    for index, arg in enumerate(args):
        if arg.startswith("--model="):
            return arg.split("=", 1)[1]
        if arg == "--model" and index + 1 < len(args):
            return args[index + 1]
    return ""


def max_ancestors():
    value = os.environ.get("CLAUDE_FABLE_PAUSE_MAX_ANCESTORS", "")
    return int(value) if value.isdigit() else MAX_ANCESTORS


def model_from_ancestors():
    pid = os.getppid()
    for _ in range(max_ancestors()):
        if pid <= 1:
            return ""
        try:
            out = subprocess.run(["ps", "-o", "ppid=,args=", "-p", str(pid)],
                                 capture_output=True, text=True, timeout=2).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            return ""
        if not out:
            return ""
        ppid, _, command = out.partition(" ")
        words = command.split()
        if words and os.path.basename(words[0]) == "claude":
            return model_from_args(words[1:])
        try:
            pid = int(ppid)
        except ValueError:
            return ""
    return ""


def current_until(path):
    try:
        with open(path, encoding="utf-8") as handle:
            first = handle.readline().strip()
        return int(first) if first.isdigit() else 0
    except OSError:
        return 0


def auto_hours():
    try:
        hours = float(os.environ.get("CLAUDE_FABLE_PAUSE_AUTO_HOURS", "5"))
    except ValueError:
        return 5.0
    return hours if hours > 0 else 5.0


def write_pause(path, until):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write(f"{until}\nauto\n")
    os.replace(tmp, path)


def append_log(path, line):
    with open(os.path.join(os.path.dirname(path), "fable-pause.log"), "a", encoding="utf-8") as handle:
        handle.write(line + "\n")


def main():
    data = json.load(sys.stdin)
    error = data.get("error") or ""
    if error not in TRIGGER_ERRORS:
        return
    model = data.get("model") or model_from_transcript(data.get("transcript_path")) or model_from_ancestors()
    if "fable" not in model.lower():
        return
    path = pause_file()
    now = int(time.time())
    until = max(now + int(auto_hours() * 3600), current_until(path))
    write_pause(path, until)
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(now))
    append_log(path, f"{stamp} auto until={until} error={error} model={model} session={data.get('session_id', '')}")


if __name__ == "__main__":
    try:
        main()
    except Exception:  # 훅은 막지 않는다 — 어떤 실패도 조용히
        pass
    sys.exit(0)
