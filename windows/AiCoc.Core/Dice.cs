using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <summary>返回 1..sides 的整数。测试时可注入固定序列。</summary>
public delegate int Rng(int sides);

public sealed record DiceGroup(int Count, int Sides, int[] Rolls);
public sealed record DiceResult(string Expr, int Total, IReadOnlyList<DiceGroup> Groups);
public sealed record DiceRange(int Min, int Max);

/// <param name="Value">1..100</param>
/// <param name="Tens">全部十位骰（0..9），第一个是基础骰</param>
/// <param name="Bonus">正数为奖励骰，负数为惩罚骰</param>
public sealed record PercentileRoll(int Value, int Units, int[] Tens, int Bonus);

public static partial class Dice
{
    private const int MaxDice = 100;
    private const int MaxSides = 1000;

    public static readonly Rng Crypto = sides => RandomNumberGenerator.GetInt32(sides) + 1;

    private abstract record Node;
    private sealed record Num(int V) : Node;
    private sealed record Throw(int Count, int Sides) : Node;
    private sealed record Neg(Node A) : Node;
    private sealed record Bin(char Op, Node A, Node B) : Node;

    [GeneratedRegex("[×xX]")] private static partial Regex Times();
    [GeneratedRegex("[－—–−]")] private static partial Regex Minus();
    [GeneratedRegex(@"\s+")] private static partial Regex Spaces();

    /// <summary>全角符号转半角。</summary>
    public static string HalfWidth(string s) =>
        string.Create(s.Length, s, (span, src) =>
        {
            for (var i = 0; i < src.Length; i++) span[i] = src[i] is >= '！' and <= '～' ? (char)(src[i] - 0xfee0) : src[i];
        });

    /// <summary>中文键盘输入网址时，冒号、斜杠和点常是全角或句号。</summary>
    public static string Address(string s) => HalfWidth(s).Replace('。', '.').Trim();

    public static string Normalize(string expr) =>
        Spaces().Replace(Minus().Replace(Times().Replace(HalfWidth(expr), "*"), "-"), "").ToUpperInvariant();

    private static CocException Bad(string expr) => new($"无法识别的骰子表达式：{expr}");

    private sealed class Parser(string source)
    {
        private readonly string _s = Normalize(source);
        private int _i;
        private int _dice;

        private char Cur => _i < _s.Length ? _s[_i] : '\0';

        public Node Parse()
        {
            if (_s.Length is 0 or > 100) throw Bad(source);
            var root = Sum();
            return _i == _s.Length ? root : throw Bad(source);
        }

        private int? Int()
        {
            var start = _i;
            while (_i - start < 6 && char.IsAsciiDigit(Cur)) _i++;
            return _i == start ? null : int.Parse(_s.AsSpan(start, _i - start));
        }

        private Node Factor()
        {
            switch (Cur)
            {
                case '-':
                    _i++;
                    return new Neg(Factor());
                case '+':
                    _i++;
                    return Factor();
                case '(':
                    _i++;
                    var inner = Sum();
                    if (Cur != ')') throw Bad(source);
                    _i++;
                    return inner;
            }
            var n = Int();
            if (Cur != 'D') return n is { } v ? new Num(v) : throw Bad(source);
            _i++;
            var count = n ?? 1;
            var sides = Int() ?? 100;
            _dice += count;
            if (count < 1 || sides < 1 || sides > MaxSides || _dice > MaxDice) throw Bad(source);
            return new Throw(count, sides);
        }

        private Node Product()
        {
            var a = Factor();
            while (Cur == '*')
            {
                _i++;
                a = new Bin('*', a, Factor());
            }
            return a;
        }

        private Node Sum()
        {
            var a = Product();
            while (Cur is '+' or '-')
            {
                var op = _s[_i++];
                a = new Bin(op, a, Product());
            }
            return a;
        }
    }

    private static int Apply(char op, int a, int b) => checked(op switch { '+' => a + b, '-' => a - b, _ => a * b });

    public static bool IsValid(string expr)
    {
        try
        {
            Range(expr);
            return true;
        }
        catch (CocException)
        {
            return false;
        }
    }

    public static DiceResult Roll(string expr, Rng? rng = null)
    {
        rng ??= Crypto;
        var groups = new List<DiceGroup>();
        int Eval(Node n)
        {
            switch (n)
            {
                case Num x: return x.V;
                case Neg x: return -Eval(x.A);
                case Bin x:
                    var a = Eval(x.A);
                    return Apply(x.Op, a, Eval(x.B));
                case Throw x:
                    var rolls = new int[x.Count];
                    for (var i = 0; i < rolls.Length; i++) rolls[i] = rng(x.Sides);
                    groups.Add(new DiceGroup(x.Count, x.Sides, rolls));
                    return rolls.Sum();
                default: throw new InvalidOperationException();
            }
        }
        var root = new Parser(expr).Parse();
        try
        {
            return new DiceResult(Normalize(expr), Eval(root), groups);
        }
        catch (OverflowException)
        {
            throw Bad(expr);
        }
    }

    /// <summary>表达式可能的最小值和最大值。</summary>
    public static DiceRange Range(string expr)
    {
        static (int, int) Eval(Node n)
        {
            switch (n)
            {
                case Num x: return (x.V, x.V);
                case Throw x: return (x.Count, x.Count * x.Sides);
                case Neg x:
                    var (lo, hi) = Eval(x.A);
                    return (-hi, -lo);
                case Bin x:
                    var (a, b) = Eval(x.A);
                    var (c, d) = Eval(x.B);
                    if (x.Op == '+') return checked((a + c, b + d));
                    if (x.Op == '-') return checked((a - d, b - c));
                    int[] p = checked([a * c, a * d, b * c, b * d]);
                    return (p.Min(), p.Max());
                default: throw new InvalidOperationException();
            }
        }
        var root = new Parser(expr).Parse();
        try
        {
            var (min, max) = Eval(root);
            return new DiceRange(min, max);
        }
        catch (OverflowException)
        {
            throw Bad(expr);
        }
    }

    /// <summary>百分骰。奖励骰取最低结果，惩罚骰取最高结果；00 与 0 组合为 100。</summary>
    public static PercentileRoll Percentile(int bonus = 0, Rng? rng = null)
    {
        rng ??= Crypto;
        var n = Math.Clamp(bonus, -3, 3);
        var units = rng(10) % 10;
        var tens = new int[1 + Math.Abs(n)];
        for (var i = 0; i < tens.Length; i++) tens[i] = rng(10) % 10;
        var values = tens.Select(t => t * 10 + units is var v && v == 0 ? 100 : v).ToArray();
        return new PercentileRoll(n > 0 ? values.Min() : values.Max(), units, tens, n);
    }
}
