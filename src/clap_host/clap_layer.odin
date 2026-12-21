package clap_layer

import "../thirdparty/clap"

import "core:c"
import "core:log"
import "core:math"
import "core:mem"
import "core:time"
import "base:runtime"
import "base:intrinsics"

import hs "../host_shared"
import "../sdk"
import "../dsp"
import plat "../platform_specific"
import "../bridge"

// same namespacing as the vst3 class ids
CLAP_PLUGIN_ID :: sdk.PLUGIN_VENDOR_ID + "." + hs.PLUGIN_ID

MAX_PENDING_EDITS :: 256

_BYPASS_PARAM_DESC :: bridge.ParamDescriptor {
	id = "lindale.bypass", name = "Bypass", short_name = "Byp",
	min = 0.0, max = 1.0, default_value = 0.0,
	step_count = 1, unit = .Normalized,
	flags = {.Automatable},
}

when ODIN_OS == .Windows {
	_WINDOW_API :: clap.WINDOW_API_WIN32
} else when ODIN_OS == .Darwin {
	_WINDOW_API :: clap.WINDOW_API_COCOA
} else {
	_WINDOW_API :: clap.WINDOW_API_X11
}

// CLAP_EXPORT extern const clap_plugin_entry_t clap_entry;
@export clap_entry := clap.PluginEntry {
	version = clap.VERSION,
	init = clap_init,
	deinit = clap_deinit,
	get_factory = clap_get_plugin_factory,
}

plugin_desc := clap.PluginDescriptor {
	clap_version = clap.VERSION,
	id = CLAP_PLUGIN_ID,
	name = sdk.PLUGIN_NAME,
	vendor = sdk.PLUGIN_VENDOR,
	url = sdk.PLUGIN_URL,
	manual_url = "",
	support_url = "",
	version = sdk.PLUGIN_VERSION,
	description = "",
}

_features: [3]cstring
_desc: sdk.PluginDescriptor
_ctx: runtime.Context
_initialized: bool

clap_init :: proc "system" (plugin_path: cstring) -> c.bool {
	context = runtime.default_context()
	hs.mutex_log_init(hs.get_config().runtime_folder_path, hs.PLUGIN_ID)
	context.logger = hs.get_mutex_logger(.PluginFactory)
	log.info("clap_init")

	_desc = sdk.FALLBACK_API.get_plugin_descriptor()
	_features[0] = clap.FEATURE_INSTRUMENT if _desc.plugin_type == .Instrument else clap.FEATURE_AUDIO_EFFECT
	_features[1] = clap.FEATURE_STEREO if _desc.max_channels >= 2 else clap.FEATURE_MONO
	plugin_desc.features = raw_data(_features[:])

	_ctx = context
	_initialized = true
	return true
}

clap_deinit :: proc "system" () {
	context = _ctx if _initialized else runtime.default_context()
	log.info("clap_deinit")
	hs.hotload_deinit()
	hs.mutex_log_exit()
}

clap_get_plugin_factory :: proc "system" (factory_id: cstring) -> rawptr {
	if string(factory_id) != clap.PLUGIN_FACTORY_ID do return nil
	return &_factory
}

_factory := clap.PluginFactory {
	get_plugin_count = _pf_get_plugin_count,
	get_plugin_descriptor = _pf_get_plugin_descriptor,
	create_plugin = _pf_create_plugin,
}

_pf_get_plugin_count :: proc "system" (factory: ^clap.PluginFactory) -> u32 {
	return 1
}

_pf_get_plugin_descriptor :: proc "system" (factory: ^clap.PluginFactory, idx: u32) -> ^clap.PluginDescriptor {
	return &plugin_desc if idx == 0 else nil
}

_pf_create_plugin :: proc "system" (factory: ^clap.PluginFactory, host: ^clap.Host, plugin_id: cstring) -> ^clap.Plugin {
	context = _ctx
	if !clap.version_is_compatible(host.clap_version) || string(plugin_id) != CLAP_PLUGIN_ID {
		log.errorf("create_plugin refused %q", plugin_id)
		return nil
	}
	hs.hotload_init()
	p := _create_plugin(host)
	return &p.plugin
}

ParamEditKind :: enum u8 {
	Begin,
	Change,
	End,
}

ParamEdit :: struct {
	kind: ParamEditKind,
	param_index: i32,
	normalized: f64,
}

ParamPoint :: struct {
	idx: int,
	offset: i32,
	value: f64,
}

ClapPlugin :: struct {
	plugin: clap.Plugin,

	host: ^clap.Host,
	host_params: ^clap.HostParams,
	host_state: ^clap.HostState,
	host_gui: ^clap.HostGui,
	host_timer_support: ^clap.HostTimerSupport,
	host_posix_fd: ^clap.HostPosixFdSupport,

	proc_rt: hs.ProcessorRuntime,
	ctrl_rt: hs.ControllerRuntime,
	host_api: bridge.HostApi,
	state: hs.StateStore,
	bypass_param_idx: int,
	bypassed: bool,
	state_dirty: bool, // set by load and flush, consumed by process
	channels: int,

	// ui thread -> audio thread
	edits: dsp.RingBuffer(ParamEdit),
	edits_buf: [MAX_PENDING_EDITS]ParamEdit,
	edits_sent: int, // ui thread only
	edits_applied: int, // written by the audio thread

	ctx: runtime.Context,
	audio_ctx: runtime.Context,

	timer: ^plat.Timer,
	host_timer_id: clap.ClapId,
	fd: c.int,
	fd_registered: bool,
}

