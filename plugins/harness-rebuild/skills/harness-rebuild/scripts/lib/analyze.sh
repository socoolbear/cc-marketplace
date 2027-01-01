#!/usr/bin/env bash
# analyze.sh — 원하는 상태와 현재/백업 상태를 견주어 plan.json 과 report.md 를 만든다.
# 값을 출력하지 않는다 — 설정 차이는 키 이름만, MCP 중복은 해시만 남긴다.

AN_WRITE=1
AN_PLAN_PATH=""
AN_REPORT_PATH=""

writeLinesArray() {
    local out=$1
    shift

    : >"${out}"
    if (( $# > 0 )); then
        printf '%s\n' "$@" | LC_ALL=C sort -u >"${out}"
    fi
}

linesToJsonArray() {
    local file=$1 out=$2

    jq -R -s 'split("\n") | map(select(length > 0)) | sort' "${file}" >"${out}"
}

writeJsonPaths() {
    local file=$1 out=$2

    : >"${out}"
    [[ -f "${file}" ]] || return 0
    if ! jq -e 'type == "object"' "${file}" >/dev/null 2>&1; then
        return 0
    fi
    jq -r 'paths as $p | select(($p | length) > 0) | [($p | map(tostring) | join(".")), (getpath($p) | type)] | @tsv' "${file}" 2>/dev/null \
        | LC_ALL=C sort -u >"${out}" || true
}

buildSettingsDiff() {
    local out=$1 current_file="" desired_file="" current_link=""
    local current_paths="${AN_WORK}/settings-current.tsv"
    local desired_paths="${AN_WORK}/settings-desired.tsv"
    local diff_rows="${AN_WORK}/settings-diff-rows.tsv"
    local current_exists=false desired_exists=false

    current_file=$(currentSettingsFile) || true
    desired_file=$(desiredSettingsFile) || true

    [[ -n "${current_file}" ]] && current_exists=true
    [[ -n "${desired_file}" ]] && desired_exists=true
    current_link=$(currentSettingsLink || true)

    writeJsonPaths "${current_file}" "${current_paths}"
    writeJsonPaths "${desired_file}" "${desired_paths}"

    awk -F'\t' '
        FNR == NR { cur[$1] = $2; next }
        { des[$1] = $2 }
        END {
            for (path in cur) {
                if (!(path in des)) print "only-current\t" path "\t" cur[path] "\t-"
                else if (cur[path] != des[path]) print "changed-type\t" path "\t" cur[path] "\t" des[path]
            }
            for (path in des) if (!(path in cur)) print "only-desired\t" path "\t-\t" des[path]
        }
    ' "${current_paths}" "${desired_paths}" | LC_ALL=C sort -k1,1 -k2,2 >"${diff_rows}"

    jq -n \
        --arg currentPath "${current_file}" \
        --arg desiredPath "${desired_file}" \
        --arg currentLink "${current_link}" \
        --argjson currentExists "${current_exists}" \
        --argjson desiredExists "${desired_exists}" \
        --argjson currentCount "$(wc -l <"${current_paths}" | tr -d ' ')" \
        --argjson desiredCount "$(wc -l <"${desired_paths}" | tr -d ' ')" \
        --argjson onlyCurrent "$(awk -F'\t' '$1=="only-current" {print $2}' "${diff_rows}" | jq -R -s 'split("\n") | map(select(length > 0)) | sort')" \
        --argjson onlyDesired "$(awk -F'\t' '$1=="only-desired" {print $2}' "${diff_rows}" | jq -R -s 'split("\n") | map(select(length > 0)) | sort')" \
        --argjson changedType "$(awk -F'\t' '$1=="changed-type" {print $2 " (" $3 " → " $4 ")"}' "${diff_rows}" | jq -R -s 'split("\n") | map(select(length > 0)) | sort')" \
        '{
            currentPath: (if $currentPath == "" then null else $currentPath end),
            desiredPath: (if $desiredPath == "" then null else $desiredPath end),
            currentLink: (if $currentLink == "" then null else $currentLink end),
            currentExists: $currentExists,
            desiredExists: $desiredExists,
            currentKeyCount: $currentCount,
            desiredKeyCount: $desiredCount,
            onlyCurrent: $onlyCurrent,
            onlyDesired: $onlyDesired,
            changedType: $changedType,
            valuesMasked: true
        }' >"${out}"
}

pluginMapFromFile() {
    local file=$1 out=$2

    if [[ ! -f "${file}" ]]; then
        echo '{}' >"${out}"
        return 0
    fi

    jq '
        (.plugins // {})
        | to_entries
        | map(
            .key as $id
            | ([.value[]? | select((.scope // "user") == "user")] | last // null) as $entry
            | select($entry != null)
            | {key: $id, value: {
                version: ($entry.version // ""),
                gitCommitSha: ($entry.gitCommitSha // ""),
                installPath: ($entry.installPath // "")
              }}
        )
        | from_entries
    ' "${file}" >"${out}" 2>/dev/null || echo '{}' >"${out}"
}

knownNamesJsonFromFile() {
    local file=$1 out=$2

    if [[ ! -f "${file}" ]]; then
        echo '[]' >"${out}"
        return 0
    fi
    jq -r 'keys[]' "${file}" 2>/dev/null | jq -R -s 'split("\n") | map(select(length > 0)) | sort' >"${out}" || echo '[]' >"${out}"
}

buildPluginClassification() {
    local desired=$1 live=$2 backup=$3 out=$4

    jq -n --slurpfile desired "${desired}" --slurpfile live "${live}" --slurpfile backup "${backup}" '
        $desired[0] as $want
        | $live[0] as $liveMap
        | $backup[0] as $backupMap
        | ($want | map(.id)) as $wantIds
        | ($liveMap | keys | map(select(endswith("@builtin") | not))) as $liveIds
        | ($backupMap | keys | map(select(endswith("@builtin") | not))) as $backupIds
        | ($want | map(
            . as $d
            | if ($liveIds | index($d.id)) != null then
                {
                    id: $d.id, action: "keep", desiredVersion: $d.version,
                    installedVersion: ($liveMap[$d.id].version // ""),
                    needsUpdate: (($d.version != "") and (($liveMap[$d.id].version // "") != $d.version)),
                    sources: $d.sources, optional: $d.optional
                }
              elif ($backupIds | index($d.id)) != null then
                {
                    id: $d.id, action: "restore", desiredVersion: $d.version,
                    installedVersion: ($backupMap[$d.id].version // ""),
                    needsUpdate: false, sources: $d.sources, optional: $d.optional
                }
              else
                {
                    id: $d.id, action: "install", desiredVersion: $d.version,
                    installedVersion: "", needsUpdate: false, sources: $d.sources, optional: $d.optional
                }
              end
        )) as $wanted
        | (
            [ $liveIds[] as $id | select(($wantIds | index($id)) == null) |
                {id: $id, action: "remove",
                 presentIn: (if ($backupIds | index($id)) != null then "current+backup" else "current" end),
                 installedVersion: ($liveMap[$id].version // ""),
                 reason: "desired 목록에 없음"}
            ]
            + [ $backupIds[] as $id | select((($wantIds | index($id)) == null) and (($liveIds | index($id)) == null)) |
                {id: $id, action: "remove", presentIn: "backup",
                 installedVersion: ($backupMap[$id].version // ""),
                 reason: "desired 목록에 없음 — 복원하지 않음"}
            ]
        ) as $removals
        | {
            keep: ($wanted | map(select(.action == "keep"))),
            install: ($wanted | map(select(.action == "install"))),
            restore: ($wanted | map(select(.action == "restore"))),
            remove: $removals,
            all: ($wanted + $removals | sort_by(.id))
        }' >"${out}"
}

buildMarketClassification() {
    local desired=$1 liveNames=$2 backupNames=$3 out=$4

    jq -n --slurpfile desired "${desired}" --slurpfile live "${liveNames}" --slurpfile backup "${backupNames}" '
        $desired[0] as $want
        | ($want | map(.name)) as $wantNames
        | $live[0] as $liveNames
        | $backup[0] as $backupNames
        | ($want | map(
            . as $m
            | if ($liveNames | index($m.name)) != null then
                {name: $m.name, action: "keep", source: $m.source, sources: $m.sources}
              else
                {name: $m.name, action: "register", source: $m.source, sources: $m.sources,
                 inBackup: (($backupNames | index($m.name)) != null)}
              end
        )) as $wanted
        | (
            [ $liveNames[] as $name | select(($wantNames | index($name)) == null) |
                {name: $name, action: "remove",
                 presentIn: (if ($backupNames | index($name)) != null then "current+backup" else "current" end),
                 reason: "desired 목록에 없음"}
            ]
            + [ $backupNames[] as $name | select((($wantNames | index($name)) == null) and (($liveNames | index($name)) == null)) |
                {name: $name, action: "remove", presentIn: "backup",
                 reason: "desired 목록에 없음 — 복원하지 않음"}
            ]
        ) as $removals
        | {
            keep: ($wanted | map(select(.action == "keep"))),
            register: ($wanted | map(select(.action == "register"))),
            remove: $removals,
            all: ($wanted + $removals | sort_by(.name))
        }' >"${out}"
}

buildSkillsClassification() {
    local tsv=$1 keep_names_json=$2 keep_paths_json=$3 drop_names_json=$4 drop_paths_json=$5 out=$6

    jq -R -s \
        --slurpfile keepNames "${keep_names_json}" \
        --slurpfile keepPaths "${keep_paths_json}" \
        --slurpfile dropNames "${drop_names_json}" \
        --slurpfile dropPaths "${drop_paths_json}" '
        def inPaths($path; $paths):
            ($paths | map(. as $p | (($path == $p) or ($path | startswith($p + "/")))) | any) == true;

        def protectedByKeep($entry):
            (($keepNames[0] | index($entry.name)) != null) or inPaths($entry.path; $keepPaths[0]);

        def matchedDrop($entry):
            (($dropNames[0] | index($entry.name)) != null) or inPaths($entry.path; $dropPaths[0]);

        def hashesDiffer($entries):
            (($entries | map(.hash) | unique | length) > 1);

        [ split("\n")[] | select(length > 0) | split("\t")
          | {layer: .[0], name: .[1], source: .[2], path: .[3], hash: .[4], orphan: (.[5] == "1"),
             frontmatterName: ((.[7] // "") | if . == "" then null else . end)}
        ] as $all
        | ($all | map(select(.layer == "orphan_cache") | .path)) as $markerOrphans
        | ($all | map(select(.layer == "plugin_cache" and .orphan) | (.path | sub("/skills/[^/]+$"; "")))) as $skillOrphans
        | (($markerOrphans + $skillOrphans) | unique | sort) as $orphanCache
        | ($all | map(select(.layer != "orphan_cache"))) as $entries
        | ($entries | group_by(.name)) as $groups
        | [
            $groups[] as $group
            | ($group[0].name) as $name
            | ($group | map(select(.layer == "user"))) as $users
            | ($group | map(select(.layer == "workspace"))) as $workspaces
            | ($group | map(select((.layer == "plugin") or (.layer == "plugin_cache" and (.orphan | not))))) as $providers
            | ($providers | map(.source) | unique) as $providerIds
            | if ($users | length) > 0 then
                $users[] as $user
                | ($workspaces | length > 0) as $wsDup
                | ($providers | length > 0) as $plugDup
                | if $wsDup or $plugDup then
                    {
                        name: $name,
                        kind: (if $wsDup then "user-workspace" else "user-plugin" end),
                        tag: (if hashesDiffer($users + $workspaces + $providers) then "same-name-diff-content" else null end),
                        layers: ($group | map(.layer) | unique),
                        paths: ($group | map(.path) | unique),
                        sources: ($group | map(.source) | unique),
                        hash: $user.hash,
                        userPath: $user.path,
                        protected: protectedByKeep($user),
                        action: (if protectedByKeep($user) then "keep-protected" else "remove-user-skill" end),
                        reason: (if protectedByKeep($user)
                                 then "keep 목록이 지켜 사용자 사본을 보존"
                                 else "다른 계층에 같은 이름 스킬이 있어 사용자 사본을 정리 후보로 둠" end)
                    }
                  elif matchedDrop($user) then
                    {
                        name: $name,
                        kind: "drop_skills",
                        tag: null,
                        layers: ["user"],
                        paths: [$user.path],
                        sources: ["user"],
                        hash: $user.hash,
                        userPath: $user.path,
                        protected: protectedByKeep($user),
                        action: (if protectedByKeep($user) then "keep-protected" else "remove-user-skill" end),
                        reason: (if protectedByKeep($user) then "keep 목록이 지켜 보존" else "drop_skills 설정" end)
                    }
                  else empty
                end
              else empty
              end
        ] as $userDecisions
        | [
            $groups[] as $group
            | ($group[0].name) as $name
            | ($group | map(select(.layer == "workspace"))) as $workspaces
            | ($group | map(select((.layer == "plugin") or (.layer == "plugin_cache" and (.orphan | not))))) as $providers
            | ($providers | map(.source) | unique) as $providerIds
            | if (($workspaces | length) > 0) and ($providerIds | length) > 0 then
                {
                    name: $name,
                    kind: "workspace-plugin",
                    tag: (if hashesDiffer($workspaces + $providers) then "same-name-diff-content" else null end),
                    layers: ($group | map(.layer) | unique),
                    paths: ($group | map(.path) | unique),
                    sources: ($group | map(.source) | unique),
                    action: "conflict-report",
                    protected: false,
                    reason: "워크스페이스와 플러그인 스킬 충돌 — 자동 삭제하지 않고 플러그인 단위로 판단"
                }
              else empty
              end
        ] as $workspaceConflicts
        | [
            $groups[] as $group
            | ($group[0].name) as $name
            | ($group | map(select((.layer == "plugin") or (.layer == "plugin_cache" and (.orphan | not))))) as $providers
            | ($providers | map(.source) | unique) as $providerIds
            | if ($providerIds | length) > 1 then
                {
                    name: $name,
                    kind: "plugin-plugin",
                    tag: (if hashesDiffer($providers) then "same-name-diff-content" else null end),
                    layers: ($providers | map(.layer) | unique),
                    paths: ($providers | map(.path) | unique),
                    sources: $providerIds,
                    action: "conflict-report",
                    protected: false,
                    reason: "여러 플러그인이 같은 이름 스킬을 제공 — 자동 삭제 금지, 플러그인 단위로 판단"
                }
              else empty
              end
        ] as $pluginConflicts
        | ($userDecisions + $workspaceConflicts + $pluginConflicts) as $decisions
        | ($decisions | map(select(.action == "remove-user-skill") | {name: .name, path: .userPath, reason: (.kind + (if .tag then ":" + .tag else "" end))}) | unique_by(.path)) as $removeUser
        | ($decisions | map(select(.tag == "same-name-diff-content") | .name) | unique) as $diffNames
        | ($decisions | map(select(.action == "keep-protected") | .paths[]) | unique) as $keptPaths
        | ($decisions | map(select(.action == "conflict-report") | .paths[]) | unique) as $conflictPaths
        | ($removeUser | map(.path)) as $removePaths
        | {
            entries: ($entries | map(
                . as $e
                | . + {
                    protected: protectedByKeep($e),
                    tags: (if (($diffNames | index($e.name)) != null) then ["same-name-diff-content"] else [] end),
                    status: (
                        if ($e.layer == "plugin_cache" and $e.orphan) then "orphan_cache"
                        elif $e.layer == "marketplace_source" then "marketplace_source"
                        elif (($removePaths | index($e.path)) != null) then "remove-candidate"
                        elif (($keptPaths | index($e.path)) != null) then "keep-protected"
                        elif (($conflictPaths | index($e.path)) != null) then "conflict"
                        else "ok" end
                    )
                }
            )),
            duplicates: $decisions,
            remove_user_skills: $removeUser,
            conflicts: ($decisions | map(select(.action == "conflict-report"))),
            orphan_cache: $orphanCache,
            marketplace_source: ($entries | map(select(.layer == "marketplace_source"))),
            kept_user_skills: ($entries | map(select(.layer == "user")) | map(select(protectedByKeep(.))) | map({name: .name, path: .path}))
        }' "${tsv}" >"${out}"
}

isManagedRulesEntry() {
    local entry=$1

    [[ -d "${entry}" ]] || return 1
    if find "${entry}" -maxdepth 3 -name '.managed-by-*' -print -quit 2>/dev/null | grep -q .; then
        return 0
    fi
    return 1
}

appendRestoreCandidate() {
    local kind=$1 name=$2 path=$3 backup_only=$4 suggested=$5 note=$6
    local log=$7

    jq -cn --arg kind "${kind}" --arg name "${name}" --arg path "${path}" --argjson backupOnly "${backup_only}" --arg suggested "${suggested}" --arg note "${note}" \
        '{kind: $kind, name: $name, path: $path, backupOnly: $backupOnly, suggestedPlace: $suggested, note: $note}' >>"${log}"
}

scanSnapshotDirIntoLog() {
    local kind=$1 snapshot_dir=$2 live_dir=$3 suggested=$4 note=$5 log=$6
    local entry name original_path

    [[ -d "${snapshot_dir}" ]] || return 0
    for entry in "${snapshot_dir}"/* "${snapshot_dir}"/.[!.]*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        name=$(basename "${entry}")
        original_path="${live_dir}/${name}"
        [[ ! -e "${original_path}" && ! -L "${original_path}" ]] || continue

        if [[ "${kind}" == "rule" ]] && isManagedRulesEntry "${entry}"; then
            continue
        fi

        appendRestoreCandidate "${kind}" "${name}" "${original_path}" true "${suggested}" "${note}" "${log}"
    done
}

buildRestoreCandidates() {
    local out=$1 skills_class=$2
    local log="${AN_WORK}/restore-candidates.ndjson"

    : >"${log}"

    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        local remove_paths="${AN_WORK}/remove-skill-paths.txt"
        jq -r '.remove_user_skills[].path' "${skills_class}" 2>/dev/null | LC_ALL=C sort -u >"${remove_paths}" || true

        local name path
        while IFS=$'\t' read -r name path; do
            [[ -n "${name}" && -n "${path}" ]] || continue
            if grep -qxF -- "${path}" "${remove_paths}"; then
                continue
            fi
            if [[ -e "${path}" || -L "${path}" ]]; then
                continue
            fi
            appendRestoreCandidate "skill" "${name}" "${path}" true \
                "workspace/.claude/skills 또는 cc-marketplace 플러그인" \
                "백업에만 있는 사용자 스킬 — 필요한 것만 복원" "${log}"
        done < <(jq -r '.entries[] | select(.layer == "user") | [.name, .path] | @tsv' "${skills_class}" 2>/dev/null | LC_ALL=C sort -u)

        scanSnapshotDirIntoLog "agent" \
            "${AN_ROOT}/$(pathToMember "${CLAUDE_DIR}/agents")" \
            "${CLAUDE_DIR}/agents" \
            "cc-marketplace 플러그인 또는 ~/.claude/agents" \
            "백업에만 있는 에이전트 — 복원하거나 플러그인으로 옮길 후보" "${log}"

        scanSnapshotDirIntoLog "command" \
            "${AN_ROOT}/$(pathToMember "${CLAUDE_DIR}/commands")" \
            "${CLAUDE_DIR}/commands" \
            "cc-marketplace 플러그인 또는 ~/.claude/commands" \
            "백업에만 있는 명령 — 복원하거나 플러그인 · 대안으로 옮길 후보" "${log}"

        scanSnapshotDirIntoLog "rule" \
            "${AN_ROOT}/$(pathToMember "${CLAUDE_DIR}/rules")" \
            "${CLAUDE_DIR}/rules" \
            "dotfiles 또는 ~/.claude/rules" \
            "백업에만 있는 규칙 — 플러그인이 관리하는 규칙 폴더(.managed-by-*)는 제외" "${log}"
    fi

    jq -s '
        {
            skills: map(select(.kind == "skill") | {name, path, backupOnly}),
            agents: map(select(.kind == "agent") | {name, path, backupOnly}),
            commands: map(select(.kind == "command") | {name, path, backupOnly}),
            rules: map(select(.kind == "rule") | {name, path, backupOnly}),
            suggestions: map({kind, name, path, suggestedPlace, note})
        }' "${log}" >"${out}"
}

buildPlan() {
    local plugin_class=$1 market_class=$2 settings_diff=$3 skills_class=$4 mcp_json=$5 restore_json=$6 skill_models=$7 token_usage=$8
    local config_json="${AN_WORK}/config-meta.json"
    local desired_keep_json="${AN_WORK}/desired-keep.json"
    local keep_names_file="${AN_WORK}/keep-names.txt"
    local keep_paths_file="${AN_WORK}/keep-paths.txt"
    local drop_names_file="${AN_WORK}/drop-names.txt"
    local drop_paths_file="${AN_WORK}/drop-paths.json.txt"
    local drop_names_json="${AN_WORK}/drop-names.json"
    local drop_paths_json="${AN_WORK}/drop-paths.json"
    local keep_names_json="${AN_WORK}/keep-names.json"
    local keep_paths_json="${AN_WORK}/keep-paths.json"
    local workspace_json="${AN_WORK}/workspace-dirs.json"
    local source_name="live" archive_value="" generated

    [[ "${AN_FROM_ARCHIVE}" == 1 ]] && source_name="archive"
    [[ -n "${AN_ARCHIVE:-}" ]] && archive_value="${AN_ARCHIVE}"
    generated=$(date '+%Y-%m-%d %H:%M:%S')

    writeLinesArray "${workspace_json}.lines" ${WORKSPACE_DIRS[@]+"${WORKSPACE_DIRS[@]}"}
    jq -R -s 'split("\n") | map(select(length > 0))' "${workspace_json}.lines" >"${workspace_json}"

    local checks_lines="${AN_WORK}/checks.txt" checks_json="${AN_WORK}/checks.json"
    local keep_mcp_lines="${AN_WORK}/keep-mcp.txt" keep_mcp_json="${AN_WORK}/keep-mcp.json"
    local drop_mcp_lines="${AN_WORK}/drop-mcp.txt" drop_mcp_json="${AN_WORK}/drop-mcp.json"
    writeLinesArray "${checks_lines}" ${CFG_CHECKS[@]+"${CFG_CHECKS[@]}"}
    linesToJsonArray "${checks_lines}" "${checks_json}"
    writeLinesArray "${keep_mcp_lines}" ${CFG_KEEP_MCP[@]+"${CFG_KEEP_MCP[@]}"}
    linesToJsonArray "${keep_mcp_lines}" "${keep_mcp_json}"
    writeLinesArray "${drop_mcp_lines}" ${CFG_DROP_MCP[@]+"${CFG_DROP_MCP[@]}"}
    linesToJsonArray "${drop_mcp_lines}" "${drop_mcp_json}"

    jq -n \
        --arg dotfilesDir "${DOTFILES_DIR}" \
        --arg syncCommand "${SYNC_COMMAND}" \
        --arg postApply "${POST_APPLY}" \
        --slurpfile workspace "${workspace_json}" \
        --slurpfile checks "${checks_json}" \
        '{
            dotfilesDir: $dotfilesDir,
            syncCommand: $syncCommand,
            postApply: (if $postApply == "" then null else $postApply end),
            workspaceDirs: $workspace[0],
            checks: $checks[0]
        }' >"${config_json}"

    writeLinesArray "${keep_names_file}" ${AN_KEEP_SKILL_NAMES[@]+"${AN_KEEP_SKILL_NAMES[@]}"}
    writeLinesArray "${keep_paths_file}" ${AN_KEEP_SKILL_PATHS[@]+"${AN_KEEP_SKILL_PATHS[@]}"}
    linesToJsonArray "${keep_names_file}" "${keep_names_json}"
    linesToJsonArray "${keep_paths_file}" "${keep_paths_json}"

    writeLinesArray "${drop_names_file}" ${CFG_DROP_SKILLS[@]+"${CFG_DROP_SKILLS[@]}"}
    writeLinesArray "${drop_paths_file}" ${CFG_DROP_SKILLS[@]+"${CFG_DROP_SKILLS[@]}"}
    linesToJsonArray "${drop_names_file}" "${drop_names_json}"
    linesToJsonArray "${drop_paths_file}" "${drop_paths_json}"

    jq -n \
        --slurpfile keepNames "${keep_names_json}" \
        --slurpfile keepPaths "${keep_paths_json}" \
        --slurpfile dropSkills "${drop_names_json}" \
        --slurpfile keepMcp "${keep_mcp_json}" \
        --slurpfile dropMcp "${drop_mcp_json}" \
        '{
            keepSkills: ($keepNames[0] + $keepPaths[0] | unique),
            dropSkills: $dropSkills[0],
            keepMcp: $keepMcp[0],
            dropMcp: $dropMcp[0]
        }' >"${desired_keep_json}"

    jq -n \
        --arg generatedAt "${generated}" \
        --arg host "${HOST}" \
        --arg source "${source_name}" \
        --arg archive "${archive_value}" \
        --slurpfile config "${config_json}" \
        --slurpfile desiredPlugins "${AN_DESIRED_PLUGINS_JSON}" \
        --slurpfile desiredMarkets "${AN_DESIRED_MARKETS_JSON}" \
        --slurpfile desiredKeep "${desired_keep_json}" \
        --slurpfile settingsDiff "${settings_diff}" \
        --slurpfile plugins "${plugin_class}" \
        --slurpfile marketplaces "${market_class}" \
        --slurpfile skills "${skills_class}" \
        --slurpfile skillModels "${skill_models}" \
        --slurpfile tokenUsage "${token_usage}" \
        --slurpfile mcp "${mcp_json}" \
        --slurpfile restore "${restore_json}" \
        '{
            version: 1,
            generatedAt: $generatedAt,
            host: $host,
            source: $source,
            archive: (if $archive == "" then null else $archive end),
            config: $config[0],
            desired: {
                plugins: $desiredPlugins[0],
                marketplaces: $desiredMarkets[0],
                keepSkills: $desiredKeep[0].keepSkills,
                dropSkills: $desiredKeep[0].dropSkills,
                keepMcp: $desiredKeep[0].keepMcp,
                dropMcp: $desiredKeep[0].dropMcp
            },
            settingsDiff: $settingsDiff[0],
            plugins: $plugins[0],
            marketplaces: $marketplaces[0],
            skills: $skills[0],
            skillCost: $skillModels[0].skillCost,
            skillUsage: $skillModels[0].skillUsage,
            tokenUsage: $tokenUsage[0],
            mcp: $mcp[0],
            restoreCandidates: $restore[0]
        }' >"${AN_PLAN_PATH}"
}

writeAnalysisReport() {
    local plan=$1 out=$2
    local source archive generated host

    source=$(jq -r '.source' "${plan}")
    archive=$(jq -r '.archive // "없음"' "${plan}")
    generated=$(jq -r '.generatedAt' "${plan}")
    host=$(jq -r '.host' "${plan}")

    {
        say "# harness-rebuild 분석 보고서"
        say ""
        say "- 시각: ${generated}"
        say "- 장비: ${host}"
        if [[ "${source}" == "archive" ]]; then
            say "- 원본: 백업 archive (${archive})"
        else
            say "- 원본: 현재 상태"
        fi
        say "- 값은 모두 마스킹한다 — 설정은 키 이름만, MCP 는 이름과 해시만 남긴다."
        say ""

        say "## 요약"
        say ""
        say "- 원하는 플러그인 $(jq '.desired.plugins | length' "${plan}")개 · 유지 $(jq '.plugins.keep | length' "${plan}") · 설치 $(jq '.plugins.install | length' "${plan}") · 복원 $(jq '.plugins.restore | length' "${plan}") · 제거 $(jq '.plugins.remove | length' "${plan}")"
        say "- 마켓플레이스 유지 $(jq '.marketplaces.keep | length' "${plan}") · 등록 $(jq '.marketplaces.register | length' "${plan}") · 제거 $(jq '.marketplaces.remove | length' "${plan}")"
        say "- 스킬 항목 $(jq '.skills.entries | length' "${plan}") · 중복·충돌 판정 $(jq '.skills.duplicates | length' "${plan}") · 사용자 스킬 제거 후보 $(jq '.skills.remove_user_skills | length' "${plan}") · 고아 캐시 $(jq '.skills.orphan_cache | length' "${plan}") · 마켓플레이스 사본 참고 $(jq '.skills.marketplace_source | length' "${plan}")"
        say "- MCP 원하는 항목 $(jq '.mcp.desired | length' "${plan}") · 복원 $(jq '[.mcp.servers[] | select(.action == "restore")] | length' "${plan}") · 제거 $(jq '[.mcp.servers[] | select(.action == "remove")] | length' "${plan}") · 중복 이름 $(jq '.mcp.duplicates | length' "${plan}")"
        say "- 백업에만 있는 복원 후보: 스킬 $(jq '.restoreCandidates.skills | length' "${plan}") · 에이전트 $(jq '.restoreCandidates.agents | length' "${plan}") · 명령 $(jq '.restoreCandidates.commands | length' "${plan}") · 규칙 $(jq '.restoreCandidates.rules | length' "${plan}")"
        say ""

        say "## 설정 키 차이 (값 마스킹)"
        say ""
        say "- 현재 파일: $(jq -r '.settingsDiff.currentPath // "없음"' "${plan}") (링크: $(jq -r '.settingsDiff.currentLink // "없음"' "${plan}") · 키 $(jq -r '.settingsDiff.currentKeyCount' "${plan}")개)"
        say "- 원하는 설정: $(jq -r '.settingsDiff.desiredPath // "없음"' "${plan}") (키 $(jq -r '.settingsDiff.desiredKeyCount' "${plan}")개)"
        if [[ "$(jq '(.settingsDiff.onlyCurrent + .settingsDiff.onlyDesired + .settingsDiff.changedType) | length' "${plan}")" == "0" ]]; then
            say "- 키 차이 없음"
        else
            say ""
            say "| 구분 | 키 | 값 |"
            say "|---|---|---|"
            jq -r '.settingsDiff.onlyCurrent[] | "| 현재만 | `" + . + "` | *** |"' "${plan}"
            jq -r '.settingsDiff.onlyDesired[] | "| 원하는 상태만 | `" + . + "` | *** |"' "${plan}"
            jq -r '.settingsDiff.changedType[] | "| 타입 다름 | `" + . + "` | *** |"' "${plan}"
        fi
        say ""

        say "## 플러그인"
        say ""
        say "| 판정 | 플러그인 | 원하는 버전 | 설치된 버전 | 입력 |"
        say "|---|---|---|---|---|"
        jq -r '.plugins.all[] | "| " + .action + " | `" + .id + "` | " + ((.desiredVersion // "") | if . == "" then "-" else . end) + " | " + ((.installedVersion // "") | if . == "" then "-" else . end) + " | " + ((.sources // []) | join(", ")) + " |"' "${plan}"
        say ""

        say "## 마켓플레이스"
        say ""
        say "| 판정 | 마켓플레이스 | 출처 | 입력 |"
        say "|---|---|---|---|"
        jq -r '.marketplaces.all[] | "| " + .action + " | `" + .name + "` | " + ((.source // "") | if . == "" then "-" else . end) + " | " + ((.sources // []) | join(", ")) + " |"' "${plan}"
        say ""

        say "## 스킬 계층 대조"
        say ""
        say "| 이름 | 계층 | 출처 | 해시(앞 12) | 상태 | 경로 |"
        say "|---|---|---|---|---|---|"
        jq -r '.skills.entries[] | "| " + .name + " | " + .layer + " | " + .source + " | " + ((.hash // "")[0:12]) + " | " + .status + " | `" + .path + "` |"' "${plan}"
        say ""

        say "## 중복 · 충돌 판정"
        say ""
        if [[ "$(jq '.skills.duplicates | length' "${plan}")" == "0" ]]; then
            say "- 없음"
        else
            say "| 이름 | 판정 | 태그 | 조치 | 보호 | 경로 |"
            say "|---|---|---|---|---|---|"
            jq -r '.skills.duplicates[] | "| " + .name + " | " + .kind + " | " + ((.tag // "") | if . == "" then "-" else . end) + " | " + .action + " | " + (if .protected then "예" else "아니오" end) + " | " + (.paths | map("`" + . + "`") | join("<br>")) + " |"' "${plan}"
        fi
        say ""

        say "## 정리 후보"
        say ""
        say "- 사용자 스킬 제거 후보: $(jq -r 'if (.skills.remove_user_skills | length) == 0 then "없음" else (.skills.remove_user_skills | map(.name + " (`" + .path + "`, " + .reason + ")") | join(", ")) end' "${plan}")"
        say "- 고아 캐시(orphan_cache): $(jq -r 'if (.skills.orphan_cache | length) == 0 then "없음" else (.skills.orphan_cache | map("`" + . + "`") | join(", ")) end' "${plan}")"
        say ""
        say "### marketplace_source 참고 항목 (삭제 대상 아님)"
        say ""
        if [[ "$(jq '.skills.marketplace_source | length' "${plan}")" == "0" ]]; then
            say "- 없음"
        else
            jq -r '.skills.marketplace_source[] | "- " + .name + " · " + .source + " · `" + .path + "`"' "${plan}"
        fi
        say ""

        say "## 스킬 description 로드 비용"
        say ""
        say "- 휴리스틱: 대략 토큰 = description 바이트 ÷ 4 (올림, ceil(바이트/4)). 실제 토크나이저와 다를 수 있다."
        say "- 합계: 스킬 $(jq '.skillCost.totals.all.skillCount' "${plan}")개 · description $(jq '.skillCost.totals.all.descriptionBytes' "${plan}")바이트 · 대략 $(jq '.skillCost.totals.all.estimatedTokens' "${plan}")토큰"
        say "- 범위별: 플러그인 스킬 $(jq '.skillCost.totals.plugins.skillCount' "${plan}")개 ($(jq '.skillCost.totals.plugins.descriptionBytes' "${plan}")바이트 · 약 $(jq '.skillCost.totals.plugins.estimatedTokens' "${plan}")토큰) · 사용자 스킬 $(jq '.skillCost.totals.user.skillCount' "${plan}")개 ($(jq '.skillCost.totals.user.descriptionBytes' "${plan}")바이트 · 약 $(jq '.skillCost.totals.user.estimatedTokens' "${plan}")토큰) · workspace 스킬 $(jq '.skillCost.totals.workspace.skillCount' "${plan}")개 ($(jq '.skillCost.totals.workspace.descriptionBytes' "${plan}")바이트 · 약 $(jq '.skillCost.totals.workspace.estimatedTokens' "${plan}")토큰)"
        if [[ "$(jq '.skillCost.enabledPlugins | length' "${plan}")" == "0" ]]; then
            say "- 켜진 플러그인 없음"
        else
            say ""
            say "| 플러그인 | 판정 | 스킬 수 | description 바이트 | 대략 토큰 |"
            say "|---|---|---|---|---|"
            jq -r '.skillCost.enabledPlugins[] | "| `" + .id + "` | " + .action + " | " + (.skillCount | tostring) + " | " + (.descriptionBytes | tostring) + " | " + (.estimatedTokens | tostring) + " |"' "${plan}"
        fi
        if [[ "$(jq '.skillCost.totals.all.skillCount' "${plan}")" != "0" ]]; then
            say ""
            say "| 범위 | 플러그인 | 스킬 | description 바이트 | 대략 토큰 | 트리거 힌트 |"
            say "|---|---|---|---|---|---|"
            jq -r '
                ([ .skillCost.enabledPlugins[] as $plugin
                   | $plugin.skills[] | {scope: "plugin", plugin: $plugin.id, skill: .} ]
                 + [ .skillCost.userSkills[] | {scope: "user", plugin: "-", skill: .} ]
                 + [ .skillCost.workspaceSkills[] | {scope: "workspace", plugin: "-", skill: .} ])
                | .[]
                | "| " + .scope + " | `" + .plugin + "` | " + .skill.name
                  + " | " + (if .skill.descriptionState == "unavailable" then "확인 불가" else (.skill.descriptionBytes | tostring) end)
                  + " | " + (if .skill.descriptionState == "unavailable" then "-" else (.skill.estimatedTokens | tostring) end)
                  + " | " + (if .skill.hasTriggerHint == true then "있음" elif .skill.hasTriggerHint == false then "없음" else "-" end)
                  + " |"' "${plan}"
        fi
        say ""
        say "### description 트리거 점검"
        say ""
        if [[ "$(jq '.skillCost.descriptionFindings | length' "${plan}")" == "0" ]]; then
            say "- 없음"
        else
            say "| 종류 | 스킬 | 출처 | 설명 |"
            say "|---|---|---|---|"
            jq -r '.skillCost.descriptionFindings[] | "| " + .kind + " | " + .name + " | " + .source + " | " + .detail + " |"' "${plan}"
        fi
        say ""
        say "- 판정은 보고만 하며 스킬 문구를 자동으로 고치지 않는다. 스킬 description 은 플러그인 소스(cc-marketplace)나 해당 스킬 문서에서 고친다."
        say ""

        say "## 안 쓰는 후보 (사용 기록 점검)"
        say ""
        local usage_status capped_note
        usage_status=$(jq -r '.skillUsage.status' "${plan}")
        case "${usage_status}" in
            disabled)
                say "- 사용 기록 점검: 미실행 (선택 옵션 \`--usage\` 또는 설정 \`usage_scan: true\` 로 켠다)"
                ;;
            no-records)
                say "- 사용 기록 없음 — 세션 기록이 없어 어떤 플러그인 · 스킬도 안 씀으로 단정하지 않는다"
                ;;
            *)
                capped_note=""
                [[ "$(jq -r '.skillUsage.capped' "${plan}")" == "true" ]] && capped_note=" · 상한 도달"
                say "- 스캔: 파일 $(jq '.skillUsage.scannedFiles' "${plan}")개 ($(jq -r 'if .skillUsage.maxFiles == null then "상한 없음" else ("상한 " + (.skillUsage.maxFiles | tostring) + "개") end' "${plan}")${capped_note} · 건너뜀 $(jq '.skillUsage.skippedFiles' "${plan}")개) · 기간 $(jq -r 'if .skillUsage.windowDays == null then "제한 없음" else ((.skillUsage.windowDays | tostring) + "일") end' "${plan}") · 호출 $(jq '.skillUsage.invocationTotal' "${plan}")회 · 슬래시 $(jq '.skillUsage.slashInvocationTotal' "${plan}")회"
                say "- 안 씀 후보 플러그인: $(jq -r 'if (.skillUsage.unusedPlugins | length) == 0 then "없음" else (.skillUsage.unusedPlugins | map(.id + " (" + (.skillCount | tostring) + "개 스킬)") | join(", ")) end' "${plan}")"
                say "- 안 씀 후보 스킬: $(jq -r 'if (.skillUsage.unusedSkills | length) == 0 then "없음" else (.skillUsage.unusedSkills | map(.name + " (" + .source + ")") | join(", ")) end' "${plan}")"
                if [[ "$(jq '.skillUsage.invocations | length' "${plan}")" != "0" ]]; then
                    say ""
                    say "| 호출 스킬 | 횟수 |"
                    say "|---|---|"
                    jq -r '.skillUsage.invocations[] | "| " + .skill + " | " + (.calls | tostring) + " |"' "${plan}"
                fi
                if [[ "$(jq '.skillUsage.slashInvocations | length' "${plan}")" != "0" ]]; then
                    say ""
                    say "| 호출 슬래시 명령 | 횟수 |"
                    say "|---|---|"
                    jq -r '.skillUsage.slashInvocations[] | "| " + .command + " | " + (.calls | tostring) + " |"' "${plan}"
                fi
                if [[ "$(jq '.skillUsage.plugins | length' "${plan}")" != "0" ]]; then
                    say ""
                    say "| 플러그인 | 스킬 호출 | 슬래시 (플러그인:이름) | 슬래시 (이름만) | 세션 | 훅 | 명령 |"
                    say "|---|---|---|---|---|---|---|"
                    jq -r '.skillUsage.plugins[] | "| `" + .plugin + "` | " + (.skillCalls | tostring) + " | " + (.slashCalls | tostring) + " | " + (.slashBareCalls | tostring) + " | " + (.sessionCount | tostring) + " | " + (if .hasHooks then "있음" else "-" end) + " | " + ((.commands // []) | if length == 0 then "-" else join(", ") end) + " |"' "${plan}"
                fi
                ;;
        esac
        say ""

        writeTokenUsageReport "${plan}"

        say "## 플러그인 단위 제안"
        say ""
        say "- 플러그인 제공 스킬은 개별 삭제 · 수정 대상으로 잡지 않고 플러그인 유지/제거 제안으로만 낸다. 안 씀 후보는 보고 · 제안만 하며 자동 삭제하지 않는다."
        say ""
        if [[ "$(jq '.skillCost.pluginSuggestions | length' "${plan}")" == "0" ]]; then
            say "- 켜진 플러그인 없음"
        else
            say "| 플러그인 | 제안 | 스킬 수 | description | 요약 |"
            say "|---|---|---|---|---|"
            jq -r '.skillCost.pluginSuggestions[] | "| `" + .id + "` | " + .label + " | " + (.skillCount | tostring) + " | " + (.descriptionBytes | tostring) + "바이트 (약 " + (.estimatedTokens | tostring) + "토큰) | " + .summary + " |"' "${plan}"
        fi
        say ""

        say "## MCP (~/.claude.json .mcpServers)"
        say ""
        if [[ "$(jq '.mcp.servers | length' "${plan}")" == "0" ]]; then
            say "- 항목 없음"
        else
            say "| 이름 | 조치 | 현재 있음 | 백업 있음 |"
            say "|---|---|---|---|"
            jq -r '.mcp.servers[] | "| `" + .name + "` | " + .action + " | " + (if .hasCurrent then "예" else "아니오" end) + " | " + (if .hasBackup then "예" else "아니오" end) + " |"' "${plan}"
        fi
        if [[ "$(jq '.mcp.duplicates | length' "${plan}")" != "0" ]]; then
            say ""
            say "### 같은 command/url 을 쓰는 중복 이름"
            say ""
            jq -r '.mcp.duplicates[] | "- " + .kind + " · 해시 " + .hash[0:12] + " · " + (.names | join(", "))' "${plan}"
        fi
        say ""

        say "## 백업에만 있는 복원 후보"
        say ""
        if [[ "$(jq '.restoreCandidates.skills | length' "${plan}")" == "0" && "$(jq '.restoreCandidates.agents | length' "${plan}")" == "0" && "$(jq '.restoreCandidates.commands | length' "${plan}")" == "0" && "$(jq '.restoreCandidates.rules | length' "${plan}")" == "0" ]]; then
            say "- 없음"
        else
            say "| 종류 | 이름 | 경로 |"
            say "|---|---|---|"
            jq -r '.restoreCandidates.suggestions[] | "| " + .kind + " | " + .name + " | `" + .path + "` |"' "${plan}"
            say ""
            say "### 개선 · 옮길 자리 제안"
            say ""
            jq -r '.restoreCandidates.suggestions[] | "- " + .kind + " " + .name + " → " + .suggestedPlace + " (" + .note + ")"' "${plan}"
        fi
        say ""
        say "기계가 읽는 계획: plan.json"
    } >"${out}"
}

printAnalysisSummary() {
    local plan=$1 report=$2

    say "분석 요약"
    say "  플러그인: 원하는 $(jq '.desired.plugins | length' "${plan}") · 유지 $(jq '.plugins.keep | length' "${plan}") · 설치 $(jq '.plugins.install | length' "${plan}") · 복원 $(jq '.plugins.restore | length' "${plan}") · 제거 $(jq '.plugins.remove | length' "${plan}")"
    say "  마켓플레이스: 유지 $(jq '.marketplaces.keep | length' "${plan}") · 등록 $(jq '.marketplaces.register | length' "${plan}") · 제거 $(jq '.marketplaces.remove | length' "${plan}")"
    say "  스킬: 항목 $(jq '.skills.entries | length' "${plan}") · 중복·충돌 $(jq '.skills.duplicates | length' "${plan}") · 사용자 제거 후보 $(jq '.skills.remove_user_skills | length' "${plan}") · 고아 캐시 $(jq '.skills.orphan_cache | length' "${plan}")"
    say "  MCP: 원하는 $(jq '.mcp.desired | length' "${plan}") · 복원 $(jq '[.mcp.servers[] | select(.action == "restore")] | length' "${plan}") · 제거 $(jq '[.mcp.servers[] | select(.action == "remove")] | length' "${plan}")"
    say "  복원 후보: 스킬 $(jq '.restoreCandidates.skills | length' "${plan}") · 에이전트 $(jq '.restoreCandidates.agents | length' "${plan}") · 명령 $(jq '.restoreCandidates.commands | length' "${plan}") · 규칙 $(jq '.restoreCandidates.rules | length' "${plan}")"
    printSkillUseSummary "${plan}"
    printTokenUsageSummary "${plan}"
    say "  보고서: ${report}"
    say "  계획: ${plan}"
}

runAnalysis() {
    local archive_input=${1:-${AN_ARCHIVE:-}}
    local output_dir plan_path report_path
    local plugin_class market_class settings_diff skills_class restore_json
    local live_plugins backup_plugins live_known backup_known
    local keep_names_file keep_paths_file drop_names_file drop_paths_file
    local keep_names_json keep_paths_json drop_names_json drop_paths_json
    local enabled_plugins skill_entries usage_raw skill_models token_usage
    local backup_installed_file=""

    AN_ARCHIVE="${archive_input}"
    initAnalysisContext

    plugin_class="${AN_WORK}/plugins-class.json"
    market_class="${AN_WORK}/markets-class.json"
    settings_diff="${AN_WORK}/settings-diff.json"
    skills_class="${AN_WORK}/skills-class.json"
    restore_json="${AN_WORK}/restore.json"
    live_plugins="${AN_WORK}/live-plugins.json"
    backup_plugins="${AN_WORK}/backup-plugins.json"
    live_known="${AN_WORK}/live-known.json"
    backup_known="${AN_WORK}/backup-known.json"
    keep_names_file="${AN_WORK}/keep-names.txt"
    keep_paths_file="${AN_WORK}/keep-paths.txt"
    drop_names_file="${AN_WORK}/drop-names.txt"
    drop_paths_file="${AN_WORK}/drop-paths.txt"
    keep_names_json="${AN_WORK}/keep-names.json"
    keep_paths_json="${AN_WORK}/keep-paths.json"
    drop_names_json="${AN_WORK}/drop-names.json"
    drop_paths_json="${AN_WORK}/drop-paths.json"

    # 1. 설정 키 diff
    buildSettingsDiff "${settings_diff}"

    # 2. 원하는 상태와 플러그인 · 마켓플레이스
    buildDesiredInventory

    pluginMapFromFile "${INSTALLED}" "${live_plugins}"
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        backup_installed_file="${AN_ROOT}/$(pathToMember "${INSTALLED}")"
        pluginMapFromFile "${backup_installed_file}" "${backup_plugins}"
    else
        echo '{}' >"${backup_plugins}"
    fi
    buildPluginClassification "${AN_DESIRED_PLUGINS_JSON}" "${live_plugins}" "${backup_plugins}" "${plugin_class}"

    knownNamesJsonFromFile "${KNOWN}" "${live_known}"
    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        knownNamesJsonFromFile "${AN_ROOT}/$(pathToMember "${KNOWN}")" "${backup_known}"
    else
        echo '[]' >"${backup_known}"
    fi
    buildMarketClassification "${AN_DESIRED_MARKETS_JSON}" "${live_known}" "${backup_known}" "${market_class}"

    # 3. 스킬 전 계층 대조
    collectSkillsTsv "${AN_SKILLS_TSV}"
    writeLinesArray "${keep_names_file}" ${AN_KEEP_SKILL_NAMES[@]+"${AN_KEEP_SKILL_NAMES[@]}"}
    writeLinesArray "${keep_paths_file}" ${AN_KEEP_SKILL_PATHS[@]+"${AN_KEEP_SKILL_PATHS[@]}"}
    writeLinesArray "${drop_names_file}" ${CFG_DROP_SKILLS[@]+"${CFG_DROP_SKILLS[@]}"}
    writeLinesArray "${drop_paths_file}" ${CFG_DROP_SKILLS[@]+"${CFG_DROP_SKILLS[@]}"}
    linesToJsonArray "${keep_names_file}" "${keep_names_json}"
    linesToJsonArray "${keep_paths_file}" "${keep_paths_json}"
    linesToJsonArray "${drop_names_file}" "${drop_names_json}"
    linesToJsonArray "${drop_paths_file}" "${drop_paths_json}"
    buildSkillsClassification "${AN_SKILLS_TSV}" "${keep_names_json}" "${keep_paths_json}" "${drop_names_json}" "${drop_paths_json}" "${skills_class}"

    # 3b. 스킬 description 비용 · 트리거 점검 · 선택 사용 기록 점검 · 플러그인 단위 제안
    enabled_plugins="${AN_WORK}/skill-enabled-plugins.json"
    skill_entries="${AN_WORK}/skill-entries.json"
    usage_raw="${AN_WORK}/skill-usage-raw.json"
    skill_models="${AN_WORK}/skill-models.json"
    buildEnabledPluginList "${plugin_class}" "${enabled_plugins}"
    buildSkillEntriesJson "${enabled_plugins}" "${skills_class}" "${skill_entries}"
    scanUsageRawJson "${enabled_plugins}" "${skill_entries}" "${usage_raw}"
    buildSkillModelsJson "${enabled_plugins}" "${skill_entries}" "${usage_raw}" "${skill_models}"

    # 3c. 선택 토큰 사용량 점검
    token_usage="${AN_WORK}/token-usage.json"
    scanTokenUsageJson "${token_usage}"

    # 4. MCP
    collectMcpInventory "${AN_MCP_JSON}"

    # 5. 백업에만 있는 복원 후보
    buildRestoreCandidates "${restore_json}" "${skills_class}"

    if [[ "${AN_WRITE}" == 1 ]]; then
        mkdir -p "${STATE_DIR}" || die "상태 폴더를 만들지 못했습니다: ${STATE_DIR}"
        chmod 700 "${STATE_DIR}" 2>/dev/null || true
        output_dir="${STATE_DIR}"
    else
        output_dir="${AN_WORK}/out"
        mkdir -p "${output_dir}"
    fi

    plan_path="${output_dir}/plan.json"
    report_path="${output_dir}/report.md"
    AN_PLAN_PATH="${plan_path}"
    AN_REPORT_PATH="${report_path}"

    buildPlan "${plugin_class}" "${market_class}" "${settings_diff}" "${skills_class}" "${AN_MCP_JSON}" "${restore_json}" "${skill_models}" "${token_usage}"
    writeAnalysisReport "${plan_path}" "${report_path}"
}

commandAnalyze() {
    parseCommonOptions "$@"
    rejectPositionals
    [[ -z "${DRY_RUN}" && -z "${ASSUME_YES}" ]] || die "analyze 는 [--config FILE] [--json] [--archive FILE] [--usage] [--usage-days N] [--usage-max-files N] [--tokens] [--tokens-days N] 만 받습니다"
    requireJq
    requireTar
    loadConfig

    AN_WRITE=1
    runAnalysis "${AN_ARCHIVE}"

    if [[ -n "${JSON_OUTPUT}" ]]; then
        cat "${AN_PLAN_PATH}"
    else
        printAnalysisSummary "${AN_PLAN_PATH}" "${AN_REPORT_PATH}"
    fi

    cleanupAnalysisContext
}
