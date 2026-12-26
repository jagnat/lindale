package platform_specific

import "base:runtime"
import "core:log"
import "core:math/linalg"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:sys/posix"

import F "vendor:darwin/AppKit"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

import "base:intrinsics"

import "../bridge"

foreign import ObjCRuntime "system:objc"
foreign import libsystem "system:System"

ObjCSuper :: struct {
	receiver:    ^intrinsics.objc_object,
	super_class: ^intrinsics.objc_class,
}

foreign ObjCRuntime {
	objc_msgSendSuper2 :: proc "c" (super: rawptr, op: ^intrinsics.objc_selector, #c_vararg args: ..any) -> ^intrinsics.objc_object ---
}

DlInfo :: struct {
	fname: cstring,
	fbase: rawptr,
	sname: cstring,
	saddr: rawptr,
}

foreign libsystem {
	_NSConcreteStackBlock: intrinsics.objc_class
	dladdr :: proc "c" (addr: rawptr, info: ^DlInfo) -> i32 ---
}

// Minimal bindings (not in Odin's vendor libs)
@(objc_class="NSTrackingArea")
NSTrackingArea :: struct { using _: intrinsics.objc_object }
@(objc_class="NSCursor")
NSCursor :: struct { using _: intrinsics.objc_object }
@(objc_class="NSPasteboard")
NSPasteboard :: struct { using _: intrinsics.objc_object }
@(objc_class="NSSavePanel")
NSSavePanel :: struct { using _: intrinsics.objc_object }
@(objc_class="NSOpenPanel")
NSOpenPanel :: struct { using _: NSSavePanel }
@(objc_class="NSURL")
NSURL :: struct { using _: intrinsics.objc_object }
@(objc_class="NSArray")
NSArray :: struct { using _: intrinsics.objc_object }
@(objc_class="NSMutableArray")
NSMutableArray :: struct { using _: NSArray }
@(objc_class="NSObject")
NSObject :: struct { using _: intrinsics.objc_object }

shader_source := #load("shader.metal")

TextureSlot :: struct {
	texture: ^MTL.Texture,
	width: u32,
	height: u32,
	format: bridge.PixelFormat,
	in_use: bool,
}

// The CPU fills one slot while the GPU may still be reading the other
FRAMES_IN_FLIGHT :: 2

FrameSlot :: struct {
	instance_buffer: ^MTL.Buffer,
	instance_capacity: u32,
	command_buffer: ^MTL.CommandBuffer, // last reader of instance_buffer, retained until it completes
}

// Metal renderer state - coupled with the view
MetalRenderer :: struct {
	view: ^LindaleMetalView,
	prev_responder: ^F.Responder,
	layer: ^CA.MetalLayer,
	device: ^MTL.Device,
	command_queue: ^MTL.CommandQueue,
	pipelines: [bridge.BlendMode]^MTL.RenderPipelineState,

	frame_slots: [FRAMES_IN_FLIGHT]FrameSlot,
	frame_slot: int,

	uniforms: bridge.UniformBuffer,

	textures: [bridge.MAX_TEXTURES]TextureSlot,
	next_texture_slot: u32,
	sampler: ^MTL.SamplerState,

	// Current frame state
	command_buffer: ^MTL.CommandBuffer,
	render_encoder: ^MTL.RenderCommandEncoder,
	current_drawable: ^CA.MetalDrawable,

	// logical = points for UI, physical = actual pixels
	logical_width: i32,
	logical_height: i32,
	scale_factor: f32,
	physical_width: i32,
	physical_height: i32,

	// For solid color rendering
	white_texture: bridge.TextureHandle,

	dialogs: ^FileDialogInbox,
	active_panel: ^NSSavePanel,
	drops: FileDropQueue,
	logger: runtime.Logger,
}

// Obj-C class names are a process-global namespace. Suffix with random ID
// when registering the class, a duplicate registration crashes the host
METAL_VIEW_CLASS :: "LindaleMetalView_" + string(bridge.BUILD_ID)

// NSView subclass with CAMetalLayer
@(objc_implement,
	objc_class            = METAL_VIEW_CLASS,
	objc_superclass       = F.View,
	objc_ivar             = LindaleMetalViewVar,
	objc_context_provider = lindale_metal_view_get_context,
)
LindaleMetalView :: struct {
	using _: F.View,
}

LindaleMetalViewVar :: struct {
	ctx: runtime.Context,
	input: ^bridge.InputQueue,
	drops: ^FileDropQueue,
	dialogs: ^FileDialogInbox,
	editing: bool, // keys go to the host otherwise
	host_key_time: F.TimeInterval,
	taken_key: i32, // key code of the last press if we took it, or -1
	cursor: bridge.Cursor,
	on_repaint: proc "c" (data: rawptr, force: bool),
	on_repaint_data: rawptr,
}

lindale_metal_view_get_context :: proc "c" (self: ^LindaleMetalViewVar) -> runtime.Context {
	return self.ctx
}

@(objc_type=LindaleMetalView, objc_name="initWithFrameAndContext")
lindale_metal_view_init_with_frame_and_context :: proc "c" (self: ^LindaleMetalView, frame: F.Rect, ctx: runtime.Context) -> ^LindaleMetalView {
	intrinsics.objc_send(nil, self, "initWithFrame:", frame)
	self.ctx = ctx
	self.input = nil
	self.editing = false
	self.host_key_time = 0
	self.taken_key = -1
	self.on_repaint = nil
	self.on_repaint_data = nil
	return self
}

_mac_dialog_open :: proc(self: ^LindaleMetalView) -> bool {
	return _dialog_inbox_is_active(self.dialogs)
}

_mac_bring_panel_front :: proc(self: ^LindaleMetalView) {
	if self.dialogs == nil do return
	panel: ^NSSavePanel
	sync.mutex_lock(&self.dialogs.mu)
	if renderer := cast(^MetalRenderer)self.dialogs.renderer; renderer != nil && renderer.active_panel != nil {
		panel = intrinsics.objc_send(^NSSavePanel, renderer.active_panel, "retain")
	}
	sync.mutex_unlock(&self.dialogs.mu)
	if panel != nil {
		intrinsics.objc_send(nil, panel, "makeKeyAndOrderFront:", rawptr(nil))
		F.Beep()
		intrinsics.objc_send(nil, panel, "release")
	}
}

@(objc_type=LindaleMetalView, objc_implement)
LindaleMetalView_acceptsFirstResponder :: proc (self: ^LindaleMetalView) -> F.BOOL {
	return self.editing && !_mac_dialog_open(self)
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="acceptsFirstMouse:")
LindaleMetalView_acceptsFirstMouse :: proc (self: ^LindaleMetalView, event: ^F.Event) -> F.BOOL {
	return true
}

@(objc_type=LindaleMetalView, objc_implement)
LindaleMetalView_resignFirstResponder :: proc (self: ^LindaleMetalView) -> F.BOOL {
	// editing is already off when we gave focus away ourselves
	if self.input != nil && self.editing do bridge.input_push(self.input, bridge.FocusLostEvent{})
	return true
}

_send_input :: proc (self: ^LindaleMetalView, e: bridge.InputEvent) {
	if self.input == nil do return
	bridge.input_push(self.input, e)
	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data, false)
}

_view_super_event :: proc (self: ^LindaleMetalView, sel: ^intrinsics.objc_selector, event: ^F.Event) {
	cls := intrinsics.objc_send(^intrinsics.objc_class, self, "class")
	sup := ObjCSuper{auto_cast self, cls}
	// a variadic call passes arguments wrong on arm64
	(proc "c" (^ObjCSuper, ^intrinsics.objc_selector, ^F.Event))(objc_msgSendSuper2)(&sup, sel, event)
}

