using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <summary>要朗读的一段话。</summary>
/// <param name="Role">kp、座位编号，或 npc:名字；同一角色的嗓音始终相同</param>
public sealed record SpeechLine(string Role, string Text);

/// <summary>朗读什么、用什么嗓音。播放由各端的系统语音负责。</summary>
public static partial class Speech
{
    private static readonly int[] Pitches = [-6, -4, -2, 2, 4, 6];

    [GeneratedRegex(@"\[([^\]\n]*)\]\([^)\n]*\)")] private static partial Regex Link();
    [GeneratedRegex(@"[*_`#>~|]+")] private static partial Regex Mark();
    [GeneratedRegex(@"[ \t]+")] private static partial Regex Space();
    [GeneratedRegex(@"[^。！？!?；;…\n]+[。！？!?；;…]*[”’」』）)]*|[。！？!?；;…]+")] private static partial Regex Sentence();

    /// <summary>公用扬声器只读所有人都看得到的内容。私密内容、暗骰和场外发言不读；真人玩家自己说的话也不用再读一遍。</summary>
    public static SpeechLine? Of(GameEvent e, IReadOnlyList<Seat> seats)
    {
        if (!e.Vis.IsPublic) return null;
        var (role, text) = e switch
        {
            MessageEvent { Channel: Channel.Narration } m => (Seat.KpId, m.Text),
            MessageEvent { Channel: Channel.Npc } m => ($"npc:{m.Speaker}", m.Text),
            MessageEvent { Channel: Channel.Say or Channel.Action } m when seats.FirstOrDefault(s => s.Id == m.By)?.Control == Control.Ai => (m.By, m.Text),
            SceneEvent s => (Seat.KpId, $"{s.Title}。{s.Description}"),
            _ => ("", ""),
        };
        return Clean(text) is { Length: > 0 } t ? new(role, t) : null;
    }

    /// <summary>去掉排版符号，换行当作停顿。</summary>
    public static string Clean(string text)
    {
        var plain = Space().Replace(Mark().Replace(Link().Replace(text.ReplaceLineEndings("\n"), "$1"), ""), " ");
        return string.Join('\n', plain.Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0));
    }

    /// <summary>按句子分段，每段不太长，打断时停得快。</summary>
    public static List<string> Split(string text, int max = 120)
    {
        var parts = new List<string>();
        var now = "";
        foreach (Match m in Sentence().Matches(text))
        {
            var one = m.Value.Trim();
            if (one.Length == 0) continue;
            if (now.Length > 0 && now.Length + one.Length > max)
            {
                parts.Add(now);
                now = "";
            }
            now += one;
            while (now.Length > max)
            {
                parts.Add(now[..max]);
                now = now[max..];
            }
        }
        if (now.Length > 0) parts.Add(now);
        return parts;
    }

    /// <summary>音高，-10 到 10。主持人用原声，其他角色按名字固定一个，各设备相同。</summary>
    public static int Pitch(string role)
    {
        if (role == Seat.KpId) return 0;
        var hash = 2166136261u;
        foreach (var c in role) hash = (hash ^ c) * 16777619u;
        return Pitches[hash % (uint)Pitches.Length];
    }
}
