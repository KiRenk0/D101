using System.IO.Compression;
using System.Text.Json;
using System.Text.Json.Nodes;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Data;

/// <param name="Copied">与现有内容不同，另存成副本的数量</param>
public sealed record ImportReport(int Added, int Copied, int Skipped);

/// <summary>备份文件，与 Android 端通用。不含 API 密钥和房间凭证。</summary>
public static class Backup
{
    private const string Format = "aicoc-backup", FileName = "backup.json";
    private const long MaxSize = 512L * 1024 * 1024;

    private sealed record CharacterRow(string Id, Character Character, long UpdatedAt);
    private sealed record Payload
    {
        public string Format { get; init; } = "";
        public int Version { get; init; }
        public List<CharacterRow> Characters { get; init; } = [];
        public List<Book> Books { get; init; } = [];
        public List<Game> Games { get; init; } = [];
        /// <summary>事件本身加上 gameId 字段</summary>
        public List<JsonObject> Events { get; init; } = [];
        public List<LlmProfile> Profiles { get; init; } = [];
    }

    /// <summary>导出全部，或只导出一局（含它用到的模组和故事书）。</summary>
    public static byte[] Export(Store store, string? gameId = null)
    {
        var games = gameId is null ? store.Games() : [store.Game(gameId) ?? throw new CocException("找不到这个存档")];
        var needed = games.SelectMany(g => g.BookIds.Append(g.ModuleId ?? "")).ToHashSet();
        var data = new Payload
        {
            Format = Format, Version = 1, Games = games,
            Characters = gameId is null ? [.. store.CharacterRows().Select(x => new CharacterRow(x.Value.Id, x.Value, x.Updated))] : [],
            Books = [.. store.Books().Where(b => gameId is null || needed.Contains(b.Id))],
            Events = [.. games.SelectMany(g => store.Log(g.Id).Select(e =>
            {
                var o = JsonSerializer.SerializeToNode(e, Json.Options)!.AsObject();
                o["gameId"] = g.Id;
                return o;
            }))],
            Profiles = gameId is null ? [.. store.Profiles().Select(p => p with { HasKey = false })] : [],
        };
        using var ms = new MemoryStream();
        using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, true))
        using (var s = zip.CreateEntry(FileName).Open())
            JsonSerializer.Serialize(s, data, Json.Options);
        return ms.ToArray();
    }

    private static Payload Read(byte[] file)
    {
        try
        {
            using var zip = new ZipArchive(new MemoryStream(file), ZipArchiveMode.Read);
            var entry = zip.GetEntry(FileName);
            if (entry is null || entry.Length > MaxSize) throw new InvalidDataException();
            using var s = entry.Open();
            var data = JsonSerializer.Deserialize<Payload>(s, Json.Options);
            if (data is not { Format: Format, Version: 1 }) throw new InvalidDataException();
            foreach (var c in data.Characters) c.Character.Validated();
            foreach (var c in data.Games.SelectMany(g => g.Seats)) c.Character?.Validated();
            return data;
        }
        catch (Exception e) when (e is InvalidDataException or JsonException or CocException or NullReferenceException or NotSupportedException)
        {
            throw new CocException("这不是本软件导出的备份，或文件已损坏");
        }
    }

    /// <summary>与键的顺序无关的比较。</summary>
    private static bool Same<T>(T a, T b) => JsonNode.DeepEquals(JsonSerializer.SerializeToNode(a, Json.Options), JsonSerializer.SerializeToNode(b, Json.Options));
    private static string NewId() => Guid.NewGuid().ToString();

    /// <summary>只增不改：相同的跳过，同一条目但内容不同则另存为副本，绝不覆盖现有数据。</summary>
    /// <param name="onlyMissing">只加回现在没有的，内容不同的不另存副本</param>
    public static ImportReport Import(Store store, byte[] file, bool onlyMissing = false)
    {
        var data = Read(file);
        List<(string Game, GameEvent Event)> events;
        try
        {
            events = [.. data.Events.Select(o => ((string)o["gameId"]!, o.Deserialize<GameEvent>(Json.Options)!))];
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or InvalidOperationException or ArgumentNullException)
        {
            throw new CocException("备份里的游戏记录已损坏");
        }
        int added = 0, copied = 0, skipped = 0;
        return store.Transaction(() =>
        {
            foreach (var row in data.Characters)
            {
                var c = row.Character with { Id = row.Id };
                var old = store.Character(c.Id);
                if (old is null)
                {
                    store.Save(c, row.UpdatedAt);
                    added++;
                }
                else if (onlyMissing || Same(old, c)) skipped++;
                else
                {
                    var name = $"{c.Name}（导入）";
                    store.Save(c with { Id = NewId(), Name = name.Length > 60 ? name[..60] : name }, row.UpdatedAt);
                    copied++;
                }
            }
            var bookId = new Dictionary<string, string>();
            foreach (var b in data.Books.AsEnumerable().Reverse())
            {
                var old = store.Book(b.Id);
                if (old is null)
                {
                    store.Save(b);
                    added++;
                }
                // 加入时间不算内容：两台设备各自载入的示例应视为相同
                else if (onlyMissing || Same(old with { CreatedAt = b.CreatedAt }, b)) skipped++;
                else
                {
                    bookId[b.Id] = NewId();
                    store.Save(b with { Id = bookId[b.Id], Title = $"{b.Title}（导入）" });
                    copied++;
                }
            }
            var byGame = events.ToLookup(x => x.Game, x => x.Event);
            foreach (var g in data.Games)
            {
                var log = byGame[g.Id].OrderBy(e => e.Seq).ToList();
                var exists = store.Game(g.Id) is not null;
                if (exists && (onlyMissing || store.Log(g.Id).Select(e => e.Id).SequenceEqual(log.Select(e => e.Id))))
                {
                    skipped++;
                    continue;
                }
                var id = exists ? NewId() : g.Id;
                store.Save(g with
                {
                    Id = id, Title = exists ? $"{g.Title}（导入）" : g.Title,
                    ModuleId = g.ModuleId is { } m ? bookId.GetValueOrDefault(m, m) : null,
                    BookIds = [.. g.BookIds.Select(b => bookId.GetValueOrDefault(b, b))],
                }, g.UpdatedAt);
                store.AddRaw(id, log);
                if (exists) copied++;
                else added++;
            }
            foreach (var p in data.Profiles)
            {
                if (store.Profile(p.Id) is not null) skipped++;
                else
                {
                    store.Save(p with { HasKey = false });
                    added++;
                }
            }
            return new ImportReport(added, copied, skipped);
        });
    }
}
