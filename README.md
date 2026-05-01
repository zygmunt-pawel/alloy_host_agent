# alloy_host_agent

A pre-configured **Grafana Alloy** agent that runs as a native systemd
service (no Docker container around alloy itself), and:

- collects host metrics (CPU / RAM / disk / network) — `prometheus.exporter.unix`
- collects per-container metrics & limits — `prometheus.exporter.cadvisor`
- accepts OTLP from local apps on `localhost:4317` / `:4318`
- forwards everything to a remote LGTMP stack or Grafana Cloud

The point is: **on every machine that runs your app, install this agent**.
Your app pushes OTLP to `localhost`, alloy bundles host/container telemetry
on top, the whole package goes to the central observability stack.

```text
┌─────────────────────────────────────────┐
│ app-box                                 │
│                                         │
│   ┌──────────┐                          │
│   │ your app │ ─── OTLP ──► localhost:4317
│   └──────────┘                          │
│                                         │
│   ┌──────────────────────────────────┐  │
│   │ alloy_host_agent (systemd unit)  │  │
│   │                                  │  │
│   │  prometheus.exporter.unix      ──┼──┼──► REMOTE_PROMETHEUS_URL
│   │  prometheus.exporter.cadvisor  ──┘  │   (Mimir / Grafana Cloud)
│   │                                     │
│   │  otelcol.receiver.otlp ─────────────┼──► REMOTE_OTLP_ENDPOINT
│   └─────────────────────────────────────┘   (alloy upstream / Tempo / etc.)
└─────────────────────────────────────────┘
```

## Install

```bash
git clone https://github.com/zygmunt-pawel/alloy_host_agent.git
cd alloy_host_agent
sudo ./install.sh
```

