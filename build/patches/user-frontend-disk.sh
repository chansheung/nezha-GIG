#!/usr/bin/env bash
# =============================================================================
# user-frontend-disk.sh — 服务器详情页「磁盘」二级展开：磁盘明细表格补丁
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打两处增量补丁，使 ServerDetailOverview 的
# 「磁盘」卡片（唯一以 t("serverDetail.disk") 为 label 的卡片）可点击：
#   1. 组件内追加 state/useEffect 与 __dkPanel：
#      - 挂载与 server_id 变化时都 GET 同源 /disk-usage.json
#        （fetch cache:"no-store"，每次完整请求）；
#      - 点击展开时在状态行（卡片所在的 flex 容器）之后插入宿主 div 并写入
#        「磁盘明细」：每块盘一行 = 居中挂载点名（去掉 /mnt/ 前缀；挂载点归一化
#        后恰为 / 的根分区显示为「系统盘」、固定排在明细第一行，名字单元悬停
#        title 仍提示原始挂载点 /；去前缀后命中下方 pan 对应表的 /volumeN
#        显示对应 pan 共享名，未命中表内卷号的 /volumeN（如 /volume9、
#        /volumeUSB1）与其它路径原样显示——仅显示别名、按挂载路径形状匹配、
#        不绑定服务器 ID，mount 数据与采集端不改；名字单元悬停 title 提示为
#        原始挂载路径，外观不变）
#        + 加粗用量条，
#        条内居中写「可用 xx · 总 xx」（单位 T/G/M/K/B，1024 进制；先四舍五入
#        到显示精度，达到 1024 就升一级单位、顶层 T 不再升；满 100 不带小数并
#        去掉 .0；负值按 0 处理，可用量钳制为不低于 0）；
#        条填充 = 已用比例，五档红绿灯：<60 深绿 #1a9850、60 浅绿 #91cf60、80 浅黄 #fee08b、
#        90 橙 #fc8d59、95 红 #e03e3e（分界线同 Zabbix/Prometheus/Netdata 默认告警线）；条内文字跟随主题
#        （浅色深字白光晕，对比度 ≥4.5:1、红档临界；深色白字压在浅色填充上仅
#        1.3–4.3:1，达不到对比度标准——深色模式下的可读性靠深色文字光晕兜底，
#        以明暗两种模式实测为准）；收起时移除宿主元素（而非只清空内容）。
#        宿主不变量：任意时刻文档内 data-dk-host 宿主至多一个、且属于当前
#        server_id——宿主 effect 依赖 [展开态, 磁盘数据, server_id]，进入时先
#        清掉不属于当前 server_id 的旧宿主，宿主已脱离文档（isConnected 为假）
#        时重建，卸载时移除文档内全部宿主。
#        无该机数据或 updated_at 超过 ttl_seconds 时只显示「未上报」。
#
#   pan 对应表（仅映射显示名，mount 数据与采集端不改）：
#     /volume6 → pan1（53.75T，最大卷）  /volume1 → pan4
#     /volume2 → pan5                    /volume3 → pan6
#     /volume4 → pan7                    /volume5 → pan8
#     未命中表内卷号的 /volumeN（如 /volume9、/volumeUSB1）与其它挂载路径
#     原样显示（其它路径规则不变：去 /mnt/ 前缀）。
#     排序：生成明细前对盘列表做稳定排序，共三组：根分区（挂载点恰为 /，显示
#     「系统盘」）排最前；显示名形如 pan<数字>（即命中本表）的行按名字里的
#     数字升序排中间；其余行保持上报数据的原顺序排最后；汇总行（块数、可用/
#     总）不受排序影响——遍历的就是上报数组，系统盘自动计入块数与可用/总
#     合计，无需单独处理。
#     来源：2026-12-19 按各机器网络挂载的容量与已用量和面板上报的卷逐一比对
#     得出——pan 是 NAS 共享文件夹的名字，与卷号不是一回事、无换算关系，
#     不能按卷号推导。
#     NAS 共享名变化时必须更新这张表：同步修改下方 INS 里的 __dkPAN 字面量
#     与后置校验令牌（python must_have 列表、shell token 循环）。系统盘行的
#     规则（__dkSYS 常量与 __dkSort 根分区判断）同样三处同步。
#   2. 磁盘卡片 JSX：加 data-dk 标记 + cursor-pointer + onClick 切换
#      展开/收起（再点一次收起），值旁加 ▸/▾ 指示箭头。
#
# 设计要点（与 user-frontend-vram.sh 同一套约定）：
#   * Python 正则补丁；锚点全部落在【不会被压缩】的 token 上，被压缩的
#     局部变量名用捕获组取出后回填。
#   * 每个锚点断言「恰好匹配 1 次」，不唯一立即 FAIL，绝不静默跳过。
#   * 同函数校验：磁盘卡片（锚点 A）必须落在组件签名（锚点 B）所在的函数体
#     内——对 bundle 做花括号扫描（跳过字符串/模板串/注释/正则字面量）得到
#     函数体范围，不在其中立即 FATAL；旁证：体长 <2 MiB、体后第一个非空白
#     字符不是 . 或 (。
#   * 前置断言：VRAM 补丁（__gmU）必须已应用。
#   * 幂等：检测到 __dkPanel 且含 __dkPAN、__dkSort 与 __dkSYS（本版补丁的
#     pan 对应表、pan 名排序与系统盘行）则跳过；仅有 __dkPanel 而缺任一
#     （任何旧版磁盘补丁的产物——含按卷号显示 panN 的错误版、更早无对应表
#     版、有对应表但无 pan 名排序版与有排序但无系统盘行版）时以 9 响亮失败，
#     防止对旧补丁产物重跑后静默跳过、误以为已更新。原子写回。node 可用时做
#     语法校验，校验通过时打印一行带 node 版本的确认。叠加层若已含温度补丁
#     （temperature.sh），从基底重建时须在跑完本脚本之后再跑 temperature.sh，
#     否则温度面板会被冲掉。
#
# 用法： user-frontend-disk.sh <path-to-index.HASH.js>
#   环境开关 REQUIRE_NODE_CHECK（置为任何非 0 非空值）：要求 PATH 里必须有
#   node，否则拒绝打补丁、以 8 退出；node 校验通过时输出
#   “[user-frontend-disk] node --check OK (node vX.Y.Z)”。
# 退出码：2 用法/文件不存在；3 缺 python3；4 补丁后 token 校验失败；
#   5 VRAM 前置补丁（__gmU）缺失；7 node --check 语法校验失败（原文件不动）；
#   8 REQUIRE_NODE_CHECK 已置位但环境里没有 node；
#   9 幂等守卫——已有 __dkPanel 而缺 __dkPAN/__dkSort/__dkSYS（任何旧版磁盘
#     补丁打过：含按卷号显示 panN 的错误版、缺 pan 对应表、有对应表但缺
#     pan 名排序、有排序但无系统盘行——含当前线上叠加层），
#     须在未打补丁的基底上重跑，不能对旧产物叠加。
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

