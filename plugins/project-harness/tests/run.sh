#!/usr/bin/env bash
#
# project-harness 시험 — SessionStart 점검 신호 훅 (harness-signal.mjs) 의 node 시험을 돌린다.
#
#   bash tests/run.sh

set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SUITE="${PLUGIN_ROOT}/skills/project-harness/scripts/harness-signal.test.mjs"

if ! command -v node >/dev/null 2>&1; then
  echo "FAIL node 없음 — harness-signal.test.mjs 를 돌리지 못했다"
  exit 1
fi

# 리포터를 고정한다 — node 버전마다 파이프에 쓰는 기본 꼴이 다르다
output="$(node --test --test-reporter=spec "${SUITE}" 2>&1)"
status=$?

if (( status != 0 )); then
  echo "FAIL harness-signal.test.mjs — node 시험 실패 (종료 코드 ${status})"
  echo "${output}"
  exit "${status}"
fi

echo "${output}"
echo "ok   harness-signal.test.mjs"
