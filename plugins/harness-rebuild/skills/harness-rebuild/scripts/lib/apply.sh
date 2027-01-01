#!/usr/bin/env bash
# apply.sh — 계획을 반영한다: 마켓플레이스 등록 · 플러그인 설치/업데이트 · sync · 선택 복원 · 정리 · 검증 · 보고.

printPlanSummary() {
    local plan=$1

    say "계획 요약"
    say "  원하는 플러그인: $(jq -r 'if (.desired.plugins | length) == 0 then "없음" else (.desired.plugins | map(.id) | join(", ")) end' "${plan}")"
    say "  원하는 마켓플레이스: $(jq -r 'if (.desired.marketplaces | length) == 0 then "없음" else (.desired.marketplaces | map(.name) | join(", ")) end' "${plan}")"
    say "  플러그인 유지: $(jq -r 'if (.plugins.keep | length) == 0 then "없음" else (.plugins.keep | map(.id) | join(", ")) end' "${plan}")"
    say "  플러그인 설치: $(jq -r 'if (.plugins.install | length) == 0 then "없음" else (.plugins.install | map(.id) | join(", ")) end' "${plan}")"
    say "  플러그인 복원: $(jq -r 'if (.plugins.restore | length) == 0 then "없음" else (.plugins.restore | map(.id) | join(", ")) end' "${plan}")"
    say "  플러그인 제거: $(jq -r 'if (.plugins.remove | length) == 0 then "없음" else (.plugins.remove | map(.id) | join(", ")) end' "${plan}")"
    say "  마켓플레이스 등록: $(jq -r 'if (.marketplaces.register | length) == 0 then "없음" else (.marketplaces.register | map(.name) | join(", ")) end' "${plan}")"
    say "  마켓플레이스 제거: $(jq -r 'if (.marketplaces.remove | length) == 0 then "없음" else (.marketplaces.remove | map(.name) | join(", ")) end' "${plan}")"
    say "  사용자 스킬 제거 후보: $(jq -r 'if (.skills.remove_user_skills | length) == 0 then "없음" else (.skills.remove_user_skills | map(.name) | join(", ")) end' "${plan}")"
    say "  스킬 충돌(자동 삭제 안 함): $(jq -r 'if (.skills.conflicts | length) == 0 then "없음" else (.skills.conflicts | map(.name) | unique | join(", ")) end' "${plan}")"
    say "  고아 캐시 정리: $(jq -r 'if (.skills.orphan_cache | length) == 0 then "없음" else (.skills.orphan_cache | join(", ")) end' "${plan}")"
    printSkillUseSummary "${plan}"
    say "  복원 후보 스킬: $(jq -r 'if (.restoreCandidates.skills | length) == 0 then "없음" else (.restoreCandidates.skills | map(.name) | join(", ")) end' "${plan}")"
    say "  복원 후보 에이전트: $(jq -r 'if (.restoreCandidates.agents | length) == 0 then "없음" else (.restoreCandidates.agents | map(.name) | join(", ")) end' "${plan}")"
    say "  복원 후보 명령: $(jq -r 'if (.restoreCandidates.commands | length) == 0 then "없음" else (.restoreCandidates.commands | map(.name) | join(", ")) end' "${plan}")"
    say "  복원 후보 규칙: $(jq -r 'if (.restoreCandidates.rules | length) == 0 then "없음" else (.restoreCandidates.rules | map(.name) | join(", ")) end' "${plan}")"
    say "  MCP 복원: $(jq -r 'if (.mcp.desired | length) == 0 then "없음" else (.mcp.desired | join(", ")) end' "${plan}")"
    say "  sync 명령: $(jq -r '.config.syncCommand // "없음"' "${plan}")"
}

restorePathFromSnapshot() {
    local snapshot_root=$1 source_path=$2 target_path=$3
    local src dest

    src="${snapshot_root}/$(pathToMember "${source_path}")"
    dest="${target_path}"

    if [[ -L "${src}" ]]; then
        mkdir -p "$(dirname "${dest}")"
        [[ ! -e "${dest}" && ! -L "${dest}" ]] || rm -rf "${dest}"
        ln -s "$(readlink "${src}")" "${dest}"
        return 0
    fi

    if [[ -d "${src}" ]]; then
        mkdir -p "${dest}"
        cp -RP "${src}/." "${dest}/"
        return 0
    fi

    if [[ -f "${src}" ]]; then
        mkdir -p "$(dirname "${dest}")"
        cp -P "${src}" "${dest}"
        return 0
    fi

    return 1
}

