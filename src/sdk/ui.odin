package sdk

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:log"
import "core:testing"
import b "../bridge"

TextRole :: enum { Body, Small, Caption, Title, Value }

ColorRole :: enum { Fill, FillHover, FillActive, FillSelected, Track, Text, Border }

// radians, 0 = east, increasing clockwise
KnobArc :: struct {
	start_angle, sweep: f32,
	arc_width, track_width: f32,
}

// frames stacked down the image, or across when horizontal
Filmstrip :: struct {
	image: ImageId,
	frames: int,
	horizontal: bool,
}

// insets in 1x pixels
NineSlice :: struct {
	image: ImageId,
	insets: Padding,
}

PainterParams :: union { KnobArc, Filmstrip, NineSlice }

AlignX :: enum { Left, Center, Right, }
AlignY :: enum { Top, Center, Bottom, }

WidgetState :: enum { Hover, Active, Open, Selected, Disabled }

// Drawn in local coordinates, from {0, 0} to size
PaintArgs :: struct {
	size: Vec2f,
	value: f32, // normalized
	text: string,
	text_size: f32,
	text_align: AlignX,
	state: bit_set[WidgetState],
	hover_t, active_t, value_t: f32, // animated 0..1
	vertical: bool,
	steps: int, // 0 = continuous
	mouse: Vec2f,
	theme: ^Theme,
	painter: ^Painter, // for its colors and params, nil for canvases
	user: rawptr, // canvas data
	icon: Icon,
}

PaintProc :: proc(d: ^DrawContext, p: ^PaintArgs)

Painter :: struct {
	paint: PaintProc, // nil = the built-in painter
	size: Vec2f, // zero = the default theme's size, or a filmstrip knob's frame size
	colors: [ColorRole]Maybe(ColorU8), // nil = derived from the theme
	params: PainterParams, // nil = painter defaults
}

Theme :: struct {
	bg: ColorU8,
	surface: ColorU8,
	raised: ColorU8,
	track: ColorU8,
	overlay: ColorU8,
	border: ColorU8,
	text: ColorU8,
	text_dim: ColorU8,
	accent: ColorU8,
	on_accent: ColorU8,

	// hover and active mix toward text, selected toward accent
	hover_mix: f32,
	active_mix: f32,
	select_mix: f32,
	disabled_alpha: f32,

	pad: f32,
	gap: f32,
	radius: f32,
	stroke: f32,
	control_h: f32,
	text_size: [TextRole]f32,
	text_role: TextRole,
	disabled: bool, // widgets ignore input and draw at disabled_alpha
	drag_pixels: f32,

	panel, popup, label, button, knob, slider, toggle, drop_down, menu_item, number_box: Painter,
	selectable, momentary, segmented, segment, radio, separator, section: Painter,
}

KNOB_ARC_DEFAULT :: KnobArc{
	start_angle = f32(3 * math.PI / 4),
	sweep = f32(3 * math.PI / 2),
	arc_width = 5,
	track_width = 3,
}

_TEXT_SIZES :: [TextRole]f32{
	.Body = FONT_SIZE_DEFAULT,
	.Small = 16,
	.Caption = 12,
	.Title = 28,
	.Value = FONT_SIZE_DEFAULT,
}

DEFAULT_THEME :: Theme{
	bg = {0x1b, 0x1c, 0x19, 0xff},
	surface = {0x1b, 0x1c, 0x19, 0xff},
	raised = {0x4e, 0x50, 0x52, 0xff},
	track = {0xcc, 0xc5, 0xb9, 0xff},
	overlay = {0x26, 0x28, 0x23, 0xff},
	border = {0xe9, 0xe6, 0xde, 0xff},
	text = {0xe9, 0xe6, 0xde, 0xff},
	text_dim = {0x9a, 0x97, 0x8f, 0xff},
	accent = {0x8d, 0xb3, 0x67, 0xff},
	on_accent = {0xeb, 0xed, 0xe9, 0xff},

	hover_mix = 0.08,
	active_mix = 0.16,
	select_mix = 0.22,
	disabled_alpha = 0.4,

	pad = 10,
	gap = 4,
	radius = 10,
	stroke = 1.2,
	control_h = 24,
	text_size = _TEXT_SIZES,
	drag_pixels = 200,

	panel = {colors = #partial {.Border = ColorU8{0x50, 0x50, 0x50, 0xff}}},
	knob = {size = {64, 64}},
	slider = {size = {20, 0}},
	toggle = {
		size = {40, 22},
		colors = #partial {.Fill = ColorU8{0x57, 0x72, 0x77, 0xff}, .Track = ColorU8{0x40, 0x35, 0x44, 0xff}},
	},
	separator = {colors = #partial {.Border = ColorU8{0x50, 0x50, 0x50, 0xff}}},
	section = {colors = #partial {.Border = ColorU8{0x50, 0x50, 0x50, 0xff}}},
}

// for Theme.toggle
TOGGLE_CHECKBOX :: Painter{paint = paint_toggle_checkbox, size = {18, 18}}
TOGGLE_LED :: Painter{paint = paint_toggle_led, size = {16, 16}}
TOGGLE_POWER :: Painter{paint = paint_toggle_power, size = {30, 30}}

_SEGMENT_INSET :: 2

// keeps base alpha
_mix :: proc(base, toward: ColorU8, t: f32) -> ColorU8 {
	c := color_u8_lerp(base, toward, t)
	c.a = base.a
	return c
}

// fill is the painter kind's default when .Fill isn't pinned
paint_color :: proc(t: ^Theme, p: ^Painter, c: ColorRole, fill: ColorU8) -> ColorU8 {
	base := fill
	if p != nil {
		if pinned, ok := p.colors[c].?; ok do return pinned
		base = p.colors[.Fill].? or_else fill
	}
	switch c {
	case .Fill: return base
	case .FillHover: return _mix(base, t.text, t.hover_mix)
	case .FillActive: return _mix(base, t.text, t.active_mix)
	case .FillSelected: return _mix(base, t.accent, t.select_mix)
	case .Track: return t.track
	case .Text: return t.text
	case .Border: return t.border
	}
	return base
}

// Persists across frames; call in setup_controller so theme edits survive hot-reload
ui_set_theme :: proc(ctx: ^UIContext, theme: Theme) {
	ctx.theme = theme
}

ui_theme :: proc(ctx: ^UIContext) -> ^Theme {
	return ctx.active_theme if ctx.active_theme != nil else &ctx.theme
}

_ui_frame_alloc :: proc(ctx: ^UIContext) -> mem.Allocator {
	return ctx.plugin.host.frame_allocator if (ctx.plugin != nil && ctx.plugin.host != nil) else context.temp_allocator
}

_ui_push_theme_ptr :: proc(ctx: ^UIContext, t: ^Theme) {
	assert(ctx.theme_depth < UI_MAX_DEPTH)
	ctx.theme_stack[ctx.theme_depth] = ctx.active_theme
	ctx.theme_depth += 1
	ctx.active_theme = t
}

// Edit the returned copy before building anything under it
ui_push_theme_copy :: proc(ctx: ^UIContext) -> ^Theme {
	return ui_push_theme_value(ctx, ui_theme(ctx)^)
}

ui_push_theme_value :: proc(ctx: ^UIContext, theme: Theme) -> ^Theme {
	t := new_clone(theme, _ui_frame_alloc(ctx))
	_ui_push_theme_ptr(ctx, t)
	return t
}

ui_push_theme :: proc {ui_push_theme_copy, ui_push_theme_value}

ui_pop_theme :: proc(ctx: ^UIContext) {
	assert(ctx.theme_depth > 0)
	ctx.theme_depth -= 1
	ctx.active_theme = ctx.theme_stack[ctx.theme_depth]
}

// Popped at the end of the enclosing block
@(deferred_in = _ui_pop_theme_scoped)
ui_push_theme_scoped :: proc(ctx: ^UIContext) -> ^Theme {
	return ui_push_theme_copy(ctx)
}
_ui_pop_theme_scoped :: proc(ctx: ^UIContext) {
	ui_pop_theme(ctx)
}

// Applies to the next widget call only, popped when it returns
ui_next_widget_theme :: proc(ctx: ^UIContext) -> ^Theme {
	if ctx.next.theme == nil {
		ctx.next.theme = new_clone(ui_theme(ctx)^, _ui_frame_alloc(ctx))
		ctx.next_pending = true
	}
	return ctx.next.theme
}

// zero values are the defaults
Axis :: enum { X, Y }
LayoutDirection :: enum { Horizontal, Vertical, Stack, Grid } // stack overlaps children, aligned on both axes
Distribute :: enum { Packed, SpaceBetween, SpaceEvenly } // main axis, packed uses align
SliderOrientation :: enum { Vertical, Horizontal }

// grow is content size plus a weighted share of leftover space
SizingType :: enum { Fit, Fixed, Grow, Percent, Aspect }

AxisSizing :: struct {
	type: SizingType,
	value: f32, // fixed: pixels, percent: 0..1, aspect: width / height
	min, max: f32, // 0 is unbounded
	weight: f32, // grow share relative to sibling grow children, 0 means 1
}

Padding :: struct {
	left, top, right, bottom: f32,
}

// container owns child alignment on both axes
Layout :: struct {
	dir: LayoutDirection,
	w, h: AxisSizing,
	padding: Padding,
	gap: f32,
	align_x: AlignX,
	align_y: AlignY,
	distribute: Distribute,
	clip: bool, // scissors itself and its children, for drawing and hit testing
	scroll: bit_set[Axis], // wheel scrolls the content, clips like clip
	cols: int, // grid, filled row by row
	col_sizes: []AxisSizing, // grid, missing columns fit their widest child
}

// inside aligns it within the parent's padding, like an overlay
// outside places it past one edge of the parent, like a popup aligned along that edge
FloatingAnchor :: enum {
	Inside,
	OutsideBottom,
	OutsideTop,
	OutsideLeft,
	OutsideRight,
}

// placement of floating component relative to parent
FloatPlacement :: struct {
	anchor: FloatingAnchor,
	offset: Vec2f, // inside: nudge. outside: gap from the edge, plus nudge along it
	align_x: AlignX,
	align_y: AlignY,
	flip: bool, // outside: use the opposite edge if it would leave the root
}

// set through ui_next_*, nil fields keep the widget's own values
ComponentOverrides :: struct {
	w, h: Maybe(AxisSizing),
	align_x: Maybe(AlignX),
	align_y: Maybe(AlignY),
	float: Maybe(FloatPlacement),
	theme: ^Theme,
}

ui_fixed :: proc(pixels: f32) -> AxisSizing {
	return {type = .Fixed, value = pixels}
}

ui_fit :: proc(min: f32 = 0, max: f32 = 0) -> AxisSizing {
	return {type = .Fit, min = min, max = max}
}

ui_grow :: proc(weight: f32 = 1, min: f32 = 0, max: f32 = 0) -> AxisSizing {
	return {type = .Grow, weight = weight, min = min, max = max}
}

// height only, from the solved width
ui_aspect :: proc(ratio: f32, min: f32 = 0, max: f32 = 0) -> AxisSizing {
	return {type = .Aspect, value = ratio, min = min, max = max}
}

ui_percent :: proc(fraction: f32, min: f32 = 0, max: f32 = 0) -> AxisSizing {
	return {type = .Percent, value = fraction, min = min, max = max}
}

ui_pad_all :: proc(all: f32) -> Padding {
	return {all, all, all, all}
}

ui_pad_xy :: proc(x, y: f32) -> Padding {
	return {x, y, x, y}
}

ui_pad :: proc {ui_pad_all, ui_pad_xy}

Id :: u64

RETAINED_SIZE :: 1024 // power of two
RETAINED_PAYLOAD_SIZE :: 64

Retained :: struct #align(16) {
	payload: [RETAINED_PAYLOAD_SIZE]u8, // 16 byte aligned
	payload_type: typeid,
	key: Id, // zero = empty slot
	parent: Id,
	rect: RectF32, // last frame
	clip: RectF32,
	hover_t, active_t: f32,
	touched: u32,
	z: u32, // draw order, zero = not hit tested
	blocks: bool,
	interactive: bool,
	scroll: bit_set[Axis],
}

Signal :: struct {
	key: Id,
	hovered, pressed, released, clicked, double_clicked, right_clicked: bool,
	dragging: bool,
	drag_delta: Vec2f, // since press
	local: Vec2f, // mouse relative to last frame's top left
	size: Vec2f, // last frame
	mods: b.KeyModifierSet,
}

PointSignal :: struct {
	using signal: Signal,
	changed: bool,
}

_HitRegion :: struct {
	next: ^_HitRegion,
	key: Id,
	rect: RectF32, // parent local
}

FloatBinding :: struct {
	val: ^f32,
	min, max: f32,
}

ParamBinding :: struct {
	param_idx: ParamIndex,
}

ValueBinding :: union {
	FloatBinding,
	ParamBinding,
}

ToggleBoolBinding :: struct {
	val: ^bool,
}

ToggleBinding :: union {
	ToggleBoolBinding,
	ParamBinding,
}

Component :: struct {
	id: Id,
	interactive: bool, // set by ui_signal
	layout: Layout,
	// overrides parent cross-axis alignment
	align_self_x: Maybe(AlignX),
	align_self_y: Maybe(AlignY),

	// out of flow, drawn on top, clamped to root
	floating: bool,
	in_floating: bool, // cached during layout for O(1) draw-order checks
	float: FloatPlacement,
	blocks_input: bool, // swallows hover for anything underneath

	// sized at frame end, widths before heights
	calc_bounds: RectF32,
	cursor: Vec2f, // positioning pass scratch
	spread: f32, // positioning pass scratch, extra gap from distribute
	clip_rect: RectF32, // after snapping
	grow_frozen: bool, // grow pass scratch
	scroll: Vec2f, // positioning pass scratch, this frame's offset

	parent: ^Component,
	first_child: ^Component,
	last_child: ^Component,
	next_sibling: ^Component,
	theme: ^Theme, // nil = use ctx.theme
	retained: ^Retained, // interactive components only, valid until the sweep at frame end
	regions, regions_tail: ^_HitRegion,
	measured: bool, // ui_size asked, keeps its rect
	paint: PaintProc, // nil = nothing drawn
	paint_args: PaintArgs,
}

ComponentIterator :: struct {
	current: ^Component,
}

UI_CHUNK_SIZE :: 64
UI_MAX_DEPTH :: 128

UIComponentChunk :: struct {
	next: ^UIComponentChunk,
	count: int,
	pool: [UI_CHUNK_SIZE]Component,
}

UIContext :: struct {
	// First chunk inline so small UIs and unit tests do zero allocations; overflows spill to frame_allocator
	first_chunk: UIComponentChunk,
	current_chunk: ^UIComponentChunk,
	component_count: int,

	root: ^Component,
	current_component: ^Component,

	next: ComponentOverrides,
	next_pending: bool,

	// overrides beat the defaults a widget writes in between (applied at close)
	override_stack: [UI_MAX_DEPTH]ComponentOverrides,
	override_count: int,

	// Hit testing
	hovered_id: Id,
	active_id: Id,
	drag_start: Vec2f,
	drag_anchor_norm: f32,
	drag_anchor_pos: Vec2f,
	drag_param: Maybe(ParamIndex), // in an edit gesture, ended if its widget goes away
	drag_param_off: bool, // momentary, set to 0 when the gesture ends
	last_signal: Signal,
	last_comp: ^Component, // of last_signal, hit regions attach to it
	mouse: MouseState,
	theme: Theme,
	active_theme: ^Theme, // nil = theme
	theme_stack: [UI_MAX_DEPTH]^Theme,
	theme_depth: int,

	// One popup open at a time
	open_popup_id: Id,
	popup_blocks_mouse: bool,

	scroll_target: [Axis]Id, // innermost scroll component under the mouse

	keys: KeyState,
	edit_key: Id,
	edit_seen: bool,

	key_stack: [UI_MAX_DEPTH]Id,
	key_depth: int,
	site_counts: map[Id]u32, // frame memory
	key_sites: map[Id]runtime.Source_Code_Location, // debug only, frame memory
	dup_key_warned: bool,
	retained_full_warned: bool,

	// Kept across frames by key, swept when not touched for a frame
	retained: [RETAINED_SIZE]Retained,
	retained_count: int,
	retained_scratch: Retained, // handed out when the store is full
	frame_counter: u32,

	plugin: ^PluginController
}

_key_mix :: proc(h, v: u64) -> u64 {
	x := (h ~ v) * 0x100000001b3
	return x ~ (x >> 32)
}

// Parent key, call site and key scope, then how often that ran under the parent this frame
_ui_make_key :: proc(ctx: ^UIContext, parent: Id, loc: runtime.Source_Code_Location) -> Id {
	site := _key_mix(_key_mix(string_hash_u64(loc.file_path), u64(loc.line)), u64(loc.column))
	if ctx.key_depth > 0 do site = _key_mix(site, ctx.key_stack[ctx.key_depth - 1])
	site = _key_mix(parent, site)
	n := ctx.site_counts[site]
	ctx.site_counts[site] = n + 1
	key := _key_mix(site, u64(n))
	return key if key != 0 else 1
}

_ui_push_key_raw :: proc(ctx: ^UIContext, value: u64) {
	assert(ctx.key_depth < UI_MAX_DEPTH)
	seed := ctx.key_stack[ctx.key_depth - 1] if ctx.key_depth > 0 else 0
	ctx.key_stack[ctx.key_depth] = _key_mix(seed, value)
	ctx.key_depth += 1
}

// Keys what is built until ui_pop_key by value. Use it for lists that filter or reorder
ui_push_key :: proc(ctx: ^UIContext, value: $T, loc := #caller_location) where intrinsics.type_is_integer(T) || T == string {
	when T == string {
		_ui_push_key_raw(ctx, string_hash_u64(value))
	} else {
		_ui_push_key_raw(ctx, u64(value))
	}
	when ODIN_DEBUG {
		k := _key_mix(ctx.current_component.id, ctx.key_stack[ctx.key_depth - 1])
		if prev, dup := ctx.key_sites[k]; dup && !ctx.dup_key_warned {
			log.warnf("ui_key %v used twice under one parent, at %v and %v", value, prev, loc)
			ctx.dup_key_warned = true
		}
		ctx.key_sites[k] = loc
	}
}

ui_pop_key :: proc(ctx: ^UIContext) {
	assert(ctx.key_depth > 0)
	ctx.key_depth -= 1
}

@(deferred_in = _ui_key_end)
ui_key :: proc(ctx: ^UIContext, value: $T, loc := #caller_location) -> bool where intrinsics.type_is_integer(T) || T == string {
	ui_push_key(ctx, value, loc)
	return true
}
_ui_key_end :: proc(ctx: ^UIContext, value: $T, loc: runtime.Source_Code_Location) {
	ui_pop_key(ctx)
}

ui_push_id :: ui_push_key
ui_pop_id :: ui_pop_key

_ui_retained_get :: proc(ctx: ^UIContext, key: Id) -> ^Retained {
	mask := Id(RETAINED_SIZE - 1)
	i := key & mask
	for ctx.retained[i].key != 0 {
		if ctx.retained[i].key == key {
			ctx.retained[i].touched = ctx.frame_counter
			return &ctx.retained[i]
		}
		i = (i + 1) & mask
	}
	if ctx.retained_count >= RETAINED_SIZE * 3 / 4 {
		if !ctx.retained_full_warned do log.warnf("ui retained store full at %d entries, widget state is lost", ctx.retained_count)
		ctx.retained_full_warned = true
		ctx.retained_scratch = {key = key}
		return &ctx.retained_scratch
	}
	ctx.retained_count += 1
	ctx.retained[i] = {key = key, touched = ctx.frame_counter}
	return &ctx.retained[i]
}

// fresh = new entry, or the key came back holding a different type
ui_retained :: proc(ctx: ^UIContext, key: Id, $T: typeid) -> (s: ^T, fresh: bool) {
	#assert(size_of(T) <= RETAINED_PAYLOAD_SIZE)
	#assert(align_of(T) <= 16)
	r := _ui_retained_get(ctx, key)
	if r.payload_type != T {
		r.payload = {}
		r.payload_type = T
		fresh = true
	}
	return (^T)(&r.payload), fresh
}

// Exponential approach toward target, kept in the retained payload
ui_animate :: proc(ctx: ^UIContext, key: Id, target: f32, rate: f32 = 14) -> f32 {
	v, fresh := ui_retained(ctx, key, f32)
	if fresh do v^ = target
	_approach(v, target, rate, ctx.plugin.frame_dt)
	return v^
}

// Uses last frame's rect with this frame's mouse, so input lands on the frame it happens
ui_signal :: proc(ctx: ^UIContext, c: ^Component) -> Signal {
	c.interactive = true
	c.retained = _ui_retained_get(ctx, c.id)
	s := _ui_signal_rect(ctx, c.id, c.retained.rect, _comp_theme(ctx, c).disabled)
	ctx.last_signal = s
	ctx.last_comp = c
	return s
}

_ui_signal_rect :: proc(ctx: ^UIContext, key: Id, rect: RectF32, disabled: bool) -> Signal {
	m := &ctx.mouse
	s := Signal{key = key, mods = m.modifiers}
	s.local = m.pos - Vec2f{rect.x, rect.y}
	s.size = {rect.w, rect.h}
	s.hovered = ctx.hovered_id == key && !disabled
	if s.hovered {
		s.pressed = .Left in m.pressed
		s.double_clicked = .Left in m.double_clicked
		s.right_clicked = .Right in m.pressed
	}
	if s.pressed {
		ctx.active_id = key
		ctx.drag_start = m.pos
	}
	if ctx.active_id == key {
		s.drag_delta = m.pos - ctx.drag_start
		s.dragging = .Left in m.down && !disabled // disabling mid drag releases
		if !s.dragging {
			s.released = true
			s.clicked = s.hovered
			ctx.active_id = 0
		}
	}
	return s
}

// rect is local to the ui_last component, hit tested above it
ui_hit_region :: proc(ctx: ^UIContext, key: Id, rect: RectF32) -> Signal {
	c := ctx.last_comp
	assert(c != nil, "hit region needs a widget or ui_signal before it")
	k := _key_mix(c.id, key)
	k = k if k != 0 else 1
	h := new(_HitRegion, _ui_frame_alloc(ctx))
	h^ = {key = k, rect = rect}
	if c.regions_tail != nil {
		c.regions_tail.next = h
	} else {
		c.regions = h
	}
	c.regions_tail = h
	return _ui_signal_rect(ctx, k, _ui_retained_get(ctx, k).rect, _comp_theme(ctx, c).disabled)
}

// pos is 0..1 across the ui_last component and stays inside it
ui_drag_point :: proc(ctx: ^UIContext, pos: ^Vec2f, index: int, radius: f32 = 8) -> PointSignal {
	c := ctx.last_comp
	assert(c != nil, "drag point needs a widget or ui_signal before it")
	size := Vec2f{c.retained.rect.w, c.retained.rect.h}
	center := pos^ * size
	// salted so it can't share a key with ui_hit_region
	ps := PointSignal{signal = ui_hit_region(ctx, _key_mix(0x9e3779b97f4a7c15, u64(index)), {center.x - radius, center.y - radius, radius * 2, radius * 2})}
	if ps.pressed do ctx.drag_anchor_pos = pos^
	if ps.dragging && size.x > 0 && size.y > 0 {
		p := ctx.drag_anchor_pos + ps.drag_delta / size
		p = {clamp(p.x, 0, 1), clamp(p.y, 0, 1)}
		ps.changed = p != pos^
		pos^ = p
		c.regions_tail.rect.x = p.x * size.x - radius
		c.regions_tail.rect.y = p.y * size.y - radius
	}
	return ps
}

// Signal of the last widget, for widgets that return something else
ui_last :: proc(ctx: ^UIContext) -> Signal {
	return ctx.last_signal
}

// before focus, macOS checks it
_ui_set_editing :: proc(ctx: ^UIContext, on: bool) {
	if ctx.plugin == nil do return
	ctx.plugin.keys.editing = on
	host := ctx.plugin.host
	if host != nil && host.platform != nil && host.platform.set_keyboard_focus != nil do host.platform.set_keyboard_focus(host.renderer, on)
}

// the widget handles Enter and Escape
ui_edit_begin :: proc(ctx: ^UIContext, key: Id) {
	if ctx.edit_key == 0 do _ui_set_editing(ctx, true)
	ctx.edit_key = key
	ctx.edit_seen = true
}

ui_edit_end :: proc(ctx: ^UIContext) {
	if ctx.edit_key != 0 do _ui_set_editing(ctx, false)
	ctx.edit_key = 0
}

// call every frame or the edit ends
ui_editing :: proc(ctx: ^UIContext, key: Id) -> bool {
	if key == 0 || ctx.edit_key != key do return false
	ctx.edit_seen = true
	return true
}

// false unless editing
ui_key_pressed :: proc(ctx: ^UIContext, k: Key) -> bool {
	return ctx.edit_key != 0 && k in ctx.keys.pressed
}

ui_text_input :: proc(ctx: ^UIContext) -> string {
	if ctx.edit_key == 0 do return ""
	return string(ctx.keys.text[:ctx.keys.text_len])
}

_ui_update_edit :: proc(ctx: ^UIContext) {
	clicked_away := .Left in ctx.mouse.pressed && ctx.hovered_id != ctx.edit_key
	if ctx.edit_key != 0 && (clicked_away || ctx.keys.focus_lost || !ctx.edit_seen) do ui_edit_end(ctx)
	ctx.edit_seen = false
}

// p points into the component's theme
_ui_set_painter :: proc(c: ^Component, p: ^Painter, builtin: PaintProc) {
	c.paint = p.paint if p.paint != nil else builtin
	c.paint_args.painter = p
}

// ui_next_* targets the next opened component, for composites the outer panel

ui_next_w :: proc(ctx: ^UIContext, sizing: AxisSizing) {
	ctx.next.w = sizing
	ctx.next_pending = true
}

ui_next_h :: proc(ctx: ^UIContext, sizing: AxisSizing) {
	ctx.next.h = sizing
	ctx.next_pending = true
}

// cross axis only
ui_next_align_x :: proc(ctx: ^UIContext, align: AlignX) {
	ctx.next.align_x = align
	ctx.next_pending = true
}

ui_next_align_y :: proc(ctx: ^UIContext, align: AlignY) {
	ctx.next.align_y = align
	ctx.next_pending = true
}

ui_next_float :: proc(ctx: ^UIContext, placement: FloatPlacement) {
	ctx.next.float = placement
	ctx.next_pending = true
}

@(deferred_in = ui_frame_end)
ui_frame_scoped :: proc(ctx: ^UIContext) -> bool {
	ui_frame_begin(ctx)
	return true
}

// Copies col_sizes, since a literal there may not live until layout at frame end
_ui_set_layout :: proc(ctx: ^UIContext, c: ^Component, layout: Layout) {
	l := layout
	l.col_sizes = nil
	if len(layout.col_sizes) > 0 {
		l.col_sizes = make([]AxisSizing, len(layout.col_sizes), _ui_frame_alloc(ctx))
		copy(l.col_sizes, layout.col_sizes)
	}
	c.layout = l
}

// invisible
@(deferred_in = _ui_panel_close)
ui_panel :: proc(ctx: ^UIContext, layout: Layout, loc := #caller_location) -> bool {
	comp := ui_open_component(ctx, loc)
	_ui_set_layout(ctx, comp, layout)
	return true
}
_ui_panel_close :: proc(ctx: ^UIContext, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
}

// draws the theme panel background
@(deferred_in = _ui_box_close)
ui_box :: proc(ctx: ^UIContext, layout: Layout, loc := #caller_location) -> bool {
	comp := ui_open_component(ctx, loc)
	_ui_set_layout(ctx, comp, layout)
	_ui_set_painter(comp, &ui_theme(ctx).panel, paint_panel)
	return true
}
_ui_box_close :: proc(ctx: ^UIContext, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
}

// spacers run along the parent main axis
ui_spacer_grow :: proc(ctx: ^UIContext) {
	ui_spacer_on_main_axis(ctx, ui_grow())
}

ui_spacer_fixed :: proc(ctx: ^UIContext, pixels: f32) {
	ui_spacer_on_main_axis(ctx, ui_fixed(pixels))
}

ui_spacer :: proc {ui_spacer_grow, ui_spacer_fixed}

@(private="file")
ui_spacer_on_main_axis :: proc(ctx: ^UIContext, sizing: AxisSizing) {
	comp := ui_open_component(ctx)
	if comp.parent.layout.dir == .Horizontal {
		comp.layout.w = sizing
	} else {
		comp.layout.h = sizing
	}
	ui_close_component(ctx)
}

ui_separator :: proc(ctx: ^UIContext) {
	comp := ui_open_component(ctx)
	t := ui_theme(ctx)
	thick := ui_fixed(math.max(t.stroke, 1))
	if comp.parent.layout.dir == .Horizontal {
		comp.layout.w, comp.layout.h = thick, ui_grow()
	} else {
		comp.layout.w, comp.layout.h = ui_grow(), thick
	}
	_ui_set_painter(comp, &t.separator, paint_separator)
	ui_close_component(ctx)
}

// a box with a title, w and h size the box and the rest lays out its content
@(deferred_in = _ui_section_close)
ui_section :: proc(ctx: ^UIContext, title: string, layout: Layout, loc := #caller_location) -> bool {
	box := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	size := t.text_size[.Small]
	title_h := draw_measure_text(ctx.plugin.draw, title, size).y if title != "" else 0
	box.layout = {dir = .Vertical, w = layout.w, h = layout.h, padding = {t.pad, t.pad + title_h, t.pad, t.pad}}
	box.paint_args = {text = title, text_size = size}
	_ui_set_painter(box, &t.section, paint_section)
	content := ui_open_component(ctx)
	l := layout
	l.w, l.h = ui_grow(), ui_grow()
	_ui_set_layout(ctx, content, l)
	return true
}
_ui_section_close :: proc(ctx: ^UIContext, title: string, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
	ui_close_component(ctx)
}

// grows on both axes by default, paint gets user as p.user
ui_canvas :: proc(ctx: ^UIContext, paint: PaintProc, user: rawptr, loc := #caller_location) -> Signal {
	comp := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, comp)
	comp.paint = paint
	comp.paint_args.user = user
	comp.layout.clip = true
	comp.layout.w = ui_grow()
	comp.layout.h = ui_grow()
	ui_close_component(ctx)
	return sig
}

ui_label :: proc(ctx: ^UIContext, text: string, size: f32 = 0, text_align: AlignX = .Left) {
	comp := ui_open_component(ctx)
	t := ui_theme(ctx)
	resolved_size := size if size > 0 else t.text_size[t.text_role]
	text_size := draw_measure_text(ctx.plugin.draw, text, resolved_size)
	comp.layout.w = ui_fixed(text_size.x)
	comp.layout.h = ui_fixed(text_size.y)
	comp.paint_args = {text = text, text_size = resolved_size, text_align = text_align}
	_ui_set_painter(comp, &t.label, paint_label)
	ui_close_component(ctx)
}

// icon takes the text color
ui_button :: proc(ctx: ^UIContext, label: string, icon := Icon{}, loc := #caller_location) -> bool {
	comp := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, comp)
	_ui_button_content(ctx, comp, label, icon)
	_ui_set_painter(comp, &ui_theme(ctx).button, paint_button)
	ui_close_component(ctx)
	return sig.clicked
}

