#!/bin/bash
# IPQ60xx 配置合同检查：关键符号必须在、死符号/冲突符号必须不在、
# 两机型配置差异仅限硬件差异、AeroWrt 集成钉版且带校验。
#
# 用法：
#   scripts/check_ipq60xx_config.sh              # 在 LedeWRT 仓库根目录检查配置与脚本
#   scripts/check_ipq60xx_config.sh --defconfig .config
#                                                # 在 LEDE 源码根目录检查 defconfig 结果，
#                                                # 关键符号被静默丢弃时失败（CI 用）
set -u
FAIL=0
err() { echo "[check] FAIL: $*" >&2; FAIL=1; }
ok()  { echo "[check] ok: $*"; }

# 两机型都必须选中的符号（NSS 全套 + AeroWrt 依赖 + 基础优化）
REQUIRED=(
  CONFIG_PACKAGE_kmod-qca-nss-dp
  CONFIG_PACKAGE_kmod-qca-nss-drv
  CONFIG_PACKAGE_kmod-qca-nss-drv-pppoe
  CONFIG_PACKAGE_kmod-qca-nss-drv-bridge-mgr
  CONFIG_PACKAGE_kmod-qca-nss-drv-vlan-mgr
  CONFIG_PACKAGE_kmod-qca-nss-ecm
  CONFIG_NSS_DRV_WIFI_ENABLE
  CONFIG_NSS_DRV_BRIDGE_ENABLE
  CONFIG_NSS_DRV_VLAN_ENABLE
  CONFIG_NSS_DRV_PPE_ENABLE
  CONFIG_NSS_DRV_IPV6_ENABLE
  CONFIG_NSS_DRV_PPPOE_ENABLE
  CONFIG_NSS_DRV_TUN6RD_ENABLE
  CONFIG_NSS_DRV_VIRT_IF_ENABLE
  CONFIG_PACKAGE_kmod-tcp-bbr
  CONFIG_PACKAGE_sing-box
  CONFIG_PACKAGE_xray-core
  CONFIG_PACKAGE_mosdns
  CONFIG_PACKAGE_kmod-tun
  CONFIG_PACKAGE_kmod-nft-tproxy
  CONFIG_PACKAGE_kmod-nft-socket
  CONFIG_PACKAGE_ca-bundle
  CONFIG_PACKAGE_ip-full
  CONFIG_PACKAGE_kmod-zram
  CONFIG_PACKAGE_zram-swap
  CONFIG_PACKAGE_irqbalance
)

# 必须不存在的符号：死符号（feed 里已无此包）与 NSS 冲突的软件分载
# 注意 kmod-nft-offload 不在此列：LEDE 的 firewall4 Makefile 硬依赖
# +kmod-nft-offload，配置写 not set 也会被 select 拉回（2026-12-31 两机型
# CI 实证），禁止它等于禁止 firewall4。模块在固件里不等于启用分载；
# 真正的不变量是 fw4 flow_offloading 关闭、NSS ECM 接管，由下面对
# post_config 的检查保证（97-ipq60xx-firewall 首次启动置 0）。
FORBIDDEN=(
  # kmod-qca-mcs：2026-12-31 上游 6.18 内核下编译失败，暂时禁止；
  # 上游修复、实编通过后再从禁止名单移除并加回两机型 config
  CONFIG_PACKAGE_kmod-qca-mcs
  CONFIG_PACKAGE_luci-app-turboacc
  CONFIG_PACKAGE_luci-app-zram
  CONFIG_PACKAGE_qca-nss-ecm
  CONFIG_PACKAGE_kmod-ipt-offload
  CONFIG_PACKAGE_kmod-shortcut-fe
  CONFIG_PACKAGE_kmod-shortcut-fe-cm
)

