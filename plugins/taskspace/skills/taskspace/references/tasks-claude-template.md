<!-- taskspace:begin -->
# taskspace — 태스크 작업 지도

이 파일은 taskspace 워크스페이스의 `tasks/CLAUDE.md` 다. 아래 경로는 `tasks/` 기준이다. 세션은 보통 태스크 루트 `tasks/<TASK-ID>/` 에서 열린다 (repo 가 하나뿐이면 worktree `tasks/<TASK-ID>/<repo>/` 에서 `--add-dir ..` 로 열기도 한다).

| 무엇 | 어디 |
|---|---|
| 지금 판 — 지금 상태 · 결정 · 열린 쟁점 · 문서 목록 | `<TASK-ID>/progress.md` — 이어받을 때 통째로 읽고, 고쳐 쓴다 (끝에 덧붙이지 않는다) |
| 진행표 — 일마다 상태 · 통과 기준 · 맡은 세션 · 기다리는 이유 (남에게 맡기거나, 다른 일을 막거나, 배포 · 승인이 끼는 일이 있을 때만) | `<TASK-ID>/board.json` — 일 상태의 원본. `board` 명령 (workstyle 플러그인) 으로만 고치고 직접 편집하지 않는다. 태스크 메인 세션만 고친다 |
| 시간순 기록 — 한 일 · 근거 · 시험 결과 · 보고 요지 (보고 전문은 보낸 세션의 진행 파일에 있다) | `<TASK-ID>/notes.md` — 끝에 덧붙이고, `grep` · `tail` 로 찾아 읽는다. 워크스페이스 repo 가 추적, 영구 보존 |
| 태스크 문서 — 한 주제의 긴 글 (30줄 넘는 설계 · 계획 · 조사 · 초안) · 큰 결정의 ADR (`adr-<NNNN>-<슬러그>.md`) · 하위 세션 진행 파일 · 하위 세션 브리프 · 계획 · 끝난 흐름의 결정 (`decisions.md`) | 문서 자리 = progress 「문서」 의 `문서 자리:` 줄 (새 태스크는 `<TASK-ID>/_docs/` — 바로 아래 md 만 추적). 줄이 없으면 태스크 폴더 바로 아래에 주제 문서 · 진행 파일이 이미 있는 태스크는 그 자리 (`문서 자리: 태스크 폴더 바로 아래`), 아니면 `_docs/` 로 정해 줄을 써 넣는다. 태스크마다 한 자리. progress 「문서」 에 태스크 폴더 기준 경로 (`_docs/<주제>.md`) 로 한 줄 |
| status line 링크 | `<TASK-ID>/.statusline-link` — 원문 주소 한 줄. status line 이 환경 변수가 없을 때 읽는다 |
| 스크래치 · 추적하면 안 되는 자료 | `<TASK-ID>/.prompts/` · `<TASK-ID>/attachments/` · `<TASK-ID>/<repo>/.prompts/` — 마지막 것은 `done`/`hold`/`abandon` 때 worktree 와 함께 사라진다 (남길 브리프 · 계획은 문서 자리에) |
| 끝난 태스크 (완료·보류·폐기) | `../archive/<끝난 달 YYYY-MM>/<ID>/` — 태스크 폴더째 옮겨진다 (상태와 자리는 INDEX.md) |
| 태스크 목록·제목 | `../INDEX.md` — 생성 파일, 직접 편집 금지 (제목은 `notes.md` 첫 줄) |