_from :: proc "contextless" (plugin: ^clap.Plugin) -> ^ClapPlugin {
	return cast(^ClapPlugin)plugin.plugin_data
}

_create_plugin :: proc(host: ^clap.Host) -> ^ClapPlugin {
	log.info("create_clap_plugin")
	p := new(ClapPlugin)
	p.host = host
	p.host_timer_id = clap.INVALID_ID
	p.channels = 2 if _desc.max_channels >= 2 else 1

	p.plugin = {
		desc = &plugin_desc,
		plugin_data = p,
		init = _plugin_init,
		destroy = _plugin_destroy,
		activate = _plugin_activate,
		deactivate = _plugin_deactivate,
		start_processing = _plugin_start_processing,
		stop_processing = _plugin_stop_processing,
		reset = _plugin_reset,
		process = _plugin_process,
		get_extension = _plugin_get_extension,
		on_main_thread = _plugin_on_main_thread,
	}

	p.host_api = bridge.HostApi {
		ctx = bridge.HostHandle(p),
		param_edit_start = _host_param_edit_start,
		param_edit_change = _host_param_edit_change,
		param_edit_end = _host_param_edit_end,
		state_set = _host_state_set,
		state_get = _host_state_get,
		request_resize = _host_request_resize,
	}

	// Params are locked here, bypass is appended after the plugin's
	mod := hs.hotload_current()
	ok := hs.processor_runtime_init(&p.proc_rt, mod, {_BYPASS_PARAM_DESC})
	assert(ok, "invalid param table, see log")
	ok = hs.controller_runtime_init(&p.ctrl_rt, mod, {_BYPASS_PARAM_DESC}, &p.host_api)
	assert(ok, "invalid param table, see log")
	p.bypass_param_idx = p.proc_rt.params.plugin_count

	p.ctx = context
	p.ctx.logger = hs.get_mutex_logger(.Controller)
	p.ctx.temp_allocator = p.ctrl_rt.host_ctx.frame_allocator
	p.audio_ctx = context
	p.audio_ctx.logger = hs.get_mutex_logger(.Processor)
	p.audio_ctx.temp_allocator = p.proc_rt.host_ctx.frame_allocator

	hs.state_store_init(&p.state)
	dsp.ring_init(&p.edits, p.edits_buf[:])
	hs.controller_runtime_set_peer(&p.ctrl_rt, &p.proc_rt)
	p.timer = plat.timer_create(hs.MS_PER_FRAME, _timer_proc, p)

	context = p.ctx
	mod.api.state_changed(&p.ctrl_rt.plugin)
	return p
}

_plugin_init :: proc "system" (plugin: ^clap.Plugin) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	log.info("clap plugin init")
	p.host_params = cast(^clap.HostParams)p.host->get_extension(clap.EXT_PARAMS)
	p.host_state = cast(^clap.HostState)p.host->get_extension(clap.EXT_STATE)
	p.host_gui = cast(^clap.HostGui)p.host->get_extension(clap.EXT_GUI)
	p.host_timer_support = cast(^clap.HostTimerSupport)p.host->get_extension(clap.EXT_TIMER_SUPPORT)
	p.host_posix_fd = cast(^clap.HostPosixFdSupport)p.host->get_extension(clap.EXT_POSIX_FD_SUPPORT)
	return true
}

_plugin_destroy :: proc "system" (plugin: ^clap.Plugin) {
	p := _from(plugin)
	context = p.ctx
	log.info("clap plugin destroy")
	_gui_teardown(p)
	if p.timer != nil {
		free(p.timer)
		p.timer = nil
	}
	hs.controller_runtime_set_peer(&p.ctrl_rt, nil)
	hs.controller_runtime_destroy(&p.ctrl_rt)
	hs.processor_runtime_destroy(&p.proc_rt)
	hs.state_store_destroy(&p.state)
	free(p)
}

_plugin_activate :: proc "system" (plugin: ^clap.Plugin, sample_rate: f64, min_frames_count, max_frames_count: u32) -> c.bool {
	p := _from(plugin)
	context = p.audio_ctx
	log.info("clap plugin activate")
	hs.processor_runtime_setup(&p.proc_rt, sample_rate, i32(max_frames_count))
	return true
}

_plugin_deactivate :: proc "system" (plugin: ^clap.Plugin) {
	p := _from(plugin)
	context = p.audio_ctx
	hs.processor_runtime_reset(&p.proc_rt)
}

_plugin_start_processing :: proc "system" (plugin: ^clap.Plugin) -> c.bool {
	return true
}

_plugin_stop_processing :: proc "system" (plugin: ^clap.Plugin) {
}

_plugin_reset :: proc "system" (plugin: ^clap.Plugin) {
	p := _from(plugin)
	context = p.audio_ctx
	hs.processor_runtime_reset(&p.proc_rt)
}

_plugin_on_main_thread :: proc "system" (plugin: ^clap.Plugin) {
}

