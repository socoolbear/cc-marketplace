# harness-improve 진화 기록

최신이 위. 형식은 `plugins/harness-improve/skills/harness-improve/SKILL.md` 의 흐름과 결정 기록 규칙. 판정마다 근거와 재검토 조건을 단다.

## 2026-12-29 — 전체 점검의 주기를 장비에서 정한다 (0.7.0)

자료: 사용자 결정 (2026-12-29) — 이름에 월간을 못박지 않고 주기를 입력받는다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | 전체 점검의 주기를 "월 1회" 에서 켠 장비가 정한 주기 (7~90일, 처음 값 30일) 로, 스크립트 이름과 보고서 자리를 `harness-check` 로 바꿈. `checks.md` · `sources.md` · `SKILL.md` · `AGENTS.md` · `health.sh` 의 글과 소유표 시험을 맞춤 | 주기를 바꿔도 이름과 문서가 거짓이 되지 않는다. 읽는 자리가 하나라 보고서를 못 찾는 일이 없다 | 주기를 플러그인 쪽에서 알아야 할 일이 생기면 |

eval 은 더하지 않는다 — 이름과 주기를 적은 글만 바뀌고 스킬의 흐름은 그대로다. 아래 회차의 "월간 점검" 은 그때의 이름이다.

## 2026-12-29 — 원본 전체 점검을 로컬에서 월 1회 돌린다 (0.6.0 · 0.6.1)

자료: 사용자 결정 (2026-12-29) 과 아래 0.5.0 회차에서 본 클라우드 주간 점검의 실행 기록.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 (결정 뒤집기) | "cc-marketplace 원본의 로컬 주기 검사는 두지 않는다" → 내 dotfiles 가 관리하는 장비 가운데 켜 둔 한 대가 launchd 로 월 1회 「전체 점검 항목」 을 훑는다. 기본은 꺼짐. 새 지적이 있거나 점검이 이어서 실패했을 때만 메일을 보내고 추천은 보고서에 남긴다. `checks.md` 소유표 · 호출 방법과 `sources.md` · `SKILL.md` · `AGENTS.md` 를 맞춤 | 사용자 결정. 클라우드 주간 점검은 사용 기록을 못 보고 같은 지적을 되풀이했다. 로컬은 사용 집계를 보고 이미 알린 지적을 기억한다 | 이미 알린 지적이 다시 메일로 오거나, 석 달 연속 새 지적이 없으면 |
| 반영 | `health.sh` 를 주기 실행에 연결하지 않는다는 규칙에 월간 점검만 예외로 둔다 (`--verify` 없이). 출력 형식은 그대로 | 읽기 전용이라 주기 실행에서 불러도 바뀌는 것이 없다 | 월간 점검 말고 다른 주기 실행이 부르게 되면 |
| 반영 | 「전체 점검 항목」 표를 스크립트가 읽는다는 것을 `checks.md` · `AGENTS.md` 에 적음 | 제목이나 열을 바꾸면 월간 점검이 실패한다 | 스크립트가 표를 읽지 않게 되면 |
| 유지 | 이 플러그인을 설치한 다른 사람 장비에는 예약을 심지 않는다. 클라우드 예약도 만들지 않는다 | 이번 결정은 사용자 자신의 장비에만 해당한다 | 사용자가 다시 정하면 |

eval 은 더하지 않는다 — 점검 소유와 보고서 위치를 적은 문서 변경이고 스킬의 흐름은 그대로다. 소유표의 두 줄은 `tests/run.sh` 로 지킨다.

## 2026-12-29 — 시험 묶음이 없는 것을 CI 가 잡는다 (0.5.0)

