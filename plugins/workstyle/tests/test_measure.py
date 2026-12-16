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
import sys
import tempfile
import unittest

import test_figma_read as figma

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

# 테두리를 border 가 아닌 것으로 그린 요소, 감싸개, 표의 칸과 되풀이되는 줄
DRAWN = """
<style>
  #drawn { position: absolute; left: 0; top: 800px; width: 400px; background: #fff; font: 14px/20px Arial }
  #drawn > * { height: 20px }
  .outlined { outline: 1px solid #aabbcc; outline-offset: -1px }
  .ringed { box-shadow: 0 0 0 1px #aabbcc, 0 2px 4px #00000019 }
  .under { box-shadow: inset 0 -1px 0 0 #aabbcc }
  .flow { display: flex; align-items: flow-end; justify-content: flow-start; background: #eee }
  .holder { padding: 0 10px }
  #drawn > .rows { height: auto; margin: 0; padding: 0; list-style: none }
  .rows li { display: flex; width: 400px; height: 30px }
  .rows b { width: 100px; font-weight: 400 }
  .rows span { flex: 1 }
</style>
<div id="drawn">
  <div class="outlined" aria-label="바깥 선"></div>
  <div class="ringed" aria-label="두른 그림자"></div>
  <div class="under" aria-label="안쪽 그림자"></div>
  <div class="flow" aria-label="정렬"><i>하나</i><i>둘</i></div>
  <div class="holder"><span>감싼 글</span></div>
  <ul class="rows"><li><b>날짜 1</b><span>이름 1</span></li><li><b>날짜 2</b><span>이름 2</span></li><li><b>날짜 3</b><span>이름 3</span></li></ul>
</div>
"""

# 부모가 자른 이미지 셋 (같은 자리 · 사이에 낀 줄 안 요소 · 자리가 다른 부모) 과 초점이 있는 입력 칸
CLIPPED = """
<style>
  #clipped { position: absolute; left: 0; top: 1100px; width: 200px }
  #clipped div { width: 40px; height: 40px; border-radius: 6px; overflow: hidden }
  #clipped img { display: block; width: 40px; height: 40px }
  #clipped .padded { padding: 4px }
  #clipped .open { overflow: visible }
  #clipped input:focus { outline: none; border: 2px solid #0055aa }
</style>
<div id="clipped">
  <div><img alt="잘린 사진" src="%(pixel)s"></div>
  <div><picture><img alt="감싼 사진" src="%(pixel)s"></picture></div>
  <div class="padded"><img alt="안쪽 사진" src="%(pixel)s"></div>
  <div class="open"><img alt="안 잘린 사진" src="%(pixel)s"></div>
  <input aria-label="이름">
</div>
""" % {"pixel": "data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA="}

# 좁은 자리에서 꺾인 낱말. 앞의 둘은 꺾일 수밖에 없거나 꺾여도 되는 자리고, 뒤의 셋은 결함이다
WORDS = """
<style>
  #words { position: absolute; left: 500px; top: 800px; width: 60px; font: 14px/20px Arial }
  #words p { margin: 0; width: 60px; overflow-wrap: anywhere }
</style>
<div id="words"><p>abcdefghijklmnopqrstuvwxyz</p><p>abcde-fghij/klmno</p><p>가나다라마바사</p><p>1,234,567원</p><p style="word-break: break-all">abc defghij</p></div>
"""

