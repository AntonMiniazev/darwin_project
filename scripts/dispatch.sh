#!/usr/bin/env bash
set -euo pipefail
case "${SSH_ORIGINAL_COMMAND:-}" in
  preflight|deploy|rollback)
    exec sudo -n /opt/darwin/scripts/deploy.sh "$SSH_ORIGINAL_COMMAND"
    ;;
  *)
    printf 'Allowed commands are preflight, deploy and rollback.\n' >&2
    exit 1
    ;;
esac
