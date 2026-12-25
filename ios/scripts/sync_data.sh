#!/bin/bash
# 把仓库根 shared/data 同步进 D101Core Swift Package 的 Resources/data 目录。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DST="$ROOT/ios/D101Core/Sources/D101Core/Resources/data"
rm -rf "$DST"
mkdir -p "$DST"
cp "$ROOT/shared/data/"* "$DST/"
echo "已同步 $(ls -1 "$DST" | wc -l | tr -d ' ') 个数据文件到 $DST"
