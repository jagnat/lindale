package platform_specific

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

import gl "vendor:OpenGL"
import "vendor:x11/xlib"

import "../bridge"

// GLX isn't bound in vendor:x11
foreign import glx "system:GL"

GLXContext :: distinct rawptr
GLXFBConfig :: distinct rawptr

@(default_calling_convention="c")
foreign glx {
	glXChooseFBConfig :: proc(display: ^xlib.Display, screen: i32, attribs: [^]i32, count: ^i32) -> [^]GLXFBConfig ---
	glXGetVisualFromFBConfig :: proc(display: ^xlib.Display, config: GLXFBConfig) -> ^xlib.XVisualInfo ---
	glXMakeCurrent :: proc(display: ^xlib.Display, drawable: xlib.XID, ctx: GLXContext) -> b32 ---
	glXSwapBuffers :: proc(display: ^xlib.Display, drawable: xlib.XID) ---
	glXDestroyContext :: proc(display: ^xlib.Display, ctx: GLXContext) ---
	glXGetProcAddressARB :: proc(name: cstring) -> rawptr ---
	glXQueryExtensionsString :: proc(display: ^xlib.Display, screen: i32) -> cstring ---
}

GLXCreateContextAttribsARBProc :: #type proc "c" (display: ^xlib.Display, config: GLXFBConfig, share: GLXContext, direct: b32, attribs: [^]i32) -> GLXContext

GLX_DOUBLEBUFFER :: 5
GLX_RED_SIZE :: 8
GLX_GREEN_SIZE :: 9
GLX_BLUE_SIZE :: 10
GLX_X_VISUAL_TYPE :: 0x22
GLX_TRUE_COLOR :: 0x8002
GLX_DRAWABLE_TYPE :: 0x8010
GLX_RENDER_TYPE :: 0x8011
GLX_X_RENDERABLE :: 0x8012
GLX_WINDOW_BIT :: 0x1
GLX_RGBA_BIT :: 0x1
GLX_CONTEXT_MAJOR_VERSION_ARB :: 0x2091
GLX_CONTEXT_MINOR_VERSION_ARB :: 0x2092
GLX_CONTEXT_PROFILE_MASK_ARB :: 0x9126
GLX_CONTEXT_CORE_PROFILE_BIT_ARB :: 0x1

DOUBLE_CLICK_MS :: 400

shader_source := #load("shader.glsl", string)

// GL entry points are process-global and context-independent under GLX
@(private="file")
gl_loaded: bool

TextureSlot :: struct {
	texture: u32,
	width: u32,
	height: u32,
	format: bridge.PixelFormat,
	in_use: bool,
}

GLRenderer :: struct {
	display: ^xlib.Display, // own connection, never the host's
	window: xlib.Window, // our child window
	parent_window: xlib.Window, // DAW's parent window
	colormap: xlib.Colormap,
	gl_context: GLXContext,

	program: u32,
	vao: u32,

	instance_buffer: u32,

	uniform_buffer: u32,
	uniforms: bridge.UniformBuffer,

	textures: [bridge.MAX_TEXTURES]TextureSlot,

	// logical = points for UI, physical = actual pixels
	logical_width: i32,
	logical_height: i32,
	scale_factor: f32,
	physical_width: i32,
	physical_height: i32,

	white_texture: bridge.TextureHandle,

	input: ^bridge.InputQueue,
	editing: bool, // keys go to the host otherwise
	held_keys: bit_set[bridge.Key], // pushed as down
	host_keys: [32]u8, // key codes held since before the edit, one bit each
	prev_focus: xlib.Window,
	focus_serial: uint,
	last_click_time: xlib.Time,
	last_click_button: bridge.MouseButton,
	cursors: [bridge.Cursor]xlib.Cursor,
	atom_clipboard: xlib.Atom,
	atom_utf8: xlib.Atom,
	atom_targets: xlib.Atom,
	atom_prop: xlib.Atom,
	atom_xdnd_aware: xlib.Atom,
	atom_xdnd_proxy: xlib.Atom,
	atom_xdnd_enter: xlib.Atom,
	atom_xdnd_leave: xlib.Atom,
	atom_xdnd_type_list: xlib.Atom,
	atom_xdnd_position: xlib.Atom,
	atom_xdnd_status: xlib.Atom,
	atom_xdnd_drop: xlib.Atom,
	atom_xdnd_finished: xlib.Atom,
	atom_xdnd_action_copy: xlib.Atom,
	atom_xdnd_selection: xlib.Atom,
	atom_uri_list: xlib.Atom,
	atom_xdnd_prop: xlib.Atom,
	xdnd_proxy_window: xlib.Window,
	xdnd_source: xlib.Window,
	xdnd_target: xlib.Window, // our parent when proxied
	xdnd_has_uri: bool,
	xdnd_reply_due: bool,
	clipboard_text: string,
	dialogs: ^FileDialogInbox,
	dialog_job: ^LinuxDialogJob,
	drops: FileDropQueue,
	on_repaint: proc "c" (data: rawptr, force: bool),
	on_repaint_data: rawptr,
	ctx: runtime.Context,
}

// Renderer lifecycle

// X11 has no per-window DPI
// Xft.dpi is what toolkits read, unset means 96
get_scale_factor :: proc(display: ^xlib.Display) -> f32 {
	resources := string(xlib.ResourceManagerString(display))
	for line in strings.split_lines_iterator(&resources) {
		if !strings.has_prefix(line, "Xft.dpi:") do continue
		dpi, ok := strconv.parse_f32(strings.trim_space(line[len("Xft.dpi:"):]))
		if ok && dpi > 0 do return dpi / 96.0
	}
	return 1
}

@(private="file")
set_proc_address :: proc(p: rawptr, name: cstring) {
	(^rawptr)(p)^ = glXGetProcAddressARB(name)
}

