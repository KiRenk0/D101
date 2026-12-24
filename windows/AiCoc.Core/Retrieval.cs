using System.Text;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <param name="Heading">所在标题</param>
public sealed record Chunk(int Id, string Heading, string Text);
public sealed record Hit(Chunk Chunk, double Score);

/// <summary>长文切块与检索：中文二元分词 + BM25，全部在本地完成。</summary>
public static partial class Retrieval
{
    [GeneratedRegex(@"^(#{1,6}\s+.+|第[一二三四五六七八九十百0-9]+[章节幕部回].{0,30}|【[^】]{1,30}】|[一二三四五六七八九十]+、.{1,30}|[0-9]+(\.[0-9]+)*[.、\s]\s*[^\s。，]{1,25})$")]
    private static partial Regex HeadingPattern();
    [GeneratedRegex(@"^#+\s*")] private static partial Regex Hashes();
    [GeneratedRegex("[^。！？!?]+[。！？!?”」]*")] private static partial Regex Sentences();
    [GeneratedRegex("[a-z0-9]+|[㐀-鿿]+")] private static partial Regex Words();

    public static List<Chunk> SplitChunks(string text, int size = 700)
    {
        var result = new List<Chunk>();
        var heading = "";
        var buf = new StringBuilder();
        void Flush()
        {
            var s = buf.ToString().Trim();
            if (s.Length > 0) result.Add(new(result.Count, heading, s));
            buf.Clear();
        }
        foreach (var line in text.Split('\n'))
        {
            var t = line.Trim();
            if (t.Length > 0 && HeadingPattern().IsMatch(t))
            {
                Flush();
                heading = Hashes().Replace(t, "");
                continue;
            }
            // 过长的段落按句切开
            var pieces = t.Length > size ? Sentences().Matches(t).Select(m => m.Value).ToArray() : [t];
            if (pieces.Length == 0) pieces = [t];
            foreach (var piece in pieces)
                for (var i = 0; i < Math.Max(1, piece.Length); i += size)
                {
                    var s = piece.AsSpan(i, Math.Min(size, piece.Length - i));
                    if (buf.Length + s.Length > size) Flush();
                    buf.Append(s);
                }
            buf.Append('\n');
        }
        Flush();
        return result;
    }

    public static List<string> Tokenize(string s)
    {
        var result = new List<string>();
        foreach (Match m in Words().Matches(s.ToLowerInvariant()))
        {
            var w = m.Value;
            if (char.IsAscii(w[0]) || w.Length == 1) result.Add(w);
            else for (var i = 0; i < w.Length - 1; i++) result.Add(w.Substring(i, 2));
        }
        return result;
    }

    /// <summary>粗略估算 token 数，宁多勿少。</summary>
    public static int EstimateTokens(string s)
    {
        var cjk = 0;
        for (var i = 0; i < s.Length; i++)
        {
            if (s[i] >= '⺀') cjk++;
            if (char.IsHighSurrogate(s[i]) && i + 1 < s.Length && char.IsLowSurrogate(s[i + 1])) i++;
        }
        return (int)Math.Ceiling(cjk * 1.1 + (s.Length - cjk) / 3.2);
    }
}

public sealed class Bm25
{
    private readonly IReadOnlyList<Chunk> _chunks;
    private readonly List<Dictionary<string, int>> _tf = [];
    private readonly List<int> _len = [];
    private readonly Dictionary<string, int> _df = [];
    private readonly double _avg;

    public Bm25(IReadOnlyList<Chunk> chunks)
    {
        _chunks = chunks;
        foreach (var c in chunks)
        {
            // 标题计两次，提高命中权重
            var tokens = Retrieval.Tokenize($"{c.Heading} {c.Heading} {c.Text}");
            var m = new Dictionary<string, int>();
            foreach (var t in tokens) m[t] = m.GetValueOrDefault(t) + 1;
            foreach (var t in m.Keys) _df[t] = _df.GetValueOrDefault(t) + 1;
            _tf.Add(m);
            _len.Add(tokens.Count);
        }
        _avg = _len.Count > 0 && _len.Sum() > 0 ? _len.Average() : 1;
    }

    public List<Hit> Search(string query, int limit = 5)
    {
        var terms = Retrieval.Tokenize(query).Distinct().ToList();
        var n = _chunks.Count;
        return _chunks.Select((chunk, i) =>
            {
                double score = 0;
                foreach (var t in terms)
                {
                    if (!_tf[i].TryGetValue(t, out var f)) continue;
                    var df = _df[t];
                    score += Math.Log(1 + (n - df + 0.5) / (df + 0.5)) * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * _len[i] / _avg));
                }
                return new Hit(chunk, score);
            })
            .Where(x => x.Score > 0).OrderByDescending(x => x.Score).Take(limit).ToList();
    }
}
