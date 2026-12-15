#!/bin/bash
# Install or remove IPAInstaller.app and setuid root helper /usr/libexec/sunfish-ipa/ipa-helper on the phone.
#   tools/sunfish-install-ipainstaller.sh [--undo]
set -euo pipefail
cd "$(dirname "$0")/.."
F() { python3 -I tools/flame-files.py "$@"; }
S=tools/sunfish-ssh

if [ "${1:-}" = --undo ]; then
	"$S" 'rm -rf /Applications/IPAInstaller.app /usr/libexec/sunfish-ipa && /var/local/bin/lsreg -r' </dev/null
	python3 -I tools/flame-cmd.py sync >/dev/null 2>&1 || true
	echo "IPAInstaller removed"
	exit 0
fi

APP=work/ipainstaller/IPAInstaller.app
HELPER=work/ipainstaller/ipa-helper
[ -x "$APP/IPAInstaller" ] && [ -x "$HELPER" ] || bash tools/build-ipainstaller-linux.sh

"$S" 'mkdir -p /usr/libexec/sunfish-ipa && chmod 755 /usr/libexec/sunfish-ipa' </dev/null
F put "$HELPER" /usr/libexec/sunfish-ipa/ipa-helper 4755 >/dev/null
"$S" 'chown root:wheel /usr/libexec/sunfish-ipa/ipa-helper && chmod 4755 /usr/libexec/sunfish-ipa/ipa-helper' </dev/null

tar --owner=0 --group=0 -czf - -C work/ipainstaller IPAInstaller.app |
	"$S" 'rm -rf /Applications/IPAInstaller.app && toybox zcat | toybox tar -xpf - -C /Applications &&
	      chown -R root:admin /Applications/IPAInstaller.app && chmod 755 /Applications/IPAInstaller.app/IPAInstaller &&
	      /var/local/bin/lsreg -r'

python3 -I tools/flame-cmd.py sync >/dev/null 2>&1 || true
echo "IPAInstaller installed and registered"
