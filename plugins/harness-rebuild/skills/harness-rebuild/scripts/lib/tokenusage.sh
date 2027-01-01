#!/usr/bin/env bash
# tokenusage.sh — 선택 토큰 사용량 점검 (--tokens). 세션 기록을 원인별 비중으로 나눈 결과를
# plan.json tokenUsage 와 보고서에 싣는다. 집계만 남기고 대화 내용 · 경로는 쓰지 않는다.

rejectTokenOptions() {
    local command=$1

    [[ -z "${TOKEN_SCAN}" && -z "${TOKEN_DAYS_ARG}" ]] || die "${command} 은(는) --tokens 계열 선택지를 받지 않습니다 (analyze 전용)"
}

scanTokenUsageJson() {
    local out=$1
    local days="${TOKEN_DAYS_ARG:-7}"

    if [[ -z "${TOKEN_SCAN}" ]]; then
        jq -n '{enabled: false, status: "disabled"}' >"${out}"
        return 0
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        die "python3 가 필요합니다 — 토큰 사용량 점검(--tokens)에 필요합니다"
    fi

    PYTHONDONTWRITEBYTECODE=1 python3 "${SCRIPT_DIR}/token_scan.py" --projects "${CLAUDE_DIR}/projects" --days "${days}" --cwd "${PWD}" >"${out}" \
        || die "토큰 사용량 점검(token_scan.py)에 실패했습니다"
    jq -e 'type == "object"' "${out}" >/dev/null 2>&1 || die "토큰 사용량 점검 결과를 JSON 객체로 읽지 못했습니다"
}

writeTokenUsageReport() {
    local plan=$1 status

    status=$(jq -r '.tokenUsage.status' "${plan}")

    say "## 토큰 사용량 (원인별 비중)"
    say ""

    case "${status}" in
        disabled)
            say "- 토큰 사용량 점검: 미실행 (선택 옵션 \`--tokens\` 로 켠다)"
            ;;
        no-records)
            say "- 기간 안의 사용 기록 없음 — 비중을 내지 않는다"
            ;;
        *)
            writeTokenUsageTables "${plan}"
            ;;
    esac

    say ""
}

