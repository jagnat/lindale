package sdk

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:log"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import b "../bridge"
import dsp "../dsp"

_active_plugin: PluginApi

register_plugin :: proc "contextless" (api: PluginApi) {
	_active_plugin = api
}

plugin_api :: proc() -> PluginApi {
	return _active_plugin
}

ParamDescriptor :: b.ParamDescriptor
ParamCurve :: b.ParamCurve

ParamIndex :: distinct int

// Flattens a [Param]ParamDescriptor table for PluginDescriptor
// Enum order can change between versions, saved state and host ids come from ParamDescriptor.id
param_table :: proc(table: ^[$E]b.ParamDescriptor) -> []b.ParamDescriptor where intrinsics.type_enum_is_contiguous(E) {
	#assert(int(min(E)) == 0)
	return slice.enumerated_array(table)
}

ParameterChange :: struct {
	sample_offset: i32,
	value: f64,
}

TransportValidFlags :: enum u8 {
	Tempo,
	TimeSig,
	BeatPosition,
	BarPosition,
	SamplePosition,
	CycleActive,
	CyclePoints,
	Playing,
}

TransportValidFlagSet :: bit_set[TransportValidFlags]

TransportState :: struct {
	playing: bool,
	tempo: f64,
	time_sig_numerator: i32,
	time_sig_denominator: i32,
	beat_position: f64,
	bar_position: f64,
	sample_position: i64,
	cycle_active: bool,
	cycle_start: f64,
	cycle_end: f64,
	valid: TransportValidFlagSet,
}

AudioProcessContext :: struct {
	// Host-written fields (set by the VST layer before calling process)
	sample_rate: f64,
	max_block_size: i32,
	project_time_samples: i64,
	outputs: [][]f32,
	inputs: [][]f32,
	num_channels: int,
	num_samples: int,
	param_changes: [][]ParameterChange,
	events: []b.Event,
	transport: TransportState,

	// Framework-managed fields (set during setup_processor)
	smoothers: []dsp.Smoother,
	change_indices: []int,
}

// nil when unlinked, before setup, or when the state was built by another DLL
peer_state :: proc(plug: ^PluginController, $T: typeid) -> ^T {
	if plug == nil || plug.peer_state == nil do return nil
	return cast(^T)plug.peer_state
}

// Stable for the entire lifetime of a plugin instance
PluginProcessor :: struct {
	host: ^b.HostContext,

	// User code state allocated by plugin
	// Will get reset (through setup_processor) on hotreload
	state: rawptr,
	audio_processor: ^AudioProcessContext,
}

PluginController :: struct {
	host: ^b.HostContext,

	processor_peer: ^PluginProcessor,
	peer_state: rawptr, // valid during draw only, read via sdk.peer_state

	// User code state allocated by plugin
	// Will get reset (through setup_controller) on hotreload
	state: rawptr,

	draw: ^DrawContext,
	ui: ^UIContext,
	keys: b.KeyState,
	input: b.InputQueue, // drained into ui.raw_mouse and keys by ui_frame_begin
	view_bounds: RectI32,
	zoom: f32, // 0 means 1, read through view_zoom
	pending_zoom: f32, // applied before the next draw
	design_size: [2]i32,
	image_textures: [dynamic]ImageTexture,
	display_mod: [dynamic]f32, // per-param normalized modulation offset for UI display
	in_draw: bool,
	last_draw_time: time.Tick,
	frame_dt: f32, // seconds since previous draw
}

FALLBACK_API :: PluginApi {
	get_plugin_descriptor  = framework_get_plugin_descriptor,

	setup_controller       = framework_setup_controller,
	draw                   = framework_draw,
	view_attached          = framework_view_attached,
	view_removed           = framework_view_removed,
	view_resized           = framework_view_resized,
	state_changed          = framework_state_changed,

	setup_processor        = framework_setup_processor,
	process_audio          = framework_process_audio,
	get_latency_samples    = framework_get_latency_samples,
	get_tail_samples       = framework_get_tail_samples,
	reset                  = framework_reset,
}

// Required procs: just pass through to the plugin vtable

framework_get_plugin_descriptor :: proc() -> PluginDescriptor {
	return plugin_api().get_plugin_descriptor()
}

