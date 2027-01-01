# harness-rebuild 설정 · 경로

## 환경 변수와 경로

| 이름 | 기본값 | 뜻 |
|---|---|---|
| `CLAUDE_CONFIG_DIR` | `$HOME/.claude` | Claude 설정 폴더 (`CLAUDE_DIR`) |
| `HARNESS_REBUILD_CONFIG` | `${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json` | 장비 설정 파일 |
| `XDG_CONFIG_HOME` | `$HOME/.config` | 장비 비공개 설정 폴더 (`$XDG_CONFIG_HOME/claude`) |
| `HARNESS_REBUILD_STATE_DIR` | `$HOME/.local/state/harness-rebuild` | report · plan · apply/rollback 보고서 |
| `HARNESS_REBUILD_BACKUP_DIR` | `$HOME/backup_dotfiles` | 백업 archive 폴더 (폴더 700 · 파일 600) |
| `HARNESS_REBUILD_HOST` | `hostname -s` | archive 이름의 장비 이름 |
| `CLAUDE_JSON` | `$HOME/.claude.json` | 사용자 범위 MCP · 로그인 데이터 |

`CLAUDE_CONFIG_DIR`, `HARNESS_REBUILD_STATE_DIR`, `HARNESS_REBUILD_BACKUP_DIR` 를 바꾸면 시험용 격리 HOME 에서 돌릴 수 있다.

## 장비 설정 스키마

`${HARNESS_REBUILD_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/claude/harness-rebuild.json}` (없으면 모두 기본값):

```json
{
  "dotfiles_dir": "~/.dotfiles",
  "sync_command": "make -C {dotfiles_dir} sync",
  "workspace_dirs": ["~/workspace-root"],
  "keep_plugins": ["plugin-id@marketplace"],
  "keep_marketplaces": ["marketplace-name"],
  "keep_skills": ["skill-name", "~/path/to/skills/skill-name"],
  "keep_mcp": ["mcp-server-name"],
  "drop_mcp": ["mcp-server-name"],
  "drop_skills": ["skill-name"],
  "post_apply": "command to run after apply",
  "checks": ["command one", "command two"],
  "usage_scan": false,
  "usage_days": 30,
  "usage_max_files": 0
}
```

| 키 | 기본값 | 설명 |
|---|---|---|
| `dotfiles_dir` | `~/.dotfiles` | 심링크 · `claude/settings.json` 의 원본이 있는 폴더. `~` 확장 |
| `sync_command` | `make -C {dotfiles_dir} sync` | apply · rollback 뒤 실행. `{dotfiles_dir}` 를 `dotfiles_dir` 로 바꾼다. 빈 문자열이거나 dotfiles 폴더가 없으면 건너뛴다 |
| `workspace_dirs` | 없음 (`[]`) | 분석할 workspace 뿌리 배열. 아래 2단계 깊이까지 `.claude/skills/*/SKILL.md` 와 `requires.txt` 를 읽는다. 변형하지 않는다 |
| `keep_plugins` | 없음 | 지킬 플러그인 id (`이름@마켓플레이스`) 배열. 맨이름도 허용 |
| `keep_marketplaces` | 없음 | 지킬 마켓플레이스 이름 배열 |
| `keep_skills` | 없음 | 지킬 스킬 이름 또는 경로 배열. 중복이어도 사용자 사본을 지우지 않는다 |
| `keep_mcp` | 없음 | 있으면 이 MCP 이름만 복원한다 (`drop_mcp` 제외) |
| `drop_mcp` | 없음 | 복원 · 유지하지 않을 MCP 이름 배열 |
| `drop_skills` | 없음 | 사용자 스킬 제거 후보로 정할 이름 · 경로 배열 (`keep` 이 우선) |
| `post_apply` | 없음 | apply 반영 뒤 실행할 선택 명령 |
| `checks` | 없음 (`[]`) | apply 뒤 실행할 점검 명령 배열 |
| `usage_scan` | `false` | `true` 면 analyze · apply 분석에서 최근 세션 기록의 스킬 호출 횟수를 세어 안 씀 후보를 보고한다 (`--usage` 와 같다). apply 기본값은 스캔하지 않는다 |
| `usage_days` | `30` | 사용 기록을 볼 기간(일). `0` 이면 기간 제한 없음. 수정 시각 기준 |
| `usage_max_files` | `0` | 읽을 세션 기록 파일 상한(최근 수정 파일부터). 0 이상 정수, `0` 이면 제한 없음 |

모든 경로 값은 `~` 를 홈으로 펼친다. 공개 저장소에는 장비 경로를 쓰지 않는다 — 장비별 경로는 이 파일에 둔다.

## 선택 명령줄 선택지 (`analyze` · `apply`)

