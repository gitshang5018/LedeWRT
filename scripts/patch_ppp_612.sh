#!/bin/bash
set -e
# Sync QCA NSS ECM PPPoE offload patch for Linux 6.12+
# Upstream 6.12 removed struct ppp { stats64 } -> pcpu_sw_netstats via dev->tstats.
# 2026-12 核对：上游 patches-6.12 与 patches-6.18 的 0600-2 均已自带 tstats 形态，
# 本脚本现在是防回归检查：哪个目录的补丁若退回 stats64，就原地重写；已修复则跳过。
for PATCH in \
  target/linux/qualcommax/patches-6.12/0600-2-qca-nss-ecm-support-PPPOE-offload.patch \
  target/linux/qualcommax/patches-6.18/0600-2-qca-nss-ecm-support-PPPOE-offload.patch; do
if [ ! -f "$PATCH" ]; then
  echo "[ppp612] skip: $PATCH not found"
  continue
fi
if grep -q "this_cpu_ptr(dev->tstats)" "$PATCH"; then
  echo "[ppp612] already fixed: $PATCH"
  continue
fi
if ! grep -q "ppp->stats64" "$PATCH"; then
  echo "[ppp612] no stats64 reference, nothing to do: $PATCH"
  continue
fi

echo "[ppp612] fixing $PATCH for Linux 6.12"

PYBIN="python3"
command -v python3 >/dev/null 2>&1 || PYBIN="python"
# CI 上一定是 python3，本地 git bash 可能只有 python
"$PYBIN" - "$PATCH" <<'PYEOF'
import pathlib, sys, re
path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8", errors="ignore")

old = (
"+\tppp_xmit_lock(ppp);\n"
"+\tppp->stats64.tx_packets += tx_packets;\n"
"+\tppp->stats64.tx_bytes += tx_bytes;\n"
"+\tppp->dev->stats.tx_errors += tx_errors;\n"
"+\tppp->dev->stats.tx_dropped += tx_dropped;\n"
"+\tif (tx_packets)\n"
"+\t\tppp->last_xmit = jiffies;\n"
"+\tppp_xmit_unlock(ppp);\n"
"\n"
"+\tppp_recv_lock(ppp);\n"
"+\tppp->stats64.rx_packets += rx_packets;\n"
"+\tppp->stats64.rx_bytes += rx_bytes;\n"
"+\tppp->dev->stats.rx_errors += rx_errors;\n"
"+\tppp->dev->stats.rx_dropped += rx_dropped;\n"
"+\tif (rx_packets)\n"
"+\t\tppp->last_recv = jiffies;\n"
"+\tppp_recv_unlock(ppp);"
)

new = (
"+\tif (rx_packets || rx_bytes || tx_packets || tx_bytes) {\n"
"+\t\tstruct pcpu_sw_netstats *tstats;\n"
"+\t\tif (rx_packets || rx_bytes) {\n"
"+\t\t\ttstats = this_cpu_ptr(dev->tstats);\n"
"+\t\t\tu64_stats_update_begin(&tstats->syncp);\n"
"+\t\t\tu64_stats_add(&tstats->rx_packets, rx_packets);\n"
"+\t\t\tu64_stats_add(&tstats->rx_bytes, rx_bytes);\n"
"+\t\t\tu64_stats_update_end(&tstats->syncp);\n"
"+\t\t}\n"
"+\t\tif (tx_packets || tx_bytes) {\n"
"+\t\t\ttstats = this_cpu_ptr(dev->tstats);\n"
"+\t\t\tu64_stats_update_begin(&tstats->syncp);\n"
"+\t\t\tu64_stats_add(&tstats->tx_packets, tx_packets);\n"
"+\t\t\tu64_stats_add(&tstats->tx_bytes, tx_bytes);\n"
"+\t\t\tu64_stats_update_end(&tstats->syncp);\n"
"+\t\t}\n"
"+\t}\n"
"+\tdev->stats.tx_errors += tx_errors;\n"
"+\tdev->stats.tx_dropped += tx_dropped;\n"
"+\tdev->stats.rx_errors += rx_errors;\n"
"+\tdev->stats.rx_dropped += rx_dropped;\n"
"+\tif (tx_packets)\n"
"+\t\tWRITE_ONCE(ppp->last_xmit, jiffies);\n"
"+\tif (rx_packets)\n"
"+\t\tWRITE_ONCE(ppp->last_recv, jiffies);"
)

if old in text:
    text = text.replace(old, new)
    path.write_text(text, encoding="utf-8")
    print("[ppp612] patched via exact match")
else:
    pat = re.compile(
        r"\+\tppp_xmit_lock\(ppp\);\n"
        r"\+\tppp->stats64\.tx_packets.*?\n"
        r"\+\tppp->stats64\.tx_bytes.*?\n"
        r"\+\tppp->dev->stats\.tx_errors.*?\n"
        r"\+\tppp->dev->stats\.tx_dropped.*?\n"
        r"\+\tif \(tx_packets\)\n"
        r"\+\t\tppp->last_xmit.*?\n"
        r"\+\tppp_xmit_unlock\(ppp\);\n\n"
        r"\+\tppp_recv_lock\(ppp\);\n"
        r"\+\tppp->stats64\.rx_packets.*?\n"
        r"\+\tppp->stats64\.rx_bytes.*?\n"
        r"\+\tppp->dev->stats\.rx_errors.*?\n"
        r"\+\tppp->dev->stats\.rx_dropped.*?\n"
        r"\+\tif \(rx_packets\)\n"
        r"\+\t\tppp->last_recv.*?\n"
        r"\+\tppp_recv_unlock\(ppp\);"
    )
    m = pat.search(text)
    if m:
        text = text[:m.start()] + new + text[m.end():]
        path.write_text(text, encoding="utf-8")
        print("[ppp612] patched via regex")
    else:
        print("[ppp612] ERROR: old snippet not found")
        for i, line in enumerate(text.splitlines()):
            if "stats64" in line:
                print(f"{i}: {repr(line)}")
        sys.exit(1)

text2 = path.read_text(encoding="utf-8", errors="ignore")
assert "ppp->stats64" not in text2, "stats64 still present!"
assert "this_cpu_ptr(dev->tstats)" in text2, "tstats not injected!"
print("[ppp612] verify OK")
PYEOF

echo "[ppp612] done: $PATCH"
grep -n "ppp_update_stats\|tstats\|WRITE_ONCE" "$PATCH" | head -20 || true
done
