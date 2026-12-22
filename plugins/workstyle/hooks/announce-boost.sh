#!/usr/bin/env bash
# boost 알림 훅 — 사용자가 `boost on` 으로 켠 상태를 세션에 알린다 (SessionStart · UserPromptSubmit).
#
#   bash announce-boost.sh   (stdin 은 훅 입력 JSON)
#
# 상태 파일: $CLAUDE_BOOST_FILE > ${XDG_STATE_HOME:-~/.local/state}/claude/boost-until — 첫 줄이 끝나는 epoch 초.
#   없음 · 지난 시각 · 숫자가 아님 → 꺼짐. 켜고 끄는 것은 사용자의 boost 명령이고 이 훅은 읽기만 한다
# 앞서는 상태: DeepSeek 모드 (같은 폴더의 use-deepseek) > Fable 쉼 ($CLAUDE_FABLE_PAUSE_FILE, 기본 fable-paused-until) > boost
#
#   - 세션이 마지막으로 들은 상태 (같은 폴더의 boost-seen/<session_id>) 와 다를 때만 한 줄을 알린다. 기록이 없으면 꺼짐으로 들은 것이다
#   - SessionStart 는 켜져 있으면 늘 알린다 — compact · clear 로 앞 알림이 사라졌을 수 있다
#   - 갈라진 세션 (source 가 fork) 은 새 session_id 로 뜨지만 부모가 들은 알림을 물려받는다. 꺼졌는데 기록이 남은 세션이 있으면 꺼짐을 알린다
#   - 서브에이전트 · 팀원 (agent_id 가 있음) 에게는 알리지 않는다 — 일을 맡기는 쪽이 아니고, 메인이 들을 알림을 대신 써 버린다
# 막지 않는다: 언제나 종료 코드 0, 실패는 조용히 넘어간다. 입력마다 도므로 꺼져 있고 기록도 없으면 입력을 읽지 않고 끝낸다.
set -uo pipefail

readonly DEFAULT_STATE_DIR="${XDG_STATE_HOME:-${HOME:-}/.local/state}/claude"
readonly BOOST_FILE="${CLAUDE_BOOST_FILE:-${DEFAULT_STATE_DIR}/boost-until}"
readonly PAUSE_FILE="${CLAUDE_FABLE_PAUSE_FILE:-${DEFAULT_STATE_DIR}/fable-paused-until}"
readonly BOOST_DIR="$(dirname "${BOOST_FILE}")"
readonly DEEPSEEK_FILE="${BOOST_DIR}/use-deepseek"
readonly SEEN_DIR="${BOOST_DIR}/boost-seen"
readonly SEEN_KEEP_MINUTES=$((7 * 24 * 60))
# 자릿수를 막지 않으면 bash 산술이 넘쳐 엉뚱한 시각이 된다
readonly EPOCH_PATTERN='^[0-9]{1,11}$'
# session_id 는 파일 이름이 되므로 경로로 읽힐 글자를 받지 않는다
readonly INPUT_PATTERN='^(SessionStart|UserPromptSubmit) ([a-z_-]+) ([A-Za-z0-9_-]{1,128})$'

