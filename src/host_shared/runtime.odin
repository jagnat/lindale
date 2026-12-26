package host_shared

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import vm "core:mem/virtual"
import "core:testing"
import "core:time"

import "../bridge"
import plat "../platform_specific"
import "../sdk"

// windows timers fire every ~15.6ms, so asking for 16 often waits two ticks
MS_PER_FRAME :: 15
// under the timer period so an early tick still draws
MIN_TICK_MS :: 12
PEER_SLOTS :: 2

// Processor session state read by the controller during draw
// A reload rebuilds the slot not being read, and a reader on a different DLL generation gets nil
@(private="file")
PeerState :: struct {
	published: int, // slot index + 1, 0 = unpublished
	slot_state: [PEER_SLOTS]rawptr,
	slot_dll_gen: [PEER_SLOTS]u64,
}

@(private="file")
peer_state_get :: proc(proc_rt: ^ProcessorRuntime, ctrl_gen: u64) -> rawptr {
	if proc_rt == nil do return nil
	ps := &proc_rt.peer_state
	pub := intrinsics.atomic_load_explicit(&ps.published, .Acquire)
	if pub == 0 do return nil
	slot := pub - 1
	if ps.slot_dll_gen[slot] != ctrl_gen do return nil
	return ps.slot_state[slot]
}

// Shared processor lifecycle and hot-reload state used by all host layers
ProcessorRuntime :: struct {
	plugin: sdk.PluginProcessor,
	host_ctx: bridge.HostContext,
	params: ParamTable,
	param_values: bridge.ParamValues,
	max_channels: int,
	alloc: mem.Allocator,

	frame_temp: runtime.Default_Temp_Allocator,
	session_arenas: [PEER_SLOTS]vm.Arena,
	peer_state: PeerState,
	active_slot: int,
	last_generation: u64,
	latency_samples: u32,
	tail_samples: u32,
}

processor_runtime_init :: proc(
	rt: ^ProcessorRuntime,
	mod: HotModule,
	framework_params: []bridge.ParamDescriptor,
	alloc := context.allocator,
) -> bool {
	rt.alloc = alloc
	desc := mod.api.get_plugin_descriptor()
	rt.max_channels = desc.max_channels

	params_ok := param_table_init(&rt.params, desc.params, framework_params, alloc)
	if !params_ok do return false

	rt.param_values.values = make([]f64, len(rt.params.descs), alloc)
	for d, i in rt.params.descs {
		rt.param_values.values[i] = d.default_value
	}

	rt.host_ctx.persistent_allocator = alloc
	runtime.default_temp_allocator_init(&rt.frame_temp, 1024 * 1024, alloc)
	rt.host_ctx.frame_allocator = runtime.default_temp_allocator(&rt.frame_temp)

	for &arena in rt.session_arenas {
		err := vm.arena_init_growing(&arena)
		assert(err == .None)
	}
	rt.host_ctx.session_allocator = vm.arena_allocator(&rt.session_arenas[0])
	rt.host_ctx.params = &rt.param_values
	rt.host_ctx.param_descs = rt.params.descs[:rt.params.plugin_count]
	rt.host_ctx.generation = mod.generation

	rt.last_generation = mod.generation
	rt.plugin.host = &rt.host_ctx
	sdk.plugin_init_processor(&rt.plugin, rt.params.plugin_count, alloc)
	return true
}

processor_runtime_destroy :: proc(rt: ^ProcessorRuntime) {
	intrinsics.atomic_store_explicit(&rt.peer_state.published, 0, .Release)
	sdk.plugin_destroy_processor(&rt.plugin, rt.alloc)
	runtime.default_temp_allocator_destroy(&rt.frame_temp)
	for &arena in rt.session_arenas {
		vm.arena_destroy(&arena)
	}
	delete(rt.param_values.values, rt.alloc)
	param_table_destroy(&rt.params, rt.alloc)
}

