#!/usr/bin/env python3
"""
ball_read.py -- read the FPGA ball detector and predictor (and set the threshold).

ball_gpio  (ball_detect, default 0xB0030000)
    channel 1 (out): threshold, 8 bits (starts at 200)
    channel 2 (in):  bits 9:0 ball_x, 19:10 ball_y, 20 ball_found, 31:21 bright-pixel count
pred_gpio  (ball_predict, default 0xB0080000)
    channel 1 (in):  bits 9:0 pred_x, 19:10 pred_y, 20 pred_valid
    channel 2 (in):  bits 15:0 vel_x, 31:16 vel_y   (signed, pixels per frame)

Usage (camera must be streaming, i.e. run ov9281_init.py first):
    sudo python3 ball_read.py                    # print results, 10 per second
    sudo python3 ball_read.py --threshold 180    # set the threshold first
    sudo python3 ball_read.py --no-pred          # bitstream without ball_predict
    sudo python3 ball_read.py --base 0x... --pred-base 0x...   # other addresses
"""
import argparse, mmap, os, struct, time

DATA1 = 0x0   # channel 1 data register
DATA2 = 0x8   # channel 2 data register


class Gpio:
    """One AXI GPIO, mapped through /dev/mem."""
    def __init__(self, fd, base):
        self.m = mmap.mmap(fd, 4096, offset=base)

    def read(self, off):
        # The values come from a different clock, so a read could land exactly
        # while they change. Read until two reads agree.
        a = struct.unpack_from("<I", self.m, off)[0]
        b = struct.unpack_from("<I", self.m, off)[0]
        while a != b:
            a, b = b, struct.unpack_from("<I", self.m, off)[0]
        return a

    def write(self, off, value):
        struct.pack_into("<I", self.m, off, value)


def signed16(v):
    return v - 0x10000 if v & 0x8000 else v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="0xB0030000", help="ball_gpio address")
    ap.add_argument("--pred-base", default="0xB0080000", help="pred_gpio address")
    ap.add_argument("--no-pred", action="store_true", help="don't read ball_predict")
    ap.add_argument("--threshold", type=int, help="0..255, pixels brighter than this count as ball")
    ap.add_argument("--rate", type=float, default=10, help="readings per second")
    args = ap.parse_args()

    fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
    det = Gpio(fd, int(args.base, 16))
    pred = None if args.no_pred else Gpio(fd, int(args.pred_base, 16))

    if args.threshold is not None:
        det.write(DATA1, args.threshold & 0xFF)
    print(f"threshold = {det.read(DATA1) & 0xFF}")

    try:
        while True:
            w = det.read(DATA2)
            x, y = w & 0x3FF, (w >> 10) & 0x3FF
            found, count = (w >> 20) & 1, (w >> 21) & 0x7FF
            line = f"ball ({x:3d},{y:3d})" if found else "no ball      "
            line += f"  {count:4d} px"

            if pred:
                p = pred.read(DATA1)
                v = pred.read(DATA2)
                vx, vy = signed16(v & 0xFFFF), signed16(v >> 16)
                if (p >> 20) & 1:
                    line += f"   vel ({vx:+4d},{vy:+4d}) px/frame   predicted ({p & 0x3FF:3d},{(p >> 10) & 0x3FF:3d})"
                else:
                    line += "   (no prediction)"

            print(line)
            time.sleep(1.0 / args.rate)
    except KeyboardInterrupt:
        pass
    finally:
        os.close(fd)


if __name__ == "__main__":
    main()
