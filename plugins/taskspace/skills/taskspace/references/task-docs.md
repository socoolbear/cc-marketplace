# 태스크 문서 — 나누기와 정리

평소 규칙은 지도 `tasks/CLAUDE.md` (템플릿 [`tasks-claude-template.md`](tasks-claude-template.md)) 와 두 틀 ([`progress-template.md`](progress-template.md) · [`notes-template.md`](notes-template.md)) 의 주석이 전부다. 이 파일은 그 밖의 경우 — 정리 · 옛 태스크 · 주제 문서 — 만 다룬다.

| 파일 (`tasks/<ID>/` 바로 아래 — 전부 추적 · push 된다) | 용도 | 읽는 방식 | 쓰는 방식 |
|---|---|---|---|
| `progress.md` | 지금 판 — 지금 상태 · 결정 · 열린 쟁점 · 문서 목록 | 이어받을 때 통째로 | 고쳐 쓴다. 30KB · 한 줄 500자 안 |
| `notes.md` | 머리말 (스크립트가 읽음) · 이슈 개요 · 시간순 기록 | `grep` · `tail` 로 찾아서 | 끝에 덧붙인다. `### <YYYY-MM-DD HH:MM> — <제목>` + 짧은 불릿 |
| `<주제>.md` | 한 주제의 긴 글 (30줄 넘는) — 설계 · 계획 · 조사 · 초안 | 필요할 때 그 파일만 | 그 주제를 맡은 쪽이 고쳐 쓴다. progress 「문서」 에 한 줄 |
| `progress-<접미사>.md` | 하위 세션의 진행 파일 | 필요할 때 | 그 하위 세션이 쓴다 |
| `.statusline-link` | 원문 주소 한 줄 — status line 이 환경변수 `STATUSLINE_LINK_URL` 이 없을 때 읽는 링크 | status line 스크립트 | `taskspace.sh statusline-link <ID> '<주소>'` (task-intake 가 처음 링크로 쓴다) |
| `.prompts/` · `attachments/` (추적 안 됨) | 스크래치 · 비밀 값 · 고객 데이터 · 받은 원문 · 운영 QA 증거 | — | — |

## 결정 줄

좋은 꼴 — 무엇을 · 왜 · 누가 언제 · 되돌릴 조건 · 근거 위치만:

```
- 정산 조회는 읽기 전용 복제본에서 한다 — 운영 DB 부하 (사용자 12-08) · 복제 지연이 1분을 넘으면 되돌림 → notes 12-08 14:20
```

나쁜 꼴 — 경과와 증거가 붙었다. 해시 · 시험 결과 · 완료 여부는 notes 에 쓰고 이 줄에서 뺀다:

```
- 정산 조회는 복제본에서 (커밋 a1b2c3d, 시험 42건 통과, PR #88 머지됨, dev QA 끝 — 하위 세션 보고: "…")
```

## 정리

- **때**: 세션을 시작해 `progress.md` 를 읽었는데 상한 (30KB · 한 줄 500자) 을 넘었을 때 (`commit` 과 세션 시작 훅도 알린다), 흐름 하나가 끝났을 때 — 병합 · 배포까지 끝나 더 할 일이 없을 때 (그 줄을 지운다)
- **잃지 않기**: 정리 전에 `commit <ID>` 로 커밋하고, 정리 항목에 "이전 판 <해시>" 를 적는다
- **방법**: 옮기기가 아니라 **지우기** 다 — 경과는 처음부터 notes 에 썼다. progress 에만 있고 notes 에 없는 내용을 뺄 때는 notes 끝에 `### <YYYY-MM-DD HH:MM> — 정리: progress 에서 옮김` (이전 판 <해시>) 항목으로 붙인 뒤 지운다
- 한 주제가 길어지면 `<주제>.md` 로 빼고 「문서」 에 한 줄. 계획 문서의 항목에는 상태 한 마디와 notes 의 시각만 적는다 (실행 경과를 계획 문서에 쌓지 않는다)
- 크기는 `taskspace.sh docs <ID>` 로 본다 — 파일마다 바이트 · 줄 수 · 가장 긴 줄, `progress.md` 는 상한 초과 여부와 절별 크기

## 옛 태스크에서 처음 만들기

`progress.md` 가 없는 태스크 (이 구성 전에 만든 것) 는 처음 쓸 일이 생겼을 때 만든다.

1. [`progress-template.md`](progress-template.md) 를 `tasks/<ID>/progress.md` 로 복사하고 `{{ID}}` · `{{DATE}}` 를 채운다
2. 「지금 상태」 를 쓴다 — notes 의 마지막 항목들과 떠 있는 세션에서
3. 옛 notes 의 결정 · 열린 쟁점은 지금도 유효한 것만 한 줄씩 올리고 근거 위치를 notes 로 단다. 옛 notes 를 뜯어 옮기지 않는다 — 그대로 기록으로 둔다
4. 만든 뒤에는 notes 의 옛 「결정된 것」 · 「열린 쟁점」 절을 더 고치지 않는다. notes 끝에 `### <YYYY-MM-DD HH:MM> — progress.md 만듦` 한 항목

## 주제 문서를 고르는 기준

- 따로 뺀다: 여러 세션이 다시 읽는 설계 · 계획 · 조사 결과 · 남에게 보낼 초안, 30줄을 넘는 글
- 빼지 않는다: 한두 번 쓰고 끝나는 메모 (notes 항목), 지금 상태 (progress)
- 이름은 주제를 드러내는 한두 단어 (`design.md` · `migration-plan.md`). 같은 주제는 한 파일을 고쳐 쓴다
