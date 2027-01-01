#!/usr/bin/env bash
#
# sessions 시험 — child-session spawn.sh 가 권한 플래그를 부모 claude 프로세스에서 읽는지, 세션 링크 환경 변수를 자식에 넘기는지,
# 세션 구조 (조율 하위 세션 지정 · 깊이 · 한도) 를 막고 넘기는지 본다.
# 가짜 부모는 이름이 claude 인 bash 심링크로 띄우고, spawn.sh 는 --dry-run 으로 실행할 명령만 받아 본다.
# 끝에 restart-sessions 의 tests/restart_test.py 와 끝난 세션 닫기의 tests/close_session_test.py 도 돈다.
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

mkdir -p "${WORK}/bin" "${WORK}/home/.claude/projects/p" "${WORK}/home/.claude/sessions"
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

  OUT="$(env -u TMUX -u TMUX_PANE -u XDG_STATE_HOME -u CHILD_SESSION_DEPTH -u CHILD_SESSION_COORDINATOR -u CHILD_SESSION_MAIN HC_TERMINAL_ID=t0 HOME="${WORK}/home" CLAUDE_PID="${PARENT_PID}" CLAUDE_FABLE_PAUSE_FILE="${PAUSE_FILE}" \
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

  env -u TMUX -u TMUX_PANE -u STATUSLINE_LINK_URL -u CHILD_SESSION_DEPTH -u CHILD_SESSION_COORDINATOR -u CHILD_SESSION_MAIN HC_TERMINAL_ID=t0 HOME="${WORK}/home" ${link:+STATUSLINE_LINK_URL="${link}"} \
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

# 세션 구조 세 변수는 늘 넘긴다
readonly TREE_ENV_NAMES="CHILD_SESSION_DEPTH CHILD_SESSION_COORDINATOR CHILD_SESSION_MAIN"

OUT="$(envLine https://example.com/x)"
expectEnv "child: 부모의 세션 링크를 넘김" "STATUSLINE_LINK_URL ${TREE_ENV_NAMES}"
OUT="$(envLine "")"
expectEnv "child: 세션 링크가 없으면 넘기지 않음 (세션 구조 세 변수만)" "${TREE_ENV_NAMES}"
OUT="$(envLine https://example.com/x --env STATUSLINE_LINK_URL)"
expectEnv "child: --env 와 겹쳐도 한 번" "STATUSLINE_LINK_URL ${TREE_ENV_NAMES}"

# $CLAUDE_PID 가 없으면 조상 프로세스에서 이름이 claude 인 것을 찾는다
cat > "${WORK}/run-child.sh" <<EOF
env -u TMUX -u TMUX_PANE -u CLAUDE_PID -u CHILD_SESSION_DEPTH -u CHILD_SESSION_COORDINATOR -u CHILD_SESSION_MAIN HC_TERMINAL_ID=t0 HOME="${WORK}/home" \\
  bash "${CHILD_SPAWN}" --dry-run --parent p --suffix s --brief "${WORK}/brief.md" --cwd "${WORK}" 2>/dev/null
EOF
OUT="$("${FAKE_CLAUDE}" -c 'bash "$1"; :' _ "${WORK}/run-child.sh" --permission-mode acceptEdits)"
OUT="${OUT%% -- *}"
expectHas "child: \$CLAUDE_PID 없으면 조상 claude 에서 읽음" "--permission-mode acceptEdits"

# 세션 구조 — 부른 셸의 CHILD_SESSION_* 로 띄우기를 막거나 허용하고, 띄우는 세션에 넘길 값을 정한다.
# runTree <home> <host: tmux|herdr> <부른 셸의 깊이> <조율> <메인> [spawn.sh 인자 …] — dry-run 의 stdout+stderr 는 OUT, 종료코드는 TREE_CODE.
# tmux 쪽은 --cwd 를 주면 dry-run 까지 tmux 를 부르지 않으므로 가짜 $TMUX 로 돈다
runTree() {
  local home="$1"
  local host="$2"
  local depth="$3"
  local coordinator="$4"
  local main="$5"
  local hostEnv=(HC_TERMINAL_ID=t0)
  shift 5

  if [[ "${host}" == "tmux" ]]; then
    hostEnv=(TMUX=/tmp/fake-tmux,1,0 TMUX_PANE=%0)
  fi

  OUT="$(env -u TMUX -u TMUX_PANE -u HC_TERMINAL_ID -u CLAUDE_PID -u CHILD_SESSION_DEPTH -u CHILD_SESSION_COORDINATOR -u CHILD_SESSION_MAIN \
    "${hostEnv[@]}" HOME="${home}" ${depth:+CHILD_SESSION_DEPTH="${depth}"} ${coordinator:+CHILD_SESSION_COORDINATOR="${coordinator}"} \
    ${main:+CHILD_SESSION_MAIN="${main}"} bash "${CHILD_SPAWN}" --dry-run --brief "${WORK}/brief.md" --cwd "${WORK}" "$@" 2>&1)"
  TREE_CODE=$?
  commandLine="$(printf '%s\n' "${OUT}" | grep '^claude ' | tail -1)"

  if [[ -n "${commandLine}" ]]; then
    OUT="${OUT}"$'\n'"첫 지시: $(lastArgOf "${commandLine}")"
  fi
}

