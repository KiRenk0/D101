#!/bin/bash
# 真机界面测试：ui.sh install 装上带测试工具的版本；ui.sh run 从标准输入读命令并执行，截图存到 .tools/ios/t/ui/
# ui.sh home 名称：回到主屏幕并截图。手机可能同时有别的测试在用，靠 /var/tmp/screen.lock 轮流占用屏幕（一行“名字 到期时间戳”）
R=/f/AIcoc; C=$R/.tools/ios/ssh_config; S="ssh -F $C -o BatchMode=yes iphone4"; D=$R/.tools/ios/t/ui; mkdir -p $D
TAKE='L=/var/tmp/screen.lock; n=0; until mkdir $L 2>/dev/null; do w=; e=; read w e < $L/who 2>/dev/null; [ "$w" = d101 ] && break; [ "$(date +%s)" -gt "${e:-0}" ] && [ $n -gt 1 ] && break; sleep 3; n=$((n+1)); [ $n = 100 ] && { echo "屏幕一直被 $w 占用"; exit 1; }; done; keep() { echo "d101 $(( $(date +%s) + 60 ))" > $L/who; }; keep; free() { w=; read w e < $L/who 2>/dev/null; [ "$w" = d101 ] && rm -f $L/who && rmdir $L; }; trap free EXIT;'
case $1 in
install)
  $S "$TAKE"' cat > /tmp/d101.deb && dpkg -i /tmp/d101.deb 2>&1 | tail -1; killall D101 2>/dev/null; mkdir -p /tmp/aicoc-drive && chmod 777 /tmp/aicoc-drive' < ${2:-$R/.tools/ios/out/drive.deb};;
home)
  $S 'cat > /tmp/aicoc-drive/shot && chmod 755 /tmp/aicoc-drive/shot' < $R/.tools/ios/out/shot
  $S "$TAKE"' uiopen aicoc://start; sleep 4; killall D101; sleep 3; /tmp/aicoc-drive/shot /tmp/aicoc-drive/home.png >&2; /tmp/aicoc-drive/shot /tmp/aicoc-drive/icon.png com.aicoc.app >&2; cd /tmp/aicoc-drive; tar cf - home.png icon.png; rm -f home.png icon.png' | tar xf - -C $D;;
run)
  (cat; printf '\n.\n') | $S 'cat > /tmp/aicoc-drive/new; '"$TAKE"' rm -f /tmp/aicoc-drive/out /tmp/aicoc-drive/trace /tmp/aicoc-drive/*.png; chmod 666 /tmp/aicoc-drive/new
    mv /tmp/aicoc-drive/new /tmp/aicoc-drive/cmd
    uiopen aicoc://start
    i=0; n=0; q=0; while [ ! -f /tmp/aicoc-drive/out ] && [ $i -lt 300 ]; do sleep 0.5; i=$((i+1)); keep
      m=$(cat /tmp/aicoc-drive/trace 2>/dev/null | wc -l); if [ "$m" = "$n" ]; then q=$((q+1)); else q=0; n=$m; fi
      [ "$q" = 60 ] && { echo "（被切到后台，重新切回）"; uiopen aicoc://start; q=0; }
      killall -0 D101 2>/dev/null || [ $i -lt 12 ] || { echo "程序已退出"; ls -t /var/mobile/Library/Logs/CrashReporter | head -2; break; }; done
    [ -f /tmp/aicoc-drive/out ] && cat /tmp/aicoc-drive/out || { echo "没有执行完，停在："; tail -40 /tmp/aicoc-drive/trace; }'
  $S 'cd /tmp/aicoc-drive && tar cf - *.png 2>/dev/null' | tar xf - -C $D 2>/dev/null;;
esac
