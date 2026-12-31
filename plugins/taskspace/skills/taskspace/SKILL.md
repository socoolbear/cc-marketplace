---
name: taskspace
description: bare 저장소 (`.bares/`) 로 여러 repo 를 중앙 등록해 두고, 이슈 단위 TASK-ID 로 `tasks/<TASK-ID>/` 아래에 repo 별 worktree 와 영구 보존 태스크 기록 (progress.md 지금 판 · notes.md 시간순 기록) 을 격리해 관리하는 taskspace 워크스페이스 전용 스킬. "taskspace", "태스크 폴더·worktree 만 만들기 (new)", "bare 저장소 등록", "tasks/ 아래에 worktree", "taskspace 워크스페이스 최초 세팅", "태스크 워크스페이스 정리 (done)", "태스크 보류 (hold)", "태스크 폐기 (abandon)", "일은 맡기지 않고 태스크 폴더만 되살리기 (resume)", "태스크 worktree 에 최신 main 반영 (sync)", "taskspace 목록", "태스크 색인 (index)", "지난 태스크 찾기", "끝난 태스크를 archive/ 로 옮기기", "스킬 업데이트 반영 (upgrade)", "progress.md 정리", "태스크 문서 크기 (docs)", "팀 이동·업무 방식 변경으로 새 워크스페이스 만들기·태스크 이관", "워크스페이스를 새 버전 구조로", "기존 체크아웃의 gitignore 된 로컬 파일을 .local/ 로 가져오기 (migrate)", ".env·키·참조 소스처럼 gitignore 된 필수 파일 공유", "이 태스크 다른 장비로 옮길게", "집에서 이어갈게", "옮겨 온 태스크 이어받아줘", "handoff" 같은 요청에 사용한다. 고객 문의·오류·알림 원문이나 Slack·Notion·Jira 링크를 받은 요청, "task open 해서 진행해줘" 처럼 새 태스크를 열거나 끝난 태스크를 재개해 일을 하는 요청은 이 스킬이 아니라 `task-intake` 다.
---

# taskspace — bare 저장소 + tasks/<TASK-ID>/ 격리 작업 환경

스크립트: `${CLAUDE_PLUGIN_ROOT}/skills/taskspace/scripts/taskspace.sh` (이 SKILL.md 와 같은 디렉토리의 `scripts/taskspace.sh`)
아래 명령의 `taskspace.sh` 자리에는 이 **절대 경로를 그대로 적어** 실행한다. 스크립트 경로를 변수에 담아 실행하지 않는다 (`TS=…; bash $TS …` 꼴은 안전 훅에 막힌다).

## 1. 구조와 전제

`.bares/` 에 여러 repo 를 bare 저장소로 중앙 등록해 두고, 이슈 하나(TASK-ID)마다 `tasks/<TASK-ID>/` 아래에 관련 repo 의 worktree 를 한 벌 모아 둔다. 태스크가 끝나면(완료·보류·폐기) `archive/<끝난 달>/<TASK-ID>/` (달은 `YYYY-MM`) 로 옮겨 진행 중 목록에서 빠진다 — worktree 는 없고 notes.md·CLAUDE.md 등 바로 아래 추적 파일 · 태스크 문서 자리 `_docs/` 의 md 와 하위 폴더 (받아 둔 원문 첨부 `attachments/` 등, ignore) 만 남는다. **워크스페이스 루트 자체가 git repo** 다 (여러 워크스페이스를 묶는 상위 repo 안에 만들면 그 상위 repo 가 대신 추적한다 — 10절) — `.gitignore`·`repos.txt`·`requires.txt` (선택)·`INDEX.md`·`tasks/CLAUDE.md`·태스크 폴더 바로 아래 파일 (`tasks/*/*` · `archive/<달>/*/*` — progress.md · notes.md · CLAUDE.md · .statusline-link · 옛 태스크의 주제 문서)·태스크 문서 자리의 바로 아래 md (`tasks/*/_docs/*.md` · `archive/<달>/*/_docs/*.md` — 주제 문서 · 진행 파일 · 브리프 · decisions.md)·`.decide/log/` (결정 질문 기록) 만 추적하고, `.bares/`·`.local/`·`shared/`·그 밖의 태스크와 archive 의 하위 폴더 (각 worktree, `_docs/` 아래 하위 폴더 · md 가 아닌 파일 포함) 는 ignore 한다.

```
<워크스페이스 루트>/            ← git repo (notes 추적용)
├── .gitignore                   # .bares/ · .local/ · shared/ · tasks/*/*/ · archive/*/*/ 제외, 그 뒤 _docs/ 바로 아래 md 와 archive 의 달 폴더 안 기록만 다시 추적 (9절)
├── INDEX.md                     # 추적 — 태스크 색인. 생성 파일 (index 가 다시 씀, 직접 편집 금지)
├── repos.txt                    # 추적 — 등록한 repo 목록 (다른 머신 복원용)
├── requires.txt                 # 추적 — 선택. 장비에 있어야 하는 플러그인·경로 선언 (9-1절. 묶는 상위 repo 의 꼭대기에 둬도 된다)
├── .decide/log/                 # 추적 — 결정 질문 기록 (workstyle 기록 훅이 세션마다 <날짜>-<세션>.jsonl 로 씀, commit 이 함께 올림)
├── .handoff/<TASK-ID>/          # 추적 — 다른 장비로 옮기는 중일 때만 (manifest.md · pause/ · prompts/). handoff unpack 이 지운다 (8-1절)
├── .bares/<repo>.git/           # ignore — bare 저장소
├── .local/<repo>/<상대경로>      # ignore — 비밀·참조 자료·개인 설정의 원본 (파일·디렉토리·외부 위치로의 심링크)
├── shared/                      # ignore — repo 밖에서도 의미 있는 자료 (배포 로그, QA 자료 등). notes.md 에서 경로로 참조
├── tasks/
│   ├── CLAUDE.md                # 추적 — 작업 지도 (init/new 가 없으면 생성. 상위라 worktree 세션에도 실림)
│   └── <TASK-ID>/                # 진행 중
│       ├── progress.md          # 추적 — 지금 판 (고쳐 씀). 7-1절
│       ├── board.json           # 추적 — 선택. 진행표 (일 상태의 원본). workstyle 의 board 명령으로만 고친다
│       ├── notes.md             # 추적 — 머리말 (스크립트가 읽음) · 시간순 기록 (끝에 덧붙임). 영구 보존 (archive 이동 후에도 남음)
│       ├── _docs/               # 태스크 문서 자리 (새 태스크) — 바로 아래 md 만 추적: <주제>.md · adr-<NNNN>-<슬러그>.md · progress-<접미사>.md · child-brief-<접미사>.md · decisions.md. 7-1절
│       ├── <주제>.md · progress-<접미사>.md  # 추적 — 옛 태스크 (문서 자리가 태스크 폴더 바로 아래) 만
│       ├── CLAUDE.md            # 추적 — 선택. repo 가 둘 이상일 때 규칙 문서 경로 표
│       ├── .statusline-link     # 추적 — 선택. 원문 주소 한 줄 (status line 링크). 7-1절
│       ├── .prompts/            # ignore — 선택. 스크래치 · 추적하면 안 되는 자료
│       ├── attachments/         # ignore — 선택. 원문 (Jira·Slack·Notion) 의 첨부 파일. task-intake 가 받아 둠, archive 로 함께 이동
│       └── <repo>/              # ignore — worktree, 브랜치 feature/<TASK-ID>[-<슬러그>]
│           ├── .prompts/                                      # info/exclude — 스크래치, done/hold/abandon 때 함께 삭제
│           ├── .env → ../../../.local/<repo>/.env             # 상대 심링크 (파일)
│           └── vendor-src → ../../../.local/<repo>/vendor-src  # 상대 심링크 (디렉토리)
└── archive/<YYYY-MM>/<TASK-ID>/  # 끝난 달로 나눈 끝난 태스크 (완료·보류·폐기) — worktree 없음, done/hold/abandon 이 이동
    ├── notes.md                  # 추적 — 상태·일시·사유·보존 브랜치 기록 (progress.md · _docs/ 의 md · 주제 문서도 그대로)
    ├── CLAUDE.md                 # 추적 — 선택 (있었으면 그대로)
    └── attachments/ 등 하위 폴더  # ignore — 선택 (있었으면 그대로. 이미 추적하던 것은 계속 추적)
```

