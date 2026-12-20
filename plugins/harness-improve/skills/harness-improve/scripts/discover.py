#!/usr/bin/env python3
"""harness-improve 대상 수집 — 표준 Claude 경로 · workspace_dirs · marketplace_repo · repo worktree 를 JSON 으로 낸다.

사용법:
  discover.py [--scope device | --scope repo [PATH]] [--scan DIR] [--json]

- --scope device (기본): 표준 Claude 경로 (~/.claude/{skills,plugins,rules,agents,commands,settings.json}),
  ~/.claude.json 의 MCP 이름, 설정 workspace_dirs, marketplace_repo 와 --scan 경로를 수집한다.
- --scope repo [PATH]: 쓰기 범위를 지정 저장소 (없으면 cwd) 로 제한하고 ~/.claude/projects · settings.json 은
  읽기 전용 참고로만 낸다.
- --scan DIR: 이번 실행에만 workspace_dirs 처럼 포함한다. 설정에 등록하지 않는다.
- 탐색 깊이 4, 제외 이름: .git .bares node_modules archive .venv dist build
- worktree 는 git common dir 를 realpath 로 정규화해 repo 단위로 합친다. 대표는 cwd · 지정 repo →
  기본 브랜치 worktree → 최신 mtime 순이다. mtime 캐시는 두지 않는다.
"""
import argparse
import datetime
import json
import os
import subprocess
import sys
from pathlib import Path

EXCLUDED_DIR_NAMES = {".git", ".bares", "node_modules", "archive", ".venv", "dist", "build"}
MAX_SCAN_DEPTH = 4
VALID_MARKETPLACE_EDITS = ("allow", "local-only", "ask")
CLAUDE_STANDARD_ENTRIES = ("skills", "plugins", "rules", "agents", "commands")


class ConfigError(Exception):
    pass


def expandHome(value):
    if value == "~":
        return str(Path.home())

    if value.startswith("~/"):
        return os.path.join(str(Path.home()), value[2:])

    return value


def configFilePath():
    override = os.environ.get("HARNESS_REBUILD_CONFIG")

    if override:
        return Path(os.path.expanduser(override))

    xdg = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")

    return Path(xdg) / "claude" / "harness-rebuild.json"


def loadConfig():
    path = configFilePath()
    raw = {"path": str(path), "marketplace_edits": "ask", "marketplace_repo": None, "workspace_dirs": []}

    if not path.exists():
        return raw

    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ConfigError(f"설정 파일을 JSON 객체로 읽지 못했습니다: {path} ({error})")

    if not isinstance(data, dict):
        raise ConfigError(f"설정 파일이 JSON 객체가 아닙니다: {path}")

    edits = data.get("marketplace_edits", "ask")

    if edits not in VALID_MARKETPLACE_EDITS:
        raise ConfigError(
            f"marketplace_edits 값이 올바르지 않습니다: {edits!r} — allow | local-only | ask 중 하나여야 합니다 ({path})"
        )

    raw["marketplace_edits"] = edits

    repo = data.get("marketplace_repo")

    if repo is not None and not isinstance(repo, str):
        raise ConfigError(f"marketplace_repo 는 경로 문자열이어야 합니다: {repo!r} ({path})")

    if isinstance(repo, str) and repo.strip():
        raw["marketplace_repo"] = expandHome(repo)

    workspace_dirs = data.get("workspace_dirs", [])

    if isinstance(workspace_dirs, list):
        raw["workspace_dirs"] = [expandHome(value) for value in workspace_dirs if isinstance(value, str) and value]

    return raw


def realPath(path):
    return os.path.realpath(str(path))


def runGit(cwd, args):
    try:
        completed = subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True)
    except OSError:
        return None

    if completed.returncode != 0:
        return None

    return completed.stdout


def gitTopLevel(path):
    target = Path(path)

    if not target.exists():
        return None

    if target.is_file():
        target = target.parent

    output = runGit(target, ["rev-parse", "--show-toplevel"])

    if output is None or not output.strip():
        return None

    return realPath(output.strip())


