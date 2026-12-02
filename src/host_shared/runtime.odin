package host_shared

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import vm "core:mem/virtual"
import "core:testing"
import "core:thread"
import "core:time"

import "../bridge"
import plat "../platform_specific"
import "../sdk"

MS_PER_FRAME :: 16
PEER_SLOTS :: 2

// Lock-free double-buffered state handoff from processor to controller
// Prevents UAF or ABI mismatches when controller and processor reload at different times
@(private="file")
PeerState :: struct {
	published: u64, // (epoch << 1) | slot_idx, 0 = unpublished
	slot_state: [PEER_SLOTS]rawptr,
	slot_dll_gen: [PEER_SLOTS]u64,
	slot_epoch: [PEER_SLOTS]u64,
	slot_readers: [PEER_SLOTS]i32,
}

@(private="file")
PeerStateGuard :: struct {
	peer: ^PeerState,
	slot: int,
}

@(private="file")
peer_state_pin :: proc(proc_rt: ^ProcessorRuntime, ctrl_gen: u64) -> (ptr: rawptr, guard: PeerStateGuard) {
	if proc_rt == nil do return nil, {}
	ps := &proc_rt.peer_state

	pub := intrinsics.atomic_load_explicit(&ps.published, .Acquire)
	epoch := pub >> 1
	if epoch == 0 do return nil, {}
	slot := int(pub & 1)

	intrinsics.atomic_add_explicit(&ps.slot_readers[slot], 1, .Seq_Cst)
	if intrinsics.atomic_load_explicit(&ps.slot_epoch[slot], .Seq_Cst) != epoch {
		intrinsics.atomic_sub_explicit(&ps.slot_readers[slot], 1, .Release)
		return nil, {}
	}
	if ps.slot_dll_gen[slot] != ctrl_gen {
		intrinsics.atomic_sub_explicit(&ps.slot_readers[slot], 1, .Release)
		return nil, {}
	}
	state_ptr := ps.slot_state[slot]
	if state_ptr == nil {
		intrinsics.atomic_sub_explicit(&ps.slot_readers[slot], 1, .Release)
		return nil, {}
	}
	return state_ptr, PeerStateGuard{peer = ps, slot = slot}
}

@(private="file")
peer_state_unpin :: proc(guard: PeerStateGuard) {
	if guard.peer == nil do return
	intrinsics.atomic_sub_explicit(&guard.peer.slot_readers[guard.slot], 1, .Release)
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
	state_epoch: u64,
	active_mod: HotModule,
	last_generation: u64,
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

	rt.active_mod = mod
	rt.last_generation = mod.generation
	rt.plugin.host = &rt.host_ctx
	sdk.plugin_init_processor(&rt.plugin, rt.params.plugin_count, alloc)
	return true
}

processor_runtime_destroy :: proc(rt: ^ProcessorRuntime) {
	intrinsics.atomic_store_explicit(&rt.peer_state.published, 0, .Release)
	for i in 0 ..< PEER_SLOTS {
		intrinsics.atomic_store_explicit(&rt.peer_state.slot_epoch[i], 0, .Seq_Cst)
		for intrinsics.atomic_load_explicit(&rt.peer_state.slot_readers[i], .Seq_Cst) != 0 {
			thread.yield()
		}
	}

	sdk.plugin_destroy_processor(&rt.plugin, rt.alloc)
	runtime.default_temp_allocator_destroy(&rt.frame_temp)
	for &arena in rt.session_arenas {
		vm.arena_destroy(&arena)
	}
	delete(rt.param_values.values, rt.alloc)
	param_table_destroy(&rt.params, rt.alloc)
}

