#!/usr/bin/env python3
"""요구 대조 스크립트 시험 — 통과하는 기준 목록 · 대조 기록 하나를 두고, 실패 조건마다 한 곳만 망가뜨려 넣는다. 값은 모두 지어낸 것이다.

  python3 tests/test_check_requirements.py
"""

import glob
import hashlib
import os
import subprocess
import sys
import tempfile
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = glob.glob(os.path.join(PLUGIN_ROOT, "skills", "*", "scripts", "check-requirements"))[0]

SOURCE_COLUMNS = ["이름", "종류", "주소나 위치", "사본", "해시", "읽은 때"]
ITEM_COLUMNS = ["#", "판", "상태", "내용", "원문 위치", "출처"]
EXCLUDED_COLUMNS = ["원문 위치", "이유"]
HISTORY_COLUMNS = ["날짜", "#", "판", "이전 → 이후", "이유와 출처"]
RECORD_COLUMNS = ["#", "확인한 판", "대상", "판정", "결과물", "근거", "회차"]
RESULT = "결과물"

COPY = [
    "# 알림 설정",
    "",
    "사용자가 알림을 직접 끄고 켜게 한다.",
    "",
    "- 알림은 종류마다 끄고 켤 수 있다.",
    "- 기본값은 모두 켜짐이다.",
    "- 밤 10시부터 아침 8시까지는 보내지 않는다.",
    "",
    "```",
    '{"quiet": ["22:00", "08:00"]}',
    "```",
    "",
    "마케팅 알림은 다루지 않는다.",
]


def fingerprint(lines):
    body = "\n".join(" ".join(line.split()) for line in lines if line.strip())

    return hashlib.sha256(body.encode("utf-8")).hexdigest()[:12]


def item_print(item):
    """항목의 지문 — 내용 · 상태 · 출처의 해시 앞 4자"""
    body = "\n".join(" ".join(item[column].split()) for column in (3, 2, 5))

    return hashlib.sha256(body.encode("utf-8")).hexdigest()[:4]


def table(columns, rows):
    lines = [f"| {' | '.join(columns)} |", f"|{'---|' * len(columns)}"]

    return "\n".join(lines + [f"| {' | '.join(row)} |" for row in rows])


def checked(number, verdict="일치", made="설정 화면에 있다", evidence="`settings/notice.py:12` · 시험 `test_notice` 통과", version="1", target=RESULT, at="1"):
    return [number, version, target, verdict, made, evidence, at]


class Case:
    """기준 목록 · 사본 · 대조 기록 한 벌. 시험마다 한 곳만 바꿔 쓴다"""

    def __init__(self, folder):
        self.folder = folder
        self.copy = list(COPY)
        self.copy_hash = fingerprint(COPY)
        self.items = [
            ["1", "1", "유효", "알림을 종류마다 끄고 켠다", "prd:L5", "원문"],
            ["2", "1", "유효", "기본값은 모두 켜짐", "prd:L6", "원문"],
            ["3", "1", "유효", "밤 10시부터 아침 8시까지 보내지 않는다", "prd:L7, L9-11", "원문"],
            ["4", "1", "유효", "저장에 실패하면 이유를 알린다", "", "더함 — 실패를 모르면 꺼진 줄 안다"],
        ]
        self.excluded = [["prd:L1-3", "제목과 목적"], ["prd:L13", "하지 않는 것"]]
        self.history = []
        self.rows = [checked(number) for number in ("1", "2", "3", "4")]
        self.marks = [self.source_mark(), self.reverse_mark()]
        self.adds_list_mark = True

    def source_mark(self, at="1", copy_hash=None):
        return f"# 원문 확인 (회차 {at}): prd {copy_hash or self.copy_hash} 01-05 14:00"

    def reverse_mark(self, at="1", extras=0):
        return f"# 거꾸로 본 범위 (회차 {at}): settings/ — 추가 {extras}건"

    def list_mark(self, at="1", numbers=None):
        """그 회차에 대조한 목록의 지문 줄 — 지금 항목의 내용 · 상태 · 출처로 만든다"""
        chosen = [item for item in self.items if (numbers is None or item[0] in numbers) and item[2] != "질문"]

        return f"# 목록 지문 (회차 {at}): " + " ".join(f"{item[0]}@{item[1]}:{item_print(item)}" for item in chosen)

    def mark_round(self, at):
        """그 회차에 원문을 다시 열고 거꾸로 본 흔적을 더한다"""
        self.marks += [self.source_mark(at), self.reverse_mark(at)]

    def record_beside(self, suffix, rows, marks=None):
        """나눠 맡은 세션의 대조 기록 `verification-<접미사>.md`"""
        path = os.path.join(self.folder, "docs", f"verification-{suffix}.md")

        return self.write_record(path, [self.source_mark(), self.reverse_mark()] if marks is None else marks, rows)

    @property
    def requirements(self):
        return os.path.join(self.folder, "docs", "requirements.md")

    @property
    def verification(self):
        return os.path.join(self.folder, "docs", "verification.md")

    @property
    def copy_file(self):
        return os.path.join(self.folder, "copies", "prd.md")

    def item(self, number):
        return next(item for item in self.items if item[0] == number)

    def bump(self, number, change="내용이 바뀜", reason="사용자 01-06 대화"):
        item = self.item(number)
        item[1] = str(int(item[1]) + 1)
        self.history.append(["01-06", number, item[1], change, reason])

    def write_file(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)

        with open(path, "w", encoding="utf-8") as target:
            target.write(text + "\n")

        return path

    def write_record(self, path, marks, rows):
        """지문 줄을 따로 주지 않았으면 그 기록의 가장 큰 회차에, 대조 줄이 있는 항목의 지문 줄을 더한다"""
        rounds = [int(row[6]) for row in rows if len(row) > 6 and row[6].isascii() and row[6].isdigit()]
        has_list_mark = any(mark.startswith("# 목록 지문") for mark in marks)
        added = [] if has_list_mark or not self.adds_list_mark else [self.list_mark(str(max(rounds, default=1)), {row[0] for row in rows})]

        return self.write_file(path, "\n".join(["# 대조 기록", "", *marks, *added, "", table(RECORD_COLUMNS, rows)]))

    def write(self, with_copy=True):
        sources = [["prd", "글", "기획 문서 「알림 설정」", "../copies/prd.md", self.copy_hash, "01-02 10:00"]]
        sections = [
            "# 기준 목록 — 알림 설정",
            "## 원문", table(SOURCE_COLUMNS, sources),
            "## 항목", table(ITEM_COLUMNS, self.items),
            "## 뺀 범위", table(EXCLUDED_COLUMNS, self.excluded),
            "## 이력", table(HISTORY_COLUMNS, self.history),
        ]
        self.write_file(self.requirements, "\n\n".join(sections))
        self.write_record(self.verification, self.marks, self.rows)

        if with_copy:
            self.write_file(self.copy_file, "\n".join(self.copy))

        return self


class ScriptTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.case = Case(folder.name)

    def run_script(self, *arguments):
        done = subprocess.run([sys.executable, SCRIPT, *arguments], capture_output=True, text=True)

        return done.returncode, done.stdout, done.stderr

    def coverage(self):
        return self.run_script("coverage", self.case.requirements)

    def verify(self, *extra, target=RESULT, records=None):
        return self.run_script("verify", self.case.requirements, *(records or [self.case.verification]), "--target", target, *extra)

    def print_table(self, *extra, target=RESULT, records=None):
        return self.run_script("table", self.case.requirements, *(records or [self.case.verification]), "--target", target, *extra)


class CoverageTest(ScriptTest):
    def test_good_list_passes(self):
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 0, out)
        self.assertIn("항목 4개 (유효 4)", out)
        self.assertIn("→ 통과", out)

    def test_passing_output_counts_the_excluded_lines(self):
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 0, out)
        self.assertIn("뺀 범위 2곳 (뺀 줄 3/7)", out)

    def test_text_source_that_no_item_points_to_fails(self):
        for item in self.case.items[:3]:
            item[4], item[5] = "", "더함 — 있으면 좋겠다"

        self.case.excluded = [["prd:L1-13", "전부 배경"]]
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1, out)
        self.assertIn("원문 prd: 이 원문을 가리키는 항목이 하나도 없다", out)
        self.assertIn("(뺀 줄 7/7)", out)

    def test_uncovered_line_is_named_with_its_place(self):
        self.case.excluded.pop()
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("prd:L13 「마케팅 알림은 다루지 않는다.」: 덮이지 않은 줄", out)
        self.assertIn("고칠 것 1건", out)

    def test_code_block_counts_as_one_unit(self):
        self.case.item("3")[4] = "prd:L7, L10"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 0, out)

    def test_missing_copy_stops_with_code_two(self):
        self.case.write(with_copy=False)

        code, _, err = self.coverage()

        self.assertEqual(code, 2)
        self.assertIn("사본 없음 — 다시 받아 해시 대조", err)
        self.assertIn(self.case.copy_hash, err)

    def test_changed_copy_fails_on_hash(self):
        self.case.copy[5] = "- 기본값은 모두 꺼짐이다."
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("해시가 사본과 다르다", out)
        self.assertIn(fingerprint(self.case.copy), out)

    def test_blank_lines_do_not_change_the_hash(self):
        self.case.copy.insert(12, "")
        self.case.excluded[-1][0] = "prd:L14"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 0, out)

    def test_empty_hash_tells_the_value_to_write(self):
        self.case.copy_hash = ""
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn(f"해시 칸이 비었다 — {fingerprint(COPY)} 를 적는다", out)

    def test_duplicate_number(self):
        self.case.item("2")[0] = "1"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("#1: 번호가 겹친다", out)

    def test_version_needs_history(self):
        self.case.item("2")[1] = "2"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertRegex(out, r"requirements\.md:L\d+ #2: 판 2 인데 「이력」 에 #2 의 판 2 줄이 없다")

    def test_version_with_history_passes(self):
        self.case.bump("2")
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 0, out)

    def test_history_ahead_of_item(self):
        self.case.history.append(["01-06", "2", "2", "켜짐 → 꺼짐", "사용자 01-06 대화"])
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("이력은 판 2 인데 「항목」 #2 의 판은 1 이다", out)

    def test_withdrawn_item_must_raise_version(self):
        self.case.item("2")[2] = "철회"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("#2: 철회인데 판이 1 이다", out)

    def test_wrong_column_count_is_code_two(self):
        self.case.items[0].append("남는 칸")
        self.case.write()

        code, _, err = self.coverage()

        self.assertEqual(code, 2)
        self.assertRegex(err, r"requirements\.md:L\d+: 칸이 7개다 \(6개여야 한다")

    def test_question_is_waiting_not_passing(self):
        self.case.item("2")[2] = "질문"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("→ 답 대기", out)
        self.assertIn("#2: 상태가 질문이다", out)
        self.assertNotIn("고칠 것", out)

    def test_excluded_range_must_not_swallow_an_item(self):
        self.case.excluded[0][0] = "prd:L1-5"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("#1 이 가리킨 줄인데 「뺀 범위」 에도 들었다", out)

    def test_position_outside_copy(self):
        self.case.item("2")[4] = "prd:L40"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("#2: prd:L40 을 가리키는데 사본은 13줄이다", out)

    def test_origin_needs_decider_and_reason(self):
        self.case.item("1")[5] = "결정"
        self.case.item("4")[5] = "더함"
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("#1: 출처가 결정인데 누가 정했는지 없다", out)
        self.assertIn("#4: 출처가 더함인데 이유가 없다", out)

    def test_source_origin_needs_position(self):
        self.case.item("2")[4] = ""
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("#2: 출처가 원문인데 원문 위치가 비었다", out)
        self.assertIn("prd:L6", out)


    def test_unclosed_code_fence_fails_and_hides_no_line(self):
        self.case.copy = COPY[:8] + ["```", '{"quiet": ["22:00", "08:00"]}', "쉬는 날에도 보내지 않는다.", "마케팅 알림은 다루지 않는다."]
        self.case.copy_hash = fingerprint(self.case.copy)
        self.case.item("3")[4] = "prd:L7, L10"
        self.case.excluded = [["prd:L1-3", "제목과 목적"]]
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("prd:L9: 여기서 연 코드 울타리가 닫히지 않았다", out)
        self.assertIn("prd:L11 「쉬는 날에도 보내지 않는다.」: 덮이지 않은 줄", out)
        self.assertIn("prd:L12 「마케팅 알림은 다루지 않는다.」: 덮이지 않은 줄", out)

    def test_inline_backticks_at_line_start_are_not_a_fence(self):
        self.case.copy = COPY[:4] + ["```toggle``` 로 종류마다 끄고 켠다.", "- 기본값은 모두 켜짐이다.", "- 밤 10시부터 아침 8시까지는 보내지 않는다.", "```quiet``` 는 바꿀 수 없다."]
        self.case.copy_hash = fingerprint(self.case.copy)
        self.case.items = [self.case.item("1"), ["2", "1", "유효", "조용한 시간은 바꿀 수 없다", "prd:L8", "원문"]]
        self.case.rows = self.case.rows[:2]
        self.case.excluded = [["prd:L1-3", "제목과 목적"]]
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("prd:L6 「기본값은 모두 켜짐이다.」: 덮이지 않은 줄", out)
        self.assertIn("prd:L7 「밤 10시부터 아침 8시까지는 보내지 않는다.」: 덮이지 않은 줄", out)
        self.assertNotIn("울타리", out)

    def test_missing_number_fails(self):
        self.case.items.pop(1)
        self.case.excluded.append(["prd:L6", "지운 항목의 줄"])
        self.case.write()

        code, out, _ = self.coverage()

        self.assertEqual(code, 1)
        self.assertIn("번호 2 가 비었다", out)


