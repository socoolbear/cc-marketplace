#!/usr/bin/env python3
"""Figma MCP 스냅샷 폴더 읽기 시험 — 지어낸 작은 스냅샷을 임시 폴더에 만들어 figma-read 로 읽는다. 네트워크 없음.

  python3 tests/test_figma_snapshot_read.py
"""

import glob
import json
import os
import shutil
import subprocess
import tempfile
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = glob.glob(os.path.join(PLUGIN_ROOT, "skills", "*", "scripts", "figma-read"))[0]
NODE = shutil.which("node")

FRAME_COLUMNS = ["구분", "프레임", "주소", "상태", "여는 방법", "레이어 수", "마지막 편집", "읽은 때"]
RESULT_COLUMNS = ["번호", "부분", "프레임 · 조건", "요소", "종류", "항목", "기준 값", "화면 값", "판정", "근거", "읽은 때"]
CHANGE_COLUMNS = ["프레임", "노드", "요소", "종류", "항목", "지난 값", "새 값"]

METADATA = (
    '<frame id="12:3" name="카드" x="100" y="50" width="320" height="200">\n'
    '  <frame id="12:4" name="머리" x="16" y="16" width="288" height="24">\n'
    '    <text id="12:5" name="제목" x="0" y="0" width="288" height="26" />\n'
    '    <instance id="12:20" name="접힌부품" x="0" y="32" width="288" height="48" />\n'
    '  </frame>\n'
    '  <frame id="12:7" name="선상자" x="16" y="72" width="288" height="40" />\n'
    '  <frame id="12:8" name="아이콘" x="260" y="16" width="16" height="16" />\n'
    '  <frame id="12:9" name="이미지" x="16" y="120" width="64" height="64" />\n'
    '</frame>\n'
)

EXPANDED = (
    '<instance id="12:20" name="접힌부품" x="0" y="0" width="288" height="48">\n'
    '  <frame id="12:21" name="안쪽상자" x="4" y="6" width="100" height="22" />\n'
    '</instance>\n'
)

VARIABLES = {
    "var(--demo-color-surface)": "#ffffff",
    "var(--demo-color-surface-2)": "#f5f6f7",
    "var(--demo-color-text)": "#131517",
    "var(--demo-color-text-sub)": "#525961",
    "var(--demo-color-border)": "#e4e6e8",
    "var(--demo-space-100)": "4",
    "var(--demo-space-200)": "8",
    "var(--demo-space-300)": "24",
    "var(--demo-radius-md)": "12",
    "var(--demo-radius-sm)": "4",
    "var(--demo-lineHeight-lg)": "26",
    "var(--demo-fontSize-lg)": "18",
    "var(--demo-tracking-lg)": "-0.09",
    "var(--demo-typo-family-base)": "TestFont",
}

SVG_ICON = (
    '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16" fill="none">\n'
    '<path d="M0 0h16v16H0z" fill="#0076ae" stroke="#131517" stroke-width="1.2"/>\n'
    '</svg>\n'
)


def make_code(gap="var(--demo-space-200)", title="카드 제목"):
    return f'''const assetPathPrefix = "mcp-asset:";
const imgIcon = `${{assetPathPrefix}}/abc123.svg`;
const imgPhoto = `${{assetPathPrefix}}/def456.png`;

export default function Card() {{
  return (
    <div
      className="bg-[var(--demo-color-surface,white)] flex flex-col gap-[{gap}] items-start p-[var(--demo-space-200)] rounded-[var(--demo-radius-md,12px)] w-[320px] h-[200px]"
      data-node-id="12:3"
      data-name="카드"
      data-annotations="1.  첫 주석 줄
2.  둘째 주석 줄"
    >
      <div className="flex flex-row gap-[var(--demo-space-100,4px)] items-center px-[var(--demo-space-300,24px)] w-full" data-node-id="12:4" data-name="머리">
        <p className="font-[family-name:var(--demo-typo-family-base,'TestFont:Bold')] leading-[var(--demo-lineHeight-lg,26px)] text-[color:var(--demo-color-text,#131517)] text-[length:var(--demo-fontSize-lg,18px)] tracking-[var(--demo-tracking-lg,-0.09px)] w-full" data-node-id="12:5" data-name="제목">{title}</p>
        <div className="flex items-center" data-node-id="12:20" data-name="접힌부품">
          <div className="bg-[var(--demo-color-surface-2,white)] flex items-start p-[4px]" data-node-id="12:21" data-name="안쪽상자" />
        </div>
      </div>
      <div className="border-[var(--demo-color-border,#e4e6e8)] border-b border-solid flex items-center w-full" data-node-id="12:7" data-name="선상자">
        <div className="bg-[var(--demo-color-surface-2,white)] flex items-start p-[4px]" data-node-id="12:11" data-name="메타없음" />
      </div>
      <div className="relative shrink-0 size-[16px]" data-node-id="12:8" data-name="아이콘">
        <img alt="" className="absolute block inset-0 size-full" src={{imgIcon}} />
      </div>
      <div className="relative rounded-[var(--demo-radius-sm,4px)] shrink-0 size-[64px]" data-node-id="12:9" data-name="이미지">
        <div aria-hidden className="absolute inset-0 rounded-[var(--demo-radius-sm,4px)]">
          <div className="absolute bg-[var(--demo-color-surface-2,white)] inset-0 rounded-[var(--demo-radius-sm,4px)]" />
          <img alt="" className="absolute max-w-none object-cover rounded-[var(--demo-radius-sm,4px)] size-full" src={{imgPhoto}} />
        </div>
      </div>
    </div>
  );
}}
'''