_mac_key :: proc (event: ^F.Event) -> (bridge.Key, bool) {
	#partial switch F.kVK(event->keyCode()) {
	case .Escape: return .Escape, true
	case .Return, .ANSI_KeypadEnter: return .Enter, true
	case .Tab: return .Tab, true
	case .Delete: return .Backspace, true
	case .ForwardDelete: return .Delete, true
	case .LeftArrow: return .Left, true
	case .RightArrow: return .Right, true
	case .UpArrow: return .Up, true
	case .DownArrow: return .Down, true
	case .Home: return .Home, true
	case .End: return .End, true
	case .PageUp: return .PageUp, true
	case .PageDown: return .PageDown, true
	}
	// by character, key codes ignore the keyboard layout
	if chars := event->charactersIgnoringModifiers(); chars != nil {
		for r in chars->odinString() do return bridge.letter_key(r)
	}
	return {}, false
}

_mac_took_host_key :: proc (self: ^LindaleMetalView, event: ^F.Event) -> bool {
	return self.host_key_time != 0 && event->timestamp() == self.host_key_time
}

// repeats of a key that ended the edit or closed a popup would reach the host
_mac_is_leftover_repeat :: proc (self: ^LindaleMetalView, event: ^F.Event) -> bool {
	return !self.editing && event->isARepeat() && self.taken_key == i32(event->keyCode())
}

// held since before the edit
_mac_is_host_repeat :: proc (self: ^LindaleMetalView, event: ^F.Event) -> bool {
	return event->isARepeat() && self.taken_key != i32(event->keyCode())
}

// to the host unless editing
@(objc_type=LindaleMetalView, objc_implement, objc_selector="keyDown:")
LindaleMetalView_keyDown :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_took_host_key(self, event) || _mac_is_leftover_repeat(self, event) do return
	// command shortcuts stay with the menus
	if self.input == nil || !self.editing || _mac_dialog_open(self) || .Command in event->modifierFlags() || _mac_is_host_repeat(self, event) {
		_view_super_event(self, intrinsics.objc_find_selector("keyDown:"), event)
		return
	}
	key, ok := _mac_key(event)
	chars := event->characters()
	text := chars->odinString() if chars != nil else ""
	is_function_key :: proc(r: rune) -> bool { return r >= 0xF700 && r <= 0xF8FF }
	if !ok {
		for r in text do if is_function_key(r) {
			_view_super_event(self, intrinsics.objc_find_selector("keyDown:"), event)
			return
		}
	}
	self.taken_key = i32(event->keyCode())
	if ok do bridge.input_push(self.input, bridge.KeyEvent{key, true, event->isARepeat(), view_get_modifiers(event)})
	for r in text do if !is_function_key(r) do bridge.input_push(self.input, bridge.TextEvent{r})
	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data, false)
}

// called without focus too
@(objc_type=LindaleMetalView, objc_implement, objc_selector="performKeyEquivalent:")
LindaleMetalView_performKeyEquivalent :: proc (self: ^LindaleMetalView, event: ^F.Event) -> F.BOOL {
	if self.input == nil || _mac_dialog_open(self) || event->type() != .KeyDown do return false
	if _mac_took_host_key(self, event) || _mac_is_leftover_repeat(self, event) do return true
	if !event->isARepeat() do self.taken_key = -1
	key, ok := _mac_key(event)
	if !ok do return false
	mods := view_get_modifiers(event)
	take: bool
	#partial switch key {
	case .Escape: take = !self.editing && self.input.wants_escape && !event->isARepeat()
	case .A, .C, .V, .X, .Z, .Left, .Right, .Up, .Down, .Backspace, .Delete: take = self.editing && (mods == {.Super} || mods == {.Super, .Shift})
	}
	if !take do return false
	self.taken_key = i32(event->keyCode())
	bridge.input_push(self.input, bridge.KeyEvent{key, true, event->isARepeat(), mods})
	// no key up arrives while command is held
	_send_input(self, bridge.KeyEvent{key = key, mods = mods})
	return true
}

// always clear down or keys stick
@(objc_type=LindaleMetalView, objc_implement, objc_selector="keyUp:")
LindaleMetalView_keyUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) {
		_view_super_event(self, intrinsics.objc_find_selector("keyUp:"), event)
		return
	}
	editing := self.editing
	if key, ok := _mac_key(event); ok do _send_input(self, bridge.KeyEvent{key = key, mods = view_get_modifiers(event)})
	if !editing || self.taken_key != i32(event->keyCode()) do _view_super_event(self, intrinsics.objc_find_selector("keyUp:"), event)
}

@(objc_type=LindaleMetalView, objc_implement)
LindaleMetalView_wantsUpdateLayer :: proc (self: ^LindaleMetalView) -> F.BOOL {
	return true
}

@(objc_type=LindaleMetalView, objc_implement)
LindaleMetalView_isFlipped :: proc (self: ^LindaleMetalView) -> F.BOOL {
	return true
}

_mac_cursor :: proc(c: bridge.Cursor) -> ^NSCursor {
	switch c {
	case .Default: return intrinsics.objc_send(^NSCursor, NSCursor, "arrowCursor")
	case .Pointer: return intrinsics.objc_send(^NSCursor, NSCursor, "pointingHandCursor")
	case .ResizeX: return intrinsics.objc_send(^NSCursor, NSCursor, "resizeLeftRightCursor")
	case .ResizeY: return intrinsics.objc_send(^NSCursor, NSCursor, "resizeUpDownCursor")
	case .Text:    return intrinsics.objc_send(^NSCursor, NSCursor, "IBeamCursor")
	case .Grab:    return intrinsics.objc_send(^NSCursor, NSCursor, "closedHandCursor")
	}
	return intrinsics.objc_send(^NSCursor, NSCursor, "arrowCursor")
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="cursorUpdate:")
LindaleMetalView_cursorUpdate :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	c := bridge.Cursor.Default if _mac_dialog_open(self) else self.cursor
	intrinsics.objc_send(nil, _mac_cursor(c), "set")
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="draggingEntered:")
LindaleMetalView_draggingEntered :: proc (self: ^LindaleMetalView, sender: ^NSObject) -> F.UInteger {
	return _mac_drag_hover(self, sender)
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="draggingUpdated:")
LindaleMetalView_draggingUpdated :: proc (self: ^LindaleMetalView, sender: ^NSObject) -> F.UInteger {
	return _mac_drag_hover(self, sender)
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="draggingExited:")
LindaleMetalView_draggingExited :: proc (self: ^LindaleMetalView, sender: ^NSObject) {
	if self.drops != nil do self.drops.hovering = false
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="draggingEnded:")
LindaleMetalView_draggingEnded :: proc (self: ^LindaleMetalView, sender: ^NSObject) {
	if self.drops != nil do self.drops.hovering = false
}

