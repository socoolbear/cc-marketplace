#!/usr/bin/env bash
#
# catchup 시험 — 세션 기록을 읽는 스크립트 (list_sessions.py · extract_transcript.py) 를 지어낸 기록으로 돌린다 (tests/test_transcripts.py).
#
#   bash tests/run.sh

set -uo pipefail

readonly PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v python3 >/dev/null 2>&1; then
  echo "FAIL python3 없음 — test_transcripts.py 를 돌리지 못했다"
  exit 1
fi

if ! python3 -B "${PLUGIN_ROOT}/tests/test_transcripts.py"; then
  echo "FAIL test_transcripts.py — 위 FAIL 줄"
  exit 1
fi

echo "ok   test_transcripts.py"
