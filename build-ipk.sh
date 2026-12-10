#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Builds dist/luci-app-sota_<version>_all.ipk without the OpenWrt SDK.
# The package is architecture independent, so this is just two tarballs
# (control + data) and a debian-binary, wrapped with ar (or a gzipped tar,
# like OpenWrt's own ipkg-build, when GNU ar isn't available).
#
# Usage: ./build-ipk.sh [--tar]

set -eu

cd "$(dirname "$0")"

NAME=luci-app-sota
VERSION=$(sed -n 's/^PKG_VERSION:=//p' Makefile)
RELEASE=$(sed -n 's/^PKG_RELEASE:=//p' Makefile)
SHA=$(git rev-parse --short=7 HEAD 2>/dev/null || echo nogit)
[ -z "$(git status --porcelain 2>/dev/null)" ] || SHA="$SHA-dirty"
FULLVER="$VERSION-r$RELEASE-$SHA"
OUT="dist/${NAME}_${FULLVER}_all.ipk"
DEPENDS="libc, luci-base, sing-box, curl, kmod-tun, rpcd-mod-ucode, ucode-mod-fs, ucode-mod-uci"

outer=ar
[ "${1:-}" = "--tar" ] && outer=tar
if [ "$outer" = ar ] && ! ar --version 2>/dev/null | grep -q GNU; then
	outer=tar
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
mkdir -p "$work/data" "$work/control" dist

cp -R root/. "$work/data/"
mkdir -p "$work/data/www"
cp -R htdocs/. "$work/data/www/"
find "$work/data" -name .DS_Store -delete
echo "$FULLVER" > "$work/data/usr/share/sota/version"

# Normalise permissions: the repo's are irrelevant on the router.
find "$work/data" -type d -exec chmod 0755 {} +
find "$work/data" -type f -exec chmod 0644 {} +
chmod 0755 "$work/data/etc/init.d/sota" \
	"$work/data/etc/uci-defaults/80_luci-sota" \
	"$work/data/usr/libexec/sota/sota-ctl"
chmod 0600 "$work/data/etc/config/sota"

size=$(du -sk "$work/data" | cut -f1)

cat > "$work/control/control" <<EOF
Package: $NAME
Version: $FULLVER
Depends: $DEPENDS
Source: feeds/luci/applications/$NAME
SourceName: $NAME
License: MIT
LicenseFiles: LICENSE
Section: luci
Maintainer: Ioann Mel'nikov <151534349+ellerotta@users.noreply.github.com>
Architecture: all
Installed-Size: $((size * 1024))
Description: Sota Connect client (sing-box)
 Connect the router to your own Sota Connect subscription: pick a location,
 full tunnel or proxy server mode, split tunnelling with Sota's lists.
EOF

cat > "$work/control/conffiles" <<'EOF'
/etc/config/sota
EOF

cat > "$work/control/postinst" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_postinst $0 $@
EOF

cat > "$work/control/postinst-pkg" <<'EOF'
[ -n "${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd reload 2>/dev/null
	exit 0
}
EOF

cat > "$work/control/prerm" <<'EOF'
#!/bin/sh
[ -s ${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. ${IPKG_INSTROOT}/lib/functions.sh
default_prerm $0 $@
EOF

chmod 0755 "$work/control/postinst" "$work/control/prerm"
chmod 0644 "$work/control/control" "$work/control/conffiles" "$work/control/postinst-pkg"

# Root ownership and stable ordering, with either GNU tar or bsdtar.
if tar --version 2>/dev/null | grep -q GNU; then
	TAROPTS="--format=gnu --owner=0 --group=0 --numeric-owner --sort=name --mtime=@0"
else
	TAROPTS="--uid 0 --gid 0 --uname root --gname root --no-xattrs --no-mac-metadata"
fi
export COPYFILE_DISABLE=1

(cd "$work/data" && tar $TAROPTS -cf - .) | gzip -9n > "$work/data.tar.gz"
(cd "$work/control" && tar $TAROPTS -cf - .) | gzip -9n > "$work/control.tar.gz"
echo "2.0" > "$work/debian-binary"

rm -f "$OUT"
if [ "$outer" = ar ]; then
	(cd "$work" && ar -rc pkg.ipk debian-binary control.tar.gz data.tar.gz)
else
	(cd "$work" && tar $TAROPTS -cf - ./debian-binary ./control.tar.gz ./data.tar.gz | gzip -9n > pkg.ipk)
fi
mv "$work/pkg.ipk" "$OUT"
echo "$OUT ($outer, $(wc -c < "$OUT" | tr -d ' ') bytes)"
