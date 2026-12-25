# =============================================================================
# CVE-2026-53519 Targeted Security Fix — Nezha Dashboard v2.0.3
# -----------------------------------------------------------------------------
# Clones upstream v2.0.3, applies targeted fixes on top, builds Linux amd64.
# Does NOT upgrade to v2.0.13 — all v2.0.3 behavior is preserved.
#
# Vulnerability: strings.HasPrefix("/dashboard") allows /dashboard.. prefix
#                confusion → path.Join escapes admin-dist → arbitrary file read
# Fix:           trailing slash + os.OpenRoot root-anchored file access
# Reference:     GHSA-5c25-7vpj-9mqh
#
# Additional targeted fixes (see patches/):
#   - gin_writer_wrapper.go: conditional-GET/Range passthrough (304/206/412/416,
#     cache + partial-content fix)
#   - user-frontend-vram.sh / user-frontend-disk.sh: GPU 显存面板 / 磁盘二级菜单
#     (disk fetch uses cache:"no-store" — full request every time)
#   - user-frontend-temperature.sh: per-device temperature cards in server detail
#   - user-frontend-localize.sh + assets/user-dist/vendor/**: 首页
#     fastly.jsdelivr.net 样式表本地化（flag-icons + font-logos 全量镜像）
#   - rpc-remove-geoip.sh: ReportGeoIP 移除 MaxMind 查询（pkg/geoip 内嵌
#     5 字节 stub 占位库恒失败，agent 每次上报都打一条 geoip.Lookup 报错）；
#     连带删除 pkg/geoip 包与 go.mod/go.sum 的 maxminddb-golang 依赖行。
#     DDNS / IP 变更通知（只用 GeoIP.IP）与 gRPC 协议不受影响，country_code
#     恒空（与现网返回逐字节一致）
#   - 多卡机器历史视图各卡曲线相同（metric=gpu 只存最高卡一条序列）：
#     user-frontend-gpu-history.sh 让显卡图表的历史模式（1d/7d/30d）按卡请求
#     metric=gpu_<N>；rpc-gpu-per-card.sh + patches/{writer,query,server}.go 新增
#     per-card 序列 nezha_server_gpu_card{server_id,gpu_index} 与接口 gpu_<N>
#     （旧 metric=gpu 最高卡语义不变，单卡机器的 gpu_0 过渡回旧序列）
#   - user-frontend-load.sh: 详情页 CPU 图表卡头部加第二行「Load 1/5/15 · 占比」
#     （每个数按「该窗口负载 ÷ 逻辑线程数」分档变色 <50/75/100%，线程数从
#     host.cpu 字串「<型号> N Physical|Virtual Core」解析，解析不到则不着色、
#     不显示占比），并删掉概览区独立的「Load」小卡片
#   - user-frontend-transfer.sh: 详情页「网络」卡头部右侧加两行累计上传 / 下载
#     （图标列 / 右对齐数值列 / 对齐单位列，单位只取 B/K/M/G/T 首字母，1024
#     进制），并删掉概览区「上传 / 下载」两个小卡片（该行随之不再渲染）
#   - user-frontend-trim-cards.sh: 详情页图表区删掉「磁盘」「TCP/UDP」两张卡，
#     顺序改为 CPU → 内存/交换 → 网络 → 显卡（每块一张）→ 进程；概览区「磁盘」
#     小卡片补成「已用 / 总量 · 百分比」（分盘下拉不变）
#   - user-frontend-units.sh: 字节单位统一为短字母 B/K/M/G/T（改唯一的格式化函数
#     H()），速度单位统一带 B（KB/s、MB/s、GB/s；首页顶部统计 B/s），网络图悬停
#     提示的 MB/s 原样保留
# =============================================================================

ARG GOLANG_IMAGE=golang:1.26-bookworm
# node 二进制来源镜像 —— 构建期把 /usr/local/bin/node 复制进 builder，供前端
# 补丁脚本对产物做 node --check 语法校验（golang 基础镜像不带 node，此前校验
# 分支从未真正执行）。选 bookworm 变体与 golang:1.26-bookworm 同为 Debian 12，
# glibc 一致。本机无法直连 registry-1.docker.io —— 需先从镜像站拉取并 tag 成
# node:24-bookworm-slim；BuildKit 不展开 COPY --from 里的变量，故用独立的
# FROM ${NODE_IMAGE} AS node-image 阶段承载（FROM 可直接命中本地已 tag 镜像）。
ARG NODE_IMAGE=node:24-bookworm-slim
# proxy.golang.org 在本机不可达 —— 默认走国内镜像站，可通过 --build-arg 覆盖
ARG GOPROXY=https://goproxy.cn,direct
# github.com 在本机间歇性不可达 —— 默认经 ghproxy.net 代理访问 (留空=直连)
ARG GITHUB_PROXY=https://ghproxy.net

