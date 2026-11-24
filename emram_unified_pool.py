#!/usr/bin/env python3
"""
eMRAM统一内存池管理器
基于设计文档第一章1.2.3节 + 第二章2.1.2节

核心功能:
  1. 全域统一地址编址 (48-bit, 无分区, 量子/经典数据统一寻址)
  2. 自旋隧穿读写 (spin-transfer torque + eMRAM磁隧道结)
  3. 零拷贝跨域流转 (量子态↔磁态原生映射, 无格式转换)
  4. 三层存储层次 (私有PCU缓存 / 簇内共享 / 全域池)

架构:
  Level 0: PCU私有64KB eMRAM缓存 (每PCU)
  Level 1: 簇内共享池 (256 PCU共享, 地址空间连续)
  Level 2: 全域统一池 (跨芯片, QIS隧穿寻址)
"""

import math
import numpy as np
from typing import Dict, List, Tuple, Optional, Any
from dataclasses import dataclass, field
from enum import IntEnum


ADDRESS_BITS = 48
MAX_ADDRESS = (1 << ADDRESS_BITS) - 1
PAGE_SIZE = 4096
CACHE_LINE = 64


class MemoryRegion(IntEnum):
    QUANTUM_STATE = 0
    WAVE_FIELD = 1
    CLASSICAL_TENSOR = 2
    SCHEDULE_INSTRUCTION = 3
    SYSTEM_RESERVED = 4
    IO_BUFFER = 5


class StorageClass(IntEnum):
    PCU_PRIVATE = 0
    CLUSTER_SHARED = 1
    GLOBAL_POOL = 2


@dataclass
class MemoryBlock:
    start_addr: int = 0
    size_bytes: int = 0
    region: MemoryRegion = MemoryRegion.WAVE_FIELD
    storage_class: StorageClass = StorageClass.PCU_PRIVATE
    pcu_owner: int = -1
    is_allocated: bool = False
    tag: str = ""
    quantum_spin_state: float = 0.0


@dataclass
class CacheLine:
    addr: int = 0
    data: bytearray = field(default_factory=lambda: bytearray(CACHE_LINE))
    dirty: bool = False
    valid: bool = False
    last_access_cycle: int = 0
    access_count: int = 0


@dataclass
class MRAMTiming:
    read_latency_ns: float = 2.0
    write_latency_ns: float = 3.0
    erase_latency_ns: float = 5.0
    retention_years: float = 10.0
    endurance_cycles: int = 10**12
    read_energy_pj: float = 0.1
    write_energy_pj: float = 0.3


class MRAMCellArray:
    def __init__(self, total_bytes: int):
        self.total_bytes = total_bytes
        self.cells: Dict[int, int] = {}
        self.timing = MRAMTiming()
        self.total_reads = 0
        self.total_writes = 0
        self.total_energy_pj = 0.0

    def read(self, addr: int, size: int = 1) -> Tuple[bytes, float]:
        if addr >= self.total_bytes:
            raise ValueError(f"Address 0x{addr:012x} out of range")

        data = bytearray(size)
        for i in range(size):
            cell_addr = addr + i
            data[i] = self.cells.get(cell_addr, 0) & 0xFF

        latency = self.timing.read_latency_ns
        energy = self.timing.read_energy_pj * size
        self.total_reads += 1
        self.total_energy_pj += energy

        return bytes(data), latency

    def write(self, addr: int, data: bytes) -> float:
        if addr + len(data) > self.total_bytes:
            raise ValueError(f"Write exceeds pool bounds")

        for i, byte_val in enumerate(data):
            self.cells[addr + i] = byte_val

        latency = self.timing.write_latency_ns
        energy = self.timing.write_energy_pj * len(data)
        self.total_writes += 1
        self.total_energy_pj += energy

        return latency

    def spin_write(self, addr: int, spin_state: float, size: int = 1) -> float:
        T = 0.5
        spin_transfer_efficiency = T * 0.8

        for i in range(size):
            old_val = self.cells.get(addr + i, 0)
            target = 0xFF if spin_state > 0 else 0x00
            new_val = int(old_val + spin_transfer_efficiency * (target - old_val))
            self.cells[addr + i] = max(0, min(0xFF, new_val))

        energy = self.timing.write_energy_pj * size * 0.7
        self.total_writes += 1
        self.total_energy_pj += energy

        return spin_transfer_efficiency

    def stats(self) -> Dict:
        return {
            "total_bytes": self.total_bytes,
            "used_bytes": len(self.cells),
            "utilization": len(self.cells) / max(self.total_bytes, 1),
            "reads": self.total_reads,
            "writes": self.total_writes,
            "total_energy_pj": self.total_energy_pj,
        }


