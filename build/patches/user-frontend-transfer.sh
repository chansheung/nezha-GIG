#!/usr/bin/env bash
# =============================================================================
# user-frontend-transfer.sh — 详情页「网络」卡头部加累计上传 / 下载，删概览区上传 / 下载小卡片
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打三处增量补丁（用户选定的方案，2026-12-25）：
#   1. 网络图表卡 we({now,data,messageHistory,period}) 头部：左侧两列「上传 / 下载
#      标签 + 彩点 + 实时速度」原样保留，外层容器由 jsx 改为 jsxs、children 变数组，
#      追加 <div class="trnl-w" dangerouslySetInnerHTML={{__html: __trLine(data)}} />：
#        ↑  10.51 T
#        ↓   1.7 T
#      - 两层各司其职：外层 .trnl-w 只做 flex 右推（margin-left:auto），内层
#        .trnl（__trLine 生成）才是 CSS grid；两层不可同名 —— 曾因同名嵌套导致
#        外层被当成只有 1 个子项的 3 列网格、宽度塌成 20px、内容溢出卡片；
#      - CSS grid 三列：图标列 12px（左对齐）、数值列右对齐、单位列左对齐且同宽
#        —— 两行的箭头对齐、单位对齐；行高 16px × 2 = 32px，与左侧两列等高，
#        头部总高不变，曲线起点与同排卡片对齐；
#      - 数值 = net_out_transfer / net_in_transfer（探针上报的累计字节数），
#        1024 进制、最多两位小数、去尾零（与上游 H() 口径一致），单位只取首字母
#        B / K / M / G / T / P / E / Z / Y（用户要求：单位直接用 M、G、T）；
#      - 图标为 lucide arrow-up / arrow-down 的 10px 内联 SVG（与页面图标同形），
#        图标与单位 text-muted-foreground，数值正文色 11px/500 tabular-nums；
#      - hover title「累计上传 / 下载流量（探针上报，1024 进制）」，不加「累计」字样。
#   2. ServerDetailOverview（Ne）第三行整段删除（原 Load 小卡片已由
#      user-frontend-load.sh 删除，本行只剩上传 / 下载两个 chip，删后该行不再渲染）。
#   3. 辅助函数 __trCSS / __trFmt / __trLine 以独立 const 语句插在 we 签名的
#      useState 链之后（无 hooks；样式表首次调用时挂到 document.head 一次）。
#
# 设计（与 user-frontend-load.sh 同一套约定）：
#   * 前置：__ldLine / __gmU / __dkPanel / __tpPanel 与 Oa(n,"gpu_"+e,m,p) 必须都在
#     —— 本补丁排在 vram → disk → temperature → gpu-history → load 之后叠加；
#   * 锚点各断言「恰好匹配 1 次」；网络卡头部用「起点 + 其后第一个图表容器」两段
#     锚点定位，中间必须含 download 标签各 1 次且不含图表容器；
#   * 同函数校验：头部锚点必须落在 we 体内、概览行锚点必须落在 Ne 体内（花括号扫描）；
#   * 三处编辑按原始 span 从后往前应用；幂等（__trLine 已在则跳过）；node --check
#     失败 exit 7 且原文件不动；同目录 mktemp + trap + mv -f 原子写回。
#   * INS 不用模板字符串、不含 '''（Python 原始三引号串载体）。
#
# 用法： user-frontend-transfer.sh <path-to-index.HASH.js>
#   环境开关 REQUIRE_NODE_CHECK（置为任何非 0 非空值）：要求 PATH 里必须有
#   node，否则拒绝打补丁、以 8 退出；node 校验通过时输出
#   “[user-frontend-transfer] node --check OK (node vX.Y.Z)”。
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

if grep -qF '__trLine' "$JS"; then
    echo "[user-frontend-transfer] already patched, skipping: $JS"
    exit 0
fi

for tok in '__ldLine' '__gmU' '__dkPanel' '__tpPanel' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: prerequisite patch token $tok not present in $JS — run the earlier user-frontend patches first (exit 5)" >&2
        exit 5
    fi
done

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-transfer] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.transfer.XXXXXX")"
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

# 锚点 S：网络图表卡组件签名（到 useState("realtime"); 为止，辅助函数插在其后）
pat_we = (r'function (\w+)\(\{now:(\w+),data:(\w+),messageHistory:(\w+),period:(\w+)\}\)\{'
          r'const\{t:(\w+)\}=(\w+)\(\),\[(\w+),(\w+)\]=(\w+)\.useState\(\[\]\),(\w+)=(\w+)\.useRef\(!1\),'
          r'\[(\w+),(\w+)\]=(\w+)\.useState\(!1\),(\w+)=window\.CustomBackgroundImage!==""\?window\.CustomBackgroundImage:void 0,'
          r'\{up:(\w+),down:(\w+)\}=G\(\2,\3\),\[(\w+),(\w+)\]=(\w+)\.useState\(\[\]\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\),'
          r'\[(\w+),(\w+)\]=(\w+)\.useState\("realtime"\);')
