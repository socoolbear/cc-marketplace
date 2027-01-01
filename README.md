# cc-marketplace

개인용 Claude Code 플러그인 마켓플레이스.

## 설치

```bash
/plugin marketplace add socoolbear/cc-marketplace
```

## 플러그인 목록

플러그인은 두 종류입니다. `marketplace.json` 에서 상시 장치는 `always-on` 태그로 구분합니다.

### 상시 장치

켜 두면 모든 세션의 동작이 바뀝니다 (훅이 동작을 막거나 지시를 넣습니다). 필요한 장비에서만 켭니다.

| 플러그인 | 진입점 | 설명 | 출처 |
|---------|--------|------|------|
| deploy-guard | 훅 (자동) · 스킬 `deploy` · `/deploy-guard:setup` | 배포 확인 장치 — 운영 배포를 일으키는 push · 머지 · workflow 실행을 첫 실행에 점검 목록으로 막고 다시 실행하면 확인창을 띄운다. 배포 뒤에는 직접 QA 를 알린다. 대상은 저장소 밖 비공개 파일에서 읽는다 | |
| workstyle | 훅 (자동) · 에이전트 `workstyle:impl-dev` · `/workstyle:design-qa` · `/workstyle:design-build` · `/workstyle:requirements-analysis` · `/workstyle:result-verification` · `/workstyle:code-conventions` | 일하는 방식 — 전역 규칙 (`rules/core.md` · `rules/answer-format.md` 항상, `rules/coding-style.md` 코드 파일을 다룰 때) 을 세션 시작 훅이 사용자 규칙 폴더 `~/.claude/rules/workstyle/` 로 복사. 폴백 구현 서브에이전트. design-qa: 시안이 있는 화면의 QA — Figma 원본과 화면 값을 한 표로 견주고 검사를 통과해야 완료. design-build: 그런 화면을 만드는 절차 — 시안 원본을 읽어 만들고 병합 전에 띄워 잰다. requirements-analysis: 받은 원문의 요구를 번호 붙은 기준 목록으로 만들고 바뀐 요구를 목록부터 반영. result-verification: 결과물을 목록의 항목마다 대조해 차이가 0건이 될 때까지 고치고 비교표와 함께 보고. code-conventions: repo · 팀 문서에 없는 공통 코드 컨벤션 (보안 · 오류와 로깅 · 테스트 · 프론트 모션 · 커밋과 PR) — repo · 팀 문서가 우선. 진행표 명령 `board` 로 여러 갈래 일의 상태를 관리하고, 시작할 수 있는 일을 두고 멈추면 기다림 검사 훅이 한 번 돌려보냄. 메인 세션이 맡기지 않고 직접 하는 조회 · 수정이 길게 이어지면 맡기기 알림 훅이 한 줄로 알림. 버전 없이 커밋으로 갱신 | |

### 부르는 도구

스킬·명령을 부를 때만 일합니다 (훅이 있어도 안내만 합니다).

