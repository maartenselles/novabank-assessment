#!/usr/bin/env bash
# DEV smoke test: asserts each HTTP status, exits 1 on any mismatch, and generates errors for the log demo.
# Usage: ./scripts/smoke-test.sh https://app-novabank-dev-xxxxx.azurewebsites.net
set -euo pipefail

URL="${1:?usage: smoke-test.sh <base-url>}"
URL="${URL%/}"
command -v curl >/dev/null 2>&1 || { echo "!! curl is required" >&2; exit 1; }

BODY="$(mktemp)"
trap 'rm -f "$BODY"' EXIT
FAILED=0
PASSED=0

# request <method> <path> [json-body]; prints the status code (000 = no response), body in $BODY
request() {
  local args=(-sS -o "$BODY" -w '%{http_code}' --max-time 40 -X "$1")
  [[ $# -ge 3 ]] && args+=(-H 'Content-Type: application/json' --data "$3")
  local code
  code="$(curl "${args[@]}" "$URL$2" 2>/dev/null)" || true # -w still prints 000 on failure
  echo "${code:-000}"
}

# expect <description> <expected-status> <actual-status> [text the body must contain]
expect() {
  local ok=1
  [[ "$3" == "$2" ]] || ok=0
  if [[ $# -ge 4 && "$ok" == 1 ]] && ! grep -qF -- "$4" "$BODY"; then ok=0; fi
  if [[ "$ok" == 1 ]]; then
    echo "PASS  $1 -> $3"
    PASSED=$((PASSED + 1))
  else
    echo "FAIL  $1 -> $3 (expected $2${4:+, body containing '$4'}): $(head -c 200 "$BODY" 2>/dev/null)"
    FAILED=$((FAILED + 1))
  fi
}

for _ in $(seq 1 12); do
  [[ "$(request GET /health)" == 200 ]] && break
  sleep 10
done
expect "GET /health" 200 "$(request GET /health)" '"healthy"'

EMAIL="smoke-$(date +%s)@example.com"
expect "POST /api/customers (valid)" 201 "$(request POST /api/customers "{\"name\":\"Smoke Test\",\"email\":\"$EMAIL\"}")" '"id"'
expect "GET /api/customers lists it" 200 "$(request GET /api/customers)" "$EMAIL"
expect "POST /api/customers (empty)" 400 "$(request POST /api/customers '{}')"
expect "POST /api/customers (bad email)" 400 "$(request POST /api/customers '{"name":"X","email":"not-an-email"}')"

for _ in 1 2 3 4 5 6 7 8; do
  expect "GET /api/simulate-error (payment)" 500 "$(request GET /api/simulate-error)"
done
for _ in 1 2 3 4; do
  expect "GET /api/simulate-error?kind=timeout" 504 "$(request GET '/api/simulate-error?kind=timeout')"
done

echo "== $PASSED passed, $FAILED failed"
[[ "$FAILED" == 0 ]] || { echo "!! smoke test failed" >&2; exit 1; }
echo "Telemetry shows up in Application Insights / Log Analytics after ~2-5 minutes."
