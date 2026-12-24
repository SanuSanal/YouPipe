package com.youpipe.app

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Runs the existing Dart inbox sync without an Activity or a media service. */
class SubscriptionAlertWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = withContext(Dispatchers.Main) {
        val config = inputData.keyValueMap.mapValues { it.value.toString() }
        val scope = config["scope"] ?: return@withContext Result.failure()
        fun current() = !isStopped && !activityResumed && activeScope(applicationContext) == scope
        if (!current() || !running.compareAndSet(false, true)) return@withContext Result.success()
        val done = CompletableDeferred<Pair<Boolean, Boolean>>()
        val publisher = SubscriptionNoticePublisher(applicationContext)
        val engine = try {
            FlutterEngine(applicationContext)
        } catch (_: Exception) {
            running.set(false)
            return@withContext Result.retry()
        }
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "youpipe/subscription-worker")
        try {
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "config" -> result.success(if (current()) config else null)
                    "post" -> {
                        @Suppress("UNCHECKED_CAST")
                        val data = call.arguments as Map<String, String>
                        CoroutineScope(Dispatchers.Main).launch {
                            val posted = runCatching {
                                if (!current() || data["scope"] != scope) return@runCatching false
                                val (avatar, picture) = withContext(Dispatchers.IO) {
                                    publisher.image(data["avatar"]) to publisher.image(data["thumbnail"])
                                }
                                done.isActive && current() && publisher.post(data, avatar, picture)
                            }.getOrDefault(false)
                            if (done.isActive) result.success(posted)
                        }
                    }
                    "done" -> {
                        result.success(null)
                        done.complete((call.argument<Boolean>("success") == true) to
                            (call.argument<Boolean>("checked") == true))
                    }
                    else -> result.notImplemented()
                }
            }
            val loader = FlutterInjector.instance().flutterLoader()
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "subscriptionAlertsBackground")
            )
            val (success, checked) = withTimeoutOrNull(120_000) { done.await() } ?: (false to false)
            if (success && checked && current()) {
                state(applicationContext).edit().putLong("lastSync", System.currentTimeMillis()).apply()
                android.util.Log.i("YouPipeAlerts", "Background inbox check completed")
            }
            if (success || !current()) Result.success() else Result.retry()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            Result.retry()
        } finally {
            done.cancel()
            channel.setMethodCallHandler(null)
            engine.destroy()
            running.set(false)
        }
    }

    companion object {
        private const val JOB = "youpipe-subscription-alerts"
        private const val EXIT_JOB = "$JOB-on-exit"
        private val running = AtomicBoolean(false)
        @Volatile internal var activityResumed = false

        private fun state(context: Context) = context.getSharedPreferences(JOB, Context.MODE_PRIVATE)
        private fun activeScope(context: Context) = state(context).getString("scope", null)

        internal fun schedule(context: Context, config: Map<String, String>) {
            val scope = config.getValue("scope")
            val prefs = state(context)
            val editor = prefs.edit().putString("scope", scope)
            if (prefs.getString("scope", null) != scope) editor.remove("lastSync")
            for ((key, value) in config) editor.putString("config.$key", value)
            editor.apply()
            val request = PeriodicWorkRequestBuilder<SubscriptionAlertWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInputData(workDataOf(*config.map { it.key to it.value }.toTypedArray()))
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(JOB, ExistingPeriodicWorkPolicy.UPDATE, request)
        }

        internal fun cancel(context: Context) {
            state(context).edit().clear().apply()
            WorkManager.getInstance(context).apply {
                cancelUniqueWork(JOB)
                cancelUniqueWork(EXIT_JOB)
            }
        }

        internal fun checkAfterLeaving(context: Context) {
            val prefs = state(context)
            if (prefs.getString("scope", null) == null) return
            if (System.currentTimeMillis() - prefs.getLong("lastSync", 0) < 15 * 60_000L) return
            val config = prefs.all.entries.filter { it.key.startsWith("config.") && it.value is String }
                .map { it.key.removePrefix("config.") to it.value.toString() }
            val request = OneTimeWorkRequestBuilder<SubscriptionAlertWorker>()
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInitialDelay(5, TimeUnit.SECONDS)
                .setInputData(workDataOf(*config.toTypedArray()))
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(EXIT_JOB, ExistingWorkPolicy.KEEP, request)
        }
    }
}
