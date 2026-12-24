package com.aicoc.core.net

import com.aicoc.core.CocException
import com.aicoc.core.data.Store
import com.aicoc.core.json
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/** @param sha256 GitHub 提供的校验值，没有时为空，不能自动安装 */
@Serializable
data class ReleaseFile(val name: String, val size: Long, val sha256: String, val url: String)

@Serializable
data class Release(val version: String, val notes: String, val files: List<ReleaseFile>) {
    fun file(suffix: String) = files.find { it.name.endsWith(suffix) }
}

/** @param skipped 用户选择忽略的版本 */
@Serializable
data class UpdateState(val checkedAt: Long = 0, val found: Release? = null, val skipped: String = "")

/** 从 GitHub 发布页检查并下载新版本。只读取公开信息，不发送任何内容。 */
class Updater(http: OkHttpClient, private val store: Store, val version: String, private val dir: File, private val retryDelayMs: Long = 2000) {
    companion object {
        private const val LATEST = "https://api.github.com/repos/KiRenk0/D101/releases/latest"
        const val PAGE = "https://github.com/KiRenk0/D101/releases/latest"
        private const val OFFLINE = "连不上 GitHub。可以稍后再试，或点“打开下载页”用浏览器下载"
        private const val DAY = 86_400_000L

        // ---------- 规则，与 Windows 端一致 ----------

        private val versionText = Regex("v?([0-9]{1,6})\\.([0-9]{1,6})(?:\\.([0-9]{1,6}))?")
        private val safeName = Regex("[A-Za-z0-9][A-Za-z0-9._-]*")
        private val digest = Regex("sha256:([0-9a-fA-F]{64})")
        private val link = Regex("\\[([^\\]\\n]*)\\]\\([^)\\n]*\\)")
        private val mark = Regex("\\A(?:#{1,6} +|> ?)")
        private val bullet = Regex("\\A[-*] +")

        private fun parts(v: String): List<Int>? = versionText.matchEntire(v)?.groupValues?.drop(1)?.map { it.ifEmpty { "0" }.toInt() }

        /** a 是否比 b 新。读不懂的版本号一律不算新。 */
        fun newer(a: String, b: String): Boolean {
            val x = parts(a) ?: return false
            val y = parts(b) ?: return false
            for (i in 0..2) if (x[i] != y[i]) return x[i] > y[i]
            return false
        }

        /** 取“更新内容”一节，去掉标记符号和表格。没有这一节时用全文。 */
        fun plainNotes(body: String): String {
            var lines = body.replace("\r\n", "\n").split('\n').map { it.trim() }
            val at = lines.indexOf("## 更新内容")
            if (at >= 0) lines = lines.drop(at + 1).takeWhile { !it.startsWith("## ") }
            val text = StringBuilder()
            var blank = false
            for (l in lines) {
                if (l.startsWith('|')) continue
                val s = l.replace(mark, "").replace(bullet, "• ").replace(link, "$1").replace("**", "").replace("`", "").trim()
                if (s.isEmpty()) {
                    blank = text.isNotEmpty()
                    continue
                }
                if (text.isNotEmpty()) text.append(if (blank) "\n\n" else "\n")
                text.append(s)
                blank = false
            }
            return if (text.length > 2000) text.substring(0, 2000) + "…" else text.toString()
        }

        fun parse(text: String): Release {
            val d = try {
                json.parseToJsonElement(text) as? JsonObject
            } catch (_: IllegalArgumentException) {
                null
            } ?: throw CocException("GitHub 返回的内容不完整，请稍后再试")
            fun JsonObject.str(key: String) = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
            val v = parts(d.str("tag_name")) ?: throw CocException("读不出最新的版本号，请到下载页查看")
            val files = (d["assets"] as? JsonArray).orEmpty().filterIsInstance<JsonObject>().mapNotNull { a ->
                val name = a.str("name")
                val url = a.str("browser_download_url")
                if (!safeName.matches(name) || !url.startsWith("https://")) return@mapNotNull null
                val size = (a["size"] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull ?: 0
                ReleaseFile(name, size, digest.matchEntire(a.str("digest"))?.groupValues?.get(1)?.lowercase().orEmpty(), url)
            }
            return Release(v.joinToString("."), plainNotes(d.str("body")), files)
        }

        /** 底层不自动跳转，这里只跟随到 GitHub 自己的域名。 */
        private fun trusted(u: HttpUrl) = u.isHttps && (u.host == "github.com" || u.host == "api.github.com" || u.host.endsWith(".githubusercontent.com"))
    }

    private val http = http.newBuilder().followRedirects(false).followSslRedirects(false).connectTimeout(30, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build()
    private val now = MutableStateFlow(store.setting<UpdateState>("update") ?: UpdateState())
    val state: StateFlow<UpdateState> = now

    /** 已经查到的新版本，不论是否忽略过 */
    fun newest(s: UpdateState = now.value): Release? = s.found?.takeIf { newer(it.version, version) }

    /** 需要主动提醒的新版本 */
    fun notice(s: UpdateState = now.value): Release? = newest(s)?.takeIf { it.version != s.skipped }

    /** 距离上次检查超过一天 */
    val due get() = System.currentTimeMillis() - now.value.checkedAt !in 0 until DAY

    private fun save(s: UpdateState) {
        now.value = s
        store.setSetting("update", s)
    }

    suspend fun skip(r: Release) = withContext(Dispatchers.IO) { save(now.value.copy(skipped = r.version)) }

    // ---------- 网络 ----------

    /** 读网络出错算断线，可以重试；写磁盘出错则照常报告。 */
    private class Broken(cause: IOException) : Exception(cause)

    private suspend fun <T> get(url: String, from: Long, use: suspend (Response) -> T): T {
        var u = url.toHttpUrlOrNull()
        for (i in 0 until 6) {
            val at = u?.takeIf(::trusted) ?: break
            val req = Request.Builder().url(at).header("User-Agent", "D101").apply { if (from > 0) header("Range", "bytes=$from-") }.build()
            val call = http.newCall(req)
            var result: Result<T>? = null
            u = coroutineScope {
                // 取消时立即断开，不等读取超时
                val watch = launch(Dispatchers.Default) {
                    try {
                        awaitCancellation()
                    } finally {
                        call.cancel()
                    }
                }
                try {
                    val r = try {
                        call.execute()
                    } catch (e: IOException) {
                        ensureActive()
                        throw Broken(e)
                    }
                    r.use {
                        val to = r.header("Location")
                        when {
                            r.code == 200 || r.code == 206 -> {
                                result = Result.success(use(r))
                                null
                            }
                            r.code in listOf(301, 302, 303, 307, 308) && to != null -> at.resolve(to)
                            r.code >= 500 -> throw Broken(IOException("${r.code}"))
                            r.code == 403 || r.code == 429 -> throw CocException("GitHub 暂时限制了查询次数，请过一小时再试，或点“打开下载页”")
                            r.code == 404 -> throw CocException("没有找到已发布的版本，请到下载页查看")
                            else -> throw CocException("GitHub 拒绝了请求（${r.code}），请稍后再试")
                        }
                    }
                } finally {
                    watch.cancel()
                }
            }
            result?.let { return it.getOrThrow() }
        }
        throw CocException("更新地址不正确，请到下载页手动下载")
    }

    /** @return 比当前新的版本；已是最新时为 null */
    suspend fun check(): Release? = withContext(Dispatchers.IO) {
        val text = try {
            get(LATEST, 0) {
                try {
                    it.body.string()
                } catch (e: IOException) {
                    throw Broken(e)
                }
            }
        } catch (_: Broken) {
            throw CocException(OFFLINE)
        }
        save(now.value.copy(checkedAt = System.currentTimeMillis(), found = parse(text)))
        newest()
    }

    private fun hash(f: File): String {
        val d = MessageDigest.getInstance("SHA-256")
        f.inputStream().use { s ->
            val buffer = ByteArray(81920)
            while (true) {
                val n = s.read(buffer)
                if (n < 0) break
                d.update(buffer, 0, n)
            }
        }
        return d.digest().joinToString("") { "%02x".format(it) }
    }

    private fun InputStream.next(buffer: ByteArray) = try {
        read(buffer)
    } catch (e: IOException) {
        throw Broken(e)
    }

    /**
     * 下载并核对校验值。断线后从断点继续；已经下载好的不再重复下载。
     * @param progress 0 到 1，在后台线程调用
     */
    suspend fun download(file: ReleaseFile, progress: (Float) -> Unit): File = withContext(Dispatchers.IO) {
        if (file.sha256.isEmpty() || file.size <= 0) throw CocException("这个版本没有提供校验值，请到下载页手动下载")
        dir.mkdirs()
        val path = File(dir, file.name)
        val part = File(dir, file.name + ".part")
        dir.listFiles()?.forEach { if (it != path && it != part) it.delete() }
        if (path.exists()) {
            if (hash(path) == file.sha256) return@withContext path
            path.delete()
        }
        if (part.length() > file.size) part.delete()

        var stuck = 0
        while (true) {
            val start = part.length()
            if (start == file.size) break
            var got = start
            try {
                get(file.url, start) { r ->
                    if (r.code == 200) got = 0
                    FileOutputStream(part, got > 0).use { to ->
                        val from = r.body.byteStream()
                        val buffer = ByteArray(81920)
                        while (true) {
                            val n = from.next(buffer)
                            ensureActive()
                            if (n < 0) break
                            got += n
                            if (got > file.size) break
                            to.write(buffer, 0, n)
                            progress(got.toFloat() / file.size)
                        }
                    }
                }
            } catch (_: Broken) {
                ensureActive()
            }
            if (got >= file.size) break
            stuck = if (got > start) 0 else stuck + 1
            if (stuck >= 3) throw CocException("$OFFLINE。已下载的部分会保留")
            delay(retryDelayMs)
        }
        if (hash(part) != file.sha256) {
            part.delete()
            throw CocException("下载的文件校验不通过，已删除，请重新下载")
        }
        if (!part.renameTo(path)) throw CocException("无法保存安装包，请检查剩余空间")
        path
    }

    /** 升级完成后清掉安装包。还有新版本待装时保留，方便接着下载。 */
    suspend fun cleanUp() = withContext(Dispatchers.IO) { if (newest() == null) dir.deleteRecursively() }
}