restoreSettingsFallback() {
    local snapshot_root=$1 src link_target

    src="${snapshot_root}/$(pathToMember "${SETTINGS}")"
    link_target=""
    if [[ -L "${src}" ]]; then
        link_target=$(readlink "${src}")
    else
        link_target=$(tr -d '\n' <"${snapshot_root}/_meta/settings.json.link" 2>/dev/null || true)
    fi

    if [[ -n "${link_target}" ]]; then
        [[ -L "${SETTINGS}" ]] && return 0
        if [[ -e "${SETTINGS}" ]]; then
            rm -f "${SETTINGS}"
            say "  settings.json 실파일을 백업 심링크로 되돌림"
        fi
        mkdir -p "$(dirname "${SETTINGS}")"
        ln -s "${link_target}" "${SETTINGS}"
        say "  settings.json 링크를 백업에서 되살림 (→ ${link_target})"
        return 0
    fi

    [[ ! -e "${SETTINGS}" && ! -L "${SETTINGS}" ]] || return 0

    if [[ -f "${src}" ]]; then
        mkdir -p "$(dirname "${SETTINGS}")"
        cp -P "${src}" "${SETTINGS}"
        say "  settings.json 을 백업에서 되살림"
        return 0
    fi

    if [[ -f "${snapshot_root}/_meta/settings.json.content" && -s "${snapshot_root}/_meta/settings.json.content" ]]; then
        mkdir -p "$(dirname "${SETTINGS}")"
        cp "${snapshot_root}/_meta/settings.json.content" "${SETTINGS}"
        say "  settings.json 을 백업 내용에서 되살림"
    fi
}

restoreUserSkillsFromSnapshot() {
    local plan=$1 snapshot_root=$2 path name target restored=0

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        name=$(basename "${path}")
        [[ "${name}" == "synced" ]] && continue
        target="${path}"
        if [[ -e "${target}" || -L "${target}" ]]; then
            continue
        fi
        if restorePathFromSnapshot "${snapshot_root}" "${path}" "${target}"; then
            restored=$((restored + 1))
            say "  사용자 스킬 복원: ${name}"
        else
          warn "스킬을 archive 에서 찾지 못했습니다: ${path}"
        fi
    done < <(jq -r '.restoreCandidates.skills[].path' "${plan}")

    [[ "${restored}" -gt 0 ]] || say "  복원할 사용자 스킬 없음"
}

restoreDirCandidatesFromSnapshot() {
    local plan=$1 snapshot_root=$2 key=$3 label=$4 count=0 path name

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        name=$(basename "${path}")
        if restorePathFromSnapshot "${snapshot_root}" "${path}" "${path}"; then
            count=$((count + 1))
            say "  ${label} 복원: ${name}"
        else
            warn "${label}을 archive 에서 찾지 못했습니다: ${path}"
        fi
    done < <(jq -r ".restoreCandidates.${key}[].path" "${plan}")

    [[ "${count}" -gt 0 ]] || say "  복원할 ${label} 없음"
}

