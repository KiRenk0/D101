# 8. 资料、检索与导入

[目录](README.md) · 上一页：[模型接口](07-llm.md) · 下一页：[存储、备份与结团](09-storage.md)

涉及的文件：[Library.cs](../../windows/AiCoc.Core/Engine/Library.cs)、[Retrieval.cs](../../windows/AiCoc.Core/Retrieval.cs)、[RuleBook.cs](../../windows/AiCoc.Core/Engine/RuleBook.cs)、[AiLibrary.cs](../../windows/AiCoc.Core/Engine/AiLibrary.cs)、[Import](../../windows/AiCoc.Core/Import)

## 三种资料

三种资料都存成 `Book`，用途由 `Role` 区分：

| 用途 | 内容 | 怎样交给 AI |
|---|---|---|
| 模组 | 剧本，每局最多一本 | 短的给全文；长的给索引，再按需检索 |
| 故事书 | 世界设定、背景资料，可以多本 | 只取与最近对话相关的部分 |
| 规则书 | 规则正文和要点，可以多本 | 短的给全文；长的给要点和目录，条文按需查 |

资料的形式有两种：长文，或世界书那样的一条条词条。篇幅上限见[提示词怎么组成](05-turn.md#提示词怎么组成)。

## 怎样找到相关的段落

检索全部在本机完成，不需要向量模型，也不产生费用。

**长文用 BM25 检索。** 先按标题和长度切成每块最多 700 字的段落；中文按相邻两字切词，英文按单词；标题计两次，更容易被命中。查询内容取当前场景和最近 6 条对话。

**词条用关键词触发。** 最近的对话里出现关键词时，对应词条就会被带上。它兼容酒馆世界书的写法，包括次要关键词、正则和常驻词条。来自外部的正则有 100 毫秒的时限，避免写得不好的正则卡住软件。

除了程序自动带上的段落，AI 也可以用 `lookup_module`、`lookup_lore`、`lookup_rules` 主动查。

## AI 帮忙整理

`AiLibrary` 负责让模型输出规范的数据：AI 车卡、整理导入的角色卡、给长模组建索引、从规则书里读出要点。

它们共用 `AskJson`：要求模型输出 JSON，由程序检查，不合格就把具体问题告诉模型，让它重写，最多三次。

## 规则书的要点

`RuleSheet` 记录一本规则书里程序用得上的内容：检定骰、掷高还是掷低、目标值、默认属性和技能、可消耗的资源。通用规则靠它决定默认的检定方式和新角色的样子。

规则包（`aicoc-rules`）是方便分享的 JSON 文件，格式见[项目首页](../../README.md#导入自己的规则书)。

## 随机表与牌堆

它们单独存放，不算资料书，也不参与检索。`RandomTable.Parse` 从文字读出内容：

- 每行一条。写了编号（`1-3：雨`）就按编号，否则依次编号；行尾 `×3` 表示占三份。
- 骰子按编号范围推断，`1–20` 是 1D20，`2–12` 是 2D6。看不出来时，要在第一行写明 `骰子：2D6`。
- 编号不连续，或与骰子的范围对不上时报错。百分表里的 `00` 是 100。

AI 主持只知道桌上有哪些表和牌堆还剩几张，内容要抽了才看得到。

## 导入文件

```mermaid
flowchart LR
    F["文件"] --> I["Importer<br/>检查大小，判断格式"]
    I --> X["Excel 半自动卡"]
    I --> T[".st 文字 · Word · PDF"]
    I --> V["酒馆卡 PNG / JSON"]
    X & T & V --> D["CardDraft 草稿"]
    D --> R["用户核对"]
    R --> C["角色卡"]
```

- 导入的结果**先是草稿**，用户核对后才保存。识别不出的属性会列出来，也可以改用 AI 重新整理。
- 文字编码依次尝试 BOM、UTF-8、GB18030，国内常见的旧文本文件也能读。
- Excel 卡没有统一版式，程序靠标签文字和相邻位置来找数值，所以偶尔会认错。
- 单个文件最大 60 MB。旧的 `.xls`、`.doc` 需要先另存为新格式；扫描版 PDF 没有文字，读不出来。

### 规则在哪里

| 格式 | 文件 |
|---|---|
| Excel | `Import/XlsxCard.cs` |
| `.st` 和普通文字 | `Import/TextCard.cs`，非 COC 规则在 `Rpg/RpgText.cs` |
| 酒馆角色卡 | `Import/Tavern.cs` |
| 世界书 | `Import/Lorebook.cs` |
| Word、PDF 与文字编码 | `Import/Documents.cs`、`Import/Importer.cs` |
| 单张角色卡导出包（`aicoc-card` / `.st`） | `Import/CardPack.cs` |

## 导出

- **单张角色卡**：导出 `aicoc-card` 版本 1 的 JSON（不含 `settled` 结算记录，导入时自动分配新编号）；COC7 另支持复制 `.st` 文字。
- **整局记录**：`Data/Transcript` 支持单条纯文本复制，以及导出 Markdown（`.md`）和自包含网页（`.html`），默认排除私密内容。