# 같은 모양을 시안과 화면이 다른 방법으로 그린 상자들. 이름 → (화면의 스타일, 시안의 모양, 두 값이 다른 항목)
RING = figma.shadow("aabbcc", spread=1.0)
SOFT = figma.shadow("000000", y=4, blur=8.0, alpha=0.1)
WHITE = {"fillPaints": [figma.paint("ffffff")]}
STROKE = {"strokePaints": [figma.paint("112233")], "strokeWeight": 1.0}
UNDER = {**STROKE, "borderStrokeWeightsIndependent": True, "borderBottomWeight": 1.0}
PICTURE = {"fillPaints": [{"type": "IMAGE", "imageScaleMode": "FILL"}]}
PICTURE_STYLE = "background-image: url(data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=); background-size: cover"
LOOKS = {
    "그림자와 그림자": ("box-shadow: 0 0 0 1px #aabbcc", {"effects": [RING]}, {}),
    "선과 그림자": ("box-shadow: 0 0 0 1px #112233", STROKE, {}),
    "그림자와 선": ("border: 1px solid #aabbcc", {"effects": [RING]}, {}),
    "겹친 것": ("box-shadow: 0 4px 8px #0000001a, 0 0 0 1px #aabbcc; backdrop-filter: blur(5px)", {"effects": [SOFT, RING, figma.backdrop_blur(10.0)]}, {}),
    "border 와 그림자": ("border: 1px solid #112233; box-shadow: 0 0 0 1px #aabbcc", {"effects": [RING], **STROKE}, {}),
    "outline 과 그림자": ("outline: 1px solid #112233; box-shadow: 0 0 0 1px #aabbcc", {"effects": [RING], **STROKE}, {}),
    "둘을 두른 것": ("box-shadow: 0 0 0 1px #112233, 0 0 0 1px #aabbcc", {"effects": [RING], **STROKE}, {}),
    "바깥 한 변": ("box-shadow: 0 1px 0 0 #aabbcc", {"effects": [figma.shadow("aabbcc", y=1)]}, {}),
    "안쪽 한 변": ("box-shadow: inset 0 -1px 0 0 #aabbcc", {"effects": [figma.shadow("aabbcc", y=-1, type="INNER_SHADOW")]}, {}),
    "안쪽에 두른 것": ("box-shadow: inset 0 0 0 2px #aabbcc", {"effects": [figma.shadow("aabbcc", spread=2.0, type="INNER_SHADOW")]}, {}),
    "색과 굵기가 다름": ("box-shadow: 0 0 0 2px #445566", {"effects": [RING]}, {"선 굵기": ("1", "2"), "선 색": ("#aabbcc", "#445566")}),
    "둘째 것이 시안에 없음": ("box-shadow: 0 0 0 1px #aabbcc, 0 0 0 2px #445566", {"effects": [RING]}, {"그림자": ("없음", "0 0 0 2 #445566")}),
    "시안에만 두름": ("background: #fff", {"effects": [RING], **WHITE}, {"선 있고 없음": ("있음", ""), "선 어느 변": ("네 변", ""), "선 굵기": ("1", ""), "선 길이": ("둘레", ""), "선 색": ("#aabbcc", "")}),
    "화면에만 두름": ("background: #fff; box-shadow: 0 0 0 1px #aabbcc", WHITE, {"선 있고 없음": ("없음", "있음")}),
    "흐림만": ("backdrop-filter: blur(5px)", {"effects": [figma.backdrop_blur(10.0)]}, {}),
    "흐림이 0": ("background: #fff; backdrop-filter: blur(0px)", {"effects": [figma.backdrop_blur(10.0, visible=False)], **WHITE}, {}),
    "흐림이 다름": ("backdrop-filter: blur(10px)", {"effects": [figma.backdrop_blur(10.0)]}, {"배경 흐림": ("5", "10")}),
    "다른 필터가 섞임": ("backdrop-filter: saturate(1.5) blur(5px)", {"effects": [figma.backdrop_blur(10.0)]}, {"배경 흐림": ("5", "saturate 1.5 + 5")}),
    "시안에만 흐림": ("background: #fff", {"effects": [figma.backdrop_blur(10.0)], **WHITE}, {"배경 흐림": ("5", "없음")}),
    "화면에만 흐림": ("background: #fff; backdrop-filter: blur(5px)", WHITE, {"배경 흐림": ("없음", "5")}),
    "레이어 흐림": ("background: #fff; filter: blur(5px)", {"effects": [figma.layer_blur(10.0)], **WHITE}, {}),
    "레이어 흐림이 다름": ("background: #fff; filter: blur(10px)", {"effects": [figma.layer_blur(10.0)], **WHITE}, {"레이어 흐림": ("5", "10")}),
    "화면에만 레이어 흐림": ("background: #fff; filter: blur(5px)", WHITE, {"레이어 흐림": ("없음", "5")}),
    "두 흐림을 바꿈": ("background: #fff; filter: blur(5px)", {"effects": [figma.backdrop_blur(10.0)], **WHITE}, {"배경 흐림": ("5", "없음"), "레이어 흐림": ("없음", "5")}),
    "filter 의 그림자": ("background: #fff; filter: drop-shadow(0 4px 4px #0000001a)", {"effects": [SOFT], **WHITE}, {}),
    "filter 의 그림자가 다름": ("background: #fff; filter: drop-shadow(0 4px 8px #0000001a)", {"effects": [SOFT], **WHITE}, {"그림자": ("0 4 8 0 #000000@0.1", "0 4 16 0 #000000@0.1")}),
    "filter 의 그림자와 흐림": ("background: #fff; filter: blur(5px) drop-shadow(0 4px 4px #0000001a)", {"effects": [SOFT, figma.layer_blur(10.0)], **WHITE}, {}),
    "다 비치는 칠": ("box-shadow: 0 4px 8px #0000001a", {"effects": [SOFT], "fillPaints": [figma.paint("445566", opacity=0.0)]}, {}),
    "비치는 칠": ("background: #44556680", {"fillPaints": [figma.paint("445566", opacity=0.25)]}, {"배경": ("#445566@0.25", "#445566@0.5")}),
    "다 비치는 선": ("background: #fff; border: 1px solid transparent", {**STROKE, **WHITE, "strokePaints": [figma.paint("112233", opacity=0.0)]}, {}),
    "비치는 선": ("background: #fff", {**STROKE, **WHITE, "strokePaints": [figma.paint("112233", opacity=0.5)]}, {"선 있고 없음": ("있음", ""), "선 어느 변": ("네 변", ""), "선 굵기": ("1", ""), "선 길이": ("둘레", ""), "선 색": ("#112233@0.5", "")}),
    "투명도": ("background: #fff; opacity: .4", {"opacity": 0.4, **WHITE}, {}),
    "투명도가 다름": ("background: #fff; opacity: .44", {"opacity": 0.4, **WHITE}, {"투명도": ("40%", "44%")}),
    "시안에만 투명도": ("background: #fff", {"opacity": 0.4, **WHITE}, {"투명도": ("40%", "없음")}),
    "화면에만 투명도": ("background: #fff; opacity: .4", WHITE, {"투명도": ("없음", "40%")}),
    "모양 없는 것의 투명도": ("opacity: .4", {"opacity": 0.4}, {}),
    "파선": ("border: 1px dashed #112233", {"dashPattern": [4.0, 4.0], **STROKE}, {}),
    "점선": ("border: 1px dotted #112233", {"dashPattern": [1.0, 4.0], **STROKE}, {}),
    "파선과 점선": ("border: 1px dotted #112233", {"dashPattern": [4.0, 4.0], **STROKE}, {"선 모양": ("파선", "점선")}),
    "시안에만 파선": ("border: 1px solid #112233", {"dashPattern": [4.0, 4.0], **STROKE}, {"선 모양": ("파선", "실선")}),
    "화면에만 파선": ("border: 1px dashed #112233", STROKE, {"선 모양": ("실선", "파선")}),
    "이미지의 그림자": (f"{PICTURE_STYLE}; box-shadow: 0 4px 8px #0000001a", {"effects": [SOFT], **PICTURE}, {}),
    "시안에만 이미지의 그림자": (PICTURE_STYLE, {"effects": [SOFT], **PICTURE}, {"그림자": ("0 4 8 0 #000000@0.1", "없음")}),
    "화면에만 이미지의 그림자": (f"{PICTURE_STYLE}; box-shadow: 0 4px 8px #0000001a", PICTURE, {"그림자": ("없음", "0 4 8 0 #000000@0.1")}),
    "크기를 안 정한 배경 이미지": (PICTURE_STYLE.replace("cover", "auto"), PICTURE, {"채우는 방식": ("채움", "원래 크기")}),
    "가상 요소의 선": ("background: #fff; position: relative", {**UNDER, **WHITE}, {}),
    "가상 요소의 선이 다른 변": ("background: #fff; position: relative", {**UNDER, **WHITE}, {"선 어느 변": ("아래", "위")}),
    "가상 요소의 짧은 선": ("background: #fff; position: relative", {**UNDER, **WHITE}, {"선 어느 변": ("아래", "가로"), "선 길이": ("100", "80")}),
    "가상 요소의 비치는 선": ("background: #fff; position: relative", {**UNDER, **WHITE, "strokePaints": [figma.paint("112233", opacity=0.5)]}, {}),
    "가상 요소의 두른 그림자": ("background: #fff; position: relative", {**STROKE, **WHITE}, {}),
    "화면에만 가상 요소의 선": ("background: #fff; position: relative", WHITE, {"선 있고 없음": ("없음", "있음")}),
    "안 보이는 가상 요소": ("background: #fff; position: relative", WHITE, {}),
}
# 위에서 가상 요소로 그린 것
PSEUDO_LINE = "position: absolute; left: 0; right: 0; height: 1px; background: #112233"
PSEUDO_STYLES = {
    "가상 요소의 선": f"{PSEUDO_LINE}; bottom: 0",
    "가상 요소의 선이 다른 변": f"{PSEUDO_LINE}; top: 0",
    "가상 요소의 짧은 선": f"{PSEUDO_LINE}; bottom: 0; left: 20px",
    "가상 요소의 비치는 선": f"{PSEUDO_LINE}; bottom: 0; opacity: .5",
    "가상 요소의 두른 그림자": "position: absolute; inset: 0; box-shadow: 0 0 0 1px #112233",
    "화면에만 가상 요소의 선": f"{PSEUDO_LINE}; bottom: 0",
    "안 보이는 가상 요소": f"{PSEUDO_LINE}; bottom: 0; opacity: 0",
}
LOOK_BOXES = "".join(f'<div aria-label="{name}" style="{style}"></div>' for name, (style, _, _) in LOOKS.items())
LOOKS_PAGE = f"""
<style>
  #looks {{ position: absolute; left: 0; top: 1500px; width: 200px; background: #fff }}
  #looks div {{ box-sizing: border-box; width: 100px; height: 40px; margin-bottom: 20px }}
  {"".join(f'#looks [aria-label="{name}"]::after {{ content: ""; {style} }}' for name, style in PSEUDO_STYLES.items())}
</style>
<div id="looks">{LOOK_BOXES}</div>
"""


