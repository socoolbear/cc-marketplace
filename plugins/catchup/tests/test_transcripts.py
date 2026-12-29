"""catchup 의 extract_transcript.py · list_sessions.py 가 세션 기록에서 무엇을 남기고 빼는지 지킨다.

지어낸 기록이라 스크립트의 회귀를 잡는다. Claude Code 가 기록 형식을 바꾼 것은 잡지 못한다.
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent / "skills" / "catchup" / "scripts"
CWD = "/work/sample_app.v2 test"
SLUG = "-work-sample-app-v2-test"
TIMESTAMP = "2026-01-02T03:04:05.678Z"
BASE_MTIME = 1_700_000_000


def make_record(record_type, content, **extra):
    record = {
        "type": record_type,
        "message": {"role": record_type, "content": content},
        "timestamp": TIMESTAMP,
        "gitBranch": "main",
        "isSidechain": False,
        "sessionId": "session",
        "uuid": "uuid",
    }
    record.update(extra)

    return record


def user_record(content, **extra):
    return make_record("user", content, **extra)


def assistant_record(*blocks, **extra):
    return make_record("assistant", list(blocks), **extra)


def text_block(text):
    return {"type": "text", "text": text}


def tool_block(name, tool_input=None):
    block = {"type": "tool_use", "id": "tool", "name": name}

    if tool_input is not None:
        block["input"] = tool_input

    return block


def tool_result(text):
    return [{"type": "tool_result", "tool_use_id": "tool", "content": text}]


UNTIMED_RECORDS = [
    {"type": "last-prompt", "lastPrompt": "지어낸 마지막 말", "sessionId": "session"},
    {"type": "permission-mode", "permissionMode": "default", "sessionId": "session"},
    {"type": "file-history-snapshot", "snapshot": {}},
]


def write_jsonl(path, records):
    lines = [record if isinstance(record, str) else json.dumps(record, ensure_ascii=False) for record in records]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


class ScriptTestCase(unittest.TestCase):
    def setUp(self):
        temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(temp_dir.cleanup)
        self.home = Path(temp_dir.name)

    def run_script(self, name, *args, socket=None):
        env = dict(os.environ, HOME=str(self.home))
        env.pop("CLAUDE_CODE_MESSAGING_SOCKET", None)

        if socket:
            env["CLAUDE_CODE_MESSAGING_SOCKET"] = socket

        return subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / name), *args],
            env=env,
            cwd=str(self.home),
            capture_output=True,
            encoding="utf-8",
            timeout=30,
        )


class ExtractTranscriptTest(ScriptTestCase):
    def extract(self, records):
        transcript = self.home / "transcript.jsonl"

        write_jsonl(transcript, records)

        result = self.run_script("extract_transcript.py", str(transcript))
        self.assertEqual(result.returncode, 0, result.stderr)

        return result.stdout

    def test_keeps_string_and_block_content(self):
        output = self.extract([
            user_record("  문자열 질문  "),
            assistant_record(text_block("블록 답")),
            user_record([text_block("블록 질문"), text_block("  "), text_block("둘째 블록")]),
        ])

        self.assertEqual(
            output,
            "## USER (2026-01-02 03:04)\n문자열 질문\n"
            "\n## ASSISTANT (2026-01-02 03:04)\n블록 답\n"
            "\n## USER (2026-01-02 03:04)\n블록 질문\n둘째 블록\n",
        )

    def test_drops_thinking_and_tool_result(self):
        output = self.extract([
            user_record("질문"),
            assistant_record({"type": "thinking", "thinking": "속생각"}),
            user_record(tool_result("도구 결과")),
        ])

        self.assertEqual(output, "## USER (2026-01-02 03:04)\n질문\n")

    def test_summarizes_tool_use_in_one_line(self):
        output = self.extract([
            assistant_record(tool_block("Bash", {"command": "echo one\necho two"})),
            assistant_record(tool_block("Read", {"file_path": "a" * 200})),
            assistant_record(tool_block("Idle", {})),
            assistant_record(tool_block("Ping")),
        ])

        self.assertEqual(
            output.splitlines()[1:],
            ["- [도구] Bash: echo one echo two", "- [도구] Read: " + "a" * 160, "- [도구] Idle", "- [도구] Ping"],
        )

    def test_drops_sidechain_and_meta(self):
        output = self.extract([
            user_record("본 질문"),
            user_record("곁가지 질문", isSidechain=True),
            assistant_record(text_block("곁가지 답"), isSidechain=True),
            user_record("메타 안내", isMeta=True),
        ])

        self.assertEqual(output, "## USER (2026-01-02 03:04)\n본 질문\n")

    def test_marks_previous_summary(self):
        output = self.extract([{"type": "summary", "summary": "지난 작업 요약"}, user_record("질문")])

        self.assertEqual(output, "## [이전 요약] 지난 작업 요약\n\n## USER (2026-01-02 03:04)\n질문\n")

    def test_keeps_only_slash_command_name(self):
        output = self.extract([
            user_record("<command-name>/sample</command-name>\n<command-args>지어낸 인자</command-args>"),
        ])

        self.assertEqual(output, "## USER (2026-01-02 03:04)\n(슬래시 명령 실행: /sample)\n")

    def test_shortens_slash_command_in_any_tag_order(self):
        name = "<command-name>/sample</command-name>"
        message = "<command-message>sample</command-message>"
        args = "<command-args>지어낸 인자\n둘째 줄 </command-args> 글자</command-args>"
        kept = "(슬래시 명령 실행: /sample)\n지어낸 인자\n둘째 줄 </command-args> 글자"

        for tags, expected in [
            ([message, name], "(슬래시 명령 실행: /sample)"),
            ([message, name, "<command-args></command-args>"], "(슬래시 명령 실행: /sample)"),
            ([name, message, "<command-args></command-args>"], "(슬래시 명령 실행: /sample)"),
            ([message, name, args], kept),
            ([args, message, name], kept),
        ]:
            with self.subTest(tags=tags):
                output = self.extract([user_record("\n".join(tags))])

                self.assertEqual(output, f"## USER (2026-01-02 03:04)\n{expected}\n")

    def test_keeps_message_that_only_mentions_command_tags(self):
        for text in [
            "<command-name> 태그가 왜 남나요?",
            "<command-name>/sample</command-name> 이 줄이 그대로 보여요",
            "이렇게 나와요\n<command-message>sample</command-message>\n<command-name>/sample</command-name>",
            "<command-message>sample</command-message> 만 있어요",
            "<command-message>sample</command-message>",
        ]:
            with self.subTest(text=text):
                output = self.extract([user_record(text)])

                self.assertEqual(output, f"## USER (2026-01-02 03:04)\n{text}\n")

    def test_drops_local_command_and_interrupt(self):
        output = self.extract([
            user_record("<local-command-stdout>출력</local-command-stdout>"),
            user_record([text_block("[Request interrupted by user]")]),
            user_record("질문"),
        ])

        self.assertEqual(output, "## USER (2026-01-02 03:04)\n질문\n")

    def test_writes_header_once_for_same_role(self):
        output = self.extract([
            assistant_record(text_block("첫 답")),
            user_record(tool_result("도구 결과")),
            assistant_record(text_block("이어진 답")),
        ])

        self.assertEqual(output, "## ASSISTANT (2026-01-02 03:04)\n첫 답\n이어진 답\n")

    def test_skips_broken_lines_and_unknown_types(self):
        output = self.extract([
            "{깨진 줄",
            *UNTIMED_RECORDS,
            {"type": "agent-name", "agentName": "지어낸-이름", "sessionId": "session"},
            user_record("질문"),
        ])

        self.assertEqual(output, "## USER (2026-01-02 03:04)\n질문\n")

    def test_writes_out_file_and_stats(self):
        transcript = self.home / "transcript.jsonl"
        out = self.home / "out.md"

        write_jsonl(transcript, [
            {"type": "summary", "summary": "요약"},
            user_record("질문"),
            assistant_record(text_block("답")),
            assistant_record(tool_block("Ping")),
        ])

        result = self.run_script("extract_transcript.py", str(transcript), "--out", str(out))
        self.assertEqual(result.returncode, 0, result.stderr)

        written = out.read_text(encoding="utf-8")

        self.assertEqual(result.stdout, "")
        self.assertIn("## ASSISTANT (2026-01-02 03:04)\n답\n- [도구] Ping\n", written)
        self.assertEqual(result.stderr, f"user 1개, assistant 2개, 이전 요약 1개, 총 {len(written):,} 자\n")


class ListSessionsTest(ScriptTestCase):
    def setUp(self):
        super().setUp()
        self.project_dir = self.home / ".claude" / "projects" / SLUG

    def write_session(self, session_id, records, age=0):
        self.project_dir.mkdir(parents=True, exist_ok=True)
        path = self.project_dir / f"{session_id}.jsonl"
        write_jsonl(path, records)
        os.utime(path, (BASE_MTIME - age, BASE_MTIME - age))

    def write_current_session(self, pid, session_id):
        sessions_dir = self.home / ".claude" / "sessions"

        sessions_dir.mkdir(parents=True, exist_ok=True)
        (sessions_dir / f"{pid}.json").write_text(json.dumps({"sessionId": session_id}), encoding="utf-8")

    def list_sessions(self, *args, socket=None):
        result = self.run_script("list_sessions.py", "--cwd", CWD, *args, socket=socket)
        self.assertEqual(result.returncode, 0, result.stderr)

        return [json.loads(line) for line in result.stdout.splitlines()]

    def list_ids(self, *args, socket=None):
        return [session["id"] for session in self.list_sessions(*args, socket=socket)]

    def test_sorts_by_modified_time(self):
        self.write_session("b-oldest", [user_record("질문")], age=200)
        self.write_session("c-newest", [user_record("질문")], age=0)
        self.write_session("a-middle", [user_record("질문")], age=100)

        self.assertEqual(self.list_ids(), ["c-newest", "a-middle", "b-oldest"])

    def test_takes_last_name_branch_and_time(self):
        self.write_session("one", [
            {"type": "agent-name", "agentName": "처음-이름", "sessionId": "one"},
            user_record("질문", gitBranch="main", timestamp="2026-01-02T03:04:05.678Z"),
            {"type": "agent-name", "agentName": "마지막-이름", "sessionId": "one"},
            assistant_record(text_block("답"), gitBranch="feature/sample", timestamp="2026-01-03T00:00:00.000Z"),
            *UNTIMED_RECORDS,
        ])

        session = self.list_sessions()[0]

        self.assertEqual(session["name"], "마지막-이름")
        self.assertEqual(session["branch"], "feature/sample")
        self.assertEqual(session["last_active"], "2026-01-03T00:00:00.000Z")

    def test_counts_only_real_user_messages(self):
        self.write_session("one", [
            "{깨진 줄",
            user_record("첫 질문"),
            user_record("메타 안내", isMeta=True),
            user_record("<command-name>/sample</command-name>"),
            user_record("<local-command-stdout>출력</local-command-stdout>"),
            user_record([text_block("[Request interrupted by user]")]),
            user_record(tool_result("도구 결과")),
            user_record([text_block("마지막 질문")]),
            assistant_record(text_block("답")),
        ])

        session = self.list_sessions()[0]

        self.assertIsNone(session["name"])
        self.assertEqual(session["user_msgs"], 2)
        self.assertEqual(session["assistant_msgs"], 1)
        self.assertEqual(session["first_prompt"], "첫 질문")
        self.assertEqual(session["last_prompt"], "마지막 질문")

    def test_truncates_prompts(self):
        self.write_session("one", [user_record("가" * 200), user_record("나" * 200)])

        session = self.list_sessions()[0]

        self.assertEqual(session["first_prompt"], "가" * 150)
        self.assertEqual(session["last_prompt"], "나" * 150)

    def test_ignores_sidechain(self):
        later = {"isSidechain": True, "gitBranch": "side", "timestamp": "2026-02-01T00:00:00.000Z"}
        self.write_session("one", [
            user_record("본 질문"),
            user_record("곁가지 질문", **later),
            assistant_record(text_block("곁가지 답"), **later),
        ])

        session = self.list_sessions()[0]

        self.assertEqual((session["user_msgs"], session["assistant_msgs"]), (1, 0))
        self.assertEqual(session["last_prompt"], "본 질문")
        self.assertEqual(session["branch"], "main")
        self.assertEqual(session["last_active"], TIMESTAMP)

    def test_skips_sessions_without_conversation_before_limit(self):
        self.write_session("empty", [user_record("<command-name>/exit</command-name>"), *UNTIMED_RECORDS])
        self.write_session("sidechain-only", [user_record("곁가지", isSidechain=True)], age=10)
        self.write_session("talk-new", [user_record("질문")], age=20)
        self.write_session("talk-old", [assistant_record(text_block("답"))], age=30)

        self.assertEqual(self.list_ids(), ["talk-new", "talk-old"])
        self.assertEqual(self.list_ids("--limit", "1"), ["talk-new"])

    def test_excludes_current_session(self):
        self.write_session("current", [user_record("질문")])
        self.write_session("previous", [user_record("질문")], age=10)
        self.write_current_session(4242, "current")
        socket = str(self.home / "socket" / "4242.sock")

        self.assertEqual(self.list_ids(socket=socket), ["previous"])
        self.assertEqual(self.list_ids("--include-current", socket=socket), ["current", "previous"])
        self.assertEqual(self.list_ids(), ["current", "previous"])

    def test_exits_two_without_candidates(self):
        self.write_session("empty", UNTIMED_RECORDS)

        result = self.run_script("list_sessions.py", "--cwd", CWD)

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertIn("이전 세션이 없습니다", result.stderr)

    def test_exits_one_without_project_dir(self):
        result = self.run_script("list_sessions.py", "--cwd", CWD)

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(str(self.project_dir), result.stderr)


if __name__ == "__main__":
    unittest.main()
