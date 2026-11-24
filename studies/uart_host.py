
import sys as _sys
from pathlib import Path as _Path
_sys.path.insert(0, str(_Path(__file__).resolve().parents[1]))
"""
uart_host.py — P2-C2: UART 主机端 QIS 指令发送/接收工具
========================================================
通过 UART (115200 8N1) 与 FPGA 上的 cru_fpga_top 通信

协议:
  主机→FPGA: [SYNC 0xAA] [LEN N] [N bytes QIS data] [CHKSUM]
  FPGA→主机: [SYNC 0xBB] [STATUS] [RESULT[63:56]] ... [RESULT[7:0]]

QIS 字节到 nibble 映射:
  每个字节 = 4×2-bit nibble (MSB first)
  byte[7:6] → nibble 0, byte[5:4] → nibble 1, ...

用法:
  python uart_host.py --port COM3                     # 交互模式
  python uart_host.py --port COM3 --send "00010203"   # 发送指令
  python uart_host.py --port COM3 --file test.qis     # 发送 QIS 文件
  python uart_host.py --port COM3 --test              # 回环测试
  python uart_host.py --simulate                     # 模拟模式 (无硬件)
"""

import sys
import time
import argparse
import struct
import binascii
from pathlib import Path

# ── UART 配置 ──
BAUD_RATE = 115200
DATA_BITS = 8
PARITY = 'N'
STOP_BITS = 1
TIMEOUT = 2.0

# ── 帧协议常量 ──
SYNC_HOST2FPGA = 0xAA  # 主机→FPGA 同步字
SYNC_FPGA2HOST = 0xBB  # FPGA→主机 同步字

# QIS 指令族编码
FAM_QOP = 0  # 量子操作 (00)
FAM_WOP = 1  # 波场操作 (01)
FAM_MOP = 2  # 矩阵操作 (10)
FAM_TOP = 3  # 隧穿操作 (11)

FAMILY_NAMES = {0: "QOP", 1: "WOP", 2: "MOP", 3: "TOP"}


def make_qis_frame(qis_bytes: bytes) -> bytes:
    """构造主机→FPGA 帧"""
    length = len(qis_bytes)
    checksum = (length + sum(qis_bytes)) & 0xFF
    frame = bytes([SYNC_HOST2FPGA, length]) + qis_bytes + bytes([checksum])
    return frame


def parse_fpga_response(data: bytes) -> dict:
    """解析 FPGA→主机 响应帧"""
    result = {
        "valid": False,
        "status": 0,
        "result_64": 0,
        "raw": data.hex(),
    }

    if len(data) < 10:
        result["error"] = f"Frame too short: {len(data)} bytes"
        return result

    if data[0] != SYNC_FPGA2HOST:
        result["error"] = f"Invalid sync: 0x{data[0]:02X} (expected 0x{SYNC_FPGA2HOST:02X})"
        return result

    result["valid"] = True
    result["status"] = data[1]
    result["result_64"] = int.from_bytes(data[2:10], 'big')
    result["result_hex"] = f"0x{result['result_64']:016X}"

    return result


def encode_qis_instruction(family: int, subclass: int, opA: int = 0, opB: int = 0, opC: int = 0) -> bytes:
    """编码一条 QIS 指令为字节序列

    QIS 指令字节格式:
      Byte 0: [1:0]=family, [4:2]=subclass, [7:5]=reserved
      Byte 1-N: operands (variable length)
    """
    if family == FAM_QOP:  # 4 bytes: family/subclass + opA + opB + opC
        byte0 = (family & 0x3) | ((subclass & 0x7) << 2)
        return bytes([byte0, opA & 0xFF, opB & 0xFF, opC & 0xFF])
    elif family == FAM_WOP:  # 2 bytes: family/subclass + opA
        byte0 = (family & 0x3) | ((subclass & 0x7) << 2)
        return bytes([byte0, opA & 0xFF])
    elif family == FAM_MOP:  # 4 bytes: family/subclass + opA + opB + opC
        byte0 = (family & 0x3) | ((subclass & 0x7) << 2)
        return bytes([byte0, opA & 0xFF, opB & 0xFF, opC & 0xFF])
    elif family == FAM_TOP:  # 1 byte: family/subclass
        byte0 = (family & 0x3) | ((subclass & 0x3) << 2) | (1 << 4)
        return bytes([byte0])
    else:
        raise ValueError(f"Unknown family: {family}")


def encode_qis_file(filepath: str) -> bytes:
    """从 QIS 文本文件编码指令"""
    qis_bytes = bytearray()
    with open(filepath, 'r') as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('#'):
                continue
            # 支持 hex 格式: "00 10 20 00" 或 "00102000"
            if ' ' in line:
                parts = line.split()
            else:
                parts = [line[i:i+2] for i in range(0, len(line), 2)]

            for p in parts:
                qis_bytes.append(int(p, 16))
    return bytes(qis_bytes)


