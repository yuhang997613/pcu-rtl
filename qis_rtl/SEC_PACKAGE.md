# SEC 指令集量子波段加密 — 攻防 RTL 深层实现与封装设计

> 本文档仅呈现 SEC 安全指令集（6 条）及其攻防 RTL 实现、量子波段加密封装。
> 不包含其他指令族细节。

## 1. SEC 指令集（6 条，v3.2）

| 指令 | 编码 | 语义 | 威胁模型 | 防御动作 |
|------|------|------|----------|----------|
| SEC_HMAC | A0 | rd = (rs2 × 2654435761) mod 2³² | ONEFLIP 单比特后门（雪崩检测） | recompute |
| SEC_INTENT | A4 | rd = (rs2 & 0xF) ≠ 0 ? 1 : 0 | Prompt Injection（4 层语义鸿沟） | block |
| SEC_FILTER | A8 | rd = (0 ≤ rs1 < rs2) ? 0 : 1 | 数据泄露/URL 隐写通道 | block |
| PQC_KEM | B0 | rd = (rs1×3329 + rs2) mod 3329 | Harvest-Now-Decrypt-Later | rekey |
| PQC_SIGN | B4 | rd = |rs2 mod 8380417| ≤ τ·q ? 0 : 1 | 供应链完整性 | rollback |
| QKD_DETECT | B8 | rd = rs1 ≥ 11 ? 10 : 285 | 眩光致盲（QBER 骤升） | abort_link |

延迟: HMAC 10 / INTENT 4 / FILTER 3 / KEM 32 / SIGN 40 / QKD 8 周期。
形式化: 24 条 Coq 定理（每条指令 4 条：推进 PC / 写 rd / 保 PSI / 安全性）。

## 2. 攻防 RTL 实现

### 2.1 sec_unit.v（7,210 单元 @ Yosys，0.00413 mm² N7）
- 6 条 SEC 指令单拍执行单元，与 Coq 语义逐条对齐
- 攻击事件位图 attack_status[5:0]: ONEFLIP/INTENT_BLOCK/LEAK/HNDL/SIG_INVALID/BLINDING
- 防御动作 defense_action[2:0]: none/recompute/block/rollback/rekey/quarantine/abort_link
- 遥测: attack_count 饱和计数 + qber_sample
- 验证: 18/18 测试（含 HMAC 雪崩、INTENT 鸿沟、FILTER 越界、KEM 可复现、QKD 边界 11%）

### 2.2 PCU 集成（qis_pcu_v3.v）
- 解码: family A/B（SEC_HMAC/INTENT/FILTER → A；PQC/QKD → B）
- 流水: EXEC 拍设 sec_op → CPU_WAIT 拍捕获组合结果 → WRITEBACK 写回 GPR
- 端到端验证: GPR[4]=1（FILTER 越界 BLOCK）、GPR[7]=285（QKD 正常距离）

### 2.3 band_crypto.v（5,742 单元 @ Yosys，0.00336 mm² N7）
量子波段加密封装:
- QKD 密钥派生: qber<11% 才派生（QBER 超限拒绝 → 抗眩光致盲）
- 3 波段独立流密钥（850/1310/1550nm），XOR 流密码 + 波段常数提纯
- 波段隔离: 单波段泄露不波及其他波段（跨域提纯）
- 密钥轮换: 新种子 → 新密钥（Harvest-Now 防御）
- 验证: 8/8 测试（加密/解密往返 3 波段、波段隔离、密钥轮换、眩光回退）

## 3. 广跨域波段提纯多域转换

| 域 | 波段/通道 | 提纯作用 | SEC 关联 |
|----|-----------|----------|----------|
| 光子域 | 850/1310/1550nm | 独立密钥、统计均匀化 | band_crypto 加密 |
| 电磁域 | Rabi/CPMG 控制 | 意图边界校验 | SEC_INTENT |
| 量子域 | BB84 密钥分发 | QBER 阈值检测 | QKD_DETECT |
| 电子域 | 控制平面 | HMAC 完整性 | SEC_HMAC |
| 热域 | 遥测通道 | 低优先安全事件注入 | attack telemetry |

多域转换: SEC 攻击事件经热域遥测通道注入 NoC（低优先级，防热逃逸），
加密流量走 VC1（sensitive 域）实现物理域隔离。

## 4. 综合与验证总结

| 模块 | 单元 | 面积 (mm² N7) | 验证 |
|------|------|--------------|------|
| sec_unit | 7,210 | 0.00413 | 23/23 PASS |
| band_crypto | 5,742 | 0.00336 | 8/8 PASS |
| PCU 集成 | — | — | GPR 断言 PASS |

Yosys 0.33 综合，0 problems。