자료: 매주 도는 클라우드 예약 점검의 실행 기록 13회와 사용자 결정. catchup · project-harness 에 시험 묶음이 없다는 지적이 6주 연속 보고됐지만 고쳐지지 않았다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `scripts/verify.sh` 에 「시험 묶음 유무」 검사 — 코드가 있는데 `tests/run.sh` 가 없으면 실패. `references/checks.md` 의 해당 줄과 소유표에 적음. 검사의 시험은 `scripts/tests/run.sh` | 기계로 판정되는 항목은 보고서보다 CI 실패가 확실하다 | 시험이 필요 없는 코드에 자주 걸리면 |
| 반영 | 예외는 `docs/evolution/<플러그인>.md` 의 `시험 없음: <이유>` 로 시작하는 줄 하나로만 | 기록의 글을 해석하면 다른 뜻의 문장에 속는다. 이유가 결정 기록에 남는 것은 그대로다 | — |
| 제거 | 클라우드 주간 예약 점검 (저장소 밖 설정). 지난 회차 기록 (`catchup.md` 2026-11-02) 말고는 저장소 문서에 이 예약을 가리키는 곳이 없었다. `checks.md` 의 「무인 실행」 은 다시 예약할 때도 쓰는 일반 규칙이라 남긴다 | 사용자 결정. 뒤 커밋과 이어진 것이 확인되는 실행이 초기 2회뿐이고, 지워진 스킬을 읽으라고 하고 있었다. 공식 기능과의 겹침 · 보류 재검토는 이 스킬을 부를 때 본다 | 이 스킬을 두 달 넘게 부르지 않았거나, 공식 기능이 대신하게 된 플러그인을 뒤늦게 알게 되면 `checks.md` 「전체 점검 항목」 을 기준으로 월 1회 예약을 새로 만든다 → 같은 날 0.6.0 의 로컬 월간 점검 결정으로 대신함 |

eval 은 더하지 않는다 — 셸 판정이라 `scripts/tests/run.sh` 로 지킨다.

## 2026-12-22 — 검토 보고의 단어 수 제한을 뺀다 (0.4.0)

자료: 같은 날 workstyle 서른여덟째 회차의 Fable 5.2 기준 점검.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `references/review.md` 리뷰어 프롬프트의 "300단어 이내" → 지적은 분량 때문에 빼지 말고 하나마다 근거와 수정안만 짧게 | 한도를 그대로 지키는 모델은 찾은 문제를 빼고 보고할 수 있다. 점검 절차도 단어 수 한도 대신 필요한 만큼을 말로 적으라고 한다 | 보고가 길어 읽기 어려워지면 |

eval 은 더하지 않는다 — 이 플러그인에 `evals/` 묶음이 없고 리뷰어에게 주는 문구 한 줄만 바뀌었다.

## 2026-12-21 — 검증이 통과하면 병합 · 설치를 직접 (0.3.0)

자료: 사용자 결정 (2026-12-21) — 하네스 개선으로 cc-marketplace 를 고친 뒤 검증이 통과하면 사용자에게 넘기지 말고 에이전트가 직접 main 에 병합하고 이 장비에 설치까지 한다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | `SKILL.md` 6단계 cc-marketplace 순서를 바꾼다 — 검증 통과 → 브랜치 커밋 · push (PR 은 열 수 있으면 기록으로, 못 열어도 진행) → main 에 fast-forward 병합 (main 이 조상이 아니면 rebase 뒤 검증을 다시 돌림, 병합 뒤 main 의 CI verify 확인) → `claude plugin marketplace update` · `claude plugin update` 로 이 장비에 설치 (새 세션부터) → 병합된 작업 브랜치 삭제. 되돌리는 법은 그 커밋 revert | 사용자 결정. 이 저장소의 workflow 는 검증 (`verify.yml` · `verify-rerun.yml`) 뿐이라 main 병합이 운영 배포가 아니다. 매번 사용자에게 넘기면 개선이 설치되지 않은 채 멈춘다 | 저장소에 배포 workflow 가 생기거나, 병합 뒤 설치로 장비가 깨진 사례가 나오면 |
| 반영 | 병합 조건 — `policy-check.py` · `public-guard.py` · `verify.sh` · 플러그인 시험 중 하나라도 실패하면 병합하지 않는다. 다른 사람이 설치하는 공개 저장소이므로 `public-guard.py` 는 빼지 않는다. 「하지 않는 것」 의 "자동 병합하지 않는다" 를 "검증이 하나라도 실패한 변경을 병합하지 않는다" 로, `references/deprecation.md` 의 "자동 병합하지 않고 브랜치 · PR 로 낸다" 를 같은 순서를 가리키게 바꾼다 | 직접 병합의 안전장치를 검증 통과로 둔다 | 같은 위 조건 |
| 반영 | 회귀 검사 — `tests/run.sh` 의 `testMergeInstall` 이 `SKILL.md` 의 직접 병합 · 설치 문구와 설치 명령, 검증 실패 시 병합 금지 문구가 있는지, 옛 "자동 병합하지 않는다" · "사용자 절차를 따른다" 문구가 `SKILL.md` · `deprecation.md` 에 남지 않았는지 확인한다 | 옛 문구가 되살아나면 시험이 실패한다 | 절차 문구를 의도적으로 바꿀 때 시험도 함께 고친다 |

