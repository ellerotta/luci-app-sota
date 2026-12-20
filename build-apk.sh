#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Builds the packages for OpenWrt 25.12 and later (apk) without the OpenWrt SDK:
#   dist/luci-app-sota-<ver>.apk              the LuCI app (noarch)
#   dist/sota-nl-<ver>_<arch>.apk             the request signing helper, per arch
# <ver> is PKG_VERSION_p<commit count>-rPKG_RELEASE, a form apk can order and
# GitHub keeps in asset names; the git sha (.dirty with uncommitted changes)
# is in /usr/share/sota/version, as with the ipk.
# Like OpenWrt's own apk packaging, each package carries its file list and
# conffiles under /lib/apk/packages and the default post-install, post-upgrade
# and pre-deinstall scripts. The packages are unsigned: install them with
# `apk add --allow-untrusted`.
#
# Usage: APK=/path/to/apk ./build-apk.sh
#   APK must be apk-tools 3 (`apk mkpkg`), for example staging_dir/host/bin/apk
#   from an OpenWrt 25.12 image builder. SOTA_NL_ARCHES as for build-ipk.sh.
#   Needs Linux, GNU touch and Go.

set -eu

cd "$(dirname "$0")"
. scripts/pkg/stage.sh

APK=${APK:-apk}
if ! "$APK" --version 2>/dev/null | grep -q "apk-tools 3"; then
	echo "build-apk.sh: $APK is not apk-tools 3 (it needs \"apk mkpkg\"); set APK=" >&2
	exit 1
fi

APKVER="${VERSION}_p$COUNT-r$RELEASE"
EPOCH=$(git log -1 --format=%ct 2>/dev/null || date +%s)

# apk records owner and group as they are on disk: map ourselves to root
if [ "$(id -u)" = 0 ]; then
	AS_ROOT=
elif unshare -r true 2>/dev/null; then
	AS_ROOT="unshare -r"
elif command -v fakeroot >/dev/null; then
	AS_ROOT=fakeroot
else
	echo "build-apk.sh: needs root, unshare -r or fakeroot" >&2
	exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
mkdir -p dist

# write_scripts <dir> <package> [postinst-pkg]: what OpenWrt's package-pack.mk
# generates, with the package's own part appended. Single quotes on purpose:
# the scripts run on the router.
# shellcheck disable=SC2016
write_scripts() {
	{
		echo '#!/bin/sh'
		echo '[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0'
		echo '[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0'
		echo '. "${IPKG_INSTROOT}/lib/functions.sh"'
		echo 'export root="${IPKG_INSTROOT}"'
		echo "export pkgname=\"$2\""
		echo 'add_group_and_user'
		echo 'default_postinst'
		[ -z "${3:-}" ] || sed '/^[[:space:]]*#!/d' "$3"
	} > "$1/post-install"
	{
		echo '#!/bin/sh'
		echo 'export PKG_UPGRADE=1'
		sed '/^[[:space:]]*#!/d' "$1/post-install"
	} > "$1/post-upgrade"
	{
		echo '#!/bin/sh'
		echo '[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0'
		echo '. "${IPKG_INSTROOT}/lib/functions.sh"'
		echo 'export root="${IPKG_INSTROOT}"'
		echo "export pkgname=\"$2\""
		echo 'default_prerm'
	} > "$1/pre-deinstall"
	chmod 0755 "$1/post-install" "$1/post-upgrade" "$1/pre-deinstall"
}

# pack <dir> <package> <arch> <origin> <depends> <description> <out.apk> [conffile...]
# <dir> holds data/ and the scripts.
pack() {
	d=$1 name=$2 arch=$3 origin=$4 depends=$5 desc=$6 out=$7
	shift 7
	meta="$d/data/lib/apk/packages"
	mkdir -p "$meta"
	(cd "$d/data" && find . \( -type f -o -type l \) | sed 's|^\.||' | LC_ALL=C sort) > "$d/list"
	mv "$d/list" "$meta/$name.list"
	for f in "$@"; do
		echo "$f" >> "$meta/$name.conffiles"
		echo "$f $(sha256sum "$d/data$f" | cut -d' ' -f1)" >> "$meta/$name.conffiles_static"
	done
	find "$meta" -type d -exec chmod 0755 {} +
	find "$meta" -type f -exec chmod 0644 {} +
	find "$d/data" -exec touch -h -d "@$EPOCH" {} +

	rm -f "$out"
	$AS_ROOT "$APK" mkpkg \
		--info "name:$name" --info "version:$APKVER" \
		--info "description:$(printf %s "$desc" | tr '\n' ' ')" --info "arch:$arch" \
		--info "license:MIT" --info "origin:$origin" \
		--info "url:https://github.com/ellerotta/luci-app-sota" \
		--info "maintainer:$MAINT" --info "depends:$depends" \
		--script "post-install:$d/post-install" \
		--script "post-upgrade:$d/post-upgrade" \
		--script "pre-deinstall:$d/pre-deinstall" \
		--xattrs=no --files "$d/data" --output "$out"
	echo "$out ($(wc -c < "$out" | tr -d ' ') bytes)"
}

d="$work/luci"
mkdir -p "$d/data"
stage_luci "$d/data"
write_scripts "$d" luci-app-sota scripts/pkg/luci-app-sota.postinst-pkg
pack "$d" luci-app-sota noarch feeds/luci/applications/luci-app-sota "$LUCI_DEPENDS" \
	"$LUCI_DESC" "dist/luci-app-sota-$APKVER.apk" /etc/config/sota

for arch in $NL_ARCHES; do
	d="$work/nl-$arch"
	mkdir -p "$d/data"
	stage_nl "$d/data" "$arch"
	write_scripts "$d" sota-nl
	pack "$d" sota-nl "$arch" luci-app-sota/nl libc "$NL_DESC" "dist/sota-nl-${APKVER}_$arch.apk"
done
