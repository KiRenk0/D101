# 下载 Android 界面测试要用的运行库到 .tools：bash scripts/robolectric.sh [版本…]
source "$(dirname "$0")/env.sh"
[ $# -gt 0 ] || set -- 15-robolectric-14663667-2-i7
D="$(cd "$(dirname "$0")/.." && pwd)/.tools/robolectric"; mkdir -p "$D"; cd "$D"
B=https://repo1.maven.org/maven2/org/robolectric
get() { [ -s "$2" ] && echo "已有 $2" && return; curl -fsS -m 900 -o "$2.part" "$1/$2" && [ "$(sha1sum < "$2.part" | cut -c1-40)" = "$(curl -fsS "$1/$2.sha1" | cut -c1-40)" ] && mv "$2.part" "$2" && echo "已下载 $2"; }
for v in "$@"; do get $B/android-all-instrumented/$v android-all-instrumented-$v.jar; done
