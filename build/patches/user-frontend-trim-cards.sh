#!/usr/bin/env bash
# =============================================================================
# user-frontend-trim-cards.sh — 详情页图表区精简与排序；概览区「磁盘」小卡片补全
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打两处增量补丁（用户选定的方案，2026-12-25）：
#   1. 图表区网格（section.grid.md:grid-cols-2.lg:grid-cols-3.server-charts）：
#      - 删掉「磁盘」卡（使用率曲线，组件 ye）和「TCP / UDP」卡（连接数曲线，
#        组件 ve），两者只在此处渲染，组件定义保留不删（死代码，无害）；
#      - 剩余卡片按用户指定顺序重排：CPU → 内存/交换 → 网络 → 显卡（每块一张）
#        → 进程（后两项为编排顺序，用户授权"后面的随便排"）。
#      卡片身份不靠压缩名硬编码：逐个定位 function NAME(){...} 体内必须含各自
#      的特征 token（CPU 卡 __ldLine(、内存卡 "serverDetailChart.mem"、
#      网络卡 __trLine(、进程卡 "serverDetailChart.process"、磁盘卡
#      "serverDetailChart.disk"、TCP/UDP 卡 children:"TCP"）。
#   2. 概览区「磁盘」小卡片原来只显示总容量 H(disk_total)，改为
#      「已用 / 总量 · 百分比」（已用 = state.disk_used，百分比 = 已用/总量，
#      取整，与原磁盘卡头部口径一致）；离线无 state 时退回只显示总容量。
#      分盘下拉（__dkPanel，来自 user-frontend-disk.sh）与 ▾/▸ 指示不变。
#
# 设计（与 user-frontend-load.sh / -transfer.sh 同一套约定）：
#   * 前置：__dkChipLine 未在；__trLine / __ldLine / __dkPanel / __tpPanel /
#     __gmU 与 Oa(n,"gpu_"+e,m,p) 必须都在 —— 排在 vram → disk → temperature →
#     gpu-history → load → transfer 之后叠加；
#   * 网格锚点「gap-3 server-charts",children:[」恰好 1 次；卡片调用按正则顺序
#     匹配，每张卡之间必须是 ","，显卡表达式夹在 CPU 卡与内存卡之间、必须含
#     两个 .map( 与 gpuStat:；网格必须以 "]})]})}" 紧接 ve 卡结束；
#   * 同函数校验（花括号扫描）：网格与磁盘 chip 都必须落在同一个组件函数体内；
#   * 幂等；node --check 失败 exit 7 且原文件不动；mktemp + trap + mv -f。
#   * INS 不含 '''（Python 原始三引号串载体）。
#
# 用法： user-frontend-trim-cards.sh <path-to-index.HASH.js>
#   环境开关 REQUIRE_NODE_CHECK（置为任何非 0 非空值）：要求 PATH 里必须有
#   node，否则拒绝打补丁、以 8 退出。
# 退出码：2 用法/文件不存在；3 缺 python3；4 补丁后 token 校验失败；
#   5 前置补丁标记缺失；7 node --check 语法校验失败（原文件不动）；
#   8 REQUIRE_NODE_CHECK 已置位但环境里没有 node；1 Python FATAL。
# =============================================================================
set -euo pipefail

JS="${1:-}"
if [ -z "$JS" ]; then
    echo "ERROR: usage: $0 <path-to-user-dist-index.js>" >&2
    exit 2
fi
if [ ! -f "$JS" ]; then
    echo "ERROR: JS bundle not found: $JS" >&2
    exit 2
fi

if [ -n "${REQUIRE_NODE_CHECK:-}" ] && [ "${REQUIRE_NODE_CHECK:-}" != "0" ]; then
    if ! command -v node >/dev/null 2>&1; then
        echo "ERROR: REQUIRE_NODE_CHECK is set but node is not in PATH — refusing to patch (exit 8)" >&2
        exit 8
    fi
fi

if grep -qF '__dkChipLine' "$JS"; then
    echo "[user-frontend-trim-cards] already patched, skipping: $JS"
    exit 0
fi

for tok in '__trLine' '__ldLine' '__dkPanel' '__tpPanel' '__gmU' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: prerequisite patch token $tok not present in $JS — run the earlier user-frontend patches first (exit 5)" >&2
        exit 5
    fi
done

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-trim-cards] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.trimcards.XXXXXX")"
NODE_TMP=""
trap 'rm -f "$TMP" "$NODE_TMP"' EXIT

python3 - "$JS" >"$TMP" <<'PYEOF'
import re, sys

src = sys.argv[1]
JS = open(src, encoding="utf-8").read()
orig_len = len(JS)

