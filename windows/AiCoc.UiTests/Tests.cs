using System.IO;
using System.Windows;
using System.Windows.Controls;
using AiCoc.App;
using AiCoc.App.Pages;
using AiCoc.Core;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using AiCoc.Tests;
using SeatControl = AiCoc.Core.Control;
using ThemeMode = AiCoc.Core.Play.ThemeMode;
using static AiCoc.UiTests.Driver;

namespace AiCoc.UiTests;

/// <summary>用法：AiCoc.UiTests 截图目录。数据写在临时目录，结束后删除。</summary>
internal static class Tests
{
    private const string Mate = "跑团里扮演调查员";
    private static readonly string Setup = string.Concat(Enumerable.Repeat("setup-0", 140));
    private static int _kp;
    /// <summary>模拟的 GitHub 最新版本</summary>
    private static string _latest = "v0.0.1";
    private static bool _broken, _failNext;

    [STAThread]
    private static int Main(string[] args)
    {
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        Shots = args.Length > 0 ? args[0] : Path.GetFullPath("shots");
        var data = Directory.CreateTempSubdirectory("aicoc-ui-").FullName;
        var mock = new MockLlm(Script);
        var code = Program.Run(data, mock, shell =>
        {
            shell.WindowStartupLocation = WindowStartupLocation.Manual;
            (shell.Left, shell.Top, shell.ShowActivated, shell.ShowInTaskbar) = (-20000, 0, false, false);
            shell.Loaded += async (_, _) =>
            {
                try
                {
                    await Settle(500);
                    await All(mock, data);
                }
                catch (Exception e)
                {
                    Check("流程完成", false, e.ToString());
                    try
                    {
                        await Shot("failure");
                    }
                    catch (Exception x)
                    {
                        Console.WriteLine(x.Message);
                    }
                }
                var log = Path.Combine(data, "error.log");
                Check("没有未处理的错误", !File.Exists(log), File.Exists(log) ? File.ReadAllText(log) : "");
                shell.Close();
            };
        });
        Directory.Delete(data, true);
        return code != 0 ? code : ExitCode;
    }

