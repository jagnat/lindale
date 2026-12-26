package bridge

import "core:math/linalg"
import "core:mem"
import "core:testing"
import "core:unicode/utf8"

BUILD_ID :: #config(BUILD_ID, "a8e15a84")

// Common types shared between platform layer and lindale
Vec2f :: linalg.Vector2f32
Vec4f :: linalg.Vector4f32
Mat4f :: linalg.Matrix4x4f32

RectI32 :: struct {
	x, y, w, h: i32,
}

RectF32 :: struct {
	x, y, w, h: f32,
}

ColorU8 :: struct {
	r, g, b, a: u8,
}

ColorF32 :: [4]f32

KeyModifierSet :: bit_set[KeyModifiers]
KeyModifiers :: enum {
	Shift,
	Ctrl,
	Alt,
	Super, // Command, Windows key, Mod4
}

MouseButton :: enum { Left, Right, Middle }

Cursor :: enum { Default, Pointer, ResizeX, ResizeY, Text, Grab }

FileFilter :: struct {
	name: string,
	extensions: []string,
}

FileDialogMode :: enum { Open, OpenMultiple, Save }
FileDialogStatus :: enum { Accepted, Cancelled, Failed }

FileDialogRequest :: struct {
	mode: FileDialogMode,
	title: string,
	directory: string, // empty = OS default
	file_name: string, // suggested name
	filters: []FileFilter, // empty = all files
	pick_folders: bool, // folders instead of files, not for Save
	skip_overwrite_prompt: bool, // Save only, macOS always asks
}

MouseState :: struct {
	pos: Vec2f,
	down: bit_set[MouseButton],
	pressed: bit_set[MouseButton],
	released: bit_set[MouseButton],
	double_clicked: bit_set[MouseButton],
	scroll_delta: Vec2f, // logical pixels the content moves, +y down, +x right
	modifiers: KeyModifierSet,
}

SCROLL_LINE_PIXELS :: 40 // one wheel notch

// letters are for shortcuts, typed characters arrive as text
Key :: enum {
	Escape, Enter, Tab, Backspace, Delete,
	Left, Right, Up, Down, Home, End, PageUp, PageDown,
	A, C, V, X, Y, Z,
}

letter_key :: proc "contextless" (r: rune) -> (Key, bool) {
	switch r {
	case 'a', 'A': return .A, true
	case 'c', 'C': return .C, true
	case 'v', 'V': return .V, true
	case 'x', 'X': return .X, true
	case 'y', 'Y': return .Y, true
	case 'z', 'Z': return .Z, true
	}
	return {}, false
}

KeyState :: struct {
	down: bit_set[Key],
	pressed: bit_set[Key], // includes key repeat
	text: [32]u8, // UTF-8
	text_len: int,
	editing: bool, // keys go to the DAW otherwise
	focus_lost: bool,
}

// drops overflow
key_state_add_text :: proc(k: ^KeyState, r: rune) {
	bytes, n := utf8.encode_rune(r)
	if k.text_len + n > len(k.text) do return
	copy(k.text[k.text_len:], bytes[:n])
	k.text_len += n
}

MouseButtonEvent :: struct {
	button: MouseButton,
	down, double: bool,
	pos: Vec2f,
	mods: KeyModifierSet,
}

MouseMoveEvent :: struct {
	pos: Vec2f,
	mods: KeyModifierSet,
}

MouseWheelEvent :: struct {
	delta: Vec2f, // same units as MouseState.scroll_delta
	pos: Vec2f,
	mods: KeyModifierSet,
}

KeyEvent :: struct {
	key: Key,
	down, repeat: bool,
	mods: KeyModifierSet,
}

TextEvent :: struct {
	r: rune,
}

FocusLostEvent :: struct {}

// plain data only, the queue crosses the hot reload boundary
InputEvent :: union {
	MouseButtonEvent,
	MouseMoveEvent,
	MouseWheelEvent,
	KeyEvent,
	TextEvent,
	FocusLostEvent,
}

// UI thread only
InputQueue :: struct {
	events: [128]InputEvent, // ring
	head, count: int,
	dropped: int, // events lost to a full queue, may include releases
	wants_escape: bool, // even without keyboard focus
}