restorePluginDataFromSnapshot() {
    local plan=$1 snapshot_root=$2 snap_data entry name id dashed matched found=0

    snap_data="${snapshot_root}/$(pathToMember "${PLUGIN_DATA_DIR}")"
    [[ -d "${snap_data}" ]] || return 0

    mkdir -p "${PLUGIN_DATA_DIR}"
    chmod 700 "${PLUGIN_DATA_DIR}" 2>/dev/null || true

    for entry in "${snap_data}"/* "${snap_data}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        name=$(basename "${entry}")
        matched=""
        while IFS= read -r id; do
            [[ -n "${id}" ]] || continue
            dashed="${id//@/-}"
            if [[ "${name}" == "${id}" || "${name}" == "${dashed}" || "${name}" == "${id%@*}" ]]; then
                matched=1
                break
            fi
        done < <(jq -r '.desired.plugins[].id' "${plan}")

        [[ -n "${matched}" ]] || continue
        local target="${PLUGIN_DATA_DIR}/${name}"
        if [[ -d "${entry}" ]]; then
            mkdir -p "${target}"
            cp -RP "${entry}/." "${target}/"
        else
            [[ ! -e "${target}" && ! -L "${target}" ]] || rm -rf "${target}"
            cp -P "${entry}" "${target}"
        fi
        found=1
        say "  플러그인 데이터 복원: ${name}"
    done

    [[ "${found}" == 1 ]] || say "  복원할 플러그인 데이터 없음"
}

statMode() {
    local file=$1

    stat -f '%Lp' "${file}" 2>/dev/null || stat -c '%a' "${file}" 2>/dev/null || true
}

mergeMcpFromSnapshot() {
    local plan=$1 snapshot_root=$2 backup_json server_cfg name mode tmp_file
    local desired_names_file="${AN_WORK}/apply-mcp-desired.txt"
    local remove_names_file="${AN_WORK}/apply-mcp-remove.txt"

    backup_json="${snapshot_root}/$(pathToMember "${CLAUDE_JSON}")"
    jq -r '.mcp.desired[]' "${plan}" >"${desired_names_file}" 2>/dev/null || true
    jq -r '.mcp.servers[] | select(.action == "remove") | .name' "${plan}" >"${remove_names_file}" 2>/dev/null || true

    if [[ ! -f "${CLAUDE_JSON}" ]]; then
        if [[ ! -s "${desired_names_file}" && ! -s "${remove_names_file}" ]]; then
            return 0
        fi
        (umask 077 && printf '{}\n' >"${CLAUDE_JSON}")
    fi

    mode=$(statMode "${CLAUDE_JSON}")
    [[ -n "${mode}" ]] || mode="600"

    if [[ -s "${remove_names_file}" && -f "${CLAUDE_JSON}" ]]; then
        tmp_file=$(makeTempFile)
        jq --rawfile names "${remove_names_file}" '
            ($names | split("\n") | map(select(length > 0))) as $drop
            | if (.mcpServers // {}) | length > 0 then
                .mcpServers = ((.mcpServers // {}) | with_entries(select((.key as $k | ($drop | index($k))) == null)))
              else . end
        ' "${CLAUDE_JSON}" >"${tmp_file}" && cat "${tmp_file}" >"${CLAUDE_JSON}"
        rm -f "${tmp_file}"
        chmod "${mode}" "${CLAUDE_JSON}" 2>/dev/null || true
    fi

    [[ -f "${backup_json}" ]] || return 0

    while IFS= read -r name; do
        [[ -n "${name}" ]] || continue
        server_cfg=$(jq -c --arg name "${name}" '.mcpServers[$name] // empty' "${backup_json}")
        [[ -n "${server_cfg}" ]] || continue
        if liveMcpPresent "${name}"; then
            continue
        fi
        tmp_file=$(makeTempFile)
        if jq --arg name "${name}" --argjson server "${server_cfg}" '
            .mcpServers = ((.mcpServers // {}) | .[$name] = $server)
        ' "${CLAUDE_JSON}" >"${tmp_file}"; then
            cat "${tmp_file}" >"${CLAUDE_JSON}"
            chmod "${mode}" "${CLAUDE_JSON}" 2>/dev/null || true
            say "  MCP 복원: ${name}"
        else
            warn "MCP ${name} 를 병합하지 못했습니다"
        fi
        rm -f "${tmp_file}"
    done <"${desired_names_file}"
}

removeApplyPath() {
    local path=$1 allowed_root=$2

    [[ -e "${path}" || -L "${path}" ]] || return 0
    case "${path}" in
        "${allowed_root}"/*) ;;
        *)
            warn "지우면 안 되는 경로라 건너뜀: ${path}"
            return 0
            ;;
    esac
    assertSafePath "${path}"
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

runPluginCommandRows() {
    local plan=$1 want_self=$2 action id

    while IFS=$'\t' read -r action id; do
        [[ -n "${id}" ]] || continue
        if [[ "${want_self}" == "yes" && "${id%%@*}" != "harness-rebuild" ]]; then
            continue
        fi
        if [[ "${want_self}" == "no" && "${id%%@*}" == "harness-rebuild" ]]; then
            continue
        fi
        if [[ "${action}" == "keep" ]]; then
            if ! runClaude plugin update "${id}" --scope user; then
                recordFailure "플러그인 업데이트 실패: ${id}"
            fi
        else
            if ! runClaude plugin install "${id}" --scope user; then
                recordFailure "플러그인 설치 실패: ${id}"
            fi
        fi
    done < <(jq -r '
        .plugins.all[]
        | select(.action == "install" or .action == "restore" or (.action == "keep" and .needsUpdate == true))
        | [.action, .id] | @tsv
    ' "${plan}")
}

applyPluginCommands() {
    local plan=$1

    guardSettings
    runPluginCommandRows "${plan}" no
    runPluginCommandRows "${plan}" yes
    restoreSettings
}

registerApplyMarketplaces() {
    local plan=$1 name source

    while IFS=$'\t' read -r name source; do
        [[ -n "${name}" ]] || continue
        if liveMarketplaceKnown "${name}"; then
            say "  마켓플레이스 ${name}: 이미 등록됨"
            continue
        fi
        [[ -n "${source}" ]] || source="${name}"
        if ! runClaude plugin marketplace add "${source}" --scope user; then
            recordFailure "마켓플레이스 등록 실패: ${name}"
        fi
    done < <(jq -r '.marketplaces.register[] | [.name, (.source // "")] | @tsv' "${plan}")
}

liveCachePathInUse() {
    local path=$1

    [[ -f "${INSTALLED}" ]] || return 1
    jq -e --arg target "${path}" '
        [ .plugins // {}
          | to_entries[]
          | .value[]?
          | select((.scope // "user") == "user")
          | (.installPath // "")
          | select(. != "")
          | select(. == $target or (. | startswith($target + "/")) or ($target | startswith(. + "/")))
        ] | length > 0
    ' "${INSTALLED}" >/dev/null 2>&1
}

verifyApply() {
    local plan=$1 snapshot_root=$2 before_file=$3
    local after_file problems=() entry expected id name path link_target current_link
    local line label value

    after_file="${AN_WORK}/preserved-after.txt"
    preservedSnapshot >"${after_file}"

    if ! diff -q "${before_file}" "${after_file}" >/dev/null 2>&1; then
        while IFS= read -r line; do
            [[ -n "${line}" ]] && problems+=("보존해야 할 경로가 바뀌었다: ${line}")
        done < <(diff "${before_file}" "${after_file}" | awk '/^[<>]/ {sub(/^[<>] /, ""); print $1}' | LC_ALL=C sort -u)
    fi

    link_target=$(tr -d '\n' <"${snapshot_root}/_meta/settings.json.link" 2>/dev/null || true)
    if [[ -n "${link_target}" && ! -L "${SETTINGS}" ]]; then
        problems+=("settings.json 심링크가 유지되지 않았다 (기대 대상: ${link_target})")
    fi

    while IFS= read -r id; do
        [[ -n "${id}" ]] || continue
        if ! livePluginInstalled "${id}"; then
            problems+=("원하는 플러그인이 설치되어 있지 않다: ${id}")
        fi
    done < <(jq -r '.plugins.all[] | select(.action == "keep" or .action == "install" or .action == "restore") | .id' "${plan}")

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        if [[ -e "${path}" || -L "${path}" ]]; then
            problems+=("정리 후보 사용자 스킬이 남았다: ${path}")
        fi
    done < <(jq -r '.skills.remove_user_skills[].path' "${plan}")

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        if [[ -e "${path}" || -L "${path}" ]]; then
            problems+=("고아 캐시가 남았다: ${path}")
        fi
    done < <(jq -r '.skills.orphan_cache[]' "${plan}")

    while IFS= read -r name; do
        [[ -n "${name}" ]] || continue
        if ! liveMcpPresent "${name}"; then
            problems+=("복원할 MCP 가 없다: ${name}")
        fi
    done < <(jq -r '.mcp.desired[]' "${plan}")

    if (( ${#problems[@]} > 0 )); then
        for entry in "${problems[@]}"; do
            recordFailure "${entry}"
        done
        return 1
    fi

    say "  검증 통과: 보존 경로 · settings 심링크 · 원하는 플러그인 · 정리 후보 · MCP"
    return 0
}

writeApplyReport() {
    local out=$1 plan=$2 archive_path=$3
    local failures_json

    failures_json=$(printf '%s\n' ${FAILURES[@]+"${FAILURES[@]}"} | jq -R -s 'split("\n") | map(select(length > 0))')

    {
        say "# harness-rebuild apply 보고서"
        say ""
        say "- 시각: $(date '+%Y-%m-%d %H:%M:%S')"
        say "- 장비: ${HOST}"
        say "- 백업 archive: ${archive_path}"
        say ""
        say "## 원하는 상태"
        say ""
        say "- 플러그인: $(jq -r 'if (.desired.plugins | length) == 0 then "없음" else (.desired.plugins | map(.id) | join(", ")) end' "${plan}")"
        say "- 마켓플레이스: $(jq -r 'if (.desired.marketplaces | length) == 0 then "없음" else (.desired.marketplaces | map(.name) | join(", ")) end' "${plan}")"
        say "- 유지 $(jq '.plugins.keep | length' "${plan}") · 설치 $(jq '.plugins.install | length' "${plan}") · 복원 $(jq '.plugins.restore | length' "${plan}") · 제거 $(jq '.plugins.remove | length' "${plan}")"
        say "- 사용자 스킬 복원 후보 $(jq '.restoreCandidates.skills | length' "${plan}") · 에이전트 $(jq '.restoreCandidates.agents | length' "${plan}") · 명령 $(jq '.restoreCandidates.commands | length' "${plan}") · 규칙 $(jq '.restoreCandidates.rules | length' "${plan}")"
        say "- MCP 복원: $(jq -r 'if (.mcp.desired | length) == 0 then "없음" else (.mcp.desired | join(", ")) end' "${plan}")"
        say ""
        say "## 결과"
        say ""
        if [[ "${#FAILURES[@]}" -eq 0 ]]; then
            say "- 검증 통과"
        else
            say "- 실패 ${#FAILURES[@]}건:"
            jq -r '.[] | "  - " + .' <<<"${failures_json}"
        fi
        say ""
        say "## 되돌리기"
        say ""
        say "bash ${HARNESS_REBUILD_ORIGIN:-${BASH_SOURCE[0]}} rollback \"${archive_path}\" --yes"
    } >"${out}"
}

runApplyActual() {
    local existing_archive=${1:-}
    local plan="${STATE_DIR}/plan.json"
    local report="${STATE_DIR}/apply-report.md"
    local snapshot_root path name id
    local tmp_file

    tmp_file=$(makeTempFile)
    preservedSnapshot >"${tmp_file}"
    APPLY_PRESERVED_BEFORE="${tmp_file}"

    step "1/5 백업"
    if [[ -n "${existing_archive}" ]]; then
        validateArchive "${existing_archive}"
        BACKUP_ARCHIVE="${existing_archive}"
        say "  이미 만든 백업을 사용: ${BACKUP_ARCHIVE}"
    else
        makeBackup
    fi

    step "2/5 최초 설치 상태로 초기화"
    resetClaude

    step "3/5 백업 분석"
    AN_WRITE=1
    runAnalysis "${BACKUP_ARCHIVE}"
    plan="${AN_PLAN_PATH}"
    snapshot_root="${AN_ROOT}"

    step "4/5 반영"
    say "  마켓플레이스 등록"
    guardSettings
    registerApplyMarketplaces "${plan}"
    restoreSettings

    say "  플러그인 설치 · 업데이트"
    applyPluginCommands "${plan}"
    restoreSettingsFallback "${snapshot_root}"

    say "  dotfiles sync"
    if ! runSyncCommand; then
        recordFailure "sync 명령이 실패했습니다"
    fi

    say "  선택 복원"
    restoreSettingsFallback "${snapshot_root}"
    restoreUserSkillsFromSnapshot "${plan}" "${snapshot_root}"
    restoreDirCandidatesFromSnapshot "${plan}" "${snapshot_root}" "agents" "에이전트"
    restoreDirCandidatesFromSnapshot "${plan}" "${snapshot_root}" "commands" "명령"
    restoreDirCandidatesFromSnapshot "${plan}" "${snapshot_root}" "rules" "규칙"
    restorePluginDataFromSnapshot "${plan}" "${snapshot_root}"
    mergeMcpFromSnapshot "${plan}" "${snapshot_root}"

    say "  삭제 · 정리"
    guardSettings
    while IFS= read -r id; do
        [[ -n "${id}" ]] || continue
        if livePluginInstalled "${id}"; then
            runClaude plugin uninstall "${id}" --scope user || recordFailure "플러그인 제거 실패: ${id}"
        fi
    done < <(jq -r '.plugins.remove[].id' "${plan}")
    while IFS= read -r name; do
        [[ -n "${name}" ]] || continue
        if liveMarketplaceKnown "${name}"; then
            runClaude plugin marketplace remove "${name}" || recordFailure "마켓플레이스 제거 실패: ${name}"
        fi
    done < <(jq -r '.marketplaces.remove[].name' "${plan}")
    restoreSettings

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        removeApplyPath "${path}" "${CLAUDE_DIR}/skills"
    done < <(jq -r '.skills.remove_user_skills[].path' "${plan}")

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        if liveCachePathInUse "${path}"; then
            continue
        fi
        removeApplyPath "${path}" "${CLAUDE_DIR}/plugins/cache"
    done < <(jq -r '.skills.orphan_cache[]' "${plan}")

    if [[ -n "${POST_APPLY}" ]]; then
        say "  post_apply 실행"
        if ! runShellCommand "$(substituteDotfiles "${POST_APPLY}")"; then
            recordFailure "post_apply 명령이 실패했습니다"
        fi
    fi

    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        say "  check 실행: ${line}"
        if ! runShellCommand "$(substituteDotfiles "${line}")"; then
            recordFailure "check 실패: ${line}"
        fi
    done < <(printf '%s\n' ${CFG_CHECKS[@]+"${CFG_CHECKS[@]}"})

    step "5/5 검증 · 보고서"
    verifyApply "${plan}" "${snapshot_root}" "${APPLY_PRESERVED_BEFORE}" || true

    mkdir -p "${STATE_DIR}"
    chmod 700 "${STATE_DIR}" 2>/dev/null || true
    writeApplyReport "${report}" "${plan}" "${BACKUP_ARCHIVE}"
    say "  보고서: ${report}"
    say "  되돌리기: bash ${HARNESS_REBUILD_ORIGIN:-${BASH_SOURCE[0]}} rollback \"${BACKUP_ARCHIVE}\" --yes"

    rm -f "${APPLY_PRESERVED_BEFORE}" 2>/dev/null || true
    APPLY_PRESERVED_BEFORE=""

    if (( ${#FAILURES[@]} > 0 )); then
        say ""
        say "apply 가 실패로 끝났습니다 (${#FAILURES[@]}건). 반쯤 된 상태는 자동으로 되돌리지 않습니다."
        say "  옛 상태로 되돌리기: bash ${HARNESS_REBUILD_ORIGIN:-${BASH_SOURCE[0]}} rollback \"${BACKUP_ARCHIVE}\" --yes"
        ROLLBACK_HINT_PRINTED=1
        cleanupAnalysisContext
        exit 1
    fi

    say ""
    say "apply 완료. 남은 중복·충돌은 report.md 의 판정을 따르세요."
    cleanupAnalysisContext
}

commandApply() {
    parseCommonOptions "$@"
    rejectPositionals
    [[ -z "${JSON_OUTPUT}" ]] || die "apply 는 --json 을 지원하지 않습니다"
    rejectTokenOptions apply
    requireJq
    requireTar
    loadConfig

    if [[ -n "${ARCHIVE_ARG}" ]]; then
        validateArchive "${ARCHIVE_ARG}"
    fi

    if [[ -n "${DRY_RUN}" ]]; then
        AN_WRITE=0
        runAnalysis "${ARCHIVE_ARG}"
        printPlanSummary "${AN_PLAN_PATH}"
        say ""
        say "dry-run — 백업 · 초기화 · 변경을 하지 않았다."
        cleanupAnalysisContext
        return 0
    fi

    if [[ -z "${ASSUME_YES}" ]]; then
        AN_WRITE=0
        runAnalysis "${ARCHIVE_ARG}"
        printPlanSummary "${AN_PLAN_PATH}"
        cleanupAnalysisContext

        if [[ ! -t 0 ]]; then
            say ""
            say "표준입력이 터미널(TTY) 이 아니어서 계획만 출력하고 끝낸다 — 적용하려면 --yes"
            return 0
        fi

        printf '백업 후 초기화 · 반영을 진행할까요? [y/N] ' >&2
        local answer=""
        IFS= read -r answer || answer=""
        case "${answer}" in
            y | Y | yes | YES) ;;
            *)
                say "취소했습니다 — 아무것도 바꾸지 않았다."
                return 0
                ;;
        esac
    fi

    runApplyActual "${ARCHIVE_ARG}"
}
