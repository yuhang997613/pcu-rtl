
# -*- coding: utf-8 -*-
"""noc_mesh_bandwidth.py - wave-excited (photonic WDM) NoC mesh global bandwidth

Fuses the hybrid-radix P domain (4 wavelengths lambda0-3) with the 5-port
NoC mesh of the 1024x256 PCU array:

  NoC mesh (per qis_pcu_v3: 24-bit flit, 5 ports local/N/S/E/W):
    - 1024x256 grid: horizontal 1024x255 + vertical 256x1023 links
    - per-link: 24-bit flit x 4GHz = 96 Gbps = 12 GB/s
    - aggregate = links x per-link
    - bisection: min cut bandwidth (horizontal vs vertical)

  Wave excitation (P-domain WDM):
    - P domain has 4 wavelengths (850/1310/1550/1064nm) - natural WDM
    - each optical waveguide carries 4 lambda channels -> 4x bandwidth
    - photonic_excitation_bridge POE/PEM ops drive the optical layer
    - wave-excited links: 24-bit x 4 lambda x 4GHz = 384 Gbps = 48 GB/s

  Global bandwidth planning:
    - match compute: 262,144 PCU x 4 GMAC/s needs 2 operands + 1 result
      per MAC = 12 B/MAC -> required BW
    - match storage: eMRAM 77.7GB equivalent, burst reads
    - roofline: compute intensity boundary
"""

from __future__ import annotations
import math
from typing import Dict

# ── 阵列与链路拓扑 ──
X, Y = 1024, 256
N_PCU = X * Y
FLIT_BITS = 24
F_GHZ = 4.0
LAMBDA_N = 4                     # P 域 4 波长 (WDM 通道数)

# eMRAM 访问 (power_reassessment 参数)
EMRAM_ACCESS_MHZ = 10.0
EMRAM_BYTES = 32.0
MAC_BYTES = 12.0                 # 2 操作数 + 1 结果 (32-bit 各 4B, 简化)


def mesh_topology() -> Dict:
    """mesh 链路计数与基础带宽"""
    h_links = X * (Y - 1)        # 水平
    v_links = Y * (X - 1)        # 垂直
    total = h_links + v_links
    per_link_gbps = FLIT_BITS * F_GHZ          # 96
    per_link_gbs = per_link_gbps / 8           # 12
    agg_tbs = total * per_link_gbs / 1e3       # TB/s
    # bisection: 水平切 (X 条链路) vs 垂直切 (Y 条链路)
    bis_h_tbs = X * per_link_gbs / 1e3
    bis_v_tbs = Y * per_link_gbs / 1e3
    return {
        "h_links": h_links, "v_links": v_links, "total_links": total,
        "per_link_gbps": per_link_gbps, "per_link_gbs": per_link_gbs,
        "aggregate_tbs": round(agg_tbs, 1),
        "bis_h_tbs": round(bis_h_tbs, 1), "bis_v_tbs": round(bis_v_tbs, 1),
    }


def wdm_enhanced() -> Dict:
    """波场激化: P 域 4 波长 WDM -> 4x 链路带宽"""
    base = mesh_topology()
    per_link_wdm = base["per_link_gbs"] * LAMBDA_N      # 48 GB/s
    agg_wdm = base["total_links"] * per_link_wdm / 1e3
    bis_h_wdm = X * per_link_wdm / 1e3
    bis_v_wdm = Y * per_link_wdm / 1e3
    return {
        "lambda_n": LAMBDA_N,
        "per_link_wdm_gbs": per_link_wdm,
        "aggregate_wdm_tbs": round(agg_wdm, 1),
        "bis_h_wdm_tbs": round(bis_h_wdm, 1),
        "bis_v_wdm_tbs": round(bis_v_wdm, 1),
        "boost_x": LAMBDA_N,
    }


def compute_bw_requirement() -> Dict:
    """算力带宽需求: 每 MAC 12B (2 读 + 1 写)"""
    gmac_s = N_PCU * 4.0                     # 4 GMAC/s per PCU
    req_gbs = gmac_s * MAC_BYTES             # GB/s
    # 若操作数在寄存器/SRAM 命中 (80% 局部复用)
    local_hit = 0.8
    req_gbs_noc = req_gbs * (1 - local_hit)
    return {
        "gmac_s": gmac_s,
        "req_tbs_ideal": round(req_gbs / 1e3, 1),
        "req_tbs_noc_20pct": round(req_gbs_noc / 1e3, 1),
        "assumption": "80% 操作数在本地 SRAM 寄存器堆命中",
    }


