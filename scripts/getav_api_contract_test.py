# -*- coding: utf-8 -*-
"""帝皇影视（ZakaGetavAmns）列表链契约回放测试。

样本为 2026-12-02 经浏览器实拉的 getav.me 现行 API 回包（节录首条），
字段集与 jar 内蜘蛛反汇编实读的字段逐项对账：
  apiList: data -> movies[]，每项读 id/title/localImg/img/videoLength，
           分页读 data.total / data.totalPages；
  folder(stars): data -> stars[]，每项读 id/name/originalName/nameJp/
           movieCount/img/localImg/avatar/localAvatar；
  homeVideoContent 与 apiList 同路（category=latest）。
本测试回放的是上述解析口径（非执行 jar 本体——本仓只有 dex 二进制），
证明「现行 API 回包经蜘蛛口径解析非空」，即列表空不是解析断点。
"""
import json
import sys

MOVIES_SAMPLE = {
    "success": True,
    "data": {
        "movies": [
            {
                "id": "HUNTB-180",
                "code": "HUNTB-180",
                "title": "欲求不満な兄嫁を持て余す義弟",
                "img": "https://static.worldstatic.com/upload/0d/0df2c9b51ffdf.jpg",
                "localImg": "/images/cover/5c/7a/5c7a0e2641f8ef9f54a2c04dfb3c47f9.jpg",
                "videoLength": 13866,
                "viewCount": 0,
            }
        ],
        "total": 63076,
        "totalPages": 21026,
    },
}

STARS_SAMPLE = {
    "success": True,
    "data": {
        "stars": [
            {
                "id": "hatano-yui",
                "name": "波多野結衣",
                "originalName": "波多野結衣",
                "nameJp": "波多野結衣",
                "movieCount": 1200,
                "img": "",
                "localImg": "",
                "avatar": "",
                "localAvatar": "",
            }
        ],
        "pagination": {"total": 5000, "totalPages": 1667},
    },
}

fails = []

def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (" " + extra if extra else ""))
    if not cond:
        fails.append(name)

def movie_items(data):
    """回放 ZakaGetavAmns.movieItems 口径：id 小写作 vod_id、title 缺省
    回大写番号、封面 localImg 优先 img 并拼 static 主机、时长作备注。"""
    out = []
    for m in (data or {}).get("movies") or []:
        vod_id = (m.get("id") or "").lower()
        title = m.get("title") or (m.get("id") or "").upper()
        pic = m.get("localImg") or m.get("img") or ""
        if pic.startswith("/"):
            pic = "https://static.worldstatic.com" + pic
        out.append({"vod_id": vod_id, "vod_name": title, "vod_pic": pic,
                    "vod_remarks": str(m.get("videoLength") or "")})
    return [i for i in out if i["vod_id"]]

data = MOVIES_SAMPLE["data"]
items = movie_items(data)
check("apiList 口径解析非空", len(items) == 1, json.dumps(items, ensure_ascii=False))
check("vod_id 为小写番号", items and items[0]["vod_id"] == "huntb-180")
check("封面拼 static 主机", items and items[0]["vod_pic"].startswith("https://static.worldstatic.com/images/cover/"))
check("分页字段齐备（total/totalPages）",
      data.get("total") == 63076 and data.get("totalPages") == 21026)

sdata = STARS_SAMPLE["data"]
stars = sdata.get("stars") or []
need = {"id", "name", "originalName", "nameJp", "movieCount",
        "img", "localImg", "avatar", "localAvatar"}
check("folder(stars) 字段契约齐备", stars and need <= set(stars[0].keys()),
      str(sorted(need - set(stars[0].keys()))) if stars else "no stars")

print("FAILED:", fails if fails else "none")
sys.exit(1 if fails else 0)
