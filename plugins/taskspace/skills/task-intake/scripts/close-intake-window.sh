#!/usr/bin/env bash
# task-intake 를 부른 인테이크 창 (tmux window) 을 태스크 세션에 전달이 끝난 뒤 닫는다.
# 창을 닫으면 pane 의 셸도 끝나 탭까지 닫힌다 — 셸 exit 을 따로 하지 않는다.
#
# 닫는 조건 (모두 채워야 한다 — 하나라도 못 채우면 닫지 않고 이유 한 줄만 낸다):
#   1. tmux 안이다 ($TMUX · $TMUX_PANE 이 비어 있지 않다).
#   2. 이 pane 이 속한 window 의 pane 이 정확히 하나다 — 다른 작업을 함께 닫지 않는다.
#   3. $CLAUDE_CODE_SESSION_ID 가 있다.
#   4. 그 세션 transcript (<session_id>.jsonl) 를 ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects 아래 (maxdepth 2) 에서 찾는다.
#   5. jq 가 있다.
#   6. transcript 의 '실제 사용자 요청' 이 1개 이하 — 이 세션의 첫 요청일 때만 닫는다
#      (앞선 작업이 있는 메인·하위·이어받은 세션은 그대로 둔다).
#      실제 사용자 요청 = type=="user" · isMeta!=true · content 가 string 이거나 비어 있지 않은 text 블록을 가진 array.
#      tool_result 만 있는 array · 빈 text · isMeta 항목은 세지 않는다.
#
# 예약은 tmux 서버가 돌리므로 (run-shell -b) 이 창이 닫혀도 남는다. 기본 20초 뒤 닫아 그 사이 보고가 화면에 남는다.
#
# 사용: close-intake-window.sh [--keep] [--delay <초>]
#   --keep · TASKSPACE_KEEP_INTAKE_WINDOW=1  → 닫지 않는다
#   --delay <초> · TASKSPACE_INTAKE_CLOSE_DELAY → 지연 (기본 20)
# stdout 한 줄: '인테이크 창은 <N>초 뒤 닫힙니다' / '인테이크 창은 그대로 둡니다 — <이유>'
# 사용법 오류만 exit 2, 그 밖에는 0.
set -uo pipefail

DEFAULT_DELAY=20
delay="${TASKSPACE_INTAKE_CLOSE_DELAY:-${DEFAULT_DELAY}}"
keep=0

usage() {
    echo "사용: close-intake-window.sh [--keep] [--delay <초>]" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keep)
            keep=1
            shift
            ;;
        --delay)
            [[ $# -ge 2 ]] || usage
            delay="$2"
            shift 2
            ;;
        *)
            echo "알 수 없는 인자: $1" >&2
            usage
            ;;
    esac
done

[[ "${delay}" =~ ^[0-9]+$ ]] || { echo "지연은 0 이상의 정수 (초) 여야 합니다: ${delay}" >&2; usage; }

skip() {
    echo "인테이크 창은 그대로 둡니다 — $1"
    exit 0
}

if [[ "${keep}" -eq 1 || "${TASKSPACE_KEEP_INTAKE_WINDOW:-}" == "1" ]]; then
    skip "닫지 말라고 지정됨"
fi

[[ -n "${TMUX:-}" && -n "${TMUX_PANE:-}" ]] || skip "tmux 안이 아님"

TMUX_BIN="${TMUX_PROGRAM:-}"
[[ -n "${TMUX_BIN}" ]] || TMUX_BIN="$(command -v tmux 2>/dev/null || true)"
[[ -n "${TMUX_BIN}" ]] || skip "tmux 실행 파일을 찾지 못함"

panes="$("${TMUX_BIN}" display -p -t "${TMUX_PANE}" '#{window_panes}' 2>/dev/null)"
[[ "${panes}" == "1" ]] || skip "이 창의 pane 이 ${panes:-?}개임 — 하나일 때만 닫습니다"

sessionId="${CLAUDE_CODE_SESSION_ID:-}"
[[ -n "${sessionId}" ]] || skip "CLAUDE_CODE_SESSION_ID 가 없음"

command -v jq >/dev/null 2>&1 || skip "jq 가 없음"

configDir="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
projectsDir="${configDir}/projects"
transcript=""
if [[ -d "${projectsDir}" ]]; then
    transcript="$(find "${projectsDir}" -maxdepth 2 -type f -name "${sessionId}.jsonl" 2>/dev/null | head -n 1)"
fi
[[ -n "${transcript}" ]] || skip "이 세션의 대화 기록 (${sessionId}.jsonl) 을 찾지 못함"

# 실제 사용자 요청 수 — 2개에서 끊는다 (큰 transcript 에서 빨리 끝내려고 head 로 끊는다).
# head 가 먼저 닫혀 jq 가 SIGPIPE 로 끝날 수 있지만, 판정은 나온 출력의 개수만 본다 (종료코드는 보지 않는다).
requests="$(
    jq -r '
        select(.type == "user" and (.isMeta != true))
        | (.message.content // empty)
        | if type == "string" then
            (if length > 0 then 1 else empty end)
          elif type == "array" then
            (if ([.[] | select(type == "object" and .type == "text" and ((.text // "") | length) > 0)] | length) > 0 then 1 else empty end)
          else empty end
    ' "${transcript}" 2>/dev/null | head -n 2
)"
count="$(printf '%s\n' "${requests}" | grep -c .)"
[[ "${count}" -le 1 ]] || skip "이 세션에 앞선 요청이 있음 (실제 요청 ${count}개 이상)"

windowId="$("${TMUX_BIN}" display -p -t "${TMUX_PANE}" '#{window_id}' 2>/dev/null)"
[[ -n "${windowId}" ]] || skip "이 창의 window id 를 알지 못함"

# tmux 서버가 돌리므로 이 셸 · 창이 끝나도 예약은 남는다
schedule="sleep ${delay}; '${TMUX_BIN}' kill-window -t '${windowId}' >/dev/null 2>&1"
"${TMUX_BIN}" run-shell -b "${schedule}" >/dev/null 2>&1 || skip "tmux 에 닫기 예약을 넣지 못함"

echo "인테이크 창은 ${delay}초 뒤 닫힙니다"