2.34.0 까지의 자리 `archive/<TASK-ID>/` 에 있는 태스크도 모든 명령이 그대로 읽는다. 그 태스크와 옛 색인 `tasks/INDEX.md` 는 `upgrade` 가 새 자리로 옮긴다 (9절).

루트는 `taskspace.sh root` (아무것도 만들지 않는다) 로 판별한다 (`TASKSPACE_ROOT` 환경변수 > cwd 부터 상위로 `.bares/` 또는 `repos.txt` 탐색 — clone 직후엔 `.bares/` 가 없어서 `repos.txt` 가 마커다). **루트를 찾지 못하면 taskspace 워크스페이스가 아직 없다는 뜻이다** — 추측으로 `.bares/` 를 만들지 말고 사용자에게 두 갈래를 제시해 고르게 한다:

- (a) 여기 또는 지정한 위치에 taskspace 를 최초 세팅한다 → 2절 (init)
- (b) `.bares/` 구조 없이 그때그때 worktree 만 필요하면 taskspace 를 쓰지 않고 그 repo 에서 `git worktree add` 로 만든다

## 2. 최초 세팅 (init)

1. 루트 디렉토리를 사용자에게 확인한다 (예: `~/Company-A`). 추측하지 않는다.
2. repo URL 목록을 받는다. 조직명만 주어졌으면 `gh repo list <org> --limit 100 --json name,sshUrl` 로 목록을 보여 주고 고르게 한다 (`gh` 가 없으면 URL 을 직접 받는다).
3. 한 번에 세팅한다.
   ```bash
   taskspace.sh init <dir> <git-url>[=<name>]...
   ```
   디렉토리·`.bares/`·`tasks/` 생성, `git init` (이미 repo 이거나 상위 git repo 안이면 생략), `.gitignore` 추가, 지도 `tasks/CLAUDE.md` 생성(있으면 보존), repo 등록까지 한 번에 끝난다. 여러 번 실행해도 안전하다(멱등).
4. `taskspace.sh repos` 로 등록 결과를 보고한다.
5. **워크스페이스 repo 의 첫 커밋은 사용자가 지시할 때만 한다.** `init` 은 커밋하지 않는다 — `.gitignore`·notes 를 추적하는 repo 라는 사실과 원격 연결은 사용자 몫이라고 안내한다.

## 2-1. 로컬 파일 분류와 등록

최초 세팅 또는 `new` 직후, repo 에 gitignore 된 실행 필수 파일(`.env` 등)이 있는지 사용자에게 묻는다. 기존 체크아웃이 있으면 다음으로 후보를 보여 준다.

```bash
git -C <체크아웃> status --ignored --short
```

**분류는 경로·이름과 사용자 답으로만 한다 — 내용은 어느 위치에서도 열지 않는다.** 세 질문으로 가른다.

1. **재생성 가능한가** (`node_modules`, 빌드 산출물, 태스크 스크래치 — 스크래치는 `tasks/<TASK-ID>/<repo>/.prompts/` 가 자리다) → 올리지 않는다. 기존 체크아웃에 쌓인 **과거 태스크 이력 문서**(`.prompts/` 등)는 `tasks/<TASK-ID>/<repo>/.prompts/` 로 쪼개지 않는다 — 코드·문서가 repo 안 경로로 참조하면 `.local/<repo>/` 에 통째로, 아니면 `shared/<repo>/` 에 두고 notes.md 에서 가리킨다. 자격증명(`ftp.env` 등)만 `.local/<repo>/.secrets/` 로 따로 빼면 `link` 대상이 작아진다.
2. **repo 트리 안에 있어야 하는가** — 빌드·실행·repo 안 스크립트가 그 경로에서 읽거나, IDE·에이전트가 repo 트리 안에서 봐야 하는 자료 (`.env`, `keys/`, 코드가 참조하는 벤더 소스, `config/local.php`) → `.local/<repo>/` 에 두고 `link` 로 연결한다.
3. **repo 밖에서도 의미 있는가** (배포 로그, QA 자료, 참조 문서) → `<root>/shared/` 에 두고 notes.md 에서 경로로 참조한다. `migrate` 대상이 아니다.

흔한 규칙:
- 가져온 뒤 갱신은 `.local/` 쪽에만 한다 — worktree 는 심링크라 따라간다.
- **외부 도구가 갱신하는 자료는 복사하지 말고 `.local/<repo>/<경로>` 에 그 위치로의 심링크만 둔다** — 원본이 한 곳이고, 도구를 다른 곳으로 재지정할 필요가 없다.
- 그 경로에 쓰는 코드·도구가 있으면 `.local/` 에 부적합하다 — 쓰기가 전 태스크에 전파된다.

드문 규칙·태그 대응은 `references/local-files.md` 참조.

2번 부류는 사용자가 `<root>/.local/<repo>/<상대경로>` 에 두고 (기존 체크아웃에서 가져오면 2-2 절) 심링크를 건다:

```bash
taskspace.sh link
```

`link` 는 `.local/<repo>/` 를 파일 단위가 아니라 **디렉토리째 심링크**하고, bare 저장소의 `info/exclude` 에 자동 등록해 repo 의 `.gitignore` 를 건드리지 않는다. 인자 없이 실행하면 worktree 가 있는 태스크 전부에 연결한다 (`link <TASK-ID> [<repo>...]` 로 범위를 좁힐 수도 있다).

## 2-2. migrate — 기존 체크아웃에서 가져오기

이미 로컬 파일이 채워진 기존 체크아웃이 있으면, 하나씩 새로 만드는 대신 거기서 가져온다.

```bash
taskspace.sh migrate <repo> <checkout-path> <rel-path>...
```

taskspace 루트(또는 `TASKSPACE_ROOT`)에서 실행한다. **실행 전에 복사될 경로 목록을 사용자에게 보여 주고 확인받는다.** `<rel-path>` 는 `<checkout-path>` 기준 상대경로다.

각 경로를 `.local/<repo>/<rel-path>` 로 **복사**한다 — 기존 체크아웃은 그대로 남고, 정리(삭제·아카이브)는 사용자 몫이다. 이 스킬은 어떤 경우에도 기존 체크아웃의 파일을 지우지 않는다. 경로별 결과는 태그로 나오며, 뜻과 대응은 `references/local-files.md` 참조.

끝나면 `link` 가 자동으로 다시 실행돼 전 태스크에 연결된다.

## 3. add — 기존 루트에 repo 추가

```bash
taskspace.sh add <git-url>[=<name>]...
```

URL 은 사용자에게 받는다. **워크스페이스 repo 를 새 머신에 clone 한 직후**라면 (`repos` 에 `missing` 이 보이거나 `.bares/` 가 비어 있음) 인자 없이 실행해 `repos.txt` 전체를 복원한다.

```bash
taskspace.sh add
```

## 4. new — 태스크 시작

**먼저 거른다.** 사용자가 일의 원문 (고객 문의·오류·알림·Slack·Notion·Jira 링크) 을 줬거나 태스크를 열어 일을 진행하라고 했으면, `new` 를 실행하지 말고 `task-intake` 스킬을 부른다 — 기존 태스크 찾기, 태스크 생성, 전용 세션에 넘기기까지 그 스킬이 한다. 여기서 바로 `new` 를 실행하는 경우는 셋뿐이다: `task-intake` 절차 안에서 왔을 때, 사용자가 폴더·worktree 만 만들라고 했을 때, 이미 있는 태스크에 repo 를 추가할 때. 끝난 · 보류한 태스크를 `resume` 해서 일을 이어가는 요청도 같다. 질문에 답하려고 시작한 조사가 코드 수정 · 배포로 넘어갈 때도 그 자리에서 `task-intake` 로 넘긴다.

