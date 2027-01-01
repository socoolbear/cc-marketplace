# harness-rebuild 진화 기록

## 2026-12-19 — 첫 구현: 백업 · 초기화 · 분석 · 반영 · 되돌리기 (0.1.0)

자료: 사용자 요청 (2026-12-19) — 기존 일회성 초기화 도구를 마켓플레이스 플러그인으로 옮겨 상시 기능으로 만들고, 백업 분석 · 중복 스킬 정리 · 필요한 것만 재설치까지 다룬다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | 플러그인 `harness-rebuild` 신설 — `analyze` · `backup` · `apply` · `rollback` 명령, 스킬, 장비 설정 스키마 문서(`skills/harness-rebuild/references/config.md`), 분석 · 중복 판정 규칙 문서(`skills/harness-rebuild/references/analysis.md`), 격리 시험(`tests/run.sh`) | 장비 특정 경로 · 이름을 공개 소스에 넣지 않고 장비 설정 파일에서 읽는다. 백업 archive 폴더 700 · 파일 600, 비밀 값 미출력 | 첫 실제 장비 dry-run 에서 계획이 의도와 다르면 |
| 반영 | 스킬을 다섯 계층(사용자 · workspace · 설치 플러그인 · 플러그인 캐시 · 마켓플레이스 사본)으로 대조하고, 사용자 사본만 제거 후보 · 플러그인 제공 스킬 충돌은 보고만 한다 | 플러그인 스킬은 파일 하나만 지우면 플러그인 갱신 때 되살아나므로 플러그인 단위로 판단해야 한다 | 같은 이름 충돌 규칙이 실제 장비에서 다르게 필요해지면 |
| 반영 | `apply` 는 매번 새로 백업 → 초기화 → 백업 기준 분석 → 반영 → 검증 순서로 돌고, `--dry-run` 과 TTY 가 아니면 `--yes` 없이 계획만 보여 준다 | 되돌리기와 자격증명 보존이 기본값이어야 한다. 삭제 · 백업 동작은 확인 없이 실행되지 않는다 | — |

되돌리는 법: 플러그인을 0.1.0 이전 상태로 제거하고 이전 도구로 돌아간다.

## 2026-12-19 — plugin 수준 스킬 점검 추가 (0.2.0)

