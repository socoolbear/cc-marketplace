#!/usr/bin/env python3
"""harness-improve 정책 검사 — 대상별 쓰기 허용 여부를 판정한다.

사용법:
  policy-check.py <target> [--config FILE]

target=cc-marketplace 이고 설정 ~/.config/claude/harness-rebuild.json 의 marketplace_edits 가 allow 가 아니면
비0 으로 종료한다. marketplace_edits 가 없으면 ask 로 본다. 잘못된 값 · 깨진 설정은 조용히 ask 로 넘기지 않고
명시적 오류로 알린다 (종료 코드 2). --config 는 시험용이며 환경 변수로는 설정 경로를 덮지 않는다.
"""
import json
import os
import sys
from pathlib import Path

VALID_MARKETPLACE_EDITS = ("allow", "local-only", "ask")
TARGETS = ("device", "workspace", "repo", "cc-marketplace")


class ConfigError(Exception):
    pass


def usage():
    print("사용법: policy-check.py <device|workspace|repo|cc-marketplace> [--config FILE]", file=sys.stderr)


def parseArgs(argv):
    target = None
    configPath = None
    index = 0

    while index < len(argv):
        arg = argv[index]

        if arg in ("-h", "--help"):
            usage()
            sys.exit(0)

        if arg == "--config":
            if index + 1 >= len(argv) or not argv[index + 1].strip():
                usage()
                sys.exit(2)

            configPath = Path(os.path.expanduser(argv[index + 1]))
            index += 2
            continue

        if arg.startswith("--config="):
            value = arg.split("=", 1)[1]

            if not value.strip():
                usage()
                sys.exit(2)

            configPath = Path(os.path.expanduser(value))
            index += 1
            continue

        if arg.startswith("-") or target is not None:
            usage()
            sys.exit(2)

        target = arg
        index += 1

    if target is None or not target.strip():
        usage()
        sys.exit(2)

    return target, configPath


def configFilePath(override=None):
    if override:
        return override

    xdg = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")

    return Path(xdg) / "claude" / "harness-rebuild.json"


def loadMarketplaceEdits(override=None):
    path = configFilePath(override)

    if not path.exists():
        return "ask", path

    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ConfigError(f"설정 파일을 JSON 객체로 읽지 못했습니다: {path} ({error})")

    if not isinstance(data, dict):
        raise ConfigError(f"설정 파일이 JSON 객체가 아닙니다: {path}")

    edits = data.get("marketplace_edits", "ask")

    if edits not in VALID_MARKETPLACE_EDITS:
        raise ConfigError(
            f"marketplace_edits 값이 올바르지 않습니다: {edits!r} — allow | local-only | ask 중 하나여야 합니다 ({path})"
        )

    return edits, path


def main():
    target, configOverride = parseArgs(sys.argv[1:])

    if target not in TARGETS:
        print(f"알 수 없는 대상: {target} (device | workspace | repo | cc-marketplace)", file=sys.stderr)
        sys.exit(2)

    try:
        edits, configPath = loadMarketplaceEdits(configOverride)
    except ConfigError as error:
        print(f"오류: {error}", file=sys.stderr)
        sys.exit(2)

    if target != "cc-marketplace":
        print(f"허용: target={target} (marketplace_edits={edits})")
        return

    if edits == "allow":
        print(f"허용: target=cc-marketplace (marketplace_edits=allow, {configPath})")
        return

    print(
        f"차단: target=cc-marketplace 는 marketplace_edits=allow 일 때만 쓸 수 있습니다"
        f" (현재 {edits}, 설정 {configPath})",
        file=sys.stderr,
    )
    sys.exit(1)


if __name__ == "__main__":
    main()
