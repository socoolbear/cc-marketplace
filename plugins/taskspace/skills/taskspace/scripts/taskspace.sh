#!/bin/bash
# taskspace.sh — bare 저장소 중앙 관리 + tasks/<TASK-ID>/ 격리 작업 환경
#
# 구조:
#   <root>/                 워크스페이스 repo (notes 추적용)
#   ├── .gitignore          .bares/ .local/ shared/ tasks/*/*/ archive/*/attachments/
#   ├── repos.txt           등록한 repo 목록 (<url>[=<name>] 한 줄씩)
#   ├── requires.txt        선택 — 이 워크스페이스에서 일하는 장비에 있어야 하는 플러그인·경로 선언 (check 가 빠진 것을 알린다.
#                           워크스페이스를 묶는 상위 repo 의 꼭대기에 둬도 된다)
#   ├── .bares/<repo>.git/  bare 저장소 (ignore). info/exclude 에 링크 경로를 등록 (전 worktree 적용)
#   ├── .local/<repo>/      repo 별 로컬 파일 원본 (.env·키·참조 소스, ignore) → worktree 에 심링크
#   ├── shared/             repo 밖에 둬도 되는 공용 자료 (ignore)
#   ├── tasks/INDEX.md      태스크 색인 (추적, 생성 파일 — index 가 notes.md 만으로 다시 씀)
#   ├── tasks/CLAUDE.md     작업 지도 (추적, 없으면 init/new 가 템플릿에서 생성. 상위라 worktree 세션에도 실림.
#                           <!-- taskspace:begin/end --> 표식 안쪽만 upgrade 가 관리, 밖은 사용자 영역)
#   ├── tasks/<ID>/         진행 중 — notes.md (추적) · attachments/ 원문 첨부 (ignore) · <repo>/ worktree (ignore) · <repo>/.prompts/ 스크래치 (info/exclude)
#   ├── .decide/log/        결정 질문 기록 (추적 — workstyle 기록 훅이 세션마다 쓰고 commit 이 함께 올린다)
#   └── archive/<ID>/       끝난 태스크 (완료·보류·폐기) — notes.md 등 추적 파일과 attachments/ (ignore), worktree 없음 (done/hold/abandon 이 이동)
#
# macOS 기본 bash 3.2 호환 (연관배열·mapfile 사용 금지, 빈 배열은 ${arr[@]+"${arr[@]}"}).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="${SCRIPT_DIR}/../references/notes-template.md"
TASKS_CLAUDE_TEMPLATE="${SCRIPT_DIR}/../references/tasks-claude-template.md"
GITIGNORE_LINES=".bares/
.local/
shared/
tasks/*/*/
archive/*/attachments/"
# 2.8.0 에서 추가된 줄 — 기존 워크스페이스에는 require_root 가 이 줄만 채운다 (나머지 줄은 init 이 넣는다)
ATTACHMENTS_IGNORE_LINE="archive/*/attachments/"

# 표식(<!-- taskspace:begin/end -->) 도입 전, 정확히 이 내용이었던 tasks/CLAUDE.md 의 해시 목록
# (끝 개행 차이 무시, content_hash 로 계산). upgrade 가 "사용자가 안 고친 구버전 원본"인지 판별하는 데만 쓴다.
#   644d58437e0d17644a1e82f976f4760880df8ad8d7157182a1726f515e0ea728 — 커밋 2980e71 "taskspace 1.3.0" 의 원본 (표식 도입 전)
CLAUDE_LEGACY_HASHES="644d58437e0d17644a1e82f976f4760880df8ad8d7157182a1726f515e0ea728"

ROOT=""

log() { printf '%s\n' "$*" >&2; }
die() { local code=$1; shift; log "❌ $*"; exit "${code}"; }