_mac_drag_hover :: proc(self: ^LindaleMetalView, sender: ^NSObject) -> F.UInteger {
	if self.drops == nil do return 0
	self.drops.hovering = !_mac_dialog_open(self)
	if !self.drops.hovering do return 0
	loc := intrinsics.objc_send(F.Point, sender, "draggingLocation")
	pt := intrinsics.objc_send(F.Point, self, "convertPoint:fromView:", loc, rawptr(nil))
	self.drops.hover_pos = {f32(pt.x), f32(pt.y)}
	return 1 if self.drops.accept else 0 // NSDragOperationCopy
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="performDragOperation:")
LindaleMetalView_performDragOperation :: proc (self: ^LindaleMetalView, sender: ^NSObject) -> F.BOOL {
	if self.drops == nil do return false
	_mac_drag_hover(self, sender)
	// a fresh answer for where it was dropped
	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data, true)
	accepted := _mac_drag_hover(self, sender) != 0
	self.drops.hovering = false
	if !accepted do return false
	pb := intrinsics.objc_send(^NSPasteboard, sender, "draggingPasteboard")
	if pb == nil do return false
	url_cls := intrinsics.objc_find_class("NSURL")
	classes := intrinsics.objc_send(^NSArray, NSArray, "arrayWithObject:", url_cls)
	urls := intrinsics.objc_send(^NSArray, pb, "readObjectsForClasses:options:", classes, rawptr(nil))
	if urls == nil do return false
	count := int(intrinsics.objc_send(F.UInteger, urls, "count"))
	if count == 0 do return false

	paths := make([dynamic]string, 0, count)
	for i in 0 ..< count {
		url := intrinsics.objc_send(^NSURL, urls, "objectAtIndex:", F.UInteger(i))
		if url == nil || !intrinsics.objc_send(F.BOOL, url, "isFileURL") do continue
		p := intrinsics.objc_send(^F.String, url, "path")
		if p == nil do continue
		append(&paths, strings.clone(p->odinString()))
	}
	if len(paths) == 0 {
		delete(paths)
		return false
	}
	_drop_queue_push(self.drops, paths, self.drops.hover_pos)
	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data, false)
	return true
}

@(private)
view_get_mouse_pos :: proc(view: ^LindaleMetalView, event: ^F.Event) -> bridge.Vec2f {
	loc := intrinsics.objc_send(F.Point, event, "locationInWindow")
	pt := intrinsics.objc_send(F.Point, view, "convertPoint:fromView:", loc, rawptr(nil))
	return {f32(pt.x), f32(pt.y)}
}