renderer_create :: proc(parent: rawptr, width, height: i32, dialogs: ^FileDialogInbox) -> bridge.Renderer {
	if parent == nil do return nil

	display := xlib.OpenDisplay(nil)
	if display == nil {
		log.error("Failed to open X display")
		return nil
	}

	renderer := new(GLRenderer)
	renderer.display = display
	renderer.parent_window = xlib.Window(uintptr(parent))
	renderer.ctx = context
	// held keys repeat without fake releases
	xlib.XkbSetDetectableAutoRepeat(display, true, nil)
	renderer.atom_clipboard = xlib.InternAtom(display, "CLIPBOARD", false)
	renderer.atom_utf8 = xlib.InternAtom(display, "UTF8_STRING", false)
	renderer.atom_targets = xlib.InternAtom(display, "TARGETS", false)
	renderer.atom_prop = xlib.InternAtom(display, "LINDALE_CLIPBOARD", false)
	renderer.atom_xdnd_aware = xlib.InternAtom(display, "XdndAware", false)
	renderer.atom_xdnd_proxy = xlib.InternAtom(display, "XdndProxy", false)
	renderer.atom_xdnd_enter = xlib.InternAtom(display, "XdndEnter", false)
	renderer.atom_xdnd_leave = xlib.InternAtom(display, "XdndLeave", false)
	renderer.atom_xdnd_type_list = xlib.InternAtom(display, "XdndTypeList", false)
	renderer.atom_xdnd_position = xlib.InternAtom(display, "XdndPosition", false)
	renderer.atom_xdnd_status = xlib.InternAtom(display, "XdndStatus", false)
	renderer.atom_xdnd_drop = xlib.InternAtom(display, "XdndDrop", false)
	renderer.atom_xdnd_finished = xlib.InternAtom(display, "XdndFinished", false)
	renderer.atom_xdnd_action_copy = xlib.InternAtom(display, "XdndActionCopy", false)
	renderer.atom_xdnd_selection = xlib.InternAtom(display, "XdndSelection", false)
	renderer.atom_uri_list = xlib.InternAtom(display, "text/uri-list", false)
	renderer.atom_xdnd_prop = xlib.InternAtom(display, "LINDALE_XDND", false)
	renderer.dialogs = dialogs

	renderer.scale_factor = get_scale_factor(display)
	renderer.logical_width = width
	renderer.logical_height = height
	renderer.physical_width = i32(math.round(f32(width) * renderer.scale_factor))
	renderer.physical_height = i32(math.round(f32(height) * renderer.scale_factor))

	fb_attribs := []i32{
		GLX_X_RENDERABLE, 1,
		GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT,
		GLX_RENDER_TYPE, GLX_RGBA_BIT,
		GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR,
		GLX_RED_SIZE, 8,
		GLX_GREEN_SIZE, 8,
		GLX_BLUE_SIZE, 8,
		GLX_DOUBLEBUFFER, 1,
		0,
	}
	config_count: i32
	configs := glXChooseFBConfig(display, xlib.DefaultScreen(display), raw_data(fb_attribs), &config_count)
	if configs == nil {
		log.error("No suitable GLX framebuffer config")
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}
	defer xlib.Free(configs)

	// Skip 32-bit ARGB visuals, a compositor would blend our antialiased edges with whatever is behind the window
	config: GLXFBConfig
	visual_info: ^xlib.XVisualInfo
	for i in 0..<config_count {
		vi := glXGetVisualFromFBConfig(display, configs[i])
		if vi == nil do continue
		if vi.depth == 24 {
			config = configs[i]
			visual_info = vi
			break
		}
		xlib.Free(vi)
	}
	if visual_info == nil {
		log.error("No 24-bit GLX visual")
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}
	defer xlib.Free(visual_info)

	renderer.colormap = xlib.CreateColormap(display, renderer.parent_window, visual_info.visual, .AllocNone)
	window_attribs := xlib.XSetWindowAttributes{
		colormap = renderer.colormap,
		border_pixel = 0,
		event_mask = {.ButtonPress, .ButtonRelease, .PointerMotion, .KeyPress, .KeyRelease, .FocusChange},
	}
	renderer.window = xlib.CreateWindow(
		display,
		renderer.parent_window,
		0, 0,
		u32(renderer.physical_width), u32(renderer.physical_height),
		0,
		visual_info.depth,
		.InputOutput,
		visual_info.visual,
		{.CWColormap, .CWBorderPixel, .CWEventMask},
		&window_attribs,
	)
	if renderer.window == 0 {
		log.error("Failed to create child window")
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}
	xlib.MapWindow(display, renderer.window)
	xdnd_ver := xlib.Atom(5)
	xlib.ChangeProperty(display, renderer.window, renderer.atom_xdnd_aware, xlib.XA_ATOM, 32, 0, ([^]u8)(&xdnd_ver), 1)
	// sources only look at top level windows, so proxy from the parent
	{
		actual_type: xlib.Atom
		actual_format: i32
		nitems, bytes_after: uint
		prop_data: [^]u8
		has_aware := xlib.GetWindowProperty(display, renderer.parent_window, renderer.atom_xdnd_aware, 0, 1, false, xlib.AnyPropertyType, &actual_type, &actual_format, &nitems, &bytes_after, &prop_data) == 0 && actual_type != xlib.None
		if prop_data != nil do xlib.Free(prop_data)
		if !has_aware {
			XA_WINDOW :: xlib.Atom(33)
			proxy := renderer.window
			xlib.ChangeProperty(display, renderer.window, renderer.atom_xdnd_proxy, XA_WINDOW, 32, 0, ([^]u8)(&proxy), 1)
			xlib.ChangeProperty(display, renderer.parent_window, renderer.atom_xdnd_aware, xlib.XA_ATOM, 32, 0, ([^]u8)(&xdnd_ver), 1)
			xlib.ChangeProperty(display, renderer.parent_window, renderer.atom_xdnd_proxy, XA_WINDOW, 32, 0, ([^]u8)(&proxy), 1)
			renderer.xdnd_proxy_window = renderer.parent_window
		}
	}
	xlib.Flush(display)

	log.infof("Created child window: %x, parent: %x, size: %dx%d", renderer.window, renderer.parent_window, renderer.physical_width, renderer.physical_height)

	create_context_attribs := cast(GLXCreateContextAttribsARBProc)glXGetProcAddressARB("glXCreateContextAttribsARB")
	if create_context_attribs == nil {
		log.error("glXCreateContextAttribsARB unavailable")
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}
	context_attribs := []i32{
		GLX_CONTEXT_MAJOR_VERSION_ARB, 3,
		GLX_CONTEXT_MINOR_VERSION_ARB, 3,
		GLX_CONTEXT_PROFILE_MASK_ARB, GLX_CONTEXT_CORE_PROFILE_BIT_ARB,
		0,
	}
	renderer.gl_context = create_context_attribs(display, config, nil, true, raw_data(context_attribs))
	if renderer.gl_context == nil {
		log.error("Failed to create GL 3.3 core context")
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	make_current(renderer)
	if !gl_loaded {
		gl.load_up_to(3, 3, set_proc_address)
		gl_loaded = true
	}

	_disable_vsync(renderer)

	if !create_pipeline(renderer) {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	white_pixel := []u8{255, 255, 255, 255}
	renderer.white_texture = create_texture_internal(renderer, 1, 1, .RGBA8)
	upload_texture_internal(renderer, renderer.white_texture, white_pixel)

	resize_internal(renderer, width, height, renderer.scale_factor)

	return bridge.Renderer(renderer)
}

renderer_destroy :: proc(r: bridge.Renderer) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return

	if renderer.gl_context != nil {
		make_current(renderer)

		for &slot in renderer.textures {
			if slot.in_use do gl.DeleteTextures(1, &slot.texture)
		}

		if renderer.uniform_buffer != 0 do gl.DeleteBuffers(1, &renderer.uniform_buffer)
		if renderer.instance_buffer != 0 do gl.DeleteBuffers(1, &renderer.instance_buffer)
		if renderer.vao != 0 do gl.DeleteVertexArrays(1, &renderer.vao)
		if renderer.program != 0 do gl.DeleteProgram(renderer.program)

		glXMakeCurrent(renderer.display, 0, nil)
		glXDestroyContext(renderer.display, renderer.gl_context)
	}

	for cur in renderer.cursors {
		if cur != 0 do xlib.FreeCursor(renderer.display, cur)
	}
	delete(renderer.clipboard_text)
	if renderer.dialog_job != nil {
		_dialog_inbox_request_cancel(renderer.dialogs)
		sync.atomic_store(&renderer.dialog_job.cancelled, true)
		thread.join(renderer.dialog_job.t)
		thread.destroy(renderer.dialog_job.t)
		_linux_dialog_job_free(renderer.dialog_job)
		renderer.dialog_job = nil
	}
	_drop_queue_destroy(&renderer.drops)
	_x_guard_begin(renderer.display)
	if renderer.xdnd_proxy_window != 0 {
		xlib.DeleteProperty(renderer.display, renderer.xdnd_proxy_window, renderer.atom_xdnd_proxy)
		xlib.DeleteProperty(renderer.display, renderer.xdnd_proxy_window, renderer.atom_xdnd_aware)
	}
	if renderer.window != 0 do xlib.DestroyWindow(renderer.display, renderer.window)
	_x_guard_end(renderer.display)
	if renderer.colormap != 0 do xlib.FreeColormap(renderer.display, renderer.colormap)
	xlib.CloseDisplay(renderer.display)

	free(renderer)
}

_disable_vsync :: proc(renderer: ^GLRenderer) {
	exts := string(glXQueryExtensionsString(renderer.display, xlib.DefaultScreen(renderer.display)))
	if strings.contains(exts, "GLX_EXT_swap_control") {
		swap_interval := cast(proc "c" (display: ^xlib.Display, drawable: xlib.XID, interval: i32))glXGetProcAddressARB("glXSwapIntervalEXT")
		if swap_interval != nil {
			swap_interval(renderer.display, renderer.window, 0)
			return
		}
	}
	if strings.contains(exts, "GLX_MESA_swap_control") {
		swap_interval := cast(proc "c" (interval: u32) -> i32)glXGetProcAddressARB("glXSwapIntervalMESA")
		if swap_interval != nil do swap_interval(0)
	}
}

@(private="file")
make_current :: proc(renderer: ^GLRenderer) {
	glXMakeCurrent(renderer.display, renderer.window, renderer.gl_context)
}

renderer_set_input :: proc(r: bridge.Renderer, input: ^bridge.InputQueue) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	renderer.input = input
}

renderer_has_keyboard_focus :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return false
	focus: xlib.Window
	revert: xlib.FocusRevert
	xlib.GetInputFocus(renderer.display, &focus, &revert)
	return focus == renderer.window
}

@(private="file")
guarded_display: ^xlib.Display
@(private="file")
guarded_failed: bool
@(private="file")
host_error_handler: proc "c" (display: ^xlib.Display, event: ^xlib.XErrorEvent) -> i32

// The default handler exits the host, so guard requests on windows that may be gone
_x_guard_begin :: proc(display: ^xlib.Display) {
	xlib.Sync(display, false) // earlier errors are not ours to hide
	guarded_display = display
	guarded_failed = false
	host_error_handler = xlib.SetErrorHandler(proc "c" (display: ^xlib.Display, event: ^xlib.XErrorEvent) -> i32 {
		if display != guarded_display do return host_error_handler(display, event) if host_error_handler != nil else 0
		guarded_failed = true
		return 0
	})
}

_x_guard_end :: proc(display: ^xlib.Display) -> (ok: bool) {
	xlib.Sync(display, false)
	xlib.SetErrorHandler(host_error_handler)
	return !guarded_failed
}

@(private="file")
try_set_focus :: proc(display: ^xlib.Display, window: xlib.Window) -> (serial: uint, ok: bool) {
	_x_guard_begin(display)
	serial = xlib.NextRequest(display)
	xlib.SetInputFocus(display, window, .RevertToParent, xlib.CurrentTime)
	return serial, _x_guard_end(display)
}

_x_take_escape :: proc(renderer: ^GLRenderer) -> bool {
	if renderer.input == nil || renderer.editing || !renderer.input.wants_escape do return false
	bridge.input_push(renderer.input, bridge.KeyEvent{key = .Escape, down = true})
	bridge.input_push(renderer.input, bridge.KeyEvent{key = .Escape})
	return true
}

renderer_take_host_key :: proc(r: bridge.Renderer, escape: bool) -> bool {
	renderer := cast(^GLRenderer)r
	if renderer == nil || !escape || _dialog_inbox_is_active(renderer.dialogs) do return false
	return _x_take_escape(renderer)
}

