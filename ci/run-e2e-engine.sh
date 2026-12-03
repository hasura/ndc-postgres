#!/usr/bin/env bash
# Adapter for the Postgres E2E harness's ENGINE_BINARY argument on Linux.
set -euo pipefail

: "${E2E_ENGINE_IMAGE:?Set E2E_ENGINE_IMAGE to the pulled engine image}"
: "${E2E_ENGINE_LABEL:?Set E2E_ENGINE_LABEL to identify containers for this run}"

metadata_path=
auth_path=
engine_args=()
for arg in "$@"; do
  case "$arg" in
    --metadata-path=*) metadata_path=${arg#*=} ;;
    --authn-config-path=*) auth_path=${arg#*=} ;;
    *) engine_args+=("$arg") ;;
  esac
done
[[ -f "$metadata_path" && -f "$auth_path" ]] || {
  echo 'Expected --metadata-path and --authn-config-path files' >&2
  exit 2
}

work=$(mktemp -d)
container="ndc-postgres-e2e-${work##*.}"
cleanup() {
  docker rm -f "$container" >/dev/null 2>&1 || true
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# The harness binds connector listeners to IPv6 loopback. Avoid resolving
# localhost as IPv4 when the engine calls them from its container.
jq '(.subgraphs[].objects[] | select(.kind == "DataConnectorLink") |
     .definition.url.singleUrl.value) |= sub("^http://localhost:"; "http://[::1]:")' \
  "$metadata_path" > "$work/metadata.json"

docker run --rm --init --network host --name "$container" \
  --label "ndc-postgres.e2e-run=$E2E_ENGINE_LABEL" \
  -e RUST_LOG -e RUST_BACKTRACE -e OTLP_ENDPOINT -e OTEL_EXPORTER_OTLP_TRACES_ENDPOINT \
  --mount "type=bind,source=$work/metadata.json,target=/metadata.json,readonly" \
  --mount "type=bind,source=$(realpath "$auth_path"),target=/auth_config.json,readonly" \
  "$E2E_ENGINE_IMAGE" --metadata-path=/metadata.json --authn-config-path=/auth_config.json \
  "${engine_args[@]}" &
wait "$!"
