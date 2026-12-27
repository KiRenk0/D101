using System.Diagnostics;
using System.Text;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;
using Xunit.Abstractions;

namespace AiCoc.Tests;

public class PerfTests(ITestOutputHelper output)
{
    private static List<GameEvent> BuildLongLog(int count, out List<Seat> seats)
    {
        seats =
        [
            new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai },
            new() { Id = "p1", Name = "甲", Control = Control.Local, Character = Character.Create("林默") },
            new() { Id = "p2", Name = "乙", Control = Control.Ai, Character = Character.Create("周岚") },
            new() { Id = "p3", Name = "丙", Control = Control.Remote, Character = Character.Create("顾长风") },
            new() { Id = "p4", Name = "丁", Control = Control.Remote, Character = Character.Create("苏白") },
        ];
        var list = new List<GameEvent>(count);
        var map = new BattleMap
        {
            Id = "m1", Title = "庄园", Width = 20, Height = 20,
            Rows = [.. Enumerable.Repeat(new string('.', 20), 20)],
            Fog = FogMode.Sight,
        };
        var seq = 0;
        list.Add(GameLog.Stamp(seq++, new SceneEvent("大厅", "昏暗的大厅里传来滴水声", "午夜"), Seat.KpId));
        list.Add(GameLog.Stamp(seq++, new MapEvent("m1")
        {
            Map = map, Active = true,
            Tokens = [new() { Id = "p1", Name = "林默", SeatId = "p1", X = 2, Y = 2 }, new() { Id = "f1", Name = "食尸鬼", X = 15, Y = 15 }],
            Explored = CellSet.Encode(20, 20, c => c.X < 6 && c.Y < 6),
            Visible = CellSet.Encode(20, 20, c => c.X < 4 && c.Y < 4),
        }, Seat.KpId));
        while (seq < count)
        {
            var pick = seq % 10;
            GameEvent ev = pick switch
            {
                0 or 1 or 2 or 3 => new MessageEvent(Channel.Narration, "KP", $"第 {seq} 段叙述：走廊尽头的油灯微微摇曳，潮湿的石墙上渗出水珠。"),
                4 => new MessageEvent(Channel.Say, "林默", $"我检查第 {seq} 处痕迹。") { By = "p1" },
                5 => new StatusEvent("p1", new() { Hp = 10 - (seq % 3), San = 60 - (seq % 5) }, $"变动 {seq}"),
                6 => new ClueEvent($"c{seq % 20}", $"线索 {seq % 20}", $"这是第 {seq} 条线索的内容。"),
                7 => new MemoryEvent(new($"mem{seq % 15}", MemoryKind.Promise, $"回忆 {seq}") { Who = ["p1", "p2"], Names = ["林默", "周岚"] }),
                8 => new WallEvent { Pin = new($"pin{seq % 15}", PinKind.Note, $"便签 {seq % 15}", seq % 10 * 100, seq % 5 * 100) },
                _ => new CombatEvent(new(1 + seq / 100, seq % 3, [new("p1", "林默", 60, "p1"), new("f1", "食尸鬼", 50, Hp: 12, HpMax: 12)])),
            };
            list.Add(GameLog.Stamp(seq++, ev, ev.By, ev.Vis));
        }
        return list;
    }

    private static BattleMap BuildMap60()
    {
        var rows = new List<string>(60);
        var edges = new List<MapEdge>();
        for (var y = 0; y < 60; y++)
        {
            var chars = new char[60];
            for (var x = 0; x < 60; x++)
            {
                chars[x] = (x % 12 == 6 && y % 5 != 2) ? '#' : ((x + y) % 13 == 0 ? '~' : '.');
            }
            rows.Add(new string(chars));
            for (var x = 0; x < 60; x += 6)
            {
                edges.Add(new(x, y, "w", y % 7 == 0 ? EdgeKind.Door : EdgeKind.Wall) { Open = y % 14 == 0 });
            }
        }
        return new() { Id = "m60", Title = "大迷宫", Width = 60, Height = 60, Rows = rows, Edges = edges, Fog = FogMode.Sight };
    }

    private static Book BuildBigBook(int chunksTarget)
    {
        var sb = new StringBuilder();
        var topics = new[] { "庄园", "秘室", "地下室", "图书室", "钟楼", "码头", "密教", "石板", "祭坛", "灯塔", "档案", "船长", "咒文", "银钥匙", "黑影", "迷雾" };
        for (var i = 0; i < chunksTarget; i++)
        {
            var t1 = topics[i % topics.Length];
            var t2 = topics[(i * 7 + 3) % topics.Length];
            sb.Append($"## 第{i + 1}节 {t1}与{t2}\n");
            for (var j = 0; j < 18; j++)
            {
                sb.Append($"在古老的{t1}深处，调查员发现了关于{t2}的残破手记（编号{i}-{j}）。stone key and shadow altar mark {i}_{j}。");
            }
            sb.Append('\n');
        }
        return new() { Id = "bigbook", Role = BookRole.Module, Kind = BookKind.Text, Title = "长篇测试模组", Text = sb.ToString() };
    }

    private void Measure(string name, Action act)
    {
        GC.Collect();
        GC.WaitForPendingFinalizers();
        GC.Collect();
        var allocBefore = GC.GetAllocatedBytesForCurrentThread();
        var sw = Stopwatch.StartNew();
        act();
        sw.Stop();
        var alloc = GC.GetAllocatedBytesForCurrentThread() - allocBefore;
        output.WriteLine($"[PERF] {name,-32} | {sw.Elapsed.TotalMilliseconds,9:F3} ms | {alloc / 1024.0,10:F1} KB");
    }

    [Fact]
    public async Task BenchmarkAll()
    {
        // Warmup
        _ = Retrieval.Tokenize("温暖测试 hello world 123");
        var warmMap = BuildMap60();
        var warmGrid = new MapGrid(warmMap);
        _ = warmGrid.Sees(new(0, 0), new(5, 5));

        // 1. 长局事件追加 + 状态读取 + HostTable.View + PublicView
        var baseLog = BuildLongLog(2000, out var seats);
        var lastSeq = baseLog[^1].Seq;
        Measure("1a. GameLog.Replay(2000)", () =>
        {
            for (var i = 0; i < 10; i++) _ = GameLog.Replay(seats, baseLog);
        });
        Measure("1b. Session append+State x100", () =>
        {
            var seq = lastSeq;
            var s = new Session(new()
            {
                Seats = seats, Log = baseLog, Library = new(null, []), Limits = _ => new(32000, 4000),
                Append = (items, by) => Task.FromResult<IReadOnlyList<GameEvent>>([.. items.Select(e => GameLog.Stamp(seq++, e, by, e.Vis))]),
                Chat = (_, _, _, _) => throw new InvalidOperationException(),
            });
            for (var i = 0; i < 100; i++)
            {
                s.Say("p1", Channel.Say, $"行动 {i}").GetAwaiter().GetResult();
                _ = s.State;
            }
        });
        var dir = Path.Combine(Path.GetTempPath(), $"aicoc-perf-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            using var store = new Store(new PathBuilder(dir).Db);
            var game = new Game { Id = "g1", Title = "压测局", Seats = seats };
            store.Save(game);
            store.Append("g1", baseLog, Seat.KpId);
            var services = new Services(store, new MemorySecrets(), new(new MockLlm((_, _) => new()), new MemorySecrets()));
            // 玩家视角 HostTable
            var playerSeats = seats.Select(x => x.Id == Seat.KpId ? x with { Control = Control.Ai } : x).ToList();
            var pg = new Game { Id = "g2", Title = "玩家压测", Seats = playerSeats };
            store.Save(pg);
            store.Append("g2", baseLog, Seat.KpId);
            var pt = new HostTable(services, "g2");
            // 注意：把 KP 改成 AI 后再测玩家视角（Mine 不含 kp）
            Measure("1c. HostTable player View x20", () =>
            {
                for (var i = 0; i < 20; i++)
                {
                    pt.Session.Say("p1", Channel.Say, $"测试 {i}").GetAwaiter().GetResult();
                    _ = pt.View;
                }
            });
            Measure("1d. HostTable PublicView x20", () =>
            {
                for (var i = 0; i < 20; i++) _ = pt.PublicView();
            });

            // 2. 流式输出热路径
            var sseSb = new StringBuilder();
            for (var i = 0; i < 1000; i++)
                sseSb.Append($"data: {{\"choices\":[{{\"index\":0,\"delta\":{{\"content\":\"字{i % 10}，\"}}}}]}}\n\n");
            var sseText = sseSb.ToString();
            Measure("2a. SseParser(1000 chunks)", () =>
            {
                var count = 0;
                var parser = new SseParser(_ => count++);
                for (var i = 0; i < sseText.Length; i += 32)
                    parser.Push(sseText.AsSpan(i, Math.Min(32, sseText.Length - i)));
                parser.End();
                Assert.Equal(1000, count);
            });
            Measure("2b. ToolBlockFilter x1000", () =>
            {
                var total = 0;
                var f = new ToolBlockFilter(t => total += t.Length);
                for (var i = 0; i < 1000; i++) f.Push("这一段是正常的叙述文字。");
                f.End();
                Assert.True(total > 0);
            });

            // 3. 60x60 战棋地图热路径
            var map = BuildMap60();
            var grid = new MapGrid(map);
            var mState = new MapState
            {
                Map = map,
                Tokens = [new() { Id = "p1", Name = "林默", SeatId = "p1", X = 1, Y = 1, Sight = 12 }],
                Explored = CellSet.Encode(60, 60, c => c.X < 40 && c.Y < 40),
                Visible = CellSet.Encode(60, 60, c => c.X < 15 && c.Y < 15),
            };
            Measure("3a. MapGrid.Path(60x60) x20", () =>
            {
                for (var i = 0; i < 20; i++)
                {
                    var p = grid.Path(new(1, 1), new(55, 55));
                    Assert.NotNull(p);
                }
            });
            Measure("3b. MapGrid.Reach(60x60,b=20) x10", () =>
            {
                for (var i = 0; i < 10; i++) _ = grid.Reach(new(2, 2), 20);
            });
            Measure("3c. MapGrid.View(r=12) x50", () =>
            {
                for (var i = 0; i < 50; i++) _ = grid.View(new(20, 20), 1, 12);
            });
            Measure("3d. MapGrid.Area(circle,8) x50", () =>
            {
                for (var i = 0; i < 50; i++) _ = grid.Area("circle", new(20, 20), 8);
            });
            Measure("3e. CellSet.Has(3600x20)", () =>
            {
                var hits = 0;
                for (var k = 0; k < 20; k++)
                    for (var y = 0; y < 60; y++)
                        for (var x = 0; x < 60; x++)
                            if (CellSet.Has(mState.Explored, 60, new(x, y))) hits++;
                Assert.True(hits > 0);
            });
            Measure("3f. MapState.Look(60x60) x10", () =>
            {
                for (var i = 0; i < 10; i++) _ = mState.Look();
            });
            Measure("3g. MapState.Public(60x60) x20", () =>
            {
                for (var i = 0; i < 20; i++) _ = mState.Public();
            });
            var mapLog = new List<GameEvent>();
            for (var i = 0; i < 40; i++)
            {
                var nextTokens = new List<MapToken> { new() { Id = "p1", Name = "林默", SeatId = "p1", X = 1 + (i % 10), Y = 1 + (i % 5) } };
                mapLog.Add(GameLog.Stamp(i, new MapEvent("m60")
                {
                    Map = i == 0 ? map : null, Active = i == 0, Tokens = nextTokens,
                    Explored = CellSet.Encode(60, 60, c => c.X < 20 + i / 2 && c.Y < 20 + i / 2),
                    Visible = CellSet.Encode(60, 60, c => c.X < 10 + i / 2 && c.Y < 10 + i / 2),
                }, Seat.KpId));
            }
            Measure("3h. MapFog.Party(40 ev) x10", () =>
            {
                for (var i = 0; i < 10; i++) _ = MapFog.Party(mapLog);
            });

            // 4. 长文档 BM25 检索与建库
            var book = BuildBigBook(500);
            var chunks = Retrieval.SplitChunks(book.Text);
            Measure("4a. Retrieval.Tokenize(big)", () => _ = Retrieval.Tokenize(book.Text));
            Bm25? idx = null;
            Measure("4b. Bm25 build(500 chunks)", () => idx = new Bm25(chunks));
            Measure("4c. Bm25.Search x200", () =>
            {
                for (var i = 0; i < 200; i++)
                {
                    var h = idx!.Search("庄园 秘室 银钥匙 stone altar", 5);
                    Assert.NotEmpty(h);
                }
            });
            Measure("4d. new Library(bigBook)", () => _ = new Library(book, []));

            // 5. SQLite 存储与高频读取
            var dbItems = Enumerable.Range(0, 500).Select(i => new MessageEvent(Channel.Narration, "KP", $"数据库压测文本 {i}")).ToList();
            Measure("5a. Store.Append(500)", () => store.Append("g1", dbItems, Seat.KpId));
            Measure("5b. Store.Log(2500) x5", () =>
            {
                for (var i = 0; i < 5; i++) _ = store.Log("g1");
            });
            store.SetSetting("prefs", new Prefs());
            var prof = new LlmProfile { Id = "prof1", Name = "测试", Kind = ProviderKind.Openai, BaseUrl = "http://localhost", Model = "m" };
            store.Save(prof);
            Measure("5c. Store.Setting/Profile x1000", () =>
            {
                for (var i = 0; i < 1000; i++)
                {
                    _ = store.Setting<Prefs>("prefs");
                    _ = store.Profile("prof1");
                    _ = store.Games();
                }
            });

            // 6. 联机同步 RoomHost.Sync
            var syncLog = BuildLongLog(2000, out var syncSeats);
            var sentBytes = 0;
            var host = new RoomHost(new()
            {
                Save = new() { Code = "123456" }, SaveChanged = () => { },
                Send = (_, data) => sentBytes += data.Length, Kick = _ => { },
                Title = () => "压测", BaseSeats = () => syncSeats, Seats = () => syncSeats,
                Log = () => syncLog, Busy = () => false,
                Approve = (_, _, _) => Task.FromResult(true),
                Assign = (_, _, _) => Task.CompletedTask,
                Act = (_, _) => Task.CompletedTask,
            });
            for (var p = 1; p <= 4; p++)
            {
                var cid = $"c{p}";
                host.Connect(cid, "127.0.0.1");
                await host.Message(cid, Json.Write(new JoinMsg(GuestMsg.Version, "123456", $"P{p}", null, 0)));
                var seatId = $"p{p}";
                if (p >= 3) await host.Message(cid, Json.Write(new SitMsg(seatId, null)));
                else await host.Message(cid, Json.Write(new SpectateMsg()));
            }
            Measure("6. RoomHost.Sync(2000,4p) x50", () =>
            {
                var seq = syncLog[^1].Seq;
                for (var i = 0; i < 50; i++)
                {
                    syncLog.Add(GameLog.Stamp(seq++, new MessageEvent(Channel.Narration, "KP", $"同步消息 {i}"), Seat.KpId));
                    host.Sync();
                }
            });
            Assert.True(sentBytes > 0);
        }
        finally
        {
            try { Directory.Delete(dir, true); } catch { }
        }
    }

    [Fact]
    public void RandomMapsPathMatchesReferenceDijkstra()
    {
        var rng = new Random(20261227);
        (int X, int Y)[] steps = [(0, -1), (1, 0), (0, 1), (-1, 0), (1, -1), (1, 1), (-1, 1), (-1, -1)];
        for (var trial = 0; trial < 100; trial++)
        {
            var w = rng.Next(6, 22);
            var h = rng.Next(6, 22);
            var rows = new List<string>(h);
            var edges = new List<MapEdge>();
            for (var y = 0; y < h; y++)
            {
                var c = new char[w];
                for (var x = 0; x < w; x++)
                {
                    var r = rng.Next(100);
                    c[x] = r < 18 ? '#' : r < 24 ? 'o' : r < 40 ? '~' : '.';
                }
                rows.Add(new string(c));
                for (var x = 0; x < w; x++)
                {
                    if (rng.Next(100) < 12) edges.Add(new(x, y, "w", rng.Next(3) == 0 ? EdgeKind.Door : EdgeKind.Wall) { Open = rng.Next(2) == 0 });
                    if (rng.Next(100) < 12) edges.Add(new(x, y, "n", rng.Next(3) == 0 ? EdgeKind.Door : EdgeKind.Wall) { Open = rng.Next(2) == 0 });
                }
            }
            var map = new BattleMap { Id = $"r{trial}", Width = w, Height = h, Rows = rows, Edges = edges };
            var grid = new MapGrid(map);
            var start = new Cell(rng.Next(w), rng.Next(h));
            var goal = new Cell(rng.Next(w), rng.Next(h));

            // Reference Dijkstra using exact original tie-breaking
            bool Inside(Cell c) => c.X >= 0 && c.Y >= 0 && c.X < w && c.Y < h;
            bool Pass(Cell c) => Inside(c) && rows[c.Y][c.X] is not ('#' or 'o' or '?');
            bool Shut(Cell c, int dx, int dy) => edges.Any(e =>
                (e.Kind != EdgeKind.Door || !e.Open) &&
                (dx != 0 ? e.Side == "w" && e.X == (dx > 0 ? c.X + 1 : c.X) && e.Y == c.Y
                         : e.Side == "n" && e.X == c.X && e.Y == (dy > 0 ? c.Y + 1 : c.Y)));
            bool Step(Cell c, int dx, int dy)
            {
                var to = new Cell(c.X + dx, c.Y + dy);
                if (!Pass(to)) return false;
                if (dx == 0 || dy == 0) return !Shut(c, dx, dy);
                Cell hc = new(c.X + dx, c.Y), vc = new(c.X, c.Y + dy);
                bool Corner(Cell x) => Inside(x) && rows[x.Y][x.X] is not ('#' or '?');
                return Corner(hc) && Corner(vc) && !Shut(c, dx, 0) && !Shut(c, 0, dy) && !Shut(hc, 0, dy) && !Shut(vc, dx, 0);
            }
            MapPath? RefPath()
            {
                if (!Pass(goal)) return null;
                const int unit = 4096;
                var best = new Dictionary<Cell, int> { [start] = 0 };
                var from = new Dictionary<Cell, Cell>();
                var done = new HashSet<Cell>();
                var q = new PriorityQueue<Cell, (int, int)>();
                q.Enqueue(start, (0, 0));
                while (q.TryDequeue(out var c, out _))
                {
                    if (!done.Add(c)) continue;
                    if (c == goal) break;
                    foreach (var (dx, dy) in steps)
                    {
                        if (!Step(c, dx, dy)) continue;
                        var to = new Cell(c.X + dx, c.Y + dy);
                        var rough = rows[to.Y][to.X] == '~';
                        var cost = best[c] + (rough ? 2 : 1) * unit + (dx != 0 && dy != 0 ? 1 : 0);
                        if (best.TryGetValue(to, out var old) && old <= cost) continue;
                        best[to] = cost;
                        from[to] = c;
                        q.Enqueue(to, (cost, to.Y * w + to.X));
                    }
                }
                if (!done.Contains(goal)) return null;
                var cells = new List<Cell>();
                for (var cur = goal; cur != start; cur = from[cur]) cells.Add(cur);
                cells.Reverse();
                return new(best[goal] / unit, cells);
            }

            var expected = RefPath();
            var actual = grid.Path(start, goal);
            if (expected is null) Assert.Null(actual);
            else
            {
                Assert.NotNull(actual);
                Assert.Equal(expected.Cost, actual!.Cost);
                Assert.Equal(expected.Cells, actual.Cells);
            }
        }
    }

    private sealed class PathBuilder(string dir)
    {
        public string Db => Path.Combine(dir, "perf.db");
    }
}
