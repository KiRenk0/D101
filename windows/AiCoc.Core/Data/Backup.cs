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
        public List<Campaign> Campaigns { get; init; } = [];
        /// <summary>随机表与牌堆；旧版导入时会忽略</summary>
        public List<RandomTable> Tables { get; init; } = [];
        public List<Game> Games { get; init; } = [];
        /// <summary>事件本身加上 gameId 字段</summary>
        public List<JsonObject> Events { get; init; } = [];
        public List<LlmProfile> Profiles { get; init; } = [];
        public Dictionary<string, string> Notes { get; init; } = [];
        public Dictionary<string, WorldNotes> WorldNotes { get; init; } = [];
    }

    private static string ExtOfMime(string mime) => mime.ToLowerInvariant() switch
    {
        "image/png" => "png",
        "image/webp" => "webp",
        "image/gif" => "gif",
        _ => "jpg",
    };

    private static string MimeOfExt(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".png" => "image/png",
        ".webp" => "image/webp",
        ".gif" => "image/gif",
        _ => "image/jpeg",
    };

    /// <summary>导出全部，或只导出一局（含它用到的模组、故事书、战役、笔记与手书图片）。</summary>
    public static byte[] Export(Store store, string? gameId = null)
    {
        var games = gameId is null ? store.Games() : [store.Game(gameId) ?? throw new CocException("找不到这个存档")];
        var needed = games.SelectMany(g => g.BookIds.Append(g.ModuleId ?? "")).ToHashSet();
        var neededCamps = games.Select(g => g.CampaignId).OfType<string>().ToHashSet();
        var neededTables = games.SelectMany(g => g.TableIds ?? []).ToHashSet();
        var assets = new Dictionary<string, byte[]>();
        var notes = new Dictionary<string, string>();
        var worlds = new Dictionary<string, WorldNotes>();
        foreach (var g in games)
        {
            if (store.Setting<string>($"notes:{g.Id}") is { Length: > 0 } n) notes[g.Id] = n;
            if (store.Setting<WorldNotes>($"world:{g.Id}") is { } w && (w.Npcs.Count > 0 || w.Places.Count > 0)) worlds[g.Id] = w;
        }
        var data = new Payload
        {
            Format = Format, Version = 2, Games = games,
            Characters = gameId is null ? [.. store.CharacterRows().Select(x => new CharacterRow(x.Value.Id, x.Value, x.Updated))] : [],
            Books = [.. store.Books().Where(b => gameId is null || needed.Contains(b.Id))],
            Campaigns = [.. store.Campaigns().Where(c => gameId is null || neededCamps.Contains(c.Id))],
            Tables = [.. store.Tables().Where(t => gameId is null || neededTables.Contains(t.Id))],
            Notes = notes,
            WorldNotes = worlds,
            Events = [.. games.SelectMany(g => store.Log(g.Id).Select(e =>
            {
                var o = JsonSerializer.SerializeToNode(e, Json.Options)!.AsObject();
                o["gameId"] = g.Id;
                if (e is HandoutEvent h && h.Image.StartsWith("data:image/", StringComparison.OrdinalIgnoreCase))
                {
                    var marker = ";base64,";
                    var idx = h.Image.IndexOf(marker, StringComparison.OrdinalIgnoreCase);
                    if (idx > 5)
                    {
                        var mime = h.Image[5..idx];
                        var path = $"handouts/{h.HandoutId}.{ExtOfMime(mime)}";
                        try
                        {
                            assets[path] = Convert.FromBase64String(h.Image[(idx + marker.Length)..]);
                            o["image"] = $"zip:{path}";
                        }
                        catch (FormatException) { }
                    }
                }
                return o;
            }))],
            Profiles = gameId is null ? [.. store.Profiles().Select(p => p with { HasKey = false })] : [],
        };
        using var ms = new MemoryStream();
        using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, true))
        {
            using (var s = zip.CreateEntry(FileName).Open())
                JsonSerializer.Serialize(s, data, Json.Options);
            foreach (var (path, bytes) in assets)
            {
                using var s = zip.CreateEntry(path).Open();
                s.Write(bytes);
            }
        }
        return ms.ToArray();
    }

    /// <summary>快速判断一个字节数组是不是本软件导出的备份压缩包。</summary>
    public static bool IsBackup(byte[] file)
    {
        if (file.Length < 22) return false;
        try
        {
            using var zip = new ZipArchive(new MemoryStream(file), ZipArchiveMode.Read);
            var entry = zip.GetEntry(FileName);
            if (entry is null) return false;
            using var s = entry.Open();
            var buf = new byte[Math.Min(4096, Math.Max(0, (int)Math.Min(entry.Length, 4096)))];
            var read = 0;
            while (read < buf.Length)
            {
                var n = s.Read(buf, read, buf.Length - read);
                if (n <= 0) break;
                read += n;
            }
            return System.Text.Encoding.UTF8.GetString(buf, 0, read).Contains($"\"{Format}\"", StringComparison.Ordinal);
        }
        catch (Exception e) when (e is InvalidDataException or IOException or ArgumentException)
        {
            return false;
        }
    }

    private static (Payload Data, Dictionary<string, byte[]> Assets) Read(byte[] file)
    {
        try
        {
            using var zip = new ZipArchive(new MemoryStream(file), ZipArchiveMode.Read);
            var entry = zip.GetEntry(FileName);
            if (entry is null || entry.Length > MaxSize) throw new InvalidDataException();
            Payload? data;
            using (var s = entry.Open())
                data = JsonSerializer.Deserialize<Payload>(s, Json.Options);
            if (data is not { Format: Format, Version: 1 or 2 }) throw new InvalidDataException();
            var assets = new Dictionary<string, byte[]>();
            long total = entry.Length;
            foreach (var e in zip.Entries.Where(x => x.FullName.StartsWith("handouts/", StringComparison.Ordinal)))
            {
                total += e.Length;
                if (total > MaxSize || e.Length > 8 * 1024 * 1024) throw new InvalidDataException();
                using var s = e.Open();
                using var ms = new MemoryStream();
                s.CopyTo(ms);
                assets[e.FullName] = ms.ToArray();
            }
            foreach (var c in data.Characters) c.Character.Validated();
            foreach (var t in data.Tables) t.Checked();
            foreach (var c in data.Games.SelectMany(g => g.Seats)) c.Character?.Validated();
            return (data, assets);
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
        var (data, assets) = Read(file);
        List<(string Game, GameEvent Event)> events;
        try
        {
            events = [.. data.Events.Select(o =>
            {
                if (o["type"]?.GetValue<string>() == "handout" && o["image"]?.GetValue<string>() is { } img && img.StartsWith("zip:", StringComparison.Ordinal))
                {
                    var path = img[4..];
                    if (assets.TryGetValue(path, out var bytes))
                        o["image"] = $"data:{MimeOfExt(path)};base64,{Convert.ToBase64String(bytes)}";
                }
                return ((string)o["gameId"]!, o.Deserialize<GameEvent>(Json.Options)!);
            })];
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or InvalidOperationException or ArgumentNullException)
        {
            throw new CocException("备份里的游戏记录已损坏");
        }
        int added = 0, copied = 0, skipped = 0;
        return store.Transaction(() =>
        {
            var cardId = new Dictionary<string, string>();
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
                    cardId[c.Id] = NewId();
                    store.Save(c with { Id = cardId[c.Id], Name = name.Length > 60 ? name[..60] : name }, row.UpdatedAt);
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
            var campId = new Dictionary<string, string>();
            foreach (var raw in data.Campaigns.AsEnumerable().Reverse())
            {
                // 换了编号的角色，新旧编号都算在场：旧存档里仍是旧编号
                var c = cardId.Count == 0 || raw.Memories is null ? raw : raw with { Memories = [.. raw.Memories.Select(m => m with { Who = [.. m.Who, .. m.Who.Where(cardId.ContainsKey).Select(x => cardId[x])] })] };
                var old = store.Campaign(c.Id);
                if (old is null)
                {
                    store.Save(c, c.UpdatedAt);
                    added++;
                }
                else if (onlyMissing || Same(old with { CreatedAt = c.CreatedAt, UpdatedAt = c.UpdatedAt }, c)) skipped++;
                else
                {
                    var nid = NewId();
                    campId[c.Id] = nid;
                    store.Save(c with { Id = nid, Title = $"{c.Title}（导入）" }, c.UpdatedAt);
                    copied++;
                }
            }
            var tableId = new Dictionary<string, string>();
            foreach (var t in data.Tables.AsEnumerable().Reverse())
            {
                var old = store.Table(t.Id);
                if (old is null)
                {
                    store.Save(t);
                    added++;
                }
                else if (onlyMissing || Same(old with { CreatedAt = t.CreatedAt }, t)) skipped++;
                else
                {
                    tableId[t.Id] = NewId();
                    store.Save(t with { Id = tableId[t.Id], Title = $"{t.Title}（导入）" });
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
                    TableIds = g.TableIds is { } ts ? [.. ts.Select(t => tableId.GetValueOrDefault(t, t))] : null,
                    CampaignId = g.CampaignId is { } cid ? campId.GetValueOrDefault(cid, cid) : null,
                }, g.UpdatedAt);
                store.AddRaw(id, log);
                if (data.Notes.TryGetValue(g.Id, out var noteText) && noteText.Length > 0) store.SetSetting($"notes:{id}", noteText);
                if (data.WorldNotes.TryGetValue(g.Id, out var world)) store.SetSetting($"world:{id}", world);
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
