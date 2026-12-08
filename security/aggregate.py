#!/usr/bin/env python3
"""Fusion des rapports de sécurité de Traceon et décision automatique (EF-06, EF-07).

Lit les rapports JSON des scanners dans un dossier (récursivement) :
    gitleaks*.json      Gitleaks  (secrets)
    semgrep*.json       Semgrep   (SAST)
    trivy-app*.json     Trivy     (notre code et nos dépendances, app/)
    trivy-image*.json   Trivy     (images de base)
    zap-*.json          OWASP ZAP (DAST)
les normalise (outil, source, sévérité, titre, emplacement), applique security/policy.yaml
et écrit :
    security-report.md      rapport lisible, classé par sévérité
    decision.json           décision et comptages (pour la suite de la pipeline)
    traceon_security.prom   métriques au format texte de Prometheus
Code de sortie : 1 si la décision est « block », 0 sinon (sauf --no-fail).

Usage : python security/aggregate.py reports/ [--policy security/policy.yaml] [--out reports/]
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import yaml

SEVERITIES = ["critical", "high", "medium", "low", "info"]


@dataclass
class Finding:
    tool: str       # gitleaks, semgrep, trivy, zap
    source: str     # secret, sast, trivy-app, trivy-image, dast
    severity: str   # une valeur de SEVERITIES
    title: str
    location: str
    rule: str


# --- Lecture de chaque format ------------------------------------------------------------

def read_gitleaks(data) -> list[Finding]:
    return [Finding("gitleaks", "secret", "critical",
                    f"Secret détecté ({f.get('Description', '')[:60]})",
                    f"{f.get('File')}:{f.get('StartLine')} (commit {str(f.get('Commit', ''))[:7] or '-'})",
                    f.get("RuleID", "?"))
            for f in data or []]


SEMGREP_SEV = {"ERROR": "high", "WARNING": "medium", "INFO": "low"}


def read_semgrep(data) -> list[Finding]:
    out = []
    for r in data.get("results", []):
        rule = r["check_id"].split(".")[-1]
        msg = " ".join(r["extra"].get("message", "").split())
        out.append(Finding("semgrep", "sast", SEMGREP_SEV.get(r["extra"].get("severity"), "low"),
                           msg[:110], f"{r['path']}:{r['start']['line']}", rule))
    return out


def read_trivy(data, source: str) -> list[Finding]:
    out = []
    for res in data.get("Results", []) or []:
        for v in res.get("Vulnerabilities") or []:
            sev = v.get("Severity", "UNKNOWN").lower()
            out.append(Finding("trivy", source, sev if sev in SEVERITIES else "info",
                               f"{v['PkgName']} {v.get('InstalledVersion', '')} (corrigé en {v.get('FixedVersion') or '-'})",
                               f"{data.get('ArtifactName', '?')} : {res.get('Target', '?')}",
                               v["VulnerabilityID"]))
    return out


ZAP_SEV = {"3": "high", "2": "medium", "1": "low", "0": "info"}


def read_zap(data) -> list[Finding]:
    out = []
    for site in data.get("site", []):
        for a in site.get("alerts", []):
            uri = (a.get("instances") or [{}])[0].get("uri", site.get("@name", "?"))
            out.append(Finding("zap", "dast", ZAP_SEV.get(str(a.get("riskcode")), "info"),
                               a.get("name", a.get("alert", "?")), uri, f"zap-{a.get('pluginid')}"))
    return out


def load_findings(folder: Path) -> tuple[list[Finding], list[str]]:
    findings, files = [], []
    for p in sorted(folder.rglob("*.json")):
        name = p.name.lower()
        if name == "decision.json":
            continue
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, UnicodeDecodeError):
            continue
        if name.startswith("gitleaks"):
            found = read_gitleaks(data)
        elif name.startswith("semgrep"):
            found = read_semgrep(data)
        elif name.startswith("trivy-app"):
            found = read_trivy(data, "trivy-app")
        elif name.startswith("trivy-image"):
            found = read_trivy(data, "trivy-image")
        elif name.startswith("zap-"):
            found = read_zap(data)
        else:
            continue
        files.append(str(p))
        findings.extend(found)
    return findings, files


# --- Politique ---------------------------------------------------------------------------

def decide(findings: list[Finding], policy: dict) -> tuple[str, list[str]]:
    """Retourne (décision, raisons). Décision : block, warn ou pass."""
    block_on = set(policy.get("block_on", ["critical", "high"]))
    warn_on = set(policy.get("warn_on", ["medium"]))
    warn_only = set(policy.get("warn_only_sources", []))
    reasons_block, reasons_warn = Counter(), Counter()
    for f in findings:
        if f.source == "secret" and policy.get("block_on_secret", True):
            reasons_block[f"secret ({f.tool})"] += 1
        elif f.severity in block_on and f.source not in warn_only:
            reasons_block[f"{f.severity} ({f.source})"] += 1
        elif f.severity in block_on or f.severity in warn_on:
            reasons_warn[f"{f.severity} ({f.source})"] += 1
    if reasons_block:
        return "block", [f"{n} × {k}" for k, n in reasons_block.items()]
    if reasons_warn:
        return "warn", [f"{n} × {k}" for k, n in reasons_warn.items()]
    return "pass", []


# --- Sorties -----------------------------------------------------------------------------

def markdown(findings, decision, reasons, files, context) -> str:
    icon = {"block": "⛔ BLOQUÉ", "warn": "⚠️ AVERTISSEMENT", "pass": "✅ OK"}[decision]
    lines = [f"# Rapport de sécurité Traceon — {icon}", ""]
    if context:
        lines += [f"- {k} : `{v}`" for k, v in context.items()] + [""]
    lines += ["## Décision", "", f"**{decision}**" + (" : " + ", ".join(reasons) if reasons else ""), ""]
    lines += ["## Comptage par source et sévérité", "",
              "| Source | " + " | ".join(SEVERITIES) + " |", "|---|" + "---|" * len(SEVERITIES)]
    by = Counter((f.source, f.severity) for f in findings)
    for src in ["secret", "sast", "trivy-app", "dast", "trivy-image"]:
        lines.append(f"| {src} | " + " | ".join(str(by[(src, s)]) for s in SEVERITIES) + " |")
    lines += ["", "## Détail (notre code, nos dépendances, application déployée)", "",
              "| Sévérité | Outil | Règle | Problème | Emplacement |", "|---|---|---|---|---|"]
    order = {s: i for i, s in enumerate(SEVERITIES)}
    own = sorted((f for f in findings if f.source != "trivy-image"), key=lambda f: order[f.severity])
    for f in own:
        lines.append(f"| {f.severity} | {f.tool} | {f.rule} | {f.title.replace('|', '/')} | {f.location.replace('|', '/')} |")
    if not own:
        lines.append("| - | - | - | aucun problème | - |")
    img = Counter((f.location.split(" : ")[0], f.title.split(" ")[0]) for f in findings
                  if f.source == "trivy-image" and f.severity in ("critical", "high"))
    lines += ["", "## Images de base (avertissement seulement) : paquets en critique ou haute", "",
              "| Image | Paquet | Nombre de CVE |", "|---|---|---|"]
    lines += [f"| {i} | {p} | {n} |" for (i, p), n in img.most_common(15)] or ["| - | - | 0 |"]
    lines += ["", "Rapports lus : " + ", ".join(f"`{Path(x).name}`" for x in files), ""]
    return "\n".join(lines)


def prometheus(findings, decision, context) -> str:
    by = Counter((f.tool, f.source, f.severity) for f in findings)
    lines = ["# HELP traceon_vulnerabilities Vulnérabilités trouvées par la dernière exécution de la pipeline",
             "# TYPE traceon_vulnerabilities gauge"]
    for tool, source in [("gitleaks", "secret"), ("semgrep", "sast"), ("trivy", "trivy-app"),
                         ("trivy", "trivy-image"), ("zap", "dast")]:
        for s in SEVERITIES:
            lines.append(f'traceon_vulnerabilities{{tool="{tool}",source="{source}",severity="{s}"}} {by[(tool, source, s)]}')
    lines += ["# HELP traceon_pipeline_decision Décision de la dernière exécution (1 = décision active)",
              "# TYPE traceon_pipeline_decision gauge"]
    for d in ["block", "warn", "pass"]:
        lines.append(f'traceon_pipeline_decision{{decision="{d}"}} {1 if d == decision else 0}')
    lines += ["# HELP traceon_pipeline_last_run_timestamp_seconds Date de la dernière exécution",
              "# TYPE traceon_pipeline_last_run_timestamp_seconds gauge",
              f"traceon_pipeline_last_run_timestamp_seconds {context.get('timestamp', 0)}", ""]
    return "\n".join(lines)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("reports", type=Path)
    ap.add_argument("--policy", type=Path, default=Path(__file__).with_name("policy.yaml"))
    ap.add_argument("--out", type=Path, default=None)
    ap.add_argument("--no-fail", action="store_true", help="toujours sortir avec le code 0")
    args = ap.parse_args(argv)
    out = args.out or args.reports
    out.mkdir(parents=True, exist_ok=True)

    policy = yaml.safe_load(args.policy.read_text(encoding="utf-8"))
    findings, files = load_findings(args.reports)
    decision, reasons = decide(findings, policy)

    import time
    context = {k: v for k, v in {
        "commit": os.environ.get("GITHUB_SHA", "")[:7],
        "branche": os.environ.get("GITHUB_REF_NAME", ""),
        "exécution": os.environ.get("GITHUB_RUN_ID", ""),
    }.items() if v}
    context["timestamp"] = int(time.time())
    counts = Counter(f.severity for f in findings)
    own = sum(1 for f in findings if f.source != "trivy-image")

    # fins de ligne LF : node-exporter refuse le CRLF qu'écrirait Windows par défaut
    lf = {"encoding": "utf-8", "newline": "\n"}
    (out / "security-report.md").write_text(markdown(findings, decision, reasons, files,
                                                     {k: v for k, v in context.items() if k != "timestamp"}), **lf)
    (out / "decision.json").write_text(json.dumps({
        "decision": decision, "reasons": reasons, "own_findings": own,
        "counts": {s: counts[s] for s in SEVERITIES}, **context}, ensure_ascii=False, indent=2), **lf)
    (out / "traceon_security.prom").write_text(prometheus(findings, decision, context), **lf)

    print(f"Rapports lus : {len(files)} ; constats : {len(findings)} (dont {own} hors images de base)")
    print(f"Décision : {decision.upper()}" + (" — " + ", ".join(reasons) if reasons else ""))
    if os.environ.get("GITHUB_ACTIONS"):
        # Lisible sans authentification par l'API GitHub (annotations) : utilisé par Grafana (Phase 5)
        print(f"::notice title=traceon-decision::decision={decision} vulns={own} "
              f"commit={context.get('commit', '')} branch={context.get('branche', '')}")
    return 1 if decision == "block" and not args.no_fail else 0


if __name__ == "__main__":
    sys.exit(main())
