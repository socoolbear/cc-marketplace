# harness-rebuild

하네스 초기화 · 재구성 · 백업 분석 · 원하는 상태만 재설치를 한 줄 명령으로 하는 플러그인입니다.

설정과 설치 산출물을 백업한 뒤 Claude Code 를 최초 설치 상태로 되돌리고, 백업을 분석해 중복 스킬 (사용자 · workspace · 설치 플러그인 · 캐시 · 마켓플레이스 사본), 불필요한 플러그인 · 마켓플레이스, 고아 캐시, MCP 후보를 보고하고 원하는 상태만 반영합니다. 자격증명과 세션 데이터는 보존합니다.

개선 제안 · 중복 스킬 정리 · 일상 개선은 `harness-improve` 플러그인이 맡습니다. `analyze` 는 중복 · 불필요 후보를 보고만 합니다.

| 진입점 | 하는 일 |
|---|---|
| `skills/harness-rebuild/scripts/harness-rebuild.sh analyze [--config FILE] [--json] [--archive FILE] [--usage] [--usage-days N] [--usage-max-files N] [--tokens] [--tokens-days N]` | 현재 또는 백업 상태를 분석해 `report.md` · `plan.json` 을 상태 폴더에 쓴다. 변경 없음. 켜진 플러그인 · 사용자 · workspace 스킬의 description 크기와 트리거 상태를 점검하고, `--usage` 면 최근 세션 기록에서 안 씀 후보를 제안하고, `--tokens` 면 토큰 사용량을 원인별 비중으로 나눈다 |
| `skills/harness-rebuild/scripts/harness-rebuild.sh backup [--config FILE]` | 설정 · 설치 산출물 · 스킬 · MCP 를 archive 로 만든다 (폴더 700 · 파일 600) |
| `skills/harness-rebuild/scripts/harness-rebuild.sh apply [--config FILE] [--dry-run] [--yes] [--archive FILE] [--usage] [--usage-days N] [--usage-max-files N]` | 백업 → 초기화 → 분석 → 반영 → 검증 → 보고서 · 되돌리기 안내. `--usage` 계열은 분석 보고에만 쓰고 기본은 꺼짐 |
| `skills/harness-rebuild/scripts/harness-rebuild.sh rollback ARCHIVE [--config FILE] [--dry-run] [--yes]` | archive 에서 설정 · 스킬 · MCP · 설치기록을 되돌리고 sync 로 링크를 다시 만든다 |
| `/harness-rebuild:harness-rebuild` | 위 명령을 안전 규칙과 함께 안내하는 스킬 |

장비 설정은 `${HARNESS_REBUILD_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json}` 입니다. 스키마는 [skills/harness-rebuild/references/config.md](skills/harness-rebuild/references/config.md), 분석 · 중복 판정 규칙은 [skills/harness-rebuild/references/analysis.md](skills/harness-rebuild/references/analysis.md) 에 있습니다.

## 스킬 description 점검

- 켜진 플러그인(원하는 목록 · 유지 · 활성 설치)이 제공하는 스킬과 사용자 · workspace 스킬의 `SKILL.md` frontmatter `description` 바이트 크기와 대략 토큰(`ceil(바이트 / 4)` 휴리스틱)을 플러그인별 · 범위별 · 전체로 보고한다. 기존 스킬 계층 대조와 겹치지 않는 `plan.json` 의 `skillCost` · `skillUsage` 필드에 남긴다.
- description 없음 · 짧고 트리거 힌트가 없음 · 다른 스킬과 정규화 description 이 같은 경우를 표시한다. 스킬 문구는 자동으로 고치지 않으며 플러그인 소스나 해당 스킬 문서에서 고친다.
- 플러그인이 제공하는 스킬은 개별 삭제 · 수정 대상으로 잡지 않고 플러그인 유지/제거 제안(규모 · 안 씀 여부 · 트리거 상태 요약)으로만 낸다.
- `--usage` (또는 설정 `usage_scan`)는 `${CLAUDE_DIR}/projects/*/*.jsonl` 세션 기록 (서브에이전트 제외) 에서 Skill 도구 호출과 슬래시 명령을 세어 한 번도 쓰이지 않은 플러그인 · 스킬을 “안 씀 후보”로 보고한다. `skillUsage.invocations` · `invocationTotal` 은 Skill 도구 호출만, `slashInvocations` · `slashInvocationTotal` 은 슬래시 명령만 센다. 플러그인별 스킬 호출 · 슬래시(`plugin:name` / 이름만) · 세션 수 · 훅 · 명령을 `skillUsage.plugins[]` 에 남기고 스킬 이름은 디렉터리 이름과 frontmatter `name` 을 둘 다 인정한다. 훅 · 명령이 있는 플러그인은 플러그인 단위 미사용 후보로 단정하지 않지만, 호출 0 인 스킬은 스킬 단위 검토 후보(개별 삭제 아님)로 `unusedSkills` 에 남긴다. 파일 상한(`--usage-max-files`, 기본 `0` = 제한 없음)과 기간(`--usage-days`, 기본 30일, `0` 이면 제한 없음)을 두고, 읽기 실패 · 기록 없음은 조용히 넘기며 기록이 없으면 “사용 기록 없음”으로 구분해 모든 것을 안 씀으로 단정하지 않는다. 출력 · 보고서에는 스킬 이름과 호출 횟수 집계만 남기고 대화 내용 · 세션 경로는 쓰지 않는다. `--usage` 를 켤 때만 Python 3 스캐너를 부른다. 안 씀 후보는 보고 · 제안만 하고 자동 삭제하지 않으며, `apply` 기본값은 사용 기록을 스캔하지 않는다.

