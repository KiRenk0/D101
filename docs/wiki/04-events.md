# 4. 事件日志与可见范围

[目录](README.md) · 上一页：[架构总览](03-architecture.md) · 下一页：[一轮游戏的过程](05-turn.md)

涉及的文件：[Events.cs](../../windows/AiCoc.Core/Events.cs)、[Privacy.kt](../../android/core/src/main/kotlin/com/aicoc/core/net/Privacy.kt)

## 为什么用日志

一局游戏保存为两部分：开局时的座位，加上一份**只追加**的事件日志。当前的生命、场景、线索和战斗顺序，都由 `GameLog.Replay` 把日志从头推算一遍得到。

```mermaid
flowchart LR
    Seats["开局座位"] --> Replay["GameLog.Replay"]
    Log["事件日志<br/>1 2 3 4 5 …"] --> Live["Live<br/>去掉撤回的内容"] --> Replay
    Replay --> State["GameState<br/>生命 · 场景 · 线索 · 战斗"]
```

这样做的好处：

- **撤回很安全。** 撤回是追加一条 `retract`，写明从第几条起作废，旧记录仍然保留。
- **断线能补发。** 加入者说“我收到第 37 条”，房主从第 38 条开始发即可。
- **能按人过滤。** 先挑出某个人能看的事件，再推算状态，结果里自然没有秘密。

## 事件种类

每个事件都有编号 `Id`、序号 `Seq`、时间 `Ts`、发起座位 `By` 和可见范围 `Vis`。

| 类型 | 内容 |
|---|---|
| `message` | 说话、行动、叙述、NPC 对白、场外发言 |
| `roll` | 自由掷骰、伤害骰 |
| `check` | COC 的百分骰检定 |
| `test` | 其他规则的检定 |
| `san` | 理智检定 |
| `status` | 状态变化，只记录改动的字段 |
| `clue` | 发现线索 |
| `handout` | 图片手书（标题、说明、data URL 图片，支持公开/仅 KP/指定座位） |
| `scene` | 切换场景 |
| `combat` | 战斗轮次；内容为空表示战斗结束 |
| `summary` | 前情摘要，只给 KP |
| `assistant` | 真人 KP 与助理的问答，只给 KP |
| `seat` | 座位变化：加入、换卡、离开 |
| `retract` | 作废从某条起到这里的全部事件 |

## 谁能看到什么

`Visibility` 有三种取值：

| 取值 | JSON 写法 | 谁能看到 |
|---|---|---|
| 公开 | `"public"` | 所有人 |
| 仅 KP | `"kp"` | 只有 KP |
| 指定座位 | `{"seats": ["p1"]}` | KP 和列出的座位 |

KP 什么都能看到。过滤集中在几个地方：

- `GameLog.Visible`：挑出某个座位能看的事件。AI 队友的提示词用的就是它，所以队友不会“不小心”知道模组的秘密。
- `GameLog.ForDevice`：**发往其他设备的唯一出口。** 除了按座位过滤，还会去掉队友卡片里的私密字段（含弹药 `ammo`），过滤非目标座位的 `handout` 手书，并将战斗中敌人的精确生命与护甲（`hp`、`hpMax`、`armor`、`headArmor`）隐藏，只保留伤势等级（`injury`）和公开状态。
- `CombatEvent.note`：可用于记录敌人受伤伤势、增援加入或状态更新的公共摘要，避免向玩家泄露具体数字。
- `Seat.PublicFor`：决定队友能看到一张角色卡的哪些内容。技能、物品、背景和结算记录都不会给别人。

真人 KP 的助理正在生成的文字标为私密，也不会广播给联机玩家。

## 改动时要注意

- 状态变化一定要写成事件。直接修改 `GameState` 的话，下次重放就丢了，联机玩家也收不到。
- 新增事件或字段前，先想清楚谁能看到。新的私密字段要同时加进 `PublicFor` 和 Kotlin 对应位置（iOS 6 已独立至 `iOS_classic` 分支，默认不同步）。
- 字段只能增加，而且必须可选。旧存档里没有新字段，也要能打开。
- 重放的结果由 `shared/spec/events.json` 检查。