_plugin_get_extension :: proc "system" (plugin: ^clap.Plugin, id: cstring) -> rawptr {
	is_instrument := _desc.plugin_type == .Instrument
	switch string(id) {
	case clap.EXT_PARAMS: return &_params_ext
	case clap.EXT_STATE: return &_state_ext
	case clap.EXT_LATENCY: return &_latency_ext
	case clap.EXT_TAIL: return &_tail_ext
	case clap.EXT_AUDIO_PORTS: return &_audio_ports_ext
	case clap.EXT_AUDIO_PORTS_CONFIG: return &_audio_ports_config_ext
	case clap.EXT_GUI: return &_gui_ext
	case clap.EXT_NOTE_PORTS: return &_note_ports_ext if is_instrument else nil
	}
	when ODIN_OS == .Linux {
		switch string(id) {
		case clap.EXT_TIMER_SUPPORT: return &_timer_support_ext
		case clap.EXT_POSIX_FD_SUPPORT: return &_posix_fd_ext
		}
	}
	return nil
}

// Process

_plugin_process :: proc "system" (plugin: ^clap.Plugin, process: ^clap.Process) -> clap.ProcessStatus {
	p := _from(plugin)
	context = p.audio_ctx
	rt := &p.proc_rt
	defer hs.processor_runtime_end_block(rt)

	mod := hs.processor_runtime_begin_block(rt)
	actx := rt.plugin.audio_processor
	num_samples := int(process.frames_count)

	if process.transport != nil {
		_apply_transport(actx, process.transport)
	} else {
		actx.transport.valid = {}
	}

	actx.events = _apply_events(p, process.in_events, process.out_events, num_samples)

	// Restored state reaches smoothers as a change at sample 0, unless the host also moved the param this block
	if intrinsics.atomic_exchange(&p.state_dirty, false) {
		p.bypassed = rt.param_values.values[p.bypass_param_idx] > 0.5
		dirty_changes := make([]sdk.ParameterChange, len(actx.param_changes), context.temp_allocator)
		for i in 0 ..< len(actx.param_changes) {
			if len(actx.param_changes[i]) > 0 do continue
			dirty_changes[i] = {sample_offset = 0, value = rt.param_values.values[i]}
			actx.param_changes[i] = dirty_changes[i:i + 1]
		}
	}

	actx.num_channels = 0
	actx.num_samples = 0

	// bus 0 only
	max_channels := rt.max_channels
	if process.audio_outputs_count > 0 {
		output := &process.audio_outputs[0]
		output.constant_mask = 0
		nc := min(int(output.channel_count), max_channels)
		actx.num_channels = nc
		actx.num_samples = num_samples
		for c in 0 ..< nc {
			actx.outputs[c] = output.data32[c][:num_samples]
		}
		for c in nc ..< int(output.channel_count) {
			mem.zero_slice(output.data32[c][:num_samples])
		}
	}
	// cleared first so a narrower input bus can't leave stale slices from an earlier call
	for c in 0 ..< max_channels {
		actx.inputs[c] = nil
	}
	if process.audio_inputs_count > 0 {
		input := process.audio_inputs[0]
		nc := min(int(input.channel_count), max_channels)
		for c in 0 ..< nc {
			actx.inputs[c] = input.data32[c][:num_samples]
		}
	}

	if p.bypassed {
		for i in 0 ..< process.audio_outputs_count {
			output := process.audio_outputs[i]
			channels: u32
			if i < process.audio_inputs_count {
				input := process.audio_inputs[i]
				channels = min(input.channel_count, output.channel_count)
				for c in 0 ..< channels {
					copy(output.data32[c][:num_samples], input.data32[c][:num_samples])
				}
			}
			for c in channels ..< output.channel_count {
				mem.zero_slice(output.data32[c][:num_samples])
			}
		}
		return .CONTINUE
	}

	mod.api.process_audio(&rt.plugin)
	return .CONTINUE
}

_beats :: proc "contextless" (t: clap.BeatTime) -> f64 {
	return f64(t) / f64(clap.BEATTIME_FACTOR)
}

_apply_transport :: proc(actx: ^sdk.AudioProcessContext, t: ^clap.EventTransport) {
	tr := &actx.transport
	tr.valid = {.Playing, .CycleActive}
	tr.playing = .IS_PLAYING in t.flags
	tr.cycle_active = .IS_LOOP_ACTIVE in t.flags

	if .HAS_TEMPO in t.flags {
		tr.tempo = t.tempo
		tr.valid += {.Tempo}
	}
	if .HAS_TIME_SIGNATURE in t.flags {
		tr.time_sig_numerator = i32(t.tsig_num)
		tr.time_sig_denominator = i32(t.tsig_denom)
		tr.valid += {.TimeSig}
	}
	if .HAS_BEATS_TIMELINE in t.flags {
		tr.beat_position = _beats(t.song_pos_beats)
		tr.bar_position = _beats(t.bar_start)
		tr.cycle_start = _beats(t.loop_start_beats)
		tr.cycle_end = _beats(t.loop_end_beats)
		tr.valid += {.BeatPosition, .BarPosition, .CyclePoints}
	}
	// clap has no sample timeline
	if .HAS_SECONDS_TIMELINE in t.flags {
		pos := i64(math.round(f64(t.song_pos_seconds) / f64(clap.SECTIME_FACTOR) * actx.sample_rate))
		tr.sample_position = pos
		actx.project_time_samples = pos
		tr.valid += {.SamplePosition}
	}
}

_event_header :: proc "contextless" ($T: typeid, type: clap.EventType) -> clap.EventHeader {
	return {size = size_of(T), space_id = clap.CORE_EVENT_SPACE_ID, type = type}
}

