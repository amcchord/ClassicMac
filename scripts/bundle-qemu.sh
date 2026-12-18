#!/usr/bin/env bash
#
# bundle-qemu.sh - Build the SwiftUI app and assemble a self-contained
# ClassicMac.app for Apple Silicon: the app binary, the custom qemu-system-m68k,
# qemu-system-ppc and qemu-img, the enhanced framebuffer firmware, the Quadra
# 800 ROM, the OpenBIOS PPC firmware, and all required dynamic libraries
# (relocated with dylibbundler), code-signed so QEMU's JIT runs on Apple
# Silicon.
#
# Idempotent: the app bundle is rebuilt from scratch on every run.
#
# Environment overrides (defaults unchanged):
#   APP_VERSION / APP_BUILD_VERSION  CFBundleShortVersionString / CFBundleVersion
#   DIST_DIR                         output directory (default dist/); the app is
#                                    always DIST_DIR/ClassicMac.app
#   VENDOR_DIR                       prepared engines and licenses (read in place)
#   QEMU_VENDOR_DIR                  independently prepared QEMU source/build
#   TOOLS_CD_SRC                     Tools CD image (default dist/ClassicMacTools.iso)
#   SIGN_IDENTITY                    signing identity, "-" for ad-hoc

set -euo pipefail
export COPYFILE_DISABLE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_SRC_DIR="$ROOT_DIR/app"
VENDOR_DIR="${VENDOR_DIR:-$ROOT_DIR/vendor}"
QEMU_VENDOR_DIR="${QEMU_VENDOR_DIR:-$VENDOR_DIR/qemu}"
QEMU_BUILD_DIR="$QEMU_VENDOR_DIR/build"
QEMU_PCBIOS_DIR="$QEMU_VENDOR_DIR/pc-bios"
ROM_SRC="$ROOT_DIR/Resources/Quadra800.rom"
ICON_PNG="$ROOT_DIR/Resources/AppIcon.png"
ICON_DOC="$ROOT_DIR/Resources/AppIcon.icon"
DECLROM_SRC="$ROOT_DIR/shared/declrom"
NDRVLOADER_SRC="$ROOT_DIR/shared/ndrvloader"
PRAMSEED_SRC="$ROOT_DIR/shared/pram-seed.img"
ENTITLEMENTS="$ROOT_DIR/scripts/qemu.entitlements"
THIRD_PARTY_NOTICES="$ROOT_DIR/THIRD_PARTY_NOTICES.md"
BROWSER_SRC="$ROOT_DIR/browser"

DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
FINAL_APP="$DIST_DIR/ClassicMac.app"
BUNDLE_LOCK_DIR="$DIST_DIR/.bundle-qemu.lock"
BUNDLE_STAGE_DIR=""
BUNDLE_PREVIOUS_APP=""
BUNDLE_LOCK_HELD=0

[ -f "$ROOT_DIR/VERSION" ] || { printf '\nERROR: VERSION file not found.\n' >&2; exit 1; }
DEFAULT_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
[ -n "$DEFAULT_VERSION" ] || { printf '\nERROR: VERSION file is empty.\n' >&2; exit 1; }
APP_VERSION="${APP_VERSION:-$DEFAULT_VERSION}"
APP_BUILD_VERSION="${APP_BUILD_VERSION:-$DEFAULT_VERSION}"
BUNDLE_ID="com.classicmac.emulator"

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

# Packaging is transactional: only the final promotion below may replace the
# public app path. Everything before it operates in a same-volume staging
# directory, and the atomic mkdir lock prevents two packagers from mutating the
# staging/final paths concurrently. Keep cleanup restricted to the exact hidden
# paths owned by this invocation.
cleanup_bundle() {
  local status=$?
  trap - EXIT HUP INT TERM
  set +e

  # If promotion moved the previous app aside but did not install the new app,
  # put the known-good app back before removing the staging directory.
  if [ -n "$BUNDLE_PREVIOUS_APP" ] && [ -e "$BUNDLE_PREVIOUS_APP" ] && \
     [ ! -e "$FINAL_APP" ]; then
    mv "$BUNDLE_PREVIOUS_APP" "$FINAL_APP"
  fi

  if [ -n "$BUNDLE_STAGE_DIR" ]; then
    case "$BUNDLE_STAGE_DIR" in
      "$DIST_DIR"/.bundle-qemu.stage.*)
        rm -rf -- "$BUNDLE_STAGE_DIR"
        ;;
      *)
        printf '\nWARNING: Refusing to clean unexpected staging path: %s\n' \
          "$BUNDLE_STAGE_DIR" >&2
        ;;
    esac
  fi

  if [ "$BUNDLE_LOCK_HELD" -eq 1 ]; then
    rm -f -- "$BUNDLE_LOCK_DIR/owner"
    rmdir -- "$BUNDLE_LOCK_DIR" 2>/dev/null
  fi

  exit "$status"
}

