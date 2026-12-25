#!/usr/bin/env bash
# =============================================================================
# user-frontend-units.sh — 用户前端字节单位统一为短字母 B/K/M/G/T/P/E/Z/Y
# -----------------------------------------------------------------------------
# 给 user-dist 的主 JS bundle 打两处增量补丁（用户要求，2026-12-25）：
#   1. 唯一的字节大小格式化函数 H(n,e=2)（1024 进制、最多两位小数、去尾零）：
#      单位表 ["Bytes","KiB","MiB","GiB","TiB","PiB","EiB","ZiB","YiB"]
#      → ["B","K","M","G","T","P","E","Z","Y"]，零值 "0 Bytes" → "0 B"。
#      首页卡片（内存 / 磁盘 / 流量 / 速度）、详情页内存卡、显卡卡、概览区
#      小卡片、分盘明细都经由 H()，一处改完全站生效。
#   2. 速度单位统一带 B：卡片头部 / 首页卡片 / 纵轴的模板字符串
#      `${...}K/s` `${...}M/s` `${...}G/s` → `KB/s` `MB/s` `GB/s`，首页顶部
#      「网络」统计的 H(x)+"/s" → H(x)+"B/s"；网络图悬停提示的 " MB/s" 原样保留
#      （用户要求：速度单位保留 MB/s、KB/s 写法）。
#   国家代码 "GB"/"GBR" 等与单位无关，不碰。管理后台是另一份 bundle，不在范围。
#
# 设计（与其它 user-frontend-*.sh 同一套约定）：
#   * 前置：短单位表未在；__dkChipLine / __trLine / __ldLine / __dkPanel /
#     __tpPanel / __gmU 与 Oa(n,"gpu_"+e,m,p) 必须都在 —— 排在补丁链最后；
#   * H 的压缩变量名全部用捕获组，不硬编码；各替换都断言数量；
#   * 幂等（以 H 的零值分支 return"0 B"; 为标记）；node --check 失败 exit 7
#     且原文件不动；mktemp + trap + mv -f；
#   * 补丁后断言文件里不再出现 "Bytes"/"KiB"/"MiB"/"GiB"/"TiB"/"PiB"/"EiB"
#     与单字母速度单位 `[KMG]/s`，且 " MB/s" 仍在。
#
# 用法： user-frontend-units.sh <path-to-index.HASH.js>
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

# 幂等标记用 H 里的零值分支，而不是短单位表（transfer 补丁的 __trFmt 也含同样的表）
if grep -qF 'return"0 B";' "$JS"; then
    echo "[user-frontend-units] already patched, skipping: $JS"
    exit 0
fi

for tok in '__dkChipLine' '__trLine' '__ldLine' '__dkPanel' '__tpPanel' '__gmU' 'Oa(n,"gpu_"+e,m,p)'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: prerequisite patch token $tok not present in $JS — run the earlier user-frontend patches first (exit 5)" >&2
        exit 5
    fi
done

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-units] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.units.XXXXXX")"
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

# 锚点 H：字节格式化函数（压缩名全部捕获）
pat_H = (r'function (\w+)\((\w+),(\w+)=2\)\{if\(!\+\2\)return"0 Bytes";'
         r'const (\w+)=1024,(\w+)=\3<0\?0:\3,(\w+)=\["Bytes","KiB","MiB","GiB","TiB","PiB","EiB","ZiB","YiB"\],'
         r'(\w+)=Math\.floor\(Math\.log\(\2\)/Math\.log\(\4\)\);'
         r'return`\$\{parseFloat\(\(\2/\4\*\*\7\)\.toFixed\(\5\)\)\} \$\{(\w+)\[\7\]\}\`\}')
mH = one(pat_H, "H (byte formatter)")
if mH.group(8) != mH.group(6):
    die("H: unit array variable %r != indexed variable %r" % (mH.group(6), mH.group(8)))
