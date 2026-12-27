using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Windows.Threading;

namespace AiCoc.App;

/// <summary>用 Windows 自带的语音朗读，不联网。只在界面线程上使用。</summary>
internal static class Voice
{
    private const int Async = 1, Purge = 2, Xml = 8;
    private static dynamic? _sapi;
    private static bool _broken;
    private static string _picked = "?";

    private static dynamic? Sapi
    {
        get
        {
            if (_sapi is not null || _broken) return _sapi;
            try
            {
                _sapi = Type.GetTypeFromProgID("SAPI.SpVoice") is { } type ? Activator.CreateInstance(type) : null;
            }
            catch (COMException e)
            {
                Program.LogError(e);
            }
            _broken = _sapi is null;
            return _sapi;
        }
    }

    /// <summary>系统里装的语音：名字，和是不是中文。</summary>
    public static List<(string Name, bool Chinese)> All()
    {
        var list = new List<(string, bool)>();
        if (Sapi is not { } v) return list;
        try
        {
            foreach (var t in v.GetVoices()) list.Add(((string)t.GetDescription(), ((string)t.GetAttribute("Language")).Split(';')[0] is "804" or "404" or "C04" or "1004"));
        }
        catch (COMException e)
        {
            Program.LogError(e);
        }
        return list;
    }

    private static void Pick(dynamic v, string want)
    {
        if (_picked == want) return;
        _picked = want;
        var all = All();
        var name = all.Find(x => x.Name == want).Name ?? all.Find(x => x.Chinese).Name;
        if (name is null) return;
        foreach (var t in v.GetVoices())
            if ((string)t.GetDescription() == name) v.Voice = t;
    }

    public static void Say(SpeechLine line)
    {
        if (Sapi is not { } v) return;
        try
        {
            var p = Program.Services.Prefs;
            Pick(v, p.ReadVoice);
            (v.Rate, v.Volume) = (Math.Clamp(p.ReadRate, -5, 5), Math.Clamp(p.ReadVolume, 0, 100));
            foreach (var part in Speech.Split(line.Text)) v.Speak($"<pitch absmiddle=\"{Speech.Pitch(line.Role)}\">{SecurityElement.Escape(part)}</pitch>", Async | Xml);
        }
        catch (COMException e)
        {
            // 没有声音设备等情况：不影响跑团，这次不读
            Program.LogError(e);
        }
    }

    /// <summary>立刻停下，后面排着的也不再读。</summary>
    public static void Stop()
    {
        if (_sapi is not { } v) return;
        try
        {
            v.Speak("", Async | Purge);
        }
        catch (COMException e)
        {
            Program.LogError(e);
        }
    }

    [DllImport("user32.dll")] private static extern void keybd_event(byte key, byte scan, uint flags, nuint extra);

    /// <summary>打开 Windows 自带的语音输入（Win+H），文字会进入当前的输入框。</summary>
    public static void Dictate()
    {
        const byte win = 0x5B, h = 0x48;
        const uint up = 2;
        keybd_event(win, 0, 0, 0);
        keybd_event(h, 0, 0, 0);
        keybd_event(h, 0, up, 0);
        keybd_event(win, 0, up, 0);
    }
}

internal sealed record SoundFile(string Name, string Path);

/// <summary>用户自己导入的环境声，循环播放。只在本机，不发给别人。</summary>
internal static class Ambient
{
    private const string Key = "sounds";
    private static MediaPlayer? _player;
    public static string? Playing { get; private set; }
    public static event Action? Changed;

    public static List<SoundFile> Files => Program.Services.Store.Setting<List<SoundFile>>(Key) ?? [];
    public static void Save(List<SoundFile> files)
    {
        if (files.Count == 0) Program.Services.Store.RemoveSetting(Key);
        else Program.Services.Store.SetSetting(Key, files);
        Changed?.Invoke();
    }

    public static void Play(SoundFile f)
    {
        if (!File.Exists(f.Path)) throw new CocException($"找不到“{f.Name}”的文件，可能被移动或删除了，请重新添加");
        Stop();
        var p = _player = new MediaPlayer { Volume = Program.Services.Prefs.SoundVolume / 100.0 };
        p.MediaEnded += (_, _) =>
        {
            if (p != _player) return;
            p.Position = TimeSpan.Zero;
            p.Play();
        };
        p.MediaFailed += (_, _) =>
        {
            if (p != _player) return;
            Stop();
            Shell.Current.Toast($"“{f.Name}”播放不了，请换成 mp3、wav 或 wma", true);
        };
        p.Open(new(f.Path));
        p.Play();
        Playing = f.Path;
        Changed?.Invoke();
    }

    public static void SetVolume(int v)
    {
        if (_player is not null) _player.Volume = v / 100.0;
    }

    public static void Stop()
    {
        if (_player is null) return;
        _player.Close();
        (_player, Playing) = (null, null);
        Changed?.Invoke();
    }
}

/// <summary>跟着记录朗读新出现的内容。</summary>
internal sealed class Reader
{
    private int _last;
    private string? _holder;

    /// <summary>打开时已有的记录不读。</summary>
    public Reader(Table t) => _last = t.View.State.LastSeq;

    public void Update(Table t)
    {
        var s = t.View.State;
        var fresh = t.View.Log.Where(e => e.Seq > _last).ToList();
        _last = Math.Max(_last, s.LastSeq);
        // 安全牌、撤回和有人喊“等等”都要立刻安静下来
        var quiet = fresh.FindLastIndex(e => e is SafetyEvent { Kind: not SafetyKind.Resume } or RetractEvent);
        if (fresh.Any(e => e is SafetyEvent { Kind: not SafetyKind.Resume })) Ambient.Stop();
        if (quiet >= 0 || (t.Holder is not null && t.Holder != _holder)) Voice.Stop();
        _holder = t.Holder;
        if (!Program.Services.Prefs.Read || s.Paused || t.Holder is not null) return;
        foreach (var e in fresh.Skip(quiet + 1))
            if (Speech.Of(e, s.Seats) is { } line) Voice.Say(line);
    }
}

/// <summary>掷骰时先滚几下再显示结果。结果早已算好，这里只是演示。</summary>
internal static class DiceShow
{
    public static bool Off => Program.Services.Prefs.Calm || !SystemParameters.ClientAreaAnimation;

    public static UIElement Roll(UIElement result, int max)
    {
        if (Off) return result;
        var spin = Ui.Num("", 22, true);
        (spin.HorizontalAlignment, spin.VerticalAlignment, spin.IsHitTestVisible) = (HorizontalAlignment.Center, VerticalAlignment.Center, false);
        System.Windows.Automation.AutomationProperties.SetName(spin, " ");
        var g = new Grid();
        g.Children.Add(result);
        g.Children.Add(spin);
        result.Opacity = 0;
        var (left, random) = (10, new Random());
        var tick = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(65) };
        void End()
        {
            tick.Stop();
            g.Children.Remove(spin);
            result.Opacity = 1;
        }
        tick.Tick += (_, _) =>
        {
            spin.Text = random.Next(1, Math.Max(2, max) + 1).ToString();
            if (--left <= 0) End();
        };
        g.Loaded += (_, _) => { if (spin.Parent == g) tick.Start(); };
        g.Unloaded += (_, _) => End();
        return g;
    }
}
