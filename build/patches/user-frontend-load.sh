#!/usr/bin/env bash
# =============================================================================
# user-frontend-load.sh — 详情页 CPU 图表卡头部加「负载」行，删概览区 Load 小卡片
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打三处增量补丁（用户选定的方案，2026-12-25）：
#   1. CPU 图表卡 he({now,data,messageHistory,period}) 头部：右侧原来的
#      「xx.xx% + 进度环」一行原样保留，外面套一层 flex-col items-end gap-0.5
#      的列（与磁盘卡 / GPU 卡的写法相同），下面追加一行
#      <div dangerouslySetInnerHTML={{__html: __ldLine(data)}} />：
#        「Load 1.82 / 1.78 / 1.80 · 91%」
#      - 三个数 = load_1 / load_5 / load_15（toFixed(2)，与原小卡片一致）；
#      - 每个数各按「该窗口负载 ÷ 逻辑线程数」分档变色：
#        <50% 绿 / <75% 黄 / <100% 橙 / ≥100% 红；色板与温度面板相同
#        （浅色 #15803d/#9a7b00/#b45309/#b91c1c，深色经 .dark 换亮色板）；
#      - Load 标签、斜杠、间隔点用 text-muted-foreground，数字 11px/500、
#        tabular-nums（刷新不抖）；头部变两行后与同排的内存 / 磁盘卡等高；
#      - 「· N%」= Math.round(load_1 ÷ 线程数 × 100)，≥100% 照实显示；
#      - 线程数从探针上报的 host.cpu 字串解析：agent pkg/monitor/cpu/cpu.go
#        固定输出 fmt.Sprintf("%s %d %s Core", 型号, 逻辑线程数, "Physical"|
#        "Virtual")，多路 CPU 各一条、全部相加；解析不到（0）→ 不显示占比、
#        数字不着色（正文色）；hover title 一行说明分档口径。
#   2. ServerDetailOverview（Ne）第三行开头的「Load」小卡片整段删除
#      （children:"Load" 全 bundle 唯一），该行只剩上传 / 下载。
#   3. 辅助函数 __ldCSS / __ldCores / __ldTier / __ldLine 以 const 链形式插在
#      he 签名的 {cpu:t}=G(n,e), 之后（无 hooks；样式表首次调用时挂到
#      document.head 一次，id=ldnl-style）。
#
# 设计（与 user-frontend-temperature.sh 同一套约定）：
#   * 前置：__gmU / __dkPanel / __tpPanel 与 Oa(n,"gpu_"+e,m,p) 必须都在
#     —— 本补丁排在 vram → disk → temperature → gpu-history 之后叠加；
#   * 四个锚点（Load 小卡片 JSX、CPU 卡头部 JSX、he 签名、Ne 签名）各断言
#     「恰好匹配 1 次」，不唯一立即 FATAL，绝不静默跳过；
#   * 同函数校验：CPU 卡头部锚点必须落在 he 的函数体内、Load 小卡片锚点必须
#     落在 Ne 的函数体内（花括号扫描，跳过字符串 / 模板串 / 注释 / 正则）；
#   * 三处编辑按原始 span 从后往前应用，互不干扰；
#   * 幂等：检测到 __ldLine 则跳过；node 可用时 node --check，失败 exit 7 且
#     原文件不动；同目录 mktemp + trap + mv -f 原子写回。
#   * INS 不用模板字符串、不含 '''（Python 原始三引号串载体）。
#
# 用法： user-frontend-load.sh <path-to-index.HASH.js>
#   环境开关 REQUIRE_NODE_CHECK（置为任何非 0 非空值）：要求 PATH 里必须有
#   node，否则拒绝打补丁、以 8 退出；node 校验通过时输出
#   “[user-frontend-load] node --check OK (node vX.Y.Z)”。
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

if grep -qF '__ldLine' "$JS"; then
    echo "[user-frontend-load] already patched, skipping: $JS"
    exit 0
fi

for tok in '__gmU' '__dkPanel' '__tpPanel' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: prerequisite patch token $tok not present in $JS — run user-frontend-vram.sh / -disk.sh / -temperature.sh / -gpu-history.sh first (exit 5)" >&2
        exit 5
    fi
done

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-load] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.loadline.XXXXXX")"
NODE_TMP=""
trap 'rm -f "$TMP" "$NODE_TMP"' EXIT

python3 - "$JS" >"$TMP" <<'PYEOF'
import re, sys

src = sys.argv[1]
JS = open(src, encoding="utf-8").read()
orig_len = len(JS)

def die(msg):
    sys.exit("FATAL: " + msg)

def one(pat, name):
    ms = list(re.finditer(pat, JS))
    if len(ms) != 1:
        die("anchor %s: expected exactly 1 match, found %d — upstream bundle changed or already patched" % (name, len(ms)))
    return ms[0]

