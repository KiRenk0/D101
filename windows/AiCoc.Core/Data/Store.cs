using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using Microsoft.Data.Sqlite;

namespace AiCoc.Core.Data;

public sealed record CampaignDraft(List<string> Facts, List<string> Relations, List<string> OpenClues);

/// <summary>一局的结局回访。</summary>
/// <param name="Game">出自哪个故事，同一局再次保存时替换</param>
public sealed record CampaignEnding(string Game, string Title, string Text);

/// <summary>战役：串联多局跑团，继承已知事实、人物关系、遗留线索与常用角色。</summary>
public sealed partial record Campaign
{
    public required string Id { get; init; }
    public string Title { get; init; } = "";
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public RuleSystem System { get; init; }
    public List<string> Facts { get; init; } = [];
    public List<string> Relations { get; init; } = [];
    public List<string> OpenClues { get; init; } = [];
    public List<string> CharacterIds { get; init; } = [];
    /// <summary>共同回忆，各自注明当时谁在场</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<Memory>? Memories { get; init; }
    /// <summary>还会带来影响的选择，只给 KP 看</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<Consequence>? Consequences { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<Standing>? Standings { get; init; }
    /// <summary>区域路线图、据点和还没做完的长期的事</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<RegionPlace>? Places { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<RegionRoute>? Routes { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<HomeBase>? Bases { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<Project>? Projects { get; init; }
    /// <summary>故事里的时间走到了哪里</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public CampaignTime? Time { get; init; }
    /// <summary>每一局的结局回访</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<CampaignEnding>? Endings { get; init; }
    public long CreatedAt { get; init; }
    public long UpdatedAt { get; init; }

    public string ToContext()
    {
        if (Facts.Count == 0 && Relations.Count == 0 && OpenClues.Count == 0 && Endings is not { Count: > 0 }) return "";
        var parts = new List<string> { $"# 战役延续（《{Title}》）" };
        if (Facts.Count > 0) parts.Add($"## 已知事实\n{string.Join('\n', Facts.Select(x => $"- {x}"))}");
        if (Relations.Count > 0) parts.Add($"## 人物关系\n{string.Join('\n', Relations.Select(x => $"- {x}"))}");
        if (OpenClues.Count > 0) parts.Add($"## 遗留线索\n{string.Join('\n', OpenClues.Select(x => $"- {x}"))}");
        if (Endings is { Count: > 0 } ends) parts.Add($"## 之前几局的结局\n{string.Join("\n\n", ends.TakeLast(3).Select(e => $"《{e.Title}》\n{e.Text}"))}");
        return string.Join("\n\n", parts);
    }

    [GeneratedRegex(@"^\s*(?:[-*•·]|\d+[.、)）])\s*")] private static partial Regex Bullet();

    public static CampaignDraft ParseDraft(string text)
    {
        var facts = new List<string>();
        var relations = new List<string>();
        var clues = new List<string>();
        List<string>? cur = facts;
        foreach (var raw in text.ReplaceLineEndings("\n").Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0) continue;
            var heading = line.TrimStart('#', ' ', '*').TrimEnd('*', '：', ':');
            if (line.StartsWith('#') || heading is "已知事实" or "人物关系" or "遗留线索" or "未解线索")
            {
                if (heading.Contains("事实")) { cur = facts; continue; }
                if (heading.Contains("关系")) { cur = relations; continue; }
                if (heading.Contains("线索") || heading.Contains("悬念")) { cur = clues; continue; }
            }
            var item = Bullet().Replace(line, "").Trim();
            if (item.Length > 0 && cur is not null && item != "无" && item != "暂无") cur.Add(item);
        }
        return new(facts, relations, clues);
    }
}

