package sdk

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:log"
import "core:strings"
import "core:testing"
import b "../bridge"

Cursor :: b.Cursor
FileFilter :: b.FileFilter
FileDialogMode :: b.FileDialogMode
FileDialogStatus :: b.FileDialogStatus
FileDialogRequest :: b.FileDialogRequest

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

SegmentedStyle :: struct {
	inset: f32,
}

CustomPainterParams :: struct {
	ptr: rawptr,
	type: typeid,
}

PainterParams :: union { KnobArc, Filmstrip, NineSlice, SegmentedStyle, CustomPainterParams }

painter_make_custom_params :: proc(data: ^$T) -> CustomPainterParams {
	return {ptr = data, type = typeid_of(T)}
}

painter_get_params :: proc(p: ^Painter, $T: typeid) -> ^T {
	if p == nil do return nil
	when T == KnobArc || T == Filmstrip || T == NineSlice || T == SegmentedStyle {
		if v, ok := &p.params.(T); ok do return v
		return nil
	} else {
		cp, ok := p.params.(CustomPainterParams)
		if ok && cp.type == typeid_of(T) do return (^T)(cp.ptr)
		return nil
	}
}

AlignX :: enum { Left, Center, Right, }
AlignY :: enum { Top, Center, Bottom, }

WidgetState :: enum { Hover, Active, Open, Selected, Disabled, ReadOnly, Bipolar, Modulated, Clipped }

DragMode :: enum { Relative, Absolute }
ResetGesture :: enum { DoubleClick, KeyModClick }

WidgetEditSettings :: struct {
	drag_mode: DragMode,
	drag_pixels: f32,
	fine_key_mod: b.KeyModifierSet,
	fine_scale: f32,
	wheel_step: f32,
	reset_gestures: bit_set[ResetGesture],
	gesture_idle_ms: f32,
}

WidgetEditArgs :: struct {
	orientation: Orientation,
	drag_mode: Maybe(DragMode), // nil = theme.edit_settings.drag_mode
	thumb_inset: f32, // thumb half-width for .Absolute sliders
}

_DEFAULT_EDIT_SETTINGS :: WidgetEditSettings{
	drag_mode = .Relative,
	drag_pixels = 200,
	fine_key_mod = {.Shift},
	fine_scale = 0.1,
	wheel_step = 0.02,
	reset_gestures = {.DoubleClick, .KeyModClick},
	gesture_idle_ms = 500,
}

_edit_settings :: proc(t: ^Theme) -> WidgetEditSettings {
	e := t.edit_settings
	if e.drag_pixels <= 0 do e.drag_pixels = _DEFAULT_EDIT_SETTINGS.drag_pixels
	if e.fine_scale <= 0 do e.fine_scale = _DEFAULT_EDIT_SETTINGS.fine_scale
	if e.wheel_step <= 0 do e.wheel_step = _DEFAULT_EDIT_SETTINGS.wheel_step
	if e.gesture_idle_ms <= 0 do e.gesture_idle_ms = _DEFAULT_EDIT_SETTINGS.gesture_idle_ms
	return e
}

TextOverflow :: enum { Clip, Ellipsis, Wrap }

ScrollPaintData :: struct { lo, hi: f32 }

MeterPaintData :: struct {
	levels: []f32, // normalized 0..1 per channel, frame-allocated
	peaks: []f32,
	clipped: []bool,
	min_db, max_db: f32,
}

TextPaintData :: struct {
	lines: []string, // frame-allocated when overflow == .Wrap
	overflow: TextOverflow,
}

PaintData :: union {
	ScrollPaintData,
	MeterPaintData,
	TextPaintData,
}

// Drawn in local coordinates, from {0, 0} to size
PaintArgs :: struct {
	size: Vec2f,
	mouse_local: Vec2f,
	value: f32, // normalized
	modulation_value: f32, // normalized modulated value when .Modulated in state
	steps: int, // 0 = continuous
	index, count: int, // item position inside choices, tabs, lists, menus
	text: string,
	text_style: TextStyle,
	text_align: AlignX,
	icon: Icon,
	orientation: Orientation,
	state: bit_set[WidgetState],
	hover_t, active_t, value_t: f32, // animated 0..1
	theme: ^Theme,
	painter: ^Painter, // for its colors and params, nil for canvases
	widget_data: PaintData,
	user_ptr: rawptr,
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
	control_bg: ColorU8,
	inset_bg: ColorU8,
	popup_bg: ColorU8,
	track: ColorU8,
	border: ColorU8,
	border_dim: ColorU8,
	text: ColorU8,
	text_dim: ColorU8,
	text_on_accent: ColorU8,
	accent: ColorU8,
	danger: ColorU8,

	// hover and active mix toward text, selected toward accent
	hover_mix: f32,
	active_mix: f32,
	selected_mix: f32,
	disabled_alpha: f32,

	pad: f32,
	gap: f32,
	radius: f32,
	border_width: f32,
	control_h: f32,
	text_style: [TextRole]TextStyle,
	default_text_role: TextRole,
	text_overflow: TextOverflow,
	edit_settings: WidgetEditSettings,

	panel, popup, label, button, knob, slider, toggle, led: Painter,
	drop_down, segmented_frame, segment, radio, list_item, input: Painter,
	tab, section, separator, scrollbar, meter: Painter,
}

DEFAULT_KNOB_ARC :: KnobArc{
	start_angle = f32(3 * math.PI / 4),
	sweep = f32(3 * math.PI / 2),
	arc_width = 5,
	track_width = 3,
}

_TEXT_STYLES :: [TextRole]TextStyle{
	.Body = {size = DEFAULT_FONT_SIZE},
	.Small = {size = 16},
	.Caption = {size = 12},
	.Title = {size = 28},
	.Value = {size = DEFAULT_FONT_SIZE},
}

theme_text_style :: proc(t: ^Theme, role: TextRole) -> TextStyle {
	s := t.text_style[role]
	if s.size <= 0 {
		defaults := _TEXT_STYLES
		s.size = defaults[role].size
	}
	if s.color == nil {
		s.color = t.text_dim if role == .Caption else t.text
	}
	return s
}

DEFAULT_THEME :: Theme{
	bg = {0x1b, 0x1c, 0x19, 0xff},
	surface = {0x1b, 0x1c, 0x19, 0xff},
	control_bg = {0x4e, 0x50, 0x52, 0xff},
	inset_bg = {0x14, 0x15, 0x12, 0xff},
	popup_bg = {0x26, 0x28, 0x23, 0xff},
	track = {0xcc, 0xc5, 0xb9, 0xff},
	border = {0xe9, 0xe6, 0xde, 0xff},
	border_dim = {0x50, 0x50, 0x50, 0xff},
	text = {0xe9, 0xe6, 0xde, 0xff},
	text_dim = {0x9a, 0x97, 0x8f, 0xff},
	text_on_accent = {0xeb, 0xed, 0xe9, 0xff},
	accent = {0x8d, 0xb3, 0x67, 0xff},
	danger = {0xe0, 0x48, 0x48, 0xff},

	hover_mix = 0.08,
	active_mix = 0.16,
	selected_mix = 0.22,
	disabled_alpha = 0.4,

	pad = 10,
	gap = 4,
	radius = 10,
	border_width = 1.2,
	control_h = 24,
	text_style = _TEXT_STYLES,
	edit_settings = _DEFAULT_EDIT_SETTINGS,

	slider = {size = {20, 0}},
	toggle = {size = {40, 22}},
	led = TOGGLE_LED,
	scrollbar = {size = {6, 0}},
	meter = {size = {8, 0}},
}

// keeps base alpha
_mix :: proc(base, toward: ColorU8, t: f32) -> ColorU8 {
	c := color_u8_lerp(base, toward, t)
	c.a = base.a
	return c
}

_luma :: proc(c: ColorU8) -> f32 {
	return (0.2126 * f32(c.r) + 0.7152 * f32(c.g) + 0.0722 * f32(c.b)) / 255
}

_mix_contrast :: proc(base, target: ColorU8, t: f32) -> ColorU8 {
	lb := _luma(base)
	toward := target
	if abs(lb - _luma(target)) < 0.2 {
		toward = ColorU8{0xff, 0xff, 0xff, 0xff} if lb < 0.5 else ColorU8{0x00, 0x00, 0x00, 0xff}
	}
	return _mix(base, toward, t)
}

_disabled_alpha :: proc(t: ^Theme) -> f32 {
	return t.disabled_alpha if t.disabled_alpha > 0 else DEFAULT_THEME.disabled_alpha
}

// fill is the painter kind's default when .Fill isn't pinned
paint_get_color :: proc(t: ^Theme, p: ^Painter, c: ColorRole, fill: ColorU8) -> ColorU8 {
	base := fill
	if p != nil {
		if pinned, ok := p.colors[c].?; ok do return pinned
		base = p.colors[.Fill].? or_else fill
	}
	switch c {
	case .Fill: return base
	case .FillHover: return _mix_contrast(base, t.text, t.hover_mix)
	case .FillActive: return _mix_contrast(base, t.text, t.active_mix)
	case .FillSelected: return _mix_contrast(base, t.accent, t.selected_mix)
	case .Track: return t.track
	case .Text: return t.text
	case .Border: return t.border
	}
	return base
}

// Persists across frames; mid-frame calls apply starting next frame
ui_set_theme :: proc(ctx: ^UIContext, theme: Theme) {
	if ctx.current_component == nil {
		ctx.theme = theme
		return
	}
	ctx.pending_theme = new_clone(theme, ui_frame_allocator(ctx))
}

ui_theme :: proc(ctx: ^UIContext) -> ^Theme {
	return ctx.active_theme if ctx.active_theme != nil else &ctx.theme
}

ui_frame_allocator :: proc(ctx: ^UIContext) -> mem.Allocator {
	return ctx.plugin.host.frame_allocator if (ctx.plugin != nil && ctx.plugin.host != nil) else context.temp_allocator
}

_ui_session_alloc :: proc(ctx: ^UIContext) -> mem.Allocator {
	return ctx.plugin.host.session_allocator if (ctx.plugin != nil && ctx.plugin.host != nil) else context.temp_allocator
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
	t := new_clone(theme, ui_frame_allocator(ctx))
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
ui_edit_next_theme :: proc(ctx: ^UIContext) -> ^Theme {
	if ctx.next.theme == nil {
		ctx.next.theme = new_clone(ui_theme(ctx)^, ui_frame_allocator(ctx))
		ctx.next_pending = true
	}
	return ctx.next.theme
}

@(deferred_in = _ui_disabled_end)
ui_disabled_scoped :: proc(ctx: ^UIContext, disabled: bool) -> bool {
	if disabled do ctx.disabled_depth += 1
	return true
}
_ui_disabled_end :: proc(ctx: ^UIContext, disabled: bool) {
	if disabled do ctx.disabled_depth -= 1
}

Id :: u64

RETAINED_PAYLOAD_SIZE :: 64
_RETAINED_CHUNK_SIZE :: 256
_RETAINED_MAX :: 16384

Retained :: struct #align(16) {
	payload: [RETAINED_PAYLOAD_SIZE]u8, // 16 byte aligned
	payload_type: typeid,
	key: Id,
	parent: Id,
	glide_group: Id,
	rect: RectF32, // last frame
	clip: RectF32,
	hover_t, active_t: f32,
	touched: u32,
	z: u32, // draw order, zero = not hit tested
	blocks: bool,
	interactive: bool,
	accepts_drag: bit_set[DragKind],
	disabled: bool,
	has_rect: bool,
	circle: bool,
	scroll: bit_set[Axis],
}

Signal :: struct {
	id: Id,
	hovered, pressed, released, clicked, double_clicked, right_clicked: bool,
	dragging: bool,
	changed: bool,
	drag_offset: Vec2f, // since press
	mouse_local: Vec2f, // mouse relative to last frame's top left
	size: Vec2f, // last frame
	key_mods: b.KeyModifierSet,
}

PointConstraint :: struct {
	axis: enum { Both, X, Y },
	bounds: Maybe(RectF32), // 0..1 space, nil = {0, 0, 1, 1}
}

DragKind :: enum { File, Widget }

DragPayload :: struct {
	tag: u32,
	data: rawptr,
}

HitRegion :: struct {
	next: ^HitRegion,
	key: Id,
	glide_group: Id,
	rect: RectF32, // parent local
	norm_pos: Vec2f,
	radius: f32,
	index: int,
	circle: bool,
	normalized: bool,
	paint: PaintProc,
	retained: ^Retained,
}

