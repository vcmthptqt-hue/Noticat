package com.example.couple_draw_app

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.regex.Pattern

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.noticat.miband/notify"
    private val PICK_MIFITNESS_TREE = 2027
    private val REQ_RUNTIME_PERMISSIONS = 2028
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        requestAllRequiredPermissions()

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
                        val savedPath = dispatchImageToMiBand(senderName, imageBytes, macAddress, authKey)
                        result.success(savedPath)
                    } else {
                        result.error("INVALID_IMAGE", "Không có dữ liệu ảnh", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun requestAllRequiredPermissions() {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                needed.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.BLUETOOTH_CONNECT)
                != PackageManager.PERMISSION_GRANTED
            ) {
                needed.add(Manifest.permission.BLUETOOTH_CONNECT)
            }
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.BLUETOOTH_SCAN)
                != PackageManager.PERMISSION_GRANTED
            ) {
                needed.add(Manifest.permission.BLUETOOTH_SCAN)
            }
        }
        if (needed.isNotEmpty()) {
            ActivityCompat.requestPermissions(this, needed.toTypedArray(), REQ_RUNTIME_PERMISSIONS)
        }
    }

    private fun saveBitmapForBandBridge(bitmap: Bitmap): String {
        val fileName = "noticat_band.png"
        try {
            // 1. Lưu vào thư mục nội bộ app để chia sẻ tức thì không cần quyền bộ nhớ
            val internalDir = File(filesDir, "noticat_band").apply { if (!exists()) mkdirs() }
            val internalFile = File(internalDir, fileName)
            FileOutputStream(internalFile).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }

            // 2. Đồng bộ ra thư mục công cộng Pictures/Noticat/noticat_band.png cho Notify for Xiaomi / Gadgetbridge
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = contentResolver
                val selection = "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.RELATIVE_PATH}=?"
                val selectionArgs = arrayOf(fileName, "${Environment.DIRECTORY_PICTURES}/Noticat/")
                resolver.delete(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, selection, selectionArgs)

                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                    put(MediaStore.MediaColumns.MIME_TYPE, "image/png")
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/Noticat/")
                }
                val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                if (uri != null) {
                    resolver.openOutputStream(uri)?.use { out ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                    }
                }
            } else {
                val pubDir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES), "Noticat")
                if (!pubDir.exists()) pubDir.mkdirs()
                val pubFile = File(pubDir, fileName)
                FileOutputStream(pubFile).use { out ->
                    bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                }
            }
            return "/storage/emulated/0/Pictures/Noticat/$fileName"
        } catch (_: Exception) {
            return File(filesDir, "noticat_band/$fileName").absolutePath
        }
    }

    private fun dispatchImageToMiBand(
        sender: String,
        bytes: ByteArray,
        macAddress: String,
        authKey: String
    ): String {
        val rawBitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return ""
        val scaledBitmap = Bitmap.createScaledBitmap(rawBitmap, 190, 446, true)
        val imagePath = saveBitmapForBandBridge(scaledBitmap)

        // 1. Gửi lệnh cập nhật mặt đồng hồ ảnh trực tiếp sang Notify for Xiaomi (nếu có cài trên máy)
        val notifyBandIntent = Intent("com.mc.miband1.action.SET_WATCHFACE").apply {
            setPackage("com.mc.miband1")
            putExtra("path", imagePath)
            putExtra("file", imagePath)
            putExtra("mac", macAddress)
            putExtra("authKey", authKey)
        }
        sendBroadcast(notifyBandIntent)

        // 2. Gửi lệnh đồng bộ ảnh sang Gadgetbridge (nếu dùng Gadgetbridge)
        val gadgetbridgeIntent = Intent("nodomain.freeyourgadget.gadgetbridge.COMMAND_SET_WATCHFACE").apply {
            putExtra("EXTRA_WATCHFACE_PATH", imagePath)
            putExtra("EXTRA_DEVICE_ADDRESS", macAddress)
        }
        sendBroadcast(gadgetbridgeIntent)

        // 3. Gửi Broadcast chuẩn cho Mini-App com.noticat.watch & Tasker/MacroDroid
        val customSyncIntent = Intent("com.noticat.ACTION_SYNC_BAND_IMAGE").apply {
            putExtra("image_path", imagePath)
            putExtra("mac_address", macAddress)
            putExtra("auth_key", authKey)
            putExtra("image_bytes", bytes)
        }
        sendBroadcast(customSyncIntent)

        // 4. Thông báo trạng thái trên điện thoại
        val channelId = "noticat_miband_live_channel"
        val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "Đồng bộ hình vẽ Noticat",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Đồng bộ hình vẽ trực tiếp lên Mi Band 10/11"
                enableVibration(true)
            }
            notificationManager.createNotificationChannel(channel)
        }

        val bandInfo = if (macAddress.isNotEmpty()) " • Band: $macAddress" else ""
        val notification = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(android.R.drawable.ic_menu_gallery)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setContentTitle("🎨 $sender vừa gửi hình vẽ!")
            .setContentText("Đã xuất ảnh đồng bộ đồng hồ$bandInfo")
            .setLargeIcon(scaledBitmap)
            .setStyle(
                NotificationCompat.BigPictureStyle()
                    .bigPicture(scaledBitmap)
                    .bigLargeIcon(null as Bitmap?)
            )
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .build()

        val notifyId = (System.currentTimeMillis() % 100000).toInt()
        notificationManager.notify(notifyId, notification)

        return imagePath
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