// merges runs of moves and wheels so fast mice don't fill the queue
input_push :: proc "contextless" (q: ^InputQueue, e: InputEvent) {
	// skip control chars below 0x20 (space), and 0x7f (delete)
	if v, ok := e.(TextEvent); ok && (v.r < 0x20 || v.r == 0x7f) do return
	if q.count > 0 {
		tail := &q.events[(q.head + q.count - 1) % len(q.events)]
		#partial switch v in e {
		case MouseMoveEvent:
			if _, ok := tail.(MouseMoveEvent); ok {
				tail^ = v
				return
			}
		case MouseWheelEvent:
			if prev, ok := &tail.(MouseWheelEvent); ok && prev.mods == v.mods {
				prev.delta += v.delta
				prev.pos = v.pos
				return
			}
		}
	}
	if q.count == len(q.events) {
		q.dropped += 1
		return
	}
	q.events[(q.head + q.count) % len(q.events)] = e
	q.count += 1
}

ShaderMode :: enum u8 {
	Rect = 0,
	Pill = 1,
	Arc  = 2,
}

// Blend factors assume premultiplied alpha pixel shader output
BlendMode :: enum u32 {
	Normal,
	Additive,
	Multiply,
	Max,
}

// Bit values mirrored as DRAW_FLAG_* in the shaders
DrawFlag :: enum u8 {
	Textured, // samples tex between uv0 and uv1
}
DrawFlags :: bit_set[DrawFlag; u8]

// Instance data for SDF draw primitives.
// pos0/pos1 are always the AABB for the vertex shader quad.
// Shape fields (uv0, uv1, shape_param, extra0, extra1) are reinterpreted per mode.
// Style fields (color, border_color, border_width, flags) mean the same in every mode.
// Must match vertex shader input format.
DrawInstance :: struct #packed {
	pos0: [2]f32, // AABB top-left
	pos1: [2]f32, // AABB bottom-right
	uv0: [2]f32, // Rect: tex UV0. Pill: p0. Arc: center.
	uv1: [2]f32, // Rect: tex UV1. Pill: p1. Arc: {startAngle, endAngle} rads.
	color: ColorU8,
	border_color: ColorU8,
	border_width: f32,
	shape_param: f32, // Rect: corner_rad. Pill/Arc: thickness.
	extra0: f32, // Arc: radius.
	extra1: f32,
	mode: ShaderMode,
	flags: DrawFlags,
	_spare: [6]u8, // read by the shaders as modeFlags.zw, otherwise free
}
#assert(size_of(DrawInstance) == 64)

// Uniform data passed to shader
UniformBuffer :: struct {
	proj_matrix: Mat4f,
	dims: Vec2f,
	single_channel_texture: u32,
	_pad: u32,
}

// Opaque handle to a GPU texture
TextureHandle :: distinct u32
INVALID_TEXTURE :: TextureHandle(0)

// Texture format for creation
PixelFormat :: enum {
	RGBA8, // 4 bytes per pixel, premultiplied alpha
	R8,          // 1 byte per pixel (fonts, masks)
}

// Draw command for a batch of instances
DrawCommand :: struct {
	instance_offset: u32,  // Offset into instance buffer
	instance_count: u32,   // Number of instances to draw
	texture: TextureHandle,
	single_channel_texture: bool,
	scissor: RectI32,     // physical pixels, {0,0,0,0} means no scissor
	blend: BlendMode,
}

// 4MB, renderers double it when a frame needs more
INITIAL_INSTANCE_CAPACITY :: 4 * 1024 * 1024 / size_of(DrawInstance)
MAX_TEXTURES :: 1024

Renderer :: distinct rawptr

// logical coordinates for UI, physical for actual rendering
RendererSize :: struct {
	logical_width: i32,   // Width in points
	logical_height: i32,  // Height in points
	scale_factor: f32,    // DPI scale
	physical_width: i32,  // Actual drawable pixels
	physical_height: i32, // Actual drawable pixels
}

// Host-provided resources passed to the hot-loaded plugin.
// Allocated and owned by the static layer, survives hot-reloads.
HostContext :: struct {
	params: ^ParamValues,
	param_descs: []ParamDescriptor, // locked plugin params, survives hot-reloads
	platform: ^PlatformApi,
	host_api: ^HostApi,
	renderer: Renderer,
	font_atlas: TextureHandle,

	persistent_allocator: mem.Allocator,
	session_allocator: mem.Allocator,
	frame_allocator: mem.Allocator,
	generation: u64,
}