Component :: struct {
	id: Id,
	glide_group: Id,
	interactive: bool, // set by ui_make_interactive
	disabled: bool,
	layout: Layout,
	// overrides parent cross-axis alignment
	align_self_x: Maybe(AlignX),
	align_self_y: Maybe(AlignY),
	col_span: int, // grid, 0 or 1 = single column
	explicit_rect: Maybe(RectF32), // parent-content design coords, out of flow, clipped by parent

	// out of flow, drawn on top, clamped to root
	floating: bool,
	float_depth: u8, // floating roots are one above their parent
	float: FloatPlacement,
	float_anchor: ^Component, // nil = parent
	blocks_input: bool, // swallows hover for anything underneath
	accepts_drag: bit_set[DragKind],

	// sized at frame end, widths before heights
	calc_bounds: RectF32,
	cursor: Vec2f, // positioning pass scratch
	spread: f32, // positioning pass scratch, extra gap from distribute
	clip_rect: RectF32, // after snapping
	grow_frozen: bool, // grow pass scratch
	grid_col_w, grid_row_h: []f32, // solved grid tracks, frame-allocated
	wrap_row: int, // row index assigned by _ui_wrap_pass
	wrap_row_count: int, // number of wrapped rows for Layout.wrap containers
	scroll: Vec2f, // positioning pass scratch, this frame's offset

	parent: ^Component,
	first_child: ^Component,
	last_child: ^Component,
	next_sibling: ^Component,
	theme: ^Theme, // nil = use ctx.theme
	retained: ^Retained, // hit tested components only, valid until the sweep at frame end
	regions, regions_tail: ^HitRegion,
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

InProgressEdit :: struct {
	bind: Binding,
	owner_id: Id, // widget or hit-region id; 0 if manual
	reset_to_zero: bool, // momentary controls
	idle_until: f64, // > 0 for wheel/key gestures that close after gesture_idle_ms
}

SavedLastWidget :: struct {
	comp: ^Component,
	sig: Signal,
}

UIDialogResult :: struct {
	id: u32,
	paths: []string,
	status: FileDialogStatus,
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
	saved_last_stack: [UI_MAX_DEPTH]SavedLastWidget,
	override_count: int,

	// Hit testing
	hovered_id: Id,
	hit_id: Id, // topmost under the mouse, even if disabled or not interactive
	max_float_depth: u8,
	active_id: Id,
	drag_start: Vec2f,
	drag_last_pos: Vec2f,
	drag_anchor_norm: f32,
	drag_accum_norm: f32,
	drag_anchor_pos: Vec2f,
	in_progress_edits: [dynamic]InProgressEdit,
	now: f64, // accumulated seconds from frame_dt
	wheel_scroll_id: Id,
	wheel_scroll_pos: Vec2f,
	wheel_scroll_until: f64,
	wheel_consumed: bool,
	glide_stack: [UI_MAX_DEPTH]Id,
	glide_depth: int,
	glide_active_group: Id,
	glide_prev_id: Id,
	glide_entered_id: Id,
	drag_payload: DragPayload,
	drag_source_id: Id,
	drag_active: bool,
	drag_dropped: bool,
	requested_cursor: Cursor,
	applied_cursor: Cursor,
	dialog_results: [dynamic]UIDialogResult,
	drop_paths: []string,
	drag_targets: [DragKind]Maybe(Id), // under the pointer, set at frame begin
	last_signal: Signal,
	last_comp: ^Component, // of last_signal, hit regions attach to it
	raw_mouse: MouseState, // unzoomed, drained from plugin.input
	mouse: MouseState, // zoomed design space
	theme: Theme,
	active_theme: ^Theme, // nil = theme
	pending_theme: ^Theme, // committed to ctx.theme at frame end
	theme_stack: [UI_MAX_DEPTH]^Theme,
	theme_depth: int,
	disabled_depth: int,

	open_popups: [_MAX_OPEN_POPUPS]OpenPopup,
	open_popup_count: int,

	scroll_target: [Axis]Id, // innermost scroll component under the mouse

	keys: KeyState,
	edit_key: Id,
	edit_seen: bool,

	key_stack: [UI_MAX_DEPTH]Id,
	key_depth: int,
	site_counts: map[Id]u32, // frame memory
	key_scope_unchecked: bool,
	retained_full_warned: bool,

	// entries never move, so components can hold pointers to them
	retained_map: map[Id]^Retained,
	retained_chunks: ^RetainedChunk,
	retained_count: int,
	retained_scratch: Retained, // handed out when every entry is in use this frame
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
	if ctx.key_scope_unchecked && n > 0 do log.warnf("ui key used twice under one parent, at %v", loc)
	ctx.key_scope_unchecked = false
	key := _key_mix(site, u64(n))
	return key if key != 0 else 1
}

ui_salt_id :: proc(id: Id, salt: u64) -> Id {
	k := _key_mix(id, salt)
	return k if k != 0 else 1
}

_SALT_SCROLL :: 0x2545f4914f6cdd1d
_SALT_SCROLLBAR :: 0x7f4a7c159e3779b9
_SALT_VALUE_ANIM :: 0x39c5df57e16e8b05
_SALT_ANIMATE :: 0x6c62272e07bb0142
_SALT_METER :: 0xe4b2f5a294e58a4f
_SALT_LED :: 0xa6f1e3ed1e7c7e09
_SALT_POPOVER :: 0x517cc1b727220a95
_SALT_CONTEXT_MENU :: 0x94d049bb133111eb
_SALT_CHOICE_DROP :: 0xc6a4a7935bd1e995

_ui_push_key_raw :: proc(ctx: ^UIContext, value: u64) {
	assert(ctx.key_depth < UI_MAX_DEPTH)
	seed := ctx.key_stack[ctx.key_depth - 1] if ctx.key_depth > 0 else 0
	ctx.key_stack[ctx.key_depth] = _key_mix(seed, value)
	ctx.key_depth += 1
	ctx.key_scope_unchecked = ODIN_DEBUG
}

// Keys what is built until ui_pop_id by value. Use it for lists that filter or reorder
ui_push_id :: proc(ctx: ^UIContext, value: $T) where intrinsics.type_is_integer(T) || intrinsics.type_is_enum(T) || T == string {
	when T == string {
		_ui_push_key_raw(ctx, string_hash_u64(value))
	} else {
		_ui_push_key_raw(ctx, u64(value))
	}
}

ui_pop_id :: proc(ctx: ^UIContext) {
	assert(ctx.key_depth > 0)
	ctx.key_depth -= 1
	ctx.key_scope_unchecked = false
}

@(deferred_in = _ui_id_end)
ui_id_scoped :: proc(ctx: ^UIContext, value: $T) -> bool where intrinsics.type_is_integer(T) || intrinsics.type_is_enum(T) || T == string {
	ui_push_id(ctx, value)
	return true
}
_ui_id_end :: proc(ctx: ^UIContext, value: $T) {
	ui_pop_id(ctx)
}

RetainedChunk :: struct {
	next: ^RetainedChunk,
	count: int,
	pool: [_RETAINED_CHUNK_SIZE]Retained,
}

_ui_retained_get :: proc(ctx: ^UIContext, key: Id) -> ^Retained {
	if r, ok := ctx.retained_map[key]; ok {
		r.touched = ctx.frame_counter
		return r
	}
	r := _ui_retained_alloc(ctx)
	if r == nil {
		if !ctx.retained_full_warned do log.warnf("ui retained store full at %d entries, widget state is lost", ctx.retained_count)
		ctx.retained_full_warned = true
		ctx.retained_scratch = {key = key}
		return &ctx.retained_scratch
	}
	r^ = {key = key, touched = ctx.frame_counter}
	ctx.retained_map[key] = r
	return r
}

_ui_retained_alloc :: proc(ctx: ^UIContext) -> ^Retained {
	ch := ctx.retained_chunks
	if ch == nil || ch.count == _RETAINED_CHUNK_SIZE {
		if ctx.retained_count >= _RETAINED_MAX do return _ui_retained_recycle_oldest(ctx)
		alloc := _ui_session_alloc(ctx)
		if ch == nil do ctx.retained_map = make(map[Id]^Retained, 256, alloc)
		ch = new(RetainedChunk, alloc)
		ch.next = ctx.retained_chunks
		ctx.retained_chunks = ch
	}
	ch.count += 1
	ctx.retained_count += 1
	return &ch.pool[ch.count - 1]
}

_ui_retained_recycle_oldest :: proc(ctx: ^UIContext) -> ^Retained {
	oldest: ^Retained
	for ch := ctx.retained_chunks; ch != nil; ch = ch.next {
		for &r in ch.pool[:ch.count] {
			age := ctx.frame_counter - r.touched
			if age > 0 && (oldest == nil || age > ctx.frame_counter - oldest.touched) do oldest = &r
		}
	}
	if oldest != nil do delete_key(&ctx.retained_map, oldest.key)
	return oldest
}

// fresh = new entry, or the id came back holding a different type
ui_retained_state :: proc(ctx: ^UIContext, id: Id, $T: typeid) -> (s: ^T, fresh: bool) {
	#assert(size_of(T) <= RETAINED_PAYLOAD_SIZE)
	#assert(align_of(T) <= 16)
	r := _ui_retained_get(ctx, id)
	if r.payload_type != T {
		r.payload = {}
		r.payload_type = T
		fresh = true
	}
	return (^T)(&r.payload), fresh
}

// Exponential approach toward target, salted so it never collides with ui_retained_state on the same id
ui_animate :: proc(ctx: ^UIContext, id: Id, target: f32, rate: f32 = 14) -> f32 {
	v, fresh := ui_retained_state(ctx, ui_salt_id(id, _SALT_ANIMATE), f32)
	if fresh do v^ = target
	_approach(v, target, rate, ui_frame_dt(ctx))
	return v^
}

// Uses last frame's rect with this frame's mouse, so input lands on the frame it happens
ui_make_interactive :: proc(ctx: ^UIContext, c: ^Component) -> Signal {
	c.interactive = true
	c.glide_group = ctx.glide_stack[ctx.glide_depth - 1] if ctx.glide_depth > 0 else 0
	c.retained = _ui_retained_get(ctx, c.id)
	s := _ui_signal_rect(ctx, c.id, c.retained.rect, c.disabled)
	ctx.last_signal = s
	ctx.last_comp = c
	return s
}

_ui_signal_rect :: proc(ctx: ^UIContext, id: Id, rect: RectF32, disabled: bool) -> Signal {
	m := &ctx.mouse
	s := Signal{id = id, key_mods = m.modifiers}
	s.mouse_local = m.pos - Vec2f{rect.x, rect.y}
	s.size = {rect.w, rect.h}
	s.hovered = ctx.hovered_id == id && !disabled
	if s.hovered {
		s.pressed = .Left in m.pressed
		s.double_clicked = .Left in m.double_clicked
		s.right_clicked = .Right in m.pressed
	}
	if id == ctx.glide_entered_id && !disabled {
		s.pressed = true
		ctx.drag_start = m.pos
	}
	if s.pressed {
		ctx.active_id = id
		ctx.drag_start = m.pos
		if r, ok := ctx.retained_map[id]; ok && r.glide_group != 0 {
			ctx.glide_active_group = r.glide_group
		}
	}
	if id == ctx.glide_prev_id {
		s.released = true
	}
	if ctx.active_id == id {
		s.drag_offset = m.pos - ctx.drag_start
		s.dragging = .Left in m.down && !disabled // disabling mid drag releases
		if !s.dragging {
			s.released = true
			s.clicked = s.hovered
			ctx.active_id = 0
		}
	}
	return s
}

// rect is local to the ui_last_signal component, hit tested above it
ui_hit_region :: proc(ctx: ^UIContext, index: Id, rect: RectF32) -> Signal {
	c := ctx.last_comp
	assert(c != nil, "hit region needs a widget or ui_make_interactive before it")
	k := _key_mix(c.id, index)
	k = k if k != 0 else 1
	h := new(HitRegion, ui_frame_allocator(ctx))
	h^ = {key = k, glide_group = ctx.glide_stack[ctx.glide_depth - 1] if ctx.glide_depth > 0 else 0, rect = rect}
	if c.regions_tail != nil {
		c.regions_tail.next = h
	} else {
		c.regions = h
	}
	c.regions_tail = h
	return _ui_signal_rect(ctx, k, _ui_retained_get(ctx, k).rect, c.disabled)
}

// Siblings inside this scope transfer active press across each other while left button is held
@(deferred_in = _ui_glide_end)
ui_glide_scoped :: proc(ctx: ^UIContext, loc := #caller_location) -> bool {
	assert(ctx.glide_depth < UI_MAX_DEPTH)
	parent_id := ctx.current_component.id if ctx.current_component != nil else 0
	ctx.glide_stack[ctx.glide_depth] = _ui_make_key(ctx, parent_id, loc)
	ctx.glide_depth += 1
	return true
}
_ui_glide_end :: proc(ctx: ^UIContext, loc: runtime.Source_Code_Location) {
	assert(ctx.glide_depth > 0)
	ctx.glide_depth -= 1
}

_DRAG_THRESHOLD_PX :: f32(4)

_ui_update_drag :: proc(ctx: ^UIContext) {
	ctx.drag_targets[.Widget] = nil
	if ctx.drag_dropped || ctx.keys.focus_lost || (.Escape in ctx.keys.pressed && ctx.edit_key == 0) {
		// or a held button starts the drag again
		if ctx.drag_active && ctx.active_id == ctx.drag_source_id do ctx.active_id = 0
		ctx.drag_active = false
		ctx.drag_dropped = false
		ctx.drag_source_id = 0
		ctx.drag_payload = {}
		return
	}
	if ctx.drag_active && .Left not_in ctx.mouse.down {
		ctx.drag_dropped = true
	}
	if ctx.drag_active do ctx.drag_targets[.Widget] = _ui_drag_target(ctx, ctx.mouse.pos, .Widget)
}

// Attaches payload to the last widget once dragged past the drag threshold
ui_drag_source :: proc(ctx: ^UIContext, payload: DragPayload) -> (dragging: bool) {
	comp := ctx.last_comp
	if comp == nil || comp.disabled do return false
	sig := ctx.last_signal
	if sig.dragging && !ctx.drag_active && !ctx.drag_dropped {
		d := sig.drag_offset
		if d.x * d.x + d.y * d.y >= _DRAG_THRESHOLD_PX * _DRAG_THRESHOLD_PX {
			ctx.drag_active = true
			ctx.drag_source_id = comp.id
			ctx.drag_payload = payload
		}
	}
	if ctx.drag_active && ctx.drag_source_id == comp.id {
		ctx.drag_payload = payload
		return !ctx.drag_dropped
	}
	return false
}

// Drags from ui_drag_source with a matching tag, same target rules as ui_accept_file_drag
ui_accept_widget_drag :: proc(ctx: ^UIContext, tag: u32) -> (payload: DragPayload, hovered, dropped: bool) {
	if !ctx.drag_active || ctx.drag_payload.tag != tag do return {}, false, false
	if !_ui_accept_drag(ctx, .Widget) do return {}, false, false
	return ctx.drag_payload, true, ctx.drag_dropped
}

// Resets to .Default each frame; syncs OS cursor at frame end on change
ui_set_cursor :: proc(ctx: ^UIContext, c: Cursor) {
	ctx.requested_cursor = c
}

// Reads clipboard text into the frame allocator
ui_clipboard_get :: proc(ctx: ^UIContext) -> string {
	if ctx.plugin == nil || ctx.plugin.host == nil || ctx.plugin.host.platform == nil do return ""
	fn := ctx.plugin.host.platform.clipboard_get
	if fn == nil do return ""
	return fn(ctx.plugin.host.renderer, ui_frame_allocator(ctx))
}

ui_clipboard_set :: proc(ctx: ^UIContext, text: string) {
	if ctx.plugin == nil || ctx.plugin.host == nil || ctx.plugin.host.platform == nil do return
	fn := ctx.plugin.host.platform.clipboard_set
	if fn == nil do return
	fn(ctx.plugin.host.renderer, text)
}

_ui_clear_held_input :: proc(ctx: ^UIContext) {
	ui_keyboard_release(ctx)
	_ui_edit_end_all(ctx)
	ctx.active_id = 0
	ctx.hovered_id = 0
	ctx.hit_id = 0
	ctx.scroll_target = {}
	ctx.glide_active_group = 0
	ctx.glide_prev_id = 0
	ctx.glide_entered_id = 0
	ctx.drag_source_id = 0
	ctx.drag_active = false
	ctx.drag_dropped = false
	ctx.drag_payload = {}
	ctx.open_popup_count = 0
	ctx.raw_mouse = {pos = ctx.raw_mouse.pos}
	ctx.mouse = {pos = ctx.mouse.pos}
	ctx.drop_paths = nil
	ctx.drag_targets = {}
	if ctx.plugin != nil {
		ctx.plugin.keys = {}
		ctx.plugin.input = {}
	}
	ctx.keys = {}
}

ui_file_dialog_open :: proc(ctx: ^UIContext, id: u32, req: FileDialogRequest) -> (opened: bool) {
	if req.mode == .Save && req.pick_folders do return false
	if ctx.plugin == nil || ctx.plugin.host == nil || ctx.plugin.host.platform == nil do return false
	fn := ctx.plugin.host.platform.file_dialog_open
	if fn == nil do return false
	if !fn(ctx.plugin.host.renderer, id, req) do return false
	for res, i in ctx.dialog_results {
		if res.id == id {
			sess := _ui_session_alloc(ctx)
			for p in res.paths do delete(p, sess)
			delete(res.paths, sess)
			ordered_remove(&ctx.dialog_results, i)
			break
		}
	}
	_ui_clear_held_input(ctx)
	return true
}

ui_file_dialog_poll :: proc(ctx: ^UIContext, id: u32) -> (paths: []string, status: FileDialogStatus, done: bool) {
	for res, i in ctx.dialog_results {
		if res.id == id {
			alloc := ui_frame_allocator(ctx)
			sess := _ui_session_alloc(ctx)
			status = res.status
			if status == .Accepted && len(res.paths) > 0 {
				paths = make([]string, len(res.paths), alloc)
				for p, j in res.paths {
					paths[j] = strings.clone(p, alloc)
					delete(p, sess)
				}
			} else {
				for p in res.paths do delete(p, sess)
			}
			delete(res.paths, sess)
			ordered_remove(&ctx.dialog_results, i)
			return paths, status, true
		}
	}
	return nil, {}, false
}

// For the last thing added to the open container, or the container itself when empty
ui_accept_file_drag :: proc(ctx: ^UIContext) -> (paths: []string, hovered, dropped: bool) {
	if !_ui_accept_drag(ctx, .File) do return nil, false, false
	return ctx.drop_paths, true, len(ctx.drop_paths) > 0
}

_ui_accept_drag :: proc(ctx: ^UIContext, kind: DragKind) -> (hovered: bool) {
	comp := ctx.current_component.last_child
	if comp == nil {
		comp = ctx.current_component
	} else if comp.blocks_input && ctx.last_comp != nil {
		comp = ctx.last_comp // a popup opened by it
	}
	comp.accepts_drag += {kind}
	target, ok := ctx.drag_targets[kind].?
	return ok && target == comp.id && !comp.disabled
}

ui_frame_dt :: proc(ctx: ^UIContext) -> f32 {
	return ctx.plugin.frame_dt if ctx.plugin != nil else 0
}

ui_fmt :: proc(ctx: ^UIContext, format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = ui_frame_allocator(ctx))
}

