package com.aicoc.core.data

import com.aicoc.core.CocException
import com.aicoc.core.llm.SecretStore
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** @param day 形如 2026-12-25 */
class BackupFile(val file: File, val day: String) {
    val size: Long get() = file.length()

    /** 界面上的写法，如“12月25日” */
    val label: String get() = day.split('-').let { (_, m, d) -> "${m.toInt()}月${d.toInt()}日" }
}

/** 每天第一次打开软件时自动存一份备份，误删或数据库损坏时用来恢复。 */
object AutoBackup {
    /** 最多保留的份数 */
    const val KEEP = 7
    private val name = Regex("""auto-(\d{4}-\d{2}-\d{2})\.zip""")

    fun today(): String = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(Date())

    /** 已有的自动备份，新的在前。 */
    fun list(dir: File): List<BackupFile> = dir.listFiles().orEmpty().mapNotNull { f -> name.matchEntire(f.name)?.let { BackupFile(f, it.groupValues[1]) } }.sortedByDescending { it.day }

    /** 今天还没有备份时存一份，并删掉过旧的。返回是否存了新的。没有内容时不存，免得空备份挤掉有用的。 */
    fun run(store: Store, dir: File, today: String = today()): Boolean {
        if (list(dir).any { it.day == today } || !store.hasContent) return false
        // 数据库读不完整时这里会报错，旧备份因此不受影响
        val data = Backup.export(store)
        dir.mkdirs()
        val tmp = File(dir, "auto-$today.zip.tmp")
        tmp.writeBytes(data)
        if (!tmp.renameTo(File(dir, "auto-$today.zip"))) throw IOException("无法写入备份文件")
        list(dir).drop(KEEP).forEach { it.file.delete() }
        return true
    }

    /**
     * 从自动备份恢复。只增不改，见 Backup.import。
     *
     * @param changed 内容有变化的，也另存一份旧版本
     */
    fun restore(store: Store, secrets: SecretStore, file: File, changed: Boolean = false): ImportReport {
        val r = Backup.import(store, file.readBytes(), !changed)
        // 备份里没有密钥，但这台设备上保存过的还在
        for (p in store.profiles()) if (!p.hasKey && secrets.get(p.secretId) != null) store.save(p.copy(hasKey = true))
        return r
    }

    /** @param notice 用备份重建过时，要告诉用户的话 */
    class Opened(val store: Store, val notice: String?)

    /**
     * 打开数据库。文件已损坏而又有自动备份时，把损坏的文件改名留下，再用备份重建。
     *
     * @param damaged 这个错误是否说明文件已损坏。被占用、没有权限等情况不能这样处理
     */
    fun open(path: File, dir: File, secrets: SecretStore, sql: (String) -> Sql, damaged: (Exception) -> Boolean): Opened {
        fun store(): Store {
            val db = sql(path.path)
            try {
                return Store(db)
            } catch (e: Exception) {
                db.close()
                throw e
            }
        }
        try {
            return Opened(store(), null)
        } catch (e: Exception) {
            if (!damaged(e) || list(dir).isEmpty()) throw e
            val kept = File("${path.path}.damaged-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(Date())}")
            val parts = listOf("", "-wal", "-shm", "-journal")
            fun move(from: File, to: File) = parts.forEach { File(from.path + it).renameTo(File(to.path + it)) }
            move(path, kept)
            var fresh: Store? = null
            try {
                val s = store().also { fresh = it }
                for (b in list(dir)) {
                    try {
                        restore(s, secrets, b.file)
                    } catch (_: CocException) {
                        continue
                    } catch (_: IOException) {
                        continue
                    }
                    return Opened(s, "数据文件已损坏，已用 ${b.label} 的自动备份恢复。那之后的内容和偏好设置需要重新填写。")
                }
            } catch (_: Exception) {
            }
            // 没有一份备份能用，恢复原状
            fresh?.close()
            parts.forEach { File(path.path + it).delete() }
            move(kept, path)
            throw e
        }
    }
}
