package com.rismanasdk.xcx

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.util.Locale
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.rismanasdk.xcx/saf"
        private const val PICK_DIRECTORY_REQUEST_CODE = 0x5843
        private const val COPY_BUFFER_SIZE = 64 * 1024
    }

    private var pendingDirectoryResult: MethodChannel.Result? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickDirectory" -> handlePickDirectory(result)
                    "copyFileToDirectory" -> handleCopyFileToDirectory(
                        treeUriString = call.argument<String>("treeUri"),
                        sourcePath = call.argument<String>("sourcePath"),
                        fileName = call.argument<String>("fileName"),
                        mimeType = call.argument<String>("mimeType"),
                        result = result,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun handlePickDirectory(result: MethodChannel.Result) {
        if (pendingDirectoryResult != null) {
            result.error("already_active", "Pemilih folder sedang aktif.", null)
            return
        }

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }

        try {
            pendingDirectoryResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK_DIRECTORY_REQUEST_CODE)
        } catch (e: Exception) {
            pendingDirectoryResult = null
            result.error("picker_error", e.message ?: "Gagal membuka pemilih folder.", null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK_DIRECTORY_REQUEST_CODE) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }

        val pending = pendingDirectoryResult
        pendingDirectoryResult = null
        if (pending == null) return

        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending.success(null)
            return
        }

        try {
            val takeFlags = (data?.flags ?: 0) and (
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            if (takeFlags != 0) {
                contentResolver.takePersistableUriPermission(uri, takeFlags)
            }
        } catch (_: SecurityException) {
            // Transient permission for this session is still valid if provider refuses persist.
        }

        pending.success(uri.toString())
    }

    private fun handleCopyFileToDirectory(
        treeUriString: String?,
        sourcePath: String?,
        fileName: String?,
        mimeType: String?,
        result: MethodChannel.Result,
    ) {
        if (treeUriString.isNullOrBlank() ||
            sourcePath.isNullOrBlank() ||
            fileName.isNullOrBlank()
        ) {
            result.error(
                "invalid_arguments",
                "treeUri, sourcePath, dan fileName wajib diisi.",
                null,
            )
            return
        }

        val safeMimeType = if (mimeType.isNullOrBlank()) {
            "application/octet-stream"
        } else {
            mimeType
        }

        ioExecutor.execute {
            try {
                val sourceFile = File(sourcePath)
                if (!sourceFile.exists() || !sourceFile.isFile) {
                    throw IOException("File sementara tidak ditemukan: $sourcePath")
                }

                val treeUri = Uri.parse(treeUriString)
                val parentDocId = DocumentsContract.getTreeDocumentId(treeUri)
                val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocId)

                val existingNames = listChildNames(treeUri, parentDocId)
                val targetName = pickUniqueName(fileName, existingNames)

                val createdDocUri = DocumentsContract.createDocument(
                    contentResolver,
                    parentDocUri,
                    safeMimeType,
                    targetName,
                ) ?: throw IOException("Gagal membuat file '$targetName' di folder tujuan.")

                try {
                    FileInputStream(sourceFile).use { input ->
                        val output = contentResolver.openOutputStream(createdDocUri, "w")
                            ?: throw IOException("Gagal membuka tujuan penyimpanan untuk '$targetName'.")
                        output.use { dest ->
                            input.copyTo(dest, bufferSize = COPY_BUFFER_SIZE)
                            dest.flush()
                        }
                    }
                } catch (copyError: Exception) {
                    try {
                        DocumentsContract.deleteDocument(contentResolver, createdDocUri)
                    } catch (_: Exception) {
                        // Best-effort cleanup of incomplete document.
                    }
                    throw copyError
                }

                val actualName = queryDisplayName(createdDocUri) ?: targetName
                runOnUiThread { result.success(actualName) }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("copy_failed", e.message ?: "Gagal menyalin file ke folder.", null)
                }
            }
        }
    }

    private fun listChildNames(treeUri: Uri, parentDocId: String): Set<String> {
        val names = mutableSetOf<String>()
        try {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
            val projection = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                while (nameIndex >= 0 && cursor.moveToNext()) {
                    if (!cursor.isNull(nameIndex)) {
                        names.add(cursor.getString(nameIndex).lowercase(Locale.ROOT))
                    }
                }
            }
        } catch (_: Exception) {
            // Fall back to provider-side deduplication if directory listing is unavailable.
        }
        return names
    }

    private fun queryDisplayName(docUri: Uri): String? {
        return try {
            contentResolver.query(
                docUri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0 && !cursor.isNull(idx)) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun pickUniqueName(desiredName: String, existingNamesLower: Set<String>): String {
        if (!existingNamesLower.contains(desiredName.lowercase(Locale.ROOT))) {
            return desiredName
        }

        val (stem, ext) = splitNameAndExtension(desiredName)
        var counter = 1
        while (true) {
            val candidate = "$stem ($counter)$ext"
            if (!existingNamesLower.contains(candidate.lowercase(Locale.ROOT))) {
                return candidate
            }
            counter++
        }
    }

    private fun splitNameAndExtension(fileName: String): Pair<String, String> {
        if (fileName.lowercase(Locale.ROOT).endsWith(".tar.gz")) {
            val stem = fileName.substring(0, fileName.length - ".tar.gz".length)
            return Pair(stem.ifEmpty { "converted" }, ".tar.gz")
        }
        val dotIndex = fileName.lastIndexOf('.')
        if (dotIndex <= 0) {
            return Pair(fileName.ifEmpty { "converted" }, "")
        }
        return Pair(fileName.substring(0, dotIndex), fileName.substring(dotIndex))
    }

    override fun onDestroy() {
        pendingDirectoryResult = null
        ioExecutor.shutdown()
        super.onDestroy()
    }
}