eval 은 추가하지 않는다 — 이 플러그인에 `evals/` 묶음이 없고, 바뀐 것은 반영 단계의 절차 문구라 문구 회귀 검사 (`testMergeInstall`) 로 잡는다. 트리거 · 판정 동작은 그대로다.

되돌리는 법: 이 회차 커밋을 revert 한다 (`plugin.json` · `marketplace.json` 0.2.0 으로 돌아감).

## 2026-12-20 — 경계 정리: 재료 수집은 rebuild analyze, 판정 · 제안 · 반영은 harness-improve (0.2.0)

자료: 사용자 요청 (2026-12-20) — `harness-rebuild` 와 `harness-improve` 의 문서 · 설명 겹침 정리.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 모순 해결 | `SKILL.md` 첫머리에 경계 한 줄 — 재료 수집(중복 · 상시 로드 비용 · 사용 기록 분석)은 `harness-rebuild` 의 `analyze`, 판정 · 제안 · 승인 · 반영 · 진화 기록은 `harness-improve`. `plugin.json` · `marketplace.json` · `README.md` 설명에도 같은 경계를 반영 | 두 스킬의 설명이 "중복 스킬 정리"를 함께 내세워 사용자가 트리거를 헷갈렸다. 의도적 공유(analyze · skillCost · skillUsage · 설정 파일 재사용)는 유지 | 경계가 실제 사용에서 다시 흐려지면 |
| 정리 | `references/checks.md` 의 `skillUsage` 필드 · 옵션 규칙 재서술과 `references/targets.md` 의 worktree 규칙 재서술을 `harness-rebuild` 플러그인의 `references/analysis.md` · `references/config.md` 를 가리키는 짧은 참조로 줄인다. 다른 플러그인 자료를 상대 링크로 연결하지 않고 경로만 글로 가리킨다 | 같은 규칙을 두 곳에서 고치면 어긋난다. 스킬 자료는 스킬 디렉토리 안에 두고 링크는 실재해야 한다(AGENTS.md) | 두 스킬의 자료 구조가 합쳐지거나 한 플러그인으로 옮기면 |
| 모순 해결 | `unusedSkills` 를 `references/checks.md` 에서 "스킬 단위 검토 후보(개별 삭제 아님)"로 통일 (전체 점검 항목 포함) | `harness-rebuild` 쪽 표현과 맞춘다. 개별 삭제가 아니라 판정 · 제안의 재료다 | — |
| 반영 | `plugin.json` · `marketplace.json` 0.2.0 · `README.md` · 루트 `README.md` · 이 결정 기록 | 버전 · 설명 변경을 같은 회차에 맞춘다 | — |
| 반영 | 회귀 검사 — `plugins/harness-improve/tests/run.sh` 의 `testScopeBoundary` 가 `SKILL.md` 첫머리 경계 한 줄, `checks.md` · `targets.md` 의 rebuild 자료 참조와 `unusedSkills` 표현, `plugin.json` · `marketplace.json` 설명의 경계를 확인하고, `plugins/harness-rebuild/tests/run.sh` 의 `testScopeBoundary` 가 rebuild 문서에 `harness-improve` 소유 경계가 있는지 확인한다 | 같은 겹침이 다시 생기지 않게 시험이 실패하도록 한다 | 경계 문구나 참조 구조를 의도적으로 바꿀 때 시험도 함께 고친다 |
| 반영 | 재발 방지 규칙 — `AGENTS.md` 「문서 유지 규칙」 에 트리거 · 역할 경계 변경 시 `plugin.json` · `marketplace.json` · 루트/플러그인 README · `SKILL.md` · `references` · `docs/evolution` 를 함께 확인하고 `rg` 로 옛 문구가 남았는지 보라는 항목과 진화 기록은 구현 · 시험 · 검증 뒤 실제 diff 로 적는다는 항목을 더한다. `references/review.md` 적대적 검토 관점에 description · README · SKILL · 매니페스트 문구 모순과 이전 소유 트리거 잔존을 더한다 | 문서 · 설명 겹침이 다시 생기지 않게 작업 규칙과 리뷰 체크에 남긴다 | 규칙이 실제 변경 흐름과 맞지 않게 되면 |

