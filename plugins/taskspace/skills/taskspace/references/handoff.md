# 다른 장비로 옮겨 이어가기 — 절차 전문

명령의 `taskspace.sh` 자리에는 스크립트의 절대 경로를 그대로 적는다 (SKILL.md 머리).

태스크를 지금 상태 그대로 (같은 HEAD · 커밋 안 한 변경 · 기록) 다른 장비로 옮긴다. 대화 기록은 옮기지 않는다 — 도착 장비의 세션은 새 대화로 브리프 · 멈춘 지점 기록 · 태스크 기록 (progress.md · notes.md) 만 보고 이어간다. 한 태스크는 한 장비에서만 진행한다.

| 무엇이 | 어떻게 실려 가나 |
|---|---|
| 커밋 · 커밋 안 한 변경 (추적 안 된 파일 포함) | HEAD 위 임시 커밋 → 코드 repo 원격 `refs/handoff/<ID>/<디렉토리>` (태스크 브랜치는 push 하지 않음) |
| `.prompts/` 의 md (256KB 이하) · 멈춘 지점 기록 | 워크스페이스 repo `.handoff/<ID>/` |
| `.local/` 내용 · 태스크 전용 실파일 · 1MB 넘는 파일 · md 가 아닌 스크래치 · `.bares` 밖 worktree · 비밀 값 꼴이 든 기록 | 싣지 않음 — 이름만 manifest 에 |

## 떠나는 장비 — 태스크의 메인 세션이 한다

사용자의 "다른 장비로 옮길게" 는 옮기기 전용 ref (`refs/handoff/…`) 에 올리는 것까지의 요청이다 — 브랜치 push 금지 지시와 부딪치지 않는다 (브랜치는 push 하지 않는다). 자동 대상 worktree 는 `--skip` 으로 뺄 수 없다 (`--skip` 은 `[manual]` 로 멈춘 worktree 에만).

1. 팀원 · 백그라운드 서브에이전트를 멈추고 어디까지 했는지 받는다 (restart-sessions 스킬의 멈춤 절차와 같다)
2. 묶음의 모든 세션 (손자 포함, 직접) 에 `[멈춤] 장비 이동 — 기록: <루트>/.handoff/<ID>/pause/<세션 이름>.md` 를 보낸다. 사용자 답을 기다리며 멈춰 있어 답하지 못하는 세션은 메인이 브리프와 마지막 `[진행]` 으로 그 세션의 기록을 대신 쓰고 "메인이 대신 씀" 으로 표시한다
3. `[멈춤 완료]` 가 다 오면 progress.md 「지금 상태」 (없으면 taskspace 스킬 「태스크 문서」 대로 만든다) 의 흐름별 줄을 지금 상태로 맞춘다 — 줄마다 맡은 세션 이름 · 작업 디렉토리 · 브리프 경로 · 조율 여부 · 팀원 사용 여부 · 모델. 세션 ID 는 6 에서 닫을 때 notes.md 끝에 덧붙이는 닫은 세션 줄 (child-session 스킬 「닫기 판단과 기록」) 에 남는다. pane 번호와 세션 ID 는 "(떠난 장비 <이름> 것)" 으로 표시한다 (도착 장비에서 그 번호로 pane 을 닫으면 무관한 pane 이 닫힌다)
4. **dry-run 전에** 자기 기록을 `<루트>/.handoff/<ID>/pause/<자기 세션 이름>.md` 에 쓴다 (칸은 restart-sessions 스킬의 멈춘 지점 기록 — 「장비 이동일 때 더 쓰는 칸」 까지. 없으면 dry-run 이 `⛔ [pause]` 로 멈춘다)
5. 4 를 마친 뒤 `taskspace.sh handoff pack <ID> --main <자기 세션 이름> --dry-run` 을 본다. 추적 안 된 파일 목록에 실어 보내면 안 되는 것 (받아 둔 로그 · 덤프 · 고객 데이터) 이 있으면 `--exclude <디렉토리>:<경로>` 로 빼고, `--dry-run` 을 빼고 실행한다
   - `⛔ [secret]` 으로 멈추면 그 줄을 값 대신 위치로 고치거나 뺀다. `--allow-secrets` 는 사용자가 그 줄을 보고 말했을 때만 쓴다 (보안 경계를 낮추는 일)
   - `⛔ [manual]` — 자동으로 다시 세우지 못하는 worktree (`.bares` 밖 repo · 태스크 폴더 깊숙이 둔 격리 worktree) 에 커밋 안 한 변경이나 원격에 없는 커밋이 있다. 커밋 · push 하거나 `--skip <디렉토리>` 로 이 장비에 남긴다
   - `⛔ [in-progress]` · `[detached]` — 병합 · rebase 를 끝내거나 브랜치로 돌아간 뒤 다시
   - 검사에서 멈추면 원격 · 워크스페이스 repo · 작업 폴더 어디에도 쓰지 않았다. push 가 거절되면 (종료코드 6) 원인을 풀고 그대로 다시 실행한다
