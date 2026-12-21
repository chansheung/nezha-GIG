package tsdb

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/VictoriaMetrics/VictoriaMetrics/lib/storage"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// newGPUCardTestDB 打开一个临时 TSDB（RetentionDays 1 / DedupInterval 1s，与 tsdb_test.go 一致）。
func newGPUCardTestDB(t *testing.T) *TSDB {
	t.Helper()
	tempDir, err := os.MkdirTemp("", "tsdb_gpu_card_test")
	require.NoError(t, err)
	t.Cleanup(func() { os.RemoveAll(tempDir) })

	config := &Config{
		DataPath:           filepath.Join(tempDir, "tsdb"),
		RetentionDays:      1,
		MinFreeDiskSpaceGB: 1,
		DedupInterval:      time.Second,
	}
	db, err := Open(config)
	require.NoError(t, err)
	t.Cleanup(func() { _ = db.Close() })
	return db
}

// gpuCardFixture 服务器 1 的三卡数据（写入序号 i=0 最新 … i=9 最旧）：
// 卡 0 = 10+10i、卡 1 = 95、卡 2 = 5；旧序列 GPU = 三者最大值。
func gpuCardFixture(i int) (maxGPU float64, cards []float64) {
	cards = []float64{float64(10 + 10*i), 95, 5}
	maxGPU = cards[0]
	for _, v := range cards {
		if v > maxGPU {
			maxGPU = v
		}
	}
	return maxGPU, cards
}

// writeGPUCardSeries 写 10 个点（间隔 1 分钟）：server 1 三卡，server 2 单卡且值不同。
func writeGPUCardSeries(t *testing.T, db *TSDB, write func(m *ServerMetrics) error) {
	t.Helper()
	now := time.Now()
	for i := 0; i < 10; i++ {
		ts := now.Add(-time.Duration(i) * time.Minute)
		maxGPU, cards := gpuCardFixture(i)
		require.NoError(t, write(&ServerMetrics{
			ServerID:  1,
			Timestamp: ts,
			GPU:       maxGPU,
			GPUs:      cards,
		}))
		require.NoError(t, write(&ServerMetrics{
			ServerID:  2,
			Timestamp: ts,
			GPU:       float64(50 + i),
			GPUs:      []float64{float64(50 + i)},
		}))
	}
	db.Flush()
}

// assertGPUCardSeries 查询侧断言：每卡逐点等于各自卡的写入值、三卡同时间戳值互不相同、
// 旧序列 metric=gpu 仍为最高卡、server 2 不含 server 1 的值、不存在的卡 7 为空。
// 降采样桶 30s < 写入间隔 60s → 每桶恰 1 个原始点 → 10 个点且均值 = 原值；结果升序，
// 第 k 点对应写入序号 9-k。
func assertGPUCardSeries(t *testing.T, db *TSDB) {
	t.Helper()
	perCard := make([][]MetricDataPoint, 3)
	for card := 0; card < 3; card++ {
		pts, err := db.QueryServerGPUCard(1, card, Period1Day)
		require.NoError(t, err)
		require.NotEmpty(t, pts, "card %d: expected data points", card)
		require.Len(t, pts, 10, "card %d", card)
		for k, p := range pts {
			_, cards := gpuCardFixture(9 - k)
			assert.Equal(t, cards[card], p.Value, "card %d point %d", card, k)
		}
		perCard[card] = pts
	}

	for k := 0; k < 10; k++ {
		ts0 := perCard[0][k].Timestamp
		assert.Equal(t, ts0, perCard[1][k].Timestamp, "cards must share timestamps at point %d", k)
		assert.Equal(t, ts0, perCard[2][k].Timestamp, "cards must share timestamps at point %d", k)
		v0, v1, v2 := perCard[0][k].Value, perCard[1][k].Value, perCard[2][k].Value
		assert.NotEqual(t, v1, v0, "point %d", k)
		assert.NotEqual(t, v2, v1, "point %d", k)
		assert.NotEqual(t, v2, v0, "point %d", k)
	}

	legacy, err := db.QueryServerMetrics(1, MetricServerGPU, Period1Day)
	require.NoError(t, err)
	require.Len(t, legacy, 10)
	for k, p := range legacy {
		maxGPU, _ := gpuCardFixture(9 - k)
		assert.Equal(t, maxGPU, p.Value, "legacy max-card series point %d", k)
	}

	s2, err := db.QueryServerGPUCard(2, 0, Period1Day)
	require.NoError(t, err)
	require.Len(t, s2, 10)
	for k, p := range s2 {
		// server 2 写的是 50+i（升序第 k 点对应 i=9-k → 59-k），与 server 1 卡 0（100,90,…,10）逐点不同
		assert.Equal(t, float64(59-k), p.Value, "server 2 card 0 point %d", k)
		assert.NotEqual(t, perCard[0][k].Value, p.Value, "server 2 point %d must not carry server 1 values", k)
	}

	none, err := db.QueryServerGPUCard(1, 7, Period1Day)
	require.NoError(t, err)
	assert.Empty(t, none, "server 1 has no card 7")
}

func TestTSDB_WriteAndQueryGPUCard(t *testing.T) {
	db := newGPUCardTestDB(t)
	writeGPUCardSeries(t, db, db.WriteServerMetrics)
	assertGPUCardSeries(t, db)
}

func TestTSDB_WriteBatchGPUCard(t *testing.T) {
	db := newGPUCardTestDB(t)

	now := time.Now()
	var batch []*ServerMetrics
	for i := 0; i < 10; i++ {
		maxGPU, cards := gpuCardFixture(i)
		ts := now.Add(-time.Duration(i) * time.Minute)
		batch = append(batch,
			&ServerMetrics{ServerID: 1, Timestamp: ts, GPU: maxGPU, GPUs: cards},
			&ServerMetrics{ServerID: 2, Timestamp: ts, GPU: float64(50 + i), GPUs: []float64{float64(50 + i)}},
		)
	}
	require.NoError(t, db.WriteBatchServerMetrics(batch))
	db.Flush()

	assertGPUCardSeries(t, db)
}

func TestGPUCardRows(t *testing.T) {
	// gpus 为空 → 不产生任何行（单卡/无卡机器仍只靠 nezha_server_gpu）
	assert.Empty(t, gpuCardRows("1", 1000, nil))
	assert.Empty(t, gpuCardRows("1", 1000, []float64{}))

	rows := gpuCardRows("7", 1234, []float64{10, 95, 5})
	require.Len(t, rows, 3)
	for i, r := range rows {
		assert.Equal(t, int64(1234), r.Timestamp)
		assert.Equal(t, []float64{10, 95, 5}[i], r.Value)
		mn := storage.GetMetricName()
		// MetricRow.MetricNameRaw 是 MarshalMetricNameRaw 的 raw 格式，须用 UnmarshalRaw
		require.NoError(t, mn.UnmarshalRaw(r.MetricNameRaw))
		assert.Equal(t, string(MetricServerGPUCard), string(mn.MetricGroup))
		assert.Equal(t, "7", string(mn.GetTagValue("server_id")))
		assert.Equal(t, []string{"0", "1", "2"}[i], string(mn.GetTagValue("gpu_index")))
		storage.PutMetricName(mn)
	}
}

func TestIsCumulativeMetric_GPUCard(t *testing.T) {
	// 非累积型 → 均值降采样（与 metric=gpu 一致）
	assert.False(t, isCumulativeMetric(MetricServerGPUCard))
	assert.False(t, isCumulativeMetric(MetricServerGPU))
	assert.True(t, isCumulativeMetric(MetricServerNetInTransfer))
}
