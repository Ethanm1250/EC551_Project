#!/usr/bin/env python3
"""
dp_live.py -- show the FPGA's live video on the DisplayPort output (and back).

WHY THIS EXISTS
  The kernel's debug file for this (/sys/kernel/debug/xlnx-bridge/...) has a
  bug on this kernel and crashes. So we set the DisplayPort subsystem's
  registers ourselves, through /dev/mem, the same way the driver would.
  Register names/bits are from the Linux driver (zynqmp_disp_regs.h).

WHAT "on" DOES
  1. Saves the current register values (so "off" can put them back exactly).
  2. Live input format: RGB, 8 bits per colour (what display_pipeline sends).
  3. Video layer (layer 0): RGB, identity colour conversion.
  4. Video stream 1 = LIVE (from the FPGA). Stream 2 (the desktop) unchanged.
  5. Video clock + timing come from the FPGA (148.5 MHz from clk_wiz_disp,
     sync from the VTC) instead of the PS.
  6. Desktop layer made fully transparent (global alpha = 0), so only the
     FPGA video shows.

WHY THE SCREEN SOMETIMES FLIPS BACK TO THE DESKTOP
  The Linux display driver still owns these registers. Whenever the desktop
  redraws (clock tick, notification, mouse cursor...) the driver writes its
  own values back -- mostly GLOBAL_ALPHA, which puts the desktop on top again.
  "keep" fixes that: it turns live video on, then checks the registers 50
  times a second and puts ours back the moment the driver changes them.
  Ctrl+C (or killing it) switches back to the desktop cleanly.

RULES
  - The FPGA design must be LOADED (its 148.5 MHz clock running) before "on".
  - The screen must already be 1920x1080 @ 60 Hz (see the debugfs state).
  - Run "off" BEFORE xmutil unloadapp or reboot.

USAGE
  sudo python3 dp_live.py keep     # live video, and KEEP it on (Ctrl+C = desktop)
  sudo python3 dp_live.py on       # live video once (the desktop may take it back)
  sudo python3 dp_live.py off
  sudo python3 dp_live.py show     # just print the registers
  sudo python3 dp_live.py pattern-ps     # built-in colour bars, PS timing (DP alone)
  sudo python3 dp_live.py pattern-fpga   # built-in colour bars, FPGA clock + sync
"""
import ctypes, json, mmap, os, signal, sys, time

BLEND_BASE  = 0xFD4AA000
AVBUF_BASE  = 0xFD4AB000
SAVE_FILE   = "/tmp/dp_live_saved.json"

# Blender registers (offsets from BLEND_BASE)
GLOBAL_ALPHA   = 0x0C          # bit0 enable, bits 8:1 alpha value
LAYER_CONTROL0 = 0x18          # video layer: bit1 RGB, bit0 upsample, bit8 bypass
IN1CSC_COEFF   = 0x44          # 9 coefficients, 0x44..0x64
IN1CSC_OFFSET  = 0x68          # 3 offsets, 0x68..0x70

# AV buffer registers (offsets from AVBUF_BASE)
OUTPUT         = 0x70          # bits 1:0 VID1 (0 = live), bits 3:2 VID2, audio above
CLK_SRC        = 0x120         # bit0 vid clk from PS, bit1 aud from PS, bit2 internal timing
SRST           = 0x124         # bit1 video reset
LIVE_VID_CFG   = 0x224         # bits 2:0 bpc (1 = 8), bits 5:4 format (0 = RGB)


class Regs:
    def __init__(self, base):
        fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
        self.m = mmap.mmap(fd, 0x1000, offset=base)
        os.close(fd)

    def rd(self, off):
        return ctypes.c_uint32.from_buffer(self.m, off).value   # one 32-bit load

    def wr(self, off, value):
        ctypes.c_uint32.from_buffer(self.m, off).value = value  # one 32-bit store


blend = Regs(BLEND_BASE)
avbuf = Regs(AVBUF_BASE)