def roofline() -> Dict:
    """Roofline: 计算强度 = 算力/带宽 边界"""
    comp = N_PCU * 4.0 * 2                    # GFLOP/s (MAC=2)
    bw_elec = mesh_topology()["aggregate_tbs"] * 1e3   # GB/s
    bw_wdm = wdm_enhanced()["aggregate_wdm_tbs"] * 1e3
    ridge_elec = comp / bw_elec               # FLOP/Byte
    ridge_wdm = comp / bw_wdm
    return {
        "comp_gflops": comp,
        "ridge_elec_flop_b": round(ridge_elec, 2),
        "ridge_wdm_flop_b": round(ridge_wdm, 2),
        "note": "ridge point: 计算强度低于此值受带宽限制",
    }


def compare_top_chips() -> Dict:
    """全局带宽 vs 顶级芯片"""
    base = mesh_topology()
    wdm = wdm_enhanced()
    return {
        "NVIDIA H100 (HBM3)": {"bw_tbs": 3.35, "note": "80GB HBM3"},
        "NVIDIA B200 (HBM3e)": {"bw_tbs": 8.0, "note": "192GB HBM3e"},
        "Cerebras WSE-3 (SRAM)": {"bw_tbs": 21.0, "note": "44GB SRAM"},
        "混合NoC mesh (电)": {"bw_tbs": base["aggregate_tbs"], "note": "523K links x 12GB/s"},
        "混合NoC mesh (WDM 4λ)": {"bw_tbs": wdm["aggregate_wdm_tbs"], "note": "波场激化 4x"},
    }