자료: 사용자 요청 (2026-12-19) — 스킬 목록 상시 로드 비용 점검 · 선택 사용 기록 점검 · description 트리거 누락 · 중복 표시 · 플러그인 단위 제안.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `analyze` 에 스킬 description 로드 비용 절 · `plan.json` `skillCost` · `skillUsage` 추가 — 켜진 플러그인별 · 사용자 · workspace 스킬의 description 바이트와 대략 토큰(`ceil(바이트/4)` 휴리스틱), 플러그인별 · 범위별 · 전체 합계. 기존 `skills.entries` · 중복 · 충돌 · 고아 캐시와 겹치지 않게 새 필드로 두고 `version: 1` · 기존 키를 유지 | 상시 로드되는 스킬 목록이 얼마나 큰지 플러그인 단위로 보고 싶다는 요청. 토큰은 실제 토크나이저가 아닌 거친 추정으로 문서에 명시 | 실제 장비에서 토큰 추정이 실제 로드 크기와 크게 어긋나면 |
| 반영 | description 문제 표시 — 없음/빈 값 `missing-description`, 120 바이트 미만이면서 트리거 힌트 낱말이 없는 `short-no-trigger`, 정규화 description 이 같은 `duplicate-description`. 스킬 문구는 고치지 않고 보고만 하며 보고서에 플러그인 소스나 스킬 문서에서 고친다는 안내를 둔다 | 플러그인 스킬 문구는 마켓플레이스 원본에서 고쳐야 한다. 길이 · 낱말 기준은 보수적 휴리스틱으로 과하게 단정하지 않는다 | 오탐이 잦아 기준(120 바이트 · 트리거 낱말)을 바꿔야 하면 |
| 반영 | 선택 옵션 `--usage` (설정 `usage_scan` · `usage_days` · `usage_max_files`) — `${CLAUDE_DIR}/projects/**/*.jsonl` 에서 `Skill` 도구 호출 횟수를 세어 안 씀 후보 플러그인 · 스킬을 보고. 파일 상한 · 기간 옵션, 읽기 실패 · 기록 없음은 조용히 넘기고 기록이 없으면 “사용 기록 없음”으로 구분해 안 씀으로 단정하지 않는다. 스킬 이름 · 호출 횟수 집계만 남기고 대화 내용 · 경로는 출력하지 않는다. 보고 · 제안만 하고 자동 삭제하지 않으며 `apply` 기본값은 스캔하지 않는다 | 사용 기록은 대용량 · 오염 우려가 있어 기본 꺼짐 · 상한이 필요하다. 사용 기록으로 플러그인이나 스킬을 지우면 오탐이 곧 삭제가 되므로 기존 apply 경계(원하는 상태 · keep/drop 목록)만 바꾸도록 둔다 | 세션 기록 형식이 바뀌어 호출 추출을 고쳐야 하거나 사용 기록 기반 자동 정리를 사용자가 원하면 |
| 반영 | 플러그인 단위 제안 `skillCost.pluginSuggestions` — 규모 · 안 씀 여부 · description 문제 스킬 수 요약과 유지/제거 검토 제안. 플러그인 제공 스킬은 개별 삭제 · 수정 대상으로 잡지 않는다. 백업 meta `skill-layers.tsv` 7번째 열에 description JSON 을 기록해 `--archive` 분석에서도 크기를 유지 (이전 archive 는 6열로 호환) | 플러그인 스킬은 개별 파일을 지우거나 고치면 갱신 때 되살아난다 | 제안 기준을 플러그인 사용 횟수 말고 다른 신호로 넓힐 때 |
| 반영 | 문서(`README.md` · `SKILL.md` · `references/analysis.md` · `references/config.md`) · `plugin.json` 0.2.0 · 격리 시험 시나리오 추가 | 버전 · 동작 · 옵션 변경을 같은 회차에 맞춘다 | — |

되돌리는 법: `plugin.json` 을 0.1.0 으로 되돌리고 이 회차의 `skillcost.sh` · analyze · backup · 문서 · 시험 변경을 되돌린다.

## 2026-12-20 — 사용 기록 단일 스캐너 · worktree 중복 합치기 · 트리거 이관 (0.3.0)