// num_samples 0 means a flush outside process
_apply_events :: proc(p: ^ClapPlugin, in_events: ^clap.InputEvents, out_events: ^clap.OutputEvents, num_samples: int) -> []bridge.Event {
	rt := &p.proc_rt
	points := make([dynamic]ParamPoint, context.temp_allocator)
	events := make([dynamic]bridge.Event, context.temp_allocator)

	// ui edits go to the host as output events and apply at sample 0
	drained: [MAX_PENDING_EDITS]ParamEdit
	n := dsp.ring_read(&p.edits, drained[:])
	for e in drained[:n] {
		idx := int(e.param_index)
		if idx < 0 || idx >= len(rt.params.descs) do continue
		id := rt.params.host_ids[idx]
		switch e.kind {
		case .Begin:
			ev := clap.EventParamGesture{header = _event_header(clap.EventParamGesture, .PARAM_GESTURE_BEGIN), param_id = id}
			if out_events != nil do out_events->try_push(&ev.header)
		case .End:
			ev := clap.EventParamGesture{header = _event_header(clap.EventParamGesture, .PARAM_GESTURE_END), param_id = id}
			if out_events != nil do out_events->try_push(&ev.header)
		case .Change:
			desc := rt.params.descs[idx]
			plain := bridge.normalized_to_param(e.normalized, desc)
			ev := clap.EventParamValue {
				header = _event_header(clap.EventParamValue, .PARAM_VALUE),
				param_id = id,
				note_id = -1, port_index = -1, channel = -1, key = -1,
				value = _param_to_clap(plain, desc),
			}
			if out_events != nil do out_events->try_push(&ev.header)
			append(&points, ParamPoint{idx, 0, plain})
		}
	}

	count := in_events->size() if in_events != nil else 0
	for i in 0 ..< count {
		h := in_events->get(i)
		if h == nil || h.space_id != clap.CORE_EVENT_SPACE_ID do continue
		offset := i32(h.time)
		#partial switch h.type {
		case .PARAM_VALUE:
			ev := cast(^clap.EventParamValue)h
			idx, known := hs.param_index_by_host_id(&rt.params, ev.param_id)
			if !known do continue
			append(&points, ParamPoint{idx, offset, _clap_to_param(ev.value, rt.params.descs[idx])})
		case .NOTE_ON:
			ev := cast(^clap.EventNote)h
			e := bridge.Event{sample_offset = offset, kind = .NoteOn}
			e.note_on = {note_id = ev.note_id, channel = ev.channel, pitch = ev.key, velocity = f32(ev.velocity)}
			append(&events, e)
		case .NOTE_OFF:
			ev := cast(^clap.EventNote)h
			e := bridge.Event{sample_offset = offset, kind = .NoteOff}
			e.note_off = {note_id = ev.note_id, channel = ev.channel, pitch = ev.key, velocity = f32(ev.velocity)}
			append(&events, e)
		case .MIDI:
			ev := cast(^clap.EventMidi)h
			if e, ok := _midi_to_event(ev.data, offset); ok do append(&events, e)
		}
	}

	for pt in points {
		// Bypass param is handled by the static layer, not forwarded
		if pt.idx == p.bypass_param_idx {
			p.bypassed = pt.value > 0.5
			rt.param_values.values[pt.idx] = 1 if p.bypassed else 0
		} else {
			rt.param_values.values[pt.idx] = pt.value
		}
	}
	intrinsics.atomic_store_explicit(&p.edits_applied, p.edits_applied + n, .Release)

	if num_samples == 0 {
		if len(points) > 0 do intrinsics.atomic_store(&p.state_dirty, true)
		return nil
	}

	actx := rt.plugin.audio_processor
	nparams := len(actx.param_changes)
	if len(points) > 0 {
		starts := make([]int, nparams + 1, context.temp_allocator)
		for pt in points {
			if pt.idx < nparams do starts[pt.idx + 1] += 1
		}
		for i in 1 ..< len(starts) do starts[i] += starts[i - 1]
		changes := make([]sdk.ParameterChange, starts[nparams], context.temp_allocator)
		filled := make([]int, nparams, context.temp_allocator)
		for pt in points {
			if pt.idx >= nparams do continue
			changes[starts[pt.idx] + filled[pt.idx]] = {sample_offset = clamp(pt.offset, 0, i32(num_samples - 1)), value = pt.value}
			filled[pt.idx] += 1
		}
		for i in 0 ..< nparams {
			if starts[i + 1] > starts[i] do actx.param_changes[i] = changes[starts[i]:starts[i + 1]]
		}
	}

	for &e in events {
		e.sample_offset = clamp(e.sample_offset, 0, i32(num_samples - 1))
	}
	return events[:]
}

_midi_to_event :: proc(data: [3]u8, offset: i32) -> (e: bridge.Event, ok: bool) {
	e.sample_offset = offset
	channel := i16(data[0] & 0x0F)
	switch data[0] & 0xF0 {
	case 0x90:
		if data[2] > 0 {
			e.kind = .NoteOn
			e.note_on = {note_id = -1, channel = channel, pitch = i16(data[1]), velocity = f32(data[2]) / 127}
			return e, true
		}
		fallthrough
	case 0x80:
		e.kind = .NoteOff
		e.note_off = {note_id = -1, channel = channel, pitch = i16(data[1]), velocity = f32(data[2]) / 127}
		return e, true
	case 0xB0:
		e.kind = .CC
		e.cc = {channel = channel, controller = i16(data[1]), value = f32(data[2]) / 127}
		return e, true
	case 0xE0:
		raw := i32(data[1]) | i32(data[2]) << 7
		e.kind = .PitchBend
		e.pitch_bend = {channel = channel, value = clamp(f32(raw - 8192) / 8192, -1, 1)}
		return e, true
	}
	return
}

