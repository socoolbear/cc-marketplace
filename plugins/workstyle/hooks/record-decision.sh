#!/usr/bin/env bash
# 결정 질문 기록 훅 입구 — record_decision.py 를 부른다 (PreToolUse · PostToolUse 의 AskUserQuestion, UserPromptSubmit).
#
#   bash record-decision.sh pre|post|prompt   (stdin 은 훅 입력 JSON)
#
# 막지 않는다: 언제나 종료 코드 0, 아무것도 출력하지 않는다. git · 네트워크는 쓰지 않는다.
#   - python3 이 없거나, macOS 개발 도구 없이 /usr/bin/python3 껍데기만 있으면 (부르면 설치 창이 뜬다) 건너뛴다
#   - prompt 는 모든 입력마다 불리므로, 답을 기다리는 질문 (pending) 이 하나도 없으면 python 을 띄우지 않고 끝낸다
set -uo pipefail

readonly EVENT="${1:-}"
readonly HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
readonly STATE_DIR="${DECIDE_STATE_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/decide}"

pythonUsable() {
  local python

  python="$(command -v python3 2>/dev/null)" || return 1
  [[ "${python}" != "/usr/bin/python3" ]] && return 0
  [[ "$(uname -s)" != "Darwin" ]] && return 0
  xcode-select -p >/dev/null 2>&1
}

if [[ "${EVENT}" == "prompt" ]] && ! compgen -G "${STATE_DIR}/pending/*/*.json" >/dev/null; then
  exit 0
fi

pythonUsable || exit 0
python3 "${HOOK_DIR}/record_decision.py" "${EVENT}" >/dev/null 2>&1
exit 0
