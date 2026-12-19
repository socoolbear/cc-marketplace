---
name: harness-rebuild
description: "하네스 초기화·재구성·백업 분석·중복 스킬 정리·필요한 것만 재설치. 현재 설정과 설치 산출물을 백업하고 Claude Code 를 최초 설치 상태로 되돌린 뒤, 백업을 분석해 중복 스킬 · 불필요한 플러그인 · 고아 캐시 · MCP 를 정리하고 원하는 상태만 반영한다. 사용자가 「하네스 초기화」「하네스 재구성」「처음부터 다시 세팅」「백업 후 필요한 것만 재설치」「중복 스킬 정리」라고 하면 이 스킬을 사용한다."
---

# harness-rebuild — 백업 · 초기화 · 재구성

설정과 설치 산출물을 백업하고, Claude Code 를 최초 설치 상태로 되돌린 뒤, 백업을 분석해 필요한 것만 다시 설치·복원한다.

## 사용법

터미널이나 Claude Code 프롬프트의 `!` 에서 실행한다 — 세션의 Bash 도구는 시간 제한이 있어 초기화 도중 끊길 수 있다.

스크립트: `${CLAUDE_PLUGIN_ROOT}/skills/harness-rebuild/scripts/harness-rebuild.sh` (이 SKILL.md 와 같은 디렉토리의 `scripts/harness-rebuild.sh`)

```bash
# 계획만 본다 (변경 없음)
scripts/harness-rebuild.sh analyze [--config FILE] [--json] [--archive FILE]

# 설정 · 설치 산출물 · 스킬 · MCP 를 archive 로 백업한다
scripts/harness-rebuild.sh backup [--config FILE]

# 계획을 보여 주고, --yes 또는 터미널 확인 뒤 백업 → 초기화 → 분석 → 반영한다
scripts/harness-rebuild.sh apply [--config FILE] [--dry-run] [--yes] [--archive FILE]

# archive 에서 설정 · 스킬 · MCP · 설치기록을 되돌린다
scripts/harness-rebuild.sh rollback ARCHIVE [--config FILE] [--dry-run] [--yes]
```

- `analyze` 는 `report.md` 와 `plan.json` 을 `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/` 에 쓰고 요약을 출력한다. 아무것도 바꾸지 않는다.
- `backup` 은 `${HARNESS_REBUILD_BACKUP_DIR:-$HOME/backup_dotfiles}/harness-rebuild-<host>-<YYYYmmdd-HHMMSS>.tar.gz` 를 만든다 (폴더 700 · 파일 600).
- `apply --dry-run` 은 계획만 보여 주고 백업 · 초기화 · 변경을 하지 않는다. `--yes` 없이 TTY 가 아니면 계획만 출력하고 끝낸다.
- `--archive FILE` 로 이미 만든 백업을 분석 · 복원 입력으로 쓸 수 있다.

장비 설정은 `${HARNESS_REBUILD_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json}` 이고, 스키마는 [references/config.md](references/config.md) 에 있다. 분석 · 중복 판정 규칙은 [references/analysis.md](references/analysis.md) 에 있다.

## 안전 규칙

1. **기본은 계획만** — `apply` · `rollback` 모두 `--dry-run` 으로 먼저 계획을 보여 준다. 삭제 전 목록을 사용자에게 확인시킨 뒤 진행한다.
2. **삭제 전 목록 확인** — 사용자 스킬 제거 후보 · 불필요한 플러그인 · 마켓플레이스 · 고아 캐시 목록을 report.md / plan.json 에서 보여 주고, 보존할 것은 `keep_skills` · `keep_plugins` · `harness-keep` 으로 지킨다. 플러그인 제공 스킬과 워크스페이스 스킬의 이름 충돌은 자동으로 지우지 않고 충돌로만 보고하며 플러그인 단위로 판단한다.
3. **자격증명 · 세션 데이터 보존** — 초기화는 `projects`, `sessions`, `history.jsonl`, `file-history`, `paste-cache`, `stats-cache.json`, `shell-snapshots`, `tasks`, `teams`, 자격증명, `~/.claude.json` 의 나머지 키, `~/.config/claude` 원본, `skills/synced/` 를 건드리지 않는다. `~/.claude.json` 에서는 `.mcpServers` 만 비운다.
4. **settings.json 심링크 보호** — `~/.claude/settings.json` 이 dotfiles 파일로 가는 심링크일 때 `claude plugin` 명령이 실파일로 덮지 않도록 명령 전후로 링크와 내용을 지키고 되돌린다.
5. **터미널에서 실행** — 세션 Bash 도구의 시간 제한 때문에 끊김 · settings 되돌리기 누락이 생기지 않도록 터미널이나 `!` 에서 실행한다.
6. **자기 복사본으로 실행** — 스크립트는 시작할 때 자신과 `scripts/lib/` 를 임시 폴더로 복사해 그 사본으로 다시 실행한다. 초기화가 설치 폴더를 지워도 끝까지 실행된다.
7. **비밀 값 미출력** — `~/.config/claude/*` 등 비밀 파일은 백업에 담되 그 내용을 로그 · 보고서 · 출력에 쓰지 않는다. 설정 차이는 키 이름만, MCP 는 이름과 해시만 남긴다.

## 산출물

| 경로 | 내용 |
|---|---|
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/report.md` | 분석 보고서 (설정 키 diff · 플러그인 · 스킬 계층 표 · 중복/충돌 · 정리 후보 · MCP · 복원 후보) |
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/plan.json` | 기계가 읽는 계획 |
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/apply-report.md` | 반영 결과와 되돌리기 안내 |
| `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/rollback-report.md` | 되돌리기 결과 |
| `${HARNESS_REBUILD_BACKUP_DIR:-$HOME/backup_dotfiles}/harness-rebuild-*.tar.gz` | 백업 archive |

## 되돌리기

`apply` 는 매번 새 archive 를 만든다. 실패하거나 이전 상태로 돌아가려면:

```bash
scripts/harness-rebuild.sh rollback "<archive 경로>" --dry-run
scripts/harness-rebuild.sh rollback "<archive 경로>" --yes
```

`rollback` 은 archive 에서 settings · settings.local · 사용자 스킬 · agents/commands/rules · MCP · 설치기록을 되돌리고 설정된 sync 명령으로 링크를 다시 만든다. `skills/synced/` 와 `~/.claude.json` 의 MCP 밖 키는 현재 것을 보존한다.