// Claims this frame's wheel delta on the requested axes if sig is hovered and allowed to take the wheel
ui_consume_wheel :: proc(ctx: ^UIContext, sig: Signal, axes := bit_set[Axis]{.X, .Y}) -> Vec2f {
	if !sig.hovered || ctx.mouse.down != {} || ctx.wheel_scroll_id != 0 || ctx.wheel_consumed do return {}
	d := ctx.mouse.scroll_delta
	if .X not_in axes do d.x = 0
	if .Y not_in axes do d.y = 0
	if d == {} do return {}
	ctx.wheel_consumed = true
	return d
}

// pos is 0..1 across the ui_last_signal component and stays inside it
ui_drag_point :: proc(ctx: ^UIContext, pos: ^Vec2f, index: Id, radius: f32 = 8, constraint := PointConstraint{}, paint: PaintProc = nil) -> Signal {
	comp := ctx.last_comp
	assert(comp != nil, "drag point needs a widget or ui_make_interactive before it")
	size := Vec2f{comp.retained.rect.w, comp.retained.rect.h}
	// salted so it can't share an id with ui_hit_region
	sig := ui_hit_region(ctx, _key_mix(0x9e3779b97f4a7c15, index), {})
	h := comp.regions_tail
	h.circle = true
	h.normalized = true
	h.norm_pos = pos^
	h.radius = radius
	h.index = int(index)
	h.paint = paint
	if sig.pressed do ctx.drag_anchor_pos = pos^
	if sig.dragging && size.x > 0 && size.y > 0 {
		p := ctx.drag_anchor_pos + sig.drag_offset / size
		switch constraint.axis {
		case .Both:
		case .X: p.y = ctx.drag_anchor_pos.y
		case .Y: p.x = ctx.drag_anchor_pos.x
		}
		bounds := constraint.bounds.? or_else RectF32{0, 0, 1, 1}
		p = {clamp(p.x, bounds.x, bounds.x + bounds.w), clamp(p.y, bounds.y, bounds.y + bounds.h)}
		sig.changed = p != pos^
		pos^ = p
		h.norm_pos = p
	}
	return sig
}

// Signal of the last widget, for widgets that return something else
ui_last_signal :: proc(ctx: ^UIContext) -> Signal {
	return ctx.last_signal
}

_ui_clear_last :: proc(ctx: ^UIContext) {
	ctx.last_comp = nil
	ctx.last_signal = {}
}

_WHEEL_SCROLL_LOCK_S :: 0.7
_WHEEL_SCROLL_MOVE_PX :: 6.0

_ui_edit_begin :: proc(ctx: ^UIContext, bind: Binding, owner_id: Id, reset_to_zero := false, idle_until: f64 = 0) {
	if bind.begin == nil && bind.end == nil && !reset_to_zero do return
	for &e in ctx.in_progress_edits {
		if e.owner_id == owner_id && e.bind.data == bind.data && e.bind.end == bind.end {
			e.reset_to_zero = reset_to_zero
			e.idle_until = idle_until
			return
		}
	}
	if ctx.in_progress_edits.allocator.procedure == nil {
		ctx.in_progress_edits.allocator = _ui_session_alloc(ctx)
	}
	b_val := bind
	if b_val.begin != nil do b_val.begin(&b_val)
	append(&ctx.in_progress_edits, InProgressEdit{bind = b_val, owner_id = owner_id, reset_to_zero = reset_to_zero, idle_until = idle_until})
}

_ui_edit_finish :: proc(ctx: ^UIContext, e: InProgressEdit) {
	e := e
	if e.reset_to_zero && e.bind.set != nil do e.bind.set(&e.bind, 0)
	if e.bind.end != nil do e.bind.end(&e.bind)
}

_ui_edit_end_owner :: proc(ctx: ^UIContext, owner_id: Id) {
	for i := len(ctx.in_progress_edits) - 1; i >= 0; i -= 1 {
		if ctx.in_progress_edits[i].owner_id == owner_id {
			_ui_edit_finish(ctx, ctx.in_progress_edits[i])
			unordered_remove(&ctx.in_progress_edits, i)
		}
	}
}

_ui_edit_end_all :: proc(ctx: ^UIContext) {
	for e in ctx.in_progress_edits do _ui_edit_finish(ctx, e)
	clear(&ctx.in_progress_edits)
}

_ui_edit_expire :: proc(ctx: ^UIContext) {
	for i := len(ctx.in_progress_edits) - 1; i >= 0; i -= 1 {
		e := ctx.in_progress_edits[i]
		if e.idle_until > 0 && ctx.now >= e.idle_until {
			_ui_edit_finish(ctx, e)
			unordered_remove(&ctx.in_progress_edits, i)
		}
	}
}

_ui_update_wheel_lock :: proc(ctx: ^UIContext) {
	ctx.wheel_consumed = false
	if ctx.wheel_scroll_id == 0 do return
	d := ctx.mouse.pos - ctx.wheel_scroll_pos
	moved := d.x * d.x + d.y * d.y > _WHEEL_SCROLL_MOVE_PX * _WHEEL_SCROLL_MOVE_PX
	if ctx.now >= ctx.wheel_scroll_until || moved {
		ctx.wheel_scroll_id = 0
	}
}

// before focus, macOS checks it
_ui_set_editing :: proc(ctx: ^UIContext, on: bool) {
	if ctx.plugin == nil do return
	ctx.plugin.keys.editing = on
	ctx.plugin.keys.down = {} // releases go to the DAW once focus moves
	host := ctx.plugin.host
	if host != nil && host.platform != nil && host.platform.set_keyboard_focus != nil do host.platform.set_keyboard_focus(host.renderer, on)
}

// the widget handles Enter and Escape
ui_keyboard_grab :: proc(ctx: ^UIContext, id: Id) {
	if ctx.edit_key == 0 do _ui_set_editing(ctx, true)
	ctx.edit_key = id
	ctx.edit_seen = true
}

ui_keyboard_release :: proc(ctx: ^UIContext) {
	if ctx.edit_key != 0 do _ui_set_editing(ctx, false)
	ctx.edit_key = 0
}

// call every frame or the grab ends
ui_keyboard_held :: proc(ctx: ^UIContext, id: Id) -> bool {
	if id == 0 || ctx.edit_key != id do return false
	ctx.edit_seen = true
	return true
}

// false unless keyboard is grabbed
ui_key_pressed :: proc(ctx: ^UIContext, k: Key) -> bool {
	return ctx.edit_key != 0 && k in ctx.keys.pressed
}

ui_keyboard_text :: proc(ctx: ^UIContext) -> string {
	if ctx.edit_key == 0 do return ""
	return string(ctx.keys.text[:ctx.keys.text_len])
}

_ui_update_edit :: proc(ctx: ^UIContext) {
	clicked_away := (.Left in ctx.mouse.pressed || .Right in ctx.mouse.pressed) && !_ui_is_descendant(ctx, ctx.hit_id, ctx.edit_key)
	if ctx.edit_key != 0 && (clicked_away || ctx.keys.focus_lost || !ctx.edit_seen) do ui_keyboard_release(ctx)
	ctx.edit_seen = false
}

_ui_is_descendant :: proc(ctx: ^UIContext, key, ancestor: Id) -> bool {
	if ancestor == 0 do return false
	k := key
	for _ in 0 ..< UI_MAX_DEPTH {
		if k == ancestor do return true
		r, ok := ctx.retained_map[k]
		if !ok || r.parent == 0 do return false
		k = r.parent
	}
	return false
}

_MAX_OPEN_POPUPS :: 8

OpenPopup :: struct {
	popup_id: Id,
	anchor_id: Id,
	seen: bool,
}

_ui_popup_index :: proc(ctx: ^UIContext, popup_id: Id) -> int {
	for e, i in ctx.open_popups[:ctx.open_popup_count] {
		if e.popup_id == popup_id do return i
	}
	return -1
}

_ui_popup_is_open :: proc(ctx: ^UIContext, popup_id: Id) -> bool {
	return _ui_popup_index(ctx, popup_id) >= 0
}

_ui_popup_open :: proc(ctx: ^UIContext, popup_id: Id, anchor_id: Id = 0) {
	if _ui_popup_is_open(ctx, popup_id) || ctx.open_popup_count == _MAX_OPEN_POPUPS do return
	ctx.open_popups[ctx.open_popup_count] = {popup_id = popup_id, anchor_id = anchor_id, seen = true}
	ctx.open_popup_count += 1
}

_ui_popup_close :: proc(ctx: ^UIContext, popup_id: Id) {
	if i := _ui_popup_index(ctx, popup_id); i >= 0 do ctx.open_popup_count = i
}

_ui_popup_keep :: proc(ctx: ^UIContext, popup_id: Id) {
	if i := _ui_popup_index(ctx, popup_id); i >= 0 do ctx.open_popups[i].seen = true
}

_ui_close_enclosing_popup :: proc(ctx: ^UIContext, c: ^Component) {
	for p := c; p != nil; p = p.parent {
		if _ui_popup_is_open(ctx, p.id) {
			_ui_popup_close(ctx, p.id)
			return
		}
	}
}

_ui_update_popups :: proc(ctx: ^UIContext) {
	if ctx.keys.focus_lost {
		ctx.open_popup_count = 0
		return
	}
	for &e, i in ctx.open_popups[:ctx.open_popup_count] {
		if !e.seen {
			ctx.open_popup_count = i
			break
		}
		e.seen = false
	}
	if .Left in ctx.mouse.pressed || .Right in ctx.mouse.pressed {
		for ctx.open_popup_count > 0 {
			top := ctx.open_popups[ctx.open_popup_count - 1]
			if _ui_is_descendant(ctx, ctx.hit_id, top.popup_id) || (top.anchor_id != 0 && _ui_is_descendant(ctx, ctx.hit_id, top.anchor_id)) do break
			ctx.open_popup_count -= 1
		}
	}
	if .Escape in ctx.keys.pressed && ctx.edit_key == 0 && ctx.open_popup_count > 0 do ctx.open_popup_count -= 1
}

@(deferred_in = ui_frame_end)
ui_frame_scoped :: proc(ctx: ^UIContext) -> bool {
	ui_frame_begin(ctx)
	return true
}