@(private)
view_get_modifiers :: proc(event: ^F.Event) -> bridge.KeyModifierSet {
	flags := event->modifierFlags()
	mods: bridge.KeyModifierSet
	if .Shift in flags do mods += {.Shift}
	if .Control in flags do mods += {.Ctrl}
	if .Option in flags do mods += {.Alt}
	if .Command in flags do mods += {.Super}
	return mods
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseDown:")
LindaleMetalView_mouseDown :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) {
		_mac_bring_panel_front(self)
		return
	}
	_send_input(self, bridge.MouseButtonEvent{.Left, true, event->clickCount() >= 2, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseUp:")
LindaleMetalView_mouseUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseButtonEvent{.Left, false, false, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseDragged:")
LindaleMetalView_mouseDragged :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseMoveEvent{view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseMoved:")
LindaleMetalView_mouseMoved :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseMoveEvent{view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseExited:")
LindaleMetalView_mouseExited :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseMoveEvent{{-1, -1}, view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="rightMouseDown:")
LindaleMetalView_rightMouseDown :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) {
		_mac_bring_panel_front(self)
		return
	}
	_send_input(self, bridge.MouseButtonEvent{.Right, true, event->clickCount() >= 2, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="rightMouseUp:")
LindaleMetalView_rightMouseUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseButtonEvent{.Right, false, false, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="rightMouseDragged:")
LindaleMetalView_rightMouseDragged :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseMoveEvent{view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

_mac_is_middle :: proc (event: ^F.Event) -> bool {
	return event->buttonNumber() == 2
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="otherMouseDown:")
LindaleMetalView_otherMouseDown :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if !_mac_is_middle(event) {
		_view_super_event(self, intrinsics.objc_find_selector("otherMouseDown:"), event)
		return
	}
	if _mac_dialog_open(self) {
		_mac_bring_panel_front(self)
		return
	}
	_send_input(self, bridge.MouseButtonEvent{.Middle, true, event->clickCount() >= 2, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="otherMouseUp:")
LindaleMetalView_otherMouseUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if !_mac_is_middle(event) {
		_view_super_event(self, intrinsics.objc_find_selector("otherMouseUp:"), event)
		return
	}
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseButtonEvent{.Middle, false, false, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="otherMouseDragged:")
LindaleMetalView_otherMouseDragged :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	_send_input(self, bridge.MouseMoveEvent{view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="scrollWheel:")
LindaleMetalView_scrollWheel :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	if _mac_dialog_open(self) do return
	dx := intrinsics.objc_send(F.Float, event, "scrollingDeltaX")
	dy := intrinsics.objc_send(F.Float, event, "scrollingDeltaY")
	// trackpads report points, mouse wheels report lines
	scale := f32(1) if intrinsics.objc_send(F.BOOL, event, "hasPreciseScrollingDeltas") else bridge.SCROLL_LINE_PIXELS
	delta := bridge.Vec2f{f32(dx), f32(dy)} * scale
	_send_input(self, bridge.MouseWheelEvent{delta, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="setFrameSize:")
LindaleMetalView_setFrameSize :: proc (self: ^LindaleMetalView, new_size: F.Size) {
	cls := intrinsics.objc_send(^intrinsics.objc_class, self, "class")
	sup := ObjCSuper{auto_cast self, cls}
	sel := intrinsics.objc_find_selector("setFrameSize:")
	(proc "c" (^ObjCSuper, ^intrinsics.objc_selector, F.Size))(objc_msgSendSuper2)(&sup, sel, new_size)

	// Keep the drawable in lock-step with the view; otherwise the
	// logical bounds and drawable pixels disagree for a frame
	// during live resize, and the UI appears to warp
	layer := cast(^CA.MetalLayer)self->layer()
	if layer != nil {
		scale: F.Float = 1.0
		window := intrinsics.objc_send(^F.Window, self, "window")
		if window != nil {
			scale = intrinsics.objc_send(F.Float, window, "backingScaleFactor")
		}
		layer->setDrawableSize(F.Size{new_size.width * scale, new_size.height * scale})
	}

	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data, true)
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="updateTrackingAreas")
LindaleMetalView_updateTrackingAreas :: proc (self: ^LindaleMetalView) {
	// Remove old tracking areas
	areas := intrinsics.objc_send(^F.Array, self, "trackingAreas")
	count := intrinsics.objc_send(F.UInteger, areas, "count")
	for i in 0..<count {
		area := intrinsics.objc_send(rawptr, areas, "objectAtIndex:", i)
		intrinsics.objc_send(nil, self, "removeTrackingArea:", area)
	}

	bounds := intrinsics.objc_send(F.Rect, self, "bounds")
	// NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingCursorUpdate | NSTrackingActiveAlways
	options := F.UInteger(0x01 | 0x02 | 0x04 | 0x80)
	area := intrinsics.objc_send(^NSTrackingArea, NSTrackingArea, "alloc")
	tracking_area := intrinsics.objc_send(^NSTrackingArea, area,
		"initWithRect:options:owner:userInfo:", bounds, options, self, rawptr(nil))
	intrinsics.objc_send(nil, self, "addTrackingArea:", tracking_area)
	intrinsics.objc_send(nil, tracking_area, "release")
}

@(objc_type=LindaleMetalView, objc_implement=false, objc_is_class_method=true)
LindaleMetalView_alloc :: proc "c" () -> ^LindaleMetalView {
	return intrinsics.objc_send(^LindaleMetalView, LindaleMetalView, "alloc")
}

@(objc_type=LindaleMetalView, objc_implement)
LindaleMetalView_makeBackingLayer :: proc(self: ^LindaleMetalView) -> ^CA.MetalLayer {
	return CA.MetalLayer.layer()
}

// Renderer lifecycle

renderer_create :: proc(parent: rawptr, width, height: i32, dialogs: ^FileDialogInbox) -> bridge.Renderer {
	frame := F.Rect{
		origin = {0, 0},
		size = {F.Float(width), F.Float(height)},
	}

	device := MTL.CreateSystemDefaultDevice()
	if device == nil do return nil

	renderer := new(MetalRenderer)
	renderer.device = device
	renderer.logical_width = width
	renderer.logical_height = height
	renderer.scale_factor = 1.0
	renderer.physical_width = width
	renderer.physical_height = height

	view := LindaleMetalView.alloc()->initWithFrameAndContext(frame, context)
	intrinsics.objc_send(nil, view, "setWantsLayer:", bool(true))
	// NSViewLayerContentsPlacementTopLeft, or old frames shift during resize
	intrinsics.objc_send(nil, view, "setLayerContentsPlacement:", F.Integer(11))

	// Get the CAMetalLayer created by makeBackingLayer
	layer := cast(^CA.MetalLayer)view->layer()
	layer->setDevice(device)
	layer->setPixelFormat(.BGRA8Unorm)
	layer->setFramebufferOnly(true)
	// Couple Metal present to the same CA transaction as the host's window resize
	layer->setPresentsWithTransaction(true)

	if parent != nil {
		parent_view := cast(^F.View)(parent)
		// NSViewWidthSizable | NSViewHeightSizable — track parent size on resize
		intrinsics.objc_send(nil, view, "setAutoresizingMask:", u64(2 | 16))
		F.View_addSubview(parent_view, view)
	}

	renderer.view = view
	renderer.layer = layer
	renderer.dialogs = dialogs
	renderer.logger = context.logger
	view.drops = &renderer.drops
	view.dialogs = dialogs
	drag_types := intrinsics.objc_send(^NSArray, NSArray, "arrayWithObject:", F.AT("public.file-url"))
	intrinsics.objc_send(nil, view, "registerForDraggedTypes:", drag_types)

	renderer.command_queue = device->newCommandQueue()
	if renderer.command_queue == nil {
		free(renderer)
		return nil
	}

	if !create_pipeline(renderer) {
		free(renderer)
		return nil
	}

	for &slot in renderer.frame_slots {
		if !create_instance_buffer(renderer, &slot, bridge.INITIAL_INSTANCE_CAPACITY) {
			free(renderer)
			return nil
		}
	}

	sampler_desc := F.new(MTL.SamplerDescriptor)
	defer sampler_desc->release()
	sampler_desc->setMinFilter(.Linear)
	sampler_desc->setMagFilter(.Linear)
	sampler_desc->setMipFilter(.NotMipmapped)
	sampler_desc->setSAddressMode(.ClampToEdge)
	sampler_desc->setTAddressMode(.ClampToEdge)
	renderer.sampler = device->newSamplerStateWithDescriptor(sampler_desc)

	// Create 1x1 white texture for solid color rendering
	renderer.next_texture_slot = 1 // Reserve slot 0 as invalid
	white_pixel := []u8{255, 255, 255, 255}
	renderer.white_texture = create_texture_internal(renderer, 1, 1, .RGBA8)
	upload_texture_internal(renderer, renderer.white_texture, white_pixel)

	// Set initial projection (scale factor will be updated in renderer_begin_pass)
	resize_internal(renderer, width, height, 1.0)

	if dialogs != nil {
		sync.mutex_lock(&dialogs.mu)
		dialogs.renderer = bridge.Renderer(renderer)
		sync.mutex_unlock(&dialogs.mu)
	}
	return bridge.Renderer(renderer)
}

renderer_destroy :: proc(r: bridge.Renderer) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return

	for &slot in renderer.textures {
		if slot.in_use && slot.texture != nil {
			slot.texture->release()
		}
	}

	if renderer.sampler != nil do renderer.sampler->release()
	// In-flight command buffers retain what they use, so no need to wait
	for &slot in renderer.frame_slots {
		if slot.command_buffer != nil do slot.command_buffer->release()
		if slot.instance_buffer != nil do slot.instance_buffer->release()
	}
	for pipeline in renderer.pipelines do if pipeline != nil do pipeline->release()
	if renderer.command_queue != nil do renderer.command_queue->release()

	if renderer.prev_responder != nil {
		renderer.prev_responder->release()
		renderer.prev_responder = nil
	}

	if renderer.view != nil {
		renderer.view.drops = nil
		renderer.view.dialogs = nil
		intrinsics.objc_send(nil, renderer.view, "removeFromSuperview")
		renderer.view->release()
	}

	panel_to_cancel: ^NSSavePanel
	if renderer.dialogs != nil {
		sync.mutex_lock(&renderer.dialogs.mu)
		renderer.dialogs.renderer = nil
		if renderer.active_panel != nil {
			panel_to_cancel = renderer.active_panel
			renderer.active_panel = nil
			renderer.dialogs.cancel_requested = true
		}
		sync.mutex_unlock(&renderer.dialogs.mu)
	}
	if panel_to_cancel != nil {
		intrinsics.objc_send(nil, panel_to_cancel, "cancel:", rawptr(nil))
		intrinsics.objc_send(nil, panel_to_cancel, "release")
	}
	_drop_queue_destroy(&renderer.drops)

	if renderer.device != nil do renderer.device->release()

	free(renderer)
}

renderer_set_input :: proc(r: bridge.Renderer, input: ^bridge.InputQueue) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	renderer.view.input = input
}

renderer_has_keyboard_focus :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return false
	window := intrinsics.objc_send(^F.Window, renderer.view, "window")
	return window != nil && window->firstResponder() == cast(^F.Responder)renderer.view
}

// the view may get the same key again
renderer_take_host_key :: proc(r: bridge.Renderer, escape: bool) -> bool {
	renderer := cast(^MetalRenderer)r
	if renderer == nil || _mac_dialog_open(renderer.view) do return false
	view := renderer.view
	event := F.Application.sharedApplication()->currentEvent()
	if event == nil || event->type() != .KeyDown do return false
	if _mac_took_host_key(view, event) do return true
	if view.editing && _mac_is_host_repeat(view, event) do return false
	if view.editing && renderer_has_keyboard_focus(r) && .Command not_in event->modifierFlags() {
		LindaleMetalView_keyDown(view, event)
	} else if !LindaleMetalView_performKeyEquivalent(view, event) {
		return false
	}
	view.host_key_time = event->timestamp()
	return true
}

renderer_set_keyboard_focus :: proc(r: bridge.Renderer, focus: bool) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if focus && _dialog_inbox_is_active(renderer.dialogs) do return
	renderer.view.editing = focus // before focus moves, the responder procs check it
	window := intrinsics.objc_send(^F.Window, renderer.view, "window")
	view := cast(^F.Responder)renderer.view
	if focus {
		renderer.view.taken_key = -1
		if window == nil do return
		prev := window->firstResponder()
		if prev != view && window->makeFirstResponder(view) {
			// retained, the host may free it while we edit
			if prev != nil do prev->retain()
			if renderer.prev_responder != nil do renderer.prev_responder->release()
			renderer.prev_responder = prev
		}
	} else {
		// nil makes the window itself first responder
		if window != nil && window->firstResponder() == view do window->makeFirstResponder(renderer.prev_responder)
		if renderer.prev_responder != nil do renderer.prev_responder->release()
		renderer.prev_responder = nil
	}
}

renderer_set_repaint_callback :: proc(r: bridge.Renderer, callback: proc "c" (data: rawptr, force: bool), data: rawptr) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	renderer.view.on_repaint = callback
	renderer.view.on_repaint_data = data
}

renderer_resize :: proc(r: bridge.Renderer, width, height: i32) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	scale_factor := get_backing_scale_factor(renderer)
	resize_internal(renderer, width, height, scale_factor)
}

renderer_set_cursor :: proc(r: bridge.Renderer, c: bridge.Cursor) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil || renderer.view == nil do return
	renderer.view.cursor = c
	if _dialog_inbox_is_active(renderer.dialogs) {
		intrinsics.objc_send(nil, _mac_cursor(.Default), "set")
		return
	}
	intrinsics.objc_send(nil, _mac_cursor(c), "set")
}

renderer_clipboard_get :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> string {
	pb := intrinsics.objc_send(^NSPasteboard, NSPasteboard, "generalPasteboard")
	if pb == nil do return ""
	ns_str := intrinsics.objc_send(^F.String, pb, "stringForType:", F.AT("public.utf8-plain-text"))
	if ns_str == nil do return ""
	return strings.clone(ns_str->odinString(), alloc)
}

renderer_clipboard_set :: proc(r: bridge.Renderer, text: string) {
	pb := intrinsics.objc_send(^NSPasteboard, NSPasteboard, "generalPasteboard")
	if pb == nil do return
	intrinsics.objc_send(F.Integer, pb, "clearContents")
	ns_str := F.String.alloc()->initWithBytes(raw_data(text), F.UInteger(len(text)), F.UTF8StringEncoding)
	if ns_str == nil do return
	defer ns_str->release()
	intrinsics.objc_send(F.BOOL, pb, "setString:forType:", ns_str, F.AT("public.utf8-plain-text"))
}

MacBlockDescriptor :: struct {
	reserved: uint,
	size: uint,
	copy: proc "c" (dst, src: rawptr),
	dispose: proc "c" (src: rawptr),
}

MacDialogBlock :: struct {
	isa: rawptr,
	flags: i32,
	reserved: i32,
	invoke: proc "c" (block: ^MacDialogBlock, response: F.Integer),
	descriptor: ^MacBlockDescriptor,
	inbox: ^FileDialogInbox,
	id: u32,
	mode: bridge.FileDialogMode,
	panel: ^NSSavePanel,
	logger: runtime.Logger,
}

_mac_dialog_block_copy :: proc "c" (dst, src: rawptr) {
	context = runtime.default_context()
	b := (^MacDialogBlock)(dst)
	_dialog_inbox_add_ref(b.inbox)
	if b.panel != nil do intrinsics.objc_send(^NSSavePanel, b.panel, "retain")
}

_mac_dialog_block_dispose :: proc "c" (src: rawptr) {
	context = runtime.default_context()
	b := (^MacDialogBlock)(src)
	if b.panel != nil do intrinsics.objc_send(nil, b.panel, "release")
	_dialog_inbox_release(b.inbox)
}

_mac_dialog_block_desc := MacBlockDescriptor{
	size = size_of(MacDialogBlock),
	copy = _mac_dialog_block_copy,
	dispose = _mac_dialog_block_dispose,
}

_mac_module_pinned: bool

// a panel can complete after the host unloads us, so stay mapped
_mac_pin_module :: proc() {
	if _mac_module_pinned do return
	info: DlInfo
	if dladdr(&_mac_module_pinned, &info) == 0 do return
	_mac_module_pinned = true
	// never closed, and nil in the standalone where there is nothing to unload
	posix.dlopen(info.fname, posix.RTLD_LOCAL + {.LAZY})
}

_mac_dialog_complete :: proc "c" (block: ^MacDialogBlock, response: F.Integer) {
	context = runtime.default_context()
	if _dialog_inbox_is_alive(block.inbox) do context.logger = block.logger
	paths := make([dynamic]string)
	status: bridge.FileDialogStatus
	switch response {
	case 1: // NSModalResponseOK
		if block.mode == .OpenMultiple {
			urls := intrinsics.objc_send(^NSArray, (^NSOpenPanel)(block.panel), "URLs")
			if urls != nil {
				count := int(intrinsics.objc_send(F.UInteger, urls, "count"))
				for i in 0 ..< count {
					url := intrinsics.objc_send(^NSURL, urls, "objectAtIndex:", F.UInteger(i))
					if url == nil do continue
					if p := intrinsics.objc_send(^F.String, url, "path"); p != nil {
						append(&paths, strings.clone(p->odinString()))
					}
				}
			}
		} else {
			if url := intrinsics.objc_send(^NSURL, block.panel, "URL"); url != nil {
				if p := intrinsics.objc_send(^F.String, url, "path"); p != nil {
					append(&paths, strings.clone(p->odinString()))
				}
			}
		}
		if len(paths) > 0 {
			status = .Accepted
		} else {
			if _dialog_inbox_is_alive(block.inbox) do log.error("file dialog returned OK with no URLs")
			status = .Failed
		}
	case 0: // NSModalResponseCancel
		status = .Cancelled
	case:
		if _dialog_inbox_is_alive(block.inbox) do log.errorf("file dialog returned unexpected response: %d", response)
		status = .Failed
	}

	_dialog_inbox_finish(block.inbox, block.id, paths, status)

	panel_to_release: ^NSSavePanel
	sync.mutex_lock(&block.inbox.mu)
	if renderer := cast(^MetalRenderer)block.inbox.renderer; renderer != nil && renderer.active_panel == block.panel {
		panel_to_release = renderer.active_panel
		renderer.active_panel = nil
	}
	sync.mutex_unlock(&block.inbox.mu)
	if panel_to_release != nil do intrinsics.objc_send(nil, panel_to_release, "release")
}

_mac_add_ext :: proc(exts: ^NSMutableArray, ext: string) {
	ns_ext := F.String.alloc()->initWithBytes(raw_data(ext), F.UInteger(len(ext)), F.UTF8StringEncoding)
	if ns_ext != nil {
		intrinsics.objc_send(nil, exts, "addObject:", ns_ext)
		ns_ext->release()
	}
}

_mac_apply_filters :: proc(panel: ^NSSavePanel, mode: bridge.FileDialogMode, filters: []bridge.FileFilter) {
	if len(filters) == 0 do return
	if mode == .Save {
		def_ext := _dialog_save_default_ext(filters)
		if def_ext == "" do return
		exts := intrinsics.objc_send(^NSMutableArray, NSMutableArray, "array")
		if exts == nil do return
		_mac_add_ext(exts, def_ext)
		for f in filters {
			for ext in f.extensions {
				clean := _dialog_clean_ext(ext)
				if clean == "" || clean == def_ext do continue
				_mac_add_ext(exts, clean)
			}
		}
		intrinsics.objc_send(nil, panel, "setAllowedFileTypes:", exts)
		intrinsics.objc_send(nil, panel, "setAllowsOtherFileTypes:", F.BOOL(true))
		return
	}
	for f in filters {
		if _dialog_is_wildcard_filter(f) do return
	}
	exts := intrinsics.objc_send(^NSMutableArray, NSMutableArray, "array")
	if exts == nil do return
	for f in filters {
		for ext in f.extensions {
			clean := _dialog_clean_ext(ext)
			if clean == "" do continue
			_mac_add_ext(exts, clean)
		}
	}
	if intrinsics.objc_send(F.UInteger, exts, "count") > 0 {
		intrinsics.objc_send(nil, panel, "setAllowedFileTypes:", exts)
	}
}

renderer_file_dialog_open :: proc(r: bridge.Renderer, id: u32, req: bridge.FileDialogRequest) -> bool {
	renderer := cast(^MetalRenderer)r
	if renderer == nil || (req.mode == .Save && req.pick_folders) do return false
	if !_dialog_inbox_try_begin(renderer.dialogs, id) do return false

	panel: ^NSSavePanel
	if req.mode == .Save {
		panel = intrinsics.objc_send(^NSSavePanel, NSSavePanel, "savePanel")
	} else {
		op := intrinsics.objc_send(^NSOpenPanel, NSOpenPanel, "openPanel")
		if op != nil {
			intrinsics.objc_send(nil, op, "setCanChooseFiles:", F.BOOL(!req.pick_folders))
			intrinsics.objc_send(nil, op, "setCanChooseDirectories:", F.BOOL(req.pick_folders))
			intrinsics.objc_send(nil, op, "setAllowsMultipleSelection:", F.BOOL(req.mode == .OpenMultiple))
			panel = cast(^NSSavePanel)op
		}
	}
	if panel == nil {
		_dialog_inbox_abort(renderer.dialogs)
		return false
	}

	if req.title != "" {
		ns_title := F.String.alloc()->initWithBytes(raw_data(req.title), F.UInteger(len(req.title)), F.UTF8StringEncoding)
		if ns_title != nil {
			defer ns_title->release()
			intrinsics.objc_send(nil, panel, "setTitle:", ns_title)
			if req.mode != .Save do intrinsics.objc_send(nil, panel, "setMessage:", ns_title)
		}
	}
	if req.directory != "" {
		ns_dir := F.String.alloc()->initWithBytes(raw_data(req.directory), F.UInteger(len(req.directory)), F.UTF8StringEncoding)
		if ns_dir != nil {
			defer ns_dir->release()
			url := intrinsics.objc_send(^NSURL, NSURL, "fileURLWithPath:isDirectory:", ns_dir, F.BOOL(true))
			if url != nil do intrinsics.objc_send(nil, panel, "setDirectoryURL:", url)
		}
	}
	if !req.pick_folders && req.file_name != "" {
		ns_name := F.String.alloc()->initWithBytes(raw_data(req.file_name), F.UInteger(len(req.file_name)), F.UTF8StringEncoding)
		if ns_name != nil {
			defer ns_name->release()
			intrinsics.objc_send(nil, panel, "setNameFieldStringValue:", ns_name)
		}
	}
	if !req.pick_folders {
		_mac_apply_filters(panel, req.mode, req.filters)
	}

	if renderer.view != nil {
		if renderer.view.editing do renderer_set_keyboard_focus(r, false)
		if renderer.view.input != nil do bridge.input_push(renderer.view.input, bridge.FocusLostEvent{})
		intrinsics.objc_send(nil, _mac_cursor(.Default), "set")
	}

	_mac_pin_module()
	intrinsics.objc_send(^NSSavePanel, panel, "retain")
	sync.mutex_lock(&renderer.dialogs.mu)
	renderer.active_panel = panel
	sync.mutex_unlock(&renderer.dialogs.mu)

	// beginWithCompletionHandler: copies the block to the heap
	block := MacDialogBlock{
		isa = &_NSConcreteStackBlock,
		flags = 1 << 25, // BLOCK_HAS_COPY_DISPOSE
		invoke = _mac_dialog_complete,
		descriptor = &_mac_dialog_block_desc,
		inbox = renderer.dialogs,
		id = id,
		mode = req.mode,
		panel = panel,
		logger = renderer.logger,
	}
	intrinsics.objc_send(nil, panel, "setLevel:", F.Integer(8)) // NSModalPanelWindowLevel, above other apps too
	app := F.Application.sharedApplication()
	if app->isActive() do intrinsics.objc_send(nil, panel, "setHidesOnDeactivate:", F.BOOL(true))
	intrinsics.objc_send(nil, panel, "beginWithCompletionHandler:", rawptr(&block))
	_dialog_inbox_release(renderer.dialogs)
	return true
}

renderer_file_dialog_poll :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> (id: u32, paths: []string, status: bridge.FileDialogStatus, ok: bool) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return 0, nil, {}, false
	return _dialog_inbox_poll(renderer.dialogs, alloc)
}

