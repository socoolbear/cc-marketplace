# workstyle

일하는 방식을 정하는 전역 규칙과, 그 규칙을 사용자 규칙 폴더에 놓는 훅, 시안이 있는 화면의 구현 · QA 스킬, 요구사항 분석 · 결과물 검증 스킬입니다. 켜 두면 모든 세션에 규칙이 실립니다 (상시 장치).

| 구성 | 하는 일 |
|---|---|
| 규칙 `rules/core.md` | 글쓰기 · 언어 · 끊김 없이 진행 · 메인 세션의 역할 · 계획 검증 (원문이 있는 요구의 기준 목록 · 비교표 포함) · 기록과 compact · 운영 배포 · 남에게 나가는 글 · 상태 꼬리표. 모든 세션에 실린다 |
| 규칙 `rules/answer-format.md` | 문의 답변의 꼴 — A 첫 줄에 답만 한 구절, 이유 · 조건은 아래 한 줄에 하나씩, 예시 포함. 모든 세션에 실린다 |
| 규칙 `rules/coding-style.md` | 코딩 스타일 기본값. `paths:` 로 코드 파일을 읽거나 고칠 때만 실린다 |
| 규칙 복사 `hooks/install-rules.sh` (SessionStart) | `rules/` 를 `<설정 폴더>/rules/workstyle/` 로 복사한다 (설정 폴더는 `CLAUDE_CONFIG_DIR`, 없으면 `~/.claude`) |
| 결정 질문 기록 `hooks/record-decision.sh` (PreToolUse · PostToolUse 의 AskUserQuestion, UserPromptSubmit) | 질문 · 선택지 · 추천 · 답을 워크스페이스 repo 의 `.decide/log/` 에 남긴다. 막지 않는다 |
| Fable 쉼 자동 켜기 `hooks/fable-pause-on-limit.sh` (StopFailure 의 `rate_limit` · `billing_error`) | Fable 세션의 턴이 한도 오류로 끝나면 Fable 쉼 스위치 파일 (`$CLAUDE_FABLE_PAUSE_FILE`, 기본 `${XDG_STATE_HOME:-~/.local/state}/claude/fable-paused-until`, 첫 줄 끝나는 epoch 초) 을 지금 + 5시간 (`CLAUDE_FABLE_PAUSE_AUTO_HOURS`) 으로 켠다. 이 파일을 읽는 실행 명령 (sessions `spawn.sh` · taskspace task-intake · 사용자 셸의 `claude` 함수) 이 그동안 fable 대신 opus 로 띄운다. 세션 모델은 대화 기록의 마지막 답에서 읽고 (훅 입력에 모델이 없다), 켠 일은 옆 `fable-pause.log` 에 남긴다. 막지 않는다 |
| boost 알림 `hooks/announce-boost.sh` (SessionStart · UserPromptSubmit) | 사용자가 `boost on` 을 친 동안만 판단이 드는 일을 Fable 로 맡기게, 상태 파일 (`$CLAUDE_BOOST_FILE`, 기본 `${XDG_STATE_HOME:-~/.local/state}/claude/boost-until`, 첫 줄 끝나는 epoch 초) 을 읽어 세션이 마지막으로 들은 상태와 달라졌을 때 한 줄로 알린다. 막지 않는다. 아래 「boost 알림」 |
| 안전 훅 실행기 확인 `hooks/require-safety-runtime.sh` (PreToolUse 의 모든 도구) | cc-safety-net 이 켜져 있는데 세션의 PATH 에 node 가 없으면 도구 호출을 막는다 (종료 코드 2, 이유는 Claude 에게). 그대로 두면 안전 훅이 `node: command not found` 로 끝나 검사 없이 통과한다. 아래 「안전 훅 실행기 확인」 |
| 리포트 `bin/decide-report` · 조건 틀 `bin/decide_gates/` | 쌓인 기록의 주간 집계와, 조건 (gate) 을 기록에 그림자로 돌려 "자동이었으면 맞았나" 를 센다 |
| 에이전트 `workstyle:impl-dev` | 정해진 구현을 맡기는 통로 — 메인 · 하위 세션의 파일 둘 이상 · 새 코드 구현 · 파일이 겹치지 않는 병렬 구현. 기본은 Opus, 방법까지 정해진 일은 호출 때 `model: "sonnet"` (기준은 `rules/core.md` 의 모델 줄) |
| 스킬 `/workstyle:design-qa` | 시안이 있는 화면의 QA — Figma 원본에서 읽은 값과 화면에서 잰 값을 한 표에 적고, 검사를 통과해야 완료. 아래 「디자인 QA」 |
| 스킬 `/workstyle:design-build` | 시안이 있는 화면의 구현 — 조각마다 시안 원본을 읽어 만들고, 병합 전에 띄워 재고, 정할 수 없는 것을 올린다. 아래 「시안대로 만들기」 |
| 스킬 `/workstyle:requirements-analysis` | 받은 원문의 요구를 번호 붙은 기준 목록으로 만들고, 원문 · 계획과 대조하고, 바뀐 요구를 목록부터 반영한다. 아래 「요구사항 분석 · 결과물 검증」 |
| 스킬 `/workstyle:result-verification` | 기준 목록이 있는 작업의 결과물을 항목마다 대조하고, 차이가 0건이 될 때까지 고친 뒤 비교표와 함께 보고한다. 같은 절 |
| 스킬 `/workstyle:code-conventions` | 코드를 쓰거나 고치거나 리뷰할 때의 공통 기본값 — 보안 · 오류와 로깅 · 테스트 · 프론트 모션 · 커밋과 PR. repo · 팀 문서가 우선. 아래 「공통 코드 컨벤션」 |

