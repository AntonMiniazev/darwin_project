#!/usr/bin/env bash
set -euo pipefail
umask 077

root=/opt/darwin
domain=obsidian.ampere-data.work
site=/etc/nginx/sites-enabled/darwin.conf
webroot=/var/www/darwin-acme
env_file=$root/.env
compose=(docker compose --project-directory "$root" --env-file "$env_file" -f "$root/compose.yml")

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

curie_health() {
  curl --fail --silent --show-error --max-time 15 https://ampere-data.work/api/health |
    python3 -c 'import json,sys; sys.exit(json.load(sys.stdin).get("status") != "Healthy")'
}

preflight() {
  local command docker_root docker_version container listeners
  local -a acme_accounts
  for command in docker nginx certbot curl python3 ss systemctl; do
    command -v "$command" >/dev/null || fail "Required host command unavailable ($command)."
  done
  docker compose version
  docker_version=$(docker version --format '{{.Server.Version}}')
  [[ "${docker_version%%.*}" =~ ^[0-9]+$ ]] && (( ${docker_version%%.*} >= 28 )) ||
    fail 'Darwin requires Docker Engine 28 or newer for loopback port isolation.'
  systemctl is-active --quiet nginx || fail 'Nginx is inactive.'
  nginx -t
  if ! systemctl is-active --quiet certbot.timer &&
    ! systemctl is-active --quiet snap.certbot.renew.timer; then
    fail 'The existing Certbot renewal timer is inactive.'
  fi
  shopt -s nullglob
  acme_accounts=(/etc/letsencrypt/accounts/acme-v02.api.letsencrypt.org/directory/*/regr.json)
  shopt -u nullglob
  (( ${#acme_accounts[@]} == 1 )) || fail 'Expected one existing production Certbot account.'
  docker_root=$(docker info --format '{{.DockerRootDir}}')
  df -Pk "$docker_root" | awk 'NR == 2 {print "Docker filesystem free KiB:", $4; exit ($4 < 5242880)}' ||
    fail 'Docker needs at least 5 GiB of free space to deploy Darwin.'
  awk '/^MemAvailable:/ {print "Available memory KiB:", $2; exit ($2 < 524288)}' /proc/meminfo ||
    fail 'Darwin needs at least 512 MiB of available memory to deploy.'
  container=$(docker ps --filter 'label=com.docker.compose.project=darwin' \
    --filter 'label=com.docker.compose.service=couchdb' --format '{{.ID}}')
  if [[ -n "$container" && "$(docker port "$container" 5984/tcp)" != '127.0.0.1:5984' ]]; then
    fail 'Darwin has an unexpected CouchDB port binding.'
  fi
  listeners=$(ss -Hltn 'sport = :5984' | awk '{print $(NF - 1)}' | sort -u)
  if [[ -n "$listeners" && ( "$listeners" != '127.0.0.1:5984' || -z "$container" ) ]]; then
    fail 'Host port 5984 is occupied or Darwin has an unexpected port binding.'
  fi
  [[ ! -L "$site" ]] || fail 'Darwin Nginx path is already a symlink.'
  curie_health
}

reload_nginx() {
  nginx -t && systemctl reload nginx
}

[[ $EUID == 0 && $# == 1 ]] || fail 'Expected one privileged deployment operation.'
exec 9>"$root/.deploy.lock"
flock -w 60 9 || fail 'Another Darwin operation holds the host lock.'

case "$1" in
  preflight|deploy)
    IFS= read -r -t 20 -n 65 expected || fail 'Missing deployment manifest.'
    [[ "$expected" == "$("$root/scripts/manifest.sh")" ]] ||
      fail 'Installed assets differ from this revision. Apply the reviewed bootstrap bundle first.'
    preflight
    if [[ "$1" == preflight ]]; then
      printf 'Darwin host preflight passed.\n'
      exit 0
    fi
    ;;
  rollback)
    curie_health
    if [[ -e "$site" ]]; then
      [[ ! -L "$site" ]] || fail 'Darwin Nginx path is a symlink.'
      mv -- "$site" "$root/rollback-nginx.conf"
      if ! reload_nginx; then
        mv -- "$root/rollback-nginx.conf" "$site"
        reload_nginx
        fail 'Could not remove the Darwin Nginx site.'
      fi
    fi
    if [[ -f "$env_file" ]]; then
      "${compose[@]}" stop couchdb
    fi
    curie_health
    printf 'Darwin was stopped and its volumes were retained.\n'
    exit 0
    ;;
  *) fail 'Invalid deployment operation.' ;;
esac

IFS= read -r -t 20 -n 65 COUCHDB_USER || fail 'Missing CouchDB username.'
IFS= read -r -t 20 -n 129 COUCHDB_PASSWORD || fail 'Missing CouchDB password.'
[[ "$COUCHDB_USER" =~ ^[a-z][a-z0-9_-]{0,63}$ && "$COUCHDB_PASSWORD" =~ ^[A-Za-z0-9_-]{32,128}$ ]] ||
  fail 'The supplied CouchDB credentials do not match the expected format.'
export COUCHDB_USER COUCHDB_PASSWORD

staging=$(mktemp -d "$root/.deploy.XXXXXXXX")
candidate=$(mktemp /etc/nginx/.darwin.XXXXXXXX)
site_changed=false
probe=''
finish() {
  local result=$?
  trap - EXIT
  if (( result != 0 )) && "$site_changed"; then
    if [[ -f "$staging/previous.conf" ]]; then
      cp -- "$staging/previous.conf" "$candidate"
      mv -fT -- "$candidate" "$site"
    else
      rm -f -- "$site"
    fi
    reload_nginx || printf 'Nginx restoration requires operator attention.\n' >&2
  fi
  if [[ -n "$probe" ]]; then
    rm -f -- "$probe"
  fi
  rm -f -- "$staging/previous.conf" "$staging/credentials" "$candidate"
  rmdir -- "$staging"
  exit "$result"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'COUCHDB_USER=%s\nCOUCHDB_PASSWORD=%s\n' "$COUCHDB_USER" "$COUCHDB_PASSWORD" > "$staging/credentials"
if [[ -e "$env_file" ]]; then
  cmp -s -- "$staging/credentials" "$env_file" || fail 'Credentials changed. Rotate them through a maintenance workflow.'
  chmod 0600 "$env_file"
else
  mv -- "$staging/credentials" "$env_file"
fi
"${compose[@]}" pull
"${compose[@]}" up --detach --wait --wait-timeout 150
"$root/scripts/init.sh"
"$root/scripts/verify.sh" http://127.0.0.1:5984

if [[ -f "$site" ]]; then
  cp -- "$site" "$staging/previous.conf"
fi
publish_site() {
  site_changed=true
  cat -- "$@" > "$candidate"
  mv -fT -- "$candidate" "$site"
  reload_nginx
}

install -d -m 0755 "$webroot/.well-known/acme-challenge"
if [[ ! -f "$site" ]]; then
  publish_site "$root/nginx/http.conf"
fi
probe=$(mktemp "$webroot/.well-known/acme-challenge/darwin-check-XXXXXXXX")
printf '%s\n' 'darwin-acme-ready' > "$probe"
chmod 0644 "$probe"
# A successful reload command can return before the new workers serve the site.
[[ "$(curl -fsS --max-time 5 --retry 8 --retry-all-errors --retry-delay 1 \
  --retry-max-time 12 --resolve "$domain:80:127.0.0.1" \
  "http://$domain/.well-known/acme-challenge/${probe##*/}")" == darwin-acme-ready ]] ||
  fail 'The Darwin ACME path is unavailable through Nginx.'

certbot certonly --webroot --webroot-path "$webroot" --cert-name "$domain" \
  --domain "$domain" --non-interactive --agree-tos \
  --keep-until-expiring --deploy-hook 'nginx -t && systemctl reload nginx'
publish_site "$root/nginx/http.conf" "$root/nginx/https.conf"

"$root/scripts/verify.sh" "https://$domain" --resolve "$domain:443:127.0.0.1" \
  --retry 8 --retry-all-errors --retry-delay 1 --retry-max-time 12
curie_health
printf 'Darwin is ready through Curie Nginx.\n'
