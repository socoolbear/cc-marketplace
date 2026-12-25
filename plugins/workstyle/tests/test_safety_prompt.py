#!/usr/bin/env python3
"""안전 확인창 대신 거부 · 알림 훅 시험 — 합성 훅 입력만 쓴다. 격리한 임시 폴더 안에서 돌린다.

  python3 tests/test_safety_prompt.py

훅 입력의 꼴은 Claude Code 2.1.358 에서 잰 것을 따른다: 안전 검사의 창에는 permission_suggestions 가 빈 배열로 있고,
permissions.ask 규칙의 창에는 그 키가 없다. 서브에이전트면 agent_id · agent_type 이 있다.
"""

import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOOK = os.path.join(PLUGIN_ROOT, "hooks", "safety-prompt.sh")
ZSH_COMMAND = 'for line in ${(f)"$(cat list.txt)"}; do echo "$line"; done'
GROUP_COMMAND = 'echo "$( (cat one; cat two) | wc -l )"'
MAX_LOG_BYTES = 512 * 1024


class SafetyPromptTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.realpath(self.tmp.name)
        self.logs = os.path.join(self.root, "logs")
        self.log = os.path.join(self.logs, "prompts.jsonl")
        self.harness = os.path.join(self.root, "harness")
        os.makedirs(os.path.join(self.harness, "sub"))

    def tearDown(self):
        self.tmp.cleanup()

    def run_raw(self, mode, data, **extra_env):
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "CLAUDE_PROMPT_LOG_DIR": self.logs,
               "CLAUDE_HARNESS_HOME": self.harness}
        env.update(extra_env)
        env = {name: value for name, value in env.items() if value is not None}
        result = subprocess.run([shutil.which("bash"), HOOK, mode], input=data, capture_output=True, env=env)

        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, b"")
        self.assertNotIn(b"allow", result.stdout)

        return result.stdout.decode("utf-8")

    def payload(self, command, subagent=True, suggestions=(), **extra):
        payload = {"session_id": "s-1", "cwd": "/work", "hook_event_name": "PermissionRequest",
                   "permission_mode": "bypassPermissions", "tool_name": "Bash", "tool_input": {"command": command}}

        if subagent:
            payload.update(agent_id="a-1", agent_type="general-purpose")

        if suggestions is not None:
            payload["permission_suggestions"] = list(suggestions)

        payload.update(extra)

        return payload

    def request(self, payload, **extra_env):
        """거부 안내 글을 낸다. 통과하면 None."""
        stdout = self.run_raw("request", json.dumps(payload).encode("utf-8"), **extra_env)

        if not stdout:
            return None

        output = json.loads(stdout)["hookSpecificOutput"]
        self.assertEqual(output["hookEventName"], "PermissionRequest")
        self.assertEqual(output["decision"]["behavior"], "deny")

        return output["decision"]["message"]

    def announce(self, cwd=None, source="startup", extra_env=None, **extra):
        payload = {"session_id": "s-2", "cwd": cwd or self.harness, "hook_event_name": "SessionStart", "source": source, **extra}
        stdout = self.run_raw("announce", json.dumps(payload).encode("utf-8"), **(extra_env or {}))

        if not stdout:
            return ""

        output = json.loads(stdout)["hookSpecificOutput"]
        self.assertEqual(output["hookEventName"], "SessionStart")
        self.assertNotIn("\n", output["additionalContext"])

        return output["additionalContext"]

    def records(self):
        if not os.path.exists(self.log):
            return []

        with open(self.log, encoding="utf-8") as handle:
            return [json.loads(line) for line in handle]

    def verdicts(self):
        return [entry["verdict"] for entry in self.records()]

    def test_zsh_flag_is_denied_in_every_mode_and_session(self):
        for subagent in (True, False):
            for mode in ("bypassPermissions", "default", "acceptEdits"):
                message = self.request(self.payload(ZSH_COMMAND, subagent=subagent, permission_mode=mode))
                self.assertIn("while IFS= read -r", message)

        self.assertEqual(self.verdicts(), ["rewrite"] * 6)

    def test_zsh_flag_is_denied_without_record_when_ask_rule(self):
        self.assertIn("while IFS= read -r", self.request(self.payload(ZSH_COMMAND, suggestions=None)))
        self.assertEqual(self.records(), [])

    def test_subagent_safety_prompt_is_denied_with_how_to_fix(self):
        message = self.request(self.payload(GROUP_COMMAND))

        for phrase in ("해석하지 못한 명령", "`$( )` 안의 괄호 묶음", "변수로 된 삭제 대상", "명령을 나눠",
                       "다른 꼴로 돌려 실행하지 말고", "세션에 보고하라"):
            self.assertIn(phrase, message)

        self.assertEqual(self.verdicts(), ["unparsed"])

    def test_other_safety_prompts_pass_and_are_recorded(self):
        passing = [self.payload(GROUP_COMMAND, subagent=False),
                   self.payload(GROUP_COMMAND, permission_mode="default")]

        for payload in passing:
            self.assertIsNone(self.request(payload))

        self.assertEqual(self.verdicts(), ["asked"] * len(passing))

    def test_ordinary_permission_prompt_passes_without_record(self):
        for suggestions in ([{"type": "addRules"}], "none"):
            payload = self.payload(GROUP_COMMAND)
            payload["permission_suggestions"] = None if suggestions == "none" else suggestions
            self.assertIsNone(self.request(payload))

        self.assertEqual(self.records(), [])

    def test_ask_rule_prompt_passes_without_record(self):
        for subagent in (True, False):
            self.assertIsNone(self.request(self.payload("git push", subagent=subagent, suggestions=None)))

        self.assertEqual(self.records(), [])

    def test_ordinary_expansion_is_not_zsh_flag(self):
        self.assertIsNone(self.request(self.payload('echo "${HOME}" $(date) ${#name}', subagent=False)))

    def test_multiline_command_stays_on_one_line(self):
        command = "cd /work\n" + ZSH_COMMAND + "\necho '한글 \"따옴표\"'\n"

        self.assertIsNotNone(self.request(self.payload(command)))
        self.assertIsNotNone(self.request(self.payload("echo one\n" + GROUP_COMMAND)))
        self.assertEqual(self.verdicts(), ["rewrite", "unparsed"])
        self.assertEqual(self.records()[0]["command"], command)

    def test_record_fields_and_command_limit(self):
        self.request(self.payload(GROUP_COMMAND + "x" * 5000))
        entry = self.records()[0]

        self.assertEqual(set(entry), {"at", "verdict", "session_id", "agent_type", "cwd", "command"})
        self.assertEqual((entry["session_id"], entry["agent_type"], entry["cwd"]), ("s-1", "general-purpose", "/work"))
        self.assertEqual(len(entry["command"]), 2000)

    def test_lone_surrogate_is_denied_and_recorded(self):
        self.assertIsNotNone(self.request(self.payload("echo \ud800 " + ZSH_COMMAND)))
        self.assertEqual(self.verdicts(), ["rewrite"])

    def test_broken_input_is_silent(self):
        broken = [b"", b"{", b"[]", b"null", b"\xff\xfe", b'{"tool_name": "Bash"}',
                  b'{"tool_name": "Bash", "tool_input": "${("}', b'{"tool_name": "Bash", "tool_input": {"command": 3}}',
                  json.dumps(self.payload(ZSH_COMMAND, tool_name="Write")).encode("utf-8")]

        for data in broken:
            for mode in ("request", "announce", "unknown"):
                self.assertEqual(self.run_raw(mode, data), "", (mode, data))

        self.assertEqual(self.records(), [])

    def test_missing_python_is_silent(self):
        tools = os.path.join(self.root, "tools")
        os.makedirs(tools)
        os.symlink(shutil.which("dirname"), os.path.join(tools, "dirname"))

        self.assertIsNone(self.request(self.payload(ZSH_COMMAND), PATH=tools))

    def test_denies_even_if_log_folder_is_not_writable(self):
        blocker = os.path.join(self.root, "blocker")

        with open(blocker, "w", encoding="utf-8") as handle:
            handle.write("파일")

        self.assertIsNotNone(self.request(self.payload(ZSH_COMMAND), CLAUDE_PROMPT_LOG_DIR=os.path.join(blocker, "logs")))
        self.assertIsNotNone(self.request(self.payload(GROUP_COMMAND), CLAUDE_PROMPT_LOG_DIR=os.path.join(blocker, "logs")))
        self.assertIsNone(self.request(self.payload(GROUP_COMMAND, subagent=False), CLAUDE_PROMPT_LOG_DIR=os.path.join(blocker, "logs")))

    def test_denies_even_if_log_file_is_a_folder(self):
        os.makedirs(self.log)

        self.assertIsNotNone(self.request(self.payload(GROUP_COMMAND)))

    def test_modes_are_private_even_if_loose_before(self):
        os.makedirs(self.logs, mode=0o755)

        with open(self.log, "w", encoding="utf-8"):
            pass

        os.chmod(self.log, 0o644)
        self.request(self.payload(GROUP_COMMAND))
        self.announce()

        self.assertEqual(stat.S_IMODE(os.stat(self.logs).st_mode), 0o700)
        for name in os.listdir(self.logs):
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.logs, name)).st_mode), 0o600, name)

    def test_default_folder_follows_state_home(self):
        self.request(self.payload(GROUP_COMMAND), CLAUDE_PROMPT_LOG_DIR=None)
        self.request(self.payload(GROUP_COMMAND), CLAUDE_PROMPT_LOG_DIR=None, XDG_STATE_HOME=os.path.join(self.root, "xdg"))

        for state in (os.path.join(self.root, ".local", "state"), os.path.join(self.root, "xdg")):
            self.assertTrue(os.path.isfile(os.path.join(state, "claude", "safety-prompts", "prompts.jsonl")), state)

    def test_log_is_trimmed_from_the_oldest(self):
        os.makedirs(self.logs)

        with open(self.log, "w", encoding="utf-8") as handle:
            for number in range(MAX_LOG_BYTES // 1000 + 10):
                handle.write(json.dumps({"verdict": "asked", "number": number, "command": "x" * 1000}) + "\n")

        self.request(self.payload(GROUP_COMMAND))
        records = self.records()

        self.assertLessEqual(os.path.getsize(self.log), MAX_LOG_BYTES // 2)
        self.assertGreater(records[0]["number"], 0)
        self.assertEqual(records[-1]["verdict"], "unparsed")
        self.assertGreater(len(records), 100)

    def test_parallel_requests_are_all_denied_and_recorded(self):
        env = {"PATH": os.environ["PATH"], "HOME": self.root, "CLAUDE_PROMPT_LOG_DIR": self.logs}
        data = json.dumps(self.payload(GROUP_COMMAND)).encode("utf-8")
        processes = [subprocess.Popen(["bash", HOOK, "request"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
                     for _ in range(8)]

        for process in processes:
            process.stdin.write(data)
            process.stdin.close()

        for process in processes:
            self.assertIn(b'"deny"', process.stdout.read())
            process.stdout.close()
            process.wait()

        self.assertEqual(self.verdicts(), ["unparsed"] * 8)

    def test_announce_tells_count_and_path_once_without_command(self):
        self.request(self.payload(GROUP_COMMAND))
        self.request(self.payload("echo secret-marker", subagent=False))
        self.request(self.payload(ZSH_COMMAND))
        message = self.announce()

        self.assertIn("2건", message)
        self.assertIn(self.log, message)
        self.assertIn("사용자에게 한 줄로 알리고", message)
        self.assertNotIn("secret-marker", message)
        self.assertEqual(self.announce(), "")
        self.assertEqual(self.announce(source="resume"), "")

        self.request(self.payload(GROUP_COMMAND))
        self.assertIn("1건", self.announce())

    def test_announce_ignores_rewrite_only(self):
        self.request(self.payload(ZSH_COMMAND))

        self.assertEqual(self.announce(), "")

    def test_announce_without_records_is_silent(self):
        self.assertEqual(self.announce(), "")
        self.assertFalse(os.path.exists(self.logs))

    def test_announce_only_in_harness_home(self):
        self.request(self.payload(GROUP_COMMAND))
        link = os.path.join(self.root, "link")
        os.symlink(self.harness, link)

        self.assertEqual(self.announce(cwd=os.path.join(self.harness, "sub")), "")
        self.assertEqual(self.announce(cwd=self.root), "")
        self.assertEqual(self.announce(extra_env={"CLAUDE_HARNESS_HOME": None}), "")
        self.assertEqual(self.announce(extra_env={"CLAUDE_HARNESS_HOME": ""}), "")
        self.assertIn("1건", self.announce(cwd=link))

    def test_compact_and_subagent_do_not_use_up_the_notice(self):
        self.request(self.payload(GROUP_COMMAND))

        self.assertEqual(self.announce(source="compact"), "")
        self.assertEqual(self.announce(agent_id="a-1"), "")
        self.assertIn("1건", self.announce())

    def test_announce_after_announced_line_was_trimmed(self):
        self.request(self.payload(GROUP_COMMAND))
        self.announce()
        os.remove(self.log)
        self.request(self.payload(GROUP_COMMAND))

        self.assertIn("1건", self.announce())

    def test_announce_skips_broken_lines(self):
        self.request(self.payload(GROUP_COMMAND))

        with open(self.log, "ab") as handle:
            handle.write(b"{broken\n[]\n\xff\n")

        self.assertIn("1건", self.announce())
        self.assertEqual(self.announce(), "")


if __name__ == "__main__":
    unittest.main()
