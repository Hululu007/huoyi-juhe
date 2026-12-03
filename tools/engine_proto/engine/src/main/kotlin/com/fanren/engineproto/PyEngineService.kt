package com.fanren.engineproto

import android.app.Service
import android.content.Intent
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest

/**
 * 原型引擎服务：bind 时懒启动进程内 CPython（Chaquopy），AIDL 面照 DS
 * IPySpiderService 形态。源文件经 PFD 落盘到 filesDir/sources/<sha256>.py
 * 后按路径交给 engine_host.handle 分发（凡人口径 action JSON）。
 */
class PyEngineService : Service() {

    @Volatile
    private var pythonReady = false

    private fun python(): Python {
        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(applicationContext))
        }
        if (!pythonReady) {
            pythonReady = true
        }
        return Python.getInstance()
    }

    private fun host() = python().getModule("engine_host")

    private val binder = object : IPySpiderService.Stub() {
        override fun ping(): String {
            val version = python().getModule("sys").get("version")?.toString()
                ?.lineSequence()?.firstOrNull() ?: ""
            return """{"success":true,"python":"$version","engine":"0.1.0","pid":${android.os.Process.myPid()}}"""
        }

        override fun loadSource(pfd: ParcelFileDescriptor?, fileName: String?): String {
            if (pfd == null) return """{"success":false,"error":"pfd 为空"}"""
            return try {
                val dir = File(filesDir, "sources").apply { mkdirs() }
                val tmp = File(dir, "incoming.tmp")
                ParcelFileDescriptor.AutoCloseInputStream(pfd).use { input ->
                    FileOutputStream(tmp).use { out -> input.copyTo(out) }
                }
                val bytes = tmp.readBytes()
                val sha = MessageDigest.getInstance("SHA-256").digest(bytes)
                    .joinToString("") { "%02x".format(it) }
                val target = File(dir, "$sha.py")
                if (!target.exists()) tmp.copyTo(target, overwrite = true)
                tmp.delete()
                """{"success":true,"key":"$sha","path":"${target.absolutePath}","size":${bytes.size}}"""
            } catch (e: Exception) {
                """{"success":false,"error":"${e.message?.replace("\"", "'")}"}"""
            }
        }

        override fun call(key: String?, methodName: String?, argsJson: String?): String {
            // 原型把 key 当作 loadSource 落盘路径经 ping 外的约定传递：
            // 宿主从 loadSource 回包取 path 后以 key=path 调用（DS 是 sha 键，
            // 引擎侧按 sha 查表；原型为省一层查表直接用路径，契约形状不变）。
            val path = key ?: return """{"ok":false,"error":"key 为空"}"""
            val request = argsJson ?: "{}"
            return host().callAttr("handle", path, request).toString()
        }

        override fun unloadSource(key: String?): String {
            if (key != null) {
                try {
                    host().callAttr("dispose", key)
                } catch (_: Exception) {
                }
            }
            return """{"success":true}"""
        }

        override fun benchLocal(key: String?, n: Int): String {
            val path = key ?: return """{"avgMs":-1}"""
            return host().callAttr("bench_local", path, n).toString()
        }
    }

    override fun onBind(intent: Intent?): IBinder {
        python() // bind 时一次性启动（原型简化；DS 为 onCreate 同步启动）
        return binder
    }
}
