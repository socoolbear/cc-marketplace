#!/usr/bin/env python3
"""Figma 복사 데이터 풀기 시험 — 지어낸 작은 화면을 fig-kiwi 꼴로 묶어 넣는다 (실제 복사 데이터를 쓰지 않는다).

  python3 tests/test_figma_read.py
"""

import base64
import glob
import math
import os
import shutil
import struct
import subprocess
import tempfile
import unittest
import zlib

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = glob.glob(os.path.join(PLUGIN_ROOT, "skills", "*", "scripts", "figma-read"))[0]
NODE = shutil.which("node")

ENUM, STRUCT, MESSAGE = 0, 1, 2
PRIMITIVES = {"bool": -1, "byte": -2, "int": -3, "uint": -4, "float": -5, "string": -6}
NODE_TYPES = ["DOCUMENT", "CANVAS", "SECTION", "FRAME", "TEXT", "RECTANGLE", "VECTOR", "INSTANCE", "SYMBOL", "VARIABLE"]

# 실제 형식에서 figma-read 가 읽는 필드만 추린 스키마. 이름 → (갈래, {필드: 형}), `[]` 는 배열이다
SCHEMA = {
    "NodeType": (ENUM, NODE_TYPES),
    "GUID": (STRUCT, {"sessionID": "uint", "localID": "uint"}),
    "Color": (STRUCT, {"r": "float", "g": "float", "b": "float", "a": "float"}),
    "Vector": (STRUCT, {"x": "float", "y": "float"}),
    "Matrix": (STRUCT, {"m02": "float", "m12": "float"}),
    "ParentIndex": (STRUCT, {"guid": "GUID", "position": "string"}),
    "Alias": (MESSAGE, {"guid": "GUID"}),
    "VariableValue": (MESSAGE, {"alias": "Alias", "colorValue": "Color", "floatValue": "float", "textDataValue": "TextData", "expressionValue": "Expression"}),
    "Expression": (MESSAGE, {"expressionFunction": "string", "expressionArguments": "VariableData[]"}),
    "VariableData": (MESSAGE, {"value": "VariableValue"}),
    "ModeValue": (MESSAGE, {"variableData": "VariableData", "variableField": "string"}),
    "ModeValues": (MESSAGE, {"entries": "ModeValue[]"}),
    "Paint": (MESSAGE, {"type": "string", "color": "Color", "opacity": "float", "visible": "bool", "colorVar": "VariableData", "imageScaleMode": "string"}),
    "Number": (MESSAGE, {"value": "float", "units": "string"}),
    "FontName": (MESSAGE, {"family": "string", "style": "string"}),
    "TextData": (MESSAGE, {"characters": "string"}),
    "Baseline": (MESSAGE, {"width": "float", "lineY": "float", "lineHeight": "float"}),
    "DerivedText": (MESSAGE, {"baselines": "Baseline[]"}),
    "Effect": (MESSAGE, {"type": "string", "color": "Color", "offset": "Vector", "radius": "float", "spread": "float", "visible": "bool",
                         "colorVar": "VariableData", "radiusVar": "VariableData", "blurOpType": "string"}),
    "Annotation": (MESSAGE, {"label": "string"}),
    "GuidPath": (MESSAGE, {"guids": "GUID[]"}),
    "SymbolData": (MESSAGE, {"symbolID": "GUID", "symbolOverrides": "NodeChange[]"}),
    "PropertyDefinition": (MESSAGE, {"id": "GUID", "varValue": "VariableData"}),
    "PropertyAssignment": (MESSAGE, {"defID": "GUID", "varValue": "VariableData"}),
    "PropertyReference": (MESSAGE, {"defID": "GUID", "componentPropNodeField": "string"}),
    "NodeChange": (MESSAGE, {
        "guid": "GUID", "parentIndex": "ParentIndex", "type": "NodeType", "name": "string", "visible": "bool", "internalOnly": "bool",
        "size": "Vector", "transform": "Matrix", "fillPaints": "Paint[]", "strokePaints": "Paint[]", "strokeWeight": "float",
        "borderStrokeWeightsIndependent": "bool", "borderBottomWeight": "float", "cornerRadius": "float", "effects": "Effect[]",
        "stackMode": "string", "stackSpacing": "float", "stackVerticalPadding": "float", "stackPaddingRight": "float",
        "stackPaddingBottom": "float", "stackHorizontalPadding": "float", "stackPrimaryAlignItems": "string", "stackCounterAlignItems": "string",
        "fontName": "FontName", "fontSize": "float", "lineHeight": "Number", "textData": "TextData", "textAlignHorizontal": "string",
        "annotations": "Annotation[]", "symbolData": "SymbolData", "guidPath": "GuidPath", "variableDataValues": "ModeValues",
        "parameterConsumptionMap": "ModeValues", "componentPropDefs": "PropertyDefinition[]", "componentPropAssignments": "PropertyAssignment[]",
        "componentPropRefs": "PropertyReference[]", "overriddenSymbolID": "GUID", "derivedTextData": "DerivedText", "textAutoResize": "string",
        "stackPrimarySizing": "string", "stackCounterSizing": "string", "stackChildPrimaryGrow": "float", "stackChildAlignSelf": "string",
        "stackPositioning": "string", "opacity": "float", "dashPattern": "float[]",
    }),
    "Message": (MESSAGE, {"nodeChanges": "NodeChange[]"}),
}
TYPE_INDEX = {name: index for index, name in enumerate(SCHEMA)}


# ---------- 묶기 (figma-read 가 푸는 것의 반대) ----------

def pack_uint(value):
    packed = bytearray()

    while value > 127:
        packed.append(value & 127 | 128)
        value >>= 7

    packed.append(value)

    return bytes(packed)


def pack_int(value):
    return pack_uint((value << 1) ^ (value >> 31) if value >= 0 else (~value << 1) | 1)


def pack_float(value):
    bits = struct.unpack("<I", struct.pack("<f", value))[0]
    rotated = (bits >> 23 | bits << 9) & 0xFFFFFFFF

    return struct.pack("<I", rotated) if rotated & 255 else b"\0"


def pack_string(value):
    return value.encode("utf-8") + b"\0"


def pack_value(kind, value):
    if kind.endswith("[]"):
        return pack_uint(len(value)) + b"".join(pack_value(kind[:-2], item) for item in value)

    packers = {"bool": lambda flag: bytes([flag]), "uint": pack_uint, "int": pack_int, "float": pack_float, "string": pack_string}

    if kind in packers:
        return packers[kind](value)

    group, fields = SCHEMA[kind]

    if group == ENUM:
        return pack_uint(fields.index(value))

    if group == STRUCT:
        return b"".join(pack_value(field_kind, value[name]) for name, field_kind in fields.items())

    numbers = {name: number for number, name in enumerate(fields, 1)}

    return b"".join(pack_uint(numbers[name]) + pack_value(fields[name], item) for name, item in value.items()) + b"\0"


def pack_schema():
    packed = pack_uint(len(SCHEMA))

    for name, (group, fields) in SCHEMA.items():
        packed += pack_string(name) + bytes([group]) + pack_uint(len(fields))

        if group == ENUM:
            packed += b"".join(pack_string(field) + pack_int(0) + b"\0" + pack_uint(value) for value, field in enumerate(fields))
            continue

        for number, (field, kind) in enumerate(fields.items(), 1):
            base = kind.replace("[]", "")
            index = PRIMITIVES.get(base, TYPE_INDEX.get(base))
            packed += pack_string(field) + pack_int(index) + bytes([kind.endswith("[]")]) + pack_uint(number)

    return packed


def deflate(data):
    packer = zlib.compressobj(9, zlib.DEFLATED, -15)

    return packer.compress(data) + packer.flush()


def pack_copy(nodes, compress_body=deflate):
    chunks = [deflate(pack_schema()), compress_body(pack_value("Message", {"nodeChanges": nodes}))]
    binary = b"fig-kiwi" + struct.pack("<I", 1) + b"".join(struct.pack("<I", len(chunk)) + chunk for chunk in chunks)

    return f'<meta charset="utf-8"><span data-buffer="<!--(figma){base64.b64encode(binary).decode()}(/figma)-->"></span>'


# ---------- 지어낸 화면 ----------

NOTE = '<ul><li value="1"><span style="color: red">누르면 <b>저장</b>한다</span></li><li value="2">이름이 &lt;비면&gt; 못 누른다 &amp; 흐리다</li></ul>'
NOTE_ITEMS = ["누르면 저장한다", "이름이 <비면> 못 누른다 & 흐리다"]


def guid(text):
    session, local = text.split(":")

    return {"sessionID": int(session), "localID": int(local)}


def color(digits, alpha=1.0):
    red, green, blue = (int(digits[i:i + 2], 16) / 255 for i in (0, 2, 4))

    return {"r": red, "g": green, "b": blue, "a": alpha}


def alias(variable):
    return {"value": {"alias": {"guid": guid(variable)}}}


def paint(digits, variable=None, **fields):
    return {"type": "SOLID", "color": color(digits), **({"colorVar": alias(variable)} if variable else {}), **fields}


def text_value(characters):
    return {"value": {"textDataValue": {"characters": characters}}}


def node(identifier, parent, position, kind, name, size=(0, 0), at=(0, 0), **fields):
    return {"guid": guid(identifier), "parentIndex": {"guid": guid(parent), "position": position}, "type": kind, "name": name,
            "size": {"x": size[0], "y": size[1]}, "transform": {"m02": at[0], "m12": at[1]}, **fields}


