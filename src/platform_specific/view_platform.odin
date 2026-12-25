package platform_specific

import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "../bridge"

// Re-export the Renderer type for convenience
Renderer :: bridge.Renderer

FileDialogResult :: struct {
	id: u32,
	paths: [dynamic]string,
	status: bridge.FileDialogStatus,
}

// dialogs can outlive the view and the plugin
FileDialogInbox :: struct {
	mu: sync.Mutex,
	alive: bool,
	active: bool,
	cancel_requested: bool,
	refs: int,
	results: [dynamic]FileDialogResult,
	renderer: Renderer, // nil while the view is closed
	win_hwnd: rawptr, // Windows: active dialog HWND for close and bring-to-front
}

file_dialog_inbox_create :: proc() -> ^FileDialogInbox {
	inbox := new(FileDialogInbox)
	inbox.alive = true
	inbox.refs = 1
	return inbox
}

file_dialog_inbox_destroy :: proc(inbox: ^FileDialogInbox) {
	if inbox == nil do return
	sync.mutex_lock(&inbox.mu)
	inbox.alive = false
	inbox.cancel_requested = true
	sync.mutex_unlock(&inbox.mu)
	_dialog_inbox_release(inbox)
}

_dialog_inbox_try_begin :: proc(inbox: ^FileDialogInbox, id: u32) -> bool {
	if inbox == nil do return false
	sync.mutex_lock(&inbox.mu)
	defer sync.mutex_unlock(&inbox.mu)
	if !inbox.alive || inbox.active do return false
	#reverse for res, i in inbox.results {
		if res.id == id {
			_dialog_free_paths(res.paths)
			ordered_remove(&inbox.results, i)
		}
	}
	inbox.active = true
	inbox.cancel_requested = false
	inbox.win_hwnd = nil
	inbox.refs += 1
	return true
}

_dialog_inbox_abort :: proc(inbox: ^FileDialogInbox) {
	if inbox == nil do return
	sync.mutex_lock(&inbox.mu)
	inbox.active = false
	inbox.cancel_requested = false
	inbox.win_hwnd = nil
	sync.mutex_unlock(&inbox.mu)
	_dialog_inbox_release(inbox)
}

_dialog_inbox_is_active :: proc(inbox: ^FileDialogInbox) -> bool {
	if inbox == nil do return false
	sync.mutex_lock(&inbox.mu)
	active := inbox.active
	sync.mutex_unlock(&inbox.mu)
	return active
}

_dialog_inbox_is_alive :: proc(inbox: ^FileDialogInbox) -> bool {
	if inbox == nil do return false
	sync.mutex_lock(&inbox.mu)
	alive := inbox.alive
	sync.mutex_unlock(&inbox.mu)
	return alive
}

_dialog_inbox_request_cancel :: proc(inbox: ^FileDialogInbox) -> (active: bool, win_hwnd: rawptr) {
	if inbox == nil do return false, nil
	sync.mutex_lock(&inbox.mu)
	if inbox.active do inbox.cancel_requested = true
	active = inbox.active
	win_hwnd = inbox.win_hwnd
	sync.mutex_unlock(&inbox.mu)
	return
}

_dialog_inbox_is_cancelled :: proc(inbox: ^FileDialogInbox) -> bool {
	if inbox == nil do return true
	sync.mutex_lock(&inbox.mu)
	cancelled := inbox.cancel_requested || !inbox.alive
	sync.mutex_unlock(&inbox.mu)
	return cancelled
}

_dialog_inbox_add_ref :: proc(inbox: ^FileDialogInbox) {
	if inbox == nil do return
	sync.mutex_lock(&inbox.mu)
	inbox.refs += 1
	sync.mutex_unlock(&inbox.mu)
}

_dialog_free_paths :: proc(paths: [dynamic]string) {
	for p in paths do delete(p)
	delete(paths)
}