public sealed record Game
{
    public required string Id { get; init; }
    public string Title { get; init; } = "";
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public RuleSystem System { get; init; }
    /// <summary>开局时的座位；其后的变化在日志里</summary>
    public List<Seat> Seats { get; init; } = [];
    public string? ModuleId { get; init; }
    public List<string> BookIds { get; init; } = [];
    /// <summary>放到桌上的随机表和牌堆</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<string>? TableIds { get; init; }
    /// <summary>安全边界：不出现的内容、只能淡化处理的内容</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Lines { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Veils { get; init; }
    /// <summary>开桌约定里的节奏；没有特别约定时为空</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public Pace? Pace { get; init; }
    /// <summary>每次开桌，每名加入者最多请求几次行动灵感；为空时用 DefaultGuestIdeas，0 为不开放</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? GuestIdeas { get; init; }
    public const int DefaultGuestIdeas = 10;
    [JsonIgnore] public string Limits => Desk.Limits(Lines ?? "", Veils ?? "");
    /// <summary>键为 kp、player、summary；没有的用设置里的默认模型</summary>
    public Dictionary<string, string> Models { get; init; } = [];
    /// <summary>额外的主持要求，如风格、尺度</summary>
    public string House { get; init; } = "";
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? CampaignId { get; init; }
    /// <summary>由别的存档分支出来时，原来那个故事的标记，见 GameState.Story</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Story { get; init; }
    public long CreatedAt { get; init; }
    public long UpdatedAt { get; init; }
}

/// <summary>本地 SQLite 数据库。可在任意线程调用。</summary>
public sealed class Store : IDisposable
{
    private const string CharacterKind = "character", BookKindName = "book", GameKind = "game", ProfileKind = "profile", CampaignKind = "campaign", TableKind = "table";

    private readonly SqliteConnection _db;
    private readonly Lock _lock = new();
    private int _depth;
    private readonly Dictionary<string, string?> _settingRaw = [];
    private readonly Dictionary<(string Key, Type Type), object?> _settingObj = [];
    private readonly Dictionary<(string Kind, string Id), (string Json, long Updated)?> _docRaw = [];
    private readonly Dictionary<string, List<(string Json, long Updated)>> _docListRaw = [];
    private readonly Dictionary<string, object> _docListObj = [];
    private readonly Dictionary<string, object?> _docObj = [];
    private readonly Dictionary<string, List<GameEvent>> _logCache = [];
    private readonly List<string> _logOrder = [];
    private const int MaxLogCache = 8;

    /// <summary>角色卡、资料、存档或接口有增删改时触发，不含游戏内的事件追加。</summary>
    public event Action? Changed;

    public Store(string path)
    {
        if (Path.GetDirectoryName(Path.GetFullPath(path)) is { } dir) Directory.CreateDirectory(dir);
        _db = new(new SqliteConnectionStringBuilder { DataSource = path, Pooling = false }.ToString());
        try
        {
            _db.Open();
            Exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-16000; PRAGMA mmap_size=67108864;");
            Exec("""
                CREATE TABLE IF NOT EXISTS docs (kind TEXT NOT NULL, id TEXT NOT NULL, updated INTEGER NOT NULL, json TEXT NOT NULL, UNIQUE (kind, id));
                CREATE INDEX IF NOT EXISTS idx_docs_kind_updated ON docs(kind, updated DESC);
                CREATE TABLE IF NOT EXISTS events (game TEXT NOT NULL, seq INTEGER NOT NULL, json TEXT NOT NULL, PRIMARY KEY (game, seq)) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, json TEXT NOT NULL);
                """);
        }
        catch
        {
            // 不放开文件，就没法把损坏的数据库移走
            _db.Dispose();
            throw;
        }
    }

    private void ClearCaches()
    {
        _settingRaw.Clear();
        _settingObj.Clear();
        _docRaw.Clear();
        _docListRaw.Clear();
        _docListObj.Clear();
        _docObj.Clear();
        _logCache.Clear();
        _logOrder.Clear();
    }

    private void InvalidateDocKind(string kind, string? id = null)
    {
        _docListRaw.Remove(kind);
        _docListObj.Remove(kind);
        if (id is not null)
        {
            _docRaw.Remove((kind, id));
            _docObj.Remove($"{kind}:{id}");
        }
        else
        {
            foreach (var k in _docRaw.Keys.Where(x => x.Kind == kind).ToList()) _docRaw.Remove(k);
            var prefix = $"{kind}:";
            foreach (var k in _docObj.Keys.Where(x => x.StartsWith(prefix, StringComparison.Ordinal)).ToList()) _docObj.Remove(k);
        }
    }

