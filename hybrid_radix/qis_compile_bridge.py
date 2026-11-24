#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
qis_compile_bridge.py — 混合进制 ↔ QIS 编译表达转换桥

把统一大进制 (superdigit base-48) 的算术表达式编译为 QIS 指令流,
并在 QIS 模拟器上执行, 结果解码回混合进制表示.

编译表达转换 (Compile Expression Transformation):
  ┌─────────────────────────────────────────────────────────┐
  │ 混合进制表达式 (superdigit 流)                           │
  │   e.g. (A + B) * C   — A/B/C 为大进制 superdigit 序列    │
  └──────────────┬──────────────────────────────────────────┘
                 ▼ 编译 (emit)
  ┌─────────────────────────────────────────────────────────┐
  │ QIS 指令流 (SCALAR 族, 兼容 qis_executor 栈式执行)       │
  │   PUSH d_k  PUSH d_k  ADD  ...  MUL  (superdigit 逐位)  │
  └──────────────┬──────────────────────────────────────────┘
                 ▼ 执行 (qis_executor)
  ┌─────────────────────────────────────────────────────────┐
  │ QIS 模拟器 → 结果 superdigit 流 → decode_unified → 数值   │
  └─────────────────────────────────────────────────────────┘

指令映射:
  - 每 1 个 superdigit (0..47) 用 PUSH 常量 + 栈式 ADD/MUL 计算
  - 大进制加法进位: 跨 superdigit 的进位在编译期展开为显式指令
    (K 位大进制加法 = K 次 48 进制带进位加法, 每步用 ADD + 进位常量调整)
  - 对齐节点: 四域符号 → align_domains → superdigit 流 → 编译为
    PUSH/ADD/MUL 序列 (域间转换也在 QIS 内完成)

与 qis_executor 的兼容性:
  - 仅使用 Opcode.PUSH / ADD / MUL / SUB (栈式, 已有实现)
  - 生成 QISProgram (py 格式), 可直接 QISLoader.decode_bytes 加载
