#!/usr/bin/env bash
# 태스크 세션을 띄울 모델 별칭을 출력한다. 기본은 fable (요구 해석 · 원인 분석 · 계획을 맡는 메인 세션).
# Fable 쉼 — 사용자가 Fable 재충전을 기다리는 동안 켜 두는 스위치 파일 (첫 줄: 끝나는 epoch 초) — 이 켜져 있으면
# opus 를 출력하고 stderr 에 한 줄 알린다. 파일이 없거나 · 지난 시각이거나 · 깨졌으면 꺼짐으로 본다.
# 경로: $CLAUDE_FABLE_PAUSE_FILE > ${XDG_STATE_HOME:-~/.local/state}/claude/fable-paused-until
#
# 사용: session-model.sh   → fable | opus
set -euo pipefail

readonly PAUSE_FILE="${CLAUDE_FABLE_PAUSE_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/fable-paused-until}"

pausedUntil() {
    local until=""

    [[ -r "${PAUSE_FILE}" ]] || return 1
    { IFS= read -r until || [[ -n "${until}" ]]; } < "${PAUSE_FILE}" 2>/dev/null || return 1
    [[ "${until}" =~ ^[0-9]+$ ]] || return 1
    (( until > $(date +%s) )) || return 1
    echo "${until}"
}

if until="$(pausedUntil)"; then
    echo "Fable 쉼 ($(date -r "${until}" '+%H:%M' 2>/dev/null || date -d "@${until}" '+%H:%M') 까지) — 태스크 세션을 opus 로 띄웁니다 · 끝내려면 fable on" >&2
    echo "opus"
    exit 0
fi

echo "fable"
