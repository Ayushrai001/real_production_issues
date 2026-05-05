#!/usr/bin/env python3
"""
alert_manager.py — Orchestrate, deduplicate, and route monitoring alerts.

This script can be invoked:
  1. From the CLI (piped from a monitoring script).
  2. As a library imported by other Python scripts.

Usage (CLI):
    python3 alert_manager.py \\
        --host <hostname> \\
        --severity critical|warning|info \\
        --metric <metric_name> \\
        --value <numeric_value> \\
        --message "<human-readable message>"

    # Optional flags:
        --dedup-window <seconds>   Suppress duplicate alerts within this window (default: 300)
        --state-file <path>        File used to persist deduplication state (default: /tmp/alert_manager_state.json)
        --notifier slack|pagerduty|email|log  One or more notifiers (default: log)
        --slack-webhook <url>      Slack webhook URL (or set SLACK_WEBHOOK_URL env var)
        --pagerduty-key <key>      PagerDuty routing key (or set PAGERDUTY_ROUTING_KEY env var)

Environment variables:
    SLACK_WEBHOOK_URL        Slack incoming webhook URL
    PAGERDUTY_ROUTING_KEY    PagerDuty Events API v2 routing key
    ALERT_DEDUP_WINDOW       Override --dedup-window
    ALERT_STATE_FILE         Override --state-file

Exit codes:
    0  Alert sent (or suppressed by dedup)
    1  Configuration error
    2  Notification delivery failure
"""

from __future__ import annotations

import argparse
import hashlib
import json
import logging
import os
import sys
import time
import urllib.request
import urllib.error
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
logging.basicConfig(
    format="%(asctime)s [%(levelname)s] %(name)s — %(message)s",
    level=logging.INFO,
    datefmt="%Y-%m-%dT%H:%M:%SZ",
)
logger = logging.getLogger("alert_manager")

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
DEFAULT_DEDUP_WINDOW = 300       # seconds
DEFAULT_STATE_FILE = "/tmp/alert_manager_state.json"

SEVERITY_LEVELS: dict[str, int] = {
    "info": 10,
    "warning": 20,
    "critical": 30,
}


# ---------------------------------------------------------------------------
# State management (deduplication)
# ---------------------------------------------------------------------------

class AlertState:
    """Persist last-sent timestamps to deduplicate repeated alerts."""

    def __init__(self, state_file: str = DEFAULT_STATE_FILE) -> None:
        self.state_file = Path(state_file)
        self._state: dict[str, float] = self._load()

    def _load(self) -> dict[str, float]:
        try:
            if self.state_file.exists():
                return json.loads(self.state_file.read_text())
        except (json.JSONDecodeError, OSError) as exc:
            logger.warning("Could not load state file %s: %s", self.state_file, exc)
        return {}

    def _save(self) -> None:
        try:
            self.state_file.parent.mkdir(parents=True, exist_ok=True)
            self.state_file.write_text(json.dumps(self._state, indent=2))
        except OSError as exc:
            logger.warning("Could not save state file %s: %s", self.state_file, exc)

    def should_send(self, alert_key: str, dedup_window: int) -> bool:
        """Return True if the alert should be sent (not a duplicate within the window)."""
        last_sent = self._state.get(alert_key, 0.0)
        now = time.time()
        return (now - last_sent) >= dedup_window

    def record_sent(self, alert_key: str) -> None:
        self._state[alert_key] = time.time()
        self._save()


def build_alert_key(host: str, metric: str, severity: str) -> str:
    """Build a stable deduplication key for an alert."""
    raw = f"{host}:{metric}:{severity}"
    return hashlib.sha256(raw.encode()).hexdigest()[:16]


# ---------------------------------------------------------------------------
# Alert payload
# ---------------------------------------------------------------------------

class Alert:
    """Represents a single alert event."""

    def __init__(
        self,
        host: str,
        severity: str,
        metric: str,
        value: float,
        message: str,
        timestamp: float | None = None,
    ) -> None:
        if severity not in SEVERITY_LEVELS:
            raise ValueError(
                f"Invalid severity '{severity}'. Must be one of: {list(SEVERITY_LEVELS)}"
            )
        self.host = host
        self.severity = severity
        self.metric = metric
        self.value = value
        self.message = message
        self.timestamp = timestamp or time.time()

    def to_dict(self) -> dict[str, Any]:
        return {
            "host": self.host,
            "severity": self.severity,
            "metric": self.metric,
            "value": self.value,
            "message": self.message,
            "timestamp": self.timestamp,
        }

    def __repr__(self) -> str:
        return (
            f"Alert(host={self.host!r}, severity={self.severity!r}, "
            f"metric={self.metric!r}, value={self.value}, message={self.message!r})"
        )


