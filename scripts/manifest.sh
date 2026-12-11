#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
sha256sum compose.yml couchdb.ini nginx/*.conf scripts/*.sh | sha256sum | cut -d ' ' -f 1
