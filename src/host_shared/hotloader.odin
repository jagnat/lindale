package host_shared

import "core:c/libc"
import "core:os"
import "core:dynlib"
import "core:thread"
import "core:time"
import "base:intrinsics"
import "core:log"
import "core:fmt"
import "core:path/filepath"

import "../sdk"

// inspired by https://github.com/karl-zylinski/odin-raylib-hot-reload-game-template/

NUM_DLLS :: 2

HOT_DLL :: #config(HOT_DLL, false)

// Snapshot returned by hotload_current so setup_* and process/draw always use the same DLL generation
HotModule :: struct {
	api: sdk.PluginApi,
	generation: u64,
}

HotloadState :: struct {
	slots: [NUM_DLLS]HotModule,
	libs: [NUM_DLLS]dynlib.Library,
	suffixes: [NUM_DLLS]int,
	active_slot: int, // -1 until first hot DLL loads
	next_generation: u64,
	dll_last_mod_time: time.Time,
	hotload_thread: ^thread.Thread,
	initialized: bool,
	running: bool,
	dll_suffix: int,
	lindale_hot_dll_buf: [512]u8,
	lindale_hot_dll: string,
	hotloaded_dll_fmt_buf: [512]u8,
	hotloaded_dll_fmt: string,
}
@(private="file")
ctx: HotloadState

// Call when launching a plugin instance
hotload_init :: proc() {
	when !HOT_DLL {
		return
	}

	if ctx.initialized do return

	ctx.lindale_hot_dll = fmt.bprint(
		ctx.lindale_hot_dll_buf[:],
		get_config().runtime_folder_path,
		"hot",
		filepath.SEPARATOR,
		PLUGIN_ID, "Hot.",
		dynlib.LIBRARY_FILE_EXTENSION, sep="")
	log.info("hotload dll:", ctx.lindale_hot_dll)

	ctx.hotloaded_dll_fmt = fmt.bprint(
		ctx.hotloaded_dll_fmt_buf[:],
		get_config().runtime_folder_path,
		"hot",
		filepath.SEPARATOR,
		PLUGIN_ID, "Hot%03d.",
		dynlib.LIBRARY_FILE_EXTENSION, sep="")

	ctx.active_slot = -1
	ctx.dll_suffix = 1
	ctx.next_generation = 1

	// Load synchronously before starting the watcher so instances start on the hot DLL without a startup race
	if !_load_api() {
		log.error("FAILED to load hotloaded dll on startup, falling back to static API")
	}

	ctx.hotload_thread = thread.create(_hotreload_thread_proc)
	if ctx.hotload_thread == nil {
		log.error("Failed to create hotreload thread")
		return
	}
	ctx.hotload_thread.init_context = context
	intrinsics.atomic_store_explicit(&ctx.running, true, .Release)
	thread.start(ctx.hotload_thread)

	ctx.initialized = true
}

// Single atomic snapshot of the active API and its generation
hotload_current :: proc() -> HotModule {
	when !HOT_DLL {
		return {api = sdk.FALLBACK_API, generation = 1}
	} else {
		idx := intrinsics.atomic_load_explicit(&ctx.active_slot, .Acquire)
		if idx < 0 || idx >= NUM_DLLS || ctx.slots[idx].api.get_plugin_descriptor == nil {
			return {api = sdk.FALLBACK_API, generation = 0}
		}
		return ctx.slots[idx]
	}
}

hotload_deinit :: proc() {
	if !ctx.initialized do return

	if ctx.hotload_thread != nil {
		intrinsics.atomic_store_explicit(&ctx.running, false, .Release)
		thread.join(ctx.hotload_thread)
		thread.destroy(ctx.hotload_thread)
		ctx.hotload_thread = nil
	}

	intrinsics.atomic_store_explicit(&ctx.active_slot, -1, .Release)
	for i in 0 ..< NUM_DLLS {
		if ctx.libs[i] != nil {
			dynlib.unload_library(ctx.libs[i])
			ctx.libs[i] = nil
		}
		ctx.slots[i] = {}
	}

	buf: [512]u8
	for &suffix in ctx.suffixes {
		if suffix == 0 do continue
		old_slot_filename := fmt.bprintf(buf[:], ctx.hotloaded_dll_fmt, suffix)
		fail := os.remove(old_slot_filename)
		if fail != nil && fail != .Not_Exist {
			log.error("Failed to remove old hotloaded dll", old_slot_filename, "err:", fail)
		}
		when ODIN_DEBUG do _remove_debug_info(old_slot_filename)
		suffix = 0
	}

	ctx.initialized = false
}

// Internal

_close_and_copy_dll :: proc(to_idx: int, new_dll_path: string) -> bool {
	buf: [512]u8

	ctx.slots[to_idx] = {}
	defer free_all(context.temp_allocator)

	if ctx.libs[to_idx] != nil {
		if !dynlib.unload_library(ctx.libs[to_idx]) {
			log.error("Failed to unload hotloaded library")
		} else {
			log.info("Unloaded hotloaded library")
			ctx.libs[to_idx] = nil
		}
	} else {
		log.info("No hotloaded library to unload")
	}

	if ctx.suffixes[to_idx] != 0 {
		old_slot_filename := fmt.bprintf(buf[:], ctx.hotloaded_dll_fmt, ctx.suffixes[to_idx])
		fail := os.remove(old_slot_filename)
		if fail != nil && fail != .Not_Exist {
			log.error("Failed to remove old hotloaded dll", old_slot_filename, "err:", fail)
		}
		when ODIN_DEBUG do _remove_debug_info(old_slot_filename)
	}

	err := os.copy_file(new_dll_path, ctx.lindale_hot_dll)
	if err == nil {
		log.info("Copied hotloaded dll to", new_dll_path)
		when ODIN_DEBUG do _copy_debug_info(ctx.lindale_hot_dll, new_dll_path)
		return true
	} else {
		log.error("Failed to copy hotloaded dll", new_dll_path, err)
		return false
	}
}

