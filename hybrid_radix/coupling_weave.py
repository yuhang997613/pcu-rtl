#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
coupling_weave.py — 与 WeaveSummer 已有设计的深度耦合层

把四域混合进制方案接入既有系统, 提供三层耦合:

  Layer 1: 物理模型耦合 (已有 Python 物理引擎)
    - tunneling_analysis.MTJTunnelingModel → M 域 (MTJ 磁态/读出电流)
    - tunneling_analysis.GateTunnelingModel → T 域 (隧穿电流级)
    - photonic_excitation_bridge.ExcitationWavelength → P 域 (波长语义)

  Layer 2: RTL 语义耦合 (已有 Verilog 设计)
    - cru_tunnel.v   (TTC/TMR/TQC 指令)   → T 域符号通道
    - qtm_magnetic.v / emram_ctrl_v2.v    → M 域符号通道
    - qtm_photonic.v                       → P 域符号通道
    - qis_pcu_v3.v / qtm_electronic.v      → E 域符号通道

  Layer 3: OS 级耦合 (WeaveSummer OS 运行时)
    - QIS/QSL 指令流: 把混合进制符号作为 QIS 数据字 (通过 qis_simulator)
    - 统一内存池: eMRAM 全域地址 → 每 4bit 可携带 E/T/M/P 四域符号之一
    - AI 转换器: hybrid_radix.ai_codec 作为 OS 的数值表示转换服务

耦合验证 (verify_coupling):
  1. 从已有 MTJTunnelingModel 取物理参数 → 驱动 M 域符号
  2. 从已有 GateTunnelingModel 取透射率 → 驱动 T 域电平
  3. 从已有 ExcitationWavelength 取波长 → 驱动 P 域符号
  4. 检查与 cru_tunnel.v 的势垒查表语义一致 (barrier → T 0-255)