_ui_alloc_component :: proc(ctx: ^UIContext) -> ^Component {
	if ctx.current_chunk == nil {
		ctx.current_chunk = &ctx.first_chunk
		ctx.first_chunk.count = 0
		ctx.first_chunk.next = nil
	}
	chunk := ctx.current_chunk
	if chunk.count >= UI_CHUNK_SIZE {
		next := new(UIComponentChunk, ui_frame_allocator(ctx))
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

_ui_add_child_component :: proc(parent, child: ^Component) {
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
	comp := _ui_alloc_component(ctx)
	if ctx.next.theme != nil do _ui_push_theme_ptr(ctx, ctx.next.theme)
	if f, ok := ctx.next.float.?; ok && f.anchor_to_last do comp.float_anchor = ctx.last_comp
	comp.theme = ctx.active_theme
	comp.disabled = ctx.disabled_depth > 0
	parent := ctx.current_component
	_ui_add_child_component(parent, comp)
	comp.id = _ui_make_key(ctx, parent.id, loc)
	ctx.current_component = comp
	ctx.override_stack[ctx.override_count] = ctx.next
	ctx.saved_last_stack[ctx.override_count] = {comp = ctx.last_comp, sig = ctx.last_signal}
	ctx.override_count += 1
	ctx.next = {}
	ctx.next_pending = false
	return comp
}

_ui_set_paint_user :: proc(c: ^Component, user: rawptr) {
	if c.paint_args.user_ptr == nil do c.paint_args.user_ptr = user
	for child := c.first_child; child != nil; child = child.next_sibling {
		_ui_set_paint_user(child, user)
	}
}

ui_close_component :: proc(ctx: ^UIContext) {
	assert(ctx.override_count > 0)
	comp := ctx.current_component
	ctx.override_count -= 1
	over := ctx.override_stack[ctx.override_count]
	saved_last := ctx.saved_last_stack[ctx.override_count]
	if w, ok := over.w.?; ok do comp.layout.w = w
	if h, ok := over.h.?; ok do comp.layout.h = h
	if x, ok := over.align_x.?; ok do comp.align_self_x = x
	if y, ok := over.align_y.?; ok do comp.align_self_y = y
	if over.span > 0 do comp.col_span = over.span
	if r, ok := over.rect.?; ok {
		comp.explicit_rect = r
		comp.layout.w = ui_fixed(r.w)
		comp.layout.h = ui_fixed(r.h)
	}
	if f, ok := over.float.?; ok {
		comp.floating = true
		comp.float = f
	}
	if over.paint_user != nil do _ui_set_paint_user(comp, over.paint_user)
	if over.theme != nil do ui_pop_theme(ctx)
	if comp.floating && !comp.interactive {
		ctx.last_comp = saved_last.comp
		ctx.last_signal = saved_last.sig
	}
	ctx.current_component = comp.parent
}

_SHORTCUT_KEYS :: bit_set[Key]{.A, .C, .V, .X, .Y, .Z}

// Merges queued events into this frame's state.
// Stops at the first event that would lose its order within one frame, the rest wait for the next.
_ui_drain_input :: proc(q: ^b.InputQueue, mouse: ^MouseState, keys: ^KeyState) {
	// changed this frame
	buttons: bit_set[MouseButton]
	keys_changed: bit_set[Key]
	edit_key, typed, wheeled: bool

	drain: for q.count > 0 {
		e := q.events[q.head]
		pos, mods := mouse.pos, mouse.modifiers
		#partial switch v in e {
		case b.MouseButtonEvent: pos, mods = v.pos, v.mods
		case b.MouseMoveEvent: pos, mods = v.pos, v.mods
		case b.MouseWheelEvent: pos, mods = v.pos, v.mods
		case b.KeyEvent: mods = v.mods
		}
		// clicks keep their position, and clicks, wheel and keys keep their modifiers
		if buttons != {} && pos != mouse.pos do break drain
		if (buttons != {} || wheeled || edit_key) && mods != mouse.modifiers do break drain

		switch v in e {
		case b.MouseButtonEvent:
			if v.button in buttons || (v.down && (typed || edit_key)) do break drain
			if v.down {
				mouse.down += {v.button}
				mouse.pressed += {v.button}
				if v.double do mouse.double_clicked += {v.button}
				buttons += {v.button}
			} else if v.button in mouse.down {
				mouse.down -= {v.button}
				mouse.released += {v.button}
				buttons += {v.button}
			}
		case b.MouseMoveEvent:
		case b.MouseWheelEvent:
			mouse.scroll_delta += v.delta
			wheeled = true
		case b.KeyEvent:
			if v.key in keys_changed do break drain
			if v.down {
				// plain letters come with their text, so they don't conflict with it
				edits := v.key not_in _SHORTCUT_KEYS || v.mods & {.Ctrl, .Super} != {}
				if edits && (typed || edit_key) do break drain
				edit_key ||= edits
				keys.down += {v.key}
				keys.pressed += {v.key}
			} else {
				keys.down -= {v.key}
			}
			keys_changed += {v.key}
		case b.TextEvent:
			if edit_key || keys.text_len + 4 > len(keys.text) do break drain
			b.key_state_add_text(keys, v.r)
			typed = true
		case b.FocusLostEvent:
			if typed || edit_key || mouse.pressed != {} do break drain
			mouse.down = {}
			keys.down = {}
			keys.focus_lost = true
		}
		mouse.pos = pos
		mouse.modifiers = mods
		q.head = (q.head + 1) % len(q.events)
		q.count -= 1
	}

	// a lost event may have been a release, so let go of everything
	if q.count == 0 && q.dropped > 0 {
		q.dropped = 0
		b.input_push(q, b.FocusLostEvent{})
	}
}

ui_frame_begin :: proc(ctx: ^UIContext) {
	zoom := view_zoom(ctx.plugin)
	dialog_open := false
	has_plat := ctx.plugin != nil && ctx.plugin.host != nil && ctx.plugin.host.platform != nil
	if has_plat {
		plat := ctx.plugin.host.platform
		rend := ctx.plugin.host.renderer
		if plat.file_dialog_poll != nil {
			sess := _ui_session_alloc(ctx)
			for {
				id, paths, status, ok := plat.file_dialog_poll(rend, sess)
				if !ok do break
				if ctx.dialog_results.allocator.procedure == nil {
					ctx.dialog_results.allocator = sess
				}
				append(&ctx.dialog_results, UIDialogResult{id = id, paths = paths, status = status})
			}
		}
		if plat.file_dialog_active != nil {
			dialog_open = plat.file_dialog_active(rend)
		}
	}

	ctx.drop_paths = nil
	ctx.drag_targets = {}
	ctx.now += f64(ui_frame_dt(ctx))
	_ui_edit_expire(ctx)
	if dialog_open {
		_ui_clear_held_input(ctx)
		_ui_update_wheel_lock(ctx)
		if has_plat && ctx.plugin.host.platform.file_drop_poll != nil {
			alloc := ui_frame_allocator(ctx)
			for {
				_, _, ok := ctx.plugin.host.platform.file_drop_poll(ctx.plugin.host.renderer, alloc)
				if !ok do break
			}
		}
	} else {
		_ui_drain_input(&ctx.plugin.input, &ctx.raw_mouse, &ctx.plugin.keys)
		ctx.mouse = ctx.raw_mouse
		ctx.mouse.pos /= zoom
		ctx.mouse.scroll_delta /= zoom
		ctx.keys = ctx.plugin.keys
		_ui_update_wheel_lock(ctx)
		_ui_hit_test(ctx)
		_ui_update_drag(ctx)
		_ui_update_edit(ctx)
		_ui_update_popups(ctx)
		_ui_update_file_drop(ctx, zoom)
	}
	ctx.first_chunk.count = 0
	ctx.first_chunk.next = nil
	ctx.current_chunk = &ctx.first_chunk
	ctx.component_count = 0
	ctx.key_depth = 0
	ctx.glide_depth = 0
	ctx.site_counts = make(map[Id]u32, 256, ui_frame_allocator(ctx))
	ctx.override_count = 0
	ctx.theme_depth = 0
	ctx.active_theme = nil
	ctx.pending_theme = nil
	ctx.disabled_depth = 0
	ctx.next = {}
	ctx.next_pending = false
	ctx.last_comp = nil
	ctx.last_signal = {}
	ctx.requested_cursor = .Default
	ctx.frame_counter += 1
	ctx.root = _ui_alloc_component(ctx)
	size := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer)
	_ui_set_root_size(ctx, f32(size.logical_width) / zoom, f32(size.logical_height) / zoom)
	ctx.current_component = ctx.root
}

_ui_set_root_size :: proc(ctx: ^UIContext, w, h: f32) {
	ctx.root.layout.w = ui_fixed(w)
	ctx.root.layout.h = ui_fixed(h)
	ctx.root.calc_bounds = {0, 0, w, h}
}

ui_frame_end :: proc(ctx: ^UIContext) {
	assert(!ctx.next_pending, "ui_set_next_* override set with no component opened after it")
	assert(ctx.override_count == 0, "component left open at frame end")
	assert(ctx.key_depth == 0, "ui_push_id without ui_pop_id")
	assert(ctx.theme_depth == 0, "ui_push_theme without ui_pop_theme")
	assert(ctx.disabled_depth == 0, "ui_disabled_scoped left unbalanced")
	_ui_layout_components(ctx)
	_ui_snap_components_to_pixels(ctx)
	_ui_resolve_clips(ctx)
	_ui_update_retained(ctx)
	_ui_generate_draw_calls(ctx)
	if ctx.pending_theme != nil {
		ctx.theme = ctx.pending_theme^
		ctx.pending_theme = nil
	}
	if ctx.plugin != nil do ctx.plugin.input.wants_escape = ctx.open_popup_count > 0 || ctx.drag_active
	if ctx.requested_cursor != ctx.applied_cursor {
		ctx.applied_cursor = ctx.requested_cursor
		if ctx.plugin != nil && ctx.plugin.host != nil && ctx.plugin.host.platform != nil && ctx.plugin.host.platform.set_cursor != nil {
			ctx.plugin.host.platform.set_cursor(ctx.plugin.host.renderer, ctx.applied_cursor)
		}
	}
	ctx.current_component = nil
}

// Deepest component under pos that accepts this kind of drag, from last frame's rects
_ui_drag_target :: proc(ctx: ^UIContext, pos: Vec2f, kind: DragKind) -> Maybe(Id) {
	hit: ^Retained
	for ch := ctx.retained_chunks; ch != nil; ch = ch.next do for &r in ch.pool[:ch.count] {
		if r.z == 0 || r.clip.w <= 0 || r.clip.h <= 0 do continue
		if !rect_contains(r.rect, pos) || !rect_contains(r.clip, pos) do continue
		if r.circle {
			rad := r.rect.w * 0.5
			d := pos - Vec2f{r.rect.x + rad, r.rect.y + rad}
			if d.x * d.x + d.y * d.y > rad * rad do continue
		}
		if (r.blocks || r.interactive || kind in r.accepts_drag) && (hit == nil || r.z > hit.z) do hit = &r
	}
	for _ in 0 ..< UI_MAX_DEPTH {
		if hit == nil do break
		// floating or overflowing children can be outside their parent
		inside := rect_contains(hit.rect, pos) && rect_contains(hit.clip, pos)
		if kind in hit.accepts_drag && inside do return nil if hit.disabled else hit.key
		// a popup doesn't pass drops to what is behind it
		if hit.blocks do break
		hit = ctx.retained_map[hit.parent]
	}
	return nil
}

_ui_update_file_drop :: proc(ctx: ^UIContext, zoom: f32) {
	if ctx.plugin == nil || ctx.plugin.host == nil || ctx.plugin.host.platform == nil do return
	plat := ctx.plugin.host.platform
	rend := ctx.plugin.host.renderer
	if plat.file_drop_poll == nil || plat.file_drop_hover == nil || plat.file_drop_accept == nil do return
	if pos, hovering := plat.file_drop_hover(rend); hovering {
		ctx.drag_targets[.File] = _ui_drag_target(ctx, pos / zoom, .File)
	}
	plat.file_drop_accept(rend, ctx.drag_targets[.File] != nil)
	if paths, pos, ok := plat.file_drop_poll(rend, ui_frame_allocator(ctx)); ok {
		ctx.drop_paths = paths
		ctx.drag_targets[.File] = _ui_drag_target(ctx, pos / zoom, .File)
	}
}

