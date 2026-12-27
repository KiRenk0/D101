# 6. 规则与工具

[目录](README.md) · 上一页：[一轮游戏的过程](05-turn.md) · 下一页：[模型接口](07-llm.md)

涉及的文件：[Dice.cs](../../windows/AiCoc.Core/Dice.cs)、[Rules.cs](../../windows/AiCoc.Core/Rules.cs)、[RpgRules.cs](../../windows/AiCoc.Core/Rpg/RpgRules.cs)、[Actions.cs](../../windows/AiCoc.Core/Engine/Actions.cs)、[Actions.Rpg.cs](../../windows/AiCoc.Core/Engine/Actions.Rpg.cs)、[shared/data](../../shared/data)

## 三层分工

```mermaid
flowchart LR
    AI["AI 的工具调用"] --> Run["Actions.Run<br/>检查参数 · 写事件"]
    KP["真人 KP 的表单"] --> Run
    PC["玩家点技能"] --> Run
    Run --> R["Rules / RpgRules<br/>只计算，不改状态"]
    R --> D["Dice<br/>掷骰"]
```

- **`Dice`**：解析 `2D6+1` 这样的式子并掷骰。默认使用系统的加密级随机数；测试时可以注入固定的点数。一次最多 100 颗、每颗最多 1000 面。
- **`Rules`、`RpgRules`**：纯计算。给定点数和数值，返回判定结果。
- **`Actions`**：检查参数，请玩家确认，调用规则，再把结果写成事件。

## 四套规则

| 规则 | 检定方式 | 程序负责的重点 |
|---|---|---|
| COC7 | 百分骰，不高于目标值成功 | 奖惩骰、对抗、孤注一掷、花费幸运、理智与疯狂、重伤、成长 |
| D&D 5e | D20 加值，达到难度成功 | 优势劣势、护甲等级、重击、死亡豁免、长短休、资源、升级 |
| 赛博朋克 RED | 属性 + 技能 + 1D10，**高于**难度成功 | 掷 10 加掷、掷 1 减掷、护甲磨损、重创、死亡豁免 |
| 通用规则 | 由规则书决定，掷高或掷低 | 按给定的骰子和目标值判定，管理生命与资源 |

规则在开局时选定，之后不能更换。

容易弄错的细节：

- D&D 重击时翻倍的是**骰子**，固定加值不翻倍。
- 赛博朋克的总值**等于**难度算失败；伤害骰里有两枚以上的 6 时为重创，额外加 5 点伤害。
- COC 用了奖励骰或花费幸运才成功的检定，不计入幕后成长。

## AI 能用的工具

工具的名称、说明和参数写在 [tools.json](../../shared/data/tools.json)（COC）、[tools-rpg.json](../../shared/data/tools-rpg.json)（其他规则）和 [tool-rules.json](../../shared/data/tool-rules.json)（查规则书）里。

| 工具 | 作用 | COC | D&D | 赛博朋克 | 通用 |
|---|---|:-:|:-:|:-:|:-:|
| `request_check` | 请一名角色检定 | ✓ | ✓ | ✓ | ✓ |
| `npc_check` | 为 NPC 检定 | ✓ | ✓ | ✓ | ✓ |
| `opposed_check` | 角色与 NPC 对抗 | ✓ | ✓ | ✓ | |
| `attack`、`npc_attack` | 攻击，一次算完命中和伤害（COC7 含 `DB`、贯穿、弹药、故障、连发；`npc_attack` 用于 D&D 与赛博朋克） | ✓（无 `npc_attack`） | ✓ | ✓ | |
| `apply_damage` | 对角色造成伤害 | ✓ | ✓ | ✓ | ✓ |
| `update_status` | 治疗，增减物品、资源和状态 | ✓ | ✓ | ✓ | ✓ |
| `move_item` | 使用、转交、装备物品，存取公共物品，放进容器 | ✓ | ✓ | ✓ | ✓ |
| `draw_map`、`switch_map` | 画一张地图并展开，切换或收起 | ✓ | ✓ | ✓ | ✓ |
| `move_token` | 放置、移动、隐藏或移除棋子 | ✓ | ✓ | ✓ | ✓ |
| `map_area`、`map_door`、`reveal_map` | 查范围里有谁，开关门，揭开迷雾 | ✓ | ✓ | ✓ | ✓ |
| `clock` | 新建、推进、修改或移除进度钟 | ✓ | ✓ | ✓ | ✓ |
| `san_check` | 理智检定 | ✓ | | | |
| `new_day` | 新的一天，重置当日理智损失 | ✓ | | | |
| `death_save` | 死亡豁免 | | ✓ | ✓ | |
| `rest` | 休息与恢复 | | ✓ | ✓ | ✓ |
| `roll_dice` | 掷任意骰子 | ✓ | ✓ | ✓ | ✓ |
| `combat` | 开始、推进、结束战斗轮 | ✓ | ✓ | ✓ | ✓ |
| `give_clue` | 记入线索板 | ✓ | ✓ | ✓ | ✓ |
| `set_scene` | 切换场景 | ✓ | ✓ | ✓ | ✓ |
| `whisper` | 只告诉某些角色 | ✓ | ✓ | ✓ | ✓ |
| `lookup_module` | 查模组 | ✓ | ✓ | ✓ | ✓ |
| `lookup_lore` | 查故事书 | ✓ | ✓ | ✓ | ✓ |

