#!/usr/bin/env python3
"""Fable 쉼 자동 켜기 훅 시험 — 합성 대화 기록 · 훅 입력만 쓴다. 격리한 임시 폴더 안에서 돌린다.

  python3 tests/test_fable_pause.py

훅 입력 형식은 공식 문서 (hooks — StopFailure) 를 따른다: 공통 필드 (session_id · transcript_path · cwd ·
hook_event_name) 와 error (rate_limit · billing_error · server_error …), error_details, last_assistant_message.
"""

import json
import os
import subprocess
import tempfile
import time
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOOK = os.path.join(PLUGIN_ROOT, "hooks", "fable-pause-on-limit.sh")


def assistant(model):
    return {"type": "assistant", "message": {"model": model, "content": [{"type": "text", "text": "합성 답"}]}}


class FablePauseHookTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.pause = os.path.join(self.root, "state", "fable-paused-until")
        self.transcript = os.path.join(self.root, "session.jsonl")

    def tearDown(self):
        self.tmp.cleanup()

    def write_transcript(self, *entries):
        with open(self.transcript, "w", encoding="utf-8") as handle:
            for entry in entries:
                handle.write(json.dumps(entry, ensure_ascii=False) + "\n")

    def run_hook(self, error, extra_env=None):
        payload = {"session_id": "s-1", "transcript_path": self.transcript, "cwd": self.root,
                   "hook_event_name": "StopFailure", "error": error, "error_details": "429 Too Many Requests",
                   "last_assistant_message": "API Error: Rate limit reached"}
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "CLAUDE_FABLE_PAUSE_FILE": self.pause,
               "CLAUDE_FABLE_PAUSE_MAX_ANCESTORS": "0"}
        env.update(extra_env or {})
        result = subprocess.run(["bash", HOOK], input=json.dumps(payload), capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        return result

    def until(self):
        with open(self.pause, encoding="utf-8") as handle:
            return handle.read().splitlines()

    def test_fable_rate_limit_turns_on_for_five_hours(self):
        self.write_transcript(assistant("claude-fable-5-2"), assistant("<synthetic>"))
        before = int(time.time())
        self.run_hook("rate_limit")
        lines = self.until()
        self.assertEqual(lines[1], "auto")
        self.assertTrue(before + 5 * 3600 <= int(lines[0]) <= int(time.time()) + 5 * 3600)
        with open(os.path.join(self.root, "state", "fable-pause.log"), encoding="utf-8") as handle:
            self.assertIn("error=rate_limit model=claude-fable-5-2 session=s-1", handle.read())

    def test_billing_error_also_turns_on(self):
        self.write_transcript(assistant("claude-fable-5-2"))
        self.run_hook("billing_error")
        self.assertTrue(os.path.exists(self.pause))

    def test_opus_session_leaves_switch_off(self):
        self.write_transcript(assistant("claude-fable-5-2"), assistant("claude-opus-5-5"))
        self.run_hook("rate_limit")
        self.assertFalse(os.path.exists(self.pause))

    def test_other_error_leaves_switch_off(self):
        self.write_transcript(assistant("claude-fable-5-2"))
        self.run_hook("server_error")
        self.assertFalse(os.path.exists(self.pause))

    def test_does_not_shorten_longer_pause(self):
        self.write_transcript(assistant("claude-fable-5-2"))
        os.makedirs(os.path.dirname(self.pause))
        later = int(time.time()) + 10 * 3600
        with open(self.pause, "w", encoding="utf-8") as handle:
            handle.write(f"{later}\nmanual\n")
        self.run_hook("rate_limit")
        self.assertEqual(int(self.until()[0]), later)

    def test_hours_override(self):
        self.write_transcript(assistant("claude-fable-5-2"))
        self.run_hook("rate_limit", {"CLAUDE_FABLE_PAUSE_AUTO_HOURS": "1"})
        self.assertLessEqual(int(self.until()[0]), int(time.time()) + 3600)

    def test_missing_transcript_and_no_claude_ancestor_is_quiet(self):
        self.run_hook("rate_limit")
        self.assertFalse(os.path.exists(self.pause))

    def test_first_request_failure_reads_model_from_claude_ancestor(self):
        # 답이 하나도 없는 세션 — 이름이 claude 인 조상 (perl 심링크) 의 --model 인자에서 읽는다
        fake = os.path.join(self.root, "bin", "claude")
        os.makedirs(os.path.dirname(fake))
        os.symlink(subprocess.run(["which", "perl"], capture_output=True, text=True).stdout.strip(), fake)
        payload = json.dumps({"session_id": "s-2", "transcript_path": os.path.join(self.root, "none.jsonl"),
                              "hook_event_name": "StopFailure", "error": "rate_limit"})
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "CLAUDE_FABLE_PAUSE_FILE": self.pause}
        result = subprocess.run([fake, "-e", "exit(system(@ARGV) >> 8)", "--", "bash", HOOK, "--model", "fable"],
                                input=payload, capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.until()[1], "auto")

    def test_broken_input_is_quiet(self):
        result = subprocess.run(["bash", HOOK], input="{", capture_output=True, text=True,
                                env={"PATH": os.environ["PATH"], "HOME": self.root, "CLAUDE_FABLE_PAUSE_FILE": self.pause})
        self.assertEqual(result.returncode, 0)
        self.assertFalse(os.path.exists(self.pause))


if __name__ == "__main__":
    unittest.main(verbosity=1)
