#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Builds the packages without the OpenWrt SDK:
#   dist/luci-app-sota_<ver>_all.ipk          the LuCI app (architecture independent)
#   dist/sota-nl_<ver>_<arch>.ipk             the request signing helper, per arch
# <ver> is PKG_VERSION-rPKG_RELEASE-<commit count>.<git sha> (.dirty with uncommitted changes).
# Each ipk is debian-binary + control.tar.gz + data.tar.gz, wrapped with ar
# (or a gzipped tar, like OpenWrt's own ipkg-build, without GNU ar).
#
# Usage: ./build-ipk.sh [--tar]
#   SOTA_NL_ARCHES="arm_cortex-a15_neon-vfpv4 x86_64" limits the helper builds.
#   Building sota-nl needs Go.

set -eu

cd "$(dirname "$0")"

VERSION=$(sed -n 's/^PKG_VERSION:=//p' Makefile)
RELEASE=$(sed -n 's/^PKG_RELEASE:=//p' Makefile)
SHA=$(git rev-parse --short=7 HEAD 2>/dev/null || echo nogit)
[ -z "$(git status --porcelain 2>/dev/null)" ] || SHA="$SHA.dirty"
COUNT=$(git rev-list --count HEAD 2>/dev/null || echo 0)
FULLVER="$VERSION-r$RELEASE-$COUNT.$SHA"
MAINT="Ioann Mel'nikov <151534349+ellerotta@users.noreply.github.com>"
NL_ARCHES=${SOTA_NL_ARCHES:-arm_cortex-a15_neon-vfpv4 aarch64_generic x86_64 mipsel_24kc}

outer=ar
[ "${1:-}" = "--tar" ] && outer=tar
if [ "$outer" = ar ] && ! ar --version 2>/dev/null | grep -q GNU; then
	outer=tar
fi

if tar --version 2>/dev/null | grep -q GNU; then
	TAROPTS="--format=gnu --owner=0 --group=0 --numeric-owner --sort=name --mtime=@0"
else
	TAROPTS="--uid 0 --gid 0 --uname root --gname root --no-xattrs --no-mac-metadata"
fi
export COPYFILE_DISABLE=1

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
mkdir -p dist

# Standard OpenWrt maintainer scripts; postinst-pkg/prerm-pkg hold the package's own part.
write_scripts() {
	cat > "$1/postinst" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_postinst $0 $@
EOF
	cat > "$1/prerm" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_prerm $0 $@
EOF
	chmod 0755 "$1/postinst" "$1/prerm"
}

# pack <dir> <out.ipk>: <dir> holds data/ and control/.
pack() {
	d=$1 out=$2
	(cd "$d/data" && tar $TAROPTS -cf - .) | gzip -9n > "$d/data.tar.gz"
	(cd "$d/control" && tar $TAROPTS -cf - .) | gzip -9n > "$d/control.tar.gz"
	echo "2.0" > "$d/debian-binary"
	rm -f "$out"
	if [ "$outer" = ar ]; then
		(cd "$d" && ar -rc pkg.ipk debian-binary control.tar.gz data.tar.gz)
	else
		(cd "$d" && tar $TAROPTS -cf - ./debian-binary ./control.tar.gz ./data.tar.gz | gzip -9n > pkg.ipk)
	fi
	mv "$d/pkg.ipk" "$out"
	echo "$out ($outer, $(wc -c < "$out" | tr -d ' ') bytes)"
}

build_luci() {
	d="$work/luci"
	mkdir -p "$d/data/www" "$d/control"
	cp -R root/. "$d/data/"
	cp -R htdocs/. "$d/data/www/"
	find "$d/data" -name .DS_Store -delete
	echo "$FULLVER" > "$d/data/usr/share/sota/version"

	find "$d/data" -type d -exec chmod 0755 {} +
	find "$d/data" -type f -exec chmod 0644 {} +
	chmod 0755 "$d/data/etc/init.d/sota" "$d/data/etc/uci-defaults/80_luci-sota" "$d/data/usr/libexec/sota/sota-ctl" "$d/data/usr/libexec/sota/sota-run" "$d/data/usr/libexec/sota/sota-rules"
	chmod 0600 "$d/data/etc/config/sota"

	cat > "$d/control/control" <<EOF
Package: luci-app-sota
Version: $FULLVER
Depends: libc, luci-base, sing-box, curl, kmod-tun, rpcd-mod-ucode, ucode-mod-fs, ucode-mod-uci, sota-nl
Source: feeds/luci/applications/luci-app-sota
SourceName: luci-app-sota
License: MIT
LicenseFiles: LICENSE
Section: luci
Maintainer: $MAINT
Architecture: all
Installed-Size: $(( $(du -sk "$d/data" | cut -f1) * 1024 ))
Description: Sota Connect client (sing-box)
 Connect the router to your own Sota Connect subscription: pick a location,
 full tunnel or proxy server mode, split tunnelling with Sota's lists.
EOF
	echo /etc/config/sota > "$d/control/conffiles"
	write_scripts "$d/control"
	cat > "$d/control/postinst-pkg" <<'EOF'
[ -n "${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd reload 2>/dev/null
	exit 0
}
EOF
	chmod 0644 "$d/control/control" "$d/control/conffiles" "$d/control/postinst-pkg"
	pack "$d" "dist/luci-app-sota_${FULLVER}_all.ipk"
}

# build_nl <opkg arch> <GOARCH> [GO env...]
build_nl() {
	arch=$1 goarch=$2
	shift 2
	d="$work/nl-$arch"
	mkdir -p "$d/data/usr/bin" "$d/data/usr/libexec/sota" "$d/control"
	(cd nl && env CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" "$@" \
		go build -trimpath -ldflags "-s -w" -o "$d/data/usr/bin/sota-nl" .)
	chmod 0755 "$d/data/usr/bin/sota-nl"
	ln -s ../../bin/sota-nl "$d/data/usr/libexec/sota/sign"
	ln -s ../../bin/sota-nl "$d/data/usr/libexec/sota/open"
	ln -s ../../bin/sota-nl "$d/data/usr/libexec/sota/actualize"
	find "$d/data" -type d -exec chmod 0755 {} +

	cat > "$d/control/control" <<EOF
Package: sota-nl
Version: $FULLVER
Depends: libc
Source: luci-app-sota/nl
SourceName: sota-nl
License: MIT
LicenseFiles: LICENSE
Section: net
Maintainer: $MAINT
Architecture: $arch
Installed-Size: $(( $(du -sk "$d/data" | cut -f1) * 1024 ))
Description: Request signing helper for luci-app-sota
 Signs Sota v2 API requests and opens encrypted responses the way the official
 Linux client does, using /etc/sota/brand.json extracted from your own copy of it.
EOF
	write_scripts "$d/control"
	chmod 0644 "$d/control/control"
	pack "$d" "dist/sota-nl_${FULLVER}_${arch}.ipk"
}

build_luci
for arch in $NL_ARCHES; do
	case "$arch" in
	arm_cortex-a15_neon-vfpv4|arm_cortex-a7_neon-vfpv4|arm_cortex-a9_vfpv3-d16) build_nl "$arch" arm GOARM=7 ;;
	aarch64_*) build_nl "$arch" arm64 ;;
	x86_64) build_nl "$arch" amd64 ;;
	mipsel_*) build_nl "$arch" mipsle GOMIPS=softfloat ;;
	mips_*) build_nl "$arch" mips GOMIPS=softfloat ;;
	*) echo "unknown arch $arch" >&2; exit 1 ;;
	esac
done