def currentBranch(repoPath):
    output = runGit(repoPath, ["branch", "--show-current"])

    if output is None:
        return None

    branch = output.strip()

    return branch or None


def listWorktrees(repoPath):
    output = runGit(repoPath, ["worktree", "list", "--porcelain"])
    worktrees = []

    if output is None:
        return [{"path": realPath(repoPath), "branch": currentBranch(repoPath), "bare": False}]

    current = {}

    for line in output.splitlines():
        if not line.strip():
            if current.get("path"):
                worktrees.append(current)

            current = {}
            continue

        key, _, value = line.partition(" ")

        if key == "worktree":
            current["path"] = realPath(value)
        elif key == "branch":
            current["branch"] = value[len("refs/heads/"):] if value.startswith("refs/heads/") else value
        elif key == "bare":
            current["bare"] = True
        elif key == "detached":
            current["branch"] = None

    if current.get("path"):
        worktrees.append(current)

    if not worktrees:
        worktrees.append({"path": realPath(repoPath), "branch": currentBranch(repoPath), "bare": False})

    deduped = {}

    for worktree in worktrees:
        worktree.setdefault("branch", None)
        worktree.setdefault("bare", False)
        deduped[worktree["path"]] = worktree

    return [deduped[key] for key in sorted(deduped)]


