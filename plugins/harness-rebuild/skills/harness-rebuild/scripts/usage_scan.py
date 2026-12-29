#!/usr/bin/env python3
"""최근 세션 기록에서 스킬 · 슬래시 명령 사용을 한 번에 센다 (harness-rebuild analyze --usage).

- `${CLAUDE_DIR}/projects/*/*.jsonl` 만 본다. 하위 `subagents/*.jsonl` 은 세지 않는다.
- Skill 도구 호출 (`input.skill`) 은 `invocations` 에, 슬래시 명령 (`<command-name>`) 은
  `slashInvocations` 에 따로 집계한다. 플러그인별로는 Skill 도구 호출 (`skillCalls`) 과
  슬래시 `plugin:name` (slashCalls) · 이름만 (slashBareCalls) 을 나눠 센다.
- 플러그인 메타의 `skills` 에는 스킬 디렉터리 이름과 SKILL.md frontmatter `name` 을 모두 넣는다.
- `hooks/hooks.json` · `commands/*.md` 가 있는 플러그인은 플러그인 메타에 표시해
  플러그인 단위 미사용 후보로 단정하지 않게 한다.
- 집계 (스킬 이름 · 횟수 · 플러그인별 수) 만 출력하고 대화 내용 · 세션 경로는 내보내지 않는다.
"""
import argparse
import json
import os
import re
import sys
import time
from collections import Counter
from pathlib import Path

COMMAND_PATTERN = re.compile(r"<command-name>\s*/?([^<]+?)\s*</command-name>")


def parseArgs():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--projects", required=True)
    parser.add_argument("--days", type=int, default=30)
    parser.add_argument("--max-files", type=int, default=0)
    parser.add_argument("--enabled", action="store_true")
    parser.add_argument("--plugin-meta", default="")
    args = parser.parse_args()

    if args.days < 0:
        parser.error("--days 는 0 이상이어야 합니다")

    if args.max_files < 0:
        parser.error("--max-files 는 0 이상이어야 합니다")

    return args


