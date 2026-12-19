#!/usr/bin/env bash
# skillcost.sh — 스킬 description 로드 비용 · 트리거 상태 · 선택 사용 기록 점검 · 플러그인 단위 제안.

SKILL_COST_SHORT_DESCRIPTION_MAX_BYTES=120

# SKILL.md frontmatter 의 description 원문을 꺼낸다 (값 주위 따옴표는 아직 벗기지 않는다).
skillFileRawDescription() {
    local file=$1

    awk '
        BEGIN { in_frontmatter = 0; collecting = 0; text = "" }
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
            if (collecting) {
                if (line ~ /^[[:space:]]+/) {
                    sub(/^[[:space:]]+/, "", line)
                    text = (text == "" ? line : text " " line)
                    next
                }
                collecting = 0
                print text
                exit
            }
            if (line == "---") exit
            if (line ~ /^description[[:space:]]*:/) {
                value = line
                sub(/^description[[:space:]]*:[[:space:]]*/, "", value)
                if (value ~ /^[>|][+-]?[[:space:]]*$/) {
                    collecting = 1
                    next
                }
                print value
                exit
            }
        }
        END {
            if (collecting) print text
        }
    ' "${file}" 2>/dev/null || true
}

skillFileDescription() {
    local file=$1 value decoded

    value=$(skillFileRawDescription "${file}")
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"

    case "${value}" in
        \"*\")
            if decoded=$(printf '%s' "${value}" | jq -r '.' 2>/dev/null); then
                value="${decoded}"
            else
                value="${value#\"}"
                value="${value%\"}"
            fi
            ;;
        \'*\')
            value="${value#\'}"
            value="${value%\'}"
            value=$(printf '%s' "${value}" | sed "s/''/'/g")
            ;;
    esac

    printf '%s' "${value}"
}

skillFileDescriptionJson() {
    local file=$1 description

    description=$(skillFileDescription "${file}")
    printf '%s' "${description}" | jq -Rs '.'
}

skillHasTriggerHint() {
    local description=$1 lowered

    lowered=$(printf '%s' "${description}" | tr '[:upper:]' '[:lower:]')
    case "${lowered}" in
        *"use when"* | *"used when"* | *"use this"* | *"use for"* | *"when "* | *"when:"* | *"whenever"* | *"trigger"* | \
            *"사용"* | *"쓴다"* | *"쓸 때"* | *"할 때"* | *"하면"* | *"경우"*)
            return 0
            ;;
    esac
    return 1
}

estimateTokensFromBytes() {
    local bytes=$1

    printf '%d\n' "$(( (bytes + 3) / 4 ))"
}

fileMtimeSeconds() {
    stat -f '%m' "$1" 2>/dev/null || stat -c '%Y' "$1" 2>/dev/null || printf '0'
}

snapshotInstalledFile() {
    local candidate

    if [[ "${AN_FROM_ARCHIVE}" == 1 ]]; then
        candidate="${AN_ROOT}/$(pathToMember "${INSTALLED}")"
        [[ -f "${candidate}" ]] && printf '%s\n' "${candidate}"
        return 0
    fi
    [[ -f "${INSTALLED}" ]] && printf '%s\n' "${INSTALLED}"
}

