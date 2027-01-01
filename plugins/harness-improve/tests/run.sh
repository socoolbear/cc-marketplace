#!/usr/bin/env bash
# harness-improve 시험 — 격리 HOME · 임시 git 저장소로 정책 · discover · public-guard 를 확인한다.
# 실제 장비 HOME 은 건드리지 않는다.
#
# 사용: bash tests/run.sh
set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
readonly SCRIPTS="${PLUGIN_ROOT}/skills/harness-improve/scripts"
readonly SANDBOX="$(tmpDir="$(mktemp -d "${TMPDIR:-/tmp}/harness-improve-test.XXXXXX")" && [[ -n "${tmpDir}" ]] && cd "${tmpDir}" && pwd -P)"
[[ -n "${SANDBOX}" ]] || { echo "임시 폴더를 만들지 못했다 (mktemp)" >&2; exit 1; }
readonly REAL_HOME="${HOME}"
case "${SANDBOX}" in
    "${REAL_HOME}" | "${REAL_HOME}/"*) echo "시험 루트가 실제 홈 아래다: ${SANDBOX}" >&2; exit 1 ;;
esac
cd "${SANDBOX}" || exit 1
trap 'rm -rf "${SANDBOX}"' EXIT
readonly HOME_DIR="${SANDBOX}/home"
readonly BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"

passed=0
failed=0
OUT=""
RC=0

ok() {
    passed=$((passed + 1))
    echo "PASS $1"
}

fail() {
    failed=$((failed + 1))
    echo "FAIL $1 — $2"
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

    if command grep -qF -- "${needle}" <<<"${haystack}"; then
        ok "${label}"
    else
        fail "${label}" "없음: ${needle}"
    fi
}

checkNotContains() {
    local label=$1 needle=$2 haystack=$3

    if command grep -qF -- "${needle}" <<<"${haystack}"; then
        fail "${label}" "있음: ${needle}"
    else
        ok "${label}"
    fi
}

freshHome() {
    rm -rf "${HOME_DIR}"
    mkdir -p "${HOME_DIR}/.claude" "${HOME_DIR}/.config/claude"
}

writeFile() {
    local path=$1 content=$2

    mkdir -p "$(dirname "${path}")"
    printf '%s\n' "${content}" >"${path}"
}

writeSkill() {
    local dir=$1

    mkdir -p "${dir}"
    printf -- '---\nname: %s\ndescription: "Use when testing %s."\n---\n\nbody\n' "$(basename "${dir}")" "$(basename "${dir}")" >"${dir}/SKILL.md"
}

writeConfig() {
    writeFile "${HOME_DIR}/.config/claude/harness-rebuild.json" "$1"
}

runPy() {
    local script=$1
    shift
    env -i HOME="${HOME_DIR}" PATH="${BASE_PATH}" LANG=en_US.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
        python3 "${SCRIPTS}/${script}" "$@"
}

runPyWithConfig() {
    local config=$1 script=$2
    shift 2
    env -i HOME="${HOME_DIR}" PATH="${BASE_PATH}" LANG=en_US.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
        python3 "${SCRIPTS}/${script}" "$@" --config "${config}"
}