// Must not run twice within one draw, which would free the slot it reads
@(private="file")
processor_runtime_publish_setup :: proc(rt: ^ProcessorRuntime, mod: HotModule) {
	published := intrinsics.atomic_load_explicit(&rt.peer_state.published, .Relaxed) != 0
	next := (1 - rt.active_slot) if published else 0

	vm.arena_free_all(&rt.session_arenas[next])
	rt.host_ctx.session_allocator = vm.arena_allocator(&rt.session_arenas[next])
	rt.host_ctx.generation = mod.generation
	state := mod.api.setup_processor(&rt.plugin)
	free_all(rt.host_ctx.frame_allocator)

	rt.peer_state.slot_state[next] = state
	rt.peer_state.slot_dll_gen[next] = mod.generation
	intrinsics.atomic_store_explicit(&rt.peer_state.published, next + 1, .Release)

	rt.active_slot = next
	rt.last_generation = mod.generation
}

@(private="file")
processor_runtime_cache_queries :: proc(rt: ^ProcessorRuntime, mod: HotModule) {
	intrinsics.atomic_store_explicit(&rt.latency_samples, mod.api.get_latency_samples(&rt.plugin), .Relaxed)
	intrinsics.atomic_store_explicit(&rt.tail_samples, mod.api.get_tail_samples(&rt.plugin), .Relaxed)
}

processor_runtime_setup :: proc(rt: ^ProcessorRuntime, sample_rate: f64, max_block_size: i32) {
	rt.plugin.audio_processor.sample_rate = sample_rate
	rt.plugin.audio_processor.max_block_size = max_block_size
	mod := hotload_current()
	processor_runtime_publish_setup(rt, mod)
	processor_runtime_cache_queries(rt, mod)
}

// Returned module is only valid for this block
processor_runtime_begin_block :: proc(rt: ^ProcessorRuntime) -> HotModule {
	mod := hotload_current()
	if mod.generation != rt.last_generation || intrinsics.atomic_load_explicit(&rt.peer_state.published, .Relaxed) == 0 {
		processor_runtime_publish_setup(rt, mod)
	}
	processor_runtime_cache_queries(rt, mod)

	actx := rt.plugin.audio_processor
	for i in 0 ..< len(actx.param_changes) {
		actx.param_changes[i] = nil
	}
	for i in 0 ..< len(actx.change_indices) {
		actx.change_indices[i] = 0
	}
	return mod
}

// Skipped while a reload is pending since setup rebuilds plug.state
processor_runtime_reset :: proc(rt: ^ProcessorRuntime) {
	mod := hotload_current()
	if mod.generation == rt.last_generation && mod.api.reset != nil {
		mod.api.reset(&rt.plugin)
	}
}

processor_runtime_latency_samples :: proc(rt: ^ProcessorRuntime) -> u32 {
	return intrinsics.atomic_load_explicit(&rt.latency_samples, .Relaxed)
}

processor_runtime_tail_samples :: proc(rt: ^ProcessorRuntime) -> u32 {
	return intrinsics.atomic_load_explicit(&rt.tail_samples, .Relaxed)
}

processor_runtime_end_block :: proc(rt: ^ProcessorRuntime) {
	when ODIN_DEBUG do assert(rt.frame_temp.arena.curr_block.prev == nil, "audio frame allocator overflowed to the heap")
	free_all(rt.host_ctx.frame_allocator)
}

// Shared controller lifecycle, renderer wiring, and frame loop
ControllerRuntime :: struct {
	plugin: sdk.PluginController,
	peer: ^ProcessorRuntime,
	host_ctx: bridge.HostContext,
	platform_api: bridge.PlatformApi,
	params: ParamTable,
	param_values: bridge.ParamValues,
	view_config: sdk.ViewConfig,
	renderer: bridge.Renderer,
	dialogs: ^plat.FileDialogInbox,
	alloc: mem.Allocator,

	frame_temp: runtime.Default_Temp_Allocator,
	session_arena: vm.Arena,
	last_generation: u64,
	in_frame: bool, // a resize can repaint from inside a frame
	input_seen: int, // events the last frame left queued
}