def create_serial(port: str):
    """创建串口连接"""
    try:
        import serial
        return serial.Serial(
            port=port,
            baudrate=BAUD_RATE,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=TIMEOUT,
        )
    except ImportError:
        print("[ERROR] pyserial not installed. Run: pip install pyserial")
        return None
    except Exception as e:
        print(f"[ERROR] Cannot open {port}: {e}")
        return None


def send_qis_serial(ser, qis_bytes: bytes, verbose: bool = False) -> dict:
    """通过串口发送 QIS 指令并接收响应"""
    frame = make_qis_frame(qis_bytes)

    if verbose:
        print(f"  TX ({len(frame)} bytes): {frame.hex(' ')}")
        print(f"    SYNC=0x{frame[0]:02X} LEN={frame[1]} DATA={frame[2:-1].hex(' ')} CHKSUM=0x{frame[-1]:02X}")

    ser.write(frame)
    ser.flush()

    # 等待响应
    time.sleep(0.1)
    response = bytearray()
    start = time.time()

    while time.time() - start < TIMEOUT:
        if ser.in_waiting:
            b = ser.read(1)
            response.append(b[0])
            # 检测到 SYNC 0xBB 后读取 10 字节
            if b[0] == SYNC_FPGA2HOST:
                remaining = ser.read(9)
                response.extend(remaining)
                break
        else:
            time.sleep(0.001)

    if verbose:
        print(f"  RX ({len(response)} bytes): {response.hex(' ')}")

    return parse_fpga_response(bytes(response))


def simulate_uart_loopback(qis_bytes: bytes) -> dict:
    """模拟 UART 回环 (无硬件调试)"""
    print(f"  [SIMULATE] QIS frame: {qis_bytes.hex(' ')}")

    # 解析指令
    if len(qis_bytes) >= 1:
        byte0 = qis_bytes[0]
        family = byte0 & 0x3
        subclass = (byte0 >> 2) & 0x7
        print(f"  [SIMULATE] Decoded: {FAMILY_NAMES.get(family, '?')} subclass={subclass}")

    # 模拟结果
    result = {
        "valid": True,
        "status": 0x00,
        "result_64": 0xDEAD_BEEF_CAFE_BABE,
        "result_hex": "0xDEADBEEFCAFEBABE",
        "simulated": True,
    }
    return result


