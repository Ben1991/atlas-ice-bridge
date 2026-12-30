#!/usr/bin/env bash
set -euo pipefail

: "${ATLAS_URL:=http://127.0.0.1:8090}"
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

printf 'ATLAS//ICE read-only API contract is reachable and has the expected counters.\n'

