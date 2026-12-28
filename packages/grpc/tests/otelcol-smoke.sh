#!/usr/bin/env bash
set -uo pipefail

fail() {
  echo "FAIL COLLECTOR1: $*"
  exit 1
}

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
pkg_dir=$(cd "$script_dir/.." && pwd)

[[ -n "${OTELCOL_BIN:-}" ]] || fail "OTELCOL_BIN is not set"
[[ "$OTELCOL_BIN" == /* ]] || fail "OTELCOL_BIN must be an absolute path: $OTELCOL_BIN"
[[ -x "$OTELCOL_BIN" ]] || fail "OTELCOL_BIN is not executable: $OTELCOL_BIN"

tmp_dir=$(mktemp -d)
collector_pid=""

cleanup() {
  if [[ -n "$collector_pid" ]] && kill -0 "$collector_pid" 2>/dev/null; then
    kill -TERM "$collector_pid" 2>/dev/null || true
    for _ in {1..50}; do
      kill -0 "$collector_pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$collector_pid" 2>/dev/null; then
      kill -KILL "$collector_pid" 2>/dev/null || true
    fi
    wait "$collector_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

free_port() {
  python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

port=$(free_port) || fail "could not select a free loopback port"
[[ "$port" =~ ^[0-9]+$ ]] || fail "free port probe returned an invalid port: $port"
config="$tmp_dir/otelcol.yaml"
output="$tmp_dir/collector.out"
smoke_output="$tmp_dir/smoke.out"

cat > "$config" <<EOF
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 127.0.0.1:${port}
exporters:
  debug:
    verbosity: detailed
service:
  telemetry:
    metrics:
      level: none
  pipelines:
    traces:
      receivers: [otlp]
      exporters: [debug]
    logs:
      receivers: [otlp]
      exporters: [debug]
    metrics:
      receivers: [otlp]
      exporters: [debug]
EOF

"$OTELCOL_BIN" --config "$config" >"$output" 2>&1 &
collector_pid=$!

ready=0
for _ in {1..200}; do
  if ! kill -0 "$collector_pid" 2>/dev/null; then
    break
  fi
  if grep -q "Everything is ready" "$output" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
if [[ "$ready" -ne 1 ]]; then
  tail -n 40 "$output" >&2 || true
  fail "collector did not become ready on 127.0.0.1:${port}"
fi

if ! (cd "$pkg_dir" && \
  OTEL_EXPORTER_OTLP_ENDPOINT="http://127.0.0.1:${port}" \
  OTEL_EXPORTER_OTLP_PROTOCOL=grpc \
  lake exe grpc-collector-smoke >"$smoke_output" 2>&1); then
  detail=$(tail -n 20 "$smoke_output" | tr '\n' ' ')
  fail "grpc-collector-smoke failed: $detail"
fi
if ! grep -q '^PASS COLLECTOR1$' "$smoke_output"; then
  detail=$(grep -E '^(PASS|FAIL) COLLECTOR1' "$smoke_output" | tail -n 1)
  [[ -n "$detail" ]] || detail=$(tail -n 20 "$smoke_output" | tr '\n' ' ')
  fail "grpc-collector-smoke did not report PASS COLLECTOR1: $detail"
fi

trace_marker="leanin-otel-g1-collector-trace-7f3a"
log_marker="leanin-otel-g1-collector-log-8b4c"
metric_marker="leanin-otel-g1-collector-metric-9d5e"
missing=1
for _ in {1..200}; do
  if grep -Fq "$trace_marker" "$output" 2>/dev/null &&
    grep -Fq "$log_marker" "$output" 2>/dev/null &&
    grep -Fq "$metric_marker" "$output" 2>/dev/null; then
    missing=0
    break
  fi
  sleep 0.1
done
if [[ "$missing" -ne 0 ]]; then
  tail -n 40 "$output" >&2 || true
  for marker in "$trace_marker" "$log_marker" "$metric_marker"; do
    grep -Fq "$marker" "$output" 2>/dev/null ||
      fail "collector debug output is missing marker: $marker"
  done
  fail "collector debug output is missing one or more markers"
fi

kill -TERM "$collector_pid" 2>/dev/null || true
stopped=0
for _ in {1..100}; do
  if ! kill -0 "$collector_pid" 2>/dev/null; then
    stopped=1
    break
  fi
  sleep 0.1
done
if [[ "$stopped" -ne 1 ]]; then
  tail -n 40 "$output" >&2 || true
  fail "collector did not stop cleanly after SIGTERM"
fi
wait "$collector_pid" 2>/dev/null || true
collector_pid=""

echo "PASS COLLECTOR1"
exit 0