def defaultBranchName(worktrees, repoPath=None):
    if repoPath:
        output = runGit(repoPath, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"])

        if output and output.strip().startswith("refs/remotes/origin/"):
            return output.strip()[len("refs/remotes/origin/"):]

    branchNames = {worktree.get("branch") for worktree in worktrees if worktree.get("branch")}

    for name in ("main", "master"):
        if name in branchNames:
            return name

    return None


def directoryMtime(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0.0


def chooseRepresentative(worktrees, preferredTop, defaultBranch):
    candidates = [worktree for worktree in worktrees if not worktree.get("bare")]

    if not candidates:
        candidates = worktrees

    if not candidates:
        return None

    if preferredTop:
        preferred = realPath(preferredTop)

        for worktree in candidates:
            if realPath(worktree["path"]) == preferred:
                return worktree["path"]

    if defaultBranch:
        for worktree in candidates:
            if worktree.get("branch") == defaultBranch:
                return worktree["path"]

    newest = max(candidates, key=lambda worktree: (directoryMtime(worktree["path"]), worktree["path"]))

    return newest["path"]


def mergeWorktreeList(existing, incoming):
    byPath = {worktree["path"]: worktree for worktree in existing}

    for worktree in incoming:
        byPath[worktree["path"]] = worktree

    return [byPath[path] for path in sorted(byPath)]


def registerRepo(seedPath, repoGroups):
    seedTop = gitTopLevel(seedPath)

    if seedTop is None:
        if not Path(seedPath).exists():
            return

        seedTop = realPath(seedPath)
        commonDir = None
        key = f"path:{seedTop}"
        worktrees = [{"path": seedTop, "branch": None, "bare": False}]
    else:
        commonOutput = runGit(seedTop, ["rev-parse", "--path-format=absolute", "--git-common-dir"])

        if commonOutput is None or not commonOutput.strip():
            commonDir = None
            key = f"path:{seedTop}"
            worktrees = [{"path": seedTop, "branch": currentBranch(seedTop), "bare": False}]
        else:
            commonDir = realPath(commonOutput.strip())
            key = commonDir
            worktrees = listWorktrees(seedTop)

    group = repoGroups.get(key)

    if group is None:
        group = {"key": key, "commonDir": commonDir, "worktrees": []}
        repoGroups[key] = group

    group["worktrees"] = mergeWorktreeList(group["worktrees"], worktrees)


def collectClaudeAssets(baseDir, target, sourceLabel, items):
    claudeDir = Path(baseDir) / ".claude"

    if not claudeDir.is_dir():
        return

    skillsDir = claudeDir / "skills"

    if skillsDir.is_dir():
        for child in sorted(skillsDir.iterdir()):
            if child.is_dir() and (child / "SKILL.md").is_file():
                items.append({
                    "target": target,
                    "kind": "skill",
                    "name": child.name,
                    "path": str(child),
                    "source": sourceLabel,
                })

    for kind, dirname in (("rule", "rules"), ("agent", "agents"), ("command", "commands")):
        kindDir = claudeDir / dirname

        if not kindDir.is_dir():
            continue

        for child in sorted(kindDir.iterdir()):
            if child.name.startswith("."):
                continue

            name = child.stem if child.is_file() and child.suffix == ".md" else child.name
            items.append({
                "target": target,
                "kind": kind,
                "name": name,
                "path": str(child),
                "source": sourceLabel,
            })

    settingsFile = claudeDir / "settings.json"

    if settingsFile.is_file():
        items.append({
            "target": target,
            "kind": "settings",
            "name": "settings.json",
            "path": str(settingsFile),
            "source": sourceLabel,
        })


def collectDeviceAssets(claudeDir, items):
    skillsDir = claudeDir / "skills"

    if skillsDir.is_dir():
        for child in sorted(skillsDir.iterdir()):
            if child.is_dir() and (child / "SKILL.md").is_file():
                items.append({
                    "target": "device",
                    "kind": "skill",
                    "name": child.name,
                    "path": str(child),
                    "source": str(skillsDir),
                })

    for kind, dirname in (("rule", "rules"), ("agent", "agents"), ("command", "commands")):
        kindDir = claudeDir / dirname

        if not kindDir.is_dir():
            continue

        for child in sorted(kindDir.iterdir()):
            if child.name.startswith(".") or not child.is_file():
                continue

            name = child.stem if child.suffix == ".md" else child.name
            items.append({
                "target": "device",
                "kind": kind,
                "name": name,
                "path": str(child),
                "source": str(kindDir),
            })

    settingsFile = claudeDir / "settings.json"

    if settingsFile.is_file():
        items.append({
            "target": "device",
            "kind": "settings",
            "name": "settings.json",
            "path": str(settingsFile),
            "source": str(settingsFile),
        })


def scanWorkspaceRoot(rootPath, repoGroups, items, warnings, scanSource):
    root = Path(rootPath)

    if not root.is_dir():
        warnings.append(f"스캔 경로가 없습니다 ({scanSource}): {rootPath}")
        return

    queue = [(root, 0)]

    while queue:
        current, depth = queue.pop(0)

        if (current / ".git").exists():
            registerRepo(current, repoGroups)
            continue

        collectClaudeAssets(current, "workspace", f"workspace:{current}", items)

        if depth >= MAX_SCAN_DEPTH:
            continue

        try:
            children = sorted(current.iterdir())
        except OSError as error:
            warnings.append(f"경로를 읽지 못했습니다: {current} ({error})")
            continue

        for child in children:
            if not child.is_dir() or child.is_symlink():
                continue

            if child.name in EXCLUDED_DIR_NAMES:
                continue

            queue.append((child, depth + 1))


def loadClaudeInfo(claudeDir, claudeJson, items, warnings):
    info = {"dir": str(claudeDir), "paths": {}, "mcpServers": []}

    for name in CLAUDE_STANDARD_ENTRIES:
        entryPath = claudeDir / name
        entry = {"path": str(entryPath), "exists": entryPath.exists()}

        if entryPath.is_dir():
            try:
                entry["entries"] = sorted(child.name for child in entryPath.iterdir() if not child.name.startswith("."))
            except OSError:
                entry["entries"] = []

        info["paths"][name] = entry

    settingsPath = claudeDir / "settings.json"
    info["paths"]["settings.json"] = {"path": str(settingsPath), "exists": settingsPath.is_file()}
    collectDeviceAssets(claudeDir, items)

    if claudeJson.is_file():
        try:
            data = json.loads(claudeJson.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            warnings.append(f"~/.claude.json 을 읽지 못해 MCP 이름을 모으지 못했습니다: {claudeJson}")
            data = {}

        if isinstance(data, dict) and isinstance(data.get("mcpServers"), dict):
            info["mcpServers"] = sorted(data["mcpServers"].keys())

    return info


def resolveMarketplaceRepo(config):
    configured = config.get("marketplace_repo")

    if configured:
        return configured, "config"

    cwd = Path(os.getcwd())
    top = gitTopLevel(cwd) or realPath(cwd)

    if (Path(top) / ".claude-plugin" / "marketplace.json").is_file():
        return top, "cwd"

    return None, None


def isMarketplaceRepo(path, config):
    if (Path(path) / ".claude-plugin" / "marketplace.json").is_file():
        return True

    configured = config.get("marketplace_repo")

    if not configured:
        return False

    configuredTop = gitTopLevel(configured)

    if configuredTop is not None and realPath(configuredTop) == realPath(path):
        return True

    return realPath(configured) == realPath(path)


def buildRepoEntries(repoGroups, preferredTop, config, items):
    repos = []

    for key in sorted(repoGroups):
        group = repoGroups[key]
        worktrees = group["worktrees"]
        candidatePaths = [worktree["path"] for worktree in worktrees if not worktree.get("bare")]
        defaultBranch = defaultBranchName(worktrees, candidatePaths[0] if candidatePaths else None)
        representative = chooseRepresentative(worktrees, preferredTop, defaultBranch)

        if representative is None:
            continue

        target = "cc-marketplace" if isMarketplaceRepo(representative, config) else "repo"
        sourceLabel = f"{target}:{representative}"
        collectClaudeAssets(representative, target, sourceLabel, items)
        repos.append({
            "commonDir": group["commonDir"],
            "target": target,
            "representative": representative,
            "defaultBranch": defaultBranch,
            "worktrees": [worktree["path"] for worktree in worktrees if not worktree.get("bare")],
        })

    return repos


def discoverDevice(config, scanDirs):
    home = Path.home()
    claudeDir = Path(os.environ.get("CLAUDE_CONFIG_DIR") or (home / ".claude"))
    claudeJson = home / ".claude.json"
    items = []
    warnings = []
    repoGroups = {}
    scanRoots = []

    claudeInfo = loadClaudeInfo(claudeDir, claudeJson, items, warnings)

    for directory in config["workspace_dirs"]:
        scanRoots.append({"path": directory, "source": "workspace_dirs"})
        scanWorkspaceRoot(directory, repoGroups, items, warnings, "workspace_dirs")

    for directory in scanDirs:
        expanded = expandHome(directory)
        scanRoots.append({"path": expanded, "source": "scan"})
        scanWorkspaceRoot(expanded, repoGroups, items, warnings, "scan")

    marketplaceRepo, marketplaceSource = resolveMarketplaceRepo(config)

    if marketplaceRepo:
        scanRoots.append({"path": marketplaceRepo, "source": "marketplace_repo"})

        if Path(marketplaceRepo).exists():
            registerRepo(marketplaceRepo, repoGroups)
        else:
            warnings.append(f"marketplace_repo 경로가 없습니다: {marketplaceRepo}")

    cwdTop = gitTopLevel(os.getcwd())
    repos = buildRepoEntries(repoGroups, cwdTop, config, items)

    writeTargets = [{"target": "device", "path": str(claudeDir)}]

    for root in scanRoots:
        if root["source"] != "marketplace_repo" and Path(root["path"]).is_dir():
            writeTargets.append({"target": "workspace", "path": root["path"]})

    for repo in repos:
        writeTargets.append({"target": repo["target"], "path": repo["representative"]})

    dedupedTargets = []
    seenTargets = set()

    for target in writeTargets:
        key = (target["target"], realPath(target["path"]))
        if key in seenTargets:
            continue
        seenTargets.add(key)
        dedupedTargets.append(target)

    marketplaceInfo = {
        "configured": config.get("marketplace_repo"),
        "resolved": marketplaceRepo,
        "source": marketplaceSource,
        "exists": bool(marketplaceRepo and Path(marketplaceRepo).exists()),
    }

    items.sort(key=lambda item: (item["target"], item["kind"], item["name"], item["path"]))

    return {
        "scope": "device",
        "generatedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "home": str(home),
        "config": config,
        "marketplace": marketplaceInfo,
        "claude": claudeInfo,
        "scanRoots": scanRoots,
        "writeTargets": dedupedTargets,
        "repos": repos,
        "items": items,
        "readonly": {},
        "warnings": warnings,
    }


def discoverRepo(config, pathArg, scanDirs):
    rawPath = expandHome(pathArg) if pathArg else os.getcwd()
    targetPath = Path(rawPath)

    if not targetPath.exists():
        raise ConfigError(f"저장소 경로가 없습니다: {targetPath}")

    home = Path.home()
    claudeDir = Path(os.environ.get("CLAUDE_CONFIG_DIR") or (home / ".claude"))
    targetTop = gitTopLevel(targetPath) or realPath(targetPath)
    preferredTop = gitTopLevel(targetPath)
    repoGroups = {}
    items = []
    warnings = []

    if scanDirs:
        warnings.append("--scope repo 에서는 --scan 을 무시합니다 — 쓰기 범위는 지정 저장소 하나입니다.")

    registerRepo(targetTop, repoGroups)
    repos = buildRepoEntries(repoGroups, preferredTop, config, items)
    writeTargets = []

    for repo in repos:
        if realPath(repo["representative"]) == realPath(targetTop) or preferredTop is None:
            writeTargets.append({"target": repo["target"], "path": repo["representative"]})

    if not writeTargets:
        target = "cc-marketplace" if isMarketplaceRepo(targetTop, config) else "repo"
        writeTargets.append({"target": target, "path": targetTop})

    items.sort(key=lambda item: (item["target"], item["kind"], item["name"], item["path"]))
    marketplaceRepo, marketplaceSource = resolveMarketplaceRepo(config)

    return {
        "scope": "repo",
        "generatedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "home": str(home),
        "repo": preferredTop or targetTop,
        "config": config,
        "marketplace": {
            "configured": config.get("marketplace_repo"),
            "resolved": marketplaceRepo,
            "source": marketplaceSource,
        },
        "scanRoots": [],
        "writeTargets": writeTargets,
        "repos": repos,
        "items": items,
        "readonly": {
            "settings": {
                "path": str(claudeDir / "settings.json"),
                "exists": (claudeDir / "settings.json").is_file(),
            },
            "projects": {
                "path": str(claudeDir / "projects"),
                "exists": (claudeDir / "projects").is_dir(),
            },
        },
        "warnings": warnings,
    }


def printSummary(result):
    print(f"scope: {result['scope']}")
    print("쓰기 범위:")

    for target in result["writeTargets"]:
        print(f"  - [{target['target']}] {target['path']}")

    print(f"저장소 {len(result['repos'])}개")

    for repo in result["repos"]:
        print(
            f"  - [{repo['target']}] 대표 {repo['representative']} · worktree {len(repo['worktrees'])}개"
            f" · 기본 브랜치 {repo['defaultBranch'] or '-'}"
        )

    print(f"항목 {len(result['items'])}개")

    for warning in result["warnings"]:
        print(f"  ! {warning}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--scope", choices=("device", "repo"), default="device")
    parser.add_argument("path", nargs="?", help="--scope repo 의 저장소 경로 (없으면 cwd)")
    parser.add_argument("--scan", action="append", default=[], metavar="DIR", help="이번만 포함할 스캔 경로")
    parser.add_argument("--json", action="store_true", help="JSON 으로 출력")
    args = parser.parse_args()

    if args.scope == "device" and args.path:
        parser.error("--scope device 는 위치 경로를 받지 않습니다 (저장소만 보려면 --scope repo [PATH])")

    try:
        config = loadConfig()

        if args.scope == "repo":
            result = discoverRepo(config, args.path, args.scan)
        else:
            result = discoverDevice(config, args.scan)
    except ConfigError as error:
        print(f"오류: {error}", file=sys.stderr)
        sys.exit(2)

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        printSummary(result)


if __name__ == "__main__":
    main()