def die(msg):
    sys.exit("FATAL: " + msg)

def one(pat, name, flags=0):
    ms = list(re.finditer(pat, JS, flags))
    if len(ms) != 1:
        die("anchor %s: expected exactly 1 match, found %d — upstream bundle changed or already patched" % (name, len(ms)))
    return ms[0]

def count_lit(lit, name, expect=1):
    c = JS.count(lit)
    if c != expect:
        die("anchor %s: expected exactly %d occurrence(s), found %d" % (name, expect, c))

# ---- 花括号扫描（与 user-frontend-temperature.sh 逐字一致）--------------------
def _scan_fn_body_end(js, start):
    n = len(js)
    i = start
    depth = 1
    in_tpl = False
    tpl_marks = []
    paren_heads = []
    prev = ""
    RES_CTX = ":r:"
    kw_regex = {"return", "case", "typeof", "instanceof", "in", "of", "new",
                "delete", "void", "throw", "do", "else", "yield", "await"}
    punct_regex = set("(=[,:;!?&|+-*%<>^~{") | {"=>"}
    while i < n:
        c = js[i]
        if in_tpl:
            if c == "\\":
                i += 2
                continue
            if c == "`":
                in_tpl = False
                prev = "`"
                i += 1
                continue
            if c == "$" and js[i + 1:i + 2] == "{":
                tpl_marks.append(depth)
                depth += 1
                in_tpl = False
                prev = "{"
                i += 2
                continue
            i += 1
            continue
        if c in " \t\r\n\f\v":
            i += 1
            continue
        if c == "/" and js[i + 1:i + 2] == "/":
            j = js.find("\n", i)
            i = n if j < 0 else j + 1
            continue
        if c == "/" and js[i + 1:i + 2] == "*":
            j = js.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if c == '"' or c == "'":
            j = i + 1
            while j < n:
                if js[j] == "\\":
                    j += 2
                    continue
                if js[j] == c:
                    break
                j += 1
            if j >= n:
                return -1
            prev = c
            i = j + 1
            continue
        if c == "`":
            in_tpl = True
            i += 1
            continue
        if c == "{":
            depth += 1
            prev = "{"
            i += 1
            continue
        if c == "}":
            depth -= 1
            if tpl_marks and depth == tpl_marks[-1]:
                tpl_marks.pop()
                in_tpl = True
                prev = "}"
                i += 1
                continue
            if depth <= 0:
                return i + 1
            prev = "}"
            i += 1
            continue
        if c == "(":
            paren_heads.append(prev)
            prev = "("
            i += 1
            continue
        if c == ")":
            head = paren_heads.pop() if paren_heads else ""
            prev = RES_CTX if head in ("if", "for", "while", "with") else ")"
            i += 1
            continue
        if c == "/":
            allow_regex = (prev == "" or prev == RES_CTX or prev == "}" or
                           prev in punct_regex or prev in kw_regex)
            if allow_regex:
                j = i + 1
                in_cls = False
                closed = False
                while j < n:
                    ch = js[j]
                    if ch == "\\":
                        j += 2
                        continue
                    if in_cls:
                        if ch == "]":
                            in_cls = False
                    else:
                        if ch == "[":
                            in_cls = True
                        elif ch == "/":
                            closed = True
                            break
                        elif ch == "\n":
                            break
                    j += 1
                if not closed:
                    return -1
                j += 1
                while j < n and js[j].isalpha():
                    j += 1
                prev = "/"
                i = j
                continue
            prev = "/"
            i += 1
            continue
        if c.isalnum() or c == "_" or c == "$":
            j = i + 1
            while j < n and (js[j].isalnum() or js[j] == "_" or js[j] == "$"):
                j += 1
            prev = js[i:j]
            i = j
            continue
        if c == "=" and js[i + 1:i + 2] == ">":
            prev = "=>"
            i += 2
            continue
        prev = c
        i += 1
    return -1

def fn_body_of(name):
    m = re.search(r'function ' + re.escape(name) + r'\(', JS)
    if not m:
        die("component %s: definition not found" % name)
    # 跳过参数里的嵌套括号，找到签名后的第一个 "){"
    k = m.end()
    depth = 1
    while k < len(JS):
        ch = JS[k]
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                break
        k += 1
    if k >= len(JS) or JS[k + 1:k + 2] != "{":
        die("component %s: unexpected signature layout" % name)
    body_start = k + 2
    body_end = _scan_fn_body_end(JS, k + 2)
    if body_end < 0 or body_end <= body_start:
        die("component %s: body end not found" % name)
    return body_start, body_end

