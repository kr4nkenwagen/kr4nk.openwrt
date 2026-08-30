#!/usr/bin/env bash
# ubus_log.sh <router_host> <user> [password] [session_token]
# Fetches the OpenWrt system log via the `file` ubus object's syslog-wrapper
# (the only log path exposed to this user's restricted ACL).
HOST="${1:-192.168.1.1}"
USER="${2:-root}"
PASS="$3"
TOKEN="$4"
URL="http://$HOST/ubus"

ubus_call() {
  local tok="$1"
  local obj="$2"
  local method="$3"
  local params="$4"
  if [ -z "$params" ]; then params="{}"; fi
  curl -s --max-time 5 -X POST "$URL" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"$tok\",\"$obj\",\"$method\",$params]}"
}

login() {
  local body
  body="$(jq -n --arg u "$USER" --arg p "$PASS" '{username:$u,password:$p}')"
  curl -s --max-time 5 -X POST "$URL" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"00000000000000000000000000000000\",\"session\",\"login\",$body]}" \
    | jq -r '.result[1].ubus_rpc_session // empty'
}

if [ -z "$TOKEN" ]; then
  if [ -z "$PASS" ]; then
    PASS="$(secret-tool lookup application kr4nk.openwrt 2>/dev/null)"
  fi
  if [ -z "$PASS" ]; then
    echo '{"error":"No credentials in keyring"}'
    exit 1
  fi
  TOKEN="$(login)"
  if [ -z "$TOKEN" ]; then
    echo '{"error":"Login failed (wrong credentials?)"}'
    exit 1
  fi
fi

# Sanity: if the token is stale, re-login once.
SYSLOG_RAW="$(ubus_call "$TOKEN" "file" "exec" '{"command":"/usr/libexec/syslog-wrapper"}')"
if echo "$SYSLOG_RAW" | grep -q '"Access denied"'; then
  if [ -z "$PASS" ]; then
    PASS="$(secret-tool lookup application kr4nk.openwrt 2>/dev/null)"
  fi
  TOKEN="$(login)"
  SYSLOG_RAW="$(ubus_call "$TOKEN" "file" "exec" '{"command":"/usr/libexec/syslog-wrapper"}')"
fi

# syslog-wrapper returns stdout as one string with embedded newlines; split into
# lines, extract a coarse severity category for colouring, and keep only the most
# recent MAXLINES entries so the panel payload stays small and parses reliably.
MAXLINES="${5:-300}"
echo "$SYSLOG_RAW" | jq -c --argjson max "$MAXLINES" '
  [ (.result[1].stdout // "") | split("\n")[]? | select(length > 0) |
    {
      text: .,
      severity: (capture("(?<a>[a-z]+\\.[a-z]+)")?.a // "info")
    }
  ][-$max:]'
