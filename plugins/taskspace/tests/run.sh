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
  checkContains "done → commit: 바로 아래 파일은 올라감" "archive/S-1/design.md" "${files}"
  checkLacks "done → commit: 무시되던 하위 폴더는 올라가지 않음" "archive/S-1/scratch" "${files}"
  checkContains "done → commit: 일부러 추적하던 하위 폴더 파일은 옮긴 쪽에서 이어 추적" "archive/S-1/kept/plan.md" "${files}"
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
  checkContains "머리말: INDEX 의 제목" "| [D-1](D-1/notes.md) | 문서 시험 |" "$(cat "${ws}/tasks/INDEX.md")"
  checkContains "머리말: list 의 제목" "문서 시험" "$(runTs "${ws}" list 2>/dev/null)"
  runTs "${ws}" new D-9 --slug nine --title "끝낼 것" >/dev/null 2>&1
  runTs "${ws}" done D-9 >/dev/null 2>&1
  check "머리말: done 이 머리말에 상태를 씀" "- 상태: 완료" "$(sed -n '/^## /q;p' "${ws}/archive/D-9/notes.md" | grep '^- 상태:')"
  checkContains "머리말: INDEX 완료 절" "[D-9](../archive/D-9/notes.md) | 끝낼 것" "$(sed -n '/^## 완료/,$p' "${ws}/tasks/INDEX.md")"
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
  checkContains "done → commit: archive/_docs 의 md 추적" "archive/N-1/_docs/a.md" "${files}"
  checkLacks "done → commit: archive/_docs 의 하위 폴더는 무시" "archive/N-1/_docs/sub" "${files}"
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

  # 첫 장비: upgrade → 두 파일을 경로를 지정해 커밋 · push
  runTs "${one}/grp" upgrade >/dev/null 2>&1
  git -C "${one}" commit -qm "설정 반영" -- grp/.gitignore grp/tasks/CLAUDE.md
  git -C "${one}" push -q 2>/dev/null

  # 둘째 장비: pull 없이 플러그인만 갱신 → 같은 내용이 미커밋으로 생김 → 태스크 기록 commit
  runTs "${two}/grp" upgrade >/dev/null 2>&1
  check "둘째 장비: 같은 내용이 미커밋으로" "$(git -C "${one}" show HEAD:grp/.gitignore)" "$(cat "${two}/grp/.gitignore")"
  echo "둘째 장비 기록" >>"${two}/grp/tasks/M-1/notes.md"
  out="$(runTs "${two}/grp" commit M-1 -m "M-1 둘째" 2>&1)"
  checkContains "같은 설정 줄: 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  checkLacks "같은 설정 줄: 멈추지 않음" "합치지 못했습니다" "${out}"
  check "같은 설정 줄: 원격과 같아짐" "$(git -C "${two}" rev-parse HEAD)" "$(git -C "${remote}" rev-parse HEAD)"
  check "같은 설정 줄: 두 파일 모두 미커밋 변경 없음" "" "$(git -C "${two}" status --porcelain -- grp/.gitignore grp/tasks/CLAUDE.md)"
  checkContains "같은 설정 줄: _docs 줄 그대로" '!tasks/*/_docs/*.md' "$(cat "${two}/grp/.gitignore")"

  # 내용이 다르면 되돌리지 않는다 — 합치지 못하고 멈추며 미커밋 변경은 그대로
  rm -f "${one}/grp/tasks/INDEX.md"   # upgrade 가 쓴 미추적 색인 — 둘째 장비가 올린 것과 겹쳐 pull 이 멈추지 않게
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

  # 첫 장비: 두 그룹 upgrade + grpA 기록 → 경로를 지정해 커밋 · push
  for group in grpA grpB; do
    runTs "${one}/${group}" upgrade >/dev/null 2>&1
  done
  echo "첫 장비 기록" >>"${one}/grpA/tasks/M-1/notes.md"
  git -C "${one}" commit -qm "설정 반영" -- grpA/.gitignore grpA/tasks/CLAUDE.md grpB/.gitignore grpB/tasks/CLAUDE.md grpA/tasks/M-1/notes.md
  git -C "${one}" push -q 2>/dev/null

  # 셋째 장비: 두 그룹 모두 같은 설정이 미커밋 → grpA 에서 commit → 두 그룹 것을 다 되돌리고 합쳐 push
  for group in grpA grpB; do
    runTs "${three}/${group}" upgrade >/dev/null 2>&1
  done
  echo "셋째 장비 문서" >"${three}/grpA/tasks/M-1/plan.md"
  out="$(runTs "${three}/grpA" commit M-1 -m "M-1 셋째" 2>&1)"
  checkContains "그룹 둘: 합친 뒤 push" "push 완료 (원격 변경을 합친 뒤)" "${out}"
  check "그룹 둘: 원격과 같아짐" "$(git -C "${three}" rev-parse HEAD)" "$(git -C "${remote}" rev-parse HEAD)"
  check "그룹 둘: 다른 그룹 설정도 미커밋 변경 없음" "" "$(git -C "${three}" status --porcelain -- grpA/.gitignore grpA/tasks/CLAUDE.md grpB/.gitignore grpB/tasks/CLAUDE.md)"

  # 둘째 장비: 같은 설정이 미커밋인데 notes 가 원격과 충돌 → 멈추고, 설정 파일은 되돌리기 전 내용으로 남는다
  for group in grpA grpB; do
    runTs "${two}/${group}" upgrade >/dev/null 2>&1
  done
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
  checkContains "done → commit: 링크 파일이 archive 로 함께" "archive/L-1/.statusline-link" "$(git -C "${ws}" ls-files)"
  rc="$(runTs "${ws}" statusline-link L-1 "https://example.com/browse/PROJ-123" >/dev/null 2>&1; echo $?)"
  check "statusline-link: archive 로 옮긴 태스크 → 오류" "1" "${rc}"
}

# ---------------------------------------------------------------- handoff (다른 장비로 옮기기)
# 원격은 모두 sandbox 안의 file:// 저장소. 떠나는 쪽 · 도착 쪽 워크스페이스는 루트 · 홈 경로가 다르다

readonly HO="${SANDBOX}/handoff"

# 전역 git 설정 (서명 등) 에 걸리지 않게 시험 전용 설정만 쓴다. handoff 시험이 마지막이라 export 가 앞 시험에 닿지 않는다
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

testCombined
testSkip
testLocations
testNoEvaluation
testReadOnly
testDisabled
testBrokenEnvironment
testSpeed
testCommit
testCommitEdges
testArchiveSubdirs
testTaskDocs
testTaskDocsDir
testDocsRemoteMerge
testDocsRemoteMergeGroups
testStatuslineLink
testIntakeModel
testIntakePermission
testIntakeCloseWindow
hoGitConfig
testDoneBranch
testHandoffRoundTrip
testHandoffSameMachine
testHandoffPushFail
testHandoffBlocked
testHandoffArrivalStops
testHandoffSecrets
testHandoffCommands
rm -f "${DECLARED}"

echo
echo "검사 ${checks}건 · 실패 ${failures}건"
[[ "${failures}" -eq 0 ]]
