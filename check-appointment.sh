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

# Polling: new slots reportedly get released within the first few minutes of
# an hour, so once triggered we keep re-checking every POLL_INTERVAL_SECONDS
# for POLL_DURATION_SECONDS instead of only checking once.
POLL_DURATION_SECONDS=600   # 10 minutes
POLL_INTERVAL_SECONDS=20    # check ~30 times during that window
SESSION_REFRESH_SECONDS=300 # re-fetch CSRF token/cookie every 5 minutes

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

# Loads the booking page to get a fresh session cookie + CSRF token (same as a
# browser would). Sets the global CSRF variable. Returns non-zero on failure.
refresh_session() {
  local page
  page=$(curl_with_retry -c "$COOKIE_JAR" -b "$COOKIE_JAR" "$BASE_URL/") || return 1
  CSRF=$(echo "$page" | grep -oP '"csrf_token":"\K[a-f0-9]+' | head -1)
  [[ -n "$CSRF" ]]
}

# Checks the next MONTHS_TO_CHECK months. On success, sets FIRST_AVAILABLE_MONTH
# and returns 0 if any month has open slots, 1 if none do.
check_for_availability() {
  local i date response
  for i in $(seq 0 $((MONTHS_TO_CHECK - 1))); do
    date=$(date -d "+$i month" +%Y-%m-01)

    response=$(curl_with_retry -G -b "$COOKIE_JAR" \
      --data-urlencode "provider_id=$PROVIDER_ID" \
      --data-urlencode "service_id=$SERVICE_ID" \
      --data-urlencode "selected_date=$date" \
      --data-urlencode "csrf_token=$CSRF" \
      --data-urlencode "manage_mode=0" \
      "$BASE_URL/index.php/booking/get_unavailable_dates") || {
      echo "  Failed to check month $date after retries - skipping." >&2
      continue
    }

    echo "  Month $date -> $response"

    if [[ "$response" != *'"is_month_unavailable":true'* ]]; then
      FIRST_AVAILABLE_MONTH="$date"
      return 0
    fi
    sleep 1
  done
  return 1
}

send_notification() {
  curl_with_retry \
    -H "Title: 🎉 Botschaftstermin frei!" \
    -H "Priority: urgent" \
    -H "Tags: rotating_light" \
    -H "Click: $BASE_URL/" \
    -d "Ein Passport-Termin ist ab $FIRST_AVAILABLE_MONTH verfügbar. Jetzt sofort buchen: $BASE_URL/" \
    "https://ntfy.sh/$NTFY_TOPIC" >/dev/null
}

# --- Main polling loop -------------------------------------------------------
# Instead of checking just once, keep polling every POLL_INTERVAL_SECONDS for
# up to POLL_DURATION_SECONDS (this single job run is triggered once per hour
# by cron, so this loop is what gives us frequent checks during the first ~10
# minutes of the hour without violating GitHub's 5-minute minimum schedule
# interval, which only applies to cron trigger definitions, not in-job code).
START_TS=$(date +%s)
LAST_REFRESH_TS=0
CHECK_COUNT=0

refresh_session || { echo "Initial session setup failed after retries." >&2; exit 1; }
LAST_REFRESH_TS=$START_TS

while true; do
  NOW_TS=$(date +%s)
  ELAPSED=$(( NOW_TS - START_TS ))

  if (( NOW_TS - LAST_REFRESH_TS >= SESSION_REFRESH_SECONDS )); then
    echo "Refreshing session/CSRF token..."
    refresh_session && LAST_REFRESH_TS=$NOW_TS
  fi

  CHECK_COUNT=$((CHECK_COUNT + 1))
  echo "Check #$CHECK_COUNT (t+${ELAPSED}s):"

  if check_for_availability; then
    echo "Available slot(s) found in month starting $FIRST_AVAILABLE_MONTH — sending notification."
    send_notification || echo "Warning: failed to send ntfy notification after retries." >&2
    exit 0
  fi

  if (( ELAPSED + POLL_INTERVAL_SECONDS >= POLL_DURATION_SECONDS )); then
    break
  fi

  sleep "$POLL_INTERVAL_SECONDS"
done

echo "No available slots found after polling for ${POLL_DURATION_SECONDS}s ($CHECK_COUNT checks)."
