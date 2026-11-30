#!/bin/bash
# core.sh <build> <label> [settings json]  -- quick comparison set
S=${3:-'{"area":160,"min":100,"max":600,"coast":15,"hit":12,"ctrl_extra":3072,"win":24,"slanted":11,"xwalls":[106,578]}'}
python3 batch.py $1 $2 "$S" fast_off vfast_off vfast_off_shortexp medium_on kicks_on game2_off game2_on drill_off_a drill_on_a drill_off_b drill_on_b slowshot_off rally_off 2>&1 | grep -v Warn > results/core_$2.txt
python3 summ.py results/$(basename $1)__$2.json
