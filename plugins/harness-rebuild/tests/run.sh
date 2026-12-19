#!/usr/bin/env bash
# harness-rebuild 시험 — 격리 HOME · 가짜 claude/make/git · fake tar 로 시나리오 1~8 을 돌린다.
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

echo ""
echo "통과 ${passed} · 실패 ${failed}"
if (( failed > 0 )); then
    exit 1
fi
exit 0
