#!/usr/bin/env python3
"""
slack_notifier.py — Send formatted incident and monitoring alerts to Slack.

This script can be used as a standalone CLI tool or imported as a library.

Usage (CLI):
    # Send a plain alert message
    python3 slack_notifier.py \\
        --webhook <url> \\
        --message "CPU on web-01 is at 95%" \\
        --severity critical \\
        --host web-01

    # Send an incident notification
    python3 slack_notifier.py \\
        --webhook <url> \\
        --incident-id INC-001 \\
        --incident-title "CPU Spike — Application Server" \\
        --severity critical \\
        --host web-01 \\
        --message "CPU has exceeded 95% threshold on all app-server nodes."

Environment variables:
    SLACK_WEBHOOK_URL     Default Slack incoming webhook URL
    SLACK_CHANNEL         Override the webhook's default channel (e.g. #incidents)

Exit codes:
    0  Message sent successfully
    1  Configuration error
    2  Delivery failure
"""

from __future__ import annotations

import argparse
import datetime
import json
import logging
import os
import sys
import urllib.request
import urllib.error
from typing import Any

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
logging.basicConfig(
    format="%(asctime)s [%(levelname)s] %(name)s — %(message)s",
    level=logging.INFO,
    datefmt="%Y-%m-%dT%H:%M:%SZ",
)
logger = logging.getLogger("slack_notifier")

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
SEVERITY_COLORS: dict[str, str] = {
    "critical": "#FF0000",
    "warning":  "#FFA500",
    "info":     "#36A64F",
}

SEVERITY_EMOJI: dict[str, str] = {
    "critical": ":red_circle:",
    "warning":  ":large_yellow_circle:",
    "info":     ":large_green_circle:",
}

RUNBOOK_BASE_URL = os.getenv("RUNBOOK_BASE_URL", "https://wiki.example.com/runbooks")
DASHBOARD_BASE_URL = os.getenv("DASHBOARD_BASE_URL", "https://grafana.example.com")


# ---------------------------------------------------------------------------
# Payload builders
# ---------------------------------------------------------------------------

def _utc_now() -> str:
    return datetime.datetime.utcnow().strftime("%Y-%m-%d %H:%M:%S UTC")


def build_alert_payload(
    *,
    webhook_url: str,
    message: str,
    severity: str,
    host: str,
    metric: str = "",
    value: str = "",
    channel: str = "",
) -> dict[str, Any]:
    """Build a Slack payload for a metric alert."""
    color = SEVERITY_COLORS.get(severity, "#808080")
    emoji = SEVERITY_EMOJI.get(severity, ":white_circle:")
    fields = [
        {"title": "Host", "value": host, "short": True},
        {"title": "Severity", "value": severity.upper(), "short": True},
    ]
    if metric:
        fields.append({"title": "Metric", "value": metric, "short": True})
    if value:
        fields.append({"title": "Value", "value": str(value), "short": True})
    fields.append({"title": "Time", "value": _utc_now(), "short": True})

    payload: dict[str, Any] = {
        "attachments": [
            {
                "color": color,
                "pretext": f"{emoji} *Monitoring Alert — {severity.upper()}*",
                "text": message,
                "fields": fields,
                "footer": "DevOps Monitoring",
                "ts": int(datetime.datetime.utcnow().timestamp()),
            }
        ]
    }
    if channel:
        payload["channel"] = channel

    return payload


