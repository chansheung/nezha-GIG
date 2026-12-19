#!/usr/bin/env bash
# =============================================================================
# rpc-remove-geoip.sh — 移除面板侧 GeoIP (MaxMind) 查询与 pkg/geoip 包
# -----------------------------------------------------------------------------
# 背景: 上游 v2.0.3 的 pkg/geoip 用 //go:embed 内嵌 5 字节 "stub\n" 占位库，
#   maxminddb.FromBytes 必然失败 → agent 每次上报 IP 都打一条
#   "NEZHA>> geoip.Lookup: error opening database: invalid MaxMind DB file"
#   （journal 61 天 141 条；查询恒失败 → country_code 一直为空；DDNS / IP
#   变更通知 / 告警文案只用 GeoIP.IP，与国家码无关）。
#
# 用法（源码树根目录运行；Dockerfile builder 阶段 WORKDIR=/src）:
#   rpc-remove-geoip.sh nezha [go-file]   第 0 层: ReportGeoIP 去 Lookup
#   rpc-remove-geoip.sh pkg               第 1 层: 删 pkg/geoip + 依赖行
#
# 纪律（与 user-frontend-localize.sh 同一套）:
#   * 每个锚点"全文恰好匹配 1 次"，失配立即非零退出，绝不静默跳过/WARNING；
#   * 删 use6 变量与 geoipx/"net" import 前先断言"其余全文零引用"，
#     防止误删仍被使用的符号；
#   * 禁止 go mod tidy / go get / go mod download / go mod vendor ——
#     依赖只能"计数断言 + 定点删行"（go build 默认 -mod=readonly 兜底校验）；
#   * 改写后 gofmt -l 必须为空（断言，不用 gofmt -w 掩盖问题）；
#   * 不做幂等: 每次构建都是新 clone，二次运行按 FAIL 处理。
# =============================================================================
set -euo pipefail

MODE="${1:-}"

usage() {
    echo "usage: $0 <nezha|pkg> [go-file]   (run from the source tree root)" >&2
    exit 2
}

[ -n "$MODE" ] || usage

case "$MODE" in
# =============================================================================
# 第 0 层 —— service/rpc/nezha.go: ReportGeoIP 移除 MaxMind 查询
# =============================================================================
nezha)
    FILE="${2:-service/rpc/nezha.go}"
    if [ ! -f "$FILE" ]; then
        echo "ERROR: go file not found: $FILE" >&2
        exit 2
    fi
    command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required" >&2; exit 3; }
    command -v gofmt  >/dev/null 2>&1 || { echo "ERROR: gofmt is required" >&2; exit 3; }

    echo "[rpc-remove-geoip] nezha: patching $FILE ($(wc -c <"$FILE") bytes)"
    TMP="$(mktemp "${FILE}.rmgeoip.XXXXXX")"
    trap 'rm -f "$TMP"' EXIT

    # heredoc 'PYEOF' 加引号 → 阻止 shell 对 $ ` \ 等的展开，原样喂给 python
    python3 - "$FILE" >"$TMP" <<'PYEOF'
import re, sys

path = sys.argv[1]
src = open(path, encoding="utf-8").read()
orig_len = len(src)

def die(msg):
    sys.exit("FATAL: " + msg)