check_config_file() {
  local file="$1"
  [ -f "$file" ] || { err "配置文件不存在: $file"; return; }
  local sym
  for sym in "${REQUIRED[@]}"; do
    grep -q "^${sym}=y" "$file" || err "$file 缺少 ${sym}=y"
  done
  for sym in "${FORBIDDEN[@]}"; do
    if grep -q "^${sym}=y" "$file"; then
      err "$file 含禁止符号 ${sym}=y（死符号或与 NSS 冲突）"
    fi
  done
}

if [ "${1:-}" = "--defconfig" ]; then
  # CI 模式：只查 defconfig 后的 .config，关键符号必须活过 defconfig
  check_config_file "${2:?用法: --defconfig <.config 路径>}"
  grep -q '^CONFIG_TARGET_qualcommax_ipq60xx_DEVICE_jdcloud_re-' "${2}" \
    || err ".config 里没有京东云 IPQ60xx 设备符号"
  [ -x files/usr/bin/aerowrt ] || err "files/usr/bin/aerowrt 不存在或不可执行（AeroWrt 未注入）"
  grep -q "option enabled '0'" files/etc/config/aerowrt 2>/dev/null \
    || err "AeroWrt 默认不是关闭状态"
  # kmod-nft-offload 被 firewall4 硬依赖带入固件，靠首次启动关分载保证 NSS 独占
  grep -q "flow_offloading='0'" package/base-files/files/etc/uci-defaults/97-ipq60xx-firewall 2>/dev/null \
    || err "97-ipq60xx-firewall 未关闭 flow_offloading（与 NSS ECM 冲突）"
  grep -q "flow_offloading_hw='0'" package/base-files/files/etc/uci-defaults/97-ipq60xx-firewall 2>/dev/null \
    || err "97-ipq60xx-firewall 未关闭 flow_offloading_hw"
  [ "$FAIL" -eq 0 ] && ok "defconfig 合同全部满足"
  exit "$FAIL"
fi

# 本地模式：在 LedeWRT 仓库根目录运行
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CS="$ROOT/configs/京东云 IPQ60xx RE-CS-02.config"
SS="$ROOT/configs/京东云 IPQ60xx RE-SS-01.config"
check_config_file "$CS"
check_config_file "$SS"
grep -q '^CONFIG_TARGET_qualcommax_ipq60xx_DEVICE_jdcloud_re-cs-02=y' "$CS" \
  || err "RE-CS-02 设备符号不对"
grep -q '^CONFIG_TARGET_qualcommax_ipq60xx_DEVICE_jdcloud_re-ss-01=y' "$SS" \
  || err "RE-SS-01 设备符号不对"

# 两机型差异仅限硬件差异：去掉设备行、注释、空行后必须完全一致
norm() { grep -vE '^#|^$|DEVICE_jdcloud' "$1"; }
if ! diff <(norm "$CS") <(norm "$SS") >/dev/null; then
  err "两机型配置存在硬件差异以外的不一致:"
  diff <(norm "$CS") <(norm "$SS") >&2 || true
fi

# AeroWrt 集成：钉版 + sha256 校验 + 失败退出 + 默认关闭
INST="$ROOT/scripts/install_aerowrt.sh"
[ -f "$INST" ] || err "scripts/install_aerowrt.sh 不存在"
if [ -f "$INST" ]; then
  grep -qE '^AEROWRT_VERSION="[0-9]' "$INST" || err "AeroWrt 版本未钉住"
  grep -qE '^AEROWRT_SHA256="[0-9a-f]{64}"' "$INST" || err "AeroWrt sha256 未钉住"
  grep -q 'sha256sum -c' "$INST" || err "AeroWrt 集成缺 sha256 校验"
  grep -q 'set -e' "$INST" || err "AeroWrt 集成缺 set -e（失败必须让编译失败）"
  grep -q "option enabled '0'" "$INST" || err "AeroWrt 集成未处理默认关闭"
  grep -q 'releases/latest' "$INST" && err "AeroWrt 集成不许用 latest 浮动版本"
