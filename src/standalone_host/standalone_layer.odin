// Run a plugin as a native app without a DAW

package standalone_host

import "core:flags"
import "core:log"
import "core:os"
import "core:thread"
import "core:time"
import "base:runtime"
import "base:intrinsics"

import hs "../host_shared"
import "../dsp"
import "../sdk"
import plat "../platform_specific"
import "../bridge"

opts: struct {
	sample_rate: f64 `usage:"Sample rate (default 48000)"`,
	block_size: int `usage:"Block size in samples (default 512)"`,
	no_audio: bool `usage:"Don't run the audio thread"`,
}

MAX_PENDING_PARAM_CHANGES :: 256

PendingParamChange :: struct {
	param_id: i32,
	normalized: f64,
}

StandaloneHost :: struct {
	desc: sdk.PluginDescriptor,
	state: hs.StateStore, // not saved, the standalone has no project

	proc_rt: hs.ProcessorRuntime,
	ctrl_rt: hs.ControllerRuntime,
	host_api: bridge.HostApi,
	window: PlatformWindow,
	controller_ctx: runtime.Context,
	timer: ^plat.Timer,

	// UI thread -> audio thread param handoff
	pending: dsp.RingBuffer(PendingParamChange),
	pending_buf: [MAX_PENDING_PARAM_CHANGES]PendingParamChange,

	audio_thread: ^thread.Thread,
	audio_running: bool,
	sample_rate: f64,
	block_size: i32,
}

run :: proc() {
	flags.parse_or_exit(&opts, os.args)
	if opts.sample_rate <= 0 do opts.sample_rate = 48000
	if opts.block_size <= 0 do opts.block_size = 512

	hs.mutex_log_init(hs.get_config().runtime_folder_path, hs.PLUGIN_ID)
	context.logger = hs.get_mutex_logger(.PluginFactory)
	log.info("Standalone host starting:", hs.PLUGIN_ID)

	hs.hotload_init()

	host: StandaloneHost
	host.sample_rate = opts.sample_rate
	host.block_size = i32(opts.block_size)
	init_host(&host)

	cfg := sdk.zoom_view_config(host.ctrl_rt.view_config, sdk.view_zoom(&host.ctrl_rt.plugin))
	host.window = window_create(sdk.PLUGIN_NAME, cfg)
	window_set_constraints(&host.window, cfg)
	attach_view(&host, host.window.parent_view)

	if !opts.no_audio {
		intrinsics.atomic_store_explicit(&host.audio_running, true, .Release)
		host.audio_thread = thread.create(audio_thread_proc)
		host.audio_thread.data = &host
		host.audio_thread.init_context = context
		thread.start(host.audio_thread)
	}

	window_run_event_loop(&host)

	log.info("Standalone host shutting down")
	if host.audio_thread != nil {
		intrinsics.atomic_store_explicit(&host.audio_running, false, .Release)
		thread.join(host.audio_thread)
		thread.destroy(host.audio_thread)
	}
	if host.timer != nil {
		plat.timer_stop(host.timer)
		free(host.timer)
		host.timer = nil
	}
	hs.controller_runtime_detach_view(&host.ctrl_rt)
	hs.controller_runtime_destroy(&host.ctrl_rt)
	hs.processor_runtime_destroy(&host.proc_rt)
	hs.state_store_destroy(&host.state)
	hs.hotload_deinit()
	hs.mutex_log_exit()
}

// creates processor and controller in one go
init_host :: proc(host: ^StandaloneHost) {
	mod := hs.hotload_current()
	host.desc = mod.api.get_plugin_descriptor()

	ok := hs.processor_runtime_init(&host.proc_rt, mod, nil)
	assert(ok, "invalid param table, see log")

	dsp.ring_init(&host.pending, host.pending_buf[:])

	hs.state_store_init(&host.state)
	host.host_api = bridge.HostApi {
		ctx = bridge.HostHandle(host),
		param_edit_start = sa_param_edit_start,
		param_edit_change = sa_param_edit_change,
		param_edit_end = sa_param_edit_end,
		state_set = sa_state_set,
		state_get = sa_state_get,
		request_resize = sa_request_resize,
	}

	ok = hs.controller_runtime_init(&host.ctrl_rt, mod, nil, &host.host_api)
	assert(ok, "invalid param table, see log")

	host.controller_ctx = context
	host.controller_ctx.logger = hs.get_mutex_logger(.Controller)
	host.controller_ctx.temp_allocator = host.ctrl_rt.host_ctx.frame_allocator

	hs.controller_runtime_set_peer(&host.ctrl_rt, &host.proc_rt)

	mod.api.state_changed(&host.ctrl_rt.plugin)
}

attach_view :: proc(host: ^StandaloneHost, parent_view: rawptr) {
	context = host.controller_ctx
	if !hs.controller_runtime_attach_view(&host.ctrl_rt, parent_view, sa_repaint_callback, host, true) {
		return
	}
	host.timer = plat.timer_create(hs.MS_PER_FRAME, sa_timer_proc, host)
	plat.timer_start(host.timer)
}