## 필요한 것

`jq` (없으면 설치본 판별을 건너뛰고 늘 복사하고, boost 알림은 나오지 않습니다), `diff`, 결정 질문 기록 · 리포트에 `python3` (표준 라이브러리만, 없으면 기록을 건너뜁니다). 시안이 있는 화면의 구현 · QA 에 `python3` 과 `node` (zstd 로 묶인 복사 데이터는 22.15 이상), 값을 잴 브라우저. 버전은 따로 올리지 않습니다 — `plugin.json` 에 `version` 이 없어 커밋이 버전입니다.

## 규칙이 실리는 방법

Claude Code 는 `~/.claude/rules/` 의 `.md` 를 모든 세션에 CLAUDE.md 와 같은 우선순위로 싣고, `paths:` 가 있는 파일은 맞는 파일을 다룰 때만 싣습니다. 플러그인은 항상 실리는 지시를 직접 싣지 못하므로 복사만 훅이 맡습니다.

- 훅은 자기 플러그인 폴더가 설치 기록 (`plugins/installed_plugins.json`) 의 workstyle 설치본일 때만 복사합니다. 옛 판으로 떠 있던 세션이 `clear` · `compact` 때 옛 규칙을 다시 덮어쓰지 않게 하려는 것입니다. 판별을 못 하면 복사합니다
- 내용이 같으면 아무것도 하지 않습니다. 다르면 설정 폴더 바로 아래 임시 폴더에 복사한 뒤 통째로 바꿔 끼웁니다 (`rules/` 에서 지운 파일도 사라집니다). 표시 파일 `.managed-by-workstyle` 을 함께 둡니다
- 대상이 심링크이거나 표시 파일이 없는 폴더면 건드리지 않고 알립니다. 규칙을 고치면서 바로 보고 싶으면 대상을 이 저장소 체크아웃의 `plugins/workstyle/rules` 로 가는 심링크로 손으로 걸 수 있습니다 (기본으로는 쓰지 않습니다 — 체크아웃이 다른 브랜치에 있으면 그 내용이 모든 세션에 실립니다)

## 규칙을 고칠 때

이 저장소에서 `rules/` 를 고치고 main 에 push 합니다. 플러그인이 갱신되면 (`claude plugin update workstyle@<마켓플레이스>` 또는 자동 갱신) 다음 세션 시작 때 복사됩니다. 규칙은 세션을 띄울 때 실리므로 복사가 일어난 세션은 그 전 내용을 읽었을 수 있고, 그다음 세션부터 확실히 적용됩니다.

공개 저장소이므로 회사 · 프로젝트 이름, 장비 경로는 넣지 않습니다. 그런 규칙은 해당 작업 폴더의 `CLAUDE.md` 에 둡니다.

## 결정 질문 기록

결정 질문 (`AskUserQuestion`) 을 낼 때마다 한 줄씩 남겨, 「꼭 묻는 목록」 밖 질문이 줄었는지 · 추천이 얼마나 맞는지를 장비와 상관없이 잽니다. 질문을 막거나 대신 정하지는 않습니다.

