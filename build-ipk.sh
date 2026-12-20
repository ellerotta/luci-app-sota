#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Builds the packages for OpenWrt 24.10 (opkg) without the OpenWrt SDK:
#   dist/luci-app-sota_<ver>_all.ipk          the LuCI app (architecture independent)
#   dist/sota-nl_<ver>_<arch>.ipk             the request signing helper, per arch
# <ver> is PKG_VERSION-rPKG_RELEASE-<commit count>.<git sha> (.dirty with uncommitted changes).
# Each ipk is debian-binary + control.tar.gz + data.tar.gz, wrapped with ar
# (or a gzipped tar, like OpenWrt's own ipkg-build, without GNU ar).
# build-apk.sh does the same for 25.12 and later; both take the files and
# scripts from scripts/pkg/.
#
# Usage: ./build-ipk.sh [--tar]
#   SOTA_NL_ARCHES="arm_cortex-a15_neon-vfpv4 x86_64" limits the helper builds.
#   Building sota-nl needs Go.

set -eu

cd "$(dirname "$0")"
. scripts/pkg/stage.sh

outer="ar"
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
# TAROPTS is a list of options, split on purpose.
# shellcheck disable=SC2086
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
	mkdir -p "$d/data" "$d/control"
	stage_luci "$d/data"

	cat > "$d/control/control" <<EOF
Package: luci-app-sota
Version: $FULLVER
Depends: $(echo "$LUCI_DEPENDS" | sed 's/ /, /g')
Source: feeds/luci/applications/luci-app-sota
SourceName: luci-app-sota
License: MIT
LicenseFiles: LICENSE
Section: luci
Maintainer: $MAINT
Architecture: all
Installed-Size: $(( $(du -sk "$d/data" | cut -f1) * 1024 ))
Description: $LUCI_TITLE
$(echo "$LUCI_DESC" | sed 's/^/ /')
EOF
	echo /etc/config/sota > "$d/control/conffiles"
	write_scripts "$d/control"
	cp scripts/pkg/luci-app-sota.postinst-pkg "$d/control/postinst-pkg"
	chmod 0644 "$d/control/control" "$d/control/conffiles" "$d/control/postinst-pkg"
	pack "$d" "dist/luci-app-sota_${FULLVER}_all.ipk"
}

# build_nl <opkg arch>
build_nl() {
	arch=$1
	d="$work/nl-$arch"
	mkdir -p "$d/data" "$d/control"
	stage_nl "$d/data" "$arch"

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
Description: $NL_TITLE
$(echo "$NL_DESC" | sed 's/^/ /')
EOF
	write_scripts "$d/control"
	chmod 0644 "$d/control/control"
	pack "$d" "dist/sota-nl_${FULLVER}_${arch}.ipk"
}

build_luci
for arch in $NL_ARCHES; do
	build_nl "$arch"
done