renderer_file_dialog_active :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return false
	return _dialog_inbox_is_active(renderer.dialogs)
}

renderer_file_drop_poll :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> (paths: []string, pos: bridge.Vec2f, ok: bool) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return nil, {}, false
	return _drop_queue_poll(&renderer.drops, alloc)
}

renderer_file_drop_hover :: proc(r: bridge.Renderer) -> (pos: bridge.Vec2f, hovering: bool) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return {}, false
	return renderer.drops.hover_pos, renderer.drops.hovering
}

renderer_file_drop_accept :: proc(r: bridge.Renderer, accept: bool) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	renderer.drops.accept = accept
}

@(private)
resize_internal :: proc(renderer: ^MetalRenderer, logical_width, logical_height: i32, scale_factor: f32) {
	renderer.logical_width = logical_width
	renderer.logical_height = logical_height
	renderer.scale_factor = scale_factor
	renderer.physical_width = i32(f32(logical_width) * scale_factor)
	renderer.physical_height = i32(f32(logical_height) * scale_factor)

	// Projection maps logical coordinates to physical drawable
	// UI code works in logical coords (0 to logical_width/Height)
	renderer.uniforms.proj_matrix = linalg.matrix_ortho3d_f32(0, f32(logical_width), f32(logical_height), 0, -1, 1)
	renderer.uniforms.dims = {f32(logical_width), f32(logical_height)}
}