- **어디에**: cwd 에서 위로 올라가며 taskspace 워크스페이스 (`.bares/` 또는 `repos.txt`, 그리고 `tasks/`) 를 찾아 `<워크스페이스>/.decide/log/<날짜>-<session_id>.jsonl`. 코드 repo worktree 안에서 연 세션도 워크스페이스로 갑니다. 없으면 `~/.local/state/decide/log/` (`DECIDE_STATE_DIR` 로 바꿈). 세션마다 파일이 따로라 충돌이 없고, 올리는 것은 taskspace 의 `commit` 이 notes.md 와 함께 합니다 — 회사 일 기록은 회사 워크스페이스 repo 밖으로 나가지 않습니다
- **무엇을**: 질문 · header · 「꼭 묻는 목록」 번호 (header 첫 글자 ①~⑦) · 선택지 · 추천 (`(Recommended)` · `(추천)` 표시) · 답 · 답 유형 · 질문 해시 · workstyle 커밋 해시. 사건은 `asked` (질문을 냄) → `answered` 또는 `declined`
- **답 유형**: 추천대로 `rec` · 추천 일부 `partial_rec` · 다른 선택지 `other_option` · 직접 쓴 답 `own_text` · 섞임 `mixed` · 대화로 `clarify` (「Chat about this」) · 거절 `declined` (Esc). Esc 와 「Chat about this」 는 PostToolUse 가 오지 않아, 다음 입력 때 대화 기록으로 가립니다. Esc 뒤 글은 남기지 않습니다
- **가림**: 선택지 밖 글 (직접 쓴 답 · 메모 · 「Chat about this」 뒤 글) 은 500자로 자르고 키 · 토큰 · `password=` 모양을 `[가림]` 으로 바꿉니다 (기록은 워크스페이스 repo 로 push 됩니다). 추천 표시는 괄호 표기만 셉니다 ("비추천" 을 잡지 않게)
- **막지 않음**: 언제나 종료 코드 0, 출력 없음, timeout 5초, git · 네트워크 안 씀. `python3` 이 없거나 macOS 개발 도구 없이 껍데기만 있으면 건너뜁니다. 입력마다 도는 UserPromptSubmit 은 답을 기다리는 질문이 없으면 python 을 띄우지 않습니다

### 리포트

```bash
python3 <설치본>/bin/decide-report [<워크스페이스 폴더> …] [--weeks 8 | --since 2026-12-01 | --all] [--gates | --profile <프로필.json>] [--engine]
```

폴더를 주지 않으면 cwd 의 워크스페이스와 `~/.local/state/decide/log/` 를 읽습니다. 주별 질문 수 · 번호 없는 질문 (규칙 위반) · 목록 밖 · 추천 일치 · 거절, 답 유형 (직접 쓴 글은 낱말로 설명 요청 · 전제 반박 · 보류 를 추정), 번호별 추천 일치와 Clopper-Pearson 단측 95% 하한, workstyle 커밋별 비교를 표로 냅니다. 기록에 `ask_no_judged` (오프라인 분류) 가 있으면 header 번호 대신 그것으로 목록 밖을 셉니다.

### 조건 (gate) 틀

조건 하나 = `bin/decide_gates/<이름>.py` 하나 (`judge(record, config, engine) → (판정, 증거)`, 판정은 자동 찬성 · 질문 · 조사 · 판단 보류). 프로필 JSON 이 어떤 조건을 어떤 설정으로 쓸지 고릅니다 (기본 `bin/decide_gates/default.json`). 합치기: 하나라도 질문이면 질문, 조사가 있으면 조사, 찬성이 하나라도 있으면 자동, 모두 보류면 질문. 지금은 쌓인 기록에 그림자로만 돌립니다 — 기준 (자동인 것의 추천 일치 하한) 을 채우는 조합이 생기면 켤지 사용자에게 묻습니다.

| 조건 | 판정 |
|---|---|
| `ask-number` | 번호가 `ask` 목록 (기본 ①②③④⑦) 이면 질문 |
| `risk-words` | 운영 · prod · DDL · 삭제 · 권한 · 비밀 · 청구 · 공유 같은 낱말이 있으면 질문. 잘못 걸린 비율 (번호가 ①②⑦ 이 아닌데 걸린 것) 과 걸린 낱말을 리포트가 보입니다 |
| `has-recommendation` | 하나만 고르는 질문에 추천이 하나면 자동 찬성 |
| `self-consistency` | 같은 엔진에 n 번 물어 m 번 추천과 같으면 찬성. 기본 꺼짐 — 켜도 `--engine` 을 줄 때만 오프라인으로 `claude -p` 를 부르고 결과를 `~/.local/state/decide/cache/` 에 둡니다 (지시문 `prompts/self-consistency.md`) |