_ui_button_content :: proc(ctx: ^UIContext, comp: ^Component, label: string, icon: Icon) {
	t := ui_theme(ctx)
	size := t.text_size[t.text_role]
	text_size := draw_measure_text(ctx.plugin.draw, label, size)
	ascent, descent, _ := font_get_vertical_metrics(&ctx.plugin.draw.font_state, size)
	content := Vec2f{text_size.x, ascent - descent if label != "" else 0}
	if icon.image != 0 {
		isz := icon_size(ctx.plugin, icon)
		content.x += isz.x + (t.gap if label != "" else 0)
		content.y = max(content.y, isz.y)
	}
	comp.layout.w = ui_fixed(content.x + t.pad * 2)
	comp.layout.h = ui_fixed(content.y + t.pad * 2)
	comp.paint_args = {text = label, text_size = size, icon = icon}
}

// on while held, the binding follows it
ui_momentary :: proc(ctx: ^UIContext, label: string, binding: ToggleBinding = nil, icon := Icon{}, loc := #caller_location) -> (held: bool) {
	comp := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, comp)
	held = sig.dragging || sig.pressed
	switch v in binding {
	case ToggleBoolBinding:
		v.val^ = held
	case ParamBinding:
		if sig.pressed {
			param_begin_edit(ctx.plugin, v.param_idx)
			param_set_normalized(ctx.plugin, v.param_idx, 1)
			ctx.drag_param = v.param_idx
			ctx.drag_param_off = true
		}
		if sig.released do _ui_end_drag_param(ctx)
	}
	_ui_button_content(ctx, comp, label, icon)
	comp.paint_args.value = 1 if held else 0
	comp.paint_args.value_t = ui_animate(ctx, comp.id, comp.paint_args.value, 18)
	_ui_set_painter(comp, &ui_theme(ctx).momentary, paint_momentary)
	ui_close_component(ctx)
	return
}

// selected only changes the look
ui_selectable :: proc(ctx: ^UIContext, label: string, selected: bool, loc := #caller_location) -> (clicked: bool) {
	comp := ui_open_component(ctx, loc)
	clicked = ui_signal(ctx, comp).clicked
	t := ui_theme(ctx)
	size := t.text_size[t.text_role]
	comp.layout.w = ui_fixed(draw_measure_text(ctx.plugin.draw, label, size).x + t.pad * 2)
	comp.layout.h = ui_fixed(t.control_h)
	comp.paint_args = {text = label, text_size = size}
	if selected do comp.paint_args.state += {.Selected}
	_ui_set_painter(comp, &t.selectable, paint_selectable)
	ui_close_component(ctx)
	return
}

ui_slider :: proc(ctx: ^UIContext, binding: ValueBinding, orientation: SliderOrientation = .Vertical, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, comp)
	t := ui_theme(ctx)
	thumb_w := _painter_size(&t.slider, DEFAULT_THEME.slider.size).x
	if _ui_value_drag(ctx, sig, binding) {
		r := comp.retained.rect
		if orientation == .Vertical {
			if range := r.h - thumb_w; range > 0 do binding_set_norm(ctx, binding, clamp(1 - (sig.local.y - thumb_w / 2) / range, 0, 1))
		} else {
			if range := r.w - thumb_w; range > 0 do binding_set_norm(ctx, binding, clamp((sig.local.x - thumb_w / 2) / range, 0, 1))
		}
	}
	_ui_value_drag_end(ctx, sig, binding)
	if orientation == .Vertical {
		comp.layout.w = ui_fixed(thumb_w)
		comp.layout.h = ui_grow(min = 200, max = 500)
	} else {
		comp.layout.w = ui_grow(min = 100, max = 500)
		comp.layout.h = ui_fixed(thumb_w)
	}
	comp.paint_args = {value = binding_get_norm(ctx, binding), vertical = orientation == .Vertical}
	_ui_set_painter(comp, &t.slider, paint_slider)
	ui_close_component(ctx)
}

@(private="file")
ui_open_composite :: proc(ctx: ^UIContext, layout: Layout) {
	comp := ui_open_component(ctx)
	comp.layout = layout
}