if [ -n "${REQUIRE_NODE_CHECK:-}" ] && [ "${REQUIRE_NODE_CHECK}" != "0" ]; then
    if ! command -v node >/dev/null 2>&1; then
        echo "ERROR: REQUIRE_NODE_CHECK is set but node is not in PATH — refusing to patch (exit 8)" >&2
        exit 8
    fi
fi

if grep -qF '__dkPanel' "$JS"; then
    if grep -qF '__dkPAN' "$JS" && grep -qF '__dkSort' "$JS" && grep -qF '__dkSYS' "$JS"; then
        echo "[user-frontend-disk] already patched, skipping: $JS"
        exit 0
    fi
    echo "ERROR: $JS already has __dkPanel but not __dkPAN+__dkSort+__dkSYS — patched by an OLD version of this script (no pan mapping table, pan table without pan-name ordering, or pan-name ordering without the system-disk/root row; includes the wrong panN-by-volume-number build). Refusing to run on an old-patched file: re-run on the unpatched base bundle (.before-diskpatch), not on an already-patched overlay (exit 9)" >&2
    exit 9
fi

if ! grep -qF '__gmU' "$JS"; then
    echo "ERROR: VRAM patch token __gmU not present in $JS — run user-frontend-vram.sh first (GPU panel must stay effective)" >&2
    exit 5
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-disk] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.diskpatch.XXXXXX")"
NODE_TMP=""
trap 'rm -f "$TMP" "$NODE_TMP"' EXIT

