#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Install gitmops files. Does not enable or start anything.
# DESTDIR may be set to install into a staging directory.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: install.sh [--help]

Copies bin/* to /usr/local/bin, systemd/* to /etc/systemd/system and
etc/* to /etc/gitmops. An existing /etc/gitmops/gitmops.conf is never touched,
nor is an existing gitmops.service.d/10-paths.conf (the writable paths).
Units are not enabled or started. Set DESTDIR to install into a staging directory.
USAGE
}

case "${1:-}" in
  "") ;;
  -h | --help)
    usage; exit 0
    ;;
  *)
    usage >&2; exit 2
    ;;
esac

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="${DESTDIR:-}"

install -d -m 0755 "$dest/usr/local/bin" "$dest/etc/systemd/system"
install -d -m 0750 "$dest/etc/gitmops"

for f in "$src"/bin/*; do
  [[ -f "$f" && "$(basename "$f")" != .gitkeep ]] || continue
  install -m 0755 "$f" "$dest/usr/local/bin/"
done
for f in "$src"/systemd/*; do
  [[ -f "$f" ]] || continue
  install -m 0644 "$f" "$dest/etc/systemd/system/"
done
# The admin's paths, like gitmops.conf.
paths="etc/systemd/system/gitmops.service.d/10-paths.conf"
if [[ ! -e "$dest/$paths" && ! -L "$dest/$paths" ]]; then
  install -D -m 0644 "$src/systemd/gitmops.service.d/10-paths.conf" "$dest/$paths"
fi
install -m 0644 "$src/etc/gitmops.conf.example" "$dest/etc/gitmops/"
install -m 0600 "$src/etc/secrets.example" "$dest/etc/gitmops/"
echo "If gitmops.conf has other paths than the defaults, the service cannot write there yet:"
echo "replace the paths in /$paths first."
echo "If one of them is below /tmp or /var/tmp, move it before gitmops runs again: docs/temporary-paths.md"
echo "The same page helps if Compose files or DOCKER_HOST use host files there."
echo "Then run 'systemctl daemon-reload', or systemd may keep using an older gitmops.service."

echo "Installed. gitmops is pre-alpha: deploy is not implemented yet, so do not"
echo "enable gitmops.timer. To try 'gitmops adopt', 'dry-run' and 'status', copy"
echo "/etc/gitmops/gitmops.conf.example to gitmops.conf and adjust it."

# gitmops.conf is shell code, so it is only searched here and never run. This finds paths
# that are written out, not variables or symlinks. The hint above covers those.
conf="$dest/etc/gitmops/gitmops.conf"
if [[ -f $conf ]]; then
  temporary="$(sed -nE "s%^[[:space:]]*(export[[:space:]]+)?(STATE_DIR|REPO_DIR|STACK_ROOT)=[\"']?(/var)?/tmp([/\"';[:space:]].*)?\$%\2%p" "$conf" | sort -u | paste -sd ' ')" || :
  if [[ -n $temporary ]]; then
    echo "WARNING: gitmops.conf has a path below /tmp or /var/tmp: $temporary" >&2
    echo "The service cannot use it any more. Stop gitmops.timer and follow docs/temporary-paths.md." >&2
  fi
fi
