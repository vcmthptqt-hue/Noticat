package com.example.couple_draw_app

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.regex.Pattern

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.noticat.miband/notify"
    private val PICK_MIFITNESS_TREE = 2027
    private val REQ_POST_NOTIFICATIONS = 2028
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        requestNotificationPermissionIfNeeded()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "importMiFitnessFolder" -> {
                    if (pendingResult != null) {
                        pendingResult?.error("BUSY", "Đang mở trình chọn thư mục", null)
                        pendingResult = null
                    }
                    pendingResult = result
                    openMiFitnessFolderPicker()
                }
                "sendDrawingToBand" -> {
                    val imageBytes = call.argument<ByteArray>("imageBytes")
                    val senderName = call.argument<String>("sender") ?: "Noticat"
                    val macAddress = call.argument<String>("macAddress") ?: ""
                    val authKey = call.argument<String>("authKey") ?: ""

                    if (imageBytes != null) {
                        // 1. Bắn thông báo hệ thống có đính kèm ảnh để điện thoại & Mi Band nhận tín hiệu ngay
                        pushNotificationToPhoneAndBand(senderName, imageBytes, macAddress, authKey)
                        result.success(true)
                    } else {
                        result.error("INVALID_IMAGE", "Không có dữ liệu ảnh", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQ_POST_NOTIFICATIONS
                )
            }
        }
    }

    private fun pushNotificationToPhoneAndBand(
        sender: String,
        bytes: ByteArray,
        macAddress: String,
        authKey: String
    ) {
        requestNotificationPermissionIfNeeded()

        val channelId = "noticat_miband_live_channel"
        val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "Đồng bộ hình vẽ Noticat",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Thông báo và đồng bộ hình vẽ lên Mi Band 10/11"
                enableVibration(true)
            }
            notificationManager.createNotificationChannel(channel)
        }

        val rawBitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return
        val scaledBitmap = Bitmap.createScaledBitmap(rawBitmap, 190, 446, true)

        val statusSuffix = if (macAddress.isNotEmpty() || authKey.isNotEmpty()) {
            " • Đã ghép nối Band ($macAddress)"
        } else {
            ""
        }

        val notification = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(android.R.drawable.ic_menu_gallery)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setContentTitle("🎨 $sender vừa gửi hình vẽ!")
            .setContentText("Mở xem trên điện thoại & đồng hồ$statusSuffix")
            .setLargeIcon(scaledBitmap)
            .setStyle(
                NotificationCompat.BigPictureStyle()
                    .bigPicture(scaledBitmap)
                    .bigLargeIcon(null as Bitmap?)
            )
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setAutoCancel(true)
            .build()

        val notifyId = (System.currentTimeMillis() % 100000).toInt()
        notificationManager.notify(notifyId, notification)

        // Gửi Broadcast Intent cho các dịch vụ đồng bộ Mi Band (Gadgetbridge / Notify) nếu có cài trên máy
        val syncIntent = Intent("com.noticat.ACTION_SYNC_BAND_IMAGE").apply {
            putExtra("mac_address", macAddress)
            putExtra("auth_key", authKey)
            putExtra("image_bytes", bytes)
        }
        sendBroadcast(syncIntent)
    }

    private fun openMiFitnessFolderPicker() {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        startActivityForResult(intent, PICK_MIFITNESS_TREE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_MIFITNESS_TREE) {
            val res = pendingResult
            pendingResult = null
            val treeUri = data?.data
            if (resultCode == Activity.RESULT_OK && treeUri != null) {
                try {
                    contentResolver.takePersistableUriPermission(
                        treeUri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                    )
                } catch (_: Exception) {}

                val parsed = scanMiFitnessTree(treeUri)
                res?.success(parsed)
            } else {
                res?.success(mapOf("error" to "Bạn đã hủy chọn thư mục Mi Fitness"))
            }
        }
    }

    private fun scanMiFitnessTree(treeUri: Uri): Map<String, String> {
        var foundMac = ""
        var foundAuthKey = ""
        var scannedFiles = 0

        val macPattern = Pattern.compile("([0-9A-Fa-f]{2}[:\\-]){5}([0-9A-Fa-f]{2})")
        val authKeyPattern = Pattern.compile("(?:authKey|auth_key|token|encryptKey|secretKey|key)[^a-fA-F0-9]{1,8}([a-fA-F0-9]{32})", Pattern.CASE_INSENSITIVE)
        val standaloneHex32 = Pattern.compile("\\b([a-fA-F0-9]{32})\\b")

        fun scanBytes(bytes: ByteArray) {
            val text = String(bytes, Charsets.ISO_8859_1)
            if (foundMac.isEmpty()) {
                val m = macPattern.matcher(text)
                if (m.find()) foundMac = (m.group(0) ?: "").replace("-", ":").uppercase()
            }
            if (foundAuthKey.isEmpty()) {
                val k = authKeyPattern.matcher(text)
                if (k.find()) {
                    foundAuthKey = k.group(1) ?: ""
                } else if (foundMac.isNotEmpty()) {
                    val s = standaloneHex32.matcher(text)
                    while (s.find()) {
                        val candidate = s.group(1) ?: ""
                        if (candidate != "00000000000000000000000000000000") {
                            foundAuthKey = candidate
                            break
                        }
                    }
                }
            }
        }

        fun traverseDirectory(parentDocId: String, depth: Int) {
            if (depth > 3 || (foundMac.isNotEmpty() && foundAuthKey.isNotEmpty())) return
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)

            contentResolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
                ),
                null, null, null
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (foundMac.isNotEmpty() && foundAuthKey.isNotEmpty()) break
                    val docId = cursor.getString(0)
                    val name = cursor.getString(1) ?: ""
                    val mime = cursor.getString(2) ?: ""

                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        traverseDirectory(docId, depth + 1)
                    } else {
                        val lower = name.lowercase()
                        if (!lower.endsWith(".png") && !lower.endsWith(".jpg") && !lower.endsWith(".mp3") && !lower.endsWith(".bin")) {
                            scannedFiles++
                            val fileUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                            try {
                                contentResolver.openInputStream(fileUri)?.use { input ->
                                    val buffer = ByteArrayOutputStream()
                                    val chunk = ByteArray(4096)
                                    var len: Int
                                    var total = 0
                                    while (input.read(chunk).also { len = it } != -1 && total < 4 * 1024 * 1024) {
                                        buffer.write(chunk, 0, len)
                                        total += len
                                    }
                                    scanBytes(buffer.toByteArray())
                                }
                            } catch (_: Exception) {}
                        }
                    }
                }
            }
        }

        try {
            val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
            traverseDirectory(rootDocId, 0)
        } catch (e: Exception) {
            return mapOf("error" to "Lỗi duyệt thư mục: ${e.message}")
        }

        if (foundMac.isEmpty() && foundAuthKey.isEmpty()) {
            return mapOf("error" to "Đã quét $scannedFiles tệp trong thư mục nhưng chưa thấy MAC/AuthKey")
        }

        return mapOf(
            "macAddress" to foundMac,
            "authKey" to foundAuthKey
        )
    }
}