package com.youpipe.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import org.json.JSONObject

internal class SubscriptionNotifications(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val manager = activity.getSystemService(NotificationManager::class.java)
    private val channel = MethodChannel(messenger, "youpipe/subscription-notifications")
    private val prefs = activity.getSharedPreferences("subscription_notification_actions", 0)
    private val publisher = SubscriptionNoticePublisher(activity.applicationContext)
    private var action: Map<String, String>? = null
    private var generation = 0

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "permission" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 17)
                    result.success(null)
                }
                "scheduleSync" -> {
                    @Suppress("UNCHECKED_CAST")
                    SubscriptionAlertWorker.schedule(activity, call.arguments as Map<String, String>)
                    result.success(null)
                }
                "cancelSync" -> {
                    SubscriptionAlertWorker.cancel(activity)
                    result.success(null)
                }
                "takeAction" -> {
                    result.success(action)
                    action = null
                }
                "clear" -> {
                    generation++
                    manager.activeNotifications.filter { it.tag?.startsWith("subscriptions:") == true }
                        .forEach { manager.cancel(it.tag, 0) }
                    prefs.edit().clear().apply()
                    result.success(null)
                }
                "post" -> {
                    if (!manager.areNotificationsEnabled()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    @Suppress("UNCHECKED_CAST")
                    val data = call.arguments as Map<String, String>
                    val postingGeneration = generation
                    Thread {
                        val logo = publisher.image(data["avatar"])
                        val picture = publisher.image(data["thumbnail"])
                        activity.runOnUiThread {
                            result.success(generation == postingGeneration &&
                                runCatching { publisher.post(data, logo, picture) }.getOrDefault(false))
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    fun accept(intent: Intent?) {
        val token = intent?.getStringExtra("subscriptionNoticeToken") ?: return
        val command = intent.getStringExtra("subscriptionNoticeCommand") ?: return
        if (command !in setOf("play", "mute", "later")) return
        val entry = prefs.getString(token, null) ?: return
        prefs.edit().remove(token).apply()
        val data = JSONObject(entry)
        manager.cancel(data.getString("tag"), 0)
        action = data.keys().asSequence().associateWith(data::getString) + ("command" to command)
        channel.invokeMethod("actionReady", null)
    }

}

internal class SubscriptionNoticePublisher(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val prefs = context.getSharedPreferences("subscription_notification_actions", 0)

    fun post(data: Map<String, String>, logo: Bitmap?, picture: Bitmap?): Boolean {
        if (!manager.areNotificationsEnabled()) return false
        val id = "youtube_subscriptions"
        val spanish = data["language"] == "es"
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
            NotificationChannel(id, if (spanish) "Suscripciones" else "Subscriptions", NotificationManager.IMPORTANCE_DEFAULT)
        )
        val tag = "subscriptions:" + data.getValue("id")
        val token = UUID.randomUUID().toString()
        val editor = prefs.edit()
        val now = System.currentTimeMillis()
        for ((key, value) in prefs.all) {
            if (value !is String || now - JSONObject(value).optLong("created") > 604800000L) editor.remove(key)
        }
        editor.putString(token, JSONObject(data + ("tag" to tag) + ("created" to now.toString())).toString()).apply()
        fun pending(command: String): PendingIntent {
            val intent = Intent(context, MainActivity::class.java)
                .setAction("com.youpipe.app.SUBSCRIPTION.$command.$token")
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra("subscriptionNoticeToken", token)
                .putExtra("subscriptionNoticeCommand", command)
            return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        }
        val play = pending("play")
        @Suppress("DEPRECATION")
        val notice = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, id) else Notification.Builder(context))
            .setSmallIcon(R.drawable.ic_stat_youpipe)
            .setLargeIcon(logo)
            .setContentTitle(data.getValue("channel"))
            .setSubText(if (data["preview"] == "true") if (spanish) "Prueba" else "Test" else null)
            .setWhen(now)
            .setShowWhen(true)
            .setContentText(data.getValue("title"))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(play)
            .setAutoCancel(true)
            // Android auto-groups unassigned alerts. A unique key keeps each upload separate.
            .setGroup(tag)
            .addAction(Notification.Action.Builder(null, if (spanish) "Reproducir" else "Play", play).build())
            .addAction(Notification.Action.Builder(null, if (spanish) "Desactivar" else "Mute", pending("mute")).build())
            .addAction(Notification.Action.Builder(null, if (spanish) "Ver más tarde" else "Watch later", pending("later")).build())
        if (picture != null) notice.setStyle(Notification.BigPictureStyle().bigPicture(picture))
        else notice.setStyle(Notification.BigTextStyle().bigText(data.getValue("title")))
        manager.notify(tag, 0, notice.build())
        return true
    }

    fun image(value: String?): Bitmap? = runCatching {
        val url = URL(value ?: return null)
        if (url.protocol != "https" || !url.host.matches(Regex("([a-z0-9-]+\\.)*(ytimg\\.com|ggpht\\.com|googleusercontent\\.com)"))) return null
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 2500
            connection.readTimeout = 2500
            connection.inputStream.use {
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val size = it.read(buffer)
                    if (size < 0) break
                    if (output.size() + size > 2_000_000) return null
                    output.write(buffer, 0, size)
                }
                val bytes = output.toByteArray()
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            }
        } finally {
            connection.disconnect()
        }
    }.getOrNull()
}