// Last frame's rects against this frame's mouse, topmost wins
_ui_hit_test :: proc(ctx: ^UIContext) {
	ctx.hovered_id = 0
	ctx.hit_id = 0
	ctx.scroll_target = {}
	ctx.glide_prev_id = 0
	ctx.glide_entered_id = 0
	top, block_z: u32
	scroll_z: [Axis]u32
	for ch := ctx.retained_chunks; ch != nil; ch = ch.next do for &r in ch.pool[:ch.count] {
		if r.z == 0 || r.clip.w <= 0 || r.clip.h <= 0 do continue
		if !rect_contains(r.rect, ctx.mouse.pos) || !rect_contains(r.clip, ctx.mouse.pos) do continue
		if r.circle {
			rad := r.rect.w * 0.5
			d := ctx.mouse.pos - Vec2f{r.rect.x + rad, r.rect.y + rad}
			if d.x * d.x + d.y * d.y > rad * rad do continue
		}
		if !r.disabled do for a in r.scroll {
			if r.z > scroll_z[a] {
				scroll_z[a] = r.z
				ctx.scroll_target[a] = r.key
			}
		}
		if r.blocks do block_z = max(block_z, r.z)
		if (r.blocks || r.interactive) && r.z > top {
			top = r.z
			ctx.hit_id = r.key
			ctx.hovered_id = r.key if r.interactive && !r.disabled else 0
		}
	}
	if .Left not_in ctx.mouse.down {
		ctx.glide_active_group = 0
	} else if ctx.glide_active_group != 0 {
		hov_r, hov_ok := ctx.retained_map[ctx.hovered_id]
		in_group := hov_ok && hov_r.glide_group == ctx.glide_active_group
		if in_group && ctx.hovered_id != ctx.active_id {
			ctx.glide_prev_id = ctx.active_id
			ctx.glide_entered_id = ctx.hovered_id
			ctx.active_id = ctx.hovered_id
		} else if !in_group && ctx.active_id != 0 {
			ctx.glide_prev_id = ctx.active_id
			ctx.active_id = 0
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
	for ch := ctx.retained_chunks; ch != nil; ch = ch.next do for &r in ch.pool[:ch.count] do r.z = 0
	z: u32
	active_seen := false
	it := _ui_iterate_draw_order(ctx)
	for c in _ui_next_draw_order(&it) {
		if !c.interactive && !c.blocks_input && c.accepts_drag == {} && c.layout.scroll == {} {
			if c.measured {
				r := _ui_retained_get(ctx, c.id)
				r.rect = c.calc_bounds
				r.has_rect = true
			}
			continue
		}
		r := _ui_retained_get(ctx, c.id)
		disabled := c.disabled
		z += 1
		r.z = z
		r.blocks = c.blocks_input
		r.interactive = c.interactive
		r.accepts_drag = c.accepts_drag
		r.disabled = disabled
		r.glide_group = c.glide_group
		r.has_rect = true
		r.circle = false
		r.scroll = c.layout.scroll
		if c.float_anchor != nil && c.float_anchor.retained != nil {
			r.parent = c.float_anchor.id
		} else {
			p := c.parent
			for p != nil && p.retained == nil do p = p.parent
			r.parent = p.id if p != nil else 0
		}
		r.rect = c.calc_bounds
		r.clip = c.clip_rect
		_approach(&r.hover_t, f32(1) if c.id == ctx.hovered_id && !disabled else 0, 14, ctx.plugin.frame_dt)
		_approach(&r.active_t, f32(1) if c.id == ctx.active_id else 0, 14, ctx.plugin.frame_dt)
		c.retained = r
		if c.id == ctx.active_id do active_seen = true
		// the parent's clip, so points on the edge stay grabbable
		region_clip := ctx.root.calc_bounds if c.floating || c.parent == nil else c.parent.clip_rect
		for h := c.regions; h != nil; h = h.next {
			hr := _ui_retained_get(ctx, h.key)
			z += 1
			hr.z = z
			hr.interactive = true
			hr.disabled = disabled
			hr.glide_group = h.glide_group
			hr.has_rect = true
			hr.circle = h.circle
			hr.parent = c.id
			if h.normalized {
				cx := c.calc_bounds.x + h.norm_pos.x * c.calc_bounds.w
				cy := c.calc_bounds.y + h.norm_pos.y * c.calc_bounds.h
				hr.rect = {cx - h.radius, cy - h.radius, h.radius * 2, h.radius * 2}
			} else {
				hr.rect = {c.calc_bounds.x + h.rect.x, c.calc_bounds.y + h.rect.y, h.rect.w, h.rect.h}
			}
			hr.clip = region_clip
			_approach(&hr.hover_t, f32(1) if h.key == ctx.hovered_id && !disabled else 0, 14, ctx.plugin.frame_dt)
			_approach(&hr.active_t, f32(1) if h.key == ctx.active_id else 0, 14, ctx.plugin.frame_dt)
			h.retained = hr
			if h.key == ctx.active_id do active_seen = true
		}
	}
	if !active_seen {
		if ctx.active_id != 0 do _ui_edit_end_owner(ctx, ctx.active_id)
		ctx.active_id = 0
	}
	for i := len(ctx.in_progress_edits) - 1; i >= 0; i -= 1 {
		e := ctx.in_progress_edits[i]
		if e.owner_id == 0 || e.idle_until > 0 do continue
		r, ok := ctx.retained_map[e.owner_id]
		if !ok || r.z == 0 {
			_ui_edit_finish(ctx, e)
			unordered_remove(&ctx.in_progress_edits, i)
		}
	}
	for e, i in ctx.open_popups[:ctx.open_popup_count] {
		if e.anchor_id == 0 do continue
		r, ok := ctx.retained_map[e.anchor_id]
		if !ok || r.z == 0 do continue
		vis := rect_intersect(r.rect, r.clip)
		if vis.w <= 0 || vis.h <= 0 {
			ctx.open_popup_count = i
			break
		}
	}
}

_ui_generate_draw_calls :: proc(ctx: ^UIContext) {
	d := ctx.plugin.draw
	clip := ctx.root.calc_bounds
	draw_push_scissor(d, clip)
	it := _ui_iterate_draw_order(ctx)
	for c in _ui_next_draw_order(&it) {
		if c.paint != nil && c.clip_rect.w > 0 && c.clip_rect.h > 0 {
			if c.clip_rect != clip {
				clip = c.clip_rect
				draw_pop_scissor(d)
				draw_push_scissor(d, clip)
			}
			bounds := c.calc_bounds
			a := &c.paint_args
			a.size = {bounds.w, bounds.h}
			a.mouse_local = ctx.mouse.pos - {bounds.x, bounds.y}
			a.theme = _comp_theme(ctx, c)
			if r := c.retained; r != nil {
				a.hover_t = r.hover_t
				a.active_t = r.active_t
			}
			if c.disabled {
				a.state += {.Disabled}
			} else {
				if c.interactive && c.id == ctx.hovered_id do a.state += {.Hover}
				if c.interactive && c.id == ctx.active_id do a.state += {.Active}
			}
			draw_push_offset(d, {bounds.x, bounds.y})
			if c.disabled do draw_push_alpha(d, _disabled_alpha(a.theme))
			c.paint(d, a)
			if c.disabled do draw_pop_transform(d)
			draw_pop_transform(d)
		}
		if c.regions != nil {
			region_clip := ctx.root.calc_bounds if c.floating || c.parent == nil else c.parent.clip_rect
			if region_clip.w <= 0 || region_clip.h <= 0 do continue
			t := _comp_theme(ctx, c)
			for h := c.regions; h != nil; h = h.next {
				if h.paint == nil || h.retained == nil do continue
				if region_clip != clip {
					clip = region_clip
					draw_pop_scissor(d)
					draw_push_scissor(d, clip)
				}
				hr := h.retained
				pa := PaintArgs{
					size = {hr.rect.w, hr.rect.h},
					mouse_local = ctx.mouse.pos - {hr.rect.x, hr.rect.y},
					index = h.index,
					hover_t = hr.hover_t,
					active_t = hr.active_t,
					theme = t,
					user_ptr = c.paint_args.user_ptr,
				}
				if c.disabled {
					pa.state += {.Disabled}
				} else {
					if h.key == ctx.hovered_id do pa.state += {.Hover}
					if h.key == ctx.active_id do pa.state += {.Active}
				}
				draw_push_offset(d, {hr.rect.x, hr.rect.y})
				if c.disabled do draw_push_alpha(d, _disabled_alpha(t))
				h.paint(d, &pa)
				if c.disabled do draw_pop_transform(d)
				draw_pop_transform(d)
			}
		}
	}
	draw_pop_scissor(d)
}

_ui_component_lastchild :: proc(node: ^Component) -> ^Component {
	node := node
	for node.first_child != nil do node = node.first_child
	return node
}

_ui_iterate_children :: proc(comp: ^Component) -> ComponentIterator {
	return ComponentIterator{comp.first_child}
}

_ui_next_child :: proc(iter: ^ComponentIterator) -> (next: ^Component, cont: bool) {
	current_node := iter.current
	if current_node == nil do return nil, false
	iter.current = iter.current.next_sibling
	return current_node, true
}

_ui_iterate_pre_order :: proc(ctx: ^UIContext) -> ComponentIterator {
	return ComponentIterator{ctx.root}
}

_ui_next_pre_order :: proc(iter: ^ComponentIterator) -> (next: ^Component, cont: bool) {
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

_ui_iterate_post_order :: proc(ctx: ^UIContext) -> ComponentIterator {
	return ComponentIterator{_ui_component_lastchild(ctx.root)}
}

_ui_next_post_order :: proc(iter: ^ComponentIterator) -> (next: ^Component, cont: bool) {
	current_node := iter.current
	if current_node == nil do return nil, false

	if current_node.next_sibling != nil {
		iter.current = _ui_component_lastchild(iter.current.next_sibling)
	} else {
		iter.current = current_node.parent
	}

	return current_node, true
}

_ui_in_floating_subtree :: proc(c: ^Component) -> bool {
	for n := c; n != nil; n = n.parent {
		if n.floating do return true
	}
	return false
}

// yields components in pre-order one float depth at a time, so nested
// popups draw and hit-test above their parents
DrawOrderIterator :: struct {
	ctx: ^UIContext,
	inner: ComponentIterator,
	depth: u8,
}

_ui_iterate_draw_order :: proc(ctx: ^UIContext) -> DrawOrderIterator {
	return DrawOrderIterator{ctx, _ui_iterate_pre_order(ctx), 0}
}

_ui_next_draw_order :: proc(it: ^DrawOrderIterator) -> (next: ^Component, cont: bool) {
	for {
		c, ok := _ui_next_pre_order(&it.inner)
		if !ok {
			if it.depth >= it.ctx.max_float_depth do return nil, false
			it.depth += 1
			it.inner = _ui_iterate_pre_order(it.ctx)
			continue
		}
		if c.float_depth == it.depth do return c, true
	}
}

// Tests

_test_init_ctx :: proc(ctx: ^UIContext) {
	ctx.first_chunk.count = 0
	ctx.first_chunk.next = nil
	ctx.current_chunk = &ctx.first_chunk
	ctx.component_count = 0
	ctx.key_depth = 0
	ctx.site_counts = make(map[Id]u32, allocator = context.temp_allocator)
	ctx.root = _ui_alloc_component(ctx)
	_ui_set_root_size(ctx, 400, 300)
	ctx.current_component = ctx.root
}

_test_open_comp :: proc(ctx: ^UIContext, sizing_h, sizing_v: AxisSizing, dir: LayoutDirection = .Horizontal, child_gaps: f32 = 0) -> ^Component {
	comp := ui_open_component(ctx)
	comp.layout = {dir = dir, w = sizing_h, h = sizing_v, gap = child_gaps}
	return comp
}

_test_close_comp :: proc(ctx: ^UIContext) {
	ui_close_component(ctx)
}

_test_leaf :: proc(ctx: ^UIContext, sizing_h, sizing_v: AxisSizing) -> ^Component {
	comp := _test_open_comp(ctx, sizing_h, sizing_v)
	_test_close_comp(ctx)
	return comp
}

_approx :: proc(a, b: f32, eps: f32 = 0.01) -> bool {
	return math.abs(a - b) < eps
}

@(test)
test_component_pool_grows_past_chunk_limit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Vertical
	count :: 600
	last: ^Component
	for _ in 0 ..< count {
		last = _test_leaf(&ctx, ui_fixed(10), ui_fixed(2))
	}
	_ui_layout_components(&ctx)
	testing.expect_value(t, ctx.component_count, count + 1)
	testing.expect(t, _approx(last.calc_bounds.y, f32((count - 1) * 2)), "last component laid out")
}

_TEST_ACCENT :: ColorU8{1, 2, 3, 0xff}

@(test)
test_theme_scoped_push_pops_at_block_end :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	inner: ^Component
	{
		th := ui_push_theme_scoped(&ctx)
		th.accent = _TEST_ACCENT
		testing.expect_value(t, ui_theme(&ctx).accent, _TEST_ACCENT)
		inner = _test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	}
	outer := _test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	testing.expect_value(t, ui_theme(&ctx).accent, DEFAULT_THEME.accent)
	testing.expect(t, inner.theme != nil && inner.theme.accent == _TEST_ACCENT, "scoped component retains pushed theme for draw")
	testing.expect(t, outer.theme == nil, "outer component uses ctx.theme")
}

@(test)
test_next_widget_theme_covers_one_subtree :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	ui_edit_next_theme(&ctx).accent = _TEST_ACCENT
	parent := _test_open_comp(&ctx, ui_fit(), ui_fit())
	child := _test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	_test_close_comp(&ctx)
	after := _test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	testing.expect(t, parent.theme != nil && parent.theme.accent == _TEST_ACCENT, "next widget gets the theme")
	testing.expect(t, child.theme == parent.theme, "its children share it")
	testing.expect(t, after.theme == nil, "popped when the widget closes")
	testing.expect_value(t, ctx.theme_depth, 0)
}

@(test)
test_paint_color_pins_and_derives :: proc(t: ^testing.T) {
	th := DEFAULT_THEME
	testing.expect_value(t, paint_get_color(&th, &th.knob, .Fill, th.accent), th.accent)
	pinned := Painter{colors = #partial {.Fill = ColorU8{0x12, 0x34, 0x56, 0xff}}}
	testing.expect_value(t, paint_get_color(&th, &pinned, .Fill, th.accent), ColorU8{0x12, 0x34, 0x56, 0xff})
	th.control_bg.a = 0x80
	testing.expect_value(t, paint_get_color(&th, &th.button, .FillHover, th.control_bg).a, u8(0x80))

	// low contrast between base and target flips toward black (light base) or white (dark base)
	light_base := ColorU8{0xf0, 0xf0, 0xf0, 0xff}
	light_hover := paint_get_color(&th, nil, .FillHover, light_base)
	testing.expect(t, _luma(light_hover) < _luma(light_base), "light base darkens when close to text")

	dark_th := th
	dark_th.text = {0x18, 0x18, 0x18, 0xff}
	dark_base := ColorU8{0x20, 0x20, 0x20, 0xff}
	dark_hover := paint_get_color(&dark_th, nil, .FillHover, dark_base)
	testing.expect(t, _luma(dark_hover) > _luma(dark_base), "dark base lightens when close to text")

	sel := paint_get_color(&th, nil, .FillSelected, th.accent)
	testing.expect(t, sel != th.accent, "selected accent stays distinct")

	zero_th: Theme
	testing.expect_value(t, _disabled_alpha(&zero_th), DEFAULT_THEME.disabled_alpha)
	zero_th.disabled_alpha = 0.25
	testing.expect_value(t, _disabled_alpha(&zero_th), f32(0.25))

	testing.expect_value(t, theme_text_style(&th, .Body).color.?, th.text)
	testing.expect_value(t, theme_text_style(&th, .Caption).color.?, th.text_dim)
	th.text_style[.Caption].color = th.accent
	testing.expect_value(t, theme_text_style(&th, .Caption).color.?, th.accent)
	testing.expect_value(t, theme_text_style(&zero_th, .Title).size, _TEXT_STYLES[.Title].size)
}

_test_cond_sibling :: proc(ctx: ^UIContext, cond: bool) -> Id {
	_test_init_ctx(ctx)
	if cond {
		ui_open_component(ctx)
		ui_close_component(ctx)
	}
	c := ui_open_component(ctx)
	ui_close_component(ctx)
	return c.id
}

_test_row :: proc(ctx: ^UIContext, items: []int, keyed: bool) -> (ids: [4]Id) {
	_test_init_ctx(ctx)
	for v, i in items {
		if keyed do ui_push_id(ctx, v)
		ids[i] = ui_open_component(ctx).id
		ui_close_component(ctx)
		if keyed do ui_pop_id(ctx)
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

when ODIN_DEBUG {
	@(test)
	test_duplicate_key_warns_every_time :: proc(t: ^testing.T) {
		defer free_all(context.temp_allocator)
		ctx: UIContext
		_test_init_ctx(&ctx)
		warnings := 0
		test_logger := context.logger
		context.logger = {procedure = proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
			(^int)(data)^ += 1
		}, data = &warnings, lowest_level = .Warning}
		for v in ([?]int{1, 2, 1, 1}) {
			if ui_id_scoped(&ctx, v) {
				for _ in 0 ..< 2 do _test_leaf(&ctx, ui_fixed(1), ui_fixed(1))
			}
		}
		_ui_push_key_raw(&ctx, 7)
		ui_pop_id(&ctx)
		_test_leaf(&ctx, ui_fixed(1), ui_fixed(1))
		context.logger = test_logger
		testing.expect_value(t, warnings, 2)
	}
}

@(test)
test_retained_payload_and_recycling :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	ctx.frame_counter = 1
	s, fresh := ui_retained_state(&ctx, 1, [2]f32)
	testing.expect(t, fresh, "new entry is fresh")
	s[0] = 5
	s, fresh = ui_retained_state(&ctx, 1, [2]f32)
	testing.expect(t, !fresh && s[0] == 5, "payload kept")
	_, fresh = ui_retained_state(&ctx, 1, f32)
	testing.expect(t, fresh, "type change resets the payload")

	first := _ui_retained_get(&ctx, 1)
	first.hover_t = 0.5
	for k in 2 ..= _RETAINED_MAX {
		ctx.frame_counter += 1
		_ui_retained_get(&ctx, Id(k))
	}
	testing.expect_value(t, ctx.retained_count, _RETAINED_MAX)
	testing.expect(t, ctx.retained_map[1] == first && first.hover_t == 0.5, "entries never move and stay until the store is full")

	ctx.frame_counter += 1
	testing.expect(t, _ui_retained_get(&ctx, _RETAINED_MAX + 1) == first, "the oldest entry is recycled")
	testing.expect(t, 1 not_in ctx.retained_map, "recycled key is gone")
	testing.expect_value(t, ctx.retained_count, _RETAINED_MAX)

	for k in 2 ..= _RETAINED_MAX + 1 do _ui_retained_get(&ctx, Id(k))
	testing.expect(t, _ui_retained_get(&ctx, 1) == &ctx.retained_scratch, "entries in use this frame are never recycled")
}

@(test)
test_salted_keys_keep_internal_state :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	_test_init_ctx(&ctx)
	ui_led(&ctx, true)
	id := ctx.root.last_child.id
	user, _ := ui_retained_state(&ctx, id, [4]u64)
	user^ = max(u64)
	_ = ui_animate(&ctx, id, 1)
	user2, user_fresh := ui_retained_state(&ctx, id, [4]u64)
	testing.expect(t, !user_fresh && user2^ == max(u64), "ui_animate does not collide with ui_retained_state on the same id")
	v, fresh := ui_retained_state(&ctx, ui_salt_id(id, _SALT_LED), f32)
	testing.expect(t, !fresh && v^ == 1, "led state survives ui_retained_state on its own id")
	testing.expect(t, ui_salt_id(id, 1) != ui_salt_id(id, 2) && ui_salt_id(id, 1) != id, "salts give distinct ids")
}

