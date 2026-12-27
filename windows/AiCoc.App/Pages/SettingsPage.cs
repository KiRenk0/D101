using System.Diagnostics;
using System.Globalization;
using AiCoc.Core.Data;
using AiCoc.Core.Llm;

namespace AiCoc.App.Pages;

public sealed class SettingsPage : PageView
{
    public override string Title => "设置";
    public override string Section => "settings";

    public override void Refresh() => Content = Ui.Col(16, Profiles(), Appearance(), FontPanel(), Habits(), Sounds(), BackupPanel(), Storage(), UpdatePanel.Panel(Refresh), About());

    // ---------- 接口 ----------

    private Border Profiles()
    {
        var all = S.Store.Profiles();
        var add = Ui.Btn("添加接口", () => Edit(new() { Id = Guid.NewGuid().ToString() }, true), Look.Primary, Icon.Add24);
        var rows = all.Select(UIElement? (p) => Ui.Line(Ui.Col(0, Ui.Text(p.Name, 14, true), Ui.Muted(p.Model)),
            Ui.Btn("编辑", () => Edit(p, false)),
            Ui.Btn("删除", async () =>
            {
                if (!await Shell.Confirm($"删除接口“{p.Name}”？", "保存的密钥会一并删除。", "删除", true)) return;
                S.Secrets.Delete(p.SecretId);
                S.Store.DeleteProfile(p.Id);
                Refresh();
            })));
        UIElement? roles = null;
        if (all.Count > 1)
            roles = Ui.Fields(new[] { ("kp", "KP 与助理使用", "第一个接口"), ("player", "AI 队友使用", "与 KP 相同"), ("summary", "前情摘要使用", "与 KP 相同"), ("vision", "读地图图片使用", "与 KP 相同"), ("fallback", "备用接口", "不启用") }
                .Select(UIElement? (r) => Ui.Field(r.Item2, Ui.Select(all.Select(p => new Option(p.Id, p.Name)).Prepend(new("", r.Item3)), S.Prefs.Models.GetValueOrDefault(r.Item1, ""), v =>
                {
                    var models = new Dictionary<string, string>(S.Prefs.Models);
                    if (v.Length > 0) models[r.Item1] = v;
                    else models.Remove(r.Item1);
                    S.SetPrefs(S.Prefs with { Models = models });
                }), r.Item1 == "fallback" ? "主接口限流或故障时自动切换" : null)));
        return Ui.Panel("LLM 接口", add, [all.Count == 0 ? Ui.Muted("还没有接口。添加后才能使用 AI 主持、AI 队友和 AI 车卡。") : null, .. rows, roles]);
    }