자료: 사용자 요청 (2026-12-20) — 하네스 개선 흐름 정리와 사용 기록 점검 개선. 중복 스킬 정리 트리거는 새 플러그인 `harness-improve` 로 넘긴다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `--usage` 스캔을 Python 3 단일 스캐너 (`skills/harness-rebuild/scripts/usage_scan.py`) 로 옮겼다 — `${CLAUDE_DIR}/projects/*/*.jsonl` 만 보고 `subagents/*.jsonl` 은 제외. Skill 도구 호출(`invocations` · `invocationTotal`)과 슬래시 명령(`slashInvocations` · `slashInvocationTotal`)을 따로 세고, 슬래시는 `plugin:name` (`slashCalls`) 과 이름만 (`slashBareCalls`) 을 나눈다. 스킬 이름은 디렉터리 이름과 SKILL.md frontmatter `name` 을 둘 다 인정한다. 플러그인별 세션 수(`sessionCount`) · `hooks/hooks.json`(`hasHooks`) · `commands/*.md`(`commands`) 를 안다 | 기존 `invocations` · `invocationTotal` 의 “Skill 호출 횟수” 의미를 지키고 슬래시 집계는 새 필드로만 더한다. 기존 bash·jq 스캔은 Skill 호출만 세어 슬래시로만 쓰는 플러그인을 안 씀으로 잘못 볼 수 있었다 | 세션 기록 형식이 바뀌거나 새 호출 종류를 세야 하면 |
| 반영 | `analyze --usage` JSON · 보고서에 `skillUsage.plugins[]` (`plugin`, `skillCalls`, `slashCalls`, `slashBareCalls`, `sessionCount`, `hasHooks`, `commands`) 추가. 기존 필드와 `plan.json` `version: 1` 은 유지. `hasHooks`·`commands` 플러그인은 `unusedPlugins` · `pluginSuggestions` 의 플러그인 제거 검토에서 빼되, 호출 0 인 스킬은 `unusedSkills` 에 스킬 단위 후보로 남긴다. `--usage` 가 꺼져 있으면 `python3` · 스캐너를 부르지 않는다 | 기존 호환을 깨지 않고 진단 정보만 더한다. 훅 · 명령은 대화 기록에 스킬 호출로 남지 않지만 스킬 하나가 0 인 것은 검토 가치가 있다 | 훅 · 명령 플러그인도 미사용 판단이 필요해지면 |
| 반영 | workspace 스킬 스캔(`inventory.sh`) 도 worktree 를 `git rev-parse --path-format=absolute --git-common-dir` realpath 로 묶어 repo 단위로 중복을 합친다. 대표는 cwd → 기본 브랜치 worktree → 최신 mtime. workspace 안에서 찾은 worktree 의 대표가 workspace 밖이어도 그 대표 경로의 스킬을 포함한다. 스킬 TSV · `skills.entries` 에 `frontmatterName` 을 남기고 백업 meta 8번째 열로도 기록한다 | 같은 repo 의 여러 worktree 에 같은 스킬이 있어 중복 · 충돌 판정이 부풀려지지 않게 하고, 대표가 workspace 밖이어도 repo 스킬이 빠지지 않게 한다 | worktree 대표 규칙을 바꿀 때 |
| 반영 | 스킬 설명 · marketplace · README 트리거에서 「중복 스킬 정리」 를 빼고 초기화 · 재구성 · 백업 분석으로 정리. SKILL.md 에 실제 스크립트 경로 (`skills/harness-rebuild/scripts/harness-rebuild.sh`) 를 적는다 | 중복 · 불필요 스킬 정리는 `harness-improve` 의 일이다. 문서의 상대 경로가 실제 위치와 달랐다 | — |
| 반영 | 문서(`SKILL.md` · `README.md` · `references/analysis.md` · `references/config.md`) · `plugin.json` 0.3.0 · 시험 시나리오 추가 (슬래시 · 세션 · 훅 · 명령 · 서브에이전트 제외) | 버전 · 동작 · 옵션 변경을 같은 회차에 맞춘다 | — |

되돌리는 법: `plugin.json` · `marketplace.json` 을 0.2.0 으로 되돌리고 이 회차의 `usage_scan.py` · `skillcost.sh` · `inventory.sh` · `analyze.sh` · 문서 · 시험 변경을 되돌린다.

## 2026-12-20 — 범위 경계 정리: 중복 스킬 정리는 harness-improve 소유 (0.4.0)

