#!/usr/bin/env bash
# =============================================================================
# user-frontend-temperature.sh — 服务器详情页「温度」手风琴内容改版补丁
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打两处增量补丁，把 ServerDetailOverview 的
# 「温度」手风琴（唯一以 e("serverDetail.temperature") 为标题、Radix Accordion
# type:"single" collapsible 的那一个）从「名字: 数值 °C」平铺列表改为
# 「按设备分卡」面板（dangerouslySetInnerHTML 注入 __tpPanel 生成的 HTML）：
#   1. 组件签名末尾（与 user-frontend-disk.sh 的 __dkPanel 同一插入点，落在
#      其 const 链之前）插入纯函数组 __tpEsc/__tpRes/__tpCmp/__tpGroup/
#      __tpCat/__tpTier/__tpLabel/__tpCSS/__tpPanel（无 hooks、无 effect、
#      不引用任何组件局部变量，数据由调用点传入）：
#      - 数据过滤：Name 含 _mem 丢弃（沿用上游过滤，显存卡不受影响）；
#        Temperature 只丢非有限数（0/负温是真实读数，保留，与上游行为一致，
#        条宽对负值截 0）；Name 非字符串按 String(Name||"")；
#        过滤后为空返回 null（上游 (t.state.temperatures)&&length>0 守卫仍在，
#        无温度的机器整个手风琴不渲染）。
#      - 分组（按小写名）：gpu_0/gpu_1 → GPU；CPU/CPU_N → CPU；dell_smm、
#        coretemp_/k10temp/k8temp/zenpower/acpitz/it8613 前缀取首段；system_
#        前缀 → system；<设备>(_sensor_N|_zcomposite|_composite) 取设备前缀；
#        其余整名。
#      - 分类/分档（用户选定方案，仅前端展示口径；不再与 build/patches/rule.go
#        的 maxTempByCategory 分类对齐——后端 temperature_disk_max 告警仍按旧
#        disk 口径 _sensor_/composite/nvme*/disk_* 过滤）：
#        cpu = cpu*/coretemp*/k10temp*/k8temp*/zenpower*（60/70/80 档）；
#        gpu = gpu*（70/80/85）；nvme 盘 = 名字含 _sensor_/composite 或 nvme*/
#        m2_*/ssd* 前缀（60/70/80；system_sensor_*/system_zcomposite 这类系统
#        盘按成员名归入）；机械盘 = drivetemp*/disk_* 前缀或形如 sda/sdb 的
#        裸盘符（40/50/60）；其余「其它」（50/60/70）。组的类别按组名+成员
#        名探测（成员带 _sensor_/composite 时组算 nvme 盘，如 m2_*/system_*）。
#      - 卡片顺序桶：GPU → CPU → nvme 盘 → 其它盘 → 其它；桶内按名字自然
#        排序（数字段按数值比）；组内与设备同名的传感器排最前，其余自然排序
#        （稳定排序，同名保持上报顺序）。
#      - 同名传感器（如 dell_smm×4、it8613×3）：组内只要存在重名，这几条全部
#        编号 #1..#k；每行 title 放完整传感器名。
#      - 行标签：与设备同名 → 空；<设备>_sensor_N/_zcomposite/_composite → 去
#        设备前缀；coretemp/k10temp/k8temp/zenpower/it8613 组的 <前缀>_xxx →
#        去前缀；其余原名。所有插值 HTML 一律经 __tpEsc 转义（& < > "）。
#      - 宽卡：行数>4 → grid-column:span 2；内部列数 c=min(3,max(2,
#        ceil(n/5)))，grid-auto-flow:column + repeat(ceil(n/c),auto) 按列填充，
#        DOM 顺序保持排序后顺序；<=480px 视口内部列封顶 2 列（CSS 媒体查询）。
#        单列兜底：.tpnl-cards 设 container-type:inline-size，@container
#        (max-width:327px) 撤销 span 2——两列需容器 >=328px(2x160+8)，整数
#        容器宽下与 auto-fill 列数精确对齐（Chrome 把查询长度按整数取值，
#        写 327.99px 会等效 328，366px 视口正好踩中边界使宽卡丢 span），
#        320-1280px 整数视口均不产生隐式列/半宽卡；另设 grid-auto-columns:
#        0px 兜底非整数容器宽（缩放视口落在 (327,328)px 区间时查询未命中
#        而 auto-fill 只有一列，隐式列宽 0，卡片仍近满宽而非半宽+空洞）；
#        @media (max-width:359px) 同规则保留作旧浏览器兜底。
#      - 头行：最高 <温度> °C · <全局最热设备>（数字按档位着色）+ 4 项图例
#        （正常/偏高/过高/严重）。条形=温度÷100°C 截到 100；条与图例圆点恒用
#        亮色板 #16a34a/#facc15/#f97316/#b91c1c（绿/黄/橙/红，OKLCH 色相
#        149°/92°/48°/27°，相邻暖色档相差 44°/20°；旧板 amber-600/orange-600/
#        red-600 三档色相挤在 58°~27° 内、相邻仅差 17°/14°，肉眼分不开）；
#        分档数字文字色浅色 #15803d/#9a7b00/#b45309/#b91c1c（对白底
#        5.0/4.0/5.0/6.5:1）、深色经 .dark .tpnl-cN 换亮色板（html 挂
#        light/dark）。传感器标签/卡片名/图例/行数值文字一律正文色
#        hsl(var(--foreground))（深浅自适应，同 .tpnl-cN 一样写在注入 CSS
#        规则里，但走主题变量不写死色值）；标签 11.5px、卡片名 12px/500、
#        行数值 12px/500、图例 11px；标题行 .tpnl-sub 仍 muted 不动。
#      - 样式：Tailwind 类只用已部署 CSS 里 grep 得到的（bg-card/bg-muted/
#        border/rounded-lg/w-full/text-muted-foreground/text-foreground）；
#        传感器标签/卡片名用页面默认字体（去掉等宽字体栈，与行数值同字体）；
#        网格、色值、.tpnl-card 边框色 hsl(var(--border))、.tpnl-item>h3
#        收窄等全部注入 <style>；不引入任何外部资源。
#   2. 手风琴 JSX 替换：替换范围连外层 ml-1.5 section 的开标签一起接管——
#      该 section 追加 tpnl-sec 类（.tpnl-sec{width:100%;flex-basis:100%;
#      min-width:0} 直接撑满父级行，不依赖 :has()，无 :has 支持的浏览器根
#      宽也不塌缩）；根 xe className w-fit → w-full（网格需要确定宽度，
#      760 视口下 4 列、390 下 2 列）；Item 加 tpnl-item 类；Trigger 原样
#      保留（仍触发 e("serverDetail.temperature") 本地化标题）；Content
#      children 换为 tpnl-root div + dangerouslySetInnerHTML（唯一一层
#      tpnl-root，面板 HTML 不再自带根包装；__tpPanel 对 null/undefined
#      入参返回 null，调用点保留 t==null?void 0: 空值守卫）。外层
#      (t.state.temperatures)&&(length>0)&& 守卫与 mt-1 section 包装不动。
#
# 设计要点（与 user-frontend-disk.sh 同一套约定）：
#   * Python 正则补丁；锚点全部落在【不会被压缩】的 token 上（"single"、
#     "item-1"、"border-none"、"w-fit"、pb-0、_mem、toFixed(2)、" °C"、
#     serverDetail.temperature、各 className 原文），被压缩的局部变量名
#     （jsx 命名空间、Radix 根/Item/Trigger/Content 四组件、数据变量 t、
#     i18n e、filter/map 变量）全部用捕获组取出后回填；锚点 B 与 disk.sh
#     的 pat_fn 完全一致，并断言两处 i18n 变量同名。
#   * 每个锚点断言「恰好匹配 1 次」，不唯一立即 FATAL，绝不静默跳过。
#   * 同函数校验：温度手风琴（锚点 A）必须落在组件签名（锚点 B）所在的函数
#     体内——花括号扫描（跳过字符串/模板串/注释/正则字面量）得到函数体范围，
#     不在其中立即 FATAL；旁证：体长 <2 MiB、体后第一个非空白字符不是 . 或 (。
#   * 前置断言：磁盘补丁（__dkPanel）必须已应用（GPU 显存补丁 __gmU 由
#     磁盘补丁间接保证）；幂等：检测到 __tpPanel 则跳过。同目录 mktemp +
#     trap + mv -f 原子写回。node 可用时做语法校验，失败 exit 7 且原文件不动。
#   * INS 不用模板字符串、不含 '''（Python 原始三引号串载体）；改 INS/CSS
#     后必须重跑正例/幂等/锚点漂移三组用例（见评审材料 TESTLOG）。
#
# 用法： user-frontend-temperature.sh <path-to-index.HASH.js>
#   环境开关 REQUIRE_NODE_CHECK（置为任何非 0 非空值）：要求 PATH 里必须有
#   node，否则拒绝打补丁、以 8 退出；node 校验通过时输出
#   “[user-frontend-temperature] node --check OK (node vX.Y.Z)”。
# 退出码：2 用法/文件不存在；3 缺 python3；4 补丁后 token 校验失败；
#   5 磁盘补丁前置（__dkPanel）缺失；7 node --check 语法校验失败（原文件
#   不动）；8 REQUIRE_NODE_CHECK 已置位但环境里没有 node；1 Python FATAL
#   （锚点不唯一/锚点漂移/同函数校验失败等，响亮失败，绝不静默跳过）。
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

