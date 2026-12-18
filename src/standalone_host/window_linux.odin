package standalone_host

import "core:log"
import "core:math"
import "core:strings"
import "core:sys/posix"
import "vendor:x11/xlib"

import hs "../host_shared"
import "../sdk"
import plat "../platform_specific"

PlatformWindow :: struct {
	display: ^xlib.Display,
	window: xlib.Window,
	parent_view: rawptr,
	fixed_size: bool,
}

@(private="file")
main_window: PlatformWindow

@(private="file")
wm_delete_window: xlib.Atom

window_create :: proc(title: string, cfg: sdk.ViewConfig) -> PlatformWindow {
	display := xlib.OpenDisplay(nil)
	if display == nil {
		log.error("Failed to open X display")
		return {}
	}

	root := xlib.RootWindow(display, xlib.DefaultScreen(display))
	w, h := _physical_size(display, cfg.default_width, cfg.default_height)
	window := xlib.CreateSimpleWindow(display, root, 0, 0, u32(w), u32(h), 0, 0, 0)

	if !cfg.resizable do _set_fixed_size(display, window, w, h)

	xlib.StoreName(display, window, strings.clone_to_cstring(title, context.temp_allocator))

	// Ask the WM for a close message instead of having it kill the connection
	wm_delete_window = xlib.InternAtom(display, "WM_DELETE_WINDOW", false)
	xlib.SetWMProtocols(display, window, &wm_delete_window, 1)

	xlib.MapWindow(display, window)
	// The renderer parents into this window over its own connection, so it must exist server side first
	xlib.Sync(display, false)

	main_window = {
		display = display,
		window = window,
		parent_view = rawptr(uintptr(window)),
		fixed_size = !cfg.resizable,
	}
	return main_window
}

window_set_size :: proc(w: ^PlatformWindow, width, height: i32) {
	if w.display == nil do return
	pw, ph := _physical_size(w.display, width, height)
	if w.fixed_size do _set_fixed_size(w.display, w.window, pw, ph)
	xlib.ResizeWindow(w.display, w.window, u32(pw), u32(ph))
	xlib.Flush(w.display)
}

// the renderer divides the window size by the same scale
_physical_size :: proc(display: ^xlib.Display, width, height: i32) -> (i32, i32) {
	s := plat.get_scale_factor(display)
	return i32(math.round(f32(width) * s)), i32(math.round(f32(height) * s))
}

_set_fixed_size :: proc(display: ^xlib.Display, window: xlib.Window, width, height: i32) {
	hints := xlib.AllocSizeHints()
	hints.flags = {.PMinSize, .PMaxSize}
	hints.min_width = width
	hints.min_height = height
	hints.max_width = width
	hints.max_height = height
	xlib.SetWMNormalHints(display, window, hints)
	xlib.Free(hints)
}

window_run_event_loop :: proc(host: ^StandaloneHost) {
	display := main_window.display
	if display == nil do return

	fds := [2]posix.pollfd{
		{fd = posix.FD(xlib.ConnectionNumber(display)), events = {.IN}},
		{fd = posix.FD(plat.renderer_connection_fd(host.ctrl_rt.renderer)), events = {.IN}},
	}
	for {
		for xlib.Pending(display) > 0 {
			event: xlib.XEvent
			xlib.NextEvent(display, &event)
			if event.type == .ClientMessage && xlib.Atom(event.xclient.data.l[0]) == wm_delete_window do return
		}
		posix.poll(&fds[0], len(fds), plat.timer_poll())
		dead := posix.Poll_Event{.ERR, .HUP, .NVAL}
		if fds[0].revents & dead != {} || fds[1].revents & dead != {} {
			log.error("X connection lost")
			return
		}
		if .IN in fds[1].revents {
			context = host.controller_ctx
			hs.controller_runtime_input(&host.ctrl_rt, true)
		}
	}
}