# ---------------------------------------------------------------------------
# Notifiers
# ---------------------------------------------------------------------------

class LogNotifier:
    """Log alert to stdout/stderr (useful for testing and as a fallback)."""

    def send(self, alert: Alert) -> None:
        level = logging.CRITICAL if alert.severity == "critical" else logging.WARNING
        logger.log(
            level,
            "[%s] %s | metric=%s value=%s | %s",
            alert.severity.upper(),
            alert.host,
            alert.metric,
            alert.value,
            alert.message,
        )


class SlackNotifier:
    """Send alert to a Slack channel via an incoming webhook."""

    SEVERITY_EMOJI: dict[str, str] = {
        "critical": ":red_circle:",
        "warning": ":large_yellow_circle:",
        "info": ":large_green_circle:",
    }

    def __init__(self, webhook_url: str) -> None:
        if not webhook_url:
            raise ValueError("Slack webhook URL is required")
        self.webhook_url = webhook_url

    def send(self, alert: Alert) -> None:
        emoji = self.SEVERITY_EMOJI.get(alert.severity, ":white_circle:")
        import datetime
        ts_str = datetime.datetime.utcfromtimestamp(alert.timestamp).strftime(
            "%Y-%m-%d %H:%M:%S UTC"
        )

        payload = {
            "attachments": [
                {
                    "color": "danger" if alert.severity == "critical" else "warning",
                    "blocks": [
                        {
                            "type": "header",
                            "text": {
                                "type": "plain_text",
                                "text": f"{emoji} [{alert.severity.upper()}] {alert.host}",
                            },
                        },
                        {
                            "type": "section",
                            "fields": [
                                {"type": "mrkdwn", "text": f"*Metric:*\n{alert.metric}"},
                                {"type": "mrkdwn", "text": f"*Value:*\n{alert.value}"},
                                {"type": "mrkdwn", "text": f"*Host:*\n{alert.host}"},
                                {"type": "mrkdwn", "text": f"*Time:*\n{ts_str}"},
                            ],
                        },
                        {
                            "type": "section",
                            "text": {"type": "mrkdwn", "text": f"*Message:*\n{alert.message}"},
                        },
                    ],
                }
            ]
        }

        self._post(payload)
        logger.info("Slack notification sent for %s/%s", alert.host, alert.metric)

    def _post(self, payload: dict[str, Any]) -> None:
        data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            self.webhook_url,
            data=data,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                if resp.status != 200:
                    raise RuntimeError(f"Slack returned HTTP {resp.status}")
        except urllib.error.URLError as exc:
            raise RuntimeError(f"Failed to send Slack notification: {exc}") from exc


class PagerDutyNotifier:
    """Send alert to PagerDuty via the Events API v2."""

    EVENTS_URL = "https://events.pagerduty.com/v2/enqueue"

    SEVERITY_MAP: dict[str, str] = {
        "critical": "critical",
        "warning": "warning",
        "info": "info",
    }

    def __init__(self, routing_key: str) -> None:
        if not routing_key:
            raise ValueError("PagerDuty routing key is required")
        self.routing_key = routing_key

    def send(self, alert: Alert) -> None:
        payload = {
            "routing_key": self.routing_key,
            "event_action": "trigger",
            "dedup_key": build_alert_key(alert.host, alert.metric, alert.severity),
            "payload": {
                "summary": alert.message,
                "source": alert.host,
                "severity": self.SEVERITY_MAP.get(alert.severity, "warning"),
                "custom_details": {
                    "metric": alert.metric,
                    "value": alert.value,
                    "host": alert.host,
                },
            },
        }

        self._post(payload)
        logger.info("PagerDuty event triggered for %s/%s", alert.host, alert.metric)

    def _post(self, payload: dict[str, Any]) -> None:
        data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            self.EVENTS_URL,
            data=data,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                body = json.loads(resp.read().decode("utf-8"))
                if body.get("status") != "success":
                    raise RuntimeError(f"PagerDuty API error: {body}")
        except urllib.error.URLError as exc:
            raise RuntimeError(f"Failed to send PagerDuty event: {exc}") from exc


