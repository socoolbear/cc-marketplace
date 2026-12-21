#!/usr/bin/env bash
# 태스크 세션을 띄울 권한 플래그를 출력한다 — 인테이크 세션 (이 스크립트를 부른 claude) 의 실행 인자에서 권한 플래그만 골라 그대로 준다.
# sessions 플러그인 child-session 의 spawn.sh (find_parent_claude_pid · read_parent_permission_args) 와 같은 규칙 — 고칠 때 함께.
# 다른 플러그인의 스크립트는 부를 수 없어 규칙을 옮겨 쓴다.
#
# 사용: session-permission.sh [--pid <n>]
#   --pid 를 주면 그 프로세스만 본다 (조상을 찾지 않는다). 없으면 $CLAUDE_PID (살아 있으면) → 조상 프로세스에서 이름이 claude 인 것 (20단계까지).
# stdout 한 줄: 첫 지시 앞의 -- 전까지 나온 --dangerously-skip-permissions · --allow-dangerously-skip-permissions ·
#   --permission-mode <값> · --permission-mode=<값>. <값> 은 영문자만 받는다 (명령에 따옴표 없이 들어간다) — 아니면 버리고 stderr 에 알린다.
# stderr 한 줄: '권한: bypass | <모드> | settings 기본값 — 인테이크 세션 (PID n) 실행 인자에서 읽음'
# 판별에 실패하면 (claude 를 못 찾음 · ps 실패) stdout 을 비운다 — 태스크 세션은 settings 기본 모드로 뜬다.
# 판별 실패가 보안 경계를 넓히지 않게 bypass 로 떨어뜨리지 않는다. 종료 코드는 늘 0.
set -euo pipefail

readonly MAX_ANCESTORS=20
readonly MODE_PATTERN='^[A-Za-z]+$'

flags=()
mode=""

# 인테이크 세션의 claude PID — Claude Code 가 도구 셸에 주는 $CLAUDE_PID, 없으면 조상 프로세스에서 이름이 claude 인 것
findIntakeClaudePid() {
    local pid="${CLAUDE_PID:-}"
    local depth=0

    if [[ -n "${pid}" ]] && ps -p "${pid}" >/dev/null 2>&1; then
        printf '%s' "${pid}"
        return
    fi

    pid="${PPID}"

    while [[ -n "${pid}" && "${pid}" -gt 1 && "${depth}" -lt "${MAX_ANCESTORS}" ]]; do
        if [[ "$(basename "$(ps -o comm= -p "${pid}" 2>/dev/null || true)")" == "claude" ]]; then
            printf '%s' "${pid}"
            return
        fi

        pid="$(ps -o ppid= -p "${pid}" 2>/dev/null | tr -d ' ' || true)"
        depth=$((depth + 1))
    done
}

# keepMode <모드 값> <넘길 꼴...> — 값이 영문자만이면 넘길 꼴을 flags 에 더하고 모드로 둔다. 아니면 버리고 알린다
keepMode() {
    local value="$1"
    shift

    if [[ ! "${value}" =~ ${MODE_PATTERN} ]]; then
        echo "권한 모드 값이 영문자가 아니라 버립니다: ${value}" >&2
        return
    fi

    flags+=("$@")
    mode="${value}"
}

# readPermissionFlags <실행 인자 한 줄> — 권한 플래그만 골라 flags 에 담는다. 첫 지시 앞의 -- 에서 멈춘다 (지시 본문의 글자를 플래그로 읽지 않게)
readPermissionFlags() {
    local args=()
    local token
    local wantValue=""

    read -r -a args <<< "$1" || true

    for token in ${args[@]+"${args[@]}"}; do
        if [[ -n "${wantValue}" ]]; then
            keepMode "${token}" --permission-mode "${token}"
            wantValue=""
            continue
        fi

        case "${token}" in
            --) break ;;
            --dangerously-skip-permissions | --allow-dangerously-skip-permissions) flags+=("${token}") ;;
            --permission-mode=*) keepMode "${token#--permission-mode=}" "${token}" ;;
            --permission-mode) wantValue="yes" ;;
        esac
    done
}

describeMode() {
    if [[ " ${flags[*]-} " == *" --dangerously-skip-permissions "* || "${mode}" == "bypassPermissions" ]]; then
        echo "bypass"
        return
    fi

    if [[ -n "${mode}" ]]; then
        echo "${mode}"
        return
    fi

    echo "settings 기본값"
}

if [[ $# -gt 0 && ( "$1" != "--pid" || $# -ne 2 ) ]]; then
    echo "사용: session-permission.sh [--pid <n>] — 권한 플래그 없이 (settings 기본값) 띄웁니다" >&2
    exit 0
fi

pid="${2:-}"

if [[ $# -eq 0 ]]; then
    pid="$(findIntakeClaudePid || true)"
fi

if [[ -z "${pid}" ]]; then
    echo "권한: settings 기본값 — 인테이크 세션의 claude 프로세스를 찾지 못함" >&2
    exit 0
fi

if ! argsLine="$(ps -ww -o args= -p "${pid}" 2>/dev/null)"; then
    echo "권한: settings 기본값 — 인테이크 세션 (PID ${pid}) 의 실행 인자를 읽지 못함" >&2
    exit 0
fi

readPermissionFlags "${argsLine}"
echo "권한: $(describeMode) — 인테이크 세션 (PID ${pid}) 실행 인자에서 읽음" >&2

if [[ ${#flags[@]} -gt 0 ]]; then
    echo "${flags[*]}"
fi
