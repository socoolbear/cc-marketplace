# deploy-guard

운영 배포 앞의 확인 장치입니다. 켜 두면 모든 세션에서 훅 두 개가 돕니다 (상시 장치).

| 구성 | 하는 일 |
|---|---|
| 배포 점검 훅 `hooks/enforce-deploy-check.sh` (PreToolUse — Bash · GitHub MCP 머지) | 배포를 일으키는 push · 머지 · workflow 실행을 첫 실행에 점검 목록으로 막고, 다시 실행하면 운영 대상은 확인창을 띄운다 |
| QA 알림 훅 `hooks/remind-deploy-qa.sh` (PostToolUse — Bash) | 배포 명령 직후 "묻지 않고 직접 QA" 를 알린다 |
| 스킬 `deploy-guard:deploy` | 배포 절차 — 운영 배포 판단, 확인을 받는 것과 받지 않는 것, dev · 운영 점검 목록, 직접 QA, 훅 동작 |
| 명령 `/deploy-guard:setup` | 장비마다 한 번 — 정책 파일 자리 잡기 |

## 필요한 것

macOS (`md5`), `jq`, `git`, `gh`.

## 정책 파일 (저장소 밖)

어떤 repo 의 어떤 브랜치가 운영 배포인지는 플러그인에 들어 있지 않습니다. 장비의 비공개 파일에서 읽습니다.

| 파일 | 내용 | 형식 |
|---|---|---|
| `~/.config/claude/deploy-targets` | 훅이 읽는 대상 (`prod` · `dev` · `none` · `no-prod` · `dev-workflow` · `prod-command` 줄) | `skills/deploy/references/deploy-targets.example` |
| `~/.config/claude/deploy-targets.md` | 모델이 읽는 repo 별 분류 표 | `skills/deploy/references/deploy-targets.md.example` |
| `~/.config/claude/deploy-qa-patterns` | QA 알림 훅이 추가로 잡을 명령 (선택) | `skills/deploy/references/deploy-qa-patterns.example` |

대상 파일이 없거나 형식이 어긋난 줄이 있으면 훅은 `main` · `master` · `dev` 를 모두 운영으로 봅니다 — 모르면 운영입니다. 분류 표가 모델에 실리려면 전역 지시 파일에서 불러와야 합니다 (`@~/.config/claude/deploy-targets.md`).

## 판정에 쓰는 환경 변수 · 상태

| 조건 | 동작 |
|---|---|
| `AGENT_BOT=1` (봇 세션) | 운영 대상도 다시 실행하면 통과 — 메신저의 사용자 본인 요청을 확인으로 본다. `prod-command` 는 확인창 |
| `CLAUDE_DEPLOY_APPROVED_SESSION` 에 값이 있음 (봇이 쓰레드에 연결해 띄운 세션) | 위와 같다. repo 를 확정하지 못한 대상은 확인창 |
| 터미널 세션에서 사용자가 `머지 승인 <owner/repo>#<N>` (또는 `머지 승인 <repo>#<N>`) 으로 시작하는 글로 미리 승인함 (대화 기록 `transcript_path`) | 운영 PR 머지만, 머지 명령 하나만 단독으로 실행할 때만 (맨 앞 `cd <경로> &&` 하나는 허용. 따옴표 문자열을 뺀 나머지가 영문 · 숫자 · `_./=:,@+-` · 공백뿐이어야 한다 — `&&` · `;` · 리디렉션 · `\` · `{}` · `#` · `$(` 같은 글자, 셸 래퍼, `-R` 붙여 쓰기, `GIT_DIR=` 가 있으면 확인창) 다시 실행하면 통과 — repo · 번호가 같고, 그 글에 다른 PR 이 없고, 그 글과 그 뒤 사용자 글에 중지 표현이 없을 때. side agent 노트 · Slack 중계 글도 뺀다 — 사용자가 직접 친 글만 보고, 다른 세션 메시지 · 도구 결과 · 붙여 넣은 글 · claude 실행 인자로 넘긴 글 · 기록의 첫 사용자 글 · 이 claude 프로세스가 뜨기 전의 글은 뺀다. 훅의 부모 claude 프로세스를 찾지 못하면 보지 않는다 |
| `CLAUDE_DEPLOY_TARGETS` · `CLAUDE_DEPLOY_QA_PATTERNS` | 정책 파일 경로 재정의 (시험용) |

첫 실행을 기억하는 상태 파일은 `${TMPDIR}/claude-deploy-check/` 에 세션 · 대상별로 생깁니다.

## 한계

- 명령 문자열만 봅니다. 셸 래퍼는 `bash|sh|zsh … -c '…'` 한 겹만 펼쳐 보고, `eval` · 변수에 담은 명령 · `--all` · 브라우저로 하는 배포는 잡지 못합니다 — 그런 것은 분류 표대로 판단합니다
- 미리 승인: 다른 도구가 터미널에 글자를 쳐 넣은 입력 (태그로 감싸지 않은 `tmux send-keys` 등) 과, 다른 사람 글을 승인 꼴 그대로 (머리부터) 붙여 넣은 것은 사용자가 친 글과 구분하지 못합니다. 승인은 커밋에 묶이지 않습니다 — 조건 충족과 검토한 커밋으로 머지하는 것은 에이전트 몫입니다. 대화 기록 파일 자체를 고쳐 쓰는 것도 막지 못합니다 (훅 파일 · 대상 파일을 고치는 것과 같은 급의 우회 — 실수로 남의 글을 승인으로 읽지 않게 하는 장치이지 악의를 막는 장치가 아닙니다)
- 확인창에 답할 사람이 없는 실행 (`-p` 등) 에서는 확인창이 자동 거부됩니다
- 훅이 오류로 끝나면 (필요한 명령이 없는 장비 등) 명령을 막지 못할 수 있습니다

## 시험

```bash
bash tests/run.sh
```

격리한 `HOME` · `TMPDIR` 와 임시 git 저장소, 가짜 `gh` 로 판정을 확인합니다. `--legacy <폴더> [변수 이름]` 은 옮기기 전 스크립트에 같은 기대값을 돌리고, 플러그인 훅과의 차이가 주석 · 안내문 · 승인 위임 변수 한 줄뿐인지 봅니다.