// Params
// clap values are normalized, or the step index for stepped params

_param_scale :: proc(desc: bridge.ParamDescriptor) -> f64 {
	return f64(desc.step_count) if desc.step_count > 0 else 1
}

_clap_to_param :: proc(value: f64, desc: bridge.ParamDescriptor) -> f64 {
	return bridge.normalized_to_param(value / _param_scale(desc), desc)
}

_param_to_clap :: proc(plain: f64, desc: bridge.ParamDescriptor) -> f64 {
	v := bridge.param_to_normalized(plain, desc) * _param_scale(desc)
	return math.round(v) if desc.step_count > 0 else v
}

_copy_cstring :: proc "contextless" (dst: []u8, s: string) {
	if len(dst) == 0 do return
	n := copy(dst[:len(dst) - 1], s)
	dst[n] = 0
}

_params_ext := clap.PluginParams {
	count = _params_count,
	get_info = _params_get_info,
	get_value = _params_get_value,
	value_to_text = _params_value_to_text,
	text_to_value = _params_text_to_value,
	flush = _params_flush,
}

_params_count :: proc "system" (plugin: ^clap.Plugin) -> u32 {
	return u32(len(_from(plugin).ctrl_rt.params.descs))
}

_params_get_info :: proc "system" (plugin: ^clap.Plugin, param_index: u32, info: ^clap.ParamInfo) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	if int(param_index) >= len(p.ctrl_rt.params.descs) do return false
	idx := int(param_index)
	desc := hs.param_desc_live(&p.ctrl_rt.params, idx)

	flags := clap.ParamInfoFlagSet{}
	if .Automatable in desc.flags do flags += {.IS_AUTOMATABLE}
	if .ReadOnly in desc.flags do flags += {.IS_READONLY}
	if .WrapAround in desc.flags do flags += {.IS_PERIODIC}
	if .Hidden in desc.flags do flags += {.IS_HIDDEN}
	if desc.step_count > 0 do flags += {.IS_STEPPED}
	if .List in desc.flags && desc.step_count > 0 do flags += {.IS_ENUM}
	if idx == p.bypass_param_idx do flags += {.IS_BYPASS}

	info^ = {
		id = p.ctrl_rt.params.host_ids[idx],
		flags = flags,
		min_value = 0,
		max_value = _param_scale(desc),
		default_value = _param_to_clap(desc.default_value, desc),
	}
	_copy_cstring(info.name[:], desc.name)
	return true
}

_params_get_value :: proc "system" (plugin: ^clap.Plugin, param_id: clap.ClapId, out_value: ^f64) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	idx, known := hs.param_index_by_host_id(&p.proc_rt.params, param_id)
	if !known do return false
	out_value^ = _param_to_clap(p.proc_rt.param_values.values[idx], p.proc_rt.params.descs[idx])
	return true
}

_params_value_to_text :: proc "system" (plugin: ^clap.Plugin, param_id: clap.ClapId, value: f64, out_buffer: [^]c.char, out_buffer_capacity: u32) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	idx, known := hs.param_index_by_host_id(&p.ctrl_rt.params, param_id)
	if !known || out_buffer_capacity == 0 do return false
	desc := hs.param_desc_live(&p.ctrl_rt.params, idx)
	buffer: [256]u8
	text := bridge.param_format_value_with_unit(_clap_to_param(value, desc), desc, buffer[:])
	_copy_cstring(out_buffer[:out_buffer_capacity], text)
	return true
}

_params_text_to_value :: proc "system" (plugin: ^clap.Plugin, param_id: clap.ClapId, param_value_text: cstring, out_value: ^f64) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	idx, known := hs.param_index_by_host_id(&p.ctrl_rt.params, param_id)
	if !known do return false
	desc := hs.param_desc_live(&p.ctrl_rt.params, idx)
	plain, ok := bridge.param_parse_value(string(param_value_text), desc)
	if !ok do return false
	out_value^ = _param_to_clap(plain, desc)
	return true
}

// never runs alongside process
_params_flush :: proc "system" (plugin: ^clap.Plugin, in_events: ^clap.InputEvents, out_events: ^clap.OutputEvents) {
	p := _from(plugin)
	context = p.audio_ctx
	_apply_events(p, in_events, out_events, 0)
	free_all(context.temp_allocator)
}

_push_edit :: proc(p: ^ClapPlugin, e: ParamEdit) {
	if dsp.ring_try_write(&p.edits, e) {
		p.edits_sent += 1
	} else {
		log.warnf("param edit queue full, dropped edit of %v", e.param_index)
	}
	if p.host_params != nil do p.host_params.request_flush(p.host)
}

_host_param_edit_start :: proc(ctx: bridge.HostHandle, param_index: i32) {
	p := cast(^ClapPlugin)ctx
	context = p.ctx
	_push_edit(p, {kind = .Begin, param_index = param_index})
}

_host_param_edit_change :: proc(ctx: bridge.HostHandle, param_index: i32, normalized_value: f64) {
	p := cast(^ClapPlugin)ctx
	context = p.ctx
	_push_edit(p, {kind = .Change, param_index = param_index, normalized = normalized_value})
}

