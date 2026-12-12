#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
"""regtool.py -- one YAML register description -> APB4 register block RTL,
C header, HTML register table and a self-checking testbench include.

    python3 regtool.py <ip>.yaml [-o OUTDIR]        # writes all outputs
    python3 regtool.py <ip>.yaml --check            # validate only

Outputs (OUTDIR defaults to the IP directory, i.e. the parent of regs/):
    rtl/<name>_regs.v           APB4 slave register block (Verilog-2001)
    sw/<name>_regs.h            C header: offsets, field masks/shifts, struct
    docs/<name>_regs.html       register table (self-contained HTML)
    dv/<name>_regs_tb.svh       reset-value and read/write tests for a TB

The YAML format and access types are documented in ip/common/regs/README.html.
Works on Python 3.8+. Uses PyYAML when installed; otherwise a built-in loader
for the YAML subset the register files use (block maps/lists, flow lists/maps,
scalars, '#' comments, '|' / '>' block text).
"""
import argparse
import datetime
import html
import os
import re
import sys

TOOL_VERSION = "1.0"

ACCESS = {
    # access : (has_storage, sw_readable, sw_write_semantics)
    "RW":  (True,  True,  "write"),
    "RO":  (False, True,  None),
    "WO":  (True,  False, "write"),
    "W1C": (True,  True,  "w1c"),
    "W1S": (True,  True,  "w1s"),
    "RC":  (True,  True,  None),
    "W1P": (False, False, "pulse"),
}


# --------------------------------------------------------------------------
# Minimal YAML loader (fallback when PyYAML is absent)
# --------------------------------------------------------------------------
def _scalar(tok):
    t = tok.strip()
    if t == "" or t in ("~", "null", "Null", "NULL"):
        return None
    if (t[0] == t[-1]) and t[0] in "\"'" and len(t) >= 2:
        s = t[1:-1]
        return s.replace("\\n", "\n") if t[0] == '"' else s.replace("''", "'")
    if t in ("true", "True", "TRUE", "yes", "on"):
        return True
    if t in ("false", "False", "FALSE", "no", "off"):
        return False
    try:
        if re.fullmatch(r"[-+]?0[xX][0-9a-fA-F_]+", t):
            return int(t.replace("_", ""), 16)
        if re.fullmatch(r"[-+]?0[bB][01_]+", t):
            return int(t.replace("_", ""), 2)
        if re.fullmatch(r"[-+]?[0-9][0-9_]*", t):
            return int(t.replace("_", ""), 10)
        if re.fullmatch(r"[-+]?[0-9]*\.[0-9]+([eE][-+]?[0-9]+)?", t):
            return float(t)
    except ValueError:
        pass
    return t


def _split_flow(s):
    """split 'a, b, {c: d}' at top-level commas"""
    out, depth, cur, q = [], 0, "", None
    for ch in s:
        if q:
            cur += ch
            if ch == q:
                q = None
            continue
        if ch in "\"'":
            q = ch
        elif ch in "[{":
            depth += 1
        elif ch in "]}":
            depth -= 1
        if ch == "," and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    if cur.strip():
        out.append(cur)
    return out


def _flow(s):
    s = s.strip()
    if s.startswith("["):
        return [_flow(x) for x in _split_flow(s[1:-1])]
    if s.startswith("{"):
        d = {}
        for kv in _split_flow(s[1:-1]):
            k, _, v = kv.partition(":")
            d[k.strip()] = _flow(v)
        return d
    return _scalar(s)


def _strip_comment(line):
    q = None
    for i, ch in enumerate(line):
        if q:
            if ch == q:
                q = None
        elif ch in "\"'":
            q = ch
        elif ch == "#" and (i == 0 or line[i - 1] in " \t"):
            return line[:i].rstrip()
    return line.rstrip()