renderer_set_keyboard_focus :: proc(r: bridge.Renderer, focus: bool) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	if focus && _dialog_inbox_is_active(renderer.dialogs) do return
	renderer.editing = focus
	if focus {
		xlib.QueryKeymap(renderer.display, &renderer.host_keys)
		if renderer.prev_focus == 0 {
			revert: xlib.FocusRevert
			xlib.GetInputFocus(renderer.display, &renderer.prev_focus, &revert)
			if renderer.prev_focus == renderer.window do renderer.prev_focus = renderer.parent_window
		}
		renderer.focus_serial, _ = try_set_focus(renderer.display, renderer.window)
	} else if renderer.prev_focus != 0 {
		if _, ok := try_set_focus(renderer.display, renderer.prev_focus); !ok do try_set_focus(renderer.display, renderer.parent_window)
		renderer.prev_focus = 0
	}
}

// Readable on input, hosts draw a frame then
renderer_connection_fd :: proc(r: bridge.Renderer) -> i32 {
	renderer := cast(^GLRenderer)r
	if renderer == nil || renderer.display == nil do return -1
	return xlib.ConnectionNumber(renderer.display)
}

// Stored but not called yet, input is drained in renderer_poll
renderer_set_repaint_callback :: proc(r: bridge.Renderer, callback: proc "c" (data: rawptr, force: bool), data: rawptr) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	renderer.on_repaint = callback
	renderer.on_repaint_data = data
}

@(private="file")
get_mouse_pos :: #force_inline proc "contextless" (renderer: ^GLRenderer, x, y: i32) -> bridge.Vec2f {
	scale := renderer.scale_factor
	return {f32(x) / scale, f32(y) / scale}
}

@(private="file")
x_button_to_mouse :: proc "contextless" (button: xlib.MouseButton) -> (bridge.MouseButton, bool) {
	switch i32(button) {
	case 1: return .Left, true
	case 2: return .Middle, true
	case 3: return .Right, true
	}
	return {}, false
}

@(private="file")
x_state_to_modifiers :: proc "contextless" (state: xlib.InputMask) -> bridge.KeyModifierSet {
	mods: bridge.KeyModifierSet
	if .ShiftMask in state do mods += {.Shift}
	if .ControlMask in state do mods += {.Ctrl}
	if .Mod1Mask in state do mods += {.Alt}
	if .Mod4Mask in state do mods += {.Super}
	return mods
}

_x_keysym_to_key :: proc(sym: xlib.KeySym) -> (bridge.Key, bool) {
	#partial switch sym {
	case .XK_Escape: return .Escape, true
	case .XK_Return, .XK_KP_Enter: return .Enter, true
	case .XK_Tab, .XK_ISO_Left_Tab: return .Tab, true
	case .XK_BackSpace: return .Backspace, true
	// KP ones are the numpad with num lock off
	case .XK_Delete, .XK_KP_Delete: return .Delete, true
	case .XK_Left, .XK_KP_Left: return .Left, true
	case .XK_Right, .XK_KP_Right: return .Right, true
	case .XK_Up, .XK_KP_Up: return .Up, true
	case .XK_Down, .XK_KP_Down: return .Down, true
	case .XK_Home, .XK_KP_Home: return .Home, true
	case .XK_End, .XK_KP_End: return .End, true
	case .XK_Page_Up, .XK_KP_Page_Up: return .PageUp, true
	case .XK_Page_Down, .XK_KP_Page_Down: return .PageDown, true
	}
	return bridge.letter_key(rune(sym))
}

@(private="file")
process_events :: proc(renderer: ^GLRenderer) {
	for xlib.Pending(renderer.display) > 0 {
		event: xlib.XEvent
		xlib.NextEvent(renderer.display, &event)
		input := renderer.input
		if input == nil do continue
		dialog_open := _dialog_inbox_is_active(renderer.dialogs)

		#partial switch event.type {
		case .MotionNotify:
			if dialog_open do continue
			ev := &event.xmotion
			bridge.input_push(input, bridge.MouseMoveEvent{get_mouse_pos(renderer, ev.x, ev.y), x_state_to_modifiers(ev.state)})

		case .ButtonPress, .ButtonRelease:
			if dialog_open do continue
			ev := &event.xbutton
			pos := get_mouse_pos(renderer, ev.x, ev.y)
			mods := x_state_to_modifiers(ev.state)
			down := event.type == .ButtonPress
			button, ok := x_button_to_mouse(ev.button)
			if !ok {
				delta: bridge.Vec2f
				switch i32(ev.button) {
				case 4: delta.y = bridge.SCROLL_LINE_PIXELS
				case 5: delta.y = -bridge.SCROLL_LINE_PIXELS
				case 6: delta.x = bridge.SCROLL_LINE_PIXELS
				case 7: delta.x = -bridge.SCROLL_LINE_PIXELS
				}
				if down && delta != {} do bridge.input_push(input, bridge.MouseWheelEvent{delta, pos, mods})
				continue
			}
			double := down && button == renderer.last_click_button && ev.time - renderer.last_click_time < DOUBLE_CLICK_MS
			if down {
				renderer.last_click_button = button
				renderer.last_click_time = 0 if double else ev.time
			}
			bridge.input_push(input, bridge.MouseButtonEvent{button, down, double, pos, mods})

		case .KeyPress, .KeyRelease:
			if dialog_open do continue
			ev := &event.xkey
			mods := x_state_to_modifiers(ev.state)
			buf: [8]u8
			sym: xlib.KeySym
			n := xlib.LookupString(ev, &buf[0], len(buf), &sym, nil)
			key, is_key := _x_keysym_to_key(sym)
			host_byte, host_bit := &renderer.host_keys[(ev.keycode >> 3) & 31], u8(1) << (ev.keycode & 7)
			if event.type == .KeyRelease {
				host_byte^ &~= host_bit
				if is_key && key in renderer.held_keys {
					renderer.held_keys -= {key}
					bridge.input_push(input, bridge.KeyEvent{key = key, mods = mods})
				}
				continue
			}
			// keys arrive without focus when the mouse is over us
			if key == .Escape && is_key && _x_take_escape(renderer) do continue
			if !renderer.editing || host_byte^ & host_bit != 0 do continue
			if is_key {
				bridge.input_push(input, bridge.KeyEvent{key, true, key in renderer.held_keys, mods})
				renderer.held_keys += {key}
			}
			// TODO: input method, Latin-1 only
			if ev.state & {.ControlMask, .Mod1Mask, .Mod4Mask} == {} {
				for c in buf[:n] do bridge.input_push(input, bridge.TextEvent{rune(c)})
			}

		case .SelectionRequest:
			ev := &event.xselectionrequest
			reply: xlib.XEvent
			reply.type = .SelectionNotify
			reply.xselection = {
				type = .SelectionNotify,
				display = ev.display,
				requestor = ev.requestor,
				selection = ev.selection,
				target = ev.target,
				property = xlib.None,
				time = ev.time,
			}
			prop := ev.property if ev.property != xlib.None else ev.target
			if ev.selection == renderer.atom_clipboard {
				XA_STRING :: xlib.Atom(31)
				PROP_MODE_REPLACE :: i32(0)
				if ev.target == renderer.atom_targets {
					targets := [3]xlib.Atom{renderer.atom_targets, renderer.atom_utf8, XA_STRING}
					xlib.ChangeProperty(renderer.display, ev.requestor, prop, xlib.XA_ATOM, 32, PROP_MODE_REPLACE, ([^]u8)(&targets[0]), len(targets))
					reply.xselection.property = prop
				} else if ev.target == renderer.atom_utf8 || ev.target == XA_STRING {
					xlib.ChangeProperty(renderer.display, ev.requestor, prop, ev.target, 8, PROP_MODE_REPLACE, raw_data(renderer.clipboard_text), i32(len(renderer.clipboard_text)))
					reply.xselection.property = prop
				}
			}
			xlib.SendEvent(renderer.display, ev.requestor, false, {}, &reply)
			xlib.Flush(renderer.display)

		case .ClientMessage:
			cm := &event.xclient
			if cm.message_type == renderer.atom_xdnd_enter {
				src := xlib.Window(cm.data.l[0])
				renderer.xdnd_source = src
				renderer.xdnd_has_uri = false
				if dialog_open do continue
				if (cm.data.l[1] & 1) != 0 {
					actual_type: xlib.Atom
					actual_format: i32
					nitems, bytes_after: uint
					data: [^]u8
					_x_guard_begin(renderer.display)
					status := xlib.GetWindowProperty(renderer.display, src, renderer.atom_xdnd_type_list, 0, 1024, false, xlib.XA_ATOM, &actual_type, &actual_format, &nitems, &bytes_after, &data)
					_x_guard_end(renderer.display)
					if status == 0 && data != nil {
						if actual_format == 32 {
							atoms := ([^]xlib.Atom)(data)[:nitems]
							for a in atoms {
								if a == renderer.atom_uri_list {
									renderer.xdnd_has_uri = true
									break
								}
							}
						}
						xlib.Free(data)
					}
				} else {
					for k in 2 ..= 4 {
						if xlib.Atom(cm.data.l[k]) == renderer.atom_uri_list {
							renderer.xdnd_has_uri = true
							break
						}
					}
				}
			} else if cm.message_type == renderer.atom_xdnd_leave {
				renderer.xdnd_has_uri = false
				renderer.xdnd_source = 0
				renderer.xdnd_reply_due = false
				renderer.drops.hovering = false
			} else if cm.message_type == renderer.atom_xdnd_position {
				src := xlib.Window(cm.data.l[0])
				renderer.xdnd_source = src
				root_x := i32((cm.data.l[2] >> 16) & 0xFFFF)
				root_y := i32(cm.data.l[2] & 0xFFFF)
				wx, wy: i32
				child: xlib.Window
				xlib.TranslateCoordinates(renderer.display, xlib.DefaultRootWindow(renderer.display), renderer.window, root_x, root_y, &wx, &wy, &child)
				renderer.drops.hover_pos = get_mouse_pos(renderer, wx, wy)
				renderer.drops.hovering = renderer.xdnd_has_uri && !dialog_open
				// answered once the ui has seen the position
				renderer.xdnd_target = cm.window
				renderer.xdnd_reply_due = true
			} else if cm.message_type == renderer.atom_xdnd_drop {
				src := xlib.Window(cm.data.l[0])
				renderer.xdnd_source = src
				renderer.xdnd_target = cm.window
				renderer.xdnd_reply_due = false
				renderer.drops.hovering = false
				if !renderer.xdnd_has_uri || dialog_open || !renderer.drops.accept {
					_xdnd_send_finished(renderer, src, false)
					renderer.xdnd_source = 0
				} else {
					ts := xlib.Time(cm.data.l[2]) if cm.data.l[2] != 0 else xlib.CurrentTime
					xlib.ConvertSelection(renderer.display, renderer.atom_xdnd_selection, renderer.atom_uri_list, renderer.atom_xdnd_prop, renderer.window, ts)
					xlib.Flush(renderer.display)
				}
			}

		case .SelectionNotify:
			ev := &event.xselection
			if ev.selection == renderer.atom_xdnd_selection {
				accepted := false
				if ev.property != xlib.None && !dialog_open {
					actual_type: xlib.Atom
					actual_format: i32
					nitems, bytes_after: uint
					data: [^]u8
					if xlib.GetWindowProperty(renderer.display, renderer.window, ev.property, 0, 1 << 20, true, xlib.AnyPropertyType, &actual_type, &actual_format, &nitems, &bytes_after, &data) == 0 && data != nil {
						if actual_format == 8 && nitems > 0 {
							paths := _parse_uri_list(string(data[:nitems]))
							accepted = len(paths) > 0
							_drop_queue_push(&renderer.drops, paths, renderer.drops.hover_pos)
						}
						xlib.Free(data)
					}
				}
				if renderer.xdnd_source != 0 {
					_xdnd_send_finished(renderer, renderer.xdnd_source, accepted)
				}
				renderer.xdnd_source = 0
				renderer.xdnd_has_uri = false
			}

		case .FocusOut:
			// NotifyPointer comes from taking focus, older serials predate SetInputFocus
			if event.xfocus.detail == .NotifyPointer || event.xfocus.serial < renderer.focus_serial do continue
			// their releases go elsewhere
			for key in renderer.held_keys do bridge.input_push(input, bridge.KeyEvent{key = key})
			renderer.held_keys = {}
			if event.xfocus.mode == .NotifyGrab || event.xfocus.mode == .NotifyUngrab do continue
			// editing is already off when we gave focus away ourselves
			if !renderer.editing do continue
			// focus went elsewhere, so ending the edit must not take it back
			renderer.prev_focus = 0
			bridge.input_push(input, bridge.FocusLostEvent{})
		}
	}
}