_dialog_inbox_finish :: proc(inbox: ^FileDialogInbox, id: u32, paths: [dynamic]string, status: bridge.FileDialogStatus) {
	if inbox == nil {
		_dialog_free_paths(paths)
		return
	}
	final_status := status
	final_paths := paths
	sync.mutex_lock(&inbox.mu)
	cancelled := inbox.cancel_requested
	alive := inbox.alive
	if cancelled {
		final_status = .Cancelled
	}
	if final_status == .Accepted && len(final_paths) == 0 {
		final_status = .Failed
		if alive do log.error("file dialog accepted with no paths")
	}
	inbox.active = false
	inbox.cancel_requested = false
	inbox.win_hwnd = nil
	if alive && final_status == .Accepted {
		append(&inbox.results, FileDialogResult{id = id, paths = final_paths, status = .Accepted})
		sync.mutex_unlock(&inbox.mu)
		return
	}
	if alive {
		append(&inbox.results, FileDialogResult{id = id, status = final_status})
	}
	sync.mutex_unlock(&inbox.mu)
	_dialog_free_paths(final_paths)
}

_dialog_inbox_release :: proc(inbox: ^FileDialogInbox) {
	if inbox == nil do return
	sync.mutex_lock(&inbox.mu)
	inbox.refs -= 1
	should_free := inbox.refs <= 0
	sync.mutex_unlock(&inbox.mu)
	if should_free {
		for &res in inbox.results {
			_dialog_free_paths(res.paths)
		}
		delete(inbox.results)
		free(inbox)
	}
}

_dialog_inbox_poll :: proc(inbox: ^FileDialogInbox, alloc: mem.Allocator) -> (id: u32, paths: []string, status: bridge.FileDialogStatus, ok: bool) {
	if inbox == nil do return 0, nil, {}, false
	sync.mutex_lock(&inbox.mu)
	if len(inbox.results) == 0 {
		sync.mutex_unlock(&inbox.mu)
		return 0, nil, {}, false
	}
	res := inbox.results[0]
	ordered_remove(&inbox.results, 0)
	sync.mutex_unlock(&inbox.mu)

	id = res.id
	status = res.status
	if status == .Accepted && len(res.paths) > 0 {
		paths = make([]string, len(res.paths), alloc)
		for p, i in res.paths {
			paths[i] = strings.clone(p, alloc)
			delete(p)
		}
	} else {
		for p in res.paths do delete(p)
	}
	delete(res.paths)
	return id, paths, status, true
}

// Strips leading "*." or ".". Returns "" for wildcards ("*", "*.*", "") or glob patterns.
_dialog_clean_ext :: proc(ext: string) -> string {
	e := ext
	if strings.has_prefix(e, "*.") do e = e[2:]
	else if strings.has_prefix(e, ".") do e = e[1:]
	if e == "" || strings.contains_any(e, "*?") do return ""
	return e
}

_dialog_is_wildcard_filter :: proc(f: bridge.FileFilter) -> bool {
	if len(f.extensions) == 0 do return true
	for ext in f.extensions {
		if _dialog_clean_ext(ext) == "" do return true
	}
	return false
}

// the first extension of the first filter, wildcards add nothing
_dialog_save_default_ext :: proc(filters: []bridge.FileFilter) -> string {
	if len(filters) == 0 do return ""
	if _dialog_is_wildcard_filter(filters[0]) do return ""
	return _dialog_clean_ext(filters[0].extensions[0])
}

_dialog_has_extension :: proc(path: string) -> bool {
	base := path
	if i := strings.last_index_any(base, "/\\"); i >= 0 do base = base[i + 1:]
	dot := strings.last_index_byte(base, '.')
	return dot > 0 && dot < len(base) - 1
}

_dialog_overwrite_message :: proc(name: string) -> string {
	return fmt.tprintf("%s already exists.\nDo you want to replace it?", name)
}

// only names without an extension get one, test.png stays as typed
_dialog_apply_save_ext :: proc(path: string, default_ext: string, alloc := context.allocator) -> (result: string, added: bool) {
	if default_ext == "" || path == "" || _dialog_has_extension(path) {
		return strings.clone(path, alloc), false
	}
	if strings.has_suffix(path, ".") {
		return strings.concatenate({path, default_ext}, alloc), true
	}
	return strings.concatenate({path, ".", default_ext}, alloc), true
}

FileDropEntry :: struct {
	paths: [dynamic]string,
	pos: bridge.Vec2f,
}

FileDropQueue :: struct {
	mu: sync.Mutex,
	entries: [dynamic]FileDropEntry,
	// ui thread only
	hovering: bool,
	hover_pos: bridge.Vec2f,
	accept: bool,
}

