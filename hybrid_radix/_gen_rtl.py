# -*- coding: utf-8 -*-
"""一次性生成 RTL 文件 (由 rtl_adapter 调用)"""
import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from rtl_adapter import generate_rtl
out_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "rtl_out")
files = generate_rtl(out_dir)
for name, content in files.items():
    print(f"{name} ({len(content)} bytes, {content.count(chr(10))} lines)")