// Platform vtable
PlatformApi :: struct {
	create_texture:    proc(r: Renderer, width, height: u32, format: PixelFormat) -> TextureHandle,
	destroy_texture:   proc(r: Renderer, handle: TextureHandle),
	upload_texture:    proc(r: Renderer, handle: TextureHandle, pixels: []u8),
	get_white_texture: proc(r: Renderer) -> TextureHandle,
	get_size:          proc(r: Renderer) -> RendererSize,
	begin_frame:       proc(r: Renderer) -> bool,
	end_frame:         proc(r: Renderer),
	upload_instances:  proc(r: Renderer, instances: []DrawInstance),
	begin_pass:        proc(r: Renderer, clear_color: ColorF32),
	end_pass:          proc(r: Renderer),
	draw:               proc(r: Renderer, cmd: DrawCommand),
	set_keyboard_focus: proc(r: Renderer, focus: bool),
	set_cursor:         proc(r: Renderer, c: Cursor),
	clipboard_get:      proc(r: Renderer, alloc: mem.Allocator) -> string,
	clipboard_set:      proc(r: Renderer, text: string),
	file_dialog_open:   proc(r: Renderer, id: u32, req: FileDialogRequest) -> bool,
	file_dialog_poll:   proc(r: Renderer, alloc: mem.Allocator) -> (id: u32, paths: []string, status: FileDialogStatus, ok: bool),
	file_dialog_active: proc(r: Renderer) -> bool,
	file_drop_poll:     proc(r: Renderer, alloc: mem.Allocator) -> (paths: []string, pos: Vec2f, ok: bool),
	file_drop_hover:    proc(r: Renderer) -> (pos: Vec2f, hovering: bool), // logical points from the view top left, before zoom
	file_drop_accept:   proc(r: Renderer, accept: bool), // answers the hover, sets the OS cursor
}

@(test)
test_input_push_order :: proc(t: ^testing.T) {
	q: InputQueue
	events := [?]InputEvent{
		MouseButtonEvent{button = .Left, down = true, pos = {1, 2}},
		MouseButtonEvent{button = .Left, pos = {1, 2}},
		TextEvent{'a'},
		TextEvent{'a'},
		KeyEvent{key = .Backspace, down = true},
		KeyEvent{key = .Backspace, down = true, repeat = true},
		FocusLostEvent{},
	}
	for e in events do input_push(&q, e)
	for r in ([?]rune{'\r', 0x03, 0x7f}) do input_push(&q, TextEvent{r})
	testing.expect_value(t, q.count, len(events))
	for e, i in events do testing.expect_value(t, q.events[i], e)
}

@(test)
test_input_push_coalesce :: proc(t: ^testing.T) {
	q: InputQueue
	for i in 0 ..< 1000 do input_push(&q, MouseMoveEvent{pos = {f32(i), 0}})
	input_push(&q, MouseMoveEvent{pos = {5, 6}, mods = {.Shift}})
	testing.expect_value(t, q.count, 1)
	testing.expect_value(t, q.events[0], InputEvent(MouseMoveEvent{pos = {5, 6}, mods = {.Shift}}))

	input_push(&q, MouseWheelEvent{delta = {0, 40}, pos = {1, 1}})
	input_push(&q, MouseWheelEvent{delta = {3, -10}, pos = {2, 2}})
	testing.expect_value(t, q.count, 2)
	testing.expect_value(t, q.events[1], InputEvent(MouseWheelEvent{delta = {3, 30}, pos = {2, 2}}))

	input_push(&q, MouseWheelEvent{delta = {0, 40}, mods = {.Ctrl}})
	testing.expect(t, q.count == 3, "wheel with other modifiers stays separate")

	input_push(&q, MouseMoveEvent{pos = {7, 7}})
	input_push(&q, MouseButtonEvent{button = .Left, down = true, pos = {7, 7}})
	input_push(&q, MouseMoveEvent{pos = {8, 8}})
	testing.expect(t, q.count == 6, "moves don't merge across a press")
}

@(test)
test_input_push_wrap_and_full :: proc(t: ^testing.T) {
	q: InputQueue
	last := len(q.events) - 1
	q.head = last
	input_push(&q, MouseMoveEvent{pos = {1, 1}})
	input_push(&q, TextEvent{'a'})
	testing.expect_value(t, q.events[last], InputEvent(MouseMoveEvent{pos = {1, 1}}))
	testing.expect_value(t, q.events[0], InputEvent(TextEvent{'a'}))

	for q.count < len(q.events) - 1 do input_push(&q, TextEvent{'b'})
	input_push(&q, MouseWheelEvent{delta = {0, 1}})
	testing.expect_value(t, q.count, len(q.events))
	testing.expect_value(t, q.dropped, 0)

	input_push(&q, MouseWheelEvent{delta = {0, 1}})
	testing.expect(t, q.dropped == 0, "a full queue still merges")
	testing.expect_value(t, q.events[last - 1], InputEvent(MouseWheelEvent{delta = {0, 2}}))

	input_push(&q, TextEvent{'c'})
	testing.expect_value(t, q.count, len(q.events))
	testing.expect_value(t, q.dropped, 1)
	testing.expect(t, q.events[last] == InputEvent(MouseMoveEvent{pos = {1, 1}}), "oldest event is kept")
}
