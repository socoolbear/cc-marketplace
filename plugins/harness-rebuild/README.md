# harness-rebuild

하네스 초기화 · 재구성 · 백업 분석 · 중복 스킬 정리 · 필요한 것만 재설치를 한 줄 명령으로 하는 플러그인입니다.

설정과 설치 산출물을 백업한 뒤 Claude Code 를 최초 설치 상태로 되돌리고, 백업을 분석해 중복 스킬 (사용자 · workspace · 설치 플러그인 · 캐시 · 마켓플레이스 사본), 불필요한 플러그인 · 마켓플레이스, 고아 캐시, MCP 를 찾아 원하는 상태만 반영합니다. 자격증명과 세션 데이터는 보존합니다.

| 진입점 | 하는 일 |
|---|---|
| `skills/harness-rebuild/scripts/harness-rebuild.sh analyze [--config FILE] [--json] [--archive FILE]` | 현재 또는 백업 상태를 분석해 `report.md` · `plan.json` 을 상태 폴더에 쓴다. 변경 없음 |
| `skills/harness-rebuild/scripts/harness-rebuild.sh backup [--config FILE]` | 설정 · 설치 산출물 · 스킬 · MCP 를 archive 로 만든다 (폴더 700 · 파일 600) |
| `skills/harness-rebuild/scripts/harness-rebuild.sh apply [--config FILE] [--dry-run] [--yes] [--archive FILE]` | 백업 → 초기화 → 분석 → 반영 → 검증 → 보고서 · 되돌리기 안내 |
| `skills/harness-rebuild/scripts/harness-rebuild.sh rollback ARCHIVE [--config FILE] [--dry-run] [--yes]` | archive 에서 설정 · 스킬 · MCP · 설치기록을 되돌리고 sync 로 링크를 다시 만든다 |
| `/harness-rebuild:harness-rebuild` | 위 명령을 안전 규칙과 함께 안내하는 스킬 |

장비 설정은 `${HARNESS_REBUILD_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json}` 입니다. 스키마는 [skills/harness-rebuild/references/config.md](skills/harness-rebuild/references/config.md), 분석 · 중복 판정 규칙은 [skills/harness-rebuild/references/analysis.md](skills/harness-rebuild/references/analysis.md) 에 있습니다.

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

격리 HOME · 가짜 `claude` / `make` / `git` · 실패하는 가짜 `tar` 로 백업 · 초기화 · 분석 · dry-run · apply · rollback · 자기 복사본 실행 · 실패 처리를 시험합니다.