ui_slider_param_labeled :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := param_desc(ctx.plugin, param_idx)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_open_composite(ctx, {dir = .Vertical, h = ui_grow(), gap = 5, align_x = .Center})
	ui_value_readout(ctx, ParamBinding{param_idx})
	ui_slider(ctx, ParamBinding{param_idx})
	ui_label(ctx, desc.name)
	ui_close_component(ctx)
}

ui_slider_h_param_labeled :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := param_desc(ctx.plugin, param_idx)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_open_composite(ctx, {w = ui_grow(), gap = 5, align_y = .Center})
	ui_label(ctx, desc.name)
	ui_slider(ctx, ParamBinding{param_idx}, orientation = .Horizontal)
	ui_value_readout(ctx, ParamBinding{param_idx}, text_align = .Right)
	ui_close_component(ctx)
}

ui_drop_down :: proc(ctx: ^UIContext, choices: []string, binding: ValueBinding, loc := #caller_location) {
	box := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, box)
	if sig.pressed {
		ctx.open_popup_id = 0 if ctx.open_popup_id == box.id else box.id
		// not held, so items hover during press drag release
		ctx.active_id = 0
	}
	t := ui_theme(ctx)
	if t.disabled && ctx.open_popup_id == box.id do ctx.open_popup_id = 0
	open := ctx.open_popup_id == box.id
	widest: f32
	for choice in choices {
		widest = math.max(widest, draw_measure_text(ctx.plugin.draw, choice, t.text_size[t.text_role]).x)
	}
	item_w := widest + t.pad * 3
	box.layout.w = ui_fixed(item_w + t.control_h / 3 + t.pad)
	box.layout.h = ui_fixed(t.control_h)
	selected := binding_norm_to_index(ctx, binding, len(choices))
	if open {
		popup := ui_open_component(ctx)
		_ui_set_painter(popup, &t.popup, paint_popup)
		popup.layout = {dir = .Vertical, padding = ui_pad(t.gap)}
		popup.floating = true
		popup.float = {anchor = .OutsideBottom, flip = true, offset = {0, t.gap}}
		popup.blocks_input = true

		for choice, i in choices {
			item := ui_open_component(ctx)
			item_sig := ui_signal(ctx, item)
			if item_sig.pressed do ctx.active_id = 0
			// release counts even if the press was on the drop down, so press drag release picks
			if item_sig.hovered && .Left in ctx.mouse.released {
				_binding_pick(ctx, binding, i, len(choices))
				ctx.open_popup_id = 0
			}
			item.layout.w = ui_fixed(item_w)
			item.layout.h = ui_fixed(t.control_h)
			item.paint_args.text = choice
			item.paint_args.text_size = t.text_size[t.text_role]
			if i == selected do item.paint_args.state += {.Selected}
			_ui_set_painter(item, &t.menu_item, paint_menu_item)
			ui_close_component(ctx)
		}
		ui_close_component(ctx)
		// picked this frame, drop the popup now
		if ctx.open_popup_id != box.id {
			box.first_child = nil
			box.last_child = nil
		}
	}
	selected = binding_norm_to_index(ctx, binding, len(choices))
	if len(choices) > 0 do box.paint_args.text = choices[clamp(selected, 0, len(choices) - 1)]
	box.paint_args.text_size = t.text_size[t.text_role]
	if ctx.open_popup_id == box.id do box.paint_args.state += {.Open}
	_ui_set_painter(box, &t.drop_down, paint_drop_down)
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = box
}

// Choices come from desc.labels or the param's step_count
ui_drop_down_param :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_drop_down(ctx, _param_choices(ctx, param_idx), ParamBinding{param_idx})
}

_param_choices :: proc(ctx: ^UIContext, param_idx: ParamIndex) -> []string {
	desc := param_desc(ctx.plugin, param_idx)
	if len(desc.labels) > 0 do return desc.labels
	count := int(desc.step_count) + 1
	choices := make([]string, count, allocator = _ui_frame_alloc(ctx))
	for i in 0 ..< count {
		buf := make([]byte, 40, allocator = _ui_frame_alloc(ctx))
		norm := f64(i) / f64(desc.step_count) if desc.step_count > 0 else 0
		choices[i] = b.param_format_value_with_unit(b.normalized_to_param(norm, desc), desc, buf)
	}
	return choices
}

// equal width segments, a click picks one
ui_segmented :: proc(ctx: ^UIContext, choices: []string, binding: ValueBinding, loc := #caller_location) {
	row := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, row)
	t := ui_theme(ctx)
	size := t.text_size[t.text_role]
	widest: f32
	for choice in choices do widest = math.max(widest, draw_measure_text(ctx.plugin.draw, choice, size).x)
	row.layout.padding = ui_pad(_SEGMENT_INSET)
	_ui_set_painter(row, &t.segmented, paint_segmented)
	for choice, i in choices {
		item := ui_open_component(ctx)
		if ui_signal(ctx, item).clicked do _binding_pick(ctx, binding, i, len(choices))
		item.layout.w = ui_grow(min = widest + t.pad * 2)
		item.layout.h = ui_fixed(t.control_h - _SEGMENT_INSET * 2)
		item.paint_args = {text = choice, text_size = size}
		_ui_set_painter(item, &t.segment, paint_segment)
		ui_close_component(ctx)
	}
	_ui_mark_selected(row, binding_norm_to_index(ctx, binding, len(choices)))
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = row
}

ui_segmented_param :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_segmented(ctx, _param_choices(ctx, param_idx), ParamBinding{param_idx})
}

ui_radio :: proc(ctx: ^UIContext, choices: []string, binding: ValueBinding, loc := #caller_location) {
	col := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, col)
	t := ui_theme(ctx)
	size := t.text_size[t.text_role]
	col.layout = {dir = .Vertical, gap = t.gap}
	for choice, i in choices {
		item := ui_open_component(ctx)
		if ui_signal(ctx, item).clicked do _binding_pick(ctx, binding, i, len(choices))
		item.layout.w = ui_fixed(t.control_h + draw_measure_text(ctx.plugin.draw, choice, size).x)
		item.layout.h = ui_fixed(t.control_h)
		item.paint_args = {text = choice, text_size = size}
		_ui_set_painter(item, &t.radio, paint_radio)
		ui_close_component(ctx)
	}
	_ui_mark_selected(col, binding_norm_to_index(ctx, binding, len(choices)))
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = col
}

ui_radio_param :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_radio(ctx, _param_choices(ctx, param_idx), ParamBinding{param_idx})
}

_ui_mark_selected :: proc(parent: ^Component, index: int) {
	i := 0
	it := ui_iterate_children(parent)
	for c in ui_next_child(&it) {
		if i == index do c.paint_args.state += {.Selected}
		i += 1
	}
}

ui_zoom_drop_down :: proc(ctx: ^UIContext, loc := #caller_location) {
	levels := resolve_view_config(plugin_api().get_plugin_descriptor().view).zoom_levels
	labels: [ZOOM_LEVELS_MAX]string
	zoom := ui_zoom(ctx.plugin)
	count := 0
	selected: f32
	for level, i in levels {
		if level <= 0 do break
		labels[i] = fmt.aprintf("%d%%", int(math.round(level * 100)), allocator = _ui_frame_alloc(ctx))
		if abs(level - zoom) < abs(levels[int(selected)] - zoom) do selected = f32(i)
		count += 1
	}
	if count < 2 do return
	before := selected
	ui_drop_down(ctx, labels[:count], FloatBinding{&selected, 0, f32(count - 1)}, loc)
	if selected != before do ui_set_zoom(ctx.plugin, levels[int(math.round(selected))])
}

// zero is the image's own size, one zero axis keeps the aspect
ui_image :: proc(ctx: ^UIContext, img: ImageId, size := Vec2f{}, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	sz := image_size(ctx.plugin, img)
	if size.x > 0 && size.y > 0 {
		sz = size
	} else if size.x > 0 && sz.x > 0 {
		sz = {size.x, sz.y * size.x / sz.x}
	} else if size.y > 0 && sz.y > 0 {
		sz = {sz.x * size.y / sz.y, size.y}
	}
	comp.layout.w = ui_fixed(sz.x)
	comp.layout.h = ui_fixed(sz.y)
	comp.paint = _paint_image
	comp.paint_args.icon = {image = img}
	ui_close_component(ctx)
}

_paint_image :: proc(d: ^DrawContext, p: ^PaintArgs) {
	draw_icon(d, p.icon, {0, 0, p.size.x, p.size.y}, {255, 255, 255, 255})
}

ui_toggle :: proc(ctx: ^UIContext, binding: ToggleBinding, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	on: bool
	switch v in binding {
	case ToggleBoolBinding: on = v.val^
	case ParamBinding: on = param_get_normalized(ctx.plugin, v.param_idx) >= 0.5
	}
	if ui_signal(ctx, comp).clicked {
		on = !on
		switch v in binding {
		case ToggleBoolBinding:
			v.val^ = on
		case ParamBinding:
			param_begin_edit(ctx.plugin, v.param_idx)
			param_set_normalized(ctx.plugin, v.param_idx, 1 if on else 0)
			param_end_edit(ctx.plugin, v.param_idx)
		}
	}
	t := ui_theme(ctx)
	size := _painter_size(&t.toggle, DEFAULT_THEME.toggle.size)
	comp.layout.w = ui_fixed(size.x)
	comp.layout.h = ui_fixed(size.y)
	comp.paint_args.value = 1 if on else 0
	comp.paint_args.value_t = ui_animate(ctx, comp.id, comp.paint_args.value, 18)
	_ui_set_painter(comp, &t.toggle, paint_toggle)
	ui_close_component(ctx)
}

ui_toggle_param_labeled :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := param_desc(ctx.plugin, param_idx)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_open_composite(ctx, {gap = 6})
	ui_toggle(ctx, ParamBinding{param_idx})
	ui_label(ctx, desc.name)
	ui_close_component(ctx)
}

// steps are intervals, 0 takes the param's step count
ui_knob :: proc(ctx: ^UIContext, binding: ValueBinding, steps := 0, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, comp)
	t := ui_theme(ctx)
	steps := steps if steps > 0 else _binding_steps(ctx, binding)
	_ui_vertical_drag(ctx, sig, binding, steps)
	comp.paint_args.steps = steps
	size := t.knob.size
	if fs, ok := t.knob.params.(Filmstrip); ok && size == {} && fs.frames > 0 {
		size = image_size(ctx.plugin, fs.image)
		if fs.horizontal {
			size.x /= f32(fs.frames)
		} else {
			size.y /= f32(fs.frames)
		}
	}
	if size == {} do size = DEFAULT_THEME.knob.size
	comp.layout.w = ui_fixed(size.x)
	comp.layout.h = ui_fixed(size.y)
	comp.paint_args.value = binding_get_norm(ctx, binding)
	_ui_set_painter(comp, &t.knob, paint_knob)
	ui_close_component(ctx)
}

ui_knob_param_labeled :: proc(ctx: ^UIContext, param: $P) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := param_desc(ctx.plugin, param_idx)
	_ui_push_key_raw(ctx, u64(param_idx))
	defer ui_pop_key(ctx)
	ui_open_composite(ctx, {dir = .Vertical, gap = 4, align_x = .Center})
	ui_label(ctx, desc.name)
	ui_knob(ctx, ParamBinding{param_idx})
	ui_value_readout(ctx, ParamBinding{param_idx})
	ui_close_component(ctx)
}

// Returns the width of the widest possible formatted value string for a parameter.
// Used to pre-size value labels so they don't change width as the value changes.
// size 0 is the theme's value text size
ui_slider_param_max_value_width :: proc(ctx: ^UIContext, param_idx: ParamIndex, size: f32 = 0) -> f32 {
	desc := param_desc(ctx.plugin, param_idx)
	buf := make([]byte, 40, allocator = _ui_frame_alloc(ctx))
	size := size if size > 0 else ui_theme(ctx).text_size[.Value]
	max_width: f32 = 0

	if len(desc.labels) > 0 {
		for label in desc.labels {
			w := draw_measure_text(ctx.plugin.draw, label, size).x
			max_width = math.max(max_width, w)
		}
	} else {
		str := b.param_format_value_with_unit(desc.min, desc, buf)
		max_width = math.max(max_width, draw_measure_text(ctx.plugin.draw, str, size).x)
		str = b.param_format_value_with_unit(desc.max, desc, buf)
		max_width = math.max(max_width, draw_measure_text(ctx.plugin.draw, str, size).x)
	}
	return max_width
}

// format is for float bindings
ui_value_readout :: proc(ctx: ^UIContext, binding: ValueBinding, format := "%.2f", text_align: AlignX = .Center) {
	t := ctx.next.theme if ctx.next.theme != nil else ui_theme(ctx)
	size := t.text_size[.Value]
	str := _ui_value_text(ctx, binding, format)
	// widest value so layout doesn't shift
	if ctx.next.w == nil do ui_next_w(ctx, ui_fixed(math.max(_ui_value_max_width(ctx, binding, format, size), draw_measure_text(ctx.plugin.draw, str, size).x)))
	ui_label(ctx, str, size, text_align)
}

// drag up and down. format is for float bindings
ui_number_box :: proc(ctx: ^UIContext, binding: ValueBinding, format := "%.2f", loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	sig := ui_signal(ctx, comp)
	t := ui_theme(ctx)
	_ui_vertical_drag(ctx, sig, binding, _binding_steps(ctx, binding))
	size := t.text_size[.Value]
	str := _ui_value_text(ctx, binding, format)
	w := math.max(_ui_value_max_width(ctx, binding, format, size), draw_measure_text(ctx.plugin.draw, str, size).x)
	comp.layout.w = ui_fixed(w + t.pad * 2)
	comp.layout.h = ui_fixed(t.control_h)
	comp.paint_args.text = str
	comp.paint_args.text_size = size
	_ui_set_painter(comp, &t.number_box, paint_number_box)
	ui_close_component(ctx)
}

_ui_value_text :: proc(ctx: ^UIContext, binding: ValueBinding, format: string) -> string {
	switch v in binding {
	case ParamBinding:
		buf := make([]byte, 40, allocator = _ui_frame_alloc(ctx))
		return b.param_format_value_with_unit(param_get(ctx.plugin, v.param_idx), param_desc(ctx.plugin, v.param_idx), buf)
	case FloatBinding:
		return fmt.aprintf(format, v.val^, allocator = _ui_frame_alloc(ctx))
	}
	return ""
}

_ui_value_max_width :: proc(ctx: ^UIContext, binding: ValueBinding, format: string, size: f32) -> f32 {
	switch v in binding {
	case ParamBinding:
		return ui_slider_param_max_value_width(ctx, v.param_idx, size)
	case FloatBinding:
		lo := fmt.aprintf(format, v.min, allocator = _ui_frame_alloc(ctx))
		hi := fmt.aprintf(format, v.max, allocator = _ui_frame_alloc(ctx))
		return math.max(draw_measure_text(ctx.plugin.draw, lo, size).x, draw_measure_text(ctx.plugin.draw, hi, size).x)
	}
	return 0
}

_binding_steps :: proc(ctx: ^UIContext, binding: ValueBinding) -> int {
	if pb, ok := binding.(ParamBinding); ok do return int(param_desc(ctx.plugin, pb.param_idx).step_count)
	return 0
}

// From the value at press, so steps are reached by total distance
_ui_vertical_drag :: proc(ctx: ^UIContext, sig: Signal, binding: ValueBinding, steps: int) {
	if _ui_value_drag(ctx, sig, binding) {
		n := clamp(ctx.drag_anchor_norm - sig.drag_delta.y / math.max(ui_theme(ctx).drag_pixels, 1), 0, 1)
		if steps > 0 do n = math.round(n * f32(steps)) / f32(steps)
		binding_set_norm(ctx, binding, n)
	}
	_ui_value_drag_end(ctx, sig, binding)
}

// Last frame's size of the open panel, for switching layout by size
ui_size :: proc(ctx: ^UIContext) -> Vec2f {
	c := ctx.current_component
	if c == ctx.root do return {c.calc_bounds.w, c.calc_bounds.h}
	c.measured = true
	r := _ui_retained_get(ctx, c.id)
	return {r.rect.w, r.rect.h}
}

@(private="file")
binding_get_norm :: proc(ctx: ^UIContext, binding: ValueBinding) -> f32 {
	switch v in binding {
	case FloatBinding: return clamp((v.val^ - v.min) / (v.max - v.min), 0, 1)
	case ParamBinding: return f32(param_get_normalized(ctx.plugin, v.param_idx))
	}
	return 0
}

@(private="file")
binding_set_norm :: proc(ctx: ^UIContext, binding: ValueBinding, norm: f32) {
	switch v in binding {
	case FloatBinding: v.val^ = v.min + norm * (v.max - v.min)
	case ParamBinding: param_set_normalized(ctx.plugin, v.param_idx, f64(norm))
	}
}

// List params quantize by step_count, float bindings by choice count
@(private="file")
binding_index_to_norm :: proc(ctx: ^UIContext, binding: ValueBinding, index: int, count: int) -> f32 {
	if pb, ok := binding.(ParamBinding); ok {
		desc := param_desc(ctx.plugin, pb.param_idx)
		if desc.step_count > 0 do return f32(index) / f32(desc.step_count)
		return 0
	}
	if count > 1 do return f32(index) / f32(count - 1)
	return 0
}

@(private="file")
binding_norm_to_index :: proc(ctx: ^UIContext, binding: ValueBinding, count: int) -> int {
	norm := binding_get_norm(ctx, binding)
	if pb, ok := binding.(ParamBinding); ok {
		desc := param_desc(ctx.plugin, pb.param_idx)
		if desc.step_count > 0 do return clamp(int(math.round(norm * f32(desc.step_count))), 0, count - 1)
		return 0
	}
	if count > 1 do return clamp(int(math.round(norm * f32(count - 1))), 0, count - 1)
	return 0
}

