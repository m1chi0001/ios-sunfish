#!/bin/bash
# Pixel 4a (sunfish) iOS 16.7.16 + OLED bootloader installer and orchestrator.
#
# Usage:
#   tools/sunfish-install.sh <command> [options]
#
# Commands:
#   check            Check host tools, WSL2/Windows bridges, and connected device
#   ci-build         Trigger build-all-ios16.yml via gh and download artifacts
#   backup           Back up critical non-userdata partitions via ADB root/recovery
#   fetch-firmware   Download iPhone10,3 (16.7.16) IPSW & sunfish factory image
#   build-root       Build HFS+ iOS root + tweaks + zero-FILL sparse image
#   build-boot       Build ADT, SWEETXNU payload, RAM boot.img & standalone boot_b
#   flash-root       Flash userdata sparse image (DESTRUCTIVE: erases Android data)
#   boot             RAM-only boot via `fastboot boot` (safe, non-persistent)
#   flash-bootloader Flash standalone OLED bootloader to boot_b (asks YES)
#   post-install     Install SSH, Wi-Fi, Metal2, audio, sensors, BT, haptics over USB
#   auto             Run check -> ci-build -> fetch-firmware -> build-root -> build-boot -> boot
#
# Options:
#   --repo OWNER/REPO     GitHub repo for CI builds (default: origin remote or m1chi0001/ios-sunfish)
#   --kernel PATH         Path to kernel.development.sweet (default: auto-detect in work/)
#   --root-size SIZE      HFS+ root size (default: 16G)
#   --slot a|b            Target boot slot for flash-bootloader (default: b)
#   --auto                Non-interactive for safe steps (still prompts YES for flashes)
#   --confirm-destructive Skip interactive YES prompt for flash-root / flash-bootloader
#   --dry-run             Print device/flash commands without executing them
#   -h, --help            Show this help

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

RESTORE_DIR=${RESTORE_DIR:-$(cd "$ROOT/.." && pwd)/restore}
BACKUP_DIR=${BACKUP_DIR:-$(cd "$ROOT/.." && pwd)/backup}
WORK_DIR="$ROOT/work"
LOG_DIR="$ROOT/logs"

REPO=""
KERNEL_PATH=""
ROOT_SIZE="16G"
TARGET_SLOT="b"
AUTO_MODE=0
CONFIRM_DESTRUCTIVE=0
DRY_RUN=0

IS_WSL=0
if grep -qi microsoft /proc/version 2>/dev/null; then
	IS_WSL=1
fi

log()  { printf '[sunfish] %s\n' "$*"; }
warn() { printf '[sunfish WARN] %s\n' "$*" >&2; }
die()  { printf '[sunfish ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
	awk 'NR>=2 && /^#/ { sub(/^# ?/, ""); print; next } NR>=2 { exit }' "$0"
}

# Resolve fastboot / adb / gh transparently across Linux and WSL2 -> Windows .exe.
pick_tool() {
	local linux_cmd=$1 win_cmd=$2
	if command -v "$linux_cmd" >/dev/null 2>&1; then
		echo "$linux_cmd"
		return 0
	fi
	if [ "$IS_WSL" = 1 ]; then
		local found
		found=$(command -v "$win_cmd" 2>/dev/null || true)
		if [ -z "$found" ]; then
			found=$(/mnt/c/Windows/System32/cmd.exe /c "where $win_cmd" 2>/dev/null | tr -d '\r' | head -n 1 || true)
			if [ -n "$found" ]; then
				found=$(wslpath -u "$found" 2>/dev/null || true)
			fi
		fi
		if [ -n "$found" ] && [ -x "$found" ]; then
			echo "$found"
			return 0
		fi
	fi
	return 1
}

to_host_path() {
	local bin=$1 p=$2
	if [[ "$bin" == *.exe ]] && [ "$IS_WSL" = 1 ]; then
		wslpath -w "$p"
	else
		echo "$p"
	fi
}

run_cmd() {
	if [ "$DRY_RUN" = 1 ]; then
		printf '[dry-run] %s\n' "$*"
		return 0
	fi
	"$@"
}

detect_repo() {
	if [ -n "$REPO" ]; then
		echo "$REPO"
		return
	fi
	local url
	url=$(git remote get-url origin 2>/dev/null || true)
	if [[ "$url" =~ github\.com[:/]([^/]+/[^/.]+)(\.git)?$ ]]; then
		echo "${BASH_REMATCH[1]}"
		return
	fi
	echo "m1chi0001/ios-sunfish"
}

