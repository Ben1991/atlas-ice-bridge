#!/usr/bin/env bash
set -euo pipefail

: "${ATLAS_URL:=http://127.0.0.1:8090}"
: "${BRIDGE_URL:=http://127.0.0.1:8091}"
: "${ATLAS_READ_ONLY_TOKEN:?Set the scoped ATLAS read-only token first}"

state="$(curl --fail-with-body --silent --show-error \
  --header "Authorization: Bearer ${ATLAS_READ_ONLY_TOKEN}" \
  --header 'Accept: application/json' \
  "${ATLAS_URL%/}/api/bridge/v1/state")"
trend="$(curl --fail-with-body --silent --show-error \
  --header "Authorization: Bearer ${ATLAS_READ_ONLY_TOKEN}" \
  --header 'Accept: application/json' \
  "${ATLAS_URL%/}/api/bridge/v1/timelapse")"

printf '%s' "$state" | jq -e '
  has("now") and has("seconds") and has("bans") and has("ai") and
  has("community") and (.stages | length == 3) and (.decoys | type == "object") and
  ([.now, .seconds, .bans, .ai, .community] | all(.[]; type == "number")) and
  ([.stages[]] | all(.[]; type == "number")) and
  ([.decoys[]] | all(.[]; type == "object" and (.hits | type == "number")))
' >/dev/null
printf '%s' "$trend" | jq -e '.attacks_7d | type == "number"' >/dev/null

bridge_auth=()
if [[ -n "${BRIDGE_PASSWORD:-}" ]]; then
  bridge_auth=(--user "bridge:${BRIDGE_PASSWORD}")
fi
bridge_state="$(curl --fail-with-body --silent --show-error \
  "${bridge_auth[@]}" \
  --header 'Accept: application/json' \
  "${BRIDGE_URL%/}/api/v1/state")"
printf '%s' "$bridge_state" | jq -e '
  . as $response |
  (has("updated_at") and has("now") and has("seconds") and has("bans") and
   has("ai") and has("community") and (.stages | length == 3) and
   (.decoys | type == "object") and has("attacks_7d") and
   ([.now, .seconds, .bans, .ai, .community, .attacks_7d] | all(.[]; type == "number")) and
   ([.stages[]] | all(.[]; type == "number")) and
   ([.decoys[]] | all(.[]; type == "number")) and
   (["feed", "live", "replay", "replayIp", "families"] | all(.[]; . as $key | ($response | has($key) | not))))
' >/dev/null

printf 'End-to-end check passed: ATLAS//ICE read-only endpoints and the local Bridge projection are reachable.\n'