def make_look_nodes():
    boxes = [figma.node(f"1:{index}", "1:2", f"{index:03}", "FRAME", name, (100, 40), (0, (index - 10) * 60), **look) for index, (name, (_, look, _)) in enumerate(LOOKS.items(), 10)]

    return [*figma.make_nodes()[:3], figma.node("1:2", "0:1", "a", "FRAME", "모양 모음", (200, len(LOOKS) * 60), **WHITE), *boxes]


# 시안과 화면이 다른 갈래의 레이어 · 요소로 그린 것. 이름 → (화면, 시안의 종류 · 크기 · 자리 (60px 짜리 칸 안) · 모양, 짝의 꼬리, 두 값이 다른 항목)
LINE_FILL = {"fillPaints": [figma.paint("aabbcc")]}
HALF_TEXT = {"textData": {"characters": "흐린 글"}, "fontSize": 16.0, "fontName": {"family": "Arial", "style": "Regular"}, "lineHeight": {"value": 1.5, "units": "RAW"}, "textAlignHorizontal": "LEFT", "fillPaints": [figma.paint("112233")]}
PIECES = {
    "칸막이와 아래 선": ('<div aria-label="{name}" style="height: 40px; border-bottom: 1px solid #aabbcc"></div>', ("RECTANGLE", (200, 1), (0, 39), LINE_FILL), "", {"어느 변": ("가로", "아래")}),
    "칸막이와 오른쪽 선": ('<div aria-label="{name}" style="width: 50px; height: 40px; border-right: 1px solid #aabbcc"></div>', ("RECTANGLE", (1, 40), (49, 0), LINE_FILL), "", {"어느 변": ("세로", "오른쪽")}),
    "자리가 다른 칸막이": ('<div aria-label="{name}" style="height: 40px; border-bottom: 1px solid #aabbcc"></div>', ("RECTANGLE", (200, 1), (0, 36), LINE_FILL), "", {"어느 변": ("가로", "아래"), "자리": (36, 39)}),
    "칸막이와 가상 요소": ('<div aria-label="{name}" class="inset-line"></div>', ("RECTANGLE", (180, 1), (10, 34), LINE_FILL), " ::after", {}),
    "흐린 글": ('<p style="margin: 0; font: 16px/1.5 Arial; color: #112233; opacity: .5">{name}</p>', ("TEXT", (200, 24), (0, 0), {"opacity": 0.5, **HALF_TEXT}), "", {}),
    "또렷한 글": ('<p style="margin: 0; font: 16px/1.5 Arial; color: #112233; opacity: .5">{name}</p>', ("TEXT", (200, 24), (0, 0), {**HALF_TEXT, "textData": {"characters": "또렷한 글"}}), "", {"투명도": ("없음", "50%")}),
    "줄 높이가 다른 글": ('<p style="margin: 0; font: 16px/22px Arial; color: #112233">{name}</p>', ("TEXT", (200, 22), (0, 0), {**HALF_TEXT, "textData": {"characters": "줄 높이가 다른 글"}}), "", {"글꼴": ("16/24 400", "16/22 400")}),
}
PIECES_PAGE = """
<style>
  #pieces {{ position: absolute; left: 300px; top: 1500px; width: 200px; background: #fff }}
  #pieces section {{ box-sizing: border-box; height: 60px }}
  #pieces section * {{ box-sizing: border-box }}
  .inset-line {{ position: relative; height: 40px }}
  .inset-line::after {{ content: ""; position: absolute; left: 10px; right: 10px; top: 34px; height: 1px; background: #aabbcc }}
</style>
<div id="pieces">{pieces}</div>
""".format(pieces="".join(f"<section>{markup.format(name=name)}</section>" for name, (markup, *_) in PIECES.items()))


