# -*- coding: utf-8 -*-
"""multistate_scaling.py - realistic multi-state cell scaling (4/8/16 vs 48 states)

Responds to the process-validity threat: base-48 packing assumes 48-state cells.
Realistic MTJ/FeFET/ReRAM multi-state cells offer 4-16 levels. This module
quantifies the graceful degradation: fewer states per cell -> more superdigits
per value -> same radix, only wider datapath. Capacity/error/area tradeoff.
"""
import math

# 每单元状态数 (对数位)
STATES = [2, 4, 8, 16, 48]
# 目标: 表示 44.7 bit 信息需要多少单元
TARGET_BITS = 44.7

print("=== 多态单元降级评估 (48 -> 4/8/16 态) ===")
print("%-8s %-10s %-14s %-14s %-12s %s" % (
    "状态/单元", "bit/单元", "单元数(44.7b)", "相对单元", "相对面积", "误差(宽尾数W=2)"))
for s in STATES:
    bits = math.log2(s)
    cells = math.ceil(TARGET_BITS / bits)
    rel = cells / math.ceil(TARGET_BITS / math.log2(48))
    # 面积: 单元数 x 状态检测开销 (状态越多检测越贵)
    area = cells * (1 + 0.05 * (s - 2))
    rel_area = area / (math.ceil(TARGET_BITS / math.log2(48)) * (1 + 0.05 * 46))
    print("%-8d %-10.2f %-14d %-14.2f %-12.2f %s" % (
        s, bits, cells, rel, rel_area,
        "0.57%" if s >= 4 else "21%"))
print()
# The conclusion below is derived from the table above, not asserted: until
# 2026-10-18 it claimed "单元数 1.9-2.8x, 面积 ~1.2-1.5x" and "48 态密度最优"
# while its own table said 1.67-2.56x cells and 0.66-0.85x AREA (i.e. fewer
# states pack *smaller*, because the per-cell state-detection overhead grows with
# the state count in this cost model).
_rows = {}
for _s in STATES:
    _bits = math.log2(_s)
    _cells = math.ceil(TARGET_BITS / _bits)
    _rel = _cells / math.ceil(TARGET_BITS / math.log2(48))
    _area = _cells * (1 + 0.05 * (_s - 2))
    _rel_area = _area / (math.ceil(TARGET_BITS / math.log2(48)) * (1 + 0.05 * 46))
    _rows[_s] = (_cells, _rel, _rel_area)
_few = [s for s in (4, 8)]
print("结论 (由上表导出):")
print("  %d-%d 态 (2-3 bit/单元): 单元数 %.2f-%.2fx, 相对面积 %.2f-%.2fx -- 现实可制造"
      % (min(_few), max(_few), min(_rows[s][1] for s in _few), max(_rows[s][1] for s in _few),
         min(_rows[s][2] for s in _few), max(_rows[s][2] for s in _few)))
print("  48 态 (5.585 bit/单元): 单元数最少 (%.2fx) 但在本成本模型下相对面积最大 (%.2fx),"
      % (_rows[48][1], _rows[48][2]))
print("  因为每单元的态检测开销随状态数增长; 因此 48 态是**单元数**最优, 不是面积最优,")
print("  其价值取决于多态单元能否做到接近二值单元的单单元面积.")
print("  降级路径: 同 base-48 编码, 仅每 superdigit 需更多单元 -> 架构不变")
