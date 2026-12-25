#!/usr/bin/env bash
# 기다림 검사 · 진행표 알림 훅 입구 — work_board.py 를 부른다 (Stop, SessionStart).
#
#   bash work-board.sh stop|start   (stdin 은 훅 입력 JSON)
#
# 언제나 종료 코드 0. 출력은 stop 의 막기 응답과 start 의 알림 한 줄 (JSON) 뿐이고, 실패하면 출력 없이 통과한다.
#   - stop 은 이 세션에 이어진 진행표가 없으면 (이음 파일 없음) python 을 띄우지 않고 끝낸다. CLAUDE_BOARD_CHECK=off 여도 같다
#   - python3 이 없거나, macOS 개발 도구 없이 /usr/bin/python3 껍데기만 있으면 (부르면 설치 창이 뜬다) 건너뛴다
set -uo pipefail

readonly EVENT="${1:-}"
readonly SESSION_ID="${CLAUDE_CODE_SESSION_ID:-}"
readonly BOARDS_DIR="${XDG_STATE_HOME:-${HOME:-}/.local/state}/claude/boards"

pythonUsable() {
  local python

  python="$(command -v python3 2>/dev/null)" || return 1
  [[ "${python}" != "/usr/bin/python3" ]] && return 0
  [[ "$(uname -s)" != "Darwin" ]] && return 0
  xcode-select -p >/dev/null 2>&1
}

# 세션 ID 를 환경 변수로 받지 못하면 여기서 가리지 않고, 훅 입력을 읽는 python 에 맡긴다
hasNoBoard() {
  [[ -n "${SESSION_ID}" && ! -f "${BOARDS_DIR}/${SESSION_ID}" ]]
}

if [[ "${EVENT}" == "stop" ]]; then
  [[ "${CLAUDE_BOARD_CHECK:-}" != "off" ]] || exit 0
  [[ -d "${BOARDS_DIR}" ]] || exit 0
  ! hasNoBoard || exit 0
fi

pythonUsable || exit 0
readonly HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
# -B: 설치본 폴더에 __pycache__ 를 만들지 않는다
python3 -B "${HOOK_DIR}/work_board.py" "${EVENT}" 2>/dev/null
exit 0
