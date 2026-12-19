# harness-rebuild 분석 · 중복 판정 규칙

`analyze` 는 현재 상태(또는 `--archive` 로 준 백업)를 모아 `${HARNESS_REBUILD_STATE_DIR:-$HOME/.local/state/harness-rebuild}/report.md` 와 `plan.json` 을 쓴다. 값을 바꾸지 않는다. 비밀 값은 마스킹하고 출력하지 않는다.

## 1. 설정 키 diff

현재 `settings.json` (또는 백업의 것) 과 원하는 설정 (dotfiles `claude/settings.json`, 없으면 현재 파일) 의 JSON 경로를 견준다. 값은 `***` 로 마스킹하고 키 이름 · 타입 · 개수만 `onlyCurrent` · `onlyDesired` · `changedType` 에 남긴다.

## 2. 플러그인 · 마켓플레이스

원하는 상태 입력 (dotfiles `settings.json` · `machine.json` · `workspace requires.txt` · `keep_plugins` · `harness-keep`) 과 현재 · 백업 설치 기록을 견준다. `@builtin` 은 어느 쪽에서도 제외한다.

| 판정 | 조건 |
|---|---|
| `keep` | 원하는 플러그인이 현재 설치되어 있다 (원하는 버전과 다르면 `needsUpdate`) |
| `restore` | 원하는 플러그인이 현재 없지만 백업에 설치 기록이 있다 |
| `install` | 원하는 플러그인이 현재와 백업 모두에 없다 |
| `remove` | 현재 또는 백업에 있으나 원하지 않는다 (`presentIn` 로 어디에 있었는지 표시) |

마켓플레이스도 같다 — `keep` · `register` (원하는데 현재 등록 없음) · `remove`. 원하는 플러그인의 마켓플레이스가 원하는 마켓플레이스 목록에 없어도 자동으로 등록 목록에 들어간다.

## 3. 스킬 전 계층 대조

| 계층 | 찾는 곳 | 출처 표기 |
|---|---|---|
| `user` | `${CLAUDE_DIR}/skills/*/SKILL.md` (`synced/` 제외) | `user` |
| `workspace` | `workspace_dirs` 아래 2단계 깊이의 `.claude/skills/*/SKILL.md` | `workspace:<경로>` |
| `plugin` | 설치 플러그인 `installPath/skills/*/SKILL.md` | `plugin:<id>` |
| `plugin_cache` | `${CLAUDE_DIR}/plugins/cache/*/*/*/skills/*/SKILL.md` | `plugin:<이름>@<마켓>` |
| `marketplace_source` | `${CLAUDE_DIR}/plugins/marketplaces/*/plugins/*/skills/*/SKILL.md` | `marketplace:<마켓>/<플러그인>` |

각 항목은 이름 · 계층 · 출처 · 경로 · 내용 해시 (`SKILL.md` 의 SHA-256) 를 남긴다. `--archive` 분석은 백업의 `_meta/skill-layers.tsv` 와 사용자 스킬 사본을 쓴다.

### 중복 · 충돌 판정

| 조건 | 판정 | 조치 |
|---|---|---|
| `user` 와 `workspace` 에 같은 이름 | `user-workspace` | 사용자 사본을 제거 후보로. `keep_skills` · `harness-keep` 이면 `keep-protected` 로 보존 |
| `user` 와 플러그인 제공 스킬 (`plugin` / 비고아 `plugin_cache`) 에 같은 이름 | `user-plugin` | 사용자 사본을 제거 후보로. keep 이면 보존 |
| `workspace` 와 플러그인 제공 스킬에 같은 이름 | `workspace-plugin` | 자동 삭제 금지 — `conflict-report`. 플러그인 단위로 판단 |
| 서로 다른 플러그인이 같은 이름 스킬을 제공 | `plugin-plugin` | 자동 삭제 금지 — `conflict-report`. 플러그인 단위로 판단 |
| 같은 이름인데 내용 해시가 다름 | 위 판정에 `same-name-diff-content` 태그 | 태그로 표시하고 판정은 위 규칙대로 |