플러그인 훅 (`hooks/require-intake.sh`) 이 이 세션에서 `task-intake` 를 부르지 않은 `new` · `resume` 을 막는다. 사용자가 폴더 · worktree 만 만들라고 (또는 워크스페이스 이관처럼 재개만 하라고) 분명히 말했으면 명령 앞에 `TASKSPACE_DIRECT=1` 을 붙인다.

### 4-1. repo 선택

repo 를 지정받지 않았으면 `taskspace.sh repos` 출력을 보여 주고 고르게 한다. 원인을 찾아야 repo 가 정해지는 조사 태스크는 repo 없이 `new <TASK-ID> --title <제목>` 으로 태스크 문서 (notes.md · progress.md) 만 만들고, repo 가 정해지면 `new <TASK-ID> <repo>` 로 추가한다.

### 4-2. 브랜치 규칙 확인 — 앱 규칙이 루트 규칙을 이긴다

bare 저장소라 파일이 체크아웃돼 있지 않으므로, 후보 경로를 먼저 열거한 뒤 내용을 읽는다.

```bash
git -C <bare> ls-tree -r --name-only origin/<기본브랜치> \
  | grep -E '(^|/)(AGENTS|CLAUDE)\.md$|^\.claude/rules/'
git -C <bare> show origin/<기본브랜치>:<path>
```

모노레포는 앱 디렉토리 규칙이 루트 규칙보다 우선한다. 규칙이 `feat/<설명>` 처럼 TASK-ID 만으로 못 만드는 형식이면 설명을 사용자에게 받는다. 규칙이 있으면 `<repo>=<branch>`, 없으면 기본값 `feature/<TASK-ID>[-<슬러그>]` 를 쓴다.

ID 가 번호형(`001`·`task-001`)이면 브랜치에 슬러그가 필수다 (순수 숫자 ID 는 스크립트가 거부한다). 사용자에게 **영문 kebab-case 슬러그**와 **사람용 제목**(한국어 가능)을 받는다. 앱 규칙 우선 원칙은 그대로 — 앱 규칙으로 `<repo>=<branch>` 를 쓰더라도 슬러그는 notes 기록용으로 받는다.

**worktree 를 만들기 전에 브랜치명을 한 줄로 먼저 보고한다.** 브랜치는 PR·리뷰에 그대로 노출돼서, 만든 뒤 고치면 이미 늦다.

### 4-3. 실행

```bash
taskspace.sh new <TASK-ID|next> [--slug <슬러그>] [--title <제목>] [<repo>[=<branch>]...]
```

ID 를 지정받지 않았으면 `next` 로 자동 배정한다 (`001` 부터, 기존 접두사 계승, 접두사 혼재 시 오류 → ID 를 직접 받는다). 기존 ID 가 이슈 트래커 키 형식 (`PAY-123` 처럼 대문자 접두사 + `-`) 이면 `next` 는 가짜 키를 만들지 않으려고 거부한다 — ID 를 직접 받는다. `task-001` 접두사를 원하면 첫 태스크만 그 ID 로 만들면 이후 `next` 가 따라간다. `--title` 로 제목을 바로 넣는다 — 사후 편집 단계 없음.

성공하면 stdout 마지막 줄에 태스크 디렉토리 절대경로가 출력된다. `notes.md` 를 새로 만들 때 지금 판 `progress.md` 도 만든다 (7-1절). 실행 후 `notes.md` 의 "이슈 개요" 절을 사용자가 준 이슈 내용·링크로 채운다 (없으면 비워 둔다 — 추측하지 않는다).

### 4-4. 세션 위치와 CLAUDE.md

세션은 **태스크 루트** `tasks/<TASK-ID>/` 에서 연다 — 태스크는 대개 여러 repo 에 걸치고, 태스크 CLAUDE.md 의 repo 표가 처음부터 실리며, 특정 repo 에 치우치지 않는다. 대가는 repo 의 `.claude/settings.json`(훅)·`.mcp.json` 이 실리지 않는 것과 경로 없는 `git` 이 워크스페이스 repo 를 친다는 것 — 지도 `tasks/CLAUDE.md` 의 "cwd 가 태스크 루트일 때" 목록이 이를 다룬다. (`.claude/skills/` 는 하위 디렉토리 파일을 다룰 때 자동으로 실린다.)

repo 가 하나뿐이거나, 주로 만질 repo 에 훅·`.mcp.json` 이 있으면 그 worktree `tasks/<TASK-ID>/<repo>/` 에서 `claude --add-dir ..` 로 연다 — `--add-dir ..` 는 `notes.md`·형제 repo 접근 승인 프롬프트를 없앤다.

기록 위치는 지도 `tasks/CLAUDE.md`(템플릿 `references/tasks-claude-template.md`)가 알려 준다 — `init`/`new` 가 없으면 만든다.

태스크 CLAUDE.md(`tasks/<TASK-ID>/CLAUDE.md`)는 **repo 가 둘 이상일 때만** 쓴다. repo 의 CLAUDE.md 는 태스크 루트 세션에서는 그 디렉토리 파일을 읽을 때에야 실리고, worktree 세션에서 형제 repo 의 것은 아예 실리지 않으므로, 4-2 에서 찾은 repo 별 규칙 문서 경로 표를 여기 둔다. 지도와 겹치는 경계는 넣지 않는다 (이중 로드). `@notes.md` 임포트는 하지 않는다 — 모든 세션의 컨텍스트를 갉아먹는다. repo 를 나중에 추가할 때는 `new <TASK-ID> <repo>` 만 치면 된다 (슬러그는 notes.md 에서 계승된다) — 추가 후 표를 갱신한다.

1.3.0 이전 태스크의 CLAUDE.md 는 그대로 둬도 되나, 지도와 겹치는 경계 목록은 지운다.

2.0.0 이전에 만든 `tasks/CLAUDE.md` 는 `init`/`new` 가 이미 있으면 건드리지 않는다 — `upgrade` 를 실행하면 표식(`<!-- taskspace:begin -->`~`<!-- taskspace:end -->`) 형식으로 자동 반영된다 (9절).

### 4-5. 보고

- ID · 제목 · 브랜치
- repo 별 경로 · 브랜치 · 기준 커밋
- 연결된 심링크 목록 (`.local/<repo>/` 가 비어 있으면 2-1·2-2 절 안내)
- 각 worktree 의 `.prompts/` (스크래치, done 때 삭제)
- 다음 세션: `cd tasks/<TASK-ID> && claude` (repo 가 하나면 `cd tasks/<TASK-ID>/<repo> && claude --add-dir ..`)
- 의존성이 설치돼 있지 않다는 사실

## 5. done — 태스크 정리

먼저 플래그 없이 실행한다.

```bash
taskspace.sh done <TASK-ID>
```

종료코드 4 면 아무것도 지우지 않은 것이다. stderr 의 태그로 분기한다 (`[locked]` 만은 차단이 아니라 그 repo 를 건너뛴 것이라 종료코드 0 으로도 나온다).

| 태그 | 뜻 | 대응 |
|---|---|---|
| `[dirty]` | 추적 파일 변경 있음 | 멈추고 사용자에게 확인 (커밋할지 버릴지는 사용자 결정, `--force` 는 명시 지시 때만) |
| `[unpushed]` | HEAD 를 포함하는 원격 브랜치 없음 | worktree 안에서 `gh pr list --head <branch> --state merged --json number,mergedAt` 로 병합 확인 (`gh` 는 cwd 의 remote 로 repo 를 정하므로 `cd <worktree> &&` 로 실행). 병합됐으면 `--merged` 로 재실행, 아니면 멈춘다 |
| `[untracked]` | 미추적·ignored 파일 있음 (`.local/` 심링크는 제외) | 삭제될 목록을 보여 주고 확인받은 뒤 `--discard-untracked` |
| `[locked]` | worktree 가 잠김 | 그 repo 만 건너뛰고 나머지 보고 |
| `[offline]` | `fetch --prune` 실패 | 멈춘다 (stale 원격 상태로 판정하지 않는다) |

