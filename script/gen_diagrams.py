#!/usr/bin/env python3
"""Generates the inline SVG drawings used on the overview and pitch pages.

Look: an engineering drawing (ink outlines, light grey extruded blocks, numbered balloons, three hues
that always mean the same thing). Borrowed from the Inkworks skill's drafting-sheet style, drawn as
plain SVG so the page stays one self-contained document.

  blue  = crypto you already hold
  green = digital tokens on Avalanche
  ochre = real things in Pakistan (cash, bills, shares, metal)

Usage: python3 script/gen_diagrams.py  -> prints a JSON object {name: svg}. Nothing is written to disk.
Styling lives in site/assets/kerb.css under the .kdraw block (classes d-*).
"""
import json
import math


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;")


def text(x, y, s, cls, anchor="middle"):
    return f'<text x="{x}" y="{y}" text-anchor="{anchor}" class="{cls}">{esc(s)}</text>'


def block(x, y, w, h, d, hue, title, sub=None, data_p="", extra=""):
    dy = round(d * 0.55, 1)
    g = [f'<g class="d-part" data-p="{data_p}">']
    g.append(f'<polygon class="d-top" points="{x},{y} {x + d},{y - dy} {x + w + d},{y - dy} {x + w},{y}"/>')
    g.append(f'<polygon class="d-side" points="{x + w},{y} {x + w + d},{y - dy} {x + w + d},{y + h - dy} {x + w},{y + h}"/>')
    g.append(f'<rect class="d-front" x="{x}" y="{y}" width="{w}" height="{h}"/>')
    g.append(f'<rect class="d-stripe d-{hue}" x="{x}" y="{y}" width="{w}" height="6"/>')
    g.append(f'<rect class="d-outline" x="{x}" y="{y}" width="{w}" height="{h}"/>')
    cy = y + h / 2 + 4
    if sub:
        g.append(text(x + w / 2, cy - 3, title, "d-title"))
        if isinstance(sub, str):
            sub = [sub]
        for i, s in enumerate(sub):
            g.append(text(x + w / 2, cy + 15 + i * 14, s, "d-sub"))
    else:
        g.append(text(x + w / 2, cy, title, "d-title"))
    g.append(extra)
    g.append("</g>")
    return "".join(g)


def balloon(x, y, n):
    return (f'<g class="d-balloon" data-n="{n}" transform="translate({x} {y})">'
            f'<circle r="11"/><text y="4" text-anchor="middle">{n}</text></g>')


def pill(cx, cy, s="1 : 1"):
    return (f'<g class="d-pill"><rect x="{cx - 22}" y="{cy - 9}" width="44" height="18" rx="9"/>'
            f'{text(cx, cy + 4, s, "d-mono")}</g>')


def line(d, flow=False, head=True, cls=""):
    c = "d-line" + (" d-flow" if flow else "") + (" " + cls if cls else "")
    m = ' marker-end="url(#{ID})"' if head else ""
    return f'<path class="{c}" d="{d}"{m}/>'


def coin(cx, cy, data_p):
    return (f'<g class="d-part" data-p="{data_p}">'
            f'<ellipse class="d-coin-edge" cx="{cx}" cy="{cy + 10}" rx="28" ry="11"/>'
            f'<rect class="d-coin-edge" x="{cx - 28}" y="{cy}" width="56" height="10"/>'
            f'<ellipse class="d-coin-edge" cx="{cx}" cy="{cy + 10}" rx="28" ry="11"/>'
            f'<ellipse class="d-coin" cx="{cx}" cy="{cy}" rx="28" ry="11"/>'
            f'{text(cx, cy + 4, "kPKR", "d-coin-t")}</g>')


def defs(i):
    return (f'<defs><marker id="d-arr-{i}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" '
            f'orient="auto"><path class="d-head" d="M1 1.5L8.5 5L1 8.5z"/></marker></defs>')


def legend(x, y):
    items = [("blue", "Your crypto"), ("green", "Digital, on Avalanche"), ("ochre", "Real, in Pakistan")]
    out, cx = [], x
    for hue, label in items:
        out.append(f'<rect class="d-swatch d-{hue}" x="{cx}" y="{y - 8}" width="16" height="10" rx="2"/>')
        out.append(text(cx + 22, y + 1, label, "d-mono", "start"))
        cx += 22 + len(label) * 6.6 + 22
    return "".join(out)


