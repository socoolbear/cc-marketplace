#!/usr/bin/env bash
# reset.sh — Claude Code 를 최초 설치 상태로 되돌린다.
# 지운다: 사용자 스킬(synced 제외) · agents · commands · rules · plugins 전체 ·
#         settings.local.json · settings.json · ~/.claude.json 의 mcpServers.
# 보존한다: projects · sessions · history.jsonl · file-history · paste-cache · stats-cache.json ·
#           shell-snapshots · tasks · teams · 자격증명 · ~/.claude.json 의 나머지 키 ·
#           ~/.config/claude 원본 · skills/synced.

removeResetPath() {
    local path=$1

    assertSafePath "${path}"
    [[ -e "${path}" || -L "${path}" ]] || return 0

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 지우기: ${path}"
        return 0
    fi
    say "  지우기: ${path}"

    if [[ -L "${path}" ]]; then
        rm -f "${path}"
    else
        rm -rf "${path}"
    fi
}

resetUserSkills() {
    local skills_dir="${CLAUDE_DIR}/skills"
    local entry name

    [[ -d "${skills_dir}" ]] || return 0

    for entry in "${skills_dir}"/* "${skills_dir}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        name=$(basename "${entry}")
        [[ "${name}" == "synced" ]] && continue
        removeResetPath "${entry}"
    done
}

resetMcpServers() {
    [[ -f "${CLAUDE_JSON}" ]] || return 0

    jq -e 'type == "object"' "${CLAUDE_JSON}" >/dev/null 2>&1 || die "${CLAUDE_JSON} 를 JSON 객체로 읽지 못했습니다 — 초기화하지 않았습니다"

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] ${CLAUDE_JSON} 의 .mcpServers 비우기 (다른 키 보존)"
        return 0
    fi

    local temp_file
    temp_file=$(makeTempFile)
    if ! jq '.mcpServers = {}' "${CLAUDE_JSON}" >"${temp_file}"; then
        rm -f "${temp_file}"
        die "${CLAUDE_JSON} 의 MCP 항목을 비우지 못했습니다"
    fi
    cat "${temp_file}" >"${CLAUDE_JSON}"
    rm -f "${temp_file}"
    say "  ${CLAUDE_JSON} 의 mcpServers 를 비움 (다른 키 보존)"
}

resetClaude() {
    local target

    say "  최초 설치 상태로 초기화"

    resetUserSkills

    for target in \
        "${CLAUDE_DIR}/agents" \
        "${CLAUDE_DIR}/commands" \
        "${CLAUDE_DIR}/rules" \
        "${CLAUDE_DIR}/plugins" \
        "${SETTINGS_LOCAL}" \
        "${SETTINGS}"; do
        removeResetPath "${target}"
    done

    resetMcpServers
}
