#!/usr/bin/env python3
"""화면 값 재기 시험 — 결함을 심은 HTML 을 Chrome 으로 열어 measure.js 가 내는 줄을 본다. Chrome 이 없으면 건너뛴다.

  python3 tests/test_measure.py        (Chrome 자리는 CHROME_BIN 으로 바꿀 수 있다)
"""

import glob
import html
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKILL_DIR = os.path.dirname(os.path.dirname(glob.glob(os.path.join(PLUGIN_ROOT, "skills", "*", "scripts", "measure.js"))[0]))
CHROME_CANDIDATES = [os.environ.get("CHROME_BIN"), "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", shutil.which("google-chrome"), shutil.which("chromium")]
CHROME = next((path for path in CHROME_CANDIDATES if path and os.path.exists(path)), None)
WIDTH = 800

# 심은 결함: 감싼 버튼에만 색을 준 아이콘, 고정 폭 표의 넘침, 겹친 글자, 낱말 꺾임, 손 모양이 아닌 안쪽 요소
CARD = """
<style>
  * { box-sizing: border-box; margin: 0; font-family: Arial; letter-spacing: normal }
  .card { width: 600px; padding: 24px; border-radius: 12px; background: #fff; box-shadow: 0 2px 4px rgba(0, 0, 0, .1); display: flex; flex-direction: column; gap: 16px }
  h2 { font-size: 18px; line-height: 26px; font-weight: 700; color: #1a2b3c }
  .icon-button { width: 24px; height: 24px; padding: 4px; border: 1px solid #cfd8e3; border-radius: 6px; background: none; color: #ff0000; cursor: pointer }
  .icon-button:first-of-type { outline: auto 1px #0055aa }
  .icon-button svg { display: block; width: 14px; height: 14px }
  .divider { width: 1px; height: 8px; background: #cfd8e3 }
  .head { display: flex; justify-content: space-between; border-bottom: 1px solid #e5e5e5; height: 41px }
  .badge { width: 80px; height: 20px; border-radius: 9999px; background: rgba(119, 136, 153, .12); font-size: 12px; line-height: 20px; text-align: center }
  .wide { width: 635px; height: 10px; background: #eee }
  .more { color: #0055aa; cursor: pointer }
  .more span { cursor: default }
  .narrow { width: 40px; font-size: 14px; line-height: 20px; word-break: break-all }
  .stack { height: 20px; line-height: 20px }
  .stack p + p { margin-top: -10px }
</style>
<div class="card">
  <h2>할 일 목록</h2>
  <div class="head"><b>머리 왼쪽</b><b>머리 오른쪽</b></div>
  <button class="icon-button" aria-label="지우기"><svg viewBox="0 0 14 14" data-icon="trash"><path d="M1 1h12v12z" fill="#1a2b3c"/><path d="M0 0h14v14H0z" fill="none"/></svg></button>
  <button class="icon-button" aria-label="더하기"><svg viewBox="0 0 14 14" class="icon icon-plus"><path d="M7 1v12" stroke="currentColor" stroke-width="2" fill="none"/></svg></button>
  <i class="divider"></i>
  <span class="badge">처리 중</span>
  <a class="more" href="#all" target="_blank"><span>전체 보기</span></a>
  <p class="narrow">abcdefghijklmn</p>
  <div class="stack"><p>겹친 글 하나</p><p>겹친 글 둘</p></div>
  <div style="display: none">숨긴 글</div>
  <slot name="extra"></slot>
  <div class="wide"></div>
</div>
"""

