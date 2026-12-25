package com.aicoc.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/** 生成期间用前台服务保活，完成后或轮到玩家时发通知。 */
object Notify {
    const val CHANNEL_GENERATE = "generate"
    const val CHANNEL_TURN = "turn"
    const val ID_GENERATE = 1001
    const val ID_TURN = 1002
    const val EXTRA_TITLE = "title"
    const val EXTRA_DETAIL = "detail"
    const val ACTION_STOP = "com.aicoc.app.STOP_SERVICE"

    fun ensureChannels(context: Context) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_GENERATE) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_GENERATE, "生成进度", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "AI 生成回复期间在后台保持连接"
                },
            )
        }
        if (nm.getNotificationChannel(CHANNEL_TURN) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_TURN, "轮到你了", NotificationManager.IMPORTANCE_DEFAULT).apply {
                    description = "软件不在前台时提醒生成完成或需要掷骰"
                },
            )
        }
    }

    private fun openIntent(context: Context): PendingIntent {
        val i = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(context, 0, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun buildGenerating(context: Context, title: String, detail: String): Notification =
        Notification.Builder(context, CHANNEL_GENERATE)
            .setSmallIcon(android.R.drawable.ic_popup_sync)
            .setContentTitle(title.ifEmpty { "D101 正在生成" })
            .setContentText(detail.ifEmpty { "正在等待模型响应…" })
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openIntent(context))
            .build()

    fun setGenerating(context: Context, active: Boolean, title: String = "", detail: String = "") {
        ensureChannels(context)
        val intent = Intent(context, GenerateService::class.java).apply {
            if (!active) action = ACTION_STOP
            else {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_DETAIL, detail)
            }
        }
        try {
            if (active) context.startForegroundService(intent)
            else context.stopService(intent)
        } catch (_: RuntimeException) {
            // 后台受限或系统拒绝启动前台服务时不崩溃
        }
    }

    fun notifyTurn(context: Context, title: String, body: String) {
        ensureChannels(context)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val n = Notification.Builder(context, CHANNEL_TURN)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title.ifEmpty { "D101" })
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(openIntent(context))
            .build()
        try {
            nm.notify(ID_TURN, n)
        } catch (_: SecurityException) {
        }
    }

    fun cancelTurn(context: Context) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(ID_TURN)
    }
}

class GenerateService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == Notify.ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        Notify.ensureChannels(this)
        val n = Notify.buildGenerating(
            this,
            intent?.getStringExtra(Notify.EXTRA_TITLE).orEmpty(),
            intent?.getStringExtra(Notify.EXTRA_DETAIL).orEmpty(),
        )
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(Notify.ID_GENERATE, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(Notify.ID_GENERATE, n)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