framework_process_audio :: proc(plug: ^PluginProcessor) {
	when ODIN_DEBUG do context.allocator = mem.panic_allocator()
	actx := plug.audio_processor
	if actx == nil do return
	if actx.num_channels == 0 || actx.num_samples == 0 {
		// flush calls still carry param changes
		apply_param_changes(actx, int(max(i32)))
		return
	}
	if plugin_api().process_audio != nil do plugin_api().process_audio(plug)
}

framework_draw :: proc(plug: ^PluginController) {
	if plug.draw == nil || plug.ui == nil do return
	if plug.in_draw {
		log.warn("Re-entrant draw detected!")
		return
	}
	plug.in_draw = true
	defer plug.in_draw = false

	if plug.pending_zoom > 0 {
		z := plug.pending_zoom
		plug.pending_zoom = 0
		api := plug.host.host_api
		if _zoom_apply(plug, z) && api != nil && api.state_set != nil do api.state_set(api.ctx, ZOOM_STATE_KEY, mem.ptr_to_bytes(&z))
	}
	draw_set_clear_color(plug.draw, plug.ui.theme.bg)
	_draw_clear(plug.draw)
	if plugin_api().draw != nil do plugin_api().draw(plug)
	plug.ui.raw_mouse = {pos = plug.ui.raw_mouse.pos, down = plug.ui.raw_mouse.down, modifiers = plug.ui.raw_mouse.modifiers}
	plug.keys = {down = plug.keys.down, editing = plug.keys.editing}

	_draw_submit(plug.draw)
}

// Optional procs: framework does its own work, then delegates if the plugin opted in.

framework_setup_controller :: proc(plug: ^PluginController) -> rawptr {
	// fontstash and UIContext live on session_allocator so struct layout changes survive hot-reload
	plug.draw = new(DrawContext, plug.host.session_allocator)
	plug.draw.plugin = plug
	plug.draw.clear_color = {0, 0, 0, 1}
	plug.draw.images.allocator = plug.host.session_allocator
	_font_init(&plug.draw.font_state, _font_ttf, plug.host.session_allocator)
	plug.draw.initialized = true

	plug.ui = new(UIContext, plug.host.session_allocator)
	plug.ui.plugin = plug
	// reload drops the edit
	if plug.keys.editing && plug.host.renderer != nil && plug.host.platform != nil && plug.host.platform.set_keyboard_focus != nil {
		plug.host.platform.set_keyboard_focus(plug.host.renderer, false)
	}
	plug.keys = {}
	plug.ui.theme = DEFAULT_THEME

	plug.state = nil
	if plugin_api().setup_controller != nil do plug.state = plugin_api().setup_controller(plug)
	_sweep_image_textures(plug)
	return plug.state
}

_sweep_image_textures :: proc(plug: ^PluginController) {
	used := make([]bool, len(plug.image_textures), plug.host.frame_allocator)
	if plug.draw != nil {
		for img in plug.draw.images {
			if img.slot >= 0 && img.slot < len(used) do used[img.slot] = true
		}
	}
	p := plug.host.platform if plug.host != nil else nil
	r := plug.host.renderer if plug.host != nil else nil
	for &t, i in plug.image_textures {
		if t.key == 0 || used[i] do continue
		if r != nil && p != nil && t.handle != b.INVALID_TEXTURE do p.destroy_texture(r, t.handle)
		t = {}
	}
}

framework_view_attached :: proc(plug: ^PluginController) {
	if plug.draw != nil {
		_font_invalidate_texture(&plug.draw.font_state)
		for &img in plug.draw.images do img.uploaded = 0
	}
	// the old renderer took its textures with it
	for &t in plug.image_textures do t.handle = b.INVALID_TEXTURE
	if plugin_api().view_attached != nil do plugin_api().view_attached(plug)
}

framework_view_removed :: proc(plug: ^PluginController) {
	if plug.ui != nil {
		ui_keyboard_release(plug.ui)
		_ui_edit_end_all(plug.ui)
		plug.ui.active_id = 0
		plug.ui.open_popup_count = 0
		plug.ui.raw_mouse = {}
	}
	plug.keys = {}
	plug.input = {}
	if plug.draw != nil {
		_font_invalidate_texture(&plug.draw.font_state)
	}
	if plugin_api().view_removed != nil do plugin_api().view_removed(plug)
}

framework_view_resized :: proc(plug: ^PluginController, rect: RectI32) {
	plug.view_bounds = rect
	if plugin_api().view_resized != nil do plugin_api().view_resized(plug, rect)
}