def variable(identifier, name, value):
    return node(identifier, "0:2", "z", "VARIABLE", name, variableDataValues={"entries": [{"variableData": {"value": value}}]})


def shadow(digits, x=0, y=0, blur=0.0, spread=0.0, alpha=1.0, **fields):
    return {"type": "DROP_SHADOW", "color": color(digits, alpha), "offset": {"x": x, "y": y}, "radius": blur, "spread": spread, **fields}


def backdrop_blur(radius, **fields):
    return {"type": "BACKGROUND_BLUR", "radius": radius, **fields}


def layer_blur(radius, **fields):
    return {"type": "FOREGROUND_BLUR", "radius": radius, **fields}


def text(identifier, parent, position, characters, digits, **fields):
    return node(identifier, parent, position, "TEXT", characters, (60, 22), textData={"characters": characters}, fontSize=14.0,
                fontName={"family": "Sample Sans", "style": "Medium"}, lineHeight={"value": 22.0, "units": "PIXELS"}, textAlignHorizontal="LEFT",
                **{"fillPaints": [paint(digits)], **fields})


def fitted(identifier, parent, position, characters, width, at=(0, 0), **fields):
    """글에 맞춘 글자. Figma 는 상자 폭을 정수로 올리고 글자 데이터에 실제 폭을 남긴다"""
    return {
        **text(identifier, parent, position, characters, "1a2b3c", **fields),
        "size": {"x": math.ceil(width), "y": 22}, "transform": {"m02": at[0], "m12": at[1]}, "textAutoResize": "WIDTH_AND_HEIGHT",
        "derivedTextData": {"baselines": [{"width": width, "lineY": 0.0, "lineHeight": 22.0}]}}


def stack(identifier, parent, position, name, size, at=(0, 0), direction="HORIZONTAL", **fields):
    return node(identifier, parent, position, "FRAME", name, size, at, stackMode=direction, **fields)


def make_list_nodes():
    """카드 하나: 제목 · 탭 넷 · 줄 넷 (날짜와 이름의 두 칸) · 아래 글"""
    nodes = [
        *make_nodes()[:3],
        node("7:1", "0:1", "a", "FRAME", "큰 화면", (900, 700), annotations=[{"label": "<p>화면 전체의 주석</p>"}]),
        text("7:9", "7:1", "b", "다른 카드의 글", "000000", annotations=[{"label": "<p>다른 카드의 주석</p>"}]),
        stack("7:2", "7:1", "a", "할 일 카드", (400, 400), (100, 100), "VERTICAL", fillPaints=[paint("ffffff")]),
        stack("7:3", "7:2", "a", "탭 묶음", (200, 22), (20, 20), stackSpacing=10.0, stackPrimarySizing="FIXED"),
    ]
    left = 0

    for index, width in enumerate((24.3, 51.3, 36.3, 36.3)):
        nodes.append(fitted(f"7:{10 + index}", "7:3", "abcd"[index], f"갈래 {'가나다라'[index]}", width, (left, 0)))
        left += math.ceil(width) + 10

    nodes.append(stack("7:4", "7:2", "b", "줄 묶음", (360, 160), (20, 60), "VERTICAL"))

    for index, name in enumerate(("짧은 이름", "두 번째", "가장 긴 이름이 적힌 줄", "끝 줄")):
        first = 20 + index * 10
        nodes += [
            stack(f"7:{first}", "7:4", "abcd"[index], f"줄 {index + 1}", (360, 40), (0, index * 40), stackPrimarySizing="FIXED"),
            stack(f"7:{first + 1}", f"7:{first}", "a", "날짜 칸", (120, 40), stackPrimarySizing="FIXED"),
            fitted(f"7:{first + 2}", f"7:{first + 1}", "a", f"01-0{index + 1}", 33.5),
            stack(f"7:{first + 3}", f"7:{first}", "b", "이름 칸", (240, 40), (120, 0), stackPrimarySizing="FIXED", stackChildPrimaryGrow=1.0),
            fitted(f"7:{first + 4}", f"7:{first + 3}", "a", name, 60.5),
        ]

    return [*nodes, fitted("7:5", "7:2", "c", "모두 보기", 50.5, (20, 240))]


def card(identifier, parent, position, name, words, at, **fields):
    """글 하나가 든 흰 카드. 글의 노드는 카드의 바로 다음 번호다"""
    session, local = identifier.split(":")

    return [stack(identifier, parent, position, name, (300, 200), at, "VERTICAL", **{"fillPaints": [paint("ffffff")], **fields}),
            text(f"{session}:{int(local) + 1}", identifier, "a", words, "1a2b3c")]


def make_screen_nodes():
    """큰 화면 (카드 둘 · 꾸밈 막대 · 숨긴 카드) 과 그 이름표, 한 카드는 똑같고 한 카드는 테두리만 다른 지난 화면"""
    border = {"strokePaints": [paint("ff0000")], "strokeWeight": 1.0}

    return [
        *make_nodes()[:3],
        node("8:1", "0:1", "a", "FRAME", "큰 화면", (1000, 800), fillPaints=[paint("eeeeee")]),
        stack("8:2", "8:1", "a", "감싸개", (1000, 700)),
        *card("8:10", "8:2", "a", "요약 카드", "할 일 3건", (20, 20)),
        *card("8:20", "8:2", "b", "기록 카드", "기록 없음", (340, 20), annotations=[{"label": "<p>기록이 없으면 이 글을 보인다</p>"}]),
        node("8:30", "8:2", "c", "RECTANGLE", "꾸밈 막대", (100, 4), (20, 300), fillPaints=[paint("00ff00")]),
        *card("8:32", "8:2", "d", "숨긴 카드", "보이지 않는 글", (20, 400), visible=False),
        node("8:40", "0:1", "b", "FRAME", "지난 화면", (1000, 800), (1200, 0), fillPaints=[paint("eeeeee")]),
        *card("8:41", "8:40", "a", "요약 카드", "할 일 3건", (60, 90)),
        *card("8:50", "8:40", "b", "요약 카드", "할 일 3건", (400, 90), **border),
        node("8:60", "0:1", "c", "FRAME", "Label - 큰 화면", (80, 26), (0, -40), fillPaints=[paint("ffffff")]),
        text("8:61", "8:60", "a", "큰 화면", "1a2b3c"),
    ]


def make_nodes():
    """목록 표 프레임 하나: 제목 · 세로선 · 아래 선이 있는 머리 줄 · 버튼 (아이콘과 글자) · 숨긴 글자"""
    return [
        {"guid": guid("0:0"), "type": "DOCUMENT", "name": "문서"},
        node("0:1", "0:0", "a", "CANVAS", "화면"),
        node("0:2", "0:0", "b", "CANVAS", "부품", internalOnly=True),
        variable("5:1", "회색-100", {"colorValue": color("d0d0d0")}),
        variable("5:2", "선-기본", {"alias": {"guid": guid("5:1")}}),
        variable("5:3", "간격-중간", {"floatValue": 12.0}),
        node("1:1", "0:1", "a", "SECTION", "목록 섹션", (800, 600)),
        node("1:2", "1:1", "a", "FRAME", "목록 표", (400, 200), (50, 60), fillPaints=[paint("ffffff")], cornerRadius=8.0,
             stackMode="VERTICAL", stackSpacing=99.0, stackVerticalPadding=16.0, stackPaddingRight=16.0, stackPaddingBottom=16.0, stackHorizontalPadding=16.0,
             parameterConsumptionMap={"entries": [{"variableField": "STACK_SPACING", "variableData": alias("5:3")}]},
             effects=[{"type": "DROP_SHADOW", "color": color("000000", 0.1), "offset": {"x": 0, "y": 2}, "radius": 4.0, "spread": 0.0}]),
        text("1:3", "1:2", "a", "할 일 목록", "1a2b3c"),
        node("1:4", "1:2", "b", "RECTANGLE", "칸막이", (1, 8), (80, 20), fillPaints=[paint("ff0000", "5:2")]),
        node("1:5", "1:2", "c", "FRAME", "머리 줄", (368, 40), (16, 50), strokePaints=[paint("ff0000", "5:2")], strokeWeight=1.0,
             borderStrokeWeightsIndependent=True, borderBottomWeight=1.0),
        node("1:6", "1:2", "d", "INSTANCE", "저장 버튼", (80, 32), (300, 150), annotations=[{"label": NOTE}],
             symbolData={"symbolID": guid("3:1"), "symbolOverrides": [{"guidPath": {"guids": [guid("3:3")]}, "fillPaints": [paint("0000ff")]}]},
             componentPropAssignments=[{"defID": guid("4:1"), "varValue": text_value("저장")}]),
        text("1:7", "1:2", "e", "숨긴 글자", "000000", visible=False),
        node("3:1", "0:2", "a", "SYMBOL", "Button", (80, 32), fillPaints=[paint("eeeeee")], cornerRadius=16.0, stackMode="HORIZONTAL", stackSpacing=4.0,
             stackPrimaryAlignItems="CENTER", stackCounterAlignItems="CENTER", componentPropDefs=[{"id": guid("4:1"), "varValue": text_value("글자")}]),
        node("3:2", "3:1", "a", "INSTANCE", "아이콘 자리", (14, 14), (8, 9), symbolData={"symbolID": guid("3:4")}),
        text("3:3", "3:1", "b", "글자", "ffffff", componentPropRefs=[{"defID": guid("4:1"), "componentPropNodeField": "TEXT_DATA"}]),
        node("3:4", "0:2", "b", "SYMBOL", "share", (14, 14)),
        node("3:5", "3:4", "a", "VECTOR", "Vector", (10, 10), (2, 2), strokePaints=[paint("445566")], strokeWeight=1.5),
    ]


