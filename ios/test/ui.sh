#!/bin/bash
# 真机界面测试：ui.sh install 装上带测试工具的版本；ui.sh run 从标准输入读命令并执行，截图存到 .tools/ios/t/ui/
# 手机可能同时有别的测试在用：/tmp/phone-busy 是占用标记，超过 3 分钟视为失效
R=/f/AIcoc; C=$R/.tools/ios/ssh_config; S="ssh -F $C -o BatchMode=yes iphone4"; D=$R/.tools/ios/t/ui; mkdir -p $D
TAKE='i=0; while [ -f /tmp/phone-busy ] && ! grep -q D101 /tmp/phone-busy && [ -z "$(find /tmp/phone-busy -mmin +3)" ] && [ $i -lt 45 ]; do sleep 4; i=$((i+1)); done; echo D101 > /tmp/phone-busy;'
case $1 in
install)
  $S "$TAKE"' cat > /tmp/d101.deb && dpkg -i /tmp/d101.deb 2>&1 | tail -1; killall D101 2>/dev/null; mkdir -p /tmp/aicoc-drive && chmod 777 /tmp/aicoc-drive; rm -f /tmp/phone-busy' < $R/.tools/ios/out/drive.deb;;
run)
  (cat; printf '\n.\n') | $S 'cat > /tmp/aicoc-drive/new; '"$TAKE"' rm -f /tmp/aicoc-drive/out /tmp/aicoc-drive/trace /tmp/aicoc-drive/*.png; chmod 666 /tmp/aicoc-drive/new
    mv /tmp/aicoc-drive/new /tmp/aicoc-drive/cmd
    uiopen aicoc://start
    i=0; n=0; while [ ! -f /tmp/aicoc-drive/out ] && [ $i -lt 300 ]; do sleep 0.5; i=$((i+1)); touch /tmp/phone-busy
      m=$(wc -l < /tmp/aicoc-drive/trace 2>/dev/null || echo 0); if [ "$m" = "$n" ]; then q=$((q+1)); else q=0; n=$m; fi
      [ "$q" = 60 ] && { echo "（被切到后台，重新切回）"; uiopen aicoc://start; q=0; }
      killall -0 D101 2>/dev/null || [ $i -lt 12 ] || { echo "程序已退出"; ls -t /var/mobile/Library/Logs/CrashReporter | head -2; break; }; done
    rm -f /tmp/phone-busy
    [ -f /tmp/aicoc-drive/out ] && cat /tmp/aicoc-drive/out || { echo "没有执行完，停在："; tail -40 /tmp/aicoc-drive/trace; }'
  $S 'cd /tmp/aicoc-drive && tar cf - *.png 2>/dev/null' | tar xf - -C $D 2>/dev/null;;
esac
