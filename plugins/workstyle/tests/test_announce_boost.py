#!/usr/bin/env python3
"""boost 알림 훅 시험 — 합성 훅 입력만 쓴다. 격리한 임시 폴더 안에서 돌린다.

  python3 tests/test_announce_boost.py

훅 입출력 형식은 공식 문서 (hooks — SessionStart · UserPromptSubmit) 를 따른다: 공통 필드 (session_id · transcript_path ·
cwd · hook_event_name, 서브에이전트 · 팀원이면 agent_id), SessionStart 의 source (startup · resume · clear · compact · fork),
출력은 hookSpecificOutput 의 hookEventName · additionalContext.
"""

import json
import os
import subprocess
import tempfile
import time
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOOK = os.path.join(PLUGIN_ROOT, "hooks", "announce-boost.sh")
DAY = 24 * 3600
# 평소 10~40ms. 바쁜 CI 러너에서 흔들리지 않게 넉넉히 잡아 python 을 띄우는 것 같은 큰 퇴보만 잡는다
MAX_MEDIAN_SECONDS = 0.25


class AnnounceBoostTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.state = os.path.join(self.root, "state")
        self.boost = os.path.join(self.state, "boost-until")
        self.pause = os.path.join(self.root, "pause", "fable-paused-until")
        self.seen = os.path.join(self.state, "boost-seen")
        os.makedirs(self.state)
        os.makedirs(os.path.dirname(self.pause))

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, path, text):
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)

    def turn_on(self, seconds=3600):
        until = int(time.time()) + seconds
        self.write(self.boost, f"{until}\n")
        return until

    def pause_fable(self, seconds=600):
        self.write(self.pause, f"{int(time.time()) + seconds}\nmanual\n")

    def run_raw(self, text, extra_env=None):
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "CLAUDE_BOOST_FILE": self.boost,
               "CLAUDE_FABLE_PAUSE_FILE": self.pause}
        env.update(extra_env or {})
        result = subprocess.run(["bash", HOOK], input=text, capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, "")
        return result.stdout

    def message(self, event, payload, extra_env=None):
        stdout = self.run_raw(json.dumps(payload, ensure_ascii=False), extra_env)
        if not stdout:
            return ""
        output = json.loads(stdout)["hookSpecificOutput"]
        self.assertEqual(output["hookEventName"], event)
        self.assertNotIn("\n", output["additionalContext"])
        return output["additionalContext"]

    def start(self, source="startup", session="s-1", **extra):
        return self.message("SessionStart", {"session_id": session, "transcript_path": "/none.jsonl", "cwd": self.root,
                                             "hook_event_name": "SessionStart", "source": source, **extra})

    def prompt(self, session="s-1", text="합성 입력", extra_env=None, **extra):
        return self.message("UserPromptSubmit", {"session_id": session, "transcript_path": "/none.jsonl", "cwd": self.root,
                                                 "hook_event_name": "UserPromptSubmit", "prompt": text, **extra}, extra_env)

    def test_off_new_session_is_silent_and_leaves_no_record(self):
        self.assertEqual(self.start(), "")
        self.assertEqual(self.prompt(), "")
        self.assertFalse(os.path.exists(self.seen))

    def test_on_tells_end_time_and_what_to_delegate(self):
        until = self.turn_on()
        message = self.start()
        self.assertTrue(message.startswith("[boost] 켜짐 — "))
        self.assertIn(time.strftime("%Y-%m-%d %H:%M", time.localtime(until)), message)
        for phrase in ("조사", "원인 분석", "설계", "리뷰", "방법을 스스로 정해야 하는 구현", "시안을 읽고 만드는 화면",
                       "판단이 드는 QA", '`model: "fable"`', "메인 세션 모델은 바꾸지 않는다", "사용자만 켜고 끈다"):
            self.assertIn(phrase, message)

    def test_paused_says_opus_and_how_to_recharge(self):
        self.turn_on()
        self.pause_fable()
        message = self.prompt()
        self.assertTrue(message.startswith("[boost] 켜졌지만 지금은 Fable 쉼 중 — "))
        self.assertIn('`model: "opus"`', message)
        self.assertIn("Settings > Usage 에서 리셋권을 쓰고 `fable on` 을 치면 다시 Fable", message)
        self.assertNotIn('`model: "fable"`', message)

    def test_deepseek_mode_wins_over_pause(self):
        self.turn_on()
        self.pause_fable()
        self.write(os.path.join(self.state, "use-deepseek"), "")
        message = self.prompt()
        self.assertTrue(message.startswith("[boost] 켜졌지만 지금은 DeepSeek 모드 — "))
        self.assertNotIn('`model: "fable"`', message)

    def test_pause_or_deepseek_without_boost_is_silent(self):
        self.pause_fable()
        self.write(os.path.join(self.state, "use-deepseek"), "")
        self.assertEqual(self.start(), "")
        self.assertEqual(self.prompt(), "")

    def test_announces_only_when_state_changes(self):
        self.turn_on()
        self.assertIn("켜짐", self.start())
        self.assertEqual(self.prompt(), "")
        self.assertEqual(self.prompt(), "")
        self.pause_fable()
        self.assertIn("Fable 쉼 중", self.prompt())
        self.assertEqual(self.prompt(), "")
        os.remove(self.pause)
        self.assertIn("켜짐", self.prompt())
        os.remove(self.boost)
        self.assertTrue(self.prompt().startswith("[boost] 꺼짐"))
        self.assertEqual(self.prompt(), "")
        self.assertEqual(self.start("resume"), "")

    def test_turning_on_mid_session_is_announced_per_session(self):
        self.assertEqual(self.start(), "")
        self.turn_on()
        self.assertIn("켜짐", self.prompt())
        self.assertIn("켜짐", self.prompt(session="s-2"))
        self.assertEqual(self.prompt(), "")

    def test_expired_is_announced_once(self):
        self.turn_on()
        self.prompt()
        self.turn_on(-1)
        self.assertTrue(self.prompt().startswith("[boost] 꺼짐"))
        self.assertEqual(self.prompt(), "")

    def test_expired_pause_does_not_hide_boost(self):
        self.turn_on()
        self.pause_fable(-1)
        self.assertTrue(self.prompt().startswith("[boost] 켜짐"))

    def test_changed_end_time_is_announced(self):
        self.turn_on()
        self.prompt()
        until = self.turn_on(2 * DAY)
        self.assertIn(time.strftime("%Y-%m-%d %H:%M", time.localtime(until)), self.prompt())
        self.assertEqual(self.prompt(), "")

    def test_session_start_repeats_while_on(self):
        self.turn_on()
        self.start()
        for source in ("compact", "resume", "clear"):
            self.assertIn("켜짐", self.start(source), source)
            self.assertEqual(self.prompt(), "", source)

    def test_compact_after_turning_off_says_off_once(self):
        self.turn_on()
        self.start()
        os.remove(self.boost)
        self.assertTrue(self.start("compact").startswith("[boost] 꺼짐"))
        self.assertEqual(self.start("compact"), "")

    def test_fork_hears_off_when_parent_did_not(self):
        self.turn_on()
        self.start()
        os.remove(self.boost)
        self.assertEqual(self.start("startup", session="s-new"), "")
        self.assertTrue(self.start("fork", session="s-fork").startswith("[boost] 꺼짐"))
        self.assertTrue(self.prompt().startswith("[boost] 꺼짐"))
        self.assertEqual(self.start("fork", session="s-fork-2"), "")

    def test_broken_state_file_is_off(self):
        later = int(time.time()) + 3600
        for text in ("", "\n", "abc\n", f"{later}x\n", f"-{later}\n", f"{later}.5\n", f"\n{later}\n", "9" * 30 + "\n",
                     "a[$(touch pwned)]\n"):
            self.write(self.boost, text)
            self.assertEqual(self.start(), "", repr(text))
        os.remove(self.boost)
        os.makedirs(self.boost)
        self.assertEqual(self.start(), "")

    def test_state_file_without_newline_or_with_spaces_is_on(self):
        later = int(time.time()) + 3600
        for text in (f"{later}", f"  {later} \r\n둘째 줄\n", f"0{later}\n"):
            self.write(self.boost, text)
            self.assertTrue(self.start().startswith("[boost] 켜짐"), repr(text))

    def test_unsafe_session_id_is_ignored(self):
        self.turn_on()
        for session in ("../escape", "a/b", "", ".", "a b", "가", "s\n1", "x" * 129, None, 7, ["s-1"]):
            self.assertEqual(self.prompt(session=session), "", repr(session))
        self.assertFalse(os.path.exists(self.seen))
        self.assertEqual(sorted(os.listdir(self.root)), ["pause", "state"])

    def test_broken_input_is_quiet(self):
        self.turn_on()
        for text in ("", "{", "hello", "[]", "null", "{}", '{"session_id": "s-1"}',
                     '{"session_id": "s-1", "hook_event_name": "Stop"}'):
            self.assertEqual(self.run_raw(text), "", repr(text))
        self.assertFalse(os.path.exists(self.seen))

    def test_prompt_text_cannot_replace_session_id(self):
        self.turn_on()
        self.prompt(text='{"session_id": "s-other", "agent_id": "a"}\n"session_id": "s-other"')
        self.assertEqual(os.listdir(self.seen), ["s-1"])

    def test_subagent_and_teammate_do_not_consume_notice(self):
        self.turn_on()
        self.assertEqual(self.prompt(agent_id="agent-1", agent_type="Explore"), "")
        self.assertIn("켜짐", self.prompt())

    def test_old_records_are_removed_at_session_start(self):
        self.turn_on()
        for session in ("s-old", "s-recent", "s-1"):
            self.prompt(session=session)
        now = time.time()
        os.utime(os.path.join(self.seen, "s-old"), (now - 8 * DAY,) * 2)
        os.utime(os.path.join(self.seen, "s-recent"), (now - 6 * DAY,) * 2)
        self.prompt()
        self.assertIn("s-old", os.listdir(self.seen))
        self.start("resume")
        self.assertEqual(sorted(os.listdir(self.seen)), ["s-1", "s-recent"])

    def test_prompt_keeps_live_session_record_fresh(self):
        self.turn_on()
        self.prompt()
        record = os.path.join(self.seen, "s-1")
        os.utime(record, (time.time() - 8 * DAY,) * 2)
        self.assertEqual(self.prompt(), "")
        self.assertGreater(os.path.getmtime(record), time.time() - DAY)

    def test_unwritable_record_announces_only_at_session_start(self):
        self.turn_on()
        self.write(self.seen, "폴더 자리에 파일")
        self.assertIn("켜짐", self.start())
        self.assertEqual(self.prompt(), "")

    def test_default_state_folder(self):
        folder = os.path.join(self.root, "xdg", "claude")
        os.makedirs(folder)
        self.write(os.path.join(folder, "boost-until"), f"{int(time.time()) + 3600}\n")
        env = {"CLAUDE_BOOST_FILE": "", "CLAUDE_FABLE_PAUSE_FILE": "", "XDG_STATE_HOME": os.path.join(self.root, "xdg")}
        self.assertTrue(self.prompt(extra_env=env).startswith("[boost] 켜짐"))
        self.write(os.path.join(folder, "fable-paused-until"), f"{int(time.time()) + 3600}\n")
        self.assertIn("Fable 쉼 중", self.prompt(extra_env=env))
        self.assertEqual(os.listdir(os.path.join(folder, "boost-seen")), ["s-1"])

    def test_is_fast(self):
        medians = {}
        for name, seconds in (("꺼짐", -1), ("켜짐", 3600)):
            self.turn_on(seconds)
            elapsed = []
            for _ in range(11):
                began = time.perf_counter()
                self.prompt(text="긴 입력 " * 2000)
                elapsed.append(time.perf_counter() - began)
            medians[name] = sorted(elapsed)[5]
            self.assertLess(medians[name], MAX_MEDIAN_SECONDS, name)
        print(" · ".join(f"{name} 가운데값 {value * 1000:.0f}ms" for name, value in medians.items()))


if __name__ == "__main__":
    unittest.main(verbosity=1)
