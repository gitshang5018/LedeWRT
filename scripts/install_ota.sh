#!/bin/bash
# 把在线更新 (OTA) 注入固件 files/ overlay，并写入 /etc/wrt-release 身份信息。
# 用法: install_ota.sh <DEVICE_MODEL>   (在 LEDE 源码根目录执行)
# 型号映射必须与 workflow 的 SAFE_MODEL 生成规则一致：
#   京东云 IPQ60xx RE-CS-02 -> IPQ60xx-RE-CS-02
#   京东云 IPQ60xx RE-SS-01 -> IPQ60xx-RE-SS-01
#   歌华链 MT7621           -> MT7621
# 未知机型直接失败，不许静默出没有 OTA 或型号对不上的固件。
set -euo pipefail

DEVICE_MODEL="${1:?用法: install_ota.sh <DEVICE_MODEL>}"
LOCAL_REPO="${LOCAL_REPO:-local_repo}"

case "$DEVICE_MODEL" in
  "京东云 IPQ60xx RE-CS-02") MODEL="IPQ60xx-RE-CS-02" ;;
  "京东云 IPQ60xx RE-SS-01") MODEL="IPQ60xx-RE-SS-01" ;;
  "歌华链 MT7621")           MODEL="MT7621" ;;
  *) echo "[ota] 错误：机型 $DEVICE_MODEL 未接入 OTA 型号映射" >&2; exit 1 ;;
esac

# 与 workflow 里 SAFE_MODEL 相同的生成规则，交叉验证映射没写错
SAFE_MODEL=$(echo "$DEVICE_MODEL" | sed 's/[^a-zA-Z0-9]/-/g; s/-\+/-/g; s/^-//; s/-$//')
[ "$SAFE_MODEL" = "$MODEL" ] || {
  echo "[ota] 错误：型号映射 $MODEL 与 workflow SAFE_MODEL $SAFE_MODEL 不一致" >&2; exit 1; }

[ -f feeds.conf.default ] || { echo "[ota] 错误：不在 LEDE 源码根目录" >&2; exit 1; }
[ -f "$LOCAL_REPO/ota/wrt-update" ] || { echo "[ota] 错误：找不到 $LOCAL_REPO/ota/wrt-update" >&2; exit 1; }

BUILD_DATE=$(date +"%Y%m%d")
LEDE_HASH=$(git rev-parse --short HEAD)

mkdir -p files/usr/bin files/etc/config files/usr/share/luci/menu.d \
         files/usr/share/rpcd/acl.d files/www/luci-static/resources/view/wrt-ota
install -m 0755 "$LOCAL_REPO/ota/wrt-update" files/usr/bin/wrt-update
install -m 0644 "$LOCAL_REPO/ota/wrt-ota.config" files/etc/config/wrt-ota
install -m 0644 "$LOCAL_REPO"/ota/luci/menu.d/*.json files/usr/share/luci/menu.d/
install -m 0644 "$LOCAL_REPO"/ota/luci/acl.d/*.json files/usr/share/rpcd/acl.d/
install -m 0644 "$LOCAL_REPO/ota/luci/view/update.js" \
  files/www/luci-static/resources/view/wrt-ota/update.js

cat > files/etc/wrt-release <<EOF
WRT_MODEL=$MODEL
WRT_DEVICE="$DEVICE_MODEL"
WRT_BUILD_DATE=$BUILD_DATE
WRT_LEDE_HASH=$LEDE_HASH
EOF

echo "[ota] 已注入在线更新: model=$MODEL build_date=$BUILD_DATE lede=$LEDE_HASH"
