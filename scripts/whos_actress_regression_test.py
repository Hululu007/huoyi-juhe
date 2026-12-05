# -*- coding: utf-8 -*-
"""whos.py 演员链离线回归测试：夹具按 whos.tv 实站结构构造。

- 演员索引页：卡片链接实测为 /actresses/{名}/frames（点卡进 frames 页），
  名字段只能取第一段路径，混进 /frames 即为病 1 的污染形态。
- 作品页：/actresses/{名} 是作品列表页，卡片与 /videos 同构
  （href="/videos/{code}" + data-cover-src 暗号 + alt 标题）。
运行：python3 test_whos.py <whos.py 路径>
"""
import importlib.util
import json
import sys
import urllib.parse

path = sys.argv[1] if len(sys.argv) > 1 else "whos.py"
spec = importlib.util.spec_from_file_location("whos_mod", path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def cipher_for(digest):
    plain = ("https://v.hersav.me/images/av/" + digest + ".jpg").encode()
    key = 0x5A
    return bytes(b ^ key for b in plain).hex()[:-0] or bytes(
        b ^ key for b in plain
    ).hex() + format(key, "02x")


def card_html(code, digest, title):
    raw = ("https://v.hersav.me/images/av/" + digest + ".jpg").encode()
    key = 0x5A
    cipher = (bytes(b ^ key for b in raw) + bytes([key])).hex()
    return (
        '<div class="card"><a href="/videos/%s">'
        '<img data-cover-src="%s" alt="%s"></a></div>' % (code, cipher, title)
    )


DIGEST1 = "a" * 32
DIGEST2 = "b" * 32

ACTRESS_INDEX = """<html><body>
<nav><a href="/actresses">AV女优</a></nav>
<div class="grid">
<a href="/actresses/波多野結衣/frames"><img src="https://whos.tv/images/actress/hatano.jpg" alt="波多野結衣"></a>
<a href="/actresses/%E5%8C%97%E6%9D%91%E5%87%9B/frames"><img data-src="/images/actress/kitamura.jpg" alt="北村凛"></a>
<a href="/actresses/波多野結衣/frames"><img src="https://whos.tv/images/actress/hatano2.jpg" alt="波多野結衣"></a>
</div>
<div class="pager"><a href="/actresses/page-2">2</a></div>
</body></html>"""

WORKS_PAGE = (
    "<html><body>"
    + card_html("mdyd-930", DIGEST1, "MDYD-930 我的妻子波多野结衣是大家的公共便器")
    + card_html("bf-449", DIGEST2, "BF-449 作品二")
    + "</body></html>"
)

# _fetch 桩：按 URL 路由回夹具
def fake_fetch(url):
    if url.rstrip("/").endswith("/actresses") or "/actresses/page-" in url:
        return ACTRESS_INDEX if "page-" not in url else ""
    if "/actresses/" in url:
        return WORKS_PAGE
    return WORKS_PAGE

mod._fetch = fake_fetch
mod._fetch_actresses = fake_fetch

spider = mod.Spider()
fails = []

def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (" " + extra if extra else ""))
    if not cond:
        fails.append(name)

# 1) 首页分类含「演员」
home = spider.homeContent()
ids = [c["type_id"] for c in home["class"]]
check("homeContent 含 actresses 分类", "actresses" in ids, str(ids))

# 2) 演员名单：名字无路径尾巴、去重、无分页伪条目
res = spider.categoryContent("actresses", 1)
names = [it["vod_name"] for it in res["list"]]
check("演员名单名字干净（无 /frames 尾巴）",
      names == ["波多野結衣", "北村凛"], json.dumps(names, ensure_ascii=False))
check("演员条目 vod_id 为 actress: 前缀",
      all(it["vod_id"].startswith("actress:") for it in res["list"]))
check("演员条目带头像", all(it["vod_pic"].startswith("http") for it in res["list"]),
      json.dumps([it["vod_pic"] for it in res["list"]], ensure_ascii=False))

# 3) 演员作品分类（下钻口径）：出作品卡片
res2 = spider.categoryContent("actress:波多野結衣", 1)
codes = [it["vod_id"] for it in res2["list"]]
check("演员作品分类出卡片", codes == ["mdyd-930", "bf-449"], str(codes))

# 4) 演员详情（本 App 的点入落点）：集列表 = 她的作品，可播
det = spider.detailContent(["actress:波多野結衣"])
vod = det["list"][0]
eps = vod["vod_play_url"].split("#") if vod["vod_play_url"] else []
check("演员详情标题为演员名", vod["vod_name"] == "波多野結衣", vod["vod_name"])
check("演员详情备注为真实作品数", vod["vod_remarks"] == "2 部作品", vod["vod_remarks"])
check("演员详情含 2 集（作品）", len(eps) == 2, vod["vod_play_url"][:80])
exp1 = "https://v.hersav.me/%s/%s.m3u8" % (DIGEST1, DIGEST1)
check("集播放址为作品 m3u8", eps and eps[0].endswith("$" + exp1), eps[0] if eps else "")

# 5) 播放解析：集址可直接播
play = spider.playerContent("whos", exp1)
check("playerContent 直出 m3u8", play["url"] == exp1, play["url"])

# 6) 回归：原有分类仍可用（new 走作品卡）
res3 = spider.categoryContent("new", 1)
check("原最新分类仍出卡片", [i["vod_id"] for i in res3["list"]] == ["mdyd-930", "bf-449"])

print("FAILED:", fails if fails else "none")
sys.exit(1 if fails else 0)
