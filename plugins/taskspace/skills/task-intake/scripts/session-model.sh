#!/usr/bin/env bash
# 태스크 세션을 띄울 모델 별칭을 출력한다. 기본은 opus (대화형 메인 세션과 같다). 사용자가 Fable 로 띄우라고 하면 fable 을 준다.
# Fable 쉼 — 사용자가 Fable 재충전을 기다리는 동안 켜 두는 스위치 파일 (첫 줄: 끝나는 epoch 초) — 이 켜져 있으면
# fable 대신 opus 를 출력하고 stderr 에 한 줄 알린다. 파일이 없거나 · 지난 시각이거나 · 깨졌으면 꺼짐으로 본다.
# 경로: $CLAUDE_FABLE_PAUSE_FILE > ${XDG_STATE_HOME:-~/.local/state}/claude/fable-paused-until
#
# 사용: session-model.sh [<모델 별칭>]   → 기본 opus · fable (Fable 쉼이면 opus) · 그 밖의 별칭은 그대로
set -euo pipefail

readonly PAUSE_FILE="${CLAUDE_FABLE_PAUSE_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/fable-paused-until}"
readonly MODEL="${1:-opus}"

pausedUntil() {
    local until=""

    [[ -r "${PAUSE_FILE}" ]] || return 1
    { IFS= read -r until || [[ -n "${until}" ]]; } < "${PAUSE_FILE}" 2>/dev/null || return 1
    [[ "${until}" =~ ^[0-9]+$ ]] || return 1
    (( until > $(date +%s) )) || return 1
    echo "${until}"
}

if [[ "${MODEL}" == *fable* ]] && until="$(pausedUntil)"; then
    echo "Fable 쉼 ($(date -r "${until}" '+%H:%M' 2>/dev/null || date -d "@${until}" '+%H:%M') 까지) — 태스크 세션을 opus 로 띄웁니다 · 끝내려면 fable on" >&2
    echo "opus"
    exit 0
fi

echo "${MODEL}"
