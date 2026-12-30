package com.example.khmer_translator

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.provider.OpenableColumns
import android.view.WindowManager
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.zip.ZipInputStream

/**
 * Adds language files on the device (lib/ui/language_files_screen.dart):
 *  - MethodChannel 'khmer_translator/language_files'
 *      'pick'           opens the system file picker; when a zip is chosen it is
 *                       unpacked into <external files>/models and answers with the
 *                       zip display names. Errors: busy, not_language_files, space,
 *                       damaged, failed.
 *      'builtInNeeded'  answers true when the APK carries the built-in
 *                       'assets/language-files.zip' entry and it is not unpacked yet.
 *      'unpackBuiltIn'  unpacks that entry and writes the marker models/.built-in
 *                       (the SHA-256 of the files.txt text) last; answers with null.
 *      'restart'        restarts the app so the new models are loaded.
 *  - EventChannel 'khmer_translator/language_files_events' emits {done, total} bytes.
 *
 * Zip format: the FIRST entry is files.txt (UTF-8), one line per file:
 * "<sha256 hex>  <size in bytes>  <path>" (two spaces). Every other entry is one of
 * those paths, relative to the models folder. Files are written to models/.new first
 * and renamed over the old ones only when every file checked out. On phones with
 * less than 10 GB of RAM the hymt/... entries are skipped (the translator there
 * would run out of memory).
 */
class LanguageFiles(private val activity: Activity, private val mainHandler: Handler) {

    private companion object {
        const val PICK_REQUEST = 4811
        const val BUF_SIZE = 256 * 1024
        const val RESERVE_BYTES = 200L * 1024 * 1024
        const val EVENT_MIN_GAP_MS = 200L // at most 5 events a second
        const val LOW_MEM_BYTES = 10_000_000_000L
        const val BUILT_IN_ENTRY = "assets/language-files.zip"
    }

    private class UnpackError(val code: String, message: String) : Exception(message)

    private class Entry(val hash: String, val size: Long)

    /** A zip that can be opened again for every pass; the picker and the APK share it. */
    private fun interface ZipSource {
        fun open(): InputStream
    }

    private var pendingPick: MethodChannel.Result? = null
    private var unpacking = false
    private var eventSink: EventChannel.EventSink? = null
    private var lastEventMs = 0L