# --- 锚点 1: 整段查询代码（注释 + 选址 + Lookup + 日志 + CountryCode 赋值）---
# 首行注释原文为 "根据内置数据库查询 IP 地理位置"（用 [^\n]* 泛匹配注释内容，
# 其余各行均为逐字节字面锚点；整段必须恰好匹配 1 次）。
BLOCK_RE = re.compile(
    r"\t//[^\n]*\n"
    r"\tvar ip string\n"
    r"\tif geoip\.IP\.IPv6Addr != \"\" && \(use6 \|\| geoip\.IP\.IPv4Addr == \"\"\) \{\n"
    r"\t\tip = geoip\.IP\.IPv6Addr\n"
    r"\t\} else \{\n"
    r"\t\tip = geoip\.IP\.IPv4Addr\n"
    r"\t\}\n"
    r"\n"
    r"\tnetIP := net\.ParseIP\(ip\)\n"
    r"\tlocation, err := geoipx\.Lookup\(netIP\)\n"
    r"\tif err != nil \{\n"
    r"\t\tlog\.Printf\(\"NEZHA>> geoip\.Lookup: %v\", err\)\n"
    r"\t\}\n"
    r"\tgeoip\.CountryCode = location\n"
    r"\n"
)
src, n = BLOCK_RE.subn("", src)
if n != 1:
    die("GeoIP lookup block: expected exactly 1 match, found %d — upstream drifted?" % n)

# --- 锚点 2: 返回值不再携带国家码（location 已删；country_code 恒空与现网逐字节一致）---
RET_OLD = '\treturn &pb.GeoIP{Ip: nil, CountryCode: location, DashboardBootTime: singleton.DashboardBootTime}, nil\n'
RET_NEW = '\treturn &pb.GeoIP{Ip: nil, DashboardBootTime: singleton.DashboardBootTime}, nil\n'
if src.count(RET_OLD) != 1:
    die("return statement anchor: expected exactly 1 match, found %d" % src.count(RET_OLD))
src = src.replace(RET_OLD, RET_NEW, 1)

# --- 锚点 3: use6 声明（唯一使用点在被删块内；剩余全文应只剩这一行）---
USE6_DECL = '\tuse6 := r.GetUse6()\n'
if src.count(USE6_DECL) != 1:
    die("use6 declaration anchor: expected exactly 1 match, found %d" % src.count(USE6_DECL))
if src.count("use6") != 1:
    die("use6 still referenced outside the removed block — cannot delete declaration")
src = src.replace(USE6_DECL, "", 1)

# --- 锚点 4: geoipx import（其余引用已删，全文应只剩 import 行）---
GEOIPX_IMPORT = '\tgeoipx "github.com/nezhahq/nezha/pkg/geoip"\n'
if src.count(GEOIPX_IMPORT) != 1:
    die("geoipx import anchor: expected exactly 1 match, found %d" % src.count(GEOIPX_IMPORT))
if src.count("geoipx") != 1:
    die("geoipx still referenced outside the import line — cannot delete import")
src = src.replace(GEOIPX_IMPORT, "", 1)

# --- 锚点 5: "net" import（net.ParseIP 是唯一使用点且已随块删除）---
if re.search(r"\bnet\.", src):
    die('"net" is still used outside the removed block — import must stay')
NET_IMPORT = '\t"net"\n'
if src.count(NET_IMPORT) != 1:
    die('"net" import anchor: expected exactly 1 match, found %d' % src.count(NET_IMPORT))
src = src.replace(NET_IMPORT, "", 1)

# --- 后置断言: 阴性零残留 / 阳性代码路径齐全 ---
for bad in ("geoipx", "geoip.Lookup", "netIP", "net.ParseIP", "use6"):
    if bad in src:
        die("post-check: %r still present after patch" % bad)
for need in ("UpdateDDNS", "EnableIPChangeNotification", "ReportGeoIP",
             "DashboardBootTime", "SendNotification", "server.GeoIP = &geoip"):
    if need not in src:
        die("post-check: required code path %r is missing after patch" % need)

sys.stdout.write(src)
sys.stderr.write("[rpc-remove-geoip] nezha: lookup block + use6 + geoipx/net imports "
                 "removed, return country code dropped, %d bytes removed\n"
                 % (orig_len - len(src)))
PYEOF

    chmod --reference="$FILE" "$TMP" 2>/dev/null || chmod 644 "$TMP"
    mv -f "$TMP" "$FILE"
    trap - EXIT

    # --- gofmt 断言: 改写后必须仍为 gofmt-clean（不做 -w 掩盖）---
    FMT="$(gofmt -l "$FILE")"
    if [ -n "$FMT" ]; then
        echo "ERROR: $FILE is not gofmt-clean after patch: $FMT" >&2
        exit 7
    fi
    echo "[rpc-remove-geoip] nezha: OK — $FILE patched, gofmt-clean, DDNS/IP-change/RPC contract kept"
    ;;