check_partition_allowed() {
	local part=$1
	case "$part" in
		userdata|boot_a|boot_b)
			return 0
			;;
		abl|abl_*|xbl|xbl_*|tz|tz_*|hyp|hyp_*|devcfg|devcfg_*|rpm|rpm_*|aop|aop_*|modem|modem_*|persist|fsg|fsc|modemst1|modemst2|vbmeta|vbmeta_*|dtbo|dtbo_*)
			die "SAFETY BLOCK: refusing to touch critical/firmware partition '$part'!"
			;;
		*)
			die "SAFETY BLOCK: partition '$part' is not in whitelist (userdata, boot_a, boot_b)."
			;;
	esac
}

require_sunfish_safe() {
	local fb
	fb=$(pick_tool fastboot fastboot.exe) || die "fastboot not found (install android-tools-fastboot or Windows Platform Tools)"
	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] would verify fastboot product=sunfish, unlocked=yes, battery-voltage>=3600mV"
		return 0
	fi
	local devs
	devs=$("$fb" devices 2>/dev/null | tr -d '\r' || true)
	echo "$devs" | grep -q "fastboot" || die "No Pixel 4a in fastboot mode. Reboot with 'adb reboot bootloader' or hold Vol- + Power."

	local prod unlocked mv_raw mv
	prod=$("$fb" getvar product 2>&1 | tr -d '\r' | sed -n 's/.*product:[[:space:]]*//p' | head -n1)
	unlocked=$("$fb" getvar unlocked 2>&1 | tr -d '\r' | sed -n 's/.*unlocked:[[:space:]]*//p' | head -n1)
	mv_raw=$("$fb" getvar battery-voltage 2>&1 | tr -d '\r' | sed -n 's/.*battery-voltage:[[:space:]]*//p' | head -n1)
	mv=$(printf '%s' "$mv_raw" | sed 's/[^0-9].*//')

	[ "$prod" = "sunfish" ] || die "SAFETY BLOCK: connected device is '$prod', expected 'sunfish'!"
	[ "$unlocked" = "yes" ] || die "SAFETY BLOCK: bootloader is not unlocked (unlocked='$unlocked')!"
	[ -n "$mv" ] || die "Could not read battery-voltage (got '$mv_raw')"
	[ "$mv" -ge 3600 ] || die "SAFETY BLOCK: battery voltage ${mv} mV < 3600 mV! Charge the phone first."
	log "Device verified: product=$prod unlocked=$unlocked battery=${mv}mV"
}

confirm_destructive() {
	local desc=$1
	if [ "$CONFIRM_DESTRUCTIVE" = 1 ]; then
		log "Confirmed via --confirm-destructive: $desc"
		return 0
	fi
	printf '\n[DESTRUCTIVE ACTION] %s\n' "$desc"
	printf 'Type YES in all caps to proceed: '
	local ans
	read -r ans
	[ "$ans" = "YES" ] || die "Aborted by user."
}

find_kernel() {
	if [ -n "$KERNEL_PATH" ]; then
		[ -f "$KERNEL_PATH" ] || die "Kernel not found: $KERNEL_PATH"
		echo "$KERNEL_PATH"
		return
	fi
	local cand
	cand=$(find "$WORK_DIR" -maxdepth 4 -name 'kernel.development.sweet' -type f 2>/dev/null | sort -V | tail -n 1 || true)
	[ -n "$cand" ] || die "No kernel.development.sweet found in $WORK_DIR. Run 'ci-build' or pass --kernel PATH."
	echo "$cand"
}