@(private)
get_backing_scale_factor :: proc(renderer: ^MetalRenderer) -> f32 {
	// Query the window's backing scale factor via objc
	window := intrinsics.objc_send(^F.Window, renderer.view, "window")
	if window != nil {
		scale := intrinsics.objc_send(F.Float, window, "backingScaleFactor")
		return f32(scale)
	}
	// Fallback if no window yet
	return 1.0
}

renderer_get_size :: proc(r: bridge.Renderer) -> bridge.RendererSize {
	renderer := cast(^MetalRenderer)r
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
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return bridge.INVALID_TEXTURE
	return create_texture_internal(renderer, width, height, format)
}

@(private)
create_texture_internal :: proc(renderer: ^MetalRenderer, width, height: u32, format: bridge.PixelFormat) -> bridge.TextureHandle {
	// Find free slot
	slot: u32 = 0
	for i in 1..<u32(bridge.MAX_TEXTURES) {
		if !renderer.textures[i].in_use {
			slot = i
			break
		}
	}
	if slot == 0 do return bridge.INVALID_TEXTURE

	desc := F.new(MTL.TextureDescriptor)
	defer desc->release()
	desc->setTextureType(._2D)
	desc->setWidth(F.UInteger(width))
	desc->setHeight(F.UInteger(height))
	desc->setStorageMode(.Managed)
	desc->setUsage({.ShaderRead})

	mtl_format: MTL.PixelFormat
	switch format {
	case .RGBA8:
		mtl_format = .RGBA8Unorm
	case .R8:
		mtl_format = .R8Unorm
	}
	desc->setPixelFormat(mtl_format)

	texture := renderer.device->newTextureWithDescriptor(desc)
	if texture == nil do return bridge.INVALID_TEXTURE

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
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if handle == bridge.INVALID_TEXTURE do return
	if u32(handle) >= bridge.MAX_TEXTURES do return

	slot := &renderer.textures[handle]
	if slot.in_use && slot.texture != nil {
		slot.texture->release()
		slot^ = {}
	}
}

