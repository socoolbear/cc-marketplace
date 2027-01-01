#!/usr/bin/env bash
# harness-rebuild — 백업 · 최초 설치 상태 초기화 · 분석 · 반영 · 되돌리기.
# 세션 Bash 도구의 시간 제한 때문에 터미널이나 Claude Code 프롬프트의 ! 에서 실행한다.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HARNESS_REBUILD_SCRIPT_DIR="${SCRIPT_DIR}"
HARNESS_REBUILD_ENTRY="${SCRIPT_DIR}/harness-rebuild.sh"

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

# reset 이 설치 폴더를 지워도 끝까지 돌도록 자기 사본으로 다시 실행한다.
reexecFromCopy "$@"

initPaths

# shellcheck source=lib/backup.sh
source "${SCRIPT_DIR}/lib/backup.sh"
# shellcheck source=lib/reset.sh
source "${SCRIPT_DIR}/lib/reset.sh"
# shellcheck source=lib/inventory.sh
source "${SCRIPT_DIR}/lib/inventory.sh"
# shellcheck source=lib/skillcost.sh
source "${SCRIPT_DIR}/lib/skillcost.sh"
# shellcheck source=lib/tokenusage.sh
source "${SCRIPT_DIR}/lib/tokenusage.sh"
# shellcheck source=lib/analyze.sh
source "${SCRIPT_DIR}/lib/analyze.sh"
# shellcheck source=lib/apply.sh
source "${SCRIPT_DIR}/lib/apply.sh"
# shellcheck source=lib/rollback.sh
source "${SCRIPT_DIR}/lib/rollback.sh"

# shellcheck disable=SC2329 # EXIT trap
onExit() {
    local status=$?

    restoreSettings || true
    if (( status != 0 )) && [[ "${COMMAND:-}" == "apply" ]] && [[ -n "${BACKUP_ARCHIVE:-}" ]] && [[ -z "${ROLLBACK_HINT_PRINTED:-}" ]]; then
        printf '  옛 상태로 되돌리기: bash %s rollback "%s" --yes\n' "${HARNESS_REBUILD_ORIGIN:-${BASH_SOURCE[0]}}" "${BACKUP_ARCHIVE}" >&2
    fi
    if [[ -n "${AN_WORK:-}" ]] && declare -F cleanupAnalysisContext >/dev/null 2>&1; then
        cleanupAnalysisContext || true
    fi
    removeSelfCopy || true

    exit "${status}"
}
trap onExit EXIT

if (( $# == 0 )); then
    usage
    exit 2
fi

COMMAND=$1
shift

case "${COMMAND}" in
    analyze)
        commandAnalyze "$@"
        ;;
    backup)
        commandBackup "$@"
        ;;
    apply)
        commandApply "$@"
        ;;
    rollback)
        commandRollback "$@"
        ;;
    -h | --help | help)
        usage
        ;;
    *)
        printf '  x 알 수 없는 명령: %s\n' "${COMMAND}" >&2
        usage >&2
        exit 2
        ;;
esac