trap cleanup_bundle EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$DIST_DIR"
if ! mkdir "$BUNDLE_LOCK_DIR" 2>/dev/null; then
  LOCK_OWNER="$(sed -n '1p' "$BUNDLE_LOCK_DIR/owner" 2>/dev/null || true)"
  if [ -n "$LOCK_OWNER" ]; then
    die "Another bundle-qemu.sh invocation holds $BUNDLE_LOCK_DIR (PID $LOCK_OWNER). Wait for it to finish, then retry."
  fi
  die "Another bundle-qemu.sh invocation holds $BUNDLE_LOCK_DIR. Wait for it to finish, then retry."
fi
BUNDLE_LOCK_HELD=1
printf '%s\n' "$$" > "$BUNDLE_LOCK_DIR/owner"

BUNDLE_STAGE_DIR="$(mktemp -d "$DIST_DIR/.bundle-qemu.stage.XXXXXX")"
APP="$BUNDLE_STAGE_DIR/ClassicMac.app"
CONTENTS="$APP/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
QEMU_DEST="$RES_DIR/qemu"
PCBIOS_DEST="$QEMU_DEST/pc-bios"
HELPERS_DIR="$CONTENTS/Helpers"
# The emulator binaries live inside per-family helper app bundles so the
# running machine appears in the Dock and app switcher as "Quadra 800" /
# "Power Mac G4" with a proper icon, not as a bare qemu-system executable.
PC_APP="$HELPERS_DIR/Windows PC.app"
QUADRA_APP="$HELPERS_DIR/Quadra 800.app"
PPC_APP="$HELPERS_DIR/Power Mac G4.app"
OSX_APP="$HELPERS_DIR/Power Mac G4 for OS X.app"
OSX_ENGINE="$VENDOR_DIR/qemu-osx/build/qemu-system-ppc"
OSX_FIRMWARE="$ROOT_DIR/osx/firmware"
G5_APP="$HELPERS_DIR/Power Mac G5.app"
G5_ENGINE="$VENDOR_DIR/qemu-g5/build/qemu-system-ppc64"
G5_FIRMWARE="$ROOT_DIR/g5/firmware"
COPLAND_APP="$HELPERS_DIR/Power Mac 7500.app"
COPLAND_BIN="$VENDOR_DIR/dingusppc/build/bin/dingusppc.app/Contents/MacOS/dingusppc"

# ---------------------------------------------------------------------------
# 0. Preconditions
# ---------------------------------------------------------------------------
[ -x "$OSX_ENGINE" ] || die "Mac OS X engine missing. Run scripts/build-osx-qemu.sh first."
[ -x "$G5_ENGINE" ] || die "Power Mac G5 engine missing. Run scripts/build-g5-qemu.sh first."
for g5_fw in openbios-ppc64-g5 vgabios-stdvga.bin qemu_vga.ndrv; do
  [ -f "$G5_FIRMWARE/$g5_fw" ] || die "g5/firmware/$g5_fw not found."
done
[ -d "$VENDOR_DIR/qemu-g5/pc-bios/keymaps" ] || die "G5 QEMU keymaps not found. Run scripts/build-g5-qemu.sh first."
[ -x "$COPLAND_BIN" ] || die "Copland engine missing. Run scripts/build-copland.sh first."
[ -x "$QEMU_BUILD_DIR/qemu-system-m68k" ] || die "qemu-system-m68k not found. Run scripts/build-qemu.sh first."
[ -x "$QEMU_BUILD_DIR/qemu-system-ppc" ] || die "qemu-system-ppc not found. Run scripts/build-qemu.sh first."
[ -x "$QEMU_BUILD_DIR/qemu-img" ] || die "qemu-img not found. Run scripts/build-qemu.sh first."
# Firmware the emulated machines load at runtime from the -L directory:
#   mac_qfb.rom        - Quadra enhanced framebuffer declaration ROM
#   openbios-ppc       - Power Mac boot firmware (screamer-aware build)
#   vgabios-stdvga.bin - VGA option ROM for the mac99 std VGA display
#   qemu_vga.ndrv      - Mac OS video driver OpenBIOS hands to the guest
#                        (ClassicMac build from ppcvid/ with live host-window
#                        resizing; installed by build-qemu.sh)
#   keymaps/            - QEMU keyboard maps required by the VNC input path
PCBIOS_FILES=(bios-256k.bin kvmvapic.bin vgabios-cirrus.bin mac_qfb.rom openbios-ppc vgabios-stdvga.bin qemu_vga.ndrv)
for fw in "${PCBIOS_FILES[@]}"; do
  [ -f "$QEMU_PCBIOS_DIR/$fw" ] || die "$fw firmware not found. Run scripts/build-qemu.sh first."