renderer_upload_texture :: proc(r: bridge.Renderer, handle: bridge.TextureHandle, pixels: []u8) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	upload_texture_internal(renderer, handle, pixels)
}

@(private)
upload_texture_internal :: proc(renderer: ^MetalRenderer, handle: bridge.TextureHandle, pixels: []u8) {
	if handle == bridge.INVALID_TEXTURE do return
	if u32(handle) >= bridge.MAX_TEXTURES do return

	slot := &renderer.textures[handle]
	if !slot.in_use || slot.texture == nil do return

	bytes_per_pixel: u32 = slot.format == .RGBA8 ? 4 : 1
	bytes_per_row := slot.width * bytes_per_pixel

	region := MTL.Region{
		origin = {0, 0, 0},
		size = {F.UInteger(slot.width), F.UInteger(slot.height), 1},
	}

	slot.texture->replaceRegion(region, 0, raw_data(pixels), F.UInteger(bytes_per_row))
}

renderer_get_white_texture :: proc(r: bridge.Renderer) -> bridge.TextureHandle {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return bridge.INVALID_TEXTURE
	return renderer.white_texture
}

// Frame rendering

// Sync logical size and backing scale before UI layout/draw
renderer_poll :: proc(r: bridge.Renderer) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil || renderer.view == nil do return

	bounds := intrinsics.objc_send(F.Rect, renderer.view, "bounds")
	logical_width := i32(bounds.size.width)
	logical_height := i32(bounds.size.height)
	scale_factor := get_backing_scale_factor(renderer)
	if logical_width > 0 && logical_height > 0 {
		if logical_width != renderer.logical_width || logical_height != renderer.logical_height || scale_factor != renderer.scale_factor {
			resize_internal(renderer, logical_width, logical_height, scale_factor)
		}
	}
}

renderer_begin_frame :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return false

	renderer.frame_slot = (renderer.frame_slot + 1) % FRAMES_IN_FLIGHT
	slot := &renderer.frame_slots[renderer.frame_slot]
	if slot.command_buffer != nil {
		slot.command_buffer->waitUntilCompleted()
		slot.command_buffer->release()
		slot.command_buffer = nil
	}

	// contentsScale and drawableSize need to be in lock-step.
	// A cross-DPI screen change updates one but not the other, stranding the drawable at the old pixel count
	scale_factor := get_backing_scale_factor(renderer)
	intrinsics.objc_send(nil, renderer.layer, "setContentsScale:", F.Float(scale_factor))
	bounds := intrinsics.objc_send(F.Rect, renderer.view, "bounds")
	renderer.layer->setDrawableSize(F.Size{bounds.size.width * F.Float(scale_factor), bounds.size.height * F.Float(scale_factor)})

	renderer.current_drawable = renderer.layer->nextDrawable()
	if renderer.current_drawable == nil {
		return false
	}

	renderer.command_buffer = renderer.command_queue->commandBuffer()
	if renderer.command_buffer == nil do return false

	return true
}

renderer_end_frame :: proc(r: bridge.Renderer) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if renderer.command_buffer == nil do return

	// With presentsWithTransaction, commit + wait + present manually so the
	// surface lands in the same CA transaction as the host's window-resize update
	renderer.command_buffer->commit()
	if renderer.current_drawable != nil {
		renderer.command_buffer->waitUntilScheduled()
		(cast(^MTL.Drawable)renderer.current_drawable)->present()
	}

	renderer.command_buffer->retain()
	renderer.frame_slots[renderer.frame_slot].command_buffer = renderer.command_buffer

	renderer.command_buffer = nil
	renderer.current_drawable = nil
}

renderer_upload_instances :: proc(r: bridge.Renderer, instances: []bridge.DrawInstance) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if len(instances) == 0 do return
	slot := &renderer.frame_slots[renderer.frame_slot]
	if u32(len(instances)) > slot.instance_capacity {
		capacity := slot.instance_capacity
		for capacity < u32(len(instances)) do capacity *= 2
		if !create_instance_buffer(renderer, slot, capacity) {
			log.errorf("failed to grow instance buffer to %d instances", capacity)
			return
		}
	}

	buffer_ptr := slot.instance_buffer->contentsAsSlice([]bridge.DrawInstance)
	copy(buffer_ptr, instances)

	// Mark the modified range for managed storage mode
	slot.instance_buffer->didModifyRange(F.Range{0, F.UInteger(len(instances) * size_of(bridge.DrawInstance))})
}

renderer_begin_pass :: proc(r: bridge.Renderer, clear_color: bridge.ColorF32) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if renderer.current_drawable == nil do return

	frame_buffer := renderer.current_drawable->texture()

	// Use the actual drawable texture size for the viewport
	physical_width := i32(frame_buffer->width())
	physical_height := i32(frame_buffer->height())

	// View bounds are always in points (logical coordinates)
	bounds := intrinsics.objc_send(F.Rect, renderer.view, "bounds")
	logical_width := i32(bounds.size.width)
	logical_height := i32(bounds.size.height)

	scale_factor := get_backing_scale_factor(renderer)

	if logical_width != renderer.logical_width || logical_height != renderer.logical_height || scale_factor != renderer.scale_factor {
		renderer.logical_width = logical_width
		renderer.logical_height = logical_height
		renderer.scale_factor = scale_factor
		renderer.physical_width = physical_width
		renderer.physical_height = physical_height
		renderer.uniforms.proj_matrix = linalg.matrix_ortho3d_f32(0, f32(logical_width), f32(logical_height), 0, -1, 1)
		renderer.uniforms.dims = {f32(logical_width), f32(logical_height)}
	}

	pass_desc := MTL.RenderPassDescriptor.renderPassDescriptor()
	color_attachment := pass_desc->colorAttachments()->object(0)
	color_attachment->setTexture(frame_buffer)
	color_attachment->setClearColor(MTL.ClearColor{f64(clear_color[0]), f64(clear_color[1]), f64(clear_color[2]), f64(clear_color[3])})
	color_attachment->setLoadAction(.Clear)
	color_attachment->setStoreAction(.Store)

	renderer.render_encoder = renderer.command_buffer->renderCommandEncoderWithDescriptor(pass_desc)

	viewport := MTL.Viewport{
		originX = 0,
		originY = 0,
		width = f64(physical_width),
		height = f64(physical_height),
		znear = 0,
		zfar = 1,
	}
	renderer.render_encoder->setViewport(viewport)

	// Bind instance buffer (buffer index 1 for vertex data)
	renderer.render_encoder->setVertexBuffer(renderer.frame_slots[renderer.frame_slot].instance_buffer, 0, 1)
}

renderer_end_pass :: proc(r: bridge.Renderer) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if renderer.render_encoder == nil do return

	renderer.render_encoder->endEncoding()
	renderer.render_encoder = nil
}