def loadPluginMeta(filePath):
    if not filePath:
        return []

    try:
        data = json.loads(Path(filePath).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []

    if not isinstance(data, list):
        return []

    plugins = []

    for raw in data:
        if not isinstance(raw, dict):
            continue

        skills = [name for name in raw.get("skills", []) if isinstance(name, str)]
        commands = [name for name in raw.get("commands", []) if isinstance(name, str)]
        pluginId = raw.get("id") or raw.get("plugin") or ""

        if not isinstance(pluginId, str) or not pluginId:
            continue

        plugins.append({
            "plugin": pluginId,
            "name": raw.get("name") if isinstance(raw.get("name"), str) else pluginId.split("@")[0],
            "skills": skills,
            "commands": commands,
            "hasHooks": bool(raw.get("hasHooks")),
        })

    return sorted(plugins, key=lambda item: item["plugin"])


def listSessionFiles(projectsDir, days):
    root = Path(projectsDir)

    if not root.is_dir():
        return []

    since = time.time() - days * 86400 if days > 0 else None
    files = []

    for projectDir in sorted(root.iterdir()):
        if not projectDir.is_dir() or projectDir.name == "subagents":
            continue

        for candidate in sorted(projectDir.glob("*.jsonl")):
            if not candidate.is_file() or "subagents" in candidate.parts:
                continue

            try:
                mtime = candidate.stat().st_mtime
            except OSError:
                continue

            if since is not None and mtime < since:
                continue

            files.append((mtime, str(candidate)))

    files.sort(key=lambda item: (-item[0], item[1]))

    return [path for _, path in files]


def extractSkillCalls(record):
    calls = []
    containers = []

    message = record.get("message")

    if isinstance(message, dict):
        containers.append(message.get("content"))

    containers.append(record.get("content"))

    for content in containers:
        if not isinstance(content, list):
            continue

        for block in content:
            if not isinstance(block, dict):
                continue

            if block.get("type") != "tool_use" or block.get("name") != "Skill":
                continue

            payload = block.get("input")

            if not isinstance(payload, dict):
                continue

            value = payload.get("skill") or payload.get("name")

            if isinstance(value, str) and value:
                calls.append(value)

    return calls


def normalizeCommand(raw):
    command = raw.strip()

    if command.startswith("/"):
        command = command[1:]

    if not command:
        return ""

    return command.split()[0]


def readTranscript(path):
    skills = []
    commands = []

    with open(path, encoding="utf-8", errors="ignore") as handle:
        for line in handle:
            if "<command-name>" in line:
                for match in COMMAND_PATTERN.finditer(line):
                    command = normalizeCommand(match.group(1))

                    if command:
                        commands.append(command)

            if '"Skill"' not in line:
                continue

            try:
                record = json.loads(line)
            except ValueError:
                continue

            if isinstance(record, dict):
                skills.extend(extractSkillCalls(record))

    return skills, commands


def splitInvocation(value):
    if ":" in value:
        prefix, name = value.split(":", 1)

        return prefix, name

    return "", value


def buildPluginStats(pluginMeta):
    return {
        plugin["plugin"]: {
            "plugin": plugin["plugin"],
            "skillCalls": 0,
            "slashCalls": 0,
            "slashBareCalls": 0,
            "sessionCount": 0,
            "hasHooks": plugin["hasHooks"],
            "commands": sorted(plugin["commands"]),
        }
        for plugin in pluginMeta
    }


def countSession(pluginMeta, pluginStats, skillEvents, commandEvents):
    usedPlugins = set()

    for value in skillEvents:
        prefix, name = splitInvocation(value)

        for plugin in pluginMeta:
            if prefix:
                if prefix == plugin["name"] or prefix == plugin["plugin"]:
                    pluginStats[plugin["plugin"]]["skillCalls"] += 1
                    usedPlugins.add(plugin["plugin"])
            elif name in plugin["skills"]:
                pluginStats[plugin["plugin"]]["skillCalls"] += 1
                usedPlugins.add(plugin["plugin"])

    for value in commandEvents:
        prefix, name = splitInvocation(value)

        for plugin in pluginMeta:
            if prefix:
                if prefix == plugin["name"] or prefix == plugin["plugin"]:
                    pluginStats[plugin["plugin"]]["slashCalls"] += 1
                    usedPlugins.add(plugin["plugin"])
            elif name in plugin["commands"] or name in plugin["skills"]:
                pluginStats[plugin["plugin"]]["slashBareCalls"] += 1
                usedPlugins.add(plugin["plugin"])

    for pluginId in usedPlugins:
        pluginStats[pluginId]["sessionCount"] += 1


def emptySkeleton(args, pluginMeta, enabled):
    return {
        "enabled": enabled,
        "status": "disabled",
        "scannedFiles": 0,
        "skippedFiles": 0,
        "totalFiles": 0,
        "selectedFiles": 0,
        "capped": False,
        "windowDays": args.days if args.days > 0 else None,
        "maxFiles": args.max_files or None,
        "invocations": [],
        "slashInvocations": [],
        "plugins": [buildPluginStats(pluginMeta)[plugin["plugin"]] for plugin in pluginMeta],
    }


def main():
    args = parseArgs()
    pluginMeta = loadPluginMeta(args.plugin_meta)

    if not args.enabled:
        print(json.dumps(emptySkeleton(args, pluginMeta, False), ensure_ascii=False))
        return

    files = listSessionFiles(args.projects, args.days)
    totalFiles = len(files)
    capped = args.max_files > 0 and totalFiles > args.max_files
    selectedFiles = files[:args.max_files] if args.max_files > 0 else files
    invocationCounts = Counter()
    slashCounts = Counter()
    pluginStats = buildPluginStats(pluginMeta)
    scannedFiles = 0
    skippedFiles = 0

    for path in selectedFiles:
        try:
            skills, commands = readTranscript(path)
        except OSError:
            skippedFiles += 1
            continue

        scannedFiles += 1
        invocationCounts.update(skills)
        slashCounts.update(commands)
        countSession(pluginMeta, pluginStats, skills, commands)

    if scannedFiles == 0:
        status = "no-records"
    else:
        status = "ok"

    invocations = [
        {"skill": skill, "calls": calls}
        for skill, calls in sorted(invocationCounts.items(), key=lambda item: (-item[1], item[0]))
    ]
    slashInvocations = [
        {"command": command, "calls": calls}
        for command, calls in sorted(slashCounts.items(), key=lambda item: (-item[1], item[0]))
    ]

    result = {
        "enabled": True,
        "status": status,
        "scannedFiles": scannedFiles,
        "skippedFiles": skippedFiles,
        "totalFiles": totalFiles,
        "selectedFiles": len(selectedFiles),
        "capped": capped,
        "windowDays": args.days if args.days > 0 else None,
        "maxFiles": args.max_files or None,
        "invocations": invocations,
        "slashInvocations": slashInvocations,
        "plugins": [pluginStats[plugin["plugin"]] for plugin in pluginMeta],
    }
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
