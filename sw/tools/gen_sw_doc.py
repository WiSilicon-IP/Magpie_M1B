#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""gen_sw_doc.py -- build sw/docs/magpie_sw_manual.html.

Hand-written chapters come from sw/docs/src/guide.html (a fragment with the
markers <!--EXAMPLES--> and <!--API-->). The example table is generated from
each sw/examples/*/main.c header comment plus the latest simulation summary
(build/jobs/sw-sim/summary.json); the API reference is generated from the
comments in sw/bsp/include/bsp.h and sw/hal/include/hal_*.h.

usage: python3 sw/tools/gen_sw_doc.py [--summary PATH] [--out PATH]
"""
import argparse
import html
import json
import re
from pathlib import Path

SW = Path(__file__).resolve().parents[1]
ROOT = SW.parent

ORDER = ["bsp", "hal_common", "hal_plic", "hal_clint", "hal_sysctl", "hal_uart", "hal_gpio",
         "hal_timer", "hal_wdt", "hal_spi", "hal_i2c", "hal_can"]
TITLE = {"bsp": "BSP（bsp.h）", "hal_common": "共通定義（hal_common.h）", "hal_plic": "PLIC",
         "hal_clint": "CLINT", "hal_sysctl": "SYSCTL", "hal_uart": "UART", "hal_gpio": "GPIO",
         "hal_timer": "Timer", "hal_wdt": "Watchdog", "hal_spi": "SPI", "hal_i2c": "I2C",
         "hal_can": "CAN"}

CSS = """:root{--bg:#fff;--fg:#1b2026;--muted:#5b6672;--line:#d6dbe0;--panel:#f5f7f8;--accent:#0f6e6a;
--ok:#2d7a3a;--okbg:#e3f2e5;--bad:#b0322b;--badbg:#f8e4e2;--code:#f3f5f6}
@media (prefers-color-scheme:dark){:root{--bg:#14181c;--fg:#e4e8ec;--muted:#9aa5b0;--line:#2e3740;--panel:#1b2127;
--accent:#4cc2b9;--ok:#6fcf7e;--okbg:#173320;--bad:#f07a72;--badbg:#3d1c1a;--code:#1d242a}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:14.5px/1.7 "Noto Sans TC","Microsoft JhengHei","PingFang TC",system-ui,sans-serif}
main{max-width:1040px;margin:0 auto;padding:28px 16px 72px}
header{border-bottom:2px solid var(--accent);padding-bottom:12px}
h1{font-size:25px;margin:0 0 4px}h2{font-size:18px;margin-top:34px;border-top:1px solid var(--line);padding-top:10px}
h3{font-size:15.5px;margin-top:22px;color:var(--accent)}h4{font-size:14.5px;margin:16px 0 4px}
.sub{color:var(--muted)}nav ol{columns:2;font-size:13.5px}
table{border-collapse:collapse;width:100%;font-size:13.5px;margin:8px 0}
th,td{border-bottom:1px solid var(--line);padding:6px 9px;text-align:left;vertical-align:top}
th{background:var(--panel);color:var(--muted);font-weight:600}.tw{overflow-x:auto}
code{font-family:Consolas,"Cascadia Mono",monospace;font-size:.9em}
pre{background:var(--code);border:1px solid var(--line);border-radius:6px;padding:10px 12px;overflow-x:auto;font-size:12.8px;line-height:1.5}
.fn{border-left:3px solid var(--accent);padding:2px 0 2px 12px;margin:12px 0}
.fn pre{margin:4px 0}.fn p{margin:4px 0;white-space:pre-line}
.ok{color:var(--ok);font-weight:600}.bad{color:var(--bad);font-weight:600}
.note{background:var(--panel);border:1px solid var(--line);border-radius:6px;padding:8px 12px}
@media print{nav{display:none}h2{break-before:auto}.fn{break-inside:avoid}}"""


def clean_comment(text):
    text = re.sub(r"^/\*+|\*+/$", "", text.strip())
    lines = [re.sub(r"^\s*\* ?", "", l).rstrip() for l in text.splitlines()]
    return "\n".join(lines).strip()


def file_overview(src):
    """First block comment that is not the licence header."""
    for c in re.findall(r"/\*.*?\*/", src, re.S):
        if "SPDX" not in c and "Copyright" not in c:
            return clean_comment(c)
    return ""


