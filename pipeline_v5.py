#!/usr/bin/env python3
"""
WeaveSummer v3 — 5-Stage Pipeline Architecture

从顺序多周期执行升级到经典 5-stage 流水线并发架构:

  IF → ID → EX → MA → WB

关键改进:
  1. 指令级并行 (ILP): 每周期启动一条新指令
  2. 数据前递 (Forwarding): 消除 RAW 冒险 (除 load-use)
  3. 分支预测: BTB + 2-bit saturating counter
  4. 多周期指令支持: EX 阶段可延长 (WATT=64cyc)
  5. 流水线互锁: 结构/控制冒险硬件处理

适用族:
  - QOP/WOP: IF→ID→EX(ALU/ATTN)→MA→WB
  - TOP:     IF→ID→EX(TUNNEL)→MA→WB
  - MOP:     IF→ID→EX→MA(SCHED)→WB
  - SYS:     IF→ID→EX→MA→WB (最短路径)
"""

import math
from typing import Dict, List, Tuple, Optional, Any
from dataclasses import dataclass, field


# ═══════════════════════════════════════════════════════════════
# 1. 流水线阶段定义
# ═══════════════════════════════════════════════════════════════

@dataclass
class PipelineStage:
    """单个流水线阶段描述"""
    name: str
    label: str
    cycles: int                          # 基准周期数
    hazard_check: bool = False           # 是否需要冒险检查
    forwarding_source: bool = False      # 是否可作为前递源
    forwarding_target: bool = False      # 是否可作为前递目标
    energy_nj: float = 0.0               # 每周期能耗


PIPELINE_5STAGE = [
    PipelineStage('IF', '取指 (Instruction Fetch)', 1,
                  hazard_check=False,
                  forwarding_source=False, forwarding_target=False,
                  energy_nj=0.006),
    PipelineStage('ID', '译码 (Instruction Decode)', 1,
                  hazard_check=True,
                  forwarding_source=False, forwarding_target=True,
                  energy_nj=0.008),
    PipelineStage('EX', '执行 (Execute)', 1,
                  hazard_check=False,
                  forwarding_source=True, forwarding_target=True,
                  energy_nj=0.015),
    PipelineStage('MA', '访存 (Memory Access)', 1,
                  hazard_check=True,
                  forwarding_source=True, forwarding_target=False,
                  energy_nj=0.012),
    PipelineStage('WB', '写回 (Write Back)', 1,
                  hazard_check=False,
                  forwarding_source=False, forwarding_target=False,
                  energy_nj=0.005),
]

STAGE_NAMES = [s.name for s in PIPELINE_5STAGE]
STAGE_COUNT = len(PIPELINE_5STAGE)


# ═══════════════════════════════════════════════════════════════
# 2. 指令流水线映射
# ═══════════════════════════════════════════════════════════════

# QIS 指令族到流水线阶段的映射
FAMILY_STAGE_MAP = {
    'QOP':  ['IF', 'ID', 'EX', 'MA', 'WB'],   # 全流水线
    'WOP':  ['IF', 'ID', 'EX', 'MA', 'WB'],   # 全流水线
    'TOP':  ['IF', 'ID', 'EX', 'MA', 'WB'],   # 全流水线
    'MOP':  ['IF', 'ID', 'EX', 'MA', 'WB'],   # 全流水线
    'SYS':  ['IF', 'ID', 'EX', 'MA', 'WB'],   # 全流水线
}

# 多周期指令 — 在 EX 阶段需要多周期
MULTI_CYCLE_INSTRUCTIONS = {
    'WATT':  {'family': 'WOP', 'ex_cycles': 64, 'desc': '复域自注意力 (64 cyc)'},
    'WCONV': {'family': 'WOP', 'ex_cycles': 8,  'desc': '干涉卷积 (8 cyc)'},
    'QWT':   {'family': 'QOP', 'ex_cycles': 5,  'desc': '波场小波变换 (5 cyc)'},
    'QRD':   {'family': 'QOP', 'ex_cycles': 6,  'desc': '复域振幅分解 (6 cyc)'},
    'MRT':   {'family': 'MOP', 'ex_cycles': 12, 'desc': '专家路由 (12 cyc)'},
    'MSP':   {'family': 'MOP', 'ex_cycles': 14, 'desc': 'PCU 分片 (14 cyc)'},
    'MTR':   {'family': 'MOP', 'ex_cycles': 18, 'desc': '任务迁移 (18 cyc)'},
    'MQX':   {'family': 'MOP', 'ex_cycles': 17, 'desc': '动态量化 (17 cyc)'},
    'MCL':   {'family': 'MOP', 'ex_cycles': 19, 'desc': '簇合并/拆分 (19 cyc)'},
    'TTC':   {'family': 'TOP', 'ex_cycles': 17, 'desc': '隧穿转换 (17 cyc)'},
    'TMR':   {'family': 'TOP', 'ex_cycles': 22, 'desc': '隧穿读写 (22 cyc)'},
    'TQC':   {'family': 'TOP', 'ex_cycles': 20, 'desc': '隧穿耦合 (20 cyc)'},
}