buildEnabledPluginList() {
    local plugin_class=$1 out=$2
    local installed_file active_json

    installed_file=$(snapshotInstalledFile || true)
    active_json="${AN_WORK}/skillcost-active-ids.json"
    if [[ -n "${installed_file}" && -f "${installed_file}" ]]; then
        userInstalledIdsFromFile "${installed_file}" | jq -R -s 'split("\n") | map(select(length > 0)) | sort' >"${active_json}"
    else
        echo '[]' >"${active_json}"
    fi

    jq -n --slurpfile pc "${plugin_class}" --slurpfile active "${active_json}" '
        ([ $pc[0].all[] | select(.action == "keep" or .action == "install" or .action == "restore")
           | {id: .id, action: .action} ]
         + [ $active[0][] as $id
             | select(([ $pc[0].all[] | select(.id == $id and (.action == "keep" or .action == "install" or .action == "restore")) ] | length) == 0)
             | {id: $id, action: "active"} ])
        | group_by(.id)
        | map(.[0])
        | sort_by(.id)
        | map(.id as $id
              | ($id | split("@")) as $parts
              | {id: $id, name: $parts[0], marketplace: ($parts[1] // ""), action: .action})
    ' >"${out}"
}

extractSkillCandidates() {
    local enabled_plugins=$1 skills_class=$2 out=$3

    jq -r --slurpfile enabled "${enabled_plugins}" '
        .entries as $entries
        | (
            [ $enabled[0][] as $plugin
              | ([ $entries[] | select(.layer == "plugin" and .source == ("plugin:" + $plugin.id)) ]) as $primary
              | ([ $entries[] | select(.layer == "plugin_cache" and (.status != "orphan_cache") and .source == ("plugin:" + $plugin.id)) ]) as $cache
              | ([ $entries[] | select(.layer == "marketplace_source" and .source == ("marketplace:" + $plugin.marketplace + "/" + $plugin.name)) ]) as $market
              | (if ($primary | length) > 0 then $primary
                 elif ($cache | length) > 0 then $cache
                 else $market end) as $rows
              | $rows
              | unique_by(.name)
              | .[]
              | ["plugin", $plugin.id, $plugin.name, $plugin.action, .name, .layer, .source, .path]
            ]
            + [ $entries[] | select(.layer == "user")
                | ["user", "-", "-", "-", .name, .layer, .source, .path] ]
            + [ $entries[] | select(.layer == "workspace")
                | ["workspace", "-", "-", "-", .name, .layer, .source, .path] ]
        )
        | .[]
        | @tsv
    ' "${skills_class}" >"${out}"
}

skillEntryFile() {
    local scope=$1 path=$2

    if [[ "${scope}" == "user" && "${AN_FROM_ARCHIVE}" == "1" ]]; then
        printf '%s\n' "${AN_ROOT}/$(pathToMember "${path}")/SKILL.md"
        return 0
    fi
    printf '%s\n' "${path}/SKILL.md"
}

archiveSkillDescriptionRaw() {
    local path=$1 meta_file="${AN_ROOT}/_meta/skill-layers.tsv" raw

    [[ -f "${meta_file}" ]] || return 1
    raw=$(awk -F'\t' -v target="${path}" 'NF >= 7 && $4 == target { print $7; exit }' "${meta_file}")
    [[ -n "${raw}" ]] || return 1
    [[ "${raw}" == "null" ]] && return 1
    printf '%s\n' "${raw}"
}

buildSkillEntriesJson() {
    local enabled_plugins=$1 skills_class=$2 out=$3
    local candidates="${AN_WORK}/skill-candidates.tsv"
    local entries_ndjson="${AN_WORK}/skill-entries.ndjson"
    local scope plugin_id plugin_name plugin_action name layer source path
    local skill_file description description_json state bytes tokens trigger_json

    extractSkillCandidates "${enabled_plugins}" "${skills_class}" "${candidates}"
    : >"${entries_ndjson}"

    while IFS=$'\t' read -r scope plugin_id plugin_name plugin_action name layer source path; do
        [[ -n "${name}" && -n "${path}" ]] || continue
        [[ "${plugin_id}" == "-" ]] && plugin_id=""
        [[ "${plugin_name}" == "-" ]] && plugin_name=""
        [[ "${plugin_action}" == "-" ]] && plugin_action=""

        description=""
        state="unavailable"
        skill_file=$(skillEntryFile "${scope}" "${path}")
        if [[ -r "${skill_file}" && -f "${skill_file}" ]]; then
            description=$(skillFileDescription "${skill_file}")
            state="ok"
            if [[ -z "${description}" ]]; then
                state="missing"
            fi
        elif [[ "${AN_FROM_ARCHIVE}" == "1" ]] && description_json=$(archiveSkillDescriptionRaw "${path}"); then
            description=$(printf '%s' "${description_json}" | jq -r '.' 2>/dev/null || true)
            state="ok"
            if [[ -z "${description}" ]]; then
                state="missing"
            fi
        fi

        bytes=0
        tokens=0
        trigger_json="null"
        if [[ "${state}" == "ok" ]]; then
            bytes=$(printf '%s' "${description}" | wc -c | tr -d ' ')
            tokens=$(estimateTokensFromBytes "${bytes}")
            if skillHasTriggerHint "${description}"; then
                trigger_json="true"
            else
                trigger_json="false"
            fi
        fi

        jq -cn \
            --arg scope "${scope}" \
            --arg pluginId "${plugin_id}" \
            --arg pluginName "${plugin_name}" \
            --arg pluginAction "${plugin_action}" \
            --arg name "${name}" \
            --arg layer "${layer}" \
            --arg source "${source}" \
            --arg path "${path}" \
            --arg state "${state}" \
            --arg description "${description}" \
            --argjson bytes "${bytes}" \
            --argjson tokens "${tokens}" \
            --argjson trigger "${trigger_json}" '
            ($description | ascii_downcase | gsub("[\\s]+"; " ") | sub("^\\s+"; "") | sub("\\s+$"; "")) as $norm
            | {
                scope: $scope,
                pluginId: (if $pluginId == "" then null else $pluginId end),
                pluginName: (if $pluginName == "" then null else $pluginName end),
                pluginAction: (if $pluginAction == "" then null else $pluginAction end),
                name: $name,
                layer: $layer,
                source: $source,
                path: $path,
                descriptionState: $state,
                descriptionBytes: $bytes,
                estimatedTokens: $tokens,
                hasTriggerHint: $trigger,
                descNorm: (if $state == "ok" then $norm else "" end)
            }' >>"${entries_ndjson}"
    done <"${candidates}"

    jq -s \
        --argjson shortMax "${SKILL_COST_SHORT_DESCRIPTION_MAX_BYTES}" '
        . as $entries
        | [ $entries | to_entries[] | .key as $index | .value as $entry
            | ([ $entries | to_entries[]
                 | select(.key != $index
                          and $entry.descriptionState == "ok"
                          and .value.descriptionState == "ok"
                          and $entry.descNorm != ""
                          and .value.descNorm == $entry.descNorm)
                 | .value ]) as $others
            | (
                (if $entry.descriptionState == "missing" then
                    [{kind: "missing-description", detail: "description 없음/비어 있음"}]
                 else [] end)
                + (if $entry.descriptionState == "ok"
                      and $entry.descriptionBytes < $shortMax
                      and $entry.hasTriggerHint == false then
                    [{kind: "short-no-trigger",
                      detail: "description 이 \($shortMax)바이트 미만이고 언제 쓰는지 트리거 힌트가 없음"}]
                 else [] end)
                + (if ($others | length) > 0 then
                    [{kind: "duplicate-description",
                      detail: ("다른 스킬과 정규화 description 이 같음: "
                               + ($others | map(.name + " (" + .source + ")") | unique | join(", ")))}]
                 else [] end)
              ) as $findings
            | $entry + {descriptionFindings: $findings}
        ]' "${entries_ndjson}" >"${out}"
    rm -f "${candidates}" "${entries_ndjson}" 2>/dev/null || true
}

scanUsageRawJson() {
    local out=$1
    local projects_dir="${CLAUDE_DIR}/projects"
    local enabled=false days max_files days_json
    local files_all="${AN_WORK}/usage-files-all.txt"
    local files_sorted="${AN_WORK}/usage-files-sorted.txt"
    local files_selected="${AN_WORK}/usage-files-selected.txt"
    local invocations_raw="${AN_WORK}/usage-invocations-raw.txt"
    local counts_ndjson="${AN_WORK}/usage-counts.ndjson"
    local total_files=0 selected_count=0 scanned=0 skipped=0 capped=false
    local file skill calls status

    days="${USAGE_DAYS_ARG:-${CFG_USAGE_DAYS}}"
    [[ "${days}" =~ ^[0-9]+$ ]] || days=30
    max_files="${USAGE_MAX_FILES_ARG:-${CFG_USAGE_MAX_FILES}}"
    [[ "${max_files}" =~ ^[1-9][0-9]*$ ]] || max_files=200

    if [[ -n "${USAGE_SCAN}" || "${CFG_USAGE_SCAN}" == "1" ]]; then
        enabled=true
    fi

    : >"${files_all}"
    : >"${files_sorted}"
    : >"${files_selected}"
    : >"${invocations_raw}"
    : >"${counts_ndjson}"

    if [[ "${enabled}" == "true" && -d "${projects_dir}" ]]; then
        if (( days > 0 )); then
            find "${projects_dir}" -type f -name '*.jsonl' -mtime "-${days}" 2>/dev/null | LC_ALL=C sort >"${files_all}" || true
        else
            find "${projects_dir}" -type f -name '*.jsonl' 2>/dev/null | LC_ALL=C sort >"${files_all}" || true
        fi
    fi

    if [[ -s "${files_all}" ]]; then
        while IFS= read -r file; do
            [[ -n "${file}" ]] || continue
            printf '%s\t%s\n' "$(fileMtimeSeconds "${file}")" "${file}"
        done <"${files_all}" | sort -rn -k1,1 >"${files_sorted}"
        total_files=$(wc -l <"${files_sorted}" | tr -d ' ')
        if (( total_files > max_files )); then
            capped=true
            head -n "${max_files}" "${files_sorted}" | cut -f2- >"${files_selected}"
        else
            cut -f2- "${files_sorted}" >"${files_selected}"
        fi
        selected_count=$(wc -l <"${files_selected}" | tr -d ' ')

        while IFS= read -r file; do
            [[ -n "${file}" ]] || continue
            if [[ ! -r "${file}" || ! -f "${file}" ]]; then
                skipped=$((skipped + 1))
                continue
            fi
            if jq -R -r '
                    fromjson?
                    | . as $event
                    | (
                        (($event.message? | if type == "object" then .content[]? else empty end)),
                        (($event.content? | if type == "array" then .[] else empty end))
                      )
                    | select(type == "object" and .type == "tool_use" and .name == "Skill")
                    | (.input? | if type == "object" then (.skill // .name // empty) else empty end)
                    | select(type == "string" and length > 0)
                ' "${file}" 2>/dev/null >>"${invocations_raw}"; then
                scanned=$((scanned + 1))
            else
                skipped=$((skipped + 1))
            fi
        done <"${files_selected}"
    fi

    if [[ -s "${invocations_raw}" ]]; then
        while IFS=$'\t' read -r skill calls; do
            [[ -n "${skill}" ]] || continue
            jq -cn --arg skill "${skill}" --argjson calls "${calls}" '{skill: $skill, calls: $calls}' >>"${counts_ndjson}"
        done < <(LC_ALL=C sort "${invocations_raw}" | uniq -c \
            | awk '{ count = $1; $1 = ""; sub(/^[[:space:]]+/, ""); printf "%s\t%s\n", $0, count }' \
            | LC_ALL=C sort -t$'\t' -k2,2nr -k1,1)
    fi

    if [[ "${enabled}" != "true" ]]; then
        status="disabled"
    elif (( scanned == 0 )); then
        status="no-records"
    else
        status="ok"
    fi

    if (( days > 0 )); then
        days_json="${days}"
    else
        days_json="null"
    fi

    jq -n \
        --arg status "${status}" \
        --argjson enabled "${enabled}" \
        --argjson scanned "${scanned}" \
        --argjson skipped "${skipped}" \
        --argjson total "${total_files}" \
        --argjson selected "${selected_count}" \
        --argjson capped "${capped}" \
        --argjson days "${days_json}" \
        --argjson maxFiles "${max_files}" \
        --slurpfile invocations "${counts_ndjson}" \
        '{
            enabled: $enabled,
            status: $status,
            scannedFiles: $scanned,
            skippedFiles: $skipped,
            totalFiles: $total,
            selectedFiles: $selected,
            capped: $capped,
            windowDays: $days,
            maxFiles: $maxFiles,
            invocations: ($invocations | sort_by([(-.calls), .skill]))
        }' >"${out}"

    rm -f "${files_all}" "${files_sorted}" "${files_selected}" "${invocations_raw}" "${counts_ndjson}" 2>/dev/null || true
}

buildSkillModelsJson() {
    local enabled_plugins=$1 entries=$2 usage_raw=$3 out=$4

    jq -n \
        --slurpfile plugins "${enabled_plugins}" \
        --slurpfile entries "${entries}" \
        --slurpfile usageRaw "${usage_raw}" \
        --argjson shortMax "${SKILL_COST_SHORT_DESCRIPTION_MAX_BYTES}" '
        def planSkill:
            {
                name: .name,
                layer: .layer,
                source: .source,
                path: .path,
                descriptionState: .descriptionState,
                descriptionBytes: .descriptionBytes,
                estimatedTokens: .estimatedTokens,
                hasTriggerHint: .hasTriggerHint,
                descriptionFindings: (.descriptionFindings | map(.kind))
            };

        def splitInvocation:
            (.skill | split(":")) as $parts
            | if ($parts | length) > 1 then
                {prefix: $parts[0], name: ($parts[1:] | join(":"))}
              else
                {prefix: "", name: $parts[0]}
              end;

        $plugins[0] as $P
        | $entries[0] as $E
        | $usageRaw[0] as $U
        | ($U.invocations | map(. + splitInvocation)) as $I
        | [ $E[] as $entry
            | ($I
               | map(select(
                   if .prefix != "" then
                       ($entry.scope == "plugin"
                        and ($entry.pluginName == .prefix or $entry.pluginId == .prefix)
                        and $entry.name == .name)
                   else
                       $entry.name == .name
                   end
                 ))
               | map(.calls)
               | add // 0) as $calls
            | $entry + {calls: $calls}
          ] as $S
        | ($U.status == "ok") as $usageOk
        | (
            [ $P[] as $plugin
              | ($S | map(select(.scope == "plugin" and .pluginId == $plugin.id))) as $skills
              | ($skills | map(.descriptionBytes) | add // 0) as $bytes
              | ($skills | map(.estimatedTokens) | add // 0) as $tokens
              | ($skills | map(.calls) | add // 0) as $calls
              | ($skills | map(select(.descriptionFindings | length > 0)) | length) as $issueSkills
              | ($skills | map(select(.calls == 0)) | length) as $unusedCount
              | ($usageOk and ($skills | length) > 0 and $calls == 0) as $unused
              | ($skills | length) as $skillCount
              | {
                  id: $plugin.id,
                  name: $plugin.name,
                  action: $plugin.action,
                  recommendation: (if $unused then "review-remove" else "keep" end),
                  label: (if $unused then "제거 검토" else "유지" end),
                  skillCount: $skillCount,
                  descriptionBytes: $bytes,
                  estimatedTokens: $tokens,
                  usageStatus: $U.status,
                  callCount: (if $usageOk then $calls else null end),
                  unusedSkillCount: (if $usageOk then $unusedCount else null end),
                  descriptionIssueCount: $issueSkills,
                  summary: (
                      "스킬 \($skillCount)개 · description \($bytes)바이트(약 \($tokens)토큰)"
                      + (if $usageOk then
                            " · 호출 \($calls)회 · 안 씀 후보 \($unusedCount)/\($skillCount)"
                         elif $U.status == "no-records" then " · 사용 기록 없음"
                         else " · 사용 기록 미점검" end)
                      + (if $issueSkills > 0 then " · description 문제 \($issueSkills)개 스킬" else "" end)
                  )
                }
            ]
          ) as $suggestions
        | [ $E[] as $entry
            | $entry.descriptionFindings[]
            | {
                kind: .kind,
                detail: .detail,
                name: $entry.name,
                source: $entry.source,
                scope: $entry.scope,
                pluginId: $entry.pluginId,
                path: $entry.path
              }
          ] as $findings
        | {
            skillCost: {
                heuristic: {
                    tokensFormula: "ceil(descriptionBytes / 4)",
                    tokensPerByte: 0.25,
                    shortDescriptionMaxBytes: $shortMax,
                    triggerPatterns: ["use when", "used when", "use this", "use for", "when ", "when:", "whenever", "trigger", "사용", "쓴다", "쓸 때", "할 때", "하면", "경우"],
                    duplicateNormalization: "소문자 · 연속 공백 하나로 · 앞뒤 공백 제거"
                },
                enabledPlugins: [
                    $P[] as $plugin
                    | ($S | map(select(.scope == "plugin" and .pluginId == $plugin.id))) as $skills
                    | {
                        id: $plugin.id,
                        name: $plugin.name,
                        marketplace: $plugin.marketplace,
                        action: $plugin.action,
                        skillCount: ($skills | length),
                        descriptionBytes: ($skills | map(.descriptionBytes) | add // 0),
                        estimatedTokens: ($skills | map(.estimatedTokens) | add // 0),
                        skills: ($skills | map(planSkill))
                      }
                ],
                userSkills: [ $S[] | select(.scope == "user") | planSkill ],
                workspaceSkills: [ $S[] | select(.scope == "workspace") | planSkill ],
                totals: {
                    plugins: {
                        skillCount: ([ $S[] | select(.scope == "plugin") ] | length),
                        descriptionBytes: ([ $S[] | select(.scope == "plugin") | .descriptionBytes ] | add // 0),
                        estimatedTokens: ([ $S[] | select(.scope == "plugin") | .estimatedTokens ] | add // 0)
                    },
                    user: {
                        skillCount: ([ $S[] | select(.scope == "user") ] | length),
                        descriptionBytes: ([ $S[] | select(.scope == "user") | .descriptionBytes ] | add // 0),
                        estimatedTokens: ([ $S[] | select(.scope == "user") | .estimatedTokens ] | add // 0)
                    },
                    workspace: {
                        skillCount: ([ $S[] | select(.scope == "workspace") ] | length),
                        descriptionBytes: ([ $S[] | select(.scope == "workspace") | .descriptionBytes ] | add // 0),
                        estimatedTokens: ([ $S[] | select(.scope == "workspace") | .estimatedTokens ] | add // 0)
                    },
                    all: {
                        skillCount: ($S | length),
                        descriptionBytes: ($S | map(.descriptionBytes) | add // 0),
                        estimatedTokens: ($S | map(.estimatedTokens) | add // 0)
                    }
                },
                descriptionFindings: ($findings | sort_by(.kind, .name, .source)),
                pluginSuggestions: $suggestions
            },
            skillUsage: {
                enabled: $U.enabled,
                status: $U.status,
                scannedFiles: $U.scannedFiles,
                skippedFiles: $U.skippedFiles,
                totalFiles: $U.totalFiles,
                selectedFiles: $U.selectedFiles,
                capped: $U.capped,
                windowDays: $U.windowDays,
                maxFiles: $U.maxFiles,
                invocationTotal: ($U.invocations | map(.calls) | add // 0),
                invocations: $U.invocations,
                unusedPlugins: (if $usageOk then
                    [ $P[] as $plugin
                      | ($S | map(select(.scope == "plugin" and .pluginId == $plugin.id))) as $skills
                      | select(($skills | length) > 0 and (($skills | map(.calls) | add // 0) == 0))
                      | {id: $plugin.id, name: $plugin.name, skillCount: ($skills | length), calls: 0}
                    ]
                  else [] end),
                unusedSkills: (if $usageOk then
                    [ $S[] | select(.calls == 0)
                      | {name: .name, source: .source, scope: .scope, pluginId: .pluginId, calls: 0}
                    ]
                  else [] end)
            }
          }
        ' >"${out}"
}

printSkillUseSummary() {
    local plan=$1 status

    say "  스킬 비용: 전체 $(jq '.skillCost.totals.all.skillCount' "${plan}")개 스킬 · description $(jq '.skillCost.totals.all.descriptionBytes' "${plan}")바이트(약 $(jq '.skillCost.totals.all.estimatedTokens' "${plan}")토큰) · description 문제 $(jq '.skillCost.descriptionFindings | length' "${plan}")건"
    status=$(jq -r '.skillUsage.status' "${plan}")
    case "${status}" in
        disabled)
            say "  스킬 사용 기록: 미점검 (--usage 또는 usage_scan 으로 켠다)"
            ;;
        no-records)
            say "  스킬 사용 기록: 사용 기록 없음 — 안 씀 판단 안 함"
            ;;
        *)
            say "  스킬 사용 기록: 파일 $(jq '.skillUsage.scannedFiles' "${plan}")개 · 호출 $(jq '.skillUsage.invocationTotal' "${plan}")회 · 안 씀 후보 플러그인 $(jq '.skillUsage.unusedPlugins | length' "${plan}")개 · 스킬 $(jq '.skillUsage.unusedSkills | length' "${plan}")개"
            ;;
    esac
}
