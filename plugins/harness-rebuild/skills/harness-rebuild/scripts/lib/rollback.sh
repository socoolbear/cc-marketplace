#!/usr/bin/env bash
# rollback.sh — 백업 archive 에서 설정 · 스킬 · agents/commands/rules · MCP · 설치기록을 되돌린다.
# 멱등: 같은 archive 로 여러 번 돌려도 같은 결과다. 일부 실패는 모아서 보고한다.

RB_ROOT=""
ROLLBACK_ARCHIVE=""

rollbackSnapshotPath() {
    local original=$1

    printf '%s\n' "${RB_ROOT}/$(pathToMember "${original}")"
}

listSnapshotEntries() {
    local path=$1

    [[ -d "${path}" ]] || return 0
    local entry
    for entry in "${path}"/* "${path}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        basename "${entry}"
    done | LC_ALL=C sort -u
}

printRollbackPlan() {
    local settings_link settings_state mcp_names

    say "되돌리기 계획 (${ROLLBACK_ARCHIVE})"
    if [[ -L "$(rollbackSnapshotPath "${SETTINGS}")" ]]; then
        settings_link=$(readlink "$(rollbackSnapshotPath "${SETTINGS}")")
        settings_state="심링크 → ${settings_link}"
    elif [[ -f "$(rollbackSnapshotPath "${SETTINGS}")" ]]; then
        settings_state="실파일"
    else
        settings_state="백업에 없음 (meta 확인)"
    fi
    say "  settings.json: ${settings_state}"
    say "  settings.local.json: $([[ -f "$(rollbackSnapshotPath "${SETTINGS_LOCAL}")" ]] && printf '복원' || printf '백업에 없음')"

    local skills agents commands rules
    skills=$(listSnapshotEntries "$(rollbackSnapshotPath "${CLAUDE_DIR}/skills")" | tr '\n' ' ')
    agents=$(listSnapshotEntries "$(rollbackSnapshotPath "${CLAUDE_DIR}/agents")" | tr '\n' ' ')
    commands=$(listSnapshotEntries "$(rollbackSnapshotPath "${CLAUDE_DIR}/commands")" | tr '\n' ' ')
    rules=$(listSnapshotEntries "$(rollbackSnapshotPath "${CLAUDE_DIR}/rules")" | tr '\n' ' ')
    say "  사용자 스킬: ${skills:-없음}"
    say "  에이전트: ${agents:-없음}"
    say "  명령: ${commands:-없음}"
    say "  규칙: ${rules:-없음}"

    if [[ -f "$(rollbackSnapshotPath "${CLAUDE_JSON}")" ]]; then
        mcp_names=$(jq -r '.mcpServers // {} | keys[]' "$(rollbackSnapshotPath "${CLAUDE_JSON}")" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
        say "  MCP: ${mcp_names:-없음}"
    else
        say "  MCP: 백업에 ~/.claude.json 없음"
    fi
    say "  설치 기록: installed_plugins.json $([[ -f "$(rollbackSnapshotPath "${INSTALLED}")" ]] && printf '복원' || printf '없음') · known_marketplaces.json $([[ -f "$(rollbackSnapshotPath "${KNOWN}")" ]] && printf '복원' || printf '없음')"
    say "  sync 명령: ${SYNC_COMMAND}"
}

rollbackRestoreFile() {
    local original=$1 source

    source=$(rollbackSnapshotPath "${original}")
    if [[ -L "${source}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] 링크 복원: ${original} → $(readlink "${source}")"
            return 0
        fi
        [[ ! -e "${original}" && ! -L "${original}" ]] || rm -rf "${original}"
        mkdir -p "$(dirname "${original}")"
        ln -s "$(readlink "${source}")" "${original}"
        say "  링크 복원: ${original} → $(readlink "${source}")"
        return 0
    fi

    if [[ -f "${source}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] 파일 복원: ${original}"
            return 0
        fi
        mkdir -p "$(dirname "${original}")"
        [[ ! -L "${original}" ]] || rm -f "${original}"
        cp -P "${source}" "${original}"
        say "  파일 복원: ${original}"
        return 0
    fi

    return 1
}

rollbackSettings() {
    local source meta_link meta_content

    if rollbackRestoreFile "${SETTINGS}"; then
        return 0
    fi

    source=$(rollbackSnapshotPath "${SETTINGS}")
    meta_link=$(tr -d '\n' <"${RB_ROOT}/_meta/settings.json.link" 2>/dev/null || true)
    meta_content="${RB_ROOT}/_meta/settings.json.content"

    if [[ -n "${meta_link}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] settings.json 링크 복원: ${SETTINGS} → ${meta_link}"
            return 0
        fi
        [[ ! -e "${SETTINGS}" && ! -L "${SETTINGS}" ]] || rm -rf "${SETTINGS}"
        mkdir -p "$(dirname "${SETTINGS}")"
        ln -s "${meta_link}" "${SETTINGS}"
        say "  settings.json 링크 복원: ${SETTINGS} → ${meta_link}"
        return 0
    fi

    if [[ -f "${meta_content}" && -s "${meta_content}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] settings.json 내용 복원: ${SETTINGS}"
            return 0
        fi
        [[ ! -L "${SETTINGS}" ]] || rm -f "${SETTINGS}"
        mkdir -p "$(dirname "${SETTINGS}")"
        cp "${meta_content}" "${SETTINGS}"
        say "  settings.json 내용 복원: ${SETTINGS}"
        return 0
    fi

    if [[ "${source}" == "${RB_ROOT}/"* && ! -e "${source}" && ! -L "${source}" && -f "${RB_ROOT}/_meta/manifest.json" ]]; then
        if jq -e '.settingsExists == false' "${RB_ROOT}/_meta/manifest.json" >/dev/null 2>&1; then
            if [[ -n "${DRY_RUN}" ]]; then
                say "  [dry] 백업에 없던 settings.json 지우기: ${SETTINGS}"
            else
                rm -f "${SETTINGS}"
                say "  백업에 없던 settings.json 지우기: ${SETTINGS}"
            fi
        fi
    fi
}

rollbackSkills() {
    local snap live entry name

    snap=$(rollbackSnapshotPath "${CLAUDE_DIR}/skills")
    live="${CLAUDE_DIR}/skills"

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 사용자 스킬 복원 (synced 보존): ${snap} → ${live}"
        return 0
    fi

    mkdir -p "${live}"
    for entry in "${live}"/* "${live}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        name=$(basename "${entry}")
        [[ "${name}" == "synced" ]] && continue
        removeResetPath "${entry}"
    done

    [[ -d "${snap}" ]] || return 0
    for entry in "${snap}"/* "${snap}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        cp -RP "${entry}" "${live}/$(basename "${entry}")"
    done
    say "  사용자 스킬 복원"
}

rollbackDirReplace() {
    local dir_name=$1 label=$2 snap live

    snap=$(rollbackSnapshotPath "${CLAUDE_DIR}/${dir_name}")
    live="${CLAUDE_DIR}/${dir_name}"

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] ${label} 복원: ${dir_name}"
        return 0
    fi

    if [[ -e "${live}" || -L "${live}" ]]; then
        removeResetPath "${live}"
    fi

    if [[ -d "${snap}" ]]; then
        mkdir -p "${live}"
        cp -RP "${snap}/." "${live}/"
        say "  ${label} 복원: ${dir_name}"
    fi
}

rollbackClaudeJsonMcp() {
    local backup_json live_mode tmp_file mcp_json

    backup_json=$(rollbackSnapshotPath "${CLAUDE_JSON}")
    [[ -f "${backup_json}" ]] || return 0

    mcp_json=$(jq -c '.mcpServers // {}' "${backup_json}" 2>/dev/null || printf '{}')

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] ~/.claude.json 의 mcpServers 복원 (다른 키 보존)"
        return 0
    fi

    if [[ ! -f "${CLAUDE_JSON}" ]]; then
        (umask 077 && printf '{}\n' >"${CLAUDE_JSON}")
    fi
    live_mode=$(statMode "${CLAUDE_JSON}")
    [[ -n "${live_mode}" ]] || live_mode="600"
    tmp_file=$(makeTempFile)

    if jq --argjson servers "${mcp_json}" '.mcpServers = $servers' "${CLAUDE_JSON}" >"${tmp_file}"; then
        cat "${tmp_file}" >"${CLAUDE_JSON}"
        chmod "${live_mode}" "${CLAUDE_JSON}" 2>/dev/null || true
        say "  ~/.claude.json 의 mcpServers 복원 (다른 키 보존)"
    else
        recordFailure "~/.claude.json 의 mcpServers 를 복원하지 못했습니다"
    fi
    rm -f "${tmp_file}"
}

rollbackInstalledRecords() {
    local source

    source=$(rollbackSnapshotPath "${INSTALLED}")
    if [[ -f "${source}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] 설치 기록 복원: ${INSTALLED}"
        else
            mkdir -p "$(dirname "${INSTALLED}")"
            cp "${source}" "${INSTALLED}"
            say "  설치 기록 복원: ${INSTALLED}"
        fi
    fi

    source=$(rollbackSnapshotPath "${KNOWN}")
    if [[ -f "${source}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] 마켓플레이스 기록 복원: ${KNOWN}"
        else
            mkdir -p "$(dirname "${KNOWN}")"
            cp "${source}" "${KNOWN}"
            say "  마켓플레이스 기록 복원: ${KNOWN}"
        fi
    fi

    source=$(rollbackSnapshotPath "${PLUGIN_DATA_DIR}")
    if [[ -d "${source}" ]]; then
        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] 플러그인 데이터 복원: ${PLUGIN_DATA_DIR}"
        else
            if [[ -e "${PLUGIN_DATA_DIR}" || -L "${PLUGIN_DATA_DIR}" ]]; then
                removeResetPath "${PLUGIN_DATA_DIR}"
            fi
            mkdir -p "${PLUGIN_DATA_DIR}"
            chmod 700 "${PLUGIN_DATA_DIR}" 2>/dev/null || true
            cp -RP "${source}/." "${PLUGIN_DATA_DIR}/"
            say "  플러그인 데이터 복원: ${PLUGIN_DATA_DIR}"
        fi
    fi
}

rollbackReinstallPlugins() {
    local source id

    source=$(rollbackSnapshotPath "${INSTALLED}")
    [[ -f "${source}" ]] || return 0

    guardSettings
    while IFS= read -r id; do
        [[ -n "${id}" ]] || continue
        if ! runClaude plugin install "${id}" --scope user; then
            warn "되돌릴 플러그인 ${id} 를 다시 설치하지 못했습니다"
        fi
    done < <(jq -r '
        .plugins // {}
        | to_entries[]
        | select(any(.value[]?; (.scope // "user") == "user"))
        | .key
        | select(endswith("@builtin") | not)
    ' "${source}" 2>/dev/null || true)
    restoreSettings
}

rollbackEnsureSettingsLink() {
    local source link_target

    source=$(rollbackSnapshotPath "${SETTINGS}")
    if [[ -L "${source}" && ! -L "${SETTINGS}" ]]; then
        rm -f "${SETTINGS}"
        ln -s "$(readlink "${source}")" "${SETTINGS}"
        say "  settings.json 링크 유지: $(readlink "${source}")"
        return 0
    fi

    link_target=$(tr -d '\n' <"${RB_ROOT}/_meta/settings.json.link" 2>/dev/null || true)
    if [[ -n "${link_target}" && ! -L "${SETTINGS}" ]]; then
        rm -f "${SETTINGS}"
        ln -s "${link_target}" "${SETTINGS}"
        say "  settings.json 링크 유지: ${link_target}"
    fi
}

writeRollbackReport() {
    local out=$1

    {
        say "# harness-rebuild rollback 보고서"
        say ""
        say "- 시각: $(date '+%Y-%m-%d %H:%M:%S')"
        say "- 장비: ${HOST}"
        say "- archive: ${ROLLBACK_ARCHIVE}"
        say ""
        say "## 결과"
        say ""
        if (( ${#FAILURES[@]} == 0 )); then
            say "- 복원 완료"
        else
            say "- 실패 ${#FAILURES[@]}건:"
            printf -- '- %s\n' "${FAILURES[@]}"
        fi
        if (( ${#WARNINGS[@]} == 0 )); then
            say "- 경고 없음"
        else
            say "- 경고 ${#WARNINGS[@]}건:"
            printf -- '- %s\n' "${WARNINGS[@]}"
        fi
        say ""
        say "다시 새 구성으로: bash ${HARNESS_REBUILD_ORIGIN:-${BASH_SOURCE[0]}} apply --dry-run"
    } >"${out}"
}

runRollbackActual() {
    local report="${STATE_DIR}/rollback-report.md"

    step "1/4 설정 · 파일 복원"
    rollbackSettings
    rollbackRestoreFile "${SETTINGS_LOCAL}" || {
        if [[ -z "${DRY_RUN}" && ( -e "${SETTINGS_LOCAL}" || -L "${SETTINGS_LOCAL}" ) ]]; then
            removeResetPath "${SETTINGS_LOCAL}"
        fi
    }
    rollbackSkills
    rollbackDirReplace "agents" "에이전트"
    rollbackDirReplace "commands" "명령"
    rollbackDirReplace "rules" "규칙"

    step "2/4 MCP · 설치 기록 복원"
    rollbackClaudeJsonMcp
    rollbackInstalledRecords
    rollbackReinstallPlugins

    step "3/4 sync 로 링크 재생성"
    if ! runSyncCommand; then
        warn "sync 명령이 실패했습니다 — dotfiles 링크를 직접 확인하세요"
    fi
    if [[ -z "${DRY_RUN}" ]]; then
        rollbackSettings
        rollbackEnsureSettingsLink
    fi

    step "4/4 보고서"
    mkdir -p "${STATE_DIR}"
    chmod 700 "${STATE_DIR}" 2>/dev/null || true
    writeRollbackReport "${report}" 2>/dev/null || true
    say "  보고서: ${report}"
    say "  다시 새 구성으로: bash ${HARNESS_REBUILD_ORIGIN:-${BASH_SOURCE[0]}} apply --dry-run"

    if (( ${#FAILURES[@]} > 0 )); then
        say "rollback 이 실패로 끝났습니다 (${#FAILURES[@]}건) — 보고서를 확인하세요."
        return 1
    fi
    return 0
}

cleanupRollbackContext() {
    removeTempDirSafe "${RB_ROOT}"
    RB_ROOT=""
    AN_WORK=""
}

commandRollback() {
    parseCommonOptions "$@"
    [[ -z "${JSON_OUTPUT}" ]] || die "rollback 은 --json 을 지원하지 않습니다"
    rejectTokenOptions rollback
    [[ -z "${USAGE_SCAN}" && -z "${USAGE_DAYS_ARG}" && -z "${USAGE_MAX_FILES_ARG}" ]] || die "rollback 은 --usage 계열 선택지를 받지 않습니다"
    [[ -z "${ARCHIVE_ARG}" ]] || die "rollback 은 위치 인자 ARCHIVE 를 받습니다 (--archive 아님)"
    if (( ${#POSITIONAL_ARGS[@]} != 1 )); then
        die "rollback 사용법: harness-rebuild.sh rollback ARCHIVE [--config FILE] [--dry-run] [--yes]"
    fi

    ROLLBACK_ARCHIVE="${POSITIONAL_ARGS[0]}"
    requireJq
    requireTar
    loadConfig
    validateArchive "${ROLLBACK_ARCHIVE}"

    RB_ROOT=$(makeTempDir)
    AN_WORK="${RB_ROOT}"
    extractArchive "${ROLLBACK_ARCHIVE}" "${RB_ROOT}"

    if [[ -n "${DRY_RUN}" ]]; then
        printRollbackPlan
        say ""
        say "dry-run — 아무것도 바꾸지 않았다."
        cleanupRollbackContext
        return 0
    fi

    if [[ -z "${ASSUME_YES}" ]]; then
        printRollbackPlan
        if [[ ! -t 0 ]]; then
            say ""
            say "표준입력이 터미널(TTY) 이 아니어서 계획만 출력하고 끝낸다 — 실행하려면 --yes"
            cleanupRollbackContext
            return 0
        fi

        printf '백업에서 되돌릴까요? [y/N] ' >&2
        local answer=""
        IFS= read -r answer || answer=""
        case "${answer}" in
            y | Y | yes | YES) ;;
            *)
                say "취소했습니다 — 아무것도 바꾸지 않았다."
                cleanupRollbackContext
                return 0
                ;;
        esac
    fi

    local status=0
    runRollbackActual || status=1
    if (( ${#FAILURES[@]} > 0 )); then
        status=1
    fi
    cleanupRollbackContext
    return "${status}"
}
