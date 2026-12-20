# SPDX-License-Identifier: MIT
# shellcheck shell=sh disable=SC2034
#
# Sourced by build-ipk.sh and build-apk.sh from the repository root: the
# version, the package metadata and the staged files, the same for both
# formats.

VERSION=$(sed -n 's/^PKG_VERSION:=//p' Makefile)
RELEASE=$(sed -n 's/^PKG_RELEASE:=//p' Makefile)
SHA=$(git rev-parse --short=7 HEAD 2>/dev/null || echo nogit)
DIRTY=
[ -z "$(git status --porcelain 2>/dev/null)" ] || DIRTY=.dirty
COUNT=$(git rev-list --count HEAD 2>/dev/null || echo 0)
FULLVER="$VERSION-r$RELEASE-$COUNT.$SHA$DIRTY"
MAINT="Ioann Mel'nikov <151534349+ellerotta@users.noreply.github.com>"
NL_ARCHES=${SOTA_NL_ARCHES:-arm_cortex-a15_neon-vfpv4 arm_cortex-a7_neon-vfpv4 aarch64_generic x86_64 mipsel_24kc}

LUCI_DEPENDS="libc luci-base sing-box curl kmod-tun rpcd-mod-ucode ucode-mod-fs ucode-mod-uci sota-nl"
LUCI_TITLE="Sota Connect client (sing-box)"
LUCI_DESC="Connect the router to your own Sota Connect subscription: pick a location,
full tunnel or proxy server mode, split tunnelling with Sota's lists."
NL_TITLE="Request signing helper for luci-app-sota"
NL_DESC="Signs Sota v2 API requests and opens encrypted responses the way the official
Linux client does, using /etc/sota/brand.json extracted from your own copy of it."

# stage_luci <dir>: the LuCI app's files
stage_luci() {
	mkdir -p "$1/www"
	cp -R root/. "$1/"
	cp -R htdocs/. "$1/www/"
	find "$1" -name .DS_Store -delete
	echo "$FULLVER" > "$1/usr/share/sota/version"

	find "$1" -type d -exec chmod 0755 {} +
	find "$1" -type f -exec chmod 0644 {} +
	chmod 0755 "$1/etc/init.d/sota" "$1/etc/uci-defaults/80_luci-sota" "$1/usr/libexec/sota/sota-ctl" "$1/usr/libexec/sota/sota-run" "$1/usr/libexec/sota/sota-rules"
	chmod 0600 "$1/etc/config/sota"
}

# stage_nl <dir> <arch>: sota-nl built for one OpenWrt architecture
stage_nl() {
	case "$2" in
	arm_cortex-a15_neon-vfpv4|arm_cortex-a7_neon-vfpv4|arm_cortex-a9_vfpv3-d16) set -- "$1" arm GOARM=7 ;;
	aarch64_*) set -- "$1" arm64 ;;
	x86_64) set -- "$1" amd64 ;;
	mipsel_*) set -- "$1" mipsle GOMIPS=softfloat ;;
	mips_*) set -- "$1" mips GOMIPS=softfloat ;;
	*) echo "unknown arch $2" >&2; exit 1 ;;
	esac
	nl_root=$1 nl_goarch=$2
	shift 2
	mkdir -p "$nl_root/usr/bin" "$nl_root/usr/libexec/sota"
	(cd nl && env CGO_ENABLED=0 GOOS=linux GOARCH="$nl_goarch" "$@" \
		go build -trimpath -ldflags "-s -w" -o "$nl_root/usr/bin/sota-nl" .)
	chmod 0755 "$nl_root/usr/bin/sota-nl"
	ln -s ../../bin/sota-nl "$nl_root/usr/libexec/sota/sign"
	ln -s ../../bin/sota-nl "$nl_root/usr/libexec/sota/open"
	ln -s ../../bin/sota-nl "$nl_root/usr/libexec/sota/actualize"
	find "$nl_root" -type d -exec chmod 0755 {} +
}
