#!/usr/bin/env bash
# =============================================================================
# rpc-gpu-per-card.sh — service/rpc/nezha.go: ReportSystemState 向 TSDB 传入每卡 GPU
# -----------------------------------------------------------------------------
# 背景: 上游 v2.0.3 的 ReportSystemState 把 innerState.GPU（[]float64，每卡一个）
#   取最大值 maxGPU 写成单条序列 nezha_server_gpu{server_id}，没有卡号 → 多卡机器
#   前端历史视图（1 天/7 天/30 天）每张卡的曲线都是"最高卡"，完全相同。
#   本补丁在 ServerMetrics 字面量里追加 `GPUs: innerState.GPU,`，由整文件覆盖的
#   pkg/tsdb/writer.go 写成 nezha_server_gpu_card{server_id, gpu_index=i}
#   （旧序列 nezha_server_gpu 保留，单卡机器照旧）；接口侧 gpu_<N> 由
#   cmd/dashboard/controller/server.go 处理（Dockerfile 对应 COPY 步骤）。
#
# 用法（源码树根目录运行；Dockerfile builder 阶段 WORKDIR=/src）:
#   rpc-gpu-per-card.sh <go-file>        例: service/rpc/nezha.go
#
# 纪律（与 rpc-remove-geoip.sh 同一套）:
#   * 顺序守卫: 文件仍含 geoipx → geoip 补丁未先跑 → 失败退出（两者改同一文件，
#     geoip 补丁是整段锚定删除，必须先于本补丁）；
#   * 锚点 "\t\t\t\tGPU:            maxGPU,"（4 tab 缩进 + 16 列对齐）全文恰好 1 次，
#     缺失/不唯一立即非零退出，绝不静默跳过；
#   * 已含 "GPUs:" → 退出 9（不幂等：每次构建都是新 clone，二次运行按 FAIL 处理）；
#   * 必须有 gofmt（缺失即失败退出，不静默跳过）；改写后 gofmt -l 非空 → 退出 7，
#     禁止 gofmt -w 掩盖问题；
#   * 原子写回: python3 写临时文件 → gofmt 断言 → mv -f。
# 退出码: 2 用法/文件不存在; 3 缺 python3/gofmt; 7 改写后非 gofmt-clean;
#   9 幂等守卫冲突（已含 GPUs:）; 其它顺序/锚点/后置断言失败 → 1。
# =============================================================================
set -euo pipefail

FILE="${1:-}"
if [ -z "$FILE" ]; then
    echo "usage: $0 <go-file>   (run from the source tree root, e.g. service/rpc/nezha.go)" >&2
    exit 2
fi
if [ ! -f "$FILE" ]; then
    echo "ERROR: go file not found: $FILE" >&2
    exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required" >&2; exit 3; }
command -v gofmt  >/dev/null 2>&1 || { echo "ERROR: gofmt is required (run inside the golang builder image)" >&2; exit 3; }

# 顺序守卫: geoip 补丁必须先跑
if grep -q 'geoipx' "$FILE"; then
    echo "ERROR: $FILE still contains 'geoipx' — rpc-remove-geoip.sh nezha has not been applied yet; run it first (order guard)" >&2
    exit 1
fi

# 幂等守卫（不幂等）
if grep -q 'GPUs:' "$FILE"; then
    echo "ERROR: $FILE already contains 'GPUs:' — per-card GPU patch already applied; refusing to re-run on an already-patched file (exit 9)" >&2
    exit 9
fi

echo "[rpc-gpu-per-card] patching $FILE ($(wc -c <"$FILE") bytes)"

TMP="$(mktemp "${FILE}.gpucard.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

# heredoc 'PYEOF' 加引号 → 阻止 shell 展开，原样喂给 python
python3 - "$FILE" >"$TMP" <<'PYEOF'
import sys

path = sys.argv[1]
src = open(path, encoding="utf-8").read()
orig_len = len(src)

def die(msg):
    sys.exit("FATAL: " + msg)

# 锚点: ReportSystemState 里 tsdb.ServerMetrics 字面量的 GPU 行 —— 4 个 tab 缩进
# （函数体 if 块内的复合字面量字段），"GPU:" 后 12 个空格使值对齐到第 16 列。
# 必须恰好 1 次；缺失即上游漂移。
ANCHOR = "\t\t\t\tGPU:            maxGPU,\n"
n = src.count(ANCHOR)
if n != 1:
    die("GPU line anchor: expected exactly 1 match, found %d — upstream drifted?" % n)
if "GPUs:" in src:
    die("GPUs: already present — refusing to re-run")

# 新行: 同缩进，"GPUs:" 后 11 个空格同样对齐到第 16 列，紧跟在 GPU 行之后
REPL = ANCHOR + "\t\t\t\tGPUs:           innerState.GPU,\n"
src = src.replace(ANCHOR, REPL, 1)

# --- 后置断言 ---
if src.count("GPUs:") != 1:
    die("post-check: expected exactly 1 'GPUs:', found %d" % src.count("GPUs:"))
if src.count("\t\t\t\tGPUs:           innerState.GPU,\n") != 1:
    die("post-check: GPUs line not in the expected aligned form")
if src.count(ANCHOR) != 1:
    die("post-check: original 'GPU: maxGPU,' line must stay intact exactly once")
if src.count("WriteServerMetrics") != 1:
    die("post-check: expected exactly 1 WriteServerMetrics call, found %d" % src.count("WriteServerMetrics"))
for need in ("maxGPU := 0.0", "for _, g := range innerState.GPU", "if g > maxGPU {"):
    if need not in src:
        die("post-check: maxGPU computation %r must stay" % need)
if "geoipx" in src:
    die("post-check: geoipx present after patch")

sys.stdout.write(src)
sys.stderr.write("[rpc-gpu-per-card] 'GPUs: innerState.GPU,' appended after 'GPU: maxGPU,', %d bytes added\n"
                 % (len(src) - orig_len))
PYEOF

# --- gofmt 断言: 在 mv 之前对临时文件做，失败则原文件不动 ---
FMT="$(gofmt -l "$TMP")"
if [ -n "$FMT" ]; then
    echo "ERROR: patched output is not gofmt-clean (gofmt -l): $FMT — diff follows" >&2
    gofmt -d "$TMP" >&2 || true
    exit 7
fi

chmod --reference="$FILE" "$TMP" 2>/dev/null || chmod 644 "$TMP"
mv -f "$TMP" "$FILE"
trap - EXIT

# --- 落盘后再核一次 ---
if [ "$(grep -c 'GPUs:' "$FILE")" != "1" ]; then
    echo "ERROR: GPUs: count != 1 after patch" >&2
    exit 1
fi
if [ -n "$(gofmt -l "$FILE")" ]; then
    echo "ERROR: $FILE is not gofmt-clean after patch" >&2
    exit 7
fi

echo "[rpc-gpu-per-card] OK — $FILE patched, gofmt-clean, GPU: maxGPU kept + GPUs: innerState.GPU added"
