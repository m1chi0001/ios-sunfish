#!/bin/bash
# Build AltMarket.app (and updated shared ipa-helper) on Linux (WSL2).
# Out: work/altmarket/AltMarket.app and work/ipainstaller/ipa-helper
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/phone/altmarket
W=$ROOT/work/altmarket
export IOS_SDK=${IOS_SDK:-/opt/iPhoneOS16.5.sdk}
CC=$ROOT/tools/linux-ios-cc
SIGN=$ROOT/tools/linux-ios-sign

echo "== Rebuilding shared ipa-helper + Mach-O signing unit tests"
bash "$ROOT/tools/build-ipainstaller-linux.sh"

rm -rf "$W"
mkdir -p "$W/AltMarket.app"

echo "== Cross-compiling AltMarket (iOS arm64)"
"$CC" -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -O2 -I"$SRC" \
	"$SRC/AMModels.m" "$SRC/AMStoreManager.m" "$SRC/main.m" \
	-framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore \
	-o "$W/AltMarket.app/AltMarket"

cp "$SRC/Info.plist" "$W/AltMarket.app/Info.plist"

echo "== Generating AltMarket app icons (120x120, 180x180)"
python3 - "$W/AltMarket.app" <<'PY'
import sys
from PIL import Image, ImageDraw

out_dir = sys.argv[1]
for sz, name in [(120, "AppIcon60x60@2x.png"), (180, "AppIcon60x60@3x.png")]:
    img = Image.new("RGBA", (sz, sz))
    px = img.load()
    for y in range(sz):
        t = y / max(1, sz - 1)
        r = int(34 * (1 - t) + 10 * t)
        g = int(84 * (1 - t) + 168 * t)
        b = int(235 * (1 - t) + 190 * t)
        for x in range(sz):
            px[x, y] = (r, g, b, 255)
    draw = ImageDraw.Draw(img)
    bw = int(sz * 0.54)
    bh = int(sz * 0.44)
    bx0 = (sz - bw) // 2
    by0 = int(sz * 0.34)
    bx1 = bx0 + bw
    by1 = by0 + bh
    draw.rounded_rectangle([bx0, by0, bx1, by1], radius=max(6, sz // 11), fill=(255, 255, 255, 245))
    hw = int(sz * 0.26)
    hx0 = (sz - hw) // 2
    hx1 = hx0 + hw
    hy0 = int(sz * 0.17)
    hy1 = by0 + max(4, sz // 18)
    draw.arc([hx0, hy0, hx1, hy1 + hw // 2], start=180, end=360, fill=(255, 255, 255, 245), width=max(5, sz // 17))
    cx = sz // 2
    cy = (by0 + by1) // 2
    sw = max(3, sz // 22)
    draw.rectangle([cx - sw, by0 + sz // 12, cx + sw, cy + sz // 28], fill=(18, 128, 210, 255))
    aw = sz // 8
    draw.polygon([(cx - aw, cy + sz // 40), (cx + aw, cy + sz // 40), (cx, by1 - sz // 13)], fill=(18, 128, 210, 255))
    img.save(f"{out_dir}/{name}")
PY

"$SIGN" "$W/AltMarket.app/AltMarket" "$SRC/app-ents.plist"
echo "built $W/AltMarket.app"
