#!/usr/bin/env bash
# =============================================================================
# user-frontend-disk.sh — 服务器详情页「磁盘」卡片二级展开菜单补丁
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打两处增量补丁，使 ServerDetailOverview 的
# 「磁盘」卡片（唯一以 t("serverDetail.disk") 为 label 的卡片）可点击：
#   1. 组件内追加 state/useEffect/渲染辅助函数 __dkPanel：
#      挂载时 GET 同源 /disk-usage.json（fetch cache:"no-store" —— 绕过
#      浏览器缓存每次完整请求，磁盘数据永不读陈旧副本），点击展开时原位
#      渲染每块盘一行
#      —— 挂载点名（去掉 /mnt/ 前缀）/ 已用 / 总量 / 百分比进度条；
#      占用 >80% 的行整行标红；无该机数据或 updated_at 超过 ttl_seconds
#      时只显示「未上报」，不渲染菜单行。
#   2. 磁盘卡片 JSX：label/value 区加 cursor-pointer + onClick 切换
#      展开/收起（再点一次收起），值旁加 ▸/▾ 指示箭头。
#
# 设计要点（与 user-frontend-vram.sh 同一套约定）：
#   * Python 正则补丁；锚点全部落在【不会被压缩】的 token 上
#     （"serverDetail.disk" 字符串字面量、className 字符串、参数名
#     server_id、useState(!1) 常量），被压缩的局部变量名（组件名、
#     disk_total 变量、jsx 命名空间、Card/CardContent 组件名、t 函数、
#     字节格式化函数、React 命名空间）用捕获组取出后回填。
#   * 每个锚点断言「恰好匹配 1 次」，不唯一立即 FAIL —— 上游 bundle
#     一旦结构变化会在构建期立即暴露，绝不静默跳过。
#   * 前置断言：VRAM 补丁（__gmU）必须已应用 —— 本补丁设计在
#     user-frontend-vram.sh 之后运行，显存面板必须保持有效。
#   * 幂等：检测到 __dkPanel 则跳过（便于 Docker layer cache / 重复运行）。
#   * 原子写回（同目录临时文件 + mv）；patcher 失败不影响原文件。
#   * 若环境有 node：写回前对补丁产物做 node --check 语法校验（ESM）。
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

# --- 已打过补丁则跳过（幂等） ---
if grep -qF '__dkPanel' "$JS"; then
    echo "[user-frontend-disk] already patched, skipping: $JS"
    exit 0
fi

# --- 前置：VRAM 补丁必须已应用（本补丁排在 user-frontend-vram.sh 之后） ---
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

# 把 patched bundle 写到 stdout，日志写到 stderr。
# heredoc 用 'PYEOF' 加引号 → 完全阻止 shell 对 $ ` \ 等的展开，原样喂给 python。
python3 - "$JS" >"$TMP" <<'PYEOF'
import re, sys

src = sys.argv[1]
JS = open(src, encoding="utf-8").read()
orig_len = len(JS)

# ---------------------------------------------------------------------------
# 锚点 A：磁盘卡片 JSX（ServerDetailOverview 组件 return 区）。
# 锚点（稳定）："serverDetail.disk" 字符串 / 各 className 字符串 / 卡片结构。
# 捕获（可压缩）：disk_total 变量、jsx 命名空间、Card/CardContent 组件名、
#                 t 函数、字节格式化函数。
# ---------------------------------------------------------------------------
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
# 卡片各处 jsx 命名空间必须一致（同一模块导入别名）
if len({gA.group(2), gA.group(4), gA.group(6), gA.group(7), gA.group(9)}) != 1:
    sys.exit("FATAL: anchor A: jsx namespace not uniform across card spans")

# ---------------------------------------------------------------------------
# 锚点 B：ServerDetailOverview 组件签名（hooks 与 __dkPanel 插入点）。
# 锚点（稳定）：参数名 server_id / hasHistory 的 useState(!1)。
# 捕获（可压缩）：组件名、server_id 别名、t 别名、useTranslation/useNavigate、
#                 hasHistory/setter、React 命名空间。
# ---------------------------------------------------------------------------
pat_fn = (r'function (\w+)\(\{server_id:(\w+)\}\)\{const\{t:(\w+)\}=(\w+)\(\),'
          r'(\w+)=(\w+)\(\),\[(\w+),(\w+)\]=(\w+)\.useState\(!1\);')
mf = list(re.finditer(pat_fn, JS))
if len(mf) != 1:
    sys.exit(f"FATAL: anchor B (component signature): expected exactly 1 match, found {len(mf)}")
SID, RN = mf[0].group(2), mf[0].group(9)
# 签名必须在磁盘卡片之前（同一组件内的先后关系）
if not mf[0].start() < gA.start():
    sys.exit("FATAL: anchor order unexpected (signature not before card)")

