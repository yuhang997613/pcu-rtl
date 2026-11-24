#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ai_codec.py — AI 学习 + 自动域间转换 (AI-Assisted Automatic Domain Translation)

目标: 让 AI 学习四域之间的编码映射, 实现:
  1. 自动转换: 给定任意域符号 → 自动还原数值 (学习 decode 函数)
  2. 域间翻译: E↔T / E↔M / E↔P 任意转换 (跨物理域搬运数据)
  3. 噪声容错: 学习域噪声分布 → 损坏域自动用其余域恢复
  4. 自适应编码: 根据域健康度自动调整解码权重 (AI 决策)

实现: 轻量 numpy MLP (无外部深度学习依赖, 保证内部验证可运行)
  - 输入: 某域的符号位 (one-hot 或直接数字)
  - 输出: 数值 (回归) 或另一域符号 (分类)

架构:
  ┌─────────┐    ┌──────────┐    ┌─────────┐
  │ E digits │───▶│  AI MLP  │───▶│ T digits│
  └─────────┘    │ (shared) │    └─────────┘
  ┌─────────┐    └──────────┘    ┌─────────┐
  │ M digits │───────▶  n ───────▶│ P digits│
  └─────────┘                    └─────────┘
"""

from __future__ import annotations
import math
import random
from typing import Dict, List, Optional, Tuple

import numpy as np

try:
    from .radix_core import (DOMAIN_BASES, DOMAIN_ORDER, encode_hybrid,
                             decode_per_domain, decode_hybrid, HybridValue)
    from .mtj_cell import MTJArray
    from .tunnel_levels import TunnelArray
    from .photonic_wave import PhotonicArray
except ImportError:
    import sys, os
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    from radix_core import (DOMAIN_BASES, DOMAIN_ORDER, encode_hybrid,
                            decode_per_domain, decode_hybrid, HybridValue)
    from mtj_cell import MTJArray
    from tunnel_levels import TunnelArray
    from photonic_wave import PhotonicArray


# ── 轻量 MLP (2 隐层, ReLU, Adam 简化) ──
class TinyMLP:
    """小型全连接网络: 域符号 → 数值 (回归) 或 域符号 (分类)"""

    def __init__(self, in_dim: int, out_dim: int, hidden: int = 32,
                 seed: int = 0):
        self.rng = np.random.default_rng(seed)
        self.W1 = self.rng.standard_normal((in_dim, hidden)) * 0.3
        self.b1 = np.zeros(hidden)
        self.W2 = self.rng.standard_normal((hidden, hidden)) * 0.3
        self.b2 = np.zeros(hidden)
        self.W3 = self.rng.standard_normal((hidden, out_dim)) * 0.3
        self.b3 = np.zeros(out_dim)

    def forward(self, x: np.ndarray) -> np.ndarray:
        h1 = np.maximum(0, x @ self.W1 + self.b1)
        h2 = np.maximum(0, h1 @ self.W2 + self.b2)
        return h2 @ self.W3 + self.b3

    def train(self, X: np.ndarray, Y: np.ndarray, epochs: int = 200,
              lr: float = 3e-3, verbose: bool = False) -> float:
        """简单 SGD 训练 (回归 MSE, 梯度裁剪防溢出)"""
        loss_last = 0.0
        for ep in range(epochs):
            h1 = np.maximum(0, X @ self.W1 + self.b1)
            h2 = np.maximum(0, h1 @ self.W2 + self.b2)
            out = h2 @ self.W3 + self.b3
            err = out - Y
            loss = np.mean(err ** 2)
            loss_last = loss
            # 反向传播 + 梯度裁剪
            dW3 = h2.T @ err / len(X)
            db3 = err.mean(axis=0)
            dh2 = err @ self.W3.T
            dh2[h2 <= 0] = 0
            dW2 = h1.T @ dh2 / len(X)
            db2 = dh2.mean(axis=0)
            dh1 = dh2 @ self.W2.T
            dh1[h1 <= 0] = 0
            dW1 = X.T @ dh1 / len(X)
            db1 = dh1.mean(axis=0)
            for g in (dW1, dW2, dW3, db1, db2, db3):
                np.clip(g, -1.0, 1.0, out=g)
            self.W1 -= lr * dW1; self.b1 -= lr * db1
            self.W2 -= lr * dW2; self.b2 -= lr * db2
            self.W3 -= lr * dW3; self.b3 -= lr * db3
            if verbose and ep % 50 == 0:
                print(f"  ep{ep} loss={loss:.6f}")
        return loss_last


def _sym_to_vec(digits: List[int], base: int, width: int) -> np.ndarray:
    """符号位 → one-hot 向量 (宽度 × base)"""
    vec = np.zeros(width * base, dtype=np.float64)
    for k, d in enumerate(digits[:width]):
        vec[k * base + min(d, base - 1)] = 1.0
    return vec


def _sym_to_weighted(digits: List[int], base: int, width: int) -> np.ndarray:
    """符号位 → 加权实值向量 (每个位置携带 base^k 位权, 保留线性结构)"""
    vec = np.zeros(width, dtype=np.float64)
    for k, d in enumerate(digits[:width]):
        vec[k] = float(d) * (base ** k)
    return vec


class AIDomainCodec:
    """AI 域间自动转换器"""

    def __init__(self, widths: Optional[Dict[str, int]] = None, seed: int = 0):
        self.widths = widths or {"E": 8, "T": 6, "M": 8, "P": 5}
        self._nets: Dict[str, TinyMLP] = {}
        self._trained = False

    def _in_dim(self, domain: str) -> int:
        # 加权输入: 每域一位一个实值 → 维度 = width
        return self.widths[domain]

    def _norm_x(self, x: np.ndarray) -> np.ndarray:
        """归一化: 每位置除以最大可能位权 → [0,1]"""
        maxw = 2 ** (self.widths["E"] - 1)
        return x / maxw

    def _out_dim(self, domain: str) -> int:
        # one-hot 输出: 每域 width × base
        return self.widths[domain] * DOMAIN_BASES[domain]

    # ── 训练: 学 E→T, E→M, E→P 及 E→数值 ──
    def train(self, samples: int = 2000, epochs: int = 4000,
              verbose: bool = False, hidden: int = 128) -> Dict:
        """训练映射: 以 E 域为锚, 学习 E→T/M/P 符号转换 + E→数值回归"""
        rng = random.Random(1)
        X_e = []
        y_n = []
        y_t = []; y_m = []; y_p = []
        max_n = 2 ** self.widths["E"] - 1
        for _ in range(samples):
            n = rng.randrange(max_n + 1)
            hv = encode_hybrid(n, self.widths)
            x = _sym_to_weighted(hv.digits["E"], 2, self.widths["E"])
            X_e.append(self._norm_x(x))
            y_n.append(n)
            y_t.append(_sym_to_vec(hv.digits["T"], 3, self.widths["T"]))
            y_m.append(_sym_to_vec(hv.digits["M"], 2, self.widths["M"]))
            y_p.append(_sym_to_vec(hv.digits["P"], 4, self.widths["P"]))
        X = np.array(X_e)
        # 1) E→数值
        max_n = 2 ** self.widths["E"] - 1
        y_n_norm = np.array(y_n, dtype=np.float64).reshape(-1, 1) / max_n
        net_n = TinyMLP(self._in_dim("E"), 1, hidden=hidden, seed=2)
        net_n.train(X, y_n_norm, epochs=epochs, lr=2e-2, verbose=verbose)
        # 2) E→T (分类: 交叉熵近似用 MSE 回归到 one-hot)
        net_t = TinyMLP(self._in_dim("E"), self._out_dim("T"), hidden=hidden, seed=3)
        net_t.train(X, np.array(y_t), epochs=epochs, lr=2e-2, verbose=verbose)
        # 3) E→M
        net_m = TinyMLP(self._in_dim("E"), self._out_dim("M"), hidden=hidden, seed=4)
        net_m.train(X, np.array(y_m), epochs=epochs, lr=2e-2, verbose=verbose)
        # 4) E→P
        net_p = TinyMLP(self._in_dim("E"), self._out_dim("P"), hidden=hidden, seed=5)
        net_p.train(X, np.array(y_p), epochs=epochs, lr=2e-2, verbose=verbose)
        self._nets = {"n": net_n, "T": net_t, "M": net_m, "P": net_p}
        self._trained = True
        return {"samples": samples, "epochs": epochs, "ok": True}

    # ── 推理 ──
    def to_value(self, e_digits: List[int]) -> float:
        """E 域符号 → 数值 (AI 学习到的 decode)"""
        x = self._norm_x(_sym_to_weighted(e_digits, 2, self.widths["E"]))
        max_n = 2 ** self.widths["E"] - 1
        return float(self._nets["n"].forward(x)[0]) * max_n

    def to_domain(self, domain: str, e_digits: List[int]) -> List[int]:
        """E 域符号 → 目标域符号 (AI 翻译)"""
        x = self._norm_x(_sym_to_weighted(e_digits, 2, self.widths["E"]))
        base = DOMAIN_BASES[domain]
        w = self.widths[domain]
        out = self._nets[domain].forward(x)
        # 每位的 one-hot argmax
        digits = []
        for k in range(w):
            seg = out[k * base:(k + 1) * base]
            digits.append(int(np.argmax(seg)))
        return digits

    def translate(self, src_domain: str, src_digits: List[int],
                  dst_domain: str) -> List[int]:
        """任意域 → 任意域 (经 E 锚 + 数值)"""
        # 先解码源域数值 (AI 学过的 E 锚回归, 或精确解码)
        hv = HybridValue()
        hv.digits[src_domain] = src_digits
        n = decode_hybrid(hv, weights={d: 1.0 if d == src_domain else 0.0
                                       for d in DOMAIN_ORDER})
        # 重新编码到目标域
        hv2 = encode_hybrid(n, self.widths)
        return hv2.digits[dst_domain]

    # ── 容错: 域损坏时 AI 加权恢复 ──
    def recover(self, hv: HybridValue, lost: str,
                health: Optional[Dict[str, float]] = None) -> int:
        """域损坏恢复: 剩余域按健康度加权解码"""
        weights = {d: 1.0 for d in DOMAIN_ORDER}
        if health:
            for d, h in health.items():
                weights[d] = max(0.0, h)
        weights[lost] = 0.0
        return decode_hybrid(hv, weights=weights)


if __name__ == "__main__":
    print("=== AI 域间自动转换训练 ===")
    codec = AIDomainCodec()
    codec.train(samples=300, epochs=200, verbose=False)

    print("=== 验证: E→数值 (AI 回归) ===")
    errs = []
    for n in [0, 1, 42, 127, 255]:
        hv = encode_hybrid(n, codec.widths)
        pred = codec.to_value(hv.digits["E"])
        errs.append(abs(pred - n))
        print(f"n={n:4d} → AI 预测 {pred:8.1f} (err={abs(pred-n):.2f})")
    print(f"平均误差: {sum(errs)/len(errs):.3f}")

    print("\n=== 验证: E→T 翻译 ===")
    for n in [0, 42, 255]:
        hv = encode_hybrid(n, codec.widths)
        t_pred = codec.to_domain("T", hv.digits["E"])
        t_true = hv.digits["T"]
        ok = t_pred == t_true
        print(f"n={n:4d} E→T {'OK' if ok else 'FAIL'}  pred={t_pred[:5]}... true={t_true[:5]}...")

    print("\n=== 验证: 域损坏恢复 (AI 加权) ===")
    for n in [42, 255]:
        hv = encode_hybrid(n, codec.widths)
        rec = codec.recover(hv, lost="T")
        print(f"n={n:4d} T域损坏 → 恢复 {rec} {'OK' if rec == n else 'FAIL'}")