_drop_queue_push :: proc(q: ^FileDropQueue, paths: [dynamic]string, pos: bridge.Vec2f) {
	if q == nil || len(paths) == 0 {
		_dialog_free_paths(paths)
		return
	}
	sync.mutex_lock(&q.mu)
	append(&q.entries, FileDropEntry{paths = paths, pos = pos})
	sync.mutex_unlock(&q.mu)
}

_drop_queue_poll :: proc(q: ^FileDropQueue, alloc: mem.Allocator) -> (paths: []string, pos: bridge.Vec2f, ok: bool) {
	if q == nil do return nil, {}, false
	sync.mutex_lock(&q.mu)
	if len(q.entries) == 0 {
		sync.mutex_unlock(&q.mu)
		return nil, {}, false
	}
	entry := q.entries[0]
	ordered_remove(&q.entries, 0)
	sync.mutex_unlock(&q.mu)

	paths = make([]string, len(entry.paths), alloc)
	for p, i in entry.paths {
		paths[i] = strings.clone(p, alloc)
		delete(p)
	}
	delete(entry.paths)
	return paths, entry.pos, true
}

_drop_queue_destroy :: proc(q: ^FileDropQueue) {
	if q == nil do return
	sync.mutex_lock(&q.mu)
	for &e in q.entries {
		_dialog_free_paths(e.paths)
	}
	delete(q.entries)
	sync.mutex_unlock(&q.mu)
}

@(test)
test_dialog_inbox_single_active_and_abort :: proc(t: ^testing.T) {
	inbox := file_dialog_inbox_create()
	defer file_dialog_inbox_destroy(inbox)

	testing.expect(t, _dialog_inbox_try_begin(inbox, 1), "first dialog begins")
	testing.expect(t, _dialog_inbox_is_active(inbox), "active while open")
	testing.expect(t, !_dialog_inbox_try_begin(inbox, 1), "second dialog rejected while open")

	_dialog_inbox_abort(inbox)
	testing.expect(t, !_dialog_inbox_is_active(inbox), "inactive after abort")
	_, _, _, ok := _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, !ok, "aborted dialog queues no result")

	testing.expect(t, _dialog_inbox_try_begin(inbox, 1), "new dialog can open after abort")
	paths := make([dynamic]string)
	append(&paths, strings.clone("/tmp/a.wav"))
	_dialog_inbox_finish(inbox, 3, paths, .Accepted)
	_dialog_inbox_release(inbox)
	testing.expect(t, !_dialog_inbox_is_active(inbox), "inactive after finish")

	id, got, status, poll_ok := _dialog_inbox_poll(inbox, context.temp_allocator)
	defer free_all(context.temp_allocator)
	testing.expect(t, poll_ok && id == 3 && status == .Accepted && len(got) == 1 && got[0] == "/tmp/a.wav", "accepted result polled")
}

@(test)
test_dialog_inbox_status_invariants :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	inbox := file_dialog_inbox_create()
	defer file_dialog_inbox_destroy(inbox)

	// Accepted with 0 paths becomes Failed and logs the reason
	logged_error := false
	saved_logger := context.logger
	context.logger = {
		procedure = proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
			if level == .Error do (^bool)(data)^ = true
		},
		data = &logged_error,
	}
	testing.expect(t, _dialog_inbox_try_begin(inbox, 1))
	_dialog_inbox_finish(inbox, 1, nil, .Accepted)
	_dialog_inbox_release(inbox)
	context.logger = saved_logger
	id, paths, status, ok := _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, ok && id == 1 && status == .Failed && len(paths) == 0 && logged_error, "accepted with 0 paths becomes Failed and logs error")

	// Cancelled discards any stray paths
	testing.expect(t, _dialog_inbox_try_begin(inbox, 1))
	stray := make([dynamic]string)
	append(&stray, strings.clone("/tmp/stray.wav"))
	_dialog_inbox_finish(inbox, 2, stray, .Cancelled)
	_dialog_inbox_release(inbox)
	id, paths, status, ok = _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, ok && id == 2 && status == .Cancelled && len(paths) == 0, "cancelled drops stray paths")

	// Failed discards any stray paths
	testing.expect(t, _dialog_inbox_try_begin(inbox, 1))
	stray2 := make([dynamic]string)
	append(&stray2, strings.clone("/tmp/stray2.wav"))
	_dialog_inbox_finish(inbox, 3, stray2, .Failed)
	_dialog_inbox_release(inbox)
	id, paths, status, ok = _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, ok && id == 3 && status == .Failed && len(paths) == 0, "failed drops stray paths")

	// View-close cancel overrides Accepted -> Cancelled
	testing.expect(t, _dialog_inbox_try_begin(inbox, 1))
	active, _ := _dialog_inbox_request_cancel(inbox)
	testing.expect(t, active)
	accepted := make([dynamic]string)
	append(&accepted, strings.clone("/tmp/late.wav"))
	_dialog_inbox_finish(inbox, 4, accepted, .Accepted)
	_dialog_inbox_release(inbox)
	id, paths, status, ok = _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, ok && id == 4 && status == .Cancelled && len(paths) == 0, "cancel request overrides late Accepted")
}