# 锚点 C：概览区「Load」小卡片（ServerDetailOverview 第三行首个 chip）
pat_chip = (r'(\w+)\.jsx\((\w+),\{className:"rounded-\[10px\] bg-transparent border-none shadow-none",'
            r'children:\1\.jsx\((\w+),\{className:"px-1\.5 py-1",children:'
            r'\1\.jsxs\("section",\{className:"flex flex-col items-start gap-0\.5",children:\['
            r'\1\.jsx\("p",\{className:"text-xs text-muted-foreground",children:"Load"\}\),'
            r'\1\.jsxs\("div",\{className:"text-xs",children:\[(\w+)," \/ ",(\w+)," \/ ",(\w+)\]\}\)\]\}\)\}\)\}\),')
# 锚点 H：CPU 图表卡头部（标题 + 右侧「xx% + 进度环」）
pat_hdr = (r'(\w+)\.jsx\("p",\{className:"text-md font-medium",children:"CPU"\}\),'
           r'(\w+)\.jsxs\("section",\{className:"flex items-center gap-2",children:'
           r'\[\2\.jsxs\("p",\{className:"text-xs text-end w-10 font-medium",children:\[(\w+)\.toFixed\(2\),"%"\]\}\),'
           r'\2\.jsx\((\w+),\{className:"size-3 text-\[0px\]",max:100,min:0,value:\3,primaryColor:"hsl\(var\(--chart-1\)\)"\}\)\]\}\)\]\}\)')
# 锚点 S：CPU 图表卡组件签名（到 {cpu:t}=G(n,e), 为止，辅助函数插在其后）
pat_he = (r'function (\w+)\(\{now:(\w+),data:(\w+),messageHistory:(\w+),period:(\w+)\}\)\{'
          r'const\[(\w+),(\w+)\]=(\w+)\.useState\(\[\]\),(\w+)=(\w+)\.useRef\(!1\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\),\{cpu:(\w+)\}=G\(\2,\3\),')
# 锚点 N：ServerDetailOverview 组件签名（与 disk / temperature 补丁的锚点 B 一致）
pat_ne = (r'function (\w+)\(\{server_id:(\w+)\}\)\{const\{t:(\w+)\}=(\w+)\(\),'
          r'(\w+)=(\w+)\(\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\);')

mC = one(pat_chip, "C (overview Load chip)")
mH = one(pat_hdr, "H (CPU card header)")
mS = one(pat_he, "S (CPU card signature)")
mN = one(pat_ne, "N (ServerDetailOverview signature)")

J1, J2, T, XA = mH.group(1), mH.group(2), mH.group(3), mH.group(4)
if J1 != J2:
    die("anchor H: jsx namespace %r != jsxs namespace %r" % (J1, J2))
E = mS.group(3)
FN_HE, FN_NE = mS.group(1), mN.group(1)
if not (mS.start() < mH.start()):
    die("anchor H appears before the CPU card signature (layout changed)")
if not (mN.start() < mC.start()):
    die("anchor C appears before the ServerDetailOverview signature (layout changed)")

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

he_body = fn_body(mS, "he (" + FN_HE + ")", mH.start(), mH.end())
ne_body = fn_body(mN, "Ne (" + FN_NE + ")", mC.start(), mC.end())

# ---- 插入体：const 链续接（无 hooks）------------------------------------------
INS = r'''__ldCSS='.ldnl{display:inline-block;font-size:11px;line-height:14px;font-weight:500;white-space:nowrap;font-variant-numeric:tabular-nums;color:hsl(var(--foreground))}'
+'.ldnl-lb,.ldnl-s{color:hsl(var(--muted-foreground));font-weight:400}'
+'.ldnl-c0{color:#15803d}.ldnl-c1{color:#9a7b00}.ldnl-c2{color:#b45309}.ldnl-c3{color:#b91c1c}'
+'.dark .ldnl-c0{color:#16a34a}.dark .ldnl-c1{color:#facc15}.dark .ldnl-c2{color:#f97316}.dark .ldnl-c3{color:#b91c1c}',
__ldCores=function(__h){
var __c=__h&&__h.cpu,__n=0,__i,__m;
if(!__c||typeof __c.length!=="number")return 0;
for(__i=0;__i<__c.length;__i++){
__m=/ (\d+) (?:Physical|Virtual) Cores?$/i.exec(String(__c[__i]||""));
if(__m)__n+=parseInt(__m[1],10)}
return __n},
__ldTier=function(__r){return __r<0.5?0:__r<0.75?1:__r<1?2:3},
__ldLine=function(__e){
var __s=__e&&__e.state||{},__h=__e&&__e.host||{},__st;
if(!document.getElementById("ldnl-style")){
__st=document.createElement("style");__st.id="ldnl-style";__st.textContent=__ldCSS;document.head.appendChild(__st)}
var __c=__ldCores(__h),__l=[Number(__s.load_1),Number(__s.load_5),Number(__s.load_15)],__i,__v,__o="";
for(__i=0;__i<3;__i++){
__v=__l[__i];if(!isFinite(__v))__v=0;__l[__i]=__v;
__o+=(__i===0?'<span class="ldnl-lb">Load</span> ':'<span class="ldnl-s"> / </span>')+'<span class="ldnl-n'+(__c>0?' ldnl-c'+__ldTier(__v/__c):'')+'">'+__v.toFixed(2)+'</span>'}
var __tip="1 / 5 / 15 分钟平均负载";
if(__c>0){
__o+='<span class="ldnl-s"> · </span><span class="ldnl-n ldnl-c'+__ldTier(__l[0]/__c)+'">'+Math.round(__l[0]/__c*100)+'%</span>';
__tip+="（"+__c+" 线程；颜色按各窗口负载 ÷ 线程数分档：50% 以下绿、75% 以下黄、100% 以下橙、100% 及以上红）"}
return '<span class="ldnl" title="'+__tip+'">'+__o+'</span>'},
'''