    public void Dispose() => _db.Dispose();
    public static long Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    // ---------- SQL ----------

    private SqliteCommand Command(string sql, (string, object)[] args)
    {
        var c = _db.CreateCommand();
        c.CommandText = sql;
        foreach (var (k, v) in args) c.Parameters.AddWithValue(k, v);
        return c;
    }

    private int Exec(string sql, params (string, object)[] args)
    {
        lock (_lock)
        {
            using var c = Command(sql, args);
            return c.ExecuteNonQuery();
        }
    }

    private List<T> Query<T>(string sql, Func<SqliteDataReader, T> map, params (string, object)[] args)
    {
        lock (_lock)
        {
            using var c = Command(sql, args);
            using var r = c.ExecuteReader();
            var rows = new List<T>();
            while (r.Read()) rows.Add(map(r));
            return rows;
        }
    }

    /// <summary>全部成功或全部撤销。可以嵌套。</summary>
    public T Transaction<T>(Func<T> run)
    {
        lock (_lock)
        {
            if (_depth > 0) return run();
            Exec("BEGIN IMMEDIATE");
            _depth++;
            try
            {
                var r = run();
                Exec("COMMIT");
                return r;
            }
            catch
            {
                Exec("ROLLBACK");
                ClearCaches();
                throw;
            }
            finally
            {
                _depth--;
            }
        }
    }

    // ---------- 文档 ----------

    private void Put<T>(string kind, string id, T value, long? updated = null)
    {
        var ts = updated ?? Now;
        var json = Json.Write(value);
        lock (_lock)
        {
            Exec("INSERT INTO docs (kind, id, updated, json) VALUES ($k, $i, $u, $j) ON CONFLICT (kind, id) DO UPDATE SET updated = $u, json = $j",
                ("$k", kind), ("$i", id), ("$u", ts), ("$j", json));
            InvalidateDocKind(kind, id);
            _docRaw[(kind, id)] = (json, ts);
            if (value is LlmProfile) _docObj[$"{kind}:{id}"] = value;
        }
        Changed?.Invoke();
    }

    private List<(T Value, long Updated)> All<T>(string kind, string order)
    {
        lock (_lock)
        {
            if ((typeof(T) == typeof(Game) || typeof(T) == typeof(LlmProfile)) && _docListObj.TryGetValue(kind, out var cachedList))
                return [.. (List<(T Value, long Updated)>)cachedList];
            if (!_docListRaw.TryGetValue(kind, out var raw))
            {
                raw = Query($"SELECT json, updated FROM docs WHERE kind = $k ORDER BY {order}", r => (r.GetString(0), r.GetInt64(1)), ("$k", kind));
                _docListRaw[kind] = raw;
            }
            var parsed = new List<(T Value, long Updated)>(raw.Count);
            for (var i = 0; i < raw.Count; i++) parsed.Add((Json.Read<T>(raw[i].Json), raw[i].Updated));
            if (typeof(T) == typeof(Game) || typeof(T) == typeof(LlmProfile)) _docListObj[kind] = parsed;
            return parsed;
        }
    }

    private (T Value, long Updated)? One<T>(string kind, string id) where T : class
    {
        lock (_lock)
        {
            if (typeof(T) == typeof(LlmProfile) && _docObj.TryGetValue($"{kind}:{id}", out var cachedObj))
                return cachedObj is null ? null : ((T)cachedObj, 0L);
            if (!_docRaw.TryGetValue((kind, id), out var raw))
            {
                raw = Query("SELECT json, updated FROM docs WHERE kind = $k AND id = $i", r => (r.GetString(0), r.GetInt64(1)), ("$k", kind), ("$i", id)) is [var x] ? x : null;
                _docRaw[(kind, id)] = raw;
            }
            if (raw is null)
            {
                if (typeof(T) == typeof(LlmProfile)) _docObj[$"{kind}:{id}"] = null;
                return null;
            }
            var val = Json.Read<T>(raw.Value.Json);
            if (typeof(T) == typeof(LlmProfile)) _docObj[$"{kind}:{id}"] = val;
            return (val, raw.Value.Updated);
        }
    }