sa_param_edit_start :: proc(ctx: bridge.HostHandle, param_index: i32) {
}

sa_param_edit_change :: proc(ctx: bridge.HostHandle, param_index: i32, normalized_value: f64) {
	host := cast(^StandaloneHost)ctx
	dsp.ring_try_write(&host.pending, PendingParamChange{param_index, normalized_value})
}

sa_param_edit_end :: proc(ctx: bridge.HostHandle, param_index: i32) {
}

sa_state_set :: proc(ctx: bridge.HostHandle, key: string, bytes: []u8) {
	host := cast(^StandaloneHost)ctx
	hs.state_store_set(&host.state, key, bytes)
}

sa_state_get :: proc(ctx: bridge.HostHandle, key: string) -> []u8 {
	host := cast(^StandaloneHost)ctx
	return hs.state_store_get(&host.state, key)
}

sa_request_resize :: proc(ctx: bridge.HostHandle, width, height: i32) -> bool {
	host := cast(^StandaloneHost)ctx
	window_set_constraints(&host.window, sdk.zoom_view_config(host.ctrl_rt.view_config, sdk.view_zoom(&host.ctrl_rt.plugin)))
	window_set_size(&host.window, width, height)
	plat.renderer_resize(host.ctrl_rt.renderer, width, height)
	return true
}

sa_timer_proc :: proc(timer: ^plat.Timer) {
	host := cast(^StandaloneHost)timer.data

	// avoid fighting with input callback
	MIN_FRAME_INTERVAL :: hs.MS_PER_FRAME * time.Millisecond
	if time.tick_since(host.ctrl_rt.plugin.last_draw_time) < MIN_FRAME_INTERVAL do return

	hs.controller_runtime_frame(&host.ctrl_rt, true)
}

sa_repaint_callback :: proc "c" (data: rawptr) {
	host := cast(^StandaloneHost)data
	context = host.controller_ctx
	hs.controller_runtime_frame(&host.ctrl_rt, true)
}

// audio driver is null for now, calls w/ empty buffer
audio_thread_proc :: proc(t: ^thread.Thread) {
	host := cast(^StandaloneHost)t.data
	context.logger = hs.get_mutex_logger(.Processor)
	context.temp_allocator = host.proc_rt.host_ctx.frame_allocator

	hs.processor_runtime_setup(&host.proc_rt, host.sample_rate, host.block_size)

	actx := host.proc_rt.plugin.audio_processor
	block := int(host.block_size)
	nch := min(2, host.proc_rt.max_channels)
	is_instrument := host.desc.plugin_type == .Instrument

	alloc := host.proc_rt.host_ctx.persistent_allocator
	silent_inputs := make([][]f32, nch, alloc)
	scratch_outputs := make([][]f32, nch, alloc)
	defer {
		for c in 0 ..< nch {
			delete(silent_inputs[c], alloc)
			delete(scratch_outputs[c], alloc)
		}
		delete(silent_inputs, alloc)
		delete(scratch_outputs, alloc)
	}
	for c in 0 ..< nch {
		silent_inputs[c] = make([]f32, block, alloc)
		scratch_outputs[c] = make([]f32, block, alloc)
	}
	param_descs := host.proc_rt.params.descs
	changes := make([][1]sdk.ParameterChange, len(param_descs), alloc)
	defer delete(changes, alloc)
	drained: [MAX_PENDING_PARAM_CHANGES]PendingParamChange

	block_dur := time.Duration(f64(host.block_size) / host.sample_rate * f64(time.Second))
	next := time.tick_now()
	sample_pos: i64

	for intrinsics.atomic_load_explicit(&host.audio_running, .Acquire) {
		mod := hs.processor_runtime_begin_block(&host.proc_rt)

		n := dsp.ring_read(&host.pending, drained[:])
		for p in drained[:n] {
			idx := int(p.param_id)
			if idx < 0 || idx >= len(param_descs) do continue
			plain := bridge.normalized_to_param(p.normalized, param_descs[idx])
			host.proc_rt.param_values.values[idx] = plain
			changes[idx][0] = {sample_offset = 0, value = plain}
			actx.param_changes[idx] = changes[idx][:1]
		}

		actx.events = nil
		actx.project_time_samples = sample_pos
		actx.transport.valid = {.SamplePosition, .Playing}
		actx.transport.sample_position = sample_pos
		actx.transport.playing = false

		actx.num_channels = nch
		actx.num_samples = block
		for c in 0 ..< nch {
			actx.outputs[c] = scratch_outputs[c][:]
			actx.inputs[c] = nil if is_instrument else silent_inputs[c][:]
		}

		mod.api.process_audio(&host.proc_rt.plugin)
		hs.processor_runtime_end_block(&host.proc_rt)

		sample_pos += i64(block)

		// resync if we stall
		next._nsec += i64(block_dur)
		now := time.tick_now()
		if next._nsec < now._nsec - i64(100 * time.Millisecond) {
			next = now
		} else if next._nsec > now._nsec {
			time.sleep(time.Duration(next._nsec - now._nsec))
		}
	}
}