# 锚点 H：网络卡头部起点（标题两列的第一列）
pat_hdr = (r'(\w+)\.jsx\("div",\{className:"flex items-center",children:\1\.jsxs\("section",\{className:"flex items-center gap-4",children:'
           r'\[\1\.jsxs\("div",\{className:"flex flex-col w-20",children:\[\1\.jsx\("p",\{className:"text-xs text-muted-foreground",children:(\w+)\("serverDetailChart\.upload"\)\}\),')
# 锚点 N：ServerDetailOverview 组件签名（与 disk / temperature / load 补丁一致）
pat_ne = (r'function (\w+)\(\{server_id:(\w+)\}\)\{const\{t:(\w+)\}=(\w+)\(\),'
          r'(\w+)=(\w+)\(\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\);')
# 概览区第三行：从行起点到其后第一个 ":null]})"
row_start_lit = 'a.jsxs("section",{className:"flex flex-wrap gap-2 mt-1",children:['
row_first_lit = '?a.jsx('

mS = one(pat_we, "S (network card signature)")
mH = one(pat_hdr, "H (network card header)")
mN = one(pat_ne, "N (ServerDetailOverview signature)")
J, E = mH.group(1), mS.group(3)
FN_WE, FN_NE = mS.group(1), mN.group(1)

# 头部终点：起点之后第一个 ",<jsx>(<容器>,{config:"
m_end = re.compile(r',(\w+)\.jsx\((\w+),\{config:').search(JS, mH.end())
if not m_end:
    die("network card header: chart container not found after header start")
head_mid = JS[mH.end():m_end.start()]
if not head_mid.endswith("})"):
    die("network card header: span does not end with the outer div closer '})'")
if head_mid.count('("serverDetailChart.download")') != 1 or head_mid.count('bg-[hsl(var(--chart-4))]') != 1:
    die("network card header: download column not found exactly once inside the span")
if len(head_mid) > 2500:
    die("network card header: span implausibly long (%d bytes) — likely ran past the header" % len(head_mid))
if not (mS.start() < mH.start() < m_end.end()):
    die("layout changed: header not after the network card signature")

# 概览区第三行
starts = [m.start() for m in re.finditer(re.escape(row_start_lit) + r'(\w+)' + re.escape(row_first_lit), JS)]
if len(starts) != 1:
    die("overview transfer row: expected exactly 1 start anchor, found %d" % len(starts))
rs = starts[0]
if rs < 1 or JS[rs - 1] != ",":
    die("overview transfer row: char before the row is %r, expected ','" % JS[rs - 1])
re_end = JS.find(":null]})", rs)
if re_end < 0:
    die("overview transfer row: end anchor ':null]})' not found")
re_end += len(":null]})")
row_txt = JS[rs - 1:re_end]
if row_txt.count('("serverDetail.upload")') != 1 or row_txt.count('("serverDetail.download")') != 1 \
        or row_txt.count('("serverDetail.unknown")') != 2 or row_txt.count('flex flex-wrap') != 1:
    die("overview transfer row: span content unexpected (upload/download/unknown counts mismatch)")
if len(row_txt) > 1500:
    die("overview transfer row: span implausibly long (%d bytes)" % len(row_txt))
if not (mN.start() < rs):
    die("overview transfer row appears before the ServerDetailOverview signature (layout changed)")

# ---- 同函数校验（与 user-frontend-temperature.sh 逐字一致）--------------------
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

def fn_body(m, label, inner_start, inner_end):
    m_open = m.group(0).find("}){")
    if m_open < 0:
        die("%s: function body open brace not located in signature match" % label)
    body_start = m.start() + m_open + 3
    body_end = _scan_fn_body_end(JS, m.end())
    if body_end < 0:
        die("%s: function body end not found by brace scan" % label)
    if not (body_start <= inner_start and inner_end <= body_end):
        die("%s: anchor span %d..%d not inside function body %d..%d — refusing to patch"
            % (label, inner_start, inner_end, body_start, body_end))
    if body_end - body_start > 2 * 1024 * 1024:
        die("%s: function body implausibly long (%d bytes)" % (label, body_end - body_start))
    k = body_end
    while k < len(JS) and JS[k] in " \t\r\n":
        k += 1
    if k < len(JS) and JS[k] in ".(":
        die("%s: token %r right after function body — brace scan likely misaligned" % (label, JS[k]))
    return body_start, body_end

we_body = fn_body(mS, "we (" + FN_WE + ")", mH.start(), m_end.end())
ne_body = fn_body(mN, "Ne (" + FN_NE + ")", rs - 1, re_end)