python3 - "$JS" >"$TMP" <<'PYEOF'
import re, sys

src = sys.argv[1]
JS = open(src, encoding="utf-8").read()
orig_len = len(JS)

# 锚点 A：磁盘卡片 JSX（ServerDetailOverview 组件 return 区）
pat_disk = (
    r'(\w+)\?'
    r'(\w+)\.jsx\((\w+),\{className:"rounded-\[10px\] bg-transparent border-none shadow-none",children:'
    r'(\w+)\.jsx\((\w+),\{className:"px-1\.5 py-1",children:'
    r'(\w+)\.jsxs\("section",\{className:"flex flex-col items-start gap-0\.5",children:\['
    r'(\w+)\.jsx\("p",\{className:"text-xs text-muted-foreground",children:(\w+)\("serverDetail\.disk"\)\}\),'
    r'(\w+)\.jsx\("div",\{className:"text-xs",children:(\w+)\(\1\)\}\)'
    r'\]\}\)\}\)\}\):null'
)
ms = list(re.finditer(pat_disk, JS))
if len(ms) != 1:
    sys.exit(f"FATAL: anchor A (disk card JSX): expected exactly 1 match, found {len(ms)} — "
             f"upstream bundle changed or already patched")
gA = ms[0]
DT, J, C, CC, TT, F = (gA.group(1), gA.group(2), gA.group(3),
                       gA.group(5), gA.group(8), gA.group(10))
if len({gA.group(2), gA.group(4), gA.group(6), gA.group(7), gA.group(9)}) != 1:
    sys.exit("FATAL: anchor A: jsx namespace not uniform across card spans")

# 锚点 B：ServerDetailOverview 组件签名（hooks 插入点）
pat_fn = (r'function (\w+)\(\{server_id:(\w+)\}\)\{const\{t:(\w+)\}=(\w+)\(\),'
          r'(\w+)=(\w+)\(\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\);')
mf = list(re.finditer(pat_fn, JS))
if len(mf) != 1:
    sys.exit(f"FATAL: anchor B (component signature): expected exactly 1 match, found {len(mf)}")
SID, RN = mf[0].group(2), mf[0].group(9)
if not mf[0].start() < gA.start():
    sys.exit("FATAL: anchor order unexpected (signature not before card)")

# ---- 同函数校验（残留 #5）------------------------------------------------
# 从签名匹配末尾（函数体花括号深度为 1）扫描到函数体收口，断言锚点 A 的 span
# 完全落在函数体 [body_start, body_end) 内。扫描跳过字符串/模板串（含 ${}
# 插值嵌套）/注释/正则字面量；`/` 是正则还是除法按前一有效 token 判定，`)`
# 之后回看与其匹配的 `(` 前是否 if/for/while/with。误判方向设计为响亮失败。
def _scan_fn_body_end(js, start):
    n = len(js)
    i = start
    depth = 1
    in_tpl = False
    tpl_marks = []      # 每层 ${ 进入时的花括号深度快照
    paren_heads = []    # 每个 '(' 前的有效 token（供 ')' 回看）
    prev = ""           # 前一个有效 token
    RES_CTX = ":r:"     # `)` 且其匹配 `(` 前是 if/for/while/with —— 允许正则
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

