"""Tests de security/aggregate.py : lecture des formats et politique de décision (EF-06, EF-07)."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "security"))
import aggregate  # noqa: E402

POLICY = ROOT / "security" / "policy.yaml"


def write(folder: Path, name: str, data) -> None:
    (folder / name).write_text(json.dumps(data), encoding="utf-8")


def semgrep(sev: str) -> dict:
    return {"results": [{"check_id": "security.semgrep.traceon-xss", "path": "app/x.php",
                         "start": {"line": 3}, "extra": {"severity": sev, "message": "XSS"}}], "errors": []}


def trivy(sev: str, name: str = "app") -> dict:
    return {"ArtifactName": name, "Results": [{"Target": "composer.lock", "Vulnerabilities": [
        {"VulnerabilityID": "CVE-1", "PkgName": "lib", "InstalledVersion": "1", "FixedVersion": "2", "Severity": sev}]}]}


def zap(risk: str) -> dict:
    return {"site": [{"@name": "http://nginx", "alerts": [
        {"pluginid": "40012", "name": "XSS", "riskcode": risk, "instances": [{"uri": "http://nginx/?_task=notes"}]}]}]}


def run(tmp_path: Path) -> tuple[int, dict]:
    code = aggregate.main([str(tmp_path), "--policy", str(POLICY)])
    return code, json.loads((tmp_path / "decision.json").read_text(encoding="utf-8"))


def test_aucun_rapport_problematique_passe(tmp_path):
    write(tmp_path, "semgrep.json", {"results": [], "errors": []})
    write(tmp_path, "gitleaks.json", [])
    code, d = run(tmp_path)
    assert (code, d["decision"]) == (0, "pass")


def test_semgrep_error_bloque(tmp_path):            # vuln/xss, vuln/sqli
    write(tmp_path, "semgrep.json", semgrep("ERROR"))
    code, d = run(tmp_path)
    assert (code, d["decision"]) == (1, "block")


def test_semgrep_warning_avertit(tmp_path):         # vuln/csrf
    write(tmp_path, "semgrep.json", semgrep("WARNING"))
    code, d = run(tmp_path)
    assert (code, d["decision"]) == (0, "warn")


def test_secret_bloque_toujours(tmp_path):          # vuln/secret
    write(tmp_path, "gitleaks.json", [{"RuleID": "generic-api-key", "File": "a.php", "StartLine": 1}])
    code, d = run(tmp_path)
    assert (code, d["decision"]) == (1, "block")


def test_dependance_critique_bloque(tmp_path):      # vuln/dependency
    write(tmp_path, "trivy-app.json", trivy("CRITICAL"))
    assert run(tmp_path)[1]["decision"] == "block"


def test_image_de_base_avertit_seulement(tmp_path):
    write(tmp_path, "trivy-image-roundcube.json", trivy("CRITICAL", "roundcube"))
    code, d = run(tmp_path)
    assert (code, d["decision"]) == (0, "warn")


def test_zap_high_bloque_et_medium_avertit(tmp_path):
    write(tmp_path, "zap-active.json", zap("3"))
    assert run(tmp_path)[1]["decision"] == "block"
    write(tmp_path, "zap-active.json", zap("2"))
    assert run(tmp_path)[1]["decision"] == "warn"


def test_sorties_ecrites(tmp_path):
    write(tmp_path, "semgrep.json", semgrep("ERROR"))
    run(tmp_path)
    assert "BLOQUÉ" in (tmp_path / "security-report.md").read_text(encoding="utf-8")
    prom = (tmp_path / "traceon_security.prom").read_text(encoding="utf-8")
    assert 'traceon_vulnerabilities{tool="semgrep",source="sast",severity="high"} 1' in prom
    assert 'traceon_pipeline_decision{decision="block"} 1' in prom