controller_runtime_set_peer :: proc(rt: ^ControllerRuntime, proc_rt: ^ProcessorRuntime) {
	rt.peer = proc_rt
	rt.plugin.processor_peer = &proc_rt.plugin if proc_rt != nil else nil
	rt.plugin.peer_state = nil
}

controller_runtime_init :: proc(
	rt: ^ControllerRuntime,
	mod: HotModule,
	framework_params: []bridge.ParamDescriptor,
	host_api: ^bridge.HostApi,
	alloc := context.allocator,
) -> bool {
	rt.alloc = alloc
	desc := mod.api.get_plugin_descriptor()

	params_ok := param_table_init(&rt.params, desc.params, framework_params, alloc)
	if !params_ok do return false

	rt.param_values.values = make([]f64, len(rt.params.descs), alloc)
	for d, i in rt.params.descs {
		rt.param_values.values[i] = d.default_value
	}

	rt.dialogs = plat.file_dialog_inbox_create()
	rt.host_ctx.persistent_allocator = alloc
	runtime.default_temp_allocator_init(&rt.frame_temp, 4 * 1024 * 1024, alloc)
	rt.host_ctx.frame_allocator = runtime.default_temp_allocator(&rt.frame_temp)

	sess_err := vm.arena_init_growing(&rt.session_arena)
	assert(sess_err == .None)
	rt.host_ctx.session_allocator = vm.arena_allocator(&rt.session_arena)
	rt.host_ctx.params = &rt.param_values
	rt.host_ctx.param_descs = rt.params.descs[:rt.params.plugin_count]
	rt.host_ctx.host_api = host_api
	rt.host_ctx.generation = mod.generation

	rt.plugin.host = &rt.host_ctx
	rt.plugin.image_textures = make([dynamic]sdk.ImageTexture, alloc)
	rt.view_config = sdk.resolve_view_config(desc.view)
	rt.plugin.view_bounds = {0, 0, rt.view_config.default_width, rt.view_config.default_height}

	rt.last_generation = mod.generation
	mod.api.setup_controller(&rt.plugin)
	free_all(rt.host_ctx.frame_allocator)
	return true
}

// Returned module is only valid for this call
controller_runtime_sync :: proc(rt: ^ControllerRuntime, has_state: bool) -> HotModule {
	mod := hotload_current()
	if mod.generation != rt.last_generation {
		rt.host_ctx.generation = mod.generation
		rt.last_generation = mod.generation
		vm.arena_free_all(&rt.session_arena)
		mod.api.setup_controller(&rt.plugin)
		if has_state do mod.api.state_changed(&rt.plugin)
		free_all(rt.host_ctx.frame_allocator)
	}
	return mod
}

controller_runtime_destroy :: proc(rt: ^ControllerRuntime) {
	plat.file_dialog_inbox_destroy(rt.dialogs)
	runtime.default_temp_allocator_destroy(&rt.frame_temp)
	vm.arena_destroy(&rt.session_arena)
	delete(rt.plugin.image_textures)
	delete(rt.param_values.values, rt.alloc)
	param_table_destroy(&rt.params, rt.alloc)
}