자료: 사용자 요청 (2026-12-20) — `harness-rebuild` 와 `harness-improve` 의 문서 · 설명 겹침 정리.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 모순 해결 | `SKILL.md` frontmatter · `plugin.json` · `marketplace.json` · `README.md` 에서 "중복 스킬 · 불필요한 플러그인을 정리한다"는 자기 일 표현을 "후보를 보고한다"로 바꾸고, 개선 제안 · 중복 스킬 정리 · 일상 개선은 `harness-improve` 소유라는 경계 한 줄을 둔다. 기존 트리거 「하네스 초기화」「하네스 재구성」「처음부터 다시 세팅」「백업 후 필요한 것만 재설치」는 유지 | 0.3.0 기록에는 트리거를 `harness-improve` 로 넘겼다고 적었지만 설명 · 매니페스트에는 정리 표현이 남아 사용자가 트리거를 구분하기 어려웠다. `analyze` 의 진단 보고 · 플러그인 단위 제안은 초기화 계획의 재료이므로 남긴다 | 경계가 실제 사용에서 다시 흐려지거나 `analyze` 보고와 개선 제안을 합칠 필요가 생기면 |
| 모순 해결 | `unusedSkills` 를 `SKILL.md` · `README.md` · `references/analysis.md` · `references/config.md` 에서 "스킬 단위 검토 후보(개별 삭제 아님)"로 통일 | 필드 이름만 보고 개별 삭제 후보로 오해하지 않게 한다. 플러그인 제공 스킬은 개별 삭제 · 수정 대상이 아니다 | — |
| 반영 | `plugin.json` · `marketplace.json` 0.4.0 · 루트 `README.md` · 이 결정 기록 | 버전 · 설명 변경을 같은 회차에 맞춘다 | — |
| 반영 | 회귀 검사 — `plugins/harness-rebuild/tests/run.sh` 의 `testScopeBoundary` 가 `plugin.json` · `marketplace.json` · `README.md` · `SKILL.md` 에 `harness-improve` 소유 경계가 있고 「중복 스킬 정리」 를 자기 트리거로 두지 않았는지 확인하고, `plugins/harness-improve/tests/run.sh` 의 `testScopeBoundary` 가 `SKILL.md` 경계 한 줄 · `checks.md` · `targets.md` 의 rebuild 자료 참조 · `unusedSkills` 표현을 확인한다 | 같은 겹침이 다시 생기지 않게 시험이 실패하도록 한다 | 경계 문구나 참조 구조를 의도적으로 바꿀 때 시험도 함께 고친다 |
| 반영 | 재발 방지 규칙 — `AGENTS.md` 「문서 유지 규칙」 에 트리거 · 역할 경계 변경 시 `plugin.json` · `marketplace.json` · 루트/플러그인 README · `SKILL.md` · `references` · `docs/evolution` 를 함께 확인하고 `rg` 로 옛 문구가 남았는지 보라는 항목과 진화 기록은 구현 · 시험 · 검증 뒤 실제 diff 로 적는다는 항목을 더한다. `harness-improve` `references/review.md` 적대적 검토 관점에 description · README · SKILL · 매니페스트 문구 모순과 이전 소유 트리거 잔존을 더한다 | 문서 · 설명 겹침이 다시 생기지 않게 작업 규칙과 리뷰 체크에 남긴다 | 규칙이 실제 변경 흐름과 맞지 않게 되면 |

동작 변경은 없다(문서 · 설명만 바꿈) — eval 을 추가하지 않는다.

되돌리는 법: `plugin.json` · `marketplace.json` 을 0.3.0 으로 되돌리고 이 회차의 설명 · 문서 변경을 되돌린다.

## 2026-12-29 — 사용 집계의 파일 상한 기본값을 제한 없음으로 (0.5.0)

자료: 월간 점검의 완료 보고 — 최근 30일 세션 파일 가운데 약 1/5 만 세고 있었다. 사용자 결정 (2026-12-29) — 기본값의 상한을 없앤다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | 파일 상한 기본값을 200 에서 `0` (제한 없음) 으로 바꿨다 — `usage_scan.py --max-files` · `--usage-max-files` · 설정 `usage_max_files`. 제한이 없으면 JSON 의 `maxFiles` 는 `null`, `capped` 는 `false`, 보고서에는 「상한 없음」. 1 이상을 주면 전처럼 최근 수정 파일부터 자른다 | 상한이 있으면 「안 씀 후보」 가 기간 설정과 달리 최근 며칠의 기록만 보고 정해진다 | 기록이 늘어 스캔 시간이 쓰기 불편해지면 |
| 반영 | 스캐너는 `"Skill"` 이 없는 줄은 JSON 으로 풀지 않고, 명령 정규식은 `<command-name>` 이 있는 줄에만 돌린다 | 읽는 파일이 늘어난 만큼 시간을 줄인다. 집계 결과는 그대로다 | 세션 기록이 도구 이름을 다르게 적게 되면 |
| 반영 | 문서 (`README.md` · `SKILL.md` · `references/analysis.md` · `references/config.md`) · `plugin.json` · `marketplace.json` 0.5.0 · 시험 (`testUsageNoFileLimit` — 파일 201개를 기본값 · `--usage-max-files 0` · 설정 `usage_max_files: 0` 으로 모두 세는지) | 버전 · 동작 · 옵션 변경을 같은 회차에 맞춘다 | — |

되돌리는 법: `plugin.json` · `marketplace.json` 을 0.4.0 으로 되돌리고 이 회차의 `usage_scan.py` · `common.sh` · `skillcost.sh` · `analyze.sh` · 문서 · 시험 변경을 되돌린다.

## 2027-01-01 — 토큰을 어디에 쓰는지 원인별로 잰다 (0.6.0)