## 디자인 QA

스킬 `design-qa` 는 구현한 화면이 Figma 시안과 같은지 (Figma 대조) 와 눌렀을 때 · 좁은 폭 · 긴 값에서 멀쩡한지 (동작 확인) 를 한 담당이 한 표로 봅니다. 모양의 기준은 Figma 원본, 이미 있던 화면이면 동작의 기준은 옛 화면입니다 — 옛 화면의 기능 목록이 없으면 검사가 실패합니다. 옮겨 적은 명세는 기준으로 쓰지 않고, 통과하지 않는 줄이 남으면 완료로 보고하지 않습니다. 훅은 없습니다 — 보고를 받은 세션이 검사를 한 번 더 돌립니다.

| 파일 (`skills/design-qa/`) | 하는 일 |
|---|---|
| `scripts/figma-read` (node) | Figma 에서 복사한 데이터를 풀어 프레임 색인 (주석은 항목마다 원문 한 줄) 과 시안 쪽 줄을 TSV 로 냅니다. 모양 없는 감싸개는 빼고, 되풀이되는 목록은 첫 줄 · 가장 긴 줄 · 건수만 냅니다. 변수를 따라가 색을 풀고, 못 풀면 실패합니다. 화면 줄을 주면 짝의 초안을 내고, 고친 짝으로 합칩니다. 큰 프레임 안에 겹쳐 그린 창을 알리고 (`--list`), 두 복사본에서 바뀐 값만 냅니다 (`--since`). 공식 형식이 아니라 바뀔 수 있습니다 |
| `scripts/measure.js` (브라우저 안) | 화면의 값과 넘침 · 겹침 · 커서 같은 동작 확인 줄을 TSV 로 냅니다. shadow DOM 안까지 들어가고, 아이콘은 안쪽 도형의 색을, 테두리는 `outline` 과 그림자로 그린 것까지 잽니다 |
| `scripts/check-result` (python3) | 결과표를 검사하고 요약을 냅니다. 안 닫힌 줄은 고칠 것 · 물음 · 볼 수 없음 · 못 잰 것으로 나눠 셉니다. `--raw` 로 화면 값이 잰 원본과 같은지도 봅니다. 확실하지 않은 것 (색인에 없는 창, 내용이 같은 캡처, 지난 날 읽은 시안, 도중에 바뀐 빌드, 다른 판의 `measure.js` 로 잰 출력) 은 막지 않고 알립니다. 종료 코드 0 통과 · 1 불통과나 답 대기 · 2 파일이 틀림 |
| `references/` | 꼭 잴 항목과 동작 확인의 기대 (스크립트가 읽습니다), 시안 · 옛 화면을 읽는 법, 표의 열과 판정 규칙, QA 담당에게 주는 글의 틀 |

놓친 지적이 나오면 `references/must-measure.md` 에 항목을 더합니다 — 다음부터 그 항목이 없으면 검사가 실패합니다.

## 시안대로 만들기

스킬 `design-build` 는 시안이 있는 화면을 만드는 담당과 그 일을 맡기는 세션이 따르는 절차입니다. 맡긴 글이 아니라 시안 원본을 읽어 만들고, 샘플 데이터와 고정 문구를 가르고, 병합 전에 띄워 잰 값으로 고칩니다. 시안만으로 정할 수 없는 것과 만들 수 없는 것은 넘기지 않고 돌려줍니다. 화면 전용 에이전트는 없습니다 — 맡긴 글 첫 줄의 스킬 이름으로 `impl-dev` 가 이 절차를 부릅니다.

| 파일 (`skills/design-build/`) | 하는 일 |
|---|---|
| `SKILL.md` | 시작 확인, 조각마다 하는 일곱 단계, 올리는 기준, 돌려줄 다섯 가지, 작은 수정, 맡기는 순서 |
| `references/build-brief.md` | 구현을 맡기는 글의 틀 |
| `references/repo-notes.md` | 그 앱의 사실 (띄우는 법 · 부품 기본값 · 토큰 · 시험 대상) 을 저장소 지침에 두는 절의 틀 |