    private void Remove(string kind, string id)
    {
        lock (_lock)
        {
            Exec("DELETE FROM docs WHERE kind = $k AND id = $i", ("$k", kind), ("$i", id));
            InvalidateDocKind(kind, id);
        }
        Changed?.Invoke();
    }

    public List<(Character Value, long Updated)> CharacterRows() => All<Character>(CharacterKind, "updated DESC, rowid DESC");
    public List<Character> Characters() => [.. CharacterRows().Select(x => x.Value)];
    public Character? Character(string id) => One<Character>(CharacterKind, id)?.Value;
    public void Save(Character c, long? updated = null) => Put(CharacterKind, c.Id, c.Validated(), updated);
    public void DeleteCharacter(string id) => Remove(CharacterKind, id);

    public List<Book> Books() => [.. All<Book>(BookKindName, "rowid DESC").Select(x => x.Value)];
    public Book? Book(string id) => One<Book>(BookKindName, id)?.Value;
    public void Save(Book b) => Put(BookKindName, b.Id, b);
    /// <summary>正在被存档使用的模组和故事书不能删，否则那局会缺资料。</summary>
    public void DeleteBook(string id)
    {
        var used = Games().Where(g => g.ModuleId == id || g.BookIds.Contains(id)).Select(g => g.Title).ToList();
        if (used.Count > 0) throw new CocException($"还有存档在使用它：{string.Join('、', used)}");
        Remove(BookKindName, id);
    }

    public List<Campaign> Campaigns() => [.. All<Campaign>(CampaignKind, "updated DESC, rowid DESC").Select(x => x.Value with { UpdatedAt = x.Updated })];
    public Campaign? Campaign(string id) => One<Campaign>(CampaignKind, id) is { } x ? x.Value with { UpdatedAt = x.Updated } : null;
    public void Save(Campaign c, long? updated = null) => Put(CampaignKind, c.Id, c, updated);
    public void DeleteCampaign(string id) => Remove(CampaignKind, id);

    public List<RandomTable> Tables() => [.. All<RandomTable>(TableKind, "rowid DESC").Select(x => x.Value)];
    public RandomTable? Table(string id) => One<RandomTable>(TableKind, id)?.Value;
    public void Save(RandomTable t) => Put(TableKind, t.Id, t);
    public void DeleteTable(string id) => Remove(TableKind, id);

    /// <summary>随程序附带的牌堆和随机表。</summary>
    public void InstallTables() => Transaction(() =>
    {
        foreach (var t in Json.Read<List<RandomTable>>(GameData.Text("tables.json"))) Save(t.Checked() with { CreatedAt = Now });
        return 0;
    });

    public List<Game> Games()
    {
        lock (_lock)
        {
            var rows = All<Game>(GameKind, "updated DESC, rowid DESC");
            var res = new List<Game>(rows.Count);
            for (var i = 0; i < rows.Count; i++) res.Add(rows[i].Value with { UpdatedAt = rows[i].Updated });
            return res;
        }
    }
    public Game? Game(string id) => One<Game>(GameKind, id) is { } x ? x.Value with { UpdatedAt = x.Updated } : null;
    public void Save(Game g, long? updated = null) => Put(GameKind, g.Id, g, updated);
    public void DeleteGame(string id) => Transaction(() =>
    {
        Exec("DELETE FROM events WHERE game = $g", ("$g", id));
        RemoveSetting($"room:{id}");
        RemoveSetting($"unsent:{id}");
        RemoveSetting($"usage:{id}");
        RemoveSetting($"notes:{id}");
        RemoveSetting($"world:{id}");
        RemoveSetting($"opened:{id}");
        Exec("DELETE FROM settings WHERE key LIKE $p", ("$p", $"recap:{id}:%"));
        _logCache.Remove(id);
        _logOrder.Remove(id);
        var prefix = $"recap:{id}:";
        foreach (var k in _settingRaw.Keys.Where(x => x.StartsWith(prefix, StringComparison.Ordinal)).ToList())
        {
            _settingRaw.Remove(k);
            foreach (var sk in _settingObj.Keys.Where(x => x.Key == k).ToList()) _settingObj.Remove(sk);
        }
        Remove(GameKind, id);
        return 0;
    });

