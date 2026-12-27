# 10. 局域网联机

[目录](README.md) · 上一页：[存储、备份与结团](09-storage.md) · 下一页：[界面](11-ui.md)

涉及的文件：[Protocol.cs](../../windows/AiCoc.Core/Net/Protocol.cs)、[RoomHost.cs](../../windows/AiCoc.Core/Net/RoomHost.cs)、[RoomServer.cs](../../windows/AiCoc.Core/Net/RoomServer.cs)、[RoomGuest.cs](../../windows/AiCoc.Core/Net/RoomGuest.cs)、[Discovery.cs](../../windows/AiCoc.Core/Net/Discovery.cs)（Android 端对应 `android/core/.../net/` 下的同名文件）

## 基本方式

Windows 电脑和 Android 手机都可以当房主，其他设备通过局域网 WebSocket 加入，默认端口 38917。游戏只在房主的设备上运行：模型由房主调用，骰子由房主掷，存档也在房主那里。加入者只发送操作、接收结果。

- Android 端通过纯 JDK 8 实现的 RFC 6455 `RoomServer` 提供 WebSocket 服务（不引入额外网络依赖），房间开启期间复用 `GenerateService` 前台服务保活，避免切到后台断开。
- **连接不加密**，所以只适合可信的网络，不要映射到公网。异地联机可以用 Tailscale 之类的组网工具。

## 加入的过程

```mermaid
sequenceDiagram
    participant G as 加入者
    participant H as 房主
    G->>H: join（房间码、称呼、协议版本）
    alt 房间码错误
        H-->>G: denied
    else 第一次加入
        H-->>G: wait
        Note over H: 房主点“同意”
        H-->>G: lobby（空座位）
        alt 选择入座
            G->>H: seat（座位、角色卡）
            H-->>G: welcome（凭证、座位、可见的日志、ready）
        else 旁观
            G->>H: spectate
            H-->>G: welcome（seatId=spectator、公开日志）
        end
    else 带着凭证重连
        H-->>G: welcome（只补发缺少的部分）
    end
    loop 游戏进行中
        G->>H: say / check / roll / push / item / token / point / wall / safety / ballot / ready / advance<br/>hold / invite / ruling / ponder / share / memory / talk / base
        H-->>G: events / draft / busy / ready / held / gate / timer / ballots / ideas
    end
```

- 房间码是 6 位数字。同一地址输错 8 次后，不再接受它的连接。
- 入座或旁观后得到一张凭证，断线重连时不需要再次审批。房主“收回座位”会让对应座位的凭证失效。
- 二维码里是一个链接：`aicoc://join?host=…&port=…&code=…`。

## 局域网自动发现

房间开启时同时启动 `RoomBeacon`（UDP 默认端口 `38918`，每 1.5 秒广播一次）；加入页启动 `RoomScanner` 监听并列出附近房间（6 秒未收到心跳自动移除）。

广播报文只包含应用标识（`d101`）、协议版本、标题、规则、端口、已入座人数与空位数，**绝不包含房间码**。扫描器以收到数据包时的源 IP 地址作为房主地址，不信任报文里自报的主机名。

## 旁观模式

- 大厅中选择“旁观（不占座位）”会发送 `spectate`，房主为其分配保留座位 ID `spectator`（不占用空位、不计入 `seatedCount`、不视为在线玩家）。
- `GameLog.ForDevice` / `logForDevice` 仅向 `spectator` 发送 `Visibility.Public` 的事件，去掉前情摘要、助理对话、私密线索与手书，并隐藏所有角色卡私密字段及敌人精确数值。
- `RoomHost` 会拒绝来自旁观者的操作（`say`、`check`、`roll`、`push`、`ready`、`advance`、`gate`），返回 `ErrorMsg("旁观者只能观看，不能操作")`。唯一的例外是安全牌：旁观者可以按“暂停”“淡化”“跳过”，但不能点“继续”。

## “我说完了”（准备机制）

