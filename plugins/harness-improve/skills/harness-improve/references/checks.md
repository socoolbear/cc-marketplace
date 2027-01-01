# 점검 소유표 · 호출 방법 · 전체 점검 항목

점검은 한 곳에 몰지 않고 소유를 나눈다. harness-improve 는 점검 결과를 **제안의 재료**로 모으고, 같은 점검을 매번 새로 만들지 않는다.

## 소유표

| 점검 | 소유자 | 언제 도나 | 부르는 법 |
|---|---|---|---|
| 저장소 검사 (매니페스트 JSON · 버전 일치 · 스킬 링크 · 임시 폴더 지우기 보호 · 플러그인 시험, cc-marketplace 는 시험 묶음 유무도) | `dotfiles` · `cc-marketplace` 저장소의 CI | push · PR, 주 1회 예약, 손 실행 | CI (`.github/workflows/verify.yml`), 손으로는 각 repo 에서 `bash scripts/verify.sh` |
| 저장소 상태 점검 (최근 CI · 지워진 이름 참조 · `--verify`) | 사람 또는 harness-improve | **수동 · 온디맨드** — 주기 실행에서는 아래 전체 점검만 읽기 전용으로 부른다 | `bash scripts/health.sh` (`--verify` 를 주면 `verify.sh` 도 돈다) |
| 로컬 주기 장비 점검 (`machine.sh` + 기존 자동 수리 + `doctor.sh --device-only` + analyze 진단) | 내 dotfiles 가 관리하는 장비의 로컬 예약 (launchd, 주 1회) | 주 1회 예약만 (`machine-check-scheduled.sh`) | 보고서 `~/.local/state/dotfiles-machine-check/report.json` · `report.md` 를 읽는다 |
| 세션 훅 (배포 확인 · 규칙 복사 · session start 알림 등) | 훅이 설치된 세션 | 세션 안 즉시 — 주기 점검이 아니다 | 직접 점검 대상으로 돌리지 않는다 |
| 스킬 비용 · 사용 기록 진단 (`analyze --usage`) | `harness-rebuild` `analyze` | 진단 데이터로만 | 아래 호출 방법 |
| 토큰 사용량 점검 (`analyze --tokens`) | `harness-rebuild` `analyze` | 「전체 장비」 범위의 하네스 개선마다 한 번. 이 repo만 · 자료 하나 반영이면 토큰이 쟁점일 때만. 주기 점검에는 넣지 않는다 | 아래 호출 방법, 판정은 [`usage.md`](usage.md) |
| cc-marketplace 원본의 전체 점검 (아래 「전체 점검 항목」) | 내 dotfiles 가 관리하는 장비 가운데 켜 둔 한 대의 로컬 예약 (launchd) | 정한 주기마다 (`harness-check.sh`, 7~90일 · 처음 값 30일). 기본은 꺼짐 | 보고서 `~/.local/state/harness-check/report.md` 를 읽는다 |
| 다른 사람 장비의 주기 점검 예약 | 없음 | **심지 않는다** — 이 플러그인을 설치한 제3자에게 launchd · cron 을 만들지 않는다 | 이 스킬을 부를 때만 실행 |

- `health.sh` 는 **수동 · 온디맨드** 도구다. 주기 실행에서는 전체 점검만 `--verify` 없이 읽기 전용으로 부른다.
- 전체 점검은 저장소를 새로 clone 해 읽기 도구만 준 Claude 로 훑는다. 아무것도 고치지 않고 PR 도 만들지 않는다. 메일은 새 지적이 있거나 점검이 이어서 실패했을 때만 보낸다.
- `analyze` 결과는 **진단 데이터로만** 쓴다. 미사용 후보 · 짧은 description 같은 휴리스틱은 `[FAIL]` · `[WARN]` 으로 올리지 않고 메일 트리거가 아니다.
- 로컬 주기 점검 보고서에는 analyze 상태가 `ok` · `missing` · `error` 로 붙을 수 있다. `missing` 이어도 계속 진행하고 "확인 불가" 로 다룬다.

## 호출 방법

### `analyze --usage --json`

설치본을 `~/.claude/plugins/installed_plugins.json` 의 `installPath` 로 찾아 부른다.

```bash
python3 - <<'PY'
import json, os
data = json.load(open(os.path.expanduser("~/.claude/plugins/installed_plugins.json")))
for plugin_id, entries in data.get("plugins", {}).items():
    if plugin_id.startswith("harness-rebuild@"):
        for entry in entries:
            if entry.get("scope", "user") == "user" and entry.get("installPath"):
                print(entry["installPath"])
                raise SystemExit
PY
```

찾은 `installPath` 로:

```bash
"${install_path}/skills/harness-rebuild/scripts/harness-rebuild.sh" analyze --usage --json
```