NEW_HDR = (
    '@J@.jsx("p",{className:"text-md font-medium",children:"CPU"}),'
    '@J@.jsxs("div",{className:"flex flex-col items-end gap-0.5",children:['
    '@J@.jsxs("section",{className:"flex items-center gap-2",children:['
    '@J@.jsxs("p",{className:"text-xs text-end w-10 font-medium",children:[@T@.toFixed(2),"%"]}),'
    '@J@.jsx(@XA@,{className:"size-3 text-[0px]",max:100,min:0,value:@T@,primaryColor:"hsl(var(--chart-1))"})]}),'
    '@J@.jsx("div",{dangerouslySetInnerHTML:{__html:__ldLine(@E@)}})]})]})'
)
for k, v in [('@J@', J1), ('@T@', T), ('@XA@', XA), ('@E@', E)]:
    NEW_HDR = NEW_HDR.replace(k, v)

# ---- 三处编辑：按原始 span 从后往前应用（C > H > S.end）------------------------
edits = [(mC.start(), mC.end(), ''), (mH.start(), mH.end(), NEW_HDR), (mS.end(), mS.end(), INS)]
edits.sort(key=lambda e: e[0], reverse=True)
for a, b, txt in edits:
    JS = JS[:a] + txt + JS[b:]

if len(list(re.finditer(pat_ne, JS))) != 1 or len(list(re.finditer(pat_he, JS))) != 1:
    die("signature anchor lost after edits (unexpected overlap?)")

must_have = ['__ldLine', '__ldCores', '__ldTier', '__ldCSS', 'ldnl-style', 'ldnl-lb', 'ldnl-s',
             'ldnl-n', 'ldnl-c0', 'ldnl-c3', '.dark .ldnl-c0', '.dark .ldnl-c3',
             '#15803d', '#9a7b00', '#b45309', '#b91c1c', '#16a34a', '#facc15', '#f97316',
             'flex flex-col items-end gap-0.5', 'dangerouslySetInnerHTML:{__html:__ldLine(',
             'Physical|Virtual', 'font-variant-numeric:tabular-nums', 'hsl(var(--muted-foreground))',
             '__tpPanel', '__dkPanel', '__gmU', 'Oa(n,"gpu_"+e,m,p)']
missing = [t for t in must_have if t not in JS]
if missing:
    die("post-patch verification failed, missing tokens: %r" % (missing,))
if JS.count('children:"Load"') != 0:
    die("post-patch: overview Load chip still present")
if JS.count('__ldLine(') != 1:
    die("post-patch: expected exactly 1 __ldLine( call, found %d" % JS.count('__ldLine('))

sys.stdout.write(JS)
sys.stderr.write("[user-frontend-load] 3 edits applied (header wrap + load line, chip removed, helpers), %d bytes; "
                 "jsx=%s cpu=%s ring=%s data=%s he=%s fn_span=%d..%d ne=%s fn_span=%d..%d\n"
                 % (len(JS) - orig_len, J1, T, XA, E, FN_HE, he_body[0], he_body[1], FN_NE, ne_body[0], ne_body[1]))
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-load.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-load] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '__ldLine' '__ldCores' 'ldnl-c0' 'flex flex-col items-end gap-0.5' '__tpPanel' '__dkPanel' '__gmU' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done
if grep -qF -- 'children:"Load"' "$JS"; then
    echo "ERROR: post-patch check failed: overview Load chip still present in $JS" >&2
    exit 4
fi

echo "[user-frontend-load] OK — patched ($(wc -c <"$JS") bytes): $JS"