    /// <summary>从指定序号处复制出一份新存档分支，原存档与日志保持不变。</summary>
    public Game BranchGame(string gameId, int upToSeq, string? title = null) => Transaction(() =>
    {
        var orig = Game(gameId) ?? throw new CocException("找不到这个存档");
        var all = Log(gameId);
        var ids = all.Where(e => e.Seq <= upToSeq).ToDictionary(e => e.Id, _ => Guid.NewGuid().ToString());
        // 回忆要指向新存档里的那一条
        var log = all.Where(e => e.Seq <= upToSeq).Select(e => (e is MemoryEvent { Memory: { EventId: { } from } m } x && ids.TryGetValue(from, out var to) ? x with { Memory = m with { EventId = to } } : e) with { Id = ids[e.Id] }).ToList();
        var now = Now;
        var nextTitle = (title?.Trim() is { Length: > 0 } t ? t : $"{orig.Title}（分支）");
        if (nextTitle.Length > 60) nextTitle = nextTitle[..60];
        var copy = orig with { Id = Guid.NewGuid().ToString(), Title = nextTitle, Story = orig.Story ?? (all.Count > 0 ? all[0].Id : null), CreatedAt = now, UpdatedAt = now };
        Save(copy, now);
        AddRaw(copy.Id, log);
        if (Setting<string>($"notes:{gameId}") is { } notes) SetSetting($"notes:{copy.Id}", notes);
        if (Setting<WorldNotes>($"world:{gameId}") is { } world) SetSetting($"world:{copy.Id}", world);
        return copy;
    });

    public List<LlmProfile> Profiles() => [.. All<LlmProfile>(ProfileKind, "rowid").Select(x => x.Value)];
    public LlmProfile? Profile(string id) => One<LlmProfile>(ProfileKind, id)?.Value;
    public void Save(LlmProfile p) => Put(ProfileKind, p.Id, p);
    public void DeleteProfile(string id) => Remove(ProfileKind, id);

    /// <summary>有没有角色卡、资料或存档</summary>
    public bool HasContent => Query("SELECT EXISTS (SELECT 1 FROM docs WHERE kind <> $k)", r => r.GetInt32(0), ("$k", ProfileKind))[0] == 1;

    // ---------- 事件 ----------

    public List<GameEvent> Log(string gameId)
    {
        lock (_lock)
        {
            if (_logCache.TryGetValue(gameId, out var cached)) return [.. cached];
            var loaded = Query("SELECT json FROM events WHERE game = $g ORDER BY seq", r => Json.Read<GameEvent>(r.GetString(0)), ("$g", gameId));
            CacheLog(gameId, loaded);
            return [.. loaded];
        }
    }

    private void CacheLog(string gameId, List<GameEvent> events)
    {
        _logOrder.Remove(gameId);
        if (_logCache.Count >= MaxLogCache && !_logCache.ContainsKey(gameId) && _logOrder.Count > 0)
        {
            var oldest = _logOrder[0];
            _logOrder.RemoveAt(0);
            _logCache.Remove(oldest);
        }
        _logCache[gameId] = events;
        _logOrder.Add(gameId);
    }

    /// <summary>追加事件。序号在事务内分配，同时追加也不会重号。</summary>
    public List<GameEvent> Append(string gameId, IReadOnlyList<GameEvent> items, string by) => Transaction(() =>
    {
        var last = _logCache.TryGetValue(gameId, out var cached) && cached.Count > 0 ? cached[^1].Seq
            : Query("SELECT COALESCE(MAX(seq), 0) FROM events WHERE game = $g", r => r.GetInt32(0), ("$g", gameId))[0];
        var added = items.Select(e => GameLog.Stamp(last++, e, by, e.Vis)).ToList();
        AddRaw(gameId, added);
        var ts = Now;
        Exec("UPDATE docs SET updated = $u WHERE kind = $k AND id = $i", ("$u", ts), ("$k", GameKind), ("$i", gameId));
        InvalidateDocKind(GameKind, gameId);
        return added;
    });

