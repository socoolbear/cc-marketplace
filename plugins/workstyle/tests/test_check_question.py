#!/usr/bin/env python3
"""결정 질문 검사 시험 — 근거 없는 ⑤ · ⑥ 질문을 한 번만 돌려보내는지. 합성 데이터만 쓰고 격리한 임시 폴더 안에서 돌린다.

  python3 tests/test_check_question.py
"""

import json
import os
import subprocess
import sys
import time
import unittest

from test_decide import HOOK, REPORT, Sandbox, question

EVIDENCE = "저장 위치를 어디로 할까요?\n찾은 곳: 상위 이슈 · 지난 태스크 기록\n추정한 의도: 한곳에서 찾기\n못 정한 이유: 선례 둘이 서로 다름"
LABELS = ["가 (Recommended)", "나"]


class CheckTest(unittest.TestCase):
    def setUp(self):
        self.box = Sandbox()
        self.mark = os.path.join(self.box.state, "returned", "s-1")

    def tearDown(self):
        self.box.temp.cleanup()

    def pre(self, *questions, tool_use_id="t1", **kw):
        """거절 이유. 통과면 None"""
        result = self.box.hook("pre", self.box.payload(tool_use_id, list(questions), **kw))
        self.assertEqual(result.returncode, 0)

        if not result.stdout:
            return None

        output = json.loads(result.stdout)["hookSpecificOutput"]
        self.assertEqual(output["hookEventName"], "PreToolUse")
        self.assertEqual(output["permissionDecision"], "deny")

        return output["permissionDecisionReason"]

    def events(self):
        return [r["event"] for r in self.box.logs()]

    def test_evidence_passes_and_is_recorded(self):
        self.assertIsNone(self.pre(question(EVIDENCE, "⑤ 저장 위치", LABELS)))
        self.assertIsNone(self.pre(question(EVIDENCE, "⑥ 범위", LABELS)))
        self.assertEqual(self.events(), ["asked", "asked"])
        self.assertEqual([r["ask_no"] for r in self.box.logs()], [5, 6])

    def test_decorated_lines_pass(self):
        text = "정할까요?\n- 찾은 곳: 코드\n**추정한 의도**: 통일\n**못 정한 이유:** 선례 없음"
        self.assertIsNone(self.pre(question(text, "⑥ 범위", LABELS)))

    def test_missing_evidence_is_denied_with_guide(self):
        reason = self.pre(question("저장 위치를 어디로 할까요?", "⑤ 저장 위치", LABELS))
        self.assertIn("- ⑤ 저장 위치: 찾은 곳 · 추정한 의도 · 못 정한 이유", reason)

        for part in ("원문 · 상위 이슈", "지난 태스크 기록", "Notion · Slack · Jira", "정한 것: …", "줄만 채우지 마세요"):
            self.assertIn(part, reason)

    def test_empty_value_is_denied(self):
        for text in (EVIDENCE.replace("한곳에서 찾기", "  "), EVIDENCE.replace("추정한 의도: 한곳에서 찾기", "**추정한 의도:** ")):
            with self.subTest(text=text):
                self.assertIn("- ⑥ 범위: 추정한 의도\n", self.pre(question(text, "⑥ 범위", LABELS)))
                os.remove(self.mark)

    def test_name_inside_sentence_is_not_a_line(self):
        text = EVIDENCE.replace("찾은 곳: 상위", "제가 찾은 곳: 상위")
        self.assertIn("- ⑤ 위치: 찾은 곳\n", self.pre(question(text, "⑤ 위치", LABELS)))

    def test_denied_once_then_passes_then_checks_again(self):
        q = question("어디로 할까요?", "⑤ 위치", LABELS)
        self.assertIsNotNone(self.pre(q, tool_use_id="t1"))
        self.assertIsNone(self.pre(q, tool_use_id="t2"))
        self.assertFalse(os.path.exists(self.mark))
        self.assertIsNotNone(self.pre(q, tool_use_id="t3"))
        self.assertEqual(self.events(), ["denied", "asked", "denied"])

    def test_next_question_uses_up_the_pass_whatever_it_is(self):
        q = question("어디로 할까요?", "⑤ 위치", LABELS)
        self.assertIsNotNone(self.pre(q))
        self.assertIsNone(self.pre(question("배포할까요?", "① 배포", LABELS)))
        self.assertIsNotNone(self.pre(q))

    def test_other_session_is_checked_separately(self):
        q = question("어디로 할까요?", "⑤ 위치", LABELS)
        self.assertIsNotNone(self.pre(q, session="s-1"))
        self.assertIsNotNone(self.pre(q, session="s-2"))

    def test_stale_mark_is_ignored(self):
        q = question("어디로 할까요?", "⑤ 위치", LABELS)
        self.assertIsNotNone(self.pre(q))
        old = time.time() - 31 * 60
        os.utime(self.mark, (old, old))
        self.assertIsNotNone(self.pre(q))
        self.assertIsNone(self.pre(q))

    def test_one_short_question_among_many_is_denied(self):
        reason = self.pre(question(EVIDENCE, "⑤ 위치", LABELS), question("범위는?", "⑥ 범위", LABELS), question("배포?", "① 배포", LABELS))
        self.assertIn("- ⑥ 범위:", reason)
        self.assertNotIn("- ⑤ 위치:", reason)
        self.assertNotIn("- ① 배포:", reason)

    def test_other_headers_are_not_checked(self):
        for header in ("① 배포", "② 삭제", "③ 글", "④ 로그인", "⑦ 한도", "범위", ""):
            with self.subTest(header=header):
                self.assertIsNone(self.pre(question("할까요?", header, LABELS)))

    def test_broken_input_passes(self):
        broken_payloads = ["{not json", "[]", "{}", json.dumps(self.box.payload("t1", ["글"])),
                           json.dumps(self.box.payload("t1", [{"header": 5, "question": "q"}])),
                           json.dumps(self.box.payload("t1", [{"header": "⑤ 위치", "question": 1}]))]

        for text in broken_payloads:
            with self.subTest(text=text):
                result = subprocess.run(["bash", HOOK, "pre"], input=text, capture_output=True, text=True, env=self.box.env())
                self.assertEqual((result.returncode, result.stdout), (0, ""))

    def test_unwritable_mark_passes(self):
        open(self.box.state, "w").close()
        self.assertIsNone(self.pre(question("어디로 할까요?", "⑤ 위치", LABELS)))

    def test_unwritable_log_still_denies_only_once(self):
        open(os.path.join(self.box.workspace, ".decide"), "w").close()
        q = question("어디로 할까요?", "⑤ 위치", LABELS)
        self.assertIsNotNone(self.pre(q))
        self.assertIsNone(self.pre(q))

    def test_denied_leaves_no_asked_pending_or_declined(self):
        q = question("어디로 할까요?", "⑤ 위치", LABELS)
        self.assertIsNotNone(self.pre(q))
        self.assertFalse(os.path.exists(os.path.join(self.box.state, "pending")))
        self.box.hook("prompt", self.box.payload("t1", [q], prompt="다음 말"))
        self.assertEqual(self.events(), ["denied"])
        self.assertEqual(self.box.logs()[0]["shortages"],
                         [{"q_index": 0, "header": "⑤ 위치", "missing": ["찾은 곳", "추정한 의도", "못 정한 이유"]}])

    def test_report_does_not_count_denied(self):
        self.assertIsNotNone(self.pre(question("어디로 할까요?", "⑤ 위치", LABELS)))
        self.box.ask("t2", [question(EVIDENCE, "⑤ 위치", LABELS)], {EVIDENCE: "가 (Recommended)"})
        result = subprocess.run([sys.executable, REPORT, "--all", "--gates", self.box.workspace], capture_output=True, text=True,
                                env=self.box.env(), timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("질문 1건", result.stdout)
        self.assertIn("추천 일치 100% (1/1)", result.stdout)
        self.assertNotIn("결과 없음", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=1)