def body_text(name):
    s, e = fn_body_of(name)
    return JS[s:e]

# ---- 锚点 G：图表区网格起点 -----------------------------------------------------
GRID_LIT = 'gap-3 server-charts",children:['
count_lit(GRID_LIT, "G (chart grid start)")
g0 = JS.find(GRID_LIT)
pos = g0 + len(GRID_LIT)

card_re = re.compile(r'(\w+)\.jsx\((\w+),\{now:(\w+)\.now,data:(\w+),messageHistory:(\w+),period:(\w+)\}\)')

def card_at(p, label):
    m = card_re.match(JS, p)
    if not m:
        die("chart grid: expected a chart-card call at offset %d (%s) — layout changed" % (p, label))
    return m

def next_card(after, label):
    m = card_re.search(JS, after)
    if not m:
        die("chart grid: no further chart-card call after offset %d (%s)" % (after, label))
    return m

m_cpu = card_at(pos, "first card (CPU)")
if JS[m_cpu.end():m_cpu.end() + 1] != ",":
    die("chart grid: expected ',' right after the first card")
m_mem = next_card(m_cpu.end() + 1, "memory card after GPU expression")
gpu_expr = JS[m_cpu.end() + 1:m_mem.start() - 1]
if JS[m_mem.start() - 1:m_mem.start()] != ",":
    die("chart grid: expected ',' before the memory card")
if gpu_expr.count(".map(") != 2 or "gpuStat:" not in gpu_expr or not gpu_expr.endswith(":null") or len(gpu_expr) > 700:
    die("chart grid: GPU expression between CPU and memory cards looks wrong (%d bytes)" % len(gpu_expr))
if gpu_expr.count("jsx(") != 2:
    die("chart grid: GPU expression must contain exactly 2 jsx( calls, found %d" % gpu_expr.count("jsx("))

seq = [m_cpu, m_mem]
for label in ("disk card", "process card", "network card", "tcp/udp card"):
    prev = seq[-1]
    if JS[prev.end():prev.end() + 1] != ",":
        die("chart grid: expected ',' after %s" % seq[-1].group(2))
    seq.append(next_card(prev.end() + 1, label))
m_mem, m_disk, m_proc, m_net, m_tcp = seq[1], seq[2], seq[3], seq[4], seq[5]
grid_end = m_tcp.end()
if not re.match(r'\]\}\)\]\}\)\}function \w+\(', JS[grid_end:]):
    die("chart grid: expected ']})]})}function <name>(' right after the last card, found %r" % JS[grid_end:grid_end + 18])

names = [m.group(2) for m in seq]
if len(set(names)) != len(names):
    die("chart grid: duplicate component names %r" % names)
if JS.count("jsx(" + names[2] + ",{") != 1 or JS.count("jsx(" + names[5] + ",{") != 1:
    die("chart grid: disk / tcp-udp components are referenced elsewhere — refusing to remove")

identity = {m_cpu: "__ldLine(", m_mem: '"serverDetailChart.mem"', m_disk: '"serverDetailChart.disk"',
            m_proc: '"serverDetailChart.process"', m_net: "__trLine(", m_tcp: 'children:"TCP"'}
for m, tok in identity.items():
    if tok not in body_text(m.group(2)):
        die("chart grid: component %s does not contain %s — card identity check failed" % (m.group(2), tok))

new_children = (JS[m_cpu.start():m_cpu.end()] + "," + JS[m_mem.start():m_mem.end()] + ","
                + JS[m_net.start():m_net.end()] + "," + gpu_expr + "," + JS[m_proc.start():m_proc.end()])

# ---- 锚点 D：概览区「磁盘」小卡片 ------------------------------------------------
m_chip = one(r'(\w+)\.jsx\("span",\{children:(\w+)\((\w+)\)\}\)," ",\1\.jsx\("span",\{className:"text-muted-foreground",children:(\w+)\?"▾":"▸"\}\)',
             "D (overview disk chip)")
m_dst = one(r'boot_time_string:(\w+)\}=(\w+)\((\w+)\.now,(\w+)\),(\w+)=window\.CustomBackgroundImage!==""\?window\.CustomBackgroundImage:void 0;',
            "D (overview destructure)")
J, Hf, wvar, Ovar = m_chip.group(1), m_chip.group(2), m_chip.group(3), m_chip.group(4)
Gf, fvar, srv, zvar = m_dst.group(2), m_dst.group(3), m_dst.group(4), m_dst.group(5)
if not (m_dst.end() <= m_chip.start()):
    die("overview: disk chip appears before the data destructure — layout changed")

