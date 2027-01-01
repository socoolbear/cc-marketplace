#!/usr/bin/env python3
"""일이 끝난 하위 세션을 사용자가 완료 안내를 본 뒤 조용해지면 닫는다 — 예약 · 풀기 · 목록. 확실하지 않으면 닫지 않는다.

usage: close-session.py schedule --session ID (--worktree PATH... | --no-worktree) [--override-keep]
       close-session.py cancel (--session ID | --all) [--keep | --override-keep] [--reason TEXT]
       close-session.py list [--all]

- schedule: 부모 세션이 부른다. 떼어 낸 일꾼이 아래를 모두 채울 때까지 지켜보다 그 세션만 닫는다 (pane 도). 같은 세션에 다시 걸면 앞 예약을 바꾼다.
  · 대상이 안내를 받는 메인 ($CHILD_SESSION_MAIN, 없으면 부른 세션) 의 하위 세션이다 (프로세스 환경 변수 CHILD_SESSION_DEPTH · CHILD_SESSION_MAIN)
  · 사용자가 안내를 봤다 — 메인이 예약 뒤 한 번 답을 마쳤고 (idle), 그 뒤에 입력이 왔다. 상태 파일의 promptedAt 을 본다.
    세션끼리의 메시지 · 백그라운드 알림에는 바뀌지 않지만 실행 인자로 준 첫 지시에는 바뀌므로, 세션이 뜬 직후의 값은 세지 않는다
  · 그 입력과 대상의 마지막 상태 변화 (statusUpdatedAt) 뒤로 QUIET_SECONDS 가 지났고, 그동안 그 pane 을 띄워 두고 키를 친 사람이 없다
  · 대상이 idle 이고, 팀원 · 살아 있는 하위 세션이 없고, --worktree 로 준 작업 폴더에 커밋 안 한 변경이 없다
  못 채우면 계속 기다리고, 사용자가 안내를 본 뒤 깨어 있던 시간이 LIMIT_SECONDS 를 넘으면 닫지 않고 남긴다. 안내를 보지 않은 채로는 UNSEEN_LIMIT_SECONDS 까지.
- 대상이 사라지면 예약을 끝낸다 — 손으로 다시 연 세션을 옛 예약이 닫지 않게. restart-sessions 가 다시 연 것 (plan.json 의 newPid) 만 따라간다.
- 장비가 잠들었다 깨면 조용한 시간을 처음부터 다시 센다.
- cancel: 예약을 푼다. --session 이 없고 --all 도 없으면 부른 세션 자신의 예약을 푼다.
  --keep: 사용자가 남겨 두라고 함 — 적어 두고, 뒤에 schedule 이 와도 --override-keep (사용자가 이제 닫으라고 함) 없이는 걸지 않는다.
  --override-keep: 예약 없이 바로 닫기 전에 그 기록을 지운다 — 나중에 다시 열었을 때 예약이 거절되지 않게.
- list: 부른 세션이 안내를 받은 예약과 그 결과 (--all 이면 모두). 일꾼이 죽은 예약 (재부팅 등) 과 깨진 기록도 드러낸다.

세션 찾기 · 확인 · 닫기는 restart-sessions 의 restart.py 것을 쓴다. 기록: 상태 폴더의 closing/<세션 ID>/ (reservation.json · keep.json · target.json · log).
닫는 것은 세션뿐이다 — 브랜치 · worktree · 파일은 건드리지 않는다. Herdr 는 claude 만 끝내고 터미널은 남긴다.
종료코드: 0 됨 · 2 인자 오류 · 3 예약하지 못함 (이유 출력)
"""
import argparse
import contextlib
import fcntl
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
import time
import uuid
from datetime import datetime
from pathlib import Path

RESTART_SCRIPT = Path(__file__).resolve().parents[2] / "restart-sessions" / "scripts" / "restart.py"
spec = importlib.util.spec_from_file_location("restart", RESTART_SCRIPT)
restart = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restart)

