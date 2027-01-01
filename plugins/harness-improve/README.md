# harness-improve

하네스 개선 — 자료 반영 · 최신 자료 찾아서 반영 · 중복·불필요 스킬 정리 · 이 repo만 개선을 하나의 흐름으로 처리하는 플러그인입니다.

**경계**: 재료 수집(중복 · 상시 로드 비용 · 사용 기록 분석)은 `harness-rebuild` 의 `analyze` 가 하고, 판정 · 제안 · 승인 · 반영 · 진화 기록은 이 플러그인이 맡습니다. 처음부터 되돌리는 초기화 · 재구성은 `harness-rebuild` 플러그인을 씁니다.

| 진입점 | 하는 일 |
|---|---|
| `/harness-improve:harness-improve` | 자료/조사 정리 → 범위·점검 수집 → 전체 대조 → 제안 표 → 장비·cc-marketplace 승인 분리 → 반영·검증·기록 |
| `skills/harness-improve/scripts/discover.py [--scope device\|repo [PATH]] [--scan DIR] [--json]` | 표준 Claude 경로 · `~/.claude.json` MCP · `workspace_dirs` · `marketplace_repo` · repo worktree 를 수집한다 |
| `skills/harness-improve/scripts/policy-check.py <target>` | `cc-marketplace` 편집 전 정책 (`marketplace_edits`) 확인 |
| `skills/harness-improve/scripts/public-guard.py <paths...>` | 공개 cc-marketplace 산출물의 실제 홈 경로 · 비밀 값 패턴 · 로컬 금지어 검사 |

흐름과 결정 기록 규칙은 [skills/harness-improve/SKILL.md](skills/harness-improve/SKILL.md), 점검 소유표와 호출 방법은 [skills/harness-improve/references/checks.md](skills/harness-improve/references/checks.md), 토큰 사용량의 판정 방법은 [skills/harness-improve/references/usage.md](skills/harness-improve/references/usage.md) 에 있습니다. 읽고 고치는 일은 서브에이전트에 맡기고 부른 세션은 제안 · 승인 · 증거 확인을 맡습니다. 병합과 설치도 서브에이전트가 합니다.

## 시험

```bash
bash tests/run.sh
```
