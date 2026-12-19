---
name: code-conventions
description: 코드를 새로 쓰거나 고치거나 리뷰할 때, 그리고 repo · 팀 문서에 없는 공통 기본값이 필요할 때 따르는 코드 컨벤션 (보안 · 오류와 로깅 · 테스트 · 프론트 모션 · 커밋과 PR). "코드 컨벤션", "코딩 규칙", "코드 스타일", "보안 규칙", "테스트 규칙", "커밋 메시지 규칙", "UI 모션 규칙" 같은 요청이나 코드를 새로 쓰거나 고치거나 리뷰할 때 사용한다. repo · 팀 문서 (AGENTS.md · CLAUDE.md · harness/CONVENTIONS.md, workspace · 그룹 문서) 에 없는 공통 기본값이 필요할 때 쓰고, 그 문서에 규칙이 있으면 그쪽이 우선이다.
---

# 공통 코드 컨벤션

코드를 다룰 때 repo · 팀 문서에 없는 것의 기본값이다. 아래 지침을 먼저 따르고, 해당하는 규칙만 쓴다.

| 파일 | 다루는 것 |
|---|---|
| [`references/security.md`](references/security.md) | 입력 검증 · 출력 이스케이프 · SQL · 서버 측 권한 검증 · 시크릿 · 파일과 경로 · 주입 |
| [`references/errors-logging.md`](references/errors-logging.md) | 예외 처리 · 오류 분류 · 외부 호출의 타임아웃과 재시도 · 로그와 민감정보 |
| [`references/testing.md`](references/testing.md) | 외부 서비스 격리 · 통과하는 빈 테스트 금지 · 완료 전 실행 · 결정적 테스트 · 경계와 오류 경로 |
| [`references/frontend-motion.md`](references/frontend-motion.md) | 모션을 쓸 때와 쓰지 않을 때 · 시간과 거리 · 줄인 동작 설정 · 바꿀 수 있는 속성 · SSR |
| [`references/commits.md`](references/commits.md) | 커밋과 브랜치 · PR 전 검사 · PR 본문 · 리뷰 코멘트 |

1. 작업 전 그 repo · 팀의 문서 (AGENTS.md · CLAUDE.md · harness/CONVENTIONS.md, workspace · 그룹 문서) 를 먼저 보고, 이 스킬과 다르면 그 문서를 따른다.
2. 이 스킬은 repo 문서에 없는 것의 공통 기본값이다. 린터 · 포매터가 판정하는 것은 도구에 맡긴다.
3. 주변 코드의 관용구를 따른다. 새 패턴을 도입하지 않는다.
4. 언어 · 스택 고유 규칙 (예: 오래된 언어 버전에서 금지된 문법, 프레임워크 폴더 구조, repo 별 파일명 · import 순서 · 린트 설정) 은 이 스킬에 넣지 않고 각 repo · 팀 문서의 예외로 둔다.
5. 해당하는 규칙만 쓴다. 관련 없는 파일은 읽지 않는다.
