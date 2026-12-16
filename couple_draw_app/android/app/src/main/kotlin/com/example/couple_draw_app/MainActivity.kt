package com.example.couple_draw_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.regex.Pattern
import java.util.zip.ZipInputStream

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.noticat.miband/notify"
    private val PICK_MIFITNESS_FILE = 2026
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "importMiFitnessFile" -> {
                    if (pendingResult != null) {
                        pendingResult?.error("BUSY", "Đang mở trình chọn tệp", null)
                        pendingResult = null
                    }
                    pendingResult = result
                    openMiFitnessFilePicker()
                }
                "sendDrawingToBand" -> {
                    val imageBytes = call.argument<ByteArray>("imageBytes")
                    if (imageBytes != null) {
                        result.success(true)
                    } else {
                        result.error("INVALID_IMAGE", "Không có dữ liệu ảnh", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openMiFitnessFilePicker() {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivityForResult(Intent.createChooser(intent, "Chọn tệp Mi Fitness"), PICK_MIFITNESS_FILE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_MIFITNESS_FILE) {
            val res = pendingResult
            pendingResult = null
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val parsed = parseMiFitnessUri(data.data!!)
                res?.success(parsed)
            } else {
                res?.success(mapOf("error" to "Bạn đã hủy chọn tệp"))
            }
        }
    }

    private fun parseMiFitnessUri(uri: Uri): Map<String, String> {
        var foundMac = ""
        var foundAuthKey = ""
        var scannedFiles = 0

        val macPattern = Pattern.compile("([0-9A-Fa-f]{2}[:\\-]){5}([0-9A-Fa-f]{2})")
        val authKeyPattern = Pattern.compile("(?:authKey|auth_key|token|encryptKey|secretKey|key)[\"':=\\s]+([a-fA-F0-9]{32})", Pattern.CASE_INSENSITIVE)

        fun scanText(text: String) {
            if (foundMac.isEmpty()) {
                val m = macPattern.matcher(text)
                if (m.find()) foundMac = (m.group(0) ?: "").replace("-", ":").uppercase()
            }
            if (foundAuthKey.isEmpty()) {
                val k = authKeyPattern.matcher(text)
                if (k.find()) foundAuthKey = k.group(1) ?: ""
            }
        }

        try {
            val rawBytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                ?: return mapOf("error" to "Không thể mở luồng đọc tệp từ bộ nhớ")

            // Kiểm tra chữ ký file ZIP (PK..)
            if (rawBytes.size >= 4 && rawBytes[0] == 0x50.toByte() && rawBytes[1] == 0x4B.toByte()) {
                ZipInputStream(rawBytes.inputStream()).use { zis ->
                    var entry = zis.nextEntry
                    while (entry != null) {
                        if (!entry.isDirectory) {
                            scannedFiles++
                            val content = readEntrySafely(zis)
                            scanText(content)
                            if (foundMac.isNotEmpty() && foundAuthKey.isNotEmpty()) break
                        }
                        entry = zis.nextEntry
                    }
                }
            } else {
                scannedFiles = 1
                scanText(String(rawBytes, Charsets.UTF_8))
            }
        } catch (e: Exception) {
            return mapOf("error" to "Lỗi giải mã tệp: ${e.message}")
        }

        if (foundMac.isEmpty() && foundAuthKey.isEmpty()) {
            return mapOf("error" to "Đã quét $scannedFiles tệp nhưng không thấy MAC hoặc AuthKey 32 ký tự")
        }

        return mapOf(
            "macAddress" to foundMac,
            "authKey" to foundAuthKey
        )
    }

    private fun readEntrySafely(input: InputStream): String {
        val buffer = ByteArrayOutputStream()
        val data = ByteArray(4096)
        var count: Int
        var total = 0
        // Giới hạn đọc tối đa 5MB mỗi tệp con để tránh tràn RAM
        while (input.read(data).also { count = it } != -1 && total < 5 * 1024 * 1024) {
            buffer.write(data, 0, count)
            total += count
        }
        return buffer.toString("UTF-8")
    }
}