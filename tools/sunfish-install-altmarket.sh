#!/bin/bash
# Install or remove AltMarket.app (and updated shared setuid root helper /usr/libexec/sunfish-ipa/ipa-helper).
#   tools/sunfish-install-altmarket.sh [--undo]
set -euo pipefail
cd "$(dirname "$0")/.."
F() { python3 -I tools/flame-files.py "$@"; }
S=tools/sunfish-ssh

if [ "${1:-}" = --undo ]; then
	"$S" 'rm -rf /Applications/AltMarket.app && /var/local/bin/lsreg -r' </dev/null
	python3 -I tools/flame-cmd.py sync >/dev/null 2>&1 || true
	echo "AltMarket removed"
	exit 0
fi

APP=work/altmarket/AltMarket.app
HELPER=work/ipainstaller/ipa-helper
[ -x "$APP/AltMarket" ] && [ -x "$HELPER" ] || bash tools/build-altmarket-linux.sh

"$S" 'mkdir -p /usr/libexec/sunfish-ipa && chmod 755 /usr/libexec/sunfish-ipa' </dev/null
F put "$HELPER" /usr/libexec/sunfish-ipa/ipa-helper 4755 >/dev/null
"$S" 'chown root:wheel /usr/libexec/sunfish-ipa/ipa-helper && chmod 4755 /usr/libexec/sunfish-ipa/ipa-helper' </dev/null

tar --owner=0 --group=0 -czf - -C work/altmarket AltMarket.app |
	"$S" 'rm -rf /Applications/AltMarket.app && toybox zcat | toybox tar -xpf - -C /Applications &&
	      chown -R root:admin /Applications/AltMarket.app && chmod 755 /Applications/AltMarket.app/AltMarket &&
	      /var/local/bin/lsreg -r'

python3 -I tools/flame-cmd.py sync >/dev/null 2>&1 || true
echo "AltMarket installed and registered"