    private static Reply Script(Seen r, int n)
    {
        if (r.Path.Contains("api.github.com")) return new(Raw: AiCoc.Core.Json.Write(new { tag_name = _latest, body = "## 更新内容\n- 新增检查更新\n- 修正 **若干** 问题\n\n## 下载\n略", assets = new[] { "D101-9.9.9-win-setup.exe", "D101-9.9.9-win-portable.zip" }
            .Select(name => new { name, size = Setup.Length, digest = "sha256:" + Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(Setup))), browser_download_url = $"https://github.com/KiRenk0/D101/releases/download/v9.9.9/{name}" }) }));
        if (r.Path.Contains("/releases/download/")) return new(Raw: _broken ? Setup.Replace('0', '1') : Setup, DelayMs: 20);
        if (r.Body.Length == 0) return new(Raw: """{"data":[{"id":"mock-1"},{"id":"mock-2"}]}""");
        if (_failNext)
        {
            _failNext = false;
            return new(Status: 400, Raw: """{"error":{"message":"模拟故障"}}""");
        }
        var messages = r.Json["messages"]!.AsArray();
        var system = messages[0]!["content"]!.ToString();
        var tool = (string)messages[^1]!["role"]! == "tool";
        if (system.Contains("连接测试")) return new(Calls: [("roll_dice", """{"expr":"1D6"}""")]);
        if (system.Contains("的助理")) return tool ? new("陈阿四躲在**储油室**。") : new(Calls: [("lookup_module", """{"query":"陈阿四"}""")]);
        if (system.Contains(Mate)) return new("顾长风按住腰间的枪套，侧身挡在门边。");
        if (system.Contains("你帮跑团玩家想")) return new("- 向徐老栓打听井绳的来历\n- 举灯照一照渡口的水面\n- 把旧收条和石碑上的字对一对\n- 先退到屋檐下，看看有没有人跟来");
        if (system.Contains("上次讲到")) return new("上次大家在青渚渡口遇到了徐老栓，得到了三枚镇水铜楔。");
        if (system.Contains("跑团地图的图片")) return new("""{"rooms":[{"name":"前厅","from":"A1","to":"H10"},{"name":"书房","from":"I1","to":"T10"}],"doors":[{"at":"H5","side":"e","kind":"door"},{"at":"ZZ9","side":"e"}],"terrain":[{"kind":"obstacle","from":"D4","to":"E5"}],"labels":[{"at":"B2","text":"壁炉"}]}""");
        if (system.Contains("战役档案")) return new("## 已知事实\n- 水闸下有青石碑\n## 人物关系\n- 徐老栓赠予铜楔\n## 遗留线索\n- 异常水样去向");
        if (system.Contains("设计一名调查员")) return new("""{"name":"周岚","age":28,"gender":"女","occupation":"记者","residence":"上海","birthplace":"苏州","backstory":"追查失踪案。","items":["相机"]}""");
        if (system.Contains("分配技能点")) return new("""{"occupation":{"侦查":50,"话术":40},"interest":{"聆听":30}}""");
        if (system.Contains("规则书的片段里整理要点")) return new("""{"dice":"2d6","low":false,"target":9,"hp":12,"stats":{"体魄":1,"身手":1},"skills":{"搏斗":0},"resources":[{"name":"灯油","max":3,"rest":"long"}],"summary":"掷 2D6 加属性。"}""");
        if (system.Contains("# 规则书")) return tool ? new("灯芯跳了一下，门闩松开了。")
            : new("门后传来脚步声。", [("lookup_rules", """{"query":"检定"}"""), ("request_check", """{"character":"许灯","name":"体魄","reason":"推门"}""")]);
        if (system.Contains("地下城主")) return tool ? new("地精尖叫着退向活板门，铃铛响成一片。")
            : new("磨坊里弥漫着面粉。", [("request_check", """{"character":"布琳·石炉","name":"察觉","dc":12,"advantage":1,"reason":"地上的面粉"}"""), ("attack", """{"character":"布琳·石炉","weapon":"硬头锤","target":"地精","target_ac":13}"""),
                ("npc_attack", """{"character":"布琳·石炉","npc":"地精","attack":"弯刀","to_hit":4,"damage":"1D6+2"}"""), ("update_status", """{"character":"布琳·石炉","resources":{"1环法术位":-1},"add_conditions":["祝福"]}""")]);
        if (tool) return new("木板上的湿脚印从水里一直延伸到灯塔方向，没有返回的痕迹。\n\n*咚。咚。* 远处的闷响又近了一些。");
        return ++_kp switch
        {
            1 => new("渡船靠岸时，雾已经漫过了栈桥。码头上空无一人，只有远处传来缓慢而沉闷的响声，像有人在厚墙后面拍手。", [("set_scene", """{"title":"白礁码头","time":"1925年10月17日 傍晚","description":"浓雾，无人迎接。"}""")]),
            2 => new("你蹲下身，提灯凑近木板。", [("request_check", """{"investigator":"沈砚秋","skill":"侦查","reason":"查看码头木板"}"""), ("san_check", """{"investigator":"沈砚秋","loss":"1/1D3","reason":"脚印没有脚趾"}"""), ("give_clue", """{"title":"湿脚印","text":"从水里上岸，走向灯塔，没有返回。"}""")]),
            _ => new("雾更浓了。"),
        };
    }

    /// <summary>一直处理掷骰与幸运询问，直到这一轮结束。</summary>
    private static async Task PlayOut()
    {
        for (var quiet = 0; quiet < 4;)
        {
            if (Has("接受失败")) await Click("接受失败");
            else if (Has("掷骰")) await Click("掷骰");
            else if (Has("停止")) await Settle(40);
            else
            {
                quiet++;
                await Settle(40);
                continue;
            }
            quiet = 0;
        }
    }
    private static async Task Send(string text)
    {
        await Fill("输入内容", text);
        await Click("发送");
    }

    private static async Task All(MockLlm mock, string data)
    {
        var s = Program.Services;

        // ---------- 设置 ----------
        await Shot("home-empty");
        await Click("设置");
        await Click("添加接口");
        await Choose("服务商", "DeepSeek");
        Check("选服务商后带出地址", (await Find<TextBox>("接口地址")).Text == "https://api.deepseek.com/v1");
        await Fill("接口地址", "http://mock/v1");
        Driver.All<Wpf.Ui.Controls.PasswordBox>().Single().Password = "E2E-SECRET-KEY";
        await Click("保存");
        await UntilText("请填写模型名");
        Check("保存失败时对话框不关闭", Has("测试连接"));
        await Click("获取列表");
        await UntilText("找到 2 个模型");
        await Fill("模型", "mock-1");
        await Click("测试连接");
        await UntilText("可以主持游戏");
        await Choose("思考", "开启");
        await Choose("思考强度", "高");
        await UntilText("取决于服务商");
        await Click("测试连接");
        await Until(() => (string?)mock.Requests[^1].Json["reasoning_effort"] == "high", "思考强度随请求发送");
        await Shot("profile");
        await Click("保存");
        await Until(() => s.Store.Profiles().Count == 1, "接口已保存");
        Check("密钥用于请求", mock.Requests[^1].Headers.Contains("E2E-SECRET-KEY"));
        Check("密钥没有明文落盘", !Directory.GetFiles(data).Any(f => Read(f).Contains("E2E-SECRET-KEY")));
        await Until(() => !Has("测试连接"), "对话框关闭");
        await Shot("settings");
        await FontChoices(s);
        await Updates(s, mock, data);

        // ---------- 角色卡 ----------
        await Click("跑团");
        await Click("载入示例模组和角色");
        await Shot("samples");
        await Click("载入 COC7 示例");
        await Click("角色卡");
        await UntilText("沈砚秋");
        await Shot("characters");
        await Click("AI 车卡");
        await Click("开始车卡");
        await UntilText("由程序按它的意图调整");
        Check("AI 车卡进入核对页", (await Find<TextBox>("姓名")).Text == "周岚");
        await Shot("review");
        await Click("保存角色卡");
        await Until(() => s.Store.Characters().Count == 3, "保存 AI 角色");
        await Click("沈砚秋");
        await Fill("敏捷", "80");
        Check("改敏捷会带动闪避初始值以外的显示", Texts().Contains("40 / 16"));
        await Shot("character");
        await Click("返回");
        await UntilText("放弃未保存的修改？");
        await Click("放弃");
        await UntilText("可导入 Excel");
        Check("放弃后没有写入", s.Store.Character("sample-shen")!.Attrs.DEX == 60);
        await Click("手动车卡");
        await Shot("create1");
        await Click("快速分配");
        await Click("确定属性，下一步");
        await UntilText("信用评级须在 9–30 之间");
        await Fill("姓名", "阿秋");
        await Fill("信用评级职业点", "20");
        await Until(() => !Texts().Contains("信用评级须在 9–30"), "分配合规");
        await Shot("create2");
        await Click("保存角色卡");
        await Click("确定");
        await Until(() => s.Store.Characters().Any(c => c.Name == "阿秋"), "手动卡保存");

        // ---------- 资料库 ----------
        await Click("资料库");
        await Click("雾钟（示例模组）");
        Check("模组正文默认隐藏", !Texts().Contains("听钟的") && Has("显示内容"));
        await Shot("book");

        // ---------- AI 主持 ----------
        await Click("跑团");
        await Click("新开一局");
        await Choose("角色卡", "沈砚秋（记者）");
        await Click("添加一名");
        await Choose("角色卡", "顾长风（私家侦探）", 1);
        await Choose("模组", "雾钟（示例模组）");
        await Shot("new");
        await Click("开始");
        await Click("开始故事");
        await UntilText("像有人在厚墙后面拍手");
        await PlayOut();
        await Send("我提灯检查码头的木板");
        await Until(() => Has("掷骰"), "掷骰确认");
        await Shot("gate");
        await PlayOut();
        var page = Texts();
        Check("AI 队友先行动", page.IndexOf("按住腰间的枪套", StringComparison.Ordinal) is > 0 and var a && a < page.IndexOf("提灯凑近木板", StringComparison.Ordinal));
        Check("检定、理智、线索与后续叙述", new[] { "沈砚秋　侦查", "理智检定", "发现线索　湿脚印", "一直延伸到灯塔方向" }.All(page.Contains));
        Check("AI 队友的请求不含模组真相", mock.Requests.Where(r => r.Body.Contains(Mate)).All(r => !r.Body.Contains("陈阿四")));
        foreach (var (theme, mode) in new[] { (ThemeName.Archive, ThemeMode.Light), (ThemeName.Archive, ThemeMode.Dark), (ThemeName.Mythos, ThemeMode.Auto), (ThemeName.Plain, ThemeMode.Light), (ThemeName.Plain, ThemeMode.Dark) })
        {
            s.SetPrefs(s.Prefs with { Theme = theme, Mode = mode });
            await Shot($"play-{theme}-{mode}".ToLowerInvariant());
        }
        s.SetPrefs(s.Prefs with { Theme = ThemeName.Archive, Mode = ThemeMode.Light, UiFont = "SimHei", TextFont = "KaiTi" });
        await Shot("fonts-play");
        s.SetPrefs(s.Prefs with { UiFont = "", TextFont = "" });
        Shell.Current.Width = 960;
        await Shot("play-narrow");
        Shell.Current.Width = 1280;
        await Click("线索");
        await Shot("clues");
        var san = s.Store.Games()[0].Id;
        await Send("我朝雾里喊了一声");
        await PlayOut();
        await UntilText("雾更浓了");
        // 撤回最近一次发言
        var speech = Driver.All<TextBlock>().Last(t => new System.Windows.Documents.TextRange(t.ContentStart, t.ContentEnd).Text.Contains("喊了一声"));
        await ClickUndoNear(speech);
        await Click("撤回");
        await Until(() => !Texts().Contains("喊了一声"), "撤回");
        await Settle();
        Check("撤回自己的发言后，原文回到输入框", (await Find<TextBox>("输入内容")).Text == "我朝雾里喊了一声");
        await Fill("输入内容", "我朝雾里喊了两声");
        await Click("只让 KP 知道");
        (await Find<CheckBox>("只让 KP 知道")).IsChecked = true;
        await Click("返回");
        await Click("雾钟（示例模组）");
        await UntilText("一直延伸到灯塔方向");
        Check("没发出的文字留到下次打开", (await Find<TextBox>("输入内容")).Text == "我朝雾里喊了两声");
        await Fill("输入内容", "");
        await Until(() => s.Store.Setting<Unsent>($"unsent:{san}") is null, "清空后不再保留");
        Check("重新打开后进度与撤回都在", !Texts().Contains("喊了一声") && s.Store.Log(san).OfType<RetractEvent>().Any());
        await Click("结团");
        await Click("结算");
        await UntilText("已写回角色卡");
        await Shot("end");
        await Click("关闭");
        await Click("结团");
        Check("再打开结团页时显示上次结果", Texts().Contains("已写回角色卡") && Driver.All<System.Windows.Controls.Primitives.ButtonBase>().Count(b => NameOf(b) == "结算") == 1);
        await Click("结算");
        await Until(() => !Has("结算"), "都已结算");
        var used = GameLog.Replay(s.Store.Game(san)!.Seats, s.Store.Log(san)).Status["p1"].Ticked.Contains("侦查");
        Check("结算后列出成长结果，不再列为可成长", Texts().Contains("侦查：掷") == used && !Texts().Contains("可成长"), $"侦查{(used ? "成功" : "失败")}");
        await Shot("end-again");
        await Click("关闭");

        // ---------- 真人 KP ----------
        await Click("返回");
        await Click("新开一局");
        await Click("我当 KP");
        await Choose("角色卡", "顾长风（私家侦探）");
        await Choose("模组", "雾钟（示例模组）");
        await Click("开始");
        await Send("你在雾里醒来。");
        await UntilText("你在雾里醒来。");
        await Click("让他们行动");
        await UntilText("按住腰间的枪套");
        await Click("暗骰，只有我知道结果");
        await Click("要求检定");
        await UntilText("仅 KP 可见");
        await Shot("kp");
        await Click("助理");
        await Fill("向助理提问", "守塔人在哪");
        await Click("提问");
        await UntilText("储油室");
        await Shot("helper");
        await Click("模组");
        Check("可以浏览模组", (await Find<TextBox>("模组正文")).Text.Contains("听钟的"));
        await Shot("module");

        // ---------- 开房 ----------
        await Click("开房");
        await Fill("端口", "38941");
        await Click("打开房间");
        await Click("添加空位");
        var code = (await Find<TextBlock>("房间码")).Text;
        await UntilText("空位 2　空位");
        await Shot("room");
        await Click("关闭");
        using (var guest = new RoomGuest(new("127.0.0.1", 38941, code, "小李")))
        {
            await UntilText("请求加入这一局");
            await Shot("join-request");
            await Click("同意");
            await Until(() => guest.Status == GuestStatus.Lobby, "选座");
            guest.Sit("p2", s.Store.Character("sample-shen"));
            await Until(() => guest.Status == GuestStatus.Playing, "入座");
            await UntilText("房间 1 人");
            guest.Act(new SayMsg(Channel.Say, "有人吗"));
            await UntilText("“有人吗”");
            Check("房主界面：审批、入座、收发", true);
        }
        Shell.Current.Close();
        await UntilText("离开并关闭房间？");
        Shell.Current.Close();
        await Click("取消");
        await Until(() => !Texts().Contains("离开并关闭房间？"), "确认框关闭");
        Check("正在开房时，关窗口前先问一次", Shell.Current.IsVisible && Has("返回"));
        await Click("返回");
        await UntilText("离开并关闭房间？");
        await Click("确定");
        await UntilText("新开一局");

        // ---------- 加入别人的房间 ----------
        var game = new Core.Data.Game { Id = "lan", Title = "远方的局", Seats = [new() { Id = Seat.KpId, Name = "KP" }, new() { Id = "p1", Name = "空位", Control = SeatControl.Remote }] };
        s.Store.Save(game);
        using (var host = new HostTable(s, "lan"))
        {
            host.OpenRoom(38942);
            await Click("加入房间");
            await Fill("房间地址", "127.0.0.1:38942");
            await Fill("房间码", host.RoomSave!.Code);
            await Fill("你的称呼", "小王");
            await Click("加入");
            await Until(() => host.Joins.Count > 0, "加入请求");
            host.Joins[0].Reply(true);
            await Choose("自带的角色卡", "阿秋");
            await Shot("lobby");
            await Click("坐这里");
            await host.Session.Narrate("远处传来钟声。");
            await UntilText("远处传来钟声。");
            await Send("我听听看");
            await Until(() => host.View.Log.OfType<MessageEvent>().Any(e => e.Text == "我听听看"), "发言送达");
            await host.CloseRoom();
            await UntilText("与房主断开了连接");
            Check("加入者界面：入座、收发、断线提示", true);
            await Shot("guest-offline");
            await Click("返回");
        }

        // ---------- 同设备多人 ----------
        s.Store.Save(new Core.Data.Game
        {
            Id = "share", Title = "同桌", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Ai },
                new() { Id = "p1", Name = "甲", Character = s.Store.Character("sample-shen") }, new() { Id = "p2", Name = "乙", Character = s.Store.Character("sample-gu") }],
        });
        s.Store.Append("share", [new MessageEvent(Channel.Narration, "KP", "SEALED_TEXT") { Vis = Core.Visibility.For("p1") }], Seat.KpId);
        await Click("跑团");
        await Click("同桌");
        await UntilText("有一条只给 沈砚秋 的内容");
        Check("共用屏幕时私密内容先遮住", !Texts().Contains("SEALED_TEXT"));
        await Click("我是本人，查看");
        await UntilText("SEALED_TEXT");
        await Choose("发言角色", "顾长风");
        await Send("我去敲门");
        await UntilText("我去敲门");
        Check("可以切换发言角色", s.Store.Log("share").OfType<MessageEvent>().Last() is { By: "p2" });
        await Shot("shared");
        await Click("返回");
        await V05Flow(s);
        await V06Flow(s);
        await V07Flow(s);
        await V08Flow(s);
        await V09Flow(s, data);
        await V11Flow(s);
        await V12Flow(s);
        await V13Flow(s);
        await Systems(s);
    }

    /// <summary>0.7 战斗算得准：常用检定固定到输入框上方、战斗序列按 KP/玩家视角显示敌人数值/伤势。</summary>
    /// <summary>0.8 长团：长篇示例、战役延续、无剧透“上次讲到”、私人笔记、人物地点、图片手书、搜索跳转、存档分支。</summary>
    private static async Task V08Flow(Services s)
    {
        // 长篇示例模组
        await Click("跑团");
        s.Store.InstallLongSample();
        Check("长篇示例模组已入库", s.Store.Book("sample-manor") is { Text.Length: > 5000 });

        // 战役创建与延续
        await Click("战役");
        await Click("新建战役");
        await Fill("战役名称", "江南水脉");
        await Fill("已知事实（每行一条）", "耳纹与水脉异象相关");
        await Click("保存");
        await UntilText("江南水脉");
        var camp = s.Store.Campaigns().Single(c => c.Title == "江南水脉");
        var c1 = s.Store.Character("sample-shen")!;
        const string gid = "v08-long";
        s.Store.Save(new AiCoc.Core.Data.Game
        {
            Id = gid, Title = "青潮长团", ModuleId = "sample-manor", CampaignId = camp.Id,
            Seats = [new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Ai }, new() { Id = "p1", Name = "我", Control = SeatControl.Local, Character = c1 }],
        });
        s.Store.Append(gid,
        [
            new SceneEvent("青渚渡口", "雾气初起", "戌时"),
            new MessageEvent(Channel.Npc, "徐老栓", "别碰井边的湿绳。"),
            new ClueEvent("c08", "旧收条", "光绪二十二年沉碑"),
            new SummaryEvent(3, "SECRET_SUMMARY_NO_SPOILER"),
        ], Seat.KpId);
        // 写入 5 天前打开记录以触发自动回顾提示
        s.Store.SetSetting($"opened:{gid}", AiCoc.Core.Data.Store.Now - 5L * 86_400_000L - 5000);
        await Click("跑团");
        await Until(() => Has("青潮长团"), "存档列表刷新");
        await Click("青潮长团");
        await UntilText("距离上次游玩已过 5 天");
        await Click("查看回顾");
        await UntilText("上次大家在青渚渡口遇到了徐老栓");
        Check("上次讲到不含 KP 摘要剧透", !Texts().Contains("SECRET_SUMMARY_NO_SPOILER"));
        await Shot("v08-recap");
        await Click("关闭");
        await Until(() => !Has("重新生成"), "关闭回顾弹窗");

        // 私人笔记与人物地点
        await Click("笔记");
        await Fill("私人笔记", "先找温医师核对药方");
        await Until(() => s.Store.Setting<string>($"notes:{gid}") == "先找温医师核对药方", "私人笔记自动保存", 4000);
        await Click("人物地点");
        await UntilText("徐老栓");
        await UntilText("青渚渡口");
        await Shot("v08-world");

        // 图片手书（16×16 JPEG）
        byte[] jpeg;
        {
            var bmp = System.Windows.Media.Imaging.BitmapSource.Create(16, 16, 96, 96, System.Windows.Media.PixelFormats.Bgr24, null, new byte[16 * 16 * 3], 48);
            var enc = new System.Windows.Media.Imaging.JpegBitmapEncoder { QualityLevel = 80 };
            enc.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bmp));
            using var ms = new MemoryStream();
            enc.Save(ms);
            jpeg = ms.ToArray();
        }
        var dataUrl = $"data:image/jpeg;base64,{Convert.ToBase64String(jpeg)}";
        s.Store.Append(gid, [new HandoutEvent("h08", "渡口旧船票", "背面积着水渍", dataUrl)], Seat.KpId);
        // 重新打开存档让手书进入当前视图
        await Click("返回");
        await Click("青潮长团");
        await UntilText("渡口旧船票");
        await Click("线索");
        await UntilText("渡口旧船票");
        await Shot("v08-handout");

        // 搜索记录与跳转
        await Click("搜索");
        await Fill("搜索记录", "船票");
        await UntilText("1 条");
        await Click("关闭搜索");

        // 行动灵感：点一条放进输入框，不直接发送；写了内容时接在后面
        var logged = s.Store.Log(gid).Count;
        await Click("行动灵感");
        await UntilText("举灯照一照渡口的水面");
        await Shot("v10-ideas");
        await Click("举灯照一照渡口的水面");
        await Click("向徐老栓打听井绳的来历");
        Check("灵感放进输入框且没有发送", Driver.All<TextBox>().Any(b => b.Text == "举灯照一照渡口的水面\n向徐老栓打听井绳的来历") && s.Store.Log(gid).Count == logged);
        await Click("收起");
        await UntilText("行动灵感");
        await Fill("输入内容", "");

        // 存档分支（核心入口与数量校验）
        var origCount = s.Store.Log(gid).Count;
        var branch = s.Store.BranchGame(gid, 2, "青潮分支");
        Check("存档分支保持原存档不变", s.Store.Log(gid).Count == origCount && s.Store.Log(branch.Id).Count == 2);

        // 结团提取并保存到战役
        await Click("结团");
        await Click("AI 提取已知事实");
        await Until(() => Driver.All<TextBox>().Any(b => b.Text.Contains("水闸下有青石碑")), "战役事实已提取");
        await Click("保存到战役");
        await Until(() => s.Store.Campaign(camp.Id)!.Facts.Contains("水闸下有青石碑"), "战役已更新");
        await Click("关闭");
        await Click("返回");
    }

    private static async Task V11Flow(Services s)
    {
        var shen = s.Store.Character("sample-shen")! with { Items = ["绷带×3", "帆布背包", "怀表"], Bag = null };
        var gu = s.Store.Character("sample-gu")!;
        const string gid = "v11-bag";
        s.Store.Save(new Core.Data.Game
        {
            Id = gid, Title = "背包测试",
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Ai },
                new() { Id = "p1", Name = "甲", Control = SeatControl.Local, Character = shen },
                new() { Id = "p2", Name = "乙", Control = SeatControl.Ai, Character = gu },
            ],
        });
        s.Store.Append(gid, [new MessageEvent(Channel.Narration, "KP", "雨下了一整夜。")], Seat.KpId);
        GameState Now() => GameLog.Replay(s.Store.Game(gid)!.Seats, s.Store.Log(gid));

        await Click("跑团");
        await Click("背包测试");
        await UntilText("雨下了一整夜");
        await Click("打开背包");
        await UntilText("全队公共物品");
        Check("角色页能打开背包", Has("绷带×3"));

        // 把背包设成容器，放进绷带
        await Click("帆布背包");
        await Click("编辑物品");
        (await Find<CheckBox>("可以装别的东西（容器）")).RaiseEvent(new(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
        var box = await Find<CheckBox>("可以装别的东西（容器）");
        if (box.IsChecked != true)
        {
            box.IsChecked = true;
            box.RaiseEvent(new(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
        }
        await Click("保存");
        await Until(() => Now().Status["p1"].Held.Any(x => x.Container), "背包成为容器");
        await Click("绷带×3");
        await Choose("存放位置", "帆布背包");
        await Click("移动");
        await Until(() => Now().Status["p1"].Held.Any(x => x.Name == "绷带" && x.Inside == "帆布背包"), "绷带放进背包");
        await Until(() => Has("折叠帆布背包"), "容器可以折叠");
        await Shot("v11-bag");

        // 使用、转交和公共物品
        await Click("绷带×3");
        await Click("使用一份");
        await Until(() => Now().Status["p1"].Items.Contains("绷带×2"), "使用后减少一份");
        await Click("绷带×2");
        await Fill("操作数量", "1");
        await Shot("v11-item");
        await Click("转交");
        await Until(() => Now().Status["p2"].Items.Contains("绷带"), "转交给队友");
        await Click("怀表");
        await Click("放入公共物品");
        await Until(() => Now().Stash.Count == 1, "放入公共物品");
        await Until(() => Has("取走怀表"), "公共物品可以取走");
        await Shot("v11-stash");
        await Click("取走怀表");
        await Until(() => Now().Stash.Count == 0 && Now().Status["p1"].Items.Contains("怀表"), "取回公共物品");
        await Click("添加物品");
        await Fill("名称", "手电筒");
        await Click("添加");
        await Until(() => Now().Status["p1"].Items.Contains("手电筒"), "房主可以添加物品");
        await Click("返回");

        // 角色卡里的背包
        await Click("角色卡");
        await Click(gu.Name);
        await Click("背包");
        await UntilText("负重上限");
        await Fill("负重上限", "20");
        await Click("保存上限");
        await Until(() => s.Store.Character("sample-gu")!.CarryMax == 20, "负重上限已保存");
        await Shot("v11-card-bag");
        s.Store.Save(gu);
        await Click("返回");
        await Click("返回");
    }

    /// <summary>画一张示意的平面图当作导入的底图。</summary>
    private static byte[] FloorPlan()
    {
        var v = new System.Windows.Media.DrawingVisual();
        using (var dc = v.RenderOpen())
        {
            dc.DrawRectangle(System.Windows.Media.Brushes.BurlyWood, null, new(0, 0, 800, 400));
            var wall = new System.Windows.Media.Pen(System.Windows.Media.Brushes.SaddleBrown, 10);
            dc.DrawRectangle(null, wall, new(0, 0, 320, 400));
            dc.DrawRectangle(System.Windows.Media.Brushes.DarkSeaGreen, wall, new(320, 0, 480, 400));
            dc.DrawRectangle(System.Windows.Media.Brushes.Peru, null, new(120, 120, 80, 80));
        }
        var bmp = new System.Windows.Media.Imaging.RenderTargetBitmap(800, 400, 96, 96, System.Windows.Media.PixelFormats.Pbgra32);
        bmp.Render(v);
        var enc = new System.Windows.Media.Imaging.PngBitmapEncoder();
        enc.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bmp));
        using var ms = new MemoryStream();
        enc.Save(ms);
        return ms.ToArray();
    }

    /// <summary>0.12 地图：导入图片、AI 读图、画墙、放棋子、拖动、测距、迷雾，以及玩家看到的版本。</summary>
    private static async Task V12Flow(Services s)
    {
        var shen = s.Store.Character("sample-shen")!;
        var gu = s.Store.Character("sample-gu")!;
        const string gid = "v12-map";
        s.Store.Save(new Core.Data.Game
        {
            Id = gid, Title = "地图测试",
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Local },
                new() { Id = "p1", Name = "甲", Control = SeatControl.Ai, Character = shen },
                new() { Id = "p2", Name = "乙", Control = SeatControl.Ai, Character = gu },
            ],
        });
        s.Store.Append(gid,
        [
            new MessageEvent(Channel.Narration, "KP", "门厅里一片漆黑。"),
            new CombatEvent(new(1, 0, [new("p1", shen.Name, 60, "p1"), new("npc0", "食尸鬼", 65, null, 6, 13, 1), new("p2", gu.Name, 50, "p2")])),
        ], Seat.KpId);
        GameState Now() => GameLog.Replay(s.Store.Game(gid)!.Seats, s.Store.Log(gid));
        MapState Board() => Now().Board!;

        await Click("跑团");
        await Click("地图测试");
        await UntilText("门厅里一片漆黑");
        await Click("地图");
        await UntilText("还没有地图");
        await Shot("v12-empty");
        await Click("新建地图");
        var canvas = await Find<MapCanvas>("地图画布");
        Driver.All<MapEditorPage>().Single().Import(FloorPlan(), "旧宅一层");
        await Settle();
        Check("行数按图片比例推算", (await Find<TextBox>("列数")).Text == "20" && (await Find<TextBox>("行数")).Text == "10");
        await Shot("v12-import");
        await Click("让 AI 读图");
        await UntilText("AI 整理好了草稿");
        Check("写错的门跳过并说明", Texts().Contains("已跳过"), Texts());
        Check("读图草稿画在底图上", canvas.State is { Map.Areas.Count: 2, Tiles.Count: 200 } d && d.Map.Edges.Any(e => e.Kind == EdgeKind.Door));
        // 沿 L 列左边画一段墙，再撤销一格
        System.Windows.Point Edge(int x, int y)
        {
            var p = canvas.ToScreen(new(x, y));
            var q = canvas.ToScreen(new(x - 1, y));
            return new((p.X + q.X) / 2 + 1, p.Y);
        }
        var before = canvas.State!.Map.Edges.Count;
        canvas.Press(Edge(12, 2));
        canvas.Drag(Edge(12, 3));
        canvas.Drag(Edge(12, 4));
        canvas.Release(Edge(12, 4));
        await Settle();
        Check("沿边拖动连续画墙", canvas.State!.Map.Edges.Count == before + 3);
        await Click("撤销");
        Check("可以撤销一步", canvas.State!.Map.Edges.Count == before + 2);
        await Shot("v12-editor");
        await Click("保存并展开");
        await Until(() => Now().Board is not null, "地图已展开");
        await UntilText("地图");
        Check("展开时放好角色棋子", Board().Tokens.Count(t => t.SeatId is not null) == 2);
        Check("保存的底图按格切开", Board().Tiles.Count == 200 && Board().TileHead.Length > 100);

        // 放敌人
        await Click("放置棋子");
        await Fill("名字", "食尸鬼");
        await Fill("格子", "P5");
        await Click("放置");
        await Until(() => Board().Tokens.Any(t => t.Name == "食尸鬼" && t.At == new Core.Cell(15, 4)), "敌人棋子");

        // 物件与明暗，看完就收起来，不影响后面的步骤
        await Click("放置物件");
        await Fill("物件名", "推车");
        await Fill("物件状态", "翻倒");
        await Fill("物件格子", "N5");
        await Choose("挡不挡", "挡路");
        await Click("保存");
        await Until(() => Board().Tokens.Any(t => t.Prop is { Block: PropBlock.Move, State: "翻倒" }), "物件已放置");
        await Click("全图变暗");
        await Until(() => Board().Map.Dark, "变暗");
        await Shot("v19-dark");
        await Click("恢复明亮");
        await Until(() => !Board().Map.Dark, "恢复明亮");
        await Choose("选择棋子", "推车 N5");
        await Click("移除棋子");
        await Until(() => Board().Tokens.All(t => t.Prop is null), "物件已移除");

        // 拖动角色
        canvas = await Find<MapCanvas>("地图");
        canvas.Fit();
        var from = Board().Token("p1")!.At;
        var to = new Core.Cell(6, 8);
        canvas.Press(canvas.ToScreen(from));
        canvas.Drag(canvas.ToScreen(new(5, 7)));
        canvas.Drag(canvas.ToScreen(to));
        Check("拖动时显示路线和剩余移动力", canvas.Route is { Good: true } r && r.Text.Contains("剩"), canvas.Route?.Text ?? "");
        await Shot("v12-drag");
        var count = s.Store.Log(gid).Count;
        canvas.Release(canvas.ToScreen(to));
        await Until(() => Board().Token("p1")!.At == to, "棋子移动");
        Check("一次拖动只写一条事件", s.Store.Log(gid).Count == count + 1);

        // 用坐标移动
        await Choose("选择棋子", $"{gu.Name} {Board().Token("p2")!.At}");
        await Fill("目标格子", "B9");
        await Click("移动棋子");
        await Until(() => Board().Token("p2")!.At == new Core.Cell(1, 8), "按坐标移动");

        // 测距、范围
        await Click("测距");
        canvas.Press(canvas.ToScreen(new(1, 1)));
        canvas.Drag(canvas.ToScreen(new(12, 1)));
        canvas.Release(canvas.ToScreen(new(12, 1)));
        Check("隔墙测距说明视线被挡", canvas.Route is { Text: var far } && far.Contains("22") && far.Contains("视线被挡"), canvas.Route?.Text ?? "");
        await Click("范围");
        canvas.Press(canvas.ToScreen(to));
        canvas.Release(canvas.ToScreen(to));
        await UntilText($"格：{shen.Name}");
        await Click("并排");
        await Settle(200);
        Check("并排时仍显示整张地图", canvas.ToScreen(new(19, 9)).Y < canvas.ActualHeight && canvas.ToScreen(new(0, 0)).Y > 0);
        await Shot("v12-both");
        await Click("地图");

        // 迷雾：右上角由主持人揭开
        await Click("迷雾");
        canvas.Press(canvas.ToScreen(new(17, 0)));
        canvas.Drag(canvas.ToScreen(new(19, 1)));
        canvas.Release(canvas.ToScreen(new(19, 1)));
        await Until(() => Board().IsExplored(new(19, 0)), "主持人揭开迷雾");
        Check("敌人所在的房间没有揭开", !Board().IsExplored(new(15, 4)));
        await Shot("v12-kp");
        await Click("返回");

        // 同一局由玩家来看：未探索的内容不在界面拿到的数据里
        var game = s.Store.Game(gid)!;
        s.Store.Save(game with { Seats = [game.Seats[0] with { Control = SeatControl.Ai }, game.Seats[1] with { Control = SeatControl.Local }, game.Seats[2]] });
        await Click("地图测试");
        canvas = await Find<MapCanvas>("地图");
        await Until(() => canvas.State is not null, "玩家看到地图");
        var seen = canvas.State!;
        Check("玩家看不到未探索房间里的敌人和底图", seen.Tokens.All(t => t.Name != "食尸鬼") && !seen.Tiles.ContainsKey("P5") && seen.Tiles.ContainsKey("T1"));
        await Click("地图");
        canvas.Fit();
        await Shot("v12-player");
        await Click("移动");
        canvas.Press(canvas.ToScreen(to));
        canvas.Drag(canvas.ToScreen(new(7, 7)));
        canvas.Release(canvas.ToScreen(new(7, 7)));
        await Until(() => Board().Token("p1")!.At == new Core.Cell(7, 7), "玩家拖动自己的棋子");
        await Click("指一下");
        canvas.Press(canvas.ToScreen(new(3, 6)));
        canvas.Release(canvas.ToScreen(new(3, 6)));
        await Shot("v12-ping");

        // 最大的地图、每格都有底图时，换状态和拖动都要跟手
        var small = canvas.State!;
        var (head, tiles) = MapImages.Cut(FloorPlan(), 60, 60);
        var big = small with { Map = small.Map with { Id = "big", Width = 60, Height = 60, Rows = [.. Enumerable.Repeat(new string('.', 60), 60)], Edges = [] }, TileHead = head, Tiles = tiles, Explored = "", Visible = "" };
        var clock = System.Diagnostics.Stopwatch.StartNew();
        canvas.State = big;
        var first = clock.ElapsedMilliseconds;
        clock.Restart();
        canvas.State = big with { Tokens = [.. big.Tokens] };
        var again = clock.ElapsedMilliseconds;
        clock.Restart();
        for (var i = 0; i < 10; i++) AiCoc.Core.Engine.Actions.PlanMove(Now(), big with { Tokens = [small.Token("p1")! with { X = 0, Y = 0 }] }, small.Token("p1")! with { X = 0, Y = 0 }, new(59, 59 - i), false);
        var plan = clock.ElapsedMilliseconds / 10;
        var bytes = head.Length + tiles.Sum(x => x.Value.Length);
        Check("60×60 地图响应够快", again < 150 && plan < 60, $"首次 {first} ms，之后 {again} ms，寻路 {plan} ms，底图 {bytes / 1024} KB");
        await Shot("v12-big");
        var noise = new byte[2400 * 2400 * 3];
        new Random(1).NextBytes(noise);
        var grain = new System.Windows.Media.Imaging.PngBitmapEncoder();
        grain.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(System.Windows.Media.Imaging.BitmapSource.Create(2400, 2400, 96, 96, System.Windows.Media.PixelFormats.Bgr24, null, noise, 7200)));
        using var raw = new MemoryStream();
        grain.Save(raw);
        clock.Restart();
        var worst = MapImages.Cut(raw.ToArray(), 60, 60).Tiles;
        Check("细节最多的底图也不超过上限", worst.Count == 3600 && worst.Values.Sum(t => t.Length) < 2_500_000, $"{worst.Values.Sum(t => t.Length) / 1024} KB，{clock.ElapsedMilliseconds} ms");
        canvas.State = small;
        await Click("返回");
    }

    /// <summary>0.13 桌面工具：随机表与牌堆、进度钟、倒计时、投票、线索墙、安全牌。</summary>
    private static async Task V13Flow(Services s)
    {
        var shen = s.Store.Character("sample-shen")!;
        var gu = s.Store.Character("sample-gu")!;
        const string gid = "v13-desk";
        s.Store.Save(new Core.Data.Game
        {
            Id = gid, Title = "桌面测试",
            Seats = [new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Local }, new() { Id = "p1", Name = "甲", Control = SeatControl.Local, Character = shen }, new() { Id = "p2", Name = "乙", Control = SeatControl.Local, Character = gu }],
        });
        s.Store.Append(gid,
        [
            new MessageEvent(Channel.Narration, "KP", "雨声盖过了脚步声。"), new MessageEvent(Channel.Npc, "老管家", "我整晚都没出门。"),
            new ClueEvent("c1", "带泥的鞋", "鞋底的泥还是湿的。"), new ClueEvent("c2", "半封信", "落款被撕掉了。") { Vis = Core.Visibility.For("p1") },
        ], Seat.KpId);
        GameState Now() => GameLog.Replay(s.Store.Game(gid)!.Seats, s.Store.Log(gid));

        // 资料库里新建一张随机表
        await Click("资料库");
        await Click("随机表");
        await UntilText("还没有随机表");
        await Click("载入示例");
        await UntilText("塔罗牌");
        await Shot("v13-tables");
        await Click("新建");
        await Fill("随机表名称", "街头见闻");
        await Fill("随机表内容", "1-3：雨\n5-6：晴");
        await Click("保存");
        await UntilText("编号接不上");
        await Fill("随机表内容", "1-3：雨\n4-5：阴\n6：晴");
        await Shot("v13-table");
        await Click("保存");
        await Until(() => s.Store.Tables().Any(t => t is { Title: "街头见闻", Dice: "1D6" }), "随机表已保存");

        await Click("模组");
        await Click("跑团");
        await Click("桌面测试");
        await UntilText("雨声盖过了脚步声");
        await Click("桌面");
        await Click("放到桌上");
        foreach (var name in new[] { "街头见闻（1D6）", "扑克牌（牌堆，54 张）" })
        {
            var box = await Find<CheckBox>(name);
            box.IsChecked = true;
            box.RaiseEvent(new(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
        }
        await Click("确定");
        await Click("抽街头见闻");
        await Until(() => Now().Events.OfType<DrawEvent>().Any(), "抽表");
        await Click("暗抽扑克牌");
        await UntilText("剩 53 / 54 张");
        Check("暗抽只给 KP", Now().Events.OfType<DrawEvent>().Last().Vis.IsKp);
        await Click("洗牌扑克牌");
        await UntilText("剩 54 / 54 张");

        await Click("新建");
        await Fill("进度钟名称", "涨潮");
        await Click("只有 KP 能看到");
        await Click("新建");
        await Until(() => Now().Clocks.Count == 1, "进度钟");
        await Click("涨潮进一格");
        await Click("涨潮进一格");
        await Until(() => Now().Clocks[0].Clock.Filled == 2, "推进两格");
        await Fill("倒计时名称", "沙漏");
        await Click("开始计时");
        await UntilText("沙漏");
        await Click("笔记");
        await UntilText("沙漏");
        await Click("桌面");

        await Click("发起投票");
        await Fill("投票内容", "现在下地窖吗");
        await Fill("投票选项", "下去\n等天亮");
        await Click("开始");
        await Click($"{shen.Name}投下去");
        await UntilText("已投 1/2 人");
        await Shot("v13-desk");
        await Click($"{gu.Name}投等天亮");
        await UntilText("下去 1 票、等天亮 1 票");
        Check("人到齐就公布票数", Now().Vote is null);

        // 线索墙
        await Click("线索墙");
        await UntilText("线索墙还是空的");
        foreach (var x in new[] { "线索 · 带泥的鞋", "线索 · 半封信", "人物 · 老管家" }) await Choose("钉上线索墙", x);
        await Until(() => Now().Pins.Count == 3, "钉上三张");
        await Click("写便签");
        await Fill("便签内容", "他在撒谎，鞋上的泥就是证据");
        await Click("钉上去");
        await Until(() => Now().Pins.Count == 4, "便签");
        string Id(string title) => Now().Pins.First(p => p.Pin!.Title == title).Pin!.Id;
        var wall = await Find<WallCanvas>("线索墙");
        var (shoe, butler) = (Id("带泥的鞋"), Id("老管家"));
        wall.Press(wall.ToScreen(butler));
        wall.Drag(wall.ToScreen(butler) + new Vector(10, 60));
        wall.Drag(wall.ToScreen(shoe) + new Vector(0, 190));
        wall.Release(wall.ToScreen(shoe) + new Vector(0, 190));
        await Until(() => Now().Pins.First(p => p.Pin!.Id == butler).Pin!.Y > 100, "拖动卡片");
        await Click("连线");
        wall.Press(wall.ToScreen(butler));
        wall.Drag(wall.ToScreen(shoe));
        wall.Release(wall.ToScreen(shoe));
        await Fill("推理", "雨夜出过门");
        await Click("连起来");
        await Until(() => Now().Links.Count == 1, "连线");
        await Settle(200);
        await Shot("v13-wall");
        Check("私密线索的卡不公开", Now().Pins.First(p => p.Pin!.Title == "半封信").Vis.Seats is ["p1"]);

        // 安全牌
        await Click("对话");
        await Click("安全牌");
        await Shot("v13-safety");
        await Click("暂停");
        await UntilText("有人按了“暂停”");
        await Shot("v13-paused");
        Check("记录里不写是谁按的", s.Store.Log(gid).OfType<SafetyEvent>().Single().By == Desk.Anyone);
        await Click("继续");
        await Until(() => !Now().Paused, "继续");

        // 共同回忆
        await Click("记事");
        await Click("记一条");
        await Choose("回忆类型", "玩笑");
        await Fill("回忆内容", "推车会自己走");
        await Click("保存");
        await UntilText("在场：");
        await Click("了结");
        await UntilText("已了结");
        await Shot("v17-memory");
        Check("回忆只给在场的人", Now().Memories.Single().Vis.Seats.Count == 2);

        // 环境声：只在本机，文件不见时说明原因
        var wav = Path.Combine(Path.GetTempPath(), "d101-雨声.wav");
        await File.WriteAllBytesAsync(wav, [.. "RIFF"u8, 36, 0, 0, 0, .. "WAVEfmt "u8, 16, 0, 0, 0, 1, 0, 1, 0, 64, 31, 0, 0, 64, 31, 0, 0, 1, 0, 8, 0, .. "data"u8, 0, 0, 0, 0]);
        await Click("桌面");
        Ambient.Save([new("雨声", wav)]);
        await Until(() => Has("播放雨声"), "环境声列表");
        File.Delete(wav);
        await Click("播放雨声");
        await UntilText("找不到“雨声”的文件");
        await Click("移除雨声");
        await Until(() => Ambient.Files.Count == 0, "移除环境声");
        // 语音默认关着；打开设置不会出声
        Check("默认不朗读", !s.Prefs.Read);

        // 行程：时间、路线、据点和休整
        await Click("行程");
        await Click("添加地点");
        await Fill("地点名", "旅店");
        await Click("保存");
        await UntilText("大家在这里");
        await Click("添加地点");
        await Fill("地点名", "诊所");
        await Click("保存");
        await Until(() => Now().Places.Count == 2, "两个地点");
        await Click("从旅店加一条路");
        await Fill("路程小时", "30");
        await Click("保存");
        await Until(() => Now().Routes.Count == 1, "修好路");
        await Click("赶往诊所");
        await UntilText("到了诊所");
        await Shot("v20-travel");
        await Click("关闭");
        Check("赶路推进时间", Now().Hours == 30);
        await Click("新建据点");
        await Fill("据点名", "阁楼");
        await Click("保存");
        await UntilText("还没有存放东西");
        await Click($"安排{shen.Name}休整");
        await Click("确定");
        await Until(() => Core.Engine.Actions.FreeDays(Now(), "p1") == 0, "空闲已用掉");
        await Shot("v20-journey");

        // 幕后：后果与口碑
        await Click("幕后");
        await Click("添加后果");
        await Fill("玩家做了什么", "烧掉账本");
        await Fill("之后会怎样", "沈医生拒绝再看诊");
        await Click("保存");
        await Until(() => Now().Consequences.Count == 1, "后果已保存");
        await Shot("v18-backstage");
        await Click("关闭");
        Check("后果只给 KP", s.Store.Log(gid).OfType<ConsequenceEvent>().All(e => e.Vis.IsKp));

        // 裁定与桌规
        await Click("主持");
        await Click("裁定");
        await Fill("玩家想做什么", "躲进送药推车混进去");
        await Fill("技能或属性", "潜行");
        await Fill("能预见的代价（玩家可见）", "被护工撞见会挨盘问");
        await Fill("失败的后果（只有你看到）", "推车被拉去锅炉房");
        await Shot("v15-form");
        await Click("说给玩家听");
        await UntilText("可能的代价：被护工撞见会挨盘问");
        Check("失败的后果只给 KP", s.Store.Log(gid).OfType<RulingNoteEvent>().Single().Vis.IsKp);
        await Click("桌面");
        await Click("添加桌规");
        await Fill("桌规内容", "推车里只能藏一个人");
        await Click("保存");
        await Until(() => Now().HouseRules.Count == 1, "桌规已保存");
        await Shot("v15-rule");

        await Click("本局设置");
        await Fill("不出现的内容", "虐待动物");
        await Choose("AI 队友说话", "被叫到才开口");
        await Shot("v14-settings");
        await Click("保存");
        await Until(() => s.Store.Game(gid)!.Lines == "虐待动物", "安全边界已保存");
        Check("节奏已保存", s.Store.Game(gid)!.Pace is { Mates: PaceMates.Quiet, Length: PaceLength.Normal });
        Check("改设置不会丢掉桌上的随机表", s.Store.Game(gid)!.TableIds?.Count == 2);
        await Click("返回");
    }

    private static async Task V09Flow(Services s, string data)
    {
        var shen = s.Store.Character("sample-shen")!;
        var gu = s.Store.Character("sample-gu")!;
        const string gid = "v09-multi";
        s.Store.Save(new Core.Data.Game
        {
            Id = gid, Title = "联机准备测试",
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Ai },
                new() { Id = "p1", Name = "甲", Control = SeatControl.Local, Character = shen },
                new() { Id = "p2", Name = "乙", Control = SeatControl.Local, Character = gu },
            ],
        });
        s.Store.Append(gid, [new MessageEvent(Channel.Narration, "KP", "大厅里点着一盏昏黄的煤油灯。")], Seat.KpId);

        await Click("跑团");
        await Click("联机准备测试");
        await UntilText("我说完了");
        await UntilText("已准备 0/2");
        await UntilText("KP 继续（跳过等待）");
        await Click("我说完了");
        await UntilText("已说完 ✓");
        await UntilText("已准备 1/2");
        await Shot("v09-ready");
        await Click("还要补充");
        await UntilText("已准备 0/2");
        await UntilText("等我补充 ✓");
        await Click("这轮让过");
        await UntilText("已让过 ✓");
        await UntilText("已准备 1/2");
        await Click("请人发言");
        await UntilText("请主持人问问谁");
        await Shot("v14-invite");
        await Click("取消");
        await Click("KP 继续（跳过等待）");
        await UntilText("已准备 0/2");

        // 递纸条、共用屏幕与分头行动
        GameState Now() => GameLog.Replay(s.Store.Game(gid)!.Seats, s.Store.Log(gid));
        await Click("递纸条");
        await Click(gu.Name);
        await Click("确定");
        await UntilText($"悄悄告诉 {gu.Name} ✓");
        await Send("NOTE_账本在我这里");
        await Until(() => Now().Events.OfType<MessageEvent>().Any(e => e.Text.StartsWith("NOTE_") && e.Vis.Seats.Count == 2), "纸条已记录");
        await Click($"悄悄告诉 {gu.Name} ✓");
        await Click(gu.Name);
        await Click("确定");
        await Click("桌面");
        await Click("分组");
        await Fill("第 1 组的名字", "诊所组");
        await Fill("第 2 组的名字", "后门组");
        await Shot("v16-split");
        await Click("分组");
        await UntilText("镜头在诊所组");
        s.Store.Append(gid, [new MessageEvent(Channel.Narration, "KP", "SECRET_后巷里有人抽烟。") { Vis = Core.Visibility.For("p2") }], Seat.KpId);
        await Click("返回");
        await Click("联机准备测试");
        await UntilText($"有一条只给 {gu.Name} 的内容");
        Check("共用屏幕时遮住私密内容", !Texts().Contains("SECRET_"));
        await Choose("现在谁在看屏幕", gu.Name);
        await UntilText("SECRET_后巷里有人抽烟。");
        await Shot("v16-reader");
        await Choose("现在谁在看屏幕", "大家一起看");
        await Until(() => !Texts().Contains("SECRET_"), "换回大家一起看");
        await Click("桌面");
        await Click("切到后门组");
        await UntilText("镜头在后门组");
        await Click("会合");
        await Until(() => Now().Split is null, "会合");
        var open = new PublicWindow(new HostTable(s, gid)) { ShowActivated = false, ShowInTaskbar = false, WindowStartupLocation = WindowStartupLocation.Manual, Left = -9000, Top = -9000 };
        open.Show();
        await Task.Delay(200);
        var shown = Driver.Texts(open);
        Check("公共桌面只有公开内容", shown.Contains("煤油灯") && !shown.Contains("SECRET_") && !shown.Contains("NOTE_"));
        open.Close();

        // 开房弹窗与二维码
        await Click("开房");
        await Click("打开房间");
        await UntilText("房间码");
        Check("显示加入房间的二维码", Driver.All<System.Windows.Controls.Image>().Any(i => i.Source is not null));
        await Shot("v09-host-room");
        await Click("关闭房间");
        await UntilText("打开房间");
        await Click("关闭");
        await Click("返回");

        // 旁观界面（真实房间 + 旁观者连接）
        var host = new HostTable(s, gid);
        host.OpenRoom(0, discoveryPort: 49918, beaconTargets: ["127.0.0.1"]);
        try
        {
            var code = host.RoomSave!.Code;
            var spec = new GuestTable(s, new("127.0.0.1", host.RoomPort, code, "看客"));
            await Until(() => host.Joins.Count == 1, "旁观者加入请求");
            host.Joins[0].Reply(true);
            await Until(() => spec.Guest.Status == GuestStatus.Lobby, "旁观者进入大厅");
            spec.Guest.Spectate();
            await Until(() => spec.Guest.Status == GuestStatus.Playing && spec.IsSpectator, "进入旁观模式");
            Shell.Current.Open(new PlayPage(spec));
            await UntilText("旁观中（仅看公开内容，不能操作）");
            await Shot("v09-spectator");
            await Click("返回");
        }
        finally
        {
            await host.CloseRoom();
            host.Dispose();
        }

        // 拖放导入：备份压缩包 & .st 角色卡
        var zipPath = Path.Combine(data, "drop-backup.zip");
        await File.WriteAllBytesAsync(zipPath, Core.Data.Backup.Export(s.Store));
        var dropZipTask = Shell.Current.ImportDroppedFiles([zipPath]);
        await UntilText("导入备份？");
        await Click("导入");
        await dropZipTask;

        var stPath = Path.Combine(data, "drop-card.st");
        await File.WriteAllTextAsync(stPath, ".st 林墨 力量60 体质55 体型60 敏捷50 外貌45 智力70 意志65 教育75 侦查60 聆听55");
        await Shell.Current.ImportDroppedFiles([stPath]);
        await UntilText("核对角色卡");
        await Click("返回");
        await UntilText("不保存就离开？");
        await Click("离开");
    }

    private static async Task V07Flow(Services s)
    {
        var c = s.Store.Character("sample-shen")!;
        s.Store.Save(new Core.Data.Game
        {
            Id = "v07-kp", Title = "战斗测试", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Local },
                new() { Id = "p1", Name = "我", Control = SeatControl.Local, Character = c }],
        });
        await Click("跑团");
        await Click("战斗测试");
        await Click("主持");
        await Click("开始战斗");
        await Fill("敌人与敏捷 [生命] [护甲]", "食尸鬼 65 13 1");
        await Click("开始战斗");
        await UntilText("食尸鬼");
        Check("KP 视角显示敌人精确生命与护甲", Texts().Contains("生命 13/13") && Texts().Contains("护甲 1"));
        await Click("角色");
        await Click("固定 侦查");
        await Until(() => s.Store.Setting<List<string>>("pins:sample-shen")?.Contains("侦查") == true, "常用检定已固定");
        await Shot("v07-combat-pins");
        await Click("返回");

        // 玩家视角不显示敌人血量/护甲数字
        s.Store.Save(new Core.Data.Game
        {
            Id = "v07-pl", Title = "玩家战斗", Seats = [new() { Id = Seat.KpId, Name = "KP", Control = SeatControl.Ai },
                new() { Id = "p1", Name = "我", Control = SeatControl.Local, Character = c }],
        });
        s.Store.Append("v07-pl", [new CombatEvent(new(1, 0, [new("npc0", "食尸鬼", 65, null, 6, 13, 1, null, "重伤"), new("p1", "沈砚秋", 60, "p1")]))], Seat.KpId);
        await Click("跑团");
        await Until(() => Has("玩家战斗"), "玩家战斗出现在列表");
        await Click("玩家战斗");
        await UntilText("食尸鬼");
        Check("玩家视角隐藏敌人精确数值只显示伤势", Texts().Contains("重伤") && !Texts().Contains("6/13") && !Texts().Contains("护甲 1"));
        await Shot("v07-player-combat");
        await Click("返回");
    }

    /// <summary>0.6 花得明白，等得安心：出错就地重试、用量统计弹窗。</summary>
    private static async Task V06Flow(Services s)
    {
        await Click("跑团");
        await Click("新开一局");
        await Choose("角色卡", "沈砚秋（记者）");
        await Click("开始");
        _failNext = true;
        await Click("开始故事");
        await UntilText("生成失败");
        Check("出错后在对话末尾显示原因与重试按钮", Texts().Contains("模拟故障") && Has("重试") && Has("换模型"));
        await Shot("v06-error");
        await Click("重试");
        await UntilText("雾更浓了");
        await Click("用量");
        await UntilText("本局累计");
        Check("用量统计窗口显示输入与输出 token", Texts().Contains("输入 token") && Texts().Contains("估算费用"));
        await Shot("v06-usage");
        await Click("关闭");
        await Click("返回");
        await Until(() => !Texts().Contains("模拟故障"), "错误提示收起", 12000);
    }

    /// <summary>0.5 开局后还能改：复制 .st、修正数值、本局设置、座位管理、前情摘要剧透提示、换个说法、复制与导出。</summary>
    private static async Task V05Flow(Services s)
    {
        await Click("角色卡");
        await Click("阿秋");
        await Click("复制 .st");
        Check("角色卡可复制 .st 文字", Clipboard.GetText().StartsWith(".st ", StringComparison.Ordinal));
        await Click("返回");

        await Click("跑团");
        await Click("新开一局");
        await Choose("角色卡", "沈砚秋（记者）");
        await Click("开始");
        await Click("开始故事");
        await UntilText("雾更浓了");

        // 修正数值
        var shenCard = s.Store.Characters().Single(c => c.Name == "沈砚秋");
        await Click("角色");
        await Click("修正数值");
        await Fill($"生命（上限 {shenCard.Derived.HpMax}）", "5");
        await Fill("备注（可选）", "测试修正");
        await Click("应用修正");
        await UntilText("（手动修正）");
        var gid = s.Store.Games()[0].Id;
        Check("修正数值写入手动修正记录", s.Store.Log(gid).OfType<StatusEvent>().Any(e => e.Note.Contains("（手动修正）") && e.Note.Contains("测试修正")));
        await Shot("v05-correct");

        // 本局设置
        await Click("本局设置");
        await Fill("存档名称", "改后标题");
        await Fill("给 AI 的额外要求", "多写海风");
        await Click("保存");
        await Until(() => s.Store.Game(gid) is { Title: "改后标题", House: "多写海风" }, "本局设置已保存");

        // 前情摘要（玩家先看剧透提示）
        await Click("前情摘要");
        await UntilText("可能包含剧透");
        await Shot("v05-summary-warn");
        await Click("仍要查看");
        await Fill("前情摘要", "手动记下的前情");
        await Click("保存");
        await Until(() => s.Store.Log(gid).OfType<SummaryEvent>().Any(e => e.Text == "手动记下的前情"), "前情摘要已保存");

        // 换个说法（先确保当前一轮有检定）
        await Click("角色");
        await Click(NameStarting("侦查 "));
        await Click("发起检定");
        await PlayOut();
        await Send("看看脚印");
        await PlayOut();
        await Until(() => Has("换个说法"), "出现换个说法按钮");
        var checkBefore = s.Store.Log(gid).OfType<CheckEvent>().Count();
        await Click("换个说法");
        await Until(() => s.Store.Log(gid).OfType<RetractEvent>().Any(), "换个说法已撤回旧叙述");
        await UntilText("雾更浓了");
        Check("换个说法保留原有检定", s.Store.Log(gid).OfType<CheckEvent>().Count() == checkBefore);

        // 导出记录对话框
        await Click("导出记录");
        await UntilText("Markdown（.md）");
        await Shot("v05-export");
        await Click("取消");

        // 座位管理：切 KP 身份并加人/离场
        await Click("座位");
        await Click("真人主持");
        await Until(() => Has("主持"), "切换真人主持后出现主持栏");
        await Shot("v05-seats");
        await Click("添加座位");
        await Choose("角色卡", "顾长风");
        await Click("添加");
        await UntilText("顾长风");
        await Click("AI 主持");
        await Until(() => !Has("主持"), "切回 AI 主持后隐藏主持栏");

        await Click("返回");
    }

    /// <summary>检查更新：启动时自动检查、提醒与忽略、下载校验、便携版说明。安装程序用替身。</summary>
    private static async Task Updates(Services s, MockLlm mock, string data)
    {
        int Asked() => mock.Requests.Count(r => r.Path.Contains("api.github.com"));
        Check("启动时自动检查一次，没有新版本不打扰", Asked() == 1 && Texts().Contains("已是最新版本，上次检查") && Texts().Contains($"当前版本 {Program.Updater.Version}"));
        _latest = "v9.9.9";
        string? ran = null;
        UpdatePanel.Installed = () => true;
        UpdatePanel.Install = f => ran = f;
        await Click("检查更新");
        await UntilText("D101 9.9.9");
        Check("显示更新说明，不含标记和其他章节", Texts().Contains("• 新增检查更新\n• 修正 若干 问题") && !Texts().Contains("略"));
        await Shot("update-dialog");
        _broken = true;
        await Click("下载并安装");
        await UntilText("校验不通过");
        Check("文件不对时不安装", ran is null && Has("下载并安装") && Directory.GetFiles(Path.Combine(data, "update")).Length == 0);
        _broken = false;
        await Click("下载并安装");
        await UntilText("已下载");
        await Shot("update-progress");
        await Until(() => ran is not null, "启动安装程序");
        Check("下载的安装包完整", Path.GetFileName(ran) == "D101-9.9.9-win-setup.exe" && File.ReadAllText(ran!) == Setup);
        await Until(() => !Has("以后再说"), "更新对话框关闭");
        await UntilText("发现新版本 9.9.9");
        (await Find<System.Windows.Controls.Primitives.ButtonBase>("打开下载页")).BringIntoView();
        await Shot("update-settings");

        UpdatePanel.Installed = () => false;
        await Click("跑团");
        await UntilText("D101 9.9.9 可以更新了");
        await Shot("update-home");
        await Click("查看更新");
        await UntilText("你用的是便携版");
        Check("便携版改为浏览器下载", Has("下载便携版") && !Has("下载并安装"));
        await Shot("update-portable");
        await Click("以后再说");
        await Until(() => !Has("以后再说"), "更新对话框关闭");

        // 自动检查更新弹窗：命中 24 小时缓存，不额外请求 GitHub
        var askedBefore = Asked();
        _ = UpdatePanel.CheckQuietly();
        await UntilText("发现新版本 D101 9.9.9");
        Check("自动弹窗命中缓存未重复请求", Asked() == askedBefore);
        await Shot("update-popup");
        await Click("以后再说");
        await Until(() => !Has("以后再说"), "自动弹窗关闭");
        _ = UpdatePanel.CheckQuietly();
        await UntilText("发现新版本 D101 9.9.9");
        await Click("忽略这个版本");
        await Until(() => !Has("以后再说"), "忽略后弹窗关闭");
        Check("忽略后首页不再提醒", !Texts().Contains("可以更新了") && Program.Updater.Newest is not null);
        await UpdatePanel.CheckQuietly();
        Check("忽略后再次检查不再弹窗", !Has("发现新版本 D101 9.9.9"));

        await Click("设置");
        s.SetPrefs(s.Prefs with { AutoUpdate = false });
        Check("设置能保存", s.Store.Setting<Prefs>("prefs") is { AutoUpdate: false });
        s.SetPrefs(s.Prefs with { AutoUpdate = true });
    }

    /// <summary>D&D、赛博朋克与通用规则的界面流程。</summary>
    private static async Task Systems(Services s)
    {
        await Click("资料库");
        await Click("载入示例");
        await Click("载入 赛博朋克 RED 示例");
        await Click("载入示例");
        await Click("载入 D&D 5e 示例");
        await UntilText("磨坊下的灯");
        await Click("磨坊下的灯（D&D 示例模组）");
        Check("模组标明适用规则", Texts().Contains("适用规则"));
        await Click("角色卡");
        await UntilText("阿迅");
        await Shot("rpg-characters");
        await Click("D&D 5e");
        Check("可以按规则筛选", !Texts().Contains("阿迅") && Texts().Contains("科林·快手"));

        // 手动车卡
        await Click("手动车卡");
        await UntilText("把 15、14、13、12、10、8 分给六项属性");
        await Shot("rpg-create-dnd");
        await Choose("职业", "法师");
        await Click("购点");
        await Fill("智力", "15");
        await UntilText("共 27 点");
        await Fill("姓名", "艾拉");
        await Click("保存角色卡");
        await Until(() => s.Store.Characters().Any(c => c.Name == "艾拉"), "D&D 卡保存");
        await Click("升一级");
        await UntilText("升到 2 级");
        await Shot("rpg-character-dnd");
        await Click("保存");
        var mage = s.Store.Characters().Single(c => c.Name == "艾拉");
        Check("升级写入等级与法术位", mage.Rpg!.Level == 2 && mage.Rpg.Resources.Single(x => x.Name == "1环法术位").Max == 3);
        await Click("返回");
        await Click("手动车卡");
        await Click("赛博朋克 RED");
        await UntilText("正好用完 86 点");
        await Fill("姓名", "零");
        await Shot("rpg-create-cp");
        await Click("保存角色卡");
        await Until(() => s.Store.Characters().Any(c => c.Name == "零"), "赛博朋克卡保存");
        await Shot("rpg-character-cp");
        await Click("返回");
        await Click("手动车卡");
        await Click("通用规则");
        await UntilText("通用规则没有固定的车卡步骤");
        await Fill("姓名", "阿树");
        await Fill("属性名", "体魄");
        await Click("添加属性");
        await Fill("体魄", "-1");
        await Click("保存角色卡");
        await Until(() => s.Store.Characters().SingleOrDefault(c => c.Name == "阿树")?.Rpg!.Stats["体魄"] == -1, "通用卡保存，允许负数");

        // AI 主持 D&D
        await Click("跑团");
        await Click("新开一局");
        await Click("D&D 5e");
        await Choose("角色卡", "布琳·石炉（牧师）");
        await Choose("模组", "磨坊下的灯（D&D 示例模组）");
        await Shot("rpg-new");
        await Click("开始");
        await Click("开始故事");
        await UntilText("布琳·石炉　察觉");
        await PlayOut();
        await UntilText("铃铛响成一片");
        var page = Texts();
        Check("D&D 检定、攻击与法术位", new[] { "布琳·石炉　察觉", "目标 12", "地精　弯刀", "1环法术位", "祝福" }.All(page.Contains));
        Check("D&D 界面没有 COC 用语", !page.Contains("理智") && !page.Contains("调查员"));
        await Shot("rpg-play-dnd");
        await Click(NameStarting("洞悉"));
        await Click("优势");
        await Shot("rpg-check");
        await Click("发起检定");
        await PlayOut();
        await UntilText("布琳·石炉　洞悉");
        await Click("返回");

        // 真人主持赛博朋克
        await Click("新开一局");
        await Click("赛博朋克 RED");
        await Click("我当 KP");
        await Choose("角色卡", "阿迅（独狼）");
        await Click("开始");
        await Click("角色攻击");
        await Fill("目标", "安保");
        await Fill("射击难度 DV", "13");
        await Click("攻击");
        await UntilText("阿迅　突击步枪");
        await Click("敌人攻击");
        await Fill("对手", "锈钉");
        await Click("攻击");
        await UntilText("锈钉　手枪");
        await Click("伤害");
        await Fill("伤害", "60");
        await Click("造成伤害");
        await UntilText("濒死");
        await Shot("rpg-play-cp");
        await Click("角色");
        await UntilText("躯干护甲");
        await Shot("rpg-sheet-cp");
        await Click("结团");
        await Click("结算");
        await UntilText("已写回角色卡");
        await Click("关闭");
        await Click("返回");
        await Click("设置");
        Check("设置页有版权说明", Texts().Contains("SRD 5.1"));
        await Program.BackUpToday();
        s.Store.DeleteCharacter("sample-shen");
        await Click("从自动备份恢复");
        await Shot("restore");
        await Click("恢复");
        await UntilText("恢复完成：找回 1");
        Check("从自动备份找回误删的角色卡", s.Store.Character("sample-shen") is not null);
        await UntilText("最近一份");
        await RuleBooks(s);
    }

    /// <summary>规则书：载入、整理要点、按书建卡、AI 主持与真人主持。</summary>
    /// <summary>界面与内容分别选字体，立即生效，也能恢复。</summary>
    private static async Task FontChoices(Services s)
    {
        async Task Pick(string which, string search, string font)
        {
            await Click($"选择{which}");
            ListBox? List() => Driver.All<ListBox>().FirstOrDefault(l => NameOf(l) == which);
            await Until(() => List() is not null, "字体列表");
            await Fill("查找字体", search);
            await Until(() => List()?.SelectedItem is FontChoice f && f.Name == font, $"选中 {font}");
            await Shot($"fonts-pick-{font}".ToLowerInvariant());
            await Click("使用");
            await Until(() => List() is null, "字体对话框关闭");
        }
        // 图标也是用字体画的，不算文字
        static List<string> Others(params string[] fonts) => [.. Driver.All<TextBlock>().Where(t => t.Text.Any(char.IsLetterOrDigit) && !t.FontFamily.Source.Contains("Fluent") && !fonts.Any(f => t.FontFamily.Source.StartsWith(f, StringComparison.Ordinal))).Select(t => $"{t.Text}={t.FontFamily.Source}").Distinct().Take(8)];
        static string Preview() => Driver.All<TextBlock>().First(t => new System.Windows.Documents.TextRange(t.ContentStart, t.ContentEnd).Text.Contains("没有人回答")).FontFamily.Source;

        var all = await FontList.All;
        Check("字体列表把中文字体排在前面", all.Count > 5 && all[0].Chinese && all.Any(f => f.Name == "KaiTi" && f.Chinese) && all.All(f => !f.Name.Contains("Wingdings")), $"{all.Count} 种");
        await Pick("界面字体", "KaiTi", "KaiTi");
        Check("界面字体立即生效", s.Prefs.UiFont == "KaiTi" && Preview().StartsWith("KaiTi", StringComparison.Ordinal) && Others("KaiTi").Count == 0, string.Join(" | ", Others("KaiTi")));
        await Pick("内容字体", "SimHei", "SimHei");
        Check("内容字体与界面字体互不影响", s.Prefs is { UiFont: "KaiTi", TextFont: "SimHei" } && Preview().StartsWith("SimHei", StringComparison.Ordinal) && Others("KaiTi", "SimHei").Count == 0);
        Check("字体写入设置", s.Store.Setting<Prefs>("prefs") is { UiFont: "KaiTi", TextFont: "SimHei" });
        await Shot("fonts-settings");
        await Click("界面字体恢复默认");
        await Click("内容字体恢复默认");
        Check("可以恢复默认字体", s.Prefs is { UiFont: "", TextFont: "" } && Preview().StartsWith("Segoe UI", StringComparison.Ordinal));
        // 换电脑后字体可能不存在
        s.SetPrefs(s.Prefs with { UiFont = "没有安装的字体", TextFont = "file:x.ttf" });
        await Settle();
        await Shot("fonts-missing");
        s.SetPrefs(s.Prefs with { UiFont = "", TextFont = "" });
    }

    private static async Task RuleBooks(Services s)
    {
        const string title = "灯火轻规则（示例）";
        await Click("资料库");
        await Click("规则书");
        await UntilText("还没有规则书");
        await Click("载入示例");
        await Click("载入 通用规则 示例");
        await UntilText(title);
        await Shot("rules-list");
        await Click(title);
        await UntilText("规则要点");
        await Shot("rules-book");
        await Click("用 AI 整理");
        await Click("重新整理");
        await Until(() => s.Store.Book("sample-rules")!.Sheet is { Target: 9 }, "AI 整理要点");
        await Fill("固定目标值", "8");
        await Fill("技能与默认值", "搏斗 1，潜行");
        await Click("保存要点");
        var sheet = s.Store.Book("sample-rules")!.Sheet!;
        Check("要点可以手工修改", sheet is { Target: 8, Dice: "2D6", Hp: 12 } && sheet.Skills["搏斗"] == 1 && sheet.Skills["潜行"] == 0);

        await Click("角色卡");
        await Click("手动车卡");
        await Click("通用规则");
        await Choose("按规则书建卡", title);
        await Fill("姓名", "许灯");
        await Shot("rules-card");
        await Click("保存角色卡");
        await Until(() => s.Store.Characters().SingleOrDefault(c => c.Name == "许灯") is { HpMax: 12 } c && c.Rpg!.Stats["体魄"] == 1 && c.Rpg.Resources.Single().Name == "灯油", "按规则书建卡");

        await Click("跑团");
        await Click("新开一局");
        await Click("通用规则");
        await Choose("角色卡", "许灯");
        await Click(title);
        await Shot("rules-new");
        await Click("开始");
        await Click("开始故事");
        await UntilText("许灯　体魄");
        await PlayOut();
        await UntilText("灯芯跳了一下");
        var test = s.Store.Log(s.Store.Games()[0].Id).OfType<TestEvent>().Single().Result;
        Check("检定按规则书掷骰", test is { Dice: "2D6", Target: 8, Modifier: 1 });
        await Shot("rules-play");
        await Click("返回");

        await Click("新开一局");
        await Click("通用规则");
        await Click("我当 KP");
        await Choose("角色卡", "许灯");
        await Click(title);
        await Click("开始");
        await UntilText("要求检定");
        await Fill("技能或属性", "体魄");
        await Click("要求检定");
        await UntilText("许灯　体魄");
        Check("KP 工具默认用规则书的骰子", s.Store.Log(s.Store.Games()[0].Id).OfType<TestEvent>().Single().Result is { Dice: "2D6", Target: 8 });
        await Click("模组");
        await Choose("显示", $"规则书《{title}》");
        await Until(() => Driver.All<TextBox>().Any(b => b.Text.Contains("睡足一夜恢复 1D6 点生命")), "模组栏显示规则书");
        await Shot("rules-module");
        await Click("返回");
    }

    private static string NameStarting(string head) => Driver.All<System.Windows.Controls.Primitives.ButtonBase>().Select(NameOf).First(n => n.StartsWith(head, StringComparison.Ordinal));

    private static string Read(string f)
    {
        using var s = new FileStream(f, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var r = new StreamReader(s);
        return r.ReadToEnd();
    }

    private static async Task ClickUndoNear(DependencyObject e)
    {
        for (var p = e; p is not null; p = System.Windows.Media.VisualTreeHelper.GetParent(p))
        {
            if (p is not Grid || Driver.All<System.Windows.Controls.Primitives.ButtonBase>(p).FirstOrDefault(b => NameOf(b) == "撤回到这里之前") is not { } b) continue;
            typeof(System.Windows.Controls.Primitives.ButtonBase).GetMethod("OnClick", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.Invoke(b, null);
            await Settle();
            return;
        }
        throw new InvalidOperationException("找不到撤回按钮");
    }
}