# node 二进制提供阶段 —— 仅作为 COPY --from 的来源。BuildKit（本机 docker
# driver 默认启用）不展开 COPY --from 里的 ${NODE_IMAGE} 变量（会当字面 stage
# 名解析失败），走 FROM 阶段则两种构建器都兼容；镜像已在本地 tag 时 FROM
# 直接命中本地层，无需联网。
FROM ${NODE_IMAGE} AS node-image

FROM ${GOLANG_IMAGE} AS builder

# 关键：全局 ARG (FROM 之前声明) 在 build stage 内不可见，
# 必须在此 re-declare，否则下方引用解析为空
ARG GOPROXY
ARG GITHUB_PROXY

ENV DEBIAN_FRONTEND=noninteractive \
    GOPATH=/go \
    PATH="/go/bin:${PATH}" \
    GOPROXY=${GOPROXY} \
    GITHUB_PROXY=${GITHUB_PROXY}

# 本机到 github releases 的 HTTP/2 流极不稳定 (curl: (18) HTTP/2 stream not closed cleanly)，
# 且 github.com / ghproxy 速率波动大 —— 配置 curl 强制 HTTP/1.1、自动重试，
# 并用 speed-based 超时 (仅当持续 60s 低于 1KB/s 才中止)，让慢但稳定的下载能完成
RUN printf -- '--retry 12\n--retry-delay 3\n--retry-connrefused\n--retry-all-errors\n--http1.1\n--connect-timeout 15\n--speed-limit 1024\n--speed-time 60\n' > /root/.curlrc

