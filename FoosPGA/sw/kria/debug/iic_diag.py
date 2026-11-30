#!/usr/bin/env python3
"""
iic_diag.py -- why doesn't the AXI IIC start sending?

Tries two ways of sending one byte (0x04) to the I2C switch at 0x74 and
prints the controller's registers along the way. Never touches the
soft-reset register (that one freezes the board).

Run:  sudo python3 -u iic_diag.py
"""
import mmap, os, struct, time

CR, SR, ISR = 0x100, 0x104, 0x020
TX_FIFO, RX_FIFO, TX_OCY, RX_OCY, RX_PIRQ = 0x108, 0x10C, 0x114, 0x118, 0x120

fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
m = mmap.mmap(fd, 0x1000, offset=0xB0000000)
rd = lambda o: struct.unpack_from("<I", m, o)[0]
def wr(o, v): struct.pack_into("<I", m, o, v)

def show(label):
    print(f"  {label:34s} CR=0x{rd(CR):02X} SR=0x{rd(SR):02X} ISR=0x{rd(ISR):02X} "
          f"TX_OCY={rd(TX_OCY)} RX_OCY={rd(RX_OCY)}", flush=True)

def watch(label, ms=20):
    """Print the state a few times over `ms` milliseconds."""
    for i in range(5):
        time.sleep(ms / 5000)
        show(f"{label} +{(i + 1) * ms // 5} ms")

def flush_fifos(cr_value):
    wr(CR, cr_value)          # TX FIFO reset bit set (bit 1)
    wr(CR, 0x01)              # clear it again, enable
    n = 0
    while not (rd(SR) & 0x40) and n < 32:
        rd(RX_FIFO); n += 1
    wr(ISR, rd(ISR))          # clear interrupt flags

print("\n1. state as found")
show("now")

print("\n2. empty the TX FIFO: CR = 0x03 (enable + TX reset), then 0x01")
flush_fifos(0x03)
show("after flush")
print("   (TX FIFO empty = SR bit 0x80 set)")

print("\n3. DYNAMIC mode: START+0x74(write), then STOP+0x04")
wr(RX_PIRQ, 0x0F)
wr(TX_FIFO, 0x100 | (0x74 << 1))
wr(TX_FIFO, 0x200 | 0x04)
show("just after queueing")
watch("dynamic")

print("\n4. STANDARD mode: address byte, then CR = EN|MSMS|TX (0x0D) makes the START")
flush_fifos(0x03)
wr(TX_FIFO, 0x74 << 1)
wr(CR, 0x0D)
show("just after START")
watch("standard")
wr(TX_FIFO, 0x04)             # the data byte
time.sleep(0.005)
wr(CR, 0x09)                  # clear MSMS -> STOP
watch("after data + STOP")
wr(CR, 0x01)

print("\nLegend: SR 0x04 = bus busy (a START went out), 0x80 = TX FIFO empty;")
print("        ISR 0x02 = no ACK from the slave, 0x10 = bus not busy")