`done` 은 기본으로 브랜치도 정리한다. 로컬 브랜치를 지우고, **병합이 확인된 경우** (브랜치 끝 커밋이 기본 브랜치 `origin/<def>` 에 포함돼 있거나 `--merged`) 원격 브랜치 `origin/<branch>` 도 지운다. 다른 feature 브랜치에만 포함된 경우 (stacked branch) 는 병합으로 보지 않는다. push 만 되고 병합이 안 된 브랜치는 로컬·원격 모두 남기고 그 사실을 알린다 — 지우려면 병합 후 `--merged` 와 함께 다시 실행하거나 사용자가 직접 지운다. 원격에 사본이 없는 브랜치는 `--merged` 없이는 로컬도 남긴다. 브랜치를 그대로 두려면 `--keep-branch` 를 붙인다 (`--delete-branch` 는 호환을 위해 받으며 기본값과 같다).

태스크에 worktree 가 하나도 안 남으면 (전부 제거했거나, 애초에 worktree 가 없던 레거시 태스크) notes.md 에 `- 상태: 완료`·`- 완료 일시:` 를 기록한 뒤 `tasks/<ID>` 를 `archive/<완료 일시의 달>/<ID>` 로 옮기고 (`hold`·`abandon` 은 보류·폐기 일시의 달) 태스크 밖을 가리키는 상대 링크를 새 자리에 맞춘 뒤 INDEX.md 를 갱신한다 — 워크스페이스 repo 에 notes.md 이동 + INDEX.md 갱신 diff. `[locked]` 로 건너뛴 repo 가 남으면 옮기지 않고 그 사실을 보고한다. 이동과 INDEX.md 갱신은 바로 커밋·push 한다 (8절 「워크스페이스 repo 커밋」).

1.x 에서 만든, worktree 없이 완료만 된 태스크(`list` 가 `idle` 로 보여 준다)도 `done <ID>` 로 옮길 수 있다 — 이미 있는 `- 완료 일시:` 는 보존되고 `- 상태: 완료` 만 추가된다. 여러 개를 한 번에 옮기려면 9절의 `upgrade` 를 쓴다.

## 5-1. hold / abandon / resume — 보류 · 폐기 · 재개

지금 당장 끝내지 않지만 "이 태스크는 열어 둔 목록에서 빼고 싶다" 는 요청에 쓴다. 며칠 안에 다시 볼 정도면 명령 없이 `tasks/` 에 그대로 둔다 — hold 는 worktree 를 지우는 작업이라 되돌리려면 `resume` 을 다시 타야 한다.

```bash
taskspace.sh hold    <TASK-ID> [--reason <사유>] [--discard-untracked] [--force]
taskspace.sh abandon <TASK-ID> [--reason <사유>] [--discard-untracked] [--delete-branch] [--force]
taskspace.sh resume  <TASK-ID> [<repo>[=<branch>]...]
```

| | done | hold | abandon |
|---|---|---|---|
| worktree | 제거 | 제거 | 제거 |
| notes.md | `- 상태: 완료` | `- 상태: 보류` | `- 상태: 폐기` |
| `archive/` 이동 | 함 | 함 | 함 |
| `- 보존 브랜치:` 기록 | 안 함 | 함 (제거 전) | 함 (제거 전) |
| `[unpushed]` 대응 | `--merged` 로 우회 가능 | push 후 재실행 (`--force` 로만 무시) | push 후 재실행 (`--force` 로만 무시) |
| 브랜치 정리 | 기본으로 로컬 · 병합 확인 시 원격까지 삭제 (`--keep-branch` 로 유지) | **거부** (`--delete-branch` · `--keep-branch`; 브랜치 지우면 재개 불가) | `--delete-branch` — **로컬만**, 원격은 절대 안 지움 |
| `--merged` | 됨 | 거부 | 거부 |

`hold`·`abandon` 이 `[unpushed]` 를 막는 이유는 병합 여부가 아니라 백업이다 — push 하지 않은 채 worktree 를 지우면 그 브랜치는 이 머신의 `.bares/` 안에만 남아서, 다른 머신에서 워크스페이스 repo 를 clone 하면 코드가 통째로 사라진 것처럼 보인다. `[dirty]` 도 마찬가지로 "WIP 커밋 후 push" 를 안내만 한다 — 스킬이 대신 커밋하지 않는다 (사용자가 지시하지 않은 커밋은 하지 않는다는 8절 원칙).

`--reason` 은 **사용자에게 받아서** 넘긴다 (추측해서 채우지 않는다). notes.md 에는 `- 사유:` 로 남는다.

`resume` 은 archive 의 태스크 (어느 달 폴더인지는 스크립트가 찾는다) 를 `tasks/<ID>` 로 되돌리고, 이전 상태·일시·사유를 `- 재개 기록:` 한 줄로 옮긴 뒤 상태 줄들을 지운다. repo 를 지정하면 그걸로, 안 하면 hold/abandon 이 남긴 `- 보존 브랜치:` 로 worktree 를 그 브랜치 그대로 재생성한다 (둘 다 없으면 이동만 하고 `new <ID> <repo>` 를 안내). 끝나면 기본 브랜치가 그동안 전진했을 수 있으니 `sync <ID>` 를 안내한다.

## 6. sync — 작업 중 기본 브랜치 반영

"main 이 전진했어", "최신 main 반영해줘" 류 요청에 쓴다.

```bash
taskspace.sh sync <TASK-ID> [<repo>...] [--rebase]
```

기본은 merge다 — 이미 push 된 브랜치를 rebase 하면 협업자 히스토리가 깨진다. `--rebase` 는 **브랜치가 아직 원격에 없고** (`git -C <worktree> branch -r --contains HEAD` 가 비어 있음) 사용자가 원할 때만 붙인다.

종료코드 5 면 태그로 분기한다.

| 태그 | 대응 |
|---|---|
| `[dirty]` | 커밋할지 stash 할지는 사용자 결정 |
| `[conflict]` | 충돌 파일을 보여 주고 사용자와 해결한 뒤 `git -C <worktree> merge --continue` (또는 `rebase --continue`) |
| `[offline]` | 멈춘다 |

이미 PR 이 병합된 브랜치를 "최신화"하는 요청이면 이 스킬에서는 `sync` 가 아니라 `done` → 다음 태스크 `new` 다 (병합된 브랜치를 기본 브랜치 지점에서 다시 만드는 것과 같다).

`sync` 는 끝에 `link` 를 다시 실행해 연결 상태를 재확인한다.

## 7. list / index / repos

```bash
taskspace.sh list    # tasks/* 목록 (진행 중만): TASK-ID · worktree 있는 repo 수 (0 이면 idle) · 생성일 · TITLE.
            # 끝에 archive 요약 한 줄(보류·폐기·완료 개수) · INDEX.md 재생성
taskspace.sh index   # INDEX.md 재생성만 (new·done/hold/abandon·resume·list 끝에도 자동 실행)
taskspace.sh repos   # .bares/*.git 목록: 이름 · 기본 브랜치 · 열린 worktree 수 (repos.txt 에만 있으면 missing)
```

`list` 는 `tasks/` 만 보여 준다 — 끝난 태스크는 `archive/` 로 옮겨져 있어 목록에 안 나온다. `idle`(worktree 0개)인데 `- 완료 일시:` 가 있으면 1.x 레거시다 — `list`/`new` 끝에 `upgrade` 안내가 뜨면 9절대로 실행해 한 번에 옮긴다(개별로는 `done <ID>` 도 된다).

