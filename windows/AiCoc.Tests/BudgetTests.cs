using AiCoc.Core;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using Xunit;

namespace AiCoc.Tests;

/// <summary>工具说明也占上下文，预留的篇幅要够，否则小窗口的模型会超长。</summary>
public class BudgetTests
{
    [Theory]
    [InlineData(RuleSystem.Coc7)]
    [InlineData(RuleSystem.Dnd5e)]
    [InlineData(RuleSystem.Cpred)]
    [InlineData(RuleSystem.Custom)]
    public void ReserveCoversEveryTool(RuleSystem system)
    {
        var need = Retrieval.EstimateTokens(Json.Write(Actions.ToolsFor(system, rules: true, picture: true, tables: true)));
        Assert.True(Prompts.ToolReserve(system) >= need, $"{system} 的工具约 {need}，只预留了 {Prompts.ToolReserve(system)}");
    }

    [Theory]
    [InlineData(32000, 4000)]
    [InlineData(64000, 8000)]
    [InlineData(200000, 16000)]
    public void WholeRequestFitsTheWindow(int context, int output)
    {
        string Long(string s, int n) => string.Concat(Enumerable.Range(0, n).Select(i => $"第{i}段。{s}\n\n"));
        var lib = new Library(new() { Id = "m", Title = "长模组", Text = Long("诊所的走廊尽头有一间上锁的药房，护工每晚十点换班。", 6000) }, [new() { Id = "r", Title = "长规则", Role = BookRole.Rules, Text = Long("检定失败时由主持人决定后果。", 6000) }]);
        var log = Enumerable.Range(1, 3000).Select(i => (GameEvent)new MessageEvent(Channel.Narration, "KP", "雨声盖住了轮子的响动，远处的灯一盏一盏地灭了。") { Seq = i, Id = $"e{i}", By = i % 2 == 0 ? Seat.KpId : "p1" }).ToList();
        var s = GameLog.Replay([new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, new() { Id = "p1", Name = "甲", Character = Character.Create("林默") }], log);
        var r = Prompts.Kp(s, lib, "", new(context, output));
        var used = Retrieval.EstimateTokens(r.System) + r.Messages.Sum(m => Retrieval.EstimateTokens(m is UserMessage u ? u.Content : m is AssistantMessage a ? a.Content : "") + 4)
            + Retrieval.EstimateTokens(Json.Write(Actions.ToolsFor(RuleSystem.Coc7, rules: true, picture: true, tables: true)));
        Assert.True(used + output <= context * 1.02, $"约用 {used} + 输出 {output}，超过 {context}");
    }
}