_test_signal_frame :: proc(ctx: ^UIContext, mouse: MouseState) -> Signal {
	ctx.mouse = mouse
	_ui_hit_test(ctx)
	_test_init_ctx(ctx)
	c := ui_open_component(ctx)
	s := ui_make_interactive(ctx, c)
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
	testing.expect_value(t, s.drag_offset, Vec2f{3, -3})
	testing.expect_value(t, ctx.active_id, 0)

	blocker := _ui_retained_get(&ctx, 99)
	blocker^ = {key = 99, rect = {0, 0, 50, 50}, clip = {0, 0, 50, 50}, z = 2, blocks = true}
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, !s.hovered && ctx.hit_id == 99, "a popup on top blocks it")
}

@(test)
test_hit_test_scroll_hover_and_drag_owner :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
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

_test_region_frame :: proc(ctx: ^UIContext, mouse: MouseState, pos: ^Vec2f, constraint := PointConstraint{}, paint: PaintProc = nil) -> (canvas: Signal, point: Signal) {
	ctx.mouse = mouse
	_ui_hit_test(ctx)
	_test_init_ctx(ctx)
	c := _test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
	canvas = ui_make_interactive(ctx, c)
	_test_close_comp(ctx)
	point = ui_drag_point(ctx, pos, 0, 10, constraint, paint)
	_ui_layout_components(ctx)
	_ui_resolve_clips(ctx)
	_ui_update_retained(ctx)
	return
}

@(test)
test_drag_point_sits_above_its_canvas :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	plug.frame_dt = 0.05
	ctx := UIContext{plugin = &plug}
	pos := Vec2f{0.5, 0.5}
	_test_region_frame(&ctx, {}, &pos)
	c, p := _test_region_frame(&ctx, {pos = {50, 50}}, &pos)
	testing.expect(t, p.hovered && !c.hovered, "point takes hover after one frame")
	testing.expect(t, ctx.retained_map[p.id].hover_t > 0, "point hover animates")
	c, p = _test_region_frame(&ctx, {pos = {58, 58}}, &pos)
	testing.expect(t, !p.hovered && c.hovered, "circular hit test excludes bounding box corner")
	c, p = _test_region_frame(&ctx, {pos = {10, 10}}, &pos)
	testing.expect(t, !p.hovered && c.hovered, "canvas elsewhere")

	_test_region_frame(&ctx, {pos = {52, 50}}, &pos)
	_, p = _test_region_frame(&ctx, {pos = {52, 50}, down = {.Left}, pressed = {.Left}}, &pos)
	testing.expect(t, p.pressed && p.dragging && !p.changed, "press grabs without a jump")
	testing.expect(t, ctx.retained_map[p.id].active_t > 0, "point active animates")
	_, p = _test_region_frame(&ctx, {pos = {72, 30}, down = {.Left}}, &pos)
	testing.expect(t, p.changed && _approx(pos.x, 0.7) && _approx(pos.y, 0.3), "moves by the delta")
	_test_region_frame(&ctx, {pos = {300, -100}, down = {.Left}}, &pos)
	testing.expect_value(t, pos, Vec2f{1, 0})
	_, p = _test_region_frame(&ctx, {pos = {300, -100}, released = {.Left}}, &pos)
	testing.expect(t, p.released && !p.dragging && ctx.active_id == 0, "release")
	_, p = _test_region_frame(&ctx, {pos = {98, 2}}, &pos)
	testing.expect(t, p.hovered, "hit box follows the point, past the canvas edge")
}

@(test)
test_drag_point_constraints_and_paint :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	platform := b.PlatformApi{get_size = proc(r: b.Renderer) -> b.RendererSize { return {logical_width = 400, logical_height = 300, scale_factor = 1} }}
	host := b.HostContext{session_allocator = context.temp_allocator, frame_allocator = context.temp_allocator, platform = &platform}
	plug := PluginController{host = &host, frame_dt = 0.05}
	draw := DrawContext{plugin = &plug, transform = {scale = 1, alpha = 1}}
	plug.draw = &draw
	ctx := UIContext{plugin = &plug}
	pos := Vec2f{0.5, 0.5}
	constraint := PointConstraint{axis = .X, bounds = RectF32{0.2, 0.2, 0.6, 0.6}}
	_test_region_frame(&ctx, {}, &pos, constraint)
	_test_region_frame(&ctx, {pos = {50, 50}}, &pos, constraint)
	_test_region_frame(&ctx, {pos = {50, 50}, down = {.Left}, pressed = {.Left}}, &pos, constraint)
	_, p := _test_region_frame(&ctx, {pos = {95, 10}, down = {.Left}}, &pos, constraint)
	testing.expect(t, p.changed && _approx(pos.x, 0.8) && _approx(pos.y, 0.5), "axis X locks y and clamps x to bounds")

	Painted :: struct {
		called: bool,
		size: Vec2f,
		state: bit_set[WidgetState],
		hover_t, active_t: f32,
	}
	info: Painted
	paint_pt :: proc(d: ^DrawContext, p: ^PaintArgs) {
		out := (^Painted)(p.user_ptr)
		out^ = {called = true, size = p.size, state = p.state, hover_t = p.hover_t, active_t = p.active_t}
	}
	_test_region_frame(&ctx, {pos = {80, 50}, down = {.Left}}, &pos, constraint, paint_pt)
	ctx.root.first_child.paint_args.user_ptr = &info
	_ui_generate_draw_calls(&ctx)
	testing.expect(t, info.called && info.size == {20, 20} && .Active in info.state && info.active_t > 0, "drag point painter runs with size and state")
}

@(test)
test_painter_params_and_next_paint_user :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	StyleA :: struct { glow: f32 }
	StyleB :: struct { glow: f32 }
	a := StyleA{glow = 0.75}
	p := Painter{params = painter_make_custom_params(&a)}
	testing.expect(t, painter_get_params(&p, StyleA) == &a, "matching custom params")
	testing.expect(t, painter_get_params(&p, StyleB) == nil, "mismatched custom params return nil")
	testing.expect(t, painter_get_params(nil, StyleA) == nil, "nil painter returns nil")

	plug := PluginController{frame_dt = 0.016}
	ctx := UIContext{plugin = &plug}
	testing.expect_value(t, ui_frame_dt(&ctx), f32(0.016))
	testing.expect_value(t, ui_fmt(&ctx, "v=%d", 42), "v=42")

	outer_val, inner_val := 1, 2
	_test_init_ctx(&ctx)
	ui_set_next_paint_user_ptr(&ctx, &outer_val)
	parent := ui_open_component(&ctx)
	c1 := ui_open_component(&ctx)
	ui_close_component(&ctx)
	ui_set_next_paint_user_ptr(&ctx, &inner_val)
	c2 := ui_open_component(&ctx)
	ui_close_component(&ctx)
	ui_close_component(&ctx)
	testing.expect(t, parent.paint_args.user_ptr == &outer_val && c1.paint_args.user_ptr == &outer_val, "ui_set_next_paint_user_ptr propagates to children")
	testing.expect(t, c2.paint_args.user_ptr == &inner_val, "child override is preserved")
}

@(test)
test_edit_reads_keys_until_it_ends :: proc(t: ^testing.T) {
	ctx: UIContext
	ctx.keys.pressed = {.Enter}
	ctx.keys.text_len = copy(ctx.keys.text[:], "ab")
	testing.expect(t, !ui_key_pressed(&ctx, .Enter) && ui_keyboard_text(&ctx) == "", "nothing grabbed")
	ui_keyboard_grab(&ctx, 7)
	testing.expect(t, ui_key_pressed(&ctx, .Enter) && ui_keyboard_text(&ctx) == "ab", "grabbed")

	_ui_update_edit(&ctx)
	testing.expect(t, ui_keyboard_held(&ctx, 7) && !ui_keyboard_held(&ctx, 8), "kept while its widget asks")
	ctx.hit_id = 7
	ctx.mouse.pressed = {.Left}
	_ui_update_edit(&ctx)
	testing.expect(t, ui_keyboard_held(&ctx, 7), "a click on it keeps it")
	_ui_retained_get(&ctx, 9).parent = 7
	ctx.hit_id = 9
	_ui_update_edit(&ctx)
	testing.expect(t, ui_keyboard_held(&ctx, 7), "a click inside its subtree keeps it")
	ctx.hit_id = 0
	ctx.mouse.pressed = {.Right}
	_ui_update_edit(&ctx)
	testing.expect_value(t, ctx.edit_key, 0)

	ui_keyboard_grab(&ctx, 7)
	ctx.mouse = {}
	ctx.keys.focus_lost = true
	_ui_update_edit(&ctx)
	testing.expect_value(t, ctx.edit_key, 0)
	ctx.keys = {}

	ui_keyboard_grab(&ctx, 7)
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
	if ui_disabled_scoped(&ctx, true) {
		s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}})
		testing.expect(t, s.released && !s.clicked && !s.hovered, "disabling mid drag releases without a click")
		testing.expect_value(t, ctx.active_id, 0)
		s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
		testing.expect(t, !s.pressed && !s.dragging, "presses are ignored")
	}
}

@(test)
test_disabled_scoped_nesting_and_deferred_set_theme :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	base := DEFAULT_THEME
	next_th := DEFAULT_THEME
	next_th.accent = _TEST_ACCENT
	ui_set_theme(&ctx, base)
	testing.expect_value(t, ctx.theme.accent, base.accent)

	_test_init_ctx(&ctx)
	before := ui_open_component(&ctx)
	ui_close_component(&ctx)
	ui_set_theme(&ctx, next_th)
	after := ui_open_component(&ctx)
	ui_close_component(&ctx)
	testing.expect_value(t, _comp_theme(&ctx, before).accent, base.accent)
	testing.expect_value(t, _comp_theme(&ctx, after).accent, base.accent)
	testing.expect(t, ctx.pending_theme != nil && ctx.pending_theme.accent == _TEST_ACCENT, "mid-frame ui_set_theme queues for next frame")

	a, b_comp, c, d: ^Component
	if ui_disabled_scoped(&ctx, true) {
		a = ui_open_component(&ctx)
		ui_close_component(&ctx)
		if ui_disabled_scoped(&ctx, false) {
			b_comp = ui_open_component(&ctx)
			ui_close_component(&ctx)
		}
		if ui_disabled_scoped(&ctx, true) {
			c = ui_open_component(&ctx)
			ui_close_component(&ctx)
		}
	}
	d = ui_open_component(&ctx)
	ui_close_component(&ctx)
	testing.expect(t, a.disabled && b_comp.disabled && c.disabled && !d.disabled, "nested disabled scopes stay disabled until outer ends")
	testing.expect_value(t, ctx.disabled_depth, 0)
}

@(test)
test_disabled_blocks_clicks_below :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_ui_retained_get(&ctx, 1)^ = {key = 1, rect = {0, 0, 100, 100}, clip = {0, 0, 100, 100}, z = 1, interactive = true}
	_ui_retained_get(&ctx, 2)^ = {key = 2, rect = {0, 0, 50, 50}, clip = {0, 0, 100, 100}, z = 2, interactive = true, disabled = true}
	ctx.mouse.pos = {20, 20}
	_ui_hit_test(&ctx)
	testing.expect(t, ctx.hovered_id == 0 && ctx.hit_id == 2, "a disabled widget hides what is under it")
	ctx.mouse.pos = {70, 70}
	_ui_hit_test(&ctx)
	testing.expect_value(t, ctx.hovered_id, 1)
}

@(test)
test_nested_popups_draw_above_later_ones :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	a := _test_open_comp(&ctx, ui_fixed(10), ui_fixed(10))
	a.floating = true
	nested := _test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	nested.floating = true
	_test_close_comp(&ctx)
	later := _test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	later.floating = true
	_ui_layout_components(&ctx)
	order: [dynamic]^Component
	order.allocator = context.temp_allocator
	it := _ui_iterate_draw_order(&ctx)
	for c in _ui_next_draw_order(&it) do append(&order, c)
	testing.expect_value(t, len(order), 4)
	testing.expect(t, order[1] == a && order[2] == later && order[3] == nested, "each float depth draws after the one below")
}

@(test)
test_popup_stack_closes_from_the_top :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_ui_retained_get(&ctx, 2).parent = 1
	_ui_retained_get(&ctx, 3).parent = 2
	_ui_retained_get(&ctx, 4).parent = 1
	_ui_retained_get(&ctx, 5)
	reopen :: proc(ctx: ^UIContext) {
		ctx.open_popup_count = 0
		_ui_popup_open(ctx, 1)
		_ui_popup_open(ctx, 2)
	}
	click :: proc(ctx: ^UIContext, hit: Id) -> int {
		ctx.hit_id = hit
		ctx.mouse.pressed = {.Left}
		_ui_update_popups(ctx)
		ctx.mouse.pressed = {}
		return ctx.open_popup_count
	}
	reopen(&ctx)
	testing.expect_value(t, click(&ctx, 3), 2)
	reopen(&ctx)
	testing.expect_value(t, click(&ctx, 2), 2)
	reopen(&ctx)
	testing.expect_value(t, click(&ctx, 4), 1)
	reopen(&ctx)
	testing.expect_value(t, click(&ctx, 5), 0)

	reopen(&ctx)
	ctx.hit_id = 5
	ctx.mouse.pressed = {.Right}
	_ui_update_popups(&ctx)
	ctx.mouse.pressed = {}
	testing.expect_value(t, ctx.open_popup_count, 0)

	reopen(&ctx)
	ctx.keys.focus_lost = true
	_ui_update_popups(&ctx)
	ctx.keys.focus_lost = false
	testing.expect_value(t, ctx.open_popup_count, 0)

	reopen(&ctx)
	ctx.keys.pressed = {.Escape}
	_ui_update_popups(&ctx)
	ctx.keys.pressed = {}
	testing.expect(t, ctx.open_popup_count == 1 && ctx.open_popups[0].popup_id == 1, "escape closes the top one")

	_ui_popup_open(&ctx, 2)
	_ui_popup_keep(&ctx, 1)
	_ui_update_popups(&ctx)
	_ui_popup_keep(&ctx, 1)
	_ui_update_popups(&ctx)
	testing.expect(t, ctx.open_popup_count == 1 && ctx.open_popups[0].popup_id == 1, "a popup not built for a frame closes")
}