class _Mini:
    def __init__(self, text):
        self.lines = []
        raw = text.splitlines()
        i = 0
        while i < len(raw):
            self.lines.append(raw[i])
            i += 1
        self.i = 0

    def _next_sig(self):
        while self.i < len(self.lines):
            s = _strip_comment(self.lines[self.i])
            if s.strip() and s.strip() != "---":
                return self.i, len(s) - len(s.lstrip()), s.strip()
            self.i += 1
        return None

    def _block_text(self, indent, folded):
        parts = []
        blk_ind = None
        while self.i < len(self.lines):
            ln = self.lines[self.i]
            if ln.strip() == "":
                parts.append("")
                self.i += 1
                continue
            ind = len(ln) - len(ln.lstrip())
            if ind <= indent:
                break
            if blk_ind is None:
                blk_ind = ind
            parts.append(ln[blk_ind:])
            self.i += 1
        while parts and parts[-1] == "":
            parts.pop()
        if folded:
            return " ".join(p.strip() for p in parts if p.strip()) + "\n"
        return "\n".join(parts) + "\n"

    def _value(self, rest, indent):
        if rest in ("|", "|-", ">", ">-"):
            self.i += 1
            return self._block_text(indent, rest.startswith(">"))
        if rest == "":
            self.i += 1
            nxt = self._next_sig()
            if nxt is None or nxt[1] <= indent and not (nxt[1] == indent and nxt[2].startswith("- ")):
                return None
            return self.parse(nxt[1])
        self.i += 1
        return _flow(rest) if rest[0] in "[{" else _scalar(rest)

    def parse(self, indent):
        sig = self._next_sig()
        if sig is None:
            return None
        _, ind, s = sig
        if s.startswith("- ") or s == "-":
            lst = []
            while True:
                sig = self._next_sig()
                if sig is None:
                    break
                _, ind2, s2 = sig
                if ind2 != ind or not (s2.startswith("- ") or s2 == "-"):
                    break
                item = s2[1:].strip()
                if item == "":
                    self.i += 1
                    lst.append(self.parse(ind + 1))
                elif re.match(r"^[A-Za-z_][\w\-]*\s*:(\s|$)", item) and item[0] not in "[{\"'":
                    # inline map start: rewrite this line as a map at ind+2
                    self.lines[self.i] = " " * (ind + 2) + item
                    lst.append(self.parse(ind + 2))
                else:
                    self.i += 1
                    lst.append(_flow(item) if item[0] in "[{" else _scalar(item))
            return lst
        d = {}
        while True:
            sig = self._next_sig()
            if sig is None:
                break
            _, ind2, s2 = sig
            if ind2 != ind or s2.startswith("- "):
                break
            m = re.match(r"^([^:]+?)\s*:(\s+(.*))?$", s2)
            if not m:
                raise ValueError("YAML parse error line %d: %r" % (self.i + 1, s2))
            key = m.group(1).strip().strip("\"'")
            d[key] = self._value((m.group(3) or "").strip(), ind)
        return d