워크스페이스 루트의 `INDEX.md` 는 **진행 중 / 보류 / 폐기 / 완료** 네 섹션이다. 진행 중은 `tasks/<ID>/notes.md` 로, 나머지 셋은 `archive/<달>/<ID>/notes.md` 로 링크한다. 여러 워크스페이스를 묶은 상위 repo 에서는 워크스페이스마다 하나씩이고 상위 폴더에는 만들지 않는다. 원격에 올리지 않게 숨긴 태스크 (notes.md 가 무시되고 추적되지도 않는 것) 는 ID · 제목이 원격에 오르지 않게 색인에 넣지 않고, `list` 가 「숨김 (색인에 없음)」 으로 보여 준다. 루트에 사용자가 쓴 `INDEX.md` 가 있으면 덮지 않고 알린다 (그 파일의 이름을 바꾼 뒤 `index`). **"지난 태스크 찾기" 요청은 `INDEX.md` 를 먼저 읽고 링크가 가리키는 태스크 폴더의 `progress.md` (있으면) · `notes.md` 로 간다.** 제목을 고쳤으면 `taskspace.sh index` (또는 `list`) 로 재생성한다 — 색인은 손으로 고치지 않는다.

## 7-1. 태스크 문서

태스크 기록은 `progress.md` (지금 판 — 고쳐 쓴다) 와 `notes.md` (시간순 기록 — 끝에 덧붙인다) 로 나눈다. 어디에 무엇을 쓰는지는 지도 `tasks/CLAUDE.md` 와 두 틀 ([`references/progress-template.md`](references/progress-template.md) · [`references/notes-template.md`](references/notes-template.md)) 의 주석이 전부다. 그 밖의 태스크 문서 (주제 문서 · 큰 결정의 ADR (`adr-<NNNN>-<슬러그>.md`) · 하위 세션 진행 파일 · 브리프 · 계획 · 끝난 흐름의 결정 `decisions.md`) 는 **문서 자리** 에 둔다 — progress 「문서」 의 `문서 자리:` 줄이 정하고, 새 태스크는 `_docs/` (바로 아래 md 만 추적), 태스크 폴더 바로 아래에 이미 주제 문서 · 진행 파일이 있는 옛 태스크는 그 자리를 끝까지 쓴다. 문서 자리 · 정리 (끝난 결정 묶음을 `decisions.md` 로 옮기기 포함) · 옛 태스크에서 `progress.md` 처음 만들기 · 주제 문서 고르기 · 큰 결정의 ADR (만드는 때 · 이름 · 상태 · progress 연결) 은 [`references/task-docs.md`](references/task-docs.md).

```bash
taskspace.sh docs <TASK-ID>   # 바로 아래와 _docs/ 의 md 마다 크기 · 줄 수 · 가장 긴 줄 (같은 이름이 두 자리에 다 있거나, `문서 자리:` 줄과 다른 자리에 문서가 있거나, 줄 없이 두 자리를 다 쓰면 알림). progress.md 는 상한 (30KB · 한 줄 500자) 초과 여부와 절별 크기. 읽기 전용
```

- `new` 는 `notes.md` 를 새로 만들 때만 `progress.md` 도 만든다. 그 전에 만든 태스크는 처음 쓸 때 만든다
- 상한을 넘으면 `commit` (이번 커밋에 `progress.md` 가 들 때) 과 세션 시작 훅 (태스크 안에서 연 메인 세션. `progress.md` 가 없고 `notes.md` 가 40KB 를 넘을 때도) 이 한 줄 알린다. 막지는 않는다 — 하던 일을 먼저 하고 task-docs.md 「정리」 대로 지운다
- `new` 는 `_docs/` 를 미리 만들지 않는다 (빈 폴더는 추적되지 않는다). `commit` 은 `_docs/` 의 md 가 워크스페이스 `.gitignore` 에 막혀 있으면 알리고, 이번에 오를 `_docs/` 의 md 에 비밀 값 꼴 (키 · 토큰 · 개인키 · 접속 문자열 · `password=` 등 — handoff 의 내장 검사와 같은 꼴) 이 있으면 그 파일만 빼고 커밋한 뒤 경로를 알린다 (값은 출력하지 않는다)
- 스크립트는 문서 내용을 나누거나 옮기지 않는다. 머리말 (`- 상태:` 등) 은 notes.md 에 남아 INDEX · `done` · `resume` 이 그대로 읽는다

**status line 링크:** 태스크의 원문 주소 (이슈 · 쓰레드) 는 `tasks/<ID>/.statusline-link` 에 한 줄로 둔다. status line 스크립트는 환경변수 `STATUSLINE_LINK_URL` 이 있으면 그것을, 없으면 세션 폴더에서 위로 올라가며 이 파일을 찾아 Cmd+클릭 링크로 띄운다 — 손으로 다시 연 세션 · 그 세션이 띄운 하위 세션에도 링크가 남는다. task-intake 가 원문 링크로 태스크를 열 때 써 둔다.

```bash
taskspace.sh statusline-link <TASK-ID>          # 링크 한 줄 출력 (없거나 꼴이 아니면 출력 없음, 종료코드 0)
taskspace.sh statusline-link <TASK-ID> '<주소>'  # 쓴다 (덮어씀). 공백 · 제어 문자 없는 http(s) 주소만. 진행 중인 태스크만
```

## 8. 경계

- `.bares/` 와 worktree 밖에서 코드 repo 의 git 조작을 하지 않는다 — 항상 `git -C <repo>`.
- 워크스페이스 repo(루트)의 commit·push 는 묻지 않고 한다 — 아래 「워크스페이스 repo 커밋」. 첫 커밋과 원격 연결만 사용자 몫이다 (2절).
- 이 스킬은 코드 작업의 커밋·PR 을 만들지 않는다 (명령 자체의 git 동작은 각 절).
- TASK-ID 는 `^[A-Za-z0-9][A-Za-z0-9._-]*$` 이면서 `git check-ref-format --branch "feature/<ID>"` 를 통과해야 한다 (`new`/`done` 이 스크립트에서 검증한다). 연-월 꼴 (`2026-12`) 은 archive 의 달 폴더와 구분할 수 없어 거부된다. `.`·`..`·`-x` 로 시작하는 값은 거부된다. `next` 는 예약어라 TASK-ID 로 못 쓴다.
- 저장소 이름 `_docs` 는 태스크 문서 자리라 `add` · `new` 가 거부한다 — 그런 저장소는 `<url>=<다른 이름>` 으로 등록한다.
- 슬러그는 `^[a-z0-9][a-z0-9-]*$` 만 허용한다. 한 태스크 안에서 슬러그를 바꾸지 않는다 (계승된 값과 다른 `--slug` 는 오류).
- 루트의 `INDEX.md` 는 생성 파일이다 — 직접 편집하지 않는다. 제목을 고치려면 `notes.md` 첫 줄을 고친 뒤 `taskspace.sh index` 로 재생성한다.
- 로컬 파일 후보의 내용은 어느 위치에서도 읽거나 출력하지 않는다 — 경로만 다룬다.
- `.local/`·`shared/` 어디에 무엇을 올릴지는 사용자가 정한다. 추측으로 분류하지 않는다.
- `migrate` 는 복사될 경로 목록을 보여 주고 확인받은 뒤, 지시할 때만 실행한다.
- `migrate` 를 포함해 어떤 명령도 기존 체크아웃의 파일을 지우지 않는다.
- `tasks/<ID>` ↔ `archive/<달>/<ID>` 이동은 plain `mv` 다 (`git mv` 로 스테이징하지 않는다) — 스테이징은 「워크스페이스 repo 커밋」 에서 경로를 지정해 한다.
- archive 에 있는 TASK-ID (달 폴더든 옛 자리든) 로 `new`/`hold`/`abandon`/`done` 을 실행하면 거부된다 — 재개는 `resume`. 같은 ID 가 archive 의 두 자리에 있으면 고르지 않고 멈춘다 — 하나만 남긴다.
- 옮긴 자리에서 기록이 추적되지 않거나, 숨긴 태스크를 숨기지 못하거나, 가려 둔 파일 (`tasks/*/raw.csv` 같은 줄) 이 새 자리에서 추적되게 되면 worktree 를 지우기 전에 멈추고 `.gitignore` 에 넣을 줄을 알린다. `resume` · `upgrade` 도 같다.
- `hold`·`abandon` 의 `--reason` 은 사용자에게 받은 그대로 넘긴다 — 추측해서 채우지 않는다.
- `[dirty]`(hold·abandon) 는 WIP 커밋·push 를 안내만 한다 — 대신 커밋하지 않는다.

