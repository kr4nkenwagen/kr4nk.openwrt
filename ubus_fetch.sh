#!/usr/bin/env bash
# ubus_fetch.sh <router_host> <user> <password> [session_token]
# Polls an OpenWrt router via /ubus using only ubus objects exposed to the
# authenticated session. Login params are JSON-escaped via jq so passwords
# containing quotes/backslashes don't break the request (avoids -32700).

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
  curl -s --max-time 4 -X POST "$URL" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"$tok\",\"$obj\",\"$method\",$params]}"
}

# Safe login via jq so username/password are JSON-escaped
login() {
  local body
  body="$(jq -n --arg u "$USER" --arg p "$PASS" '{username:$u,password:$p}')"
  curl -s --max-time 4 -X POST "$URL" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"00000000000000000000000000000000\",\"session\",\"login\",$body]}" \
    | jq -r '.result[1].ubus_rpc_session // empty'
}

# Login if no token given (or re-login if needed)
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
BOARD_RAW="$(ubus_call "$TOKEN" "system" "board")"
if echo "$BOARD_RAW" | grep -q '"Access denied"'; then
  if [ -z "$PASS" ]; then
    PASS="$(secret-tool lookup application kr4nk.openwrt 2>/dev/null)"
  fi
  TOKEN="$(login)"
  if [ -z "$TOKEN" ]; then
    echo '{"error":"Session expired and re-login failed"}'
    exit 1
  fi
  BOARD_RAW="$(ubus_call "$TOKEN" "system" "board")"
fi

BOARD="$(echo "$BOARD_RAW" | jq '.result[1] // {}')"
INFO="$(ubus_call "$TOKEN" "system" "info" | jq '.result[1] // {}')"
NET="$(ubus_call "$TOKEN" "network.interface" "dump" | jq '.result[1].interface // []')"

# WAN byte counters. network.interface dump has no stats and network.device status
# is ACL-restricted, but luci-rpc getNetworkDevices exposes per-device stats.
DEVSTATS_JSON="$(
  ubus_call "$TOKEN" "luci-rpc" "getNetworkDevices" '{}' | jq -c '
    .result[1] as $d |
    { rx_bytes: ($d.wan.stats.rx_bytes // 0),
      tx_bytes: ($d.wan.stats.tx_bytes // 0) }
  '
)"
[ -z "$DEVSTATS_JSON" ] && DEVSTATS_JSON='{"rx_bytes":0,"tx_bytes":0}'

# Radios come from uci (network.wireless status is ACL-restricted on this box).
WIRELESS="$(ubus_call "$TOKEN" "uci" "get" '{"config":"wireless"}')"

# Build radios array with per-radio client count from iwinfo assoclist.
# Base radios from uci config (network.wireless status is ACL-restricted here).
RADIOS_JSON="$(
echo "$WIRELESS" | jq -c '
  .result[1].values as $v |
  [ $v | to_entries[] | select(.value[".type"]=="wifi-device") as $r |
    { name: $r.key,
      band: ($r.value.band // ""),
      channel: ($r.value.channel // "auto"),
      disabled: (($r.value.disabled // "0") == "1"),
      ssid: ([ $v | to_entries[] | select(.value[".type"]=="wifi-iface" and .value.device==$r.key) | .value.ssid ] | join(","))
    }
  ]'
)"

# Per-radio client counts via iwinfo assoclist. Map radioN -> phyN-ap0.
CLIENT_MAP="{}"
for i in 0 1 2 3 4 5; do
  DEV="phy${i}-ap0"
  COUNT="$(ubus_call "$TOKEN" "iwinfo" "assoclist" "{\"device\":\"$DEV\"}" | jq '.result[1].results | length' 2>/dev/null)"
  CLIENT_MAP="$(echo "$CLIENT_MAP" | jq --arg r "radio$i" --argjson c "$COUNT" '. + {($r): $c}')"
done
RADIOS_JSON="$(echo "$RADIOS_JSON" | jq --argjson cmap "$CLIENT_MAP" 'map(. + {clients: ($cmap[.name] // 0)})')"

# Leases from luci-rpc (file read of /tmp/dhcp.leases is ACL-restricted).
LEASES_JSON="$(ubus_call "$TOKEN" "luci-rpc" "getDHCPLeases" '{}' | jq -c '[.result[1].dhcp_leases[]? | {ip:.ipaddr, mac:.macaddr, name:.hostname, expires:.expires}]')"
[ -z "$LEASES_JSON" ] && LEASES_JSON="[]"

jq -n \
  --arg token "$TOKEN" \
  --argjson board "$BOARD" \
  --argjson info "$INFO" \
  --argjson network "$NET" \
  --argjson devstats "$DEVSTATS_JSON" \
  --argjson radios "$RADIOS_JSON" \
  --argjson leases "$LEASES_JSON" \
  '{token:$token, board:$board, info:$info, network:$network, devstats:$devstats, radios:$radios, leases:$leases}'
