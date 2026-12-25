#!/usr/bin/env python3
"""진행표 명령 · 기다림 검사 훅 시험 — bin/board 와 hooks/work-board.sh 를 실제로 실행한다. 임시 폴더 안에서만 돈다.

  python3 tests/test_work_board.py

훅 입력의 꼴 (background_tasks · session_crons · stop_hook_active · last_assistant_message) 은 Claude Code 훅 문서를 따른다.
"""

import datetime
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BOARD = os.path.join(PLUGIN_ROOT, "bin", "board")
HOOK = os.path.join(PLUGIN_ROOT, "hooks", "work-board.sh")
BASE = ("--title", "일 이름", "--pass", "시험 통과", "--blocked", "다른 길로")
RELEASE = ("--release", "--approver", "담당", "--backup", "대리", "--qa", "화면", "--scope", "전체, 바로", "--with", "없음")
SHELL_TASK = {"id": "t", "type": "shell", "status": "running", "command": "make"}
CRON = {"id": "c", "schedule": "0 9 * * *", "recurring": False, "prompt": "확인"}
MAX_LOG_BYTES = 512 * 1024


def after_hours(hours):
    return (datetime.datetime.now() + datetime.timedelta(hours=hours)).strftime("%Y-%m-%d %H:%M")


class WorkBoardTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = os.path.realpath(self.tmp.name)
        self.task = os.path.join(self.root, "work", "tasks", "T-1")
        self.boards = os.path.join(self.root, "state", "claude", "boards")
        self.file = os.path.join(self.task, "board.json")
        os.makedirs(self.task)
        self.write(os.path.join(self.task, "notes.md"), "# 기록\n")

    def write(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)

        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)

    def read(self, path):
        with open(path, encoding="utf-8") as handle:
            return handle.read()

    def env(self, session="s-1", **extra):
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "XDG_STATE_HOME": os.path.join(self.root, "state"),
               "CLAUDE_CODE_SESSION_ID": session, **extra}

        return {name: value for name, value in env.items() if value is not None}

    def board(self, *args, code=0, cwd=None, **env):
        result = subprocess.run([BOARD, *args], capture_output=True, text=True, cwd=cwd or self.task, env=self.env(**env))
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertNotIn("Traceback", result.stderr)

        return result.stdout if code == 0 else result.stderr

    def add(self, item_id, *args, **options):
        return self.board("add", item_id, *BASE, *args, **options)

    def items(self):
        return {item["id"]: item for item in json.loads(self.read(self.file))["items"]}

    def edit_item(self, item_id, **fields):
        """명령으로는 만들 수 없는 상태 (지난 시각 등) 를 파일에 직접 만든다."""
        board = json.loads(self.read(self.file))

        for item in board["items"]:
            if item["id"] == item_id:
                item.update(fields)

        self.write(self.file, json.dumps(board))

    def run_hook(self, event, data, **env):
        result = subprocess.run([shutil.which("bash"), HOOK, event], input=data, capture_output=True, env=self.env(**env))
        self.assertEqual((result.returncode, result.stderr), (0, b""))

        return result.stdout.decode("utf-8")

    def stop(self, session="s-1", drop=(), env=None, **extra):
        """돌려보낸 글을 낸다. 통과하면 None."""
        payload = {"session_id": session, "cwd": self.task, "hook_event_name": "Stop", "permission_mode": "bypassPermissions",
                   "stop_hook_active": False, "last_assistant_message": "끝", "background_tasks": [], "session_crons": [], **extra}
        payload = {name: value for name, value in payload.items() if name not in drop}
        output = self.run_hook("stop", json.dumps(payload).encode("utf-8"), **{"session": session, **(env or {})})

        if not output:
            return None

        output = json.loads(output)
        self.assertEqual(set(output), {"decision", "reason"})
        self.assertEqual(output["decision"], "block")

        return output["reason"]

    def start(self, session="s-1", cwd=None, env=None, **extra):
        payload = {"session_id": session, "cwd": cwd or self.task, "hook_event_name": "SessionStart", "source": "resume", **extra}
        output = self.run_hook("start", json.dumps(payload).encode("utf-8"), **{"session": session, **(env or {})})

        if not output:
            return ""

        notice = json.loads(output)["hookSpecificOutput"]["additionalContext"]
        self.assertNotIn("\n", notice)

        return notice

    def log(self):
        return [json.loads(line) for line in self.read(os.path.join(self.boards, "log.jsonl")).splitlines()]

    # ---------- 넣을 때 검사 ----------

    def test_add_reports_every_missing_field_and_keeps_file(self):
        message = self.board("add", "a", "--title", " 상황 봐서 ", "--pass", "tbd", "--release", "--qa", "-", "--after", "none", code=2)

        for name in ("title", "pass", "blocked", "approver", "backup", "qa", "scope", "with"):
            self.assertIn(f"빠진 칸 {name}:", message)

        self.assertIn("없는 id 를 가리킨다: none", message)
        self.assertFalse(os.path.exists(self.file))

        self.add("a")
        before = self.read(self.file)
        self.board("add", "b", code=2)
        self.assertEqual(self.read(self.file), before)

    def test_every_placeholder_is_blank(self):
        for value in ("미정", "TBD", "나중에", "추후", "상황 봐서", "-", ""):
            self.assertIn("빠진 칸 title", self.board("add", "a", "--title", value, "--pass", "x", "--blocked", "y", code=2))

        self.board("add", "a", "--title", "미정인 값 정리", "--pass", "x", "--blocked", "y")

    def test_release_needs_backup_when_there_is_an_approver(self):
        release = list(RELEASE)
        release[release.index("대리")] = "없음"
        self.assertIn("backup 은 `없음` 일 수 없다", self.add("a", *release, code=2))

        release[release.index("담당")] = "없음"
        self.add("a", *release)
        self.assertTrue(self.items()["a"]["release"])

    def test_duplicate_bad_id_and_cycle_are_rejected(self):
        self.add("a")
        self.add("b", "--after", "a")
        self.add("c", "--after", "a,b")

        self.assertIn("이미 있는 id", self.add("a", code=2))
        self.assertIn("자기 자신", self.board("set", "a", "after=c", code=2))
        self.assertIn("자기 자신", self.board("set", "a", "after=a", code=2))

        for bad in ("a b", "a:b", "a,b"):
            self.assertIn("id 에는", self.add(bad, code=2))

        self.assertEqual(self.items()["a"]["after"], [])

    def test_set_changes_fields_and_rejects_bad_ones(self):
        self.add("a")
        updated = self.items()["a"]["updated"]
        self.board("set", "a", "state=doing", "owner=task-x", "title=새 이름=둘")
        item = self.items()["a"]
        self.assertEqual((item["state"], item["owner"], item["title"]), ("doing", "task-x", "새 이름=둘"))
        self.assertGreater(item["updated"], updated)

        for change in ("state=waiting", "state=none", "color=red", "title", "title=미정", "release=true", "release=yes"):
            self.board("set", "a", change, code=2)

        self.board("set", "none", "state=done", code=2)
        self.assertEqual(self.items()["a"], item)

        self.board("set", "a", "owner=")
        self.assertEqual(self.items()["a"]["owner"], "")

    def test_wait_needs_a_reason_by_kind(self):
        self.add("a")
        missing = {
            (): ["kind"],
            ("--kind", "user"): ["what", "no"],
            ("--kind", "user", "--what", "x", "--no", "8"): ["no"],
            ("--kind", "approval", "--what", "x"): ["until"],
            ("--kind", "external", "--what", "x"): ["until", "basis"],
            ("--kind", "watch", "--what", "x", "--until", after_hours(3), "--basis", "나중에"): ["basis"],
        }

        for args, names in missing.items():
            message = self.board("wait", "a", *args, code=2)

            for name in names:
                self.assertIn(f"빠진 칸 {name}:", message)

        self.assertIn("backup 이 없다", self.board("wait", "a", "--kind", "approval", "--what", "x", "--until", after_hours(3), code=2))
        self.assertIn("꼴", self.board("wait", "a", "--kind", "external", "--what", "x", "--until", "저녁", "--basis", "공지", code=2))
        self.assertIn("지난 시각", self.board("wait", "a", "--kind", "external", "--what", "x", "--until", after_hours(-1), "--basis", "공지", code=2))
        self.assertEqual(self.items()["a"]["state"], "todo")

        self.board("wait", "a", "--kind", "user", "--what", "범위", "--no", "6")
        self.assertEqual(self.items()["a"]["wait"], {"kind": "user", "what": "범위", "no": "⑥"})
        self.board("set", "a", "backup=대리")
        self.board("wait", "a", "--kind", "approval", "--what", "승인", "--until", after_hours(3))
        self.assertIn("backup", self.board("set", "a", "backup=", code=2))
        self.board("set", "a", "state=doing")
        self.assertNotIn("wait", self.items()["a"])

    def test_wrong_option_is_rejected(self):
        self.add("a", "--titel", "x", code=2)
        self.board("remove", "a", code=2)
        self.assertFalse(os.path.exists(self.file))

    # ---------- 파일 찾기 · 주인 ----------

    def test_only_add_creates_and_tells_the_path(self):
        for args in (("show",), ("claim",), ("set", "a", "state=done"), ("wait", "a", "--kind", "user", "--what", "x", "--no", "6")):
            self.assertIn("진행표가 없다", self.board(*args, code=2))

        self.assertIn(f"새 진행표: {self.file}", self.add("a"))
        self.assertNotIn("새 진행표", self.add("b"))

    def test_board_place_by_folder(self):
        repo = os.path.join(self.task, "repo")
        os.makedirs(os.path.join(repo, "src", "tasks", "mail"))
        self.write(os.path.join(repo, ".git"), "gitdir: x\n")
        self.assertIn(self.file, self.add("a", cwd=os.path.join(repo, "src", "tasks", "mail")))

        alone = os.path.join(self.root, "alone")
        os.makedirs(os.path.join(alone, ".git"))
        os.makedirs(os.path.join(alone, "tasks", "mail"))
        self.assertIn(os.path.join(alone, ".prompts", "board.json"),
                      self.add("a", cwd=os.path.join(alone, "tasks", "mail"), session="s-2"))
        self.assertIn("찾지 못했다", self.add("a", cwd=self.root, session="s-3", code=2))

    def test_linked_board_then_explicit_file(self):
        self.add("a")
        self.assertIn(self.file, self.board("show", cwd=self.root))
        other = os.path.join(self.root, "other.json")
        output = self.add("b", "--file", other)
        self.assertIn(other, output)
        self.assertIn(f"앞 진행표는 보지 않는다: {self.file}", output)
        self.assertIn(other, self.board("show"))
        self.assertIn(self.file, self.board("--file", self.file, "show"))

    def test_other_session_must_claim(self):
        self.add("a")
        message = self.board("set", "a", "state=done", session="s-2", code=2)
        self.assertIn("board claim", message)
        self.assertEqual(self.items()["a"]["state"], "todo")
        self.assertIn("a — 일 이름", self.board("show", session="s-2"))

        self.board("claim", session="s-2")
        self.board("set", "a", "state=doing", session="s-2")
        self.assertIn("board claim", self.board("set", "a", "state=done", code=2))
        self.assertIsNone(self.stop())
        self.assertIsNotNone(self.stop(session="s-2"))

    def test_child_session_only_reads(self):
        child = {"CHILD_SESSION_MAIN": "task-1", "CHILD_SESSION_COORDINATOR": "1", "CLAUDE_PID": "77"}
        self.write(os.path.join(self.root, ".claude", "sessions", "77.json"), json.dumps({"name": "task-1-api"}))
        self.assertIn("하위 세션", self.add("a", code=2, **child))
        self.add("a")

        for session in ("s-1", "s-2"):
            self.assertIn("하위 세션", self.board("claim", session=session, code=2, **child))
            self.assertIn("하위 세션", self.board("set", "a", "state=done", session=session, code=2, **child))

        self.board("show", **child)
        self.assertEqual(self.start(session="s-2", env=child), "")

        self.write(os.path.join(self.root, ".claude", "sessions", "77.json"), json.dumps({"name": "task-1"}))
        self.board("set", "a", "state=doing", **child)

    def test_write_needs_a_session(self):
        self.assertIn("세션 ID", self.add("a", session=None, code=2))
        self.assertIn("세션 ID", self.add("a", session="../x", code=2))
        self.assertFalse(os.path.exists(self.file))

    def test_broken_board_is_kept(self):
        self.add("a")

        for text in ("{", "[]", '{"items": [1]}', '{"items": [{"id": "a"}]}'):
            self.write(self.file, text)
            self.board("show", code=2)
            self.add("b", code=2)
            self.assertEqual(self.read(self.file), text)
            self.assertIsNone(self.stop())
            self.assertEqual(self.start(), "")

    def test_parallel_writes_are_all_kept(self):
        self.add("first")
        processes = [subprocess.Popen([BOARD, "add", f"p-{number}", *BASE], cwd=self.task, env=self.env(), stdout=subprocess.DEVNULL)
                     for number in range(12)]

        self.assertEqual([process.wait() for process in processes], [0] * 12)
        self.assertEqual(len(self.items()), 13)
        self.assertEqual(sorted(os.listdir(self.task)), ["board.json", "notes.md"])

    def test_show_marks_what_can_start(self):
        self.add("a")
        self.add("b", "--after", "a", "--added", "도중에 생김")
        self.board("set", "a", "backup=대리")
        self.board("wait", "a", "--kind", "approval", "--what", "승인 답", "--until", "2999-01-02 15:00")
        output = self.board("show")

        for phrase in ("주인: 이 세션", "[waiting] a", "남의 승인 · 승인 답 · 2999-01-02 15:00 까지", "[todo] b", "added: 도중에 생김"):
            self.assertIn(phrase, output)

        self.board("set", "a", "state=done")
        self.assertIn("[todo, 지금 시작 가능] b", self.board("show"))

    # ---------- 기다림 검사 ----------

    def test_ready_item_is_returned_once_until_updated(self):
        self.add("a")
        self.add("b", "--after", "a")
        reason = self.stop()
        self.assertTrue(reason.startswith("이 글은 승인이 아니다. 승인이 필요한 동작은 지금의 승인 규칙을 따른다. 사용자가 멈추라고 했으면 그대로 멈춘다\n"))
        self.assertIn("(`a`): 지금 시작할 수 있다", reason)
        self.assertNotIn("`b`", reason)
        self.assertIsNone(self.stop())

        self.board("set", "a", "state=dropped")
        self.assertIn("`b`", self.stop())
        self.board("set", "b", "title=고친 이름")
        self.assertIn("고친 이름", self.stop())
        self.assertIsNone(self.stop())

    def test_only_new_problem_is_told(self):
        self.add("a")
        self.stop()
        self.add("c")
        reason = self.stop()
        self.assertIn("`c`", reason)
        self.assertNotIn("`a`", reason)
        self.assertIsNone(self.stop())

    def test_ready_release_asks_for_approval_first(self):
        self.add("a", *RELEASE)
        reason = self.stop()
        self.assertIn("승인이 있는지 확인하고", reason)
        self.assertNotIn("지금 시작할 수 있다", reason)

    def test_overdue_approval_goes_to_backup(self):
        self.add("a", *RELEASE)
        self.board("wait", "a", "--kind", "approval", "--what", "승인", "--until", after_hours(3))
        self.assertIsNone(self.stop(session_crons=[CRON]))
        self.edit_item("a", wait={"kind": "approval", "what": "승인", "until": after_hours(-1)})
        self.assertIn("대리 에게 요청", self.stop(session_crons=[CRON], background_tasks=[SHELL_TASK]))
        self.assertIsNone(self.stop())

    def test_overdue_other_wait(self):
        self.add("a")
        self.board("wait", "a", "--kind", "watch", "--what", "오류 수", "--until", after_hours(3), "--basis", "배포 규칙")
        self.edit_item("a", wait={"kind": "watch", "what": "오류 수", "until": after_hours(-1), "basis": "배포 규칙"})
        self.assertIn("지났다. 결과를 확인", self.stop(drop=("background_tasks", "session_crons")))

    def test_waiting_without_wakeup(self):
        self.add("a")
        self.board("wait", "a", "--kind", "external", "--what", "창구 열림", "--until", after_hours(3), "--basis", "공지")

        for passing in ({"session_crons": [CRON]}, {"background_tasks": [SHELL_TASK]},
                        {"background_tasks": [{"type": "monitor", "status": "running", "command": "tail"}]},
                        {"drop": ("session_crons",)}, {"drop": ("background_tasks",)}):
            self.assertIsNone(self.stop(**passing), passing)

        self.assertIn("깨울 예약을 건다", self.stop(background_tasks=[{"type": "monitor", "status": "running", "server": "x"},
                                                              {**SHELL_TASK, "status": "completed"}]))

    def test_user_wait_passes(self):
        self.add("a")
        self.board("wait", "a", "--kind", "user", "--what", "범위", "--no", "⑥")
        self.assertIsNone(self.stop())

    def test_idle_doing(self):
        self.add("a")
        self.board("set", "a", "state=doing")
        asking = ("**지금**: 절반\n**사용자 몫**: [⑥ 범위] 고르기 — 1안\n**다음**: 없음",
                  "**사용자 몫**:\n- [⑥ 범위] 고르기\n**다음**: 없음", "**사용자 몫**: [대기] 앞 턴의 ⑥ 질문")

        for passing in ({"background_tasks": [SHELL_TASK]}, {"drop": ("background_tasks",)},
                        *({"last_assistant_message": message} for message in asking)):
            self.assertIsNone(self.stop(**passing), passing)

        self.assertIn("도는 작업이 없다", self.stop(last_assistant_message="**사용자 몫**: 없음\n**다음**: [대기] 저녁에 배포"))
        self.board("set", "a", "state=doing")
        self.assertIsNotNone(self.stop(last_assistant_message="**사용자 몫**:\n**다음**: 저녁에 배포"))
        self.board("set", "a", "state=doing")
        self.assertIsNotNone(self.stop(drop=("session_crons", "last_assistant_message")))

    def test_stale_owner(self):
        self.add("a", "--owner", "task-x")
        self.board("set", "a", "state=doing")
        self.assertIsNone(self.stop())

        updated = datetime.datetime.now().astimezone() - datetime.timedelta(hours=2, minutes=1)
        self.edit_item("a", updated=updated.isoformat())
        self.assertIn("task-x 에 맡긴 뒤 2시간", self.stop(background_tasks=[SHELL_TASK]))
        self.assertIsNone(self.stop())

    def test_pass_conditions(self):
        self.add("a")

        for passing in ({"stop_hook_active": True}, {"agent_id": "x"}, {"permission_mode": "plan"},
                        {"env": {"CLAUDE_BOARD_CHECK": "off"}}, {"session": "s-2"}, {"env": {"PATH": self.tools_without_python()}}):
            self.assertIsNone(self.stop(**passing), passing)

        moved = os.path.join(self.root, "archive.json")
        os.rename(self.file, moved)
        self.assertIsNone(self.stop())
        os.rename(moved, self.file)
        self.assertIsNotNone(self.stop())

    def tools_without_python(self):
        tools = os.path.join(self.root, "tools")
        os.makedirs(tools)
        os.symlink(shutil.which("dirname"), os.path.join(tools, "dirname"))

        return tools

    def test_broken_input_passes(self):
        self.add("a")

        for data in (b"", b"{", b"[]", b"null", b"\xff", b"{}"):
            for event in ("stop", "start", "unknown"):
                self.assertEqual(self.run_hook(event, data), "", (event, data))

        self.board("set", "a", "state=doing")
        self.assertIsNone(self.stop(background_tasks=3))
        self.assertIsNone(self.stop(background_tasks=["글"]))
        self.assertIsNotNone(self.stop())

    def test_passes_when_returned_problems_cannot_be_saved(self):
        self.add("a")
        os.makedirs(os.path.join(self.boards, "s-1.returned.json"))
        self.assertIsNone(self.stop())

    def test_unlinked_session_does_not_start_python(self):
        self.add("a")
        tools = os.path.join(self.root, "marked")
        marker = os.path.join(self.root, "python-started")
        self.write(os.path.join(tools, "python3"), f'#!/bin/sh\necho started >"{marker}"\n')
        os.chmod(os.path.join(tools, "python3"), 0o755)
        path = tools + ":/usr/bin:/bin"

        self.assertIsNone(self.stop(session="s-2", env={"PATH": path}))
        self.assertFalse(os.path.exists(marker))
        self.assertIsNone(self.stop(env={"PATH": path}))
        self.assertTrue(os.path.exists(marker))

    def test_session_id_falls_back_to_input(self):
        self.add("a")
        self.assertIsNotNone(self.stop(env={"session": None}))

    def test_default_state_folder(self):
        self.add("a", XDG_STATE_HOME=None)
        self.assertTrue(os.path.isfile(os.path.join(self.root, ".local", "state", "claude", "boards", "s-1")))
        self.assertIsNotNone(self.stop(env={"XDG_STATE_HOME": None}))

    # ---------- 지난 멈춤 ----------

    def test_past_halts_are_returned_and_grounded_wait_passes(self):
        self.board("add", "deploy", *BASE, *RELEASE)
        self.assertIn("backup", self.add("no-backup", "--release", "--approver", "담당", "--qa", "x", "--scope", "x", "--with", "없음", code=2))
        self.assertIn("basis", self.board("wait", "deploy", "--kind", "external", "--what", "저녁에 배포", "--until", after_hours(5), code=2))
        self.add("review")
        self.board("wait", "deploy", "--kind", "approval", "--what", "배포 승인", "--until", after_hours(1))
        reason = self.stop()
        self.assertIn("(`review`): 지금 시작할 수 있다", reason)
        self.assertIn("(`deploy`)", reason)

        self.board("set", "review", "state=done")
        self.board("wait", "deploy", "--kind", "approval", "--what", "배포 승인", "--until", after_hours(1))
        self.assertIsNone(self.stop(session_crons=[CRON]))

    # ---------- 세션 시작 알림 · 기록 ----------

    def test_start_notice(self):
        self.assertEqual(self.start(), "")
        self.add("a")
        self.add("b")
        self.board("wait", "b", "--kind", "external", "--what", "x", "--until", "2999-01-02 15:00", "--basis", "공지")
        own = self.start()
        self.assertIn("안 끝난 일 2개", own)
        self.assertIn("b 2999-01-02 15:00", own)
        self.assertNotIn("board claim", own)

        other = self.start(session="s-2")
        self.assertIn("board claim", other)
        self.assertEqual(self.start(session="s-2", cwd=self.root), "")
        self.assertEqual(self.start(agent_id="x"), "")

        self.board("set", "a", "state=done")
        self.board("set", "b", "state=dropped")
        self.assertEqual(self.start(), "")

    def test_log_has_no_item_names_and_is_private(self):
        self.board("add", "secret-id", "--title", "비밀 이름", "--pass", "x", "--blocked", "y")
        self.stop()
        self.stop()
        self.board("wait", "secret-id", "--kind", "user", "--what", "비밀 질문", "--no", "6")
        self.board("set", "secret-id", "state=done")
        self.board("claim")
        self.stop()
        entries = [(entry["event"], entry.get("action") or entry["verdict"], entry.get("kinds")) for entry in self.log()]

        self.assertEqual(entries, [("write", "add", None), ("check", "block", ["ready"]), ("check", "pass", ["ready"]),
                                   ("write", "wait:user", None), ("write", "set:done", None), ("write", "claim", None),
                                   ("check", "pass", [])])
        log = self.read(os.path.join(self.boards, "log.jsonl"))
        self.assertNotIn("secret", log)
        self.assertNotIn("비밀", log)
        self.assertEqual(stat.S_IMODE(os.stat(self.boards).st_mode), 0o700)

        for name in os.listdir(self.boards):
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.boards, name)).st_mode), 0o600, name)

    def test_log_is_trimmed(self):
        self.write(os.path.join(self.boards, "log.jsonl"), ('{"at": "' + "x" * 1000 + '"}\n') * (MAX_LOG_BYTES // 1000 + 10))
        self.add("a")
        self.assertLessEqual(os.path.getsize(os.path.join(self.boards, "log.jsonl")), MAX_LOG_BYTES // 2)
        self.assertEqual(self.log()[-1]["action"], "add")


if __name__ == "__main__":
    unittest.main()