writeTokenUsageTables() {
    local plan=$1

    jq -r '
        def pct: tostring + "%";
        def kindLabel: {"main": "메인", "subagent": "서브에이전트", "sdk": "SDK"}[.] // .;
        def componentLabel: {
            "input": "입력 (캐시 밖)",
            "cacheRead": "캐시 읽기",
            "incrementalWrite": "새로 붙은 내용 쓰기",
            "firstWrite": "세션 첫 쓰기",
            "compactRewrite": "요약 뒤 다시 쓰기",
            "idleRewrite": "1시간 넘게 쉰 뒤 다시 쓰기",
            "modelChangeRewrite": "모델을 바꾼 뒤 다시 쓰기",
            "otherRewrite": "그 밖의 다시 쓰기",
            "output": "출력"
        }[.] // .;
        .tokenUsage
        | "- 기간 \(if .windowDays == null then "제한 없음" else "\(.windowDays)일" end) · 파일 \(.scannedFiles)개 (건너뜀 \(.skippedFiles)개 · 깨진 줄 \(.brokenLines)개) · 요청 \(.requests)회 · 가장 많이 쓴 날의 비중 \(.topDaySharePercent | pct)",
          "- 비중은 모델마다 입력 단가를 1 로 둔 비율 (입력 \(.weights.input) · 5분 쓰기 \(.weights.cacheWrite5m) · 1시간 쓰기 \(.weights.cacheWrite1h) · 출력 \(.weights.output), 캐시 읽기는 모델별) 로 가중한 어림이다. 모델 사이의 단가 차이와 구독 한도는 반영하지 않는다.",
          "- 캐시 읽기 비율: \(.cacheReadWeights | to_entries | map("\(.key) \(.value)") | if length == 0 then "단가표에 있는 모델 없음" else join(" · ") end) (\(.priceSource.checkedOn) 에 \(.priceSource.url) 에서 확인)",
          (if .defaultWeightRequests == 0 then empty else
              "- 단가표에 없는 모델의 요청 \(.defaultWeightRequests)회는 캐시 읽기를 기본 비율 \(.weights.cacheRead) 로 계산했다: \(.defaultWeightModels | map("\(.model) \(.requests)회") | join(" · "))"
          end),
          "",
          "| 세션 종류 | 파일 | 요청 | 비중 | 시작 크기 (중앙값) |",
          "|---|---|---|---|---|",
          (.kinds[] | "| \(.kind | kindLabel) | \(.files) | \(.requests) | \(.sharePercent | pct) | \(.medianStartTokens // "-") |"),
          "",
          "| 원인 | 요청 | 비중 | 메인 | 서브에이전트 | SDK |",
          "|---|---|---|---|---|---|",
          (.components[] | "| \(.component | componentLabel) | \(.requests) | \(.sharePercent | pct) | \(.byKind.main | pct) | \(.byKind.subagent | pct) | \(.byKind.sdk | pct) |"),
          "",
          "| 세션 종류 | 대화 크기 | 요청 | 비중 |",
          "|---|---|---|---|",
          (.contextSizes[] | "| \(.kind | kindLabel) | \(.bucket) | \(.requests) | \(.sharePercent | pct) |"),
          "",
          "| 세션 종류 | 모델 | 요청 | 비중 |",
          "|---|---|---|---|",
          (.models[] | "| \(.kind | kindLabel) | \(.model) | \(.requests) | \(.sharePercent | pct) |"),
          "",
          "| 날짜 | 요청 | 비중 |",
          "|---|---|---|",
          (.days[] | "| \(.date) | \(.requests) | \(.sharePercent | pct) |"),
          (if (.agents | length) == 0 then empty else
              "",
              "| 서브에이전트 종류 | 파일 | 요청 | 비중 |",
              "|---|---|---|---|",
              (.agents[] | "| \(.agentType) | \(.files) | \(.requests) | \(.sharePercent | pct) |")
          end),
          (if (.compactions | length) == 0 then empty else
              "",
              "| 자동 · 수동 요약 | 횟수 | 직전 크기 (중앙값) | 직후 크기 (중앙값) |",
              "|---|---|---|---|",
              (.compactions[] | "| \(.kind | kindLabel) | \(.count) | \(.medianBeforeTokens) | \(.medianAfterTokens) |")
          end),
          "",
          "### 세션 시작에 실리는 항목",
          "",
          "- 매번 실리는 1,000토큰의 비중: 전체 \(.sharePerThousandStartTokens.all | pct) (메인 \(.sharePerThousandStartTokens.main | pct) · 서브에이전트 \(.sharePerThousandStartTokens.subagent | pct) · SDK \(.sharePerThousandStartTokens.sdk | pct))",
          (if .startup.status != "ok" then
              "- 항목별 크기: 확인 불가 (\(.startup.reason))"
          else
              "- 예상 비중은 그 항목이 모든 세션 종류에 실린다고 본 위쪽 어림이다. 지금 폴더에서 잰 값이다.",
              "",
              "| 분류 | 항목 | 토큰 | 예상 비중 |",
              "|---|---|---|---|",
              (.startup.items[] | "| \(.category) | \(.name) | \(.tokens) | \(.estimatedSharePercent | pct) |")
          end),
          "",
          "### 한도와 권고 (/usage)",
          "",
          (.usageReport |
              if .status != "ok" then
                  "- 확인 불가 (\(.reason))"
              else
                  "- 권고의 비율은 서로 겹치는 어림이고, 그 항목을 고쳤을 때의 절감률이 아니다. 이 장비의 세션만 센다.",
                  (if .unparsedLines > 0 then "- 해석하지 못한 줄 \(.unparsedLines)개 — 출력 형식이 바뀌었을 수 있다" else empty end),
                  (if (.limits | length) == 0 then "- 한도: 한도 줄 없음 (구독 한도가 없는 환경이거나 형식이 바뀜)" else
                      (.limits[] | "- 한도 \(.name): \(.usedPercent | pct) 사용" + (if .resets then " · 초기화 \(.resets)" else "" end))
                  end),
                  (if (.windows | length) == 0 then "- 권고: 확인 불가 (기간 묶음을 읽지 못함)" else
                      (.windows[] |
                          "",
                          "최근 \(.window) · 요청 \(.requests // "-")회 · 세션 \(.sessions // "-")개",
                          "",
                          (if (.tips | length) == 0 then "- 권고 없음" else
                              "| 비율 | 권고 | 덧붙임 |",
                              "|---|---|---|",
                              (.tips[] | "| \(.sharePercent | pct) | \(.advice) | \(.detail // "-") |"),
                              ""
                          end),
                          (.top[] | "- 많이 쓴 \(.group): " + (.items | map("\(.name) \(.sharePercent | pct)") | join(", "))))
                  end)
              end)
    ' "${plan}"
}

printTokenUsageSummary() {
    local plan=$1

    jq -r '
        .tokenUsage
        | if .status == "disabled" then "  토큰 사용량: 미점검 (--tokens 로 켠다)"
          elif .status == "no-records" then "  토큰 사용량: 기간 안의 사용 기록 없음"
          else
              (.kinds | map({(.kind): .sharePercent}) | add) as $share
              | "  토큰 사용량: 요청 \(.requests)회 · 메인 \($share.main)% · 서브에이전트 \($share.subagent)% · SDK \($share.sdk)% · 시작 항목 \(if .startup.status == "ok" then "\(.startup.totalTokens)토큰" else "확인 불가" end)",
                (.usageReport
                | "  /usage: " + (if .status != "ok" then "확인 불가 (\(.reason))"
                    elif (.limits | length) == 0 then "한도 줄 없음"
                    else (.limits | map("\(.name) \(.usedPercent)%") | join(" · ")) end))
          end
    ' "${plan}"
}
