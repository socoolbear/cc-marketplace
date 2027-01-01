#!/usr/bin/env bash
# harness-rebuild 시험 — 격리 HOME · 가짜 claude/make/git · fake tar 로 시나리오 1~10 을 돌린다.
# 실제 장비 HOME 은 건드리지 않는다.
#
# 사용: bash tests/run.sh
set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
readonly SKILL_ROOT="${PLUGIN_ROOT}/skills/harness-rebuild"
readonly HR="${SKILL_ROOT}/scripts/harness-rebuild.sh"
readonly SANDBOX="$(tmpDir="$(mktemp -d "${TMPDIR:-/tmp}/harness-rebuild-test.XXXXXX")" && [[ -n "${tmpDir}" ]] && cd "${tmpDir}" && pwd -P)"
[[ -n "${SANDBOX}" ]] || { echo "임시 폴더를 만들지 못했다 (mktemp)" >&2; exit 1; }
readonly REAL_HOME="${HOME}"
case "${SANDBOX}" in
    "${REAL_HOME}" | "${REAL_HOME}/"*) echo "시험 루트가 실제 홈 아래다: ${SANDBOX}" >&2; exit 1 ;;
esac
trap 'rm -rf "${SANDBOX}"' EXIT

readonly HOME_DIR="${SANDBOX}/home"
readonly BIN="${SANDBOX}/bin"
readonly TMP_DIR="${SANDBOX}/tmp"
readonly CALLS="${SANDBOX}/calls.log"
readonly NOJQ_DIR="${SANDBOX}/nojq-bin"
readonly FAIL_TAR_DIR="${SANDBOX}/fail-tar-bin"

passed=0
failed=0
OUT=""
RC=0
HR_PATH_PREFIX=""
HR_SCRIPT="$HR"

ok() {
    passed=$((passed + 1))
    echo "PASS $1"
}

fail() {
    failed=$((failed + 1))
    echo "FAIL $1 — $2"
}

check() {
    local label=$1 status=$2

    if (( status == 0 )); then ok "${label}"; else fail "${label}" "조건이 거짓"; fi
}

checkEq() {
    local label=$1 expected=$2 actual=$3

    if [[ "${expected}" == "${actual}" ]]; then
        ok "${label}"
    else
        fail "${label}" "기대 [${expected}] 실제 [${actual}]"
    fi
}

checkContains() {
    local label=$1 needle=$2 haystack=$3

    if grep -qF -- "${needle}" <<<"${haystack}"; then
        ok "${label}"
    else
        fail "${label}" "없음: ${needle}"
    fi
}

checkNotContains() {
    local label=$1 needle=$2 haystack=$3

    if grep -qF -- "${needle}" <<<"${haystack}"; then
        fail "${label}" "있음: ${needle}"
    else
        ok "${label}"
    fi
}

statMode() {
    stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1" 2>/dev/null || true
}

writeFile() {
    local path=$1 content=$2

    mkdir -p "$(dirname "${path}")"
    printf '%s\n' "${content}" >"${path}"
}

writeSkill() {
    local dir=$1 content=$2

    mkdir -p "${dir}"
    printf '# %s\n\n%s\n' "$(basename "${dir}")" "${content}" >"${dir}/SKILL.md"
}

writeSkillFrontmatter() {
    local dir=$1 description_value=$2

    mkdir -p "${dir}"
    {
        printf -- '---\n'
        printf 'name: %s\n' "$(basename "${dir}")"
        printf 'description: %s\n' "${description_value}"
        printf -- '---\n\n'
        printf '# %s\n\nbody\n' "$(basename "${dir}")"
    } >"${dir}/SKILL.md"
}

writeSkillFrontmatterNamed() {
    local dir=$1 name_value=$2 description_value=$3

    mkdir -p "${dir}"
    {
        printf -- '---\n'
        printf 'name: %s\n' "${name_value}"
        printf 'description: %s\n' "${description_value}"
        printf -- '---\n\n'
        printf '# %s\n\nbody\n' "$(basename "${dir}")"
    } >"${dir}/SKILL.md"
}

makeWorldDirs() {
    mkdir -p "${HOME_DIR}" "${HOME_DIR}/.claude" "${HOME_DIR}/.config/claude" \
        "${HOME_DIR}/.dotfiles/claude" "${TMP_DIR}"
}

freshHome() {
    rm -rf "${HOME_DIR}" "${TMP_DIR}"
    : >"${CALLS}"
    makeWorldDirs
}

runHR() {
    local path_prefix="${HR_PATH_PREFIX:-${BIN}:/usr/bin:/bin:/usr/sbin:/sbin}"
    local script="${HR_SCRIPT}"

    env -i HOME="${HOME_DIR}" USER=tester LOGNAME=tester LANG=en_US.UTF-8 SHELL=/bin/bash TERM=dumb \
        PATH="${path_prefix}" TMPDIR="${TMP_DIR}" HARNESS_REBUILD_HOST=testhost \
        /bin/bash "${script}" "$@"
}

runReset() {
    env -i HOME="${HOME_DIR}" USER=tester LOGNAME=tester LANG=en_US.UTF-8 SHELL=/bin/bash TERM=dumb \
        PATH="${BIN}:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMP_DIR}" HARNESS_REBUILD_HOST=testhost \
        /bin/bash -c '
            scripts=$1
            source "${scripts}/lib/common.sh"
            initPaths
            source "${scripts}/lib/reset.sh"
            resetClaude
        ' bash "${SKILL_ROOT}/scripts"
}

latestArchive() {
    local entries=("${HOME_DIR}/backup_dotfiles"/harness-rebuild-*.tar.gz)

    [[ -e "${entries[0]}" ]] || return 0
    ls -t "${entries[@]}" | head -1
}

hashHomeAll() {
    (
        cd "${HOME_DIR}" || exit 0
        find . \( -type f -o -type l \) -print | LC_ALL=C sort | while IFS= read -r item; do
            if [[ -L "${item}" ]]; then
                printf 'L %s -> %s\n' "${item}" "$(readlink "${item}")"
            else
                printf 'F %s %s\n' "${item}" "$(shasum -a 256 "${item}" | awk '{print $1}')"
            fi
        done
    ) | shasum -a 256 | awk '{print $1}'
}

hashPath() {
    local path=$1

    if [[ -L "${path}" ]]; then
        printf 'L %s\n' "$(readlink "${path}")"
    elif [[ -d "${path}" ]]; then
        (
            cd "${path}" || exit 0
            find . \( -type f -o -type l \) -print | LC_ALL=C sort | while IFS= read -r item; do
                if [[ -L "${item}" ]]; then
                    printf 'L %s -> %s\n' "${item}" "$(readlink "${item}")"
                else
                    printf 'F %s %s\n' "${item}" "$(shasum -a 256 "${item}" | awk '{print $1}')"
                fi
            done
        ) | shasum -a 256 | awk '{print $1}'
    elif [[ -f "${path}" ]]; then
        shasum -a 256 "${path}" | awk '{print $1}'
    else
        printf 'none\n'
    fi
}

#--------------------------------------------------------------------------
# 가짜 명령
#--------------------------------------------------------------------------

