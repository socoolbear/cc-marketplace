#!/usr/bin/env python3
"""Figma 스냅샷 시험 — Figma 주소 풀기, 지어낸 스냅샷 두 폴더 견주기, 연결 없음 오류. 네트워크 없음.

  python3 tests/test_figma_snapshot.py
"""

import glob
import json
import os
import subprocess
import sys
import tempfile
import unittest

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = glob.glob(os.path.join(PLUGIN_ROOT, "skills", "*", "scripts", "figma-snapshot"))[0]
FAKE_URL = "https://www.figma.com/design/abc123/Sample?node-id=12-34"
ASSET_A = "https://www.figma.com/api/mcp/asset/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
ASSET_B = "https://www.figma.com/api/mcp/asset/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
METADATA = (
    '<frame id="12:34" name="화면" x="0" y="0" width="320" height="200">\n'
    '<text id="12:35" name="제목" x="16" y="20" width="100" height="24"/>\n'
)


def make_code(asset=ASSET_A, card_class="flex p-4", title_class="text-sm font-bold", title="제목 글", annotations=""):
    return (
        f'const assetPathPrefix = "{asset}";\n'
        "const imgIcon = `${assetPathPrefix}/icon123.svg`;\n"
        f'<div className="{card_class}" data-node-id="12:34" data-name="카드" data-annotations="{annotations}">'
        f'<p data-node-id="12:35" className="{title_class}" data-name="제목">{title}</p></div>\n'
    )


