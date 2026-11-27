"""Static checks on the Prometheus alert rules and the Alertmanager routing."""

from __future__ import annotations

from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
MONITORING = ROOT / "infra" / "k8s" / "components" / "monitoring" / "monitoring.yaml"
HELM_VALUES = ROOT / "infra" / "helm" / "kube-prometheus-stack-values.yaml"


@pytest.fixture(scope="module")
def rules() -> dict[str, dict]:
    docs = [d for d in yaml.safe_load_all(MONITORING.read_text()) if d]
    (rule_doc,) = [d for d in docs if d["kind"] == "PrometheusRule"]
    return {rule["alert"]: rule for group in rule_doc["spec"]["groups"] for rule in group["rules"]}


def test_every_alert_has_severity_and_summary(rules):
    for name, rule in rules.items():
        assert rule["labels"]["severity"] in {"warning", "critical"}, name
        assert rule["annotations"]["summary"], name


def test_availability_slo_has_a_dedicated_alert(rules):
    rule = rules["ApiPredictAvailabilityBelowSlo"]
    expr = " ".join(rule["expr"].split())
    assert 'endpoint="/predict"' in expr
    assert 'status=~"5.."' in expr
    assert expr.endswith("> 0.01"), "the 99% objective means at most 1% of 5xx"


def test_only_mae_degradation_triggers_retraining(rules):
    values = yaml.safe_load(HELM_VALUES.read_text())
    routes = values["alertmanager"]["config"]["route"]["routes"]
    webhook_matchers = [
        matcher
        for route in routes
        if route["receiver"] == "retrain-webhook"
        for matcher in route["matchers"]
    ]
    assert webhook_matchers == ['alertname="ModelMaeDegraded"']
    assert "ModelMaeDegraded" in rules
