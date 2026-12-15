#!/bin/bash
# Build IPAInstaller.app and ipa-helper on Linux (WSL2), plus run host unit tests for Mach-O signing.
# Out: work/ipainstaller/IPAInstaller.app and work/ipainstaller/ipa-helper
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/phone/ipainstaller
W=$ROOT/work/ipainstaller
CC=$ROOT/tools/linux-ios-cc
SIGN=$ROOT/tools/linux-ios-sign

rm -rf "$W"
mkdir -p "$W/IPAInstaller.app"

echo "== Cross-compiling ipa-helper (iOS arm64)"
"$CC" -Wall -Wextra -Werror -O2 -I"$SRC" \
	"$SRC/macho_sign.c" "$SRC/ipa_helper.c" \
	-lz -framework CoreFoundation \
	-o "$W/ipa-helper"

echo "== Cross-compiling IPAInstaller (iOS arm64)"
"$CC" -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -O2 \
	"$SRC/main.m" \
	-framework UIKit -framework Foundation \
	-o "$W/IPAInstaller.app/IPAInstaller"

cp "$SRC/Info.plist" "$W/IPAInstaller.app/Info.plist"

echo "== Generating app icons (120x120, 180x180)"
python3 - "$W/IPAInstaller.app" <<'PY'
import sys
from PIL import Image, ImageDraw

out_dir = sys.argv[1]
for sz, name in [(120, "AppIcon60x60@2x.png"), (180, "AppIcon60x60@3x.png")]:
    img = Image.new("RGBA", (sz, sz), (16, 108, 224, 255))
    draw = ImageDraw.Draw(img)
    pad = sz // 7
    draw.rounded_rectangle([pad, pad, sz - pad, sz - pad], radius=sz // 5, outline=(255, 255, 255, 240), width=max(4, sz // 22))
    cx, cy = sz // 2, sz // 2
    shaft_w = max(4, sz // 14)
    draw.rectangle([cx - shaft_w, sz // 4, cx + shaft_w, cy + sz // 12], fill=(255, 255, 255, 255))
    hw = sz // 5
    draw.polygon([(cx - hw, cy + sz // 20), (cx + hw, cy + sz // 20), (cx, cy + sz // 4)], fill=(255, 255, 255, 255))
    tray_y = sz - pad - sz // 9
    draw.rectangle([pad + sz // 10, tray_y, sz - pad - sz // 10, tray_y + max(4, sz // 18)], fill=(255, 255, 255, 240))
    img.save(f"{out_dir}/{name}")
PY

echo "== Signing test sample (before ldid) & running host unit tests"
cp "$W/ipa-helper" "$W/ipa-helper.unsigned"
"$CC" -O2 -I"$SRC" -D__APPLE__ -c -o /dev/null "$SRC/macho_sign.c" 2>/dev/null || true

"$SIGN" "$W/ipa-helper" "$SRC/helper-ents.plist"
"$SIGN" "$W/IPAInstaller.app/IPAInstaller" "$SRC/app-ents.plist"

cc -Wall -Wextra -Werror -O2 -I"$SRC" \
	"$SRC/test_macho_sign.c" "$SRC/macho_sign.c" \
	-lcrypto -o "$W/test_macho_sign"
"$W/test_macho_sign" "$W/ipa-helper.unsigned" "$W/ipa-helper"
rm -f "$W/ipa-helper.unsigned" "$W/test_macho_sign"

echo "built $W/IPAInstaller.app and $W/ipa-helper"