def write_file(folder, name, content):
    path = os.path.join(folder, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    mode = "wb" if isinstance(content, bytes) else "w"

    with open(path, mode, **({} if isinstance(content, bytes) else {"encoding": "utf-8"})) as target:
        target.write(content)


def make_snapshot(folder, metadata=METADATA, code=None, notes=None, variables=None, shots=None, expanded=None):
    write_file(folder, "metadata.xml", metadata)
    write_file(folder, "context/12:34.code.tsx", make_code() if code is None else code)
    write_file(folder, "vars/12:34.json", json.dumps({"--color-text": "#131517"} if variables is None else variables))
    write_file(folder, "shots/12:34.png", b"png-one" if shots is None else shots)

    if notes is not None:
        write_file(folder, "context/12:34.notes.txt", notes)

    for name, text in (expanded or {}).items():
        write_file(folder, f"expanded/{name}.xml", text)


class FigmaSnapshotTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, *arguments, env=None):
        return subprocess.run([sys.executable, SCRIPT, *arguments], capture_output=True, text=True, env=env)

    def link(self, url):
        result = self.run_script("link", url)
        return result.returncode, result.stdout.rstrip("\n"), result.stderr

    # 1. Figma 주소 풀기
    def test_link_design_with_node_id(self):
        code, output, _ = self.link("https://www.figma.com/design/abc123/Sample?node-id=12-34&m=dev")
        self.assertEqual(code, 0)
        self.assertEqual(output, "abc123\t12:34")

    def test_link_encoded_colon(self):
        code, output, _ = self.link("https://www.figma.com/design/abc123/Sample?node-id=12%3A34")
        self.assertEqual(code, 0)
        self.assertEqual(output, "abc123\t12:34")

    def test_link_branch_uses_branch_key(self):
        code, output, _ = self.link("https://www.figma.com/design/abc123/branch/branch456/Sample")
        self.assertEqual(code, 0)
        self.assertEqual(output, "branch456\t")

    def test_link_file_and_proto(self):
        self.assertEqual(self.link("https://www.figma.com/file/abc123/Sample")[:2], (0, "abc123\t"))
        self.assertEqual(self.link("https://www.figma.com/proto/abc123/Sample")[:2], (0, "abc123\t"))

    def test_link_make_defaults_to_root_node(self):
        self.assertEqual(self.link("https://www.figma.com/make/make789/Sample")[:2], (0, "make789\t0:1"))

    def test_link_without_node_id(self):
        code, output, _ = self.link("https://www.figma.com/design/abc123/Sample")
        self.assertEqual(code, 0)
        self.assertEqual(output, "abc123\t")

    def test_link_rejects_other_sites(self):
        code, _, error = self.link("https://example.com/design/abc123/Sample")
        self.assertEqual(code, 2)
        self.assertIn("figma-snapshot:", error)

    def test_no_usage(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 2)
        self.assertIn("figma-snapshot:", result.stderr)

    # 2. 스냅샷 견주기
    def diff(self, old_parts=None, new_parts=None):
        old_folder = os.path.join(self.root, "old")
        new_folder = os.path.join(self.root, "new")
        make_snapshot(old_folder, **(old_parts or {}))
        make_snapshot(new_folder, **(new_parts or {}))
        return self.run_script("diff", old_folder, new_folder)

    def test_equal_snapshots(self):
        result = self.diff()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("바뀐 것 없음", result.stdout)

    def test_metadata_size_and_position_change(self):
        moved = METADATA.replace('x="0" y="0" width="320"', 'x="0" y="10" width="360"')
        result = self.diff(new_parts={"metadata": moved})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("노드 12:34 「화면」", result.stdout)
        self.assertIn("width 320 → 360", result.stdout)
        self.assertIn("y 0 → 10", result.stdout)

    def test_metadata_added_node(self):
        added = METADATA + '<text id="12:36" name="꼬리" x="0" y="0" width="10" height="10"/>\n'
        result = self.diff(new_parts={"metadata": added})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("구조: 노드 새로 생김 1개", result.stdout)
        self.assertIn("12:36", result.stdout)

    def test_class_tokens_change(self):
        old_code = make_code(card_class="flex p-4 red")
        new_code = make_code(card_class="flex p-4 bg-blue")
        result = self.diff(old_parts={"code": old_code}, new_parts={"code": new_code})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("클래스 +bg-blue -red", result.stdout)

    def test_text_change(self):
        result = self.diff(new_parts={"code": make_code(title="새 제목")})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("글 「제목 글」 → 「새 제목」", result.stdout)

    def test_annotations_change(self):
        result = self.diff(new_parts={"code": make_code(annotations="누르면 연다")})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("data-annotations", result.stdout)
        self.assertIn("누르면 연다", result.stdout)

    def test_variables_change(self):
        result = self.diff(new_parts={"variables": {"--color-text": "#ffffff"}})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("변수 --color-text: #131517 → #ffffff", result.stdout)

    def test_screenshot_hash_change(self):
        result = self.diff(new_parts={"shots": b"png-two"})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("스크린샷 바뀜: 12:34", result.stdout)

    def test_asset_uuid_only_is_not_a_change(self):
        result = self.diff(old_parts={"code": make_code(asset=ASSET_A)}, new_parts={"code": make_code(asset=ASSET_B)})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("바뀐 것 없음", result.stdout)

    def test_expanded_xml_change(self):
        old_xml = '<frame id="12:36" name="펼친" x="0" y="0" width="50" height="20"/>\n'
        new_xml = old_xml.replace('width="50"', 'width="60"')
        result = self.diff(old_parts={"expanded": {"12:36": old_xml}}, new_parts={"expanded": {"12:36": new_xml}})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("노드 12:36 「펼친」", result.stdout)
        self.assertIn("width 50 → 60", result.stdout)

    def test_notes_change(self):
        result = self.diff(old_parts={"notes": "한 줄\n"}, new_parts={"notes": "한 줄\n두 줄\n"})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("안내 글(12:34) 바뀜 — 줄 1개 → 2개", result.stdout)

    # 3. 연결이 없으면 이유를 내고 토큰을 찍지 않는다 (실제 키체인을 읽지 않게 시험용 통로를 준다)
    def fetch_with_credentials(self, credentials_file):
        out = os.path.join(self.root, "out")
        env = {
            "PATH": os.environ.get("PATH", ""),
            "HOME": self.root,
            "FIGMA_MCP_CREDENTIALS_FILE": credentials_file,
        }
        return self.run_script("fetch", FAKE_URL, "--out", out, env=env)

    def test_fetch_without_credentials_file(self):
        missing = os.path.join(self.root, "missing.json")
        result = self.fetch_with_credentials(missing)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Figma MCP 연결이 없다", result.stderr)

    def test_fetch_expired_token_is_not_printed(self):
        credentials = os.path.join(self.root, "credentials.json")
        token = "fake-secret-token-xyz"
        write_file(self.root, "credentials.json", json.dumps({
            "mcpOAuth": {"figma|abc": {"accessToken": token, "serverUrl": "https://example.invalid/mcp", "expiresAt": 1}},
        }))
        result = self.fetch_with_credentials(credentials)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Figma MCP 연결이 없다", result.stderr)
        self.assertNotIn(token, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
