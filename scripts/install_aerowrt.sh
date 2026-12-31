#!/bin/bash
# 把 AeroWrt（Discli 自有代理插件）钉版 IPK 注入固件 files/ overlay。
# 来源：gitshang5018/Build_ImmortalWrt 的 AeroWrt Release。
# 升级方法：改下面三个变量（版本、tag、sha256），不要用 latest 浮动。
# 下载或校验失败直接退出非零，让编译失败，不许静默出没有 AeroWrt 的固件。
set -euo pipefail

AEROWRT_VERSION="1.1.0-136"
AEROWRT_TAG="aerowrt-20261231_123541"
AEROWRT_ARCH="aarch64_cortex-a53"
AEROWRT_SHA256="7bd8d2bbc2a3cdeba0768ab3a80a0ad461ff3e79fd9921a38792f29ffc43ec0d"

IPK="aerowrt_${AEROWRT_VERSION}_${AEROWRT_ARCH}.ipk"
URL="https://github.com/gitshang5018/Build_ImmortalWrt/releases/download/${AEROWRT_TAG}/${IPK}"

# 必须在 LEDE 源码根目录执行（workflow 里的工作目录）
[ -f feeds.conf.default ] || { echo "[aerowrt] 错误：不在 LEDE 源码根目录" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "[aerowrt] 下载 $URL"
curl -fL --retry 3 -o "$TMP/$IPK" "$URL"

echo "[aerowrt] 校验 sha256"
echo "${AEROWRT_SHA256}  $TMP/$IPK" | sha256sum -c -

# IPK 是 tar.gz 包裹 control.tar.gz + data.tar.gz；只取 data 部分进 overlay
mkdir -p "$TMP/ipk" files
tar -xzf "$TMP/$IPK" -C "$TMP/ipk"
[ -f "$TMP/ipk/data.tar.gz" ] || { echo "[aerowrt] 错误：IPK 里没有 data.tar.gz" >&2; exit 1; }
tar -xzf "$TMP/ipk/data.tar.gz" -C files

# 关键文件必须在位，缺一即失败
for f in files/usr/bin/aerowrt files/etc/init.d/aerowrt files/etc/config/aerowrt; do
  [ -e "$f" ] || { echo "[aerowrt] 错误：注入后缺少 $f" >&2; exit 1; }
done
chmod +x files/usr/bin/aerowrt files/etc/init.d/aerowrt

# 默认关闭：IPK 自带配置 enabled=1，会开机抢流量；与 ssr-plus 共存时由用户手动开。
# init 服务保持 enable（rc.d 链接），用户在 LuCI 里打开开关即可启动，不用 SSH。
sed -i "s/option enabled '1'/option enabled '0'/" files/etc/config/aerowrt
grep -q "option enabled '0'" files/etc/config/aerowrt || {
  echo "[aerowrt] 错误：未能把默认 enabled 改为 0" >&2; exit 1; }
mkdir -p files/etc/rc.d
ln -sf ../init.d/aerowrt files/etc/rc.d/S95aerowrt

echo "[aerowrt] 已注入 v${AEROWRT_VERSION}（默认关闭，LuCI 手动开启）"
