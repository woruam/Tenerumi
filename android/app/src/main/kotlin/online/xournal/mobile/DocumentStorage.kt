package online.xournal.mobile

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.system.Os
import android.system.OsConstants
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest

/** Access documents chosen by the user through Android's document picker. */
object DocumentStorage {
    private const val IO_BUFFER_SIZE = 256 * 1024
    private const val MAX_INITIAL_READ_CAPACITY = 32 * 1024 * 1024
    private val HEX_CHARS = "0123456789abcdef".toCharArray()

    private fun ByteArray.toHexString(): String {
        val chars = CharArray(size * 2)
        for (i in indices) {
            val value = this[i].toInt() and 0xff
            chars[i * 2] = HEX_CHARS[value ushr 4]
            chars[i * 2 + 1] = HEX_CHARS[value and 0x0f]
        }
        return String(chars)
    }

    private fun readBoundedWithOptionalHash(
        input: java.io.InputStream,
        limit: Int,
        exactLength: Long,
        computeHash: Boolean,
    ): Pair<ByteArray, String?> {
        val digest = if (computeHash) MessageDigest.getInstance("SHA-256") else null
        // When AssetFileDescriptor reports a positive length within the limit,
        // fill a single ByteArray directly to avoid ByteArrayOutputStream's
        // resizing and final full-buffer copy. Always probe one extra byte so
        // an under-reporting provider cannot truncate data silently.
        if (exactLength in 1..limit.toLong()) {
            val target = exactLength.toInt()
            val array = ByteArray(target)
            var offset = 0
            while (offset < target) {
                val count = input.read(array, offset, target - offset)
                if (count < 0) break
                digest?.update(array, offset, count)
                offset += count
            }
            if (offset == target) {
                val extra = input.read()
                if (extra < 0) {
                    return array to digest?.digest()?.toHexString()
                }
                // Provider under-reported length: continue into a bounded stream.
                require(offset.toLong() + 1 <= limit) { "Document exceeds read limit" }
                val output = ByteArrayOutputStream(minOf(limit, offset + IO_BUFFER_SIZE))
                output.write(array, 0, offset)
                output.write(extra)
                digest?.update(extra.toByte())
                val buffer = ByteArray(IO_BUFFER_SIZE)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    require(output.size().toLong() + count <= limit) { "Document exceeds read limit" }
                    digest?.update(buffer, 0, count)
                    output.write(buffer, 0, count)
                }
                return output.toByteArray() to digest?.digest()?.toHexString()
            }
            val exact = array.copyOf(offset)
            return exact to digest?.digest()?.toHexString()
        }
        val initialCapacity = exactLength
            .takeIf { it > 0 }
            ?.coerceAtMost(minOf(limit, MAX_INITIAL_READ_CAPACITY).toLong())
            ?.toInt()
            ?: 65536
        val output = ByteArrayOutputStream(initialCapacity)
        val buffer = ByteArray(IO_BUFFER_SIZE)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            require(output.size().toLong() + count <= limit) { "Document exceeds read limit" }
            digest?.update(buffer, 0, count)
            output.write(buffer, 0, count)
        }
        return output.toByteArray() to digest?.digest()?.toHexString()
    }

    private fun readUriBytes(uri: Uri, resolver: ContentResolver, limit: Int, computeHash: Boolean): Pair<ByteArray, String?> {
        // Single provider open: reuse descriptor length strictly as an
        // allocation hint, falling back cleanly to openInputStream for
        // providers or streams without an AssetFileDescriptor.
        val afd = try {
            resolver.openAssetFileDescriptor(uri, "r")
        } catch (_: Exception) {
            null
        }
        return if (afd != null) {
            afd.use { descriptor ->
                descriptor.createInputStream().use { input ->
                    readBoundedWithOptionalHash(input, limit, descriptor.length, computeHash)
                }
            }
        } else {
            resolver.openInputStream(uri)?.use { input ->
                readBoundedWithOptionalHash(input, limit, -1L, computeHash)
            } ?: throw IllegalStateException("Document is unavailable")
        }
    }

    private fun resolvePrivateRegularFile(rawPath: String, context: Context): File? {
        if (rawPath.isEmpty() || rawPath.indexOf('\u0000') >= 0) return null
        if (rawPath.split('/').any { it == ".." }) return null
        val raw = File(rawPath)
        if (!raw.isAbsolute) return null
        val privateRoot = File(File(context.applicationInfo.dataDir, "app_flutter"), "xournalpp").canonicalFile
        val rootPrefix = privateRoot.path + File.separator
        val canonical = raw.canonicalFile
        if (!canonical.path.startsWith(rootPrefix)) return null

        // API 24+ safe symlink and regular-file validation via android.system.Os.lstat.
        // Any uncertainty, symlink, directory, FIFO, socket, or missing file returns null
        // so Dart falls back cleanly to its existing storage path and error handling.
        try {
            val targetStat = Os.lstat(canonical.path)
            if (!OsConstants.S_ISREG(targetStat.st_mode)) return null
            var current: File? = raw
            var steps = 0
            val maxSteps = 16
            while (current != null && steps++ < maxSteps) {
                val curCanonical = current.canonicalFile
                if (curCanonical.path == privateRoot.path) break
                if (!curCanonical.path.startsWith(rootPrefix)) return null
                val st = Os.lstat(current.path)
                if (OsConstants.S_ISLNK(st.st_mode)) return null
                current = current.parentFile
            }
            if (current == null || steps >= maxSteps) return null
        } catch (_: Exception) {
            return null
        }
        return canonical
    }

    private fun readLocalPrivateWithHash(rawPath: String, context: Context, limit: Int): Pair<ByteArray, String>? {
        val file = resolvePrivateRegularFile(rawPath, context) ?: return null
        FileInputStream(file).use { input ->
            val fdStat = try {
                Os.fstat(input.fd)
            } catch (_: Exception) {
                return null
            }
            if (!OsConstants.S_ISREG(fdStat.st_mode)) return null
            if (fdStat.st_size > limit.toLong()) {
                throw IllegalArgumentException("Document exceeds read limit")
            }
            val (bytes, hash) = readBoundedWithOptionalHash(
                input = input,
                limit = limit,
                exactLength = fdStat.st_size,
                computeHash = true,
            )
            return bytes to requireNotNull(hash)
        }
    }

    fun register(messenger: BinaryMessenger, resolver: ContentResolver, context: Context) {
        MethodChannel(messenger, "online.xournal.mobile/documents",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                try {
                    if (call.method == "readLocalWithHash") {
                        val path = requireNotNull(call.argument<String>("path"))
                        val limit = call.argument<Int>("maxBytes") ?: (128 * 1024 * 1024)
                        require(limit in 1..(513 * 1024 * 1024)) { "Invalid read limit" }
                        val read = readLocalPrivateWithHash(path, context, limit)
                        if (read == null) {
                            result.success(null)
                        } else {
                            result.success(mapOf("bytes" to read.first, "hash" to read.second))
                        }
                        return@setMethodCallHandler
                    }
                    val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
                    require(uri.scheme == "content") { "Expected a content URI" }
                    when (call.method) {
                        "lastModified" -> {
                            val modified = try {
                                resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED),
                                    null, null, null)?.use { cursor ->
                                    if (cursor.moveToFirst() && !cursor.isNull(0)) cursor.getLong(0) else null
                                }
                            } catch (_: Exception) { null }
                            result.success(modified)
                        }
                        "read" -> {
                            val limit = call.argument<Int>("maxBytes") ?: (128 * 1024 * 1024)
                            require(limit in 1..(513 * 1024 * 1024)) { "Invalid read limit" }
                            val (bytes, _) = readUriBytes(uri, resolver, limit, computeHash = false)
                            result.success(bytes)
                        }
                        "readWithHash" -> {
                            val limit = call.argument<Int>("maxBytes") ?: (128 * 1024 * 1024)
                            require(limit in 1..(513 * 1024 * 1024)) { "Invalid read limit" }
                            val (bytes, hash) = readUriBytes(uri, resolver, limit, computeHash = true)
                            result.success(mapOf("bytes" to bytes, "hash" to requireNotNull(hash)))
                        }
                        "hash" -> {
                            val limit = call.argument<Int>("maxBytes") ?: (128 * 1024 * 1024)
                            require(limit in 1..(513 * 1024 * 1024))
                            val digest = MessageDigest.getInstance("SHA-256")
                            resolver.openInputStream(uri)?.use { input ->
                                val buffer = ByteArray(IO_BUFFER_SIZE)
                                var total = 0L
                                while (true) {
                                    val count = input.read(buffer)
                                    if (count < 0) break
                                    total += count
                                    require(total <= limit)
                                    digest.update(buffer, 0, count)
                                }
                            } ?: throw IllegalStateException("Document unavailable")
                            result.success(digest.digest().toHexString())
                        }
                        "delete" -> {
                            if (!DocumentsContract.deleteDocument(resolver, uri)) {
                                throw IllegalStateException("Impossibile eliminare il documento")
                            }
                            result.success(null)
                        }
                        "write" -> {
                            val bytes = requireNotNull(call.argument<ByteArray>("bytes"))
                            val stream = resolver.openOutputStream(uri, "wt")
                                ?: throw IllegalStateException("Document is not writable")
                            stream.use { it.write(bytes); it.flush() }
                            result.success(null)
                        }
                        "writeFromFile" -> {
                            val source = File(requireNotNull(call.argument<String>("source"))).canonicalFile
                            val root = File(context.applicationInfo.dataDir).canonicalFile
                            require(source.path.startsWith(root.path + File.separator) && source.name in listOf("backup.zip", "export.pdf") && source.parentFile?.parentFile?.name == "backup-staging") { "Expected private export staging" }
                            require(source.length() in 1..(513 * 1024 * 1024L)) { "Backup too large" }
                            val expectedDigest = MessageDigest.getInstance("SHA-256")
                            val buffer = ByteArray(IO_BUFFER_SIZE)
                            resolver.openOutputStream(uri, "wt")?.use { output ->
                                source.inputStream().use { input ->
                                    var total = 0L
                                    while (true) {
                                        val count = input.read(buffer)
                                        if (count < 0) break
                                        total += count
                                        require(total <= 513 * 1024 * 1024L)
                                        expectedDigest.update(buffer, 0, count)
                                        output.write(buffer, 0, count)
                                    }
                                    output.flush()
                                }
                            } ?: throw IllegalStateException("Backup destination unavailable")
                            val expected = expectedDigest.digest()
                            val actual = resolver.openInputStream(uri)?.use { input ->
                                val digest = MessageDigest.getInstance("SHA-256")
                                var size = 0L
                                while (true) {
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    size += n
                                    require(size <= 513 * 1024 * 1024L)
                                    digest.update(buffer, 0, n)
                                }
                                digest.digest()
                            } ?: throw IllegalStateException("Cannot verify exported backup")
                            require(expected.contentEquals(actual)) { "Export verification failed; private candidate retained" }
                            result.success(null)
                        }
                        "exists" -> {
                            val exists = try {
                                resolver.openFileDescriptor(uri, "r")?.use { true } ?: false
                            } catch (_: Exception) { false }
                            result.success(exists)
                        }
                        "retain" -> {
                            val retained = try {
                                resolver.takePersistableUriPermission(uri,
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                true
                            } catch (_: SecurityException) { false }
                            result.success(retained)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("document_access", error.message, null)
                }
            }
    }
}
