package com.aicoc.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.sqlite.SQLiteStatement
import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import com.aicoc.core.CocException
import com.aicoc.core.data.Row
import com.aicoc.core.data.Sql
import com.aicoc.core.importer.Importer
import com.aicoc.core.importer.PdfReader
import com.aicoc.core.llm.SecretStore
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.text.PDFTextStripper
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** 自带的 SQLite。系统数据库单行不能超过 2 MB，放不下长模组。由 Store 负责加锁。 */
class BundledSql(path: String) : Sql {
    private val c = BundledSQLiteDriver().open(path)

    private fun SQLiteStatement.bind(args: Array<out Any>) = args.forEachIndexed { i, a -> if (a is Long) bindLong(i + 1, a) else bindText(i + 1, a as String) }

    override fun exec(sql: String, vararg args: Any): Int {
        c.prepare(sql).use {
            it.bind(args)
            it.step()
        }
        return c.prepare("SELECT changes()").use {
            it.step()
            it.getLong(0).toInt()
        }
    }

    override fun <T> query(sql: String, vararg args: Any, map: (Row) -> T): List<T> = c.prepare(sql).use { s ->
        s.bind(args)
        val row = object : Row {
            override fun string(i: Int) = s.getText(i)
            override fun long(i: Int) = s.getLong(i)
        }
        buildList { while (s.step()) add(map(row)) }
    }

    override fun close() = c.close()
}

/** 数据库文件已损坏（11）或不是数据库（26）。自带的 SQLite 只把错误码写在文字里。 */
fun isDamaged(e: Exception): Boolean = Regex("""Error code: (\d+)""").find(e.message.orEmpty())?.let { it.groupValues[1].toInt() and 0xff } in listOf(11, 26)

/** API 密钥用系统 Keystore 里的 AES 密钥加密，主密钥无法导出。 */
class KeystoreSecrets(context: Context) : SecretStore {
    private companion object {
        const val ALIAS = "aicoc_api_keys"
        const val STORE = "AndroidKeyStore"
        const val CIPHER = "AES/GCM/NoPadding"
    }

    private val prefs = context.getSharedPreferences("aicoc_secrets", Context.MODE_PRIVATE)

    @Synchronized
    private fun master(): SecretKey {
        val ks = KeyStore.getInstance(STORE).apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).apply { init(spec) }.generateKey()
    }

    override fun set(id: String, value: String) {
        try {
            val c = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, master()) }
            val body = c.doFinal(value.toByteArray())
            prefs.edit().putString(id, "${c.iv.b64()}:${body.b64()}").commit()
        } catch (_: GeneralSecurityException) {
            throw CocException("系统的安全存储不可用，密钥没有保存")
        }
    }

    override fun delete(id: String) {
        prefs.edit().remove(id).commit()
    }

    /** 换机或清除锁屏后主密钥可能失效，这时当作没有保存过，提示重新填写。 */
    override fun get(id: String): String? {
        val (iv, body) = prefs.getString(id, null)?.split(':')?.takeIf { it.size == 2 } ?: return null
        return try {
            Cipher.getInstance(CIPHER).apply { init(Cipher.DECRYPT_MODE, master(), GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP))) }
                .doFinal(Base64.decode(body, Base64.NO_WRAP)).decodeToString()
        } catch (_: GeneralSecurityException) {
            null
        }
    }

    private fun ByteArray.b64() = Base64.encodeToString(this, Base64.NO_WRAP)
}

class PdfText(private val context: Context) : PdfReader {
    override fun read(data: ByteArray, onProgress: (page: Int, total: Int) -> Unit): List<String> {
        PDFBoxResourceLoader.init(context)
        try {
            PDDocument.load(ByteArrayInputStream(data), MemoryUsageSetting.setupMixed(32L * 1024 * 1024).setTempDir(context.cacheDir)).use { doc ->
                val total = doc.numberOfPages
                val stripper = PDFTextStripper().apply { sortByPosition = true }
                return (1..total).map {
                    onProgress(it, total)
                    stripper.startPage = it
                    stripper.endPage = it
                    stripper.getText(doc)
                }
            }
        } catch (_: InvalidPasswordException) {
            throw CocException("这个 PDF 有密码，请先解除密码")
        } catch (_: IOException) {
            throw CocException("无法读取这个 PDF，文件可能已损坏")
        }
    }
}

class PickedFile(val name: String, val data: ByteArray)