_host_param_edit_end :: proc(ctx: bridge.HostHandle, param_index: i32) {
	p := cast(^ClapPlugin)ctx
	context = p.ctx
	_push_edit(p, {kind = .End, param_index = param_index})
}

// processor values are the source of truth, skipped until it has applied every ui edit
_sync_controller_params :: proc(p: ^ClapPlugin) {
	if intrinsics.atomic_load_explicit(&p.edits_applied, .Acquire) != p.edits_sent do return
	copy(p.ctrl_rt.param_values.values, p.proc_rt.param_values.values)
}

// State

_state_ext := clap.PluginState {
	save = _state_save,
	load = _state_load,
}

_state_save :: proc "system" (plugin: ^clap.Plugin, stream: ^clap.OStream) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	data := hs.serialize_state(&p.proc_rt.params, &p.proc_rt.param_values, &p.state)
	defer delete(data)
	written := 0
	for written < len(data) {
		n := stream->write(raw_data(data[written:]), u64(len(data) - written))
		if n <= 0 do return false
		written += int(n)
	}
	return true
}

_state_load :: proc "system" (plugin: ^clap.Plugin, stream: ^clap.IStream) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	data: [dynamic]u8
	defer delete(data)
	chunk: [4096]u8
	for {
		n := stream->read(&chunk, len(chunk))
		if n < 0 do return false
		if n == 0 do break
		append(&data, ..chunk[:min(int(n), len(chunk))])
	}
	if len(data) == 0 do return true
	if !hs.deserialize_state(&p.proc_rt.params, &p.proc_rt.param_values, &p.state, data[:]) do return false
	intrinsics.atomic_store(&p.state_dirty, true)

	hs.deserialize_state(&p.ctrl_rt.params, &p.ctrl_rt.param_values, nil, data[:])
	mod := hs.controller_runtime_sync(&p.ctrl_rt, true)
	mod.api.state_changed(&p.ctrl_rt.plugin)
	return true
}

_host_state_set :: proc(ctx: bridge.HostHandle, key: string, bytes: []u8) {
	p := cast(^ClapPlugin)ctx
	context = p.ctx
	hs.state_store_set(&p.state, key, bytes)
	if p.host_state != nil do p.host_state.mark_dirty(p.host)
}

_host_state_get :: proc(ctx: bridge.HostHandle, key: string) -> []u8 {
	p := cast(^ClapPlugin)ctx
	return hs.state_store_get(&p.state, key)
}

// Latency and tail

_latency_ext := clap.PluginLatency {
	get = proc "system" (plugin: ^clap.Plugin) -> u32 {
		p := _from(plugin)
		context = p.ctx
		return hs.processor_runtime_latency_samples(&p.proc_rt)
	},
}

_tail_ext := clap.PluginTail {
	get = proc "system" (plugin: ^clap.Plugin) -> u32 {
		p := _from(plugin)
		context = p.ctx
		return hs.processor_runtime_tail_samples(&p.proc_rt)
	},
}

// Audio and note ports

_port_type :: proc "contextless" (channels: int) -> cstring {
	switch channels {
	case 1: return clap.PORT_MONO
	case 2: return clap.PORT_STEREO
	}
	return nil
}

_audio_ports_ext := clap.PluginAudioPorts {
	count = _audio_ports_count,
	get = _audio_ports_get,
}

_audio_ports_count :: proc "system" (plugin: ^clap.Plugin, is_input: c.bool) -> u32 {
	return 0 if is_input && _desc.plugin_type == .Instrument else 1
}

_audio_ports_get :: proc "system" (plugin: ^clap.Plugin, index: u32, is_input: c.bool, info: ^clap.AudioPortInfo) -> c.bool {
	p := _from(plugin)
	if index != 0 || _audio_ports_count(plugin, is_input) == 0 do return false
	info^ = {
		id = 0,
		flags = {.IS_MAIN},
		channel_count = u32(p.channels),
		port_type = _port_type(p.channels),
		in_place_pair = clap.INVALID_ID,
	}
	_copy_cstring(info.name[:], "Main")
	return true
}

// config id is the channel count
_audio_ports_config_ext := clap.PluginAudioPortsConfig {
	count = _audio_ports_config_count,
	get = _audio_ports_config_get,
	select = _audio_ports_config_select,
}

_audio_ports_config_count :: proc "system" (plugin: ^clap.Plugin) -> u32 {
	return 2 if _desc.max_channels >= 2 else 1
}

_audio_ports_config_get :: proc "system" (plugin: ^clap.Plugin, index: u32, config: ^clap.AudioPortsConfig) -> c.bool {
	if index >= _audio_ports_config_count(plugin) do return false
	channels := _audio_ports_config_count(plugin) - index
	has_input := _desc.plugin_type != .Instrument
	config^ = {
		id = channels,
		input_port_count = 1 if has_input else 0,
		output_port_count = 1,
		has_main_input = has_input,
		main_input_channel_count = channels if has_input else 0,
		main_input_port_type = _port_type(int(channels)) if has_input else nil,
		has_main_output = true,
		main_output_channel_count = channels,
		main_output_port_type = _port_type(int(channels)),
	}
	_copy_cstring(config.name[:], "Stereo" if channels == 2 else "Mono")
	return true
}

