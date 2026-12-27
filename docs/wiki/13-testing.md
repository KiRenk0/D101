# 13. 测试

[目录](README.md) · 上一页：[iOS 6 版](12-ios.md) · 下一页：[打包与检查更新](14-release.md)

涉及的文件：[shared/spec](../../shared/spec)、[SpecTests.cs](../../windows/AiCoc.Tests/SpecTests.cs)、[SpecTest.kt](../../android/core/src/test/kotlin/com/aicoc/core/SpecTest.kt)（iOS 用例在 `iOS_classic` 分支）

## 怎样运行

| 目的 | 命令 |
|---|---|
| Windows 核心 | `source scripts/env.sh && dotnet test windows/AiCoc.Tests` |
| Android 核心 | `bash scripts/gradle.sh :core:test` |
| Android 界面 | 首次先运行 `bash scripts/robolectric.sh`，再运行 `bash scripts/gradle.sh :app:testDebugUnitTest` |
| Windows 界面 | 见下面的[界面测试](#界面测试) |
| iOS | 仅在 `iOS_classic` 分支，见 [iOS 6 版](12-ios.md#测试) |

所有自动测试都用模拟的模型接口，不需要密钥，也不访问真实的模型服务。

## 四类测试

| 类别 | 检查什么 |
|---|---|
| 跨端标准用例 | 同样的输入，三端得到同样的结果 |
| 核心测试 | 回合流程、工具、模型适配器、存储、备份、联机、检查更新 |
| 界面测试 | 从新建接口到跑完一轮的主要操作，并截图 |
| 联调 | 真实设备连接 `AiCoc.LanHost` 开的房间 |

## 跨端标准用例

`main` 分支的三端核心各写了一份，靠 `shared/spec` 里的同一组用例保证一致（iOS 6 已独立至 `iOS_classic` 分支，默认不同步）。目前共 2124 条：

| 文件 | 条数 | 内容 |
|---|--:|---|
| `rpg.json` | 650 | D&D、赛博朋克、通用规则和规则书 |
| `rules.json` | 568 | COC 判定、理智、伤害、成长 |
| `chargen.json` | 275 | COC 车卡 |
| `skills.json` | 133 | 技能名称 |
| `dice.json` | 78 | 骰子 |
| `character.json` | 73 | 角色状态、数值查找、结团 |
| `map.json` | 73 | 战棋地图：距离、寻路、视线、范围、画图检查 |
| `bag.json` | 64 | 背包：文字互换、增减、容器、负重、合并 |
| `thinking.json` | 59 | 思考参数 |
| `desk.json` | 57 | 桌面工具：随机表解析与抽取、可见范围、撤回时保留什么、安全边界 |
| `update.json` | 24 | 版本比较和发布说明 |
| `import.json` | 23 | 各种导入格式 |
| `retrieval.json` | 21 | 切块、分词、检索 |
| `events.json` | 18 | 事件重放与可见范围 |
| `ideas.json` | 8 | 行动灵感的解析 |

每条用例写明调用什么、输入什么、应该得到什么：

```json
{ "fn": "rollDice", "in": "3D6*5", "rolls": [[6, 6], [6, 6], [6, 1]],
  "out": { "expr": "3D6*5", "total": 65, "groups": [{ "count": 3, "sides": 6, "rolls": [6, 6, 1] }] } }
```

`rolls` 是事先定好的骰子，每一项是“面数、点数”。这样涉及随机的规则也能精确检查，还能发现掷错了骰子。

### 加一条用例

1. 在对应的 JSON 文件里添加。期望结果要**按规则手算**，不要直接复制程序的输出，否则查不出错误。
2. 用到新的 `fn` 时，在 `main` 两端的运行器里登记：`SpecTests.cs`、`SpecTest.kt`（`iOS_classic` 默认不同步）。
3. 先看着测试失败，再改代码让它通过。

### `rpg.json` 是生成的

不要手改这个文件。它的输入写在 [RpgCases.cs](../../windows/AiCoc.Tests/RpgCases.cs)，改完后用下面的命令重新生成：

```bash
source scripts/env.sh
AICOC_EXPORT_SPEC="$(cygpath -m "$PWD")" dotnet test windows/AiCoc.Tests --filter ExportsRpgCases
```

它的结果来自 Windows 端的代码，所以规则本身由 [RpgTests.cs](../../windows/AiCoc.Tests/RpgTests.cs) 按手算的结果另行检查。生成后请看一遍差异，确认只有预期的变化。

## 界面测试

**Windows**：程序在屏幕外打开真实窗口并自动操作，不抢焦点，也不动鼠标。参数是存放截图的文件夹：

```bash
source scripts/env.sh
dotnet run --project windows/AiCoc.UiTests -- "$(cygpath -w "$PWD/test-results/win")"
```

**Android**：用 Robolectric 在电脑上运行，不需要手机或模拟器。测试都在 [FlowTest.kt](../../android/app/src/test/kotlin/com/aicoc/app/FlowTest.kt)，截图在 `test-results/android`。

改了界面文字后，测试可能因为找不到按钮而失败，要一起修改。

## 跨端联机

[LanTest.kt](../../android/core/src/test/kotlin/com/aicoc/core/LanTest.kt) 用 Kotlin 的加入者连接 Windows 核心开的房间，核对两端的消息真的互通。平时跳过，要先开房：

```bash
source scripts/env.sh
dotnet run --project windows/AiCoc.LanHost -- .tools/tmp/lan 38990 38917   # 记下输出里的 code
AICOC_LAN=127.0.0.1:38917:房间码 bash scripts/gradle.sh :core:test --tests '*LanTest*'
```

每次要用新的数据目录，因为测试会占用唯一的空位。

## 自动测试发现不了的

- 模拟的模型总是很听话。提示词变差、真实模型不按要求调用工具，自动测试都看不出来。发布前最好用真实模型各跑一小段。
- 界面测试只检查操作能否完成，不判断好不好看，截图要人来看。
