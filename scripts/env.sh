# 在 Git Bash 里直接跑命令前先执行：source scripts/env.sh
# 把临时文件和各类缓存都放在项目的 .tools 里，不占用系统盘。
_t=$(cygpath -m "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)")/.tools
mkdir -p "$_t/tmp"
export TEMP="$_t/tmp" TMP="$_t/tmp" TMPDIR="$_t/tmp"
export GRADLE_USER_HOME="$_t/gradle"
export ANDROID_USER_HOME="$_t/android-user"
# .NET 与 NuGet：默认全在用户目录，逐项改过来。.tools/dotnet 里没有 SDK 时用系统安装的
if [ -d "$_t/dotnet" ]; then
  export DOTNET_ROOT="$_t/dotnet"
  export PATH="$(cygpath -u "$_t/dotnet"):$PATH"
fi
export DOTNET_CLI_HOME="$_t/dotnet-home"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_GENERATE_ASPNET_CERTIFICATE=false
export NUGET_PACKAGES="$_t/nuget/packages"
export NUGET_HTTP_CACHE_PATH="$_t/nuget/http"
export NUGET_PLUGINS_CACHE_PATH="$_t/nuget/plugins"
export NUGET_SCRATCH="$_t/nuget/scratch"
mkdir -p "$DOTNET_CLI_HOME" "$NUGET_PACKAGES" "$NUGET_HTTP_CACHE_PATH" "$NUGET_PLUGINS_CACHE_PATH" "$NUGET_SCRATCH"
# 开发和测试时，软件自身的数据也放在这里
export AICOC_USER_DATA="$_t/user-data"
# 只对本机有效的设置，例如 export AICOC_JDK=D:/jdk-21，不进版本库
[ -f "$_t/local.sh" ] && source "$_t/local.sh"
unset _t
