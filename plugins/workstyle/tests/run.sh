#!/usr/bin/env bash
#
# workstyle 시험 — 규칙 복사 훅 (격리한 설정 폴더 · 가짜 설치본으로 hooks/install-rules.sh), 결정 질문 기록 (tests/test_decide.py) · 검사 (tests/test_check_question.py), Fable 쉼 자동 켜기 (tests/test_fable_pause.py), boost 알림 (tests/test_announce_boost.py), 안전 확인창 대신 거부 (tests/test_safety_prompt.py), 진행표 명령 · 기다림 검사 (tests/test_work_board.py), 맡기기 알림 (tests/test_delegate_reminder.py), 안전 훅 실행기 확인 (가짜 설정 폴더 · PATH 로 hooks/require-safety-runtime.sh), 화면 대조 스크립트 (tests/test_check_result.py · test_figma_read.py · test_measure.py), 요구 대조 스크립트 (tests/test_check_requirements.py), ${CLAUDE_PLUGIN_ROOT} 로 가리킨 경로의 실재.
#
#   bash tests/run.sh

set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly HOOK="${PLUGIN_ROOT}/hooks/install-rules.sh"

# mktemp 이 실패하면 cd "" 가 지금 폴더에 남아 정리 단계가 저장소를 지운다 — 빈 값이면 바로 멈춘다
readonly WORK="$(tmpDir="$(mktemp -d)" && [[ -n "${tmpDir}" ]] && cd "${tmpDir}" && pwd -P)"
[[ -n "${WORK}" ]] || { echo "임시 폴더를 만들지 못했다 (mktemp)" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT

passed=0
failed=0
RC=0
OUT=""

ok() {
  passed=$((passed + 1))
  echo "ok   $1"
}

fail() {
  failed=$((failed + 1))
  echo "FAIL $1 — $2"
}

# 조건 바로 뒤에 부른다: [[ … ]]; check "<이름>" — 직전 명령의 종료 코드로 판정한다
check() {
  local status=$?

  if (( status == 0 )); then
    ok "$1"
  else
    fail "$1" "조건이 거짓"
  fi
}

# makeCase <이름> — 설정 폴더와 설치본 (플러그인 사본) 을 만들고 CONFIG · INSTALL 을 채운다. 설치 기록은 INSTALL 을 가리킨다
makeCase() {
  CONFIG="${WORK}/$1/config"
  INSTALL="${CONFIG}/plugins/cache/mk/workstyle/abc123"

  mkdir -p "${INSTALL}"
  cp -R "${PLUGIN_ROOT}/hooks" "${PLUGIN_ROOT}/rules" "${INSTALL}/"
  writeInstalled "${INSTALL}"
}

writeInstalled() {
  jq -n --arg path "$1" '{version: 2, plugins: {"workstyle@mk": [{scope: "user", installPath: $path}], "other@mk": [{installPath: "/nowhere"}]}}' \
    >"${CONFIG}/plugins/installed_plugins.json"
}

# runHook <플러그인 폴더> [환경 변수=값 …] — 훅을 그 플러그인 폴더의 것으로 돌린다
runHook() {
  local root="$1"
  shift

  OUT=$(env -i PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" HOME="${WORK}/home" CLAUDE_CONFIG_DIR="${CONFIG}" CLAUDE_PLUGIN_ROOT="${root}" "$@" \
    bash "${root}/hooks/install-rules.sh" 2>&1)
  RC=$?
}

sameAsSource() {
  diff -rq -x ".managed-by-workstyle" "${PLUGIN_ROOT}/rules" "$1" >/dev/null
}

noStaging() {
  ! compgen -G "${CONFIG}/.workstyle-rules*" >/dev/null
}

# 1. 처음 — 대상이 없으면 복사하고 표시 파일을 둔다
makeCase first
runHook "${INSTALL}"
TARGET="${CONFIG}/rules/workstyle"
[[ ${RC} -eq 0 ]]; check "처음: 종료 코드 0"
[[ -f "${TARGET}/core.md" ]]; check "처음: core.md 복사"
sameAsSource "${TARGET}"; check "처음: 내용이 rules/ 와 같음"
[[ -f "${TARGET}/.managed-by-workstyle" ]]; check "처음: 표시 파일"
noStaging; check "처음: 임시 폴더가 남지 않음"
[[ -z "${OUT}" ]]; check "처음: 알림 없음"

# 2. 같으면 아무것도 하지 않는다 (폴더를 바꿔 끼우지 않음)
inodeBefore=$(stat -f %i "${TARGET}")
runHook "${INSTALL}"
[[ "$(stat -f %i "${TARGET}")" == "${inodeBefore}" ]]; check "같음: 폴더를 그대로 둠"

# 3. 다르면 통째로 바꿔 끼운다 — rules/ 에서 지운 파일도 사라지고 고친 사본은 되돌아간다
echo "옛 규칙" >"${TARGET}/old.md"
echo "손으로 고침" >>"${TARGET}/core.md"
runHook "${INSTALL}"
[[ ! -e "${TARGET}/old.md" ]]; check "다름: 지운 파일이 사라짐"
sameAsSource "${TARGET}"; check "다름: 내용을 맞춤"
noStaging; check "다름: 임시 폴더가 남지 않음"

# 4. 옛 판 — 설치 기록이 다른 폴더를 가리키면 아무것도 바꾸지 않는다
makeCase stale
OLD="${CONFIG}/plugins/cache/mk/workstyle/old999"
cp -R "${INSTALL}" "${OLD}"
echo "옛 판 규칙" >"${OLD}/rules/core.md"
runHook "${OLD}"
[[ ! -e "${CONFIG}/rules/workstyle" ]]; check "옛 판: 복사하지 않음"
runHook "${INSTALL}"
echo "옛 판 규칙" >"${OLD}/rules/core.md"
runHook "${OLD}"
sameAsSource "${CONFIG}/rules/workstyle"; check "옛 판: 지금 규칙을 덮어쓰지 않음"

# 5. 판별 실패 — 설치 기록이 없거나 깨졌거나 workstyle 기록이 없으면 복사한다
makeCase noinstalled
rm "${CONFIG}/plugins/installed_plugins.json"
runHook "${INSTALL}"
[[ -f "${CONFIG}/rules/workstyle/core.md" ]]; check "기록 없음: 복사"

makeCase broken
echo "{" >"${CONFIG}/plugins/installed_plugins.json"
runHook "${INSTALL}"
[[ -f "${CONFIG}/rules/workstyle/core.md" ]]; check "기록 깨짐: 복사"

makeCase noentry
echo '{"version": 2, "plugins": {"other@mk": [{"installPath": "/nowhere"}]}}' >"${CONFIG}/plugins/installed_plugins.json"
runHook "${INSTALL}"
[[ -f "${CONFIG}/rules/workstyle/core.md" ]]; check "workstyle 기록 없음: 복사"

# 6. 설치 기록의 경로가 심링크를 거쳐도 같은 폴더로 본다
makeCase linked
ln -s "${INSTALL}" "${CONFIG}/linked-install"
writeInstalled "${CONFIG}/linked-install"
runHook "${INSTALL}"
[[ -f "${CONFIG}/rules/workstyle/core.md" ]]; check "기록 경로가 링크: 복사"

# 7. 대상이 심링크면 건드리지 않고 알린다 (끊겼으면 그 사실도)
makeCase symlink
mkdir -p "${CONFIG}/rules" "${WORK}/symlink/checkout"
echo "체크아웃 규칙" >"${WORK}/symlink/checkout/core.md"
ln -s "${WORK}/symlink/checkout" "${CONFIG}/rules/workstyle"
runHook "${INSTALL}"
[[ -L "${CONFIG}/rules/workstyle" && "$(cat "${WORK}/symlink/checkout/core.md")" == "체크아웃 규칙" ]]; check "심링크: 그대로"
[[ "${OUT}" == *"심링크다"* && "${OUT}" != *"끊긴"* ]]; check "심링크: 알림"
rm -rf "${WORK}/symlink/checkout"
runHook "${INSTALL}"
[[ "${OUT}" == *"끊긴 심링크"* ]]; check "끊긴 심링크: 알림"
[[ ${RC} -eq 0 ]]; check "끊긴 심링크: 종료 코드 0"

# 8. 표시 없는 폴더는 건드리지 않고 알린다
makeCase foreign
mkdir -p "${CONFIG}/rules/workstyle"
echo "남의 규칙" >"${CONFIG}/rules/workstyle/mine.md"
runHook "${INSTALL}"
[[ -f "${CONFIG}/rules/workstyle/mine.md" && ! -e "${CONFIG}/rules/workstyle/core.md" ]]; check "표시 없는 폴더: 그대로"
[[ "${OUT}" == *"사본이 아니다"* ]]; check "표시 없는 폴더: 알림"

# 9. 동시 실행 — 잠금을 잡은 훅 하나만 바꿔 끼우고, 대상 안에 임시 · 옛 폴더가 남지 않는다
makeCase concurrent
runHook "${INSTALL}"
TARGET="${CONFIG}/rules/workstyle"
nested=0

for round in $(seq 1 20); do
  echo "옛 규칙 ${round}" >>"${TARGET}/core.md"
  pids=()

  for i in 1 2 3 4 5 6; do
    env -i PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" HOME="${WORK}/home" CLAUDE_CONFIG_DIR="${CONFIG}" CLAUDE_PLUGIN_ROOT="${INSTALL}" \
      bash "${INSTALL}/hooks/install-rules.sh" >/dev/null 2>&1 &
    pids+=($!)
  done

  wait "${pids[@]}"
  compgen -G "${TARGET}/.workstyle-rules*" >/dev/null && nested=$((nested + 1))
done

(( nested == 0 )); check "동시 실행: 대상 안에 임시 · 옛 폴더 없음"
sameAsSource "${TARGET}"; check "동시 실행: 내용을 맞춤"
[[ ! -e "${CONFIG}/.workstyle-rules.lock" ]]; check "동시 실행: 잠금이 남지 않음"

# 10. 죽은 훅이 남긴 오래된 잠금은 치우고 진행한다. 새 잠금이면 넘어간다
makeCase stalelock
mkdir "${CONFIG}/.workstyle-rules.lock"
runHook "${INSTALL}"
[[ ! -e "${CONFIG}/rules/workstyle" ]]; check "새 잠금: 넘어감"
touch -t 202001010000 "${CONFIG}/.workstyle-rules.lock"
runHook "${INSTALL}"
[[ -f "${CONFIG}/rules/workstyle/core.md" && ! -e "${CONFIG}/.workstyle-rules.lock" ]]; check "오래된 잠금: 치우고 복사"

# 11. 설정 폴더 기본값 — CLAUDE_CONFIG_DIR 이 없으면 ~/.claude 에 놓는다 (CLAUDE_PLUGIN_ROOT 없이 직접 실행)
mkdir -p "${WORK}/default/home"
OUT=$(env -i PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" HOME="${WORK}/default/home" bash "${HOOK}" 2>&1)
RC=$?
[[ ${RC} -eq 0 && -f "${WORK}/default/home/.claude/rules/workstyle/core.md" ]]; check "기본 설정 폴더: ~/.claude/rules/workstyle"

# 12. 규칙 파일 크기 (core.md 는 19,000바이트 이하 — 줄 수로 재면 있는 줄 끝에 붙여 길어진다. coding-style.md 30줄 · answer-format.md 40줄 이하) 와 실리는 조건 (paths 머리)
[[ $(wc -c <"${PLUGIN_ROOT}/rules/core.md") -le 19000 ]]; check "core.md 19,000바이트 이하"
[[ $(wc -l <"${PLUGIN_ROOT}/rules/coding-style.md") -le 30 ]]; check "coding-style.md 30줄 이하"
[[ "$(head -2 "${PLUGIN_ROOT}/rules/coding-style.md")" == $'---\npaths:' ]]; check "coding-style.md 에 paths 머리"
[[ $(wc -l <"${PLUGIN_ROOT}/rules/answer-format.md") -le 40 ]]; check "answer-format.md 40줄 이하"
[[ "$(head -1 "${PLUGIN_ROOT}/rules/answer-format.md")" != '---' ]]; check "answer-format.md 에 paths 머리 없음 (늘 실림)"

# 13. 결정 질문 기록 훅 · 리포트 · 조건 틀 (합성 데이터, tests/test_decide.py)
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_decide.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "결정 기록: $(tail -3 <<<"${OUT}" | grep -m1 '^Ran')" || fail "결정 기록" "${OUT}"
else
  fail "결정 기록" "python3 없음"
fi
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_check_question.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "결정 질문 검사: $(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")" || fail "결정 질문 검사" "${OUT}"
else
  fail "결정 질문 검사" "python3 없음"
fi
[[ -x "${PLUGIN_ROOT}/bin/decide-report" && -x "${PLUGIN_ROOT}/hooks/record-decision.sh" ]]; check "결정 기록: 실행 권한"
jq -e '.hooks.PreToolUse[0].matcher == "AskUserQuestion" and .hooks.PostToolUse[0].matcher == "AskUserQuestion" and (.hooks.UserPromptSubmit | length) == 1' \
  "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "결정 기록: hooks.json 등록"

# 14. Fable 쉼 자동 켜기 훅 (합성 대화 기록, tests/test_fable_pause.py)
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_fable_pause.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "Fable 쉼: $(tail -3 <<<"${OUT}" | grep -m1 '^Ran')" || fail "Fable 쉼" "${OUT}"
else
  fail "Fable 쉼" "python3 없음"
fi
[[ -x "${PLUGIN_ROOT}/hooks/fable-pause-on-limit.sh" ]]; check "Fable 쉼: 실행 권한"
jq -e '.hooks.StopFailure[0].matcher == "rate_limit|billing_error"' "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "Fable 쉼: hooks.json 등록"

# 15. 안전 훅 실행기 확인 — cc-safety-net 이 켜져 있는데 node 를 못 찾을 때만 막는다
SAFETY_HOOK="${PLUGIN_ROOT}/hooks/require-safety-runtime.sh"
NODE_BIN="${WORK}/safety/node-bin"
mkdir -p "${NODE_BIN}"
printf '#!/bin/sh\nexit 0\n' >"${NODE_BIN}/node"
chmod +x "${NODE_BIN}/node"

# makeSafetyCase <이름> [settings.json 내용] — 설정 폴더를 만들고 SAFETY_CONFIG 를 채운다. 내용을 주지 않으면 settings.json 을 두지 않는다
makeSafetyCase() {
  SAFETY_CONFIG="${WORK}/safety/$1"

  mkdir -p "${SAFETY_CONFIG}"
  (( $# < 2 )) || printf '%s\n' "$2" >"${SAFETY_CONFIG}/settings.json"
}

# runSafetyHook <PATH> — 훅을 /bin/sh 로 돌려 종료 코드 RC, stdout 은 OUT, stderr 는 ERR 에 담는다
runSafetyHook() {
  env -i PATH="$1" HOME="${WORK}/home" CLAUDE_CONFIG_DIR="${SAFETY_CONFIG}" CLAUDE_PLUGIN_ROOT="${PLUGIN_ROOT}" \
    /bin/sh "${SAFETY_HOOK}" </dev/null >"${WORK}/safety/out" 2>"${WORK}/safety/err"
  RC=$?
  OUT=$(cat "${WORK}/safety/out")
  ERR=$(cat "${WORK}/safety/err")
}

readonly SAFETY_ON='{
  "enabledPlugins": {
    "workstyle@mk": true,
    "cc-safety-net@mk": true
  }
}'

makeSafetyCase on "${SAFETY_ON}"
runSafetyHook "/usr/bin:/bin"
[[ ${RC} -eq 2 && -z "${OUT}" ]]; check "안전 훅: 켜짐 · node 없음 → 종료 코드 2"
[[ "${ERR}" == *"node 를 찾지 못해"* && "${ERR}" == *"PATH 앞부분: /usr/bin:/bin"* && "${ERR}" == *"다시 열거나"* ]]; check "안전 훅: 켜짐 · node 없음 → stderr 에 이유 · PATH · 해결"
runSafetyHook "${NODE_BIN}:/usr/bin:/bin"
[[ ${RC} -eq 0 && -z "${OUT}" && -z "${ERR}" ]]; check "안전 훅: 켜짐 · node 있음 → 통과 · 출력 없음"
runSafetyHook ""
[[ ${RC} -eq 2 && "${ERR}" == *"PATH 앞부분: (비어 있음)"* ]]; check "안전 훅: 켜짐 · PATH 비어 있음 → 종료 코드 2"
runSafetyHook "/a:/b:/c:/d:/e:/f:/g"
[[ "${ERR}" == *"PATH 앞부분: /a:/b:/c:/d:/e:…"* ]]; check "안전 훅: PATH 는 앞 5개만"

makeSafetyCase absent '{"enabledPlugins": {"workstyle@mk": true}}'
runSafetyHook "/usr/bin:/bin"
[[ ${RC} -eq 0 && -z "${OUT}" && -z "${ERR}" ]]; check "안전 훅: settings 에 cc-safety-net 없음 → 통과"

makeSafetyCase off '{"enabledPlugins":{"cc-safety-net@mk":false,"other@mk":true}}'
runSafetyHook "/usr/bin:/bin"
[[ ${RC} -eq 0 && -z "${ERR}" ]]; check "안전 훅: 꺼짐 (한 줄 JSON, 다른 키가 true) → 통과"

makeSafetyCase nosettings
runSafetyHook "/usr/bin:/bin"
[[ ${RC} -eq 0 && -z "${OUT}" && -z "${ERR}" ]]; check "안전 훅: settings.json 없음 → 통과"

[[ -x "${SAFETY_HOOK}" ]]; check "안전 훅: 실행 권한"
jq -e '.hooks.PreToolUse | map(select(has("matcher") | not) | .hooks[] | select(.command == "/bin/sh \"${CLAUDE_PLUGIN_ROOT}/hooks/require-safety-runtime.sh\"" and .timeout == 5)) | length == 1' \
  "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "안전 훅: hooks.json 등록 (모든 도구, /bin/sh)"

# 16. boost 알림 훅 (합성 훅 입력, tests/test_announce_boost.py)
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_announce_boost.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "boost 알림: $(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")" || fail "boost 알림" "${OUT}"
else
  fail "boost 알림" "python3 없음"
fi
[[ -x "${PLUGIN_ROOT}/hooks/announce-boost.sh" ]]; check "boost 알림: 실행 권한"
jq -e '[.hooks.SessionStart, .hooks.UserPromptSubmit] | all(map(select(has("matcher") | not) | .hooks[] | select(.command | endswith("/hooks/announce-boost.sh\""))) | length == 1)' \
  "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "boost 알림: hooks.json 등록 (SessionStart · UserPromptSubmit)"

# 17. 화면 대조 스크립트 — 결과표 검사 · Figma 복사 데이터 풀기 (node) · 화면 값 재기 (Chrome). 도구가 없는 시험은 건너뛰고 알린다
for suite in "결과표 검사:test_check_result.py" "Figma 복사 데이터 풀기:test_figma_read.py" "화면 값 재기:test_measure.py" "Figma 스냅샷:test_figma_snapshot.py" "Figma 스냅샷 읽기:test_figma_snapshot_read.py"; do
  name="${suite%%:*}"
  OUT=$(python3 "${PLUGIN_ROOT}/tests/${suite#*:}" -v 2>&1)
  RC=$?
  skipped=$(sed -n "s/.*skipped '\(.*\)'$/\1/p" <<<"${OUT}" | sort -u | paste -sd ',' -)
  count="$(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")"

  if [[ ${RC} -ne 0 ]]; then
    fail "${name}" "${OUT}"
  elif [[ -n "${skipped}" ]]; then
    echo "건너뜀 ${name} — ${skipped} (${count})"
  else
    ok "${name}: ${count}"
  fi
done

for script in check-result figma-read figma-snapshot check-requirements; do
  compgen -G "${PLUGIN_ROOT}/skills/*/scripts/${script}" >/dev/null && [[ -x "$(compgen -G "${PLUGIN_ROOT}/skills/*/scripts/${script}")" ]]; check "${script}: 실행 권한"
done

# 18. ${CLAUDE_PLUGIN_ROOT} 로 가리킨 경로 — 다른 스킬의 자료는 상대 링크가 아니라 이 변수로 가리켜 verify.sh 의 링크 검사가 보지 못한다
# missingPluginPaths <플러그인 폴더> — skills · agents · hooks 가 가리킨 경로 중 없는 것을 한 줄씩 낸다
missingPluginPaths() {
  local root="$1"
  local target

  grep -rIhoE '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9._/-]+' "${root}/skills" "${root}/agents" "${root}/hooks" | sort -u | while read -r target; do
    [[ -e "${root}/${target#*/}" ]] || echo "${target}"
  done
}

POINTED="${WORK}/pointed"
mkdir -p "${POINTED}/skills/sample" "${POINTED}/agents" "${POINTED}/hooks"
echo '`${CLAUDE_PLUGIN_ROOT}/skills/sample/SKILL.md` · `${CLAUDE_PLUGIN_ROOT}/skills/sample/none.md`' >"${POINTED}/skills/sample/SKILL.md"
[[ "$(missingPluginPaths "${POINTED}")" == '${CLAUDE_PLUGIN_ROOT}/skills/sample/none.md' ]]; check "가리킨 경로: 없는 것만 잡음"

OUT=$(missingPluginPaths "${PLUGIN_ROOT}")
[[ -z "${OUT}" ]] && ok "가리킨 경로: 모두 있음" || fail "가리킨 경로" "없음: ${OUT}"

# 19. 요구 대조 스크립트 — 기준 목록 · 대조 기록 검사와 비교표 (지어낸 자료, tests/test_check_requirements.py)
OUT=$(python3 "${PLUGIN_ROOT}/tests/test_check_requirements.py" 2>&1)
RC=$?
[[ ${RC} -eq 0 ]] && ok "요구 대조: $(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")" || fail "요구 대조" "${OUT}"