done
[ -d "$QEMU_PCBIOS_DIR/keymaps" ] || die "QEMU keymaps not found. Run scripts/build-qemu.sh first."
[ -f "$ROM_SRC" ] || die "Quadra800.rom not found in Resources/."
[ -f "$ICON_PNG" ] || die "AppIcon.png not found in Resources/."
[ -f "$ICON_DOC/icon.json" ] || die "AppIcon.icon (Icon Composer document) not found in Resources/."
[ -f "$ROOT_DIR/Resources/MachineIcon.icns" ] || die "MachineIcon.icns not found in Resources/."
[ -f "$DECLROM_SRC" ] || die "shared/declrom (classicvirtio declaration ROM) not found."
[ -f "$NDRVLOADER_SRC" ] || die "shared/ndrvloader (classicvirtio PPC driver loader) not found."
[ -f "$PRAMSEED_SRC" ] || die "shared/pram-seed.img (PRAM seed) not found."
[ -f "$THIRD_PARTY_NOTICES" ] || die "THIRD_PARTY_NOTICES.md not found."
[ -f "$BROWSER_SRC/index.html" ] || die "Browser display index is missing."
[ -f "$BROWSER_SRC/novnc/core/rfb.js" ] || die "Bundled noVNC client is missing."
[ -f "$BROWSER_SRC/novnc/LICENSE.txt" ] || die "Bundled noVNC license is missing."
[ -f "$BROWSER_SRC/novnc/vendor/pako/LICENSE" ] || die "Bundled pako license is missing."
[ -f "$QEMU_VENDOR_DIR/LICENSE" ] || die "QEMU LICENSE not found. Run scripts/build-qemu.sh first."
[ -f "$QEMU_VENDOR_DIR/COPYING" ] || die "QEMU GPL license not found. Run scripts/build-qemu.sh first."
[ -f "$QEMU_VENDOR_DIR/COPYING.LIB" ] || die "QEMU LGPL license not found. Run scripts/build-qemu.sh first."
command -v dylibbundler >/dev/null 2>&1 || die "dylibbundler is required (brew install dylibbundler)."

# ---------------------------------------------------------------------------
# 1. Build the SwiftUI app (release)
# ---------------------------------------------------------------------------
log "Building ClassicMac app (release)"
( cd "$APP_SRC_DIR" && swift build -c release )
APP_BIN="$APP_SRC_DIR/.build/release/ClassicMac"
NETHELPER_BIN="$APP_SRC_DIR/.build/release/ClassicMacNetHelper"
[ -x "$APP_BIN" ] || die "Swift build did not produce the ClassicMac executable."
[ -x "$NETHELPER_BIN" ] || die "Swift build did not produce the ClassicMacNetHelper executable."

# ---------------------------------------------------------------------------
# 2. Assemble the .app skeleton in the private staging directory
# ---------------------------------------------------------------------------
log "Assembling staged app at $APP"
[ ! -e "$APP" ] || die "Staging app path already exists: $APP"
mkdir -p "$MACOS_DIR" "$QEMU_DEST" "$PCBIOS_DEST"
mkdir -p "$PC_APP/Contents/MacOS" "$PC_APP/Contents/Frameworks" "$PC_APP/Contents/Resources"
mkdir -p "$QUADRA_APP/Contents/MacOS" "$QUADRA_APP/Contents/Frameworks" "$QUADRA_APP/Contents/Resources"
mkdir -p "$PPC_APP/Contents/MacOS" "$PPC_APP/Contents/Frameworks" "$PPC_APP/Contents/Resources"

mkdir -p "$OSX_APP/Contents/MacOS" "$OSX_APP/Contents/Frameworks" "$OSX_APP/Contents/Resources"
cp "$OSX_ENGINE" "$OSX_APP/Contents/MacOS/"
cp "$ROOT_DIR/Resources/MachineIcon.icns" "$OSX_APP/Contents/Resources/MachineIcon.icns"
mkdir -p "$RES_DIR/qemu-osx"
for file in openbios-ppc-osx macosx-flash-seed.img qemu_vga.ndrv; do
  cp "$OSX_FIRMWARE/$file" "$RES_DIR/qemu-osx/"
done
ditto --norsrc "$VENDOR_DIR/qemu-osx/pc-bios/keymaps" "$RES_DIR/qemu-osx/keymaps"

mkdir -p "$G5_APP/Contents/MacOS" "$G5_APP/Contents/Frameworks" "$G5_APP/Contents/Resources"
cp "$G5_ENGINE" "$G5_APP/Contents/MacOS/qemu-system-ppc64"
cp "$ROOT_DIR/Resources/MachineIcon.icns" "$G5_APP/Contents/Resources/MachineIcon.icns"
mkdir -p "$RES_DIR/qemu-g5"
for file in openbios-ppc64-g5 vgabios-stdvga.bin qemu_vga.ndrv; do
  cp "$G5_FIRMWARE/$file" "$RES_DIR/qemu-g5/"
