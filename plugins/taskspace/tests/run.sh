#!/usr/bin/env bash
# taskspace 시험 — 세션 시작 점검 (check) 과 요구 선언 (requires.txt · requires 명령), commit, 다른 장비로 옮기기 (handoff).
# 격리한 임시 폴더 안에 워크스페이스 · 가짜 HOME · 가짜 설치 기록 · 가짜 claude 를 만들어 돌린다.
# 실제 워크스페이스 · 설정 폴더는 건드리지 않는다. 스크립트는 /bin/bash (macOS 기본 3.2) 로 돌려 호환을 함께 본다.
#
# 사용법: tests/run.sh
set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly TS="${PLUGIN_ROOT}/skills/taskspace/scripts/taskspace.sh"
# mktemp 이 실패하면 cd "" 가 지금 폴더에 남아 정리 단계가 저장소를 지운다 — 빈 값이면 바로 멈춘다
readonly SANDBOX="$(tmpDir="$(mktemp -d)" && [[ -n "${tmpDir}" ]] && cd "${tmpDir}" && pwd -P)"
[[ -n "${SANDBOX}" ]] || { echo "임시 폴더를 만들지 못했다 (mktemp)" >&2; exit 1; }
readonly FAKE_HOME="${SANDBOX}/home"
readonly FAKE_CONFIG="${SANDBOX}/config"
readonly FAKE_BIN="${SANDBOX}/fakebin"
readonly NOJQ_BIN="${SANDBOX}/nojqbin"
readonly INSTALLED="${FAKE_CONFIG}/plugins/installed_plugins.json"
readonly BUNDLE="${SANDBOX}/bundle"          # 묶음 repo (꼭대기에 .git)
readonly GROUP="${BUNDLE}/grp"               # 그 안의 taskspace 루트
readonly DECLARED="${BUNDLE}/requires.txt"
readonly SOLO="${SANDBOX}/solo"              # 단독 워크스페이스 (루트가 곧 git repo)
readonly MARKER="${SANDBOX}/evaluated"       # 셸로 평가됐으면 생기는 파일

readonly JQ_DIR="$(dirname "$(command -v jq 2>/dev/null || echo /usr/bin/jq)")"   # jq 가 /usr/bin 밖에 있는 장비

readonly NOW_MONTH="$(date '+%Y-%m')"         # 지금 끝낸 태스크가 놓이는 달 폴더

trap 'rm -rf "${SANDBOX}"' EXIT

failures=0
checks=0

# 속도 시험 기준 (밀리초). 잰 값은 여러 번 돌린 최솟값 (minElapsedMs) 이라 부하 스파이크가 걸러진다.
# 기준은 세션 시작 훅 제한 (5초) 아래로 잡는다. 참 실행 시간은 두 항목 모두 0.5초 안팎이다 —
# 공백 2만 자 199줄이 2초 걸리던 때는 느린 CI 러너에서 기준을 넘었다. 다시 넘으면 기준이 아니라 코드를 본다.
# 느린 CI 러너는 SPEED_BUDGET_MS 로 늘린다.
readonly SPEED_BUDGET_MS="${SPEED_BUDGET_MS:-3000}"

# nowMs — 지금 시각 (밀리초). 초 단위로 재면 1.35초가 1초나 2초로 찍혀 2초 기준 시험이 흔들린다
nowMs() {
  perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'
}

# minElapsedMs <명령...> — 명령을 SPEED_RUNS 번 돌려 가장 짧은 걸린 시간 (밀리초) 을 stdout 으로 낸다.
# 부하는 시간을 더하기만 하므로 최솟값이 참 실행 시간에 가깝다 (한 번 잴 때의 부하 스파이크를 걸러낸다).
minElapsedMs() {
  local runs="${SPEED_RUNS:-3}" index started elapsed best=999999

  for index in $(seq 1 "${runs}"); do
    started="$(nowMs)"
    "$@" >/dev/null 2>&1
    elapsed=$(( $(nowMs) - started ))
    [[ "${elapsed}" -lt "${best}" ]] && best="${elapsed}"
  done

  printf '%s\n' "${best}"
}

check() {
  local label="$1" expected="$2" actual="$3"

  checks=$((checks + 1))

  if [[ "${expected}" == "${actual}" ]]; then
    echo "PASS ${label}"
    return 0
  fi

  failures=$((failures + 1))
  echo "FAIL ${label} — 기대 [${expected}] 실제 [${actual}]"
}

checkContains() {
  local label="$1" needle="$2" haystack="$3"

  if grep -qF -- "${needle}" <<<"${haystack}"; then
    check "${label}" "있음" "있음"
  else
    check "${label}" "있음: ${needle}" "없음: ${haystack}"
  fi
}

checkLacks() {
  local label="$1" needle="$2" haystack="$3"

  if grep -qF -- "${needle}" <<<"${haystack}"; then
    check "${label}" "없음: ${needle}" "있음"
  else
    check "${label}" "없음" "없음"
  fi
}

# runTs <cwd> <서브커맨드> — 격리한 환경에서 스크립트를 돌린다. 호출 쪽이 앞에 붙인 환경변수 (PATH · FAKE_CLAUDE_MODE 등) 는 그대로 넘어간다.
# 하위 세션 깊이는 이 시험을 돌린 세션의 값을 버리고 TEST_DEPTH 로만 준다
runTs() {
  local cwd="$1"
  shift

  (
    cd "${cwd}" || exit 99
    env -u TASKSPACE_ROOT -u STATUSLINE_LINK_URL -u CHILD_SESSION_DEPTH ${TEST_DEPTH:+CHILD_SESSION_DEPTH="${TEST_DEPTH}"} \
      HOME="${TEST_HOME:-${FAKE_HOME}}" CLAUDE_CONFIG_DIR="${FAKE_CONFIG}" \
      PATH="${TEST_PATH:-${FAKE_BIN}:${JQ_DIR}:/usr/bin:/bin}" \
      TASKSPACE_REQUIRES_SKIP="${TEST_SKIP:-}" FAKE_CLAUDE_MODE="${FAKE_CLAUDE_MODE:-ok}" \
      /bin/bash "${TS}" "$@"
  )
}

upgradeLine() {   # upgradeLine <루트> <사유> — 2.11.0 의 upgrade 안내 문구 그대로
  printf 'taskspace 워크스페이스 (%s) 에 플러그인 업데이트 반영이 남아 있습니다: %s. 사용자에게 한 줄로 알리고, 수락하면 taskspace 스킬의 upgrade 를 실행하세요.' "$1" "$2"
}

requiresLine() {  # requiresLine <루트> <선언 파일> <항목들>
  printf 'taskspace 워크스페이스 (%s) 가 요구하는 것 중 이 장비에 없는 것이 있습니다 (선언: %s): %s. 하던 일을 먼저 하고, 사용자에게 한 줄로 알린 뒤 수락하면 안내된 명령을 실행하세요 (플러그인은 새 세션부터 적용). 사용자가 없는 세션이면 실행하지 말고 넘어가세요. 선택 항목을 포함한 전체는 taskspace 스킬의 requires 로 봅니다.' "$1" "$2" "$3"
}

treeHash() {      # 폴더 전체의 파일 목록과 내용 해시 (읽기 전용 확인용)
  (cd "$1" && find . \( -type f -o -type l \) -print0 | sort -z | xargs -0 shasum 2>/dev/null | shasum | cut -d' ' -f1)
}

writeInstalled() {
  mkdir -p "${FAKE_CONFIG}/plugins"
  cat >"${INSTALLED}"
}

setUp() {
  mkdir -p "${FAKE_HOME}" "${FAKE_BIN}" "${NOJQ_BIN}" "${BUNDLE}"

  # 가짜 claude — `plugin list --json` 만 답한다. 실제 CLI 가 가짜 설정 폴더에 쓰는 것을 막는다
  cat >"${FAKE_BIN}/claude" <<'EOF'
#!/bin/bash
case "${FAKE_CLAUDE_MODE:-ok}" in
  fail)  exit 1 ;;
  empty) exit 0 ;;