framework_state_changed :: proc(plug: ^PluginController) {
	if zoom, ok := slice.to_type(state_get(plug, ZOOM_STATE_KEY), f32); ok do _zoom_apply(plug, zoom)
	if plugin_api().state_changed != nil do plugin_api().state_changed(plug)
}

ZOOM_STATE_KEY :: b.RESERVED_ID_PREFIX + "zoom"

view_zoom :: proc(plug: ^PluginController) -> f32 {
	return plug.zoom if plug.zoom > 0 else 1
}

_MAX_VIEW_SIZE :: 16384

// Applied next frame, saved with the instance if the host takes the resize
view_set_zoom :: proc(plug: ^PluginController, zoom: f32) {
	if !(zoom > 0) do return
	plug.pending_zoom = zoom
}

// set before the request, hosts check size constraints inside it
_zoom_apply :: proc(plug: ^PluginController, zoom: f32) -> bool {
	old := view_zoom(plug)
	if !(zoom > 0) || zoom == old do return false
	design := _design_size(plug)
	wf := math.round(f32(design.x) * zoom)
	hf := math.round(f32(design.y) * zoom)
	if !(wf >= 1 && wf <= _MAX_VIEW_SIZE && hf >= 1 && hf <= _MAX_VIEW_SIZE) do return false
	old_bounds := plug.view_bounds
	w, h := i32(wf), i32(hf)
	plug.zoom = zoom
	plug.view_bounds = {0, 0, w, h}
	api := plug.host.host_api
	if api != nil && api.request_resize != nil && !api.request_resize(api.ctx, w, h) {
		plug.zoom = old
		plug.view_bounds = old_bounds
		return false
	}
	plug.design_size = design
	return true
}

_design_size :: proc(plug: ^PluginController) -> [2]i32 {
	z := view_zoom(plug)
	d := plug.design_size
	if i32(math.round(f32(d.x) * z)) == plug.view_bounds.w && i32(math.round(f32(d.y) * z)) == plug.view_bounds.h do return d
	return {i32(math.round(f32(plug.view_bounds.w) / z)), i32(math.round(f32(plug.view_bounds.h) / z))}
}

framework_setup_processor :: proc(plug: ^PluginProcessor) -> rawptr {
	actx := plug.audio_processor
	if actx == nil do return nil
	if plug.host == nil do return nil

	desc := plugin_api().get_plugin_descriptor()
	param_descs := plug.host.param_descs if len(plug.host.param_descs) > 0 else desc.params
	sr := f32(actx.sample_rate)
	alloc := plug.host.session_allocator

	// Allocate smoothers based on param table
	actx.smoothers = make([]dsp.Smoother, len(param_descs), alloc)
	params := plug.host.params
	for p, i in param_descs {
		initial := f32(params.values[i]) if params != nil else f32(p.default_value)
		// smooth_ms can change on reload, so it comes from this DLL
		smooth_ms := desc.params[i].smooth_ms if i < len(desc.params) else p.smooth_ms
		smooth_time: f32
		if .List in p.flags || smooth_ms < 0 {
			smooth_time = 0 // pass-through
		} else if smooth_ms == 0 {
			smooth_time = DEFAULT_SMOOTH_MS
		} else {
			smooth_time = smooth_ms
		}
		dsp.smoother_init(&actx.smoothers[i], initial, smooth_time, sr)
	}

	// Pre-allocate per-call arrays (resliced, not reallocated, each process call)
	actx.change_indices = make([]int, len(param_descs), alloc)
	actx.outputs = make([][]f32, desc.max_channels, alloc)
	actx.inputs = make([][]f32, desc.max_channels, alloc)

	plug.state = nil
	if plugin_api().setup_processor != nil do plug.state = plugin_api().setup_processor(plug)
	return plug.state
}

framework_get_latency_samples :: proc(plug: ^PluginProcessor) -> u32 {
	return plugin_api().get_latency_samples(plug) if plugin_api().get_latency_samples != nil else 0
}

framework_get_tail_samples :: proc(plug: ^PluginProcessor) -> u32 {
	return plugin_api().get_tail_samples(plug) if plugin_api().get_tail_samples != nil else 0
}

framework_reset :: proc(plug: ^PluginProcessor) {
	if plug.state == nil do return
	if plugin_api().reset != nil do plugin_api().reset(plug)
	if plug.audio_processor != nil {
		for &s in plug.audio_processor.smoothers {
			dsp.smoother_reset(&s)
		}
	}
}

