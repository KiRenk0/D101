# 10. 局域网联机

[目录](README.md) · 上一页：[存储、备份与结团](09-storage.md) · 下一页：[界面](11-ui.md)

涉及的文件：[Protocol.cs](../../windows/AiCoc.Core/Net/Protocol.cs)、[RoomHost.cs](../../windows/AiCoc.Core/Net/RoomHost.cs)、[RoomServer.cs](../../windows/AiCoc.Core/Net/RoomServer.cs)、[RoomGuest.cs](../../windows/AiCoc.Core/Net/RoomGuest.cs)

## 基本方式

一台 Windows 电脑当房主，其他设备通过局域网 WebSocket 加入，默认端口 38917。游戏只在房主的电脑上进行：模型由房主调用，骰子由房主掷，存档也在房主那里。加入者只发送操作、接收结果。

**连接不加密**，所以只适合可信的网络，不要映射到公网。异地联机可以用 Tailscale 之类的组网工具。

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
        G->>H: seat（座位、角色卡）
        H-->>G: welcome（凭证、座位、可见的日志）
    else 带着凭证重连
        H-->>G: welcome（只补发缺少的部分）
    end
    loop 游戏进行中
        G->>H: say / check / roll / push / advance
        H-->>G: events / draft / busy / gate
    end
```

- 房间码是 6 位数字。同一地址输错 8 次后，不再接受它的连接。
- 入座后得到一张凭证，断线重连时不需要再次审批。房主“收回座位”会让凭证失效。
- 二维码里是一个链接：`aicoc://join?host=…&port=…&code=…`。

## 消息

| 加入者发出 | 含义 | 房主发出 | 含义 |
|---|---|---|---|
| `join` | 请求加入或重连 | `wait`、`denied` | 等待审批、被拒绝 |
| `seat` | 选择座位和角色 | `lobby` | 可选的座位 |
| `say` | 发言 | `welcome` | 入座成功，附带日志 |
| `check`、`roll`、`push` | 检定、掷骰、孤注一掷 | `events` | 新事件 |
| `advance` | 请 KP 继续 | `draft`、`busy` | 正在生成的文字、是否忙碌 |
| `gate` | 回答“是否掷骰、是否花幸运” | `gate`、`gateDone` | 请求确认、确认已结束 |
| | | `error` | 操作失败的原因 |

## 三个分工

- **`RoomServer`** 只管收发数据，不理解游戏内容。它直接用 `TcpListener` 实现，因为系统自带的 `HttpListener` 监听局域网地址需要管理员权限。最多 16 个连接，单条消息最大 4 MB。
- **`RoomHost`** 负责验证身份、安排座位，并按可见范围分发日志。
- **`RoomGuest`** 负责连接、断线重连和保存收到的内容。重连的间隔逐渐拉长，最多 10 秒。

## 断线时

- 等着这个人掷骰的，由程序自动掷；问要不要花幸运的，按“不花”处理。整桌不会停下来等。
- 重连时告诉房主自己收到第几条，房主只补发后面的，正在等待的确认也会重新发送。
- 掉线期间的操作不会排队，软件会直接提示连接已断开。

## 隐私

发给加入者的日志只经过 `GameLog.ForDevice`：看不到的事件不会发送，队友卡片里的私密字段会被去掉。规则书正文和模组也不会发给加入者。

加入者带来的角色卡会完整发给房主，因为房主要用它来判定。

## 修改协议

所有客户端必须用相同的协议版本，目前是 3（0.8 起支持 `handout` 图片手书）。改动消息格式时：

1. 同步修改三端的消息定义。
2. 提高三处版本号：`GuestMsg.Version`、`PROTOCOL_VERSION`、`ROOM_PROTOCOL`。
3. 在发布说明里提醒大家一起更新。
