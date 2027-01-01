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
| `workspace` | `workspace_dirs` 아래 2단계 깊이의 `.claude/skills/*/SKILL.md`. worktree 는 `git rev-parse --path-format=absolute --git-common-dir` realpath 로 묶어 repo 단위 대표 하나만 쓴다 (대표: cwd → 기본 브랜치 worktree → 최신 mtime). workspace 안에서 찾은 worktree 의 대표가 workspace 밖이어도 그 대표 경로의 스킬을 포함한다 | `workspace:<경로>` |
| `plugin` | 설치 플러그인 `installPath/skills/*/SKILL.md` | `plugin:<id>` |
| `plugin_cache` | `${CLAUDE_DIR}/plugins/cache/*/*/*/skills/*/SKILL.md` | `plugin:<이름>@<마켓>` |
| `marketplace_source` | `${CLAUDE_DIR}/plugins/marketplaces/*/plugins/*/skills/*/SKILL.md` | `marketplace:<마켓>/<플러그인>` |

각 항목은 이름 · 계층 · 출처 · 경로 · 내용 해시 (`SKILL.md` 의 SHA-256) 를 남긴다. `SKILL.md` frontmatter 의 `name` 이 디렉터리 이름과 다르면 `frontmatterName` 필드에도 남긴다 (같으면 같은 값, 없으면 `null`). `--archive` 분석은 백업의 `_meta/skill-layers.tsv` 와 사용자 스킬 사본을 쓴다.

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

## 4. 스킬 description 로드 비용 · 트리거 점검

켜진 플러그인(원하는 플러그인 목록의 `keep` · `install` · `restore`, 그리고 현재 또는 백업 설치 기록에 있는 활성 사용자 범위 플러그인)이 제공하는 스킬과 `user` · `workspace` 계층 스킬의 `SKILL.md` frontmatter `description` 을 잰다. 기존 스킬 5계층 대조(`skills.entries` · 중복 · 충돌 · 고아 캐시) 와 겹치지 않는 `skillCost` 필드에만 남긴다.

- **description 바이트**: frontmatter 의 `description` 값에서 앞뒤 공백과 바깥 따옴표를 벗긴 뒤 UTF-8 바이트 수(`wc -c`). description 이 없거나 비면 `descriptionState: "missing"`, 파일을 읽을 수 없으면 `descriptionState: "unavailable"` (0 바이트로 세지 않음).
- **대략 토큰**: `ceil(descriptionBytes / 4)` (`(bytes + 3) / 4`). 실제 토크나이저와 다를 수 있는 거친 휴리스틱일 뿐이다. 플러그인 · 범위 · 전체 합계는 스킬별 값을 더한 것이다.
- **트리거 힌트**: description 을 소문자로 바꿔 다음 낱말이 하나라도 있으면 있다고 본다 — `use when`, `used when`, `use this`, `use for`, `when `, `when:`, `whenever`, `trigger`, `사용`, `쓴다`, `쓸 때`, `할 때`, `하면`, `경우`.
- **트리거 누락 finding**: description 이 비었으면 `missing-description`. description 은 있으나 **120 바이트 미만이고 트리거 힌트가 없으면** `short-no-trigger`. 이 기준은 보수적인 휴리스틱이며 실제 필요 여부를 단정하지 않는다.
- **description 중복 finding**: 소문자 · 연속 공백 하나로 · 앞뒤 공백 제거로 정규화한 description 이 서로 다른 스킬과 같으면 `duplicate-description` 을 양쪽에 표시하고 상대 스킬의 이름 · 출처만 적는다. description 원문은 `plan.json` · 보고서에 남기지 않는다.
- 스킬 문구는 고치지 않고 보고만 한다. `plan.json` 의 `skillCost.enabledPlugins[].skills[]` · `userSkills` · `workspaceSkills` · `totals` · `descriptionFindings` 와 보고서의 「스킬 description 로드 비용」 절에 낸다.
- 플러그인 skill 후보는 `plugin` 계층을 우선 쓰고, 없으면 비고아 `plugin_cache`, 그래도 없으면 `marketplace_source` 에서 그 플러그인 이름 · 마켓플레이스의 스킬을 찾는다. 같은 플러그인 안의 같은 이름 스킬은 한 번만 센다.
- `--archive` 분석에서 플러그인 스킬 파일은 archive 에 없으므로, 백업 시 `_meta/skill-layers.tsv` 7번째 열에 기록한 description(JSON 문자열 또는 `null`)을 쓴다. 8번째 열은 frontmatter `name` 이다 (이전 archive 는 6~7열이라 `frontmatterName` 이 없다). 7번째 열이 없는 이전 archive 의 항목은 `unavailable` 로 둔다. 사용자 스킬은 archive 사본에서 읽는다.

