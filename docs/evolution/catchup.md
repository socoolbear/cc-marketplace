# catchup 진화 기록

최신이 위. 형식은 `plugins/harness-improve/skills/harness-improve/SKILL.md` 의 "결정 기록" 절.

## 2026-12-29 — 슬래시 명령을 태그 순서와 상관없이 줄인다 (1.1.0)

자료: 아래 1.0.0 기록의 보류 항목, 사용자 요청.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `extract_transcript.py` 가 명령 태그로만 된 사용자 글을 순서와 상관없이 `(슬래시 명령 실행: /이름)` 으로 줄인다 | 한 장비의 실제 기록 1,043개에서 명령 114건 중 80건이 `<command-message>` 로 시작해 태그째 남았다. 고친 뒤 0건 | 명령을 감싸는 태그의 종류가 바뀌면 |
| 반영 | 새로 줄이는 꼴은 인자를 다음 줄에 남긴다 | 80건 중 42건에 인자가 있고, 지금까지 태그째로나마 남던 내용이다. 이름만 남기면 사용자의 지시가 요약에서 빠진다 | — |
| 반영 | 다른 글이 섞인 글은 줄이지 않는다 | 사용자가 태그를 글로 적은 것이다. 전에는 `<command-name>` 으로 시작하기만 하면 뒤의 글을 버렸다 | — |
| 보류 | `<command-name>` 으로 시작하는 명령의 인자는 전처럼 남기지 않는다 | 이번 범위는 태그 순서다. 실제 기록의 그 꼴 34건은 모두 인자가 비어 있어 지금 빠지는 내용은 없다 | 그 꼴에 인자가 든 기록이 나오면 |
| 기록 | eval 추가 안 함 | 스크립트 시험 2건으로 지킨다 (고치기 전 실패, 고친 뒤 통과) | — |

## 2026-12-29 — 스크립트 시험을 더한다 (1.0.0, 동작 변경 없음)

자료: 2026-12-28 주간 점검 보고 — 스크립트 둘이 있는데 `tests/run.sh` 도, 두지 않는 이유도 없다는 지적.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 (시험) | `tests/run.sh` · `tests/test_transcripts.py` 19건 — 지어낸 기록으로 `extract_transcript.py` 가 남기고 빼는 것과 `list_sessions.py` 의 순서 · 집계 · 현재 세션 제외 · 종료 코드를 본다 | 스크립트를 잠깐 망가뜨려 시험이 실패하는 것을 확인했다. 지어낸 기록이라 우리 스크립트의 회귀만 잡고, Claude Code 가 기록 형식을 바꾼 것은 잡지 못한다. 지금 형식의 실제 기록 셋은 손으로 돌려 읽히는 것을 보았다 | 기록 형식이 바뀌어 이어받기가 깨지면 그 모양을 시험에 더한다 |
| 보류 → 1.1.0 에서 반영 | `extract_transcript.py` 가 `<command-message>` 로 시작하는 슬래시 명령을 줄이지 못하고 태그째 남긴다 (`<command-name>` 으로 시작할 때만 줄인다) | 시험을 쓰다 찾았다. 태그가 남을 뿐 내용은 빠지지 않아 요약은 된다. 이번에는 동작을 바꾸지 않기로 했다 | 다음에 이 스크립트를 고칠 때, 또는 요약이 태그 때문에 틀리면 |
| 기록 | eval 추가 안 함, 버전 그대로 | 시험만 더했다 | — |

## 2026-11-02 — 공식 "이전 대화 조회" 문구 검토 (1.0.0, 변경 없음)

자료: Claude Code CHANGELOG (https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md — "Added a warning on Pro and Max plans when resuming an inactive conversation … start a new conversation and Claude can look up the previous one if you refer to it"), 공식 문서 https://code.claude.com/docs/en/sessions.md · https://code.claude.com/docs/en/interactive-mode.md#session-recap. 정기 sweep 이 후보로 올림.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 보류 | catchup deprecate | 공식 기능은 Pro·Max·Ultra 의 "Resume this conversation?" 다이얼로그 문구로만 나온다. 기능 이름·조회 방식·세션 선택 기준·요약 여부가 문서에 없고, 세션 도구 목록에도 과거 대화 조회 도구가 없다. sources.md 기준 (요금제 한정·미문서화) 상 보류 | 공식 문서에 독립 기능 (이름·조회 방식) 으로 실리거나, 세션 도구 목록에 과거 대화 조회 도구가 생기면 |
| 기각 | `/resume` 으로 대체 | `/resume` 은 이전 대화 전체를 다시 불러온다. 그 비용이 바로 이 다이얼로그가 경고하는 사용량 소모다. catchup 은 요약만 가져오므로 용도가 다르다 | `/resume` 에 요약만 불러오는 옵션이 생기면 |
| 기각 | transcript 파싱을 `claude -p --resume <id> "요약해줘"` 로 교체 | 공식 문서가 transcript JSONL 을 내부 형식 (버전마다 바뀔 수 있음) 이라고 명시해 파싱 위험은 있다. 하지만 이 경로도 전체 대화를 불러오는 비용이 같다 | 번들 스크립트가 형식 변경으로 파싱에 실패하면 |
| 기록 | eval 추가 안 함 | 플러그인 동작 변경 없음 | — |
