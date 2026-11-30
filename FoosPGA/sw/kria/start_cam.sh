#!/bin/bash
# (camera line: VTS must be >= 520 or the sensor never exposes; exposure 495 / gain 48 = mean ~109 on this table)
# start_cam.sh -- run after every boot.
#
# 1. Set the processor->FPGA ports (HPM0/HPM1 FPD) to 128-bit, to match the
#    design. This board boots with them at 32-bit (AFI_FS = 0x0), which
#    scrambles every register access to the FPGA and froze the I2C driver.
#    Must happen BEFORE loadapp, because loading starts the I2C driver.
# 2. Load the design.
# 3. Set up and start the camera.
set -e
sudo xmutil unloadapp || true
sudo python3 -c "import ctypes,mmap,os;f=os.open('/dev/mem',os.O_RDWR|os.O_SYNC);m=mmap.mmap(f,4096,offset=0xFD615000);r=ctypes.c_uint32.from_buffer(m,0);r.value=(r.value&~0xF00)|0xA00;print('AFI_FS =',hex(r.value),'(expect 0xa00)')"
sudo xmutil loadapp cam_track
sleep 1
i2cdetect -l
sudo python3 ov9281_init.py --vts 520 --exposure 495 --gain 48 "$@"   # VTS >= 520 or the sensor never exposes (black picture)