자료: 사용자 요청 (2027-01-01) 과 같은 날 한 장비의 최근 7일 세션 기록 실측. `--usage` 는 스킬 호출 횟수만 세고 서브에이전트 기록을 빼서, 토큰이 어디에 쓰이는지 답하지 못했다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `analyze --tokens` · `--tokens-days N` (기본 7일) 과 새 스캐너 `token_scan.py` · `lib/tokenusage.sh`. `plan.json` 에 `tokenUsage` 를 더하고 `version: 1` 과 기존 키는 그대로 둔다 | 비중을 세션 종류 · 모델 · 대화 크기 · 날짜 · 쓰기 원인으로 나눠야 고칠 곳이 정해진다. 실측에서 서브에이전트가 42.5% 라 빼면 결론이 달라진다 | 세션 기록의 usage 형식이나 `subagents/` 자리가 바뀌면 |
| 반영 | `--usage` 에 합치지 않고 별도 선택지로 둔다. `analyze` 전용이고 설정 파일 키도 두지 않는다 | `--usage` 는 장비의 주간 점검이 부른다. 합치면 읽는 양이 늘고 (서브에이전트 기록 포함) `claude` 실행 두 번이 끼어들며, 그 실패가 주간 점검에 번진다. 기간 기본값도 다르다 (30일 / 7일) | 주간 점검에서도 사용량 추이를 보기로 하면 |
| 반영 | 한 응답은 `message.id` 로 한 번만 세고, 기본 기간은 7일, 날짜별 비중과 가장 많이 쓴 날의 비중을 함께 낸다 | 한 응답이 여러 줄로 적히며 usage 가 되풀이된다. 24시간 표본은 7일의 1.4% 뿐이라 결론이 뒤집혔다 | — |
| 반영 | 가중치는 API 단가 비율의 어림으로 두고 보고서에 한계를 적는다 | 구독 한도의 계산식은 공개돼 있지 않다. 원인 사이의 크기를 견주는 데는 비율이면 된다 | 단가 비율이 바뀌거나 한도 계산식이 공개되면 → 비율이 모델마다 다른 것을 놓쳤다. 0.7.0 에서 정정 |
| 반영 | 시작 항목은 `claude -p "/context" --no-session-persistence` 로 재고, 못 재면 확인 불가로 두고 계속한다. 경로는 파일 이름만 남긴다 | 모델을 부르지 않고 파일 · 스킬별 토큰이 나온다 (약 4초). 세션 시작 훅은 평소처럼 돈다 | `/context` 의 표 모양이 바뀌면 |
| 반영 | 시작 항목과 동시에 `claude -p "/usage"` 를 읽어 `usageReport` (한도 사용률, 24시간 · 7일의 권고와 비율) 에 담는다. 아는 줄만 담고 모르는 줄은 수를 세며, 못 읽으면 확인 불가로 두고 계속한다. 계정 안내 · 표준 오류는 버리고 권고의 경로는 파일 이름만 남긴다 | 사용자가 붙여 넣지 않아도 한도와 권고를 본다. 모델을 부르지 않는다. 사람이 읽는 글이라 형식이 예고 없이 바뀔 수 있다 | `unparsedLines` 가 0 이 아니거나 기계가 읽는 출력이 공식으로 나오면 |
| 보류 | 자동 요약 시점을 바꿨을 때의 증감을 스크립트가 계산하는 기능 | 한 번의 재생 계산은 기준 오차가 1~3% 라 작은 차이를 가리지 못한다. 요약 횟수와 직전 · 직후 크기만 낸다 | 요약 시점을 바꾸자는 제안이 다시 나오면 |

실행 확인: 실제 기록 파일 416개 (2.8GB) 에서 스캐너만 약 6초, `analyze --tokens` 전체 약 18초. 비중은 메인 54.8 · 서브에이전트 42.6 · SDK 2.6% 로 따로 만든 시제품과 같았다.