renderer_resize :: proc(r: bridge.Renderer, width, height: i32) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return

	physical_width := i32(math.round(f32(width) * renderer.scale_factor))
	physical_height := i32(math.round(f32(height) * renderer.scale_factor))
	xlib.ResizeWindow(renderer.display, renderer.window, u32(physical_width), u32(physical_height))
	xlib.Flush(renderer.display)

	resize_internal(renderer, width, height, renderer.scale_factor)
}

_x_cursor_shape :: proc(c: bridge.Cursor) -> xlib.CursorShape {
	switch c {
	case .Default: return .XC_left_ptr
	case .Pointer: return .XC_hand2
	case .ResizeX: return .XC_sb_h_double_arrow
	case .ResizeY: return .XC_sb_v_double_arrow
	case .Text:    return .XC_xterm
	case .Grab:    return .XC_fleur
	}
	return .XC_left_ptr
}

renderer_set_cursor :: proc(r: bridge.Renderer, c: bridge.Cursor) {
	renderer := cast(^GLRenderer)r
	if renderer == nil || renderer.window == 0 do return
	if c == .Default || _dialog_inbox_is_active(renderer.dialogs) {
		xlib.UndefineCursor(renderer.display, renderer.window)
	} else {
		if renderer.cursors[c] == 0 {
			renderer.cursors[c] = xlib.CreateFontCursor(renderer.display, _x_cursor_shape(c))
		}
		xlib.DefineCursor(renderer.display, renderer.window, renderer.cursors[c])
	}
	xlib.Flush(renderer.display)
}

renderer_clipboard_get :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> string {
	renderer := cast(^GLRenderer)r
	if renderer == nil || renderer.window == 0 do return ""
	d := renderer.display
	owner := xlib.GetSelectionOwner(d, renderer.atom_clipboard)
	if owner == xlib.None do return ""
	if owner == renderer.window do return strings.clone(renderer.clipboard_text, alloc)

	xlib.DeleteProperty(d, renderer.window, renderer.atom_prop)
	xlib.ConvertSelection(d, renderer.atom_clipboard, renderer.atom_utf8, renderer.atom_prop, renderer.window, xlib.CurrentTime)
	xlib.Flush(d)

	_clipboard_notify_pred :: proc "c" (display: ^xlib.Display, event: ^xlib.XEvent, ctx: rawptr) -> b32 {
		r := (^GLRenderer)(ctx)
		return event.type == .SelectionNotify && event.xselection.requestor == r.window && event.xselection.selection == r.atom_clipboard
	}

	ev: xlib.XEvent
	deadline := time.tick_now()
	got := false
	for time.duration_milliseconds(time.tick_since(deadline)) < 100 {
		if xlib.CheckIfEvent(d, &ev, _clipboard_notify_pred, renderer) {
			got = ev.xselection.property != xlib.None
			break
		}
		time.sleep(time.Millisecond)
	}
	if !got do return ""

	actual_type: xlib.Atom
	actual_format: i32
	nitems, bytes_after: uint
	data: [^]u8
	status := xlib.GetWindowProperty(d, renderer.window, renderer.atom_prop, 0, 1 << 20, true, xlib.AnyPropertyType, &actual_type, &actual_format, &nitems, &bytes_after, &data)
	if status != 0 || data == nil do return ""
	defer xlib.Free(data)
	if actual_format != 8 || nitems == 0 do return ""
	return strings.clone(string(data[:nitems]), alloc)
}

renderer_clipboard_set :: proc(r: bridge.Renderer, text: string) {
	renderer := cast(^GLRenderer)r
	if renderer == nil || renderer.window == 0 do return
	delete(renderer.clipboard_text)
	renderer.clipboard_text = strings.clone(text)
	xlib.SetSelectionOwner(renderer.display, renderer.atom_clipboard, renderer.window, xlib.CurrentTime)
	xlib.Flush(renderer.display)
}

_hex_val :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0'..='9': return c - '0', true
	case 'a'..='f': return c - 'a' + 10, true
	case 'A'..='F': return c - 'A' + 10, true
	}
	return 0, false
}

_parse_uri_list :: proc(raw: string) -> [dynamic]string {
	paths := make([dynamic]string)
	s := raw
	for line in strings.split_lines_iterator(&s) {
		trimmed := strings.trim_space(line)
		if !strings.has_prefix(trimmed, "file://") do continue
		rest := trimmed[len("file://"):]
		// skip the host in file://localhost/path
		slash := strings.index_byte(rest, '/')
		if slash < 0 do continue
		rest = rest[slash:]
		b := strings.builder_make()
		for i := 0; i < len(rest); {
			if rest[i] == '%' && i + 2 < len(rest) {
				hi, ok1 := _hex_val(rest[i + 1])
				lo, ok2 := _hex_val(rest[i + 2])
				if ok1 && ok2 {
					strings.write_byte(&b, (hi << 4) | lo)
					i += 3
					continue
				}
			}
			strings.write_byte(&b, rest[i])
			i += 1
		}
		append(&paths, strings.to_string(b))
	}
	return paths
}

_xdnd_send_status :: proc(renderer: ^GLRenderer) {
	if !renderer.xdnd_reply_due do return
	renderer.xdnd_reply_due = false
	reply: xlib.XEvent
	reply.type = .ClientMessage
	reply.xclient = {
		type = .ClientMessage,
		display = renderer.display,
		window = renderer.xdnd_source,
		message_type = renderer.atom_xdnd_status,
		format = 32,
	}
	reply.xclient.data.l[0] = int(renderer.xdnd_target)
	if renderer.drops.hovering && renderer.drops.accept {
		reply.xclient.data.l[1] = 1
		reply.xclient.data.l[4] = int(renderer.atom_xdnd_action_copy)
	}
	_x_guard_begin(renderer.display)
	xlib.SendEvent(renderer.display, renderer.xdnd_source, false, {}, &reply)
	_x_guard_end(renderer.display)
}