def legend_v(x, y):
    items = [("blue", "Your crypto"), ("green", "Digital, on Avalanche"), ("ochre", "Real, in Pakistan")]
    out = []
    for k, (hue, label) in enumerate(items):
        yy = y + k * 20
        out.append(f'<rect class="d-swatch d-{hue}" x="{x}" y="{yy - 8}" width="16" height="10" rx="2"/>')
        out.append(text(x + 24, yy + 1, label, "d-mono", "start"))
    return "".join(out)


def machine_wide():
    W, H = 960, 470
    i = "w"
    s = [f'<svg class="kdraw__svg kdraw__svg--wide" viewBox="0 0 {W} {H}" aria-hidden="true" focusable="false">', defs(i)]
    d = 20
    # boundary between Avalanche and Pakistan
    s.append(f'<line class="d-bound" x1="20" y1="250" x2="{W - 20}" y2="250"/>')
    s.append(text(20, 243, "On Avalanche", "d-mono", "start"))
    s.append(text(20, 268, "In Pakistan", "d-mono", "start"))
    # top row
    s.append(block(20, 120, 120, 92, d, "blue", "Your wallet", ["USDT, AVAX"], "1"))
    s.append(block(196, 120, 176, 92, d, "green", "Kerb", ["Desk, pools,", "hourly auction"], "2"))
    s.append(block(456, 120, 112, 92, d, "green", "Lend", ["earn fees"], "4"))
    s.append(block(632, 120, 112, 92, d, "green", "Stocks", ["Pakistani shares"], "5"))
    s.append(block(808, 120, 112, 92, d, "green", "Metals", ["gold, silver"], "6"))
    # swap arrow
    s.append('<g class="d-part" data-p="1 2">' + line("M166 166H192", True).replace("{ID}", f"d-arr-{i}") + text(179, 152, "swap", "d-mono") + "</g>")
    # coin and rail
    s.append('<g class="d-part" data-p="2 3">' + line("M284 110V80", True).replace("{ID}", f"d-arr-{i}") + text(300, 100, "mints", "d-label", "start") + "</g>")
    s.append(coin(284, 54, "3"))
    rail = "M316 62H864 M512 62V104 M688 62V104 M864 62V104"
    s.append(f'<g class="d-part" data-p="3 4 5 6"><path class="d-line d-flow" d="M316 62H864"/>'
             + "".join(line(f"M{x} 62V103", True).replace("{ID}", f"d-arr-{i}") for x in (512, 688, 864))
             + text(444, 50, "kPKR moves out along here", "d-mono", "start") + "</g>")
    # slab
    sx, sy, sw, sh, sd = 196, 330, 724, 48, 20
    dy = round(sd * 0.55, 1)
    s.append('<g class="d-part" data-p="7">')
    s.append(f'<polygon class="d-top" points="{sx},{sy} {sx + sd},{sy - dy} {sx + sw + sd},{sy - dy} {sx + sw},{sy}"/>')
    s.append(f'<polygon class="d-side" points="{sx + sw},{sy} {sx + sw + sd},{sy - dy} {sx + sw + sd},{sy + sh - dy} {sx + sw},{sy + sh}"/>')
    s.append(f'<rect class="d-front" x="{sx}" y="{sy}" width="{sw}" height="{sh}"/>')
    s.append(f'<rect class="d-stripe d-ochre" x="{sx}" y="{sy}" width="{sw}" height="6"/>')
    s.append(f'<rect class="d-outline" x="{sx}" y="{sy}" width="{sw}" height="{sh}"/>')
    for x in (596, 772):
        s.append(f'<line class="d-div" x1="{x}" y1="{sy}" x2="{x}" y2="{sy + sh}"/>')
    segs = [(396, "Cash and T-bills", "bank cash, government bills"), (684, "PSX shares", "held by a custodian"), (846, "Gold and silver", "held in a vault")]
    for cx, t1, t2 in segs:
        s.append(text(cx, sy + 26, t1, "d-title"))
        s.append(text(cx, sy + 41, t2, "d-sub"))
    s.append("</g>")
    # 1:1 connectors
    s.append('<g class="d-part" data-p="7">')
    for x in (284, 512, 688, 864):
        s.append(f'<line class="d-tie" x1="{x}" y1="216" x2="{x}" y2="320"/>')
        s.append(pill(x, 286))
    s.append("</g>")
    # balloons
    for n, (bx, by) in {1: (20, 112), 2: (196, 112), 3: (330, 44), 4: (456, 112), 5: (632, 112), 6: (808, 112), 7: (196, 322)}.items():
        s.append(balloon(bx, by, n))
    s.append(legend(20, 440))
    s.append("</svg>")
    return "".join(s)