class UnifiedMemoryPool:
    def __init__(self, total_bytes: int = 16 * 1024 * 1024):
        self.total_bytes = total_bytes
        self.array = MRAMCellArray(total_bytes)
        self.blocks: Dict[str, MemoryBlock] = {}
        self.free_list: List[MemoryBlock] = [
            MemoryBlock(start_addr=0, size_bytes=total_bytes, storage_class=StorageClass.GLOBAL_POOL)
        ]
        self.region_bases = {
            MemoryRegion.QUANTUM_STATE: 0,
            MemoryRegion.WAVE_FIELD: total_bytes // 6,
            MemoryRegion.CLASSICAL_TENSOR: 2 * total_bytes // 6,
            MemoryRegion.SCHEDULE_INSTRUCTION: 3 * total_bytes // 6,
            MemoryRegion.SYSTEM_RESERVED: 4 * total_bytes // 6,
            MemoryRegion.IO_BUFFER: 5 * total_bytes // 6,
        }
        self.region_sizes = {r: 0 for r in MemoryRegion}

    def _find_free_block(self, size: int, region: MemoryRegion,
                         storage_class: StorageClass) -> Optional[MemoryBlock]:
        region_base = self.region_bases.get(region, 0)
        next_keys = sorted([k for k in self.region_bases.keys() if self.region_bases[k] > region_base])
        region_limit = self.region_bases[next_keys[0]] if next_keys else self.total_bytes

        for i, block in enumerate(self.free_list):
            block_end = block.start_addr + block.size_bytes
            if block_end <= region_base or block.start_addr >= region_limit:
                continue
            alloc_start = max(block.start_addr, region_base)
            alloc_end = min(block_end, region_limit)
            avail = alloc_end - alloc_start
            if avail < size:
                continue

            new_block = MemoryBlock(
                start_addr=alloc_start,
                size_bytes=size,
                region=region,
                storage_class=storage_class,
                is_allocated=True,
            )

            remaining_before = alloc_start - block.start_addr
            remaining_after = block_end - (alloc_start + size)

            self.free_list.pop(i)
            if remaining_before > 0:
                self.free_list.append(MemoryBlock(
                    start_addr=block.start_addr,
                    size_bytes=remaining_before,
                    storage_class=StorageClass.GLOBAL_POOL,
                ))
            if remaining_after > 0:
                self.free_list.append(MemoryBlock(
                    start_addr=alloc_start + size,
                    size_bytes=remaining_after,
                    storage_class=StorageClass.GLOBAL_POOL,
                ))
            return new_block
        return None

    def allocate(self, tag: str, size: int, region: MemoryRegion,
                 storage_class: StorageClass = StorageClass.GLOBAL_POOL,
                 pcu_owner: int = -1) -> Optional[MemoryBlock]:
        if tag in self.blocks:
            return self.blocks[tag]

        block = self._find_free_block(size, region, storage_class)
        if block is None:
            return None

        block.tag = tag
        block.pcu_owner = pcu_owner
        self.blocks[tag] = block
        self.region_sizes[region] = self.region_sizes.get(region, 0) + size
        return block

    def free(self, tag: str) -> bool:
        if tag not in self.blocks:
            return False

        block = self.blocks.pop(tag)
        block.is_allocated = False
        self.region_sizes[block.region] -= block.size_bytes
        self.free_list.append(block)
        self._merge_free_blocks()
        return True

    def _merge_free_blocks(self):
        self.free_list.sort(key=lambda b: b.start_addr)
        merged = []
        for block in self.free_list:
            if merged and merged[-1].start_addr + merged[-1].size_bytes == block.start_addr:
                merged[-1].size_bytes += block.size_bytes
            else:
                merged.append(block)
        self.free_list = merged

    def read_wave_field(self, tag: str, offset: int = 0, size: int = 0) -> Tuple[Optional[np.ndarray], float]:
        if tag not in self.blocks:
            return None, 0.0

        block = self.blocks[tag]
        read_size = size if size > 0 else block.size_bytes
        addr = block.start_addr + offset

        data, latency = self.array.read(addr, read_size)
        complex_count = read_size // 8
        psi = np.zeros(complex_count, dtype=np.complex128)
        for i in range(complex_count):
            base = i * 8
            if base + 8 <= len(data):
                real = int.from_bytes(data[base:base + 4], 'little', signed=True)
                imag = int.from_bytes(data[base + 4:base + 8], 'little', signed=True)
                psi[i] = complex(real / 2 ** 31, imag / 2 ** 31)

        return psi, latency

    def write_wave_field(self, tag: str, psi: np.ndarray, offset: int = 0) -> float:
        if tag not in self.blocks:
            return 0.0

        block = self.blocks[tag]
        addr = block.start_addr + offset

        data = bytearray()
        for val in psi:
            real = int(np.clip(val.real * 2 ** 31, -2 ** 31, 2 ** 31 - 1))
            imag = int(np.clip(val.imag * 2 ** 31, -2 ** 31, 2 ** 31 - 1))
            data.extend(real.to_bytes(4, 'little', signed=True))
            data.extend(imag.to_bytes(4, 'little', signed=True))

        return self.array.write(addr, bytes(data))

    def quantum_spin_map(self, tag: str, quantum_spin: float) -> float:
        if tag not in self.blocks:
            return 0.0

        block = self.blocks[tag]
        block.quantum_spin_state = quantum_spin
        return self.array.spin_write(block.start_addr, quantum_spin, min(block.size_bytes, 256))

    def zero_copy_transfer(self, src_tag: str, dst_tag: str) -> bool:
        if src_tag not in self.blocks or dst_tag not in self.blocks:
            return False

        src_block = self.blocks[src_tag]
        dst_block = self.blocks[dst_tag]

        old_start = dst_block.start_addr
        old_size = dst_block.size_bytes

        dst_block.start_addr = src_block.start_addr
        dst_block.size_bytes = src_block.size_bytes
        dst_block.region = src_block.region

        src_block.start_addr = old_start
        src_block.size_bytes = old_size
        src_block.region = dst_block.region

        return True

    def stats(self) -> str:
        arr_stats = self.array.stats()
        lines = [
            "=" * 60,
            "  eMRAM统一内存池 状态报告",
            "=" * 60,
            f"  总容量: {self.total_bytes / (1024*1024):.1f} MB",
            f"  已分配块: {len(self.blocks)}",
            f"  空闲块: {len(self.free_list)}",
            f"  使用率: {arr_stats['utilization']*100:.1f}%",
        ]
        for region, size in self.region_sizes.items():
            if size > 0:
                lines.append(f"  {region.name}: {size / 1024:.1f} KB")
        lines.append(f"  读写: {arr_stats['reads']}R/{arr_stats['writes']}W, "
                      f"{arr_stats['total_energy_pj']:.1f} pJ")
        lines.append(f"  读延迟: {self.array.timing.read_latency_ns}ns, "
                      f"写延迟: {self.array.timing.write_latency_ns}ns")
        lines.append("=" * 60)
        return "\n".join(lines)


