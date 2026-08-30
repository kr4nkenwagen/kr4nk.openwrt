# kr4nk.openwrt — OpenWrt Router

Bar-widget plugin for omarchy that **monitors and controls an OpenWrt router**
through its `/ubus` JSON-RPC API: system status, WAN traffic, wireless radios,
connected clients, and the system log.

## Features

- **System status** — reads `system.board` and `system.info` to show the model,
  OpenWrt release, kernel, memory usage, CPU load, and uptime. Memory and load
  are **color-coded** (green → yellow → red) by how busy they are.
- **WAN traffic** — per-interface IP, uptime, and live RX/TX byte counters from
  `luci-rpc getNetworkDevices`, rendered as a **traffic graph** with sparklines
  and in/out rates in bytes per second.
- **Wireless radios** — lists every radio (2.4/5 GHz SSIDs), its channel and
  band, a live client count, and a color-coded status bar (green = active,
  red = disabled). Use the **Enable/Disable** button per radio to persist the
  change via `uci` and attempt a live `wifi reload`.
- **Clients** — the DHCP lease table from `luci-rpc getDHCPLeases`: each client
  as a card with hostname, IP, MAC, and one-click **copy** buttons. A search box
  filters by name/IP/MAC, and new devices can trigger a desktop notification.
- **System log** — the last ~300 kernel/message lines (fetched through
  `file exec` of the router's `/usr/libexec/syslog-wrapper`), color-coded by
  severity, auto-refreshing while the tab is open.
- **Controls** — **Reboot** the router (with a confirmation prompt) and manage
  **credentials** from the footer. Every view has a manual **Refresh**.
- **Uptime & modes** — an "All" overview combines status cards with live graphs;
  individual tabs (System / WAN / Wireless / Clients / Log) dig into each area.

## How it communicates

All interaction goes over the router's ubus JSON-RPC endpoint
(`http://<host>/ubus`) as an authenticated session, via three helper scripts:

- `ubus_fetch.sh` — logs in and gathers the status snapshot: board, memory,
  WAN stats, radios (from `uci get wireless` + per-radio `iwinfo assoclist`
  client counts), and DHCP leases. Emits one JSON object consumed by the panel.
- `ubus_action.sh <action> ...` — performs actions: `toggle_wifi <radio> <0|1>`
  and `reboot`.
- `ubus_log.sh` — fetches the system log and returns the most recent lines,
  each tagged with a coarse `severity` for coloring.

Credentials are **never stored in the plugin files**. The panel fetches the
password at runtime from the system keyring via `secret-tool`, and reuses a
cached ubus session token (re-logging in automatically if it expires).

## Requirements

- A router running **OpenWrt** with `uhttpd-mod-ubus` and a user (default
  `root`) permitted by the ubus ACL to access the objects used above.
- `bash`, `curl`, `jq`, and `libsecret-tools` (`secret-tool`) on the host.
- omarchy with the shell UI (`qs.Ui`, `qs.Commons`).

## Installation

Install via the **Plugins** tab of any omarchy widget ("Install plugin", enter
the GitHub `user/repo`), or clone this repo into the omarchy plugins directory
(`~/.config/omarchy/plugins/kr4nk.openwrt`), then restart the shell (or rely on
omarchy's hot-reload when editing `Panel.qml`).

## Configuration

- `manifest.json` — plugin metadata (id, name, version, bar widget entry).
- `Panel.qml` — the whole plugin UI and logic (the bar button icon, every tab,
  and all client-side logic live here).
- `settings.json` — created automatically on first use; holds `scanInterval`
  (seconds) and `notifyNewClients` (bool). The router host and user are also
  kept here. Safe to edit by hand, and managed from the panel's Credentials /
  interval controls.
- `ubus_fetch.sh`, `ubus_action.sh`, `ubus_log.sh` — the ubus helpers above;
  the router host, user, and password can also be passed as arguments.

### First-run credential setup

The OpenWrt password is read from the system keyring (`secret-tool`). Store it
once with:

```
secret-tool store --label "OpenWrt Router" application kr4nk.openwrt username root
```

The panel's **Credentials** dialog does this for you. If the password is ever
missing from the keyring, polling reports an error instead of failing silently.

## Notes

- On routers with restrictive ubus ACLs, some backends fall back gracefully
  (e.g. radio state from `uci` rather than `network.wireless status`, WAN
  traffic from `luci-rpc` rather than `network.device status`).
- `toggle_wifi` always persists the setting via `uci`; live application depends
  on the router permitting `file exec /sbin/wifi reload`.
