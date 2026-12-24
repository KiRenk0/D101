package com.aicoc.core

import com.aicoc.core.net.ReleaseFile
import com.aicoc.core.net.Updater
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.asResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.security.MessageDigest

class UpdateTest {
    @get:Rule val temp = TemporaryFolder()
    private val store = memoryStore()
    private val dir by lazy { File(temp.root, "u") }
    private val data = ByteArray(200_000) { (it * 7).toByte() }
    private val good = ReleaseFile("D101-9.0.0-android.apk", data.size.toLong(), MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }, "https://github.com/KiRenk0/D101/releases/download/v9.0.0/D101-9.0.0-android.apk")
    private val seen = mutableListOf<String>()

    private class Page(val code: Int, val body: ByteArray = ByteArray(0), val location: String? = null, val cut: Boolean = false)

    private fun make(version: String = "0.4.0", reply: (Request, Int) -> Page): Updater {
        val web = Interceptor { chain ->
            val req = chain.request()
            seen += "${req.url} ${req.header("Range").orEmpty()}".trim()
            val p = reply(req, seen.size)
            val source = object : ForwardingSource(Buffer().write(p.body)) {
                override fun read(sink: Buffer, byteCount: Long) = super.read(sink, byteCount).also { if (it < 0 && p.cut) throw IOException("断线") }
            }
            Response.Builder().request(req).protocol(Protocol.HTTP_1_1).code(p.code).message("mock").apply { p.location?.let { header("Location", it) } }.body(source.buffer().asResponseBody()).build()
        }
        return Updater(OkHttpClient.Builder().addInterceptor(web).build(), store, version, dir, 0)
    }

    private fun tag(v: String) = Page(200, """{"tag_name":"$v","body":"说明"}""".toByteArray())
    private suspend fun error(block: suspend () -> Unit): String = try {
        block()
        "没有报错"
    } catch (e: CocException) {
        e.message!!
    }

    @Test fun checksAndRemembers() = runBlocking {
        var u = make { _, _ -> tag("v9.0.0") }
        assertTrue(u.due)
        assertEquals("9.0.0", u.check()?.version)
        assertEquals(listOf("https://api.github.com/repos/KiRenk0/D101/releases/latest"), seen)
        assertFalse(u.due)

        // 重新打开后仍记得，忽略后只是不再主动提醒
        u = make { _, _ -> tag("v9.0.0") }
        u.skip(u.notice()!!)
        assertNull(u.notice())
        assertEquals("9.0.0", u.newest()?.version)
        // 升级之后不再提示
        assertNull(make("9.0.0") { _, _ -> tag("v9.0.0") }.newest())
        assertNull(make { _, _ -> tag("v0.4.0") }.check())
    }

    @Test fun explainsFailures() = runBlocking {
        for ((code, text) in listOf(403 to "限制了查询次数", 404 to "没有找到已发布的版本", 502 to "连不上 GitHub")) {
            val u = make { _, _ -> Page(code) }
            assertTrue(text in error { u.check() })
            assertTrue(u.due)
        }
    }

    @Test fun refusesOtherSites() = runBlocking {
        for (to in listOf("https://example.com/x.apk", "http://github.com/x.apk", "https://evilgithubusercontent.com/x.apk")) {
            seen.clear()
            assertTrue("更新地址不正确" in error { make { _, _ -> Page(302, location = to) }.download(good) {} })
            assertEquals(1, seen.size)
        }
    }

    @Test fun resumesAfterBreaks() = runBlocking {
        val cdn = "https://release-assets.githubusercontent.com/a?sig=1"
        val u = make { r, n ->
            if (r.url.host == "github.com") Page(302, location = cdn) else when (n) {
                2 -> Page(200, data.copyOf(70_000), cut = true)
                4 -> Page(503)
                else -> Page(206, data.copyOfRange(70_000, data.size))
            }
        }
        dir.mkdirs()
        File(dir, "D101-8.0.0-android.apk").writeText("旧安装包")
        val steps = mutableListOf<Float>()
        assertArrayEquals(data, u.download(good, steps::add).readBytes())
        assertEquals(listOf(good.name), dir.list()!!.toList())
        assertTrue(seen.last().endsWith("bytes=70000-"))
        assertEquals(1f, steps.last())
        assertEquals(steps.sorted(), steps)
        // 已下载好的直接使用
        val count = seen.size
        u.download(good) {}
        assertEquals(count, seen.size)
    }

    @Test fun rejectsWrongContent() = runBlocking {
        for (body in listOf(data.copyOf().also { it[5]++ }, data + 1)) {
            assertTrue("校验不通过" in error { make { _, _ -> Page(200, body) }.download(good) {} })
            assertEquals(0, dir.list()!!.size)
        }
        seen.clear()
        assertTrue("没有提供校验值" in error { make { _, _ -> Page(500) }.download(good.copy(sha256 = "")) {} })
        assertEquals(0, seen.size)
    }

    @Test fun givesUpAndCleansUp() = runBlocking {
        val u = make { _, _ -> throw IOException("断网") }
        assertTrue("连不上 GitHub" in error { u.download(good) {} })
        assertEquals(3, seen.size)
        u.cleanUp()
        assertFalse(dir.exists())
    }

    /** 离开页面会取消下载，要立刻停下，并保留已下载的部分。 */
    @Test fun cancels() = runBlocking {
        val u = make { _, _ -> Page(200, data.copyOf(100_000)) }
        val job = launch { u.download(good) { Thread.sleep(50) } }
        while (File(dir, good.name + ".part").length() == 0L) delay(5)
        job.cancelAndJoin()
        assertFalse(File(dir, good.name).exists())
        assertTrue(File(dir, good.name + ".part").length() > 0)
    }
}