PAGE = """<!doctype html><meta charset="utf-8"><body style="margin:0">
<order-card><em slot="extra" style="font-size: 13px; line-height: 20px; color: #445566; font-style: normal">꽂아 넣은 글</em></order-card>
<closed-card style="display: block; width: 50px; height: 50px"></closed-card>
<div role="tooltip" style="position: absolute; left: 10px; top: 700px; width: 120px; padding: 4px 8px; font: 12px/18px Arial; color: #fff; background: #1a2b3c; text-align: center">도움말 글</div>
<img alt="사진" style="display: block; width: 60px; height: 60px; border-radius: 4px; object-fit: cover" src="data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=">
<pre id="out"></pre>
<script>
  document.querySelector('order-card').attachShadow({ mode: 'open' }).innerHTML = %(card)s;
  document.querySelector('closed-card').attachShadow({ mode: 'closed' }).innerHTML = '<p>안 보임</p>';
</script>
<script>%(script)s</script>
<script>
  const attempt = (run) => { try { return run(); } catch (error) { return `오류: ${error.message}`; } };
  const { elements, behavior, centerOf } = screenMeasure;
  document.querySelector('order-card').shadowRoot.querySelector('.icon-button').focus();
  document.getElementById('out').textContent = JSON.stringify({
    card: attempt(() => elements({ root: 'text=할 일 목록', frame: '목록 표', at: '2026-01-02 10:05', start: 11 })),
    tooltip: attempt(() => elements({ root: '[role=tooltip]' })),
    page: attempt(() => elements()),
    behavior: attempt(() => behavior({ root: '.card' })),
    clean: attempt(() => behavior({ root: '[role=tooltip]', frame: '툴팁' })),
    missing: attempt(() => elements({ root: '.nothing' })),
    ambiguous: attempt(() => elements({ root: '.icon-button' })),
    center: attempt(() => centerOf('전체 보기')),
  });
</script>"""


def read_must_measure():
    """종류 → 항목 묶음 (하나만 있으면 되는 것끼리)"""
    with open(os.path.join(SKILL_DIR, "references", "must-measure.md"), encoding="utf-8") as source:
        section = source.read().split("\n## 꼭 잴 항목")[1].split("\n## ")[0]

    cells = [[cell.strip() for cell in line.strip("|").split("|")] for line in section.splitlines() if line.startswith("|")][2:]

    return {kind: [set(names.split(" 또는 ")) for names in items.split(" · ")] for kind, items, *_ in cells if items != "—"}


def parse_table(output):
    header, *lines = [line.split("\t") for line in output.split("\n") if not line.startswith("#")]

    return [dict(zip(header, line)) for line in lines]


