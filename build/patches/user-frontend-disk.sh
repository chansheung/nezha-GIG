#!/usr/bin/env bash
# =============================================================================
# user-frontend-disk.sh — 服务器详情页「磁盘」二级展开：磁盘明细表格补丁
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打两处增量补丁，使 ServerDetailOverview 的
# 「磁盘」卡片（唯一以 t("serverDetail.disk") 为 label 的卡片）可点击：
#   1. 组件内追加 state/useEffect 与 __dkPanel：
#      - 挂载时 GET 同源 /disk-usage.json（fetch cache:"no-store"，每次完整请求）；
#      - 点击展开时在状态行（卡片所在的 flex 容器）之后插入宿主 div 并写入
#        「磁盘明细」：每块盘一行 = 居中挂载点名（去掉 /mnt/ 前缀）+ 加粗用量条，
#        条内居中写「可用 xx · 总 xx」（单位 T/G/M，1024 进制，满 100 不带小数）；
#        条填充 = 已用比例，五档红绿灯：<60 深绿 #1a9850、60 浅绿 #91cf60、80 浅黄 #fee08b、
#        90 橙 #fc8d59、95 红 #e03e3e（分界线同 Zabbix/Prometheus/Netdata 默认告警线）；条内文字跟随主题
#        （浅色深字白光晕 / 深色白字深光晕，对比度均 >=4.5:1）；收起时清空宿主。
#        宿主只在展开时创建：页面初开时卡片要等服务器数据到了才渲染，
#        挂载时创建会偶发找不到卡片。
#        无该机数据或 updated_at 超过 ttl_seconds 时只显示「未上报」。
#   2. 磁盘卡片 JSX：加 data-dk 标记 + cursor-pointer + onClick 切换
#      展开/收起（再点一次收起），值旁加 ▸/▾ 指示箭头。
#
# 设计要点（与 user-frontend-vram.sh 同一套约定）：
#   * Python 正则补丁；锚点全部落在【不会被压缩】的 token 上，被压缩的
#     局部变量名用捕获组取出后回填。
#   * 每个锚点断言「恰好匹配 1 次」，不唯一立即 FAIL，绝不静默跳过。
#   * 前置断言：VRAM 补丁（__gmU）必须已应用。
#   * 幂等：检测到 __dkPanel 则跳过。原子写回。node 可用时做语法校验。
#
# 用法： user-frontend-disk.sh <path-to-index.HASH.js>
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

if grep -qF '__dkPanel' "$JS"; then
    echo "[user-frontend-disk] already patched, skipping: $JS"
    exit 0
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