# ---- 同函数校验：网格必须落在详情页组件体内，磁盘 chip 与解构必须落在 Ne 体内 ------
def enclosing_fn(p):
    k = JS.rfind("function ", 0, p)
    while k >= 0:
        m = re.match(r'function (\w+)\(', JS[k:])
        if m:
            s, e = fn_body_of(m.group(1))
            if s <= p < e:
                return m.group(1), s, e
        k = JS.rfind("function ", 0, k)
    die("no enclosing function found for offset %d" % p)

fn_grid = enclosing_fn(g0)
fn_chip = enclosing_fn(m_chip.start())
if fn_grid[0] == "Ne":
    die("chart grid unexpectedly lives inside Ne — layout changed")
if fn_chip[0] != "Ne":
    die("expected the overview component to be Ne, found %s" % fn_chip[0])
if not (fn_chip[1] <= m_dst.start() and m_dst.end() <= fn_chip[2]):
    die("overview destructure not inside %s body" % fn_chip[0])
if not (fn_grid[1] <= pos and grid_end <= fn_grid[2]):
    die("chart grid not inside %s body" % fn_grid[0])

chip_new = (J + '.jsx("span",{dangerouslySetInnerHTML:{__html:__dkChipLine(' + srv + ',' + wvar + ')}})'
            + '," ",' + J + '.jsx("span",{className:"text-muted-foreground",children:' + Ovar + '?"▾":"▸"})')
INS = ("const __dkChipLine=function(__srv,__total){"
       "var __u=__srv&&__srv.state?Number(__srv.state.disk_used):NaN,__t=Number(__total);"
       "if(!isFinite(__u)||!isFinite(__t)||__t<=0)return " + Hf + "(__total);"
       "return " + Hf + "(__u)+' / '+" + Hf + "(__t)"
       "+' <span class=\"text-muted-foreground\">\\u00b7 '+(__u/__t*100).toFixed(0)+'%</span>'};")

# ---- 编辑：按原始位置从后往前（chip 在网格之后）-------------------------------
edits = [(m_chip.start(), m_chip.end(), chip_new), (m_dst.end(), m_dst.end(), INS), (pos, grid_end, new_children)]
edits.sort(key=lambda e: e[0], reverse=True)
for a, b, txt in edits:
    JS = JS[:a] + txt + JS[b:]

must_have = ['__dkChipLine', 'state.disk_used', 'text-muted-foreground">\\u00b7 ',
             'gap-3 server-charts",children:[', '__ldLine', '__trLine', '__dkPanel', '__tpPanel',
             '__gmU', 'Oa(n,"gpu_"+e,m,p)', '"serverDetailChart.mem"', '"serverDetailChart.process"',
             'gpuStat:', '__dkO?"▾":"▸"',
             '__dkChipLine(' + srv + ',' + wvar + ')}})," ",' + J + '.jsx("span",{className:"text-muted-foreground"']
missing = [t for t in must_have if t not in JS]
if missing:
    die("post-patch verification failed, missing tokens: %r" % (missing,))
if "),," in JS[m_chip.start():m_chip.start() + 400]:
    die("post-patch: double comma inside the disk chip children")
for t in ('jsx(' + names[2] + ',{', 'jsx(' + names[5] + ',{'):
    if t in JS:
        die("post-patch: removed card %r still referenced" % t)
if JS.count(GRID_LIT) != 1 or JS.count("__dkChipLine(") != 1 or JS.count("__dkChipLine=function(") != 1:
    die("post-patch: grid anchor / __dkChipLine count unexpected")
# 新顺序自检：网格内卡片组件出现顺序
seg = JS[pos:pos + len(new_children)]
order = [m.group(2) for m in card_re.finditer(seg)]
if order != [names[0], names[1], names[4], names[3]]:
    die("post-patch: card order unexpected %r (expected CPU, MEM, NET, GPU-expr, PROCESS)" % order)

sys.stdout.write(JS)
sys.stderr.write("[user-frontend-trim-cards] 3 edits applied (grid reorder+trim, disk chip line, helper), %d bytes; "
                 "cards: cpu=%s mem=%s net=%s gpu-expr(%d bytes) proc=%s; removed disk=%s tcp/udp=%s; fn=%s\n"
                 % (len(JS) - orig_len, names[0], names[1], names[4], len(gpu_expr), names[3], names[2], names[5], fn_grid[0]))
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-trim-cards.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-trim-cards] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '__dkChipLine' 'state.disk_used' 'gap-3 server-charts",children:[' '__ldLine' '__trLine' '__dkPanel' '__tpPanel' '__gmU' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done

echo "[user-frontend-trim-cards] OK — patched ($(wc -c <"$JS") bytes): $JS"
