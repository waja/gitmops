#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Install gitmops files. Does not enable or start anything.
# DESTDIR may be set to install into a staging directory.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: install.sh [--help]

Copies bin/* to /usr/local/bin, systemd/* to /etc/systemd/system and
etc/* to /etc/gitmops. An existing /etc/gitmops/gitmops.conf is never touched.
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
  install -m 0644 "$f" "$dest/etc/systemd/system/"
done
install -m 0644 "$src/etc/gitmops.conf.example" "$dest/etc/gitmops/"
install -m 0600 "$src/etc/secrets.example" "$dest/etc/gitmops/"
echo "Run 'systemctl daemon-reload' now, or systemd may keep using an older gitmops.service."

echo "Installed. gitmops is pre-alpha: deploy is not implemented yet, so do not"
echo "enable gitmops.timer. To try 'gitmops adopt', 'dry-run' and 'status', copy"
echo "/etc/gitmops/gitmops.conf.example to gitmops.conf and adjust it."
