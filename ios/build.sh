#!/bin/bash
# 编译 iOS 版。用法：build.sh app（界面程序）| drive（带界面测试工具）| spec（跨端用例）| live（存储、会话与联网测试）
# 工具链放在 .tools/ios：clang、iPhoneOS SDK、mbedTLS 和手机导出的系统符号表。
set -e
ROOT=$(cd "$(dirname "$0")" && pwd); export T=$ROOT/../.tools/ios OUT=$ROOT/../.tools/ios/out
export M=$(cygpath -m $T/mbedtls/mbedtls-3.6.8) SDK=$(cygpath -m $T/sdks/repo/iPhoneOS9.3.sdk)
cd "$ROOT/src"; mkdir -p $OUT/obj
one() {
  o=$OUT/obj/$(basename "$1").o
  [ -f $o ] && [ -z "$(find . ../test -newer $o \( -name '*.h' -o -path "$1" \) | head -1)" ] && exit 0
  # clang 11 内联 test/live.m 时会崩溃，测试程序一律不内联
  case $1 in ../test/*) X=-fno-inline;; *) X=;; esac
  $T/llvm/bin/clang -target armv7-apple-ios6.0 -mcpu=cortex-a8 -isysroot $SDK -fobjc-arc -fobjc-arc-exceptions -fblocks $X -Os -Wall -Wunguarded-availability -Wno-deprecated-declarations \
    -Wno-objc-designated-initializers -Icore -Iui -I. -I$M/include -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_user.h"' -c "$1" -o $o.tmp && mv $o.tmp $o
}
export -f one
SRC=$(ls ./core/*.m); case $1 in app) SRC="$SRC $(ls ./ui/*.m)";; drive) SRC="$SRC $(ls ./ui/*.m) ../test/drive.m";; *) SRC="$SRC ../test/$1.m";; esac
echo $SRC | tr ' ' '\n' | xargs -P 8 -I{} bash -c 'one {}'
OBJ=$(for f in $SRC; do echo $OUT/obj/$(basename $f).o; done)
TLS=$(ls $OUT/tls/*.o | grep -v '/tls\.o$')
FW="-framework Foundation -framework CoreFoundation -framework CFNetwork -framework SystemConfiguration -framework Security -framework CoreGraphics"
case $1 in app|drive) FW="$FW -framework UIKit -framework QuartzCore -framework CoreText -framework MessageUI -framework AudioToolbox";; esac
PYTHONUTF8=1 python -X utf8 $ROOT/tools/ld_armv7.py -o $OUT/$1 -map $OUT/$1.map -syms $T/ios6-symbols.json -id com.aicoc.app -ent $ROOT/app/ent.plist $FW -l libobjc.A.dylib -l libSystem.B.dylib -l libz.1.dylib -l libsqlite3.dylib $OBJ $TLS
ls -la $OUT/$1
