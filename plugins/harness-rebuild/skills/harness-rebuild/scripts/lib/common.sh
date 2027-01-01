#!/usr/bin/env bash
# common.sh — 공통 경로 · 설정 읽기 · 안전한 임시 파일 · settings.json 심링크 보호 ·
# 자가 복사본 실행 · archive 경로 변환 · 보존 경로 지문.

# 하위 스크립트가 source 한 뒤에도 값을 빌릴 수 있게 readonly 를 쓰지 않는다.
COMMAND=""
DRY_RUN=""
ASSUME_YES=""
JSON_OUTPUT=""
CONFIG_FILE_ARG=""
ARCHIVE_ARG=""
AN_ARCHIVE=""
USAGE_SCAN=""
USAGE_DAYS_ARG=""
USAGE_MAX_FILES_ARG=""
TOKEN_SCAN=""
TOKEN_DAYS_ARG=""
CFG_USAGE_SCAN="0"
CFG_USAGE_DAYS=30
CFG_USAGE_MAX_FILES=0

WARNINGS=()
FAILURES=()

#--------------------------------------------------------------------------
# 출력 · 종료
#--------------------------------------------------------------------------

say() {
    printf '%s\n' "$*"
}

step() {
    printf '\n== %s\n' "$*"
}

warn() {
    WARNINGS+=("$*")
    printf '  ! %s\n' "$*" >&2
}

recordFailure() {
    FAILURES+=("$*")
    printf '  x %s\n' "$*" >&2
}

die() {
    printf '  x %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
harness-rebuild — 백업 · 최초 설치 상태 초기화 · 분석 · 필요한 것만 반영 · 되돌리기

  harness-rebuild.sh analyze [--config FILE] [--json] [--archive FILE]
                             [--usage] [--usage-days N] [--usage-max-files N]
                             [--tokens] [--tokens-days N]
      현재(또는 --archive 로 준 백업) 상태를 분석해 report.md · plan.json 을 상태 폴더에 쓰고 요약을 낸다.
      아무것도 바꾸지 않는다. --json 이면 plan.json 내용을 표준출력으로 낸다.
      --usage 는 최근 세션 기록에서 스킬 사용 횟수를 세어 안 씀 후보를 보고한다 (선택 · 기본 꺼짐).
      --usage-days N 은 기간(N일, 0=제한 없음, 기본 30), --usage-max-files N 은 파일 상한(0=제한 없음, 기본 0).
      세션 기록은 스킬 이름 · 호출 횟수 집계만 출력하고 대화 내용 · 경로는 출력하지 않는다.
      --tokens 는 서브에이전트를 포함한 세션 기록의 토큰 사용량을 원인별 비중으로 나누고 세션 시작에 실리는 항목과 /usage 의 한도 · 권고를 읽는다 (선택 · 기본 꺼짐).
      --tokens-days N 은 기간(N일, 0=제한 없음, 기본 7).
  harness-rebuild.sh backup [--config FILE]
      설정 · 설치 산출물 · 스킬 · MCP 를 archive 로 만든다 (폴더 700 · 파일 600).
  harness-rebuild.sh apply [--config FILE] [--dry-run] [--yes] [--archive FILE]
                           [--usage] [--usage-days N] [--usage-max-files N]
      백업 → 최초 설치 상태로 초기화 → 백업 분석 → 원하는 상태 반영 → 검증 → 보고서 · 되돌리기 안내.
      --dry-run 이면 계획만 보여 주고 아무것도 바꾸지 않는다.
      --yes 가 없으면 터미널(TTY) 에서만 한 번 묻는다. TTY 가 아니면 계획만 출력하고 끝난다.
      --archive 는 이미 만든 백업을 분석 · 복원 입력으로 쓴다.
      --usage 계열은 분석 보고에만 쓰고 기본은 꺼져 있다. 안 씀 후보는 보고 · 제안만 하며 자동 삭제하지 않는다.
  harness-rebuild.sh rollback ARCHIVE [--config FILE] [--dry-run] [--yes]
      백업 archive 에서 설정 · 스킬 · agents/commands/rules · MCP · 설치기록을 되돌리고 sync 를 부른다.
      --dry-run 이면 보여 주기만 한다. --yes 가 없으면 터미널(TTY) 에서만 한 번 묻는다.

설정: ${HARNESS_REBUILD_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json}
상태: ${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}
백업: ${HARNESS_REBUILD_BACKUP_DIR:-$HOME/backup_dotfiles}
EOF
}

