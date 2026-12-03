package com.fanren.engineproto

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.util.Log
import android.widget.TextView
import org.json.JSONObject
import java.io.File
import kotlin.concurrent.thread

/**
 * 原型宿主：bind 引擎 APK → PFD 传真蜘蛛（凡人种子站 baofengzy）→
 * 按凡人口径 action JSON 跑 分类→目录→详情→取流 全链，并量：
 * bind 冷启动、每步总耗时与引擎内耗时（差=跨进程开销）、
 * trivial 调用 Binder 往返 vs 引擎进程内直调的开销差。
 * 结果写 logcat（PROTO）与 getExternalFilesDir/proto_result.json。
 */
class MainActivity : Activity() {

    private var service: IPySpiderService? = null
    private lateinit var view: TextView
    private val log = StringBuilder()

    private fun say(line: String) {
        Log.i("PROTO", line)
        synchronized(log) { log.append(line).append('\n') }
        runOnUiThread { view.text = log.toString() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        view = TextView(this)
        setContentView(view)
        val intent = Intent("com.fanren.engineproto.BIND_PY_SPIDER")
            .setPackage("com.fanren.engineproto.pyengine")
        val t0 = System.nanoTime()
        val bound = bindService(intent, object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
                service = IPySpiderService.Stub.asInterface(binder)
                val bindMs = (System.nanoTime() - t0) / 1e6
                thread { runChain(bindMs) }
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                say("service disconnected")
            }
        }, BIND_AUTO_CREATE)
        say("bindService issued: $bound")
    }

    private fun timedCall(svc: IPySpiderService, key: String, req: JSONObject): JSONObject {
        val start = System.nanoTime()
        val raw = svc.call(key, req.optString("action"), req.toString())
        val totalMs = (System.nanoTime() - start) / 1e6
        val env = JSONObject(raw)
        env.put("_totalMs", totalMs)
        return env
    }

    private fun runChain(bindMs: Double) {
        val out = JSONObject()
        try {
            val svc = service ?: return say("no service")
            say("bind+connect (含引擎进程冷启+Python 启动): %.1f ms".format(bindMs))
            val ping = JSONObject(svc.ping())
            say("ping: $ping")
            out.put("ping", ping)

            // loadSource：蜘蛛文件经 PFD 过界
            val assetBytes = assets.open("baofengzy.py").readBytes()
            val tmp = File(cacheDir, "baofengzy.py").apply { writeBytes(assetBytes) }
            val pfd = ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY)
            val tLoad = System.nanoTime()
            val loadRes = JSONObject(svc.loadSource(pfd, "baofengzy.py"))
            val loadMs = (System.nanoTime() - tLoad) / 1e6
            say("loadSource (${assetBytes.size} B): %.1f ms -> $loadRes".format(loadMs))
            out.put("loadSource", loadRes)
            val path = loadRes.getString("path")

            // 1) 分类（homeContent）
            val home = timedCall(svc, path, JSONObject().put("action", "categories"))
            val homeData = home.optJSONObject("data") ?: JSONObject()
            val classes = homeData.optJSONArray("class")
            say(
                "categories: ok=${home.optBoolean("ok")} total=%.1fms engine=%.1fms classes=%d".format(
                    home.optDouble("_totalMs"), home.optDouble("_engineMs"),
                    classes?.length() ?: -1
                )
            )
            out.put("categories_totalMs", home.optDouble("_totalMs"))
            out.put("categories_engineMs", home.optDouble("_engineMs"))
            if (classes == null || classes.length() == 0) {
                say("FAIL: 无分类，链终止。data=${homeData.toString().take(300)}")
                finish(out); return
            }
            val firstClass = classes.getJSONObject(0)
            val tid = firstClass.optString("type_id")
            say("first class: ${firstClass.optString("type_name")} tid=$tid")

            // 2) 目录（categoryContent）
            val catalog = timedCall(
                svc, path,
                JSONObject().put("action", "catalog").put("category", tid).put("page", 1)
            )
            val catList = catalog.optJSONObject("data")?.optJSONArray("list")
            say(
                "catalog: ok=${catalog.optBoolean("ok")} total=%.1fms engine=%.1fms items=%d".format(
                    catalog.optDouble("_totalMs"), catalog.optDouble("_engineMs"),
                    catList?.length() ?: -1
                )
            )
            out.put("catalog_totalMs", catalog.optDouble("_totalMs"))
            out.put("catalog_engineMs", catalog.optDouble("_engineMs"))
            if (catList == null || catList.length() == 0) {
                say("FAIL: 目录为空。err=${catalog.optString("error")}")
                finish(out); return
            }
            val vodId = catList.getJSONObject(0).optString("vod_id")
            say("first vod: ${catList.getJSONObject(0).optString("vod_name")} id=$vodId")

            // 3) 详情（detailContent）
            val detail = timedCall(
                svc, path, JSONObject().put("action", "detail").put("vodId", vodId)
            )
            val detList = detail.optJSONObject("data")?.optJSONArray("list")
            say(
                "detail: ok=${detail.optBoolean("ok")} total=%.1fms engine=%.1fms items=%d".format(
                    detail.optDouble("_totalMs"), detail.optDouble("_engineMs"),
                    detList?.length() ?: -1
                )
            )
            out.put("detail_totalMs", detail.optDouble("_totalMs"))
            out.put("detail_engineMs", detail.optDouble("_engineMs"))
            if (detList == null || detList.length() == 0) {
                say("FAIL: 详情为空。err=${detail.optString("error")}")
                finish(out); return
            }
            val vod = detList.getJSONObject(0)
            val from = (vod.optString("vod_play_from").split("$$$")).firstOrNull() ?: ""
            val firstUrlGroup = (vod.optString("vod_play_url").split("$$$")).firstOrNull() ?: ""
            val firstEp = (firstUrlGroup.split("#")).firstOrNull() ?: ""
            val playId = firstEp.substringAfter("$", firstEp)
            say("detail vod: ${vod.optString("vod_name")} from=$from firstEp=${firstEp.take(60)}")

            // 4) 取流（playerContent）
            val resolve = timedCall(
                svc, path,
                JSONObject().put("action", "resolve").put("flag", from).put("playId", playId)
            )
            val resData = resolve.optJSONObject("data") ?: JSONObject()
            val playUrl = resData.optString("url")
            say(
                "resolve: ok=${resolve.optBoolean("ok")} total=%.1fms engine=%.1fms url=%s".format(
                    resolve.optDouble("_totalMs"), resolve.optDouble("_engineMs"),
                    playUrl.take(100)
                )
            )
            out.put("resolve_totalMs", resolve.optDouble("_totalMs"))
            out.put("resolve_engineMs", resolve.optDouble("_engineMs"))
            out.put("resolvedUrl", playUrl)
            say(if (playUrl.startsWith("http")) "CHAIN OK: 取到真流地址" else "CHAIN PARTIAL: resolve 无 http url，data=${resData.toString().take(200)}")

            // 5) 开销测量：trivial 调用 Binder 往返 vs 引擎内直调
            val n = 50
            val local = JSONObject(svc.benchLocal(path, n))
            val localAvg = local.optDouble("avgMs")
            val pingReq = JSONObject().put("action", "ping").toString()
            svc.call(path, "ping", pingReq) // 预热
            val tB = System.nanoTime()
            repeat(n) { svc.call(path, "ping", pingReq) }
            val binderAvg = (System.nanoTime() - tB) / 1e6 / n
            say(
                "overhead: binder trivial avg=%.3f ms, in-engine local avg=%.3f ms, ipc delta=%.3f ms/call".format(
                    binderAvg, localAvg, binderAvg - localAvg
                )
            )
            out.put("binderTrivialAvgMs", binderAvg)
            out.put("localTrivialAvgMs", localAvg)
            out.put("ipcDeltaMs", binderAvg - localAvg)
            finish(out)
        } catch (e: Exception) {
            say("EXCEPTION: ${e.javaClass.simpleName}: ${e.message}")
            out.put("exception", "${e.javaClass.simpleName}: ${e.message}")
            finish(out)
        }
    }

    private fun finish(out: JSONObject) {
        try {
            val dir = getExternalFilesDir(null) ?: filesDir
            File(dir, "proto_result.json").writeText(out.toString(2))
            say("result written: ${File(dir, "proto_result.json").absolutePath}")
        } catch (e: Exception) {
            say("write result failed: ${e.message}")
        }
        say("DONE")
    }
}