// Instance state, saved with projects and presets. Controller thread only
// Not available in setup_controller, read it in state_changed. A missing key means use the default
state_set :: proc(plug: ^PluginController, key: string, bytes: []u8) {
	if strings.has_prefix(key, b.RESERVED_ID_PREFIX) {
		log.errorf("state key %q uses the reserved prefix %q", key, b.RESERVED_ID_PREFIX)
		return
	}
	api := plug.host.host_api
	if api != nil && api.state_set != nil do api.state_set(api.ctx, key, bytes)
}

state_get :: proc(plug: ^PluginController, key: string) -> []u8 {
	api := plug.host.host_api
	if api == nil || api.state_get == nil do return nil
	return api.state_get(api.ctx, key)
}

param_desc :: proc(plug: ^PluginController, param: $P) -> b.ParamDescriptor where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	live: []b.ParamDescriptor
	if api := plugin_api(); api.get_plugin_descriptor != nil do live = api.get_plugin_descriptor().params
	if plug == nil || plug.host == nil || len(plug.host.param_descs) == 0 do return live[idx]
	d := plug.host.param_descs[idx]
	return b.param_desc_merge_hot(d, live[idx]) if int(idx) < len(live) else d
}

param_get :: proc(plug: ^PluginController, param: $P) -> f64 where intrinsics.type_is_enum(P) || P == ParamIndex {
	if plug.host.params == nil do return 0
	return plug.host.params.values[ParamIndex(param)]
}

param_get_normalized :: proc(plug: ^PluginController, param: $P) -> f64 where intrinsics.type_is_enum(P) || P == ParamIndex {
	return b.param_to_normalized(param_get(plug, param), param_desc(plug, param))
}

param_begin_edit :: proc(plug: ^PluginController, param: $P) where intrinsics.type_is_enum(P) || P == ParamIndex {
	api := plug.host.host_api
	if api != nil && api.param_edit_start != nil do api.param_edit_start(api.ctx, i32(param))
}

param_end_edit :: proc(plug: ^PluginController, param: $P) where intrinsics.type_is_enum(P) || P == ParamIndex {
	api := plug.host.host_api
	if api != nil && api.param_edit_end != nil do api.param_edit_end(api.ctx, i32(param))
}

// Wrap with param_begin_edit/param_end_edit so the host sees one gesture
param_set :: proc(plug: ^PluginController, param: $P, value: f64) where intrinsics.type_is_enum(P) || P == ParamIndex {
	param_set_normalized(plug, param, b.param_to_normalized(value, param_desc(plug, param)))
}

// Wrap with param_begin_edit/param_end_edit so the host sees one gesture
param_set_normalized :: proc(plug: ^PluginController, param: $P, norm: f64) where intrinsics.type_is_enum(P) || P == ParamIndex {
	host := plug.host
	if host.params != nil {
		host.params.values[ParamIndex(param)] = b.normalized_to_param(norm, param_desc(plug, param))
	}
	api := host.host_api
	if api != nil && api.param_edit_change != nil do api.param_edit_change(api.ctx, i32(param), norm)
}

// begin, set and end in one go, for clicks and preset recalls
param_commit :: proc(plug: ^PluginController, param: $P, value: f64) where intrinsics.type_is_enum(P) || P == ParamIndex {
	param_begin_edit(plug, param)
	param_set(plug, param, value)
	param_end_edit(plug, param)
}

param_set_display_modulation :: proc(plug: ^PluginController, param: $P, norm_offset: f32) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := int(ParamIndex(param))
	if idx < 0 do return
	if plug.display_mod.allocator.procedure == nil {
		plug.display_mod.allocator = plug.host.session_allocator if plug.host != nil else context.temp_allocator
	}
	if idx >= len(plug.display_mod) do resize(&plug.display_mod, idx + 1)
	plug.display_mod[idx] = norm_offset
}

_param_display_mod :: proc(plug: ^PluginController, idx: ParamIndex) -> f32 {
	i := int(idx)
	if plug == nil || i < 0 || i >= len(plug.display_mod) do return 0
	return plug.display_mod[i]
}