꼭 잴 항목 · 표의 열 · 스크립트는 `design-qa` 의 것을, 프레임 색인 · 옛 화면의 기능 목록 · 결정 목록은 같은 파일을 같이 씁니다. 재는 일은 구현 쪽이 병합 전에, QA 쪽이 병합 뒤에 한 번씩 합니다 — QA 는 구현 쪽 값을 믿지 않으므로 일부러 둔 중복입니다.

## 요구사항 분석 · 결과물 검증

스킬 `requirements-analysis` 는 받은 원문 (기획서 · 이슈 · 쓰레드 · 첨부 · 대화 속 요청) 의 요구를 **기준 목록** 한 파일로 만듭니다. 항목마다 번호 · 판 · 상태 · 출처 (원문 / 결정 / 더함) 와 원문의 줄 위치가 있고, 번호는 바꾸지 않으며 철회한 항목도 지우지 않습니다. 요구가 바뀌면 한두 줄이어도 목록부터 고치고 판을 올립니다. 스킬 `result-verification` 은 결과물을 그 목록의 항목마다 대조해 **대조 기록** 에 적고, 차이가 0건이 될 때까지 고치고 다시 대조한 뒤 비교표와 함께 보고합니다. 목록은 고치지 않습니다. 언제 쓰는지 (원문을 받았을 때 · 완료 보고 전) 는 `rules/core.md` 에, 방법은 스킬에 있습니다.

| 파일 (`skills/requirements-analysis/`) | 하는 일 |
|---|---|
| `scripts/check-requirements` (python3) | `coverage` — 원문 사본의 글자 있는 줄이 모두 항목이나 「뺀 범위」 에 덮였는지, 판과 이력이 맞는지 봅니다. `verify` — 유효 항목마다 지금 판으로 확인한 닫힌 줄이 있는지, 근거가 비었는지, 철회 항목을 확인했는지, 원문을 다시 열고 결과물에서 거꾸로 본 흔적이 있는지 봅니다. `table` — 답에 붙일 건수 줄과 비교표를 냅니다. `diff` — 원문이 바뀐 줄과 그 줄을 가리킨 항목을 냅니다. 종료 코드 0 통과 · 1 차이가 남았거나 답 대기 · 2 쓰는 법이나 파일이 틀림 |
| `references/tables.md` | 파일 자리, 사본 · 기준 목록 · 대조 기록 · 비교표의 형식과 예, 검사에 걸리는 것. 두 스킬이 함께 씁니다 |
| `references/compare-brief.md` | 대조를 맡는 서브에이전트에게 주는 글의 틀 |

- 원문 사본은 추적되지 않는 자리 (`.prompts/requirements/`) 에 두고, 추적되는 기준 목록 · 대조 기록에는 원문 글자 대신 줄 위치만 적습니다. 비교표의 원문 칸은 `table` 이 사본에서 뽑아 대화에만 보입니다.
- 대조는 만들지 않은 서브에이전트가 합니다 (항목이 5개 이하면 직접). Figma 시안이 있는 화면의 모양은 `design-qa` 가 맡고 그 결과만 항목 하나의 근거로 합칩니다.
- 완료를 막는 훅은 없습니다 — 요구가 있는 작업인지와 완료 보고인지를 훅이 가릴 수 없습니다. 보고를 받은 세션이 `verify` 를 한 번 더 돌립니다.

## 공통 코드 컨벤션

스킬 `code-conventions` 는 코드를 새로 쓰거나 고치거나 리뷰할 때, repo · 팀 문서 (AGENTS.md · CLAUDE.md · harness/CONVENTIONS.md, workspace · 그룹 문서) 에 없는 공통 기본값입니다. repo · 팀 문서에 규칙이 있으면 그쪽이 우선이고, 린터 · 포매터가 판정하는 것은 도구에 맡깁니다. 해당하는 규칙만 쓰고, 언어 · 스택 고유 규칙은 넣지 않습니다.

| 파일 (`skills/code-conventions/`) | 다루는 것 |
|---|---|
| `SKILL.md` | repo · 팀 문서 우선, 공통 기본값의 범위, references 목록 |
| `references/security.md` | 입력 검증 · 출력 이스케이프 · SQL · 서버 측 권한 검사 · 시크릿 · 파일과 경로 · 주입 |
| `references/errors-logging.md` | 예외 삼키기 금지 · 오류 분류 · 외부 호출의 타임아웃과 재시도 · 로그 |
| `references/testing.md` | 외부 서비스 격리 · 빈 테스트 금지 · 완료 전 실행 · 결정적 테스트 · 경계와 오류 경로 |
| `references/frontend-motion.md` | 모션의 목적 · 시간과 거리 · 줄인 동작 설정 · 바꿀 속성 · SSR |
| `references/commits.md` | 커밋과 브랜치 · PR 전 검사 · PR 본문 · 리뷰 코멘트 |

