using System.Globalization;
using AiCoc.Core.Llm;
using Microsoft.Data.Sqlite;

namespace AiCoc.Core.Data;

public sealed record BackupFile(string Path, DateOnly Day, long Size);

/// <summary>每天第一次打开软件时自动存一份备份，误删或数据库损坏时用来恢复。</summary>
public static class AutoBackup
{
    /// <summary>最多保留的份数</summary>
    public const int Keep = 7;

    /// <summary>已有的自动备份，新的在前。</summary>
    public static List<BackupFile> List(string dir)
    {
        if (!Directory.Exists(dir)) return [];
        var all = new List<BackupFile>();
        foreach (var f in new DirectoryInfo(dir).GetFiles("auto-*.zip"))
            if (DateOnly.TryParseExact(Path.GetFileNameWithoutExtension(f.Name)[5..], "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)) all.Add(new(f.FullName, day, f.Length));
        return [.. all.OrderByDescending(x => x.Day)];
    }

    /// <summary>今天还没有备份时存一份，并删掉过旧的。返回是否存了新的。没有内容时不存，免得空备份挤掉有用的。</summary>
    public static bool Run(Store store, string dir, DateOnly today)
    {
        if (List(dir).Any(x => x.Day == today) || !store.HasContent) return false;
        // 数据库读不完整时这里会报错，旧备份因此不受影响
        var data = Backup.Export(store);
        Directory.CreateDirectory(dir);
        var file = Path.Combine(dir, $"auto-{today:yyyy-MM-dd}.zip");
        File.WriteAllBytes(file + ".tmp", data);
        File.Move(file + ".tmp", file, true);
        foreach (var x in List(dir).Skip(Keep)) File.Delete(x.Path);
        return true;
    }

    /// <summary>从自动备份恢复。只增不改，见 Backup.Import。</summary>
    /// <param name="changed">内容有变化的，也另存一份旧版本</param>
    public static ImportReport Restore(Store store, ISecretStore secrets, string file, bool changed = false)
    {
        var r = Backup.Import(store, File.ReadAllBytes(file), !changed);
        // 备份里没有密钥，但这台设备上保存过的还在
        foreach (var p in store.Profiles().Where(p => !p.HasKey && secrets.Get(p.SecretId) is not null)) store.Save(p with { HasKey = true });
        return r;
    }

    /// <summary>打开数据库。文件已损坏而又有自动备份时，把损坏的文件改名留下，再用备份重建。</summary>
    /// <param name="notice">重建过时，要告诉用户的话</param>
    public static Store Open(string path, string dir, ISecretStore secrets, out string? notice)
    {
        notice = null;
        try
        {
            return new(path);
        }
        // 11 为内容损坏，26 为不是数据库文件。被占用、没有权限等情况不能这样处理
        catch (SqliteException e) when (e.SqliteErrorCode is 11 or 26 && List(dir).Count > 0)
        {
            var kept = $"{path}.damaged-{DateTime.Now:yyyyMMdd-HHmmss}";
            string[] parts = ["", "-wal", "-shm"];
            void Move(string from, string to)
            {
                foreach (var x in parts)
                    if (File.Exists(from + x)) File.Move(from + x, to + x, true);
            }
            Move(path, kept);
            Store? store = null;
            try
            {
                store = new(path);
                foreach (var b in List(dir))
                {
                    try
                    {
                        Restore(store, secrets, b.Path);
                    }
                    catch (Exception x) when (x is CocException or IOException)
                    {
                        continue;
                    }
                    notice = $"数据文件已损坏，已用 {b.Day:M月d日} 的自动备份恢复，那之后的内容和偏好设置需要重新填写。损坏的文件保留为 {Path.GetFileName(kept)}。";
                    return store;
                }
            }
            catch
            {
                store?.Dispose();
                Move(kept, path);
                throw;
            }
            // 没有一份备份能用，恢复原状
            store.Dispose();
            foreach (var x in parts) File.Delete(path + x);
            Move(kept, path);
            throw;
        }
    }
}