COC 共 23 个，D&D 和赛博朋克各 24 个，通用规则 20 个。这一局选了规则书时，再加一个 `lookup_rules`；当前地图有底图时，再加一个 `look_map`，可以带着问题看一次图；桌上放了随机表或牌堆时，再加一个 `draw_table`，只能指定抽哪张表，不能指定结果。

### 敌人的生命与限时状态

开战时可通过 `combat start` 登记敌人的 `hp` 与 `armor`/`ac`/`sp`/`head_sp`（`add` 可增援，`update` 可修正）。`attack` 与 `apply_damage` 会自动扣减敌人生命并处理赛博朋克护甲磨损。对非 KP 视角，敌人的精确数字会被过滤，只显示“未受伤 / 轻伤 / 重伤 / 濒死 / 已倒下”。

COC7 的 AI 主持在 `combat start` 或 `combat add` 中需要为每名敌人填写 `hp`。如果 `attack` 的目标没有登记生命，程序会在掷骰和消耗弹药之前返回错误，让模型先核对敌人或补充登记。装填弹药和真人 KP 的手动操作不受此限制。

状态可带轮数（`condition_rounds` 或 `名称:轮数`）；COC7 疯狂发作也会由原创症状表掷出症状与持续轮数。`combat next` 跨轮时会自动倒数全部角色与敌人的限时状态，到期后解除并提醒 KP。

### 物品

- `add_items`、`remove_items` 能识别“绷带×2”。移除时不写数量，表示全部移除；没有这件物品时会报错，不会假装成功。
- `move_item` 里消耗品默认用掉一份，其他物品只留下记录。
- 物品的分类和重量没有填写时，按 [items.json](../../shared/data/items.json) 里的名称估计。D&D 的重量取自 SRD 5.1，负重上限为力量 × 15 磅。
- 超重只写进提示词和界面，不自动改数值。

### 战棋地图

涉及的文件：[Battle](../../windows/AiCoc.Core/Battle)、[Actions.Map.cs](../../windows/AiCoc.Core/Engine/Actions.Map.cs)

- 格子写作 `C5`：列用字母，行用数字，左上角是 `A1`。最大 60×60。
- 墙、门、窗在格子的边上，只记上边（`n`）和左边（`w`）。地形有地面、难走、障碍（挡路不挡视线）和实心。
- 斜走算一格，难走的格子算两格，不能斜着擦过墙角。视线从格子中心连到中心。
- 全部用整数计算，保证各端结果相同，由 `shared/spec/map.json` 检查。

| 规则 | 每格 | 每轮移动 |
|---|---|---|
| COC7 | 2 码 | MOV × 5 码（取自第三方资料，没有对照正式规则书） |
| D&D 5e | 5 尺 | 种族速度，默认 30 尺 |
| 赛博朋克 RED | 2 米 | 移动 × 2 米 |
| 通用规则 | 1 格 | 不限 |

移动力只在战斗中限制，换了回合重新计算。KP 可以加 `force` 越过限制，也可以给某个棋子单独设速度。攻击结果后面会附上距离和视线是否被挡，命中与否仍按规则判定。

AI 用房间、门和标注描述地图，由 `MapPlan` 检查越界、重叠和走不到的房间，写错时把原因退回去让它改。读图时先由界面在图上叠好坐标网格，模型的回答按草稿处理，写错的内容逐项跳过，由用户核对。

## 角色创建

- COC：`Chargen` 处理掷骰或购点、年龄修正、职业与兴趣点数。
- D&D、赛博朋克：`RpgChargen` 负责推荐配置、检查点数和升级。
- AI 车卡：模型负责人物设定和分配。COC 的属性由程序掷；D&D 和赛博朋克的属性由模型按固定点数分配，再由程序检查。分配不合规则时先让模型改正，仍不行就由程序按它的意图调整，并在结果里说明。

职业、技能和装备表在 [rules.json](../../shared/data/rules.json) 与 [systems.json](../../shared/data/systems.json)。

## 怎样改一条规则

1. 先在 `shared/spec` 里改或加用例，写明输入、点数和期望结果。
2. 改 Windows 和 Android 的实现（iOS 6 已独立至 `iOS_classic` 分支，默认不同步）。
3. 跑各端的核心测试。

具体做法见[测试](13-testing.md)。只改工具说明或提示词时，改 `shared/data` 就行，不用动代码。