controller_runtime_attach_view :: proc(
	rt: ^ControllerRuntime,
	parent: rawptr,
	repaint_cb: proc "c" (data: rawptr, force: bool),
	repaint_data: rawptr,
	has_state: bool,
) -> bool {
	mod := controller_runtime_sync(rt, has_state)
	bounds := rt.plugin.view_bounds
	rt.renderer = plat.renderer_create(parent, bounds.w, bounds.h, rt.dialogs)
	if rt.renderer == nil do return false

	rt.platform_api = bridge.PlatformApi {
		create_texture    = plat.renderer_create_texture,
		destroy_texture   = plat.renderer_destroy_texture,
		upload_texture    = plat.renderer_upload_texture,
		get_white_texture = plat.renderer_get_white_texture,
		get_size          = plat.renderer_get_size,
		begin_frame       = plat.renderer_begin_frame,
		end_frame         = plat.renderer_end_frame,
		upload_instances  = plat.renderer_upload_instances,
		begin_pass        = plat.renderer_begin_pass,
		end_pass          = plat.renderer_end_pass,
		draw               = plat.renderer_draw,
		set_keyboard_focus = plat.renderer_set_keyboard_focus,
		set_cursor         = plat.renderer_set_cursor,
		clipboard_get      = plat.renderer_clipboard_get,
		clipboard_set      = plat.renderer_clipboard_set,
		file_dialog_open   = plat.renderer_file_dialog_open,
		file_dialog_poll   = plat.renderer_file_dialog_poll,
		file_dialog_active = plat.renderer_file_dialog_active,
		file_drop_poll     = plat.renderer_file_drop_poll,
		file_drop_hover    = plat.renderer_file_drop_hover,
		file_drop_accept   = plat.renderer_file_drop_accept,
	}
	rt.host_ctx.platform = &rt.platform_api
	rt.host_ctx.renderer = rt.renderer
	plat.renderer_set_input(rt.renderer, &rt.plugin.input)
	plat.renderer_set_repaint_callback(rt.renderer, repaint_cb, repaint_data)
	rt.host_ctx.font_atlas = plat.renderer_create_texture(rt.renderer, sdk.FONT_ATLAS_SIZE, sdk.FONT_ATLAS_SIZE, .R8)

	mod.api.view_attached(&rt.plugin)
	return true
}

controller_runtime_detach_view :: proc(rt: ^ControllerRuntime) {
	if rt.renderer == nil do return
	// a session rebuilt by a reload never saw view_attached
	mod := hotload_current()
	if mod.generation == rt.last_generation do mod.api.view_removed(&rt.plugin)
	plat.renderer_destroy(rt.renderer)
	rt.renderer = nil
	rt.host_ctx.renderer = nil
	rt.host_ctx.font_atlas = bridge.INVALID_TEXTURE
}

// Publish seconds since the previous draw, and clamp to throw away frames if we stall
update_frame_dt :: proc(plug: ^sdk.PluginController) {
	now := time.tick_now()
	if plug.last_draw_time != (time.Tick{}) {
		dt := f32(time.duration_seconds(time.tick_diff(plug.last_draw_time, now)))
		plug.frame_dt = clamp(dt, 0, 0.1)
	} else {
		plug.frame_dt = f32(MS_PER_FRAME) / 1000
	}
	plug.last_draw_time = now
}

// Runs one controller frame
// Polls input/resize, checks hot-reload, updates dt, draws, resets frame arena
controller_runtime_frame :: proc(rt: ^ControllerRuntime, has_state: bool) {
	if rt.renderer == nil || rt.in_frame do return
	rt.in_frame = true
	defer rt.in_frame = false

	plat.renderer_poll(rt.renderer)

	mod := controller_runtime_sync(rt, has_state)

	size := plat.renderer_get_size(rt.renderer)
	vb := rt.plugin.view_bounds
	if size.logical_width > 0 && size.logical_height > 0 && (size.logical_width != vb.w || size.logical_height != vb.h) {
		mod.api.view_resized(&rt.plugin, {0, 0, size.logical_width, size.logical_height})
	}

	update_frame_dt(&rt.plugin)
	rt.plugin.peer_state = peer_state_get(rt.peer, rt.host_ctx.generation)
	mod.api.draw(&rt.plugin)
	rt.plugin.peer_state = nil
	free_all(rt.host_ctx.frame_allocator)
	rt.input_seen = rt.plugin.input.count
}

