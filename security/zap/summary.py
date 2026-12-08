"""Résumé lisible d'un rapport ZAP (format traditional-json).

Usage : python security/zap/summary.py reports/zap/zap-active.json
Affiche chaque alerte avec son niveau de risque, son nombre d'occurrences et un exemple
(URL, paramètre, attaque).
"""

import json
import sys

RISKS = {3: "High", 2: "Medium", 1: "Low", 0: "Informational"}


def main(path: str) -> None:
    with open(path, encoding="utf-8") as f:
        report = json.load(f)

    alerts = [a for site in report.get("site", []) for a in site.get("alerts", [])]
    alerts.sort(key=lambda a: (-int(a["riskcode"]), a["name"]))

    totals = {name: 0 for name in RISKS.values()}
    for a in alerts:
        totals[RISKS[int(a["riskcode"])]] += 1
    print("Alertes ZAP : " + ", ".join(f"{n} {r}" for r, n in totals.items()))

    for a in alerts:
        inst = a.get("instances", [])
        ex = inst[0] if inst else {}
        print(f"  [{RISKS[int(a['riskcode'])]:<13}] {a['name']} (règle {a['pluginid']}) x{len(inst)}")
        if ex.get("param") or ex.get("attack"):
            print(f"      ex. {ex.get('method', '')} {ex.get('uri', '')}  param={ex.get('param', '')}"
                  f"  attaque={ex.get('attack', '')[:60]!r}")


if __name__ == "__main__":
    main(sys.argv[1])