H_new = JS[mH.start():mH.end()]
H_new = H_new.replace('return"0 Bytes";', 'return"0 B";', 1)
H_new = H_new.replace('["Bytes","KiB","MiB","GiB","TiB","PiB","EiB","ZiB","YiB"]', '["B","K","M","G","T","P","E","Z","Y"]', 1)
if H_new.count('"0 B"') != 1 or H_new.count('["B","K","M","G","T","P","E","Z","Y"]') != 1:
    die("H: replacement did not apply cleanly")

# 锚点 T：网络图悬停提示 " MB/s" —— 只断言存在、不改动
mT = one(r'children:\[Number\((\w+)\)\.toFixed\(2\)," MB/s"\]', "T (network tooltip unit, kept)")

# 速度模板字符串：`${<expr>}K/s` 等 → `KB/s` / `MB/s` / `GB/s`（纵轴的 `${v.toFixed(0)}M/s` 一起覆盖）
speed_re = re.compile(r'`\$\{([^`{}]+)\}([KMG])/s`')
# 首页顶部「网络」统计：H(x),"/s" → H(x),"B/s"
sum_re = re.compile(r'\bH\((\w+)\),"/s"\]')

# 先替换 H（位置已知），再在整串上做速度替换（H 的新文本不含速度模板，互不影响）
JS = JS[:mH.start()] + H_new + JS[mH.end():]
speed_hits = speed_re.findall(JS)
if len(speed_hits) < 19:
    die("speed templates: expected at least 19 `${...}[KMG]/s` templates, found %d — layout changed" % len(speed_hits))
JS = speed_re.sub(lambda m: '`${%s}%sB/s`' % (m.group(1), m.group(2)), JS)
sum_hits = sum_re.findall(JS)
if len(sum_hits) != 2:
    die("homepage summary speed: expected exactly 2 H(x),\"/s\" sites, found %d — layout changed" % len(sum_hits))
JS = sum_re.sub(lambda m: 'H(%s),"B/s"]' % m.group(1), JS)

for t in ('"Bytes"', '"KiB"', '"MiB"', '"GiB"', '"TiB"', '"PiB"', '"EiB"', '"ZiB"', '"YiB"'):
    if t in JS:
        die("post-patch: unit literal %r still present" % t)
if speed_re.search(JS):
    die("post-patch: a single-letter speed template `${...}[KMG]/s` is still present")
if JS.count('" MB/s"') != 1:
    die("post-patch: expected the network tooltip unit \" MB/s\" to be kept exactly once")
must_have = ['"0 B"', '["B","K","M","G","T","P","E","Z","Y"]', '" MB/s"', '"B/s"]', 'KB/s`', 'MB/s`', 'GB/s`',
             '__dkChipLine', '__trLine', '__ldLine', '__dkPanel', '__tpPanel', '__gmU', 'Oa(n,"gpu_"+e,m,p)']
missing = [t for t in must_have if t not in JS]
if missing:
    die("post-patch verification failed, missing tokens: %r" % (missing,))
if ('function ' + mH.group(1) + '(') not in JS:
    die("post-patch: formatter function lost")

sys.stdout.write(JS)
sys.stderr.write("[user-frontend-units] edits applied: H unit table + zero case; %d speed templates → KB/s·MB/s·GB/s; "
                 "2 homepage summary sites → B/s; tooltip MB/s kept; %d bytes; fn=%s\n"
                 % (len(speed_hits), len(JS) - orig_len, mH.group(1)))
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-units.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-units] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in '"0 B"' '["B","K","M","G","T","P","E","Z","Y"]' '" MB/s"' '"B/s"]' 'KB/s`' 'MB/s`' 'GB/s`' '__dkChipLine'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done
if grep -qE '"(KiB|MiB|GiB|TiB|PiB|EiB|Bytes)"' "$JS" || grep -qE '`\$\{[^}]+\}[KMG]/s`' "$JS"; then
    echo "ERROR: post-patch check failed: an iB unit or a single-letter speed template is still present in $JS" >&2
    exit 4
fi

echo "[user-frontend-units] OK — patched ($(wc -c <"$JS") bytes): $JS"