_xdnd_send_finished :: proc(renderer: ^GLRenderer, source: xlib.Window, accepted: bool) {
	fin: xlib.XEvent
	fin.type = .ClientMessage
	fin.xclient = {
		type = .ClientMessage,
		display = renderer.display,
		window = source,
		message_type = renderer.atom_xdnd_finished,
		format = 32,
	}
	fin.xclient.data.l[0] = int(renderer.xdnd_target)
	if accepted {
		fin.xclient.data.l[1] = 1
		fin.xclient.data.l[2] = int(renderer.atom_xdnd_action_copy)
	}
	_x_guard_begin(renderer.display)
	xlib.SendEvent(renderer.display, source, false, {}, &fin)
	_x_guard_end(renderer.display)
}

LinuxDialogFilter :: struct {
	name: string,
	extensions: []string,
}

LinuxDialogJob :: struct {
	inbox: ^FileDialogInbox,
	id: u32,
	mode: bridge.FileDialogMode,
	tool: string,
	is_zenity: bool,
	title: string,
	directory: string,
	file_name: string,
	default_ext: string,
	filters: []LinuxDialogFilter,
	pick_folders: bool,
	skip_overwrite_prompt: bool,
	logger: runtime.Logger,
	t: ^thread.Thread,
	cancelled: bool,
	done: bool,
}

_linux_zenity_major_cached: int = -1

_linux_dialog_job_free :: proc(job: ^LinuxDialogJob) {
	delete(job.tool)
	delete(job.title)
	delete(job.directory)
	delete(job.file_name)
	delete(job.default_ext)
	for f in job.filters {
		delete(f.name)
		for ext in f.extensions do delete(ext)
		delete(f.extensions)
	}
	delete(job.filters)
	free(job)
}

_linux_sweep_dialog :: proc(renderer: ^GLRenderer) {
	j := renderer.dialog_job
	if j != nil && sync.atomic_load(&j.done) {
		thread.join(j.t)
		thread.destroy(j.t)
		_linux_dialog_job_free(j)
		renderer.dialog_job = nil
	}
}

// not ok if the host reaped our child, status is unknown then
_linux_wait_dialog :: proc(job: ^LinuxDialogJob, pid: posix.pid_t) -> (status: c.int, ok: bool) {
	for !sync.atomic_load(&job.cancelled) {
		if r := posix.waitpid(pid, &status, {.NOHANG}); r != 0 do return status, r == pid
		time.sleep(10 * time.Millisecond)
	}
	posix.killpg(pid, .SIGTERM)
	for _ in 0 ..< 20 {
		if r := posix.waitpid(pid, &status, {.NOHANG}); r != 0 do return status, r == pid
		time.sleep(10 * time.Millisecond)
	}
	posix.killpg(pid, .SIGKILL)
	for {
		r := posix.waitpid(pid, &status, {})
		if r == pid || posix.errno() != .EINTR do return status, r == pid
	}
}

_linux_run_process :: proc(job: ^LinuxDialogJob, argv: []cstring) -> (stdout_s, stderr_s: string, status: c.int, ok: bool) {
	out_fds: [2]posix.FD
	// a fork elsewhere in the host must not hold these open
	if linux.pipe2((^[2]linux.Fd)(&out_fds), {.CLOEXEC}) != .NONE do return "", "", 0, false
	err_fds: [2]posix.FD
	if linux.pipe2((^[2]linux.Fd)(&err_fds), {.CLOEXEC}) != .NONE {
		posix.close(out_fds[0])
		posix.close(out_fds[1])
		return "", "", 0, false
	}

	pid := posix.fork()
	if pid == 0 {
		posix.setpgid(0, 0)
		devnull := posix.open("/dev/null", {})
		if devnull >= 0 {
			posix.dup2(devnull, posix.STDIN_FILENO)
			posix.close(devnull)
		}
		posix.dup2(out_fds[1], posix.STDOUT_FILENO)
		posix.dup2(err_fds[1], posix.STDERR_FILENO)
		posix.close(out_fds[0])
		posix.close(out_fds[1])
		posix.close(err_fds[0])
		posix.close(err_fds[1])
		posix.execvp(argv[0], raw_data(argv))
		posix._exit(127)
	}
	if pid < 0 {
		posix.close(out_fds[0])
		posix.close(out_fds[1])
		posix.close(err_fds[0])
		posix.close(err_fds[1])
		return "", "", 0, false
	}

	posix.close(out_fds[1])
	posix.close(err_fds[1])
	posix.setpgid(pid, pid) // child may not have run yet

	out := strings.builder_make(context.temp_allocator)
	err := strings.builder_make(context.temp_allocator)
	buf: [1024]u8
	out_open := true
	err_open := true

	for !sync.atomic_load(&job.cancelled) && (out_open || err_open) {
		pfds: [2]posix.pollfd
		nfd: posix.nfds_t
		out_idx := -1
		err_idx := -1
		if out_open {
			out_idx = int(nfd)
			pfds[nfd] = {fd = out_fds[0], events = {.IN}}
			nfd += 1
		}
		if err_open {
			err_idx = int(nfd)
			pfds[nfd] = {fd = err_fds[0], events = {.IN}}
			nfd += 1
		}
		if posix.poll(&pfds[0], nfd, 50) <= 0 do continue
		if out_idx >= 0 && pfds[out_idx].revents != {} {
			n := posix.read(out_fds[0], &buf[0], len(buf))
			if n <= 0 {
				out_open = false
			} else {
				strings.write_bytes(&out, buf[:n])
			}
		}
		if err_idx >= 0 && pfds[err_idx].revents != {} {
			n := posix.read(err_fds[0], &buf[0], len(buf))
			if n <= 0 {
				err_open = false
			} else if strings.builder_len(err) < 4096 {
				keep := min(int(n), 4096 - strings.builder_len(err))
				strings.write_bytes(&err, buf[:keep])
			}
		}
	}
	posix.close(out_fds[0])
	posix.close(err_fds[0])

	status, ok = _linux_wait_dialog(job, pid)
	return strings.to_string(out), strings.trim_space(strings.to_string(err)), status, ok
}

@(test)
test_linux_process_exit_status :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	job: LinuxDialogJob
	argv := [?]cstring{"/bin/sh", "-c", "echo hi; exit 1", nil}
	out, _, status, ok := _linux_run_process(&job, argv[:])
	testing.expect(t, ok && out == "hi\n" && posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 1)

	old := posix.signal(.SIGCHLD, auto_cast posix.SIG_IGN)
	defer posix.signal(.SIGCHLD, old)
	_, _, _, ok = _linux_run_process(&job, argv[:])
	testing.expect(t, !ok, "a lost exit status is not success")
}

_linux_zenity_major :: proc(job: ^LinuxDialogJob) -> int {
	cached := sync.atomic_load(&_linux_zenity_major_cached)
	if cached >= 0 do return cached
	argv := [?]cstring{strings.clone_to_cstring(job.tool, context.temp_allocator), "--version", nil}
	out, _, status, ok := _linux_run_process(job, argv[:])
	major := 0
	if ok && posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0 {
		s := strings.trim_space(out)
		if dot := strings.index_byte(s, '.'); dot > 0 do s = s[:dot]
		if v, pok := strconv.parse_int(s); pok && v > 0 do major = v
	}
	if major > 0 do sync.atomic_store(&_linux_zenity_major_cached, major)
	return major
}

_linux_write_glob :: proc(b: ^strings.Builder, ext: string) {
	clean := _dialog_clean_ext(ext)
	if clean == "" {
		strings.write_byte(b, '*')
		return
	}
	strings.write_string(b, "*.")
	strings.write_string(b, clean)
}

_linux_join_start_path :: proc(dir, name: string, pick_folders: bool) -> string {
	if pick_folders {
		if dir == "" do return ""
		if strings.has_suffix(dir, "/") do return dir
		return strings.concatenate({dir, "/"}, context.temp_allocator)
	}
	if dir != "" && name != "" {
		if strings.has_suffix(dir, "/") do return strings.concatenate({dir, name}, context.temp_allocator)
		return strings.concatenate({dir, "/", name}, context.temp_allocator)
	}
	if dir != "" {
		if strings.has_suffix(dir, "/") do return dir
		return strings.concatenate({dir, "/"}, context.temp_allocator)
	}
	return name
}

_linux_file_exists :: proc(path: string) -> bool {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	return posix.access(cpath, {}) == .OK
}

