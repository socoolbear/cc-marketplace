<!-- taskspace:begin -->
# taskspace — 태스크 작업 지도

이 파일은 taskspace 워크스페이스의 `tasks/CLAUDE.md` 다. 아래 경로는 `tasks/` 기준이다. 세션은 보통 태스크 루트 `tasks/<TASK-ID>/` 에서 열린다 (repo 가 하나뿐이면 worktree `tasks/<TASK-ID>/<repo>/` 에서 `--add-dir ..` 로 열기도 한다).

| 무엇 | 어디 |
|---|---|
| 진행·결정·열린 쟁점 | `<TASK-ID>/notes.md` — 워크스페이스 repo 가 추적, 영구 보존 |
| 프롬프트·스크래치 | `<TASK-ID>/<repo>/.prompts/` (worktree 안) — `done`/`hold`/`abandon` 때 worktree 와 함께 사라지므로 남길 것은 notes.md 에 |
| 끝난 태스크 (완료·보류·폐기) | `../archive/<ID>/notes.md` — 상태는 INDEX.md |
| 태스크 목록·제목 | `INDEX.md` — 생성 파일, 직접 편집 금지 (제목은 `notes.md` 첫 줄) |

- `<TASK-ID>/<repo>/` 는 별개 git worktree 다 — 코드의 git 은 그 안에서만. 워크스페이스 repo (notes.md·INDEX.md) 의 commit·push 는 묻지 않고 한다: 태스크 상태가 바뀐 직후, 단계를 마치고 보고하기 직전, 세션을 닫기 전에 taskspace 스킬 스크립트의 `commit <ID> -m "<ID> <한 일>"` 로 커밋 · push 한다. 스크립트 없이 할 때도 `tasks/<ID>` · `archive/<ID>` · `tasks/INDEX.md` · 결정 질문 기록 `.decide/log/` · 옮기는 중인 기록 `.handoff/<ID>` (manifest.md 가 있을 때) 중 있는 경로만 지정한다
- 두 repo 를 한 커밋에 섞지 않는다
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