def make_piece_nodes():
    pieces = [figma.node(f"1:{10 + index}", "1:2", f"{index:03}", kind, name, size, (left, top + index * 60), **look) for index, (name, (_, (kind, size, (left, top), look), _, _)) in enumerate(PIECES.items())]

    return [*figma.make_nodes()[:3], figma.node("1:2", "0:1", "a", "FRAME", "조각 모음", (200, len(PIECES) * 60), **WHITE), *pieces]


PAGE = """<!doctype html><meta charset="utf-8"><body style="margin:0">
<order-card><em slot="extra" style="font-size: 13px; line-height: 20px; color: #445566; font-style: normal">꽂아 넣은 글</em></order-card>
<closed-card style="display: block; width: 50px; height: 50px"></closed-card>
<div role="tooltip" style="position: absolute; left: 10px; top: 700px; width: 120px; padding: 4px 8px; font: 12px/18px Arial; color: #fff; background: #1a2b3c; text-align: center">도움말 글</div>
<img alt="사진" style="display: block; width: 60px; height: 60px; border-radius: 4px; object-fit: cover" src="data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=">
%(drawn)s%(clipped)s%(words)s%(looks)s%(pieces)s<pre id="out"></pre>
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
    drawn: attempt(() => elements({ root: '#drawn' })),
    words: attempt(() => behavior({ root: '#words' })),
    looks: attempt(() => elements({ root: '#looks', frame: '모양 모음' })),
    pieces: attempt(() => elements({ root: '#pieces', frame: '조각 모음' })),
    prefixed: attempt(() => {
      const original = globalThis.getComputedStyle;
      const rename = (style) => new Proxy(style, { get: (target, name) => (name === 'backdropFilter' ? undefined : target[name === 'webkitBackdropFilter' ? 'backdropFilter' : name]) });
      globalThis.getComputedStyle = (...options) => rename(original(...options));
      const output = elements({ root: '#looks' });
      globalThis.getComputedStyle = original;
      return output;
    }),
    builds: attempt(() => {
      const readBuild = () => elements({ root: '[role=tooltip]' }).split('\\n').find((line) => line.startsWith('# 빌드'));
      const unknown = readBuild();
      const written = ['https://cdn.example/garden/assets/main-Hn5YcLe-.js?token=hush#hush', 'https://cdn.example/hush99/app.5e1d7c9a.chunk.js', 'https://cdn.example/lib/vendor-bootstrap.js', 'https://cdn.example/lib/main.js',
        'https://cdn.example/lib/photo.gallery12.js', 'https://cdn.example/lib/calendar.weekly2_grid.js', 'https://cdn.example/lib/counter-3-stable.min.js', 'https://cdn.example/cafe/app-0123456789abcdef.js', 'https://cdn.example/cafe/index-k3v9x2mq.js'];
      document.head.append(...written.map((src) => Object.assign(document.createElement('script'), { type: 'text/plain', src })));
      const original = performance.getEntriesByType;
      performance.getEntriesByType = () => ['https://cdn.example/desk/assets/index-Tq8VbJs2.js?key=hush', 'https://cdn.example/desk/assets/Modal-B3xK9aQz.js', 'https://cdn.example/desk/assets/index-Tq8VbJs2.css'].map((name) => ({ name }));
      const known = readBuild();
      performance.getEntriesByType = original;
      document.querySelectorAll('head script[src]').forEach((script) => script.remove());
      return [unknown, known];
    }),
    missing: attempt(() => elements({ root: '.nothing' })),
    ambiguous: attempt(() => elements({ root: '.icon-button' })),
    center: attempt(() => centerOf('전체 보기')),
    clipped: attempt(() => elements({ root: '#clipped' })),
    focused: attempt(() => {
      document.querySelector('#clipped input').focus();
      return elements({ root: '#clipped' });
    }),
  });
</script>"""