# =============================================================================
# 第 1 层 —— 删 pkg/geoip 包 + go.mod/go.sum 定点删行
# =============================================================================
pkg)
    command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required" >&2; exit 3; }
    if [ ! -f go.mod ] || [ ! -f go.sum ]; then
        echo "ERROR: go.mod / go.sum not found in cwd (run from source tree root)" >&2
        exit 2
    fi
    if [ ! -d pkg/geoip ]; then
        echo "ERROR: pkg/geoip not found (nothing to remove — already patched?)" >&2
        exit 2
    fi

    # 保险: 删除前确认目录内恰好是 geoip.go + geoip.db 两个文件（防误删）
    if [ "$(ls -A pkg/geoip | wc -l)" != "2" ] \
       || [ ! -f pkg/geoip/geoip.go ] || [ ! -f pkg/geoip/geoip.db ]; then
        echo "ERROR: pkg/geoip contents unexpected (expected exactly geoip.go + geoip.db):" >&2
        ls -la pkg/geoip >&2 || true
        exit 6
    fi

    echo "[rpc-remove-geoip] pkg: before: pkg/geoip = {geoip.go, geoip.db}, go.mod maxminddb lines = $(grep -c 'oschwald/maxminddb-golang' go.mod || true), go.sum = $(grep -c 'oschwald/maxminddb-golang' go.sum || true)"

    python3 - <<'PYEOF'
import sys

def die(msg):
    sys.exit("FATAL: " + msg)

def read_lines(p):
    with open(p, encoding="utf-8") as f:
        return f.read().splitlines(keepends=True)

# go.mod: oschwald/maxminddb-golang 恰好 1 行（require 行）
mod = read_lines("go.mod")
mod_hits = [i for i, l in enumerate(mod) if "github.com/oschwald/maxminddb-golang" in l]
if len(mod_hits) != 1:
    die("go.mod: expected exactly 1 maxminddb-golang require line, found %d" % len(mod_hits))
del mod[mod_hits[0]]

# go.sum: 恰好 2 行（模块 zip hash + go.mod hash）
sm = read_lines("go.sum")
sm_hits = [i for i, l in enumerate(sm) if "github.com/oschwald/maxminddb-golang" in l]
if len(sm_hits) != 2:
    die("go.sum: expected exactly 2 maxminddb-golang lines, found %d" % len(sm_hits))
for i in sorted(sm_hits, reverse=True):
    del sm[i]

with open("go.mod", "w", encoding="utf-8") as f:
    f.write("".join(mod))
with open("go.sum", "w", encoding="utf-8") as f:
    f.write("".join(sm))
sys.stderr.write("[rpc-remove-geoip] pkg: go.mod -1 line, go.sum -2 lines (oschwald/maxminddb-golang)\n")
PYEOF

    rm -rf pkg/geoip

    # --- 后置断言 ---
    if [ -e pkg/geoip ]; then
        echo "ERROR: pkg/geoip still exists after removal" >&2
        exit 8
    fi
    if grep -q 'maxminddb' go.mod || grep -q 'maxminddb' go.sum; then
        echo "ERROR: maxminddb residue remains in go.mod/go.sum" >&2
        exit 9
    fi
    if grep -rq 'nezha/pkg/geoip' --include='*.go' .; then
        echo "ERROR: Go files still import nezha/pkg/geoip:" >&2
        grep -rn 'nezha/pkg/geoip' --include='*.go' . >&2 || true
        exit 10
    fi
    echo "[rpc-remove-geoip] pkg: OK — pkg/geoip removed, no Go importer remains, go.mod/go.sum clean"
    ;;
*)
    usage
    ;;
esac