done
ditto --norsrc "$VENDOR_DIR/qemu-g5/pc-bios/keymaps" "$RES_DIR/qemu-g5/keymaps"

mkdir -p "$COPLAND_APP/Contents/MacOS" "$COPLAND_APP/Contents/Resources" "$COPLAND_APP/Contents/Frameworks"
cp "$COPLAND_BIN" "$COPLAND_APP/Contents/MacOS/dingusppc"
cp "$ROOT_DIR/Resources/MachineIcon.icns" "$COPLAND_APP/Contents/Resources/MachineIcon.icns"
cp "$ROOT_DIR/copland/runtime-libraries.json" "$COPLAND_APP/Contents/Resources/release-libraries.json"
cp "$APP_BIN" "$MACOS_DIR/ClassicMac"
mkdir -p "$CONTENTS/Library/HelperTools" "$CONTENTS/Library/LaunchDaemons"
cp "$NETHELPER_BIN" "$CONTENTS/Library/HelperTools/ClassicMacNetHelper"
cp "$APP_SRC_DIR/Resources/com.classicmac.nethelper.plist" "$CONTENTS/Library/LaunchDaemons/com.classicmac.nethelper.plist"
cp "$QEMU_BUILD_DIR/qemu-system-i386" "$PC_APP/Contents/MacOS/"
cp "$QEMU_BUILD_DIR/qemu-system-m68k" "$QUADRA_APP/Contents/MacOS/"
cp "$QEMU_BUILD_DIR/qemu-img" "$QUADRA_APP/Contents/MacOS/"
cp "$QEMU_BUILD_DIR/qemu-system-ppc" "$PPC_APP/Contents/MacOS/"
cp "$ROOT_DIR/Resources/MachineIcon.icns" "$PC_APP/Contents/Resources/MachineIcon.icns"
cp "$ROOT_DIR/Resources/MachineIcon.icns" "$QUADRA_APP/Contents/Resources/MachineIcon.icns"
cp "$ROOT_DIR/Resources/MachineIcon.icns" "$PPC_APP/Contents/Resources/MachineIcon.icns"
cp "$ROM_SRC" "$RES_DIR/Quadra800.rom"

# App icon, two generations of it:
#
# 1) Legacy AppIcon.icns for macOS 15 and earlier - always derived fresh from
#    the full-bleed master PNG, whose artwork must cover the entire 1024x1024
#    canvas (its own rounded-rect shape included). A pre-shrunken icns once
#    crept in here and macOS responded by drawing the undersized art on its
#    own synthesized backdrop - the "growing grey border" - so the icns is
#    regenerated from the master on every bundle instead of being a second,
#    driftable copy in the repo.
log "Generating AppIcon.icns from Resources/AppIcon.png"
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
for spec in \
  "16 icon_16x16" \
  "32 icon_16x16@2x" \
  "32 icon_32x32" \
  "64 icon_32x32@2x" \
  "128 icon_128x128" \
  "256 icon_128x128@2x" \
  "256 icon_256x256" \
  "512 icon_256x256@2x" \
  "512 icon_512x512" \
  "1024 icon_512x512@2x"; do
  read -r icon_size icon_name <<< "$spec"
  if ! sips -z "$icon_size" "$icon_size" "$ICON_PNG" \
    --out "$ICONSET_DIR/$icon_name.png" >/dev/null; then
    die "Failed to scale AppIcon.png to ${icon_size}x${icon_size}"
  fi
done
iconutil --convert icns -o "$RES_DIR/AppIcon.icns" "$ICONSET_DIR" || die "iconutil failed to build AppIcon.icns"
rm -rf "$(dirname "$ICONSET_DIR")"

# 2) Liquid Glass icon for macOS 26 (Tahoe) and later, compiled from the Icon
#    Composer document Resources/AppIcon.icon into Assets.car and referenced
#    by CFBundleIconName. Without this, macOS 26 refuses the legacy icns as-is
#    and renders it shrunken on a synthesized squircle backdrop ("icon jail"),
#    no matter how the icns artwork is shaped. Compiling needs actool from a
#    full Xcode 26 install; when it is unavailable the build still succeeds
#    with the legacy icon only (and the jailed look on Tahoe).
ICON_NAME_PLIST=""
ACTOOL_OUT="$(mktemp -d)"
if xcrun actool "$ICON_DOC" --compile "$ACTOOL_OUT" \
     --output-format human-readable-text \
     --output-partial-info-plist "$ACTOOL_OUT/partial.plist" \
     --app-icon AppIcon --include-all-app-icons \
     --enable-on-demand-resources NO \
     --development-region en \
     --target-device mac \
     --minimum-deployment-target 26.0 \
     --platform macosx >/dev/null 2>&1 && [ -f "$ACTOOL_OUT/Assets.car" ]; then
  log "Compiling Liquid Glass icon (Assets.car) from Resources/AppIcon.icon"
  cp "$ACTOOL_OUT/Assets.car" "$RES_DIR/Assets.car"
  ICON_NAME_PLIST="	<key>CFBundleIconName</key>
	<string>AppIcon</string>"
