#!/usr/bin/env bash
set -euo pipefail

base_url=http://127.0.0.1:5984
request() {
  printf 'user = "%s:%s"\n' "$COUCHDB_USER" "$COUCHDB_PASSWORD" |
    curl --config - --silent --show-error --max-time 10 --output /dev/null --write-out '%{http_code}' "$@"
}

for database in _users _replicator _global_changes obsidiannotes; do
  status=$(request "$base_url/$database")
  if [[ "$status" == 404 ]]; then
    status=$(request -X PUT "$base_url/$database")
    if [[ "$status" == 201 || "$status" == 202 || "$status" == 412 ]]; then
      status=$(request "$base_url/$database")
    fi
  fi
  if [[ "$status" != 200 ]]; then
    printf 'Database %s failed readiness with HTTP %s.\n' "$database" "$status" >&2
    exit 1
  fi
done