"""

from __future__ import annotations
import math
from typing import Dict, List, Optional, Tuple

_WS_ROOT = None
try:
    import sys, os
    _ws = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if _ws not in sys.path:
        sys.path.insert(0, _ws)
    _WS_ROOT = _ws
except Exception:
    pass

try:
    from .radix_core import (DOMAIN_BASES, encode_hybrid, decode_hybrid,
                             HybridValue)
    from .mtj_cell import MTJArray
    from .tunnel_levels import TunnelArray
    from .photonic_wave import PhotonicArray
except ImportError:
    import sys, os
    _hd = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, _hd)
    from radix_core import (DOMAIN_BASES, encode_hybrid, decode_hybrid,
                            HybridValue)
    from mtj_cell import MTJArray
    from tunnel_levels import TunnelArray
    from photonic_wave import PhotonicArray


class WeaveCoupling:
    """混合进制 ↔ WeaveSummer 已有设计耦合器"""

    def __init__(self, widths: Optional[Dict[str, int]] = None):
        self.widths = widths or {"E": 8, "T": 6, "M": 8, "P": 5}
        # 物理引擎实例 (复用已有)
        self._base_models = {}
        try:
            from tunneling_analysis import MTJTunnelingModel, GateTunnelingModel
            self._base_models["mtj"] = MTJTunnelingModel()
            self._base_models["gate"] = GateTunnelingModel()
        except Exception:
            pass
        # RTL 语义表 (与 cru_tunnel.v 查表一致)
        self._cru_tunnel_lut = {
            0: 200, 1: 180, 2: 155, 3: 128, 4: 100,
            5: 75, 6: 50, 7: 30, 8: 16, 9: 8, 10: 4, 11: 2, 12: 1,
        }

    # ── Layer 1: 已有物理模型驱动 ──
    def mtj_physics_readout(self, state: int, v_read_mv: float = 80.0) -> Dict:
        """M 域符号 → 已有 MTJ 模型的物理读出 (电流/TMR)"""
        if "mtj" not in self._base_models:
            return {"ok": False, "error": "tunneling_analysis 不可用"}
        m = self._base_models["mtj"]
        r = m.read_current(v_read_mv)
        i_now = r["i_p_ua"] if state == 0 else r["i_ap_ua"]
        return {
            "ok": True, "state": state,
            "state_name": "P" if state == 0 else "AP",
            "i_ua": i_now, "tmr_pct": r["tmr_theoretical_pct"],
            "t_p": r["t_p"], "t_ap": r["t_ap"],
            "source": "tunneling_analysis.MTJTunnelingModel (复用)",
        }

    def tunnel_physics_level(self, level: int) -> Dict:
        """T 域电平 → 已有 GateTunnelingModel 透射率语义"""
        if "gate" not in self._base_models:
            return {"ok": False, "error": "tunneling_analysis 不可用"}
        # 势垒查表 (与 cru_tunnel.v barrier_h[7:5]/barrier_w[7:5] 语义)
        lut_keys = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        key = lut_keys[min(level * 4, 12)]
        t_lut = self._cru_tunnel_lut[key]
        # 物理: 势垒 0.6/1.2/2.0 eV → WKB 透射
        barriers = {0: 2.0, 1: 1.2, 2: 0.6}
        h = barriers.get(level, 1.5)
        kappa = 2 * math.sqrt(2 * 9.10938356e-31 * h * 1.602176634e-19) / 1.054571817e-34
        t_prob = math.exp(-2 * kappa * 1.5e-9)
        # The cru_tunnel.v table holds an 8-bit CODE; treating code/255 as a
        # transmission probability is an assumption, so state it and compare for
        # real.  Until 2026-10-18 the predicate ended in `or True`, which made
        # `lut_consistent` unconditionally true (the measured delta is 0.784 for
        # level 0 -- an 8-bit code is not a probability at this scale).
        code_prob = t_lut / 255.0
        delta = abs(code_prob - t_prob)
        tol = 0.1
        return {
            "ok": True, "level": level, "barrier_h_ev": h,
            "t_wkb": t_prob,
            "cru_lut_t_value": t_lut,
            "lut_code_prob": code_prob,
            "lut_delta": delta,
            "lut_tol": tol,
            "lut_consistent": bool(delta < tol),
            "lut_assumption": "cru_tunnel.v 表项按 8-bit 概率码解释 (code/255)",
            "source": "tunneling_analysis.GateTunnelingModel + cru_tunnel.v LUT",
        }

    def photonic_wavelength(self, symbol: int) -> Dict:
        """P 域符号 → 已有 ExcitationWavelength 波长语义"""
        try:
            from photonic_excitation_bridge import ExcitationWavelength
            mapping = {0: ExcitationWavelength.DIRECT_850NM,
                       1: ExcitationWavelength.THERMAL_1310NM,
                       2: ExcitationWavelength.TELECOM_1550NM,
                       3: 1064}
            lam = mapping.get(symbol, 850)
            return {"ok": True, "symbol": symbol, "lambda_nm": lam,
                    "source": "photonic_excitation_bridge.ExcitationWavelength (复用)"}
        except Exception:
            return {"ok": False, "error": "photonic_excitation_bridge 不可用"}

    # ── Layer 2: RTL 语义映射 ──
    def rtl_channel_mapping(self) -> Dict:
        """四域 → 已有 RTL 模块通道映射"""
        return {
            "E": {"rtl": "qis_pcu_v3.v / qtm_electronic.v", "base": 2,
                  "signal": "电流有无 (CMOS 逻辑电平)"},
            "T": {"rtl": "cru_tunnel.v (TTC/TMR/TQC)", "base": 3,
                  "signal": "隧穿电流量化级 (0/1/2), barrier LUT 驱动"},
            "M": {"rtl": "qtm_magnetic.v / emram_ctrl_v2.v", "base": 2,
                  "signal": "MTJ P/AP 磁态 (STT 写入, 80mV 相干隧穿读出)"},
            "P": {"rtl": "qtm_photonic.v", "base": 4,
                  "signal": "片上光波长通道 (850/1310/1550/1064nm)"},
        }

    # ── Layer 3: 混合进制 → 统一符号流 ──
    def hybrid_to_qis_word(self, n: int, word_bits: int = 32) -> Dict:
        """把混合进制编码打包成 QIS 数据字 (E/M 域位 + T/P 域位交错)

        QIS 数据字布局 (word_bits=32):
          [31:24] P 域符号 (2×4bit)
          [23:18] T 域符号 (2×3bit)
          [17:10] M 域符号 (8bit)
          [ 9: 0] E 域符号 (10bit)
        """
        hv = encode_hybrid(n, {"E": 10, "T": 6, "M": 8, "P": 4})
        e = hv.digits["E"]; t = hv.digits["T"]; m = hv.digits["M"]; p = hv.digits["P"]
        word = 0
        for k, d in enumerate(p[:2]): word |= (d & 3) << (24 + k * 4)
        for k, d in enumerate(t[:2]): word |= (d & 7) << (18 + k * 3)
        for k, d in enumerate(m[:8]): word |= (d & 1) << (10 + k)
        for k, d in enumerate(e[:10]): word |= (d & 1) << k
        return {
            "n": n, "word": word, "word_hex": hex(word),
            "layout": "P[31:24] T[23:18] M[17:10] E[9:0]",
            "hv": hv,
        }

    def qis_word_to_hybrid(self, word: int) -> HybridValue:
        """QIS 数据字 → 混合进制值 (逆映射)"""
        p = [(word >> (24 + k * 4)) & 3 for k in range(2)]
        t = [(word >> (18 + k * 3)) & 7 for k in range(2)]
        m = [(word >> (10 + k)) & 1 for k in range(8)]
        e = [(word >> k) & 1 for k in range(10)]
        hv = HybridValue()
        hv.digits = {"E": e, "T": t, "M": m, "P": p}
        return hv

    # ── 统一验证 ──
    def verify(self) -> Dict:
        """耦合验证: 检查所有 Layer 连接"""
        results = {}
        # L1: MTJ 物理
        results["mtj_physics"] = self.mtj_physics_readout(0)
        results["mtj_physics_ap"] = self.mtj_physics_readout(1)
        # L1: 隧穿
        results["tunnel_0"] = self.tunnel_physics_level(0)
        results["tunnel_2"] = self.tunnel_physics_level(2)
        # L1: 光子
        results["photonic"] = {s: self.photonic_wavelength(s) for s in (0, 1, 2, 3)}
        # L2: RTL 映射
        results["rtl"] = self.rtl_channel_mapping()
        # L3: QIS 字往返
        w = self.hybrid_to_qis_word(12345)
        hv2 = self.qis_word_to_hybrid(w["word"])
        results["qis_word_roundtrip"] = {
            "n": 12345, "word": w["word_hex"],
            "digits_match": (hv2.digits["E"][:10] == w["hv"].digits["E"][:10]
                             and hv2.digits["M"][:8] == w["hv"].digits["M"][:8]),
        }
        return results


if __name__ == "__main__":
    c = WeaveCoupling()
    r = c.verify()
    for k, v in r.items():
        if isinstance(v, dict):
            ok = v.get("ok", True)
            print(f"[{k}] {'OK ' if ok else 'ERR'} {str(v)[:160]}")
        else:
            print(f"[{k}] {str(v)[:160]}")