The installer:
- installs `alloy` from the Grafana apt/yum repo
- copies `config.alloy` to `/etc/alloy/`
- copies `alloy.env.example` to `/etc/default/alloy` (only if it doesn't exist)
- installs a hardened systemd unit at `/etc/systemd/system/alloy.service`
- creates an `alloy` user, adds it to the `docker` group (for cAdvisor)
- enables and starts `alloy.service`

Tested on Debian / Ubuntu / Fedora / RHEL. For other distros, install alloy
manually first; the script will skip the binary step and just place the
config + service.

## Configure

Edit `/etc/default/alloy` to point alloy at your LGTMP stack:

```bash
sudo $EDITOR /etc/default/alloy
sudo systemctl restart alloy
```

Two endpoints to set:

```bash
# Where host + container Prometheus metrics go (Mimir / Prometheus push API):
REMOTE_PROMETHEUS_URL=http://obs-box.lan:9009/api/v1/push
REMOTE_PROMETHEUS_AUTH=                  # empty = no auth, or e.g. "Basic <b64(user:pass)>"

# Where OTLP from local apps goes (logs/traces/metrics):
REMOTE_OTLP_ENDPOINT=obs-box.lan:4317
REMOTE_OTLP_AUTH=                        # empty = no auth, or e.g. "Bearer <token>"
```

After editing: `sudo systemctl restart alloy`. Check it's running:
```bash
sudo systemctl status alloy
sudo journalctl -u alloy -f
```

## Common scenarios

### 1. Single-host dev (lgtmp_compose on this same machine)

```bash
REMOTE_PROMETHEUS_URL=http://localhost:9009/api/v1/push
REMOTE_PROMETHEUS_AUTH=
REMOTE_OTLP_ENDPOINT=localhost:4317
REMOTE_OTLP_AUTH=
```

Your apps push to `localhost:4317` (this alloy's OTLP receiver), alloy
forwards them to the alloy that runs inside `lgtmp_compose` (also on
`localhost:4317` — but that one is the docker container's port, mapped to
the same host port). It works because the lgtmp_compose alloy and this
agent listen on different addresses internally and don't conflict.

> Note: if both this agent and `lgtmp_compose` listen on `:4317`, you have
> a port conflict. Either disable lgtmp_compose's alloy receiver, or run
> this agent on a non-default port (set `--server.http.listen-addr` and
> change the OTLP receiver endpoints in `config.alloy`).

For pure single-host setups, you typically don't need both — either use
the alloy inside lgtmp_compose for everything, or use this agent and skip
the lgtmp_compose's alloy.

### 2. Multi-host LAN (this agent on app-box, lgtmp_compose on obs-box)

```bash
REMOTE_PROMETHEUS_URL=http://obs-box.lan:9009/api/v1/push
REMOTE_PROMETHEUS_AUTH=
REMOTE_OTLP_ENDPOINT=obs-box.lan:4317
REMOTE_OTLP_AUTH=
```

Your app pushes to `localhost:4317` (no secrets, no network in app code).
alloy_host_agent forwards over the LAN to `lgtmp_compose` on obs-box.
Mimir and the upstream alloy are inside lgtmp_compose with their ports
exposed to the host (`9009` and `4317` respectively).

### 3. Direct to Grafana Cloud (no lgtmp_compose)

```bash
# Grafana Cloud Mimir push (Prometheus protocol):
REMOTE_PROMETHEUS_URL=https://prometheus-prod-08.grafana.net/api/prom/push
REMOTE_PROMETHEUS_AUTH=Basic <base64(instance_id:token)>

# Grafana Cloud OTLP gateway (HTTP):
REMOTE_OTLP_ENDPOINT=https://otlp-gateway-prod.grafana.net:443
REMOTE_OTLP_AUTH=Basic <base64(instance_id:token)>
```

> Note: Grafana Cloud's OTLP gateway is HTTP-only. The default
> `config.alloy` uses `otelcol.exporter.otlp` (gRPC). For HTTP, swap it
> for `otelcol.exporter.otlphttp` — or run a local upstream alloy that
> handles the protocol/path translation.

## What gets emitted

### Host metrics (Prometheus)

`node_cpu_seconds_total`, `node_memory_*_bytes`, `node_filesystem_*`,
`node_network_*_total`, `node_load1`, etc. — all the standard
node_exporter time series. Import dashboard
[1860 — Node Exporter Full](https://grafana.com/grafana/dashboards/1860).

### Container metrics (Prometheus)

`container_cpu_usage_seconds_total{name="my-app"}`,
`container_memory_usage_bytes`, `container_spec_cpu_quota`,
`container_spec_memory_limit_bytes`, `container_cpu_cfs_throttled_periods_total`,
etc. — all the standard cAdvisor time series. Import dashboard
[14282 — cAdvisor Compute Resources](https://grafana.com/grafana/dashboards/14282).

### App OTLP

Whatever your app sends through `localhost:4317`/`localhost:4318` —
typically logs/traces/metrics. The agent doesn't transform them, just
forwards to `REMOTE_OTLP_ENDPOINT`.

Pyroscope continuous profiles use a different protocol and DO NOT go
through alloy; the app's pyroscope agent must push directly to your
Pyroscope server endpoint.

## Auth examples

### Grafana Cloud (Prometheus + OTLP)

```bash
INSTANCE_ID="123456"
TOKEN="glc_..."
B64=$(echo -n "$INSTANCE_ID:$TOKEN" | base64)
echo "REMOTE_PROMETHEUS_AUTH=Basic $B64"
echo "REMOTE_OTLP_AUTH=Basic $B64"
```

### Bearer token (custom upstream)

```bash
REMOTE_OTLP_AUTH=Bearer eyJhbGciOiJIUzI1...
```

## Operations

```bash
# Status
sudo systemctl status alloy

# Live logs
sudo journalctl -u alloy -f

# Restart after editing config or env
sudo systemctl restart alloy

# Local alloy UI (component graph, scrape status)
xdg-open http://127.0.0.1:12345

# Verify scrape works
curl -s http://127.0.0.1:12345/api/v0/web/components/prometheus.scrape.self/status | head

# Uninstall
sudo ./uninstall.sh           # leaves alloy binary
sudo ./uninstall.sh --purge   # removes everything
```

## Troubleshooting

### `prometheus.exporter.cadvisor` errors

Make sure the `alloy` user is in the `docker` group:
```bash
sudo usermod -aG docker alloy
sudo systemctl restart alloy
```

If the host doesn't run docker at all, comment out the
`prometheus.exporter.cadvisor` block and the corresponding entry in
`prometheus.scrape.self.targets` in `/etc/alloy/config.alloy`.

### `sys.env(...)` missing

Alloy will refuse to start if a referenced env var is unset. Make sure
`/etc/default/alloy` has values (even empty `VAR=` is fine — empty string,
not unset). The systemd unit loads it via `EnvironmentFile=`.

### Port conflict on 4317/4318/12345

If something else on the host already binds those ports, alloy will fail
to start. Either stop the conflicting service, or change ports in
`config.alloy` and the unit's `--server.http.listen-addr` flag.

## See also

- [`lgtmp_compose`](https://github.com/zygmunt-pawel/LGTMP_COMPOSE) —
  the central LGTMP stack (Loki/Grafana/Tempo/Mimir/Pyroscope) that this
  agent forwards to.
- [`rust_telemetry`](https://github.com/zygmunt-pawel/rust_telemetry) —
  drop-in OTel SDK for Rust apps. Configure it with
  `endpoint: "http://localhost:4317"` and your app's logs/traces/metrics
  flow through this agent.

## License

[MIT](LICENSE)