CLOSING_ROOT = restart.STATE_ROOT / "closing"
QUIET_SECONDS = 1800
LIMIT_SECONDS = 86400
UNSEEN_LIMIT_SECONDS = 7 * 86400
POLL_SECONDS = 5
# 한 번 도는 데 확인 간격보다 이만큼 더 걸렸으면 장비가 잠들었다 깬 것으로 본다
SLEEP_GAP_SECONDS = 60
# 세션이 뜬 뒤 이 안에 온 입력은 실행 인자로 준 첫 지시 · 이어가기 지시로 본다
STARTUP_SECONDS = 30
EXIT_STOPPED = 3
SESSION_ID = re.compile(r"^[A-Za-z0-9-]+$")
STATE_LABELS = {"waiting": "닫기 예약됨", "closing": "닫는 중", "closed": "닫힘", "kept": "닫지 않고 남김", "cancelled": "예약 풀림",
                "ended": "예약 끝남 — 대상이 바뀌거나 사라짐"}
RECORD_KEYS = {"sessionId", "token", "name", "cwd", "pid", "worktrees", "noticeName", "quietSeconds", "limitSeconds", "pollSeconds", "scheduledAt", "state"}


def reservationPath(sessionId):
    return CLOSING_ROOT / sessionId / "reservation.json"


def keepPath(sessionId):
    return CLOSING_ROOT / sessionId / "keep.json"


def readReservation(path):
    """예약 기록. 없거나 깨졌으면 None."""
    record = restart.readJson(path)

    if not isinstance(record, dict) or not RECORD_KEYS <= record.keys():
        return None

    return record if record["state"] in STATE_LABELS else None


@contextlib.contextmanager
def lockReservations():
    """예약 기록을 읽고 고치는 동안 잡는 잠금 — 일꾼이 닫기 시작하는 것과 풀기가 엇갈리지 않게."""
    CLOSING_ROOT.mkdir(parents=True, exist_ok=True)

    with open(CLOSING_ROOT / "lock", "w") as lockFile:
        fcntl.flock(lockFile, fcntl.LOCK_EX)
        yield


def updateWaiting(sessionId, token, changes):
    """기다리는 중인 그 예약 (token 이 None 이면 아무 예약) 만 고친다. 이미 풀렸거나 · 바뀌었거나 · 끝났거나 · 깨졌으면 None."""
    path = reservationPath(sessionId)

    with lockReservations():
        reservation = readReservation(path)
        isWaiting = bool(reservation) and reservation["state"] == "waiting"

        if not isWaiting or token not in (None, reservation["token"]):
            return None

        reservation.update(changes)
        restart.savePlan(path, reservation)

    return reservation


def finish(reservation, state, reason):
    """일꾼이 닫기 시작한 (closing) 예약의 결과를 적는다."""
    reservation.update({"state": state, "reason": reason, "finishedAt": time.time()})

    with lockReservations():
        restart.savePlan(reservationPath(reservation["sessionId"]), reservation)


def listLiveSessions():
    readInfos = [restart.readSessionFile(path.stem) for path in restart.SESSIONS_DIR.glob("*.json")]

    return [info for info in readInfos if info and info.get("kind") == "interactive" and restart.isAlive(info.get("pid", 0))]


def findNoticeSession(reservation):
    """완료 안내를 받는 메인 — 세션 ID 로, /clear 로 ID 가 바뀌었으면 이름으로 (같은 이름이 여럿이면 알 수 없음)."""
    sessions = listLiveSessions()
    sameId = [info for info in sessions if info["sessionId"] == reservation.get("noticeSessionId")]
    found = sameId or [info for info in sessions if info.get("name") == reservation["noticeName"]]

    return found[0] if len(found) == 1 else {}


def readNotice(reservation):
    """사용자가 완료 안내를 봤는지 — 안내한 답이 끝난 시각 (answeredAt) 과 그 뒤 첫 입력 시각 (noticedAt). 일하는 중에 친 입력은 세지 않는다."""
    if reservation.get("noticedAt"):
        return {}

    answeredAt = reservation.get("answeredAt")
    main = findNoticeSession(reservation)

    if not answeredAt:
        statusAt = (main.get("statusUpdatedAt") or 0) / 1000
        hasAnswered = main.get("status") == "idle" and statusAt > reservation["scheduledAt"]

        return {"answeredAt": statusAt} if hasAnswered else {}

    promptedAt = (main.get("promptedAt") or 0) / 1000
    startedAt = (main.get("startedAt") or time.time() * 1000) / 1000
    isTyped = promptedAt > max(answeredAt, startedAt + STARTUP_SECONDS)

    return {"noticedAt": promptedAt} if isTyped else {}