cmd_check() {
	log "Checking environment (WSL=$IS_WSL, root=$ROOT)"
	local missing=0
	for t in python3 git bash rsync gzip; do
		if command -v "$t" >/dev/null 2>&1; then
			printf '  %-18s OK (%s)\n' "$t" "$(command -v "$t")"
		else
			printf '  %-18s MISSING\n' "$t"
			missing=1
		fi
	done
	for t in clang ld.lld llvm-objcopy llvm-readelf llvm-nm gcc lz4 cpio mkfs.hfsplus fsck.hfsplus apfs-fuse; do
		if command -v "$t" >/dev/null 2>&1; then
			printf '  %-18s OK (%s)\n' "$t" "$(command -v "$t")"
		else
			printf '  %-18s MISSING (needed for local shim/root build)\n' "$t"
		fi
	done
	for pair in "fastboot fastboot.exe" "adb adb.exe" "gh gh.exe"; do
		set -- $pair
		local p
		if p=$(pick_tool "$1" "$2"); then
			printf '  %-18s OK (%s)\n' "$1" "$p"
		else
			printf '  %-18s MISSING\n' "$1"
		fi
	done
	if adb_bin=$(pick_tool adb adb.exe 2>/dev/null); then
		log "ADB devices:"
		"$adb_bin" devices -l 2>/dev/null | sed 's/^/  /' || true
	fi
	if fb_bin=$(pick_tool fastboot fastboot.exe 2>/dev/null); then
		log "Fastboot devices:"
		"$fb_bin" devices 2>/dev/null | sed 's/^/  /' || true
	fi
	[ "$missing" = 0 ] || die "Core host tools missing."
}

cmd_ci_build() {
	local gh_bin repo
	gh_bin=$(pick_tool gh gh.exe) || die "GitHub CLI (gh) not found."
	repo=$(detect_repo)
	log "Triggering build-all-ios16.yml on $repo (branch: $(git rev-parse --abbrev-ref HEAD))"
	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] $gh_bin workflow run build-all-ios16.yml --repo $repo --ref $(git rev-parse --abbrev-ref HEAD)"
		return 0
	fi
	"$gh_bin" workflow run build-all-ios16.yml --repo "$repo" --ref "$(git rev-parse --abbrev-ref HEAD)"
	sleep 4
	local run_id
	run_id=$("$gh_bin" run list --repo "$repo" --workflow build-all-ios16.yml --limit 1 --json databaseId -q '.[0].databaseId')
	[ -n "$run_id" ] || die "Could not find workflow run ID on $repo"
	log "Watching CI run $run_id..."
	"$gh_bin" run watch "$run_id" --repo "$repo" --exit-status

	mkdir -p "$WORK_DIR/ci-$run_id"
	"$gh_bin" run download "$run_id" --repo "$repo" --dir "$WORK_DIR/ci-$run_id"
	mkdir -p "$WORK_DIR/kernel-ci" "$WORK_DIR/userland-ci" "$WORK_DIR/metal2-ci" "$WORK_DIR/bootloader-ci"
	[ -d "$WORK_DIR/ci-$run_id/xnu-kernel" ] && cp -a "$WORK_DIR/ci-$run_id/xnu-kernel/." "$WORK_DIR/kernel-ci/"
	[ -d "$WORK_DIR/ci-$run_id/ios-userland" ] && cp -a "$WORK_DIR/ci-$run_id/ios-userland/." "$WORK_DIR/userland-ci/"
	[ -d "$WORK_DIR/ci-$run_id/metal2" ] && cp -a "$WORK_DIR/ci-$run_id/metal2/." "$WORK_DIR/metal2-ci/"
	[ -d "$WORK_DIR/ci-$run_id/sunfish-bootloader" ] && cp -a "$WORK_DIR/ci-$run_id/sunfish-bootloader/." "$WORK_DIR/bootloader-ci/"
	log "Artifacts downloaded into $WORK_DIR/{kernel-ci,userland-ci,metal2-ci,bootloader-ci}"
}

cmd_backup() {
	local adb_bin
	adb_bin=$(pick_tool adb adb.exe) || die "adb not found."
	mkdir -p "$BACKUP_DIR"
	log "Backing up critical partitions into $BACKUP_DIR (requires root ADB / custom recovery)..."
	local parts="boot_a boot_b dtbo_a dtbo_b vbmeta_a vbmeta_b vbmeta_system_a vbmeta_system_b persist modemst1 modemst2 fsg fsc"
	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] would dump: $parts"
		return 0
	fi
	if [ "$("$adb_bin" shell "id -u" | tr -d '\r')" != "0" ]; then
		"$adb_bin" root >/dev/null 2>&1 || true
		sleep 2
	fi
	"$adb_bin" shell "id -u" | tr -d '\r' | grep -qx "0" || die "ADB is not running as root (boot recovery / enable ADB root first)."
	for p in $parts; do
		local dst="$BACKUP_DIR/$p.img"
		if [ -s "$dst" ]; then
			log "  skip existing $p.img"
			continue
		fi
		log "  pulling /dev/block/by-name/$p -> $dst"
		"$adb_bin" exec-out "dd if=/dev/block/by-name/$p bs=4M 2>/dev/null" > "$dst" || warn "Failed to pull $p"
	done
	(cd "$BACKUP_DIR" && sha256sum *.img > SHA256SUMS)
	log "Backup complete: $BACKUP_DIR/SHA256SUMS"
}

