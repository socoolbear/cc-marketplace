---
name: harness-rebuild
description: "하네스 초기화·재구성·백업 분석·원하는 상태만 재설치. 현재 설정과 설치 산출물을 백업하고 Claude Code 를 최초 설치 상태로 되돌린 뒤, 백업을 분석해 중복 스킬 · 불필요한 플러그인 · 고아 캐시 · MCP 후보를 보고하고 원하는 상태만 반영한다. 사용자가 「하네스 초기화」「하네스 재구성」「처음부터 다시 세팅」「백업 후 필요한 것만 재설치」라고 하면 이 스킬을 사용한다. 개선 제안 · 중복 스킬 정리 · 일상 개선은 harness-improve 가 맡는다."
---

# harness-rebuild — 백업 · 초기화 · 재구성

설정과 설치 산출물을 백업하고, Claude Code 를 최초 설치 상태로 되돌린 뒤, 백업을 분석해 원하는 상태만 다시 설치·복원한다.

**경계**: 초기화 · 재구성 · 백업 분석 · 원하는 상태만 재설치가 이 스킬의 일이다. 개선 제안 · 중복 스킬 정리 · 일상 개선은 `harness-improve` 가 맡는다. `analyze` 는 중복 · 불필요 후보를 보고만 한다.

## 사용법

터미널이나 Claude Code 프롬프트의 `!` 에서 실행한다 — 세션의 Bash 도구는 시간 제한이 있어 초기화 도중 끊길 수 있다.

스크립트: `${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh` (플러그인 안 실제 경로 `skills/harness-rebuild/scripts/harness-rebuild.sh`)

```bash
# 계획만 본다 (변경 없음)
${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh analyze [--config FILE] [--json] [--archive FILE]
                                    [--usage] [--usage-days N] [--usage-max-files N]
                                    [--tokens] [--tokens-days N]

# 설정 · 설치 산출물 · 스킬 · MCP 를 archive 로 백업한다
${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh backup [--config FILE]

# 계획을 보여 주고, --yes 또는 터미널 확인 뒤 백업 → 초기화 → 분석 → 반영한다
${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh apply [--config FILE] [--dry-run] [--yes] [--archive FILE]
                                 [--usage] [--usage-days N] [--usage-max-files N]

# archive 에서 설정 · 스킬 · MCP · 설치기록을 되돌린다
${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh rollback ARCHIVE [--config FILE] [--dry-run] [--yes]
```

- `analyze` 는 `report.md` 와 `plan.json` 을 `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/` 에 쓰고 요약을 출력한다. 아무것도 바꾸지 않는다. 켜진 플러그인 · 사용자 · workspace 스킬의 description 바이트 크기와 대략 토큰(`ceil(바이트 / 4)`), 트리거 누락 · 중복을 보고하고 플러그인 유지/제거 제안을 낸다. 스킬 문구는 고치지 않는다.
- `--usage` 는 최근 세션 기록(`${CLAUDE_DIR}/projects/*/*.jsonl`, 서브에이전트 제외)에서 Skill 도구 호출과 슬래시 명령을 세어 안 씀 후보를 보고한다 (선택 · 기본 꺼짐, 켤 때만 Python 3 스캐너 실행). `skillUsage.invocations` · `invocationTotal` 은 Skill 도구 호출만, `slashInvocations` · `slashInvocationTotal` 은 슬래시 명령만 센다. `skillUsage.plugins[]` 에 플러그인별 스킬 호출 · 슬래시(플러그인:이름 · 이름만) · 세션 수 · 훅 · 명령을 남기고 스킬 이름은 디렉터리 이름과 frontmatter `name` 을 둘 다 인정한다. 훅 · 명령이 있는 플러그인은 플러그인 단위 미사용 후보로 단정하지 않지만, 호출 0 인 스킬은 스킬 단위 검토 후보(개별 삭제 아님)로 `unusedSkills` 에 남는다. `--usage-days N` 은 기간(N일, `0`=제한 없음, 기본 30), `--usage-max-files N` 은 파일 상한(`0`=제한 없음, 기본 0)이다. 기록이 없으면 “사용 기록 없음”으로 구분하고, 출력 · 보고서에는 스킬 이름 · 호출 횟수 집계만 쓴다. 안 씀 후보는 보고 · 제안만 하고 자동 삭제하지 않는다. `apply` 기본값은 스캔하지 않으며 설정 `usage_scan: true` 나 `--usage` 로 켤 수 있다.
- `analyze --tokens` 는 서브에이전트를 포함한 최근 세션 기록 (기본 7일) 에서 토큰 사용량을 메인 / 서브에이전트 / SDK · 모델 · 대화 크기 · 원인별 비중으로 나누고, `claude -p "/context"` 로 세션 시작에 실리는 항목의 크기를 재고, `claude -p "/usage"` 로 한도 사용률과 권고를 읽는다 (선택 · 기본 꺼짐 · `analyze` 전용). `--tokens-days N` 은 기간(N일, `0`=제한 없음)이다. 비중은 모델별 API 단가 비율로 가중한 어림이고 집계만 낸다. 숫자로 개선 후보를 고르는 일은 `harness-improve` 가 맡는다.
- `backup` 은 `${HARNESS_REBUILD_BACKUP_DIR:-$HOME/backup_dotfiles}/harness-rebuild-<host>-<YYYYmmdd-HHMMSS>.tar.gz` 를 만든다 (폴더 700 · 파일 600).
- `apply --dry-run` 은 계획만 보여 주고 백업 · 초기화 · 변경을 하지 않는다. `--yes` 없이 TTY 가 아니면 계획만 출력하고 끝낸다.
- `--archive FILE` 로 이미 만든 백업을 분석 · 복원 입력으로 쓸 수 있다.