def readLineage(pid):
    """프로세스 환경 변수의 세션 구조 (깊이, 메인 이름) — child-session spawn.sh 가 넘긴다. 읽지 못하면 None."""
    procArgs = restart.readProcArgs(pid)
    depth = procArgs[1].get("CHILD_SESSION_DEPTH", "0") if procArgs else ""

    return (int(depth), procArgs[1].get("CHILD_SESSION_MAIN")) if depth.isdigit() else None


def isChildOf(pid, mainName):
    depth, main = readLineage(pid) or (0, None)

    return depth >= 1 and main == mainName


def hasLiveChild(info):
    """이 세션이 띄운 세션이 살아 있는지. 이름만 겹치는 형제 (m-a 와 m-a-b) 는 깊이로 가리고, 깊이를 읽지 못하면 있다고 본다."""
    for other in listLiveSessions():
        if not restart.isDescendantName(other.get("name") or "", info.get("name") or ""):
            continue

        lineage = readLineage(other["pid"])

        if not lineage or lineage[0] >= 2:
            return True

    return False


def findRestart(reservation):
    """대상을 닫았다 다시 연 restart-sessions 실행의 그 대상 기록. 없으면 None."""
    for path in sorted(restart.STATE_ROOT.glob("restart-*/plan.json"), reverse=True):
        for target in (restart.readJson(path) or {}).get("targets", []):
            if target.get("sessionId") == reservation["sessionId"] and target.get("pid") == reservation["pid"]:
                return target

    return None


def findTarget(reservation):
    """(대상의 상태 파일 내용, 예약을 끝낼 사유). 둘 다 None 이면 지금은 확인할 수 없어 기다린다."""
    pid = reservation["pid"]
    info = restart.readSessionFile(pid)

    if restart.isAlive(pid) and not info:
        return None, None

    if restart.isAlive(pid) and info.get("sessionId") == reservation["sessionId"]:
        return info, None

    restarted = findRestart(reservation) or {}

    if restarted.get("state") == "closing":
        return None, None

    if restarted.get("state") != "reopened":
        return None, "세션이 끝났거나 다른 대화로 바뀜"

    reservation["pid"] = restarted["newPid"]

    return None, None


def findBlocker(reservation, info, quietFrom):
    """지금 닫지 않는 사유. 닫아도 되면 None."""
    if not info:
        return "세션 상태를 확인할 수 없음"

    if not reservation.get("noticedAt"):
        return f"사용자가 완료 안내를 보고 {reservation['noticeName']} 에 입력하길 기다림"

    isQuiet = restart.isQuiet(info, reservation["quietSeconds"]) and time.time() - quietFrom >= reservation["quietSeconds"]

    if info.get("status") == "idle" and not isQuiet:
        return "조용한 시간이 아직 모자람"

    if hasLiveChild(info):
        return "하위 세션이 남아 있음"

    return restart.findCloseBlocker(info, reservation["worktrees"])


def findSeat(reservation, info):
    """(자리, 닫지 않는 사유). 대상이 아직 이 메인의 하위 세션이고, 그 pane · 터미널에 있고, 보고 있는 사람이 없는지 본다."""
    procArgs = restart.readProcArgs(info["pid"])
    place = restart.locateSession(info, procArgs[1], restart.listTmuxPanes()) if procArgs else None

    if not place:
        return None, "세션의 자리 (pane · 터미널) 를 확인할 수 없음"

    if not isChildOf(info["pid"], reservation["noticeName"]):
        return None, f"{reservation['noticeName']} 의 하위 세션인지 확인할 수 없음"

    return place, restart.findWatcherBlocker(place["pane"], reservation["quietSeconds"]) if place["kind"] == "tmux" else None


