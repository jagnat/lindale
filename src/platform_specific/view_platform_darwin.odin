package platform_specific

import "base:runtime"
import "core:log"
import "core:math/linalg"
import "core:mem"
import "core:strings"

import F "vendor:darwin/AppKit"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

import "base:intrinsics"

import "../bridge"

foreign import ObjCRuntime "system:objc"

ObjCSuper :: struct {
	receiver:    ^intrinsics.objc_object,
	super_class: ^intrinsics.objc_class,
}

foreign ObjCRuntime {
	objc_msgSendSuper2 :: proc "c" (super: rawptr, op: ^intrinsics.objc_selector, #c_vararg args: ..any) -> ^intrinsics.objc_object ---
}

// Minimal bindings (not in Odin's vendor libs)
@(objc_class="NSTrackingArea")
NSTrackingArea :: struct { using _: intrinsics.objc_object }
@(objc_class="NSCursor")
NSCursor :: struct { using _: intrinsics.objc_object }
@(objc_class="NSPasteboard")
NSPasteboard :: struct { using _: intrinsics.objc_object }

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
	editing: bool, // keys go to the host otherwise
	cursor: bridge.Cursor,
	on_repaint: proc "c" (rawptr),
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
	self.on_repaint = nil
	self.on_repaint_data = nil
	return self
}

@(objc_type=LindaleMetalView, objc_implement)
LindaleMetalView_acceptsFirstResponder :: proc (self: ^LindaleMetalView) -> F.BOOL {
	return self.editing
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
	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data)
}

_view_super_event :: proc (self: ^LindaleMetalView, sel: ^intrinsics.objc_selector, event: ^F.Event) {
	cls := intrinsics.objc_send(^intrinsics.objc_class, self, "class")
	sup := ObjCSuper{auto_cast self, cls}
	objc_msgSendSuper2(&sup, sel, event)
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

// to the host unless editing
@(objc_type=LindaleMetalView, objc_implement, objc_selector="keyDown:")
LindaleMetalView_keyDown :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	// command shortcuts stay with the menus
	if self.input == nil || !self.editing || .Command in event->modifierFlags() {
		_view_super_event(self, intrinsics.objc_find_selector("keyDown:"), event)
		return
	}
	if key, ok := _mac_key(event); ok {
		bridge.input_push(self.input, bridge.KeyEvent{key, true, event->isARepeat(), view_get_modifiers(event)})
	}
	// function keys arrive as private use characters
	if chars := event->characters(); chars != nil {
		for r in chars->odinString() {
			if r < 0xF700 || r > 0xF8FF do bridge.input_push(self.input, bridge.TextEvent{r})
		}
	}
	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data)
}

// always clear down or keys stick
@(objc_type=LindaleMetalView, objc_implement, objc_selector="keyUp:")
LindaleMetalView_keyUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	editing := self.editing
	if key, ok := _mac_key(event); ok do _send_input(self, bridge.KeyEvent{key = key, mods = view_get_modifiers(event)})
	if !editing do _view_super_event(self, intrinsics.objc_find_selector("keyUp:"), event)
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
	intrinsics.objc_send(nil, _mac_cursor(self.cursor), "set")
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
	_send_input(self, bridge.MouseButtonEvent{.Left, true, event->clickCount() >= 2, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseUp:")
LindaleMetalView_mouseUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	_send_input(self, bridge.MouseButtonEvent{.Left, false, false, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseDragged:")
LindaleMetalView_mouseDragged :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	_send_input(self, bridge.MouseMoveEvent{view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="mouseMoved:")
LindaleMetalView_mouseMoved :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	_send_input(self, bridge.MouseMoveEvent{view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="rightMouseDown:")
LindaleMetalView_rightMouseDown :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	_send_input(self, bridge.MouseButtonEvent{.Right, true, event->clickCount() >= 2, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="rightMouseUp:")
LindaleMetalView_rightMouseUp :: proc (self: ^LindaleMetalView, event: ^F.Event) {
	_send_input(self, bridge.MouseButtonEvent{.Right, false, false, view_get_mouse_pos(self, event), view_get_modifiers(event)})
}

@(objc_type=LindaleMetalView, objc_implement, objc_selector="scrollWheel:")
LindaleMetalView_scrollWheel :: proc (self: ^LindaleMetalView, event: ^F.Event) {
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
	objc_msgSendSuper2(&sup, sel, new_size)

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

	if self.on_repaint != nil do self.on_repaint(self.on_repaint_data)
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
	// NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways
	options := F.UInteger(0x01 | 0x02 | 0x20)
	area := intrinsics.objc_send(^NSTrackingArea, NSTrackingArea, "alloc")
	tracking_area := intrinsics.objc_send(^NSTrackingArea, area,
		"initWithRect:options:owner:userInfo:", bounds, options, self, rawptr(nil))
	intrinsics.objc_send(nil, self, "addTrackingArea:", tracking_area)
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

renderer_create :: proc(parent: rawptr, width, height: i32) -> bridge.Renderer {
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
		intrinsics.objc_send(nil, renderer.view, "removeFromSuperview")
		renderer.view->release()
	}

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

renderer_set_keyboard_focus :: proc(r: bridge.Renderer, focus: bool) {
	renderer := cast(^MetalRenderer)r
	if renderer == nil do return
	renderer.view.editing = focus // before focus moves, the responder procs check it
	window := intrinsics.objc_send(^F.Window, renderer.view, "window")
	view := cast(^F.Responder)renderer.view
	if focus {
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

renderer_set_repaint_callback :: proc(r: bridge.Renderer, callback: proc "c" (rawptr), data: rawptr) {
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