    private val modelsDir: File
        get() = File(activity.getExternalFilesDir(null), "models")

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> startPick(result)
            "builtInNeeded" -> builtInNeeded(result)
            "unpackBuiltIn" -> unpackBuiltIn(result)
            "restart" -> restart()
            else -> result.notImplemented()
        }
    }

    private fun startPick(result: MethodChannel.Result) {
        if (pendingPick != null || unpacking) {
            result.error("busy", "Already choosing a file.", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        activity.startActivityForResult(intent, PICK_REQUEST)
    }

    /** True when this handled the result; MainActivity calls super for other codes. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST) return false
        val result = pendingPick
        pendingPick = null
        if (result == null) return true
        if (resultCode != Activity.RESULT_OK || data == null) {
            safeSuccess(result, null)
            return true
        }
        val uris = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
        } else {
            data.data?.let { uris.add(it) }
        }
        if (uris.isEmpty()) {
            safeSuccess(result, null)
            return true
        }
        startUnpack(uris, result)
        return true
    }

    fun onListen(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun onCancel() {
        eventSink = null
    }

    private fun displayName(uri: Uri): String {
        var name = uri.lastPathSegment ?: "file"
        try {
            activity.contentResolver
                .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c ->
                    val i = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (c.moveToFirst() && i >= 0) c.getString(i)?.let { name = it }
                }
        } catch (_: Exception) {
        }
        return name
    }

    private fun startUnpack(uris: List<Uri>, result: MethodChannel.Result) {
        val dir = modelsDir
        dir.mkdirs()
        unpacking = true
        setKeepScreenOn(true)
        Thread {
            try {
                val sources = uris.map { uri ->
                    object : ZipSource {
                        override fun open(): InputStream =
                            activity.contentResolver.openInputStream(uri)
                                ?: throw UnpackError("failed", "Could not open the file.")
                    }
                }
                safeSuccess(result, unpack(sources, namesOf(uris), dir))
            } catch (e: UnpackError) {
                deleteRecursively(File(dir, ".new"))
                safeError(result, e.code, e.message ?: "Something went wrong.")
            } catch (e: Exception) {
                deleteRecursively(File(dir, ".new"))
                safeError(result, "failed", e.message ?: "Something went wrong.")
            } finally {
                unpacking = false
                mainHandler.post { setKeepScreenOn(false) }
            }
        }.start()
    }

    /** True when the APK has the built-in entry and it is not unpacked yet. */
    private fun builtInNeeded(result: MethodChannel.Result) {
        Thread {
            val needed = try {
                val zipFile = java.util.zip.ZipFile(activity.applicationInfo.sourceDir)
                try {
                    val entry = zipFile.getEntry(BUILT_IN_ENTRY)
                    if (entry == null) {
                        false
                    } else {
                        val text = zipFile.getInputStream(entry).use { raw ->
                            ZipInputStream(BufferedInputStream(raw, BUF_SIZE)).use { zip ->
                                val first = zip.nextEntry
                                if (first == null || first.name != "files.txt") {
                                    null
                                } else {
                                    zip.readBytes().toString(Charsets.UTF_8)
                                }
                            }
                        }
                        if (text == null) {
                            false
                        } else {
                            val sha = sha256Hex(text.toByteArray(Charsets.UTF_8))
                            val marker = File(modelsDir, ".built-in")
                            if (!marker.exists() || marker.readText().trim() != sha) {
                                true
                            } else {
                                val list = parseFilesList(text)
                                if (lowMemoryDevice()) {
                                    list.entries.removeAll { it.key.startsWith("hymt/") }
                                }
                                list.entries.any { (path, e) ->
                                    val f = File(modelsDir, path)
                                    !f.exists() || f.length() != e.size
                                }
                            }
                        }
                    }
                } finally {
                    zipFile.close()
                }
            } catch (_: Exception) {
                false
            }
            safeSuccess(result, needed)
        }.start()
    }

    /** Unpacks the zip built into the APK; answers with null. */
    private fun unpackBuiltIn(result: MethodChannel.Result) {
        if (unpacking) {
            result.error("busy", "Already unpacking.", null)
            return
        }
        val dir = modelsDir
        dir.mkdirs()
        unpacking = true
        setKeepScreenOn(true)
        Thread {
            var zipFile: java.util.zip.ZipFile? = null
            try {
                val apk = java.util.zip.ZipFile(activity.applicationInfo.sourceDir)
                zipFile = apk
                val entry = apk.getEntry(BUILT_IN_ENTRY)
                    ?: throw UnpackError("not_language_files", "That file is not a language file.")
                val text = apk.getInputStream(entry).use { raw ->
                    ZipInputStream(BufferedInputStream(raw, BUF_SIZE)).use { zip ->
                        val first = zip.nextEntry
                            ?: throw UnpackError("not_language_files", "That file is not a language file.")
                        if (first.name != "files.txt") {
                            throw UnpackError("not_language_files", "That file is not a language file.")
                        }
                        zip.readBytes().toString(Charsets.UTF_8)
                    }
                }
                val sha = sha256Hex(text.toByteArray(Charsets.UTF_8))
                val list = parseFilesList(text)
                val lowMemory = lowMemoryDevice()
                if (lowMemory) list.entries.removeAll { it.key.startsWith("hymt/") }
                val needed = list.values.sumOf { it.size } + RESERVE_BYTES
                if (dir.usableSpace < needed) {
                    throw UnpackError("space", "Needs ${(needed / 1e9).let { "%.1f".format(it) }} GB of free space.")
                }
                val newDir = File(dir, ".new")
                deleteRecursively(newDir) // a left-over .new never survives a run
                newDir.mkdirs()
                writeAll(object : ZipSource {
                    override fun open(): InputStream = apk.getInputStream(entry)
                }, list, newDir, lowMemory)
                renameAll(list, newDir, dir)
                // The marker goes last: only a finished unpack counts.
                File(dir, ".built-in").writeText(sha)
                safeSuccess(result, null)
            } catch (e: UnpackError) {
                deleteRecursively(File(dir, ".new"))
                safeError(result, e.code, e.message ?: "Something went wrong.")
            } catch (e: Exception) {
                deleteRecursively(File(dir, ".new"))
                safeError(result, "failed", e.message ?: "Something went wrong.")
            } finally {
                try {
                    zipFile?.close()
                } catch (_: Exception) {
                }
                unpacking = false
                mainHandler.post { setKeepScreenOn(false) }
            }
        }.start()
    }

    /** True when the phone has less than 10 GB of RAM (the hymt translator is skipped). */
    private fun lowMemoryDevice(): Boolean = try {
        val am = activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val info = ActivityManager.MemoryInfo()
        am.getMemoryInfo(info)
        info.totalMem < LOW_MEM_BYTES
    } catch (_: Exception) {
        false
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    /** Unpacks every zip into [dir]; answers with the zip display names. */
    private fun unpack(sources: List<ZipSource>, names: List<String>, dir: File): List<String> {
        val newDir = File(dir, ".new")
        deleteRecursively(newDir) // a left-over .new never survives a run
        newDir.mkdirs()

        // First pass: read files.txt of every zip and check the free space.
        val lowMemory = lowMemoryDevice()
        val lists = sources.map { source ->
            val list = readFilesList(source)
            if (lowMemory) list.entries.removeAll { it.key.startsWith("hymt/") }
            list
        }
        val total = lists.sumOf { m -> m.values.sumOf { it.size } }
        val needed = total + RESERVE_BYTES
        if (dir.usableSpace < needed) {
            throw UnpackError("space", "Needs ${(needed / 1e9).let { "%.1f".format(it) }} GB of free space.")
        }

        // Second pass: write every file into .new, check it, then rename it over.
        sources.forEachIndexed { index, source ->
            writeAll(source, lists[index], newDir, lowMemory)
            renameAll(lists[index], newDir, dir)
        }
        return names
    }

    /** Writes every listed file of one zip into [newDir], checks it, reports progress. */
    private fun writeAll(
        source: ZipSource,
        list: Map<String, Entry>,
        newDir: File,
        lowMemory: Boolean,
    ) {
        val zipTotal = list.values.sumOf { it.size }
        var done = 0L
        val seen = mutableSetOf<String>()
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(BUF_SIZE)
        try {
            source.open().use { raw ->
                ZipInputStream(BufferedInputStream(raw, BUF_SIZE)).use { zip ->
                    val first = zip.nextEntry
                        ?: throw UnpackError("not_language_files", "That file is not a language file.")
                    if (first.name != "files.txt") {
                        throw UnpackError("not_language_files", "That file is not a language file.")
                    }
                    var entry = zip.nextEntry
                    while (entry != null) {
                        val path = entry.name
                        val expected = list[path]
                        if (expected == null) {
                            if (lowMemory && path.startsWith("hymt/")) {
                                entry = zip.nextEntry
                                continue
                            }
                            throw UnpackError("damaged", "The file $path is not in the list of files.")
                        }
                        val target = File(newDir, path)
                        target.parentFile?.mkdirs()
                        digest.reset()
                        var written = 0L
                        FileOutputStream(target).use { out ->
                            var read: Int
                            while (zip.read(buffer).also { read = it } != -1) {
                                out.write(buffer, 0, read)
                                digest.update(buffer, 0, read)
                                written += read.toLong()
                                sendProgress(done + written, zipTotal)
                            }
                        }
                        if (written != expected.size) {
                            throw UnpackError("damaged", "The file $path has the wrong size.")
                        }
                        val hash = digest.digest().joinToString("") { "%02x".format(it) }
                        if (hash != expected.hash) {
                            throw UnpackError("damaged", "The file $path has the wrong content.")
                        }
                        seen.add(path)
                        done += written
                        sendProgress(done, zipTotal)
                        entry = zip.nextEntry
                    }
                    if (seen.size != list.size) {
                        throw UnpackError("damaged", "The file ended too early.")
                    }
                }
            }
        } catch (e: UnpackError) {
            throw e
        } catch (e: java.util.zip.ZipException) {
            throw UnpackError("damaged", "The file is damaged.")
        } catch (e: java.io.EOFException) {
            throw UnpackError("damaged", "The file is damaged.")
        } catch (e: java.io.IOException) {
            throw UnpackError("failed", e.message ?: "Something went wrong.")
        }
    }

    /** Renames every file of .new over the old one. */
    private fun renameAll(list: Map<String, Entry>, newDir: File, dir: File) {
        for ((path, _) in list) {
            val src = File(newDir, path)
            val dst = File(dir, path)
            dst.parentFile?.mkdirs()
            if (!src.renameTo(dst)) {
                dst.delete()
                if (!src.renameTo(dst)) {
                    throw UnpackError("failed", "Could not put $path in place.")
                }
            }
        }
    }

    /** Reads files.txt from the first entry of the zip at [source]. */
    private fun readFilesList(source: ZipSource): LinkedHashMap<String, Entry> {
        val text = try {
            source.open().use { raw ->
                ZipInputStream(BufferedInputStream(raw, BUF_SIZE)).use { zip ->
                    val first = zip.nextEntry
                        ?: throw UnpackError("not_language_files", "That file is not a language file.")
                    if (first.name != "files.txt") {
                        throw UnpackError("not_language_files", "That file is not a language file.")
                    }
                    zip.readBytes().toString(Charsets.UTF_8)
                }
            }
        } catch (e: UnpackError) {
            throw e
        } catch (e: java.util.zip.ZipException) {
            throw UnpackError("not_language_files", "That file is not a language file.")
        } catch (e: java.io.IOException) {
            throw UnpackError("failed", e.message ?: "Something went wrong.")
        }
        return parseFilesList(text)
    }

    /** Parses the text of files.txt into path -> entry. */
    private fun parseFilesList(text: String): LinkedHashMap<String, Entry> {
        val list = LinkedHashMap<String, Entry>()
        for (line in text.split("\n")) {
            if (line.isEmpty()) continue
            val parts = line.split("  ", limit = 3)
            if (parts.size != 3) throw UnpackError("not_language_files", "The list of files is broken.")
            val hash = parts[0]
            val size = parts[1].toLongOrNull()
                ?: throw UnpackError("not_language_files", "The list of files is broken.")
            val path = parts[2]
            if (path.isEmpty() || path.startsWith("/") || path.contains("..") || path.contains("\\")) {
                throw UnpackError("damaged", "The file $path has a broken name.")
            }
            list[path] = Entry(hash, size)
        }
        if (list.isEmpty()) throw UnpackError("not_language_files", "The list of files is broken.")
        return list
    }

    private fun namesOf(uris: List<Uri>): List<String> = uris.map { displayName(it) }

    private fun sendProgress(done: Long, total: Long) {
        val now = System.currentTimeMillis()
        if (now - lastEventMs < EVENT_MIN_GAP_MS) return
        lastEventMs = now
        val sink = eventSink ?: return
        mainHandler.post {
            try {
                sink.success(mapOf("done" to done, "total" to total))
            } catch (_: Exception) {
            }
        }
    }

    private fun setKeepScreenOn(on: Boolean) {
        try {
            if (on) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        } catch (_: Exception) {
        }
    }

    private fun restart() {
        val intent = activity.packageManager.getLaunchIntentForPackage(activity.packageName)
            ?: Intent(activity, activity.javaClass)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        activity.startActivity(intent)
        Runtime.getRuntime().exit(0)
    }

    private fun deleteRecursively(file: File) {
        if (!file.exists()) return
        file.listFiles()?.forEach { deleteRecursively(it) }
        file.delete()
    }

    /** Answers on the main thread; a late result after the engine is gone is dropped. */
    private fun safeSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            try {
                result.success(value)
            } catch (_: Exception) {
            }
        }
    }

    private fun safeError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post {
            try {
                result.error(code, message, null)
            } catch (_: Exception) {
            }
        }
    }
}