/** 读取用户选中的文件。先看大小，避免误选大文件时耗尽内存。 */
fun Context.readFile(uri: Uri): PickedFile {
    var name = uri.lastPathSegment?.substringAfterLast('/') ?: "文件"
    contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
        if (c.moveToFirst()) {
            if (!c.isNull(0)) name = c.getString(0)
            if (!c.isNull(1) && c.getLong(1) > Importer.MAX_FILE) throw CocException("文件超过 60 MB，请先拆分")
        }
    }
    try {
        val data = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: throw CocException("无法打开这个文件")
        return PickedFile(name, data)
    } catch (_: IOException) {
        throw CocException("无法读取这个文件")
    } catch (_: SecurityException) {
        throw CocException("没有权限读取这个文件，请重新选择")
    }
}

fun Context.writeFile(uri: Uri, data: ByteArray) = try {
    contentResolver.openOutputStream(uri, "wt")?.use { it.write(data) } ?: throw CocException("无法写入这个位置")
} catch (_: IOException) {
    throw CocException("保存失败，可能是空间不足")
}

/** 裁成方形并压缩成 data: URL。 */
fun makeAvatar(data: ByteArray): String {
    val size = 256
    val src = try {
        if (Build.VERSION.SDK_INT >= 28) ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) { d, info, _ ->
            d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            d.setTargetSampleSize(maxOf(1, minOf(info.size.width, info.size.height) / size))
        } else {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, o)
            o.inSampleSize = maxOf(1, minOf(o.outWidth, o.outHeight) / size)
            o.inJustDecodeBounds = false
            BitmapFactory.decodeByteArray(data, 0, data.size, o)
        }
    } catch (_: IOException) {
        null
    } ?: throw CocException("无法读取这张图片")
    val side = minOf(src.width, src.height)
    val left = (src.width - side) / 2
    // 立绘通常头在上方，竖图从顶部裁
    val top = if (src.height > src.width) 0 else (src.height - side) / 2
    val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    Canvas(out).apply {
        drawColor(Color.WHITE)
        drawBitmap(src, Rect(left, top, left + side, top + side), Rect(0, 0, size, size), Paint(Paint.FILTER_BITMAP_FLAG))
    }
    val bytes = ByteArrayOutputStream().also { out.compress(Bitmap.CompressFormat.JPEG, 85, it) }.toByteArray()
    return "data:image/jpeg;base64,${Base64.encodeToString(bytes, Base64.NO_WRAP)}"
}

fun decodeAvatar(url: String): Bitmap? = try {
    Base64.decode(url.substringAfter("base64,", ""), Base64.DEFAULT).let { BitmapFactory.decodeByteArray(it, 0, it.size) }
} catch (_: IllegalArgumentException) {
    null
}

/** 缩放并压缩手书图片（保持长宽比，长边最多 1600px），返回 data:image/jpeg;base64,... */
fun makeHandout(data: ByteArray): String {
    val maxSide = 1600
    val src = try {
        if (Build.VERSION.SDK_INT >= 28) ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) { d, info, _ ->
            d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val longest = maxOf(info.size.width, info.size.height)
            if (longest > maxSide) d.setTargetSampleSize(maxOf(1, longest / maxSide))
        } else {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, o)
            val longest = maxOf(o.outWidth, o.outHeight)
            if (longest > maxSide) o.inSampleSize = maxOf(1, longest / maxSide)
            o.inJustDecodeBounds = false
            BitmapFactory.decodeByteArray(data, 0, data.size, o)
        }
    } catch (_: IOException) {
        null
    } ?: throw CocException("无法读取这张图片")
    val longest = maxOf(src.width, src.height)
    val scaled = if (longest > maxSide) {
        val ratio = maxSide.toFloat() / longest
        Bitmap.createScaledBitmap(src, maxOf(1, (src.width * ratio).toInt()), maxOf(1, (src.height * ratio).toInt()), true)
    } else src
    fun encode(q: Int): String {
        val bytes = ByteArrayOutputStream().also { scaled.compress(Bitmap.CompressFormat.JPEG, q, it) }.toByteArray()
        return "data:image/jpeg;base64,${Base64.encodeToString(bytes, Base64.NO_WRAP)}"
    }
    var url = encode(85)
    if (url.length > 1_100_000) url = encode(72)
    if (url.length > 1_600_000) throw CocException("图片压缩后仍然过大，请换一张分辨率更低的图片")
    return url
}

/** 生成二维码位图（复用已引入的 zxing-android-embedded）。 */
fun makeQrBitmap(text: String, size: Int = 512): Bitmap? = try {
    com.journeyapps.barcodescanner.BarcodeEncoder().encodeBitmap(text, com.google.zxing.BarcodeFormat.QR_CODE, size, size)
} catch (_: Exception) {
    null
}