#--------------------------------------------------------------------------
# 1. 정책 검사
#--------------------------------------------------------------------------
testPolicyCheck() {
    freshHome

    OUT=$(runPy policy-check.py cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: 설정 없음 cc-marketplace 차단" "1" "${RC}"
    checkContains "policy: 기본 정책 ask 표시" "ask" "${OUT}"

    writeConfig '{"marketplace_edits": "local-only"}'
    OUT=$(runPy policy-check.py cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: local-only 차단" "1" "${RC}"
    checkContains "policy: local-only 차단 사유" "local-only" "${OUT}"

    OUT=$(runPy policy-check.py device 2>&1)
    RC=$?
    checkEq "policy: local-only 여도 device 는 허용" "0" "${RC}"

    writeConfig '{"marketplace_edits": "allow", "unknown_key": true}'
    OUT=$(runPy policy-check.py cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: allow 통과 · unknown key 무시" "0" "${RC}"
    checkContains "policy: allow 안내" "허용" "${OUT}"

    writeConfig '{"marketplace_edits": "banana"}'
    OUT=$(runPy policy-check.py cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: 잘못된 값은 명시적 오류" "2" "${RC}"
    checkContains "policy: 잘못된 값 오류 문구" "marketplace_edits" "${OUT}"

    writeConfig '{"marketplace_edits": '
    OUT=$(runPy policy-check.py cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: 깨진 JSON 오류" "2" "${RC}"
    checkContains "policy: 깨진 JSON 오류 문구" "JSON" "${OUT}"

    writeConfig '{"marketplace_edits": "local-only"}'
    writeFile "${SANDBOX}/alt-config.json" '{"marketplace_edits": "allow"}'
    OUT=$(runPyWithConfig "${SANDBOX}/alt-config.json" policy-check.py cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: --config 시험 인자로 설정 대체" "0" "${RC}"

    OUT=$(env -i HOME="${HOME_DIR}" PATH="${BASE_PATH}" LANG=en_US.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
        HARNESS_REBUILD_CONFIG="${SANDBOX}/alt-config.json" \
        python3 "${SCRIPTS}/policy-check.py" cc-marketplace 2>&1)
    RC=$?
    checkEq "policy: 환경 변수로 설정 우회 불가" "1" "${RC}"
    checkContains "policy: 환경 변수 우회 차단 사유" "local-only" "${OUT}"
}

#--------------------------------------------------------------------------
# 2. discover — device 범위 · 경로 · 제외 · 깊이
#--------------------------------------------------------------------------
testDiscoverDevice() {
    freshHome
    writeSkill "${HOME_DIR}/.claude/skills/dev-skill"
    writeFile "${HOME_DIR}/.claude/rules/rule.md" "rule"
    writeFile "${HOME_DIR}/.claude/agents/agent.md" "agent"
    writeFile "${HOME_DIR}/.claude/commands/command.md" "command"
    writeFile "${HOME_DIR}/.claude/settings.json" '{"model":"x"}'
    writeFile "${HOME_DIR}/.claude/plugins/installed_plugins.json" '{"version":2,"plugins":{}}'
    writeFile "${HOME_DIR}/.claude.json" '{"mcpServers":{"mcp-a":{"command":"node","args":["MCP_SECRET_VALUE"]},"mcp-b":{"url":"https://example.invalid/mcp"}}}'

    writeConfig "{
      \"workspace_dirs\": [\"${HOME_DIR}/workspaces\"],
      \"marketplace_repo\": \"${HOME_DIR}/cc-marketplace\"
    }"

    writeFile "${HOME_DIR}/cc-marketplace/.claude-plugin/marketplace.json" '{"name":"test-marketplace","plugins":[]}'
    writeSkill "${HOME_DIR}/cc-marketplace/.claude/skills/mkt-skill"

    writeSkill "${HOME_DIR}/workspaces/app/.claude/skills/ws-skill"
    writeSkill "${HOME_DIR}/workspaces/node_modules/pkg/.claude/skills/nm-skill"
    writeSkill "${HOME_DIR}/workspaces/archive/old/.claude/skills/arch-skill"
    writeSkill "${HOME_DIR}/workspaces/app/dist/.claude/skills/dist-skill"
    writeSkill "${HOME_DIR}/workspaces/app/build/.claude/skills/build-skill"
    writeSkill "${HOME_DIR}/workspaces/.venv/x/.claude/skills/venv-skill"
    writeSkill "${HOME_DIR}/workspaces/.bares/y/.claude/skills/bares-skill"
    writeSkill "${HOME_DIR}/workspaces/l1/l2/l3/l4/.claude/skills/depth4-skill"
    writeSkill "${HOME_DIR}/workspaces/l1/l2/l3/l4/l5/.claude/skills/depth5-skill"
    writeSkill "${HOME_DIR}/extra/.claude/skills/extra-skill"

    OUT=$(runPy discover.py --scope device --json 2>&1)
    RC=$?
    checkEq "discover device: 종료 코드 0" "0" "${RC}"
    checkEq "discover device: scope" "device" "$(jq -r '.scope' <<<"${OUT}")"
    checkContains "discover device: 표준 경로 스킬" "dev-skill" "$(jq -r '.items[] | select(.target=="device" and .kind=="skill") | .name' <<<"${OUT}")"
    checkContains "discover device: workspace 스킬" "ws-skill" "$(jq -r '.items[] | select(.target=="workspace") | .name' <<<"${OUT}")"
    checkContains "discover device: marketplace_repo 스킬" "mkt-skill" "$(jq -r '.items[] | select(.target=="cc-marketplace") | .name' <<<"${OUT}")"
    checkContains "discover device: 깊이 4 포함" "depth4-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: 깊이 5 제외" "depth5-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: node_modules 제외" "nm-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: archive 제외" "arch-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: dist 제외" "dist-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: build 제외" "build-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: .venv 제외" "venv-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: .bares 제외" "bares-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover device: --scan 없으면 extra 제외" "extra-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkEq "discover device: MCP 이름" "mcp-a,mcp-b" "$(jq -r '.claude.mcpServers | join(",")' <<<"${OUT}")"
    checkNotContains "discover device: MCP 비밀 값 미출력" "MCP_SECRET_VALUE" "${OUT}"
    checkEq "discover device: 마켓플레이스 확인" "config" "$(jq -r '.marketplace.source' <<<"${OUT}")"
    checkEq "discover device: 마켓플레이스 저장소 항목" "cc-marketplace" "$(jq -r '.repos[] | select(.target=="cc-marketplace") | .target' <<<"${OUT}")"
    checkEq "discover device: 설정 기본값 ask" "ask" "$(jq -r '.config.marketplace_edits' <<<"${OUT}")"
    checkContains "discover device: 쓰기 범위 device" "${HOME_DIR}/.claude" "$(jq -r '.writeTargets[] | select(.target=="device") | .path' <<<"${OUT}")"
    checkNotContains "discover device: read-only 비어 있음" "${HOME_DIR}/.claude/projects" "$(jq -r '.writeTargets[].path' <<<"${OUT}")"

    OUT=$(runPy discover.py --scope device --scan "${HOME_DIR}/extra" --json 2>&1)
    RC=$?
    checkEq "discover device --scan: 종료 코드 0" "0" "${RC}"
    checkContains "discover device --scan: extra 포함" "extra-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkEq "discover device --scan: scanRoots 에 source scan" "scan" "$(jq -r '.scanRoots[] | select(.source=="scan") | .source' <<<"${OUT}")"

    writeConfig '{"marketplace_edits": "invalid"}'
    OUT=$(runPy discover.py 2>&1)
    RC=$?
    checkEq "discover: 잘못된 설정은 오류" "2" "${RC}"
    checkContains "discover: 잘못된 설정 오류 문구" "marketplace_edits" "${OUT}"

    OUT=$(runPy discover.py --scope device "${HOME_DIR}/workspaces" 2>&1)
    RC=$?
    checkEq "discover: device 는 위치 경로 거부" "2" "${RC}"
}

#--------------------------------------------------------------------------
# 3. discover — worktree repo 단위 합치기 · 대표 선택
#--------------------------------------------------------------------------
initGitRepo() {
    local dir=$1 branch=$2

    mkdir -p "${dir}"
    git -C "${dir}" init -q -b "${branch}"
    git -C "${dir}" config user.email "tester@example.invalid"
    git -C "${dir}" config user.name "tester"
}

testDiscoverWorktree() {
    freshHome
    writeConfig "{\"workspace_dirs\": [\"${HOME_DIR}/workspaces\"]}"

    local main_repo="${HOME_DIR}/workspaces/proj"
    local worktree="${HOME_DIR}/workspaces/proj-wt"
    initGitRepo "${main_repo}" main
    writeSkill "${main_repo}/.claude/skills/main-skill"
    git -C "${main_repo}" add -A
    git -C "${main_repo}" commit -q -m "initial"
    git -C "${main_repo}" worktree add -q -b feature "${worktree}"
    rm -rf "${worktree}/.claude/skills/main-skill"
    writeSkill "${worktree}/.claude/skills/wt-skill"
    touch -t 203001010000 "${worktree}"

    OUT=$(runPy discover.py --scope device --json 2>&1)
    RC=$?
    checkEq "discover worktree: 종료 코드 0" "0" "${RC}"
    checkEq "discover worktree: repo 하나로 합침" "1" "$(jq '.repos | length' <<<"${OUT}")"
    checkEq "discover worktree: worktree 수" "2" "$(jq '.repos[0].worktrees | length' <<<"${OUT}")"
    checkEq "discover worktree: 기본 브랜치 대표" "${main_repo}" "$(jq -r '.repos[0].representative' <<<"${OUT}")"
    checkEq "discover worktree: 기본 브랜치" "main" "$(jq -r '.repos[0].defaultBranch' <<<"${OUT}")"
    checkContains "discover worktree: 대표 스킬 포함" "main-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover worktree: 중복 worktree 스킬 제외" "wt-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
}

testDiscoverRepoScope() {
    freshHome
    writeSkill "${HOME_DIR}/.claude/skills/dev-skill"
    writeFile "${HOME_DIR}/.claude/settings.json" '{"model":"x"}'
    mkdir -p "${HOME_DIR}/.claude/projects/demo"
    writeConfig "{\"workspace_dirs\": [\"${HOME_DIR}/workspaces\"], \"marketplace_repo\": \"${HOME_DIR}/cc-marketplace\"}"

    local main_repo="${HOME_DIR}/workspaces/proj"
    local worktree="${HOME_DIR}/workspaces/proj-wt"
    initGitRepo "${main_repo}" main
    writeSkill "${main_repo}/.claude/skills/main-skill"
    git -C "${main_repo}" add -A
    git -C "${main_repo}" commit -q -m "initial"
    git -C "${main_repo}" worktree add -q -b feature "${worktree}"
    rm -rf "${worktree}/.claude/skills/main-skill"
    writeSkill "${worktree}/.claude/skills/wt-skill"

    OUT=$(runPy discover.py --scope repo "${worktree}" --json 2>&1)
    RC=$?
    checkEq "discover repo: 종료 코드 0" "0" "${RC}"
    checkEq "discover repo: scope" "repo" "$(jq -r '.scope' <<<"${OUT}")"
    checkEq "discover repo: 지정 worktree 대표" "${worktree}" "$(jq -r '.repos[0].representative' <<<"${OUT}")"
    checkContains "discover repo: 지정 worktree 스킬" "wt-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover repo: 다른 worktree 스킬 제외" "main-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover repo: 장비 스킬 미포함" "dev-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkEq "discover repo: 쓰기 범위 하나" "1" "$(jq '.writeTargets | length' <<<"${OUT}")"
    checkEq "discover repo: 쓰기 범위 targets" "repo:${worktree}" "$(jq -r '.writeTargets[] | .target + ":" + .path' <<<"${OUT}")"
    checkEq "discover repo: 사용 기록은 읽기 전용 참고" "true" "$(jq -r '.readonly.projects.exists' <<<"${OUT}")"
    checkEq "discover repo: settings 읽기 전용 참고" "true" "$(jq -r '.readonly.settings.exists' <<<"${OUT}")"
    checkNotContains "discover repo: 쓰기 범위에 장비 경로 없음" "${HOME_DIR}/.claude" "$(jq -r '.writeTargets[].path' <<<"${OUT}")"

    local plain_repo="${HOME_DIR}/plain-repo"
    writeSkill "${plain_repo}/.claude/skills/plain-skill"
    OUT=$(runPy discover.py --scope repo "${plain_repo}" --json 2>&1)
    RC=$?
    checkEq "discover repo (비 git): 종료 코드 0" "0" "${RC}"
    checkContains "discover repo (비 git): 스킬 포함" "plain-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkEq "discover repo (비 git): 쓰기 범위 경로" "${plain_repo}" "$(jq -r '.writeTargets[0].path' <<<"${OUT}")"
}

testDiscoverLatestMtime() {
    freshHome
    writeConfig "{\"workspace_dirs\": [\"${HOME_DIR}/workspaces\"]}"

    local main_repo="${HOME_DIR}/workspaces/topic-repo"
    local other="${HOME_DIR}/workspaces/other-wt"
    initGitRepo "${main_repo}" topic
    writeSkill "${main_repo}/.claude/skills/topic-skill"
    git -C "${main_repo}" add -A
    git -C "${main_repo}" commit -q -m "initial"
    git -C "${main_repo}" worktree add -q -b other "${other}"
    rm -rf "${other}/.claude/skills/topic-skill"
    writeSkill "${other}/.claude/skills/other-skill"
    touch -t 202001010000 "${main_repo}"
    touch -t 203001010000 "${other}"

    OUT=$(runPy discover.py --scope device --json 2>&1)
    RC=$?
    checkEq "discover latest: 종료 코드 0" "0" "${RC}"
    checkEq "discover latest: 최신 mtime worktree 대표" "${other}" "$(jq -r '.repos[0].representative' <<<"${OUT}")"
    checkContains "discover latest: 대표 스킬 포함" "other-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
    checkNotContains "discover latest: 오래된 worktree 스킬 제외" "topic-skill" "$(jq -r '.items[].name' <<<"${OUT}")"
}

#--------------------------------------------------------------------------
# 4. public-guard
#--------------------------------------------------------------------------
testPublicGuard() {
    freshHome
    mkdir -p "${SANDBOX}/fixtures"

    writeFile "${SANDBOX}/fixtures/clean.md" '~/.claude/skills 와 .env, vendor-src/ 는 일반 예시다.'
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/clean.md" 2>&1)
    RC=$?
    checkEq "guard: 깨끗한 파일 통과" "0" "${RC}"
    checkContains "guard: 통과 안내" "통과" "${OUT}"

    printf '/Users/%s/code/demo\n' "sampleuser" >"${SANDBOX}/fixtures/home-user.txt"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/home-user.txt" 2>&1)
    RC=$?
    checkEq "guard: 실제 홈 경로 (/Users/<name>) 실패" "1" "${RC}"
    checkContains "guard: 홈 경로 종류 표시" "홈 경로" "${OUT}"
    checkContains "guard: 파일 · 줄 표시" "home-user.txt:1" "${OUT}"
    checkNotContains "guard: 발견한 경로 값을 찍지 않음" "sampleuser" "${OUT}"

    printf '~/co%s/demo\n' "de" >"${SANDBOX}/fixtures/home-code.txt"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/home-code.txt" 2>&1)
    RC=$?
    checkEq "guard: 홈 code 폴더 경로 실패" "1" "${RC}"
    checkContains "guard: 홈 code 폴더 종류 표시" "~/co""de/" "${OUT}"

    printf 'token=%s%s\n' "gh" "p_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" >"${SANDBOX}/fixtures/secret-token.txt"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/secret-token.txt" 2>&1)
    RC=$?
    checkEq "guard: 비밀 값 패턴 실패" "1" "${RC}"
    checkContains "guard: 비밀 값 종류 표시" "GitHub 토큰" "${OUT}"
    checkNotContains "guard: 비밀 값 미출력" "ABCDEFGH" "${OUT}"

    printf '%s%s\n' "-----BEGIN " "RSA PRIVATE KEY-----" >"${SANDBOX}/fixtures/private-key.txt"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/private-key.txt" 2>&1)
    RC=$?
    checkEq "guard: 개인 키 머리 실패" "1" "${RC}"
    checkContains "guard: 개인 키 종류 표시" "비밀 키 머리" "${OUT}"

    writeFile "${HOME_DIR}/.config/dotfiles/sensitive-words" "localblockedword"
    writeFile "${SANDBOX}/fixtures/local-word.md" "this mentions LOCALBLOCKEDWORD here"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/local-word.md" 2>&1)
    RC=$?
    checkEq "guard: 로컬 금지어 실패" "1" "${RC}"
    checkContains "guard: 로컬 금지어 표시" "로컬 금지어" "${OUT}"
    checkNotContains "guard: 로컬 금지어 미출력" "localblockedword" "${OUT}"

    mkdir -p "${SANDBOX}/fixtures/tree/.git"
    writeFile "${SANDBOX}/fixtures/tree/ok.md" "clean"
    printf '/Users/%s/code/demo\n' "ignored" >"${SANDBOX}/fixtures/tree/.git/config"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/tree" 2>&1)
    RC=$?
    checkEq "guard: 디렉토리 검사 · .git 제외" "0" "${RC}"

    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/missing.txt" 2>&1)
    RC=$?
    checkEq "guard: 없는 경로 실패" "1" "${RC}"

    printf '\377\376\001\002' >"${SANDBOX}/fixtures/not-utf8.bin"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/not-utf8.bin" 2>&1)
    RC=$?
    checkEq "guard: UTF-8 아님 파일은 검사 불가 실패" "1" "${RC}"
    checkContains "guard: UTF-8 아님 파일 이름 표시" "not-utf8.bin" "${OUT}"
    checkContains "guard: UTF-8 아님 검사 불가 문구" "검사 불가" "${OUT}"

    writeFile "${SANDBOX}/fixtures/unreadable.txt" "clean content"
    chmod 000 "${SANDBOX}/fixtures/unreadable.txt"
    OUT=$(runPy public-guard.py "${SANDBOX}/fixtures/unreadable.txt" 2>&1)
    RC=$?
    chmod 600 "${SANDBOX}/fixtures/unreadable.txt"
    checkEq "guard: 읽기 실패 파일은 검사 불가 실패" "1" "${RC}"
    checkContains "guard: 읽기 실패 문구" "읽지 못했습니다" "${OUT}"
    checkContains "guard: 읽기 실패 검사 불가 문구" "검사 불가" "${OUT}"

    OUT=$(runPy public-guard.py "${SCRIPTS}/public-guard.py" 2>&1)
    RC=$?
    checkEq "guard: 스크립트 자기 검사 통과" "0" "${RC}"
}

#--------------------------------------------------------------------------
# 5. 경계 — 재료 수집은 harness-rebuild analyze, 판정 · 제안 · 반영은 harness-improve
#--------------------------------------------------------------------------
testScopeBoundary() {
    local skill="${PLUGIN_ROOT}/skills/harness-improve/SKILL.md"
    local checks="${PLUGIN_ROOT}/skills/harness-improve/references/checks.md"
    local targets="${PLUGIN_ROOT}/skills/harness-improve/references/targets.md"
    local review="${PLUGIN_ROOT}/skills/harness-improve/references/review.md"
    local plugin_json="${PLUGIN_ROOT}/.claude-plugin/plugin.json"
    local marketplace="${PLUGIN_ROOT}/../../.claude-plugin/marketplace.json"
    local content

    content="$(cat "${skill}")"
    checkContains "경계: SKILL.md 첫머리 경계 표시" "**경계**" "${content}"
    checkContains "경계: SKILL.md 재료 수집은 harness-rebuild analyze" "재료 수집(중복 · 상시 로드 비용 · 사용 기록 분석)은" "${content}"
    checkContains "경계: SKILL.md 판정 · 제안 · 승인 · 반영 · 진화 기록 소유" "판정 · 제안 · 승인 · 반영 · 진화 기록" "${content}"

    content="$(cat "${checks}")"
    checkContains "경계: checks.md 가 rebuild analysis.md 를 원본으로 가리킴" "skills/harness-rebuild/references/analysis.md" "${content}"
    checkContains "경계: checks.md 가 rebuild config.md 를 원본으로 가리킴" "skills/harness-rebuild/references/config.md" "${content}"
    checkContains "경계: checks.md unusedSkills 표현 통일" "unusedSkills" "${content}"
    checkContains "경계: checks.md 스킬 단위 검토 후보(개별 삭제 아님) 표현" "스킬 단위 검토 후보(개별 삭제 아님)" "${content}"
    checkNotContains "경계: checks.md 스킬 제거 후보 표현 없음" "스킬 제거 후보" "${content}"
    checkContains "경계: checks.md 전체 점검은 켜 둔 한 대의 로컬 예약" "| cc-marketplace 원본의 전체 점검 (아래 「전체 점검 항목」) | 내 dotfiles 가 관리하는 장비 가운데 켜 둔 한 대의 로컬 예약 (launchd) |" "${content}"
    checkContains "경계: checks.md 다른 사람 장비에는 예약을 심지 않음" "| 다른 사람 장비의 주기 점검 예약 | 없음 | **심지 않는다** — 이 플러그인을 설치한 제3자에게 launchd · cron 을 만들지 않는다 |" "${content}"

    content="$(cat "${targets}")"
    checkContains "경계: targets.md 가 rebuild analysis.md 를 원본으로 가리킴" "skills/harness-rebuild/references/analysis.md" "${content}"
    checkNotContains "경계: targets.md 에 worktree 규칙 재서술 없음" "git rev-parse --path-format=absolute --git-common-dir" "${content}"

    content="$(cat "${review}")"
    checkContains "경계: review.md 에 설명 문구 모순 검토 항목" "description · README · SKILL · 매니페스트 문구" "${content}"
    checkContains "경계: review.md 에 이전 소유 트리거 잔존 검토 항목" "이전 소유의 트리거 문구" "${content}"

    content="$(cat "${plugin_json}")"
    checkContains "경계: plugin.json 설명에 rebuild analyze 경계" "harness-rebuild analyze" "${content}"
    checkContains "경계: plugin.json 설명에 harness-improve 판정 경계" "판정 · 제안 · 승인 · 반영 · 진화 기록" "${content}"

    if [[ -f "${marketplace}" ]]; then
        content="$(cat "${marketplace}")"
        checkContains "경계: marketplace.json 설명에 rebuild analyze 경계" "harness-rebuild analyze" "${content}"
        checkContains "경계: marketplace.json 설명에 harness-improve 판정 경계" "판정 · 제안 · 승인 · 반영 · 진화 기록" "${content}"
    fi
}

#--------------------------------------------------------------------------
# 6. 병합 · 설치 — 검증이 통과하면 사용자에게 넘기지 않고, 메인이 서브에이전트에 맡겨 한다
#--------------------------------------------------------------------------
testMergeInstall() {
    local skill="${PLUGIN_ROOT}/skills/harness-improve/SKILL.md"
    local deprecation="${PLUGIN_ROOT}/skills/harness-improve/references/deprecation.md"
    local content

    content="$(cat "${skill}")"
    checkContains "병합: SKILL.md 병합 · 설치를 사용자에게 넘기지 않고 맡겨 한다" "병합과 설치는 사용자에게 넘기지 않고, 메인이 서브에이전트에 맡겨 한다" "${content}"
    checkContains "병합: SKILL.md 검증 실패 시 병합 금지" "하나라도 실패하면 병합하지 않는다" "${content}"
    checkContains "병합: SKILL.md 마켓플레이스 갱신 명령" "claude plugin marketplace update <마켓플레이스>" "${content}"
    checkContains "병합: SKILL.md 플러그인 갱신 명령" "claude plugin update <플러그인>@<마켓플레이스>" "${content}"
    checkNotContains "병합: SKILL.md 에 자동 병합 금지 문구 없음" "자동 병합하지 않는다" "${content}"
    checkNotContains "병합: SKILL.md 에 사용자 절차 위임 문구 없음" "사용자 절차를 따른다" "${content}"

    content="$(cat "${deprecation}")"
    checkNotContains "병합: deprecation.md 에 자동 병합 금지 문구 없음" "자동 병합하지 않고" "${content}"
}

#--------------------------------------------------------------------------
# 7. 토큰 사용량 점검 연결 · 단계별 담당
#--------------------------------------------------------------------------
testUsageAndRoles() {
    local root="${PLUGIN_ROOT}/skills/harness-improve"
    local content

    content="$(cat "${root}/SKILL.md")"
    checkContains "사용량: SKILL.md 트리거에 /usage 결과" "/usage 결과를 붙여 넣으면" "$(sed -n '3p' "${root}/SKILL.md")"
    checkContains "사용량: SKILL.md 흐름이 usage.md 를 가리킴" "[\`references/usage.md\`](references/usage.md) 의 순서를 따른다" "${content}"
    checkContains "사용량: 전체 장비 범위면 묻지 않고 한 번" "범위가 「전체 장비」 인 하네스 개선이면 묻지 않아도 한 번 돌려" "${content}"
    checkContains "사용량: 붙여 넣은 글이 없어도 직접 읽음" "없으면 달라고 하지 않고 직접 읽는다" "${content}"
    checkContains "담당: SKILL.md 단계별 담당 절" "## 단계별 담당" "${content}"
    checkContains "담당: 승인은 메인만" "서브에이전트는 승인을 대신 받지 않고" "${content}"
    checkContains "담당: 메인의 직접 수정은 한두 줄" "고칠 곳을 아는 한두 줄 수정도 직접 한다" "${content}"
    checkContains "담당: 서브에이전트를 못 쓰면 직접" "서브에이전트를 쓸 수 없는 환경이면 같은 순서로 직접 한다" "${content}"

    content="$(cat "${root}/references/checks.md")"
    checkContains "사용량: checks.md 호출 방법" "analyze --tokens --json" "${content}"
    checkContains "사용량: checks.md 주기 점검에는 넣지 않음" "토큰이 쟁점일 때만. 주기 점검에는 넣지 않는다" "${content}"
    checkContains "사용량: checks.md 가 판정 문서를 가리킴" "[\`usage.md\`](usage.md)" "${content}"
    checkContains "사용량: checks.md 전체 점검 제목 유지" "## 전체 점검 항목" "${content}"
    checkContains "사용량: checks.md 전체 점검 표의 열 유지" "| 점검 | 후보 판정 |" "${content}"

    content="$(cat "${root}/references/usage.md")"
    checkContains "사용량: 직접 하는 것은 한두 줄 수정과 한 번짜리 조회" "한두 줄 수정과 한 번짜리 조회는 직접 한다" "${content}"
    checkContains "사용량: 계산 전에 추천하지 않는 원칙" "기록으로 계산하기 전에 추천하지 않는다" "${content}"
    checkContains "사용량: 권고의 비율은 절감률이 아님" "그 항목을 고쳤을 때의 절감률이 아니다" "${content}"
    checkContains "사용량: 24시간과 7일이 다르면 7일" "24시간과 7일이 다르면 7일을 따른다" "${content}"
    checkContains "사용량: 하루 표본으로 판정하지 않음" "기간이 24시간이면 그것만으로 판정하지 않는다" "${content}"
}

#--------------------------------------------------------------------------
# 실행
#--------------------------------------------------------------------------
testPolicyCheck
testDiscoverDevice
testDiscoverWorktree
testDiscoverRepoScope
testDiscoverLatestMtime
testPublicGuard
testScopeBoundary
testMergeInstall
testUsageAndRoles

echo ""
echo "통과 ${passed} · 실패 ${failed}"
if (( failed > 0 )); then
    exit 1
fi
exit 0