## 5. 사용 기록 점검 (선택 옵션 `--usage`)

기본은 꺼져 있다. `analyze --usage` 또는 `apply --usage` · `apply --dry-run --usage`, 또는 설정 `usage_scan: true` 로 켠다. `apply` 기본값은 스캔하지 않는다.

- **스캐너**: `skills/harness-rebuild/scripts/usage_scan.py` (Python 3) 가 한 번에 센다. 꺼져 있으면 `python3` · 스캐너를 부르지 않는다.
- **스캔 대상**: `${CLAUDE_DIR}/projects/*/*.jsonl` 세션 기록만 본다. `subagents/*.jsonl` (서브에이전트 기록) 은 제외한다. `--usage-days N` 으로 최근 N일 수정 파일만 본다 (기본 30, `0`=제한 없음, 수정 시각 기준). `--usage-max-files N` 으로 최근 수정 파일부터 N개까지만 읽는다 (기본 `0`=제한 없음 — 기간 안의 파일을 모두 읽고 `maxFiles` 는 `null`. 1 이상을 주었고 파일이 그보다 많으면 `capped: true`). 읽을 수 없거나 권한이 없는 파일은 조용히 건너뛰고 `skippedFiles` 만 센다.
- **호출 추출**: JSON 줄의 assistant 메시지 `content[]` (또는 최상위 `content[]`) 에서 `type: "tool_use"` · `name: "Skill"` 인 항목의 `input.skill` 을 `invocations` 에 센다. 슬래시 명령 (`<command-name>`) 은 따로 `slashInvocations` (`command` · `calls`) 에 센다. 잘못된 줄은 건너뛴다. `invocationTotal` 은 Skill 도구 호출 합계, `slashInvocationTotal` 은 슬래시 명령 합계다.
- **플러그인별 통계**: `skillUsage.plugins[]` 에 `plugin` (플러그인 id), `skillCalls` (Skill 도구 호출), `slashCalls` (슬래시 `plugin:name`), `slashBareCalls` (슬래시 이름만), `sessionCount` (그 플러그인을 한 번 이상 쓴 세션 수), `hasHooks` (`hooks/hooks.json` 존재), `commands` (`commands/*.md` 이름 목록) 를 남긴다. 스킬 호출의 `플러그인:스킬` 접두사는 플러그인 이름 또는 플러그인 id 와 맞추고, 스킬 이름은 디렉터리 이름과 SKILL.md frontmatter `name` 을 **둘 다** 인정한다 (prefixed · 맨이름 호출과 스킬별 `calls` 계산에 공통).
- **기록 없음**: 켰는데 읽은 파일이 0개면 `status: "no-records"` 이고 “사용 기록 없음”으로 표시한다. 이때는 어떤 플러그인 · 스킬도 안 씀으로 단정하지 않고 `unusedPlugins` · `unusedSkills` 를 비운다. 꺼져 있으면 `status: "disabled"`, 둘 다 아니면 `status: "ok"`.
- **안 씀 후보**: `status: "ok"` 일 때만, 제공 스킬이 1개 이상이고 모든 호출 (`skillCalls + slashCalls + slashBareCalls`) 이 0인 켜진 플러그인을 `skillUsage.unusedPlugins` 에 넣는다. 단 **`hasHooks` 이거나 `commands` 가 있는 플러그인은 플러그인 단위 미사용 후보로 단정하지 않는다**. 다만 그런 플러그인이라도 호출 횟수가 0 인 스킬은 스킬 단위 검토 후보(개별 삭제 아님)로 `skillUsage.unusedSkills` 에 남긴다 (플러그인 제거 제안은 하지 않는다). 그 밖에 Skill 도구 호출이 0 인 스킬도 스킬 단위 검토 후보(개별 삭제 아님)로 `unusedSkills` 에 넣는다.
- **출력 제한**: `skillUsage` 와 보고서에는 스킬 이름 · 호출 횟수 · 파일 수 같은 집계만 남긴다. 대화 내용 · 세션 파일 경로 · 프로젝트 경로는 저장하거나 출력하지 않는다.
- **자동 삭제 없음**: 안 씀 후보는 보고 · 제안만 한다. `apply` 가 바꾸는 대상은 기존처럼 원하는 상태(`harness-rebuild.json` · `machine.json` · `harness-keep` · settings) 와 `keep`/`drop` 목록에서 나온 것뿐이며, 사용 기록은 삭제 · 제거 판정에 쓰지 않는다.