@(private="file")
binding_begin_edit :: proc(ctx: ^UIContext, binding: ValueBinding) {
	if pb, ok := binding.(ParamBinding); ok do param_begin_edit(ctx.plugin, pb.param_idx)
}

@(private="file")
binding_end_edit :: proc(ctx: ^UIContext, binding: ValueBinding) {
	if pb, ok := binding.(ParamBinding); ok do param_end_edit(ctx.plugin, pb.param_idx)
}

@(private="file")
binding_reset_to_default :: proc(ctx: ^UIContext, binding: ValueBinding) {
	if pb, ok := binding.(ParamBinding); ok {
		param_commit(ctx.plugin, pb.param_idx, param_desc(ctx.plugin, pb.param_idx).default_value)
	}
}

// Edit gesture around a drag, double click resets. True while the value follows the mouse
// Set the value, then call _ui_value_drag_end
_ui_value_drag :: proc(ctx: ^UIContext, sig: Signal, binding: ValueBinding) -> bool {
	if sig.double_clicked {
		binding_reset_to_default(ctx, binding)
		ctx.active_id = 0
		return false
	}
	if sig.pressed {
		binding_begin_edit(ctx, binding)
		if pb, ok := binding.(ParamBinding); ok do ctx.drag_param = pb.param_idx
		ctx.drag_anchor_norm = binding_get_norm(ctx, binding)
	}
	return sig.dragging || sig.pressed
}

_ui_value_drag_end :: proc(ctx: ^UIContext, sig: Signal, binding: ValueBinding) {
	if !sig.released || sig.double_clicked do return
	binding_end_edit(ctx, binding)
	ctx.drag_param = nil
}

_binding_pick :: proc(ctx: ^UIContext, binding: ValueBinding, index, count: int) {
	binding_begin_edit(ctx, binding)
	binding_set_norm(ctx, binding, binding_index_to_norm(ctx, binding, index, count))
	binding_end_edit(ctx, binding)
}

// a momentary also turns its param off
_ui_end_drag_param :: proc(ctx: ^UIContext) {
	if p, ok := ctx.drag_param.?; ok {
		if ctx.drag_param_off do param_set_normalized(ctx.plugin, p, 0)
		param_end_edit(ctx.plugin, p)
	}
	ctx.drag_param = nil
	ctx.drag_param_off = false
}

_painter_size :: proc(p: ^Painter, default: Vec2f) -> Vec2f {
	return p.size if p.size != {} else default
}

@(private="file")
ui_alloc_component :: proc(ctx: ^UIContext) -> ^Component {
	if ctx.current_chunk == nil {
		ctx.current_chunk = &ctx.first_chunk
		ctx.first_chunk.count = 0
		ctx.first_chunk.next = nil
	}
	chunk := ctx.current_chunk
	if chunk.count >= UI_CHUNK_SIZE {
		next := new(UIComponentChunk, _ui_frame_alloc(ctx))
		chunk.next = next
		ctx.current_chunk = next
		chunk = next
	}
	comp := &chunk.pool[chunk.count]
	chunk.count += 1
	ctx.component_count += 1
	comp^ = {}
	return comp
}

ui_add_child_component :: proc(parent, child: ^Component) {
	if parent.first_child == nil {
		parent.first_child = child
		parent.last_child = child
	} else {
		parent.last_child.next_sibling = child
		parent.last_child = child
	}
	child.parent = parent
}

ui_open_component :: proc(ctx: ^UIContext, loc := #caller_location) -> ^Component {
	assert(ctx.override_count < UI_MAX_DEPTH)
	comp := ui_alloc_component(ctx)
	if ctx.next.theme != nil do _ui_push_theme_ptr(ctx, ctx.next.theme)
	comp.theme = ctx.active_theme
	parent := ctx.current_component
	ui_add_child_component(parent, comp)
	comp.id = _ui_make_key(ctx, parent.id, loc)
	ctx.current_component = comp
	ctx.override_stack[ctx.override_count] = ctx.next
	ctx.override_count += 1
	ctx.next = {}
	ctx.next_pending = false
	return comp
}

ui_close_component :: proc(ctx: ^UIContext) {
	assert(ctx.override_count > 0)
	comp := ctx.current_component
	ctx.override_count -= 1
	over := ctx.override_stack[ctx.override_count]
	if w, ok := over.w.?; ok do comp.layout.w = w
	if h, ok := over.h.?; ok do comp.layout.h = h
	if x, ok := over.align_x.?; ok do comp.align_self_x = x
	if y, ok := over.align_y.?; ok do comp.align_self_y = y
	if f, ok := over.float.?; ok {
		comp.floating = true
		comp.float = f
	}
	if over.theme != nil do ui_pop_theme(ctx)
	ctx.current_component = comp.parent
}

ui_frame_begin :: proc(ctx: ^UIContext) {
	zoom := ui_zoom(ctx.plugin)
	ctx.mouse = ctx.plugin.mouse
	ctx.mouse.pos /= zoom
	ctx.mouse.scroll_delta /= zoom
	ctx.keys = ctx.plugin.keys
	_ui_hit_test(ctx)
	_ui_update_edit(ctx)
	if ctx.open_popup_id != 0 && .Left in ctx.mouse.pressed && !ctx.popup_blocks_mouse && ctx.hovered_id != ctx.open_popup_id {
		ctx.open_popup_id = 0
	}
	if .Escape in ctx.keys.pressed && ctx.edit_key == 0 do ctx.open_popup_id = 0
	ctx.first_chunk.count = 0
	ctx.first_chunk.next = nil
	ctx.current_chunk = &ctx.first_chunk
	ctx.component_count = 0
	ctx.key_depth = 0
	ctx.site_counts = make(map[Id]u32, 256, _ui_frame_alloc(ctx))
	when ODIN_DEBUG do ctx.key_sites = make(map[Id]runtime.Source_Code_Location, 64, _ui_frame_alloc(ctx))
	ctx.override_count = 0
	ctx.theme_depth = 0
	ctx.active_theme = nil
	ctx.next = {}
	ctx.next_pending = false
	ctx.last_comp = nil
	ctx.last_signal = {}
	ctx.frame_counter += 1
	ctx.root = ui_alloc_component(ctx)
	size := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer)
	ui_set_root_size(ctx, f32(size.logical_width) / zoom, f32(size.logical_height) / zoom)
	ctx.current_component = ctx.root
}

ui_set_root_size :: proc(ctx: ^UIContext, w, h: f32) {
	ctx.root.layout.w = ui_fixed(w)
	ctx.root.layout.h = ui_fixed(h)
	ctx.root.calc_bounds = {0, 0, w, h}
}

ui_frame_end :: proc(ctx: ^UIContext) {
	assert(!ctx.next_pending, "ui_next_* override set with no component opened after it")
	assert(ctx.override_count == 0, "component left open at frame end")
	assert(ctx.key_depth == 0, "ui_push_key without ui_pop_key")
	assert(ctx.theme_depth == 0, "ui_push_theme without ui_pop_theme")
	ui_layout_components(ctx)
	ui_snap_components_to_pixels(ctx)
	_ui_resolve_clips(ctx)
	_ui_update_retained(ctx)
	ui_generate_draw_calls(ctx)
	_ui_sweep_retained(ctx)
}

// Endpoint-round to physical pixels so siblings stay flush
ui_snap_components_to_pixels :: proc(ctx: ^UIContext) {
	s := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer).scale_factor * ui_zoom(ctx.plugin)
	it := ui_iterate_pre_order(ctx)
	for c in ui_next_pre_order(&it) {
		x0 := math.round(c.calc_bounds.x * s) / s
		y0 := math.round(c.calc_bounds.y * s) / s
		x1 := math.round((c.calc_bounds.x + c.calc_bounds.w) * s) / s
		y1 := math.round((c.calc_bounds.y + c.calc_bounds.h) * s) / s
		c.calc_bounds = {x0, y0, x1 - x0, y1 - y0}
	}
}

// Floating components escape their ancestors' clip
_ui_resolve_clips :: proc(ctx: ^UIContext) {
	it := ui_iterate_pre_order(ctx)
	for c in ui_next_pre_order(&it) {
		c.clip_rect = ctx.root.calc_bounds if c.parent == nil || c.floating else c.parent.clip_rect
		if c.layout.clip || c.layout.scroll != {} do c.clip_rect = rect_intersect(c.clip_rect, c.calc_bounds)
	}
}

// Last frame's rects against this frame's mouse, topmost wins
_ui_hit_test :: proc(ctx: ^UIContext) {
	ctx.hovered_id = 0
	ctx.scroll_target = {}
	ctx.popup_blocks_mouse = false
	top, block_z: u32
	scroll_z: [Axis]u32
	for &r in ctx.retained {
		if r.z == 0 || r.clip.w <= 0 || r.clip.h <= 0 do continue
		if !collide_vec2_rect(ctx.mouse.pos, r.rect) || !collide_vec2_rect(ctx.mouse.pos, r.clip) do continue
		for a in r.scroll {
			if r.z > scroll_z[a] {
				scroll_z[a] = r.z
				ctx.scroll_target[a] = r.key
			}
		}
		if r.blocks {
			ctx.popup_blocks_mouse = true
			block_z = max(block_z, r.z)
		}
		if (r.blocks || r.interactive) && r.z > top {
			top = r.z
			ctx.hovered_id = r.key if r.interactive else 0
		}
	}
	// only the dragged widget hovers mid drag
	if ctx.active_id != 0 && .Left in ctx.mouse.down && ctx.hovered_id != ctx.active_id do ctx.hovered_id = 0
	// a popup over the scroll component takes the wheel
	for a in Axis {
		if scroll_z[a] < block_z do ctx.scroll_target[a] = 0
	}
}

_comp_theme :: proc(ctx: ^UIContext, c: ^Component) -> ^Theme {
	return c.theme if c.theme != nil else &ctx.theme
}

// Rects and draw order for next frame's hit test, plus hover and active animation
_ui_update_retained :: proc(ctx: ^UIContext) {
	for &r in ctx.retained do r.z = 0
	z: u32
	active_seen := false
	it := ui_iterate_draw_order(ctx)
	for c in ui_next_draw_order(&it) {
		if !c.interactive && !c.blocks_input && c.layout.scroll == {} {
			if c.measured do _ui_retained_get(ctx, c.id).rect = c.calc_bounds
			continue
		}
		r := _ui_retained_get(ctx, c.id)
		disabled := _comp_theme(ctx, c).disabled
		z += 1
		r.z = 0 if disabled else z
		r.blocks = c.blocks_input
		r.interactive = c.interactive
		r.scroll = c.layout.scroll
		r.parent = c.parent.id
		r.rect = c.calc_bounds
		r.clip = c.clip_rect
		_approach(&r.hover_t, f32(1) if c.id == ctx.hovered_id && !disabled else 0, 14, ctx.plugin.frame_dt)
		_approach(&r.active_t, f32(1) if c.id == ctx.active_id else 0, 14, ctx.plugin.frame_dt)
		c.retained = r
		if c.id == ctx.active_id do active_seen = true
		// the parent's clip, so points on the edge stay grabbable
		region_clip := ctx.root.calc_bounds if c.floating else c.parent.clip_rect
		for h := c.regions; h != nil; h = h.next {
			hr := _ui_retained_get(ctx, h.key)
			z += 1
			hr.z = 0 if r.z == 0 else z
			hr.interactive = true
			hr.parent = c.id
			hr.rect = {c.calc_bounds.x + h.rect.x, c.calc_bounds.y + h.rect.y, h.rect.w, h.rect.h}
			hr.clip = region_clip
			if h.key == ctx.active_id do active_seen = true
		}
	}
	if !active_seen {
		_ui_end_drag_param(ctx)
		ctx.active_id = 0
	}
}

// Backward shift deletion, so probe chains stay intact without tombstones
_ui_sweep_retained :: proc(ctx: ^UIContext) {
	mask := RETAINED_SIZE - 1
	i := 0
	for i < RETAINED_SIZE {
		if ctx.retained[i].key == 0 || ctx.retained[i].touched == ctx.frame_counter {
			i += 1
			continue
		}
		hole := i
		j := i
		for {
			j = (j + 1) & mask
			k := ctx.retained[j].key
			if k == 0 do break
			home := int(k) & mask
			stays := (hole < home && home <= j) if hole <= j else (hole < home || home <= j)
			if stays do continue
			ctx.retained[hole] = ctx.retained[j]
			hole = j
		}
		ctx.retained[hole] = {}
		ctx.retained_count -= 1
	}
}

// widths before heights so height can depend on width
ui_layout_components :: proc(ctx: ^UIContext) {
	ui_size_fit_pass(ctx, true)
	ui_size_grow_pass(ctx, true)
	ui_size_fit_pass(ctx, false)
	ui_size_grow_pass(ctx, false)
	ui_position_components(ctx)
}

@(private="file")
axis_sizing :: proc(c: ^Component, horiz: bool) -> AxisSizing {
	return c.layout.w if horiz else c.layout.h
}

@(private="file")
axis_size :: proc(c: ^Component, horiz: bool) -> ^f32 {
	return &c.calc_bounds.w if horiz else &c.calc_bounds.h
}

@(private="file")
axis_padding :: proc(c: ^Component, horiz: bool) -> (lo, hi: f32) {
	if horiz do return c.layout.padding.left, c.layout.padding.right
	return c.layout.padding.top, c.layout.padding.bottom
}

@(private="file")
clamp_sizing :: proc(size: f32, s: AxisSizing) -> f32 {
	size := size
	if s.min > 0 do size = math.max(size, s.min)
	if s.max > 0 do size = math.min(size, s.max)
	return size
}

@(private="file")
grow_weight :: proc(s: AxisSizing) -> f32 {
	return s.weight if s.weight > 0 else 1
}

_along :: proc(c: ^Component, horiz: bool) -> bool {
	return c.layout.dir != .Stack && (c.layout.dir == .Horizontal) == horiz
}

_flow_count :: proc(c: ^Component) -> (n: int) {
	it := ui_iterate_children(c)
	for child in ui_next_child(&it) {
		if !child.floating do n += 1
	}
	return
}

// cols 0 takes the col_sizes count
_grid_cols :: proc(c: ^Component) -> int {
	return c.layout.cols if c.layout.cols > 0 else max(len(c.layout.col_sizes), 1)
}

_grid_track_count :: proc(c: ^Component, horiz: bool) -> int {
	cols := _grid_cols(c)
	return cols if horiz else (_flow_count(c) + cols - 1) / cols
}

_grid_col_sizing :: proc(c: ^Component, horiz: bool, t: int) -> AxisSizing {
	return c.layout.col_sizes[t] if horiz && t < len(c.layout.col_sizes) else {}
}

// Largest child in column or row t, or the column's fixed size
_grid_fit_track :: proc(c: ^Component, horiz: bool, t: int) -> (size: f32) {
	s := _grid_col_sizing(c, horiz, t)
	if s.type == .Fixed do return s.value
	if s.type == .Percent do return s.min
	cols := _grid_cols(c)
	i := 0
	it := ui_iterate_children(c)
	for child in ui_next_child(&it) {
		if child.floating do continue
		if (i % cols if horiz else i / cols) == t do size = math.max(size, axis_size(child, horiz)^)
		i += 1
	}
	return clamp_sizing(size, s)
}

// Columns or rows at the grid's current size. Grow columns share what fixed and fit ones leave
_grid_tracks :: proc(ctx: ^UIContext, c: ^Component, horiz: bool) -> []f32 {
	tracks := make([]f32, _grid_track_count(c, horiz), _ui_frame_alloc(ctx))
	lo, hi := axis_padding(c, horiz)
	content := axis_size(c, horiz)^ - lo - hi
	free := content - c.layout.gap * f32(max(len(tracks) - 1, 0))
	weights: f32
	for &size, t in tracks {
		s := _grid_col_sizing(c, horiz, t)
		size = _grid_fit_track(c, horiz, t)
		if s.type == .Percent do size = clamp_sizing(s.value * content, s)
		if s.type == .Grow {
			weights += grow_weight(s)
		} else {
			free -= size
		}
	}
	if weights == 0 do return tracks
	// pin at floor or max, then re-split
	frozen := make([]bool, len(tracks), _ui_frame_alloc(ctx))
	for {
		space, weight_sum := free, f32(0)
		for size, t in tracks {
			s := _grid_col_sizing(c, horiz, t)
			if s.type != .Grow do continue
			if frozen[t] {
				space -= size
			} else {
				weight_sum += grow_weight(s)
			}
		}
		if weight_sum == 0 do return tracks
		pinned := false
		for &size, t in tracks {
			s := _grid_col_sizing(c, horiz, t)
			if s.type != .Grow || frozen[t] do continue
			share := space * grow_weight(s) / weight_sum
			if share < size {
				frozen[t], pinned = true, true
			} else if s.max > 0 && share > s.max {
				size = s.max
				frozen[t], pinned = true, true
			}
		}
		if pinned do continue
		for &size, t in tracks {
			s := _grid_col_sizing(c, horiz, t)
			if s.type == .Grow && !frozen[t] do size = space * grow_weight(s) / weight_sum
		}
		return tracks
	}
}

@(private="file")
ui_content_size :: proc(c: ^Component, horiz: bool) -> f32 {
	size: f32
	lo, hi := axis_padding(c, horiz)
	if c.layout.dir == .Grid {
		n := _grid_track_count(c, horiz)
		for t in 0 ..< n do size += _grid_fit_track(c, horiz, t)
		if n > 1 do size += c.layout.gap * f32(n - 1)
		return size + lo + hi
	}
	along := _along(c, horiz)
	count: int
	it := ui_iterate_children(c)
	for child in ui_next_child(&it) {
		if child.floating do continue
		count += 1
		child_size := axis_size(child, horiz)^
		if along {
			size += child_size
		} else {
			size = math.max(size, child_size)
		}
	}
	if along && count > 1 do size += c.layout.gap * f32(count - 1)
	return size + lo + hi
}

