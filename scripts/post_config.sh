#!/bin/bash
DEVICE_MODEL=$1

# ====== 后置修补：强制覆盖 defconfig 自动启用的开源 WiFi 驱动 ======
if [ "$DEVICE_MODEL" = "歌华链 MT7621" ]; then
  sed -i '/CONFIG_PACKAGE_kmod-mt76/d' .config
  sed -i '/CONFIG_PACKAGE_kmod-mt7603=/d' .config
  sed -i '/CONFIG_PACKAGE_kmod-mt76x2=/d' .config
  sed -i '/CONFIG_PACKAGE_kmod-mt76-core/d' .config
  sed -i '/CONFIG_PACKAGE_kmod-mt76-connac/d' .config
  sed -i '/CONFIG_PACKAGE_wpad-basic/d' .config
  cat >> .config <<'WIFI_FIX'
# CONFIG_PACKAGE_kmod-mt76 is not set
# CONFIG_PACKAGE_kmod-mt76-core is not set
# CONFIG_PACKAGE_kmod-mt76-connac is not set
# CONFIG_PACKAGE_kmod-mt7603 is not set
# CONFIG_PACKAGE_kmod-mt76x2 is not set
# CONFIG_PACKAGE_wpad-basic-mbedtls is not set
# CONFIG_PACKAGE_wpad-basic-wolfssl is not set
CONFIG_PACKAGE_kmod-mt7603e=y
CONFIG_PACKAGE_kmod-mt76x2e=y
CONFIG_PACKAGE_luci-app-mtwifi=y
WIFI_FIX
fi

# 网络配置修改 (仅修改默认 IP，其余保持系统默认)
if [ -f ./package/lean/default-settings/files/zzz-default-settings ]; then
  sed -i "2i # network config" ./package/lean/default-settings/files/zzz-default-settings
  sed -i "3i uci set network.lan.ipaddr='10.10.10.1'" ./package/lean/default-settings/files/zzz-default-settings
  sed -i '4i uci commit network' ./package/lean/default-settings/files/zzz-default-settings
fi

# ====== MT7621 闭源 WiFi 开机自启动 ======
# 原理说明:
#   闭源驱动存在启动时序竞争问题：内核模块加载完成后，ra*/rai* 接口可能还未就绪，
#   导致 WiFi 无法跟随 network 服务自动启动。
#
# 历史方案（已废弃）:
#   将 init.d 脚本文件放在 default-settings/files/etc/init.d/ 目录下，但 Lean 的
#   default-settings 包的 Makefile 只安装 zzz-default-settings 到 /etc/uci-defaults/，
#   不会递归安装 files/etc/init.d/ 子目录，导致脚本根本没被打包进固件。
#
# 当前方案（双保险）:
#   1. 利用 base-files 包的 /etc/uci-defaults/ 机制：在该目录放置脚本，系统首次启动时
#      自动执行，执行成功后自动删除。base-files 包一定会安装该目录下的所有文件。
#      脚本在首次启动时动态创建 /etc/init.d/mtwifi-init 并 enable。
#   2. 同时修改 /etc/rc.local 写入兜底的延迟 mtkwifi reload。

if [ "$DEVICE_MODEL" = "歌华链 MT7621" ]; then
  # --- 方案 1: uci-defaults 首次启动脚本（在首次启动时动态创建 init.d 服务） ---
  UCI_DEFAULTS_DIR=./package/base-files/files/etc/uci-defaults
  mkdir -p "$UCI_DEFAULTS_DIR"
  cat > "$UCI_DEFAULTS_DIR/99-mtwifi-init" <<'UCIDEFAULT'
#!/bin/sh
# 动态创建 init.d 服务脚本
cat > /etc/init.d/mtwifi-init <<'INITEOF'
#!/bin/sh /etc/rc.common
START=99

start() {
    # 后台延迟执行，避免阻塞系统启动流程
    (
        sleep 15
        /sbin/mtkwifi reload
        logger -t mtwifi-init "闭源 WiFi 驱动重载完成"
    ) &
}

stop() {
    /sbin/mtkwifi down 2>/dev/null
}
INITEOF
chmod +x /etc/init.d/mtwifi-init
/etc/init.d/mtwifi-init enable

# 兜底：在 rc.local 的 exit 0 前插入延迟重载命令
if [ -f /etc/rc.local ] && ! grep -q 'mtkwifi reload' /etc/rc.local; then
    sed -i '/^exit 0/i (sleep 20 && /sbin/mtkwifi reload && logger -t rc.local "WiFi 兜底重载完成") &' /etc/rc.local