if grep -qF '__tpPanel' "$JS"; then
    echo "[user-frontend-temperature] already patched, skipping: $JS"
    exit 0
fi

if ! grep -qF '__dkPanel' "$JS"; then
    echo "ERROR: disk patch token __dkPanel not present in $JS — run user-frontend-disk.sh first (disk panel must stay effective)" >&2
    exit 5
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-temperature] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.temppatch.XXXXXX")"
NODE_TMP=""
trap 'rm -f "$TMP" "$NODE_TMP"' EXIT

python3 - "$JS" >"$TMP" <<'PYEOF'
import re, sys

src = sys.argv[1]
JS = open(src, encoding="utf-8").read()
orig_len = len(JS)

# 锚点 A：温度手风琴 JSX（ServerDetailOverview 组件 return 区，Radix 手风琴）
pat_temp = (
    r'(\w+)\.jsx\("section",\{className:"flex flex-wrap gap-2 ml-1\.5",children:'
    r'\1\.jsx\((\w+),\{type:"single",collapsible:!0,className:"w-fit",children:'
    r'\1\.jsxs\((\w+),\{value:"item-1",className:"border-none",children:\['
    r'\1\.jsx\((\w+),\{className:"text-xs py-0 text-muted-foreground font-normal",children:(\w+)\("serverDetail\.temperature"\)\}\),'
    r'\1\.jsx\((\w+),\{className:"pb-0",children:'
    r'\1\.jsx\("section",\{className:"flex items-start flex-wrap gap-2",children:'
    r'(\w+)==null\?void 0:\7\.state\.temperatures\.filter\((\w+)=>!\8\.Name\.includes\("_mem"\)\)'
    r'\.map\(\(\8,(\w+)\)=>'
    r'\1\.jsxs\("div",\{className:"text-xs flex items-center",children:\['
    r'\1\.jsx\("p",\{className:"font-semibold",children:\8\.Name\}\),":"," ",\8\.Temperature\.toFixed\(2\),'
    r'" °C"\]\},\9\)\)\}\)\}\)\]\}\)\}\)'
)
ms = list(re.finditer(pat_temp, JS))
if len(ms) != 1:
    sys.exit(f"FATAL: anchor A (temperature accordion JSX): expected exactly 1 match, found {len(ms)} — "
             f"upstream bundle changed or already patched")