def load_yaml(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    if path.lower().endswith(".json"):
        import json
        return json.loads(text)
    try:
        import yaml  # type: ignore
        return yaml.safe_load(text)
    except ImportError:
        return _Mini(text).parse(0)


# --------------------------------------------------------------------------
# Model
# --------------------------------------------------------------------------
class SpecError(Exception):
    pass


def _int(v):
    """int, or a string in any base: 0x1F, 0b101, 12, 0x1000_0000"""
    if isinstance(v, bool):
        return int(v)
    if isinstance(v, int):
        return v
    try:
        s = str(v).strip().replace("_", "")
        return int(s, 10) if s.lstrip("+-").isdigit() else int(s, 0)
    except ValueError:
        raise SpecError("bad number %r" % (v,))


def _bits(b):
    if isinstance(b, int):
        return b, b
    m = re.fullmatch(r"\s*(\d+)\s*(?::\s*(\d+))?\s*", str(b))
    if not m:
        raise SpecError("bad bits %r" % b)
    hi = int(m.group(1))
    lo = int(m.group(2)) if m.group(2) is not None else hi
    if lo > hi:
        hi, lo = lo, hi
    return hi, lo


def _ident(s, what):
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", str(s)):
        raise SpecError("%s name %r is not an identifier" % (what, s))
    return str(s)


def build_model(spec):
    if not isinstance(spec, dict):
        raise SpecError("top level must be a mapping")
    m = {
        "name": _ident(spec.get("name"), "block").lower(),
        "copyright": spec.get("copyright", ""),
        "title": spec.get("title", spec.get("name")),
        "desc": (spec.get("desc") or "").strip(),
        "version": str(spec.get("version", "1.0")),
        "addr_bits": _int(spec.get("addr_bits", 12)),
        "pslverr_unmapped": bool(spec.get("pslverr_unmapped", True)),
        "regs": [],
    }
    if not 4 <= m["addr_bits"] <= 32:
        raise SpecError("addr_bits out of range")
    regs = []
    for r in spec.get("registers") or []:
        cnt = _int(r.get("count", 1))
        stride = _int(r.get("stride", 4))
        for k in range(cnt):
            rr = dict(r)
            rr["name"] = r["name"] + (str(k) if cnt > 1 else "")
            rr["offset"] = _int(r["offset"]) + k * stride
            if cnt > 1 and r.get("desc"):
                rr["desc"] = str(r["desc"]).replace("{n}", str(k)).strip()
            regs.append(rr)
    seen_off, seen_name = {}, set()
    for r in regs:
        name = _ident(r["name"], "register").upper()
        if name in seen_name:
            raise SpecError("duplicate register %s" % name)
        seen_name.add(name)
        off = _int(r["offset"])
        if off % 4:
            raise SpecError("%s: offset 0x%x not word aligned" % (name, off))
        if off >= (1 << m["addr_bits"]):
            raise SpecError("%s: offset 0x%x outside window" % (name, off))
        if off in seen_off:
            raise SpecError("%s overlaps %s at 0x%x" % (name, seen_off[off], off))
        seen_off[off] = name
        reg = {
            "name": name,
            "lname": name.lower(),
            "offset": off,
            "desc": (r.get("desc") or "").strip(),
            "swmod": bool(r.get("swmod", False)),
            "swacc": bool(r.get("swacc", False)),
            "wprot": bool(r.get("wprot", False)),
            "rwtest": bool(r.get("rwtest", True)),
            "fields": [],
        }
        used = 0
        fnames = set()
        for f in r.get("fields") or []:
            fname = _ident(f["name"], "field").upper()
            if fname in fnames:
                raise SpecError("%s: duplicate field %s" % (name, fname))
            fnames.add(fname)
            if "bits" in f:
                hi, lo = _bits(f["bits"])
            else:  # JSON schema form: lsb + width
                lo = _int(f["lsb"])
                hi = lo + _int(f.get("width", 1)) - 1
            f = dict(f)
            f.setdefault("access", r.get("access", "RW"))
            if "reset" not in f and r.get("reset") is not None:
                f["reset"] = (_int(r["reset"]) >> lo) & ((1 << (hi - lo + 1)) - 1)
            if hi > 31:
                raise SpecError("%s.%s: bit %d > 31" % (name, fname, hi))
            mask = ((1 << (hi - lo + 1)) - 1) << lo
            if used & mask:
                raise SpecError("%s.%s overlaps another field" % (name, fname))
            used |= mask
            acc = str(f.get("access", "RW")).upper()
            if acc not in ACCESS:
                raise SpecError("%s.%s: unknown access %s" % (name, fname, acc))
            width = hi - lo + 1
            reset = _int(f.get("reset", 0) or 0)
            if reset >> width:
                raise SpecError("%s.%s: reset 0x%x wider than field" % (name, fname, reset))
            const = f.get("value")
            if const is not None and acc != "RO":
                raise SpecError("%s.%s: 'value' only allowed on RO" % (name, fname))
            hwwe = bool(f.get("hwwe", False))
            if hwwe and acc not in ("RW", "WO"):
                raise SpecError("%s.%s: hwwe only on RW/WO" % (name, fname))
            enums = []
            for e in f.get("enum") or []:
                enums.append({"name": str(e["name"]), "value": _int(e["value"]),
                              "desc": (e.get("desc") or "").strip()})
            reg["fields"].append({
                "name": fname,
                "lname": fname.lower(),
                "port": "%s_%s" % (name.lower(), fname.lower()),
                "hi": hi, "lo": lo, "width": width, "mask": mask,
                "access": acc, "reset": reset,
                "value": None if const is None else _int(const),
                "hwwe": hwwe,
                "ro_reset": acc == "RO" and const is None and f.get("reset") is not None,
                "desc": (f.get("desc") or "").strip(),
                "enum": enums,
            })
        if not reg["fields"]:
            raise SpecError("%s has no fields" % name)
        reg["fields"].sort(key=lambda x: -x["lo"])
        m["regs"].append(reg)
    if not m["regs"]:
        raise SpecError("no registers")
    m["regs"].sort(key=lambda x: x["offset"])
    m["any_wprot"] = any(r["wprot"] for r in m["regs"])
    return m


def reg_reset(reg):
    v = 0
    for f in reg["fields"]:
        if ACCESS[f["access"]][0]:
            v |= f["reset"] << f["lo"]
        elif f["access"] == "RO" and f["value"] is not None:
            v |= f["value"] << f["lo"]
        elif f["access"] == "RO" and f["ro_reset"]:
            v |= f["reset"] << f["lo"]
    return v


# --------------------------------------------------------------------------
# RTL
# --------------------------------------------------------------------------
def _w(width):
    return "" if width == 1 else "[%d:0] " % (width - 1)


def gen_rtl(m):
    n = m["name"]
    ab = m["addr_bits"]
    L = []
    a = L.append
    a("// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary")
    a("// Copyright (c) 2026 WiSilicon. All rights reserved.")
    a("// Magpie_M1A — see LICENSE for terms.")
    a("// ---------------------------------------------------------------------------")
    a("// %s_regs.v -- APB4 register block for %s v%s" % (n, n, m["version"]))
    a("// GENERATED by ip/common/regs/regtool.py v%s from regs/%s.yaml. DO NOT EDIT." % (TOOL_VERSION, n))
    a("//   Zero-wait-state APB4 slave (PREADY=1). Writes take effect in the access")
    a("//   phase; PSTRB masks storage bits byte by byte. Read data is combinational.")
    a("//   PSLVERR=%d for unmapped offsets. pclken qualifies every transfer (PCLKEN" % (1 if m["pslverr_unmapped"] else 0))
    a("//   convention: completes on PSEL & PENABLE & PREADY & pclken); tie to 1 for plain APB4.")
    a("// ---------------------------------------------------------------------------")
    a("`default_nettype none")
    a("")
    a("module %s_regs (" % n)
    ports = [
        "    input  wire        pclk",
        "    input  wire        presetn",
        "    input  wire        pclken",
        "    input  wire        psel",
        "    input  wire        penable",
        "    input  wire        pwrite",
        "    input  wire [%d:0] paddr" % (ab - 1),
        "    input  wire [31:0] pwdata",
        "    input  wire [3:0]  pstrb",
        "    output reg  [31:0] prdata",
        "    output wire        pready",
        "    output wire        pslverr",
    ]
    if m["any_wprot"]:
        ports.append("    input  wire        wprot_i")  # 1 = block SW writes to wprot registers
    for r in m["regs"]:
        if r["swmod"]:
            ports.append("    output wire        %s_wr" % r["lname"])
        if r["swacc"]:
            ports.append("    output wire        %s_rd" % r["lname"])
        for f in r["fields"]:
            acc, w, p = f["access"], f["width"], f["port"]
            if acc in ("RW", "WO", "W1C", "W1S", "RC"):
                ports.append("    output wire %s%s_q" % (_w(w), p))
            if acc == "RO" and f["value"] is None:
                ports.append("    input  wire %s%s_i" % (_w(w), p))
            if acc in ("W1C", "RC"):
                ports.append("    input  wire %s%s_set" % (_w(w), p))
            if acc == "W1S":
                ports.append("    input  wire %s%s_clr" % (_w(w), p))
            if acc == "W1P":
                ports.append("    output wire %s%s_pulse" % (_w(w), p))
            if f["hwwe"]:
                ports.append("    input  wire        %s_hwe" % p)
                ports.append("    input  wire %s%s_hwd" % (_w(w), p))
    a(",\n".join(ports))
    a(");")
    a("")
    a("    // ---- APB access decode ------------------------------------------------")
    a("    wire acc_wr = pclken & psel & penable &  pwrite;")
    if any(r["swacc"] or any(f["access"] == "RC" for f in r["fields"]) for r in m["regs"]):
        a("    wire acc_rd = pclken & psel & penable & ~pwrite;")
    a("    wire [%d:0] word = paddr[%d:2];" % (ab - 3, ab - 1))
    a("    wire [31:0] bmask = {{8{pstrb[3]}}, {8{pstrb[2]}}, {8{pstrb[1]}}, {8{pstrb[0]}}};")
    a("    assign pready = 1'b1;")
    a("")
    for r in m["regs"]:
        a("    localparam [%d:0] A_%s = %d'h%x;" % (ab - 3, r["name"], ab - 2, r["offset"] >> 2))
    a("")
    hit_terms = []
    for r in m["regs"]:
        ln = r["lname"]
        a("    wire hit_%s = (word == A_%s);" % (ln, r["name"]))
        wexpr = "acc_wr & hit_%s" % ln
        if r["wprot"]:
            wexpr += " & ~wprot_i"
        if r["swmod"] or any(ACCESS[f["access"]][2] for f in r["fields"]):
            a("    wire we_%s = %s;" % (ln, wexpr))
        if r["swacc"] or any(f["access"] == "RC" for f in r["fields"]):
            a("    wire re_%s = acc_rd & hit_%s;" % (ln, ln))
        hit_terms.append("hit_%s" % ln)
    a("    wire hit_any = %s;" % " | ".join(hit_terms))
    if m["pslverr_unmapped"]:
        a("    assign pslverr = psel & penable & ~hit_any;  // sampled by the bridge only when pclken=1")
    else:
        a("    assign pslverr = 1'b0;")
    a("")
    for r in m["regs"]:
        ln = r["lname"]
        a("    // ---- %s @ 0x%03x ----" % (r["name"], r["offset"]))
        if r["swmod"]:
            a("    assign %s_wr = we_%s;" % (ln, ln))
        if r["swacc"]:
            a("    assign %s_rd = re_%s;" % (ln, ln))
        for f in r["fields"]:
            acc, w, p = f["access"], f["width"], f["port"]
            sl = "[%d:%d]" % (f["hi"], f["lo"])
            rv = "%d'h%x" % (w, f["reset"])
            wd = "pwdata%s" % sl
            bm = "bmask%s" % sl
            if acc in ("RW", "WO"):
                a("    reg %sr_%s;" % (_w(w), p))
                a("    always @(posedge pclk or negedge presetn)")
                a("        if (!presetn)            r_%s <= %s;" % (p, rv))
                a("        else if (we_%s)%s r_%s <= (r_%s & ~%s) | (%s & %s);"
                  % (ln, " " * max(1, 12 - len(ln)), p, p, bm, wd, bm))
                if f["hwwe"]:
                    a("        else if (%s_hwe)%s r_%s <= %s_hwd;" % (p, " " * max(1, 9 - len(p)), p, p))
                a("    assign %s_q = r_%s;" % (p, p))
            elif acc == "W1C":
                a("    reg %sr_%s;" % (_w(w), p))
                a("    always @(posedge pclk or negedge presetn)")
                a("        if (!presetn) r_%s <= %s;" % (p, rv))
                a("        else          r_%s <= (r_%s & ~({%d{we_%s}} & %s & %s)) | %s_set;"
                  % (p, p, w, ln, wd, bm, p))
                a("    assign %s_q = r_%s;" % (p, p))
            elif acc == "W1S":
                a("    reg %sr_%s;" % (_w(w), p))
                a("    always @(posedge pclk or negedge presetn)")
                a("        if (!presetn) r_%s <= %s;" % (p, rv))
                a("        else          r_%s <= (r_%s | ({%d{we_%s}} & %s & %s)) & ~%s_clr;"
                  % (p, p, w, ln, wd, bm, p))
                a("    assign %s_q = r_%s;" % (p, p))
            elif acc == "RC":
                a("    reg %sr_%s;" % (_w(w), p))
                a("    always @(posedge pclk or negedge presetn)")
                a("        if (!presetn) r_%s <= %s;" % (p, rv))
                a("        else          r_%s <= (re_%s ? {%d{1'b0}} : r_%s) | %s_set;" % (p, ln, w, p, p))
                a("    assign %s_q = r_%s;" % (p, p))
            elif acc == "W1P":
                a("    assign %s_pulse = {%d{we_%s}} & %s & %s;" % (p, w, ln, wd, bm))
        a("")
    a("    // ---- read mux ------------------------------------------------------------")
    a("    always @(*) begin")
    a("        prdata = 32'h0;")
    a("        case (1'b1)")
    for r in m["regs"]:
        parts = []
        for f in r["fields"]:
            acc = f["access"]
            if not ACCESS[acc][1]:
                continue
            if acc == "RO":
                src = ("%d'h%x" % (f["width"], f["value"])) if f["value"] is not None else "%s_i" % f["port"]
            else:
                src = "r_%s" % f["port"]
            parts.append("            prdata[%d:%d] = %s;" % (f["hi"], f["lo"], src))
        if parts:
            a("        hit_%s: begin" % r["lname"])
            for p_ in parts:
                a("    " + p_)
            a("        end")
    a("        default: prdata = 32'h0;")
    a("        endcase")
    a("    end")
    a("")
    # unused-input sink (keeps lint quiet about pprot-free decode)
    a("endmodule")
    a("")
    a("`default_nettype wire")
    return "\n".join(L) + "\n"


# --------------------------------------------------------------------------
# C header
# --------------------------------------------------------------------------
def gen_header(m):
    N = m["name"].upper()
    g = "%s_REGS_H" % N
    L = []
    a = L.append
    a("/* SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary */")
    a("/* Copyright (c) 2026 WiSilicon. All rights reserved. Magpie_M1A — see LICENSE for terms. */")
    a("/* %s register map v%s" % (m["name"], m["version"]))
    a(" * GENERATED by ip/common/regs/regtool.py v%s from regs/%s.yaml. DO NOT EDIT. */" % (TOOL_VERSION, m["name"]))
    a("#ifndef %s" % g)
    a("#define %s" % g)
    a("")
    a("#include <stdint.h>")
    a("")
    a("#define %s_WINDOW_BYTES 0x%Xu" % (N, 1 << m["addr_bits"]))
    a("")
    for r in m["regs"]:
        a("/* %s -- %s */" % (r["name"], r["desc"].splitlines()[0] if r["desc"] else ""))
        a("#define %s_%s_OFFSET 0x%03Xu" % (N, r["name"], r["offset"]))
        a("#define %s_%s_RESET  0x%08Xu" % (N, r["name"], reg_reset(r)))
        for f in r["fields"]:
            pre = "%s_%s_%s" % (N, r["name"], f["name"])
            a("#define %s_SHIFT %du" % (pre, f["lo"]))
            a("#define %s_MASK  0x%08Xu" % (pre, f["mask"]))
            for e in f["enum"]:
                a("#define %s_%s %du" % (pre, e["name"].upper(), e["value"]))
        a("")
    a("typedef struct {")
    pos = 0
    rsv = 0
    for r in m["regs"]:
        if r["offset"] > pos:
            gap = (r["offset"] - pos) // 4
            a("    uint32_t _rsv%d[%d];" % (rsv, gap))
            rsv += 1
        ro = all(not ACCESS[f["access"]][2] for f in r["fields"])
        a("    volatile uint32_t %-12s /* 0x%03X %s */" % (r["name"] + ";", r["offset"], "RO" if ro else ""))
        pos = r["offset"] + 4
    a("} %s_regs_t;" % m["name"])
    a("")
    a("#define %s_FIELD_GET(reg, fld, v) (((v) & %s_##reg##_##fld##_MASK) >> %s_##reg##_##fld##_SHIFT)" % (N, N, N))
    a("#define %s_FIELD_SET(reg, fld, x) ((((uint32_t)(x)) << %s_##reg##_##fld##_SHIFT) & %s_##reg##_##fld##_MASK)" % (N, N, N))
    a("")
    a("#endif /* %s */" % g)
    return "\n".join(L) + "\n"


# --------------------------------------------------------------------------
# Testbench include
# --------------------------------------------------------------------------
def gen_tb(m):
    """Self-checking register tests. Needs an apb_if instance named 'bus'
    (testbench/common/apb_if.sv) in the including scope."""
    n = m["name"]
    L = []
    a = L.append
    a("// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary")
    a("// Copyright (c) 2026 WiSilicon. All rights reserved.")
    a("// Magpie_M1A — see LICENSE for terms.")
    a("// GENERATED by ip/common/regs/regtool.py v%s from regs/%s.yaml. DO NOT EDIT." % (TOOL_VERSION, n))
    a("// Include inside a module that has 'apb_if bus' (testbench/common/apb_if.sv).")
    a("// Errors accumulate in bus.err_cnt; call bus.report() at the end.")
    a("")
    a("task automatic %s_regs_check_reset(input logic [31:0] base);" % n)
    for r in m["regs"]:
        mask = 0
        for f in r["fields"]:
            acc = f["access"]
            if acc in ("RW", "W1S", "W1C", "RC") and not f["hwwe"]:
                mask |= f["mask"]
            elif acc == "RO" and (f["value"] is not None or f["ro_reset"]):
                mask |= f["mask"]
            elif acc in ("WO", "W1P"):
                mask |= f["mask"]   # write-only bits read back as 0
        if not mask:
            continue
        a("    bus.apb_check(base + 32'h%03x, 32'h%08x, 32'h%08x, \"%s reset\");"
          % (r["offset"], reg_reset(r) & mask, mask, r["name"]))
    a("endtask")
    a("")
    a("task automatic %s_regs_check_rw(input logic [31:0] base);" % n)
    for r in m["regs"]:
        if not r["rwtest"]:
            continue
        rw = 0
        for f in r["fields"]:
            if f["access"] == "RW" and not f["hwwe"]:
                rw |= f["mask"]
        if not rw:
            continue
        rst = reg_reset(r)
        off = r["offset"]
        for pat in (0xFFFFFFFF, 0xA5A5A5A5, 0x5A5A5A5A, 0x00000000):
            a("    bus.apb_write(base + 32'h%03x, 32'h%08x);" % (off, pat & rw))
            a("    bus.apb_check(base + 32'h%03x, 32'h%08x, 32'h%08x, \"%s rw %08x\");"
              % (off, pat & rw, rw, r["name"], pat))
        lane0 = rw & 0xFF
        a("    bus.apb_write(base + 32'h%03x, 32'h0);" % off)
        a("    bus.apb_write(base + 32'h%03x, 32'hffffffff, 4'h1);" % off)
        a("    bus.apb_check(base + 32'h%03x, 32'h%08x, 32'h%08x, \"%s pstrb\");" % (off, lane0, rw, r["name"]))
        a("    bus.apb_write(base + 32'h%03x, 32'h%08x);  // restore reset value" % (off, rst & rw))
    a("endtask")
    a("")
    a("task automatic %s_regs_check_decode(input logic [31:0] base);" % n)
    a("    logic [31:0] d;")
    for r in m["regs"]:
        if r["swacc"] or any(f["access"] == "RC" for f in r["fields"]):
            continue   # reads have side effects
        a("    bus.apb_read(base + 32'h%03x, d); bus.chk_cnt++;" % r["offset"])
        a("    if (bus.last_slverr) begin bus.err_cnt++; $display(\"[REGS] %s: unexpected PSLVERR\"); end" % r["name"])
    if m["pslverr_unmapped"]:
        used = set(r["offset"] for r in m["regs"])
        free = [o for o in range(0, 1 << m["addr_bits"], 4) if o not in used]
        for o in free[:1] + free[-1:]:
            a("    bus.apb_read(base + 32'h%03x, d); bus.chk_cnt++;" % o)
            a("    if (!bus.last_slverr || d !== 32'h0) begin bus.err_cnt++; "
              "$display(\"[REGS] unmapped 0x%03x: slverr=%%0b data=%%08h\", bus.last_slverr, d); end" % o)
    a("endtask")
    a("")
    a("task automatic %s_regs_check_all(input logic [31:0] base);" % n)
    a("    %s_regs_check_reset(base);" % n)
    a("    %s_regs_check_decode(base);" % n)
    a("    %s_regs_check_rw(base);" % n)
    a("endtask")
    return "\n".join(L) + "\n"


# --------------------------------------------------------------------------

# --------------------------------------------------------------------------
# HTML
# --------------------------------------------------------------------------
_CSS = """
:root{--bg:#f7f8f9;--fg:#1c2127;--muted:#5d6874;--line:#d8dde2;--panel:#fff;--acc:#0f6e6a;--accs:#e3f1ef;
--rw:#e3f1ef;--ro:#eceff3;--w1:#fbefdc;--rsv:repeating-linear-gradient(45deg,#f1f2f4 0 4px,#e6e8eb 4px 8px)}
@media (prefers-color-scheme:dark){:root{--bg:#13171b;--fg:#e3e7eb;--muted:#9aa5b0;--line:#2f3841;--panel:#1a2026;
--acc:#4cc2b9;--accs:#163331;--rw:#163331;--ro:#232a31;--w1:#3a2a12;--rsv:repeating-linear-gradient(45deg,#1d2329 0 4px,#252c33 4px 8px)}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);
font:15px/1.6 "Noto Sans TC","Segoe UI",system-ui,sans-serif}
main{max-width:1100px;margin:0 auto;padding:32px 20px 64px}
h1{font-size:26px;margin:0 0 4px}h2{font-size:19px;margin:40px 0 8px;padding-top:8px;border-top:1px solid var(--line)}
.meta{color:var(--muted);font-size:13px}code,.mono{font-family:"IBM Plex Mono",Consolas,monospace;font-size:.9em}
.tw{overflow-x:auto;border:1px solid var(--line);border-radius:6px;background:var(--panel);margin:10px 0}
table{border-collapse:collapse;width:100%;font-size:13.5px}th,td{padding:6px 10px;border-bottom:1px solid var(--line);
text-align:left;vertical-align:top}th{background:var(--bg);color:var(--muted);font-size:12px}tr:last-child td{border-bottom:0}
td.n{font-variant-numeric:tabular-nums;white-space:nowrap;font-family:"IBM Plex Mono",Consolas,monospace}
.bits{display:grid;grid-template-columns:repeat(32,minmax(18px,1fr));min-width:640px;font-size:11px;text-align:center}
.bits div{border:1px solid var(--line);margin:-1px 0 0 -1px;padding:3px 1px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.bits .h{color:var(--muted);border:0}.bits .rsv{background:var(--rsv)}.bits .RW,.bits .WO{background:var(--rw)}
.bits .RO{background:var(--ro)}.bits .W1C,.bits .W1S,.bits .RC,.bits .W1P{background:var(--w1)}
.tag{font-size:11px;font-weight:700;padding:0 6px;border-radius:9px;background:var(--accs);color:var(--acc)}
a{color:var(--acc)}p{max-width:80ch}.desc{white-space:pre-line}
"""


def _e(s):
    return html.escape(str(s))


def gen_html(m):
    N = m["name"]
    L = []
    a = L.append
    if m["copyright"]:
        a("<!doctype html>\n<!-- SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary\n     %s -->" % _e(m["copyright"]))
        a("<html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">")
    else:
        a("<!doctype html><html lang=\"zh-Hant\"><head><meta charset=\"utf-8\">")
    a("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">")
    a("<title>%s 暫存器表</title><style>%s</style></head><body><main>" % (_e(N), _CSS))
    a("<h1><code>%s</code> 暫存器表</h1>" % _e(N))
    a("<div class=\"meta\">版本 %s · 位址視窗 %d bytes · 由 <code>regtool.py</code> v%s 從 <code>regs/%s.yaml</code> 自動產生，請勿手改</div>"
      % (_e(m["version"]), 1 << m["addr_bits"], TOOL_VERSION, _e(N)))
    if m["desc"]:
        a("<p class=\"desc\">%s</p>" % _e(m["desc"]))
    a("<h2>存取屬性</h2><div class=\"tw\"><table><tr><th>屬性</th><th>軟體讀</th><th>軟體寫</th></tr>")
    for k, (rd, wr) in {
        "RW": ("讀回寫入值", "寫入"), "RO": ("讀硬體狀態", "忽略"), "WO": ("讀回 0", "寫入"),
        "W1C": ("讀回旗標", "寫 1 清除；硬體可設定"), "W1S": ("讀回旗標", "寫 1 設定；硬體可清除"),
        "RC": ("讀回後自動清除", "忽略"), "W1P": ("讀回 0", "寫入值只在寫入當拍送給硬體（不保存）；單一位元欄位即寫 1 產生脈衝"),
    }.items():
        if any(f["access"] == k for r in m["regs"] for f in r["fields"]):
            a("<tr><td><span class=\"tag\">%s</span></td><td>%s</td><td>%s</td></tr>" % (k, rd, wr))
    a("</table></div>")
    a("<p>未對應的位址：讀回 0，%s。所有暫存器為 32 位元，需以字組對齊存取；寫入依 <code>PSTRB</code> 逐位元組生效。</p>"
      % ("回應 PSLVERR" if m["pslverr_unmapped"] else "不回應錯誤"))
    a("<h2>暫存器總覽</h2><div class=\"tw\"><table><tr><th>位移</th><th>名稱</th><th>重置值</th><th>說明</th></tr>")
    for r in m["regs"]:
        a("<tr><td class=\"n\">0x%03X</td><td><a href=\"#%s\"><code>%s</code></a></td><td class=\"n\">0x%08X</td><td>%s</td></tr>"
          % (r["offset"], r["name"], r["name"], reg_reset(r), _e(r["desc"].splitlines()[0] if r["desc"] else "")))
    a("</table></div>")
    for r in m["regs"]:
        a("<h2 id=\"%s\"><code>%s</code> <span class=\"meta\">位移 0x%03X · 重置 0x%08X%s</span></h2>"
          % (r["name"], r["name"], r["offset"], reg_reset(r), " · 鎖定保護" if r["wprot"] else ""))
        if r["desc"]:
            a("<p class=\"desc\">%s</p>" % _e(r["desc"]))
        # bit diagram
        a("<div class=\"tw\" style=\"padding:8px\"><div class=\"bits\">")
        for b in range(31, -1, -1):
            a("<div class=\"h\">%d</div>" % b)
        b = 31
        cells = []
        for f in r["fields"]:  # sorted hi->lo
            if f["hi"] < b:
                cells.append((b - f["hi"], "rsv", ""))
            cells.append((f["width"], f["access"], f["name"]))
            b = f["lo"] - 1
        if b >= 0:
            cells.append((b + 1, "rsv", ""))
        for span, cls, label in cells:
            a("<div class=\"%s\" style=\"grid-column:span %d\" title=\"%s\">%s</div>" % (cls, span, _e(label), _e(label)))
        a("</div></div>")
        a("<div class=\"tw\"><table><tr><th>位元</th><th>欄位</th><th>存取</th><th>重置</th><th>說明</th></tr>")
        for f in r["fields"]:
            bits = "%d" % f["hi"] if f["hi"] == f["lo"] else "%d:%d" % (f["hi"], f["lo"])
            if f["access"] == "RO":
                rst = ("0x%X" % f["value"]) if f["value"] is not None else (("0x%X" % f["reset"]) if f["ro_reset"] else "硬體")
            elif f["access"] == "W1P":
                rst = "—"
            else:
                rst = "0x%X" % f["reset"]
            d = _e(f["desc"])
            if f["enum"]:
                d += "<br>" + "<br>".join("<code>%d</code> %s%s" % (e["value"], _e(e["name"]),
                                          (" — " + _e(e["desc"])) if e["desc"] else "") for e in f["enum"])
            if f["hwwe"]:
                d += "<br><span class=\"meta\">硬體也會更新此欄位</span>"
            a("<tr><td class=\"n\">%s</td><td><code>%s</code></td><td><span class=\"tag\">%s</span></td><td class=\"n\">%s</td><td class=\"desc\">%s</td></tr>"
              % (bits, f["name"], f["access"], rst, d))
        a("</table></div>")
    a("</main></body></html>")
    return "\n".join(L) + "\n"


# --------------------------------------------------------------------------
SUM_BEGIN = "<!-- regtool:summary:begin -->"
SUM_END = "<!-- regtool:summary:end -->"


def gen_summary_rows(m):
    """<tr> rows for the datasheet register summary table."""
    rows = []
    for r in m["regs"]:
        accs = []
        for f in r["fields"]:
            if f["access"] not in accs:
                accs.append(f["access"])
        first = r["desc"].splitlines()[0] if r["desc"] else ""
        rows.append('<tr><td class="num"><code>0x%03X</code></td><td><code>%s</code></td><td>%s</td>'
                    '<td class="num"><code>0x%08X</code></td><td>%s</td></tr>'
                    % (r["offset"], r["name"], "/".join(accs), reg_reset(r), _e(first)))
    return "\n".join(rows)


def update_datasheet(path, m):
    """Replace the block between the regtool:summary markers, if present."""
    if not os.path.exists(path):
        return
    with open(path, encoding="utf-8") as f:
        text = f.read()
    a, b = text.find(SUM_BEGIN), text.find(SUM_END)
    if a < 0 or b < a:
        return
    new = text[:a + len(SUM_BEGIN)] + "\n" + gen_summary_rows(m) + "\n" + text[b:]
    _write(path, new)


def _write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    old = None
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            old = f.read()
    if old != text:
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        print("  wrote", path)
    else:
        print("  same ", path)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("yaml")
    ap.add_argument("-o", "--outdir", help="IP root (default: parent of the YAML's directory)")
    ap.add_argument("--check", action="store_true", help="validate only")
    args = ap.parse_args(argv)
    try:
        m = build_model(load_yaml(args.yaml))
    except (SpecError, KeyError, ValueError, TypeError) as e:
        print("regtool: %s: %s" % (args.yaml, e), file=sys.stderr)
        return 2
    if args.check:
        print("regtool: %s OK (%d registers)" % (m["name"], len(m["regs"])))
        return 0
    out = args.outdir or os.path.dirname(os.path.dirname(os.path.abspath(args.yaml)))
    n = m["name"]
    _write(os.path.join(out, "rtl", n + "_regs.v"), gen_rtl(m))
    _write(os.path.join(out, "sw", n + "_regs.h"), gen_header(m))
    _write(os.path.join(out, "docs", n + "_regs.html"), gen_html(m))
    _write(os.path.join(out, "dv", n + "_regs_tb.svh"), gen_tb(m))
    update_datasheet(os.path.join(out, "docs", n + "_datasheet.html"), m)
    return 0


if __name__ == "__main__":
    sys.exit(main())
