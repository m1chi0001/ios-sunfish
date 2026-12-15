#!/bin/bash
# Enable (or check/disable) native iOS 16 status bar battery percentage in com.apple.springboard.
#   tools/sunfish-battery-pct.sh [--check | --off]
set -euo pipefail
cd "$(dirname "$0")/.."
S=tools/sunfish-ssh
MODE=${1:-on}

case "$MODE" in
--check)
	"$S" '/var/local/bin/prefs com.apple.springboard SBShowBatteryPercentage' </dev/null
	exit 0
	;;
--off)
	"$S" '/var/local/bin/prefs com.apple.springboard SBShowBatteryPercentage bool false &&
	      /var/local/bin/psx -k cfprefsd >/dev/null 2>&1 || true;
	      /var/local/bin/psx -k SpringBoard >/dev/null 2>&1 || true' </dev/null
	;;
on|--on)
	"$S" '/var/local/bin/prefs com.apple.springboard SBShowBatteryPercentage bool true &&
	      /var/local/bin/psx -k cfprefsd >/dev/null 2>&1 || true;
	      /var/local/bin/psx -k SpringBoard >/dev/null 2>&1 || true' </dev/null
	;;
*)
	echo "usage: $0 [--check | --off | --on]" >&2
	exit 2
	;;
esac
python3 -I tools/flame-cmd.py sync >/dev/null 2>&1 || true
echo "battery percentage updated ($MODE); SpringBoard restarted"
