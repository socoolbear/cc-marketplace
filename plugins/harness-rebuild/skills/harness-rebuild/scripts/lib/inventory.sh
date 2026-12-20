#!/usr/bin/env bash
# inventory.sh — 현재/백업 상태의 스킬 5계층 · 원하는 플러그인/마켓플레이스 · MCP · 백업 후보를 모은다.

AN_WORK=""
AN_ROOT=""
AN_FROM_ARCHIVE=""
AN_SKILLS_TSV=""
AN_DESIRED_PLUGINS_JSON=""
AN_DESIRED_MARKETS_JSON=""
AN_MCP_JSON=""
AN_KEEP_SKILL_NAMES=()
AN_KEEP_SKILL_PATHS=()
AN_KEEP_TOKENS_BARE=()
AN_KEEP_TOKENS_PLUGIN=()
AN_KEEP_TOKENS_MARKET=()
AN_KEEP_TOKENS_PATH=()

removeTempDirSafe() {
    local dir=$1

    [[ -n "${dir}" && -d "${dir}" ]] || return 0
    case "${dir}" in
        */harness-rebuild.*) ;;
        *) die "임시 폴더가 아닌 곳은 지우지 않습니다: ${dir}" ;;
    esac
    rm -rf "${dir}"
}

initAnalysisContext() {
    AN_WORK=$(makeTempDir)
    AN_ROOT=""
    AN_FROM_ARCHIVE=""

    if [[ -n "${AN_ARCHIVE:-}" ]]; then
        validateArchive "${AN_ARCHIVE}"
        AN_ROOT="${AN_WORK}/archive"
        mkdir -p "${AN_ROOT}"
        chmod 700 "${AN_ROOT}"
        extractArchive "${AN_ARCHIVE}" "${AN_ROOT}"
        AN_FROM_ARCHIVE=1
    fi

    AN_SKILLS_TSV="${AN_WORK}/skills.tsv"
    AN_DESIRED_PLUGINS_JSON="${AN_WORK}/desired-plugins.json"
    AN_DESIRED_MARKETS_JSON="${AN_WORK}/desired-marketplaces.json"
    AN_MCP_JSON="${AN_WORK}/mcp.json"
    : >"${AN_SKILLS_TSV}"
    AN_KEEP_SKILL_NAMES=()
    AN_KEEP_SKILL_PATHS=()
    AN_KEEP_TOKENS_BARE=()
    AN_KEEP_TOKENS_PLUGIN=()
    AN_KEEP_TOKENS_MARKET=()
    AN_KEEP_TOKENS_PATH=()
}

cleanupAnalysisContext() {
    removeTempDirSafe "${AN_WORK}"
    AN_WORK=""
    AN_ROOT=""
}

snapshotPath() {
    local path=$1 member

    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        member="${AN_ROOT}/$(pathToMember "${path}")"
        if [[ -e "${member}" || -L "${member}" ]]; then
            printf '%s\n' "${member}"
            return 0
        fi
        return 1
    fi

    if [[ -e "${path}" || -L "${path}" ]]; then
        printf '%s\n' "${path}"
        return 0
    fi
    return 1
}

livePath() {
    if [[ -e "$1" || -L "$1" ]]; then
        printf '%s\n' "$1"
        return 0
    fi
    return 1
}

currentSettingsFile() {
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        local exists content
        exists=$(jq -r '.settingsExists // false' "${AN_ROOT}/_meta/manifest.json" 2>/dev/null || printf 'true')
        if [[ "${exists}" == "true" && -f "${AN_ROOT}/_meta/settings.json.content" ]]; then
            printf '%s\n' "${AN_ROOT}/_meta/settings.json.content"
            return 0
        fi
        content=$(snapshotPath "${SETTINGS}") || return 1
        [[ -r "${content}" ]] || return 1
        printf '%s\n' "${content}"
        return 0
    fi

    [[ -r "${SETTINGS}" ]] && printf '%s\n' "${SETTINGS}"
}

currentSettingsLink() {
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        if [[ -f "${AN_ROOT}/_meta/settings.json.link" ]]; then
            tr -d '\n' <"${AN_ROOT}/_meta/settings.json.link"
        fi
        return 0
    fi
    [[ -L "${SETTINGS}" ]] && readlink "${SETTINGS}"
}

desiredSettingsFile() {
    if [[ -f "${DOTFILES_SETTINGS}" ]]; then
        printf '%s\n' "${DOTFILES_SETTINGS}"
        return 0
    fi
    currentSettingsFile
}

machineInputFile() {
    if [[ -f "${MACHINE_SETTINGS}" ]]; then
        printf '%s\n' "${MACHINE_SETTINGS}"
        return 0
    fi
    if [[ -n "${AN_ROOT}" ]]; then
        local candidate="${AN_ROOT}/$(pathToMember "${MACHINE_SETTINGS}")"
        if [[ -f "${candidate}" ]]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    fi
    return 1
}

keepInputFile() {
    if [[ -f "${HARNESS_KEEP}" ]]; then
        printf '%s\n' "${HARNESS_KEEP}"
        return 0
    fi
    if [[ -n "${AN_ROOT}" ]]; then
        local candidate="${AN_ROOT}/$(pathToMember "${HARNESS_KEEP}")"
        if [[ -f "${candidate}" ]]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    fi
    return 1
}

#--------------------------------------------------------------------------
# 설치 기록 읽기 — 여러 범위가 있으면 전부 한 줄씩
#--------------------------------------------------------------------------

