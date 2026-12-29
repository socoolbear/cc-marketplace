#!/bin/bash
# taskspace.sh — bare 저장소 중앙 관리 + tasks/<TASK-ID>/ 격리 작업 환경
#
# 구조:
#   <root>/                 워크스페이스 repo (notes 추적용)
#   ├── .gitignore          .bares/ .local/ shared/ tasks/*/*/ archive/*/*/ — 그 뒤에 태스크 문서 자리 _docs/ 의 바로 아래 md 와 archive 의 달 폴더 안 기록을 다시 추적
#   ├── INDEX.md            태스크 색인 (추적, 생성 파일 — index 가 notes.md 만으로 다시 씀)
#   ├── repos.txt           등록한 repo 목록 (<url>[=<name>] 한 줄씩)
#   ├── requires.txt        선택 — 이 워크스페이스에서 일하는 장비에 있어야 하는 플러그인·경로 선언 (check 가 빠진 것을 알린다.
#                           워크스페이스를 묶는 상위 repo 의 꼭대기에 둬도 된다)
#   ├── .bares/<repo>.git/  bare 저장소 (ignore). info/exclude 에 링크 경로를 등록 (전 worktree 적용)
#   ├── .local/<repo>/      repo 별 로컬 파일 원본 (.env·키·참조 소스, ignore) → worktree 에 심링크
#   ├── shared/             repo 밖에 둬도 되는 공용 자료 (ignore)
#   ├── tasks/CLAUDE.md     작업 지도 (추적, 없으면 init/new 가 템플릿에서 생성. 상위라 worktree 세션에도 실림.
#                           <!-- taskspace:begin/end --> 표식 안쪽만 upgrade 가 관리, 밖은 사용자 영역)
#   ├── tasks/<ID>/         진행 중 — 바로 아래 md (추적: progress.md 지금 판 · notes.md 시간순 기록 · 옛 태스크의 주제 문서) ·
#   │                       _docs/ 태스크 문서 자리 (바로 아래 md 만 추적: 주제 문서 · 진행 파일 · 브리프 · decisions.md) · attachments/ 원문 첨부 (ignore) ·
#   │                       <repo>/ worktree (ignore) · <repo>/.prompts/ 스크래치 (info/exclude)
#   ├── .decide/log/        결정 질문 기록 (추적 — workstyle 기록 훅이 세션마다 쓰고 commit 이 함께 올린다)
#   ├── .handoff/<ID>/      다른 장비로 옮기는 중인 기록 (추적 — handoff pack 이 쓰고 unpack 이 지운다. manifest.md · pause/ · prompts/)
#   └── archive/<YYYY-MM>/<ID>/  끝난 달로 나눈 끝난 태스크 (완료·보류·폐기) — notes.md 등 바로 아래 추적 파일 · _docs/ 의 md 와 하위 폴더 (attachments/ 등, ignore), worktree 없음 (done/hold/abandon 이 이동).
#                           2.34.0 까지의 자리 archive/<ID>/ 도 읽고, upgrade 가 달 폴더로 옮긴다
#
# macOS 기본 bash 3.2 호환 (연관배열·mapfile 사용 금지, 빈 배열은 ${arr[@]+"${arr[@]}"}).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="${SCRIPT_DIR}/../references/notes-template.md"
PROGRESS_TEMPLATE="${SCRIPT_DIR}/../references/progress-template.md"
# 태스크 문서 (references/task-docs.md) — progress.md 상한과, progress.md 가 없을 때 세션 시작 때 알리는 notes.md 크기
PROGRESS_MAX_BYTES=30720       # 30KB — 한 번에 읽는 한도 (이 문체로 약 42KB 부터 막힘) 보다 넉넉히 아래
PROGRESS_MAX_LINE=500          # 한 줄 글자 수
NOTES_NO_PROGRESS_BYTES=40960  # 40KB
COMMIT_DOCS_NOTICE=1           # commit 이 progress.md 상한을 알릴지 — handoff 가 안에서 부를 때는 0
LINK_FIXER="${SCRIPT_DIR}/fix-links.pl"
TASKS_CLAUDE_TEMPLATE="${SCRIPT_DIR}/../references/tasks-claude-template.md"
# 태스크 문서 자리 (2.26.0) — 새 태스크의 주제 문서 · 하위 세션 진행 파일 · 브리프 · decisions.md 를 두는 폴더. 저장소 이름으로 쓸 수 없다
DOCS_DIR="_docs"
# 그 폴더의 바로 아래 md 만 다시 추적하는 줄 묶음 — tasks/*/*/ · archive/*/*/ 뒤에 와야 풀린다. 하위 폴더 · md 가 아닌 파일은 계속 무시
# (비밀 값 · 스크래치가 _docs/ 아래에 놓여도 push 되지 않게). 사용자가 숨긴 태스크 (tasks/<ID>/ 줄) 는 부모 폴더가 무시돼 되살아나지 않는다
DOCS_IGNORE_LINES="!tasks/*/${DOCS_DIR}/
tasks/*/${DOCS_DIR}/*
!tasks/*/${DOCS_DIR}/*.md
!archive/*/${DOCS_DIR}/
archive/*/${DOCS_DIR}/*
!archive/*/${DOCS_DIR}/*.md"
GITIGNORE_LINES=".bares/
.local/
shared/
tasks/*/*/
archive/*/*/
${DOCS_IGNORE_LINES}"
# archive 하위 폴더 제외 줄 (2.8.0 의 archive/*/attachments/ 를 2.21.0 에서 넓힘) — 기존 워크스페이스에는 require_root 가
# 이 줄과 태스크 문서 자리 줄 묶음만 채운다 (나머지 줄은 init 이 넣는다). tasks/ 에서 tasks/*/*/ 로 무시되던 하위 폴더가 archive 로 옮겨진 뒤 커밋되지 않게
ARCHIVE_IGNORE_LINE="archive/*/*/"
# archive 의 달 폴더 (2.35.0) — 끝난 태스크를 archive/<YYYY-MM>/<ID>/ 에 둔다. 위 줄이 달 폴더 안을 모두 무시하므로 태스크 폴더를 다시 풀고,
# 그 하위 폴더와 _docs/ 는 archive/<ID>/ 때와 같게 한다. 문서 자리 줄 뒤에 와야 한다. 옮기는 명령이 옮기기 직전에만 채운다 (fill_month_rules)
MONTH_GLOB="[0-9][0-9][0-9][0-9]-[0-9][0-9]"
MONTH_RE='^[0-9]{4}-(0[1-9]|1[0-2])$'
MONTH_IGNORE_LINES="!archive/${MONTH_GLOB}/*/
archive/${MONTH_GLOB}/*/*/
!archive/${MONTH_GLOB}/*/${DOCS_DIR}/
archive/${MONTH_GLOB}/*/${DOCS_DIR}/*
!archive/${MONTH_GLOB}/*/${DOCS_DIR}/*.md"

# 표식(<!-- taskspace:begin/end -->) 도입 전, 정확히 이 내용이었던 tasks/CLAUDE.md 의 해시 목록
# (끝 개행 차이 무시, content_hash 로 계산). upgrade 가 "사용자가 안 고친 구버전 원본"인지 판별하는 데만 쓴다.
#   644d58437e0d17644a1e82f976f4760880df8ad8d7157182a1726f515e0ea728 — 커밋 2980e71 "taskspace 1.3.0" 의 원본 (표식 도입 전)
CLAUDE_LEGACY_HASHES="644d58437e0d17644a1e82f976f4760880df8ad8d7157182a1726f515e0ea728"

ROOT=""
UPGRADE_DEFERRED="upgrade 를 미뤘습니다"                  # 원격 때문에 시작하지 못한 upgrade 의 끝줄 — 같은 저장소의 다른 그룹도 같은 이유로 멈춘다
UPGRADE_UNMOVABLE_LABEL="수동 처리 필요(옮길 수 없음)"   # upgrade 요약에서 옮기지 못한 태스크 앞에 붙는 말
MONTH_RULES_OK=0   # 달 폴더 규칙이 옛 자리와 같다고 한 번 확인했으면 1 (upgrade 가 태스크마다 다시 묻지 않게)

log() { printf '%s\n' "$*" >&2; }
die() { local code=$1; shift; log "❌ $*"; exit "${code}"; }

usage() {
  cat >&2 <<'EOF'
사용법: taskspace.sh <서브커맨드> [인자...]

  root                                       루트 절대경로 출력 (아무것도 만들지 않음)
  init [<dir>] [<url>[=<name>]...]           최초 세팅 (디렉토리 · git init · .gitignore · tasks/CLAUDE.md · bare 등록)
  add  [<url>[=<name>]...]                   bare 등록. 인자 없으면 repos.txt 의 미등록 항목 전부 (이름 _docs 는 태스크 문서 자리라 거부)
  repos                                      등록된 repo 와 기본 브랜치 · 열린 worktree 수
  new  <TASK-ID|next> [--slug <슬러그>] [--title <제목>] [<repo>[=<branch>]...]
                                             태스크 생성 + worktree + notes.md · progress.md + 심링크. next 는 다음 번호 자동 배정,
                                             슬러그가 있으면 브랜치 feature/<ID>-<슬러그> (번호만인 ID 는 슬러그 필수).
                                             repo 를 빼면 두 문서만 만든다 (repo 미정 조사 태스크, 나중에 new <ID> <repo>).
                                             progress.md 는 notes.md 를 새로 만들 때만 만든다
  link [<TASK-ID> [<repo>...]]               .local/<repo>/ 를 worktree 에 상대 심링크 (디렉토리 통째 가능). 인자 없으면 전 태스크
  migrate <repo> <checkout> <rel-path>...    기존 체크아웃의 gitignore 된 파일을 .local/<repo>/ 로 복사 (원본은 그대로)
  sync <TASK-ID> [<repo>...] [--rebase]      worktree 에 origin/<기본 브랜치> 반영 (merge 기본)
  done <TASK-ID> [--merged] [--discard-untracked] [--keep-branch] [--delete-branch] [--force]
                                             worktree 제거. worktree 가 하나도 안 남으면 notes.md 에 완료 기록 후
                                             tasks/<ID> → archive/<끝난 달>/<ID> 이동. 안전 검사 통과 시에만.
                                             기본으로 로컬 브랜치와, 기본 브랜치에 병합이 확인된 경우 원격 브랜치까지 삭제
                                             --keep-branch 는 브랜치를 남긴다 (--delete-branch 는 호환용으로 같은 뜻)
  hold <TASK-ID> [--reason <사유>] [--discard-untracked] [--force]
                                             보류. worktree 제거 + notes.md 에 보류 기록·보존 브랜치 후 archive/ 로 이동.
                                             --merged · --delete-branch · --keep-branch 는 지원하지 않음 (재개를 위해 브랜치를 남긴다)
  abandon <TASK-ID> [--reason <사유>] [--discard-untracked] [--delete-branch] [--force]
                                             폐기. hold 와 같되 --delete-branch 로 로컬 브랜치만 삭제 가능 (원격 브랜치는 지우지 않음).
                                             --merged 는 지원하지 않음
  resume <TASK-ID> [<repo>[=<branch>]...]    archive 의 태스크 (달 폴더 · 옛 자리) → tasks/<ID> 이동 + 재개 기록. repo 인자가 없으면
                                             보존 브랜치로 worktree 재생성 (없으면 이동만)
  list                                       tasks/ 목록 (TITLE 은 notes.md 첫 줄). 끝에 archive 요약 · index 실행
  index                                      루트의 INDEX.md 재생성 (진행 중 · 보류 · 폐기 · 완료 섹션. new · done · list 끝에 자동 실행)
  commit <TASK-ID> [-m <메시지>]             워크스페이스 repo 에 이 태스크의 기록 (tasks/<ID> · archive 의 <ID> · INDEX.md ·
                                             .decide/log · manifest.md 가 있는 .handoff/<ID> · taskspace 가 줄을 더한 .gitignore 중
                                             바뀐 것) 만 커밋하고 원격이 있으면 push
                                             (원격이 앞서면 합친 뒤 다시, 다른 세션의 미커밋 변경은 건드리지 않음).
                                             이번 커밋에 든 progress.md 가 상한 (30KB · 한 줄 500자) 을 넘으면 한 줄 알림.
                                             _docs/ 의 md 에 비밀 값 꼴이 있으면 그 파일만 빼고 알림
  docs <TASK-ID>                             태스크 폴더 바로 아래와 태스크 문서 자리 (_docs/) 의 md 마다 크기 · 줄 수 · 가장 긴 줄
                                             (같은 이름 · 문서 자리 줄과 어긋난 자리를 알림), progress.md 는 상한 초과 여부와 절별 크기 (읽기 전용)
  statusline-link <TASK-ID> [<주소>]         status line 링크 파일 (tasks/<ID>/.statusline-link) — 주소가 없으면 읽어 한 줄 출력
                                             (파일이 없으면 출력 없음), 있으면 쓴다 (덮어씀, http(s) 주소만). status line 은
                                             환경변수 STATUSLINE_LINK_URL 이 없을 때 이 파일을 읽는다
  handoff pack <TASK-ID> --main <메인 세션 이름> [--skip <디렉토리>]... [--exclude <디렉토리>:<경로>]...
               [--include-large] [--allow-secrets] [--dry-run]
                                             다른 장비로 옮기기. 커밋 안 한 변경을 HEAD 위의 임시 커밋으로 만들어 코드 repo 원격의
                                             refs/handoff/<ID>/<디렉토리> 에 올리고, 기록 (.prompts/ 의 md · .handoff/<ID>/pause/) 을
                                             .handoff/<ID>/ 로 커밋 · push 한 뒤 작업 폴더를 stash 로 비운다
  handoff unpack <TASK-ID> [--dry-run]       옮겨 온 태스크를 이 장비에 세운다 (같은 HEAD · 같은 커밋 안 한 변경 · 기록 복원).
                                             다 되면 원격 임시 ref 와 .handoff/<ID> 를 지우고 커밋 · push
  upgrade                                    플러그인 업데이트를 워크스페이스에 반영 (멱등). 원격을 먼저 합친 뒤 끝난 태스크를
                                             archive/<끝난 달>/ 로, 색인을 루트로 옮기고 tasks/CLAUDE.md 표식 블록을 최신화해
                                             그 변경만 커밋 · push. 원격을 확인 · 합치지 못하면 아무것도 바꾸지 않음. 자동 실행 안 됨.
                                             한 저장소에 워크스페이스가 여럿이면 (꼭대기와 바로 아래 폴더) 어디서 불러도 모두 차례로 처리하고
                                             그룹마다 한 줄로 요약 (하나라도 멈추거나 옮기지 못한 태스크가 있으면 종료코드 1).
                                             하나만 하려면 TASKSPACE_ROOT=<그룹 폴더>
  check                                      upgrade 가 필요하거나 requires.txt 의 필수 항목이 이 장비에 없으면 각각 한 줄로 출력.
                                             cwd 가 태스크 안이고 하위 세션이 아니면 progress.md 가 상한을 넘었거나
                                             (없고 notes.md 가 40KB 를 넘으면) 한 줄
                                             (읽기 전용, 세션 시작 훅용). 워크스페이스 밖이거나 알릴 것이 없으면 아무것도 출력하지 않는다.
                                             워크스페이스를 묶은 저장소의 꼭대기에서는 upgrade 가 남은 그룹 이름만 한 줄로.
                                             항상 종료코드 0
  requires                                   requires.txt 의 선언 전체 (optional 포함) 와 이 장비의 상태를 표로 출력 (읽기 전용, 항상 종료코드 0)

환경변수: TASKSPACE_ROOT (루트 고정) · TASKSPACE_REQUIRES_SKIP (요구 점검에서 뺄 대상을 공백으로 나눠 — requires.txt 에 적힌 글자 그대로, all 이면 전부)

종료코드: 1 인자 오류 · 2 루트 없음 · 3 repo 미지정 · 4 done/hold/abandon 차단 · 5 sync 미완료 · 6 handoff 멈춤 (출력의 사유를 풀고 다시)
EOF
  exit 1
}

# ---------------------------------------------------------------- 공통

# 루트 마커: .bares/ 디렉토리 또는 repos.txt (워크스페이스 repo 를 clone 한 직후엔 .bares/ 가 없다)
is_root() { [[ -d "$1/.bares" || -f "$1/repos.txt" ]]; }

find_root() {
  if [[ -n "${TASKSPACE_ROOT:-}" ]]; then
    is_root "${TASKSPACE_ROOT}" || { log "TASKSPACE_ROOT 가 taskspace 루트가 아닙니다 (.bares/ 또는 repos.txt 없음): ${TASKSPACE_ROOT}"; return 1; }
    (cd "${TASKSPACE_ROOT}" && pwd)
    return 0
  fi

  local dir
  dir="$(pwd)"

  while true; do
    if is_root "${dir}"; then
      printf '%s\n' "${dir}"
      return 0
    fi
    [[ "${dir}" == "/" ]] && return 1
    dir="$(dirname "${dir}")"
  done
}

# 저장소 꼭대기 자신과 바로 아래 폴더 가운데 세팅된 taskspace 루트 (tasks/ 가 있음) 를 한 줄씩. 다른 git 저장소 · worktree 인 폴더는 뺀다
repo_roots() {
  local top=$1 dir

  if is_root "${top}" && [[ -d "${top}/tasks" ]]; then
    printf '%s\n' "${top}"
  fi

  for dir in "${top}"/*/; do
    dir="${dir%/}"
    [[ -d "${dir}/tasks" && ! -L "${dir}" && ! -e "${dir}/.git" ]] || continue
    ! is_root "${dir}" || printf '%s\n' "${dir}"
  done
}

# 루트를 찾기만 한다 (아무것도 만들지 않는다) — 경로만 묻는 root 서브커맨드
find_root_or_die() {
  ROOT="$(find_root)" || die 2 "taskspace 루트 (.bares/ 또는 repos.txt 가 있는 디렉토리) 를 찾지 못했습니다. 'taskspace.sh init [<dir>] [<url>...]' 로 최초 세팅하세요."
  log "📁 root: ${ROOT}"
}

locate_root() {
  find_root_or_die
  mkdir -p "${ROOT}/.bares" "${ROOT}/tasks"
}

# 루트를 찾고, 되돌리기 쉬운 반영 (archive 하위 폴더 제외 규칙 한 줄 · 태스크 문서 자리 줄 묶음) 은 바로 채운다 — 다른 장비에서
# upgrade 를 잊어도 채워지게. archive 줄을 먼저 넣는다 — 문서 자리 줄 뒤에 오면 풀어 둔 archive/*/_docs/ 를 다시 막는다.
# 경로만 묻는 root 서브커맨드는 find_root_or_die 를 써서 폴더 · 파일을 만들지 않는다. 쓰기에 실패해도 (읽기 전용 등) 명령은 계속한다
require_root() {
  locate_root
  clean_stale_temps
  fill_default_ignores
}

# 강제로 끝난 명령이 남긴 임시 파일 (<파일>.tmp.<pid>) 을 치운다. 다 쓴 뒤 이름을 바꾸는 방식이라 원본은 따로 있다.
# 이 스크립트가 쓰는 이름이고, 추적하지 않고, 그 프로세스가 끝난 것만
clean_stale_temps() {
  local file ended

  for file in "${ROOT}"/{INDEX.md,.gitignore}.tmp.* "${ROOT}"/tasks/{INDEX.md,CLAUDE.md}.tmp.* \
    "${ROOT}"/{tasks,archive}/*/{notes.md,.statusline-link}.tmp.* "${ROOT}"/archive/*/*/{notes.md,.statusline-link}.tmp.* \
    "${ROOT}"/{tasks,archive}/*/*.fix-links.tmp.* "${ROOT}"/{tasks,archive}/*/"${DOCS_DIR}"/*.fix-links.tmp.* \
    "${ROOT}"/archive/*/*/*.fix-links.tmp.* "${ROOT}"/archive/*/*/"${DOCS_DIR}"/*.fix-links.tmp.*; do
    [[ -f "${file}" && "${file}" =~ \.tmp\.([0-9]+)$ ]] || continue
    ended="${BASH_REMATCH[1]}"
    # ps 를 쓸 수 없는 환경에서는 모두 끝난 것처럼 보인다 — 자기 자신이 보일 때만 믿는다
    ps -p "$$" >/dev/null 2>&1 || return 0
    ! ps -p "${ended}" >/dev/null 2>&1 || continue
    [[ -z "$(git -C "${ROOT}" ls-files -- "${file}" 2>/dev/null)" ]] || continue
    rm -f -- "${file}" 2>/dev/null || true
  done
}

fill_default_ignores() {
  local line failed=0

  if gitignore_needs_update; then
    if insert_before_docs_lines "${ROOT}/.gitignore" "${ARCHIVE_IGNORE_LINE}" 2>/dev/null; then
      log "🙈 .gitignore: archive 하위 폴더 제외 규칙 추가 (${ARCHIVE_IGNORE_LINE}) — 워크스페이스 repo 에 미커밋 변경"
    else
      log "⚠️  .gitignore 에 archive 하위 폴더 제외 규칙을 넣지 못했습니다 (쓰기 불가) — 계속 진행"
    fi
  fi

  docs_ignore_needs_update || return 0

  while IFS= read -r line; do
    ensure_line "${ROOT}/.gitignore" "${line}" 2>/dev/null || failed=1
  done <<< "${DOCS_IGNORE_LINES}"

  if [[ "${failed}" -eq 0 ]]; then
    log "🙈 .gitignore: 태스크 문서 자리 (${DOCS_DIR}/ 바로 아래 md) 추적 규칙 추가 — 워크스페이스 repo 에 미커밋 변경"
  else
    log "⚠️  .gitignore 에 태스크 문서 자리 추적 규칙을 넣지 못했습니다 (쓰기 불가) — 계속 진행"
  fi
}

validate_id() {
  local id=$1

  [[ "${id}" != "next" ]] || die 1 "TASK-ID 'next' 는 예약어입니다 (new next 로 다음 번호 자동 배정)"
  [[ "${id}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
    || die 1 "TASK-ID 형식 오류: '${id}' (허용: ^[A-Za-z0-9][A-Za-z0-9._-]*$)"
  [[ ! "${id}" =~ ^[0-9]{4}-[0-9]{2}$ ]] \
    || die 1 "TASK-ID 로 연-월 꼴은 쓸 수 없습니다: '${id}' (archive 의 달 폴더와 구분할 수 없음)"
  git check-ref-format --branch "feature/${id}" >/dev/null 2>&1 \
    || die 1 "TASK-ID 가 브랜치명으로 부적합합니다: '${id}'"
}

# 폴더 이름이 archive 의 달 폴더 꼴 (YYYY-MM) 이면 0
is_month() {
  [[ "$1" =~ ${MONTH_RE} ]]
}

# archive 의 태스크 폴더 절대 경로를 한 줄씩 — 옛 자리 archive/<ID> 와 달 폴더 archive/<YYYY-MM>/<ID>. notes.md 가 없는 폴더도 낸다
archive_dirs() {
  local dir child

  for dir in "${ROOT}"/archive/*/; do
    [[ -d "${dir}" ]] || continue
    dir="${dir%/}"

    if ! is_month "${dir##*/}"; then
      printf '%s\n' "${dir}"
      continue
    fi

    for child in "${dir}"/*/; do
      [[ ! -d "${child}" ]] || printf '%s\n' "${child%/}"
    done
  done
}

# 끝난 태스크 (notes.md 가 있는 폴더) 의 절대 경로를 한 줄씩. notes.md 가 없는 폴더는 다른 장비에서 옮겨진 뒤 남은 것이다
archived_task_dirs() {
  local dir

  while IFS= read -r dir; do
    [[ ! -f "${dir}/notes.md" ]] || printf '%s\n' "${dir}"
  done < <(archive_dirs)
}

# 끝난 태스크 <ID> 의 자리를 모두 한 줄씩 (ROOT 기준)
archived_places() {
  local id=$1 dir

  # shellcheck disable=SC2231
  for dir in "${ROOT}/archive/${id}" "${ROOT}"/archive/${MONTH_GLOB}/"${id}"; do
    [[ -f "${dir}/notes.md" ]] || continue
    dir="${dir#"${ROOT}/"}"
    [[ "${dir}" == "archive/${id}" ]] || is_month "$(basename "$(dirname "${dir}")")" || continue
    printf '%s\n' "${dir}"
  done
}

# 끝난 태스크 <ID> 의 자리 (ROOT 기준) — 없으면 출력 없음. 둘 이상이면 고르지 않고 멈춘다. 부르는 쪽은 `|| exit 1` 을 붙인다 (서브셸의 die)
find_archived() {
  local id=$1 places

  places="$(archived_places "${id}")"
  [[ "${places}" != *$'\n'* ]] \
    || die 1 "같은 TASK-ID 가 archive 의 여러 자리에 있습니다: $(paste -sd ' ' - <<< "${places}") — 하나만 남긴 뒤 다시 실행하세요"
  [[ -z "${places}" ]] || printf '%s\n' "${places}"
}

# upgrade 가 tasks/<id> 를 done 경로로 archive 에 옮길 수 있으면 0 — ID 가 유효하고, 완료 일시에서 달을 알 수 있고, 옮길 자리가 비었을 때.
# validate_id 는 die 하므로 서브셸에서 돌려 판정만 받는다
legacy_movable() {
  local id=$1 month

  ( validate_id "${id}" ) >/dev/null 2>&1 || return 1
  month="$(month_of "$(notes_field "${ROOT}/tasks/${id}/notes.md" '완료 일시')")"
  [[ -n "${month}" && -z "$(archived_places "${id}")" && ! -e "${ROOT}/archive/${month}/${id}" ]]
}

# 옛 자리의 끝난 태스크 archive/<id> 를 옮길 달. 옮길 수 없으면 (ID 형식 · 종료 일시 없음 · 옮길 자리에 이미 있음) 출력 없음
movable_month() {
  local id=$1 month

  month="$(month_of "$(finished_at "${ROOT}/archive/${id}/notes.md")")"
  [[ -n "${month}" && ! -e "${ROOT}/archive/${month}/${id}" ]] || return 0
  ( validate_id "${id}" ) >/dev/null 2>&1 || return 0
  [[ "$(archived_places "${id}")" == "archive/${id}" ]] || return 0
  printf '%s\n' "${month}"
}

validate_slug() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] \
    || die 1 "슬러그 형식 오류: '$1' (영문 소문자·숫자·하이픈 kebab-case)"
}

# tasks/ · archive/ (달 폴더 안 포함) 의 번호형 디렉토리 (<접두사><숫자>) 중 최대 번호 +1 을 3자리로. 접두사는 계승하되 둘 이상 섞이면 거부.
# 이슈 트래커 키 형식 (대문자 접두사 + '-', 예: PAY-123) 은 거부 — 그 번호는 트래커가 정하므로 +1 하면 가짜 키가 된다
next_id() {
  local d base prefix num max=0 seen=0 first_prefix=""

  # notes.md 가 없는 폴더도 센다 — 다른 장비에서 쓴 번호를 다시 쓰지 않게
  while IFS= read -r d; do
    [[ -d "${d}" ]] || continue
    base="$(basename "${d}")"
    [[ "${base}" =~ ^([A-Za-z._-]*)([0-9]+)$ ]] || continue
    prefix="${BASH_REMATCH[1]}"
    num=$((10#${BASH_REMATCH[2]}))

    if [[ "${seen}" -eq 0 ]]; then
      first_prefix="${prefix}"
      seen=1
    elif [[ "${prefix}" != "${first_prefix}" ]]; then
      die 1 "번호형 TASK-ID 의 접두사가 섞여 있어 next 를 정할 수 없습니다 ('${first_prefix}' 와 '${prefix}') — ID 를 직접 지정하세요"
    fi
    [[ "${num}" -gt "${max}" ]] && max="${num}"
  done < <(printf '%s\n' "${ROOT}"/tasks/*/; archive_dirs)

  if [[ "${first_prefix}" =~ ^[A-Z][A-Z0-9]*-$ ]]; then
    die 1 "TASK-ID 가 이슈 트래커 키 형식 ('${first_prefix}<번호>') 이라 next 로 번호를 지어낼 수 없습니다 — ID 를 직접 지정하세요"
  fi

  printf '%s%03d\n' "${first_prefix}" "$((max + 1))"
}

# notes.md 헤더 (첫 '## ' 제목 전까지). 헤더 필드는 여기서만 찾는다 — 본문의 '- 상태: …' 같은 줄과 섞이지 않게
notes_header() {
  awk '/^## /{ exit } { print }' "$1"
}

# notes.md 헤더의 '- <라벨>: <값>' 줄에서 값 (없으면 빈 문자열)
notes_field() {
  local notes=$1 label=$2 line

  [[ -f "${notes}" ]] || return 0
  line="$(notes_header "${notes}" | grep -m1 -- "^- ${label}:" || true)"
  line="${line#*:}"
  line="${line# }"
  printf '%s\n' "${line}"
}

# '2026-12-29 19:19' 꼴 일시의 달 (2026-12). 꼴이 아니면 출력 없음
month_of() {
  local month=${1:0:7}

  is_month "${month}" || return 0
  printf '%s\n' "${month}"
}

# 끝난 태스크 notes.md 의 상태에 맞는 종료 일시 (없으면 빈 줄). 세션 시작 점검이 부르므로 머리말만 한 번 읽는다
finished_at() {
  awk '
    /^## / { exit }
    /^- (상태|완료 일시|보류 일시|폐기 일시):/ {
      label = $0; sub(/^- /, "", label); sub(/:.*/, "", label)
      if (label in value) next
      line = $0; sub(/^[^:]*:[ ]*/, "", line); value[label] = line
    }
    END {
      # 한글끼리는 == 로 견주지 않는다 — macOS awk 는 UTF-8 로케일에서 서로 다른 한글을 같다고 본다
      kind = value["상태"] ~ /^(보류|폐기)$/ ? value["상태"] : "완료"
      print value[kind " 일시"]
    }
  ' "$1"
}

# notes.md 첫 '# ' 줄에서 '<ID> — ' 접두사를 뗀 제목. 없거나 ID 와 같으면 '-'
notes_title() {
  local notes=$1 id=$2 title

  title="$(grep -m1 '^# ' "${notes}" 2>/dev/null || true)"
  title="${title#\# }"
  [[ "${title}" == "${id} — "* ]] && title="${title#"${id} — "}"
  [[ -n "${title}" && "${title}" != "${id}" ]] || title="-"
  printf '%s\n' "${title}"
}

# notes.md 의 '- 관련 repo:' 줄에 '<name> (<branch>)' 를 없을 때만 덧붙인다. 줄 자체가 없으면 건드리지 않는다
notes_add_repo() {
  local notes=$1 name=$2 br=$3 tmp

  [[ -f "${notes}" ]] || return 0
  notes_header "${notes}" | grep -q -- '^- 관련 repo:' || return 0
  notes_header "${notes}" | grep -m1 -- '^- 관련 repo:' | grep -qF -- " ${name} (" && return 0

  tmp="${notes}.tmp.$$"
  awk -v item="${name} (${br})" '
    /^## / { done = 1 }
    !done && /^- 관련 repo:/ { sub(/[[:space:]]+$/, ""); $0 = $0 ($0 ~ /:$/ ? " " : ", ") item; done = 1 }
    { print }
  ' "${notes}" > "${tmp}"
  mv -- "${tmp}" "${notes}"
}