fi

exit 0
UCIDEFAULT
  chmod +x "$UCI_DEFAULTS_DIR/99-mtwifi-init"
fi

# ====== 京东云 IPQ60xx 无线转发性能优化 (RE-CS-02 / RE-SS-01) ======
if [ "$DEVICE_MODEL" = "京东云 IPQ60xx RE-CS-02" ] || [ "$DEVICE_MODEL" = "京东云 IPQ60xx RE-SS-01" ]; then
  # --- 1) sysctl 优化：RPS/RFS、Buffer、BBR、NSS 友好 ---
  mkdir -p ./package/base-files/files/etc/sysctl.d
  cat > ./package/base-files/files/etc/sysctl.d/99-ipq60xx-wireless.conf <<'SYSCTL'
# IPQ6010 四核 A53，无线三频高并发，RPS/RFS 把软中断分散到多核
net.core.rps_sock_flow_entries=32768
net.core.netdev_max_backlog=4096
net.core.rmem_max=16777216
net.core.wmem_max=16777216
net.core.optmem_max=8192
net.ipv4.tcp_rmem=4096 87380 16777216
net.ipv4.tcp_wmem=4096 65536 16777216
net.ipv4.tcp_congestion_control=bbr
net.ipv4.tcp_notsent_lowat=16384
# conntrack 适中，1G内存不宜过大
net.netfilter.nf_conntrack_max=32768
# NSS ECM 满载时避免 drop 过早
net.ipv4.tcp_slow_start_after_idle=0
# bridge/nat 加速相关
net.bridge.bridge-nf-call-iptables=0
net.bridge.bridge-nf-call-ip6tables=0
SYSCTL

  # --- 2) IRQ 亲和 + RPS 静态绑定 (首次启动执行) ---
  UCI_DEFAULTS_DIR=./package/base-files/files/etc/uci-defaults
  mkdir -p "$UCI_DEFAULTS_DIR"
  cat > "$UCI_DEFAULTS_DIR/98-ipq60xx-rps-irq" <<'UCI99'
#!/bin/sh
# irqbalance 已装则启用，否则手工绑定
if [ -x /etc/init.d/irqbalance ]; then
  /etc/init.d/irqbalance enable 2>/dev/null
fi
# RPS: 把 eth0/eth1/wlan* 的 rx-queue 绑到 4 核 (f=1111b)
for netdev in eth0 eth1 wlan0 wlan1 wlan2 2>/dev/null; do
  for q in /sys/class/net/$netdev/queues/rx-*/rps_cpus 2>/dev/null; do
    echo f > "$q" 2>/dev/null
    echo 4096 > "${q%rps_cpus}rps_flow_cnt" 2>/dev/null
  done
  # XPS: 发队列同样分散
  for q in /sys/class/net/$netdev/queues/tx-*/xps_cpus 2>/dev/null; do
    echo f > "$q" 2>/dev/null
  done
done
# ath11k 中断手工亲和 (兜底，若 irqbalance 未生效)
i=0
for irq in $(grep -l "ath11k\|qcom-pcie\|nss" /proc/interrupts 2>/dev/null | head -1); do :; done
for f in /proc/irq/*/smp_affinity 2>/dev/null; do
  # 轮询绑定 1->2->4->8
  case $((i % 4)) in 0) echo 1 > "$f" 2>/dev/null;; 1) echo 2 > "$f" 2>/dev/null;; 2) echo 4 > "$f" 2>/dev/null;; 3) echo 8 > "$f" 2>/dev/null;; esac
  i=$((i+1))
done
exit 0
UCI99
  chmod +x "$UCI_DEFAULTS_DIR/98-ipq60xx-rps-irq"

  # --- 3) 关闭 bridge netfilter，重压时无线->有线转发少走 iptables ---
  # 已在 sysctl 中设置，同时在 firewall uci-defaults 中兼容
  mkdir -p ./package/base-files/files/etc/uci-defaults
  cat > ./package/base-files/files/etc/uci-defaults/97-ipq60xx-firewall <<'FW99'
#!/bin/sh
uci set firewall.@defaults[0].flow_offloading='0' 2>/dev/null
# NSS ECM 已接管，不开软件 offload
uci set firewall.@defaults[0].flow_offloading_hw='0' 2>/dev/null
uci commit firewall 2>/dev/null
exit 0
FW99
  chmod +x ./package/base-files/files/etc/uci-defaults/97-ipq60xx-firewall
fi