else
  log "WARNING: actool unavailable or failed; skipping the macOS 26 Liquid Glass icon (app will show the legacy icon on a synthesized backdrop). Install full Xcode 26 to fix."
fi
rm -rf "$ACTOOL_OUT"
for fw in "${PCBIOS_FILES[@]}"; do
  if [ "$fw" = "qemu_vga.ndrv" ]; then
    cp "$ROOT_DIR/ppcvid/qemu_vga.ndrv" "$PCBIOS_DEST/$fw"
  else
    cp "$QEMU_PCBIOS_DIR/$fw" "$PCBIOS_DEST/"
  fi
done
ditto --norsrc "$QEMU_PCBIOS_DIR/keymaps" "$PCBIOS_DEST/keymaps"
cp "$DECLROM_SRC" "$RES_DIR/declrom"
cp "$NDRVLOADER_SRC" "$RES_DIR/ndrvloader"
cp "$PRAMSEED_SRC" "$RES_DIR/pram-seed.img"
ditto --norsrc "$BROWSER_SRC" "$RES_DIR/Browser"
ditto --norsrc "$ROOT_DIR/Resources/Iconfactory" "$RES_DIR/Iconfactory"

# Third-party notices and license texts for QEMU, its firmware, and every
# Homebrew library copied into the self-contained helper apps below.
LICENSES_DIR="$RES_DIR/Licenses"
mkdir -p "$LICENSES_DIR"
cp "$ROOT_DIR/copland/CLI11-LICENSE.txt" "$LICENSES_DIR/CLI11.txt"
cp "$ROOT_DIR/platinum/fonts/LICENSE-fonts.txt" "$LICENSES_DIR/Platinum-fonts.txt"
cp "$ROOT_DIR/platinum/icons/LICENSE-icons.txt" "$LICENSES_DIR/Platinum-icons.txt"
cp "$ROOT_DIR/platinum/macos-icons/README.txt" "$LICENSES_DIR/MacOS-icons.txt"
cp "$ROOT_DIR/platinum/macos-icons/manifest.json" "$LICENSES_DIR/MacOS-icon-provenance.json"
cp "$VENDOR_DIR/dingusppc/LICENSE" "$LICENSES_DIR/DingusPPC-GPL-3.0.txt"
cp "$VENDOR_DIR/SDL2/LICENSE.txt" "$LICENSES_DIR/SDL2.txt"
cp "$VENDOR_DIR/dingusppc/thirdparty/capstone/LICENSE.TXT" "$LICENSES_DIR/Capstone.txt"
cp "$VENDOR_DIR/dingusppc/thirdparty/capstone/LICENSE_LLVM.TXT" "$LICENSES_DIR/Capstone-LLVM.txt"
cp "$VENDOR_DIR/dingusppc/thirdparty/cubeb/LICENSE" "$LICENSES_DIR/cubeb.txt"
cp "$THIRD_PARTY_NOTICES" "$RES_DIR/ThirdPartyNotices.md"
cp "$QEMU_VENDOR_DIR/LICENSE" "$LICENSES_DIR/QEMU-LICENSE.txt"
cp "$QEMU_VENDOR_DIR/COPYING" "$LICENSES_DIR/GPL-2.0.txt"
cp "$QEMU_VENDOR_DIR/COPYING.LIB" "$LICENSES_DIR/LGPL-2.1.txt"
cp "$BROWSER_SRC/novnc/LICENSE.txt" "$LICENSES_DIR/noVNC-MPL-2.0.txt"
cp "$BROWSER_SRC/novnc/vendor/pako/LICENSE" "$LICENSES_DIR/pako-MIT.txt"

copy_brew_license() {
  local formula="$1" source_name="$2" destination_name="$3"
  local source_path
  source_path="$(brew --prefix "$formula")/$source_name"
  [ -f "$source_path" ] || die "$formula license not found at $source_path"
  cp "$source_path" "$LICENSES_DIR/$destination_name"
}

copy_brew_license pixman COPYING pixman.txt
copy_brew_license libpng LICENSE libpng.txt
copy_brew_license zstd LICENSE zstd.txt
copy_brew_license libslirp LICENSE libslirp.txt
copy_brew_license libslirp COPYRIGHT libslirp-COPYRIGHT.txt
if brew --prefix libusb >/dev/null 2>&1; then
  copy_brew_license libusb COPYING libusb.txt
