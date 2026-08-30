#!/usr/bin/env bash
# ubus_action.sh <action> <router_host> <user> <password> <token> [extra_args...]

ACTION="$1"
HOST="${2:-192.168.1.1}"
USER="${3:-root}"
PASS="$4"
TOKEN="$5"

URL="http://$HOST/ubus"

ubus_call() {
  local tok="$1"
  local obj="$2"
  local method="$3"
  local params="$4"
  if [ -z "$params" ]; then params="{}"; fi
  curl -s --max-time 6 -X POST "$URL" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"$tok\",\"$obj\",\"$method\",$params]}"
}

# Safe login: build params with jq so username/password are JSON-escaped
login() {
  local body
  body="$(jq -n --arg u "$USER" --arg p "$PASS" '{username:$u,password:$p}')"
  curl -s --max-time 6 -X POST "$URL" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"00000000000000000000000000000000\",\"session\",\"login\",$body]}" \
    | jq -r '.result[1].ubus_rpc_session // empty'
}

# Ensure token
if [ -z "$TOKEN" ] || [ "$TOKEN" = "null" ]; then
  if [ -z "$PASS" ]; then
    PASS="$(secret-tool lookup application kr4nk.openwrt 2>/dev/null)"
  fi
  TOKEN="$(login)"
fi

if [ -z "$TOKEN" ]; then
  echo '{"error":"Auth failed"}'
  exit 1
fi

case "$ACTION" in
  toggle_wifi)
    RADIO="$6"
    DISABLED="$7" # 0 or 1
    # Persist the disabled flag via uci (uci object is ACL-accessible).
    ubus_call "$TOKEN" "uci" "set" "{\"config\":\"wireless\",\"section\":\"$RADIO\",\"values\":{\"disabled\":\"$DISABLED\"}}" >/dev/null
    ubus_call "$TOKEN" "uci" "commit" "{\"config\":\"wireless\"}" >/dev/null
    # Attempt to apply the change live. file exec is ACL-restricted on this
    # router, so reload may be denied; the setting still persists for next boot.
    RELOAD_RESULT="$(ubus_call "$TOKEN" "file" "exec" '{"command":"/sbin/wifi","params":["reload"]}')"
    APPLIED="false"
    if echo "$RELOAD_RESULT" | grep -q '"result":\[0' ; then
      APPLIED="true"
    fi
    echo "{\"status\":\"ok\",\"applied\":$APPLIED}"
    ;;
  reboot)
    ubus_call "$TOKEN" "system" "reboot" "{}" >/dev/null
    echo '{"status":"ok"}'
    ;;
  *)
    echo '{"error":"Unknown action"}'
    exit 1
    ;;
esac