_linux_build_argv :: proc(job: ^LinuxDialogJob, cur_dir, cur_name: string, zenity_major: int) -> [dynamic]cstring {
	argv := make([dynamic]cstring, context.temp_allocator)
	push_arg :: proc(argv: ^[dynamic]cstring, s: string) {
		append(argv, strings.clone_to_cstring(s, context.temp_allocator))
	}

	if job.is_zenity {
		push_arg(&argv, job.tool)
		push_arg(&argv, "--file-selection")
		if job.pick_folders {
			push_arg(&argv, "--directory")
			if job.mode == .OpenMultiple {
				push_arg(&argv, "--multiple")
				push_arg(&argv, "--separator=\n")
			}
		} else {
			switch job.mode {
			case .Open:
			case .OpenMultiple:
				push_arg(&argv, "--multiple")
				push_arg(&argv, "--separator=\n")
			case .Save:
				push_arg(&argv, "--save")
				if !job.skip_overwrite_prompt && zenity_major > 0 && zenity_major < 4 {
					push_arg(&argv, "--confirm-overwrite")
				}
			}
			for f in job.filters {
				fb := strings.builder_make(context.temp_allocator)
				strings.write_string(&fb, "--file-filter=")
				strings.write_string(&fb, f.name if f.name != "" else "Files")
				strings.write_string(&fb, " |")
				if len(f.extensions) == 0 {
					strings.write_string(&fb, " *")
				} else {
					for ext in f.extensions {
						strings.write_byte(&fb, ' ')
						_linux_write_glob(&fb, ext)
					}
				}
				push_arg(&argv, strings.to_string(fb))
			}
		}
		if job.title != "" do push_arg(&argv, fmt.tprintf("--title=%s", job.title))
		start_path := _linux_join_start_path(cur_dir, cur_name, job.pick_folders)
		if start_path != "" do push_arg(&argv, fmt.tprintf("--filename=%s", start_path))
	} else {
		push_arg(&argv, job.tool)
		if job.pick_folders {
			push_arg(&argv, "--getexistingdirectory")
			if cur_dir != "" do push_arg(&argv, cur_dir)
		} else {
			switch job.mode {
			case .Open:
				push_arg(&argv, "--getopenfilename")
			case .OpenMultiple:
				push_arg(&argv, "--getopenfilename")
				push_arg(&argv, "--multiple")
				push_arg(&argv, "--separate-output")
			case .Save:
				push_arg(&argv, "--getsavefilename")
			}
			start_path := _linux_join_start_path(cur_dir, cur_name, false)
			if start_path != "" || len(job.filters) > 0 {
				push_arg(&argv, start_path)
			}
			if len(job.filters) > 0 {
				fb := strings.builder_make(context.temp_allocator)
				for f, fi in job.filters {
					if fi > 0 do strings.write_byte(&fb, '\n')
					strings.write_string(&fb, f.name if f.name != "" else "Files")
					strings.write_string(&fb, " (")
					if len(f.extensions) == 0 {
						strings.write_byte(&fb, '*')
					} else {
						for ext, ei in f.extensions {
							if ei > 0 do strings.write_byte(&fb, ' ')
							_linux_write_glob(&fb, ext)
						}
					}
					strings.write_byte(&fb, ')')
				}
				push_arg(&argv, strings.to_string(fb))
			}
		}
		if job.title != "" {
			push_arg(&argv, "--title")
			push_arg(&argv, job.title)
		}
	}
	append(&argv, nil)
	return argv
}

_linux_confirm_overwrite :: proc(job: ^LinuxDialogJob, path: string) -> (confirmed: bool, ok: bool) {
	base := path
	if slash := strings.last_index_byte(base, '/'); slash >= 0 do base = base[slash + 1:]
	msg := _dialog_overwrite_message(base)
	argv := make([dynamic]cstring, context.temp_allocator)
	push_arg :: proc(argv: ^[dynamic]cstring, s: string) {
		append(argv, strings.clone_to_cstring(s, context.temp_allocator))
	}
	push_arg(&argv, job.tool)
	if job.is_zenity {
		push_arg(&argv, "--question")
		push_arg(&argv, "--no-markup")
		if job.title != "" do push_arg(&argv, fmt.tprintf("--title=%s", job.title))
		push_arg(&argv, fmt.tprintf("--text=%s", msg))
	} else {
		push_arg(&argv, "--warningyesno")
		push_arg(&argv, msg)
		if job.title != "" {
			push_arg(&argv, "--title")
			push_arg(&argv, job.title)
		}
	}
	append(&argv, nil)

	_, stderr_s, status, run_ok := _linux_run_process(job, argv[:])
	if sync.atomic_load(&job.cancelled) do return false, true
	if !run_ok {
		if _dialog_inbox_is_alive(job.inbox) do log.error("file dialog overwrite prompt did not start or its exit status was lost")
		return false, false
	}
	if !posix.WIFEXITED(status) {
		if _dialog_inbox_is_alive(job.inbox) do log.errorf("file dialog overwrite prompt terminated abnormally: %s", stderr_s)
		return false, false
	}
	code := posix.WEXITSTATUS(status)
	if code == 0 do return true, true
	if code == 1 do return false, true
	if _dialog_inbox_is_alive(job.inbox) do log.errorf("file dialog overwrite prompt exited with %d: %s", code, stderr_s)
	return false, false
}

_linux_dialog_thread :: proc(raw: rawptr) {
	job := (^LinuxDialogJob)(raw)
	context.logger = job.logger
	defer {
		_dialog_inbox_release(job.inbox)
		sync.atomic_store(&job.done, true)
	}

	if sync.atomic_load(&job.cancelled) || _dialog_inbox_is_cancelled(job.inbox) {
		_dialog_inbox_finish(job.inbox, job.id, nil, .Cancelled)
		return
	}

	zenity_major := _linux_zenity_major(job) if job.is_zenity && job.mode == .Save else 0
	if sync.atomic_load(&job.cancelled) || _dialog_inbox_is_cancelled(job.inbox) {
		_dialog_inbox_finish(job.inbox, job.id, nil, .Cancelled)
		return
	}

	cur_dir := job.directory
	cur_name := job.file_name
	for {
		free_all(context.temp_allocator)
		argv := _linux_build_argv(job, cur_dir, cur_name, zenity_major)
		out, stderr_s, status, run_ok := _linux_run_process(job, argv[:])

		if sync.atomic_load(&job.cancelled) || _dialog_inbox_is_cancelled(job.inbox) {
			_dialog_inbox_finish(job.inbox, job.id, nil, .Cancelled)
			return
		}
		if !run_ok {
			if _dialog_inbox_is_alive(job.inbox) do log.error("file dialog process did not start or its exit status was lost")
			_dialog_inbox_finish(job.inbox, job.id, nil, .Failed)
			return
		}
		if !posix.WIFEXITED(status) {
			if _dialog_inbox_is_alive(job.inbox) do log.errorf("file dialog terminated by signal: %s", stderr_s)
			_dialog_inbox_finish(job.inbox, job.id, nil, .Failed)
			return
		}
		code := posix.WEXITSTATUS(status)
		if code == 1 {
			_dialog_inbox_finish(job.inbox, job.id, nil, .Cancelled)
			return
		}
		if code != 0 {
			if _dialog_inbox_is_alive(job.inbox) do log.errorf("file dialog exited with code %d: %s", code, stderr_s)
			_dialog_inbox_finish(job.inbox, job.id, nil, .Failed)
			return
		}

		// Strip only the single trailing newline from tool output; preserve spaces
		raw_out := out
		if strings.has_suffix(raw_out, "\n") do raw_out = raw_out[:len(raw_out) - 1]
		if strings.has_suffix(raw_out, "\r") do raw_out = raw_out[:len(raw_out) - 1]

		paths := make([dynamic]string)
		if job.mode == .OpenMultiple {
			rest := raw_out
			for len(rest) > 0 {
				nl := strings.index_byte(rest, '\n')
				item := rest if nl < 0 else rest[:nl]
				if len(item) > 0 do append(&paths, strings.clone(item))
				if nl < 0 do break
				rest = rest[nl + 1:]
			}
		} else if len(raw_out) > 0 {
			append(&paths, strings.clone(raw_out))
		}

		if len(paths) == 0 {
			if _dialog_inbox_is_alive(job.inbox) do log.error("file dialog succeeded with empty output")
			_dialog_inbox_finish(job.inbox, job.id, paths, .Failed)
			return
		}

		if job.mode == .Save {
			final_path, added := _dialog_apply_save_ext(paths[0], job.default_ext)
			delete(paths[0])
			paths[0] = final_path

			need_confirm := !job.skip_overwrite_prompt && (added || (job.is_zenity && zenity_major == 0)) && _linux_file_exists(final_path)
			if need_confirm {
				confirmed, confirm_ok := _linux_confirm_overwrite(job, final_path)
				if sync.atomic_load(&job.cancelled) || _dialog_inbox_is_cancelled(job.inbox) {
					_dialog_inbox_finish(job.inbox, job.id, paths, .Cancelled)
					return
				}
				if !confirm_ok {
					_dialog_inbox_finish(job.inbox, job.id, paths, .Failed)
					return
				}
				if !confirmed {
					// Keep final_path's dir/name for next iteration in persistent temp copies
					prev := strings.clone(final_path)
					_dialog_free_paths(paths)
					if slash := strings.last_index_byte(prev, '/'); slash >= 0 {
						delete(job.directory)
						delete(job.file_name)
						job.directory = strings.clone(prev[:slash + 1])
						job.file_name = strings.clone(prev[slash + 1:])
						cur_dir = job.directory
						cur_name = job.file_name
					}
					delete(prev)
					continue
				}
			}
		}

		_dialog_inbox_finish(job.inbox, job.id, paths, .Accepted)
		return
	}
}