controller_runtime_tick :: proc(rt: ^ControllerRuntime, has_state: bool) {
	if time.tick_since(rt.plugin.last_draw_time) < MIN_TICK_MS * time.Millisecond do return
	controller_runtime_frame(rt, has_state)
}

_has_click_or_key :: proc(q: ^bridge.InputQueue, seen: int) -> bool {
	for i in seen ..< q.count {
		#partial switch _ in q.events[(q.head + i) % len(q.events)] {
		case bridge.MouseMoveEvent, bridge.MouseWheelEvent:
		case: return true
		}
	}
	return false
}

// Clicks and keys draw right away, moves and wheel at most once per frame interval
controller_runtime_input :: proc(rt: ^ControllerRuntime, has_state: bool) {
	if rt.renderer == nil || rt.in_frame do return
	if time.tick_since(rt.plugin.last_draw_time) < MS_PER_FRAME * time.Millisecond {
		plat.renderer_poll(rt.renderer)
		if !_has_click_or_key(&rt.plugin.input, rt.input_seen) do return
	}
	controller_runtime_frame(rt, has_state)
}

// Tests

@(test)
test_has_click_or_key :: proc(t: ^testing.T) {
	q: bridge.InputQueue
	q.head = len(q.events) - 1
	testing.expect(t, !_has_click_or_key(&q, 0))
	bridge.input_push(&q, bridge.MouseMoveEvent{})
	bridge.input_push(&q, bridge.MouseWheelEvent{})
	testing.expect(t, !_has_click_or_key(&q, 0))
	bridge.input_push(&q, bridge.MouseButtonEvent{down = true})
	bridge.input_push(&q, bridge.MouseMoveEvent{})
	testing.expect(t, _has_click_or_key(&q, 0))
	testing.expect(t, !_has_click_or_key(&q, 3), "already offered to a frame")
	bridge.input_push(&q, bridge.KeyEvent{key = .A, down = true})
	testing.expect(t, _has_click_or_key(&q, 4))
}

@(test)
test_peer_state_reloads :: proc(t: ^testing.T) {
	TestState :: struct {
		magic: u64,
		generation: u64,
	}

	test_get_desc :: proc() -> sdk.PluginDescriptor {
		return {plugin_type = .Effect, max_channels = 2}
	}
	test_setup_proc :: proc(plug: ^sdk.PluginProcessor) -> rawptr {
		s := new(TestState, plug.host.session_allocator)
		s.magic = 0xCAFEBABE12345678
		s.generation = plug.host.generation
		return s
	}
	test_samples :: proc(plug: ^sdk.PluginProcessor) -> u32 {
		return 0
	}

	api := sdk.PluginApi {
		get_plugin_descriptor = test_get_desc,
		setup_processor = test_setup_proc,
		get_latency_samples = test_samples,
		get_tail_samples = test_samples,
	}

	rt: ProcessorRuntime
	ok := processor_runtime_init(&rt, {api = api, generation = 1}, nil)
	testing.expect(t, ok)
	defer processor_runtime_destroy(&rt)

	testing.expect(t, peer_state_get(&rt, 1) == nil)
	processor_runtime_publish_setup(&rt, {api = api, generation = 1})

	ctrl := sdk.PluginController{peer_state = peer_state_get(&rt, 1)}
	ps := sdk.peer_state(&ctrl, TestState)
	testing.expect(t, ps != nil && ps.generation == 1)

	// one publish leaves the slot being read intact
	processor_runtime_publish_setup(&rt, {api = api, generation = 2})
	testing.expect_value(t, ps.magic, u64(0xCAFEBABE12345678))
	testing.expect_value(t, ps.generation, u64(1))

	testing.expect(t, peer_state_get(&rt, 1) == nil)
	ctrl.peer_state = peer_state_get(&rt, 2)
	ps2 := sdk.peer_state(&ctrl, TestState)
	testing.expect(t, ps2 != nil && ps2.generation == 2)
}