// bottom-up, grow content size becomes its floor
@(private="file")
ui_size_fit_pass :: proc(ctx: ^UIContext, horiz: bool) {
	it := ui_iterate_post_order(ctx)
	for c in ui_next_post_order(&it) {
		if c == ctx.root do continue
		s := axis_sizing(c, horiz)
		size: f32
		switch s.type {
		case .Fixed: size = s.value
		case .Fit: size = clamp_sizing(ui_content_size(c, horiz), s)
		case .Grow:
			// a scrolled axis grows to the space, not the content
			scrolled := (Axis.X if horiz else .Y) in c.layout.scroll
			size = clamp_sizing(0 if scrolled else ui_content_size(c, horiz), s)
		case .Percent: size = s.min
		case .Aspect:
			assert(!horiz, "aspect sizing is height only")
			size = clamp_sizing(c.calc_bounds.w / s.value if s.value > 0 else 0, s)
		}
		axis_size(c, horiz)^ = size
	}
}

@(private="file")
ui_size_grow_pass :: proc(ctx: ^UIContext, horiz: bool) {
	it := ui_iterate_pre_order(ctx)
	for comp in ui_next_pre_order(&it) {
		if comp.layout.dir == .Grid {
			_ui_size_grid_children(ctx, comp, horiz)
		} else {
			ui_size_children_on_axis(comp, horiz)
		}
	}
}

// Growing children fill their cell, floating ones the whole grid
_ui_size_grid_children :: proc(ctx: ^UIContext, comp: ^Component, horiz: bool) {
	tracks := _grid_tracks(ctx, comp, horiz)
	lo, hi := axis_padding(comp, horiz)
	content := axis_size(comp, horiz)^ - lo - hi
	cols := _grid_cols(comp)
	i := 0
	it := ui_iterate_children(comp)
	for c in ui_next_child(&it) {
		space := content
		if !c.floating {
			space = tracks[i % cols if horiz else i / cols]
			i += 1
		}
		s := axis_sizing(c, horiz)
		if s.type == .Percent {
			axis_size(c, horiz)^ = clamp_sizing(s.value * space, s)
		} else if s.type == .Grow {
			axis_size(c, horiz)^ = math.max(axis_size(c, horiz)^, clamp_sizing(space, s))
		}
	}
}

// Wheel applied and clamped to the content, kept across frames
_ui_scroll :: proc(ctx: ^UIContext, c: ^Component) {
	offset, _ := ui_retained(ctx, c.id, Vec2f)
	for a in c.layout.scroll {
		i, horiz := int(a), a == .X
		if ctx.scroll_target[a] == c.id do offset[i] -= ctx.mouse.scroll_delta[i]
		offset[i] = clamp(offset[i], 0, math.max(ui_content_size(c, horiz) - axis_size(c, horiz)^, 0))
	}
	c.scroll = offset^
}

// Each child aligned within its cell
_ui_place_grid_children :: proc(ctx: ^UIContext, comp: ^Component) {
	col_w := _grid_tracks(ctx, comp, true)
	row_h := _grid_tracks(ctx, comp, false)
	gap := comp.layout.gap
	i := 0
	it := ui_iterate_children(comp)
	for c in ui_next_child(&it) {
		if c.floating do continue
		col, row := i % len(col_w), i / len(col_w)
		i += 1
		x := comp.calc_bounds.x + comp.layout.padding.left
		y := comp.calc_bounds.y + comp.layout.padding.top
		for w in col_w[:col] do x += w + gap
		for h in row_h[:row] do y += h + gap
		align_x := c.align_self_x.? or_else comp.layout.align_x
		align_y := c.align_self_y.? or_else comp.layout.align_y
		c.calc_bounds.x = x + (col_w[col] - c.calc_bounds.w) * align_factor(int(align_x))
		c.calc_bounds.y = y + (row_h[row] - c.calc_bounds.h) * align_factor(int(align_y))
	}
}

@(private="file")
ui_size_children_on_axis :: proc(comp: ^Component, horiz: bool) {
	along := _along(comp, horiz)
	lo, hi := axis_padding(comp, horiz)
	content := axis_size(comp, horiz)^ - lo - hi

	it := ui_iterate_children(comp)
	for c in ui_next_child(&it) {
		s := axis_sizing(c, horiz)
		if s.type == .Percent {
			axis_size(c, horiz)^ = clamp_sizing(s.value * content, s)
		} else if s.type == .Grow && (c.floating || !along) {
			axis_size(c, horiz)^ = math.max(axis_size(c, horiz)^, clamp_sizing(content, s))
		}
	}
	if !along do return

	// split leftover by weight, pin anything outside floor or max and re-split
	free := content
	count: int
	it = ui_iterate_children(comp)
	for c in ui_next_child(&it) {
		if c.floating do continue
		count += 1
		c.grow_frozen = false
		if axis_sizing(c, horiz).type != .Grow do free -= axis_size(c, horiz)^
	}
	if count > 1 do free -= comp.layout.gap * f32(count - 1)

	for {
		space := free
		weight_sum: f32
		it = ui_iterate_children(comp)
		for c in ui_next_child(&it) {
			s := axis_sizing(c, horiz)
			if c.floating || s.type != .Grow do continue
			if c.grow_frozen {
				space -= axis_size(c, horiz)^
			} else {
				weight_sum += grow_weight(s)
			}
		}
		if weight_sum == 0 do return

		// unfrozen children still hold their floor
		pinned := false
		it = ui_iterate_children(comp)
		for c in ui_next_child(&it) {
			s := axis_sizing(c, horiz)
			if c.floating || s.type != .Grow || c.grow_frozen do continue
			share := space * grow_weight(s) / weight_sum
			if share < axis_size(c, horiz)^ {
				c.grow_frozen = true
				pinned = true
			} else if s.max > 0 && share > s.max {
				axis_size(c, horiz)^ = s.max
				c.grow_frozen = true
				pinned = true
			}
		}
		if pinned do continue

		it = ui_iterate_children(comp)
		for c in ui_next_child(&it) {
			s := axis_sizing(c, horiz)
			if c.floating || s.type != .Grow || c.grow_frozen do continue
			axis_size(c, horiz)^ = space * grow_weight(s) / weight_sum
		}
		return
	}
}

@(private="file")
align_factor :: proc(align: int) -> f32 {
	return f32(align) * 0.5
}

// overflow stays pinned to the start
@(private="file")
ui_start_cursor :: proc(c: ^Component) {
	c.cursor = {c.calc_bounds.x + c.layout.padding.left, c.calc_bounds.y + c.layout.padding.top}
	c.spread = 0
	if c.layout.dir == .Stack || c.layout.dir == .Grid do return
	horiz := c.layout.dir == .Horizontal
	free := axis_size(c, horiz)^ - ui_content_size(c, horiz)
	if free <= 0 do return
	offset: f32
	switch c.layout.distribute {
	case .Packed:
		offset = free * align_factor(int(c.layout.align_x) if horiz else int(c.layout.align_y))
	case .SpaceBetween:
		if n := _flow_count(c); n > 1 do c.spread = free / f32(n - 1)
	case .SpaceEvenly:
		// free excludes the gaps, spacing never drops below gap
		n := _flow_count(c)
		even := (free + c.layout.gap * f32(max(n - 1, 0))) / f32(n + 1)
		c.spread = math.max(even - c.layout.gap, 0)
		offset = even if even >= c.layout.gap else free / 2
	}
	if horiz {
		c.cursor.x += offset
	} else {
		c.cursor.y += offset
	}
}

ui_position_components :: proc(ctx: ^UIContext) {
	ui_start_cursor(ctx.root)
	it := ui_iterate_pre_order(ctx)

	for c in ui_next_pre_order(&it) {
		if c == ctx.root do continue
		parent := c.parent
		c.in_floating = c.floating || parent.in_floating
		pb := parent.calc_bounds
		pad := parent.layout.padding
		content_w := pb.w - pad.left - pad.right
		content_h := pb.h - pad.top - pad.bottom

		if c.floating {
			f := c.float
			switch f.anchor {
			case .Inside: {
				c.calc_bounds.x = pb.x + pad.left + (content_w - c.calc_bounds.w) * align_factor(int(f.align_x)) + f.offset.x
				c.calc_bounds.y = pb.y + pad.top + (content_h - c.calc_bounds.h) * align_factor(int(f.align_y)) + f.offset.y
			}
			case .OutsideBottom, .OutsideTop, .OutsideLeft, .OutsideRight: {
				root := ctx.root.calc_bounds
				vertical := f.anchor == .OutsideBottom || f.anchor == .OutsideTop

				main_lo := pb.y if vertical else pb.x
				main_size := pb.h if vertical else pb.w
				self_size := c.calc_bounds.h if vertical else c.calc_bounds.w
				root_lo := root.y if vertical else root.x
				root_size := root.h if vertical else root.w
				gap := f.offset.y if vertical else f.offset.x

				pos_after := main_lo + main_size + gap
				pos_before := main_lo - self_size - gap
				fits_after := pos_after + self_size <= root_lo + root_size
				fits_before := pos_before >= root_lo
				prefer_after := f.anchor == .OutsideBottom || f.anchor == .OutsideRight

				pos := pos_after if prefer_after else pos_before
				if f.flip {
					if prefer_after && !fits_after && fits_before do pos = pos_before
					if !prefer_after && !fits_before && fits_after do pos = pos_after
				}

				cross_lo := pb.x if vertical else pb.y
				cross_parent := pb.w if vertical else pb.h
				cross_self := c.calc_bounds.w if vertical else c.calc_bounds.h
				cross_align := int(f.align_x) if vertical else int(f.align_y)
				cross := cross_lo + (cross_parent - cross_self) * align_factor(cross_align)
				cross += f.offset.x if vertical else f.offset.y

				if vertical {
					c.calc_bounds.y = pos
					c.calc_bounds.x = cross
				} else {
					c.calc_bounds.x = pos
					c.calc_bounds.y = cross
				}
			}
			}

			// max() guards popups larger than the root, where lo would exceed hi
			root := ctx.root.calc_bounds
			c.calc_bounds.x = clamp(c.calc_bounds.x, root.x, math.max(root.x, root.x + root.w - c.calc_bounds.w))
			c.calc_bounds.y = clamp(c.calc_bounds.y, root.y, math.max(root.y, root.y + root.h - c.calc_bounds.h))
		} else if parent.layout.dir == .Grid {
			// placed with its siblings by _ui_place_grid_children
		} else if parent.layout.dir == .Stack {
			align_x := c.align_self_x.? or_else parent.layout.align_x
			align_y := c.align_self_y.? or_else parent.layout.align_y
			c.calc_bounds.x = pb.x + pad.left + (content_w - c.calc_bounds.w) * align_factor(int(align_x))
			c.calc_bounds.y = pb.y + pad.top + (content_h - c.calc_bounds.h) * align_factor(int(align_y))
		} else if parent.layout.dir == .Horizontal {
			align := c.align_self_y.? or_else parent.layout.align_y
			c.calc_bounds.x = parent.cursor.x
			c.calc_bounds.y = pb.y + pad.top + (content_h - c.calc_bounds.h) * align_factor(int(align))
			parent.cursor.x += c.calc_bounds.w + parent.layout.gap + parent.spread
		} else {
			align := c.align_self_x.? or_else parent.layout.align_x
			c.calc_bounds.y = parent.cursor.y
			c.calc_bounds.x = pb.x + pad.left + (content_w - c.calc_bounds.w) * align_factor(int(align))
			parent.cursor.y += c.calc_bounds.h + parent.layout.gap + parent.spread
		}
		if !c.floating {
			c.calc_bounds.x -= parent.scroll.x
			c.calc_bounds.y -= parent.scroll.y
		}

		if c.layout.scroll != {} do _ui_scroll(ctx, c)
		ui_start_cursor(c)
		if c.layout.dir == .Grid do _ui_place_grid_children(ctx, c)
	}
}

paint_panel :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_box(d, p, p.theme.surface)
}

// needs NineSlice params
paint_panel_nine_slice :: proc(d: ^DrawContext, p: ^PaintArgs) {
	if p.painter == nil do return
	ns, ok := p.painter.params.(NineSlice)
	if !ok do return
	sz := image_size(d.plugin, ns.image)
	if sz.x <= 0 || sz.y <= 0 do return
	ins := ns.insets
	kx := math.min(1, p.size.x / (ins.left + ins.right)) if ins.left + ins.right > 0 else 1
	ky := math.min(1, p.size.y / (ins.top + ins.bottom)) if ins.top + ins.bottom > 0 else 1
	xs := [4]f32{0, ins.left * kx, p.size.x - ins.right * kx, p.size.x}
	ys := [4]f32{0, ins.top * ky, p.size.y - ins.bottom * ky, p.size.y}
	us := [4]f32{0, ins.left / sz.x, 1 - ins.right / sz.x, 1}
	vs := [4]f32{0, ins.top / sz.y, 1 - ins.bottom / sz.y, 1}
	for j in 0..<3 {
		for i in 0..<3 {
			r := RectF32{xs[i], ys[j], xs[i + 1] - xs[i], ys[j + 1] - ys[j]}
			if r.w <= 0 || r.h <= 0 do continue
			draw_image(d, ns.image, r, {us[i], vs[j], us[i + 1] - us[i], vs[j + 1] - vs[j]})
		}
	}
}

paint_popup :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_box(d, p, p.theme.overlay)
}

_paint_box :: proc(d: ^DrawContext, p: ^PaintArgs, fill: ColorU8) {
	t := p.theme
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = paint_color(t, p.painter, .Fill, fill),
		border = paint_color(t, p.painter, .Border, fill),
		border_width = t.stroke,
	}, t.radius)
}

// Fill eased toward FillHover, FillActive while held or open
_paint_state_fill :: proc(p: ^PaintArgs, fill: ColorU8) -> ColorU8 {
	t, pt := p.theme, p.painter
	if .Active in p.state || .Open in p.state do return paint_color(t, pt, .FillActive, fill)
	return color_u8_lerp(paint_color(t, pt, .Fill, fill), paint_color(t, pt, .FillHover, fill), p.hover_t)
}

paint_label :: proc(d: ^DrawContext, p: ^PaintArgs) {
	w := draw_measure_text(d, p.text, p.text_size).x
	x := (p.size.x - w) * align_factor(int(p.text_align))
	draw_text(d, p.text, {x, 0}, paint_color(p.theme, p.painter, .Text, p.theme.text), p.text_size)
}

paint_button :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_button(d, p, p.theme.raised)
}

paint_momentary :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_button(d, p, color_u8_lerp(p.theme.raised, p.theme.accent, p.value_t))
}

// nothing until hovered, FillSelected when selected
paint_selectable :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	fill: ColorU8
	if .Selected in p.state {
		fill = _hovered(p, paint_color(t, pt, .FillSelected, t.overlay))
	} else {
		fill = paint_color(t, pt, .FillHover, t.overlay)
		fill.a = u8(f32(fill.a) * p.hover_t)
	}
	if fill.a > 0 do draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = fill}, t.radius * 0.5)
	text_h := draw_measure_text(d, p.text, p.text_size).y
	draw_text(d, p.text, {t.pad, (p.size.y - text_h) * 0.5}, paint_color(t, pt, .Text, t.overlay), p.text_size)
}

_hovered :: proc(p: ^PaintArgs, base: ColorU8) -> ColorU8 {
	return color_u8_lerp(base, _mix(base, p.theme.text, p.theme.hover_mix), p.hover_t)
}

_paint_button :: proc(d: ^DrawContext, p: ^PaintArgs, fill: ColorU8) {
	t, pt := p.theme, p.painter
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = _paint_state_fill(p, fill),
		border = paint_color(t, pt, .Border, fill),
		border_width = t.stroke,
	}, t.radius)
	text_color := paint_color(t, pt, .Text, fill)
	text_size := draw_measure_text(d, p.text, p.text_size)
	if p.icon.image == 0 {
		draw_text(d, p.text, (p.size - text_size) * 0.5, text_color, p.text_size)
		return
	}
	isz := icon_size(d.plugin, p.icon)
	gap := t.gap if p.text != "" else 0
	x := (p.size.x - isz.x - gap - text_size.x) * 0.5
	draw_icon(d, p.icon, {x, (p.size.y - isz.y) * 0.5, isz.x, isz.y}, text_color)
	draw_text(d, p.text, {x + isz.x + gap, (p.size.y - text_size.y) * 0.5}, text_color, p.text_size)
}

// lo is along the value axis from the zero end, thick is centered across it
_slider_rect :: proc(p: ^PaintArgs, lo, length, thick: f32) -> RectF32 {
	if p.vertical do return {(p.size.x - thick) / 2, p.size.y - lo - length, thick, length}
	return {lo, (p.size.y - thick) / 2, length, thick}
}

paint_slider :: proc(d: ^DrawContext, p: ^PaintArgs) {
	RAIL_W :: 4
	t, pt := p.theme, p.painter
	length := p.size.y if p.vertical else p.size.x
	thumb := math.min(_painter_size(pt, DEFAULT_THEME.slider.size).x, length)
	pos := p.value * (length - thumb)
	draw_rect(d, _slider_rect(p, thumb / 2, length - thumb, RAIL_W), {
		fill = paint_color(t, pt, .Track, t.accent),
		border = paint_color(t, pt, .Border, t.accent),
		border_width = 0.8,
	}, RAIL_W / 2)
	if pos > 0 do draw_rect(d, _slider_rect(p, thumb / 2, pos, RAIL_W), {fill = paint_color(t, pt, .Fill, t.accent)}, RAIL_W / 2)
	draw_rect(d, _slider_rect(p, pos, thumb, thumb), {
		fill = _paint_state_fill(p, t.accent),
		border = paint_color(t, pt, .FillActive, t.accent),
		border_width = 0.5,
	}, thumb / 2)
}

