#!/usr/bin/env bash
# Fable 쉼 자동 켜기 훅 입구 — fable_pause_on_limit.py 를 부른다 (StopFailure 의 rate_limit · billing_error).
#
#   bash fable-pause-on-limit.sh   (stdin 은 훅 입력 JSON)
#
# Fable 세션의 턴이 한도 오류로 끝나면 Fable 쉼 스위치 파일을 켜, 그 뒤 새로 띄우는 세션이 Opus 로 뜨게 한다.
# 막지 않는다: StopFailure 는 출력 · 종료 코드를 무시하지만, 언제나 종료 코드 0 · 출력 없음으로 둔다.
#   - python3 이 없거나, macOS 개발 도구 없이 /usr/bin/python3 껍데기만 있으면 (부르면 설치 창이 뜬다) 건너뛴다
set -uo pipefail

readonly HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"

pythonUsable() {
  local python

  python="$(command -v python3 2>/dev/null)" || return 1
  [[ "${python}" != "/usr/bin/python3" ]] && return 0
  [[ "$(uname -s)" != "Darwin" ]] && return 0
  xcode-select -p >/dev/null 2>&1
}

pythonUsable || exit 0
python3 "${HOOK_DIR}/fable_pause_on_limit.py" >/dev/null 2>&1
exit 0
