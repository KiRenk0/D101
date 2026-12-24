#!/bin/bash
# 界面测试的配套服务：开 LanHost（模拟模型接口与一个房间），并经 USB 转发给手机。uihost.sh [规则] [秒数]
R=/f/AIcoc; C=$R/.tools/ios/ssh_config; W=$R/.tools/ios/t/lan-$(date +%m%d%H%M%S)
source $R/scripts/env.sh 2>/dev/null
mkdir -p $W
DLL=$(ls -t $R/windows/AiCoc.LanHost/bin/*/net*/AiCoc.LanHost.dll | head -1)
dotnet "$(cygpath -m $DLL)" "$(cygpath -m $W)" 38990 38917 ${1:-coc7} > $W/host.log 2>&1 & HOST=$!
trap "kill $HOST 2>/dev/null" EXIT
for i in $(seq 60); do grep -q ^ready $W/host.log && break; sleep 0.5; done
cat $W/host.log
ssh -F $C -o BatchMode=yes -o ExitOnForwardFailure=yes -R 38990:127.0.0.1:38990 -R 38917:127.0.0.1:38917 iphone4 "sleep ${2:-1500}"