usage() {
  cat >&2 <<'EOF'
사용법: taskspace.sh <서브커맨드> [인자...]

  root                                       루트 절대경로 출력
  init [<dir>] [<url>[=<name>]...]           최초 세팅 (디렉토리 · git init · .gitignore · tasks/CLAUDE.md · bare 등록)
  add  [<url>[=<name>]...]                   bare 등록. 인자 없으면 repos.txt 의 미등록 항목 전부
  repos                                      등록된 repo 와 기본 브랜치 · 열린 worktree 수
  new  <TASK-ID|next> [--slug <슬러그>] [--title <제목>] [<repo>[=<branch>]...]
                                             태스크 생성 + worktree + notes.md + 심링크. next 는 다음 번호 자동 배정,
                                             슬러그가 있으면 브랜치 feature/<ID>-<슬러그> (번호만인 ID 는 슬러그 필수).
                                             repo 를 빼면 notes.md 만 만든다 (repo 미정 조사 태스크, 나중에 new <ID> <repo>)
  link [<TASK-ID> [<repo>...]]               .local/<repo>/ 를 worktree 에 상대 심링크 (디렉토리 통째 가능). 인자 없으면 전 태스크
  migrate <repo> <checkout> <rel-path>...    기존 체크아웃의 gitignore 된 파일을 .local/<repo>/ 로 복사 (원본은 그대로)
  sync <TASK-ID> [<repo>...] [--rebase]      worktree 에 origin/<기본 브랜치> 반영 (merge 기본)
  done <TASK-ID> [--merged] [--discard-untracked] [--delete-branch] [--force]
                                             worktree 제거. worktree 가 하나도 안 남으면 notes.md 에 완료 기록 후
                                             tasks/<ID> → archive/<ID> 이동. 안전 검사 통과 시에만.
                                             --delete-branch 는 로컬 브랜치와, 기본 브랜치에 병합이 확인된 경우 원격 브랜치까지 삭제
  hold <TASK-ID> [--reason <사유>] [--discard-untracked] [--force]
                                             보류. worktree 제거 + notes.md 에 보류 기록·보존 브랜치 후 archive/ 로 이동.
                                             --merged · --delete-branch 는 지원하지 않음 (재개를 위해 브랜치를 남긴다)
  abandon <TASK-ID> [--reason <사유>] [--discard-untracked] [--delete-branch] [--force]
                                             폐기. hold 와 같되 --delete-branch 로 로컬 브랜치만 삭제 가능 (원격 브랜치는 지우지 않음).
                                             --merged 는 지원하지 않음
  resume <TASK-ID> [<repo>[=<branch>]...]    archive/<ID> → tasks/<ID> 이동 + 재개 기록. repo 인자가 없으면
                                             보존 브랜치로 worktree 재생성 (없으면 이동만)
  list                                       tasks/ 목록 (TITLE 은 notes.md 첫 줄). 끝에 archive 요약 · index 실행
  index                                      tasks/INDEX.md 재생성 (진행 중 · 보류 · 폐기 · 완료 섹션. new · done · list 끝에 자동 실행)
  commit <TASK-ID> [-m <메시지>]             워크스페이스 repo 에 이 태스크의 기록 (tasks/<ID> · archive/<ID> · tasks/INDEX.md ·
                                             .decide/log 중 바뀐 것) 만 커밋하고 원격이 있으면 push (원격이 앞서면 합친 뒤 다시,
                                             다른 세션의 미커밋 변경은 건드리지 않음)
  upgrade                                    플러그인 업데이트를 워크스페이스에 반영 (멱등). 레거시 완료 태스크를
                                             done 경로로 archive/ 이전 + tasks/CLAUDE.md 표식 블록 최신화. 자동 실행 안 됨
  check                                      upgrade 가 필요하거나 requires.txt 의 필수 항목이 이 장비에 없으면 각각 한 줄로 출력
                                             (읽기 전용, 세션 시작 훅용). 워크스페이스 밖이거나 알릴 것이 없으면 아무것도 출력하지 않는다.
                                             항상 종료코드 0
  requires                                   requires.txt 의 선언 전체 (optional 포함) 와 이 장비의 상태를 표로 출력 (읽기 전용, 항상 종료코드 0)

환경변수: TASKSPACE_ROOT (루트 고정) · TASKSPACE_REQUIRES_SKIP (요구 점검에서 뺄 대상을 공백으로 나눠 — requires.txt 에 적힌 글자 그대로, all 이면 전부)

종료코드: 1 인자 오류 · 2 루트 없음 · 3 repo 미지정 · 4 done/hold/abandon 차단 · 5 sync 미완료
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

locate_root() {
  ROOT="$(find_root)" || die 2 "taskspace 루트 (.bares/ 또는 repos.txt 가 있는 디렉토리) 를 찾지 못했습니다. 'taskspace.sh init [<dir>] [<url>...]' 로 최초 세팅하세요."
  mkdir -p "${ROOT}/.bares" "${ROOT}/tasks"
  log "📁 root: ${ROOT}"
}

# 루트를 찾고, 되돌리기 쉬운 반영 (첨부 제외 규칙 한 줄) 은 바로 채운다 — 다른 장비에서 upgrade 를 잊어도 채워지게.
# 경로만 묻는 root 서브커맨드는 locate_root 를 써서 파일을 고치지 않는다. 쓰기에 실패해도 (읽기 전용 등) 명령은 계속한다
require_root() {
  locate_root

  gitignore_needs_update || return 0

  if ensure_line "${ROOT}/.gitignore" "${ATTACHMENTS_IGNORE_LINE}" 2>/dev/null; then
    log "🙈 .gitignore: 첨부 제외 규칙 추가 (${ATTACHMENTS_IGNORE_LINE}) — 워크스페이스 repo 에 미커밋 변경"
  else
    log "⚠️  .gitignore 에 첨부 제외 규칙을 넣지 못했습니다 (쓰기 불가) — 계속 진행"
  fi
}

validate_id() {
  local id=$1

  [[ "${id}" != "next" ]] || die 1 "TASK-ID 'next' 는 예약어입니다 (new next 로 다음 번호 자동 배정)"
  [[ "${id}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
    || die 1 "TASK-ID 형식 오류: '${id}' (허용: ^[A-Za-z0-9][A-Za-z0-9._-]*$)"
  git check-ref-format --branch "feature/${id}" >/dev/null 2>&1 \
    || die 1 "TASK-ID 가 브랜치명으로 부적합합니다: '${id}'"
}

# upgrade 가 tasks/<id> 를 done 경로로 archive 에 옮길 수 있으면 0 — ID 가 유효하고 archive/<id> 가 없을 때.
# validate_id 는 die 하므로 서브셸에서 돌려 판정만 받는다
legacy_movable() {
  local id=$1

  ( validate_id "${id}" ) >/dev/null 2>&1 || return 1
  [[ ! -e "${ROOT}/archive/${id}" ]]
}

validate_slug() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] \
    || die 1 "슬러그 형식 오류: '$1' (영문 소문자·숫자·하이픈 kebab-case)"
}

# tasks/ · archive/ 의 번호형 디렉토리 (<접두사><숫자>) 중 최대 번호 +1 을 3자리로. 접두사는 계승하되 둘 이상 섞이면 거부.
# 이슈 트래커 키 형식 (대문자 접두사 + '-', 예: PAY-123) 은 거부 — 그 번호는 트래커가 정하므로 +1 하면 가짜 키가 된다
next_id() {
  local d base prefix num max=0 seen=0 first_prefix=""

  for d in "${ROOT}"/tasks/*/ "${ROOT}"/archive/*/; do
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
  done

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
  local notes d sub idle finished here

  here="$(pwd)/"

  # grep 한 번으로 후보 (완료 일시 줄이 있는 notes.md) 만 추린 뒤, 후보에 대해서만 worktree 유무와 헤더 필드를 확인한다
  while IFS= read -r notes; do
    d="${notes%notes.md}"
    # 현재 디렉토리가 그 태스크 안이면 upgrade 가 건너뛰므로 사유로 내지 않는다
    case "${here}" in
      "${d}"*) continue ;;
    esac

    # upgrade 가 옮기지 못하는 태스크 (ID 형식 오류 · archive 에 같은 ID) 도 사유로 내지 않는다
    legacy_movable "$(basename "${d}")" || continue

    idle=1
    for sub in "${d}"*/; do
      if [[ -f "${sub}.git" ]]; then
        idle=0
        break
      fi
    done
    [[ "${idle}" -eq 1 ]] || continue

    finished="$(notes_field "${notes}" '완료 일시')"
    if [[ -n "${finished}" ]]; then
      printf 'archive 로 옮길 완료 태스크 있음\n'
      break
    fi
  done < <(grep -l -- '^- 완료 일시:' "${ROOT}"/tasks/*/notes.md 2>/dev/null)

  if gitignore_needs_update && [[ -w "${ROOT}/.gitignore" ]]; then
    printf '.gitignore 에 첨부 제외 규칙 없음\n'
  fi

  if claude_upgradable; then
    printf 'tasks/CLAUDE.md 가 없거나 구버전\n'
  fi

  return 0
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

# notes.md 의 '- 상태:' (없으면 '- 완료 일시:' 존재 시 완료) — archive/<ID> 판정용
archive_status() {
  local notes=$1 status

  status="$(notes_field "${notes}" '상태')"
  if [[ -z "${status}" ]]; then
    [[ -n "$(notes_field "${notes}" '완료 일시')" ]] && status="완료"
  fi
  printf '%s\n' "${status:-완료}"
}

# archive/ 의 한 상태 섹션 (보류·폐기·완료) 출력. 인자: 섹션명 종료일시라벨
write_index_archive_section() {
  local section=$1 date_label=$2 d id notes title created finished reason rows=""

  for d in "${ROOT}"/archive/*/; do
    [[ -d "${d}" ]] || continue
    notes="${d}notes.md"
    [[ "$(archive_status "${notes}")" == "${section}" ]] || continue

    id="$(basename "${d}")"
    title="$(notes_title "${notes}" "${id}")"
    created="$(notes_field "${notes}" '생성 일시')"
    finished="$(notes_field "${notes}" "${date_label}")"
    reason="$(notes_field "${notes}" '사유')"
    rows="${rows}$(printf '| [%s](../archive/%s/notes.md) | %s | %s | %s | %s | %s |' \
      "${id}" "${id}" "${title//|/\\|}" "$(notes_field "${notes}" '관련 repo')" \
      "${created%% *}" "${finished%% *}" "${reason//|/\\|}")
"
  done

  # 빈 섹션은 헤더만 남은 표 대신 '없음' 한 줄
  printf '## %s\n\n' "${section}"
  if [[ -n "${rows}" ]]; then
    printf '| ID | 제목 | repo (브랜치) | 생성 | 종료 | 사유 |\n|---|---|---|---|---|---|\n%s' "${rows}"
  else
    printf '없음\n'
  fi
  printf '\n'
}

# tasks/INDEX.md 를 notes.md 만으로 다시 쓴다 (머신 로컬 상태는 넣지 않는다).
# 섹션: 진행 중(tasks/) · 보류 · 폐기 · 완료(archive/, notes.md 의 '- 상태:' 로 분류)
write_index() {
  local index="${ROOT}/tasks/INDEX.md" tmp d id notes title created rows=""

  tmp="${index}.tmp.$$"
  {
    printf '# 태스크 색인\n\n'
    # shellcheck disable=SC2016
    printf '<!-- 생성 파일 — `taskspace.sh index` 가 다시 씀. 직접 편집 금지. 제목은 각 notes.md 첫 줄에서 고친다 -->\n\n'

    for d in "${ROOT}"/tasks/*/; do
      [[ -d "${d}" ]] || continue
      id="$(basename "${d}")"
      notes="${d}notes.md"
      title="$(notes_title "${notes}" "${id}")"
      created="$(notes_field "${notes}" '생성 일시')"
      rows="${rows}$(printf '| [%s](%s/notes.md) | %s | %s | %s |' \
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

  # 끝 개행 없이 끝나는 파일이면 마지막 줄에 이어 붙지 않게 개행부터 넣는다
  if [[ -s "${file}" && -n "$(tail -c1 "${file}")" ]]; then
    printf '\n' >> "${file}"
  fi

  printf '%s\n' "${line}" >> "${file}"
}

# 워크스페이스 .gitignore 에 GITIGNORE_LINES 중 빠진 줄을 추가 (init 용)
ensure_gitignore() {
  local dir=$1 line

  while IFS= read -r line; do
    ensure_line "${dir}/.gitignore" "${line}"
  done <<< "${GITIGNORE_LINES}"
}

# archive 의 첨부 폴더가 실제로 ignore 되지 않으면 0 (2.8.0 에서 추가된 규칙).
# 줄 비교가 아니라 git 의 판정을 쓴다 — 규칙을 상위 repo 의 .gitignore 에 뒀거나 "/archive/..." 처럼 고쳐 쓴 워크스페이스를 오래됐다고 보지 않기 위해.
# git repo 밖이면 (종료 코드 128) 판정할 수 없으므로 1.
# 줄이 이미 있는데도 ignore 되지 않으면 (사용자가 "!" 규칙으로 일부러 푼 경우) 더 넣을 것이 없으므로 1
gitignore_needs_update() {
  local status=0

  git -C "${ROOT}" check-ignore -q "archive/_/attachments/" 2>/dev/null || status=$?
  [[ "${status}" -eq 1 ]] || return 1

  ! grep -qxF -- "${ATTACHMENTS_IGNORE_LINE}" "${ROOT}/.gitignore" 2>/dev/null || return 1

  # taskspace 가 만든 .gitignore 일 때만 (worktree 제외 규칙이 그 표시다) — 루트로 잘못 잡힌 다른 repo 의 .gitignore 를 고치지 않는다
  grep -qxF -- 'tasks/*/*/' "${ROOT}/.gitignore" 2>/dev/null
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
  local spec rc=0

  for spec in "$@"; do
    if add_one "$(spec_url "${spec}")" "$(spec_name "${spec}")"; then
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

  [[ -d "${ROOT}/archive/${id}" ]] \
    && die 1 "archive 에 있는 태스크입니다 (완료·보류·폐기) — resume ${id} 로 재개하세요"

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
    render_notes "${id}" "${slug}" "${title}" > "${notes}"
    log "📝 notes.md 생성"
  fi

  for spec in ${specs[@]+"${specs[@]}"}; do
    name="${spec%%=*}"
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
# 안 남으면 notes.md 에 상태를 기록한 뒤 tasks/<ID> → archive/<ID> 로 옮긴다.
run_finish() {
  local mode=$1 id task_dir archive_dir notes reason=""
  local merged=0 discard=0 delete_branch=0 force=0

  shift
  [[ $# -ge 1 ]] || usage
  require_root

  id=$1
  shift
  validate_id "${id}"
  task_dir="${ROOT}/tasks/${id}"
  archive_dir="${ROOT}/archive/${id}"
  notes="${task_dir}/notes.md"

  if [[ ! -d "${task_dir}" ]]; then
    if [[ -d "${archive_dir}" ]]; then
      die 1 "이미 archive 에 있습니다 (상태: $(archive_status "${archive_dir}/notes.md")). 재개는 resume ${id}"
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
        delete_branch=1; shift ;;
      --force) force=1; shift ;;
      --reason)
        [[ "${mode}" != "done" ]] || die 1 "done 은 --reason 을 지원하지 않습니다"
        [[ $# -ge 2 ]] || die 1 "--reason 에 값이 없습니다"
        reason=$2; shift 2 ;;
      *) die 1 "알 수 없는 옵션: $1" ;;
    esac
  done

  case "$(pwd)/" in
    "${task_dir}/"*) die 4 "[cwd] 현재 디렉토리가 태스크 안입니다. 밖으로 나간 뒤 실행하세요: cd ${ROOT}" ;;
  esac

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
  local rc=0 br remove_flags removed=0 is_merged def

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

    # 원격에 사본이 하나도 없는 브랜치는 지우면 작업이 사라진다 — done 에서 --merged (병합 확인) 일 때만 예외
    if ! git -C "${bare}" branch -r --contains "${br}" | grep -q . && [[ "${merged}" -eq 0 ]]; then
      log "ℹ️  [${name}] 브랜치 유지: ${br} (원격에 사본 없음 — 병합 확인 후 --merged 와 함께)"
      continue
    fi
    git -C "${bare}" branch -D "${br}" >/dev/null && log "🧹 [${name}] 로컬 브랜치 삭제: ${br}"

    # abandon 은 원격 브랜치를 절대 지우지 않는다 (로컬만 정리)
    [[ "${mode}" == "done" ]] || continue

    # 원격 브랜치는 병합이 확인됐을 때만 지운다. 병합 = 기본 브랜치 origin/<def> 가 브랜치 끝 커밋을 포함.
    # 다른 feature 브랜치가 포함하는 것 (stacked branch) 은 병합이 아니다 — 그 브랜치의 base 를 지우게 된다
    git -C "${bare}" rev-parse --verify --quiet "refs/remotes/origin/${br}" >/dev/null || continue
    is_merged=0
    if [[ "${merged}" -eq 1 ]]; then
      is_merged=1
    elif def="$(default_branch "${bare}")" && git -C "${bare}" merge-base --is-ancestor "origin/${br}" "origin/${def}" 2>/dev/null; then
      is_merged=1
    fi
    if [[ "${is_merged}" -eq 1 ]]; then
      if git -C "${bare}" push --quiet origin --delete "${br}"; then
        log "🧹 [${name}] 원격 브랜치 삭제: origin/${br}"
      else
        log "⚠️  [${name}] 원격 브랜치 삭제 실패: origin/${br}"
        rc=1
      fi
    else
      log "ℹ️  [${name}] 원격 브랜치 유지: origin/${br} (병합 확인 안 됨 — 병합 후 --merged 와 함께)"
    fi
  done

  # 태스크에 worktree 가 하나도 안 남았을 때만 상태 기록 → archive/ 로 이동 ([locked] 로 남은 게 있으면 보류)
  if [[ -n "$(task_worktrees "${task_dir}")" ]]; then
    log "📄 notes.md 보존 (일부 repo 가 남아 기록·이동을 보류합니다: ${skipped}): ${notes}"
    write_index
    log "📇 tasks/INDEX.md 갱신"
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

  mkdir -p "${ROOT}/archive"
  [[ ! -e "${archive_dir}" ]] || die 1 "archive/${id} 가 이미 있습니다"
  mv -- "${task_dir}" "${archive_dir}"
  log "📦 이동: tasks/${id} → archive/${id}"

  write_index
  log "📇 tasks/INDEX.md 갱신"
  return "${rc}"
}

# ---------------------------------------------------------------- list

cmd_list() {
  require_root

  local d id n created status st hold_n=0 abandon_n=0 done_n=0

  printf '%-20s %-12s %-16s %s\n' "TASK" "STATUS" "CREATED" "TITLE"

  for d in "${ROOT}"/tasks/*/; do
    [[ -d "${d}" ]] || continue
    id="$(basename "${d}")"
    n="$(task_worktrees "${d}" | grep -c . || true)"
    created="$(grep -m1 '생성 일시' "${d}notes.md" 2>/dev/null || true)"
    created="${created#*: }"
    status="active(${n})"

    [[ "${n}" -eq 0 ]] && status="idle"

    printf '%-20s %-12s %-16s %s\n' "${id}" "${status}" "${created:--}" "$(notes_title "${d}notes.md" "${id}")"
  done

  for d in "${ROOT}"/archive/*/; do
    [[ -d "${d}" ]] || continue
    st="$(archive_status "${d}notes.md")"
    case "${st}" in
      보류) hold_n=$((hold_n + 1)) ;;
      폐기) abandon_n=$((abandon_n + 1)) ;;
      *)   done_n=$((done_n + 1)) ;;
    esac
  done
  printf 'archive: 보류 %s · 폐기 %s · 완료 %s — tasks/INDEX.md 참고\n' "${hold_n}" "${abandon_n}" "${done_n}"

  if upgrade_needed; then
    log "ℹ️  워크스페이스가 현재 스킬 버전보다 오래됐습니다 — 'upgrade' 로 반영"
  fi

  write_index
}