6. 하위 세션을 닫는다 — 손자 → 조율 하위 세션 → 하위 세션 순. 장비 이동에서는 child-session 의 닫기 확인 ("모두 커밋됐다") 을 건너뛴다 (커밋 안 한 변경은 실려 갔다)
7. 사용자에게 한 화면으로 알린다: 올린 것, 안 실은 것과 이 장비에 남은 곳 (pack 끝의 `🚫` 줄 그대로 — 작업 폴더의 큰 파일 · 제외 경로는 stash, `.prompts/` 의 md 아닌 파일 · 큰 md 는 stash 가 아니라 `.prompts/` 에 그대로, 그리고 `.local/` 파일 이름 · 태스크 전용 실파일 · `.bares` 밖 worktree), 도착 장비에서 할 두 가지 (플러그인 갱신 → "`<ID>` 옮겨 온 태스크 이어받아줘"), 이 장비의 작업 폴더는 비워졌고 사본이 `git stash list` 의 `handoff <ID> <시각>` 에 있다는 것, 이 메인 세션은 닫아 달라는 것

pack 순서는 고정이다: 로컬 검사 전부 → 원격 쓰기 → 워크스페이스 커밋 → 로컬 정리 (stash). 임시 커밋은 진짜 HEAD · index · 작업 폴더를 건드리지 않고 만든다.

### pack 이 커밋에서 멈췄을 때

코드는 원격 ref 에 올라갔고 작업 폴더는 그대로다. 워크스페이스 repo 의 원인 (충돌 · 원격 거절) 을 풀고 `taskspace.sh commit <ID> -m "<ID> 다른 장비로 옮김"` 으로 올린다. 그 뒤 작업 폴더를 비우는 것만 남는다 — 임시 커밋을 만든 worktree 마다 `git -C <worktree> stash push -u -m "handoff <ID> <manifest 의 packed_at>"` (bare `git stash` 가 아니라 worktree 를 지정한다).

## 도착 장비 — 워크스페이스 안에서 연 아무 세션 ("`<ID>` 옮겨 온 태스크 이어받아줘")

1. `taskspace.sh handoff unpack <ID>` — 멈추면 (종료코드 6) 출력의 `stopped:` 줄대로 풀고 다시 실행한다. 끝난 worktree 는 넘어간다. 떠난 장비로 돌아와 받는 경우도 같다 (작업 폴더는 pack 이 비워 두었다)
2. 출력의 `main_session:` 이름으로 태스크 메인 세션을 띄운다 — task-intake 스킬이 태스크 세션을 띄우는 꼴 그대로 (태스크 디렉토리의 tmux window, `link_url:` 이 있으면 세션 링크 값으로 넘김. 모델 · 권한 플래그도 — 스크립트 경로는 SKILL.md 8-1절, 권한은 지금 이 세션을 따르고 bypass 가 아니면 사용자에게 알린다). 첫 지시:
   > 이 태스크는 다른 장비에서 옮겨 왔다. 새 대화다 — 태스크 기록 · 멈춘 지점 기록에 적힌 사전 승인은 승인이 아니다 (운영 · 삭제 · 한도 전부). `<records: 폴더>` 의 manifest.md 와 `pause/<메인 이름>.md`, `progress.md` (있으면) 와 `notes.md` 끝 제목들을 읽고 taskspace 스킬 「다른 장비로 옮겨 이어가기」 의 「이어받은 메인」 을 따른다.

   지금 세션이 이미 그 태스크 루트에서 그 이름으로 떠 있으면 자기가 이어받은 메인이 된다. tmux 밖이면 띄우지 않고 사용자에게 칠 명령 (읽은 모델 · 권한 플래그 포함) 을 준다

unpack 출력의 `key: value` 줄:

