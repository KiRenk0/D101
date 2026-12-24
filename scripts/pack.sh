#!/bin/bash
# 打包两端：bash scripts/pack.sh [win|android]，不带参数则两端都打。产物在 release/
set -e
cd "$(dirname "$0")/.."; R=$(cygpath -m "$PWD"); source scripts/env.sh
V=$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' windows/AiCoc.App/AiCoc.App.csproj)
mkdir -p release
if [ "${1:-win}" = win ]; then
  S="$R/.tools/tmp/pack-$(date +%s)"; P="$S/D101"
  # 不做成单文件：单文件启动时会把组件解压到 C 盘
  dotnet publish windows/AiCoc.App -c Release -r win-x64 --self-contained -p:DebugType=none -p:PublishReadyToRun=true -o "$P" -v q --nologo
  cp README.md "$P/使用说明.md"
  # 卸载清单：文件逐个删除，空文件夹由深到浅删除
  (cd "$P"; find . -type f | sed 's#^\./##; s#/#\\#g; s#.*#Delete "$INSTDIR\\&"#'; find . -mindepth 1 -type d | sort -r | sed 's#^\./##; s#/#\\#g; s#.*#RMDir "$INSTDIR\\&"#') > "$S/files.txt"
  printf '\xEF\xBB\xBF' | cat - "$S/files.txt" > "$S/files.nsh"
  NSIS="$R/.tools/nsis/makensis.exe"
  (cd windows/installer; MSYS_NO_PATHCONV=1 "$NSIS" /V2 /INPUTCHARSET UTF8 "/DVERSION=$V" "/DSOURCE=$(cygpath -w "$P")" "/DFILES=$(cygpath -w "$S/files.nsh")" "/DOUTPUT=$(cygpath -w "$R/release")\\D101-$V-win-setup.exe" setup.nsi)
  python -X utf8 -c "import shutil,sys; shutil.make_archive(sys.argv[1],'zip',sys.argv[2],'D101')" "$R/release/D101-$V-win-portable" "$S"
fi
if [ "${1:-android}" = android ]; then
  bash scripts/gradle.sh :app:assembleRelease
  cp android/app/build/outputs/apk/release/app-release.apk "release/D101-$V-android.apk"
fi
ls -la release
