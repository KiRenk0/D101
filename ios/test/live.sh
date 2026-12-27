#!/bin/bash
# 存储、会话与联机的实机测试：电脑上开 LanHost，手机经 USB 上的 ssh 转发访问它。可加参数只跑一组并指定规则：live.sh 3 dnd5e
R=/f/AIcoc; C=$R/.tools/ios/ssh_config; W=$R/.tools/ios/t/lan-$(date +%m%d%H%M%S)
source $R/scripts/env.sh 2>/dev/null
mkdir -p $W
# 本分支的 windows/ 停在 0.4.2，联机协议对不上。用 LANHOST 指定从 main 编译的房主
DLL=${LANHOST:-$(ls -t $R/windows/AiCoc.LanHost/bin/*/net*/AiCoc.LanHost.dll | head -1)}
dotnet "$(cygpath -m $DLL)" "$(cygpath -m $W)" 38990 38917 ${2:-coc7} > $W/host.log 2>&1 & HOST=$!
trap "kill $HOST 2>/dev/null" EXIT
for i in $(seq 60); do grep -q ^ready $W/host.log && break; sleep 0.5; done
cat $W/host.log
ssh -F $C -o BatchMode=yes iphone4 'mkdir -p /tmp/aicoc-t/live && cat > /tmp/aicoc-t/livebin && chmod 755 /tmp/aicoc-t/livebin' < $R/.tools/ios/out/live
ssh -F $C -o BatchMode=yes -o ExitOnForwardFailure=yes -R 38990:127.0.0.1:38990 -R 38917:127.0.0.1:38917 iphone4 "cd /tmp/aicoc-t && AICOC_DATA=/tmp/aicoc-t/data ./livebin live 38990 38917 $1 $2 2>&1; echo exit \$?"
grep -v ^ready $W/host.log | tail -20
