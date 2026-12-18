#!/bin/zsh
# Wraps dist/uulan.app (tools/package-mac.sh) in the installer package dist/uulan.pkg:
#   tools/package-mac-pkg.sh [OUT.pkg]
#
# The package is how a Mac installs and updates uulan (installer/macos):
#   scripts/preinstall    quits every running uulan, notes the installed copy's signature
#   scripts/postinstall   clears Screen Recording / Accessibility when the new build is signed
#                         differently (they no longer apply but still show as on), starts uulan
#   distribution.xml      architecture and minimum OS from the app, /Applications
#
# $UULAN_PKG_SIGN_ID: a "Developer ID Installer" identity to sign the package with. Without one
# it is unsigned, and a downloaded copy has to be allowed once in System Settings › Privacy &
# Security; the app it installs is not quarantined, so it opens without asking.
set -eu
ROOT=${0:A:h:h}
APP=$ROOT/dist/uulan.app
OUT=${1:-$ROOT/dist/uulan.pkg}
[[ $OUT = /* ]] || OUT=$PWD/$OUT
[[ -d $APP ]] || { echo "no $APP: run tools/package-mac.sh first"; exit 1 }

plist=$APP/Contents/Info.plist
min_os=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' $plist)
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $plist)
id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' $plist)

work=$(mktemp -d)
trap 'rm -rf $work' EXIT
mkdir -p $work/root $work/pkgs
ditto $APP $work/root/uulan.app

# /Applications only. By default Installer "relocates" a bundle to wherever a copy with the same
# id already is (an old zip download in ~/Downloads, say) and updates that one instead.
pkgbuild --analyze --root $work/root $work/component.plist >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO $work/component.plist

pkgbuild --root $work/root --component-plist $work/component.plist --identifier $id.pkg --version $version \
  --install-location /Applications --scripts $ROOT/installer/macos/scripts $work/pkgs/uulan-app.pkg >/dev/null
arch=$(lipo -archs "$APP/Contents/MacOS/uulan" | tr ' ' ',')
[[ -n $arch ]] || arch=arm64
sed -e "s/@VERSION@/$version/g" -e "s/@PKGID@/$id.pkg/g" -e "s/@ARCH@/$arch/g" \
  -e "s/@MIN_OS@/$min_os/g" $ROOT/installer/macos/distribution.xml >$work/distribution.xml
sign=()
[[ -n ${UULAN_PKG_SIGN_ID:-} ]] && sign=(--sign $UULAN_PKG_SIGN_ID)
productbuild --distribution $work/distribution.xml --package-path $work/pkgs \
  --resources $ROOT/installer/macos/resources $sign $work/out.pkg >/dev/null

mkdir -p ${OUT:h}
mv -f $work/out.pkg $OUT
echo "${OUT#$ROOT/} $version ($id, ${${UULAN_PKG_SIGN_ID:+signed}:-unsigned})"
