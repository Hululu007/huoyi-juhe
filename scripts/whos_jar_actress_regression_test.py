#!/usr/bin/env python3
"""Regression test for the dex-level patch of ZakaWhosAmns in zakatv.jar.

The jar spider's actress chain had two capture regexes whose character class
did not exclude '/', so an actress card href '/actresses/{name}/frames' made
the captured slug 'name/frames': the list showed the polluted name and
detailContent built '/actresses/name/frames' (the frames page) -> "0 works"
fake detail. The dex patch rewrites both string constants in place (same
byte length, trailing quote dropped as it became redundant):

  actresses(): '<a[^>]+href="/actresses/([^"?#]{1,90})"'
            -> '<a[^>]+href="/actresses/([^"?#/]{1,90})'
  videoInfo(): 'href="/actresses/([^"]{1,60})"'
            -> 'href="/actresses/([^"/]{1,60})'

This test extracts both patterns from the shipped jar's classes.dex (not
from hardcoded copies) and replays the spider's own flow in Python
(split -> per-block find/group(1) -> detail URL concat), asserting the
first-segment behaviour. The pre-patch patterns are kept as controls to
prove the fixtures actually reproduce the original disease.
"""
import io
import os
import re
import struct
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
JAR = os.path.join(ROOT, 'assets', 'jars', 'zakatv.jar')

OLD_LIST = '<a[^>]+href="/actresses/([^"?#]{1,90})"'
NEW_LIST = '<a[^>]+href="/actresses/([^"?#/]{1,90})'
OLD_INFO = 'href="/actresses/([^"]{1,60})"'
NEW_INFO = 'href="/actresses/([^"/]{1,60})'
SPLIT = '(?=<a[^>]+href="/actresses/)'


def dex_strings(dex):
    def u32(o):
        return struct.unpack_from('<I', dex, o)[0]

    def read_uleb128(off):
        r = s = 0
        while True:
            b = dex[off]
            off += 1
            r |= (b & 0x7F) << s
            if not (b & 0x80):
                break
            s += 7
        return r, off

    size, off0 = u32(56), u32(60)
    out = []
    for i in range(size):
        off = u32(off0 + i * 4)
        _, p = read_uleb128(off)
        end = dex.index(b'\x00', p)
        out.append(dex[p:end].decode('utf-8', 'replace'))
    return out


def main():
    failures = []

    def check(name, cond, detail=''):
        print(('PASS' if cond else 'FAIL'), name, detail)
        if not cond:
            failures.append(name)

    with zipfile.ZipFile(JAR) as z:
        dex = z.read('classes.dex')
    strings = dex_strings(dex)

    list_pat = next((s for s in strings if s.startswith('<a[^>]+href="/actresses/(')), None)
    info_pat = next((s for s in strings if s.startswith('href="/actresses/(')), None)
    check('patched list pattern is in the shipped dex', list_pat == NEW_LIST, repr(list_pat))
    check('patched info pattern is in the shipped dex', info_pat == NEW_INFO, repr(info_pat))
    check('split pattern untouched', SPLIT in strings)

    # --- fixtures modelled on the real index page structure (see report) ---
    index_html = (
        '<div class="actress-list">'
        '<a href="/actresses/波多野結衣/frames"><img src="https://img.example/a1.jpg"></a>'
        '<a href="/actresses/%E5%8C%97%E6%9D%91%E5%87%9B/frames">'
        '<img alt="北村凛" src="https://img.example/a2.jpg"></a>'
        '<a href="/actresses/明日花綺羅"><img src="https://img.example/a3.jpg"></a>'
        '<a href="/actresses/page-2">next</a>'
        '</div>'
    )

    def actress_slugs(pattern, html):
        """Replay ZakaWhosAmns.actresses(): split, per-block find group(1),
        skip 'page-' slugs, dedupe."""
        slugs = []
        for block in re.split(SPLIT, html):
            m = re.search(pattern, block)
            if not m:
                continue
            slug = m.group(1)
            if slug.startswith('page-'):
                continue
            if slug not in slugs:
                slugs.append(slug)
        return slugs

    old_slugs = actress_slugs(OLD_LIST, index_html)
    check('control: old pattern reproduces the pollution',
          old_slugs[0] == '波多野結衣/frames', repr(old_slugs))

    new_slugs = actress_slugs(list_pat, index_html)
    check('list slugs are first-segment only',
          new_slugs == ['波多野結衣', '%E5%8C%97%E6%9D%91%E5%87%9B', '明日花綺羅'],
          repr(new_slugs))
    check('no slug carries a path tail',
          all('/' not in s for s in new_slugs))

    # detailContent builds the works page by plain concatenation.
    detail_urls = ['/actresses/' + s for s in new_slugs]
    check('detail URL lands on the plain actress page',
          detail_urls[0] == '/actresses/波多野結衣'
          and all('/frames' not in u for u in detail_urls),
          repr(detail_urls))

    # --- videoInfo actor extraction ---
    video_html = (
        '<div class="cast">'
        '<a href="/actresses/波多野結衣/frames">波多野結衣</a>'
        '<a href="/actresses/明日花綺羅">明日花綺羅</a>'
        '</div>'
    )
    old_actors = re.findall(OLD_INFO, video_html)
    check('control: old info pattern pollutes actor text',
          old_actors[0] == '波多野結衣/frames', repr(old_actors))
    new_actors = re.findall(info_pat, video_html)
    check('info actor names are first-segment only',
          new_actors == ['波多野結衣', '明日花綺羅'], repr(new_actors))

    print()
    if failures:
        print('FAILED:', len(failures))
        return 1
    print('ALL PASS')
    return 0


if __name__ == '__main__':
    sys.exit(main())
