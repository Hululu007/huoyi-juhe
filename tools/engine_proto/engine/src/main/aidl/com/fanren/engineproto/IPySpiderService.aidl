// 原型契约：形态照 DS IPySpiderService（JSON 字符串口径、方法只追加不改序）。
// 前 4 法与 DS 同名同义；benchLocal 为原型专用测量法（量引擎进程内直调
// 同一分发的耗时，供宿主算跨进程开销差），生产契约不含此法。
package com.fanren.engineproto;

interface IPySpiderService {
    String ping();
    String loadSource(in ParcelFileDescriptor pfd, String fileName);
    // methodName ∈ Fanren 口径 action 名（categories/catalog/detail/search/resolve/proxy）
    // argsJson = Fanren PyBridge.call 的 request JSON 原样
    // 返回 Fanren 口径 envelope {"ok":bool,"data":...,"error":...,"_engineMs":double}
    String call(String key, String methodName, String argsJson);
    String unloadSource(String key);
    // 原型测量：引擎进程内直跑同一 handle() n 次（trivial action），回平均 ms
    String benchLocal(String key, int n);
}
