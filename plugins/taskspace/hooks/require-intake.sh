#!/usr/bin/env bash
# 태스크 열기 검사 훅 입구 (PreToolUse: Bash · Skill) — require_intake.py 를 부른다. stdin 은 훅 입력 JSON.
#
# 언제나 종료 코드 0. 막을 때만 거절 JSON 을 내고, 실패하면 출력 없이 통과한다.
#   - 모든 Bash 호출에 걸리므로 taskspace 라는 글자가 없으면 python 을 띄우지 않고 끝낸다
#   - python3 이 없거나, macOS 개발 도구 없이 /usr/bin/python3 껍데기만 있으면 (부르면 설치 창이 뜬다) 건너뛴다
set -uo pipefail

readonly INPUT="$(cat)"

pythonUsable() {
  local python

  python="$(command -v python3 2>/dev/null)" || return 1
  [[ "${python}" != "/usr/bin/python3" ]] && return 0
  [[ "$(uname -s)" != "Darwin" ]] && return 0
  xcode-select -p >/dev/null 2>&1
}

[[ "${INPUT}" == *taskspace* ]] || exit 0
pythonUsable || exit 0

printf '%s' "${INPUT}" | python3 "$(dirname "${BASH_SOURCE[0]}")/require_intake.py" 2>/dev/null
exit 0
