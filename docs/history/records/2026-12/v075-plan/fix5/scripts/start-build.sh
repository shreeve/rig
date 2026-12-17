#!/bin/bash
ssh pup 'cd /zfs/worktrees/fix5-measure && uptime && nohup bash scripts/build-all.sh > logs/build-all.out 2>&1 < /dev/null & echo started'
