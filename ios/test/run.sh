#!/bin/bash
# 把跨端用例传到手机上运行。只重跑时加 -q，省去传送数据。
C=/f/AIcoc/.tools/ios/ssh_config; S="ssh -F $C -o BatchMode=yes iphone4"
[ "$1" = -q ] || (cd /f/AIcoc/shared && tar cf - spec data | $S 'rm -rf /tmp/aicoc-t; mkdir /tmp/aicoc-t && cd /tmp/aicoc-t && tar xf -')
$S 'cat > /tmp/aicoc-t/run && chmod 755 /tmp/aicoc-t/run' < /f/AIcoc/.tools/ios/out/spec
$S 'cd /tmp/aicoc-t && AICOC_DATA=/tmp/aicoc-t/data ./run spec 2>&1; echo exit $?'