## 6. 플러그인 단위 제안

플러그인이 제공하는 스킬은 개별 삭제 · 수정 대상으로 잡지 않는다. `skillCost.pluginSuggestions` 에 켜진 플러그인마다 규모(스킬 수 · description 바이트 · 대략 토큰), 안 씀 여부, description 문제 스킬 수를 요약하고 유지/제거 제안을 한 줄로 낸다.

- `recommendation: "review-remove"` · `label: "제거 검토"` — 사용 기록 점검 상태가 `ok` 이고 제공 스킬이 1개 이상이며 모든 호출이 0이고, `hasHooks`·`commands` 가 없는 경우.
- 그 밖에는 `recommendation: "keep"` · `label: "유지"`. 사용 기록을 켜지 않았거나 기록이 없으면 안 씀 여부를 판단하지 않는다. `hasHooks`·`commands` 가 있는 플러그인은 호출 0 인 스킬이 `unusedSkills` 에 있어도 플러그인 제거 검토로 올리지 않는다.
- 이 제안은 판단 근거일 뿐 `plan.json` 의 `skills.remove_user_skills` · `plugins.remove` 같은 실행 목록에 넣지 않는다. 보고서에는 스킬 description 은 플러그인 소스(cc-marketplace)나 해당 스킬 문서에서 고친다는 안내를 한 줄 둔다.

## 7. MCP (`~/.claude.json` `.mcpServers`)

- `keep_mcp` 와 `harness-keep` 의 서버 이름이 하나라도 있으면 그 목록만 복원한다 (`drop_mcp` 제외). 없으면 `drop_mcp` 만 빼고 모두 복원한다.
- 현재와 백업을 견줘 `keep` · `restore` · `remove` 를 정한다.
- 같은 `command`(인자 포함) 또는 같은 `url` 을 쓰는 다른 이름은 `mcp.duplicates` 에 종류 · 해시 · 이름으로 보고한다. 원문 값은 저장 · 출력하지 않는다.
- apply 는 선택한 서버를 `~/.claude.json` 에 jq 로 병합하며 다른 키와 파일 mode 를 보존한다.

## 8. 백업에만 있는 복원 후보 · 개선 제안

백업 archive 에 있고 현재 없는 `agents/` · `commands/` · `rules/` · 사용자 스킬을 복원 후보 (`restoreCandidates`) 로 모은다. 플러그인이 관리하는 규칙 폴더 (안에 `.managed-by-*` 표시 파일이 있는 폴더) 는 제외한다. 사용자 스킬 중 제거 후보 · `synced/` 는 제외하고, 보호된 `keep-protected` 스킬은 포함한다.

각 후보에는 옮길 자리 제안 (`suggestedPlace`) 을 단다 — 스킬은 workspace `.claude/skills` 또는 마켓플레이스 플러그인, 에이전트 · 명령은 마켓플레이스 플러그인 또는 사용자 폴더, 규칙은 dotfiles 또는 `~/.claude/rules`. 보고서의 「개선 · 옮길 자리 제안」 절에 함께 낸다.

