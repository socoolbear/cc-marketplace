#!/usr/bin/env python3
"""일이 끝난 하위 세션을 사용자가 완료 안내를 본 뒤 조용해지면 닫는다 — 예약 · 풀기 · 목록.

usage: close-session.py schedule --session ID (--worktree PATH... | --no-worktree) [--now]
       close-session.py cancel (--session ID | --all) [--reason TEXT]
       close-session.py list [--all]

- schedule: 부모 세션이 부른다. 떼어 낸 일꾼이 아래를 모두 채울 때까지 지켜보다 그 세션만 닫는다 (pane 도). 같은 세션에 다시 걸면 앞 예약을 바꾼다.
  · 예약한 뒤 사용자가 안내를 받은 세션 (메인 — $CHILD_SESSION_MAIN, 없으면 부른 세션) 에 한 번이라도 입력했다.
    세션 상태 파일의 promptedAt 을 본다 — 사람의 입력에만 바뀌고 세션끼리의 메시지 · 백그라운드 알림에는 그대로다
  · 그 입력과 닫을 세션의 마지막 상태 변화 (statusUpdatedAt) 뒤로 QUIET_SECONDS 가 지났다
  · 닫을 세션이 idle 이고, 팀원 · 살아 있는 하위 세션이 없고, --worktree 로 준 작업 폴더에 커밋 안 한 변경이 없다
  못 채우면 계속 기다리고, LIMIT_SECONDS 가 지나면 닫지 않고 남긴다. 확인할 수 없는 것은 못 채운 것으로 본다.
  --now: 사용자가 확인을 마쳤거나 닫으라고 했을 때 — 입력을 기다리지 않고 NOW_QUIET_SECONDS 만 조용하면 닫는다. 나머지 조건은 같다.
- 예약은 세션 ID 로 따라간다 — restart-sessions 로 다시 열려 pid · pane 이 바뀌어도 이어진다. 안내를 받은 세션은 이름으로도 찾는다 (/clear 뒤).
- 장비가 잠들었다 깨면 조용한 시간을 처음부터 다시 센다.
- cancel: 예약을 푼다. --session 이 없고 --all 도 없으면 부른 세션 자신의 예약을 푼다.
- list: 부른 세션이 안내를 받은 예약과 그 결과 (--all 이면 모두). 일꾼이 죽은 예약 (재부팅 등) 도 드러낸다.

세션 찾기 · 확인 · 닫기는 restart-sessions 의 restart.py 것을 쓴다. 기록: 상태 폴더의 closing/<세션 ID>/ (reservation.json · target.json · log).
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
NOW_QUIET_SECONDS = 60
LIMIT_SECONDS = 86400
POLL_SECONDS = 15
# 한 번 쉬는 데 이만큼 더 걸렸으면 장비가 잠들었다 깬 것으로 본다
SLEEP_GAP_SECONDS = 60
EXIT_STOPPED = 3
SESSION_ID = re.compile(r"^[A-Za-z0-9-]+$")
STATE_LABELS = {"waiting": "닫기 예약됨", "closing": "닫는 중", "closed": "닫힘", "kept": "닫지 않고 남김", "cancelled": "예약 풀림"}


def reservationPath(sessionId):
    return CLOSING_ROOT / sessionId / "reservation.json"


@contextlib.contextmanager
def lockReservations():
    """예약 기록을 읽고 고치는 동안 잡는 잠금 — 일꾼이 닫기 시작하는 것과 풀기가 엇갈리지 않게."""
    CLOSING_ROOT.mkdir(parents=True, exist_ok=True)

    with open(CLOSING_ROOT / "lock", "w") as lockFile:
        fcntl.flock(lockFile, fcntl.LOCK_EX)
        yield


def updateWaiting(sessionId, token, changes):
    """기다리는 중인 그 예약 (token 이 None 이면 아무 예약) 만 고친다. 이미 풀렸거나 · 바뀌었거나 · 끝났으면 None."""
    path = reservationPath(sessionId)

    with lockReservations():
        reservation = restart.readJson(path)

        if not reservation or reservation["state"] != "waiting" or token not in (None, reservation["token"]):
            return None

        reservation.update(changes)
        restart.savePlan(path, reservation)

    return reservation


def finish(reservation, state, reason):
    """일꾼이 닫기 시작한 (closing) 예약의 결과를 적는다."""
    reservation.update({"state": state, "reason": reason, "finishedAt": time.time()})

    with lockReservations():
        restart.savePlan(reservationPath(reservation["sessionId"]), reservation)


def findNoticeSession(reservation):
    """완료 안내를 받은 세션 — 세션 ID 로, /clear 로 ID 가 바뀌었으면 이름으로."""
    return restart.findReopened(reservation["noticeSessionId"], None) or restart.listRunningSessions().get(reservation["noticeName"])


def readNoticedAt(reservation):
    """예약 (완료 안내) 뒤 사용자가 안내를 받은 세션에 처음 입력한 것을 본 시각. 아직이면 None."""
    if reservation.get("noticedAt"):
        return reservation["noticedAt"]

    promptedAt = (findNoticeSession(reservation) or {}).get("promptedAt")

    if not promptedAt or promptedAt / 1000 <= reservation["scheduledAt"]:
        return None

    return promptedAt / 1000


def hasLiveChild(name):
    return any(restart.isDescendantName(other, name) for other in restart.listRunningSessions())


def findBlocker(reservation, info, quietFrom):
    """지금 닫지 않는 사유. 닫아도 되면 None."""
    if not info:
        return "세션이 떠 있지 않음 (이미 닫혔거나 다시 여는 중)"

    if not reservation["now"] and not reservation.get("noticedAt"):
        return f"완료 안내 뒤 사용자가 {reservation['noticeName']} 에 입력하길 기다림"

    isQuiet = restart.isQuiet(info, reservation["quietSeconds"]) and time.time() - quietFrom >= reservation["quietSeconds"]

    if info.get("status") == "idle" and not isQuiet:
        return "조용한 시간이 아직 모자람"

    if hasLiveChild(info.get("name") or reservation["name"]):
        return "하위 세션이 남아 있음"

    return restart.findCloseBlocker(info, reservation["worktrees"])


def buildTarget(info):
    """restart.py 의 closeTarget 이 닫을 대상. 세션이 그 pane · 터미널에 있는지 확인하지 못하면 None."""
    procArgs = restart.readProcArgs(info["pid"])
    place = restart.locateSession(info, procArgs[1], restart.listTmuxPanes()) if procArgs else None

    if not place:
        return None

    return {"pid": info["pid"], "name": info.get("name") or info["sessionId"], "sessionId": info["sessionId"],
            "recordName": restart.recordNameOf(info), "place": place, "seat": {"kind": "pane"}, "state": "pending"}


def closeSession(reservation, info):
    """조건을 다 채운 세션을 닫는다. 그 사이 바뀐 것이 있으면 그 사유, 닫기를 마쳤거나 예약이 풀렸으면 None."""
    target = buildTarget(info)

    if not target:
        return "세션의 자리 (pane · 터미널) 를 확인할 수 없음"

    if restart.readSessionFile(info["pid"]) != info:
        return "닫기 직전에 세션 상태가 바뀜"

    claimed = updateWaiting(reservation["sessionId"], reservation["token"], {"state": "closing"})

    if not claimed:
        return None

    planPath = reservationPath(reservation["sessionId"]).with_name("target.json")
    restart.closeTarget(target, planPath, {"name": target["name"], "targets": [target]})

    if target["state"] == "closed":
        finish(claimed, "closed", target.get("shell", ""))
    else:
        finish(claimed, "kept", target["state"])

    return None


def watch(sessionId, token):
    """일꾼 — 조건을 채우면 닫고, 예약이 풀리거나 바뀌거나 상한을 넘으면 끝낸다."""
    quietFrom = 0
    lastReason = None

    while True:
        reservation = updateWaiting(sessionId, token, {"workerPid": os.getpid()})

        if not reservation:
            return

        if time.time() > reservation["scheduledAt"] + reservation["limitSeconds"]:
            updateWaiting(sessionId, token, {"state": "kept", "reason": f"상한을 넘김 — {lastReason}", "finishedAt": time.time()})
            return

        noticedAt = readNoticedAt(reservation)
        reservation["noticedAt"] = noticedAt
        info = restart.findReopened(sessionId, None)
        reason = findBlocker(reservation, info, max(quietFrom, noticedAt or 0)) or closeSession(reservation, info)

        if reason != lastReason and reason:
            restart.log(reason)

        lastReason = reason
        updateWaiting(sessionId, token, {"reason": reason, "noticedAt": noticedAt})
        sleepStart = time.time()
        time.sleep(reservation["pollSeconds"])

        if time.time() - sleepStart > reservation["pollSeconds"] + SLEEP_GAP_SECONDS:
            quietFrom = time.time()
            restart.log("장비가 잠들었다 깸 — 조용한 시간을 다시 셈")


def startWatcher(reservation):
    """부른 세션이 닫혀도 남게 새 프로세스 세션으로 떼어 낸다. 지켜보는 동안 작업 폴더를 잡지 않게 / 에서 돈다."""
    with open(reservationPath(reservation["sessionId"]).with_name("log"), "a") as logFile:
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "watch", reservation["sessionId"], reservation["token"]],
                         stdin=subprocess.DEVNULL, stdout=logFile, stderr=subprocess.STDOUT, start_new_session=True, cwd="/")


def describeReopen(reservation):
    return f"cd {shlex.quote(reservation['cwd'])} && claude --resume {reservation['sessionId']}"


def readCaller():
    ownPid = restart.findOwnClaudePid()

    return (restart.readSessionFile(ownPid) if ownPid else None) or {}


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

    if not noticeName:
        print("예약하지 않음 — 완료 안내를 받을 세션의 이름을 알 수 없습니다")
        return EXIT_STOPPED

    notice = caller if caller.get("name") == noticeName else restart.listRunningSessions().get(noticeName) or {}
    reservation = {
        "sessionId": args.session, "token": uuid.uuid4().hex, "name": info.get("name") or args.session[:8], "cwd": info["cwd"],
        "worktrees": [os.path.abspath(worktree) for worktree in args.worktree], "now": args.now,
        "noticeName": noticeName, "noticeSessionId": notice.get("sessionId"),
        "quietSeconds": args.quiet_seconds or (NOW_QUIET_SECONDS if args.now else QUIET_SECONDS),
        "limitSeconds": args.limit_seconds, "pollSeconds": args.poll_seconds,
        "scheduledAt": time.time(), "state": "waiting", "reason": None,
    }

    with lockReservations():
        reservationPath(args.session).parent.mkdir(exist_ok=True)
        restart.savePlan(reservationPath(args.session), reservation)

    startWatcher(reservation)
    when = "곧 (조용해지면)" if args.now else f"{noticeName} 에 다음 입력이 온 뒤 {reservation['quietSeconds'] // 60}분 동안 조용하면"
    print(f"닫기 예약: {reservation['name']} — {when} 닫음")
    print(f"  남기기: cancel --session {args.session}")
    print(f"  닫힌 뒤 다시 열기: {describeReopen(reservation)}")

    return 0


def listReservations():
    readRecords = [restart.readJson(path) for path in sorted(CLOSING_ROOT.glob("*/reservation.json"))]

    return sorted((record for record in readRecords if record), key=lambda record: record["scheduledAt"])


def cancel(args):
    ownSession = os.environ.get("CLAUDE_CODE_SESSION_ID")
    sessionIds = [record["sessionId"] for record in listReservations()] if args.all else [args.session or ownSession]

    if not sessionIds or not all(sessionId and SESSION_ID.match(sessionId) for sessionId in sessionIds):
        print("풀 예약이 없습니다")
        return 0

    changes = {"state": "cancelled", "reason": args.reason, "finishedAt": time.time()}
    cancelled = [record["name"] for record in (updateWaiting(sessionId, None, changes) for sessionId in sessionIds) if record]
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

    if not records:
        print("닫기 예약이 없습니다")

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
    scheduling.add_argument("--now", action="store_true", help="사용자가 확인을 마쳤거나 닫으라고 함 — 입력을 기다리지 않음")
    scheduling.add_argument("--quiet-seconds", type=int, help=argparse.SUPPRESS)
    scheduling.add_argument("--limit-seconds", type=int, default=LIMIT_SECONDS, help=argparse.SUPPRESS)
    scheduling.add_argument("--poll-seconds", type=float, default=POLL_SECONDS, help=argparse.SUPPRESS)
    cancelling = commands.add_parser("cancel", help="예약을 풂")
    cancelling.add_argument("--session", metavar="ID", help="주지 않으면 부른 세션 자신")
    cancelling.add_argument("--all", action="store_true", help="이 장비의 예약 모두")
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