def machine_tall():
    W, H = 360, 650
    i = "t"
    s = [f'<svg class="kdraw__svg kdraw__svg--tall" viewBox="0 0 {W} {H}" aria-hidden="true" focusable="false">', defs(i)]
    d = 16
    s.append(f'<line class="d-bound" x1="14" y1="452" x2="{W - 14}" y2="452"/>')
    s.append(text(72, 445, "On Avalanche", "d-mono", "start"))
    s.append(text(72, 470, "In Pakistan", "d-mono", "start"))
    s.append(block(110, 28, 130, 70, d, "blue", "Your wallet", ["USDT, AVAX"], "1"))
    s.append('<g class="d-part" data-p="1 2">' + line("M175 108V150", True).replace("{ID}", f"d-arr-{i}") + text(206, 134, "swap", "d-mono", "start") + "</g>")
    s.append(block(60, 168, 220, 76, d, "green", "Kerb", ["Desk, pools, hourly auction"], "2"))
    s.append(coin(236, 122, "3"))
    # bus to outputs
    s.append('<g class="d-part" data-p="3 4 5 6"><path class="d-line d-flow" d="M175 262V280M60 280H288"/>'
             + "".join(line(f"M{x} 280V306", True).replace("{ID}", f"d-arr-{i}") for x in (60, 174, 288))
             + "</g>")
    s.append(block(16, 322, 88, 70, 14, "green", "Lend", ["earn fees"], "4"))
    s.append(block(130, 322, 88, 70, 14, "green", "Stocks", ["Pakistani"], "5"))
    s.append(block(244, 322, 88, 70, 14, "green", "Metals", ["gold, silver"], "6"))
    # slab
    sx, sy, sw, sh, sd = 14, 492, 320, 56, 14
    dy = round(sd * 0.55, 1)
    s.append('<g class="d-part" data-p="7">')
    s.append(f'<polygon class="d-top" points="{sx},{sy} {sx + sd},{sy - dy} {sx + sw + sd},{sy - dy} {sx + sw},{sy}"/>')
    s.append(f'<polygon class="d-side" points="{sx + sw},{sy} {sx + sw + sd},{sy - dy} {sx + sw + sd},{sy + sh - dy} {sx + sw},{sy + sh}"/>')
    s.append(f'<rect class="d-front" x="{sx}" y="{sy}" width="{sw}" height="{sh}"/>')
    s.append(f'<rect class="d-stripe d-ochre" x="{sx}" y="{sy}" width="{sw}" height="6"/>')
    s.append(f'<rect class="d-outline" x="{sx}" y="{sy}" width="{sw}" height="{sh}"/>')
    for x in (126, 238):
        s.append(f'<line class="d-div" x1="{x}" y1="{sy}" x2="{x}" y2="{sy + sh}"/>')
    for cx, t1, t2 in [(70, "Cash, T-bills", "in the bank"), (182, "PSX shares", "in custody"), (286, "Gold, silver", "in a vault")]:
        s.append(text(cx, sy + 30, t1, "d-title"))
        s.append(text(cx, sy + 46, t2, "d-sub"))
    for x in (60, 174, 288):
        s.append(f'<line class="d-tie" x1="{x}" y1="398" x2="{x}" y2="484"/>')
    for x in (60, 174, 288):
        s.append(pill(x, 428))
    s.append("</g>")
    for n, (bx, by) in {1: (110, 20), 2: (60, 160), 3: (284, 112), 4: (16, 314), 5: (130, 314), 6: (244, 314), 7: (14, 484)}.items():
        s.append(balloon(bx, by, n))
    s.append(legend_v(14, 598))
    s.append("</svg>")
    return "".join(s)


