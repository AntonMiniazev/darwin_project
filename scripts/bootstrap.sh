#!/usr/bin/env bash
set -euo pipefail
umask 022

[[ $EUID == 0 && $# == 1 ]] || {
  printf 'Run from the approved bootstrap workflow with a public key file.\n' >&2
  exit 1
}
key_file=$1
read -r key_type public_key _ < "$key_file"
[[ "$key_type" == ssh-ed25519 && "$public_key" =~ ^[A-Za-z0-9+/]+={0,2}$ ]]
ssh-keygen -l -f "$key_file" >/dev/null

source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
root=/opt/darwin
account=darwin-deploy
home_dir=/var/lib/darwin-deploy

if ! id "$account" >/dev/null 2>&1; then
  useradd --system --user-group --home-dir "$home_dir" --shell /bin/sh "$account"
fi
[[ "$(getent passwd "$account" | cut -d: -f6,7)" == "$home_dir:/bin/sh" ]]
[[ "$(id -nG "$account")" == "$account" ]]
install -d -o root -g root -m 0755 "$home_dir" "$home_dir/.ssh" "$root/nginx" "$root/scripts"
install -d -o root -g root -m 0711 "$root"

exec 9>"$root/.deploy.lock"
flock -w 60 9
install -o root -g root -m 0644 "$source_dir/compose.yml" "$source_dir/couchdb.ini" "$root/"
install -o root -g root -m 0644 "$source_dir"/nginx/*.conf "$root/nginx/"
install -o root -g root -m 0755 "$source_dir"/scripts/*.sh "$root/scripts/"

sudoers=$(mktemp /etc/sudoers.d/.darwin.XXXXXXXX)
trap 'rm -f -- "$sudoers"' EXIT
printf '%s\n' \
  'darwin-deploy ALL=(root) NOPASSWD: /opt/darwin/scripts/deploy.sh preflight, /opt/darwin/scripts/deploy.sh deploy, /opt/darwin/scripts/deploy.sh rollback' > "$sudoers"
chmod 0440 "$sudoers"
visudo -cf "$sudoers"
mv -f -- "$sudoers" /etc/sudoers.d/darwin

printf 'restrict,command="/opt/darwin/scripts/dispatch.sh" %s %s darwin-actions\n' \
  "$key_type" "$public_key" > "$home_dir/.ssh/authorized_keys"
printf 'Installed Darwin assets with manifest %s\n' "$("$root/scripts/manifest.sh")"
