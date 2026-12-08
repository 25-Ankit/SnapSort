package com.snapindex.snap_index

import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var cancelSink: EventChannel.EventSink? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, TransferForegroundService.METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start", "update" -> {
                        val intent = Intent(
                            this,
                            TransferForegroundService::class.java,
                        ).apply {
                            action = TransferForegroundService.ACTION_UPDATE
                            putExtra(
                                TransferForegroundService.EXTRA_TRANSFER_ID,
                                call.argument<String>("id"),
                            )
                            putExtra(
                                TransferForegroundService.EXTRA_TITLE,
                                call.argument<String>("title") ?: "SnapSort transfer",
                            )
                            putExtra(
                                TransferForegroundService.EXTRA_TEXT,
                                call.argument<String>("text") ?: "",
                            )
                            putExtra(
                                TransferForegroundService.EXTRA_PROGRESS,
                                call.argument<Int>("progress") ?: 0,
                            )
                            putExtra(
                                TransferForegroundService.EXTRA_MAX_PROGRESS,
                                call.argument<Int>("maxProgress") ?: 0,
                            )
                            putExtra(
                                TransferForegroundService.EXTRA_INDETERMINATE,
                                call.argument<Boolean>("indeterminate") ?: false,
                            )
                            putExtra(
                                TransferForegroundService.EXTRA_CANCELLABLE,
                                call.argument<Boolean>("cancellable") ?: true,
                            )
                        }
                        ContextCompat.startForegroundService(this, intent)
                        result.success(null)
                    }
                    "stop" -> {
                        stopService(
                            Intent(
                                this,
                                TransferForegroundService::class.java,
                            ),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(messenger, TransferForegroundService.CANCEL_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    cancelSink = events
                    TransferForegroundService.cancelListener = { id ->
                        Handler(Looper.getMainLooper()).post {
                            cancelSink?.success(id)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    cancelSink = null
                    TransferForegroundService.cancelListener = null
                }
            })
    }
}