installedTsvFromFile() {
    local file=$1 out=$2

    : >"${out}"
    [[ -f "${file}" ]] || return 0

    jq -r '
        .plugins // {}
        | to_entries[]
        | .key as $id
        | .value[]?
        | [$id, (.version // ""), (.gitCommitSha // ""), (.installPath // ""), (.scope // "user")]
        | map(if . == "" then "-" else . end)
        | @tsv
    ' "${file}" 2>/dev/null >>"${out}" || true
}

userInstalledIdsFromFile() {
    local file=$1

    [[ -f "${file}" ]] || return 0
    jq -r '
        .plugins // {}
        | to_entries[]
        | select(any(.value[]?; (.scope // "user") == "user"))
        | .key
        | select(endswith("@builtin") | not)
    ' "${file}" 2>/dev/null || true
}

anyInstalledIdsFromFile() {
    local file=$1

    [[ -f "${file}" ]] || return 0
    jq -r '.plugins // {} | keys[]' "${file}" 2>/dev/null || true
}

installedPathsFromTsv() {
    local tsv=$1 out=$2

    [[ -f "${tsv}" ]] || { : >"${out}"; return 0; }
    awk -F'\t' 'NF >= 4 && $4 != "" { print $4 }' "${tsv}" | LC_ALL=C sort -u >"${out}"
}

#--------------------------------------------------------------------------
# 스킬 계층 스캔
#--------------------------------------------------------------------------

skillFileFrontmatterName() {
    local file=$1

    awk '
        BEGIN { in_frontmatter = 0 }
        NR == 1 {
            line = $0
            sub(/\r$/, "", line)
            if (line == "---") {
                in_frontmatter = 1
                next
            }
            exit
        }
        in_frontmatter {
            line = $0
            sub(/\r$/, "", line)
            if (line == "---") exit
            if (line ~ /^name[[:space:]]*:/) {
                value = line
                sub(/^name[[:space:]]*:[[:space:]]*/, "", value)
                sub(/[[:space:]]+$/, "", value)
                if (value ~ /^".*"$/) value = substr(value, 2, length(value) - 2)
                else if (value ~ /^\047.*\047$/) value = substr(value, 2, length(value) - 2)
                print value
                exit
            }
        }
    ' "${file}" 2>/dev/null || true
}

skillRowSkillFile() {
    local layer=$1 path=$2

    [[ "${layer}" != "orphan_cache" ]] || return 1
    [[ -f "${path}/SKILL.md" ]] || return 1
    printf '%s\n' "${path}/SKILL.md"
}

appendSkillRow() {
    local out=$1 layer=$2 name=$3 source=$4 path=$5 hash=$6 orphan=$7 frontmatter_name=${8:-}
    local description_json="null" skill_file

    if skill_file=$(skillRowSkillFile "${layer}" "${path}"); then
        [[ -n "${frontmatter_name}" ]] || frontmatter_name=$(skillFileFrontmatterName "${skill_file}")
        description_json=$(skillFileDescriptionJson "${skill_file}")
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "${layer}" "${name}" "${source}" "${path}" "${hash}" "${orphan}" "${description_json}" "${frontmatter_name}" >>"${out}"
}

scanSkillDirectoryRows() {
    local out=$1 skills_dir=$2 source=$3
    local skill_md path name hash

    for skill_md in "${skills_dir}"/*/SKILL.md; do
        [[ -f "${skill_md}" ]] || continue
        path=$(dirname "${skill_md}")
        name=$(basename "${path}")
        hash=$(hashFile "${skill_md}")
        appendSkillRow "${out}" "workspace" "${name}" "${source}" "${path}" "${hash}" "0"
    done
}

scanWorkspaceSkillsTsv() {
    local out=$1 ws skills_dir ws_root source
    local repo_root representative repo_real candidate seen
    local pending_reprs=()
    local scanned_reprs=()

    for ws in ${WORKSPACE_DIRS[@]+"${WORKSPACE_DIRS[@]}"}; do
        [[ -d "${ws}" ]] || continue
        while IFS= read -r skills_dir; do
            [[ -n "${skills_dir}" && -d "${skills_dir}" ]] || continue
            ws_root="${skills_dir%/.claude/skills}"
            repo_root=$(enclosingRepoRoot "${ws_root}" "${ws}" || true)
            if [[ -n "${repo_root}" ]]; then
                representative=$(repoWorktreeRepresentative "${repo_root}")
                repo_real=$(resolveRealPath "${repo_root}")
                if [[ "${repo_real}" != "${representative}" ]]; then
                    pending_reprs+=("${representative}")
                    continue
                fi
                scanned_reprs+=("${representative}")
            fi
            scanSkillDirectoryRows "${out}" "${skills_dir}" "workspace:${ws_root}"
        done < <(find "${ws}" -maxdepth 4 -type d -path '*/.claude/skills' 2>/dev/null)
    done

    for representative in ${pending_reprs[@]+"${pending_reprs[@]}"}; do
        [[ -n "${representative}" && -d "${representative}/.claude/skills" ]] || continue
        seen=0
        for candidate in ${scanned_reprs[@]+"${scanned_reprs[@]}"}; do
            if [[ "${candidate}" == "${representative}" ]]; then
                seen=1
                break
            fi
        done
        (( seen )) && continue
        scanned_reprs+=("${representative}")
        scanSkillDirectoryRows "${out}" "${representative}/.claude/skills" "workspace:${representative}"
    done
}

resolveRealPath() {
    local path=$1

    if [[ -d "${path}" ]]; then
        (cd "${path}" 2>/dev/null && pwd -P) || printf '%s\n' "${path}"
        return 0
    fi
    printf '%s\n' "${path}"
}

enclosingRepoRoot() {
    local start_dir=$1 boundary=$2 dir boundary_real

    boundary_real=$(resolveRealPath "${boundary}")
    dir=$(resolveRealPath "${start_dir}")
    while [[ -n "${dir}" && ( "${dir}" == "${boundary_real}" || "${dir}" == "${boundary_real}/"* ) ]]; do
        if [[ -e "${dir}/.git" || -L "${dir}/.git" ]]; then
            printf '%s\n' "${dir}"
            return 0
        fi
        [[ "${dir}" == "${boundary_real}" ]] && break
        dir=$(dirname "${dir}")
    done
    return 1
}

worktreeDirMtime() {
    stat -f '%m' "$1" 2>/dev/null || stat -c '%Y' "$1" 2>/dev/null || printf '0'
}

repoWorktreeRepresentative() {
    local repo=$1
    local worktrees_file current_path current_branch current_bare line
    local entry_path entry_branch entry_real cwd_top chosen default_branch main_branch
    local best_path best_mtime entry_mtime

    local common
    common=$(git -C "${repo}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
        printf '%s\n' "$(resolveRealPath "${repo}")"
        return 0
    }
    [[ -n "${common}" ]] || {
        printf '%s\n' "$(resolveRealPath "${repo}")"
        return 0
    }

    worktrees_file=$(makeTempFile)
    current_path=""
    current_branch=""
    current_bare=""
    while IFS= read -r line; do
        case "${line}" in
            worktree\ *)
                current_path="${line#worktree }"
                ;;
            branch\ *)
                current_branch="${line#branch refs/heads/}"
                ;;
            bare*)
                current_bare=1
                ;;
            "")
                if [[ -n "${current_path}" && -z "${current_bare}" ]]; then
                    printf '%s\t%s\n' "${current_path}" "${current_branch}" >>"${worktrees_file}"
                fi
                current_path=""
                current_branch=""
                current_bare=""
                ;;
        esac
    done < <(git -C "${repo}" worktree list --porcelain 2>/dev/null || true)
    if [[ -n "${current_path}" && -z "${current_bare}" ]]; then
        printf '%s\t%s\n' "${current_path}" "${current_branch}" >>"${worktrees_file}"
    fi

    if [[ ! -s "${worktrees_file}" ]]; then
        rm -f "${worktrees_file}"
        printf '%s\n' "$(resolveRealPath "${repo}")"
        return 0
    fi

    chosen=""
    cwd_top=$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null || true)
    if [[ -n "${cwd_top}" ]]; then
        cwd_top=$(resolveRealPath "${cwd_top}")
        while IFS=$'\t' read -r entry_path entry_branch; do
            entry_real=$(resolveRealPath "${entry_path}")
            if [[ "${entry_real}" == "${cwd_top}" ]]; then
                chosen="${entry_real}"
                break
            fi
        done <"${worktrees_file}"
    fi

    if [[ -z "${chosen}" ]]; then
        default_branch=$(git -C "${repo}" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null | sed 's#refs/remotes/origin/##') || true
        if [[ -z "${default_branch}" ]]; then
            if cut -f2 "${worktrees_file}" | command grep -qx "main"; then
                default_branch="main"
            elif cut -f2 "${worktrees_file}" | command grep -qx "master"; then
                default_branch="master"
            fi
        fi
        if [[ -n "${default_branch}" ]]; then
            while IFS=$'\t' read -r entry_path entry_branch; do
                if [[ "${entry_branch}" == "${default_branch}" ]]; then
                    chosen=$(resolveRealPath "${entry_path}")
                    break
                fi
            done <"${worktrees_file}"
        fi
    fi

    if [[ -z "${chosen}" ]]; then
        best_path=""
        best_mtime="-1"
        while IFS=$'\t' read -r entry_path entry_branch; do
            entry_real=$(resolveRealPath "${entry_path}")
            entry_mtime=$(worktreeDirMtime "${entry_real}")
            if [[ "${entry_mtime}" -gt "${best_mtime}" ]] || { [[ "${entry_mtime}" == "${best_mtime}" && ( -z "${best_path}" || "${entry_real}" < "${best_path}" ) ]]; }; then
                best_path="${entry_real}"
                best_mtime="${entry_mtime}"
            fi
        done <"${worktrees_file}"
        chosen="${best_path}"
    fi

    rm -f "${worktrees_file}"
    if [[ -n "${chosen}" ]]; then
        printf '%s\n' "${chosen}"
    else
        printf '%s\n' "$(resolveRealPath "${repo}")"
    fi
}

