#!/usr/bin/env python3
"""결과표 검사 시험 — 통과하는 표 하나를 두고, 실패 조건마다 한 곳만 망가뜨린 표를 넣는다. 값은 모두 지어낸 것이다.

  python3 tests/test_check_result.py
"""

import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

from test_figma_read import card, make_nodes, node, pack_copy, paint, shadow

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = glob.glob(os.path.join(PLUGIN_ROOT, "skills", "*", "scripts", "check-result"))[0]
NODE = shutil.which("node")

RESULT_COLUMNS = ["번호", "부분", "프레임 · 조건", "요소", "종류", "항목", "기준 값", "화면 값", "판정", "근거", "읽은 때"]
FRAME_COLUMNS = ["구분", "프레임", "주소", "상태", "여는 방법", "레이어 수", "마지막 편집", "읽은 때"]
OLD_FEATURE_COLUMNS = ["번호", "갈래", "기능", "대상", "본 곳"]
DECISION_COLUMNS = ["번호", "날짜", "누가", "원문", "노드", "갱신 요청한 날"]
READ_AT = "01-02 10:05"
LATER = "01-03 09:00"

FRAMES = [
    ["프레임", "목록 표", "노드 12:30", "기본", "목록을 연다", "5", "01-02 09:00", "01-02 10:00"],
    ["주석", "목록 표 · 주석 1-1", "노드 12:40", "누르면 새 창으로 연다", "", "", "", "01-02 10:30"],
    ["주석", "목록 표 · 주석 1-2", "노드 12:40", "없으면 흐리게 보인다", "", "", "", "01-02 10:30"],
]
OLD_FEATURES = [
    ["1", "확인 창", "지우기 전에 확인 창을 띄운다", "모두", "옛 화면 01-02 09:30"],
    ["2", "잠금", "손님은 이름을 못 고친다", "손님", "옛 화면 01-02 09:30"],
]
DECISIONS = [
    ["1", "01-02", "사용자", "줄을 누르면 새 창으로 연다", "12:34", "01-02"],
    ["2", "01-02", "사용자", "사진은 서버 응답이 생기면 넣는다", "12:70", ""],
]


def row(part, frame, element, kind, item, expected, actual, verdict, evidence, at=READ_AT):
    return [part, frame, element, kind, item, expected, actual, verdict, evidence, at]


def compared(element, kind, node, **values):
    """꼭 잴 항목을 모두 맞게 채운 대조 줄들"""
    return [row("대조", "목록 표", element, kind, item.replace("_", " "), value, value, "맞음", f"노드 {node} 「{element}」 / `td`") for item, value in values.items()]


def good_rows():
    icon = compared("전체 보기", "아이콘", "12:40", 이름="share", 크기="16×16", 색="#1a2b3c", 자리="왼쪽 8 · 위 9")
    line = compared("머리 줄", "선", "12:34", 있고_없음="있음", 어느_변="아래", 굵기="1", 길이="400")
    amount = compared("금액 칸", "글자", "12:51", 글꼴="14/22 500 (본문)", 정렬="오른쪽", 색="#1a2b3c", 자리="오른쪽 380 · 첫 줄 71")
    name = compared("확인 글자", "글자", "12:55", 문구="확인", 글꼴="14/22 500", 색="#1a2b3c", 자리="왼쪽 20 · 첫 줄 71")

    return [
        *icon, *line, *amount, *name,
        row("대조", "목록 표", "머리 줄", "선", "색", "선-기본 #D0D0D0", "#d0d0d0", "맞음", "노드 12:34 「head」 / `thead`"),
        row("대조", "목록 표", "금액 칸", "글자", "꼴", "{금액}원 (예 12,340원)", "{금액}원", "맞음", "노드 12:51 / `td.amount` 실제 데이터"),
        row("대조", "목록 표", "사진", "이미지", "있고 없음", "24×24", "없음", "그대로 둠", "노드 12:70 · 결정 2 · 디자이너에게 01-02 알림"),
        row("대조", "목록 표", "주석 1-1", "주석", "주석", "누르면 새 창으로 연다", "새 창이 열림", "맞음", "노드 12:40 / `a` 실제 데이터"),
        row("대조", "목록 표", "주석 1-2", "주석", "주석", "없으면 흐리게 보인다", "배경 #eeeeee", "맞음", "노드 12:40 / `a` 바꿔 띄운 응답"),
        row("결정", "목록 표", "줄", "누르는 것", "누르면", "새 창 (결정 1)", "새 창", "맞음", "결정 1 · 노드 12:34"),
        row("동작", "폭 1024", "목록 표", "—", "넘침", "0 (기대 5)", "0", "정상", "`table`"),
        row("동작", "지우기", "지우기 버튼", "—", "누르면", "확인 창 (옛 기능 1)", "확인 창", "정상", "`button`"),
        row("동작", "손님", "이름 칸", "—", "고치기", "잠김", "잠김", "정상", "옛 기능 2 · `input`"),
    ]


def find(rows, element, item):
    return next(candidate for candidate in rows if candidate[2] == element and candidate[4] == item)


class CheckResultTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.rows = good_rows()

    def write(self, name, columns, rows):
        path = os.path.join(self.folder.name, name)

        with open(path, "w", encoding="utf-8") as target:
            target.write("\n".join("\t".join(cells) for cells in [columns, *rows]) + "\n")

        return path

    def write_raw(self, *rows, frame="목록 표"):
        """measure.js 가 낸 줄. rows: (선택자, 종류, 항목, 값)"""
        lines = [row("대조", frame, selector, kind, item, "", value, "", f"`{selector}`") for selector, kind, item, value in rows]

        return self.write_result(f"raw-{len(os.listdir(self.folder.name))}.tsv", lines)

    def write_good_raw(self):
        return self.write_raw(*[("td", cells[3], "갈래" if cells[4] == "문구" else cells[4], cells[6]) for cells in self.rows if cells[0] == "대조" and "`td`" in cells[8]],
                              ("thead", "선", "색", "#d0d0d0"))

    def write_build(self, *files, at=READ_AT):
        """measure.js 출력 하나. files 는 끝의 「# 빌드」 줄에 적힌 스크립트 이름이고, 없으면 그 줄이 없는 옛 출력이다"""
        path = self.write_result(f"raw-{len(os.listdir(self.folder.name))}.tsv", [row("대조", "다른 표", "p", "글자", "색", "", "#1a2b3c", "", "`p`", at)])

        with open(path, "a", encoding="utf-8") as target:
            target.write(f"# 빌드: {', '.join(files)}\n" if files else "")

        return path

    def write_tool(self, mark):
        """measure.js 출력 하나. mark 는 맨 끝의 「# 도구」 줄에 적힌 표시다"""
        path = self.write_build("garden/assets/main-Kp7RtWz4.js")

        with open(path, "a", encoding="utf-8") as target:
            target.write(f"# 도구: measure.js {mark}\n")

        return path

    def write_result(self, name, rows):
        return self.write(name, RESULT_COLUMNS, [[str(number), *cells] for number, cells in enumerate(rows, 1)])

    def check(self, *options, rows=None, frames=FRAMES, decisions=DECISIONS, old_features=OLD_FEATURES):
        command = [sys.executable, SCRIPT, self.write_result("result.tsv", self.rows if rows is None else rows),
                   "--decisions", self.write("decisions.tsv", DECISION_COLUMNS, decisions), *options]
        command += ["--frames", self.write("frames.tsv", FRAME_COLUMNS, frames)] if frames is not None else []
        command += ["--old-features", self.write("old-features.tsv", OLD_FEATURE_COLUMNS, old_features)] if old_features is not None else []
        result = subprocess.run(command, capture_output=True, text=True)

        return result.returncode, result.stdout + result.stderr

    def assert_fails(self, message, *options, **tables):
        code, output = self.check(*options, **tables)

        self.assertEqual(code, 1, output)
        self.assertIn(message, output)

        return output

    def test_good_table_passes(self):
        code, output = self.check()

        self.assertEqual(code, 0, output)
        self.assertIn("결과: 통과", output)
        self.assertIn("시안을 읽은 때: 01-02 10:00 ~ 01-02 10:30", output)
        self.assertNotIn("검사에 걸린 것", output)

    # 1. 대조와 동작 가운데 한쪽이 없다
    def test_missing_part(self):
        self.assert_fails("「동작」 줄이 없다", rows=[cells for cells in self.rows if cells[0] != "동작"])
        self.assert_fails("「대조」 줄이 없다", rows=[cells for cells in self.rows if cells[0] != "대조"])

    def test_skipped_behavior_needs_reason(self):
        compared_rows = [cells for cells in self.rows if cells[0] != "동작"]

        code, output = self.check("--small", rows=[*compared_rows, row("동작", "생략", "문구만 고침", "", "", "", "", "", "", "")], old_features=None)
        self.assertEqual(code, 0, output)
        self.assertIn("동작 확인 생략: 문구만 고침", output)

        self.assert_fails("「생략」 의 이유가 없다", rows=[*compared_rows, row("동작", "생략", "", "", "", "", "", "", "", "")])

    # 옛 화면에 있던 기능이 말없이 사라지지 않게 한다
    def test_old_features_are_required(self):
        self.assert_fails("옛 화면의 기능 목록이 없다", old_features=None)
        self.assertEqual(self.check("--small", old_features=None)[0], 0)

    def test_missing_old_feature(self):
        self.rows.remove(find(self.rows, "지우기 버튼", "누르면"))

        self.assertIn("옛 기능 1 「지우기 전에 확인 창을 띄운다」", self.assert_fails("옛 화면의 기능인데 「동작」 줄이 없다"))

    def test_old_feature_needs_behavior_row(self):
        find(self.rows, "지우기 버튼", "누르면")[0] = "결정"

        self.assert_fails("옛 화면의 기능인데 「동작」 줄이 없다")

    def test_screen_without_old_one(self):
        rows = [cells for cells in self.rows if "옛 기능" not in f"{cells[5]} {cells[8]}"]
        new_screen = row("동작", "옛 화면 없음", "처음 만드는 화면", "", "", "", "", "", "", "")

        code, output = self.check(rows=[*rows, new_screen], old_features=None)
        self.assertEqual(code, 0, output)
        self.assertIn("빠진 기능은 보지 않았다", output)
        self.assertIn("\n  적은 이유: 처음 만드는 화면\n", output)
        self.assertNotIn("빠진 기능은 보지 않았다", self.check()[1])
        self.assertNotIn("빠진 기능은 보지 않았다", self.check("--small", old_features=None)[1])

        new_screen[2] = ""
        self.assert_fails("이유가 없다", rows=[*rows, new_screen], old_features=None)
        new_screen[2] = "처음 만드는 화면"
        self.assert_fails("「동작」 줄이 없다", rows=[*[cells for cells in rows if cells[0] != "동작"], new_screen], old_features=None)

    # 2. 색인의 프레임 · 주석, 결정 목록의 항목에 줄이 없다
    def test_missing_frame(self):
        self.assert_fails("색인의 프레임인데 줄이 없다", frames=[*FRAMES, ["프레임", "빈 목록", "노드 12:90", "", "", "3", "", READ_AT]])

    def test_same_frame_name_twice(self):
        self.assert_fails("색인에 이름이 같은 프레임이 있다", frames=[*FRAMES, ["프레임", "목록 표", "노드 12:90", "", "", "5", "", READ_AT]])

    def test_missing_note(self):
        self.assert_fails("색인의 주석 항목인데 줄이 없다", frames=[*FRAMES, ["주석", "목록 표 · 주석 2", "노드 12:40", "있으면 진하게 보인다", "", "", "", ""]])

    def test_note_item_must_keep_original_words(self):
        summary = find(self.rows, "주석 1-2", "주석")
        summary[5] = "없을 때 모양"
        self.assertIn("목록 표 · 주석 1-2 (노드 12:40) 「없으면 흐리게 보인다」", self.assert_fails("색인의 주석 항목인데 줄이 없다"))

        summary[5:7] = ["없으면  흐리게 보인다", "흐리지 않음"]
        self.assertEqual(self.check()[0], 0)

        summary[8] = "노드 12:41"
        self.assert_fails("색인의 주석 항목인데 줄이 없다")

    def test_missing_decision(self):
        self.assert_fails("결정 목록의 항목인데 줄이 없다", decisions=[*DECISIONS, ["3", "01-02", "사용자", "이름을 줄인다", "12:51", "01-02"]])

    def test_index_is_required_unless_small(self):
        self.assert_fails("프레임 색인이 없거나 비었다", frames=None)

        code, output = self.check("--small", frames=None)
        self.assertEqual(code, 0, output)
        self.assertIn("작은 수정으로 검사", output)

    # 3. 요소 수가 색인의 레이어 수와 다르다
    def test_element_count(self):
        frame = [*FRAMES[0][:5], "6", *FRAMES[0][6:]]

        self.assert_fails("목록 표: 표 5 · 색인 6", frames=[frame, *FRAMES[1:]])

    def test_screen_only_element_is_not_counted(self):
        extra = row("대조", "목록 표", "도움말", "누르는 것", "있고 없음", "없음", "있음", "그대로 둠", "노드 12:30 안에 없음 · 결정 1")
        code, output = self.check(rows=[*self.rows, extra])

        self.assertEqual(code, 0, output)

    def test_pressable_place_is_not_counted(self):
        extra = [row("대조", "목록 표", "감싼 링크", "누르는 자리", item, value, value, "맞음", "노드 12:30 · 결정 1") for item, value in (("누르면", "새 창"), ("올렸을 때", "바뀌지 않음"))]
        code, output = self.check(rows=[*self.rows, *extra])

        self.assertEqual(code, 0, output)

    # 4. 꼭 잴 항목이 빠졌다
    def test_missing_item(self):
        self.rows.remove(find(self.rows, "전체 보기", "이름"))

        self.assertIn("「전체 보기」 아이콘: 이름", self.assert_fails("꼭 잴 항목이 빠졌다"))

    def test_optional_item_may_be_absent(self):
        self.rows += compared("빈 판", "상자", "12:60", 크기="20×20", 모서리="4", 그림자="없음", 배경="#eeeeee")
        frames = [[*FRAMES[0][:5], "6", *FRAMES[0][6:]], *FRAMES[1:]]
        code, output = self.check(frames=frames)
        self.assertEqual(code, 0, output)

        self.rows.remove(find(self.rows, "빈 판", "배경"))
        self.assertIn("「빈 판」 상자: 배경", self.assert_fails("꼭 잴 항목이 빠졌다", frames=frames))

    def test_state_suffix_counts_as_item(self):
        find(self.rows, "전체 보기", "색")[4] = "색 (못 누름)"

        self.assertEqual(self.check()[0], 0)

    def test_unknown_kind(self):
        find(self.rows, "사진", "있고 없음")[3] = "그림"

        self.assert_fails("모르는 종류다")

    # 5. 값 · 노드 번호 · 읽은 때가 없거나, 근거가 될 수 없는 것뿐이거나, 두 값이 다른데 맞음이다
    def test_missing_value(self):
        for value in ("", "같음", "—"):
            with self.subTest(value=value):
                find(self.rows, "전체 보기", "크기")[6] = value
                self.assert_fails("잰 값이 없다")

    def test_missing_node(self):
        find(self.rows, "전체 보기", "크기")[8] = "`svg`"

        self.assert_fails("근거에 노드 번호가 없다")

    def test_weak_source(self):
        for source in ("명세 3절", "브리프", "PR 설명", "Button.tsx:12", "캡처로 봄"):
            with self.subTest(source=source):
                find(self.rows, "전체 보기", "크기")[8] = source
                self.assert_fails("캡처뿐이다")

    def test_missing_time(self):
        find(self.rows, "전체 보기", "크기")[9] = ""

        self.assert_fails("읽은 때가 없다")

    def test_different_values_marked_same(self):
        cases = [("크기", "16×17"), ("이름", "arrow"), ("색", "#1a2b3d"), ("색", "#1a2b3c@0.5")]

        for item, value in cases:
            with self.subTest(item=item, value=value):
                self.rows = good_rows()
                find(self.rows, "전체 보기", item)[6] = value
                self.assert_fails("두 값이 다른데 「맞음」")

    def test_rounding_and_notation_are_same(self):
        find(self.rows, "전체 보기", "크기")[6] = "15.6px × 16.3px"
        find(self.rows, "전체 보기", "색")[5:7] = ["글자-기본 #1a2b3c", "#1A2B3C"]
        find(self.rows, "확인 글자", "자리")[5:7] = ["왼쪽 20 · 첫 줄 71 (Figma 는 21)", "왼쪽 20.6 · 첫 줄 70.3"]
        self.assertEqual(self.check()[0], 0)

        find(self.rows, "확인 글자", "자리")[6] = "왼쪽 21 · 첫 줄 71"
        self.assert_fails("두 값이 다른데 「맞음」")

    def test_small_difference_counts_outside_size(self):
        find(self.rows, "머리 줄", "굵기")[6] = "0.5"

        self.assert_fails("두 값이 다른데 「맞음」")

    # 안 적힌 자간은 0 이다. 반올림해서 생기는 0.05px 까지의 차이는 같다고 본다
    def test_letter_spacing(self):
        font = find(self.rows, "확인 글자", "글꼴")

        for expected, actual, is_same in ((", 자간 -0.2", "", False), ("", ", 자간 0.1", False), (", 자간 -0.2", ", 자간 -0.15", True), (", 자간 -0.04", "", True)):
            with self.subTest(expected=expected, actual=actual):
                font[5:7] = [f"14/22 500 (본문, 가나체{expected})", f"14/22 500 (가나체{actual})"]
                code, output = self.check()
                self.assertEqual((code, "두 값이 다른데 「맞음」 이다" in output), (0, False) if is_same else (1, True), output)

    # 시안의 칸막이 도형을 화면이 한 변의 테두리로 그렸으면 자리까지 견준 때만 「맞음」 이다
    def test_shape_drawn_as_edge(self):
        side = find(self.rows, "머리 줄", "어느 변")
        place = row("대조", "목록 표", "머리 줄", "선", "자리", "왼쪽 0 · 위 40", "왼쪽 0 · 위 40", "맞음", "노드 12:34 「머리 줄」 / `td`")
        side[5:7] = ["가로", "아래"]
        self.assert_fails("꼭 잴 항목이 빠졌다")

        self.rows.append(place)
        code, output = self.check()
        self.assertEqual(code, 0, output)

        for values in (["가로", "왼쪽"], ["아래", "가로"], ["가로", "네 변"]):
            with self.subTest(values=values):
                side[5:7] = values
                self.assert_fails("두 값이 다른데 「맞음」")

    # 시안의 글꼴 값에 덧붙인 % 줄 높이는 토큰 이름이 아니다
    def test_percent_line_height_is_not_token(self):
        font = find(self.rows, "확인 글자", "글꼴")
        font[5:7] = ["14/22 500 (가나체)"] * 2
        raw = self.write_good_raw()
        font[5] = "14/22 500 (가나체, 줄 높이 157%)"
        code, output = self.check("--raw", raw)

        self.assertEqual(code, 0, output)

    def test_letter_spacing_differs_from_raw(self):
        font = find(self.rows, "확인 글자", "글꼴")
        font[5:7] = ["14/22 500 (가나체)"] * 2
        raw = self.write_good_raw()
        font[5:7] = ["14/22 500 (본문, 가나체, 자간 -0.2)", "14/22 500 (가나체, 자간 -0.2)"]

        # 원본에는 「14/22 500 (본문)」 인 금액 칸도 있으나 자간은 둘 다 없다
        self.assert_fails("화면 값이 원본 (--raw) 과 다르다", "--raw", raw)

    # 화면 값이 measure.js 가 낸 값 그대로인가
    def test_raw_values_pass(self):
        code, output = self.check("--raw", self.write_good_raw())
        self.assertEqual(code, 0, output)
        self.assertIn("사람이 적음 (주석) 2", output)
        self.assertNotIn("원본 출력과 견주지 않았다", output)

        code, output = self.check()
        self.assertEqual(code, 0, output)
        self.assertIn("화면 값을 원본 출력과 견주지 않았다", output)

    def test_design_value_copied_to_screen(self):
        self.rows += compared("고른 칸", "상자", "12:60", 크기="20×20", 모서리="4", 그림자="없음", 배경="#ffffff")
        for cells in self.rows[-4:]:
            cells[8] = "노드 12:60 / `div > button`"
        frames = [[*FRAMES[0][:5], "6", *FRAMES[0][6:]], *FRAMES[1:]]
        raw = self.write_raw(*[("div > button", "상자", item, value) for item, value in (("크기", "20×20"), ("모서리", "4"), ("그림자", "없음"), ("배경", "없음"))])
        output = self.assert_fails("화면 값이 원본 (--raw) 과 다르다", "--raw", self.write_good_raw(), raw, frames=frames)

        self.assertIn("원본 없음 → 표 #ffffff", output)
        self.assertIn("원본과 다름 1", output)

    def test_design_name_in_screen_value(self):
        for element, item, values in (("전체 보기", "색", ["#1a2b3c (글자-기본)"] * 2), ("확인 글자", "글꼴", ["14/22 500 (본문, 가나체)"] * 2)):
            with self.subTest(item=item):
                self.rows = good_rows()
                find(self.rows, element, item)[5:7] = values
                self.assert_fails("화면 값에 시안의 토큰 이름이 있다")

        self.rows = good_rows()
        find(self.rows, "확인 글자", "글꼴")[5:7] = ["14/22 500 (본문, 가나체, 자간 -0.1)", "14/22 500 (가나체, 자간 -0.1)"]
        self.assertEqual(self.check()[0], 0)

    def test_value_read_by_hand(self):
        raw = self.write_good_raw()
        target = find(self.rows, "전체 보기", "색")
        target[8] = "노드 12:40 · 손으로 읽음"
        self.assert_fails("근거의 선택자가 없거나", "--raw", raw)

        target[8] = "노드 12:40 · 손으로 읽음 — 개발자 도구의 계산된 스타일"
        code, output = self.check("--raw", raw)
        self.assertEqual(code, 0, output)
        self.assertIn("손으로 읽음 1", output)

    def test_raw_needs_same_frame(self):
        self.assert_fails("원본 (--raw) 에 그 이름의 프레임이 없다", "--raw", self.write_raw(("td", "글자", "색", "#1a2b3c"), frame="다른 표"))

    def test_moved_place(self):
        raw = self.write_raw(("td", "글자", "자리", "왼쪽 -4 · 가운데 21 · 오른쪽 46 · 첫 줄 251"), ("td", "상자", "자리", "왼쪽 0 · 가운데 9 · 오른쪽 18 · 위 0"), frame="다른 표")
        place = row("대조", "다른 표", "글", "글자", "자리", "왼쪽 20 · 목록 아래 첫 줄 31", "왼쪽 20 · 목록 아래 첫 줄 31", "맞음", "노드 12:61 / `td` · 자리를 24,-220 옮김")
        self.rows.append(place)
        self.assertNotIn("다른 표 · 「글」 글자 자리", self.check("--raw", self.write_good_raw(), raw)[1])
        self.assertNotIn("화면 값이 원본", self.check("--raw", self.write_good_raw(), raw)[1])

        place[6] = "왼쪽 21 · 목록 아래 첫 줄 31"
        self.assert_fails("화면 값이 원본 (--raw) 과 다르다", "--raw", self.write_good_raw(), raw)

    def test_list_count_without_heading(self):
        raw = self.write_raw(("ul", "목록", "건수", "5"), frame="다른 표")
        count = row("대조", "다른 표", "줄 묶음", "목록", "건수", "4", "4", "맞음", "노드 12:62 / `ul` · 위 1줄은 목록이 아님")
        self.rows.append(count)
        self.assertNotIn("화면 값이 원본", self.check("--raw", self.write_good_raw(), raw)[1])

        count[5:7] = ["5", "3"]
        self.assert_fails("화면 값이 원본 (--raw) 과 다르다", "--raw", self.write_good_raw(), raw)

    def test_build_changed_while_measuring_is_notice(self):
        before = self.write_build("garden/assets/main-Kp7RtWz4.js")
        after = self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)

        # 준 순서가 아니라 잰 순서로 본다
        code, output = self.check("--raw", after, self.write_good_raw(), before)
        self.assertEqual(code, 0, output)
        self.assertIn("재는 도중에 빌드가 바뀌었다", output)
        self.assertIn(f"{os.path.basename(after)} ({LATER}) 부터 garden/assets/main: Kp7RtWz4 → Hn5YcLe-", output)

    def test_same_or_unknown_build_is_silent(self):
        same = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Kp7RtWz4.js", "desk/app.5e1d7c9a.js", at=LATER)]
        # 같은 이름의 조각이 여럿이면 연 창마다 일부만 나온다
        pieces = [self.write_build("desk/index-Tq8VbJs2.js", "desk/index-B3xK9aQz.js"), self.write_build("desk/index-Tq8VbJs2.js", "desk/index-Zk81mPqe.js", at=LATER)]
        unknown = [self.write_build("알 수 없음 — 스크립트 이름에 빌드마다 바뀌는 글자가 없다"), self.write_build()]

        for name, outputs in (("같은 빌드", same), ("여럿인 조각", pieces), ("모르는 빌드 · 옛 출력", unknown)):
            with self.subTest(name=name):
                code, output = self.check("--raw", self.write_good_raw(), *outputs)
                self.assertEqual(code, 0, output)
                self.assertNotIn("빌드가 바뀌었다", output)

    # 다른 앱만 새로 배포된 것은 재는 앱을 고르면 나오지 않는다
    def test_app_narrows_build_check(self):
        others = [self.write_build("garden/assets/main-Kp7RtWz4.js", "desk/assets/index-Tq8VbJs2.js"), self.write_build("garden/assets/main-Kp7RtWz4.js", "desk/assets/index-Zk81mPqe.js", at=LATER)]
        raw = ["--raw", self.write_good_raw(), *others]

        self.assertIn("부터 desk/assets/index: Tq8VbJs2 → Zk81mPqe", self.check(*raw)[1])
        self.assertIn("부터 desk/assets/index: Tq8VbJs2 → Zk81mPqe", self.check(*raw, "--app", "desk")[1])

        code, output = self.check(*raw, "--app", "garden")
        self.assertEqual(code, 0, output)
        self.assertNotIn("빌드가 바뀌었다", output)
        self.assertNotIn("--app", output)

    def test_app_not_found_is_notice(self):
        found = self.write_build("garden/assets/main-Kp7RtWz4.js")
        missing = self.write_build("desk/assets/index-Tq8VbJs2.js")
        raw = ["--raw", self.write_good_raw(), found, missing]

        code, output = self.check(*raw, "--app", "attic")
        self.assertEqual(code, 0, output)
        self.assertRegex(output, r"--app 「attic」 이 든 스크립트가 「# 빌드」 줄에 하나도 없어 .*\n  desk/assets/index\n  garden/assets/main\n")

        code, output = self.check(*raw, "--app", "garden")
        self.assertEqual(code, 0, output)
        self.assertIn(f"--app 「garden」 이 든 스크립트가 없는 출력 1개는 빌드를 견주지 않았다\n  {os.path.basename(missing)}\n", output)

        self.assertIn("하나도 없어", self.check("--raw", self.write_good_raw(), "--app", "garden")[1])

    def write_rows_at(self, at, **exceptions):
        """모든 줄의 읽은 때를 at 으로 둔다. exceptions 는 줄 번호 → 다른 때다 (`_3="01-01 08:00"`)"""
        for number, cells in enumerate(self.rows, 1):
            cells[9] = exceptions.get(f"_{number}", at)

    # 앞 빌드에서 잰 줄도 「맞음」 으로 세므로 몇 줄인지 알린다. 다시 잴지는 사람이 정하므로 막지 않는다
    def test_rows_of_earlier_build_are_notice(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        kept = next(number for number, cells in enumerate(self.rows, 1) if cells[7] == "그대로 둠")
        # 해를 적은 줄과 안 적은 줄이 섞여도 이른 줄부터 나온다. 새 빌드를 처음 본 때에 잰 줄과 「그대로 둠」 은 세지 않는다
        self.write_rows_at(LATER, _2="01-02 10:06", _5="2026-01-01 08:00", _7="01-03 08:59", **{f"_{kept}": READ_AT})

        code, output = self.check("--raw", self.write_good_raw(), *builds)
        self.assertEqual(code, 0, output)
        self.assertRegex(output, rf"알림: 앞 빌드에서, .* 잰 「맞음」 · 「정상」 줄이 3개다 \(가장 이른 때 2026-01-01 08:00\).*\n  빌드를 적기 전 1줄: 줄 5\n  {READ_AT} 부터 본 빌드 2줄: 줄 2, 7\n")

    def test_rows_of_current_build_are_silent(self):
        changed = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        # 나중에야 불러온 스크립트는 바뀐 것이 아니다
        loaded_late = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Kp7RtWz4.js", "attic/assets/main-Bc4XnRw7.js", at=LATER)]

        for name, outputs, at in (("모두 새 빌드", changed, LATER), ("늦게 불러옴", loaded_late, READ_AT)):
            with self.subTest(name=name):
                self.write_rows_at(at)
                code, output = self.check("--raw", self.write_good_raw(), *outputs)
                self.assertEqual(code, 0, output)
                self.assertNotIn("앞 빌드에서,", output)

    # 되돌린 배포 — 지금과 같은 빌드에서 잰 줄은 앞서 쟀어도 다시 잴 것이 아니다
    def test_build_that_came_back_is_current(self):
        builds = [self.write_build(f"garden/assets/main-{mark}.js", at=at) for mark, at in (("Kp7RtWz4", "01-02 10:00"), ("Hn5YcLe-", "01-02 11:00"), ("Kp7RtWz4", "01-02 12:00"))]
        self.write_rows_at("01-02 10:30", _4="01-02 11:30", _6="01-02 12:30")

        self.assertRegex(self.check("--raw", self.write_good_raw(), *builds)[1], r"줄이 1개다 \(가장 이른 때 01-02 11:30\).*\n  01-02 11:00 부터 본 빌드 1줄: 줄 4\n")

    # 같은 분에 두 빌드가 보이면 어느 쪽에서 잰 줄인지 알 수 없어 세지 않는다
    def test_two_builds_in_one_minute(self):
        builds = [self.write_build(f"garden/assets/main-{mark}.js", at=at) for mark, at in (("Hn5YcLe-", READ_AT), ("Kp7RtWz4", READ_AT), ("Hn5YcLe-", LATER))]

        self.assertNotIn("앞 빌드에서,", self.check("--raw", self.write_good_raw(), *builds)[1])

    def test_rows_before_first_build_record(self):
        self.write_rows_at(LATER, _3="01-01 08:00")

        output = self.check("--raw", self.write_good_raw(), self.write_build("garden/assets/main-Kp7RtWz4.js"))[1]
        self.assertRegex(output, r"또는 빌드를 적기 전에 잰 .* 줄이 1개다 .*\n  빌드를 적기 전 1줄: 줄 3\n")

    # 빌드를 모르면 지어내지 않는다. 화면을 잰 때의 범위로 본다
    def test_rows_without_known_build(self):
        self.write_rows_at(LATER, _3="2026-01-01 08:00")
        unknown = [self.write_build("알 수 없음 — 스크립트 이름에 빌드마다 바뀌는 글자가 없다"), self.write_build()]

        for options in ([], ["--raw", self.write_good_raw()], ["--raw", self.write_good_raw(), *unknown]):
            with self.subTest(options=len(options)):
                code, output = self.check(*options)
                self.assertEqual(code, 0, output)
                self.assertNotIn("앞 빌드에서,", output)
                self.assertIn(f"화면을 잰 때: 2026-01-01 08:00 ~ {LATER}", output)

    def test_app_narrows_earlier_build_rows(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js", "desk/assets/index-Tq8VbJs2.js", at="01-02 10:00"),
                  self.write_build("garden/assets/main-Kp7RtWz4.js", "desk/assets/index-Zk81mPqe.js", at=LATER)]
        raw = ["--raw", self.write_good_raw(), *builds]
        self.write_rows_at(LATER, _1=READ_AT, _2=READ_AT)

        self.assertIn("줄이 2개다", self.check(*raw)[1])
        self.assertIn("줄이 2개다", self.check(*raw, "--app", "desk")[1])

        code, output = self.check(*raw, "--app", "garden")
        self.assertEqual(code, 0, output)
        self.assertNotIn("앞 빌드에서,", output)

    def write_evidence(self, **notes):
        """줄의 근거 끝에 글을 더한다 (`_3="빌드 main-Kp7RtWz4.js"`)"""
        for number, note in notes.items():
            self.rows[int(number[1:]) - 1][8] += f" · {note}"

    # 재는 도중에 빌드가 바뀌면 새 빌드의 「# 빌드」 줄보다 앞서 잰 줄도 새 빌드일 수 있다. 근거에 적힌 이름이 읽은 때보다 앞선다
    def test_build_written_in_evidence_comes_first(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        self.write_rows_at("01-02 18:00", _4=LATER)
        self.write_evidence(**{f"_{number}": "빌드 main-Hn5YcLe-.js" for number in range(1, len(self.rows) + 1) if number not in (2, 4, 5)},
                            _2="빌드 main-Kp7RtWz4.js 에서 봄", _4="빌드 https://example.com/garden/assets/main-Kp7RtWz4.js")

        code, output = self.check("--raw", self.write_good_raw(), *builds)
        self.assertEqual(code, 0, output)
        self.assertRegex(output, rf"줄이 3개다 \(가장 이른 때 01-02 18:00\)\. 이 가운데 1줄은 근거에 빌드 이름이 없어 읽은 때로 추정했다\. .*\n  {READ_AT} 부터 본 빌드 3줄: 줄 2, 5, 4\n")

    def test_every_build_is_written_in_evidence(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        self.write_rows_at(LATER)
        self.write_evidence(_2="빌드 main-Kp7RtWz4.js")

        output = self.check("--raw", self.write_good_raw(), *builds)[1]
        self.assertIn("줄이 1개다", output)
        self.assertNotIn("추정했다", output)

    # 여러 빌드에서 본 줄은 하나라도 지금 빌드면 세지 않고, 모두 앞 빌드면 가장 늦게 본 빌드에 넣는다
    def test_many_builds_in_evidence(self):
        builds = [self.write_build(f"garden/assets/main-{mark}.js", at=at) for mark, at in (("Kp7RtWz4", "01-02 10:00"), ("Zk81mPqe", "01-02 11:00"), ("Hn5YcLe-", LATER))]
        self.write_rows_at(LATER)
        self.write_evidence(_2="앞 빌드 main-Kp7RtWz4.js 에서 본 뒤 main-Hn5YcLe-.js 에서 다시 봄", _3="빌드 main-Hn5YcLe-.js · 앞 빌드 main-Kp7RtWz4.js 와 같음",
                            _4="빌드 main-Zk81mPqe.js · 앞 빌드 main-Kp7RtWz4.js 와 같음", _5="빌드 main-Bc4XnRw7.js · main-Tq8VbJs2.js 에서도 같음")

        output = self.check("--raw", self.write_good_raw(), *builds)[1]
        self.assertRegex(output, r"줄이 2개다 .*\n  01-02 11:00 부터 본 빌드 1줄: 줄 4\n  근거에 적힌 빌드 main-Tq8VbJs2\.js 1줄: 줄 5\n")

    # 「# 빌드」 줄을 통째로 옮겨 적으면 바뀌지 않은 스크립트의 이름도 함께 적힌다. 스크립트마다 본다
    def test_whole_build_line_in_evidence(self):
        before, after = ("garden/assets/main-Kp7RtWz4.js", "garden/assets/vendor-Tq8VbJs2.js"), ("garden/assets/main-Hn5YcLe-.js", "garden/assets/vendor-Tq8VbJs2.js")
        builds = [self.write_build(*before), self.write_build(*after, at=LATER)]
        self.write_rows_at(LATER)
        self.write_evidence(_2=f"빌드 {', '.join(before)}", _3=f"빌드 {', '.join(after)}", _4=f"빌드 {', '.join(before)} · main-Hn5YcLe-.js 에서 다시 봄")

        self.assertRegex(self.check("--raw", self.write_good_raw(), *builds)[1], rf"줄이 1개다 .*\n  {READ_AT} 부터 본 빌드 1줄: 줄 2\n")

    # 「# 빌드」 줄이 없던 때의 빌드도 이름이 다르면 앞 빌드다. 어느 빌드인지 알므로 「빌드를 적기 전」 이 아니라 그 이름으로 묶는다
    def test_build_only_in_evidence(self):
        self.write_rows_at(LATER, _2="01-01 08:00", _3="01-01 08:00", _4="01-01 08:00")
        self.write_evidence(_2="빌드 main-Zk81mPqe.js", _3="빌드 garden/assets/main-Zk81mPqe.js", _5="빌드 main-Zk81mPqe.js")

        output = self.check("--raw", self.write_good_raw(), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER))[1]
        self.assertRegex(output, r"줄이 4개다 .*\n  근거에 적힌 빌드 main-Zk81mPqe\.js 3줄: 줄 2, 3, 5\n  빌드를 적기 전 1줄: 줄 4\n")

    # 「# 빌드」 줄에 없는 스크립트와 고르지 않은 앱의 이름으로는 정하지 않고 읽은 때로 본다
    def test_other_script_in_evidence(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js", "desk/assets/main-Tq8VbJs2.js"),
                  self.write_build("garden/assets/main-Hn5YcLe-.js", "desk/assets/main-Tq8VbJs2.js", at=LATER)]
        raw = ["--raw", self.write_good_raw(), *builds]
        self.write_rows_at(LATER, _2=READ_AT)
        self.write_evidence(_2="빌드 main-Tq8VbJs2.js", _3="빌드 attic-Zk81mPqe.js · measure.js", _4="빌드 desk/assets/main-Zk81mPqe.js")

        self.assertRegex(self.check(*raw, "--app", "garden")[1], rf"줄이 1개다 .* 이 가운데 1줄은 .*\n  {READ_AT} 부터 본 빌드 1줄: 줄 2\n")
        # 앱을 고르지 않으면 다른 앱의 이름도 쓴다
        self.assertRegex(self.check(*raw)[1], r"줄이 1개다 .*\n  근거에 적힌 빌드 main-Zk81mPqe\.js 1줄: 줄 4\n")

    # 앞 빌드의 기록으로 닫았다고 적은 줄은 때나 이름이 지금 빌드여도, 빌드를 몰라도 앞 빌드다
    def test_rows_closed_with_earlier_record(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        self.write_rows_at(LATER, _2=READ_AT)
        self.write_evidence(_2=f"앞 빌드에서 봄 — {READ_AT}", _3=f"앞 빌드에서 봄 — {READ_AT} · 지금 빌드 main-Hn5YcLe-.js", _4="앞 빌드에서 봄 — 때를 모름 · 빌드 main-Kp7RtWz4.js",
                            _5="고침 확인 (앞 빌드에서는 안 보였음)")

        output = self.check("--raw", self.write_good_raw(), *builds)[1]
        self.assertRegex(output, rf"줄이 3개다 .*\n  {READ_AT} 부터 본 빌드 2줄: 줄 2, 4\n  근거에 「앞 빌드에서 봄」 이라고 적은 1줄: 줄 3\n")
        self.assertNotIn("추정했다", output)

        self.assertRegex(self.check("--raw", self.write_good_raw())[1], r"줄이 3개다 .*\n  근거에 「앞 빌드에서 봄」 이라고 적은 3줄: 줄 2, 3, 4\n")

    # 읽은 때가 없어도 이름으로 정한다
    def test_build_in_evidence_without_time(self):
        pressed = next(number for number, cells in enumerate(self.rows, 1) if cells[0] == "동작" and cells[7] == "정상")
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        self.write_rows_at(LATER, **{f"_{pressed}": ""})
        self.assertNotIn("앞 빌드에서,", self.check("--raw", self.write_good_raw(), *builds)[1])

        self.write_evidence(**{f"_{pressed}": "빌드 main-Kp7RtWz4.js"})
        self.assertRegex(self.check("--raw", self.write_good_raw(), *builds)[1], rf"줄이 1개다 \(가장 이른 때 적지 않음\).*\n  {READ_AT} 부터 본 빌드 1줄: 줄 {pressed}\n")

    def test_many_earlier_build_rows_are_shortened(self):
        builds = [self.write_build("garden/assets/main-Kp7RtWz4.js"), self.write_build("garden/assets/main-Hn5YcLe-.js", at=LATER)]
        self.rows += [row("동작", f"폭 {width}", "목록 표", "—", "넘침", "0 (기대 5)", "0", "정상", "`table`") for width in range(1000, 1010)]
        raw = ["--raw", self.write_good_raw(), *builds]
        count = sum(cells[7] in ("맞음", "정상") for cells in self.rows)

        self.assertRegex(self.check(*raw)[1], rf"줄이 {count}개다 .*\n  {READ_AT} 부터 본 빌드 {count}줄: 줄 1, 2, .* … 외 {count - 20}줄 \(--all\)\n")
        self.assertRegex(self.check(*raw, "--all")[1], rf"줄이 {count}개다 .*\n  {READ_AT} 부터 본 빌드 {count}줄: 줄 1, 2, .*, {len(self.rows)}\n")

    def test_measured_with_other_tool_is_notice(self):
        other = self.write_tool("00000000")
        code, output = self.check("--raw", self.write_good_raw(), other)

        self.assertEqual(code, 0, output)
        self.assertIn("지금 판이 아닌 measure.js 로 잰 출력 1개", output)

        own_mark = re.search(rf"{os.path.basename(other)} \({READ_AT}\): 00000000 \(지금 판 ([0-9a-f]{{8}})\)", output).group(1)
        self.assertNotIn("지금 판", self.check("--raw", self.write_good_raw(), self.write_tool(own_mark), self.write_build())[1])

    def test_full_size_capture_is_not_evidence_for_icon(self):
        target = find(self.rows, "전체 보기", "색")
        target[8] = "노드 12:40 · 양쪽 캡처로 봄"
        self.assert_fails("전체 크기 캡처로 봤다")

        target[8] = "노드 12:40 · 같은 자리를 확대한 캡처"
        self.assertEqual(self.check()[0], 0)

    def test_value_absent_in_design_needs_peer(self):
        target = find(self.rows, "확인 글자", "색")
        target[5:7] = ["시안에 없음", "배경 8%"]
        target[8] = "노드 12:40"
        self.assert_fails("견준 같은 화면의 요소")

        target[8] = "노드 12:40 · 같은 화면 「메뉴 항목」 (노드 12:80) 과 같음"
        self.assertEqual(self.check()[0], 0)

    # 시안이 없다는 말은 파일 전체에서 찾아본 뒤에 적는다
    def test_no_design_needs_search(self):
        window = row("동작", "지우기 · 확인 창", "확인 창", "—", "모양", "시안 없음", "제목과 버튼 둘", "물음", "`dialog`")
        self.rows.append(window)
        self.assertIn("결과: 불통과", self.assert_fails("「시안 없음」 인데 무엇을 찾아봤는지 없다"))

        window[8] = "`dialog` · 찾아본 곳 — 목록 · 상세 구역과 부품 페이지를 「지우기」 · 「삭제」 로"
        self.assert_fails("결과: 답 대기")

    def test_no_design_in_other_words_is_notice(self):
        window = find(self.rows, "지우기 버튼", "누르면")
        window[8] = "`button` · 실패 글은 시안이 없음"
        code, output = self.check()
        self.assertEqual(code, 0, output)
        self.assertIn("시안이 없다고 적은 듯한 줄 1개", output)

        for evidence in ("`button` · 시안에 없는 폭", "`button` · 노드 12:30 안에 없음", "`button` · 시안이 없음, 찾아본 곳 — 모든 페이지를 「지우기」 로"):
            with self.subTest(evidence=evidence):
                window[8] = evidence
                self.assertNotIn("적은 듯한", self.check()[1])

    # 큰 프레임 안에 든 창이 색인에서 빠지면 알린다
    def test_unseen_inner_window_is_notice(self):
        notices = [[f"# 안에 든 창: 노드 {node} 「{title}」 300×120 — 프레임 「큰 화면」"] for node, title in (("12:80", "지울까요?"), ("12:40", "전체 보기"), ("12:30", "목록"))]
        code, output = self.check(frames=[*FRAMES, *notices])

        self.assertEqual(code, 0, output)
        self.assertIn("큰 프레임 안에 든 창 1개가", output)
        self.assertIn("노드 12:80 「지울까요?」", output)

    def write_copy(self, *more):
        """색인의 목록 표 (안에 창 하나) 와 색인에 없는 화면 하나가 든 시안 복사본. more 는 더할 레이어"""
        path = os.path.join(self.folder.name, "copy.html")
        nodes = [
            *make_nodes()[:3],
            node("12:30", "0:1", "a", "FRAME", "목록 표", (1000, 800), fillPaints=[paint("eeeeee")]),
            *card("12:40", "12:30", "a", "줄", "전체 보기", (20, 20), annotations=[{"label": "<p>누르면 새 창으로 연다</p>"}]),
            *card("12:80", "12:30", "b", "Modal", "지울까요?", (30, 30), effects=[shadow("000000", y=2, blur=4.0, alpha=0.1)]),
            node("13:1", "0:1", "b", "FRAME", "빈 화면", (1000, 800), fillPaints=[paint("eeeeee")]),
            *card("13:2", "13:1", "a", "안내", "아직 없어요", (20, 20), annotations=[{"label": "<p>처음에만 보인다</p>"}]),
            *more,
        ]

        with open(path, "w", encoding="utf-8") as target:
            target.write(pack_copy(nodes))

        return path

    # 색인에 올리지 않은 시안은 그 색인만 보아서는 드러나지 않는다
    @unittest.skipUnless(NODE, "node 없음")
    def test_design_missing_from_index(self):
        copy = self.write_copy()
        output = self.assert_fails("색인에 없거나 일부만 잰 시안이 있다", "--copy", copy)

        for expected in ("빠진 프레임 · 빈 화면", "노드 13:1", "빠진 창 · 목록 표 · Modal", "빠진 주석 · 빈 화면", "처음에만 보인다"):
            self.assertIn(expected, output)

        window = row("대조", "목록 표", "확인 창", "글자", "문구", "지울까요?", "지울까요?", "맞음", "노드 12:80 / `td`")
        self.assertNotIn("빠진 창", self.check("--copy", copy, rows=[*self.rows, window])[1])

    @unittest.skipUnless(NODE, "node 없음")
    def test_design_in_other_index_or_left_out(self):
        copy = self.write_copy()
        others = [["프레임", "빈 화면", "노드 13:1", "", "", "3", "", "01-02 10:00"], ["주석", "빈 화면 · 주석 1-1", "노드 13:2", "처음에만 보인다", "", "", "", "01-02 10:00"]]
        window = ["프레임", "목록 표 · 확인 창", "노드 12:80", "", "", "2", "", "01-02 10:00"]
        other = self.write("other.tsv", FRAME_COLUMNS, [*others, window])
        code, output = self.check("--copy", copy, "--other-frames", other)

        self.assertEqual(code, 0, output)
        self.assertNotIn("시안 전체와 견주지 않았다", output)

        code, output = self.check("--copy", copy, frames=[*FRAMES, ["# 대조하지 않음 — 다음 배포에 넣는다: 노드 12:80 · 13:1 · 주석 13:2"]])
        self.assertEqual(code, 0, output)
        self.assertIn("대조하지 않기로 한 시안", output)
        self.assertIn("다음 배포에 넣는다: 노드 12:80 · 13:1 · 주석 13:2", output)

    @unittest.skipUnless(NODE, "node 없음")
    def test_partly_measured_frame_in_other_index(self):
        copy = self.write_copy(*[entry for number in range(6) for entry in card(f"13:{10 + number * 2}", "13:1", "b", f"줄 {number}", f"줄 {number}", (20, 300 + number))])
        line = ["프레임", "빈 화면", "노드 13:1", "첫 줄만", "", "3", "", "01-02 10:00"]
        note = ["주석", "빈 화면 · 주석 1-1", "노드 13:2", "처음에만 보인다", "", "", "", "01-02 10:00"]
        output = self.assert_fails("일부만 잰 프레임 · 빈 화면", "--copy", copy, "--other-frames", self.write("other.tsv", FRAME_COLUMNS, [line, note]))
        self.assertIn("색인 3 · 시안 15", output)

    def test_without_copy_is_notice(self):
        message = "색인을 시안 전체와 견주지 않았다"
        code, output = self.check()

        self.assertEqual(code, 0, output)
        self.assertIn(message, output)
        self.assertNotIn(message, self.check("--small")[1])
        self.assertEqual(self.check("--small", "--copy", "copy.html", frames=None)[0], 2)

    def test_same_captures_are_notice(self):
        folder = os.path.join(self.folder.name, "captures")
        os.makedirs(folder)

        for name, content in (("시안.png", b"1"), ("화면.png", b"2"), ("화면-좁은-폭.png", b"2"), ("기록.txt", b"2")):
            with open(os.path.join(folder, name), "wb") as target:
                target.write(content)

        code, output = self.check("--captures", folder)
        self.assertEqual(code, 0, output)
        self.assertIn("캡처 파일 3개 가운데 서로 다른 그림은 2개다", output)
        self.assertIn("화면-좁은-폭.png = 화면.png", output)
        self.assertNotIn("증거 캡처를 보지 않았다", output)
        self.assertIn("증거 캡처를 보지 않았다", self.check()[1])

    def test_rows_measured_after_design_day_are_notice(self):
        self.assertNotIn("시안을 읽은 날보다 뒤에", self.check()[1])

        find(self.rows, "전체 보기", "크기")[9] = LATER
        code, output = self.check()
        self.assertEqual(code, 0, output)
        self.assertIn("시안을 읽은 날보다 뒤에 잰 줄이 1개다", output)

    # 기대가 늘어도 앞서 통과한 표는 실패하지 않고, 줄이 없는 기대만 알린다
    def test_unmentioned_expectations_are_notice(self):
        code, output = self.check()
        self.assertEqual(code, 0, output)
        self.assertIn("동작 줄에 나오지 않은 기대 1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 — ", output)

        self.rows += [
            row("동작", "색 목록 · 키보드", "색 목록", "—", "Enter", "고르고 닫힘 (기대 15)", "고르고 닫힘", "정상", "`[role=listbox]` 실제 데이터"),
            row("동작", "올리기 · 늦은 응답", "지우기 버튼", "—", "누른 뒤", "지운 채로 남음 (기대 13)", "지운 채로 남음", "정상", "`button` 바꿔 띄운 응답"),
            row("동작", "틀린 값을 고친 뒤", "이름 칸", "—", "오류 글", "없음 (기대 14)", "없음", "정상", "`input` 실제 데이터"),
        ]
        code, output = self.check()
        self.assertEqual(code, 0, output)
        self.assertIn("동작 줄에 나오지 않은 기대 1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12, 16 — ", output)

    # 6. 판정 낱말이 아니거나, 통과하지 않는 판정이 남았다
    def test_unknown_verdict(self):
        for verdict in ("경미", "범위 밖", "고침", "정상", ""):
            with self.subTest(verdict=verdict):
                find(self.rows, "전체 보기", "크기")[7] = verdict
                self.assert_fails("정해진 낱말이 아니다")

    def test_open_verdicts(self):
        for verdict in ("다름", "미확인"):
            with self.subTest(verdict=verdict):
                find(self.rows, "전체 보기", "크기")[6:8] = ["20×20", verdict]
                self.assertIn("결과: 불통과", self.assert_fails("16×16 → 20×20"))

        self.rows = good_rows()
        find(self.rows, "목록 표", "넘침")[6:8] = ["59px", "결함"]
        self.assert_fails("0 (기대 5) → 59px")

    def test_only_questions_left_is_waiting(self):
        target = find(self.rows, "금액 칸", "꼴")
        target[4:8] = ["갈래", "「별점」 가 고정인지 모름", "설정 이름", "물음"]

        self.assert_fails("결과: 답 대기")

    def test_undecided_text_item_cannot_pass(self):
        target = find(self.rows, "확인 글자", "문구")
        target[4] = "갈래"

        self.assert_fails("갈래를 정했으면")

    # 7. 그대로 둠 — 결정 번호나 디자이너에게 알린 날짜가 없다
    def test_kept_without_decision(self):
        find(self.rows, "사진", "있고 없음")[8] = "노드 12:70 · 서버가 값을 안 줌"

        self.assert_fails("결정 번호가 없다")

    def test_kept_with_unknown_decision(self):
        find(self.rows, "사진", "있고 없음")[8] = "노드 12:70 · 결정 9 · 디자이너에게 01-02 알림"

        self.assert_fails("결정 목록에 없는 결정 번호다")

    def test_kept_without_telling_designer(self):
        find(self.rows, "사진", "있고 없음")[8] = "노드 12:70 · 결정 2"

        self.assert_fails("디자이너에게 알린 날짜가 없다")

    def check_told(self, requested="", who="사용자", evidence="", options=()):
        find(self.rows, "사진", "있고 없음")[8] = f"노드 12:70 · 결정 2{evidence}"

        return self.check(*options, decisions=[DECISIONS[0], ["2", "01-02", who, "사진은 서버 응답이 생기면 넣는다", "12:70", requested]])

    def test_told_designer(self):
        told = [{"requested": "01-02"}, {"requested": "알림 (2026-01-02)"}, {"requested": "01-02 요청, 아직 답 없음"}, {"evidence": " · 디자이너에게 01-02 물음"}, {"who": "디자이너"}]

        for options in told:
            with self.subTest(options=options):
                code, output = self.check_told(**options)
                self.assertEqual(code, 0, output)
                self.assertRegex(output, "시안과 다른 채로 둔 줄: 디자이너(에게 알림|가 정함) 1\n")
                self.assertNotIn("알리지 않은 이유", output)

    def test_not_told_with_reason_is_notice(self):
        for options in ({"requested": "알리지 않음 — 공용 부품의 기본값 (01-02 정함)"}, {"evidence": " · 디자이너에게 알리지 않음 — 공용 부품의 기본값 (01-02 정함)"}):
            with self.subTest(options=options):
                code, output = self.check_told(**options)
                self.assertEqual(code, 0, output)
                self.assertIn("시안과 다른 채로 둔 줄: 알리지 않음 1\n", output)
                self.assertRegex(output, r"알리지 않은 이유 1가지 .*\n  (결정 2|\d+번 줄의 근거) · 1줄 — 공용 부품의 기본값 \(01-02 정함\)\n")

    def test_other_words_are_not_told(self):
        for text in ("요청 안 함", "없음", "알리지 않음", "알리지 않음 —", "01-02 요청 안 함", "아직 안 보냄 (01-02 글만 써 둠)", "노드 12:70"):
            with self.subTest(text=text):
                code, output = self.check_told(text)
                self.assertEqual(code, 1, output)
                self.assertIn("「알리지 않음 — 이유」 를", output)
                self.assertIn(f"결정 2 「{text}」", output)

        for evidence in (" · 디자이너에게 알린 날짜 없음", " · 디자이너에게 01-02 까지 알리지 않음", " · 디자이너 시안 01-02 기준"):
            with self.subTest(evidence=evidence):
                self.assertEqual(self.check_told(evidence=evidence)[0], 1)

    # 이유가 적힌 결정과 함께 가리켜도 빈 결정은 남는다
    def test_every_untold_decision_needs_reason(self):
        find(self.rows, "사진", "있고 없음")[8] = "노드 12:70 · 결정 1 · 결정 2"
        reason = [*DECISIONS[0][:5], "알리지 않음 — 공용 부품의 기본값"]

        self.assertIn("결정 2 「(빈칸)」", self.assert_fails("디자이너에게 알린 날짜가 없다", decisions=[reason, DECISIONS[1]]))
        self.assertEqual(self.check(decisions=[reason, [*DECISIONS[1][:5], "알리지 않음 — 서버에 값이 없음"]])[0], 0)

    # 옛 화면의 기능을 「그대로 둠」 으로 닫은 줄을 따로 보인다
    def drop_features(self, who="사용자", evidence="결정 3"):
        find(self.rows, "지우기 버튼", "누르면")[6:9] = ["버튼이 없음", "그대로 둠", f"`div` {evidence}"]

        return self.check(decisions=[*DECISIONS, ["3", "01-02", who, "지우기와 이름 잠금은 만들지 않는다", "", ""]])

    def test_dropped_feature_is_listed(self):
        code, output = self.drop_features()

        self.assertEqual(code, 0, output)
        self.assertIn("\n뺀 기능 1줄", output)
        self.assertIn("결정 3 · 사용자 · 옛 기능 1개 「지우기와 이름 잠금은 만들지 않는다」", output)
        self.assertRegex(output, r"\d+  옛 기능 1 「지우기 전에 확인 창을 띄운다」 → 버튼이 없음")
        self.assertNotIn("사용자가 정하지 않았다", output)

    def test_kept_rows_that_drop_nothing_are_not_listed(self):
        self.assertNotIn("뺀 기능", self.check()[1])
        self.assertNotIn("뺀 기능", self.drop_features(evidence="결정 3 · 볼 수 없음 — 지울 대상이 없음")[1])

    # 알리기만 했더니 세션의 결정 그대로 통과했다. 기능을 빼는 것은 사용자만 정한다
    def test_dropped_feature_without_user_fails(self):
        for who, is_failed in (("조율 세션", True), ("디자이너 (사용자가 전함)", True), ("사용자 (01-02 에 물음)", False), ("사용자 · 디자이너", False)):
            with self.subTest(who=who):
                self.rows = good_rows()
                code, output = self.drop_features(who)

                self.assertEqual(code, int(is_failed), output)
                self.assertEqual(is_failed, "옛 화면의 기능인데 사용자가 정하지 않았다" in output, output)

        self.rows = good_rows()
        self.assertEqual(self.drop_features("조율 세션", "결정 3 · 결정 1")[0], 0)

    def test_changed_behavior_without_user_is_notice(self):
        for note, is_failed in (("동작만 달라짐 — 확인 창 대신 되돌리기가 나옴", False), ("동작만 달라짐", True), ("동작만 달라짐 —", True), ("동작만 달라짐 — · 01-02", True)):
            for evidence in (f"결정 3 · {note}", f"{note} · 결정 3"):
                with self.subTest(evidence=evidence):
                    self.rows = good_rows()
                    code, output = self.drop_features("조율 세션", evidence)

                    self.assertEqual(code, int(is_failed), output)
                    self.assertEqual(is_failed, "옛 화면의 기능인데 사용자가 정하지 않았다" in output, output)
                    self.assertEqual(not is_failed, "「동작만 달라짐」 으로 닫은 옛 기능 1줄" in output, output)

    def test_features_dropped_by_one_decision_are_grouped(self):
        find(self.rows, "이름 칸", "고치기")[6:9] = ["고칠 수 있음", "그대로 둠", "옛 기능 2 · `input` 결정 3"]
        output = self.drop_features()[1]

        self.assertIn("\n뺀 기능 2줄", output)
        self.assertIn("결정 3 · 사용자 · 옛 기능 2개 (항목마다 정한 것인지 원문을 본다) 「지우기와 이름 잠금은 만들지 않는다」", output)

    # 사용자가 다른 기능을 두고 한 말을 넓혀 쓴 것은 「누가」 만 봐서는 모른다. 기능마다 결정을 한 줄로 나누면 알림이 사라진다
    def drop_both(self, second, who="사용자"):
        self.rows = good_rows()
        find(self.rows, "지우기 버튼", "누르면")[6:9] = ["버튼이 없음", "그대로 둠", "`div` 결정 3"]
        find(self.rows, "이름 칸", "고치기")[6:9] = ["칸이 없음", "그대로 둠", f"옛 기능 2 · `input` {second}"]
        decisions = [[number, "01-02", who, "「둘 다 없어도 돼요」 — 물은 것: 지우기, 이름 잠금", "", ""] for number in ("3", "4") if number in f"3 {second}"]

        return self.check(decisions=[*DECISIONS, *decisions])

    def test_user_decision_that_drops_many_features_is_notice(self):
        message = "결정 하나로 옛 기능을 둘 이상 뺀 사용자의 결정이"
        code, output = self.drop_both("결정 3")

        self.assertEqual(code, 0, output)
        self.assertIn(message, output)
        self.assertRegex(output, r"\n  결정 3 · 옛 기능 1, 2 · 줄 \d+, \d+\n")

        code, output = self.drop_both("결정 4")
        self.assertEqual(code, 0, output)
        self.assertIn("뺀 기능 2줄", output)
        self.assertNotIn(message, output)

        output = self.drop_both("결정 3", "조율 세션")[1]
        self.assertNotIn(message, output)
        self.assertIn("사용자가 정하지 않았다", output)

    def test_one_feature_seen_in_many_rows_is_not_many_features(self):
        self.rows.append(row("동작", "지우기", "메뉴의 지우기", "—", "누르면", "확인 창 (옛 기능 1)", "항목이 없음", "그대로 둠", "`li` 결정 3"))

        self.assertNotIn("옛 기능을 둘 이상 뺀", self.drop_features()[1])

    def test_dropped_feature_without_decision_still_fails(self):
        code, output = self.drop_features(evidence="시안에 없음")

        self.assertEqual(code, 1, output)
        self.assertIn("결정 없음 · 옛 기능 1개", output)

    # 사용자 · 디자이너가 정하지 않은 결정은 사용자가 보고 뒤집을 수 있게 알린다
    def test_kept_by_session_is_notice(self):
        untold = "알리지 않음 — 공용 부품의 값"

        for who, shown in (("사용자", ""), ("디자이너", ""), ("사용자 (조율 세션이 전함)", ""), ("디자이너 (사용자가 전함)", ""), ("사용자 · 조율 세션", ""),
                           ("조율 세션", "조율 세션"), ("하위 세션 (추천대로 정함, 사용자에게 안 물음)", "하위 세션"), ("", "정한 사람 없음")):
            with self.subTest(who=who):
                code, output = self.check_told(untold, who)
                self.assertEqual(code, 0, output)
                self.assertEqual(bool(shown), "정하지 않은 결정 — 시안의 값과 다름 1개" in output, output)

                if shown:
                    self.assertNotIn("알리지 않은 이유", output)
                    self.assertIn("\n  결정 2 (1줄)\n", output)
                    self.assertIn(f"\n  결정 2 · {shown} · 대조 1줄 「사진은 서버 응답이 생기면 넣는다」 — 공용 부품의 값\n", self.check_told(untold, who, options=["--all"])[1])

    def test_reason_written_on_row_is_still_listed(self):
        output = self.check_told("", "조율 세션", " · 디자이너에게 알리지 않음 — 줄에 적은 이유")[1]

        self.assertIn("알리지 않은 이유 1가지", output)
        self.assertIn("줄에 적은 이유", output)

    # 모두 같은 무게로 보이면 사용자에게 알릴 몇 건이 공용 부품의 기본값 사이에 묻힌다
    def test_session_decisions_are_split_by_weight(self):
        find(self.rows, "사진", "있고 없음")[8] = "노드 12:70 · 결정 3"
        self.rows.append(row("결정", "목록 표", "고르는 칸", "누르는 것", "첫 글", "고르세요 (결정 4)", "고르세요", "맞음", "`select`"))
        self.rows.append(row("결정", "목록 표", "고르는 칸", "누르는 것", "지우는 선택지", "없음", "없음", "맞음", "결정 5 · `select`"))
        self.rows.append(row("결정", "목록 표", "사진", "누르는 것", "사진 자리", "비워 둠", "비워 둠", "맞음", "결정 3 · `img`"))
        self.rows.append(row("동작", "고르는 칸", "고르는 칸", "—", "누르면", "바로 열림 (기대 8)", "늦게 열림", "그대로 둠", "`select` 결정 6"))
        self.rows.append(row("동작", "고르는 칸", "고르는 칸", "—", "닫으면", "처음으로 돌아감", "안 돌아감", "그대로 둠", "`select` 결정 7 · 결정 4"))
        self.rows.append(row("동작", "지우기", "메뉴의 지우기", "—", "누르면", "확인 창 (옛 기능 1)", "되돌리기", "그대로 둠", "`li` 결정 8 · 결정 6 · 동작만 달라짐 — 되돌리기로 바뀜"))
        mine = [[str(number), "01-02", "하위 세션", words, "", "알리지 않음 — 시안에 없음"] for number, words in enumerate(("사진은 두지 않는다", "첫 글은 이렇다", "가" * 80, "늦어도 둔다", "돌아가지 않는다", "되돌리기로 한다"), 3)]
        code, output = self.check(decisions=[DECISIONS[0], *mine])
        titles = re.findall(r"알림: 사용자 · 디자이너가 정하지 않은 결정 — (.+?개)", output)

        self.assertEqual(code, 0, output)
        self.assertEqual(titles, ["옛 화면과 다름 2개", "동작이 기대와 다름 2개", "기준으로 삼아 맞음 1개", "시안의 값과 다름 1개"])
        self.assertIn("\n  결정 6 · 하위 세션 · 옛 기능 1 · 기대 8 · 동작 2줄 「늦어도 둔다」 — 시안에 없음\n  결정 8 · 하위 세션 · 옛 기능 1 · 동작 1줄 「", output)
        self.assertIn("\n  결정 4 · 하위 세션 · 결정 1줄 · 동작 1줄 「", output)
        self.assertIn(f"\n  결정 5 · 하위 세션 · 기준 값 「없음」 · 결정 1줄 「{'가' * 50}…」 — 시안에 없음\n", output)
        self.assertIn("\n  결정 3 (1줄)\n", output)

        for number in range(4, 9):
            self.assertEqual(output.split("정하지 않은 결정 — ", 1)[1].count(f"\n  결정 {number} · 하위 세션"), 1, output)

    # 세션이 스스로 쓴 결정을 기준으로 삼으면 옛 기능이 빠져도 「맞음」 이 된다
    def test_absent_standard_by_session_comes_first(self):
        self.rows.append(row("결정", "목록 표", "고르는 칸", "누르는 것", "첫 글", "고르세요", "고르세요", "맞음", "`select` 결정 3"))
        self.rows.append(row("결정", "목록 표", "고르는 칸", "누르는 것", "지우는 선택지", "없음", "없음", "맞음", "`select` 결정 4"))
        mine = [["3", "01-02", "하위 세션", "첫 글은 이렇다", "", ""], ["4", "01-02", "하위 세션", "지우는 선택지는 두지 않는다", "", ""]]
        code, output = self.check(decisions=[*DECISIONS, *mine])

        self.assertEqual(code, 0, output)
        self.assertLess(output.index("  결정 4 · 하위 세션 · 기준 값 「없음」"), output.index("  결정 3 · 하위 세션"))

    # 옛 기능 목록에 없는 것은 「뺀 기능」 으로 막히지 않고 가벼운 갈래로 간다
    def test_session_decision_asks_about_old_features(self):
        hint = "옛 화면에서 되던 것이면 옛 기능 목록과 동작 줄의 「(옛 기능 N)」 을 더해 다시 검사한다"
        mine = [*DECISIONS, ["3", "01-02", "하위 세션", "글자로 찾기는 만들지 않는다", "", ""]]
        good = self.rows

        for part, verdict, screen, is_asked in (("동작", "그대로 둠", "안 됨", True), ("결정", "맞음", "됨", True), ("대조", "그대로 둠", "", False)):
            with self.subTest(part=part):
                self.rows = [list(cells) for cells in good]

                if part == "대조":
                    output = self.check_told("알리지 않음 — 공용 부품의 값", "하위 세션")[1]
                else:
                    self.rows.append(row(part, "목록 표", "고르는 칸", "—" if part == "동작" else "누르는 것", "글자를 치면", "됨", screen, verdict, "`select` 결정 3"))
                    output = self.check(decisions=mine)[1]

                self.assertIn("정하지 않은 결정 — ", output)
                self.assertEqual(is_asked, hint in output, output)

    def test_no_session_decision_no_notice(self):
        self.assertNotIn("정하지 않은 결정", self.check()[1])

    # 8. 결정 줄의 화면 값이 결정과 다르다 (그대로 둠으로 넘길 수 없다)
    def test_screen_differs_from_decision(self):
        for verdict in ("맞음", "그대로 둠"):
            with self.subTest(verdict=verdict):
                find(self.rows, "줄", "누르면")[6:8] = ["같은 창", verdict]
                self.assert_fails("화면 값이 결정과 다르다")

    # 9. 샘플 값이 꼴이 아니거나 코드에 박혀 있다
    def test_sample_is_not_pattern(self):
        find(self.rows, "금액 칸", "꼴")[5:7] = ["12,340원", "12,340원"]

        self.assert_fails("꼴이 아니다")

    def test_sample_in_source(self):
        source = os.path.join(self.folder.name, "src")
        os.makedirs(os.path.join(source, "node_modules"))

        for name, content in (("total.js", "const total = 112,340원;\n"), ("node_modules/x.js", "12,340원\n"), ("a.test.js", "12,340원\n")):
            with open(os.path.join(source, name), "w", encoding="utf-8") as target:
                target.write(content)

        self.assertEqual(self.check("--src", source)[0], 0)

        with open(os.path.join(source, "row.js"), "w", encoding="utf-8") as target:
            target.write("// 줄\nconst amount = '12,340원';\n")

        self.assert_fails("「12,340원」 row.js:2", "--src", source)

    # 10. 따라온 줄의 원인이 없거나, 원인은 닫혔는데 그대로다
    def test_missing_cause(self):
        find(self.rows, "전체 보기", "크기")[8] += " ← 99"

        self.assert_fails("가리키는 원인 줄이 없다")

    def test_cause_closed_but_follower_open(self):
        find(self.rows, "전체 보기", "크기")[6:9] = ["20×20", "다름", "노드 12:40 ← 1"]

        self.assert_fails("원인은 닫혔는데")

    def test_causes_in_circle(self):
        self.rows[0][8] += " ← 2"
        self.rows[1][8] += " ← 1"

        self.assert_fails("서로를 가리킨다")

    # 아직 안 잰 줄의 때는 시안을 읽은 때다
    def test_measured_time_skips_unmeasured_rows(self):
        self.rows.append(row("대조", "목록 표", "전체 보기", "누르는 것", "누르면", "", "", "미확인", "노드 12:40", "01-01 08:00"))

        self.assertIn("화면을 잰 때: 01-02 10:05 ~ 01-02 10:05", self.check()[1])

    def test_summary_lists_only_causes(self):
        self.rows[0][6:8] = ["arrow", "다름"]
        self.rows[1][6:9] = ["20×20", "다름", "노드 12:40 ← 1"]

        output = self.assert_fails("고칠 줄 (원인만) 1줄")
        self.assertIn("share → arrow  (따라온 줄 1)", output)

    # 남은 일이 누구 몫인지 첫머리에서 갈린다
    def test_summary_splits_open_rows(self):
        self.assertNotIn("남은 줄", self.check()[1])

        find(self.rows, "확인 글자", "색")[6:8] = ["#445566", "물음"]
        output = self.assert_fails("남은 줄: 고칠 것 0줄 · 물음 1줄 · 볼 수 없음 0줄 · 못 잰 것 0줄")
        self.assertIn("결과: 답 대기 (물음 1)\n", output)

        self.rows[0][6:8] = ["arrow", "다름"]
        self.rows[1][6:9] = ["20×20", "다름", "노드 12:40 ← 1"]
        find(self.rows, "목록 표", "넘침")[6:8] = ["", "미확인"]
        output = self.assert_fails("남은 줄: 고칠 것 2줄 (원인 1) · 물음 1줄 · 볼 수 없음 0줄 · 못 잰 것 1줄")
        self.assertIn("결과: 불통과", output)

    def test_follower_of_question_waits_for_answer(self):
        self.rows[0][6:8] = ["arrow", "물음"]
        self.rows[1][6:9] = ["20×20", "다름", "노드 12:40 ← 1"]
        self.rows[2][6:9] = ["#445566", "다름", "노드 12:40 ← 2"]
        output = self.assert_fails("남은 줄: 고칠 것 0줄 · 물음 1줄 (따라온 줄 2) · 볼 수 없음 0줄 · 못 잰 것 0줄")
        self.assertIn("결과: 답 대기 (물음 1)\n", output)

        self.rows[3][6:8] = ["왼쪽 20 · 위 9", "다름"]
        self.rows[2][8] = "노드 12:40 ← 2 ← 4"
        self.assert_fails("남은 줄: 고칠 것 2줄 (원인 1) · 물음 1줄 (따라온 줄 1) · 볼 수 없음 0줄 · 못 잰 것 0줄")

        self.rows[1][8] = "노드 12:40 ← 99"
        self.assert_fails("남은 줄: 고칠 것 3줄 (원인 1) · 물음 1줄 · 볼 수 없음 0줄 · 못 잰 것 0줄")

    # 끝내 못 보는 줄은 이유가 있으면 답 대기다. 통과는 아니다
    def test_unseen_with_reason_is_waiting(self):
        target = find(self.rows, "이름 칸", "고치기")
        target[6:9] = ["", "미확인", "옛 기능 2 · 볼 수 없음"]
        output = self.assert_fails("남은 줄: 고칠 것 0줄 · 물음 0줄 · 볼 수 없음 0줄 · 못 잰 것 1줄")
        self.assertIn("결과: 불통과", output)

        target[8] = "옛 기능 2 · 볼 수 없음 — 손님 계정이 없고 새로 만들 수도 없음"
        output = self.assert_fails("남은 줄: 고칠 것 0줄 · 물음 0줄 · 볼 수 없음 1줄 · 못 잰 것 0줄")
        self.assertIn("결과: 답 대기 (볼 수 없음 1)\n", output)
        self.assertIn("잠김 → 손님 계정이 없고 새로 만들 수도 없음", output)

        find(self.rows, "확인 글자", "색")[6:8] = ["#445566", "물음"]
        self.assert_fails("결과: 답 대기 (물음 1 · 볼 수 없음 1)\n")

        self.rows[0][6:8] = ["arrow", "다름"]
        self.assert_fails("결과: 불통과")

    # 받아들인 줄을 「미확인」 으로 두면 아직 볼 줄과 섞인다. 근거의 글로는 가르지 않고 닫는 법만 알린다
    def test_unseen_tells_how_to_close_accepted_rows(self):
        hint = "사용자가 받아들인 줄이면 결정 목록에 올리고 「그대로 둠」 으로 닫는다"
        self.assertNotIn(hint, self.check()[1])

        target = find(self.rows, "이름 칸", "고치기")
        target[6:9] = ["", "미확인", "옛 기능 2 · 볼 수 없음"]
        self.assertNotIn(hint, self.assert_fails("볼 수 없음 0줄 · 못 잰 것 1줄"))

        for reason in ("손님 계정이 없음", "손님 계정이 없음 · 사용자가 받아들임"):
            with self.subTest(reason=reason):
                target[8] = f"옛 기능 2 · 볼 수 없음 — {reason}"
                output = self.assert_fails("결과: 답 대기 (볼 수 없음 1)\n")
                self.assertEqual(output.count(hint), 1, output)

        target[7:9] = ["그대로 둠", "옛 기능 2 · 볼 수 없음 — 손님 계정이 없음 · 결정 3"]
        code, output = self.check(decisions=[*DECISIONS, ["3", "01-02", "사용자", "손님 계정으로 못 본 것은 받아들인다", "", ""]])
        self.assertEqual(code, 0, output)
        self.assertNotIn(hint, output)

    def test_unseen_does_not_hide_other_failures(self):
        find(self.rows, "이름 칸", "고치기")[6:9] = ["", "미확인", "옛 기능 2 · 볼 수 없음 — 손님 계정이 없음"]
        self.rows.remove(find(self.rows, "지우기 버튼", "누르면"))

        self.assertIn("결과: 불통과", self.assert_fails("옛 화면의 기능인데 「동작」 줄이 없다"))

    # 사용자가 받아들이면 결정 번호가 있는 「그대로 둠」 으로 닫는다. 동작 줄은 시안과 다른 것이 아니라 디자이너에게 알린 날이 없어도 된다
    def test_accepted_unseen_row_closes(self):
        accepted = ["3", "01-02", "사용자", "손님 계정으로 못 본 것은 받아들인다", "", ""]
        target = find(self.rows, "이름 칸", "고치기")
        target[6:9] = ["", "그대로 둠", "옛 기능 2 · 볼 수 없음 — 손님 계정이 없음"]
        self.assert_fails("결정 번호가 없다")

        target[8] += " · 결정 3"
        code, output = self.check(decisions=[*DECISIONS, accepted])
        self.assertEqual(code, 0, output)

        target[8] = "옛 기능 2 · 결정 3"
        self.assert_fails("잰 값이 없다", decisions=[*DECISIONS, accepted])

    def test_accepted_unseen_note_needs_untold_reason(self):
        accepted = ["3", "01-02", "사용자", "흐린 모양은 못 본 채로 받아들인다", "12:40", ""]
        find(self.rows, "주석 1-2", "주석")[6:] = ["", "그대로 둠", "노드 12:40 · 볼 수 없음 — 값이 빈 자료가 없음 · 결정 3", ""]
        self.assert_fails("디자이너에게 알린 날짜가 없다", decisions=[*DECISIONS, accepted])

        accepted[5] = "알리지 않음 — 다른 것이 아니라 보지 못한 것이다"
        code, output = self.check(decisions=[*DECISIONS, accepted])
        self.assertEqual(code, 0, output)

    # 11. 지난 표나 방금 다시 읽은 시안과 기준 값이 다르다
    def test_changed_design_needs_remeasure(self):
        previous = good_rows()
        find(previous, "전체 보기", "이름")[5:7] = ["arrow", "arrow"]
        path = self.write_result("prev.tsv", previous)

        self.assertIn("시안의 값이 달라진 줄 1", self.assert_fails("다시 잰 줄이 아니다", "--prev", path))

        find(self.rows, "전체 보기", "이름")[9] = LATER
        code, output = self.check("--prev", path)
        self.assertEqual(code, 0, output)
        self.assertIn("arrow → share", output)

    def test_fresh_design_differs(self):
        fresh = [cells for cells in good_rows() if cells[0] == "대조"]
        self.assertEqual(self.check("--now", self.write_result("now.tsv", fresh))[0], 0)

        find(fresh, "확인 글자", "문구")[4:6] = ["갈래", "저장"]
        self.rows.append(row("대조", "목록 표 · 확인 창", "확인 글자 (2)", "글자", "문구", "확인 완료", "확인 완료", "맞음", "노드 12:56"))
        output = self.assert_fails("표를 쓴 뒤 시안이 바뀌었다", "--now", self.write_result("now.tsv", fresh))

        self.assertIn("확인 → 저장", output)
        self.assertIn("옛 값 그대로 쓰는 다른 요소다", output)
        self.assertIn("시안에서 없어진 요소다", output)

    def test_fresh_design_has_new_element(self):
        fresh = [cells for cells in good_rows() if cells[0] == "대조"]
        fresh += compared("새 꼬리표", "상자", "12:99", 크기="20×20")

        self.assert_fails("노드 12:99 「새 꼬리표」", "--now", self.write_result("now.tsv", fresh))

    # 공용 부품이 새 판으로 바뀌면 부품 안쪽 노드의 번호가 모두 바뀐다
    def test_fresh_design_with_renumbered_component(self):
        for cells in self.rows:
            cells[8] = cells[8].replace("노드 12:55", "노드 I12:50;13:1;14:2").replace("노드 12:40 / `a` 실제", "노드 I12:50;13:1;14:3 / `a` 실제")

        notes = [FRAMES[0], [*FRAMES[1][:2], "노드 I12:50;13:1;14:3", *FRAMES[1][3:]], FRAMES[2]]
        fresh = [[*cells[:8], cells[8].replace(";13:1;", ";23:1;"), cells[9]] for cells in self.rows if cells[0] == "대조"]
        code, output = self.check("--now", self.write_result("now.tsv", fresh), frames=notes)
        self.assertEqual(code, 0, output)

        find(fresh, "확인 글자", "색")[5] = "#ff0000"
        output = self.assert_fails("표를 쓴 뒤 시안이 바뀌었다", "--now", self.write_result("now.tsv", fresh), frames=notes)
        self.assertNotIn("새로 생긴 요소다", output)

    def test_fresh_design_has_changed_note(self):
        fresh = [list(cells) for cells in good_rows() if cells[0] == "대조"]
        note = find(fresh, "주석 1-2", "주석")
        note[5:9] = ["없으면 감춘다", "", "", "노드 12:30"]
        output = self.assert_fails("시안에 새로 생긴 주석 항목이다", "--now", self.write_result("now.tsv", fresh))

        self.assertIn("노드 12:30 「없으면 감춘다」", output)
        self.assertIn("시안에서 없어지거나 바뀐 주석 항목이다", output)
        self.assertNotIn("시안에 새로 생긴 요소다", output)

    def test_frame_edited_after_reading(self):
        frame = [*FRAMES[0][:6], "01-02 11:00", FRAMES[0][7]]

        self.assert_fails("나중에 편집된 프레임이다", frames=[frame, *FRAMES[1:]])

    # 고친 줄은 새 화면에서 다시 잰 때가 있어야 닫힌다
    def test_fixed_row_needs_remeasure(self):
        previous = good_rows()
        find(previous, "전체 보기", "색")[6:8] = ["#000000", "다름"]
        path = self.write_result("prev.tsv", previous)
        self.assert_fails("새 화면에서 다시 잰 때가 없다", "--prev", path)

        find(self.rows, "전체 보기", "색")[9] = LATER
        self.assertEqual(self.check("--prev", path)[0], 0)

    def test_open_row_cannot_disappear(self):
        previous = [*good_rows(), row("대조", "목록 표", "꼬리표", "상자", "크기", "20×20", "24×24", "다름", "노드 12:88")]

        self.assert_fails("다름 · 결함이던 줄이 사라졌다", "--prev", self.write_result("prev.tsv", previous))

    def test_duplicate_numbers(self):
        path = self.write("dup.tsv", RESULT_COLUMNS, [["1", *cells] for cells in self.rows])
        result = subprocess.run([sys.executable, SCRIPT, path, "--small"], capture_output=True, text=True)

        self.assertEqual(result.returncode, 1)
        self.assertIn("번호가 비었거나 겹친다", result.stdout)

    def test_duplicate_element_names(self):
        self.rows.append(list(find(self.rows, "전체 보기", "크기")))

        self.assert_fails("같은 항목이 두 줄 이상이다")

    def test_wrong_columns(self):
        path = self.write("bad.tsv", ["번호", "요소"], [])
        result = subprocess.run([sys.executable, SCRIPT, path], capture_output=True, text=True)

        self.assertEqual(result.returncode, 2)
        self.assertIn("열 이름과 다르다", result.stderr)


if __name__ == "__main__":
    unittest.main()
