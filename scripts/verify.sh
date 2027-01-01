#!/usr/bin/env bash
# AGENTS.md 「검증 명령」 여섯 가지를 한 번에 돈다. 로컬과 GitHub Actions 가 같이 쓴다.
set -euo pipefail

cd "$(dirname "$0")/.."

failures=0

fail() {
  echo "FAIL $*"
  failures=$((failures + 1))
}

# showFailedLines — 시험 출력 (stdin) 에서 실패한 줄과 바로 뒤에 이어지는 까닭 (여러 줄인 기대 값 · 실제 값, unittest 출력) 을 낸다.
# 실패 줄부터 다음 통과 줄이나 집계 줄 앞까지다. 시험마다 꼴이 다르다 — 실패는 모두 "FAIL <이름> — <까닭>" 이고 (Python 시험이 죽으면 Traceback),
# 통과는 taskspace 가 PASS, 나머지가 ok 다. 까닭에 섞인 unittest 의 통과 줄 ("… ... ok") 은 빼되, FAIL 줄 끝에 붙은 것은 남긴다
showFailedLines() {
  LC_ALL=C awk '
    /^(PASS |ok   |건너뜀 |---$|통과 [0-9]+ · 실패 |검사 [0-9]+건 · 실패 )/ { failing = 0 }
    /^(FAIL[: ]|ERROR: |Traceback \(most recent call last\):)/ { failing = 1 }
    failing && (/^FAIL / || !/ \.\.\. ok$/)
  '
}

echo "== 매니페스트 JSON 파싱"
for manifest in .claude-plugin/marketplace.json plugins/*/.claude-plugin/plugin.json; do
  python3 -m json.tool "${manifest}" >/dev/null || fail "JSON ${manifest}"
done

echo "== 버전 일치"
python3 - <<'PY' || fail "버전 일치"
import glob, json, sys

listed = {entry["name"]: entry.get("version") for entry in json.load(open(".claude-plugin/marketplace.json"))["plugins"]}
plugin_dirs = {path.split("/")[1] for path in glob.glob("plugins/*/.claude-plugin/plugin.json")}
problems = [f"목록과 폴더가 다름: {name}" for name in sorted(set(listed) ^ plugin_dirs)]

for name in sorted(plugin_dirs & set(listed)):
    version = json.load(open(f"plugins/{name}/.claude-plugin/plugin.json")).get("version")
    if version != listed[name]:
        problems.append(f"{name}: plugin.json {version} != marketplace.json {listed[name]}")

for problem in problems:
    print(problem)

sys.exit(1 if problems else 0)
PY

echo "== 스킬 내부 링크 실재"
python3 - <<'PY' || fail "스킬 내부 링크"
import glob, os, re, sys

link_pattern = re.compile(r"\]\(([^)\s]+)\)")
documents = glob.glob("plugins/*/skills/*/**/*.md", recursive=True) + glob.glob(".claude/skills/*/**/*.md", recursive=True)
broken = []

for document in documents:
    for target in link_pattern.findall(open(document, encoding="utf-8").read()):
        if re.match(r"^(https?:|mailto:|#|/|<)", target):
            continue

        path = os.path.normpath(os.path.join(os.path.dirname(document), target.split("#")[0]))

        if not os.path.exists(path):
            broken.append(f"{document} → {target}")

for item in broken:
    print(item)

sys.exit(1 if broken else 0)
PY

echo "== 임시 폴더 지우기 보호"
# mktemp 로 만든 경로를 rm -r 하는 셸 파일은 mktemp 실패를 막아야 한다. 막지 않으면 빈 값이 되어
# 지금 폴더 (저장소) 를 지운다 (2026-11-21 시험 스크립트에서 실제 발생). 통과 조건 중 하나:
#   ⓐ 대입 줄에 || 실패 처리  ⓑ 다음 3줄 안에 -n/-z "${X}" 또는 ${X:?} 검사  ⓒ set -e 파일의 단순 대입 X=$(mktemp …)
# 한계: rm 줄에 직접 나온 변수만 본다. 파생 변수 (ROOT="${X}/…") 를 지우는 줄은 추적하지 않는다.
python3 - <<'PY' || fail "임시 폴더 지우기 보호"
import re, subprocess, sys

tracked = subprocess.run(["git", "ls-files"], capture_output=True, text=True).stdout.split()
rm_pattern = re.compile(r"\brm\s+-[A-Za-z]*r[A-Za-z]*\b(.*)")
variable_pattern = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)")
problems = []