def read_must_measure():
    """종류 → 항목 묶음 (하나만 있으면 되는 것끼리)"""
    with open(os.path.join(SKILL_DIR, "references", "must-measure.md"), encoding="utf-8") as source:
        section = source.read().split("\n## 꼭 잴 항목")[1].split("\n## ")[0]

    cells = [[cell.strip() for cell in line.strip("|").split("|")] for line in section.splitlines() if line.startswith("|")][2:]

    return {kind: [set(names.split(" 또는 ")) for names in items.split(" · ") if not names.endswith("(있으면)")] for kind, items, *_ in cells if items != "—"}


def parse_table(output):
    header, *lines = [line.split("\t") for line in output.split("\n") if not line.startswith("#")]

    return [dict(zip(header, line)) for line in lines]


@unittest.skipUnless(CHROME, "Chrome 없음")
class MeasureTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(os.path.join(SKILL_DIR, "scripts", "measure.js"), encoding="utf-8") as source:
            page = PAGE % {"card": json.dumps(CARD), "drawn": DRAWN, "clipped": CLIPPED, "words": WORDS, "looks": LOOKS_PAGE, "pieces": PIECES_PAGE, "script": source.read()}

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

        self.assertEqual(kinds, {"상자", "칸", "선", "글자", "아이콘", "누르는 것", "목록", "툴팁"})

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

    # 이미지 자신은 둥글지 않아도 같은 자리의 부모가 자르면 둥글게 보인다
    def test_image_clipped_by_parent(self):
        rows = parse_table(self.output["clipped"])
        corners = {row["요소"]: row for row in rows if (row["종류"], row["항목"]) == ("이미지", "모서리")}

        self.assertEqual({name: row["화면 값"] for name, row in corners.items()}, {"잘린 사진": "6", "감싼 사진": "6", "안쪽 사진": "0", "안 잘린 사진": "0"})
        self.assertRegex(corners["잘린 사진"]["근거"], r"^`[^`]+ > img` · 모서리는 같은 자리에서 자르는 부모 \(div\) 의 값$")
        self.assertTrue(corners["안쪽 사진"]["근거"].endswith("`"))

    # 초점 모양을 재는 때도 있으므로 빼지 않고 알리기만 한다
    def test_focused_element_is_reported(self):
        self.assertIn("# 초점이 있음: input", self.output["focused"])
        self.assertEqual(self.value(parse_table(self.output["focused"]), "이름", "선", "굵기"), "2")
        self.assertIn("# 초점이 있음: button", self.output["card"])
        self.assertNotIn("# 초점이 있음", self.output["clipped"])

    # 주소의 토큰은 적지 않고, 이름이 바뀌지 않는 스크립트와 나중에 불러온 조각은 뺀다
    def test_build_is_read_from_script_names(self):
        unknown, known = self.output["builds"]

        self.assertTrue(unknown.startswith("# 빌드: 알 수 없음"), unknown)
        self.assertEqual(known, "# 빌드: */app.5e1d7c9a.chunk.js, cafe/app-0123456789abcdef.js, cafe/index-k3v9x2mq.js, desk/assets/index-Tq8VbJs2.js, garden/assets/main-Hn5YcLe-.js")

    # 브라우저에서 실행된 글의 표시가 check-result 가 파일에서 셈한 표시와 같다
    def test_tool_mark_matches_check_result(self):
        mark = re.fullmatch(r"# 도구: measure\.js ([0-9a-f]{8})", self.output["card"].split("\n")[-1]).group(1)
        self.assertTrue(self.output["behavior"].endswith(mark))

        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "raw.tsv")

            with open(path, "w", encoding="utf-8") as target:
                target.write(self.output["card"].replace(mark, "00000000"))

            command = [sys.executable, os.path.join(SKILL_DIR, "scripts", "check-result"), path, "--small", "--raw", path]
            output = subprocess.run(command, capture_output=True, text=True).stdout

        self.assertIn(f"00000000 (지금 판 {mark})", output)

    def test_closed_shadow_is_reported(self):
        self.assertIn("# 못 읽음: closed-card 50×50", self.output["page"])

    def test_behavior_finds_defects(self):
        found = {}

        for row in parse_table(self.output["behavior"]):
            self.assertEqual((row["부분"], row["종류"], row["프레임 · 조건"]), ("동작", "—", f"폭 {WIDTH}"))
            found.setdefault(row["항목"], []).append((row["요소"], row["화면 값"]))

        self.assertEqual(found["넘침"], [("div", "59px")])
        self.assertEqual(found["겹침"], [("겹친 글 하나", "「겹친 글 둘」 과 겹침")])
        self.assertEqual(found["낱말 꺾임"], [("div", "0")])
        self.assertEqual(found["커서"], [("전체 보기", "default")])
        self.assertEqual(found["초점 테두리"][0][0], "지우기")
        self.assertIn("브라우저 기본", found["초점 테두리"][0][1])

    # 한 줄보다 긴 영문은 꺾일 수밖에 없다. 한글 낱말과 단위, 한 줄에 들어가는 영문이 꺾인 것은 결함이다
    def test_broken_words(self):
        rows = [row for row in parse_table(self.output["words"]) if row["항목"] == "낱말 꺾임"]

        self.assertEqual([row["화면 값"] for row in rows], ["가나다라마바사", "1,234,567원", "defghij"])

    def test_border_drawn_without_border(self):
        rows = parse_table(self.output["drawn"])

        for name, side, length in (("바깥 선", "네 변", "둘레"), ("두른 그림자", "네 변", "둘레"), ("안쪽 그림자", "아래", "400")):
            self.assert_values(rows, {(name, "선", "있고 없음"): "있음", (name, "선", "어느 변"): side, (name, "선", "굵기"): "1", (name, "선", "길이"): length, (name, "선", "색"): "#aabbcc"})

        self.assert_values(rows, {("두른 그림자", "상자", "그림자"): "0 2 4 0 #000000@0.1", ("안쪽 그림자", "상자", "그림자"): "없음"})

    def join(self, nodes, screen, pairs):
        """시안을 읽은 줄에 화면을 잰 줄을 이은 표"""
        with tempfile.TemporaryDirectory() as folder:
            contents = {"copy.html": figma.pack_copy(nodes), "screen.tsv": screen, "pairs.tsv": "".join(f"{node}\t{name}\n" for node, name in pairs)}
            paths = {name: os.path.join(folder, name) for name in contents}

            for name, content in contents.items():
                with open(paths[name], "w", encoding="utf-8") as target:
                    target.write(content)

            result = subprocess.run([figma.NODE, figma.SCRIPT, paths["copy.html"], "1:2", "--screen", paths["screen.tsv"], "--pairs", paths["pairs.tsv"]], capture_output=True, text=True)

        self.assertEqual(result.returncode, 0, result.stderr)

        return parse_table(result.stdout.rstrip("\n"))

    # 시안을 읽은 줄과 화면을 잰 줄을 이어, 같은 모양은 같은 값으로 나오고 다른 것만 남는지 본다
    @unittest.skipUnless(figma.NODE, "node 없음")
    def test_same_look_from_design_and_screen(self):
        looks = {name: {} for name in LOOKS}

        for row in self.join(make_look_nodes(), self.output["looks"], [(f"1:{index}", name) for index, name in enumerate(LOOKS, 10)]):
            item = f"선 {row['항목']}" if row["종류"] == "선" else row["항목"]

            if row["요소"] in looks and (item in ("그림자", "배경", "배경 흐림", "레이어 흐림", "투명도", "채우는 방식") or row["종류"] == "선"):
                self.assertNotIn(item, looks[row["요소"]], row["요소"])
                looks[row["요소"]][item] = (re.sub(r" \(.*?\)", "", row["기준 값"]), row["화면 값"])

        for name, (_, _, expected) in LOOKS.items():
            with self.subTest(name=name):
                self.assertTrue({"그림자", "채우는 방식"} & looks[name].keys())
                self.assertEqual({item: values for item, values in looks[name].items() if values[0] != values[1]}, expected)

        self.assertEqual(looks["겹친 것"], {
            "그림자": ("0 4 8 0 #000000@0.1",) * 2, "배경": ("없음", "없음"), "배경 흐림": ("5", "5"),
            "선 있고 없음": ("있음", "있음"), "선 어느 변": ("네 변", "네 변"), "선 굵기": ("1", "1"), "선 길이": ("둘레", "둘레"), "선 색": ("#aabbcc", "#aabbcc")})
        self.assertEqual((looks["흐림만"], looks["흐림이 0"]), (
            {"그림자": ("없음", "없음"), "배경": ("없음", "없음"), "배경 흐림": ("5", "5")}, {"그림자": ("없음", "없음"), "배경": ("#ffffff", "#ffffff")}))
        self.assertEqual((looks["투명도"]["투명도"], looks["파선"]["선 모양"], looks["레이어 흐림"]["레이어 흐림"]), (("40%", "40%"), ("파선", "파선"), ("5", "5")))

    # 시안의 칸막이 도형을 화면이 테두리나 가상 요소로 그린 것, 투명도와 % 줄 높이를 준 글자
    @unittest.skipUnless(figma.NODE, "node 없음")
    def test_same_piece_from_other_kind(self):
        pairs = [(f"1:{10 + index}", name + tail) for index, (name, (_, _, tail, _)) in enumerate(PIECES.items())]
        differences = {name: {} for name in PIECES}

        for row in self.join(make_piece_nodes(), self.output["pieces"], pairs):
            values = [re.sub(r" \(.*?\)", "", row[column]) for column in ("기준 값", "화면 값")]
            # 글자의 높이는 브라우저가 반 픽셀씩 맞춰 그린다
            is_text_place = (row["종류"], row["항목"]) == ("글자", "자리")

            if row["요소"] in differences and values[0] != values[1] and not is_text_place:
                differences[row["요소"]][row["항목"]] = tuple(values)

        for index, (name, (_, _, _, expected)) in enumerate(PIECES.items()):
            with self.subTest(name=name):
                places = {item: tuple(f"왼쪽 0 · 위 {top + index * 60}" for top in values) for item, values in expected.items() if item == "자리"}
                self.assertEqual(differences[name], {**expected, **places})

    # 옛 Safari 는 -webkit- 이 붙은 이름으로만 낸다
    def test_prefixed_backdrop_filter(self):
        self.assertEqual(self.value(parse_table(self.output["prefixed"]), "흐림만", "상자", "배경 흐림"), "5")

    # 초점이 있을 때의 outline 은 선이 아니라 초점 테두리다
    def test_focus_ring_is_not_border(self):
        self.assertEqual(self.value(self.card, "지우기", "선", "색"), "#cfd8e3")

    def test_flow_alignment_is_translated(self):
        self.assertEqual(self.value(parse_table(self.output["drawn"]), "정렬", "상자", "정렬"), "가로 시작/끝")

    def test_plain_holder_has_no_rows(self):
        rows = parse_table(self.output["drawn"])

        self.assertEqual([row for row in rows if row["종류"] == "상자" and "holder" in row["근거"]], [])
        self.assertRegex(self.value(rows, "감싼 글", "글자", "자리"), r"^왼쪽 10 · .* · 첫 줄 90$")

    def test_columns_and_list(self):
        rows = parse_table(self.output["drawn"])

        self.assert_values(rows, {("날짜 1", "칸", "폭"): "100", ("이름 1", "칸", "폭"): "300"})
        self.assertEqual({row["항목"]: row["화면 값"] for row in rows if row["종류"] == "목록" and "ul" in row["근거"]}, {"건수": "3", "줄마다 위": "100/130/160", "끝": "190"})

    def test_gap_needs_two_children(self):
        self.assertIsNone(self.value(self.card, "처리 중", "상자", "사이 간격"))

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