cacheVersionDirInUse() {
    local version_dir=$1 paths_file=$2 installed_path

    while IFS= read -r installed_path; do
        [[ -n "${installed_path}" ]] || continue
        if [[ "${installed_path}" == "${version_dir}" || "${installed_path}" == "${version_dir}/"* ]]; then
            return 0
        fi
    done <"${paths_file}"
    return 1
}

scanLiveSkillLayersTsv() {
    local out=$1
    local temp_tsv temp_paths file line
    local user_skills_dir skills_dir skill_md name path hash
    local cache_root version_dir relative marketplace plugin version orphan
    local install_root installed_id

    : >"${out}"
    user_skills_dir="${CLAUDE_DIR}/skills"

    if [[ -d "${user_skills_dir}" ]]; then
        for skill_md in "${user_skills_dir}"/*/SKILL.md; do
            [[ -f "${skill_md}" ]] || continue
            path=$(dirname "${skill_md}")
            name=$(basename "${path}")
            [[ "${name}" == "synced" ]] && continue
            hash=$(hashFile "${skill_md}")
            appendSkillRow "${out}" "user" "${name}" "user" "${path}" "${hash}" "0"
        done
    fi

    scanWorkspaceSkillsTsv "${out}"

    if [[ -n "${AN_WORK}" ]]; then
        temp_tsv="${AN_WORK}/installed-scan.tsv"
        temp_paths="${AN_WORK}/installed-paths.txt"
    else
        temp_tsv=$(makeTempFile)
        temp_paths=$(makeTempFile)
    fi
    installedTsvFromFile "${INSTALLED}" "${temp_tsv}"
    installedPathsFromTsv "${temp_tsv}" "${temp_paths}"

    while IFS=$'\t' read -r installed_id version commit_field install_root scope_field; do
        [[ -n "${installed_id}" && -n "${install_root}" && "${install_root}" != "-" && -d "${install_root}/skills" ]] || continue
        for skill_md in "${install_root}"/skills/*/SKILL.md; do
            [[ -f "${skill_md}" ]] || continue
            path=$(dirname "${skill_md}")
            name=$(basename "${path}")
            hash=$(hashFile "${skill_md}")
            appendSkillRow "${out}" "plugin" "${name}" "plugin:${installed_id}" "${path}" "${hash}" "0"
        done
    done <"${temp_tsv}"

    cache_root="${CLAUDE_DIR}/plugins/cache"
    if [[ -d "${cache_root}" ]]; then
        while IFS= read -r version_dir; do
            [[ -n "${version_dir}" && -d "${version_dir}" ]] || continue
            relative="${version_dir#"${cache_root}/"}"
            [[ "${relative}" == */*/* ]] || continue
            marketplace="${relative%%/*}"
            relative="${relative#*/}"
            plugin="${relative%%/*}"
            version="${relative#*/}"
            orphan=0
            if ! cacheVersionDirInUse "${version_dir}" "${temp_paths}"; then
                orphan=1
                appendSkillRow "${out}" "orphan_cache" "-" "cache" "${version_dir}" "-" "1"
            fi

            for skill_md in "${version_dir}"/skills/*/SKILL.md; do
                [[ -f "${skill_md}" ]] || continue
                path=$(dirname "${skill_md}")
                name=$(basename "${path}")
                hash=$(hashFile "${skill_md}")
                appendSkillRow "${out}" "plugin_cache" "${name}" "plugin:${plugin}@${marketplace}" "${path}" "${hash}" "${orphan}"
            done
        done < <(find "${cache_root}" -mindepth 3 -maxdepth 3 -type d 2>/dev/null | LC_ALL=C sort)
    fi

    local marketplaces_root="${CLAUDE_DIR}/plugins/marketplaces"
    if [[ -d "${marketplaces_root}" ]]; then
        local marketplace_copy plugin_copy
        for skill_md in "${marketplaces_root}"/*/plugins/*/skills/*/SKILL.md; do
            [[ -f "${skill_md}" ]] || continue
            path=$(dirname "${skill_md}")
            name=$(basename "${path}")
            hash=$(hashFile "${skill_md}")
            marketplace_copy=$(printf '%s\n' "${path#${marketplaces_root}/}" | cut -d/ -f1)
            plugin_copy=$(printf '%s\n' "${path#${marketplaces_root}/}" | cut -d/ -f3)
            appendSkillRow "${out}" "marketplace_source" "${name}" "marketplace:${marketplace_copy}/${plugin_copy}" "${path}" "${hash}" "0"
        done
    fi

    rm -f "${temp_tsv}" "${temp_paths}" 2>/dev/null || true
}

writeSkillLayersMeta() {
    local out=$1

    mkdir -p "$(dirname "${out}")"
    scanLiveSkillLayersTsv "${out}"
}

collectSkillsTsv() {
    local out=$1

    : >"${out}"

    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        local snap_skills="${AN_ROOT}/$(pathToMember "${CLAUDE_DIR}/skills")"
        local skill_md path name hash orig_dir frontmatter_name
        if [[ -d "${snap_skills}" ]]; then
            for skill_md in "${snap_skills}"/*/SKILL.md; do
                [[ -f "${skill_md}" ]] || continue
                path=$(dirname "${skill_md}")
                name=$(basename "${path}")
                [[ "${name}" == "synced" ]] && continue
                orig_dir=$(memberToPath "${path#"${AN_ROOT}/"}")
                hash=$(hashFile "${skill_md}")
                frontmatter_name=$(skillFileFrontmatterName "${skill_md}")
                appendSkillRow "${out}" "user" "${name}" "user" "${orig_dir}" "${hash}" "0" "${frontmatter_name}"
            done
        fi

        if [[ -f "${AN_ROOT}/_meta/skill-layers.tsv" ]]; then
            awk -F'\t' '$1 == "plugin" || $1 == "plugin_cache" || $1 == "marketplace_source" || $1 == "orphan_cache"' \
                "${AN_ROOT}/_meta/skill-layers.tsv" >>"${out}"
        fi

        scanWorkspaceSkillsTsv "${out}"
    else
        scanLiveSkillLayersTsv "${out}"
    fi

    LC_ALL=C sort -u -o "${out}" "${out}"
}

#--------------------------------------------------------------------------
# 원하는 상태 — 플러그인 · 마켓플레이스 · 지킬 목록
#--------------------------------------------------------------------------

addDesiredPluginLog() {
    local log=$1 id=$2 version=$3 optional=$4 source=$5
    local optional_json="false"

    [[ -z "${id}" || "${id}" == *@builtin ]] && return 0
    [[ -n "${optional}" && "${optional}" != "0" ]] && optional_json="true"

    jq -cn --arg id "${id}" --arg version "${version}" --arg source "${source}" --argjson optional "${optional_json}" \
        '{id: $id, version: $version, optional: $optional, sources: [$source]}' >>"${log}"
}

addDesiredMarketLog() {
    local log=$1 name=$2 source=$3 source_label=$4

    [[ -n "${name}" ]] || return 0
    jq -cn --arg name "${name}" --arg source "${source}" --arg source_label "${source_label}" \
        '{name: $name, source: $source, sources: [$source_label]}' >>"${log}"
}

marketSourceFromJson() {
    local entry_json=$1

    jq -r '
        (.source // .) as $s
        | if ($s | type) == "string" then $s
          elif $s.source == "github" then ($s.repo // "")
          elif $s.source == "directory" then ($s.path // "")
          elif $s.source == "git" or $s.source == "url" then ($s.url // "")
          elif $s.source == "npm" then ($s.package // "")
          else ($s.url // $s.repo // $s.path // "") end
        | . + (empty)
    ' <<<"${entry_json}" 2>/dev/null || true
}

marketSourceArgFromObject() {
    local entry_json=$1

    jq -r '
        (.source // .) as $s
        | (
            if ($s | type) == "string" then $s
            elif $s.source == "github" then ($s.repo // "")
            elif $s.source == "directory" then ($s.path // "")
            elif $s.source == "git" or $s.source == "url" then ($s.url // "")
            elif $s.source == "npm" then ($s.package // "")
            else ($s.url // $s.repo // $s.path // "") end
          )
          + (if ($s | type) == "object" and ($s.ref // "") != "" then "#" + $s.ref else "" end)
    ' <<<"${entry_json}" 2>/dev/null || true
}

addPluginsFromSettingsFile() {
    local file=$1 label=$2 log=$3 id

    [[ -f "${file}" ]] || return 0
    while IFS= read -r id; do
        [[ -n "${id}" ]] && addDesiredPluginLog "${log}" "${id}" "" "0" "${label}"
    done < <(jq -r '.enabledPlugins // {} | to_entries[] | select(.value == true) | .key | select(endswith("@builtin") | not)' "${file}" 2>/dev/null || true)
}

addMarketsFromSettingsFile() {
    local file=$1 label=$2 log=$3 name source

    [[ -f "${file}" ]] || return 0
    while IFS=$'\t' read -r name source; do
        [[ -n "${name}" ]] || continue
        addDesiredMarketLog "${log}" "${name}" "${source}" "${label}"
    done < <(jq -r '
        .extraKnownMarketplaces // {}
        | to_entries[]
        | .key as $name
        | .value.source as $s
        | [$name, (
            (if ($s | type) == "string" then $s
             elif $s.source == "github" then ($s.repo // "")
             elif $s.source == "directory" then ($s.path // "")
             elif $s.source == "git" or $s.source == "url" then ($s.url // "")
             elif $s.source == "npm" then ($s.package // "")
             else ($s.url // $s.repo // $s.path // "") end)
            + (if ($s | type) == "object" and ($s.ref // "") != "" then "#" + $s.ref else "" end)
        )] | @tsv
    ' "${file}" 2>/dev/null || true)
}

knownMarketNamesFromFile() {
    local file=$1

    [[ -f "${file}" ]] || return 0
    jq -r 'keys[]' "${file}" 2>/dev/null || true
}

knownMarketSourceFromFile() {
    local file=$1 name=$2 entry

    [[ -f "${file}" ]] || return 0
    entry=$(jq -c --arg name "${name}" '.[$name].source // empty' "${file}" 2>/dev/null || true)
    [[ -n "${entry}" && "${entry}" != "null" ]] || return 0
    marketSourceArgFromObject "${entry}"
}

readHarnessKeepTokens() {
    local keep_file line expanded

    keep_file=$(keepInputFile) || return 0
    while IFS= read -r line; do
        line="${line%%#*}"
        line=$(printf '%s\n' "${line}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [[ -n "${line}" ]] || continue

        expanded=$(expandHome "${line}")
        if [[ "${expanded}" == */ && "${expanded}" != / ]]; then
            expanded=${expanded%/}
        fi

        case "${expanded}" in
            /*)
                AN_KEEP_TOKENS_PATH+=("${expanded}")
                AN_KEEP_SKILL_NAMES+=("$(basename "${expanded}")")
                AN_KEEP_SKILL_PATHS+=("${expanded}")
                ;;
            *@*)
                AN_KEEP_TOKENS_PLUGIN+=("${expanded}")
                AN_KEEP_TOKENS_MARKET+=("${expanded##*@}")
                AN_KEEP_SKILL_NAMES+=("${expanded}")
                ;;
            */*)
                AN_KEEP_TOKENS_PATH+=("${expanded}")
                AN_KEEP_TOKENS_BARE+=("$(basename "${expanded}")")
                AN_KEEP_SKILL_NAMES+=("$(basename "${expanded}")")
                AN_KEEP_SKILL_PATHS+=("${expanded}")
                ;;
            *)
                AN_KEEP_TOKENS_BARE+=("${expanded}")
                AN_KEEP_SKILL_NAMES+=("${expanded}")
                ;;
        esac
    done <"${keep_file}"
}