장비 설정은 `${HARNESS_REBUILD_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json}` 이고, 스키마는 [references/config.md](references/config.md) 에 있다. 분석 · 중복 판정 규칙은 [references/analysis.md](references/analysis.md) 에 있다.

## 안전 규칙

1. **기본은 계획만** — `apply` · `rollback` 모두 `--dry-run` 으로 먼저 계획을 보여 준다. 삭제 전 목록을 사용자에게 확인시킨 뒤 진행한다.
2. **삭제 전 목록 확인** — 사용자 스킬 제거 후보 · 불필요한 플러그인 · 마켓플레이스 · 고아 캐시 목록을 report.md / plan.json 에서 보여 주고, 보존할 것은 `keep_skills` · `keep_plugins` · `harness-keep` 으로 지킨다. 플러그인 제공 스킬과 워크스페이스 스킬의 이름 충돌은 자동으로 지우지 않고 충돌로만 보고하며 플러그인 단위로 판단한다. 플러그인 제공 스킬은 개별 삭제 · 수정 대상으로 잡지 않고, `--usage` 안 씀 후보와 description 문제도 보고 · 플러그인 단위 제안만 하며 자동 삭제 · 수정하지 않는다.
3. **자격증명 · 세션 데이터 보존** — 초기화는 `projects`, `sessions`, `history.jsonl`, `file-history`, `paste-cache`, `stats-cache.json`, `shell-snapshots`, `tasks`, `teams`, 자격증명, `~/.claude.json` 의 나머지 키, `~/.config/claude` 원본, `skills/synced/` 를 건드리지 않는다. `~/.claude.json` 에서는 `.mcpServers` 만 비운다.
4. **settings.json 심링크 보호** — `~/.claude/settings.json` 이 dotfiles 파일로 가는 심링크일 때 `claude plugin` 명령이 실파일로 덮지 않도록 명령 전후로 링크와 내용을 지키고 되돌린다.
5. **터미널에서 실행** — 세션 Bash 도구의 시간 제한 때문에 끊김 · settings 되돌리기 누락이 생기지 않도록 터미널이나 `!` 에서 실행한다.
6. **자기 복사본으로 실행** — 스크립트는 시작할 때 자신과 `scripts/lib/` 를 임시 폴더로 복사해 그 사본으로 다시 실행한다. 초기화가 설치 폴더를 지워도 끝까지 실행된다.
7. **비밀 값 미출력** — `~/.config/claude/*` 등 비밀 파일은 백업에 담되 그 내용을 로그 · 보고서 · 출력에 쓰지 않는다. 설정 차이는 키 이름만, MCP 는 이름과 해시만 남긴다.

## 산출물

| 경로 | 내용 |
|---|---|
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/report.md` | 분석 보고서 (설정 키 diff · 플러그인 · 스킬 계층 표 · 중복/충돌 · 제거 후보 · 스킬 description 로드 비용 · 안 쓰는 후보 · 토큰 사용량 · 플러그인 단위 제안 · MCP · 복원 후보) |
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/plan.json` | 기계가 읽는 계획 |
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/apply-report.md` | 반영 결과와 되돌리기 안내 |
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/rollback-report.md` | 되돌리기 결과 |
| `${HARNESS_REBUILD_BACKUP_DIR:-$HOME/backup_dotfiles}/harness-rebuild-*.tar.gz` | 백업 archive |

## 되돌리기

`apply` 는 매번 새 archive 를 만든다. 실패하거나 이전 상태로 돌아가려면:

```bash
${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh rollback "<archive 경로>" --dry-run
${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh rollback "<archive 경로>" --yes
```

`rollback` 은 archive 에서 settings · settings.local · 사용자 스킬 · agents/commands/rules · MCP · 설치기록을 되돌리고 설정된 sync 명령으로 링크를 다시 만든다. `skills/synced/` 와 `~/.claude.json` 의 MCP 밖 키는 현재 것을 보존한다.
