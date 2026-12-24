# AI跑团桌 使用说明

用自己的大模型接口跑团。支持《克苏鲁的呼唤》第七版（COC7）、《龙与地下城》第五版（D&D 5e）、《赛博朋克 RED》，以及可以自己定义的“通用规则”。Windows 和 Android 各有一个原生软件，存档可以互相导入。

## 安装

到 [Releases](https://github.com/KiRenk0/AIcoc/releases/latest) 下载：

| 文件 | 说明 |
|---|---|
| `AIcoc-…-win-setup.exe` | Windows 安装版。双击安装，可以选择安装位置 |
| `AIcoc-…-win-portable.zip` | Windows 便携版。解压整个文件夹，运行里面的 `AiCoc.exe` |
| `AIcoc-…-android.apk` | 传到手机上安装，需要 Android 8.0 或更高版本 |

- Windows 需要 64 位的 Windows 10 或 11，不用另装 .NET。
- 软件没有购买代码签名证书，Windows 首次运行可能提示“已保护你的电脑”。点“更多信息”，再点“仍要运行”。
- Windows 端的角色卡和存档都在程序所在位置的 `data` 文件夹里。不想占用 C 盘，就把软件装到或解压到其他盘。
- 升级时直接安装新版即可，数据会保留。便携版请把旧的 `data` 文件夹移到新版里。

## 第一次使用

1. **接入模型**：打开“设置”，添加 LLM 接口。选服务商（DeepSeek、通义千问、Kimi、智谱、硅基流动、OpenRouter、OpenAI、Anthropic、Gemini、Ollama、LM Studio 或自定义），粘贴 API 密钥，点“获取模型列表”选择模型，再点“测试连接”。
2. **准备角色卡**：在“角色卡”里让 AI 车卡、手动车卡或导入文件。
3. **准备模组（可选）**：在“资料库”里导入。没有模组时由 AI 即兴创作。
4. **新开一局**：选择规则，再选择当玩家还是当 KP，空缺的位置交给 AI。

想先试玩，可以在“跑团”或“资料库”页载入示例。COC7、D&D 5e、赛博朋克 RED 各有一个短模组和两张角色卡。

测试时如果提示模型不会使用工具，可以在接口的高级选项里把“工具调用方式”改成“文字指令”，或换一个更强的模型。

### 思考开关与思考强度

添加或编辑接口时，可以选择模型是否先思考再回答：

- **跟随模型**：不发送思考参数，由服务商决定。
- **开启 / 关闭**：明确要求模型思考或不思考。
- **思考强度**：开启后可选，强度越高通常越慢，也越费 token。

各家接口支持的档位不同，软件会换算成对应的参数。如果开启后“测试连接”报错，说明这个模型不接受该设置，改回“跟随模型”即可。

## 规则

| 规则 | 程序负责的内容 |
|---|---|
| COC7 | 百分骰检定、奖惩骰、对抗、孤注一掷、花费幸运、理智与疯狂、伤害、幕后成长 |
| D&D 5e | D20 检定、优势劣势、豁免、攻击与重击、伤害、死亡豁免、长短休、法术位等资源、升级 |
| 赛博朋克 RED | 属性 + 技能 + 1D10、花费幸运、攻击、护甲磨损、重伤与重创、死亡豁免 |
| 通用规则 | 自定属性、技能、资源和检定骰，可以“掷高”或“掷低于数值” |

- 角色卡、存档和模组都标有所属规则，开局时只列出能用的。升级前的内容都算 COC7，不受影响。
- 每次新开一局时选规则，开局后不能更换。
- D&D 的法术、专长和职业能力，以及赛博朋克的义体，请写进角色卡的能力栏，由主持人判断效果；次数和人性等数值记在“资源”里，由程序扣减。
- 玩其他规则时选“通用规则”，再选用一本自己的规则书；没有规则书时，在“给 AI 的额外要求”里写明怎样检定、怎样算成功、怎样受伤和恢复。
- 升级（D&D）：打开角色卡，点“升一级”。

### 导入自己的规则书

1. 打开“资料库 → 规则书”，点“导入规则书”。支持 txt、md、docx、文字版 pdf，以及规则包 json。
2. 打开这本规则书，点“用 AI 整理”，由模型读出检定骰、目标值、属性、技能和资源；也可以自己填写。请对照原书核对后再保存。
3. 新开一局，规则选“通用规则”，勾选这本规则书。

- 要点用来建角色卡和决定默认的检定方式；正文给 AI 主持查阅。书短时全文交给 AI，书很长时 AI 先看要点和目录，需要时再查具体条文。
- 不填要点也能用，只是检定方式要由 AI 或你临时指定。
- COC7、D&D 5e 和赛博朋克 RED 也可以附加规则书，例如房规或扩展。骰子算法仍按内置规则，规则书只补充裁定。
- “给 AI 的额外要求”和规则书冲突时，以额外要求为准。
- 想看格式，可以在“规则书”页点“载入示例”，得到一本很短的《灯火轻规则》。

规则包是一个 json 文件，适合分享给别人或用其他工具生成。在规则书页点“导出规则包”可以得到现成的例子，格式如下：

```json
{
  "format": "aicoc-rules",
  "version": 1,
  "title": "灯火轻规则",
  "system": "custom",
  "sheet": {
    "dice": "2D6",
    "low": false,
    "target": 8,
    "hp": 12,
    "stats": { "体魄": 1, "身手": 1 },
    "skills": { "搏斗": 0, "潜行": 0 },
    "resources": [{ "name": "灯油", "max": 3, "rest": "long" }],
    "summary": "掷 2D6 加属性和技能，达到 8 成功。"
  },
  "text": "# 检定\n规则正文，用 # 开头的行分章节。"
}
```

| 字段 | 含义 |
|---|---|
| `format` | 必填，固定为 `aicoc-rules` |
| `title` | 书名，不写就用文件名 |
| `text`、`sheet` | 规则正文和规则要点，至少要有一项 |
| `system` | 适用规则：`custom`、`coc7`、`dnd5e` 或 `cpred`，可以不写 |
| `sheet.dice` | 检定骰，例如 `2D6`、`1D100` |
| `sheet.low` | `false` 为骰子加数值、达到目标即成功；`true` 为掷出不高于数值即成功 |
| `sheet.target` | 固定目标值，没有就不写 |
| `sheet.stats`、`sheet.skills` | 属性和技能，以及新角色的默认值 |
| `sheet.resources` | 可消耗的资源。`rest` 为恢复时机：`short` 短休、`long` 长休、`none` 不自动恢复 |

## 可以导入什么

| 内容 | 格式 |
|---|---|
| 角色卡 | Excel 半自动卡（`.xlsx`）、`.st` 文字、酒馆卡（PNG / JSON）、Word、文字版 PDF |
| 模组 | txt、md、docx、文字版 pdf |
| 故事书 | 世界书 JSON，或与模组相同的长文 |
| 规则书 | 与模组相同的长文，或规则包 json |
| 字体（手机） | ttf、otf、ttc |

- 导入角色卡时会猜测所属规则，猜错了可以在核对页改。Excel 半自动卡主要针对 COC7，其他规则的卡建议用“用 AI 重新整理”。
- 各家 Excel 卡的版式不同，导入后请核对一遍再保存。旧的 `.xls` 请先另存为 `.xlsx`。
- 扫描件或图片版 PDF 读不出文字，需要先转换。

## 外观与字体

“设置”里可以切换三套主题、明暗和界面大小，并分别选择两种字体：

- **界面字体**：按钮、标题、菜单和数值。
- **内容字体**：叙述、对白、线索、背景故事，以及模组和规则书正文。

Windows 端列出电脑上已安装的字体，可以搜索和预览；想用新的字体，先在 Windows 里安装，再重新打开软件。手机端可以选系统字体，也可以导入字体文件。字体里没有的字会自动用系统字体显示。字体设置只对本机有效，不会放进备份。

## 怎么玩

- **当玩家**：写下行动并发送，AI KP 会叙述并要求检定。检定由你点“掷骰”。COC7 检定失败时可以花费幸运或孤注一掷；也可以在“角色”页点技能主动检定。
- **当 KP**：直接叙述场景，用“主持”页发起检定、攻击、伤害和战斗，表单随规则变化。“助理”只有你能看到，可以查模组、问规则。
- **几个人共用一台设备**：开局时添加多名“本机玩家”，轮流操作。
- **结团**：点右上角的旗子，把状态写回角色卡，COC7 还会做幕后成长。

骰子、数值和规则判定都由程序执行，AI 不能自己编结果。AI 队友看不到模组里的秘密。

## 局域网联机

由 Windows 电脑做房主，手机或另一台 Windows 电脑加入。手机暂时不能当房主。

1. 房主进入一局游戏，点“开房”，再点“打开房间”。Windows 询问防火墙时选择允许。
2. 房主点“添加空位”。
3. 其他人点“加入房间”，扫描二维码，或填写房主屏幕上的地址和房间码。
4. 房主同意后，加入者选择座位和自己的角色卡。

联机双方都要用 0.3 或更新的版本。断线后会自动重连。只有房主需要配置模型。数据在局域网里不加密，请只在信任的网络使用，不要映射到公网。

## 备份与隐私

- “设置”里可以导出全部内容，在电脑和手机之间通用。导入时不会覆盖已有内容。
- API 密钥由系统加密保存在本机，不会出现在备份和联机数据里。换设备后需要重新填写。
- 对话、角色卡、模组和规则书中需要的部分会发送给你配置的模型服务商。联机时，规则书正文不会发给其他玩家。
- 卸载手机版会删除手机上的全部数据，请先导出备份。

## 目前不支持

扫描件文字识别、语音、战棋地图、公网服务器、iOS、手机当房主。

## 规则与版权

本项目的源码以 [MIT 许可证](LICENSE)发布。取自 SRD 5.1 的 D&D 内容除外，它仍按 CC-BY-4.0 授权，使用时请保留下面的署名。

本软件是个人制作的跑团辅助工具，只内置检定所需的数值、名称和自写说明，不收录任何规则书原文。

D&D 部分：This work includes material taken from the System Reference Document 5.1 (“SRD 5.1”) by Wizards of the Coast LLC and available at https://dnd.wizards.com/resources/systems-reference-document. The SRD 5.1 is licensed under the Creative Commons Attribution 4.0 International License available at https://creativecommons.org/licenses/by/4.0/legalcode.

《克苏鲁的呼唤》和《赛博朋克 RED》部分均为非官方支持，与 Chaosium Inc.、R. Talsorian Games 及其授权方无关，也未获其认可。完整规则请以正式出版的规则书为准。

---

## 给开发者

- `windows/`：C# / WPF（Fluent）。`android/`：Kotlin / Compose（Material 3）。
- `shared/data`：两端共用的规则数据、提示词和示例。`shared/spec`：两端都要通过的规则用例，改规则时先改这里。
- 脚本在 Windows 的 Git Bash 里运行。工具、缓存和临时文件都放在 `.tools/`，不进版本库。
- Windows 端需要 .NET 10 SDK：`dotnet build windows/AiCoc.App`，测试用 `dotnet test windows/AiCoc.Tests`。
- Android 端需要 JDK 21 和 Android SDK 37.1：`bash scripts/gradle.sh :app:assembleDebug`，核心测试用 `bash scripts/gradle.sh :core:test`。界面测试先运行 `bash scripts/robolectric.sh`，再运行 `bash scripts/gradle.sh :app:testDebugUnitTest`。
- JDK 位置用环境变量 `AICOC_JDK` 或 `JAVA_HOME` 指定，也可以写在 `.tools/local.sh` 里。
- 打包两端：`bash scripts/pack.sh`，产物在 `release/`。Windows 安装版需要把 NSIS 放在 `.tools/nsis/`；APK 需要自己的签名，写在 `.tools/keys/keystore.properties`（`storeFile`、`storePassword`、`keyAlias`、`keyPassword`）。

### 使用的开源组件

| 平台 | 组件与许可 |
|---|---|
| Windows | .NET、WPF-UI、QRCoder、Microsoft.Data.Sqlite（MIT）；PdfPig（Apache-2.0）；SQLite（公有领域）；安装程序用 NSIS 制作 |
| Android | AndroidX 与 Jetpack Compose、Kotlin 与 kotlinx 库、OkHttp、PdfBox-Android、ZXing Android Embedded（Apache-2.0）；SQLite（公有领域） |