class PCUCacheController:
    def __init__(self, pcu_id: int, cache_size_kb: int = 64):
        self.pcu_id = pcu_id
        self.cache_size_kb = cache_size_kb
        self.num_lines = (cache_size_kb * 1024) // CACHE_LINE
        self.cache: List[Optional[CacheLine]] = [None] * self.num_lines
        self.cycles = 0
        self.hits = 0
        self.misses = 0

    def _hash_addr(self, addr: int) -> int:
        return (addr // CACHE_LINE) % self.num_lines

    def read(self, addr: int, global_pool: UnifiedMemoryPool) -> Tuple[Optional[bytes], bool]:
        self.cycles += 1
        line_idx = self._hash_addr(addr)
        tag = addr // CACHE_LINE

        line = self.cache[line_idx]
        if line is not None and line.valid and line.addr // CACHE_LINE == tag:
            self.hits += 1
            offset = addr % CACHE_LINE
            line.last_access_cycle = self.cycles
            line.access_count += 1
            return bytes(line.data[offset:offset + 1]), True

        self.misses += 1
        data, _ = global_pool.array.read(addr & ~(CACHE_LINE - 1), CACHE_LINE)
        new_line = CacheLine(
            addr=(addr & ~(CACHE_LINE - 1)),
            data=bytearray(data),
            dirty=False,
            valid=True,
            last_access_cycle=self.cycles,
            access_count=1,
        )
        self.cache[line_idx] = new_line

        offset = addr % CACHE_LINE
        return bytes(new_line.data[offset:offset + 1]), False

    def write(self, addr: int, data_byte: int, global_pool: UnifiedMemoryPool) -> bool:
        self.cycles += 1
        line_idx = self._hash_addr(addr)
        tag = addr // CACHE_LINE

        line = self.cache[line_idx]
        if line is not None and line.valid and line.addr // CACHE_LINE == tag:
            offset = addr % CACHE_LINE
            line.data[offset] = data_byte & 0xFF
            line.dirty = True
            line.last_access_cycle = self.cycles
            self.hits += 1
        else:
            self.misses += 1
            data, _ = global_pool.array.read(addr & ~(CACHE_LINE - 1), CACHE_LINE)
            new_line = CacheLine(
                addr=(addr & ~(CACHE_LINE - 1)),
                data=bytearray(data),
                dirty=False,
                valid=True,
                last_access_cycle=self.cycles,
            )
            offset = addr % CACHE_LINE
            new_line.data[offset] = data_byte & 0xFF
            new_line.dirty = True
            self.cache[line_idx] = new_line

        return True

    def flush(self, global_pool: UnifiedMemoryPool):
        for line in self.cache:
            if line is not None and line.dirty and line.valid:
                global_pool.array.write(line.addr, bytes(line.data))
                line.dirty = False

    def stats(self) -> Dict:
        total = self.hits + self.misses
        return {
            "pcu_id": self.pcu_id,
            "cache_size_kb": self.cache_size_kb,
            "hits": self.hits,
            "misses": self.misses,
            "hit_rate": self.hits / max(total, 1),
            "cycles": self.cycles,
        }


class MRAMUnifiedMemorySystem:
    def __init__(self, total_mb: float = 16.0, num_pcu: int = 256):
        total_bytes = int(total_mb * 1024 * 1024)
        self.pool = UnifiedMemoryPool(total_bytes)
        self.caches: Dict[int, PCUCacheController] = {}
        for pcu_id in range(num_pcu):
            self.caches[pcu_id] = PCUCacheController(pcu_id, 64)

    def allocate_quantum_region(self, tag: str, num_qubits: int) -> Optional[MemoryBlock]:
        size = num_qubits * 16
        return self.pool.allocate(tag, size, MemoryRegion.QUANTUM_STATE)

    def allocate_wave_field(self, tag: str, dim: int) -> Optional[MemoryBlock]:
        size = dim * 8
        return self.pool.allocate(tag, size, MemoryRegion.WAVE_FIELD)

    def allocate_tensor(self, tag: str, elements: int, dtype_bytes: int = 4) -> Optional[MemoryBlock]:
        size = elements * dtype_bytes
        return self.pool.allocate(tag, size, MemoryRegion.CLASSICAL_TENSOR)

    def pcu_read(self, pcu_id: int, addr: int) -> Tuple[Optional[bytes], bool]:
        if pcu_id not in self.caches:
            return None, False
        return self.caches[pcu_id].read(addr, self.pool)

    def pcu_write(self, pcu_id: int, addr: int, data: int):
        if pcu_id in self.caches:
            self.caches[pcu_id].write(addr, data, self.pool)

    def flush_all(self):
        for cache in self.caches.values():
            cache.flush(self.pool)

    def global_stats(self) -> str:
        lines = [self.pool.stats()]
        lines.append("\n── PCU缓存统计 ──")
        total_hits = sum(c.hits for c in self.caches.values())
        total_misses = sum(c.misses for c in self.caches.values())
        total = total_hits + total_misses
        hit_rate = total_hits / max(total, 1)
        lines.append(f"  {len(self.caches)} PCU 缓存, 总命中率: {hit_rate*100:.1f}%")
        lines.append(f"  Hits={total_hits}, Misses={total_misses}")
        return "\n".join(lines)


if __name__ == "__main__":
    print("\n" + "=" * 60)
    print("  eMRAM统一内存池测试")
    print("=" * 60)

    mem_sys = MRAMUnifiedMemorySystem(total_mb=16.0, num_pcu=4)

    print("\n── 分配量子区域 ──")
    qb = mem_sys.allocate_quantum_region("qubits_layer0", 64)
    print(f"  量子比特区: 0x{qb.start_addr:012x} - 0x{qb.start_addr + qb.size_bytes:012x}")

    print("\n── 分配波场区域 ──")
    wf = mem_sys.allocate_wave_field("psi_input", 256)
    print(f"  波场区: 0x{wf.start_addr:012x}, {wf.size_bytes} bytes")

    print("\n── 写入/读取波场 ──")
    test_psi = np.exp(1j * np.linspace(0, 2 * np.pi, 256))
    latency = mem_sys.pool.write_wave_field("psi_input", test_psi)
    print(f"  写入256维波场: {latency:.1f}ns")

    psi_read, r_latency = mem_sys.pool.read_wave_field("psi_input")
    if psi_read is not None:
        error = np.mean(np.abs(test_psi[:len(psi_read)] - psi_read))
        print(f"  读取延迟: {r_latency:.1f}ns, 误差: {error:.6f}")

    print("\n── 量子态-磁态映射 ──")
    spin_eff = mem_sys.pool.quantum_spin_map("qubits_layer0", -0.7)
    print(f"  自旋隧穿写入效率: {spin_eff:.4f}")

    print("\n── PCU缓存读写 ──")
    mem_sys.pcu_write(0, 0x1000, 0x42)
    for _ in range(5):
        data, hit = mem_sys.pcu_read(0, 0x1000)
    print(f"  PCU#0 @0x1000: value=0x{data[0] if data else 0:02x}, "

          f"hit_rate={mem_sys.caches[0].stats()['hit_rate']*100:.1f}%")

    print(f"\n{mem_sys.global_stats()}")
    print("[eMRAM统一内存池] 测试完成")