## 토큰 사용량 점검

- `analyze --tokens` 는 최근 7일 (`--tokens-days N`, `0` 이면 제한 없음) 의 세션 기록을 서브에이전트 기록까지 읽어 메인 / 서브에이전트 / SDK · 모델 · 대화 크기 · 날짜 · 원인 (캐시 읽기 · 새로 붙은 내용 쓰기 · 세션 첫 쓰기 · 요약 뒤 다시 쓰기 · 1시간 넘게 쉰 뒤 다시 쓰기 · 출력 등) 별 비중을 낸다. 한 응답이 여러 줄로 적혀도 한 번만 센다.
- 세션 시작에 실리는 지시 · 메모리 파일 · 스킬 · 도구의 크기는 `claude -p "/context" --no-session-persistence` 로 재며 모델을 부르지 않는다. 재지 못하면 확인 불가로 적고 계속한다.
- 한도 사용률과 24시간 · 7일의 권고는 `claude -p "/usage"` 에서 같은 방식으로 읽는다. 계정 정보는 담지 않고 권고에 든 경로는 파일 이름만 남긴다.
- 비중은 모델별 API 단가 비율로 가중한 어림이다 (단가표에 없는 모델은 기본 비율로 계산하고 요청 수를 드러낸다). 모델 사이의 단가 차이와 구독 한도는 반영하지 않는다. 대화 내용 · 세션 경로 · 프로젝트 경로는 내지 않는다.
- 필드와 나누는 규칙은 [skills/harness-rebuild/references/analysis.md](skills/harness-rebuild/references/analysis.md) 의 10절, 숫자로 개선 후보를 고르는 방법은 `harness-improve` 플러그인에 있다.

## 안전 규칙

- 기본 동작은 계획만 보여 주는 `--dry-run` 이다. `apply` · `rollback` 은 삭제 · 복원 목록을 보여 주고 `--yes` 또는 터미널 확인을 거친다.
- 초기화는 `projects` · `sessions` · `history.jsonl` · 자격증명 · `~/.claude.json` 의 나머지 키 · `~/.config/claude` · `skills/synced/` 를 보존한다.
- `~/.claude/settings.json` 이 dotfiles 파일 심링크이면 `claude plugin` 명령이 실파일로 덮지 않게 막고 되돌린다.
- 세션 Bash 도구의 시간 제한 때문에 터미널이나 Claude Code 프롬프트의 `!` 에서 실행한다. 스크립트는 시작할 때 자기 사본을 임시 폴더로 복사해 실행하므로 초기화가 설치 폴더를 지워도 끝까지 돈다.
- 비밀 파일은 백업에 담되 내용을 로그 · 보고서로 출력하지 않는다.

## 시험

```bash
bash tests/run.sh
```

격리 HOME · 가짜 `claude` / `make` / `git` · 실패하는 가짜 `tar` 로 백업 · 초기화 · 분석 · dry-run · apply · rollback · 자기 복사본 실행 · 실패 처리 · 스킬 description 비용 · `--usage` 안 씀 후보 · `--tokens` 토큰 사용량을 시험합니다.