#--------------------------------------------------------------------------
# 도구 확인 · 경로
#--------------------------------------------------------------------------

requireJq() {
    command -v jq >/dev/null 2>&1 || die "jq 가 필요합니다 — 설치한 뒤 다시 실행하세요"
}

requireTar() {
    command -v tar >/dev/null 2>&1 || die "tar 가 필요합니다"
}

expandHome() {
    local value=$1 result

    if [[ "${value}" == "~" ]]; then
        result="${HOME}"
    elif [[ "${value}" == "~/"* ]]; then
        result="${HOME}/${value:2}"
    else
        result="${value}"
    fi

    if [[ "${result}" == */ && "${result}" != "/" ]]; then
        result="${result%/}"
    fi
    printf '%s\n' "${result}"
}

initPaths() {
    [[ -n "${HOME:-}" && "${HOME}" != "/" ]] || die "HOME 이 비었거나 루트입니다 — 실행 위치를 확인하세요"
    [[ -n "${USER:-}" ]] || true

    CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
    PRIVATE_CONFIG_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/claude"
    CONFIG_FILE="${HARNESS_REBUILD_CONFIG:-${PRIVATE_CONFIG_DIR}/harness-rebuild.json}"
    MACHINE_SETTINGS="${PRIVATE_CONFIG_DIR}/machine.json"
    HARNESS_KEEP="${PRIVATE_CONFIG_DIR}/harness-keep"
    STATE_DIR="${HARNESS_REBUILD_STATE_DIR:-${HOME}/.local/state/harness-rebuild}"
    BACKUP_DIR="${HARNESS_REBUILD_BACKUP_DIR:-${HOME}/backup_dotfiles}"
    SETTINGS="${CLAUDE_DIR}/settings.json"
    SETTINGS_LOCAL="${CLAUDE_DIR}/settings.local.json"
    CLAUDE_JSON="${HOME}/.claude.json"
    INSTALLED="${CLAUDE_DIR}/plugins/installed_plugins.json"
    KNOWN="${CLAUDE_DIR}/plugins/known_marketplaces.json"
    PLUGIN_DATA_DIR="${CLAUDE_DIR}/plugins/data"
    HOST="${HARNESS_REBUILD_HOST:-$(hostname -s 2>/dev/null || printf 'unknown')}"

    DOTFILES_DIR="${HOME}/.dotfiles"
    SYNC_COMMAND="make -C {dotfiles_dir} sync"
    POST_APPLY=""
    WORKSPACE_DIRS=()
    CFG_KEEP_PLUGINS=()
    CFG_KEEP_MARKETPLACES=()
    CFG_KEEP_SKILLS=()
    CFG_KEEP_MCP=()
    CFG_DROP_MCP=()
    CFG_DROP_SKILLS=()
    CFG_CHECKS=()
    CFG_USAGE_SCAN="0"
    CFG_USAGE_DAYS=30
    CFG_USAGE_MAX_FILES=0
}