# ---------------------------------------------------------------------------
# 构造插入/替换文本（@X@ 占位符，规避 f-string 花括号转义错误）。
# ---------------------------------------------------------------------------
INS = (
'const[__dkO,__dkS]=@RN@.useState(!1),[__dkD,__dkSD]=@RN@.useState(null),'
'__dkFetch=()=>{fetch("/disk-usage.json",{cache:"no-store"}).then(function(__r){return __r.ok?__r.json():null})'
'.then(function(__d){__dkSD(__d)}).catch(function(){})};'
'@RN@.useEffect(()=>{__dkFetch()},[]);'
'const __dkPanel=()=>{'
'if(!__dkO)return null;'
'const __d=__dkD;'
'if(!__d||typeof __d!="object"||!__d.servers)'
'return @J@.jsx("p",{className:"text-xs text-muted-foreground",children:"未上报"});'
'let __s=__d.servers[@SID@];'
'if(__s===void 0){const __n2=""+Number(@SID@);if(__n2!==@SID@)__s=__d.servers[__n2];}'
'const __ttl=typeof __d.ttl_seconds=="number"?__d.ttl_seconds:900;'
'if(!__s||typeof __s.updated_at!="number"||Date.now()/1e3-__s.updated_at>__ttl'
'||!Array.isArray(__s.disks)||!__s.disks.length)'
'return @J@.jsx("p",{className:"text-xs text-muted-foreground",children:"未上报"});'
'return @J@.jsx("section",{className:"mt-1 flex flex-col gap-1",style:{minWidth:"340px"},'
'children:__s.disks.map(function(__dd,__di){'
'const __tot=Number(__dd&&__dd.total)||0,__usd=Number(__dd&&__dd.used)||0;'
'const __pct=__tot>0?Math.min(100,__usd/__tot*100):0;'
'const __hot=__pct>80;'
'const __mnt=String(__dd&&__dd.mount||"").replace(/^\\/mnt\\//,"");'
'const __rc=__hot?"text-red-600":"text-muted-foreground";'
'return @J@.jsxs("div",{key:__di,className:"flex items-center gap-2 w-full",children:['
'@J@.jsx("p",{className:"text-xs font-medium shrink-0 text-nowrap "+__rc,'
'style:{maxWidth:"110px",overflow:"hidden"},children:__mnt}),'
'@J@.jsx("div",{className:"flex-1 h-1.5 rounded-full overflow-hidden bg-muted",'
'children:@J@.jsx("div",{className:"h-full rounded-full "+(__hot?"bg-red-600":"bg-primary"),'
'style:{width:__pct+"%"}})}),'
'@J@.jsxs("p",{className:"text-xs text-nowrap shrink-0 "+__rc,'
'children:[@F@(__usd)," / ",@F@(__tot)]}),'
'@J@.jsx("p",{className:"text-xs text-end shrink-0 "+__rc,style:{width:"52px"},'
'children:__pct.toFixed(1)+"%"})'
']})})})};'
)
for k, v in [('@J@', J), ('@F@', F), ('@RN@', RN), ('@SID@', SID)]:
    INS = INS.replace(k, v)

NEW_CARD = (
'@DT@?@J@.jsx(@C@,{className:"rounded-[10px] bg-transparent border-none shadow-none",children:'
'@J@.jsxs(@CC@,{className:"px-1.5 py-1",children:['
'@J@.jsxs("section",{className:"flex flex-col items-start gap-0.5 cursor-pointer",'
'onClick:()=>{const __nv=!__dkO;__dkS(__nv);__nv&&__dkFetch()},children:['
'@J@.jsx("p",{className:"text-xs text-muted-foreground",children:@TT@("serverDetail.disk")}),'
'@J@.jsxs("div",{className:"text-xs",children:[@F@(@DT@)," ",'
'@J@.jsx("span",{className:"text-muted-foreground",children:__dkO?"▾":"▸"})]})'
']}),'
'__dkPanel()'
']})}):null'
)
for k, v in [('@DT@', DT), ('@J@', J), ('@C@', C), ('@CC@', CC), ('@TT@', TT), ('@F@', F)]:
    NEW_CARD = NEW_CARD.replace(k, v)

# ---------------------------------------------------------------------------
# 应用：先替换位置靠后的磁盘卡片，再在组件签名后插入（两处互不重叠，
# 且插入点在替换点之前 → 替换不影响签名锚点的再匹配）。
# ---------------------------------------------------------------------------
a0, a1 = gA.span()
JS = JS[:a0] + NEW_CARD + JS[a1:]

mf2 = list(re.finditer(pat_fn, JS))
if len(mf2) != 1:
    sys.exit("FATAL: anchor B lost after card replacement (unexpected overlap?)")
b1 = mf2[0].end()
JS = JS[:b1] + INS + JS[b1:]

# ---------------------------------------------------------------------------
# 后置校验：所有关键 token 必须存在（含 VRAM 补丁保持有效）
# ---------------------------------------------------------------------------
must_have = ['__dkPanel', '__dkO', '__dkS', '__dkD', '__dkFetch',
             '/disk-usage.json', 'cache:"no-store"', '未上报', 'text-red-600',
             'bg-muted', 'cursor-pointer', 'serverDetail.disk', '__gmU']
missing = [t for t in must_have if t not in JS]
if missing:
    sys.exit(f"FATAL: post-patch verification failed, missing tokens: {missing}")

sys.stdout.write(JS)
sys.stderr.write(f"[user-frontend-disk] 2 edits applied, {len(JS)-orig_len:+d} bytes, "
                 f"jsx={J} fmt={F} react={RN} sid={SID} card={C}/{CC}\n")
PYEOF

# ---------------------------------------------------------------------------
# 语法校验（node 可用时；Docker builder 内无 node 则跳过）
# bundle 是 ESM（顶部 import）→ --check 需按 .mjs 解析
# ---------------------------------------------------------------------------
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

# 原子替换（同目录 → 同文件系统 → rename 原子）
chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

# --- 兜底二次校验（防御深度） ---
for tok in '__dkPanel' '/disk-usage.json' 'cache:"no-store"' '__gmU' '未上报'; do
    if ! grep -qF "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done

echo "[user-frontend-disk] OK — patched ($(wc -c <"$JS") bytes): $JS"