- 当 AI KP 主持且桌上有至少 2 名真人调查员（联机时只计入当前在线的远程座位，避免掉线卡住整桌）时，每人可通过 `ready` 表态：说完了（`done`）、这轮让过（`pass`）、还要补充（`more`）。前两种都算准备好了。
- 房主通过 `ReadyStateMsg`（`"t":"ready"`）广播各座位的表态，并在 `WelcomeMsg.ready` 中下发给新加入或重连的设备。
- 所有应准备的人均已标记时，AI KP 自动推进并清空准备状态；房主也可随时点“KP 继续（跳过等待）”强制推进并清空。
- 某位远程玩家掉线时仅将其从准备列表中移除，不会自动触发推进。

## 消息

| 加入者发出 | 含义 | 房主发出 | 含义 |
|---|---|---|---|
| `join` | 请求加入或重连 | `wait`、`denied` | 等待审批、被拒绝 |
| `seat`、`spectate` | 选择座位和角色、旁观 | `lobby` | 可选的座位 |
| `say` | 发言 | `welcome` | 入座成功，附带日志与 `ready` |
| `check`、`roll`、`push` | 检定、掷骰、孤注一掷 | `events` | 新事件 |
| `ready` | 切换“我说完了”状态 | `ready` | 当前已准备的座位列表 |
| `item`、`token`、`point` | 整理物品、移动棋子、指一下地图 | `point` | 有人指了某个格子 |
| `wall` | 改动线索墙 | `timer` | 倒计时的剩余秒数，0 为停止 |
| `safety`、`ballot` | 按安全牌、投票 | `ballots` | 已投几人、共几人 |
| `advance` | 请 KP 继续 | `draft`、`busy` | 正在生成的文字、是否忙碌 |
| `gate` | 回答“是否掷骰、是否花幸运” | `gate`、`gateDone` | 请求确认、确认已结束 |
| | | `error` | 操作失败的原因 |

## 四个分工

- **`RoomServer`** 只管收发数据，不理解游戏内容。Windows 用 `TcpListener`，Android 用纯 JDK 8 `ServerSocket` 实现 RFC 6455。最多 16 个连接，单条消息最大 4 MB。
- **`RoomHost`** 负责验证身份、安排座位/旁观、处理准备状态，并按可见范围分发日志。
- **`RoomGuest`** 负责连接、断线重连和保存收到的内容。重连的间隔逐渐拉长，最多 10 秒。
- **`RoomBeacon` / `RoomScanner`** 负责局域网 UDP 房间广播与自动发现。

## 断线时

- 等着这个人掷骰的，由程序自动掷；问要不要花幸运的，按“不花”处理。准备标记会被移除但不会自动推进。整桌不会停下来等。
- 重连时告诉房主自己收到第几条，房主只补发后面的，正在等待的确认与准备列表也会重新发送。
- 掉线期间的操作不会排队，软件会直接提示连接已断开。

## 隐私

发给加入者或旁观者的日志只经过 `GameLog.ForDevice` / `logForDevice`：看不到的事件不会发送，队友卡片里的私密字段会被去掉。规则书正文和模组也不会发给加入者。

加入者整理物品时只能动自己的背包和公共物品。凭空添加、改名和改数量不在允许的操作里，房主会拒绝或忽略。

移动棋子时，房主会重新检查路线、移动力和是否轮到他，加入者只能动自己的棋子。地图只发送过滤后的版本，见[事件与可见范围](04-events.md#地图的两个版本)。

改动线索墙时，房主按座位核对，加入者只能动自己看得见的卡。安全牌只有消息本身，房主不记录也不转发是谁按的。

加入者带来的角色卡会完整发给房主，因为房主要用它来判定。

## 修改协议

所有客户端必须用相同的协议版本，目前是 **14**（0.8 起支持 `handout` 图片手书；0.9 起支持 `spectate` 旁观、`ready` 准备与 `WelcomeMsg.ready`；0.11 起支持 `item` 整理物品和 `stash` 公共物品；0.12 起支持 `map` 地图、`token` 移动棋子和 `point` 指一下；0.13 起支持桌面工具的五种事件，以及 `wall`、`safety`、`ballot`、`timer`、`ballots`；0.14–0.20 起依次支持插话与表态、裁定与代为请求灵感、纸条与分头行动、共同回忆、后果与口碑、物件与配合、行程与据点）。改动消息格式时：

1. 同步修改各端的消息定义。
2. 提高版本号：`GuestMsg.Version`、`PROTOCOL_VERSION`、`roomProtocolVersion`。
3. 在发布说明里提醒大家一起更新。