## 9. plan.json 구조

`skillCost` · `skillUsage` · `tokenUsage` 는 추가된 필드이고 기존 키와 `version: 1` 은 그대로 둔다.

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
  "skillCost": {
    "heuristic": {"tokensFormula": "ceil(descriptionBytes / 4)", "tokensPerByte": 0.25, "shortDescriptionMaxBytes": 120, "triggerPatterns": [], "duplicateNormalization": ""},
    "enabledPlugins": [
      {"id": "", "name": "", "marketplace": "", "action": "keep | install | restore | active", "skillCount": 0, "descriptionBytes": 0, "estimatedTokens": 0,
       "skills": [{"name": "", "frontmatterName": null, "layer": "", "source": "", "path": "", "calls": 0, "descriptionState": "ok | missing | unavailable", "descriptionBytes": 0, "estimatedTokens": 0, "hasTriggerHint": true, "descriptionFindings": []}]}
    ],
    "userSkills": [],
    "workspaceSkills": [],
    "totals": {"plugins": {"skillCount": 0, "descriptionBytes": 0, "estimatedTokens": 0}, "user": {}, "workspace": {}, "all": {}},
    "descriptionFindings": [{"kind": "missing-description | short-no-trigger | duplicate-description", "detail": "", "name": "", "source": "", "scope": "", "pluginId": null, "path": ""}],
    "pluginSuggestions": [{"id": "", "name": "", "action": "", "recommendation": "keep | review-remove", "label": "유지 | 제거 검토", "skillCount": 0, "descriptionBytes": 0, "estimatedTokens": 0, "usageStatus": "disabled | no-records | ok", "callCount": null, "unusedSkillCount": null, "descriptionIssueCount": 0, "hasHooks": false, "commands": [], "summary": ""}]
  },
  "skillUsage": {
    "enabled": false,
    "status": "disabled | no-records | ok",
    "scannedFiles": 0, "skippedFiles": 0, "totalFiles": 0, "selectedFiles": 0, "capped": false,
    "windowDays": 30, "maxFiles": null, "invocationTotal": 0,
    "invocations": [{"skill": "", "calls": 0}],
    "slashInvocationTotal": 0,
    "slashInvocations": [{"command": "", "calls": 0}],
    "plugins": [{"plugin": "", "skillCalls": 0, "slashCalls": 0, "slashBareCalls": 0, "sessionCount": 0, "hasHooks": false, "commands": []}],
    "unusedPlugins": [{"id": "", "name": "", "skillCount": 0, "calls": 0}],
    "unusedSkills": [{"name": "", "source": "", "scope": "", "pluginId": null, "calls": 0}]
  },
  "tokenUsage": {"enabled": false, "status": "disabled | no-records | ok"},
  "mcp": {"servers": [], "desired": [], "duplicates": []},
  "restoreCandidates": {"skills": [], "agents": [], "commands": [], "rules": [], "suggestions": []}
}
```

`apply` 는 이 계획을 읽어 마켓플레이스 등록 · 플러그인 설치/업데이트 (`harness-rebuild` 자신은 마지막) · `sync_command` · 선택 복원 · 정리 · 검증을 순서대로 한다. `skillCost` · `skillUsage` · `tokenUsage` 는 보고 · 제안용이며 `apply` 의 변경 목록에 쓰지 않는다.

## 10. 토큰 사용량 점검 (선택 옵션 `--tokens`)

기본은 꺼져 있고 `analyze` 에서만 켠다. 꺼져 있으면 `tokenUsage` 는 `{"enabled": false, "status": "disabled"}` 이고 `python3` · `claude` 를 부르지 않는다. `--usage` 에 합치지 않은 것은 읽는 양이 다르고 (서브에이전트 기록 포함) `claude` 를 두 번 (`/context` · `/usage`) 실행하기 때문이다 — `--usage` 를 주기로 부르는 쪽의 시간과 결과가 바뀌지 않는다.

- **스캐너**: `skills/harness-rebuild/scripts/token_scan.py` (Python 3). `${CLAUDE_DIR}/projects` 아래의 `*.jsonl` 을 `subagents/` 까지 모두 나눠 읽는다. 수정 시각으로 파일을, 응답 시각으로 요청을 기간 (기본 7일) 에 맞춘다.
- **한 번만 세기**: 한 응답이 여러 줄로 적히며 usage 가 되풀이되므로 `message.id` 마다 마지막 줄의 값으로 한 번 센다. 갈라져 나온 세션이 옮겨 적은 응답도 파일 사이에서 한 번만 센다.
- **가중치**: 모델마다 그 모델의 입력 단가를 1 로 둔다. 5분 쓰기 1.25 · 1시간 쓰기 2 · 출력 5 는 모든 모델이 같고, 캐시 읽기만 모델마다 다르다 (0.025 · 0.05 · 0.1). 모델별 값과 출처 · 확인한 날짜는 `token_scan.py` 의 `CACHE_READ_WEIGHTS` · `PRICE_SOURCE` 한 곳에 둔다. 단가표에 없는 모델은 캐시 읽기를 0.1 로 계산하고 그 요청 수를 `defaultWeightRequests` 와 보고서에 드러낸다.
- **넣지 않은 것**: 모델 사이의 단가 차이 (프롬프트 길이에 따라 단가가 달라지는 모델의 구간 차이 포함) 와 구독 한도는 반영하지 않는다. 그래서 모델을 바꿨을 때의 절감률은 이 비중으로 말할 수 없다. 요약을 만드는 요청 자체는 기록에 usage 가 남지 않아 빠진다.
- **세션 종류** (`kinds`): `subagents/` 아래 파일은 `subagent`, `entrypoint` 가 `sdk` 로 시작하면 `sdk` (`claude -p` 포함), 나머지는 `main`. `agents` 는 기록 옆 `*.meta.json` 의 `agentType` 별 상위 15개다.
- **쓰기 나누기** (`components`): 위에서부터 처음 맞는 것으로 센다.

| 이름 | 조건 |
|---|---|
| `firstWrite` | 그 기록의 첫 요청 |
| `compactRewrite` | 대화 요약 바로 다음 요청 |
| `incrementalWrite` | 쓰기가 3만 토큰 이하이거나, 읽은 캐시가 직전 요청의 캐시 (읽기 + 쓰기) 의 60% 이상 |
| `idleRewrite` | 전체를 다시 썼고 직전 요청에서 1시간 넘게 지남 |
| `modelChangeRewrite` | 전체를 다시 썼고 직전 요청과 모델이 다름 |
| `otherRewrite` | 그 밖에 전체를 다시 쓴 요청 (5분 캐시 만료 · 도구나 설정 변경 등) |

- **매번 실리는 내용의 비중** (`sharePerThousandStartTokens`): 1,000토큰이 늘 실릴 때의 비중이다. `(캐시 읽기 비율 × 일반 요청 수 + 쓰기 비율 × 전체를 다시 쓴 횟수) × 1,000 ÷ 전체`. 첫 쓰기와 요약 뒤에도 앞부분 캐시가 남는 일이 있어 위쪽 어림이다.
- **시작 항목** (`startup`): 부른 폴더에서 `claude -p "/context" --no-session-persistence` 를 한 번 실행해 표를 읽는다. 모델을 부르지 않고 세션 기록도 남기지 않지만, 그 장비의 세션 시작 훅과 MCP 연결은 평소처럼 돈다. 지연 도구와 빈 공간은 뺀다. 지시 · 메모리 파일은 종류와 파일 이름만, 스킬은 출처별 합계만 남긴다. 프로젝트 파일의 예상 비중은 그 파일이 있는 폴더 아래에서 한 요청만으로 낸다 (다른 자리의 worktree 는 빠진다). `claude` 가 없거나 실패 · 90초 초과 · 모르는 출력이면 `status: "unavailable"` 과 이유를 남기고 계속한다.
- **한도와 권고** (`usageReport`): 시작 항목과 동시에 `claude -p "/usage" --no-session-persistence` 를 실행해 한도 사용률 (`limits`) 과 24시간 · 7일 묶음 (`windows` — 요청 · 세션 수, 권고 `tips`, 많이 쓴 스킬 · 서브에이전트 · 플러그인 · MCP 서버 `top`) 을 읽는다. 모델을 부르지 않는다.
  - 비율은 Claude Code 가 낸 어림을 그대로 옮긴 것이다. 서로 겹치며 이 장비의 세션만 센다. `<1%` 는 1 로 적는다.
  - 사람이 읽는 글이라 형식이 바뀔 수 있다. 아는 줄만 담고, 숫자가 있는데 해석하지 못한 줄은 `unparsedLines` 로 센다. 한도 줄과 기간 묶음을 하나도 못 읽거나 실행이 실패하면 `status: "unavailable"` 과 이유를 남기고 계속한다.
  - 구독 한도가 없는 환경이면 `limits` 가 빈 배열이고 나머지는 그대로 담는다.
  - 첫 줄의 계정 안내와 표준 오류의 경고는 담지 않는다. 권고에 든 경로는 파일 이름만 남기고 이메일은 가린다.
- **상태**: 기간 안의 요청이 없으면 `no-records` 이고 비중 · 시작 항목 · `/usage` 를 내지 않는다. 읽지 못한 파일은 `skippedFiles`, 깨진 줄은 `brokenLines` 로 센다.
- **출력 제한**: 집계만 낸다. 대화 내용 · 세션 이름과 경로 · 프로젝트 경로는 저장하거나 출력하지 않는다.

```json
{
  "enabled": true, "status": "ok", "windowDays": 7,
  "scannedFiles": 0, "skippedFiles": 0, "brokenLines": 0, "requests": 0, "weightedTokens": 0,
  "weights": {"input": 1, "cacheRead": 0.1, "cacheWrite5m": 1.25, "cacheWrite1h": 2, "output": 5},
  "cacheReadWeights": {"<단가표에 있는 모델>": 0.05},
  "priceSource": {"url": "", "checkedOn": "YYYY-MM-DD"},
  "defaultWeightModels": [{"model": "", "requests": 0}], "defaultWeightRequests": 0,
  "kinds": [{"kind": "main | subagent | sdk", "files": 0, "requests": 0, "sharePercent": 0, "medianStartTokens": null}],
  "components": [{"component": "", "requests": 0, "sharePercent": 0, "byKind": {"main": 0, "subagent": 0, "sdk": 0}}],
  "compactions": [{"kind": "", "count": 0, "medianBeforeTokens": 0, "medianAfterTokens": 0}],
  "contextSizes": [{"kind": "", "bucket": "<100k | 100-200k | 200-400k | 400k+", "requests": 0, "sharePercent": 0}],
  "models": [{"kind": "", "model": "", "requests": 0, "sharePercent": 0}],
  "agents": [{"agentType": "", "requests": 0, "sharePercent": 0, "files": 0}],
  "days": [{"date": "YYYY-MM-DD", "requests": 0, "sharePercent": 0}],
  "topDaySharePercent": 0,
  "sharePerThousandStartTokens": {"all": 0, "main": 0, "subagent": 0, "sdk": 0},
  "startup": {"status": "ok | unavailable", "reason": null, "totalTokens": 0,
    "items": [{"category": "category | memory | skills", "name": "", "tokens": 0, "estimatedSharePercent": 0}]},
  "usageReport": {"status": "ok | unavailable", "reason": null, "unparsedLines": 0,
    "limits": [{"name": "", "usedPercent": 0, "resets": null}],
    "windows": [{"window": "24h | 7d", "requests": 0, "sessions": 0,
      "tips": [{"sharePercent": 0, "advice": "", "detail": null}],
      "top": [{"group": "", "items": [{"name": "", "sharePercent": 0}]}]}]}
}
```

어떤 숫자면 무엇을 고칠지는 이 플러그인이 정하지 않는다 — `harness-improve` 플러그인의 판정 문서가 맡는다.