INS = r'''
const[__dkO,__dkS]=@RN@.useState(!1),[__dkD,__dkSD]=@RN@.useState(null),
__dkFetch=()=>{fetch("/disk-usage.json",{cache:"no-store"}).then(function(__r){return __r.ok?__r.json():null}).then(function(__d){__dkSD(__d)}).catch(function(){})},
__dkEsc=function(__v){return String(__v).replace(/[&<>"]/g,function(__c){return{"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;"}[__c]})},
__dkFmt=function(__b){var __u=[["T",1099511627776],["G",1073741824],["M",1048576]],__i,__v;for(__i=0;__i<__u.length;__i++){if(__b>=__u[__i][1]){__v=__b/__u[__i][1];return(__v>=100?__v.toFixed(0):__v.toFixed(1)).replace(/\.0$/,"")+__u[__i][0]}}return(__b/1024).toFixed(0)+"K"},
__dkPanel=function(__d){
var __empty='<div class="mt-2 mb-1 rounded-lg border bg-card text-muted-foreground" style="padding:6px 14px;font-size:12px">未上报</div>';
if(!__d||typeof __d!="object"||!__d.servers)return __empty;
var __s=__d.servers[@SID@];
if(__s===void 0){var __n=""+Number(@SID@);if(__n!==@SID@)__s=__d.servers[__n];}
var __ttl=typeof __d.ttl_seconds=="number"?__d.ttl_seconds:900;
if(!__s||typeof __s.updated_at!="number"||Date.now()/1e3-__s.updated_at>__ttl||!Array.isArray(__s.disks)||!__s.disks.length)return __empty;
var __tu=0,__uu=0;
var __rows=__s.disks.map(function(__dd,__di){
var __tot=Number(__dd&&__dd.total)||0,__usd=Number(__dd&&__dd.used)||0;
__tu+=__tot;__uu+=__usd;
var __pct=__tot>0?Math.min(100,__usd/__tot*100):0;
var __mnt=String(__dd&&__dd.mount||"").replace(/^\/mnt\//,"");
var __bg=__pct>=95?"#e03e3e":__pct>=90?"#fc8d59":__pct>=80?"#fee08b":__pct>=60?"#91cf60":"#1a9850";
return '<div style="display:flex;align-items:center;gap:14px">'
+'<div class="font-medium" style="width:120px;text-align:center;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">'+__dkEsc(__mnt||"?")+'</div>'
+'<div class="bg-muted" style="flex:1;position:relative;height:26px;border-radius:8px;overflow:hidden">'
+'<div style="position:absolute;left:0;top:0;bottom:0;width:'+__pct.toFixed(1)+'%;background:'+__bg+'"></div>'
+'<div class="dk-bar-label" style="position:absolute;inset:0;display:flex;align-items:center;justify-content:center;gap:5px;font-size:12px;font-weight:500;font-variant-numeric:tabular-nums">可用 <b>'+__dkFmt(__tot-__usd)+'</b><span style="opacity:.7">·</span>总 <b>'+__dkFmt(__tot)+'</b></div>'
+'</div></div>'
}).join("");
return '<div class="mt-2 mb-1 w-full rounded-lg border bg-card text-card-foreground" style="padding:10px 14px 12px;font-size:12px">'
+'<style>.dk-bar-label{color:#0c0a09;text-shadow:0 0 4px rgba(255,255,255,.95),0 1px 2px rgba(255,255,255,.9)}.dark .dk-bar-label{color:#fff;text-shadow:0 0 4px rgba(0,0,0,.6),0 1px 2px rgba(0,0,0,.6)}</style>'
+'<div class="flex items-baseline gap-2 mb-2"><span class="font-semibold">磁盘明细</span><span class="text-muted-foreground tabular-nums">'+__s.disks.length+' 块 · 可用 '+__dkFmt(__tu-__uu)+' / 总 '+__dkFmt(__tu)+'</span></div>'
+'<div style="display:flex;flex-direction:column;gap:6px">'+__rows+'</div></div>'
};
@RN@.useEffect(function(){__dkFetch()},[]);
@RN@.useEffect(function(){
var __host=document.querySelector('[data-dk-host="'+@SID@+'"]');
if(!__dkO){if(__host)__host.innerHTML="";return}
if(!__host){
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
},[__dkO,__dkD]);
@RN@.useEffect(function(){
return function(){var __h=document.querySelector('[data-dk-host="'+@SID@+'"]');if(__h)__h.remove()}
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
             '#1a9850', '#fee08b', '#fc8d59', '#91cf60', '#e03e3e', 'bg-muted', 'bg-card', 'dk-bar-label', 'cursor-pointer', 'serverDetail.disk', '__gmU']
missing = [t for t in must_have if t not in JS]
if missing:
    sys.exit(f"FATAL: post-patch verification failed, missing tokens: {missing}")

sys.stdout.write(JS)
sys.stderr.write(f"[user-frontend-disk] 2 edits applied, {len(JS)-orig_len:+d} bytes, "
                 f"jsx={J} fmt={F} react={RN} sid={SID} card={C}/{CC}\n")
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
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '__dkPanel' '/disk-usage.json' 'cache:"no-store"' '__gmU' '未上报' 'data-dk-host'; do
    if ! grep -qF "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done

echo "[user-frontend-disk] OK — patched ($(wc -c <"$JS") bytes): $JS"