class VerifyTest(ScriptTest):
    def test_good_record_passes(self):
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("결과물 대조 1회차 — 요구 4개 (유효 4 · 그중 더한 항목 1): 일치 4 · 빠짐 0 · 남은 차이 0 → 통과", out)

    def test_runs_without_copy_and_says_what_it_skipped(self):
        self.case.write(with_copy=False)

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("사본 없음 (prd) — 덮임 · 해시 검사를 건너뛰었다", out)

    def test_unchecked_item(self):
        self.case.rows.pop(1)
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertRegex(out, r"requirements\.md:L\d+ #2: 판 1 의 결과물 대조 줄이 없다")
        self.assertIn("남은 차이 1 → 불통과", out)

    def test_row_checked_at_old_version_fails_after_bump(self):
        self.case.bump("2")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertRegex(out, r"verification\.md:L\d+ #2: 판 1 에서 확인했다 \(지금은 판 2\)")

    def test_new_row_at_current_version_closes_it(self):
        self.case.bump("2")
        self.case.rows.append(checked("2", version="2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("결과물 대조 2회차", out)

    def test_same_without_result_cell(self):
        self.case.rows[2] = checked("3", made="—")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("#3: 결과물 칸이 비었다", out)

    def test_withdrawn_item_needs_withdrawal_check(self):
        self.case.item("1")[2] = "철회"
        self.case.bump("1", change="유효 → 철회")
        self.case.rows.append(checked("1", version="2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("#1: 철회한 항목이다 — 만든 것이 남지 않았는지 보고", out)

    def test_withdrawal_check_closes_withdrawn_item(self):
        self.case.item("1")[2] = "철회"
        self.case.bump("1", change="유효 → 철회")
        self.case.rows.append(checked("1", verdict="철회 확인", made="—", evidence="`grep -rn toggle settings/` 0건", version="2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("철회 확인 1", out)

    def test_changed_needs_decision_in_the_list(self):
        self.case.rows[1] = checked("2", verdict="바뀜")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("#2: 「바뀜」 인데 목록의 출처가 결정이 아니다", out)

    def test_changed_by_someone_else_is_counted_apart(self):
        self.case.rows[1] = checked("2", verdict="바뀜")
        self.case.item("2")[5] = "결정 — 기획자 01-03 쓰레드"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("바뀜 1 (사용자가 아닌 결정 1)", out)

    def test_changed_by_user_is_not_counted_apart(self):
        self.case.rows[1] = checked("2", verdict="바뀜")
        self.case.item("2")[5] = "결정 — 사용자 01-03 대화"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("바뀜 1 ·", out)
        self.assertNotIn("사용자가 아닌 결정", out)

    def test_open_row_remains_until_a_later_round_closes_it(self):
        self.case.rows[1] = checked("2", verdict="다름", made="기본값이 꺼짐")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("#2: 열린 줄이다", out)

        self.case.rows.append(checked("2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)

    def test_missing_reverse_look(self):
        self.case.marks.pop()
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("verification.md: `# 거꾸로 본 범위 (회차 1): <범위> — 추가 M건` 줄이 없다", out)
        self.assertIn("남은 차이 0 · 그 밖에 고칠 것 1 → 불통과", out)

    def test_missing_source_check(self):
        self.case.marks.pop(0)
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("`# 원문 확인 (회차 1): prd <해시> <때>` 줄이 없다", out)

    def test_source_hash_differs_from_the_list(self):
        self.case.marks[0] = self.case.source_mark(copy_hash="0123456789ab")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertRegex(out, r"verification\.md:L\d+ 원문 prd: 다시 연 원문의 해시 0123456789ab 가 목록의")
        self.assertIn("변경 반영", out)

    def test_broken_mark_line(self):
        self.case.marks.append("# 거꾸로 본 범위 (회차 1): settings/")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("`# 거꾸로 본 범위` 줄의 꼴이 틀리다", out)

    def test_extra_must_be_removed_or_promoted(self):
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "`settings/sound.py:3`", "1"])
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertRegex(out, r"verification\.md:L\d+ \+1: 원문에 없는 것이다")

    def test_removed_extra_closes(self):
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "뺌 — `grep -rn sound settings/` 0건", "1"])
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("추가 1 (뺌 1 · 올림 0)", out)

    def test_promoted_extra_needs_an_added_item(self):
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.rows.append(["+1", "-", RESULT, "추가", "실패 알림", "올림 — #4", "1"])
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)
        self.assertIn("추가 1 (뺌 0 · 올림 1)", out)

        self.case.rows[-1][5] = "올림 — #1"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("+1: 올렸다는 #1 이 목록에 유효한 「더함」 항목으로 없다", out)

    def test_reverse_look_count_needs_extra_rows(self):
        self.case.marks[1] = self.case.reverse_mark(extras=2)
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("회차 1 에 추가 2건이라 적었는데 이 기록에서 그 회차에 처음 나온 `+N` 줄은 0개다", out)

    def test_items_option_checks_only_those_items(self):
        self.case.rows.pop(1)
        self.case.write()

        self.assertEqual(self.verify("--items", "1,3-4")[0], 0)
        self.assertEqual(self.verify("--items", "2")[0], 1)
        self.assertIn("요구 3개", self.verify("--items", "1,3-4")[1])

    def test_items_option_with_unknown_number_is_code_two(self):
        self.case.write()

        code, _, err = self.verify("--items", "9")

        self.assertEqual(code, 2)
        self.assertIn("목록에 없는 번호다 — 9", err)

    def test_reverse_look_count_below_the_extra_rows_fails(self):
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "뺌 — `grep -rn sound settings/` 0건", "1"])
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("회차 1 에 추가 0건이라 적었는데 이 기록에서 그 회차에 처음 나온 `+N` 줄은 1개다", out)

    def test_closing_an_old_extra_is_not_a_new_extra(self):
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "`settings/sound.py:3`", "1"])
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "뺌 — `grep -rn sound settings/` 0건", "2"])
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)

    def test_edit_without_a_new_version_is_caught_by_the_list_print(self):
        self.case.marks.append(self.case.list_mark())
        self.case.item("2")[3] = "기본값은 모두 꺼짐"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("#2: 내용이 바뀌었는데 판이 그대로다", out)
        self.assertNotIn("#1: 내용이 바뀌었는데", out)

    def test_changed_origin_or_state_counts_as_an_edit(self):
        self.case.marks.append(self.case.list_mark())
        self.case.item("2")[5] = "결정 — 사용자 01-06 대화"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("#2: 내용이 바뀌었는데 판이 그대로다", out)

    def test_shifted_position_is_not_an_edit(self):
        self.case.marks.append(self.case.list_mark())
        self.case.item("3")[4] = "prd:L7, L10"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)

    def test_missing_list_print_fails_and_shows_the_line_to_write(self):
        self.case.adds_list_mark = False
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn(f"다음 줄을 그대로 적는다: {self.case.list_mark()}", out)

    def test_list_print_that_lacks_a_checked_item_fails(self):
        self.case.marks.append(self.case.list_mark(numbers={"1", "2", "3"}))
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("목록 지문 줄에 #4 (판 1) 가 없다", out)
        self.assertIn(self.case.list_mark(), out)

    def test_new_version_with_a_new_print_passes_beside_the_old_line(self):
        self.case.marks.append(self.case.list_mark())
        self.case.item("2")[3] = "기본값은 모두 꺼짐"
        self.case.bump("2")
        self.case.rows.append(checked("2", version="2", at="2"))
        self.case.mark_round("2")
        self.case.marks.append(self.case.list_mark("2"))
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)

    def test_broken_list_print_line(self):
        self.case.marks.append("# 목록 지문 (회차 1): 1@1 2@1:zz")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("`# 목록 지문` 줄의 꼴이 틀리다", out)

    def test_answered_question_is_not_an_edit(self):
        self.case.item("4")[2] = "질문"
        self.case.rows = self.case.rows[:3]
        self.case.marks.append(self.case.list_mark())
        self.case.item("4")[2] = "유효"
        self.case.rows.append(checked("4", at="2"))
        self.case.mark_round("2")
        self.case.marks.append(self.case.list_mark("2"))
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 0, out)

    def test_items_option_needs_the_print_of_those_items_only(self):
        self.case.rows = self.case.rows[:2]
        self.case.marks.append(self.case.list_mark(numbers={"1", "2"}))
        self.case.write()

        code, out, _ = self.verify("--items", "1-2")

        self.assertEqual(code, 0, out)

    def test_each_record_needs_its_own_list_print(self):
        self.case.rows = self.case.rows[:2]
        self.case.write()
        self.case.adds_list_mark = False
        other = self.case.record_beside("api", [checked("3"), checked("4")])

        code, out, _ = self.verify(records=[self.case.verification, other])

        self.assertEqual(code, 1, out)
        self.assertIn(f"verification-api.md: `# 목록 지문 (회차 1): …` 줄이 없다", out)
        self.assertIn(self.case.list_mark(numbers={"3", "4"}), out)

    def test_several_records_are_read_together(self):
        self.case.rows = self.case.rows[:2]
        self.case.write()
        other = self.case.record_beside("api", [checked("3"), checked("4")])

        self.assertEqual(self.verify()[0], 1)
        self.assertEqual(self.verify(records=[self.case.verification, other])[0], 0)
        self.assertEqual(self.verify("--items", "3-4", records=[other])[0], 0)
        self.assertEqual(self.verify("--items", "1-2", records=[other])[0], 1)

    def test_each_record_needs_its_own_reverse_look(self):
        self.case.rows = self.case.rows[:2]
        self.case.write()
        other = self.case.record_beside("api", [checked("3"), checked("4")], [self.case.source_mark()])

        code, out, _ = self.verify(records=[self.case.verification, other])

        self.assertEqual(code, 1, out)
        self.assertIn("verification-api.md: `# 거꾸로 본 범위 (회차 1): <범위> — 추가 M건` 줄이 없다", out)

    def test_wrong_column_count_is_code_two(self):
        self.case.rows[0] = self.case.rows[0][:-1]
        self.case.write()

        code, _, err = self.verify()

        self.assertEqual(code, 2)
        self.assertRegex(err, r"verification\.md:L\d+: 칸이 6개다 \(7개여야 한다")

    def test_line_inside_the_table_is_code_two_not_dropped_rows(self):
        self.case.write()

        with open(self.case.verification, encoding="utf-8") as source:
            lines = source.read().splitlines()

        self.case.write_file(self.case.verification, "\n".join(lines[:-2] + ["# 보고: 회차 1"] + lines[-2:]))

        code, _, err = self.verify()

        self.assertEqual(code, 2)
        self.assertRegex(err, r"verification\.md:L\d+: 표의 첫 줄이 열 이름과 다르다")

    def test_question_row_is_waiting(self):
        self.case.rows[1] = checked("2", verdict="질문", made="—", evidence="기본값이 종류마다 다른지 원문에 없다")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("남은 차이 0 · 답 대기 1 → 답 대기", out)
        self.assertNotIn("고칠 것", out)

    def test_five_rounds_reports_remaining_differences(self):
        self.case.rows.append(checked("2", verdict="다름", made="기본값이 꺼짐", at="5"))
        self.case.mark_round("5")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("5회차 대조 뒤에도 남았다 — 「완료」 가 아니라 「남은 차이」 로 보고한다", out)

    def test_unknown_number_in_record(self):
        self.case.rows.append(checked("9"))
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1)
        self.assertIn("#9: 목록에 없는 번호다", out)

    def test_broken_version_in_the_list_is_reported_not_crashed(self):
        self.case.item("2")[1] = "둘"
        self.case.write()

        code, out, err = self.verify()

        self.assertEqual(code, 1, err)
        self.assertIn("#2: 판이 `둘` 다", out)
        self.assertNotIn("Traceback", err)

    def test_rows_of_another_target_do_not_count(self):
        self.case.rows = [checked(number, target="계획") for number in ("1", "2", "3", "4")]
        self.case.marks = []
        self.case.write()

        self.assertEqual(self.verify(target="계획")[0], 0)
        self.assertEqual(self.verify()[0], 1)

    def test_analysis_target_needs_no_result_cell_and_skips_withdrawn(self):
        self.case.item("1")[2] = "철회"
        self.case.bump("1", change="유효 → 철회")
        self.case.rows = [checked(number, made="—", evidence="사본의 그 줄과 같은 뜻", target="분석") for number in ("2", "3", "4")]
        self.case.marks = []
        self.case.write()

        code, out, _ = self.verify(target="분석")

        self.assertEqual(code, 0, out)


    def test_evidence_that_points_at_nothing(self):
        for evidence in ("", "—", "확인", "같음.", "확인 완료", "일치함", "위와 같음", "코드 확인", "OK.", "요구대로 구현됨", "시험 통과"):
            with self.subTest(evidence=evidence):
                self.case.rows[2] = checked("3", evidence=evidence)
                self.case.write()

                code, out, _ = self.verify()

                self.assertEqual(code, 1, out)
                self.assertIn("#3: 근거가 가리키는 것이 없다", out)

    def test_evidence_that_names_a_place_closes(self):
        for evidence in ("확인: `settings/notice.py:12`", "설정 화면의 알림 탭", "설계서 「조용한 시간」 절", "시험 test_quiet 통과"):
            with self.subTest(evidence=evidence):
                self.case.rows[2] = checked("3", evidence=evidence)
                self.case.write()

                code, out, _ = self.verify()

                self.assertEqual(code, 0, out)

    def test_extra_is_judged_in_each_record(self):
        self.case.rows = self.case.rows[:2] + [["+1", "-", RESULT, "추가", "소리 고르기", "`settings/sound.py:3`", "1"]]
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.write()
        removed = ["+1", "-", RESULT, "추가", "기록 문구", "뺌 — `grep -rn notice.log settings/` 0건", "1"]
        other = self.case.record_beside("api", [checked("3"), checked("4"), removed], [self.case.source_mark(), self.case.reverse_mark(extras=1)])

        code, out, _ = self.verify(records=[self.case.verification, other])

        self.assertEqual(code, 1, out)
        self.assertRegex(out, r"verification\.md:L\d+ \+1: 원문에 없는 것이다")
        self.assertIn("추가 1 (뺌 1 · 올림 0)", out)

    def test_open_row_in_one_record_beats_a_closed_row_in_another(self):
        self.case.rows.append(checked("2", verdict="다름", made="기본값이 꺼짐 (합친 뒤 깨짐)", at="2"))
        self.case.mark_round("2")
        self.case.write()
        other = self.case.record_beside("api", [checked("2", at="4")], [self.case.source_mark(at="4"), self.case.reverse_mark(at="4")])
        records = [other, self.case.verification]

        code, out, _ = self.verify(records=records)

        self.assertEqual(code, 1, out)
        self.assertRegex(out, r"verification\.md:L\d+ #2: 열린 줄이다")
        self.assertIn("verification-api.md 는 닫았다", out)

        self.case.rows.append(checked("2", at="3"))
        self.case.mark_round("3")
        self.case.write()

        self.assertEqual(self.verify(records=records)[0], 0)

    def test_verify_checks_coverage_and_hash_when_the_copy_is_there(self):
        self.case.excluded.pop()
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("prd:L13 「마케팅 알림은 다루지 않는다.」: 덮이지 않은 줄", out)
        self.assertIn("기준 목록에서 고칠 것 1건", out)
        self.assertIn("남은 차이 0 · 그 밖에 고칠 것 1 → 불통과", out)

        self.case.excluded.append(["prd:L13", "하지 않는 것"])
        self.case.copy[5] = "- 기본값은 모두 꺼짐이다."
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("해시가 사본과 다르다", out)

    def test_items_option_still_checks_the_whole_list_and_says_so(self):
        self.case.excluded.pop()
        self.case.write()

        code, out, _ = self.verify("--items", "1")

        self.assertEqual(code, 1, out)
        self.assertIn("기준 목록에서 고칠 것 1건 (목록 전체를 본 것이다 — 맡은 항목 밖이면 목록을 맡은 세션에 알린다)", out)

    def test_round_that_is_not_a_plain_number_is_reported_not_crashed(self):
        for at in ("²", "２", "0"):
            with self.subTest(at=at):
                self.case.rows[2] = checked("3", at=at)
                self.case.write()

                code, out, err = self.verify()

                self.assertEqual(code, 1, err)
                self.assertIn(f"#3: 회차가 `{at}` 다", out)
                self.assertNotIn("Traceback", err)


    def test_marks_of_an_earlier_round_do_not_count(self):
        self.case.rows[1] = checked("2", verdict="다름", made="기본값이 꺼짐")
        self.case.rows.append(checked("2", at="2"))
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("`# 원문 확인 (회차 2): prd <해시> <때>` 줄이 없다", out)
        self.assertIn("`# 거꾸로 본 범위 (회차 2): <범위> — 추가 M건` 줄이 없다", out)

    def test_mark_without_its_round_is_broken(self):
        self.case.marks[0] = f"# 원문 확인: prd {self.case.copy_hash} 01-05 14:00"
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("`# 원문 확인` 줄의 꼴이 틀리다", out)
        self.assertIn("`# 원문 확인 (회차 1): prd <해시> <때>` 줄이 없다", out)

    def test_closed_record_with_an_old_hash_does_not_block_the_merged_check(self):
        self.case.rows.pop(2)
        self.case.write()
        old = self.case.record_beside("api", [checked("3")], [self.case.source_mark(copy_hash="0123456789ab"), self.case.reverse_mark()])
        records = [self.case.verification, old]

        self.assertEqual(self.verify(records=records)[0], 0)

        self.case.marks[0] = self.case.source_mark(copy_hash="0123456789ab")
        self.case.write()

        code, out, _ = self.verify(records=records)

        self.assertEqual(code, 1, out)
        self.assertRegex(out, r"verification\.md:L\d+ 원문 prd: 다시 연 원문의 해시 0123456789ab")

    def test_unseen_is_open_and_counted_apart(self):
        self.case.rows[1] = checked("2", verdict="확인 못 함", made="—", evidence="자료 없음 — 설정 서버에 들어갈 권한이 없다. 읽기 권한이 있으면 확인된다")
        self.case.rows[2] = checked("3", verdict="확인 못 함", made="—", evidence="코드 밖 — 공지는 운영 담당이 올린다. 올린 공지 글의 주소가 있으면 확인된다")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("일치 2 · 빠짐 0 · 확인 못 함 2 (자료 없음 1 · 코드 밖 1) · 남은 차이 0 → 불통과 (확인 못 한 것만 남았다", out)
        self.assertIn("#2: 자료가 없어 확인하지 못했다", out)
        self.assertIn("#3: 코드로 볼 수 없는 일이다", out)

    def test_unseen_must_say_which_kind_it_is(self):
        self.case.rows[1] = checked("2", verdict="확인 못 함", made="—", evidence="공지 채널을 볼 권한이 없다 — 올린 공지 글의 주소가 있으면 확인된다")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("#2: 「확인 못 함」 의 근거가 `자료 없음 — …` 이나 `코드 밖 — …` 으로 시작하지 않는다", out)
        self.assertIn("남은 차이 1 → 불통과", out)
        self.assertNotIn("확인 못 함 1", out)

    def test_unseen_needs_a_reason(self):
        for evidence in ("자료 없음 — 확인 못 함", "코드 밖 — 볼 수 없음", "자료 없음 —"):
            with self.subTest(evidence=evidence):
                self.case.rows[1] = checked("2", verdict="확인 못 함", made="—", evidence=evidence)
                self.case.write()

                code, out, _ = self.verify()

                self.assertEqual(code, 1, out)
                self.assertIn("#2: 「확인 못 함」 인데 이유가 없다", out)
                self.assertIn("남은 차이 1 → 불통과", out)

    def test_count_line_always_names_missing(self):
        self.case.rows[1] = checked("2", verdict="빠짐", made="—", evidence="`grep -rn default settings/` 0건")
        self.case.rows[2] = checked("3", verdict="다름", made="밤 11시부터")
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("일치 2 · 빠짐 1 · 다름 1 · 남은 차이 2 → 불통과", out)

    def test_removed_extra_needs_what_was_looked_for(self):
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "뺌 — 확인", "1"])
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.write()

        code, out, _ = self.verify()

        self.assertEqual(code, 1, out)
        self.assertIn("+1: 뺐다는 근거가 가리키는 것이 없다", out)