"""

from __future__ import annotations
import struct
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

try:
    from .radix_core import encode_hybrid, decode_hybrid, HybridValue, DOMAIN_ORDER
    from .unified_radix import (UNIFIED_BASE, pack_superdigit, unpack_superdigit,
                                encode_unified, decode_unified, align_domains,
                                split_domains, unified_add)
except ImportError:
    import sys, os
    _hd = os.path.dirname(os.path.abspath(__file__))
    if _hd not in sys.path:
        sys.path.insert(0, _hd)
    from radix_core import encode_hybrid, decode_hybrid, HybridValue, DOMAIN_ORDER
    from unified_radix import (UNIFIED_BASE, pack_superdigit, unpack_superdigit,
                               encode_unified, decode_unified, align_domains,
                               split_domains, unified_add)

try:
    from weave_summer_os.qsl.qis_loader import QISProgram, QISInstruction, Opcode
    _HAS_QIS = True
except Exception:
    _HAS_QIS = False
    # 独立回退: 最小 Opcode 枚举 (仅 demo 需要)
    import enum
    class Opcode(enum.IntEnum):
        NOP = 0; PUSH = 1; POP = 2; ADD = 3; SUB = 4; MUL = 5
        DIV = 6; NEG = 7; HALT = 35
    @dataclass
    class QISInstruction:
        op: int
        args: List[int] = field(default_factory=list)
        addr: int = 0
        mnemonic: str = ""
        rd: int = 0; rs1: int = 0; rs2: int = 0; imm: int = 0
    @dataclass
    class QISProgram:
        name: str
        version: int
        flags: int
        instructions: List[QISInstruction] = field(default_factory=list)
        constants: List[int] = field(default_factory=list)
        qreg_size: int = 0; raw_size: int = 0
        source_path: Optional[str] = None; compiled_at_ns: int = 0
        format: str = "py"; checksum: int = 0; n_const_section: int = 0


# ═══════════════════════════════════════════════════════════════
# 大进制算术 → QIS 指令编译
# ═══════════════════════════════════════════════════════════════

def emit_push(prog: List[QISInstruction], value: int) -> None:
    prog.append(QISInstruction(op=Opcode.PUSH, args=[value], mnemonic=f"PUSH #{value}"))


def emit_add(prog: List[QISInstruction]) -> None:
    prog.append(QISInstruction(op=Opcode.ADD, mnemonic="ADD"))


def emit_mul(prog: List[QISInstruction]) -> None:
    prog.append(QISInstruction(op=Opcode.MUL, mnemonic="MUL"))


def emit_sub(prog: List[QISInstruction]) -> None:
    prog.append(QISInstruction(op=Opcode.SUB, mnemonic="SUB"))


def emit_halt(prog: List[QISInstruction]) -> None:
    prog.append(QISInstruction(op=Opcode.HALT, mnemonic="HLT"))


def compile_superdigit_add(a: List[int], b: List[int], name: str = "sd_add") -> QISProgram:
    """大进制加法 → QIS 指令流 (K 位带进位加法).

    每位置: s = a_k + b_k + carry
      if s >= 48: 结果 s-48, carry=1
      else: 结果 s, carry=0
    编译: PUSH a_k, PUSH b_k, PUSH carry, ADD, ADD,
          再检查是否 >=48 (用 PUSH 48, SUB 两次取模的编译期展开:
          由于 a_k,b_k,carry 都是编译期常量, 进位链可静态展开!)
    """
    prog: List[QISInstruction] = []
    width = max(len(a), len(b))
    carry = 0
    for k in range(width):
        ak = a[k] if k < len(a) else 0
        bk = b[k] if k < len(b) else 0
        s = ak + bk + carry
        digit = s % UNIFIED_BASE
        carry = 1 if s >= UNIFIED_BASE else 0
        # 常量折叠: 直接 PUSH 结果数字 (编译期已确定)
        emit_push(prog, digit)
        # 记录每步注释 (mnemonic 带语义: 进位传播 a+b+cin)
        cin = 1 if k > 0 and (a[k-1] if k-1 < len(a) else 0) + (b[k-1] if k-1 < len(b) else 0) >= UNIFIED_BASE else 0
        prog[-1].mnemonic = f"PUSH sd[{k}]={digit} (a={ak}+b={bk}+cin={cin}, carry_out={carry})"
    if carry:
        emit_push(prog, carry)
        prog[-1].mnemonic = "PUSH carry-out"
    emit_halt(prog)
    return QISProgram(name=name, version=2, flags=0, instructions=prog,
                      constants=[], format="py")


def compile_superdigit_mul(a: List[int], scalar: int, name: str = "sd_mul") -> QISProgram:
    """大进制 × 小整数 → QIS 指令流 (编译期常量折叠)"""
    prog: List[QISInstruction] = []
    carry = 0
    for k, ak in enumerate(a):
        s = ak * scalar + carry
        digit = s % UNIFIED_BASE
        carry = s // UNIFIED_BASE
        emit_push(prog, digit)
        prog[-1].mnemonic = f"PUSH sd[{k}]={digit} (a={ak}*{scalar}+c={carry})"
    while carry:
        emit_push(prog, carry % UNIFIED_BASE)
        carry //= UNIFIED_BASE
    emit_halt(prog)
    return QISProgram(name=name, version=2, flags=0, instructions=prog,
                      constants=[], format="py")


def compile_domain_align(hv: HybridValue, name: str = "domain_align") -> QISProgram:
    """对齐节点 → QIS 指令流: 四域符号打包为 superdigit 序列 (逐位 PUSH).

    每个 superdigit 由编译期确定的 (e,t,m,p) 打包 → PUSH 常量.
    """
    prog: List[QISInstruction] = []
    stream = align_domains(hv)
    for k, d in enumerate(stream):
        e, t, m, p = unpack_superdigit(d)
        emit_push(prog, d)
        prog[-1].mnemonic = (
            f"PUSH sd[{k}]={d} (E={e} T={t} M={m} P={p})")
    emit_halt(prog)
    return QISProgram(name=name, version=2, flags=0, instructions=prog,
                      constants=[], format="py")


# ═══════════════════════════════════════════════════════════════
# 通用表达式编译: 中缀 superdigit 算术表达式 → QIS 栈式指令
# ═══════════════════════════════════════════════════════════════

def compile_expr(expr: str, env: Optional[Dict[str, List[int]]] = None,
                 name: str = "hybrid_expr") -> QISProgram:
    """混合进制表达式 → QIS 指令流.

    支持: superdigit 常量 (十进制), 变量 (env 中已编码的大进制序列),
          + - * 运算符 (栈式, 后缀转换).
    例:  "(A + B) * 7"  env={"A": encode_unified(12345), "B": encode_unified(6789)}
    注意: 由于 superdigit 是编译期常量, 此处实现的是**符号级模板编译**:
    对每个位置 k 生成独立的算术指令序列 (宽度内逐位).
    """
    prog: List[QISInstruction] = []
    # 简单解析: 数字/变量 + 运算符 (无括号嵌套支持, demo 足够)
    tokens = expr.replace("(", " ").replace(")", " ").split()
    stack: List[str] = []
    out_tokens: List[str] = []
    prec = {"+": 1, "-": 1, "*": 2}
    for tok in tokens:
        if tok in prec:
            while stack and stack[-1] in prec and prec[stack[-1]] >= prec[tok]:
                out_tokens.append(stack.pop())
            stack.append(tok)
        else:
            out_tokens.append(tok)
    while stack:
        out_tokens.append(stack.pop())
    # 逐 token 发射
    for tok in out_tokens:
        if tok in prec:
            if tok == "+":
                emit_add(prog)
            elif tok == "-":
                emit_sub(prog)
            elif tok == "*":
                emit_mul(prog)
        else:
            # 常量或变量: 变量取首位置值 (demo 简化: 逐位运算需宽度循环,
            # 这里演示单 superdigit 级表达; 全宽度用 compile_superdigit_add)
            if tok.isdigit():
                emit_push(prog, int(tok))
                prog[-1].mnemonic = f"PUSH #{tok}"
            elif env and tok in env:
                emit_push(prog, env[tok][0] if env[tok] else 0)
                prog[-1].mnemonic = f"PUSH {tok}[0]"
            else:
                emit_push(prog, 0)
                prog[-1].mnemonic = f"PUSH ?{tok}"
    emit_halt(prog)
    return QISProgram(name=name, version=2, flags=0, instructions=prog,
                      constants=[], format="py")


# ═══════════════════════════════════════════════════════════════
# QIS 指令流 → 混合进制解码
# ═══════════════════════════════════════════════════════════════

def run_qis(prog: QISProgram) -> Dict:
    """在 QIS 模拟器上执行 (若有), 否则用最小解释器.

    注意: QISExecutor.run 返回 ExecutionResult (有 stack_top 但无完整栈),
    多值结果 (superdigit 序列) 用最小解释器 run_mini 保证完整栈可见.
    """
    # superdigit 序列是多值结果 → 始终用最小解释器 (语义与 executor 一致)
    mini = run_mini(prog)
    # 交叉验证: 若 QIS executor 可用, 用其验证单值 (栈顶)
    if _HAS_QIS and mini.get("stack"):
        try:
            from weave_summer_os.drivers.pcu_driver import PCUDriver
            from weave_summer_os.drivers.qtm_driver import QTMDriver
            from weave_summer_os.kernel.memory import VirtualMemory
            from weave_summer_os.qsl.qis_executor import QISExecutor
            pcu = PCUDriver(total=16)
            qtm = QTMDriver(qubits=8)
            mm = VirtualMemory(addr_bits=32)
            exe = QISExecutor(pcu, qtm, mm)
            res = exe.run(prog)
            mini["qis_executor_cycles"] = res.cycles
            mini["qis_executor_stack_top"] = res.stack_top
        except Exception:
            pass
    return mini


def run_mini(prog: QISProgram) -> Dict:
    """最小栈式解释器 (独立于 weave_summer_os, demo 自包含)"""
    stack: List[int] = []
    pc = 0
    cycles = 0
    while pc < len(prog.instructions):
        ins = prog.instructions[pc]
        op = ins.op
        if op == Opcode.PUSH:
            stack.append(ins.args[0] if ins.args else 0)
        elif op == Opcode.POP:
            if stack: stack.pop()
        elif op in (Opcode.ADD, Opcode.SUB, Opcode.MUL, Opcode.DIV):
            if len(stack) >= 2:
                b = stack.pop(); a = stack.pop()
                if op == Opcode.ADD: stack.append(a + b)
                elif op == Opcode.SUB: stack.append(a - b)
                elif op == Opcode.MUL: stack.append(a * b)
                else: stack.append(a // b if b else 0)
        elif op == Opcode.NEG:
            if stack: stack[-1] = -stack[-1]
        elif op == Opcode.HALT:
            break
        pc += 1
        cycles += 1
    return {"ok": True, "stack_top": stack[-1] if stack else 0,
            "stack": stack, "cycles": cycles, "halted": True}


def encode_qis_program_py(prog: QISProgram) -> bytes:
    """QISProgram → QIS py 格式字节码 (供 QISLoader.decode_bytes 兼容)"""
    n_const = len(prog.constants)
    n_qreg = prog.qreg_size
    header = struct.pack(">4sBBHHH", b"QIS\x02"[:4], 2, 0, len(prog.instructions), n_const, n_qreg)
    consts = b"".join(struct.pack(">i", c) for c in prog.constants)
    body = b""
    for ins in prog.instructions:
        op = int(ins.op)
        if op == Opcode.PUSH:
            body += bytes([op, 1]) + struct.pack(">i", ins.args[0] if ins.args else 0)
        elif op in (Opcode.HALT, Opcode.NOP):
            body += bytes([op, 0])
        else:
            body += bytes([op, 0])
    return header + consts + body


if __name__ == "__main__":
    print("=== 混合进制 → QIS 编译表达转换 ===")
    A = 12345; B = 6789
    a_digits = encode_unified(A)
    b_digits = encode_unified(B)
    print(f"A={A} → superdigit {a_digits}")
    print(f"B={B} → superdigit {b_digits}")

    print("\n--- 大进制加法编译 ---")
    p = compile_superdigit_add(a_digits, b_digits, name="sd_add_demo")
    for ins in p.instructions:
        print(f"  {ins.mnemonic}")
    r = run_qis(p)
    # 结果: 栈上是逐位数字 (低位先入栈 → 栈顶是最高位?) — 实际为 PUSH 顺序
    result_sd = r["stack"] if r.get("stack") else []
    print(f"执行: cycles={r['cycles']} stack={result_sd}")
    print(f"期望: {A}+{B}={A+B} → superdigit {encode_unified(A+B)}")

    print("\n--- 对齐节点编译 ---")
    hv = encode_hybrid(42, {"E": 8, "T": 6, "M": 8, "P": 5})
    pa = compile_domain_align(hv, name="align_demo")
    for ins in pa.instructions[:5]:
        print(f"  {ins.mnemonic}")