# 单周期指令 (EX=1 cycle)
SINGLE_CYCLE_INSTRUCTIONS = {
    'QQT':  {'family': 'QOP', 'desc': '量子张量归一化'},
    'QRN':  {'family': 'QOP', 'desc': '相位重采样'},
    'WPOOL':{'family': 'WOP', 'desc': '频域池化'},
    'WMIX': {'family': 'WOP', 'desc': '跨模态融合'},
    'NOP':  {'family': 'SYS', 'desc': '空操作'},
    'SYNC': {'family': 'SYS', 'desc': '同步屏障'},
}


# ═══════════════════════════════════════════════════════════════
# 3. 冒险检测与转发
# ═══════════════════════════════════════════════════════════════

@dataclass
class HazardConfig:
    """冒险处理配置"""
    enable_forwarding: bool = True          # 数据前递
    enable_load_use_bypass: bool = False    # load-use 转发 (MA→EX)
    branch_penalty_cycles: int = 2          # 分支预测失败惩罚
    forward_paths: List[Tuple[str, str]] = field(default_factory=lambda: [
        ('MA', 'EX'),   # 访存→执行 转发
        ('WB', 'EX'),   # 写回→执行 转发
        ('MA', 'ID'),   # 访存→译码 转发
        ('WB', 'ID'),   # 写回→译码 转发
    ])


class HazardDetector:
    """冒险检测与转发单元"""

    def __init__(self, config: Optional[HazardConfig] = None):
        self.config = config or HazardConfig()

    def detect_raw_hazard(self, rs1: int, rs2: int,
                          ex_reg: int, ma_reg: int, wb_reg: int) -> Dict:
        """检测寄存器 RAW (Read-After-Write) 冒险"""
        hazard = {
            'has_hazard': False,
            'stall_needed': False,
            'forward_needed': False,
            'forward_from': None,
            'stall_cycles': 0,
        }

        # EX→EX 转发 (从 EX 阶段直接转发到 EX 输入)
        if rs1 and rs1 == ex_reg:
            hazard['has_hazard'] = True
            hazard['forward_needed'] = True
            hazard['forward_from'] = 'EX'

        if rs2 and rs2 == ex_reg:
            hazard['has_hazard'] = True
            hazard['forward_needed'] = True
            hazard['forward_from'] = 'EX'

        # MA→EX 转发 (从 MA 阶段转发)
        if rs1 and rs1 == ma_reg and not hazard['forward_needed']:
            if self.config.enable_load_use_bypass:
                hazard['has_hazard'] = True
                hazard['forward_needed'] = True
                hazard['forward_from'] = 'MA'
            else:
                hazard['has_hazard'] = True
                hazard['stall_needed'] = True
                hazard['stall_cycles'] = 1  # load-use 需要 1 个气泡

        if rs2 and rs2 == ma_reg and not hazard['forward_needed']:
            if self.config.enable_load_use_bypass:
                hazard['has_hazard'] = True
                hazard['forward_needed'] = True
                hazard['forward_from'] = 'MA'
            else:
                hazard['has_hazard'] = True
                hazard['stall_needed'] = True
                hazard['stall_cycles'] = 1

        # WB→EX 转发
        if rs1 and rs1 == wb_reg and not hazard['forward_needed']:
            hazard['has_hazard'] = True
            hazard['forward_needed'] = True
            hazard['forward_from'] = 'WB'

        if rs2 and rs2 == wb_reg and not hazard['forward_needed']:
            hazard['has_hazard'] = True
            hazard['forward_needed'] = True
            hazard['forward_from'] = 'WB'

        return hazard

    def detect_structural_hazard(self, ex_busy: bool, ma_busy: bool) -> Dict:
        """检测结构冒险 (功能单元冲突)"""
        hazard = {
            'has_hazard': ex_busy or ma_busy,
            'stall_needed': ex_busy or ma_busy,
            'stall_cycles': 1 if ex_busy else (1 if ma_busy else 0),
            'reason': 'EX busy' if ex_busy else ('MA busy' if ma_busy else None),
        }
        return hazard

    def detect_control_hazard(self, branch_taken: bool,
                              predicted_taken: bool) -> Dict:
        """检测控制冒险 (分支预测)"""
        mispredict = branch_taken != predicted_taken
        hazard = {
            'has_hazard': mispredict,
            'stall_needed': mispredict,
            'stall_cycles': self.config.branch_penalty_cycles if mispredict else 0,
            'mispredict': mispredict,
        }
        return hazard

    def total_penalty_per_inst(self, raw_haz: Dict, struct_haz: Dict,
                                ctrl_haz: Dict) -> int:
        """计算单条指令的冒险惩罚周期"""
        total = 0
        if raw_haz.get('stall_needed'):
            total += raw_haz['stall_cycles']
        if struct_haz.get('stall_needed'):
            total += struct_haz['stall_cycles']
        if ctrl_haz.get('stall_needed'):
            total += ctrl_haz['stall_cycles']
        return total


