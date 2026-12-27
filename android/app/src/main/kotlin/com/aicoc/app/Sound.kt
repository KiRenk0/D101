package com.aicoc.app

import android.content.Context
import android.media.MediaPlayer
import android.net.Uri
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.aicoc.core.RetractEvent
import com.aicoc.core.SafetyEvent
import com.aicoc.core.SafetyKind
import com.aicoc.core.Speech
import com.aicoc.core.SpeechLine
import com.aicoc.core.play.Services
import com.aicoc.core.play.Table
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.Serializable
import java.io.File
import java.util.Locale
import kotlin.random.Random

@Serializable
data class SoundFile(val name: String, val path: String)

/** 用系统自带的 TextToSpeech 分角色朗读。只在本机处理，不联网。 */
object Voice {
    private var tts: TextToSpeech? = null
    private var ready = false
    private var failed = false
    private var services: Services? = null
    private val queue = ArrayDeque<SpeechLine>()
    private var seq = 0

    fun init(context: Context, services: Services) {
        this.services = services
        if (tts != null || failed) return
        try {
            tts = TextToSpeech(context.applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    ready = true
                    tts?.language = Locale.SIMPLIFIED_CHINESE
                    tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) {}
                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {}
                    })
                    flush()
                } else {
                    failed = true
                }
            }
        } catch (e: RuntimeException) {
            failed = true
            Log.w("AiCoc", "系统语音不可用", e)
        }
    }

    private fun flush() {
        while (queue.isNotEmpty() && ready) {
            val line = queue.removeFirst()
            speakNow(line)
        }
    }

    fun say(line: SpeechLine) {
        val engine = tts ?: return
        if (!ready) {
            queue += line
            return
        }
        speakNow(line)
    }

    private fun speakNow(line: SpeechLine) {
        val engine = tts ?: return
        val p = services?.prefs?.value
        val rate = (1.0f + (p?.readRate ?: 0).coerceIn(-5, 5) * 0.1f).coerceIn(0.5f, 1.8f)
        val pitch = (1.0f + Speech.pitch(line.role) * 0.04f).coerceIn(0.6f, 1.5f)
        val volume = ((p?.readVolume ?: 80).coerceIn(0, 100) / 100f)
        engine.setSpeechRate(rate)
        engine.setPitch(pitch)
        val params = Bundle().apply { putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, volume) }
        for (part in Speech.split(line.text)) {
            engine.speak(part, TextToSpeech.QUEUE_ADD, params, "d101-${seq++}")
        }
    }

    fun stop() {
        queue.clear()
        try {
            tts?.stop()
        } catch (_: RuntimeException) {
        }
    }
}

/** 用户自己导入的环境声，循环播放。只在本机，不发给别人。 */
object Ambient {
    private const val KEY = "sounds"
    private var player: MediaPlayer? = null
    private val playingNow = MutableStateFlow<String?>(null)
    val playing: StateFlow<String?> = playingNow
    private val filesNow = MutableStateFlow<List<SoundFile>>(emptyList())
    val files: StateFlow<List<SoundFile>> = filesNow

    fun load(services: Services) {
        filesNow.value = services.store.setting<List<SoundFile>>(KEY).orEmpty()
    }

    fun save(services: Services, list: List<SoundFile>) {
        if (list.isEmpty()) services.store.removeSetting(KEY) else services.store.setSetting(KEY, list)
        filesNow.value = list
    }

    fun importFile(context: Context, services: Services, name: String, data: ByteArray) {
        val dir = File(context.filesDir, "sounds").apply { mkdirs() }
        val ext = name.substringAfterLast('.', "mp3").lowercase().take(8)
        val base = name.substringBeforeLast('.').ifEmpty { "环境声" }.take(40)
        val file = File(dir, "${System.currentTimeMillis()}-${base.replace(Regex("[\\\\/:*?\"<>|]"), "_")}.$ext")
        file.writeBytes(data)
        save(services, filesNow.value + SoundFile(base, file.absolutePath))
    }

    fun remove(services: Services, f: SoundFile) {
        if (playingNow.value == f.path) stop()
        try { File(f.path).delete() } catch (_: Throwable) {}
        save(services, filesNow.value.filter { it.path != f.path })
    }

    fun play(services: Services, f: SoundFile, onError: (String) -> Unit = {}) {
        val file = File(f.path)
        if (!file.exists()) {
            onError("找不到“${f.name}”的文件，请重新添加")
            return
        }
        stop()
        try {
            val vol = (services.prefs.value.soundVolume.coerceIn(0, 100) / 100f)
            val p = MediaPlayer().apply {
                setDataSource(file.absolutePath)
                isLooping = true
                setVolume(vol, vol)
                setOnErrorListener { _, _, _ ->
                    stop()
                    onError("“${f.name}”播放不了，请换成 mp3、wav 或 m4a")
                    true
                }
                prepare()
                start()
            }
            player = p
            playingNow.value = f.path
        } catch (e: RuntimeException) {
            stop()
            onError("“${f.name}”播放不了：${e.message ?: "未知错误"}")
        }
    }

    fun setVolume(v: Int) {
        val vol = v.coerceIn(0, 100) / 100f
        try { player?.setVolume(vol, vol) } catch (_: Throwable) {}
    }

    fun stop() {
        val p = player ?: return
        player = null
        playingNow.value = null
        try { p.stop() } catch (_: Throwable) {}
        try { p.release() } catch (_: Throwable) {}
    }
}

/** 跟着记录朗读新出现的内容。安全牌、撤回或喊“等等”时立刻停播。 */
class Reader(t: Table, private val services: Services) {
    private var last = t.view.state.lastSeq
    private var holder: String? = null

    fun update(t: Table) {
        val s = t.view.state
        val fresh = t.view.log.filter { it.seq > last }
        last = maxOf(last, s.lastSeq)
        val quiet = fresh.indexOfLast { (it is SafetyEvent && it.kind != SafetyKind.Resume) || it is RetractEvent }
        if (quiet >= 0) {
            Voice.stop()
            if (fresh[quiet] is SafetyEvent) Ambient.stop()
        } else if (t.holder != null && t.holder != holder) {
            Voice.stop()
        }
        holder = t.holder
        if (!services.prefs.value.read || s.paused || t.holder != null) return
        for (e in fresh.drop(quiet + 1)) {
            Speech.of(e, s.seats)?.let(Voice::say)
        }
    }
}

/** 公开掷骰时先滚几下再显示结果。结果早已算好，这里只是演示。 */
@Composable
fun DiceRollAnim(active: Boolean, calm: Boolean, max: Int, content: @Composable () -> Unit) {
    if (!active || calm) {
        content()
        return
    }
    var spin by remember { mutableIntStateOf(0) }
    var done by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        repeat(8) {
            spin = Random.nextInt(1, maxOf(2, max) + 1)
            delay(55)
        }
        done = true
    }
    Box(contentAlignment = Alignment.Center) {
        Box(Modifier.alpha(if (done) 1f else 0f)) { content() }
        if (!done) Text("$spin", fontSize = 22.sp, fontWeight = FontWeight.Bold)
    }
}