cmd_fetch_firmware() {
	mkdir -p "$RESTORE_DIR/ipsw" "$RESTORE_DIR/factory" "$ROOT/stock"
	local ipsw_path="$RESTORE_DIR/ipsw/iPhone10,3_16.7.16_20H392_Restore.ipsw"
	local factory_zip="$RESTORE_DIR/factory/sunfish-tq3a.230805.001.s2-factory-aafe4e24.zip"
	local factory_url="https://dl.google.com/dl/android/aosp/sunfish-tq3a.230805.001.s2-factory-aafe4e24.zip"

	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] would fetch iPhone10,3 16.7.16 IPSW -> $ipsw_path"
		log "[dry-run] would fetch sunfish factory zip -> $factory_url"
		return 0
	fi

	if [ ! -s "$ipsw_path" ]; then
		log "Querying ipsw.me API for iPhone10,3 build 20H392 (iOS 16.7.16)..."
		local ipsw_url
		ipsw_url=$(curl -fsSL "https://api.ipsw.me/v4/ipsw/iPhone10,3/20H392" | python3 -c "import json,sys; print(json.load(sys.stdin)['url'])")
		[ -n "$ipsw_url" ] || die "Could not resolve IPSW URL from ipsw.me"
		log "Downloading $ipsw_url..."
		curl -fL -C - -o "$ipsw_path.part" "$ipsw_url"
		mv "$ipsw_path.part" "$ipsw_path"
	else
		log "IPSW already present: $ipsw_path"
	fi

	if [ ! -s "$factory_zip" ]; then
		log "Downloading Google sunfish factory image ($factory_url)..."
		curl -fL -C - -o "$factory_zip.part" "$factory_url"
		mv "$factory_zip.part" "$factory_zip"
	else
		log "Factory zip already present: $factory_zip"
	fi

	# Extract stock/dtb from factory boot.img if missing.
	if [ ! -s "$ROOT/stock/dtb" ]; then
		log "Extracting stock boot.img and DTB from factory zip..."
		local tmp_ext
		tmp_ext=$(mktemp -d)
		python3 - "$factory_zip" "$tmp_ext" <<'EOF'
import os, sys, zipfile
fzip, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(fzip) as z:
    inner_name = next(n for n in z.namelist() if n.endswith(".zip") and "image-sunfish" in n)
    inner_path = z.extract(inner_name, out)
with zipfile.ZipFile(inner_path) as iz:
    iz.extract("boot.img", out)
EOF
		python3 "$ROOT/tools/unpack_bootv2.py" "$tmp_ext/boot.img" "$tmp_ext/unpacked"
		cp "$tmp_ext/unpacked/dtb" "$ROOT/stock/dtb"
		rm -rf "$tmp_ext"
		log "Saved stock DTB -> $ROOT/stock/dtb"
	fi
}

cmd_build_root() {
	local ipsw_path="$RESTORE_DIR/ipsw/iPhone10,3_16.7.16_20H392_Restore.ipsw"
	local dmg_dir="$RESTORE_DIR/ipsw/unpacked"
	local raw_img="$RESTORE_DIR/ios16-root.img"
	local simg_img="$RESTORE_DIR/ios16-root.simg"

	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] would unpack IPSW DMGs, run tools/mkiosroot.sh, sweet-root-tweaks.py, simg-sunfish.py"
		return 0
	fi
	[ -s "$ipsw_path" ] || die "IPSW missing: $ipsw_path (run fetch-firmware first)"
	for t in apfs-fuse mkfs.hfsplus fsck.hfsplus rsync; do
		command -v "$t" >/dev/null 2>&1 || die "Missing $t (run: sudo apt install apfs-fuse hfsprogs rsync)"
	done

	mkdir -p "$dmg_dir"
	if [ ! -f "$dmg_dir/BuildManifest.plist" ]; then
		log "Extracting IPSW DMGs into $dmg_dir..."
		python3 - "$ipsw_path" "$dmg_dir" <<'EOF'