def build_incident_payload(
    *,
    webhook_url: str,
    incident_id: str,
    incident_title: str,
    message: str,
    severity: str,
    host: str,
    channel: str = "",
) -> dict[str, Any]:
    """Build a Slack payload for a formal incident notification."""
    color = SEVERITY_COLORS.get(severity, "#808080")
    emoji = SEVERITY_EMOJI.get(severity, ":white_circle:")

    runbook_url = f"{RUNBOOK_BASE_URL}/{incident_id.lower()}"
    dashboard_url = f"{DASHBOARD_BASE_URL}/d/prod-overview"

    payload: dict[str, Any] = {
        "attachments": [
            {
                "color": color,
                "blocks": [
                    {
                        "type": "header",
                        "text": {
                            "type": "plain_text",
                            "text": f"{emoji} INCIDENT [{incident_id}] — {severity.upper()}",
                        },
                    },
                    {
                        "type": "section",
                        "text": {
                            "type": "mrkdwn",
                            "text": f"*{incident_title}*\n{message}",
                        },
                    },
                    {
                        "type": "section",
                        "fields": [
                            {"type": "mrkdwn", "text": f"*Host:*\n{host}"},
                            {"type": "mrkdwn", "text": f"*Severity:*\n{severity.upper()}"},
                            {"type": "mrkdwn", "text": f"*Time:*\n{_utc_now()}"},
                            {"type": "mrkdwn", "text": f"*Incident ID:*\n{incident_id}"},
                        ],
                    },
                    {
                        "type": "actions",
                        "elements": [
                            {
                                "type": "button",
                                "text": {"type": "plain_text", "text": ":book: Runbook"},
                                "url": runbook_url,
                                "style": "primary",
                            },
                            {
                                "type": "button",
                                "text": {"type": "plain_text", "text": ":bar_chart: Dashboard"},
                                "url": dashboard_url,
                            },
                        ],
                    },
                    {"type": "divider"},
                ],
            }
        ]
    }
    if channel:
        payload["channel"] = channel

    return payload


# ---------------------------------------------------------------------------
# HTTP sender
# ---------------------------------------------------------------------------

def send_to_slack(webhook_url: str, payload: dict[str, Any], timeout: int = 10) -> None:
    """
    POST payload to a Slack incoming webhook URL.

    Raises RuntimeError on HTTP error or network failure.
    """
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        webhook_url,
        data=data,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8")
            if resp.status != 200 or body.strip() != "ok":
                raise RuntimeError(
                    f"Slack returned HTTP {resp.status}: {body!r}"
                )
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(
            f"Slack HTTP error {exc.code}: {body!r}"
        ) from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Network error sending to Slack: {exc.reason}") from exc

    logger.info("Slack message delivered successfully")


# ---------------------------------------------------------------------------
# CLI entry point
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Send formatted alert or incident notifications to Slack",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument(
        "--webhook",
        default=os.getenv("SLACK_WEBHOOK_URL", ""),
        help="Slack incoming webhook URL (or set SLACK_WEBHOOK_URL env var)",
    )
    parser.add_argument(
        "--channel",
        default=os.getenv("SLACK_CHANNEL", ""),
        help="Override channel (e.g. #incidents)",
    )
    parser.add_argument("--message", required=True, help="Alert or incident message body")
    parser.add_argument(
        "--severity",
        default="warning",
        choices=["critical", "warning", "info"],
        help="Alert severity (default: warning)",
    )
    parser.add_argument("--host", default="unknown", help="Source hostname")
    parser.add_argument("--metric", default="", help="Metric name (for alert mode)")
    parser.add_argument("--value", default="", help="Metric value (for alert mode)")

    # Incident-specific flags
    incident_group = parser.add_argument_group("incident notification (optional)")
    incident_group.add_argument("--incident-id", default="", help="Incident ID (e.g. INC-001)")
    incident_group.add_argument("--incident-title", default="", help="Incident title")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if not args.webhook:
        logger.error(
            "Slack webhook URL is required. "
            "Use --webhook or set the SLACK_WEBHOOK_URL environment variable."
        )
        return 1

    try:
        if args.incident_id:
            # Incident notification mode
            payload = build_incident_payload(
                webhook_url=args.webhook,
                incident_id=args.incident_id,
                incident_title=args.incident_title or args.message,
                message=args.message,
                severity=args.severity,
                host=args.host,
                channel=args.channel,
            )
        else:
            # Plain alert mode
            payload = build_alert_payload(
                webhook_url=args.webhook,
                message=args.message,
                severity=args.severity,
                host=args.host,
                metric=args.metric,
                value=args.value,
                channel=args.channel,
            )

        send_to_slack(args.webhook, payload)
        return 0

    except ValueError as exc:
        logger.error("Configuration error: %s", exc)
        return 1
    except RuntimeError as exc:
        logger.error("Delivery failure: %s", exc)
        return 2


if __name__ == "__main__":
    sys.exit(main())
