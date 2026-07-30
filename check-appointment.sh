#!/usr/bin/env bash
# Checks the Afghanistan Embassy Berlin appointment booking system (Easy!Appointments)
# for available "Passport" appointment slots and sends an ntfy.sh push notification
# the moment a slot becomes available.
#
# Handles HTTP 429 (Too Many Requests) - which happens often around the top of
# the hour when many people hit the site at once - by retrying with exponential
# backoff (honoring the server's Retry-After header when present) until the
# request succeeds or a maximum time budget is exhausted.
set -uo pipefail

BASE_URL="https://appointment.afghanembassy.berlin"
SERVICE_ID=1        # Passport
PROVIDER_ID=2       # Afghanistan Embassy Berlin
NTFY_TOPIC="${NTFY_TOPIC:?Set NTFY_TOPIC env var / secret}"
MONTHS_TO_CHECK=3   # how many months ahead to probe (appointments seem to open close to today)
COOKIE_JAR="$(mktemp)"
MAX_RETRY_SECONDS=240   # give up retrying a single request after ~4 minutes
INITIAL_BACKOFF=5       # seconds
MAX_BACKOFF=30          # seconds cap per retry

cleanup() { rm -f "$COOKIE_JAR" "${HEADERS_FILE:-}" 2>/dev/null || true; }
trap cleanup EXIT

# Performs `curl "$@"`, retrying on HTTP 429 / 5xx / network errors with
# exponential backoff until success or MAX_RETRY_SECONDS is exceeded.
# Prints the response body to stdout on success. Returns non-zero if it
# never succeeds within the time budget.
curl_with_retry() {
  local attempt=0
  local waited=0
  local backoff=$INITIAL_BACKOFF
  HEADERS_FILE="$(mktemp)"

  while true; do
    attempt=$((attempt + 1))
    local body http_code retry_after sleep_for
    body=$(curl -s -D "$HEADERS_FILE" "$@")
    http_code=$(grep -i '^HTTP/' "$HEADERS_FILE" | tail -1 | awk '{print $2}')

    if [[ "$http_code" =~ ^2 ]]; then
      echo "$body"
      rm -f "$HEADERS_FILE"
      return 0
    fi

    echo "  Attempt $attempt: HTTP $http_code (waited ${waited}s so far)" >&2

    if [[ "$http_code" == "429" ]]; then
      retry_after=$(grep -i '^Retry-After:' "$HEADERS_FILE" | tail -1 | tr -d '\r' | awk '{print $2}')
    else
      retry_after=""
    fi

    if [[ -n "$retry_after" && "$retry_after" =~ ^[0-9]+$ ]]; then
      sleep_for=$retry_after
    else
      sleep_for=$backoff
      backoff=$(( backoff * 2 > MAX_BACKOFF ? MAX_BACKOFF : backoff * 2 ))
    fi

    if (( waited + sleep_for >= MAX_RETRY_SECONDS )); then
      echo "  Giving up after ${waited}s of retrying (last status: $http_code)." >&2
      rm -f "$HEADERS_FILE"
      return 1
    fi

    echo "  Rate limited / error, retrying in ${sleep_for}s..." >&2
    sleep "$sleep_for"
    waited=$((waited + sleep_for))
  done
}

# 1. Load the booking page to get a session cookie + CSRF token (same as a browser would).
PAGE=$(curl_with_retry -c "$COOKIE_JAR" -b "$COOKIE_JAR" "$BASE_URL/") || {
  echo "Failed to load booking page after retries." >&2
  exit 1
}
CSRF=$(echo "$PAGE" | grep -oP '"csrf_token":"\K[a-f0-9]+' | head -1)

if [[ -z "$CSRF" ]]; then
  echo "Could not extract CSRF token - site structure may have changed." >&2
  exit 1
fi

FOUND_AVAILABLE=false
FIRST_AVAILABLE_MONTH=""

for i in $(seq 0 $((MONTHS_TO_CHECK - 1))); do
  DATE=$(date -d "+$i month" +%Y-%m-01)

  RESPONSE=$(curl_with_retry -G -b "$COOKIE_JAR" \
    --data-urlencode "provider_id=$PROVIDER_ID" \
    --data-urlencode "service_id=$SERVICE_ID" \
    --data-urlencode "selected_date=$DATE" \
    --data-urlencode "csrf_token=$CSRF" \
    --data-urlencode "manage_mode=0" \
    "$BASE_URL/index.php/booking/get_unavailable_dates") || {
    echo "Failed to check month $DATE after retries - skipping this run." >&2
    continue
  }

  echo "Month $DATE -> $RESPONSE"

  if [[ "$RESPONSE" != *'"is_month_unavailable":true'* ]]; then
    FOUND_AVAILABLE=true
    FIRST_AVAILABLE_MONTH="$DATE"
    break
  fi
  sleep 1
done

if [[ "$FOUND_AVAILABLE" == true ]]; then
  echo "Available slot(s) found in month starting $FIRST_AVAILABLE_MONTH — sending notification."
  curl_with_retry \
    -H "Title: 🎉 Botschaftstermin frei!" \
    -H "Priority: urgent" \
    -H "Tags: rotating_light" \
    -H "Click: $BASE_URL/" \
    -d "Ein Passport-Termin ist ab $FIRST_AVAILABLE_MONTH verfügbar. Jetzt sofort buchen: $BASE_URL/" \
    "https://ntfy.sh/$NTFY_TOPIC" >/dev/null || echo "Warning: failed to send ntfy notification after retries." >&2
else
  echo "No available slots found in the next $MONTHS_TO_CHECK month(s)."
fi