gA = ms[0]
JNS, XE, U3, O3, E, P3, T, FV, IV = (gA.group(1), gA.group(2), gA.group(3), gA.group(4),
                                     gA.group(5), gA.group(6), gA.group(7), gA.group(8), gA.group(9))

# 锚点 B：组件签名（与 user-frontend-disk.sh 的 pat_fn 完全一致）
pat_fn = (r'function (\w+)\(\{server_id:(\w+)\}\)\{const\{t:(\w+)\}=(\w+)\(\),'
          r'(\w+)=(\w+)\(\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\);')
mf = list(re.finditer(pat_fn, JS))
if len(mf) != 1:
    sys.exit(f"FATAL: anchor B (component signature): expected exactly 1 match, found {len(mf)}")
FN, SID, I18N = mf[0].group(1), mf[0].group(2), mf[0].group(3)
if E != I18N:
    sys.exit(f"FATAL: anchor A i18n var {E!r} != anchor B signature i18n var {I18N!r} — "
             f"accordion and component no longer share one i18n scope")
if not mf[0].start() < gA.start():
    sys.exit("FATAL: anchor order unexpected (signature not before accordion)")

# ---- 同函数校验（与 user-frontend-disk.sh 同一套，逐字复用）----------------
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
    sys.exit(f"FATAL: anchor A (temperature accordion, span {gA.start()}..{gA.end()}) not inside "
             f"component function body (fn_span={body_start}..{body_end}) — accordion and "
             f"component signature no longer share one function; refusing to patch")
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