# 설정 파일을 읽는다 — 없으면 기본값. 명시한 --config 파일이 없으면 오류.
loadConfig() {
    local config_json="{}" value line

    if [[ -n "${CONFIG_FILE_ARG}" ]]; then
        [[ -f "${CONFIG_FILE_ARG}" ]] || die "설정 파일이 없습니다: ${CONFIG_FILE_ARG}"
        CONFIG_FILE="${CONFIG_FILE_ARG}"
    fi

    if [[ -f "${CONFIG_FILE}" ]]; then
        jq -e 'type == "object"' "${CONFIG_FILE}" >/dev/null 2>&1 || die "설정 파일을 JSON 객체로 읽지 못했습니다: ${CONFIG_FILE}"
        config_json=$(cat "${CONFIG_FILE}")
    elif [[ -n "${CONFIG_FILE_ARG}" ]]; then
        die "설정 파일이 없습니다: ${CONFIG_FILE_ARG}"
    fi

    value=$(jq -r '.dotfiles_dir // "~/.dotfiles"' <<<"${config_json}")
    DOTFILES_DIR=$(expandHome "${value}")

    SYNC_COMMAND=$(jq -r 'if has("sync_command") and .sync_command != null then .sync_command else "make -C {dotfiles_dir} sync" end' <<<"${config_json}")
    POST_APPLY=$(jq -r '.post_apply // ""' <<<"${config_json}")

    WORKSPACE_DIRS=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && WORKSPACE_DIRS+=("$(expandHome "${line}")")
    done < <(jq -r '.workspace_dirs // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_KEEP_PLUGINS=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_KEEP_PLUGINS+=("${line}")
    done < <(jq -r '.keep_plugins // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_KEEP_MARKETPLACES=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_KEEP_MARKETPLACES+=("${line}")
    done < <(jq -r '.keep_marketplaces // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_KEEP_SKILLS=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_KEEP_SKILLS+=("$(expandHome "${line}")")
    done < <(jq -r '.keep_skills // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_KEEP_MCP=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_KEEP_MCP+=("${line}")
    done < <(jq -r '.keep_mcp // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_DROP_MCP=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_DROP_MCP+=("${line}")
    done < <(jq -r '.drop_mcp // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_DROP_SKILLS=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_DROP_SKILLS+=("$(expandHome "${line}")")
    done < <(jq -r '.drop_skills // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    CFG_CHECKS=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && CFG_CHECKS+=("${line}")
    done < <(jq -r '.checks // [] | if type == "array" then .[] else empty end | strings' <<<"${config_json}")

    if [[ "$(jq -r 'if (.usage_scan // false) == true then "1" else "0" end' <<<"${config_json}")" == "1" ]]; then
        CFG_USAGE_SCAN="1"
    else
        CFG_USAGE_SCAN="0"
    fi
    value=$(jq -r '.usage_days // 30' <<<"${config_json}")
    [[ "${value}" =~ ^[0-9]+$ ]] || value=30
    CFG_USAGE_DAYS="${value}"
    value=$(jq -r '.usage_max_files // 0' <<<"${config_json}")
    [[ "${value}" =~ ^(0|[1-9][0-9]*)$ ]] || value=0
    CFG_USAGE_MAX_FILES="${value}"

    DOTFILES_SETTINGS="${DOTFILES_DIR}/claude/settings.json"
}

#--------------------------------------------------------------------------
# 안전 · 임시 파일 · 자기 복사본
#--------------------------------------------------------------------------

assertSafePath() {
    local path=$1

    if [[ -z "${path}" || "${path}" != /* || "${path}" == "/" || "${path%/}" == "${HOME%/}" ]]; then
        die "지우면 안 되는 경로: '${path}'"
    fi
}

POSITIONAL_ARGS=()

parseCommonOptions() {
    POSITIONAL_ARGS=()

    while (( $# > 0 )); do
        case "$1" in
            --config)
                [[ -n "${2:-}" ]] || die "--config 값이 없습니다"
                CONFIG_FILE_ARG=$2
                shift
                ;;
            --json)
                JSON_OUTPUT=1
                ;;
            --dry-run)
                DRY_RUN=1
                ;;
            --yes)
                ASSUME_YES=1
                ;;
            --archive)
                [[ -n "${2:-}" ]] || die "--archive 값이 없습니다"
                ARCHIVE_ARG=$2
                AN_ARCHIVE=$2
                shift
                ;;
            --usage)
                USAGE_SCAN=1
                ;;
            --usage-days)
                [[ -n "${2:-}" && "${2}" =~ ^[0-9]+$ ]] || die "--usage-days 는 0 이상의 정수여야 합니다"
                USAGE_DAYS_ARG=$2
                shift
                ;;
            --usage-max-files)
                [[ -n "${2:-}" && "${2}" =~ ^(0|[1-9][0-9]*)$ ]] || die "--usage-max-files 는 0 이상의 정수여야 합니다"
                USAGE_MAX_FILES_ARG=$2
                shift
                ;;
            --tokens)
                TOKEN_SCAN=1
                ;;
            --tokens-days)
                [[ -n "${2:-}" && "${2}" =~ ^[0-9]+$ ]] || die "--tokens-days 는 0 이상의 정수여야 합니다"
                TOKEN_DAYS_ARG=$2
                shift
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            --)
                shift
                while (( $# > 0 )); do
                    POSITIONAL_ARGS+=("$1")
                    shift
                done
                break
                ;;
            -*)
                die "알 수 없는 선택지: $1"
                ;;
            *)
                POSITIONAL_ARGS+=("$1")
                ;;
        esac
        shift
    done
}

rejectPositionals() {
    if (( ${#POSITIONAL_ARGS[@]} > 0 )); then
        die "알 수 없는 위치 인자: ${POSITIONAL_ARGS[0]}"
    fi
}

makeTempFile() {
    local path

    path=$(mktemp "${TMPDIR:-/tmp}/harness-rebuild.XXXXXX") || die "임시 파일을 만들지 못했습니다"
    [[ -n "${path}" && -f "${path}" ]] || die "임시 파일을 만들지 못했습니다"
    printf '%s\n' "${path}"
}

makeTempDir() {
    local path

    path=$(mktemp -d "${TMPDIR:-/tmp}/harness-rebuild.XXXXXX") || die "임시 폴더를 만들지 못했습니다"
    [[ -n "${path}" && -d "${path}" ]] || die "임시 폴더를 만들지 못했습니다"
    printf '%s\n' "${path}"
}

# ~/... 밖의 스크립트 사본을 만들고 다시 실행한다 — reset 이 설치 폴더를 지워도 끝까지 돌게.
reexecFromCopy() {
    [[ -z "${HARNESS_REBUILD_COPY:-}" ]] || return 0

    local script_dir copy_dir entry_origin
    script_dir="${HARNESS_REBUILD_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)}"
    entry_origin="${HARNESS_REBUILD_ENTRY:-${BASH_SOURCE[0]}}"
    copy_dir=$(mktemp -d "${TMPDIR:-/tmp}/harness-rebuild.XXXXXX") || die "자기 복사본 폴더를 만들지 못했습니다"
    [[ -n "${copy_dir}" && -d "${copy_dir}" ]] || die "자기 복사본 폴더를 만들지 못했습니다"

    if ! cp -R "${script_dir}/." "${copy_dir}/"; then
        rm -rf "${copy_dir}"
        die "자기 복사본을 만들지 못했습니다"
    fi

    HARNESS_REBUILD_COPY="${copy_dir}" HARNESS_REBUILD_ORIGIN="${entry_origin}" \
        exec /bin/bash "${copy_dir}/harness-rebuild.sh" "$@"
}

removeSelfCopy() {
    local copy_dir="${HARNESS_REBUILD_COPY:-}"

    [[ -n "${copy_dir}" ]] || return 0
    case "$(basename "${copy_dir}")" in
        harness-rebuild.*) ;;
        *) return 0 ;;
    esac
    [[ -f "${copy_dir}/harness-rebuild.sh" ]] || return 0
    rm -rf "${copy_dir}"
}

#--------------------------------------------------------------------------
# archive 경로 규칙 — 홈 아래는 HOME 기준 상대 경로, 바깥은 __abs__<절대경로>
#--------------------------------------------------------------------------

pathToMember() {
    local path=$1

    if [[ "${path}" == "${HOME}" ]]; then
        printf '.\n'
        return 0
    fi

    if [[ "${path}" == "${HOME}/"* ]]; then
        printf '%s\n' "${path#"${HOME}/"}"
        return 0
    fi

    printf '__abs__%s\n' "${path#/}"
}

memberToPath() {
    local member=$1

    member="${member#./}"
    case "${member}" in
        __abs__*) printf '/%s\n' "${member#__abs__}" ;;
        .) printf '%s\n' "${HOME}" ;;
        *) printf '%s/%s\n' "${HOME}" "${member}" ;;
    esac
}

validateArchive() {
    local archive=$1 listing line

    requireTar
    [[ -f "${archive}" ]] || die "archive 가 없습니다: ${archive}"
    listing=$(tar -tzf "${archive}" 2>/dev/null) || die "archive 를 읽지 못했습니다: ${archive}"

    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        case "${line}" in
            /*) die "archive 에 절대 경로가 있습니다: ${line}" ;;
            ..|../*|*/..|*/../*) die "archive 에 상위 경로가 있습니다: ${line}" ;;
        esac
    done <<<"${listing}"

    if ! grep -Eq '^(\./)?(manifest\.md|_meta/manifest\.json)$' <<<"${listing}"; then
        die "harness-rebuild 백업 archive 가 아닙니다 (manifest 없음): ${archive}"
    fi
}

extractArchive() {
    local archive=$1 dest=$2

    [[ -n "${dest}" && -d "${dest}" ]] || die "archive 를 풀 폴더가 없습니다"
    tar -xzf "${archive}" -C "${dest}" || die "archive 를 풀지 못했습니다: ${archive}"
}

#--------------------------------------------------------------------------
# 지문 · 해시
#--------------------------------------------------------------------------

hashFile() {
    local path=$1

    if [[ -f "${path}" ]]; then
        shasum -a 256 "${path}" | awk '{print $1}'
        return 0
    fi

    printf 'none\n'
}

hashText() {
    shasum -a 256 | awk '{print $1}'
}

hashTree() {
    local dir=$1

    if [[ ! -d "${dir}" ]]; then
        printf 'none\n'
        return 0
    fi

    (
        cd "${dir}" || exit 0
        find . \( -type f -o -type l \) -print | LC_ALL=C sort | while IFS= read -r item; do
            if [[ -L "${item}" ]]; then
                printf 'L %s -> %s\n' "${item}" "$(readlink "${item}")"
            elif [[ -f "${item}" ]]; then
                printf 'F %s %s\n' "${item}" "$(hashFile "${item}")"
            fi
        done
    ) | hashText
}

preservedSnapshot() {
    local path label

    if [[ ! -f "${CLAUDE_JSON}" ]]; then
        printf 'claude-json-other none\n'
    else
        printf 'claude-json-other %s\n' "$(jq -S 'del(.mcpServers)' "${CLAUDE_JSON}" 2>/dev/null | hashText)"
    fi

    for label in projects sessions history.jsonl file-history paste-cache stats-cache.json shell-snapshots tasks teams .credentials.json; do
        path="${CLAUDE_DIR}/${label}"
        if [[ -d "${path}" ]]; then
            printf '%s %s\n' "${label}" "$(hashTree "${path}")"
        elif [[ -e "${path}" || -L "${path}" ]]; then
            printf '%s %s\n' "${label}" "$(hashFile "${path}")"
        else
            printf '%s none\n' "${label}"
        fi
    done

    printf 'private-config %s\n' "$(hashTree "${PRIVATE_CONFIG_DIR}")"
    printf 'synced-skills %s\n' "$(hashTree "${CLAUDE_DIR}/skills/synced")"
}

#--------------------------------------------------------------------------
# settings.json 지키기 — claude 명령이 심링크를 실파일로 덮지 않게
#--------------------------------------------------------------------------

guardSettings() {
    [[ -z "${DRY_RUN}" && -z "${SETTINGS_SAVED:-}" && -f "${SETTINGS}" ]] || return 0

    SETTINGS_SAVED=$(makeTempFile)
    SETTINGS_LINK=""
    SETTINGS_TRACKED=""
    [[ -L "${SETTINGS}" ]] && SETTINGS_LINK=$(readlink "${SETTINGS}")
    if [[ -n "${SETTINGS_LINK}" && -n "${DOTFILES_SETTINGS:-}" && "${SETTINGS}" -ef "${DOTFILES_SETTINGS}" ]]; then
        SETTINGS_TRACKED=1
    fi
    cat "${SETTINGS}" >"${SETTINGS_SAVED}"
}

restoreSettings() {
    [[ -n "${SETTINGS_SAVED:-}" && -f "${SETTINGS_SAVED}" ]] || return 0

    if [[ -n "${SETTINGS_LINK}" && ! -L "${SETTINGS}" ]]; then
        rm -f "${SETTINGS}"
        ln -s "${SETTINGS_LINK}" "${SETTINGS}"
        say "  settings.json 링크를 되살림 (→ ${SETTINGS_LINK})"
    fi

    if [[ -n "${SETTINGS_TRACKED}" && ! -L "${SETTINGS}" && -f "${SETTINGS}" ]] && ! cmp -s "${SETTINGS_SAVED}" "${SETTINGS}"; then
        cat "${SETTINGS_SAVED}" >"${SETTINGS}"
        say "  settings.json 을 명령 전 내용으로 되돌림"
    elif [[ -n "${SETTINGS_TRACKED}" && -L "${SETTINGS}" ]] && ! cmp -s "${SETTINGS_SAVED}" "${SETTINGS}"; then
        cat "${SETTINGS_SAVED}" >"${SETTINGS}"
        say "  settings.json 을 명령 전 내용으로 되돌림"
    fi

    rm -f "${SETTINGS_SAVED}"
    SETTINGS_SAVED=""
    SETTINGS_TRACKED=""
}

#--------------------------------------------------------------------------
# 명령 실행
#--------------------------------------------------------------------------

runClaude() {
    if [[ -n "${DRY_RUN}" ]]; then
        printf '  [dry] claude %s\n' "$*"
        return 0
    fi
    printf '  $ claude %s\n' "$*"
    (cd "${HOME}" && claude "$@" </dev/null)
}

substituteDotfiles() {
    local command=$1

    while [[ "${command}" == *"{dotfiles_dir}"* ]]; do
        command="${command%%\{dotfiles_dir\}*}${DOTFILES_DIR}${command#*\{dotfiles_dir\}}"
    done
    printf '%s\n' "${command}"
}

runShellCommand() {
    local command=$1

    if [[ -n "${DRY_RUN}" ]]; then
        printf '  [dry] %s\n' "${command}"
        return 0
    fi
    printf '  $ %s\n' "${command}"
    (cd "${HOME}" && /bin/bash -c "${command}" </dev/null)
}

runSyncCommand() {
    local command

    if [[ -z "${SYNC_COMMAND:-}" ]]; then
        say "  sync 명령이 설정에 없어 건너뜀"
        return 0
    fi

    if [[ ! -d "${DOTFILES_DIR}" ]]; then
        say "  dotfiles 폴더가 없어 sync 를 건너뜀 (${DOTFILES_DIR})"
        return 0
    fi

    command=$(substituteDotfiles "${SYNC_COMMAND}")
    guardSettings
    runShellCommand "${command}"
    local status=$?
    restoreSettings
    return "${status}"
}

#--------------------------------------------------------------------------
# 살아 있는 설치 기록 읽기
#--------------------------------------------------------------------------

livePluginInstalled() {
    local id=$1

    [[ -f "${INSTALLED}" ]] || return 1
    jq -e --arg id "${id}" '(.plugins[$id] // []) | map(select((.scope // "user") == "user")) | length > 0' "${INSTALLED}" >/dev/null 2>&1
}

liveInstalledField() {
    local id=$1 field=$2

    [[ -f "${INSTALLED}" ]] || return 0
    jq -r --arg id "${id}" --arg field "${field}" '
        [.plugins[$id][]? | select((.scope // "user") == "user")] | last
        | (.[$field]? // empty)' "${INSTALLED}"
}

liveMarketplaceKnown() {
    local name=$1

    [[ -f "${KNOWN}" ]] || return 1
    jq -e --arg name "${name}" 'has($name)' "${KNOWN}" >/dev/null 2>&1
}

liveMcpPresent() {
    local name=$1

    [[ -f "${CLAUDE_JSON}" ]] || return 1
    jq -e --arg name "${name}" '(.mcpServers // {}) | has($name)' "${CLAUDE_JSON}" >/dev/null 2>&1
}

# marketplace source 객체를 claude plugin marketplace add 인자로 바꾼다.
marketplaceSourceArg() {
    local entry=$1

    jq -r '
        (.source // .) as $s
        | (if ($s | type) == "string" then $s
           elif $s.source == "github" then ($s.repo // "")
           elif $s.source == "directory" then ($s.path // "")
           elif $s.source == "git" or $s.source == "url" then ($s.url // "")
           elif $s.source == "npm" then ($s.package // "")
           else ($s.url // $s.repo // $s.path // "") end)
          + (if ($s | type) == "object" and ($s.ref // "") != "" then "#" + $s.ref else "" end)
    ' <<<"${entry}"
}

isBuiltinId() {
    case "$1" in
        *@builtin) return 0 ;;
        *) return 1 ;;
    esac
}

isInList() {
    local needle=$1
    shift

    local item
    for item in "$@"; do
        [[ "${item}" == "${needle}" ]] && return 0
    done
    return 1
}
