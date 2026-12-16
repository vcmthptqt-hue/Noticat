package com.example.couple_draw_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.regex.Pattern

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.noticat.miband/notify"
    private val PICK_MIFITNESS_FILE = 2026
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "importMiFitnessFile" -> {
                    pendingResult = result
                    openMiFitnessFilePicker()
                }
                "sendDrawingToBand" -> {
                    val imageBytes = call.argument<ByteArray>("imageBytes")
                    val macAddress = call.argument<String>("macAddress")
                    val authKey = call.argument<String>("authKey")
                    if (imageBytes != null) {
                        // Sẵn sàng luồng đẩy dữ liệu trực tiếp qua BLE / Interconnect tới com.noticat.watch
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
        }
        startActivityForResult(intent, PICK_MIFITNESS_FILE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_MIFITNESS_FILE) {
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val parsed = parseMiFitnessCredentials(data.data!!)
                pendingResult?.success(parsed)
            } else {
                pendingResult?.error("CANCELLED", "Chưa chọn tệp Mi Fitness", null)
            }
            pendingResult = null
        }
    }

    private fun parseMiFitnessCredentials(uri: Uri): Map<String, String> {
        var foundMac = ""
        var foundAuthKey = ""

        val macPattern = Pattern.compile("([0-9A-Fa-f]{2}[:]){5}([0-9A-Fa-f]{2})")
        val authKeyPattern = Pattern.compile("(?:authKey|auth_key|token)[\"':=\\s]+([a-fA-F0-9]{32})")

        try {
            contentResolver.openInputStream(uri)?.use { inputStream ->
                BufferedReader(InputStreamReader(inputStream)).useLines { lines ->
                    for (line in lines) {
                        if (foundMac.isEmpty()) {
                            val macMatcher = macPattern.matcher(line)
                            if (macMatcher.find()) foundMac = macMatcher.group(0) ?: ""
                        }
                        if (foundAuthKey.isEmpty()) {
                            val keyMatcher = authKeyPattern.matcher(line)
                            if (keyMatcher.find()) foundAuthKey = keyMatcher.group(1) ?: ""
                        }
                        if (foundMac.isNotEmpty() && foundAuthKey.isNotEmpty()) break
                    }
                }
            }
        } catch (e: Exception) {
            return mapOf("error" to (e.message ?: "Lỗi đọc tệp"))
        }

        return mapOf(
            "macAddress" to foundMac,
            "authKey" to foundAuthKey
        )
    }
}