addRequiresFromWorkspace() {
    local plugin_log=$1 market_log=$2 ws require_file line token plugin_id version optional source

    for ws in ${WORKSPACE_DIRS[@]+"${WORKSPACE_DIRS[@]}"}; do
        [[ -d "${ws}" ]] || continue
        while IFS= read -r require_file; do
            [[ -n "${require_file}" ]] || continue
            while IFS= read -r line; do
                line="${line%%#*}"
                line=$(printf '%s\n' "${line}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
                [[ -n "${line}" ]] || continue

                set -f
                # shellcheck disable=SC2086 # 공백으로 나눠 읽는다 — glob 은 막았다
                set -- ${line}
                set +f
                [[ "${1:-}" == "plugin" && -n "${2:-}" ]] || continue
                plugin_id=$2
                [[ "${plugin_id}" == *@* ]] || continue
                version=""
                optional="0"
                shift 2
                for token in "$@"; do
                    if [[ "${token}" == "optional" ]]; then
                        optional="1"
                    elif [[ -z "${version}" ]]; then
                        version="${token}"
                    fi
                done
                source="requires:${require_file}"
                addDesiredPluginLog "${plugin_log}" "${plugin_id}" "${version}" "${optional}" "${source}"
            done <"${require_file}"
        done < <(find "${ws}" -maxdepth 3 -type f -name requires.txt 2>/dev/null | LC_ALL=C sort)
    done
}

configureKeepLists() {
    local token

    readHarnessKeepTokens
    for token in ${CFG_KEEP_PLUGINS[@]+"${CFG_KEEP_PLUGINS[@]}"}; do
        if [[ "${token}" == *@* ]]; then
            AN_KEEP_TOKENS_PLUGIN+=("${token}")
            AN_KEEP_TOKENS_MARKET+=("${token##*@}")
        else
            AN_KEEP_TOKENS_BARE+=("${token}")
        fi
    done

    for token in ${CFG_KEEP_MARKETPLACES[@]+"${CFG_KEEP_MARKETPLACES[@]}"}; do
        AN_KEEP_TOKENS_MARKET+=("${token}")
    done

    for token in ${CFG_KEEP_SKILLS[@]+"${CFG_KEEP_SKILLS[@]}"}; do
        AN_KEEP_SKILL_NAMES+=("${token}")
        if [[ "${token}" == */* ]]; then
            AN_KEEP_SKILL_PATHS+=("${token}")
            AN_KEEP_SKILL_NAMES+=("$(basename "${token}")")
        fi
    done
}

buildKnownSourceMap() {
    local out=$1 live_known backup_known entry_json name source

    echo '{}' >"${out}"
    local names_file="${AN_WORK}/known-names.txt"
    : >"${names_file}"

    if [[ -f "${KNOWN}" ]]; then
        knownMarketNamesFromFile "${KNOWN}" >>"${names_file}"
    fi
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        local backup_known_snap="${AN_ROOT}/$(pathToMember "${KNOWN}")"
        if [[ -f "${backup_known_snap}" ]]; then
            knownMarketNamesFromFile "${backup_known_snap}" >>"${names_file}"
        fi
    fi
    LC_ALL=C sort -u -o "${names_file}" "${names_file}"

    while IFS= read -r name; do
        [[ -n "${name}" ]] || continue
        source=""
        if [[ -f "${KNOWN}" ]]; then
            source=$(knownMarketSourceFromFile "${KNOWN}" "${name}")
        fi
        if [[ -z "${source}" && "${AN_FROM_ARCHIVE}" == 1 ]]; then
            local backup_known_snap2="${AN_ROOT}/$(pathToMember "${KNOWN}")"
            if [[ -f "${backup_known_snap2}" ]]; then
                source=$(knownMarketSourceFromFile "${backup_known_snap2}" "${name}")
            fi
        fi
        [[ -n "${source}" ]] || continue
        jq --arg name "${name}" --arg source "${source}" '.[$name] = $source' "${out}" >"${out}.tmp"
        mv -f "${out}.tmp" "${out}"
    done <"${names_file}"
}

buildDesiredInventory() {
    local plugins_log="${AN_WORK}/desired-plugins.ndjson"
    local markets_log="${AN_WORK}/desired-markets.ndjson"
    local settings_desired machine_file config_plugin token name source id version optional
    local temp_file known_names_file plugin_ids_file market_names_file

    : >"${plugins_log}"
    : >"${markets_log}"
    configureKeepLists

    settings_desired=$(desiredSettingsFile) || true
    if [[ -n "${settings_desired}" ]]; then
        addPluginsFromSettingsFile "${settings_desired}" "settings" "${plugins_log}"
        addMarketsFromSettingsFile "${settings_desired}" "settings" "${markets_log}"
    fi

    machine_file=$(machineInputFile) || true
    if [[ -n "${machine_file}" ]]; then
        addPluginsFromSettingsFile "${machine_file}" "machine" "${plugins_log}"
        addMarketsFromSettingsFile "${machine_file}" "machine" "${markets_log}"
    fi

    for token in ${CFG_KEEP_PLUGINS[@]+"${CFG_KEEP_PLUGINS[@]}"}; do
        if [[ "${token}" == *@* ]]; then
            addDesiredPluginLog "${plugins_log}" "${token}" "" "0" "keep_plugins"
        fi
    done

    for token in ${AN_KEEP_TOKENS_PLUGIN[@]+"${AN_KEEP_TOKENS_PLUGIN[@]}"}; do
        addDesiredPluginLog "${plugins_log}" "${token}" "" "0" "harness-keep"
    done

    for token in ${AN_KEEP_TOKENS_MARKET[@]+"${AN_KEEP_TOKENS_MARKET[@]}"}; do
        addDesiredMarketLog "${markets_log}" "${token}" "" "harness-keep"
    done

    addRequiresFromWorkspace "${plugins_log}" "${markets_log}"

    # 설치 기록에서 id 목록을 모아 harness-keep 의 맨이름 · keep_plugins 맨이름을 플러그인 id 로 해석한다.
    plugin_ids_file="${AN_WORK}/installed-ids.txt"
    : >"${plugin_ids_file}"
    if [[ -f "${INSTALLED}" ]]; then
        anyInstalledIdsFromFile "${INSTALLED}" >>"${plugin_ids_file}"
    fi
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        temp_file="${AN_ROOT}/$(pathToMember "${INSTALLED}")"
        if [[ -f "${temp_file}" ]]; then
            anyInstalledIdsFromFile "${temp_file}" >>"${plugin_ids_file}"
        fi
    fi
    LC_ALL=C sort -u -o "${plugin_ids_file}" "${plugin_ids_file}"

    known_names_file="${AN_WORK}/desired-known-names.txt"
    : >"${known_names_file}"
    if [[ -f "${KNOWN}" ]]; then
        knownMarketNamesFromFile "${KNOWN}" >>"${known_names_file}"
    fi
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        temp_file="${AN_ROOT}/$(pathToMember "${KNOWN}")"
        if [[ -f "${temp_file}" ]]; then
            knownMarketNamesFromFile "${temp_file}" >>"${known_names_file}"
        fi
    fi
    for token in ${AN_KEEP_TOKENS_MARKET[@]+"${AN_KEEP_TOKENS_MARKET[@]}"}; do
        printf '%s\n' "${token}" >>"${known_names_file}"
    done
    LC_ALL=C sort -u -o "${known_names_file}" "${known_names_file}"

    for token in ${AN_KEEP_TOKENS_BARE[@]+"${AN_KEEP_TOKENS_BARE[@]}"}; do
        [[ -n "${token}" ]] || continue
        if grep -qxF -- "${token}" "${known_names_file}"; then
            addDesiredMarketLog "${markets_log}" "${token}" "" "harness-keep"
        fi
        while IFS= read -r id; do
            [[ -n "${id}" ]] || continue
            if [[ "${id%@*}" == "${token}" ]]; then
                addDesiredPluginLog "${plugins_log}" "${id}" "" "0" "harness-keep"
            fi
        done <"${plugin_ids_file}"
    done

    # 서로 다른 입력의 같은 플러그인을 합친다.
    jq -s '
        group_by(.id)
        | map({
            id: .[0].id,
            name: (.[0].id | split("@")[0]),
            marketplace: (.[0].id | split("@") | last),
            version: ((map(.version) | map(select(. != "")) | first) // ""),
            optional: (map(.optional) | all),
            sources: (map(.sources[]) | unique)
        })
        | sort_by(.id)
    ' "${plugins_log}" >"${AN_DESIRED_PLUGINS_JSON}"

    # 원하는 플러그인의 마켓플레이스도 등록 목록에 든다.
    while IFS=$'\t' read -r id name; do
        [[ -n "${id}" ]] || continue
        marketplace="${id##*@}"
        addDesiredMarketLog "${markets_log}" "${marketplace}" "" "plugin:${id}"
    done < <(jq -r '.[] | [.id, .name] | @tsv' "${AN_DESIRED_PLUGINS_JSON}")

    buildKnownSourceMap "${AN_WORK}/known-sources.json"

    jq -s --slurpfile known "${AN_WORK}/known-sources.json" '
        group_by(.name)
        | map({
            name: .[0].name,
            source: ((map(.source) | map(select(. != "")) | first // "") as $s
                     | if $s != "" then $s else ($known[0][.[0].name] // "") end),
            sources: (map(.sources[]) | unique)
        })
        | sort_by(.name)
    ' "${markets_log}" >"${AN_DESIRED_MARKETS_JSON}"
}

#--------------------------------------------------------------------------
# MCP
#--------------------------------------------------------------------------

collectMcpInventory() {
    local out=$1
    local live_file="" backup_file="" universe_file=""
    local names_file="${AN_WORK}/mcp-universe-names.txt"
    local keep_file="${AN_WORK}/mcp-keep.txt"
    local drop_file="${AN_WORK}/mcp-drop.txt"
    local desired_file="${AN_WORK}/mcp-desired.txt"
    local live_names_file="${AN_WORK}/mcp-live-names.txt"
    local servers_ndjson="${AN_WORK}/mcp-servers.ndjson"
    local dup_ndjson="${AN_WORK}/mcp-dups.ndjson"
    local name token value hash kind line

    : >"${servers_ndjson}"
    : >"${dup_ndjson}"
    : >"${names_file}"
    : >"${keep_file}"
    : >"${drop_file}"
    : >"${desired_file}"
    : >"${live_names_file}"

    if [[ -f "${CLAUDE_JSON}" ]]; then
        live_file="${CLAUDE_JSON}"
        jq -r '.mcpServers // {} | keys[]' "${live_file}" 2>/dev/null | LC_ALL=C sort -u >"${live_names_file}" || true
    fi

    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        backup_file="${AN_ROOT}/$(pathToMember "${CLAUDE_JSON}")"
        [[ -f "${backup_file}" ]] || backup_file=""
        universe_file="${backup_file}"
    else
        universe_file="${live_file}"
    fi

    if [[ -n "${universe_file}" ]]; then
        jq -r '.mcpServers // {} | keys[]' "${universe_file}" 2>/dev/null | LC_ALL=C sort -u >"${names_file}" || true
    fi

    for token in ${CFG_KEEP_MCP[@]+"${CFG_KEEP_MCP[@]}"} ${AN_KEEP_TOKENS_BARE[@]+"${AN_KEEP_TOKENS_BARE[@]}"} ${AN_KEEP_TOKENS_PLUGIN[@]+"${AN_KEEP_TOKENS_PLUGIN[@]}"}; do
        [[ -n "${token}" ]] || continue
        if grep -qxF -- "${token}" "${names_file}"; then
            printf '%s\n' "${token}" >>"${keep_file}"
        fi
    done
    LC_ALL=C sort -u -o "${keep_file}" "${keep_file}"

    for token in ${CFG_DROP_MCP[@]+"${CFG_DROP_MCP[@]}"}; do
        [[ -n "${token}" ]] && printf '%s\n' "${token}" >>"${drop_file}"
    done
    LC_ALL=C sort -u -o "${drop_file}" "${drop_file}"

    if [[ -s "${keep_file}" ]]; then
        LC_ALL=C comm -12 "${keep_file}" "${names_file}" | LC_ALL=C comm -23 - "${drop_file}" >"${desired_file}" || true
    else
        LC_ALL=C comm -23 "${names_file}" "${drop_file}" >"${desired_file}" || true
    fi

    while IFS= read -r name; do
        [[ -n "${name}" ]] || continue
        if grep -qxF -- "${name}" "${desired_file}"; then
            if grep -qxF -- "${name}" "${live_names_file}"; then
                jq -cn --arg name "${name}" '{name: $name, action: "keep", hasCurrent: true, hasBackup: true}' >>"${servers_ndjson}"
            else
                jq -cn --arg name "${name}" '{name: $name, action: "restore", hasCurrent: false, hasBackup: true}' >>"${servers_ndjson}"
            fi
        elif grep -qxF -- "${name}" "${live_names_file}"; then
            jq -cn --arg name "${name}" '{name: $name, action: "remove", hasCurrent: true, hasBackup: false}' >>"${servers_ndjson}"
        else
            jq -cn --arg name "${name}" '{name: $name, action: "remove", hasCurrent: false, hasBackup: true}' >>"${servers_ndjson}"
        fi
    done <"${names_file}"

    # 같은 command/url 을 쓰는 다른 이름을 보고한다 — 값은 해시로만 남긴다.
    if [[ -n "${universe_file}" ]]; then
        local raw_file="${AN_WORK}/mcp-raw.tsv"
        local grouped_file="${AN_WORK}/mcp-group.tsv"
        : >"${raw_file}"
        : >"${grouped_file}"
        while IFS=$'\t' read -r name value; do
            [[ -n "${name}" ]] || continue
            kind="${value%%:*}"
            hash=$(printf '%s' "${value}" | hashText)
            printf '%s\t%s\t%s\n' "${kind}" "${hash}" "${name}" >>"${raw_file}"
        done < <(jq -r '
            .mcpServers // {}
            | to_entries[]
            | .key as $name
            | .value as $v
            | [$name, (
                if $v.command then "command:" + ($v.command | tostring)
                elif $v.url then "url:" + ($v.url | tostring)
                else "other:" + ($v | tojson) end
            )] | @tsv
        ' "${universe_file}" 2>/dev/null || true)

        if [[ -s "${raw_file}" ]]; then
            LC_ALL=C sort "${raw_file}" | awk -F'\t' '
                {
                    key = $1 "\t" $2
                    count[key]++
                    names[key] = (key in names ? names[key] "," $3 : $3)
                }
                END {
                    for (key in count) if (count[key] > 1) print key "\t" names[key]
                }
            ' >"${grouped_file}"

            while IFS=$'\t' read -r kind hash name; do
                [[ -n "${kind}" ]] || continue
                jq -cn --arg kind "${kind}" --arg hash "${hash}" --arg names "${name}" \
                    '{kind: $kind, hash: $hash, names: ($names | split(",") | sort)}' >>"${dup_ndjson}"
            done <"${grouped_file}"
        fi
    fi

    jq -R -s 'split("\n") | map(select(length > 0)) | sort' "${desired_file}" >"${AN_WORK}/mcp-desired.json"
    jq -n \
        --slurpfile servers "${servers_ndjson}" \
        --slurpfile duplicates "${dup_ndjson}" \
        --slurpfile desired "${AN_WORK}/mcp-desired.json" \
        '{
            servers: ($servers | sort_by(.name)),
            desired: $desired[0],
            duplicates: ($duplicates | sort_by(.kind, .hash))
        }' >"${out}"
}
