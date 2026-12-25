# 14. 打包与检查更新

[目录](README.md) · 上一页：[测试](13-testing.md) · 下一页：[常见问题](15-troubleshooting.md)

涉及的文件：[scripts/pack.sh](../../scripts/pack.sh)、[setup.nsi](../../windows/installer/setup.nsi)、[Updater.cs](../../windows/AiCoc.Core/Net/Updater.cs)

## 打包

```bash
bash scripts/pack.sh
```

加上 `win` 或 `android` 只打包一端。结果在 `release/`：

| 文件 | 内容 |
|---|---|
| `D101-<版本>-win-setup.exe` | Windows 安装版 |
| `D101-<版本>-win-portable.zip` | Windows 便携版 |
| `D101-<版本>-android.apk` | Android 安装包，需要自己的签名 |

iOS 不在这个脚本里，源码已独立至 `iOS_classic` 分支，见 [iOS 6 版](12-ios.md#编译)。

Windows 版自带 .NET，用户不用另装。它没有做成单个文件，因为那样启动时会把组件解压到 C 盘。

## 发布一个新版本

1. 修改版本号：
   - `windows/AiCoc.App/AiCoc.App.csproj` 的 `Version`
   - `android/app/build.gradle.kts` 的 `versionName` 和 `versionCode`（0.4.1 对应 401）
2. 运行两端的核心测试和界面测试。
3. 提交，然后打包。
4. 生成校验文件 `SHA256SUMS.txt`。`pack.sh` 不会生成它。
5. 建立 `v<版本>` 标签和 GitHub Release，上传安装包和校验文件。

发布说明里要有 `## 更新内容` 一节，软件里只显示这一节。

> Android 的签名必须一直用同一个。签名丢失后，用户无法覆盖升级，只能卸载重装。

## 软件怎样发现新版本

```mermaid
flowchart LR
    A["启动<br/>每天最多一次"] --> B["读取 GitHub<br/>最新 Release"]
    B --> C{"比当前新？"}
    C -->|否| D["什么也不显示"]
    C -->|是| E["首页提醒"]
    E --> F["用户点下载"]
    F --> G["下载并核对 SHA-256"]
    G --> H["Windows：静默安装后重新打开<br/>Android：交给系统安装"]
```

- 自动检查失败时不打扰用户，手动检查才会显示原因。
- 只从 GitHub 自己的域名下载，断线后接着下载。
- 没有校验值或校验不通过，就不会安装。
- 便携版需要用户自己解压替换。软件根据有没有卸载程序来区分安装版和便携版。

### 不能改的文件名

软件靠文件名的**结尾**识别平台：`-win-setup.exe`、`-win-portable.zip`、`-android.apk`。改了名字，旧版本就找不到更新。
