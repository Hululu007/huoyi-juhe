# 原型引擎侧宿主模块：调度语义照凡人 py_spider_host.py 的 handle/_dispatch
# 精简复刻（action 口径、init-once+extend、实例缓存、{ok,data|error} envelope），
# 只为原型测量与链路验证，不是生产实现（缺 CF 伪装/加密垫片/缓存落盘等）。
import importlib.util
import inspect
import json
import sys
import time
import traceback
import types

_instances = {}


def _ensure_base_spider_stub():
    if "base.spider" in sys.modules:
        return
    try:
        import base.spider  # noqa: F401
        return
    except Exception:
        pass
    import urllib.request
    import urllib.error

    base_pkg = types.ModuleType("base")
    base_pkg.__path__ = []
    spider_mod = types.ModuleType("base.spider")

    class Spider:
        _cache = {}

        def getName(self):
            return self.__class__.__name__

        def getDependence(self):
            return []

        def isVideoFormat(self, url):
            return False

        def manualVideoCheck(self):
            return False

        def action(self, action):
            return None

        def getProxyUrl(self):
            return ""

        def fetch(self, url, params=None, headers=None, timeout=20, **kw):
            req = urllib.request.Request(url, headers=headers or {})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read().decode("utf-8", "ignore")

        def getCache(self, key, default=None):
            return self._cache.get(key, default)

        def setCache(self, key, value, ttl=None, **kw):
            self._cache[key] = value

        def log(self, *args):
            print(*args)

    spider_mod.Spider = Spider
    spider_mod.BaseSpider = Spider
    base_pkg.spider = spider_mod
    sys.modules["base"] = base_pkg
    sys.modules["base.spider"] = spider_mod


def _call_arity(fn, args):
    """按目标函数签名截断实参（同凡人 _call_arity 口径）。"""
    try:
        sig = inspect.signature(fn)
        params = [
            p
            for p in sig.parameters.values()
            if p.kind
            in (p.POSITIONAL_ONLY, p.POSITIONAL_OR_KEYWORD, p.VAR_POSITIONAL)
        ]
        if any(p.kind == p.VAR_POSITIONAL for p in params):
            return fn(*args)
        return fn(*args[: len(params)])
    except (ValueError, TypeError):
        return fn(*args)


def _call_home(spider, request):
    result = _call_arity(spider.homeContent, (True,))
    return result if isinstance(result, dict) else {"list": result}


def _dispatch(spider, request):
    action = request.get("action") or ""
    if action == "ping":
        return {"name": str(spider.getName() or "")}
    if action == "categories":
        return _call_home(spider, request)
    if action == "catalog":
        query = str(request.get("query") or "").strip()
        page = request.get("page") or 1
        category = str(request.get("category") or "")
        extend = request.get("extend") or {}
        if query:
            result = _call_arity(spider.searchContent, (query, False, page))
            return result if isinstance(result, dict) else {"list": result}
        if category:
            filter_flag = request.get("filter")
            if filter_flag is None:
                filter_flag = bool(extend)
            result = _call_arity(
                spider.categoryContent, (category, page, filter_flag, extend)
            )
            return result if isinstance(result, dict) else {"list": result}
        return _call_home(spider, request)
    if action == "search":
        query = str(request.get("query") or "").strip()
        page = request.get("page") or 1
        result = _call_arity(spider.searchContent, (query, False, page))
        return result if isinstance(result, dict) else {"list": result}
    if action == "detail":
        vod_id = str(request.get("vodId") or "")
        try:
            result = _call_arity(spider.detailContent, ([vod_id],))
        except TypeError as first_error:
            try:
                result = spider.detailContent(vod_id)
            except TypeError:
                raise first_error
        return result if isinstance(result, dict) else {"list": []}
    if action == "resolve":
        flag = str(request.get("flag") or "")
        play_id = str(request.get("playId") or "")
        result = _call_arity(spider.playerContent, (flag, play_id, []))
        return result if isinstance(result, dict) else {}
    raise ValueError("未知 action: %s" % action)


def _load_spider(path):
    cached = _instances.get(path)
    if cached is not None:
        return cached
    _ensure_base_spider_stub()
    name = "proto_spider_%d" % abs(hash(path))
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    spider_cls = getattr(module, "Spider", None)
    if spider_cls is None:
        for value in vars(module).values():
            if inspect.isclass(value) and hasattr(value, "homeContent"):
                spider_cls = value
                break
    if spider_cls is None:
        raise ValueError("源内未找到 Spider 类")
    spider = spider_cls()
    _instances[path] = spider
    return spider


def handle(path, request_json):
    """与凡人 py_spider_host.handle 同口径入口；额外回 _engineMs（原型测量）。"""
    t0 = time.perf_counter()
    try:
        request = json.loads(request_json) if request_json else {}
        spider = _load_spider(path)
        extend = request.get("extend") or ""
        extend_text = (
            extend
            if isinstance(extend, str)
            else json.dumps(extend, ensure_ascii=False, sort_keys=True)
        )
        if not getattr(spider, "_proto_inited", False):
            try:
                spider.init(extend_text)
            except TypeError:
                spider.init()
            spider._proto_inited = True
        data = _dispatch(spider, request)
        return json.dumps(
            {
                "ok": True,
                "data": data,
                "_engineMs": (time.perf_counter() - t0) * 1000.0,
            },
            ensure_ascii=False,
        )
    except Exception as error:  # noqa: BLE001
        detail = "".join(traceback.format_exception_only(type(error), error)).strip()
        return json.dumps(
            {
                "ok": False,
                "error": detail,
                "_engineMs": (time.perf_counter() - t0) * 1000.0,
            },
            ensure_ascii=False,
        )


def bench_local(path, n):
    """进程内直跑 handle() n 次（action=ping，无网络），回平均 ms。"""
    req = json.dumps({"action": "ping"})
    handle(path, req)  # 预热（装载+init）
    t0 = time.perf_counter()
    for _ in range(n):
        handle(path, req)
    avg = (time.perf_counter() - t0) * 1000.0 / max(n, 1)
    return json.dumps({"avgMs": avg, "n": n})


def dispose(path):
    _instances.pop(path, None)
    return json.dumps({"ok": True})
