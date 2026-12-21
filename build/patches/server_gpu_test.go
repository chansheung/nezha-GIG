package controller

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/nezhahq/nezha/model"
)

func TestParseGPUCardMetric(t *testing.T) {
	cases := []struct {
		in   string
		want int
		ok   bool
	}{
		{"gpu_0", 0, true},
		{"gpu_12", 12, true},
		{"gpu_1023", 1023, true},
		{"gpu", 0, false},
		{"gpu_", 0, false},
		{"gpu_x", 0, false},
		{"gpu_-1", 0, false},
		{"GPU_0", 0, false},
		{"cpu", 0, false},
		{"gpu_0 ", 0, false},
		{" gpu_0", 0, false},
		{"gpu_1024", 0, false},
		{"gpu_99999999999999999999", 0, false},
		{"gpu_0_mem", 0, false},
		{"", 0, false},
	}
	for _, c := range cases {
		got, ok := parseGPUCardMetric(c.in)
		assert.Equal(t, c.ok, ok, "parseGPUCardMetric(%q) ok", c.in)
		assert.Equal(t, c.want, got, "parseGPUCardMetric(%q) index", c.in)
	}

	// "gpu" 本身仍走 serverMetricMap（最高卡语义不变），不被当成按卡请求
	if _, isCard := parseGPUCardMetric("gpu"); isCard {
		t.Fatal(`"gpu" must not be parsed as a per-card metric`)
	}
}

func TestUseLegacyGPUSeries(t *testing.T) {
	// State 为 nil（离线 / 未上报过）：只有 idx 0 回退旧序列
	nilState := &model.Server{}
	assert.True(t, useLegacyGPUSeries(nilState, 0))
	assert.False(t, useLegacyGPUSeries(nilState, 1))
	assert.False(t, useLegacyGPUSeries(nilState, 7))

	// 单卡（len 1）：同上
	single := &model.Server{State: &model.HostState{GPU: []float64{42}}}
	assert.True(t, useLegacyGPUSeries(single, 0))
	assert.False(t, useLegacyGPUSeries(single, 1))

	// 多卡（len 4）：全部查 per-card 序列
	multi := &model.Server{State: &model.HostState{GPU: []float64{1, 2, 3, 4}}}
	for idx := 0; idx < 4; idx++ {
		assert.False(t, useLegacyGPUSeries(multi, idx), "idx %d", idx)
	}

	// State 非 nil 但 GPU 为空（未上报显卡）：视同单卡
	empty := &model.Server{State: &model.HostState{}}
	assert.True(t, useLegacyGPUSeries(empty, 0))
	assert.False(t, useLegacyGPUSeries(empty, 1))
}