- `--scope repo` 로 cc-marketplace 저장소 안에서 실행할 때는 **현재 체크아웃 원본**을 기준으로 읽는다. 설치본은 진입점으로만 쓰고, installed/cache 의 사본을 기준으로 판정하지 않는다 (닭-달걀 방지).
- 설치돼 있지 않으면 "확인 불가" (또는 `missing`) 로 적고 계속한다.
- 출력에는 스킬 이름 · 호출 횟수 · 플러그인별 통계 같은 집계만 쓴다. 대화 내용 · 세션 경로는 저장 · 출력하지 않는다.
- `skillUsage` 필드 · 집계 규칙 · `--usage-days` · `--usage-max-files` 옵션은 `harness-rebuild` 플러그인의 `skills/harness-rebuild/references/analysis.md`「4. 스킬 description 로드 비용 · 트리거 점검」 ·「5. 사용 기록 점검」과 `skills/harness-rebuild/references/config.md`「선택 명령줄 선택지」가 원본이다. `unusedSkills` 는 스킬 단위 검토 후보(개별 삭제 아님)다.

### `analyze --tokens --json`

같은 스크립트를 주로 일하는 폴더에서 부른다.

```bash
"${install_path}/skills/harness-rebuild/scripts/harness-rebuild.sh" analyze --tokens --json
```

- 기본 기간은 7일이고 `--tokens-days N` 으로 바꾼다. 결과는 `tokenUsage` 에 있고, 판정 방법은 [`usage.md`](usage.md) 가 원본이다.
- 필드와 나누는 규칙은 `harness-rebuild` 플러그인의 `skills/harness-rebuild/references/analysis.md`「10. 토큰 사용량 점검」이 원본이다.
- `/usage` 의 한도 · 권고도 이 명령이 읽어 `usageReport` 에 담는다. 따로 부르거나 사용자에게 붙여 넣어 달라고 하지 않는다.
- `startup.status` 나 `usageReport.status` 가 `unavailable` 이면 그 부분만 "확인 불가" 로 적고 나머지로 계속한다. 설치본이 이 선택지를 모르면 (0.6.0 미만) 플러그인을 갱신한다.

### `verify.sh` · `health.sh`

```bash
bash scripts/verify.sh        # cc-marketplace 또는 dotfiles repo 루트에서
bash scripts/health.sh        # 읽기 전용
bash scripts/health.sh --verify
```

### 최신 장비 보고서

`~/.local/state/dotfiles-machine-check/report.json` 이 있으면 `sources.machine` · `sources.doctor` · `sources.analyze` 와 `summary` 를 읽는다. 비밀 값 · 토큰은 들어 있지 않다. 필요하면 `doctor.sh --device-only` · `machine.sh` 를 직접 부른다.

### 전체 점검 보고서

`~/.local/state/harness-check/report.md` 가 있으면 추천을 읽어 제안의 재료로 쓴다. 점검한 날짜를 먼저 보고, 그 뒤 고쳐진 것이 있는지 지금 원본과 대조한다. 파일이 없으면 이 장비에서 켜지 않았거나 아직 돌지 않은 것이므로 "확인 불가" 로 적고 계속한다.

## 전체 점검 항목 (전체 훑기 · 주기 점검)

전체를 얕게 훑을 때는 플러그인마다 아래를 보고 **후보만** 보고한다. 이 목록은 이전 evolve sweep 점검 항목을 빠짐없이 옮긴 것이다. 파일은 승인 전에 쓰지 않는다.

dotfiles 의 하네스 점검 스크립트 (`harness-check`) 가 아래 표를 읽는다. 이 절의 제목이나 표의 열을 바꾸면 그 점검이 실패로 알리므로 스크립트도 함께 고친다.

얕은 clone (`git rev-parse --is-shallow-repository` 가 `true`) 이면 먼저 `git fetch --unshallow` 하고, 안 되면 커밋 날짜를 쓰는 점검은 확인 불가로 적는다.