paint_knob :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	arc := pt.params.(KnobArc) or_else KNOB_ARC_DEFAULT
	color := _paint_state_fill(p, t.accent)
	center := p.size * 0.5
	radius := min(p.size.x, p.size.y) * 0.5 - arc.arc_width
	draw_arc(d, center, radius, arc.start_angle, arc.start_angle + arc.sweep, arc.track_width, {fill = paint_color(t, pt, .Track, t.accent)})
	angle := arc.start_angle + p.value * arc.sweep
	if p.value > 0.001 do draw_arc(d, center, radius, arc.start_angle, angle, arc.arc_width, {fill = color})
	dir := Vec2f{math.cos(angle), math.sin(angle)}
	draw_line(d, center + dir * 2, center + dir * (radius - arc.arc_width - 4), arc.track_width, {fill = color})
	if p.steps < 1 || p.steps > 24 || radius <= arc.arc_width do return
	for i in 0..=p.steps {
		a := arc.start_angle + f32(i) / f32(p.steps) * arc.sweep
		draw_circle(d, center + Vec2f{math.cos(a), math.sin(a)} * (radius - arc.arc_width), 1.2, {fill = paint_color(t, pt, .Track, t.accent)})
	}
}

// needs Filmstrip params, a zero painter size is the frame size
paint_knob_filmstrip :: proc(d: ^DrawContext, p: ^PaintArgs) {
	if p.painter == nil do return
	fs, ok := p.painter.params.(Filmstrip)
	if !ok || fs.frames < 1 do return
	n := f32(fs.frames)
	i := math.round(clamp(p.value, 0, 1) * (n - 1))
	uv := RectF32{i / n, 0, 1 / n, 1} if fs.horizontal else RectF32{0, i / n, 1, 1 / n}
	draw_image(d, fs.image, {0, 0, p.size.x, p.size.y}, uv)
}

paint_number_box :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = _paint_state_fill(p, t.overlay),
		border = paint_color(t, pt, .Border, t.raised),
		border_width = t.stroke,
	}, t.radius)
	text_size := draw_measure_text(d, p.text, p.text_size)
	draw_text(d, p.text, (p.size - text_size) * 0.5, paint_color(t, pt, .Text, t.text), p.text_size)
}

paint_toggle :: proc(d: ^DrawContext, p: ^PaintArgs) {
	MARGIN :: 3
	t, pt := p.theme, p.painter
	r := p.size.y / 2
	fill := color_u8_lerp(paint_color(t, pt, .Track, t.accent), paint_color(t, pt, .Fill, t.accent), p.value_t)
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = fill}, r)
	if r > MARGIN do draw_circle(d, {r + math.max(p.size.x - p.size.y, 0) * p.value_t, r}, r - MARGIN, {fill = t.on_accent})
}

paint_toggle_checkbox :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	s := math.min(p.size.x, p.size.y)
	o := Vec2f{0, (p.size.y - s) * 0.5}
	on := paint_color(t, pt, .Fill, t.accent)
	draw_rect(d, {o.x, o.y, s, s}, {
		fill = color_u8_lerp(_hovered(p, t.overlay), on, p.value_t),
		border = color_u8_lerp(paint_color(t, pt, .Border, t.overlay), on, p.value_t),
		border_width = t.stroke,
	}, s * 0.2)
	mark := t.on_accent
	mark.a = u8(f32(mark.a) * p.value_t)
	if mark.a == 0 do return
	m0, m1, m2 := o + Vec2f{0.26, 0.52} * s, o + Vec2f{0.43, 0.69} * s, o + Vec2f{0.75, 0.33} * s
	draw_line(d, m0, m1, s * 0.12, {fill = mark})
	draw_line(d, m1, m2, s * 0.12, {fill = mark})
}

paint_toggle_led :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	c := p.size * 0.5
	r := math.min(p.size.x, p.size.y) * 0.5
	on := paint_color(t, pt, .Fill, t.accent)
	glow := on
	glow.a = u8(f32(glow.a) * 0.35 * p.value_t)
	if glow.a > 0 do draw_circle(d, c, r, {fill = glow})
	draw_circle(d, c, r * 0.7, {fill = _hovered(p, color_u8_lerp(_mix(on, t.bg, 0.75), on, p.value_t))})
}

paint_toggle_power :: proc(d: ^DrawContext, p: ^PaintArgs) {
	GAP :: 0.7 // radians each side of the top
	t, pt := p.theme, p.painter
	c := p.size * 0.5
	r := math.min(p.size.x, p.size.y) * 0.5
	fill := color_u8_lerp(_hovered(p, t.raised), paint_color(t, pt, .Fill, t.accent), p.value_t)
	draw_circle(d, c, r, {fill = fill, border = paint_color(t, pt, .Border, t.raised), border_width = t.stroke})
	sym := color_u8_lerp(t.text_dim, t.on_accent, p.value_t)
	sr, w := r * 0.45, math.max(r * 0.12, 1)
	top := f32(3 * math.PI / 2)
	draw_arc(d, c, sr, top + GAP, top + 2 * math.PI - GAP, w, {fill = sym})
	draw_line(d, c - Vec2f{0, sr * 1.25}, c - Vec2f{0, sr * 0.25}, w, {fill = sym})
}

paint_drop_down :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	fill := t.raised
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = _paint_state_fill(p, fill),
		border = paint_color(t, pt, .Border, fill),
		border_width = t.stroke,
	}, t.radius)
	text_color := paint_color(t, pt, .Text, fill)
	text_h := draw_measure_text(d, p.text, p.text_size).y
	draw_text(d, p.text, {t.pad, (p.size.y - text_h) * 0.5}, text_color, p.text_size)
	cs := t.control_h / 3
	cx := p.size.x - t.pad - cs * 0.5
	cy := p.size.y * 0.5
	tip := cs * 0.25 * (-1 if .Open in p.state else 1)
	mid := Vec2f{cx, cy + tip}
	draw_line(d, {cx - cs * 0.5, cy - tip}, mid, 1.5, {fill = text_color})
	draw_line(d, mid, {cx + cs * 0.5, cy - tip}, 1.5, {fill = text_color})
}

paint_menu_item :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	if .Hover in p.state {
		draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = paint_color(t, pt, .FillSelected, t.overlay)}, t.radius * 0.5)
	}
	text_color := paint_color(t, pt, .Text, t.overlay)
	text_h := draw_measure_text(d, p.text, p.text_size).y
	draw_text(d, p.text, {t.pad * 1.5, (p.size.y - text_h) * 0.5}, text_color, p.text_size)
	if .Selected in p.state do draw_circle(d, {t.pad * 0.75, p.size.y * 0.5}, p.text_size * 0.15, {fill = text_color})
}

paint_segmented :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_box(d, p, p.theme.overlay)
}

// Fill when selected
paint_segment :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	selected := .Selected in p.state
	fill := _paint_state_fill(p, t.accent) if selected else _hovered(p, t.overlay)
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = fill}, math.max(t.radius - _SEGMENT_INSET, 0))
	text_size := draw_measure_text(d, p.text, p.text_size)
	color := t.on_accent if selected else paint_color(t, pt, .Text, t.overlay)
	draw_text(d, p.text, (p.size - text_size) * 0.5, color, p.text_size)
}

paint_radio :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	c := Vec2f{p.size.y, p.size.y} * 0.5
	r := p.size.y * 0.3
	ring := color_u8_lerp(t.text_dim, paint_color(t, pt, .Border, t.overlay), p.hover_t)
	draw_circle(d, c, r, {border = ring, border_width = t.stroke})
	if .Selected in p.state do draw_circle(d, c, r * 0.5, {fill = paint_color(t, pt, .Fill, t.accent)})
	text_h := draw_measure_text(d, p.text, p.text_size).y
	draw_text(d, p.text, {p.size.y, (p.size.y - text_h) * 0.5}, paint_color(t, pt, .Text, t.overlay), p.text_size)
}

paint_separator :: proc(d: ^DrawContext, p: ^PaintArgs) {
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = paint_color(p.theme, p.painter, .Border, p.theme.border)})
}

// title at the top left, Text recolors it
paint_section :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t := p.theme
	_paint_box(d, p, t.surface)
	color := t.text_dim
	if p.painter != nil do color = p.painter.colors[.Text].? or_else color
	draw_text(d, p.text, {t.pad, t.pad * 0.5}, color, p.text_size)
}

ui_generate_draw_calls :: proc(ctx: ^UIContext) {
	d := ctx.plugin.draw
	clip := ctx.root.calc_bounds
	draw_push_scissor(d, clip)
	it := ui_iterate_draw_order(ctx)
	for c in ui_next_draw_order(&it) {
		// an empty scissor means none to the renderers
		if c.paint == nil || c.clip_rect.w <= 0 || c.clip_rect.h <= 0 do continue
		if c.clip_rect != clip {
			clip = c.clip_rect
			draw_pop_scissor(d)
			draw_push_scissor(d, clip)
		}
		bounds := c.calc_bounds
		a := &c.paint_args
		a.size = {bounds.w, bounds.h}
		a.mouse = ctx.mouse.pos - {bounds.x, bounds.y}
		a.theme = _comp_theme(ctx, c)
		if r := c.retained; r != nil {
			a.hover_t = r.hover_t
			a.active_t = r.active_t
		}
		if a.theme.disabled {
			a.state += {.Disabled}
		} else {
			if c.interactive && c.id == ctx.hovered_id do a.state += {.Hover}
			if c.interactive && c.id == ctx.active_id do a.state += {.Active}
		}
		draw_push_offset(d, {bounds.x, bounds.y})
		if a.theme.disabled do draw_push_alpha(d, a.theme.disabled_alpha)
		c.paint(d, a)
		if a.theme.disabled do draw_pop_transform(d)
		draw_pop_transform(d)
	}
	draw_pop_scissor(d)
}

ui_component_lastchild :: proc(node: ^Component) -> ^Component {
	node := node
	for node.first_child != nil do node = node.first_child
	return node
}

ui_iterate_children :: proc(comp: ^Component) -> ComponentIterator {
	return ComponentIterator{comp.first_child}
}

ui_next_child :: proc(iter: ^ComponentIterator) -> (next: ^Component, cont: bool) {
	current_node := iter.current
	if current_node == nil do return nil, false
	iter.current = iter.current.next_sibling
	return current_node, true
}

ui_iterate_pre_order :: proc(ctx: ^UIContext) -> ComponentIterator {
	return ComponentIterator{ctx.root}
}

ui_next_pre_order :: proc(iter: ^ComponentIterator) -> (next: ^Component, cont: bool) {
	current_node := iter.current
	if current_node == nil do return nil, false

	if current_node.first_child != nil {
		iter.current = current_node.first_child
	} else {
		walk_up := current_node
		for walk_up != nil {
			if walk_up.next_sibling != nil {
				iter.current = walk_up.next_sibling
				return current_node, true
			}
			walk_up = walk_up.parent
		}
		iter.current = nil
	}

	return current_node, true
}

ui_iterate_post_order :: proc(ctx: ^UIContext) -> ComponentIterator {
	return ComponentIterator{ui_component_lastchild(ctx.root)}
}

ui_next_post_order :: proc(iter: ^ComponentIterator) -> (next: ^Component, cont: bool) {
	current_node := iter.current
	if current_node == nil do return nil, false

	if current_node.next_sibling != nil {
		iter.current = ui_component_lastchild(iter.current.next_sibling)
	} else {
		iter.current = current_node.parent
	}

	return current_node, true
}

ui_in_floating_subtree :: proc(c: ^Component) -> bool {
	for n := c; n != nil; n = n.parent {
		if n.floating do return true
	}
	return false
}

// yields in-flow components in pre-order, then floating, so floating
// content draws and hit-tests on top of everything else
DrawOrderIterator :: struct {
	ctx: ^UIContext,
	inner: ComponentIterator,
	floating_pass: bool,
}

ui_iterate_draw_order :: proc(ctx: ^UIContext) -> DrawOrderIterator {
	return DrawOrderIterator{ctx, ui_iterate_pre_order(ctx), false}
}

ui_next_draw_order :: proc(it: ^DrawOrderIterator) -> (next: ^Component, cont: bool) {
	for {
		c, ok := ui_next_pre_order(&it.inner)
		if !ok {
			if it.floating_pass do return nil, false
			it.floating_pass = true
			it.inner = ui_iterate_pre_order(it.ctx)
			continue
		}
		if c.in_floating == it.floating_pass do return c, true
	}
}

// Layout tests

@(private = "file")
test_init_ctx :: proc(ctx: ^UIContext) {
	ctx.first_chunk.count = 0
	ctx.first_chunk.next = nil
	ctx.current_chunk = &ctx.first_chunk
	ctx.component_count = 0
	ctx.key_depth = 0
	ctx.site_counts = make(map[Id]u32, allocator = context.temp_allocator)
	ctx.key_sites = make(map[Id]runtime.Source_Code_Location, allocator = context.temp_allocator)
	ctx.root = ui_alloc_component(ctx)
	ui_set_root_size(ctx, 400, 300)
	ctx.current_component = ctx.root
}

@(private = "file")
test_open_comp :: proc(ctx: ^UIContext, sizing_h, sizing_v: AxisSizing, dir: LayoutDirection = .Horizontal, child_gaps: f32 = 0) -> ^Component {
	comp := ui_open_component(ctx)
	comp.layout = {dir = dir, w = sizing_h, h = sizing_v, gap = child_gaps}
	return comp
}

@(private = "file")
test_close_comp :: proc(ctx: ^UIContext) {
	ui_close_component(ctx)
}

@(private = "file")
test_leaf :: proc(ctx: ^UIContext, sizing_h, sizing_v: AxisSizing) -> ^Component {
	comp := test_open_comp(ctx, sizing_h, sizing_v)
	test_close_comp(ctx)
	return comp
}

@(private = "file")
approx :: proc(a, b: f32, eps: f32 = 0.01) -> bool {
	return math.abs(a - b) < eps
}

@(test)
test_fixed_children_horizontal :: proc(t: ^testing.T) {
	// Two fixed-size children in a horizontal parent
	ctx: UIContext
	test_init_ctx(&ctx)
	parent := test_open_comp(&ctx, {type = .Fit}, {type = .Fit}, .Horizontal, child_gaps = 10)
	a := test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	b := test_leaf(&ctx, {type = .Fixed, value = 80}, {type = .Fixed, value = 50})
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	// Fit parent should wrap children: 100 + 10 gap + 80 = 190
	testing.expect(t, approx(parent.calc_bounds.w, 190), "parent width")
	testing.expect(t, approx(parent.calc_bounds.h, 50), "parent height")

	// Children positioned left to right
	testing.expect(t, approx(a.calc_bounds.x, 0), "a.x")
	testing.expect(t, approx(b.calc_bounds.x, 110), "b.x") // 100 + 10 gap
}

@(test)
test_grow_fills_parent :: proc(t: ^testing.T) {
	// One Grow child should fill the parent
	ctx: UIContext
	test_init_ctx(&ctx)
	child := test_leaf(&ctx, {type = .Grow}, {type = .Grow})

	ui_layout_components(&ctx)

	testing.expect(t, approx(child.calc_bounds.w, 400), "child width")
	testing.expect(t, approx(child.calc_bounds.h, 300), "child height")
}

@(test)
test_grow_distributes_evenly :: proc(t: ^testing.T) {
	// Two Grow children split parent evenly
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	a := test_leaf(&ctx, {type = .Grow}, {type = .Fixed, value = 50})
	b := test_leaf(&ctx, {type = .Grow}, {type = .Fixed, value = 50})

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.w, 200), "a width")
	testing.expect(t, approx(b.calc_bounds.w, 200), "b width")
	testing.expect(t, approx(a.calc_bounds.x, 0), "a.x")
	testing.expect(t, approx(b.calc_bounds.x, 200), "b.x")
}

@(test)
test_grow_with_fixed_sibling :: proc(t: ^testing.T) {
	// Fixed child + Grow child, Grow takes remaining space
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	ctx.root.layout.gap = 10
	fixed := test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	grow := test_leaf(&ctx, {type = .Grow}, {type = .Fixed, value = 50})

	ui_layout_components(&ctx)

	// 400 - 100 fixed - 10 gap = 290
	testing.expect(t, approx(fixed.calc_bounds.w, 100), "fixed width")
	testing.expect(t, approx(grow.calc_bounds.w, 290), "grow width")
}

@(test)
test_padding :: proc(t: ^testing.T) {
	// Parent with padding, child positioned inset
	ctx: UIContext
	test_init_ctx(&ctx)
	parent := test_open_comp(&ctx, {type = .Fit}, {type = .Fit}, .Horizontal)
	parent.layout.padding = ui_pad(15)
	child := test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	// Fit + padding: 100 + 30 = 130
	testing.expect(t, approx(parent.calc_bounds.w, 130), "parent width with padding")
	testing.expect(t, approx(parent.calc_bounds.h, 80), "parent height with padding")
	// Child offset by padding
	testing.expect(t, approx(child.calc_bounds.x, parent.calc_bounds.x + 15), "child x offset by padding")
	testing.expect(t, approx(child.calc_bounds.y, parent.calc_bounds.y + 15), "child y offset by padding")
}

@(test)
test_vertical_layout :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Vertical
	ctx.root.layout.gap = 5
	a := test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 30})
	b := test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 40})

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.y, 0), "a.y")
	testing.expect(t, approx(b.calc_bounds.y, 35), "b.y") // 30 + 5 gap
}