def closeSession(reservation, info):
    """조건을 다 채운 세션을 닫는다. 그 사이 바뀐 것이 있으면 그 사유, 닫기를 마쳤거나 예약이 풀렸으면 None."""
    place, reason = findSeat(reservation, info)

    if reason:
        return reason

    if restart.readSessionFile(info["pid"]) != info:
        return "닫기 직전에 세션 상태가 바뀜"

    claimed = updateWaiting(reservation["sessionId"], reservation["token"], {"state": "closing"})

    if not claimed:
        return None

    target = {"pid": info["pid"], "name": reservation["name"], "sessionId": info["sessionId"], "recordName": restart.recordNameOf(info),
              "place": place, "seat": {"kind": "pane"}, "state": "pending"}
    planPath = reservationPath(reservation["sessionId"]).with_name("target.json")
    restart.closeTarget(target, planPath, {"name": target["name"], "targets": [target]})

    if target["state"] == "closed":
        finish(claimed, "closed", target.get("shell", ""))
    else:
        finish(claimed, "kept", target["state"])

    return None


def findLimit(reservation, awakeSeconds):
    """기다리기를 그만둘 사유. 아직이면 None."""
    if awakeSeconds > reservation["limitSeconds"]:
        return "상한을 넘김"

    if not reservation.get("noticedAt") and time.time() > reservation["scheduledAt"] + UNSEEN_LIMIT_SECONDS:
        return "사용자가 안내를 보지 않은 채 상한을 넘김"

    return None


def watch(sessionId, token):
    """일꾼 — 조건을 채우면 닫고, 예약이 풀리거나 바뀌거나 대상이 사라지거나 상한을 넘으면 끝낸다."""
    quietFrom = 0
    awakeSeconds = 0  # 사용자가 안내를 본 뒤 깨어 있던 시간
    lastReason = None
    lastTick = time.time()

    while True:
        tick = time.time()
        elapsed = tick - lastTick
        lastTick = tick
        reservation = updateWaiting(sessionId, token, {"workerPid": os.getpid()})

        if not reservation:
            return

        if elapsed > reservation["pollSeconds"] + SLEEP_GAP_SECONDS:
            quietFrom = tick
            restart.log("장비가 잠들었다 깸 — 조용한 시간을 다시 셈")
        elif reservation.get("noticedAt"):
            awakeSeconds += elapsed

        reservation.update(readNotice(reservation))
        info, ending = findTarget(reservation)
        limit = findLimit(reservation, awakeSeconds)

        if ending or limit:
            finished = {"state": "ended", "reason": ending} if ending else {"state": "kept", "reason": f"{limit} — {lastReason}"}
            updateWaiting(sessionId, token, {**finished, "finishedAt": time.time()})
            return

        reason = findBlocker(reservation, info, max(quietFrom, reservation.get("noticedAt") or 0))

        if not reason and time.time() - tick > SLEEP_GAP_SECONDS:
            reason = "확인하는 동안 장비가 잠듦"

        reason = reason or closeSession(reservation, info)

        if reason and reason != lastReason:
            restart.log(reason)

        lastReason = reason
        updateWaiting(sessionId, token, {"reason": reason, **{key: reservation.get(key) for key in ("pid", "answeredAt", "noticedAt")}})
        time.sleep(reservation["pollSeconds"])


def startWatcher(reservation):
    """부른 세션이 닫혀도 남게 새 프로세스 세션으로 떼어 낸다. 지켜보는 동안 작업 폴더를 잡지 않게 / 에서 돈다."""
    with open(reservationPath(reservation["sessionId"]).with_name("log"), "a") as logFile:
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "watch", reservation["sessionId"], reservation["token"]],
                         stdin=subprocess.DEVNULL, stdout=logFile, stderr=subprocess.STDOUT, start_new_session=True, cwd="/")


def describeReopen(reservation):
    """다시 여는 명령 — 손으로 열어도 하위 세션으로 인정되게 세션 구조 환경 변수를 함께 준다."""
    lineage = "".join(f"{name}={shlex.quote(value)} " for name, value in reservation.get("lineage", {}).items())

    return f"cd {shlex.quote(reservation['cwd'])} && {lineage}claude --resume {reservation['sessionId']}"


def readLineageEnv(pid):
    procArgs = restart.readProcArgs(pid)
    env = procArgs[1] if procArgs else {}

    return {name: value for name, value in env.items() if name.startswith("CHILD_SESSION_")}


def readCaller():
    ownPid = restart.findOwnClaudePid()

    return (restart.readSessionFile(ownPid) if ownPid else None) or {}