import os, plistlib, sys, zipfile
ipsw, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(ipsw) as z:
    z.extract("BuildManifest.plist", out)
    bm = plistlib.load(open(os.path.join(out, "BuildManifest.plist"), "rb"))
    ident = bm["BuildIdentities"][0]["Manifest"]
    for key in ("OS", "Cryptex1,SystemOS", "Cryptex1,AppOS"):
        rel = ident[key]["Info"]["Path"]
        if not os.path.exists(os.path.join(out, rel)):
            print("Extracting", key, rel)
            z.extract(rel, out)
EOF
	fi

	local os_dmg sys_dmg app_dmg
	os_dmg=$(python3 -c "import plistlib; bm=plistlib.load(open('$dmg_dir/BuildManifest.plist','rb')); print('$dmg_dir/' + bm['BuildIdentities'][0]['Manifest']['OS']['Info']['Path'])")
	sys_dmg=$(python3 -c "import plistlib; bm=plistlib.load(open('$dmg_dir/BuildManifest.plist','rb')); print('$dmg_dir/' + bm['BuildIdentities'][0]['Manifest']['Cryptex1,SystemOS']['Info']['Path'])")
	app_dmg=$(python3 -c "import plistlib; bm=plistlib.load(open('$dmg_dir/BuildManifest.plist','rb')); print('$dmg_dir/' + bm['BuildIdentities'][0]['Manifest']['Cryptex1,AppOS']['Info']['Path'])")

	if [ ! -s "$raw_img" ]; then
		log "Building HFS+ root ($ROOT_SIZE) via tools/mkiosroot.sh..."
		"$ROOT/tools/mkiosroot.sh" "$os_dmg" "$sys_dmg" "$app_dmg" "$raw_img" "$ROOT_SIZE"
		log "Applying tools/sweet-root-tweaks.py..."
		local mnt
		mnt=$(mktemp -d)
		sudo mount -t hfsplus -o loop,force "$raw_img" "$mnt"
		sudo python3 "$ROOT/tools/sweet-root-tweaks.py" "$mnt"
		sudo umount "$mnt"
		rmdir "$mnt"
		sudo fsck.hfsplus -f -y "$raw_img" || true
		sudo fsck.hfsplus -f -n "$raw_img"
	fi

	log "Generating zero-FILL Android sparse image -> $simg_img"
	python3 "$ROOT/tools/simg-sunfish.py" "$raw_img" "$simg_img" --force --stats --verify
}

cmd_build_boot() {
	local kernel
	kernel=$(find_kernel)
	[ -s "$ROOT/stock/dtb" ] || die "Missing $ROOT/stock/dtb (run fetch-firmware first)"
	mkdir -p "$WORK_DIR/boot"
	local adt="$WORK_DIR/boot/sunfish-hi.adt"
	local payload="$WORK_DIR/boot/ios16.payload"
	local ram_img="$WORK_DIR/boot/ios16-ram.img"
	local sa_img="$WORK_DIR/boot/sunfish-bootloader-b.img"

	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] would build ADT ($adt), payload ($payload), RAM img ($ram_img), standalone ($sa_img)"
		return 0
	fi

	python3 -I "$ROOT/tools/mkadt.py" "$adt" --highmem
	local rtc_off="0"
	if [ -s "$WORK_DIR/rtc-offset" ]; then
		rtc_off=$(cat "$WORK_DIR/rtc-offset")
	else
		warn "work/rtc-offset missing; using sweetrtcoff=0 for initial bring-up (calibrate later with tools/flame-rtc.py)"
	fi

	local cmdline="debug=0xc serial=3 cpus=8 keepsyms=1 -enable_kprintf_spam -noprogress rd=ufsroot0 ufsrw=1 rootrw=1 unentitled_ios_sim_launch=1 ignition_level=1 wdt_test=no_user_checkin launchd_unsecure_cache=1 wdt=-1 sweetrtcoff=$rtc_off"
	local gpufw_args=()
	if [ -d "$RESTORE_DIR/fw/gpu" ]; then
		gpufw_args=(--gpufw "$RESTORE_DIR/fw/gpu")
	fi
	python3 -I "$ROOT/tools/mkpayload.py" "$kernel" "$adt" "$payload" --cmdline "$cmdline" "${gpufw_args[@]}"

	log "Building RAM-boot image -> $ram_img"
	"$ROOT/shim/build.sh" "$payload" "$ram_img"
	log "Building standalone boot_b image -> $sa_img"
	STANDALONE=1 "$ROOT/shim/build.sh" "$payload" "$sa_img"
	python3 "$ROOT/tools/avb_footer.py" verify --image "$ram_img"
	python3 "$ROOT/tools/avb_footer.py" verify --image "$sa_img"
}

