#!/usr/bin/env python3
"""맡기기 알림 훅 시험 — 합성 훅 입력만 쓴다. 격리한 임시 폴더 안에서 돌린다.

  python3 tests/test_delegate_reminder.py

훅 입출력 형식은 공식 문서 (hooks — PostToolBatch) 를 따른다: 공통 필드 (session_id · prompt_id · hook_event_name,
서브에이전트 · 팀원이면 agent_id), tool_calls 의 tool_name · tool_input, 출력은 hookSpecificOutput 의 additionalContext.
"""

import concurrent.futures
import json
import os
import subprocess
import tempfile
import time
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOOK = os.path.join(PLUGIN_ROOT, "hooks", "delegate-reminder.sh")
LIMIT = 15
# 평소 50ms 안팎. 바쁜 CI 러너에서 흔들리지 않게 넉넉히 잡는다
MAX_MEDIAN_SECONDS = 0.5


def bash(command):
    return {"tool_name": "Bash", "tool_input": {"command": command}, "tool_use_id": "t", "tool_response": "출력"}


def tool(name, **tool_input):
    return {"tool_name": name, "tool_input": tool_input, "tool_use_id": "t", "tool_response": "출력"}


READ = tool("Read", file_path="/none/a.py")


class DelegateReminderTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.states = os.path.join(self.root, "state", "claude", "delegate-reminder")

    def tearDown(self):
        self.tmp.cleanup()

    def run_raw(self, text, extra_env=None):
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "XDG_STATE_HOME": os.path.join(self.root, "state")}
        env.update(extra_env or {})
        result = subprocess.run(["bash", HOOK], input=text, capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, "")
        return result.stdout

    def batch(self, *calls, session="s-1", prompt="p-1", extra_env=None, **extra):
        payload = {"session_id": session, "prompt_id": prompt, "cwd": self.root, "hook_event_name": "PostToolBatch",
                   "tool_calls": list(calls), **extra}
        stdout = self.run_raw(json.dumps(payload, ensure_ascii=False), extra_env)
        if not stdout:
            return ""
        output = json.loads(stdout)["hookSpecificOutput"]
        self.assertEqual(output["hookEventName"], "PostToolBatch")
        self.assertNotIn("\n", output["additionalContext"])
        return output["additionalContext"]

    def test_notifies_at_limit_once_per_prompt(self):
        for _ in range(LIMIT - 1):
            self.assertEqual(self.batch(READ), "")
        self.assertIn("[맡기기 알림]", self.batch(READ))
        self.assertEqual(self.batch(*[READ] * LIMIT), "")

    def test_parallel_calls_count_each(self):
        self.assertEqual(self.batch(*[READ] * (LIMIT - 1)), "")
        self.assertIn("[맡기기 알림]", self.batch(READ, READ))

    def test_delegating_restarts_count(self):
        for delegating in (tool("Agent", prompt="조사"), tool("SendMessage", to="a"), bash("bash /x/scripts/spawn.sh brief.md")):
            session = f"s-{delegating['tool_name']}"
            self.batch(*[READ] * (LIMIT - 1), session=session)
            self.assertEqual(self.batch(delegating, READ, session=session), "")
            self.assertEqual(self.batch(*[READ] * (LIMIT - 2), session=session), "")
            self.assertIn("[맡기기 알림]", self.batch(READ, session=session))

    def test_reached_before_delegating_in_same_batch_is_reported(self):
        self.assertIn("[맡기기 알림]", self.batch(*[READ] * LIMIT, tool("Agent", prompt="조사")))

    def test_delegating_does_not_allow_second_notice(self):
        self.batch(*[READ] * LIMIT)
        self.batch(tool("Agent", prompt="조사"))
        self.assertEqual(self.batch(*[READ] * LIMIT), "")

    def test_new_prompt_restarts_count_and_notice(self):
        self.batch(*[READ] * (LIMIT - 1))
        self.assertEqual(self.batch(READ, prompt="p-2"), "")
        self.assertIn("[맡기기 알림]", self.batch(*[READ] * (LIMIT - 1), prompt="p-2"))
        self.assertIn("[맡기기 알림]", self.batch(*[READ] * LIMIT, prompt="p-3"))

    def test_support_and_finishing_calls_are_not_counted(self):
        skipped = [tool("ToolSearch", query="a"), tool("AskUserQuestion"), bash("git -C /r commit -m a"), bash("cd /r && git push"),
                   bash("gh pr merge 1"), bash("argocd app sync a")]
        self.assertEqual(self.batch(*skipped * 5), "")
        self.assertEqual(self.batch(*[READ] * (LIMIT - 1)), "")
        self.assertIn("[맡기기 알림]", self.batch(bash("git log --oneline")))

    def test_subagent_calls_are_ignored(self):
        self.batch(*[READ] * (LIMIT - 1))
        self.assertEqual(self.batch(*[READ] * LIMIT, agent_id="agent-1", agent_type="Explore"), "")
        self.assertIn("[맡기기 알림]", self.batch(READ))

    def test_sessions_do_not_mix(self):
        def run(session):
            return [bool(self.batch(READ, session=session)) for _ in range(LIMIT)]

        with concurrent.futures.ThreadPoolExecutor() as pool:
            results = list(pool.map(run, [f"s-{index}" for index in range(6)]))
        self.assertEqual(results, [[False] * (LIMIT - 1) + [True]] * 6)

    def test_off_and_child_session(self):
        calls = [READ] * LIMIT
        self.assertEqual(self.batch(*calls, extra_env={"CLAUDE_DELEGATE_REMINDER": "off"}), "")
        self.assertEqual(self.batch(*calls, extra_env={"CHILD_SESSION_DEPTH": "1"}), "")
        self.assertFalse(os.path.exists(self.states))
        self.assertIn("[맡기기 알림]", self.batch(*calls, extra_env={"CHILD_SESSION_DEPTH": "0"}))

    def test_bad_input_passes_silently(self):
        for text in ("", "{", "[]", "{}", json.dumps({"session_id": "s-1", "tool_calls": [READ] * LIMIT})):
            self.assertEqual(self.run_raw(text), "")
        self.assertEqual(self.batch(*[READ] * LIMIT, session="../escape"), "")
        self.assertFalse(os.path.exists(self.states))

    def test_broken_state_starts_over(self):
        self.batch(READ)
        with open(os.path.join(self.states, "s-1"), "w", encoding="utf-8") as handle:
            handle.write("{깨짐")
        self.assertEqual(self.batch(*[READ] * (LIMIT - 1)), "")
        self.assertIn("[맡기기 알림]", self.batch(READ))

    def test_unwritable_state_passes_silently(self):
        os.makedirs(os.path.dirname(self.states))
        with open(self.states, "w", encoding="utf-8") as handle:
            handle.write("폴더 자리에 파일")
        self.assertEqual(self.batch(*[READ] * LIMIT), "")

    def test_state_is_private_and_old_ones_are_removed(self):
        self.batch(READ, session="old")
        old = os.path.join(self.states, "old")
        eight_days_ago = time.time() - 8 * 24 * 3600
        os.utime(old, (eight_days_ago, eight_days_ago))
        self.batch(READ)
        self.assertEqual(os.listdir(self.states), ["s-1"])
        self.assertEqual(os.stat(self.states).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(os.path.join(self.states, "s-1")).st_mode & 0o777, 0o600)

    def test_is_fast(self):
        elapsed = []
        large = {**READ, "tool_response": "긴 출력 " * 50000}
        for index in range(11):
            began = time.perf_counter()
            self.batch(large, prompt=f"p-{index}")
            elapsed.append(time.perf_counter() - began)
        median = sorted(elapsed)[5]
        self.assertLess(median, MAX_MEDIAN_SECONDS)
        print(f"가운데값 {median * 1000:.0f}ms")


if __name__ == "__main__":
    unittest.main(verbosity=1)