# dry-run 이 %q 로 찍은 명령의 마지막 인자 (첫 지시) — bash 3.2 의 %q 는 한글을 8진수로 바꿔 찍으므로 셸로 다시 읽는다
lastArgOf() {
  eval "set -- $1"
  printf '%s' "${!#}"
}

expectCode() {
  local label="$1"
  local expected="$2"

  if [[ "${TREE_CODE}" == "${expected}" ]]; then
    ok "${label}"
  else
    fail "${label}" "종료코드 ${TREE_CODE} (기대 ${expected}): ${OUT}"
  fi
}

expectOut() {
  local label="$1"
  local needle="$2"

  if [[ "${OUT}" == *"${needle}"* ]]; then
    ok "${label}"
  else
    fail "${label}" "'${needle}' 가 없다: ${OUT}"
  fi
}

expectOutLacks() {
  local label="$1"
  local needle="$2"

  if [[ "${OUT}" != *"${needle}"* ]]; then
    ok "${label}"
  else
    fail "${label}" "'${needle}' 가 있다: ${OUT}"
  fi
}

# addSession <home> <pid> <이름> — 세션 상태 파일 하나 (restart.py 가 읽는 꼴)
addSession() {
  mkdir -p "$1/.claude/sessions"
  printf '{"pid": %s, "sessionId": "sid-%s", "name": "%s", "kind": "interactive", "status": "idle"}\n' "$2" "$3" "$3" \
    > "$1/.claude/sessions/$2-$3.json"
}

readonly TREE_HOME="${WORK}/home"
readonly DEAD_PID=99999999

runTree "${TREE_HOME}" tmux "" "" "" --parent m --suffix coord --coordinator
expectCode "tree: 메인이 --coordinator 로 띄움" 0
expectOut "tree: 조율 하위 세션 값 (깊이 1 · 조율 1 · 메인 m)" "CHILD_SESSION_DEPTH=1 CHILD_SESSION_COORDINATOR=1 CHILD_SESSION_MAIN=m"
expectOut "tree: 첫 지시에 조율 하위 세션 · coordinator.md" "조율 하위 세션입니다 — 하위 세션을 3개까지 띄울 수 있습니다."
expectOut "tree: coordinator.md 절대 경로" "${PLUGIN_ROOT}/skills/child-session/references/coordinator.md"

runTree "${TREE_HOME}" tmux "" "" "" --parent m --suffix coord --coordinator --resume "${SESSION_ID}"
expectCode "tree: --resume 에도 --coordinator" 0
expectOut "tree: 재개 첫 지시에도 조율 하위 세션" "조율 하위 세션입니다"

runTree "${TREE_HOME}" tmux "" "" "" --parent m --suffix plain
expectCode "tree: 메인이 옵션 없이 띄움" 0
expectOut "tree: 지정 없는 하위 세션 값 (깊이 1 · 조율 0)" "CHILD_SESSION_DEPTH=1 CHILD_SESSION_COORDINATOR=0 CHILD_SESSION_MAIN=m"
expectOutLacks "tree: 지정 없는 하위 세션 첫 지시엔 메인 안내 없음" "메인 세션은"

runTree "${TREE_HOME}" tmux 1 1 m --parent m-coord --suffix leaf
expectCode "tree: 조율 하위 세션이 하위 세션을 띄움" 0
expectOut "tree: 그 하위 세션 값 (깊이 2 · 조율 0 · 메인 m)" "CHILD_SESSION_DEPTH=2 CHILD_SESSION_COORDINATOR=0 CHILD_SESSION_MAIN=m"
expectOut "tree: 그 하위 세션 첫 지시에 메인 이름" "메인 세션은 m 입니다 — 승인 · 서브트리 밖 결정 · 부모가 없을 때는 메인 m 에 직접 보내세요."