_audio_ports_config_select :: proc "system" (plugin: ^clap.Plugin, config_id: clap.ClapId) -> c.bool {
	if config_id < 1 || config_id > _audio_ports_config_count(plugin) do return false
	_from(plugin).channels = int(config_id)
	return true
}

_note_ports_ext := clap.PluginNotePorts {
	count = proc "system" (plugin: ^clap.Plugin, is_input: c.bool) -> u32 {
		return 1 if is_input && _desc.plugin_type == .Instrument else 0
	},
	get = proc "system" (plugin: ^clap.Plugin, index: u32, is_input: c.bool, info: ^clap.NotePortInfo) -> c.bool {
		if index != 0 || !is_input || _desc.plugin_type != .Instrument do return false
		info^ = {
			id = 0,
			supported_dialects = {.CLAP, .MIDI},
			preferred_dialect = {.CLAP},
		}
		_copy_cstring(info.name[:], "Event In")
		return true
	},
}

// Gui

_gui_ext := clap.PluginGui {
	is_api_supported = _gui_is_api_supported,
	get_preferred_api = _gui_get_preferred_api,
	create = _gui_create,
	destroy = _gui_destroy,
	set_scale = _gui_set_scale,
	get_size = _gui_get_size,
	can_resize = _gui_can_resize,
	get_resize_hints = _gui_get_resize_hints,
	adjust_size = _gui_adjust_size,
	set_size = _gui_set_size,
	set_parent = _gui_set_parent,
	set_transient = _gui_set_transient,
	suggest_title = _gui_suggest_title,
	show = _gui_show,
	hide = _gui_hide,
}

_timer_proc :: proc(timer: ^plat.Timer) {
	p := cast(^ClapPlugin)timer.data
	context = p.ctx
	if p.ctrl_rt.renderer == nil do return

	// Only draw if enough time has passed since last draw (avoid fighting with input callback)
	MIN_FRAME_INTERVAL :: hs.MS_PER_FRAME * time.Millisecond
	if time.tick_since(p.ctrl_rt.plugin.last_draw_time) < MIN_FRAME_INTERVAL do return

	_sync_controller_params(p)
	hs.controller_runtime_frame(&p.ctrl_rt, true)
}

_repaint_callback :: proc "c" (data: rawptr) {
	p := cast(^ClapPlugin)data
	context = p.ctx
	_sync_controller_params(p)
	hs.controller_runtime_frame(&p.ctrl_rt, true)
}

// no open view means the next open uses view_bounds
_host_request_resize :: proc(ctx: bridge.HostHandle, width, height: i32) -> bool {
	p := cast(^ClapPlugin)ctx
	context = p.ctx
	if p.host_gui == nil || p.ctrl_rt.renderer == nil do return true
	if !p.host_gui.request_resize(p.host, u32(width), u32(height)) {
		log.warnf("host refused resize to %vx%v", width, height)
		return false
	}
	// the host may skip set_size, the next frame picks the new size up
	plat.renderer_resize(p.ctrl_rt.renderer, width, height)
	return true
}

_gui_teardown :: proc(p: ^ClapPlugin) {
	when ODIN_OS == .Linux {
		if p.host_timer_id != clap.INVALID_ID {
			p.host_timer_support.unregister_timer(p.host, p.host_timer_id)
			p.host_timer_id = clap.INVALID_ID
		}
		if p.fd_registered {
			p.host_posix_fd.unregister_fd(p.host, p.fd)
			p.fd_registered = false
		}
	}
	if p.timer != nil && plat.timer_running(p.timer) do plat.timer_stop(p.timer)
	hs.controller_runtime_detach_view(&p.ctrl_rt)
}

_gui_is_api_supported :: proc "system" (plugin: ^clap.Plugin, api: cstring, is_floating: c.bool) -> c.bool {
	return !is_floating && string(api) == _WINDOW_API
}

_gui_get_preferred_api :: proc "system" (plugin: ^clap.Plugin, api: ^cstring, is_floating: ^c.bool) -> c.bool {
	api^ = _WINDOW_API
	is_floating^ = false
	return true
}

_gui_create :: proc "system" (plugin: ^clap.Plugin, api: cstring, is_floating: c.bool) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	log.info("gui create")
	return _gui_is_api_supported(plugin, api, is_floating)
}

_gui_destroy :: proc "system" (plugin: ^clap.Plugin) {
	p := _from(plugin)
	context = p.ctx
	log.info("gui destroy")
	_gui_teardown(p)
}

_gui_set_scale :: proc "system" (plugin: ^clap.Plugin, scale: f64) -> c.bool {
	return false
}

_gui_get_size :: proc "system" (plugin: ^clap.Plugin, width, height: ^u32) -> c.bool {
	p := _from(plugin)
	rect := p.ctrl_rt.plugin.view_bounds
	width^ = u32(rect.w)
	height^ = u32(rect.h)
	return true
}

_gui_can_resize :: proc "system" (plugin: ^clap.Plugin) -> c.bool {
	return _from(plugin).ctrl_rt.view_config.resizable
}

_gui_get_resize_hints :: proc "system" (plugin: ^clap.Plugin, hints: ^clap.GuiResizeHints) -> c.bool {
	cfg := _from(plugin).ctrl_rt.view_config
	hints^ = {
		can_resize_horizontally = cfg.resizable,
		can_resize_vertically = cfg.resizable,
		preserve_aspect_ratio = cfg.aspect_ratio > 0,
		aspect_ratio_width = u32(cfg.aspect_ratio * 1000 + 0.5),
		aspect_ratio_height = 1000,
	}
	return true
}

