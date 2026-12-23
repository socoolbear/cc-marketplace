#!/usr/bin/env bash
# 결정 질문 검사 · 기록 훅 입구 — record_decision.py 를 부른다 (PreToolUse · PostToolUse 의 AskUserQuestion, UserPromptSubmit).
#
#   bash record-decision.sh pre|post|prompt   (stdin 은 훅 입력 JSON)
#
# 언제나 종료 코드 0. 출력은 pre 가 근거 없는 ⑤ · ⑥ 질문을 한 번 돌려보낼 때의 거절 응답 (JSON) 뿐이고, 실패하면 통과한다. git · 네트워크는 쓰지 않는다.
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
# -B: 설치본 폴더에 __pycache__ 를 만들지 않는다
python3 -B "${HOOK_DIR}/record_decision.py" "${EVENT}" 2>/dev/null
exit 0
