package com.example.couple_draw_app // <-- Giữ nguyên dòng package hiện có ở dòng 1 tệp của bạn

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.graphics.BitmapFactory
import android.os.Build
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.noticat.miband/notify"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "sendDrawingToBand") {
                val imageBytes = call.argument<ByteArray>("imageBytes")
                val senderName = call.argument<String>("sender") ?: "Noticat"
                if (imageBytes != null) {
                    pushBigPictureNotification(senderName, imageBytes)
                    result.success(true)
                } else {
                    result.error("INVALID_IMAGE", "Không có dữ liệu ảnh", null)
                }
            } else {
                result.notImplemented()
            }
        }
    }

    private fun pushBigPictureNotification(sender: String, bytes: ByteArray) {
        val channelId = "noticat_miband_channel"
        val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "Hình vẽ Noticat gửi Mi Band",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Đẩy hình vẽ cặp đôi lên màn hình Mi Band 10/11"
            }
            notificationManager.createNotificationChannel(channel)
        }

        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)

        val notification = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(android.R.drawable.ic_menu_gallery)
            .setContentTitle("🎨 $sender vừa gửi hình vẽ mới!")
            .setContentText("Chạm để xem trên Mi Band")
            .setLargeIcon(bitmap)
            .setStyle(
                NotificationCompat.BigPictureStyle()
                    .bigPicture(bitmap)
                    .bigLargeIcon(null as android.graphics.Bitmap?)
            )
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .build()

        notificationManager.notify(1001, notification)
    }
}