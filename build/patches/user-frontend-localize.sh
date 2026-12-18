#!/usr/bin/env bash
# =============================================================================
# user-frontend-localize.sh — 首页 CDN 样式表本地化补丁
# -----------------------------------------------------------------------------
# 把 user-dist/index.html 里两个 fastly.jsdelivr.net 样式表 <link> 改写为同源
# /vendor/** 路径；CSS 及其依赖（flag-icons 的 540 个 SVG、font-logos 的 3 个
# 字体文件）由 build/assets/user-dist/vendor/ 经 Dockerfile 的 assets COPY
# 步骤进入 user-dist（内容镜像自 CDN 当前版本，逐字节一致）。
#   * 锚点：两条完整 <link ... /> 行（URL 精确到版本号），各自必须恰好出现
#     1 次 —— 失配立即 FAIL，上游 index.html 变化在构建期暴露，绝不静默跳过。
#   * 幂等：已本地化（无 jsdelivr 引用且两条本地 <link> 齐全）则跳过。
#   * 改写后断言：index.html 不再含 "jsdelivr"；本地 <link> 齐全；vendor
#     CSS/字体/SVG 目录就位、数量齐全。
#
# 用法： user-frontend-localize.sh <user-dist-dir>
# =============================================================================
set -euo pipefail

DIST="${1:-}"
if [ -z "$DIST" ]; then
    echo "ERROR: usage: $0 <user-dist-dir>" >&2
    exit 2
fi
HTML="$DIST/index.html"
if [ ! -f "$HTML" ]; then
    echo "ERROR: index.html not found: $HTML" >&2
    exit 2
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

# --- 已本地化则跳过（幂等，便于 Docker layer cache / 重复运行） ---
if ! grep -q 'jsdelivr' "$HTML" \
   && grep -qF '/vendor/flag-icons/flag-icons.min.css' "$HTML" \
   && grep -qF '/vendor/font-logos/font-logos.css' "$HTML"; then
    echo "[user-frontend-localize] already localized, skipping: $HTML"
    exit 0
fi

echo "[user-frontend-localize] patching: $HTML ($(wc -c <"$HTML") bytes)"

TMP="$(mktemp "${HTML}.localize.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

# heredoc 'PYEOF' 加引号 → 阻止 shell 对 $ ` \ 等的展开，原样喂给 python
python3 - "$HTML" >"$TMP" <<'PYEOF'
import re, sys

path = sys.argv[1]
HTML = open(path, encoding="utf-8").read()
orig_len = len(HTML)

LINK1 = r'<link rel="stylesheet" href="https://fastly\.jsdelivr\.net/gh/lipis/flag-icons@7\.0\.0/css/flag-icons\.min\.css"\s*/>'
LINK2 = r'<link rel="stylesheet" href="https://fastly\.jsdelivr\.net/npm/font-logos@1/assets/font-logos\.css"\s*/>'
R1 = '<link rel="stylesheet" href="/vendor/flag-icons/flag-icons.min.css" />'
R2 = '<link rel="stylesheet" href="/vendor/font-logos/font-logos.css" />'

for pat, repl, name in [(LINK1, R1, "flag-icons"), (LINK2, R2, "font-logos")]:
    HTML, n = re.subn(pat, repl, HTML)
    if n != 1:
        sys.exit("FATAL: %s jsdelivr <link> anchor: expected exactly 1 match, found %d — "
                 "upstream index.html changed or already localized" % (name, n))

if "jsdelivr" in HTML:
    sys.exit("FATAL: residual jsdelivr reference remains after rewrite")

sys.stdout.write(HTML)
sys.stderr.write("[user-frontend-localize] 2 links rewritten, %+d bytes\n" % (len(HTML) - orig_len))
PYEOF

chmod --reference="$HTML" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$HTML"
trap - EXIT

# --- 后置断言：本地 <link> 齐全、无 jsdelivr、vendor 资产就位且数量齐全 ---
grep -qF '/vendor/flag-icons/flag-icons.min.css' "$HTML"
grep -qF '/vendor/font-logos/font-logos.css' "$HTML"
if grep -q 'jsdelivr' "$HTML"; then
    echo "ERROR: jsdelivr still referenced in $HTML" >&2
    exit 4
fi
for f in flag-icons/flag-icons.min.css font-logos/font-logos.css \
         font-logos/font-logos.woff font-logos/font-logos.woff2 font-logos/font-logos.ttf; do
    if [ ! -s "$DIST/vendor/$f" ]; then
        echo "ERROR: vendor asset missing or empty: $DIST/vendor/$f" >&2
        exit 5
    fi
done
N43=$(ls "$DIST/vendor/flags/4x3" 2>/dev/null | wc -l)
N11=$(ls "$DIST/vendor/flags/1x1" 2>/dev/null | wc -l)
if [ "$N43" -ne 270 ] || [ "$N11" -ne 270 ]; then
    echo "ERROR: vendor flags incomplete: 4x3=$N43 1x1=$N11 (expected 270/270)" >&2
    exit 6
fi

echo "[user-frontend-localize] OK — index.html now serves /vendor stylesheets locally; flags 4x3=$N43 1x1=$N11"