eval 은 더하지 않는다 — 스크립트 집계라 `tests/run.sh` 의 `testTokenUsage` · `testTokenUsageFallbacks` · `testTokenUsageReport` 가 손으로 계산한 값으로 지킨다 (중복 · 서브에이전트 · 쓰기 분류 · 기간 · 깨진 줄 · 기록 없음 · 경로 미출력 · `/usage` 의 정상 · 한도 없음 · 형식 바뀜 · 실패).

되돌리는 법: `plugin.json` · `marketplace.json` 을 0.5.0 으로 되돌리고 이 회차의 `token_scan.py` · `tokenusage.sh` 와 그것을 부르는 줄 · 문서 · 시험을 되돌린다.

## 2027-01-01 — 정정: 캐시 읽기 비율을 모델별로 적용한다 (0.7.0)

자료: 공식 단가표 https://platform.claude.com/docs/en/about-claude/pricing (2027-01-01 확인) 과 한 장비의 최근 7일 기록. 0.6.0 은 모든 모델의 캐시 읽기를 입력의 0.1배로 계산했는데, 단가표에서는 모델마다 0.025 · 0.05 · 0.1배로 다르다. 5분 쓰기 1.25 · 1시간 쓰기 2 · 출력 5 는 표의 모든 모델이 같다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | 캐시 읽기만 모델별 비율로 계산한다. 비율 · 출처 · 확인한 날짜는 `token_scan.py` 한 곳에 두고 보고서에도 적는다. 매번 실리는 1,000토큰의 비중도 같은 비율을 쓴다 | 가장 많이 쓴 모델의 읽기가 0.05배라 캐시 읽기 비중이 부풀려졌다 | 새 모델이 나오거나 단가가 바뀌면 |
| 반영 | 단가표에 없는 모델은 캐시 읽기를 0.1배로 계산하고 요청 수와 이름을 드러낸다 (`defaultWeightRequests` · `defaultWeightModels`). 이름은 버전까지 정확히 맞을 때만 표의 값을 쓴다 | 새 버전을 비슷한 이름의 비율로 계산하면 이번 오류가 조용히 되풀이된다 | `defaultWeightRequests` 가 0 이 아니면 표를 갱신한다 |
| 유지 | 모델 사이의 단가 차이는 넣지 않고 그렇게 안내한다 | 넣으면 비중이 청구액이나 모델을 바꿨을 때의 절감률로 읽히기 쉽고, 프롬프트 길이에 따라 단가가 바뀌는 모델까지 따로 다뤄야 한다. 같은 기록에 넣어 봐도 메인 51.0 → 50.6%, 서브에이전트 45.7 → 47.5%, SDK 3.4 → 1.8% 로 결론이 같다 | 단가가 크게 다른 모델을 섞어 쓰는 비중이 커지면 |

같은 기록 (요청 18,159회) 을 두 방식으로 계산한 값:

| 값 | 0.6.0 | 0.7.0 |
|---|---|---|
| 메인 · 서브에이전트 · SDK | 53.9 · 43.4 · 2.7% | 51.0 · 45.7 · 3.4% |
| 캐시 읽기 | 48.7% | 32.0% |
| 새로 붙은 내용 쓰기 | 19.7% | 26.1% |
| 요약 뒤 다시 쓰기 | 9.9% | 13.1% |
| 출력 | 13.2% | 17.5% |
| 200k 이상 대화 | 71.8% | 66.5% |
| 매번 실리는 1,000토큰 | 0.336% | 0.323% |

순위와 결론은 대체로 그대로다. 다만 캐시 읽기의 몫이 줄고 쓰기 · 출력의 몫이 커져, 요약을 더 자주 하게 만드는 처방은 전보다 더 불리하다. 이 회차보다 앞에 적힌 비중은 0.6.0 방식의 값이라 새 값과 바로 견주지 않는다.

eval 은 더하지 않는다 — 집계 계산이라 `tests/run.sh` 의 `testTokenUsageModelWeights` 가 손으로 계산한 값으로 지킨다 (모델별 비율 · 날짜가 붙은 모델 이름 · 표에 없는 새 버전 · 보고서 안내).

되돌리는 법: `plugin.json` · `marketplace.json` 을 0.6.0 으로 되돌리고 이 회차의 `token_scan.py` · `tokenusage.sh` · 문서 · 시험 변경을 되돌린다.