INS = r'''const __tpEsc=function(__v){return String(__v).replace(/[&<>"]/g,function(__c){return{"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;"}[__c]})},
__tpRes=function(__s){return String(__s).replace(/[.*+?^${}()|[\]\\]/g,"\\$&")},
__tpCmp=function(__a,__b){
var __pa=String(__a).split(/(\d+)/),__pb=String(__b).split(/(\d+)/),__i;
for(__i=0;__i<__pa.length&&__i<__pb.length;__i++){
var __x=__pa[__i],__y=__pb[__i];
if(__x===__y)continue;
if(/^\d+$/.test(__x)&&/^\d+$/.test(__y)){var __nx=parseInt(__x,10),__ny=parseInt(__y,10);if(__nx!==__ny)return __nx<__ny?-1:1;continue}
return __x<__y?-1:1}
return __pa.length-__pb.length},
__tpGroup=function(__n){
var __l=__n.toLowerCase(),__m;
if(/^gpu_?\d*$/.test(__l))return "GPU";
if(/^cpu(_\d+)?$/.test(__l))return "CPU";
if(__l.indexOf("dell_smm")===0)return "dell_smm";
if(__l.indexOf("coretemp_")===0||__l.indexOf("k10temp")===0||__l.indexOf("k8temp")===0||__l.indexOf("zenpower")===0||__l.indexOf("acpitz")===0||__l.indexOf("it8613")===0)return __l.split("_")[0];
if(__l.indexOf("system_")===0)return "system";
__m=/^(.+?)(_sensor_\d+|_zcomposite|_composite)$/.exec(__l);
if(__m)return __m[1];
return __l},
__tpCat=function(__g,__mem){
var __n=__g.toLowerCase(),__i,__mn;
if(__n.indexOf("cpu")===0||__n.indexOf("coretemp")===0||__n.indexOf("k10temp")===0||__n.indexOf("k8temp")===0||__n.indexOf("zenpower")===0)return "cpu";
if(__n.indexOf("gpu")===0)return "gpu";
if(__n.indexOf("nvme")===0||__n.indexOf("m2_")===0||__n.indexOf("ssd")===0)return "nvme";
if(__n.indexOf("drivetemp")===0||__n.indexOf("disk_")===0)return "hdd";
if(/^sd[a-z]+$/.test(__n))return "hdd";
if(__n.indexOf("_sensor_")>=0||__n.indexOf("composite")>=0)return "nvme";
for(__i=0;__i<__mem.length;__i++){
__mn=String(__mem[__i]&&__mem[__i][0]||"").toLowerCase();
if(__mn.indexOf("_sensor_")>=0||__mn.indexOf("composite")>=0)return "nvme"}
return "other"},
__tpTier=function(__t,__cat){
var __th=__cat==="nvme"?[60,70,80]:__cat==="hdd"?[40,50,60]:__cat==="gpu"?[70,80,85]:__cat==="other"?[50,60,70]:[60,70,80];
return __t<__th[0]?0:__t<__th[1]?1:__t<__th[2]?2:3},
__tpLabel=function(__g,__n){
var __gl=__g.toLowerCase(),__nl=__n.toLowerCase(),__m;
if(__nl===__gl)return "";
__m=new RegExp("^"+__tpRes(__g)+"(_sensor_\\d+|_zcomposite|_composite)$","i").exec(__n);
if(__m)return __m[1].slice(1);
if((__gl==="coretemp"||__gl==="k10temp"||__gl==="k8temp"||__gl==="zenpower"||__gl==="it8613")&&__nl.indexOf(__gl+"_")===0)return __n.slice(__gl.length+1);
return __n},
__tpCSS='.tpnl-root{display:block;width:100%;padding:2px 0 0;font-size:12px;line-height:16px}'
+'.tpnl-item>h3{width:fit-content}'
+'.tpnl-sec{width:100%;flex-basis:100%;min-width:0}'
+'.tpnl-head{display:flex;align-items:baseline;flex-wrap:wrap;gap:4px 10px;margin:0 0 6px}'
+'.tpnl-sub{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}'
+'.tpnl-legend{display:flex;gap:10px;margin-left:auto;flex-wrap:wrap;color:hsl(var(--foreground));font-size:11px}'
+'.tpnl-legend i{display:inline-block;width:8px;height:8px;border-radius:50%;margin-right:4px;vertical-align:-1px;font-style:normal}'
+'.tpnl-cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(160px,1fr));gap:8px;container-type:inline-size;grid-auto-columns:0px}'
+'.tpnl-card{border-color:hsl(var(--border));padding:7px 10px 8px}'
+'.tpnl-wide{grid-column:span 2}'
+'.tpnl-th{display:flex;align-items:baseline;gap:6px;margin-bottom:5px}'
+'.tpnl-tnm{flex:0 1 auto;min-width:0;color:hsl(var(--foreground));font-size:12px;font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}'
+'.tpnl-tmx{margin-left:auto;flex:none;font-size:20px;font-weight:600;line-height:22px;font-variant-numeric:tabular-nums}'
+'.tpnl-tmx small{font-size:10px;font-weight:400;margin-left:1px}'
+'.tpnl-trow{display:flex;align-items:center;gap:7px;height:16px}'
+'.tpnl-tlb{flex:none;width:70px;color:hsl(var(--foreground));font-size:11.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}'
+'.tpnl-cols .tpnl-tlb{width:44px}'
+'.tpnl-ttr{flex:1;min-width:0;height:6px;border-radius:3px;overflow:hidden}'
+'.tpnl-tfl{display:block;height:100%;border-radius:3px}'
+'.tpnl-tvl{flex:none;width:24px;text-align:right;color:hsl(var(--foreground));font-size:12px;font-weight:500;font-variant-numeric:tabular-nums}'
+'.tpnl-cols{display:grid;grid-auto-flow:column;grid-auto-columns:minmax(0,1fr);column-gap:14px}'
+'.tpnl-c0{color:#15803d}.tpnl-c1{color:#9a7b00}.tpnl-c2{color:#b45309}.tpnl-c3{color:#b91c1c}'
+'.dark .tpnl-c0{color:#16a34a}.dark .tpnl-c1{color:#facc15}.dark .tpnl-c2{color:#f97316}.dark .tpnl-c3{color:#b91c1c}'
+'@media (max-width:359px){.tpnl-wide{grid-column:auto}}'
+'@container (max-width:327px){.tpnl-wide{grid-column:auto}}'
+'@media (max-width:480px){.tpnl-cols{grid-auto-flow:row!important;grid-template-rows:auto!important;grid-template-columns:repeat(2,minmax(0,1fr))!important;grid-auto-columns:auto!important}}',
__tpPanel=function(__list){
var __i,__j,__x,__n,__t,__g;
var __items=[];
if(!__list||!__list.length)return null;
for(__i=0;__i<__list.length;__i++){
__x=__list[__i];
__n=String((__x&&__x.Name)||"");
if(__n===""||__n.indexOf("_mem")>=0)continue;
__t=Number(__x&&__x.Temperature);
if(!isFinite(__t))continue;
__items.push([__n,__t])}
if(__items.length===0)return null;
var __groups={},__order=[];
for(__i=0;__i<__items.length;__i++){
__g=__tpGroup(__items[__i][0]);
if(!Object.prototype.hasOwnProperty.call(__groups,__g)){__groups[__g]=[];__order.push(__g)}
__groups[__g].push(__items[__i])}
var __cards=[];
for(__i=0;__i<__order.length;__i++){
__g=__order[__i];
var __mem=__groups[__g],__cat=__tpCat(__g,__mem),__mx=-Infinity;
for(__j=0;__j<__mem.length;__j++)if(__mem[__j][1]>__mx)__mx=__mem[__j][1];
var __sorted=__mem.slice().sort(function(__p,__q){
var __pk=__p[0].toLowerCase()===__g.toLowerCase()?0:1;
var __qk=__q[0].toLowerCase()===__g.toLowerCase()?0:1;
if(__pk!==__qk)return __pk-__qk;
return __tpCmp(__p[0],__q[0])});
var __cnt={},__cntn={};
for(__j=0;__j<__mem.length;__j++){__n=__mem[__j][0];__cnt[__n]=Object.prototype.hasOwnProperty.call(__cnt,__n)?__cnt[__n]+1:1}
var __rows=[];
for(__j=0;__j<__sorted.length;__j++){
__n=__sorted[__j][0];__t=__sorted[__j][1];
var __lab=__tpLabel(__g,__n);
if(__cnt[__n]>1){__cntn[__n]=Object.prototype.hasOwnProperty.call(__cntn,__n)?__cntn[__n]+1:1;var __k=__cntn[__n];__lab=__lab===""?("#"+__k):(__lab+" #"+__k)}
__rows.push([__n,__lab,__t])}
__cards.push({g:__g,cat:__cat,mx:__mx,rows:__rows})}
for(__i=0;__i<__cards.length;__i++){
var __cd=__cards[__i];
__cd.bk=__cd.cat==="gpu"?0:__cd.cat==="cpu"?1:__cd.cat==="nvme"?2:__cd.cat==="hdd"?3:4}
__cards.sort(function(__p,__q){
if(__p.bk!==__q.bk)return __p.bk-__q.bk;
return __tpCmp(__p.g,__q.g)});
var __top=__cards[0];
for(__i=1;__i<__cards.length;__i++)if(__cards[__i].mx>__top.mx)__top=__cards[__i];
var __COL=["#16a34a","#facc15","#f97316","#b91c1c"];
var __LBL=["正常","偏高","过高","严重"];
var __lg="";
for(__i=0;__i<4;__i++)__lg+='<span><i style="background:'+__COL[__i]+'"></i>'+__LBL[__i]+'</span>';
var __ch="";
for(__i=0;__i<__cards.length;__i++){
var __c=__cards[__i],__tr=__tpTier(__c.mx,__c.cat),__rws=__c.rows,__w=__rws.length>4;
var __cc=Math.min(3,Math.max(2,Math.ceil(__rws.length/5)));
var __rh="";
for(__j=0;__j<__rws.length;__j++){
var __rt=__tpTier(__rws[__j][2],__c.cat);
__rh+='<div class="tpnl-trow"><span class="tpnl-tlb text-muted-foreground" title="'+__tpEsc(__rws[__j][0])+'">'+__tpEsc(__rws[__j][1])+'</span><span class="tpnl-ttr bg-muted"><span class="tpnl-tfl" style="width:'+Math.max(0,Math.min(100,__rws[__j][2])).toFixed(1)+'%;background:'+__COL[__rt]+'"></span></span><span class="tpnl-tvl text-foreground">'+__rws[__j][2].toFixed(0)+'</span></div>'}
__ch+='<div class="tpnl-card'+(__w?" tpnl-wide":"")+' bg-card border rounded-lg"><div class="tpnl-th"><span class="tpnl-tnm text-muted-foreground">'+__tpEsc(__c.g)+'</span><span class="tpnl-tmx tpnl-c'+__tr+'">'+__c.mx.toFixed(0)+'<small class="text-muted-foreground">°C</small></span></div>'+(__w?'<div class="tpnl-cols" style="grid-template-rows:repeat('+Math.ceil(__rws.length/__cc)+',auto)">':'')+__rh+(__w?'</div>':'')+'</div>'}
return '<style>'+__tpCSS+'</style><div class="tpnl-head"><span class="tpnl-sub text-muted-foreground">最高 <b class="tpnl-c'+__tpTier(__top.mx,__top.cat)+'">'+__top.mx.toFixed(1)+' °C</b> · '+__tpEsc(__top.g)+'</span><span class="tpnl-legend text-muted-foreground">'+__lg+'</span></div><div class="tpnl-cards">'+__ch+'</div>'};
'''