// Mac only required for now.
// Copies a dSYM bundle alongside a renamed dylib. The DWARF file inside the
// bundle must be renamed to match the new binary or LLDB won't associate it.
_copy_debug_info :: proc(src_dll, dst_dll: string) {
	when ODIN_OS == .Darwin {
		src_dsym := fmt.tprintf("%s.dSYM", src_dll)
		if !os.exists(src_dsym) do return

		dst_dsym := fmt.tprintf("%s.dSYM", dst_dll)
		cmd := fmt.ctprintf(
			"rm -rf '%s' && cp -R '%s' '%s' && mv '%s/Contents/Resources/DWARF/%s' '%s/Contents/Resources/DWARF/%s'",
			dst_dsym, src_dsym, dst_dsym,
			dst_dsym, filepath.base(src_dll),
			dst_dsym, filepath.base(dst_dll))
		if libc.system(cmd) != 0 {
			log.error("Failed to copy dSYM for", dst_dll)
		} else {
			log.info("Copied dSYM for", dst_dll)
		}
	}
}

_remove_debug_info :: proc(dll_path: string) {
	when ODIN_OS == .Darwin {
		libc.system(fmt.ctprintf("rm -rf '%s.dSYM'", dll_path))
	}
}

_hotreload_thread_proc :: proc(t: ^thread.Thread) {
	context.logger = get_mutex_logger(.HotReload)

	for intrinsics.atomic_load_explicit(&ctx.running, .Acquire) {
		modification_time, err := os.last_write_time_by_name(ctx.lindale_hot_dll)
		if err != nil {
			log.error("Failed to get modification time of hotloaded dll", err)
			time.sleep(200 * time.Millisecond)
			continue
		}

		if time.diff(ctx.dll_last_mod_time, modification_time) > 0 {
			time.sleep(100 * time.Millisecond)
			if !_load_api() {
				log.error("Failed to load hotloaded API")
				time.sleep(time.Millisecond * 1000)
				continue
			}
			log.info("Hotloaded API successfully")
		}

		time.sleep(time.Millisecond * 200)
	}
}

_load_api :: proc() -> bool {
	modification_time, err := os.last_write_time_by_name(ctx.lindale_hot_dll)
	if err != nil {
		log.error("Failed to get modification time of hotloaded dll", err)
		return false
	}

	buf: [512]u8
	next_dll := fmt.bprintf(buf[:], ctx.hotloaded_dll_fmt, ctx.dll_suffix)
	// if for some reason we can't delete an old dll stuck in use, just skip it
	for os.exists(next_dll) && os.remove(next_dll) != nil {
		ctx.dll_suffix += 1
		next_dll = fmt.bprintf(buf[:], ctx.hotloaded_dll_fmt, ctx.dll_suffix)
	}
	log.info("next dll:", next_dll)

	cur_idx := ctx.active_slot
	next_idx := 0 if cur_idx < 0 else (cur_idx + 1) % NUM_DLLS

	if !_close_and_copy_dll(next_idx, next_dll) {
		log.error("Failed to copy hotloaded dll")
		return false
	}

	lib, ok := dynlib.load_library(next_dll)
	if ok && lib != nil {
		log.info("Loaded hotload library")
		ptr, found := dynlib.symbol_address(lib, "get_plugin_api")
		if found {
			log.info("Loaded get_plugin_api symbol")
			get_plugin_api := cast(proc() -> sdk.PluginApi)ptr
			api := get_plugin_api()
			// live instances locked their param tables, so a reload can't change them
			if cur_idx >= 0 {
				cur := ctx.slots[cur_idx].api
				if cur.get_plugin_descriptor != nil && !param_descs_compatible(cur.get_plugin_descriptor().params, api.get_plugin_descriptor().params) {
					log.error("Hot reload refused! Params changed, which requires the plugin to be restarted")
					dynlib.unload_library(lib)
					os.remove(next_dll)
					when ODIN_DEBUG do _remove_debug_info(next_dll)
					// don't retry until the next build
					ctx.dll_last_mod_time = modification_time
					return false
				}
			}
			gen := ctx.next_generation
			ctx.next_generation += 1
			ctx.slots[next_idx] = {api = api, generation = gen}
			ctx.libs[next_idx] = lib
			ctx.suffixes[next_idx] = ctx.dll_suffix
			ctx.dll_suffix += 1
			intrinsics.atomic_store_explicit(&ctx.active_slot, next_idx, .Release)
			// no atomic needed, only called from hotload thread besides first load
			ctx.dll_last_mod_time = modification_time
			return true
		}
		dynlib.unload_library(lib)
		os.remove(next_dll)
		when ODIN_DEBUG do _remove_debug_info(next_dll)
	}

	log.error("couldnt initialize symbols")

	return false
}