@(test)
test_detached_component_clears_hitbox_immediately :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	frame :: proc(ctx: ^UIContext, detach: bool) -> (behind_id, overlay_id: Id) {
		ctx.frame_counter += 1
		_test_init_ctx(ctx)
		behind := _test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
		ui_make_interactive(ctx, behind)
		behind_id = behind.id
		overlay := _test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
		overlay.floating = true
		ui_make_interactive(ctx, overlay)
		overlay_id = overlay.id
		_test_close_comp(ctx)
		if detach {
			behind.first_child = nil
			behind.last_child = nil
		}
		_test_close_comp(ctx)
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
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

TestInput :: struct {
	q: b.InputQueue,
	mouse: MouseState,
	keys: KeyState,
}

_test_input_push :: proc(s: ^TestInput, events: ..b.InputEvent) {
	for e in events do b.input_push(&s.q, e)
}

_test_input_frame :: proc(s: ^TestInput) -> (text: string) {
	s.mouse = {pos = s.mouse.pos, down = s.mouse.down, modifiers = s.mouse.modifiers}
	s.keys = {down = s.keys.down, editing = s.keys.editing}
	_ui_drain_input(&s.q, &s.mouse, &s.keys)
	return string(s.keys.text[:s.keys.text_len])
}

@(test)
test_drain_input_mouse :: proc(t: ^testing.T) {
	s: TestInput
	_test_input_push(&s,
		b.MouseMoveEvent{pos = {1, 1}},
		b.MouseButtonEvent{button = .Left, down = true, double = true, pos = {2, 2}, mods = {.Shift}},
		b.MouseButtonEvent{button = .Left, pos = {2, 2}},
		b.MouseMoveEvent{pos = {9, 9}},
		b.MouseWheelEvent{delta = {0, 40}, pos = {9, 9}},
	)
	_test_input_frame(&s)
	testing.expect(t, s.mouse.pressed == {.Left} && s.mouse.double_clicked == {.Left} && s.mouse.down == {.Left}, "press")
	testing.expect(t, s.mouse.pos == {2, 2} && s.mouse.modifiers == {.Shift}, "press keeps its position and modifiers")
	_test_input_frame(&s)
	testing.expect(t, s.mouse.pressed == {} && s.mouse.released == {.Left} && s.mouse.down == {} && s.mouse.pos == {2, 2}, "release waits a frame")
	_test_input_frame(&s)
	testing.expect(t, s.mouse.pos == {9, 9} && s.mouse.scroll_delta == {0, 40} && s.q.count == 0, "then the move and wheel")

	_test_input_push(&s, b.MouseButtonEvent{button = .Left, pos = {9, 9}})
	_test_input_frame(&s)
	testing.expect(t, s.mouse.released == {}, "a release without a press is ignored")
}

@(test)
test_drain_input_text_order :: proc(t: ^testing.T) {
	s: TestInput
	_test_input_push(&s,
		b.KeyEvent{key = .A, down = true}, b.TextEvent{'a'}, b.KeyEvent{key = .A}, b.TextEvent{'b'},
		b.KeyEvent{key = .Backspace, down = true},
		b.KeyEvent{key = .Backspace, down = true, repeat = true},
		b.KeyEvent{key = .Left, down = true},
		b.TextEvent{'c'},
		b.KeyEvent{key = .V, down = true, mods = {.Ctrl}},
	)
	testing.expect_value(t, _test_input_frame(&s), "a")
	testing.expect_value(t, _test_input_frame(&s), "b")
	for k in ([?]Key{.Backspace, .Backspace, .Left}) {
		testing.expect_value(t, _test_input_frame(&s), "")
		testing.expect_value(t, s.keys.pressed, bit_set[Key]{k})
	}
	testing.expect_value(t, _test_input_frame(&s), "c")
	testing.expect_value(t, _test_input_frame(&s), "")
	testing.expect(t, s.keys.pressed == {.V} && s.mouse.modifiers == {.Ctrl}, "shortcut waits for text")

	for _ in 0 ..< 20 do _test_input_push(&s, b.TextEvent{0xe9})
	n := len(_test_input_frame(&s))
	n += len(_test_input_frame(&s))
	testing.expect(t, n == 40 && s.q.count == 0, "long text is split, not cut")
}

@(test)
test_drain_input_focus_loss :: proc(t: ^testing.T) {
	s: TestInput
	_test_input_push(&s,
		b.TextEvent{'a'},
		b.MouseButtonEvent{button = .Left, down = true},
		b.FocusLostEvent{},
	)
	testing.expect(t, _test_input_frame(&s) == "a" && s.mouse.pressed == {}, "text lands before the click away")
	_test_input_frame(&s)
	testing.expect(t, s.mouse.pressed == {.Left} && !s.keys.focus_lost, "press")
	_test_input_frame(&s)
	testing.expect(t, s.mouse.down == {} && s.keys.focus_lost, "focus loss lets go")

	_test_input_push(&s, b.MouseButtonEvent{button = .Left, down = true})
	for s.q.dropped == 0 do _test_input_push(&s, b.TextEvent{'a'})
	for s.q.count > 0 do _test_input_frame(&s)
	testing.expect(t, s.mouse.down == {} && s.keys.focus_lost && s.q.dropped == 0, "dropped events let go too")
}

@(test)
test_frame_begin_drains_input :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	platform := b.PlatformApi{get_size = proc(r: b.Renderer) -> b.RendererSize { return {logical_width = 100, logical_height = 100} }}
	host := b.HostContext{platform = &platform, frame_allocator = context.temp_allocator}
	plug := PluginController{host = &host, zoom = 2}
	ctx := new(UIContext, context.temp_allocator)
	ctx.plugin = &plug
	b.input_push(&plug.input, b.MouseButtonEvent{button = .Left, down = true, pos = {20, 10}})
	ui_frame_begin(ctx)
	testing.expect(t, ctx.mouse.pos == {10, 5} && ctx.mouse.pressed == {.Left} && plug.input.count == 0)
}

@(test)
test_glide_transfers_press_across_siblings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	frame :: proc(ctx: ^UIContext, mouse: MouseState) -> (pressed, released: [3]bool) {
		ctx.mouse = mouse
		_ui_hit_test(ctx)
		_test_init_ctx(ctx)
		if ui_glide_scoped(ctx) {
			c := _test_open_comp(ctx, ui_fixed(90), ui_fixed(30))
			ui_make_interactive(ctx, c)
			for i in 0 ..< 3 {
				s := ui_hit_region(ctx, Id(i), {f32(i) * 30, 0, 30, 30})
				pressed[i] = s.pressed
				released[i] = s.released
			}
			_test_close_comp(ctx)
		}
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	// Warm up rects
	frame(&ctx, {})
	// Press key 0
	p, r := frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, p == {true, false, false} && r == {false, false, false}, "key 0 pressed")
	// Glide onto key 1
	p, r = frame(&ctx, {pos = {45, 15}, down = {.Left}})
	testing.expect(t, p == {false, true, false} && r == {true, false, false}, "glide releases key 0 and presses key 1")
	// Hold on key 1 (no re-trigger)
	p, r = frame(&ctx, {pos = {48, 15}, down = {.Left}})
	testing.expect(t, p == {false, false, false} && r == {false, false, false}, "staying on key 1 does not re-trigger")
	// Glide off keys into empty space
	p, r = frame(&ctx, {pos = {120, 15}, down = {.Left}})
	testing.expect(t, p == {false, false, false} && r == {false, true, false}, "gliding off releases key 1")
	// Glide back onto key 2 while still holding left button
	p, r = frame(&ctx, {pos = {75, 15}, down = {.Left}})
	testing.expect(t, p == {false, false, true} && r == {false, false, false}, "re-entering group presses key 2")
	// Release mouse
	p, r = frame(&ctx, {pos = {75, 15}, released = {.Left}})
	testing.expect(t, p == {false, false, false} && r == {false, false, true}, "release ends key 2")
}

@(test)
test_drag_source_and_drop_target :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	TAG :: u32(42)
	val := 123

	frame :: proc(ctx: ^UIContext, mouse: MouseState, val: ^int) -> (dragging, hovered, dropped: bool, got: rawptr) {
		ctx.mouse = mouse
		_ui_hit_test(ctx)
		_ui_update_drag(ctx)
		_test_init_ctx(ctx)
		src := _test_open_comp(ctx, ui_fixed(40), ui_fixed(30))
		ui_make_interactive(ctx, src)
		_test_close_comp(ctx)
		dragging = ui_drag_source(ctx, {tag = TAG, data = val})

		dst := _test_open_comp(ctx, ui_fixed(40), ui_fixed(30))
		ui_make_interactive(ctx, dst)
		_test_close_comp(ctx)
		payload, h, d := ui_accept_widget_drag(ctx, TAG)
		hovered, dropped, got = h, d, payload.data

		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	// Warm up rects: src at x=0..40, dst at x=40..80
	frame(&ctx, {}, &val)
	// Press src and move only 2px (below 4px threshold)
	dragging, hovered, dropped, got := frame(&ctx, {pos = {10, 15}, down = {.Left}, pressed = {.Left}}, &val)
	testing.expect(t, !dragging && !hovered && !dropped, "press alone does not start drag")
	dragging, hovered, dropped, got = frame(&ctx, {pos = {12, 15}, down = {.Left}}, &val)
	testing.expect(t, !dragging, "below 4px threshold does not start drag")
	// Move past threshold onto dst
	dragging, hovered, dropped, got = frame(&ctx, {pos = {55, 15}, down = {.Left}}, &val)
	testing.expect(t, dragging && !hovered, "targets are found the frame after a drag starts")
	dragging, hovered, dropped, got = frame(&ctx, {pos = {55, 15}, down = {.Left}}, &val)
	testing.expect(t, dragging && hovered && !dropped && got == &val, "drag past threshold hovers target with payload")
	// Release over dst -> dropped
	dragging, hovered, dropped, got = frame(&ctx, {pos = {55, 15}, released = {.Left}}, &val)
	testing.expect(t, !dragging && hovered && dropped && got == &val, "release over target triggers drop")
	// Next frame clears drag state
	dragging, hovered, dropped, _ = frame(&ctx, {pos = {55, 15}}, &val)
	testing.expect(t, !dragging && !hovered && !dropped, "drag state cleared after drop frame")

	frame(&ctx, {pos = {10, 15}, down = {.Left}, pressed = {.Left}}, &val)
	dragging, _, _, _ = frame(&ctx, {pos = {55, 15}, down = {.Left}}, &val)
	testing.expect(t, dragging, "second drag starts")
	ctx.keys.pressed = {.Escape}
	dragging, _, _, _ = frame(&ctx, {pos = {55, 15}, down = {.Left}}, &val)
	testing.expect(t, !dragging, "Escape cancels the drag")
	ctx.keys.pressed = {}
	dragging, _, _, _ = frame(&ctx, {pos = {60, 15}, down = {.Left}}, &val)
	testing.expect(t, !dragging, "still holding the mouse does not restart it")
	_, _, dropped, _ = frame(&ctx, {pos = {60, 15}, released = {.Left}}, &val)
	testing.expect(t, !dropped, "release after Escape drops nothing")
}

@(test)
test_widget_drag_targets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	TAG :: u32(1)
	OTHER_TAG :: u32(2)
	Target :: enum { Outer, Inner, Label, Off, Popup_Owner }

	frame :: proc(ctx: ^UIContext, mouse: MouseState) -> (hovered, dropped: bit_set[Target]) {
		place :: proc(ctx: ^UIContext, r: RectF32) -> ^Component {
			ui_set_next_rect(ctx, r)
			return ui_open_component(ctx)
		}
		accept :: proc(ctx: ^UIContext, tag: u32, target: Target, hovered, dropped: ^bit_set[Target]) {
			_, h, d := ui_accept_widget_drag(ctx, tag)
			if h do hovered^ += {target}
			if d do dropped^ += {target}
		}
		ctx.mouse = mouse
		_ui_hit_test(ctx)
		_ui_update_drag(ctx)
		_test_init_ctx(ctx)
		if ui_id_scoped(ctx, 1) {
			src := place(ctx, {200, 0, 20, 20})
			ui_make_interactive(ctx, src)
			ui_close_component(ctx)
			ui_drag_source(ctx, {tag = TAG})
		}
		if ui_id_scoped(ctx, 2) {
			place(ctx, {0, 0, 100, 100})
			accept(ctx, TAG, .Outer, &hovered, &dropped)
			if ui_id_scoped(ctx, 3) {
				place(ctx, {0, 0, 40, 40})
				accept(ctx, TAG, .Inner, &hovered, &dropped)
				ui_close_component(ctx)
			}
			if ui_id_scoped(ctx, 4) {
				place(ctx, {60, 0, 40, 40})
				accept(ctx, OTHER_TAG, .Inner, &hovered, &dropped)
				ui_close_component(ctx)
			}
			if ui_id_scoped(ctx, 5) {
				popup := place(ctx, {60, 60, 40, 40})
				popup.blocks_input = true
				ui_close_component(ctx)
			}
			ui_close_component(ctx)
		}
		if ui_id_scoped(ctx, 6) {
			place(ctx, {120, 0, 40, 40})
			ui_close_component(ctx)
			accept(ctx, OTHER_TAG, .Label, &hovered, &dropped)
			accept(ctx, TAG, .Label, &hovered, &dropped)
		}
		if ui_disabled_scoped(ctx, true) {
			if ui_id_scoped(ctx, 7) {
				place(ctx, {120, 60, 40, 40})
				ui_close_component(ctx)
				accept(ctx, TAG, .Off, &hovered, &dropped)
			}
		}
		if ui_id_scoped(ctx, 8) {
			button := place(ctx, {0, 120, 20, 20})
			ui_make_interactive(ctx, button)
			ui_close_component(ctx)
			ui_set_next_float(ctx, {offset = {40, 120}})
			popup := ui_open_component(ctx)
			popup.layout = {w = ui_fixed(20), h = ui_fixed(20)}
			popup.blocks_input = true
			ui_close_component(ctx)
			accept(ctx, TAG, .Popup_Owner, &hovered, &dropped)
		}
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	cases := [?]struct { pos: Vec2f, want: bit_set[Target], name: string }{
		{{20, 80}, {.Outer}, "empty space of a container"},
		{{20, 20}, {.Inner}, "deepest target wins"},
		{{80, 20}, {.Outer}, "child with another tag passes it on"},
		{{80, 80}, {}, "popup blocks the target behind it"},
		{{130, 20}, {.Label}, "widget that isn't interactive, with two tags"},
		{{130, 80}, {}, "disabled target"},
		{{10, 130}, {.Popup_Owner}, "widget with a popup open"},
		{{50, 130}, {}, "popup of the target"},
		{{190, 190}, {}, "no target"},
	}
	frame(&ctx, {})
	for c in cases {
		frame(&ctx, {pos = {210, 10}, down = {.Left}, pressed = {.Left}})
		frame(&ctx, {pos = c.pos, down = {.Left}})
		hovered, dropped := frame(&ctx, {pos = c.pos, down = {.Left}})
		testing.expectf(t, hovered == c.want && dropped == {}, "hover on %s: %v", c.name, hovered)
		_, dropped = frame(&ctx, {pos = c.pos, released = {.Left}})
		testing.expectf(t, dropped == c.want, "drop on %s: %v", c.name, dropped)
		hovered, dropped = frame(&ctx, {pos = c.pos})
		testing.expectf(t, hovered == {} && dropped == {}, "a drop on %s lasts one frame", c.name)
	}
}

