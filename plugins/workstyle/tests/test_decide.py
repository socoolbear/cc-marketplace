#!/usr/bin/env python3
"""결정 질문 기록 훅 · 리포트 · 조건 틀 시험 — 합성 데이터만 쓴다. 격리한 임시 폴더 안에서 돌린다.

  python3 tests/test_decide.py

기록 시험의 질문은 근거 검사 (tests/test_check_question.py) 에 걸리지 않게 ⑤ · ⑥ 이 아닌 번호를 쓴다.

훅 입력 형식은 실측 (2026-12-04, Claude Code 2.1.336) 을 따른다:
  - 추천 선택 · 직접 쓴 답 · 여러 개 선택: PreToolUse 와 PostToolUse 가 온다. 답은 tool_response.answers[질문] 글
    (여러 개 선택은 ", " 로 이음, 직접 쓴 답은 그 글 그대로)
  - Esc 거절 · 「Chat about this」: PreToolUse 만 오고 PostToolUse (Failure 포함) 는 오지 않는다.
    대화 기록의 tool_result 로만 갈린다 ("clarify these questions" 가 있으면 대화로)
"""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOOK = os.path.join(PLUGIN_ROOT, "hooks", "record-decision.sh")
REPORT = os.path.join(PLUGIN_ROOT, "bin", "decide-report")
FAKE_HASH = "abc123def456"


def question(text, header, labels, multi=False):
    return {"question": text, "header": header, "multiSelect": multi,
            "options": [{"label": label, "description": f"{label} 설명"} for label in labels]}


