package com.fanren.yingshi

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream

/// 选文件夹批量导入站源（2026-12-02）。
///
/// 走系统 SAF 目录授权（ACTION_OPEN_DOCUMENT_TREE）：用户挑一个目录，
/// 这里用 DocumentsContract 递归列出其下所有 .py/.json/.js/.html，
/// 把文件名（带相对路径）和原始字节交回 Dart，由本地导入链按内容
/// 嗅探分流。不申请全盘存储权限，只拿用户亲手点的那棵树。
///
/// 上限：最多 500 个文件、合计 40MB，超出的跳过并在结果里标记
/// truncated，避免一次选中整个根目录把内存打满。
class FolderImportPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener {

    private var channel: MethodChannel? = null
    private var activity: Activity? = null
    private var binding: ActivityPluginBinding? = null
    private var pendingResult: MethodChannel.Result? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "fqapp/folder_import").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        this.activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        binding?.removeActivityResultListener(this)
        binding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        binding?.removeActivityResultListener(this)
        binding = null
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickFolder" -> pickFolder(result)
            else -> result.notImplemented()
        }
    }

    private fun pickFolder(result: MethodChannel.Result) {
        val host = activity
        if (host == null) {
            result.error("no_activity", "当前没有可用的界面，稍后再试", null)
            return
        }
        if (pendingResult != null) {
            result.error("busy", "上一个文件夹还在读取，稍等一下", null)
            return
        }
        pendingResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            host.startActivityForResult(intent, REQUEST_PICK_FOLDER)
        } catch (e: Exception) {
            pendingResult = null
            result.error("picker_unavailable", "系统选文件夹界面起不来：${e.message}", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_FOLDER) return false
        val result = pendingResult ?: return true
        pendingResult = null
        val treeUri = data?.data
        if (resultCode != Activity.RESULT_OK || treeUri == null) {
            result.success(emptyList<Map<String, Any?>>())
            return true
        }
        val resolver = activity?.contentResolver
        if (resolver == null) {
            result.error("no_resolver", "读取文件夹失败：当前界面已关闭", null)
            return true
        }
        Thread {
            filesOut = ArrayList()
            fileCount = 0
            var truncated = false
            var total = 0L
            try {
                val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
                walk(resolver, treeUri, rootDocId, "", truncated = { truncated = true }) { bytes ->
                    total += bytes
                    total <= MAX_TOTAL_BYTES
                }
            } catch (e: Exception) {
                activity?.runOnUiThread {
                    result.error("walk_failed", "读取文件夹失败：${e.message}", null)
                }
                return@Thread
            }
            val files = filesOut
            activity?.runOnUiThread {
                result.success(
                    mapOf(
                        "files" to files,
                        "truncated" to truncated,
                        "root" to treeUri.toString(),
                    )
                )
            }
        }.start()
        return true
    }

    /// 递归列举：只收 [IMPORT_EXTS] 里的扩展名，保留相对路径方便
    /// 在汇总里看出文件来自哪一层。
    private fun walk(
        resolver: android.content.ContentResolver,
        treeUri: Uri,
        documentId: String,
        prefix: String,
        truncated: () -> Unit,
        accept: (Long) -> Boolean,
    ) {
        if (fileCount >= MAX_FILES) {
            truncated()
            return
        }
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, documentId)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        val rows = ArrayList<Triple<String, String, String>>()
        resolver.query(childrenUri, columns, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                rows.add(
                    Triple(
                        cursor.getString(0) ?: continue,
                        cursor.getString(1) ?: "",
                        cursor.getString(2) ?: "",
                    )
                )
            }
        }
        for ((childId, name, mime) in rows) {
            if (fileCount >= MAX_FILES) {
                truncated()
                return
            }
            if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                walk(resolver, treeUri, childId, "$prefix$name/", truncated, accept)
                continue
            }
            val lower = name.lowercase()
            if (IMPORT_EXTS.none { lower.endsWith(it) }) continue
            val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
            val bytes = try {
                resolver.openInputStream(docUri)?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        if (out.size() > MAX_SINGLE_BYTES) break
                    }
                    out.toByteArray()
                }
            } catch (e: Exception) {
                null
            } ?: continue
            if (bytes.size > MAX_SINGLE_BYTES) {
                truncated()
                continue
            }
            if (!accept(bytes.size.toLong())) {
                truncated()
                return
            }
            fileCount++
            filesOut.add(
                mapOf(
                    "name" to "$prefix$name",
                    "bytes" to bytes,
                )
            )
        }
    }

    private var filesOut = ArrayList<Map<String, Any?>>()
    private var fileCount = 0

    companion object {
        private const val REQUEST_PICK_FOLDER = 0x4A21
        private const val MAX_FILES = 500
        private const val MAX_SINGLE_BYTES = 8 * 1024 * 1024
        private const val MAX_TOTAL_BYTES = 40L * 1024 * 1024
        private val IMPORT_EXTS = listOf(".py", ".json", ".js", ".html", ".htm")
    }
}