# ---- 插入体：独立 const 语句（无 hooks）----------------------------------------
INS = r'''const __trCSS='.trnl-w{margin-left:auto;flex:none}'
+'.trnl{display:grid;grid-template-columns:12px auto auto;column-gap:4px;align-items:center;font-size:11px;line-height:16px;font-weight:500;font-variant-numeric:tabular-nums;white-space:nowrap;color:hsl(var(--foreground))}'
+'.trnl-i{display:block;width:10px;height:10px;color:hsl(var(--muted-foreground))}'
+'.trnl-v{text-align:right}'
+'.trnl-u{text-align:left;min-width:1ch;color:hsl(var(--muted-foreground))}',
__trFmt=function(__b){__b=Number(__b);if(!isFinite(__b)||__b<=0)return["0","B"];
var __u=["B","K","M","G","T","P","E","Z","Y"],__i=0;
while(__b>=1024&&__i<__u.length-1){__b/=1024;__i++}
return[parseFloat(__b.toFixed(2)),__u[__i]]},
__trLine=function(__e){
var __s=__e&&__e.state||{},__st;
if(!document.getElementById("trnl-style")){
__st=document.createElement("style");__st.id="trnl-style";__st.textContent=__trCSS;document.head.appendChild(__st)}
var __a=__trFmt(__s.net_out_transfer),__b=__trFmt(__s.net_in_transfer);
var __up='<svg class="trnl-i" width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="m5 12 7-7 7 7"/><path d="M12 19V5"/></svg>';
var __dn='<svg class="trnl-i" width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M19 12l-7 7-7-7"/><path d="M12 5v14"/></svg>';
return '<div class="trnl" title="累计上传 / 下载流量（探针上报，1024 进制）">'+__up+'<span class="trnl-v">'+__a[0]+'</span><span class="trnl-u">'+__a[1]+'</span>'+__dn+'<span class="trnl-v">'+__b[0]+'</span><span class="trnl-u">'+__b[1]+'</span></div>'};
'''

# 头部：jsx("div",{children: section}) → jsxs("div",{children:[section, totals]})
head_new = (J + '.jsxs("div",{className:"flex items-center",children:['
            + J + '.jsxs("section",{className:"flex items-center gap-4",children:['
            + J + '.jsxs("div",{className:"flex flex-col w-20",children:['
            + J + '.jsx("p",{className:"text-xs text-muted-foreground",children:' + mH.group(2) + '("serverDetailChart.upload")}),')
head_tail = (',%s.jsx("div",{className:"trnl-w",dangerouslySetInnerHTML:{__html:__trLine(%s)}})]})' % (J, E))

# ---- 三处编辑：按原始 span 从后往前应用（行 > 头部 > 签名后插入）------------------
edits = [(rs - 1, re_end, ''), (mH.start(), m_end.start(), head_new + head_mid[:-2] + head_tail),
         (mS.end(), mS.end(), INS)]
edits.sort(key=lambda e: e[0], reverse=True)
for a, b, txt in edits:
    JS = JS[:a] + txt + JS[b:]

if len(list(re.finditer(pat_ne, JS))) != 1 or len(list(re.finditer(pat_we, JS))) != 1:
    die("signature anchor lost after edits (unexpected overlap?)")

must_have = ['__trLine', '__trFmt', '__trCSS', 'trnl-style', 'trnl-w{margin-left:auto', 'className:"trnl-w"', 'trnl-i', 'trnl-v', 'trnl-u',
             'grid-template-columns:12px auto auto', '累计上传 / 下载流量',
             '("serverDetailChart.upload")', '("serverDetailChart.download")', 'bg-[hsl(var(--chart-4))]',
             '__ldLine', '__tpPanel', '__dkPanel', '__gmU', 'Oa(n,"gpu_"+e,m,p)']
missing = [t for t in must_have if t not in JS]
if missing:
    die("post-patch verification failed, missing tokens: %r" % (missing,))
for t in ('("serverDetail.upload")', '("serverDetail.download")', '("serverDetail.unknown")'):
    if t in JS:
        die("post-patch: overview transfer chip token %r still present" % t)
if JS.count('__trLine(') != 1:
    die("post-patch: expected exactly 1 __trLine( call, found %d" % JS.count('__trLine('))

sys.stdout.write(JS)
sys.stderr.write("[user-frontend-transfer] 3 edits applied (header wrap + totals, overview row removed, helpers), %d bytes; "
                 "jsx=%s data=%s we=%s fn_span=%d..%d ne=%s fn_span=%d..%d\n"
                 % (len(JS) - orig_len, J, E, FN_WE, we_body[0], we_body[1], FN_NE, ne_body[0], ne_body[1]))
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-transfer.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-transfer] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '__trLine' '__trFmt' 'trnl-w{margin-left:auto' 'grid-template-columns:12px auto auto' '__ldLine' '__tpPanel' '__dkPanel' '__gmU' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done
if grep -qF -- '("serverDetail.upload")' "$JS"; then
    echo "ERROR: post-patch check failed: overview upload chip still present in $JS" >&2
    exit 4
fi

echo "[user-frontend-transfer] OK — patched ($(wc -c <"$JS") bytes): $JS"