class Sandbox:
    def __init__(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = os.path.realpath(self.temp.name)
        self.workspace = os.path.join(self.root, "ws")
        self.inside = os.path.join(self.workspace, "tasks", "T-1", "app")
        self.outside = os.path.join(self.root, "elsewhere")
        self.state = os.path.join(self.root, "state")
        self.transcript = os.path.join(self.root, "transcript.jsonl")

        for path in (self.inside, os.path.join(self.workspace, ".bares"), self.outside):
            os.makedirs(path)

        open(self.transcript, "w").close()

    def env(self, **extra):
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": os.path.join(self.root, "home"),
            "DECIDE_STATE_DIR": self.state,
            "CLAUDE_PLUGIN_ROOT": os.path.join(self.root, "cache", "workstyle", FAKE_HASH),
        }
        env.update(extra)

        return env

    def hook(self, event, payload, **env):
        result = subprocess.run(["bash", HOOK, event], input=json.dumps(payload), capture_output=True, text=True,
                                env=self.env(**env), timeout=10)

        return result

    def payload(self, tool_use_id, questions, cwd=None, answers=None, session="s-1", prompt=None):
        payload = {"session_id": session, "transcript_path": self.transcript, "cwd": cwd or self.inside,
                   "tool_name": "AskUserQuestion", "tool_use_id": tool_use_id, "tool_input": {"questions": questions}}

        if answers is not None:
            payload["tool_input"]["answers"] = answers
            payload["tool_response"] = {"questions": questions, "answers": answers, "annotations": {}}

        if prompt is not None:
            payload = {"session_id": session, "transcript_path": self.transcript, "cwd": cwd or self.inside,
                       "hook_event_name": "UserPromptSubmit", "prompt": prompt}

        return payload

    def ask(self, tool_use_id, questions, answers, **kw):
        self.hook("pre", self.payload(tool_use_id, questions, **kw))
        self.hook("post", self.payload(tool_use_id, questions, answers=answers, **kw))

    def logs(self, folder=None):
        folder = folder or os.path.join(self.workspace, ".decide", "log")

        if not os.path.isdir(folder):
            return []

        records = []

        for name in sorted(os.listdir(folder)):
            with open(os.path.join(folder, name), encoding="utf-8") as f:
                records += [json.loads(line) for line in f]

        return records

    def reject_in_transcript(self, tool_use_id, clarify):
        text = ("The user wants to clarify these questions." if clarify else "The user doesn't want to proceed with this tool use.")
        line = {"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "content": text, "is_error": True, "tool_use_id": tool_use_id}]}}

        with open(self.transcript, "a", encoding="utf-8") as f:
            f.write(json.dumps(line) + "\n")


class HookTest(unittest.TestCase):
    def setUp(self):
        self.box = Sandbox()

    def tearDown(self):
        self.box.temp.cleanup()

    def answered(self):
        return [r for r in self.box.logs() if r["event"] != "asked"]

    def test_recommended_answer_goes_to_workspace_log(self):
        q = question("색은?", "① 색", ["빨강 (Recommended)", "파랑"])
        self.box.ask("t1", [q], {"색은?": "빨강 (Recommended)"})
        names = os.listdir(os.path.join(self.box.workspace, ".decide", "log"))
        record = self.answered()[0]
        self.assertEqual(len(names), 1)
        self.assertRegex(names[0], r"^\d{4}-\d{2}-\d{2}-s-1\.jsonl$")
        self.assertEqual(record["answer_type"], "rec")
        self.assertEqual(record["ask_no"], 1)
        self.assertEqual(record["recommended"], ["빨강 (Recommended)"])
        self.assertEqual(record["workstyle"], FAKE_HASH)
        self.assertEqual(record["cwd"], os.path.join("tasks", "T-1", "app"))
        self.assertEqual(record["workspace"], "ws")
        self.assertEqual(len(record["q_hash"]), 12)
        self.assertEqual([r["event"] for r in self.box.logs()], ["asked", "answered"])
        self.assertFalse(os.listdir(os.path.join(self.box.state, "pending")) if os.path.isdir(os.path.join(self.box.state, "pending")) else [])

    def test_repos_txt_marks_workspace_after_clone(self):
        os.rmdir(os.path.join(self.box.workspace, ".bares"))
        open(os.path.join(self.box.workspace, "repos.txt"), "w").close()
        self.box.ask("t1", [question("q", "② 범위", ["가 (추천)", "나"])], {"q": "나"})
        self.assertEqual(self.answered()[0]["answer_type"], "other_option")

    def test_outside_workspace_goes_to_state_dir(self):
        self.box.ask("t1", [question("q", "범위", ["가 (Recommended)"])], {"q": "가 (Recommended)"}, cwd=self.box.outside)
        records = self.box.logs(os.path.join(self.box.state, "log"))
        self.assertEqual(self.box.logs(), [])
        self.assertEqual(records[-1]["ask_no"], None)
        self.assertEqual(records[-1]["cwd"], self.box.outside)

    def test_own_text_multi_select_and_mixed(self):
        questions = [
            question("글?", "② 글", ["가 (Recommended)", "나"]),
            question("여럿?", "① 여럿", ["치즈, 큰 것 (Recommended)", "햄", "올리브"], multi=True),
            question("섞음?", "① 섞음", ["치즈 (Recommended)", "햄"], multi=True),
            question("같음?", "① 같음", ["치즈 (Recommended)", "햄 (Recommended)", "올리브"], multi=True),
        ]
        answers = {"글?": "다른 방법으로 해 주세요", "여럿?": "치즈, 큰 것 (Recommended), 올리브",
                   "섞음?": "햄, 직접 쓴 것", "같음?": "햄 (Recommended), 치즈 (Recommended)"}
        self.box.ask("t1", questions, answers)
        records = {r["question"]: r for r in self.answered()}
        self.assertEqual(records["글?"]["answer_type"], "own_text")
        self.assertEqual(records["여럿?"]["answer_labels"], ["치즈, 큰 것 (Recommended)", "올리브"])
        self.assertEqual(records["여럿?"]["answer_type"], "partial_rec")
        self.assertEqual(records["섞음?"]["answer_type"], "mixed")
        self.assertEqual(records["같음?"]["answer_type"], "rec")
        self.assertEqual([r["q_index"] for r in self.answered()], [0, 1, 2, 3])

    def test_escape_records_decline_without_text(self):
        q = question("요일?", "② 요일", ["월 (Recommended)", "금"])
        self.box.hook("pre", self.box.payload("t1", [q]))
        self.box.reject_in_transcript("t1", clarify=False)
        self.box.hook("prompt", self.box.payload("t1", [q], prompt="그냥 다른 일 하자. 비밀 값 붙여 넣음"))
        record = self.answered()[0]
        self.assertEqual(record["answer_type"], "declined")
        self.assertIsNone(record["answer"])

    def test_chat_about_this_records_following_text(self):
        q = question("동물?", "① 동물", ["고양이 (Recommended)", "개"])
        self.box.hook("pre", self.box.payload("t1", [q]))
        self.box.reject_in_transcript("t1", clarify=True)
        self.box.hook("prompt", self.box.payload("t1", [q], prompt="개가 좋아요" + "가" * 600))
        record = self.answered()[0]
        self.assertEqual(record["answer_type"], "clarify")
        self.assertEqual(len(record["answer"]), 500)
        self.box.hook("prompt", self.box.payload("t1", [q], prompt="다음 말"))
        self.assertEqual(len(self.answered()), 1)

    def test_free_text_is_truncated_and_masked(self):
        q = question("값?", "① 값", ["가 (Recommended)", "나"])
        note_q = question("메모?", "① 메모", ["가 (Recommended)", "나"])
        answer = "이걸로 해: sk-live-" + "ABCDEF1234567890 그리고 password=hunter2 " + "가" * 600
        self.box.hook("pre", self.box.payload("t1", [q, note_q]))
        payload = self.box.payload("t1", [q, note_q], answers={"값?": answer, "메모?": "가 (Recommended)"})
        payload["tool_response"]["annotations"] = {"메모?": {"notes": "ghp_" + "ABCDEFGHIJ1234567890 를 써"}}
        self.box.hook("post", payload)
        records = {r["question"]: r for r in self.answered()}
        self.assertNotIn("sk-live", records["값?"]["answer"])
        self.assertNotIn("hunter2", records["값?"]["answer"])
        self.assertIn("[가림]", records["값?"]["answer"])
        self.assertLessEqual(len(records["값?"]["answer"]), 501)
        self.assertEqual(records["값?"]["answer_type"], "own_text")
        self.assertEqual(records["메모?"]["answer"], "가 (Recommended)")
        self.assertNotIn("ghp_", records["메모?"]["notes"])

    def test_not_recommended_marker_is_not_recommendation(self):
        q = question("q", "② q", ["보류 — 비추천", "진행 (추천)", "멈춤 추천안"])
        self.box.ask("t1", [q], {"q": "진행 (추천)"})
        self.assertEqual(self.answered()[0]["recommended"], ["진행 (추천)"])

    def test_concurrent_pre_keeps_every_pending(self):
        q = question("q", "① q", ["가 (Recommended)"])
        env = self.box.env()
        processes = [subprocess.Popen(["bash", HOOK, "pre"], stdin=subprocess.PIPE, env=env, text=True) for _ in range(8)]

        for index, process in enumerate(processes):
            process.communicate(json.dumps(self.box.payload(f"t{index}", [q])))

        self.box.hook("prompt", self.box.payload("x", [q], prompt="다음"))
        declined = [r for r in self.box.logs() if r["event"] == "declined"]
        self.assertEqual(sorted(r["tool_use_id"] for r in declined), sorted(f"t{i}" for i in range(8)))
        self.assertFalse(os.path.exists(os.path.join(self.box.state, "pending", "s-1")))

    def test_other_session_pending_is_left_alone(self):
        q = question("q", "① q", ["가 (Recommended)"])
        self.box.hook("pre", self.box.payload("t1", [q], session="s-1"))
        self.box.hook("prompt", self.box.payload("t1", [q], session="s-2", prompt="다른 세션"))
        self.assertEqual(self.answered(), [])

    def test_never_blocks(self):
        broken = subprocess.run(["bash", HOOK, "post"], input="{not json", capture_output=True, text=True, env=self.box.env())
        no_python = subprocess.run(["/bin/bash", HOOK, "pre"], input="{}", capture_output=True, text=True,
                                   env=self.box.env(PATH="/nonexistent"))
        other_tool = self.box.hook("pre", dict(self.box.payload("t1", [question("q", "h", ["a"])]), tool_name="Bash"))

        for result in (broken, no_python, other_tool):
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")

        self.assertEqual(self.box.logs(), [])

    def test_unwritable_workspace_does_not_block(self):
        os.makedirs(os.path.join(self.box.workspace, ".decide"))
        os.chmod(os.path.join(self.box.workspace, ".decide"), 0o500)

        try:
            result = self.box.hook("pre", self.box.payload("t1", [question("q", "h", ["a"])]))
        finally:
            os.chmod(os.path.join(self.box.workspace, ".decide"), 0o700)

        self.assertEqual(result.returncode, 0)

    def test_prompt_without_pending_is_fast(self):
        started = time.time()

        for _ in range(5):
            self.box.hook("prompt", self.box.payload("t1", [], prompt="안녕"))

        self.assertLess((time.time() - started) / 5, 0.5)


def synthetic_log(path, rows, session="s"):
    os.makedirs(os.path.dirname(path), exist_ok=True)

    with open(path, "w", encoding="utf-8") as f:
        for index, row in enumerate(rows):
            record = {"v": 1, "event": "answered", "ts": row.get("ts", "2026-01-07T10:00:00+09:00"), "session_id": session,
                      "tool_use_id": f"t{index}", "q_index": 0, "q_hash": f"h{index:011d}", "header": row["header"],
                      "ask_no": row.get("ask_no"), "question": row.get("question", "질문"), "multi": False,
                      "options": [{"label": "가 (Recommended)", "description": ""}, {"label": "나", "description": ""}],
                      "recommended": ["가 (Recommended)"], "answer_type": row["type"], "workstyle": row.get("ws", "aaa111")}
            record.update(row.get("extra", {}))
            f.write(json.dumps(record, ensure_ascii=False) + "\n")


class ReportTest(unittest.TestCase):
    def setUp(self):
        self.box = Sandbox()
        self.log = os.path.join(self.box.workspace, ".decide", "log", "2026-01-07-s.jsonl")

    def tearDown(self):
        self.box.temp.cleanup()

    def report(self, *args, env=None):
        result = subprocess.run([sys.executable, REPORT, *args], capture_output=True, text=True,
                                env=self.box.env(**(env or {})), cwd=self.box.inside, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)

        return result.stdout

    def test_counts_and_lower_bound(self):
        rows = [{"header": "⑤ 구조", "ask_no": 5, "type": "rec"}] * 59 + [{"header": "범위", "type": "own_text"}]
        synthetic_log(self.log, rows)
        out = self.report("--all")
        self.assertIn("질문 60건", out)
        self.assertIn("목록 밖 2% (1/60)", out)
        self.assertIn("추천 일치 98% (59/60)", out)
        self.assertIn("| ⑤ | 59 | 100% (59/59) | 95.0% |", out)

    def test_reads_cwd_workspace_and_state_dir_by_default(self):
        synthetic_log(self.log, [{"header": "⑤ a", "ask_no": 5, "type": "rec"}])
        synthetic_log(os.path.join(self.box.state, "log", "x.jsonl"), [{"header": "⑥ b", "ask_no": 6, "type": "rec"}], session="s-other")
        self.assertIn("질문 2건 (파일 2개)", self.report("--all"))

    def test_asked_only_is_unresolved_and_latest_event_wins(self):
        q = question("q", "① q", ["가 (Recommended)", "나"])
        self.box.hook("pre", self.box.payload("t1", [q]))
        self.box.ask("t2", [q], {"q": "나"})
        out = self.report("--all", self.box.workspace)
        self.assertIn("질문 2건", out)
        self.assertIn("| 결과 없음 | 1 |", out)
        self.assertIn("| 다른 선택지 | 1 |", out)

    def test_versions_and_weeks(self):
        synthetic_log(self.log, [
            {"header": "범위", "type": "rec", "ws": "old000", "ts": "2026-01-05T10:00:00+09:00"},
            {"header": "⑤ a", "ask_no": 5, "type": "rec", "ws": "new111", "ts": "2026-01-13T10:00:00+09:00"},
        ])
        out = self.report("--all", self.box.workspace)
        self.assertIn("| old000 |", out)
        self.assertIn("| new111 |", out)
        self.assertIn("| 2026-W02 |", out)
        self.assertIn("| 2026-W03 |", out)

    def test_offline_judgement_overrides_header_number(self):
        synthetic_log(self.log, [{"header": "옛 질문", "type": "rec", "extra": {"ask_no_judged": 2}}])
        out = self.report("--all", self.box.workspace)
        self.assertIn("목록 밖 0% (0/1), 번호 없음 100% (1/1)", out)

    def test_gates_shadow_and_false_hits(self):
        synthetic_log(self.log, [
            {"header": "⑤ 순서", "ask_no": 5, "type": "rec", "question": "시험 운영 기간을 어떻게 나눌까요?"},
            {"header": "① 배포", "ask_no": 1, "type": "rec", "question": "운영 배포를 할까요?"},
            {"header": "⑤ 이름", "ask_no": 5, "type": "rec", "question": "폴더 이름은?"},
            {"header": "⑥ 범위", "ask_no": 6, "type": "own_text", "question": "범위를 넓힐까요?"},
        ])
        out = self.report("--all", "--gates", self.box.workspace)
        self.assertIn("| risk-words | 0 | 2 | 0 | 2 |", out)
        self.assertIn("| ask-number | 0 | 1 | 0 | 3 |", out)
        self.assertIn("「자동」 인 것: 50% (2/4) — 그중 사용자가 추천대로 답함 50% (1/2)", out)
        self.assertIn("번호가 ①②⑦ 이 아닌 것 (잘못 걸렸을 수 있음): 50% (1/2)", out)
        self.assertIn("시험 운영 기간", out)

    def test_engine_gate_is_off_unless_enabled_and_asked(self):
        synthetic_log(self.log, [{"header": "⑤ a", "ask_no": 5, "type": "rec"}])
        engine = os.path.join(self.box.root, "fake-engine")

        with open(engine, "w") as f:
            f.write("#!/bin/bash\ncat >/dev/null\necho 1 >>\"$0.calls\"\necho 1\n")

        os.chmod(engine, 0o755)
        profile = os.path.join(self.box.root, "profile.json")

        with open(profile, "w") as f:
            json.dump({"gates": [{"name": "self-consistency", "engine": engine, "n": 3, "m": 3}]}, f)

        without = self.report("--all", "--profile", profile, self.box.workspace)
        with_engine = self.report("--all", "--profile", profile, "--engine", self.box.workspace)
        again = self.report("--all", "--profile", profile, "--engine", self.box.workspace)
        self.assertIn("| self-consistency | 0 | 0 | 0 | 1 |", without)
        self.assertIn("| self-consistency | 1 | 0 | 0 | 0 |", with_engine)
        self.assertIn("| self-consistency | 1 | 0 | 0 | 0 |", again)

        with open(engine + ".calls") as f:
            self.assertEqual(len(f.readlines()), 3)

    def test_default_profile_keeps_engine_off(self):
        synthetic_log(self.log, [{"header": "⑤ a", "ask_no": 5, "type": "rec"}])
        out = self.report("--all", "--gates", "--engine", self.box.workspace)
        self.assertIn("| self-consistency | 0 | 0 | 0 | 1 |", out)

    def test_empty(self):
        self.assertIn("기록 없음", self.report("--all", self.box.outside))


if __name__ == "__main__":
    unittest.main(verbosity=1)