# 20. 안전 확인창 대신 거부 · 알림 훅 (합성 훅 입력, tests/test_safety_prompt.py)
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_safety_prompt.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "안전 확인창: $(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")" || fail "안전 확인창" "${OUT}"
else
  fail "안전 확인창" "python3 없음"
fi
[[ -x "${PLUGIN_ROOT}/hooks/safety-prompt.sh" ]]; check "안전 확인창: 실행 권한"
jq -e '(.hooks.PermissionRequest | length == 1 and .[0].matcher == "Bash" and (.[0].hooks[0].command | endswith("/hooks/safety-prompt.sh\" request")))
  and ([.hooks.SessionStart[].hooks[] | select(.command | endswith("/hooks/safety-prompt.sh\" announce"))] | length == 1)' \
  "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "안전 확인창: hooks.json 등록 (PermissionRequest 의 Bash · SessionStart)"

# 21. 진행표 명령 · 기다림 검사 훅 (임시 폴더와 합성 훅 입력, tests/test_work_board.py)
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_work_board.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "진행표: $(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")" || fail "진행표" "${OUT}"
else
  fail "진행표" "python3 없음"
fi
[[ -x "${PLUGIN_ROOT}/bin/board" && -x "${PLUGIN_ROOT}/hooks/work-board.sh" ]]; check "진행표: 실행 권한"
jq -e '([.hooks.Stop[].hooks[] | select(.command | endswith("/hooks/work-board.sh\" stop"))] | length == 1)
  and ([.hooks.SessionStart[].hooks[] | select(.command | endswith("/hooks/work-board.sh\" start"))] | length == 1)' \
  "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "진행표: hooks.json 등록 (Stop · SessionStart)"

# 22. 맡기기 알림 훅 (합성 훅 입력, tests/test_delegate_reminder.py)
if command -v python3 >/dev/null 2>&1; then
  OUT=$(python3 "${PLUGIN_ROOT}/tests/test_delegate_reminder.py" 2>&1)
  RC=$?
  [[ ${RC} -eq 0 ]] && ok "맡기기 알림: $(grep -m1 '^Ran' <<<"${OUT}"), $(tail -1 <<<"${OUT}")" || fail "맡기기 알림" "${OUT}"
else
  fail "맡기기 알림" "python3 없음"
fi
[[ -x "${PLUGIN_ROOT}/hooks/delegate-reminder.sh" ]]; check "맡기기 알림: 실행 권한"
jq -e '[.hooks.PostToolBatch[].hooks[] | select(.command | endswith("/hooks/delegate-reminder.sh\""))] | length == 1' \
  "${PLUGIN_ROOT}/hooks/hooks.json" >/dev/null; check "맡기기 알림: hooks.json 등록 (PostToolBatch)"

echo
echo "통과 ${passed} · 실패 ${failed}"
(( failed == 0 ))