fi
grep -q 'install_aerowrt.sh' "$ROOT/.github/workflows/LedeWRT.yml" \
  || err "workflow 未调用 install_aerowrt.sh"
grep -q 'check_ipq60xx_config.sh --defconfig' "$ROOT/.github/workflows/LedeWRT.yml" \
  || err "workflow 未做 defconfig 合同校验"

# post_config：RPS 必须持久化（init.d），不许再写一次性 uci-defaults 绑定、
# 不许全 IRQ 轮询、不许与 ECM 重复写 conntrack_max
PC="$ROOT/scripts/post_config.sh"
grep -q '/etc/init.d/ipq60xx-rps' "$PC" || err "post_config 缺持久化 RPS init 服务"
grep -q '98-ipq60xx-rps-irq' "$PC" && err "post_config 还有旧的一次性 RPS 脚本"
grep -q 'smp_affinity' "$PC" && err "post_config 还有全 IRQ 手工绑定（与 irqbalance 冲突）"
grep -q 'nf_conntrack_max=' "$PC" && err "post_config 与 qca-nss-ecm 重复写 conntrack_max"
grep -q "flow_offloading='0'" "$PC" || err "post_config 未关闭 fw4 flow_offloading（kmod-nft-offload 在固件里，必须靠它保证 NSS 独占）"
grep -q "flow_offloading_hw='0'" "$PC" || err "post_config 未关闭 fw4 flow_offloading_hw"


# OTA 在线更新：脚本存在、型号映射正确、校验门禁齐全、workflow 上传 sha256sums
OTA="$ROOT/ota/wrt-update"
[ -f "$OTA" ] || err "ota/wrt-update 不存在"
if [ -f "$OTA" ]; then
  grep -q 'jdcloud,re-cs-02) MODEL="IPQ60xx-RE-CS-02"' "$OTA" || err "OTA 型号映射 RE-CS-02 不对"
  grep -q 'jdcloud,re-ss-01) MODEL="IPQ60xx-RE-SS-01"' "$OTA" || err "OTA 型号映射 RE-SS-01 不对"
  grep -q 'gehua,ghl-r-001)  MODEL="MT7621"' "$OTA" || err "OTA 型号映射 MT7621 不对"
  grep -q 'sha256sum' "$OTA" || err "OTA 缺 sha256 校验门禁"
  grep -q 'sysupgrade -T' "$OTA" || err "OTA 缺 sysupgrade -T 门禁"
  grep -q 'gitshang5018/LedeWRT' "$OTA" || err "OTA 默认仓库不对"
fi
INST_OTA="$ROOT/scripts/install_ota.sh"
[ -f "$INST_OTA" ] || err "scripts/install_ota.sh 不存在"
if [ -f "$INST_OTA" ]; then
  grep -q '"京东云 IPQ60xx RE-CS-02") MODEL="IPQ60xx-RE-CS-02"' "$INST_OTA" || err "install_ota 映射 RE-CS-02 不对"
  grep -q '"京东云 IPQ60xx RE-SS-01") MODEL="IPQ60xx-RE-SS-01"' "$INST_OTA" || err "install_ota 映射 RE-SS-01 不对"
  grep -q 'wrt-release' "$INST_OTA" || err "install_ota 未注入 /etc/wrt-release"
fi
grep -q 'install_ota.sh' "$ROOT/.github/workflows/LedeWRT.yml" || err "workflow 未调用 install_ota.sh"
grep -q 'sha256sum \* > sha256sums' "$ROOT/.github/workflows/LedeWRT.yml" || err "workflow 未生成 sha256sums 随 Release 上传"
grep -q '^CONFIG_PACKAGE_ca-bundle=y' "$ROOT/configs/base.config" || err "base.config 缺 ca-bundle（OTA https 下载需要）"

[ "$FAIL" -eq 0 ] && ok "IPQ60xx 配置合同全部满足"
exit "$FAIL"