| 점검 | 후보 판정 |
|---|---|
| 공식 기능과 겹치는가 ([`sources.md`](sources.md) 공식 기능). 결정 기록에 같은 항목이 기각 · 보류로 있으면 제외 | deprecate |
| 최근 30일 사용 세션 수가 0 인가 — `harness-rebuild analyze --usage --json` 의 `skillUsage.plugins[]`. 스킬 호출 (`skillCalls`) 과 슬래시 명령 (`slashCalls` · `slashBareCalls`) 을 함께 본다 (스킬 호출만 세어 슬래시로 쓰는 플러그인을 "사용 0" 으로 잘못 보고한 일이 있다). `hooks/hooks.json` 이나 `commands/*.md` 가 있는 플러그인은 플러그인 단위 미사용 후보로 단정하지 않고 켜짐 여부로 본다. 다만 호출 0 인 스킬은 `unusedSkills` 의 스킬 단위 검토 후보(개별 삭제 아님)로 적는다 (플러그인 제거 제안은 하지 않는다) | 스킬 단위 검토 · 플러그인 제거 검토 |
| 결정 기록의 보류 건 중 재검토 조건이 충족됐는가 | 그 보류 건 |
| 결정 기록이 있는 플러그인에서, 마지막 회차 이후 동작을 바꾼 커밋이 있는데 eval 이 없고 기록에 생략 사유도 없는가 (기록이 없으면 이 점검은 건너뛴다) | 반영 (eval) |
| 마지막 커밋 (`git log -1 --format=%cs -- plugins/<n> docs/evolution/<n>.md` — 기각만 하고 끝난 회차도 기준이 되도록 기록 파일 포함) 이후 Claude Code CHANGELOG 에 추가된 줄 중 플러그인 · 스킬 · 명령 이름이 들어간 줄이 있는가. CHANGELOG 에는 날짜가 없으므로 기간은 git 이력으로 구한다: `git clone --filter=blob:none --no-checkout --shallow-since=<가장 이른 기준일 - 30일> https://github.com/anthropics/claude-code` (기준일 당일로 자르면 기준 커밋이 빠진다) 후 `git log -1 --format=%H --until=<날짜> -- CHANGELOG.md` 로 기준 커밋을 찾아 `git diff <커밋> HEAD -- CHANGELOG.md` 의 추가 줄을 본다 (GitHub API 는 클라우드 루틴에서 막힌다). 이름이 일반 단어 (`resume` · `extract` · `sessions` 등) 면 줄을 읽고 실제로 관련 있을 때만 올린다 | evolve 권장 → harness-improve 권장 |
| `hooks/` · `bin/` · `skills/*/scripts/` 에 코드가 있는데 `tests/run.sh` 가 없는가. 결정 기록에 시험을 두지 않는 이유가 있으면 제외. cc-marketplace 는 `scripts/verify.sh` 가 실패로 잡으므로 따로 훑지 않는다 (예외는 `docs/evolution/<플러그인>.md` 의 `시험 없음: <이유>` 로 시작하는 줄) | 반영 (시험) |
| `health.sh` 의 검증 명령 · CI 실패 (JSON · 버전 일치 · 링크 · 임시 폴더 보호 · 시험 묶음 유무 · 시험), 지워진 플러그인이나 없는 스킬을 가리키는 참조 | 모순 해결 |
| 마지막 회차 이후 플러그인 · 스킬을 새로 더했거나 `description` 을 바꿨는가 — 아래 「상시 로드 비용 · description 트리거」 로 본다 | 정리 (비대) · 반영 (트리거) |

보고는 위 표의 순서 (deprecate → 미사용 제거 → 보류 재검토 → eval → CHANGELOG → 시험 없음 → 검증 실패 · 참조) 로 상위 5건을 표로: `플러그인 | 후보 판정 | 근거 | 다음 행동 (harness-improve <n>)`. 후보가 없으면 "후보 없음" 한 줄.

반영 회차에서 동작을 바꿨으면 eval 을 추가하거나 추가하지 않는 이유를 결정 기록(`docs/evolution/<플러그인>.md`)에 남긴다.

**무인 실행** (주기 점검으로 불렸을 때) 이면 질문하지 않는다. 실행 프롬프트가 보고 채널을 지정하면 그곳으로, 지정이 없으면 최종 응답 본문이 보고다. "후보 없음" 도 반드시 보고한다 (루틴이 돌았다는 확인). 세션 도구 목록 · auto-memory · 대화 기록처럼 그 환경에서 볼 수 없는 신호는 "확인 불가" 로 적는다. harness-improve 자체는 다른 사람 장비에 예약을 만들지 않는다.

## 상시 로드 비용 · description 트리거

플러그인 · 스킬을 새로 더하거나 바꿀 때 (반영 · 검증 · 전체 점검) 켜진 플러그인을 기준으로 본다.

1. 켜진 플러그인의 스킬 수와 각 `SKILL.md` 머리의 `description` 크기 (바이트 · 대략 토큰) 를 잰다. `analyze` 의 `skillCost` 를 쓰거나 직접 잰다. `skillCost` · description finding 정의는 `harness-rebuild` 플러그인의 `skills/harness-rebuild/references/analysis.md`「4. 스킬 description 로드 비용 · 트리거 점검」이 원본이다. 상시 로드되는 양이 얼마나 늘었는지 본다.
2. 각 `description` 에 "언제 쓰고 언제 쓰지 않는지" 트리거가 드러나는지 본다 — 다른 스킬과 같은 말로 불리거나 경계가 없으면 고친다.
3. 중복 · 불필요 스킬 후보를 적는다 — 쓰이지 않거나 다른 스킬 · 공식 기능과 겹치는 것.

이 비용이 실제 사용량에서 차지하는 비중은 [`usage.md`](usage.md) 로 본다.

## 적대적 검증 루프

설계 검증 (승인 전 판정 표) 과 구현 검증 (반영 뒤 diff) 에 [`review.md`](review.md) 의 리뷰어 프롬프트 틀과 라운드 규칙을 쓴다. 변경 파일 3개 이상 · 구조적 결정 · 되돌리기 어려움 중 하나면 수행하고, BLOCKER 0건인 라운드에서 멈춘다 (최대 5라운드). 리뷰어의 사실 주장은 반영 전에 직접 확인한다.

## 점검 결과를 제안 표로

점검 후보는 승인 없이 파일을 바꾸지 않는다. 제안 표 (`판정 | 대상 | 분류 | 근거 | 제안 | 승인 단위`) 에 옮기고 장비 · cc-marketplace 승인 묶음을 나눠 받는다. `docs/evolution/<플러그인>.md` 에 기각 · 보류를 남긴다.
