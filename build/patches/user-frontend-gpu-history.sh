#!/usr/bin/env bash
# =============================================================================
# user-frontend-gpu-history.sh — 显卡图表历史模式按卡查询（metric=gpu_<index>）
# -----------------------------------------------------------------------------
# 根因: user-dist 主 JS 里的显卡图表组件 x0({id:n,index:e,gpuStat:l,...,period:m})
#   实时模式用 gpu[e]（每卡各自的数据），但历史模式（1 天/7 天/30 天）统一调
#   Oa(n,"gpu",m,p) → GET /api/v1/server/{id}/metrics?metric=gpu&period=…，
#   卡号 e 根本没用上 → 后端只存"最高卡"单条序列 → 多卡机器每张卡的曲线完全相同。
#
# 修改: 把 Oa(n,"gpu",m,p) 精确替换为 Oa(n,"gpu_"+e,m,p)（恰好 1 处）。
#   接口侧（cmd/dashboard/controller/server.go 补丁）接受 gpu_<N>：多卡机器查
#   per-card 序列 nezha_server_gpu_card{gpu_index=N}；单卡机器的 gpu_0 过渡回旧序列
#   nezha_server_gpu。实时模式路径（gpu:M[e]）不动。
#
# 设计（与 user-frontend-disk.sh 同一套约定）:
#   * 前置: __gmU（VRAM 补丁）/ __dkPanel（磁盘菜单）/ __tpPanel（温度面板）必须都在
#     —— 本补丁排在它们之后叠加；
#   * 守卫锚点 `function x0({id:n,index:e,` 与 `gpu:M[e]` 各恰好 1 次 —— 证明 x0 就是
#     显卡图表组件、e 就是卡号下标，且 Oa 调用落在 x0 签名之后的紧邻范围内，
#     防止替换到别处；
#   * 幂等: 旧锚点 0 次且新锚点 1 次 → already patched 退出 0；
#     两者都 0（上游漂移 / 不是这个 bundle）或旧锚点 >1（无法确定改哪处）→ 退出 9；
#   * python3 精确替换 1 次 → 写 TMP → node --check（REQUIRE_NODE_CHECK=1 时环境里
#     必须有 node，否则 8）→ 后置 must_have 与旧锚点 0 次 → 原子 mv。
#
# 用法： user-frontend-gpu-history.sh <path-to-index.HASH.js>
#   环境开关 REQUIRE_NODE_CHECK（置为任何非 0 非空值）：要求 PATH 里必须有 node，
#   否则拒绝打补丁、以 8 退出；node 校验通过时输出
#   “[user-frontend-gpu-history] node --check OK (node vX.Y.Z)”。
# 退出码：2 用法/文件不存在；3 缺 python3；4 补丁后 token 校验失败；
#   5 前置标记（__gmU/__dkPanel/__tpPanel）缺失；7 node --check 语法校验失败（原文件不动）；
#   8 REQUIRE_NODE_CHECK 已置位但环境里没有 node；
#   9 幂等守卫冲突（旧锚点缺失或不唯一且新锚点不存在）。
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

OLD='Oa(n,"gpu",m,p)'
NEW='Oa(n,"gpu_"+e,m,p)'

# pipefail 下 grep 无匹配会返回 1，用 || true 兜住；计数以 wc 输出为准
OLD_N="$(grep -oF -- "$OLD" "$JS" | wc -l | tr -d '[:space:]' || true)"
NEW_N="$(grep -oF -- "$NEW" "$JS" | wc -l | tr -d '[:space:]' || true)"

if [ "$NEW_N" = "1" ] && [ "$OLD_N" = "0" ]; then
    echo "[user-frontend-gpu-history] already patched, skipping: $JS"
    exit 0
fi
if [ "$OLD_N" != "1" ] || [ "$NEW_N" != "0" ]; then
    if [ "$OLD_N" = "0" ] && [ "$NEW_N" = "0" ]; then
        echo "ERROR: $JS: anchor '$OLD' not found (0 matches) and '$NEW' not present either — not this bundle / upstream changed; refusing to patch (exit 9)" >&2
    else
        echo "ERROR: $JS: anchor '$OLD' found $OLD_N time(s), '$NEW' found $NEW_N time(s) — expected exactly 1 of the former and 0 of the latter on an unpatched bundle; cannot decide which occurrence to patch (exit 9)" >&2
    fi
    exit 9