fi
copy_brew_license gettext COPYING gettext.txt
copy_brew_license glib LGPL-2.1-or-later.txt glib.txt
if [ -f "$(brew --prefix pcre2)/LICENCE.md" ]; then
  copy_brew_license pcre2 LICENCE.md pcre2.txt
else
  copy_brew_license pcre2 COPYING pcre2.txt
fi

# Guest additions CD (StuffIt Expander, USB Overdrive, Disk Copy, ...).
# Built by scripts/build-guest-cd.sh; optional so a plain QEMU rebuild
# doesn't require network access.
TOOLS_CD_SRC="${TOOLS_CD_SRC:-$ROOT_DIR/dist/ClassicMacTools.iso}"
if [ -f "$TOOLS_CD_SRC" ]; then
  # A 3.x Tools CD still carries the removed GXMetal folder.
  if LC_ALL=C grep -a -F "GXMetal" "$TOOLS_CD_SRC" >/dev/null; then
    die "$(basename "$TOOLS_CD_SRC") still contains GXMetal. Run scripts/build-guest-cd.sh before bundling."
  fi
  cp "$TOOLS_CD_SRC" "$RES_DIR/ClassicMacTools.iso"
else
  log "WARNING: $TOOLS_CD_SRC not found; app will lack the Tools CD (run scripts/build-guest-cd.sh)"
fi

# ---------------------------------------------------------------------------
# 3. Info.plist
# ---------------------------------------------------------------------------
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>ClassicMac</string>
	<key>CFBundleDisplayName</key>
	<string>ClassicMac</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleVersion</key>
	<string>$APP_BUILD_VERSION</string>
	<key>CFBundleShortVersionString</key>
	<string>$APP_VERSION</string>
	<key>CFBundleExecutable</key>
	<string>ClassicMac</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
$ICON_NAME_PLIST
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSAppSleepDisabled</key>
	<true/>
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key>
			<string>ClassicMac Machine</string>
			<key>CFBundleTypeRole</key>
			<string>Editor</string>
			<key>LSHandlerRank</key>
			<string>Owner</string>
			<key>LSTypeIsPackage</key>
			<true/>
			<key>LSItemContentTypes</key>
			<array>
				<string>com.classicmac.vm</string>
			</array>
		</dict>
	</array>
	<key>UTExportedTypeDeclarations</key>
	<array>
		<dict>
			<key>UTTypeIdentifier</key>
			<string>com.classicmac.vm</string>
			<key>UTTypeDescription</key>
			<string>ClassicMac Machine</string>
			<key>UTTypeConformsTo</key>
			<array>
				<string>com.apple.package</string>
			</array>
			<key>UTTypeTagSpecification</key>
			<dict>
				<key>public.filename-extension</key>
				<array>
					<string>classic</string>
				</array>
			</dict>
		</dict>
	</array>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS/PkgInfo"

# ---------------------------------------------------------------------------
# 3b. Helper app Info.plists
# ---------------------------------------------------------------------------
# Each emulator binary lives in its own minimal .app so macOS shows the
# running machine with a friendly name and icon in the Dock and app switcher.
write_helper_plist() {
  local app="$1" name="$2" bundle_id="$3" executable="$4"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>$name</string>
	<key>CFBundleDisplayName</key>
	<string>$name</string>
	<key>CFBundleIdentifier</key>
	<string>$bundle_id</string>
	<key>CFBundleVersion</key>
	<string>$APP_BUILD_VERSION</string>
	<key>CFBundleShortVersionString</key>
	<string>$APP_VERSION</string>
	<key>CFBundleExecutable</key>
	<string>$executable</string>
	<key>CFBundleIconFile</key>
	<string>MachineIcon</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrefersDisplaySafeAreaCompatibilityMode</key>
	<false/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSAppSleepDisabled</key>
	<true/>
</dict>
</plist>
PLIST
  printf 'APPL????' > "$app/Contents/PkgInfo"
}

write_helper_plist "$PC_APP" "Windows PC" "com.classicmac.machine.windowspc" "qemu-system-i386"
write_helper_plist "$QUADRA_APP" "Quadra 800" "com.classicmac.machine.quadra800" "qemu-system-m68k"
write_helper_plist "$PPC_APP" "Power Mac G4" "com.classicmac.machine.powermacg4" "qemu-system-ppc"
write_helper_plist "$OSX_APP" "Power Mac G4 for OS X" "com.classicmac.machine.powermacosx" "qemu-system-ppc"
write_helper_plist "$G5_APP" "Power Mac G5" "com.classicmac.machine.powermacg5" "qemu-system-ppc64"
write_helper_plist "$COPLAND_APP" "Power Mac 7500" "com.classicmac.machine.powermac7500" "dingusppc"