@unittest.skipUnless(NODE, "node 없음")
class FigmaReadTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)

    def write(self, name, content):
        path = os.path.join(self.folder.name, name)

        with open(path, "w", encoding="utf-8") as target:
            target.write(content)

        return path

    def run_script(self, content, *options):
        result = subprocess.run([NODE, SCRIPT, self.write("copy.html", content), *options, "--at", "2026-01-02 10:05"], capture_output=True, text=True)

        return result.returncode, result.stdout, result.stderr

    def read_rows(self, nodes, *options):
        code, output, errors = self.run_script(pack_copy(nodes), *options)
        header, *lines = [line.split("\t") for line in output.rstrip("\n").split("\n")]

        return code, [dict(zip(header, line)) for line in lines], errors

    def value(self, rows, element, kind, item):
        return next(row["기준 값"] for row in rows if (row["요소"], row["종류"], row["항목"]) == (element, kind, item))

    def test_frame_index(self):
        code, rows, errors = self.read_rows(make_nodes(), "--list")

        self.assertEqual(code, 0, errors)
        self.assertEqual([(row["구분"], row["프레임"], row["주소"]) for row in rows], [
            ("프레임", "목록 표", "노드 1:2"), ("주석", "목록 표 · 주석 1-1", "노드 1:6"), ("주석", "목록 표 · 주석 1-2", "노드 1:6")])
        self.assertEqual(rows[0]["레이어 수"], "7")
        self.assertEqual([row["상태"] for row in rows[1:]], NOTE_ITEMS)

    def test_element_rows(self):
        code, rows, errors = self.read_rows(make_nodes(), "1:2")

        self.assertEqual(code, 0, errors)
        self.assertIn("요소 7개", errors)
        self.assertNotIn("숨긴 글자", str(rows))
        self.assertEqual([row["번호"] for row in rows], [str(number) for number in range(1, len(rows) + 1)])

        expected = {
            ("목록 표", "상자", "크기"): "400×200",
            ("목록 표", "상자", "안쪽 여백"): "16/16/16/16",
            ("목록 표", "상자", "사이 간격"): "12",
            ("목록 표", "상자", "모서리"): "8",
            ("목록 표", "상자", "그림자"): "0 2 4 0 #000000@0.1",
            ("할 일 목록", "글자", "갈래"): "할 일 목록",
            ("할 일 목록", "글자", "글꼴"): "14/22 500 (Sample Sans)",
            ("할 일 목록", "글자", "색"): "#1a2b3c",
            ("칸막이", "선", "길이"): "8",
            ("머리 줄", "선", "어느 변"): "아래",
            ("목록 표", "상자", "자리"): "왼쪽 0 · 위 0",
            ("할 일 목록", "글자", "자리"): "왼쪽 0 · 첫 줄 11",
            ("저장 버튼", "누르는 것", "자리"): "왼쪽 300 · 위 150",
            ("저장 버튼", "누르는 것", "누르면"): "",
            ("저장 버튼", "상자", "모서리"): "둥글게",
            ("아이콘 자리", "아이콘", "이름"): "share",
            ("아이콘 자리", "아이콘", "색"): "#445566",
        }

        for key, value in expected.items():
            with self.subTest(key=key):
                self.assertEqual(self.value(rows, *key), value)

    def items(self, rows, element, kind):
        return {row["항목"] for row in rows if (row["요소"], row["종류"]) == (element, kind)}

    def read_looks(self, **look):
        """상자 하나의 모양 줄 {항목: 기준 값}. 선의 항목은 「선 굵기」 처럼 적는다"""
        nodes = [*make_nodes()[:6], node("1:2", "0:1", "a", "FRAME", "판", (100, 40), **look)]
        code, rows, errors = self.read_rows(nodes, "1:2")
        items = {f"선 {row['항목']}" if row["종류"] == "선" else row["항목"]: row["기준 값"] for row in rows}

        return code, {name: value for name, value in items.items() if name in ("그림자", "배경 흐림", "레이어 흐림", "투명도") or name.startswith("선 ")}, errors

    def line(self, side, width, length, digits):
        return {"선 있고 없음": "있음", "선 어느 변": side, "선 굵기": width, "선 길이": length, "선 색": digits}

    # measure.js 는 흐림 없이 테두리만 그리는 그림자를 선으로 낸다
    def test_line_shadow_is_border(self):
        ring = shadow("aabbcc", spread=1.0)
        stroke = {"strokePaints": [paint("112233")], "strokeWeight": 1.0}
        ring_line = self.line("네 변", "1", "둘레", "#aabbcc")
        cases = {
            "두른 것": ({"effects": [ring]}, {"그림자": "없음", **ring_line}),
            "안쪽에 두른 것": ({"effects": [{**ring, "type": "INNER_SHADOW"}]}, {"그림자": "없음", **ring_line}),
            "안쪽의 아래 변": ({"effects": [shadow("aabbcc", y=-1, type="INNER_SHADOW")]}, {"그림자": "없음", **self.line("아래", "1", "100", "#aabbcc")}),
            "안쪽의 왼쪽 변": ({"effects": [shadow("aabbcc", x=2, type="INNER_SHADOW")]}, {"그림자": "없음", **self.line("왼쪽", "2", "40", "#aabbcc")}),
            "바깥의 아래 변": ({"effects": [shadow("aabbcc", y=1)]}, {"그림자": "0 1 0 0 #aabbcc"}),
            "흐린 것": ({"effects": [shadow("aabbcc", spread=1.0, blur=1.0)]}, {"그림자": "0 0 1 1 #aabbcc"}),
            "보통 그림자와 함께": ({"effects": [shadow("000000", y=4, blur=8.0, alpha=0.1), ring]}, {"그림자": "0 4 8 0 #000000@0.1", **ring_line}),
            "둘을 두른 것": ({"effects": [ring, shadow("445566", spread=2.0)]}, {"그림자": "0 0 0 2 #445566", **ring_line}),
            "선이 있는 것": ({"effects": [ring], **stroke}, {"그림자": "0 0 0 1 #aabbcc", **self.line("네 변", "1", "둘레", "#112233")}),
            "숨긴 것": ({"effects": [{**ring, "visible": False}], "fillPaints": [paint("ffffff")]}, {"그림자": "없음"}),
            "다 비치는 것": ({"effects": [shadow("aabbcc", spread=1.0, alpha=0.0)], "fillPaints": [paint("ffffff")]}, {"그림자": "없음"}),
        }

        for name, (look, expected) in cases.items():
            with self.subTest(name=name):
                code, items, errors = self.read_looks(**look)
                self.assertEqual((code, items), (0, expected), errors)

    def test_line_shadow_color_is_resolved(self):
        self.assertEqual(self.read_looks(effects=[shadow("ff0000", spread=1.0, colorVar=alias("5:2"))])[1]["선 색"], "#d0d0d0 (선-기본)")

        code, items, errors = self.read_looks(effects=[shadow("ff0000", spread=1.0, colorVar=alias("9:9"))])
        self.assertEqual((code, items["선 색"], items["그림자"]), (1, "", "없음"))
        self.assertIn("선 색 — 변수나 스타일을 풀지 못했다", errors)

    def test_blur(self):
        for name, effects, expected in (
            ("절반", [backdrop_blur(10.0)], {"그림자": "없음", "배경 흐림": "5 (Figma 는 10)"}),
            ("변수가 앞섬", [backdrop_blur(10.0, radiusVar=alias("5:3"))], {"그림자": "없음", "배경 흐림": "6 (Figma 는 12)"}),
            ("숨김", [backdrop_blur(10.0, visible=False), shadow("000000", y=2, blur=4.0)], {"그림자": "0 2 4 0 #000000"}),
            ("0", [backdrop_blur(0.0)], {"그림자": "없음"}),
            ("레이어 흐림", [layer_blur(10.0)], {"그림자": "없음", "레이어 흐림": "5 (Figma 는 10)"}),
        ):
            with self.subTest(name=name):
                code, items, errors = self.read_looks(effects=effects)
                self.assertEqual((code, items), (0, expected), errors)

    # 자리마다 세기가 다른 흐림과 못 푼 변수는 같다고도 다르다고도 하지 않는다
    def test_unknown_blur_is_unresolved(self):
        for item, blur in (("배경 흐림", backdrop_blur), ("레이어 흐림", layer_blur)):
            for fields in ({"blurOpType": "PROGRESSIVE"}, {"radiusVar": alias("9:9")}):
                with self.subTest(item=item, fields=fields):
                    code, items, errors = self.read_looks(effects=[blur(10.0, **fields)])
                    self.assertEqual((code, items), (1, {"그림자": "없음", item: ""}))
                    self.assertIn(f"{item} — 변수나 스타일을 풀지 못했다", errors)

    # 다 비치는 칠 · 선은 없는 것이다. 변수로 푼 색이면 변수의 투명도를 본다
    def test_clear_paint_is_absent(self):
        clear = variable("5:4", "비침", {"colorValue": color("445566", 0.0)})
        stroke = {"strokePaints": [paint("112233", "5:4")], "strokeWeight": 1.0}

        for name, look, expected in (
            ("칠", {"fillPaints": [paint("112233", opacity=0.0)]}, []),
            ("칠의 변수", {"fillPaints": [paint("112233", "5:4")]}, []),
            ("선의 변수", {"fillPaints": [paint("ffffff")], **stroke}, ["상자"]),
            ("비치는 칠", {"fillPaints": [paint("112233", opacity=0.5)]}, ["상자"]),
            ("못 푼 변수", {"fillPaints": [paint("112233", "9:9", opacity=0.0)]}, ["상자"]),
        ):
            with self.subTest(name=name):
                _, rows, _ = self.read_rows([*make_nodes()[:6], clear, node("1:2", "0:1", "a", "FRAME", "판", (100, 40), **look)], "1:2")
                self.assertEqual(sorted({row["종류"] for row in rows if row["종류"]}), expected)

    # 투명도는 준 요소에서만, 종류가 여럿이어도 한 줄로 낸다. 다 비치는 레이어는 안에 든 것까지 없다
    def test_opacity_row_once(self):
        def read(**fields):
            nodes = [{**entry, **fields} if entry["guid"] == guid("1:6") else entry for entry in make_nodes()]
            code, rows, errors = self.read_rows(nodes, "1:2")
            return code, [(row["요소"], row["종류"], row["기준 값"]) for row in rows if row["항목"] == "투명도"], {row["요소"] for row in rows}, errors

        self.assertEqual(read()[:2], (0, []))
        self.assertEqual(read(opacity=0.3)[:2], (0, [("저장 버튼", "누르는 것", "30%")]))
        self.assertFalse({"저장 버튼", "아이콘 자리", "저장"} & read(opacity=0.0)[2])

        code, rows, _, errors = read(opacity=0.3, parameterConsumptionMap={"entries": [{"variableField": "OPACITY", "variableData": alias("5:3")}]})
        self.assertEqual((code, rows), (1, [("저장 버튼", "누르는 것", "")]))
        self.assertIn("투명도 — 변수나 스타일을 풀지 못했다", errors)

    # 안쪽 도형의 투명도는 아이콘의 색에 들어간다 (화면도 도형의 opacity 를 색에 먹인다)
    def test_icon_shape_opacity(self):
        nodes = [{**entry, "opacity": 0.5} if entry["guid"] == guid("3:5") else entry for entry in make_nodes()]

        self.assertEqual(self.value(self.read_rows(nodes, "1:2")[1], "아이콘 자리", "아이콘", "색"), "#445566@0.5")

    # 글자 크기의 % 는 곱해서, 글꼴이 정한 높이의 % 는 Figma 가 그린 줄에서 px 를 얻는다
    def test_percent_line_height(self):
        drawn = {"derivedTextData": {"baselines": [{"width": 50.0, "lineY": 0.0, "lineHeight": 20.4}]}}

        for name, fields, expected in (
            ("글자 크기의 %", {"lineHeight": {"value": 1.5, "units": "RAW"}}, "14/21 500 (Sample Sans, 줄 높이 150%)"),
            ("자동", {"lineHeight": {"value": 100.0, "units": "PERCENT"}, **drawn}, "14/자동 500 (Sample Sans)"),
            ("글꼴 높이의 %", {"lineHeight": {"value": 120.0, "units": "PERCENT"}, **drawn}, "14/20.4 500 (Sample Sans, 줄 높이 120%)"),
            ("그린 줄을 모름", {"lineHeight": {"value": 120.0, "units": "PERCENT"}}, ""),
        ):
            with self.subTest(name=name):
                nodes = [{**entry, **fields} if entry["guid"] == guid("1:3") else entry for entry in make_nodes()]
                code, rows, _ = self.read_rows(nodes, "1:2")
                self.assertEqual((code, self.value(rows, "할 일 목록", "글자", "글꼴")), (0 if expected else 1, expected))

    def test_note_rows_keep_original_words(self):
        _, rows, errors = self.read_rows(make_nodes(), "1:2")
        notes = [row for row in rows if row["종류"] == "주석"]

        self.assertEqual([(row["요소"], row["항목"], row["기준 값"], row["화면 값"]) for row in notes], [("주석 1-1", "주석", NOTE_ITEMS[0], ""), ("주석 1-2", "주석", NOTE_ITEMS[1], "")])
        self.assertIn("노드 1:6 ", notes[0]["근거"])
        self.assertIn("주석 항목 2개", errors)

    def test_note_on_component_and_instance_once(self):
        nodes = make_nodes()
        component = next(entry for entry in nodes if entry["guid"] == guid("3:1"))
        component["annotations"] = [{"label": NOTE}]
        component["parentIndex"] = {"guid": guid("1:1"), "position": "b"}
        nodes.append(node("1:8", "1:2", "f", "INSTANCE", "저장 버튼", (80, 32), (300, 160), symbolData={"symbolID": guid("3:1")}))
        _, rows, _ = self.read_rows(nodes, "--list")

        self.assertEqual([row["프레임"] for row in rows if row["구분"] == "프레임"], ["목록 표", "Button"])
        self.assertEqual([row["상태"] for row in rows if row["구분"] == "주석"], NOTE_ITEMS)

    def test_card_inside_large_frame(self):
        code, rows, errors = self.read_rows(make_list_nodes(), "--list", "7:2")

        self.assertEqual(code, 0, errors)
        self.assertEqual([(row["프레임"], row["주소"], row["상태"]) for row in rows], [("큰 화면 · 할 일 카드", "노드 7:2", ""), ("큰 화면 · 할 일 카드 · 주석 1-1", "노드 7:1", "화면 전체의 주석")])
        self.assertNotIn("다른 카드의 주석", errors)
        self.assertIn("주석 1개 — 보려면 --list 7:1", errors)

        _, card, errors = self.read_rows(make_list_nodes(), "7:2")
        self.assertIn(f"요소 {rows[0]['레이어 수']}개", errors)
        self.assertEqual({row["프레임 · 조건"] for row in card}, {"큰 화면 · 할 일 카드"})

    def inner_windows(self, nodes, *ids):
        return [line for line in self.run_script(pack_copy(nodes), "--list", *ids)[1].splitlines() if line.startswith("#")]

    # 큰 프레임 안에 겹쳐 그린 창은 프레임 목록에 나오지 않는다
    def test_window_inside_large_frame(self):
        shadow = [{"type": "DROP_SHADOW", "color": color("000000", 0.1), "offset": {"x": 0, "y": 2}, "radius": 4.0, "spread": 0.0}]
        nodes = [
            *make_list_nodes(),
            stack("7:60", "7:1", "c", "Modal", (300, 120), (150, 150), effects=shadow),
            text("7:61", "7:60", "a", "지울까요?", "000000"),
            stack("7:62", "7:1", "d", "옆 카드", (200, 120), (650, 400), effects=shadow),
            text("7:63", "7:62", "a", "겹치지 않은 카드", "000000"),
            stack("7:64", "7:1", "e", "이름 없는 판", (200, 120), (110, 110), effects=shadow),
            text("7:65", "7:64", "a", "글을 덮은 판", "000000"),
        ]
        expected = ["# 안에 든 창: 노드 7:60 「지울까요?」 300×120 — 프레임 「큰 화면」", "# 안에 든 창: 노드 7:64 「글을 덮은 판」 200×120 — 프레임 「큰 화면」"]

        self.assertEqual(self.inner_windows(nodes), expected)
        self.assertEqual(self.inner_windows(nodes, "7:1"), expected)
        self.assertEqual(self.inner_windows(nodes, "7:60"), [])
        self.assertEqual(self.inner_windows(make_nodes()), [])

    def count_elements(self, nodes, address):
        """`--list` 가 내는 레이어 수. 복사본에 없는 노드면 1"""
        _, output, _ = self.run_script(pack_copy(nodes), "--list", address)

        return next((line.split("\t")[5] for line in output.splitlines() if line.startswith("프레임\t")), "1")

    def find_missing(self, nodes, *indexes):
        """indexes: 색인마다 줄들. 노드 번호만 주면 (빈칸 뒤에 레이어 수) 프레임 줄이고, 「주석」 으로 시작하면 주석 원문, `#` 으로 시작하면 그대로 적는다"""
        columns = ["구분", "프레임", "주소", "상태", "여는 방법", "레이어 수", "마지막 편집", "읽은 때"]
        paths = []

        def write_line(line):
            if line.startswith("#"):
                return line

            if line.startswith("주석"):
                return f"주석\t큰 화면\t노드 8:20\t{line[3:]}\t\t\t\t"

            address, _, count = line.partition(" ")

            return f"프레임\t이름\t노드 {address}\t\t\t{count or self.count_elements(nodes, address)}\t\t"

        for number, lines in enumerate(indexes):
            cells = [write_line(line) for line in lines]
            paths.append(self.write(f"frames-{number}.tsv", "\n".join(["\t".join(columns), *cells])))

        code, rows, errors = self.read_rows(nodes, "--missing", *paths)

        return code, [(row["구분"], row["주소"]) for row in rows], {row["주소"]: row["상태"] for row in rows if row["구분"] != "빠진 주석"}, errors

    def test_missing_frame(self):
        code, found, states, errors = self.find_missing(make_screen_nodes(), ["8:40"])

        self.assertEqual(code, 1, errors)
        # 요약 카드는 색인에 올린 화면의 것과 똑같다
        self.assertEqual(found, [("빠진 카드", "노드 8:20"), ("빠진 주석", "노드 8:20")])
        self.assertIn("「기록 없음」 300×200", states["노드 8:20"])

        _, found, _, errors = self.find_missing(make_screen_nodes(), ["9:9"])
        self.assertEqual(found, [("빠진 프레임", "노드 8:1"), ("빠진 카드", "노드 8:50"), ("빠진 주석", "노드 8:20")])
        self.assertIn("이름표 1개", errors)

    # 카드 하나를 올렸다고 큰 화면을 본 것으로 세지 않는다
    def test_missing_card_of_large_frame(self):
        _, found, _, errors = self.find_missing(make_screen_nodes(), ["8:10"])

        self.assertEqual(found, [("빠진 카드", "노드 8:20"), ("빠진 카드", "노드 8:50"), ("빠진 주석", "노드 8:20")])
        self.assertIn("글 · 그림이 없는 상자 1개", errors)

    def test_whole_frame_covers_inside(self):
        code, found, _, errors = self.find_missing(make_screen_nodes(), ["8:1", "8:50", "주석 기록이 없으면  이 글을 보인다"])

        self.assertEqual((code, found), (0, []), errors)

    # 글과 값이 모두 같아야 되풀이다. 글만 같으면 다른 상태라 무엇이 다른지와 함께 낸다
    def test_same_words_with_other_look_is_missing(self):
        _, found, states, _ = self.find_missing(make_screen_nodes(), ["8:1"])

        self.assertEqual(found, [("빠진 카드", "노드 8:50"), ("빠진 주석", "노드 8:20")])
        self.assertIn("노드 8:10 과 글은 같고 값이 다름 (선", states["노드 8:50"])

    def test_same_missing_cards_are_one_row(self):
        nodes = [*make_screen_nodes(), *card("8:70", "8:40", "c", "요약 카드", "할 일 3건", (400, 400), strokePaints=[paint("ff0000")], strokeWeight=1.0)]
        _, found, states, _ = self.find_missing(nodes, ["8:1"])

        self.assertEqual([address for kind, address in found if kind == "빠진 카드"], ["노드 8:50"])
        self.assertIn("같은 것 1곳 더", states["노드 8:50"])

    def test_missing_with_many_indexes(self):
        code, found, _, errors = self.find_missing(make_screen_nodes(), ["8:10"], ["8:20", "주석 기록이 없으면 이 글을 보인다"], ["8:50"])

        self.assertEqual((code, found), (0, []), errors)

    def test_left_out_with_reason(self):
        rest = ["8:1", "주석 기록이 없으면 이 글을 보인다"]
        cases = {
            "# 대조하지 않음 — 다음 배포에 넣는다: 노드 8:50": 0,
            "# 대조하지 않음 — 8:10 과 테두리만 다른 옛 시안: 8:50 · 8:99": 0,
            "# 대조하지 않음 — : 노드 8:50": 1,
            "# 대조하지 않음 — …: 노드 8:50": 1,
            "# 대조하지 않음: 노드 8:50": 1,
            "# 대조하지 않음 — 다음 배포에 넣는다": 1,
        }

        for line, expected in cases.items():
            with self.subTest(line=line):
                code, found, _, errors = self.find_missing(make_screen_nodes(), [*rest, line])
                self.assertEqual(code, expected, errors)
                self.assertEqual([kind for kind, _ in found], ["빠진 카드", "읽지 못한 줄"] if expected else ["대조하지 않음"])

    def test_left_out_note_only(self):
        line = "# 대조하지 않음 — 서버 이야기라 화면에 없다: 주석 8:20"

        self.assertEqual(self.find_missing(make_screen_nodes(), ["8:1", "8:50", line])[:2], (0, [("대조하지 않음", "주석 8:20")]))
        self.assertEqual(self.find_missing(make_screen_nodes(), ["8:10", "8:50", line])[1], [("빠진 카드", "노드 8:20"), ("대조하지 않음", "주석 8:20")])

    # 색인에 「# 안에 든 창」 줄이 없어도 복사본에서 찾는다
    def test_missing_window_of_listed_frame(self):
        shadows = {"effects": [shadow("000000", y=2, blur=4.0, alpha=0.1)]}
        nodes = [*make_screen_nodes(), *card("8:80", "8:1", "b", "Modal", "지울까요?", (30, 30), **shadows)]
        listed = ["8:1", "8:50", "주석 기록이 없으면 이 글을 보인다"]
        code, found, _, errors = self.find_missing(nodes, listed)

        self.assertEqual((code, found), (1, [("빠진 창", "노드 8:80")]), errors)
        self.assertEqual(self.find_missing(nodes, [*listed, "8:80"])[:2], (0, []))

    # 다른 화면 위에 알림만 뜬 시안. 뒤에 깔린 화면을 빼도 알림은 남는다
    def test_window_of_left_out_frame_stays(self):
        shadows = {"effects": [shadow("000000", y=2, blur=4.0, alpha=0.1)]}
        nodes = [*make_screen_nodes(), *card("8:80", "8:1", "b", "Toast", "지웠어요", (30, 30), **shadows), *card("8:85", "8:40", "c", "Toast", "지웠어요", (500, 500), **shadows)]
        line = "# 대조하지 않음 — 뒤에 깔린 화면은 다른 일이다: 노드 8:1 · 주석 8:20"
        code, found, states, _ = self.find_missing(nodes, ["8:50", line])

        self.assertEqual((code, found), (1, [("빠진 카드", "노드 8:85"), ("대조하지 않음", "노드 8:1 · 주석 8:20")]))
        self.assertIn("같은 것 1곳 더", states["노드 8:85"])
        self.assertEqual(self.find_missing(nodes, ["8:40", line])[1], [("빠진 창", "노드 8:80"), ("대조하지 않음", "노드 8:1 · 주석 8:20")])
        self.assertEqual(self.find_missing(nodes, ["8:50", line, "# 대조하지 않음 — 알림은 공용이다: 8:80"])[0], 0)

    def test_note_of_left_out_frame_stays(self):
        listed = ["8:40", "# 대조하지 않음 — 뒤에 깔린 화면은 다른 일이다: 노드 8:1"]

        self.assertEqual(self.find_missing(make_screen_nodes(), listed)[:2], (1, [("빠진 주석", "노드 8:20"), ("대조하지 않음", "노드 8:1")]))
        self.assertIn("주석 <노드>", self.find_missing(make_screen_nodes(), listed)[3])

    def test_left_out_repeats_are_counted(self):
        more = card("8:70", "8:40", "c", "요약 카드", "할 일 3건", (400, 400))
        states = self.find_missing([*make_screen_nodes(), *more], ["8:20", "8:50", "# 대조하지 않음 — 다른 일이다: 8:10"])[2]
        self.assertEqual(states["8:10"], "다른 일이다 · 다른 프레임에서 똑같아 함께 빠진 것: 요약 카드 2곳 (지난 화면 외 1)")

        states = self.find_missing(make_screen_nodes(), ["8:40", "# 대조하지 않음 — 다른 일이다: 8:20"])[2]
        self.assertEqual(states["8:20"], "다른 일이다")

    # 주소는 큰 프레임인데 일부만 쟀으면 통째로 본 것으로 세지 않는다
    def test_partly_measured_frame(self):
        nodes = [*make_screen_nodes(), *[entry for number in range(6) for entry in card(f"8:{100 + number * 2}", "8:2", "e", f"줄 카드 {number}", f"줄 {number}", (20, 420 + number))]]
        total = int(self.count_elements(nodes, "8:1"))
        rest = ["8:50", "주석 기록이 없으면 이 글을 보인다"]
        code, found, states, errors = self.find_missing(nodes, [f"8:1 {total - 12}", *rest])

        # 일부만 잰 프레임의 것과 똑같은 다른 화면의 카드도 덮이지 않는다
        self.assertEqual((code, found), (1, [("일부만 잰 프레임", "노드 8:1"), ("빠진 카드", "노드 8:41")]), errors)
        self.assertIn(f"색인 {total - 12} · 시안 {total}", states["노드 8:1"])

        for count in (total, total + 5):
            with self.subTest(count=count):
                self.assertEqual(self.find_missing(nodes, [f"8:1 {count}", *rest])[:2], (0, []))

        # 본 것 말고는 이유를 적고 뺐거나 따로 올렸다
        left_out = " · ".join(f"8:{100 + number * 2}" for number in range(5))
        code, found, _, errors = self.find_missing(nodes, [f"8:1 {total - 12}", "8:110", "8:41", *rest, f"# 대조하지 않음 — 다음 배포에 넣는다: {left_out}"])
        self.assertEqual((code, [kind for kind, _ in found]), (0, ["대조하지 않음"]), errors)

    # 조금 모자란 것은 시안이 바뀐 것일 수 있고, 빈 수는 얼마나 쟀는지 모른다. 막지 않고 알린다
    def test_small_or_unknown_gap_is_notice(self):
        total = int(self.count_elements(make_screen_nodes(), "8:1"))
        rest = ["8:50", "주석 기록이 없으면 이 글을 보인다"]

        for count, expected in ((total - 2, f"색인 {total - 2} · 시안 {total}"), ("—", f"색인 빈칸 · 시안 {total}")):
            with self.subTest(count=count):
                code, found, states, errors = self.find_missing(make_screen_nodes(), [f"8:1 {count}", *rest])
                self.assertEqual((code, found), (0, [("수가 다른 프레임", "노드 8:1")]), errors)
                self.assertIn(expected, states["노드 8:1"])

    # 부품 안쪽의 창은 색인에 올릴 수 없는 번호라 바깥 부품의 노드로 낸다
    def test_missing_window_inside_component(self):
        nodes = [
            *make_screen_nodes(),
            node("8:90", "0:2", "c", "SYMBOL", "Dialog", (320, 220)),
            *card("8:91", "8:90", "a", "Dialog.Content", "지울까요?", (10, 10), effects=[shadow("000000", y=2, blur=4.0, alpha=0.1)]),
            node("8:95", "8:1", "b", "INSTANCE", "Dialog", (320, 220), (30, 30), symbolData={"symbolID": guid("8:90")}),
        ]
        listed = ["8:1", "8:50", "주석 기록이 없으면 이 글을 보인다"]

        self.assertEqual(self.find_missing(nodes, listed)[1], [("빠진 창", "노드 8:95")])
        self.assertEqual(self.find_missing(nodes, [*listed, "8:95"])[:2], (0, []))

    def test_missing_needs_index(self):
        self.assertEqual(self.run_script(pack_copy(make_screen_nodes()), "--missing")[0], 2)
        self.assertEqual(self.run_script(pack_copy(make_screen_nodes()), "--missing", self.write("wrong.tsv", "번호\t부분\n"))[0], 2)

    def read_changes(self, before, after, *ids):
        code, rows, errors = self.read_rows(after, "--since", self.write("before.html", pack_copy(before)), *ids)
        self.assertEqual(code, 0, errors)

        return [tuple(row[column] for column in ("프레임", "요소", "종류", "항목", "지난 값", "새 값")) for row in rows], errors

    # 프레임은 그대로이고 공용 부품만 바뀌어도 그 부품을 쓰는 프레임이 나온다
    def test_changed_component_between_copies(self):
        before = [*make_nodes(), node("1:9", "1:1", "b", "FRAME", "빈 목록", (400, 200)), node("1:10", "1:9", "a", "INSTANCE", "저장 버튼", (80, 32), symbolData={"symbolID": guid("3:1")})]
        after = [{**entry, "cornerRadius": 4.0} if entry["guid"] == guid("3:1") else entry for entry in before]
        changes, errors = self.read_changes(before, after)

        self.assertEqual(changes, [("목록 표 / 빈 목록", "저장 버튼", "상자", "모서리", "둥글게", "4")])
        self.assertIn("바뀐 프레임 2개", errors)
        self.assertEqual([change[0] for change in self.read_changes(before, after, "1:9")[0]], ["빈 목록"])
        self.assertIn("바뀐 것이 없다", self.read_changes(before, before)[1])

    # 부품이 새 판으로 바뀌면 안쪽 노드의 번호가 모두 바뀐다. 번호만 다른 것은 바뀐 것이 아니다
    def test_renumbered_component_between_copies(self):
        numbers = {"3:2": "8:2", "3:3": "8:3"}
        before = make_nodes()
        override = before[[entry["name"] for entry in before].index("저장 버튼")]["symbolData"]["symbolOverrides"][0]
        after = [{**entry, "guid": guid(numbers.get(f"{entry['guid']['sessionID']}:{entry['guid']['localID']}", f"{entry['guid']['sessionID']}:{entry['guid']['localID']}"))} for entry in before]
        button = next(entry for entry in after if entry["name"] == "저장 버튼")
        button["symbolData"] = {**button["symbolData"], "symbolOverrides": [{**override, "guidPath": {"guids": [guid("8:3")]}}]}
        self.assertEqual(self.read_changes(before, after)[0], [])

        button["symbolData"] = {**button["symbolData"], "symbolOverrides": [{**override, "guidPath": {"guids": [guid("8:3")]}, "fillPaints": [paint("00ff00")]}]}
        changes = self.read_changes(before, after)[0]
        self.assertIn(("목록 표", "저장", "글자", "색", "#0000ff", "#00ff00"), changes)
        self.assertNotIn("있고 없음", {change[3] for change in changes})

    def test_changed_note_and_frame_between_copies(self):
        after = [{**entry, "annotations": [{"label": "<p>누르면 저장한다</p>"}]} if entry["name"] == "저장 버튼" else entry for entry in make_nodes()]
        after.append(node("1:9", "1:1", "b", "FRAME", "빈 목록", (400, 200)))
        changes, _ = self.read_changes(make_nodes(), after)

        self.assertEqual(changes, [("목록 표", "주석 1-2", "주석", "주석", NOTE_ITEMS[1], "없음"), ("빈 목록", "빈 목록", "프레임", "있고 없음", "없음", "있음")])
        self.assertEqual(self.run_script(pack_copy(after), "--since", self.write("before.html", pack_copy(after)), "9:9")[0], 2)

    def test_color_mixed_with_opacity(self):
        base = {"value": {"alias": {"guid": guid("5:1")}}}

        for opacity in ({"value": {"floatValue": 12.0}}, {"value": {"alias": {"guid": guid("5:3")}}}):
            with self.subTest(opacity=opacity):
                mixed = variable("5:2", "선-흐림", {"expressionValue": {"expressionFunction": "COMPOSE_COLOR", "expressionArguments": [base, opacity]}})
                code, rows, errors = self.read_rows([mixed if entry["guid"] == guid("5:2") else entry for entry in make_nodes()], "1:2")

                self.assertEqual(code, 0, errors)
                self.assertEqual(self.value(rows, "칸막이", "선", "색"), "#d0d0d0@0.12 (선-흐림)")

    def test_unknown_expression_is_unresolved(self):
        mixed = variable("5:2", "선-흐림", {"expressionValue": {"expressionFunction": "OTHER", "expressionArguments": []}})
        code, rows, errors = self.read_rows([mixed if entry["guid"] == guid("5:2") else entry for entry in make_nodes()], "1:2")

        self.assertEqual((code, self.value(rows, "칸막이", "선", "색")), (1, ""))
        self.assertIn("풀지 못했다", errors)

    # 속성 패널에는 자식이 하나뿐이어도 설정값이 보인다. 「없음」 은 틀린 값이다
    def test_gap_needs_two_children(self):
        nodes = [entry for entry in make_nodes() if entry["guid"] != guid("3:2")]
        _, rows, _ = self.read_rows(nodes, "1:2")

        self.assertNotIn("사이 간격", self.items(rows, "저장 버튼", "상자"))
        self.assertIn("안쪽 여백", self.items(rows, "저장 버튼", "상자"))
        self.assertEqual(self.value(self.read_rows(make_nodes(), "1:2")[1], "저장 버튼", "상자", "사이 간격"), "4")

    def test_swapped_variant_drops_copied_look(self):
        nodes = make_nodes()
        button = next(entry for entry in nodes if entry["guid"] == guid("1:6"))
        button.update(fillPaints=[paint("eeeeee")], cornerRadius=16.0, overriddenSymbolID=guid("3:6"))
        nodes += [node("3:6", "0:2", "c", "SYMBOL", "Button", (80, 32), cornerRadius=4.0), text("3:7", "3:6", "a", "글자", "ffffff")]
        _, rows, _ = self.read_rows(nodes, "1:2")

        self.assertEqual(self.value(rows, "저장 버튼", "누르는 것", "배경"), "없음")

        button["fillPaints"] = [paint("123456")]
        _, rows, _ = self.read_rows(nodes, "1:2")
        self.assertEqual(self.value(rows, "저장 버튼", "누르는 것", "배경"), "#123456")

    def test_plain_holder_has_no_rows(self):
        _, rows, _ = self.read_rows(make_list_nodes(), "7:2")

        self.assertEqual([row for row in rows if row["요소"] == "탭 묶음"], [])
        self.assertEqual(self.value(rows, "할 일 카드", "상자", "크기"), "400×400")

    # 올린 폭은 나란히 놓인 글자의 자리에 쌓인다
    def test_place_without_rounded_widths(self):
        _, rows, _ = self.read_rows(make_list_nodes(), "7:2")
        places = [self.value(rows, f"갈래 {name}", "글자", "자리") for name in "가나다라"]

        self.assertEqual(places, ["왼쪽 20 · 첫 줄 31", "왼쪽 54.3 · 첫 줄 31 (Figma 는 55)", "왼쪽 115.6 · 첫 줄 31 (Figma 는 117)", "왼쪽 161.9 · 첫 줄 31 (Figma 는 164)"])
        self.assertNotIn("정렬", self.items(rows, "갈래 가", "글자"))

    def test_repeated_rows_are_shortened(self):
        _, rows, _ = self.read_rows(make_list_nodes(), "7:2")
        shown = {row["요소"] for row in rows}
        listed = next(row for row in rows if row["종류"] == "목록")

        self.assertEqual((listed["항목"], listed["기준 값"]), ("건수", "4"))
        self.assertIn("4줄 가운데 첫 줄 (노드 7:20) 과 가장 긴 3번째 줄 (노드 7:40)", listed["근거"])
        self.assertTrue({"짧은 이름", "가장 긴 이름이 적힌 줄"} <= shown)
        self.assertFalse({"두 번째", "끝 줄"} & shown)
        self.assertEqual([self.value(rows, name, "칸", "폭") for name in ("날짜 칸", "이름 칸")], ["120", "240"])
        self.assertEqual(self.value(rows, "가장 긴 이름이 적힌 줄", "글자", "자리"), "왼쪽 140 · 줄 위에서 첫 줄 11")
        self.assertEqual(self.value(rows, "모두 보기", "글자", "자리"), "왼쪽 20 · 목록 아래 첫 줄 31")

        _, rows, _ = self.read_rows(make_list_nodes(), "7:2", "--every-row", "7:4")
        self.assertTrue({"두 번째", "끝 줄"} <= {row["요소"] for row in rows})

    # 고정 이름이 적힌 줄 (메뉴) 은 하나도 줄이지 않는다
    def test_fixed_rows_are_kept(self):
        nodes = [entry if not entry["name"].startswith("01-0") else {**entry, "textData": {"characters": "갈래"}} for entry in make_list_nodes()]
        _, rows, _ = self.read_rows(nodes, "7:2")

        self.assertTrue({"두 번째", "끝 줄"} <= {row["요소"] for row in rows})
        self.assertNotIn("목록", {row["종류"] for row in rows})

    def test_part_row_needs_written_pair(self):
        self.assertNotIn("부품", self.items(self.read_rows(make_nodes(), "1:2")[1], "저장 버튼", "누르는 것"))

        parts = self.write("parts.tsv", "Button\tbutton · primary\n")
        _, rows, _ = self.read_rows(make_nodes(), "1:2", "--parts", parts)
        self.assertEqual(self.value(rows, "저장 버튼", "누르는 것", "부품"), "button · primary (Button)")

    def test_variable_wins_over_stored_color(self):
        _, rows, _ = self.read_rows(make_nodes(), "1:2")

        self.assertEqual(self.value(rows, "머리 줄", "선", "색"), "#d0d0d0 (선-기본)")
        self.assertEqual(self.value(rows, "칸막이", "선", "색"), "#d0d0d0 (선-기본)")

    def test_instance_text_and_override(self):
        _, rows, _ = self.read_rows(make_nodes(), "1:2")

        self.assertEqual(self.value(rows, "저장", "글자", "색"), "#0000ff")
        self.assertIn("노드 I1:6;3:3 ", next(row["근거"] for row in rows if row["요소"] == "저장"))

    def test_unresolved_variable_fails(self):
        for missing, item in (("5:1", "선"), ("5:3", "상자")):
            with self.subTest(missing=missing):
                nodes = [entry for entry in make_nodes() if entry["guid"] != guid(missing)]
                code, rows, errors = self.read_rows(nodes, "1:2")

                self.assertEqual(code, 1)
                self.assertIn("풀지 못했다", errors)
                self.assertEqual(self.value(rows, "머리 줄", "선", "색") if item == "선" else self.value(rows, "목록 표", "상자", "사이 간격"), "")

    def test_missing_component_fails(self):
        nodes = [entry for entry in make_nodes() if entry["guid"] != guid("3:4")]

        for options in (["1:2"], ["--list"]):
            with self.subTest(options=options):
                code, _, errors = self.run_script(pack_copy(nodes), *options)
                self.assertEqual(code, 1)
                self.assertIn("컴포넌트", errors)

    def test_broken_input_fails(self):
        good = pack_copy(make_nodes())
        payload = good.split("(figma)")[1].split("(/figma)")[0]
        cases = {"복사 데이터 없음": "<p>글</p>", "머리말 다름": good.replace(payload, base64.b64encode(b"other-fmt" * 4).decode()), "중간에서 끝남": good.replace(payload, payload[:len(payload) // 2 // 4 * 4])}

        for name, content in cases.items():
            with self.subTest(name=name):
                code, output, errors = self.run_script(content, "1:2")
                self.assertEqual((code, output), (2, ""))
                self.assertIn("figma-read:", errors)

    def test_unknown_node_and_options(self):
        self.assertEqual(self.run_script(pack_copy(make_nodes()), "9:9")[0], 2)
        self.assertEqual(self.run_script(pack_copy(make_nodes()), "1:2", "--nope")[0], 2)

    def test_applescript_clipboard(self):
        wrapped = f"«data HTML{pack_copy(make_nodes()).encode('utf-8').hex().upper()}»"

        self.assertEqual(self.run_script(wrapped, "1:2")[1], self.run_script(pack_copy(make_nodes()), "1:2")[1])

    def test_zstd_body(self):
        check = subprocess.run([NODE, "-p", "typeof require('zlib').zstdCompressSync"], capture_output=True, text=True)

        if check.stdout.strip() != "function":
            self.skipTest("이 node 에 zstd 가 없음")

        def compress(data):
            script = "const fs=require('fs');fs.writeSync(1,require('zlib').zstdCompressSync(fs.readFileSync(0)))"
            return subprocess.run([NODE, "-e", script], input=data, capture_output=True, check=True).stdout

        self.assertEqual(self.run_script(pack_copy(make_nodes(), compress), "1:2")[0], 0)

    def write_screen(self, rows):
        """measure.js 가 내는 꼴. rows: (요소, 종류, 자리, {항목: 값})"""
        columns = ["번호", "부분", "프레임 · 조건", "요소", "종류", "항목", "기준 값", "화면 값", "판정", "근거", "읽은 때"]
        lines = [["1", "대조", "", name, kind, item, "", value, "", f"`{path}`", "2026-01-02 11:00"] for name, kind, path, values in rows for item, value in values.items()]

        return self.write("screen.tsv", "\n".join("\t".join(cells) for cells in [columns, *lines]))

    def list_screen(self, count=100):
        """make_list_nodes 를 그린 화면. 줄이 count 개고 줄 높이가 같다"""
        def place(left, right, middle):
            return f"왼쪽 {left} · 가운데 {(left + right) / 2} · 오른쪽 {right} · 첫 줄 {middle}"

        rows = [("카드", "상자", "div", {"크기": f"400×{240 + count * 40}", "배경": "#ffffff", "자리": "왼쪽 0 · 가운데 200 · 오른쪽 400 · 위 0"})]
        rows += [(f"갈래 {name}", "글자", f"p:nth-of-type({index})", {"갈래": f"갈래 {name}", "글꼴": "14/22 500", "자리": place(left, left + 30, 31)})
                 for index, (name, left) in enumerate(zip("가나다라", (20, 54.3, 115.6, 161.9)), 1)]
        rows.append(("ul", "목록", "ul", {"건수": str(count), "줄마다 위": "/".join(str(60 + index * 40) for index in range(count)), "끝": str(60 + count * 40)}))

        for index in range(count):
            name = {0: "짧은 이름", 2: "가장 긴 이름이 적힌 줄"}.get(index, f"이름 {index}")
            middle = 71 + index * 40
            rows += [
                (f"칸 {index}", "칸", f"ul > li:nth-of-type({index + 1}) > div:nth-of-type(1)", {"폭": "120"}),
                (f"날짜 {index}", "글자", f"ul > li:nth-of-type({index + 1}) > div:nth-of-type(1) > b", {"갈래": f"01-{index + 1:02}", "글꼴": "14/22 500", "자리": place(20, 53.5, middle)}),
                (f"넓은 칸 {index}", "칸", f"ul > li:nth-of-type({index + 1}) > div:nth-of-type(2)", {"폭": "240"}),
                (f"이름 {index}", "글자", f"ul > li:nth-of-type({index + 1}) > div:nth-of-type(2) > b", {"갈래": name, "글꼴": "14/22 500", "자리": place(140, 200, middle)}),
            ]

        return [*rows, ("모두 보기", "글자", "i", {"갈래": "모두 보기", "글꼴": "14/22 500", "자리": place(20, 70, 91 + count * 40)})]

    def test_draft_pairs_and_list_join(self):
        screen = self.write_screen(self.list_screen())
        code, output, errors = self.run_script(pack_copy(make_list_nodes()), "7:2", "--screen", screen, "--draft-pairs")
        pairs = {line.split("\t")[2]: line.split("\t")[1] for line in output.splitlines()}

        self.assertEqual(code, 0, errors)
        self.assertEqual({name: pairs[name] for name in ("할 일 카드", "갈래 라", "짧은 이름", "가장 긴 이름이 적힌 줄", "모두 보기")}, {
            "할 일 카드": "카드", "갈래 라": "갈래 라", "짧은 이름": "이름 0", "가장 긴 이름이 적힌 줄": "이름 2", "모두 보기": "모두 보기"})

        _, rows, errors = self.read_rows(make_list_nodes(), "7:2", "--screen", screen, "--pairs", self.write("pairs.tsv", output))
        shown = {(row["요소"], row["항목"]): row["화면 값"] for row in rows}
        self.assertEqual(shown[("줄 묶음", "건수")], "100")
        self.assertIn(" · 자리를 0,-4060 옮김", next(row["근거"] for row in rows if (row["요소"], row["항목"]) == ("모두 보기", "자리")))
        self.assertEqual(shown[("가장 긴 이름이 적힌 줄", "자리")], "왼쪽 140 · 줄 위에서 첫 줄 11")
        self.assertEqual(shown[("모두 보기", "자리")], "왼쪽 20 · 목록 아래 첫 줄 31")
        self.assertEqual([row["요소"] for row in rows if row["기준 값"] == "없음" and row["항목"] == "있고 없음"], [])

    # 시안의 프레임이 화면에서 잰 상자보다 넓으면 그만큼 옮겨 견준다
    def test_shifted_root(self):
        nodes = [entry if entry["guid"] != guid("7:2") else {**entry, "fillPaints": []} for entry in make_list_nodes()]
        nodes.append(node("7:6", "7:2", "0", "RECTANGLE", "판", (376, 400), (24, 0), fillPaints=[paint("ffffff")], stackPositioning="ABSOLUTE"))
        screen = self.write_screen([("판", "상자", "div", {"크기": "376×400", "자리": "왼쪽 0 · 가운데 188 · 오른쪽 376 · 위 0"}),
                                    ("모두 보기", "글자", "i", {"갈래": "모두 보기", "자리": "왼쪽 -4 · 가운데 21 · 오른쪽 46 · 첫 줄 251", "줄 수": "2"})])
        _, rows, errors = self.read_rows(nodes, "7:2", "--screen", screen, "--every-row", "7:4", "--pairs", self.write("pairs.tsv", "7:6\t판\n7:5\t모두 보기\n"))

        self.assertIn("24,0 만큼", errors)
        self.assertIn("/ `i` · 자리를 24,0 옮김", next(row["근거"] for row in rows if (row["요소"], row["항목"]) == ("모두 보기", "자리")))
        self.assertEqual([(row["항목"], row["기준 값"], row["화면 값"]) for row in rows if row["요소"] == "모두 보기" and row["항목"] in ("자리", "줄 수")],
                         [("자리", "왼쪽 20 · 첫 줄 251", "왼쪽 20 · 첫 줄 251"), ("줄 수", "1", "2")])

    def test_element_only_on_screen(self):
        screen = self.write_screen([
            ("저장", "누르는 것", "a > button", {"배경": "#eeeeee", "자리": "왼쪽 300 · 가운데 340 · 오른쪽 380 · 위 150", "누르면": ""}),
            ("도움말", "누르는 것", "i", {"배경": "#ffffff", "글자색": "#000000", "자리": "왼쪽 0 · 가운데 5 · 오른쪽 10 · 위 0", "누르면": "", "올렸을 때": ""}),
            ("감싼 링크", "누르는 것", "a", {"배경": "없음", "글자색": "#000000", "자리": "왼쪽 0 · 가운데 5 · 오른쪽 10 · 위 0", "누르면": "새 창", "올렸을 때": ""}),
        ])
        _, rows, _ = self.read_rows(make_nodes(), "1:2", "--screen", screen, "--pairs", self.write("pairs.tsv", "1:6\t저장\n"))

        self.assertEqual([(row["항목"], row["기준 값"], row["화면 값"]) for row in rows if row["요소"] == "도움말"], [("있고 없음", "없음", "있음")])
        self.assertEqual([(row["종류"], row["항목"], row["기준 값"], row["화면 값"]) for row in rows if row["요소"] == "감싼 링크"], [("누르는 자리", "누르면", "", "새 창"), ("누르는 자리", "올렸을 때", "", "")])

    # 화면에만 있는 색 상자도 줄로 나온다. 모양 없는 감싸개와, 이미 적은 요소에 겹쳐 그린 상자는 뺀다
    def test_box_only_on_screen(self):
        def box(name, path, left, **look):
            return (name, "상자", path, {"크기": "24×24", "그림자": "없음", "배경": "없음", **look, "자리": f"왼쪽 {left} · 가운데 {left + 12} · 오른쪽 {left + 24} · 위 110"})

        screen = self.write_screen([
            box("짝", "b", 300, 배경="#eeeeee"),
            box("짝의 바탕", "b > i", 300, 배경="#dddddd"),
            box("빈 사진", "u", 0, 배경="#dddddd"),
            box("그림자 판", "s", 40, 그림자="0 2 4 0 #000000@0.1"),
            box("두른 판", "em", 80),
            ("두른 판", "선", "em", {"있고 없음": "있음", "색": "#dddddd"}),
            box("감싸개", "div", 120),
            box("흐린 감싸개", "q", 300, 투명도="50%"),
        ])
        _, rows, errors = self.read_rows(make_nodes(), "1:2", "--screen", screen, "--pairs", self.write("pairs.tsv", "1:6\t짝\n"))

        self.assertEqual([(row["요소"], row["종류"], row["항목"], row["화면 값"]) for row in rows if row["기준 값"] == "없음" and row["항목"] == "있고 없음"],
                         [(name, "상자", "있고 없음", "있음") for name in ("빈 사진", "그림자 판", "두른 판", "흐린 감싸개")])
        self.assertIn("상자 1개: 「짝의 바탕」", errors)

    # 가상 요소의 선은 그 요소의 선이고, 요소에 선이 따로 있으면 잇지 않고 알린다
    def test_pseudo_line_belongs_to_element(self):
        def join(*lines):
            screen = self.write_screen([("머리", "상자", "div", {"그림자": "없음", "자리": "왼쪽 16 · 가운데 200 · 오른쪽 384 · 위 50"}),
                                        *[(name, "선", path, {"있고 없음": "있음", "어느 변": "아래", "굵기": width}) for name, path, width in lines]])
            _, rows, errors = self.read_rows(make_nodes(), "1:2", "--screen", screen, "--pairs", self.write("pairs.tsv", "1:5\t머리\n"))
            row = next(row for row in rows if (row["요소"], row["항목"]) == ("머리 줄", "굵기"))
            return row["화면 값"], "`div::after`" in row["근거"], "잇지 않은 가상 요소의 선" in errors

        own, after = ("머리", "div", "1"), ("머리 ::after", "div::after", "2")
        self.assertEqual(join(after), ("2", True, False))
        self.assertEqual(join(own, after), ("1", False, True))

    # 여백을 다른 상자에 주었어도 안의 자리가 같으면 같은 모양이고, 자리가 다르면 그 줄이 남는다
    def test_spacing_on_other_box(self):
        def join(left):
            screen = self.write_screen([
                ("표", "상자", "div", {"크기": "400×200", "안쪽 여백": "0/0/0/0", "사이 간격": "0", "자리": "왼쪽 0 · 가운데 200 · 오른쪽 400 · 위 0"}),
                ("제목", "글자", "div > b", {"갈래": "할 일 목록", "자리": f"왼쪽 {left} · 가운데 30 · 오른쪽 60 · 첫 줄 11"})])
            _, rows, errors = self.read_rows(make_nodes(), "1:2", "--screen", screen, "--pairs", self.write("pairs.tsv", "1:2\t표\n1:3\t제목\n"))
            return self.items(rows, "목록 표", "상자"), errors

        items, errors = join(0)
        self.assertFalse({"안쪽 여백", "사이 간격"} & items)
        self.assertIn("「목록 표」 안쪽 여백 16/16/16/16 ↔ 0/0/0/0", errors)
        self.assertTrue({"안쪽 여백", "사이 간격"} <= join(4)[0])

    # 화면이 바탕과 누르는 요소를 나눠 그렸으면 둘을 이어 적는다
    def test_pair_with_two_screen_elements(self):
        screen = self.write_screen([("글", "누르는 것", "button", {"배경": "없음", "글자색": "#0000ff", "자리": "왼쪽 300 · 가운데 340 · 오른쪽 380 · 위 150"}),
                                    ("바탕", "상자", "div", {"배경": "#eeeeee", "모서리": "둥글게", "자리": "왼쪽 300 · 가운데 340 · 오른쪽 380 · 위 150"})])
        _, rows, _ = self.read_rows(make_nodes(), "1:2", "--screen", screen, "--pairs", self.write("pairs.tsv", "1:6\t글 + 바탕\n"))
        shown = {(row["종류"], row["항목"]): row["화면 값"] for row in rows if row["요소"] == "저장 버튼"}

        self.assertEqual((shown[("누르는 것", "배경")], shown[("누르는 것", "글자색")], shown[("상자", "모서리")]), ("#eeeeee", "#0000ff", "둥글게"))

    def test_join_with_screen_rows(self):
        columns = ["번호", "부분", "프레임 · 조건", "요소", "종류", "항목", "기준 값", "화면 값", "판정", "근거", "읽은 때"]
        screen = [
            ["1", "대조", "", "저장", "누르는 것", "배경", "", "#eeeeee", "", "`button`", "2026-01-02 11:00"],
            ["2", "대조", "", "저장", "글자", "색", "", "#0000ff", "", "`button`", "2026-01-02 11:00"],
            ["3", "대조", "", "도움말", "누르는 것", "배경", "", "#ffffff", "", "`a`", "2026-01-02 11:00"],
            ["4", "대조", "", "도움말", "누르는 것", "자리", "", "왼쪽 0 · 가운데 5 · 오른쪽 10 · 위 0", "", "`a`", "2026-01-02 11:00"],
            ["5", "대조", "", "도움말", "글자", "색", "", "#000000", "", "`a`", "2026-01-02 11:00"],
        ]
        screen_path = self.write("screen.tsv", "\n".join("\t".join(cells) for cells in [columns, *screen]))
        pairs_path = self.write("pairs.tsv", "1:6\t저장\nI1:6;3:3\t저장\n1:4\t없음\n")
        code, rows, errors = self.read_rows(make_nodes(), "1:2", "--screen", screen_path, "--pairs", pairs_path)

        self.assertEqual(code, 0, errors)
        button = next(row for row in rows if (row["요소"], row["항목"], row["종류"]) == ("저장 버튼", "배경", "누르는 것"))
        self.assertEqual((button["기준 값"], button["화면 값"], button["읽은 때"]), ("#eeeeee", "#eeeeee", "2026-01-02 11:00"))
        self.assertEqual([(row["항목"], row["기준 값"], row["화면 값"], row["읽은 때"]) for row in rows if row["요소"] == "칸막이"], [("있고 없음", "있음", "없음", "2026-01-02 11:00")])
        self.assertEqual([(row["항목"], row["기준 값"], row["화면 값"]) for row in rows if row["요소"] == "도움말"], [("있고 없음", "없음", "있음")])

        wrong = self.write("wrong.tsv", "1:6\t없는 요소\n")
        self.assertEqual(self.read_rows(make_nodes(), "1:2", "--screen", screen_path, "--pairs", wrong)[0], 2)


if __name__ == "__main__":
    unittest.main()