cmd_flash_root() {
	local simg="$RESTORE_DIR/ios16-root.simg"
	[ -s "$simg" ] || [ "$DRY_RUN" = 1 ] || die "Sparse root not found: $simg"
	check_partition_allowed "userdata"
	require_sunfish_safe
	confirm_destructive "This will FLASH userdata with $simg and ERASE ALL Android data!"
	local fb simg_host
	fb=$(pick_tool fastboot fastboot.exe)
	simg_host=$(to_host_path "$fb" "$simg")
	run_cmd "$fb" -S 256M flash userdata "$simg_host"
}

cmd_boot() {
	local img="${1:-$WORK_DIR/boot/ios16-ram.img}"
	[ -s "$img" ] || [ "$DRY_RUN" = 1 ] || die "Boot image not found: $img (run build-boot first)"
	require_sunfish_safe
	local fb img_host
	fb=$(pick_tool fastboot fastboot.exe)
	img_host=$(to_host_path "$fb" "$img")
	log "RAM-only boot (nothing flashed): $img"
	run_cmd "$fb" boot "$img_host"
}

cmd_flash_bootloader() {
	local part="boot_${TARGET_SLOT}"
	local img="$WORK_DIR/boot/sunfish-bootloader-b.img"
	[ -s "$img" ] || [ "$DRY_RUN" = 1 ] || die "Standalone image not found: $img (run build-boot first)"
	check_partition_allowed "$part"
	require_sunfish_safe
	confirm_destructive "This will FLASH partition '$part' with $img."
	local fb img_host
	fb=$(pick_tool fastboot fastboot.exe)
	img_host=$(to_host_path "$fb" "$img")
	run_cmd "$fb" flash "$part" "$img_host"
}

cmd_post_install() {
	log "Running post-install phone setup over USB-ECM SSH (192.168.7.2)..."
	if [ "$DRY_RUN" = 1 ]; then
		log "[dry-run] would run sunfish-install-ssh.sh, wifi, metal2, setup-phone, bt, btbridge, sensors, haptics, speed"
		return 0
	fi
	"$ROOT/tools/sunfish-install-ssh.sh"
	"$ROOT/tools/sunfish-dropbear-early.sh"
	"$ROOT/tools/sunfish-setup-phone.sh"
	[ -x "$ROOT/tools/sunfish-install-btbridge.sh" ] && "$ROOT/tools/sunfish-install-btbridge.sh" || true
	log "Post-install base complete. Configure Wi-Fi (/var/local/wlan.conf) and reboot."
}

# --- Argument parsing ---
[ $# -ge 1 ] || { usage; exit 2; }
case "$1" in
	-h|--help) usage; exit 0 ;;
esac
CMD=$1
shift

while [ $# -gt 0 ]; do
	case "$1" in
		--repo) REPO=$2; shift 2 ;;
		--kernel) KERNEL_PATH=$2; shift 2 ;;
		--root-size) ROOT_SIZE=$2; shift 2 ;;
		--slot) TARGET_SLOT=$2; shift 2 ;;
		--auto) AUTO_MODE=1; shift ;;
		--confirm-destructive) CONFIRM_DESTRUCTIVE=1; shift ;;
		--dry-run) DRY_RUN=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) die "Unknown option: $1" ;;
	esac
done

case "$CMD" in
	check) cmd_check ;;
	ci-build) cmd_ci_build ;;
	backup) cmd_backup ;;
	fetch-firmware) cmd_fetch_firmware ;;
	build-root) cmd_build_root ;;
	build-boot) cmd_build_boot ;;
	flash-root) cmd_flash_root ;;
	boot) cmd_boot ;;
	flash-bootloader) cmd_flash_bootloader ;;
	post-install) cmd_post_install ;;
	auto)
		cmd_check
		cmd_ci_build
		cmd_fetch_firmware
		cmd_build_root
		cmd_build_boot
		log "Build pipeline finished! Next destructive step is 'flash-root', then 'boot'."
		;;
	*)
		usage
		die "Unknown command: $CMD"
		;;
esac