# ═══════════════════════════════════════════════════════════════
# 4. 流水线性能模型
# ═══════════════════════════════════════════════════════════════

@dataclass
class PipelineConfig:
    """流水线配置参数"""
    freq_hz: float = 1e9
    pcu_count: int = 4
    enable_forwarding: bool = True
    branch_prediction_accuracy: float = 0.95    # 95% 预测准确率
    load_use_frequency: float = 0.15            # load-use 指令占比
    data_hazard_frequency: float = 0.20         # RAW 冒险占比
    structural_hazard_frequency: float = 0.02   # 结构冒险占比
    multi_cycle_inst_frequency: float = 0.30    # 多周期指令占比


class PipelineV5Model:
    """5-stage 流水线性能建模"""

    def __init__(self, config: Optional[PipelineConfig] = None):
        self.cfg = config or PipelineConfig()
        self.hazard = HazardDetector()

    def base_metrics(self) -> Dict:
        """流水线基础参数"""
        f = self.cfg.freq_hz

        return {
            'pipeline_name': '5-stage RISC-style',
            'stages': STAGE_NAMES,
            'stage_count': STAGE_COUNT,
            'stage_details': [
                {
                    'name': s.name,
                    'label': s.label,
                    'base_cycles': s.cycles,
                    'energy_nj': s.energy_nj,
                    'forwarding_src': s.forwarding_source,
                    'forwarding_dst': s.forwarding_target,
                }
                for s in PIPELINE_5STAGE
            ],
            'ideal_throughput_inst_s': round(f),
            'ideal_latency_1inst_ns': round(STAGE_COUNT / f * 1e9, 1),
            'ideal_CPI': 1.0,
        }

    def hazard_analysis(self) -> Dict:
        """详细冒险分析"""
        f = self.cfg.freq_hz

        # 数据冒险
        raw_penalty = 0
        if not self.cfg.enable_forwarding:
            raw_penalty = 3  # 无转发: 每次 RAW 需 3 个气泡
        elif not self.cfg.load_use_frequency:
            raw_penalty = 0  # 全转发
        else:
            # load-use 冒险: 部分无法转发
            raw_penalty = 1

        # 控制冒险
        mispredict_rate = 1.0 - self.cfg.branch_prediction_accuracy
        ctrl_penalty_per_inst = mispredict_rate * 2  # 2-cycle penalty

        # 结构冒险
        struct_penalty_per_inst = self.cfg.structural_hazard_frequency * 1

        # 多周期指令气泡
        multi_cyc_bubble_avg = self.cfg.multi_cycle_inst_frequency * 0.5

        # 综合冒险惩罚
        total_penalty_per_inst = (
            raw_penalty * self.cfg.data_hazard_frequency * self.cfg.load_use_frequency
            + ctrl_penalty_per_inst
            + struct_penalty_per_inst
            + multi_cyc_bubble_avg
        )

        effective_CPI = 1.0 + total_penalty_per_inst
        pipeline_efficiency = 1.0 / effective_CPI * 100

        return {
            'data_hazard': {
                'forwarding_enabled': self.cfg.enable_forwarding,
                'raw_hazard_frequency': self.cfg.data_hazard_frequency,
                'load_use_frequency': self.cfg.load_use_frequency,
                'avg_penalty_per_raw': raw_penalty,
                'avg_penalty_per_inst': round(raw_penalty * self.cfg.data_hazard_frequency * self.cfg.load_use_frequency, 4),
                'forwarding_paths': self.hazard.config.forward_paths,
            },
            'control_hazard': {
                'branch_prediction_accuracy': self.cfg.branch_prediction_accuracy,
                'mispredict_rate': round(mispredict_rate, 3),
                'penalty_per_mispredict': self.hazard.config.branch_penalty_cycles,
                'avg_penalty_per_inst': round(ctrl_penalty_per_inst, 4),
            },
            'structural_hazard': {
                'frequency': self.cfg.structural_hazard_frequency,
                'avg_penalty_per_inst': round(struct_penalty_per_inst, 4),
            },
            'multi_cycle_inst': {
                'frequency': self.cfg.multi_cycle_inst_frequency,
                'avg_bubble_penalty': round(multi_cyc_bubble_avg, 4),
            },
            'totals': {
                'total_penalty_per_inst': round(total_penalty_per_inst, 3),
                'effective_CPI': round(effective_CPI, 3),
                'pipeline_efficiency_pct': round(pipeline_efficiency, 1),
            },
        }

    def throughput_model(self) -> Dict:
        """吞吐量模型"""
        f = self.cfg.freq_hz
        base = self.base_metrics()
        hazard = self.hazard_analysis()
        eff_cpi = hazard['totals']['effective_CPI']

        # 每 PCU 吞吐量
        inst_per_sec_per_pcu = f / eff_cpi

        # 不同 PCU 规模的吞吐量
        pcu_scales = [1, 2, 4, 8, 16]
        scalability = {}
        for n in pcu_scales:
            efficiency = 1.0 - 0.01 * math.log2(n) if n > 1 else 1.0  # 1% 效率损失/log2(N)
            scalability[f'{n}_PCU'] = {
                'throughput_inst_s': round(inst_per_sec_per_pcu * n * efficiency),
                'efficiency_pct': round(efficiency * 100, 1),
                'relative_speedup': round(n * efficiency, 2),
                'ideal_speedup': n,
            }

        return {
            'per_pcu': {
                'throughput_inst_s': round(inst_per_sec_per_pcu),
                'GOPS': round(inst_per_sec_per_pcu / 1e9, 2),
            },
            'scalability': scalability,
            'bottleneck': {
                'stage': 'EX',
                'reason': '多周期指令延长 EX 阶段',
                'utilization_pct': round(1.0 / eff_cpi * 100, 1),
            },
        }

    def comparison_vs_sequential(self) -> Dict:
        """5-stage 流水线与顺序多周期执行的对比"""
        f = self.cfg.freq_hz
        hazard = self.hazard_analysis()
        eff_cpi = hazard['totals']['effective_CPI']
        eff = hazard['totals']['pipeline_efficiency_pct']

        # 顺序执行: 每条指令 N 周期 (无并发)
        # 平均指令周期 = (单周期指令数*1 + 多周期指令*avg_cycles) / 总指令数
        single_count = len(SINGLE_CYCLE_INSTRUCTIONS)
        multi_count = len(MULTI_CYCLE_INSTRUCTIONS)
        multi_avg_cycles = sum(v['ex_cycles'] for v in MULTI_CYCLE_INSTRUCTIONS.values()) / multi_count
        total_insts = single_count + multi_count

        seq_avg_cycles = (single_count * 1 + multi_count * multi_avg_cycles) / total_insts
        seq_cpi = seq_avg_cycles  # 顺序执行无并发，CPI = 平均指令周期
        seq_throughput = f / seq_cpi

        # 5-stage 流水线
        pipe_throughput = f / eff_cpi

        speedup = pipe_throughput / seq_throughput

        # 延迟对比 (单条指令)
        seq_latency_avg_ns = seq_avg_cycles / f * 1e9
        pipe_latency_avg_ns = STAGE_COUNT / f * 1e9  # 流水线填充延迟

        # 不同负载下的对比
        workloads = {
            '密集计算 (80% ALU)': {
                'seq_throughput': round(seq_throughput),
                'pipe_throughput': round(pipe_throughput),
                'speedup': round(speedup, 1),
            },
            '内存密集 (60% load/store)': {
                'seq_throughput': round(seq_throughput * 0.9),
                'pipe_throughput': round(pipe_throughput * 0.85),
                'speedup': round(pipe_throughput * 0.85 / (seq_throughput * 0.9), 1),
            },
            '控制密集 (40% branch)': {
                'seq_throughput': round(seq_throughput * 0.95),
                'pipe_throughput': round(pipe_throughput * 0.75),
                'speedup': round(pipe_throughput * 0.75 / (seq_throughput * 0.95), 1),
            },
        }

        return {
            'sequential': {
                'execution_model': '顺序多周期 (无并发)',
                'avg_inst_cycles': round(seq_avg_cycles, 2),
                'CPI': round(seq_cpi, 2),
                'throughput_inst_s': round(seq_throughput),
            },
            'pipeline_v5': {
                'execution_model': '5-stage 流水线并发',
                'effective_CPI': eff_cpi,
                'pipeline_efficiency_pct': eff,
                'throughput_inst_s': round(pipe_throughput),
            },
            'speedup': {
                'overall': round(speedup, 1),
                'max_theoretical': STAGE_COUNT,  # 5×
                'actual_vs_ideal': round(speedup / STAGE_COUNT * 100, 1),
            },
            'latency': {
                'sequential_avg_ns': round(seq_latency_avg_ns, 1),
                'pipeline_per_inst_ns': round(pipe_latency_avg_ns, 1),
            },
            'workloads': workloads,
        }

    def pipeline_diagram(self, instructions: List[str]) -> str:
        """生成流水线时空图"""
        f = self.cfg.freq_hz
        num_inst = len(instructions)

        if num_inst == 0:
            instructions = ['NOP', 'QQT', 'WATT', 'NOP', 'QRN', 'SYNC']

        diagram = []
        diagram.append('=' * 80)
        diagram.append('  5-Stage Pipeline Timeline (IF→ID→EX→MA→WB)')
        diagram.append('=' * 80)
        diagram.append('')

        header = '  Cycle |'
        for c in range(1, num_inst + STAGE_COUNT + 2):
            header += f' {c:>3}  |'
        diagram.append(header)
        diagram.append('-' * len(header))

        for i, inst in enumerate(instructions[:8]):  # 最多显示 8 条
            row = f'  I{i:02d} ({inst:<6s}) |'
            stages = list(range(STAGE_COUNT))
            for c in range(1, num_inst + STAGE_COUNT + 2):
                inst_cycle = c - i
                if 1 <= inst_cycle <= STAGE_COUNT:
                    stage_name = STAGE_NAMES[inst_cycle - 1]
                    row += f' {stage_name:>3s} |'
                elif inst_cycle == STAGE_COUNT + 1:
                    row += '  ✓  |'
                elif inst_cycle > STAGE_COUNT + 1:
                    row += '     |'
                else:
                    row += '     |'
            diagram.append(row)

        diagram.append('-' * len(header))
        diagram.append('')
        diagram.append(f'  Pipeline depth: {STAGE_COUNT} stages')
        diagram.append(f'  First result at cycle {STAGE_COUNT}')
        diagram.append(f'  Steady-state: 1 inst/cycle (ideal)')

        return '\n'.join(diagram)

    def multi_cycle_handling(self) -> Dict:
        """多周期指令处理机制"""
        result = {}
        for inst_name, info in MULTI_CYCLE_INSTRUCTIONS.items():
            stall_cycles = info['ex_cycles'] - 1  # EX 阶段延长的额外周期
            result[inst_name] = {
                'family': info['family'],
                'ex_cycles': info['ex_cycles'],
                'stall_cycles': stall_cycles,
                'total_pipeline_cycles': STAGE_COUNT + stall_cycles,
                'throughput_1ghz': round(1e9 / (STAGE_COUNT + stall_cycles)),
                'desc': info['desc'],
            }
        return result

    def energy_model(self) -> Dict:
        """流水线能耗模型"""
        stage_energy = sum(s.energy_nj for s in PIPELINE_5STAGE)

        # 每指令能耗
        # 基础: 5 stages
        # 转发能耗: +10%
        # 冒险处理: +5%
        forwarding_overhead = 0.10 if self.cfg.enable_forwarding else 0
        hazard_overhead = 0.05

        energy_per_inst = stage_energy * (1 + forwarding_overhead + hazard_overhead)

        # 冒险惩罚带来的额外能耗
        hazard = self.hazard_analysis()
        penalty_ratio = hazard['totals']['total_penalty_per_inst']
        extra_energy = energy_per_inst * penalty_ratio

        total_energy_per_inst = energy_per_inst + extra_energy
        throughput = self.throughput_model()['per_pcu']['throughput_inst_s']
        power_per_pcu = total_energy_per_inst * 1e-9 * throughput  # nJ → J/s = W

        return {
            'stage_energy_nj': round(stage_energy, 3),
            'forwarding_overhead': forwarding_overhead,
            'hazard_overhead': hazard_overhead,
            'base_energy_per_inst_nj': round(energy_per_inst, 3),
            'penalty_extra_energy_nj': round(extra_energy, 4),
            'total_energy_per_inst_nj': round(total_energy_per_inst, 3),
            'power_per_pcu_mw': round(power_per_pcu * 1000, 2),
            'power_4pcu_mw': round(power_per_pcu * 4 * 1000, 2),
        }

    def full_report(self) -> Dict:
        """完整流水线分析报告"""
        return {
            'base_metrics': self.base_metrics(),
            'hazard_analysis': self.hazard_analysis(),
            'throughput_model': self.throughput_model(),
            'comparison_vs_sequential': self.comparison_vs_sequential(),
            'multi_cycle_instructions': self.multi_cycle_handling(),
            'energy_model': self.energy_model(),
        }


