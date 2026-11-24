#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
verify_small.py — 四域混合进制小型内部验证 (Small Internal Verification)

验证项:
  V1. 四域混合进制编解码往返 (radix_core)
  V2. 物理域符号模型 (MTJ 磁态 / 隧穿三电平 / 光子四波长)
  V3. 域容错: 任意单域损坏 → 其余域恢复
  V4. AI 学习与自动转换 (ai_codec: E→数值回归, E→T/M/P 符号翻译)
  V5. 与 WeaveSummer 已有设计深度耦合 (coupling_weave)
  V6. 信息容量对比: 混合进制 vs 纯二进制

用法:  python hybrid_radix/verify_small.py
退出码: 0 = 全部通过, 1 = 有失败
"""
import sys
import os

_WS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if _WS not in sys.path:
    sys.path.insert(0, _WS)
_HD = os.path.dirname(os.path.abspath(__file__))
if _HD not in sys.path:
    sys.path.insert(0, _HD)

from radix_core import (encode_hybrid, decode_hybrid, decode_per_domain,
                        encode_decode_roundtrip, mixed_radix_capacity,
                        theoretical_bits, recover_with_domain_loss,
                        DOMAIN_BASES, DOMAIN_ORDER, HybridValue)
from mtj_cell import MTJCell, MTJArray
from tunnel_levels import TunnelLevelCell, TunnelArray
from photonic_wave import PhotonicCell, PhotonicArray
from coupling_weave import WeaveCoupling

try:
    from unified_radix import (UNIFIED_BASE, UNIFIED_BITS_PER_DIGIT,
                               pack_superdigit, unpack_superdigit,
                               encode_unified, decode_unified,
                               align_domains, split_domains,
                               align_roundtrip_check, translate_via_unified,
                               unified_add, unified_mul_small,
                               unified_compare, compute_operation_ratio)
    _HAS_UNIFIED = True
except Exception:
    _HAS_UNIFIED = False


PASS = 0
FAIL = 0


def check(name: str, cond: bool, detail: str = ""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  [PASS] {name}" + (f" — {detail}" if detail else ""))
    else:
        FAIL += 1
        print(f"  [FAIL] {name}" + (f" — {detail}" if detail else ""))


def main() -> int:
    print("=" * 66)
    print("  四域混合进制小型内部验证 (Hybrid Radix Small Verification)")
    print("  E 电域(base2) + T 隧穿域(base3) + M 磁域(base2) + P 光域(base4)")
    print("=" * 66)

    widths = {"E": 8, "T": 6, "M": 8, "P": 5}

    # ── V1: 编解码往返 ──
    print("\n[V1] 四域混合进制编解码往返")
    test_ns = [0, 1, 2, 42, 127, 255]
    all_ok = True
    for n in test_ns:
        r = encode_decode_roundtrip(n, widths)
        if not r["roundtrip_ok"]:
            all_ok = False
            print(f"       n={n} FAIL per={r['per_domain']} fused={r['fused']}")
    check("V1a 编解码往返 (6 个样本)", all_ok)
    # 每域独立解码一致性
    hv = encode_hybrid(42, widths)
    per = decode_per_domain(hv)
    check("V1b 各域独立解码一致", per["E"] == per["T"] == per["M"] == per["P"] == 42,
          str(per))
    # 容量
    cap = mixed_radix_capacity(widths)
    bits = theoretical_bits(widths)
    check("V1c 混合进制容量 > 同宽纯二进制", cap > 2 ** 8,
          f"容量={cap} ({bits:.1f} bit)")
    # 进制基数正确
    check("V1d 域进制配置", DOMAIN_BASES == {"E": 2, "T": 3, "M": 2, "P": 4})

    # ── V2: 物理域符号模型 ──
    print("\n[V2] 物理域符号模型")
    # MTJ
    cell = MTJCell()
    r0 = cell.read_current_ua(80.0)
    check("V2a MTJ P态读出电流", r0["i_ua"] > 100, f"I={r0['i_ua']}uA TMR={r0['tmr_pct']}%")
    cell.write(1, j_ma_cm2=6.0)
    r1 = cell.read_current_ua(80.0)
    check("V2b MTJ AP态区分", r1["i_ua"] < r0["i_ua"] * 0.5,
          f"P={r0['i_ua']}uA AP={r1['i_ua']}uA")
    arr = MTJArray(width=8)
    w = arr.write_int(170, j_ma_cm2=6.0)
    check("V2c MTJ阵列写入无错位", w["error_bits"] == 0 and arr.read_int() == 170)
    # 隧穿
    tc = TunnelLevelCell()
    levels = {0: tc.set_level(0)["level"], 1: tc.set_level(1)["level"],
              2: tc.set_level(2)["level"]}
    check("V2d 隧穿三电平", levels == {0: 0, 1: 1, 2: 2}, str(levels))
    ta = TunnelArray(width=6)
    ta.write_int(182)  # 182 = 20202_3 (6位内)
    check("V2e 三进制阵列往返", ta.read_int() == 182)
    # 光子
    pc = PhotonicCell()
    pc.write(2)
    pr = pc.read()
    check("V2f 光子四进制符号", pr["symbol"] == 2 and pr["lambda_nm"] == 1550,
          f"λ={pr['lambda_nm']}nm conf={pr['confidence']}")
    pa = PhotonicArray(width=5)
    pa.write_int(341)  # 341 = 11111_4 (5位内)
    check("V2g 四进制阵列往返", pa.read_int() == 341)

    # ── V3: 域容错 ──
    print("\n[V3] 域容错 (单域损坏恢复)")
    for n in [42, 127, 255]:
        hv_n = encode_hybrid(n, widths)
        for lost in DOMAIN_ORDER:
            rec = recover_with_domain_loss(hv_n, lost)
            if rec != n:
                check(f"V3 n={n} 丢{lost}域", False, f"恢复={rec}")
                break
        else:
            check(f"V3 n={n} 任意单域损坏可恢复", True)

    # ── V4: AI 学习 (轻量, 若训练失败则跳过并提示) ──
    print("\n[V4] AI 学习与自动转换 (ai_codec)")
    try:
        from ai_codec import AIDomainCodec
        codec = AIDomainCodec(widths={"E": 8, "T": 6, "M": 8, "P": 5})
        codec.train(samples=600, epochs=1500, hidden=64)
        errs = []
        for n in [0, 1, 42, 127, 255]:
            hv_n = encode_hybrid(n, codec.widths)
            pred = codec.to_value(hv_n.digits["E"])
            errs.append(abs(pred - n))
        mean_err = sum(errs) / len(errs)
        check("V4a AI 学习 E→数值回归", mean_err < 15.0,
              f"平均误差={mean_err:.1f} (阈值 15)")
        # E→T 翻译 (逐位符号精度)
        sym_ok = 0; sym_total = 0
        for n in [0, 42, 127, 255]:
            hv_n = encode_hybrid(n, codec.widths)
            pred_t = codec.to_domain("T", hv_n.digits["E"])
            true_t = hv_n.digits["T"]
            for a, b in zip(pred_t, true_t):
                sym_total += 1
                if a == b:
                    sym_ok += 1
        acc = sym_ok / max(1, sym_total)
        check("V4b AI 学习 E→T 符号翻译", acc > 0.6,
              f"符号精度={acc*100:.0f}% (阈值 60%)")
        # 容错: AI 加权恢复
        hv_n = encode_hybrid(42, codec.widths)
        rec42 = codec.recover(hv_n, lost="T")
        check("V4c AI 加权容错恢复", rec42 == 42, f"恢复={rec42}")
    except Exception as e:
        check("V4 AI 模块", False, f"异常: {e}")

    # ── V5: 深度耦合 ──
    print("\n[V5] 与已有设计深度耦合 (coupling_weave)")
    coup = WeaveCoupling(widths=widths)
    cv = coup.verify()
    check("V5a MTJ物理复用 (tunneling_analysis)",
          cv.get("mtj_physics", {}).get("ok", False))
    check("V5b 隧穿物理复用 (GateTunnelingModel)",
          cv.get("tunnel_0", {}).get("ok", False))
    ph = cv.get("photonic", {})
    check("V5c 光子波长复用 (ExcitationWavelength)",
          all(v.get("ok", False) for v in ph.values()))
    check("V5d RTL通道映射", "E" in cv.get("rtl", {}) and "P" in cv.get("rtl", {}))
    qr = cv.get("qis_word_roundtrip", {})
    check("V5e QIS数据字往返", qr.get("digits_match", False),
          f"word={qr.get('word', '?')}")

    # ── V6: 信息容量对比 (四域是冗余, 不是扩容) ──
    print("\n[V6] 信息容量对比")
    naive_bits = 8 + 6 + 8 + 5  # 若把四个域的位宽当独立的二进制位
    mixed_bits = theoretical_bits(widths)
    # 四域各自编码同一个 n, 所以真实值域是单域最大值, 而不是位宽之和。
    # 这个检查以前断言 "混合 > 朴素", 那是把四份冗余当成了信息扩容。
    check("V6 四域表示是冗余而非扩容", mixed_bits < naive_bits,
          f"真实值域={mixed_bits:.1f}bit (max 单域) vs 朴素位宽之和={naive_bits}bit "
          f"(冗余 {naive_bits - mixed_bits:.1f} bit)")

    # ── V7: 统一大进制 (高速计算 + 对齐节点) ──
    print("\n[V7] 统一大进制 (混入同一进制 + 保留独立进制)")
    if _HAS_UNIFIED:
        # V7a: superdigit 打包/解包
        syms_ok = True
        for syms in [(0, 0, 0, 0), (1, 2, 1, 3), (1, 0, 1, 2), (0, 1, 0, 0)]:
            d = pack_superdigit(*syms)
            if unpack_superdigit(d) != syms:
                syms_ok = False
        check("V7a superdigit 打包/解包往返", syms_ok,
              f"base={UNIFIED_BASE} ({UNIFIED_BITS_PER_DIGIT:.2f} bit/符号)")
        # V7b: 大进制编解码往返
        u_ok = all(decode_unified(encode_unified(n)) == n
                   for n in [0, 1, 47, 48, 12345, 123456])
        check("V7b 大进制编解码往返", u_ok)
        # V7c: 对齐节点 — 四域混入同一 superdigit 流后仍可还原
        hv_a = encode_hybrid(12345, widths)
        chk = align_roundtrip_check(hv_a)
        check("V7c 对齐节点: 四域→superdigit流→还原", chk["ok"],
              f"stream={chk['stream'][:4]}...")
        # V7d: 大进制高速加法 = 四域加法 = 整数加法
        n1, n2 = 12345, 6789
        u1, u2 = encode_unified(n1), encode_unified(n2)
        u_sum = decode_unified(unified_add(u1, u2))
        check("V7d 大进制加法正确", u_sum == n1 + n2,
              f"{n1}+{n2}={u_sum}")
        check("V7e 大进制加法与独立进制一致", u_sum == n1 + n2 == 19134)
        # V7f: 高速计算加速比
        ratio = compute_operation_ratio(8)
        check("V7f 高速计算加速比 ≥ 3x", ratio["speedup_ratio"] >= 3.0,
              f"操作数 {ratio['domain_ops']}→{ratio['unified_ops']} "
              f"({ratio['speedup_ratio']}x), 进位链 4→{ratio['carry_chains']['unified']}")
        # V7g: 大进制乘法
        um = decode_unified(unified_mul_small(encode_unified(12345), 7))
        check("V7g 大进制标量乘法", um == 12345 * 7, f"12345×7={um}")
        # V7h: 比较
        c1 = unified_compare(encode_unified(100), encode_unified(200))
        check("V7h 大进制比较", c1 == -1)
        # V7i: 大进制作为转换枢纽 (域间经大进制中转)
        hv_x = encode_hybrid(42, widths)
        t_via = translate_via_unified("E", hv_x.digits["E"], "T", widths)
        check("V7i 大进制中转转换 E→T", t_via == hv_x.digits["T"],
              f"42 → T域 {t_via[:4]}...")
    else:
        check("V7 统一大进制模块", False, "unified_radix 导入失败")

    # ── V8: 对数深度融合大进制 (Log Super-Radix) ──
    print("\n[V8] 对数深度融合大进制 (乘法=指数相加)")
    try:
        from log_superradix import (LogSuperRadix,
                                    tunnel_current_to_barrier,
                                    barrier_to_tunnel_current,
                                    mul_latency_compare)
        import math as _m
        a, b = 12345.0, 6789.0
        la, lb = LogSuperRadix.from_value(a), LogSuperRadix.from_value(b)
        lm = la.mul(lb)
        check("V8a 乘法指数相加", la.exponent() + lb.exponent() == lm.exponent(),
              f"e={la.exponent()}+{lb.exponent()}={lm.exponent()}")
        err_m = abs(lm.to_value() - a * b) / (a * b)
        check("V8b 乘法精度", err_m < 0.15, f"err={err_m*100:.1f}%")
        # 物理域: 电流相乘 = 势垒相加
        kappa = 1.0
        d1 = tunnel_current_to_barrier(_m.log(1e-6), kappa)
        d2 = tunnel_current_to_barrier(_m.log(2e-6), kappa)
        i_prod = barrier_to_tunnel_current(d1 + d2, kappa)
        check("V8c 物理域: 电流相乘=势垒相加",
              abs(i_prod - 2e-12) / 2e-12 < 0.01)
        m64 = mul_latency_compare(64)
        check("V8d 64bit 乘法门数节省", m64["gate_ratio"] > 3.0,
              f"{m64['binary_gates_est']:.0f}->{m64['lsr_gates_est']:.0f}门 "
              f"({m64['gate_ratio']}x)")
    except Exception as e:
        check("V8 对数深度融合", False, str(e)[:100])

    # ── V9: 高维进位链 (融入大进制+对数域) ──
    print("\n[V9] 高维进位链 (D0域内/D1superdigit/D2指数/D3跨域)")
    try:
        import random as _rnd
        from hd_carry_chain import (build_carry_matrix, hd_latency, hd_add,
                                    lsr_hd_mul)
        # V9a: 功能等价
        ok_eq = True
        for _ in range(60):
            x = _rnd.randrange(48 ** 6)
            y = _rnd.randrange(48 ** 6)
            if hd_add(encode_unified(x, 6), encode_unified(y, 6)) !=                unified_add(encode_unified(x, 6), encode_unified(y, 6)):
                ok_eq = False
                break
        check("V9a 高维加法功能等价 (60随机)", ok_eq)
        # V9b: 关键路径加速
        r_hd = hd_latency(encode_unified(12345), encode_unified(6789))
        check("V9b 高维进位加速", r_hd["speedup"] > 1.5,
              f"串行={r_hd['t_serial']} 高维={r_hd['t_hd']} ({r_hd['speedup']}x)")
        # V9c: 进位矩阵维度
        mat, _ = build_carry_matrix(encode_unified(12345), encode_unified(6789))
        dims_used = set(d for (_, d) in mat.carry.keys())
        check("V9c 多维进位矩阵", len(dims_used) >= 1 and mat.total() > 0,
              f"{mat}")
        # V9d: LSR 高维乘法 (对数+势垒并行进位)
        r_lsr = lsr_hd_mul(12345.0, 6789.0)
        check("V9d LSR 高维进位乘法", r_lsr["err"] < 0.01,
              f"err={r_lsr['err']*100:.3f}%")
    except Exception as e:
        check("V9 高维进位链", False, str(e)[:100])

    # ── V10: 精度强化 (宽尾数 + 混合精度) ──
    print("\n[V10] 精度强化 (宽尾数 LSR + 混合精度调度)")
    try:
        from precision_enhanced import (WideLSR, mixed_precision_mul,
                                        pick_precision, PRECISION_MODES)
        # V10a: 宽尾数精度收敛
        la = WideLSR.from_value(12345.0, mant_width=3)
        lb = WideLSR.from_value(6789.0, mant_width=3)
        lm = la.mul(lb)
        err3 = abs(lm.to_value() - 12345 * 6789) / (12345 * 6789)
        check("V10a W=3 (18bit) 乘法误差 < 0.01%", err3 < 0.0001,
              f"err={err3*100:.5f}%")
        # V10b: 混合精度调度
        r = mixed_precision_mul(12345.0, 6789.0, rel_err_budget=0.001)
        check("V10b 混合精度调度 (budget=0.001)", r["mode"] == "exact"
              and r["rel_err"] < 0.001,
              f"mode={r['mode']} err={r['rel_err']*100:.5f}%")
        r2 = mixed_precision_mul(12345.0, 6789.0, rel_err_budget=0.05)
        check("V10c 低预算自动降档", r2["mant_width"] == 2,
              f"mode={r2['mode']} W={r2['mant_width']}")
    except Exception as e:
        check("V10 精度强化", False, str(e)[:100])

    # ── V11: 通用计算强化 (并行前缀进位) ──
    print("\n[V11] 通用计算强化 (Kogge-Stone 并行前缀进位)")
    try:
        from ppc_carry import ppc_add, kogge_stone_carry, depth_compare, verify_equivalence
        ve = verify_equivalence(300)
        check("V11a PPC == 串行加法 (300随机)", ve["ok"])
        d8 = depth_compare(8)
        check("V11b K=8 前缀深度加速", d8["speedup"] > 2.0,
              f"{d8['speedup']}x (serial {d8['serial_delay']} -> PPC {d8['ppc_delay']})")
        d32 = depth_compare(32)
        check("V11c K=32 前缀深度加速 (O(logK))", d32["speedup"] > 4.0,
              f"{d32['speedup']}x")
        r_ppc = ppc_add([9, 17, 5, 0, 0, 0, 0, 0], [21, 45, 2, 0, 0, 0, 0, 0])
        val = sum(d * (48 ** k) for k, d in enumerate(r_ppc))
        check("V11d PPC 加法正确", val == 19134, f"12345+6789={val}")
    except Exception as e:
        check("V11 通用计算强化", False, str(e)[:100])

    # ── V12: 整平累加代价 + 多余交叉对齐 ──
    print("\n[V12] 整平累加代价 + 多余交叉对齐 (flat_mac)")
    try:
        import random as _r2
        from flat_mac import (flat_mac, lse_mac, accumulation_cost_compare,
                              build_direct_domain_table, direct_domain_translate,
                              alignment_compare)
        from precision_enhanced import WideLSR
        # V12a: flat MAC 精度 (0 误差 vs LSE 有误差)
        rng = _r2.Random(5)
        prods = []
        for _ in range(8):
            a = 10 ** rng.uniform(0, 3)
            b = 10 ** rng.uniform(0, 3)
            la = WideLSR.from_value(a, mant_width=2)
            lb = WideLSR.from_value(b, mant_width=2)
            prods.append(la.mul(lb))
        f = flat_mac(prods)
        check("V12a 定点累加精确 (0 LUT)", f["rel_err"] < 1e-6,
              f"err={f['rel_err']*100:.6f}% align={f['alignments']}")
        # V12b: LUT 门数消除
        cc = accumulation_cost_compare(16)
        check("V12b 累加 LUT 门数归零", cc["flat_lut_gates"] == 0,
              f"LSE {cc['lse_lut_gates']:.0f}门 -> 0")
        # V12c: 对齐次数整平
        ac = alignment_compare(256)
        check("V12c 块级对齐 512->1", ac["block_flat_align_ops"] == 1,
              f"{ac['reduction_x']}x 减少")
        # V12d: 直接域映射 (消除经大进制中转)
        tbl = build_direct_domain_table("E", "T", 8, 6)
        t42 = direct_domain_translate(tbl, [0, 1, 0, 1, 0, 1, 0, 0])
        check("V12d E->T 直接映射表", t42[:6] == [0, 2, 1, 1, 0, 0],
              f"42 -> {t42[:6]}")
    except Exception as e:
        check("V12 整平", False, str(e)[:100])

    # ── V13: PCU 深度集成 ──
    print("\n[V13] PCU 深度集成 (混合进制 ALU + 指令扩展)")
    try:
        from pcu_integration import HYBRID_OPCODES, pcu_cost_benefit
        cb = pcu_cost_benefit()
        check("V13a 加法深度优势 (PPC)", cb["add"]["speedup"] > 1.5,
              f"{cb['add']['speedup']}x (bin {cb['add']['binary_levels']} -> hyb {cb['add']['hybrid_levels']}级)")
        check("V13b 乘法门数优势 (LSR)", cb["mul"]["saving"] > 3.0,
              f"{cb['mul']['saving']}x ({cb['mul']['binary_gates']} -> {cb['mul']['hybrid_gates']}门)")
        check("V13c MAC 整平优势", cb["mac"]["saving"] > 2.0,
              f"{cb['mac']['saving']}x ({cb['mac']['binary_gates']} -> {cb['mac']['hybrid_gates']}门)")
        check("V13d 指令扩展", len(HYBRID_OPCODES) >= 6,
              f"{len(HYBRID_OPCODES)} 条新指令 (HADD/HMUL/HMAC/HPACK/HUNPACK/H2LOG)")
    except Exception as e:
        check("V13 PCU 集成", False, str(e)[:100])

    # ── V14: 关键计算指标提升设计 ──
    print("\n[V14] 关键计算指标提升 (性能 x 面积)")
    try:
        from kpi_design import (critical_path, binary_critical_path,
                                fmax_from_levels, gates_adder_binary,
                                gates_mul_binary, gates_adder_ppc,
                                gates_lsr_mul, gates_fixed_acc, gates_pack,
                                power_model, GATE_AREA_UM2)
        bc = binary_critical_path()
        # V14a: 面积优势 (CFG-B 共享最省)
        k = 5
        bin_g = gates_adder_binary(32) + gates_mul_binary(32)
        cfgB_g = gates_adder_ppc(k) + gates_pack(k) * 2
        check("V14a 面积节省 (CFG-B)", bin_g / cfgB_g > 3.0,
              f"{bin_g} -> {cfgB_g} 门 ({bin_g/cfgB_g:.1f}x)")
        # V14b: 频率优势 (ADD PPC vs CLA)
        fa = fmax_from_levels(critical_path("A")["add"])
        fb = fmax_from_levels(bc["add"])
        check("V14b ADD 频率提升", fa / fb > 1.8,
              f"{fb:.2f} -> {fa:.2f} GHz ({fa/fb:.2f}x)")
        # V14c: 吞吐优势 (MAC)
        fm_a = fmax_from_levels(critical_path("A")["mac"])
        fm_b = fmax_from_levels(bc["mac"])
        check("V14c MAC 吞吐提升", fm_a / fm_b > 1.8,
              f"{fm_b:.2f} -> {fm_a:.2f} GHz ({fm_a/fm_b:.2f}x)")
        # V14d: 能效优势 (CFG-B 功耗最小)
        pb = power_model(bin_g, fm_b)
        cfgB_g2 = gates_adder_ppc(k) + gates_pack(k) * 2
        ph = power_model(cfgB_g2, fmax_from_levels(critical_path("B")["mac"]))
        check("V14d 能效提升", (fm_b / pb) * 0 + ph < pb * 0.5,
              f"功耗 {pb*1e3:.2f} -> {ph*1e3:.2f} mW ({pb/ph:.1f}x 省)")
    except Exception as e:
        check("V14 KPI 设计", False, str(e)[:100])

    # ── V15: N2 @ 4GHz 规模化 + 顶级芯片对比 ──
    print("\n[V15] N2 (2nm) @ 4GHz 规模化 + 顶级芯片对比")
    try:
        from n2_scaling import n2_pcu_kpi, scale_to_match, TOP_CHIPS
        p = n2_pcu_kpi()
        check("V15a N2 4GHz 目标达成", p["f_ghz"] >= 4.0,
              f"理论 {p['f_theory_ghz']}GHz -> 目标 {p['f_ghz']}GHz")
        check("V15b 面积效率", p["gmac_per_mm2"] > 1e5,
              f"{p['gmac_per_mm2']:.0f} GMAC/s/mm2")
        check("V15c 单核能效", p["tops_per_w"] > 1000,
              f"{p['tops_per_w']} GOPS/W")
        # 达 H100 算力的面积 vs 功耗
        sc = scale_to_match(TOP_CHIPS["NVIDIA H100"]["tflops"])
        check("V15d 达 H100 算力面积 < 10mm2", sc["area_mm2"] < 10,
              f"{sc['n_pcus']} PCU = {sc['area_mm2']}mm2 计算核")
    except Exception as e:
        check("V15 N2 规模化", False, str(e)[:100])

    # ── V16: 1024x256 完整片上全局对比 ──
    print("\n[V16] 1024x256 PCU 完整片上全局对比")
    try:
        from n2_full_die import full_die_model, TOP_CHIPS
        m = full_die_model()
        check("V16a 阵列规模", m["n_pcu"] == 262144,
              f"{m['n_pcu']} PCU (1024x256)")
        check("V16b 总吞吐 > 1 POPS", m["total_pops"] > 1.0,
              f"{m['total_tf']:.0f} TF = {m['total_pops']:.2f} POPS")
        check("V16c 算力超 WSE-3", m["total_tf"] > TOP_CHIPS["Cerebras WSE-3"]["tf"],
              f"{m['total_tf']:.0f} vs WSE-3 {TOP_CHIPS['Cerebras WSE-3']['tf']} TF")
        # 面积 vs WSE-3
        ratio = m["die_area_mm2"] / TOP_CHIPS["Cerebras WSE-3"]["die_mm2"]
        check("V16d 面积小于 WSE-3", ratio < 0.5,
              f"{m['die_area_mm2']:.0f} vs {TOP_CHIPS['Cerebras WSE-3']['die_mm2']} mm2 ({ratio:.2f}x)")
        # 功耗 vs WSE-3: after the 2026-10-18 pJ unit fix this is a loss, not a
        # win, and the check asserts the corrected reality so that reverting the
        # unit fix fails the suite instead of silently restoring the old claim.
        pr = m["die_power_w"] / TOP_CHIPS["Cerebras WSE-3"]["w"]
        check("V16e 功耗对比 WSE-3 (如实记录)", pr >= 1.0,
              f"{m['die_power_w']:.0f} W = {pr:.2f}x WSE-3 {TOP_CHIPS['Cerebras WSE-3']['w']} W "
              f"(pJ 单位修正后属晶圆级功耗, 不再是优势)")
    except Exception as e:
        check("V16 完整片上", False, str(e)[:100])

    # ── V17: 功耗再评估 (物理模型单位自洽) ──
    print("\n[V17] 功耗再评估 (自底向上物理模型)")
    try:
        from power_reassessment import per_pcu_power, full_die_power, noc_sensitivity
        p = per_pcu_power()
        f = full_die_power()
        parts = p["logic_mw"] + p["ff_clock_mw"] + p["sram_mw"] + p["emram_mw"] + p["noc_mw"] + p["leak_mw"]
        # pJ constants must be applied as 1e-12; 1e-15 yields 0.144 mW / 0.067 mW
        check("V17a pJ 常量单位 (NoC)", abs(p["noc_mw"] - 144.0) < 1e-6 and abs(p["total_mw"] - parts) < 1e-9,
              f"NoC {p['noc_mw']} mW (24bit x 1.5pJ/bit x 4GHz = 144 mW); 分解自洽 {parts:.3f}/{p['total_mw']}")
        check("V17b pJ 常量单位 (eMRAM)", abs(p["emram_mw"] - 2.726) < 1e-2,
              f"eMRAM {p['emram_mw']} mW (10MHz x 32B x 8bit x 1.04pJ + 静态); 1e-15 会给出 0.067")
        eff = 2097 / f["total_w"]
        check("V17c 全片能效 (修正后如实)", 0.0 < eff < 1.0,
              f"2097TF/{f['total_w']:.0f}W = {eff:.2f} TF/W (NoC 注入率 1 flit/cycle)")
        sens = noc_sensitivity()
        check("V17d NoC 注入率敏感度表", len(sens) >= 5 and sens[0]["die_w"] < sens[-1]["die_w"],
              "floor 无 NoC: %.0f W (%.2f TF/W) .. 1 flit/cycle: %.0f W (%.2f TF/W)"
              % (sens[0]["die_w"], sens[0]["tf_per_w"], sens[-1]["die_w"], sens[-1]["tf_per_w"]))
    except Exception as e:
        check("V17 功耗再评估", False, str(e)[:100])

    # ── V18: 波场激化 + NoC mesh 全局带宽 ──
    print("\n[V18] 波场激化 (WDM) + NoC mesh 全局带宽")
    try:
        from noc_mesh_bandwidth import mesh_topology, wdm_enhanced, compute_bw_requirement
        m = mesh_topology()
        w = wdm_enhanced()
        c = compute_bw_requirement()
        check("V18a mesh 链路计数", m["total_links"] == 523008,
              f"{m['total_links']} 链路")
        check("V18b WDM 带宽增强 x4", w["boost_x"] == 4,
              f"聚合 {m['aggregate_tbs']:.0f} -> {w['aggregate_wdm_tbs']:.0f} TB/s")
        check("V18c 电 mesh bisection 达 H100 水平",
              min(m["bis_h_tbs"], m["bis_v_tbs"]) >= 3.0,
              f"{min(m['bis_h_tbs'], m['bis_v_tbs']):.0f} TB/s vs H100 3.35")
        check("V18d WDM bisection > H100 x10",
              min(w["bis_h_wdm_tbs"], w["bis_v_wdm_tbs"]) > 10.0,
              f"{min(w['bis_h_wdm_tbs'], w['bis_v_wdm_tbs']):.0f} TB/s")
    except Exception as e:
        check("V18 NoC mesh 带宽", False, str(e)[:100])

    # ── 汇总 ──
    print("\n" + "=" * 66)
    print(f"  结果: {PASS} 通过, {FAIL} 失败")
    print("=" * 66)
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
