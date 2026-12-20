# 대상 분류 · 범용화 기준 · 설정

## 수집 (`discover.py`)

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/harness-improve/scripts/discover.py [--scope device|repo [PATH]] [--scan DIR] [--json]
```

- `--scope device` (기본): 표준 Claude 경로 (`~/.claude/{skills,plugins,rules,agents,commands,settings.json}`), `~/.claude.json` 의 MCP 이름, 설정 `workspace_dirs`, `marketplace_repo`, `--scan` 경로를 모은다.
- `--scope repo [PATH]`: 쓰기 범위를 지정 저장소 (없으면 cwd) 로만 제한한다. 판단에 필요한 `~/.claude/projects` 사용 기록 · `~/.claude/settings.json` 은 읽기 전용 참고 (`readonly`) 로 낸다.
- `--scan DIR`: 이번 실행에만 `workspace_dirs` 처럼 포함한다. **별도 `scan_roots` 설정은 없다** — 계속 쓸 경로면 기존 설정의 `workspace_dirs` 에 추가한다.
- 탐색 깊이 4, 제외 이름 `.git` `.bares` `node_modules` `archive` `.venv` `dist` `build`.
- mtime 캐시는 두지 않는다.
- worktree 는 `git rev-parse --path-format=absolute --git-common-dir` 를 realpath 로 정규화한 common dir 를 키로 repo 단위로 합친다. 대표 worktree 는 **cwd · 지정 repo → 기본 브랜치 worktree → 최신 mtime** 순으로 고른다. `harness-rebuild` 의 workspace 스킬 스캔도 같은 규칙으로 중복 worktree 를 합친다.

## 대상 분류

| 분류 | 무엇 | 어디 | 공개 여부 |
|---|---|---|---|
| `device` | 장비 전역 규칙 · 사용자 스킬 · 설치 플러그인 · MCP · 장비 설정 | `~/.claude/…`, `~/.claude.json`, `~/.config/claude/…` | 비공개 |
| `workspace` | taskspace · 워크스페이스 공유 스킬 · `requires.txt` | 설정 `workspace_dirs` 아래 `.claude/skills` · 문서 | 비공개 (워크스페이스 repo 따라) |
| `repo` | 저장소 단위 하네스 — 에이전트 지시 · repo 스킬 · repo 스크립트 · CI | 각 repo 의 `.claude/`, `AGENTS.md`, `CLAUDE.md`, `harness/` | repo 공개 여부 따라 |
| `cc-marketplace` | 공개 플러그인 마켓플레이스 소스 | `marketplace_repo` 체크아웃 (없으면 cwd 가 `.claude-plugin/marketplace.json` 을 가진 repo 인지 먼저 본다) | 공개 |

### 승인과 `marketplace_edits`

장비 설정 `~/.config/claude/harness-rebuild.json` 을 재사용한다. 기존 키 (`dotfiles_dir`, `workspace_dirs`, `checks`, `usage_scan`, `usage_days` 등) 와 unknown key 무시는 그대로다. `harness-rebuild` 와 `discover.py` 는 env `HARNESS_REBUILD_CONFIG` 로 설정 파일을 덮을 수 있지만, `policy-check.py` 는 환경 변수를 읽지 않고 시험용 `--config FILE` 인자만 받는다.

```json
{
  "marketplace_edits": "ask",
  "marketplace_repo": "~/path/to/cc-marketplace"
}
```

| 키 | 값 | 뜻 |
|---|---|---|
| `marketplace_edits` | `allow` \| `local-only` \| `ask` (없으면 `ask`) | `allow`: 범용화 가능한 것만 cc-marketplace 로 제안 · 반영. `local-only`: cc-marketplace 항목 제안 안 함, 쓰기 · PR 막음. `ask`: cc-marketplace 항목마다 묻는다. 잘못된 값 · 깨진 설정은 조용히 `ask` 로 넘기지 않고 명시적 오류 |
| `marketplace_repo` | 경로 (선택) | cc-marketplace 소스 체크아웃. 없으면 현재 cwd 가 cc-marketplace repo 인지 먼저 보고, 아니면 첫 반영 때 한 번 확인해 로컬 설정에 저장한다 (파일 권한 `600` 유지) |

- 개인 · 회사 장비 구분으로 정책을 유추하지 않는다.
- cc-marketplace 편집 전에 `python3 ${CLAUDE_PLUGIN_ROOT}/skills/harness-improve/scripts/policy-check.py cc-marketplace` 를 반드시 부른다. `allow` 가 아니면 비0 종료로 막힌다. `--config FILE` 은 시험용이며 환경 변수로 설정 경로를 우회할 수 없다.

## 범용화 기준 (cc-marketplace 로 옮길 수 있는가)

cc-marketplace 는 공개 저장소다. 아래를 **모두** 만족해야 cc-marketplace 로 제안한다.

- 특정 회사 · 프로젝트 · 개인 이름이나 그 고유 규칙이 없다
- 실제 장비 경로 (`/Users/<name>`, `~/code` 등) · 호스트 이름 · 계정 · 이메일이 없다
- 비밀 값 · 토큰 · 내부 URL · 고객 데이터가 없다
- 임의 사용자에게 같은 가치가 있고 예시를 일반 이름 (`vendor-src/`, `workspace-root`, `plugin@marketplace`)으로 바꿀 수 있다
- 공개 저장소의 원칙 (기본 안전 · 계획 먼저 · 선택적 동작) 과 충돌하지 않는다

범용화되지 않으면 장비 · workspace · repo 의 원래 자리에 남긴다. 장비 전용 설정값은 플러그인 소스가 아니라 장비 설정 파일이 읽는다.

## 공개 저장소 금지 항목

공개 cc-marketplace 산출물 (스크립트 · SKILL.md · references · README · 매니페스트 · 시험 fixture · 결정 기록) 에는 다음을 넣지 않는다.

- 회사 · 프로젝트 · 고객 이름, 실제 사람 이름
- 실제 장비 경로 (`/Users/<name>`, `/home/<name>`, `~/code`, …) · 장비 호스트 이름
- 비밀 값 · 토큰 · 키 · 자격증명 · 로컬 민감어 목록의 낱말
- 개인정보

반영 전 `python3 ${CLAUDE_PLUGIN_ROOT}/skills/harness-improve/scripts/public-guard.py <paths...>` 로 검사한다. `~/.config/dotfiles/sensitive-words` 가 있으면 한 줄 한 낱말을 로컬 금지어로 함께 검사한다. 시험 fixture 도 일반 이름만 쓴다.
