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
        var result = new List<string>(s.Length / 2);
        var i = 0;
        var len = s.Length;
        while (i < len)
        {
            var c = s[i];
            if ((uint)(c - 'a') < 26 || (uint)(c - 'A') < 26 || (uint)(c - '0') < 10)
            {
                var start = i;
                var hasUpper = (uint)(c - 'A') < 26;
                i++;
                while (i < len)
                {
                    var ch = s[i];
                    if ((uint)(ch - 'a') < 26 || (uint)(ch - '0') < 10) i++;
                    else if ((uint)(ch - 'A') < 26) { hasUpper = true; i++; }
                    else break;
                }
                if (!hasUpper) result.Add(s.Substring(start, i - start));
                else
                {
                    var n = i - start;
                    result.Add(string.Create(n, (s, start), static (dst, st) =>
                    {
                        for (var k = 0; k < dst.Length; k++)
                        {
                            var ch = st.s[st.start + k];
                            dst[k] = (uint)(ch - 'A') < 26 ? (char)(ch + 32) : ch;
                        }
                    }));
                }
            }
            else if (c is >= '㐀' and <= '鿿')
            {
                var start = i;
                i++;
                while (i < len && s[i] is >= '㐀' and <= '鿿') i++;
                var run = i - start;
                if (run == 1) result.Add(s.Substring(start, 1));
                else
                {
                    for (var k = start; k < i - 1; k++)
                        result.Add(s.Substring(k, 2));
                }
            }
            else i++;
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
    private readonly Dictionary<string, (double Idf, List<(int Doc, int Tf)> Postings)> _index = [];
    private readonly double[] _docNorm;

    public Bm25(IReadOnlyList<Chunk> chunks)
    {
        _chunks = chunks;
        var n = chunks.Count;
        var docLen = new int[n];
        long totalLen = 0;
        var counts = new Dictionary<string, int>();
        var postings = new Dictionary<string, List<(int Doc, int Tf)>>();
        for (var i = 0; i < n; i++)
        {
            var c = chunks[i];
            counts.Clear();
            // 标题计两次，提高命中权重
            var len = CountTokens(c.Heading, 2, counts) + CountTokens(c.Text, 1, counts);
            docLen[i] = len;
            totalLen += len;
            foreach (var (term, tf) in counts)
            {
                if (!postings.TryGetValue(term, out var list)) postings[term] = list = [];
                list.Add((i, tf));
            }
        }
        var avg = n > 0 && totalLen > 0 ? (double)totalLen / n : 1.0;
        _docNorm = new double[n];
        for (var i = 0; i < n; i++) _docNorm[i] = 1.2 * (0.25 + 0.75 * docLen[i] / avg);
        foreach (var (term, list) in postings)
        {
            var df = list.Count;
            var idf = Math.Log(1 + (n - df + 0.5) / (df + 0.5));
            _index[term] = (idf, list);
        }
    }

    private static int CountTokens(string s, int weight, Dictionary<string, int> counts)
    {
        if (s.Length == 0) return 0;
        var tokens = Retrieval.Tokenize(s);
        for (var i = 0; i < tokens.Count; i++)
        {
            var t = tokens[i];
            counts[t] = counts.TryGetValue(t, out var old) ? old + weight : weight;
        }
        return tokens.Count * weight;
    }

    public List<Hit> Search(string query, int limit = 5)
    {
        var n = _chunks.Count;
        if (n == 0 || limit <= 0 || query.Length == 0) return [];
        var rawTerms = Retrieval.Tokenize(query);
        if (rawTerms.Count == 0) return [];
        var seen = new HashSet<string>(rawTerms.Count);
        var scores = new double[n];
        var touched = new List<int>();
        for (var i = 0; i < rawTerms.Count; i++)
        {
            var t = rawTerms[i];
            if (!seen.Add(t) || !_index.TryGetValue(t, out var entry)) continue;
            var (idf, list) = entry;
            for (var j = 0; j < list.Count; j++)
            {
                var (doc, f) = list[j];
                if (scores[doc] == 0) touched.Add(doc);
                scores[doc] += idf * f * 2.2 / (f + _docNorm[doc]);
            }
        }
        if (touched.Count == 0) return [];
        touched.Sort((a, b) =>
        {
            var cmp = scores[b].CompareTo(scores[a]);
            return cmp != 0 ? cmp : a.CompareTo(b);
        });
        var take = Math.Min(limit, touched.Count);
        var hits = new List<Hit>(take);
        for (var i = 0; i < take; i++)
        {
            var doc = touched[i];
            hits.Add(new(_chunks[doc], scores[doc]));
        }
        return hits;
    }
}