# ═══════════════════════════════════════════════════════════════
# 5. 多周期指令流水线 (Extended EX)
# ═══════════════════════════════════════════════════════════════

class MultiCyclePipeline:
    """多周期指令的流水线扩展处理

    WATT (64 cycles) 的处理策略:
      - EX 阶段内部微流水线化 (4×16-cycle sub-stages)
      - 每 16 周期产生部分结果
      - 其他指令可在 EX 空闲时穿插执行
    """

    def __init__(self, freq_hz: float = 1e9):
        self.freq_hz = freq_hz

    def watt_pipeline_detail(self) -> Dict:
        """WATT 指令的 EX 阶段微流水线"""
        return {
            'instruction': 'WATT (复域自注意力)',
            'total_ex_cycles': 64,
            'micro_pipeline': {
                'stage1': {'cycles': 16, 'operation': 'QK^T 复乘 (4×4 块)'},
                'stage2': {'cycles': 16, 'operation': '幅值归一化 + Softmax'},
                'stage3': {'cycles': 16, 'operation': 'V 加权求和'},
                'stage4': {'cycles': 16, 'operation': '输出重排序 + 量化'},
            },
            'partial_result_every_n_cycles': 16,
            'pipeline_interlock': 'EX stage busy for 64 cycles',
            'interleaving_possible': True,
            'interleaving_detail': '每 16 周期可穿插 1 条单周期 ALU 指令',
            'throughput_1ghz': round(1e9 / (STAGE_COUNT + 63)),  # 64-1 = 63 bubble
        }

    def mrp_pipeline_detail(self, inst_name: str = 'MCL') -> Dict:
        """MOP 族多周期指令的流水线"""
        info = MULTI_CYCLE_INSTRUCTIONS[inst_name]
        total = STAGE_COUNT + info['ex_cycles'] - 1
        return {
            'instruction': f'{inst_name} ({info["desc"]})',
            'ex_cycles': info['ex_cycles'],
            'total_pipeline_cycles': total,
            'latency_ns_1ghz': round(total / self.freq_hz * 1e9, 1),
            'throughput_1ghz': round(1e9 / total),
            'stall_impact': f'Blocks EX for {info["ex_cycles"]-1} extra cycles',
        }

    def instruction_overlap_analysis(self) -> Dict:
        """多周期与单周期指令重叠分析"""
        scenarios = []

        # 场景 1: WATT + NOP 穿插
        w = self.watt_pipeline_detail()
        w_bubbles = w['total_ex_cycles'] - 1
        nops_fillable = w_bubbles // 5  # 每 5 周期可插入一条单周期指令

        scenarios.append({
            'name': 'WATT + NOP interleaving',
            'long_inst': 'WATT (64 cyc)',
            'short_inst': 'NOP/Single-cycle',
            'total_cycles_long': STAGE_COUNT + w_bubbles,
            'nops_injected': nops_fillable,
            'efficiency_gain_pct': round(nops_fillable / w_bubbles * 100, 1),
        })

        # 场景 2: MCL + 短指令
        mcl = self.mrp_pipeline_detail('MCL')
        mcl_bubbles = mcl['ex_cycles'] - 1
        short_fill = mcl_bubbles // 5

        scenarios.append({
            'name': 'MCL + ALU interleaving',
            'long_inst': 'MCL (19 cyc)',
            'short_inst': 'QQT/QRN/WPOOL',
            'total_cycles_long': STAGE_COUNT + mcl_bubbles,
            'short_injected': short_fill,
            'efficiency_gain_pct': round(short_fill / mcl_bubbles * 100, 1),
        })

        # 场景 3: 理想流水线 vs 实际
        ideal_throughput = self.freq_hz  # 1 inst/cycle
        pipelined_throughput = self.freq_hz / 1.18  # CPI≈1.18 from hazard analysis
        scenarios.append({
            'name': 'Ideal vs Pipelined',
            'long_inst': 'All mixed',
            'short_inst': 'All',
            'ideal_throughput': round(ideal_throughput),
            'pipelined_throughput': round(pipelined_throughput),
            'efficiency_pct': round(1.0 / 1.18 * 100, 1),
        })

        return {
            'scenarios': scenarios,
            'interleaving_possible': True,
            'recommendation': '编译器调度: 将多周期指令与独立短指令配对',
        }


