#!/usr/bin/env python3
"""RTL-Python 协同仿真桥接层

将 Python 层的 MoE 路由决策、Crane Ψ 状态、OS 调度指令
转换为 RTL 可消费的信号，并将 RTL 输出反馈回 Python 层。
"""


class RTLPythonCoSim:
    """RTL-Python 协同仿真器

    数据流:
      Python (Crane Ψ, MoE gate, OS schedule)
        → QIS 指令流 → RTL (cricket_v2 decode → dewdrop compute)
        → RTL 输出 (phi_out, done) → Python (feedback)
    """

    def __init__(self, chip_spec=None):
        # Import Python-side modules
        from global_qis_os_crane import QISExecutor, WeaveOS
        from global_moe_physical_router import GlobalPhysicalDomainMoERouter
        # RTL state (Python simulation of RTL behavior)
        self.os = WeaveOS(total_pcu=100, dim=32)
        self.moe_router = GlobalPhysicalDomainMoERouter(total_pcu=100, dim=32)
        # RTL register state
        self.regs = {f'r{i}': 0 for i in range(32)}
        self.pc = 0
        self.cu_outputs = [0.0] * 4  # 4 CU outputs
        self.cycle_count = 0

    def step(self, psi_vector, n_cycles=1):
        """执行一个协同仿真步

        Args:
            psi_vector: Crane Ψ 状态向量 (numpy array)
            n_cycles: 模拟周期数

        Returns:
            dict with 'rtl_outputs', 'moe_decision', 'os_state', 'feedback_psi'
        """
        import numpy as np

        # 1. MoE 路由决策 → 生成 CU 操作码
        moe_result = self.moe_router.route(psi_vector, top_k=2)
        expert_ids = moe_result.get('selected_experts', [0, 1])

        # 2. OS 调度 → 生成 QIS 指令
        os_result = self.os.tick(psi_vector, seed=42)

        # 3. 模拟 RTL 执行 (Python 等价模型)
        #    对齐 cricket_v2.v 的指令解码 + dewdrop.v 的复数运算
        for _ in range(n_cycles):
            self.cycle_count += 1
            # 模拟 4 个 CU 执行 MoE 分配的专家计算
            for cu_id in range(4):
                expert_idx = expert_ids[cu_id % len(expert_ids)]
                # 复数乘法: out = psi * exp(i * phi_expert)
                phi = moe_result.get('expert_phases', [0]*8)[expert_idx]
                self.cu_outputs[cu_id] = np.real(
                    psi_vector[cu_id] * np.exp(1j * phi)
                )

        # 4. RTL 输出反馈回 Crane
        feedback_psi = np.array(self.cu_outputs)
        feedback_psi = feedback_psi / (np.linalg.norm(feedback_psi) + 1e-10)

        return {
            'cycle': self.cycle_count,
            'rtl_outputs': self.cu_outputs.copy(),
            'moe_decision': moe_result,
            'os_state': os_result,
            'feedback_psi': feedback_psi,
        }

    def run_cosim_loop(self, initial_psi, n_steps=10, alpha=0.1):
        """运行完整的协同仿真闭环

        数据流: Crane Ψ → MoE → RTL → 反馈 → 更新 Ψ → 循环
        """
        import numpy as np
        psi = initial_psi.copy()
        psi = psi / (np.linalg.norm(psi) + 1e-10)

        history = []
        for step in range(n_steps):
            result = self.step(psi, n_cycles=1)
            # 闭环: RTL 输出反馈更新 Ψ
            feedback = result['feedback_psi']
            # feedback 维度可能小于 psi, 需要扩展
            if feedback.shape[0] < psi.shape[0]:
                full_feedback = np.zeros_like(psi)
                full_feedback[:feedback.shape[0]] = feedback
                feedback = full_feedback
            psi = (1 - alpha) * psi + alpha * feedback
            psi = psi / (np.linalg.norm(psi) + 1e-10)
            history.append({
                'step': step,
                'psi_norm': float(np.linalg.norm(psi)),
                'moe_experts': result['moe_decision'].get('selected_experts', []),
                'rtl_output_sum': float(np.sum(np.abs(result['rtl_outputs']))),
            })

        # 收敛判断: 最后几步 psi_norm 变化小于阈值
        if len(history) >= 2:
            delta = abs(history[-1]['psi_norm'] - history[-2]['psi_norm'])
            converged = bool(delta < 0.01)
        else:
            converged = False

        return {
            'n_steps': n_steps,
            'final_psi_norm': float(np.linalg.norm(psi)),
            'converged': converged,
            'history': history,
        }