# ---------- journey route -------------------------------------------------------------------------
def bez(p0, p1, p2, p3, t):
    mt = 1 - t
    return (mt ** 3 * p0[0] + 3 * mt * mt * t * p1[0] + 3 * mt * t * t * p2[0] + t ** 3 * p3[0],
            mt ** 3 * p0[1] + 3 * mt * mt * t * p1[1] + 3 * mt * t * t * p2[1] + t ** 3 * p3[1])


def route(points, W, H, vertical):
    """points: list of 5 station anchors; builds a smooth path through them with S-curves."""
    d = f"M{points[0][0]} {points[0][1]}"
    segs = []
    for a, b in zip(points, points[1:]):
        if vertical:
            my = (a[1] + b[1]) / 2
            c1, c2 = (a[0], my), (b[0], my)
        else:
            mx = (a[0] + b[0]) / 2
            c1, c2 = (mx, a[1]), (mx, b[1])
        segs.append((a, c1, c2, b))
        d += f" C{c1[0]} {c1[1]} {c2[0]} {c2[1]} {b[0]} {b[1]}"
    return d


def journey(vertical):
    if vertical:
        W, H = 320, 360
        pts = [(60, 36), (250, 110), (60, 184), (250, 258), (60, 330)]
    else:
        W, H = 1000, 230
        pts = [(100, 150), (300, 70), (500, 160), (700, 70), (900, 150)]
    d = route(pts, W, H, vertical)
    cls = "kjourney__svg kjourney__svg--tall" if vertical else "kjourney__svg kjourney__svg--wide"
    s = [f'<svg class="{cls}" viewBox="0 0 {W} {H}" aria-hidden="true" focusable="false">']
    s.append(f'<path class="j-ghost" d="{d}"/>')
    s.append(f'<path class="j-path" pathLength="1" d="{d}"/>')
    s.append('<g class="j-rider"><circle r="12" class="j-halo"/><circle r="5" class="j-dot"/></g>')
    for n, (x, y) in enumerate(pts, 1):
        s.append(f'<g class="j-node" data-n="{n}" transform="translate({x} {y})"><circle r="24"/><text y="7" text-anchor="middle">{n}</text></g>')
    s.append("</svg>")
    return "".join(s)


# ---------- layered architecture (pitch page) ------------------------------------------------------
def layers():
    W, H = 960, 400
    s = [f'<svg class="kdraw__svg kdraw__svg--wide" viewBox="0 0 {W} {H}" aria-hidden="true" focusable="false">']
    rows = [
        (20, "blue", "Who uses it", ["Freelancers", "Crypto traders", "Pakistanis abroad", "Lenders"]),
        (118, "green", "What they touch", ["Swap desk", "Hourly auction", "Open pools", "Lend and advance", "Stock tracker"]),
        (216, "green", "Tokens and rules", ["kPKR (capped by attested reserve)", "Stock and metal tokens", "Oracles with limits"]),
        (314, "ochre", "Real world", ["Cash and T-bills", "Shares at a custodian", "Metal in a vault", "Licensed partners"]),
    ]
    for y, hue, title, items in rows:
        s.append(f'<rect class="d-front" x="20" y="{y}" width="920" height="78" rx="6"/>')
        s.append(f'<rect class="d-stripe d-{hue}" x="20" y="{y}" width="8" height="78"/>')
        s.append(f'<rect class="d-outline" x="20" y="{y}" width="920" height="78" rx="6"/>')
        s.append(text(44, y + 30, title, "d-title", "start"))
        n = len(items)
        cw = (920 - 220) / n
        for k, it in enumerate(items):
            x = 220 + k * cw
            s.append(f'<rect class="d-chip" x="{x + 6}" y="{y + 16}" width="{cw - 12}" height="46" rx="6"/>')
            s.append(text(x + cw / 2, y + 44, it, "d-sub"))
    s.append("</svg>")
    return "".join(s)



