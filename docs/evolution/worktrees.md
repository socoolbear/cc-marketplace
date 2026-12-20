# worktrees 진화 기록

최신이 위. 형식은 `plugins/harness-improve/skills/harness-improve/SKILL.md` 의 "결정 기록" 절.

## 2026-12-03 — 플러그인 삭제

자료: 하네스 완전 reset (2026-12-03) — 최근 30일 대화 기록 937개 사용 집계와 사용자 판정 (남기는 기준: 안전 장치 / 거의 매주 쓰고 내장으로 대신 못 함 / 남긴 것이 기댐).

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 제거 | 플러그인 전체 (`worktree-refresh`, 30일 4회) 와 마켓플레이스 목록 항목 | 태스크 안에서는 taskspace `sync` (진행 중 브랜치) · `done` → `new` (병합된 브랜치) 로 대신한다 (사용자 결정) | 태스크 밖 worktree 를 자주 맞추게 되면 git 이력에서 되살림 |

## 2026-11-21 — worktree-setup 스킬 삭제 (1.1.0)

자료: 사용 흔적 — 최근 30일 대화 기록에서 worktree-setup 호출 0, worktree-refresh 6회.

| 판정 | 항목 | 근거 | 재검토 조건 |
|---|---|---|---|
| 제거 | worktree-setup 스킬 (`skills/worktree-setup/` 전체) | 여러 repo 작업 공간 준비는 taskspace 가 맡아 겹치고, 쓰지 않았다 (2026-11-21 사용자 승인) | taskspace 없이 여러 repo 작업 공간을 반복해서 손으로 만들게 되면 |
| 기록 | worktree-refresh 는 남김 | 최근 30일 6회 사용 | — |
