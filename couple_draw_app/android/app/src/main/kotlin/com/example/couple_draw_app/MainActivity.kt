package com.example.couple_draw_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.regex.Pattern

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.noticat.miband/notify"
    private val PICK_MIFITNESS_TREE = 2027
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
            // Dùng ISO_8859_1 để đọc an toàn cả tệp cơ sở dữ liệu SQLite trong thư mục DataBase lẫn file log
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
                    // Nếu đã thấy MAC trong cùng file DB/Log, lấy chuỗi hex 32 ký tự đi kèm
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
                        // Ưu tiên duyệt các thư mục trọng yếu của Mi Fitness: DataBase, _userProfile, Market_Logs
                        traverseDirectory(docId, depth + 1)
                    } else {
                        // Bỏ qua file ảnh/âm thanh lớn, chỉ đọc DB, log, xml, json hoặc file không đuôi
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