fi

# 前置: 三个叠加补丁的标记都必须在（本补丁排在它们之后）
for tok in '__gmU' '__dkPanel' '__tpPanel'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: prerequisite patch token $tok not present in $JS — run user-frontend-vram.sh / user-frontend-disk.sh / user-frontend-temperature.sh first (exit 5)" >&2
        exit 5
    fi
done

if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required (install with: apt-get install -y python3)" >&2
    exit 3
fi

echo "[user-frontend-gpu-history] patching: $JS ($(wc -c <"$JS") bytes)"

TMP="$(mktemp "${JS}.gpuhist.XXXXXX")"
NODE_TMP=""
trap 'rm -f "$TMP" "$NODE_TMP"' EXIT

python3 - "$JS" >"$TMP" <<'PYEOF'
import sys

src_path = sys.argv[1]
JS = open(src_path, encoding="utf-8").read()
orig_len = len(JS)

def die(msg):
    sys.exit("FATAL: " + msg)

# 守卫锚点: 证明 x0 就是显卡图表组件、e 就是卡号下标（实时分支 gpu:M[e]）
GUARD_FN = 'function x0({id:n,index:e,'
GUARD_IDX = 'gpu:M[e]'
for g in (GUARD_FN, GUARD_IDX):
    n = JS.count(g)
    if n != 1:
        die("guard anchor %r: expected exactly 1 match, found %d — upstream bundle changed?" % (g, n))

OLD = 'Oa(n,"gpu",m,p)'
NEW = 'Oa(n,"gpu_"+e,m,p)'
old_n = JS.count(OLD)
new_n = JS.count(NEW)
if new_n == 1 and old_n == 0:
    die("already patched — should have been handled by the shell wrapper")
if old_n != 1 or new_n != 0:
    die("anchor %r: expected exactly 1 match (and 0 of %r), found old=%d new=%d" % (OLD, NEW, old_n, new_n))

# 顺序/范围旁证: Oa 调用必须落在 x0 签名之后的紧邻范围内（实际约 250 字节）
fn_pos = JS.find(GUARD_FN)
old_pos = JS.find(OLD)
if not (fn_pos < old_pos):
    die("anchor appears before the x0 component signature — unexpected layout")
if old_pos - fn_pos > 4096:
    die("anchor is %d bytes after the x0 signature — likely not inside x0" % (old_pos - fn_pos))

JS = JS.replace(OLD, NEW, 1)

must_have = [NEW, GUARD_FN, GUARD_IDX, 'gpuStat:l', 'period:m', '__gmU', '__dkPanel', '__tpPanel']
missing = [t for t in must_have if t not in JS]
if missing:
    die("post-patch verification failed, missing tokens: %r" % (missing,))
if JS.count(OLD) != 0:
    die("post-patch: old anchor still present")

sys.stdout.write(JS)
sys.stderr.write("[user-frontend-gpu-history] 1 edit applied (history metric gpu -> gpu_<index>), %d bytes, offset=%d\n"
                 % (len(JS) - orig_len, old_pos))
PYEOF

if command -v node >/dev/null 2>&1; then
    NODE_TMP="$(mktemp /tmp/user-frontend-gpu-history.syntax.XXXXXX.mjs)"
    cp "$TMP" "$NODE_TMP"
    if ! node --check "$NODE_TMP"; then
        echo "ERROR: node --check failed on patched bundle — original untouched: $JS" >&2
        exit 7
    fi
    rm -f "$NODE_TMP"
    NODE_TMP=""
    echo "[user-frontend-gpu-history] node --check OK (node $(node --version))"
fi

chmod --reference="$JS" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$JS"
trap - EXIT

for tok in 'Oa(n,"gpu_"+e,m,p)' '__gmU' '__dkPanel' '__tpPanel'; do
    if ! grep -qF -- "$tok" "$JS"; then
        echo "ERROR: post-patch token check failed for '$tok' in $JS" >&2
        exit 4
    fi
done
if grep -qF -- 'Oa(n,"gpu",m,p)' "$JS"; then
    echo "ERROR: post-patch check failed: old anchor 'Oa(n,\"gpu\",m,p)' still present in $JS" >&2
    exit 4
fi

echo "[user-frontend-gpu-history] OK — patched ($(wc -c <"$JS") bytes): $JS"