    private async Task Edit(LlmProfile initial, bool isNew)
    {
        var p = initial;
        var key = "";
        var saved = false;
        var result = Ui.Text("");
        var note = Ui.Note(result);
        note.Visibility = Visibility.Collapsed;
        void Say(string text)
        {
            result.Text = text;
            note.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }

        var name = Ui.Input(p.Name, v => p = p with { Name = v }, "自己认得就行", 60);
        var url = Ui.Input(p.BaseUrl, v => p = p with { BaseUrl = v }, "https://…/v1");
        var kind = Ui.Select([new("Openai", "OpenAI 兼容"), new("Anthropic", "Anthropic"), new("Gemini", "Gemini")], p.Kind.ToString(), v => p = p with { Kind = Enum.Parse<ProviderKind>(v) });
        var preset = Ui.Select(Preset.All.Select(x => new Option(x.Label, x.Label)).Prepend(new("", "自定义")), Preset.All.FirstOrDefault(x => x.BaseUrl == p.BaseUrl)?.Label ?? "", v =>
        {
            if (Array.Find(Preset.All, x => x.Label == v) is not { } x) return;
            if (name.Text.Length == 0 || Preset.All.Any(y => y.Label == name.Text)) name.Text = x.Label;
            url.Text = x.BaseUrl;
            Ui.Pick(kind, x.Kind.ToString());
        });
        var secret = new Wpf.Ui.Controls.PasswordBox { PlaceholderText = p.HasKey ? "已保存，留空则不修改" : "粘贴密钥" };
        secret.PasswordChanged += (_, _) => key = secret.Password;
        var model = Ui.Input(p.Model, v => p = p with { Model = v }, "模型名").Name("模型");
        var picker = new ComboBox { Visibility = Visibility.Collapsed }.Name("从列表选择模型");
        picker.SelectionChanged += (_, _) =>
        {
            if (picker.SelectedItem is string m) model.Text = m;
        };

        // 思考开关与强度：各家支持的程度不同，选了不能原样生效的组合时就地说明
        var limits = Ui.Muted("", 12);
        ComboBox effort = null!;
        effort = Ui.Select([new("Auto", "默认"), new("Low", "低"), new("Medium", "中"), new("High", "高"), new("Max", "最高")], p.Effort.ToString(), v =>
        {
            p = p with { Effort = Enum.Parse<Effort>(v) };
            Limits();
        });
        var thinking = Ui.Select([new("Auto", "跟随模型"), new("On", "开启"), new("Off", "关闭")], p.Thinking.ToString(), v =>
        {
            p = p with { Thinking = Enum.Parse<ThinkingMode>(v) };
            Limits();
        });
        void Limits()
        {
            effort.IsEnabled = p.Thinking != ThinkingMode.Off;
            limits.Text = Thinking.Plan(p).Note ?? "";
            limits.Visibility = limits.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        model.TextChanged += (_, _) => Limits();
        url.TextChanged += (_, _) => Limits();
        kind.SelectionChanged += (_, _) => Limits();
        Limits();

        // 测试前要先把密钥存进加密存储，请求时由底层取用
        LlmProfile Ready()
        {
            p = p with { BaseUrl = Dice.Address(p.BaseUrl) };
            if (!Uri.TryCreate(p.BaseUrl, UriKind.Absolute, out var u) || u.Scheme is not ("http" or "https")) throw new CocException("接口地址须以 http:// 或 https:// 开头");
            p = p with { Model = p.Model.Trim() };
            if (key.Trim().Length > 0)
            {
                S.Secrets.Set(p.SecretId, key.Trim());
                p = p with { HasKey = true };
                secret.Password = "";
                secret.PlaceholderText = "已保存，留空则不修改";
                // 已有的接口立即记下，避免取消后密钥与标记不一致
                if (!isNew) S.Store.Save(initial with { HasKey = true });
            }
            return p;
        }

        var fetch = Ui.Btn("获取列表", async () =>
        {
            var models = await S.Llm.ListModels(Ready());
            picker.ItemsSource = models;
            picker.Visibility = Visibility.Visible;
            Say($"找到 {models.Count} 个模型，请在下方列表选择。");
        }, busy: "获取中…");
        var test = Ui.Btn("测试连接", async () =>
        {
            var ready = Ready();
            if (ready.Model.Length == 0) throw new CocException("请先填写模型名");
            Say("");
            var r = await S.Llm.Test(ready);
            Say(r.Tools ? "连接成功，模型会使用工具，可以主持游戏。"
                : $"连接成功，但模型没有按要求使用工具。{(ready.ToolMode == ToolMode.Native ? "建议在高级选项里改成“文字指令”后再测一次。" : "它可能不适合当 KP，可以换一个更强的模型。")}");
        }, icon: Icon.PlugConnected24, busy: "测试中…");

        var advanced = Ui.Fold("高级选项", Ui.Fields(
            Ui.Field("上下文长度（token）", Ui.Number(p.ContextTokens, v => p = p with { ContextTokens = v }, 4000, 2_000_000), "按模型实际支持的填，越大记得越多，费用也越高。"),
            Ui.Field("最大输出（token）", Ui.Number(p.MaxTokens, v => p = p with { MaxTokens = v }, 500, 200_000), "思考型模型的思考也计入，不宜太小。"),
            Ui.Field("温度", Ui.Input(p.Temperature?.ToString(CultureInfo.InvariantCulture) ?? "", v =>
                p = p with { Temperature = double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var t) && t is >= 0 and <= 2 ? t : null }), "留空用默认值。部分新模型不接受这个参数。"),
            Ui.Field("工具调用方式", Ui.Select([new("Native", "接口原生"), new("Json", "文字指令")], p.ToolMode.ToString(), v => p = p with { ToolMode = Enum.Parse<ToolMode>(v) }), "测试提示模型不会用工具时，改成文字指令。"),
            Ui.Field("货币符号", Ui.Input(p.PriceUnit, v => p = p with { PriceUnit = v.Trim().Length > 0 ? v.Trim() : "¥" }, "¥", 8)),
            Ui.Field("输入单价（每百万 token）", Ui.Input(p.PriceInput?.ToString(CultureInfo.InvariantCulture) ?? "", v =>
                p = p with { PriceInput = double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var x) && x >= 0 ? x : null }), "可选，用于估算整局费用"),
            Ui.Field("缓存命中单价（每百万 token）", Ui.Input(p.PriceCache?.ToString(CultureInfo.InvariantCulture) ?? "", v =>
                p = p with { PriceCache = double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var x) && x >= 0 ? x : null }, "留空按输入单价")),
            Ui.Field("输出单价（每百万 token）", Ui.Input(p.PriceOutput?.ToString(CultureInfo.InvariantCulture) ?? "", v =>
                p = p with { PriceOutput = double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var x) && x >= 0 ? x : null }))));

        await Shell.Dialog(isNew ? "添加接口" : "编辑接口", Ui.Col(14,
            Ui.Fields(Ui.Field("服务商", preset), Ui.Field("名称", name), Ui.Field("接口类型", kind),
                Ui.Field("接口地址", url).Wide(), Ui.Field("API 密钥", secret, "用 Windows 账户加密，只保存在这台电脑上，不会随存档导出。本机模型可以留空。").Wide(),
                Ui.Field("模型", Ui.Row(model.Grow(200), fetch)).Wide(), picker.Wide(),
                Ui.Field("思考", thinking, "开启后推理更稳，但更慢，也更费 token。"), Ui.Field("思考强度", effort, "越高想得越久，关闭思考时不起作用。"), limits.Wide()),
            advanced, note, Ui.Row(test)), "保存", () =>
        {
            var ready = Ready();
            if (ready.Model.Length == 0) throw new CocException("请填写模型名");
            S.Store.Save(ready with { Name = ready.Name.Trim() is { Length: > 0 } n ? n : ready.Model });
            saved = true;
            Shell.Toast("接口已保存");
            return Task.CompletedTask;
        }, 640, "取消");
        // 新建后放弃时，不留下孤立的密钥
        if (isNew && !saved) S.Secrets.Delete(p.SecretId);
        Refresh();
    }

    // ---------- 外观与习惯 ----------

    private Border Appearance()
    {
        void Set(Prefs p)
        {
            S.SetPrefs(p);
            Refresh();
        }
        var p = S.Prefs;
        return Ui.Panel("外观", null,
            Ui.Field("主题", Ui.Segments([new("Archive", "1920s 调查档案"), new("Mythos", "暗黑克苏鲁"), new("Plain", "简洁")], p.Theme.ToString(), v => Set(p with { Theme = Enum.Parse<ThemeName>(v) })),
                p.Theme switch { ThemeName.Archive => "旧纸、卷宗与印章。", ThemeName.Mythos => "深海墨绿，始终为深色。", _ => "标准 Windows 11 外观，跟随系统强调色。" }),
            p.Theme == ThemeName.Mythos ? null : Ui.Field("明暗", Ui.Segments([new("Auto", "跟随系统"), new("Light", "浅色"), new("Dark", "深色")], p.Mode.ToString(), v => Set(p with { Mode = Enum.Parse<ThemeMode>(v) }))),
            Ui.Field("界面大小", Ui.Segments([new("0.9", "小"), new("1", "标准"), new("1.15", "大"), new("1.3", "特大")], p.Scale.ToString(CultureInfo.InvariantCulture), v => Set(p with { Scale = double.Parse(v, CultureInfo.InvariantCulture) }))));
    }

    // ---------- 字体 ----------

    private const string Sample = "雾漫过栈桥，远处的灯塔亮了一下。Aa 0123";

    private Border FontPanel()
    {
        var p = S.Prefs;
        Border Row(string name, string hint, string none, string now, Func<string, Prefs> with)
        {
            void Set(string font)
            {
                S.SetPrefs(with(font));
                Refresh();
            }
            return Ui.Line(Ui.Col(0, Ui.Text(name, 14, true), Ui.Text(now.Length > 0 ? FontList.LabelOf(now) : none), Ui.Muted(hint, 12)),
                Ui.Btn("选择", () => PickFont(name, now, none, Set)).Name($"选择{name}"), now.Length > 0 ? Ui.Btn("恢复默认", () => Set("")).Name($"{name}恢复默认") : null);
        }
        var sample = Ui.Rich($"{Sample}\n“谁在那里？”**没有人回答。**", 16);
        return Ui.Panel("字体", null,
            Row("界面字体", "按钮、标题、菜单和数值", "跟随主题", p.UiFont, v => S.Prefs with { UiFont = v }),
            Row("内容字体", "叙述、对白、线索、背景故事，以及模组和规则书正文", "与界面字体相同", p.TextFont, v => S.Prefs with { TextFont = v }),
            Ui.Note(Ui.Col(4, Ui.Muted("内容预览", 12), sample)),
            Ui.Muted("列表里是这台电脑已安装的字体。想用其他字体，先在 Windows 里安装字体文件，再重新打开本软件。", 12));
    }

    /// <summary>可以搜索的字体列表，每一行用字体本身预览。</summary>
    private static async Task PickFont(string title, string now, string none, Action<string> set)
    {
        var all = (await FontList.All).Prepend(new("", none, true)).ToList();
        // 用代码写的模板，结构与 XAML 相同：上面是名称，下面是预览
        FrameworkElementFactory Line(string path, double size, string color)
        {
            var t = new FrameworkElementFactory(typeof(TextBlock));
            t.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding(path));
            t.SetValue(TextBlock.FontSizeProperty, size);
            t.SetResourceReference(TextBlock.ForegroundProperty, $"Coc.{color}");
            return t;
        }
        var head = new FrameworkElementFactory(typeof(DockPanel));
        head.AppendChild(Line(nameof(FontChoice.Label), 13, "Ink"));
        var note = Line(nameof(FontChoice.Note), 12, "Muted");
        note.SetValue(FrameworkElement.MarginProperty, new Thickness(12, 0, 0, 0));
        head.AppendChild(note);
        var preview = new FrameworkElementFactory(typeof(TextBlock));
        preview.SetValue(TextBlock.TextProperty, Sample);
        preview.SetValue(TextBlock.FontSizeProperty, 17.0);
        preview.SetBinding(TextBlock.FontFamilyProperty, new System.Windows.Data.Binding(nameof(FontChoice.Family)));
        preview.SetResourceReference(TextBlock.ForegroundProperty, "Coc.Ink");
        var row = new FrameworkElementFactory(typeof(StackPanel));
        row.SetValue(FrameworkElement.MarginProperty, new Thickness(4, 4, 4, 4));
        row.AppendChild(head);
        row.AppendChild(preview);

        var list = new ListBox { ItemsSource = all, ItemTemplate = new DataTemplate { VisualTree = row }, Height = 380 }.Name(title);
        list.SelectedItem = all.Find(f => f.Name == now);
        list.Loaded += (_, _) => list.ScrollIntoView(list.SelectedItem);
        var search = Ui.Input("", q =>
        {
            var keep = list.SelectedItem;
            q = q.Trim();
            var found = all.Where(f => f.Name.Contains(q, StringComparison.OrdinalIgnoreCase) || f.Label.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();
            list.ItemsSource = found;
            // 名称完全一致的优先，否则选中第一项
            bool Same(string s) => s.Equals(q, StringComparison.OrdinalIgnoreCase);
            list.SelectedItem = found.Find(f => Same(f.Name) || Same(f.Label)) ?? (keep is FontChoice k && found.Contains(k) ? k : found.FirstOrDefault());
            if (list.SelectedItem is not null) list.ScrollIntoView(list.SelectedItem);
        }, $"在 {all.Count - 1} 种字体里查找").Name("查找字体");
        await Shell.Dialog($"选择{title}", Ui.Col(10, search, list), "使用", () =>
        {
            if (list.SelectedItem is not FontChoice f) throw new CocException("请先选一种字体");
            set(f.Name);
            return Task.CompletedTask;
        }, 600, "取消");
    }

    private Border Habits() => Ui.Panel("跑团习惯", null,
        Ui.Toggle("检定时由我亲自掷骰", "关闭后自动掷出，失败时也不再询问是否花费幸运。", S.Prefs.ManualRoll, v => S.SetPrefs(S.Prefs with { ManualRoll = v })),
        Ui.Toggle("AI 队友自动跟着行动", "AI 主持时，你发言后，被叫到名字的队友会先回应；没叫到谁时，最多一两名队友开口，也可能谁都不说。话多话少可以在每局的“节奏”里选。", S.Prefs.AutoMates, v => S.SetPrefs(S.Prefs with { AutoMates = v })));

    // ---------- 声音 ----------

    private static Border Sounds()
    {
        void Set(Prefs p)
        {
            S.SetPrefs(p);
            Ambient.SetVolume(p.SoundVolume);
        }
        var voices = Voice.All();
        return Ui.Panel("声音", null,
            Ui.Toggle("朗读主持人和 AI 角色的话", "用 Windows 自带的语音，不联网。只读所有人都看得到的内容，私密内容和暗骰不会读出来。文字始终照常显示。", S.Prefs.Read, v =>
            {
                Set(S.Prefs with { Read = v });
                if (!v) Voice.Stop();
            }),
            voices.Count == 0 ? Ui.Muted("这台电脑上没有可用的系统语音。") : Ui.Fields(
                Ui.Field("语音", Ui.Select(voices.Where(v => v.Chinese).Select(v => new Option(v.Name, v.Name)).Prepend(new("", "自动")), voices.Any(v => v.Name == S.Prefs.ReadVoice) ? S.Prefs.ReadVoice : "", v => Set(S.Prefs with { ReadVoice = v })).Name("朗读语音"), "不同角色用不同的音高区分"),
                Ui.Field("语速（-5 到 5）", Ui.Number(S.Prefs.ReadRate, v => Set(S.Prefs with { ReadRate = v }), -5, 5, "朗读语速")),
                Ui.Field("朗读音量", Ui.Number(S.Prefs.ReadVolume, v => Set(S.Prefs with { ReadVolume = v }), 0, 100, "朗读音量"))),
            Ui.Row(Ui.Btn("试听", () =>
            {
                Voice.Stop();
                Voice.Say(new(Seat.KpId, "雨声盖住了轮子的响动。"));
                Voice.Say(new("npc:沈医生", "这么晚了，你们找谁？"));
            }, icon: Icon.Speaker224), Ui.Btn("停下", Voice.Stop).Name("停下试听")),
            Ui.Field("环境声音量", Ui.Number(S.Prefs.SoundVolume, v => Set(S.Prefs with { SoundVolume = v }), 0, 100, "环境声音量"), "在跑团页的“桌面”栏里添加和播放"),
            Ui.Toggle("减弱动效", "掷骰直接显示结果，不再滚动数字。", S.Prefs.Calm, v => Set(S.Prefs with { Calm = v })));
    }

    // ---------- 备份 ----------

    private Border BackupPanel() => Ui.Panel("备份", null,
        Ui.Text("把角色卡、资料和全部存档打包成一个文件，可以在另一台电脑或手机上导入。API 密钥不会导出。"),
        Ui.Row(
            Ui.Btn("导出全部", async () =>
            {
                var data = await Task.Run(() => Backup.Export(S.Store));
                if (Ui.SaveFile($"D101备份-{DateTime.Now:yyyy-MM-dd}.zip", data)) Shell.Toast("备份已导出");
            }, icon: Icon.ArrowUpload24, busy: "正在打包…"),
            Ui.Btn("导入备份", async () =>
            {
                if (Ui.PickFiles("选择备份文件", [".zip"]) is not [var file]) return;
                var r = await Task.Run(() => Backup.Import(S.Store, File.ReadAllBytes(file)));
                Shell.Toast($"导入完成：新增 {r.Added}，相同跳过 {r.Skipped}{(r.Copied > 0 ? $"，内容不同另存副本 {r.Copied}" : "")}");
                Refresh();
            }, icon: Icon.ArrowImport24, busy: "正在导入…")),
        Ui.Muted("导入不会覆盖现有内容。"),
        Ui.Row(Ui.Col(2, Ui.Text("自动备份"), Ui.Muted($"每天第一次打开软件时保存一份，留最近 {AutoBackup.Keep} 份，放在数据文件夹里。{(AutoBackup.List(Program.BackupDir) is [var last, ..] ? $"最近一份：{last.Day:M月d日}。" : "还没有自动备份。")}")).Grow(200),
            Ui.Btn("从自动备份恢复", () => Restore(Refresh), icon: Icon.History24)));

    private static async Task Restore(Action refresh)
    {
        var all = AutoBackup.List(Program.BackupDir);
        if (all.Count == 0) throw new CocException("还没有自动备份。有角色卡或存档后，每天第一次打开软件时会保存一份");
        var file = all[0].Path;
        var changed = false;
        await Shell.Dialog("从自动备份恢复", Ui.Col(14,
            Ui.Text("把备份里有、现在没有的角色卡、资料、存档和接口加回来。现有内容不会被覆盖。"),
            Ui.Field("用哪一天的备份", Ui.Select(all.Select(x => new Option(x.Path, $"{x.Day:yyyy年M月d日}　{(x.Size < 1048576 ? $"{Math.Max(1, x.Size / 1024)} KB" : $"{x.Size / 1048576.0:0.0} MB")}")), file, v => file = v)),
            Ui.Check("现在还在、但内容变过的，也另存一份旧版本", changed, v => changed = v)), "恢复", async () =>
        {
            var r = await Task.Run(() => AutoBackup.Restore(S.Store, S.Secrets, file, changed));
            Shell.Toast(r.Added + r.Copied == 0 ? "备份里的内容现在都有，不需要恢复" : $"恢复完成：找回 {r.Added}{(r.Copied > 0 ? $"，另存旧版本 {r.Copied}" : "")}");
        }, close: "取消");
        refresh();
    }

    private static Border About() => Ui.Panel("规则与版权", null,
        Ui.Muted(GameData.Text("about.txt").Trim()));

    private static Border Storage() => Ui.Panel("数据位置", Ui.Btn("打开文件夹", () => Process.Start("explorer.exe", $"\"{Program.DataDir}\"").Dispose(), icon: Icon.FolderOpen24),
        Ui.Muted(Program.DataDir));
}