### 워크스페이스 repo 커밋

워크스페이스 repo 는 태스크 기록·INDEX.md 같은 기록만 담는다. 배포가 걸려 있지 않고 되돌리기 쉬워서 사용자에게 묻지 않는다 — "커밋할까요?" 로 멈추거나 보고에 "미커밋" 으로 남기지 않는다.

- **언제**: 태스크 상태가 바뀐 직후 (`new`·`done`·`hold`·`abandon`·`resume`·`upgrade` 로 notes.md 이동이나 INDEX.md 갱신이 생겼을 때), 작업 단계를 마치고 보고하기 직전 (태스크 기록에 쓴 것이 있을 때), 세션을 닫기 전
- **어떻게**: `taskspace.sh commit <ID> -m "<ID> <한 일>"` — 이 태스크의 기록 (`tasks/<ID>` · archive 의 `<ID>` · `INDEX.md` · manifest.md 가 있는 `.handoff/<ID>`), 결정 질문 기록 `.decide/log/`, taskspace 가 줄을 더하기만 한 `.gitignore` 중 바뀐 경로만 지정해 커밋하고, 원격이 있으면 push 한다. 원격이 앞서 거절되면 가져와 합친 뒤 다시 push 한다 — stash 를 쓰지 않아 다른 세션의 미커밋 notes.md 를 건드리지 않고, 색인 충돌과 `.gitignore` 에 양쪽이 줄을 더하기만 한 충돌은 스스로 풀고 (색인은 합친 뒤 다시 생성한다), 한쪽이 옮긴 태스크를 다른 쪽이 옛 자리에서 고친 것은 같은 태스크 ID 의 새 자리에 합친다 (겹쳐 고쳤으면 멈춘다). 그 밖의 충돌은 되돌리고 멈춘다 (커밋은 로컬에 남음). 합치면 기록을 잃거나 태스크가 두 곳에 생기는 경우는 시작하기 전에 멈추고 할 일을 알린다 — `[conflict]` 원격이 더한 자리에 내용이 다른 미커밋 파일이 있음 (그 파일을 워크스페이스 밖으로 옮겨 두고 다시 실행한 뒤 견줘 더한다), `[uncommitted]` 옮기고 커밋하지 않은 태스크를 다른 장비가 고침 (알린 `commit <ID>` 를 먼저 한다), `[conflict]` 이 장비의 커밋과 원격이 같은 태스크를 서로 다른 자리로 옮김 (예: 원격은 달 폴더로, 이 장비는 `resume`. 알린 순서대로 이 장비의 폴더를 옮겨 두고 옛 자리를 되살려 커밋하면 원격의 자리 하나로 끝난다). 원격과 내용이 같은 미추적 파일 때문에 git 이 거절하면 지울 파일 이름을 알린다. 원격이 없으면 커밋만 한다. 손으로 할 때도 같은 경로만 지정한다 — 경로 없는 `git add -A`·`git commit -a`, `pull --autostash` 는 쓰지 않는다 (다른 세션이 쓰고 있는 notes.md 가 섞이거나 충돌 표식이 박힌다). 없는 경로를 `git add` 에 넘기면 전체가 실패하니 있는 것만 넘긴다
- **결정 질문 기록**: `.decide/log/<날짜>-<세션>.jsonl` 은 workstyle 플러그인의 기록 훅이 세션마다 따로 쓰는 파일이다 (훅은 git 을 쓰지 않는다). 세션마다 파일이 달라 충돌이 없고, 어느 태스크의 커밋에 실려도 된다 — 회사 일 기록이 그 회사 워크스페이스 repo 밖으로 나가지 않게 여기서 함께 올린다
- **메시지**: `<TASK-ID> <한 일>` 한 줄. 워크스페이스에 커밋 관례가 있으면 그쪽을 따른다
- 워크스페이스의 `CLAUDE.md` 가 다르게 정했으면 그쪽을 따른다

## 8-1. 다른 장비로 옮겨 이어가기 (handoff)

"이 태스크 다른 장비로 옮길게", "집에서 이어갈게" (떠나는 장비) · "`<ID>` 옮겨 온 태스크 이어받아줘" (도착 장비) 에 쓴다. 같은 장비에서 세션만 닫았다 다시 여는 것은 restart-sessions 스킬이다.

```bash
taskspace.sh handoff pack   <TASK-ID> --main <메인 세션 이름> [--skip <디렉토리>]... [--exclude <디렉토리>:<경로>]... [--include-large] [--allow-secrets] [--dry-run]
taskspace.sh handoff unpack <TASK-ID> [--dry-run]
```

- 떠나는 장비는 태스크의 메인 세션이 묶음의 세션을 멈추고 기록을 `.handoff/<ID>/pause/` 에 모은 뒤 `pack` 한다. 도착 장비는 아무 세션이 `unpack` 하고 메인 세션을 새 대화로 띄운다 — 절차 · 첫 지시 · 출력 키 · manifest 형식은 [references/handoff.md](references/handoff.md)
- 도착 장비에서 메인 세션을 띄울 때 모델 · 권한 플래그는 `${CLAUDE_PLUGIN_ROOT}/skills/task-intake/scripts/session-model.sh` · `${CLAUDE_PLUGIN_ROOT}/skills/task-intake/scripts/session-permission.sh` 로 정한다 (권한은 지금 이 세션을 따른다)
- 대화 기록은 옮기지 않는다. **기록에 적힌 사전 승인은 도착 장비에서 승인이 아니다** — 이어받은 메인이 다시 묻는다
- 종료코드 6 은 멈춤이다 — 출력의 사유를 풀고 그대로 다시 실행한다 (끝난 것은 넘어간다)
- `.handoff/<ID>` 가 남은 태스크를 `done`·`hold`·`abandon` 하면 알린다 (pack 만 하고 받지 않음)

## 9. upgrade — 플러그인 업데이트 후 반영

사용자가 "업데이트 반영해줘" 라고 말하거나, 다른 명령(`list`/`new`) 끝에 `ℹ️  워크스페이스가 현재 스킬 버전보다 오래됐습니다 — 'upgrade' 로 반영` 이 출력되면 실행한다. 이 두 경우는 사용자가 taskspace 작업을 하던 중이므로 **실행 전 확인은 필요 없다** — 이동은 `mv` 이고 바꾼 것만 커밋해 되돌리기 쉽다. `upgrade` 자체는 자동 실행하지 않는다 — 사용자가 요청하거나 다른 명령·세션 시작 안내가 알렸을 때만 돌린다.

**세션 시작 안내:** 플러그인의 세션 시작 훅이 `taskspace.sh check` (읽기 전용) 를 돌려, 워크스페이스 안에서 연 세션이고 `upgrade` 로 없앨 수 있는 것이 남아 있으면 사유를 한 줄로 알린다 ("taskspace 워크스페이스 … 에 플러그인 업데이트 반영이 남아 있습니다"). 이 안내는 사용자가 taskspace 와 무관한 일로 연 세션에도 오므로, 바로 실행하지 않고 사용자에게 한 줄로 알린 뒤 수락하면 `upgrade` 를 실행한다. 사용자가 지금 하던 요청이 먼저다. 워크스페이스를 묶은 저장소의 꼭대기에서 연 세션에는 `upgrade` 가 남은 그룹 이름을 한 줄로 알리고, 그룹 안에서 연 세션에는 그 그룹 것만 알린다.

