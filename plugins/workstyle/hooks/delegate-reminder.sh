#!/usr/bin/env bash
# 맡기기 알림 훅 입구 — delegate_reminder.py 를 부른다 (PostToolBatch).
#
#   bash delegate-reminder.sh   (stdin 은 훅 입력 JSON)
#
# 막지 않는다: 언제나 종료 코드 0. 출력은 알림 한 줄 (JSON) 뿐이고, 실패하면 출력 없이 통과한다.
#   - CLAUDE_DELEGATE_REMINDER=off 거나 하위 세션 (CHILD_SESSION_DEPTH 가 1 이상) 이면 python 을 띄우지 않고 끝낸다
#   - python3 이 없거나, macOS 개발 도구 없이 /usr/bin/python3 껍데기만 있으면 (부르면 설치 창이 뜬다) 건너뛴다
set -uo pipefail

pythonUsable() {
  local python

  python="$(command -v python3 2>/dev/null)" || return 1
  [[ "${python}" != "/usr/bin/python3" ]] && return 0
  [[ "$(uname -s)" != "Darwin" ]] && return 0
  xcode-select -p >/dev/null 2>&1
}

[[ "${CLAUDE_DELEGATE_REMINDER:-}" != "off" ]] || exit 0
[[ "${CHILD_SESSION_DEPTH:-0}" == "0" ]] || exit 0

pythonUsable || exit 0
readonly HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
# -B: 설치본 폴더에 __pycache__ 를 만들지 않는다
python3 -B "${HOOK_DIR}/delegate_reminder.py" 2>/dev/null
exit 0