def flow(row_y, items, hues, w=196, h=66, gap=44, x0=20, head_id="f"):
    """A row of blocks joined by flowing arrows."""
    out = []
    x = x0
    for k, (t, sub) in enumerate(items):
        out.append(block(x, row_y, w, h, 14, hues[k], t, sub))
        if k < len(items) - 1:
            out.append(line(f"M{x + w + 18} {row_y + h / 2}H{x + w + gap - 1}", True).replace("{ID}", f"d-arr-{head_id}"))
        x += w + gap
    return "".join(out)


def redeem_flow():
    W, H = 960, 330
    s = [f'<svg class="kdraw__svg kdraw__svg--wide" viewBox="0 0 {W} {H}" aria-hidden="true" focusable="false">', defs("f")]
    s.append(text(20, 30, "Mint: PKR in, kPKR out", "d-mono", "start"))
    s.append(flow(52, [("Customer sends", "PKR through a bank"), ("Custodian bank", "holds the PKR"),
                       ("Reserve confirmed", "by an independent party"), ("kPKR is minted", "into the wallet")],
                  ["ochre", "ochre", "green", "green"]))
    s.append(text(20, 178, "Redeem: kPKR in, PKR out", "d-mono", "start"))
    s.append(flow(200, [("Customer sends", "kPKR to the desk"), ("kPKR is burned", "supply goes down"),
                        ("Custodian releases", "the same PKR"), ("PKR reaches", "their own bank")],
                  ["blue", "green", "ochre", "ochre"]))
    s.append(legend(20, 316))
    s.append("</svg>")
    return "".join(s)


def reserve_ladder():
    W, H = 960, 250
    s = [f'<svg class="kdraw__svg kdraw__svg--wide" viewBox="0 0 {W} {H}" aria-hidden="true" focusable="false">']
    s.append(text(20, 26, "Proposed starting policy for the PKR reserve (set by rule, not a live figure)", "d-mono", "start"))
    segs = [(25, "Cash and overnight", "same day", "ochre"), (45, "T-bills, 1 month or less", "within a week", "ochre"),
            (20, "T-bills, 1 to 6 months", "within a month", "ochre"), (10, "Buffer", "extra cushion", "green")]
    x, y, hh, total = 20, 52, 84, 920
    for pct, t1, t2, hue in segs:
        w = total * pct / 100
        s.append(f'<rect class="d-front" x="{x}" y="{y}" width="{w}" height="{hh}"/>')
        s.append(f'<rect class="d-stripe d-{hue}" x="{x}" y="{y}" width="{w}" height="6"/>')
        s.append(f'<rect class="d-outline" x="{x}" y="{y}" width="{w}" height="{hh}"/>')
        s.append(text(x + w / 2, y + 40, f"{pct}%", "d-big"))
        s.append(text(x + w / 2, y + 62, t1, "d-sub"))
        x += w
    s.append(text(20, 168, "Time to turn into PKR for a redemption", "d-mono", "start"))
    x = 20
    for pct, t1, t2, hue in segs:
        w = total * pct / 100
        s.append(f'<line class="d-bound" x1="{x + 2}" y1="184" x2="{x + w - 2}" y2="184"/>')
        s.append(text(x + w / 2, 208, t2, "d-sub"))
        x += w
    s.append("</svg>")
    return "".join(s)


def inject(root):
    import re, pathlib
    d = {"machine_wide": machine_wide(), "machine_tall": machine_tall(), "journey_wide": journey(False),
         "journey_tall": journey(True), "layers": layers(), "redeem_flow": redeem_flow(), "reserve_ladder": reserve_ladder()}
    n = 0
    for f in pathlib.Path(root).glob("*.html"):
        t = f.read_text()
        def sub(m):
            return f"<!--svg:{m.group(1)}-->{d[m.group(1)]}<!--/svg-->"
        t2 = re.sub(r"<!--svg:([a-z_]+)-->.*?<!--/svg-->", sub, t, flags=re.S)
        if t2 != t:
            f.write_text(t2); n += 1
    return n


if __name__ == "__main__":
    import sys
    if len(sys.argv) > 2 and sys.argv[1] == "--inject":
        print("injected into", inject(sys.argv[2]), "files")
    else:
        print(json.dumps({"machine_wide": machine_wide(), "machine_tall": machine_tall(), "journey_wide": journey(False),
                          "journey_tall": journey(True), "layers": layers(), "redeem_flow": redeem_flow(),
                          "reserve_ladder": reserve_ladder()}))