# readUntil <파일> — 첫 줄이 앞으로의 epoch 초면 그 값을, 아니면 0 을 낸다
readUntil() {
  local first=""

  [[ -f "$1" ]] && IFS=$' \t\r' read -r first 2>/dev/null <"$1"

  if [[ "${first}" =~ ${EPOCH_PATTERN} ]] && (( 10#${first} > NOW )); then
    echo "$((10#${first}))"
  else
    echo 0
  fi
}

# readState — off 또는 <on|paused|deepseek>:<boost 가 끝나는 epoch 초>
readState() {
  local until

  until="$(readUntil "${BOOST_FILE}")"

  if (( until == 0 )); then
    echo "off"
  elif [[ -e "${DEEPSEEK_FILE}" ]]; then
    echo "deepseek:${until}"
  elif (( $(readUntil "${PAUSE_FILE}") > 0 )); then
    echo "paused:${until}"
  else
    echo "on:${until}"
  fi
}

# formatTime <epoch 초> — macOS date 는 -r, GNU date 는 -d @
formatTime() {
  date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -d "@$1" '+%Y-%m-%d %H:%M'
}

# hasSeenRecords — 켜짐을 들은 뒤 꺼짐을 듣지 못한 세션이 하나라도 있으면 참
hasSeenRecords() {
  compgen -G "${SEEN_DIR}/*" >/dev/null
}

# saveSeen <상태> — 꺼짐은 기록을 지워 남긴다. 켜져 있으면 같은 상태라도 다시 써서, 살아 있는 세션의 기록이 오래된 것으로 치워지지 않게 한다
saveSeen() {
  if [[ "$1" == "off" ]]; then
    rm -f "${SEEN_FILE}"
  else
    mkdir -p "${SEEN_DIR}" && printf '%s\n' "$1" >"${SEEN_FILE}"
  fi
}

# shouldAnnounce <상태> <마지막으로 들은 상태>
shouldAnnounce() {
  [[ "$1" != "$2" ]] && return 0
  [[ "${EVENT}" == "SessionStart" ]] || return 1
  [[ "$1" != "off" ]] && return 0
  [[ "${SOURCE}" == "fork" ]] && hasSeenRecords
}

# describeState <상태>
describeState() {
  local until head

  if [[ "$1" == "off" ]]; then
    echo '[boost] 꺼짐 — 맡기는 일의 모델은 평소 기준으로 돌아간다.'
    return
  fi

  until="$(formatTime "${1#*:}")"
  head="사용자가 \`boost on\` 으로 켰고 ${until} 까지다 (지나면 꺼진 것)."

  case "$1" in
    on:*)
      echo "[boost] 켜짐 — ${head} 켜진 동안 조사 · 원인 분석 · 설계 · 리뷰, 방법을 스스로 정해야 하는 구현, 시안을 읽고 만드는 화면, 판단이 드는 QA 를 맡길 때는 Agent 호출에 \`model: \"fable\"\` 을 (하위 세션 브리프의 모델은 \`fable\`) 준다. 결제 · 인증 · 데이터 이전 구현은 켜진 동안에도 Opus 다. 나머지는 평소 기준이고 메인 세션 모델은 바꾸지 않는다. boost 는 사용자만 켜고 끈다."
      ;;
    paused:*)
      echo "[boost] 켜졌지만 지금은 Fable 쉼 중 — ${head} 쉼이 끝날 때까지 boost 로 Fable 에 맡길 일은 Opus (\`model: \"opus\"\`) 로 맡긴다. 사용자에게 아직 알리지 않았으면 한 번만 알린다: \"Settings > Usage 에서 리셋권을 쓰고 \`fable on\` 을 치면 다시 Fable\". boost 는 사용자만 켜고 끈다."
      ;;
    deepseek:*)
      echo "[boost] 켜졌지만 지금은 DeepSeek 모드 — ${head} DeepSeek 모드가 앞서므로 맡기는 일의 모델은 DeepSeek 모드 기준을 따르고 boost 는 적용하지 않는다. boost 는 사용자만 켜고 끈다."
      ;;
  esac
}

NOW="$(date +%s)"
readonly NOW
STATE="$(readState)"
readonly STATE

[[ "${STATE}" == "off" ]] && ! hasSeenRecords && exit 0

INPUT="$(jq -r 'select(.agent_id == null and (.session_id | type) == "string") | "\(.hook_event_name) \(.source // "-") \(.session_id)"' 2>/dev/null)"
[[ "${INPUT}" =~ ${INPUT_PATTERN} ]] || exit 0

readonly EVENT="${BASH_REMATCH[1]}"
readonly SOURCE="${BASH_REMATCH[2]}"
readonly SEEN_FILE="${SEEN_DIR}/${BASH_REMATCH[3]}"

seen=""
[[ -f "${SEEN_FILE}" ]] && read -r seen <"${SEEN_FILE}"

# 기록하지 못하면 입력마다 같은 알림이 되풀이된다 — 세션 시작 때만 알린다
if ! saveSeen "${STATE}" 2>/dev/null && [[ "${EVENT}" != "SessionStart" ]]; then
  exit 0
fi

if shouldAnnounce "${STATE}" "${seen:-off}"; then
  jq -n --arg event "${EVENT}" --arg msg "$(describeState "${STATE}")" '{hookSpecificOutput: {hookEventName: $event, additionalContext: $msg}}' 2>/dev/null
fi

if [[ "${EVENT}" == "SessionStart" ]]; then
  find "${SEEN_DIR}" -maxdepth 1 -type f -mmin +"${SEEN_KEEP_MINUTES}" -delete 2>/dev/null
fi

exit 0
