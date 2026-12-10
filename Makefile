# SPDX-License-Identifier: MIT
#
# Build inside an OpenWrt/LuCI feed: copy this directory to
# feeds/luci/applications/luci-app-sota, then `make package/luci-app-sota/compile`.

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-sota
PKG_VERSION:=0.1.0
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=Ioann Mel'nikov <151534349+ellerotta@users.noreply.github.com>

LUCI_TITLE:=Sota Connect client (sing-box)
LUCI_DESCRIPTION:=Connect the router to your own Sota Connect subscription: \
	pick a location, full tunnel or proxy server mode, split tunnelling with Sota's lists.
LUCI_DEPENDS:=+luci-base +sing-box +curl +kmod-tun +rpcd-mod-ucode +ucode-mod-fs +ucode-mod-uci +sota-nl
LUCI_PKGARCH:=all

define Package/luci-app-sota/conffiles
/etc/config/sota
endef

include ../../luci.mk

# call BuildPackage - OpenWrt buildroot signature
