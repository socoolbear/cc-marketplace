#!/usr/bin/env bash
#
# 저장소 스크립트 시험 — verify.sh 의 「시험 묶음 유무」 검사를 본다.
# 임시 git 저장소에 verify.sh 사본과 지어낸 플러그인 (sample) 을 두고 사본을 실제로 돌려 종료 코드와 출력을 본다.
# 임시 저장소에는 scripts/tests/run.sh 를 넣지 않는다 (사본이 이 시험을 다시 부르지 않게).
#
#   bash scripts/tests/run.sh

set -uo pipefail

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# mktemp 이 실패하면 cd "" 가 지금 폴더에 남아 정리 단계가 저장소를 지운다 — 빈 값이면 바로 멈춘다
readonly WORK="$(tmpDir="$(mktemp -d)" && [[ -n "${tmpDir}" ]] && cd "${tmpDir}" && pwd -P)"
[[ -n "${WORK}" ]] || { echo "임시 폴더를 만들지 못했다 (mktemp)" >&2; exit 1; }

trap 'rm -rf "${WORK}"' EXIT

# 사용자 · 장비의 git 설정과 바깥 저장소를 가리키는 변수에 기대지 않는다
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

passed=0
failed=0
repoCount=0
REPO=""
OUT=""
STATUS=0

ok() {
  passed=$((passed + 1))
  echo "ok   $1"
}

fail() {
  failed=$((failed + 1))
  echo "FAIL $1 — $2"
}

# writeFile <저장소 기준 경로> <내용>
writeFile() {
  mkdir -p "$(dirname "${REPO}/$1")"
  printf '%s\n' "$2" > "${REPO}/$1"
}

commitAll() {
  git -C "${REPO}" add -A
  git -C "${REPO}" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm fixture
}

# 코드가 없는 플러그인 하나를 담은 새 저장소를 만들고 REPO 에 담는다
newRepo() {
  repoCount=$((repoCount + 1))
  REPO="${WORK}/repo-${repoCount}"

  mkdir -p "${REPO}/scripts"
  git -C "${REPO}" init -q
  # XDG 자리의 전역 ignore 는 GIT_CONFIG_GLOBAL 로 꺼지지 않는다
  git -C "${REPO}" config core.excludesFile /dev/null
  cp "${REPO_ROOT}/scripts/verify.sh" "${REPO}/scripts/verify.sh"
  writeFile .claude-plugin/marketplace.json '{"plugins": [{"name": "sample"}]}'
  writeFile plugins/sample/.claude-plugin/plugin.json '{"name": "sample"}'
}

runVerify() {
  OUT="$(bash "${REPO}/scripts/verify.sh" 2>&1)"
  STATUS=$?
}

# 실패 까닭에 담는 사본 출력은 들여 쓴다 — 줄 머리의 FAIL 이 이 시험의 실패로 세지 않게
describeRun() {
  echo "종료 ${STATUS}"
  echo "${OUT}" | LC_ALL=C sed 's/^/  /'
}

expectPass() {
  runVerify

  if [[ "${STATUS}" -eq 0 ]]; then
    ok "$1"
  else
    fail "$1" "$(describeRun)"
  fi
}

# reportsOnlyMissing <문제 줄> — 「시험 묶음 유무」 하나만 실패하고 그 문제 줄이 나왔는지
reportsOnlyMissing() {
  [[ "${STATUS}" -eq 1 && "${OUT}" == *"$1"* ]] || return 1

  [[ "${OUT}" == *"FAIL 시험 묶음 유무"* && "${OUT}" == *"실패 1건"* ]]
}

# expectMissing <이름> <첫 코드 파일>
expectMissing() {
  local problem="sample: 코드 ($2) 가 있는데 tests/run.sh 가 없다 — 시험을 만들거나 docs/evolution/sample.md 에 \"시험 없음: <이유>\" 줄을 적는다"

  runVerify

  if reportsOnlyMissing "${problem}"; then
    ok "$1"
  else
    fail "$1" "$(describeRun)"
  fi
}

# ① 코드가 있는 세 자리, ② 시험을 두면 통과
for codeFile in plugins/sample/hooks/guard.sh plugins/sample/bin/tool plugins/sample/skills/x/scripts/build.py; do
  newRepo
  writeFile "${codeFile}" "# 코드"
  commitAll
  expectMissing "시험 없음: ${codeFile}" "${codeFile}"

  writeFile plugins/sample/tests/run.sh "exit 0"
  expectPass "시험 있음: ${codeFile}"
done

# ③ ④ 예외 표시
newRepo
writeFile plugins/sample/hooks/guard.sh "# 코드"
writeFile docs/evolution/sample.md $'# sample\n\n시험 없음: 손으로 확인한다'
expectPass "예외: 이유가 있는 줄"

for record in "시험 없음:" "시험 없음:    " "이 플러그인은 시험 없음: 손으로 확인한다" "- 시험 없음: 손으로 확인한다"; do
  writeFile docs/evolution/sample.md "${record}"
  expectMissing "예외 아님: '${record}'" plugins/sample/hooks/guard.sh
done

# ⑤ 데이터 · 문서만
newRepo
writeFile plugins/sample/hooks/hooks.json '{}'
expectPass "코드 아님: hooks.json 만"

newRepo
writeFile plugins/sample/skills/x/SKILL.md "# x"
writeFile plugins/sample/skills/x/scripts/notes.md "# 메모"
writeFile plugins/sample/skills/x/scripts/words.txt "낱말"
expectPass "코드 아님: 스킬 문서만"

# ⑥ 커밋하지 않은 새 스크립트
newRepo
commitAll
writeFile plugins/sample/hooks/new.sh "# 코드"
expectMissing "커밋하지 않은 새 스크립트" plugins/sample/hooks/new.sh

# ⑦ 무시되는 파일 · 지운 파일
newRepo
writeFile .gitignore "__pycache__/"
writeFile plugins/sample/hooks/__pycache__/guard.pyc "캐시"
expectPass "gitignore 된 파일만"

newRepo
writeFile plugins/sample/hooks/old.sh "# 코드"
commitAll
rm "${REPO}/plugins/sample/hooks/old.sh"
expectPass "커밋 뒤 지운 파일"

echo "검사 $((passed + failed))건 · 실패 ${failed}건"

[[ "${failed}" -eq 0 ]]
