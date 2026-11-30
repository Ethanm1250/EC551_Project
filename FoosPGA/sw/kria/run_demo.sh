#!/bin/bash
# =============================================================================
# run_demo.sh -- camera + tracker + live display, in one go
#
#   ./run_demo.sh            normal start (asks you to clear the table)
#   ./run_demo.sh --no-learn skip learning the background (keeps the old one,
#                            only valid if the bitstream wasn't reloaded)
#   ./run_demo.sh --no-hud   no stats text on the display
#
#   TABLE=121x76 ./run_demo.sh   your playfield's length x width in cm (for the
#                                speeds and cm on the display; default 120x68)
#   UNITS=kmh ./run_demo.sh      mph (default), kmh or mps
#
# Ctrl+C = live view and stats off (back to the desktop). The camera and
# tracker keep running; run ./run_demo.sh again to bring everything back.
# =============================================================================
set -e
cd "$(dirname "$0")"
TABLE=${TABLE:-120x68}
UNITS=${UNITS:-mph}
LEARN=1; HUD=1
for a in "$@"; do
    [ "$a" = "--no-learn" ] && LEARN=0
    [ "$a" = "--no-hud" ]   && HUD=0
done

# a live view / stats left on from before must be off before the design is reloaded
sudo pkill -f "dp_live.py keep" 2>/dev/null && sleep 0.5 || true
sudo pkill -f "vision.py hud" 2>/dev/null && sleep 0.3 || true

./start_cam.sh                                  # loads cam_track + starts the camera

if [ -f table.json ]; then
    sudo python3 vision.py load table.json      # crop, masks, rod x, walls...
else
    echo "no table.json yet: using the default settings (see README_workflow.md, 'Set up a table')"
fi

if [ "$LEARN" = 1 ]; then
    read -p "Clear the table (no ball, hands off the rods), then press Enter... "
    sudo python3 vision.py learn
fi

if [ "$HUD" = 1 ]; then
    # Stats on the display, in the background (its messages go to /tmp/hud.log).
    # setsid + </dev/null: fully detached from this terminal, so Ctrl+C here
    # reaches the live view below and nothing else. It's stopped at the end
    # with SIGTERM (it clears its text when it gets that).
    sudo setsid python3 vision.py hud --table "$TABLE" --units "$UNITS" \
        < /dev/null > /tmp/hud.log 2>&1 &
    trap 'sudo pkill -TERM -f "vision.py hud" 2>/dev/null || true' EXIT
fi

echo
echo "Live view ON. Leave this window open. Ctrl+C = back to the desktop."
echo "In another terminal:  sudo python3 vision.py watch"
echo "Save the last ~39 s of tracking any time:  sudo python3 vision.py log game.csv"
sudo python3 dp_live.py keep