SAVED = {
    "blend": [GLOBAL_ALPHA, LAYER_CONTROL0] + [IN1CSC_COEFF + 4 * i for i in range(9)]
             + [IN1CSC_OFFSET + 4 * i for i in range(3)],
    "avbuf": [OUTPUT, CLK_SRC, LIVE_VID_CFG],
}


def show():
    print(f"blend GLOBAL_ALPHA   = 0x{blend.rd(GLOBAL_ALPHA):08X}")
    print(f"blend LAYER_CONTROL0 = 0x{blend.rd(LAYER_CONTROL0):08X}")
    print(f"avbuf OUTPUT         = 0x{avbuf.rd(OUTPUT):08X}   (bits1:0 VID1: 0 live, 1 mem, 2 pattern, 3 none)")
    print(f"avbuf CLK_SRC        = 0x{avbuf.rd(CLK_SRC):08X}   (bit0 vid clk from PS, bit2 internal timing)")
    print(f"avbuf LIVE_VID_CFG   = 0x{avbuf.rd(LIVE_VID_CFG):08X}")


def on():
    if not os.path.exists(SAVE_FILE):     # don't overwrite the original values twice
        saved = {"blend": {hex(o): blend.rd(o) for o in SAVED["blend"]},
                 "avbuf": {hex(o): avbuf.rd(o) for o in SAVED["avbuf"]}}
        json.dump(saved, open(SAVE_FILE, "w"))
        print(f"saved the current settings to {SAVE_FILE}")

    # 2. live input: 8 bits per colour, RGB
    avbuf.wr(LIVE_VID_CFG, 0x1)

    # 3. video layer: RGB, identity colour matrix (1.0 = 0x1000), zero offsets
    blend.wr(LAYER_CONTROL0, 1 << 1)
    identity = [0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000]
    for i, c in enumerate(identity):
        blend.wr(IN1CSC_COEFF + 4 * i, c)
    for i in range(3):
        blend.wr(IN1CSC_OFFSET + 4 * i, 0)

    # 5. clock and timing from the FPGA (keep the audio clock bit as it was)
    clk = avbuf.rd(CLK_SRC)
    avbuf.wr(CLK_SRC, clk & ~((1 << 0) | (1 << 2)))

    # 4. stream 1 = live
    out = avbuf.rd(OUTPUT)
    avbuf.wr(OUTPUT, (out & ~0x3) | 0x0)

    # short video reset so the pipeline restarts cleanly on the new clock
    avbuf.wr(SRST, 1 << 1)
    time.sleep(0.01)
    avbuf.wr(SRST, 0)

    # 6. desktop layer fully transparent
    blend.wr(GLOBAL_ALPHA, (0 << 1) | 1)

    print("live video ON")
    show()


def live_is_set():
    """Which of our live-video settings has someone changed? ([] = all good)"""
    changed = []
    if blend.rd(GLOBAL_ALPHA) != 1:
        changed.append(f"GLOBAL_ALPHA=0x{blend.rd(GLOBAL_ALPHA):X}")
    if blend.rd(LAYER_CONTROL0) != (1 << 1):
        changed.append(f"LAYER_CONTROL0=0x{blend.rd(LAYER_CONTROL0):X}")
    if avbuf.rd(CLK_SRC) & ((1 << 0) | (1 << 2)):
        changed.append(f"CLK_SRC=0x{avbuf.rd(CLK_SRC):X}")
    if avbuf.rd(OUTPUT) & 0x3:
        changed.append(f"OUTPUT=0x{avbuf.rd(OUTPUT):X}")
    if avbuf.rd(LIVE_VID_CFG) != 0x1:
        changed.append(f"LIVE_VID_CFG=0x{avbuf.rd(LIVE_VID_CFG):X}")
    return changed


