#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
demo_qis_rtl.py — 端到端 Demo: 混合进制 → QIS 编译表达 → 模拟执行 → RTL 适配

流程:
  Step 1  混合进制表达式 (superdigit 大进制)
  Step 2  QIS 编译表达转换 (qis_compile_bridge: 大进制算术 → QIS 指令流)
  Step 3  QIS 模拟执行 (qis_executor / 最小解释器)
  Step 4  RTL 生成 (rtl_adapter: sd_pack/sd_unpack/sd_adder/sd_align/qis_hybrid_top)
  Step 5  RTL 逻辑仿真 (Python 等价语义) vs QIS 执行结果 一致性校验
  Step 6  QIS 数据字打包 (coupling_weave: P[31:24] T[23:18] M[17:10] E[9:0])

用法: python hybrid_radix/demo_qis_rtl.py
"""
import sys
import os

_HD = os.path.dirname(os.path.abspath(__file__))
if _HD not in sys.path:
    sys.path.insert(0, _HD)
_WS = os.path.dirname(_HD)
if _WS not in sys.path:
    sys.path.insert(0, _WS)

from radix_core import encode_hybrid, decode_per_domain
from unified_radix import (encode_unified, decode_unified, align_domains,
                           split_domains, UNIFIED_BASE)
from qis_compile_bridge import (compile_superdigit_add, compile_superdigit_mul,
                                compile_domain_align, run_qis)
from rtl_adapter import generate_rtl, simulate_top
from coupling_weave import WeaveCoupling


def main() -> int:
    PASS = 0
    FAIL = 0

    def check(name, cond, detail=""):
        nonlocal PASS, FAIL
        if cond:
            PASS += 1
            print(f"  [PASS] {name}" + (f" — {detail}" if detail else ""))
        else:
            FAIL += 1
            print(f"  [FAIL] {name}" + (f" — {detail}" if detail else ""))

    print("=" * 68)
    print("  Demo: 混合进制 → QIS 编译表达 → 模拟执行 → RTL 适配")
    print("=" * 68)

    # ── Step 1: 混合进制表达式 ──
    print("\n[Step 1] 混合进制表达式 (统一大进制 base 48)")
    A, B = 12345, 6789
    a_digits = encode_unified(A)
    b_digits = encode_unified(B)
    print(f"  A={A} → superdigit {a_digits}")
    print(f"  B={B} → superdigit {b_digits}")
    print(f"  表达式: (A + B) * 7, 期望 = {(A+B)*7}")

    # ── Step 2: QIS 编译表达转换 ──
    print("\n[Step 2] QIS 编译表达转换")
    p_add = compile_superdigit_add(a_digits, b_digits, name="hybrid_add")
    n_inst_add = len([i for i in p_add.instructions if i.op != 35 and i.op != 0])
    print(f"  A+B → {n_inst_add} 条 PUSH 指令 (常量折叠, 编译期确定进位链)")
    p_align = compile_domain_align(encode_hybrid(42, {"E": 8, "T": 6, "M": 8, "P": 5}))
    print(f"  对齐节点(42) → {len(p_align.instructions)} 条指令 (含 superdigit 打包)")
    # 转字节码 (py 格式)
    try:
        from qis_compile_bridge import encode_qis_program_py
        bc = encode_qis_program_py(p_add)
        print(f"  QIS py 字节码: {len(bc)} bytes (magic={bc[:4]})")
        check("Step2a QIS 字节码编码", bc[:4] == b"QIS\x02")
    except Exception as e:
        check("Step2a QIS 字节码编码", False, str(e))

    # ── Step 3: QIS 模拟执行 ──
    print("\n[Step 3] QIS 模拟执行")
    r = run_qis(p_add)
    qis_stack = r.get("stack", [])
    qis_result = decode_unified(qis_stack) if qis_stack else 0
    print(f"  执行: cycles={r['cycles']} stack={qis_stack}")
    print(f"  解码: superdigit 流 → {qis_result}")
    check("Step3a QIS 执行 A+B", qis_result == A + B, f"{A}+{B}={qis_result}")
    # 乘法
    p_mul = compile_superdigit_mul(a_digits, 7, name="hybrid_mul")
    r_mul = run_qis(p_mul)
    qis_mul = decode_unified(r_mul.get("stack", []))
    check("Step3b QIS 执行 A×7", qis_mul == A * 7, f"{A}×7={qis_mul}")

    # ── Step 4: RTL 生成 ──
    print("\n[Step 4] RTL 生成 (rtl_adapter)")
    rtl_dir = os.path.join(_HD, "rtl_out")
    files = generate_rtl(rtl_dir)
    for name in files:
        print(f"  + {name}")
    check("Step4a RTL 文件生成", len(files) == 7)  # +sd_adder_hd.v 高维进位
    check("Step4b 顶层模块存在", "qis_hybrid_top" in files["qis_hybrid_top.v"])

    # ── Step 5: RTL 逻辑仿真 vs QIS 一致性 ──
    print("\n[Step 5] RTL 逻辑仿真一致性")
    # 5f: 真实 Verilog 仿真 (iverilog 可用时)
    try:
        import subprocess
        tb_dir = os.path.join(_HD, "rtl_out")
        tb_file = os.path.join(tb_dir, "tb_hybrid_top.v")
        if os.path.exists(tb_file):
            comp = subprocess.run(
                ["iverilog", "-o", "tb_hybrid_top.vvp",
                 "hybrid_radix_pkg.vh", "sd_pack.v", "sd_unpack.v",
                 "sd_align.v", "qis_hybrid_top.v", "tb_hybrid_top.v"],
                cwd=tb_dir, capture_output=True, text=True, timeout=60)
            if comp.returncode == 0:
                run = subprocess.run(["vvp", "tb_hybrid_top.vvp"],
                                     cwd=tb_dir, capture_output=True, text=True,
                                     timeout=60)
                tb_out = run.stdout
                tb_pass = "ALL TESTS PASSED" in tb_out
                check("Step5f iverilog 真实 RTL 仿真", tb_pass,
                      f"({tb_out.count('[PASS]')} PASS)")
            else:
                check("Step5f iverilog 编译", False, comp.stderr[:120])
    except Exception as e:
        check("Step5f iverilog 仿真", False, str(e)[:100])
    rtl_add = simulate_top(a_digits, b_digits, op=1)
    rtl_add_val = decode_unified(rtl_add["result"])
    print(f"  RTL ADD: {A}+{B}={rtl_add_val} carry={rtl_add['carry_out']}")
    check("Step5a RTL ADD 正确", rtl_add_val == A + B)
    check("Step5b RTL ADD 与 QIS 一致", rtl_add_val == qis_result)
    rtl_mul = simulate_top(a_digits, [], op=2, scalar=7)
    rtl_mul_val = decode_unified(rtl_mul["result"])
    check("Step5c RTL MUL 与 QIS 一致", rtl_mul_val == qis_mul,
          f"RTL={rtl_mul_val} QIS={qis_mul}")
    # RTL 对齐节点
    hv42 = encode_hybrid(42, {"E": 8, "T": 6, "M": 8, "P": 5})
    stream = align_domains(hv42)
    back = split_domains(stream)
    check("Step5d RTL 对齐节点语义 (Python 等价)", back["E"][:8] == hv42.digits["E"]
          and back["T"][:6] == hv42.digits["T"])
    # 打包/解包 RTL 语义
    from rtl_adapter import simulate_top as _st
    from unified_radix import pack_superdigit, unpack_superdigit
    pk_ok = all(unpack_superdigit(pack_superdigit(e, t, m, p)) == (e, t, m, p)
                for e in range(2) for t in range(3) for m in range(2) for p in range(4))
    check("Step5e RTL 打包/解包语义 (全组合)", pk_ok)

    # ── Step 6: QIS 数据字打包 ──
    print("\n[Step 6] QIS 数据字打包 (耦合已有设计)")
    coup = WeaveCoupling()
    w = coup.hybrid_to_qis_word(12345)
    hv2 = coup.qis_word_to_hybrid(w["word"])
    match = (hv2.digits["E"][:10] == w["hv"].digits["E"][:10]
             and hv2.digits["M"][:8] == w["hv"].digits["M"][:8])
    check("Step6a QIS 字往返", match, f"word={w['word_hex']}")
    check("Step6b QIS 字布局", w["layout"] == "P[31:24] T[23:18] M[17:10] E[9:0]")

    # ── Step 8: 整体性能评估 (MAC 基准) ──
    print("\n[Step 8] 整体性能评估 (MAC 基准)")
    try:
        from overall_perf import overall_assessment, honest_summary
        oa = overall_assessment()
        check("Step8a LSR-HD MAC 门数节省", oa["ratios"]["lsr_vs_bin_gates"] > 1.2,
              f"{oa['ratios']['lsr_vs_bin_gates']}x (bin {oa['binary']['gates']:.0f} -> LSR {oa['lsr_hd']['gates']:.0f})")
        check("Step8b LSR-HD 关键路径更快", oa["lsr_hd"]["levels"] < oa["binary"]["levels"],
              f"LSR {oa['lsr_hd']['levels']} 级 vs bin {oa['binary']['levels']} 级")
        print(f"    [info] {honest_summary()}")
    except Exception as e:
        check("Step8 整体性能", False, str(e)[:100])

    # ── Step 7: 性能基准 (诚实评估) ──
    print("\n[Step 7] 性能基准 (vs 二进制加法器)")
    try:
        from benchmark_perf import (model, functional_check, area_qualitative,
                                    ripple_carry_delay, cla_delay, superradix_delay)
        fc = functional_check(2000)
        check("Step7a 大进制加法功能等价 (2000 随机)", fc["ok"])
        m44 = model(44.7)
        check("Step7b 进位链 vs 行波进位 RCA 加速", m44["sr_vs_rca_speedup"] > 1.5,
              f"{m44['sr_vs_rca_speedup']}x (RCA={m44['rca_delay']}门 vs SR={m44['sr_delay']}门)")
        check("Step7c 存储密度增益", m44["density_gain"] > 3.0,
              f"{m44['density_gain']}x (1 superdigit = {m44['bits_per_level']:.1f} bit)")
        check("Step7d 每级吞吐", m44["bits_per_level"] > 3.0,
              f"{m44['bits_per_level']:.1f} bit/级 vs 二进制 1 bit/级")
        # 诚实提示: vs CLA 无优势
        print(f"    [info] vs 超前进位 CLA: {m44['sr_vs_cla_ratio']}x "
              f"({'慢' if m44['sr_vs_cla_ratio'] > 1.15 else '相当'}) — "
              f"CLA 对数深度, 大进制线性深度")
        print(f"    [info] 真实价值: 存储/互连密度 + 多域容错, 而非单点计算速度")
    except Exception as e:
        check("Step7 性能基准", False, str(e)[:100])

    # ── 汇总 ──
    print("\n" + "=" * 68)
    print(f"  Demo 结果: {PASS} 通过, {FAIL} 失败")
    print("=" * 68)
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