def write_file(folder, name, content):
    path = os.path.join(folder, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)

    with open(path, "w", encoding="utf-8") as target:
        target.write(content)


def make_snapshot(folder, code=None, expanded=None):
    write_file(folder, "manifest.json", json.dumps({"version": 1, "nodeId": "12:3", "nodes": ["12:3"], "files": {}}))
    write_file(folder, "metadata.xml", METADATA)
    write_file(folder, "context/12:3.code.tsx", make_code() if code is None else code)
    write_file(folder, "vars/12:3.json", json.dumps(VARIABLES))
    write_file(folder, "assets/abc123.svg", SVG_ICON)

    if expanded is not None:
        write_file(folder, "expanded/12:20.xml", expanded)


@unittest.skipUnless(NODE, "node 없음")
class FigmaSnapshotReadTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.snap = os.path.join(self.tmp.name, "snap")
        make_snapshot(self.snap)

    def run_script(self, *options):
        result = subprocess.run([NODE, SCRIPT, *options, "--at", "2026-01-02 10:05"], capture_output=True, text=True)

        return result.returncode, result.stdout, result.stderr

    def read_rows(self, folder=None, *options):
        code, output, errors = self.run_script(folder or self.snap, *options)
        lines = output.rstrip("\n").split("\n")
        header = lines[0].split("\t")
        rows = [dict(zip(header, line.split("\t"))) for line in lines[1:] if line]

        return code, header, rows, errors

    def value(self, rows, element, kind, item):
        return next(row["기준 값"] for row in rows if (row["요소"], row["종류"], row["항목"]) == (element, kind, item))

    def evidence(self, rows, element, kind, item):
        return next(row["근거"] for row in rows if (row["요소"], row["종류"], row["항목"]) == (element, kind, item))

    # 1. 프레임 색인 — 기존 열 이름, 프레임 줄, 주석 줄
    def test_frame_index(self):
        code, header, rows, errors = self.read_rows(self.snap, "--list")

        self.assertEqual(code, 0, errors)
        self.assertEqual(header, FRAME_COLUMNS)
        self.assertEqual([(row["구분"], row["프레임"], row["주소"]) for row in rows], [
            ("프레임", "카드", "노드 12:3"),
            ("주석", "카드 · 주석 1-1", "노드 12:3"),
            ("주석", "카드 · 주석 1-2", "노드 12:3"),
        ])
        self.assertEqual(rows[0]["레이어 수"], "7")
        self.assertEqual([row["상태"] for row in rows[1:]], ["첫 주석 줄", "둘째 주석 줄"])

    # 2. 결과표 — 상자 · 글자 · 선 · 아이콘 · 이미지
    def test_element_rows(self):
        code, header, rows, errors = self.read_rows(self.snap, "12:3")

        # metadata 에 없는 상자 둘 (12:11 · 12:21) 은 자리 · 크기를 몰라 종료 코드가 1 이다
        self.assertEqual(code, 1, errors)
        self.assertEqual(header, RESULT_COLUMNS)
        self.assertEqual(self.value(rows, "카드", "상자", "크기"), "320×200")
        self.assertEqual(self.value(rows, "카드", "상자", "모서리"), "12")
        self.assertEqual(self.value(rows, "카드", "상자", "배경"), "#ffffff (surface)")
        self.assertEqual(self.value(rows, "카드", "상자", "안쪽 여백"), "8/8/8/8")
        self.assertEqual(self.value(rows, "카드", "상자", "사이 간격"), "8")
        self.assertEqual(self.value(rows, "카드", "상자", "자리"), "왼쪽 0 · 위 0")
        self.assertEqual(self.value(rows, "카드 제목", "글자", "글꼴"), "18/26 700 (TestFont, 자간 -0.09)")
        self.assertEqual(self.value(rows, "카드 제목", "글자", "색"), "#131517 (text)")
        self.assertEqual(self.value(rows, "카드 제목", "글자", "자리"), "왼쪽 16 · 첫 줄 29")
        self.assertEqual(self.value(rows, "카드 제목", "글자", "정렬"), "왼쪽")
        self.assertEqual(self.value(rows, "선상자", "선", "어느 변"), "아래")
        self.assertEqual(self.value(rows, "선상자", "선", "굵기"), "1")
        self.assertEqual(self.value(rows, "선상자", "선", "길이"), "288")
        self.assertEqual(self.value(rows, "선상자", "선", "색"), "#e4e6e8 (border)")
        self.assertEqual(self.value(rows, "아이콘", "아이콘", "이름"), "")
        self.assertIn("못 풂", self.evidence(rows, "아이콘", "아이콘", "이름"))
        self.assertEqual(self.value(rows, "아이콘", "아이콘", "크기"), "16×16")
        self.assertEqual(self.value(rows, "아이콘", "아이콘", "색"), "#0076ae + #131517")
        self.assertEqual(self.value(rows, "아이콘", "아이콘", "자리"), "왼쪽 260 · 위 16")
        self.assertEqual(self.value(rows, "이미지", "이미지", "크기"), "64×64")
        self.assertEqual(self.value(rows, "이미지", "이미지", "모서리"), "4")
        self.assertEqual(self.value(rows, "이미지", "이미지", "자리"), "왼쪽 16 · 위 120")
        self.assertEqual(self.value(rows, "이미지", "이미지", "채우는 방식"), "채움")

    # 3. metadata 에 없는 노드는 자리 · 크기를 모른다 (못 풂)
    def test_missing_metadata_node_is_unresolved(self):
        code, _, rows, _ = self.read_rows(self.snap, "12:3")

        self.assertEqual(code, 1)
        self.assertEqual(self.value(rows, "메타없음", "상자", "크기"), "")
        self.assertIn("못 풂", self.evidence(rows, "메타없음", "상자", "크기"))
        self.assertEqual(self.value(rows, "메타없음", "상자", "자리"), "")
        self.assertIn("못 풂", self.evidence(rows, "메타없음", "상자", "자리"))

    # 4. expanded 를 더하면 그 안쪽 노드의 자리 · 크기가 채워진다
    def test_expanded_fills_inside_node(self):
        _, _, before, _ = self.read_rows(self.snap, "12:3")
        self.assertEqual(self.value(before, "안쪽상자", "상자", "크기"), "")
        self.assertIn("못 풂", self.evidence(before, "안쪽상자", "상자", "크기"))

        write_file(self.snap, "expanded/12:20.xml", EXPANDED)
        code, _, after, errors = self.read_rows(self.snap, "12:3")

        self.assertEqual(code, 1, errors)
        self.assertEqual(self.value(after, "안쪽상자", "상자", "크기"), "100×22")
        self.assertEqual(self.value(after, "안쪽상자", "상자", "자리"), "왼쪽 20 · 위 54")

    # 5. --since 로 두 스냅샷의 바뀐 값을 견준다
    def test_since_snapshots(self):
        previous = os.path.join(self.tmp.name, "before")
        current = os.path.join(self.tmp.name, "after")
        make_snapshot(previous)
        make_snapshot(current, code=make_code(gap="var(--demo-space-300,24px)"))

        code, header, rows, errors = self.read_rows(current, "--since", previous)

        self.assertEqual(code, 1, errors)
        self.assertEqual(header, CHANGE_COLUMNS)
        changed = next(row for row in rows if (row["요소"], row["종류"], row["항목"]) == ("카드", "상자", "사이 간격"))
        self.assertEqual((changed["지난 값"], changed["새 값"]), ("8", "24"))

    def test_missing_context(self):
        code, _, errors = self.run_script(self.snap, "99:99")

        self.assertEqual(code, 2)
        self.assertIn("스냅샷에 노드 99:99 의 디자인 컨텍스트가 없다", errors)


if __name__ == "__main__":
    unittest.main()