_linux_search_path :: proc(name: string) -> (path: string, found: bool) {
	path_env := string(posix.getenv("PATH"))
	if path_env == "" do path_env = "/usr/bin:/bin:/usr/local/bin"
	rest := path_env
	for len(rest) > 0 {
		colon := strings.index_byte(rest, ':')
		dir := rest if colon < 0 else rest[:colon]
		if dir != "" {
			cand := fmt.tprintf("%s/%s", dir, name)
			if posix.access(strings.clone_to_cstring(cand, context.temp_allocator), {.X_OK}) == .OK {
				return strings.clone(cand), true
			}
		}
		if colon < 0 do break
		rest = rest[colon + 1:]
	}
	return "", false
}

_linux_find_dialog_tool :: proc() -> (tool: string, is_zenity: bool) {
	if p, ok := _linux_search_path("zenity"); ok do return p, true
	if p, ok := _linux_search_path("kdialog"); ok do return p, false
	log.warn("no file dialog backend found (install zenity or kdialog)")
	return "", false
}

_linux_clone_filters :: proc(filters: []bridge.FileFilter) -> []LinuxDialogFilter {
	if len(filters) == 0 do return nil
	out := make([]LinuxDialogFilter, len(filters))
	for f, i in filters {
		exts := make([]string, len(f.extensions))
		for e, j in f.extensions do exts[j] = strings.clone(e)
		out[i] = {name = strings.clone(f.name), extensions = exts}
	}
	return out
}

renderer_file_dialog_open :: proc(r: bridge.Renderer, id: u32, req: bridge.FileDialogRequest) -> bool {
	renderer := cast(^GLRenderer)r
	if renderer == nil || (req.mode == .Save && req.pick_folders) do return false
	_linux_sweep_dialog(renderer)
	tool, is_zenity := _linux_find_dialog_tool()
	if tool == "" do return false
	if !_dialog_inbox_try_begin(renderer.dialogs, id) {
		delete(tool)
		return false
	}
	if renderer.dialog_job != nil {
		thread.join(renderer.dialog_job.t)
		thread.destroy(renderer.dialog_job.t)
		_linux_dialog_job_free(renderer.dialog_job)
		renderer.dialog_job = nil
	}

	job := new(LinuxDialogJob)
	job^ = {
		inbox = renderer.dialogs,
		id = id,
		mode = req.mode,
		tool = tool,
		is_zenity = is_zenity,
		title = strings.clone(req.title),
		directory = strings.clone(req.directory),
		file_name = strings.clone(req.file_name),
		default_ext = strings.clone(_dialog_save_default_ext(req.filters)) if req.mode == .Save else "",
		filters = _linux_clone_filters(req.filters) if !req.pick_folders else nil,
		pick_folders = req.pick_folders,
		skip_overwrite_prompt = req.skip_overwrite_prompt,
		logger = renderer.ctx.logger,
	}
	t := thread.create_and_start_with_data(job, _linux_dialog_thread)
	if t == nil {
		_dialog_inbox_abort(job.inbox)
		_linux_dialog_job_free(job)
		return false
	}
	job.t = t
	renderer.dialog_job = job

	if renderer.editing do renderer_set_keyboard_focus(r, false)
	renderer.held_keys = {}
	if renderer.window != 0 {
		xlib.UndefineCursor(renderer.display, renderer.window)
		xlib.Flush(renderer.display)
	}
	if renderer.input != nil do bridge.input_push(renderer.input, bridge.FocusLostEvent{})
	return true
}

renderer_file_dialog_poll :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> (id: u32, paths: []string, status: bridge.FileDialogStatus, ok: bool) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return 0, nil, {}, false
	_linux_sweep_dialog(renderer)
	return _dialog_inbox_poll(renderer.dialogs, alloc)
}

renderer_file_dialog_active :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return false
	_linux_sweep_dialog(renderer)
	return _dialog_inbox_is_active(renderer.dialogs)
}

renderer_file_drop_poll :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> (paths: []string, pos: bridge.Vec2f, ok: bool) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return nil, {}, false
	return _drop_queue_poll(&renderer.drops, alloc)
}

renderer_file_drop_hover :: proc(r: bridge.Renderer) -> (pos: bridge.Vec2f, hovering: bool) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return {}, false
	return renderer.drops.hover_pos, renderer.drops.hovering
}

renderer_file_drop_accept :: proc(r: bridge.Renderer, accept: bool) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	renderer.drops.accept = accept
	_xdnd_send_status(renderer)
}

@(private="file")
resize_internal :: proc(renderer: ^GLRenderer, logical_width, logical_height: i32, scale_factor: f32) {
	renderer.logical_width = logical_width
	renderer.logical_height = logical_height
	renderer.scale_factor = scale_factor
	renderer.physical_width = i32(math.round(f32(logical_width) * scale_factor))
	renderer.physical_height = i32(math.round(f32(logical_height) * scale_factor))

	renderer.uniforms.proj_matrix = linalg.matrix_ortho3d_f32(0, f32(logical_width), f32(logical_height), 0, -1, 1)
	renderer.uniforms.dims = {f32(logical_width), f32(logical_height)}
}

renderer_get_size :: proc(r: bridge.Renderer) -> bridge.RendererSize {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return {}
	return bridge.RendererSize{
		logical_width = renderer.logical_width,
		logical_height = renderer.logical_height,
		scale_factor = renderer.scale_factor,
		physical_width = renderer.physical_width,
		physical_height = renderer.physical_height,
	}
}

// Texture management

renderer_create_texture :: proc(r: bridge.Renderer, width, height: u32, format: bridge.PixelFormat) -> bridge.TextureHandle {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return bridge.INVALID_TEXTURE
	make_current(renderer)
	return create_texture_internal(renderer, width, height, format)
}

@(private="file")
create_texture_internal :: proc(renderer: ^GLRenderer, width, height: u32, format: bridge.PixelFormat) -> bridge.TextureHandle {
	slot: u32 = 0
	for i in 1..<u32(bridge.MAX_TEXTURES) {
		if !renderer.textures[i].in_use {
			slot = i
			break
		}
	}
	if slot == 0 do return bridge.INVALID_TEXTURE

	internal_format: i32
	pixel_format: u32
	switch format {
	case .RGBA8:
		internal_format = gl.RGBA8
		pixel_format = gl.RGBA
	case .R8:
		internal_format = gl.R8
		pixel_format = gl.RED
	}

	texture: u32
	gl.GenTextures(1, &texture)
	gl.BindTexture(gl.TEXTURE_2D, texture)
	gl.TexImage2D(gl.TEXTURE_2D, 0, internal_format, i32(width), i32(height), 0, pixel_format, gl.UNSIGNED_BYTE, nil)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)

	renderer.textures[slot] = TextureSlot{
		texture = texture,
		width = width,
		height = height,
		format = format,
		in_use = true,
	}

	return bridge.TextureHandle(slot)
}

renderer_destroy_texture :: proc(r: bridge.Renderer, handle: bridge.TextureHandle) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	if handle == bridge.INVALID_TEXTURE do return
	if u32(handle) >= bridge.MAX_TEXTURES do return

	slot := &renderer.textures[handle]
	if slot.in_use {
		make_current(renderer)
		gl.DeleteTextures(1, &slot.texture)
		slot^ = {}
	}
}

renderer_upload_texture :: proc(r: bridge.Renderer, handle: bridge.TextureHandle, pixels: []u8) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	make_current(renderer)
	upload_texture_internal(renderer, handle, pixels)
}

@(private="file")
upload_texture_internal :: proc(renderer: ^GLRenderer, handle: bridge.TextureHandle, pixels: []u8) {
	if handle == bridge.INVALID_TEXTURE do return
	if u32(handle) >= bridge.MAX_TEXTURES do return

	slot := &renderer.textures[handle]
	if !slot.in_use || slot.texture == 0 do return

	pixel_format: u32 = slot.format == .RGBA8 ? gl.RGBA : gl.RED

	// R8 rows aren't 4-byte aligned
	gl.PixelStorei(gl.UNPACK_ALIGNMENT, 1)
	gl.BindTexture(gl.TEXTURE_2D, slot.texture)
	gl.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, i32(slot.width), i32(slot.height), pixel_format, gl.UNSIGNED_BYTE, raw_data(pixels))
}

renderer_get_white_texture :: proc(r: bridge.Renderer) -> bridge.TextureHandle {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return bridge.INVALID_TEXTURE
	return renderer.white_texture
}

// Frame rendering

// Drain input and sync parent window size before UI layout/draw
renderer_poll :: proc(r: bridge.Renderer) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return

	process_events(renderer)

	parent_attribs: xlib.XWindowAttributes
	xlib.GetWindowAttributes(renderer.display, renderer.parent_window, &parent_attribs)
	parent_width := parent_attribs.width
	parent_height := parent_attribs.height
	if parent_width > 0 && parent_height > 0 {
		if parent_width != renderer.physical_width || parent_height != renderer.physical_height {
			xlib.ResizeWindow(renderer.display, renderer.window, u32(parent_width), u32(parent_height))
			xlib.Flush(renderer.display)

			scale_factor := renderer.scale_factor
			logical_width := i32(math.round(f32(parent_width) / scale_factor))
			logical_height := i32(math.round(f32(parent_height) / scale_factor))
			resize_internal(renderer, logical_width, logical_height, scale_factor)
			renderer.physical_width = parent_width
			renderer.physical_height = parent_height
		}
	}
}

