#!/bin/bash
# 开 aimock.py 并经 USB 转发给手机的 38992 端口。aimock.sh [秒数]
R=/f/AIcoc; L=$R/.tools/ios/t/aimock.log
python -X utf8 $R/ios/test/aimock.py 38992 > $L 2>&1 & M=$!
trap "kill $M 2>/dev/null" EXIT
ssh -F $R/.tools/ios/ssh_config -o BatchMode=yes -o ExitOnForwardFailure=yes -R 38992:127.0.0.1:38992 iphone4 "sleep ${1:-3600}"
