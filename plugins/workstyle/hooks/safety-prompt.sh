#!/usr/bin/env bash
# 안전 확인창 대신 거부 · 알림 훅 입구 — safety_prompt.py 를 부른다 (PermissionRequest 의 Bash, SessionStart).
#
#   bash safety-prompt.sh request|announce   (stdin 은 훅 입력 JSON)
#
# 언제나 종료 코드 0. 출력은 request 의 거부 응답과 announce 의 알림 한 줄 (JSON) 뿐이고, 실패하면 출력이 없어 확인창이 평소처럼 뜬다.
#   - python3 이 없거나, macOS 개발 도구 없이 /usr/bin/python3 껍데기만 있으면 (부르면 설치 창이 뜬다) 건너뛴다
#   - announce 는 CLAUDE_HARNESS_HOME 이 없으면 python 을 띄우지 않고 끝낸다
set -uo pipefail

readonly EVENT="${1:-}"
readonly HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"

pythonUsable() {
  local python

  python="$(command -v python3 2>/dev/null)" || return 1
  [[ "${python}" != "/usr/bin/python3" ]] && return 0
  [[ "$(uname -s)" != "Darwin" ]] && return 0
  xcode-select -p >/dev/null 2>&1
}

if [[ "${EVENT}" == "announce" && -z "${CLAUDE_HARNESS_HOME:-}" ]]; then
  exit 0
fi

pythonUsable || exit 0
# -B: 설치본 폴더에 __pycache__ 를 만들지 않는다
python3 -B "${HOOK_DIR}/safety_prompt.py" "${EVENT}" 2>/dev/null
exit 0