같은 훅이 기록 (notes.md) 이 두 곳에 있는 태스크도 자리와 함께 알린다 — `upgrade` 가 고를 수 없으므로 사용자에게 알리고, 견줘 보고 하나만 남긴다. 태스크 안에서 연 메인 세션에는 지금 판이 상한을 넘었거나 없을 때 한 줄 알린다 (7-1절). 같은 훅이 요구 선언 (9-1절) 도 본다 — 필수 항목이 이 장비에 없으면 "taskspace 워크스페이스 … 가 요구하는 것 중 이 장비에 없는 것이 있습니다" 와 항목별 명령을 한 줄로 알린다. upgrade 안내와 따로 나오고 서로 막지 않는다.

**자동으로 채워지는 것:** `.gitignore` 의 archive 하위 폴더 제외 규칙 (`archive/*/*/` — `tasks/*/*/` 로 무시되던 하위 폴더가 `done` 으로 archive 에 간 뒤 커밋되지 않게) 한 줄은 명령을 실행할 때 바로 채우고 `🙈 .gitignore: archive 하위 폴더 제외 규칙 추가` 를 출력한다 (경로만 묻는 `root` 와 읽기 전용 `check` 는 제외, 다른 줄은 건드리지 않는다). 이미 추적 중인 archive 하위 폴더 파일은 그대로 추적되고 (`upgrade` 가 그 수를 알린다), `commit` 은 옮기기 전에 추적하던 하위 폴더 파일을 옮긴 쪽에서도 이어 추적한다. 그 폴더가 이미 ignore 되고 있거나 (상위 repo 의 규칙 포함) `!archive/…` 로 일부러 푼 규칙이 있거나 `.gitignore` 가 taskspace 가 만든 것이 아니면 (`tasks/*/*/` 줄 없음 — `/tasks/*/*/` 처럼 고쳐 쓴 경우 포함) 건드리지 않는다. 그런 워크스페이스는 `archive/*/*/` 를 직접 넣는다.

같은 방식으로 태스크 문서 자리 추적 규칙 여섯 줄 (`!tasks/*/_docs/` · `tasks/*/_docs/*` · `!tasks/*/_docs/*.md` 와 `archive/` 쪽 같은 세 줄 — `_docs/` 바로 아래 md 만 추적) 을 한꺼번에 채우고 `🙈 .gitignore: 태스크 문서 자리 (_docs/ 바로 아래 md) 추적 규칙 추가` 를 출력한다. `.gitignore` 가 taskspace 가 만든 것이고 (`tasks/*/*/` 줄), `_docs` 를 언급한 줄이 하나도 없고, `tasks/<ID>/_docs/*.md` 가 실제로 무시될 때만 넣는다 — 사용자가 고친 줄을 하나씩 되살리지 않는다. 사용자가 숨긴 태스크 (`tasks/<ID>/` 줄) 는 부모 폴더가 무시돼 그대로 숨겨진다. 태스크를 숨길 때는 폴더 꼴 (`tasks/<ID>/` · `archive/<ID>/`) 로 쓴다 — `tasks/<ID>/*` 꼴이 문서 자리 줄보다 앞에 있으면 `_docs/` 의 md 가 다시 추적된다 (자동 채우기는 줄을 끝에 붙이므로 이미 있는 그런 줄은 폴더 꼴로 고친다). `_docs` 줄은 `!archive/…` 로 일부러 푼 규칙으로 세지 않고, archive 줄은 `_docs` 줄보다 앞에 넣는다.

archive 의 달 폴더 추적 규칙 다섯 줄 (`!archive/<달>/*/` · `archive/<달>/*/*/` · `!archive/<달>/*/_docs/` · `archive/<달>/*/_docs/*` · `!archive/<달>/*/_docs/*.md`, `<달>` 은 `[0-9][0-9][0-9][0-9]-[0-9][0-9]`) 은 태스크를 옮기는 명령 (`done`·`hold`·`abandon`·`resume`·`upgrade`) 이 옮기기 직전에 채우고 `🙈 .gitignore: archive 의 달 폴더 추적 규칙 추가` 를 출력한다. 달 폴더 안의 판정이 옛 자리 `archive/<ID>/` 와 다를 때만 넣는다. 숨긴 태스크를 옮기면 옮긴 자리도 숨기는 줄 (`archive/*/<ID>/` · 재개면 `tasks/<ID>/`) 을 파일 끝에 더한다. 숨김 줄만 넣고 추적을 끊지 않은 태스크는 계속 원격에 올라가며, 옮길 때 그렇게 알린다 (끊으려면 `git rm -r --cached` 를 커밋한다 — 받는 다른 장비에서는 그 파일이 지워진다).

이 줄들 (🙈) 은 다음 `commit <ID>` 나 `upgrade` 가 함께 올린다. `.gitignore` 에 다른 미커밋 변경이 섞여 있으면 올리지 않고 알린다 — 확인한 뒤 경로를 지정해 손으로 커밋한다 (`git commit -m … -- .gitignore`). 다른 장비가 같은 줄을 먼저 push 했어도 원격 합치기는 멈추지 않는다 — 작업 폴더의 `.gitignore` · `tasks/CLAUDE.md` 가 원격과 내용이 같거나 `.gitignore` 에 더한 줄이 모두 원격에 있으면 되돌린 뒤 합친다. 태스크를 옮기거나 `tasks/CLAUDE.md` 를 바꾸는 반영은 `upgrade` 로만 한다.

```bash
taskspace.sh upgrade
```

한 저장소에 워크스페이스 (그룹) 가 여럿이면 **한 번만 실행한다** — 저장소 꼭대기 · 그룹 폴더 · 그 안의 태스크 어디서 불러도 꼭대기와 바로 아래 폴더의 워크스페이스를 모두 차례로 처리하고, 커밋은 그룹마다 하나씩 한다. 한 그룹이 멈춰도 나머지는 계속하고 끝에 그룹마다 한 줄로 요약하며, 멈췄거나 옮기지 못한 태스크가 있는 그룹이 하나라도 있으면 종료코드 1 이다. 원격을 확인 · 합치지 못한 것은 저장소 전체의 일이라 거기서 멈추고 남은 그룹은 「같은 이유」 로만 적는다. 한 그룹만 하려면 `TASKSPACE_ROOT=<그룹 폴더> taskspace.sh upgrade`.

멱등이다 — 여러 번 실행해도 결과가 같고, 중간에 멈춰도 다시 실행하면 이어진다. 하는 일:

