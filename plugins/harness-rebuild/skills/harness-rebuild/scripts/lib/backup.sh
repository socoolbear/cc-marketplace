#!/usr/bin/env bash
# backup.sh — 설정 · 설치 산출물 · 스킬 · MCP 설정을 archive 로 만든다.
# 담지 않는 것: plugins/cache · projects/sessions 등 사용자 세션 데이터 · 비밀 값의 로그 출력.

BACKUP_ARCHIVE=""
BACKUP_INCLUDED=()

copyIntoStaging() {
    local source_path=$1 staging=$2
    local relative dest parent

    relative=$(pathToMember "${source_path}")
    dest="${staging}/${relative}"
    parent=$(dirname "${dest}")
    mkdir -p "${parent}"
    chmod 700 "${parent}" 2>/dev/null || true

    if [[ -L "${source_path}" ]]; then
        ln -s "$(readlink "${source_path}")" "${dest}"
    elif [[ -d "${source_path}" ]]; then
        mkdir -p "${dest}"
        cp -RP "${source_path}/." "${dest}/"
    else
        cp -P "${source_path}" "${dest}"
    fi
}

copyPrivateConfigIntoStaging() {
    local staging=$1
    local target="${staging}/$(pathToMember "${PRIVATE_CONFIG_DIR}")"
    local entry

    [[ -d "${PRIVATE_CONFIG_DIR}" ]] || return 0
    mkdir -p "${target}"
    chmod 700 "${target}" 2>/dev/null || true

    for entry in "${PRIVATE_CONFIG_DIR}"/* "${PRIVATE_CONFIG_DIR}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        if [[ -L "${entry}" && ! -e "${entry}" ]]; then
            ln -s "$(readlink "${entry}")" "${target}/$(basename "${entry}")"
        else
            cp -RL "${entry}" "${target}/$(basename "${entry}")"
        fi
    done
}

writeBackupManifest() {
    local staging=$1 settings_state

    if [[ -L "${SETTINGS}" ]]; then
        settings_state="symlink → $(readlink "${SETTINGS}")"
    elif [[ -f "${SETTINGS}" ]]; then
        settings_state="regular file"
    else
        settings_state="없음"
    fi

    {
        say "# harness-rebuild 백업 — ${HOST} · $(date '+%Y-%m-%d %H:%M:%S')"
        say ""
        say "되돌리기: harness-rebuild.sh rollback <이 archive> --yes"
        say ""
        say "- settings.json: ${settings_state}"
        say "- 담지 않은 것: plugins/cache · projects · sessions · history.jsonl · file-history · paste-cache · stats-cache.json · shell-snapshots · tasks · teams · skills/synced"
        say "- 비밀 값이 든 파일(~/.config/claude 등) 은 contents 로 담되 내용은 출력하지 않는다"
        say ""
        say "## 담은 경로"
        if (( ${#BACKUP_INCLUDED[@]} > 0 )); then
            printf -- '- %s\n' "${BACKUP_INCLUDED[@]}"
        fi
    } >"${staging}/manifest.md"

    jq -n \
        --arg host "${HOST}" \
        --arg timestamp "$(date '+%Y-%m-%d %H:%M:%S')" \
        --arg settingsLink "$([[ -L "${SETTINGS}" ]] && readlink "${SETTINGS}" || true)" \
        --argjson settingsExists "$([[ -e "${SETTINGS}" || -L "${SETTINGS}" ]] && printf true || printf false)" \
        --argjson includes "$(printf '%s\n' ${BACKUP_INCLUDED[@]+"${BACKUP_INCLUDED[@]}"} | jq -R -s 'split("\n") | map(select(length > 0))')" \
        '{version: 1, tool: "harness-rebuild", host: $host, timestamp: $timestamp, settingsLink: $settingsLink, settingsExists: $settingsExists, includes: $includes}' \
        >"${staging}/_meta/manifest.json"
}

stageSelectedPaths() {
    local staging=$1 path

    for path in \
        "${SETTINGS}" \
        "${SETTINGS_LOCAL}" \
        "${CLAUDE_JSON}" \
        "${INSTALLED}" \
        "${KNOWN}" \
        "${PLUGIN_DATA_DIR}" \
        "${CLAUDE_DIR}/skills" \
        "${CLAUDE_DIR}/agents" \
        "${CLAUDE_DIR}/commands" \
        "${CLAUDE_DIR}/rules"; do
        if [[ -e "${path}" || -L "${path}" ]]; then
            copyIntoStaging "${path}" "${staging}"
            BACKUP_INCLUDED+=("${path}")
        fi
    done

    if [[ -d "${PRIVATE_CONFIG_DIR}" ]]; then
        copyPrivateConfigIntoStaging "${staging}"
        BACKUP_INCLUDED+=("${PRIVATE_CONFIG_DIR}")
    fi

    # synced/ 는 Claude Code 가 관리하며 초기화 · 복원 대상이 아니다.
    if [[ -d "${staging}/$(pathToMember "${CLAUDE_DIR}/skills")/synced" ]]; then
        rm -rf "${staging}/$(pathToMember "${CLAUDE_DIR}/skills")/synced"
    fi

    # 권한을 700/600 으로 맞춘다.
    find "${staging}" -type d -exec chmod 700 {} +
    find "${staging}" -type f -exec chmod 600 {} +
}

recordSettingsMeta() {
    local staging=$1

    mkdir -p "${staging}/_meta"
    if [[ -L "${SETTINGS}" ]]; then
        readlink "${SETTINGS}" >"${staging}/_meta/settings.json.link"
    else
        : >"${staging}/_meta/settings.json.link"
    fi

    if [[ -r "${SETTINGS}" ]]; then
        cat "${SETTINGS}" >"${staging}/_meta/settings.json.content"
    else
        : >"${staging}/_meta/settings.json.content"
    fi
}

makeBackup() {
    local staging final partial

    requireJq
    requireTar

    BACKUP_INCLUDED=()
    mkdir -p "${BACKUP_DIR}" || die "백업 폴더를 만들지 못했습니다: ${BACKUP_DIR}"
    chmod 700 "${BACKUP_DIR}" 2>/dev/null || true

    staging=$(makeTempDir)
    # shellcheck disable=SC2088 # 안내 글 속 경로가 아니다
    final="${BACKUP_DIR}/harness-rebuild-${HOST}-$(date +%Y%m%d-%H%M%S).tar.gz"
    partial="${final}.partial"

    mkdir -p "${staging}/_meta"
    recordSettingsMeta "${staging}"
    stageSelectedPaths "${staging}"
    writeBackupManifest "${staging}"
    writeSkillLayersMeta "${staging}/_meta/skill-layers.tsv"

    chmod 700 "${staging}" "${staging}/_meta"
    find "${staging}" -type d -exec chmod 700 {} +
    find "${staging}" -type f -exec chmod 600 {} +

    if ! (umask 077 && tar -czf "${partial}" -C "${staging}" .); then
        rm -rf "${staging}"
        rm -f "${partial}"
        die "백업 archive 를 만들지 못했습니다 — 변경하지 않고 멈춥니다"
    fi

    mv -f "${partial}" "${final}"
    chmod 600 "${final}"
    rm -rf "${staging}"

    BACKUP_ARCHIVE="${final}"
    say "  백업: ${final}"
}

commandBackup() {
    parseCommonOptions "$@"
    rejectPositionals
    rejectTokenOptions backup
    [[ -z "${DRY_RUN}" && -z "${ASSUME_YES}" && -z "${JSON_OUTPUT}" && -z "${ARCHIVE_ARG}" && -z "${USAGE_SCAN}" && -z "${USAGE_DAYS_ARG}" && -z "${USAGE_MAX_FILES_ARG}" ]] || die "backup 은 [--config FILE] 만 받습니다"
    requireJq
    loadConfig
    makeBackup
    say "  archive 크기: $(du -h "${BACKUP_ARCHIVE}" 2>/dev/null | cut -f1)"
    say "  되돌리기: harness-rebuild.sh rollback \"${BACKUP_ARCHIVE}\" --yes"
}
