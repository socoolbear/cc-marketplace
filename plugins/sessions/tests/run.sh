#!/usr/bin/env bash
#
# sessions 시험 — child-session spawn.sh 가 권한 플래그를 부모 claude 프로세스에서 읽는지, 세션 링크 환경 변수를 자식에 넘기는지 본다.
# 가짜 부모는 이름이 claude 인 bash 심링크로 띄우고, spawn.sh 는 --dry-run 으로 실행할 명령만 받아 본다.
# 끝에 restart-sessions 의 tests/restart_test.py 도 돈다.
#
#   bash tests/run.sh

set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly CHILD_SPAWN="${PLUGIN_ROOT}/skills/child-session/scripts/spawn.sh"

# mktemp 이 실패하면 cd "" 가 지금 폴더에 남아 정리 단계가 저장소를 지운다 — 빈 값이면 바로 멈춘다
readonly WORK="$(tmpDir="$(mktemp -d)" && [[ -n "${tmpDir}" ]] && cd "${tmpDir}" && pwd -P)"
[[ -n "${WORK}" ]] || { echo "임시 폴더를 만들지 못했다 (mktemp)" >&2; exit 1; }

PARENT_PID=""
trap '[[ -n "${PARENT_PID}" ]] && kill "${PARENT_PID}" 2>/dev/null; rm -rf "${WORK}"' EXIT

readonly FAKE_CLAUDE="${WORK}/bin/claude"
readonly SESSION_ID="11111111-2222-3333-4444-555555555555"
# Fable 쉼 스위치 파일 — 시험마다 이 경로에 쓰고 지운다 (실제 사용자 파일을 읽지 않게)
readonly PAUSE_FILE="${WORK}/state/fable-paused-until"

mkdir -p "${WORK}/bin" "${WORK}/home/.claude/projects/p"
ln -s /bin/bash "${FAKE_CLAUDE}"
touch "${WORK}/home/.claude/projects/p/${SESSION_ID}.jsonl"
echo "# 브리프" > "${WORK}/brief.md"

passed=0
failed=0
OUT=""

ok() {
  passed=$((passed + 1))
  echo "ok   $1"
}

fail() {
  failed=$((failed + 1))
  echo "FAIL $1 — $2"
}

# 주어진 인자로 가짜 부모 claude 를 띄운다 (ps 의 args 에 그대로 보인다)
startParent() {
  stopParent
  "${FAKE_CLAUDE}" -c 'sleep 60; :' _ "$@" &
  PARENT_PID=$!
}

stopParent() {
  if [[ -n "${PARENT_PID}" ]]; then
    kill "${PARENT_PID}" 2>/dev/null
    wait "${PARENT_PID}" 2>/dev/null
  fi

  PARENT_PID=""
}

# Herdr 쪽 분기로 dry-run 한다 (tmux 를 쓰지 않는다). 출력 중 첫 지시 앞 (-- 앞) 만 OUT 에 담는다
runSpawn() {
  local script="$1"
  shift

  OUT="$(env -u TMUX -u TMUX_PANE -u XDG_STATE_HOME HC_TERMINAL_ID=t0 HOME="${WORK}/home" CLAUDE_PID="${PARENT_PID}" CLAUDE_FABLE_PAUSE_FILE="${PAUSE_FILE}" \
    CLAUDE_CODE_SESSION_ID="${SESSION_ID}" bash "${script}" --dry-run "$@" 2>/dev/null)"
  OUT="${OUT%% -- *}"
}

expectHas() {
  local label="$1"
  local needle="$2"

  if [[ " ${OUT} " == *" ${needle} "* ]]; then
    ok "${label}"
  else
    fail "${label}" "'${needle}' 가 없다: ${OUT}"
  fi
}

expectLacks() {
  local label="$1"
  local needle="$2"

  # spawn.sh 가 도중에 죽어 출력이 비어도 "없다" 가 참이 되므로 명령이 나왔는지 먼저 본다
  if [[ "${OUT}" != claude\ * ]]; then
    fail "${label}" "실행할 명령이 나오지 않았다: ${OUT}"
    return
  fi

  if [[ " ${OUT} " != *" ${needle} "* ]]; then
    ok "${label}"
  else
    fail "${label}" "'${needle}' 가 있다: ${OUT}"
  fi
}

childArgs=(--parent p --suffix s --brief "${WORK}/brief.md" --cwd "${WORK}")

startParent --dangerously-skip-permissions -- "hi"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --flag --permission-mode --flag auto
expectHas "child: bypass 부모 → 자식 bypass" "--dangerously-skip-permissions"
expectLacks "child: --flag 의 낡은 --permission-mode 는 버림" "--permission-mode"

runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --resume "${SESSION_ID}" --flag --permission-mode=auto
expectHas "child 재개: bypass 부모 → 자식 bypass" "--dangerously-skip-permissions"
expectLacks "child 재개: --flag 의 --permission-mode=auto 는 버림" "--permission-mode=auto"

startParent --permission-mode plan -- "hi"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --flag --add-dir --flag /tmp/extra --flag --dangerously-skip-permissions
expectHas "child: plan 부모 → 자식 --permission-mode plan" "--permission-mode plan"
expectHas "child: 권한 아닌 --flag 는 그대로" "--add-dir /tmp/extra"
expectLacks "child: --flag 의 bypass 는 버림" "--dangerously-skip-permissions"