@unittest.skipUnless(CHROME, "Chrome 없음")
class MeasureTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(os.path.join(SKILL_DIR, "scripts", "measure.js"), encoding="utf-8") as source:
            page = PAGE % {"card": json.dumps(CARD), "script": source.read()}

        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "page.html")

            with open(path, "w", encoding="utf-8") as target:
                target.write(page)

            command = [CHROME, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check", f"--user-data-dir={folder}/profile",
                       f"--window-size={WIDTH},900", "--virtual-time-budget=2000", "--dump-dom", f"file://{path}"]
            dom = subprocess.run(command, capture_output=True, text=True, timeout=60).stdout

        cls.output = json.loads(html.unescape(re.search(r'<pre id="out">(.*?)</pre>', dom, re.DOTALL).group(1)))
        cls.card = parse_table(cls.output["card"])

    def value(self, rows, element, kind, item):
        return next((row["화면 값"] for row in rows if (row["요소"], row["종류"], row["항목"]) == (element, kind, item)), None)

    def assert_values(self, rows, expected):
        for key, value in expected.items():
            with self.subTest(key=key):
                self.assertEqual(self.value(rows, *key), value)

    def test_icon_color_comes_from_drawn_shape(self):
        self.assert_values(self.card, {
            ("지우기", "누르는 것", "글자색"): "글자 없음",
            ("아이콘 trash", "아이콘", "색"): "#1a2b3c",
            ("아이콘 trash", "아이콘", "이름"): "trash",
            ("아이콘 trash", "아이콘", "크기"): "14×14",
            ("아이콘 plus", "아이콘", "색"): "#ff0000",
        })

    def test_box_line_and_text(self):
        self.assert_values(self.card, {
            ("div", "상자", "안쪽 여백"): "24/24/24/24",
            ("div", "상자", "사이 간격"): "16",
            ("div", "상자", "모서리"): "12",
            ("div", "상자", "그림자"): "0 2 4 0 #000000@0.1",
            ("div", "상자", "배경"): "#ffffff",
            ("div", "상자", "정렬"): "세로 시작/시작",
            ("할 일 목록", "글자", "갈래"): "할 일 목록",
            ("할 일 목록", "글자", "글꼴"): "18/26 700 (Arial)",
            ("할 일 목록", "글자", "색"): "#1a2b3c",
            ("div (2)", "선", "어느 변"): "아래",
            ("div (2)", "선", "색"): "#e5e5e5",
            ("div (2)", "상자", "사이 간격"): "양 끝 맞춤",
            ("i", "선", "길이"): "8",
            ("처리 중", "상자", "모서리"): "둥글게",
            ("처리 중", "상자", "배경"): "#778899@0.12",
            ("처리 중", "글자", "정렬"): "가운데",
            ("전체 보기", "누르는 것", "누르면"): "새 창",
        })

    def test_slotted_content_and_hidden(self):
        self.assertEqual(self.value(self.card, "꽂아 넣은 글", "글자", "색"), "#445566")
        self.assertNotIn("숨긴 글", self.output["card"])

    def test_row_shape(self):
        self.assertEqual(self.card[0]["번호"], "11")
        self.assertEqual({(row["부분"], row["프레임 · 조건"], row["판정"], row["읽은 때"]) for row in self.card}, {("대조", "목록 표", "", "2026-01-02 10:05")})

    def test_every_must_measure_item_has_row(self):
        rows = self.card + parse_table(self.output["tooltip"])
        must_measure = read_must_measure()
        kinds = {row["종류"] for row in rows}

        self.assertEqual(kinds, {"상자", "선", "글자", "아이콘", "누르는 것", "툴팁"})

        for element, kind in {(row["요소"], row["종류"]) for row in rows}:
            measured = {row["항목"] for row in rows if (row["요소"], row["종류"]) == (element, kind)}
            self.assertEqual([names for names in must_measure[kind] if not names & measured], [], (element, kind))

    def test_tooltip(self):
        self.assert_values(parse_table(self.output["tooltip"]), {
            ("도움말 글", "툴팁", "문구"): "도움말 글",
            ("도움말 글", "툴팁", "글꼴"): "12/18 400 (Arial)",
            ("도움말 글", "툴팁", "정렬"): "가운데",
            ("도움말 글", "툴팁", "화살표"): "없음",
            ("도움말 글", "툴팁", "크기"): "136×26",
        })

    def test_image(self):
        self.assert_values(parse_table(self.output["page"]), {
            ("사진", "이미지", "크기"): "60×60",
            ("사진", "이미지", "모서리"): "4",
            ("사진", "이미지", "채우는 방식"): "채움",
        })

    def test_closed_shadow_is_reported(self):
        self.assertIn("# 못 읽음: closed-card 50×50", self.output["page"])

    def test_behavior_finds_defects(self):
        found = {}

        for row in parse_table(self.output["behavior"]):
            self.assertEqual((row["부분"], row["종류"], row["프레임 · 조건"]), ("동작", "—", f"폭 {WIDTH}"))
            found.setdefault(row["항목"], []).append((row["요소"], row["화면 값"]))

        self.assertEqual(found["넘침"], [("div", "59px")])
        self.assertEqual(found["겹침"], [("겹친 글 하나", "「겹친 글 둘」 과 겹침")])
        self.assertEqual(found["낱말 꺾임"], [("abcdefghijklmn", "abcdefghijklmn")])
        self.assertEqual(found["커서"], [("전체 보기", "default")])
        self.assertEqual(found["초점 테두리"][0][0], "지우기")
        self.assertIn("브라우저 기본", found["초점 테두리"][0][1])

    def test_behavior_without_defects(self):
        rows = parse_table(self.output["clean"])

        self.assertEqual({row["항목"]: row["화면 값"] for row in rows}, {"넘침": "0", "겹침": "0", "낱말 꺾임": "0", "커서": "pointer", "초점 테두리": "없음"})

    def test_root_must_match_one(self):
        self.assertIn("오류", self.output["missing"])
        self.assertIn("2개", self.output["ambiguous"])

    def test_center(self):
        self.assertEqual(len(self.output["center"]), 2)


if __name__ == "__main__":
    unittest.main()
