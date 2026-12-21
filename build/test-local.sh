#!/usr/bin/env bash
# =============================================================================
# test-local.sh — 在本地副本树上重放 Dockerfile 的 Go 侧补丁链并跑 Go 单测
# -----------------------------------------------------------------------------
# 把上游 v2.0.3 浅克隆（默认 /tmp/nezha-v203-src，只读）复制到 /tmp/nezha-v203-patched，
# 按 build/Dockerfile 的 Go 侧顺序应用补丁并复制对应的 grep 断言：
#   controller.go → rule.go → gin_writer_wrapper.go → rpc-remove-geoip.sh nezha
#   → rpc-remove-geoip.sh pkg → server.go / writer.go / query.go → rpc-gpu-per-card.sh
#   → 两个 _test.go（go build 忽略，仅供测试）
# 然后在 golang:1.26-bookworm 容器里：
#   swag init（go install 经 GOPROXY / git url.insteadOf 同 Dockerfile）
#   → gofmt -l pkg/tsdb cmd/dashboard/controller service/rpc（须为空）
#   → go vet ./pkg/tsdb/ → go test ./pkg/tsdb/ ./cmd/dashboard/controller/ -count=1 -v
#
# 宿主机没有 go/gofmt —— Go 侧步骤全部在容器里跑（副本树与 build/patches 挂进去，
# 后者只读），宿主机只做编排。GOMODCACHE 用 /tmp/gomodcache bind mount 复用。
# 只操作 /tmp/nezha-v203-patched，不碰仓库工作树与 /opt/nezha。
#
# 用法： bash build/test-local.sh [repo-dir]      （默认仓库 = 本脚本上上级目录）
#   环境变量： SRC / DST / GO_IMAGE / GOMODCACHE_HOST / GOPROXY / GITHUB_PROXY
# 退出码： 任一步骤失败即非零（set -euo pipefail；容器内脚本同样 set -euo pipefail）。
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${1:-$(cd "$HERE/.." && pwd)}"
SRC="${SRC:-/tmp/nezha-v203-src}"
DST="${DST:-/tmp/nezha-v203-patched}"
GO_IMAGE="${GO_IMAGE:-golang:1.26-bookworm}"
GOMODCACHE_HOST="${GOMODCACHE_HOST:-/tmp/gomodcache}"
GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"
GITHUB_PROXY="${GITHUB_PROXY:-https://ghproxy.net}"
P="$REPO/build/patches"

[ -d "$SRC" ] || { echo "ERROR: upstream source tree not found: $SRC" >&2; exit 2; }
[ -f "$SRC/go.mod" ] || { echo "ERROR: $SRC does not look like the nezha source tree (no go.mod)" >&2; exit 2; }
[ -d "$P" ] || { echo "ERROR: patches dir not found: $P" >&2; exit 2; }
for f in controller.go rule.go gin_writer_wrapper.go server.go writer.go query.go \
         rpc-remove-geoip.sh rpc-gpu-per-card.sh tsdb_gpu_card_test.go server_gpu_test.go; do
    [ -f "$P/$f" ] || { echo "ERROR: patch file missing: $P/$f" >&2; exit 2; }
done
command -v docker >/dev/null 2>&1 || { echo "ERROR: docker is required" >&2; exit 3; }

echo "=== [test-local] reset $DST from $SRC (HEAD $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo '?')) ==="
rm -rf "${DST:?}"
cp -a "$SRC" "$DST"
mkdir -p "$GOMODCACHE_HOST"

# 容器内脚本：heredoc 加引号阻止宿主机展开；通过 stdin 交给 bash -s
docker run --rm -i \
    -v "$DST":/work \
    -v "$P":/p:ro \
    -v "$GOMODCACHE_HOST":/gomodcache \
    -e GOPROXY="$GOPROXY" \
    -e GITHUB_PROXY="$GITHUB_PROXY" \
    -e GOMODCACHE=/gomodcache \
    -w /work \
    "$GO_IMAGE" bash -s <<'INNER'
set -euo pipefail
cd /work

# git url.insteadOf 与 Dockerfile 一致（go install 的 direct 回退走 ghproxy 前缀）
git config --global url."${GITHUB_PROXY}/https://github.com/".insteadOf "https://github.com/" 2>/dev/null || true

echo "=== [inner] 1/4 controller.go (security fix) ==="
cp /p/controller.go cmd/dashboard/controller/controller.go
grep -q 'OpenRoot' cmd/dashboard/controller/controller.go \
    && grep -q '"/dashboard/"' cmd/dashboard/controller/controller.go \
    && ! grep -Eq '^\s*"path"$' cmd/dashboard/controller/controller.go \
    && ! grep -q 'path\.Join' cmd/dashboard/controller/controller.go