## boost 알림

`boost` 는 사용자만 켜고 끄는 스위치입니다. 켜고 끄는 명령은 이 플러그인에 없고 (사용자 셸의 `boost` 명령이 상태 파일을 씁니다), 훅은 파일을 읽어 알리기만 합니다. 켜진 동안 무엇을 Fable 로 맡기는지는 `rules/core.md` 의 모델 기준에 있습니다. 메인 세션 모델은 바꾸지 않습니다.

| 상태 | 판정 | 알리는 것 |
|---|---|---|
| 꺼짐 | 파일이 없음 · 지난 시각 · 숫자가 아님 | 켜짐을 들은 세션에만 한 번 |
| 켜짐 | 첫 줄이 앞으로의 시각 | 끝나는 날짜 · 시각과 Fable 로 맡길 일 |
| 켜졌지만 Fable 쉼 중 | Fable 쉼 스위치 파일도 앞으로의 시각 | 지금은 Opus 로 맡기고, 리셋권 안내를 사용자에게 한 번 전하기 |
| 켜졌지만 DeepSeek 모드 | 같은 폴더에 `use-deepseek` 파일이 있음 (쉼보다 앞섬) | DeepSeek 모드 기준을 따르기 |

- **언제**: 상태나 기한이 바뀐 뒤 첫 입력 때. 세션이 시작되거나 이어지거나 (`resume` · `fork`) 맥락이 비워지면 (`compact` · `clear`) 켜져 있는 동안 다시 알립니다. 일하는 도중에 기한이 지나면 다음 입력 때 알리므로, 켜짐 알림에 끝나는 시각을 함께 적습니다
- **기록**: 세션이 들은 상태는 상태 파일 옆 `boost-seen/<session_id>` 에 둡니다. 꺼짐을 알리면 지우고, 7일 동안 쓰이지 않은 것은 세션 시작 때 치웁니다. 7일 넘게 멈춰 둔 세션은 그사이 기한 전에 끈 것을 듣지 못합니다
- **비용**: 꺼져 있고 기록이 없으면 입력을 읽지 않고 끝냅니다. 켜져 있어도 python 을 띄우지 않습니다

## 안전 훅 실행기 확인

파괴적 명령을 막는 cc-safety-net 의 훅은 PATH 의 `node` 로 모든 도구 호출에 돕니다. 세션을 띄운 PATH 에 node 가 없으면 그 훅은 127 로 끝나고, Claude Code 는 이것을 막지 않는 오류로 보고 검사 없이 통과시킵니다. bypass 권한 모드 세션은 이 훅에 기대므로, 이 훅이 그 경우를 막는 마지막 장치입니다.

- **판정**: `<설정 폴더>/settings.json` 에 `"cc-safety-net@…": true` 가 있고 `command -v node` 가 실패하면 막습니다. 그 밖에는 출력 없이 통과합니다. 꺼 둔 장비 · 설치 안 한 장비에서는 아무것도 하지 않습니다
- **비용**: 도구 호출마다 `/bin/sh` 한 번과 설정 파일 한 번 읽기 (300줄 설정에서 프로세스 시작까지 약 10 ms). sh 내장 명령만 써서 PATH 가 비어도 돕니다 (node · jq · bash · grep 에 기대지 않고, 훅 명령도 `/bin/sh` 절대 경로로 부릅니다)
- **오탐**: node 가 있는 정상 세션은 영향이 없습니다. 막히는 것은 node 가 정말 없는 세션뿐이고, 그 세션은 막지 않아도 안전 검사가 꺼진 상태입니다
- **탈출구**: node 가 있는 PATH (대화형 셸) 로 세션을 다시 열거나 이 플러그인을 끕니다. 우회 환경 변수는 두지 않습니다

## 시험

```bash
bash tests/run.sh
```

화면 값 재기 시험은 Chrome 이 있어야 돕니다 (`CHROME_BIN` 으로 자리를 바꿈). 없으면 그 시험만 건너뛰고 건너뛰었다고 냅니다.
