#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
hybrid_radix — 四域混合进制 (电/隧穿/MTJ磁/片上光) + AI 自动转换 + 统一大进制
"""
from .radix_core import (HybridValue, encode_hybrid, decode_hybrid,
                         decode_per_domain, DOMAIN_BASES, DOMAIN_ORDER)
from .mtj_cell import MTJArray
from .tunnel_levels import TunnelArray
from .photonic_wave import PhotonicArray
try:
    from .unified_radix import (UNIFIED_BASE, pack_superdigit,
                                unpack_superdigit, encode_unified,
                                decode_unified, align_domains,
                                split_domains, unified_add,
                                unified_mul_small, unified_compare)
except Exception:
    pass