runTree "${TREE_HOME}" tmux 1 0 m --parent m-plain --suffix leaf
expectCode "tree: 지정 없는 하위 세션은 못 띄움" 2
expectOut "tree: 거부 이유와 분할 요청 안내" "부모에게 [분할 요청] 을 보내세요"

runTree "${TREE_HOME}" tmux 2 0 m --parent m-coord-leaf --suffix x
expectCode "tree: 조율 하위 세션이 띄운 세션은 못 띄움" 2
expectOut "tree: 그 거부 이유" "조율 하위 세션이 띄운 세션은 하위 세션을 띄우지 않습니다"

runTree "${TREE_HOME}" tmux 1 1 m --parent m-coord --suffix c2 --coordinator
expectCode "tree: 조율 하위 세션이 --coordinator 는 못 줌" 2
expectOut "tree: 그 거부 이유" "조율 하위 세션은 메인 세션만 지정합니다"

runTree "${TREE_HOME}" herdr "" "" "" --parent m --suffix coord --coordinator
expectCode "tree: Herdr 에서 --coordinator 는 막음" 2
expectOutLacks "tree: 메인이 부른 거부엔 분할 요청 안내 없음" "[분할 요청]"

runTree "${TREE_HOME}" tmux abc "" "" --parent m --suffix plain
expectCode "tree: 깊이가 숫자가 아니면 인자 오류" 2

# 한도 — 살아 있는 pid 는 이 셸 ($$), 죽은 pid 는 세지 않는다
limitHome="${WORK}/limit-home"
mkdir -p "${limitHome}/.claude/projects/p"

for leaf in a b; do
  addSession "${limitHome}" $$ "m-coord-${leaf}"
done

addSession "${limitHome}" "${DEAD_PID}" "m-coord-dead"
runTree "${limitHome}" tmux 1 1 m --parent m-coord --suffix c
expectCode "tree: 조율 하위 세션의 살아 있는 하위 세션 2개면 띄움 (죽은 pid 는 세지 않음)" 0

addSession "${limitHome}" $$ "m-coord-c"
runTree "${limitHome}" tmux 1 1 m --parent m-coord --suffix d
expectCode "tree: 살아 있는 하위 세션 3개면 막음" 2
expectOut "tree: 그 거부 이유" "조율 하위 세션 m-coord 의 살아 있는 하위 세션: 이미 3개 (한도 3)"

for leaf in p q r s; do
  addSession "${limitHome}" $$ "m-${leaf}"
done

runTree "${limitHome}" tmux "" "" "" --parent m --suffix t
expectCode "tree: 메인 이름으로 시작하는 살아 있는 세션 7개면 띄움" 0

addSession "${limitHome}" $$ "m-u"
runTree "${limitHome}" tmux "" "" "" --parent m --suffix t
expectCode "tree: 8개면 막음" 2
expectOut "tree: 그 거부 이유" "메인 m 아래 살아 있는 세션: 이미 8개 (한도 8)"

addSession "${limitHome}" $$ "mx-other"
runTree "${limitHome}" tmux "" "" "" --parent mx --suffix t
expectCode "tree: 이름이 <메인>- 로 시작하지 않으면 세지 않음 (mx 는 m 묶음이 아님)" 0

# 세지 못하면 (상태 폴더 자리가 폴더가 아님) 경고하고 통과
brokenHome="${WORK}/broken-home"
mkdir -p "${brokenHome}/.claude"
touch "${brokenHome}/.claude/sessions"
runTree "${brokenHome}" tmux "" "" "" --parent m --suffix t
expectCode "tree: 세지 못해도 띄움" 0
expectOut "tree: 세지 못한 이유를 경고" "경고: 메인 m 아래 살아 있는 세션 수를 세지 못해 한도 (8) 검사를 건너뜁니다 — 세션 상태 폴더가 없음"

# restart-sessions restart.py — 다시 열 인자 · 넘길 환경 변수 · 이름으로 고르기 (Python 시험, 실패 줄은 그대로 보인다)
if env -u TMUX -u TMUX_PANE python3 "${PLUGIN_ROOT}/tests/restart_test.py"; then
  ok "restart: restart_test.py"
else
  fail "restart: restart_test.py" "위 FAIL 줄"
fi

# 끝난 세션 닫기 — close-session.py · restart.py --close --forget (격리한 tmux 서버와 가짜 세션으로 나란히 돈다)
if python3 "${PLUGIN_ROOT}/tests/close_session_test.py"; then
  ok "close: close_session_test.py"
else
  fail "close: close_session_test.py" "위 FAIL 줄"
fi

echo "통과 ${passed} · 실패 ${failed}"

[[ "${failed}" -eq 0 ]]