writeFakeCommands() {
    mkdir -p "${BIN}" "${TMP_DIR}"

    cat >"${BIN}/claude" <<'EOF'
#!/bin/bash
# 격리 시험의 가짜 claude — 호출을 적고 설치 · 마켓플레이스 기록을 흉내 낸다.
printf 'claude %s\n' "$*" >>"${HOME}/../calls.log"
plugins_dir="${HOME}/.claude/plugins"
installed="${plugins_dir}/installed_plugins.json"
known="${plugins_dir}/known_marketplaces.json"

marketName() {
    local source=$1 base name
    base=${source%%#*}
    if [[ -d "${base}" ]]; then
        basename "${base}"
        return 0
    fi
    if [[ "${base}" == */* ]]; then
        name=$(basename "${base}")
        printf '%s\n' "${name%.git}"
        return 0
    fi
    printf '%s\n' "${base}"
}

case "${1:-} ${2:-}" in
    "plugin install")
        id=${3:-}
        [[ -n "${id}" ]] || exit 0
        name=${id%@*}
        mkt=${id#*@}
        path="${plugins_dir}/cache/${mkt}/${name}/1.0.0"
        mkdir -p "${path}/skills/${name}-skill"
        printf '# %s-skill\n' "${name}" >"${path}/skills/${name}-skill/SKILL.md"
        mkdir -p "${plugins_dir}"
        # 실제 claude 처럼 settings.json 을 실파일로 덮어쓴다 (심링크 보호 시험)
        mkdir -p "${HOME}/.claude"
        rm -f "${HOME}/.claude/settings.json"
        printf '{"enabledPlugins":{}}\n' >"${HOME}/.claude/settings.json"
        [[ -f "${installed}" ]] || printf '{"version":2,"plugins":{}}\n' >"${installed}"
        tmp="${installed}.fake.$$"
        jq --arg id "${id}" --arg path "${path}" \
            '.plugins[$id] = [{scope:"user", installPath:$path, version:"1.0.0"}]' "${installed}" >"${tmp}"
        mv "${tmp}" "${installed}"
        ;;
    "plugin update")
        ;;
    "plugin uninstall")
        id=${3:-}
        if [[ -f "${installed}" ]]; then
            tmp="${installed}.fake.$$"
            jq --arg id "${id}" 'if .plugins then .plugins |= del(.[$id]) else . end' "${installed}" >"${tmp}"
            mv "${tmp}" "${installed}"
        fi
        ;;
    "plugin marketplace add")
        source=${3:-}
        name=$(marketName "${source}")
        mkdir -p "${plugins_dir}" "${plugins_dir}/marketplaces/${name}"
        [[ -f "${known}" ]] || printf '{}\n' >"${known}"
        tmp="${known}.fake.$$"
        jq --arg name "${name}" --arg source "${source}" --arg path "${plugins_dir}/marketplaces/${name}" \
            '.[$name] = {source:{source:"github", repo:$source}, installLocation:$path}' "${known}" >"${tmp}"
        mv "${tmp}" "${known}"
        ;;
    "plugin marketplace remove")
        name=${3:-}
        if [[ -f "${known}" ]]; then
            tmp="${known}.fake.$$"
            jq --arg name "${name}" 'del(.[$name])' "${known}" >"${tmp}"
            mv "${tmp}" "${known}"
        fi
        ;;
    "-p /context")
        [[ ! -f "${HOME}/../context-fail" ]] || exit 1
        [[ ! -f "${HOME}/../context.md" ]] || cat "${HOME}/../context.md"
        ;;
    "-p /usage")
        echo "Warning: this sign-in ends soon for warn@example.com" >&2
        [[ ! -f "${HOME}/../usage-fail" ]] || exit 1
        [[ ! -f "${HOME}/../usage.txt" ]] || cat "${HOME}/../usage.txt"
        ;;
    *) ;;
esac
exit 0
EOF

    cat >"${BIN}/make" <<'EOF'
#!/bin/bash
printf 'make %s\n' "$*" >>"${HOME}/../calls.log"
if [[ "${1:-}" == "-C" && "${3:-}" == "sync" ]]; then
    dotfiles=${2:-}
    if [[ -f "${dotfiles}/claude/settings.json" ]]; then
        mkdir -p "${HOME}/.claude"
        ln -sfn "${dotfiles}/claude/settings.json" "${HOME}/.claude/settings.json"
    fi
fi
exit 0
EOF

    cat >"${BIN}/git" <<'EOF'
#!/bin/bash
printf 'git %s\n' "$*" >>"${HOME}/../calls.log"
exit 0
EOF

    chmod +x "${BIN}/claude" "${BIN}/make" "${BIN}/git"
}

writeNoJqBin() {
    local command_name location

    mkdir -p "${NOJQ_DIR}"
    for command_name in dirname basename cp mktemp rm mkdir mv cat hostname; do
        location=$(command -v "${command_name}" 2>/dev/null || true)
        [[ -n "${location}" ]] && ln -sfn "${location}" "${NOJQ_DIR}/${command_name}"
    done
}

writeFailTarBin() {
    mkdir -p "${FAIL_TAR_DIR}"
    cat >"${FAIL_TAR_DIR}/tar" <<'EOF'
#!/bin/bash
echo "tar 실패 흉내" >&2
exit 1
EOF
    chmod +x "${FAIL_TAR_DIR}/tar"
}

#--------------------------------------------------------------------------
# 1. backup — 내용 · 권한 · 제외 · 비밀 값 미출력
#--------------------------------------------------------------------------
testBackup() {
    freshHome
    writeFile "${HOME_DIR}/dotfiles-marker" "placeholder"
    mkdir -p "${HOME_DIR}/.dotfiles/claude"
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{"enabledPlugins":{"demo@test-marketplace":true}}'
    mkdir -p "${HOME_DIR}/.claude"
    ln -s "${HOME_DIR}/.dotfiles/claude/settings.json" "${HOME_DIR}/.claude/settings.json"
    writeFile "${HOME_DIR}/.claude/settings.local.json" '{"secret":"SECRET_LOCAL_VALUE"}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{"demo-mcp":{"command":"node"}},"oauthAccount":{"token":"SECRET_OAUTH_VALUE"}}'
    writeFile "${HOME_DIR}/.config/claude/machine.json" '{"enabledPlugins":{}}'
    writeFile "${HOME_DIR}/.config/claude/secret-private.txt" "SECRET_PRIVATE_VALUE"
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{}}'
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{}'
    writeFile "${HOME_DIR}/.claude/plugins/data/demo-plugin-test-marketplace/data.txt" "data"
    writeSkill "${HOME_DIR}/.claude/plugins/cache/test-marketplace/demo/1.0.0/skills/cache-skill" "cache"
    writeSkill "${HOME_DIR}/.claude/skills/user-skill" "user"
    writeSkill "${HOME_DIR}/.claude/skills/synced/synced-skill" "synced"
    writeFile "${HOME_DIR}/.claude/agents/agent.md" "agent"
    writeFile "${HOME_DIR}/.claude/commands/cmd.md" "cmd"
    writeFile "${HOME_DIR}/.claude/rules/rule.md" "rule"
    writeFile "${HOME_DIR}/.claude/projects/project.json" "project"
    writeFile "${HOME_DIR}/.claude/sessions/session.json" "session"
    writeFile "${HOME_DIR}/.claude/history.jsonl" "history"

    OUT=$(runHR backup 2>&1)
    RC=$?
    checkEq "backup: 종료 코드 0" "0" "${RC}"
    local archive
    archive=$(latestArchive)
    [[ -n "${archive}" && -f "${archive}" ]]; check "backup: archive 생성" "$?"

    checkEq "backup: backup 폴더 권한 700" "700" "$(statMode "${HOME_DIR}/backup_dotfiles")"
    checkEq "backup: archive 파일 권한 600" "600" "$(statMode "${archive}")"
    checkNotContains "backup: 비밀 값 local 미출력" "SECRET_LOCAL_VALUE" "${OUT}"
    checkNotContains "backup: 비밀 값 private 미출력" "SECRET_PRIVATE_VALUE" "${OUT}"
    checkNotContains "backup: 비밀 값 oauth 미출력" "SECRET_OAUTH_VALUE" "${OUT}"

    local list
    list=$(tar -tzf "${archive}")
    checkContains "backup: settings.json 포함" ".claude/settings.json" "${list}"
    checkContains "backup: settings.local.json 포함" ".claude/settings.local.json" "${list}"
    checkContains "backup: .claude.json 포함" ".claude.json" "${list}"
    checkContains "backup: config/claude 포함" ".config/claude/secret-private.txt" "${list}"
    checkContains "backup: installed_plugins 포함" ".claude/plugins/installed_plugins.json" "${list}"
    checkContains "backup: known_marketplaces 포함" ".claude/plugins/known_marketplaces.json" "${list}"
    checkContains "backup: plugins/data 포함" ".claude/plugins/data/demo-plugin-test-marketplace/data.txt" "${list}"
    checkContains "backup: 사용자 스킬 포함" ".claude/skills/user-skill/SKILL.md" "${list}"
    checkContains "backup: agents 포함" ".claude/agents/agent.md" "${list}"
    checkContains "backup: commands 포함" ".claude/commands/cmd.md" "${list}"
    checkContains "backup: rules 포함" ".claude/rules/rule.md" "${list}"
    checkContains "backup: manifest 포함" "manifest.md" "${list}"
    checkNotContains "backup: synced 제외" "skills/synced" "${list}"
    checkNotContains "backup: plugins/cache 제외" "plugins/cache" "${list}"
    checkNotContains "backup: projects 제외" "projects/project.json" "${list}"
    checkNotContains "backup: sessions 제외" "sessions/session.json" "${list}"
    checkNotContains "backup: history 제외" "history.jsonl" "${list}"

    local inspect="${SANDBOX}/inspect-backup"
    mkdir -p "${inspect}"
    tar -xzf "${archive}" -C "${inspect}" "./.claude/settings.json"
    [[ -L "${inspect}/.claude/settings.json" ]]; check "backup: settings 심링크 보존" "$?"
    checkEq "backup: 심링크 대상 기록" "${HOME_DIR}/.dotfiles/claude/settings.json" "$(readlink "${inspect}/.claude/settings.json")"
    checkContains "backup: manifest.json 포함" "_meta/manifest.json" "${list}"
}

#--------------------------------------------------------------------------
# 2. reset — 최초 설치 상태 · 보존
#--------------------------------------------------------------------------
testReset() {
    freshHome
    mkdir -p "${HOME_DIR}/.claude/plugins/cache/a/b/1" "${HOME_DIR}/.claude/plugins/data/x" \
        "${HOME_DIR}/.claude/skills/synced/sk" "${HOME_DIR}/.claude/projects" "${HOME_DIR}/.claude/sessions" \
        "${HOME_DIR}/.claude/file-history" "${HOME_DIR}/.claude/paste-cache" "${HOME_DIR}/.claude/shell-snapshots" \
        "${HOME_DIR}/.claude/tasks" "${HOME_DIR}/.claude/teams"
    writeSkill "${HOME_DIR}/.claude/skills/user-skill" "user"
    writeSkill "${HOME_DIR}/.claude/skills/synced/sk" "synced"
    writeFile "${HOME_DIR}/.claude/agents/agent.md" "agent"
    writeFile "${HOME_DIR}/.claude/commands/cmd.md" "cmd"
    writeFile "${HOME_DIR}/.claude/rules/rule.md" "rule"
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"plugins":{}}'
    writeFile "${HOME_DIR}/.claude/plugins/cache/a/b/1/file" "cache"
    writeFile "${HOME_DIR}/.claude/plugins/data/x/file" "data"
    writeFile "${HOME_DIR}/.claude/settings.local.json" '{"local":1}'
    writeFile "${HOME_DIR}/.claude/settings.json" '{"settings":1}'
    writeFile "${HOME_DIR}/.claude.json" '{"oauthAccount":{"id":"user-1"},"projects":{"p":1},"mcpServers":{"m":{"command":"node"}}}'
    writeFile "${HOME_DIR}/.claude/.credentials.json" '{"token":"keep"}'
    writeFile "${HOME_DIR}/.claude/projects/p.json" "project"
    writeFile "${HOME_DIR}/.claude/sessions/s.json" "session"
    writeFile "${HOME_DIR}/.claude/history.jsonl" "history"
    writeFile "${HOME_DIR}/.claude/file-history/f" "fh"
    writeFile "${HOME_DIR}/.claude/paste-cache/p" "pc"
    writeFile "${HOME_DIR}/.claude/stats-cache.json" "{}"
    writeFile "${HOME_DIR}/.claude/shell-snapshots/sh" "snap"
    writeFile "${HOME_DIR}/.claude/tasks/t" "task"
    writeFile "${HOME_DIR}/.claude/teams/team" "team"
    writeFile "${HOME_DIR}/.config/claude/original.json" "{}"

    local before_projects before_sessions before_history before_credentials before_private before_synced before_claude
    before_projects=$(hashPath "${HOME_DIR}/.claude/projects")
    before_sessions=$(hashPath "${HOME_DIR}/.claude/sessions")
    before_history=$(hashPath "${HOME_DIR}/.claude/history.jsonl")
    before_credentials=$(hashPath "${HOME_DIR}/.claude/.credentials.json")
    before_private=$(hashPath "${HOME_DIR}/.config/claude")
    before_synced=$(hashPath "${HOME_DIR}/.claude/skills/synced")
    before_claude=$(jq -S 'del(.mcpServers)' "${HOME_DIR}/.claude.json")

    OUT=$(runReset 2>&1)
    RC=$?
    checkEq "reset: 종료 코드 0" "0" "${RC}"

    [[ ! -e "${HOME_DIR}/.claude/skills/user-skill" ]]; check "reset: 사용자 스킬 제거" "$?"
    [[ -e "${HOME_DIR}/.claude/skills/synced/sk/SKILL.md" ]]; check "reset: synced 보존" "$?"
    [[ ! -e "${HOME_DIR}/.claude/agents" ]]; check "reset: agents 제거" "$?"
    [[ ! -e "${HOME_DIR}/.claude/commands" ]]; check "reset: commands 제거" "$?"
    [[ ! -e "${HOME_DIR}/.claude/rules" ]]; check "reset: rules 제거" "$?"
    [[ ! -e "${HOME_DIR}/.claude/plugins" ]]; check "reset: plugins 전체 제거" "$?"
    [[ ! -e "${HOME_DIR}/.claude/settings.local.json" ]]; check "reset: settings.local 제거" "$?"
    [[ ! -e "${HOME_DIR}/.claude/settings.json" ]]; check "reset: settings.json 제거" "$?"
    checkEq "reset: mcpServers 비움" "{}" "$(jq -c '.mcpServers' "${HOME_DIR}/.claude.json")"
    checkEq "reset: claude.json 다른 키 보존 (oauthAccount)" '{"id":"user-1"}' "$(jq -c '.oauthAccount' "${HOME_DIR}/.claude.json")"
    checkEq "reset: claude.json 다른 키 보존 (projects)" '{"p":1}' "$(jq -c '.projects' "${HOME_DIR}/.claude.json")"
    checkEq "reset: claude.json 나머지 동일" "${before_claude}" "$(jq -S 'del(.mcpServers)' "${HOME_DIR}/.claude.json")"
    checkEq "reset: projects 보존" "${before_projects}" "$(hashPath "${HOME_DIR}/.claude/projects")"
    checkEq "reset: sessions 보존" "${before_sessions}" "$(hashPath "${HOME_DIR}/.claude/sessions")"
    checkEq "reset: history.jsonl 보존" "${before_history}" "$(hashPath "${HOME_DIR}/.claude/history.jsonl")"
    checkEq "reset: 자격증명 보존" "${before_credentials}" "$(hashPath "${HOME_DIR}/.claude/.credentials.json")"
    checkEq "reset: ~/.config/claude 원본 보존" "${before_private}" "$(hashPath "${HOME_DIR}/.config/claude")"
    checkEq "reset: synced 보존 해시" "${before_synced}" "$(hashPath "${HOME_DIR}/.claude/skills/synced")"
    [[ -f "${HOME_DIR}/.claude/file-history/f" && -f "${HOME_DIR}/.claude/paste-cache/p" && -f "${HOME_DIR}/.claude/stats-cache.json" ]]; check "reset: 기록·캐시 보존" "$?"
    [[ -f "${HOME_DIR}/.claude/shell-snapshots/sh" && -f "${HOME_DIR}/.claude/tasks/t" && -f "${HOME_DIR}/.claude/teams/team" ]]; check "reset: shell/tasks/teams 보존" "$?"
}

#--------------------------------------------------------------------------
# 분석용 세계
#--------------------------------------------------------------------------
setupAnalyzeWorld() {
    freshHome
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{
      "enabledPlugins": {"alpha@test-marketplace": true, "disabled@test-marketplace": false, "builtin@builtin": true},
      "extraKnownMarketplaces": {"test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}}}
    }'
    writeFile "${HOME_DIR}/.claude/settings.json" '{"model":"SECRET_SETTING_VALUE","theme":"dark","enabledPlugins":{"old@stale":true}}'
    writeFile "${HOME_DIR}/.config/claude/machine.json" '{
      "enabledPlugins": {"gamma@machine-marketplace": true, "builtin@builtin": true},
      "extraKnownMarketplaces": {"machine-marketplace": {"source": {"source": "github", "repo": "owner/machine-marketplace"}}}
    }'
    cat >"${HOME_DIR}/.config/claude/harness-keep" <<'EOF'
# 지킬 목록
keep-dup
keep2
delta@keep-marketplace
EOF
    cat >"${HOME_DIR}/.config/claude/harness-rebuild.json" <<EOF
{
  "workspace_dirs": ["${HOME_DIR}/workspaces"],
  "keep_plugins": ["delta@keep-marketplace"],
  "keep_marketplaces": ["extra-marketplace"],
  "keep_skills": ["keep-dup"],
  "drop_skills": ["drop-me"],
  "keep_mcp": ["keep1"],
  "drop_mcp": ["drop1"],
  "sync_command": "make -C {dotfiles_dir} sync"
}
EOF

    writeSkill "${HOME_DIR}/workspaces/app1/.claude/skills/ws-skill" "workspace version"
    writeSkill "${HOME_DIR}/workspaces/app1/.claude/skills/keep-dup" "workspace keep version"
    writeSkill "${HOME_DIR}/workspaces/app1/.claude/skills/p-skill" "workspace p version"
    writeFile "${HOME_DIR}/workspaces/app1/requires.txt" "plugin req-plugin@req-marketplace 1.2.0"
    writeSkill "${HOME_DIR}/workspaces/group/app2/.claude/skills/deep-skill" "deep version"
    writeFile "${HOME_DIR}/workspaces/group/app2/requires.txt" "plugin deep-plugin@req-marketplace optional"

    writeSkill "${HOME_DIR}/.claude/skills/ws-skill" "user version"
    writeSkill "${HOME_DIR}/.claude/skills/plugin-skill" "same as plugin"
    writeSkill "${HOME_DIR}/.claude/skills/keep-dup" "user keep version"
    writeSkill "${HOME_DIR}/.claude/skills/drop-me" "drop version"
    writeSkill "${HOME_DIR}/.claude/skills/unique-user" "unique version"
    writeSkill "${HOME_DIR}/.claude/skills/synced/synced-skill" "synced version"

    local alpha_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/alpha/1.0.0"
    local delta_path="${HOME_DIR}/.claude/plugins/cache/keep-marketplace/delta/1.0.0"
    local unneeded_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/unneeded/1.0.0"
    writeSkill "${alpha_path}/skills/plugin-skill" "same as plugin"
    writeSkill "${alpha_path}/skills/p-skill" "alpha p version"
    writeSkill "${delta_path}/skills/p-skill" "delta p version"
    writeSkill "${HOME_DIR}/.claude/plugins/cache/orphan-marketplace/orphan-plugin/0.1.0/skills/orphan-skill" "orphan"
    writeSkill "${HOME_DIR}/.claude/plugins/marketplaces/test-marketplace/plugins/copy-plugin/skills/copy-skill" "copy"
    mkdir -p "${unneeded_path}"

    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" "{
      \"version\": 2,
      \"plugins\": {
        \"alpha@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${alpha_path}\"}],
        \"delta@keep-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${delta_path}\"}],
        \"unneeded@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${unneeded_path}\"}],
        \"builtin@builtin\": [{\"scope\": \"user\", \"installPath\": \"/nowhere\"}]
      }
    }"
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{
      "test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}},
      "stale-marketplace": {"source": {"source": "github", "repo": "owner/stale-marketplace"}}
    }'

    writeFile "${HOME_DIR}/.claude.json" '{
      "oauthAccount": {"id": "keep-me"},
      "mcpServers": {
        "keep1": {"command": "node", "args": ["same"]},
        "keep2": {"command": "node", "args": ["same"]},
        "drop1": {"command": "node", "args": ["same"]},
        "other": {"url": "https://example.invalid/mcp"}
      }
    }'
    writeFile "${HOME_DIR}/.claude/agents/a.md" "agent"
    writeFile "${HOME_DIR}/.claude/commands/c.md" "command"
    writeFile "${HOME_DIR}/.claude/rules/r1.md" "rule"
    writeFile "${HOME_DIR}/.claude/rules/managed/.managed-by-tool" "managed"
    writeFile "${HOME_DIR}/.claude/rules/managed/generated.md" "generated"
}

#--------------------------------------------------------------------------
# 3. analyze — 5계층 스킬 · desired · archive 복원 후보
#--------------------------------------------------------------------------
testAnalyze() {
    setupAnalyzeWorld
    local before_settings before_claude
    before_settings=$(hashPath "${HOME_DIR}/.claude/settings.json")
    before_claude=$(hashPath "${HOME_DIR}/.claude.json")

    OUT=$(runHR analyze 2>&1)
    RC=$?
    checkEq "analyze live: 종료 코드 0" "0" "${RC}"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"
    [[ -f "${plan}" && -f "${report}" ]]; check "analyze live: report.md · plan.json 생성" "$?"
    checkEq "analyze live: settings.json 무변경" "${before_settings}" "$(hashPath "${HOME_DIR}/.claude/settings.json")"
    checkEq "analyze live: claude.json 무변경" "${before_claude}" "$(hashPath "${HOME_DIR}/.claude.json")"

    # desired 플러그인 · 마켓플레이스
    local desired_ids keep_ids install_ids remove_ids
    desired_ids=$(jq -r '.desired.plugins | map(.id) | sort | join(",")' "${plan}")
    checkEq "analyze live: desired 플러그인 (settings/machine/requires/keep)" \
        "alpha@test-marketplace,deep-plugin@req-marketplace,delta@keep-marketplace,gamma@machine-marketplace,req-plugin@req-marketplace" "${desired_ids}"
    checkNotContains "analyze live: @builtin 제외 (desired)" "@builtin" "$(jq -r '.desired.plugins[].id' "${plan}")"
    keep_ids=$(jq -r '.plugins.keep | map(.id) | sort | join(",")' "${plan}")
    checkEq "analyze live: keep 분류" "alpha@test-marketplace,delta@keep-marketplace" "${keep_ids}"
    install_ids=$(jq -r '.plugins.install | map(.id) | sort | join(",")' "${plan}")
    checkEq "analyze live: install 분류" "deep-plugin@req-marketplace,gamma@machine-marketplace,req-plugin@req-marketplace" "${install_ids}"
    remove_ids=$(jq -r '.plugins.remove | map(.id) | sort | join(",")' "${plan}")
    checkEq "analyze live: remove(불필요)" "unneeded@test-marketplace" "${remove_ids}"
    checkNotContains "analyze live: @builtin 제외 (remove)" "@builtin" "$(jq -r '.plugins.remove[].id' "${plan}")"

    local register_names
    register_names=$(jq -r '.marketplaces.register | map(.name) | sort | join(",")' "${plan}")
    checkEq "analyze live: 마켓플레이스 등록 목록" "extra-marketplace,keep-marketplace,machine-marketplace,req-marketplace" "${register_names}"
    checkContains "analyze live: 설정 선언 마켓플레이스 source 반영" "owner/machine-marketplace" "$(jq -r '.marketplaces.register[] | select(.name=="machine-marketplace") | .source' "${plan}")"
    checkEq "analyze live: 불필요 마켓플레이스 제거" "stale-marketplace" "$(jq -r '.marketplaces.remove | map(.name) | sort | join(",")' "${plan}")"

    # 스킬 5계층
    local layers
    layers=$(jq -r '.skills.entries | map(.layer) | unique | sort | join(",")' "${plan}")
    checkEq "analyze live: 스킬 5계층 수집" "marketplace_source,plugin,plugin_cache,user,workspace" "${layers}"
    checkNotContains "analyze live: synced 제외" "synced-skill" "$(jq -r '.skills.entries[].name' "${plan}")"
    checkContains "analyze live: marketplace_source 항목" "copy-skill" "$(jq -r '.skills.marketplace_source | map(.name) | join(",")' "${plan}")"
    checkContains "analyze live: orphan_cache 탐지" "orphan-plugin/0.1.0" "$(jq -r '.skills.orphan_cache | join(",")' "${plan}")"

    local remove_users
    remove_users=$(jq -r '.skills.remove_user_skills | map(.name) | sort | join(",")' "${plan}")
    checkEq "analyze live: 사용자 스킬 제거 후보" "drop-me,plugin-skill,ws-skill" "${remove_users}"
    checkContains "analyze live: keep 보호 (keep-dup)" "keep-dup" "$(jq -r '.skills.kept_user_skills | map(.name) | join(",")' "${plan}")"
    checkNotContains "analyze live: keep-dup 제거 후보 아님" "keep-dup" "${remove_users}"
    checkContains "analyze live: same-name-diff-content 표시" "same-name-diff-content" "$(jq -r '.skills.duplicates[] | select(.name=="ws-skill") | .tag' "${plan}")"
    checkEq "analyze live: plugin-skill 중복 판정" "user-plugin:remove-user-skill" "$(jq -r '.skills.duplicates[] | select(.name=="plugin-skill") | .kind + ":" + .action' "${plan}")"
    checkEq "analyze live: keep-dup protected" "keep-protected" "$(jq -r '.skills.duplicates[] | select(.name=="keep-dup") | .action' "${plan}")"
    checkContains "analyze live: workspace-plugin 충돌" "workspace-plugin" "$(jq -r '.skills.conflicts[].kind' "${plan}")"
    checkContains "analyze live: plugin-plugin 충돌" "plugin-plugin" "$(jq -r '.skills.conflicts[].kind' "${plan}")"
    checkNotContains "analyze live: 충돌은 제거 후보 아님" "p-skill" "${remove_users}"

    # settings diff — 값 마스킹
    checkContains "analyze live: settings 키 diff onlyCurrent" "model" "$(jq -r '.settingsDiff.onlyCurrent | join(",")' "${plan}")"
    checkContains "analyze live: settings 키 diff onlyDesired" "extraKnownMarketplaces" "$(jq -r '.settingsDiff.onlyDesired | join(",")' "${plan}")"
    checkNotContains "analyze live: settings 비밀 값 미출력 (plan)" "SECRET_SETTING_VALUE" "$(cat "${plan}")"
    checkNotContains "analyze live: settings 비밀 값 미출력 (report)" "SECRET_SETTING_VALUE" "$(cat "${report}")"

    # MCP
    checkEq "analyze live: MCP desired (keep_mcp + harness-keep)" "keep1,keep2" "$(jq -r '.mcp.desired | join(",")' "${plan}")"
    checkEq "analyze live: MCP drop 제외" "remove" "$(jq -r '.mcp.servers[] | select(.name=="drop1") | .action' "${plan}")"
    checkContains "analyze live: MCP 중복 command 이름 보고" "keep1" "$(jq -r '.mcp.duplicates[].names | join(",")' "${plan}")"
    checkNotContains "analyze live: MCP URL 원문 미출력" "example.invalid" "$(cat "${plan}")"

    # report.md 에 표와 태그
    checkContains "analyze live: report same-name-diff-content" "same-name-diff-content" "$(cat "${report}")"
    checkContains "analyze live: report orphan_cache" "orphan_cache" "$(cat "${report}")"
    checkContains "analyze live: report marketplace_source" "marketplace_source" "$(cat "${report}")"

    # --json 출력
    OUT=$(runHR analyze --json 2>&1)
    RC=$?
    checkEq "analyze --json: 종료 코드 0" "0" "${RC}"
    echo "${OUT}" | jq -e '.version == 1 and (.skills.entries | length) > 0' >/dev/null 2>&1
    check "analyze --json: 유효한 JSON" "$?"

    # 백업 뒤 reset 흉내 → --archive 분석
    local backup_rc
    OUT=$(runHR backup 2>&1)
    backup_rc=$?
    local archive
    archive=$(latestArchive)
    checkEq "analyze archive: 백업 생성" "0" "${backup_rc}"
    [[ -n "${archive}" && -f "${archive}" ]]; check "analyze archive: archive 파일" "$?"

    rm -rf "${HOME_DIR}/.claude/plugins" "${HOME_DIR}/.claude/skills" "${HOME_DIR}/.claude/agents" \
        "${HOME_DIR}/.claude/commands" "${HOME_DIR}/.claude/rules"
    tmp_file="${HOME_DIR}/.claude.json.tmp"
    jq '.mcpServers = {}' "${HOME_DIR}/.claude.json" >"${tmp_file}" && mv "${tmp_file}" "${HOME_DIR}/.claude.json"

    OUT=$(runHR analyze --archive "${archive}" 2>&1)
    RC=$?
    checkEq "analyze archive: 종료 코드 0" "0" "${RC}"
    checkEq "analyze archive: source 표시" "archive" "$(jq -r '.source' "${plan}")"

    local restore_ids archive_remove_ids
    restore_ids=$(jq -r '.plugins.restore | map(.id) | sort | join(",")' "${plan}")
    checkEq "analyze archive: restore 분류 (백업에만 있던 원하는 플러그인)" "alpha@test-marketplace,delta@keep-marketplace" "${restore_ids}"
    checkContains "analyze archive: install 분류" "gamma@machine-marketplace" "$(jq -r '.plugins.install | map(.id) | join(",")' "${plan}")"
    archive_remove_ids=$(jq -r '.plugins.remove | map(.id) | sort | join(",")' "${plan}")
    checkContains "analyze archive: 불필요 플러그인 remove 표시" "unneeded@test-marketplace" "${archive_remove_ids}"
    checkNotContains "analyze archive: @builtin 제외" "@builtin" "$(jq -r '.plugins.all[].id' "${plan}")"

    # archive 기준 스킬 계층 (meta + 사용자 스킬)
    checkEq "analyze archive: 스킬 5계층 유지" "marketplace_source,plugin,plugin_cache,user,workspace" "$(jq -r '.skills.entries | map(.layer) | unique | sort | join(",")' "${plan}")"
    checkContains "analyze archive: orphan_cache 유지" "orphan-plugin/0.1.0" "$(jq -r '.skills.orphan_cache | join(",")' "${plan}")"
    checkContains "analyze archive: keep-dup 보호 유지" "keep-dup" "$(jq -r '.skills.kept_user_skills | map(.name) | join(",")' "${plan}")"

    local restore_skills
    restore_skills=$(jq -r '.restoreCandidates.skills | map(.name) | sort | join(",")' "${plan}")
    checkEq "analyze archive: 복원 후보 스킬 (제거 후보 · synced 제외)" "keep-dup,unique-user" "${restore_skills}"
    checkEq "analyze archive: 복원 후보 에이전트" "a.md" "$(jq -r '.restoreCandidates.agents | map(.name) | join(",")' "${plan}")"
    checkEq "analyze archive: 복원 후보 명령" "c.md" "$(jq -r '.restoreCandidates.commands | map(.name) | join(",")' "${plan}")"
    checkEq "analyze archive: 복원 후보 규칙 (관리 폴더 제외)" "r1.md" "$(jq -r '.restoreCandidates.rules | map(.name) | join(",")' "${plan}")"
    checkContains "analyze archive: 옮길 자리 제안" "suggestedPlace" "$(jq -r '.restoreCandidates.suggestions[0] | keys | join(",")' "${plan}")"

    checkEq "analyze archive: MCP desired 복원" "restore" "$(jq -r '.mcp.servers[] | select(.name=="keep1") | .action' "${plan}")"
    checkEq "analyze archive: MCP 중복 유지" "yes" "$([[ "$(jq '.mcp.duplicates | length' "${plan}")" -gt 0 ]] && echo yes || echo no)"
}

#--------------------------------------------------------------------------
# 4. apply --dry-run — 무변경
#--------------------------------------------------------------------------
setupSimpleWorld() {
    freshHome
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{
      "enabledPlugins": {"app-plugin@test-marketplace": true},
      "extraKnownMarketplaces": {"test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}}}
    }'
    writeSkill "${HOME_DIR}/workspaces/app/.claude/skills/shared-skill" "workspace"
    writeSkill "${HOME_DIR}/.claude/skills/shared-skill" "user"
    writeSkill "${HOME_DIR}/.claude/skills/unique-user" "unique"
    writeSkill "${HOME_DIR}/.claude/skills/synced/synced-skill" "synced"
    writeFile "${HOME_DIR}/.claude/settings.json" '{"old":true}'
    writeFile "${HOME_DIR}/.claude/settings.local.json" '{"local":true}'
    writeFile "${HOME_DIR}/.claude.json" '{"oauthAccount":{"id":"u1"},"mcpServers":{"app-mcp":{"command":"node"}}}'
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{
      \"workspace_dirs\": [\"${HOME_DIR}/workspaces\"],
      \"sync_command\": \"make -C {dotfiles_dir} sync\"
    }"
    writeFile "${HOME_DIR}/.config/claude/secret.txt" "SECRET_VALUE"
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{"old@test-marketplace":[{"scope":"user","installPath":"/nonexistent"}]}}'
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{}'
    writeSkill "${HOME_DIR}/.claude/plugins/cache/orphan-mk/orphan-p/0.1/skills/orphan-skill" "orphan"
    writeFile "${HOME_DIR}/.claude/projects/p.json" "project"
    mkdir -p "${HOME_DIR}/.claude/sessions"
    writeFile "${HOME_DIR}/.claude/sessions/s.json" "session"
    writeFile "${HOME_DIR}/.claude/history.jsonl" "history"
    writeFile "${HOME_DIR}/.claude/.credentials.json" '{"token":"keep"}'
}

testDryRun() {
    setupSimpleWorld
    local before
    before=$(hashHomeAll)

    OUT=$(runHR apply --dry-run --yes 2>&1)
    RC=$?
    checkEq "dry-run: 종료 코드 0" "0" "${RC}"
    checkEq "dry-run: HOME 무변경" "${before}" "$(hashHomeAll)"
    [[ ! -e "${HOME_DIR}/backup_dotfiles" ]]; check "dry-run: 백업 만들지 않음" "$?"
    [[ ! -e "${HOME_DIR}/.local/state/harness-rebuild" ]]; check "dry-run: 상태 파일 만들지 않음" "$?"
    checkContains "dry-run: 계획 출력 (원하는 플러그인)" "app-plugin@test-marketplace" "${OUT}"
    checkContains "dry-run: 계획 출력 (제거 후보)" "shared-skill" "${OUT}"
    checkNotContains "dry-run: 비밀 값 미출력" "SECRET_VALUE" "${OUT}"

    OUT=$(runHR apply </dev/null 2>&1)
    RC=$?
    checkEq "apply (TTY 아님, --yes 없음): 종료 코드 0" "0" "${RC}"
    checkEq "apply (TTY 아님): HOME 무변경" "${before}" "$(hashHomeAll)"
    checkContains "apply (TTY 아님): 계획만 출력 안내" "TTY" "${OUT}"
}

#--------------------------------------------------------------------------
# 5. apply --yes — 반영 · 검증 · 보호
#--------------------------------------------------------------------------
testApply() {
    setupAnalyzeWorld
    # tests use a simpler target plugin set for clear assertions
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{
      "enabledPlugins": {"target-plugin@test-marketplace": true, "harness-rebuild@test-marketplace": true, "builtin@builtin": true},
      "extraKnownMarketplaces": {"test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}}}
    }'
    writeFile "${HOME_DIR}/.config/claude/machine.json" '{}'
    : >"${HOME_DIR}/.config/claude/harness-keep"
    jq -n \
        --arg workspace "${HOME_DIR}/workspaces" \
        --arg sync "make -C {dotfiles_dir} sync" \
        --arg post 'printf post >> "$HOME/post-apply.log"' \
        --argjson checks '["test -L \"$HOME/.claude/settings.json\""]' \
        '{
          workspace_dirs: [$workspace],
          keep_skills: ["keep-dup"],
          drop_skills: ["drop-me"],
          keep_mcp: ["keep1"],
          drop_mcp: ["drop1"],
          sync_command: $sync,
          post_apply: $post,
          checks: $checks
        }' >"${HOME_DIR}/.config/claude/harness-rebuild.json"
    # 현재 상태: settings 심링크 · claude.json 다른 키 · 플러그인 데이터 · 사용자 보존 데이터
    mkdir -p "${HOME_DIR}/.claude"
    rm -f "${HOME_DIR}/.claude/settings.json"
    ln -s "${HOME_DIR}/.dotfiles/claude/settings.json" "${HOME_DIR}/.claude/settings.json"
    writeFile "${HOME_DIR}/.claude.json" '{"oauthAccount":{"id":"keep-me"},"mcpServers":{"keep1":{"command":"node"},"drop1":{"command":"node"}}}'
    chmod 640 "${HOME_DIR}/.claude.json"
    writeFile "${HOME_DIR}/.claude/plugins/data/target-plugin-test-marketplace/data.txt" "plugin-data"
    writeFile "${HOME_DIR}/.claude/projects/p.json" "project"
    writeFile "${HOME_DIR}/.claude/sessions/s.json" "session"
    writeFile "${HOME_DIR}/.claude/history.jsonl" "history"
    writeFile "${HOME_DIR}/.claude/.credentials.json" '{"token":"keep"}'
    writeFile "${HOME_DIR}/.config/claude/secret.txt" "SECRET_VALUE"

    local before_projects before_sessions before_history before_credentials before_private before_synced before_claude
    before_projects=$(hashPath "${HOME_DIR}/.claude/projects")
    before_sessions=$(hashPath "${HOME_DIR}/.claude/sessions")
    before_history=$(hashPath "${HOME_DIR}/.claude/history.jsonl")
    before_credentials=$(hashPath "${HOME_DIR}/.claude/.credentials.json")
    before_private=$(hashPath "${HOME_DIR}/.config/claude/secret.txt")
    before_synced=$(hashPath "${HOME_DIR}/.claude/skills/synced")
    before_claude=$(jq -S 'del(.mcpServers)' "${HOME_DIR}/.claude.json")

    OUT=$(runHR apply --yes 2>&1)
    RC=$?
    checkEq "apply --yes: 종료 코드 0" "0" "${RC}"
    checkNotContains "apply --yes: 실패 없음" "apply 가 실패" "${OUT}"
    checkNotContains "apply --yes: 비밀 값 미출력" "SECRET_VALUE" "${OUT}"

    local archive
    archive=$(latestArchive)
    [[ -n "${archive}" && -f "${archive}" ]]; check "apply --yes: 백업 archive 생성" "$?"
    checkContains "apply --yes: 롤백 안내 출력" "rollback" "${OUT}"
    [[ -f "${HOME_DIR}/.local/state/harness-rebuild/apply-report.md" ]]; check "apply --yes: apply-report.md 생성" "$?"
    checkContains "apply --yes: 보고서에 archive 경로" "${archive}" "$(cat "${HOME_DIR}/.local/state/harness-rebuild/apply-report.md")"

    [[ -L "${HOME_DIR}/.claude/settings.json" ]]; check "apply --yes: settings.json 심링크 유지" "$?"
    checkEq "apply --yes: settings.json 링크 대상" "${HOME_DIR}/.dotfiles/claude/settings.json" "$(readlink "${HOME_DIR}/.claude/settings.json")"

    checkContains "apply --yes: 마켓플레이스 등록 명령" "claude plugin marketplace add owner/test-marketplace --scope user" "$(cat "${CALLS}")"
    checkContains "apply --yes: 플러그인 설치 명령" "claude plugin install target-plugin@test-marketplace --scope user" "$(cat "${CALLS}")"
    local line_target line_self
    line_target=$(grep -nF "claude plugin install target-plugin@test-marketplace" "${CALLS}" | cut -d: -f1 | head -1)
    line_self=$(grep -nF "claude plugin install harness-rebuild@test-marketplace" "${CALLS}" | cut -d: -f1 | head -1)
    [[ -n "${line_target}" && -n "${line_self}" && "${line_target}" -lt "${line_self}" ]]; check "apply --yes: 자기 플러그인 마지막 설치" "$?"
    checkContains "apply --yes: sync 호출" "make -C ${HOME_DIR}/.dotfiles sync" "$(cat "${CALLS}")"

    jq -e '.plugins["target-plugin@test-marketplace"][0] | .scope == "user"' "${HOME_DIR}/.claude/plugins/installed_plugins.json" >/dev/null 2>&1
    check "apply --yes: 원하는 플러그인 설치 기록" "$?"
    [[ -f "${HOME_DIR}/.claude/plugins/cache/test-marketplace/target-plugin/1.0.0/skills/target-plugin-skill/SKILL.md" ]]
    check "apply --yes: 플러그인 제공 스킬은 플러그인 단위로 남음" "$?"

    [[ ! -e "${HOME_DIR}/.claude/skills/ws-skill" ]]; check "apply --yes: 중복 사용자 스킬 삭제 (ws-skill)" "$?"
    [[ ! -e "${HOME_DIR}/.claude/skills/drop-me" ]]; check "apply --yes: drop_skills 삭제 (drop-me)" "$?"
    [[ -d "${HOME_DIR}/.claude/skills/keep-dup" ]]; check "apply --yes: keep 보호 스킬 복원 (keep-dup)" "$?"
    [[ -d "${HOME_DIR}/.claude/skills/unique-user" ]]; check "apply --yes: 고유 스킬 복원" "$?"
    head -3 "${HOME_DIR}/.claude/skills/keep-dup/SKILL.md" | grep -q "user keep version"
    check "apply --yes: keep 보호 스킬 내용 유지" "$?"

    [[ -z "$(find "${HOME_DIR}/.claude/plugins/cache" -maxdepth 4 -path '*orphan-p*' -print 2>/dev/null)" ]]
    check "apply --yes: orphan_cache 정리" "$?"

    [[ -f "${HOME_DIR}/.claude/agents/a.md" && -f "${HOME_DIR}/.claude/commands/c.md" && -f "${HOME_DIR}/.claude/rules/r1.md" ]]
    check "apply --yes: agents/commands/rules 후보 복원" "$?"
    [[ ! -e "${HOME_DIR}/.claude/rules/managed" ]]; check "apply --yes: 관리 규칙 폴더는 복원하지 않음" "$?"

    checkEq "apply --yes: MCP 복원" "node" "$(jq -r '.mcpServers.keep1.command' "${HOME_DIR}/.claude.json")"
    checkEq "apply --yes: MCP 제외" "null" "$(jq -c '.mcpServers.drop1 // null' "${HOME_DIR}/.claude.json")"
    checkEq "apply --yes: claude.json 다른 키 보존" "${before_claude}" "$(jq -S 'del(.mcpServers)' "${HOME_DIR}/.claude.json")"
    checkEq "apply --yes: claude.json 파일 mode 보존" "640" "$(statMode "${HOME_DIR}/.claude.json")"

    [[ -f "${HOME_DIR}/.claude/plugins/data/target-plugin-test-marketplace/data.txt" ]]
    check "apply --yes: 플러그인 데이터 복원" "$?"
    checkEq "apply --yes: projects 보존" "${before_projects}" "$(hashPath "${HOME_DIR}/.claude/projects")"
    checkEq "apply --yes: sessions 보존" "${before_sessions}" "$(hashPath "${HOME_DIR}/.claude/sessions")"
    checkEq "apply --yes: history 보존" "${before_history}" "$(hashPath "${HOME_DIR}/.claude/history.jsonl")"
    checkEq "apply --yes: 자격증명 보존" "${before_credentials}" "$(hashPath "${HOME_DIR}/.claude/.credentials.json")"
    checkEq "apply --yes: ~/.config/claude 비밀 파일 보존" "${before_private}" "$(hashPath "${HOME_DIR}/.config/claude/secret.txt")"
    checkEq "apply --yes: synced 보존" "${before_synced}" "$(hashPath "${HOME_DIR}/.claude/skills/synced")"

    [[ -f "${HOME_DIR}/post-apply.log" ]]; check "apply --yes: post_apply 실행" "$?"
}

#--------------------------------------------------------------------------
# 6. rollback
#--------------------------------------------------------------------------
testRollback() {
    freshHome
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{"old":true}'
    mkdir -p "${HOME_DIR}/.claude"
    ln -s "${HOME_DIR}/.dotfiles/claude/settings.json" "${HOME_DIR}/.claude/settings.json"
    writeFile "${HOME_DIR}/.claude/settings.local.json" '{"local":"old"}'
    writeSkill "${HOME_DIR}/.claude/skills/old-skill" "old"
    writeSkill "${HOME_DIR}/.claude/skills/synced/synced-skill" "synced-old"
    writeFile "${HOME_DIR}/.claude/agents/old-agent.md" "old agent"
    writeFile "${HOME_DIR}/.claude/commands/old-command.md" "old command"
    writeFile "${HOME_DIR}/.claude/rules/old-rule.md" "old rule"
    writeFile "${HOME_DIR}/.claude.json" '{"oauthAccount":{"id":"old"},"mcpServers":{"old-mcp":{"command":"node","args":["old"]}}}'
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{"old-plugin@old-marketplace":[{"scope":"user","installPath":"/nonexistent","version":"1.0.0"}]}}'
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{"old-marketplace":{"source":{"source":"github","repo":"owner/old-marketplace"}}}'
    writeFile "${HOME_DIR}/.claude/plugins/data/old-plugin-old-marketplace/data.txt" "old-data"
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{\"sync_command\":\"make -C {dotfiles_dir} sync\"}"
    writeFile "${HOME_DIR}/.claude/projects/p.json" "project"

    OUT=$(runHR backup 2>&1)
    RC=$?
    checkEq "rollback: 백업 준비" "0" "${RC}"
    local archive
    archive=$(latestArchive)
    [[ -n "${archive}" && -f "${archive}" ]]; check "rollback: archive 존재" "$?"

    # 백업 뒤 상태를 바꾼다
    rm -f "${HOME_DIR}/.claude/settings.json"
    writeFile "${HOME_DIR}/.claude/settings.json" '{"new":true}'
    writeFile "${HOME_DIR}/.claude/settings.local.json" '{"local":"new"}'
    rm -rf "${HOME_DIR}/.claude/skills/old-skill"
    writeSkill "${HOME_DIR}/.claude/skills/new-skill" "new"
    writeSkill "${HOME_DIR}/.claude/skills/synced/synced-skill" "synced-new"
    rm -rf "${HOME_DIR}/.claude/agents" "${HOME_DIR}/.claude/commands" "${HOME_DIR}/.claude/rules"
    writeFile "${HOME_DIR}/.claude/agents/new-agent.md" "new agent"
    writeFile "${HOME_DIR}/.claude/commands/new-command.md" "new command"
    writeFile "${HOME_DIR}/.claude/rules/new-rule.md" "new rule"
    writeFile "${HOME_DIR}/.claude.json" '{"oauthAccount":{"id":"new"},"mcpServers":{"new-mcp":{"command":"node"}}}'
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{"new-plugin@new-marketplace":[{"scope":"user","installPath":"/nonexistent"}]}}'
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{"new-marketplace":{}}'
    writeFile "${HOME_DIR}/.claude/plugins/data/old-plugin-old-marketplace/data.txt" "new-data"
    : >"${CALLS}"

    local before_dry before_state
    before_dry=$(hashHomeAll)

    OUT=$(runHR rollback "${archive}" --dry-run 2>&1)
    RC=$?
    checkEq "rollback --dry-run: 종료 코드 0" "0" "${RC}"
    checkEq "rollback --dry-run: HOME 무변경" "${before_dry}" "$(hashHomeAll)"
    checkContains "rollback --dry-run: 계획 출력" "old-skill" "${OUT}"

    OUT=$(runHR rollback "${archive}" </dev/null 2>&1)
    RC=$?
    checkEq "rollback (TTY 아님): 종료 코드 0" "0" "${RC}"
    checkEq "rollback (TTY 아님): HOME 무변경" "${before_dry}" "$(hashHomeAll)"
    checkContains "rollback (TTY 아님): 계획만 출력" "TTY" "${OUT}"

    before_state=$(hashHomeAll)
    OUT=$(runHR rollback "${archive}" --yes 2>&1)
    RC=$?
    checkEq "rollback --yes: 종료 코드 0" "0" "${RC}"

    [[ -L "${HOME_DIR}/.claude/settings.json" ]]; check "rollback: settings 심링크 복원" "$?"
    checkEq "rollback: settings 내용 복원" '{"old":true}' "$(cat "${HOME_DIR}/.claude/settings.json")"
    checkEq "rollback: settings.local 복원" '{"local":"old"}' "$(cat "${HOME_DIR}/.claude/settings.local.json")"
    [[ -d "${HOME_DIR}/.claude/skills/old-skill" && ! -e "${HOME_DIR}/.claude/skills/new-skill" ]]
    check "rollback: 사용자 스킬 복원" "$?"
    checkEq "rollback: synced 는 현재 것 보존" "$(printf '# synced-skill\n\nsynced-new')" "$(cat "${HOME_DIR}/.claude/skills/synced/synced-skill/SKILL.md")"
    [[ -f "${HOME_DIR}/.claude/agents/old-agent.md" && ! -e "${HOME_DIR}/.claude/agents/new-agent.md" ]]
    check "rollback: agents 복원" "$?"
    [[ -f "${HOME_DIR}/.claude/commands/old-command.md" && ! -e "${HOME_DIR}/.claude/commands/new-command.md" ]]
    check "rollback: commands 복원" "$?"
    [[ -f "${HOME_DIR}/.claude/rules/old-rule.md" && ! -e "${HOME_DIR}/.claude/rules/new-rule.md" ]]
    check "rollback: rules 복원" "$?"
    checkEq "rollback: MCP 복원" "old" "$(jq -r '.mcpServers["old-mcp"].args[0]' "${HOME_DIR}/.claude.json")"
    checkEq "rollback: MCP 새 항목 제거" "null" "$(jq -c '.mcpServers["new-mcp"] // null' "${HOME_DIR}/.claude.json")"
    checkEq "rollback: claude.json 다른 키 보존" "new" "$(jq -r '.oauthAccount.id' "${HOME_DIR}/.claude.json")"
    checkContains "rollback: 설치 기록 복원" "old-plugin@old-marketplace" "$(cat "${HOME_DIR}/.claude/plugins/installed_plugins.json")"
    checkContains "rollback: 마켓플레이스 기록 복원" "old-marketplace" "$(cat "${HOME_DIR}/.claude/plugins/known_marketplaces.json")"
    checkEq "rollback: 플러그인 데이터 복원" "old-data" "$(cat "${HOME_DIR}/.claude/plugins/data/old-plugin-old-marketplace/data.txt")"
    checkContains "rollback: sync 호출" "make -C ${HOME_DIR}/.dotfiles sync" "$(cat "${CALLS}")"
    checkEq "rollback: projects 보존" "project" "$(cat "${HOME_DIR}/.claude/projects/p.json")"
    checkContains "rollback: 보고서 생성" "rollback-report.md" "${OUT}"
    [[ -f "${HOME_DIR}/.local/state/harness-rebuild/rollback-report.md" ]]; check "rollback: rollback-report.md 파일" "$?"

    # 멱등 — 두 번째도 같은 결과
    OUT=$(runHR rollback "${archive}" --yes 2>&1)
    RC=$?
    checkEq "rollback 멱등: 종료 코드 0" "0" "${RC}"
    checkEq "rollback 멱등: settings 내용" '{"old":true}' "$(cat "${HOME_DIR}/.claude/settings.json")"
    checkContains "rollback 멱등: old-plugin 유지" "old-plugin@old-marketplace" "$(cat "${HOME_DIR}/.claude/plugins/installed_plugins.json")"
}

#--------------------------------------------------------------------------
# 7. 자기 복사본 — 실행 중 소스 폴더가 지워져도 끝까지 실행
#--------------------------------------------------------------------------
testSelfCopy() {
    setupSimpleWorld
    local selfcopy="${HOME_DIR}/.claude/plugins/cache/self-test/harness-rebuild/0.1.0"
    mkdir -p "${selfcopy}"
    cp -R "${SKILL_ROOT}/scripts/." "${selfcopy}/"
    HR_SCRIPT="${selfcopy}/harness-rebuild.sh"

    OUT=$(runHR apply --yes 2>&1)
    RC=$?
    HR_SCRIPT="$HR"
    checkEq "self-copy: 종료 코드 0" "0" "${RC}"
    [[ ! -e "${selfcopy}/harness-rebuild.sh" ]]; check "self-copy: 원본 스크립트 경로는 초기화로 사라짐" "$?"
    [[ -f "${HOME_DIR}/.local/state/harness-rebuild/apply-report.md" ]]; check "self-copy: 끝까지 실행해 보고서 생성" "$?"
    [[ -L "${HOME_DIR}/.claude/settings.json" ]]; check "self-copy: sync 후 settings 링크 재생성" "$?"
    checkNotContains "self-copy: 파일 없음 오류 없음" "No such file" "${OUT}"
}

#--------------------------------------------------------------------------
# 8. 실패 처리
#--------------------------------------------------------------------------
testFailures() {
    setupSimpleWorld
    local before
    before=$(hashHomeAll)

    OUT=$(runHR bogus 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: 알 수 없는 명령은 실패" "$?"

    OUT=$(runHR analyze --bogus 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: 알 수 없는 선택지 실패" "$?"

    OUT=$(runHR rollback 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: rollback 인자 없음 실패" "$?"

    OUT=$(runHR backup --dry-run 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: backup 에 맞지 않는 선택지 실패" "$?"

    OUT=$(runHR analyze --config "${SANDBOX}/missing-config.json" 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: 없는 --config 파일 실패" "$?"
    checkContains "failure: 설정 파일 없음 안내" "설정 파일이 없습니다" "${OUT}"

    writeFile "${SANDBOX}/bad-config.json" '{not json'
    OUT=$(runHR analyze --config "${SANDBOX}/bad-config.json" 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: 잘못된 JSON 설정 실패" "$?"
    checkContains "failure: JSON 오류 안내" "JSON" "${OUT}"

    # jq 누락
    writeNoJqBin
    OUT=$(env -i HOME="${HOME_DIR}" USER=tester LANG=C SHELL=/bin/bash TERM=dumb PATH="${NOJQ_DIR}" TMPDIR="${TMP_DIR}" HARNESS_REBUILD_HOST=testhost /bin/bash "${HR}" analyze 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: jq 누락은 실패" "$?"
    checkContains "failure: jq 누락 안내" "jq" "${OUT}"

    # archive 아님 / 경로 이탈
    writeFile "${SANDBOX}/outside/not-archive.txt" "hello"
    tar -czf "${SANDBOX}/bad-archive.tar.gz" -C "${SANDBOX}/outside" not-archive.txt
    OUT=$(runHR analyze --archive "${SANDBOX}/bad-archive.tar.gz" 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: manifest 없는 archive 거부" "$?"
    checkContains "failure: archive 거부 안내" "archive" "${OUT}"

    OUT=$(runHR rollback "${SANDBOX}/bad-archive.tar.gz" --yes 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: rollback 도 잘못된 archive 거부" "$?"

    # HOME 이 루트면 거부
    OUT=$(env -i HOME="/" PATH="${BIN}:/usr/bin:/bin" TMPDIR="${TMP_DIR}" /bin/bash "${HR}" analyze 2>&1)
    RC=$?
    [[ "${RC}" -ne 0 ]]; check "failure: HOME=/ 거부" "$?"

    # tar 실패 — 반쪽 archive 남기지 않음
    writeFailTarBin
    HR_PATH_PREFIX="${FAIL_TAR_DIR}:${BIN}:/usr/bin:/bin:/usr/sbin:/sbin"
    OUT=$(runHR backup 2>&1)
    RC=$?
    HR_PATH_PREFIX=""
    [[ "${RC}" -ne 0 ]]; check "failure: tar 실패는 실패로 끝남" "$?"
    local leftovers
    leftovers=$(find "${HOME_DIR}/backup_dotfiles" -maxdepth 1 -name '*.tar.gz*' -print 2>/dev/null || true)
    checkEq "failure: tar 실패 때 반쪽 archive 없음" "" "${leftovers}"

    checkEq "failure: 시험 중 HOME 변경 없음 (성공 아닌 명령)" "${before}" "$(hashHomeAll)"
}

#--------------------------------------------------------------------------
# 9. 스킬 description 로드 비용 · 트리거 점검 · 플러그인 단위 제안
#--------------------------------------------------------------------------
setupSkillCostWorld() {
    freshHome
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{
      "enabledPlugins": {
        "alpha@test-marketplace": true,
        "beta@test-marketplace": true,
        "unused-plugin@test-marketplace": true
      },
      "extraKnownMarketplaces": {"test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}}}
    }'
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{
      \"workspace_dirs\": [\"${HOME_DIR}/workspaces\"],
      \"sync_command\": \"make -C {dotfiles_dir} sync\"
    }"

    local alpha_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/alpha/1.0.0"
    local beta_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/beta/1.0.0"
    local unused_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/unused-plugin/1.0.0"
    local duplicate_desc='Use when the user runs the shared demo workflow across plugins and projects with consistent steps and expected results for repeatable checks.'

    writeSkillFrontmatter "${alpha_path}/skills/alpha-skill" '"Use when the user asks for alpha tasks."'
    writeSkillFrontmatter "${alpha_path}/skills/short-skill" '"Compact helper for demo."'
    writeSkillFrontmatter "${alpha_path}/skills/dup-skill" "\"${duplicate_desc}\""
    writeSkill "${alpha_path}/skills/no-desc-skill" "missing description"
    writeSkillFrontmatter "${beta_path}/skills/beta-skill" "\"${duplicate_desc}\""
    writeSkillFrontmatter "${unused_path}/skills/unused-skill" '"Use when the user asks for unused plugin tasks."'
    writeSkillFrontmatter "${HOME_DIR}/.claude/skills/user-skill" '"Use when testing user skill description cost."'
    writeSkillFrontmatter "${HOME_DIR}/workspaces/app/.claude/skills/ws-skill" '"Use when working with workspace skill descriptions."'

    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" "{
      \"version\": 2,
      \"plugins\": {
        \"alpha@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${alpha_path}\"}],
        \"beta@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${beta_path}\"}],
        \"unused-plugin@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${unused_path}\"}]
      }
    }"
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{"test-marketplace":{"source":{"source":"github","repo":"owner/test-marketplace"}}}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{}}'
}

testSkillCost() {
    setupSkillCostWorld

    local alpha_desc='Use when the user asks for alpha tasks.'
    local user_desc='Use when testing user skill description cost.'
    local ws_desc='Use when working with workspace skill descriptions.'
    local alpha_bytes user_bytes ws_bytes alpha_tokens user_tokens ws_tokens

    alpha_bytes=$(printf '%s' "${alpha_desc}" | wc -c | tr -d ' ')
    user_bytes=$(printf '%s' "${user_desc}" | wc -c | tr -d ' ')
    ws_bytes=$(printf '%s' "${ws_desc}" | wc -c | tr -d ' ')
    alpha_tokens=$(( (alpha_bytes + 3) / 4 ))
    user_tokens=$(( (user_bytes + 3) / 4 ))
    ws_tokens=$(( (ws_bytes + 3) / 4 ))

    OUT=$(runHR analyze 2>&1)
    RC=$?
    checkEq "skill cost: 종료 코드 0" "0" "${RC}"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"

    checkEq "skill cost: 켜진 플러그인 3개" "3" "$(jq '.skillCost.enabledPlugins | length' "${plan}")"
    checkEq "skill cost: alpha 스킬 수" "4" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .skillCount' "${plan}")"
    checkEq "skill cost: alpha 항목 스킬 수" "4" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .skills | length' "${plan}")"
    checkEq "skill cost: 스킬 description 바이트" "${alpha_bytes}" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .skills[] | select(.name=="alpha-skill") | .descriptionBytes' "${plan}")"
    checkEq "skill cost: 스킬 대략 토큰 (bytes/4 올림)" "${alpha_tokens}" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .skills[] | select(.name=="alpha-skill") | .estimatedTokens' "${plan}")"
    checkEq "skill cost: alpha 플러그인 합계 바이트" "$((alpha_bytes + $(printf '%s' 'Compact helper for demo.' | wc -c | tr -d ' ') + $(printf '%s' 'Use when the user runs the shared demo workflow across plugins and projects with consistent steps and expected results for repeatable checks.' | wc -c | tr -d ' ')))" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .descriptionBytes' "${plan}")"
    checkEq "skill cost: 사용자 스킬 바이트/토큰" "${user_bytes}/${user_tokens}" "$(jq -r '.skillCost.totals.user | "\(.descriptionBytes)/\(.estimatedTokens)"' "${plan}")"
    checkEq "skill cost: workspace 스킬 바이트/토큰" "${ws_bytes}/${ws_tokens}" "$(jq -r '.skillCost.totals.workspace | "\(.descriptionBytes)/\(.estimatedTokens)"' "${plan}")"
    checkEq "skill cost: 전체 합계 = 스킬별 합" "$(jq '[.skillCost.enabledPlugins[].skills[].descriptionBytes, .skillCost.userSkills[].descriptionBytes, .skillCost.workspaceSkills[].descriptionBytes] | add' "${plan}")" "$(jq '.skillCost.totals.all.descriptionBytes' "${plan}")"
    checkEq "skill cost: 전체 토큰 합계 = 스킬별 토큰 합" "$(jq '[.skillCost.enabledPlugins[].skills[].estimatedTokens, .skillCost.userSkills[].estimatedTokens, .skillCost.workspaceSkills[].estimatedTokens] | add' "${plan}")" "$(jq '.skillCost.totals.all.estimatedTokens' "${plan}")"
    checkEq "skill cost: 전체 스킬 수 (플러그인 6 + 사용자 1 + workspace 1)" "8" "$(jq '.skillCost.totals.all.skillCount' "${plan}")"

    local findings
    findings=$(jq -r '.skillCost.descriptionFindings[] | .kind + ":" + .name' "${plan}")
    checkContains "skill cost: description 없음 finding" "missing-description:no-desc-skill" "${findings}"
    checkContains "skill cost: 짧고 트리거 없음 finding" "short-no-trigger:short-skill" "${findings}"
    checkContains "skill cost: description 중복 finding (alpha)" "duplicate-description:dup-skill" "${findings}"
    checkContains "skill cost: description 중복 finding (beta)" "duplicate-description:beta-skill" "${findings}"
    checkNotContains "skill cost: 트리거 있는 description 은 short 아님" "short-no-trigger:alpha-skill" "${findings}"

    checkContains "skill cost: report 비용 절" "## 스킬 description 로드 비용" "$(cat "${report}")"
    checkContains "skill cost: report 플러그인별 표" "| \`alpha@test-marketplace\` | keep | 4 |" "$(cat "${report}")"
    checkContains "skill cost: report 스킬별 바이트" "| plugin | \`alpha@test-marketplace\` | alpha-skill | ${alpha_bytes} | ${alpha_tokens} | 있음 |" "$(cat "${report}")"
    checkContains "skill cost: report 사용자 스킬 합계" "사용자 스킬 1개 (${user_bytes}바이트" "$(cat "${report}")"
    checkContains "skill cost: report 트리거 절" "### description 트리거 점검" "$(cat "${report}")"
    checkContains "skill cost: report description 출처 안내" "스킬 description 은 플러그인 소스(cc-marketplace)나 해당 스킬 문서에서 고친다." "$(cat "${report}")"
    checkContains "skill cost: report 플러그인 단위 제안 절" "## 플러그인 단위 제안" "$(cat "${report}")"
    checkContains "skill cost: report 사용 기록 미점검 표시" "사용 기록 점검: 미실행" "$(cat "${report}")"
    checkContains "skill cost: report 플러그인 제안 유지" "| \`alpha@test-marketplace\` | 유지 | 4 |" "$(cat "${report}")"

    checkEq "skill cost: 플러그인 제안 수" "3" "$(jq '.skillCost.pluginSuggestions | length' "${plan}")"
    checkContains "skill cost: 플러그인 제안 요약" "스킬 4개 · description" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="alpha@test-marketplace") | .summary' "${plan}")"
    checkNotContains "skill cost: 플러그인 스킬은 사용자 제거 후보 아님" "alpha-skill" "$(jq -r '.skills.remove_user_skills[].name' "${plan}")"
    checkEq "skill cost: 기존 plan 버전 유지" "1" "$(jq '.version' "${plan}")"
    checkEq "skill cost: 기존 skills.entries 유지" "yes" "$([[ "$(jq '.skills.entries | length' "${plan}")" -gt 0 ]] && echo yes || echo no)"

    # archive 분석에서도 백업 메타의 description 크기를 쓴다
    OUT=$(runHR backup 2>&1)
    RC=$?
    checkEq "skill cost archive: 백업 성공" "0" "${RC}"
    local archive
    archive=$(latestArchive)
    rm -rf "${HOME_DIR}/.claude/plugins"
    OUT=$(runHR analyze --archive "${archive}" 2>&1)
    RC=$?
    checkEq "skill cost archive: 종료 코드 0" "0" "${RC}"
    checkEq "skill cost archive: alpha description 바이트 유지" "${alpha_bytes}" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .skills[] | select(.name=="alpha-skill") | .descriptionBytes' "${plan}")"
    checkEq "skill cost archive: alpha description 대략 토큰 유지" "${alpha_tokens}" "$(jq '.skillCost.enabledPlugins[] | select(.id=="alpha@test-marketplace") | .skills[] | select(.name=="alpha-skill") | .estimatedTokens' "${plan}")"
}

#--------------------------------------------------------------------------
# 10. 선택 사용 기록 점검 --usage
#--------------------------------------------------------------------------
testSkillUsage() {
    setupSkillCostWorld
    mkdir -p "${HOME_DIR}/.claude/projects/demo-project"
    cat >"${HOME_DIR}/.claude/projects/demo-project/session-001.jsonl" <<'EOF'
{"type":"user","message":{"role":"user","content":"SECRET_CONVERSATION_TEXT"}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"alpha:alpha-skill"}}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Skill","input":{"skill":"alpha:alpha-skill"}}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t3","name":"Skill","input":{"skill":"beta:beta-skill"}}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t4","name":"Skill","input":{"skill":"ws-skill"}}]}}
not valid json line
EOF
    cat >"${HOME_DIR}/.claude/projects/demo-project/session-002.jsonl" <<'EOF'
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t5","name":"Skill","input":{"skill":"alpha:alpha-skill"}}]}}
EOF

    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    checkEq "usage: 종료 코드 0" "0" "${RC}"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"

    checkEq "usage: 상태 ok" "ok" "$(jq -r '.skillUsage.status' "${plan}")"
    checkEq "usage: 스캔 파일 수" "2" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage: 호출 합계" "5" "$(jq '.skillUsage.invocationTotal' "${plan}")"
    checkEq "usage: 스킬별 호출 집계" "alpha:alpha-skill=3,beta:beta-skill=1,ws-skill=1" "$(jq -r '.skillUsage.invocations | map(.skill + "=" + (.calls | tostring)) | join(",")' "${plan}")"
    checkEq "usage: 슬래시 호출 합계 0" "0" "$(jq '.skillUsage.slashInvocationTotal' "${plan}")"
    checkEq "usage: 슬래시별 집계 비어 있음" "0" "$(jq '.skillUsage.slashInvocations | length' "${plan}")"
    checkContains "usage: 안 씀 후보 플러그인" "unused-plugin@test-marketplace" "$(jq -r '.skillUsage.unusedPlugins[].id' "${plan}")"
    checkNotContains "usage: 사용한 플러그인은 후보 아님 (alpha)" "alpha@test-marketplace" "$(jq -r '.skillUsage.unusedPlugins[].id' "${plan}")"
    checkNotContains "usage: 사용한 플러그인은 후보 아님 (beta)" "beta@test-marketplace" "$(jq -r '.skillUsage.unusedPlugins[].id' "${plan}")"
    checkContains "usage: 안 씀 후보 스킬" "unused-skill" "$(jq -r '.skillUsage.unusedSkills[].name' "${plan}")"
    checkNotContains "usage: 호출된 스킬은 후보 아님 (alpha-skill)" "alpha-skill" "$(jq -r '.skillUsage.unusedSkills[].name' "${plan}")"
    checkNotContains "usage: 호출된 스킬은 후보 아님 (beta-skill)" "beta-skill" "$(jq -r '.skillUsage.unusedSkills[].name' "${plan}")"
    checkNotContains "usage: 맨이름 호출 workspace 스킬은 후보 아님" "ws-skill" "$(jq -r '.skillUsage.unusedSkills[].name' "${plan}")"

    checkEq "usage: 안 쓴 플러그인 제안" "review-remove/제거 검토" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="unused-plugin@test-marketplace") | .recommendation + "/" + .label' "${plan}")"
    checkEq "usage: 사용한 플러그인 제안" "keep/유지" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="alpha@test-marketplace") | .recommendation + "/" + .label' "${plan}")"
    checkContains "usage: 플러그인 제안 요약에 호출·안 씀" "호출 3회 · 안 씀 후보 3/4" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="alpha@test-marketplace") | .summary' "${plan}")"

    local report_text plan_text
    report_text=$(cat "${report}")
    plan_text=$(cat "${plan}")
    checkContains "usage: report 안 쓰는 후보 절" "## 안 쓰는 후보 (사용 기록 점검)" "${report_text}"
    checkContains "usage: report 안 씀 후보 플러그인" "unused-plugin@test-marketplace" "${report_text}"
    checkContains "usage: report 호출 표" "| alpha:alpha-skill | 3 |" "${report_text}"
    checkContains "usage: 요약에 사용 기록" "스킬 사용 기록: 파일 2개 · 호출 5회" "${OUT}"
    checkNotContains "usage: 대화 내용 미출력 (출력)" "SECRET_CONVERSATION_TEXT" "${OUT}"
    checkNotContains "usage: 대화 내용 미출력 (plan)" "SECRET_CONVERSATION_TEXT" "${plan_text}"
    checkNotContains "usage: 대화 내용 미출력 (report)" "SECRET_CONVERSATION_TEXT" "${report_text}"
    checkNotContains "usage: 세션 경로 미출력 (plan)" "session-001" "${plan_text}"
    checkNotContains "usage: 세션 경로 미출력 (report)" "demo-project" "${report_text}"

    # 보고 · 제안만 하고 자동 삭제하지 않는다
    [[ -f "${HOME_DIR}/.claude/plugins/cache/test-marketplace/alpha/1.0.0/skills/alpha-skill/SKILL.md" && -f "${HOME_DIR}/.claude/plugins/cache/test-marketplace/unused-plugin/1.0.0/skills/unused-skill/SKILL.md" ]]
    check "usage: analyze 는 스킬 파일을 지우지 않음" "$?"
    checkEq "usage: 안 쓴 플러그인도 원하는 목록이면 keep" "keep" "$(jq -r '.plugins.all[] | select(.id=="unused-plugin@test-marketplace") | .action' "${plan}")"
    checkEq "usage: 안 쓴 플러그인도 제거 목록에 안 들어감" "no" "$([[ "$(jq -r '.plugins.remove[].id' "${plan}")" == *"unused-plugin@test-marketplace"* ]] && echo yes || echo no)"

    # apply 기본은 usage 스캔 안 함, --dry-run --usage 는 계획만 보고 무변경
    OUT=$(runHR apply --dry-run --yes 2>&1)
    RC=$?
    checkEq "usage: apply dry-run 기본 종료 코드 0" "0" "${RC}"
    checkContains "usage: apply 기본은 사용 기록 미점검" "스킬 사용 기록: 미점검" "${OUT}"
    local before_dry
    before_dry=$(hashHomeAll)
    OUT=$(runHR apply --dry-run --yes --usage 2>&1)
    RC=$?
    checkEq "usage: apply dry-run --usage 종료 코드 0" "0" "${RC}"
    checkEq "usage: apply dry-run HOME 무변경" "${before_dry}" "$(hashHomeAll)"
    checkContains "usage: apply dry-run --usage 요약에 안 씀 후보" "안 씀 후보 플러그인 1개" "${OUT}"
    [[ -f "${HOME_DIR}/.claude/plugins/cache/test-marketplace/unused-plugin/1.0.0/skills/unused-skill/SKILL.md" ]]
    check "usage: apply dry-run 은 스킬 파일을 지우지 않음" "$?"

    # 파일 상한 · 기간 옵션
    touch -t 202001010000 "${HOME_DIR}/.claude/projects/demo-project/session-002.jsonl"
    OUT=$(runHR analyze --usage --usage-days 30 2>&1)
    RC=$?
    checkEq "usage: 기간 옵션 종료 코드 0" "0" "${RC}"
    checkEq "usage: 기간 옵션으로 오래된 파일 제외" "1" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage: 기간 옵션 전체 파일 수" "1" "$(jq '.skillUsage.totalFiles' "${plan}")"
    OUT=$(runHR analyze --usage --usage-days 0 --usage-max-files 1 2>&1)
    RC=$?
    checkEq "usage: 파일 상한 옵션 종료 코드 0" "0" "${RC}"
    checkEq "usage: 파일 상한으로 1개만 스캔" "1" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage: 파일 상한 도달 표시" "true" "$(jq '.skillUsage.capped' "${plan}")"
    checkEq "usage: 상한 때 전체 파일 수 유지" "2" "$(jq '.skillUsage.totalFiles' "${plan}")"

    # 설정 usage_scan 으로 켜기
    jq '. + {usage_scan: true, usage_days: 0, usage_max_files: 10}' "${HOME_DIR}/.config/claude/harness-rebuild.json" >"${SANDBOX}/cfg.tmp"
    mv "${SANDBOX}/cfg.tmp" "${HOME_DIR}/.config/claude/harness-rebuild.json"
    OUT=$(runHR apply --dry-run --yes 2>&1)
    RC=$?
    checkEq "usage: 설정 usage_scan apply dry-run 종료 코드 0" "0" "${RC}"
    checkContains "usage: 설정 usage_scan 이면 apply 분석에서도 스캔" "스킬 사용 기록: 파일 2개" "${OUT}"

    # 기록이 없으면 모든 걸 안 씀으로 단정하지 않는다
    setupSkillCostWorld
    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    checkEq "usage: 기록 없음 종료 코드 0" "0" "${RC}"
    checkEq "usage: 기록 없음 상태" "no-records" "$(jq -r '.skillUsage.status' "${plan}")"
    checkEq "usage: 기록 없음 안 씀 플러그인 후보 없음" "0" "$(jq '.skillUsage.unusedPlugins | length' "${plan}")"
    checkEq "usage: 기록 없음 안 씀 스킬 후보 없음" "0" "$(jq '.skillUsage.unusedSkills | length' "${plan}")"
    checkContains "usage: 기록 없음 안내 (출력)" "스킬 사용 기록: 사용 기록 없음" "${OUT}"
    checkContains "usage: 기록 없음 안내 (report)" "사용 기록 없음 — 세션 기록이 없어 어떤 플러그인 · 스킬도 안 씀으로 단정하지 않는다" "$(cat "${HOME_DIR}/.local/state/harness-rebuild/report.md")"
    checkEq "usage: 기록 없음 때 제안은 유지" "유지" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="unused-plugin@test-marketplace") | .label' "${plan}")"

    # 읽을 수 없는 기록 파일은 조용히 건너뛴다
    mkdir -p "${HOME_DIR}/.claude/projects/demo-project"
    writeFile "${HOME_DIR}/.claude/projects/demo-project/unreadable.jsonl" '{"type":"assistant"}'
    chmod 000 "${HOME_DIR}/.claude/projects/demo-project/unreadable.jsonl"
    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    checkEq "usage: 읽기 실패 파일 건너뛰고 종료 코드 0" "0" "${RC}"
    checkEq "usage: 읽기 실패 파일 건너뜀 수" "1" "$(jq '.skillUsage.skippedFiles' "${plan}")"
    checkEq "usage: 읽을 수 있는 기록만 세면 기록 없음" "no-records" "$(jq -r '.skillUsage.status' "${plan}")"
    chmod 600 "${HOME_DIR}/.claude/projects/demo-project/unreadable.jsonl"
}

#--------------------------------------------------------------------------
# 11. 사용 기록 확장 — 슬래시 · 세션 · 훅 · 명령 · 서브에이전트 제외
#--------------------------------------------------------------------------
setupUsageExtendedWorld() {
    freshHome
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{
      "enabledPlugins": {
        "alpha@test-marketplace": true,
        "hooks-plugin@test-marketplace": true,
        "cmd-plugin@test-marketplace": true
      },
      "extraKnownMarketplaces": {"test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}}}
    }'
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{
      \"sync_command\": \"make -C {dotfiles_dir} sync\"
    }"

    local alpha_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/alpha/1.0.0"
    local hooks_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/hooks-plugin/1.0.0"
    local cmd_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/cmd-plugin/1.0.0"

    writeSkillFrontmatter "${alpha_path}/skills/alpha-skill" '"Use when the user asks for alpha tasks."'
    writeSkillFrontmatter "${hooks_path}/skills/hooks-skill" '"Use when the user asks for hook plugin tasks."'
    writeFile "${hooks_path}/hooks/hooks.json" '{"hooks":{}}'
    writeSkillFrontmatter "${cmd_path}/skills/cmd-skill" '"Use when the user asks for command plugin tasks."'
    writeFile "${cmd_path}/commands/setup.md" "setup command"

    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" "{
      \"version\": 2,
      \"plugins\": {
        \"alpha@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${alpha_path}\"}],
        \"hooks-plugin@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${hooks_path}\"}],
        \"cmd-plugin@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${cmd_path}\"}]
      }
    }"
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{"test-marketplace":{"source":{"source":"github","repo":"owner/test-marketplace"}}}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{}}'
}

testSkillUsageExtended() {
    setupUsageExtendedWorld
    mkdir -p "${HOME_DIR}/.claude/projects/demo/subagents" "${HOME_DIR}/.claude/projects/demo/session-001/subagents"
    cat >"${HOME_DIR}/.claude/projects/demo/session-001.jsonl" <<'EOF'
{"type":"user","message":{"role":"user","content":"SECRET_CONVERSATION_TEXT"}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"alpha:alpha-skill"}}]}}
{"type":"user","message":{"role":"user","content":"<command-name>/cmd-plugin:setup</command-name>"}}
EOF
    cat >"${HOME_DIR}/.claude/projects/demo/session-002.jsonl" <<'EOF'
{"type":"user","message":{"role":"user","content":"<command-name>/cmd-plugin:setup</command-name>"}}
{"type":"user","message":{"role":"user","content":"<command-name>/setup</command-name>"}}
EOF
    cat >"${HOME_DIR}/.claude/projects/demo/subagents/sub-001.jsonl" <<'EOF'
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"s1","name":"Skill","input":{"skill":"hooks-plugin:hooks-skill"}}]}}
{"type":"user","message":{"role":"user","content":"<command-name>/hooks-plugin:hooks-skill</command-name>"}}
EOF
    cat >"${HOME_DIR}/.claude/projects/demo/session-001/subagents/sub-002.jsonl" <<'EOF'
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"s2","name":"Skill","input":{"skill":"alpha:alpha-skill"}}]}}
EOF

    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    checkEq "usage ext: 종료 코드 0" "0" "${RC}"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"

    checkEq "usage ext: 스캔 파일 수 (서브에이전트 제외)" "2" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage ext: 전체 파일 수 (서브에이전트 제외)" "2" "$(jq '.skillUsage.totalFiles' "${plan}")"
    checkEq "usage ext: 스킬 호출 합계 (Skill 도구만)" "1" "$(jq '.skillUsage.invocationTotal' "${plan}")"
    checkEq "usage ext: 스킬별 호출 집계" "alpha:alpha-skill=1" "$(jq -r '.skillUsage.invocations | map(.skill + "=" + (.calls | tostring)) | join(",")' "${plan}")"
    checkEq "usage ext: 슬래시 호출 합계" "3" "$(jq '.skillUsage.slashInvocationTotal' "${plan}")"
    checkEq "usage ext: 슬래시별 집계" "cmd-plugin:setup=2,setup=1" "$(jq -r '.skillUsage.slashInvocations | map(.command + "=" + (.calls | tostring)) | join(",")' "${plan}")"
    checkNotContains "usage ext: 서브에이전트 호출 미포함" "hooks-plugin:hooks-skill" "$(jq -r '.skillUsage.invocations[].skill' "${plan}")"

    checkEq "usage ext: plugins 항목 수" "3" "$(jq '.skillUsage.plugins | length' "${plan}")"
    checkEq "usage ext: alpha 통계" "1/0/0/1/false/[]" "$(jq -r '.skillUsage.plugins[] | select(.plugin=="alpha@test-marketplace") | "\(.skillCalls)/\(.slashCalls)/\(.slashBareCalls)/\(.sessionCount)/\(.hasHooks)/\(.commands)"' "${plan}")"
    checkEq "usage ext: cmd-plugin 통계" "0/2/1/2/false/[\"setup\"]" "$(jq -r '.skillUsage.plugins[] | select(.plugin=="cmd-plugin@test-marketplace") | "\(.skillCalls)/\(.slashCalls)/\(.slashBareCalls)/\(.sessionCount)/\(.hasHooks)/\(.commands)"' "${plan}")"
    checkEq "usage ext: hooks-plugin 통계" "0/0/0/0/true/[]" "$(jq -r '.skillUsage.plugins[] | select(.plugin=="hooks-plugin@test-marketplace") | "\(.skillCalls)/\(.slashCalls)/\(.slashBareCalls)/\(.sessionCount)/\(.hasHooks)/\(.commands)"' "${plan}")"

    checkEq "usage ext: 훅·명령 플러그인은 미사용 플러그인 후보 아님" "0" "$(jq '.skillUsage.unusedPlugins | length' "${plan}")"
    checkEq "usage ext: 훅·명령 플러그인 스킬도 스킬 단위 후보로 남음" "2" "$(jq '.skillUsage.unusedSkills | length' "${plan}")"
    checkContains "usage ext: 훅 플러그인 스킬 스킬 단위 후보" "hooks-skill" "$(jq -r '.skillUsage.unusedSkills | map(.name) | join(",")' "${plan}")"
    checkContains "usage ext: 명령 플러그인 스킬 스킬 단위 후보" "cmd-skill" "$(jq -r '.skillUsage.unusedSkills | map(.name) | join(",")' "${plan}")"
    checkNotContains "usage ext: 호출된 플러그인 스킬은 후보 아님" "alpha-skill" "$(jq -r '.skillUsage.unusedSkills | map(.name) | join(",")' "${plan}")"
    checkEq "usage ext: 훅 플러그인 제안 유지" "keep/유지" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="hooks-plugin@test-marketplace") | .recommendation + "/" + .label' "${plan}")"
    checkEq "usage ext: 명령 플러그인 제안 유지" "keep/유지" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="cmd-plugin@test-marketplace") | .recommendation + "/" + .label' "${plan}")"
    checkContains "usage ext: 훅 플러그인 요약" "훅 있음" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="hooks-plugin@test-marketplace") | .summary' "${plan}")"
    checkContains "usage ext: 명령 플러그인 요약" "명령 1개" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="cmd-plugin@test-marketplace") | .summary' "${plan}")"
    checkEq "usage ext: cmd-plugin 호출 합계" "3" "$(jq '.skillCost.pluginSuggestions[] | select(.id=="cmd-plugin@test-marketplace") | .callCount' "${plan}")"
    checkEq "usage ext: 기존 plan 버전 유지" "1" "$(jq '.version' "${plan}")"
    checkContains "usage ext: 요약에 스킬·슬래시 구분" "스킬 사용 기록: 파일 2개 · 호출 1회 · 슬래시 3회" "${OUT}"

    local report_text
    report_text=$(cat "${report}")
    checkContains "usage ext: report 플러그인별 사용 표" "| 플러그인 | 스킬 호출 | 슬래시 (플러그인:이름) | 슬래시 (이름만) | 세션 | 훅 | 명령 |" "${report_text}"
    checkContains "usage ext: report cmd-plugin 행" "| \`cmd-plugin@test-marketplace\` | 0 | 2 | 1 | 2 | - | setup |" "${report_text}"
    checkContains "usage ext: report hooks-plugin 행" "| \`hooks-plugin@test-marketplace\` | 0 | 0 | 0 | 0 | 있음 | - |" "${report_text}"
    checkContains "usage ext: report 호출 표" "| alpha:alpha-skill | 1 |" "${report_text}"
    checkContains "usage ext: report 슬래시 호출 표" "| 호출 슬래시 명령 | 횟수 |" "${report_text}"
    checkContains "usage ext: report 호출 표 슬래시" "| cmd-plugin:setup | 2 |" "${report_text}"
    checkContains "usage ext: report 호출 표 슬래시 이름만" "| setup | 1 |" "${report_text}"
    checkContains "usage ext: report 스킬 단위 후보" "hooks-skill" "${report_text}"
    checkNotContains "usage ext: report 대화 내용 미출력" "SECRET_CONVERSATION_TEXT" "${report_text}"
    checkNotContains "usage ext: report 서브에이전트 경로 미출력" "sub-001" "${report_text}"
}

#--------------------------------------------------------------------------
# 11b. 스킬 디렉터리 이름 ≠ frontmatter name 매칭
#--------------------------------------------------------------------------
testSkillFrontmatterAlias() {
    freshHome
    writeFile "${HOME_DIR}/dotfiles/claude/settings.json" '{
      "enabledPlugins": {"front@test-marketplace": true},
      "extraKnownMarketplaces": {"test-marketplace": {"source": {"source": "github", "repo": "owner/test-marketplace"}}}
    }'
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{
      \"sync_command\": \"make -C {dotfiles_dir} sync\"
    }"

    local front_path="${HOME_DIR}/.claude/plugins/cache/test-marketplace/front/1.0.0"
    writeSkillFrontmatterNamed "${front_path}/skills/resume" "writing-career-resume" '"Use when the user asks for resume tasks."'
    writeSkillFrontmatterNamed "${front_path}/skills/cover" "cover-letter" '"Use when the user asks for cover letter tasks."'
    writeSkillFrontmatterNamed "${front_path}/skills/letter" "motivation-letter" '"Use when the user asks for motivation letter tasks."'

    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" "{
      \"version\": 2,
      \"plugins\": {
        \"front@test-marketplace\": [{\"scope\": \"user\", \"version\": \"1.0.0\", \"installPath\": \"${front_path}\"}]
      }
    }"
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{"test-marketplace":{"source":{"source":"github","repo":"owner/test-marketplace"}}}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{}}'

    mkdir -p "${HOME_DIR}/.claude/projects/demo"
    cat >"${HOME_DIR}/.claude/projects/demo/session-001.jsonl" <<'EOF'
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"front:writing-career-resume"}}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Skill","input":{"skill":"front:resume"}}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t3","name":"Skill","input":{"skill":"front:motivation-letter"}}]}}
{"type":"user","message":{"role":"user","content":"<command-name>/front:cover-letter</command-name>"}}
EOF
    cat >"${HOME_DIR}/.claude/projects/demo/session-002.jsonl" <<'EOF'
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t4","name":"Skill","input":{"skill":"resume"}}]}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t5","name":"Skill","input":{"skill":"cover-letter"}}]}}
{"type":"user","message":{"role":"user","content":"<command-name>/motivation-letter</command-name>"}}
{"type":"user","message":{"role":"user","content":"<command-name>/resume</command-name>"}}
EOF

    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    checkEq "frontmatter: 종료 코드 0" "0" "${RC}"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"

    checkEq "frontmatter: 스킬 엔트리 이름은 디렉터리 이름" "resume" "$(jq -r '.skills.entries[] | select(.layer=="plugin" and .source=="plugin:front@test-marketplace" and .name=="resume") | .name' "${plan}")"
    checkEq "frontmatter: 스킬 엔트리 frontmatterName" "writing-career-resume" "$(jq -r '.skills.entries[] | select(.layer=="plugin" and .name=="resume") | .frontmatterName' "${plan}")"
    checkEq "frontmatter: skillCost 스킬 frontmatterName" "writing-career-resume" "$(jq -r '.skillCost.enabledPlugins[] | select(.id=="front@test-marketplace") | .skills[] | select(.name=="resume") | .frontmatterName' "${plan}")"

    checkEq "frontmatter: Skill 도구 호출 합계 (frontmatter·디렉터리 합)" "5" "$(jq '.skillUsage.invocationTotal' "${plan}")"
    checkEq "frontmatter: 슬래시 호출 합계" "3" "$(jq '.skillUsage.slashInvocationTotal' "${plan}")"
    checkEq "frontmatter: 플러그인 skillCalls (prefixed·맨이름)" "5" "$(jq '.skillUsage.plugins[] | select(.plugin=="front@test-marketplace") | .skillCalls' "${plan}")"
    checkEq "frontmatter: resume 엔트리 calls (prefixed·맨이름·디렉터리명)" "3" "$(jq '.skillCost.enabledPlugins[] | select(.id=="front@test-marketplace") | .skills[] | select(.name=="resume") | .calls' "${plan}")"
    checkEq "frontmatter: cover 엔트리 calls (맨이름 frontmatter)" "1" "$(jq '.skillCost.enabledPlugins[] | select(.id=="front@test-marketplace") | .skills[] | select(.name=="cover") | .calls' "${plan}")"
    checkEq "frontmatter: letter 엔트리 calls (prefixed frontmatter)" "1" "$(jq '.skillCost.enabledPlugins[] | select(.id=="front@test-marketplace") | .skills[] | select(.name=="letter") | .calls' "${plan}")"
    checkEq "frontmatter: 플러그인 슬래시 통계" "1/2/2" "$(jq -r '.skillUsage.plugins[] | select(.plugin=="front@test-marketplace") | "\(.slashCalls)/\(.slashBareCalls)/\(.sessionCount)"' "${plan}")"
    checkEq "frontmatter: frontmatter name 으로 부른 스킬 엔트리도 사용됨" "0" "$(jq '.skillUsage.unusedSkills | length' "${plan}")"
    checkContains "frontmatter: 플러그인 제안 안 씀 후보 0/3" "안 씀 후보 0/3" "$(jq -r '.skillCost.pluginSuggestions[] | select(.id=="front@test-marketplace") | .summary' "${plan}")"
    checkContains "frontmatter: report frontmatter 호출 포함" "| front:writing-career-resume | 1 |" "$(cat "${report}")"
    checkContains "frontmatter: report 슬래시 이름만 frontmatter" "| motivation-letter | 1 |" "$(cat "${report}")"
}

#--------------------------------------------------------------------------
# 11c. --usage 꺼짐이면 python3 를 부르지 않는다
#--------------------------------------------------------------------------
testUsageNoFileLimit() {
    setupSkillCostWorld
    local project="${HOME_DIR}/.claude/projects/demo-project"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"
    local config="${HOME_DIR}/.config/claude/harness-rebuild.json"
    local i

    mkdir -p "${project}"

    for (( i = 1; i <= 201; i++ )); do
        writeFile "${project}/session-${i}.jsonl" '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"alpha:alpha-skill"}}]}}'
    done

    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    checkEq "usage 상한 없음: 종료 코드 0" "0" "${RC}"
    checkEq "usage 상한 없음: 기본값은 201개 모두 스캔" "201" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage 상한 없음: 호출 합계" "201" "$(jq '.skillUsage.invocationTotal' "${plan}")"
    checkEq "usage 상한 없음: capped false" "false" "$(jq '.skillUsage.capped' "${plan}")"
    checkEq "usage 상한 없음: maxFiles null" "null" "$(jq '.skillUsage.maxFiles' "${plan}")"
    checkContains "usage 상한 없음: report 문구" "(상한 없음 · 건너뜀 0개)" "$(cat "${report}")"

    OUT=$(runHR analyze --usage --usage-max-files 0 2>&1)
    RC=$?
    checkEq "usage 상한 0: 종료 코드 0" "0" "${RC}"
    checkEq "usage 상한 0: 201개 모두 스캔" "201" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage 상한 0: maxFiles null" "null" "$(jq '.skillUsage.maxFiles' "${plan}")"

    jq '. + {usage_scan: true, usage_max_files: 0}' "${config}" >"${SANDBOX}/cfg.tmp"
    mv "${SANDBOX}/cfg.tmp" "${config}"
    OUT=$(runHR analyze 2>&1)
    RC=$?
    checkEq "usage 설정 상한 0: 종료 코드 0" "0" "${RC}"
    checkEq "usage 설정 상한 0: 201개 모두 스캔" "201" "$(jq '.skillUsage.scannedFiles' "${plan}")"
    checkEq "usage 설정 상한 0: maxFiles null" "null" "$(jq '.skillUsage.maxFiles' "${plan}")"
}

testUsageDisabledSkipsPython() {
    setupSkillCostWorld
    local probe="${SANDBOX}/python-probe-bin"
    local log="${SANDBOX}/python-probe.log"

    mkdir -p "${probe}"
    : >"${log}"
    cat >"${probe}/python3" <<EOF
#!/bin/bash
printf 'called %s\n' "\$*" >>"${log}"
exit 97
EOF
    chmod +x "${probe}/python3"

    local saved_prefix="${HR_PATH_PREFIX}"
    HR_PATH_PREFIX="${probe}:${BIN}:/usr/bin:/bin:/usr/sbin:/sbin"
    OUT=$(runHR analyze 2>&1)
    RC=$?
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    checkEq "usage disabled: python3 없이 analyze 성공" "0" "${RC}"
    checkEq "usage disabled: python3 미호출" "" "$(cat "${log}")"
    checkEq "usage disabled: 상태 disabled" "disabled" "$(jq -r '.skillUsage.status' "${plan}")"
    checkEq "usage disabled: maxFiles null" "null" "$(jq '.skillUsage.maxFiles' "${plan}")"
    checkEq "usage disabled: 호출 합계 0" "0" "$(jq '.skillUsage.invocationTotal' "${plan}")"
    checkEq "usage disabled: 슬래시 호출 합계 0" "0" "$(jq '.skillUsage.slashInvocationTotal' "${plan}")"
    checkEq "usage disabled: 기존 필드 유지" "[]" "$(jq -c '.skillUsage.invocations' "${plan}")"
    checkEq "usage disabled: 새 필드 유지" "[]" "$(jq -c '.skillUsage.slashInvocations' "${plan}")"

    OUT=$(runHR analyze --usage 2>&1)
    RC=$?
    HR_PATH_PREFIX="${saved_prefix}"
    [[ "${RC}" -ne 0 ]]; check "usage enabled: python3 실패는 오류" "$?"
    checkContains "usage enabled: 스캔 실패 오류 문구" "사용 기록 스캔(usage_scan.py)에 실패했습니다" "${OUT}"
    checkContains "usage enabled: python3 호출됨" "called" "$(cat "${log}")"
}

#--------------------------------------------------------------------------
# 12. workspace 스킬 스캔 — worktree repo 단위 중복 제거
#--------------------------------------------------------------------------
testWorkspaceWorktreeDedupe() {
    freshHome
    writeFile "${HOME_DIR}/.dotfiles/claude/settings.json" '{"enabledPlugins": {}, "extraKnownMarketplaces": {}}'
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{
      \"workspace_dirs\": [\"${HOME_DIR}/workspaces\"],
      \"sync_command\": \"make -C {dotfiles_dir} sync\"
    }"
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{}}'
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{}}'

    local main_repo="${HOME_DIR}/workspaces/proj"
    local worktree="${HOME_DIR}/workspaces/proj-wt"
    mkdir -p "${main_repo}"
    git -C "${main_repo}" init -q -b main
    git -C "${main_repo}" config user.email "tester@example.invalid"
    git -C "${main_repo}" config user.name "tester"
    writeSkill "${main_repo}/.claude/skills/main-skill" "main"
    git -C "${main_repo}" add -A
    git -C "${main_repo}" commit -q -m "initial"
    git -C "${main_repo}" worktree add -q -b feature "${worktree}"
    rm -rf "${worktree}/.claude/skills/main-skill"
    writeSkill "${worktree}/.claude/skills/wt-skill" "worktree"

    local saved_prefix="${HR_PATH_PREFIX}"
    HR_PATH_PREFIX="/usr/bin:/bin:/usr/sbin:/sbin"
    OUT=$(runHR analyze 2>&1)
    RC=$?
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    checkEq "worktree dedupe: 종료 코드 0" "0" "${RC}"
    checkContains "worktree dedupe: 대표 스킬 포함" "main-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace") | .name' "${plan}")"
    checkNotContains "worktree dedupe: 중복 worktree 스킬 제외" "wt-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace") | .name' "${plan}")"
    checkEq "worktree dedupe: workspace 스킬 항목 수" "1" "$(jq '[.skills.entries[] | select(.layer=="workspace")] | length' "${plan}")"

    (
        cd "${worktree}" || exit 1
        HR_PATH_PREFIX="/usr/bin:/bin:/usr/sbin:/sbin"
        OUT=$(runHR analyze 2>&1)
        printf '%s\n' "$?" >"${SANDBOX}/wt-analyze.rc"
    )
    checkEq "worktree dedupe: cwd worktree 종료 코드 0" "0" "$(cat "${SANDBOX}/wt-analyze.rc")"
    checkContains "worktree dedupe: cwd worktree 스킬 포함" "wt-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace") | .name' "${plan}")"
    checkNotContains "worktree dedupe: cwd 아닌 worktree 스킬 제외" "main-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace") | .name' "${plan}")"
    HR_PATH_PREFIX="${saved_prefix}"
}

testWorkspaceWorktreeRepresentativeOutside() {
    freshHome
    writeFile "${HOME_DIR}/dotfiles/claude/settings.json" '{"enabledPlugins": {}, "extraKnownMarketplaces": {}}'
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "{
      \"workspace_dirs\": [\"${HOME_DIR}/workspaces\"],
      \"sync_command\": \"make -C {dotfiles_dir} sync\"
    }"
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{}}'
    writeFile "${HOME_DIR}/.claude/plugins/known_marketplaces.json" '{}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{}}'

    local main_repo="${HOME_DIR}/outside/proj"
    local worktree="${HOME_DIR}/workspaces/proj-wt"
    mkdir -p "${main_repo}"
    git -C "${main_repo}" init -q -b main
    git -C "${main_repo}" config user.email "tester@example.invalid"
    git -C "${main_repo}" config user.name "tester"
    writeSkill "${main_repo}/.claude/skills/main-skill" "main outside workspace"
    git -C "${main_repo}" add -A
    git -C "${main_repo}" commit -q -m "initial"
    git -C "${main_repo}" worktree add -q -b feature "${worktree}"
    rm -rf "${worktree}/.claude/skills/main-skill"
    writeSkill "${worktree}/.claude/skills/wt-skill" "worktree inside workspace"

    local saved_prefix="${HR_PATH_PREFIX}"
    HR_PATH_PREFIX="/usr/bin:/bin:/usr/sbin:/sbin"
    OUT=$(runHR analyze 2>&1)
    RC=$?
    HR_PATH_PREFIX="${saved_prefix}"
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    checkEq "worktree outside: 종료 코드 0" "0" "${RC}"
    checkContains "worktree outside: workspace 밖 대표 스킬 포함" "main-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace") | .name' "${plan}")"
    checkNotContains "worktree outside: 비대표 worktree 스킬 제외" "wt-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace") | .name' "${plan}")"
    checkEq "worktree outside: workspace 스킬 항목 수" "1" "$(jq '[.skills.entries[] | select(.layer=="workspace")] | length' "${plan}")"
    checkEq "worktree outside: 대표 경로" "${main_repo}/.claude/skills/main-skill" "$(jq -r '.skills.entries[] | select(.layer=="workspace" and .name=="main-skill") | .path' "${plan}")"
    checkEq "worktree outside: 출처 표시" "workspace:${main_repo}" "$(jq -r '.skills.entries[] | select(.layer=="workspace" and .name=="main-skill") | .source' "${plan}")"
}

#--------------------------------------------------------------------------
# 13. 경계 — harness-rebuild 는 초기화 · 재구성 · 백업 분석 · 원하는 상태만 재설치
#--------------------------------------------------------------------------
testScopeBoundary() {
    local repo_root
    repo_root="$(cd "${PLUGIN_ROOT}/../.." && pwd -P)"
    local files=(
        "${PLUGIN_ROOT}/.claude-plugin/plugin.json"
        "${PLUGIN_ROOT}/README.md"
        "${SKILL_ROOT}/SKILL.md"
    )
    local marketplace="${repo_root}/.claude-plugin/marketplace.json"

    if [[ -f "${marketplace}" ]]; then
        files+=("${marketplace}")
    fi

    local file content relative

    for file in "${files[@]}"; do
        content="$(cat "${file}")"
        relative="${file#"${repo_root}/"}"
        checkContains "경계: ${relative} 에 harness-improve 소유 경계" "일상 개선은" "${content}"
        checkContains "경계: ${relative} 에 harness-improve 안내" "harness-improve" "${content}"
        checkNotContains "경계: ${relative} 에 「중복 스킬 정리」 트리거 없음" "「중복 스킬 정리」" "${content}"
        checkNotContains "경계: ${relative} 에 중복 스킬을 정리한다는 문구 없음" "고아 캐시 · MCP 를 정리" "${content}"
    done
}

#--------------------------------------------------------------------------
# 15. 선택 토큰 사용량 점검 --tokens
#--------------------------------------------------------------------------
isoBefore() {
    local seconds=$1 epoch

    epoch=$(( $(date +%s) - seconds ))
    date -u -r "${epoch}" '+%Y-%m-%dT%H:%M:%S.000Z' 2>/dev/null || date -u -d "@${epoch}" '+%Y-%m-%dT%H:%M:%S.000Z'
}

# tokenLine <응답 id> <몇 초 전> <모델> <진입점> <작업 폴더> <입력> <캐시 읽기> <5분 쓰기> <1시간 쓰기> <출력>
tokenLine() {
    printf '{"type":"assistant","timestamp":"%s","entrypoint":"%s","cwd":"%s","message":{"id":"%s","model":"%s","content":[{"type":"text","text":"SECRET_CONVERSATION_TEXT"}],"usage":{"input_tokens":%d,"cache_read_input_tokens":%d,"cache_creation_input_tokens":%d,"cache_creation":{"ephemeral_5m_input_tokens":%d,"ephemeral_1h_input_tokens":%d},"output_tokens":%d}}}\n' \
        "$(isoBefore "$2")" "$4" "$5" "$1" "$3" "$6" "$7" "$(( $8 + $9 ))" "$8" "$9" "${10}"
}

setupTokenWorld() {
    setupSkillCostWorld
    local project="${HOME_DIR}/.claude/projects/demo-project"
    local subagents="${project}/session-main/subagents"
    local i

    rm -f "${SANDBOX}/context.md" "${SANDBOX}/context-fail" "${SANDBOX}/usage.txt" "${SANDBOX}/usage-fail"
    mkdir -p "${subagents}"
    {
        tokenLine r1 10800 model-a cli /work/alpha 0 0 0 40000 10
        tokenLine r1 10799 model-a cli /work/alpha 0 0 0 40000 1000
        tokenLine r2 10740 model-a cli /work/alpha 0 40000 0 1000 0
        tokenLine r3 3000 model-a cli /work/alpha 0 0 0 41000 0
        printf '%s\n' '{"type":"system","subtype":"compact_boundary"}' '{"type":"user","isCompactSummary":true,"message":{"content":"SECRET_CONVERSATION_TEXT"}}'
        tokenLine r4 2900 model-a cli /work/alpha 0 0 0 20000 0
        tokenLine r5 2800 model-b cli /work/alpha 0 0 0 35000 0
        printf '%s\n' '{"type":"assistant","message":{"id":"broken","usage":{"input_tokens":9'
        printf '%s\n' '{"type":"assistant","message":{"id":"no-time","usage":{"input_tokens":9}}}'
    } >"${project}/session-main.jsonl"
    {
        tokenLine old1 864000 model-a cli /work/beta 0 0 0 50000 0
        tokenLine old2 3600 model-a cli /work/beta 0 50000 0 0 0
    } >"${project}/session-resumed.jsonl"
    {
        tokenLine r1 10799 model-a cli /work/beta 0 0 0 40000 1000
        tokenLine fork1 2000 model-a cli /work/beta 0 40000 0 0 0
    } >"${project}/session-forked.jsonl"
    tokenLine sdk1 1000 model-a sdk-cli /work/beta 1000 0 0 0 200 >"${project}/session-sdk.jsonl"
    {
        tokenLine sub1 2000 model-a cli /work/beta 0 0 40000 0 0
        tokenLine sub2 1400 model-a cli /work/beta 0 0 40000 0 0
    } >"${subagents}/agent-001.jsonl"
    writeFile "${subagents}/agent-001.meta.json" '{"agentType":"Explore","description":"SECRET_CONVERSATION_TEXT"}'
    tokenLine stale 100 model-a cli /work/beta 0 0 0 90000 0 >"${project}/session-stale.jsonl"
    touch -t 202001010000 "${project}/session-stale.jsonl"

    # 파일이 많을 때의 병렬 읽기도 지나게 한다
    for (( i = 1; i <= 16; i++ )); do
        writeFile "${project}/session-empty-${i}.jsonl" '{"type":"user","message":{"content":"SECRET_CONVERSATION_TEXT"}}'
    done
}

componentOf() {
    jq -r --arg name "$1" '.tokenUsage.components[] | select(.component == $name) | "\(.requests)/\(.sharePercent)"' "${HOME_DIR}/.local/state/harness-rebuild/plan.json"
}

testTokenUsage() {
    setupTokenWorld
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"
    local content

    writeFile "${SANDBOX}/context.md" '## Context Usage

### Estimated usage by category

| Category | Tokens | Percentage |
|----------|--------|------------|
| System prompt | 3k | 0.8% |
| MCP tools (deferred) | 272.7k | 68.2% |
| Memory files | 3k | 0.8% |
| Free space | 285.1k | 71.3% |

### Memory Files

| Type | Path | Tokens |
|------|------|--------|
| User | /work/home/.claude/rules/common.md | 1k |
| Project | /work/alpha/CLAUDE.md | 2k |

### Skills

| Skill | Source | Tokens |
|-------|--------|--------|
| alpha:one | Plugin (alpha) | ~70 |
| alpha:two | Plugin (alpha) | ~1.5k |'

    OUT=$(runHR analyze --tokens 2>&1)
    RC=$?
    checkEq "tokens: 종료 코드 0" "0" "${RC}"
    checkEq "tokens: 상태 ok · 기본 7일" "ok/7" "$(jq -r '.tokenUsage | "\(.status)/\(.windowDays)"' "${plan}")"
    checkEq "tokens: plan 버전 유지 · 스킬 사용 기록은 켜지 않음" "1/disabled" "$(jq -r '"\(.version)/\(.skillUsage.status)"' "${plan}")"
    checkEq "tokens: 오래된 파일은 읽지 않음" "21" "$(jq '.tokenUsage.scannedFiles' "${plan}")"
    checkEq "tokens: 되풀이된 줄 · 옮겨 적힌 응답 · 기간 밖 응답은 세지 않음" "10/394000" "$(jq -r '.tokenUsage | "\(.requests)/\(.weightedTokens)"' "${plan}")"
    checkEq "tokens: 깨진 줄은 건너뛰고 수만 남김" "2" "$(jq '.tokenUsage.brokenLines' "${plan}")"
    checkEq "tokens: 메인 · 서브에이전트 · SDK 비중" "main=74.11,subagent=25.38,sdk=0.51" "$(jq -r '.tokenUsage.kinds | map("\(.kind)=\(.sharePercent)") | join(",")' "${plan}")"
    checkEq "tokens: 서브에이전트 종류" "Explore/2/1" "$(jq -r '.tokenUsage.agents[] | "\(.agentType)/\(.requests)/\(.files)"' "${plan}")"
    checkEq "tokens: 세션 첫 쓰기" "2/32.99" "$(componentOf firstWrite)"
    checkEq "tokens: 새로 붙은 내용 쓰기" "1/0.51" "$(componentOf incrementalWrite)"
    checkEq "tokens: 1시간 넘게 쉰 뒤 다시 쓰기" "1/20.81" "$(componentOf idleRewrite)"
    checkEq "tokens: 요약 뒤 다시 쓰기" "1/10.15" "$(componentOf compactRewrite)"
    checkEq "tokens: 모델을 바꾼 뒤 다시 쓰기" "1/17.77" "$(componentOf modelChangeRewrite)"
    checkEq "tokens: 그 밖의 다시 쓰기" "1/12.69" "$(componentOf otherRewrite)"
    checkEq "tokens: 캐시 읽기" "3/3.3" "$(componentOf cacheRead)"
    checkEq "tokens: 마지막 줄의 출력으로 센다" "2/1.52" "$(componentOf output)"
    checkEq "tokens: 요약 직전 · 직후 크기" "main/1/41000/20000" "$(jq -r '.tokenUsage.compactions[] | "\(.kind)/\(.count)/\(.medianBeforeTokens)/\(.medianAfterTokens)"' "${plan}")"
    checkEq "tokens: 날짜별 비중의 합" "100" "$(jq '[.tokenUsage.days[].sharePercent] | add | round' "${plan}")"
    checkEq "tokens: 매번 실리는 1,000토큰의 비중" "3.058" "$(jq '.tokenUsage.sharePerThousandStartTokens.all' "${plan}")"

    checkEq "tokens: 시작 항목 — 지연 도구 · 빈 공간 제외" "3000,2000,1570,1000" "$(jq -r '.tokenUsage.startup.items | map(.tokens | tostring) | join(",")' "${plan}")"
    checkEq "tokens: 사용자 파일은 모든 요청으로 어림" "3.06" "$(jq '.tokenUsage.startup.items[] | select(.name == "User: common.md") | .estimatedSharePercent' "${plan}")"
    checkEq "tokens: 프로젝트 파일은 그 폴더의 요청만으로 어림" "4.11" "$(jq '.tokenUsage.startup.items[] | select(.name == "Project: CLAUDE.md") | .estimatedSharePercent' "${plan}")"
    checkContains "tokens: 시작 비용은 세션 기록을 남기지 않고 잰다" "claude -p /context --no-session-persistence" "$(cat "${CALLS}")"

    content="$(cat "${report}")"
    checkContains "tokens: report 세션 종류 표" "| 서브에이전트 | 1 | 2 | 25.38% | 40000 |" "${content}"
    checkContains "tokens: report 가중치의 한계" "모델 사이의 단가 차이와 구독 한도는 반영하지 않는다" "${content}"
    checkContains "tokens: 요약 줄" "토큰 사용량: 요청 10회 · 메인 74.11%" "${OUT}"

    content="${OUT}$(cat "${report}")$(jq -c '.tokenUsage' "${plan}")"
    checkNotContains "tokens: 대화 내용 미출력" "SECRET_CONVERSATION_TEXT" "${content}"
    checkNotContains "tokens: 세션 이름 미출력" "session-main" "${content}"
    checkNotContains "tokens: 프로젝트 폴더 이름 미출력" "demo-project" "${content}"
    checkNotContains "tokens: 작업 폴더 경로 미출력" "/work/" "${content}"

    OUT=$(runHR analyze --tokens --tokens-days 0 2>&1)
    checkEq "tokens: 기간 0 이면 모두 읽는다" "null/22/12" "$(jq -r '.tokenUsage | "\(.windowDays)/\(.scannedFiles)/\(.requests)"' "${plan}")"
}

testTokenUsageFallbacks() {
    setupTokenWorld
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local command_name

    : >"${SANDBOX}/context-fail"
    OUT=$(runHR analyze --tokens 2>&1)
    RC=$?
    checkEq "tokens 실패: claude 가 실패해도 계속한다" "0/ok/unavailable" "${RC}/$(jq -r '.tokenUsage | "\(.status)/\(.startup.status)"' "${plan}")"
    checkContains "tokens 실패: report 에 확인 불가" "항목별 크기: 확인 불가 (claude 종료 코드 1)" "$(cat "${HOME_DIR}/.local/state/harness-rebuild/report.md")"
    rm -f "${SANDBOX}/context-fail"

    OUT=$(runHR analyze --tokens 2>&1)
    checkEq "tokens 실패: 모르는 출력도 확인 불가" "unavailable" "$(jq -r '.tokenUsage.startup.status' "${plan}")"

    rm -rf "${HOME_DIR}/.claude/projects"
    : >"${CALLS}"
    OUT=$(runHR analyze --tokens 2>&1)
    RC=$?
    checkEq "tokens 기록 없음: 상태" "0/no-records" "${RC}/$(jq -r '.tokenUsage.status' "${plan}")"
    checkContains "tokens 기록 없음: 안내" "토큰 사용량: 기간 안의 사용 기록 없음" "${OUT}"
    checkNotContains "tokens 기록 없음: claude 를 부르지 않음" "claude -p" "$(cat "${CALLS}")"

    OUT=$(runHR analyze --usage 2>&1)
    checkEq "tokens 꺼짐: --usage 만으로는 켜지지 않음" "disabled" "$(jq -r '.tokenUsage.status' "${plan}")"
    checkNotContains "tokens 꺼짐: claude 를 부르지 않음" "claude -p" "$(cat "${CALLS}")"

    for command_name in apply backup rollback; do
        OUT=$(runHR "${command_name}" --tokens 2>&1)
        RC=$?
        [[ "${RC}" -ne 0 ]]; check "tokens: ${command_name} 은 거절" "$?"
        checkContains "tokens: ${command_name} 거절 문구" "--tokens 계열 선택지를 받지 않습니다" "${OUT}"
    done
}

# 모델마다 캐시 읽기 100만 · 출력 1,000 토큰을 한 번씩 쓴다
testTokenUsageModelWeights() {
    setupTokenWorld
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"
    local project="${HOME_DIR}/.claude/projects/demo-project"
    local content

    rm -rf "${project}"
    mkdir -p "${project}"
    {
        tokenLine w1 1000 claude-opus-5-6 cli /work/alpha 0 1000000 0 0 1000
        tokenLine w2 990 claude-fable-5-2 cli /work/alpha 0 1000000 0 0 1000
        tokenLine w3 980 claude-haiku-4-5-20251001 cli /work/alpha 0 1000000 0 0 1000
        tokenLine w4 970 claude-opus-4-20250514 cli /work/alpha 0 1000000 0 0 1000
    } >"${project}/session-known.jsonl"

    OUT=$(runHR analyze --tokens 2>&1)
    checkEq "tokens 모델별 비율: 읽기 5만 + 2.5만 + 10만 + 10만, 출력 2만" "4/295000" "$(jq -r '.tokenUsage | "\(.requests)/\(.weightedTokens)"' "${plan}")"
    checkEq "tokens 모델별 비율: 모델의 비중" "claude-fable-5-2=10.17,claude-haiku-4-5-20251001=35.59,claude-opus-4-20250514=35.59,claude-opus-5-6=18.64" "$(jq -r '.tokenUsage.models | sort_by(.model) | map("\(.model)=\(.sharePercent)") | join(",")' "${plan}")"
    checkEq "tokens 모델별 비율: 쓴 비율을 남긴다" "0.025,0.1,0.1,0.05" "$(jq -r '.tokenUsage.cacheReadWeights | [.["claude-fable-5-2"], .["claude-haiku-4-5-20251001"], .["claude-opus-4-20250514"], .["claude-opus-5-6"]] | map(tostring) | join(",")' "${plan}")"
    checkEq "tokens 모델별 비율: 매번 실리는 1,000토큰도 모델별 읽기 비율로" "0.5" "$(jq '.tokenUsage.sharePerThousandStartTokens.all' "${plan}")"
    checkEq "tokens 모델별 비율: 모르는 모델 없음" "0/0" "$(jq -r '.tokenUsage | "\(.defaultWeightRequests)/\(.defaultWeightModels | length)"' "${plan}")"
    checkEq "tokens 모델별 비율: 출처와 확인한 날짜" "true" "$(jq '.tokenUsage.priceSource | (.url | startswith("https://")) and (.checkedOn | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))' "${plan}")"
    content="$(cat "${report}")"
    checkContains "tokens 모델별 비율: report 에 비율과 출처" "claude-opus-5-6 0.05 (" "${content}"
    checkNotContains "tokens 모델별 비율: 모르는 모델이 없으면 안내도 없음" "단가표에 없는 모델의 요청" "${content}"

    # 표에 없는 새 버전을 비슷한 이름의 비율로 계산하면 안 된다
    {
        tokenLine u1 960 claude-opus-5-60 cli /work/alpha 0 1000000 0 0 1000
        tokenLine u2 950 claude-opus-99 cli /work/alpha 0 1000000 0 0 1000
        tokenLine u3 940 claude-opus-99 cli /work/alpha 0 1000000 0 0 1000
    } >"${project}/session-unknown.jsonl"

    OUT=$(runHR analyze --tokens 2>&1)
    checkEq "tokens 모르는 모델: 기본 비율 0.1 로 계산" "7/610000" "$(jq -r '.tokenUsage | "\(.requests)/\(.weightedTokens)"' "${plan}")"
    checkEq "tokens 모르는 모델: 요청 수를 남긴다" "3/claude-opus-5-60=1,claude-opus-99=2" "$(jq -r '.tokenUsage | "\(.defaultWeightRequests)/" + (.defaultWeightModels | map("\(.model)=\(.requests)") | join(","))' "${plan}")"
    checkContains "tokens 모르는 모델: report 에 드러낸다" "단가표에 없는 모델의 요청 3회는 캐시 읽기를 기본 비율 0.1 로 계산했다: claude-opus-5-60 1회 · claude-opus-99 2회" "$(cat "${report}")"
}

writeUsageText() {
    local limits=$1

    writeFile "${SANDBOX}/usage.txt" "You are using the subscription of person@example.com

${limits}

What's contributing to your usage?
Approximate · sessions on this machine only · shares overlap

Last 24h · 1 request · 1 session
  64%  Start fresh when you switch tasks · run /clear
  Top skills: /alpha:one 3%

Last 7d · 18,401 requests · 168 sessions
  36%  Trim ~/workspace-root/secret-project/CLAUDE.md · 3k tokens per request
  12%  Trim ~/My Work/secret-project/NOTES.md · 1k tokens per request
  28%  Check which model \"general-purpose\" subagents use
  Top subagents: general-purpose 28%, alpha:dev <1%, +1 more
  Top MCP servers: plugin:beta:mcp 5%"
}

testTokenUsageReport() {
    setupTokenWorld
    local plan="${HOME_DIR}/.local/state/harness-rebuild/plan.json"
    local report="${HOME_DIR}/.local/state/harness-rebuild/report.md"
    local content

    writeUsageText "Current week (all models): 47% used · day 5 of 7 · resets Jan 4 at 9am (Asia/Seoul)
Current week (Other): 15.5% used"
    OUT=$(runHR analyze --tokens 2>&1)
    RC=$?
    checkEq "/usage: 상태 · 모르는 줄 없음" "0/ok/0" "${RC}/$(jq -r '.tokenUsage.usageReport | "\(.status)/\(.unparsedLines)"' "${plan}")"
    checkEq "/usage: 한도 사용률과 초기화 시각" "Current week (all models)=47=Jan 4 at 9am (Asia/Seoul),Current week (Other)=15.5=null" "$(jq -r '.tokenUsage.usageReport.limits | map("\(.name)=\(.usedPercent)=\(.resets)") | join(",")' "${plan}")"
    checkEq "/usage: 24시간 · 7일 묶음" "24h/1/1/1,7d/18401/168/3" "$(jq -r '.tokenUsage.usageReport.windows | map("\(.window)/\(.requests)/\(.sessions)/\(.tips | length)") | join(",")' "${plan}")"
    checkEq "/usage: 슬래시 명령은 그대로" "run /clear" "$(jq -r '.tokenUsage.usageReport.windows[0].tips[0].detail' "${plan}")"
    checkEq "/usage: 권고의 경로는 파일 이름만" "36=Trim CLAUDE.md=3k tokens per request" "$(jq -r '.tokenUsage.usageReport.windows[1].tips[0] | "\(.sharePercent)=\(.advice)=\(.detail)"' "${plan}")"
    checkEq "/usage: 빈칸이 든 경로도 파일 이름만" "Trim NOTES.md" "$(jq -r '.tokenUsage.usageReport.windows[1].tips[1].advice' "${plan}")"
    checkEq "/usage: 많이 쓴 항목" "subagents:general-purpose=28,alpha:dev=1;MCP servers:plugin:beta:mcp=5" "$(jq -r '.tokenUsage.usageReport.windows[1].top | map(.group + ":" + (.items | map("\(.name)=\(.sharePercent)") | join(","))) | join(";")' "${plan}")"
    checkContains "/usage: 세션 기록을 남기지 않고 부른다" "claude -p /usage --no-session-persistence" "$(cat "${CALLS}")"
    checkContains "/usage: 요약 줄" "/usage: Current week (all models) 47%" "${OUT}"

    content="$(cat "${report}")"
    checkContains "/usage: report 권고 표" "| 36% | Trim CLAUDE.md | 3k tokens per request |" "${content}"
    checkContains "/usage: report 절감률이 아님" "그 항목을 고쳤을 때의 절감률이 아니다" "${content}"
    content="${OUT}${content}$(cat "${plan}")"
    checkNotContains "/usage: 계정 정보 미출력" "example.com" "${content}"
    checkNotContains "/usage: 권고의 폴더 이름 미출력" "secret-project" "${content}"
    checkNotContains "/usage: 빈칸이 든 폴더 이름 미출력" "My Work" "${content}"

    writeUsageText "You are using an API key"
    OUT=$(runHR analyze --tokens 2>&1)
    checkEq "/usage 한도 없음: 권고는 그대로 담는다" "ok/0/2" "$(jq -r '.tokenUsage.usageReport | "\(.status)/\(.limits | length)/\(.windows | length)"' "${plan}")"
    checkContains "/usage 한도 없음: report 안내" "- 한도: 한도 줄 없음" "$(cat "${report}")"

    writeFile "${SANDBOX}/usage.txt" 'Current week (all models): 47% used
Weekly budget is at 12% now

Last 7d · 10 requests · 2 sessions
  Trim something (36%)'
    OUT=$(runHR analyze --tokens 2>&1)
    checkEq "/usage 일부만 바뀜: 모르는 줄 수를 남긴다" "ok/2" "$(jq -r '.tokenUsage.usageReport | "\(.status)/\(.unparsedLines)"' "${plan}")"
    checkContains "/usage 일부만 바뀜: report 안내" "해석하지 못한 줄 2개" "$(cat "${report}")"

    writeFile "${SANDBOX}/usage.txt" 'Usage moved to a new screen for person@example.com'
    OUT=$(runHR analyze --tokens 2>&1)
    RC=$?
    checkEq "/usage 형식 바뀜: 확인 불가로 두고 계속" "0/ok/unavailable" "${RC}/$(jq -r '.tokenUsage | "\(.status)/\(.usageReport.status)"' "${plan}")"
    checkContains "/usage 형식 바뀜: report 에 이유" "확인 불가 (/usage 출력을 읽지 못함)" "$(cat "${report}")"
    checkNotContains "/usage 형식 바뀜: 원문을 옮기지 않음" "example.com" "$(cat "${report}" "${plan}")"

    : >"${SANDBOX}/usage-fail"
    OUT=$(runHR analyze --tokens 2>&1)
    RC=$?
    checkEq "/usage 실패: 나머지는 계속" "0/ok/claude 종료 코드 1" "${RC}/$(jq -r '.tokenUsage | "\(.status)/\(.usageReport.reason)"' "${plan}")"
}

#--------------------------------------------------------------------------
# 실행
#--------------------------------------------------------------------------
writeFakeCommands
writeNoJqBin
writeFailTarBin

testBackup
testReset
testAnalyze
testDryRun
testApply
testRollback
testSelfCopy
testFailures
testSkillCost
testSkillUsage
testSkillUsageExtended
testSkillFrontmatterAlias
testUsageNoFileLimit
testUsageDisabledSkipsPython
testTokenUsage
testTokenUsageModelWeights
testTokenUsageFallbacks
testTokenUsageReport
testWorkspaceWorktreeDedupe
testWorkspaceWorktreeRepresentativeOutside
testScopeBoundary

echo ""
echo "통과 ${passed} · 실패 ${failed}"
if (( failed > 0 )); then
    exit 1
fi
exit 0