m_open = mf[0].group(0).find("}){")
if m_open < 0:
    sys.exit("FATAL: component body open brace not located in signature match")
body_start = mf[0].start() + m_open + 3
body_end = _scan_fn_body_end(JS, mf[0].end())
if body_end < 0:
    sys.exit(f"FATAL: component function body end not found by brace scan — "
             f"bundle layout changed (fn_span start={body_start})")
if not (body_start <= gA.start() and gA.end() <= body_end):
    sys.exit(f"FATAL: anchor A (disk card, span {gA.start()}..{gA.end()}) not inside "
             f"component function body (fn_span={body_start}..{body_end}) — card and "
             f"component hooks no longer share one function; refusing to patch")
if body_end - body_start > 2 * 1024 * 1024:
    sys.exit(f"FATAL: component body implausibly long ({body_end - body_start} bytes, "
             f"fn_span={body_start}..{body_end}) — brace scan likely misaligned")
_k = body_end
while _k < len(JS) and JS[_k] in " \t\r\n":
    _k += 1
if _k < len(JS) and JS[_k] in ".(":
    sys.exit(f"FATAL: token {JS[_k]!r} right after component body "
             f"(fn_span={body_start}..{body_end}) — brace scan likely misaligned")
# --------------------------------------------------------------------------

