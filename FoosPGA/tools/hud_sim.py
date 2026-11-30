"""hud_sim.py -- run foos_hud.py against a fake FPGA fed with a simulated game.

The fake register file behaves like vision_regs + track_log: a ring of 8192
records, LOG_RADDR / LOG_DATA0..3 (reading DATA0 copies the record and steps),
LOG_HEAD / LOG_COUNT, and HUD_ADDR / HUD_DATA into a 120 x 33 text grid.
Records come from a Verilator run (res/.../<scenario>.csv), 21 per HUD update
(210 fps, 10 updates per second), exactly as the real HUD loop would see them.

usage: python3 tools/hud_sim.py <csv from the test kit, res/.../<scenario>.csv> [frame]
"""
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'sw', 'kria'))
import numpy as np
import foos_hud as H


def encode(q):
    w0 = (int(round(q['tx'] * 16)) & 0x3FFF) | (int(round(q['ty'] * 16)) & 0x3FFF) << 14 | \
         (int(q['state']) & 3) << 28 | (int(q['pred_ok']) & 1) << 30 | (int(q['found']) & 1) << 31
    w1 = (int(round(q['vx'] * 256)) & 0xFFFF) | (int(round(q['vy'] * 256)) & 0xFFFF) << 16
    w2 = (int(round(q['pred_y'] * 16)) & 0x3FFF) | (int(q['pred_n']) & 0xFFF) << 14 | \
         (int(q['hit']) & 1) << 26 | (int(q['bounce']) & 1) << 27 | (int(q['k']) & 0xF) << 28
    w3 = (int(round(q['mx'] * 16)) & 0x3FFF) | (int(round(q['my'] * 16)) & 0x3FFF) << 14 | \
         (int(q['partial']) & 1) << 28 | (int(q['learning']) & 1) << 29 | (int(q['look']) & 3) << 30
    return [w0, w1, w2, w3]


class FakeFPGA:
    def __init__(self):
        self.ring = [[0, 0, 0, 0]] * 8192
        self.head = 0
        self.count = 0
        self.raddr = 0
        self.copy = [0, 0, 0, 0]
        self.ctrl = 0
        self.hud_addr = 0
        self.grid = [0] * (120 * 33)
        self.writes = 0
        self.reads = 0

    def push(self, words):
        if not (self.ctrl >> 13 & 1):
            self.ring[self.head] = words
            self.head = (self.head + 1) % 8192
            self.count += 1

    def rd(self, a):
        self.reads += 1
        if a == 0xA0: return self.raddr
        if a == 0xA4:
            self.copy = self.ring[self.raddr]
            self.raddr = (self.raddr + 1) % 8192
            return self.copy[0]
        if a in (0xA8, 0xAC, 0xB0): return self.copy[(a - 0xA4) // 4]
        if a == 0xB4: return self.head | (self.ctrl >> 13 & 1) << 31
        if a == 0xB8: return self.count
        if a == 0x00: return self.ctrl
        return 0

    def wr(self, a, v):
        self.writes += 1
        if a == 0xA0: self.raddr = v & 0x1FFF
        elif a == 0x00: self.ctrl = v
        elif a == 0xC0: self.hud_addr = v & 0xFFF
        elif a == 0xC4:
            if self.hud_addr < len(self.grid): self.grid[self.hud_addr] = v & 0xFFFF
            self.hud_addr = (self.hud_addr + 1) & 0xFFF

    def text(self):
        rows = []
        for r in range(33):
            rows.append(''.join(chr(c & 0xFF) if 32 <= (c & 0xFF) < 128 else ' '
                                for c in self.grid[r * 120:(r + 1) * 120]).rstrip())
        return rows


def main():
    csv = sys.argv[1]
    snap = int(sys.argv[2]) if len(sys.argv) > 2 else None
    rows = np.genfromtxt(csv, delimiter=',', names=True)
    fpga = FakeFPGA()
    settings = {"rod": 555, "walls": [70, 312], "xwalls": [106, 578], "crop": [98, 585, 60, 320]}
    ppm_x, ppm_y = H.scale(settings["walls"], settings["xwalls"], settings["crop"], (120.0, 68.0))
    st = H.Stats(settings["rod"], settings["xwalls"], 210.0, ppm_x, ppm_y)
    log = H.LogReader(fpga)
    scr = H.Screen(fpga)
    scr.blank_all()
    per_update_writes, per_update_reads = [], []
    snap_grid = None
    for i, r in enumerate(rows):
        q = {k: r[k] for k in rows.dtype.names}
        fpga.push(encode(q))
        phase = (snap % 21) if snap is not None else 20
        if i % 21 == phase:                              # a HUD update (10 per second)
            w0, r0 = fpga.writes, fpga.reads
            for rec in log.new_records():
                st.feed(rec)
            H.layout(scr, st, "mph", 210.0, log.lost)
            scr.write()
            per_update_writes.append(fpga.writes - w0)
            per_update_reads.append(fpga.reads - r0)
            if snap is not None and snap_grid is None and i >= snap:
                print(f'(screen at frame {i})')
                snap_grid = list(fpga.grid)
                for line in fpga.text():
                    print('|' + line)
    print(f"\nupdates {len(per_update_writes)}: register writes per update median "
          f"{int(np.median(per_update_writes))} max {max(per_update_writes)}, "
          f"reads median {int(np.median(per_update_reads))} max {max(per_update_reads)}")
    shots, saves, goals = st.counts()
    print(f"shots {shots} saves {saves} goals {goals}  max speed {H.speed_text(st.max_speed, 'mph')}")
    for s in st.shots:
        e = 'none' if s['pred_err'] is None else f"{st.cm_y(abs(s['pred_err'])):.1f} cm"
        print(f"  shot at frame {s['n_cross']:7.1f}: {H.speed_text(s['speed'], 'mph')}  "
              f"{s['result']:4s}  prediction off {e}")
    if snap_grid is not None:
        np.save('/tmp/hud_grid.npy', np.array(snap_grid))
    # save the log the way `vision.py log` does (for replay_plot.py)
    import json
    tbl = json.load(open(os.path.join(os.path.dirname(__file__), '..', 'sw', 'kria', 'table_from_photos.json')))
    n = H.save_log(fpga, '/tmp/sim_log.csv', settings=dict(settings, masks=tbl['masks']))
    print(f"saved {n} records to /tmp/sim_log.csv")


main()
