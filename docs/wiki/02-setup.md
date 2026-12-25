# 2. 开发环境

[目录](README.md) · 上一页：[项目概览](01-overview.md) · 下一页：[架构总览](03-architecture.md)

涉及的文件：[scripts/env.sh](../../scripts/env.sh)、[scripts/gradle.sh](../../scripts/gradle.sh)、[scripts/robolectric.sh](../../scripts/robolectric.sh)

脚本都为 **Windows 的 Git Bash** 编写，用到了 `cygpath`。下面的命令都从仓库根目录运行。

## 需要准备什么

| 要做的事 | 需要 |
|---|---|
| 编译 Windows 端 | .NET 10 SDK |
| 编译 Android 端 | JDK 21、Android SDK 37.1 |
| 打包 Windows 安装版 | NSIS，放在 `.tools/nsis/`；还需要 Python |
| 打包 Android 正式版 | 自己的签名，写在 `.tools/keys/keystore.properties` |
| 编译 iOS 版 | 见 [iOS 6 版](12-ios.md)（源码独立在 `iOS_classic` 分支，准备工作较多） |

`.tools/` 是本机的工具和缓存目录，不进版本库。脚本会优先用里面的 SDK，没有时用系统安装的：

- `.tools/dotnet`：.NET SDK。
- `.tools/android-sdk`：Android SDK。没有时用环境变量 `ANDROID_HOME`。
- `.tools/local.sh`：只对本机有效的设置。例如：

```bash
export AICOC_JDK=D:/jdk-21
```

JDK 按 `AICOC_JDK`、`JAVA_HOME` 的顺序查找。

## 编译和运行

### Windows 端

```bash
source scripts/env.sh
dotnet run --project windows/AiCoc.App
```

先执行 `env.sh` 有两个作用：把临时文件和 NuGet 缓存放进 `.tools/`；把开发时的数据目录指到 `.tools/user-data`，不会碰到你平时使用的存档。

### Android 端

```bash
bash scripts/gradle.sh :app:assembleDebug
```

`gradle.sh` 会自己加载 `env.sh`。生成的安装包在 `android/app/build/outputs/apk/debug/`。

## 没有模型接口也能开发

核心测试和界面测试都用模拟的模型，不需要密钥，也不联网。只有想看真实效果时，才需要在软件的“设置”里添加接口。

## 编译上的约定

- Windows 端把警告当错误处理，有警告就编译不过。
- `android/core` 只能用 Java 8 就有的接口，由编译参数 `-Xjdk-release=1.8` 检查。这样能避免用到旧手机上没有的方法。
- Gradle 不留常驻进程，因为开发用的电脑内存紧张。每次启动会慢一些，属于正常现象。

编译出错时，先看[常见问题](15-troubleshooting.md)。
