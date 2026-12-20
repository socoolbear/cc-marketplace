#!/usr/bin/env python3
"""공개 저장소 산출물 검사 — 실제 홈 경로 · 비밀 값 패턴 · 선택 로컬 금지어를 찾으면 실패한다.

사용법:
  public-guard.py <paths...>

- 홈 경로: 사용자 홈의 실제 장비 경로로 보이는 형태 (/Users/<name>, /home/<name>, 홈 아래 code · workspace · projects · src 폴더)
- 비밀 값: 개인 키 머리, AWS 액세스 키, GitHub/Slack/OpenAI/Google 토큰 등 흔한 패턴
- 로컬 금지어: ~/.config/dotfiles/sensitive-words 가 있으면 한 줄 한 낱말로 읽어 대소문자 무시로 찾는다
발견한 값 자체는 출력하지 않고 파일 · 줄 번호 · 종류만 낸다. 발견이 있으면 종료 코드 1.
"""
import os
import re
import sys
from pathlib import Path

SKIPPED_DIR_NAMES = {".git", ".bares", "node_modules", "archive", ".venv", "dist", "build"}


class GuardError(Exception):
    pass

HOME_PATH_PATTERNS = (
    ("실제 홈 경로 (/Users/<name>)", re.compile(r"/Users/[A-Za-z0-9_-][A-Za-z0-9._-]*")),
    ("실제 홈 경로 (/home/<name>)", re.compile(r"/home/[A-Za-z0-9_-][A-Za-z0-9._-]*")),
    ("실제 홈 경로 (~/co" "de/…)", re.compile(r"~/co" r"de/")),
    ("실제 홈 경로 (~/work" "space/…)", re.compile(r"~/work" r"space/")),
    ("실제 홈 경로 (~/pro" "jects/…)", re.compile(r"~/pro" r"jects/")),
    ("실제 홈 경로 (~/s" "rc/…)", re.compile(r"~/s" r"rc/")),
)

SECRET_PATTERNS = (
    ("비밀 키 머리", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("AWS 액세스 키", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("GitHub 토큰", re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}")),
    ("GitHub 토큰", re.compile(r"github_pat_[A-Za-z0-9_]{20,}")),
    ("Slack 토큰", re.compile(r"xox[baprs]-[A-Za-z0-9-]{10,}")),
    ("OpenAI 토큰", re.compile(r"sk-(?:ant-)?[A-Za-z0-9_-]{20,}")),
    ("GitLab 토큰", re.compile(r"glpat-[A-Za-z0-9_-]{20,}")),
    ("Google API 키", re.compile(r"AIza[0-9A-Za-z_-]{35}")),
    (
        "비밀 값 대입",
        re.compile(r"(?i)(?:api[_-]?key|secret|token|password)\s*[:=]\s*[\"'][A-Za-z0-9_./+=-]{16,}[\"']"),
    ),
)


def sensitiveWordsPath():
    xdg = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")

    return Path(xdg) / "dotfiles" / "sensitive-words"


def loadSensitiveWords():
    path = sensitiveWordsPath()

    if not path.is_file():
        return []

    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except UnicodeDecodeError:
        raise GuardError(f"{path}: UTF-8 이 아니어서 로컬 금지어 목록을 읽지 못했습니다 — 검사 불가")
    except OSError as error:
        raise GuardError(f"{path}: 로컬 금지어 목록을 읽지 못했습니다 ({error}) — 검사 불가")

    words = []

    for line in lines:
        word = line.strip()

        if not word or word.startswith("#"):
            continue

        words.append(word.casefold())

    return sorted(set(words))


def collectFiles(paths, walkErrors):
    def recordWalkError(error):
        walkErrors.append(error)

    files = []

    for raw in paths:
        path = Path(raw)

        if not path.exists():
            files.append((path, False))
            continue

        if path.is_file():
            files.append((path, True))
            continue

        for root, dirnames, filenames in os.walk(path, onerror=recordWalkError):
            dirnames[:] = sorted(name for name in dirnames if name not in SKIPPED_DIR_NAMES)

            for filename in sorted(filenames):
                if filename in SKIPPED_DIR_NAMES:
                    continue
                files.append((Path(root) / filename, True))

    return files


def scanLines(path, lines, sensitiveWords):
    findings = []
    reported = set()

    for number, line in enumerate(lines, 1):
        for label, pattern in HOME_PATH_PATTERNS:
            if pattern.search(line):
                key = (number, label)
                if key not in reported:
                    findings.append((number, label))
                    reported.add(key)

        for label, pattern in SECRET_PATTERNS:
            if pattern.search(line):
                key = (number, label)
                if key not in reported:
                    findings.append((number, label))
                    reported.add(key)

        folded = line.casefold()

        for word in sensitiveWords:
            if word in folded:
                key = (number, "로컬 금지어")
                if key not in reported:
                    findings.append((number, "로컬 금지어"))
                    reported.add(key)

    return findings


def main():
    paths = sys.argv[1:]

    if not paths:
        print("사용법: public-guard.py <paths...>", file=sys.stderr)
        sys.exit(2)

    try:
        sensitiveWords = loadSensitiveWords()
    except GuardError as error:
        print(str(error), file=sys.stderr)
        print("실패 1건", file=sys.stderr)
        sys.exit(1)

    walkErrors = []
    files = collectFiles(paths, walkErrors)
    failureCount = len(walkErrors)

    for error in walkErrors:
        print(f"{error.filename}: 디렉터리를 읽지 못했습니다 ({error}) — 검사 불가", file=sys.stderr)

    for path, exists in files:
        if not exists:
            print(f"{path}: 경로 없음", file=sys.stderr)
            failureCount += 1
            continue

        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            print(f"{path}: UTF-8 이 아니어서 읽지 못했습니다 — 검사 불가", file=sys.stderr)
            failureCount += 1
            continue
        except OSError as error:
            print(f"{path}: 읽지 못했습니다 ({error}) — 검사 불가", file=sys.stderr)
            failureCount += 1
            continue

        for number, label in scanLines(path, text.splitlines(), sensitiveWords):
            print(f"{path}:{number}: {label}")
            failureCount += 1

    if failureCount > 0:
        print(f"실패 {failureCount}건", file=sys.stderr)
        sys.exit(1)

    print("통과: 공개 산출물 검사 이상 없음")


if __name__ == "__main__":
    main()