renderer_draw :: proc(r: bridge.Renderer, cmd: bridge.DrawCommand) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	if renderer.render_encoder == nil do return
	if cmd.instance_count == 0 do return

	if cmd.scissor.w > 0 && cmd.scissor.h > 0 {
		// Metal rejects rects outside the render target
		x0 := max(cmd.scissor.x, 0)
		y0 := max(cmd.scissor.y, 0)
		x1 := min(cmd.scissor.x + cmd.scissor.w, renderer.physical_width)
		y1 := min(cmd.scissor.y + cmd.scissor.h, renderer.physical_height)
		if x1 <= x0 || y1 <= y0 do return
		scissor_rect := MTL.ScissorRect{
			x = F.UInteger(x0),
			y = F.UInteger(y0),
			width = F.UInteger(x1 - x0),
			height = F.UInteger(y1 - y0),
		}
		renderer.render_encoder->setScissorRect(scissor_rect)
	} else {
		// Full viewport scissor (physical pixels)
		scissor_rect := MTL.ScissorRect{
			x = 0,
			y = 0,
			width = F.UInteger(renderer.physical_width),
			height = F.UInteger(renderer.physical_height),
		}
		renderer.render_encoder->setScissorRect(scissor_rect)
	}

	renderer.render_encoder->setRenderPipelineState(renderer.pipelines[cmd.blend])

	renderer.uniforms.single_channel_texture = cmd.single_channel_texture ? 1 : 0

	// Copied at encode time, a shared buffer would give every draw the last write
	uniform_bytes := ([^]byte)(&renderer.uniforms)[:size_of(bridge.UniformBuffer)]
	renderer.render_encoder->setVertexBytes(uniform_bytes, 0)
	renderer.render_encoder->setFragmentBytes(uniform_bytes, 0)

	texture_handle := cmd.texture
	if texture_handle == bridge.INVALID_TEXTURE {
		texture_handle = renderer.white_texture
	}

	if u32(texture_handle) < bridge.MAX_TEXTURES {
		slot := &renderer.textures[texture_handle]
		if slot.in_use && slot.texture != nil {
			renderer.render_encoder->setFragmentTexture(slot.texture, 0)
			renderer.render_encoder->setFragmentSamplerState(renderer.sampler, 0)
		}
	}

	// 4 vertices per instance (triangle strip quad), starting at the instance offset
	renderer.render_encoder->drawPrimitives(.TriangleStrip, 0, 4, F.UInteger(cmd.instance_count), F.UInteger(cmd.instance_offset))
}

// Pipeline creation

// Only called once the slot's last command buffer has completed
@(private)
create_instance_buffer :: proc(renderer: ^MetalRenderer, slot: ^FrameSlot, capacity: u32) -> bool {
	buffer := renderer.device->newBufferWithLength(F.UInteger(capacity * size_of(bridge.DrawInstance)), {.StorageModeManaged})
	if buffer == nil do return false

	if slot.instance_buffer != nil do slot.instance_buffer->release()
	slot.instance_buffer = buffer
	slot.instance_capacity = capacity
	return true
}

@(private)
create_pipeline :: proc(renderer: ^MetalRenderer) -> bool {
	// Compile shader
	compile_options := F.new(MTL.CompileOptions)
	defer compile_options->release()

	shader_string := F.String.alloc()->initWithBytesNoCopy(raw_data(shader_source), F.UInteger(len(shader_source)), F.UTF8StringEncoding, false)
	defer shader_string->release()

	library, err := renderer.device->newLibraryWithSource(shader_string, compile_options)
	if err != nil do return false
	defer library->release()

	vertex_func := library->newFunctionWithName(F.AT("VSMain"))
	fragment_func := library->newFunctionWithName(F.AT("PSMain"))
	if vertex_func == nil || fragment_func == nil do return false
	defer vertex_func->release()
	defer fragment_func->release()

	// Create vertex descriptor for instance data
	vertex_desc := F.new(MTL.VertexDescriptor)
	defer vertex_desc->release()

	// Attribute 0: pos0
	vertex_desc->attributes()->object(0)->setFormat(.Float2)
	vertex_desc->attributes()->object(0)->setOffset(0)
	vertex_desc->attributes()->object(0)->setBufferIndex(1)

	// Attribute 1: pos1
	vertex_desc->attributes()->object(1)->setFormat(.Float2)
	vertex_desc->attributes()->object(1)->setOffset(2 * size_of(f32))
	vertex_desc->attributes()->object(1)->setBufferIndex(1)

	// Attribute 2: uv0
	vertex_desc->attributes()->object(2)->setFormat(.Float2)
	vertex_desc->attributes()->object(2)->setOffset(4 * size_of(f32))
	vertex_desc->attributes()->object(2)->setBufferIndex(1)

	// Attribute 3: uv1
	vertex_desc->attributes()->object(3)->setFormat(.Float2)
	vertex_desc->attributes()->object(3)->setOffset(6 * size_of(f32))
	vertex_desc->attributes()->object(3)->setBufferIndex(1)

	// Attribute 4: color
	vertex_desc->attributes()->object(4)->setFormat(.UChar4Normalized)
	vertex_desc->attributes()->object(4)->setOffset(8 * size_of(f32))
	vertex_desc->attributes()->object(4)->setBufferIndex(1)

	// Attribute 5: border_color
	vertex_desc->attributes()->object(5)->setFormat(.UChar4Normalized)
	vertex_desc->attributes()->object(5)->setOffset(8 * size_of(f32) + 4)
	vertex_desc->attributes()->object(5)->setBufferIndex(1)

	// Attribute 6: params - border_width, shape_param
	vertex_desc->attributes()->object(6)->setFormat(.Float2)
	vertex_desc->attributes()->object(6)->setOffset(10 * size_of(f32))
	vertex_desc->attributes()->object(6)->setBufferIndex(1)

	// Attribute 7: extras - extra0, extra1
	vertex_desc->attributes()->object(7)->setFormat(.Float2)
	vertex_desc->attributes()->object(7)->setOffset(12 * size_of(f32))
	vertex_desc->attributes()->object(7)->setBufferIndex(1)

	// Attribute 8: mode, flags, 2 spare bytes
	vertex_desc->attributes()->object(8)->setFormat(.UChar4)
	vertex_desc->attributes()->object(8)->setOffset(14 * size_of(f32))
	vertex_desc->attributes()->object(8)->setBufferIndex(1)

	// Buffer layout - per instance
	vertex_desc->layouts()->object(1)->setStride(size_of(bridge.DrawInstance))
	vertex_desc->layouts()->object(1)->setStepFunction(.PerInstance)
	vertex_desc->layouts()->object(1)->setStepRate(1)

	pipeline_desc := F.new(MTL.RenderPipelineDescriptor)
	defer pipeline_desc->release()

	pipeline_desc->setVertexFunction(vertex_func)
	pipeline_desc->setFragmentFunction(fragment_func)
	pipeline_desc->setVertexDescriptor(vertex_desc)

	color_attachment := pipeline_desc->colorAttachments()->object(0)
	color_attachment->setPixelFormat(.BGRA8Unorm)
	color_attachment->setBlendingEnabled(true)

	// Blend state is baked into the pipeline, so one per mode
	for mode in bridge.BlendMode {
		src_rgb := MTL.BlendFactor.One
		dst_rgb := MTL.BlendFactor.OneMinusSourceAlpha
		dst_alpha := MTL.BlendFactor.OneMinusSourceAlpha
		op := MTL.BlendOperation.Add
		switch mode {
		case .Normal:
		case .Additive:
			dst_rgb = .One
			dst_alpha = .One
		case .Multiply:
			src_rgb = .DestinationColor
		case .Max:
			op = .Max
		}
		color_attachment->setSourceRGBBlendFactor(src_rgb)
		color_attachment->setDestinationRGBBlendFactor(dst_rgb)
		color_attachment->setRgbBlendOperation(op)
		color_attachment->setSourceAlphaBlendFactor(.One)
		color_attachment->setDestinationAlphaBlendFactor(dst_alpha)
		color_attachment->setAlphaBlendOperation(op)

		pipeline, pipeline_err := renderer.device->newRenderPipelineStateWithDescriptor(pipeline_desc)
		if pipeline_err != nil do return false
		renderer.pipelines[mode] = pipeline
	}
	return true
}