// Publishes a fresh processor session into the inactive arena slot.
// When wait_for_reader is false (audio thread, don't block), returns false if UI has pinned inactive slot.
processor_runtime_publish_setup :: proc(rt: ^ProcessorRuntime, mod: HotModule, wait_for_reader: bool) -> bool {
	next := 0 if rt.state_epoch == 0 else (1 - rt.active_slot)

	intrinsics.atomic_store_explicit(&rt.peer_state.slot_epoch[next], 0, .Seq_Cst)
	if wait_for_reader {
		for intrinsics.atomic_load_explicit(&rt.peer_state.slot_readers[next], .Seq_Cst) != 0 {
			thread.yield()
		}
	} else if intrinsics.atomic_load_explicit(&rt.peer_state.slot_readers[next], .Seq_Cst) != 0 {
		return false
	}

	vm.arena_free_all(&rt.session_arenas[next])
	rt.host_ctx.session_allocator = vm.arena_allocator(&rt.session_arenas[next])
	rt.host_ctx.generation = mod.generation
	state := mod.api.setup_processor(&rt.plugin)

	epoch := rt.state_epoch + 1
	rt.peer_state.slot_state[next] = state
	rt.peer_state.slot_dll_gen[next] = mod.generation
	intrinsics.atomic_store_explicit(&rt.peer_state.slot_epoch[next], epoch, .Release)
	intrinsics.atomic_store_explicit(&rt.peer_state.published, (epoch << 1) | u64(next), .Release)

	rt.active_slot = next
	rt.state_epoch = epoch
	rt.active_mod = mod
	rt.last_generation = mod.generation
	return true
}

processor_runtime_setup :: proc(rt: ^ProcessorRuntime, sample_rate: f64, max_block_size: i32) {
	rt.plugin.audio_processor.sample_rate = sample_rate
	rt.plugin.audio_processor.max_block_size = max_block_size
	processor_runtime_publish_setup(rt, hotload_current(), true)
}

// Snapshots the hot module, reloads into the inactive arena if needed, and clears per-block state.
processor_runtime_begin_block :: proc(rt: ^ProcessorRuntime) -> HotModule {
	mod := hotload_current()
	if mod.generation != rt.last_generation || rt.state_epoch == 0 {
		processor_runtime_publish_setup(rt, mod, false)
	}

	actx := rt.plugin.audio_processor
	for i in 0 ..< len(actx.param_changes) {
		actx.param_changes[i] = nil
	}
	for i in 0 ..< len(actx.change_indices) {
		actx.change_indices[i] = 0
	}
	return rt.active_mod
}

processor_runtime_end_block :: proc(rt: ^ProcessorRuntime) {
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
	alloc: mem.Allocator,

	frame_temp: runtime.Default_Temp_Allocator,
	session_arena: vm.Arena,
	active_mod: HotModule,
	last_generation: u64,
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
	rt.view_config = sdk.resolve_view_config(desc.view)
	rt.plugin.view_bounds = {0, 0, rt.view_config.default_width, rt.view_config.default_height}

	rt.active_mod = mod
	rt.last_generation = mod.generation
	mod.api.setup_controller(&rt.plugin)
	return true
}

controller_runtime_destroy :: proc(rt: ^ControllerRuntime) {
	runtime.default_temp_allocator_destroy(&rt.frame_temp)
	vm.arena_destroy(&rt.session_arena)
	delete(rt.param_values.values, rt.alloc)
	param_table_destroy(&rt.params, rt.alloc)
}

controller_runtime_attach_view :: proc(
	rt: ^ControllerRuntime,
	parent: rawptr,
	repaint_cb: proc "c" (rawptr),
	repaint_data: rawptr,
) -> bool {
	bounds := rt.plugin.view_bounds
	rt.renderer = plat.renderer_create(parent, bounds.w, bounds.h)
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
		draw              = plat.renderer_draw,
	}
	rt.host_ctx.platform = &rt.platform_api
	rt.host_ctx.renderer = rt.renderer
	plat.renderer_set_mouse_state(rt.renderer, &rt.plugin.mouse)
	plat.renderer_set_repaint_callback(rt.renderer, repaint_cb, repaint_data)
	rt.host_ctx.font_atlas = plat.renderer_create_texture(rt.renderer, sdk.FONT_ATLAS_SIZE, sdk.FONT_ATLAS_SIZE, .R8)

	rt.active_mod.api.view_attached(&rt.plugin)
	return true
}