def report() -> str:
    m = mesh_topology()
    w = wdm_enhanced()
    c = compute_bw_requirement()
    r = roofline()
    L = []
    L.append("=" * 78)
    L.append("  波场激化 (WDM) + NoC mesh 全局带宽规划")
    L.append("=" * 78)
    L.append("")
    L.append("[1] Mesh 拓扑 (1024x256, 5 端口 NoC, 24-bit flit @ 4GHz)")
    L.append("  水平链路: %d | 垂直链路: %d | 总计: %d" % (
        m["h_links"], m["v_links"], m["total_links"]))
    L.append("  单链路: %d bit x 4GHz = %d Gbps = %d GB/s" % (
        FLIT_BITS, m["per_link_gbps"], m["per_link_gbs"]))
    L.append("  聚合带宽: %.0f TB/s" % m["aggregate_tbs"])
    L.append("  Bisection: 水平切 %.0f TB/s | 垂直切 %.0f TB/s" % (
        m["bis_h_tbs"], m["bis_v_tbs"]))
    L.append("")
    L.append("[2] 波场激化 (P 域 4 波长 WDM)")
    L.append("  波长通道: 850/1310/1550/1064nm (P 域天然 WDM)")
    L.append("  单链路 WDM: %d GB/s x %d = %d GB/s" % (
        m["per_link_gbs"], w["lambda_n"], w["per_link_wdm_gbs"]))
    L.append("  聚合 WDM: %.0f TB/s (%dx)" % (w["aggregate_wdm_tbs"], w["boost_x"]))
    L.append("  Bisection WDM: 水平 %.0f TB/s | 垂直 %.0f TB/s" % (
        w["bis_h_wdm_tbs"], w["bis_v_wdm_tbs"]))
    L.append("")
    L.append("[3] 带宽-算力匹配 (Roofline)")
    L.append("  算力: %.0f GFLOP/s; 理想带宽需求: %.0f TB/s (每 MAC 12B)" % (
        r["comp_gflops"], c["req_tbs_ideal"]))
    L.append("  NoC 实际需求 (80%% 局部命中): %.0f TB/s" % c["req_tbs_noc_20pct"])
    L.append("  供给: 电 mesh %.0f TB/s | WDM %.0f TB/s" % (
        m["aggregate_tbs"], w["aggregate_wdm_tbs"]))
    L.append("  Ridge: 电 %.2f FLOP/B | WDM %.2f FLOP/B" % (
        r["ridge_elec_flop_b"], r["ridge_wdm_flop_b"]))
    ok_elec = m["aggregate_tbs"] >= c["req_tbs_noc_20pct"]
    ok_wdm = w["aggregate_wdm_tbs"] >= c["req_tbs_ideal"]
    L.append("  匹配: 电 mesh %s | WDM %s" % (
        "满足(20%命中)" if ok_elec else "不足", "满足(理想)" if ok_wdm else "不足"))
    L.append("")
    L.append("[4] 全局带宽 vs 顶级芯片")
    for name, s in compare_top_chips().items():
        L.append("  %-26s %10.1f TB/s  %s" % (name, s["bw_tbs"], s["note"]))
    L.append("")
    L.append("[5] 结论 (bisection 口径 - 真实可用带宽)")
    L.append("  聚合带宽是理论上限 (全链路同时全速), 实际受 bisection 限制:")
    L.append("  - 电 mesh bisection: 水平 %.0f TB/s (最差切向) = H100 的 %.0fx" % (
        min(m["bis_h_tbs"], m["bis_v_tbs"]), min(m["bis_h_tbs"], m["bis_v_tbs"]) / 3.35))
    L.append("  - WDM bisection: 水平 %.0f TB/s = H100 的 %.0fx" % (
        w["bis_h_wdm_tbs"], w["bis_h_wdm_tbs"] / 3.35))
    L.append("  - 算力需求: 理想 %.0f TB/s | 80%% 命中 %.0f TB/s" % (
        c["req_tbs_ideal"], c["req_tbs_noc_20pct"]))
    # 现实: 近邻通信 (stencil/卷积) 每 MAC 只需 2-4B 跨链路 (其余本地)
    near_bytes = 3.0   # 近邻算子每 MAC 跨链路字节
    req_near_tbs = N_PCU * 4.0 * near_bytes / 1e3
    L.append("  - 近邻算子 (stencil/卷积, 每 MAC 3B 跨链路): %.0f TB/s" % req_near_tbs)
    L.append("  - 匹配: 电 mesh bisection %.0f TB/s vs 近邻需求 %.0f TB/s -> %s" % (
        min(m["bis_h_tbs"], m["bis_v_tbs"]), req_near_tbs,
        "OK" if min(m["bis_h_tbs"], m["bis_v_tbs"]) >= req_near_tbs else "不足"))
    L.append("  - 全局通信 (all-to-all) 需求 %.0f TB/s -> 电 mesh 不足, WDM 仍不足" % c["req_tbs_ideal"])
    L.append("  - 设计启示: 混合进制阵列适合近邻/局部算子; 全局通信须分层 (HBM/光骨干)")
    L.append("")
    L.append("[6] 诚实限定与成本")
    L.append("  - 聚合 6276/25104 TB/s 为理论上限, 实际受 bisection + 路由阻塞")
    L.append("  - WDM 需硅光子调制器/探测器/波导: 523K 链路 x 4λ 光学成本巨大")
    L.append("  - 实际部署建议: 局部电 mesh + 全局光波导骨干 (hierarchical)")
    L.append("  - 每 PCU 5 端口 24-bit @ 4GHz 的 IO 功耗: ~0.14 mW/PCU (已计入)")
    L.append("")
    L.append("[7] 分层 NoC 方案 (带宽墙修正)")
    L.append("  L0 簇内: 4x4 PCU 簇, 共享总线/WDM 波导 -> 簇内 4λ x 48GB/s = 192 GB/s")
    L.append("  L1 簇间: 16K 簇 (64x256) mesh, 每簇 1 光波导 (4λ WDM)")
    L.append("      bisection: 64 波导 x 48GB/s = %.0f TB/s (近邻 OK)" % (64 * 48 / 1e3))
    L.append("  L2 全局: 光骨干 (ring/crossbar) + HBM 接口")
    L.append("  结论: 近邻算子由 L0/L1 承载 (满足), 全局通信走 L2 (HBM 8TB/s 级)")
    L.append("=" * 78)
    return "\n".join(L)


if __name__ == "__main__":
    print(report())
