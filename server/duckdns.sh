#!/usr/bin/env bash
set -euo pipefail
TOKEN_FILE="/opt/artemis-bridge/duckdns.token"
DOMAIN_FILE="/opt/artemis-bridge/duckdns.domain"
[ -s "$TOKEN_FILE" ] && [ -s "$DOMAIN_FILE" ] || exit 0
TOKEN="$(tr -d ' \t\r\n' < "$TOKEN_FILE")"
DOMAIN="$(tr -d ' \t\r\n' < "$DOMAIN_FILE")"
curl -fsS "https://www.duckdns.org/update?domains=${DOMAIN}&token=${TOKEN}&ip=" >/dev/null