@(test)
test_grow_min_max_clamp :: proc(t: ^testing.T) {
	// Grow with min/max clamping
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	child := test_leaf(&ctx, {type = .Grow, min = 50, max = 150}, {type = .Fixed, value = 50})

	ui_layout_components(&ctx)

	// Parent is 400, but max clamps to 150
	testing.expect(t, approx(child.calc_bounds.w, 150), "clamped to max")
}

@(test)
test_percent_of_parent :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	a := test_leaf(&ctx, {type = .Percent, value = 0.5}, {type = .Percent, value = 0.25})

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.w, 200), "50 percent of 400")
	testing.expect(t, approx(a.calc_bounds.h, 75), "25 percent of 300")
}

@(test)
test_grow_weights :: proc(t: ^testing.T) {
	// Weighted Grow children split 1:3
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	a := test_leaf(&ctx, {type = .Grow, weight = 1}, {type = .Fixed, value = 50})
	b := test_leaf(&ctx, {type = .Grow, weight = 3}, {type = .Fixed, value = 50})

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.w, 100), "weight 1 of 4")
	testing.expect(t, approx(b.calc_bounds.w, 300), "weight 3 of 4")
}

@(test)
test_floating_skips_flow :: proc(t: ^testing.T) {
	// Floating child doesn't affect Fit sizing or flow, positions from parent origin
	ctx: UIContext
	test_init_ctx(&ctx)
	parent := test_open_comp(&ctx, {type = .Fit}, {type = .Fit}, .Horizontal, child_gaps = 10)
	a := test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	f := test_open_comp(&ctx, {type = .Fixed, value = 30}, {type = .Fixed, value = 30})
	f.floating = true
	f.float.offset = {5, 6}
	test_close_comp(&ctx)
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(parent.calc_bounds.w, 100), "fit parent ignores floating child")
	testing.expect(t, approx(a.calc_bounds.x, 0), "in-flow child position unchanged")
	testing.expect(t, approx(f.calc_bounds.x, 5), "floating x from parent origin plus offset")
	testing.expect(t, approx(f.calc_bounds.y, 6), "floating y from parent origin plus offset")
}

// The anchor itself floats Inside so its position survives the positioning pass
@(private = "file")
test_anchored_float :: proc(ctx: ^UIContext, anchor: FloatingAnchor, flip: bool, anchor_bounds: RectF32, w, h: f32) -> ^Component {
	parent := test_open_comp(ctx, {type = .Fixed, value = anchor_bounds.w}, {type = .Fixed, value = anchor_bounds.h})
	parent.floating = true
	parent.float.offset = {anchor_bounds.x, anchor_bounds.y}
	f := test_open_comp(ctx, {type = .Fixed, value = w}, {type = .Fixed, value = h})
	f.floating = true
	f.float.anchor = anchor
	f.float.flip = flip
	test_close_comp(ctx)
	test_close_comp(ctx)

	ui_layout_components(ctx)
	return f
}

@(test)
test_float_outside_bottom :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	f := test_anchored_float(&ctx, .OutsideBottom, false, {50, 40, 100, 20}, 80, 60)

	testing.expect(t, approx(f.calc_bounds.y, 60), "sits below the anchor")
	testing.expect(t, approx(f.calc_bounds.x, 50), "left-aligned to the anchor border box")
}

@(test)
test_float_flips_up_when_clipped :: proc(t: ^testing.T) {
	// anchor near the bottom of a 300-tall root, popup too tall to fit below
	ctx: UIContext
	test_init_ctx(&ctx)
	f := test_anchored_float(&ctx, .OutsideBottom, true, {50, 260, 100, 20}, 80, 60)

	testing.expect(t, approx(f.calc_bounds.y, 200), "flipped above the anchor")
}

@(test)
test_float_no_flip_stays_and_clamps :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	f := test_anchored_float(&ctx, .OutsideBottom, false, {50, 260, 100, 20}, 80, 60)

	// 280 would overflow a 300-tall root, so the clamp pulls it back to 240
	testing.expect(t, approx(f.calc_bounds.y, 240), "clamped into the root instead of flipping")
}

@(test)
test_float_outside_right_flips_left :: proc(t: ^testing.T) {
	// anchor near the right edge of a 400-wide root
	ctx: UIContext
	test_init_ctx(&ctx)
	f := test_anchored_float(&ctx, .OutsideRight, true, {330, 40, 40, 20}, 120, 50)

	testing.expect(t, approx(f.calc_bounds.x, 210), "flipped to the left of the anchor")
	testing.expect(t, approx(f.calc_bounds.y, 40), "top-aligned to the anchor on the cross axis")
}

@(test)
test_float_oversized_clamps_to_root_origin :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	f := test_anchored_float(&ctx, .OutsideBottom, true, {50, 40, 100, 20}, 500, 400)

	testing.expect(t, approx(f.calc_bounds.x, 0), "oversized float pinned to root x")
	testing.expect(t, approx(f.calc_bounds.y, 0), "oversized float pinned to root y")
}

@(test)
test_zero_layout_fits_children_in_a_row :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	panel := ui_open_component(&ctx)
	test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	test_leaf(&ctx, ui_fixed(60), ui_fixed(30))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(panel.calc_bounds.w, 100), "zero layout is a horizontal fit")
	testing.expect(t, approx(panel.calc_bounds.h, 30), "fit height is the tallest child")
}

@(test)
test_parent_aligns_children_on_both_axes :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	row := test_open_comp(&ctx, ui_fixed(200), ui_fixed(100), .Horizontal, child_gaps = 10)
	row.layout.align_x = .Right
	row.layout.align_y = .Center
	a := test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	b := test_leaf(&ctx, ui_fixed(50), ui_fixed(60))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	// 200 - (40 + 10 + 50) = 100 free on the main axis
	testing.expect(t, approx(a.calc_bounds.x, 100), "main axis pushed to the end")
	testing.expect(t, approx(b.calc_bounds.x, 150), "gap kept between aligned children")
	testing.expect(t, approx(a.calc_bounds.y, 40), "cross axis centered")
	testing.expect(t, approx(b.calc_bounds.y, 20), "cross axis centered per child")
}

@(test)
test_distribute_spreads_free_space :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	between := test_open_comp(&ctx, ui_fixed(200), ui_fixed(20), child_gaps = 10)
	between.layout.distribute = .SpaceBetween
	a := test_leaf(&ctx, ui_fixed(20), ui_fixed(20))
	test_leaf(&ctx, ui_fixed(20), ui_fixed(20))
	c := test_leaf(&ctx, ui_fixed(20), ui_fixed(20))
	test_close_comp(&ctx)
	evenly := test_open_comp(&ctx, ui_fixed(200), ui_fixed(20))
	evenly.layout.distribute = .SpaceEvenly
	d := test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	e := test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.x, 0) && approx(c.calc_bounds.x, 180), "between: ends touch the edges")
	// 120 free over 3 slots
	x := evenly.calc_bounds.x
	testing.expect(t, approx(d.calc_bounds.x - x, 40) && approx(e.calc_bounds.x - x, 120), "evenly: equal space around")
}

@(test)
test_stack_overlaps_and_aligns :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	stack := test_open_comp(&ctx, ui_fit(), ui_fit(), .Stack)
	stack.layout.align_x = .Center
	stack.layout.align_y = .Bottom
	big := test_leaf(&ctx, ui_fixed(100), ui_fixed(60))
	small := test_leaf(&ctx, ui_fixed(20), ui_fixed(10))
	fill := test_leaf(&ctx, ui_grow(), ui_grow())
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(stack.calc_bounds.w, 100) && approx(stack.calc_bounds.h, 60), "fits the largest child")
	testing.expect(t, approx(big.calc_bounds.x, 0) && approx(big.calc_bounds.y, 0), "big at origin")
	testing.expect(t, approx(small.calc_bounds.x, 40) && approx(small.calc_bounds.y, 50), "small aligned")
	testing.expect(t, approx(fill.calc_bounds.w, 100) && approx(fill.calc_bounds.h, 60), "grow fills both axes")
}

@(test)
test_aspect_height_follows_width :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	row := test_open_comp(&ctx, ui_fixed(300), ui_fit())
	a := test_leaf(&ctx, ui_grow(), ui_aspect(2))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.h, 150), "300 wide at 2:1")
	testing.expect(t, approx(row.calc_bounds.h, 150), "parent fits it")
}

@(test)
test_clip_limits_children_and_hit_test :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	clipper := test_open_comp(&ctx, ui_fixed(50), ui_fixed(50))
	clipper.layout.clip = true
	inner := test_leaf(&ctx, ui_fixed(80), ui_fixed(80))
	ui_next_float(&ctx, {})
	popup := test_leaf(&ctx, ui_fixed(80), ui_fixed(80))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)
	_ui_resolve_clips(&ctx)

	testing.expect_value(t, inner.clip_rect, RectF32{0, 0, 50, 50})
	testing.expect_value(t, popup.clip_rect, ctx.root.calc_bounds)

	_ui_retained_get(&ctx, 5)^ = {key = 5, rect = inner.calc_bounds, clip = inner.clip_rect, z = 1, interactive = true}
	ctx.mouse.pos = {70, 70}
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, 0)
	ctx.mouse.pos = {30, 30}
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, 5)
}

@(test)
test_grid_tracks_fit_largest_child :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	grid := test_open_comp(&ctx, ui_fit(), ui_fit(), .Grid, child_gaps = 10)
	grid.layout.cols = 2
	test_leaf(&ctx, ui_fixed(30), ui_fixed(10))
	test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	test_leaf(&ctx, ui_fixed(40), ui_fixed(15))
	d := test_leaf(&ctx, ui_fixed(20), ui_fixed(30))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	// columns 40 and 50, rows 20 and 30
	testing.expect(t, approx(grid.calc_bounds.w, 100) && approx(grid.calc_bounds.h, 60), "fits its tracks")
	testing.expect(t, approx(d.calc_bounds.x, 50) && approx(d.calc_bounds.y, 30), "last cell")
}

@(test)
test_grid_grow_column_and_cell_align :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	grid := test_open_comp(&ctx, ui_fixed(200), ui_fit(), .Grid)
	_ui_set_layout(&ctx, grid, {dir = .Grid, w = ui_fixed(200), cols = 2, col_sizes = {ui_fit(), ui_grow()}, align_y = .Center})
	test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	a := test_leaf(&ctx, ui_grow(), ui_fixed(10))
	test_leaf(&ctx, ui_fixed(60), ui_fixed(20))
	b := test_leaf(&ctx, ui_grow(), ui_fixed(10))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.x, 60) && approx(a.calc_bounds.w, 140), "grow column takes the rest")
	testing.expect(t, approx(a.calc_bounds.y, 5) && approx(b.calc_bounds.y, 25), "centered in its row")
}

@(test)
test_grid_grow_columns_redistribute :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	grid := test_open_comp(&ctx, ui_fixed(200), ui_fit(), .Grid)
	_ui_set_layout(&ctx, grid, {dir = .Grid, w = ui_fixed(200), col_sizes = {ui_grow(max = 20), ui_grow(), ui_grow()}})
	a := test_leaf(&ctx, ui_grow(), ui_fixed(10))
	b := test_leaf(&ctx, ui_fixed(120), ui_fixed(10))
	c := test_leaf(&ctx, ui_grow(), ui_fixed(10))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.w, 20), "capped column")
	testing.expect(t, approx(b.calc_bounds.x, 20) && approx(c.calc_bounds.x, 140), "wide column keeps its content")
	testing.expect(t, approx(c.calc_bounds.w, 60), "the rest goes to the last column")
}

@(test)
test_separator_crosses_its_parent :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	row := test_open_comp(&ctx, ui_fixed(200), ui_fixed(40))
	ui_separator(&ctx)
	test_close_comp(&ctx)
	col := test_open_comp(&ctx, ui_fixed(100), ui_fixed(80), .Vertical)
	ui_separator(&ctx)
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	v, h := row.first_child.calc_bounds, col.first_child.calc_bounds
	testing.expect(t, approx(v.w, 1) && approx(v.h, 40), "vertical line in a row")
	testing.expect(t, approx(h.w, 100) && approx(h.h, 1), "horizontal line in a column")
}

@(test)
test_section_pads_its_content :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	content: ^Component
	if ui_section(&ctx, "", {w = ui_fixed(200)}) {
		content = ctx.current_component
		test_leaf(&ctx, ui_fixed(50), ui_fixed(30))
	}

	ui_layout_components(&ctx)

	box := content.parent.calc_bounds
	testing.expect(t, approx(box.w, 200) && approx(box.h, 50), "fixed width, fit height")
	testing.expect(t, approx(content.calc_bounds.x - box.x, 10) && approx(content.calc_bounds.w, 180), "content fills the box inside its padding")
}

@(test)
test_grow_scroll_takes_the_space_not_the_content :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	test_open_comp(&ctx, ui_fixed(100), ui_fixed(100), .Horizontal)
	col := test_open_comp(&ctx, ui_fixed(50), ui_grow(), .Vertical)
	col.layout.scroll = {.Y}
	test_leaf(&ctx, ui_fixed(50), ui_fixed(300))
	test_close_comp(&ctx)
	test_close_comp(&ctx)
	ui_layout_components(&ctx)
	testing.expect_value(t, col.calc_bounds.h, 100)
}

@(test)
test_scroll_clamps_to_content :: proc(t: ^testing.T) {
	ctx: UIContext
	frame :: proc(ctx: ^UIContext, delta: f32) -> (list, first: ^Component) {
		test_init_ctx(ctx)
		list = test_open_comp(ctx, ui_fixed(50), ui_fixed(100), .Vertical)
		list.layout.scroll = {.Y}
		first = test_leaf(ctx, ui_fixed(50), ui_fixed(60))
		test_leaf(ctx, ui_fixed(50), ui_fixed(60))
		test_leaf(ctx, ui_fixed(50), ui_fixed(60))
		test_close_comp(ctx)
		ctx.scroll_target[.Y] = list.id
		ctx.mouse.scroll_delta = {0, delta}
		ui_layout_components(ctx)
		return
	}
	// 180 of content in 100
	_, first := frame(&ctx, -200)
	testing.expect_value(t, first.calc_bounds.y, -80)
	_, first = frame(&ctx, 30)
	testing.expect_value(t, first.calc_bounds.y, -50)
	list, _ := frame(&ctx, 0)
	_ui_resolve_clips(&ctx)
	testing.expect_value(t, list.clip_rect, list.calc_bounds)
}

@(test)
test_wheel_goes_to_innermost_scroll :: proc(t: ^testing.T) {
	ctx: UIContext
	_ui_retained_get(&ctx, 1)^ = {key = 1, rect = {0, 0, 100, 100}, clip = {0, 0, 100, 100}, z = 1, scroll = {.X, .Y}}
	_ui_retained_get(&ctx, 2)^ = {key = 2, rect = {0, 0, 50, 50}, clip = {0, 0, 100, 100}, z = 2, scroll = {.Y}}
	_ui_retained_get(&ctx, 3)^ = {key = 3, rect = {60, 60, 40, 40}, clip = {0, 0, 100, 100}, z = 3, blocks = true}
	ctx.mouse.pos = {10, 10}
	_ui_hit_test(&ctx)
	testing.expect(t, ctx.scroll_target == {.X = 1, .Y = 2} && ctx.hovered_id == 0, "inner takes its axis")
	ctx.mouse.pos = {70, 70}
	_ui_hit_test(&ctx)
	testing.expect(t, ctx.scroll_target == {}, "a popup on top takes the wheel")
}

@(test)
test_main_axis_center_in_column :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	col := test_open_comp(&ctx, ui_fixed(100), ui_fixed(200), .Vertical)
	col.layout.align_y = .Center
	col.layout.padding = {0, 20, 0, 0}
	a := test_leaf(&ctx, ui_fixed(10), ui_fixed(80))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	// content box is 180 tall starting at 20, child 80 tall
	testing.expect(t, approx(a.calc_bounds.y, 70), "centered within the padded content box")
}

@(test)
test_overflow_stays_pinned_to_start :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	row := test_open_comp(&ctx, ui_fixed(50), ui_fixed(20))
	row.layout.align_x = .Center
	a := test_leaf(&ctx, ui_fixed(80), ui_fixed(20))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.x, 0), "overflowing child not shifted before the start")
}

@(test)
test_next_overrides_win_over_widget_defaults :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	test_open_comp(&ctx, ui_fixed(200), ui_fixed(200), .Vertical)
	ui_next_w(&ctx, ui_fixed(120))
	ui_next_align_x(&ctx, .Right)
	// widget writes its defaults after opening
	w := ui_open_component(&ctx)
	w.layout.w = ui_fixed(30)
	w.layout.h = ui_fixed(30)
	test_close_comp(&ctx)
	plain := test_leaf(&ctx, ui_fixed(30), ui_fixed(30))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(w.calc_bounds.w, 120), "next width replaces the widget default")
	testing.expect(t, approx(w.calc_bounds.x, 80), "next align overrides the parent cross axis")
	testing.expect(t, approx(plain.calc_bounds.x, 0), "override consumed by one component only")
	testing.expect(t, !ctx.next_pending, "nothing left pending")
}

@(test)
test_next_targets_outermost_of_composite :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	ui_next_h(&ctx, ui_fixed(90))
	outer := test_open_comp(&ctx, ui_fit(), ui_fit(), .Vertical)
	inner := test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(outer.calc_bounds.h, 90), "outer panel takes the override")
	testing.expect(t, approx(inner.calc_bounds.h, 20), "inner parts keep their own sizing")
}

