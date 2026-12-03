#!/usr/bin/env bash
# Public fixture only. Does not run the full private E2E suite.
set -euo pipefail

bin_dir=$(realpath "${1:-./target/debug}")
work=$(mktemp -d)
pg="ndc-smoke-pg-${work##*.}"
engine="ndc-smoke-engine-${work##*.}"
connector_pid=
cleanup() {
  local status=$?
  if (( status != 0 )); then
    cat "$work/connector.log" 2>/dev/null || true
    docker logs "$engine" 2>&1 || true
    docker logs "$pg" 2>&1 || true
  fi
  if [[ -n $connector_pid ]]; then
    kill "$connector_pid" 2>/dev/null || true
    wait "$connector_pid" 2>/dev/null || true
  fi
  docker rm -f "$engine" "$pg" >/dev/null 2>&1 || true
  rm -rf -- "$work"
}
trap cleanup EXIT

wait_for() {
  for _ in {1..45}; do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  printf 'Timed out waiting for %s\n' "$*" >&2
  return 1
}

image=ghcr.io/hasura/v3-engine:latest
docker pull "$image"
docker image inspect --format 'Engine image: {{join .RepoDigests ", "}}' "$image"
image_id=$(docker image inspect --format '{{.Id}}' "$image")
docker run --rm "$image_id" --version

docker run -d --name "$pg" --tmpfs /var/lib/postgresql/data \
  -p 127.0.0.1::5432 -e POSTGRES_PASSWORD=smoke postgres:16 >/dev/null
wait_for docker exec "$pg" pg_isready -h 127.0.0.1 -U postgres
docker exec -i "$pg" psql -X -v ON_ERROR_STOP=1 -U postgres <<'SQL'
CREATE TABLE smoke_widgets (label text PRIMARY KEY);
INSERT INTO smoke_widgets (label) VALUES ('engine-to-postgres');
SQL
export CONNECTION_URI="postgresql://postgres:smoke@$(docker port "$pg" 5432/tcp)/postgres"

mkdir "$work/connector"
"$bin_dir/ndc-postgres-cli" --context "$work/connector" initialize
"$bin_dir/ndc-postgres-cli" --context "$work/connector" update
connector_url=http://127.0.0.1:44122
"$bin_dir/ndc-postgres" serve --configuration "$work/connector" --host 127.0.0.1 --port 44122 >"$work/connector.log" 2>&1 &
connector_pid=$!
wait_for curl --noproxy '*' -fsS "$connector_url/health"
curl --noproxy '*' -fsS "$connector_url/schema" > "$work/schema.json"
curl --noproxy '*' -fsS "$connector_url/capabilities" > "$work/capabilities.json"

jq -n --arg url "$connector_url" --slurpfile schema "$work/schema.json" --slurpfile caps "$work/capabilities.json" '
  def obj($kind; $definition): {kind:$kind, version:"v1", definition:$definition};
  ($schema[0].collections | map(select(.name == "smoke_widgets")) | first // error("missing fixture collection")) as $table |
  {version:"v2", supergraph:{objects:[]}, subgraphs:[{name:"smoke", objects:[
    obj("DataConnectorLink"; {name:"pg", headers:{}, url:{singleUrl:{value:$url}}, schema:{version:"v0.2", schema:$schema[0], capabilities:$caps[0]}}),
    obj("ObjectType"; {name:"Widget", graphql:{typeName:"Widget"}, fields:[{name:"label",type:"String!"}], dataConnectorTypeMapping:[{dataConnectorName:"pg",dataConnectorObjectType:$table.type,fieldMapping:{label:{column:{name:"label"}}}}]}),
    obj("TypePermissions"; {typeName:"Widget", permissions:[{role:"smoke",output:{allowedFields:["label"]}}]}),
    obj("Model"; {name:"Widgets", objectType:"Widget", source:{dataConnectorName:"pg",collection:$table.name}, orderableFields:[], graphql:{selectMany:{queryRootField:"widgets"},selectUniques:[]}}),
    obj("ModelPermissions"; {modelName:"Widgets", permissions:[{role:"smoke",select:{filter:null}}]})
  ]}]}
' > "$work/metadata.json"
cat > "$work/auth.json" <<'JSON'
{"version":"v4","definition":{"mode":{"noAuth":{"role":"smoke","sessionVariables":{}}}}}
JSON

engine_url=http://127.0.0.1:44121
docker run -d --init --network host --name "$engine" \
  --mount "type=bind,src=$work/metadata.json,dst=/metadata.json,readonly" \
  --mount "type=bind,src=$work/auth.json,dst=/auth.json,readonly" \
  "$image_id" --metadata-path=/metadata.json --authn-config-path=/auth.json --host=127.0.0.1 --port=44121 >/dev/null
wait_for curl --noproxy '*' -fsS "$engine_url/health"
curl --noproxy '*' -fsS --max-time 20 "$engine_url/graphql" -H 'Content-Type: application/json' \
  --data '{"query":"{ widgets { label } }"}' | tee "$work/response.json" | \
  jq -e '. == {data:{widgets:[{label:"engine-to-postgres"}]}}' >/dev/null
printf '\nGraphQL response matched the public Postgres fixture.\n'