def interactive_mode(ser):
    """交互式 QIS 指令终端"""
    print("\n  Weave Summer UART QIS Terminal")
    print("  Commands: qop <sub>, wop <sub>, mop <sub>, top <sub>")
    print("            send <hex>, file <path>, help, quit\n")

    while True:
        try:
            cmd = input("  QIS> ").strip()
            if not cmd:
                continue

            parts = cmd.split()
            op = parts[0].lower()

            if op == "quit" or op == "exit":
                break
            elif op == "help":
                print("  qop <subclass> [opA] [opB] [opC]  — Send QOP instruction")
                print("  wop <subclass> [opA]               — Send WOP instruction")
                print("  mop <subclass> [opA] [opB] [opC]   — Send MOP instruction")
                print("  top <subclass>                      — Send TOP instruction")
                print("  send <hex_bytes>                    — Send raw hex bytes")
                print("  file <path>                         — Send QIS file")
                print("  status                              — Show port status")
                print("  quit                                — Exit")
            elif op == "status":
                if ser:
                    print(f"  Port: {ser.port}  Baud: {ser.baudrate}  Open: {ser.is_open}")
                else:
                    print("  [SIMULATE] No hardware connected")
            elif op == "qop":
                sub = int(parts[1]) if len(parts) > 1 else 0
                a = int(parts[2]) if len(parts) > 2 else 16
                b = int(parts[3]) if len(parts) > 3 else 32
                c = int(parts[4]) if len(parts) > 4 else 0
                qis = encode_qis_instruction(FAM_QOP, sub, a, b, c)
                if ser:
                    result = send_qis_serial(ser, qis, verbose=True)
                else:
                    result = simulate_uart_loopback(qis)
                print(f"  Result: {result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
            elif op == "wop":
                sub = int(parts[1]) if len(parts) > 1 else 0
                a = int(parts[2]) if len(parts) > 2 else 0
                qis = encode_qis_instruction(FAM_WOP, sub, a)
                if ser:
                    result = send_qis_serial(ser, qis, verbose=True)
                else:
                    result = simulate_uart_loopback(qis)
                print(f"  Result: {result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
            elif op == "mop":
                sub = int(parts[1]) if len(parts) > 1 else 0
                a = int(parts[2]) if len(parts) > 2 else 0
                b = int(parts[3]) if len(parts) > 3 else 0
                c = int(parts[4]) if len(parts) > 4 else 0
                qis = encode_qis_instruction(FAM_MOP, sub, a, b, c)
                if ser:
                    result = send_qis_serial(ser, qis, verbose=True)
                else:
                    result = simulate_uart_loopback(qis)
                print(f"  Result: {result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
            elif op == "top":
                sub = int(parts[1]) if len(parts) > 1 else 0
                qis = encode_qis_instruction(FAM_TOP, sub)
                if ser:
                    result = send_qis_serial(ser, qis, verbose=True)
                else:
                    result = simulate_uart_loopback(qis)
                print(f"  Result: {result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
            elif op == "send":
                hex_str = parts[1] if len(parts) > 1 else ""
                qis = bytes.fromhex(hex_str)
                if ser:
                    result = send_qis_serial(ser, qis, verbose=True)
                else:
                    result = simulate_uart_loopback(qis)
                print(f"  Result: {result.get('result_hex', 'N/A')}")
            elif op == "file":
                path = parts[1] if len(parts) > 1 else ""
                if Path(path).exists():
                    qis = encode_qis_file(path)
                    if ser:
                        result = send_qis_serial(ser, qis, verbose=True)
                    else:
                        result = simulate_uart_loopback(qis)
                    print(f"  Result: {result.get('result_hex', 'N/A')}")
                else:
                    print(f"  [ERROR] File not found: {path}")
            else:
                print(f"  Unknown command: {op}")

        except KeyboardInterrupt:
            print("\n  Interrupted.")
            break
        except Exception as e:
            print(f"  [ERROR] {e}")


def run_test_sequence(ser):
    """运行预定义测试序列"""
    print("\n" + "=" * 60)
    print("  C2: UART QIS Protocol Test Sequence")
    print("=" * 60)

    tests = [
        ("QOP(0)", encode_qis_instruction(FAM_QOP, 0, 16, 32, 0)),
        ("WOP(0)", encode_qis_instruction(FAM_WOP, 0, 0)),
        ("MOP(0)", encode_qis_instruction(FAM_MOP, 0, 0, 0, 0)),
        ("TOP(0)", encode_qis_instruction(FAM_TOP, 0)),
        ("QOP(1)", encode_qis_instruction(FAM_QOP, 1, 8, 16, 32)),
        ("WOP(1)", encode_qis_instruction(FAM_WOP, 1, 64)),
        ("MOP(1)", encode_qis_instruction(FAM_MOP, 1, 0, 0, 0)),
        ("TOP(1)", encode_qis_instruction(FAM_TOP, 1)),
    ]

    passed = 0
    failed = 0

    for name, qis_bytes in tests:
        print(f"\n  Test: {name} ({len(qis_bytes)} bytes)")
        if ser:
            result = send_qis_serial(ser, qis_bytes, verbose=True)
        else:
            result = simulate_uart_loopback(qis_bytes)

        if result.get("valid"):
            print(f"  [PASS] {name}: result={result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
            passed += 1
        else:
            print(f"  [FAIL] {name}: {result.get('error', 'unknown')}")
            failed += 1

    print(f"\n  Results: PASS={passed} FAIL={failed}")
    if failed == 0:
        print("  [FINAL: PASS] All UART QIS tests passed!")
    else:
        print(f"  [FINAL: FAIL] {failed} tests failed!")

    return passed, failed


def main():
    global TIMEOUT

    parser = argparse.ArgumentParser(description="Weave Summer UART QIS Host Tool")
    parser.add_argument("--port", type=str, help="Serial port (e.g. COM3, /dev/ttyUSB0)")
    parser.add_argument("--send", type=str, help="Send hex QIS bytes")
    parser.add_argument("--file", type=str, help="Send QIS file")
    parser.add_argument("--test", action="store_true", help="Run test sequence")
    parser.add_argument("--simulate", action="store_true", help="Simulate (no hardware)")
    parser.add_argument("--interactive", "-i", action="store_true", help="Interactive mode")
    parser.add_argument("--timeout", type=float, default=TIMEOUT, help="Serial timeout (s)")
    args = parser.parse_args()

    TIMEOUT = args.timeout

    ser = None
    if args.simulate or not args.port:
        print("[SIMULATE] No hardware — running in simulation mode")
    else:
        ser = create_serial(args.port)
        if ser is None:
            print("[ERROR] Failed to open serial port")
            return 1

    try:
        if args.test:
            run_test_sequence(ser)
        elif args.interactive:
            interactive_mode(ser)
        elif args.send:
            qis = bytes.fromhex(args.send)
            if ser:
                result = send_qis_serial(ser, qis, verbose=True)
            else:
                result = simulate_uart_loopback(qis)
            print(f"Result: {result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
        elif args.file:
            qis = encode_qis_file(args.file)
            if ser:
                result = send_qis_serial(ser, qis, verbose=True)
            else:
                result = simulate_uart_loopback(qis)
            print(f"Result: {result.get('result_hex', 'N/A')} status=0x{result.get('status', 0):02X}")
        else:
            # Default: interactive
            interactive_mode(ser)
    finally:
        if ser and ser.is_open:
            ser.close()
            print("\n  Serial port closed.")

    return 0


if __name__ == "__main__":
    sys.exit(main())