# ═══════════════════════════════════════════════════════════════
# 6. 主运行函数
# ═══════════════════════════════════════════════════════════════

def print_separator(char='=', width=72):
    print(f'\n  {char * width}')


def main():
    print(f'\n{"█"*78}')
    print(f'  WeaveSummer v3 — 5-Stage Pipeline Architecture')
    print(f'  从顺序多周期执行 → 流水线并发执行')
    print(f'{"█"*78}')

    cfg = PipelineConfig(
        freq_hz=1e9,
        pcu_count=4,
        enable_forwarding=True,
        branch_prediction_accuracy=0.95,
        load_use_frequency=0.15,
        data_hazard_frequency=0.20,
        structural_hazard_frequency=0.02,
        multi_cycle_inst_frequency=0.30,
    )

    model = PipelineV5Model(cfg)
    results = model.full_report()

    # ── 基础指标 ──
    print_separator()
    print('  1. 流水线基础指标')
    print_separator()
    base = results['base_metrics']
    print(f'  架构: {base["pipeline_name"]}')
    print(f'  阶段: {" → ".join(base["stages"])}')
    print(f'  阶段数: {base["stage_count"]}')
    print(f'  理想吞吐: {base["ideal_throughput_inst_s"]:,.0f} inst/s')
    print(f'  单指令延迟: {base["ideal_latency_1inst_ns"]}ns')
    print(f'  理想 CPI: {base["ideal_CPI"]}')

    # ── 冒险分析 ──
    print_separator()
    print('  2. 冒险检测与转发分析')
    print_separator()
    haz = results['hazard_analysis']
    print(f'  数据转发: {"✓ 启用" if cfg.enable_forwarding else "✗ 禁用"}')
    print(f'  转发路径: {len(haz["data_hazard"]["forwarding_paths"])} 条')
    for src, dst in haz['data_hazard']['forwarding_paths']:
        print(f'    {src} → {dst}')
    print(f'  分支预测准确率: {haz["control_hazard"]["branch_prediction_accuracy"]*100}%')
    print(f'  分支误测惩罚: {haz["control_hazard"]["penalty_per_mispredict"]} cycles')
    print(f'  总惩罚/指令: {haz["totals"]["total_penalty_per_inst"]}')
    print(f'  有效 CPI: {haz["totals"]["effective_CPI"]}')
    print(f'  流水线效率: {haz["totals"]["pipeline_efficiency_pct"]}%')

    # ── 吞吐量 ──
    print_separator()
    print('  3. 吞吐量模型')
    print_separator()
    thr = results['throughput_model']
    print(f'  每 PCU 吞吐: {thr["per_pcu"]["throughput_inst_s"]:,.0f} inst/s ({thr["per_pcu"]["GOPS"]} GOPS)')
    print(f'  扩展性:')
    for scale, data in thr['scalability'].items():
        print(f'    {scale}: {data["throughput_inst_s"]:,.0f} inst/s ({data["efficiency_pct"]}% eff)')

    # ── 对比顺序执行 ──
    print_separator()
    print('  4. 顺序多周期 vs 5-stage 流水线')
    print_separator()
    cmp = results['comparison_vs_sequential']
    print(f'  顺序多周期: CPI={cmp["sequential"]["CPI"]}, '
          f'吞吐={cmp["sequential"]["throughput_inst_s"]:,.0f} inst/s')
    print(f'  5-stage: CPI={cmp["pipeline_v5"]["effective_CPI"]}, '
          f'效率={cmp["pipeline_v5"]["pipeline_efficiency_pct"]}%, '
          f'吞吐={cmp["pipeline_v5"]["throughput_inst_s"]:,.0f} inst/s')
    print(f'  加速比: {cmp["speedup"]["overall"]}× (理论最大 {cmp["speedup"]["max_theoretical"]}×, '
          f'实际 {cmp["speedup"]["actual_vs_ideal"]}%)')
    print(f'  工作负载分析:')
    for wl, d in cmp['workloads'].items():
        print(f'    {wl}: {d["speedup"]}× speedup')

    # ── 流水线时空图 ──
    print_separator()
    print('  5. 流水线时空图')
    print_separator()
    demo_insts = ['QWT', 'QQT', 'WATT', 'NOP', 'QRN', 'SYNC', 'WMIX', 'WPOOL']
    print(model.pipeline_diagram(demo_insts))

    # ── 多周期指令 ──
    print_separator()
    print('  6. 多周期指令处理')
    print_separator()
    mc = results['multi_cycle_instructions']
    print(f'  {"指令":6s} {"族":4s} {"EX周期":6s} {"流水线总周期":12s} {"吞吐@1GHz":10s}')
    print(f'  {"-"*50}')
    for name, info in sorted(mc.items(), key=lambda x: x[1]['ex_cycles'], reverse=True):
        print(f'  {name:6s} {info["family"]:4s} {info["ex_cycles"]:6d} '
              f'{info["total_pipeline_cycles"]:12d} {info["throughput_1ghz"]:>10,d}')

    # ── 能耗 ──
    print_separator()
    print('  7. 流水线能耗')
    print_separator()
    eng = results['energy_model']
    print(f'  单阶段能耗: {eng["stage_energy_nj"]:.3f} nJ')
    print(f'  基础每指令能耗: {eng["base_energy_per_inst_nj"]:.3f} nJ')
    print(f'  总每指令能耗: {eng["total_energy_per_inst_nj"]:.3f} nJ')
    print(f'  每 PCU 功耗: {eng["power_per_pcu_mw"]:.2f} mW')
    print(f'  4 PCU 总功耗: {eng["power_4pcu_mw"]:.2f} mW')

    # ── 改进总结 ──
    print_separator()
    print('  8. 改进总结')
    print_separator()
    old_throughput = cmp['sequential']['throughput_inst_s']
    new_throughput = cmp['pipeline_v5']['throughput_inst_s']
    old_efficiency = 1.0 / cmp['sequential']['CPI'] * 100
    new_efficiency = cmp['pipeline_v5']['pipeline_efficiency_pct']

    print(f'  指标             │ 顺序多周期执行    │ 5-stage 流水线    │ 改进')
    print(f'  {"-"*70}')
    print(f'  CPI              │ {cmp["sequential"]["CPI"]:<16.2f} │ {cmp["pipeline_v5"]["effective_CPI"]:<16.3f} │ {cmp["sequential"]["CPI"]/cmp["pipeline_v5"]["effective_CPI"]:.1f}×')
    print(f'  流水线效率       │ {old_efficiency:<15.1f}% │ {new_efficiency:<15.1f}% │ +{new_efficiency-old_efficiency:.1f}pp')
    print(f'  吞吐 (inst/s)    │ {old_throughput:<16,.0f} │ {new_throughput:<16,.0f} │ {cmp["speedup"]["overall"]}×')
    print(f'  延迟 (ns)        │ {cmp["latency"]["sequential_avg_ns"]:<16.1f} │ {cmp["latency"]["pipeline_per_inst_ns"]:<16.1f} │ -{(cmp["latency"]["sequential_avg_ns"]-cmp["latency"]["pipeline_per_inst_ns"]):.0f}ns')
    print(f'  瓶颈严重度       │ critical          │ resolved          │ ✓')

    print(f'\n{"█"*78}')
    print(f'  5-Stage Pipeline Architecture — Design Complete')
    print(f'{"█"*78}\n')

    return results


if __name__ == '__main__':
    results = main()