echo "=== [inner] 2/4 rule.go (temperature alert rules) ==="
cp /p/rule.go model/rule.go
grep -q 'temperature_cpu_max' model/rule.go \
    && grep -q 'temperature_gpu_max' model/rule.go \
    && grep -q 'temperature_disk_max' model/rule.go \
    && grep -q 'maxTempByCategory' model/rule.go

echo "=== [inner] 3/4 gin_writer_wrapper.go (conditional-GET passthrough) ==="
cp /p/gin_writer_wrapper.go pkg/utils/gin_writer_wrapper.go
grep -q 'StatusNotModified' pkg/utils/gin_writer_wrapper.go \
    && grep -q 'StatusPartialContent' pkg/utils/gin_writer_wrapper.go \
    && grep -q 'StatusPreconditionFailed' pkg/utils/gin_writer_wrapper.go \
    && grep -q 'StatusRequestedRangeNotSatisfiable' pkg/utils/gin_writer_wrapper.go

echo "=== [inner] 4/4 geoip layer 0: rpc-remove-geoip.sh nezha ==="
bash /p/rpc-remove-geoip.sh nezha service/rpc/nezha.go
! grep -q 'geoipx' service/rpc/nezha.go \
    && ! grep -q 'geoip\.Lookup' service/rpc/nezha.go \
    && grep -q 'UpdateDDNS' service/rpc/nezha.go \
    && grep -q 'EnableIPChangeNotification' service/rpc/nezha.go \
    && grep -q 'ReportGeoIP' service/rpc/nezha.go \
    && grep -q 'DashboardBootTime' service/rpc/nezha.go \
    && [ -z "$(gofmt -l service/rpc/nezha.go)" ]

echo "=== [inner] geoip layer 1: rpc-remove-geoip.sh pkg ==="
bash /p/rpc-remove-geoip.sh pkg
[ ! -e pkg/geoip ] \
    && ! grep -q 'maxminddb' go.mod \
    && ! grep -q 'maxminddb' go.sum \
    && ! grep -rq 'nezha/pkg/geoip' --include='*.go' . \
    && ! grep -q 'geoipx' service/rpc/nezha.go

echo "=== [inner] per-card GPU: server.go / writer.go / query.go (whole-file) ==="
cp /p/server.go cmd/dashboard/controller/server.go
cp /p/writer.go pkg/tsdb/writer.go
cp /p/query.go pkg/tsdb/query.go
grep -q 'QueryServerGPUCard' cmd/dashboard/controller/server.go \
    && grep -q 'parseGPUCardMetric' cmd/dashboard/controller/server.go \
    && grep -q 'useLegacyGPUSeries' cmd/dashboard/controller/server.go \
    && grep -q 'gpu_N (per-card, N starts at 0)' cmd/dashboard/controller/server.go \
    && grep -q 'QueryServerGPUCard' pkg/tsdb/query.go \
    && grep -q 'queryServerMetricsFiltered' pkg/tsdb/query.go \
    && grep -q 'nezha_server_gpu_card' pkg/tsdb/writer.go \
    && grep -q 'GPUs' pkg/tsdb/writer.go \
    && grep -q 'makeServerGPUCardRow' pkg/tsdb/writer.go \
    && [ -z "$(gofmt -l cmd/dashboard/controller/server.go pkg/tsdb/writer.go pkg/tsdb/query.go)" ]

echo "=== [inner] per-card GPU: rpc-gpu-per-card.sh service/rpc/nezha.go ==="
bash /p/rpc-gpu-per-card.sh service/rpc/nezha.go
grep -q 'GPUs:' service/rpc/nezha.go \
    && ! grep -q 'geoipx' service/rpc/nezha.go \
    && [ -z "$(gofmt -l service/rpc/nezha.go)" ]

echo "=== [inner] tests: gpu_card_test.go / server_gpu_test.go ==="
cp /p/tsdb_gpu_card_test.go pkg/tsdb/gpu_card_test.go
cp /p/server_gpu_test.go cmd/dashboard/controller/server_gpu_test.go

echo "=== [inner] swag init (same as Dockerfile) ==="
go install github.com/swaggo/swag/cmd/swag@v1.16.4
swag init --pd -d cmd/dashboard -g main.go -o cmd/dashboard/docs

echo "=== [inner] gofmt -l pkg/tsdb cmd/dashboard/controller service/rpc (must be empty) ==="
FMT="$(gofmt -l pkg/tsdb cmd/dashboard/controller service/rpc)"
echo "gofmt -l output: [${FMT}]"
[ -z "$FMT" ]

echo "=== [inner] go vet ./pkg/tsdb/ ==="
go vet ./pkg/tsdb/

echo "=== [inner] go test ./pkg/tsdb/ ./cmd/dashboard/controller/ -count=1 -v ==="
go test ./pkg/tsdb/ ./cmd/dashboard/controller/ -count=1 -v

echo "=== [inner] ALL PASS ==="
INNER

echo "=== [test-local] OK — patched tree at $DST ==="