# notes.md 헤더에 '- <라벨>: <값>' 줄들을 순서대로 추가 (헤더에 라벨이 이미 있으면 그 줄은 건너뜀, 보존).
# '- 생성 일시:' 줄 뒤에 삽입, 없으면 첫 '## ' 제목 앞에, 그것도 없으면 끝에. 인자: notes label1 value1 [label2 value2 ...]
# (awk -v 는 값에 개행이 섞이면 일부 awk 구현에서 깨져서 순수 bash 로 처리)
notes_set_fields() {
  local notes=$1 header tmp line inserted=0 i
  local labels=() values=()
  shift

  [[ -f "${notes}" ]] || return 0

  header="$(notes_header "${notes}")"
  while [[ $# -ge 2 ]]; do
    grep -q -- "^- $1:" <<< "${header}" || { labels+=("$1"); values+=("$2"); }
    shift 2
  done
  [[ ${#labels[@]} -gt 0 ]] || return 0

  tmp="${notes}.tmp.$$"
  : > "${tmp}"
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ "${inserted}" -eq 0 && "${line}" == "## "* ]]; then
      for ((i = 0; i < ${#labels[@]}; i++)); do
        printf -- '- %s: %s\n' "${labels[i]}" "${values[i]}" >> "${tmp}"
      done
      inserted=1
    fi
    printf '%s\n' "${line}" >> "${tmp}"
    if [[ "${inserted}" -eq 0 && "${line}" == "- 생성 일시:"* ]]; then
      for ((i = 0; i < ${#labels[@]}; i++)); do
        printf -- '- %s: %s\n' "${labels[i]}" "${values[i]}" >> "${tmp}"
      done
      inserted=1
    fi
  done < "${notes}"

  if [[ "${inserted}" -eq 0 ]]; then
    for ((i = 0; i < ${#labels[@]}; i++)); do
      printf -- '- %s: %s\n' "${labels[i]}" "${values[i]}" >> "${tmp}"
    done
  fi

  mv -- "${tmp}" "${notes}"
}

# notes.md 헤더에서 '- <라벨>: ...' 줄들을 제거 (없으면 통과). 인자: notes label...
notes_remove_fields() {
  local notes=$1 tmp pattern=""
  shift

  [[ -f "${notes}" ]] || return 0

  while [[ $# -ge 1 ]]; do
    pattern="${pattern}${pattern:+|}^- $1:"
    shift
  done
  [[ -n "${pattern}" ]] || return 0

  tmp="${notes}.tmp.$$"
  awk -v pat="${pattern}" '
    /^## / { body = 1 }
    body || $0 !~ pat
  ' "${notes}" > "${tmp}"
  mv -- "${tmp}" "${notes}"
}

# notes.md 헤더의 '- 재개 기록:' 줄에 항목을 추가 (이미 있으면 '; ' 로 이어 붙임, 없으면 새로 만듦)
notes_append_resume_record() {
  local notes=$1 entry=$2 tmp

  [[ -f "${notes}" ]] || return 0

  if notes_header "${notes}" | grep -q -- '^- 재개 기록:'; then
    tmp="${notes}.tmp.$$"
    awk -v add="${entry}" '
      /^## / { body = 1 }
      !body && /^- 재개 기록:/ { sub(/[[:space:]]+$/, ""); $0 = $0 "; " add }
      { print }
    ' "${notes}" > "${tmp}"
    mv -- "${tmp}" "${notes}"
  else
    notes_set_fields "${notes}" "재개 기록" "${entry}"
  fi
}

# tasks/CLAUDE.md 가 없을 때만 템플릿에서 만든다 (사용자 수정 보존)
ensure_tasks_claude() {
  [[ -f "${ROOT}/tasks/CLAUDE.md" ]] && return 0
  [[ -f "${TASKS_CLAUDE_TEMPLATE}" ]] || die 1 "템플릿이 없습니다: ${TASKS_CLAUDE_TEMPLATE}"
  cp -- "${TASKS_CLAUDE_TEMPLATE}" "${ROOT}/tasks/CLAUDE.md"
  log "🗺️  tasks/CLAUDE.md 생성"
}

# 파일 내용의 sha256 (끝 개행 차이는 무시 — $() 이 command substitution 에서 trailing newline 을 없애 준다)
content_hash() {
  printf '%s' "$(cat "$1")" | shasum -a 256 | awk '{print $1}'
}

# 온전한 표식 한 쌍이 있으면 0 — 시작·끝 표식이 각각 정확히 한 줄씩 (그 줄에 표식만) 있고 시작이 앞.
# 이때만 블록을 비교·교체한다. 본문에서 표식 문자열을 언급한 줄, 끝 공백·CR 이 붙은 표식 줄, 짝이 안 맞는 표식을
# 표식으로 다루면 블록 비교가 영영 어긋나거나 교체할 때 사용자 영역이 지워진다
claude_markers_intact() {
  awk '
    $0 == "<!-- taskspace:begin -->" { begins++; if (!begin_line) begin_line = NR }
    $0 == "<!-- taskspace:end -->"   { ends++;   if (!end_line)   end_line = NR }
    END { exit !(begins == 1 && ends == 1 && begin_line < end_line) }
  ' "$1"
}

# '<!-- taskspace:begin -->' ~ '<!-- taskspace:end -->' 사이 내용만 추출 (표식 없으면 아무것도 출력하지 않음)
claude_marker_block() {
  [[ -f "$1" ]] || return 0
  awk '$0 == "<!-- taskspace:begin -->"{f=1; next} $0 == "<!-- taskspace:end -->"{f=0} f' "$1"
}

# file 의 표식 블록을 new_block(멀티라인 문자열) 으로 교체 (표식 밖은 그대로 보존). 순수 bash — awk -v 는
# 값에 개행이 섞이면 일부 awk 구현(macOS 기본)에서 깨진다 (notes_set_fields 와 같은 이유)
replace_marker_block() {
  local file=$1 new_block=$2 tmp line skip=0

  tmp="${file}.tmp.$$"
  : > "${tmp}"
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ "${line}" == "<!-- taskspace:begin -->" ]]; then
      printf '%s\n' "${line}" >> "${tmp}"
      printf '%s\n' "${new_block}" >> "${tmp}"
      skip=1
      continue
    fi
    [[ "${line}" == "<!-- taskspace:end -->" ]] && skip=0
    [[ "${skip}" -eq 1 ]] || printf '%s\n' "${line}" >> "${tmp}"
  done < "${file}"
  mv -- "${tmp}" "${file}"
}

# upgrade 가 tasks/CLAUDE.md 를 실제로 바꿀 수 있으면 0 — 파일 없음 · 온전한 표식 안쪽이 템플릿과 다름 · 표식 도입 전 원본 그대로.
# 온전한 표식 없이 사용자가 고친 파일은 upgrade 가 건드리지 않으므로 1 (upgrade_tasks_claude 의 분기와 맞춘다)
claude_upgradable() {
  local file="${ROOT}/tasks/CLAUDE.md" hash

  [[ -f "${file}" ]] || return 0

  if claude_markers_intact "${file}"; then
    if [[ "$(claude_marker_block "${file}")" == "$(claude_marker_block "${TASKS_CLAUDE_TEMPLATE}")" ]]; then
      return 1
    fi

    return 0
  fi

  hash="$(content_hash "${file}")"
  case " ${CLAUDE_LEGACY_HASHES} " in
    *" ${hash} "*) return 0 ;;
  esac

  return 1
}

# upgrade 가 필요한 사유를 한 줄씩 stdout 으로 (없으면 출력 없음). 읽기 전용 — 항상 exit 0
# 세션 시작마다 도는 검사라 싸게 유지한다 — 레거시 태스크는 첫 건에서 끊고, worktree 유무는 fork 없이 본다.
# 사유는 upgrade (또는 다음 명령) 가 실제로 없앨 수 있는 것만 낸다 — 못 없애는 사유는 안내가 끝나지 않는다
upgrade_reasons() {
  local notes d sub idle finished here dir id month old_task="" leftover=""

  here="$(pwd)/"

  # grep 한 번으로 후보 (완료 일시 줄이 있는 notes.md) 만 추린 뒤, 후보에 대해서만 worktree 유무와 헤더 필드를 확인한다
  while IFS= read -r notes; do
    d="${notes%notes.md}"
    # 현재 디렉토리가 그 태스크 안이면 upgrade 가 건너뛰므로 사유로 내지 않는다
    case "${here}" in
      "${d}"*) continue ;;
    esac

    # upgrade 가 옮기지 못하는 태스크 (ID 형식 오류 · archive 에 같은 ID · 달을 모름 · 새 자리가 무시됨) 도 사유로 내지 않는다
    legacy_movable "$(basename "${d}")" || continue
    month_place_usable || break
    finished="$(notes_field "${notes}" '완료 일시')"
    ! is_move_exposing "tasks/$(basename "${d}")" "archive/$(month_of "${finished}")/$(basename "${d}")" || continue

    idle=1
    for sub in "${d}"*/; do
      if [[ -f "${sub}.git" ]]; then
        idle=0
        break
      fi
    done
    [[ "${idle}" -eq 1 ]] || continue

    if [[ -n "${finished}" ]]; then
      printf 'archive 로 옮길 완료 태스크 있음\n'
      break
    fi
  done < <(grep -l -- '^- 완료 일시:' "${ROOT}"/tasks/*/notes.md 2>/dev/null)

  for dir in "${ROOT}"/tasks/*/; do
    dir="${dir%/}"
    [[ -d "${dir}" && ! -f "${dir}/notes.md" ]] || continue
    case "${here}" in
      "${dir}/"*) continue ;;
    esac

    ! leftover_mergeable "tasks/${dir##*/}" || { leftover="있음"; break; }
  done

  for dir in "${ROOT}"/archive/*/; do
    dir="${dir%/}"
    id="${dir##*/}"
    [[ -d "${dir}" ]] || continue
    ! is_month "${id}" || continue
    case "${here}" in
      "${dir}/"*) continue ;;
    esac

    if [[ ! -f "${dir}/notes.md" ]]; then
      [[ -n "${leftover}" ]] || ! leftover_mergeable "archive/${id}" || leftover="있음"
    elif [[ -z "${old_task}" ]]; then
      month="$(movable_month "${id}")"
      [[ -n "${month}" ]] || continue

      if ! month_place_usable; then
        old_task="막힘"
      elif ! is_move_exposing "archive/${id}" "archive/${month}/${id}"; then
        old_task="있음"
      fi
    fi

    [[ -z "${old_task}" || -z "${leftover}" ]] || break
  done

  if [[ "${old_task}" == "있음" ]]; then
    printf 'archive 의 달 폴더로 옮길 끝난 태스크 있음\n'
  fi

  if [[ -n "${leftover}" ]]; then
    printf 'archive 로 옮겨진 태스크의 남은 파일 있음\n'
  fi

  if index_writable && is_generated_index "${ROOT}/tasks/INDEX.md"; then
    printf '옛 색인 tasks/INDEX.md 있음\n'
  fi

  if gitignore_needs_update && [[ -w "${ROOT}/.gitignore" ]]; then
    printf '.gitignore 에 archive 하위 폴더 제외 규칙 없음\n'
  fi

  if docs_ignore_needs_update && [[ -w "${ROOT}/.gitignore" ]]; then
    printf '.gitignore 에 태스크 문서 자리 (%s/) 추적 규칙 없음\n' "${DOCS_DIR}"
  fi

  if claude_upgradable; then
    printf 'tasks/CLAUDE.md 가 없거나 구버전\n'
  fi

  return 0
}

# 기록 (notes.md) 이 두 곳 이상에 있는 태스크를 '<ID> (<자리>, <자리>)' 로 한 줄씩. 세션 시작마다 도므로 태스크마다 fork 하지 않는다
duplicate_tasks() {
  ( cd "${ROOT}" && printf '%s\n' tasks/*/notes.md archive/*/notes.md archive/${MONTH_GLOB}/*/notes.md ) 2>/dev/null \
    | LC_ALL=C awk '
      /\*/ { next }
      {
        sub(/\/notes\.md$/, "")
        count = split($0, parts, "/")
        id = parts[count]
        places[id] = places[id] (places[id] == "" ? "" : ", ") $0
        if (++seen[id] == 2) order[++found] = id
      }
      END { for (i = 1; i <= found; i++) printf "%s (%s)\n", order[i], places[order[i]] }
    '
}

# upgrade 사유가 하나라도 있으면 0 — list·new 끝의 안내용 싼 검사
upgrade_needed() {
  [[ -n "$(upgrade_reasons)" ]]
}

# tasks/CLAUDE.md 를 표식 형식으로 최신화. 결과 한 줄을 stdout 으로 (요약용) — 항상 exit 0
upgrade_tasks_claude() {
  local file="${ROOT}/tasks/CLAUDE.md" hash tpl_block cur_block

  if [[ ! -f "${file}" ]]; then
    ensure_tasks_claude
    printf '생성\n'
    return 0
  fi

  tpl_block="$(claude_marker_block "${TASKS_CLAUDE_TEMPLATE}")"

  if claude_markers_intact "${file}"; then
    cur_block="$(claude_marker_block "${file}")"
    if [[ "${cur_block}" == "${tpl_block}" ]]; then
      printf '최신 (변경 없음)\n'
      return 0
    fi
    replace_marker_block "${file}" "${tpl_block}"
    printf '표식 안쪽을 최신 템플릿으로 교체 (표식 밖 사용자 영역은 보존)\n'
    return 0
  fi

  hash="$(content_hash "${file}")"
  case " ${CLAUDE_LEGACY_HASHES} " in
    *" ${hash} "*)
      cp -- "${TASKS_CLAUDE_TEMPLATE}" "${file}"
      printf '표식 도입 전 원본이라 표식 형식으로 통째 교체\n'
      return 0
      ;;
  esac

  if grep -qF -- 'taskspace:begin' "${file}"; then
    printf '표식 문자열은 있지만 온전한 한 쌍이 아니어서 그대로 둠 — 시작·끝 표식을 각각 한 번씩, 그 줄에 표식만 (앞뒤 공백·CR 없이) 두세요\n'
    return 0
  fi

  printf '표식이 없고 알려진 구버전과도 달라 사용자 수정으로 보고 그대로 둠 — %s 를 참고해 <!-- taskspace:begin -->…<!-- taskspace:end --> 로 감싸 넣으세요\n' \
    "${TASKS_CLAUDE_TEMPLATE}"
}

# worktree 안 스크래치 .prompts/ — bare 의 info/exclude 에 등록해 repo 의 .gitignore 를 건드리지 않는다
ensure_prompts() {
  local name=$1 wt=$2

  mkdir -p "${wt}/.prompts"
  ensure_line "$(exclude_file "${name}")" ".prompts/"
}

# 템플릿을 채워 stdout 으로. sed 대신 bash 치환 — 제목의 & | \ 가 그대로 들어간다
render_notes() {
  local id=$1 slug=$2 title=$3 tpl heading now

  heading="${id}"
  [[ -n "${title:-${slug}}" ]] && heading="${id} — ${title:-${slug}}"
  now="$(date '+%Y-%m-%d %H:%M')"
  tpl="$(cat "${TEMPLATE}")"
  tpl="${tpl//\{\{TITLE\}\}/${heading}}"
  tpl="${tpl//\{\{DATE\}\}/${now}}"
  if [[ -n "${slug}" ]]; then
    tpl="${tpl//\{\{SLUG\}\}/${slug}}"
    printf '%s\n' "${tpl}"
  else
    printf '%s\n' "${tpl}" | grep -v -- '{{SLUG}}'
  fi
}

# progress.md 템플릿을 채워 stdout 으로
render_progress() {
  local id=$1 tpl now

  now="$(date '+%Y-%m-%d %H:%M')"
  tpl="$(cat "${PROGRESS_TEMPLATE}")"
  tpl="${tpl//\{\{ID\}\}/${id}}"
  tpl="${tpl//\{\{DATE\}\}/${now}}"
  printf '%s\n' "${tpl}"
}

# notes.md 의 '- 상태:' (없으면 '- 완료 일시:' 존재 시 완료) — archive/<ID> 판정용
archive_status() {
  local notes=$1 status

  status="$(notes_field "${notes}" '상태')"
  if [[ -z "${status}" ]]; then
    [[ -n "$(notes_field "${notes}" '완료 일시')" ]] && status="완료"
  fi
  printf '%s\n' "${status:-완료}"
}

# 원격에 올리지 않는 숨긴 태스크의 자리를 HIDDEN_PLACES 에 담는다 (줄마다 하나, ROOT 기준) — notes.md 가 무시되고 추적되지도 않는 것.
# 이 장비에만 있는 것이 추적하는 색인에 들어가면 장비마다 색인이 달라지고 제목이 원격에 오른다. 태스크마다 git 을 부르지 않게 한 번에 묻는다.
# git repo 가 아니거나 색인도 무시되는 워크스페이스면 비운다
HIDDEN_PLACES=""
load_hidden_places() {
  local dir source line pattern path place tracked month_rule="" ignored=""

  HIDDEN_PLACES=$'\n'
  while IFS= read -r -d '' source && IFS= read -r -d '' line && IFS= read -r -d '' pattern && IFS= read -r -d '' path; do
    [[ "${pattern}" != '!'* ]] || continue

    case "${path}" in
      INDEX.md) return 0 ;;
      archive/0000-00/_/notes.md) month_rule="${source}:${line}" ;;
      # 달 폴더 추적 규칙이 빠져 달 폴더째 무시되는 것은 숨긴 것이 아니다
      archive/${MONTH_GLOB}/*) [[ "${source}:${line}" == "${month_rule}" ]] || ignored="${ignored}${path%/notes.md}"$'\n' ;;
      *) ignored="${ignored}${path%/notes.md}"$'\n' ;;
    esac
  done < <(
    {
      printf 'INDEX.md\0archive/0000-00/_/notes.md\0'
      while IFS= read -r dir; do
        dir="${dir%/}"
        # 심링크 너머의 경로를 주면 git 이 묻는 것 전체를 거절한다
        [[ ! -d "${dir}" || -L "${dir}" ]] || printf '%s/notes.md\0' "${dir#"${ROOT}/"}"
      done < <(printf '%s\n' "${ROOT}"/tasks/*/; archive_dirs)
    } | git -C "${ROOT}" check-ignore -v -z --stdin 2>/dev/null
  )
  [[ -n "${ignored}" ]] || return 0

  # 옮기고 아직 커밋하지 않은 태스크는 옛 자리가 추적된다 — 다음 commit 이 새 자리로 잇는다
  tracked=$'\n'"$(git -C "${ROOT}" -c core.quotePath=false ls-files -- tasks archive 2>/dev/null \
    | sed -n -e 's|^tasks/\([^/]*\)/notes\.md$|\1|p' -e 's|^archive/\([^/]*\)/notes\.md$|\1|p' -e "s|^archive/${MONTH_GLOB}/\([^/]*\)/notes\.md\$|\1|p")"$'\n'

  while IFS= read -r place; do
    [[ -z "${place}" || "${tracked}" == *$'\n'"${place##*/}"$'\n'* ]] || HIDDEN_PLACES="${HIDDEN_PLACES}${place}"$'\n'
  done <<< "${ignored}"
}

# load_hidden_places 로 담은 숨긴 태스크면 0. 인자: 태스크 자리 (ROOT 기준)
is_hidden_place() {
  [[ "${HIDDEN_PLACES}" == *$'\n'"$1"$'\n'* ]]
}

# archive/ 의 한 상태 섹션 (보류·폐기·완료) 출력. 인자: 섹션명 종료일시라벨
write_index_archive_section() {
  local section=$1 date_label=$2 d id notes title created finished reason rows=""

  while IFS= read -r d; do
    ! is_hidden_place "${d#"${ROOT}/"}" || continue
    notes="${d}/notes.md"
    [[ "$(archive_status "${notes}")" == "${section}" ]] || continue

    id="$(basename "${d}")"
    title="$(notes_title "${notes}" "${id}")"
    created="$(notes_field "${notes}" '생성 일시')"
    finished="$(notes_field "${notes}" "${date_label}")"
    reason="$(notes_field "${notes}" '사유')"
    rows="${rows}$(printf '| [%s](%s/notes.md) | %s | %s | %s | %s | %s |' \
      "${id}" "${d#"${ROOT}/"}" "${title//|/\\|}" "$(notes_field "${notes}" '관련 repo')" \
      "${created%% *}" "${finished%% *}" "${reason//|/\\|}")
"
  done < <(archived_task_dirs)

  # 빈 섹션은 헤더만 남은 표 대신 '없음' 한 줄
  printf '## %s\n\n' "${section}"
  if [[ -n "${rows}" ]]; then
    printf '| ID | 제목 | repo (브랜치) | 생성 | 종료 | 사유 |\n|---|---|---|---|---|---|\n%s' "${rows}"
  else
    printf '없음\n'
  fi
  printf '\n'
}

# taskspace 가 쓴 색인이면 0 — 첫 줄이 색인 제목이고 셋째 줄이 생성 표시
is_generated_index() {
  local title="" blank="" mark=""

  # git 이 내는 내용도 <(…) 로 받으므로 -f 로 보지 않는다
  [[ -r "$1" && ! -d "$1" ]] || return 1
  { IFS= read -r title; IFS= read -r blank; IFS= read -r mark; } < "$1" || true
  # shellcheck disable=SC2016
  [[ "${title}" == '# 태스크 색인' && -z "${blank}" && "${mark}" == '<!-- 생성 파일 — `taskspace.sh index`'* ]]
}

# 루트의 INDEX.md 를 taskspace 가 써도 되면 0 — 없거나 taskspace 가 쓴 것. 사용자가 쓴 파일은 덮지 않는다
index_writable() {
  [[ ! -e "${ROOT}/INDEX.md" && ! -L "${ROOT}/INDEX.md" ]] || is_generated_index "${ROOT}/INDEX.md"
}

# 루트의 INDEX.md 를 notes.md 만으로 다시 쓴다 (머신 로컬 상태와 숨긴 태스크는 넣지 않는다). 쓴 뒤에는 옛 자리의 생성 색인 (tasks/INDEX.md) 을 지운다.
# 섹션: 진행 중(tasks/) · 보류 · 폐기 · 완료(archive/, notes.md 의 '- 상태:' 로 분류)
write_index() {
  local index="${ROOT}/INDEX.md" tmp d id notes title created rows=""

  if ! index_writable; then
    log "⚠️  ${index} 는 taskspace 가 만든 색인이 아니라 덮지 않았습니다 — 색인을 쓰려면 그 파일의 이름을 바꾼 뒤 'index' 를 실행하세요"
    return 0
  fi

  load_hidden_places
  tmp="${index}.tmp.$$"
  {
    printf '# 태스크 색인\n\n'
    # shellcheck disable=SC2016
    printf '<!-- 생성 파일 — `taskspace.sh index` 가 다시 씀. 직접 편집 금지. 제목은 각 notes.md 첫 줄에서 고친다 -->\n\n'

    for d in "${ROOT}"/tasks/*/; do
      [[ -d "${d}" ]] || continue
      id="$(basename "${d}")"
      notes="${d}notes.md"
      ! is_hidden_place "tasks/${id}" || continue
      ! is_finished_leftover "tasks/${id}" || continue
      title="$(notes_title "${notes}" "${id}")"
      created="$(notes_field "${notes}" '생성 일시')"
      rows="${rows}$(printf '| [%s](tasks/%s/notes.md) | %s | %s | %s |' \
        "${id}" "${id}" "${title//|/\\|}" "$(notes_field "${notes}" '관련 repo')" "${created%% *}")
"
    done
    printf '## 진행 중\n\n'
    if [[ -n "${rows}" ]]; then
      printf '| ID | 제목 | repo (브랜치) | 생성 |\n|---|---|---|---|\n%s' "${rows}"
    else
      printf '없음\n'
    fi
    printf '\n'

    write_index_archive_section '보류' '보류 일시'
    write_index_archive_section '폐기' '폐기 일시'
    write_index_archive_section '완료' '완료 일시'
  } > "${tmp}"
  mv -- "${tmp}" "${index}"
  log "📇 INDEX.md 갱신"

  if is_generated_index "${ROOT}/tasks/INDEX.md"; then
    rm -f -- "${ROOT}/tasks/INDEX.md"
    log "🧹 옛 색인 tasks/INDEX.md 지움 (루트의 INDEX.md 로 옮김)"
  fi
}

bare_path() { printf '%s/.bares/%s.git\n' "${ROOT}" "$1"; }

# origin/HEAD 가 가리키는 기본 브랜치 이름 (main / develop ...)
default_branch() {
  local ref

  ref="$(git -C "$1" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)" || return 1
  printf '%s\n' "${ref#origin/}"
}

# worktree 가 속한 bare 저장소의 절대경로
bare_of_worktree() {
  git -C "$1" rev-parse --path-format=absolute --git-common-dir
}

# <url>[=<name>] → name 출력
spec_name() {
  local spec=$1 url name

  if [[ "${spec}" == *=* ]]; then
    printf '%s\n' "${spec#*=}"
    return
  fi

  url="${spec%/}"
  name="$(basename "${url}")"
  name="${name%.git}"
  printf '%s\n' "${name}"
}

spec_url() { printf '%s\n' "${1%%=*}"; }

# 인자가 git URL 처럼 보이는가 (init 의 <dir> 판별용)
looks_like_url() {
  [[ "$1" == *://* || "$1" =~ ^[^/]+@[^:]+: ]]
}

# 파일에 같은 줄이 없을 때만 추가 (멱등)
ensure_line() {
  local file=$1 line=$2

  [[ -f "${file}" ]] || : > "${file}"
  grep -qxF -- "${line}" "${file}" && return 0
  append_line "${file}" "${line}"
}

# 파일 끝에 줄을 더한다 (같은 줄이 있어도)
append_line() {
  local file=$1 line=$2

  # 끝 개행 없이 끝나는 파일이면 마지막 줄에 이어 붙지 않게 개행부터 넣는다
  if [[ -s "${file}" && -n "$(tail -c1 "${file}")" ]]; then
    printf '\n' >> "${file}"
  fi

  printf '%s\n' "${line}" >> "${file}"
}

# 워크스페이스 .gitignore 에 GITIGNORE_LINES 중 빠진 줄을 추가 (init 용)
# 태스크 문서 자리 줄 묶음은 _docs 를 언급한 줄이 하나도 없을 때만 넣는다 (자동 채우기와 같은 기준 — 사용자가 지운 줄을 하나씩 되살리지 않는다).
# 다른 줄은 문서 자리 줄 앞에 넣는다 — 뒤에 오면 풀어 둔 _docs/ 를 다시 막는다
ensure_gitignore() {
  local dir=$1 line docs_mentioned=0

  grep -qF -- "${DOCS_DIR}" "${dir}/.gitignore" 2>/dev/null && docs_mentioned=1

  while IFS= read -r line; do
    if [[ "${line}" != *"/${DOCS_DIR}/"* ]]; then
      insert_before_docs_lines "${dir}/.gitignore" "${line}"
    elif [[ "${docs_mentioned}" -eq 0 ]]; then
      ensure_line "${dir}/.gitignore" "${line}"
    fi
  done <<< "${GITIGNORE_LINES}"

  # 달 폴더 줄 묶음도 한 줄도 없을 때만 한꺼번에
  grep -qF -- "archive/${MONTH_GLOB}/" "${dir}/.gitignore" || insert_month_rules "${dir}/.gitignore"
}

# git 이 ROOT 기준 경로를 무시하는지 규칙만으로 본다 (이미 추적 중인지는 보지 않는다).
# 태스크 폴더는 그 안의 notes.md 로 묻는다 — 'tasks/<ID>/' 처럼 '/' 로 끝나는 경로는 tasks/*/*/ 의 마지막 * 가 빈 글자로 맞아 무시로 나온다
is_ignored() {
  git -C "${ROOT}" check-ignore -q --no-index -- "$1" 2>/dev/null
}

# 달 폴더 안의 판정이 옛 자리 (archive/<ID>/) 와 다르면 0 — 바로 아래 파일 · 하위 폴더 · 태스크 문서 자리의 md 셋을 견준다.
# 줄 비교가 아니라 git 의 판정이라, 규칙을 고쳐 쓴 워크스페이스도 옛 자리와 같게만 되면 건드리지 않는다. git repo 밖이면 판정할 수 없어 1
month_rules_needed() {
  local path old_verdict month_verdict

  [[ "${MONTH_RULES_OK}" -eq 0 ]] || return 1
  git -C "${ROOT}" rev-parse --git-dir >/dev/null 2>&1 || return 1

  for path in "notes.md" "_/x" "${DOCS_DIR}/x.md"; do
    old_verdict=0
    month_verdict=0
    is_ignored "archive/_/${path}" || old_verdict=1
    is_ignored "archive/2000-01/_/${path}" || month_verdict=1
    [[ "${old_verdict}" -eq "${month_verdict}" ]] || return 0
  done

  MONTH_RULES_OK=1
  return 1
}

# 달 폴더로 옮긴 기록이 추적되면 (지금 그렇거나, 규칙을 채워 그렇게 할 수 있으면) 0 — 세션 시작 점검용
month_place_usable() {
  is_ignored "archive/2000-01/_/notes.md" || return 0
  ! is_ignored "archive/_/notes.md" || return 1
  gitignore_is_ours && [[ -w "${ROOT}/.gitignore" ]]
}

# taskspace 가 만든 .gitignore 면 0 (worktree 제외 규칙이 그 표시다)
gitignore_is_ours() {
  grep -qxF -- 'tasks/*/*/' "${ROOT}/.gitignore" 2>/dev/null
}

# 달 폴더 줄 묶음을 문서 자리 줄 · archive 하위 폴더 제외 줄 뒤에 넣는다. 기존 줄은 지우지 않는다.
# 그보다 앞에 있던 태스크 숨김 줄 (archive/*/<ID>/) 은 묶음의 첫 줄이 다시 풀어 버리므로 끝에 한 번 더 적는다
insert_month_rules() {
  local file=$1 tmp

  tmp="${file}.tmp.$$"
  MONTH_LINES="${MONTH_IGNORE_LINES}" awk -v docs="/${DOCS_DIR}/" -v month="archive/${MONTH_GLOB}/" -v archive_line="${ARCHIVE_IGNORE_LINE}" '
    { lines[NR] = $0 }
    index($0, docs) || index($0, month) || $0 == archive_line { last = NR }
    END {
      if (!last) last = NR
      for (i = 1; i <= last; i++) {
        print lines[i]
        if (lines[i] ~ /^archive\/\*\/[A-Za-z0-9][A-Za-z0-9._-]*\/$/ && lines[i] != "archive/*/attachments/") hidden[++count] = lines[i]
      }
      print ENVIRON["MONTH_LINES"]
      for (i = last + 1; i <= NR; i++) print lines[i]
      for (i = 1; i <= count; i++) print hidden[i]
    }
  ' "${file}" > "${tmp}" && mv -- "${tmp}" "${file}"
}

# 옮기기 직전에만 부른다 — require_root 의 자동 채움에 넣으면 미커밋 .gitignore 가 다른 장비의 pull 을 막는다
fill_month_rules() {
  month_rules_needed || return 0
  gitignore_is_ours || return 0

  if insert_month_rules "${ROOT}/.gitignore" 2>/dev/null; then
    log "🙈 .gitignore: archive 의 달 폴더 추적 규칙 추가 — 다음 commit 이 함께 올립니다"
  else
    log "⚠️  .gitignore 에 archive 의 달 폴더 추적 규칙을 넣지 못했습니다 (쓰기 불가)"
  fi
}

# 사용자가 원격에 올리지 않게 숨긴 태스크면 0. 인자: 지금 자리 · 옮길 자리 (ROOT 기준).
# 달 폴더는 규칙이 빠져 통째로 무시되는 때가 있어, 옆 자리는 추적되는데 이 태스크만 무시될 때만 숨긴 것으로 본다
is_hidden_task() {
  local from=$1 to=$2 id=${1##*/}

  if is_ignored "${from}/notes.md"; then
    case "${from}" in
      archive/${MONTH_GLOB}/*) is_ignored "${from%/*}/_/notes.md" || return 0 ;;
      *) return 0 ;;
    esac
  fi

  # archive 쪽만 숨긴 태스크 (archive/<ID>/ 줄)
  [[ "${to}" == archive/* ]] && is_ignored "archive/${id}/notes.md" && ! is_ignored "archive/_/notes.md"
}

# 태스크 폴더를 옮기기 전에 .gitignore 를 맞추고, 새 자리에서 기록이 추적되는지 (숨긴 태스크면 숨겨지는지) 확인한다.
# 되돌릴 수 없는 일 (worktree 제거) 보다 먼저 부른다. 인자: 지금 자리 · 옮길 자리 (ROOT 기준)
prepare_move() {
  local from=$1 to=$2 id=${1##*/} line exposed

  git -C "${ROOT}" rev-parse --git-dir >/dev/null 2>&1 || return 0

  case "${from} ${to}" in
    *archive/${MONTH_GLOB}/*) fill_month_rules ;;
  esac

  if is_hidden_task "${from}" "${to}"; then
    line="archive/*/${id}/"
    [[ "${to}" != tasks/* ]] || line="tasks/${id}/"

    if ! is_ignored "${to}/notes.md"; then
      # 같은 줄이 앞쪽에 있어도 뒤의 규칙이 풀었다면 끝에 다시 적어야 듣는다
      append_line "${ROOT}/.gitignore" "${line}" 2>/dev/null || true
    fi

    if ! is_ignored "${to}/notes.md"; then
      log "⛔ [hidden] ${from} 는 원격에 올리지 않게 숨긴 태스크인데 ${to} 를 숨기지 못해 옮기지 않습니다 — .gitignore 끝에 '${line}' 를 넣은 뒤 다시"
      return 1
    fi

    if [[ -n "$(git -C "${ROOT}" ls-files -- "${from}" 2>/dev/null | head -n 1)" ]]; then
      log "⚠️  [${id}] 숨김 줄이 있지만 이미 추적 중이라 계속 원격에 올라갑니다 — 끊으려면 'git rm -r --cached <태스크 폴더>' 를 커밋하세요 (받는 다른 장비에서는 그 파일이 지워집니다)"
      return 0
    fi

    log "🙈 숨긴 태스크: ${to} 도 숨김 (${line})"
    return 0
  fi

  if is_ignored "${to}/notes.md" || { [[ "${to}" == archive/* ]] && month_rules_needed; }; then
    log "⛔ [ignored] ${to} 에서 기록이 추적되지 않거나 하위 폴더가 추적돼 옮기지 않습니다 — .gitignore 의 archive 규칙 뒤에 아래 줄을 넣은 뒤 다시:"
    printf '%s\n' "${MONTH_IGNORE_LINES}" | sed 's/^/    /' >&2
    return 1
  fi

  exposed="$(exposed_files "${from}" "${to}")"
  [[ -n "${exposed}" ]] || return 0
  log "⛔ [ignored] ${from} 에서 무시되던 파일이 ${to} 에서는 추적돼 옮기지 않습니다 — .gitignore 끝에 '${to%%/*}/**/<파일 이름>' 꼴로 넣거나 파일을 치운 뒤 다시: $(paste -sd ' ' - <<< "${exposed}")"
  return 1
}

# 지금 자리에서는 무시되는데 옮길 자리에서는 추적될 파일 (archive/*/<파일> 꼴로 적은 규칙은 달 폴더에 닿지 않는다).
# 태스크 폴더 바로 아래와 태스크 문서 자리만 본다 — 그 밖의 하위 폴더는 어느 자리에서나 폴더째 정해진다
exposed_files() {
  local from=$1 to=$2 file

  while IFS= read -r -d '' file; do
    ! is_ignored "${to}/${file#"${from}/"}" || continue
    printf '%s\n' "${file}"
  done < <(
    cd "${ROOT}" || exit 0
    {
      find "${from}" -maxdepth 1 \( -type f -o -type l \) -print0
      find "${from}/${DOCS_DIR}" -maxdepth 1 \( -type f -o -type l \) -print0 2>/dev/null
    } | git check-ignore --no-index -z --stdin 2>/dev/null
  )
}

# 드러날 파일이 있어 옮기지 못하는 태스크면 0 (세션 시작 점검용 — 옮길 수 없는 것을 되풀이해 알리지 않게)
is_move_exposing() {
  ! is_hidden_task "$1" "$2" || return 1
  [[ -n "$(exposed_files "$1" "$2")" ]]
}

# 태스크 폴더를 옮긴다: 새 자리 무시 검사 → 이동 → 그 태스크의 나가는 링크. 인자: 지금 자리 · 옮길 자리 (ROOT 기준).
# git mv 를 쓰지 않는다 — 스테이징이 남아 다른 세션의 합치기를 막는다. 추적은 커밋 직전에 carry_tracked_files 가 잇는다
move_task() {
  local from=$1 to=$2 changed

  prepare_move "${from}" "${to}" || return 1

  if [[ -e "${ROOT}/${to}" ]]; then
    log "⛔ ${to} 가 이미 있어 옮기지 않습니다"
    return 1
  fi

  mkdir -p "$(dirname "${ROOT}/${to}")" || return 1
  mv -- "${ROOT}/${from}" "${ROOT}/${to}" || return 1
  log "📦 이동: ${from} → ${to}"

  # 비워진 달 폴더는 남기지 않는다
  if is_month "$(basename "$(dirname "${from}")")"; then
    rmdir "$(dirname "${ROOT}/${from}")" 2>/dev/null || true
  fi

  if ! changed="$(perl "${LINK_FIXER}" move "${ROOT}" "${to}" "${from}")"; then
    log "⚠️  ${to} 의 상대 링크를 고치지 못했습니다 (perl)"
    return 0
  fi

  [[ -z "${changed}" ]] || log "🔗 상대 링크를 새 자리에 맞춤: $(paste -sd ' ' - <<< "${changed}")"
}

# 옮겨진 태스크의 남은 자리 (tasks/<ID> · 옛 archive/<ID> 에 notes.md 가 없고 archive 의 한 곳에 같은 ID) 면 그 태스크의 지금 자리를 낸다
# (ROOT 기준). worktree 가 있으면 아직 쓰는 자리라 내지 않는다. 인자: 남은 자리 (ROOT 기준)
leftover_target() {
  local from=$1 places

  [[ -d "${ROOT}/${from}" && ! -f "${ROOT}/${from}/notes.md" ]] || return 0
  places="$(archived_places "${from##*/}")"
  [[ -n "${places}" && "${places}" != *$'\n'* ]] || return 0
  ! has_git_dir "${from}" || return 0
  printf '%s\n' "${places}"
}

# 태스크 폴더 바로 아래에 worktree 나 저장소가 있으면 0. 더 깊은 곳 (첨부로 받아 둔 저장소 등) 은 남은 파일로 본다
has_git_dir() {
  [[ -n "$(find "${ROOT}/$1" -maxdepth 2 -name .git -print 2>/dev/null | head -n 1)" ]]
}

# 끝난 태스크인데 notes.md 없이 남은 자리 (tasks/<ID> · archive/<ID>) 면 0 — 진행 중으로 세지 않는다. 인자: 자리 (ROOT 기준)
is_finished_leftover() {
  [[ ! -f "${ROOT}/$1/notes.md" && -n "$(archived_places "${1##*/}")" ]]
}

# 남은 자리를 훑는다. 안에 있는 git 저장소는 통째로 한 항목이다 — 파일로 나눠 옮기면 빈 폴더 (refs 등) 가 빠져 못 쓰게 된다.
# items: 옮길 항목 (파일 · 심링크 · 저장소) 을 NUL 로 구분해, empty: 빈 폴더를 한 줄씩, clean: 빈 폴더를 지운다. 인자: 자리 · 할 일
leftover_walk() {
  ( cd "${ROOT}/$1" && LEFTOVER_ROOT="${ROOT}/$1" perl -MFile::Find -e '
    my $mode = shift;
    my @dirs;
    find({ no_chdir => 1, wanted => sub {
      my $path = $_;
      if (-l $path || !-d _) { print "$path\0" if $mode eq "items"; return; }
      if ($path ne "." && -e "$path/.git") { print "$path\0" if $mode eq "items"; $File::Find::prune = 1; return; }
      push @dirs, $path;
    } }, ".");
    for my $dir (reverse @dirs) {
      if ($mode eq "clean") { rmdir($dir eq "." ? $ENV{LEFTOVER_ROOT} : $dir); next; }
      next unless $mode eq "empty" && opendir my $handle, $dir;
      print "$dir\n" unless grep { !/^\.\.?$/ } readdir $handle;
    }
  ' "$2" ) 2>/dev/null
}

# 두 파일이 똑같으면 0 (심링크는 가리키는 글자로 견준다)
same_file() {
  if [[ -L "$1" || -L "$2" ]]; then
    [[ -L "$1" && -L "$2" && "$(readlink "$1")" == "$(readlink "$2")" ]]
    return
  fi

  [[ -f "$1" && -f "$2" ]] && cmp -s -- "$1" "$2"
}

# 남은 파일 하나를 어떻게 할지: move (새 자리에 없음) · same (똑같음) · keep (내용이 다르거나, 옮기면 무시가 풀림). 인자: 옛 · 새 (ROOT 기준)
leftover_verdict() {
  local from=$1 to=$2

  if [[ -e "${ROOT}/${to}" || -L "${ROOT}/${to}" ]]; then
    if same_file "${ROOT}/${from}" "${ROOT}/${to}"; then printf 'same\n'; else printf 'keep\n'; fi
    return 0
  fi

  if is_ignored "${from}" && ! is_ignored "${to}" && ! month_rules_needed; then
    printf 'keep\n'
    return 0
  fi

  printf 'move\n'
}

# upgrade 가 남은 자리의 파일을 하나라도 줄일 수 있으면 0 (세션 시작 점검용). 인자: 남은 자리 (ROOT 기준)
leftover_mergeable() {
  local from=$1 target file

  target="$(leftover_target "${from}")"
  [[ -n "${target}" ]] || return 1
  [[ -z "$(leftover_walk "${from}" empty)" ]] || return 0

  while IFS= read -r -d '' file; do
    [[ "$(leftover_verdict "${from}/${file#./}" "${target}/${file#./}")" == "keep" ]] || return 0
  done < <(leftover_walk "${from}" items)

  return 1
}

# 남은 자리의 파일을 태스크의 지금 자리로 모은다. 지우는 것은 내용이 똑같은 파일과 빈 폴더뿐이고, 같은 이름의 다른 내용은 두고 알린다
merge_leftover() {
  local place=$1 target=$2 id=${1##*/} file from to moved=0 kept=""

  while IFS= read -r -d '' file; do
    from="${place}/${file#./}"
    to="${target}/${file#./}"

    case "$(leftover_verdict "${from}" "${to}")" in
      same) rm -f -- "${ROOT}/${from}" ;;
      move)
        mkdir -p "$(dirname "${ROOT}/${to}")" 2>/dev/null && mv -n -- "${ROOT}/${from}" "${ROOT}/${to}" || true
        if [[ ! -e "${ROOT}/${from}" && ! -L "${ROOT}/${from}" ]]; then
          moved=$((moved + 1))
        else
          kept="${kept}${kept:+, }${from}"
        fi
        ;;
      *) kept="${kept}${kept:+, }${from}" ;;
    esac
  done < <(leftover_walk "${place}" items)

  leftover_walk "${place}" clean || true
  log "📥 [${id}] ${place} 에 남은 파일 ${moved}개를 ${target} 로 모음"
  [[ -z "${kept}" ]] || log "⚠️  [${id}] 같은 이름의 다른 내용이거나 새 자리에서 숨길 수 없어 그대로 둠: ${kept} — 견줘 보고 하나로 합치세요"
}

# archive 의 하위 폴더가 실제로 ignore 되지 않으면 0 (2.8.0 의 첨부 규칙을 2.21.0 에서 하위 폴더 전부로 넓힘).
# 줄 비교가 아니라 git 의 판정을 쓴다 — 규칙을 상위 repo 의 .gitignore 에 뒀거나 "/archive/..." 처럼 고쳐 쓴 워크스페이스를 오래됐다고 보지 않기 위해.
# git repo 밖이면 (종료 코드 128) 판정할 수 없으므로 1.
# 줄이 이미 있는데도 ignore 되지 않거나 "!archive/…" 규칙이 있으면 (사용자가 일부러 푼 경우) 덮지 않으려고 1.
# 태스크 문서 자리 줄 (!archive/*/_docs/ 등) 과 달 폴더 줄은 taskspace 가 넣은 것이라 일부러 푼 규칙으로 세지 않는다
gitignore_needs_update() {
  local status=0

  git -C "${ROOT}" check-ignore -q "archive/_/_/" 2>/dev/null || status=$?
  [[ "${status}" -eq 1 ]] || return 1

  ! grep -qxF -- "${ARCHIVE_IGNORE_LINE}" "${ROOT}/.gitignore" 2>/dev/null || return 1
  ! awk -v docs="/${DOCS_DIR}/" -v month="archive/${MONTH_GLOB}/" '/^!\/?archive\// && !index($0, docs) && !index($0, month) { found = 1 } END { exit !found }' "${ROOT}/.gitignore" 2>/dev/null || return 1

  # taskspace 가 만든 .gitignore 일 때만 (worktree 제외 규칙이 그 표시다) — 루트로 잘못 잡힌 다른 repo 의 .gitignore 를 고치지 않는다
  grep -qxF -- 'tasks/*/*/' "${ROOT}/.gitignore" 2>/dev/null
}

# 태스크 문서 자리 (_docs/ 바로 아래 md) 가 실제로 무시되고 있어 줄 묶음을 넣어야 하면 0 (2.26.0).
# 줄 묶음은 한꺼번에만 넣는다 — 빠진 줄을 하나씩 채우면 사용자가 일부러 지운 줄이 되살아난다. 그래서 _docs 를 언급한 줄이 하나라도 있으면
# (사용자가 고쳐 쓴 경우 포함) 1. git repo 밖이거나 이미 추적되고 있으면 (상위 repo 의 규칙 포함) 1. taskspace 가 만든 .gitignore 일 때만
docs_ignore_needs_update() {
  git -C "${ROOT}" check-ignore -q "tasks/_/${DOCS_DIR}/x.md" 2>/dev/null || return 1
  ! grep -qF -- "${DOCS_DIR}" "${ROOT}/.gitignore" 2>/dev/null || return 1

  grep -qxF -- 'tasks/*/*/' "${ROOT}/.gitignore" 2>/dev/null
}

# 줄을 넣되 (이미 있으면 통과), 태스크 문서 자리 줄이나 달 폴더 줄이 이미 있으면 그 첫 줄 앞에 넣는다 — 뒤에 오면 풀어 둔 _docs/ 를 다시 막는다
insert_before_docs_lines() {
  local file=$1 line=$2 tmp

  if ! grep -qF -e "/${DOCS_DIR}/" -e "!archive/${MONTH_GLOB}/" "${file}" 2>/dev/null; then
    ensure_line "${file}" "${line}"
    return
  fi

  grep -qxF -- "${line}" "${file}" && return 0
  tmp="${file}.tmp.$$"
  awk -v line="${line}" -v docs="/${DOCS_DIR}/" -v month="!archive/${MONTH_GLOB}/" '!inserted && (index($0, docs) || index($0, month)) { print line; inserted = 1 } { print }' "${file}" > "${tmp}"
  mv -- "${tmp}" "${file}"
}

# 파일에서 정확히 같은 줄만 제거 (없으면 통과)
remove_line() {
  local file=$1 line=$2 tmp

  [[ -f "${file}" ]] || return 0
  grep -qxF -- "${line}" "${file}" || return 0
  tmp="${file}.tmp.$$"
  grep -vxF -- "${line}" "${file}" > "${tmp}" || true
  mv -- "${tmp}" "${file}"
}

# bare 의 info/exclude 경로 — 여기 등록한 패턴은 그 bare 의 모든 worktree 에 적용된다
exclude_file() { printf '%s/info/exclude\n' "$(bare_path "$1")"; }

# exclude 패턴에 쓸 수 없는 이름 (주석·글롭·이스케이프 문자, 앞뒤 공백)
is_bad_name() {
  case "$1" in
    *[\#\!\[\]\*\?\\]*|" "*|*" ") return 0 ;;
  esac
  return 1
}

# 저장소 (worktree 폴더) 이름으로 쓸 수 없으면 0 — 태스크 문서 자리와 같은 이름의 worktree 는 commit 의 git add -A 가
# 내장 저장소 (gitlink) 로 올리고, 문서와 코드가 한 폴더에 섞인다
is_reserved_repo_name() {
  [[ "$1" == "${DOCS_DIR}" ]]
}

# 태스크 아래의 worktree 디렉토리 이름 목록 (.git 파일이 있는 하위 디렉토리)
task_worktrees() {
  local task_dir=$1 sub

  for sub in "${task_dir}"/*/; do
    [[ -f "${sub}.git" ]] || continue
    basename "${sub}"
  done
}

# 추적 파일 변경 (untracked/ignored 제외) 이 있으면 0
has_tracked_changes() {
  git -C "$1" status --porcelain | grep -vE '^(\?\?|!!) ' | grep -q .
}

# ---------------------------------------------------------------- add

add_one() {
  local url=$1 name=$2 bare

  bare="$(bare_path "${name}")"

  if [[ -d "${bare}" ]]; then
    log "🔄 [${name}] 이미 등록됨 — fetch"
    if git -C "${bare}" fetch origin --quiet; then
      git -C "${bare}" remote set-head origin --auto >/dev/null
    else
      log "⚠️  [${name}] fetch 실패 (오프라인?)"
    fi
    return 0
  fi

  log "📦 [${name}] bare 등록: ${url}"
  git init --bare --quiet -- "${bare}"
  git -C "${bare}" remote add origin -- "${url}"

  if ! git -C "${bare}" fetch origin --quiet; then
    rm -rf "${bare}"   # 방금 만든 빈 bare 만 제거
    log "❌ [${name}] fetch 실패 — 등록 취소: ${url}"
    return 1
  fi

  git -C "${bare}" remote set-head origin --auto >/dev/null
}

record_repo() {
  local spec=$1 url name line

  url="$(spec_url "${spec}")"
  name="$(spec_name "${spec}")"
  line="${url}"
  [[ "$(spec_name "${url}")" == "${name}" ]] || line="${url}=${name}"
  ensure_line "${ROOT}/repos.txt" "${line}"
}

add_specs() {
  local spec name rc=0

  for spec in "$@"; do
    name="$(spec_name "${spec}")"
    if is_reserved_repo_name "${name}"; then
      log "❌ [${name}] 태스크 문서 자리와 같은 이름이라 저장소 이름으로 쓸 수 없습니다 — <url>=<다른 이름> 으로 등록하세요"
      rc=1
      continue
    fi

    if add_one "$(spec_url "${spec}")" "${name}"; then
      record_repo "${spec}"
    else
      rc=1
    fi
  done

  return "${rc}"
}

cmd_add() {
  require_root

  if [[ $# -gt 0 ]]; then
    add_specs "$@"
    return
  fi

  # 인자 없음 → repos.txt 의 미등록 항목 복원
  local spec name found=0 rc=0

  [[ -f "${ROOT}/repos.txt" ]] || die 1 "repos.txt 가 없습니다. URL 을 지정하세요."

  while IFS= read -r spec; do
    [[ -n "${spec}" && "${spec}" != \#* ]] || continue
    name="$(spec_name "${spec}")"
    [[ -d "$(bare_path "${name}")" ]] && continue
    found=1
    add_specs "${spec}" || rc=1
  done < "${ROOT}/repos.txt"

  [[ "${found}" -eq 1 ]] || log "✅ repos.txt 의 repo 가 모두 등록돼 있습니다"
  return "${rc}"
}

# ---------------------------------------------------------------- init

cmd_init() {
  local dir parent top
  dir="$(pwd)"

  if [[ $# -gt 0 ]] && ! looks_like_url "$1"; then
    dir=$1
    shift
  fi

  mkdir -p -- "${dir}"
  dir="$(cd "${dir}" && pwd)"
  [[ -f "${dir}/.git" ]] && die 1 "git worktree 안입니다 (.git 이 파일) — 워크스페이스 루트에서 실행하세요: ${dir}"

  parent="$(dirname "${dir}")"
  while [[ "${parent}" != "/" ]]; do
    [[ -d "${parent}/.bares" ]] && log "⚠️  상위 디렉토리에 다른 taskspace 가 있습니다: ${parent}"
    parent="$(dirname "${parent}")"
  done

  mkdir -p "${dir}/.bares" "${dir}/tasks"

  if [[ -d "${dir}/.git" ]]; then
    log "🔄 이미 git repo: ${dir}"
  elif top="$(git -C "${dir}" rev-parse --show-toplevel 2>/dev/null)"; then
    # 여러 워크스페이스를 묶는 상위 repo 안이면 하위 repo 를 만들지 않는다 (만들면 상위에 gitlink 로만 잡힌다)
    log "🔄 상위 git repo 안 — git init 생략 (상위 repo 가 추적): ${top}"
  else
    git init --quiet -- "${dir}"
    log "🌱 git init: ${dir}"
  fi

  ensure_gitignore "${dir}"
  [[ -f "${dir}/repos.txt" ]] || : > "${dir}/repos.txt"

  ROOT="${dir}"
  log "📁 root: ${ROOT}"
  ensure_tasks_claude

  [[ $# -eq 0 ]] || add_specs "$@"

  log "✅ 최초 세팅 완료: ${ROOT} (커밋은 하지 않았습니다)"
  printf '%s\n' "${ROOT}"
}

# ---------------------------------------------------------------- repos

cmd_repos() {
  require_root

  local bare name def total bares n spec

  printf '%-28s %-12s %s\n' "REPO" "DEFAULT" "WORKTREES"

  for bare in "${ROOT}"/.bares/*.git; do
    [[ -d "${bare}" ]] || continue
    name="$(basename "${bare}")"
    name="${name%.git}"
    def="$(default_branch "${bare}")" || def="?"
    total="$(git -C "${bare}" worktree list --porcelain | grep -c '^worktree ' || true)"
    bares="$(git -C "${bare}" worktree list --porcelain | grep -c '^bare$' || true)"
    n=$((total - bares))
    printf '%-28s %-12s %s\n' "${name}" "${def}" "${n}"
  done

  [[ -f "${ROOT}/repos.txt" ]] || return 0

  while IFS= read -r spec; do
    [[ -n "${spec}" && "${spec}" != \#* ]] || continue
    name="$(spec_name "${spec}")"
    [[ -d "$(bare_path "${name}")" ]] && continue
    printf '%-28s %-12s %s\n' "${name}" "missing" "(repos.txt 에만 있음 — 'add' 로 복원)"
  done < "${ROOT}/repos.txt"
}

# ---------------------------------------------------------------- link

# .local/<repo>/ 를 걸어 내려가며 worktree 에 없는 가장 얕은 경로에서 상대 심링크를 건다.
# - .local/ 안의 심링크는 잎이다 (따라 들어가지 않고 그 자체를 링크) — 외부 위치를 가리키는 링크를 둘 수 있다
# - 링크한 경로는 bare 의 info/exclude 에 "/<path>" 로 앵커 등록 (repo .gitignore 의 "dir/" 패턴은 심링크를 무시하지 않는다)
# - worktree 에 실디렉토리가 있으면 (추적 디렉토리, 또는 sync 로 심링크가 실디렉토리가 된 경우) exclude 를 지우고 안으로 내려간다
link_tree() {
  local name=$1 local_dir=$2 wt=$3 rel=$4
  local dir entry base path src dst depth ups target i excl

  dir="${local_dir}${rel:+/${rel}}"
  excl="$(exclude_file "${name}")"

  for entry in "${dir}"/* "${dir}"/.[!.]* "${dir}"/..?*; do
    [[ -e "${entry}" || -L "${entry}" ]] || continue   # nullglob 없는 bash 3.2 의 리터럴 방어
    base="$(basename "${entry}")"
    [[ "${base}" == ".DS_Store" ]] && continue
    path="${rel:+${rel}/}${base}"

    if is_bad_name "${base}"; then
      log "⚠️  [bad-name] [${name}] exclude 패턴에 쓸 수 없는 이름이라 건너뜀: ${path}"
      continue
    fi

    src="${local_dir}/${path}"
    dst="${wt}/${path}"
    depth="$(printf '%s' "${path}" | tr -cd '/' | wc -c | tr -d ' ')"
    ups=$((3 + depth))
    target=""
    for ((i = 0; i < ups; i++)); do target="${target}../"; done
    target="${target}.local/${name}/${path}"

    # -L 을 -e 보다 먼저: 끊긴 링크는 -e 가 false 라 ln 이 실패한다
    if [[ -L "${dst}" ]]; then
      if [[ "$(readlink "${dst}")" == "${target}" ]]; then
        ensure_line "${excl}" "/${path}"
      else
        log "⚠️  [exists] 다른 곳을 가리키는 심링크가 있어 건너뜀: ${dst}"
      fi
      continue
    fi

    if [[ ! -e "${dst}" ]]; then
      mkdir -p "$(dirname "${dst}")"
      ln -s "${target}" "${dst}"
      ensure_line "${excl}" "/${path}"
      log "🔗 [${name}] ${path} → ${target}"
      continue
    fi

    if [[ ! -L "${src}" && -d "${src}" && -d "${dst}" ]]; then
      remove_line "${excl}" "/${path}"
      link_tree "${name}" "${local_dir}" "${wt}" "${path}"
      continue
    fi

    log "⚠️  [exists] 파일이 이미 있어 건너뜀: ${dst}"
  done
}

link_repo() {
  local id=$1 name=$2
  local local_dir="${ROOT}/.local/${name}" wt="${ROOT}/tasks/${id}/${name}"

  [[ -d "${local_dir}" && -d "${wt}" ]] || return 0
  mkdir -p "$(dirname "$(exclude_file "${name}")")"
  link_tree "${name}" "${local_dir}" "${wt}" ""
}

# 모든 태스크의 모든 worktree 에 재연결 (.local/ 에 항목을 추가한 뒤)
link_all() {
  local d id name

  for d in "${ROOT}"/tasks/*/; do
    [[ -d "${d}" ]] || continue
    id="$(basename "${d}")"
    for name in $(task_worktrees "${d}"); do
      link_repo "${id}" "${name}"
    done
  done
}

cmd_link() {
  require_root

  if [[ $# -eq 0 ]]; then
    link_all
    return 0
  fi

  local id=$1 task_dir name
  shift
  validate_id "${id}"
  task_dir="${ROOT}/tasks/${id}"
  [[ -d "${task_dir}" ]] || die 1 "태스크가 없습니다: ${task_dir}"

  if [[ $# -eq 0 ]]; then
    for name in $(task_worktrees "${task_dir}"); do
      link_repo "${id}" "${name}"
    done
    return 0
  fi

  for name in "$@"; do
    link_repo "${id}" "${name}"
  done
}

# ---------------------------------------------------------------- new

cmd_new() {
  [[ $# -ge 1 ]] || usage
  require_root

  local id=$1 task_dir notes spec name br bare def wt rc=0 slug="" title="" existing from_next=0 specs=()
  shift

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --slug)  [[ $# -ge 2 ]] || die 1 "--slug 에 값이 없습니다"; slug=$2; shift 2 ;;
      --title) [[ $# -ge 2 ]] || die 1 "--title 에 값이 없습니다"; title=$2; shift 2 ;;
      --*) die 1 "알 수 없는 옵션: $1" ;;
      *) specs+=("$1"); shift ;;
    esac
  done

  if [[ "${id}" == "next" ]]; then
    id="$(next_id)"
    from_next=1
    log "🔢 다음 TASK-ID: ${id}"
  fi
  validate_id "${id}"
  task_dir="${ROOT}/tasks/${id}"
  notes="${task_dir}/notes.md"

  # notes.md 로 본다 — 무시된 attachments/ 만 남은 archive 폴더 (다른 장비에서 재개된 태스크) 는 막지 않는다
  [[ -z "$(archived_places "${id}")" ]] \
    || die 1 "archive 에 있는 태스크입니다 (완료·보류·폐기) — resume ${id} 로 재개하세요"

  # 슬러그: 명시 > notes.md 계승. 한 태스크 안에서 브랜치 규칙이 둘이 되지 않게 불일치는 거부
  existing="$(notes_field "${notes}" '슬러그')"
  if [[ -n "${slug}" ]]; then
    validate_slug "${slug}"
    [[ -z "${existing}" || "${existing}" == "${slug}" ]] \
      || die 1 "이 태스크의 슬러그는 이미 '${existing}' 입니다 (notes.md). 한 태스크 안에서 슬러그를 바꾸지 않습니다"
  else
    slug="${existing}"
  fi
  if [[ ${#specs[@]} -gt 0 && "${id}" =~ ^[0-9]+$ && -z "${slug}" && "${specs[*]}" != *=* ]]; then
    die 1 "번호만인 TASK-ID 는 브랜치에 슬러그가 필요합니다: new ${id} --slug <슬러그> ... (또는 <repo>=<branch> 로 직접 지정)"
  fi

  # next 로 정한 디렉토리는 -p 없이 만들어 동시 실행 충돌을 실패로 드러낸다
  if [[ "${from_next}" -eq 1 ]]; then
    mkdir -- "${task_dir}" || die 1 "TASK-ID ${id} 가 방금 생겼습니다 — 다시 실행하세요"
  fi
  mkdir -p "${task_dir}"
  ensure_tasks_claude

  if [[ ! -f "${notes}" ]]; then
    [[ -f "${TEMPLATE}" ]] || die 1 "템플릿이 없습니다: ${TEMPLATE}"
    [[ -f "${PROGRESS_TEMPLATE}" ]] || die 1 "템플릿이 없습니다: ${PROGRESS_TEMPLATE}"
    render_notes "${id}" "${slug}" "${title}" > "${notes}"
    log "📝 notes.md 생성"
    # 지금 판은 새 태스크에만 — 이미 notes 가 있는 태스크 (repo 추가 · 옛 태스크) 는 처음 쓸 때 만든다
    if [[ ! -f "${task_dir}/progress.md" ]]; then
      render_progress "${id}" > "${task_dir}/progress.md"
      log "📝 progress.md 생성"
    fi
  fi

  for spec in ${specs[@]+"${specs[@]}"}; do
    name="${spec%%=*}"
    if is_reserved_repo_name "${name}"; then
      log "⚠️  [${name}] 태스크 문서 자리와 같은 이름이라 worktree 로 만들 수 없습니다 — 다른 이름으로 등록한 저장소를 쓰세요"
      rc=1
      continue
    fi

    br="feature/${id}${slug:+-${slug}}"
    [[ "${spec}" == *=* ]] && br="${spec#*=}"
    git check-ref-format --branch "${br}" >/dev/null 2>&1 \
      || { log "⚠️  [${name}] 브랜치명 부적합: '${br}'"; rc=1; continue; }

    bare="$(bare_path "${name}")"
    if [[ ! -d "${bare}" ]]; then
      log "⚠️  [${name}] 등록되지 않은 repo — 'add <url>' 먼저"
      rc=1
      continue
    fi

    if git -C "${bare}" fetch origin --quiet; then
      git -C "${bare}" remote set-head origin --auto >/dev/null
    else
      log "⚠️  [${name}] fetch 실패 — 캐시된 origin/* 로 진행"
    fi

    if ! def="$(default_branch "${bare}")"; then
      log "⚠️  [${name}] 기본 브랜치를 알 수 없음 (origin/HEAD 없음) — 건너뜀"
      rc=1
      continue
    fi

    wt="${task_dir}/${name}"

    if git -C "${bare}" worktree list --porcelain | grep -qxF -- "worktree ${wt}"; then
      log "🔄 [${name}] worktree 이미 있음: ${wt}"
      notes_add_repo "${notes}" "${name}" "$(git -C "${wt}" symbolic-ref --short HEAD 2>/dev/null || printf '%s' "${br}")"
      ensure_prompts "${name}" "${wt}"
      link_repo "${id}" "${name}"
      continue
    fi

    if [[ -e "${wt}" ]] && [[ -n "$(ls -A "${wt}")" ]]; then
      log "⚠️  [${name}] 디렉토리가 비어 있지 않은데 worktree 로 등록돼 있지 않음 — 비우거나 옮긴 뒤 다시 실행: ${wt}"
      rc=1
      continue
    fi

    log "🌿 [${name}] worktree 생성: ${br}"
    if git -C "${bare}" show-ref --verify --quiet "refs/heads/${br}"; then
      git -C "${bare}" worktree add -- "${wt}" "${br}" || { rc=1; continue; }
    elif git -C "${bare}" show-ref --verify --quiet "refs/remotes/origin/${br}"; then
      git -C "${bare}" worktree add --track -b "${br}" -- "${wt}" "origin/${br}" || { rc=1; continue; }
    else
      git -C "${bare}" worktree add --no-track -b "${br}" -- "${wt}" "origin/${def}" || { rc=1; continue; }
    fi

    notes_add_repo "${notes}" "${name}" "${br}"
    ensure_prompts "${name}" "${wt}"
    link_repo "${id}" "${name}"
  done

  write_index
  if upgrade_needed; then
    log "ℹ️  워크스페이스가 현재 스킬 버전보다 오래됐습니다 — 'upgrade' 로 반영"
  fi
  log "✅ 태스크 준비: ${task_dir}"
  printf '%s\n' "${task_dir}"
  return "${rc}"
}

# ---------------------------------------------------------------- migrate

# 기존 체크아웃의 gitignore 된 파일을 .local/<repo>/ 로 복사한다. 원본은 건드리지 않는다 (정리는 사용자 몫).
# 내용은 읽거나 출력하지 않는다 — 경로만 다룬다.
cmd_migrate() {
  [[ $# -ge 3 ]] || usage
  require_root

  local name=$1 checkout=$2 bare co_url bare_url rc=0
  local arg rel src dst target n
  shift 2

  bare="$(bare_path "${name}")"
  [[ -d "${bare}" ]] || die 1 "등록되지 않은 repo: ${name} ('add <url>' 먼저)"
  [[ -d "${checkout}" ]] || die 1 "체크아웃 디렉토리가 없습니다: ${checkout}"
  checkout="$(cd "${checkout}" && pwd)"
  case "${checkout}/" in
    "${ROOT}/tasks/"*) die 1 "taskspace 의 worktree 는 migrate 대상이 아닙니다: ${checkout}" ;;
  esac
  git -C "${checkout}" rev-parse --show-toplevel >/dev/null 2>&1 || die 1 "git 체크아웃이 아닙니다: ${checkout}"

  co_url="$(git -C "${checkout}" remote get-url origin 2>/dev/null || true)"
  bare_url="$(git -C "${bare}" remote get-url origin 2>/dev/null || true)"
  if [[ -z "${co_url}" ]]; then
    log "⚠️  [remote] 체크아웃에 origin 이 없어 같은 repo 인지 확인하지 못함 — 계속 진행"
  elif [[ "${co_url}" != "${bare_url}" ]]; then
    log "⚠️  [remote] origin 이 다릅니다: ${co_url} vs ${bare_url} — 계속 진행"
  fi

  mkdir -p "${ROOT}/.local/${name}"

  for arg in "$@"; do
    rel="${arg%/}"
    rel="${rel#./}"
    if [[ -z "${rel}" || "${rel}" == /* || "${rel}" == .. || "${rel}" == ../* || "${rel}" == */.. || "${rel}" == */../* ]]; then
      log "⛔ [bad-path] 체크아웃 기준 상대 경로만 허용 (절대경로·.. 불가): '${arg}'"
      rc=1
      continue
    fi

    src="${checkout}/${rel}"
    dst="${ROOT}/.local/${name}/${rel}"

    if [[ ! -e "${src}" && ! -L "${src}" ]]; then
      log "⛔ [missing] [${name}] ${rel}"
      rc=1
      continue
    fi

    if git -C "${checkout}" ls-files --error-unmatch -- ":(literal)${rel}" >/dev/null 2>&1; then
      log "⛔ [tracked] [${name}] ${rel} — 추적 파일은 .local/ 에 둘 수 없음 (worktree 에 같은 경로가 있어 link 가 영원히 [exists] 로 건너뜀)"
      rc=1
      continue
    fi

    # check-ignore 는 pathspec 이 아니라 경로를 받는다 (:(literal) 불가)
    if ! git -C "${checkout}" check-ignore -q -- "${rel}" 2>/dev/null; then
      log "⚠️  [not-ignored] [${name}] ${rel} — .gitignore 에 없는 경로 (계속 진행)"
    fi

    if [[ -e "${dst}" || -L "${dst}" ]]; then
      log "ℹ️  [exists] [${name}] ${rel} — 이미 .local/ 에 있어 건너뜀 (갱신하려면 diff -rq 로 다른지 확인한 뒤 .local/ 쪽을 지우고 재실행)"
      continue
    fi

    mkdir -p "$(dirname "${dst}")"

    if [[ -L "${src}" ]]; then
      target="$(readlink "${src}")"
      if [[ "${target}" == /* ]]; then
        ln -s "${target}" "${dst}"
        log "🔗 [${name}] ${rel} → ${target} (절대 심링크를 그대로 둠)"
      else
        log "⛔ [symlink] [${name}] ${rel} → ${target} — 상대 심링크는 복사하면 끊김. 원본 위치를 지정하세요"
        rc=1
      fi
      continue
    fi

    # cp 는 소켓·읽기 불가 파일 하나에도 rc=1 을 내면서 나머지를 복사해 둔다 → 부분 사본은 지운다
    trap 'rm -rf -- "${dst}"; trap - INT TERM; exit 130' INT TERM
    if cp -pR -- "${src}" "${dst}"; then
      trap - INT TERM
      n="$(find "${dst}" -type l ! -exec test -e {} \; -print | wc -l | tr -d ' ')"
      [[ "${n}" -eq 0 ]] || log "⚠️  [dangling] [${name}] ${rel} 안에 끊긴 심링크 ${n}개 (바깥을 가리키는 상대 링크)"
      log "📥 [${name}] ${rel} → .local/${name}/${rel}"
    else
      trap - INT TERM
      rm -rf -- "${dst}"
      log "⛔ [copy-failed] [${name}] ${rel} — 복사 실패로 되돌림 (소켓·읽기 불가 파일?)"
      rc=1
    fi
  done

  chmod 700 "${ROOT}/.local"
  link_all
  return "${rc}"
}

# ---------------------------------------------------------------- sync

cmd_sync() {
  [[ $# -ge 1 ]] || usage
  require_root

  local id=$1 task_dir rebase=0 names="" name wt bare def rc=0 arg
  shift
  validate_id "${id}"
  task_dir="${ROOT}/tasks/${id}"
  [[ -d "${task_dir}" ]] || die 1 "태스크가 없습니다: ${task_dir}"

  for arg in "$@"; do
    case "${arg}" in
      --rebase) rebase=1 ;;
      --*) die 1 "알 수 없는 옵션: ${arg}" ;;
      *) names="${names}${names:+ }${arg}" ;;
    esac
  done
  [[ -n "${names}" ]] || names="$(task_worktrees "${task_dir}")"

  for name in ${names}; do
    wt="${task_dir}/${name}"
    [[ -f "${wt}/.git" ]] || { log "⚠️  [${name}] worktree 가 없음: ${wt}"; rc=5; continue; }

    if ! git -C "${wt}" fetch origin --quiet; then
      log "⚠️  [offline] [${name}] fetch 실패 — 건너뜀"
      rc=5
      continue
    fi

    if has_tracked_changes "${wt}"; then
      log "⚠️  [dirty] [${name}] 추적 파일에 변경이 있어 건너뜀 (커밋하거나 stash 후 다시)"
      rc=5
      continue
    fi

    bare="$(bare_of_worktree "${wt}")"
    def="$(default_branch "${bare}")" || { log "⚠️  [${name}] 기본 브랜치를 알 수 없음"; rc=5; continue; }

    if git -C "${wt}" merge-base --is-ancestor "origin/${def}" HEAD; then
      log "✅ [${name}] up-to-date (origin/${def} 포함)"
      link_repo "${id}" "${name}"
      continue
    fi

    if [[ "${rebase}" -eq 1 ]]; then
      log "🔀 [${name}] rebase origin/${def}"
      if ! git -C "${wt}" rebase --quiet "origin/${def}"; then
        log "⚠️  [conflict] [${name}] rebase 충돌 — 해결 후 'git -C ${wt} rebase --continue' (취소: --abort)"
        git -C "${wt}" diff --name-only --diff-filter=U >&2
        rc=5
        continue
      fi
    else
      log "🔀 [${name}] merge origin/${def}"
      if ! git -C "${wt}" merge --no-edit --quiet "origin/${def}"; then
        log "⚠️  [conflict] [${name}] merge 충돌 — 해결 후 'git -C ${wt} merge --continue' (취소: --abort)"
        git -C "${wt}" diff --name-only --diff-filter=U >&2
        rc=5
        continue
      fi
    fi

    # upstream 이 심링크 자리를 추적하기 시작하면 merge 가 심링크를 실디렉토리로 바꾼다 → 파일 단위로 재연결
    link_repo "${id}" "${name}"
  done

  return "${rc}"
}

# ---------------------------------------------------------------- done

# 미추적·ignored 파일 중 .local/ 심링크를 뺀 목록
untracked_files() {
  local wt=$1 line path

  # grep 이 0건이면 1 을 돌려주므로 pipefail 에 걸리지 않게 || true
  { git -C "${wt}" status --ignored --porcelain --untracked-files=all | grep -E '^(\?\?|!!) ' || true; } | while IFS= read -r line; do
    path="${line:3}"
    if [[ -L "${wt}/${path}" ]] && [[ "$(readlink "${wt}/${path}")" == *".local/"* ]]; then
      continue
    fi
    # .prompts/ 는 스크래치 — worktree 와 함께 사라지는 게 맞으므로 차단 사유가 아니다
    case "${path}" in .prompts|.prompts/*) continue ;; esac
    printf '%s\n' "${path}"
  done
}

is_locked() {
  local bare=$1 wt=$2

  git -C "${bare}" worktree list --porcelain | awk -v wt="worktree ${wt}" '
    $0 == wt { hit = 1; next }
    hit && /^locked/ { found = 1 }
    hit && /^$/ { hit = 0 }
    END { exit found ? 0 : 1 }'
}

cmd_done()    { run_finish "done"    "$@"; }
cmd_hold()    { run_finish "hold"    "$@"; }
cmd_abandon() { run_finish "abandon" "$@"; }

# done · hold · abandon 공통 구현. mode: done | hold | abandon
# 안전 검사(1단계) 통과 시에만 worktree 를 제거(2단계)하고, 태스크에 worktree 가 하나도
# 안 남으면 notes.md 에 상태를 기록한 뒤 tasks/<ID> → archive/<끝난 달>/<ID> 로 옮긴다.
run_finish() {
  local mode=$1 id task_dir archived notes reason="" date_label finished
  local merged=0 discard=0 delete_branch=0 keep_branch=0 force=0

  shift
  [[ $# -ge 1 ]] || usage
  require_root

  id=$1
  shift
  validate_id "${id}"
  task_dir="${ROOT}/tasks/${id}"
  notes="${task_dir}/notes.md"
  archived="$(find_archived "${id}")" || exit 1

  if [[ ! -d "${task_dir}" ]]; then
    if [[ -n "${archived}" ]]; then
      die 1 "이미 archive 에 있습니다 (상태: $(archive_status "${ROOT}/${archived}/notes.md")). 재개는 resume ${id}"
    fi
    die 1 "태스크가 없습니다: ${task_dir}"
  fi

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --merged)
        [[ "${mode}" == "done" ]] || die 1 "${mode} 은 --merged 를 지원하지 않습니다"
        merged=1; shift ;;
      --discard-untracked) discard=1; shift ;;
      --delete-branch)
        [[ "${mode}" != "hold" ]] || die 1 "hold 는 --delete-branch 를 지원하지 않습니다 — 브랜치를 지우면 재개할 수 없습니다"
        delete_branch=1; keep_branch=0; shift ;;
      --keep-branch)
        [[ "${mode}" == "done" ]] || die 1 "${mode} 은 --keep-branch 를 지원하지 않습니다"
        keep_branch=1; delete_branch=0; shift ;;
      --force) force=1; shift ;;
      --reason)
        [[ "${mode}" != "done" ]] || die 1 "done 은 --reason 을 지원하지 않습니다"
        [[ $# -ge 2 ]] || die 1 "--reason 에 값이 없습니다"
        reason=$2; shift 2 ;;
      *) die 1 "알 수 없는 옵션: $1" ;;
    esac
  done

  if [[ "${mode}" == "done" && "${keep_branch}" -eq 0 ]]; then
    delete_branch=1
  fi

  case "$(pwd)/" in
    "${task_dir}/"*) die 4 "[cwd] 현재 디렉토리가 태스크 안입니다. 밖으로 나간 뒤 실행하세요: cd ${ROOT}" ;;
  esac

  if [[ -e "${ROOT}/.handoff/${id}" ]]; then
    log "⚠️  [handoff] .handoff/${id} 가 남아 있습니다 — 다른 장비로 옮기려고 싼 (pack) 기록을 아직 받지 않았습니다 (이 장비에서 이어가려면 handoff unpack ${id})"
  fi

  # 옮길 자리 (끝난 달) 를 먼저 정한다 — worktree 를 지운 뒤에 옮기지 못하는 일이 없게
  case "${mode}" in
    done)    date_label="완료 일시" ;;
    hold)    date_label="보류 일시" ;;
    abandon) date_label="폐기 일시" ;;
  esac
  [[ -z "${archived}" || ! -f "${notes}" ]] || die 1 "같은 ID 의 기록이 두 곳에 있습니다: tasks/${id} · ${archived} — 견줘 보고 하나만 남기세요"
  [[ -z "${archived}" ]] || die 1 "같은 ID 가 archive 에 이미 있습니다: ${archived} — tasks/${id} 가 옮긴 뒤 남은 폴더면 upgrade 가 모읍니다"
  [[ -f "${notes}" ]] || die 1 "notes.md 가 없어 끝난 때를 기록할 수 없습니다: ${notes} — 'new ${id}' 로 만든 뒤 다시"
  finished="$(notes_field "${notes}" "${date_label}")"
  [[ -n "${finished}" ]] || finished="$(date '+%Y-%m-%d %H:%M')"
  [[ -n "$(month_of "${finished}")" ]] || die 1 "notes.md 의 '${date_label}' 에서 달을 알 수 없습니다: '${finished}' (YYYY-MM-DD HH:MM 꼴로 고친 뒤 다시)"

  local names name wt bare blocks=0 skipped="" files dirty_hint=""
  [[ "${mode}" == "done" ]] || dirty_hint=" — WIP 커밋 후 push 하세요"

  names="$(task_worktrees "${task_dir}")"
  [[ -n "${names}" ]] || log "ℹ️  제거할 worktree 가 없습니다 (레거시 — 기록·이동만 진행)"

  # 1단계: 전부 검사. 하나라도 걸리면 아무것도 지우지 않는다.
  for name in ${names}; do
    wt="${task_dir}/${name}"
    bare="$(bare_of_worktree "${wt}")"

    if is_locked "${bare}" "${wt}"; then
      log "⚠️  [locked] [${name}] 잠긴 worktree — 건너뜀 (git -C ${bare} worktree unlock ${wt})"
      skipped="${skipped}${skipped:+ }${name}"
      continue
    fi

    if ! git -C "${wt}" fetch --prune origin --quiet; then
      if [[ "${force}" -eq 0 ]]; then
        log "⛔ [offline] [${name}] 원격 확인 불가 (fetch 실패) — --force 로만 진행 가능"
        blocks=$((blocks + 1))
      fi
      continue
    fi

    if has_tracked_changes "${wt}" && [[ "${force}" -eq 0 ]]; then
      log "⛔ [dirty] [${name}] 추적 파일에 미커밋 변경${dirty_hint}:"
      git -C "${wt}" status --porcelain | grep -vE '^(\?\?|!!) ' >&2
      blocks=$((blocks + 1))
    fi

    if ! git -C "${wt}" branch -r --contains HEAD | grep -q . && [[ "${merged}" -eq 0 && "${force}" -eq 0 ]]; then
      if [[ "${mode}" == "done" ]]; then
        log "⛔ [unpushed] [${name}] HEAD 가 어느 원격 브랜치에도 없음 (push 안 됨, 또는 squash 머지 후 원격 브랜치 삭제). PR 병합이 확인되면 --merged"
      else
        log "⛔ [unpushed] [${name}] HEAD 가 원격에 없음 — push 하지 않으면 이 머신의 .bares/ 에만 남습니다. push 후 재실행하세요 (무시하려면 --force)"
      fi
      blocks=$((blocks + 1))
    fi

    files="$(untracked_files "${wt}")"
    if [[ -n "${files}" && "${discard}" -eq 0 && "${force}" -eq 0 ]]; then
      log "⛔ [untracked] [${name}] 제거 시 함께 삭제될 미추적·ignored 파일 (--discard-untracked 로 허용):"
      printf '%s\n' "${files}" | sed 's/^/    /' >&2
      blocks=$((blocks + 1))
    fi
  done

  [[ "${blocks}" -eq 0 ]] || die 4 "차단 ${blocks}건 — 아무것도 지우지 않았습니다"

  local target
  target="archive/$(month_of "${finished}")/${id}"
  [[ ! -e "${ROOT}/${target}" ]] || die 1 "옮길 자리에 이미 파일이 있습니다: ${target} — 치운 뒤 다시 실행하세요. 아무것도 지우지 않았습니다"
  prepare_move "tasks/${id}" "${target}" || die 1 "archive 로 옮길 수 없습니다 (위 사유) — 아무것도 지우지 않았습니다"

  # hold·abandon 은 worktree 제거 전에 재개용 브랜치 정보를 남긴다
  if [[ "${mode}" == "hold" || "${mode}" == "abandon" ]]; then
    local preserved="" hash
    for name in ${names}; do
      case " ${skipped} " in *" ${name} "*) continue ;; esac
      wt="${task_dir}/${name}"
      br="$(git -C "${wt}" symbolic-ref --short HEAD 2>/dev/null || true)"
      hash="$(git -C "${wt}" rev-parse --short HEAD 2>/dev/null || true)"
      [[ -n "${br}" ]] || continue
      preserved="${preserved}${preserved:+, }${name} ${br}${hash:+@${hash}}"
    done
    if [[ -n "${preserved}" ]]; then
      notes_set_fields "${notes}" "보존 브랜치" "${preserved}"
      log "🔖 보존 브랜치 기록: ${preserved}"
    fi
  fi

  # 2단계: 제거
  local rc=0 br remove_flags removed=0 is_merged def has_remote origin_exists

  for name in ${names}; do
    case " ${skipped} " in *" ${name} "*) continue ;; esac

    wt="${task_dir}/${name}"
    bare="$(bare_of_worktree "${wt}")"
    br="$(git -C "${wt}" symbolic-ref --short HEAD 2>/dev/null || true)"

    # git 자체도 미추적 파일이 있으면 거부한다. 1단계를 통과했으면 남은 미추적은
    # 허용된 것 (--discard-untracked/--force) 이거나 .local/ 심링크뿐이므로 --force 로 넘긴다.
    remove_flags=""
    if git -C "${wt}" status --ignored --porcelain --untracked-files=all | grep -qE '^(\?\?|!!) '; then
      remove_flags="--force"
    fi

    # shellcheck disable=SC2086
    if ! git -C "${bare}" worktree remove ${remove_flags} -- "${wt}"; then
      log "❌ [${name}] worktree 제거 실패"
      rc=1
      continue
    fi
    git -C "${bare}" worktree prune
    removed=$((removed + 1))
    log "🗑️  [${name}] worktree 제거"

    [[ "${delete_branch}" -eq 1 && -n "${br}" ]] || continue

    has_remote=0
    if git -C "${bare}" branch -r --contains "${br}" | grep -q .; then
      has_remote=1
    fi

    # 원격에 사본이 하나도 없는 브랜치는 지우면 작업이 사라진다 — done 에서 --merged (병합 확인) 일 때만 예외
    if [[ "${has_remote}" -eq 0 && "${merged}" -eq 0 ]]; then
      log "ℹ️  [${name}] 브랜치 유지: ${br} (원격에 사본 없음 — 병합 확인 후 --merged 와 함께)"
      continue
    fi

    origin_exists=0
    if git -C "${bare}" rev-parse --verify --quiet "refs/remotes/origin/${br}" >/dev/null; then
      origin_exists=1
    fi

    # 원격 브랜치는 병합이 확인됐을 때만 지운다. 병합 = 기본 브랜치 origin/<def> 가 브랜치 끝 커밋을 포함.
    # 다른 feature 브랜치가 포함하는 것 (stacked branch) 은 병합이 아니다 — 그 브랜치의 base 를 지우게 된다
    is_merged=0
    if [[ "${mode}" == "done" && "${origin_exists}" -eq 1 ]]; then
      if [[ "${merged}" -eq 1 ]]; then
        is_merged=1
      elif def="$(default_branch "${bare}")" && git -C "${bare}" merge-base --is-ancestor "origin/${br}" "origin/${def}" 2>/dev/null; then
        is_merged=1
      fi
    fi

    # done 은 병합이 확인되지 않은 원격 브랜치가 있으면 로컬 브랜치도 남기고 안내한다
    if [[ "${mode}" == "done" && "${origin_exists}" -eq 1 ]]; then
      if [[ "${is_merged}" -eq 0 ]]; then
        log "ℹ️  [${name}] 로컬 · 원격 브랜치 유지: ${br} / origin/${br} (병합 확인 안 됨 — 병합 후 --merged 와 함께)"
        continue
      fi
    fi

    git -C "${bare}" branch -D "${br}" >/dev/null && log "🧹 [${name}] 로컬 브랜치 삭제: ${br}"

    # abandon 은 원격 브랜치를 절대 지우지 않는다 (로컬만 정리)
    [[ "${mode}" == "done" ]] || continue
    [[ "${origin_exists}" -eq 1 ]] || continue

    if [[ "${is_merged}" -eq 1 ]]; then
      if git -C "${bare}" push --quiet origin --delete "${br}"; then
        log "🧹 [${name}] 원격 브랜치 삭제: origin/${br}"
      else
        log "⚠️  [${name}] 원격 브랜치 삭제 실패: origin/${br}"
        rc=1
      fi
    fi
  done

  # 태스크에 worktree 가 하나도 안 남았을 때만 상태 기록 → archive/ 로 이동 ([locked] 로 남은 게 있으면 보류)
  if [[ -n "$(task_worktrees "${task_dir}")" ]]; then
    log "📄 notes.md 보존 (일부 repo 가 남아 기록·이동을 보류합니다: ${skipped}): ${notes}"
    write_index
    return "${rc}"
  fi

  local now
  now="$(date '+%Y-%m-%d %H:%M')"
  case "${mode}" in
    done)
      notes_set_fields "${notes}" "상태" "완료" "완료 일시" "${now}"
      ;;
    hold)
      if [[ -n "${reason}" ]]; then
        notes_set_fields "${notes}" "상태" "보류" "보류 일시" "${now}" "사유" "${reason}"
      else
        notes_set_fields "${notes}" "상태" "보류" "보류 일시" "${now}"
      fi
      ;;
    abandon)
      if [[ -n "${reason}" ]]; then
        notes_set_fields "${notes}" "상태" "폐기" "폐기 일시" "${now}" "사유" "${reason}"
      else
        notes_set_fields "${notes}" "상태" "폐기" "폐기 일시" "${now}"
      fi
      ;;
  esac
  log "📄 notes.md 갱신: ${notes}"

  # 쓴 값을 다시 읽어 그 달로 — 레거시 태스크는 옛 일시가 보존돼 그 달로 간다
  target="archive/$(month_of "$(notes_field "${notes}" "${date_label}")")/${id}"
  move_task "tasks/${id}" "${target}" || die 1 "archive 로 옮기지 못했습니다 (위 사유) — 기록은 tasks/${id} 에 그대로 있습니다"

  write_index
  return "${rc}"
}

# ---------------------------------------------------------------- list

cmd_list() {
  require_root

  local d id n created status st hidden hidden_rows="" hold_n=0 abandon_n=0 done_n=0

  load_hidden_places
  printf '%-20s %-12s %-16s %s\n' "TASK" "STATUS" "CREATED" "TITLE"

  for d in "${ROOT}"/tasks/*/; do
    [[ -d "${d}" ]] || continue
    id="$(basename "${d}")"
    n="$(task_worktrees "${d}" | grep -c . || true)"
    # 끝난 태스크의 남은 폴더는 목록에 넣지 않는다 (worktree 가 남았으면 보여 준다)
    [[ "${n}" -gt 0 ]] || ! is_finished_leftover "tasks/${id}" || continue
    created="$(grep -m1 '생성 일시' "${d}notes.md" 2>/dev/null || true)"
    created="${created#*: }"
    status="active(${n})"

    [[ "${n}" -eq 0 ]] && status="idle"

    hidden=""
    ! is_hidden_place "tasks/${id}" || hidden=" · 숨김 (색인에 없음)"
    printf '%-20s %-12s %-16s %s%s\n' "${id}" "${status}" "${created:--}" "$(notes_title "${d}notes.md" "${id}")" "${hidden}"
  done

  while IFS= read -r d; do
    st="$(archive_status "${d}/notes.md")"
    case "${st}" in
      보류) hold_n=$((hold_n + 1)) ;;
      폐기) abandon_n=$((abandon_n + 1)) ;;
      *)   done_n=$((done_n + 1)) ;;
    esac

    # 색인에 없는 끝난 태스크는 여기에서만 볼 수 있다
    ! is_hidden_place "${d#"${ROOT}/"}" || hidden_rows="${hidden_rows}  ${d#"${ROOT}/"} — ${st} · $(notes_title "${d}/notes.md" "${d##*/}") · 숨김 (색인에 없음)"$'\n'
  done < <(archived_task_dirs)
  printf 'archive: 보류 %s · 폐기 %s · 완료 %s — INDEX.md 참고\n' "${hold_n}" "${abandon_n}" "${done_n}"
  printf '%s' "${hidden_rows}"

  if upgrade_needed; then
    log "ℹ️  워크스페이스가 현재 스킬 버전보다 오래됐습니다 — 'upgrade' 로 반영"
  fi

  write_index
}

cmd_index() {
  require_root
  write_index
}

# ---------------------------------------------------------------- resume

cmd_resume() {
  [[ $# -ge 1 ]] || usage
  require_root

  local id=$1 archived task_dir notes prev_status prev_when prev_reason prev_branches
  local specs=() rest entry repo br now
  shift
  validate_id "${id}"
  archived="$(find_archived "${id}")" || exit 1
  task_dir="${ROOT}/tasks/${id}"
  notes="${ROOT}/${archived}/notes.md"

  [[ -n "${archived}" ]] || die 1 "archive 에 태스크가 없습니다: ${id}"
  if [[ -d "${task_dir}" ]]; then
    ! is_finished_leftover "tasks/${id}" || die 1 "tasks/${id} 에 다른 장비에서 끝낸 뒤 남은 파일이 있습니다 — upgrade 로 모은 뒤 다시 resume 하세요"
    die 1 "이미 tasks/ 에 있는 태스크입니다: ${task_dir}"
  fi
  prepare_move "${archived}" "tasks/${id}" || die 1 "tasks/ 로 옮길 수 없습니다 (위 사유)"

  prev_status="$(archive_status "${notes}")"
  case "${prev_status}" in
    보류) prev_when="$(notes_field "${notes}" '보류 일시')" ;;
    폐기) prev_when="$(notes_field "${notes}" '폐기 일시')" ;;
    *)   prev_when="$(notes_field "${notes}" '완료 일시')" ;;
  esac
  prev_reason="$(notes_field "${notes}" '사유')"
  prev_branches="$(notes_field "${notes}" '보존 브랜치')"

  notes_remove_fields "${notes}" "상태" "완료 일시" "보류 일시" "폐기 일시" "사유" "보존 브랜치"
  now="$(date '+%Y-%m-%d %H:%M')"
  notes_append_resume_record "${notes}" "${now} (${prev_status} ${prev_when}${prev_reason:+, 사유: ${prev_reason}})"

  move_task "${archived}" "tasks/${id}" || die 1 "tasks/ 로 옮기지 못했습니다 (위 사유)"

  if [[ $# -gt 0 ]]; then
    specs=("$@")
  elif [[ -n "${prev_branches}" ]]; then
    rest="${prev_branches}"
    while [[ -n "${rest}" ]]; do
      if [[ "${rest}" == *", "* ]]; then
        entry="${rest%%, *}"
        rest="${rest#*, }"
      else
        entry="${rest}"
        rest=""
      fi
      repo="${entry%% *}"
      br="${entry#* }"
      br="${br%%@*}"
      [[ -n "${repo}" && -n "${br}" ]] && specs+=("${repo}=${br}")
    done
  fi

  if [[ ${#specs[@]} -gt 0 ]]; then
    log "🌿 보존 브랜치로 worktree 재생성"
    cmd_new "${id}" "${specs[@]}" || true
  else
    log "ℹ️  repo 정보가 없어 worktree 를 만들지 않았습니다 — new ${id} <repo> 로 추가하세요"
  fi

  write_index
  log "🔄 기본 브랜치가 전진했을 수 있으니 sync ${id} 를 실행하세요"
}

# ---------------------------------------------------------------- upgrade

# 어떤 파일도 고치기 전에 원격과 맞춘다. 이전을 해도 되면 0, 미뤄야 하면 이유를 알리고 1.
# 다른 장비가 먼저 옮겼으면 그 결과를 받아야 같은 태스크를 두 번 옮기지 않는다
upgrade_sync_remote() {
  git -C "${ROOT}" rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0

  if git_in_progress "${ROOT}" || [[ -n "$(git -C "${ROOT}" ls-files -u)" ]]; then
    log "⛔ [in-progress] 워크스페이스 repo 에 끝나지 않은 merge · rebase 가 있습니다 — 끝내거나 취소한 뒤 다시"
    return 1
  fi

  [[ -n "$(git -C "${ROOT}" remote)" ]] || return 0

  if ! git -C "${ROOT}" fetch -q 2>/dev/null; then
    log "⛔ [offline] 원격을 확인하지 못했습니다 (fetch 실패) — 다른 장비가 먼저 옮겼는지 알 수 없어 미룹니다. 연결된 뒤 다시"
    return 1
  fi

  if ! git -C "${ROOT}" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
    [[ -n "$(git -C "${ROOT}" branch -r)" ]] || return 0
    log "⛔ [upstream] 지금 브랜치에 원격 추적 브랜치가 없어 원격이 앞섰는지 알 수 없습니다 — git branch --set-upstream-to 로 정한 뒤 다시"
    return 1
  fi

  integrate_fetched_remote && return 0
  [[ $? -ne 2 ]] || return 1
  log "⛔ [conflict] 원격 변경과 자동으로 합치지 못했습니다 (충돌, 또는 다른 세션의 미커밋 파일과 겹침) — 직접 합친 뒤 다시"
  return 1
}

# 옛 자리의 끝난 태스크를 달 폴더로 옮기고, 옮긴 ID 를 UPGRADE_MOVED 에, 못 옮긴 것을 UPGRADE_UNMOVABLE 에 더한다
UPGRADE_MOVED=()
UPGRADE_UNMOVABLE=()
UPGRADE_EDITED=""   # 옮기기 전에 커밋하지 않은 편집 · 새 파일이 있던 태스크마다 '    <ID>: <파일들>' 한 줄
upgrade_archived_tasks() {
  local dir id month edited

  for dir in "${ROOT}"/archive/*/; do
    dir="${dir%/}"
    id="${dir##*/}"
    [[ -f "${dir}/notes.md" ]] || continue
    ! is_month "${id}" || continue
    month="$(movable_month "${id}")"

    if [[ -z "${month}" ]]; then
      log "⚠️  [${id}] archive/${id} 를 옮길 수 없음 — $(unmovable_reason "${id}")"
      UPGRADE_UNMOVABLE+=("${id}")
      continue
    fi

    case "$(pwd)/" in
      "${dir}/"*)
        log "ℹ️  [${id}] 현재 디렉토리 안이라 건너뜀 — 밖으로 나간 뒤 upgrade 를 다시 실행하세요"
        UPGRADE_UNMOVABLE+=("${id}")
        continue
        ;;
    esac

    edited="$(uncommitted_files "archive/${id}")"
    if move_task "archive/${id}" "archive/${month}/${id}"; then
      UPGRADE_MOVED+=("${id}")
      note_edited_task "${id}" "${edited}"
    else
      UPGRADE_UNMOVABLE+=("${id}")
    fi
  done
}

# 이전 커밋에 함께 올라갈 커밋하지 않은 편집을 적어 둔다 — 다른 세션이 쓰던 것일 수 있어 커밋한 뒤 이름을 알린다
note_edited_task() {
  local id=$1 files=$2

  [[ -z "${files}" ]] || UPGRADE_EDITED="${UPGRADE_EDITED}    ${id}: $(paste -sd ' ' - <<< "${files}")"$'\n'
}

# archive/<ID> 를 옮길 수 없는 까닭 한 줄
unmovable_reason() {
  local id=$1 places

  places="$(archived_places "${id}")"

  if [[ "${places}" == *$'\n'* ]]; then
    printf '같은 ID 가 여러 자리에 있음 (%s). 하나만 남기세요\n' "$(paste -sd ' ' - <<< "${places}")"
  elif ! ( validate_id "${id}" ) >/dev/null 2>&1; then
    printf '폴더 이름이 TASK-ID 형식이 아님\n'
  elif [[ -z "$(month_of "$(finished_at "${ROOT}/archive/${id}/notes.md")")" ]]; then
    printf "notes.md 머리말에 상태에 맞는 종료 일시가 없음 ('- 완료 일시: YYYY-MM-DD HH:MM' 꼴로 넣으세요)\n"
  else
    printf '옮길 자리에 같은 이름의 폴더가 있음\n'
  fi
}

# 다른 장비에서 옮겨진 뒤 이 장비의 옛 자리 (tasks/<ID> · archive/<ID>) 에 남은 파일을 태스크의 지금 자리로 모은다
upgrade_leftovers() {
  local dir place id target

  for dir in "${ROOT}"/tasks/*/ "${ROOT}"/archive/*/; do
    dir="${dir%/}"
    place="${dir#"${ROOT}/"}"
    id="${dir##*/}"
    [[ -d "${dir}" ]] || continue
    ! is_month "${id}" || continue
    target="$(leftover_target "${place}")"

    if [[ -z "${target}" ]]; then
      ! is_finished_leftover "${place}" \
        || log "ℹ️  [${id}] 끝난 태스크인데 ${place} 바로 아래에 worktree · 저장소가 남아 있거나 archive 의 자리가 둘이라 두었습니다 — 필요한 변경을 옮기고 정리한 뒤 upgrade 를 다시 실행하세요"
      continue
    fi

    case "$(pwd)/" in
      "${dir}/"*) log "ℹ️  [${id}] 현재 디렉토리 안이라 남은 파일을 두었습니다 — 밖으로 나간 뒤 다시"; continue ;;
    esac

    fill_month_rules
    merge_leftover "${place}" "${target}"
  done
}

# 달 폴더 태스크의 끊긴 상대 링크를 고친다. 이번에 옮기지 않은 태스크의 미커밋 md 는 다른 세션이 쓰는 중일 수 있어 두고 알린다.
# 고친 파일을 UPGRADE_LINKED 에 담는다. 인자: 커밋할 태스크 ID 들
UPGRADE_LINKED=()
upgrade_links() {
  local file id broken ids=" $* "

  UPGRADE_LINKED=()
  if ! broken="$(perl "${LINK_FIXER}" broken "${ROOT}")"; then
    log "⚠️  상대 링크를 살피지 못했습니다 (perl)"
    return 0
  fi

  while IFS= read -r file; do
    [[ -n "${file}" ]] || continue
    id="${file#archive/*/}"
    id="${id%%/*}"

    if [[ "${ids}" != *" ${id} "* && -n "$(git -C "${ROOT}" status --porcelain -- "${file}" 2>/dev/null)" ]]; then
      log "ℹ️  미커밋 변경이 있어 링크를 고치지 않음: ${file} — 커밋한 뒤 upgrade 를 다시"
      continue
    fi

    perl "${LINK_FIXER}" heal "${ROOT}" "${file}" >/dev/null || { log "⚠️  상대 링크를 고치지 못했습니다: ${file}"; continue; }
    UPGRADE_LINKED+=("${file}")
    log "🔗 상대 링크를 새 자리에 맞춤: ${file}"
  done <<< "${broken}"
}

# 옮기지 않은 문서 (진행 중 태스크 · 루트 문서 · docs/ 등 추적하는 다른 폴더의 md · 그룹을 묶는 상위 폴더) 에서 옮긴 태스크를 가리키다 끊긴 링크를 알린다.
# 다른 세션이 쓰는 중일 수 있어 고치지 않는다
report_incoming_links() {
  local top place link new found=""

  top="$(git -C "${ROOT}" rev-parse --show-toplevel 2>/dev/null)" || top="${ROOT}"

  while IFS=$'\037' read -r place link new; do
    [[ -z "${place}" ]] || found="${found}    ${place}  ${link} → ${new}"$'\n'
  done < <(perl "${LINK_FIXER}" incoming "${ROOT}" "${top}" 2>/dev/null)

  [[ -z "${found}" ]] || log "ℹ️  옮기지 않은 문서에서 끊긴 링크 (고치지 않았습니다 — 손으로 고치세요):"$'\n'"${found%$'\n'}"
}

# 커밋할 태스크 ID — 이번에 옮긴 것과, HEAD 에는 옛 자리 (archive/<ID>/, 또는 notes.md 없이 파일만 남은 tasks/<ID>/) 에 있는데
# 지금은 archive 의 다른 자리에만 있는 것 (앞선 upgrade 가 커밋 전에 멈췄거나, 남은 파일을 모았을 때)
upgrade_task_ids() {
  local path id places

  {
    printf '%s\n' ${UPGRADE_MOVED[@]+"${UPGRADE_MOVED[@]}"}

    while IFS= read -r path; do
      id="${path##*/}"
      ! is_month "${id}" && ( validate_id "${id}" ) >/dev/null 2>&1 || continue
      [[ ! -f "${ROOT}/${path}/notes.md" ]] || continue
      places="$(archived_places "${id}")"
      [[ -n "${places}" && "${places}" != *$'\n'* ]] || continue
      # 끝내고 커밋하지 않은 태스크는 그 세션이 commit 할 몫이다
      [[ "${path}" != tasks/* ]] || ! git -C "${ROOT}" cat-file -e "HEAD:./${path}/notes.md" 2>/dev/null || continue
      printf '%s\n' "${id}"
    done < <(git -C "${ROOT}" -c core.quotePath=false ls-tree -d --name-only HEAD -- archive/ tasks/ 2>/dev/null)
  } | awk 'NF && !seen[$0]++'
}

# 태스크 자리의 커밋하지 않은 편집 · 새 파일을 한 줄씩 (지우기는 빼고, ROOT 기준)
uncommitted_files() {
  {
    git -C "${ROOT}" -c core.quotePath=false diff --name-only --relative --no-renames --diff-filter=d HEAD -- "$1" 2>/dev/null
    git -C "${ROOT}" -c core.quotePath=false ls-files --others --exclude-standard -- "$1" 2>/dev/null || true
  } | awk '!seen[$0]++'
}

# 이미 옮겨져 있던 태스크에서, 옮기기 전 자리의 HEAD 에 같은 내용이 없는 스테이징된 파일 (ROOT 기준). 인자: 태스크 자리들
staged_edits() {
  local path blob place rel same

  while IFS= read -r -d '' path; do
    blob="$(git -C "${ROOT}" rev-parse -q --verify ":./${path}")" || continue
    rel="${path}"
    for place in "$@"; do
      rel="${rel#"${place}/"}"
    done

    same=0
    for place in "$@"; do
      [[ "$(git -C "${ROOT}" rev-parse -q --verify "HEAD:./${place}/${rel}" 2>/dev/null)" != "${blob}" ]] || same=1
    done
    [[ "${same}" -eq 1 ]] || printf '%s\n' "${path}"
  done < <(git -C "${ROOT}" diff --cached --name-only --relative --no-renames --diff-filter=d -z -- "$@" 2>/dev/null)
}

# HEAD 의 tasks/CLAUDE.md 에 지금 템플릿을 반영한 것이 지금 파일과 같으면 0 — 사용자의 다른 미커밋 변경이 섞이지 않았을 때만 커밋한다
tasks_claude_committable() {
  local file="${ROOT}/tasks/CLAUDE.md" expected committable=1

  git -C "${ROOT}" cat-file -e "HEAD:./tasks/CLAUDE.md" 2>/dev/null || { cmp -s -- "${TASKS_CLAUDE_TEMPLATE}" "${file}"; return; }
  expected="$(mktemp)" || return 1
  git -C "${ROOT}" show "HEAD:./tasks/CLAUDE.md" > "${expected}"

  if claude_markers_intact "${expected}"; then
    replace_marker_block "${expected}" "$(claude_marker_block "${TASKS_CLAUDE_TEMPLATE}")"
    ! cmp -s -- "${expected}" "${file}" || committable=0
  else
    ! cmp -s -- "${TASKS_CLAUDE_TEMPLATE}" "${file}" || committable=0
  fi

  rm -f -- "${expected}"
  return "${committable}"
}

# upgrade 가 바꾼 것만 경로를 지정해 커밋하고 push 한다. 인자: 커밋할 태스크 ID 들
commit_upgrade() {
  local id place message places=() candidates=() task_places=()

  if ! git -C "${ROOT}" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    log "ℹ️  git repo 가 아니거나 첫 커밋 전이라 커밋하지 않았습니다"
    return 0
  fi

  for id in "$@"; do
    task_places=()
    while IFS= read -r place; do
      # 진행 중인 태스크의 변경은 넣지 않는다 (끝낸 뒤 커밋하지 않은 tasks/<ID> 의 지우기만)
      [[ "${place}" != tasks/* || ! -f "${ROOT}/${place}/notes.md" ]] || continue
      task_places+=("${place}")
    done < <(record_places "${id}")
    carry_between_places "${task_places[@]}"
    places+=("${task_places[@]}")
  done

  candidates=(${places[@]+"${places[@]}"} ${UPGRADE_LINKED[@]+"${UPGRADE_LINKED[@]}"})
  while IFS= read -r place; do
    candidates+=("${place}")
  done < <(index_paths)
  ! gitignore_committable || candidates+=(".gitignore")

  if tasks_claude_committable; then
    candidates+=("tasks/CLAUDE.md")
  elif [[ -n "$(git -C "${ROOT}" status --porcelain -- tasks/CLAUDE.md 2>/dev/null)" ]]; then
    log "ℹ️  tasks/CLAUDE.md 에 다른 미커밋 변경이 섞여 있어 올리지 않았습니다 — 확인한 뒤 경로를 지정해 커밋하세요"
  fi

  stage_records ${places[@]+"${places[@]}"} -- ${candidates[@]+"${candidates[@]}"}

  for id in "$@"; do
    [[ " ${UPGRADE_MOVED[*]-} " != *" ${id} "* ]] || continue
    task_places=()
    while IFS= read -r place; do
      task_places+=("${place}")
    done < <(record_places "${id}")
    note_edited_task "${id}" "$(staged_edits "${task_places[@]}")"
  done

  if [[ ${#STAGED_PATHS[@]} -gt 0 ]]; then
    message="taskspace upgrade 반영"
    [[ $# -eq 0 ]] || message="taskspace upgrade — 끝난 태스크 $#개를 달 폴더로 옮김"
    commit_staged "${message}" || die 1 "커밋 실패 — 옮긴 것은 그대로 있습니다. 원인을 푼 뒤 upgrade 를 다시 실행하세요"
    [[ -z "${UPGRADE_EDITED}" ]] || log "⚠️  옮긴 태스크의 커밋하지 않았던 편집 · 새 파일도 이 커밋에 함께 올라갔습니다 (다른 세션이 쓰던 것이면 그 세션에 알리세요):"$'\n'"${UPGRADE_EDITED%$'\n'}"
  fi

  if ! git -C "${ROOT}" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
    [[ -z "$(git -C "${ROOT}" remote)" ]] || log "ℹ️  원격 추적 브랜치가 없어 push 하지 않았습니다"
    return 0
  fi

  up_to_date_with_upstream || push_records
}

# 달 폴더에 있지만 아직 커밋하지 않은 다른 태스크를 알린다 — 끝낸 세션이 commit 할 몫이라 upgrade 가 섞어 올리지 않는다
report_uncommitted_archived() {
  local id ids

  ids="$(git -C "${ROOT}" -c core.quotePath=false status --porcelain --untracked-files=all -- archive 2>/dev/null \
    | sed -n "s|^.. \"\{0,1\}\(.*/\)\{0,1\}archive/${MONTH_GLOB}/\([^/]*\)/.*|\2|p" | LC_ALL=C sort -u)" || return 0

  while IFS= read -r id; do
    [[ -z "${id}" ]] || log "ℹ️  [${id}] 달 폴더에 커밋하지 않은 변경이 있습니다 — 'commit ${id}' 로 올리세요"
  done <<< "${ids}"
}

# 플러그인 업데이트를 워크스페이스에 반영 (멱등 — 중간에 멈춰도 다시 돌리면 이어진다). 자동 실행은 하지 않는다 — 사용자가 upgrade 를 요청하거나
# list/new·세션 시작 훅 (check) 이 안내했을 때만. 순서: 원격 확인 → 무시 규칙 → 끝난 태스크를 달 폴더로 (tasks/ 에 남은 레거시 완료 태스크는
# done 경로로) → 남은 파일 → 링크 → tasks/CLAUDE.md · 색인 → 그 변경만 커밋 · push. 원격을 확인 · 합치지 못하면 아무것도 고치지 않는다
cmd_upgrade() {
  locate_root

  local d id n finished edited skipped_cwd="" idle_list="" claude_result tracked_subdirs task_ids=()

  UPGRADE_EDITED=""
  UPGRADE_MOVED=()
  UPGRADE_UNMOVABLE=()
  upgrade_sync_remote || die 1 "${UPGRADE_DEFERRED} (위 사유) — 아무것도 옮기지 않았습니다"
  clean_stale_temps
  fill_default_ignores

  for d in "${ROOT}"/tasks/*/; do
    [[ -d "${d}" ]] || continue
    id="$(basename "${d}")"
    n="$(task_worktrees "${d}" | grep -c . || true)"
    [[ "${n}" -eq 0 ]] || continue
    ! is_finished_leftover "tasks/${id}" || continue

    finished="$(notes_field "${d}notes.md" '완료 일시')"
    if [[ -z "${finished}" ]]; then
      idle_list="${idle_list}${idle_list:+, }${id}"
      continue
    fi

    # done 경로가 멈추는 경우 (ID 형식 오류 · archive 에 같은 ID · 달을 알 수 없음) 는 건너뛰고 보고만 한다
    if ! legacy_movable "${id}"; then
      log "⚠️  [${id}] 옮길 수 없어 건너뜀 (TASK-ID 형식이 아니거나, archive 에 이미 있거나, 완료 일시가 YYYY-MM-DD 꼴이 아님) — 직접 정리하세요"
      UPGRADE_UNMOVABLE+=("${id}")
      continue
    fi

    case "$(pwd)/" in
      "${d}"*)
        log "ℹ️  [${id}] 현재 디렉토리 안이라 건너뜀 — 밖으로 나간 뒤 upgrade 를 다시 실행하세요"
        skipped_cwd="${skipped_cwd}${skipped_cwd:+, }${id}"
        continue
        ;;
    esac

    log "📦 [${id}] 레거시 이전 (done 경로 재사용)"
    edited="$(uncommitted_files "tasks/${id}")"
    if ( cmd_done "${id}" ); then
      UPGRADE_MOVED+=("${id}")
      note_edited_task "${id}" "${edited}"
    else
      log "⚠️  [${id}] 이전 실패 — 위 로그를 확인하세요"
      UPGRADE_UNMOVABLE+=("${id}")
    fi
  done

  upgrade_archived_tasks
  upgrade_leftovers

  while IFS= read -r id; do
    task_ids+=("${id}")
  done < <(upgrade_task_ids)
  upgrade_links ${task_ids[@]+"${task_ids[@]}"}

  claude_result="$(upgrade_tasks_claude)"
  log "🗺️  tasks/CLAUDE.md: ${claude_result}"

  tracked_subdirs="$(tracked_archive_subdirs)"
  if [[ "${tracked_subdirs}" -gt 0 ]]; then
    log "ℹ️  이미 추적 중인 archive 하위 폴더 ${tracked_subdirs}개는 그대로 둔다 (제외 규칙은 추적하지 않던 파일에만 적용)"
  fi

  write_index
  commit_upgrade ${task_ids[@]+"${task_ids[@]}"}
  report_incoming_links
  report_uncommitted_archived
  while IFS= read -r id; do
    log "⚠️  기록이 두 곳에 있는 태스크: ${id} — 견줘 보고 하나만 남기세요"
  done < <(duplicate_tasks)

  log "✅ upgrade 요약: 달 폴더로 옮김 ${#UPGRADE_MOVED[@]}건${skipped_cwd:+ · cwd 로 건너뜀: ${skipped_cwd}}${idle_list:+ · 수동 처리 필요(완료 일시 없는 idle): ${idle_list}}$([[ ${#UPGRADE_UNMOVABLE[@]} -eq 0 ]] || printf ' · %s: %s' "${UPGRADE_UNMOVABLE_LABEL}" "${UPGRADE_UNMOVABLE[*]}") · CLAUDE.md: ${claude_result}"
}

# upgrade 가 처리할 루트를 한 줄씩 — 지금 루트가 든 저장소 (루트 밖이면 cwd 의 저장소) 의 루트 모두.
# 저장소가 없거나 지금 루트가 찾는 범위 밖이면 지금 루트 하나. TASKSPACE_ROOT 를 주면 그 하나
upgrade_roots() {
  local current="" top="" root roots="" found=0

  current="$(find_root 2>/dev/null)" || current=""
  if [[ -z "${TASKSPACE_ROOT:-}" ]]; then
    top="$(git -C "${current:-.}" rev-parse --show-toplevel 2>/dev/null)" || top=""
  fi

  if [[ -n "${top}" ]]; then
    while IFS= read -r root; do
      # 지금 루트는 cwd 와 같은 표기로 둔다 — cwd 가 든 태스크를 옮기지 않는 판정이 경로 글자를 견준다
      if [[ -n "${current}" && "${root}" -ef "${current}" ]]; then
        root="${current}"
        found=1
      fi
      roots="${roots}${root}"$'\n'
    done < <(repo_roots "${top}")
  fi

  if [[ -n "${current}" && "${found}" -eq 0 ]]; then
    roots="${current}"$'\n'
  fi

  printf '%s' "${roots}"
}

# 같은 저장소의 워크스페이스를 모두 upgrade 한다. 하나면 그대로 돌리고, 여럿이면 전역 상태가 섞이지 않게 그룹마다 자기 스크립트를 따로 부른다
cmd_upgrade_all() {
  local root roots=() output status line summary="" failed=0 deferred=0

  while IFS= read -r root; do
    roots+=("${root}")
  done < <(upgrade_roots)

  if [[ ${#roots[@]} -le 1 ]]; then
    [[ ${#roots[@]} -eq 0 ]] || TASKSPACE_ROOT="${roots[0]}"
    cmd_upgrade
    return
  fi

  output="$(mktemp)" || die 1 "임시 파일을 만들지 못했습니다"

  for root in "${roots[@]}"; do
    # 원격 확인 · 합치기는 저장소 전체의 일이라 남은 그룹도 같은 이유로 멈춘다
    if [[ "${deferred}" -eq 1 ]]; then
      failed=$((failed + 1))
      summary="${summary}  ⛔ ${root##*/}: 위와 같은 이유로 미룸"$'\n'
      continue
    fi

    log "── [${root##*/}]"
    status=0
    TASKSPACE_ROOT="${root}" /bin/bash "${SCRIPT_DIR}/taskspace.sh" upgrade 2>&1 | tee "${output}" >&2 || status=$?
    line="$(sed -n 's/^✅ upgrade 요약: //p' "${output}" | tail -n 1)"

    if [[ "${status}" -ne 0 ]]; then
      failed=$((failed + 1))
      line="$(grep '^❌ ' "${output}" | tail -n 1)" || line="❌ 멈춤 (종료코드 ${status})"
      summary="${summary}  ⛔ ${root##*/}: ${line#❌ }"$'\n'
      [[ "${line}" != "❌ ${UPGRADE_DEFERRED}"* ]] || deferred=1
    elif [[ "${line}" == *"${UPGRADE_UNMOVABLE_LABEL}"* ]]; then
      failed=$((failed + 1))
      summary="${summary}  ⚠️  ${root##*/}: ${line}"$'\n'
    else
      summary="${summary}  ✅ ${root##*/}: ${line}"$'\n'
    fi
  done

  rm -f -- "${output}"
  log "── 그룹 ${#roots[@]}개 중 $((${#roots[@]} - failed))개 끝남"
  log "${summary%$'\n'}"
  [[ "${failed}" -eq 0 ]] || exit 1
}

# 이미 추적 중인 archive 하위 폴더 (archive/<ID>/<폴더>/ · archive/<달>/<ID>/<폴더>/) 의 수. 태스크 문서 자리 (_docs/) 는 규칙대로 추적되는 것이라 세지 않는다. git repo 밖이면 0
tracked_archive_subdirs() {
  git -C "${ROOT}" -c core.quotePath=false ls-files -- archive 2>/dev/null | awk -F/ -v docs="${DOCS_DIR}" '
    { task = ($2 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]$/) ? 3 : 2 }
    NF > task + 1 && $(task + 1) != docs { print $2 "/" $3 "/" $(task + 1) }
  ' | sort -u | grep -c . || true
}

# ---------------------------------------------------------------- requires (요구 선언)
#
# requires.txt — 이 워크스페이스에서 일하는 장비에 있어야 하는 것을 한 줄씩 선언한다 (형식 상세: references/requires.md)
#   plugin <이름>@<마켓플레이스> [<최소 버전>] [optional]
#   path   <경로> [optional] [-- <없을 때 보여 줄 안내. {dir} 은 선언 파일이 있는 폴더로 바뀐다>]
#
# 선언 파일의 글은 워크스페이스 repo 에서 온 것이라 셸로 평가하지 않는다 — eval · 명령 치환 · 변수 확장 · glob 없이
# 글자로만 다루고 (~/ · $HOME/ · {dir} 치환만 한다), 모델 컨텍스트에 들어가는 길이에 상한을 둔다.
# 여기 함수들은 전부 읽기 전용이다 (세션 시작 훅이 부른다).

REQUIRES_FILE_NAME="requires.txt"
REQUIRES_MAX_LINES=200   # 선언 파일에서 읽는 줄 수
REQUIRES_MAX_LINE=1000   # 한 줄 길이. 넘으면 알 수 없는 줄
REQUIRES_MAX_ITEMS=10    # 세션 시작 안내에 싣는 항목 수
REQUIRES_MAX_PATH=200    # path 줄의 경로 길이
REQUIRES_MAX_HINT=300    # 안내문 길이 ({dir} 치환 뒤). 넘으면 자르지 않고 생략한다 — 잘린 명령이 실행되면 안 된다
REQUIRES_SEP=$'\037'     # 레코드 필드 구분 (입력에서 제어 문자를 지우므로 겹치지 않는다. 공백 문자가 아니라 빈 필드가 유지된다)

# 선언 파일 경로를 stdout 으로 (없으면 출력 없음). 루트의 실제 경로에서 시작해 그 루트가 속한 git repo 의 꼭대기
# (.git 이 폴더든 파일이든) 까지 올라가며 처음 만난 파일 하나. 세션 cwd 가 아니라 루트 기준이라 어디서 열어도 같은 파일이다.
# 루트가 git repo 안이 아니면 루트의 파일만 본다 (홈 폴더 같은 무관한 상위 파일을 줍지 않는다)
requires_file() {
  local start dir first=""

  start="$(cd "${ROOT}" 2>/dev/null && pwd -P)" || return 0
  dir="${start}"

  while true; do
    if [[ -z "${first}" && -f "${dir}/${REQUIRES_FILE_NAME}" ]]; then
      first="${dir}/${REQUIRES_FILE_NAME}"
    fi

    if [[ -e "${dir}/.git" ]]; then
      [[ -n "${first}" ]] && printf '%s\n' "${first}"
      return 0
    fi

    [[ "${dir}" == "/" || -z "${dir}" ]] && break
    dir="${dir%/*}"
    [[ -n "${dir}" ]] || dir="/"
  done

  if [[ "${first}" == "${start}/${REQUIRES_FILE_NAME}" ]]; then
    printf '%s\n' "${first}"
  fi

  return 0
}

# 앞뒤 공백을 뗀 글을 stdout 으로 (fork 없음)
requires_trim() {
  local text=$1

  text="${text#"${text%%[![:space:]]*}"}"
  text="${text%"${text##*[![:space:]]}"}"
  printf '%s' "${text}"
}

# 선언 파일을 읽어 레코드를 한 줄씩 stdout 으로: <종류>␟<대상>␟<최소 버전>␟<optional 0|1>␟<안내문>
# 종류는 plugin · path · unknown (형식에 맞지 않는 줄 — 대상 자리에 원문 앞부분)
requires_entries() {
  local file=$1 dir line kind rest left target need opt extra hint out

  dir="${file%/*}"

  # 제어 문자 (탭 · CR 포함) 는 공백으로 바꾼다 — 경로 안에 있었다면 공백 든 경로가 되어 알 수 없는 줄로 걸린다.
  # 끝 개행이 없는 마지막 줄도 읽고, 앞 REQUIRES_MAX_LINES 줄만 본다 (줄마다 fork 가 있어 훅 제한 5초를 지키려는 것).
  # 긴 줄은 read 앞에서 자른다 — bash 는 파이프를 한 바이트씩 읽어 수 MB 파일이면 읽기만으로 몇 초가 든다.
  # 한 글자가 최대 4바이트라, 남긴 길이로도 REQUIRES_MAX_LINE 자를 넘는 줄인지 똑같이 가려진다
  while IFS= read -r line || [[ -n "${line}" ]]; do
    # 아주 긴 줄은 다듬지 않고 넘긴다 — 공백만 수만 자인 줄에서 앞뒤 공백 떼기가 훅 제한을 넘긴다
    if [[ "${#line}" -gt "${REQUIRES_MAX_LINE}" ]]; then
      printf 'unknown%s(%s자를 넘는 줄)%s%s0%s\n' "${REQUIRES_SEP}" "${REQUIRES_MAX_LINE}" "${REQUIRES_SEP}" "${REQUIRES_SEP}" "${REQUIRES_SEP}"
      continue
    fi

    line="${line#$'\xef\xbb\xbf'}"   # UTF-8 BOM
    line="$(requires_trim "${line}")"
    [[ -n "${line}" && "${line}" != "#"* ]] || continue

    kind="${line%%[[:space:]]*}"
    rest=""
    [[ "${line}" == *[[:space:]]* ]] && rest="$(requires_trim "${line#*[[:space:]]}")"
    target="" need="" opt="" extra="" hint=""

    case "${kind}" in
      plugin)
        read -r target need opt extra <<<"${rest}" || true

        if [[ "${need}" == "optional" && -z "${opt}" ]]; then
          opt="optional"
          need=""
        fi

        # 이름·마켓의 첫 글자는 영숫자만 — `-` 로 시작하면 jq 와 설치 명령이 옵션으로 읽는다
        if [[ ! "${target}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
          || [[ -n "${need}" && ! "${need}" =~ ^v?[0-9]+(\.[0-9]+)*$ ]] \
          || [[ -n "${opt}" && "${opt}" != "optional" ]] || [[ -n "${extra}" ]]; then
          kind="unknown"
        fi
        ;;
      path)
        left="${rest}"

        if [[ "${rest}" == *" -- "* ]]; then
          left="${rest%% -- *}"
          hint="$(requires_trim "${rest#* -- }")"
        elif [[ "${rest}" == *" --" ]]; then
          left="${rest% --}"
        fi

        read -r target opt extra <<<"${left}" || true

        # 공백이 든 경로는 extra 로 넘쳐 여기서 걸린다. 상대 경로는 기준이 모호해 받지 않는다
        if [[ -z "${target}" || "${#target}" -gt "${REQUIRES_MAX_PATH}" ]] \
          || [[ "${target}" != /* && "${target}" != "~/"* && "${target}" != '$HOME/'* ]] \
          || [[ -n "${opt}" && "${opt}" != "optional" ]] || [[ -n "${extra}" ]]; then
          kind="unknown"
        fi
        ;;
      *)
        kind="unknown"
        ;;
    esac

    if [[ "${kind}" == "unknown" ]]; then
      printf 'unknown%s%s%s%s0%s\n' "${REQUIRES_SEP}" "${line:0:80}" "${REQUIRES_SEP}" "${REQUIRES_SEP}" "${REQUIRES_SEP}"
      continue
    fi

    # {dir} → 선언 파일이 있는 폴더. 치환 결과를 다시 훑지 않게 앞에서부터 잘라 붙인다
    out=""
    while [[ "${hint}" == *'{dir}'* ]]; do
      out="${out}${hint%%'{dir}'*}${dir}"
      hint="${hint#*'{dir}'}"
    done
    hint="${out}${hint}"
    [[ "${#hint}" -le "${REQUIRES_MAX_HINT}" ]] || hint="(안내문이 길어 생략 — 선언 파일 참고)"

    if [[ "${opt}" == "optional" ]]; then opt=1; else opt=0; fi

    printf '%s%s%s%s%s%s%s%s%s\n' "${kind}" "${REQUIRES_SEP}" "${target}" "${REQUIRES_SEP}" "${need}" "${REQUIRES_SEP}" "${opt}" "${REQUIRES_SEP}" "${hint}"
  done < <(head -n "${REQUIRES_MAX_LINES}" "${file}" 2>/dev/null | LC_ALL=C tr '\000-\011\013-\037\177' ' ' \
    | LC_ALL=C cut -b "1-$((REQUIRES_MAX_LINE * 4 + 1))")
}

# 설치 기록에서 플러그인 상태를 뽑는다. 인자는 <이름@마켓> <최소 버전> 쌍. 인자 순서대로 한 줄씩: <대상>␟<상태>␟<설치 버전>
# 상태: ok · missing · low · unknown (최소 버전이 있는데 설치 버전을 숫자로 읽을 수 없음 — 최소 버전이 없으면 설치만 돼 있으면 ok). 실패하면 0 이 아닌 종료코드 (호출 쪽이 판정 불가로 처리)
requires_plugin_status() {
  local installed=$1
  shift

  jq -r --arg cwd "$(pwd -P)" --arg sep "${REQUIRES_SEP}" '
    def nums:
      sub("^v"; "") | (split("-")[0] // "") | (split("+")[0] // "") | split(".")
      | if length > 0 and all(.[]; test("^[0-9]+$")) then map(tonumber) else null end;
    def pad: . + [range(length; 8) | 0];

    ((.plugins // {}) | if type == "object" then . else {} end) as $plugins
    | $ARGS.positional as $args
    | range(0; $args | length; 2) as $i
    | $args[$i] as $target
    | $args[$i + 1] as $need
    | [ ($plugins[$target] | if type == "array" then . else [] end)[]
        | select(type == "object")
        | select((.projectPath // null) as $project
            | $project == null or $cwd == $project or ($cwd | startswith($project + "/")))
        | (.version // "" | tostring) ] as $versions
    | if ($versions | length) == 0 then [$target, "missing", ""]
      else
        ([ $versions[] | {text: ., nums: nums} | select(.nums != null) ] | max_by(.nums | pad)) as $best
        | if $need == "" then [$target, "ok", ($best.text // $versions[0])]
          elif $best == null then [$target, "unknown", $versions[0]]
          elif ($best.nums | pad) < ($need | nums | pad) then [$target, "low", $best.text]
          else [$target, "ok", $best.text]
          end
      end
    | join($sep)
  ' "${installed}" --args "$@"
}

# 선언 전체를 판정해 한 줄씩 stdout 으로: <종류>␟<대상>␟<최소 버전>␟<optional>␟<상태>␟<설치 버전>␟<안내문>
# 상태 — plugin: ok · missing · low · unknown · skip:<사유> (판정 불가) / path: ok · absent / 공통: skipped (환경변수로 뺌) / unknown 줄: unknown
requires_report() {
  local file=$1 entries installed kind target need opt hint status have skip_reason="" plugin_lines="" expanded skip_list
  local -a plugin_args

  skip_list=" ${TASKSPACE_REQUIRES_SKIP:-} "
  skip_list="${skip_list//[[:space:]]/ }"

  entries="$(requires_entries "${file}")"
  [[ -n "${entries}" ]] || return 0

  plugin_args=()
  while IFS="${REQUIRES_SEP}" read -r kind target need opt hint; do
    [[ "${kind}" == "plugin" ]] && plugin_args+=("${target}" "${need}")
  done <<<"${entries}"

  if [[ "${#plugin_args[@]}" -gt 0 ]]; then
    installed="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}/plugins/installed_plugins.json"

    if ! command -v jq >/dev/null 2>&1; then
      skip_reason="jq 없음"
    elif [[ ! -f "${installed}" ]]; then
      skip_reason="설치 기록 없음"
    elif ! plugin_lines="$(requires_plugin_status "${installed}" "${plugin_args[@]}" 2>/dev/null)"; then
      skip_reason="설치 기록을 읽을 수 없음"
      plugin_lines=""
    elif [[ "$(grep -c . <<<"${plugin_lines}")" -ne $((${#plugin_args[@]} / 2)) ]]; then
      # 빈 파일 · JSON 문서가 둘 이어진 파일은 jq 가 성공해도 줄 수가 어긋난다 — 줄 순서로 맞추므로 믿지 않는다
      skip_reason="설치 기록을 읽을 수 없음"
      plugin_lines=""
    fi
  fi

  # jq 는 인자 순서대로 한 줄씩 내므로 plugin 줄을 만날 때마다 fd 3 에서 한 줄씩 꺼낸다
  exec 3<<<"${plugin_lines}"

  while IFS="${REQUIRES_SEP}" read -r kind target need opt hint; do
    status="" have=""

    case "${kind}" in
      plugin)
        if [[ -n "${skip_reason}" ]]; then
          status="skip:${skip_reason}"
        else
          IFS="${REQUIRES_SEP}" read -r _ status have <&3 || status="skip:설치 기록을 읽을 수 없음"
        fi
        ;;
      path)
        expanded="${target}"
        case "${target}" in
          "~/"*)     expanded="${HOME}/${target#\~/}" ;;
          '$HOME/'*) expanded="${HOME}/${target#\$HOME/}" ;;
        esac

        if [[ -e "${expanded}" ]]; then status="ok"; else status="absent"; fi
        ;;
      *)
        status="unknown"
        ;;
    esac

    if [[ "${kind}" != "unknown" ]]; then
      case "${skip_list}" in
        *" all "* | *" ${target} "*) status="skipped" ;;
      esac
    fi

    printf '%s%s%s%s%s%s%s%s%s%s%s%s%s\n' "${kind}" "${REQUIRES_SEP}" "${target}" "${REQUIRES_SEP}" "${need}" "${REQUIRES_SEP}" "${opt}" \
      "${REQUIRES_SEP}" "${status}" "${REQUIRES_SEP}" "${have}" "${REQUIRES_SEP}" "${hint}"
  done <<<"${entries}"

  exec 3<&-
}

# 필수 항목 중 이 장비에 없는 것이 있으면 한 줄 안내를 stdout 으로 (세션 시작 훅용). 없거나 선언 파일이 없으면 출력 없음.
# optional · 판정 불가 · 비교 불가는 알리지 않는다 — 안내된 명령으로 없앨 수 없는 사유는 세션마다 끝없이 뜬다
requires_notice() {
  local file kind target need opt status have hint item items="" count=0

  file="$(requires_file)"
  [[ -n "${file}" ]] || return 0

  while IFS="${REQUIRES_SEP}" read -r kind target need opt status have hint; do
    [[ "${opt}" == "0" ]] || continue

    case "${kind}:${status}" in
      plugin:missing) item="${target} 미설치 → claude plugin install ${target}" ;;
      plugin:low)     item="${target} ${have} < ${need} → claude plugin marketplace update ${target#*@} && claude plugin update ${target}" ;;
      path:absent)    item="${target} 없음${hint:+ → ${hint}}" ;;
      *) continue ;;
    esac

    count=$((count + 1))
    [[ "${count}" -le "${REQUIRES_MAX_ITEMS}" ]] && items="${items}${items:+; }${item}"
  done < <(requires_report "${file}")

  [[ "${count}" -gt 0 ]] || return 0
  [[ "${count}" -le "${REQUIRES_MAX_ITEMS}" ]] || items="${items}; 외 $((count - REQUIRES_MAX_ITEMS))건"

  printf 'taskspace 워크스페이스 (%s) 가 요구하는 것 중 이 장비에 없는 것이 있습니다 (선언: %s): %s. 하던 일을 먼저 하고, 사용자에게 한 줄로 알린 뒤 수락하면 안내된 명령을 실행하세요 (플러그인은 새 세션부터 적용). 사용자가 없는 세션이면 실행하지 말고 넘어가세요. 선택 항목을 포함한 전체는 taskspace 스킬의 requires 로 봅니다.\n' \
    "${ROOT}" "${file}" "${items}"
}

# 선언 전체 (optional 포함) 와 이 장비의 상태를 표로. 읽기 전용, 항상 exit 0 (locate_root 는 폴더를 만들어서 쓰지 않는다)
cmd_requires() {
  local file kind target need opt status have hint text label disabled=""

  if ! ROOT="$(find_root 2>/dev/null)"; then
    printf 'taskspace 루트 (.bares/ 또는 repos.txt 가 있는 디렉토리) 를 찾지 못했습니다\n'
    return 0
  fi

  file="$(requires_file)" || true
  if [[ -z "${file}" ]]; then
    printf '선언 파일 (%s) 이 없습니다 — 이 워크스페이스는 요구 점검을 하지 않습니다\n' "${REQUIRES_FILE_NAME}"
    return 0
  fi

  # 설치됐지만 꺼진 플러그인은 설치 기록에 드러나지 않는다. 여기서는 5초 제한이 없으므로 CLI 에 묻는다 (실패하면 이 판정만 건너뛴다)
  if command -v claude >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    disabled="$(claude plugin list --json 2>/dev/null </dev/null | jq -r '.[]? | select(.enabled == false) | .id' 2>/dev/null)" || disabled=""
  fi

  printf '선언: %s\n' "${file}"
  printf '%-7s %-52s %-8s %-8s %s\n' "KIND" "TARGET" "NEED" "HAVE" "STATUS"

  while IFS="${REQUIRES_SEP}" read -r kind target need opt status have hint; do
    label="${target}"
    [[ "${opt}" == "1" ]] && label="${target} (optional)"

    if [[ "${kind}" == "plugin" && "${status}" == "ok" ]] && grep -qxF -- "${target}" <<<"${disabled}"; then
      status="disabled"
    fi

    case "${kind}:${status}" in
      *:ok)            text="ok" ;;
      *:skipped)       text="건너뜀 (TASKSPACE_REQUIRES_SKIP)" ;;
      plugin:missing)  text="미설치 → claude plugin install ${target}" ;;
      plugin:low)      text="낮음 → claude plugin marketplace update ${target#*@} && claude plugin update ${target}" ;;
      plugin:disabled) text="꺼짐 → claude plugin enable ${target}" ;;
      plugin:unknown)  text="버전 비교 불가" ;;
      plugin:skip:*)   text="판정 불가 (${status#skip:})" ;;
      path:absent)     text="없음${hint:+ → ${hint}}" ;;
      *)               kind="?"; text="알 수 없는 줄" ;;
    esac

    printf '%-7s %-52s %-8s %-8s %s\n' "${kind}" "${label}" "${need:--}" "${have:--}" "${text}"
  done < <(requires_report "${file}" 2>/dev/null)

  return 0
}

# 워크스페이스를 묶은 저장소의 꼭대기에서 연 세션에, upgrade 가 남은 그룹 이름을 한 줄로 (cmd_check 용)
groups_notice() {
  local top root names=""

  [[ -z "${TASKSPACE_ROOT:-}" ]] || return 0
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || return 0
  [[ "$(pwd -P)" == "$(cd "${top}" && pwd -P)" ]] || return 0

  while IFS= read -r root; do
    [[ -z "$(ROOT="${root}"; MONTH_RULES_OK=0; upgrade_reasons 2>/dev/null)" ]] || names="${names}${names:+, }${root##*/}"
  done < <(repo_roots "${top}")

  [[ -n "${names}" ]] || return 0
  printf 'taskspace 워크스페이스를 묶은 저장소 (%s) 의 그룹에 플러그인 업데이트 반영이 남아 있습니다: %s. 사용자에게 한 줄로 알리고, 수락하면 taskspace 스킬의 upgrade 를 여기에서 한 번 실행하세요 (그룹을 모두 처리합니다).\n' "${top}" "${names}"
}

# 세션 시작 훅이 부른다. 워크스페이스 안에서 연 세션이면 한 줄 안내를 stdout 으로 (세션 컨텍스트에 실린다):
# upgrade 사유가 있으면 한 줄, requires.txt 의 필수 항목이 이 장비에 없으면 한 줄. 둘은 서로 막지 않는다.
# 파일을 만들거나 고치지 않는다 (require_root 를 쓰지 않는 이유). 훅이 세션을 방해하지 않게 항상 exit 0
cmd_check() {
  local reasons duplicates

  ROOT="$(find_root 2>/dev/null)" || { groups_notice 2>/dev/null || true; return 0; }
  # repos.txt 만 우연히 있는 다른 프로젝트를 워크스페이스로 보지 않는다 (세팅된 워크스페이스에는 tasks/ 가 있다)
  [[ -d "${ROOT}/tasks" ]] || { groups_notice 2>/dev/null || true; return 0; }
  # TASKSPACE_ROOT 를 전역으로 둔 장비에서, 워크스페이스 밖에서 연 세션에는 알리지 않는다
  case "$(pwd -P)/" in
    "$(cd "${ROOT}" && pwd -P)/"*) ;;
    *) return 0 ;;
  esac
  reasons="$(upgrade_reasons 2>/dev/null | paste -sd '|' - | sed 's/|/, /g')" || reasons=""

  if [[ -n "${reasons}" ]]; then
    printf 'taskspace 워크스페이스 (%s) 에 플러그인 업데이트 반영이 남아 있습니다: %s. 사용자에게 한 줄로 알리고, 수락하면 taskspace 스킬의 upgrade 를 실행하세요.\n' "${ROOT}" "${reasons}"
  fi

  # upgrade 가 고를 수 없는 것이라 upgrade 사유와 따로 알린다
  duplicates="$(duplicate_tasks | paste -sd '|' - | sed 's/|/, /g')" || duplicates=""
  if [[ -n "${duplicates}" ]]; then
    printf 'taskspace 워크스페이스 (%s) 에 기록이 두 곳에 있는 태스크가 있습니다: %s. 사용자에게 한 줄로 알리고, 견줘 보고 하나만 남기세요.\n' "${ROOT}" "${duplicates}"
  fi

  # upgrade 안내를 먼저 낸 뒤에 본다 — 요구 점검 쪽의 실패가 위 안내를 막지 않게 격리한다
  requires_notice 2>/dev/null || true
  task_docs_notice 2>/dev/null || true

  return 0
}

# ---------------------------------------------------------------- 태스크 문서 (references/task-docs.md)

# 파일에서 가장 긴 줄의 글자 수. UTF-8 의 이어지는 바이트 (0x80-0xBF) 를 빼고 센다 — awk 의 length 는 구현마다 바이트 · 글자로 갈린다
longest_line_chars() {
  LC_ALL=C tr -d '\200-\277' < "$1" | LC_ALL=C awk '{ if (length($0) > longest) longest = length($0) } END { print longest + 0 }'
}

# progress.md 가 상한을 넘었으면 무엇이 넘었는지 한 줄을 stdout 으로 (안 넘었으면 출력 없음)
progress_over_limit() {
  local file=$1 bytes longest reasons=""

  bytes="$(file_bytes "${file}")"
  longest="$(longest_line_chars "${file}")"

  if [[ "${bytes}" -gt "${PROGRESS_MAX_BYTES}" ]]; then
    reasons="$(human_bytes "${bytes}") — 상한 $(human_bytes "${PROGRESS_MAX_BYTES}")"
  fi

  if [[ "${longest}" -gt "${PROGRESS_MAX_LINE}" ]]; then
    reasons="${reasons}${reasons:+ · }가장 긴 줄 ${longest}자 — 상한 ${PROGRESS_MAX_LINE}자"
  fi

  [[ -z "${reasons}" ]] || printf '%s\n' "${reasons}"
}

# 세션 시작 훅용 (cmd_check). cwd 가 태스크 안이고 하위 세션이 아닐 때만 — 하위 세션은 태스크 기록을 쓰지 않는다.
# progress.md 가 상한을 넘었거나, 없는데 notes.md 가 크면 한 줄을 stdout 으로
task_docs_notice() {
  local root_dir here id task_dir over bytes

  [[ -z "${CHILD_SESSION_DEPTH:-}" || "${CHILD_SESSION_DEPTH}" == "0" ]] || return 0

  root_dir="$(cd "${ROOT}" && pwd -P)"
  here="$(pwd -P)/"

  case "${here}" in
    "${root_dir}/tasks/"*/*) ;;
    *) return 0 ;;
  esac

  id="${here#"${root_dir}/tasks/"}"
  id="${id%%/*}"
  task_dir="${ROOT}/tasks/${id}"
  [[ -f "${task_dir}/notes.md" ]] || return 0

  if [[ -f "${task_dir}/progress.md" ]]; then
    over="$(progress_over_limit "${task_dir}/progress.md")"
    [[ -z "${over}" ]] || printf 'taskspace 태스크 %s 의 progress.md 가 상한을 넘었습니다 (%s). 하던 일을 먼저 하고, 끝난 흐름 줄과 경과를 지운다 (taskspace 스킬 「태스크 문서」 의 정리).\n' "${id}" "${over}"
    return 0
  fi

  bytes="$(file_bytes "${task_dir}/notes.md")"
  [[ "${bytes}" -gt "${NOTES_NO_PROGRESS_BYTES}" ]] || return 0
  printf 'taskspace 태스크 %s (notes.md %s) 에 지금 판이 없습니다 — progress.md 에 지금 상태를 쓴다 (notes.md 는 그대로 둔다. 틀은 taskspace 스킬 「태스크 문서」).\n' "${id}" "$(human_bytes "${bytes}")"
}

# 문서 자리가 어긋났으면 한 줄 — progress 「문서」 의 `문서 자리:` 줄과 다른 자리에 문서가 있거나, 줄이 없는데 두 자리를 다 쓴다
doc_place_notice() {
  local task_dir=$1 top_docs=$2 dir_docs=$3 place=""

  [[ ! -f "${task_dir}/progress.md" ]] || place="$(sed -n '/^문서 자리:/{s/^문서 자리:[[:space:]]*//p;q;}' "${task_dir}/progress.md")"

  case "${place}" in
    "${DOCS_DIR}/"*|"${DOCS_DIR}")
      [[ -z "${top_docs}" ]] || printf '문서 자리는 %s/ 인데 태스크 폴더 바로 아래에도 문서가 있음: %s — %s/ 로 옮기거나 문서 자리 줄을 고친다\n' "${DOCS_DIR}" "${top_docs}" "${DOCS_DIR}"
      ;;
    "")
      [[ -z "${top_docs}" || -z "${dir_docs}" ]] || printf '두 자리를 다 씀 — 태스크 폴더 바로 아래: %s / %s/: %s. 문서 자리는 태스크마다 하나 — 한쪽으로 모으고 progress 「문서」 에 `문서 자리:` 줄을 쓴다\n' "${top_docs}" "${DOCS_DIR}" "${dir_docs}"
      ;;
    *)
      [[ -z "${dir_docs}" ]] || printf '문서 자리는 태스크 폴더 바로 아래인데 %s/ 에도 문서가 있음: %s — 한쪽으로 모은다\n' "${DOCS_DIR}" "${dir_docs}"
      ;;
  esac
}

# 태스크 폴더 바로 아래 md 와 태스크 문서 자리 (_docs/) 의 md 마다 크기 · 줄 수 · 가장 긴 줄, 같은 이름이 두 자리에 다 있으면 알림,
# progress.md 는 상한 초과 여부와 절별 크기. 읽기 전용
cmd_docs() {
  [[ $# -eq 1 ]] || usage
  local id=$1 task_dir archived file base progress over name bytes lines both="" top_docs="" dir_docs="" sep=$'\037'

  validate_id "${id}"
  ROOT="$(find_root)" || die 2 "taskspace 루트 (.bares/ 또는 repos.txt 가 있는 디렉토리) 를 찾지 못했습니다"
  task_dir="${ROOT}/tasks/${id}"
  if [[ ! -d "${task_dir}" ]]; then
    archived="$(find_archived "${id}")" || exit 1
    [[ -n "${archived}" ]] || die 1 "태스크가 없습니다: ${id} (tasks/ · archive/)"
    task_dir="${ROOT}/${archived}"
  fi

  for file in "${task_dir}"/*.md "${task_dir}/${DOCS_DIR}"/*.md; do
    [[ -f "${file}" ]] || continue
    printf '%s — %s · %s줄 · 가장 긴 줄 %s자\n' "${file#"${task_dir}/"}" "$(human_bytes "$(file_bytes "${file}")")" \
      "$(wc -l < "${file}" | tr -d ' ')" "$(longest_line_chars "${file}")"
    base="$(basename "${file}")"
    if [[ "${file}" == "${task_dir}/${DOCS_DIR}/"* ]]; then
      dir_docs="${dir_docs}${dir_docs:+, }${base}"
      continue
    fi

    case "${base}" in
      progress.md|notes.md|CLAUDE.md) continue ;;
    esac

    top_docs="${top_docs}${top_docs:+, }${base}"
    [[ -f "${task_dir}/${DOCS_DIR}/${base}" ]] || continue
    both="${both}${both:+, }${base}"
  done

  if [[ -n "${both}" ]]; then
    printf '같은 이름이 태스크 폴더 바로 아래와 %s/ 에 다 있음: %s — 문서 자리는 태스크마다 하나 (progress 「문서」 의 `문서 자리:`), 한쪽으로 합친다\n' \
      "${DOCS_DIR}" "${both}"
  fi

  doc_place_notice "${task_dir}" "${top_docs}" "${dir_docs}"

  progress="${task_dir}/progress.md"
  if [[ ! -f "${progress}" ]]; then
    printf 'progress.md: 없음 — 처음 쓸 때 만든다\n'
    return 0
  fi

  over="$(progress_over_limit "${progress}")"
  if [[ -n "${over}" ]]; then
    printf 'progress.md: 상한 넘음 — %s\n' "${over}"
  else
    printf 'progress.md: 상한 안 (%s · 한 줄 %s자)\n' "$(human_bytes "${PROGRESS_MAX_BYTES}")" "${PROGRESS_MAX_LINE}"
  fi

  while IFS="${sep}" read -r name bytes lines; do
    printf '  %s — %s · %s줄\n' "${name}" "$(human_bytes "${bytes}")" "${lines}"
  done < <(LC_ALL=C awk -v sep="${sep}" '
    /^## / { if (name != "") print name sep bytes sep lines; name = $0; bytes = 0; lines = 0 }
    name != "" { bytes += length($0) + 1; lines++ }
    END { if (name != "") print name sep bytes sep lines }
  ' "${progress}")
}

# ---------------------------------------------------------------- statusline-link
#
# 태스크의 원문 주소를 status line 의 Cmd+클릭 링크로 남기는 파일. status line 스크립트는 환경변수 STATUSLINE_LINK_URL 이 없으면
# 세션 폴더에서 위로 올라가며 이 파일을 찾아 첫 줄을 쓴다 — 손으로 다시 연 세션 · 그 세션이 띄운 하위 세션에도 링크가 남게.
# 꼴은 읽는 쪽과 맞춘 계약이다: 첫 줄이 주소, 끝에 개행 하나, ^https?://[[:graph:]]+$ (공백 · 제어 문자 없음)

STATUSLINE_LINK_FILE=".statusline-link"

# status line 링크 꼴이면 0. C 로케일로 본다 — [[:graph:]] 가 ASCII 로 좁혀져 읽는 쪽 로케일과 상관없이 받아들여진다
is_statusline_url() {
  ( LC_ALL=C; [[ "$1" =~ ^https?://[[:graph:]]+$ ]] )
}

# 주소가 없으면 링크를 읽어 stdout 에 한 줄 (파일이 없거나 꼴이 아니면 출력 없이 0), 있으면 쓴다 (덮어씀).
# 진행 중인 태스크만 다룬다 — archive 로 옮긴 태스크는 세션을 열지 않는다
cmd_statusline_link() {
  [[ $# -eq 1 || $# -eq 2 ]] || usage
  local id=$1 url=${2:-} task_dir file current=""

  validate_id "${id}"
  ROOT="$(find_root)" || die 2 "taskspace 루트 (.bares/ 또는 repos.txt 가 있는 디렉토리) 를 찾지 못했습니다"
  task_dir="${ROOT}/tasks/${id}"
  [[ -d "${task_dir}" ]] || die 1 "진행 중인 태스크가 아닙니다: tasks/${id}"
  file="${task_dir}/${STATUSLINE_LINK_FILE}"
  [[ ! -f "${file}" ]] || current="$(head -n 1 "${file}")"

  if [[ $# -eq 1 ]]; then
    if [[ ! -f "${file}" ]]; then
      log "ℹ️  status line 링크가 없습니다: tasks/${id}/${STATUSLINE_LINK_FILE}"
      return 0
    fi

    if ! is_statusline_url "${current}"; then
      log "⚠️  status line 링크 파일의 첫 줄이 http(s) 주소 꼴이 아닙니다 (status line 도 무시한다) — 다시 쓰세요: tasks/${id}/${STATUSLINE_LINK_FILE}"
      return 0
    fi

    printf '%s\n' "${current}"
    return 0
  fi

  is_statusline_url "${url}" || die 1 "status line 링크는 공백 · 제어 문자 없는 http(s) 주소만 씁니다: '${url}'"
  [[ "${current}" != "${url}" ]] || current=""
  printf '%s\n' "${url}" > "${file}.tmp.$$"
  mv -- "${file}.tmp.$$" "${file}"
  log "🔗 status line 링크: tasks/${id}/${STATUSLINE_LINK_FILE} ← ${url}${current:+ (이전: ${current})}"
}

# ---------------------------------------------------------------- commit

# git 명령을 index.lock 이 풀릴 때까지 몇 번 다시 시도한다 (여러 세션이 동시에 commit 할 때)
git_retry() {
  local attempt

  for attempt in 1 2 3 4 5; do
    "$@" && return 0
    [[ -e "$(git -C "${ROOT}" rev-parse --git-path index.lock 2>/dev/null)" ]] || return 1
    sleep 1
  done

  return 1
}

# 장비마다 따로 채우는 워크스페이스 설정 파일이면 0 — 아무 폴더의 .gitignore (자동 채우기) 와 tasks/CLAUDE.md (upgrade).
# 경로는 repo 꼭대기 기준이다 — 워크스페이스 여럿을 묶은 상위 repo 에서는 <그룹>/.gitignore · <그룹>/tasks/CLAUDE.md
is_settings_path() {
  case "$1" in
    .gitignore|*/.gitignore|tasks/CLAUDE.md|*/tasks/CLAUDE.md) return 0 ;;
  esac
  return 1
}

# 장비마다 따로 채운 워크스페이스 설정이 미커밋으로 남아 있고 다른 장비가 같은 내용을 먼저 push 했으면, 내용이 같아도 merge 가
# "would be overwritten" 으로 멈춘다. repo 전체 (상위 repo 면 다른 워크스페이스 것도) 에서 작업 폴더 내용이 원격과 똑같은 설정 파일과,
# 더한 줄뿐이고 그 줄이 모두 원격 판에 있는 .gitignore 만 HEAD 로 되돌린다 — 합치면 그 내용이 들어오므로 잃는 것이 없다. 되돌린 파일마다 '<꼭대기 기준 경로>\t<되돌리기 전 내용의 blob>' 을 stdout 으로
revert_settings_same_as_remote() {
  local top=$1 remote=$2 path blob

  while IFS= read -r path; do
    is_settings_path "${path}" || continue
    [[ -f "${top}/${path}" ]] || continue
    git -C "${top}" cat-file -e "HEAD:${path}" 2>/dev/null || continue
    git -C "${top}" cat-file -e "${remote}:${path}" 2>/dev/null || continue
    cmp -s <(git -C "${top}" show "${remote}:${path}") "${top}/${path}" || ignore_additions_in_remote "${top}" "${remote}" "${path}" || continue
    blob="$(git -C "${top}" hash-object -w -- "${path}")" || continue
    git -C "${top}" checkout -q HEAD -- "${path}" 2>/dev/null || continue
    printf '%s\t%s\n' "${path}" "${blob}"
  done < <(git -C "${top}" -c core.quotePath=false diff --name-only HEAD 2>/dev/null)
}

# <옛 파일> 에서 <새 파일> 로 더한 줄을 한 줄씩. 지우거나 고친 줄이 있으면 1 (끝 개행 유무는 보지 않는다)
added_lines() {
  local changes

  changes="$(diff <(awk 1 "$1") <(awk 1 "$2") || true)"
  sed -n 's/^> //p' <<< "${changes}"
  ! grep -q '^<' <<< "${changes}"
}

# 미커밋 .gitignore 의 바뀐 것이 더한 줄뿐이고 그 줄이 모두 원격 판에 있으면 0
ignore_additions_in_remote() {
  local top=$1 remote=$2 path=$3 added line remote_text

  [[ "${path}" == ".gitignore" || "${path}" == */.gitignore ]] || return 1
  added="$(added_lines <(git -C "${top}" show "HEAD:${path}") "${top}/${path}")" || return 1
  remote_text="$(git -C "${top}" show "${remote}:${path}")"

  while IFS= read -r line; do
    [[ -z "${line}" ]] || grep -qxF -- "${line}" <<< "${remote_text}" || return 1
  done <<< "${added}"
}

# 색인 (INDEX.md · tasks/INDEX.md) 경로면 0. repo 꼭대기 기준이라 그룹 폴더의 것도 센다
is_index_path() {
  [[ "$1" == "INDEX.md" || "$1" == */INDEX.md ]]
}

# 원격이 바꾼 색인이 이 장비에 커밋하지 않은 채 바뀌어 있으면 (명령마다 다시 쓰는 생성 파일) 합치기를 막는다 — taskspace 가 쓴 색인만
# HEAD 로 되돌린다. 되돌린 것은 '<경로>\t<되돌리기 전 blob>' (지워져 있었으면 blob 자리에 -) 으로 stdout 에
revert_generated_indexes() {
  local top=$1 remote=$2 path blob

  while IFS= read -r -d '' path; do
    is_index_path "${path}" || continue

    if [[ -e "${top}/${path}" ]]; then
      is_generated_index "${top}/${path}" || continue
      blob="$(git -C "${top}" hash-object -w -- "${path}")" || continue
      [[ "${blob}" != "$(git -C "${top}" rev-parse -q --verify "HEAD:${path}" 2>/dev/null)" ]] || continue
    else
      blob="-"
    fi

    if git -C "${top}" cat-file -e "HEAD:${path}" 2>/dev/null; then
      is_generated_index <(git -C "${top}" show "HEAD:${path}") || continue
      git -C "${top}" checkout -q HEAD -- "${path}" 2>/dev/null || continue
    else
      [[ "${blob}" != "-" ]] || continue
      git -C "${top}" rm -q --cached -- "${path}" >/dev/null 2>&1 || true
      rm -f -- "${top}/${path}"
    fi

    printf '%s\t%s\n' "${path}" "${blob}"
  done < <(git -C "${top}" diff --name-only --no-renames -z HEAD "${remote}" 2>/dev/null)
}

# 합치기에 실패했을 때 되돌린 설정 파일 · 색인을 되돌리기 전 내용으로 다시 써 둔다. 그 사이 다른 세션이 고쳤으면 (HEAD 와 달라짐) 건드리지 않는다
restore_reverted_settings() {
  local top=$1 reverted=$2 path blob

  while IFS=$'\t' read -r path blob; do
    [[ -n "${path}" ]] || continue
    git -C "${top}" diff --quiet HEAD -- "${path}" 2>/dev/null || continue

    if [[ "${blob}" == "-" ]]; then
      rm -f -- "${top}/${path}"
      continue
    fi

    git -C "${top}" cat-file blob "${blob}" > "${top}/${path}.tmp.$$" 2>/dev/null || continue
    mv -- "${top}/${path}.tmp.$$" "${top}/${path}"
  done <<< "${reverted}"
}

# 충돌한 단계 (2 = 받아 둔 쪽, 3 = 얹는 쪽) 의 내용이 모두 taskspace 가 쓴 색인이면 0. 지운 쪽은 단계가 없다
conflict_is_generated_index() {
  local top=$1 path=$2 stage found=1

  for stage in 2 3; do
    git -C "${top}" cat-file -e ":${stage}:${path}" 2>/dev/null || continue
    is_generated_index <(git -C "${top}" show ":${stage}:${path}") || return 1
    found=0
  done

  return "${found}"
}

# .gitignore 충돌 — 양쪽 다 줄을 더하기만 했으면 두 쪽의 줄을 모두 담는다. 순서가 뜻을 바꾸는 줄은 제자리에 넣는다 (아니면 1)
merge_ignore_conflict() {
  local top=$1 path=$2 file="$1/$2" added line month_missing=0

  git -C "${top}" cat-file -e ":1:${path}" 2>/dev/null || return 1
  added_lines <(git -C "${top}" show ":1:${path}") <(git -C "${top}" show ":2:${path}" 2>/dev/null) >/dev/null || return 1
  added="$(added_lines <(git -C "${top}" show ":1:${path}") <(git -C "${top}" show ":3:${path}" 2>/dev/null))" || return 1
  git -C "${top}" show ":2:${path}" > "${file}" || return 1

  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    ! grep -qxF -- "${line}" "${file}" || continue

    if grep -qxF -- "${line}" <<< "${MONTH_IGNORE_LINES}"; then
      month_missing=1
    elif [[ "${line}" == "${ARCHIVE_IGNORE_LINE}" ]]; then
      insert_before_docs_lines "${file}" "${line}"
    else
      append_line "${file}" "${line}"
    fi
  done <<< "${added}"

  [[ "${month_missing}" -eq 0 ]] || insert_month_rules "${file}"
  git -C "${top}" add -- "${path}"
}

# 태스크 파일의 경로 (꼭대기 기준) 를 나눠 PATH_GROUP (그룹 폴더, 끝에 '/') · PATH_PLACE (태스크 자리) · PATH_ID · PATH_REST 에 담는다. 아니면 1
split_task_path() {
  local rest=$1 head month=""

  PATH_GROUP=""
  while [[ "${rest}" == */* ]]; do
    head="${rest%%/*}"
    rest="${rest#*/}"

    if [[ "${head}" == "tasks" || "${head}" == "archive" ]]; then
      if [[ "${head}" == "archive" ]] && is_month "${rest%%/*}"; then
        month="${rest%%/*}/"
        rest="${rest#*/}"
      fi

      [[ "${rest}" == */* ]] || return 1
      PATH_ID="${rest%%/*}"
      PATH_REST="${rest#*/}"
      PATH_PLACE="${PATH_GROUP}${head}/${month}${PATH_ID}"
      return 0
    fi

    PATH_GROUP="${PATH_GROUP}${head}/"
  done

  return 1
}

# 한쪽이 옮긴 태스크를 다른 쪽이 옛 자리에서 고친 충돌 — 같은 태스크 ID 의 같은 파일이 새 자리에 하나뿐이면 거기에 편집을 합친다.
# 새 자리의 파일에 커밋하지 않은 변경이 있거나 (덮으면 잃는다) 겹쳐 고쳤으면 1
resolve_moved_task_file() {
  local top=$1 path=$2 stage=2 candidate target="" work merged=1

  split_task_path "${path}" || return 1
  git -C "${top}" cat-file -e ":1:${path}" 2>/dev/null || return 1
  git -C "${top}" cat-file -e ":2:${path}" 2>/dev/null || stage=3
  [[ "${stage}" -eq 3 ]] || ! git -C "${top}" cat-file -e ":3:${path}" 2>/dev/null || return 1

  while IFS= read -r -d '' candidate; do
    [[ "${candidate}" != "${path}" && "${candidate}" == */"${PATH_ID}/${PATH_REST}" ]] || continue
    [[ -z "${target}" ]] || return 1
    target="${candidate}"
  done < <(git -C "${top}" ls-files --cached -z -- ":(glob)${PATH_GROUP}tasks/${PATH_ID}/**" ":(glob)${PATH_GROUP}archive/${PATH_ID}/**" \
    ":(glob)${PATH_GROUP}archive/${MONTH_GLOB}/${PATH_ID}/**")

  [[ -n "${target}" && -f "${top}/${target}" && ! -L "${top}/${target}" ]] || return 1
  git -C "${top}" cat-file -e ":0:${target}" 2>/dev/null || return 1
  git -C "${top}" diff --quiet -- "${target}" 2>/dev/null || return 1
  work="$(mktemp -d)" || return 1

  if git -C "${top}" show ":1:${path}" > "${work}/base" && git -C "${top}" show ":${stage}:${path}" > "${work}/edited" \
    && git -C "${top}" show ":0:${target}" > "${work}/moved"; then
    if cmp -s "${work}/base" "${work}/moved"; then
      cp "${work}/edited" "${work}/moved"
      merged=0
    elif git merge-file -q "${work}/moved" "${work}/base" "${work}/edited" 2>/dev/null; then
      merged=0
    fi
  fi

  if [[ "${merged}" -eq 0 ]]; then
    cat "${work}/moved" > "${top}/${target}" && git -C "${top}" add -f -- "${target}" && git -C "${top}" rm -q -f -- "${path}" >/dev/null || merged=1
  fi

  rm -rf -- "${work:?}"
  return "${merged}"
}

# 충돌한 파일이 taskspace 가 풀 수 있는 것뿐이면 풀어 스테이징하고 0. 색인은 원격 커밋에 있으면 그 내용, 없으면 지운다 —
# 어차피 합친 뒤 다시 생성한다. 하나라도 다른 파일이면 1
resolve_known_conflicts() {
  local top=$1 remote=$2 path resolved=1

  while IFS= read -r -d '' path; do
    if is_index_path "${path}" && conflict_is_generated_index "${top}" "${path}"; then
      if git -C "${top}" cat-file -e "${remote}:${path}" 2>/dev/null; then
        git -C "${top}" checkout -q "${remote}" -- "${path}" || return 1
      else
        git -C "${top}" rm -q -f -- "${path}" >/dev/null || return 1
      fi
    elif [[ "${path}" == ".gitignore" || "${path}" == */.gitignore ]]; then
      merge_ignore_conflict "${top}" "${path}" || return 1
    else
      resolve_moved_task_file "${top}" "${path}" || return 1
    fi

    resolved=0
  done < <(git -C "${top}" diff --name-only --diff-filter=U -z)

  return "${resolved}"
}

# 이름 바꾸기 추정은 끈다 — 내용이 같은 파일이 여러 태스크에 있으면 한 태스크의 편집을 다른 태스크로 옮긴다.
# 옮긴 태스크의 편집은 resolve_moved_task_file 이 태스크 ID 로 잇는다
git_integrate() {
  local top=$1
  shift
  GIT_EDITOR=true git -C "${top}" -c merge.directoryRenames=false -c merge.renames=false "$@" >/dev/null 2>&1
}

# 이 장비의 커밋을 원격 위로 옮긴다. 커밋마다 충돌을 풀고, 풀고 나서 바뀐 것이 없는 커밋은 버린다. 못 풀면 되돌리고 1
rebase_onto_remote() {
  local top=$1 remote=$2 step

  git_integrate "${top}" rebase -q "${remote}" && return 0

  while git_in_progress "${top}"; do
    resolve_known_conflicts "${top}" "${remote}" || break
    step="--continue"
    ! git -C "${top}" diff --cached --quiet HEAD || step="--skip"
    git_integrate "${top}" rebase "${step}" && return 0
  done

  git_integrate "${top}" rebase --abort || true
  return 1
}

# 원격 커밋을 합친다 (다른 세션의 미커밋 변경이 있을 때). 못 풀면 되돌리고 1
merge_from_remote() {
  local top=$1 remote=$2

  git_integrate "${top}" merge -q --no-edit "${remote}" && return 0

  if git_in_progress "${top}" && resolve_known_conflicts "${top}" "${remote}"; then
    git_integrate "${top}" commit -q --no-edit && return 0
  fi

  git_integrate "${top}" merge --abort || true
  return 1
}

# 작업 폴더의 파일이 원격 판과 같은 내용이면 0
same_as_remote() {
  local top=$1 remote=$2 path=$3

  if [[ -L "${top}/${path}" ]]; then
    cmp -s <(git -C "${top}" cat-file blob "${remote}:${path}" 2>/dev/null) <(printf '%s' "$(readlink "${top}/${path}")")
    return
  fi

  [[ -f "${top}/${path}" ]] && cmp -s <(git -C "${top}" cat-file blob "${remote}:${path}" 2>/dev/null) "${top}/${path}"
}

# 갈라진 뒤로 원격이 그 파일을 바꾸지 않았으면 0 — 이 장비가 추적만 끊은 것이라 합쳐도 작업 폴더의 파일을 건드리지 않는다
is_unchanged_by_remote() {
  local top=$1 remote=$2 path=$3 base before

  base="$(git -C "${top}" merge-base HEAD "${remote}" 2>/dev/null)" || return 1
  before="$(git -C "${top}" rev-parse -q --verify "${base}:${path}" 2>/dev/null)" || return 1
  [[ "${before}" == "$(git -C "${top}" rev-parse -q --verify "${remote}:${path}" 2>/dev/null)" ]]
}

# 원격이 새로 더하는 경로를 막고 있는 작업 폴더의 파일을 한 줄씩 (꼭대기 기준) — 커밋한 적 없는데 내용이 다른 것.
# git 은 무시되는 미추적 파일을 묻지 않고 덮으므로 합치기 전에 직접 본다. taskspace 가 쓴 색인은 다시 만들면 되므로 뺀다
files_in_the_way() {
  local top=$1 remote=$2 path parent

  while IFS= read -r -d '' path; do
    if [[ -e "${top}/${path}" || -L "${top}/${path}" ]]; then
      if is_index_path "${path}" && is_generated_index "${top}/${path}" && is_generated_index <(git -C "${top}" show "${remote}:${path}"); then
        continue
      fi

      same_as_remote "${top}" "${remote}" "${path}" || is_unchanged_by_remote "${top}" "${remote}" "${path}" || printf '%s\n' "${path}"
      continue
    fi

    # 원격에는 폴더인 자리에 이 장비의 파일이 있는 경우
    parent="${path}"
    while [[ "${parent}" == */* ]]; do
      parent="${parent%/*}"
      [[ ! -d "${top}/${parent}" || -L "${top}/${parent}" ]] || break
      [[ -e "${top}/${parent}" || -L "${top}/${parent}" ]] || continue
      git -C "${top}" cat-file -e "HEAD:${parent}" 2>/dev/null || printf '%s\n' "${parent}"
      break
    done
  done < <(git -C "${top}" diff --name-only --no-renames --diff-filter=A -z HEAD "${remote}" 2>/dev/null) | awk '!seen[$0]++'
}

# 이 장비에서 옮기고 커밋하지 않은 태스크를 원격도 고쳤으면 그 자리 (꼭대기 기준) 를 한 줄씩 — 합치면 옛 자리에 파일이 다시 생겨
# 한 태스크가 두 곳이 된다. 원격이 같은 자리로 옮긴 것은 빼고 (내용이 다르면 files_in_the_way 가 막는다)
uncommitted_moves_changed_by_remote() {
  local top=$1 remote=$2 path head_notes place dir seen=" "

  head_notes=$'\n'"$(git -C "${top}" -c core.quotePath=false ls-tree -r --name-only HEAD | grep '/notes\.md$' || true)"$'\n'

  while IFS= read -r -d '' path; do
    split_task_path "${path}" || continue
    [[ "${seen}" != *" ${PATH_PLACE} "* ]] || continue
    seen="${seen}${PATH_PLACE} "
    [[ ! -f "${top}/${PATH_PLACE}/notes.md" ]] || continue

    # shellcheck disable=SC2231
    for dir in "${top}/${PATH_GROUP}tasks/${PATH_ID}" "${top}/${PATH_GROUP}archive/${PATH_ID}" "${top}/${PATH_GROUP}"archive/${MONTH_GLOB}/"${PATH_ID}"; do
      [[ -f "${dir}/notes.md" ]] || continue
      place="${dir#"${top}/"}"
      [[ "${head_notes}" != *$'\n'"${place}/notes.md"$'\n'* ]] || continue
      grep -F "/${PATH_ID}/notes.md" <<< "${head_notes}" | grep -E "^${PATH_GROUP}(tasks|archive)/" >/dev/null || continue
      printf '%s\n' "${place}"
    done
  done < <(git -C "${top}" diff --name-only --no-renames --diff-filter=d -z HEAD "${remote}" 2>/dev/null) | awk '!seen[$0]++'
}

# 이 장비의 커밋과 원격이 같은 태스크를 서로 다른 자리로 옮겨, 합치면 두 곳에 남거나 둘 다 지워지는 것을
# '<ID>\t<이 장비의 자리>\t<원격의 자리>\t<갈라지기 전 자리들 (없으면 -)>' 로 한 줄씩 (꼭대기 기준). 한쪽이 이미 두 곳이면 고르지 않는다
conflicting_moves() {
  local top=$1 remote=$2 base=$3 side

  for side in "base ${base}" "local HEAD" "remote ${remote}"; do
    [[ -n "${side#* }" ]] || continue
    git -C "${top}" -c core.quotePath=false ls-tree -r --name-only "${side#* }" | sed -n "s|/notes\.md\$||p" | sed "s|^|${side%% *}\t|"
  done | LC_ALL=C awk -F '\t' '
    {
      count = split($2, parts, "/")
      parent = count - 1
      if (parent >= 2 && parts[parent - 1] == "archive" && parts[parent] ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]$/) parent--
      if (parent < 1 || (parts[parent] != "tasks" && parts[parent] != "archive")) next
      key = parts[count]
      for (i = 1; i < parent; i++) key = key "/" parts[i]
      if (!(key in known)) { known[key] = parts[count]; keys[++total] = key }
      has[$1, $2] = 1
      number[$1, key]++
      if (!((key, $2) in listed)) { listed[key, $2] = 1; places[key, ++size[key]] = $2 }
    }
    END {
      for (k = 1; k <= total; k++) {
        key = keys[k]
        if (number["local", key] != 1 || number["remote", key] != 1) continue
        merged = 0
        before = mine = theirs = ""
        for (i = 1; i <= size[key]; i++) {
          place = places[key, i]
          was = (("base", place) in has); here = (("local", place) in has); there = (("remote", place) in has)
          merged += (here == was) ? there : here
          if (was) before = before (before == "" ? "" : " ") place
          if (here) mine = place
          if (there) theirs = place
        }
        if (merged != 1) printf "%s\t%s\t%s\t%s\n", known[key], mine, theirs, (before == "" ? "-" : before)
      }
    }
  '
}

# 서로 다른 자리로 옮긴 태스크를 원격 자리로 맞추는 순서를 알린다. 이 장비의 이동을 되돌려 커밋하면 원격의 이동만 남는다
log_conflicting_moves() {
  local top=$1 base=$2 moves=$3 id mine theirs before

  log "⛔ [conflict] 이 장비의 커밋과 원격이 같은 태스크를 서로 다른 자리로 옮겼습니다 — 합치면 두 곳에 남거나 둘 다 지워져 멈췄습니다. 태스크마다 아래 순서로 원격의 자리에 맞추세요 (경로 기준: ${top}):"
  while IFS=$'\t' read -r id mine theirs before; do
    log "  [${id}] 이 장비: ${mine} · 원격: ${theirs}"
    [[ -z "$(task_worktrees "${top}/${mine}")" ]] \
      || log "    0. hold ${id} — worktree 를 먼저 지운다 (브랜치는 남음). 1 에서는 hold 가 옮긴 archive 의 폴더를 옮긴다"
    log "    1. mv ${mine} <워크스페이스 밖의 폴더>"
    [[ "${before}" == "-" ]] || log "    2. git checkout ${base:0:12} -- ${before}"
    log "    3. commit ${id}"
    log "    4. 옮겨 둔 폴더를 ${theirs} 와 견줘 이 장비에만 있던 기록 · 첨부를 더하고 다시 commit ${id} (이어서 일할 태스크면 resume ${id})"
  done <<< "${moves}"
}

# 합치면 이 장비에만 있는 내용을 잃거나 태스크가 두 곳에 생기면 까닭과 할 일을 알리고 1. 아무것도 고치기 전에 부른다
check_before_integrate() {
  local top=$1 remote=$2 moved blocked place base

  moved="$(uncommitted_moves_changed_by_remote "${top}" "${remote}")"
  if [[ -n "${moved}" ]]; then
    log "⛔ [uncommitted] 이 장비에서 옮기고 커밋하지 않은 태스크를 다른 장비가 고쳤습니다 — 아래를 먼저 실행한 뒤 다시:"
    while IFS= read -r place; do
      log "    commit ${place##*/}    (${place})"
    done <<< "${moved}"
    return 1
  fi

  base="$(git -C "${top}" merge-base HEAD "${remote}" 2>/dev/null)" || base=""
  moved="$(conflicting_moves "${top}" "${remote}" "${base}")"
  if [[ -n "${moved}" ]]; then
    log_conflicting_moves "${top}" "${base}" "${moved}"
    return 1
  fi

  blocked="$(files_in_the_way "${top}" "${remote}")"
  [[ -n "${blocked}" ]] || return 0
  log "⛔ [conflict] 원격이 더한 파일과 같은 자리에 내용이 다른, 커밋하지 않은 파일이 이 장비에 있습니다 — 합치면 이 장비의 내용을 잃어 멈췄습니다:"
  sed 's/^/    /' <<< "${blocked}" >&2
  log "    이 파일들을 워크스페이스 밖으로 옮겨 두고 (mv) 다시 실행한 뒤, 옮겨 둔 것과 견줘 이 장비에만 있던 내용을 더하세요 (저장소: ${top})"
  return 1
}

# 이 장비의 커밋들이 도중에 지운 파일이 지금 작업 폴더에 있으면 0 — 추적만 끊었거나, 옮겼다가 되돌린 것. rebase 는 커밋을 하나씩
# 다시 얹으므로 추적을 끊은 파일을 덮고 지우거나, 원격이 옮긴 태스크를 옛 자리에 되살린다
has_deleted_history_files() {
  local top=$1 remote=$2 path

  while IFS= read -r -d '' path; do
    [[ ! -e "${top}/${path}" && ! -L "${top}/${path}" ]] || return 0
  done < <(git -C "${top}" log --format= --name-only --no-renames --diff-filter=D -z "${remote}..HEAD" 2>/dev/null)

  return 1
}

# 원격이 더한 파일과 내용까지 같은 미추적 파일을 한 줄씩 (꼭대기 기준) — 내용이 같아도 git 은 합치기를 거절한다
untracked_same_as_remote() {
  local top=$1 remote=$2 path

  while IFS= read -r -d '' path; do
    [[ -e "${top}/${path}" || -L "${top}/${path}" ]] || continue
    [[ -n "$(git -C "${top}" ls-files --others --exclude-standard -- ":(literal)${path}" 2>/dev/null)" ]] || continue
    ! same_as_remote "${top}" "${remote}" "${path}" || printf '%s\n' "${path}"
  done < <(git -C "${top}" diff --name-only --no-renames --diff-filter=A -z HEAD "${remote}" 2>/dev/null)
}

# 받아 둔 (fetch) 원격 변경을 합친다. 원격이 앞서지 않으면 아무것도 하지 않는다. 다른 세션의 미커밋 변경은 건드리지 않는다 (stash 를 쓰지 않음):
# 추적 파일에 미커밋 변경이 없으면 rebase, 있으면 merge (그 파일을 덮어야 하면 git 이 거절). 합치면 이 장비의 내용을 잃는 경우는
# 까닭을 알리고 시작하지 않는다 (2). 실패하면 되돌리고 1 —
# 합치기 전에 HEAD 로 되돌린 설정 파일 · 색인은 되돌리기 전 내용으로 다시 써 둔다. 합쳤으면 이 ROOT 의 색인을 다시 생성해 따로 커밋한다
integrate_fetched_remote() {
  local top remote reverted same integrated=0

  # rebase 하는 동안에는 @{u} 를 쓸 수 없어 커밋 해시를 먼저 잡아 둔다
  remote="$(git -C "${ROOT}" rev-parse -q --verify '@{u}' 2>/dev/null)" || return 1
  ! git -C "${ROOT}" merge-base --is-ancestor "${remote}" HEAD 2>/dev/null || return 0
  ! git_in_progress "${ROOT}" || return 1
  top="$(git -C "${ROOT}" rev-parse --show-toplevel)"
  check_before_integrate "${top}" "${remote}" || return 2
  reverted="$(revert_settings_same_as_remote "${top}" "${remote}"; revert_generated_indexes "${top}" "${remote}")"

  if [[ -z "$(git -C "${ROOT}" status --porcelain --untracked-files=no)" ]] && ! has_deleted_history_files "${top}" "${remote}"; then
    rebase_onto_remote "${top}" "${remote}" || integrated=1
  else
    merge_from_remote "${top}" "${remote}" || integrated=1
  fi

  if [[ "${integrated}" -ne 0 ]]; then
    same="$(untracked_same_as_remote "${top}" "${remote}")"
    restore_reverted_settings "${top}" "${reverted}"
    [[ -n "${same}" ]] || return 1
    log "⛔ [conflict] 원격이 더한 파일과 내용이 같은 미추적 파일이 있어 git 이 합치지 않았습니다 — 아래 파일을 지운 뒤 (같은 내용이 원격에서 옵니다) 다시 (경로 기준: ${top}):"
    sed 's/^/    /' <<< "${same}" >&2
    return 2
  fi

  commit_index
}

# 원격이 앞서 push 가 거절됐을 때 원격 변경을 가져와 합친다. 못 하면 멈춘다
commit_integrate_remote() {
  git -C "${ROOT}" fetch -q || die 1 "fetch 실패 — 네트워크 · 인증을 확인하세요. 커밋은 로컬에 있습니다"
  integrate_fetched_remote && return 0
  [[ $? -ne 2 ]] || die 1 "원격 변경과 합치지 못했습니다 (위 사유) — 커밋은 로컬에 있습니다"
  die 1 "원격 변경과 자동으로 합치지 못했습니다 (충돌, 다른 세션의 미커밋 파일과 겹침, 또는 진행 중인 merge · rebase) — 커밋은 로컬에 있습니다. 직접 합친 뒤 push 하세요"
}

# 커밋할 색인 경로 — taskspace 가 쓴 루트 INDEX.md 와, 옮기며 지운 옛 tasks/INDEX.md. 사용자가 쓴 파일은 넣지 않는다
index_paths() {
  ! is_generated_index "${ROOT}/INDEX.md" || printf 'INDEX.md\n'
  [[ -e "${ROOT}/tasks/INDEX.md" ]] || printf 'tasks/INDEX.md\n'
}

# 색인을 다시 생성하고, 바뀌었으면 그것만 커밋한다
commit_index() {
  local path candidates=()

  write_index
  while IFS= read -r path; do
    candidates+=("${path}")
  done < <(index_paths)

  stage_paths ${candidates[@]+"${candidates[@]}"}
  [[ ${#STAGED_PATHS[@]} -gt 0 ]] || return 0
  git_retry git -C "${ROOT}" commit -q -m "태스크 색인 다시 생성" -- "${STAGED_PATHS[@]}" || log "⚠️  색인을 커밋하지 못했습니다 — 다음 commit 이 함께 올립니다"
}

# upstream 이 있고 그보다 앞선 커밋이 없으면 참
up_to_date_with_upstream() {
  git -C "${ROOT}" rev-parse -q --verify '@{u}' >/dev/null 2>&1 || return 1
  [[ -z "$(git -C "${ROOT}" rev-list '@{u}..HEAD' 2>/dev/null)" ]]
}

# 태스크 <ID> 의 기록이 있거나 있었던 자리를 모두 한 줄씩 (ROOT 기준) — tasks/<ID> · 옛 archive/<ID> · 달 폴더 (지워진 것은 git 이 아는 것으로 찾는다)
record_places() {
  local id=$1 dir month spec=":(glob)archive/${MONTH_GLOB}/$1/**"

  printf 'tasks/%s\narchive/%s\n' "${id}" "${id}"
  {
    # shellcheck disable=SC2231
    for dir in "${ROOT}"/archive/${MONTH_GLOB}/"${id}"; do
      [[ ! -d "${dir}" ]] || printf '%s\n' "${dir#"${ROOT}/"}"
    done
    git -C "${ROOT}" -c core.quotePath=false ls-files -- "${spec}" 2>/dev/null
    git -C "${ROOT}" -c core.quotePath=false diff --cached --name-only --relative --no-renames --diff-filter=D HEAD -- "${spec}" 2>/dev/null
  } | sed 's/^"//' | cut -d/ -f1-3 | sort -u | while IFS= read -r dir; do
    month="${dir#archive/}"
    ! is_month "${month%%/*}" || printf '%s\n' "${dir}"
  done
}

# done · hold · abandon · resume · upgrade 가 태스크를 옮기면, 옮기기 전 자리에서 추적하던 하위 폴더 파일이 옮긴 쪽에서는 무시돼
# (tasks/*/*/ · archive/*/*/) git add -A 가 지우기만 올린다 — 옮긴 쪽에 같은 파일이 있으면 그것만 -f 로 올려 추적을 잇는다.
# 사용자가 추적을 끊은 (git rm --cached) 파일은 잇지 않는다 — 이으면 숨긴 내용이 원격에 오른다
carry_tracked_files() {
  local from=$1 to=$2 path target

  while IFS= read -r -d '' path; do
    target="${to}/${path#"${from}"/}"
    [[ -f "${ROOT}/${target}" || -L "${ROOT}/${target}" ]] || continue
    is_ignored "${target}" || continue
    git_retry git -C "${ROOT}" add -f -- "${target}" 2>/dev/null || log "⚠️  추적하던 파일을 새 자리에서 잇지 못했습니다: ${target}"
  done < <(
    git -C "${ROOT}" ls-files --deleted -z -- "${from}" 2>/dev/null
    ! is_move_half_staged "${from}" "${to}" \
      || git -C "${ROOT}" diff --cached --name-only --relative --no-renames --diff-filter=D -z HEAD -- "${from}" 2>/dev/null
  )
}

# 앞선 명령이 옛 자리의 지우기까지 스테이징하고 멈춘 것이면 0. notes.md 가 인덱스에 남아 있으면 파일 하나의 추적을 끊은 것이고,
# 새 자리의 notes.md 가 무시되면 숨긴 태스크라 둘 다 아니다
is_move_half_staged() {
  local from=$1 to=$2

  [[ -z "$(git -C "${ROOT}" ls-files -- "${from}/notes.md" 2>/dev/null)" ]] || return 1
  ! is_ignored "${to}/notes.md"
}

# 태스크 자리들 사이에서 추적을 잇는다. 인자: 자리들 (ROOT 기준)
carry_between_places() {
  local from to

  for from in "$@"; do
    for to in "$@"; do
      [[ "${from}" == "${to}" || ! -d "${ROOT}/${to}" ]] || carry_tracked_files "${from}" "${to}"
    done
  done
}

# 경로들을 스테이징하고, 스테이징된 변경이 있는 것만 STAGED_PATHS 에 담는다. 무시되는 경로 · git 이 모르는 경로는 건너뛴다
STAGED_PATHS=()
stage_paths() {
  local candidate

  STAGED_PATHS=()

  for candidate in "$@"; do
    git -C "${ROOT}" check-ignore -q -- "${candidate}" 2>/dev/null && continue
    git_retry git -C "${ROOT}" add -A -- "${candidate}" 2>/dev/null || true
    git -C "${ROOT}" diff --cached --quiet -- "${candidate}" 2>/dev/null || STAGED_PATHS+=("${candidate}")
  done
}

# taskspace 가 .gitignore 에 넣는 꼴의 줄이면 0 — 기본 줄 · 문서 자리 · 달 폴더 · 숨긴 태스크
is_known_ignore_line() {
  local line=$1

  ! grep -qxF -- "${line}" <<< "${GITIGNORE_LINES}
${MONTH_IGNORE_LINES}" || return 0
  [[ "${line}" =~ ^(archive/\*|tasks)/[A-Za-z0-9][A-Za-z0-9._-]*/$ ]]
}

# 미커밋 .gitignore 를 함께 올려도 되면 0 — HEAD 와의 차이가 taskspace 가 넣는 꼴의 줄을 더한 것뿐일 때.
# 다른 변경이 섞였으면 알리고 1. 아직 추적하지 않는 .gitignore 는 첫 커밋 전이라 1
gitignore_committable() {
  local added line known=0 other=0

  [[ -f "${ROOT}/.gitignore" ]] || return 1
  git -C "${ROOT}" cat-file -e "HEAD:./.gitignore" 2>/dev/null || return 1
  added="$(added_lines <(git -C "${ROOT}" show "HEAD:./.gitignore") "${ROOT}/.gitignore")" || other=1

  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    if is_known_ignore_line "${line}"; then known=1; else other=1; fi
  done <<< "${added}"

  [[ "${known}" -eq 1 ]] || return 1
  [[ "${other}" -eq 1 ]] || return 0
  log "⚠️  .gitignore 에 taskspace 가 넣지 않은 미커밋 변경이 섞여 있어 올리지 않았습니다 — 확인한 뒤 경로를 지정해 커밋하세요 (git commit -- .gitignore)"
  return 1
}

# 이번 커밋에 올라갈 (스테이징된 변경이 있는) 이 태스크의 progress.md 절대 경로 — 없으면 출력 없음. 인자: 태스크 자리들
staged_progress() {
  local place candidate

  for place in "$@"; do
    candidate="${place}/progress.md"
    [[ -f "${ROOT}/${candidate}" ]] || continue
    git -C "${ROOT}" diff --cached --quiet -- "${candidate}" 2>/dev/null && continue
    printf '%s\n' "${ROOT}/${candidate}"
    return 0
  done

  return 0
}

# 이 태스크의 태스크 문서 자리 (_docs/) 에서 무시되고 있는 md 의 수 — .gitignore 에 문서 자리 규칙이 없는 워크스페이스.
# 태스크 폴더째 무시되면 (사용자가 숨긴 태스크) 셀 것이 아니므로 0. 인자: 태스크 자리들
ignored_task_docs() {
  local dir file count=0

  for dir in "$@"; do
    [[ -d "${ROOT}/${dir}/${DOCS_DIR}" ]] || continue
    git -C "${ROOT}" check-ignore -q -- "${dir}/" 2>/dev/null && continue

    for file in "${ROOT}/${dir}/${DOCS_DIR}"/*.md; do
      [[ -f "${file}" ]] || continue
      git -C "${ROOT}" check-ignore -q -- "${dir}/${DOCS_DIR}/$(basename "${file}")" 2>/dev/null && count=$((count + 1))
    done
  done

  printf '%s\n' "${count}"
}

# 이번 커밋에 오를 태스크 문서 자리 (_docs/) 의 md 가운데 비밀 값 꼴 (handoff 의 내장 검사와 같은 꼴) 이 든 것을 스테이징에서 빼고 그 경로
# (ROOT 기준) 를 stdout 으로. 문서 자리는 브리프 · 계획이 놓이고 원격에 올라가는 곳이라 본다 — 값은 출력하지 않는다.
# progress.md · notes.md 는 보지 않는다 — 잘못 걸리면 태스크 기록 전체가 커밋되지 않는다. 인자: 태스크 자리들.
# 태스크를 옮긴 뒤면 그 문서의 옛 자리 지우기도 함께 뺀다 — 이미 추적하던 문서가 원격에서 사라지지 않게
unstage_secret_docs() {
  local path place old specs=()

  for place in "$@"; do
    specs+=("${place}/${DOCS_DIR}/*.md")
  done

  while IFS= read -r -d '' path; do
    [[ -f "${ROOT}/${path}" ]] || continue
    [[ -n "$(builtin_secret_lines "${ROOT}/${path}")" ]] || continue
    git_retry git -C "${ROOT}" reset -q -- "${path}" 2>/dev/null || true
    printf '%s\n' "${path}"

    for place in "$@"; do
      old="${place}/${DOCS_DIR}/${path##*/}"
      [[ "${old}" != "${path}" && ! -e "${ROOT}/${old}" ]] || continue
      git -C "${ROOT}" cat-file -e "HEAD:./${old}" 2>/dev/null || continue
      git_retry git -C "${ROOT}" reset -q -- "${old}" 2>/dev/null || true
      printf '%s\n' "${old}"
    done
  done < <(git -C "${ROOT}" diff --cached --name-only --relative --no-renames --diff-filter=d -z -- "${specs[@]}" 2>/dev/null)
}

# 워크스페이스 repo 에 이 태스크의 기록만 커밋 · push 한다 (8절 「워크스페이스 repo 커밋」).
# 대상: 태스크의 자리 (tasks/<ID> · archive/<ID> · archive/<달>/<ID>) · 색인 · .decide/log (결정 질문 기록) · .handoff/<ID> ·
# taskspace 가 줄을 더한 .gitignore 중 무시되지 않고 바뀐 것만 —
# 없는 경로 · git 이 모르는 경로를 commit 에 넘기면 전체가 실패하므로 걸러서 넘긴다. 다른 태스크의 notes.md 는 섞지 않는다.
# .handoff/<ID> 는 manifest.md 가 있거나 (pack 이 끝남) 이미 추적 중일 때만 (unpack 이 지운 것) — 검사에서 멈춘 pack 의
# 기록 (세션들이 써 둔 pause/) 이 정기 커밋에 딸려 올라가지 않게
cmd_commit() {
  [[ $# -ge 1 ]] || usage
  local id=$1 message=""
  shift
  validate_id "${id}"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m|--message) [[ $# -ge 2 ]] || usage; message=$2; shift 2 ;;
      *) die 1 "commit: 알 수 없는 인자 '$1'" ;;
    esac
  done

  require_root
  [[ -n "${message}" ]] || message="${id} 기록"

  local place progress ignored_docs over="" places=() candidates=()

  while IFS= read -r place; do
    places+=("${place}")
  done < <(record_places "${id}")

  candidates=("${places[@]}" ".decide/log")
  while IFS= read -r place; do
    candidates+=("${place}")
  done < <(index_paths)

  if [[ -f "${ROOT}/.handoff/${id}/manifest.md" || -n "$(git -C "${ROOT}" ls-files -- ".handoff/${id}" 2>/dev/null)" ]]; then
    candidates+=(".handoff/${id}")
  fi

  ! gitignore_committable || candidates+=(".gitignore")
  carry_between_places "${places[@]}"
  stage_records "${places[@]}" -- "${candidates[@]}"

  if [[ ${#STAGED_PATHS[@]} -eq 0 ]]; then
    log "ℹ️  바뀐 것이 없습니다 (tasks/${id} · archive 의 ${id} · INDEX.md · .decide/log)"
  else
    progress="$(staged_progress "${places[@]}")"
    commit_staged "${message}" || die 1 "커밋 실패 (${STAGED_PATHS[*]})"
    [[ -z "${progress}" || "${COMMIT_DOCS_NOTICE}" -eq 0 ]] || over="$(progress_over_limit "${progress}")"
    [[ -z "${over}" ]] || log "ℹ️  progress.md ${over}. 끝난 흐름 줄과 경과를 지운다 (taskspace 스킬 「태스크 문서」)"
  fi

  ignored_docs="$(ignored_task_docs "${places[@]}")"
  if [[ "${ignored_docs}" -gt 0 ]]; then
    log "⚠️  ${DOCS_DIR}/ 의 md ${ignored_docs}개가 워크스페이스 .gitignore 에 막혀 커밋되지 않았습니다 — 고쳐 쓴 .gitignore 라 자동으로 채우지 않았습니다. 태스크 문서 자리 규칙 여섯 줄 (taskspace 스킬 9절) 을 넣고 .gitignore 를 커밋하세요"
  fi

  [[ -n "$(git -C "${ROOT}" remote)" ]] || { [[ ${#STAGED_PATHS[@]} -eq 0 ]] || log "ℹ️  원격이 없어 push 하지 않습니다"; return 0; }

  # 바뀐 것이 없어도 앞서 못 올린 커밋이 있으면 push 한다 (upstream 이 없으면 push 가 원인을 알린다)
  [[ ${#STAGED_PATHS[@]} -gt 0 ]] || ! up_to_date_with_upstream || return 0
  push_records
}

# 태스크 기록을 스테이징한다. 비밀 값 꼴이 든 문서는 스테이징에서 빼고, 이미 추적 중인 파일이면 경로 지정 커밋 (작업 폴더 내용을 씀) 에서도 뺀다.
# 인자: 태스크 자리들 -- 커밋할 경로 후보들. 결과는 STAGED_PATHS · STAGED_EXCLUDES
STAGED_EXCLUDES=()
stage_records() {
  local secret_docs secret candidate places=() staged=()

  while [[ "$1" != "--" ]]; do
    places+=("$1")
    shift
  done
  shift

  STAGED_EXCLUDES=()
  stage_paths "$@"
  [[ ${#places[@]} -gt 0 && ${#STAGED_PATHS[@]} -gt 0 ]] || return 0
  secret_docs="$(unstage_secret_docs "${places[@]}")"
  [[ -n "${secret_docs}" ]] || return 0

  while IFS= read -r secret; do
    STAGED_EXCLUDES+=(":(exclude)${secret}")
  done <<< "${secret_docs}"

  for candidate in "${STAGED_PATHS[@]}"; do
    git -C "${ROOT}" diff --cached --quiet -- "${candidate}" 2>/dev/null || staged+=("${candidate}")
  done
  STAGED_PATHS=(${staged[@]+"${staged[@]}"})

  log "⚠️  비밀 값 꼴이 든 문서는 커밋하지 않았습니다 (값은 출력하지 않음): $(paste -sd ' ' - <<< "${secret_docs}") — 값을 attachments/ · .prompts/ 로 옮기거나 꺼내는 법 (참조 경로 · 명령) 으로 바꾼 뒤 다시 commit"
}

# stage_records 가 고른 경로만 커밋한다
commit_staged() {
  local message=$1

  git_retry git -C "${ROOT}" commit -q -m "${message}" -- "${STAGED_PATHS[@]}" ${STAGED_EXCLUDES[@]+"${STAGED_EXCLUDES[@]}"} || return 1

  if [[ ${#STAGED_PATHS[@]} -gt 8 ]]; then
    log "✅ 커밋: ${message} (경로 ${#STAGED_PATHS[@]}개)"
  else
    log "✅ 커밋: ${message} (${STAGED_PATHS[*]})"
  fi
}

# 워크스페이스 repo 를 push 한다. 원격이 앞서 거절되면 합친 뒤 한 번 더
push_records() {
  local push_error

  push_error="$(git -C "${ROOT}" push -q 2>&1)" && { log "⬆️  push 완료"; return 0; }

  if ! grep -qE "rejected|non-fast-forward|fetch first" <<<"${push_error}"; then
    log "${push_error}"
    die 1 "push 실패 (위 오류) — 커밋은 로컬에 있습니다"
  fi

  commit_integrate_remote
  push_error="$(git -C "${ROOT}" push -q 2>&1)" || { log "${push_error}"; die 1 "push 실패 — 커밋은 로컬에 있습니다"; }
  log "⬆️  push 완료 (원격 변경을 합친 뒤)"
}

# ---------------------------------------------------------------- handoff (다른 장비로 옮겨 이어가기)
#
# pack 은 태스크를 기록 (워크스페이스 repo 의 .handoff/<ID>/) 과 코드 (코드 repo 원격의 refs/handoff/<ID>/<디렉토리> —
# 커밋 안 한 변경을 HEAD 위에 얹은 임시 커밋) 로 싣고, unpack 은 어느 장비에서든 그것을 풀어 같은 HEAD · 같은 커밋 안 한 변경 ·
# 같은 기록으로 세운다. 절차와 manifest 형식은 references/handoff.md. 대화 기록 · .local/ 내용 · 큰 파일은 싣지 않는다.

HANDOFF_FORMAT=1
HANDOFF_LARGE_BYTES=1048576   # 이보다 큰 추가 · 변경 파일은 임시 커밋에서 뺀다 (--include-large 로 포함)
HANDOFF_RECORD_BYTES=262144   # 실어 가는 기록 md 한 파일의 상한
HANDOFF_SEP=$'\037'           # 줄 안 필드 구분 (경로 · 내용에 나오지 않는 제어 문자)
HANDOFF_STAGE=""              # pack 이 기록을 모으는 저장소 밖 임시 폴더 (끝나면 EXIT 트랩이 지운다)
# 내장 비밀 값 꼴 (gitleaks 가 없을 때) — AWS 키 · GitHub 토큰 · Slack 토큰 · Anthropic/OpenAI 키 · 개인키 머리 · JWT · scheme://user:pass@
HANDOFF_SECRET_RE='(AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,}|xox[abposr]-[A-Za-z0-9-]{10,}|(^|[^A-Za-z0-9_-])sk-[A-Za-z0-9_-]{32,}|-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY-----|eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}|[A-Za-z][A-Za-z0-9+.-]*://[^/[:space:]:@]+:[^/[:space:]@]+@'
# password · secret · token · api key 뒤에 = 또는 : 와 8자 이상 값 (대소문자 무시)
HANDOFF_SECRET_KV_RE="(password|passwd|secret|token|api[_-]?key)[\"']?[[:space:]]*[:=][[:space:]]*[\"']?[^[:space:]\"']{8,}"

# 이 플러그인의 버전 (plugin.json 의 "version"). 못 읽으면 빈 출력
plugin_version() {
  sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "${SCRIPT_DIR}/../../../.claude-plugin/plugin.json" 2>/dev/null | head -n 1
}

# 버전 <왼쪽> 이 <오른쪽> 보다 높으면 0 (점으로 나눈 숫자를 앞에서부터 비교, 숫자가 아닌 자리는 0)
version_greater() {
  local left_rest=$1 right_rest=$2 left_part right_part

  while [[ -n "${left_rest}${right_rest}" ]]; do
    left_part="${left_rest%%.*}"
    right_part="${right_rest%%.*}"
    if [[ "${left_rest}" == *.* ]]; then left_rest="${left_rest#*.}"; else left_rest=""; fi
    if [[ "${right_rest}" == *.* ]]; then right_rest="${right_rest#*.}"; else right_rest=""; fi
    [[ "${left_part}" =~ ^[0-9]+$ ]] || left_part=0
    [[ "${right_part}" =~ ^[0-9]+$ ]] || right_part=0
    [[ $((10#${left_part})) -gt $((10#${right_part})) ]] && return 0
    [[ $((10#${left_part})) -lt $((10#${right_part})) ]] && return 1
  done

  return 1
}

# 파일 안의 <from> 을 모두 <to> 로 글자 그대로 바꾼다 (텍스트 파일만). 앞에서부터 잘라 붙여 바꾼 결과를 다시 훑지 않는다 —
# ${var//a/b} 는 bash 3.2 에서 따옴표가 결과에 남고 5.2 에서는 & 가 찾은 글로 바뀐다
replace_in_file() {
  local file=$1 from=$2 to=$3 content out=""

  [[ -f "${file}" && ! -L "${file}" ]] || return 0
  grep -qIF -- "${from}" "${file}" 2>/dev/null || return 0

  content="$(cat -- "${file}"; printf x)"
  content="${content%x}"
  while [[ "${content}" == *"${from}"* ]]; do
    out="${out}${content%%"${from}"*}${to}"
    content="${content#*"${from}"}"
  done
  printf '%s' "${out}${content}" > "${file}"
}

# 파일 크기 (바이트)
file_bytes() {
  wc -c < "$1" | tr -d ' '
}

# 사람이 읽는 크기 (KB 단위, 1KB 미만은 바이트)
human_bytes() {
  if [[ "$1" -lt 1024 ]]; then
    printf '%sB\n' "$1"
    return 0
  fi

  printf '%sKB\n' "$(( $1 / 1024 ))"
}

# gitleaks 로 본 결과를 '<파일>:<줄>' 로 한 줄씩. gitleaks 가 없거나 실패하면 1 (호출 쪽이 내장 꼴로 본다).
# 값은 받지 않는다 (--redact, 보고는 파일 · 줄만 담는 틀)
handoff_gitleaks() {
  local rc=0

  command -v gitleaks >/dev/null 2>&1 || return 1
  printf '{{ range . }}{{ .File }}:{{ .StartLine }}\n{{ end }}' > "${HANDOFF_STAGE}/gitleaks.tpl"
  rm -f -- "${HANDOFF_STAGE}/gitleaks.out"
  gitleaks "$@" --no-banner --redact --exit-code 3 --log-level error --report-format template \
    --report-template "${HANDOFF_STAGE}/gitleaks.tpl" --report-path "${HANDOFF_STAGE}/gitleaks.out" >/dev/null 2>&1 || rc=$?
  [[ "${rc}" -eq 0 || "${rc}" -eq 3 ]] || return 1
  cat -- "${HANDOFF_STAGE}/gitleaks.out" 2>/dev/null || true
}

# 파일 하나에서 내장 비밀 값 꼴이 든 줄 번호를 한 줄씩 (값은 내지 않는다)
builtin_secret_lines() {
  {
    grep -nIE -e "${HANDOFF_SECRET_RE}" -- "$1" 2>/dev/null || true
    grep -niIE -e "${HANDOFF_SECRET_KV_RE}" -- "$1" 2>/dev/null || true
  } | cut -d: -f1 | sort -un
}

# 폴더 아래 파일에서 비밀 값 꼴이 든 곳을 '<폴더 기준 경로>:<줄>' 로 한 줄씩
handoff_dir_secrets() {
  local dir=$1 found item file line

  if found="$(handoff_gitleaks dir "${dir}")"; then
    while IFS= read -r item; do
      [[ "${item}" == "${dir}/"* ]] && printf '%s\n' "${item#"${dir}/"}"
    done <<< "${found}"
    return 0
  fi

  while IFS= read -r file; do
    for line in $(builtin_secret_lines "${file}"); do
      printf '%s:%s\n' "${file#"${dir}/"}" "${line}"
    done
  done < <(find "${dir}" -type f)
}

# 임시 커밋이 base 에 더한 줄을 '<경로>␟<새 파일의 줄>␟<내용>' 으로 한 줄씩
handoff_added_lines() {
  local wt=$1 base=$2 snap=$3

  git -C "${wt}" -c core.quotePath=false diff --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ -U0 "${base}" "${snap}" \
    | awk -v sep="${HANDOFF_SEP}" '
        /^diff --git / { header = 1; next }
        header && /^\+\+\+ / { path = substr($0, 7); next }
        header && /^@@ / { header = 0 }
        /^@@ / { split($3, range, ","); line = substr(range[1], 2) + 0; next }
        !header && /^\+/ { print path sep line sep substr($0, 2); line++ }
      '
}

# 임시 커밋이 HEAD 에 더한 줄에서 비밀 값 꼴이 나온 곳을 '<경로>:<줄>' 로 한 줄씩
handoff_commit_secrets() {
  local wt=$1 base=$2 snap=$3 found added prefix

  if found="$(handoff_gitleaks git --log-opts="${base}..${snap}" "${wt}")"; then
    { grep . <<< "${found}" || true; } | sort -u
    return 0
  fi

  added="$(handoff_added_lines "${wt}" "${base}" "${snap}")"
  [[ -n "${added}" ]] || return 0
  prefix="^[^${HANDOFF_SEP}]*${HANDOFF_SEP}[0-9]+${HANDOFF_SEP}.*"
  {
    grep -E -e "${prefix}(${HANDOFF_SECRET_RE})" <<< "${added}" || true
    grep -iE -e "${prefix}(${HANDOFF_SECRET_KV_RE})" <<< "${added}" || true
  } | awk -F "${HANDOFF_SEP}" '{ print $1 ":" $2 }' | sort -u
}

# 진행 중인 git 작업 (merge · rebase · cherry-pick · revert) 이 있으면 0
git_in_progress() {
  local marker

  for marker in MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD; do
    [[ -e "$(git -C "$1" rev-parse --path-format=absolute --git-path "${marker}")" ]] && return 0
  done

  return 1
}

# HEAD 가 어느 원격 추적 브랜치에라도 들어 있으면 0
head_on_remote() {
  git -C "$1" branch -r --contains HEAD 2>/dev/null | grep -q .
}

# 폴더의 실제 경로 (심링크를 푼 것)
physical_dir() {
  (cd "$1" 2>/dev/null && pwd -P)
}

# 이 태스크 아래의 모든 worktree 실제 경로를 한 줄씩 — .bares 의 repo 가 아는 worktree (태스크 폴더 아래 어디든, 격리용 포함) 와
# 태스크 폴더 바로 아래의 .git 파일이 있는 폴더 (.bares 밖 repo 의 worktree)
handoff_task_worktrees() {
  local task_dir=$1 physical bare line sub

  physical="$(physical_dir "${task_dir}")"
  {
    for bare in "${ROOT}"/.bares/*.git; do
      [[ -d "${bare}" ]] || continue
      while IFS= read -r line; do
        [[ "${line}" == "worktree "* ]] || continue
        line="$(physical_dir "${line#worktree }")" || continue
        [[ "${line}/" == "${physical}/"* ]] && printf '%s\n' "${line}"
      done < <(git -C "${bare}" worktree list --porcelain 2>/dev/null)
    done
    for sub in "${task_dir}"/*/; do
      [[ -f "${sub}.git" ]] && physical_dir "${sub}"
    done
  } | sort -u
}

# worktree 가 new 로 다시 세울 수 있는 자동 대상이면 0 — .bares 에 등록된 repo 의 worktree 이고 태스크 폴더 바로 아래에 repo 이름으로 있음
handoff_is_auto() {
  local path=$1 rel=$2 common repo

  common="$(git -C "${path}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  repo="$(basename "${common}" .git)"
  [[ "${rel}" == "${repo}" ]] || return 1
  [[ "$(physical_dir "${common}")" == "$(physical_dir "$(bare_path "${repo}")")" ]]
}

# worktree 의 index 를 <index> 로 복사하고 거기에 작업 폴더 전체를 담는다 (gitignore 를 따름, 추적 안 된 파일 포함).
# 진짜 index · HEAD · 작업 폴더는 건드리지 않는다
handoff_stage_index() {
  local wt=$1 index=$2 real

  real="$(git -C "${wt}" rev-parse --path-format=absolute --git-path index)"
  if [[ -f "${real}" ]]; then
    cp -- "${real}" "${index}"
  else
    rm -f -- "${index}"
    GIT_INDEX_FILE="${index}" git -C "${wt}" read-tree HEAD || return 1
  fi
  GIT_INDEX_FILE="${index}" git -C "${wt}" add -A
}

# 작업 폴더가 커밋 <commit> 의 트리와 같으면 0 (무시된 파일은 보지 않는다). 확인용 임시 index 만 쓴다
worktree_matches() {
  local wt=$1 commit=$2 index=$3

  rm -f -- "${index}"
  GIT_INDEX_FILE="${index}" git -C "${wt}" read-tree "${commit}" || return 1
  GIT_INDEX_FILE="${index}" git -C "${wt}" diff --quiet --no-ext-diff 2>/dev/null || return 1
  [[ -z "$(GIT_INDEX_FILE="${index}" git -C "${wt}" ls-files --others --exclude-standard)" ]]
}

# 커밋 안 한 변경을 HEAD 위의 임시 커밋 하나로 만들어 해시를 낸다 (HEAD 와 트리가 같으면 빈 출력). HEAD · index · 작업 폴더는
# 건드리지 않는다. 뺀 경로 (큰 파일 · --exclude · submodule) 는 HEAD 상태로 되돌리고 '<종류>␟<경로>␟<설명>' 으로 <excluded> 파일에 적는다.
# 인자: worktree 임시index excluded파일 큰파일포함(0|1) 뺄경로들(줄마다 하나, 이 worktree 기준)
handoff_snapshot() {
  local wt=$1 index=$2 excluded=$3 include_large=$4 exclude_paths=$5
  local meta path src_mode dst_mode src_sha dst_sha status size ex tree resets=()

  : > "${excluded}"
  handoff_stage_index "${wt}" "${index}" || return 1

  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    read -r src_mode dst_mode src_sha dst_sha status <<< "${meta#:}"

    if [[ "${src_mode}" == "160000" || "${dst_mode}" == "160000" ]]; then
      resets+=(":(literal)${path}")
      printf 'submodule%s%s%s포인터 변경\n' "${HANDOFF_SEP}" "${path}" "${HANDOFF_SEP}" >> "${excluded}"
      continue
    fi

    while IFS= read -r ex; do
      [[ -n "${ex}" ]] || continue
      if [[ "${path}" == "${ex}" || "${path}" == "${ex%/}/"* ]]; then
        resets+=(":(literal)${path}")
        printf 'exclude%s%s%s--exclude\n' "${HANDOFF_SEP}" "${path}" "${HANDOFF_SEP}" >> "${excluded}"
        continue 2
      fi
    done <<< "${exclude_paths}"

    [[ "${status}" == "D" || "${include_large}" -eq 1 ]] && continue
    size="$(git -C "${wt}" cat-file -s "${dst_sha}")"
    if [[ "${size}" -gt "${HANDOFF_LARGE_BYTES}" ]]; then
      resets+=(":(literal)${path}")
      printf 'large%s%s%s%s\n' "${HANDOFF_SEP}" "${path}" "${HANDOFF_SEP}" "$(human_bytes "${size}")" >> "${excluded}"
    fi
  done < <(GIT_INDEX_FILE="${index}" git -C "${wt}" diff --cached --raw -z --no-renames HEAD)

  if [[ ${#resets[@]} -gt 0 ]]; then
    GIT_INDEX_FILE="${index}" git -C "${wt}" reset -q HEAD -- "${resets[@]}" || return 1
  fi

  # submodule 안에서 고친 것은 add -A 가 담지 못한다 — 실려 가지 않는다고 적는다
  while IFS=$'\t' read -r meta path; do
    [[ "${meta}" == 160000* && -n "$(git -C "${wt}/${path}" status --porcelain 2>/dev/null)" ]] || continue
    printf 'submodule%s%s%s안의 변경\n' "${HANDOFF_SEP}" "${path}" "${HANDOFF_SEP}" >> "${excluded}"
  done < <(git -C "${wt}" ls-files -s)

  tree="$(GIT_INDEX_FILE="${index}" git -C "${wt}" write-tree)" || return 1
  [[ "${tree}" != "$(git -C "${wt}" rev-parse 'HEAD^{tree}')" ]] || return 0

  # 서명 · 훅 없이, 이름은 고정 — 옮기기 전용 커밋이라 누구 이름인지가 뜻이 없고, 서명 확인 창으로 멈추지 않게
  GIT_AUTHOR_NAME=taskspace-handoff GIT_AUTHOR_EMAIL=handoff@taskspace.invalid \
    GIT_COMMITTER_NAME=taskspace-handoff GIT_COMMITTER_EMAIL=handoff@taskspace.invalid \
    git -C "${wt}" commit-tree --no-gpg-sign -p HEAD -m "taskspace handoff: 커밋 안 한 변경 (옮기기 전용 임시 커밋)" "${tree}"
}

# 안 실은 것이 떠나는 장비의 어디에 남는지 — 작업 폴더의 파일은 임시 커밋을 만든 worktree 면 stash 로, 아니면 작업 폴더에 그대로.
# submodule 은 stash 가 그 안을 건드리지 않아 submodule 에 남는다
handoff_left_place() {
  local kind=$1 snap=$2

  [[ "${kind}" != "submodule" ]] || { printf 'submodule\n'; return 0; }
  [[ -z "${snap}" ]] || { printf 'stash\n'; return 0; }
  printf 'worktree\n'
}

# handoff_left_place 값들 (기록은 prompts) 을 종류별 건수 문장으로. .prompts/ 는 무시되는 폴더라 stash 에 들어가지 않는다
handoff_left_summary() {
  local place stash=0 worktree=0 submodule=0 prompts=0 text=""

  for place in "$@"; do
    case "${place}" in
      stash) stash=$((stash + 1)) ;;
      worktree) worktree=$((worktree + 1)) ;;
      submodule) submodule=$((submodule + 1)) ;;
      prompts) prompts=$((prompts + 1)) ;;
    esac
  done

  [[ "${stash}" -eq 0 ]] || text="${text:+${text} / }작업 폴더의 큰 파일 · 제외 경로 ${stash}건 → stash (위 🧹 줄)"
  [[ "${worktree}" -eq 0 ]] || text="${text:+${text} / }작업 폴더의 큰 파일 · 제외 경로 ${worktree}건 → 작업 폴더에 그대로"
  [[ "${submodule}" -eq 0 ]] || text="${text:+${text} / }submodule 변경 ${submodule}건 → 그 submodule 안에 그대로"
  [[ "${prompts}" -eq 0 ]] || text="${text:+${text} / }.prompts/ 의 md 아닌 파일 · 큰 md · 비밀 값 꼴 기록 ${prompts}건 → .prompts/ 에 그대로 (stash 에 없음)"
  printf '%s\n' "${text}"
}

# <src> 아래 기록 (*.md, HANDOFF_RECORD_BYTES 이하) 을 <dst> 로 복사한다. 싣지 않은 것은 '<이름>␟<크기>' 로 <skipped> 파일에 적는다.
# 앞선 unpack 이 풀어 놓은 handoff-*/ 폴더는 건너뛴다
handoff_collect_records() {
  local src=$1 dst=$2 label=$3 skipped=$4 file rel size

  [[ -d "${src}" ]] || return 0

  while IFS= read -r file; do
    rel="${file#"${src}/"}"
    size="$(file_bytes "${file}")"

    if [[ "${file}" != *.md || "${size}" -gt "${HANDOFF_RECORD_BYTES}" ]]; then
      printf '%s/%s%s%s\n' "${label}" "${rel}" "${HANDOFF_SEP}" "$(human_bytes "${size}")" >> "${skipped}"
      continue
    fi

    mkdir -p "$(dirname "${dst}/${rel}")"
    cp -p -- "${file}" "${dst}/${rel}"
  done < <(find "${src}" -type d -name 'handoff-*' -prune -o -type f -print)
}

# .local/<repo>/ 를 걸어 내려가며, worktree 에서 심링크 대신 실파일 · 실폴더로 둔 gitignore 경로 (태스크 전용 값) 를 한 줄씩.
# link_tree 와 같은 길로 걷는다 — 양쪽이 실폴더면 안으로 내려간다
task_local_files() {
  local local_dir=$1 wt=$2 rel=$3 dir entry base path

  dir="${local_dir}${rel:+/${rel}}"
  for entry in "${dir}"/* "${dir}"/.[!.]* "${dir}"/..?*; do
    [[ -e "${entry}" || -L "${entry}" ]] || continue
    base="$(basename "${entry}")"
    [[ "${base}" == ".DS_Store" ]] && continue
    path="${rel:+${rel}/}${base}"
    [[ -L "${wt}/${path}" || ! -e "${wt}/${path}" ]] && continue

    if [[ ! -L "${entry}" && -d "${entry}" && -d "${wt}/${path}" ]]; then
      task_local_files "${local_dir}" "${wt}" "${path}"
      continue
    fi

    git -C "${wt}" check-ignore -q -- "${path}" 2>/dev/null && printf '%s\n' "${path}"
  done
}

cmd_handoff() {
  [[ $# -ge 1 ]] || usage

  local sub=$1
  shift

  case "${sub}" in
    pack)   handoff_pack "$@" ;;
    unpack) handoff_unpack "$@" ;;
    -h|--help|help) usage ;;
    *) die 1 "handoff: 알 수 없는 하위 명령 '${sub}' (pack · unpack)" ;;
  esac
}

# 떠나는 장비. 순서 고정: 로컬 검사 전부 → 원격 쓰기 → 워크스페이스 커밋 → 로컬 정리.
# 검사에서 멈추면 원격 · 워크스페이스 repo · 작업 폴더 어디에도 쓰지 않았다
handoff_pack() {
  local id="" main="" dry_run=0 allow_secrets=0 include_large=0 skips="" excludes=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --main)          [[ $# -ge 2 ]] || die 1 "--main 에 값이 없습니다"; main=$2; shift 2 ;;
      --skip)          [[ $# -ge 2 ]] || die 1 "--skip 에 값이 없습니다"; skips="${skips}${2%/}"$'\n'; shift 2 ;;
      --exclude)       [[ $# -ge 2 && "$2" == *:?* ]] || die 1 "--exclude 는 <디렉토리>:<경로> 꼴입니다"; excludes="${excludes}$2"$'\n'; shift 2 ;;
      --include-large) include_large=1; shift ;;
      --allow-secrets) allow_secrets=1; shift ;;
      --dry-run)       dry_run=1; shift ;;
      -h|--help)       usage ;;
      --*)             die 1 "알 수 없는 옵션: $1" ;;
      *)               [[ -z "${id}" ]] || die 1 "TASK-ID 는 하나만 줍니다: $1"; id=$1; shift ;;
    esac
  done

  [[ -n "${id}" ]] || usage
  validate_id "${id}"
  [[ -n "${main}" ]] || die 1 "--main <메인 세션 이름> 이 필요합니다 (그 세션의 멈춘 지점 기록이 .handoff/${id}/pause/<이름>.md 에 있어야 합니다)"
  [[ "${main}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die 1 "--main 세션 이름 형식 오류: '${main}'"
  require_root

  local task_dir="${ROOT}/tasks/${id}" handoff_dir="${ROOT}/.handoff/${id}" packed_at host blocks=0

  [[ -d "${task_dir}" ]] || die 1 "진행 중인 태스크가 아닙니다: ${task_dir}"

  packed_at="$(date '+%Y-%m-%d %H:%M:%S')"
  host="$(hostname -s 2>/dev/null || hostname)"

  HANDOFF_STAGE="$(mktemp -d)" || die 1 "임시 폴더를 만들지 못했습니다 (mktemp)"
  HANDOFF_STAGE="$(physical_dir "${HANDOFF_STAGE}")"
  trap '[[ -n "${HANDOFF_STAGE}" ]] && rm -rf -- "${HANDOFF_STAGE}"' EXIT
  mkdir -p "${HANDOFF_STAGE}/prompts"

  log "🔎 [1/4] 로컬 검사$([[ "${dry_run}" -eq 1 ]] && printf ' (--dry-run — 아무것도 바꾸지 않음)')"

  # 워크스페이스 repo — 먼저 원격과 합친다 (dry-run 은 가져오기만)
  if ! git -C "${ROOT}" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
    log "⛔ [workspace] 워크스페이스 repo 에 upstream (원격 추적 브랜치) 이 없어 기록을 다른 장비로 보낼 수 없습니다"
    blocks=$((blocks + 1))
  elif [[ "${dry_run}" -eq 1 ]]; then
    git -C "${ROOT}" fetch -q || log "⚠️  [workspace] fetch 실패 — 이 장비가 아는 원격 상태로 봅니다"
  else
    ( commit_integrate_remote ) || die 6 "워크스페이스 repo 를 원격과 합치지 못해 멈췄습니다 — 아무것도 올리지 않았습니다"
  fi

  if [[ -f "${handoff_dir}/manifest.md" ]] || git -C "${ROOT}" cat-file -e "@{u}:./.handoff/${id}/manifest.md" 2>/dev/null; then
    log "⛔ [packed] .handoff/${id}/manifest.md 가 이미 있습니다 — 받지 않은 이전 pack. 이 장비에서 계속하려면 handoff unpack ${id}"
    blocks=$((blocks + 1))
  fi

  local item

  if [[ ! -f "${handoff_dir}/pause/${main}.md" ]]; then
    log "⛔ [pause] 메인 세션의 멈춘 지점 기록이 없습니다: .handoff/${id}/pause/${main}.md — 세션들이 기록을 먼저 씁니다"
    blocks=$((blocks + 1))
  fi

  if [[ -d "${handoff_dir}/pause" ]]; then
    while IFS= read -r item; do
      [[ -n "${item}" ]] || continue
      log "⛔ [secret] .handoff/${id}/pause/${item} — 비밀 값 꼴. 값 대신 위치를 적게 고친 뒤 다시"
      blocks=$((blocks + 1))
    done <<< "$(handoff_dir_secrets "${handoff_dir}/pause")"
  fi

  # worktree 마다 — 자동 대상은 검사하고 임시 커밋을 만든다, 나머지는 깨끗한지만 본다
  local path rel br head url upstream snap secrets kind name detail value auto_count=0 change_count
  local a_rel=() a_path=() a_br=() a_head=() a_url=() a_up=() a_snap=() a_ahead=() a_onremote=() a_changes=()
  local m_lines=() not_carried=() left_places=() local_lines=() task_files=() seen_skips=""

  while IFS= read -r path <&3; do
    rel="${path#"$(physical_dir "${task_dir}")/"}"

    if ! handoff_is_auto "${path}" "${rel}"; then
      url="$(git -C "${path}" remote get-url origin 2>/dev/null || printf -- '-')"
      br="$(git -C "${path}" symbolic-ref --short -q HEAD || printf -- '-')"
      head="$(git -C "${path}" rev-parse HEAD 2>/dev/null || printf -- '-')"
      if grep -qxF -- "${rel}" <<< "${skips}"; then
        seen_skips="${seen_skips}${rel}"$'\n'
        m_lines+=("dir=${rel} url=${url} branch=${br} head=${head} state=skipped")
        log "ℹ️  [${rel}] --skip — 싣지 않음 (커밋 안 한 변경 · 원격에 없는 커밋은 이 장비에만 남는다)"
      elif [[ -n "$(git -C "${path}" status --porcelain 2>/dev/null)" ]] || ! head_on_remote "${path}"; then
        log "⛔ [manual] [${rel}] 자동으로 다시 세우지 못하는 worktree 인데 커밋 안 한 변경이나 원격에 없는 커밋이 있습니다 — 커밋 · push 하거나 --skip ${rel}"
        blocks=$((blocks + 1))
      else
        m_lines+=("dir=${rel} url=${url} branch=${br} head=${head} state=clean")
      fi
      continue
    fi

    if git_in_progress "${path}"; then
      log "⛔ [in-progress] [${rel}] 진행 중인 git 작업 (merge · rebase · cherry-pick · revert) — 끝내거나 취소한 뒤 다시"
      blocks=$((blocks + 1))
      continue
    fi

    if ! br="$(git -C "${path}" symbolic-ref --short -q HEAD)"; then
      log "⛔ [detached] [${rel}] HEAD 가 브랜치에 붙어 있지 않습니다 — 브랜치로 돌아간 뒤 다시"
      blocks=$((blocks + 1))
      continue
    fi

    if [[ "${dry_run}" -eq 0 ]] && ! git -C "${path}" fetch -q origin; then
      log "⚠️  [${rel}] fetch 실패 — 이 장비가 아는 원격 상태로 판단합니다"
    fi

    head="$(git -C "${path}" rev-parse HEAD)"
    url="$(git -C "${path}" remote get-url origin)"
    upstream=no
    git -C "${path}" rev-parse -q --verify '@{u}' >/dev/null 2>&1 && upstream=yes

    if ! snap="$(handoff_snapshot "${path}" "${HANDOFF_STAGE}/index-${auto_count}" "${HANDOFF_STAGE}/excluded-${auto_count}" "${include_large}" \
      "$(awk -v prefix="${rel}:" 'index($0, prefix) == 1 { print substr($0, length(prefix) + 1) }' <<< "${excludes}")")"; then
      log "⛔ [snapshot] [${rel}] 임시 커밋을 만들지 못했습니다 (위 git 오류)"
      blocks=$((blocks + 1))
      continue
    fi

    while IFS="${HANDOFF_SEP}" read -r kind name detail; do
      [[ -n "${kind}" ]] || continue
      not_carried+=("${kind} ${rel}/${name} ${detail}")
      left_places+=("$(handoff_left_place "${kind}" "${snap}")")
    done < "${HANDOFF_STAGE}/excluded-${auto_count}"

    change_count=0
    if [[ -n "${snap}" ]]; then
      change_count="$(git -C "${path}" diff --name-only "${head}" "${snap}" | grep -c . || true)"
      secrets="$(handoff_commit_secrets "${path}" "${head}" "${snap}")"
      if [[ -n "${secrets}" && "${allow_secrets}" -eq 0 ]]; then
        while IFS= read -r item; do
          log "⛔ [secret] [${rel}] ${item} — 커밋 안 한 변경에 비밀 값 꼴. --exclude ${rel}:<경로> 로 빼거나, 사용자가 확인했으면 --allow-secrets"
          blocks=$((blocks + 1))
        done <<< "${secrets}"
      fi
    fi

    for value in "${rel}" "${br}" "${url}"; do
      [[ "${value}" != *[[:space:]]* ]] || die 1 "[${rel}] 디렉토리 · 브랜치 · 원격 URL 에 공백이 있어 manifest 에 적을 수 없습니다: '${value}'"
    done

    a_rel+=("${rel}")
    a_path+=("${path}")
    a_br+=("${br}")
    a_head+=("${head}")
    a_url+=("${url}")
    a_up+=("${upstream}")
    a_snap+=("${snap:--}")
    a_ahead+=("$(git -C "${path}" rev-list --count HEAD --not --remotes=origin)")
    a_onremote+=("$(head_on_remote "${path}" && printf yes || printf no)")
    a_changes+=("${change_count}")
    auto_count=$((auto_count + 1))
  done 3< <(handoff_task_worktrees "${task_dir}")

  # 인자 확인 — 없는 디렉토리를 준 것은 오타다
  while IFS= read -r item; do
    [[ -z "${item}" ]] || grep -qxF -- "${item}" <<< "${seen_skips}" \
      || die 1 "--skip ${item}: 자동으로 다시 세우지 못하는 worktree 가 아닙니다 (자동 대상은 뺄 수 없습니다)"
  done <<< "${skips}"
  while IFS= read -r item; do
    [[ -z "${item}" ]] || printf '%s\n' ${a_rel[@]+"${a_rel[@]}"} | grep -qxF -- "${item%%:*}" \
      || die 1 "--exclude ${item}: '${item%%:*}' 는 자동 대상 worktree 가 아닙니다"
  done <<< "${excludes}"

  # 실을 기록을 저장소 밖 임시 폴더에 모은다
  local i skipped_file="${HANDOFF_STAGE}/records-skipped" record secret_file secret_lines
  : > "${skipped_file}"
  for ((i = 0; i < auto_count; i++)); do
    handoff_collect_records "${a_path[i]}/.prompts" "${HANDOFF_STAGE}/prompts/${a_rel[i]}" "${a_rel[i]}" "${skipped_file}"
  done
  handoff_collect_records "${task_dir}/.prompts" "${HANDOFF_STAGE}/prompts/_task" "_task" "${skipped_file}"
  while IFS="${HANDOFF_SEP}" read -r name detail; do
    [[ -n "${name}" ]] || continue
    not_carried+=("record ${name} ${detail}")
    left_places+=(prompts)
  done < "${skipped_file}"

  # 비밀 값 꼴이 있는 기록 파일은 그 파일만 뺀다
  secrets="$(handoff_dir_secrets "${HANDOFF_STAGE}/prompts")"
  while IFS= read -r secret_file; do
    [[ -n "${secret_file}" ]] || continue
    secret_lines="$(awk -v prefix="${secret_file}:" 'index($0, prefix) == 1 { print substr($0, length(prefix) + 1) }' <<< "${secrets}" | paste -sd, -)"
    rm -f -- "${HANDOFF_STAGE}/prompts/${secret_file}"
    not_carried+=("secret ${secret_file} 줄${secret_lines}")
    left_places+=(prompts)
    log "⚠️  [secret] 기록 ${secret_file} (줄 ${secret_lines}) 에 비밀 값 꼴 — 이 파일은 싣지 않습니다"
  done < <(cut -d: -f1 <<< "${secrets}" | sort -u)

  # .local/<repo>/ 에 있는 이름과 태스크 전용 실파일 (내용은 싣지 않는다)
  local entry
  for ((i = 0; i < auto_count; i++)); do
    for entry in "${ROOT}/.local/${a_rel[i]}"/* "${ROOT}/.local/${a_rel[i]}"/.[!.]* "${ROOT}/.local/${a_rel[i]}"/..?*; do
      [[ -e "${entry}" || -L "${entry}" ]] || continue
      [[ "$(basename "${entry}")" == ".DS_Store" ]] && continue
      local_lines+=("${a_rel[i]}/$(basename "${entry}")")
    done
    [[ -d "${ROOT}/.local/${a_rel[i]}" ]] || continue
    while IFS= read -r item; do
      [[ -n "${item}" ]] && task_files+=("${a_rel[i]}/${item}")
    done < <(task_local_files "${ROOT}/.local/${a_rel[i]}" "${a_path[i]}" "")
  done

  # 할 일 출력 (dry-run 은 여기서 끝)
  for ((i = 0; i < auto_count; i++)); do
    log "📦 [${a_rel[i]}] ${a_br[i]} @ ${a_head[i]:0:12} · 원격에 없는 커밋 ${a_ahead[i]}개 · 임시 커밋에 담을 변경 ${a_changes[i]}개 파일"
    while IFS= read -r item; do
      [[ -n "${item}" ]] && log "     추적 안 된 파일: ${item} ($(human_bytes "$(file_bytes "${a_path[i]}/${item}")"))"
    done < <(git -C "${a_path[i]}" ls-files --others --exclude-standard)
  done
  for item in ${m_lines[@]+"${m_lines[@]}"}; do
    log "📎 자동 복원 안 됨 (manifest 에 적기만): ${item}"
  done
  while IFS= read -r record; do
    [[ -n "${record}" ]] && log "📝 실을 기록: ${record}"
  done < <(cd "${HANDOFF_STAGE}" && find prompts -type f | sort; cd "${handoff_dir}" 2>/dev/null && find pause -type f -name '*.md' | sort)
  for item in ${not_carried[@]+"${not_carried[@]}"}; do
    log "🚫 안 실음: ${item}"
  done

  if [[ "${blocks}" -gt 0 ]]; then
    die 6 "멈춤 ${blocks}건 — 원격 · 워크스페이스 repo · 작업 폴더 어디에도 쓰지 않았습니다"
  fi

  if [[ "${dry_run}" -eq 1 ]]; then
    log "✅ --dry-run: 검사 통과. 위 내용을 싣습니다 (실제로 하려면 --dry-run 을 빼고 다시)"
    return 0
  fi

  # 2. 원격 쓰기 — 임시 커밋, 또는 원격에 없는 HEAD 를 옮기기 전용 ref 에 (태스크 브랜치는 push 하지 않는다)
  log "⬆️  [2/4] 원격 쓰기"
  local a_ref=() target ref push_error remote_hash
  for ((i = 0; i < auto_count; i++)); do
    target="${a_snap[i]}"
    [[ "${target}" != "-" ]] || target="${a_head[i]}"
    if [[ "${a_snap[i]}" == "-" && "${a_onremote[i]}" == "yes" ]]; then
      a_ref+=("-")
      continue
    fi

    ref="refs/handoff/${id}/${a_rel[i]}"
    git check-ref-format "${ref}" || die 1 "ref 이름으로 쓸 수 없습니다: ${ref}"
    if ! push_error="$(git -C "${a_path[i]}" push -q origin "+${target}:${ref}" 2>&1)"; then
      log "${push_error}"
      die 6 "[${a_rel[i]}] ${ref} push 가 거절됐습니다 — 워크스페이스 repo 와 작업 폴더는 그대로입니다. 원인을 푼 뒤 다시 실행하세요"
    fi
    remote_hash="$(git -C "${a_path[i]}" ls-remote origin "${ref}" | awk -v ref="${ref}" '$2 == ref { print $1 }')"
    [[ "${remote_hash}" == "${target}" ]] || die 6 "[${a_rel[i]}] 원격 ${ref} 가 올린 해시와 다릅니다 (${remote_hash:-없음} ≠ ${target})"
    a_ref+=("${ref}")
    log "⬆️  [${a_rel[i]}] ${ref} ← ${target:0:12}$([[ "${a_snap[i]}" != "-" ]] && printf ' (임시 커밋)')"
  done

  # 3. 워크스페이스 커밋 — prompts/ 를 바꿔 치우고 manifest 는 마지막에
  log "📝 [3/4] 워크스페이스 커밋"
  mkdir -p "${handoff_dir}"
  rm -rf -- "${handoff_dir}/prompts"
  mv -- "${HANDOFF_STAGE}/prompts" "${handoff_dir}/prompts"
  {
    printf '# %s 다른 장비로 옮긴 기록\n\n' "${id}"
    printf '<!-- taskspace handoff pack 이 쓴 파일. 받는 장비의 handoff unpack 이 읽고 이 폴더를 지운다. 손으로 고치지 않는다 -->\n\n'
    printf 'format: %s\n' "${HANDOFF_FORMAT}"
    printf 'packed_at: %s\n' "${packed_at}"
    printf 'host: %s\n' "${host}"
    printf 'root: %s\n' "${ROOT}"
    printf 'home: %s\n' "${HOME}"
    printf 'taskspace_version: %s\n' "$(plugin_version)"
    printf 'main_session: %s\n' "${main}"
    [[ -z "${STATUSLINE_LINK_URL:-}" ]] || printf 'link_url: %s\n' "${STATUSLINE_LINK_URL}"
    printf '\n## worktree (자동 복원)\n\n'
    for ((i = 0; i < auto_count; i++)); do
      printf 'worktree: dir=%s repo=%s url=%s branch=%s upstream=%s head=%s snapshot=%s ref=%s\n' \
        "${a_rel[i]}" "${a_rel[i]}" "${a_url[i]}" "${a_br[i]}" "${a_up[i]}" "${a_head[i]}" "${a_snap[i]}" "${a_ref[i]}"
    done
    printf '\n## 자동 복원 안 됨 (원격에서 직접 세운다)\n\n'
    for item in ${m_lines[@]+"${m_lines[@]}"}; do printf 'manual_worktree: %s\n' "${item}"; done
    printf '\n## 안 실음\n\n'
    for item in ${not_carried[@]+"${not_carried[@]}"}; do printf 'not_carried: %s\n' "${item}"; done
    printf '\n## .local/ 에 있던 이름 (내용은 싣지 않음)\n\n'
    for item in ${local_lines[@]+"${local_lines[@]}"}; do printf 'local_file: %s\n' "${item}"; done
    printf '\n## 태스크 전용 실파일 (.local 심링크 대신 worktree 에 둔 gitignore 파일, 내용은 싣지 않음)\n\n'
    for item in ${task_files[@]+"${task_files[@]}"}; do printf 'task_file: %s\n' "${item}"; done
  } > "${handoff_dir}/manifest.md.tmp.$$"
  mv -- "${handoff_dir}/manifest.md.tmp.$$" "${handoff_dir}/manifest.md"

  if ! ( COMMIT_DOCS_NOTICE=0; cmd_commit "${id}" -m "${id} 다른 장비로 옮김" ); then
    die 1 "워크스페이스 커밋 · push 실패 — 코드는 원격 ref 에 올라갔고 작업 폴더는 그대로입니다. 원인을 푼 뒤 'commit ${id}' 로 올리세요 (작업 폴더 비우기는 handoff.md 「pack 이 커밋에서 멈췄을 때」)"
  fi

  # 4. 로컬 정리 — 임시 커밋을 만든 worktree 를 stash 로 비운다 (사본이 이 장비 stash 에 남는다. pop · drop 하지 않는다)
  log "🧹 [4/4] 로컬 정리"
  local rc=0 stash_error
  for ((i = 0; i < auto_count; i++)); do
    [[ "${a_snap[i]}" != "-" ]] || continue
    if stash_error="$(git -C "${a_path[i]}" stash push -q -u -m "handoff ${id} ${packed_at}" 2>&1)"; then
      log "🧹 [${a_rel[i]}] 작업 폴더를 비움 — 사본: git -C ${a_path[i]} stash list 의 'handoff ${id} ${packed_at}'"
    else
      log "${stash_error}"
      log "⚠️  [${a_rel[i]}] stash 실패 — 작업 폴더에 변경이 남아 있습니다 (돌아와 unpack 하면 그 디렉토리에서 멈춥니다)"
      rc=1
    fi
  done

  log "✅ 옮길 준비 끝: worktree ${auto_count}개, 기록 .handoff/${id}/ (커밋 · push 함)"
  [[ ${#not_carried[@]} -eq 0 ]] || log "🚫 안 실은 것 ${#not_carried[@]}건 — manifest 「안 실음」. 이 장비에 남은 곳: $(handoff_left_summary ${left_places[@]+"${left_places[@]}"})"
  [[ ${#local_lines[@]} -eq 0 ]] || log "🔑 .local/ 에 있는 것 (도착 장비에서 직접 채움): ${local_lines[*]}"
  [[ ${#task_files[@]} -eq 0 ]] || log "🔑 태스크 전용 실파일 (도착 장비에서 직접 채움): ${task_files[*]}"
  log "➡️  도착 장비: 플러그인을 갱신 (taskspace $(plugin_version) 이상) 한 뒤 '${id} 옮겨 온 태스크 이어받아줘' — 이 장비의 세션은 닫습니다"
  printf '%s\n' "${handoff_dir}"
  return "${rc}"
}

# manifest 의 'key: value' 값 (첫 줄)
manifest_value() {
  local text=$1 key=$2 line

  line="$(grep -m1 -- "^${key}: " <<< "${text}" || true)"
  printf '%s\n' "${line#"${key}: "}"
}

# 'k=v k=v …' 줄에서 key 의 값
field_value() {
  local line=$1 key=$2 token

  for token in ${line}; do
    [[ "${token}" == "${key}="* ]] && { printf '%s\n' "${token#"${key}="}"; return 0; }
  done
}

# 도착 장비 (떠났던 장비로 돌아온 경우도 같다). 자동 대상 worktree 를 모두 세운 뒤에만 기록을 풀고 .handoff/<ID> 를 지운다.
# 다시 실행하면 이미 끝난 worktree 는 넘어간다
handoff_unpack() {
  local id="" dry_run=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run) dry_run=1; shift ;;
      -h|--help) usage ;;
      --*)       die 1 "알 수 없는 옵션: $1" ;;
      *)         [[ -z "${id}" ]] || die 1 "TASK-ID 는 하나만 줍니다: $1"; id=$1; shift ;;
    esac
  done

  [[ -n "${id}" ]] || usage
  validate_id "${id}"
  require_root

  local task_dir="${ROOT}/tasks/${id}" handoff_dir="${ROOT}/.handoff/${id}" manifest_text format version mine

  # 1. 워크스페이스 repo 를 원격과 합친다 (dry-run 은 가져오기만, manifest 는 원격 것도 본다)
  git -C "${ROOT}" rev-parse -q --verify '@{u}' >/dev/null 2>&1 \
    || die 6 "워크스페이스 repo 에 upstream (원격 추적 브랜치) 이 없어 옮긴 기록을 받을 수 없습니다"
  if [[ "${dry_run}" -eq 1 ]]; then
    git -C "${ROOT}" fetch -q || log "⚠️  [workspace] fetch 실패 — 이 장비가 아는 원격 상태로 봅니다"
  else
    ( commit_integrate_remote ) || die 6 "워크스페이스 repo 를 원격과 합치지 못해 멈췄습니다"
  fi

  if [[ -f "${handoff_dir}/manifest.md" ]]; then
    manifest_text="$(cat -- "${handoff_dir}/manifest.md")"
  elif [[ "${dry_run}" -eq 1 ]] && manifest_text="$(git -C "${ROOT}" show "@{u}:./.handoff/${id}/manifest.md" 2>/dev/null)"; then
    log "ℹ️  manifest 는 원격에만 있습니다 (실제 실행 때 가져옵니다)"
  else
    die 6 "옮긴 기록이 없습니다: .handoff/${id}/manifest.md — 떠난 장비에서 handoff pack ${id} 를 마쳤는지 확인하세요"
  fi

  format="$(manifest_value "${manifest_text}" format)"
  version="$(manifest_value "${manifest_text}" taskspace_version)"
  mine="$(plugin_version)"
  [[ "${format}" =~ ^[0-9]+$ && "${format}" -le "${HANDOFF_FORMAT}" ]] \
    || die 6 "manifest 형식 ${format:-?} 를 이 버전 (${mine}) 이 읽지 못합니다 — 플러그인을 갱신한 뒤 다시"
  if [[ -n "${version}" && -n "${mine}" ]] && version_greater "${version}" "${mine}"; then
    die 6 "떠난 장비의 taskspace (${version}) 가 이 장비 (${mine}) 보다 새것입니다 — 플러그인을 갱신한 뒤 다시"
  fi

  local old_root old_home main link_url packed_at
  old_root="$(manifest_value "${manifest_text}" root)"
  old_home="$(manifest_value "${manifest_text}" home)"
  main="$(manifest_value "${manifest_text}" main_session)"
  link_url="$(manifest_value "${manifest_text}" link_url)"
  packed_at="$(manifest_value "${manifest_text}" packed_at)"
  log "📦 ${id} — $(manifest_value "${manifest_text}" host) 에서 ${packed_at} 에 옮긴 것"

  # 2. 자동 대상 worktree 마다
  local line dir repo url br upstream head snap ref bare wt target tip current state changes
  local stopped=() done_lines=() refs=() check_index
  check_index="$(mktemp "${TMPDIR:-/tmp}/taskspace-handoff-index.XXXXXX")" || die 1 "임시 파일을 만들지 못했습니다 (mktemp)"
  rm -f -- "${check_index}"

  while IFS= read -r line <&3; do
    line="${line#worktree: }"
    dir="$(field_value "${line}" dir)"
    repo="$(field_value "${line}" repo)"
    url="$(field_value "${line}" url)"
    br="$(field_value "${line}" branch)"
    upstream="$(field_value "${line}" upstream)"
    head="$(field_value "${line}" head)"
    snap="$(field_value "${line}" snapshot)"
    ref="$(field_value "${line}" ref)"
    bare="$(bare_path "${repo}")"
    wt="${task_dir}/${dir}"
    target="${snap}"
    [[ "${target}" != "-" ]] || target="${head}"
    [[ "${ref}" == "-" ]] || refs+=("${dir} ${ref}")

    if [[ "${dry_run}" -eq 1 ]]; then
      state="$([[ -d "${bare}" ]] && printf 'bare 있음' || printf 'bare 등록 (%s)' "${url}")"
      if [[ ! -f "${wt}/.git" ]]; then
        state="${state} · worktree 세움 (${br} @ ${head:0:12})"
      elif [[ -n "$(git -C "${wt}" status --porcelain 2>/dev/null)" ]]; then
        state="${state} · worktree 있음 — 커밋 안 한 변경이 있어 (이미 풀린 것이 아니면) 멈춤"
      else
        state="${state} · worktree 있음 (깨끗) — ${head:0:12} 로 맞춤"
      fi
      [[ "${snap}" == "-" ]] || state="${state} · 임시 커밋 ${snap:0:12} 을 커밋 안 한 변경으로 풂"
      log "📋 [${dir}] ${state}"
      continue
    fi

    if [[ ! -d "${bare}" ]]; then
      add_specs "${url}=${repo}" || { stopped+=("${dir} — bare 를 등록하지 못함 (${url})"); continue; }
    fi

    if [[ "${ref}" != "-" ]]; then
      if ! git -C "${bare}" fetch -q origin "${ref}"; then
        stopped+=("${dir} — 원격에 ${ref} 가 없음 (떠난 장비의 pack 이 끝났는지 확인)")
        continue
      fi
      if [[ "$(git -C "${bare}" rev-parse FETCH_HEAD)" != "${target}" ]]; then
        stopped+=("${dir} — 원격 ${ref} 의 해시가 manifest 와 다름 (다른 pack 이 덮어씀?)")
        continue
      fi
    fi
    git -C "${bare}" fetch -q origin || log "⚠️  [${dir}] fetch 실패 — 이 장비가 아는 원격 상태로 진행"
    if ! git -C "${bare}" cat-file -e "${head}^{commit}" 2>/dev/null; then
      stopped+=("${dir} — HEAD 커밋 ${head:0:12} 이 이 장비 저장소에 없음")
      continue
    fi

    state="있음"
    if [[ ! -f "${wt}/.git" ]]; then
      if git -C "${bare}" show-ref --verify --quiet "refs/heads/${br}"; then
        tip="$(git -C "${bare}" rev-parse "refs/heads/${br}")"
        if [[ "${tip}" != "${head}" ]]; then
          if ! git -C "${bare}" merge-base --is-ancestor "${tip}" "${head}"; then
            stopped+=("${dir} — 이 장비의 로컬 브랜치 ${br} 가 떠난 장비의 커밋과 갈라져 있음")
            continue
          fi
          git -C "${bare}" branch -f -- "${br}" "${head}" >/dev/null \
            || { stopped+=("${dir} — 로컬 브랜치 ${br} 를 옮기지 못함"); continue; }
        fi
      else
        git -C "${bare}" branch -- "${br}" "${head}"
      fi

      ( cmd_new "${id}" "${repo}=${br}" ) >/dev/null || true
      [[ -f "${wt}/.git" ]] || { stopped+=("${dir} — worktree 를 세우지 못함 (위 new 로그)"); continue; }
      if [[ "${upstream}" == "yes" ]] && git -C "${bare}" show-ref --verify --quiet "refs/remotes/origin/${br}"; then
        git -C "${wt}" branch -q --set-upstream-to="origin/${br}" || true
      fi
      state="세움"
    else
      current="$(git -C "${wt}" symbolic-ref --short -q HEAD || true)"
      if [[ "${current}" != "${br}" ]]; then
        stopped+=("${dir} — worktree 가 다른 브랜치 (${current:-떠 있는 HEAD}) 에 있음 (manifest: ${br})")
        continue
      fi

      if [[ "$(git -C "${wt}" rev-parse HEAD)" == "${head}" ]] && worktree_matches "${wt}" "${target}" "${check_index}"; then
        done_lines+=("worktree: ${dir} branch=${br} head=${head} state=이미 풀림")
        log "✅ [${dir}] 이미 풀린 상태 — 넘어감"
        continue
      fi

      if [[ -n "$(git -C "${wt}" status --porcelain)" ]]; then
        stopped+=("${dir} — 작업 폴더에 커밋 안 한 변경이 있음 (커밋하거나 치운 뒤 다시)")
        continue
      fi

      if [[ "$(git -C "${wt}" rev-parse HEAD)" != "${head}" ]] && ! git -C "${wt}" merge -q --ff-only "${head}" >/dev/null 2>&1; then
        stopped+=("${dir} — 이 장비의 ${br} 가 떠난 장비의 커밋 ${head:0:12} 과 갈라져 있음 (fast-forward 불가)")
        continue
      fi
    fi

    if [[ "${snap}" != "-" ]]; then
      if ! git -C "${wt}" reset -q --keep "${snap}" || ! git -C "${wt}" reset -q --mixed "${head}"; then
        stopped+=("${dir} — 임시 커밋을 커밋 안 한 변경으로 풀지 못함")
        continue
      fi
    fi

    if [[ "$(git -C "${wt}" rev-parse HEAD)" != "${head}" ]] || ! worktree_matches "${wt}" "${target}" "${check_index}"; then
      stopped+=("${dir} — 풀고 난 뒤 확인 실패 (HEAD 또는 작업 폴더가 manifest 와 다름)")
      continue
    fi

    changes=0
    [[ "${snap}" == "-" ]] || changes="$(git -C "${wt}" diff --name-only "${head}" "${snap}" | grep -c . || true)"
    done_lines+=("worktree: ${dir} branch=${br} head=${head} state=${state} changes=${changes}")
    log "✅ [${dir}] ${state} — ${br} @ ${head:0:12}, 커밋 안 한 변경 ${changes}개 파일"
  done 3< <(grep '^worktree: ' <<< "${manifest_text}" || true)
  rm -f -- "${check_index}"

  if [[ "${dry_run}" -eq 1 ]]; then
    log "✅ --dry-run: 위대로 세웁니다. 기록은 tasks/${id}/.prompts/ 로 풀고 .handoff/${id} 를 지웁니다"
    return 0
  fi

  if [[ ${#stopped[@]} -gt 0 ]]; then
    for line in "${stopped[@]}"; do
      printf 'stopped: %s\n' "${line}"
    done
    die 6 "멈춘 worktree ${#stopped[@]}개 — 위 사유를 푼 뒤 다시 실행하면 끝난 것은 넘어갑니다 (기록은 아직 풀지 않았습니다)"
  fi

  # 3. 기록 풀기 — 복사해 풀어 놓은 파일에서만 떠난 장비의 경로를 이 장비 경로로 바꾼다
  local src dest name copied=() record_dir stamp file
  stamp="$(tr -d ':-' <<< "${packed_at}" | tr ' ' '-')"
  record_dir="${task_dir}/.prompts/handoff-${stamp}"

  for src in "${handoff_dir}"/prompts/*/; do
    [[ -d "${src}" ]] || continue
    name="$(basename "${src}")"
    dest="${task_dir}/.prompts"
    [[ "${name}" == "_task" ]] || dest="${task_dir}/${name}/.prompts"
    mkdir -p "${dest}"
    cp -pR "${src}." "${dest}/"
    while IFS= read -r file; do
      copied+=("${dest}/${file#"${src}"}")
    done < <(find "${src}" -type f)
  done

  mkdir -p "${record_dir}"
  cp -p -- "${handoff_dir}/manifest.md" "${record_dir}/manifest.md"
  copied+=("${record_dir}/manifest.md")
  if [[ -d "${handoff_dir}/pause" ]]; then
    cp -pR "${handoff_dir}/pause" "${record_dir}/"
    while IFS= read -r file; do
      copied+=("${file}")
    done < <(find "${record_dir}/pause" -type f)
  fi

  for file in ${copied[@]+"${copied[@]}"}; do
    [[ -z "${old_root}" || "${old_root}" == "${ROOT}" ]] || replace_in_file "${file}" "${old_root}/" "${ROOT}/"
    [[ -z "${old_home}" || "${old_home}" == "${HOME}" ]] || replace_in_file "${file}" "${old_home}/" "${HOME}/"
  done
  log "📝 기록을 풀었습니다: ${record_dir} (·prompts 사본 ${#copied[@]}개 파일)"

  # 원격 임시 ref 지우기 — 실패해도 계속 (다음 pack 이 같은 이름에 덮어쓴다)
  local refs_left=()
  for line in ${refs[@]+"${refs[@]}"}; do
    dir="${line%% *}"
    ref="${line#* }"
    if git -C "${task_dir}/${dir}" push -q origin --delete "${ref}" >/dev/null 2>&1; then
      log "🧹 [${dir}] 원격 ${ref} 지움"
    else
      refs_left+=("${dir} ${ref}")
      log "⚠️  [${dir}] 원격 ${ref} 를 지우지 못함 — 남겨 둡니다"
    fi
  done

  rm -rf -- "${handoff_dir}"
  rmdir "${ROOT}/.handoff" 2>/dev/null || true
  local rc=0
  ( COMMIT_DOCS_NOTICE=0; cmd_commit "${id}" -m "${id} 옮겨 받음" ) || { log "⚠️  워크스페이스 커밋 · push 실패 — 'commit ${id}' 를 다시 실행하세요"; rc=1; }

  # 4. 출력 — 기계가 읽는 key: value 줄
  printf 'records: %s\n' "${record_dir}"
  printf 'main_session: %s\n' "${main}"
  [[ -z "${link_url}" ]] || printf 'link_url: %s\n' "${link_url}"
  for line in ${done_lines[@]+"${done_lines[@]}"}; do printf '%s\n' "${line}"; done
  while IFS= read -r line; do
    [[ -n "${line}" ]] && printf '%s\n' "${line}"
  done < <(grep -E '^(manual_worktree|not_carried|task_file): ' <<< "${manifest_text}" || true)
  while IFS= read -r line; do
    [[ -n "${line}" && ! -e "${ROOT}/.local/${line}" && ! -L "${ROOT}/.local/${line}" ]] && printf 'local_missing: %s\n' "${line}"
  done < <(grep '^local_file: ' <<< "${manifest_text}" | sed 's/^local_file: //' || true)
  for line in ${refs_left[@]+"${refs_left[@]}"}; do printf 'ref_left: %s\n' "${line}"; done
  while IFS= read -r line; do
    dir="$(field_value "${line#worktree: }" dir)"
    git -C "${task_dir}/${dir}" stash list 2>/dev/null | grep -F -- "handoff ${id} " | sed "s|^|stash: ${dir} |" || true
  done < <(grep '^worktree: ' <<< "${manifest_text}" || true)

  log "➡️  다음: 메인 세션 ${main} 을 ${task_dir} 에서 띄운다 (taskspace 스킬 「다른 장비로 옮겨 이어가기」 도착 장비 2번)"
  return "${rc}"
}

# ---------------------------------------------------------------- main

[[ $# -ge 1 ]] || usage
cmd=$1
shift

case "${cmd}" in
  root)  find_root_or_die; printf '%s\n' "${ROOT}" ;;
  init)  cmd_init "$@" ;;
  add)   cmd_add "$@" ;;
  repos) cmd_repos ;;
  new)   cmd_new "$@" ;;
  link)  cmd_link "$@" ;;
  migrate) cmd_migrate "$@" ;;
  sync)  cmd_sync "$@" ;;
  done)  cmd_done "$@" ;;
  hold)  cmd_hold "$@" ;;
  abandon) cmd_abandon "$@" ;;
  resume) cmd_resume "$@" ;;
  list)  cmd_list ;;
  index) cmd_index ;;
  commit) cmd_commit "$@" ;;
  docs)  cmd_docs "$@" ;;
  statusline-link) cmd_statusline_link "$@" ;;
  handoff) cmd_handoff "$@" ;;
  upgrade) cmd_upgrade_all ;;
  check) cmd_check ;;
  requires) cmd_requires ;;
  -h|--help|help) usage ;;
  *) log "알 수 없는 서브커맨드: ${cmd}"; usage ;;
esac