@(test)
test_file_dialog_persists_until_claimed :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	FakePoll :: struct {
		step: int,
	}
	fake: FakePoll
	poll_proc :: proc(r: b.Renderer, alloc: mem.Allocator) -> (u32, []string, b.FileDialogStatus, bool) {
		f := (^FakePoll)(r)
		switch f.step {
		case 0:
			f.step = 1
			p := make([]string, 1, alloc)
			p[0] = strings.clone("/tmp/kick.wav", alloc)
			return 7, p, .Accepted, true
		case 1:
			f.step = 2
			return 8, nil, .Cancelled, true
		case 2:
			f.step = 3
			return 9, nil, .Failed, true
		}
		return 0, nil, {}, false
	}
	get_size_proc :: proc(r: b.Renderer) -> b.RendererSize {
		return {logical_width = 200, logical_height = 200, scale_factor = 1, physical_width = 200, physical_height = 200}
	}

	plat := b.PlatformApi{
		get_size = get_size_proc,
		file_dialog_poll = poll_proc,
		file_dialog_open = proc(r: b.Renderer, id: u32, req: b.FileDialogRequest) -> bool { return true },
	}
	host := b.HostContext{
		platform = &plat,
		renderer = b.Renderer(&fake),
		frame_allocator = context.temp_allocator,
		session_allocator = context.temp_allocator,
	}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug}

	ui_frame_begin(&ctx)
	_, _, done_other := ui_file_dialog_poll(&ctx, 99)
	testing.expect(t, !done_other, "unrelated dialog id does not claim result")
	ctx.current_component = nil

	ui_frame_begin(&ctx)
	paths, status, done := ui_file_dialog_poll(&ctx, 7)
	testing.expect(t, done && status == .Accepted && len(paths) == 1 && paths[0] == "/tmp/kick.wav", "unclaimed dialog result persists across frames")
	_, _, done2 := ui_file_dialog_poll(&ctx, 7)
	testing.expect(t, !done2, "claimed result is consumed")

	c_paths, c_status, c_done := ui_file_dialog_poll(&ctx, 8)
	testing.expect(t, c_done && c_status == .Cancelled && len(c_paths) == 0, "cancelled status arrives with no paths")

	f_paths, f_status, f_done := ui_file_dialog_poll(&ctx, 9)
	testing.expect(t, f_done && f_status == .Failed && len(f_paths) == 0, "failed status arrives with no paths")
	ctx.current_component = nil

	fake.step = 0
	ui_frame_begin(&ctx)
	testing.expect(t, ui_file_dialog_open(&ctx, 7, {mode = .Open}))
	_, _, stale := ui_file_dialog_poll(&ctx, 7)
	testing.expect(t, !stale, "reopening an id drops its unclaimed result")
	_, _, kept := ui_file_dialog_poll(&ctx, 8)
	testing.expect(t, kept, "other ids keep their results")
	ctx.current_component = nil
}

@(test)
test_file_dialog_rejects_save_pick_folders :: proc(t: ^testing.T) {
	opened_called := false
	open_proc :: proc(r: b.Renderer, id: u32, req: b.FileDialogRequest) -> bool {
		(^bool)(r)^ = true
		return true
	}
	plat := b.PlatformApi{file_dialog_open = open_proc}
	host := b.HostContext{platform = &plat, renderer = b.Renderer(&opened_called)}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug}

	ok := ui_file_dialog_open(&ctx, 1, {mode = .Save, pick_folders = true})
	testing.expect(t, !ok && !opened_called, "Save with pick_folders returns false without opening")
}

@(test)
test_file_dialog_blocks_and_clears_input :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	FakeDialog :: struct {
		active: bool,
		drop_sent: bool,
		focus_calls: int,
		last_focus: bool,
	}
	fake: FakeDialog
	open_proc :: proc(r: b.Renderer, id: u32, req: b.FileDialogRequest) -> bool {
		f := (^FakeDialog)(r)
		if f.active do return false
		f.active = true
		return true
	}
	active_proc :: proc(r: b.Renderer) -> bool {
		return (^FakeDialog)(r).active
	}
	drop_proc :: proc(r: b.Renderer, alloc: mem.Allocator) -> ([]string, Vec2f, bool) {
		f := (^FakeDialog)(r)
		if f.drop_sent do return nil, {}, false
		f.drop_sent = true
		p := make([]string, 1, alloc)
		p[0] = strings.clone("/tmp/drop.wav", alloc)
		return p, {10, 10}, true
	}
	focus_proc :: proc(r: b.Renderer, focus: bool) {
		f := (^FakeDialog)(r)
		f.focus_calls += 1
		f.last_focus = focus
	}
	get_size_proc :: proc(r: b.Renderer) -> b.RendererSize {
		return {logical_width = 200, logical_height = 200, scale_factor = 1, physical_width = 200, physical_height = 200}
	}

	plat := b.PlatformApi{
		get_size = get_size_proc,
		set_keyboard_focus = focus_proc,
		file_dialog_open = open_proc,
		file_dialog_active = active_proc,
		file_drop_poll = drop_proc,
	}
	host := b.HostContext{
		platform = &plat,
		renderer = b.Renderer(&fake),
		frame_allocator = context.temp_allocator,
		session_allocator = context.temp_allocator,
	}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug}

	// Hold mouse, keyboard, drag, popup before opening dialog
	ctx.raw_mouse.down = {.Left}
	ctx.active_id = 42
	ctx.hovered_id = 42
	ctx.drag_active = true
	ctx.drag_source_id = 42
	_ui_popup_open(&ctx, 100)
	ui_keyboard_grab(&ctx, 77)
	plug.keys.down = {.A}

	opened := ui_file_dialog_open(&ctx, 1, {mode = .Open})
	testing.expect(t, opened, "dialog opened")
	testing.expect(t, !ui_file_dialog_open(&ctx, 2, {mode = .Open}), "second dialog rejected while open")
	testing.expect(t, ctx.raw_mouse.down == {} && ctx.active_id == 0 && ctx.hovered_id == 0, "mouse and active cleared on open")
	testing.expect(t, ctx.edit_key == 0 && !fake.last_focus && plug.keys.down == {}, "keyboard released on open")
	testing.expect(t, !ctx.drag_active && ctx.open_popup_count == 0, "drag and popups cleared on open")

	// Queue mouse, keyboard, text, and drop while dialog is open
	b.input_push(&plug.input, b.MouseButtonEvent{button = .Left, down = true, pos = {10, 10}})
	b.input_push(&plug.input, b.KeyEvent{key = .Enter, down = true})
	b.input_push(&plug.input, b.TextEvent{r = 'x'})

	ui_frame_begin(&ctx)
	testing.expect(t, ctx.mouse.pressed == {} && ctx.mouse.down == {}, "no mouse input while dialog is open")
	testing.expect(t, ctx.keys.pressed == {} && ctx.keys.text_len == 0, "no keyboard input while dialog is open")
	testing.expect(t, ctx.drag_targets[.File] == nil && len(ctx.drop_paths) == 0, "no file drop while dialog is open")
	testing.expect(t, plug.input.count == 0, "queued input discarded while dialog is open")
	ctx.current_component = nil

	// After dialog closes, nothing is stuck held down
	fake.active = false
	ui_frame_begin(&ctx)
	testing.expect(t, ctx.mouse.down == {} && ctx.keys.down == {} && ctx.active_id == 0, "nothing stuck held down after dialog closes")
	ctx.current_component = nil
}

@(test)
test_file_drop_targets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	FakeDrop :: struct {
		pos: Vec2f,
		hovering, dropped, accepted: bool,
	}
	fake: FakeDrop
	plat := b.PlatformApi{
		get_size = proc(r: b.Renderer) -> b.RendererSize {
			return {logical_width = 200, logical_height = 200, scale_factor = 1, physical_width = 200, physical_height = 200}
		},
		file_drop_hover = proc(r: b.Renderer) -> (Vec2f, bool) {
			f := (^FakeDrop)(r)
			return f.pos, f.hovering
		},
		file_drop_accept = proc(r: b.Renderer, accept: bool) {
			(^FakeDrop)(r).accepted = accept
		},
		file_drop_poll = proc(r: b.Renderer, alloc: mem.Allocator) -> ([]string, Vec2f, bool) {
			f := (^FakeDrop)(r)
			if !f.dropped do return nil, {}, false
			f.dropped = false
			p := make([]string, 1, alloc)
			p[0] = "/tmp/sample.wav"
			return p, f.pos, true
		},
	}
	host := b.HostContext{
		platform = &plat,
		renderer = b.Renderer(&fake),
		frame_allocator = context.temp_allocator,
		session_allocator = context.temp_allocator,
	}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug}

	Target :: enum { Outer, Inner, Label, Off, Float, Popup_Owner, Parent }
	place :: proc(ctx: ^UIContext, r: RectF32) -> ^Component {
		ui_set_next_rect(ctx, r)
		return ui_open_component(ctx)
	}
	frame :: proc(ctx: ^UIContext) -> (hovered, dropped: bit_set[Target]) {
		mark :: proc(hovered, dropped: ^bit_set[Target], target: Target, paths: []string, h, d: bool) {
			if h do hovered^ += {target}
			if d && len(paths) == 1 do dropped^ += {target}
		}
		ui_frame_begin(ctx)
		if ui_id_scoped(ctx, 1) {
			place(ctx, {0, 0, 100, 100})
			p, h, d := ui_accept_file_drag(ctx)
			mark(&hovered, &dropped, .Outer, p, h, d)
			if ui_id_scoped(ctx, 2) {
				place(ctx, {0, 0, 40, 40})
				p, h, d = ui_accept_file_drag(ctx)
				mark(&hovered, &dropped, .Inner, p, h, d)
				ui_close_component(ctx)
			}
			if ui_id_scoped(ctx, 3) {
				popup := place(ctx, {60, 60, 40, 40})
				popup.blocks_input = true
				ui_close_component(ctx)
			}
			ui_close_component(ctx)
		}
		if ui_id_scoped(ctx, 4) {
			place(ctx, {120, 0, 40, 40})
			ui_close_component(ctx)
			p, h, d := ui_accept_file_drag(ctx)
			mark(&hovered, &dropped, .Label, p, h, d)
		}
		if ui_disabled_scoped(ctx, true) {
			if ui_id_scoped(ctx, 5) {
				place(ctx, {120, 60, 40, 40})
				ui_close_component(ctx)
				p, h, d := ui_accept_file_drag(ctx)
				mark(&hovered, &dropped, .Off, p, h, d)
			}
		}
		if ui_id_scoped(ctx, 6) {
			button := place(ctx, {0, 120, 20, 20})
			ui_make_interactive(ctx, button)
			ui_close_component(ctx)
			ui_set_next_float(ctx, {offset = {40, 120}})
			float := ui_open_component(ctx)
			float.layout = {w = ui_fixed(20), h = ui_fixed(20)}
			ui_close_component(ctx)
			p, h, d := ui_accept_file_drag(ctx)
			mark(&hovered, &dropped, .Float, p, h, d)
		}
		if ui_id_scoped(ctx, 7) {
			button := place(ctx, {80, 120, 20, 20})
			ui_make_interactive(ctx, button)
			ui_close_component(ctx)
			ui_set_next_float(ctx, {offset = {120, 120}})
			popup := ui_open_component(ctx)
			popup.layout = {w = ui_fixed(20), h = ui_fixed(20)}
			popup.blocks_input = true
			ui_close_component(ctx)
			p, h, d := ui_accept_file_drag(ctx)
			mark(&hovered, &dropped, .Popup_Owner, p, h, d)
		}
		if ui_id_scoped(ctx, 8) {
			place(ctx, {0, 160, 20, 20})
			p, h, d := ui_accept_file_drag(ctx)
			mark(&hovered, &dropped, .Parent, p, h, d)
			ui_set_next_float(ctx, {offset = {40, 0}})
			child := ui_open_component(ctx)
			child.layout = {w = ui_fixed(20), h = ui_fixed(20)}
			ui_make_interactive(ctx, child)
			ui_close_component(ctx)
			ui_close_component(ctx)
		}
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	frame(&ctx)
	cases := [?]struct { pos: Vec2f, want: bit_set[Target], name: string }{
		{{50, 20}, {.Outer}, "plain container"},
		{{20, 20}, {.Inner}, "deepest target wins"},
		{{80, 80}, {}, "popup blocks the target behind it"},
		{{130, 20}, {.Label}, "widget that isn't interactive"},
		{{130, 80}, {}, "disabled target"},
		{{10, 130}, {}, "widget before a floating target"},
		{{50, 130}, {.Float}, "floating target"},
		{{90, 130}, {.Popup_Owner}, "widget with a popup open"},
		{{130, 130}, {}, "popup of the target"},
		{{10, 170}, {.Parent}, "target with a floating child"},
		{{50, 170}, {}, "floating child outside its target"},
		{{190, 190}, {}, "no target"},
	}
	for c in cases {
		fake = {pos = c.pos, hovering = true}
		hovered, dropped := frame(&ctx)
		testing.expectf(t, hovered == c.want && dropped == {}, "hover on %s: %v", c.name, hovered)
		testing.expectf(t, fake.accepted == (c.want != {}), "cursor on %s", c.name)

		fake = {pos = c.pos, dropped = true}
		_, dropped = frame(&ctx)
		testing.expectf(t, dropped == c.want, "drop on %s: %v", c.name, dropped)
		testing.expectf(t, !fake.accepted, "nothing to accept after a drop on %s", c.name)
	}
	hovered, dropped := frame(&ctx)
	testing.expect(t, hovered == {} && dropped == {}, "a drop lasts one frame")
}