| 플러그인 | 진입점 | 설명 | 출처 |
|---------|--------|------|------|
| project-harness | `/project-harness:project-harness` | 프로젝트 단위 경량 하네스 — 에이전트용 지속 지식 문서 (AGENTS.md 지도 + harness/ 의 ARCHITECTURE·ADR·GLOSSARY·LESSONS, CONVENTIONS — 기존 관례 문서가 없을 때) 와 선택적 레이어 검사 (팀 공유 hook + CI) 를 단일 진입점으로 관리. 상태 자동 감지로 setup (최초 구축) / maintain (낡음 점검 + 세션 학습 승격) 분기. 세션 시작 훅이 점검할 거리를 감지하면 스스로 점검을 제안 | |
| documents | `/documents:resume` | 경력기술서, 이력서를 MD 파일로 작성 | [@devninja03](https://www.threads.com/@devninja03/post/DWQtpYXAers) |
| sessions | `/sessions:child-session` · `/sessions:restart-sessions` | child-session: 태스크를 흐름별로 나눠 브리프를 받아 일하는 새 세션을 부모 tmux window 의 pane 으로 (다른 pane 이 이미 3개면 새 window 로, tmux 밖의 Herdr 터미널에서는 부모 터미널에 딸린 Herdr 터미널로) 띄우고 시작·공유·질문·진행·완료를 보고받음 (규칙 전파는 부모가). 어디에 맡기나 (서브에이전트 · 팀원 · 하위 세션, 하위 세션의 분할 요청, 메인이 지정한 조율 하위 세션만 하위 세션을 3개까지 띄움) · 여러 단계 일 시작 절차 (서로 기다릴 필요가 없는 일은 계획이 없어도 바로 동시에 시작, 계획은 위험한 일에만, 일 상태는 진행표 하나로 관리) 포함. 일이 끝난 하위 세션은 기록을 남기고, 사용자가 완료 안내를 본 뒤 30분 동안 조용하면 닫히게 예약하고 (걸리는 것이 있으면 닫지 않음) 후속 문의 때 그 기록으로 다시 엶. "이 세션 닫아줘" 면 메인까지 닫음. restart-sessions: 새 버전 · 전역 규칙 · 플러그인 갱신을 적용할 때 열어 둔 세션 묶음 (메인 + 하위 세션) 을 한 번에 닫고 같은 자리에서 `--resume` 으로 다시 열고 (인자 없이 부르면 부른 세션의 묶음만 — 그 이름으로 닫아 둔 묶음이 있으면 그것을 다시 엶, 장비 전체는 `--outdated`), 닫기 전에 남긴 멈춘 지점 기록으로 세션마다 하던 일을 이어감 (하위 세션부터 닫고 엶). 다른 장비로 옮길 때 (taskspace handoff) 도 같은 기록 틀에 장비 이동 칸을 더 씀. 묶음을 닫아 두기만 하고 나중에 다시 열기 (`--close` · `--parked` · `--reopen`) | |
| catchup | `/catchup:catchup` | 이전 Claude Code 세션의 transcript 를 찾아 요약하고 현재 세션으로 이어받기 (HANDOFF.md 없이 세션 이어가기) | |
| taskspace | 훅 (자동) · `/taskspace:taskspace` · `/taskspace:task-intake` | bare 중앙 저장소 + tasks/<TASK-ID>/ 격리 worktree + 태스크 기록 (지금 판 progress.md · 시간순 기록 notes.md · 일 상태의 원본인 진행표 board.json, 새 태스크의 주제 문서 · 큰 결정의 ADR (adr-<NNNN>-<슬러그>.md) · 하위 세션 진행 파일 · 브리프 · 끝난 결정 decisions.md 는 태스크 문서 자리 `_docs/` — 바로 아래 md 만) 을 워크스페이스 repo 로 추적 (init/add/new/link/migrate/sync/done/hold/abandon/resume/list/index/docs/statusline-link/upgrade/handoff). 태스크의 원문 주소는 태스크 폴더의 `.statusline-link` 에 한 줄로 남아, 손으로 다시 연 세션에서도 status line 링크로 보인다 (status line 스크립트가 이 파일을 읽을 때. 환경변수 `STATUSLINE_LINK_URL` 이 있으면 그것이 먼저). progress.md 가 상한 (30KB · 한 줄 500자) 을 넘으면 commit 과 세션 시작 훅이 알린다. 다른 장비로 옮길 때는 handoff pack/unpack — 커밋 안 한 변경 · 기록을 옮겨 도착 장비의 새 세션이 이어간다. 끝난 태스크는 끝난 달로 나눈 archive/<YYYY-MM>/<TASK-ID>/ 로 이동, 색인은 루트의 INDEX.md, 플러그인 업데이트 반영은 upgrade — 세션 시작 훅이 워크스페이스 안에서 반영할 것이 남았으면 알린다. task-intake 를 거치지 않고 태스크를 새로 열거나 재개하면 훅이 막는다. 워크스페이스가 `requires.txt` 로 선언한 필수 플러그인·경로가 장비에 없을 때도 같은 훅이 설치·등록 명령과 함께 알린다 (전체 상태는 requires). task-intake 는 고객 문의·오류·알림 원문과 Slack·Notion·Jira 링크를 맡을 태스크를 찾아 (없으면 새로 열어) 그 태스크의 Claude 세션 (현재 tmux 세션의 window) 에 전달하고, 전달 뒤 인테이크를 부른 창 (첫 요청만 받은 세션) 을 자동으로 닫는다 | |
| programming | `/programming:server-chassis` | 프로그래밍 기법 스킬 묶음. server-chassis: 프로토콜 서버 (양방향·단방향 통신), 수집 서버·에이전트, 큐 소비자, 워커를 CBD 컴포넌트 (Daemonize · Live Config · CLI · Utility · Backlog · Emergency Notification · Recovery · GC · Plugin Interface · Protocol Handler · Transfer · Storage) 로 조립하고 Contract 로 구간을 잇는 설계·구현·리뷰 | |
| harness-rebuild | `/harness-rebuild:harness-rebuild` · 스크립트 `analyze` · `backup` · `apply` · `rollback` | 하네스 초기화·재구성·백업 분석·원하는 상태만 재설치 — 현재 설정과 설치 산출물을 백업하고 최초 설치 상태로 되돌린 뒤 백업을 분석해 중복 스킬(사용자 · workspace · 설치 플러그인 · 캐시 · 마켓플레이스 사본), 불필요한 플러그인 · 마켓플레이스, 고아 캐시, MCP 후보를 보고하고 원하는 상태만 반영. 개선 제안 · 중복 스킬 정리 · 일상 개선은 harness-improve 소유. 자격증명 · 세션 데이터 보존, 기본은 계획만, 설정은 장비 파일에서 읽음 | |
| harness-improve | `/harness-improve:harness-improve` · 스크립트 `discover.py` · `policy-check.py` · `public-guard.py` | 하네스 개선 — 사용자 자료 (텍스트·YouTube·SNS·웹) 나 직접 조사한 최신 자료, 점검 결과를 모아 장비 · workspace · repo · cc-marketplace 의 스킬 · 규칙 · 훅 · 플러그인을 전체 대조하고 제안 표를 만든다. 재료 수집(중복 · 상시 로드 비용 · 사용 기록 분석)은 harness-rebuild analyze, 판정 · 제안 · 승인 · 반영 · 진화 기록은 이 플러그인. 장비와 cc-marketplace 승인을 나누고 `marketplace_edits` 정책(allow · local-only · ask)으로 cc-marketplace 반영을 막는다. 원문은 비공개 intake 에 보관, 매 실행 자동 검색 · 다른 설치자 주기 예약 없음 | |

## 플러그인 설치

```bash
/plugin install project-harness@socoolbear-cc-marketplace
/plugin install documents@socoolbear-cc-marketplace
/plugin install sessions@socoolbear-cc-marketplace
/plugin install catchup@socoolbear-cc-marketplace
/plugin install taskspace@socoolbear-cc-marketplace
/plugin install programming@socoolbear-cc-marketplace
/plugin install harness-rebuild@socoolbear-cc-marketplace
/plugin install harness-improve@socoolbear-cc-marketplace
```

`@` 뒤는 `.claude-plugin/marketplace.json` 의 `name` 값 (`socoolbear-cc-marketplace`) 입니다.