// default_* falls back to min_*, then DEFAULT_VIEW_*. min_*/max_* stay zero
resolve_view_config :: proc(v: ViewConfig) -> (cfg: ViewConfig) {
	cfg = v
	if cfg.default_width == 0 do cfg.default_width = cfg.min_width if cfg.min_width > 0 else DEFAULT_VIEW_WIDTH
	if cfg.default_height == 0 do cfg.default_height = cfg.min_height if cfg.min_height > 0 else DEFAULT_VIEW_HEIGHT
	if cfg.zoom_levels[0] == 0 do cfg.zoom_levels = {0 = 1, 1 = 1.25, 2 = 1.5, 3 = 2}
	return
}

zoom_view_config :: proc(cfg: ViewConfig, zoom: f32) -> ViewConfig {
	z := cfg
	z.default_width = i32(math.round(f32(cfg.default_width) * zoom))
	z.default_height = i32(math.round(f32(cfg.default_height) * zoom))
	z.min_width = i32(math.round(f32(cfg.min_width) * zoom))
	z.min_height = i32(math.round(f32(cfg.min_height) * zoom))
	z.max_width = i32(math.round(f32(cfg.max_width) * zoom))
	z.max_height = i32(math.round(f32(cfg.max_height) * zoom))
	return z
}

// Lifecycle (not hot loaded)

plugin_init_processor :: proc(plugin: ^PluginProcessor, param_count: int = -1, alloc := context.allocator) {
	count := param_count
	if count < 0 {
		count = len(plugin_api().get_plugin_descriptor().params)
	}
	if plugin.audio_processor == nil {
		plugin.audio_processor = new(AudioProcessContext, alloc)
	}
	if plugin.audio_processor.param_changes == nil {
		plugin.audio_processor.param_changes = make([][]ParameterChange, count, alloc)
	}
}

plugin_destroy_processor :: proc(plugin: ^PluginProcessor, alloc := context.allocator) {
	if plugin.audio_processor == nil do return
	delete(plugin.audio_processor.param_changes, alloc)
	free(plugin.audio_processor, alloc)
	plugin.audio_processor = nil
}


// Processing

DEFAULT_SMOOTH_MS :: f32(5.0)
NO_SMOOTHING :: f32(-1)

// Utilities

// Splits a process block at note event boundaries
BlockIterator :: struct {
	events: []b.Event,
	total_samples: int,
	pos: int,
	event_idx: int,
}

BlockInfo :: struct {
	events: []b.Event,
	sample_offset: int,
	sample_count: int,
}

make_block_iterator :: proc(events: []b.Event, total_samples: int) -> BlockIterator {
	return {events = events, total_samples = total_samples}
}

next_block :: proc(it: ^BlockIterator) -> (BlockInfo, bool) {
	if it.pos >= it.total_samples do return {}, false

	// Collect events at current position
	sub_event_start := it.event_idx
	for it.event_idx < len(it.events) && int(it.events[it.event_idx].sample_offset) <= it.pos {
		it.event_idx += 1
	}

	// Next split point
	block_end := it.total_samples
	if it.event_idx < len(it.events) {
		block_end = int(it.events[it.event_idx].sample_offset)
	}

	sample_count := block_end - it.pos
	if sample_count <= 0 do return {}, false

	info := BlockInfo {
		events = it.events[sub_event_start:it.event_idx],
		sample_offset = it.pos,
		sample_count = sample_count,
	}
	it.pos = block_end
	return info, true
}

// Smoother utilities

// Applies parameter changes up to sample without advancing smoothed ramps.
// Unsmoothed params (coeff == 0) snap immediately.
apply_param_changes :: proc(actx: ^AudioProcessContext, sample: int) {
	for p in 0 ..< len(actx.smoothers) {
		changes := actx.param_changes[p]
		for actx.change_indices[p] < len(changes) && changes[actx.change_indices[p]].sample_offset <= i32(sample) {
			dsp.smoother_set_target(&actx.smoothers[p], f32(changes[actx.change_indices[p]].value))
			actx.change_indices[p] += 1
		}
		if actx.smoothers[p].coeff == 0 {
			actx.smoothers[p].current = actx.smoothers[p].target
		}
	}
}

advance_smoothers :: proc(actx: ^AudioProcessContext, sample: int) {
	apply_param_changes(actx, sample)
	for &s in actx.smoothers {
		if s.current == s.target do continue
		dsp.smoother_next(&s)
		if dsp.smoother_is_settled(&s) {
			s.current = s.target
		}
	}
}