RUN apt-get update && apt-get install -y --no-install-recommends \
        git unzip curl ca-certificates gcc libc6-dev python3 \
    && rm -rf /var/lib/apt/lists/*

# 优先使用 host 端预下载的 yq (断点续传，最抗 github 抖动)；缺失则经代理 curl 兜底
COPY vendor/ /tmp/vendor/
RUN set -eu; \
    if [ -s /tmp/vendor/yq ]; then \
        echo "=== using pre-fetched yq from vendor/ ==="; \
        cp /tmp/vendor/yq /usr/local/bin/yq; \
    else \
        RAW="https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64"; \
        URL="${GITHUB_PROXY:+${GITHUB_PROXY}/}${RAW}"; \
        echo "=== fetching yq from $URL ==="; \
        curl -fsSL -o /usr/local/bin/yq "$URL"; \
    fi && chmod +x /usr/local/bin/yq && yq --version

WORKDIR /src

# Clone the USER'S base version (v2.0.3) — NOT v2.0.13
# github.com 在本机间歇性不可达 —— 经 ${GITHUB_PROXY} 透明代理 (git url.insteadOf)，
# 强制 HTTP/1.1，并套重试循环 (最多 12 次)；用 go.mod 作为成功标志 (main.go 不在根目录)
RUN git config --global http.version HTTP/1.1 && \
    git config --global http.lowSpeedLimit 1000 && \
    git config --global http.lowSpeedTime 30 && \
    if [ -n "${GITHUB_PROXY}" ]; then \
        git config --global url."${GITHUB_PROXY}/https://github.com/".insteadOf "https://github.com/"; \
    fi && \
    for i in $(seq 1 12); do \
        rm -rf /src/.git /src/* 2>/dev/null || true; \
        if git clone --depth 1 --branch v2.0.3 https://github.com/nezhahq/nezha.git .; then \
            echo "=== nezha v2.0.3 cloned on attempt $i ==="; break; \
        fi; \
        echo "[$i/12] clone failed, retry in 5s..."; sleep 5; \
    done && test -f go.mod

# Apply ONLY the security fix — replace controller.go with patched version
COPY patches/controller.go cmd/dashboard/controller/controller.go

# Verify the fix is present (fail fast if patch didn't apply)
RUN grep -q 'OpenRoot' cmd/dashboard/controller/controller.go \
    && grep -q '"/dashboard/"' cmd/dashboard/controller/controller.go \
    && ! grep -Eq '^\s*"path"$' cmd/dashboard/controller/controller.go \
    && ! grep -q 'path\.Join' cmd/dashboard/controller/controller.go

# Apply temperature category alert rule patch — add temperature_cpu_max, temperature_gpu_max, temperature_disk_max
COPY patches/rule.go model/rule.go

# Verify the rule patch is present
RUN grep -q 'temperature_cpu_max' model/rule.go \
    && grep -q 'temperature_gpu_max' model/rule.go \
    && grep -q 'temperature_disk_max' model/rule.go \
    && grep -q 'maxTempByCategory' model/rule.go

# Fetch official frontend dists
# NOTE: To preserve GPU panel customization, see extract-frontend.sh
# fetch-frontends.sh 从 service/singleton/frontend-templates.yaml 读取 repository URL，
# 真正的 github.com 链接在 YAML 里 (而非 .sh) —— 故两个文件都要经 ${GITHUB_PROXY} 改写
# (失败仍优雅降级为占位前端)
RUN if [ -n "${GITHUB_PROXY}" ]; then \
        sed -i "s|https://github.com|${GITHUB_PROXY}/https://github.com|g" script/fetch-frontends.sh; \
        sed -i "s|https://github.com|${GITHUB_PROXY}/https://github.com|g" service/singleton/frontend-templates.yaml; \
    fi && \
    chmod +x script/fetch-frontends.sh \
    && if ./script/fetch-frontends.sh; then \
         echo "=== Frontend dists fetched successfully ==="; \
       else \
         echo "========================================" >&2; \
         echo "WARNING: fetch-frontends.sh failed!" >&2; \
         echo "Dashboard UI will not work without frontend." >&2; \
         echo "========================================" >&2; \
       fi \
    && mkdir -p cmd/dashboard/user-dist cmd/dashboard/admin-dist \
    && ([ -f cmd/dashboard/user-dist/index.html ] \
        || echo "<html><body>frontend placeholder</body></html>" > cmd/dashboard/user-dist/index.html) \
    && ([ -f cmd/dashboard/admin-dist/index.html ] \
        || echo "<html><body>admin placeholder</body></html>" > cmd/dashboard/admin-dist/index.html)

# Apply custom frontend if provided (from extract-frontend.sh)
COPY admin-dist/ /tmp/custom-frontend/
RUN if [ -s /tmp/custom-frontend/index.html ]; then \
      rm -rf cmd/dashboard/admin-dist/*; \
      cp -r /tmp/custom-frontend/. cmd/dashboard/admin-dist/; \
      echo "=== Custom frontend applied (GPU panel preserved) ==="; \
    else \
      echo "=== Using official frontend ==="; \
    fi

# Ensure non-bundled public assets (logo, animated-man, favicons, manifest) are present
# fetch-frontends.sh may miss these files; copy with -n (no-clobber) so upstream-provided versions win
COPY assets/ /tmp/nezha-assets/
RUN cp -rn /tmp/nezha-assets/admin-dist/. cmd/dashboard/admin-dist/ \
    && cp -rn /tmp/nezha-assets/user-dist/. cmd/dashboard/user-dist/ \
    && echo "=== Missing public assets ensured ===" \
    && echo "=== admin-dist assets ===" && ls -la cmd/dashboard/admin-dist/*.svg cmd/dashboard/admin-dist/*.webp 2>/dev/null \
    && echo "=== user-dist assets ===" && ls -la cmd/dashboard/user-dist/*.webp cmd/dashboard/user-dist/*.png cmd/dashboard/user-dist/*.ico cmd/dashboard/user-dist/*.json 2>/dev/null

# Bring the node binary into the builder (from the node-image stage above, i.e.
# the official node:24-bookworm-slim — same Debian 12 "bookworm" base as
# golang:1.26-bookworm, so glibc matches). The frontend patchers use it for
# `node --check` syntax validation of the patched bundle; before this the
# builder had no node at all, so those checks never actually ran.
# RUN node --version fails the build loudly on any binary/glibc mismatch
# (fail-fast, no silent skip).
COPY --from=node-image /usr/local/bin/node /usr/local/bin/node
RUN node --version

# Patch user frontend: add GPU VRAM panel + filter _mem entries from the temperature list.
# Runs AFTER user-dist is fully assembled (frontends fetched + public assets ensured).
# python3 (installed above) is required by the patcher. See patches/user-frontend-vram.sh.
# NOTE: vite uses dot-separated hash naming (index.HASH.js), so glob is index*.js not index-*.js.
COPY patches/user-frontend-vram.sh /tmp/user-frontend-vram.sh
RUN chmod +x /tmp/user-frontend-vram.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         /tmp/user-frontend-vram.sh "$USER_JS" \
         && echo "=== User frontend VRAM patch applied to $USER_JS ==="; \
       else \
         echo "WARNING: user-dist main JS (index*.js) not found, skipping VRAM patch"; \
       fi

# Patch user frontend: server-detail "disk" card becomes an expandable per-disk
# sub-menu fed by /disk-usage.json (mount w/o /mnt/ prefix, used / total,
# centered big usage bar with the text inside; fill colored in 5 tiers by used
# pct — <60 #1a9850 / 60 #91cf60 / 80 #fee08b / 90 #fc8d59 / 95 #e03e3e,
# same thresholds as the Zabbix/Prometheus/Netdata default alert lines;
# "未上报" + no menu when data missing or stale).
# Runs AFTER user-frontend-vram.sh and asserts the VRAM patch (__gmU) is present,
# so the GPU panel stays effective. Missing anchor => build FAILS (no silent
# skip). See patches/user-frontend-disk.sh.
# REQUIRE_NODE_CHECK=1: the patcher REQUIRES node (exit 8 if absent) so its
# `node --check` syntax validation of the patched bundle actually runs here —
# the node binary comes from the COPY --from=${NODE_IMAGE} step above; before
# that step existed this check silently never executed.
COPY patches/user-frontend-disk.sh /tmp/user-frontend-disk.sh
RUN chmod +x /tmp/user-frontend-disk.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-disk.sh "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && grep -qF 'cache:"no-store"' "$USER_JS" \
         && echo "=== User frontend disk-menu patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — disk-menu patch is mandatory" >&2; \
         exit 1; \
       fi

# Patch user frontend: replace the server-detail temperature accordion's plain
# sensor list with a per-device card panel (__tpPanel; sensors grouped into
# GPU / CPU / disk / other buckets and sorted, tiered color thresholds, wide
# cards span 2 grid columns, dark mode via .dark .tpnl-*).
# Runs AFTER user-frontend-disk.sh and asserts the disk patch (__dkPanel) and
# the VRAM patch (__gmU) are still present, so both stay effective. Missing
# anchor => build FAILS (no silent skip). See patches/user-frontend-temperature.sh.
# REQUIRE_NODE_CHECK=1: the patcher REQUIRES node (exit 8 if absent) so its
# `node --check` syntax validation of the patched bundle actually runs here —
# the node binary comes from the COPY --from=node-image step above.
COPY patches/user-frontend-temperature.sh /tmp/user-frontend-temperature.sh
RUN chmod +x /tmp/user-frontend-temperature.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-temperature.sh "$USER_JS" \
         && grep -qF '__tpPanel' "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && echo "=== User frontend temperature panel patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — temperature panel patch is mandatory" >&2; \
         exit 1; \
       fi

# Patch user frontend: GPU chart history mode queries per-card metrics.
# The per-GPU chart component x0({id,index,gpuStat,...,period}) already reads
# gpu[index] in realtime mode, but the 1d/7d/30d history mode called
# Oa(n,"gpu",m,p) → /api/v1/server/{id}/metrics?metric=gpu for EVERY card, so on
# a multi-GPU server all cards drew the same (highest-card) curve. The patcher
# rewrites exactly that one call to Oa(n,"gpu_"+e,m,p) → metric=gpu_<N>; the API
# side (controller/server.go + pkg/tsdb/{writer,query}.go below) answers gpu_<N>
# from the per-card series nezha_server_gpu_card{gpu_index=N} (gpu_0 on a
# single-GPU server still reads the legacy nezha_server_gpu series).
# Runs AFTER user-frontend-temperature.sh and asserts __tpPanel / __dkPanel /
# __gmU are still present. Missing anchor => build FAILS (no silent skip).
# REQUIRE_NODE_CHECK=1: node --check of the patched bundle must actually run.
# See patches/user-frontend-gpu-history.sh.
COPY patches/user-frontend-gpu-history.sh /tmp/user-frontend-gpu-history.sh
RUN chmod +x /tmp/user-frontend-gpu-history.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-gpu-history.sh "$USER_JS" \
         && grep -qF 'Oa(n,"gpu_"+e,m,p)' "$USER_JS" \
         && ! grep -qF 'Oa(n,"gpu",m,p)' "$USER_JS" \
         && grep -qF '__tpPanel' "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && echo "=== User frontend GPU history per-card patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — GPU history per-card patch is mandatory" >&2; \
         exit 1; \
       fi

# Patch user frontend: server-detail CPU chart card header gets a second line
# "Load 1.82 / 1.78 / 1.80 · 91%" (load_1/5/15, percentage = load_1 ÷ logical
# threads); each number is colored by its own load ÷ threads ratio (<50% green /
# <75% yellow / <100% orange / >=100% red — same palette as the temperature
# panel, .dark variants); the thread count is parsed from the agent's host.cpu
# strings ("<model> N Physical Core" / "<model> N Virtual Core", see agent
# pkg/monitor/cpu/cpu.go) and when nothing parses the percentage is omitted and
# the numbers stay uncolored. The standalone "Load" chip in the overview is
# removed (the row keeps upload / download). Runs AFTER user-frontend-gpu-history.sh
# and asserts __tpPanel / __dkPanel / __gmU / gpu_"+e are still present. Missing
# anchor => build FAILS (no silent skip). See patches/user-frontend-load.sh.
# REQUIRE_NODE_CHECK=1: node --check of the patched bundle must actually run.
COPY patches/user-frontend-load.sh /tmp/user-frontend-load.sh
RUN chmod +x /tmp/user-frontend-load.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-load.sh "$USER_JS" \
         && grep -qF '__ldLine' "$USER_JS" \
         && ! grep -qF 'children:"Load"' "$USER_JS" \
         && grep -qF '__tpPanel' "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && grep -qF 'Oa(n,"gpu_"+e,m,p)' "$USER_JS" \
         && echo "=== User frontend CPU-card load line patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — CPU-card load line patch is mandatory" >&2; \
         exit 1; \
       fi

# Patch user frontend: the server-detail Network chart card header keeps its two
# "上传 / 下载 speed" columns and gains a right-aligned two-line totals block
# "↑ 10.51 T / ↓ 1.7 T" (net_out_transfer / net_in_transfer; 1024-based, max two
# decimals, unit letters B/K/M/G/T only). CSS grid: 12px icon column (left-aligned
# lucide arrow SVGs), right-aligned value column, aligned unit column; 2 × 16px
# rows keep the header height unchanged so the chart stays aligned with its row.
# The React wrapper (div.trnl-w, margin-left:auto -> pushes right) and the inner
# grid (.trnl) must use distinct class names: a same-name nesting collapses the
# wrapper to 20px and pushes the totals past the card border.
# The standalone "上传 / 下载" chips (and their now-empty row) in the overview are
# removed. Runs AFTER user-frontend-load.sh and asserts __ldLine / __tpPanel /
# __dkPanel / __gmU / gpu_"+e are still present. Missing anchor => build FAILS.
# REQUIRE_NODE_CHECK=1: node --check of the patched bundle must actually run.
COPY patches/user-frontend-transfer.sh /tmp/user-frontend-transfer.sh
RUN chmod +x /tmp/user-frontend-transfer.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-transfer.sh "$USER_JS" \
         && grep -qF '__trLine' "$USER_JS" \
         && grep -qF 'className:"trnl-w"' "$USER_JS" \
         && grep -qF '.trnl-w{margin-left:auto' "$USER_JS" \
         && grep -qF 'grid-template-columns:12px auto auto' "$USER_JS" \
         && ! grep -qF '("serverDetail.upload")' "$USER_JS" \
         && ! grep -qF '("serverDetail.download")' "$USER_JS" \
         && grep -qF '("serverDetailChart.upload")' "$USER_JS" \
         && grep -qF '("serverDetailChart.download")' "$USER_JS" \
         && grep -qF '__ldLine' "$USER_JS" \
         && grep -qF '__tpPanel' "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && grep -qF 'Oa(n,"gpu_"+e,m,p)' "$USER_JS" \
         && echo "=== User frontend Network-card transfer totals patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — Network-card transfer totals patch is mandatory" >&2; \
         exit 1; \
       fi

# Patch user frontend: the server-detail chart grid drops the "磁盘" (disk) and
# "TCP/UDP" cards and is reordered to CPU → MEM/Swap → Network → GPU cards →
# Process. The overview "磁盘" chip now reads "used / total · percent" (the
# per-disk dropdown from user-frontend-disk.sh is untouched); servers without a
# state fall back to the total only. Runs AFTER user-frontend-transfer.sh and
# asserts the earlier patch tokens are still present. Missing anchor => build
# FAILS. REQUIRE_NODE_CHECK=1: node --check of the patched bundle must run.
COPY patches/user-frontend-trim-cards.sh /tmp/user-frontend-trim-cards.sh
RUN chmod +x /tmp/user-frontend-trim-cards.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-trim-cards.sh "$USER_JS" \
         && grep -qF '__dkChipLine' "$USER_JS" \
         && grep -qF 'state.disk_used' "$USER_JS" \
         && ! grep -qF 'jsx(ye,{' "$USER_JS" \
         && ! grep -qF 'jsx(ve,{' "$USER_JS" \
         && grep -qF 'gap-3 server-charts",children:[a.jsx(he,{now:g.now,data:p,messageHistory:_,period:s}),a.jsx(ke,{now:g.now,data:p,messageHistory:_,period:s}),a.jsx(we,{' "$USER_JS" \
         && grep -qF '__trLine' "$USER_JS" \
         && grep -qF 'className:"trnl-w"' "$USER_JS" \
         && grep -qF '__ldLine' "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__tpPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && grep -qF 'Oa(n,"gpu_"+e,m,p)' "$USER_JS" \
         && echo "=== User frontend chart-grid trim/reorder + disk chip patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — chart-grid trim/reorder patch is mandatory" >&2; \
         exit 1; \
       fi

# Patch user frontend: byte sizes use short unit letters (B/K/M/G/T/P/E/Z/Y) by
# rewriting the single byte formatter H(); speeds are written with a B
# (KB/s · MB/s · GB/s in the card headers, home cards and Y axis; the home
# summary "B/s"), while the network tooltip's " MB/s" is kept as is. Runs AFTER
# user-frontend-trim-cards.sh. Missing anchor => build FAILS.
# REQUIRE_NODE_CHECK=1: node --check of the patched bundle must actually run.
COPY patches/user-frontend-units.sh /tmp/user-frontend-units.sh
RUN chmod +x /tmp/user-frontend-units.sh \
    && USER_JS="$(ls cmd/dashboard/user-dist/assets/index*.js 2>/dev/null | grep -v '\.css$' | head -1)" \
    && if [ -n "$USER_JS" ]; then \
         REQUIRE_NODE_CHECK=1 /tmp/user-frontend-units.sh "$USER_JS" \
         && grep -qF 'return"0 B";const ' "$USER_JS" \
         && grep -qF '["B","K","M","G","T","P","E","Z","Y"]' "$USER_JS" \
         && grep -qF 'KB/s`' "$USER_JS" \
         && grep -qF 'MB/s`' "$USER_JS" \
         && grep -qF 'GB/s`' "$USER_JS" \
         && grep -qF '"B/s"]' "$USER_JS" \
         && grep -qF '" MB/s"' "$USER_JS" \
         && ! grep -qE '"(KiB|MiB|GiB|TiB|PiB|EiB|Bytes)"' "$USER_JS" \
         && ! grep -qE '`\$\{[^}]+\}[KMG]/s`' "$USER_JS" \
         && grep -qF '__dkChipLine' "$USER_JS" \
         && grep -qF 'className:"trnl-w"' "$USER_JS" \
         && grep -qF '__ldLine' "$USER_JS" \
         && grep -qF '__dkPanel' "$USER_JS" \
         && grep -qF '__tpPanel' "$USER_JS" \
         && grep -qF '__gmU' "$USER_JS" \
         && grep -qF 'Oa(n,"gpu_"+e,m,p)' "$USER_JS" \
         && echo "=== User frontend short-units patch applied to $USER_JS ==="; \
       else \
         echo "FATAL: user-dist main JS (index*.js) not found — short-units patch is mandatory" >&2; \
         exit 1; \
       fi

# Localize the homepage's two fastly.jsdelivr.net stylesheets (flag-icons,
# font-logos): rewrite their <link> hrefs to same-origin /vendor/** paths so
# page load no longer depends on (or stalls 30s+ on) the external CDN. The
# mirrored CSS + 540 flag SVGs + 3 font files arrive via the assets/ COPY step
# above (build/assets/user-dist/vendor/**, byte-identical to the CDN copies).
# Missing anchor => build FAILS (no silent skip). See user-frontend-localize.sh.
COPY patches/user-frontend-localize.sh /tmp/user-frontend-localize.sh
RUN chmod +x /tmp/user-frontend-localize.sh \
    && /tmp/user-frontend-localize.sh cmd/dashboard/user-dist \
    && grep -qF '/vendor/flag-icons/flag-icons.min.css' cmd/dashboard/user-dist/index.html \
    && grep -qF '/vendor/font-logos/font-logos.css' cmd/dashboard/user-dist/index.html \
    && ! grep -q 'jsdelivr' cmd/dashboard/user-dist/index.html \
    && echo "=== User frontend CDN stylesheets localized ==="

# Patch admin frontend: add temperature category rule types to the dropdown
RUN ADMIN_JS=$(ls cmd/dashboard/admin-dist/assets/index-*.js 2>/dev/null | head -1) \
    && if [ -n "$ADMIN_JS" ]; then \
         sed -i 's|e\.jsx(_,{value:"temperature_max",children:"temperature_max"})|e.jsx(_,{value:"temperature_max",children:"temperature_max"}),e.jsx(_,{value:"temperature_cpu_max",children:"temperature_cpu_max"}),e.jsx(_,{value:"temperature_gpu_max",children:"temperature_gpu_max"}),e.jsx(_,{value:"temperature_disk_max",children:"temperature_disk_max"})|g' "$ADMIN_JS" \
         && echo "=== Frontend dropdown patched with temperature category types ===" \
         && grep -q 'temperature_cpu_max' "$ADMIN_JS" \
         && grep -q 'temperature_gpu_max' "$ADMIN_JS" \
         && grep -q 'temperature_disk_max' "$ADMIN_JS" \
         && echo "All 3 new rule types verified in frontend JS"; \
       else \
         echo "WARNING: admin-dist JS not found, skipping frontend patch"; \
       fi

# Apply the conditional-GET / Range fix — GinCustomWriter.WriteHeader used to
# rewrite http.ServeContent's protocol statuses (304 Not Modified, 206 Partial
# Content, 412 Precondition Failed, 416 Range Not Satisfiable — decided after
# evaluating If-Modified-Since / Range / preconditions) back to the custom
# status, turning every conditional GET into "200 + empty body" and
# poisoning browser caches (disk menu showed 未上报 on 2nd+ server pages,
# expired JS/CSS risked a blank page). The patched copy passes those
# statuses through untouched; existing 200/404 behavior is unchanged.
# Placed after the frontend steps so the flaky fetch-frontends layer stays
# cache-hit; only used by controller.go (fallbackToFrontend), no other caller.
COPY patches/gin_writer_wrapper.go pkg/utils/gin_writer_wrapper.go
RUN grep -q 'StatusNotModified' pkg/utils/gin_writer_wrapper.go \
    && grep -q 'StatusPartialContent' pkg/utils/gin_writer_wrapper.go \
    && grep -q 'StatusPreconditionFailed' pkg/utils/gin_writer_wrapper.go \
    && grep -q 'StatusRequestedRangeNotSatisfiable' pkg/utils/gin_writer_wrapper.go \
    && echo "=== GinCustomWriter conditional-status passthrough applied ==="

# Remove the GeoIP (MaxMind) lookup from ReportGeoIP — layer 0 of the geoip
# removal blueprint. v2.0.3's pkg/geoip embeds a 5-byte "stub\n" placeholder
# database, so every agent ReportGeoIP logged
# "NEZHA>> geoip.Lookup: error opening database: invalid MaxMind DB file"
# while the lookup result was ALWAYS empty (country_code never populated).
# This deletes the lookup call + its error log line + the CountryCode
# assignment + the return's country code + the lookup-only address-selection
# code (var ip / use6 / netIP) + the geoipx and "net" imports. Kept intact:
# agent auth, GeoIP.IP parsing (incl. peer-IP fallback), DDNS update,
# IP-change notification (both only use GeoIP.IP), the server.GeoIP in-memory
# store, and the RPC contract (country_code stays empty — byte-identical to
# what agents receive today). Anchored patch, fails loudly on any upstream
# drift; assertions are hard (exit 1, no WARNING-skip branch).
# Placed AFTER gin_writer_wrapper and BEFORE swag init — strictly after
# fetch-frontends so the network-sensitive frontend layers stay cache-hit.
# See patches/rpc-remove-geoip.sh.
COPY patches/rpc-remove-geoip.sh /tmp/rpc-remove-geoip.sh
RUN chmod +x /tmp/rpc-remove-geoip.sh \
    && /tmp/rpc-remove-geoip.sh nezha service/rpc/nezha.go \
    && ! grep -q 'geoipx' service/rpc/nezha.go \
    && ! grep -q 'geoip\.Lookup' service/rpc/nezha.go \
    && grep -q 'UpdateDDNS' service/rpc/nezha.go \
    && grep -q 'EnableIPChangeNotification' service/rpc/nezha.go \
    && grep -q 'ReportGeoIP' service/rpc/nezha.go \
    && grep -q 'DashboardBootTime' service/rpc/nezha.go \
    && [ -z "$(gofmt -l service/rpc/nezha.go)" ] \
    && echo "=== GeoIP lookup removed from ReportGeoIP (DDNS / IP-change notification / RPC contract unchanged) ==="

# Remove the pkg/geoip package + maxminddb-golang dependency — layer 1.
# Deletes pkg/geoip/{geoip.go, geoip.db(stub)} and the count-asserted
# go.mod (exactly 1 line) / go.sum (exactly 2 lines) entries for
# github.com/oschwald/maxminddb-golang. NO go mod tidy / go get /
# go mod download / go mod vendor: dependency changes are count-asserted,
# surgically line-deleted only (go build's default -mod=readonly then
# verifies go.mod/go.sum consistency loudly). Also re-asserts the layer-0
# negative greps so this step is self-contained. See patches/rpc-remove-geoip.sh.
RUN /tmp/rpc-remove-geoip.sh pkg \
    && [ ! -e pkg/geoip ] \
    && ! grep -q 'maxminddb' go.mod \
    && ! grep -q 'maxminddb' go.sum \
    && ! grep -rq 'nezha/pkg/geoip' --include='*.go' . \
    && ! grep -q 'geoipx' service/rpc/nezha.go \
    && ! grep -q 'geoip\.Lookup' service/rpc/nezha.go \
    && echo "=== pkg/geoip package + maxminddb-golang dependency lines removed ==="

# Per-card GPU TSDB series + API (fix: multi-GPU servers showed the same history
# curve for every card because metric=gpu stored only the max-card value).
#   pkg/tsdb/writer.go: ServerMetrics.GPUs ([]float64, per card) + one
#     nezha_server_gpu_card{server_id,gpu_index=i} row per card via
#     makeServerGPUCardRow / gpuCardRows, appended in BOTH WriteServerMetrics and
#     WriteBatchServerMetrics after the 17 base rows; the legacy
#     nezha_server_gpu = max-card series is kept (single-GPU servers use it).
#   pkg/tsdb/query.go: QueryServerGPUCard(serverID, gpuIndex, period) on top of a
#     label-filtered queryServerMetricsFiltered core (extra label gpu_index);
#     QueryServerMetrics signature/behaviour unchanged (extra=nil); the new
#     metric is non-cumulative → mean down-sampling like metric=gpu.
#   cmd/dashboard/controller/server.go: metric=gpu_<N> accepted (^gpu_(\d+)$,
#     N<=1023), every existing check kept (HideForGuest, period, guests=1d only,
#     response.Metric echoes the requested name); series chosen by transition
#     rule: gpu_0 on a server whose State is nil / has <=1 GPU → legacy series,
#     else per-card. "gpu" itself is untouched (max-card semantics).
# Whole-file replacements (none of the three files is touched by any other
# patch); gofmt-clean asserted, no gofmt -w. The two *_test.go files are copied
# for in-builder verification only — go build ignores them, and there is NO
# `RUN go test` here (run it inside the builder image; see build/test-local.sh).
COPY patches/server.go cmd/dashboard/controller/server.go
COPY patches/writer.go pkg/tsdb/writer.go
COPY patches/query.go pkg/tsdb/query.go
RUN grep -q 'QueryServerGPUCard' cmd/dashboard/controller/server.go \
    && grep -q 'parseGPUCardMetric' cmd/dashboard/controller/server.go \
    && grep -q 'useLegacyGPUSeries' cmd/dashboard/controller/server.go \
    && grep -q 'gpu_N (per-card, N starts at 0)' cmd/dashboard/controller/server.go \
    && grep -q 'QueryServerGPUCard' pkg/tsdb/query.go \
    && grep -q 'queryServerMetricsFiltered' pkg/tsdb/query.go \
    && grep -q 'nezha_server_gpu_card' pkg/tsdb/writer.go \
    && grep -q 'GPUs' pkg/tsdb/writer.go \
    && grep -q 'makeServerGPUCardRow' pkg/tsdb/writer.go \
    && [ -z "$(gofmt -l cmd/dashboard/controller/server.go pkg/tsdb/writer.go pkg/tsdb/query.go)" ] \
    && echo "=== Per-card GPU series (nezha_server_gpu_card) + metric=gpu_<N> API applied ==="

# service/rpc/nezha.go: ReportSystemState additionally passes innerState.GPU
# (the per-card slice) to the TSDB writer as GPUs. Anchored one-line insertion
# after "GPU: maxGPU," (exactly 1 match, else FAIL); order-guarded — must run
# AFTER rpc-remove-geoip.sh, which edits the same file; not idempotent (exit 9);
# gofmt-clean asserted without gofmt -w. See patches/rpc-gpu-per-card.sh.
COPY patches/rpc-gpu-per-card.sh /tmp/rpc-gpu-per-card.sh
RUN chmod +x /tmp/rpc-gpu-per-card.sh \
    && /tmp/rpc-gpu-per-card.sh service/rpc/nezha.go \
    && grep -q 'GPUs:' service/rpc/nezha.go \
    && ! grep -q 'geoipx' service/rpc/nezha.go \
    && grep -q 'GPU:            maxGPU,' service/rpc/nezha.go \
    && [ -z "$(gofmt -l service/rpc/nezha.go)" ] \
    && echo "=== ReportSystemState now writes per-card GPU (GPUs: innerState.GPU) ==="

# Tests for the per-card GPU change — copied into the tree so they can be run
# inside the builder image (go build ignores _test.go; no RUN go test here).
COPY patches/tsdb_gpu_card_test.go pkg/tsdb/gpu_card_test.go
COPY patches/server_gpu_test.go cmd/dashboard/controller/server_gpu_test.go

# Generate Swagger docs. `go install pkg@version` builds the swag CLI as a
# standalone tool in $GOPATH/bin, so its own deps (github.com/urfave/cli/v2)
# are resolved independently and do NOT need to be in the project go.sum
# (`go run github.com/swaggo/swag/cmd/swag ...` would otherwise fail with
#  "missing go.sum entry for github.com/urfave/cli/v2").
RUN go install github.com/swaggo/swag/cmd/swag@v1.16.4 \
    && swag init --pd -d cmd/dashboard -g main.go -o cmd/dashboard/docs

RUN mkdir -p /output

# Record source commit for traceability
RUN git rev-parse HEAD > /output/SOURCE_COMMIT

# Build Linux amd64 only (CGO required for SQLite)
RUN CGO_ENABLED=1 GOOS=linux GOARCH=amd64 \
    go build \
    -ldflags="-s -w -X github.com/nezhahq/nezha/service/singleton.Version=v2.0.3-GIG-secfix" \
    -tags go_json -trimpath \
    -o /output/nezha-dashboard ./cmd/dashboard

# -----------------------------------------------------------------------------
# Export stage
# -----------------------------------------------------------------------------
FROM scratch
COPY --from=builder /output/ /output/
