#!/usr/bin/env bash
# SessionStart 훅 — 이 플러그인의 rules/ 를 사용자 규칙 폴더 <설정 폴더>/rules/workstyle/ 로 복사한다.
#
# Claude Code 는 <설정 폴더>/rules/ 의 .md 를 모든 세션에 싣지만, 플러그인은 항상 실리는 지시를 직접 싣지 못한다. 그래서 복사만 훅이 맡는다.
#   - 이 훅의 플러그인 폴더가 지금 설치본이 아니다 (옛 판으로 떠 있던 세션) → 아무것도 하지 않는다. 판별을 못 하면 복사한다
#   - 대상이 심링크다 (규칙을 고치면서 바로 보려고 손으로 건 것) → 건드리지 않고 알린다
#   - 대상이 표시 파일 없는 폴더다 (이 훅이 만든 것이 아님)       → 건드리지 않고 알린다
#   - 내용이 다르다 → 설정 폴더 안 임시 폴더에 복사한 뒤 통째로 바꿔 끼운다 (rules/ 에서 지운 파일도 사라진다)
#   - 세션 여럿이 동시에 뜨면 잠금 폴더를 잡은 훅 하나만 판정 · 교체하고 나머지는 넘어간다
# 실패해도 세션을 막지 않는다. 규칙은 세션을 띄울 때 실리므로, 복사가 일어난 세션은 그 전 내용을 읽었을 수 있다.
set -uo pipefail

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)}"
readonly PLUGIN_ROOT
readonly CONFIG_DIR="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
readonly SOURCE_DIR="${PLUGIN_ROOT}/rules"
readonly TARGET_DIR="${WORKSTYLE_RULES_DIR:-${CONFIG_DIR}/rules/workstyle}"
readonly INSTALLED_FILE="${CONFIG_DIR}/plugins/installed_plugins.json"
readonly MARK=".managed-by-workstyle"
readonly LOCK_DIR="${CONFIG_DIR}/.workstyle-rules.lock"
readonly LOCK_STALE_MINUTES=5

notes=()

resolveDir() {
  (cd "$1" 2>/dev/null && pwd -P)
}

# 설치 기록의 workstyle@* installPath 중 하나가 이 플러그인 폴더면 참. 판별을 못 하면 (jq 없음 · 파일 없음 · 형식 바뀜 · 기록 없음) 참
isCurrentInstall() {
  command -v jq >/dev/null 2>&1 || return 0
  [[ -f "${INSTALLED_FILE}" ]] || return 0

  local paths

  paths=$(jq -r '.plugins | to_entries[] | select(.key | startswith("workstyle@")) | .value[] | .installPath' "${INSTALLED_FILE}" 2>/dev/null) || return 0
  [[ -n "${paths}" ]] || return 0

  local self installed path

  self=$(resolveDir "${PLUGIN_ROOT}") || return 0

  while IFS= read -r path; do
    installed=$(resolveDir "${path}") || continue
    [[ "${installed}" == "${self}" ]] && return 0
  done <<<"${paths}"

  return 1
}

# 임시 폴더는 rules/ 밖 (설정 폴더 바로 아래) 에 둔다 — rules/ 아래에 두면 그 사이에 뜬 세션이 반쪽 사본을 규칙으로 싣는다
installCopy() {
  local staging previous="${CONFIG_DIR}/.workstyle-rules-old.$$"

  mkdir -p "${CONFIG_DIR}" "$(dirname "${TARGET_DIR}")" || return 1
  staging=$(mktemp -d "${CONFIG_DIR}/.workstyle-rules.XXXXXX") || return 1
  [[ -n "${staging}" && -d "${staging}" ]] || return 1

  if ! cp -R "${SOURCE_DIR}/." "${staging}/"; then
    rm -rf "${staging}"
    return 1
  fi

  printf '%s\n' "workstyle 플러그인의 세션 시작 훅이 복사한 사본이다. 여기서 고친 내용은 다음 세션 시작 때 사라진다 — 규칙은 플러그인 저장소의 rules/ 에서 고친다." >"${staging}/${MARK}"

  if [[ -e "${TARGET_DIR}" ]] && ! mv "${TARGET_DIR}" "${previous}"; then
    rm -rf "${staging}"
    return 1
  fi

  if ! mv "${staging}" "${TARGET_DIR}"; then
    [[ -e "${previous}" ]] && mv "${previous}" "${TARGET_DIR}"
    rm -rf "${staging}"
    return 1
  fi

  rm -rf "${previous}"
}

# 잠금 폴더를 잡으면 참. 죽은 훅이 남긴 잠금 (LOCK_STALE_MINUTES 분 넘음) 은 지우고 한 번 더 잡는다
acquireLock() {
  mkdir -p "${CONFIG_DIR}" 2>/dev/null || return 1
  mkdir "${LOCK_DIR}" 2>/dev/null && return 0
  [[ -n "$(find "${LOCK_DIR}" -maxdepth 0 -mmin +"${LOCK_STALE_MINUTES}" 2>/dev/null)" ]] || return 1
  rmdir "${LOCK_DIR}" 2>/dev/null
  mkdir "${LOCK_DIR}" 2>/dev/null
}

[[ -d "${SOURCE_DIR}" ]] || exit 0
isCurrentInstall || exit 0
acquireLock || exit 0
trap 'rmdir "${LOCK_DIR}" 2>/dev/null' EXIT

if [[ -L "${TARGET_DIR}" ]]; then
  if [[ -e "${TARGET_DIR}" ]]; then
    notes+=("규칙 폴더 ${TARGET_DIR} 가 심링크다 — 링크 대상의 규칙이 실리고 플러그인 규칙으로 맞추지 않는다. 링크를 지우면 다음 세션 시작 때 사본이 놓인다")
  else
    notes+=("규칙 폴더 ${TARGET_DIR} 가 끊긴 심링크다 — 규칙이 실리지 않는다. 링크를 지우면 다음 세션 시작 때 사본이 놓인다")
  fi
elif [[ -e "${TARGET_DIR}" && ! -f "${TARGET_DIR}/${MARK}" ]]; then
  notes+=("규칙 폴더 ${TARGET_DIR} 가 workstyle 이 만든 사본이 아니다 — 그대로 두었다. 지우면 다음 세션 시작 때 사본이 놓인다")
elif ! diff -rq -x "${MARK}" "${SOURCE_DIR}" "${TARGET_DIR}" >/dev/null 2>&1; then
  installCopy || notes+=("규칙 폴더 ${TARGET_DIR} 에 workstyle 규칙을 복사하지 못했다 — 규칙이 옛 내용이거나 없다")
fi

(( ${#notes[@]} > 0 )) || exit 0

message=$(printf '[workstyle] %s\n' "${notes[@]}")

jq -n --arg msg "${message}" '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $msg}}' 2>/dev/null || printf '%s\n' "${message}"

exit 0