controller_runtime_detach_view :: proc(rt: ^ControllerRuntime) {
	if rt.renderer == nil do return
	rt.active_mod.api.view_removed(&rt.plugin)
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
	if rt.renderer == nil do return

	plat.renderer_poll(rt.renderer)

	mod := hotload_current()
	if mod.generation != rt.last_generation {
		rt.host_ctx.generation = mod.generation
		rt.last_generation = mod.generation
		rt.active_mod = mod
		vm.arena_free_all(&rt.session_arena)
		mod.api.setup_controller(&rt.plugin)
		if has_state do mod.api.state_changed(&rt.plugin)
	}

	size := plat.renderer_get_size(rt.renderer)
	vb := rt.plugin.view_bounds
	if size.logical_width > 0 && size.logical_height > 0 && (size.logical_width != vb.w || size.logical_height != vb.h) {
		rt.active_mod.api.view_resized(&rt.plugin, {0, 0, size.logical_width, size.logical_height})
	}

	update_frame_dt(&rt.plugin)
	peer_ptr, peer_guard := peer_state_pin(rt.peer, rt.host_ctx.generation)
	rt.plugin.peer_state = peer_ptr
	rt.active_mod.api.draw(&rt.plugin)
	rt.plugin.peer_state = nil
	peer_state_unpin(peer_guard)
	free_all(rt.host_ctx.frame_allocator)
}

// Tests

@(test)
test_peer_state_concurrent_reloads :: proc(t: ^testing.T) {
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

	api := sdk.PluginApi {
		get_plugin_descriptor = test_get_desc,
		setup_processor = test_setup_proc,
	}

	rt: ProcessorRuntime
	ok := processor_runtime_init(&rt, {api = api, generation = 1}, nil)
	testing.expect(t, ok)
	defer processor_runtime_destroy(&rt)

	// Initial publish at generation 1
	testing.expect(t, processor_runtime_publish_setup(&rt, {api = api, generation = 1}, true))

	// Matching generation pins cleanly and is readable via sdk.peer_state
	ptr, guard := peer_state_pin(&rt, 1)
	ctrl := sdk.PluginController{peer_state = ptr}
	ps := sdk.peer_state(&ctrl, TestState)
	testing.expect(t, ps != nil)
	if ps != nil {
		testing.expect_value(t, ps.magic, u64(0xCAFEBABE12345678))
		testing.expect_value(t, ps.generation, u64(1))
	}

	// While slot 0 is pinned, a reload to slot 1 succeeds, but a second reload back to slot 0 defers cleanly
	testing.expect(t, processor_runtime_publish_setup(&rt, {api = api, generation = 2}, false))
	testing.expect(t, !processor_runtime_publish_setup(&rt, {api = api, generation = 3}, false))
	// Pinned memory in slot 0 is still intact
	testing.expect_value(t, ps.magic, u64(0xCAFEBABE12345678))
	testing.expect_value(t, ps.generation, u64(1))
	peer_state_unpin(guard)

	// Once released, reload to generation 3 into slot 0 succeeds
	testing.expect(t, processor_runtime_publish_setup(&rt, {api = api, generation = 3}, false))

	// Controller still on generation 1 refuses to expose generation 3 state
	ptr_mismatch, g_mismatch := peer_state_pin(&rt, 1)
	testing.expect(t, ptr_mismatch == nil)
	peer_state_unpin(g_mismatch)

	// Controller updated to generation 3 pins cleanly
	ptr3, g3 := peer_state_pin(&rt, 3)
	ctrl.peer_state = ptr3
	ps3 := sdk.peer_state(&ctrl, TestState)
	testing.expect(t, ps3 != nil && ps3.generation == 3)
	peer_state_unpin(g3)

	// Concurrent stress test: reader thread pins/reads while writer rapidly republishes same generation
	Shared :: struct {
		rt: ^ProcessorRuntime,
		api: sdk.PluginApi,
		done: bool,
		corrupt: bool,
		reads: int,
	}
	sh := Shared{rt = &rt, api = api}

	reader := thread.create(proc(th: ^thread.Thread) {
		s := cast(^Shared)th.data
		for !intrinsics.atomic_load_explicit(&s.done, .Acquire) {
			p, g := peer_state_pin(s.rt, 3)
			if p != nil {
				st := cast(^TestState)p
				if st.magic != 0xCAFEBABE12345678 || st.generation != 3 {
					s.corrupt = true
				}
				s.reads += 1
				peer_state_unpin(g)
			}
		}
	})
	reader.data = &sh
	thread.start(reader)

	for _ in 0 ..< 2000 {
		processor_runtime_publish_setup(&rt, {api = api, generation = 3}, false)
	}
	intrinsics.atomic_store_explicit(&sh.done, true, .Release)
	thread.join(reader)
	thread.destroy(reader)

	testing.expect(t, !sh.corrupt, "peer state corrupted under concurrent slot swaps")
	testing.expect(t, sh.reads > 0, "reader pinned peer state")
}