renderer_begin_frame :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return false

	make_current(renderer)
	return true
}

renderer_end_frame :: proc(r: bridge.Renderer) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return

	_xdnd_send_status(renderer) // the ui may not have asked for drops
	glXSwapBuffers(renderer.display, renderer.window)
}

renderer_upload_instances :: proc(r: bridge.Renderer, instances: []bridge.DrawInstance) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	if len(instances) == 0 do return

	// Respecifying the whole store orphans last frame's buffer instead of stalling on it
	gl.BindBuffer(gl.ARRAY_BUFFER, renderer.instance_buffer)
	gl.BufferData(gl.ARRAY_BUFFER, len(instances) * size_of(bridge.DrawInstance), raw_data(instances), gl.STREAM_DRAW)
}

renderer_begin_pass :: proc(r: bridge.Renderer, clear_color: bridge.ColorF32) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return

	// physical pixels
	gl.Viewport(0, 0, renderer.physical_width, renderer.physical_height)

	// Scissor also clips the clear
	gl.Disable(gl.SCISSOR_TEST)
	gl.ClearColor(clear_color.r, clear_color.g, clear_color.b, clear_color.a)
	gl.Clear(gl.COLOR_BUFFER_BIT)
	gl.Enable(gl.SCISSOR_TEST)

	gl.UseProgram(renderer.program)
	gl.BindVertexArray(renderer.vao)
	gl.BindBufferBase(gl.UNIFORM_BUFFER, 0, renderer.uniform_buffer)

	gl.Enable(gl.BLEND)
}

renderer_end_pass :: proc(r: bridge.Renderer) {
	// Nothing needed for immediate context
}

renderer_draw :: proc(r: bridge.Renderer, cmd: bridge.DrawCommand) {
	renderer := cast(^GLRenderer)r
	if renderer == nil do return
	if cmd.instance_count == 0 do return

	if cmd.scissor.w > 0 && cmd.scissor.h > 0 {
		// GL scissor origin is bottom-left
		bottom := cmd.scissor.y + cmd.scissor.h
		gl.Scissor(cmd.scissor.x, renderer.physical_height - bottom, cmd.scissor.w, cmd.scissor.h)
	} else {
		gl.Scissor(0, 0, renderer.physical_width, renderer.physical_height)
	}

	switch cmd.blend {
	case .Normal:
		gl.BlendEquation(gl.FUNC_ADD)
		gl.BlendFuncSeparate(gl.ONE, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
	case .Additive:
		gl.BlendEquation(gl.FUNC_ADD)
		gl.BlendFuncSeparate(gl.ONE, gl.ONE, gl.ONE, gl.ONE)
	case .Multiply:
		gl.BlendEquation(gl.FUNC_ADD)
		gl.BlendFuncSeparate(gl.DST_COLOR, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
	case .Max:
		// Factors are ignored for MAX
		gl.BlendEquation(gl.MAX)
	}

	renderer.uniforms.single_channel_texture = cmd.single_channel_texture ? 1 : 0
	gl.BindBuffer(gl.UNIFORM_BUFFER, renderer.uniform_buffer)
	gl.BufferSubData(gl.UNIFORM_BUFFER, 0, size_of(bridge.UniformBuffer), &renderer.uniforms)

	texture_handle := cmd.texture
	if texture_handle == bridge.INVALID_TEXTURE {
		texture_handle = renderer.white_texture
	}

	if u32(texture_handle) < bridge.MAX_TEXTURES {
		slot := &renderer.textures[texture_handle]
		if slot.in_use {
			gl.ActiveTexture(gl.TEXTURE0)
			gl.BindTexture(gl.TEXTURE_2D, slot.texture)
		}
	}

	// GL 3.3 has no base instance, so point the attributes at this batch instead
	gl.BindBuffer(gl.ARRAY_BUFFER, renderer.instance_buffer)
	point_instance_attribs(uintptr(cmd.instance_offset) * size_of(bridge.DrawInstance))

	gl.DrawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, i32(cmd.instance_count))
}

// Pipeline creation

@(private="file")
InstanceAttribKind :: enum {
	Float,
	Normalized, // u8 -> 0..1
	Integer,
}

@(private="file")
InstanceAttrib :: struct {
	components: i32,
	type: u32,
	kind: InstanceAttribKind,
	offset: uintptr,
}

@(private="file")
instance_attribs := [?]InstanceAttrib{
	{2, gl.FLOAT, .Float, offset_of(bridge.DrawInstance, pos0)},
	{2, gl.FLOAT, .Float, offset_of(bridge.DrawInstance, pos1)},
	{2, gl.FLOAT, .Float, offset_of(bridge.DrawInstance, uv0)},
	{2, gl.FLOAT, .Float, offset_of(bridge.DrawInstance, uv1)},
	{4, gl.UNSIGNED_BYTE, .Normalized, offset_of(bridge.DrawInstance, color)},
	{4, gl.UNSIGNED_BYTE, .Normalized, offset_of(bridge.DrawInstance, border_color)},
	{2, gl.FLOAT, .Float, offset_of(bridge.DrawInstance, border_width)}, // border_width, shape_param
	{2, gl.FLOAT, .Float, offset_of(bridge.DrawInstance, extra0)}, // extra0, extra1
	{4, gl.UNSIGNED_BYTE, .Integer, offset_of(bridge.DrawInstance, mode)}, // mode, flags, 2 spare bytes
}

@(private="file")
point_instance_attribs :: proc(base_offset: uintptr) {
	stride := i32(size_of(bridge.DrawInstance))
	for attrib, i in instance_attribs {
		switch attrib.kind {
		case .Integer:
			gl.VertexAttribIPointer(u32(i), attrib.components, attrib.type, stride, base_offset + attrib.offset)
		case .Normalized:
			gl.VertexAttribPointer(u32(i), attrib.components, attrib.type, true, stride, base_offset + attrib.offset)
		case .Float:
			gl.VertexAttribPointer(u32(i), attrib.components, attrib.type, false, stride, base_offset + attrib.offset)
		}
	}
}

@(private="file")
compile_shader :: proc(stage: u32, define: string) -> (shader: u32, ok: bool) {
	sources := [2]cstring{fmt.ctprintf("#version 330 core\n#define %s 1\n", define), cstring(raw_data(shader_source))}
	lengths := [2]i32{-1, i32(len(shader_source))}

	shader = gl.CreateShader(stage)
	gl.ShaderSource(shader, 2, &sources[0], &lengths[0])
	gl.CompileShader(shader)

	status: i32
	gl.GetShaderiv(shader, gl.COMPILE_STATUS, &status)
	if status == 0 {
		info: [4096]u8
		info_len: i32
		gl.GetShaderInfoLog(shader, len(info), &info_len, &info[0])
		log.errorf("%s shader compile error: %s", define, string(info[:info_len]))
		gl.DeleteShader(shader)
		return 0, false
	}
	return shader, true
}

@(private="file")
create_pipeline :: proc(renderer: ^GLRenderer) -> bool {
	vs := compile_shader(gl.VERTEX_SHADER, "VERTEX") or_return
	defer gl.DeleteShader(vs)
	fs := compile_shader(gl.FRAGMENT_SHADER, "FRAGMENT") or_return
	defer gl.DeleteShader(fs)

	renderer.program = gl.CreateProgram()
	gl.AttachShader(renderer.program, vs)
	gl.AttachShader(renderer.program, fs)
	gl.LinkProgram(renderer.program)

	status: i32
	gl.GetProgramiv(renderer.program, gl.LINK_STATUS, &status)
	if status == 0 {
		info: [4096]u8
		info_len: i32
		gl.GetProgramInfoLog(renderer.program, len(info), &info_len, &info[0])
		log.errorf("Shader link error: %s", string(info[:info_len]))
		return false
	}

	gl.UniformBlockBinding(renderer.program, gl.GetUniformBlockIndex(renderer.program, "UniformBuffer"), 0)
	gl.UseProgram(renderer.program)
	gl.Uniform1i(gl.GetUniformLocation(renderer.program, "tex"), 0)

	gl.GenVertexArrays(1, &renderer.vao)
	gl.BindVertexArray(renderer.vao)

	gl.GenBuffers(1, &renderer.instance_buffer)
	gl.BindBuffer(gl.ARRAY_BUFFER, renderer.instance_buffer)
	for _, i in instance_attribs {
		gl.EnableVertexAttribArray(u32(i))
		gl.VertexAttribDivisor(u32(i), 1)
	}
	point_instance_attribs(0)

	gl.GenBuffers(1, &renderer.uniform_buffer)
	gl.BindBuffer(gl.UNIFORM_BUFFER, renderer.uniform_buffer)
	gl.BufferData(gl.UNIFORM_BUFFER, size_of(bridge.UniformBuffer), nil, gl.DYNAMIC_DRAW)

	return true
}
