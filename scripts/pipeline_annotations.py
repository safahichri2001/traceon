#!/usr/bin/env python3
"""Corrélation sécurité ↔ exécution (Phase 5) : une annotation Grafana par exécution de la pipeline.

Sources :
  - GitHub Actions (par défaut) : les exécutions du workflow « securite » du dépôt. La décision et le
    nombre de vulnérabilités sont lus dans l'annotation « traceon-decision » écrite par
    security/aggregate.py. Dépôt public : l'API GitHub se lit sans jeton.
  - --local reports/decision.json : une exécution locale de la pipeline (scripts/demo.sh).

Chaque annotation porte les tags « pipeline », la branche, la décision et « run-<id> » (pas de doublon).
Le dashboard Traceon affiche les annotations « pipeline » sur tous ses graphes (latence, erreurs, CPU, RAM).

Usage : python scripts/pipeline_annotations.py [--local reports/decision.json] [--max 20]
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import urllib.request
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GRAFANA = os.environ.get("GRAFANA_URL", "http://127.0.0.1:3000")


def env_value(key: str) -> str:
    for line in (ROOT / ".env").read_text(encoding="utf-8").splitlines():
        if line.startswith(key + "="):
            return line.split("=", 1)[1].strip()
    raise SystemExit(f"{key} absent de .env")


def http_json(url: str, data=None, auth: str | None = None):
    req = urllib.request.Request(url, data=json.dumps(data).encode() if data is not None else None,
                                 headers={"Content-Type": "application/json", "Accept": "application/json",
                                          "User-Agent": "traceon-annotations"})
    if auth:
        req.add_header("Authorization", "Basic " + base64.b64encode(auth.encode()).decode())
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode() or "null")


def repo_name() -> str:
    url = subprocess.run(["git", "remote", "get-url", "origin"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    return re.sub(r"\.git$", "", re.sub(r"^.*github\.com[:/]", "", url))


def github_runs(repo: str, maximum: int) -> list[dict]:
    api = f"https://api.github.com/repos/{repo}"
    runs = http_json(f"{api}/actions/runs?per_page={maximum}")["workflow_runs"]
    out = []
    for run in runs:
        if run["status"] != "completed" or run["name"] != "securite":
            continue
        info = {"id": run["id"], "branch": run["head_branch"], "commit": run["head_sha"][:7],
                "time": run["updated_at"], "decision": None, "vulns": None, "conclusion": run["conclusion"]}
        for job in http_json(f"{api}/actions/runs/{run['id']}/jobs")["jobs"]:
            if not job["name"].startswith("5."):
                continue
            for a in http_json(f"{api}/check-runs/{job['id']}/annotations") or []:
                m = re.search(r"decision=(\w+) vulns=(\d+)", a.get("message", ""))
                if m:
                    info["decision"], info["vulns"] = m.group(1), int(m.group(2))
        if info["decision"] is None:     # pipeline arrêtée avant la décision
            info["decision"] = "erreur"
        out.append(info)
    return out


def local_run(path: Path) -> dict:
    d = json.loads(path.read_text(encoding="utf-8"))
    commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    branch = subprocess.run(["git", "branch", "--show-current"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    return {"id": f"local-{d.get('timestamp')}", "branch": branch, "commit": commit,
            "time": datetime.fromtimestamp(d["timestamp"]).astimezone().isoformat(),
            "decision": d["decision"], "vulns": d.get("own_findings", 0)}


def annotate(run: dict, auth: str) -> bool:
    tag = f"run-{run['id']}"
    if http_json(f"{GRAFANA}/api/annotations?tags={tag}&limit=1", auth=auth):
        return False
    ms = int(datetime.fromisoformat(run["time"].replace("Z", "+00:00")).timestamp() * 1000)
    text = (f"Pipeline {'GitHub' if not str(run['id']).startswith('local') else 'locale'} : "
            f"décision <b>{run['decision']}</b>, {run['vulns'] if run['vulns'] is not None else '?'} vulnérabilité(s)"
            f"<br>branche {run['branch']}, commit {run['commit']}")
    http_json(f"{GRAFANA}/api/annotations", {"time": ms, "tags": ["pipeline", run["branch"], run["decision"], tag],
                                             "text": text}, auth=auth)
    return True


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--local", type=Path, help="decision.json d'une exécution locale")
    ap.add_argument("--max", type=int, default=20)
    args = ap.parse_args()
    auth = "admin:" + env_value("GRAFANA_ADMIN_PASSWORD")
    runs = [local_run(args.local)] if args.local else github_runs(repo_name(), args.max)
    created = 0
    for r in runs:
        new = annotate(r, auth)
        created += new
        print(f"  {'+' if new else '='} {r['time'][:19]}  {r['branch']:<16} {r['commit']}  {r['decision']:<6} vulns={r['vulns']}")
    print(f"Annotations créées : {created} (sur {len(runs)} exécutions)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