@(test)
test_dialog_inbox_reused_id_drops_old_result :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	inbox := file_dialog_inbox_create()
	defer file_dialog_inbox_destroy(inbox)

	for id in ([]u32{1, 2}) {
		testing.expect(t, _dialog_inbox_try_begin(inbox, id))
		paths := make([dynamic]string)
		append(&paths, strings.clone("/tmp/old.wav"))
		_dialog_inbox_finish(inbox, id, paths, .Accepted)
		_dialog_inbox_release(inbox)
	}
	testing.expect(t, _dialog_inbox_try_begin(inbox, 1))
	id, _, _, ok := _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, ok && id == 2, "other id keeps its result")
	_, _, _, ok = _dialog_inbox_poll(inbox, context.temp_allocator)
	testing.expect(t, !ok, "old result of the reused id is gone")
	_dialog_inbox_abort(inbox)
}

@(test)
test_dialog_inbox_unload_with_dialog_open :: proc(t: ^testing.T) {
	inbox := file_dialog_inbox_create()
	testing.expect(t, _dialog_inbox_try_begin(inbox, 1))
	file_dialog_inbox_destroy(inbox)

	// Finishing after destroy must not crash or leak
	paths := make([dynamic]string)
	append(&paths, strings.clone("/tmp/orphan.wav"))
	_dialog_inbox_finish(inbox, 1, paths, .Accepted)
	_dialog_inbox_release(inbox)
}

@(test)
test_dialog_save_extension_rules :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect_value(t, _dialog_save_default_ext(nil), "")
	testing.expect_value(t, _dialog_save_default_ext({{name = "All", extensions = nil}}), "")
	testing.expect_value(t, _dialog_save_default_ext({{name = "All", extensions = {"*"}}}), "")
	testing.expect_value(t, _dialog_save_default_ext({{name = "All", extensions = {"*.*"}}}), "")
	testing.expect_value(t, _dialog_save_default_ext({{name = "Mixed", extensions = {"wav", "*"}}}), "")
	testing.expect_value(t, _dialog_save_default_ext({{name = "Audio", extensions = {"*.wav", ".aiff"}}, {name = "All", extensions = {"*"}}}), "wav")
	testing.expect_value(t, _dialog_save_default_ext({{name = "All", extensions = {"*"}}, {name = "Audio", extensions = {"wav"}}}), "")

	res, added := _dialog_apply_save_ext("C:\\dir.v1\\song", "wav", context.temp_allocator)
	testing.expect(t, added && res == "C:\\dir.v1\\song.wav", "adds ext when dir has dot but name has none")

	res, added = _dialog_apply_save_ext("/dir/song.ogg", "wav", context.temp_allocator)
	testing.expect(t, !added && res == "/dir/song.ogg", "keeps existing extension")

	res, added = _dialog_apply_save_ext("/dir/.hidden", "wav", context.temp_allocator)
	testing.expect(t, added && res == "/dir/.hidden.wav", "leading dot is not an extension")

	res, added = _dialog_apply_save_ext("/dir/song.", "wav", context.temp_allocator)
	testing.expect(t, added && res == "/dir/song.wav", "trailing dot gets extension without double dot")

	res, added = _dialog_apply_save_ext("/dir/song", "", context.temp_allocator)
	testing.expect(t, !added && res == "/dir/song", "empty default ext adds nothing")
}