# ---------------------------------------------------------------------------
# 4. Relocate dynamic libraries into the helper bundles
# ---------------------------------------------------------------------------
log "Bundling dynamic libraries with dylibbundler"
# @executable_path for each qemu binary is <helper>.app/Contents/MacOS, so
# ../Frameworks resolves to that helper's Contents/Frameworks.
dylibbundler -of -b \
  -x "$PC_APP/Contents/MacOS/qemu-system-i386" \
  -d "$PC_APP/Contents/Frameworks" -p "@executable_path/../Frameworks" -s "$(brew --prefix)/lib"

dylibbundler -of -b \
  -x "$QUADRA_APP/Contents/MacOS/qemu-system-m68k" \
  -x "$QUADRA_APP/Contents/MacOS/qemu-img" \
  -d "$QUADRA_APP/Contents/Frameworks" \
  -p "@executable_path/../Frameworks" \
  -s "$(brew --prefix)/lib"

for helper in "$PPC_APP" "$OSX_APP"; do
  dylibbundler -of -b \
    -x "$helper/Contents/MacOS/qemu-system-ppc" \
    -d "$helper/Contents/Frameworks" \
    -p "@executable_path/../Frameworks" \
    -s "$(brew --prefix)/lib"
done

dylibbundler -of -b \
  -x "$G5_APP/Contents/MacOS/qemu-system-ppc64" \
  -d "$G5_APP/Contents/Frameworks" \
  -p "@executable_path/../Frameworks" \
  -s "$(brew --prefix)/lib"

# dylibbundler rewrites every pre-existing LC_RPATH to the same value, which
# leaves duplicate LC_RPATH entries that modern dyld refuses to load. Collapse
# them down to a single @executable_path/../Frameworks rpath.
dedupe_rpaths() {
  local bin="$1"
  # Read otool to EOF. With pipefail, grep -q exits after the first match and
  # makes otool's SIGPIPE look like a failed condition, so the old loop never
  # removed dylibbundler's duplicate rpaths.
  while otool -l "$bin" | grep "LC_RPATH" >/dev/null; do
    local current
    current="$(otool -l "$bin" | awk '/LC_RPATH/{getline; getline; print $2; exit}')"
    install_name_tool -delete_rpath "$current" "$bin" 2>/dev/null || break
  done
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$bin"
}

log "Collapsing duplicate rpaths"
dedupe_rpaths "$PC_APP/Contents/MacOS/qemu-system-i386"
dedupe_rpaths "$QUADRA_APP/Contents/MacOS/qemu-system-m68k"
dedupe_rpaths "$QUADRA_APP/Contents/MacOS/qemu-img"
dedupe_rpaths "$PPC_APP/Contents/MacOS/qemu-system-ppc"
dedupe_rpaths "$OSX_APP/Contents/MacOS/qemu-system-ppc"
dedupe_rpaths "$G5_APP/Contents/MacOS/qemu-system-ppc64"

# A newer host's Homebrew libraries may require a newer OS than ClassicMac.
# Replace them with verified, same-version official Sequoia bottles instead
# of changing Mach-O minimum-version headers or dropping macOS 15 support.
log "Staging verified macOS 15 runtime libraries"
for helper in "$PC_APP" "$QUADRA_APP" "$PPC_APP" "$OSX_APP" "$G5_APP"; do
  python3 "$ROOT_DIR/scripts/bundle-release-libraries.py" \
    --frameworks "$helper/Contents/Frameworks" \
    --cache "$ROOT_DIR/vendor/release-libraries"
  # Frameworks is a code-only signing location; provenance is bundle data.
  mv "$helper/Contents/Frameworks/release-libraries.json" \
    "$helper/Contents/Resources/release-libraries.json"
done

log "Verifying license notices for all bundled Frameworks dylibs"
python3 - "$APP" "$LICENSES_DIR" <<'PYEOF'
import json
from pathlib import Path
import shutil
import subprocess
import sys

app = Path(sys.argv[1])
licenses_dir = Path(sys.argv[2])

def has_notice(formula: str) -> bool:
    stem = formula.split('@', 1)[0].lower()
    for path in licenses_dir.iterdir():
        if path.is_file() and path.stat().st_size > 0:
            name = path.name.lower()
            if name.startswith(stem + '.') or name.startswith(stem + '-') or name == stem:
                return True
    return False

