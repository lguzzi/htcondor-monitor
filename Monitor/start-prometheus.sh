#!/usr/bin/env bash
set -euo pipefail

monitor_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
config_dir="${monitor_dir}/prometheus"
storage_dir="${monitor_dir}/storage"
container_name="prom-server"
image="docker.io/prom/prometheus:latest"
ready_url="http://127.0.0.1:9090/-/ready"

for command in podman curl; do
    if ! command -v "$command" >/dev/null 2>&1; then
        printf 'Required command not found: %s\n' "$command" >&2
        exit 1
    fi
done

if [[ ! -f "${config_dir}/prometheus.yml" ]]; then
    printf 'Prometheus config not found: %s\n' "${config_dir}/prometheus.yml" >&2
    exit 1
fi

mkdir -p "$storage_dir"

if podman container exists "$container_name"; then
    running="$(podman inspect --format '{{.State.Running}}' "$container_name")"
    if [[ "$running" != "true" ]]; then
        podman start "$container_name" >/dev/null
    fi
else
    podman run --detach \
        --name "$container_name" \
        --network host \
        --user 0 \
        --volume "${config_dir}:/etc/prometheus:ro" \
        --volume "${storage_dir}:/prometheus" \
        "$image" \
        --config.file=/etc/prometheus/prometheus.yml \
        --storage.tsdb.path=/prometheus \
        --web.listen-address=127.0.0.1:9090 >/dev/null
fi

for attempt in {1..30}; do
    if curl --max-time 2 --fail --silent "$ready_url" >/dev/null; then
        printf 'Prometheus is ready at http://127.0.0.1:9090\n'
        printf 'TSDB data directory: %s\n' "$storage_dir"
        exit 0
    fi
    sleep 1
done

printf 'Prometheus did not become ready. Recent container logs:\n' >&2
podman logs --tail 50 "$container_name" >&2
exit 1