def saveKeep(sessionId, reason):
    """사용자가 남겨 두라고 한 세션으로 적는다 — 예약이 없어도 적는다."""
    with lockReservations():
        keepPath(sessionId).parent.mkdir(exist_ok=True)
        restart.savePlan(keepPath(sessionId), {"reason": reason, "keptAt": time.time()})

    print("사용자가 남겨 두라고 한 세션으로 적었습니다")


def clearKeep(sessionId):
    with lockReservations():
        keepPath(sessionId).unlink(missing_ok=True)


def saveReservation(reservation, overridesKeep):
    """예약을 적는다. 사용자가 남겨 두라고 한 세션이면 적지 않고 False."""
    sessionId = reservation["sessionId"]

    with lockReservations():
        if keepPath(sessionId).exists() and not overridesKeep:
            return False

        if overridesKeep and keepPath(sessionId).exists():
            keepPath(sessionId).unlink()

        reservationPath(sessionId).parent.mkdir(exist_ok=True)
        restart.savePlan(reservationPath(sessionId), reservation)

    return True


def schedule(args):
    if bool(args.worktree) == args.no_worktree:
        print("그 세션이 고친 작업 폴더를 --worktree <경로> 로 모두 주거나, 없으면 --no-worktree 를 주세요", file=sys.stderr)
        return 2

    if not SESSION_ID.match(args.session):
        print(f"세션 ID 꼴이 아닙니다: {args.session}", file=sys.stderr)
        return 2

    caller = readCaller()
    noticeName = os.environ.get("CHILD_SESSION_MAIN") or caller.get("name")
    info = restart.findReopened(args.session, None)

    if not info:
        print(f"예약하지 않음 — 세션이 떠 있지 않습니다: {args.session}")
        return EXIT_STOPPED

    if args.session == caller.get("sessionId"):
        print("예약하지 않음 — 자기 세션입니다. 하위 세션은 부모에게 [확인 끝] 을, 메인은 restart.py --close --forget 을 씁니다")
        return EXIT_STOPPED

    if not noticeName or not isChildOf(info["pid"], noticeName):
        print(f"예약하지 않음 — {info.get('name')} 이 {noticeName or '이름을 모르는 세션'} 의 하위 세션인지 확인할 수 없습니다")
        return EXIT_STOPPED

    notice = caller if caller.get("name") == noticeName else findNoticeSession({"noticeName": noticeName})
    reservation = {
        "sessionId": args.session, "token": uuid.uuid4().hex, "name": info.get("name") or args.session[:8], "cwd": info["cwd"],
        "pid": info["pid"], "worktrees": [os.path.abspath(worktree) for worktree in args.worktree],
        "noticeName": noticeName, "noticeSessionId": notice.get("sessionId"), "lineage": readLineageEnv(info["pid"]),
        "quietSeconds": args.quiet_seconds, "limitSeconds": args.limit_seconds, "pollSeconds": args.poll_seconds,
        "scheduledAt": time.time(), "state": "waiting", "reason": None,
    }

    if not saveReservation(reservation, args.override_keep):
        print(f"예약하지 않음 — 사용자가 남겨 두라고 한 세션입니다: {reservation['name']}")
        print("  사용자가 이 세션을 닫으라고 직접 말했을 때만 --override-keep 을 쓴다 (\"확인\" 같은 짧은 답은 허락이 아니다)")
        return EXIT_STOPPED

    startWatcher(reservation)
    print(f"닫기 예약: {reservation['name']} — {noticeName} 에 다음 입력이 온 뒤 {reservation['quietSeconds'] // 60}분 동안 조용하면 닫음")
    print(f"  남기기: cancel --keep --session {args.session}")
    print(f"  닫힌 뒤 다시 열기: {describeReopen(reservation)}")

    return 0


def listReservations():
    readRecords = [readReservation(path) for path in CLOSING_ROOT.glob("*/reservation.json")]

    return sorted((record for record in readRecords if record), key=lambda record: record["scheduledAt"])


