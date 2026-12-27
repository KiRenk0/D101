using System.Windows.Input;
using System.Windows.Threading;
using AiCoc.Core.Engine;
using AiCoc.App.Pages;
using Wpf.Ui.Controls;

namespace AiCoc.App;

/// <summary>公共桌面：摆在大家都看得到的屏幕上，只显示公开内容。与主窗口互不影响。</summary>
public sealed class PublicWindow : FluentWindow
{
    private readonly Table _t;
    private readonly VStack _body = new() { Spacing = 18, Margin = new(32, 24, 32, 32), MaxWidth = 1100 };
    private readonly MapCanvas _map = new() { MinHeight = 320 };
    private bool _pending;

    public PublicWindow(Table t)
    {
        _t = t;
        Title = $"公共桌面 · {t.Title}";
        (Width, Height, MinWidth, MinHeight) = (1100, 720, 480, 360);
        ExtendsContentIntoTitleBar = false;
        _map.Name("公共地图");
        Content = new Border { Child = Ui.Scroll(_body) }.Res(Border.BackgroundProperty, "Bg");
        _t.Changed += Schedule;
        Closed += (_, _) => _t.Changed -= Schedule;
        KeyDown += (_, e) =>
        {
            if (e.Key is not (Key.F11 or Key.Escape)) return;
            var full = e.Key == Key.F11 && WindowStyle != WindowStyle.None;
            (WindowStyle, WindowState) = full ? (WindowStyle.None, WindowState.Maximized) : (WindowStyle.SingleBorderWindow, WindowState.Normal);
        };
        Refresh();
    }

    private void Schedule()
    {
        if (_pending) return;
        _pending = true;
        Dispatcher.BeginInvoke(Refresh, DispatcherPriority.Background);
    }

    private void Refresh()
    {
        _pending = false;
        var s = _t.PublicView().State;
        _body.Children.Clear();
        _body.With(
            Ui.Col(4, Ui.Head(s.Scene?.Title ?? _t.Title, 34), s.Scene?.Time is { Length: > 0 } time ? Ui.Muted(time, 18) : null, s.Scene?.Description is { Length: > 0 } about ? Ui.Text(about, 20).Story() : null));
        if (s.Split is { } split) _body.With(Ui.Text(split.Note, 18, true, "Mark"));
        if (s.Clocks.Count > 0) _body.With(Ui.Row(s.Clocks.Select(c => Ui.Row(new ClockFace(c.Clock) { Width = 54, Height = 54 }, Ui.Text($"{c.Clock.Title} {c.Clock.Filled}/{c.Clock.Size}", 17)))));
        if (s.Combat is { } fight) _body.With(Ui.Text($"第 {fight.Round} 轮，轮到 {fight.Order[fight.Turn].Name}", 22, true));
        if (s.Board is { } board)
        {
            _map.State = board;
            _map.Height = 420;
            if (_map.Parent is Panel old) old.Children.Remove(_map);
            _body.With(_map);
        }
        if (s.Handouts.LastOrDefault() is { } h && Ui.DecodeDataUrl(h.Image) is { } picture)
            _body.With(Ui.Col(6, Ui.Head(h.Title, 22), new System.Windows.Controls.Image { Source = picture, MaxHeight = 460, Stretch = Stretch.Uniform, HorizontalAlignment = HorizontalAlignment.Left }, h.Caption.Length > 0 ? Ui.Text(h.Caption, 17).Story() : null));
        var said = s.Events.Where(e => e is MessageEvent { Channel: not Channel.Ooc } or RollEvent or CheckEvent or TestEvent or SanEvent or DrawEvent or ClueEvent).TakeLast(5);
        _body.With(said.Select(e => e is MessageEvent { Channel: Channel.Narration } m ? (UIElement)Ui.Rich(m.Text, 20) : Ui.Text(Core.Data.Transcript.Plain(e, s.Seats), 18, e is not MessageEvent)));
    }
}