INS = r'''
const[__dkO,__dkS]=@RN@.useState(!1),[__dkD,__dkSD]=@RN@.useState(null),
__dkFetch=()=>{fetch("/disk-usage.json",{cache:"no-store"}).then(function(__r){return __r.ok?__r.json():null}).then(function(__d){__dkSD(__d)}).catch(function(){})},
__dkEsc=function(__v){return String(__v).replace(/[&<>"]/g,function(__c){return{"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;"}[__c]})},
__dkPAN={"6":"pan1","1":"pan4","2":"pan5","3":"pan6","4":"pan7","5":"pan8"},
__dkSYS="系统盘",
__dkName=function(__m){__m=String(__m==null?"":__m);var __v=__m.replace(/^\/mnt\//,"");if(__v==="/")return __dkSYS;var __r=/^\/volume(\d+)$/.exec(__v);return __r?(__dkPAN[__r[1]]||__v):__v},
__dkSort=function(__arr){
var __ord=__arr.map(function(__dd,__di){if(__dd&&__dd.mount==="/")return[-1,0,__di];var __r=/^pan(\d+)$/.exec(__dkName(__dd&&__dd.mount));return __r?[0,__r[1]-0,__di]:[1,0,__di]});
return __arr.map(function(__x,__i){return __i}).sort(function(__x,__y){var __a=__ord[__x],__b=__ord[__y];return __a[0]-__b[0]||__a[1]-__b[1]||__a[2]-__b[2]}).map(function(__k){return __arr[__k]})
},
__dkFmt=function(__b){__b=Number(__b);if(!isFinite(__b)||__b<0)__b=0;var __u=[["T",1099511627776],["G",1073741824],["M",1048576],["K",1024],["B",1]],__i,__un,__v;for(__i=0;__i<__u.length;__i++){if(__b>=__u[__i][1]){__un=__u[__i][0];__v=__b/__u[__i][1];if(__v>=100){__v=Math.round(__v);if(__v>=1024&&__i>0){__v=__v/1024;__un=__u[__i-1][0]}}if(__v>=100)return __v.toFixed(0)+__un;return __v.toFixed(1).replace(/\.0$/,"")+__un}}return "0B"},
__dkPanel=function(__d){
var __empty='<div class="mt-2 mb-1 rounded-lg border bg-card text-muted-foreground" style="padding:6px 14px;font-size:12px">未上报</div>';
if(!__d||typeof __d!="object"||!__d.servers)return __empty;
var __s=__d.servers[@SID@];
if(__s===void 0){var __n=""+Number(@SID@);if(__n!==@SID@)__s=__d.servers[__n];}
var __ttl=typeof __d.ttl_seconds=="number"?__d.ttl_seconds:900;
if(!__s||typeof __s.updated_at!="number"||Date.now()/1e3-__s.updated_at>__ttl||!Array.isArray(__s.disks)||!__s.disks.length)return __empty;
var __tu=0,__uu=0;
var __rows=__dkSort(__s.disks).map(function(__dd,__di){
var __tot=Number(__dd&&__dd.total)||0,__usd=Number(__dd&&__dd.used)||0;
__tu+=__tot;__uu+=__usd;
var __pct=__tot>0?Math.min(100,__usd/__tot*100):0;
var __mntRaw=String(__dd&&__dd.mount||"");
 var __mnt=__dkName(__mntRaw);
var __bg=__pct>=95?"#e03e3e":__pct>=90?"#fc8d59":__pct>=80?"#fee08b":__pct>=60?"#91cf60":"#1a9850";
return '<div style="display:flex;align-items:center;gap:14px">'
+'<div class="font-medium" title="'+__dkEsc(__mntRaw)+'" style="width:120px;text-align:center;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">'+__dkEsc(__mnt||"?")+'</div>'
+'<div class="bg-muted" style="flex:1;position:relative;height:26px;border-radius:8px;overflow:hidden">'
+'<div style="position:absolute;left:0;top:0;bottom:0;width:'+__pct.toFixed(1)+'%;background:'+__bg+'"></div>'
+'<div class="dk-bar-label" style="position:absolute;inset:0;display:flex;align-items:center;justify-content:center;gap:5px;font-size:12px;font-weight:500;font-variant-numeric:tabular-nums">可用 <b>'+__dkFmt(Math.max(0,__tot-__usd))+'</b><span style="opacity:.7">·</span>总 <b>'+__dkFmt(__tot)+'</b></div>'
+'</div></div>'
}).join("");
return '<div class="mt-2 mb-1 w-full rounded-lg border bg-card text-card-foreground" style="padding:10px 14px 12px;font-size:12px">'
+'<style>.dk-bar-label{color:#0c0a09;text-shadow:0 0 4px rgba(255,255,255,.95),0 1px 2px rgba(255,255,255,.9)}.dark .dk-bar-label{color:#fff;text-shadow:0 0 4px rgba(0,0,0,.6),0 1px 2px rgba(0,0,0,.6)}</style>'
+'<div class="flex items-baseline gap-2 mb-2"><span class="font-semibold">磁盘明细</span><span class="text-muted-foreground tabular-nums">'+__s.disks.length+' 块 · 可用 '+__dkFmt(Math.max(0,__tu-__uu))+' / 总 '+__dkFmt(__tu)+'</span></div>'
+'<div style="display:flex;flex-direction:column;gap:6px">'+__rows+'</div></div>'
};
@RN@.useEffect(function(){__dkFetch()},[@SID@]);
@RN@.useEffect(function(){
var __stale=document.querySelectorAll('[data-dk-host]:not([data-dk-host="'+@SID@+'"])');
for(var __j=0;__j<__stale.length;__j++)__stale[__j].remove();
var __host=document.querySelector('[data-dk-host="'+@SID@+'"]');
if(!__dkO){if(__host)__host.remove();return}
if(!__host||!__host.isConnected){
var __sec=document.querySelector('[data-dk="'+@SID@+'"]');
if(!__sec)return;
var __row=__sec.parentElement;
while(__row&&__row.querySelectorAll("section").length<3)__row=__row.parentElement;
if(!__row)return;
__host=document.createElement("div");
__host.setAttribute("data-dk-host",@SID@);
__host.className="w-full";
__row.after(__host)
}
__host.innerHTML=__dkPanel(__dkD)
},[__dkO,__dkD,@SID@]);
@RN@.useEffect(function(){
return function(){var __hs=document.querySelectorAll("[data-dk-host]");for(var __k=0;__k<__hs.length;__k++)__hs[__k].remove()}
},[]);
'''
for k, v in [('@J@', J), ('@F@', F), ('@RN@', RN), ('@SID@', SID)]:
    INS = INS.replace(k, v)