    internal void AddRaw(string gameId, IEnumerable<GameEvent> events)
    {
        lock (_lock)
        {
            using var cmd = _db.CreateCommand();
            cmd.CommandText = "INSERT INTO events (game, seq, json) VALUES ($g, $s, $j)";
            var pg = cmd.Parameters.Add("$g", SqliteType.Text);
            var ps = cmd.Parameters.Add("$s", SqliteType.Integer);
            var pj = cmd.Parameters.Add("$j", SqliteType.Text);
            pg.Value = gameId;
            cmd.Prepare();
            _logCache.TryGetValue(gameId, out var cached);
            foreach (var e in events)
            {
                ps.Value = e.Seq;
                pj.Value = Json.Write(e);
                cmd.ExecuteNonQuery();
                cached?.Add(e);
            }
        }
    }

    // ---------- 设置 ----------

    private static bool IsImmutableSetting<T>() =>
        typeof(T) == typeof(string) || typeof(T) == typeof(AiCoc.Core.Play.Prefs) || typeof(T) == typeof(AiCoc.Core.Play.GameUsage) || typeof(T) == typeof(long);

    public T? Setting<T>(string key)
    {
        lock (_lock)
        {
            var typedKey = (key, typeof(T));
            if (IsImmutableSetting<T>() && _settingObj.TryGetValue(typedKey, out var cached))
                return cached is null ? default : (T)cached;
            if (!_settingRaw.TryGetValue(key, out var raw))
            {
                raw = Query("SELECT json FROM settings WHERE key = $k", r => r.GetString(0), ("$k", key)) is [var j] ? j : null;
                _settingRaw[key] = raw;
            }
            if (raw is null)
            {
                if (IsImmutableSetting<T>()) _settingObj[typedKey] = null;
                return default;
            }
            var val = Json.Read<T>(raw);
            if (IsImmutableSetting<T>()) _settingObj[typedKey] = val;
            return val;
        }
    }

    public void SetSetting<T>(string key, T value)
    {
        var json = Json.Write(value);
        lock (_lock)
        {
            Exec("INSERT INTO settings (key, json) VALUES ($k, $j) ON CONFLICT (key) DO UPDATE SET json = $j", ("$k", key), ("$j", json));
            _settingRaw[key] = json;
            foreach (var sk in _settingObj.Keys.Where(x => x.Key == key).ToList()) _settingObj.Remove(sk);
            if (IsImmutableSetting<T>()) _settingObj[(key, typeof(T))] = value;
        }
    }

    public void RemoveSetting(string key)
    {
        lock (_lock)
        {
            Exec("DELETE FROM settings WHERE key = $k", ("$k", key));
            _settingRaw[key] = null;
            foreach (var sk in _settingObj.Keys.Where(x => x.Key == key).ToList()) _settingObj.Remove(sk);
        }
    }

    /// <summary>列出所有符合前缀的设置键与原始 JSON。</summary>
    public List<(string Key, string Json)> SettingsWithPrefix(string prefix) =>
        Query("SELECT key, json FROM settings WHERE key LIKE $p", r => (r.GetString(0), r.GetString(1)), ("$p", $"{prefix}%"));

    /// <summary>载入示例。已有的不重复添加，也不覆盖用户改过的内容。</summary>
    /// <summary>通用规则的示例是一本小规则书，其余为短模组和示例卡。</summary>
    public void InstallSamples(RuleSystem system = default) => Transaction(() =>
    {
        if (system == RuleSystem.Custom)
        {
            var rules = RulePack.Sample();
            if (Book(rules.Id) is null) Save(rules with { CreatedAt = Now });
            return 0;
        }
        var s = SampleSet.Load(system);
        foreach (var c in s.Characters)
            if (Character(c.Id) is null) Save(c);
        if (Book(s.Module.Id) is null) Save(s.Module with { CreatedAt = Now });
        return 0;
    });

    /// <summary>载入长篇原创示例模组（以及缺失的 COC 示例角色卡）。幂等，不覆盖已有内容。</summary>
    public void InstallLongSample() => Transaction(() =>
    {
        var s = SampleSet.Load(RuleSystem.Coc7);
        foreach (var c in s.Characters)
            if (Character(c.Id) is null) Save(c);
        foreach (var m in s.ExtraModules ?? [])
            if (Book(m.Id) is null) Save(m with { CreatedAt = Now });
        return 0;
    });
}