1. 원격을 먼저 받아 합친다. 확인하지 못하거나 (오프라인), 자동으로 합치지 못하거나, 합치면 이 장비의 미커밋 기록을 잃거나 (8절의 `[conflict]` · `[uncommitted]`), 끝나지 않은 merge · rebase 가 있으면 아무것도 바꾸지 않고 까닭을 알리며 멈춘다 (종료코드 1). 원격이 없으면 그대로 진행한다. 다른 장비에서도 pull 없이 `upgrade` 만 실행하면 된다.
2. worktree 없이 `- 완료 일시:` 만 있는 레거시 태스크를 `done` 과 같은 경로로 archive 로 옮긴다(1.x 워크스페이스 이전 수단). `완료 일시` 없는 idle 태스크는 건드리지 않고 목록만 보고한다 — `done`/`hold`/`abandon` 중 사용자가 고른다. 현재 cwd 가 이전 대상 태스크 안이면 그 태스크만 건너뛰고 알린다. 폴더 이름이 TASK-ID 형식이 아니거나 archive 에 이미 있어 옮길 수 없는 태스크도 건너뛰고 "수동 처리 필요" 로 보고한다.
3. 옛 자리 `archive/<ID>/` 의 끝난 태스크를 `archive/<끝난 달>/<ID>/` 로 옮긴다. 상태에 맞는 종료 일시가 없거나, 같은 ID 가 두 자리에 있거나, 옛 자리에서만 무시되던 파일이 드러나는 태스크는 옮기지 않고 알린다.
4. 다른 장비에서 이미 옮긴 태스크의 남은 파일 (이 장비의 `tasks/<ID>/` · `archive/<ID>/` 에 notes.md 없이 남은 `attachments/` 등) 을 태스크의 지금 자리로 모은다. 내용이 똑같은 파일만 지우고, 같은 이름의 다른 내용은 둘 다 두고 알린다. 첨부 안의 git 저장소는 통째로 옮긴다. 태스크 폴더 바로 아래에 worktree · 저장소가 남은 것은 건드리지 않고 알린다.
5. 달 폴더 태스크의 md (태스크 바로 아래 · `_docs/` 바로 아래) 에서 끊긴 상대 링크를 새 자리에 맞춘다. 옮기지 않은 문서 (진행 중 태스크 · 루트 문서 · `docs/` 처럼 추적하는 다른 폴더의 md) 의 끊긴 링크는 고치지 않고 알린다.
6. `tasks/CLAUDE.md` 를 표식(`<!-- taskspace:begin -->`~`<!-- taskspace:end -->`) 형식으로 최신화한다 — 온전한 표식 한 쌍 (시작·끝이 각각 한 번씩, 그 줄에 표식만) 이 있으면 안쪽만 최신 템플릿으로 바꾸고 표식 밖(사용자가 추가한 내용)은 그대로 둔다. 표식이 없고 파일이 표식 도입 전 템플릿과 정확히 같으면 통째로 새 형식으로 바꾸고, 사용자가 고친 파일이면 건드리지 않고 표식을 넣는 방법만 안내한다. 표식 문자열은 있는데 온전한 한 쌍이 아니면 (표식 줄에 공백·다른 글자가 섞임, 짝이 안 맞음) 건드리지 않고 그 사실을 알린다.
7. 루트의 `INDEX.md` 를 다시 쓰고, 옛 `tasks/INDEX.md` 는 taskspace 가 만든 것일 때만 지운다.
8. 바꾼 것만 경로를 지정해 커밋 하나로 올리고 push 한다. 다른 태스크의 미커밋 변경은 섞지 않는다.

실행 후 무엇을 옮겼는지, 옮긴 태스크의 미커밋 편집이 함께 올라갔다고 알린 태스크 이름, `tasks/CLAUDE.md` 를 어떻게 처리했는지, 수동으로 처리해야 할 항목(종료 일시 없는 태스크, 사용자 수정 CLAUDE.md, 옮기지 않은 문서의 끊긴 링크 등)을 보고한다. 커밋은 `upgrade` 가 했으므로 따로 하지 않는다 — `commit <ID>` 하라고 알린 태스크와, 다른 변경이 섞여 올리지 않았다고 알린 `.gitignore` · `tasks/CLAUDE.md` 만 확인한 뒤 올린다. 여러 그룹을 처리했으면 끝의 그룹별 요약에서 ⛔ · ⚠️ 가 붙은 그룹을 따로 보고한다.

## 9-1. 요구 선언 (requires.txt)

워크스페이스가 "여기서 일하는 장비에 있어야 하는 플러그인·경로" 를 `requires.txt` 로 선언하면, 세션 시작 훅이 필수 항목 중 이 장비에 없는 것을 알린다 — `repos.txt` 가 repo 를 복원하듯 장비의 장치를 복원하는 수단이다. 선언 파일이 없는 워크스페이스에서는 아무 일도 하지 않는다. 형식 · 위치 · 필수와 optional 을 가르는 기준 · 장비에서 끄는 법은 [`references/requires.md`](references/requires.md).

```bash
taskspace.sh requires   # 선언 전체 (optional 포함) 와 이 장비의 상태를 표로. 읽기 전용
```

- **세션 시작 안내를 받으면**: 사용자가 하던 요청을 먼저 하고, 빠진 것을 한 줄로 알린다. 수락하면 안내에 실린 명령 (`claude plugin install …` · `claude plugin marketplace update … && claude plugin update …` · 선언 파일의 안내문) 을 실행하고, 플러그인은 새 세션부터 적용된다고 알린다. 사용자가 없는 세션 (무인 실행) 에서는 실행하지 않는다
- **스크립트는 아무것도 설치·수정하지 않는다.** `check` 와 `requires` 는 읽기만 한다
- **"새 장비 세팅 확인", "뭐가 빠졌는지 봐줘"** 에는 `requires` 를 돌려 `ok` 가 아닌 줄을 보고한다. `optional` 줄은 이 장비에서 쓸 것인지 사용자에게 달렸다 — 설치를 권하지 않고 상태만 알린다
- **선언 파일을 고칠 때**: 필수 줄은 모든 장비에 필요하고 이미 배포된 것만 넣는다 (아직 없는 플러그인을 필수로 적으면 모든 세션에 안내가 뜬다). 고친 뒤 `requires` 로 `알 수 없는 줄` 이 없는지 확인하고 워크스페이스 repo 에 커밋·push 한다 (8절)

## 10. 팀·업무 방식이 바뀔 때 — 새 워크스페이스 권고

사용자가 팀 이동·조직 변경·업무 방식 변경을 말하면, 기존 워크스페이스에 섞지 말고 **새 워크스페이스를 만들라고 권한다**. 지도 `tasks/CLAUDE.md`·ID 체계·`next` 번호가 워크스페이스 단위라, 섞으면 목록과 번호가 꼬인다. 이 스킬에 팀 구분 기능은 없다 — 워크스페이스 하나가 업무 방식 하나다. 이관은 기존 명령으로 한다.

1. 기존 워크스페이스: 이어갈 태스크를 `hold <ID> --reason <사유>` 로 보류한다 (push 가 강제되고 `- 보존 브랜치:` 가 기록된다). 나머지 진행 중 태스크는 `done`/`abandon` 으로 정리한다.
2. 새 워크스페이스: `init <새 루트> <url>...` — 겹치는 repo 는 기존 `repos.txt` 에서 고른다.
3. 필요한 로컬 파일을 복사한다 (내용은 열지 않는다).
   ```bash
   mkdir -p <새 루트>/.local && cp -pR <기존 루트>/.local/<repo> <새 루트>/.local/
   ```
4. 이어갈 태스크를 옮겨 재개한다. `init` 은 `archive/` 를 만들지 않으므로 **`mkdir -p` 를 먼저 한다** — 없으면 `cp -R` 이 `<ID>` 를 달 폴더 이름으로 복사한다. `<달>` 은 기존 워크스페이스의 `INDEX.md` 링크에서 본다.
   ```bash
   mkdir -p <새 루트>/archive/<달> && cp -R <기존 루트>/archive/<달>/<ID> <새 루트>/archive/<달>/
   cd <새 루트> && taskspace.sh resume <ID> && taskspace.sh sync <ID>
   ```
   새 워크스페이스에는 로컬 브랜치가 없어도 `resume` 이 `origin/<브랜치>` 를 추적하는 worktree 를 만들고 `.local/` 심링크도 건다.
5. 기존 워크스페이스의 `list` 가 비었는지 확인한다. 기존 워크스페이스 디렉토리 보관과 원격 repo 아카이브는 **사용자 몫** 이다 — 스킬은 안내만 한다.

워크스페이스들을 한 상위 디렉토리(예: `<상위>/<팀A>/`, `<상위>/<팀B>/`)에 모아 상위 디렉토리 하나를 git repo 로 관리해도 된다. 상위가 이미 repo 면 `init` 은 `git init` 을 생략하고, 각 워크스페이스의 `.gitignore` 는 그 디렉토리 기준으로 그대로 적용된다. 기존 워크스페이스를 상위 repo 로 옮길 때는 하위 `.git` 을 없애야 한다 (남아 있으면 상위 repo 에 내용 없는 gitlink 로만 잡힌다). 이때 `tasks/*/*/` 규칙에 걸리지만 추적 중이던 파일은 `git ls-files` 목록으로 `git add -f` 해야 빠지지 않는다.

끝난 태스크 기록은 옮기지 않는다 — 기존 워크스페이스 repo 에 남는다. 번호형 태스크(`012`)를 이관한 뒤 Jira 키(`PAY-123`) 같은 다른 형식을 쓰면 `next` 가 접두사 혼재로 거부하므로 ID 를 직접 지정한다.