esac
printf '[{"id":"on@m","enabled":true},{"id":"off@m","enabled":false}]\n'
EOF
  chmod +x "${FAKE_BIN}/claude"

  # jq 만 없는 PATH — /usr/bin 을 통째로 빼면 grep · sed 도 사라져 엉뚱한 이유로 조용해진다
  local tool
  for tool in /usr/bin/* /bin/*; do
    [[ "$(basename "${tool}")" == "jq" ]] || ln -sf "${tool}" "${NOJQ_BIN}/$(basename "${tool}")"   # jq 가 다른 폴더에 있으면 애초에 여기 없다
  done

  writeInstalled <<'EOF'
{"version": 2, "plugins": {
  "old@m":   [{"scope": "user", "version": "1.9.0"}],
  "short@m": [{"scope": "user", "version": "2.0"}],
  "zero@m":  [{"scope": "user", "version": "1.8.0"}],
  "odd@m":   [{"scope": "user", "version": "main-abc"}],
  "multi@m": [{"scope": "user", "version": "1.0.0"}, {"scope": "user", "version": "1.2.0"}],
  "other@m": [{"scope": "project", "projectPath": "/somewhere/else", "version": "1.0.0"}],
  "on@m":    [{"scope": "user", "version": "1.0.0"}],
  "off@m":   [{"scope": "user", "version": "1.0.0"}]
}}
EOF

  git -C "${BUNDLE}" init -q
  runTs "${BUNDLE}" init "${GROUP}" >/dev/null 2>&1
  mkdir -p "${GROUP}/tasks/T-1/repo"
  printf '# T-1\n' >"${GROUP}/tasks/T-1/notes.md"
  printf 'gitdir: %s/.bares/repo.git/worktrees/repo\n' "${GROUP}" >"${GROUP}/tasks/T-1/repo/.git"   # worktree 는 .git 이 파일이다

  runTs "${SANDBOX}" init "${SOLO}" >/dev/null 2>&1
}

# ---------------------------------------------------------------- 선언이 없으면 2.11.0 과 같다

testNoDeclaration() {
  local out rc

  out="$(runTs "${GROUP}" check 2>&1)"; rc=$?
  check "선언 없음 · 깨끗한 워크스페이스 → 출력 없음" "" "${out}"
  check "선언 없음 → 종료코드 0" "0" "${rc}"

  mv "${GROUP}/tasks/CLAUDE.md" "${SANDBOX}/CLAUDE.md.keep"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "선언 없음 · upgrade 사유 → 기존 문구 한 줄" "$(upgradeLine "${GROUP}" "tasks/CLAUDE.md 가 없거나 구버전")" "${out}"
  mv "${SANDBOX}/CLAUDE.md.keep" "${GROUP}/tasks/CLAUDE.md"

  out="$(runTs "${SANDBOX}" check 2>&1)"; rc=$?
  check "워크스페이스 밖 cwd → 출력 없음" "" "${out}"
  check "워크스페이스 밖 cwd → 종료코드 0" "0" "${rc}"

  mkdir -p "${SANDBOX}/notws"
  printf 'x\n' >"${SANDBOX}/notws/repos.txt"
  printf 'plugin missing@m\n' >"${SANDBOX}/notws/requires.txt"
  out="$(runTs "${SANDBOX}/notws" check 2>&1)"
  check "tasks/ 없는 루트 (repos.txt 만 있는 다른 프로젝트) → 출력 없음" "" "${out}"

  out="$(runTs "${GROUP}" requires 2>&1)"; rc=$?
  checkContains "선언 없음 · requires → 없다고 알림" "선언 파일 (requires.txt) 이 없습니다" "${out}"
  check "선언 없음 · requires → 종료코드 0" "0" "${rc}"
}

# ---------------------------------------------------------------- 없거나 낮으면 안내, 다 갖추면 조용

testPlugins() {
  local out

  printf 'plugin missing@m 1.0.0\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "미설치 → 설치 명령" "$(requiresLine "${GROUP}" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m")" "${out}"

  printf 'plugin old@m 1.10.0\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "1.9.0 < 1.10.0 → 갱신 명령" \
    "$(requiresLine "${GROUP}" "${DECLARED}" "old@m 1.9.0 < 1.10.0 → claude plugin marketplace update m && claude plugin update old@m")" "${out}"

  printf 'plugin old@m 1.9.0\nplugin short@m 2.0.0\nplugin zero@m 1.08.0\nplugin multi@m 1.2.0\nplugin on@m\nplugin old@m v1.9\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "같은 버전 · 2.0 = 2.0.0 · 1.08.0 = 1.8.0 · 여러 설치 중 높은 것 · 버전 없이 선언 · v 접두 → 조용" "" "${out}"

  printf 'plugin short@m 2.0.1\nplugin zero@m 1.09\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "2.0 < 2.0.1 → 안내" "short@m 2.0 < 2.0.1" "${out}"
  checkContains "1.8.0 < 1.09 → 안내 (08 · 09 자리에서 죽지 않음)" "zero@m 1.8.0 < 1.09" "${out}"

  printf 'plugin odd@m 1.0.0\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "설치 버전이 숫자가 아님 → 세션 시작 때는 조용 (없앨 수 없는 사유)" "" "${out}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "설치 버전이 숫자가 아님 → 목록에는 표시" "버전 비교 불가" "${out}"

  printf 'plugin odd@m\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "최소 버전 없음 + 설치 버전이 숫자가 아님 (커밋 해시) → ok" " ok" "$(grep -F 'odd@m' <<<"${out}")"
  checkLacks "최소 버전 없음 + 설치 버전이 숫자가 아님 → 버전 비교 불가가 아님" "버전 비교 불가" "${out}"

  printf 'plugin other@m\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "다른 프로젝트 범위로만 설치 → 미설치" "other@m 미설치" "${out}"

  # 판정 결과를 줄 순서로 맞추므로, 종류와 상태가 섞여도 각 줄이 제 결과를 받아야 한다
  printf 'plugin missing@m\npath ~/nothing-here\nplugin on@m 1.0.0\nbroken line\nplugin -x@m\nplugin old@m 2.0.0\nplugin old@m 1.0.0\npath /\nplugin gone@m optional\nplugin short@m 3\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "미설치 · ok · 낮음 · 중복 · optional 이 path · 알 수 없는 줄과 섞임 → 줄마다 제 결과" \
    "$(requiresLine "${GROUP}" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m; ~/nothing-here 없음; old@m 1.9.0 < 2.0.0 → claude plugin marketplace update m && claude plugin update old@m; short@m 2.0 < 3 → claude plugin marketplace update m && claude plugin update short@m")" "${out}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  check "- 로 시작하는 이름은 알 수 없는 줄이고 다른 줄의 판정을 끄지 않음" "2" "$(grep -c '알 수 없는 줄' <<<"${out}")"
  checkLacks "- 로 시작하는 이름이 있어도 판정 불가가 아님" "판정 불가" "${out}"

  printf 'plugin missing@m 1.0.0 optional\nplugin gone@m optional\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "optional 만 빠짐 → 세션 시작 때는 조용" "" "${out}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "optional → 목록에는 나옴" "missing@m (optional)" "${out}"
  checkContains "optional · 버전 없이 선언 → 목록에 미설치" "미설치 → claude plugin install gone@m" "${out}"
}

testPaths() {
  local out command

  printf 'path ~/.config/tool/policy -- mkdir -p ~/.config/tool && ln -sfn "{dir}/policy/file" ~/.config/tool/policy\n' >"${DECLARED}"
  mkdir -p "${BUNDLE}/policy"
  printf 'policy\n' >"${BUNDLE}/policy/file"
  command="mkdir -p ~/.config/tool && ln -sfn \"${BUNDLE}/policy/file\" ~/.config/tool/policy"

  out="$(runTs "${GROUP}" check 2>&1)"
  check "경로 없음 (상위 폴더도 없음) → {dir} 이 바뀐 안내문" "$(requiresLine "${GROUP}" "${DECLARED}" "~/.config/tool/policy 없음 → ${command}")" "${out}"

  HOME="${FAKE_HOME}" /bin/bash -c "${command}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "안내된 명령을 실행한 뒤 → 조용 (상위 폴더 없음에서 출발)" "" "${out}"

  ln -sfn "${SANDBOX}/does-not-exist" "${FAKE_HOME}/.config/tool/policy"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "끊긴 심링크 → 없음으로 안내" "~/.config/tool/policy 없음" "${out}"

  HOME="${FAKE_HOME}" /bin/bash -c "${command}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "안내된 명령을 실행한 뒤 → 조용 (끊긴 심링크에서 출발)" "" "${out}"

  printf 'path $HOME/.config/tool/policy\npath %s\n' "${BUNDLE}/policy/file" >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "\$HOME/ 표기 · 절대 경로 · 안내문 없는 줄 → 있으면 조용" "" "${out}"

  printf 'path ~/nothing-here\npath ~/also-nothing optional -- 선택 안내\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "안내문 없는 경로 · optional 경로" "$(requiresLine "${GROUP}" "${DECLARED}" "~/nothing-here 없음")" "${out}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "optional 경로 → 목록에 안내문과 함께" "없음 → 선택 안내" "${out}"

  rm -rf "${FAKE_HOME}/.config"
}

testCombined() {
  local out

  printf 'plugin missing@m\n' >"${DECLARED}"
  mv "${GROUP}/tasks/CLAUDE.md" "${SANDBOX}/CLAUDE.md.keep"

  out="$(runTs "${GROUP}" check 2>&1)"
  check "upgrade 사유 + 요구 미충족 → 두 줄 (upgrade 가 먼저)" \
    "$(upgradeLine "${GROUP}" "tasks/CLAUDE.md 가 없거나 구버전")
$(requiresLine "${GROUP}" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m")" "${out}"

  mv "${INSTALLED}" "${INSTALLED}.keep"
  printf '{ broken' >"${INSTALLED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "upgrade 사유 + 깨진 설치 기록 → upgrade 줄은 그대로" "$(upgradeLine "${GROUP}" "tasks/CLAUDE.md 가 없거나 구버전")" "${out}"
  mv "${INSTALLED}.keep" "${INSTALLED}"

  mv "${SANDBOX}/CLAUDE.md.keep" "${GROUP}/tasks/CLAUDE.md"
}

testSkip() {
  local out

  printf 'plugin missing@m\npath ~/nothing-here\n' >"${DECLARED}"

  out="$(TEST_SKIP="missing@m" runTs "${GROUP}" check 2>&1)"
  check "대상 하나를 끔 → 나머지만 안내" "$(requiresLine "${GROUP}" "${DECLARED}" "~/nothing-here 없음")" "${out}"

  out="$(TEST_SKIP="missing@m ~/nothing-here" runTs "${GROUP}" check 2>&1)"
  check "대상 둘을 끔 (경로는 선언에 적힌 글자 그대로) → 조용" "" "${out}"

  out="$(TEST_SKIP="all" runTs "${GROUP}" check 2>&1)"
  check "all → 조용" "" "${out}"

  out="$(TEST_SKIP="$(printf 'missing@m\t~/nothing-here')" runTs "${GROUP}" check 2>&1)"
  check "탭으로 나눈 대상 → 조용" "" "${out}"

  out="$(TEST_SKIP="missing@m" runTs "${GROUP}" requires 2>&1)"
  checkContains "끈 대상 → 목록에 건너뜀" "건너뜀 (TASKSPACE_REQUIRES_SKIP)" "${out}"
}

# ---------------------------------------------------------------- 어디서 열어도 같은 선언

testLocations() {
  local out expected

  printf 'plugin missing@m\n' >"${DECLARED}"
  expected="$(requiresLine "${GROUP}" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m")"

  out="$(runTs "${GROUP}" check 2>&1)"
  check "그룹 루트 → 꼭대기 선언" "${expected}" "${out}"
  out="$(runTs "${GROUP}/tasks/T-1" check 2>&1)"
  check "태스크 루트 → 같은 안내" "${expected}" "${out}"
  out="$(runTs "${GROUP}/tasks/T-1/repo" check 2>&1)"
  check "worktree (별도 git repo 안) → 같은 안내" "${expected}" "${out}"

  out="$(cd "${GROUP}/tasks/T-1" && env HOME="${FAKE_HOME}" CLAUDE_CONFIG_DIR="${FAKE_CONFIG}" PATH="${FAKE_BIN}:/usr/bin:/bin" \
    TASKSPACE_ROOT="${GROUP}" /bin/bash "${TS}" check 2>&1)"
  check "TASKSPACE_ROOT 로 지정한 루트 → 같은 안내" "${expected}" "${out}"

  ln -s "${GROUP}" "${SANDBOX}/link"
  out="$(runTs "${SANDBOX}/link" check 2>&1)"
  check "심링크로 들어온 루트 → 실제 경로로 올라가 꼭대기 선언" \
    "$(requiresLine "${SANDBOX}/link" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m")" "${out}"
  rm "${SANDBOX}/link"

  printf 'plugin near@m\n' >"${GROUP}/requires.txt"
  out="$(runTs "${GROUP}/tasks/T-1" check 2>&1)"
  check "그룹에 선언이 있으면 그것만 (합치지 않음)" \
    "$(requiresLine "${GROUP}" "${GROUP}/requires.txt" "near@m 미설치 → claude plugin install near@m")" "${out}"

  : >"${GROUP}/requires.txt"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "그룹의 빈 선언 → 꼭대기 선언을 가림 (조용)" "" "${out}"
  rm "${GROUP}/requires.txt"

  printf 'plugin missing@m\n' >"${SOLO}/requires.txt"
  out="$(runTs "${SOLO}" check 2>&1)"
  check "단독 워크스페이스 → 루트의 선언" "$(requiresLine "${SOLO}" "${SOLO}/requires.txt" "missing@m 미설치 → claude plugin install missing@m")" "${out}"
  rm "${SOLO}/requires.txt"

  # git repo 밖의 루트는 상위 폴더의 선언을 줍지 않는다
  mkdir -p "${SANDBOX}/loose/ws/.bares" "${SANDBOX}/loose/ws/tasks"
  printf 'plugin missing@m\n' >"${SANDBOX}/loose/requires.txt"
  out="$(runTs "${SANDBOX}/loose/ws" check 2>&1)"
  checkLacks "git repo 밖 루트 → 상위 폴더의 선언을 읽지 않음" "missing@m" "${out}"
  printf 'plugin missing@m\n' >"${SANDBOX}/loose/ws/requires.txt"
  out="$(runTs "${SANDBOX}/loose/ws" check 2>&1)"
  checkContains "git repo 밖 루트 → 루트의 선언은 읽음" "missing@m 미설치" "${out}"
}

# ---------------------------------------------------------------- 선언 파일의 글은 셸로 평가하지 않는다

testNoEvaluation() {
  local out long path200 index

  {
    printf 'plugin bad$(touch %s)@m\n' "${MARKER}"
    printf 'plugin ok@m;touch_%s\n' "x"
    printf 'plugin ver@m latest\n'
    printf 'plugin ver@m 1.0.0 required\n'
    printf 'path ~/$(pwd)*/x -- `touch %s` ; $(touch %s) ; $PATH * {dir}\n' "${MARKER}" "${MARKER}"
    printf 'path ~/ctl\033x/y\n'
    printf 'path ~/has space/x -- 공백 든 경로\n'
    printf 'path relative/path\n'
    printf 'unknown-kind something\n'
  } >"${DECLARED}"

  out="$(runTs "${GROUP}" check 2>&1)"
  check "명령 치환 · 백틱 · ; · \$PATH · * 는 글자 그대로 나오고 {dir} 만 바뀜" \
    "$(requiresLine "${GROUP}" "${DECLARED}" "~/\$(pwd)*/x 없음 → \`touch ${MARKER}\` ; \$(touch ${MARKER}) ; \$PATH * ${BUNDLE}")" "${out}"
  check "평가됐다면 생겼을 파일이 없음" "없음" "$([[ -e "${MARKER}" ]] && echo 있음 || echo 없음)"

  out="$(runTs "${GROUP}" requires 2>&1)"
  check "형식에 맞지 않는 줄 8개 (제어 문자 든 경로 포함) → 알 수 없는 줄" "8" "$(grep -c '알 수 없는 줄' <<<"${out}")"
  check "requires 뒤에도 평가 흔적 없음" "없음" "$([[ -e "${MARKER}" ]] && echo 있음 || echo 없음)"

  long="$(printf 'x%.0s' $(seq 1 301))"
  printf 'path ~/nothing-here -- %s\n' "${long}" >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "300자를 넘는 안내문 → 자르지 않고 생략" "~/nothing-here 없음 → (안내문이 길어 생략 — 선언 파일 참고)" "${out}"
  checkLacks "300자를 넘는 안내문 → 원문이 나가지 않음" "xxxxxxxxxx" "${out}"

  path200="/$(printf 'p%.0s' $(seq 1 200))"
  printf 'path %s\n' "${path200}" >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "200자를 넘는 경로 → 알 수 없는 줄 (세션 시작 때는 조용)" "" "${out}"

  # 긴 줄은 읽기 전에 바이트로 잘린다 — 한 글자가 4바이트여도 1000자까지는 온전히 읽고 (잘린 안내문이 나가지 않음), 넘으면 알 수 없는 줄이다
  for index in 977 978 2000; do
    printf 'path ~/nothing-here -- %s\n' "$(printf '\360\220\215\210%.0s' $(seq 1 "${index}"))"   # 앞부분 23자 + 4바이트 글자
  done >"${DECLARED}"
  out="$(LC_ALL=en_US.UTF-8 runTs "${GROUP}" requires 2>&1)"
  check "4바이트 글자로 1000자인 줄 → 온전히 읽음" "1" "$(grep -c '없음 → (안내문이 길어 생략' <<<"${out}")"
  check "4바이트 글자로 1001자 · 2023자인 줄 → 알 수 없는 줄" "2" "$(grep -c '(1000자를 넘는 줄).*알 수 없는 줄' <<<"${out}")"

  : >"${DECLARED}"
  for index in $(seq 1 13); do
    printf 'plugin absent%s@m\n' "${index}" >>"${DECLARED}"
  done
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "항목 13개 → 10개까지만" "absent10@m 미설치 → claude plugin install absent10@m; 외 3건" "${out}"
  checkLacks "항목 13개 → 11번째는 나가지 않음" "absent11@m" "${out}"
}

# ---------------------------------------------------------------- 읽기 전용 · 망가진 환경 · 시간

testReadOnly() {
  local before after

  printf 'plugin missing@m\nplugin off@m\npath ~/nothing-here -- 안내\n' >"${DECLARED}"
  before="$(treeHash "${SANDBOX}")"
  runTs "${GROUP}/tasks/T-1" check >/dev/null 2>&1
  runTs "${GROUP}/tasks/T-1" requires >/dev/null 2>&1
  after="$(treeHash "${SANDBOX}")"
  check "check · requires 뒤 파일 목록·내용이 그대로" "${before}" "${after}"
}

testDisabled() {
  local out rc

  printf 'plugin on@m\nplugin off@m\n' >"${DECLARED}"

  out="$(runTs "${GROUP}" check 2>&1)"
  check "꺼진 플러그인 → 세션 시작 때는 조용 (설치 기록만 본다)" "" "${out}"

  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "꺼진 플러그인 → 목록에 꺼짐" "꺼짐 → claude plugin enable off@m" "${out}"
  check "켜진 플러그인 → 목록에 ok" "1" "$(grep -c 'on@m .* ok$' <<<"${out}")"

  out="$(FAKE_CLAUDE_MODE=fail runTs "${GROUP}" requires 2>&1)"; rc=$?
  checkLacks "claude 실패 → 꺼짐 판정만 건너뜀" "꺼짐" "${out}"
  check "claude 실패 → 종료코드 0" "0" "${rc}"

  out="$(FAKE_CLAUDE_MODE=empty runTs "${GROUP}" requires 2>&1)"; rc=$?
  checkLacks "claude 빈 출력 → 꺼짐 판정만 건너뜀" "꺼짐" "${out}"
  check "claude 빈 출력 → 종료코드 0" "0" "${rc}"
}

testBrokenEnvironment() {
  local out rc pathOnly

  printf 'plugin missing@m\npath ~/nothing-here\n' >"${DECLARED}"
  pathOnly="$(requiresLine "${GROUP}" "${DECLARED}" "~/nothing-here 없음")"

  out="$(TEST_PATH="${NOJQ_BIN}" runTs "${GROUP}" check 2>&1)"; rc=$?
  check "jq 없음 → plugin 줄은 건너뛰고 path 줄만" "${pathOnly}" "${out}"
  check "jq 없음 → 종료코드 0" "0" "${rc}"
  out="$(TEST_PATH="${NOJQ_BIN}" runTs "${GROUP}" requires 2>&1)"
  checkContains "jq 없음 → 목록에 이유" "판정 불가 (jq 없음)" "${out}"

  mv "${INSTALLED}" "${INSTALLED}.keep"

  out="$(runTs "${GROUP}" check 2>&1)"; rc=$?
  check "설치 기록 없음 → plugin 줄은 건너뛰고 path 줄만 (전부 미설치로 보지 않음)" "${pathOnly}" "${out}"
  check "설치 기록 없음 → 종료코드 0" "0" "${rc}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "설치 기록 없음 → 목록에 이유" "판정 불가 (설치 기록 없음)" "${out}"

  printf '{ broken' >"${INSTALLED}"
  out="$(runTs "${GROUP}" check 2>&1)"; rc=$?
  check "깨진 JSON → plugin 줄은 건너뛰고 path 줄만" "${pathOnly}" "${out}"
  check "깨진 JSON → 종료코드 0" "0" "${rc}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  checkContains "깨진 JSON → 목록에 이유" "판정 불가 (설치 기록을 읽을 수 없음)" "${out}"

  printf '[]' >"${INSTALLED}"
  out="$(runTs "${GROUP}" check 2>&1)"; rc=$?
  check "설치 기록이 객체가 아님 → plugin 줄은 건너뜀" "${pathOnly}" "${out}"

  : >"${INSTALLED}"
  out="$(runTs "${GROUP}" requires 2>&1)"
  check "0바이트 설치 기록 → plugin 줄 전부 판정 불가" "1" "$(grep -c '판정 불가 (설치 기록을 읽을 수 없음)' <<<"${out}")"
  checkLacks "0바이트 설치 기록 → 알 수 없는 줄로 나오지 않음" "알 수 없는 줄" "${out}"

  printf '{"plugins": {"missing@m": [{"version": "1.0.0"}]}}\n{"plugins": {}}\n' >"${INSTALLED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "JSON 문서가 둘 이어진 설치 기록 → plugin 줄은 건너뜀 (줄 수가 어긋남)" "${pathOnly}" "${out}"

  printf '{"plugins": {"missing@m": "x", "odd@m": ["str", 3], "on@m": [{"version": "1.0.0"}]}}' >"${INSTALLED}"
  printf 'plugin missing@m\nplugin odd@m\nplugin on@m 1.0.0\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "설치 기록의 이상한 항목 → 그 플러그인만 미설치, 나머지는 판정" \
    "$(requiresLine "${GROUP}" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m; odd@m 미설치 → claude plugin install odd@m")" "${out}"
  printf 'plugin missing@m\npath ~/nothing-here\n' >"${DECLARED}"

  rm -f "${INSTALLED}"
  mv "${INSTALLED}.keep" "${INSTALLED}"

  printf 'plugin missing@m\r\npath ~/nothing-here -- 안내\r\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  check "CRLF 줄 끝 → CR 없이 읽음" \
    "$(requiresLine "${GROUP}" "${DECLARED}" "missing@m 미설치 → claude plugin install missing@m; ~/nothing-here 없음 → 안내")" "${out}"

  printf '\357\273\277plugin missing@m\n' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "UTF-8 BOM 으로 시작하는 파일 → 첫 줄도 읽음" "missing@m 미설치" "${out}"

  printf '# 주석\n\n   \nplugin on@m\n\tplugin\tmissing@m\t1.0.0' >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "끝 개행 없는 마지막 줄 · 탭 구분 · 주석 · 빈 줄" "missing@m 미설치 → claude plugin install missing@m" "${out}"

  : >"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"; rc=$?
  check "빈 선언 파일 → 조용" "" "${out}"
  check "빈 선언 파일 → 종료코드 0" "0" "${rc}"
  out="$(runTs "${GROUP}" requires 2>&1)"; rc=$?
  check "빈 선언 파일 · requires → 종료코드 0" "0" "${rc}"
}

testSpeed() {
  local index elapsed out

  : >"${DECLARED}"
  for index in $(seq 1 199); do
    printf '# 주석 %s\n' "${index}" >>"${DECLARED}"
  done
  printf 'plugin missing@m\nplugin beyond@m\n' >>"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "200번째 줄까지 읽음" "missing@m 미설치" "${out}"
  checkLacks "201번째 줄부터는 읽지 않음" "beyond@m" "${out}"

  : >"${DECLARED}"
  for index in $(seq 1 199); do
    printf '%20000s\n' "" >>"${DECLARED}"
  done
  printf 'plugin missing@m\n' >>"${DECLARED}"
  out="$(runTs "${GROUP}" check 2>&1)"
  checkContains "공백만 2만 자인 줄 199개 뒤의 줄도 읽음" "missing@m 미설치" "${out}"
  elapsed="$(minElapsedMs runTs "${GROUP}" check)"
  check "공백만 2만 자인 줄 199개 · check 가 기준 시간 안" "통과" "$([[ "${elapsed}" -lt "${SPEED_BUDGET_MS}" ]] && echo 통과 || echo "${elapsed}ms")"

  : >"${DECLARED}"
  for index in $(seq 1 25); do
    printf 'plugin absent%s@m 1.0.0\npath ~/nothing-%s -- 안내 %s\n' "${index}" "${index}" "${index}" >>"${DECLARED}"
  done

  elapsed="$(minElapsedMs runTs "${GROUP}/tasks/T-1" check)"
  check "선언 50줄 · check 가 기준 시간 안 (훅 제한 5초)" "통과" "$([[ "${elapsed}" -lt "${SPEED_BUDGET_MS}" ]] && echo 통과 || echo "${elapsed}ms")"
}

# commit — 이 태스크 경로와 .decide/log 만 커밋하고 push. 없는 경로 (archive/<ID>) 가 있어도 실패하지 않는다
testCommit() {
  local remote="${SANDBOX}/commit-remote.git" ws="${SANDBOX}/commit-ws" other="${SANDBOX}/commit-other" out files

  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  git init -q --bare "${remote}"
  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init
  git -C "${ws}" remote add origin "${remote}"
  git -C "${ws}" push -q -u origin HEAD 2>/dev/null

  mkdir -p "${ws}/tasks/A" "${ws}/tasks/B" "${ws}/.decide/log"
  echo "A 기록" >"${ws}/tasks/A/notes.md"
  echo "다른 세션이 쓰는 중" >"${ws}/tasks/B/notes.md"
  echo '{"question": "q"}' >"${ws}/.decide/log/2026-01-01-s1.jsonl"
  out="$(runTs "${ws}/tasks/A" commit A -m "A 기록" 2>&1)"
  files="$(git -C "${ws}" show --name-only --format= HEAD)"
  checkContains "commit: 태스크 notes.md 커밋" "tasks/A/notes.md" "${files}"
  checkContains "commit: .decide/log 함께 커밋" ".decide/log/2026-01-01-s1.jsonl" "${files}"
  checkLacks "commit: 다른 태스크는 섞지 않음" "tasks/B" "${files}"
  check "commit: 메시지" "A 기록" "$(git -C "${ws}" log -1 --format=%s)"
  check "commit: push 됨" "$(git -C "${ws}" rev-parse HEAD)" "$(git -C "${remote}" rev-parse HEAD)"
  checkContains "commit: 결과 알림" "push 완료" "${out}"

  out="$(runTs "${ws}" commit A 2>&1)"
  checkContains "commit: 바뀐 것 없으면 커밋 안 함" "바뀐 것이 없습니다" "${out}"

  # 원격이 앞서 있으면 pull --rebase 뒤 다시 push
  git clone -q "${remote}" "${other}"
  echo "다른 장비" >"${other}/tasks/A/other.md"
  git -C "${other}" add -A && git -C "${other}" commit -qm other && git -C "${other}" push -q 2>/dev/null
  echo '{"question": "q2"}' >>"${ws}/.decide/log/2026-01-01-s1.jsonl"
  out="$(runTs "${ws}" commit A -m "A 둘째" 2>&1)"
  checkContains "commit: 원격이 앞서면 합친 뒤 push" "합친 뒤" "${out}"
  check "commit: 원격과 같아짐" "$(git -C "${ws}" rev-parse HEAD)" "$(git -C "${remote}" rev-parse HEAD)"
  checkContains "commit: 다른 태스크는 여전히 미커밋" "tasks/B/" "$(git -C "${ws}" status --porcelain)"

  # 다른 세션이 쓰는 중인 notes.md 를 다른 장비도 고쳐 push 했으면 — stash 하지 않고, 그 파일을 건드리지 않고 멈춘다
  runTs "${ws}" commit B -m "B 기록" >/dev/null 2>&1
  echo "다른 세션이 쓰는 중" >"${ws}/tasks/B/notes.md"
  echo "이어 쓰는 중" >>"${ws}/tasks/B/notes.md"
  git -C "${other}" pull -q --no-rebase --no-edit 2>/dev/null
  echo "다른 장비가 B 를 고침" >"${other}/tasks/B/notes.md"
  git -C "${other}" add -A && git -C "${other}" commit -qm otherB && git -C "${other}" push -q 2>/dev/null
  echo '{"question": "q3"}' >>"${ws}/.decide/log/2026-01-01-s1.jsonl"
  out="$(runTs "${ws}" commit A -m "A 셋째" 2>&1)"
  check "commit: 합치지 못하면 실패 코드" "1" "$(runTs "${ws}" commit A -m "A 넷째" >/dev/null 2>&1; echo $?)"
  checkContains "commit: 합치지 못하면 알림" "합치지 못했습니다" "${out}"
  check "commit: 다른 세션 notes.md 그대로" "다른 세션이 쓰는 중 이어 쓰는 중" "$(tr '\n' ' ' <"${ws}/tasks/B/notes.md" | sed 's/ $//')"
  check "commit: stash 를 남기지 않음" "" "$(git -C "${ws}" stash list)"
  check "commit: 충돌 상태 없음" "" "$(git -C "${ws}" ls-files -u)"
}

# commit — 무시된 · git 이 모르는 경로가 끼어도 바뀐 것만 커밋한다. push 실패는 원인을 그대로 알린다
testCommitEdges() {
  local ws="${SANDBOX}/commit-edge" out

  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init
  mkdir -p "${ws}/tasks/X/repo" "${ws}/.decide/log" "${ws}/tasks/Y"
  echo "worktree 파일" >"${ws}/tasks/X/repo/file"
  echo "Y 기록" >"${ws}/tasks/Y/notes.md"
  out="$(runTs "${ws}" commit X 2>&1)"
  checkContains "commit: 무시된 worktree 만 있으면 바뀐 것 없음" "바뀐 것이 없습니다" "${out}"
  echo ".decide/" >>"${ws}/.gitignore"
  git -C "${ws}" commit -qam ignore-decide
  echo '{"question": "q"}' >"${ws}/.decide/log/x.jsonl"
  out="$(runTs "${ws}" commit Y -m "Y 기록" 2>&1)"
  check "commit: .decide 가 무시돼도 태스크는 커밋" "Y 기록" "$(git -C "${ws}" log -1 --format=%s)"
  git -C "${ws}" remote add origin "${SANDBOX}/nowhere.git"
  echo "Y 둘째" >>"${ws}/tasks/Y/notes.md"
  out="$(runTs "${ws}" commit Y -m "Y 둘째" 2>&1)"
  checkContains "commit: push 실패 원인을 그대로" "push 실패 (위 오류)" "${out}"
  checkLacks "commit: 합치기로 넘어가지 않음" "합치지 못했습니다" "${out}"
}

# archive 하위 폴더 — tasks/ 에서 무시되던 하위 폴더가 done 뒤 commit 에 딸려 올라가지 않는다. 일부러 추적하던 파일은 옮긴 쪽에서도 추적을 잇는다
testArchiveSubdirs() {
  local ws="${SANDBOX}/archive-sub" old="${SANDBOX}/archive-old" out files

  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  checkContains "init: archive 하위 폴더 제외 줄" "archive/*/*/" "$(cat "${ws}/.gitignore")"
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init
  runTs "${ws}" new S-1 >/dev/null 2>&1
  mkdir -p "${ws}/tasks/S-1/scratch" "${ws}/tasks/S-1/kept"
  echo "시험 코드" >"${ws}/tasks/S-1/scratch/test.sh"
  echo "주제 문서" >"${ws}/tasks/S-1/design.md"
  echo "일부러 추적" >"${ws}/tasks/S-1/kept/plan.md"
  git -C "${ws}" add -f tasks/S-1/kept/plan.md && git -C "${ws}" commit -qm kept
  runTs "${ws}" done S-1 >/dev/null 2>&1
  runTs "${ws}" commit S-1 -m "S-1 완료" >/dev/null 2>&1
  files="$(git -C "${ws}" ls-files)"
  checkContains "done → commit: 바로 아래 파일은 올라감" "archive/${NOW_MONTH}/S-1/design.md" "${files}"
  checkLacks "done → commit: 무시되던 하위 폴더는 올라가지 않음" "S-1/scratch" "${files}"
  checkContains "done → commit: 일부러 추적하던 하위 폴더 파일은 옮긴 쪽에서 이어 추적" "archive/${NOW_MONTH}/S-1/kept/plan.md" "${files}"
  checkLacks "done → commit: 옮기기 전 경로는 지워짐" "tasks/S-1/" "${files}"

  # 첨부 줄만 있는 옛 워크스페이스 — upgrade 가 줄을 채우고, 이미 추적 중인 archive 하위 폴더는 그대로 둔다
  git init -q "${old}"
  mkdir -p "${old}/.bares" "${old}/tasks" "${old}/archive/OLD-1/sub"
  printf '.bares/\n.local/\nshared/\ntasks/*/*/\narchive/*/attachments/\n' >"${old}/.gitignore"
  echo "# OLD-1" >"${old}/archive/OLD-1/notes.md"
  echo "옛 하위 폴더" >"${old}/archive/OLD-1/sub/z.md"
  git -C "${old}" add -A && git -C "${old}" commit -qm old
  out="$(runTs "${old}" check 2>&1)"
  checkContains "옛 .gitignore → check 사유" ".gitignore 에 archive 하위 폴더 제외 규칙 없음" "${out}"
  out="$(runTs "${old}" upgrade 2>&1)"
  checkContains "upgrade: 줄 추가" "archive 하위 폴더 제외 규칙 추가" "${out}"
  checkContains "upgrade: 이미 추적 중인 하위 폴더 알림" "이미 추적 중인 archive 하위 폴더 1개는 그대로 둔다" "${out}"
  check "upgrade: .gitignore 에 한 번만" "1" "$(grep -cxF 'archive/*/*/' "${old}/.gitignore")"
  checkContains "upgrade: 추적 중인 파일은 그대로" "archive/OLD-1/sub/z.md" "$(git -C "${old}" ls-files)"
  out="$(runTs "${old}" upgrade 2>&1)"
  checkLacks "upgrade 두 번: 다시 넣지 않음" "제외 규칙 추가" "${out}"

  # 일부러 푼 규칙 ("!archive/…") 이 있으면 덮지 않는다
  printf '.bares/\ntasks/*/*/\n!archive/*/attachments/\n' >"${old}/.gitignore"
  out="$(runTs "${old}" upgrade 2>&1)"
  checkLacks "!archive 규칙이 있으면 줄을 넣지 않음" "제외 규칙 추가" "${out}"
}

# 태스크 문서 — new 가 progress.md 를 만드는 때, docs 출력, commit 의 상한 알림, 세션 시작 훅의 알림, 새 틀의 머리말을 기존 함수가 읽는지
testTaskDocs() {
  local ws="${SANDBOX}/docs-ws" out size

  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init

  runTs "${ws}" new D-1 --slug docs-one --title "문서 시험" >/dev/null 2>&1
  check "new: notes.md · progress.md 를 만듦" "notes.md progress.md" "$(cd "${ws}/tasks/D-1" && ls | tr '\n' ' ' | sed 's/ $//')"
  check "new: progress.md 제목" "# D-1 지금 판" "$(head -n 1 "${ws}/tasks/D-1/progress.md")"
  checkLacks "new: notes 틀에 결정 절 없음" "## 결정된 것" "$(cat "${ws}/tasks/D-1/notes.md")"
  check "new: notes 틀의 마지막 절은 작업 기록" "## 작업 기록" "$(grep '^## ' "${ws}/tasks/D-1/notes.md" | tail -n 1)"
  mkdir -p "${ws}/tasks/D-2"
  printf '# D-2 — 옛 태스크\n\n- 생성 일시: 2026-01-01 10:00\n\n## 결정된 것\n' >"${ws}/tasks/D-2/notes.md"
  runTs "${ws}" new D-2 >/dev/null 2>&1
  check "new: 이미 notes 가 있는 태스크에는 progress.md 를 만들지 않음" "없음" "$([[ -e "${ws}/tasks/D-2/progress.md" ]] && echo 있음 || echo 없음)"

  # 새 틀의 머리말 — INDEX · list · done 이 그대로 읽는다
  checkContains "머리말: INDEX 의 제목" "| [D-1](tasks/D-1/notes.md) | 문서 시험 |" "$(cat "${ws}/INDEX.md")"
  checkContains "머리말: list 의 제목" "문서 시험" "$(runTs "${ws}" list 2>/dev/null)"
  runTs "${ws}" new D-9 --slug nine --title "끝낼 것" >/dev/null 2>&1
  runTs "${ws}" done D-9 >/dev/null 2>&1
  check "머리말: done 이 머리말에 상태를 씀" "- 상태: 완료" "$(sed -n '/^## /q;p' "${ws}/archive/${NOW_MONTH}/D-9/notes.md" | grep '^- 상태:')"
  checkContains "머리말: INDEX 완료 절" "[D-9](archive/${NOW_MONTH}/D-9/notes.md) | 끝낼 것" "$(sed -n '/^## 완료/,$p' "${ws}/INDEX.md")"
  checkContains "머리말: 슬러그를 읽음" "슬러그는 이미 'docs-one'" "$(runTs "${ws}" new D-1 --slug other 2>&1)"

  out="$(runTs "${ws}" docs D-1 2>&1)"
  checkContains "docs: 파일마다 크기 · 줄 · 가장 긴 줄" "notes.md — " "${out}"
  checkContains "docs: progress 상한 안" "progress.md: 상한 안 (30KB · 한 줄 500자)" "${out}"
  checkContains "docs: progress 절별 크기" "  ## 결정된 것 — " "${out}"
  out="$(runTs "${ws}" docs D-2 2>&1)"
  checkContains "docs: progress 없음" "progress.md: 없음 — 처음 쓸 때 만든다" "${out}"
  printf '%s\n' "$(printf '가%.0s' $(seq 1 501))" >>"${ws}/tasks/D-1/progress.md"
  out="$(runTs "${ws}" docs D-1 2>&1)"
  checkContains "docs: 한 줄 상한 (글자 수로 셈)" "progress.md: 상한 넘음 — 가장 긴 줄 501자 — 상한 500자" "${out}"

  # commit — 이번 커밋에 progress.md 가 들어 있고 상한을 넘었을 때만
  head -c 31744 /dev/zero | tr '\0' 'x' | fold -w 100 >>"${ws}/tasks/D-1/progress.md"
  size="$(( $(wc -c <"${ws}/tasks/D-1/progress.md") / 1024 ))KB"
  out="$(runTs "${ws}" commit D-1 -m "D-1 큰 판" 2>&1)"
  checkContains "commit: 넘은 progress.md 가 이번 커밋에 있으면 알림" "progress.md ${size} — 상한 30KB · 가장 긴 줄 501자 — 상한 500자. 끝난 흐름 줄과 경과를 지운다" "${out}"
  echo "### 2026-12-09 10:00 — 한 일" >>"${ws}/tasks/D-1/notes.md"
  out="$(runTs "${ws}" commit D-1 -m "D-1 기록" 2>&1)"
  checkContains "commit: notes 만 바뀜 → 커밋은 함" "D-1 기록" "${out}"
  checkLacks "commit: 넘었지만 이번 커밋에 없으면 알리지 않음" "상한" "${out}"

  # check — 넘음 / 없음 + 큰 notes / 하위 세션 / 태스크 밖
  out="$(runTs "${ws}/tasks/D-1" check 2>&1)"
  checkContains "check: 태스크 안 · progress 넘음 → 한 줄" "taskspace 태스크 D-1 의 progress.md 가 상한을 넘었습니다 (${size} — 상한 30KB" "${out}"
  out="$(TEST_DEPTH=1 runTs "${ws}/tasks/D-1" check 2>&1)"
  check "check: 하위 세션이면 알리지 않음" "" "${out}"
  out="$(runTs "${ws}" check 2>&1)"
  check "check: 태스크 밖이면 알리지 않음" "" "${out}"
  head -c 41984 /dev/zero | tr '\0' 'y' | fold -w 100 >>"${ws}/tasks/D-2/notes.md"
  out="$(runTs "${ws}/tasks/D-2" check 2>&1)"
  check "check: progress 없음 + 큰 notes → 한 줄" "taskspace 태스크 D-2 (notes.md 41KB) 에 지금 판이 없습니다 — progress.md 에 지금 상태를 쓴다 (notes.md 는 그대로 둔다. 틀은 taskspace 스킬 「태스크 문서」)." "${out}"
  out="$(TEST_DEPTH=2 runTs "${ws}/tasks/D-2" check 2>&1)"
  check "check: progress 없음 + 큰 notes · 하위 세션 → 알리지 않음" "" "${out}"
  rm -f "${ws}/tasks/D-1/progress.md"
  out="$(runTs "${ws}/tasks/D-1" check 2>&1)"
  check "check: progress 없음 + 작은 notes → 조용" "" "${out}"
}

# ignoredBy <워크스페이스> <경로> — 전역 무시 파일 없이 git 이 그 경로를 무시하면 "무시", 아니면 "추적"
ignoredBy() {
  if git -C "$1" -c core.excludesFile=/dev/null check-ignore -q -- "$2"; then
    echo 무시
  else
    echo 추적
  fi
}

# 태스크 문서 자리 (_docs/) — 바로 아래 md 만 추적, 하위 폴더 · md 가 아닌 파일 · worktree · .prompts/ 는 무시, done 뒤 archive 에서도 추적,
# 숨긴 태스크는 그대로 숨김, 옛 .gitignore 자동 채우기 (멱등 · archive 줄 순서 · 고친 파일은 그대로), 저장소 이름 거부, docs 의 같은 이름 알림
testTaskDocsDir() {
  local ws="${SANDBOX}/docsdir-ws" old="${SANDBOX}/docsdir-old" files out task

  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  checkContains "init: _docs 바로 아래 md 를 다시 추적하는 줄" '!tasks/*/_docs/*.md' "$(cat "${ws}/.gitignore")"
  check "init: _docs 줄은 archive 줄 뒤" "archive/*/*/" "$(grep -B1 -xF '!tasks/*/_docs/' "${ws}/.gitignore" | head -n 1)"
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init
  runTs "${ws}" new N-1 >/dev/null 2>&1
  task="${ws}/tasks/N-1"
  check "new: _docs/ 를 미리 만들지 않음" "notes.md progress.md" "$(cd "${task}" && ls | tr '\n' ' ' | sed 's/ $//')"
  checkContains "new: progress 「문서」 에 문서 자리 줄" "문서 자리: _docs/" "$(sed -n '/^## 문서/,$p' "${task}/progress.md")"

  mkdir -p "${task}/_docs/sub" "${task}/_docs/attachments" "${task}/_docs/.prompts" "${task}/.prompts" "${task}/repo"
  echo "설계" >"${task}/_docs/a.md"
  echo "깊은 곳" >"${task}/_docs/sub/b.md"
  echo "로그" >"${task}/_docs/x.log"
  echo "비밀" >"${task}/_docs/attachments/secret.txt"
  echo "스크래치" >"${task}/_docs/.prompts/p.md"
  echo "스크래치" >"${task}/.prompts/p.md"
  echo "코드" >"${task}/repo/f.md"
  runTs "${ws}" commit N-1 -m "N-1 문서" >/dev/null 2>&1
  files="$(git -C "${ws}" ls-files)"
  checkContains "_docs: 바로 아래 md 는 추적" "tasks/N-1/_docs/a.md" "${files}"
  checkLacks "_docs: 하위 폴더 md 는 무시" "tasks/N-1/_docs/sub" "${files}"
  checkLacks "_docs: md 가 아닌 파일은 무시" "tasks/N-1/_docs/x.log" "${files}"
  checkLacks "_docs: 그 아래 attachments 는 무시" "secret.txt" "${files}"
  checkLacks "_docs: 그 아래 .prompts 는 무시" "tasks/N-1/_docs/.prompts" "${files}"
  checkLacks "태스크 .prompts/ 는 그대로 무시" "tasks/N-1/.prompts" "${files}"
  checkLacks "worktree 자리는 그대로 무시" "tasks/N-1/repo" "${files}"

  # 사용자가 숨긴 태스크는 그대로 숨겨진다 (부모 폴더가 무시돼 _docs 규칙이 되살리지 않는다)
  printf 'tasks/HID/\narchive/HID/\n' >>"${ws}/.gitignore"
  check "숨긴 태스크: _docs md 도 무시" "무시" "$(ignoredBy "${ws}" tasks/HID/_docs/a.md)"
  check "숨긴 태스크: archive 쪽도 무시" "무시" "$(ignoredBy "${ws}" archive/HID/_docs/a.md)"
  git -C "${ws}" checkout -q -- .gitignore

  # done 뒤 archive 에서도 바로 아래 md 만 추적, upgrade 의 "이미 추적 중인 archive 하위 폴더" 에 _docs 를 세지 않는다
  runTs "${ws}" done N-1 >/dev/null 2>&1
  runTs "${ws}" commit N-1 -m "N-1 완료" >/dev/null 2>&1
  files="$(git -C "${ws}" ls-files)"
  checkContains "done → commit: archive/_docs 의 md 추적" "archive/${NOW_MONTH}/N-1/_docs/a.md" "${files}"
  checkLacks "done → commit: archive/_docs 의 하위 폴더는 무시" "N-1/_docs/sub" "${files}"
  checkLacks "done → commit: 옮기기 전 경로는 지워짐" "tasks/N-1/" "${files}"
  out="$(runTs "${ws}" upgrade 2>&1)"
  checkLacks "upgrade: _docs 는 이미 추적 중인 archive 하위 폴더로 세지 않음" "이미 추적 중인 archive 하위 폴더" "${out}"

  # 저장소 이름 _docs 는 add · new 가 거부한다
  git init -q --bare "${SANDBOX}/_docs.git"
  out="$(runTs "${ws}" add "file://${SANDBOX}/_docs.git" 2>&1)"
  check "add: 이름 _docs 거부 (실패 코드)" "1" "$(runTs "${ws}" add "file://${SANDBOX}/_docs.git" >/dev/null 2>&1; echo $?)"
  checkContains "add: 거부 사유" "태스크 문서 자리와 같은 이름" "${out}"
  check "add: bare 를 만들지 않음" "없음" "$([[ -e "${ws}/.bares/_docs.git" ]] && echo 있음 || echo 없음)"
  checkLacks "add: repos.txt 에 적지 않음" "_docs" "$(cat "${ws}/repos.txt")"
  out="$(runTs "${ws}" new N-2 _docs 2>&1)"
  checkContains "new: 이름 _docs worktree 거부" "태스크 문서 자리와 같은 이름" "${out}"

  # docs — _docs 의 md 도 세고, 같은 이름이 두 자리에 다 있으면 알린다
  mkdir -p "${ws}/tasks/N-2/_docs"
  echo "위" >"${ws}/tasks/N-2/design.md"
  echo "아래" >"${ws}/tasks/N-2/_docs/design.md"
  echo "아래만" >"${ws}/tasks/N-2/_docs/plan.md"
  out="$(runTs "${ws}" docs N-2 2>&1)"
  checkContains "docs: _docs 의 md 도 셈" "_docs/plan.md — " "${out}"
  checkContains "docs: 같은 이름 알림" "같은 이름이 태스크 폴더 바로 아래와 _docs/ 에 다 있음: design.md" "${out}"
  checkLacks "docs: 한 자리에만 있으면 알리지 않음" "plan.md —  문서 자리는" "${out}"
  checkContains "docs: 문서 자리 _docs/ 인데 바로 아래에도 문서" "문서 자리는 _docs/ 인데 태스크 폴더 바로 아래에도 문서가 있음: design.md" "${out}"
  rm -f "${ws}/tasks/N-2/design.md"
  out="$(runTs "${ws}" docs N-2 2>&1)"
  checkLacks "docs: 겹치지 않으면 알리지 않음" "같은 이름이" "${out}"
  checkLacks "docs: 자리가 맞으면 알리지 않음" "문서 자리는" "${out}"
  sed -i '' 's/^문서 자리: _docs\/$/문서 자리: 태스크 폴더 바로 아래/' "${ws}/tasks/N-2/progress.md"
  out="$(runTs "${ws}" docs N-2 2>&1)"
  checkContains "docs: 문서 자리 바로 아래인데 _docs 에도 문서" "문서 자리는 태스크 폴더 바로 아래인데 _docs/ 에도 문서가 있음: design.md, plan.md" "${out}"
  sed -i '' '/^문서 자리:/d' "${ws}/tasks/N-2/progress.md"
  echo "위의 다른 문서" >"${ws}/tasks/N-2/other.md"
  out="$(runTs "${ws}" docs N-2 2>&1)"
  checkContains "docs: 줄 없이 두 자리를 다 씀" "두 자리를 다 씀 — 태스크 폴더 바로 아래: other.md / _docs/: design.md, plan.md" "${out}"
  rm -f "${ws}/tasks/N-2/other.md"

  # commit — 비밀 값 꼴이 든 _docs md 는 빼고 커밋하고 알린다 (값은 내지 않는다). 이미 추적 중인 파일에 생겨도 뺀다
  printf '# 브리프\n접속: password=hunter2hunter2\n' >"${ws}/tasks/N-2/_docs/brief.md"
  out="$(runTs "${ws}" commit N-2 -m "N-2 문서" 2>&1)"
  files="$(git -C "${ws}" ls-files)"
  checkContains "commit 비밀 값: 다른 _docs md 는 올라감" "tasks/N-2/_docs/plan.md" "${files}"
  checkLacks "commit 비밀 값: 걸린 md 는 안 올라감" "tasks/N-2/_docs/brief.md" "${files}"
  checkContains "commit 비밀 값: 알림" "비밀 값 꼴이 든 문서는 커밋하지 않았습니다 (값은 출력하지 않음): tasks/N-2/_docs/brief.md" "${out}"
  checkLacks "commit 비밀 값: 값은 출력하지 않음" "hunter2" "${out}"
  check "commit 비밀 값: 스테이징에 남기지 않음" "" "$(git -C "${ws}" diff --cached --name-only)"
  echo "token: ghp_$(printf 'a%.0s' $(seq 1 36))" >>"${ws}/tasks/N-2/_docs/plan.md"
  echo "### 2026-12-09 12:00 — 한 일" >>"${ws}/tasks/N-2/notes.md"
  out="$(runTs "${ws}" commit N-2 -m "N-2 둘째" 2>&1)"
  checkContains "commit 비밀 값: 추적 중인 파일도 뺌 — 알림" "tasks/N-2/_docs/plan.md" "${out}"
  checkLacks "commit 비밀 값: 추적 중인 파일의 새 내용은 안 올라감" "ghp_" "$(git -C "${ws}" show HEAD:tasks/N-2/_docs/plan.md)"
  checkContains "commit 비밀 값: 나머지는 커밋" "tasks/N-2/notes.md" "$(git -C "${ws}" show --name-only --format= HEAD)"
  rm -f "${ws}/tasks/N-2/_docs/brief.md"
  git -C "${ws}" checkout -q -- tasks/N-2/_docs/plan.md

  # init 을 다시 돌려도 사용자가 지운 _docs 줄을 하나씩 되살리지 않는다
  grep -vxF 'archive/*/_docs/*' "${ws}/.gitignore" >"${ws}/.gitignore.new" && mv "${ws}/.gitignore.new" "${ws}/.gitignore"
  runTs "${ws}" init >/dev/null 2>&1
  check "init 다시: 지운 _docs 줄을 되살리지 않음" "0" "$(grep -cxF 'archive/*/_docs/*' "${ws}/.gitignore")"
  git -C "${ws}" checkout -q -- .gitignore

  # 옛 .gitignore (2.21.0 꼴) — 아무 명령이나 실행하면 여섯 줄을 한꺼번에 채운다. 두 번 돌려도 한 번만
  git init -q "${old}"
  mkdir -p "${old}/.bares" "${old}/tasks/O-1/_docs" "${old}/archive/O-2/_docs"
  printf '.bares/\n.local/\nshared/\ntasks/*/*/\narchive/*/*/\n' >"${old}/.gitignore"
  echo "# O-1" >"${old}/tasks/O-1/notes.md"
  echo "옛" >"${old}/archive/O-2/notes.md"
  git -C "${old}" add -A && git -C "${old}" commit -qm old
  out="$(runTs "${old}" check 2>&1)"
  checkContains "옛 .gitignore → check 사유" ".gitignore 에 태스크 문서 자리 (_docs/) 추적 규칙 없음" "${out}"
  check "옛 .gitignore → check 는 쓰지 않음" "무시" "$(ignoredBy "${old}" tasks/O-1/_docs/a.md)"
  out="$(runTs "${old}" list 2>&1)"
  checkContains "옛 .gitignore → 명령 실행 때 채움" "태스크 문서 자리 (_docs/ 바로 아래 md) 추적 규칙 추가" "${out}"
  check "채운 뒤: tasks/_docs md 추적" "추적" "$(ignoredBy "${old}" tasks/O-1/_docs/a.md)"
  check "채운 뒤: archive/_docs md 추적" "추적" "$(ignoredBy "${old}" archive/O-2/_docs/a.md)"
  check "채운 뒤: _docs 하위 폴더는 무시" "무시" "$(ignoredBy "${old}" tasks/O-1/_docs/s/a.md)"
  runTs "${old}" list >/dev/null 2>&1
  out="$(runTs "${old}" upgrade 2>&1)"
  checkLacks "두 번째부터: 다시 넣지 않음" "추적 규칙 추가" "${out}"
  check "두 번째부터: 줄은 한 번씩" "1 1" "$(grep -cxF '!tasks/*/_docs/*.md' "${old}/.gitignore") $(grep -cxF 'archive/*/_docs/*' "${old}/.gitignore")"
  check "채운 뒤: check 는 조용" "" "$(runTs "${old}" check 2>&1)"

  # archive 줄도 없는 더 옛 .gitignore — archive 줄과 _docs 줄을 둘 다, archive 줄을 앞에
  printf '.bares/\ntasks/*/*/\narchive/*/attachments/\n' >"${old}/.gitignore"
  out="$(runTs "${old}" list 2>&1)"
  checkContains "더 옛 .gitignore: archive 줄 채움" "archive 하위 폴더 제외 규칙 추가" "${out}"
  checkContains "더 옛 .gitignore: _docs 줄 채움" "태스크 문서 자리" "${out}"
  check "더 옛 .gitignore: archive 줄이 _docs 줄 앞" "archive/*/*/" "$(grep -B1 -xF '!tasks/*/_docs/' "${old}/.gitignore" | head -n 1)"
  check "더 옛 .gitignore: archive/_docs md 추적" "추적" "$(ignoredBy "${old}" archive/O-2/_docs/a.md)"
  check "더 옛 .gitignore: archive 하위 폴더는 무시" "무시" "$(ignoredBy "${old}" archive/O-2/sub/a.md)"

  # _docs 줄만 있고 archive 줄이 없으면 — _docs 의 !archive 줄을 일부러 푼 규칙으로 세지 않고, archive 줄은 _docs 줄 앞에 넣는다
  { printf '.bares/\ntasks/*/*/\n'; printf '%s\n' '!tasks/*/_docs/' 'tasks/*/_docs/*' '!tasks/*/_docs/*.md' '!archive/*/_docs/' 'archive/*/_docs/*' '!archive/*/_docs/*.md'; } >"${old}/.gitignore"
  out="$(runTs "${old}" list 2>&1)"
  checkContains "_docs 줄만 있음: archive 줄 채움" "archive 하위 폴더 제외 규칙 추가" "${out}"
  check "_docs 줄만 있음: archive 줄을 _docs 줄 앞에" "archive/*/*/" "$(grep -B1 -xF '!tasks/*/_docs/' "${old}/.gitignore" | head -n 1)"
  check "_docs 줄만 있음: archive/_docs md 추적" "추적" "$(ignoredBy "${old}" archive/O-2/_docs/a.md)"

  # 사용자가 고친 .gitignore (_docs 를 언급) 는 건드리지 않고, commit 이 막힌 md 를 알린다
  printf '.bares/\ntasks/*/*/\narchive/*/*/\n# _docs 는 내 방식으로\n' >"${old}/.gitignore"
  git -C "${old}" add .gitignore && git -C "${old}" commit -qm mine
  echo "막힌 문서" >"${old}/tasks/O-1/_docs/a.md"
  out="$(runTs "${old}" commit O-1 2>&1)"
  checkLacks "고친 .gitignore: 채우지 않음" "추적 규칙 추가" "${out}"
  check "고친 .gitignore: 그대로" "" "$(git -C "${old}" status --porcelain -- .gitignore)"
  checkContains "commit: _docs md 가 막혔으면 알림" "_docs/ 의 md 1개가 워크스페이스 .gitignore 에 막혀" "${out}"

  # 일부러 푼 !archive 규칙이 있으면 archive 줄은 넣지 않고, _docs 줄은 넣는다
  printf '.bares/\ntasks/*/*/\n!archive/*/attachments/\n' >"${old}/.gitignore"
  out="$(runTs "${old}" list 2>&1)"
  checkLacks "!archive 규칙: archive 줄은 넣지 않음" "archive 하위 폴더 제외 규칙 추가" "${out}"
  checkContains "!archive 규칙: _docs 줄은 넣음" "태스크 문서 자리" "${out}"
}

# 두 장비가 같은 설정 줄 (.gitignore 자동 채우기 · upgrade 의 tasks/CLAUDE.md) 을 따로 가질 때 — 먼저 push 한 장비 뒤에 다른 장비의 commit 이
# 원격 합치기에서 멈추지 않는다. 워크스페이스는 상위 repo 안 (그룹) 에 둔다 — 상위 repo 기준 경로 계산도 함께 본다
testDocsRemoteMerge() {
  local remote="${SANDBOX}/merge-remote.git" seed="${SANDBOX}/merge-seed" one="${SANDBOX}/merge-one" two="${SANDBOX}/merge-two" out

  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  git init -q --bare "${remote}"
  git init -q "${seed}"
  mkdir -p "${seed}/grp/tasks/M-1"
  : >"${seed}/grp/repos.txt"
  printf '.bares/\n.local/\nshared/\ntasks/*/*/\narchive/*/*/\n' >"${seed}/grp/.gitignore"
  # upgrade 가 바꿀 옛 지도 — 표식 안쪽이 지금 틀과 다르다
  printf '<!-- taskspace:begin -->\n# 옛 지도\n<!-- taskspace:end -->\n' >"${seed}/grp/tasks/CLAUDE.md"
  echo "# M-1" >"${seed}/grp/tasks/M-1/notes.md"
  git -C "${seed}" add -A && git -C "${seed}" commit -qm seed
  git -C "${seed}" remote add origin "${remote}"
  git -C "${seed}" push -q -u origin HEAD 2>/dev/null
  git clone -q "${remote}" "${one}"
  git clone -q "${remote}" "${two}"

  # 첫 장비: upgrade 가 두 파일을 커밋 · push 한다
  runTs "${one}/grp" upgrade >/dev/null 2>&1
  check "첫 장비: upgrade 가 설정 파일을 커밋 · push" "$(cat "${one}/grp/.gitignore")" "$(git -C "${remote}" show HEAD:grp/.gitignore)"

  # 둘째 장비: 같은 내용이 미커밋으로 있음 (2.34.0 까지의 upgrade 는 커밋하지 않았다) → 태스크 기록 commit
  cp "${one}/grp/.gitignore" "${two}/grp/.gitignore"
  cp "${one}/grp/tasks/CLAUDE.md" "${two}/grp/tasks/CLAUDE.md"
  check "둘째 장비: 같은 내용이 미커밋으로" "$(git -C "${one}" show HEAD:grp/.gitignore)" "$(cat "${two}/grp/.gitignore")"
  echo "둘째 장비 기록" >>"${two}/grp/tasks/M-1/notes.md"
  out="$(runTs "${two}/grp" commit M-1 -m "M-1 둘째" 2>&1)"
  checkContains "같은 설정 줄: 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  checkLacks "같은 설정 줄: 멈추지 않음" "합치지 못했습니다" "${out}"
  check "같은 설정 줄: 원격과 같아짐" "$(git -C "${two}" rev-parse HEAD)" "$(git -C "${remote}" rev-parse HEAD)"
  check "같은 설정 줄: 두 파일 모두 미커밋 변경 없음" "" "$(git -C "${two}" status --porcelain -- grp/.gitignore grp/tasks/CLAUDE.md)"
  checkContains "같은 설정 줄: _docs 줄 그대로" '!tasks/*/_docs/*.md' "$(cat "${two}/grp/.gitignore")"

  # 내용이 다르면 되돌리지 않는다 — 합치지 못하고 멈추며 미커밋 변경은 그대로
  git -C "${one}" pull -q --no-rebase --no-edit 2>/dev/null
  echo "# 첫 장비 줄" >>"${one}/grp/.gitignore"
  git -C "${one}" commit -qm "첫 장비 줄" -- grp/.gitignore && git -C "${one}" push -q 2>/dev/null
  echo "# 둘째 장비 줄" >>"${two}/grp/.gitignore"
  echo "둘째 장비 셋째" >>"${two}/grp/tasks/M-1/notes.md"
  out="$(runTs "${two}/grp" commit M-1 -m "M-1 셋째" 2>&1)"
  checkContains "다른 설정 줄: 합치지 못하면 멈춤" "합치지 못했습니다" "${out}"
  check "다른 설정 줄: 미커밋 변경 그대로" "# 둘째 장비 줄" "$(tail -n 1 "${two}/grp/.gitignore")"
}

# 워크스페이스 둘을 묶은 상위 repo — 다른 워크스페이스 (명령을 돌리지 않은 그룹) 의 같은 설정 줄도 되돌려 합친다.
# 합치기가 다른 이유 (notes 충돌) 로 실패하면 되돌렸던 설정 파일을 되돌리기 전 내용으로 다시 써 둔다
testDocsRemoteMergeGroups() {
  local remote="${SANDBOX}/groups-remote.git" seed="${SANDBOX}/groups-seed" one="${SANDBOX}/groups-one" two="${SANDBOX}/groups-two"
  local three="${SANDBOX}/groups-three" group out

  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  git init -q --bare "${remote}"
  git init -q "${seed}"
  for group in grpA grpB; do
    mkdir -p "${seed}/${group}/tasks/M-1"
    : >"${seed}/${group}/repos.txt"
    printf '.bares/\n.local/\nshared/\ntasks/*/*/\narchive/*/*/\n' >"${seed}/${group}/.gitignore"
    printf '<!-- taskspace:begin -->\n# 옛 지도\n<!-- taskspace:end -->\n' >"${seed}/${group}/tasks/CLAUDE.md"
    echo "# M-1" >"${seed}/${group}/tasks/M-1/notes.md"
  done
  git -C "${seed}" add -A && git -C "${seed}" commit -qm seed
  git -C "${seed}" remote add origin "${remote}"
  git -C "${seed}" push -q -u origin HEAD 2>/dev/null
  git clone -q "${remote}" "${one}"
  git clone -q "${remote}" "${two}"
  git clone -q "${remote}" "${three}"

  # copySettings <워크스페이스 묶음> — 첫 장비와 같은 설정을 미커밋으로 둔다 (2.34.0 까지의 upgrade 는 커밋하지 않았다)
  copySettings() {
    local group

    for group in grpA grpB; do
      cp "${one}/${group}/.gitignore" "$1/${group}/.gitignore"
      cp "${one}/${group}/tasks/CLAUDE.md" "$1/${group}/tasks/CLAUDE.md"
    done
  }

  # 첫 장비: 두 그룹 upgrade (스스로 커밋 · push) + grpA 기록
  for group in grpA grpB; do
    runTs "${one}/${group}" upgrade >/dev/null 2>&1
  done
  echo "첫 장비 기록" >>"${one}/grpA/tasks/M-1/notes.md"
  git -C "${one}" commit -qm "첫 장비 기록" -- grpA/tasks/M-1/notes.md
  git -C "${one}" push -q 2>/dev/null

  # 셋째 장비: 두 그룹 모두 같은 설정이 미커밋 → grpA 에서 commit → 두 그룹 것을 다 되돌리고 합쳐 push
  copySettings "${three}"
  echo "셋째 장비 문서" >"${three}/grpA/tasks/M-1/plan.md"
  out="$(runTs "${three}/grpA" commit M-1 -m "M-1 셋째" 2>&1)"
  checkContains "그룹 둘: 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  check "그룹 둘: 원격과 같아짐" "$(git -C "${three}" rev-parse HEAD)" "$(git -C "${remote}" rev-parse HEAD)"
  check "그룹 둘: 다른 그룹 설정도 미커밋 변경 없음" "" "$(git -C "${three}" status --porcelain -- grpA/.gitignore grpA/tasks/CLAUDE.md grpB/.gitignore grpB/tasks/CLAUDE.md)"

  # 둘째 장비: 같은 설정이 미커밋인데 notes 가 원격과 충돌 → 멈추고, 설정 파일은 되돌리기 전 내용으로 남는다
  copySettings "${two}"
  echo "둘째 장비 기록" >>"${two}/grpA/tasks/M-1/notes.md"
  out="$(runTs "${two}/grpA" commit M-1 -m "M-1 둘째" 2>&1)"
  checkContains "합치기 실패: 멈춤" "합치지 못했습니다" "${out}"
  for group in grpA grpB; do
    check "합치기 실패: ${group} .gitignore 는 되돌리기 전 내용" "$(git -C "${one}" show HEAD:${group}/.gitignore)" "$(cat "${two}/${group}/.gitignore")"
    check "합치기 실패: ${group} 지도도 되돌리기 전 내용" "$(git -C "${one}" show HEAD:${group}/tasks/CLAUDE.md)" "$(cat "${two}/${group}/tasks/CLAUDE.md")"
  done
  check "합치기 실패: 진행 중인 rebase 없음" "없음" "$([[ -d "$(git -C "${two}" rev-parse --git-path rebase-merge)" ]] && echo 있음 || echo 없음)"
}

# status line 링크 파일 — 쓰기 · 읽기 · 덮어쓰기 · 잘못된 주소 거부 · 없는 태스크, 그리고 기존 명령 (commit · docs · check · done) 이 그 파일과 함께 도는지
testStatuslineLink() {
  local ws="${SANDBOX}/link-ws" link="${SANDBOX}/link-ws/tasks/L-1/.statusline-link" out err rc

  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init
  runTs "${ws}" new L-1 >/dev/null 2>&1

  out="$(runTs "${ws}" statusline-link L-1 2>"${SANDBOX}/link.err")"; rc=$?
  err="$(cat "${SANDBOX}/link.err")"
  check "statusline-link 읽기: 파일이 없으면 출력 없음" "" "${out}"
  check "statusline-link 읽기: 파일이 없어도 종료코드 0" "0" "${rc}"
  checkContains "statusline-link 읽기: 없다는 안내는 stderr 로" "status line 링크가 없습니다" "${err}"

  runTs "${ws}" statusline-link L-1 "https://example.com/browse/PROJ-123" >/dev/null 2>&1; rc=$?
  check "statusline-link 쓰기: 종료코드 0" "0" "${rc}"
  check "statusline-link 쓰기: 첫 줄이 주소, 끝에 개행 하나뿐" "$(printf 'https://example.com/browse/PROJ-123\n' | od -c)" "$(od -c <"${link}")"
  check "statusline-link 읽기: 쓴 주소 한 줄" "https://example.com/browse/PROJ-123" "$(runTs "${ws}/tasks/L-1" statusline-link L-1 2>/dev/null)"

  runTs "${ws}" statusline-link L-1 "https://example.com/archives/C1/p1?thread_ts=1.2&cid=C1" >/dev/null 2>&1
  check "statusline-link 덮어쓰기: 새 주소 (& 든 쓰레드 주소)" "https://example.com/archives/C1/p1?thread_ts=1.2&cid=C1" "$(cat "${link}")"

  rc="$(runTs "${ws}" statusline-link L-1 "https://example.com/a b" >/dev/null 2>&1; echo $?)"
  check "statusline-link: 공백 든 주소 → 오류" "1" "${rc}"
  rc="$(runTs "${ws}" statusline-link L-1 "ftp://example.com/file" >/dev/null 2>&1; echo $?)"
  check "statusline-link: http 가 아닌 주소 → 오류" "1" "${rc}"
  rc="$(runTs "${ws}" statusline-link L-1 "$(printf 'https://example.com/a\nhttps://example.com/b')" >/dev/null 2>&1; echo $?)"
  check "statusline-link: 개행 든 주소 → 오류" "1" "${rc}"
  check "statusline-link: 거부한 주소는 쓰지 않음" "https://example.com/archives/C1/p1?thread_ts=1.2&cid=C1" "$(cat "${link}")"

  printf 'not a link\n' >"${SANDBOX}/link-bad"
  cp "${link}" "${SANDBOX}/link-keep"
  cp "${SANDBOX}/link-bad" "${link}"
  out="$(runTs "${ws}" statusline-link L-1 2>/dev/null)"; rc=$?
  check "statusline-link 읽기: 꼴이 아닌 파일 → 출력 없음 · 종료코드 0" "0:" "${rc}:${out}"
  cp "${SANDBOX}/link-keep" "${link}"

  out="$(runTs "${ws}" statusline-link NOPE-1 "https://example.com/browse/PROJ-123" 2>&1)"; rc=$?
  check "statusline-link: 없는 태스크 → 오류" "1" "${rc}"
  checkContains "statusline-link: 없는 태스크 알림" "진행 중인 태스크가 아닙니다: tasks/NOPE-1" "${out}"

  # 기존 명령 — commit 이 함께 싣고, docs · check 는 그 파일을 보지 않고, done 이 archive 로 함께 옮긴다
  runTs "${ws}" commit L-1 -m "L-1 링크" >/dev/null 2>&1
  checkContains "commit: 링크 파일을 함께 커밋" "tasks/L-1/.statusline-link" "$(git -C "${ws}" show --name-only --format= HEAD)"
  out="$(runTs "${ws}" docs L-1 2>&1)"
  checkLacks "docs: 링크 파일은 목록에 없음" "statusline-link" "${out}"
  out="$(runTs "${ws}/tasks/L-1" check 2>&1)"
  check "check: 링크 파일이 있어도 조용" "" "${out}"
  runTs "${ws}" done L-1 >/dev/null 2>&1
  runTs "${ws}" commit L-1 -m "L-1 완료" >/dev/null 2>&1
  checkContains "done → commit: 링크 파일이 archive 로 함께" "archive/${NOW_MONTH}/L-1/.statusline-link" "$(git -C "${ws}" ls-files)"
  rc="$(runTs "${ws}" statusline-link L-1 "https://example.com/browse/PROJ-123" >/dev/null 2>&1; echo $?)"
  check "statusline-link: archive 로 옮긴 태스크 → 오류" "1" "${rc}"
}

# ---------------------------------------------------------------- handoff (다른 장비로 옮기기)
# 원격은 모두 sandbox 안의 file:// 저장소. 떠나는 쪽 · 도착 쪽 워크스페이스는 루트 · 홈 경로가 다르다

readonly HO="${SANDBOX}/handoff"

# 전역 git 설정 (서명 등) 에 걸리지 않게 시험 전용 설정만 쓴다. 동시에 도는 시험이 모두 물려받게 그 앞에서 한 번 부른다
hoGitConfig() {
  mkdir -p "${HO}"
  export GIT_CONFIG_GLOBAL="${HO}/gitconfig" GIT_CONFIG_NOSYSTEM=1
  git config -f "${GIT_CONFIG_GLOBAL}" user.name t
  git config -f "${GIT_CONFIG_GLOBAL}" user.email t@example.com
  git config -f "${GIT_CONFIG_GLOBAL}" commit.gpgsign false
  git config -f "${GIT_CONFIG_GLOBAL}" tag.gpgsign false
  git config -f "${GIT_CONFIG_GLOBAL}" init.defaultBranch main
}

# hoRemote <bare 경로> — 파일 하나를 커밋한 main 이 있는 원격
hoRemote() {
  local bare="$1" seed="$1.seed"

  git init -q --bare "${bare}"
  git init -q "${seed}"
  echo "base" >"${seed}/a.txt"
  git -C "${seed}" add -A && git -C "${seed}" commit -qm base
  git -C "${seed}" push -q "${bare}" HEAD:main 2>/dev/null
  rm -rf "${seed}"
}

# hoInit <이름> — ${HO}/<이름>/ 아래에 원격 (ws · code · lib) 과 떠나는 쪽 워크스페이스 left 를 만들고 태스크 H-1 (code · lib) 을 연다.
# 도착 쪽은 hoClone 으로 만든다
hoInit() {
  local base="${HO}/$1"

  mkdir -p "${base}/remotes" "${base}/home-left" "${base}/home-right"
  git init -q --bare "${base}/remotes/ws.git"
  hoRemote "${base}/remotes/code.git"
  hoRemote "${base}/remotes/lib.git"
  git init -q "${base}/left"
  runTs "${base}/left" init >/dev/null 2>&1
  git -C "${base}/left" add -A && git -C "${base}/left" commit -qm init
  git -C "${base}/left" remote add origin "file://${base}/remotes/ws.git"
  git -C "${base}/left" push -q -u origin HEAD 2>/dev/null
  runTs "${base}/left" add "file://${base}/remotes/code.git" "file://${base}/remotes/lib.git" >/dev/null 2>&1
  runTs "${base}/left" new H-1 code=feature/h1 lib=feature/h1 >/dev/null 2>&1
  runTs "${base}/left" commit H-1 -m "H-1 시작" >/dev/null 2>&1
}

# hoClone <이름> <폴더> — 같은 워크스페이스 원격을 다른 루트 경로에 받는다 (다른 장비)
hoClone() {
  git clone -q "file://${HO}/$1/remotes/ws.git" "${HO}/$1/$2" 2>/dev/null
}

# hoPause <루트> [내용] — 메인 세션 main 의 멈춘 지점 기록
hoPause() {
  mkdir -p "$1/.handoff/H-1/pause"
  printf '%s\n' "${2:-# main 멈춘 지점 — 작업 폴더: $1/tasks/H-1/code}" >"$1/.handoff/H-1/pause/main.md"
}

# hoState <worktree> — HEAD · 커밋 안 한 변경 · 추적 안 된 파일 내용을 한 덩어리로 (두 장비를 비교할 때). 싣지 않는 big.bin 은 뺀다
hoState() {
  (
    cd "$1" || exit 1
    git rev-parse HEAD
    git diff HEAD --no-color
    git ls-files --others --exclude-standard -z | sort -z | xargs -0 shasum 2>/dev/null | grep -v ' big\.bin$'
  )
}

# 기본 왕복 — 떠나는 쪽 (push 안 한 커밋 + 고친 파일 + 추적 안 된 파일) → 도착 쪽 → 더 고친 뒤 되돌아옴
testHandoffRoundTrip() {
  local base="${HO}/trip" left right code before out manifest rc

  hoInit trip
  left="${base}/left"
  code="${left}/tasks/H-1/code"
  echo "push 안 한 커밋" >"${code}/c1.txt"
  git -C "${code}" add -A && git -C "${code}" commit -qm c1
  echo "lib 커밋" >"${left}/tasks/H-1/lib/l1.txt"
  git -C "${left}/tasks/H-1/lib" add -A && git -C "${left}/tasks/H-1/lib" commit -qm l1
  echo "고침" >>"${code}/a.txt"
  echo "새 파일" >"${code}/new.txt"
  head -c 1200000 /dev/zero >"${code}/big.bin"
  printf '# 브리프\n작업 폴더: %s\n메모: %s/memo.md\n' "${code}" "${base}/home-left" >"${code}/.prompts/brief.md"
  echo '{"log": 1}' >"${code}/.prompts/run.jsonl"
  mkdir -p "${left}/tasks/H-1/.prompts"
  echo "# 계획" >"${left}/tasks/H-1/.prompts/plan.md"
  hoPause "${left}"
  before="$(hoState "${code}")"

  # --dry-run 은 아무것도 바꾸지 않는다
  out="$(TEST_HOME="${base}/home-left" runTs "${left}" handoff pack H-1 --main main --dry-run 2>&1)"
  rc=$?
  check "handoff dry-run: 종료코드 0" "0" "${rc}"
  checkContains "handoff dry-run: 추적 안 된 파일 목록" "추적 안 된 파일: new.txt" "${out}"
  checkContains "handoff dry-run: 큰 파일은 안 실음" "large code/big.bin" "${out}"
  checkContains "handoff dry-run: 실을 기록" "prompts/code/brief.md" "${out}"
  check "handoff dry-run: 작업 폴더 그대로" "${before}" "$(hoState "${code}")"
  check "handoff dry-run: 원격 ref 없음" "" "$(git ls-remote "${base}/remotes/code.git" 'refs/handoff/*')"
  check "handoff dry-run: manifest 없음" "없음" "$([[ -e "${left}/.handoff/H-1/manifest.md" ]] && echo 있음 || echo 없음)"
  check "handoff dry-run: stash 없음" "" "$(git -C "${code}" stash list)"

  head -c 31744 /dev/zero | tr '\0' 'x' | fold -w 100 >>"${left}/tasks/H-1/progress.md"
  out="$(TEST_HOME="${base}/home-left" runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff pack: 종료코드 0" "0" "${rc}"
  checkContains "handoff pack: 임시 ref (push 안 한 브랜치)" "refs/handoff/H-1/code" "$(git ls-remote "${base}/remotes/code.git")"
  checkContains "handoff pack: 깨끗해도 원격에 없는 HEAD 는 ref 로" "refs/handoff/H-1/lib" "$(git ls-remote "${base}/remotes/lib.git")"
  check "handoff pack: 태스크 브랜치는 push 하지 않음" "" "$(git ls-remote "${base}/remotes/code.git" refs/heads/feature/h1)"
  check "handoff pack: 작업 폴더를 비움" "" "$(git -C "${code}" status --porcelain)"
  checkContains "handoff pack: stash 에 사본" "handoff H-1" "$(git -C "${code}" stash list)"
  manifest="$(git --git-dir="${base}/remotes/ws.git" show main:.handoff/H-1/manifest.md 2>/dev/null)"
  checkContains "handoff pack: manifest push" "main_session: main" "${manifest}"
  checkContains "handoff pack: 큰 파일은 manifest 에" "not_carried: large code/big.bin" "${manifest}"
  checkContains "handoff pack: jsonl 은 manifest 에" "not_carried: record code/run.jsonl" "${manifest}"
  check "handoff pack: 커밋 메시지" "H-1 다른 장비로 옮김" "$(git --git-dir="${base}/remotes/ws.git" log -1 --format=%s main)"
  checkContains "handoff pack: 넘은 progress.md 를 함께 올림" "H-1/progress.md" "$(git --git-dir="${base}/remotes/ws.git" show --name-only --format= main)"
  checkLacks "handoff pack: 안에서 부른 commit 은 상한을 알리지 않음" "상한" "${out}"
  checkContains "handoff pack: 큰 파일은 stash 에 남는다고 알림" "작업 폴더의 큰 파일 · 제외 경로 1건 → stash" "${out}"
  checkContains "handoff pack: .prompts/ 의 jsonl 은 .prompts/ 에 그대로라고 알림" "기록 1건 → .prompts/ 에 그대로 (stash 에 없음)" "${out}"
  check "handoff pack: .prompts/ 의 jsonl 은 실제로 그 자리에 남음" "있음" "$([[ -f "${code}/.prompts/run.jsonl" ]] && echo 있음 || echo 없음)"

  out="$(TEST_HOME="${base}/home-left" runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff pack 두 번: 종료코드 6" "6" "${rc}"
  checkContains "handoff pack 두 번: 받지 않은 pack 알림" "handoff unpack H-1" "${out}"

  # 도착 쪽 — 다른 루트 · 다른 홈
  hoClone trip right
  right="${base}/right"
  out="$(TEST_HOME="${base}/home-right" runTs "${right}" handoff unpack H-1 2>"${HO}/err")"
  rc=$?
  check "handoff unpack: 종료코드 0" "0" "${rc}"
  check "handoff unpack: 같은 HEAD · 같은 변경" "${before}" "$(hoState "${right}/tasks/H-1/code")"
  check "handoff unpack: lib 도 같은 HEAD" "$(git -C "${left}/tasks/H-1/lib" rev-parse HEAD)" "$(git -C "${right}/tasks/H-1/lib" rev-parse HEAD)"
  check "handoff unpack: 큰 파일은 오지 않음" "없음" "$([[ -e "${right}/tasks/H-1/code/big.bin" ]] && echo 있음 || echo 없음)"
  checkContains "handoff unpack: 기록 복원 · 루트 치환" "작업 폴더: ${right}/tasks/H-1/code" "$(cat "${right}/tasks/H-1/code/.prompts/brief.md")"
  checkContains "handoff unpack: 홈 치환" "메모: ${base}/home-right/memo.md" "$(cat "${right}/tasks/H-1/code/.prompts/brief.md")"
  check "handoff unpack: 태스크 기록 복원" "# 계획" "$(cat "${right}/tasks/H-1/.prompts/plan.md" 2>/dev/null)"
  checkContains "handoff unpack: 멈춘 지점 기록 (치환)" "${right}/tasks/H-1/code" "$(cat "${right}"/tasks/H-1/.prompts/handoff-*/pause/main.md 2>/dev/null)"
  check "handoff unpack: 임시 ref 지움" "" "$(git ls-remote "${base}/remotes/code.git" 'refs/handoff/*')$(git ls-remote "${base}/remotes/lib.git" 'refs/handoff/*')"
  check "handoff unpack: .handoff/H-1 지움 (원격)" "없음" "$(git --git-dir="${base}/remotes/ws.git" cat-file -e main:.handoff/H-1 2>/dev/null && echo 있음 || echo 없음)"
  checkContains "handoff unpack: 출력 main_session" "main_session: main" "${out}"
  checkContains "handoff unpack: 출력 안 실음" "not_carried: large code/big.bin" "${out}"
  checkLacks "handoff unpack: 도착 쪽에 handoff stash 없음" "stash:" "${out}"

  # 도착 쪽에서 더 고친 뒤 되돌아옴 — 떠났던 쪽은 작업 폴더가 비워져 있어 통과
  echo "도착 쪽에서 고침" >>"${right}/tasks/H-1/code/a.txt"
  git -C "${right}/tasks/H-1/code" add -A && git -C "${right}/tasks/H-1/code" commit -qm c2
  echo "도착 쪽 미커밋" >"${right}/tasks/H-1/code/later.txt"
  hoPause "${right}"
  before="$(hoState "${right}/tasks/H-1/code")"
  TEST_HOME="${base}/home-right" runTs "${right}" handoff pack H-1 --main main >/dev/null 2>&1
  rc=$?
  check "handoff 되돌아감 pack: 종료코드 0" "0" "${rc}"
  out="$(TEST_HOME="${base}/home-left" runTs "${left}" handoff unpack H-1 2>"${HO}/err")"
  rc=$?
  check "handoff 되돌아옴 unpack: 종료코드 0" "0" "${rc}"
  check "handoff 되돌아옴 unpack: 같은 HEAD · 같은 변경" "${before}" "$(hoState "${code}")"
  checkContains "handoff 되돌아옴 unpack: 이 장비 stash 를 알림" "stash: code" "${out}"
}

# 떠난 쪽에서 마음을 바꿔 같은 장비에서 unpack
testHandoffSameMachine() {
  local base="${HO}/same" left code before rc

  hoInit same
  left="${base}/left"
  code="${left}/tasks/H-1/code"
  echo "고침" >>"${code}/a.txt"
  echo "새 파일" >"${code}/new.txt"
  hoPause "${left}"
  before="$(hoState "${code}")"
  runTs "${left}" handoff pack H-1 --main main >/dev/null 2>&1
  runTs "${left}" handoff unpack H-1 >/dev/null 2>&1
  rc=$?
  check "handoff 같은 장비 unpack: 종료코드 0" "0" "${rc}"
  check "handoff 같은 장비 unpack: 변경이 돌아옴" "${before}" "$(hoState "${code}")"
  check "handoff 같은 장비 unpack: .handoff 지움" "없음" "$([[ -e "${left}/.handoff/H-1" ]] && echo 있음 || echo 없음)"
}

# push 가 거절되면 워크스페이스 · 작업 폴더 · 태스크 브랜치가 그대로고, 원인을 푼 뒤 다시 실행하면 된다
testHandoffPushFail() {
  local base="${HO}/pf" left code before ws_head rc out

  hoInit pf
  left="${base}/left"
  code="${left}/tasks/H-1/code"
  printf '#!/bin/sh\necho "handoff ref 거절 (시험)" >&2\nexit 1\n' >"${base}/remotes/code.git/hooks/pre-receive"
  chmod +x "${base}/remotes/code.git/hooks/pre-receive"
  echo "고침" >>"${code}/a.txt"
  hoPause "${left}"
  before="$(hoState "${code}")"
  ws_head="$(git -C "${left}" rev-parse HEAD)"
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff push 실패: 종료코드 6" "6" "${rc}"
  checkContains "handoff push 실패: 원인을 그대로" "handoff ref 거절 (시험)" "${out}"
  check "handoff push 실패: 작업 폴더 그대로" "${before}" "$(hoState "${code}")"
  check "handoff push 실패: 브랜치 그대로" "feature/h1" "$(git -C "${code}" symbolic-ref --short HEAD)"
  check "handoff push 실패: stash 없음" "" "$(git -C "${code}" stash list)"
  check "handoff push 실패: 워크스페이스 커밋 없음" "${ws_head}" "$(git -C "${left}" rev-parse HEAD)"
  check "handoff push 실패: manifest 없음" "없음" "$([[ -e "${left}/.handoff/H-1/manifest.md" ]] && echo 있음 || echo 없음)"
  rm -f "${base}/remotes/code.git/hooks/pre-receive"
  runTs "${left}" handoff pack H-1 --main main >/dev/null 2>&1
  rc=$?
  check "handoff push 실패 뒤 다시: 종료코드 0" "0" "${rc}"
}

# 병합 중 · 떠 있는 HEAD · .bares 밖 worktree — 멈추고 아무것도 바꾸지 않는다
testHandoffBlocked() {
  local base="${HO}/blk" left code ext before rc out

  hoInit blk
  left="${base}/left"
  code="${left}/tasks/H-1/code"
  hoPause "${left}"

  git -C "${code}" checkout -q -b side
  echo "옆" >"${code}/side.txt"
  git -C "${code}" add -A && git -C "${code}" commit -qm side
  git -C "${code}" checkout -q feature/h1
  git -C "${code}" merge -q --no-commit --no-ff side >/dev/null 2>&1
  before="$(hoState "${code}")"
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff 병합 중: 종료코드 6" "6" "${rc}"
  checkContains "handoff 병합 중: 사유" "[in-progress] [code]" "${out}"
  check "handoff 병합 중: 작업 폴더 그대로" "${before}" "$(hoState "${code}")"
  check "handoff 병합 중: 원격 ref 없음" "" "$(git ls-remote "${base}/remotes/code.git" 'refs/handoff/*')"
  git -C "${code}" merge --abort

  git -C "${code}" checkout -q --detach
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff 떠 있는 HEAD: 종료코드 6" "6" "${rc}"
  checkContains "handoff 떠 있는 HEAD: 사유" "[detached] [code]" "${out}"
  git -C "${code}" checkout -q feature/h1

  # .bares 밖 repo 의 worktree
  hoRemote "${base}/remotes/ext.git"
  git clone -q "file://${base}/remotes/ext.git" "${base}/ext-main" 2>/dev/null
  ext="${left}/tasks/H-1/ext"
  git -C "${base}/ext-main" worktree add -q -b feature/ext "${ext}" origin/main 2>/dev/null
  echo "더러움" >"${ext}/dirty.txt"
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff .bares 밖 더러움: 종료코드 6" "6" "${rc}"
  checkContains "handoff .bares 밖 더러움: 사유" "[manual] [ext]" "${out}"
  out="$(runTs "${left}" handoff pack H-1 --main main --skip ext --dry-run 2>&1)"
  rc=$?
  check "handoff .bares 밖 --skip: 통과" "0" "${rc}"
  rm -f "${ext}/dirty.txt"
  runTs "${left}" handoff pack H-1 --main main >/dev/null 2>&1
  rc=$?
  check "handoff .bares 밖 깨끗함: 종료코드 0" "0" "${rc}"
  checkContains "handoff .bares 밖 깨끗함: manifest 목록에만" "manual_worktree: dir=ext" "$(cat "${left}/.handoff/H-1/manifest.md")"
}

# 도착 쪽 작업 폴더가 더러우면 그 디렉토리만 멈추고, 다시 실행하면 이어진다. 로컬 브랜치가 갈라져 있으면 멈춘다
testHandoffArrivalStops() {
  local base="${HO}/arr" left right far bare_far rc out

  hoInit arr
  left="${base}/left"
  echo "고침" >>"${left}/tasks/H-1/code/a.txt"
  echo "lib 고침" >>"${left}/tasks/H-1/lib/a.txt"
  hoPause "${left}"
  runTs "${left}" handoff pack H-1 --main main >/dev/null 2>&1
  hoClone arr right
  right="${base}/right"
  runTs "${right}" handoff unpack H-1 >/dev/null 2>&1
  echo "도착 쪽" >>"${right}/tasks/H-1/code/a.txt"
  hoPause "${right}"
  runTs "${right}" handoff pack H-1 --main main >/dev/null 2>&1

  # 로컬 브랜치가 갈라진 셋째 장비
  hoClone arr far
  far="${base}/far"
  runTs "${far}" add "file://${base}/remotes/code.git" >/dev/null 2>&1
  bare_far="${far}/.bares/code.git"
  git -C "${bare_far}" branch feature/h1 "$(git -C "${bare_far}" commit-tree -p origin/main -m 갈라짐 'origin/main^{tree}')"
  check "handoff 갈라진 로컬 브랜치: 시험 준비" "0" "$(git -C "${bare_far}" rev-parse -q --verify refs/heads/feature/h1 >/dev/null; echo $?)"
  out="$(runTs "${far}" handoff unpack H-1 2>&1)"
  rc=$?
  check "handoff 갈라진 로컬 브랜치: 종료코드 6" "6" "${rc}"
  checkContains "handoff 갈라진 로컬 브랜치: 사유" "stopped: code — 이 장비의 로컬 브랜치 feature/h1 가" "${out}"

  # 떠났던 쪽 lib 작업 폴더가 더러움 — code 는 끝나고 lib 만 멈춘다
  echo "남은 것" >"${left}/tasks/H-1/lib/dirt.txt"
  out="$(runTs "${left}" handoff unpack H-1 2>&1)"
  rc=$?
  check "handoff 도착 쪽 더러움: 종료코드 6" "6" "${rc}"
  checkContains "handoff 도착 쪽 더러움: lib 만 멈춤" "stopped: lib" "${out}"
  checkLacks "handoff 도착 쪽 더러움: code 는 멈추지 않음" "stopped: code" "${out}"
  check "handoff 도착 쪽 더러움: 기록은 아직" "있음" "$([[ -e "${left}/.handoff/H-1/manifest.md" ]] && echo 있음 || echo 없음)"
  rm -f "${left}/tasks/H-1/lib/dirt.txt"
  out="$(runTs "${left}" handoff unpack H-1 2>&1)"
  rc=$?
  check "handoff 도착 쪽 다시: 종료코드 0" "0" "${rc}"
  checkContains "handoff 도착 쪽 다시: 끝난 것은 넘어감" "[code] 이미 풀린 상태" "${out}"
  checkContains "handoff 도착 쪽 다시: 변경이 옴" "도착 쪽" "$(cat "${left}/tasks/H-1/code/a.txt")"
}

# 비밀 값 꼴 — 임시 커밋 · pause 는 멈추고, 기록 md 는 그 파일만 뺀다. 값은 출력하지 않는다
testHandoffSecrets() {
  local base="${HO}/sec" left code key token rc out gitleaks_dir

  hoInit sec
  left="${base}/left"
  code="${left}/tasks/H-1/code"
  # 저장소 안에 비밀 값 꼴이 그대로 남지 않게 조각을 이어 만든다
  key="AK""IA""QZ7RT4WN7KS1PD6H"
  token="gh""p_""Zq8Lm2Xv9Rt4Wn7Ks1Pd6Hy3Bc5Fg0Ju8Ea2"
  hoPause "${left}"

  printf 'region=x\naws_key = %s\n' "${key}" >"${code}/cfg.txt"
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff 비밀 값 (임시 커밋): 종료코드 6" "6" "${rc}"
  checkContains "handoff 비밀 값 (임시 커밋): 파일 · 줄" "[code] cfg.txt:2" "${out}"
  checkLacks "handoff 비밀 값 (임시 커밋): 값은 출력하지 않음" "${key}" "${out}"
  runTs "${left}" commit H-1 -m "정기 커밋" >/dev/null 2>&1
  check "handoff 멈춘 뒤 commit: .handoff 를 올리지 않음" "" "$(git -C "${left}" ls-files .handoff)"

  gitleaks_dir="$(dirname "$(command -v gitleaks 2>/dev/null || echo /없음/gitleaks)")"
  if [[ -x "${gitleaks_dir}/gitleaks" ]]; then
    printf 'region=x\ngithub_token = %s\n' "${token}" >"${code}/cfg.txt"
    out="$(TEST_PATH="${FAKE_BIN}:${JQ_DIR}:${gitleaks_dir}:/usr/bin:/bin" runTs "${left}" handoff pack H-1 --main main 2>&1)"
    rc=$?
    check "handoff 비밀 값 (gitleaks): 종료코드 6" "6" "${rc}"
    checkContains "handoff 비밀 값 (gitleaks): 파일 · 줄" "[code] cfg.txt:2" "${out}"
    checkLacks "handoff 비밀 값 (gitleaks): 값은 출력하지 않음" "${token}" "${out}"
  fi
  rm -f "${code}/cfg.txt"

  hoPause "${left}" "# main — 토큰: ${token}"
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff 비밀 값 (pause): 종료코드 6" "6" "${rc}"
  checkContains "handoff 비밀 값 (pause): 파일 · 줄" ".handoff/H-1/pause/main.md:1" "${out}"
  checkLacks "handoff 비밀 값 (pause): 값은 출력하지 않음" "${token}" "${out}"
  hoPause "${left}"

  printf '# 메모\npassword: hunter2hunter2\n' >"${code}/.prompts/creds.md"
  echo "# 깨끗한 메모" >"${code}/.prompts/clean.md"
  out="$(runTs "${left}" handoff pack H-1 --main main 2>&1)"
  rc=$?
  check "handoff 비밀 값 (기록 md): 종료코드 0" "0" "${rc}"
  checkLacks "handoff 비밀 값 (기록 md): 값은 출력하지 않음" "hunter2hunter2" "${out}"
  checkContains "handoff 비밀 값 (기록 md): manifest 에 적힘" "not_carried: secret code/creds.md" "$(cat "${left}/.handoff/H-1/manifest.md")"
  check "handoff 비밀 값 (기록 md): 그 파일만 빠짐" "code/clean.md" "$(cd "${left}/.handoff/H-1/prompts" && find code -type f)"
}

# 기존 명령 손보기 — usage, archive 에 첨부만 남은 태스크의 new, 받지 않은 pack 이 있을 때 hold 알림
testHandoffCommands() {
  local ws="${HO}/cmd" out rc

  out="$(runTs "${SANDBOX}" handoff pack --help 2>&1)"
  checkContains "handoff usage: pack" "handoff pack <TASK-ID> --main" "${out}"
  checkContains "handoff usage: unpack" "handoff unpack <TASK-ID>" "${out}"
  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  mkdir -p "${ws}/archive/Z-1/attachments"
  out="$(runTs "${ws}" new Z-1 2>&1)"
  rc=$?
  check "new: archive 에 첨부만 남았으면 막지 않음" "0" "${rc}"
  checkLacks "new: archive 알림 없음" "archive 에 있는 태스크" "${out}"
  runTs "${ws}" new Q-1 >/dev/null 2>&1
  mkdir -p "${ws}/.handoff/Q-1/pause"
  out="$(runTs "${ws}" hold Q-1 --reason 시험 2>&1)"
  checkContains "hold: 받지 않은 pack 알림" "handoff unpack Q-1" "${out}"

  # root 는 경로만 묻는다 — clone 직후 (repos.txt 만 있는) 워크스페이스에 폴더를 만들지 않는다. 다른 명령은 그대로 만든다
  mkdir -p "${HO}/fresh"
  : >"${HO}/fresh/repos.txt"
  out="$(runTs "${HO}/fresh" root 2>/dev/null)"
  check "root: 루트 경로를 냄" "${HO}/fresh" "${out}"
  check "root: 아무것도 만들지 않음" "repos.txt" "$(ls -A "${HO}/fresh")"
  runTs "${HO}/fresh" list >/dev/null 2>&1
  check "list: .bares/ · tasks/ 는 그대로 만듦" "있음" "$([[ -d "${HO}/fresh/.bares" && -d "${HO}/fresh/tasks" ]] && echo 있음 || echo 없음)"
}

# done 기본 브랜치 정리 — 기본으로 로컬과 병합된 원격 브랜치를 지우고, 병합 확인이 안 된 브랜치는 로컬·원격 모두 남긴다
testDoneBranch() {
  local base="${SANDBOX}/done-branch"
  local remotes="${base}/remotes" ws="${base}/ws" clone="${base}/merge"
  local wt out rc

  mkdir -p "${remotes}"
  hoRemote "${remotes}/code.git"
  git init -q "${ws}"
  runTs "${ws}" init >/dev/null 2>&1
  git -C "${ws}" add -A && git -C "${ws}" commit -qm init
  runTs "${ws}" add "file://${remotes}/code.git" >/dev/null 2>&1
  git clone -q "file://${remotes}/code.git" "${clone}"

  # mergeToMain <branch> — 원격 feature 브랜치를 원격 main 에 병합
  mergeToMain() {
    git -C "${clone}" fetch -q origin
    git -C "${clone}" checkout -q main
    git -C "${clone}" reset -q --hard origin/main
    git -C "${clone}" merge -q --no-ff -m "merge $1" "origin/$1"
    git -C "${clone}" push -q origin main
  }

  # 기본 — 병합된 원격 브랜치는 로컬 · 원격 모두 삭제
  runTs "${ws}" new T-1 code=feature/t1 >/dev/null 2>&1
  wt="${ws}/tasks/T-1/code"
  echo "t1" >"${wt}/work.txt"
  git -C "${wt}" add -A && git -C "${wt}" commit -qm "t1"
  git -C "${wt}" push -q origin feature/t1
  mergeToMain feature/t1
  out="$(runTs "${ws}" done T-1 2>&1)"
  rc=$?
  check "done 기본 병합: 종료코드 0" "0" "${rc}"
  check "done 기본 병합: 로컬 브랜치 삭제" "" "$(git -C "${ws}/.bares/code.git" branch --list feature/t1)"
  check "done 기본 병합: 원격 브랜치 삭제" "" "$(git -C "${remotes}/code.git" branch --list feature/t1)"
  checkContains "done 기본 병합: 원격 삭제 안내" "원격 브랜치 삭제: origin/feature/t1" "${out}"

  # 기본 — 병합 안 된 원격 브랜치는 로컬 · 원격 모두 유지하고 안내
  runTs "${ws}" new T-2 code=feature/t2 >/dev/null 2>&1
  wt="${ws}/tasks/T-2/code"
  echo "t2" >"${wt}/work.txt"
  git -C "${wt}" add -A && git -C "${wt}" commit -qm "t2"
  git -C "${wt}" push -q origin feature/t2
  out="$(runTs "${ws}" done T-2 2>&1)"
  rc=$?
  check "done 기본 병합 안 됨: 종료코드 0" "0" "${rc}"
  check "done 기본 병합 안 됨: 로컬 브랜치 유지" "있음" "$([[ -n "$(git -C "${ws}/.bares/code.git" branch --list feature/t2)" ]] && echo 있음 || echo 없음)"
  check "done 기본 병합 안 됨: 원격 브랜치 유지" "있음" "$([[ -n "$(git -C "${remotes}/code.git" branch --list feature/t2)" ]] && echo 있음 || echo 없음)"
  checkContains "done 기본 병합 안 됨: 안내" "병합 확인 안 됨" "${out}"

  # --keep-branch — 브랜치를 남긴다
  runTs "${ws}" new T-3 code=feature/t3 >/dev/null 2>&1
  wt="${ws}/tasks/T-3/code"
  echo "t3" >"${wt}/work.txt"
  git -C "${wt}" add -A && git -C "${wt}" commit -qm "t3"
  git -C "${wt}" push -q origin feature/t3
  mergeToMain feature/t3
  out="$(runTs "${ws}" done T-3 --keep-branch 2>&1)"
  rc=$?
  check "done --keep-branch: 종료코드 0" "0" "${rc}"
  check "done --keep-branch: 로컬 브랜치 유지" "있음" "$([[ -n "$(git -C "${ws}/.bares/code.git" branch --list feature/t3)" ]] && echo 있음 || echo 없음)"
  check "done --keep-branch: 원격 브랜치 유지" "있음" "$([[ -n "$(git -C "${remotes}/code.git" branch --list feature/t3)" ]] && echo 있음 || echo 없음)"
  checkLacks "done --keep-branch: 삭제 안내 없음" "브랜치 삭제" "${out}"

  # abandon --delete-branch — 로컬만 지우고 원격은 유지 (기존 동작)
  runTs "${ws}" new T-4 code=feature/t4 >/dev/null 2>&1
  wt="${ws}/tasks/T-4/code"
  echo "t4" >"${wt}/work.txt"
  git -C "${wt}" add -A && git -C "${wt}" commit -qm "t4"
  git -C "${wt}" push -q origin feature/t4
  out="$(runTs "${ws}" abandon T-4 --delete-branch 2>&1)"
  rc=$?
  check "abandon --delete-branch: 종료코드 0" "0" "${rc}"
  check "abandon --delete-branch: 로컬 브랜치 삭제" "" "$(git -C "${ws}/.bares/code.git" branch --list feature/t4)"
  check "abandon --delete-branch: 원격 브랜치 유지" "있음" "$([[ -n "$(git -C "${remotes}/code.git" branch --list feature/t4)" ]] && echo 있음 || echo 없음)"
}

setUp
testNoDeclaration
testPlugins
testPaths

# task-intake 모델 — 기본 opus. fable 을 주면 Fable 쉼 스위치 파일이 앞으로의 시각일 때 opus, 없거나 · 지난 시각이거나 · 깨졌으면 fable
testIntakeModel() {
  local script="${PLUGIN_ROOT}/skills/task-intake/scripts/session-model.sh"
  local pause="${SANDBOX}/state/fable-paused-until" out err

  mkdir -p "${SANDBOX}/state"
  runModel() { env -u XDG_STATE_HOME HOME="${FAKE_HOME}" CLAUDE_FABLE_PAUSE_FILE="${pause}" /bin/bash "${script}" "$@" 2>"${SANDBOX}/model.err"; }
  rm -f "${pause}"
  check "intake 모델: 인자 없으면 opus" "opus" "$(runModel)"
  check "intake 모델: fable 주고 스위치 없으면 fable" "fable" "$(runModel fable)"
  printf '%s\nmanual\n' "$(( $(date +%s) + 600 ))" >"${pause}"
  out="$(runModel fable)"
  err="$(cat "${SANDBOX}/model.err")"
  check "intake 모델: Fable 쉼이면 opus" "opus" "${out}"
  checkContains "intake 모델: Fable 쉼 알림" "Fable 쉼" "${err}"
  out="$(runModel)"
  err="$(cat "${SANDBOX}/model.err")"
  check "intake 모델: 인자 없으면 Fable 쉼이어도 opus · 알림 없음" "opus|" "${out}|${err}"
  printf '%s' "$(( $(date +%s) - 5 ))" >"${pause}"
  check "intake 모델: 지난 시각이면 fable" "fable" "$(runModel fable)"
  echo "garbage" >"${pause}"
  check "intake 모델: 깨진 파일이면 fable" "fable" "$(runModel fable)"
  rm -f "${pause}"
}

# task-intake 권한 플래그 — 인테이크 세션 (가짜 부모 claude) 의 실행 인자에서 권한 플래그만 골라 낸다.
# 가짜 부모는 이름이 claude 인 bash 심링크를 인자와 함께 띄우고 --pid 로 넘긴다 (sessions 시험의 startParent 꼴)
testIntakePermission() {
  local script="${PLUGIN_ROOT}/skills/task-intake/scripts/session-permission.sh"
  local fakeClaude="${SANDBOX}/permbin/claude"
  local parentPid="" out err rc

  mkdir -p "${SANDBOX}/permbin"
  ln -sf /bin/bash "${fakeClaude}"

  # runPermission <부모 실행 인자...> — 가짜 부모를 띄워 스크립트를 돌린다. stdout 은 out, stderr 는 err, 종료 코드는 rc
  runPermission() {
    "${fakeClaude}" -c 'sleep 60; :' _ "$@" &
    parentPid=$!
    sleep 0.2
    out="$(/bin/bash "${script}" --pid "${parentPid}" 2>"${SANDBOX}/perm.err")"
    rc=$?
    err="$(cat "${SANDBOX}/perm.err")"
    kill "${parentPid}" 2>/dev/null
    wait "${parentPid}" 2>/dev/null
  }

  runPermission --dangerously-skip-permissions -- "hi"
  check "intake 권한: bypass 부모 → 그 플래그" "--dangerously-skip-permissions|0" "${out}|${rc}"
  checkContains "intake 권한: bypass 알림" "권한: bypass" "${err}"
  runPermission --permission-mode plan -- "hi"
  check "intake 권한: --permission-mode plan 그대로" "--permission-mode plan" "${out}"
  checkContains "intake 권한: plan 알림" "권한: plan" "${err}"
  runPermission --permission-mode=auto --allow-dangerously-skip-permissions
  check "intake 권한: --permission-mode= 꼴 · allow 플래그 그대로" "--permission-mode=auto --allow-dangerously-skip-permissions" "${out}"
  runPermission --permission-mode bypassPermissions
  checkContains "intake 권한: bypassPermissions 모드도 bypass 로 알림" "권한: bypass" "${err}"
  runPermission --permission-mode 'a;b'
  check "intake 권한: 영문자가 아닌 모드 값은 버림" "" "${out}"
  checkContains "intake 권한: 버린 값을 알림" "버립니다: a;b" "${err}"
  runPermission -- "x --dangerously-skip-permissions --permission-mode auto"
  check "intake 권한: 첫 지시 본문의 플래그 글자는 읽지 않음" "" "${out}"
  checkContains "intake 권한: 플래그가 없으면 settings 기본값" "권한: settings 기본값" "${err}"

  out="$(/bin/bash "${script}" --pid "${parentPid}" 2>"${SANDBOX}/perm.err")"
  rc=$?
  check "intake 권한: 죽은 PID 면 stdout 비고 종료 코드 0" "|0" "${out}|${rc}"
  checkContains "intake 권한: 죽은 PID 면 settings 기본값" "settings 기본값" "$(cat "${SANDBOX}/perm.err")"
  out="$(/bin/bash "${script}" --bad 2>/dev/null)"
  rc=$?
  check "intake 권한: 사용법 오류도 stdout 비고 종료 코드 0" "|0" "${out}|${rc}"
  check "intake 권한: 실행 권한" "yes" "$([[ -x "${script}" ]] && echo yes || echo no)"

  # 문서 회귀 — 실행 명령이 늘 bypass 로 띄우던 꼴로 돌아가지 않게
  local skill="${PLUGIN_ROOT}/skills/task-intake/SKILL.md"
  checkLacks "intake 문서: 실행 명령에 고정 bypass 플래그 없음" "--dangerously-skip-permissions" "$(cat "${skill}")"
  checkContains "intake 문서: 실행 명령이 session-permission.sh 로 권한을 정함" 'perm="$(bash session-permission.sh)"' "$(cat "${skill}")"
  checkContains "intake 문서: 첫 지시 앞에 --" '-- $(printf %q' "$(cat "${skill}")"

  # 문서 회귀 — 태스크를 열어 일을 시작하는 요청이 taskspace 의 new 로 새지 않게
  local taskspaceSkill="${PLUGIN_ROOT}/skills/taskspace/SKILL.md"
  checkContains "intake 문서: 설명문에 고객 문의" "고객 문의" "$(grep '^description:' "${skill}")"
  checkContains "intake 문서: 설명문에 task open" "task open" "$(grep '^description:' "${skill}")"
  checkContains "taskspace 문서: new 전에 task-intake 로 거름" '`task-intake` 스킬을 부른다' "$(cat "${taskspaceSkill}")"
}

# 인테이크 창 닫기 — 가짜 tmux (run-shell 기록) · 가짜 설정 폴더 · JSONL 로 안전 조건을 본다. 실제 tmux · ~/.claude 는 건드리지 않는다
testIntakeCloseWindow() {
  local script="${PLUGIN_ROOT}/skills/task-intake/scripts/close-intake-window.sh"
  local dir="${SANDBOX}/close"
  local config="${dir}/config" log="${dir}/tmux.log"
  local out rc
  local TEST_TMUX TEST_PANE TEST_SESSION TEST_PANES TEST_WINDOW TEST_KEEP

  mkdir -p "${dir}/bin" "${dir}/home" "${config}/projects/enc"

  # 가짜 tmux — display 는 창 정보를 답하고, run-shell 은 호출 문자열을 로그 파일에 기록한다
  cat >"${dir}/bin/tmux" <<'EOF'
#!/bin/bash
case "$1" in
  display)
    case "$5" in
      '#{window_panes}') printf '%s\n' "${FAKE_TMUX_PANES:-1}" ;;
      '#{window_id}') printf '%s\n' "${FAKE_TMUX_WINDOW:-@1}" ;;
      *) printf '0\n' ;;
    esac
    ;;
  run-shell) printf '%s\n' "$*" >>"${FAKE_TMUX_LOG}" ;;
  *) exit 1 ;;
esac
exit 0
EOF
  chmod +x "${dir}/bin/tmux"

  # runClose — 격리한 환경에서 스크립트를 돌린다. tmux 환경은 TEST_* 로 정한다
  runClose() {
    rm -f "${log}"
    env -u TMUX -u TMUX_PANE -u CLAUDE_CODE_SESSION_ID -u TASKSPACE_KEEP_INTAKE_WINDOW -u TMUX_PROGRAM \
      HOME="${dir}/home" CLAUDE_CONFIG_DIR="${config}" \
      PATH="${FAKE_BIN}:${JQ_DIR}:/usr/bin:/bin" \
      TMUX="${TEST_TMUX}" TMUX_PANE="${TEST_PANE}" CLAUDE_CODE_SESSION_ID="${TEST_SESSION}" \
      TMUX_PROGRAM="${dir}/bin/tmux" FAKE_TMUX_LOG="${log}" \
      FAKE_TMUX_PANES="${TEST_PANES}" FAKE_TMUX_WINDOW="${TEST_WINDOW}" \
      TASKSPACE_KEEP_INTAKE_WINDOW="${TEST_KEEP}" \
      /bin/bash "${script}" "$@" 2>"${dir}/close.err"
  }

  # writeTranscript — stdin 을 이 세션 (S-1) 의 transcript 로 쓴다
  writeTranscript() {
    mkdir -p "${config}/projects/enc"
    cat >"${config}/projects/enc/S-1.jsonl"
  }

  TEST_TMUX="/tmp/tmux-500/default"
  TEST_PANE="%1"
  TEST_SESSION="S-1"
  TEST_PANES="1"
  TEST_WINDOW="@1"
  TEST_KEEP=""

  # 신선한 세션 — 실제 요청 1개에 tool_result · isMeta · 빈 text 가 섞여도 1개로 센다
  writeTranscript <<'EOF'
{"type":"user","message":{"role":"user","content":"이 오류 처리해줘"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"확인하겠습니다"}]}}
{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}
{"type":"user","isMeta":true,"message":{"content":"메타"}}
{"type":"user","message":{"role":"user","content":[{"type":"text","text":""}]}}
EOF
  out="$(runClose)"; rc=$?
  check "intake 창: 첫 요청이면 닫기 예약" "인테이크 창은 20초 뒤 닫힙니다" "${out}"
  check "intake 창: 첫 요청이면 종료코드 0" "0" "${rc}"
  checkContains "intake 창: run-shell 에 kill-window 를 넣음" "kill-window -t '@1'" "$(cat "${log}" 2>/dev/null)"
  checkContains "intake 창: 기본 20초 지연" "sleep 20" "$(cat "${log}" 2>/dev/null)"

  # 앞선 요청 2개 — 이번이 첫 요청이 아니므로 그대로 둔다
  writeTranscript <<'EOF'
{"type":"user","message":{"role":"user","content":"첫 요청"}}
{"type":"user","message":{"role":"user","content":[{"type":"text","text":"둘째 요청"}]}}
EOF
  out="$(runClose)"; rc=$?
  checkContains "intake 창: 앞선 요청 2개면 그대로" "그대로" "${out}"
  check "intake 창: 앞선 요청 2개면 종료코드 0" "0" "${rc}"
  check "intake 창: 앞선 요청 2개면 예약 없음" "" "$(cat "${log}" 2>/dev/null)"

  # pane 2개 — 다른 작업을 함께 닫지 않는다
  TEST_PANES="2"
  writeTranscript <<'EOF'
{"type":"user","message":{"role":"user","content":"이 오류 처리해줘"}}
EOF
  out="$(runClose)"
  checkContains "intake 창: pane 이 둘이면 그대로" "그대로" "${out}"
  check "intake 창: pane 이 둘이면 예약 없음" "" "$(cat "${log}" 2>/dev/null)"
  TEST_PANES="1"

  # --keep · 환경변수 — 즉시 건너뜀
  writeTranscript <<'EOF'
{"type":"user","message":{"role":"user","content":"이 오류 처리해줘"}}
EOF
  out="$(runClose --keep)"
  checkContains "intake 창: --keep 이면 그대로" "그대로" "${out}"
  check "intake 창: --keep 이면 예약 없음" "" "$(cat "${log}" 2>/dev/null)"
  TEST_KEEP="1"
  out="$(runClose)"
  checkContains "intake 창: TASKSPACE_KEEP_INTAKE_WINDOW=1 이면 그대로" "그대로" "${out}"
  check "intake 창: 환경변수로 건너뛰면 예약 없음" "" "$(cat "${log}" 2>/dev/null)"
  TEST_KEEP=""

  # --delay 5
  out="$(runClose --delay 5)"
  check "intake 창: --delay 5 면 5초" "인테이크 창은 5초 뒤 닫힙니다" "${out}"
  checkContains "intake 창: --delay 5 를 예약에 넣음" "sleep 5" "$(cat "${log}" 2>/dev/null)"

  # tmux 밖
  TEST_TMUX=""
  TEST_PANE=""
  out="$(runClose)"
  checkContains "intake 창: tmux 밖이면 그대로" "그대로" "${out}"
  check "intake 창: tmux 밖이면 예약 없음" "" "$(cat "${log}" 2>/dev/null)"
  TEST_TMUX="/tmp/tmux-500/default"
  TEST_PANE="%1"

  # 0개 — isMeta · tool_result 만 · 빈 text 는 세지 않는다 (셌다면 2개 이상이라 건너뛰었을 것)
  writeTranscript <<'EOF'
{"type":"user","isMeta":true,"message":{"content":"메타"}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}
{"type":"user","message":{"content":[{"type":"text","text":""}]}}
EOF
  out="$(runClose)"
  checkContains "intake 창: isMeta · tool_result · 빈 text 는 세지 않음" "닫힙니다" "${out}"
  checkContains "intake 창: 그 경우에도 예약함" "kill-window" "$(cat "${log}" 2>/dev/null)"
}

# ---------------------------------------------------------------- archive 의 달 폴더 · 루트 색인 (2.35.0)

readonly MO="${SANDBOX}/month"
readonly MO_RULE='!archive/[0-9][0-9][0-9][0-9]-[0-9][0-9]/*/'
readonly MO_SECRET='password: hunter2-correct-horse'

# moInit <이름> — ${MO}/<이름>/ 에 원격 remote.git 과 그 워크스페이스 one 을 만든다 (지금 판의 .gitignore)
moInit() {
  local base="${MO}/$1"

  mkdir -p "${base}"
  git init -q --bare "${base}/remote.git"
  git init -q "${base}/one"
  runTs "${base}/one" init >/dev/null 2>&1
  moCommit "${base}/one" init
  git -C "${base}/one" remote add origin "file://${base}/remote.git"
  git -C "${base}/one" push -q -u origin HEAD 2>/dev/null
}

# moOld <루트> — 2.34.0 이 쓰던 모습으로 되돌린다 (달 폴더 줄이 없는 .gitignore · tasks/INDEX.md)
moOld() {
  grep -vF '[0-9]' "$1/.gitignore" >"$1/.gitignore.new"
  mv "$1/.gitignore.new" "$1/.gitignore"
  rm -f "$1/INDEX.md"
  moIndex "옛 색인" >"$1/tasks/INDEX.md"
}

# moIndex <본문> — taskspace 가 쓴 색인의 머리
moIndex() {
  printf '# 태스크 색인\n\n<!-- 생성 파일 — `taskspace.sh index` 가 다시 씀. 손으로 고치지 않는다 -->\n\n%s\n' "$1"
}

# moTask <태스크 폴더> <종료 일시> [상태] — 끝난 태스크 기록
moTask() {
  local status="${3:-완료}"

  mkdir -p "$1"
  printf '# %s — 제목 %s\n\n- 생성 일시: 2026-01-01 10:00\n- 상태: %s\n- %s 일시: %s\n\n## 작업 기록\n' \
    "$(basename "$1")" "$(basename "$1")" "${status}" "${status}" "$2" >"$1/notes.md"
}

moCommit() {      # moCommit <repo> <메시지> — 모두 커밋
  git -C "$1" add -A && git -C "$1" commit -qm "$2"
}

moPush() {        # moPush <repo> <메시지> — 모두 커밋하고 push
  moCommit "$1" "$2"
  git -C "$1" push -q 2>/dev/null
}

moClone() {       # moClone <이름> <폴더>
  git clone -q "file://${MO}/$1/remote.git" "${MO}/$1/$2" 2>/dev/null
}

moRepo() {        # moRepo <이름> <워크스페이스> — 코드 repo app 을 등록
  [[ -d "${MO}/$1/app.git" ]] || hoRemote "${MO}/$1/app.git"
  runTs "$2" add "file://${MO}/$1/app.git" >/dev/null 2>&1
}

moFiles() {       # moFiles <repo> — 추적 파일 목록
  git -C "$1" -c core.quotePath=false ls-files
}

moRemoteFiles() { # moRemoteFiles <이름> — 원격에 올라간 파일 목록
  git -C "${MO}/$1/remote.git" -c core.quotePath=false ls-tree -r --name-only HEAD
}

exists() {
  if [[ -e "$1" ]]; then echo 있음; else echo 없음; fi
}

# 색인의 링크가 모두 열리는지 — 안 열리는 링크를 낸다
moBrokenIndexLinks() {
  local link

  sed -n 's/^| \[[^]]*\](\([^)]*\)).*/\1/p' "$1/INDEX.md" | while IFS= read -r link; do
    [[ -f "$1/${link}" ]] || echo "${link}"
  done
}

# done · hold · abandon → commit → resume 왕복. 추적하던 파일 (하위 폴더 · 한글 이름 포함) 이 옮기기 앞뒤로 같다
testMonthMove() {
  local ws="${MO}/move/one" mode before after out

  moInit move

  for mode in "done" hold abandon; do
    runTs "${ws}" new "V-${mode}" >/dev/null 2>&1
    mkdir -p "${ws}/tasks/V-${mode}/kept" "${ws}/tasks/V-${mode}/_docs" "${ws}/tasks/V-${mode}/scratch"
    echo "추적" >"${ws}/tasks/V-${mode}/kept/그림 파일.txt"
    ln -s "그림 파일.txt" "${ws}/tasks/V-${mode}/kept/링크"
    echo "문서" >"${ws}/tasks/V-${mode}/_docs/plan.md"
    echo "버릴 것" >"${ws}/tasks/V-${mode}/scratch/x"
    git -C "${ws}" add -f "tasks/V-${mode}/kept"
    runTs "${ws}" commit "V-${mode}" -m "시작" >/dev/null 2>&1
    before="$(moFiles "${ws}" | sed -n "s|^tasks/V-${mode}/||p")"

    if [[ "${mode}" == "done" ]]; then
      out="$(runTs "${ws}" done V-done 2>&1)"
    else
      out="$(runTs "${ws}" "${mode}" "V-${mode}" --reason "사유" 2>&1)"
    fi
    check "${mode}: 달 폴더로 이동" "있음" "$(exists "${ws}/archive/${NOW_MONTH}/V-${mode}/notes.md")"
    runTs "${ws}" commit "V-${mode}" -m "끝" >/dev/null 2>&1
    after="$(moRemoteFiles move | sed -n "s|^archive/${NOW_MONTH}/V-${mode}/||p")"
    check "${mode} → commit: 추적 파일이 앞뒤로 같음" "${before}" "${after}"
    checkLacks "${mode} → commit: 옛 자리는 지워짐" "tasks/V-${mode}/" "$(moRemoteFiles move)"

    runTs "${ws}" resume "V-${mode}" >/dev/null 2>&1
    check "${mode} → resume: tasks/ 로 돌아옴" "있음" "$(exists "${ws}/tasks/V-${mode}/notes.md")"
    check "${mode} → resume: 빈 달 폴더를 남기지 않음" "없음" "$(exists "${ws}/archive/${NOW_MONTH}")"
    runTs "${ws}" commit "V-${mode}" -m "재개" >/dev/null 2>&1
    check "${mode} → resume → commit: 추적 파일이 그대로" "${before}" "$(moRemoteFiles move | sed -n "s|^tasks/V-${mode}/||p")"
    checkLacks "${mode} → resume → commit: archive 쪽은 지워짐" "V-${mode}/notes.md" "$(moRemoteFiles move | grep '^archive/')"
  done

  # 완료 일시가 이미 적힌 레거시 태스크는 그 달로
  mkdir -p "${ws}/tasks/V-past"
  printf '# V-past — 지난 것\n\n- 생성 일시: 2026-01-01 10:00\n- 완료 일시: 2026-03-04 05:06\n' >"${ws}/tasks/V-past/notes.md"
  runTs "${ws}" done V-past >/dev/null 2>&1
  check "done: 적혀 있던 완료 일시의 달로" "있음" "$(exists "${ws}/archive/2026-03/V-past/notes.md")"
  check "기록 왕복 뒤 작업 폴더에 남은 변경은 V-past 뿐" "" "$(git -C "${ws}" status --porcelain | grep -vxF -e '?? archive/' -e ' M INDEX.md')"
}

# 옮기지 않는 경우 — 새 자리가 무시됨 · 달을 모름 · 자리가 이미 있음. worktree 를 지우기 전에 멈춘다. 연-월 꼴 ID 는 거부
testMonthRefuse() {
  local ws="${MO}/refuse/one" out rc

  moInit refuse
  hoRemote "${MO}/refuse/code.git"
  runTs "${ws}" add "file://${MO}/refuse/code.git" >/dev/null 2>&1
  runTs "${ws}" new R-1 code=feature/r1 >/dev/null 2>&1

  # 고쳐 쓴 .gitignore (worktree 줄이 taskspace 의 것이 아님) — 자동으로 채우지 않고 넣을 줄을 알린다
  printf '.bares/\n.local/\nshared/\ntasks/*/code/\narchive/*/*/\n' >"${ws}/.gitignore"
  moCommit "${ws}" "고쳐 쓴 규칙"
  out="$(runTs "${ws}" done R-1 2>&1)"
  rc=$?
  check "새 자리가 무시됨: done 이 멈춤" "1" "${rc}"
  checkContains "새 자리가 무시됨: 넣을 줄을 알림" "${MO_RULE}" "${out}"
  check "새 자리가 무시됨: worktree 를 지우지 않음" "있음" "$(exists "${ws}/tasks/R-1/code/a.txt")"
  checkLacks "새 자리가 무시됨: 상태를 쓰지 않음" "상태: 완료" "$(cat "${ws}/tasks/R-1/notes.md")"

  runTs "${MO}/refuse/one" init >/dev/null 2>&1
  git -C "${ws}" checkout -q HEAD~1 -- .gitignore 2>/dev/null
  mkdir -p "${ws}/archive/${NOW_MONTH}/R-1"
  echo "남의 것" >"${ws}/archive/${NOW_MONTH}/R-1/x.txt"
  out="$(runTs "${ws}" done R-1 2>&1)"
  checkContains "옮길 자리가 있음: 멈춤" "옮길 자리에 이미 파일이 있습니다" "${out}"
  check "옮길 자리가 있음: worktree 그대로" "있음" "$(exists "${ws}/tasks/R-1/code/a.txt")"
  rm -rf "${ws}/archive/${NOW_MONTH}/R-1"

  printf '# R-1\n\n- 완료 일시: 어제\n' >"${ws}/tasks/R-1/notes.md"
  out="$(runTs "${ws}" done R-1 2>&1)"
  checkContains "달을 모름: 멈춤" "달을 알 수 없습니다" "${out}"
  check "달을 모름: worktree 그대로" "있음" "$(exists "${ws}/tasks/R-1/code/a.txt")"

  out="$(runTs "${ws}" new 2026-12 2>&1)"
  rc=$?
  check "연-월 꼴 ID: 거부" "1" "${rc}"
  checkContains "연-월 꼴 ID: 까닭" "연-월 꼴은 쓸 수 없습니다" "${out}"
  check "연-월 꼴 ID: 만들지 않음" "없음" "$(exists "${ws}/tasks/2026-12")"
}

# commit 이 함께 올리는 것과 올리지 않는 것 — .gitignore · 비밀 값 꼴 문서 · 다른 세션이 스테이징한 변경
testMonthCommit() {
  local ws="${MO}/commit/one" out

  moInit commit
  moOld "${ws}"
  runTs "${ws}" new C-1 >/dev/null 2>&1
  runTs "${ws}" new C-2 >/dev/null 2>&1
  mkdir -p "${ws}/tasks/C-1/_docs"
  printf '%s\n' "${MO_SECRET}" >"${ws}/tasks/C-1/_docs/brief.md"
  echo "문서" >"${ws}/tasks/C-1/_docs/plan.md"
  moPush "${ws}" "옛 모습"

  echo "다른 세션" >>"${ws}/tasks/C-2/notes.md"
  git -C "${ws}" add tasks/C-2/notes.md
  runTs "${ws}" done C-1 >/dev/null 2>&1
  checkContains "done: 달 폴더 규칙을 채움" "${MO_RULE}" "$(cat "${ws}/.gitignore")"
  out="$(runTs "${ws}" commit C-1 -m "C-1 완료" 2>&1)"
  checkContains "commit: 채운 .gitignore 를 함께 올림" "${MO_RULE}" "$(git -C "${MO}/commit/remote.git" show HEAD:.gitignore)"
  checkContains "commit: 옮긴 기록" "archive/${NOW_MONTH}/C-1/_docs/plan.md" "$(moRemoteFiles commit)"
  checkContains "비밀 값 꼴: 새 자리는 올리지 않고 알림" "archive/${NOW_MONTH}/C-1/_docs/brief.md" "${out}"
  checkLacks "비밀 값 꼴: 새 자리는 원격에 없음" "archive/${NOW_MONTH}/C-1/_docs/brief.md" "$(moRemoteFiles commit)"
  checkContains "비밀 값 꼴: 추적하던 옛 문서를 원격에서 지우지 않음" "tasks/C-1/_docs/brief.md" "$(moRemoteFiles commit)"
  checkLacks "비밀 값 꼴: 값은 출력하지 않음" "hunter2" "${out}"
  checkLacks "다른 세션이 스테이징한 변경은 커밋에 없음" "C-2/notes.md" "$(git -C "${ws}" show --name-only --format= HEAD)"
  checkLacks "다른 세션이 스테이징한 내용은 원격에 없음" "다른 세션" "$(git -C "${MO}/commit/remote.git" show HEAD:tasks/C-2/notes.md)"
  checkContains "다른 세션의 스테이징은 그대로" "다른 세션" "$(git -C "${ws}" diff --cached -- tasks/C-2)"

  # 사용자가 고친 줄이 섞인 .gitignore 는 올리지 않는다
  git -C "${ws}" commit -qm "C-2" -- tasks/C-2
  moOld "${ws}"
  moPush "${ws}" "다시 옛 규칙"
  echo "my-notes/" >>"${ws}/.gitignore"
  runTs "${ws}" done C-2 >/dev/null 2>&1
  out="$(runTs "${ws}" commit C-2 -m "C-2 완료" 2>&1)"
  checkContains "섞인 .gitignore: 알림" "taskspace 가 넣지 않은 미커밋 변경이 섞여" "${out}"
  checkLacks "섞인 .gitignore: 올리지 않음" "my-notes/" "$(git -C "${MO}/commit/remote.git" show HEAD:.gitignore)"
  checkContains "섞인 .gitignore: 기록은 올림" "archive/${NOW_MONTH}/C-2/notes.md" "$(moRemoteFiles commit)"
}

# 색인 — 루트에 생기고 링크가 열리며 옛 색인은 지워진다. 사용자가 쓴 INDEX.md 는 덮지 않는다. 그룹이면 그룹 폴더에만
testIndexPlace() {
  local ws="${MO}/index/one" bundle="${MO}/bundle" out

  moInit index
  moOld "${ws}"
  runTs "${ws}" new I-1 >/dev/null 2>&1
  moTask "${ws}/archive/I-2" "2026-05-06 10:00" 보류
  moTask "${ws}/archive/2026-04/I-3" "2026-04-06 10:00"
  runTs "${ws}" index >/dev/null 2>&1
  check "색인: 옛 tasks/INDEX.md 는 지워짐" "없음" "$(exists "${ws}/tasks/INDEX.md")"
  check "색인: 링크가 모두 열림" "" "$(moBrokenIndexLinks "${ws}")"
  check "색인: 태스크 셋이 모두 있음" "3" "$(grep -c '^| \[I-' "${ws}/INDEX.md")"

  printf '# 내 목차\n\n직접 쓴 글\n' >"${ws}/INDEX.md"
  moIndex "옛 색인" >"${ws}/tasks/INDEX.md"
  out="$(runTs "${ws}" index 2>&1)"
  check "사용자가 쓴 INDEX.md: 그대로" "$(printf '# 내 목차\n\n직접 쓴 글')" "$(cat "${ws}/INDEX.md")"
  checkContains "사용자가 쓴 INDEX.md: 알림" "덮지 않았습니다" "${out}"
  check "사용자가 쓴 INDEX.md: 옛 색인도 남김" "있음" "$(exists "${ws}/tasks/INDEX.md")"
  runTs "${ws}" commit I-1 -m "I-1" >/dev/null 2>&1
  checkLacks "사용자가 쓴 INDEX.md: 커밋에 넣지 않음" "INDEX.md" "$(git -C "${ws}" show --name-only --format= HEAD | grep -x INDEX.md)"

  git init -q "${bundle}"
  runTs "${bundle}" init "${bundle}/grpA" >/dev/null 2>&1
  runTs "${bundle}" init "${bundle}/grpB" >/dev/null 2>&1
  runTs "${bundle}/grpA" new G-1 >/dev/null 2>&1
  runTs "${bundle}/grpB" new G-2 >/dev/null 2>&1
  check "그룹: 그룹마다 색인 하나" "있음 있음" "$(exists "${bundle}/grpA/INDEX.md") $(exists "${bundle}/grpB/INDEX.md")"
  check "그룹: 상위 폴더에는 색인 없음" "없음" "$(exists "${bundle}/INDEX.md")"
  moCommit "${bundle}" init
  runTs "${bundle}/grpA" done G-1 >/dev/null 2>&1
  runTs "${bundle}/grpA" commit G-1 -m "G-1" >/dev/null 2>&1
  checkContains "그룹: 달 폴더 기록이 커밋됨" "grpA/archive/${NOW_MONTH}/G-1/notes.md" "$(moFiles "${bundle}")"
  checkLacks "그룹: 옛 자리는 지워짐" "grpA/tasks/G-1/" "$(moFiles "${bundle}")"
}

# 옛 자리와 달 폴더가 섞인 워크스페이스를 명령이 모두 읽는다
testMixedLayouts() {
  local ws="${MO}/mixed/one" out rc finder="${PLUGIN_ROOT}/skills/task-intake/scripts/find-task.sh"

  moInit mixed
  runTs "${ws}" new 001 --slug one >/dev/null 2>&1
  moTask "${ws}/archive/002" "2026-05-06 10:00"
  moTask "${ws}/archive/2026-04/003" "2026-04-06 10:00" 폐기
  echo "단서-낱말" >>"${ws}/archive/2026-04/003/notes.md"
  runTs "${ws}" new next --slug four >/dev/null 2>&1
  check "next: 두 자리를 모두 셈" "있음" "$(exists "${ws}/tasks/004")"
  mkdir -p "${ws}/archive/007/attachments" "${ws}/archive/2026-04/008/attachments"
  runTs "${ws}" new next --slug nine >/dev/null 2>&1
  check "next: notes.md 없는 폴더의 번호도 다시 쓰지 않음" "있음" "$(exists "${ws}/tasks/009")"

  out="$(runTs "${ws}" new 003 2>&1)"
  rc=$?
  check "new: 달 폴더에 있는 ID 거부" "1:없음" "${rc}:$(exists "${ws}/tasks/003")"
  runTs "${ws}" new 002 >/dev/null 2>&1
  check "new: 옛 자리에 있는 ID 거부" "없음" "$(exists "${ws}/tasks/002")"
  checkContains "list: 두 자리를 셈 · notes.md 없는 폴더는 세지 않음" "보류 0 · 폐기 1 · 완료 1" "$(runTs "${ws}" list 2>/dev/null)"
  checkContains "docs: 달 폴더의 태스크" "notes.md — " "$(runTs "${ws}" docs 003 2>&1)"
  checkContains "docs: 옛 자리의 태스크" "notes.md — " "$(runTs "${ws}" docs 002 2>&1)"
  checkContains "find-task: 달 폴더의 태스크" "003" "$(bash "${finder}" --root "${ws}" "단서-낱말" 2>&1)"
  checkContains "find-task: 옛 자리의 태스크" "002" "$(bash "${finder}" --root "${ws}" "제목 002" 2>&1)"

  runTs "${ws}" commit 002 -m "002" >/dev/null 2>&1
  runTs "${ws}" commit 003 -m "003" >/dev/null 2>&1
  checkContains "commit: 옛 자리" "archive/002/notes.md" "$(moRemoteFiles mixed)"
  checkContains "commit: 달 폴더" "archive/2026-04/003/notes.md" "$(moRemoteFiles mixed)"

  runTs "${ws}" resume 002 >/dev/null 2>&1
  runTs "${ws}" resume 003 >/dev/null 2>&1
  check "resume: 두 자리 모두" "있음 있음" "$(exists "${ws}/tasks/002/notes.md") $(exists "${ws}/tasks/003/notes.md")"

  # 같은 ID 가 두 자리면 고르지 않고 멈춘다
  moTask "${ws}/archive/010" "2026-05-06 10:00"
  moTask "${ws}/archive/2026-05/010" "2026-05-06 10:00"
  out="$(runTs "${ws}" resume 010 2>&1)"
  rc=$?
  check "두 자리: resume 멈춤" "1" "${rc}"
  checkContains "두 자리: 자리를 모두 알림" "archive/010 archive/2026-05/010" "${out}"
  out="$(runTs "${ws}" upgrade 2>&1)"
  checkContains "두 자리: upgrade 는 건너뛰고 알림" "같은 ID 가 여러 자리에 있음" "${out}"
  check "두 자리: 둘 다 그대로" "있음 있음" "$(exists "${ws}/archive/010/notes.md") $(exists "${ws}/archive/2026-05/010/notes.md")"
}

# 원격에 올리지 않게 숨긴 태스크 — done · resume · upgrade 뒤에도 원격에 오르지 않는다
testHiddenTask() {
  local ws="${MO}/hidden/one" id

  moInit hidden
  moOld "${ws}"
  printf 'tasks/H-1/\ntasks/H-2/\narchive/H-2/\narchive/H-3/\narchive/*/H-4/\n' >>"${ws}/.gitignore"
  moPush "${ws}" "숨김"

  for id in H-1 H-2; do
    runTs "${ws}" new "${id}" >/dev/null 2>&1
    echo "숨길 글" >"${ws}/tasks/${id}/plan.md"
    runTs "${ws}" commit "${id}" -m "${id}" >/dev/null 2>&1
    runTs "${ws}" done "${id}" >/dev/null 2>&1
    check "숨긴 ${id}: 달 폴더로 옮김" "있음" "$(exists "${ws}/archive/${NOW_MONTH}/${id}/notes.md")"
    runTs "${ws}" commit "${id}" -m "${id} 완료" >/dev/null 2>&1
    checkLacks "숨긴 ${id}: done 뒤 원격에 없음" "${id}/" "$(moRemoteFiles hidden)"
    runTs "${ws}" resume "${id}" >/dev/null 2>&1
    runTs "${ws}" commit "${id}" -m "${id} 재개" >/dev/null 2>&1
    checkLacks "숨긴 ${id}: resume 뒤 원격에 없음" "${id}/" "$(moRemoteFiles hidden)"
  done

  # H-3 은 옛 자리만, H-4 는 달 폴더 줄로 숨긴 것
  moOld "${ws}"
  moPush "${ws}" "다시 옛 규칙"
  moTask "${ws}/archive/H-3" "2026-05-06 10:00"
  moTask "${ws}/archive/2026-05/H-4" "2026-05-06 10:00"
  moTask "${ws}/archive/H-5" "2026-05-06 10:00"
  git -C "${ws}" add archive/H-5 && git -C "${ws}" commit -qm "H-5"
  runTs "${ws}" upgrade >/dev/null 2>&1
  check "숨긴 H-3: upgrade 가 옮김" "있음" "$(exists "${ws}/archive/2026-05/H-3/notes.md")"
  checkLacks "숨긴 H-3: upgrade 뒤 원격에 없음" "H-3/" "$(moRemoteFiles hidden)"
  checkContains "숨기지 않은 H-5: 원격에 있음" "archive/2026-05/H-5/notes.md" "$(moRemoteFiles hidden)"
  check "숨긴 H-4: 규칙을 채운 뒤에도 무시" "무시" "$(ignoredBy "${ws}" archive/2026-05/H-4/notes.md)"
  git -C "${ws}" add -A
  checkLacks "숨긴 태스크: git add -A 에도 잡히지 않음" "H-3/" "$(moFiles "${ws}")"
}

# 태스크 밖 상대 링크 — 옮기면 새 자리 기준으로 고치고, 이미 깨진 링크 · 코드 · 태스크 안 링크는 그대로
testMoveLinks() {
  local ws="${MO}/links/one" notes out

  moInit links
  moOld "${ws}"
  echo "공용" >"${ws}/README.md"
  moTask "${ws}/archive/K-1" "2026-05-06 10:00"
  moTask "${ws}/archive/K-2" "2026-06-06 10:00"
  moTask "${ws}/tasks/K-3" "2026-06-06 10:00"
  sed '/일시: 2026-06/d; /상태/d' "${ws}/tasks/K-3/notes.md" >"${ws}/tasks/K-3/n" && mv "${ws}/tasks/K-3/n" "${ws}/tasks/K-3/notes.md"
  mkdir -p "${ws}/archive/K-1/_docs"
  cat >>"${ws}/archive/K-1/notes.md" <<'LINKS'
[형제](../K-2/notes.md#절)
[루트](../../README.md)
[진행](../../tasks/K-3/notes.md)
[색인](../../tasks/INDEX.md)
[깨짐](../없음/notes.md)
[안](_docs/plan.md)
`[코드](../K-2/notes.md)`
```
[블록](../K-2/notes.md)
```
LINKS
  echo '[위](../notes.md) [형제](../../K-2/notes.md)' >"${ws}/archive/K-1/_docs/plan.md"
  echo '[끝난 것](../../archive/K-1/notes.md)' >>"${ws}/tasks/K-3/notes.md"
  mkdir -p "${ws}/docs/sub"
  echo '[안내](../../archive/K-2/notes.md)' >"${ws}/docs/sub/guide.md"
  moPush "${ws}" "링크"

  out="$(runTs "${ws}" upgrade 2>&1)"
  notes="$(cat "${ws}/archive/2026-05/K-1/notes.md")"
  checkContains "링크: 함께 옮겨진 형제 태스크" "[형제](../../2026-06/K-2/notes.md#절)" "${notes}"
  checkContains "링크: 루트 문서" "[루트](../../../README.md)" "${notes}"
  checkContains "링크: 진행 중 태스크" "[진행](../../../tasks/K-3/notes.md)" "${notes}"
  checkContains "링크: 옮겨진 색인" "[색인](../../../INDEX.md)" "${notes}"
  checkContains "링크: 이미 깨진 링크는 그대로" "[깨짐](../없음/notes.md)" "${notes}"
  checkContains "링크: 태스크 안은 그대로" "[안](_docs/plan.md)" "${notes}"
  checkContains "링크: 백틱 안은 그대로" '`[코드](../K-2/notes.md)`' "${notes}"
  checkContains "링크: 코드 블록 안은 그대로" "[블록](../K-2/notes.md)" "${notes}"
  check "링크: _docs 의 md" "[위](../notes.md) [형제](../../../2026-06/K-2/notes.md)" "$(cat "${ws}/archive/2026-05/K-1/_docs/plan.md")"
  checkContains "옮기지 않은 문서의 끊긴 링크: 알림" "../../archive/2026-05/K-1/notes.md" "${out}"
  checkContains "옮기지 않은 문서의 끊긴 링크: 다른 폴더 (docs/) 의 문서도 알림" "docs/sub/guide.md:1" "${out}"
  checkContains "옮기지 않은 문서의 끊긴 링크: 고치지 않음" "(../../archive/K-1/notes.md)" "$(cat "${ws}/tasks/K-3/notes.md")"
  check "링크: 고친 것까지 커밋됨" "" "$(git -C "${ws}" status --porcelain)"
  runTs "${ws}" upgrade >/dev/null 2>&1
  check "링크: 다시 돌려도 같음" "${notes}" "$(cat "${ws}/archive/2026-05/K-1/notes.md")"

  # 진행 중이던 형제가 나중에 끝나도 다음 upgrade 가 잇는다
  runTs "${ws}" done K-3 >/dev/null 2>&1
  checkContains "done: 나가는 링크를 맞춤 (이미 끊긴 것은 upgrade 가)" "K-1/notes.md" "$(cat "${ws}/archive/${NOW_MONTH}/K-3/notes.md")"
  runTs "${ws}" commit K-3 -m "K-3" >/dev/null 2>&1
  runTs "${ws}" upgrade >/dev/null 2>&1
  checkContains "upgrade: 나중에 옮겨진 대상을 가리키는 링크" "[진행](../../${NOW_MONTH}/K-3/notes.md)" "$(cat "${ws}/archive/2026-05/K-1/notes.md")"
  checkContains "upgrade: 옛 자리를 가리키던 링크" "[끝난 것](../../2026-05/K-1/notes.md)" "$(cat "${ws}/archive/${NOW_MONTH}/K-3/notes.md")"
}

# 쌓인 태스크 이전 — 추적 파일이 하나도 빠지지 않고, 다른 태스크의 미커밋 변경은 섞이지 않으며, 두 번째는 아무것도 바꾸지 않는다
testUpgradeLayout() {
  local ws="${MO}/upgrade/one" out before head

  moInit upgrade
  moOld "${ws}"
  moTask "${ws}/archive/U-1" "2026-05-06 10:00"
  moTask "${ws}/archive/U-2" "2026-06-06 10:00" 보류
  moTask "${ws}/archive/U-3" "2026-06-07 10:00" 폐기
  moTask "${ws}/archive/U-4" "" 완료
  mkdir -p "${ws}/archive/U-1/sub" "${ws}/archive/U-1/_docs" "${ws}/archive/U-1/attachments"
  echo "추적" >"${ws}/archive/U-1/sub/옛 파일.txt"
  echo "문서" >"${ws}/archive/U-1/_docs/a.md"
  echo "올리지 않을 것" >"${ws}/archive/U-1/attachments/raw.txt"
  git -C "${ws}" add -f archive/U-1/sub
  runTs "${ws}" new U-5 >/dev/null 2>&1
  mkdir -p "${ws}/tasks/U-6"
  printf '# U-6\n\n- 완료 일시: 2026-02-03 10:00\n' >"${ws}/tasks/U-6/notes.md"
  printf '\n<!-- 내 메모 -->\n' >>"${ws}/tasks/CLAUDE.md"
  moPush "${ws}" "옛 구조"
  before="$(moRemoteFiles upgrade | grep -c 'U-')"
  echo "쓰는 중" >>"${ws}/tasks/U-5/notes.md"

  out="$(runTs "${ws}" upgrade 2>&1)"
  check "upgrade: 달 폴더로" "있음 있음 있음 있음" \
    "$(exists "${ws}/archive/2026-05/U-1/notes.md") $(exists "${ws}/archive/2026-06/U-2/notes.md") $(exists "${ws}/archive/2026-06/U-3/notes.md") $(exists "${ws}/archive/2026-02/U-6/notes.md")"
  check "upgrade: 추적 파일 수가 같음" "${before}" "$(moRemoteFiles upgrade | grep -c 'U-')"
  checkContains "upgrade: 하위 폴더의 추적 파일도 이어짐" "archive/2026-05/U-1/sub/옛 파일.txt" "$(moRemoteFiles upgrade)"
  checkLacks "upgrade: 제외 파일은 올리지 않음" "raw.txt" "$(moRemoteFiles upgrade)"
  check "upgrade: 제외 파일도 함께 옮김" "있음" "$(exists "${ws}/archive/2026-05/U-1/attachments/raw.txt")"
  checkContains "upgrade: 종료 일시가 없으면 두고 알림" "[U-4] archive/U-4 를 옮길 수 없음" "${out}"
  checkContains "upgrade: 색인도 올림" "INDEX.md" "$(moRemoteFiles upgrade | grep -x INDEX.md)"
  checkLacks "upgrade: 옛 색인은 원격에서도 지워짐" "tasks/INDEX.md" "$(moRemoteFiles upgrade)"
  checkLacks "upgrade: 다른 태스크의 미커밋 변경은 커밋에 없음" "쓰는 중" "$(git -C "${MO}/upgrade/remote.git" show HEAD:tasks/U-5/notes.md)"
  check "upgrade: 남은 변경은 그 미커밋 기록뿐" " M tasks/U-5/notes.md" "$(git -C "${ws}" status --porcelain)"

  head="$(git -C "${ws}" rev-parse HEAD)"
  before="$(treeHash "${ws}/archive")"
  runTs "${ws}" upgrade >/dev/null 2>&1
  check "upgrade 두 번: 커밋 없음" "${head}" "$(git -C "${ws}" rev-parse HEAD)"
  check "upgrade 두 번: 파일 그대로" "${before}" "$(treeHash "${ws}/archive")"
  check "upgrade 뒤: check 조용" "" "$(runTs "${ws}" check 2>&1)"
}

# 옮긴 뒤 커밋 전에 멈춘 upgrade 를 다시 돌리면 이어진다. 끝내고 커밋하지 않은 태스크는 섞지 않고 알린다
testUpgradeResume() {
  local ws="${MO}/again/one" out

  moInit again
  moOld "${ws}"
  moTask "${ws}/archive/W-1" "2026-05-06 10:00"
  mkdir -p "${ws}/archive/W-1/kept"
  echo "추적" >"${ws}/archive/W-1/kept/a.txt"
  git -C "${ws}" add -f archive/W-1/kept
  moTask "${ws}/archive/W-2" "2026-06-06 10:00"
  runTs "${ws}" new W-3 >/dev/null 2>&1
  moPush "${ws}" "옛 구조"

  # 앞선 upgrade 가 W-1 만 옮기고 (지우기까지 스테이징하고) 멈춘 모습, W-3 은 끝냈지만 커밋하지 않음
  mkdir -p "${ws}/archive/2026-05"
  mv "${ws}/archive/W-1" "${ws}/archive/2026-05/W-1"
  git -C "${ws}" add -A -- archive/W-1
  runTs "${ws}" done W-3 >/dev/null 2>&1
  out="$(runTs "${ws}" upgrade 2>&1)"
  checkContains "이어서: 먼저 옮긴 태스크가 커밋됨" "archive/2026-05/W-1/notes.md" "$(moRemoteFiles again)"
  checkContains "이어서: 그 하위 폴더의 추적 파일도" "archive/2026-05/W-1/kept/a.txt" "$(moRemoteFiles again)"
  checkContains "이어서: 남은 태스크도 옮김" "archive/2026-06/W-2/notes.md" "$(moRemoteFiles again)"
  checkContains "끝내고 커밋하지 않은 태스크: 옛 기록이 원격에 그대로" "tasks/W-3/notes.md" "$(moRemoteFiles again)"
  checkLacks "끝내고 커밋하지 않은 태스크: 섞어 올리지 않음" "archive/${NOW_MONTH}/W-3" "$(moRemoteFiles again)"
  checkContains "끝내고 커밋하지 않은 태스크: commit 안내" "commit W-3" "${out}"
}

# 원격을 확인 · 합치지 못하면 아무것도 바꾸지 않는다
testUpgradeStops() {
  local base="${MO}/stops" ws="${MO}/stops/one" two="${MO}/stops/two" before out rc

  moInit stops
  moOld "${ws}"
  moTask "${ws}/archive/X-1" "2026-05-06 10:00"
  runTs "${ws}" new X-2 >/dev/null 2>&1
  moOld "${ws}"
  moPush "${ws}" "옛 구조"
  moClone stops two

  mv "${base}/remote.git" "${base}/away.git"
  before="$(treeHash "${ws}/archive")$(cat "${ws}/.gitignore")$(git -C "${ws}" rev-parse HEAD)"
  out="$(runTs "${ws}" upgrade 2>&1)"
  rc=$?
  check "오프라인: 종료코드 1" "1" "${rc}"
  checkContains "오프라인: 까닭" "[offline]" "${out}"
  check "오프라인: 아무것도 바꾸지 않음" "${before}" "$(treeHash "${ws}/archive")$(cat "${ws}/.gitignore")$(git -C "${ws}" rev-parse HEAD)"
  mv "${base}/away.git" "${base}/remote.git"

  # 두 장비가 같은 기록을 다르게 고쳐 커밋 — 자동으로 합칠 수 없다
  echo "둘째" >>"${two}/tasks/X-2/notes.md"
  moPush "${two}" "둘째"
  echo "첫째" >>"${ws}/tasks/X-2/notes.md"
  moCommit "${ws}" "첫째"
  before="$(treeHash "${ws}/archive")$(git -C "${ws}" rev-parse HEAD)"
  out="$(runTs "${ws}" upgrade 2>&1)"
  checkContains "다른 파일 충돌: 까닭" "[conflict]" "${out}"
  check "다른 파일 충돌: 옮기지 않음" "${before}" "$(treeHash "${ws}/archive")$(git -C "${ws}" rev-parse HEAD)"
  check "다른 파일 충돌: 진행 중인 작업을 남기지 않음" "" "$(git -C "${ws}" status --porcelain)"

  # 사용자가 하던 merge 는 건드리지 않는다
  git -C "${ws}" merge -q origin/HEAD >/dev/null 2>&1 || git -C "${ws}" merge -q '@{u}' >/dev/null 2>&1
  out="$(runTs "${ws}" upgrade 2>&1)"
  checkContains "진행 중인 merge: 까닭" "[in-progress]" "${out}"
  check "진행 중인 merge: 그대로 둠" "있음" "$(exists "${ws}/.git/MERGE_HEAD")"
  check "진행 중인 merge: 옮기지 않음" "있음" "$(exists "${ws}/archive/X-1/notes.md")"
}

# 옛 자리에서만 듣는 무시 규칙으로 가린 파일이 옮긴 뒤 원격에 오르지 않는다
testExposedFile() {
  local ws="${MO}/exposed/one" out

  moInit exposed
  moTask "${ws}/archive/E-1" "2026-05-06 10:00"
  echo "archive/*/raw.csv" >>"${ws}/.gitignore"
  moPush "${ws}" "파일 하나만 가림"
  echo "올리지 않을 것" >"${ws}/archive/E-1/raw.csv"
  out="$(runTs "${ws}" upgrade 2>&1)"
  checkContains "새 자리에서 드러날 파일: 알림" "archive/E-1/raw.csv" "${out}"
  check "새 자리에서 드러날 파일: 옮기지 않음" "있음" "$(exists "${ws}/archive/E-1/raw.csv")"
  checkLacks "새 자리에서 드러날 파일: 원격에 없음" "raw.csv" "$(moRemoteFiles exposed)"
  echo 'archive/[0-9]*/*/raw.csv' >>"${ws}/.gitignore"
  runTs "${ws}" upgrade >/dev/null 2>&1
  check "규칙을 넣은 뒤: 옮김" "있음" "$(exists "${ws}/archive/2026-05/E-1/raw.csv")"
  checkLacks "규칙을 넣은 뒤: 원격에 없음" "raw.csv" "$(moRemoteFiles exposed)"
}

# 원격이 더한 자리에 이 장비의 커밋하지 않은 기록이 있으면 합치지 않는다 (무시되는 파일은 git 이 묻지 않고 덮는다)
testMergeKeepsRecords() {
  local base="${MO}/keep" one="${MO}/keep/one" two="${MO}/keep/two" out rc

  moInit keep
  moOld "${one}"
  runTs "${one}" new X-1 >/dev/null 2>&1
  moOld "${one}"
  moTask "${one}/archive/T-1" "2026-05-06 10:00"
  moPush "${one}" "옛 구조"
  moClone keep two
  mkdir -p "${two}/.bares"

  # 첫 장비가 먼저 옮겨 올린 태스크를 둘째 장비도 옮기고, 커밋하지 않은 기록이 있다
  runTs "${one}" done X-1 >/dev/null 2>&1
  runTs "${one}" commit X-1 >/dev/null 2>&1
  runTs "${one}" upgrade >/dev/null 2>&1
  echo "둘째만의 기록" >>"${two}/tasks/X-1/notes.md"
  runTs "${two}" done X-1 >/dev/null 2>&1
  echo "둘째만의 옛 기록" >>"${two}/archive/T-1/notes.md"
  mkdir -p "${two}/archive/2026-05"
  mv "${two}/archive/T-1" "${two}/archive/2026-05/T-1"

  out="$(runTs "${two}" upgrade 2>&1)" && rc=0 || rc=$?
  check "덮을 기록: upgrade 가 멈춤" "1" "${rc}"
  checkContains "덮을 기록: 까닭과 경로" "archive/${NOW_MONTH}/X-1/notes.md" "$(grep -A4 '\[conflict\]' <<<"${out}")"
  checkContains "덮을 기록: 할 일" "밖으로 옮겨 두고" "${out}"
  checkContains "덮을 기록: done 한 기록 그대로" "둘째만의 기록" "$(cat "${two}/archive/${NOW_MONTH}/X-1/notes.md")"
  checkContains "덮을 기록: 옮긴 기록 그대로" "둘째만의 옛 기록" "$(cat "${two}/archive/2026-05/T-1/notes.md")"

  out="$(runTs "${two}" commit T-1 2>&1)" && rc=0 || rc=$?
  check "덮을 기록: commit 의 합치기도 멈춤" "1" "${rc}"
  checkContains "덮을 기록: commit 뒤에도 그대로" "둘째만의 기록" "$(cat "${two}/archive/${NOW_MONTH}/X-1/notes.md")"
  checkContains "덮을 기록: 커밋한 것도 그대로" "둘째만의 옛 기록" "$(git -C "${two}" show HEAD:archive/2026-05/T-1/notes.md)"

  # 안내대로 옮겨 두면 이어진다
  moClone keep three
  mkdir -p "${base}/three/.bares" "${base}/aside"
  git -C "${base}/three" reset -q --hard HEAD~2
  echo "셋째만의 기록" >>"${base}/three/tasks/X-1/notes.md"
  runTs "${base}/three" done X-1 >/dev/null 2>&1
  runTs "${base}/three" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "옮겨 두기 전: 멈춤" "1" "${rc}"
  mv "${base}/three/archive/${NOW_MONTH}/X-1/notes.md" "${base}/aside/notes.md"
  runTs "${base}/three" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "옮겨 둔 뒤: upgrade 됨" "0" "${rc}"
  check "옮겨 둔 뒤: 원격의 기록" "있음" "$(exists "${base}/three/archive/${NOW_MONTH}/X-1/notes.md")"
  check "옮겨 둔 뒤: 옛 자리 없음" "없음" "$(exists "${base}/three/tasks/X-1/notes.md")"
}

# git rm --cached 로 추적을 끊은 파일은 옮긴 뒤에도 원격에 올리지 않는다
testUntrackedStays() {
  local ws="${MO}/untrack/one" files rc

  moInit untrack
  runTs "${ws}" new H-1 >/dev/null 2>&1
  runTs "${ws}" new H-2 >/dev/null 2>&1
  moTask "${ws}/archive/H-3" "2026-05-06 10:00"
  mkdir -p "${ws}/tasks/H-2/kept"
  echo "그대로 추적" >"${ws}/tasks/H-2/kept/a.txt"
  echo "끊을 것" >"${ws}/tasks/H-2/kept/b.txt"
  git -C "${ws}" add -f tasks/H-2/kept
  moPush "${ws}" "모두 추적"

  git -C "${ws}" rm -rq --cached tasks/H-1 tasks/H-2/kept/b.txt archive/H-3
  printf 'tasks/H-1/\narchive/H-3/\n' >>"${ws}/.gitignore"
  runTs "${ws}" done H-1 >/dev/null 2>&1
  runTs "${ws}" commit H-1 >/dev/null 2>&1
  runTs "${ws}" done H-2 >/dev/null 2>&1
  runTs "${ws}" commit H-2 >/dev/null 2>&1
  runTs "${ws}" upgrade >/dev/null 2>&1

  files="$(moRemoteFiles untrack)"
  checkLacks "추적을 끊고 숨긴 태스크: done · commit 뒤 원격에 없음" "H-1/" "${files}"
  check "추적을 끊고 숨긴 태스크: 이 장비에는 있음" "있음" "$(exists "${ws}/archive/${NOW_MONTH}/H-1/notes.md")"
  checkLacks "추적을 끊고 숨긴 태스크: upgrade 뒤 원격에 없음" "H-3/" "${files}"
  checkContains "하위 폴더의 추적 파일은 이음" "archive/${NOW_MONTH}/H-2/kept/a.txt" "${files}"
  checkLacks "그 옆의 추적을 끊은 파일은 잇지 않음" "kept/b.txt" "${files}"

  # 추적을 끊은 커밋을 올리기 전에 원격이 다른 파일로 앞섰다
  runTs "${ws}" new H-4 >/dev/null 2>&1
  moPush "${ws}" "하나 더"
  moClone untrack two
  git -C "${ws}" rm -rq --cached tasks/H-4
  echo 'tasks/H-4/' >>"${ws}/.gitignore"
  git -C "${ws}" commit -qam "추적을 끊음"
  echo "숨긴 내용" >>"${ws}/tasks/H-4/notes.md"
  echo "안내" >"${MO}/untrack/two/README.md"
  moPush "${MO}/untrack/two" "다른 파일"
  runTs "${ws}" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "추적 끊기를 커밋한 뒤 원격이 앞섬: upgrade 됨" "0" "${rc}"
  checkContains "추적 끊기를 커밋한 뒤 원격이 앞섬: 이 장비의 파일 그대로" "숨긴 내용" "$(cat "${ws}/tasks/H-4/notes.md")"
  checkLacks "추적 끊기를 커밋한 뒤 원격이 앞섬: 원격에 없음" "H-4/" "$(moRemoteFiles untrack)"
}

# 파일 하나만 가린 규칙이 새 자리에 닿지 않으면 옮기지 않는다 — done · upgrade · resume
testExposedMoves() {
  local ws="${MO}/bare/one" out rc

  moInit bare
  moRepo bare "${ws}"
  printf 'tasks/*/raw.csv\narchive/*/raw.csv\n' >>"${ws}/.gitignore"
  runTs "${ws}" new E-1 app >/dev/null 2>&1
  moTask "${ws}/tasks/E-2" "2026-05-06 10:00"
  moPush "${ws}" "파일 하나만 가림"
  echo "올리지 않을 것" >"${ws}/tasks/E-1/raw.csv"
  echo "올리지 않을 것" >"${ws}/tasks/E-2/raw.csv"

  out="$(runTs "${ws}" done E-1 2>&1)" && rc=0 || rc=$?
  check "done: 드러날 파일이 있으면 거절" "1" "${rc}"
  checkContains "done: 파일과 할 일" "raw.csv" "${out}"
  check "done: 태스크 그대로" "있음" "$(exists "${ws}/tasks/E-1/notes.md")"
  check "done: worktree 도 그대로" "있음" "$(exists "${ws}/tasks/E-1/app/.git")"
  runTs "${ws}" commit E-1 >/dev/null 2>&1
  runTs "${ws}" upgrade >/dev/null 2>&1 || true
  check "upgrade: 옮기지 않음" "있음" "$(exists "${ws}/tasks/E-2/raw.csv")"
  checkLacks "거절 뒤: 원격에 없음" "raw.csv" "$(moRemoteFiles bare)"

  echo 'archive/**/raw.csv' >>"${ws}/.gitignore"
  runTs "${ws}" done E-1 >/dev/null 2>&1
  runTs "${ws}" commit E-1 >/dev/null 2>&1
  runTs "${ws}" upgrade >/dev/null 2>&1
  check "규칙을 넣은 뒤: done 됨" "있음" "$(exists "${ws}/archive/${NOW_MONTH}/E-1/raw.csv")"
  check "규칙을 넣은 뒤: upgrade 가 옮김" "있음" "$(exists "${ws}/archive/2026-05/E-2/raw.csv")"
  checkLacks "규칙을 넣은 뒤: 원격에 없음" "raw.csv" "$(moRemoteFiles bare)"

  # 거꾸로 archive 쪽만 가린 파일
  echo 'archive/**/only.csv' >>"${ws}/.gitignore"
  echo "올리지 않을 것" >"${ws}/archive/2026-05/E-2/only.csv"
  runTs "${ws}" resume E-2 >/dev/null 2>&1 && rc=0 || rc=$?
  check "resume: 드러날 파일이 있으면 거절" "1" "${rc}"
  check "resume: 그대로" "있음" "$(exists "${ws}/archive/2026-05/E-2/only.csv")"
  checkContains "resume: 기록의 상태도 그대로" "상태: 완료" "$(cat "${ws}/archive/2026-05/E-2/notes.md")"
}

# 여러 태스크에 내용이 같은 파일이 있어도 편집은 그 태스크로 간다. 겹쳐 고친 것은 합치지 않고 멈춘다
testSameContentEdit() {
  local base="${MO}/twin" one="${MO}/twin/one" two="${MO}/twin/two" id before rc

  moInit twin
  moOld "${one}"
  for id in 1 2 3; do
    moTask "${one}/archive/R-${id}" "2026-0${id}-05 10:00"
    printf '공통 안내\n줄 하나\n줄 둘\n줄 셋\n' >"${one}/archive/R-${id}/CLAUDE.md"
  done
  moPush "${one}" "내용이 같은 파일"
  moClone twin two
  moClone twin three
  mkdir -p "${two}/.bares" "${base}/three/.bares"

  echo "둘째 태스크에만" >>"${two}/archive/R-2/CLAUDE.md"
  moCommit "${two}" "옛 자리에서 고침"
  runTs "${one}" upgrade >/dev/null 2>&1
  runTs "${two}" upgrade >/dev/null 2>&1
  check "같은 내용의 파일: 편집이 그 태스크에만" "archive/2026-02/R-2/CLAUDE.md" "$(cd "${two}" && grep -rl "둘째 태스크에만" archive)"
  check "같은 내용의 파일: 옛 자리 없음" "없음" "$(exists "${two}/archive/R-2")"
  check "같은 내용의 파일: 원격에도" "공통 안내 줄 하나 줄 둘 줄 셋 둘째 태스크에만" \
    "$(git -C "${base}/remote.git" show HEAD:archive/2026-02/R-2/CLAUDE.md | paste -sd ' ' -)"

  echo "셋째 장비가 겹쳐 고침" >>"${base}/three/archive/R-2/CLAUDE.md"
  moCommit "${base}/three" "겹쳐 고침"
  before="$(git -C "${base}/three" rev-parse HEAD)"
  runTs "${base}/three" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "겹쳐 고침: 멈춤" "1" "${rc}"
  check "겹쳐 고침: 커밋 그대로" "${before}" "$(git -C "${base}/three" rev-parse HEAD)"
  checkContains "겹쳐 고침: 편집 그대로" "셋째 장비가 겹쳐 고침" "$(cat "${base}/three/archive/R-2/CLAUDE.md")"
}

# 끝내고 커밋하지 않은 태스크를 다른 장비가 고쳤으면 합치기 전에 멈춘다 — 한 태스크가 두 곳에 생기지 않게
testUncommittedMove() {
  local ws="${MO}/pending/one" two="${MO}/pending/two" out rc

  moInit pending
  runTs "${ws}" new X-1 >/dev/null 2>&1
  runTs "${ws}" new Y-1 >/dev/null 2>&1
  moPush "${ws}" "진행 중 둘"
  moClone pending two
  echo "둘째 장비의 기록" >>"${two}/tasks/X-1/notes.md"
  moPush "${two}" "기록 더함"

  runTs "${ws}" done X-1 >/dev/null 2>&1
  out="$(runTs "${ws}" upgrade 2>&1)" && rc=0 || rc=$?
  check "커밋하지 않은 이동: upgrade 가 멈춤" "1" "${rc}"
  checkContains "커밋하지 않은 이동: 할 일" "commit X-1" "${out}"
  check "커밋하지 않은 이동: 두 곳이 아님" "없음" "$(exists "${ws}/tasks/X-1")"
  echo "기록" >>"${ws}/tasks/Y-1/notes.md"
  out="$(runTs "${ws}" commit Y-1 2>&1)" && rc=0 || rc=$?
  check "커밋하지 않은 이동: 다른 태스크의 commit 도 멈춤" "1" "${rc}"
  checkContains "커밋하지 않은 이동: 그때도 할 일" "commit X-1" "${out}"

  runTs "${ws}" commit X-1 >/dev/null 2>&1 && rc=0 || rc=$?
  check "안내대로 commit: 됨" "0" "${rc}"
  check "안내대로 commit: 원격에 한 곳" "archive/${NOW_MONTH}/X-1/notes.md" "$(moRemoteFiles pending | grep X-1/notes.md)"
  checkContains "안내대로 commit: 다른 장비의 기록도" "둘째 장비의 기록" "$(cat "${ws}/archive/${NOW_MONTH}/X-1/notes.md")"
  check "안내대로 commit: 이 장비에도 한 곳" "없음" "$(exists "${ws}/tasks/X-1")"
}

# 다른 장비에서 끝낸 태스크의 tasks/<ID>/ 에 남은 첨부 — 모으고, 그 전에도 진행 중으로 세지 않는다
testTaskLeftover() {
  local ws="${MO}/rest/one" two="${MO}/rest/two" out

  moInit rest
  runTs "${ws}" new X-1 >/dev/null 2>&1
  runTs "${ws}" new X-2 >/dev/null 2>&1
  moPush "${ws}" "진행 중 둘"
  moClone rest two
  mkdir -p "${two}/.bares" "${two}/tasks/X-1/attachments"
  moRepo rest "${two}"
  echo "그림" >"${two}/tasks/X-1/attachments/p.png"
  runTs "${two}" new X-2 app >/dev/null 2>&1
  git -C "${two}" checkout -q -- tasks INDEX.md
  runTs "${ws}" done X-1 >/dev/null 2>&1
  runTs "${ws}" commit X-1 >/dev/null 2>&1
  runTs "${ws}" done X-2 >/dev/null 2>&1
  runTs "${ws}" commit X-2 >/dev/null 2>&1
  git -C "${two}" pull -q 2>/dev/null

  checkContains "남은 첨부: check 가 알림" "남은 파일 있음" "$(runTs "${two}" check 2>&1)"
  runTs "${two}" index >/dev/null 2>&1
  check "남은 첨부: 색인에 한 번만" "1" "$(grep -c '\[X-1\]' "${two}/INDEX.md")"
  checkContains "남은 첨부: resume 은 upgrade 를 알림" "upgrade" "$(runTs "${two}" resume X-1 2>&1)"

  out="$(runTs "${two}" upgrade 2>&1)"
  check "남은 첨부: 모음" "그림" "$(cat "${two}/archive/${NOW_MONTH}/X-1/attachments/p.png")"
  check "남은 첨부: 옛 폴더 없음" "없음" "$(exists "${two}/tasks/X-1")"
  check "worktree 가 남은 폴더: 그대로" "있음" "$(exists "${two}/tasks/X-2/app/.git")"
  checkContains "worktree 가 남은 폴더: 알림" "[X-2]" "${out}"
  check "모은 뒤: check 조용" "" "$(runTs "${two}" check 2>&1)"
  runTs "${two}" resume X-1 >/dev/null 2>&1
  check "모은 뒤: resume 됨" "그림" "$(cat "${two}/tasks/X-1/attachments/p.png")"
}

# 링크로 볼 것과 그대로 둘 것
testLinkForms() {
  local ws="${MO}/forms/one" file

  moInit forms
  moOld "${ws}"
  moTask "${ws}/archive/K-1" "2026-05-06 10:00"
  echo "읽기" >"${ws}/README.md"
  echo "샵" >"${ws}/a#b.md"
  echo "물음" >"${ws}/q?x.md"
  cat >>"${ws}/archive/K-1/notes.md" <<'EOF'
[샵](../../a%23b.md)
[물음](../../q%3Fx.md)
[쿼리](../../README.md?plain=1#top)
[제목](../../README.md "제목")
<a href="../../README.md">닻</a>

[참조]: ../../README.md

- 목록
    - [깊은 목록](../../README.md)

문단

    [들여쓴 코드](../../README.md)

여러 줄 `코드 시작
[백틱](../../README.md) 끝`

<!-- [한 줄 주석](../../README.md) -->
<!--
[여러 줄 주석](../../README.md)
-->

\[글자](../../README.md)
EOF
  moPush "${ws}" "링크 꼴"
  runTs "${ws}" upgrade >/dev/null 2>&1
  file="$(cat "${ws}/archive/2026-05/K-1/notes.md")"

  checkContains "링크: %23 보존" "[샵](../../../a%23b.md)" "${file}"
  checkContains "링크: %3F 보존" "[물음](../../../q%3Fx.md)" "${file}"
  checkContains "링크: 쿼리와 앵커" "[쿼리](../../../README.md?plain=1#top)" "${file}"
  checkContains "링크: 제목" '[제목](../../../README.md "제목")' "${file}"
  checkContains "링크: a href" '<a href="../../../README.md">' "${file}"
  checkContains "링크: 참조 꼴" "[참조]: ../../../README.md" "${file}"
  checkContains "링크: 깊은 목록은 코드가 아님" "[깊은 목록](../../../README.md)" "${file}"
  checkContains "그대로: 들여쓴 코드" "[들여쓴 코드](../../README.md)" "${file}"
  checkContains "그대로: 여러 줄 백틱" "[백틱](../../README.md)" "${file}"
  checkContains "그대로: 한 줄 주석" "[한 줄 주석](../../README.md)" "${file}"
  checkContains "그대로: 여러 줄 주석" "[여러 줄 주석](../../README.md)" "${file}"
  checkContains "그대로: 역슬래시" '\[글자](../../README.md)' "${file}"
}

# 옮기는 태스크의 커밋하지 않은 편집이 이전 커밋에 함께 오르면 이름을 알린다
testUpgradeEdited() {
  local ws="${MO}/edited/one" out

  moInit edited
  moOld "${ws}"
  moTask "${ws}/archive/T-1" "2026-05-06 10:00"
  moTask "${ws}/archive/T-2" "2026-05-06 10:00"
  moPush "${ws}" "옛 구조"
  echo "쓰는 중" >>"${ws}/archive/T-1/notes.md"
  echo "초안" >"${ws}/archive/T-1/draft.md"
  out="$(runTs "${ws}" upgrade 2>&1 | grep -A3 '함께 올라갔습니다')"
  checkContains "함께 오른 편집: 태스크 이름" "T-1:" "${out}"
  checkContains "함께 오른 편집: 고친 파일" "notes.md" "${out}"
  checkContains "함께 오른 편집: 새 파일" "draft.md" "${out}"
  checkLacks "함께 오른 편집: 고치지 않은 태스크는 빼고" "T-2:" "${out}"
}

# 강제로 끝난 명령의 임시 파일만 치운다
testStaleTemps() {
  local ws="${MO}/temps/one" ended

  moInit temps
  runTs "${ws}" new P-1 >/dev/null 2>&1
  bash -c 'exit 0' &
  ended=$!
  wait "${ended}"
  echo "반쯤" >"${ws}/INDEX.md.tmp.${ended}"
  echo "반쯤" >"${ws}/tasks/P-1/notes.md.tmp.${ended}"
  echo "쓰는 중" >"${ws}/INDEX.md.tmp.$$"
  echo "사용자 파일" >"${ws}/tasks/P-1/memo.tmp.${ended}"
  runTs "${ws}" check >/dev/null 2>&1
  check "임시 파일: check 는 지우지 않음" "있음" "$(exists "${ws}/INDEX.md.tmp.${ended}")"
  mkdir -p "${MO}/temps/bin"
  printf '#!/bin/sh\nexit 1\n' >"${MO}/temps/bin/ps"
  chmod +x "${MO}/temps/bin/ps"
  TEST_PATH="${MO}/temps/bin:${FAKE_BIN}:${JQ_DIR}:/usr/bin:/bin" runTs "${ws}" index >/dev/null 2>&1
  check "임시 파일: ps 를 쓸 수 없으면 지우지 않음" "있음 있음" "$(exists "${ws}/INDEX.md.tmp.$$") $(exists "${ws}/INDEX.md.tmp.${ended}")"
  runTs "${ws}" index >/dev/null 2>&1
  check "임시 파일: 끝난 프로세스의 색인" "없음" "$(exists "${ws}/INDEX.md.tmp.${ended}")"
  check "임시 파일: 끝난 프로세스의 기록" "없음" "$(exists "${ws}/tasks/P-1/notes.md.tmp.${ended}")"
  check "임시 파일: 도는 프로세스의 것은 둠" "있음" "$(exists "${ws}/INDEX.md.tmp.$$")"
  check "임시 파일: 다른 이름은 둠" "있음" "$(exists "${ws}/tasks/P-1/memo.tmp.${ended}")"
}

# 이 장비의 커밋과 원격이 같은 태스크를 다른 자리로 옮겼으면 합치지 않고, 알린 순서대로 하면 한 곳으로 끝난다
testDivergedMoves() {
  local base="${MO}/diverged" one="${MO}/diverged/one" two="${MO}/diverged/two" out rc

  moInit diverged
  moOld "${one}"
  runTs "${one}" new X-1 >/dev/null 2>&1
  moOld "${one}"
  moTask "${one}/archive/T-1" "2026-05-06 10:00"
  moTask "${one}/archive/T-2" "2026-05-06 10:00"
  moPush "${one}" "옛 구조"
  moClone diverged two
  moClone diverged both
  mkdir -p "${two}/.bares" "${base}/both/.bares" "${base}/aside"
  moRepo diverged "${two}"

  # 단순 upgrade 이동끼리는 막지 않는다
  mkdir -p "${base}/both/archive/2026-05"
  mv "${base}/both/archive/T-2" "${base}/both/archive/2026-05/T-2"
  cp "${one}/.gitignore" "${base}/both/.gitignore"
  git -C "${base}/both" add -f archive && git -C "${base}/both" commit -qm "같은 자리로 옮김"
  runTs "${one}" upgrade >/dev/null 2>&1
  runTs "${one}" done X-1 >/dev/null 2>&1
  runTs "${one}" commit X-1 >/dev/null 2>&1
  runTs "${base}/both" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "같은 달 폴더로 옮긴 것끼리: 막지 않음" "0" "${rc}"

  # resume 과 upgrade
  runTs "${two}" resume T-1 app >/dev/null 2>&1
  echo "둘째만의 기록" >>"${two}/tasks/T-1/notes.md"
  out="$(runTs "${two}" commit T-1 2>&1)" && rc=0 || rc=$?
  check "다른 자리로 옮김: 멈춤" "1" "${rc}"
  checkContains "다른 자리로 옮김: 두 자리" "이 장비: tasks/T-1 · 원격: archive/2026-05/T-1" "${out}"
  checkContains "다른 자리로 옮김: worktree 가 있으면 hold 부터" "0. hold T-1" "${out}"
  check "다른 자리로 옮김: 원격은 한 곳" "archive/2026-05/T-1/notes.md" "$(moRemoteFiles diverged | grep T-1/notes.md)"
  runTs "${two}" hold T-1 --discard-untracked >/dev/null 2>&1
  mv "${two}/archive/${NOW_MONTH}/T-1" "${base}/aside/T-1"
  (cd "${two}" && eval "$(sed -n 's/^ *2\. \(git checkout [0-9a-f]* -- archive\/T-1\)$/\1/p' <<<"${out}")") >/dev/null 2>&1
  runTs "${two}" commit T-1 >/dev/null 2>&1 && rc=0 || rc=$?
  check "순서대로 한 뒤: push 됨" "0" "${rc}"
  check "순서대로 한 뒤: 원격에 한 곳" "archive/2026-05/T-1/notes.md" "$(moRemoteFiles diverged | grep T-1/notes.md)"
  check "순서대로 한 뒤: 이 장비에도 한 곳" "archive/2026-05/T-1/notes.md" "$(cd "${two}" && find tasks archive -path '*T-1/notes.md')"
  checkContains "순서대로 한 뒤: 옮겨 둔 기록" "둘째만의 기록" "$(cat "${base}/aside/T-1/notes.md")"

  # 서로 다른 달에 done
  moClone diverged three
  mkdir -p "${base}/three/.bares"
  runTs "${one}" new Z-1 >/dev/null 2>&1
  git -C "${one}" pull -q 2>/dev/null
  runTs "${one}" commit Z-1 >/dev/null 2>&1
  git -C "${base}/three" pull -q 2>/dev/null
  moTask "${base}/three/tasks/Z-1" "2026-04-06 10:00"
  runTs "${base}/three" done Z-1 >/dev/null 2>&1
  runTs "${one}" done Z-1 >/dev/null 2>&1
  runTs "${one}" commit Z-1 >/dev/null 2>&1
  out="$(runTs "${base}/three" commit Z-1 2>&1)" && rc=0 || rc=$?
  check "다른 달에 끝냄: 멈춤" "1" "${rc}"
  checkLacks "다른 달에 끝냄: worktree 가 없으면 hold 없이" "hold Z-1" "${out}"
  mv "${base}/three/archive/2026-04/Z-1" "${base}/aside/Z-1"
  (cd "${base}/three" && eval "$(sed -n 's/^ *2\. \(git checkout [0-9a-f]* -- tasks\/Z-1\)$/\1/p' <<<"${out}")") >/dev/null 2>&1
  runTs "${base}/three" commit Z-1 >/dev/null 2>&1
  check "다른 달에 끝냄: 순서대로 한 뒤 원격에 한 곳" "archive/${NOW_MONTH}/Z-1/notes.md" "$(moRemoteFiles diverged | grep Z-1/notes.md)"
  check "다른 달에 끝냄: 이 장비에도 한 곳" "archive/${NOW_MONTH}/Z-1/notes.md" "$(cd "${base}/three" && find tasks archive -path '*Z-1/notes.md')"
}

# 이미 두 곳에 있는 태스크는 check · upgrade 가 알리고, done · hold 는 하나만 남기라고 한다
testDuplicateNotice() {
  local ws="${MO}/dup/one"

  moInit dup
  moTask "${ws}/archive/2026-05/D-1" "2026-05-06 10:00"
  runTs "${ws}" new D-2 >/dev/null 2>&1
  moPush "${ws}" "한 곳씩"
  check "한 곳씩: check 조용" "" "$(runTs "${ws}" check 2>&1)"
  mkdir -p "${ws}/tasks/D-1"
  cp "${ws}/archive/2026-05/D-1/notes.md" "${ws}/tasks/D-1/notes.md"
  checkContains "두 곳: check 가 알림" "D-1 (tasks/D-1, archive/2026-05/D-1)" "$(runTs "${ws}" check 2>&1)"
  checkContains "두 곳: upgrade 가 알림" "두 곳에 있는 태스크: D-1" "$(runTs "${ws}" upgrade 2>&1)"
  checkContains "두 곳: done 안내" "하나만 남기세요" "$(runTs "${ws}" done D-1 2>&1)"
  checkContains "두 곳: hold 안내" "하나만 남기세요" "$(runTs "${ws}" hold D-1 2>&1)"
}

# 첨부 안의 git 저장소도 통째로 모은다. 못 모으는 자리는 archive 쪽도 알린다
testLeftoverRepo() {
  local ws="${MO}/nested/one" out

  moInit nested
  moTask "${ws}/archive/2026-05/G-1" "2026-05-06 10:00"
  moTask "${ws}/archive/2026-05/G-2" "2026-05-06 10:00"
  moPush "${ws}" "새 구조"
  mkdir -p "${ws}/archive/G-1/attachments" "${ws}/archive/G-2"
  git init -q "${ws}/archive/G-1/attachments/clone"
  echo "받아 둔 것" >"${ws}/archive/G-1/attachments/clone/r.txt"
  git init -q "${ws}/archive/G-2/repo"

  checkContains "첨부 안의 저장소: check 사유" "남은 파일 있음" "$(runTs "${ws}" check 2>&1)"
  out="$(runTs "${ws}" upgrade 2>&1)"
  check "첨부 안의 저장소: 모음" "받아 둔 것" "$(cat "${ws}/archive/2026-05/G-1/attachments/clone/r.txt")"
  check "첨부 안의 저장소: 옮긴 뒤에도 저장소" "?? r.txt" "$(git -C "${ws}/archive/2026-05/G-1/attachments/clone" status --short)"
  check "첨부 안의 저장소: 옛 폴더 없음" "없음" "$(exists "${ws}/archive/G-1")"
  check "바로 아래의 저장소: 그대로" "있음" "$(exists "${ws}/archive/G-2/repo/.git/HEAD")"
  checkContains "바로 아래의 저장소: archive 자리도 알림" "[G-2]" "${out}"

  # 새 자리에 같은 이름의 저장소가 있으면 섞지 않는다
  mkdir -p "${ws}/archive/G-1/attachments"
  git init -q "${ws}/archive/G-1/attachments/clone"
  out="$(runTs "${ws}" upgrade 2>&1)"
  check "이름이 겹치는 저장소: 온전히 둠" "" "$(git -C "${ws}/archive/G-1/attachments/clone" status --short 2>&1)"
  checkContains "이름이 겹치는 저장소: 알림" "archive/G-1/attachments/clone" "${out}"
  check "이름이 겹치는 저장소: check 는 되풀이하지 않음" "" "$(runTs "${ws}" check 2>&1)"
}

# 숨긴 태스크는 추적하는 색인에 넣지 않고 list 가 보여 준다. 두 장비의 색인이 같아 커밋이 오가지 않는다
testHiddenIndex() {
  local base="${MO}/veil" one="${MO}/veil/one" two="${MO}/veil/two" before out machine loose

  moInit veil
  runTs "${one}" new V-1 >/dev/null 2>&1
  printf 'tasks/H-1/\ntasks/H-2/\n' >>"${one}/.gitignore"
  moPush "${one}" "숨김 줄"
  moClone veil two
  mkdir -p "${two}/.bares"
  runTs "${one}" new H-1 --title "비밀 제목" >/dev/null 2>&1
  runTs "${one}" new H-2 --title "비밀 둘" >/dev/null 2>&1
  runTs "${one}" done H-1 >/dev/null 2>&1
  runTs "${one}" commit H-1 >/dev/null 2>&1
  runTs "${one}" upgrade >/dev/null 2>&1
  checkLacks "숨긴 태스크: 원격 색인에 제목 없음" "비밀" "$(git -C "${base}/remote.git" show HEAD:INDEX.md)"
  checkLacks "숨긴 태스크: 원격 색인에 ID 없음" "[H-" "$(git -C "${base}/remote.git" show HEAD:INDEX.md)"
  runTs "${two}" upgrade >/dev/null 2>&1
  checkContains "숨기지 않은 태스크: 색인에 있음" "[V-1]" "$(cat "${one}/INDEX.md")"
  out="$(runTs "${one}" list 2>/dev/null)"
  checkContains "숨긴 태스크: list 가 보여 줌" "숨김 (색인에 없음)" "$(grep '^H-2 ' <<<"${out}")"
  checkContains "끝난 숨긴 태스크: list 가 보여 줌" "숨김 (색인에 없음)" "$(grep "archive/${NOW_MONTH}/H-1 " <<<"${out}")"
  checkLacks "숨기지 않은 태스크: 표시 없음" "숨김" "$(grep '^V-1 ' <<<"${out}")"

  before="$(git -C "${base}/remote.git" rev-parse HEAD)"
  for machine in "${two}" "${one}" "${two}" "${one}"; do
    runTs "${machine}" upgrade >/dev/null 2>&1
    runTs "${machine}" commit V-1 >/dev/null 2>&1
  done
  check "두 장비가 번갈아 돌려도 커밋이 늘지 않음" "${before}" "$(git -C "${base}/remote.git" rev-parse HEAD)"

  # git repo 가 아니면 모두 넣는다
  loose="${base}/loose"
  mkdir -p "${loose}/.bares" "${loose}/tasks"
  cp "${one}/.gitignore" "${loose}/.gitignore"
  moTask "${loose}/archive/2026-05/N-1" "2026-05-06 10:00"
  moTask "${loose}/tasks/H-1" ""
  runTs "${loose}" index >/dev/null 2>&1
  checkContains "git repo 가 아님: 모두 색인에" "[H-1]" "$(cat "${loose}/INDEX.md")"
}

# 숨김 줄만 있고 추적 중인 태스크는 계속 올라간다고 알린다
testHiddenButTracked() {
  local ws="${MO}/half/one" out before

  moInit half
  runTs "${ws}" new H-1 >/dev/null 2>&1
  moPush "${ws}" "추적 중"
  echo 'tasks/H-1/' >>"${ws}/.gitignore"
  out="$(runTs "${ws}" done H-1 2>&1)"
  checkContains "숨김 줄만 있는 추적 태스크: 알림" "이미 추적 중이라 계속 원격에 올라갑니다" "${out}"
  checkLacks "숨김 줄만 있는 추적 태스크: 숨겼다고 하지 않음" "도 숨김" "${out}"
  checkContains "숨김 줄만 있는 추적 태스크: 색인에 있음" "[H-1]" "$(cat "${ws}/INDEX.md")"
  runTs "${ws}" commit H-1 >/dev/null 2>&1
  checkContains "숨김 줄만 있는 추적 태스크: 원격에 이어짐" "archive/${NOW_MONTH}/H-1/notes.md" "$(moRemoteFiles half)"
  before="$(cat "${ws}/INDEX.md")"
  runTs "${ws}" index >/dev/null 2>&1
  check "숨김 줄만 있는 추적 태스크: 커밋 뒤 색인 그대로" "${before}" "$(cat "${ws}/INDEX.md")"
}

# 원격이 더한 파일과 내용이 같은 미추적 파일 때문에 멈추면 이름을 알린다
testSameUntracked() {
  local ws="${MO}/equal/one" two="${MO}/equal/two" out rc

  moInit equal
  moTask "${ws}/archive/2026-05/S-0" "2026-05-06 10:00"
  moPush "${ws}" "새 구조"
  moClone equal two
  mkdir -p "${two}/.bares"
  moTask "${ws}/archive/2026-05/S-1" "2026-05-06 10:00"
  moPush "${ws}" "하나 더"
  moTask "${two}/archive/2026-05/S-1" "2026-05-06 10:00"
  out="$(runTs "${two}" upgrade 2>&1)" && rc=0 || rc=$?
  check "내용이 같은 미추적 파일: 멈춤" "1" "${rc}"
  checkContains "내용이 같은 미추적 파일: 이름" "archive/2026-05/S-1/notes.md" "${out}"
  rm "${two}/archive/2026-05/S-1/notes.md"
  runTs "${two}" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "내용이 같은 미추적 파일: 지운 뒤 됨" "0" "${rc}"
}

# moGroups <이름> — 그룹 둘 (옛 자리의 끝난 태스크 하나씩) 과 루트가 아닌 폴더 하나, 다른 저장소 하나가 있는 저장소를 만들어 push
moGroups() {
  local base="${MO}/$1" top="${MO}/$1/one" group

  mkdir -p "${base}"
  git init -q --bare "${base}/remote.git"
  git init -q "${top}"
  for group in grpA grpB; do
    runTs "${top}" init "${top}/${group}" >/dev/null 2>&1
    runTs "${top}/${group}" new "${group}-1" >/dev/null 2>&1
    moOld "${top}/${group}"
    moTask "${top}/${group}/archive/${group}-9" "2026-05-06 10:00"
    : >>"${top}/${group}/repos.txt"
  done
  mkdir -p "${top}/docs/tasks"
  echo "문서" >"${top}/docs/tasks/memo.md"
  moCommit "${top}" "옛 구조"
  git -C "${top}" remote add origin "file://${base}/remote.git"
  git -C "${top}" push -q -u origin HEAD 2>/dev/null

  # 바로 아래의 다른 저장소는 워크스페이스처럼 생겼어도 이 저장소의 그룹이 아니다
  git init -q "${top}/other"
  mkdir -p "${top}/other/.bares"
  moTask "${top}/other/archive/O-9" "2026-05-06 10:00"
}

# upgrade 한 번이 저장소의 그룹을 모두 처리한다 — 부른 자리와 무관하게
testGroupUpgrade() {
  local name="groups-$1" top="${MO}/groups-$1/one" from out rc

  moGroups "${name}"
  case "$1" in
    top)   from="${top}" ;;
    group) from="${top}/grpB" ;;
    task)  from="${top}/grpA/tasks/grpA-1" ;;
    code)
      moRepo "${name}" "${top}/grpA"
      runTs "${top}/grpA" new grpA-2 app >/dev/null 2>&1
      from="${top}/grpA/tasks/grpA-2/app"
      ;;
  esac

  out="$(runTs "${from}" upgrade 2>&1)" && rc=0 || rc=$?
  check "그룹 upgrade ($1): 종료코드" "0" "${rc}"
  checkContains "그룹 upgrade ($1): 첫 그룹" "grpA/archive/2026-05/grpA-9/notes.md" "$(moRemoteFiles "${name}")"
  checkContains "그룹 upgrade ($1): 둘째 그룹" "grpB/archive/2026-05/grpB-9/notes.md" "$(moRemoteFiles "${name}")"
  check "그룹 upgrade ($1): 커밋은 그룹마다 하나" "2" "$(git -C "${MO}/${name}/remote.git" log --format=%s | grep -c '달 폴더로 옮김')"
  check "그룹 upgrade ($1): 그룹마다 요약 한 줄" "2" "$(grep -c '^  ✅ grp[AB]: 달 폴더로 옮김 1건' <<<"${out}")"
  check "그룹 upgrade ($1): 그룹 이름을 앞에" "2" "$(grep -c '^── \[grp[AB]\]' <<<"${out}")"
  check "그룹 upgrade ($1): 다른 저장소는 그대로" "있음" "$(exists "${top}/other/archive/O-9/notes.md")"
  check "그룹 upgrade ($1): 루트가 아닌 폴더는 그대로" "memo.md" "$(ls "${top}/docs/tasks")"
}

# TASKSPACE_ROOT 면 하나만, 단독 워크스페이스의 출력은 그대로, 한 그룹이 멈춰도 나머지는 끝난다
testGroupStops() {
  local top="${MO}/groups-stop/one" alone="${MO}/alone/one" out rc

  moGroups groups-stop
  out="$(cd "${top}" && TASKSPACE_ROOT="${top}/grpB" HOME="${FAKE_HOME}" /bin/bash "${TS}" upgrade 2>&1)"
  check "TASKSPACE_ROOT: 그 그룹만" "있음 있음" "$(exists "${top}/grpA/archive/grpA-9") $(exists "${top}/grpB/archive/2026-05/grpB-9")"
  checkLacks "TASKSPACE_ROOT: 그룹 요약 없음" "── " "${out}"

  # 옮길 수 없는 태스크가 있는 그룹
  moTask "${top}/grpA/archive/grpA-8" "언젠가"
  moTask "${top}/grpB/archive/grpB-8" "2026-06-06 10:00"
  moCommit "${top}/grpA" "하나씩 더"
  out="$(runTs "${top}" upgrade 2>&1)" && rc=0 || rc=$?
  check "옮길 수 없는 그룹: 종료코드" "1" "${rc}"
  check "옮길 수 없는 그룹: 나머지 그룹은 끝남" "있음" "$(exists "${top}/grpB/archive/2026-06/grpB-8")"
  checkContains "옮길 수 없는 그룹: 요약" "⚠️  grpA: " "${out}"
  checkContains "옮길 수 없는 그룹: 태스크 이름" "grpA-8" "$(tail -2 <<<"${out}")"

  # 앞 그룹이 도중에 멈춤 — 커밋 훅이 그 그룹의 커밋만 막는다
  moTask "${top}/grpA/archive/grpA-7" "2026-07-06 10:00"
  moTask "${top}/grpB/archive/grpB-7" "2026-07-06 10:00"
  moCommit "${top}" "하나씩 더"
  printf '#!/bin/sh\n! git diff --cached --name-only | grep -q ^grpA/\n' >"${top}/.git/hooks/pre-commit"
  chmod +x "${top}/.git/hooks/pre-commit"
  out="$(runTs "${top}" upgrade 2>&1)" && rc=0 || rc=$?
  check "멈춘 그룹: 종료코드" "1" "${rc}"
  checkContains "멈춘 그룹: 요약" "⛔ grpA: 커밋 실패" "${out}"
  checkContains "멈춘 그룹: 나머지는 올라감" "grpB/archive/2026-07/grpB-7/notes.md" "$(moRemoteFiles groups-stop)"
  rm "${top}/.git/hooks/pre-commit"

  # 원격 확인 실패는 저장소 전체의 일 — 한 번만 길게 알린다
  git -C "${top}" remote set-url origin "file://${MO}/groups-stop/없는 곳.git"
  out="$(runTs "${top}" upgrade 2>&1)" && rc=0 || rc=$?
  check "원격 확인 실패: 종료코드" "1" "${rc}"
  check "원격 확인 실패: 까닭은 한 번" "1" "$(grep -c '\[offline\]' <<<"${out}")"
  checkContains "원격 확인 실패: 남은 그룹" "⛔ grpB: 위와 같은 이유로 미룸" "${out}"

  moInit alone
  moOld "${alone}"
  moTask "${alone}/archive/A-1" "2026-05-06 10:00"
  moPush "${alone}" "옛 구조"
  out="$(runTs "${alone}" upgrade 2>&1)" && rc=0 || rc=$?
  check "단독 워크스페이스: 종료코드" "0" "${rc}"
  check "단독 워크스페이스: 옮김" "있음" "$(exists "${alone}/archive/2026-05/A-1/notes.md")"
  checkLacks "단독 워크스페이스: 그룹 줄 없음" "── " "${out}"
  checkContains "단독 워크스페이스: 끝줄 그대로" "✅ upgrade 요약: " "$(tail -1 <<<"${out}")"
  rm -rf "${MO}/alone/plain" && mkdir -p "${MO}/alone/plain/.bares" "${MO}/alone/plain/tasks"
  moTask "${MO}/alone/plain/archive/A-1" "2026-05-06 10:00"
  runTs "${MO}/alone/plain" upgrade >/dev/null 2>&1
  check "git 이 아닌 워크스페이스: 옮김" "있음" "$(exists "${MO}/alone/plain/archive/2026-05/A-1/notes.md")"
  runTs "${MO}/groups-stop" upgrade >/dev/null 2>&1 && rc=0 || rc=$?
  check "워크스페이스가 없는 곳: 종료코드 그대로" "2" "${rc}"
}

# 둘째 장비도 꼭대기에서 한 번이면 같은 결과가 된다
testGroupSecondClone() {
  local base="${MO}/groups-two" one="${MO}/groups-two/one" two="${MO}/groups-two/two" group

  moGroups groups-two
  moClone groups-two two
  for group in grpA grpB; do
    mkdir -p "${two}/${group}/archive/${group}-9/attachments"
    echo "${group} 첨부" >"${two}/${group}/archive/${group}-9/attachments/raw.txt"
  done
  runTs "${one}" upgrade >/dev/null 2>&1
  runTs "${two}" upgrade >/dev/null 2>&1
  check "둘째 clone: 같은 커밋" "$(git -C "${one}" rev-parse HEAD)" "$(git -C "${two}" rev-parse HEAD)"
  check "둘째 clone: 원격과도 같음" "$(git -C "${base}/remote.git" rev-parse HEAD)" "$(git -C "${two}" rev-parse HEAD)"
  check "둘째 clone: 남은 변경 없음" "" "$(git -C "${two}" status --porcelain)"
  check "둘째 clone: 그룹마다 첨부도 모음" "grpA 첨부 grpB 첨부" \
    "$(cat "${two}/grpA/archive/2026-05/grpA-9/attachments/raw.txt") $(cat "${two}/grpB/archive/2026-05/grpB-9/attachments/raw.txt")"
}

# 꼭대기에서 연 세션에는 upgrade 가 남은 그룹 이름을, 그룹 안에서는 자기 것만 알린다
testGroupCheck() {
  local top="${MO}/groups-check/one" plain="${MO}/groups-check/plain" out

  moGroups groups-check
  (cd "${top}" && TASKSPACE_ROOT="${top}/grpB" HOME="${FAKE_HOME}" /bin/bash "${TS}" upgrade) >/dev/null 2>&1
  out="$(runTs "${top}" check 2>&1)"
  checkContains "꼭대기 check: 남은 그룹" "남아 있습니다: grpA. " "${out}"
  check "꼭대기 check: 한 줄" "1" "$(grep -c . <<<"${out}")"
  check "그룹 안 check: 자기 것만" "" "$(runTs "${top}/grpB" check 2>&1)"
  check "루트가 아닌 폴더 check: 조용" "" "$(runTs "${top}/docs" check 2>&1)"
  runTs "${top}" upgrade >/dev/null 2>&1
  check "끝난 뒤 꼭대기 check: 조용" "" "$(runTs "${top}" check 2>&1)"

  git init -q "${plain}"
  mkdir -p "${plain}/app/tasks" "${plain}/lib"
  check "무관한 저장소 check: 조용" "" "$(runTs "${plain}" check 2>&1)"
}

# 다른 장비에서 옮겨진 뒤 남은 파일 — 모으되, 같은 이름의 다른 내용은 지우지 않는다
testLeftover() {
  local ws="${MO}/left/one" out

  moInit left
  moTask "${ws}/archive/2026-05/L-1" "2026-05-06 10:00"
  mkdir -p "${ws}/archive/2026-05/L-1/attachments"
  echo "같음" >"${ws}/archive/2026-05/L-1/attachments/same.txt"
  echo "새 자리 내용" >"${ws}/archive/2026-05/L-1/attachments/diff.txt"
  moPush "${ws}" "새 구조"
  mkdir -p "${ws}/archive/L-1/attachments/깊은 곳" "${ws}/archive/L-9/attachments"
  echo "같음" >"${ws}/archive/L-1/attachments/same.txt"
  echo "옛 자리 내용" >"${ws}/archive/L-1/attachments/diff.txt"
  echo "여기만" >"${ws}/archive/L-1/attachments/깊은 곳/only.txt"
  echo "주인 없음" >"${ws}/archive/L-9/attachments/x.txt"

  checkContains "남은 파일: check 사유" "남은 파일 있음" "$(runTs "${ws}" check 2>&1)"
  out="$(runTs "${ws}" upgrade 2>&1)"
  check "남은 파일: 새 자리에 없던 것을 옮김" "여기만" "$(cat "${ws}/archive/2026-05/L-1/attachments/깊은 곳/only.txt" 2>/dev/null)"
  check "남은 파일: 같은 내용은 옛 쪽을 지움" "없음" "$(exists "${ws}/archive/L-1/attachments/same.txt")"
  check "남은 파일: 다른 내용은 둘 다 남김" "옛 자리 내용 새 자리 내용" \
    "$(cat "${ws}/archive/L-1/attachments/diff.txt") $(cat "${ws}/archive/2026-05/L-1/attachments/diff.txt")"
  checkContains "남은 파일: 다른 내용은 알림" "archive/L-1/attachments/diff.txt" "${out}"
  check "남은 파일: 옮겨진 태스크가 없으면 그대로" "있음" "$(exists "${ws}/archive/L-9/attachments/x.txt")"
  checkLacks "남은 파일: 원격에 올리지 않음" "only.txt" "$(moRemoteFiles left)"
  check "남은 파일: 다른 내용만 남으면 check 조용" "" "$(runTs "${ws}" check 2>&1)"
}

# check 의 새 사유 셋 — upgrade 가 없앨 수 있을 때만 낸다
testCheckReasons() {
  local ws="${MO}/reasons/one" out

  moInit reasons
  check "새 구조: 조용" "" "$(runTs "${ws}" check 2>&1)"
  moTask "${ws}/archive/P-1" "" 완료
  check "옮길 수 없는 태스크 (종료 일시 없음): 조용" "" "$(runTs "${ws}" check 2>&1)"
  moTask "${ws}/archive/P-2" "2026-05-06 10:00"
  out="$(runTs "${ws}" check 2>&1)"
  checkContains "옛 자리의 끝난 태스크" "archive 의 달 폴더로 옮길 끝난 태스크 있음" "${out}"
  checkLacks "옛 자리의 끝난 태스크: 다른 사유 없음" "남은 파일" "${out}"
  rm -rf "${ws}/archive/P-2"
  moIndex "옛 색인" >"${ws}/tasks/INDEX.md"
  checkContains "옛 색인" "옛 색인 tasks/INDEX.md 있음" "$(runTs "${ws}" check 2>&1)"
  echo "# 내가 쓴 글" >"${ws}/tasks/INDEX.md"
  check "사용자가 쓴 tasks/INDEX.md: 조용" "" "$(runTs "${ws}" check 2>&1)"
  rm -f "${ws}/tasks/INDEX.md"
  moTask "${ws}/archive/2026-05/P-3" "2026-05-06 10:00"
  mkdir -p "${ws}/archive/P-3"
  echo "남음" >"${ws}/archive/P-3/raw.txt"
  checkContains "남은 파일" "archive 로 옮겨진 태스크의 남은 파일 있음" "$(runTs "${ws}" check 2>&1)"
}

# 끝난 태스크가 많아도 세션 시작 점검이 훅 제한 안에 끝난다 — 옮길 수 없는 태스크만 있어 끝까지 도는 경우
testCheckSpeed() {
  local ws="${MO}/speed/one" index elapsed

  moInit speed
  for index in $(seq 1 100); do
    moTask "${ws}/archive/old-${index}" "" 완료
    moTask "${ws}/archive/2026-05/new-${index}" "2026-05-06 10:00"
  done
  elapsed="$(minElapsedMs runTs "${ws}" check)"
  echo "  (끝난 태스크 200개 · check ${elapsed}ms)"
  check "끝난 태스크 200개 · check 가 기준 시간 안" "통과" "$([[ "${elapsed}" -lt "${SPEED_BUDGET_MS}" ]] && echo 통과 || echo "${elapsed}ms")"
}

# 두 장비가 .gitignore 에 서로 다른 줄을 더해 커밋했으면 양쪽 줄을 모두 담아 합친다
testIgnoreMerge() {
  local ws="${MO}/ignore/one" two="${MO}/ignore/two" out rules

  moInit ignore
  moOld "${ws}"
  runTs "${ws}" new G-1 >/dev/null 2>&1
  moPush "${ws}" "옛 구조"
  moClone ignore two
  echo "tasks/HID-1/" >>"${ws}/.gitignore"
  moPush "${ws}" "첫 장비 줄"
  echo "tasks/HID-2/" >>"${two}/.gitignore"
  moCommit "${two}" "둘째 장비 줄"
  echo "기록" >>"${two}/tasks/G-1/notes.md"
  runTs "${two}" done G-1 >/dev/null 2>&1
  out="$(runTs "${two}" commit G-1 -m "G-1 완료" 2>&1)"
  checkContains ".gitignore 양쪽 추가: 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  rules="$(git -C "${MO}/ignore/remote.git" show HEAD:.gitignore)"
  checkContains ".gitignore 양쪽 추가: 첫 장비 줄" "tasks/HID-1/" "${rules}"
  checkContains ".gitignore 양쪽 추가: 둘째 장비 줄" "tasks/HID-2/" "${rules}"
  checkLacks ".gitignore 양쪽 추가: 충돌 표시 없음" "<<<<" "${rules}"
  check ".gitignore 양쪽 추가: 달 폴더 기록은 추적" "추적" "$(ignoredBy "${two}" archive/2026-01/Z/notes.md)"
  check ".gitignore 양쪽 추가: 달 폴더 하위 폴더는 무시" "무시" "$(ignoredBy "${two}" archive/2026-01/Z/sub/x)"
}

# 색인만 어긋난 두 장비 — 옮긴 뒤 커밋 전에 원격이 앞서 있어도 합쳐지고, 색인은 양쪽 태스크를 모두 담는다
testIndexMerge() {
  local ws="${MO}/idx/one" two="${MO}/idx/two" out dirty

  moInit idx
  runTs "${ws}" new J-0 >/dev/null 2>&1
  moPush "${ws}" "J-0"
  moClone idx two
  runTs "${ws}" new J-1 >/dev/null 2>&1
  runTs "${ws}" done J-1 >/dev/null 2>&1
  runTs "${ws}" commit J-1 -m "J-1" >/dev/null 2>&1
  runTs "${two}" new J-2 >/dev/null 2>&1
  runTs "${two}" done J-2 >/dev/null 2>&1
  out="$(runTs "${two}" commit J-2 -m "J-2" 2>&1)"
  checkContains "색인 충돌: 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  check "색인 충돌: 양쪽 태스크가 모두 있음" "3" "$(git -C "${MO}/idx/remote.git" show HEAD:INDEX.md | grep -c '^| \[J-')"
  check "색인 충돌: 남은 변경 없음" "" "$(git -C "${two}" status --porcelain)"

  # 다른 세션의 미커밋 변경이 있으면 merge 로 합친다 — 그 변경은 그대로
  runTs "${ws}" new J-3 >/dev/null 2>&1
  runTs "${ws}" commit J-3 -m "J-3" >/dev/null 2>&1
  runTs "${two}" new J-4 >/dev/null 2>&1
  echo "다른 세션" >>"${two}/tasks/J-0/notes.md"
  out="$(runTs "${two}" commit J-4 -m "J-4" 2>&1)"
  dirty="$(git -C "${two}" status --porcelain)"
  checkContains "색인 충돌 (merge): 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  check "색인 충돌 (merge): 다른 세션의 변경만 남음" " M tasks/J-0/notes.md" "${dirty}"
  checkContains "색인 충돌 (merge): 양쪽 태스크" "J-3 J-4" "$(git -C "${MO}/idx/remote.git" show HEAD:INDEX.md | sed -n 's/^| \[\([^]]*\)\].*/\1/p' | tr '\n' ' ')"
}

# testTwoMachines <경우> — 원격 하나에 두 장비. 첫 장비가 upgrade 한 뒤 둘째 장비가 어떻게 따라와도 추적 파일 목록이 같아진다
testTwoMachines() {
  local name="two-$1" one="${MO}/two-$1/one" two="${MO}/two-$1/two" out

  moInit "${name}"
  moOld "${one}"
  moTask "${one}/archive/T-1" "2026-05-06 10:00"
  moTask "${one}/archive/T-2" "2026-06-06 10:00"
  mkdir -p "${one}/archive/T-1/kept"
  echo "추적" >"${one}/archive/T-1/kept/a.txt"
  git -C "${one}" add -f archive/T-1/kept
  runTs "${one}" new T-3 >/dev/null 2>&1
  moOld "${one}"
  moPush "${one}" "옛 구조"
  moClone "${name}" two
  mkdir -p "${two}/archive/T-1/attachments" "${two}/.bares"
  echo "둘째 장비에만" >"${two}/archive/T-1/attachments/raw.txt"

  runTs "${one}" upgrade >/dev/null 2>&1

  case "$1" in
    afterPull) git -C "${two}" pull -q --no-rebase 2>/dev/null ;;
    indexCommitted)
      moIndex "둘째 장비가 다시 쓴 색인" >"${two}/tasks/INDEX.md"
      echo "둘째 기록" >>"${two}/tasks/T-3/notes.md"
      moCommit "${two}" "둘째 장비의 색인"
      runTs "${two}" commit T-3 -m "T-3" >/dev/null 2>&1
      ;;
    onlyThere)
      moTask "${two}/archive/T-8" "2026-07-06 10:00"
      moIndex "T-8 이 든 색인" >"${two}/tasks/INDEX.md"
      moCommit "${two}" "둘째 장비에서 끝낸 태스크"
      ;;
  esac

  out="$(runTs "${two}" upgrade 2>&1)"
  checkLacks "두 장비 ($1): 멈추지 않음" "upgrade 를 미뤘습니다" "${out}"
  git -C "${one}" pull -q --no-rebase 2>/dev/null
  check "두 장비 ($1): 추적 파일 목록이 같음" "$(moFiles "${one}")" "$(moFiles "${two}")"
  check "두 장비 ($1): 커밋도 같음" "$(git -C "${one}" rev-parse HEAD)" "$(git -C "${two}" rev-parse HEAD)"
  check "두 장비 ($1): 끊긴 채 남은 변경 없음" "" "$(git -C "${two}" status --porcelain)"
  check "두 장비 ($1): 미추적 파일을 달 폴더로 모음" "둘째 장비에만" "$(cat "${two}/archive/2026-05/T-1/attachments/raw.txt" 2>/dev/null)"
  check "두 장비 ($1): 옛 자리를 남기지 않음" "없음" "$(exists "${two}/archive/T-1")"
  checkContains "두 장비 ($1): 하위 폴더의 추적 파일" "archive/2026-05/T-1/kept/a.txt" "$(moFiles "${two}")"
  checkLacks "두 장비 ($1): 옛 색인 없음" "tasks/INDEX.md" "$(moFiles "${two}")"
  check "두 장비 ($1): 색인 링크가 모두 열림" "" "$(moBrokenIndexLinks "${two}")"
  [[ "$1" != "onlyThere" ]] || checkContains "두 장비 ($1): 그쪽에만 있던 태스크도 원격에" "archive/2026-07/T-8/notes.md" "$(moRemoteFiles "${name}")"
  [[ "$1" != "indexCommitted" ]] || checkContains "두 장비 ($1): 그쪽 기록이 남음" "둘째 기록" "$(cat "${one}/tasks/T-3/notes.md")"
}


# 태스크 열기 검사 훅 — task-intake 없이 new · resume 을 부르면 막는다
testRequireIntake() {
  local hook="${PLUGIN_ROOT}/hooks/require-intake.sh" space="${SANDBOX}/intakews" plain="${SANDBOX}/intake-none.jsonl"
  local called="${SANDBOX}/intake-called.jsonl" slash="${SANDBOX}/intake-slash.jsonl"

  mkdir -p "${space}/tasks/007/app" "${SANDBOX}/outside"
  : > "${space}/repos.txt"
  echo '{"type":"user","message":{"content":"task-intake 로 열어줘"}}' > "${plain}"
  echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"taskspace:task-intake"}}]}}' > "${called}"
  echo '{"type":"user","message":{"content":"<command-name>/taskspace:task-intake</command-name>"}}' > "${slash}"

  # intakeHook <폴더> <대화 기록> <도구> <입력 JSON> → 막음 | 통과
  intakeHook() {
    local output

    output="$(printf '{"cwd":"%s","transcript_path":"%s","tool_name":"%s","tool_input":%s}' "$1" "$2" "$3" "$4" \
      | env -u TASKSPACE_ROOT /bin/bash "${hook}")"
    grep -q '"permissionDecision": "deny"' <<<"${output}" && echo "막음" || echo "통과"
  }

  check "열기 검사: Bash resume" "막음" "$(intakeHook "${space}" "${plain}" Bash '{"command":"cd x && bash /p/taskspace.sh resume 003"}')"
  check "열기 검사: Bash new next" "막음" "$(intakeHook "${space}/tasks/007/app" "${plain}" Bash '{"command":"bash \"/p/taskspace.sh\" new next --slug a"}')"
  check "열기 검사: Skill resume" "막음" "$(intakeHook "${space}" "${plain}" Skill '{"skill":"taskspace:taskspace","args":"resume 003"}')"
  check "열기 검사: Skill 새 태스크 열기" "막음" "$(intakeHook "${space}" "${plain}" Skill '{"skill":"taskspace:taskspace","args":"로그인 오류 — 새 태스크 열기"}')"
  check "열기 검사: task-intake 를 부른 뒤" "통과" "$(intakeHook "${space}" "${called}" Bash '{"command":"bash /p/taskspace.sh new next"}')"
  check "열기 검사: 사용자가 /task-intake 를 친 뒤" "통과" "$(intakeHook "${space}" "${slash}" Bash '{"command":"bash /p/taskspace.sh resume 003"}')"
  check "열기 검사: 있는 태스크에 repo 추가" "통과" "$(intakeHook "${space}" "${plain}" Bash '{"command":"bash /p/taskspace.sh new 007 app"}')"
  check "열기 검사: TASKSPACE_DIRECT=1" "통과" "$(intakeHook "${space}" "${plain}" Bash '{"command":"TASKSPACE_DIRECT=1 bash /p/taskspace.sh new next"}')"
  check "열기 검사: done · commit" "통과" "$(intakeHook "${space}" "${plain}" Bash '{"command":"bash /p/taskspace.sh done 003; bash /p/taskspace.sh commit 003 -m new"}')"
  check "열기 검사: Skill done" "통과" "$(intakeHook "${space}" "${plain}" Skill '{"skill":"taskspace:taskspace","args":"done 003"}')"
  check "열기 검사: Skill task-intake" "통과" "$(intakeHook "${space}" "${plain}" Skill '{"skill":"taskspace:task-intake","args":"resume 003"}')"
  check "열기 검사: 워크스페이스 밖" "통과" "$(intakeHook "${SANDBOX}/outside" "${plain}" Bash '{"command":"bash /p/taskspace.sh new next"}')"
  check "열기 검사: 대화 기록 없음" "통과" "$(intakeHook "${space}" "${SANDBOX}/none.jsonl" Bash '{"command":"bash /p/taskspace.sh new next"}')"
  checkContains "열기 검사: 지도 틀에 규칙이 있음" "\`task-intake\` 스킬로 한다" "$(cat "${PLUGIN_ROOT}/skills/taskspace/references/tasks-claude-template.md")"
  check "열기 검사: 깨진 입력" "" "$(echo '{taskspace' | /bin/bash "${hook}" 2>&1)"
}

testRequireIntake
testCombined
testSkip
testLocations
testNoEvaluation
testReadOnly
testDisabled
testBrokenEnvironment
testSpeed
# 아래 시험은 저마다 다른 폴더를 써서 동시에 돌린다. 앞의 시험은 한 선언 파일을 고쳐 가며 쓰므로 순서대로 돌린다
readonly PARTS="${SANDBOX}/parts"

# runPart <시험 함수> [인자...] — 서브셸에서 돌리고 출력과 검사 수를 파일로 남긴다
runPart() {
  (
    checks=0
    failures=0
    "$@"
    printf '%s %s\n' "${checks}" "${failures}" >"${PARTS}/$(printf '%s-' "$@").count"
  ) >"${PARTS}/$(printf '%s-' "$@").out" 2>&1
}

mkdir -p "${PARTS}"
hoGitConfig
parts=(
  testCommit testCommitEdges testArchiveSubdirs testTaskDocs testTaskDocsDir testDocsRemoteMerge testDocsRemoteMergeGroups
  testStatuslineLink testIntakeModel testIntakePermission testIntakeCloseWindow testDoneBranch
  testHandoffRoundTrip testHandoffSameMachine testHandoffPushFail testHandoffBlocked testHandoffArrivalStops testHandoffSecrets testHandoffCommands
  testMonthMove testMonthRefuse testMonthCommit testIndexPlace testMixedLayouts testHiddenTask testMoveLinks
  testUpgradeLayout testUpgradeResume testUpgradeStops testExposedFile testLeftover testCheckReasons testIgnoreMerge testIndexMerge
  testMergeKeepsRecords testUntrackedStays testExposedMoves testSameContentEdit testUncommittedMove testTaskLeftover testLinkForms testUpgradeEdited testStaleTemps
  testDivergedMoves testDuplicateNotice testLeftoverRepo testHiddenIndex testHiddenButTracked testSameUntracked
  "testGroupUpgrade top" "testGroupUpgrade group" "testGroupUpgrade task" "testGroupUpgrade code" testGroupStops testGroupSecondClone testGroupCheck
  "testTwoMachines beforePull" "testTwoMachines afterPull" "testTwoMachines indexCommitted" "testTwoMachines onlyThere"
)

for part in "${parts[@]}"; do
  # shellcheck disable=SC2086
  runPart ${part} &
done
wait

# 속도는 다른 조각이 모두 끝난 뒤 혼자 잰다 — 함께 돌리면 코어가 적은 러너에서 check 가 아니라 붐비는 정도를 잰다
runPart testCheckSpeed
parts+=(testCheckSpeed)

for part in "${parts[@]}"; do
  # shellcheck disable=SC2086
  partFile="${PARTS}/$(printf '%s-' ${part})"
  cat "${partFile}.out"

  # 중간에 끝난 조각은 통과로 세지 않는다
  if ! read -r partChecks partFailures <"${partFile}.count"; then
    check "${part}: 끝까지 돎" "돎" "중간에 끝남"
    continue
  fi

  checks=$((checks + partChecks))
  failures=$((failures + partFailures))
done 2>/dev/null
rm -f "${DECLARED}"

echo
echo "검사 ${checks}건 · 실패 ${failures}건"
[[ "${failures}" -eq 0 ]]
