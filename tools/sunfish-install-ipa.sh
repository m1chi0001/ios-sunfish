#!/bin/bash
# Push a local decrypted .ipa file to the phone over USB SSH and install it using ipa-helper.
#   tools/sunfish-install-ipa.sh FILE.ipa
set -euo pipefail
cd "$(dirname "$0")/.."
if [ $# -ne 1 ] || [ ! -f "$1" ]; then
	echo "usage: $0 FILE.ipa" >&2
	exit 2
fi
IPA=$1
TMP="/tmp/pc-upload-$$.ipa"
python3 -I tools/flame-files.py put "$IPA" "$TMP" 644 >/dev/null
rc=0
tools/sunfish-ssh "/usr/libexec/sunfish-ipa/ipa-helper install '$TMP'" </dev/null || rc=$?
tools/sunfish-ssh "rm -f '$TMP'" </dev/null || true
python3 -I tools/flame-cmd.py sync >/dev/null 2>&1 || true
exit "$rc"