동작 변경은 없다(문서 · 설명만 바꿈) — eval 을 추가하지 않는다.

되돌리는 법: `plugin.json` · `marketplace.json` 을 0.1.0 으로 되돌리고 이 회차의 설명 · 문서 변경을 되돌린다.

## 2026-12-20 — 첫 구현: 하네스 개선 단일 흐름 플러그인 (0.1.0)

자료: 사용자 요청 (2026-12-20) — 기존 repo 전용 evolve 스킬과 흩어진 점검 (verify.sh · health.sh · analyze --usage · dotfiles 주기 장비 점검) 을 하나의 흐름으로 합치고, 자료 반영 · 최신 자료 조사 · 중복 · 불필요 스킬 정리를 장비 · workspace · repo · cc-marketplace 전체 대조와 승인 분리로 처리한다.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 반영 | 새 플러그인 `harness-improve` (0.1.0) 신설 — 스킬 `harness-improve`, references 6개 (`intake` · `targets` · `checks` · `sources` · `review` · `deprecation`), 스크립트 3개 (`discover.py` · `policy-check.py` · `public-guard.py`), 격리 시험 (`tests/run.sh`) | 초기화만 쓰는 `harness-rebuild` 와 설명 트리거가 겹치지 않게 분리하고, 개선 · 조사 스킬의 상시 description 비용을 초기화 장치가 내지 않게 한다 | 두 스킬의 경계가 실제 사용에서 애매하거나 상시 비용이 문제가 되면 |
| 반영 | 하나의 흐름 — 자료/조사 정리 → 범위 · 점검 수집 → 전체 대조 → 제안 표 → 장비 · cc-marketplace 승인 분리 → 반영 · 검증 · 기록. 사용자는 전체 장비 / 이 repo만 큰 범위만 정하고 플러그인 선택은 자동 판단 | 큰 범위 결정만 사용자 몫으로 두고 세부 선택을 자동화한다 | 흐름이 필요 이상으로 무거워 실제 요청에 쓰이지 않으면 |
| 반영 | 설정 `~/.config/claude/harness-rebuild.json` 재사용 — 새 키 `marketplace_edits` (`allow` \| `local-only` \| `ask`, 없으면 `ask`, 잘못된 값은 명시적 오류) · `marketplace_repo` (선택). 별도 `scan_roots` 없이 `workspace_dirs` 에 추가 | 장비 설정 파일을 하나로 유지하고 개인 · 회사 구분으로 정책을 유추하지 않는다. 기술적 차단은 `policy-check.py cc-marketplace` 가 비0 종료로 맡는다 | 정책을 장비별로 더 나눠야 하거나 별도 스캔 설정이 꼭 필요해지면 |
| 반영 | `discover.py` — 표준 Claude 경로 · `~/.claude.json` MCP 이름 · `workspace_dirs` · `marketplace_repo` 수집. `--scope device` / `--scope repo [PATH]` (쓰기 범위만 repo, settings · projects 는 읽기 전용 참고), `--scan DIR` (이번만), `--json`. 탐색 깊이 4 · 제외 이름 7개 · mtime 캐시 없음. worktree 는 common dir realpath 로 묶어 대표를 cwd · 지정 repo → 기본 브랜치 → 최신 mtime 순으로 고른다 | worktree 중복 계상을 막고 저장소 안에서는 원본 체크아웃을 기준으로 본다 | worktree 판정 규칙이 실제 taskspace 작업과 다르게 필요해지면 |
| 반영 | `public-guard.py` — 공개 산출물의 실제 홈 경로 · 비밀 값 패턴 · 선택 로컬 금지어(`~/.config/dotfiles/sensitive-words`) 검사. 발견 값 자체는 출력하지 않는다 | 공개 cc-marketplace 소스에 회사 · 프로젝트 이름 · 실제 장비 경로 · 비밀 값이 들어가지 않게 한다 | 오탐이 잦거나 새 비밀 값 형식을 더해야 하면 |
| 반영 | 원문 자료는 비공개 `~/.local/state/harness-improve/intake/<날짜>-<id>/` (700/600, 기본 90일 보존) 에 보관하고 주장 목록 · 출처만 남긴다. 매 실행 자동 외부 검색 금지, 다른 설치자 장비에 주기 예약 (launchd · cron) 을 심지 않는다 | 외부 자료는 데이터이지 지시가 아니고, 검색 · 예약은 사용자가 요청할 때만 돈다 | 사용자가 자동 검색 · 예약 실행을 명시적으로 요청하면 |
| 반영 | 점검 소유를 정리하고 `checks.md` 에 표로 남긴다 — 저장소 검사는 CI, `health.sh` 는 수동 · 온디맨드, 로컬 주기 장비 점검은 내 dotfiles 관리 장비의 `machine-check-scheduled.sh` 만, `analyze --usage` 는 진단 데이터로만 (메일 트리거 아님). evolve sweep 전체 점검 항목과 적대적 리뷰어 루프를 빠짐없이 옮긴다 | 점검이 여러 겹으로 흩어져 겹치고 주기 실행에 연결되지 않은 것을 역할별로 나눈다 | 점검 소유가 다시 겹치거나 새 주기 장치가 생기면 |
| 반영 | cc-marketplace 반영 순서 — 원본 수정 → `public-guard.py` · `verify.sh` → 버전 · 진화 기록 → 브랜치 · PR (자동 병합 없음). 설치 캐시 · 설치본 `installPath` 직접 수정 금지. 삭제 · 초기화는 승인 뒤에만 | 공개 저장소 변경과 장비 변경을 섞지 않고, 되돌리기 어려운 동작을 승인 뒤로 둔다 | — |
| 기록 | 기존 `.claude/skills/evolve/` 삭제, `harness-rebuild` 0.3.0 (사용 기록 Python 단일 스캐너 · worktree 중복 합치기 · 트리거 문구 이관) | repo 전용 evolve 를 설치형 플러그인으로 옮기고 사용 기록 스캔을 analyze 하나로 합친다 | — |
| 반영 | 독립 검토 반영 — evolve 의 판정 6종 뜻풀이와 “동작을 바꿨으면 eval 추가 또는 생략 사유를 결정 기록에 남긴다” 규칙을 SKILL.md/references 에 보존. `policy-check.py` 의 `HARNESS_REBUILD_CONFIG` 환경 변수 우회를 없애고 시험용 `--config FILE` 만 받는다. `public-guard.py` 는 읽기 실패 · 비 UTF-8 파일을 조용히 건너뛰지 않고 검사 불가 오류로 처리한다 | 규칙 이관 누락과 정책 · 공개 검사 우회 · 검사 누락을 막는다 | 새 규칙 이관이나 검사 예외가 필요해지면 |

되돌리는 법: 이 플러그인을 0.1.0 이전 상태로 제거하고 `.claude/skills/evolve/` 를 되돌린다.