NEW_CONTENT = (
    '@J@.jsx("section",{className:"flex flex-wrap gap-2 ml-1.5 tpnl-sec",children:'
    '@J@.jsx(@XE@,{type:"single",collapsible:!0,className:"w-full",children:'
    '@J@.jsxs(@U3@,{value:"item-1",className:"border-none tpnl-item",children:['
    '@J@.jsx(@O3@,{className:"text-xs py-0 text-muted-foreground font-normal",children:@E@("serverDetail.temperature")}),'
    '@J@.jsx(@P3@,{className:"pb-0",children:@J@.jsx("div",{className:"tpnl-root w-full",dangerouslySetInnerHTML:{__html:__tpPanel(@T@==null?void 0:@T@.state.temperatures)}})})'
    ']})})'
)
for k, v in [('@J@', JNS), ('@XE@', XE), ('@U3@', U3), ('@O3@', O3), ('@E@', E), ('@P3@', P3), ('@T@', T)]:
    NEW_CONTENT = NEW_CONTENT.replace(k, v)

a0, a1 = gA.span()
JS = JS[:a0] + NEW_CONTENT + JS[a1:]

mf2 = list(re.finditer(pat_fn, JS))
if len(mf2) != 1:
    sys.exit("FATAL: anchor B lost after accordion replacement (unexpected overlap?)")