@(test)
test_next_float_takes_widget_out_of_flow :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	test_open_comp(&ctx, ui_fixed(300), ui_fixed(100))
	test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	ui_next_float(&ctx, {align_x = .Right, align_y = .Bottom, offset = {-5, -5}})
	f := test_leaf(&ctx, ui_fixed(30), ui_fixed(30))
	b := test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(f.calc_bounds.x, 265), "floated to the right edge plus offset")
	testing.expect(t, approx(f.calc_bounds.y, 65), "floated to the bottom edge plus offset")
	testing.expect(t, approx(b.calc_bounds.x, 50), "floated widget takes no flow space")
}

@(test)
test_grow_cross_axis_stretches_to_tallest_sibling :: proc(t: ^testing.T) {
	// two sections in a fit row, one taller, both grow vertically
	ctx: UIContext
	test_init_ctx(&ctx)
	row := test_open_comp(&ctx, ui_fit(), ui_fit(), .Horizontal, child_gaps = 10)
	short := test_open_comp(&ctx, ui_fit(), ui_grow(), .Vertical)
	short.layout.align_y = .Bottom
	knob := test_leaf(&ctx, ui_fixed(40), ui_fixed(60))
	test_close_comp(&ctx)
	tall := test_open_comp(&ctx, ui_fit(), ui_grow(), .Vertical)
	test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	test_leaf(&ctx, ui_fixed(40), ui_fixed(60))
	test_close_comp(&ctx)
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(row.calc_bounds.h, 80), "fit row counts grow children content")
	testing.expect(t, approx(short.calc_bounds.h, 80), "short section stretched to the row")
	testing.expect(t, approx(tall.calc_bounds.h, 80), "tall section keeps its content")
	testing.expect(t, approx(knob.calc_bounds.y, 20), "level with the tall section last child")
}

@(test)
test_grow_floor_pins_and_redistributes :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	big := test_open_comp(&ctx, ui_grow(), ui_fixed(10))
	test_leaf(&ctx, ui_fixed(300), ui_fixed(10))
	test_close_comp(&ctx)
	a := test_leaf(&ctx, ui_grow(), ui_fixed(10))
	b := test_leaf(&ctx, ui_grow(), ui_fixed(10))

	ui_layout_components(&ctx)

	// even share 133 is below the 300 floor
	testing.expect(t, approx(big.calc_bounds.w, 300), "pinned at its content")
	testing.expect(t, approx(a.calc_bounds.w, 50), "rest split evenly")
	testing.expect(t, approx(b.calc_bounds.w, 50), "rest split evenly")
	testing.expect(t, approx(b.calc_bounds.x, 350), "positions follow")
}

@(test)
test_grow_max_pins_and_redistributes :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	a := test_leaf(&ctx, ui_grow(max = 50), ui_fixed(10))
	b := test_leaf(&ctx, ui_grow(), ui_fixed(10))
	c := test_leaf(&ctx, ui_grow(), ui_fixed(10))

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.w, 50), "capped at max")
	testing.expect(t, approx(b.calc_bounds.w, 175), "remaining space re-split")
	testing.expect(t, approx(c.calc_bounds.w, 175), "remaining space re-split")
}

@(test)
test_equal_grow_weights_split_evenly_despite_content :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	a := test_open_comp(&ctx, ui_grow(), ui_fixed(10))
	test_leaf(&ctx, ui_fixed(120), ui_fixed(10))
	test_close_comp(&ctx)
	b := test_leaf(&ctx, ui_grow(), ui_fixed(10))

	ui_layout_components(&ctx)

	testing.expect(t, approx(a.calc_bounds.w, 200), "content below the share doesn't skew the split")
	testing.expect(t, approx(b.calc_bounds.w, 200), "content below the share doesn't skew the split")
}

@(test)
test_spacers :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	row := test_open_comp(&ctx, ui_fixed(300), ui_fixed(20))
	test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	ui_spacer(&ctx, 25)
	b := test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	ui_spacer(&ctx)
	c := test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(b.calc_bounds.x, 75), "fixed spacer on the main axis")
	testing.expect(t, approx(c.calc_bounds.x, 250), "grow spacer pushes the rest to the end")
	testing.expect(t, approx(row.calc_bounds.h, 20), "spacers add nothing on the cross axis")
}

@(test)
test_width_resolves_before_height :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Vertical
	p := test_open_comp(&ctx, ui_grow(), ui_percent(0.5))
	c := test_leaf(&ctx, ui_percent(0.25), ui_grow())
	test_close_comp(&ctx)

	ui_layout_components(&ctx)

	testing.expect(t, approx(p.calc_bounds.w, 400), "parent grows across")
	testing.expect(t, approx(p.calc_bounds.h, 150), "parent half the root height")
	testing.expect(t, approx(c.calc_bounds.w, 100), "child percent of the grown width")
	testing.expect(t, approx(c.calc_bounds.h, 150), "child grows on the cross axis")
}

@(test)
test_component_pool_grows_past_chunk_limit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.root.layout.dir = .Vertical
	count :: 600
	last: ^Component
	for _ in 0 ..< count {
		last = test_leaf(&ctx, ui_fixed(10), ui_fixed(2))
	}
	ui_layout_components(&ctx)
	testing.expect_value(t, ctx.component_count, count + 1)
	testing.expect(t, approx(last.calc_bounds.y, f32((count - 1) * 2)), "last component laid out")
}

_TEST_ACCENT :: ColorU8{1, 2, 3, 0xff}

@(test)
test_theme_scoped_push_pops_at_block_end :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	inner: ^Component
	{
		th := ui_push_theme_scoped(&ctx)
		th.accent = _TEST_ACCENT
		testing.expect_value(t, ui_theme(&ctx).accent, _TEST_ACCENT)
		inner = test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	}
	outer := test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	testing.expect_value(t, ui_theme(&ctx).accent, DEFAULT_THEME.accent)
	testing.expect(t, inner.theme != nil && inner.theme.accent == _TEST_ACCENT, "scoped component retains pushed theme for draw")
	testing.expect(t, outer.theme == nil, "outer component uses ctx.theme")
}

@(test)
test_next_widget_theme_covers_one_subtree :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	ui_next_widget_theme(&ctx).accent = _TEST_ACCENT
	parent := test_open_comp(&ctx, ui_fit(), ui_fit())
	child := test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	test_close_comp(&ctx)
	after := test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	testing.expect(t, parent.theme != nil && parent.theme.accent == _TEST_ACCENT, "next widget gets the theme")
	testing.expect(t, child.theme == parent.theme, "its children share it")
	testing.expect(t, after.theme == nil, "popped when the widget closes")
	testing.expect_value(t, ctx.theme_depth, 0)
}

@(test)
test_paint_color_pins_and_derives :: proc(t: ^testing.T) {
	th := DEFAULT_THEME
	testing.expect_value(t, paint_color(&th, &th.knob, .Fill, th.accent), th.accent)
	testing.expect_value(t, paint_color(&th, &th.toggle, .Fill, th.accent), ColorU8{0x57, 0x72, 0x77, 0xff})
	th.raised.a = 0x80
	testing.expect_value(t, paint_color(&th, &th.button, .FillHover, th.raised).a, u8(0x80))
}

_test_cond_sibling :: proc(ctx: ^UIContext, cond: bool) -> Id {
	test_init_ctx(ctx)
	if cond {
		ui_open_component(ctx)
		ui_close_component(ctx)
	}
	c := ui_open_component(ctx)
	ui_close_component(ctx)
	return c.id
}

_test_row :: proc(ctx: ^UIContext, items: []int, keyed: bool) -> (ids: [4]Id) {
	test_init_ctx(ctx)
	for v, i in items {
		if keyed do ui_push_key(ctx, v)
		ids[i] = ui_open_component(ctx).id
		ui_close_component(ctx)
		if keyed do ui_pop_key(ctx)
	}
	return
}

@(test)
test_keys_follow_site_count_and_key_scope :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	testing.expect_value(t, _test_cond_sibling(&ctx, true), _test_cond_sibling(&ctx, false))
	auto := _test_row(&ctx, []int{1, 2, 3}, false)
	testing.expect(t, auto[0] != auto[1] && auto[1] != auto[2], "loop items get distinct keys")
	testing.expect_value(t, _test_row(&ctx, []int{1, 3}, false)[1], auto[1])
	keyed := _test_row(&ctx, []int{1, 2, 3}, true)
	testing.expect_value(t, _test_row(&ctx, []int{1, 3}, true)[1], keyed[2])
}

@(test)
test_retained_payload_and_sweep :: proc(t: ^testing.T) {
	ctx: UIContext
	ctx.frame_counter = 1
	s, fresh := ui_retained(&ctx, 1, [2]f32)
	testing.expect(t, fresh, "new entry is fresh")
	s[0] = 5
	s, fresh = ui_retained(&ctx, 1, [2]f32)
	testing.expect(t, !fresh && s[0] == 5, "payload kept")
	_, fresh = ui_retained(&ctx, 1, f32)
	testing.expect(t, fresh, "type change resets the payload")

	// same home slot, so the survivor has to shift back over the swept ones
	_ui_retained_get(&ctx, 1 + RETAINED_SIZE)
	_ui_retained_get(&ctx, 1 + 2 * RETAINED_SIZE).hover_t = 0.5
	ctx.frame_counter = 2
	_ui_retained_get(&ctx, 1 + 2 * RETAINED_SIZE)
	_ui_sweep_retained(&ctx)
	testing.expect_value(t, ctx.retained_count, 1)
	testing.expect_value(t, ctx.retained[1].key, 1 + 2 * RETAINED_SIZE)
	testing.expect_value(t, _ui_retained_get(&ctx, 1 + 2 * RETAINED_SIZE).hover_t, 0.5)
}

_test_signal_frame :: proc(ctx: ^UIContext, mouse: MouseState) -> Signal {
	ctx.mouse = mouse
	_ui_hit_test(ctx)
	test_init_ctx(ctx)
	c := ui_open_component(ctx)
	s := ui_signal(ctx, c)
	ui_close_component(ctx)
	c.retained.rect = {10, 10, 20, 20}
	c.retained.clip = ctx.root.calc_bounds
	c.retained.z = 1
	c.retained.interactive = true
	return s
}

@(test)
test_signal_click_lands_on_its_frame :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, s.hovered && s.pressed && s.dragging && !s.clicked, "press")
	s = _test_signal_frame(&ctx, {pos = {18, 12}, released = {.Left}})
	testing.expect(t, s.released && s.clicked, "release over it clicks")
	testing.expect_value(t, s.drag_delta, Vec2f{3, -3})
	testing.expect_value(t, ctx.active_id, 0)

	blocker := _ui_retained_get(&ctx, 99)
	blocker^ = {key = 99, rect = {0, 0, 50, 50}, clip = {0, 0, 50, 50}, z = 2, blocks = true}
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, !s.hovered && ctx.popup_blocks_mouse, "a popup on top blocks it")
}

@(test)
test_hit_test_scroll_hover_and_drag_owner :: proc(t: ^testing.T) {
	ctx: UIContext
	test_init_ctx(&ctx)
	_ui_retained_get(&ctx, 1)^ = {key = 1, rect = {0, 0, 100, 100}, clip = {0, 0, 100, 100}, z = 1, scroll = {.Y}, interactive = true}
	_ui_retained_get(&ctx, 2)^ = {key = 2, rect = {0, 0, 50, 50}, clip = {0, 0, 100, 100}, z = 2, interactive = true}
	ctx.mouse.pos = {70, 70}
	_ui_hit_test(&ctx)
	testing.expect(t, ctx.hovered_id == 1 && ctx.scroll_target[.Y] == 1, "an interactive scroll area hovers and scrolls")
	ctx.active_id = 1
	ctx.mouse = {pos = {20, 20}, down = {.Left}}
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, 0)
	ctx.mouse = {pos = {20, 20}, released = {.Left}}
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, 2)
}

_test_region_frame :: proc(ctx: ^UIContext, mouse: MouseState, pos: ^Vec2f) -> (canvas: Signal, point: PointSignal) {
	ctx.mouse = mouse
	_ui_hit_test(ctx)
	test_init_ctx(ctx)
	c := test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
	canvas = ui_signal(ctx, c)
	test_close_comp(ctx)
	point = ui_drag_point(ctx, pos, 0, 10)
	ui_layout_components(ctx)
	_ui_resolve_clips(ctx)
	_ui_update_retained(ctx)
	return
}

@(test)
test_drag_point_sits_above_its_canvas :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	pos := Vec2f{0.5, 0.5}
	_test_region_frame(&ctx, {}, &pos)
	_test_region_frame(&ctx, {}, &pos) // the point needs the canvas size from a frame before
	c, p := _test_region_frame(&ctx, {pos = {50, 50}}, &pos)
	testing.expect(t, p.hovered && !c.hovered, "point takes the hover")
	c, p = _test_region_frame(&ctx, {pos = {10, 10}}, &pos)
	testing.expect(t, !p.hovered && c.hovered, "canvas elsewhere")

	_test_region_frame(&ctx, {pos = {52, 50}}, &pos)
	_, p = _test_region_frame(&ctx, {pos = {52, 50}, down = {.Left}, pressed = {.Left}}, &pos)
	testing.expect(t, p.pressed && p.dragging && !p.changed, "press grabs without a jump")
	_, p = _test_region_frame(&ctx, {pos = {72, 30}, down = {.Left}}, &pos)
	testing.expect(t, p.changed && approx(pos.x, 0.7) && approx(pos.y, 0.3), "moves by the delta")
	_test_region_frame(&ctx, {pos = {300, -100}, down = {.Left}}, &pos)
	testing.expect_value(t, pos, Vec2f{1, 0})
	_, p = _test_region_frame(&ctx, {pos = {300, -100}, released = {.Left}}, &pos)
	testing.expect(t, p.released && !p.dragging && ctx.active_id == 0, "release")
	_, p = _test_region_frame(&ctx, {pos = {98, 2}}, &pos)
	testing.expect(t, p.hovered, "hit box follows the point, past the canvas edge")
}

@(test)
test_stepped_drag_snaps_by_total_distance :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx := UIContext{theme = DEFAULT_THEME}
	v: f32
	bind := FloatBinding{&v, 0, 1}
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	_ui_vertical_drag(&ctx, s, bind, 4)
	for y in ([]f32{13, 11, 9, 7, 5, 3}) {
		s = _test_signal_frame(&ctx, {pos = {15, y}, down = {.Left}})
		_ui_vertical_drag(&ctx, s, bind, 4)
	}
	testing.expect_value(t, v, 0)
	s = _test_signal_frame(&ctx, {pos = {15, -15}, down = {.Left}})
	_ui_vertical_drag(&ctx, s, bind, 4)
	testing.expect_value(t, v, 0.25)
}

@(test)
test_ui_size_reads_last_frame :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	sizes: [2]Vec2f
	for &got in sizes {
		test_init_ctx(&ctx)
		test_open_comp(&ctx, ui_fixed(120), ui_fixed(40))
		got = ui_size(&ctx)
		test_close_comp(&ctx)
		ui_layout_components(&ctx)
		_ui_update_retained(&ctx)
	}
	testing.expect_value(t, sizes[0], Vec2f{})
	testing.expect_value(t, sizes[1], Vec2f{120, 40})
}

@(test)
test_edit_reads_keys_until_it_ends :: proc(t: ^testing.T) {
	ctx: UIContext
	ctx.keys.pressed = {.Enter}
	ctx.keys.text_len = copy(ctx.keys.text[:], "ab")
	testing.expect(t, !ui_key_pressed(&ctx, .Enter) && ui_text_input(&ctx) == "", "nothing editing")
	ui_edit_begin(&ctx, 7)
	testing.expect(t, ui_key_pressed(&ctx, .Enter) && ui_text_input(&ctx) == "ab", "editing")

	_ui_update_edit(&ctx)
	testing.expect(t, ui_editing(&ctx, 7) && !ui_editing(&ctx, 8), "kept while its widget asks")
	ctx.hovered_id = 7
	ctx.mouse.pressed = {.Left}
	_ui_update_edit(&ctx)
	testing.expect(t, ui_editing(&ctx, 7), "a click on it keeps it")
	ctx.hovered_id = 0
	_ui_update_edit(&ctx)
	testing.expect_value(t, ctx.edit_key, 0)

	ui_edit_begin(&ctx, 7)
	ctx.mouse = {}
	ctx.keys.focus_lost = true
	_ui_update_edit(&ctx)
	testing.expect_value(t, ctx.edit_key, 0)
	ctx.keys = {}

	ui_edit_begin(&ctx, 7)
	ctx.mouse = {}
	_ui_update_edit(&ctx)
	_ui_update_edit(&ctx)
	testing.expect_value(t, ctx.edit_key, 0)
}

@(test)
test_disabled_ignores_input_and_releases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, s.dragging, "press")
	ctx.theme.disabled = true
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}})
	testing.expect(t, s.released && !s.clicked && !s.hovered, "disabling mid drag releases without a click")
	testing.expect_value(t, ctx.active_id, 0)
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, !s.pressed && !s.dragging, "presses are ignored")
}

@(test)
test_detached_component_clears_hitbox_immediately :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	frame :: proc(ctx: ^UIContext, detach: bool) -> (behind_id, overlay_id: Id) {
		ctx.frame_counter += 1
		test_init_ctx(ctx)
		behind := test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
		ui_signal(ctx, behind)
		behind_id = behind.id
		overlay := test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
		overlay.floating = true
		ui_signal(ctx, overlay)
		overlay_id = overlay.id
		test_close_comp(ctx)
		if detach {
			behind.first_child = nil
			behind.last_child = nil
		}
		test_close_comp(ctx)
		ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		_ui_sweep_retained(ctx)
		return
	}
	behind_id, overlay_id := frame(&ctx, false)
	ctx.mouse.pos = {20, 20}
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, overlay_id)
	frame(&ctx, true)
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, behind_id)
}
