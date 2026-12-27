using System.Text.Json.Serialization;
using AiCoc.Core.Import;

namespace AiCoc.Core.Engine;

[JsonConverter(typeof(CamelEnum<BookRole>))]
public enum BookRole { Module, Story, Rules }

[JsonConverter(typeof(CamelEnum<BookKind>))]
public enum BookKind { Text, Lorebook }

public sealed record IndexItem(string Name, string Note);
public sealed record ModuleIndex
{
    public List<IndexItem> Scenes { get; init; } = [];
    public List<IndexItem> Npcs { get; init; } = [];
    public List<IndexItem> Clues { get; init; } = [];
}

/// <summary>模组、故事书与规则书。长文存 Text，世界书存 Entries。</summary>
public sealed record Book
{
    public required string Id { get; init; }
    public BookRole Role { get; init; }
    public BookKind Kind { get; init; }
    public string Title { get; init; } = "";
    /// <summary>为空表示任何规则都可以用</summary>
    public RuleSystem? System { get; init; }
    public string Text { get; init; } = "";
    public List<LoreEntry> Entries { get; init; } = [];
    public ModuleIndex? Index { get; init; }
    /// <summary>规则书的要点</summary>
    public RuleSheet? Sheet { get; init; }
    public long CreatedAt { get; init; }
}

/// <param name="Outline">各节标题，长规则书用它代替全文</param>
public sealed record RuleText(Book Book, string Outline);

/// <summary>模组、故事书与规则书的检索。索引延迟构建且只建一次。</summary>
public sealed class Library
{
    private readonly Lazy<Bm25>? _moduleIndex;
    private readonly List<(Book Book, Lazy<Bm25> Index)> _stories;
    private readonly List<Book> _lore;
    private readonly List<(Book Book, Lazy<Bm25> Index)> _rules;

    /// <param name="tables">放到桌上的随机表和牌堆</param>
    public Library(Book? module, IReadOnlyList<Book> books, IReadOnlyList<RandomTable>? tables = null)
    {
        Module = module;
        Tables = tables ?? [];
        _moduleIndex = module is { Text.Length: > 0 } ? new(() => new(Retrieval.SplitChunks(module.Text))) : null;
        var stories = books.Where(b => b.Role != BookRole.Rules).ToList();
        _stories = [.. stories.Where(b => b.Kind == BookKind.Text).Select(b => (b, new Lazy<Bm25>(() => new(Retrieval.SplitChunks(b.Text)))))];
        _lore = [.. (module is null ? stories : stories.Append(module)).Where(b => b.Entries.Count > 0)];
        var rules = books.Where(b => b.Role == BookRole.Rules).ToList();
        _rules = [.. rules.Select(b => (b, new Lazy<Bm25>(() => new(RuleChunks(b)))))];
        Rules = [.. rules.Select(b => new RuleText(b, RuleOutline(b)))];
    }

    private static string RuleOutline(Book b)
    {
        var chunks = RuleChunks(b);
        return string.Join('、', chunks.Select(c => c.Heading).Where(h => h.Length > 0).Distinct().Take(300));
    }

    public Book? Module { get; }
    public IReadOnlyList<RandomTable> Tables { get; }
    public bool HasLore => _lore.Count > 0 || _stories.Count > 0;
    public IReadOnlyList<RuleText> Rules { get; }
    /// <summary>通用规则的默认检定方式，取第一本写明检定骰的规则书</summary>
    public RuleSheet? Check => Rules.Select(r => r.Book.Sheet).FirstOrDefault(s => s is { Dice.Length: > 0 });

    /// <summary>规则书统一切块检索；词条形式的每条作为一块。</summary>
    public static List<Chunk> RuleChunks(Book b) => b.Kind == BookKind.Text ? Retrieval.SplitChunks(b.Text)
        : [.. b.Entries.Where(e => e.Enabled).Select((e, i) => new Chunk(i, e.Title, e.Content))];

    public string SearchModule(string query, int limit = 4) =>
        string.Join("\n\n", (_moduleIndex?.Value.Search(query, limit) ?? []).Select(h => $"【{(h.Chunk.Heading.Length > 0 ? h.Chunk.Heading : "模组")}】\n{h.Chunk.Text}"));

    public string SearchRules(string query, int limit = 4) => string.Join("\n\n", _rules.SelectMany(s => s.Index.Value.Search(query, limit).Select(h => (s.Book, Hit: h)))
        .OrderByDescending(x => x.Hit.Score).Take(limit)
        .Select(x => $"【{x.Book.Title}{(x.Hit.Chunk.Heading.Length > 0 ? $"·{x.Hit.Chunk.Heading}" : "")}】\n{x.Hit.Chunk.Text}"));

    public string SearchLore(string query, int limit = 4)
    {
        var entries = _lore.SelectMany(b => Lorebook.Trigger(b.Entries, query)).Select(e => $"【{e.Title}】\n{e.Content}");
        var stories = _stories.SelectMany(s => s.Index.Value.Search(query, limit).Select(h => (s.Book, Hit: h)))
            .OrderByDescending(x => x.Hit.Score).Take(limit)
            .Select(x => $"【{x.Book.Title}{(x.Hit.Chunk.Heading.Length > 0 ? $"·{x.Hit.Chunk.Heading}" : "")}】\n{x.Hit.Chunk.Text}");
        return string.Join("\n\n", entries.Concat(stories));
    }
}

public sealed record SampleSet(List<Character> Characters, Book Module, List<Book>? ExtraModules = null)
{
    /// <summary>随程序附带的短模组和两张示例卡。</summary>
    public static SampleSet Load(RuleSystem system = default) => system switch
    {
        RuleSystem.Coc7 => Json.Read<SampleSet>(GameData.Text("samples.json")),
        RuleSystem.Custom => throw new CocException("通用规则没有示例"),
        _ => Json.Read<Dictionary<RuleSystem, SampleSet>>(GameData.Text("samples-rpg.json"))[system],
    };
}