_gui_adjust_size :: proc "system" (plugin: ^clap.Plugin, width, height: ^u32) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	cur := p.ctrl_rt.plugin.view_bounds
	w, h := i32(width^), i32(height^)
	_clamp_to_view_config(&w, &h, cur.w, cur.h, sdk.zoom_view_config(p.ctrl_rt.view_config, sdk.ui_zoom(&p.ctrl_rt.plugin)))
	width^ = u32(w)
	height^ = u32(h)
	return true
}

_gui_set_size :: proc "system" (plugin: ^clap.Plugin, width, height: u32) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	rect := sdk.RectI32{0, 0, i32(width), i32(height)}
	if p.ctrl_rt.renderer != nil do plat.renderer_resize(p.ctrl_rt.renderer, rect.w, rect.h)
	if p.ctrl_rt.in_frame do return true
	mod := hs.controller_runtime_sync(&p.ctrl_rt, true)
	mod.api.view_resized(&p.ctrl_rt.plugin, rect)
	return true
}

_gui_set_parent :: proc "system" (plugin: ^clap.Plugin, window: ^clap.Window) -> c.bool {
	p := _from(plugin)
	context = p.ctx
	if window == nil || string(window.api) != _WINDOW_API do return false

	when ODIN_OS == .Linux {
		parent := rawptr(uintptr(window.x11))
	} else {
		parent := window.ptr
	}

	_sync_controller_params(p)
	if !hs.controller_runtime_attach_view(&p.ctrl_rt, parent, _repaint_callback, p, true) {
		log.error("gui set_parent failed to create renderer")
		return false
	}
	if !plat.timer_running(p.timer) do plat.timer_start(p.timer)

	when ODIN_OS == .Linux {
		if p.host_timer_support == nil || p.host_posix_fd == nil {
			log.error("gui set_parent: host has no timer or fd support, view will not update")
		}
		if p.host_timer_support != nil && !p.host_timer_support.register_timer(p.host, hs.MS_PER_FRAME, &p.host_timer_id) {
			log.error("gui set_parent: register_timer failed")
			p.host_timer_id = clap.INVALID_ID
		}
		if p.host_posix_fd != nil {
			p.fd = c.int(plat.renderer_connection_fd(p.ctrl_rt.renderer))
			p.fd_registered = bool(p.host_posix_fd.register_fd(p.host, p.fd, {.READ}))
			if !p.fd_registered do log.error("gui set_parent: register_fd failed")
		}
	}

	log.info("gui set_parent created window")
	return true
}

_gui_set_transient :: proc "system" (plugin: ^clap.Plugin, window: ^clap.Window) -> c.bool {
	return false
}

_gui_suggest_title :: proc "system" (plugin: ^clap.Plugin, title: cstring) {
}

_gui_show :: proc "system" (plugin: ^clap.Plugin) -> c.bool {
	return true
}

_gui_hide :: proc "system" (plugin: ^clap.Plugin) -> c.bool {
	return true
}

// Linux has no UI thread timer, so platform timers are polled from the host's run loop
_timer_support_ext := clap.PluginTimerSupport {
	on_timer = proc "system" (plugin: ^clap.Plugin, timer_id: clap.ClapId) {
		p := _from(plugin)
		context = p.ctx
		when ODIN_OS == .Linux {
			plat.timer_poll()
		}
	},
}

_posix_fd_ext := clap.PluginPosixFdSupport {
	on_fd = proc "system" (plugin: ^clap.Plugin, fd: c.int, flags: clap.PosixFdFlagSet) {
		p := _from(plugin)
		context = p.ctx
		_sync_controller_params(p)
		hs.controller_runtime_input(&p.ctrl_rt, true)
	},
}

// Ratio-compare aspect lock, same as the vst3 layer
_clamp_to_view_config :: proc(w, h: ^i32, cur_w, cur_h: i32, cfg: sdk.ViewConfig) {
	if cfg.aspect_ratio > 0 && h^ > 0 && cur_h > 0 {
		old_ratio := f32(cur_w) / f32(cur_h)
		new_ratio := f32(w^) / f32(h^)
		if new_ratio > old_ratio {
			h^ = i32(f32(w^) / cfg.aspect_ratio + 0.5)
		} else {
			w^ = i32(f32(h^) * cfg.aspect_ratio + 0.5)
		}
	}

	// Re-snap the other dim after each clamp so it doesn't drift out of ratio
	if cfg.min_width > 0 && w^ < cfg.min_width {
		w^ = cfg.min_width
		if cfg.aspect_ratio > 0 do h^ = i32(f32(w^) / cfg.aspect_ratio + 0.5)
	}
	if cfg.min_height > 0 && h^ < cfg.min_height {
		h^ = cfg.min_height
		if cfg.aspect_ratio > 0 do w^ = i32(f32(h^) * cfg.aspect_ratio + 0.5)
	}
	if cfg.max_width > 0 && w^ > cfg.max_width {
		w^ = cfg.max_width
		if cfg.aspect_ratio > 0 do h^ = i32(f32(w^) / cfg.aspect_ratio + 0.5)
	}
	if cfg.max_height > 0 && h^ > cfg.max_height {
		h^ = cfg.max_height
		if cfg.aspect_ratio > 0 do w^ = i32(f32(h^) * cfg.aspect_ratio + 0.5)
	}
}