def cancel(args):
    sessionId = args.session or os.environ.get("CLAUDE_CODE_SESSION_ID") or ""

    if args.all and (args.keep or args.override_keep):
        print("--keep · --override-keep 은 세션 하나에 씁니다 (--all 과 함께 쓰지 않음)", file=sys.stderr)
        return 2

    if not args.all and not SESSION_ID.match(sessionId):
        print(f"세션 ID 꼴이 아닙니다: {sessionId or '없음'}", file=sys.stderr)
        return 2

    if args.keep:
        saveKeep(sessionId, args.reason)

    if args.override_keep:
        clearKeep(sessionId)

    sessionIds = [record["sessionId"] for record in listReservations()] if args.all else [sessionId]
    changes = {"state": "cancelled", "reason": args.reason, "finishedAt": time.time()}
    cancelled = [record["name"] for record in (updateWaiting(other, None, changes) for other in sessionIds) if record]
    print(f"예약을 풀었습니다: {', '.join(cancelled)}" if cancelled else "풀 예약이 없습니다")

    return 0


def describeReservation(record):
    label = STATE_LABELS[record["state"]]

    if record["state"] in ("waiting", "closing") and not restart.isAlive(record.get("workerPid") or os.getpid()):
        label = "예약이 끊김 (지켜보던 프로세스가 끝남) — 닫으려면 다시 예약"

    when = datetime.fromtimestamp(record.get("finishedAt") or record["scheduledAt"])
    reason = f" · {record['reason']}" if record.get("reason") else ""

    return f"{when:%m-%d %H:%M} {record['name']}: {label}{reason} · 다시 열기: {describeReopen(record)}"


def listOwn(args):
    ownName = os.environ.get("CHILD_SESSION_MAIN") or readCaller().get("name")
    records = [record for record in listReservations() if args.all or record["noticeName"] == ownName]
    brokenPaths = [path for path in sorted(CLOSING_ROOT.glob("*/reservation.json")) if not readReservation(path)]

    if not records and not brokenPaths:
        print("닫기 예약이 없습니다")

    for path in brokenPaths:
        print(f"기록이 깨져 닫지 않음 — 닫으려면 다시 예약: {path}")

    for record in records:
        print(describeReservation(record))

    return 0


def parseArgs():
    parser = argparse.ArgumentParser(description="일이 끝난 하위 세션을 조용해지면 닫는다")
    commands = parser.add_subparsers(dest="command", required=True)
    scheduling = commands.add_parser("schedule", help="닫기를 예약")
    scheduling.add_argument("--session", required=True, metavar="ID")
    scheduling.add_argument("--worktree", action="append", default=[], metavar="PATH", help="커밋 안 한 변경이 없는지 볼 작업 폴더 (여러 번)")
    scheduling.add_argument("--no-worktree", action="store_true", help="볼 작업 폴더가 없음")
    scheduling.add_argument("--override-keep", action="store_true", help="남겨 두라고 한 세션을 사용자가 이제 닫으라고 함")
    scheduling.add_argument("--quiet-seconds", type=int, default=QUIET_SECONDS, help=argparse.SUPPRESS)
    scheduling.add_argument("--limit-seconds", type=int, default=LIMIT_SECONDS, help=argparse.SUPPRESS)
    scheduling.add_argument("--poll-seconds", type=float, default=POLL_SECONDS, help=argparse.SUPPRESS)
    cancelling = commands.add_parser("cancel", help="예약을 풂")
    cancelling.add_argument("--session", metavar="ID", help="주지 않으면 부른 세션 자신")
    cancelling.add_argument("--all", action="store_true", help="이 장비의 예약 모두")
    keeping = cancelling.add_mutually_exclusive_group()
    keeping.add_argument("--keep", action="store_true", help="사용자가 남겨 두라고 함 — 다음 예약도 막음")
    keeping.add_argument("--override-keep", action="store_true", help="남겨 두라고 한 기록을 지움 — 사용자가 이제 닫으라고 함")
    cancelling.add_argument("--reason", default="", metavar="TEXT")
    listing = commands.add_parser("list", help="예약과 결과")
    listing.add_argument("--all", action="store_true", help="다른 세션의 예약도")
    watching = commands.add_parser("watch")
    watching.add_argument("session")
    watching.add_argument("token")

    return parser.parse_args()


def main():
    args = parseArgs()

    if args.command == "watch":
        watch(args.session, args.token)
        return 0

    return {"schedule": schedule, "cancel": cancel, "list": listOwn}[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