- 같은 플러그인의 `plugin` 행과 `plugin_cache` 행은 같은 제공자로 본다 (서로 충돌 아님).
- `marketplace_source` 는 참고 항목이며 삭제 · 중복 판정에 쓰지 않는다.
- `drop_skills` 에 적은 사용자 스킬은 중복이 아니어도 제거 후보가 된다 (keep 이 우선).
- `synced/` 는 Claude Code 가 관리하므로 계층 수집 · 중복 판정 · 삭제 대상에서 제외한다.

### 고아 캐시

`plugins/cache/<마켓>/<플러그인>/<버전>` 디렉터리가 설치 기록의 어떤 `installPath` 에도 속하지 않으면 `orphan_cache` 로 표시한다. 그 안의 스킬은 `orphan_cache` 상태로 남고 `plan.json` 의 `skills.orphan_cache` · 보고서에 정리 후보로 나온다 (`plugin_cache` 의 `marketplace_source` 사본과 함께).

## 4. MCP (`~/.claude.json` `.mcpServers`)

- `keep_mcp` 와 `harness-keep` 의 서버 이름이 하나라도 있으면 그 목록만 복원한다 (`drop_mcp` 제외). 없으면 `drop_mcp` 만 빼고 모두 복원한다.
- 현재와 백업을 견줘 `keep` · `restore` · `remove` 를 정한다.
- 같은 `command`(인자 포함) 또는 같은 `url` 을 쓰는 다른 이름은 `mcp.duplicates` 에 종류 · 해시 · 이름으로 보고한다. 원문 값은 저장 · 출력하지 않는다.
- apply 는 선택한 서버를 `~/.claude.json` 에 jq 로 병합하며 다른 키와 파일 mode 를 보존한다.

## 5. 백업에만 있는 복원 후보 · 개선 제안

백업 archive 에 있고 현재 없는 `agents/` · `commands/` · `rules/` · 사용자 스킬을 복원 후보 (`restoreCandidates`) 로 모은다. 플러그인이 관리하는 규칙 폴더 (안에 `.managed-by-*` 표시 파일이 있는 폴더) 는 제외한다. 사용자 스킬 중 제거 후보 · `synced/` 는 제외하고, 보호된 `keep-protected` 스킬은 포함한다.

각 후보에는 옮길 자리 제안 (`suggestedPlace`) 을 단다 — 스킬은 workspace `.claude/skills` 또는 마켓플레이스 플러그인, 에이전트 · 명령은 마켓플레이스 플러그인 또는 사용자 폴더, 규칙은 dotfiles 또는 `~/.claude/rules`. 보고서의 「개선 · 옮길 자리 제안」 절에 함께 낸다.

## 6. plan.json 구조

```json
{
  "version": 1,
  "source": "live | archive",
  "archive": null,
  "config": {},
  "desired": {"plugins": [], "marketplaces": [], "keepSkills": [], "dropSkills": [], "keepMcp": [], "dropMcp": []},
  "settingsDiff": {"onlyCurrent": [], "onlyDesired": [], "changedType": [], "valuesMasked": true},
  "plugins": {"keep": [], "install": [], "restore": [], "remove": [], "all": []},
  "marketplaces": {"keep": [], "register": [], "remove": [], "all": []},
  "skills": {
    "entries": [],
    "duplicates": [],
    "remove_user_skills": [],
    "conflicts": [],
    "orphan_cache": [],
    "marketplace_source": [],
    "kept_user_skills": []
  },
  "mcp": {"servers": [], "desired": [], "duplicates": []},
  "restoreCandidates": {"skills": [], "agents": [], "commands": [], "rules": [], "suggestions": []}
}
```

`apply` 는 이 계획을 읽어 마켓플레이스 등록 · 플러그인 설치/업데이트 (`harness-rebuild` 자신은 마지막) · `sync_command` · 선택 복원 · 정리 · 검증을 순서대로 한다.