def is_shell(path):
    if path.endswith(".sh"):
        return True

    if "/bin/" not in path and "/hooks/" not in path:
        return False

    try:
        return re.match(r"#!.*\b(ba|z)?sh\b", open(path, encoding="utf-8").readline()) is not None
    except (OSError, UnicodeDecodeError):
        return False


def is_guarded(lines, index, name, strict_errexit):
    assignment = lines[index]

    if "||" in assignment:
        return True

    check = re.compile(r"-[nz]\s+\"?\$\{?" + name + r"\}?\"?|\$\{" + name + r":\?")

    if any(check.search(line) for line in lines[index + 1:index + 4]):
        return True

    simple = re.compile(r"\b" + name + r"=\"?\$\(mktemp[^()]*\)\"?\s*(#.*)?$")

    return strict_errexit and simple.search(assignment.strip()) is not None


for path in filter(is_shell, tracked):
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except (OSError, UnicodeDecodeError):
        continue

    strict_errexit = any(re.match(r"\s*set\s+-[a-z]*e", line) for line in lines)
    removed = {name for line in lines for match in rm_pattern.finditer(line) for name in variable_pattern.findall(match.group(1))}

    for name in sorted(removed):
        for index, line in enumerate(lines):
            if re.search(r"\b" + name + r"=", line) and "mktemp" in line and not is_guarded(lines, index, name, strict_errexit):
                problems.append(f"{path}:{index + 1}: {name} 를 mktemp 로 만들고 rm -r 하는데 실패 처리가 없다")

for problem in problems:
    print(problem)

sys.exit(1 if problems else 0)
PY

echo "== 시험 묶음 유무"
# plugins/<n>/ 의 hooks · bin · skills/*/scripts 에 코드 (.json .md .txt 가 아닌 파일) 가 있으면 tests/run.sh 가 있어야 한다.
# 예외는 docs/evolution/<n>.md 에 줄 머리가 "시험 없음: " 이고 이유가 적힌 줄 하나뿐이다 — 그 밖의 글은 해석하지 않는다.
python3 - <<'PY' || fail "시험 묶음 유무"
import os, subprocess, sys

listing = subprocess.run(["git", "ls-files", "-z", "-co", "--exclude-standard", "--", "plugins"], capture_output=True, text=True, check=True).stdout
data_suffixes = (".json", ".md", ".txt")
exemption = "시험 없음: "
first_code = {}
problems = []


def is_code(path):
    parts = path.split("/")
    in_hooks_or_bin = len(parts) > 3 and parts[2] in ("hooks", "bin")
    in_skill_scripts = len(parts) > 5 and parts[2] == "skills" and parts[4] == "scripts"

    return (in_hooks_or_bin or in_skill_scripts) and not path.endswith(data_suffixes) and os.path.isfile(path)


def is_exempted(name):
    record = f"docs/evolution/{name}.md"

    if not os.path.isfile(record):
        return False

    lines = open(record, encoding="utf-8").read().splitlines()

    return any(line.startswith(exemption) and line[len(exemption):].strip() for line in lines)


for path in sorted(filter(is_code, listing.split("\0"))):
    first_code.setdefault(path.split("/")[1], path)

for name, path in sorted(first_code.items()):
    if os.path.isfile(f"plugins/{name}/tests/run.sh") or is_exempted(name):
        continue

    problems.append(f'{name}: 코드 ({path}) 가 있는데 tests/run.sh 가 없다 — 시험을 만들거나 docs/evolution/{name}.md 에 "시험 없음: <이유>" 줄을 적는다')

for problem in problems:
    print(problem)

sys.exit(1 if problems else 0)
PY

echo "== 시험"
# 없는 파일 (맞는 것이 없는 glob 포함) 은 건너뛴다. 플러그인에 시험이 없는 것은 위 「시험 묶음 유무」 가 잡는다
for suite in scripts/tests/run.sh plugins/*/tests/run.sh; do
  [[ -f "${suite}" ]] || continue

  if ! output="$(bash "${suite}" 2>&1)"; then
    echo "-- 실패한 줄 (${suite})"
    echo "${output}" | showFailedLines
    echo "-- 출력 끝 40줄 (${suite})"
    # 끝부분은 들여 쓴다 — health.sh 가 줄 머리의 FAIL 을 세므로 위에 나온 실패가 두 번 잡히지 않게 한다
    echo "${output}" | tail -40 | LC_ALL=C sed 's/^/  /'
    fail "시험 ${suite}"
    continue
  fi

  # 통과해도 돌지 못한 시험은 드러낸다
  echo "${output}" | LC_ALL=C grep '^건너뜀' || true
done

if [[ "${failures}" -gt 0 ]]; then
  echo "실패 ${failures}건"
  exit 1
fi

echo "모두 통과"
