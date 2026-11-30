#!/usr/bin/env python3
"""
axi_iic.py -- talk I2C through the FPGA's AXI IIC block directly (no Linux driver).

WHY
  On this board the Linux AXI IIC driver (xiic) freezes the system when it
  starts (since PYNQ was installed). We don't need it: like csi_status.py, we
  can reach the AXI IIC's registers through /dev/mem and run the I2C
  transfers ourselves, polling instead of using an interrupt.

HOW (AXI IIC "dynamic" mode, AMD PG090)
  - Write to the TX FIFO: the slave address with bit 8 = START, then the data
    bytes; the last byte gets bit 9 = STOP.
  - To read: START + address with the read bit, then STOP + byte count; the
    bytes then appear in the RX FIFO.

  AxiIicBus has the same three methods as the Bus class in ov9281_init.py
  (talk_to, write_bytes, read_bytes), so it's a drop-in replacement.

QUICK TEST (no camera setup, just reads the chip ID):
  sudo python3 axi_iic.py
"""
import mmap, os, struct, time

# AXI IIC register offsets (PG090)
ISR          = 0x020    # interrupt status (we only poll it)
SOFTR        = 0x040    # soft reset -- NEVER written here (freezes the board)
CR           = 0x100    # control: bit0 enable, bit1 TX FIFO reset
SR           = 0x104    # status:  bit2 bus busy, bit6 RX FIFO empty, bit7 TX FIFO empty
TX_FIFO      = 0x108    # bit8 = START, bit9 = STOP
RX_FIFO      = 0x10C
RX_FIFO_PIRQ = 0x120
TX_FIFO_OCY  = 0x114    # how many entries are waiting in the TX FIFO (minus 1)
RX_FIFO_OCY  = 0x118

ISR_ARB_LOST = 0x01     # lost arbitration (shouldn't happen, we're the only master)
ISR_NACK     = 0x02     # the slave didn't answer (no ACK)

SR_BUS_BUSY  = 0x04
SR_RX_EMPTY  = 0x40
SR_TX_EMPTY  = 0x80


class AxiIicBus:
    def __init__(self, base=0xB0000000):
        fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
        self.m = mmap.mmap(fd, 0x1000, offset=base)
        os.close(fd)
        self.addr = None
        self._reset()

    # ---- register access ----
    def _rd(self, off):
        return struct.unpack_from("<I", self.m, off)[0]

    def _wr(self, off, value):
        struct.pack_into("<I", self.m, off, value)

    def _reset(self):
        # NOTE: we do NOT use the soft-reset register (SOFTR, 0x040). Writing it
        # resets the block's own AXI interface in the middle of that write, the
        # processor never gets its reply, and the whole board freezes.
        # Instead: disable, empty the TX FIFO, drain the RX FIFO, re-enable.
        self._wr(CR, 0x00)            # disable
        self._wr(CR, 0x02)            # empty the TX FIFO
        while not (self._rd(SR) & SR_RX_EMPTY):
            self._rd(RX_FIFO)         # throw away any old received bytes
        self._wr(RX_FIFO_PIRQ, 0x0F)
        self._clear_isr()
        self._wr(CR, 0x01)            # enable, dynamic mode

    def _clear_isr(self):
        self._wr(ISR, self._rd(ISR))  # ISR bits clear when 1 is written back

    def _wait(self, done, what, timeout=0.05):
        """Poll until done() is true; stop with an error on NACK or timeout."""
        end = time.monotonic() + timeout
        while True:
            if self._rd(ISR) & (ISR_NACK | ISR_ARB_LOST):
                self._reset()
                raise IOError(f"I2C: no ACK from 0x{self.addr:02X} during {what}")
            if done():
                return
            if time.monotonic() > end:
                # record the state BEFORE resetting, so the message is useful
                sr, isr, cr = self._rd(SR), self._rd(ISR), self._rd(CR)
                txo, rxo = self._rd(TX_FIFO_OCY), self._rd(RX_FIFO_OCY)
                self._reset()
                raise TimeoutError(f"I2C: timeout during {what}: SR=0x{sr:02X} ISR=0x{isr:02X} "
                                   f"CR=0x{cr:02X} TX_FIFO_OCY={txo} RX_FIFO_OCY={rxo}")

    def _wait_idle(self):
        self._wait(lambda: not (self._rd(SR) & SR_BUS_BUSY), "waiting for the bus")

    # ---- same interface as Bus in ov9281_init.py ----
    def talk_to(self, addr):
        self.addr = addr

    def write_bytes(self, data):
        data = bytes(data)
        self._wait_idle()
        self._clear_isr()
        self._wr(TX_FIFO, 0x100 | (self.addr << 1))              # START + address (write)
        for i, b in enumerate(data):
            stop = 0x200 if i == len(data) - 1 else 0
            self._wr(TX_FIFO, stop | b)                           # data, STOP on the last
        # finished when the FIFO is empty and the bus is free again
        self._wait(lambda: (self._rd(SR) & SR_TX_EMPTY) and not (self._rd(SR) & SR_BUS_BUSY),
                   "write")

    def read_bytes(self, n):
        self._wait_idle()
        self._clear_isr()
        self._wr(RX_FIFO_PIRQ, max(n - 1, 0))
        self._wr(TX_FIFO, 0x100 | (self.addr << 1) | 1)          # START + address (read)
        self._wr(TX_FIFO, 0x200 | n)                              # STOP + how many bytes
        out = []
        for _ in range(n):
            self._wait(lambda: not (self._rd(SR) & SR_RX_EMPTY), "read")
            out.append(self._rd(RX_FIFO) & 0xFF)
        self._wait_idle()
        return bytes(out)


if __name__ == "__main__":
    # Quick test: select the camera on the switch, read the chip ID.
    bus = AxiIicBus()
    print(f"AXI IIC status register: 0x{bus._rd(SR):02X}  (the core answers)")
    bus.talk_to(0x74)
    bus.write_bytes([0x04])               # PCA9546 switch -> channel 2
    bus.talk_to(0x60)
    bus.write_bytes([0x30, 0x0A])
    hi = bus.read_bytes(1)[0]
    bus.write_bytes([0x30, 0x0B])
    lo = bus.read_bytes(1)[0]
    print(f"chip ID: 0x{hi:02X} 0x{lo:02X}  (expect 0x92 0x81)")