def parse_header(path):
    """Return (overview, items). items: dicts kind=func|macro|type, decl, doc."""
    src = path.read_text()
    overview = file_overview(src)
    items = []
    raw = src
    comments = []

    def stash(m):
        comments.append(m.group(0))
        return f"@@C{len(comments) - 1}@@"

    def unstash(s):
        return re.sub(r"@@C(\d+)@@", lambda m: comments[int(m.group(1))], s)

    def doc_of(tok):
        tok = tok.strip()
        if not tok:
            return ""
        d = clean_comment(comments[int(re.search(r"\d+", tok).group(0))])
        return "" if ("SPDX" in d or "Copyright" in d) else d

    # comments become opaque tokens (so text inside them never parses as code),
    # line comments are dropped, preprocessor lines break doc attachment
    src = re.sub(r"/\*.*?\*/", stash, src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    src = re.sub(r"^[ \t]*#(?:.*\\\n)*.*$", "@@PP@@", src, flags=re.M)
    pat = re.compile(
        r"(?P<doc>(?:@@C\d+@@[ \t]*\n?\s*)?)"
        r"(?P<decl>(?:static\s+inline\s+)?(?:const\s+)?[A-Za-z_][\w\s\*]*?\b(?P<name>[a-z][a-z0-9_]*)\s*\([^;{@]*\)\s*(?:__attribute__\(\([^)]*\)\)\s*)*(?:;|\{))"
        r"|(?P<tdoc>(?:@@C\d+@@\s*)?)(?P<tdecl>typedef\s+(?:enum|struct)\s*\{.*?\}\s*\w+\s*;"
        r"|typedef\s+[\w\s\*]+\(\s*\*\s*\w+\s*\)\s*\([^;]*\)\s*;)",
        re.S)
    for mm in pat.finditer(src):
        if mm.group("decl"):
            decl = mm.group("decl").rstrip("{").strip()
            if decl.startswith(("if", "while", "for", "return", "switch")) or mm.group("name").startswith("_"):
                continue
            decl = re.sub(r"\s+", " ", decl).rstrip(";").strip() + ";"
            items.append(dict(kind="func", decl=decl, doc=doc_of(mm.group("doc"))))
        elif mm.group("tdecl"):
            items.append(dict(kind="type", decl=unstash(mm.group("tdecl").strip()), doc=doc_of(mm.group("tdoc"))))
    macros = re.findall(r"^#define\s+([A-Z][A-Z0-9_]*(?:\([^)]*\))?)\s+(.*?)\s*(?:/\*\s*(.*?)\s*\*/)?$", raw, re.M)
    macros = [(n, v, c) for n, v, c in macros if not n.endswith("_H")]
    return overview, items, macros


def api_section(stem, path):
    overview, items, macros = parse_header(path)
    rel = path.relative_to(ROOT)
    out = [f'<h3 id="api-{stem}">{html.escape(TITLE.get(stem, stem))} <code>{rel}</code></h3>']
    if overview:
        out.append(f'<p style="white-space:pre-line">{html.escape(overview)}</p>')
    types = [i for i in items if i["kind"] == "type"]
    funcs = []
    for i in items:                      # an undocumented function joins the group above it
        if i["kind"] != "func":
            continue
        if not i["doc"] and funcs:
            funcs[-1]["decl"] += "\n" + i["decl"]
            funcs[-1]["n"] += 1
        else:
            funcs.append(dict(i, n=1))
    if types:
        out.append("<h4>型別</h4>")
        for t in types:
            out.append('<div class="fn"><pre>' + html.escape(t["decl"]) + "</pre>" +
                       (f"<p>{html.escape(t['doc'])}</p>" if t["doc"] else "") + "</div>")
    if macros:
        out.append('<h4>常數與巨集</h4><div class="tw"><table><tr><th>名稱</th><th>值</th><th>說明</th></tr>')
        for n, v, c in macros:
            out.append(f"<tr><td><code>{html.escape(n)}</code></td><td><code>{html.escape(v)}</code></td>"
                       f"<td>{html.escape(c or '')}</td></tr>")
        out.append("</table></div>")
    if funcs:
        out.append("<h4>函式</h4>")
        for f in funcs:
            out.append('<div class="fn"><pre>' + html.escape(f["decl"]) + "</pre>" +
                       (f"<p>{html.escape(f['doc'])}</p>" if f["doc"] else "") + "</div>")
    return "\n".join(out), sum(f["n"] for f in funcs)


def examples_table(summary):
    res = {r["example"]: r for r in summary}
    rows = []
    for d in sorted((SW / "examples").iterdir()):
        main = d / "main.c"
        if not main.exists():
            continue
        desc = file_overview(main.read_text())
        desc = re.sub(r"^" + re.escape(d.name) + r"\s*--\s*", "", desc)
        r = res.get(d.name)
        if r:
            cls = "ok" if r["result"] == "PASS" else "bad"
            result = f'<span class="{cls}">{r["result"]}</span><br>{r["cycles"]} cycles'
            uart = f"<pre>{html.escape(r['uart'].strip())}</pre>" if r["uart"].strip() else ""
        else:
            result, uart = "未跑", ""
        rows.append(f"<tr><td><code>sw/examples/{d.name}</code></td><td style='white-space:pre-line'>"
                    f"{html.escape(desc)}</td><td>{result}</td><td>{uart}</td></tr>")
    npass = sum(1 for r in summary if r["result"] == "PASS")
    head = (f"<p>最近一次 SoC VCS 模擬：<b>{npass}/{len(summary)} PASS</b>（<code>sw/sim/run_examples.sh</code>，"
            "結果 <code>build/jobs/sw-sim/summary.json</code>、<code>report.html</code>）。</p>")
    return head + ('<div class="tw"><table><tr><th>範例</th><th>內容</th><th>模擬結果</th><th>UART 輸出</th></tr>'
                   + "".join(rows) + "</table></div>")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--summary", default=str(ROOT / "build/jobs/sw-sim/summary.json"))
    ap.add_argument("--out", default=str(SW / "docs/magpie_sw_manual.html"))
    a = ap.parse_args()
    summary = json.loads(Path(a.summary).read_text()) if Path(a.summary).exists() else []
    guide = (SW / "docs/src/guide.html").read_text()
    headers = {"bsp": SW / "bsp/include/bsp.h"}
    headers.update({p.stem: p for p in (SW / "hal/include").glob("hal_*.h")})
    api, toc, nfunc = [], [], 0
    for stem in ORDER + sorted(set(headers) - set(ORDER)):
        if stem in headers:
            sec, n = api_section(stem, headers[stem])
            api.append(sec)
            nfunc += n
            toc.append(f'<a href="#api-{stem}">{html.escape(TITLE.get(stem, stem))}</a>')
    api_html = (f"<p>共 {nfunc} 個公開函式（含 static inline）。本節由 <code>sw/tools/gen_sw_doc.py</code> "
                "從 header 註解產生，header 為準。</p><p>" + " · ".join(toc) + "</p>" + "\n".join(api))
    body = guide.replace("<!--EXAMPLES-->", examples_table(summary)).replace("<!--API-->", api_html)
    page = ("<!doctype html>\n<html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">"
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            "<title>Magpie M1B 軟體開發套件：BSP、HAL 驅動與範例</title><style>" + CSS +
            "</style></head><body><main>\n" + body + "\n</main></body></html>\n")
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    Path(a.out).write_text(page)
    print(f"wrote {a.out}: {nfunc} functions, {len(summary)} sim results")


if __name__ == "__main__":
    main()