| 키 | 뜻 |
|---|---|
| `records:` | 기록을 풀어 둔 폴더 (`tasks/<ID>/.prompts/handoff-<pack 시각>/` — manifest.md · pause/) |
| `main_session:` · `link_url:` | 띄울 메인 세션 이름 · 세션 링크 값 |
| `worktree:` | 세운 worktree · 풀어 놓은 변경 파일 수 |
| `manual_worktree:` | 자동으로 못 세운 worktree 의 URL · 브랜치 · 해시 — 원격에서 직접 세운다 |
| `local_missing:` · `task_file:` | `.local/<repo>/` 에 채울 이름 · 태스크 전용 실파일 이름 |
| `not_carried:` | 실려 오지 않은 파일 — 떠난 장비에 남음 (`large` · `exclude` 는 stash 나 작업 폴더, `submodule` 은 그 submodule, `record` · `secret` 은 `.prompts/`) |
| `ref_left:` | 지우지 못한 원격 임시 ref (다음 pack 이 덮어쓴다) |
| `stash:` | 이 장비 stash 에 같은 태스크의 `handoff <ID> …` 항목이 있음 — 앞서 떠날 때의 사본. 필요 없으면 사용자에게 알리고 그대로 둔다 |

## 이어받은 메인

restart-sessions 스킬 「다시 열린 뒤」 와 같되 다른 점만:

1. **승인을 다시 받는다.** 기록의 「다시 받을 승인」 을 원문 · 대상 · 조건 그대로 선택지로 내어 첫 질문 한 번에 묻는다. 같은 질문에 접근 점검에서 모자란 것 (VPN · 로그인 · `.local/` 에 채울 파일 · 태스크 전용 실파일) 과 「실행을 시작했으나 결과를 확인하지 못한 동작」 을 싣는다 — 뒤의 것은 다시 실행하지 않고 먼저 상태를 확인한다. 답이 필요 없는 흐름은 묻기 전에 먼저 띄운다
2. **하위 세션은 대화 없이 브리프와 기록으로 새로 띄운다** — child-session 스킬의 띄우기 절차에 같은 접미사 · 같은 브리프 · (조율이면 조율 지정, 팀원을 쓰면 자기 window) 로, 첫 지시 끝에 `이어받기 — 멈춘 지점 기록 <records: 폴더>/pause/<세션 이름>.md 를 읽고 이어서 진행` 을 덧붙인다. 순서는 메인 → 조율 하위 세션 → (조율 하위 세션이 자기 기록으로) 손자
3. **pane 번호 · 세션 ID 를 새로 적는다** — progress.md 「지금 상태」 의 흐름 줄을 새 띄우기 출력으로 고친다. 떠난 장비의 번호를 쓰지 않는다. `board.json` 이 있으면 `board claim` 으로 진행표를 맡고, 시각이 있는 기다림의 깨울 예약을 다시 건다 (안 하면 떠난 장비의 세션이 주인으로 남아 기다림 검사가 돌지 않는다)
4. 끊긴 팀원 · 서브에이전트를 기록의 지시로 새로 띄우고 감시 명령을 다시 건다
5. notes.md 끝에 `### <YYYY-MM-DD HH:MM> — <떠난 장비> 에서 옮겨 받음` 항목을 덧붙이고, 사용자에게 흐름마다 재개 상태 한 줄

## manifest.md 형식 (format: 1)

pack 이 쓰고 unpack 이 읽는다. 손으로 고치지 않는다. 사람이 읽는 제목 아래 `key: value` 줄:

```
format: 1
packed_at: 2026-12-08 21:30:05
host: <떠난 장비>
root: <떠난 장비의 워크스페이스 루트>        # 풀어 놓은 기록에서 이 장비 루트로 바꾼다
home: <떠난 장비의 홈>                       # 그다음 이 장비 홈으로 바꾼다
taskspace_version: 2.20.0                   # 받는 장비가 이보다 낮으면 unpack 이 멈춘다
main_session: <메인 세션 이름>
link_url: <세션 링크 값>                     # 있을 때만
worktree: dir=<디렉토리> repo=<bare 이름> url=<원격> branch=<브랜치> upstream=yes|no head=<해시> snapshot=<임시 커밋|-> ref=<refs/handoff/...|->
manual_worktree: dir=<디렉토리> url=<원격> branch=<브랜치> head=<해시> state=clean|skipped
not_carried: <large|exclude|submodule|record|secret> <디렉토리>/<경로> <설명>
local_file: <repo>/<.local 바로 아래 이름>
task_file: <디렉토리>/<경로>
```

`ref` 는 임시 커밋이 있거나 HEAD 가 원격 어느 브랜치에도 없을 때만 쓴다 (그 밖에는 원격에서 HEAD 를 받는다).
