#!/usr/bin/env bash
# Starts the given app image and checks that the production server answers requests.
set -euo pipefail

IMAGE=${1:?Usage: $0 <image>}
TIMEOUT_SECONDS=${TIMEOUT_SECONDS:-60}

container=$(docker run -d -p 127.0.0.1::3000 \
  -e NEXT_PUBLIC_SUPABASE_URL=https://placeholder.supabase.co \
  -e NEXT_PUBLIC_SUPABASE_ANON_KEY=placeholder \
  -e SUPABASE_SERVICE_ROLE_KEY=placeholder \
  -e SIPGATE_WEBHOOK_TOKEN=smoke-test \
  "$IMAGE")

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo "Smoke test failed, container logs:"
    docker logs --tail 50 "$container" 2>&1 || true
  fi
  docker rm -f "$container" >/dev/null 2>&1 || true
}
trap cleanup EXIT

address=$(docker port "$container" 3000/tcp | head -n1)

# Exact status instead of curl -f: a redirect would hide that no page was rendered.
page_status() {
  curl -s --max-time 5 -o /dev/null -w '%{http_code}' "http://$address/login" || true
}

deadline=$((SECONDS + TIMEOUT_SECONDS))
until status=$(page_status) && [ "$status" = 200 ]; do
  if [ "$(docker inspect -f '{{.State.Running}}' "$container")" != true ]; then
    echo "Container exited before it answered"
    exit 1
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "/login did not answer with status 200 within ${TIMEOUT_SECONDS}s (last status: $status)"
    exit 1
  fi
  sleep 1
done

# Calls arrive over this WebSocket. curl keeps the upgraded connection open, so it always ends in the timeout.
websocket_status=$(curl -s --http1.1 --max-time 3 -o /dev/null -w '%{http_code}' \
  -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: c21va2UtdGVzdC1rZXktMQ==' \
  -H 'x-api-token: smoke-test' \
  "http://$address/ws/00000000-0000-0000-0000-000000000000" || true)
if [ "$websocket_status" != 101 ]; then
  echo "WebSocket handshake answered with status $websocket_status instead of 101"
  exit 1
fi

echo "Smoke test passed"