b1 = mf2[0].end()
JS = JS[:b1] + INS + JS[b1:]

must_have = ['__tpPanel', '__tpEsc', '__tpRes', '__tpCmp', '__tpGroup', '__tpCat', '__tpTier',
             '__tpLabel', '__tpCSS', 'tpnl-root', 'tpnl-card', 'tpnl-wide', 'tpnl-cols',
             'tpnl-trow', 'tpnl-tlb', 'tpnl-ttr', 'tpnl-tfl', 'tpnl-tvl', 'tpnl-tmx', 'tpnl-tnm',
             'tpnl-head', 'tpnl-sub', 'tpnl-legend', 'tpnl-sec',
             'container-type:inline-size', '@container (max-width:327px)',
             'grid-auto-columns:0px',
             '.dark .tpnl-c0', '.dark .tpnl-c3',
             '#16a34a', '#facc15', '#f97316', '#b91c1c', '#15803d', '#9a7b00', '#b45309',
             'bg-card', 'bg-muted', 'border rounded-lg', 'text-muted-foreground',
             'text-foreground', 'w-full', 'dangerouslySetInnerHTML', 'hsl(var(--border))',
             'hsl(var(--foreground))',
             'serverDetail.temperature', '_mem', '__dkPanel', '__gmU',
             '最高', '正常', '偏高', '过高', '严重']
missing = [t for t in must_have if t not in JS]
if missing:
    sys.exit(f"FATAL: post-patch verification failed, missing tokens: {missing}")

sys.stdout.write(JS)
sys.stderr.write(f"[user-frontend-temperature] 2 edits applied, {len(JS)-orig_len:+d} bytes, "
                 f"jsx={JNS} i18n={E} data={T} root={XE} item={U3} trig={O3} content={P3} "
                 f"fn={FN} fn_span={body_start}..{body_end}\n")
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-temperature.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-temperature] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '__tpPanel' '__tpEsc' '__tpGroup' 'tpnl-root' 'tpnl-sec' 'tpnl-cards' 'serverDetail.temperature' '_mem' '__dkPanel' '__gmU'; do
    if ! grep -qF "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done

echo "[user-frontend-temperature] OK — patched ($(wc -c <"$JS") bytes): $JS"