for helper in sorted((app / "Contents/Helpers").glob("*.app")):
    frameworks = helper / "Contents/Frameworks"
    dylibs = sorted(frameworks.glob("*.dylib"))
    if not dylibs:
        continue
    manifest_path = helper / "Contents/Resources/release-libraries.json"
    if not manifest_path.is_file():
        sys.exit(f"Missing release-libraries.json in {helper.name}")
    manifest = json.loads(manifest_path.read_text())
    by_name = {entry["name"]: entry["formula"] for entry in manifest.get("libraries", [])}
    for dylib in dylibs:
        formula = by_name.get(dylib.name)
        if not formula:
            sys.exit(f"Unrecorded Frameworks dylib {dylib.name} in {helper.name}")
        if not has_notice(formula):
            prefix = Path(subprocess.check_output(["brew", "--prefix", formula], text=True).strip())
            copied = False
            for candidate in sorted(prefix.iterdir()):
                if candidate.is_file() and any(tok in candidate.name.upper() for tok in ("LICENCE", "LICENSE", "COPYING", "COPYRIGHT")):
                    shutil.copyfile(candidate, licenses_dir / f"{formula}-{candidate.name}.txt")
                    copied = True
            if not copied:
                sbom = prefix / "sbom.spdx.json"
                if sbom.is_file():
                    shutil.copyfile(sbom, licenses_dir / f"{formula}-sbom.spdx.json")
                    copied = True
            if not copied or not has_notice(formula):
                sys.exit(f"Missing license notice in Contents/Resources/Licenses for {dylib.name} ({formula})")
print("All Frameworks dylibs have matching license notices.")
PYEOF

find "$APP" -name '._*' -delete

# ---------------------------------------------------------------------------
# 5. Code signing. Sign inner items first, then outward.
#
# Uses the Developer ID Application certificate when one is present in the
# keychain (required for notarization / distribution); falls back to ad-hoc
# signing otherwise. Override with SIGN_IDENTITY=<identity or "-">.
# ---------------------------------------------------------------------------
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')"
fi
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="-"
fi

# Developer ID signatures need a secure timestamp for notarization; ad-hoc
# signatures cannot get one.
TIMESTAMP_FLAG="--timestamp"
if [ "$SIGN_IDENTITY" = "-" ]; then
  TIMESTAMP_FLAG="--timestamp=none"
  log "Code signing (ad-hoc)"
else
  log "Code signing (identity: $SIGN_IDENTITY)"
fi

find "$PC_APP/Contents/Frameworks" "$QUADRA_APP/Contents/Frameworks" "$PPC_APP/Contents/Frameworks" "$OSX_APP/Contents/Frameworks" "$G5_APP/Contents/Frameworks" -name '*.dylib' -print0 | while IFS= read -r -d '' lib; do
  codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" "$lib"
done

# qemu-img is not the helper bundle's main executable, so it needs its own
# signature (no JIT entitlements required). All executables get the hardened
# runtime, which notarization requires.
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" \
  --options runtime \
  "$QUADRA_APP/Contents/MacOS/qemu-img"

# Sign the helper apps as bundles, then the outer app. Signing a bundle
# (re-)signs its main executable - the qemu-system binary - so the JIT
# entitlements MUST be supplied here or this pass would strip them, leaving a
# hardened-runtime binary that cannot map its JIT buffer ("allocate ... bytes
# for jit buffer: Invalid argument" at launch).
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" \
  --options runtime --entitlements "$ENTITLEMENTS" \
  "$PC_APP" "$QUADRA_APP"
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" \
  --options runtime --entitlements "$ENTITLEMENTS" \
  "$PPC_APP"

codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" \
  --options runtime --entitlements "$ENTITLEMENTS" "$OSX_APP"
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" \
  --options runtime --entitlements "$ENTITLEMENTS" "$G5_APP"
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" --options runtime "$COPLAND_APP"
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" --options runtime "$CONTENTS/Library/HelperTools/ClassicMacNetHelper"
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" --options runtime "$MACOS_DIR/ClassicMac"

# Sign the whole bundle last.
codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP_FLAG" --options runtime "$APP"

# ---------------------------------------------------------------------------
# 6. Verify
# ---------------------------------------------------------------------------
log "Verifying bundle signature"
codesign --verify --deep --strict --verbose=2 "$APP" || die "Bundle failed signature verification."

# Promote only a completely assembled and verified app. Both moves are
# same-volume renames. If the second move fails, cleanup_bundle restores the
# previous app before removing this invocation's staging directory.
log "Promoting verified app to $FINAL_APP"
if [ -e "$FINAL_APP" ]; then
  BUNDLE_PREVIOUS_APP="$BUNDLE_STAGE_DIR/Previous-ClassicMac.app"
  [ ! -e "$BUNDLE_PREVIOUS_APP" ] || die "Previous-app staging path already exists: $BUNDLE_PREVIOUS_APP"
  mv "$FINAL_APP" "$BUNDLE_PREVIOUS_APP"
fi
mv "$APP" "$FINAL_APP" || die "Failed to promote verified app to $FINAL_APP"

log "Done. Built: $FINAL_APP"
log "Launch with: open \"$FINAL_APP\""