NEW_CARD = (
    '@DT@?@J@.jsx(@C@,{className:"rounded-[10px] bg-transparent border-none shadow-none",children:'
    '@J@.jsxs(@CC@,{className:"px-1.5 py-1",children:['
    '@J@.jsxs("section",{"data-dk":@SID@,className:"flex flex-col items-start gap-0.5 cursor-pointer",'
    'onClick:()=>{const __nv=!__dkO;__dkS(__nv);__nv&&__dkFetch()},children:['
    '@J@.jsx("p",{className:"text-xs text-muted-foreground",children:@TT@("serverDetail.disk")}),'
    '@J@.jsxs("div",{className:"text-xs",children:[@J@.jsx("span",{children:@F@(@DT@)})," ",'
    '@J@.jsx("span",{className:"text-muted-foreground",children:__dkO?"▾":"▸"})]})'
    ']})'
    ']})}):null'
)
for k, v in [('@DT@', DT), ('@J@', J), ('@C@', C), ('@CC@', CC), ('@TT@', TT), ('@F@', F), ('@SID@', SID)]:
    NEW_CARD = NEW_CARD.replace(k, v)

a0, a1 = gA.span()
JS = JS[:a0] + NEW_CARD + JS[a1:]

mf2 = list(re.finditer(pat_fn, JS))
if len(mf2) != 1:
    sys.exit("FATAL: anchor B lost after card replacement (unexpected overlap?)")
b1 = mf2[0].end()
JS = JS[:b1] + INS + JS[b1:]

must_have = ['__dkPanel', '__dkO', '__dkS', '__dkD', '__dkFetch', '__dkFmt', 'data-dk-host', 'innerHTML',
             '/disk-usage.json', 'cache:"no-store"', '未上报', '磁盘明细',
             '__dkPAN', '__dkPAN={"6":"pan1","1":"pan4","2":"pan5","3":"pan6","4":"pan7","5":"pan8"}',
             '__dkSYS', '__dkSYS="系统盘"', '__dd&&__dd.mount==="/"',
             '__dkSort', '__dkSort(__s.disks)', 'pan(\\d+)$/',
             '#1a9850', '#fee08b', '#fc8d59', '#91cf60', '#e03e3e', 'bg-muted', 'bg-card', 'dk-bar-label',
             'cursor-pointer', 'serverDetail.disk', '__gmU', 'Math.max(0,', 'isConnected']
missing = [t for t in must_have if t not in JS]
if missing:
    sys.exit(f"FATAL: post-patch verification failed, missing tokens: {missing}")

sys.stdout.write(JS)
sys.stderr.write(f"[user-frontend-disk] 2 edits applied, {len(JS)-orig_len:+d} bytes, "
                 f"jsx={J} fmt={F} react={RN} sid={SID} card={C}/{CC} "
                 f"panmap=6:pan1,1:pan4,2:pan5,3:pan6,4:pan7,5:pan8 sys=root-first sort=sys,pan-first "
                 f"fn_span={body_start}..{body_end}\n")
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-disk.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-disk] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '__dkPanel' '/disk-usage.json' 'cache:"no-store"' '__gmU' '未上报' 'data-dk-host' '__dkPAN' '__dkPAN={"6":"pan1","1":"pan4","2":"pan5","3":"pan6","4":"pan7","5":"pan8"}' '__dkSYS' '__dkSYS="系统盘"' '__dd&&__dd.mount==="/"' '__dkSort' '__dkSort(__s.disks)' 'pan(\d+)$/'; do
    if ! grep -qF "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done

echo "[user-frontend-disk] OK — patched ($(wc -c <"$JS") bytes): $JS"