# 모델 — 부모의 --model 은 물려주지 않고 --model 옵션 (기본 opus) 으로만 정한다
startParent --model fable -- "hi"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}"
expectHas "child: 모델 기본 opus" "--model opus"
expectLacks "child: fable 부모의 모델을 물려주지 않음" "fable"

runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --model fable
expectHas "child: --model fable 지정" "--model fable"

runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --flag --model --flag fable
expectHas "child: --flag 의 --model 은 버리고 기본 opus" "--model opus"
expectLacks "child: --flag 의 --model fable 은 버림" "fable"

runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --model sonnet --flag --model=fable
expectHas "child: --flag 의 --model= 꼴도 버림, --model 옵션 따름" "--model sonnet"
expectLacks "child: --flag 의 --model=fable 은 버림" "fable"

runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --resume "${SESSION_ID}" --model fable
expectHas "child 재개: --model 옵션으로 띄움" "--model fable"

# Fable 쉼 — 스위치 파일이 앞으로의 시각이면 fable 만 opus 로, 지난 시각 · 깨진 파일은 그대로
mkdir -p "$(dirname "${PAUSE_FILE}")"
printf '%s\nmanual\n' "$(( $(date +%s) + 600 ))" > "${PAUSE_FILE}"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --model fable
expectHas "child: Fable 쉼이면 fable 대신 opus" "--model opus"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --resume "${SESSION_ID}" --model fable
expectHas "child 재개: Fable 쉼이면 opus" "--model opus"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --model sonnet
expectHas "child: Fable 쉼이어도 sonnet 은 그대로" "--model sonnet"
printf '%s' "$(( $(date +%s) - 5 ))" > "${PAUSE_FILE}"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --model fable
expectHas "child: 쉼이 지난 시각이면 fable 그대로" "--model fable"
echo "garbage" > "${PAUSE_FILE}"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}" --model fable
expectHas "child: 스위치 파일이 깨졌으면 fable 그대로" "--model fable"
rm -f "${PAUSE_FILE}"

startParent -- "x --dangerously-skip-permissions --permission-mode auto"
runSpawn "${CHILD_SPAWN}" "${childArgs[@]}"
expectLacks "child: 첫 지시 본문의 bypass 글자는 플래그로 읽지 않음" "--dangerously-skip-permissions"
expectLacks "child: 첫 지시 본문의 --permission-mode 글자는 플래그로 읽지 않음" "--permission-mode"

stopParent

# 세션 링크 STATUSLINE_LINK_URL — 부모 환경에 있으면 --env 없이도 넘기고, --env 로 함께 줘도 한 번만 넘긴다
# envLine <링크 값 (빈 값이면 변수 없음)> [spawn.sh 인자 …] — dry-run 이 stderr 에 적는 넘길 환경 변수 목록
envLine() {
  local link="$1"
  shift

  env -u TMUX -u TMUX_PANE -u STATUSLINE_LINK_URL HC_TERMINAL_ID=t0 HOME="${WORK}/home" ${link:+STATUSLINE_LINK_URL="${link}"} \
    bash "${CHILD_SPAWN}" --dry-run "${childArgs[@]}" "$@" 2>&1 >/dev/null | sed -n 's/^넘길 환경 변수: //p'
}

expectEnv() {
  local label="$1"
  local expected="$2"

  if [[ "${OUT}" == "${expected}" ]]; then
    ok "${label}"
  else
    fail "${label}" "'${expected}' 가 아니다: ${OUT}"
  fi
}

OUT="$(envLine https://example.com/x)"
expectEnv "child: 부모의 세션 링크를 넘김" "STATUSLINE_LINK_URL"
OUT="$(envLine "")"
expectEnv "child: 세션 링크가 없으면 넘기지 않음" "없음"
OUT="$(envLine https://example.com/x --env STATUSLINE_LINK_URL)"
expectEnv "child: --env 와 겹쳐도 한 번" "STATUSLINE_LINK_URL"

# $CLAUDE_PID 가 없으면 조상 프로세스에서 이름이 claude 인 것을 찾는다
cat > "${WORK}/run-child.sh" <<EOF
env -u TMUX -u TMUX_PANE -u CLAUDE_PID HC_TERMINAL_ID=t0 HOME="${WORK}/home" \\
  bash "${CHILD_SPAWN}" --dry-run --parent p --suffix s --brief "${WORK}/brief.md" --cwd "${WORK}" 2>/dev/null
EOF
OUT="$("${FAKE_CLAUDE}" -c 'bash "$1"; :' _ "${WORK}/run-child.sh" --permission-mode acceptEdits)"
OUT="${OUT%% -- *}"
expectHas "child: \$CLAUDE_PID 없으면 조상 claude 에서 읽음" "--permission-mode acceptEdits"

# restart-sessions restart.py — 다시 열 인자 · 넘길 환경 변수 · 이름으로 고르기 (Python 시험, 실패 줄은 그대로 보인다)
if python3 "${PLUGIN_ROOT}/tests/restart_test.py"; then
  ok "restart: restart_test.py"
else
  fail "restart: restart_test.py" "위 FAIL 줄"
fi

echo "통과 ${passed} · 실패 ${failed}"

[[ "${failed}" -eq 0 ]]