// Applies all parameter changes up to end_sample and steps smoothers once (for block-rate consumers)
advance_smoothers_to :: proc(actx: ^AudioProcessContext, end_sample: int) {
	advance_smoothers(actx, end_sample)
}

smoothed_read :: proc(actx: ^AudioProcessContext, param: $P) -> f32 where intrinsics.type_is_enum(P) {
	return actx.smoothers[int(param)].current
}

// Wet/dry utilities

capture_dry :: proc(inputs: [][]f32, num_samples: int, alloc: mem.Allocator) -> [][]f32 {
	dry := make([][]f32, len(inputs), alloc)
	for c in 0 ..< len(inputs) {
		dry[c] = make([]f32, num_samples, alloc)
		copy(dry[c], inputs[c][:num_samples])
	}
	return dry
}

apply_wet_dry :: proc(outputs: [][]f32, dry: [][]f32, mix: f32, num_samples: int) {
	for c in 0 ..< len(outputs) {
		for s in 0 ..< num_samples {
			outputs[c][s] = dry[c][s] * (1 - mix) + outputs[c][s] * mix
		}
	}
}

@test
test_param_table_follows_enum_order :: proc(t: ^testing.T) {
	TestParam :: enum { First, Second }
	// rows out of order on purpose
	table := [TestParam]b.ParamDescriptor {
		.Second = {name = "second"},
		.First = {name = "first"},
	}
	params := param_table(&table)
	testing.expect_value(t, len(params), 2)
	testing.expect_value(t, params[TestParam.First].name, "first")
	testing.expect_value(t, params[TestParam.Second].name, "second")
}

@(test)
test_zoom_resizes_from_design_size :: proc(t: ^testing.T) {
	host: b.HostContext
	plug := PluginController{host = &host, view_bounds = {0, 0, 800, 600}}
	_zoom_apply(&plug, 1.5)
	testing.expect_value(t, plug.view_bounds, RectI32{0, 0, 1200, 900})
	_zoom_apply(&plug, 1.25)
	testing.expect_value(t, plug.view_bounds, RectI32{0, 0, 1000, 750})
	testing.expect_value(t, view_zoom(&plug), 1.25)
	testing.expect(t, !_zoom_apply(&plug, math.nan_f32()) && !_zoom_apply(&plug, math.inf_f32(1)) && !_zoom_apply(&plug, 1e30) && !_zoom_apply(&plug, 1e-30), "invalid zooms rejected")
	testing.expect_value(t, plug.view_bounds, RectI32{0, 0, 1000, 750})

	odd := PluginController{host = &host, view_bounds = {0, 0, 801, 601}}
	for z in ([?]f32{1.5, 1.25, 1}) do _zoom_apply(&odd, z)
	testing.expect_value(t, odd.view_bounds, RectI32{0, 0, 801, 601})
	_zoom_apply(&odd, 1.5)
	odd.view_bounds = {0, 0, 1500, 900}
	_zoom_apply(&odd, 1)
	testing.expect_value(t, odd.view_bounds, RectI32{0, 0, 1000, 600})
}

@(test)
test_image_slots_grow_and_survive_reload :: proc(t: ^testing.T) {
	png := [?]u8{0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0xf0, 0x1f, 0x00, 0x05, 0x00, 0x01, 0xff, 0x89, 0x99, 0x3d, 0x1d, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82}
	host := b.HostContext{frame_allocator = context.temp_allocator, session_allocator = context.temp_allocator}
	draw := DrawContext{images = make([dynamic]Image, context.temp_allocator)}
	plug := PluginController{host = &host, draw = &draw}
	defer delete(plug.image_textures)
	defer free_all(context.temp_allocator)

	for i in 0 ..< 40 do testing.expect(t, image_load_png(&plug, fmt.tprint(i), png[:]) != 0)
	testing.expect_value(t, len(plug.image_textures), 40)

	draw = {images = make([dynamic]Image, context.temp_allocator)}
	kept := image_load_png(&plug, "39", png[:])
	testing.expect_value(t, draw.images[kept - 1].slot, 39)
	_sweep_image_textures(&plug)
	testing.expect_value(t, plug.image_textures[0].key, 0)
	added := image_load_png(&plug, "new", png[:])
	testing.expect_value(t, draw.images[added - 1].slot, 0)
	testing.expect_value(t, len(plug.image_textures), 40)
}
