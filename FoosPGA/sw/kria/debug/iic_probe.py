#!/usr/bin/env python3
"""
iic_probe.py -- find which AXI IIC register access freezes the board.

Prints a line BEFORE every access and waits half a second, so if the board
freezes, the last line on screen says exactly which access did it.
Run with:  sudo python3 -u iic_probe.py
"""
import mmap, os, struct, sys, time

def step(msg):
    print(msg, flush=True)
    time.sleep(0.5)

def probe(base, name, reads, writes=()):
    fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
    m = mmap.mmap(fd, 0x1000, offset=base)
    os.close(fd)
    for off in reads:
        step(f"[{name}] about to READ  0x{base + off:08X} ...")
        v = struct.unpack_from("<I", m, off)[0]
        print(f"[{name}]   -> 0x{v:08X}", flush=True)
    for off, val in writes:
        step(f"[{name}] about to WRITE 0x{val:X} to 0x{base + off:08X} ...")
        struct.pack_into("<I", m, off, val)
        step(f"[{name}]   write done, reading back status 0x{base + 0x104:08X} ...")
        v = struct.unpack_from("<I", m, 0x104)[0]
        print(f"[{name}]   -> 0x{v:08X}", flush=True)

# 1. A block we KNOW works: the CSI-2 receiver (one register)
probe(0xB0010000, "CSI-2", reads=[0x00])

# 2. The AXI IIC: reads first (harmless), then the writes axi_iic.py does
probe(0xB0000000, "AXI IIC",
      reads=[0x104, 0x100, 0x020, 0x01C],          # SR, CR, ISR, GIE
      writes=[(0x100, 0x01),                       # CR = enable
              (0x040, 0x0A)])                      # SOFTR = soft reset

print("all accesses finished, no freeze", flush=True)
