# 3. 架构总览

[目录](README.md) · 上一页：[开发环境](02-setup.md) · 下一页：[事件日志与可见范围](04-events.md)

## 分层

每个客户端都分成界面和核心两层。核心不知道界面的存在，可以单独测试。

```mermaid
flowchart TB
    UI["界面<br/>WPF / Compose / UIKit"]
    subgraph Core["核心（每端各写一份）"]
        Table["Table 一桌游戏<br/>HostTable · GuestTable"]
        Session["Session 回合流程"]
        Prompts["Prompts 组装提示词"]
        Actions["Actions 执行动作"]
        Rules["Dice · Rules · RpgRules<br/>骰子与规则"]
        Events["GameLog 事件与状态"]
        Library["Library 资料与检索"]
        Llm["LlmClient 模型接口"]
        Net["RoomHost · RoomGuest 联机"]
        Store["Store 存储"]
    end
    Data["shared/data<br/>规则表 · 提示词 · 工具定义"]

    UI --> Table
    Table --> Session
    Table --> Net
    Table --> Store
    Session --> Prompts
    Session --> Actions
    Session --> Llm
    Prompts --> Library
    Actions --> Rules
    Actions --> Events
    Rules --> Data
    Prompts --> Data
```

## 四个关键决定

### 一局游戏就是一份日志

程序不直接保存“当前生命值是多少”，而是保存发生过的每件事，再从头推算出现在的状态。撤回、断线补发、按人过滤都因此变得简单。详见[事件日志与可见范围](04-events.md)。

### 规则只有一个入口

不管是 AI 调用工具、真人 KP 点表单，还是玩家点技能检定，最后都进入同一个 `Actions`。因此 AI 主持和真人主持的规则完全一样，不会出现两套算法。详见[规则与工具](06-rules.md)。

### 界面只认“一桌游戏”

跑团界面面对的是抽象的 `Table`：

- `HostTable`：游戏在本机进行，由它调用模型、写存档，也可以开房间。
- `GuestTable`：加入了别人的房间，操作都发给房主，自己只显示收到的内容。

界面不必关心是哪一种，单机和联机用的是同一个页面。

### 数据共用，代码各写

`main` 分支维护 Windows、Android 和 iOS 16+ 三端（iOS 6 已独立至 `iOS_classic` 分支，后续改动默认不同步）。各端语言不同，没有共用的核心代码。为了不走样：

- 规则表、提示词、工具定义和示例放在 `shared/data`，改一次各端都生效。
- 同一组输入在各端必须得到同样的结果，由 `shared/spec` 里的 2124 条用例检查。
- 各端的文件和类型尽量同名，方便对照。

## 三端对照

| 职责 | Windows<br/>`windows/AiCoc.Core` | Android<br/>`android/core/…/com/aicoc/core` | iOS（`iOS_classic` 分支）<br/>`ios/src/core` |
|---|---|---|---|
| 骰子、COC 规则、角色 | `Dice` `Rules` `Skills` `Character` `Chargen` | 同名 | `Coc` |
| 其他规则 | `Rpg/` | `rpg/` | `Rpg` |
| 事件与状态 | `Events` | `Events` | `Events` |
| 回合流程 | `Engine/Session` | `engine/Session` | `Session` |
| 执行动作 | `Engine/Actions` `Actions.Rpg` `Actions.Items` `Actions.Map` `Actions.Desk` | `engine/Actions` `RpgActions` `ItemActions` `MapActions` `DeskActions` | `Actions` |
| 背包 | `Backpack` | `Backpack` | 没有 |
| 战棋地图 | `Battle/` | `battle/` | 没有 |
| 桌面工具 | `Desk/` | `desk/` | 没有 |
| 提示词 | `Engine/Prompts` | `engine/Prompts` | `Prompts` |
| 资料与规则书 | `Engine/Library` `RuleBook` `Retrieval` | `engine/Library` `RuleBook` `Retrieval` | `RuleBook` `Coc` |
| AI 车卡与整理 | `Engine/AiLibrary*` | `engine/AiLibrary` `RpgLibrary` | `Ai` |
| 模型接口 | `Llm/` | `llm/` | `Llm` `Http` |
| 导入 | `Import/` `Rpg/RpgText` | `importer/` | `Import` `Pdf` `Files` |
| 存储与备份 | `Data/` | `data/` | `Store` |
| 联机 | `Net/`（房主和加入者） | `net/`（只有加入者） | `Room`（只有加入者） |
| 检查更新 | `Net/Updater` | `net/Updater` | `Update` |
| 一桌游戏 | `Play/Tables` | `play/Tables` | `Table` |

本 wiki 主要引用 Windows 端的代码，另外两端按上表找对应文件即可。iOS 16+ 版在 `ios/D101Core/Sources/D101Core`，文件名与 Android 端基本相同。

## 报错方式

核心遇到用户能理解的问题时，抛出 `CocException`（iOS 上是 `CocError`），例如“这个座位已经有人了”。

这段文字有两个去处：真人操作时直接显示在界面上；AI 调用工具时作为错误返回给模型，让它自己改正。所以要写成**人看得懂、也说得清怎么改**的话。