# ---------------------------------------------------------------------------
# AlertManager — orchestration
# ---------------------------------------------------------------------------

class AlertManager:
    """Orchestrate deduplication and routing of alerts to one or more notifiers."""

    def __init__(
        self,
        notifiers: list[Any],
        dedup_window: int = DEFAULT_DEDUP_WINDOW,
        state_file: str = DEFAULT_STATE_FILE,
    ) -> None:
        self.notifiers = notifiers
        self.dedup_window = dedup_window
        self.state = AlertState(state_file)

    def process(self, alert: Alert) -> bool:
        """
        Process an alert: deduplicate, then dispatch to all notifiers.

        Returns True if the alert was dispatched, False if suppressed.
        """
        key = build_alert_key(alert.host, alert.metric, alert.severity)

        if not self.state.should_send(key, self.dedup_window):
            logger.info(
                "Alert suppressed (duplicate within %ds window): %s/%s",
                self.dedup_window,
                alert.host,
                alert.metric,
            )
            return False

        errors: list[str] = []
        for notifier in self.notifiers:
            try:
                notifier.send(alert)
            except Exception as exc:  # noqa: BLE001
                logger.error("Notifier %s failed: %s", type(notifier).__name__, exc)
                errors.append(str(exc))

        if errors and len(errors) == len(self.notifiers):
            raise RuntimeError(f"All notifiers failed: {errors}")

        self.state.record_sent(key)
        return True


# ---------------------------------------------------------------------------
# CLI entry point
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Alert Manager — deduplicate and route monitoring alerts",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument("--host", required=True, help="Hostname that generated the alert")
    parser.add_argument(
        "--severity",
        required=True,
        choices=list(SEVERITY_LEVELS),
        help="Alert severity",
    )
    parser.add_argument("--metric", required=True, help="Metric name (e.g. cpu_usage)")
    parser.add_argument("--value", required=True, type=float, help="Current metric value")
    parser.add_argument("--message", required=True, help="Human-readable alert message")
    parser.add_argument(
        "--dedup-window",
        type=int,
        default=int(os.getenv("ALERT_DEDUP_WINDOW", DEFAULT_DEDUP_WINDOW)),
        help=f"Dedup window in seconds (default: {DEFAULT_DEDUP_WINDOW})",
    )
    parser.add_argument(
        "--state-file",
        default=os.getenv("ALERT_STATE_FILE", DEFAULT_STATE_FILE),
        help=f"State file path (default: {DEFAULT_STATE_FILE})",
    )
    parser.add_argument(
        "--notifier",
        nargs="+",
        choices=["slack", "pagerduty", "log"],
        default=["log"],
        help="One or more notifiers to use (default: log)",
    )
    parser.add_argument(
        "--slack-webhook",
        default=os.getenv("SLACK_WEBHOOK_URL", ""),
        help="Slack webhook URL",
    )
    parser.add_argument(
        "--pagerduty-key",
        default=os.getenv("PAGERDUTY_ROUTING_KEY", ""),
        help="PagerDuty routing key",
    )
    return parser


def build_notifiers(args: argparse.Namespace) -> list[Any]:
    notifiers: list[Any] = []
    for name in args.notifier:
        if name == "log":
            notifiers.append(LogNotifier())
        elif name == "slack":
            notifiers.append(SlackNotifier(webhook_url=args.slack_webhook))
        elif name == "pagerduty":
            notifiers.append(PagerDutyNotifier(routing_key=args.pagerduty_key))
    return notifiers


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        alert = Alert(
            host=args.host,
            severity=args.severity,
            metric=args.metric,
            value=args.value,
            message=args.message,
        )
        notifiers = build_notifiers(args)
        manager = AlertManager(
            notifiers=notifiers,
            dedup_window=args.dedup_window,
            state_file=args.state_file,
        )
        manager.process(alert)
        return 0
    except ValueError as exc:
        logger.error("Configuration error: %s", exc)
        return 1
    except RuntimeError as exc:
        logger.error("Notification failure: %s", exc)
        return 2


if __name__ == "__main__":
    sys.exit(main())
