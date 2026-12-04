"""결정 조건 (gate) 틀 — 조건 하나 = 모듈 하나. 프로필 (JSON) 이 어떤 조건을 어떤 순서 · 설정으로 쓸지 고른다.

조건 모듈은 이 폴더의 <이름의 - 를 _ 로>.py 이고, 함수 하나를 둔다:

    def judge(record, config, engine) -> (판정, 증거)

  record  기록 훅이 남긴 질문 한 건 (question · header · options · recommended · ask_no …)
  config  프로필에 적힌 그 조건의 설정 (dict)
  engine  리포트에 --engine 을 줬는지. 모델을 부르는 조건은 거짓이면 부르지 않고 「판단 보류」 를 낸다
  판정    approve (자동 찬성) · ask (질문) · investigate (조사) · abstain (판단 보류)

합치기는 하나뿐이다: 하나라도 ask 면 질문, 아니고 investigate 가 있으면 조사, 아니고 approve 가 하나라도 있으면 자동,
모두 abstain 이면 질문. 지금은 쌓인 기록에 그림자로만 돌린다 — 질문을 실제로 줄이지 않는다.
"""

import importlib
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_PROFILE = os.path.join(HERE, "default.json")
VERDICTS = ("approve", "ask", "investigate", "abstain")


def load_profile(path=None):
    path = path or DEFAULT_PROFILE

    with open(path, encoding="utf-8") as f:
        profile = json.load(f)

    profile["_path"] = os.path.basename(path)

    return profile


def gate_module(name):
    return importlib.import_module(f"decide_gates.{name.replace('-', '_')}")


def run_gates(record, profile, engine=False):
    """프로필의 켜진 조건을 차례로 돌려 [(이름, 판정, 증거)] 를 낸다. 조건이 실패하면 그 조건은 판단 보류"""
    results = []

    for config in profile.get("gates", []):
        name = config["name"]

        if config.get("enabled") is False:
            results.append((name, "abstain", "꺼짐"))
            continue

        try:
            verdict, evidence = gate_module(name).judge(record, config, engine)
        except Exception as error:  # noqa: BLE001 — 조건 하나의 실패가 리포트를 멈추지 않게
            verdict, evidence = "abstain", f"오류: {error}"

        results.append((name, verdict if verdict in VERDICTS else "abstain", evidence))

    return results


def combine(results):
    verdicts = [verdict for _, verdict, _ in results]

    if "ask" in verdicts:
        return "ask"

    if "investigate" in verdicts:
        return "investigate"

    return "approve" if "approve" in verdicts else "ask"