class TableTest(ScriptTest):
    def test_prints_count_line_and_rows_with_quotes(self):
        self.case.write()

        code, out, _ = self.print_table()

        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("결과물 대조 1회차 — 요구 4개"), out)
        self.assertIn("| # | 구분 | 원문 | 결과물 | 근거 | 이유 |", out)
        self.assertIn("| 2 | 일치 | 「기본값은 모두 켜짐이다.」 (prd:L6) |", out)
        self.assertIn("| 4 | 일치 (더함) | — (원문에 없음) |", out)
        self.assertIn("더함 — 실패를 모르면 꺼진 줄 안다 |", out)

    def test_source_item_settled_by_other_evidence_shows_it(self):
        self.case.item("2")[5] = "원문 — 「기본값」 이 종류마다인지 없어 예시 L10 을 따랐다"
        self.case.write()

        code, out, _ = self.print_table("--no-quote")

        self.assertEqual(code, 0, out)
        self.assertIn("| 원문 — 「기본값」 이 종류마다인지 없어 예시 L10 을 따랐다 |", out)
        self.assertTrue(next(line for line in out.splitlines() if line.startswith("| 1 |")).endswith("| — |"), out)

    def test_rows_come_in_number_order(self):
        self.case.items.reverse()
        self.case.write()

        code, out, _ = self.print_table("--no-quote")

        self.assertEqual(code, 0, out)
        self.assertEqual([line.split(" | ")[0] for line in out.splitlines() if line.startswith("| ") and "구분" not in line], ["| 1", "| 2", "| 3", "| 4"])

    def test_no_quote_leaves_only_positions(self):
        self.case.write()

        code, out, _ = self.print_table("--no-quote")

        self.assertEqual(code, 0, out)
        self.assertIn("| 2 | 일치 | prd:L6 |", out)
        self.assertNotIn("켜짐이다", out)

    def test_prints_table_even_when_failing(self):
        self.case.rows.pop(1)
        self.case.bump("3")
        self.case.write()

        code, out, _ = self.print_table()

        self.assertEqual(code, 1)
        self.assertIn("| 2 | 확인 안 함 |", out)
        self.assertIn("| 3 | 옛 판 |", out)
        self.assertIn("고칠 것 2건", out)

    def test_reason_cell_is_a_short_word_and_the_fix_is_below(self):
        self.case.rows.pop(1)
        self.case.bump("3")
        self.case.rows[0] = checked("1", verdict="다름", made="한꺼번에만 끈다")
        self.case.write()

        _, out, _ = self.print_table("--no-quote")
        rows = [line for line in out.splitlines() if line.startswith("| ")]

        self.assertTrue(rows[1].endswith("| 한꺼번에만 끈다 | `settings/notice.py:12` · 시험 `test_notice` 통과 | 고쳐야 함 |"), rows[1])
        self.assertTrue(rows[2].endswith("| 대조 안 함 |"), rows[2])
        self.assertTrue(rows[3].endswith("| 요구가 바뀐 뒤 다시 확인 안 함 |"), rows[3])
        self.assertIn("#1: 열린 줄이다 — 고친 뒤 다음 회차에 다시 대조해 새 줄을 적는다", out)

    def test_since_puts_changes_on_top(self):
        self.case.rows[1] = checked("2", verdict="다름", made="기본값이 꺼짐")
        self.case.marks.append("# 보고: 회차 1")
        self.case.bump("3", change="밤 10시 → 밤 11시", reason="사용자 01-06 대화")
        self.case.rows += [checked("2", at="2"), checked("3", version="2", at="2")]
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertTrue(
            out.startswith("지난 표 (회차 1) 와 달라진 점 2건 (변경 1 · 판정 바뀜 1)\n- #2: 다름 → 일치\n- #3: 일치 → 일치 — 판 2: 밤 10시 → 밤 11시 (사용자 01-06 대화)\n\n결과물 대조 2회차"),
            out,
        )

    def test_since_counts_changes_by_kind(self):
        self.case.marks.append("# 보고: 회차 1")
        self.case.item("1")[2] = "철회"
        self.case.bump("1", change="유효 → 철회")
        self.case.bump("2", change="다시 확인 — #1 변경", reason="기본값이 #1 의 종류를 따른다")
        self.case.items.append(["5", "1", "유효", "끈 알림은 목록에서 흐리게 보인다", "", "더함 — 꺼진 것을 못 알아보면 다시 켜지 못한다"])
        withdrawn = checked("1", verdict="철회 확인", made="—", evidence="`grep -rn toggle settings/` 0건", version="2", at="2")
        added = ["+1", "-", RESULT, "추가", "흐리게 보이기", "올림 — #5", "2"]
        self.case.rows += [withdrawn, checked("2", version="2", at="2"), checked("5", at="2"), added]
        self.case.marks += [self.case.source_mark("2"), self.case.reverse_mark("2", extras=1)]
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("지난 표 (회차 1) 와 달라진 점 4건 (추가 2 · 철회 1 · 다시 확인 1)\n"), out)
        self.assertIn("- #5: 지난 표에 없음 → 일치 (더함)", out)
        self.assertIn("- +1: 지난 표에 없음 → 추가 (올림 #5)", out)

    def test_since_leaves_out_a_recheck_with_the_same_version_and_verdict(self):
        self.case.marks.append("# 보고: 회차 1")
        self.case.rows[1] = checked("2", verdict="다름")
        self.case.rows += [checked("1", at="2"), checked("2", at="2")]
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("지난 표 (회차 1) 와 달라진 점 1건 (판정 바뀜 1)\n- #2: 다름 → 일치\n"), out)
        self.assertNotIn("- #1:", out)

    def test_since_with_only_such_rechecks_has_no_changes(self):
        self.case.marks.append("# 보고: 회차 1")
        self.case.rows.append(checked("1", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("지난 표 (회차 1) 와 달라진 점: 없음\n"), out)

    def test_since_keeps_a_recheck_whose_version_went_up(self):
        self.case.marks.append("# 보고: 회차 1")
        self.case.bump("2", change="다시 확인 — #1 변경", reason="기본값이 #1 의 종류를 따른다")
        self.case.rows.append(checked("2", version="2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("지난 표 (회차 1) 와 달라진 점 1건 (다시 확인 1)\n- #2: 일치 → 일치 — 판 2: 다시 확인 — #1 변경"), out)

    def test_since_does_not_repeat_an_extra_already_reported_closed(self):
        self.case.rows.append(["+1", "-", RESULT, "추가", "소리 고르기", "뺌 — `grep -rn sound settings/` 0건", "1"])
        self.case.marks[1] = self.case.reverse_mark(extras=1)
        self.case.marks.append("# 보고: 회차 1")
        self.case.bump("3", change="밤 10시 → 밤 11시")
        self.case.rows.append(checked("3", version="2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertNotIn("+1", out)
        self.assertNotIn("추가 1 (뺌", out)
        self.assertIn("추가 1 (뺌 1 · 올림 0)", self.print_table()[1])

    def merged_records(self):
        """기록 둘 — verification.md 는 #1 · #2 를 1회차까지, verification-api.md 는 #3 · #4 를 3회차까지 대조했다"""
        self.case.rows = [checked("1"), checked("2", verdict="다름")]
        api_rows = [checked("3"), checked("4", verdict="다름"), checked("4", verdict="다름", at="2"), checked("4", at="3")]
        api_marks = [mark for at in ("1", "2", "3") for mark in (self.case.source_mark(at), self.case.reverse_mark(at))]

        return self.case.record_beside("api", api_rows, api_marks)

    def test_since_reads_how_far_each_record_was_reported(self):
        other = self.merged_records()
        self.case.marks.append("# 보고: 회차 3 — verification.md 1 · verification-api.md 3")
        self.case.rows.append(checked("2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table("--since", "3", "--no-quote", records=[self.case.verification, other])

        self.assertEqual(code, 0, out)
        self.assertIn("지난 표 (회차 3) 와 달라진 점 1건 (판정 바뀜 1)", out)
        self.assertIn("- #2: 다름 → 일치", out)
        self.assertNotIn("- #4:", out)

    def test_since_does_not_list_what_another_record_already_reported(self):
        other = self.merged_records()
        self.case.marks.append("# 보고: 회차 3 — verification.md 1 · verification-api.md 3")
        self.case.write()

        code, out, _ = self.print_table("--since", "3", "--no-quote", records=[self.case.verification, other])

        self.assertEqual(code, 1, out)
        self.assertIn("지난 표 (회차 3) 와 달라진 점: 없음", out)

    def test_report_line_to_write_names_the_round_of_each_record(self):
        other = self.merged_records()
        self.case.write()

        _, _, err = self.print_table("--no-quote", records=[self.case.verification, other])

        self.assertIn("`# 보고: 회차 3 — verification.md 1 · verification-api.md 3` 줄을 적는다", err)

    def test_report_line_without_each_record_round_is_pointed_out(self):
        other = self.merged_records()
        self.case.marks.append("# 보고: 회차 3")
        self.case.write()

        _, _, err = self.print_table("--since", "3", "--no-quote", records=[self.case.verification, other])

        self.assertIn("기록별 회차가 없다", err)

    def test_full_does_not_change_the_exit_code(self):
        self.case.rows[1] = checked("2", verdict="다름")
        self.case.write()
        target = os.path.join(self.case.folder, ".prompts", "requirements", "table-1.md")

        code, out, _ = self.print_table("--full", target)

        self.assertEqual(code, 1, out)
        self.assertIn("→ 불통과", out)

    def test_since_without_changes(self):
        self.case.marks.append("# 보고: 회차 1")
        self.case.write()

        code, out, _ = self.print_table("--since", "1")

        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("지난 표 (회차 1) 와 달라진 점: 없음"), out)

    def test_since_needs_a_report_line(self):
        self.case.write()

        code, _, err = self.print_table("--since", "1")

        self.assertEqual(code, 2)
        self.assertIn("회차 1 을 보고한 줄", err)

    def test_reminds_to_use_since_and_to_mark_the_report(self):
        self.case.marks.append("# 보고: 회차 1")
        self.case.write()

        _, _, err = self.print_table()

        self.assertIn("`--since 1`", err)
        self.assertIn("`# 보고: 회차 1` 줄을 적는다", err)

    def test_more_than_twenty_same_rows_are_only_counted(self):
        extra = [str(number) for number in range(5, 27)]
        self.case.items += [[number, "1", "유효", f"요구 {number}", "prd:L5", "원문"] for number in extra]
        self.case.rows += [checked(number) for number in extra]
        self.case.rows[1] = checked("2", verdict="다름", made="기본값이 꺼짐")
        self.case.write()

        code, out, _ = self.print_table()

        self.assertEqual(code, 1)
        self.assertIn("일치 25건은 표에서 줄였다 (지금 판으로 확인한 항목이다). 전체 표는 `--full <파일>` 로 남기고 경로를 적는다.", out)
        self.assertNotIn("| 1 | 일치 |", out)
        self.assertIn("| 2 | 다름 |", out)
        self.assertNotIn("| 4 | 일치 (더함) |", out)

    def test_full_leaves_the_whole_table_in_a_file_and_prints_its_path(self):
        extra = [str(number) for number in range(5, 27)]
        self.case.items += [[number, "1", "유효", f"요구 {number}", "prd:L5", "원문"] for number in extra]
        self.case.rows += [checked(number) for number in extra]
        self.case.write()
        full = os.path.join(self.case.folder, ".prompts", "requirements", "table.md")

        code, out, err = self.print_table("--full", full)

        self.assertEqual(code, 0, out)
        self.assertIn("일치 26 · 빠짐 0 · 남은 차이 0 → 통과", out)
        self.assertNotIn("| 1 | 일치 |", out)
        self.assertTrue(out.rstrip().endswith(f"일치 26건은 표에서 줄였다 (지금 판으로 확인한 항목이다).\n\n전체 표: {full}"), out)
        self.assertNotIn("--full 파일에 원문 글이 들어간다", err)

        with open(full, encoding="utf-8") as source:
            written = source.read()

        self.assertTrue(written.startswith("결과물 대조 1회차 — 요구 26개"), written)
        self.assertIn("| 1 | 일치 | 「알림은 종류마다 끄고 켤 수 있다.」 (prd:L5) |", written)
        self.assertIn("| 26 | 일치 |", written)

    def test_full_outside_an_untracked_place_warns_about_the_quotes(self):
        self.case.write()
        tracked = os.path.join(self.case.folder, "docs", "table.md")

        self.assertIn("--full 파일에 원문 글이 들어간다", self.print_table("--full", tracked)[2])
        self.assertNotIn("--full 파일에 원문 글이 들어간다", self.print_table("--full", tracked, "--no-quote")[2])

    def test_twenty_same_rows_are_all_shown(self):
        extra = [str(number) for number in range(5, 21)]
        self.case.items += [[number, "1", "유효", f"요구 {number}", "prd:L5", "원문"] for number in extra]
        self.case.rows += [checked(number) for number in extra]
        self.case.write()

        code, out, _ = self.print_table()

        self.assertEqual(code, 0, out)
        self.assertIn("| 1 | 일치 |", out)
        self.assertNotIn("줄였다", out)

    def test_analysis_table_shows_the_item_text(self):
        self.case.rows = [checked(number, made="—", evidence="사본의 그 줄과 같은 뜻", target="분석") for number in ("1", "2", "3", "4")]
        self.case.write()

        code, out, _ = self.print_table(target="분석")

        self.assertEqual(code, 0, out)
        self.assertIn("| # | 구분 | 원문 | 분석 (목록의 내용) | 근거 | 이유 |", out)
        self.assertIn("| 기본값은 모두 켜짐 | 사본의 그 줄과 같은 뜻 |", out)

    def test_withdrawn_row_shows_why(self):
        self.case.item("1")[2] = "철회"
        self.case.bump("1", change="유효 → 철회", reason="사용자 01-06 대화")
        self.case.rows.append(checked("1", verdict="철회 확인", made="—", evidence="`grep -rn toggle settings/` 0건", version="2", at="2"))
        self.case.mark_round("2")
        self.case.write()

        code, out, _ = self.print_table()

        self.assertEqual(code, 0, out)
        self.assertIn("| 1 | 철회 확인 |", out)
        self.assertIn("| 철회 — 사용자 01-06 대화 |", out)


class DiffTest(ScriptTest):
    def write_new_copy(self, lines):
        return self.case.write_file(os.path.join(self.case.folder, "copies", "prd-new.md"), "\n".join(lines))

    def diff(self, new_copy):
        return self.run_script("diff", self.case.copy_file, new_copy, "--requirements", self.case.requirements)

    def test_same_copy_gives_the_line_to_record(self):
        self.case.write()
        new_copy = self.write_new_copy(COPY[:2] + [""] + COPY[2:])

        code, out, _ = self.diff(new_copy)

        self.assertEqual(code, 0, out)
        self.assertIn(f"prd: 바뀜 없음 (해시 {self.case.copy_hash})", out)
        self.assertIn(f"# 원문 확인 (회차 N): prd {self.case.copy_hash} ", out)

    def test_changed_line_names_the_items_that_point_at_it(self):
        self.case.write()
        new_lines = list(COPY)
        new_lines[5] = "- 기본값은 모두 꺼짐이다."

        code, out, _ = self.diff(self.write_new_copy(new_lines))

        self.assertEqual(code, 1)
        self.assertIn("prd:L6 바뀜: 「기본값은 모두 켜짐이다.」 → 「기본값은 모두 꺼짐이다.」", out)
        self.assertIn("가리킨 것 #2: 내용을 고치고 판을 올린다", out)
        self.assertIn(fingerprint(new_lines), out)
        self.assertNotIn("위치만 밀린 것", out)

    def test_added_and_removed_lines_and_shifted_positions(self):
        self.case.write()
        new_lines = COPY[:4] + ["- 알림을 한꺼번에 끄는 단추를 둔다."] + COPY[4:6] + COPY[7:]

        code, out, _ = self.diff(self.write_new_copy(new_lines))

        self.assertEqual(code, 1)
        self.assertIn("새 prd:L5 더해짐: 「알림을 한꺼번에 끄는 단추를 둔다.」 — 가리킨 항목 없음", out)
        self.assertIn("prd:L7 지워짐: 「밤 10시부터 아침 8시까지는 보내지 않는다.」 — 가리킨 것 #3", out)
        self.assertIn("- #1: prd:L5 → prd:L6", out)
        self.assertIn("- #2: prd:L6 → prd:L7", out)
        self.assertIn("위치만 밀린 것", out)
        self.assertNotIn("prd:L13 →", out)

    def test_missing_copy_is_code_two(self):
        self.case.write()

        code, _, err = self.diff(os.path.join(self.case.folder, "copies", "none.md"))

        self.assertEqual(code, 2)
        self.assertIn("사본 없음 — 다시 받아 해시 대조", err)


class UsageTest(ScriptTest):
    def test_unknown_target_is_code_two(self):
        self.case.write()

        self.assertEqual(self.verify(target="배포")[0], 2)

    def test_missing_requirements_file_is_code_two(self):
        code, _, err = self.coverage()

        self.assertEqual(code, 2)
        self.assertIn("읽지 못했다", err)

    def test_misnamed_section_table_is_code_two(self):
        self.case.write()

        with open(self.case.requirements, encoding="utf-8") as source:
            text = source.read().replace("| 원문 위치 | 이유 |", "| 위치 | 이유 |")

        self.case.write_file(self.case.requirements, text)

        code, _, err = self.coverage()

        self.assertEqual(code, 2)
        self.assertIn("「뺀 범위」 표의 첫 줄이 열 이름과 다르다", err)


if __name__ == "__main__":
    unittest.main()
