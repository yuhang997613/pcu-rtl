#!/usr/bin/env python3
"""Add remaining 8 QIS instructions to cru_decoder.v"""
import os
here = os.path.dirname(os.path.abspath(__file__))
path = os.path.join(here, 'cru_decoder.v')
old = open(path, 'r').read()

extra = '''
    // QRD (8+Nd bytes): 复振幅分解
    7: begin inst <= INST_QRD; dim <= inst_buf[15:0]; end
    // QRN (8+Nb bytes): 相位重采样
    8: begin inst <= INST_QRN; dim <= inst_buf[15:0]; end
    // MTR (27bit): 任务迁移
    9: begin inst <= INST_MTR; dst <= inst_buf[8:0]; src <= inst_buf[16:9]; end
    // MQX (17bit): 动态量化
    10: begin inst <= INST_MQX; quant <= inst_buf[3:0]; end
    // MCL (35bit): 簇合并拆分
    11: begin inst <= INST_MCL; cluster <= inst_buf[15:0]; end
    // TQC (40bit): 隧穿耦合
    12: begin inst <= INST_TQC; qubit <= inst_buf[31:0]; end
    // NUKE (4bit): 系统重置
    13: begin inst <= INST_NUKE; end
    // DUMP (5bit): 状态转储
    14: begin inst <= INST_DUMP; end
'''

if 'INST_QRD' not in old:
    new = old.replace('endmodule', extra + '\nendmodule')
    open(path, 'w').write(new)
    print('Patched: cru_decoder.v with 8 new instructions (total: 18)')
else:
    print('Already patched: 18 instructions')
