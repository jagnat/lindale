package delay

import "core:math"
import "core:mem"
import "lindale:sdk"
import b "lindale:bridge"
import dsp "lindale:dsp"

@(export)
get_plugin_api :: proc() -> sdk.PluginApi {
	return sdk.FALLBACK_API
}
@(init)
_register :: proc "contextless" () {
	sdk.register_plugin(delay_api)
}

MAX_DELAY_MS :: 2000.0

// State

DelayProcessState :: struct {
	lines:   [2]dsp.DelayLine,
	buffers: [2][]dsp.Sample,
}

DelayControlState :: struct {}

// Parameters

Param :: enum {
	DelayTime,
	Feedback,
	Mix,
	Gain,
}

@(rodata) delay_param_table := [Param]b.ParamDescriptor {
	.DelayTime = {
		id = "delay_time",
		name = "Delay Time", short_name = "Delay",
		min = 1.0, max = 2000.0, default_value = 250.0,
		step_count = 0, unit = .Milliseconds,
		flags = {.Automatable},
	},
	.Feedback = {
		id = "feedback",
		name = "Feedback", short_name = "Fdbk",
		min = 0.0, max = 99.0, default_value = 30.0,
		step_count = 0, unit = .Percentage,
		flags = {.Automatable},
	},
	.Mix = {
		id = "mix",
		name = "Mix", short_name = "Mix",
		min = 0.0, max = 100.0, default_value = 50.0,
		step_count = 0, unit = .Percentage,
		flags = {.Automatable},
	},
	.Gain = {
		id = "gain",
		name = "Gain", short_name = "Gain",
		min = -60.0, max = 12.0, default_value = 0.0,
		step_count = 0, unit = .Decibel,
		flags = {.Automatable},
	},
}

// Descriptor

delay_get_plugin_descriptor :: proc() -> sdk.PluginDescriptor {
	return {
		.Effect,
		sdk.param_table(&delay_param_table),
		2, // max channels
		sdk.ViewConfig {
			default_width = 640,
			default_height = 480,
			min_width = 320, min_height = 240,
			resizable = true,
		}
	}
}

// Lifecycle

delay_init_state :: proc(state: ^DelayProcessState, sample_rate: f32, alloc: mem.Allocator) {
	max_samples := int(math.ceil(MAX_DELAY_MS * f64(sample_rate) / 1000.0))
	for c in 0 ..< 2 {
		state.buffers[c] = make([]dsp.Sample, max_samples, alloc)
		dsp.delay_init(&state.lines[c], state.buffers[c])
	}
}

delay_reset_state :: proc(state: ^DelayProcessState) {
	for c in 0 ..< 2 {
		for i in 0 ..< len(state.buffers[c]) {
			state.buffers[c][i] = 0
		}
		state.lines[c].write_pos = 0
	}
}

// Audio

delay_process_audio :: proc(plug: ^sdk.PluginProcessor) {
	actx := plug.audio_processor
	if plug.state == nil || actx.inputs[0] == nil do return

	state := cast(^DelayProcessState)plug.state
	num_samples := actx.num_samples
	num_channels := actx.num_channels
	sample_rate := f32(actx.sample_rate)

	dry := sdk.capture_dry(actx.inputs[:num_channels], num_samples, plug.host.frame_allocator)

	for s in 0 ..< num_samples {
		sdk.advance_smoothers(actx, s)

		delay_ms := sdk.smoothed_read(actx, Param.DelayTime)
		feedback := sdk.smoothed_read(actx, Param.Feedback) / 100.0
		mix := sdk.smoothed_read(actx, Param.Mix) / 100.0
		gain := dsp.db_to_linear(sdk.smoothed_read(actx, Param.Gain))
		delay_samples := delay_ms * sample_rate / 1000.0

		for c in 0 ..< num_channels {
			input := actx.inputs[c][s]
			delayed := dsp.delay_read_frac(&state.lines[c], delay_samples)
			dsp.delay_write(&state.lines[c], input + delayed * feedback)
			actx.outputs[c][s] = dry[c][s] * (1 - mix) + delayed * gain * mix
		}
	}
}

// UI

_knob :: proc(ui: ^sdk.UIContext, param: Param) {
	if sdk.ui_container(ui, {dir = .Vertical, gap = 4, align_x = .Center}) {
		sdk.ui_label(ui, sdk.param_desc(ui.plugin, param).name)
		sdk.ui_knob(ui, param)
		sdk.ui_value_readout(ui, param)
	}
}

delay_draw :: proc(plug: ^sdk.PluginController) {
	if sdk.ui_frame_scoped(plug.ui) {
		if sdk.ui_panel(plug.ui, {w = sdk.ui_grow(), h = sdk.ui_grow(), padding = sdk.ui_pad(10), gap = 10}) {
			_knob(plug.ui, .DelayTime)
			_knob(plug.ui, .Feedback)
			_knob(plug.ui, .Mix)
			_knob(plug.ui, .Gain)
		}
	}
}

// Vtable hooks

delay_setup_processor :: proc(plug: ^sdk.PluginProcessor) -> rawptr {
	state := new(DelayProcessState, allocator = plug.host.session_allocator)
	delay_init_state(state, f32(plug.audio_processor.sample_rate), plug.host.session_allocator)
	return state
}

delay_reset :: proc(plug: ^sdk.PluginProcessor) {
	delay_reset_state(cast(^DelayProcessState)plug.state)
}

delay_get_tail_samples :: proc(plug: ^sdk.PluginProcessor) -> u32 {
	if plug.audio_processor == nil do return 0
	return u32(MAX_DELAY_MS * plug.audio_processor.sample_rate / 1000.0)
}

delay_api :: sdk.PluginApi {
	get_plugin_descriptor = delay_get_plugin_descriptor,
	process_audio         = delay_process_audio,
	draw                  = delay_draw,

	setup_controller      = nil,
	view_attached         = nil,
	view_removed          = nil,
	view_resized          = nil,

	setup_processor       = delay_setup_processor,
	get_latency_samples   = nil,
	get_tail_samples      = delay_get_tail_samples,
	reset                 = delay_reset,
}