def keep():
    on()
    stop = {"now": False}

    def handler(signum, frame):
        stop["now"] = True
    signal.signal(signal.SIGINT, handler)       # Ctrl+C
    signal.signal(signal.SIGTERM, handler)      # kill / systemctl stop

    print("keeping live video on (Ctrl+C = back to the desktop)", flush=True)
    fixes = 0
    while not stop["now"]:
        changed = live_is_set()
        if changed:
            fixes += 1
            print(time.strftime("%H:%M:%S"), f"driver changed {', '.join(changed)} -> put back"
                  f"  (#{fixes})", flush=True)
            # quick fix for the usual case (only the alpha changed), full redo otherwise
            if all(c.startswith("GLOBAL_ALPHA") for c in changed):
                blend.wr(GLOBAL_ALPHA, 1)
            else:
                on_quiet()
        time.sleep(0.02)
    off()


def on_quiet():
    """on() without saving or printing (used by keep)."""
    avbuf.wr(LIVE_VID_CFG, 0x1)
    blend.wr(LAYER_CONTROL0, 1 << 1)
    identity = [0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000]
    for i, c in enumerate(identity):
        blend.wr(IN1CSC_COEFF + 4 * i, c)
    for i in range(3):
        blend.wr(IN1CSC_OFFSET + 4 * i, 0)
    avbuf.wr(CLK_SRC, avbuf.rd(CLK_SRC) & ~((1 << 0) | (1 << 2)))
    avbuf.wr(OUTPUT, avbuf.rd(OUTPUT) & ~0x3)
    avbuf.wr(SRST, 1 << 1)
    time.sleep(0.01)
    avbuf.wr(SRST, 0)
    blend.wr(GLOBAL_ALPHA, 1)


def off():
    if not os.path.exists(SAVE_FILE):
        sys.exit(f"no {SAVE_FILE}: nothing to restore (was 'on' run since boot?)")
    saved = json.load(open(SAVE_FILE))
    # restore in reverse order: alpha first (desktop visible), then sources/clocks
    blend.wr(GLOBAL_ALPHA, saved["blend"][hex(GLOBAL_ALPHA)])
    for off_, v in saved["avbuf"].items():
        avbuf.wr(int(off_, 16), v)
    avbuf.wr(SRST, 1 << 1); time.sleep(0.01); avbuf.wr(SRST, 0)
    for off_, v in saved["blend"].items():
        blend.wr(int(off_, 16), v)
    os.remove(SAVE_FILE)
    print("live video OFF, previous settings restored")
    show()


def pattern(timing_from_fpga):
    """Show the DisplayPort hardware's own test pattern (colour bars) on stream 1.
       timing_from_fpga=True : clock + sync from the FPGA  (tests the FPGA's clock/VTC)
       timing_from_fpga=False: clock + sync from the PS    (tests the DisplayPort alone)"""
    if not os.path.exists(SAVE_FILE):
        saved = {"blend": {hex(o): blend.rd(o) for o in SAVED["blend"]},
                 "avbuf": {hex(o): avbuf.rd(o) for o in SAVED["avbuf"]}}
        json.dump(saved, open(SAVE_FILE, "w"))
    clk = avbuf.rd(CLK_SRC) & ~((1 << 0) | (1 << 2))
    if not timing_from_fpga:
        clk |= (1 << 0) | (1 << 2)          # video clock from PS, internal timing
    avbuf.wr(CLK_SRC, clk)
    avbuf.wr(OUTPUT, (avbuf.rd(OUTPUT) & ~0x3) | 0x2)   # VID1 = test pattern
    avbuf.wr(SRST, 1 << 1); time.sleep(0.01); avbuf.wr(SRST, 0)
    blend.wr(GLOBAL_ALPHA, 1)                           # desktop layer transparent
    print("test pattern ON, timing from", "FPGA" if timing_from_fpga else "PS")
    show()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "show"
    {"on": on, "off": off, "show": show, "keep": keep,
     "pattern-fpga": lambda: pattern(True),
     "pattern-ps":   lambda: pattern(False)}.get(cmd, lambda: sys.exit(__doc__))()
