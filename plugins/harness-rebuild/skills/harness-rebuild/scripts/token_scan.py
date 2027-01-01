#!/usr/bin/env python3
"""세션 기록의 토큰 사용량을 원인별로 나눠 비중을 낸다 (harness-rebuild analyze --tokens).

- `${CLAUDE_DIR}/projects` 아래의 `*.jsonl` 을 서브에이전트 기록까지 모두 본다.
- 한 응답이 여러 줄로 적히고 usage 가 되풀이되므로 `message.id` 마다 한 번만 센다.
- 비중은 그 모델의 입력 단가를 1 로 둔 비율 (`WEIGHTS` · `CACHE_READ_WEIGHTS`) 로 가중한 어림이다.
  모델 사이의 단가 차이와 구독 한도는 넣지 않는다.
- 세션 시작에 실리는 항목은 `claude -p "/context"` 로 재고, 재지 못하면 확인 불가로 남긴다.
- 한도 사용률과 권고는 `claude -p "/usage"` 의 글에서 읽는다. 사람이 읽는 글이라 못 읽으면 확인 불가로 남긴다.
- 집계만 출력하고 대화 내용 · 세션 경로 · 프로젝트 경로는 내보내지 않는다.
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

# 단가가 바뀌면 여기만 고친다. 캐시 읽기 말고는 표의 모든 모델이 같은 비율이다.
PRICE_SOURCE = {"url": "https://platform.claude.com/docs/en/about-claude/pricing", "checkedOn": "2027-01-01"}
WEIGHTS = {"input": 1, "cacheRead": 0.1, "cacheWrite5m": 1.25, "cacheWrite1h": 2, "output": 5}
CACHE_READ_WEIGHTS = {
    "fable-5-2": 0.025,
    "mythos-5-2": 0.025,
    "fable-5-1": 0.025,
    "mythos-5-1": 0.025,
    "fable-5": 0.1,
    "mythos-5": 0.1,
    "opus-5-6": 0.05,
    "opus-5-5": 0.05,
    "opus-5": 0.1,
    "opus-4-8": 0.1,
    "opus-4-7": 0.1,
    "opus-4-6": 0.1,
    "opus-4-5": 0.1,
    "opus-4-1": 0.1,
    "opus-4": 0.1,
    "sonnet-5-6": 0.05,
    "sonnet-5-5": 0.05,
    "sonnet-5": 0.1,
    "sonnet-4-6": 0.1,
    "sonnet-4-5": 0.1,
    "sonnet-4": 0.1,
    "haiku-5-5": 0.1,
    "haiku-4-5": 0.1,
}
# 뒤에 붙는 날짜 · 제공처 표기는 버리고 `이름-버전` 만 뽑는다.
MODEL_PATTERN = re.compile(r"claude-([a-z]+-\d+(?:-\d{1,2})?)(?!\d)")
KINDS = ("main", "subagent", "sdk")
COMPONENTS = (
    "input",
    "cacheRead",
    "incrementalWrite",
    "firstWrite",
    "compactRewrite",
    "idleRewrite",
    "modelChangeRewrite",
    "otherRewrite",
    "output",
)
CONTEXT_BUCKETS = ((100_000, "<100k"), (200_000, "100-200k"), (400_000, "200-400k"))
LARGEST_BUCKET = "400k+"
REWRITE_MIN_TOKENS = 30_000
REWRITE_MAX_READ_RATIO = 0.6
IDLE_SECONDS = 3600
MAX_WORKERS = 8
PARALLEL_MIN_FILES = 16
MAX_AGENT_ROWS = 15
NOT_LOADED_CATEGORIES = ("Free space", "Autocompact buffer")
ITEMIZED_CATEGORIES = ("Memory files", "Skills")
TOKEN_PATTERN = re.compile(r"^[~<]?\s*([\d.,]+)\s*([km]?)$", re.IGNORECASE)

LIMIT_PATTERN = re.compile(r"^([^%]+?):\s*(\d+(?:\.\d+)?)% used(?:\s*·\s*(.*))?$")
WINDOW_PATTERN = re.compile(r"^Last (\d+\s?[hd])\b")
COUNT_PATTERN = re.compile(r"([\d,]*\d) (request|session)s?\b")
TIP_PATTERN = re.compile(r"^<?(\d+(?:\.\d+)?)%\s+(.+)$")
TOP_PATTERN = re.compile(r"^Top ([^:]+):\s*(.+)$")
TOP_ITEM_PATTERN = re.compile(r"^(.+?)\s+<?(\d+(?:\.\d+)?)%$")
EMAIL_PATTERN = re.compile(r"[^\s@(]+@[^\s@]+\.[^\s@)]+")
# 폴더 이름에 빈칸이 있어도 마지막 `/` 까지 지운다. `/clear` 처럼 조각이 하나면 명령이라 그대로 둔다.
PATH_PREFIX_PATTERN = re.compile(r"(?:~/|\.{1,2}/|/[^\s/]+/|(?<!\S)[^\s/~]+/)(?:.*/)?")


def parseArgs():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--projects", required=True)
    parser.add_argument("--days", type=int, default=7)
    parser.add_argument("--cwd", default=os.getcwd())
    parser.add_argument("--context-timeout", type=int, default=90)
    args = parser.parse_args()

    if args.days < 0:
        parser.error("--days 는 0 이상이어야 합니다")

    return args


def listTranscripts(projectsDir, since):
    files = []

    for folder, _, names in os.walk(projectsDir):
        for name in names:
            if not name.endswith(".jsonl"):
                continue

            path = os.path.join(folder, name)

            try:
                mtime = os.stat(path).st_mtime
            except OSError:
                continue

            if since is None or mtime >= since:
                files.append((mtime, path))

    return [path for _, path in sorted(files)]


def parseRequest(record):
    """assistant 기록에서 요청 하나를 뽑는다. usage 가 없으면 None, 모양이 깨졌으면 ValueError."""
    message = record.get("message")

    if record.get("type") != "assistant" or not isinstance(message, dict):
        return None

    usage = message.get("usage")

    if not isinstance(usage, dict) or message.get("model") == "<synthetic>":
        return None

    requestId = message.get("id") or record.get("requestId") or record.get("uuid")

    if not requestId:
        raise ValueError("응답 id 없음")

    writeTotal = int(usage.get("cache_creation_input_tokens") or 0)
    write1h = int((usage.get("cache_creation") or {}).get("ephemeral_1h_input_tokens") or 0)

    return {
        "id": requestId,
        "time": datetime.fromisoformat(record["timestamp"].replace("Z", "+00:00")).timestamp(),
        "model": str(message.get("model") or "unknown"),
        "cwd": str(record.get("cwd") or ""),
        "input": int(usage.get("input_tokens") or 0),
        "read": int(usage.get("cache_read_input_tokens") or 0),
        "write5m": max(0, writeTotal - write1h),
        "write1h": write1h,
        "output": int(usage.get("output_tokens") or 0),
        "afterCompact": False,
    }


def readAgentType(path):
    try:
        meta = json.loads(Path(path[:-len(".jsonl")] + ".meta.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return "unknown"

    agentType = meta.get("agentType") if isinstance(meta, dict) else None

    return agentType if isinstance(agentType, str) and agentType else "unknown"


def needsParsing(line, entrypoint):
    """풀어 볼 줄인지 글자만 보고 가른다 — 큰 도구 결과 줄을 JSON 으로 풀지 않는다."""
    if b"isCompactSummary" in line or b"compact_boundary" in line:
        return True

    if b'"usage"' in line and b'"assistant"' in line:
        return True

    return not entrypoint and b'"entrypoint"' in line


def readTranscript(path):
    requests = {}
    entrypoint = ""
    compactPending = False
    brokenLines = 0

    with open(path, "rb") as handle:
        for line in handle:
            if not needsParsing(line, entrypoint):
                continue

            try:
                record = json.loads(line)
            except ValueError:
                brokenLines += 1
                continue

            if not isinstance(record, dict):
                continue

            entrypoint = entrypoint or str(record.get("entrypoint") or "")

            if record.get("isCompactSummary") or record.get("subtype") == "compact_boundary":
                compactPending = True

            try:
                request = parseRequest(record)
            except (ValueError, TypeError, KeyError, AttributeError):
                brokenLines += 1
                continue

            if request is None:
                continue

            known = requests.get(request["id"])

            # 같은 응답의 뒤 줄이 최종 usage 다. 시각과 요약 뒤 표시는 처음 줄의 것을 지킨다.
            if known:
                request["time"] = known["time"]
                request["afterCompact"] = known["afterCompact"]
            else:
                request["afterCompact"] = compactPending
                compactPending = False

            requests[request["id"]] = request

    isSubagent = "subagents" in Path(path).parts

    if isSubagent:
        kind = "subagent"
    elif entrypoint.startswith("sdk"):
        kind = "sdk"
    else:
        kind = "main"

    return {
        "kind": kind,
        "agentType": readAgentType(path) if isSubagent else "",
        "requests": list(requests.values()),
        "brokenLines": brokenLines,
    }


def readTranscriptSafely(path):
    try:
        return readTranscript(path)
    except OSError:
        return None


def readAll(paths):
    if len(paths) < PARALLEL_MIN_FILES:
        return [readTranscriptSafely(path) for path in paths]

    workers = min(MAX_WORKERS, os.cpu_count() or 1)

    with ProcessPoolExecutor(max_workers=workers) as pool:
        return list(pool.map(readTranscriptSafely, paths, chunksize=4))


def writeTokens(request):
    return request["write5m"] + request["write1h"]


def contextTokens(request):
    return request["input"] + request["read"] + writeTokens(request)


def classifyWrite(request, previous):
    if previous is None:
        return "firstWrite"

    if request["afterCompact"]:
        return "compactRewrite"

    previousCached = previous["read"] + writeTokens(previous)
    isRewrite = writeTokens(request) > REWRITE_MIN_TOKENS and request["read"] < REWRITE_MAX_READ_RATIO * previousCached

    if not isRewrite:
        return "incrementalWrite"

    if request["time"] - previous["time"] > IDLE_SECONDS:
        return "idleRewrite"

    if request["model"] != previous["model"]:
        return "modelChangeRewrite"

    return "otherRewrite"


def bucketOf(tokens):
    for limit, label in CONTEXT_BUCKETS:
        if tokens < limit:
            return label

    return LARGEST_BUCKET


def findCacheReadWeight(model):
    """그 모델의 캐시 읽기 비율. 단가표에 없는 모델이면 None."""
    match = MODEL_PATTERN.search(model)

    return CACHE_READ_WEIGHTS.get(match.group(1)) if match else None


def cacheReadWeightOf(model):
    weight = findCacheReadWeight(model)

    return WEIGHTS["cacheRead"] if weight is None else weight


def splitCost(request, writeClass):
    cacheWrite = WEIGHTS["cacheWrite5m"] * request["write5m"] + WEIGHTS["cacheWrite1h"] * request["write1h"]

    return {
        "input": WEIGHTS["input"] * request["input"],
        "cacheRead": cacheReadWeightOf(request["model"]) * request["read"],
        writeClass: cacheWrite,
        "output": WEIGHTS["output"] * request["output"],
    }


def loadWeightOf(request, writeClass):
    """매번 실리는 1토큰이 이 요청에서 쓰는 양 — 전체를 다시 쓴 요청이면 쓰기 단가, 아니면 읽기 단가."""
    if writeClass == "incrementalWrite":
        return cacheReadWeightOf(request["model"])

    if request["write1h"] > 0:
        return WEIGHTS["cacheWrite1h"]

    return WEIGHTS["cacheWrite5m"]


class Tally:
    def __init__(self):
        self.total = 0.0
        self.requests = 0
        self.cost = {}
        self.count = {}
        self.files = Counter()
        self.agentFiles = Counter()
        self.startTokens = {kind: [] for kind in KINDS}
        self.compactions = {kind: [] for kind in KINDS}
        self.loadWeights = Counter()

    def add(self, axis, key, cost):
        self.cost.setdefault(axis, Counter())[key] += cost
        self.count.setdefault(axis, Counter())[key] += 1

    def share(self, cost):
        return round(100 * cost / self.total, 2) if self.total else 0

    def rows(self, axis, names):
        costs = self.cost.get(axis, Counter())
        rows = []

        for key, cost in sorted(costs.items(), key=lambda item: (-item[1], str(item[0]))):
            values = key if isinstance(key, tuple) else (key,)
            rows.append({
                **dict(zip(names, values)),
                "requests": self.count[axis][key],
                "sharePercent": self.share(cost),
            })

        return rows


def tallyTranscripts(transcripts, since):
    tally = Tally()
    seenIds = set()

    for transcript in transcripts:
        kind = transcript["kind"]
        previous = None
        counted = 0

        for request in transcript["requests"]:
            writeClass = classifyWrite(request, previous)
            before = previous
            previous = request

            # 갈라져 나온 세션은 앞 대화를 새 파일에 옮겨 적는다 — 파일 사이에서도 한 번만 센다.
            if request["id"] in seenIds:
                continue

            seenIds.add(request["id"])

            if since is not None and request["time"] < since:
                continue

            parts = splitCost(request, writeClass)
            cost = sum(parts.values())
            counted += 1
            tally.total += cost
            tally.requests += 1
            tally.add("kind", kind, cost)
            tally.add("model", (kind, request["model"]), cost)
            tally.add("context", (kind, bucketOf(contextTokens(request))), cost)
            tally.add("day", datetime.fromtimestamp(request["time"]).strftime("%Y-%m-%d"), cost)
            tally.loadWeights[(kind, request["cwd"])] += loadWeightOf(request, writeClass)

            if before is None:
                tally.startTokens[kind].append(contextTokens(request))
            elif request["afterCompact"]:
                tally.compactions[kind].append((contextTokens(before), contextTokens(request)))

            if kind == "subagent":
                tally.add("agent", transcript["agentType"], cost)

            for component, partCost in parts.items():
                if partCost > 0:
                    tally.add("component", (component, kind), partCost)

        if counted:
            tally.files[kind] += 1

            if kind == "subagent":
                tally.agentFiles[transcript["agentType"]] += 1

    return tally


def isUnder(path, scope):
    return path == scope or path.startswith(scope.rstrip("/") + "/")


def sharePerThousand(tally, kind=None, scope=None):
    weight = sum(
        value
        for (weightKind, cwd), value in tally.loadWeights.items()
        if (kind is None or weightKind == kind) and (scope is None or isUnder(cwd, scope))
    )

    return 100 * 1000 * weight / tally.total if tally.total else 0


def buildComponentRows(tally):
    costs = tally.cost.get("component", Counter())
    counts = tally.count.get("component", Counter())
    rows = []

    for component in COMPONENTS:
        rows.append({
            "component": component,
            "requests": sum(counts[(component, kind)] for kind in KINDS),
            "sharePercent": tally.share(sum(costs[(component, kind)] for kind in KINDS)),
            "byKind": {kind: tally.share(costs[(component, kind)]) for kind in KINDS},
        })

    return rows


def buildKindRows(tally):
    costs = tally.cost.get("kind", Counter())
    counts = tally.count.get("kind", Counter())

    return [
        {
            "kind": kind,
            "files": tally.files[kind],
            "requests": counts[kind],
            "sharePercent": tally.share(costs[kind]),
            "medianStartTokens": round(statistics.median(tally.startTokens[kind])) if tally.startTokens[kind] else None,
        }
        for kind in KINDS
    ]


def buildWeightFields(tally):
    """비중을 낸 비율과 그 출처. 단가표에 없어 기본 비율로 계산한 요청은 수를 드러낸다."""
    counts = Counter()

    for (_, model), count in tally.count.get("model", Counter()).items():
        counts[model] += count

    weights = {model: findCacheReadWeight(model) for model in sorted(counts)}

    return {
        "weights": WEIGHTS,
        "cacheReadWeights": {model: weight for model, weight in weights.items() if weight is not None},
        "priceSource": PRICE_SOURCE,
        "defaultWeightModels": [
            {"model": model, "requests": counts[model]} for model, weight in weights.items() if weight is None
        ],
        "defaultWeightRequests": sum(counts[model] for model, weight in weights.items() if weight is None),
    }


def buildCompactionRows(tally):
    return [
        {
            "kind": kind,
            "count": len(pairs),
            "medianBeforeTokens": round(statistics.median(before for before, _ in pairs)),
            "medianAfterTokens": round(statistics.median(after for _, after in pairs)),
        }
        for kind, pairs in tally.compactions.items()
        if pairs
    ]


def parseTokens(text):
    match = TOKEN_PATTERN.match(text.strip())

    if not match:
        return None

    scale = {"": 1, "k": 1_000, "m": 1_000_000}[match.group(2).lower()]

    return round(float(match.group(1).replace(",", "")) * scale)


def parseContextTables(text):
    """`### 제목` 아래의 표를 {제목: [[칸, …], …]} 로 읽는다."""
    tables = {}
    title = ""

    for line in text.splitlines():
        if line.startswith("### "):
            title = line[4:].strip()
            continue

        if not title or not line.startswith("|"):
            continue

        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]

        if len(cells) >= 3:
            tables.setdefault(title, []).append(cells)

    return tables


def memoryScope(memoryType, path, cwd):
    """그 파일이 실리는 작업 폴더. 어디서나 실리는 사용자 파일은 None."""
    if memoryType == "User":
        return None

    if memoryType == "AutoMem" or not os.path.isabs(path):
        return cwd

    return path.split("/.claude/")[0] if "/.claude/" in path else os.path.dirname(path)


def isStartupCategory(name):
    if "(deferred)" in name:
        return False

    return name not in NOT_LOADED_CATEGORIES + ITEMIZED_CATEGORIES


def parseStartupItems(text, cwd):
    """(분류, 이름, 토큰, 실리는 폴더) 목록. 경로는 파일 이름만 남긴다."""
    tables = parseContextTables(text)
    items = []
    skillGroups = Counter()

    for name, tokenText, *_ in tables.get("Estimated usage by category", []):
        tokens = parseTokens(tokenText)

        if tokens is not None and isStartupCategory(name):
            items.append(("category", name, tokens, None))

    for memoryType, path, tokenText, *_ in tables.get("Memory Files", []):
        tokens = parseTokens(tokenText)

        if tokens is not None:
            items.append(("memory", f"{memoryType}: {os.path.basename(path)}", tokens, memoryScope(memoryType, path, cwd)))

    for _, source, tokenText, *_ in tables.get("Skills", []):
        tokens = parseTokens(tokenText)

        if tokens is not None:
            skillGroups[source] += tokens

    for source, tokens in skillGroups.items():
        items.append(("skills", source, tokens, cwd if source == "Project" else None))

    return items


def unavailableStartup(reason):
    return {"status": "unavailable", "reason": reason, "totalTokens": None, "items": []}


def unavailableUsageReport(reason):
    return {"status": "unavailable", "reason": reason, "limits": [], "windows": [], "unparsedLines": 0}


def runClaudeCommand(command, cwd, timeout):
    """모델을 부르지 않는 claude 명령의 (표준 출력, 실패 이유). 표준 오류의 경고는 쓰지 않는다."""
    try:
        result = subprocess.run(
            ["claude", "-p", command, "--no-session-persistence"],
            cwd=cwd,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return "", f"{timeout}초 안에 끝나지 않음"
    except (OSError, UnicodeDecodeError):
        return "", "claude 명령을 실행하지 못함"

    if result.returncode != 0:
        return "", f"claude 종료 코드 {result.returncode}"

    return result.stdout, None


def scrubText(text):
    """경로는 파일 이름만 남기고 이메일은 가린다."""
    return PATH_PREFIX_PATTERN.sub("", EMAIL_PATTERN.sub("(가림)", text)).strip()


def parsePercent(text):
    value = float(text)

    return int(value) if value.is_integer() else value


def parseLimit(line):
    match = LIMIT_PATTERN.match(line)

    if not match:
        return None

    segments = (match.group(3) or "").split(" · ")
    resets = next((segment for segment in segments if segment.startswith("resets ")), "")

    return {
        "name": scrubText(match.group(1)),
        "usedPercent": parsePercent(match.group(2)),
        "resets": EMAIL_PATTERN.sub("(가림)", resets[len("resets "):]) or None,
    }


def parseWindow(line):
    match = WINDOW_PATTERN.match(line)

    if not match:
        return None

    counts = {name: int(value.replace(",", "")) for value, name in COUNT_PATTERN.findall(line)}

    return {
        "window": match.group(1),
        "requests": counts.get("request"),
        "sessions": counts.get("session"),
        "tips": [],
        "top": [],
    }


def parseTopItems(text):
    matches = [TOP_ITEM_PATTERN.match(item.strip()) for item in text.split(", ")]

    return [{"name": scrubText(match.group(1)), "sharePercent": parsePercent(match.group(2))} for match in matches if match]


def addWindowLine(window, line):
    """권고나 Top 줄이면 window 에 담고 True. 모르는 줄이면 False."""
    tip = TIP_PATTERN.match(line)

    if tip:
        advice, *details = [scrubText(segment) for segment in tip.group(2).split(" · ")]
        window["tips"].append({
            "sharePercent": parsePercent(tip.group(1)),
            "advice": advice,
            "detail": " · ".join(details) or None,
        })
        return True

    top = TOP_PATTERN.match(line)
    items = parseTopItems(top.group(2)) if top else []

    if items:
        window["top"].append({"group": top.group(1), "items": items})

    return bool(items)


def parseUsageReport(text):
    """사람이 읽는 글이라 아는 줄만 담고, 숫자가 있는데 모르는 줄은 수를 센다."""
    limits = []
    windows = []
    unparsedLines = 0

    for line in (raw.strip() for raw in text.splitlines()):
        window = parseWindow(line)

        if window:
            windows.append(window)
            continue

        if windows:
            isKnown = not line or addWindowLine(windows[-1], line)
        else:
            limit = parseLimit(line)
            limits.extend([limit] if limit else [])
            isKnown = limit is not None or "%" not in line

        unparsedLines += not isKnown

    return {"limits": limits, "windows": windows, "unparsedLines": unparsedLines}


def readUsageReport(cwd, timeout):
    output, failure = runClaudeCommand("/usage", cwd, timeout)

    if failure:
        return unavailableUsageReport(failure)

    report = parseUsageReport(output)

    if not report["limits"] and not report["windows"]:
        return unavailableUsageReport("/usage 출력을 읽지 못함")

    return {"status": "ok", "reason": None, **report}


def measureStartup(tally, cwd, timeout):
    output, failure = runClaudeCommand("/context", cwd, timeout)

    if failure:
        return unavailableStartup(failure)

    items = parseStartupItems(output, cwd)

    if not items:
        return unavailableStartup("/context 출력을 읽지 못함")

    rows = [
        {
            "category": category,
            "name": name,
            "tokens": tokens,
            "estimatedSharePercent": round(tokens / 1000 * sharePerThousand(tally, scope=scope), 2),
        }
        for category, name, tokens, scope in items
    ]

    return {
        "status": "ok",
        "reason": None,
        "totalTokens": sum(row["tokens"] for row in rows),
        "items": sorted(rows, key=lambda row: (-row["tokens"], row["category"], row["name"])),
    }


def buildAgentRows(tally):
    rows = tally.rows("agent", ("agentType",))[:MAX_AGENT_ROWS]

    return [{**row, "files": tally.agentFiles[row["agentType"]]} for row in rows]


def measureWithClaude(tally, args):
    """시작 항목과 /usage 를 나란히 읽는다 — 서로 기다릴 필요가 없다."""
    with ThreadPoolExecutor(max_workers=2) as pool:
        startup = pool.submit(measureStartup, tally, args.cwd, args.context_timeout)
        usageReport = pool.submit(readUsageReport, args.cwd, args.context_timeout)

        return startup.result(), usageReport.result()


def main():
    args = parseArgs()
    since = time.time() - args.days * 86400 if args.days > 0 else None
    results = readAll(listTranscripts(args.projects, since))
    transcripts = [result for result in results if result is not None]
    # 같은 응답이 두 곳에 있으면 먼저 시작한 본 세션의 것으로 센다 (정렬은 안정적이라 수정 시각 순서가 남는다).
    transcripts.sort(key=lambda item: item["kind"] == "subagent")
    tally = tallyTranscripts(transcripts, since)
    hasRecords = tally.total > 0
    days = sorted(tally.rows("day", ("date",)), key=lambda row: row["date"])

    if hasRecords:
        startup, usageReport = measureWithClaude(tally, args)
    else:
        startup = unavailableStartup("견줄 사용 기록 없음")
        usageReport = unavailableUsageReport("견줄 사용 기록 없음")

    print(json.dumps({
        "enabled": True,
        "status": "ok" if hasRecords else "no-records",
        "windowDays": args.days or None,
        "scannedFiles": len(transcripts),
        "skippedFiles": len(results) - len(transcripts),
        "brokenLines": sum(transcript["brokenLines"] for transcript in transcripts),
        "requests": tally.requests,
        "weightedTokens": round(tally.total),
        **buildWeightFields(tally),
        "kinds": buildKindRows(tally) if hasRecords else [],
        "components": buildComponentRows(tally) if hasRecords else [],
        "compactions": buildCompactionRows(tally),
        "contextSizes": tally.rows("context", ("kind", "bucket")),
        "models": tally.rows("model", ("kind", "model")),
        "agents": buildAgentRows(tally),
        "days": days,
        "topDaySharePercent": max((row["sharePercent"] for row in days), default=None),
        "sharePerThousandStartTokens": {
            "all": round(sharePerThousand(tally), 3),
            **{kind: round(sharePerThousand(tally, kind=kind), 3) for kind in KINDS},
        } if hasRecords else None,
        "startup": startup,
        "usageReport": usageReport,
    }, ensure_ascii=False))


if __name__ == "__main__":
    main()
