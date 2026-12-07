#!/bin/sh
# 안전 훅 실행기 확인 — cc-safety-net 이 켜져 있는데 node 를 찾지 못하면 도구 호출을 막는다 (PreToolUse, 모든 도구).
#
#   /bin/sh require-safety-runtime.sh   (stdin 의 훅 입력은 읽지 않는다)
#
# cc-safety-net 의 훅은 PATH 의 node 로 돈다. 세션의 PATH 에 node 가 없으면 그 훅은 127 로 끝나고,
# Claude Code 는 이것을 막지 않는 오류로 보고 검사 없이 도구 호출을 통과시킨다. 이 훅이 그 경우를 막는다.
#   - 사용자 설정 (<설정 폴더>/settings.json) 에 "cc-safety-net@…": true 가 없다 → 아무것도 하지 않는다 (꺼 둔 장비 · 설치 안 한 장비)
#   - node 를 찾는다 → 출력 없이 통과
#   - node 를 못 찾는다 → 이유를 stderr 에 쓰고 종료 코드 2 (도구 호출을 막고 그 글이 Claude 에게 간다)
# PATH 가 비어도 돌도록 sh 내장 명령만 쓴다 (node · jq · bash · grep 에 기대지 않는다).
# 우회 환경 변수는 두지 않는다 — 플러그인을 끄거나 node 가 있는 PATH 로 세션을 다시 연다.
set -u

readonly SETTINGS_FILE="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.json"
readonly SAFETY_KEY='"cc-safety-net@'
readonly PATH_HEAD_COUNT=5

# 한 줄 안에서 "cc-safety-net@…" 키의 값이 true 면 참. 키 뒤의 공백 · 쌍점을 건너뛰고 값을 본다
lineEnablesSafetyNet() {
  rest=$1

  while :; do
    case ${rest} in
      *"${SAFETY_KEY}"*) ;;
      *) return 1 ;;
    esac

    rest=${rest#*"${SAFETY_KEY}"}
    rest=${rest#*'"'}

    while :; do
      case ${rest} in
        [[:space:]]* | :*) rest=${rest#?} ;;
        *) break ;;
      esac
    done

    case ${rest} in
      true*) return 0 ;;
    esac
  done
}

safetyNetEnabled() {
  [ -r "${SETTINGS_FILE}" ] || return 1

  while IFS= read -r line || [ -n "${line}" ]; do
    lineEnablesSafetyNet "${line}" && return 0
  done <"${SETTINGS_FILE}"

  return 1
}

# PATH 의 앞 PATH_HEAD_COUNT 개 항목. 비어 있으면 그렇다고 쓴다
pathHead() {
  if [ -z "${PATH:-}" ]; then
    printf '%s' '(비어 있음)'
    return
  fi

  head=""
  count=0

  set -f
  IFS=:

  for entry in ${PATH}; do
    if [ "${count}" -ge "${PATH_HEAD_COUNT}" ]; then
      head="${head}:…"
      break
    fi

    head="${head:+${head}:}${entry}"
    count=$((count + 1))
  done

  printf '%s' "${head}"
}

safetyNetEnabled || exit 0
command -v node >/dev/null 2>&1 && exit 0

{
  printf '%s\n' "[workstyle] 안전 훅 (cc-safety-net) 이 node 를 찾지 못해 도구 호출을 막았다 — 그대로 두면 파괴적 명령 검사 없이 도구가 돈다."
  printf '%s\n' "이 세션의 PATH 앞부분: $(pathHead)"
  printf '%s\n' "해결: node 가 PATH 에 잡히는 대화형 셸에서 세션을 다시 열거나, node 가 있는 PATH 로 claude 를 띄운다. 이 세션에서는 도구를 쓸 수 없으니 사용자에게 이 내용을 알린다."
} >&2

exit 2