cmd_index() {
  require_root
  write_index
  log "📇 tasks/INDEX.md 갱신"
}

# ---------------------------------------------------------------- resume

cmd_resume() {
  [[ $# -ge 1 ]] || usage
  require_root

  local id=$1 archive_dir task_dir notes prev_status prev_when prev_reason prev_branches
  local specs=() rest entry repo br now
  shift
  validate_id "${id}"
  archive_dir="${ROOT}/archive/${id}"
  task_dir="${ROOT}/tasks/${id}"
  notes="${archive_dir}/notes.md"

  [[ -d "${archive_dir}" ]] || die 1 "archive 에 태스크가 없습니다: ${archive_dir}"
  [[ ! -d "${task_dir}" ]] || die 1 "이미 tasks/ 에 있는 태스크입니다: ${task_dir}"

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

  mv -- "${archive_dir}" "${task_dir}"
  log "📦 이동: archive/${id} → tasks/${id}"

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
  log "📇 tasks/INDEX.md 갱신"
  log "🔄 기본 브랜치가 전진했을 수 있으니 sync ${id} 를 실행하세요"
}

# ---------------------------------------------------------------- upgrade

# 플러그인 업데이트를 워크스페이스에 반영 (멱등). 자동 실행은 하지 않는다 — 사용자가 upgrade 를 요청하거나
# list/new·세션 시작 훅 (check) 이 안내했을 때만. 1) worktree 없이 완료 일시만 있는 레거시 태스크를 done 경로로 archive/ 이전
# 2) tasks/CLAUDE.md 표식 블록을 최신 템플릿으로 (표식 밖 사용자 영역은 보존)
cmd_upgrade() {
  require_root

  local d id n finished moved=0 skipped_cwd="" idle_list="" unmovable="" claude_result

  for d in "${ROOT}"/tasks/*/; do
    [[ -d "${d}" ]] || continue
    id="$(basename "${d}")"
    n="$(task_worktrees "${d}" | grep -c . || true)"
    [[ "${n}" -eq 0 ]] || continue

    finished="$(notes_field "${d}notes.md" '완료 일시')"
    if [[ -z "${finished}" ]]; then
      idle_list="${idle_list}${idle_list:+, }${id}"
      continue
    fi

    # done 경로가 die 로 upgrade 전체를 끝내는 경우 (ID 형식 오류 · archive 에 같은 ID) 는 건너뛰고 보고만 한다
    if ! legacy_movable "${id}"; then
      log "⚠️  [${id}] 옮길 수 없어 건너뜀 (TASK-ID 형식이 아니거나 archive/${id} 가 이미 있음) — 직접 정리하세요"
      unmovable="${unmovable}${unmovable:+, }${id}"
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
    if cmd_done "${id}"; then
      moved=$((moved + 1))
    else
      log "⚠️  [${id}] 이전 실패 — 위 로그를 확인하세요"
    fi
  done

  claude_result="$(upgrade_tasks_claude)"
  log "🗺️  tasks/CLAUDE.md: ${claude_result}"

  write_index
  log "📇 tasks/INDEX.md 갱신"

  log "✅ upgrade 요약: 레거시 이전 ${moved}건${skipped_cwd:+ · cwd 로 건너뜀: ${skipped_cwd}}${idle_list:+ · 수동 처리 필요(완료 일시 없는 idle): ${idle_list}}${unmovable:+ · 수동 처리 필요(옮길 수 없음): ${unmovable}} · CLAUDE.md: ${claude_result}"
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
  # 끝 개행이 없는 마지막 줄도 읽고, 앞 REQUIRES_MAX_LINES 줄만 본다 (줄마다 fork 가 있어 훅 제한 5초를 지키려는 것)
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
  done < <(head -n "${REQUIRES_MAX_LINES}" "${file}" 2>/dev/null | LC_ALL=C tr '\000-\011\013-\037\177' ' ')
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

# 세션 시작 훅이 부른다. 워크스페이스 안에서 연 세션이면 한 줄 안내를 stdout 으로 (세션 컨텍스트에 실린다):
# upgrade 사유가 있으면 한 줄, requires.txt 의 필수 항목이 이 장비에 없으면 한 줄. 둘은 서로 막지 않는다.
# 파일을 만들거나 고치지 않는다 (require_root 를 쓰지 않는 이유). 훅이 세션을 방해하지 않게 항상 exit 0
cmd_check() {
  local reasons

  ROOT="$(find_root 2>/dev/null)" || return 0
  # repos.txt 만 우연히 있는 다른 프로젝트를 워크스페이스로 보지 않는다 (세팅된 워크스페이스에는 tasks/ 가 있다)
  [[ -d "${ROOT}/tasks" ]] || return 0
  # TASKSPACE_ROOT 를 전역으로 둔 장비에서, 워크스페이스 밖에서 연 세션에는 알리지 않는다
  case "$(pwd -P)/" in
    "$(cd "${ROOT}" && pwd -P)/"*) ;;
    *) return 0 ;;
  esac
  reasons="$(upgrade_reasons 2>/dev/null | paste -sd '|' - | sed 's/|/, /g')" || reasons=""

  if [[ -n "${reasons}" ]]; then
    printf 'taskspace 워크스페이스 (%s) 에 플러그인 업데이트 반영이 남아 있습니다: %s. 사용자에게 한 줄로 알리고, 수락하면 taskspace 스킬의 upgrade 를 실행하세요.\n' "${ROOT}" "${reasons}"
  fi

  # upgrade 안내를 먼저 낸 뒤에 본다 — 요구 점검 쪽의 실패가 위 안내를 막지 않게 격리한다
  requires_notice 2>/dev/null || true

  return 0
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

# 원격이 앞서 push 가 거절됐을 때 원격 변경을 가져와 합친다. 다른 세션의 미커밋 변경은 건드리지 않는다 (stash 를 쓰지 않음):
# 추적 파일에 미커밋 변경이 없으면 rebase, 있으면 merge (그 파일을 덮어야 하면 git 이 거절). 실패하면 되돌리고 멈춘다
commit_integrate_remote() {
  git -C "${ROOT}" fetch -q || die 1 "fetch 실패 — 네트워크 · 인증을 확인하세요. 커밋은 로컬에 있습니다"

  if [[ -z "$(git -C "${ROOT}" status --porcelain --untracked-files=no)" ]]; then
    git -C "${ROOT}" rebase -q '@{u}' >/dev/null 2>&1 && return 0
    git -C "${ROOT}" rebase --abort >/dev/null 2>&1 || true
  else
    git -C "${ROOT}" merge -q --no-edit '@{u}' >/dev/null 2>&1 && return 0
    git -C "${ROOT}" merge --abort >/dev/null 2>&1 || true
  fi

  die 1 "원격 변경과 자동으로 합치지 못했습니다 (충돌, 또는 다른 세션의 미커밋 파일과 겹침) — 커밋은 로컬에 있습니다. 직접 합친 뒤 push 하세요"
}

# upstream 이 있고 그보다 앞선 커밋이 없으면 참
up_to_date_with_upstream() {
  git -C "${ROOT}" rev-parse -q --verify '@{u}' >/dev/null 2>&1 || return 1
  [[ -z "$(git -C "${ROOT}" rev-list '@{u}..HEAD' 2>/dev/null)" ]]
}

# 워크스페이스 repo 에 이 태스크의 기록만 커밋 · push 한다 (8절 「워크스페이스 repo 커밋」).
# 대상: tasks/<ID> · archive/<ID> · tasks/INDEX.md · .decide/log (결정 질문 기록) 중 무시되지 않고 바뀐 것만 —
# 없는 경로 · git 이 모르는 경로를 commit 에 넘기면 전체가 실패하므로 걸러서 넘긴다. 다른 태스크의 notes.md 는 섞지 않는다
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

  local candidate paths=()

  for candidate in "tasks/${id}" "archive/${id}" "tasks/INDEX.md" ".decide/log"; do
    git -C "${ROOT}" check-ignore -q -- "${candidate}" 2>/dev/null && continue
    git_retry git -C "${ROOT}" add -A -- "${candidate}" 2>/dev/null || true
    git -C "${ROOT}" diff --cached --quiet -- "${candidate}" 2>/dev/null || paths+=("${candidate}")
  done

  if [[ ${#paths[@]} -eq 0 ]]; then
    log "ℹ️  바뀐 것이 없습니다 (tasks/${id} · archive/${id} · tasks/INDEX.md · .decide/log)"
  else
    git_retry git -C "${ROOT}" commit -q -m "${message}" -- "${paths[@]}" || die 1 "커밋 실패 (${paths[*]})"
    log "✅ 커밋: ${message} (${paths[*]})"
  fi

  [[ -n "$(git -C "${ROOT}" remote)" ]] || { [[ ${#paths[@]} -eq 0 ]] || log "ℹ️  원격이 없어 push 하지 않습니다"; return 0; }

  # 바뀐 것이 없어도 앞서 못 올린 커밋이 있으면 push 한다 (upstream 이 없으면 push 가 원인을 알린다)
  [[ ${#paths[@]} -gt 0 ]] || ! up_to_date_with_upstream || return 0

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

# ---------------------------------------------------------------- main

[[ $# -ge 1 ]] || usage
cmd=$1
shift

case "${cmd}" in
  root)  locate_root; printf '%s\n' "${ROOT}" ;;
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
  upgrade) cmd_upgrade ;;
  check) cmd_check ;;
  requires) cmd_requires ;;
  -h|--help|help) usage ;;
  *) log "알 수 없는 서브커맨드: ${cmd}"; usage ;;
esac