- 태스크 기록 (`progress.md` · `notes.md`) 은 태스크 메인 세션만 쓴다 (하위 세션 · 서브에이전트는 자기 진행 파일과 보고에. 예외: 원문을 태스크로 넘기는 인테이크 (task-intake) 는 새 태스크의 이슈 개요와 기존 태스크의 수신 항목을 `notes.md` 에 쓴다). 상태가 바뀌면 진행표에 있는 일은 진행표를, 없는 일은 progress 「지금 상태」 의 그 줄을 고치고 (같은 상태를 두 곳에 적지 않는다), 한 일 · 근거는 `notes.md` 끝에 `### <YYYY-MM-DD HH:MM> — <제목>` 과 불릿으로 덧붙인다
- 결정은 progress 「결정된 것」 에 한 줄 (무엇을 — 왜 · 누가 언제 · 되돌릴 조건 → 근거 위치), 사용자 원문은 notes 에 한 항목 (결정만 있어도 쓴다). 큰 결정 (여러 선택지를 비교해 앞으로의 설계 · 의존 방향 · 정책을 정하고, 되돌리기 어렵거나 여러 흐름 · 세션이 다시 참고할 것) 은 문서 자리의 ADR 파일 (`adr-<NNNN>-<슬러그>.md`) 로 쓰고 결정 줄에 그 경로를 단다 — 구현 세부 · 쉽게 되돌리는 선택은 한 줄로 둔다 (틀과 규칙은 taskspace 스킬 「태스크 문서」 의 ADR). 경과와 증거 (커밋 해시 · 시험 결과) 는 notes 에만 쓴다. 흐름이 끝난 결정 묶음은 정리 때 지우지 않고 문서 자리의 `decisions.md` 로 옮기고, 「결정된 것」 에는 묶음마다 가리키는 줄 하나를 남긴다 (ADR 로 이미 적은 결정은 `decisions.md` 로 옮기지 않는다)
- 이어받을 때: `progress.md` 를 통째로 읽고, `board.json` 이 있으면 `board show` 로 남은 일을 보고, `grep -n '^### ' notes.md | tail -20` 을 본다. 「지금 상태」 의 기준 시각보다 뒤의 항목이 있으면 notes 가 맞다 — progress 를 고친 뒤 시작한다. 세션을 닫기 전에도 「지금 상태」 를 맞춘다 (그것이 재개 메모다)
- `progress.md` 가 없으면 notes 의 제목 (`grep -n '^#' notes.md`) 과 끝부분을 읽는다. 처음 쓸 때 만들어 (틀은 taskspace 스킬 「태스크 문서」) 지금 상태를 쓰고, 옛 notes 의 결정은 필요한 것만 한 줄씩 올린다 (옛 notes 를 옮겨 적지 않는다). 만든 뒤에는 notes 의 옛 「결정된 것」 · 「열린 쟁점」 절을 더 고치지 않는다
- 태스크 폴더 바로 아래 파일과 `_docs/` 바로 아래 md 는 추적 · push 된다 (그 밖의 하위 폴더와 `_docs/` 의 md 가 아닌 파일은 추적되지 않는다) — 비밀 값 · 고객 데이터 · 받은 원문은 `attachments/` · `.prompts/` 에 두고, 브리프 · 계획에도 쓰지 않는다 (원격에 올라간다)
- `<TASK-ID>/<repo>/` 는 별개 git worktree 다 — 코드의 git 은 그 안에서만. 워크스페이스 repo (태스크 기록·INDEX.md) 의 commit·push 는 묻지 않고 한다: 태스크 상태가 바뀐 직후, 단계를 마치고 보고하기 직전, 세션을 닫기 전에 taskspace 스킬 스크립트의 `commit <ID> -m "<ID> <한 일>"` 로 커밋 · push 한다. 스크립트 없이 할 때도 `tasks/<ID>` · `archive/<달>/<ID>` · `INDEX.md` · 결정 질문 기록 `.decide/log/` · 옮기는 중인 기록 `.handoff/<ID>` (manifest.md 가 있을 때) 중 있는 경로만 지정한다
- 두 repo 를 한 커밋에 섞지 않는다
- 다른 태스크를 새로 열거나 끝난 · 보류한 태스크를 재개할 때는 `task-intake` 스킬로 한다 — 태스크를 찾거나 재개 · 생성해 전용 세션에 넘기고, 넘긴 세션에서는 이어가지 않는다. 다른 태스크에 관한 질문은 읽기만 하는 조사와 답까지 여기서 하고, 코드 수정 · 배포 · 운영 변경이 필요해지면 그때 넘긴다. `task-intake` 없이 부른 `new` · `resume` 은 플러그인 훅이 막는다
- `.local/` 로 향하는 심링크(`.env` 등)는 전 태스크가 공유한다 — 태스크 전용 값은 링크를 지우고 실파일로

cwd 가 태스크 루트(`tasks/<TASK-ID>/`)일 때:

- cwd 는 워크스페이스 repo 안이다 — 경로 없는 `git` 은 워크스페이스 repo 를 친다. 코드 repo 는 `git -C <repo> ...`, `gh` 는 `cd <repo> && gh ...`
- 빌드·테스트·패키지 명령은 `cd <repo> && ...` 로 repo 안에서
- repo 의 CLAUDE.md 는 그 디렉토리 파일을 읽을 때에야 실린다 — 수정 전에 `<TASK-ID>/CLAUDE.md` 표의 규칙 문서를 먼저 읽는다
- repo 의 `.claude/settings.json`(훅)·`.mcp.json` 은 실리지 않는다 — 그런 repo 를 주로 만지게 되면 그 worktree 에서 세션을 열라고 사용자에게 알린다
- 서브에이전트·팀메이트에게는 작업할 repo 경로를 프롬프트에 적는다
<!-- taskspace:end -->
<!-- 위 표식(taskspace:begin ~ taskspace:end) 안쪽은 taskspace upgrade 가 최신 템플릿으로 관리합니다.
     이 줄 아래(표식 밖)는 사용자 영역이라 upgrade 가 건드리지 않습니다 — 자유롭게 내용을 추가하세요. -->