| 선택지 | 기본값 | 설명 |
|---|---|---|
| `--usage` | 꺼짐 | `${CLAUDE_DIR}/projects/*/*.jsonl` 세션 기록 (서브에이전트 제외) 에서 `Skill` 도구 호출과 슬래시 명령을 세어 한 번도 쓰이지 않은 플러그인 · 스킬을 “안 씀 후보”로 보고한다. `skillUsage.invocations` · `invocationTotal` 은 Skill 도구 호출만, `slashInvocations` · `slashInvocationTotal` 은 슬래시 명령만 센다. `skillUsage.plugins[]` 에 플러그인별 스킬 · 슬래시(`plugin:name` · 이름만) · 세션 수 · 훅 · 명령을 남기고 스킬 이름은 디렉터리 이름과 frontmatter `name` 을 둘 다 인정한다. 훅 · 명령이 있는 플러그인은 플러그인 단위 미사용 후보로 단정하지 않지만, 호출 0 인 스킬은 스킬 단위 검토 후보(개별 삭제 아님)로 `unusedSkills` 에 남긴다. 집계(스킬 이름 · 호출 횟수 · 파일 수)만 저장 · 출력하고 대화 내용 · 세션 경로는 쓰지 않는다. 기록이 없으면 “사용 기록 없음”으로 구분하고 안 씀으로 단정하지 않는다. 보고 · 제안만 하며 자동 삭제하지 않는다. 켰을 때만 Python 3 스캐너를 부른다 |
| `--usage-days N` | 설정 값 또는 `30` | 기간(N일, `0`=제한 없음) |
| `--usage-max-files N` | 설정 값 또는 `0` | 파일 상한(`0` 이면 제한 없음) |
| `--tokens` | 꺼짐 | 서브에이전트를 포함한 세션 기록의 토큰 사용량을 원인별 비중으로 나누고 세션 시작에 실리는 항목과 `/usage` 의 한도 · 권고를 읽는다 (`tokenUsage`). `analyze` 전용이며 `apply` 는 받지 않는다. 설정 파일 키는 없다. 켰을 때만 Python 3 과 `claude` 를 부른다 |
| `--tokens-days N` | `7` | 기간(N일, `0`=제한 없음). 점검을 켜지는 않는다 |

`--usage-days` · `--usage-max-files` 는 상한 · 기간만 바꾸며 스캔을 켜지 않는다 — `--usage` 또는 `usage_scan: true` 가 필요하다. `backup` · `rollback` 은 이 선택지들을 받지 않는다.

## 원하는 상태 입력

장비 설정과 함께 다음 파일을 원하는 상태로 읽는다.

| 입력 | 읽는 것 |
|---|---|
| dotfiles `claude/settings.json` | `enabledPlugins` 의 `true` (단 `@builtin` 제외) · `extraKnownMarketplaces`. 파일이 없으면 현재 `settings.json` 을 쓴다 |
| `${XDG_CONFIG_HOME:-$HOME/.config}/claude/machine.json` | 기존 꼴 `{"enabledPlugins":{...},"extraKnownMarketplaces":{...}}` 를 병합한다 |
| 같은 폴더 `harness-keep` | 한 줄 한 이름, `#` 주석. 플러그인 id · 이름, 마켓플레이스, 스킬 이름, `~/...` 경로를 지킬 목록으로 해석한다 |
| workspace `requires.txt` | `plugin <id> [version] [optional]` 줄. `workspace_dirs` 아래 2단계 깊이까지 찾는다 |
| 현재 설치 기록 | `<설정 폴더>/plugins/installed_plugins.json` · `known_marketplaces.json` |

원하는 플러그인의 마켓플레이스가 선언 · 등록 목록에 없으면 등록 목록에 넣는다. 마켓플레이스 출처는 `extraKnownMarketplaces` · `known_marketplaces.json` 에서 찾고, 없으면 이름을 쓴다.

## archive 구조

archive 는 홈 기준 상대 경로로 담는다 (홈 밖 경로는 `__abs__<절대경로>`).

```
manifest.md
_meta/manifest.json          host · timestamp · settingsLink · settingsExists · includes
_meta/settings.json.link     settings.json 이 심링크일 때 가리키는 대상
_meta/settings.json.content  settings.json 내용 (분석용)
_meta/skill-layers.tsv       백업 시점 플러그인 제공 · 캐시 · 마켓플레이스 사본 스킬 목록
                             (7번째 열: SKILL.md description JSON 문자열 또는 null,
                              8번째 열: frontmatter name — 이전 archive 는 6~7열)
.claude/settings.json
.claude/settings.local.json
.claude.json
.claude/skills/...           skills/synced/ 제외
.claude/agents/... · commands/... · rules/...
.claude/plugins/installed_plugins.json · known_marketplaces.json · data/...
.config/claude/...           비밀 파일 포함 (내용은 출력하지 않음)
```

담지 않는 것: `plugins/cache/` · `projects` · `sessions` · `history.jsonl` · `file-history` · `paste-cache` · `stats-cache.json` · `shell-snapshots` · `tasks` · `teams` · `skills/synced/`. archive 폴더는 700, archive 파일과 내부 파일은 600, 폴더는 700 이다.

## 초기화 보존 범위

`reset` 은 사용자 스킬(`synced/` 제외), `agents/`, `commands/`, `rules/`, `plugins/` 전체, `settings.local.json`, `settings.json`, `~/.claude.json` 의 `.mcpServers` 만 지운다. `projects` · `sessions` · `history.jsonl` · `file-history` · `paste-cache` · `stats-cache.json` · `shell-snapshots` · `tasks` · `teams` · 자격증명 · `~/.claude.json` 의 나머지 키 · `~/.config/claude` 원본 · `skills/synced/` 는 보존한다.
