#!/usr/bin/env bash
set -euo pipefail

base_url=${1:?Provide a CouchDB base URL}
shift
curl_options=(--silent --show-error --max-time 15 "$@")
for endpoint in _up obsidiannotes; do
  printf 'user = "%s:%s"\n' "$COUCHDB_USER" "$COUCHDB_PASSWORD" |
    curl --config - "${curl_options[@]}" --fail --output /dev/null "$base_url/$endpoint"
done

status=$(curl "${curl_options[@]}" --output /dev/null --write-out '%{http_code}' "$base_url/obsidiannotes/_all_docs")
if [[ "$status" != 401 && "$status" != 403 ]]; then
  printf 'Unexpected HTTP status for unauthenticated database read (%s).\n' "$status" >&2
  exit 1
fi

for origin in app://obsidian.md capacitor://localhost http://localhost; do
  headers=$(curl "${curl_options[@]}" --fail --dump-header - --output /dev/null \
    -X OPTIONS -H "Origin: $origin" -H 'Access-Control-Request-Method: POST' \
    -H 'Access-Control-Request-Headers: authorization,content-type' "$base_url/obsidiannotes/_bulk_docs" |
    tr -d '\r')
  if ! grep -Fxiq "Access-Control-Allow-Origin: $origin" <<< "$headers" ||
    ! grep -Fxiq 'Access-Control-Allow-Credentials: true' <<< "$headers"; then
    printf 'CORS verification failed for %s.\n' "$origin" >&2
    exit 1
  fi
done
