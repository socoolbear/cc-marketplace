#!/usr/bin/env python3
"""Figma 복사 데이터 풀기 시험 — 지어낸 작은 화면을 fig-kiwi 꼴로 묶어 넣는다 (실제 복사 데이터를 쓰지 않는다).

  python3 tests/test_figma_read.py
"""

import base64
import glob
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
    "VariableValue": (MESSAGE, {"alias": "Alias", "colorValue": "Color", "floatValue": "float", "textDataValue": "TextData"}),
    "VariableData": (MESSAGE, {"value": "VariableValue"}),
    "ModeValue": (MESSAGE, {"variableData": "VariableData", "variableField": "string"}),
    "ModeValues": (MESSAGE, {"entries": "ModeValue[]"}),
    "Paint": (MESSAGE, {"type": "string", "color": "Color", "opacity": "float", "visible": "bool", "colorVar": "VariableData", "imageScaleMode": "string"}),
    "Number": (MESSAGE, {"value": "float", "units": "string"}),
    "FontName": (MESSAGE, {"family": "string", "style": "string"}),
    "TextData": (MESSAGE, {"characters": "string"}),
    "Effect": (MESSAGE, {"type": "string", "color": "Color", "offset": "Vector", "radius": "float", "spread": "float"}),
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
        "componentPropRefs": "PropertyReference[]",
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


def text(identifier, parent, position, characters, digits, **fields):
    return node(identifier, parent, position, "TEXT", characters, (60, 22), textData={"characters": characters}, fontSize=14.0,
                fontName={"family": "Sample Sans", "style": "Medium"}, lineHeight={"value": 22.0, "units": "PIXELS"}, textAlignHorizontal="LEFT",
                **{"fillPaints": [paint(digits)], **fields})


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
        node("1:6", "1:2", "d", "INSTANCE", "저장 버튼", (80, 32), (300, 150), annotations=[{"label": "누르면 저장한다"}],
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
        self.assertEqual([(row["구분"], row["프레임"], row["주소"]) for row in rows], [("프레임", "목록 표", "노드 1:2"), ("주석", "목록 표 · 주석 1", "노드 1:6")])
        self.assertEqual(rows[0]["레이어 수"], "7")
        self.assertNotIn("누르면 저장한다", str(rows))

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
            ("목록 표", "상자", "정렬"): "세로 시작/시작",
            ("할 일 목록", "글자", "갈래"): "할 일 목록",
            ("할 일 목록", "글자", "글꼴"): "14/22 500 (Sample Sans)",
            ("할 일 목록", "글자", "색"): "#1a2b3c",
            ("칸막이", "선", "길이"): "8",
            ("머리 줄", "선", "어느 변"): "아래",
            ("저장 버튼", "누르는 것", "부품"): "Button",
            ("저장 버튼", "누르는 것", "자리"): "300,150",
            ("저장 버튼", "누르는 것", "누르면"): "",
            ("저장 버튼", "상자", "모서리"): "둥글게",
            ("아이콘 자리", "아이콘", "이름"): "share",
            ("아이콘 자리", "아이콘", "색"): "#445566",
        }

        for key, value in expected.items():
            with self.subTest(key=key):
                self.assertEqual(self.value(rows, *key), value)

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

    def test_join_with_screen_rows(self):
        columns = ["번호", "부분", "프레임 · 조건", "요소", "종류", "항목", "기준 값", "화면 값", "판정", "근거", "읽은 때"]
        screen = [
            ["1", "대조", "", "저장", "누르는 것", "배경", "", "#eeeeee", "", "`button`", "2026-01-02 11:00"],
            ["2", "대조", "", "저장", "글자", "색", "", "#0000ff", "", "`button`", "2026-01-02 11:00"],
            ["3", "대조", "", "도움말", "누르는 것", "배경", "", "없음", "", "`a`", "2026-01-02 11:00"],
            ["4", "대조", "", "도움말", "글자", "색", "", "#000000", "", "`a`", "2026-01-02 11:00"],
        ]
        screen_path = self.write("screen.tsv", "\n".join("\t".join(cells) for cells in [columns, *screen]))
        pairs_path = self.write("pairs.tsv", "1:6\t저장\nI1:6;3:3\t저장\n1:4\t없음\n")
        code, rows, errors = self.read_rows(make_nodes(), "1:2", "--screen", screen_path, "--pairs", pairs_path)

        self.assertEqual(code, 0, errors)
        button = next(row for row in rows if (row["요소"], row["항목"], row["종류"]) == ("저장 버튼", "배경", "누르는 것"))
        self.assertEqual((button["기준 값"], button["화면 값"], button["읽은 때"]), ("#eeeeee", "#eeeeee", "2026-01-02 11:00"))
        self.assertEqual([(row["항목"], row["기준 값"], row["화면 값"]) for row in rows if row["요소"] == "칸막이"], [("있고 없음", "있음", "없음")])
        self.assertEqual([(row["항목"], row["기준 값"], row["화면 값"]) for row in rows if row["요소"] == "도움말"], [("있고 없음", "없음", "있음")])

        wrong = self.write("wrong.tsv", "1:6\t없는 요소\n")
        self.assertEqual(self.read_rows(make_nodes(), "1:2", "--screen", screen_path, "--pairs", wrong)[0], 2)


if __name__ == "__main__":
    unittest.main()
