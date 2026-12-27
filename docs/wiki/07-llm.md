# 7. 模型接口

[目录](README.md) · 上一页：[规则与工具](06-rules.md) · 下一页：[资料、检索与导入](08-library.md)

涉及的文件：[LlmClient.cs](../../windows/AiCoc.Core/Llm/LlmClient.cs)、[Adapters.cs](../../windows/AiCoc.Core/Llm/Adapters.cs)、[Thinking.cs](../../windows/AiCoc.Core/Llm/Thinking.cs)、[Streaming.cs](../../windows/AiCoc.Core/Llm/Streaming.cs)、[presets.json](../../shared/data/presets.json)

## 结构

游戏部分只认识一种统一的请求 `ChatRequest` 和结果 `ChatResult`，各家接口的差别都由适配器处理。

```mermaid
flowchart LR
    S["Session"] -->|ChatRequest| C["LlmClient<br/>发送 · 重试 · 报错"]
    C --> T["Thinking<br/>思考参数"]
    C --> O["OpenAiAdapter<br/>DeepSeek、通义、Kimi、Ollama 等"]
    C --> A["AnthropicAdapter"]
    C --> G["GeminiAdapter"]
    O & A & G -->|流式文字与工具调用| C
    C -->|ChatResult| S
```

大多数服务商兼容 OpenAI 的写法，共用一个适配器。设置页里的 11 家预设来自 `presets.json`。

## 图片

`UserMessage` 可以带 `data:` 形式的图片，只有读地图时用到。三类接口写法不同：

| 接口 | 写法 |
|---|---|
| OpenAI 兼容 | `image_url`，内容是完整的 data URL |
| Anthropic | `image`，`source` 里分开写类型和 base64 |
| Gemini | `inlineData` |

没有图片时，OpenAI 兼容接口仍发纯文字，因为有些服务商不认识数组写法。读图用单独的用途 `vision`，没有设置时与 KP 用同一个模型。

## 模型不会用工具怎么办

有些模型不支持原生的工具调用。把接口的“工具调用方式”改成“文字指令”后，程序会：

1. 把工具说明写进提示词，要求模型在正文里输出 ` ```tool ` 代码块。
2. 由 `JsonTools` 从回复中取出工具调用。
3. 由 `ToolBlockFilter` 在流式显示时把代码块藏起来，玩家看不到。

设置页的“测试连接”会真的让模型调用一次掷骰工具，用来判断它会不会用。

## 出错与重试

| 情况 | 处理 |
|---|---|
| 限流、服务器错误、网络错误，且还没显示任何文字 | 自动重试 2 次，先等 1.5 秒，再等 3 秒；仍失败且配置了“备用接口”时自动切换并提示用户 |
| 已经开始显示文字 | 不重试，否则内容会重复 |
| 密钥错误、余额不足、模型名不存在 | 直接说明原因，不重试 |
| 连续 5 分钟没有收到数据 | 按没有响应处理。时间留得长，是因为思考型模型可能很久才出第一个字 |

## 思考开关和强度

用户只会看到“跟随模型、开启、关闭”和几档强度，但各家的参数完全不同。`Thinking.Plan` 根据接口地址和模型名换算，例如：

- DeepSeek、智谱用 `thinking` 开关，加上档位。
- 通义千问用 `enable_thinking`，按型号决定使用长度还是档位。
- Claude 旧型号用思考长度，新型号用自适应思考。
- Gemini 2.5 用长度，3 起用档位。

服务商没有用户选的那一档时，会换成相近的档位，并在设置页说明。选“跟随模型”时，完全不发送思考参数。

各家接口经常变化，这部分最容易过时。改动时同步更新 `shared/spec/thinking.json`。

## 安全方面的处理

- 请求**不跟随跳转**，以免把密钥带到别的网站。遇到跳转时，会提示用户填写最终地址。
- 错误信息里像密钥的内容会被遮住，再显示给用户。
- 密钥与接口配置分开保存，见[存储、备份与结团](09-storage.md#密钥)。

## 接入新的服务商

1. **兼容 OpenAI 写法**：在 `presets.json` 加一条，各端都会出现。
2. **有自己的思考参数**：再到 `Thinking.ForOpenAi` 按域名加一个分支，并写用例。
3. **写法完全不同**：新增一个 `Adapter`，每端各写一份。

## 用量统计与提示缓存

- **token 用量**：OpenAI 兼容（`stream_options.include_usage`）、Anthropic（`message_start` / `message_delta`，合并读写缓存计入总输入）、Gemini（`usageMetadata`，思考 token 计入输出）均在流式解析时提取并按局累计（键 `usage:<局id>`，保留最近 500 轮，更早折叠归档）。
- **单价估算**：接口配置中可选填写货币符号与每百万 token 单价（输入、缓存命中、输出），按单价估算金额。
- **思考状态**：解析 OpenAI `reasoning_content` / `reasoning_details`、Anthropic thinking 块和 Gemini `thought` 标记，通过回调通知界面显示“思考中”。
- **Anthropic 提示缓存**：系统提示按 `\n\n<模组_仅KP可见>` 拆块并加 `cache_control: { type: "ephemeral" }`，同时为倒数第二条消息的最后一个非思考内容块加缓存标记。
- **备用接口**：主接口在首字输出前遇限流、服务器或网络错误且重试耗尽后，自动切换到备用接口并通知用户。
