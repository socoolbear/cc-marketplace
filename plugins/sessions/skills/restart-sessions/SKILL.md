---
name: restart-sessions
description: 새 Claude Code 버전이 설치된 뒤 ("Update installed · restart to apply"), 열어 둔 Claude 세션과 하위 세션 (자식 · 분기 세션) 을 명령 한 번으로 닫고 같은 자리 (tmux pane · Herdr 터미널) 에서 같은 실행 인자 + --resume 으로 다시 연다. 기본은 실행 중인 버전이 설치된 버전과 다른 세션만, 턴 · 백그라운드 작업이 진행 중인 세션은 끝나길 기다렸다가 닫고, 이 명령을 부른 세션은 맨 마지막에 닫는다. "세션 재시작", "세션 다 다시 열어줘", "새 버전 적용", "restart to apply", "restart-sessions" 같은 요청에 사용한다.
---

# restart-sessions — 세션을 닫고 같은 자리에서 다시 열기

스크립트 (실행 시 **절대 경로로 치환**): `$RESTART` = `${CLAUDE_PLUGIN_ROOT}/skills/restart-sessions/scripts/restart.py`

## 실행

사용자가 이 명령을 부른 것이 실행 요청이다. 되묻지 않고 바로 돌린다.

```bash
python3 "$RESTART"            # 설치된 버전과 다른 세션만
python3 "$RESTART" --all      # 버전과 상관없이 전부
python3 "$RESTART" --dry-run  # 대상과 다시 열 명령만 보기
```

`--only <이름>` (여러 번) 으로 대상을 좁히고, `--timeout <초>` (기본 3600) 로 기다리는 시간을 정한다.

출력 (대상 목록 · 두는 세션과 이유 · 진행 로그 경로) 을 사용자에게 그대로 짧게 전하고 **턴을 끝낸다.** 이 세션이 대상이면 턴이 끝나야 닫히므로 기다리거나 로그를 지켜보지 않는다 — 결과는 다시 열린 뒤 로그에서 본다.

## 동작

- 대상: `~/.claude/sessions/<pid>.json` 의 살아 있는 interactive 세션 중 tmux pane 이나 Herdr 터미널에 있는 것. Remote Control 로만 붙은 세션처럼 자리가 없는 세션은 두고 이유를 출력한다.
- 기록: 닫기 전에 세션 ID · cwd · 실행 인자 · 넘길 환경 변수 (`CLAUDE_*` · `ANTHROPIC_*` — zsh 함수가 명령 앞에 붙인 값 등) · 자리를 `~/.local/state/claude-sessions/restart-<시각>/plan.json` 에 적는다. 진행은 같은 폴더의 `log`.
- 닫기: 세션 상태가 `idle` 일 때만 닫는다. `busy` (턴 진행 중) · `shell` (백그라운드 작업 — 닫으면 함께 끝난다) · `waiting` (권한 · 질문에 사용자 답 대기) 이면 기다린다. 제한 시간을 넘기면 그 세션은 두고, 손으로 다시 열 명령을 로그에 남긴다.
- 순서: 이 명령을 부른 세션은 맨 마지막. 다만 `shell` · `waiting` 으로 오래 기다리는 세션 때문에 묶이지는 않는다 (그런 세션은 일꾼이 계속 기다려 나중에 다시 연다).
- 다시 열기: 원래 인자에서 첫 지시 (`--` 뒤 · 위치 인자) 와 대화를 고르는 플래그 (`--resume` · `--continue` · `--session-id` · `--fork-session` · `--worktree` 등) 를 빼고 `claude --resume <세션 ID>` 로 띄운다. tmux 는 닫기 전에 pane 에 `remain-on-exit` 를 걸고 `respawn-pane` 으로 같은 pane 에 띄운다 (claude 를 바로 실행한 pane 도 자리가 남는다). Herdr 는 claude 가 끝난 뒤 터미널에 남은 셸에 `hc send` 로 명령을 친다.
- 일꾼은 새 프로세스 세션으로 떨어져 돌아서, 부른 세션이 닫혀도 끝까지 간다.

## 알아 둘 것

- 다시 열린 세션은 `ListAgents` 의 ref (`이름 [abc123]`) 가 바뀐다. 자식 세션은 옛 ref 로 보내다 실패하면 `ListAgents` 로 새 ref 를 찾는다 (child-session `references/child.md` 「보고」).
- 켜진 뒤 Shift+Tab 으로 바꾼 권한 모드는 실행 인자에 없어 실행 때 값으로 돌아간다.
- Remote Control 을 켜 두었던 세션은 다시 열린 뒤 켜져 있는지 확인한다 (시험하지 않았다).
- 입력창에 쓰다 만 글은 사라질 수 있다.
