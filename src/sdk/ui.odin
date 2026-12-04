package sdk

import "base:intrinsics"
import "core:math"
import "core:log"
import "core:testing"
import b "../bridge"

UITheme :: struct {
	bg_color: ColorU8,
	panel_bg_color: ColorU8,

	button_color: ColorU8,
	button_hover_color: ColorU8,
	button_active_color: ColorU8,

	slider_track_color: ColorU8,
	slider_color: ColorU8,
	slider_hover_color: ColorU8,
	slider_active_color: ColorU8,

	toggle_on_color: ColorU8,
	toggle_off_color: ColorU8,
	toggle_thumb_color: ColorU8,

	text_color: ColorU8,

	border_color: ColorU8,
	panel_border_color: ColorU8,

	padding: f32,
	item_spacing: f32,
	corner_radius: f32,
	border_width: f32,
	font_size: f32,
	panel_border_width: f32,

	slider_width: f32,
	slider_rail_width: f32,
	slider_rail_border_width: f32,
	slider_thumb_border_width: f32,

	knob_size: f32,
	knob_arc_thickness: f32,
	knob_track_thickness: f32,
	knob_indicator_inset: f32,
	knob_start_angle: f32,
	knob_sweep_angle: f32,
	knob_drag_pixels: f32,

	toggle_width: f32,
	toggle_height: f32,
	toggle_thumb_margin: f32,

	popup_bg_color: ColorU8,
	popup_border_color: ColorU8,
	menu_item_hover_color: ColorU8,
	menu_item_height: f32,
	menu_gap: f32,
	chevron_size: f32,
}

DEFAULT_THEME : UITheme : {
	bg_color = {0x3c, 0x3f, 0x41, 0xff},
	panel_bg_color = {0x3c, 0x3f, 0x41, 0xff},
	button_color = {0x4e, 0x50, 0x52, 0xff},
	button_hover_color = {0x55, 0x58, 0x5a, 0xff},
	button_active_color = {0x5d, 0x5f, 0x62, 0xff},
	slider_track_color = {0x61, 0x66, 0x69, 0xff},
	slider_color = {0x4c, 0x87, 0xc8, 0xff},
	slider_hover_color = {0x60, 0x94, 0xce, 0xff},
	slider_active_color = {0x6b, 0x9c, 0xd2, 0xff},
	toggle_on_color = {0x4c, 0x87, 0xc8, 0xff},
	toggle_off_color = {0x61, 0x66, 0x69, 0xff},
	toggle_thumb_color = {0xff, 0xff, 0xff, 0xff},
	text_color = {0xff, 0xff, 0xff, 0xff},
	border_color = {0x61, 0x63, 0x65, 0xff},
	panel_border_color = {0xff, 0xff, 0xff, 0xff},

	padding = 10,
	item_spacing = 10,
	corner_radius = 10,
	border_width = 1.5,
	font_size = FONT_SIZE_DEFAULT,
	panel_border_width = 0.4,

	slider_width = 20,
	slider_rail_width = 4,
	slider_rail_border_width = 0.8,
	slider_thumb_border_width = 0.5,

	knob_size = 64,
	knob_arc_thickness = 5,
	knob_track_thickness = 3,
	knob_indicator_inset = 2,
	knob_start_angle = f32(3 * math.PI / 4),
	knob_sweep_angle = f32(3 * math.PI / 2),
	knob_drag_pixels = 200,

	toggle_width = 40,
	toggle_height = 22,
	toggle_thumb_margin = 3,

	popup_bg_color = {0x45, 0x47, 0x49, 0xff},
	popup_border_color = {0x61, 0x63, 0x65, 0xff},
	menu_item_hover_color = {0x4c, 0x87, 0xc8, 0xff},
	menu_item_height = 24,
	menu_gap = 4,
	chevron_size = 8,
}

THEME_JQ : UITheme : {
	bg_color = {0x1b, 0x1c, 0x19, 0xff},
	panel_bg_color = {0x1b, 0x1c, 0x19, 0xff},
	button_color = {0x4e, 0x50, 0x52, 0xff},
	button_hover_color = {0x55, 0x58, 0x5a, 0xff},
	button_active_color = {0x5d, 0x5f, 0x62, 0xff},
	slider_track_color = {0xcc, 0xc5, 0xb9, 0xff},
	slider_color = {0x8d, 0xb3, 0x67, 0xff},
	slider_hover_color = {0x9a, 0xbe, 0x6f, 0xff},
	slider_active_color = {0xb2, 0xd9, 0x8c, 0xff},
	toggle_on_color = {0x57, 0x72, 0x77, 0xff},
	toggle_off_color = {0x40, 0x35, 0x44, 0xff},
	toggle_thumb_color = {0xeb, 0xed, 0xe9, 0xff},
	text_color = {0xe9, 0xe6, 0xde, 0xff},
	border_color = {0xe9, 0xe6, 0xde, 0xff},
	panel_border_color = {0x50, 0x50, 0x50, 0xff},

	padding = 10,
	item_spacing = 10,
	corner_radius = 10,
	border_width = 1.2,
	font_size = FONT_SIZE_DEFAULT,
	panel_border_width = 1.2,

	slider_width = 20,
	slider_rail_width = 4,
	slider_rail_border_width = 0.8,
	slider_thumb_border_width = 0.5,

	knob_size = 64,
	knob_arc_thickness = 5,
	knob_track_thickness = 3,
	knob_indicator_inset = 2,
	knob_start_angle = f32(3 * math.PI / 4),
	knob_sweep_angle = f32(3 * math.PI / 2),
	knob_drag_pixels = 200,

	toggle_width = 40,
	toggle_height = 22,
	toggle_thumb_margin = 3,

	popup_bg_color = {0x26, 0x28, 0x23, 0xff},
	popup_border_color = {0xe9, 0xe6, 0xde, 0xff},
	menu_item_hover_color = {0x3d, 0x47, 0x32, 0xff},
	menu_item_height = 24,
	menu_gap = 4,
	chevron_size = 8,
}

// Persists across frames; call in setup_controller so theme edits survive hot-reload
ui_set_theme :: proc(ctx: ^UIContext, theme: UITheme) {
	ctx.theme = theme
}

ui_push_theme :: proc(ctx: ^UIContext, theme: UITheme) {
	assert(ctx.theme_depth < UI_MAX_DEPTH)
	ctx.theme_stack[ctx.theme_depth] = ctx.theme
	ctx.theme_ptr_stack[ctx.theme_depth] = ctx.active_theme
	ctx.theme_depth += 1
	ctx.theme = theme
	alloc := ctx.plugin.host.frame_allocator if (ctx.plugin != nil && ctx.plugin.host != nil) else context.temp_allocator
	copy_ptr := new(UITheme, alloc)
	copy_ptr^ = theme
	ctx.active_theme = copy_ptr
}

ui_pop_theme :: proc(ctx: ^UIContext) {
	assert(ctx.theme_depth > 0)
	ctx.theme_depth -= 1
	ctx.theme = ctx.theme_stack[ctx.theme_depth]
	ctx.active_theme = ctx.theme_ptr_stack[ctx.theme_depth]
}

@(deferred_in = _ui_theme_scope_end)
ui_theme_scope :: proc(ctx: ^UIContext, theme: UITheme) -> bool {
	ui_push_theme(ctx, theme)
	return true
}
_ui_theme_scope_end :: proc(ctx: ^UIContext, theme: UITheme) {
	ui_pop_theme(ctx)
}

// zero values are the defaults
LayoutDirection :: enum { Horizontal, Vertical }
SliderOrientation :: enum { Vertical, Horizontal }

AlignX :: enum { Left, Center, Right, }
AlignY :: enum { Top, Center, Bottom, }

// grow is content size plus a weighted share of leftover space
SizingType :: enum { Fit, Fixed, Grow, Percent }

AxisSizing :: struct {
	type: SizingType,
	value: f32, // fixed: pixels, percent: 0..1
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

ComponentType :: enum {
	Panel,
	Label,
	Button,
	Slider,
	Toggle,
	Knob,
	Canvas,
	DropDown,
	DropDownItem,
}

PanelData :: struct {
	background: bool,
	popup: bool,
}

LabelData :: struct {
	text: string,
	size: f32,
	text_align: AlignX,
}

ButtonData :: struct {
	label: string,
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

SliderData :: struct {
	orientation: SliderOrientation,
	binding: ValueBinding,
}

ToggleData :: struct {
	binding: ToggleBinding,
}

KnobData :: struct {
	binding: ValueBinding,
}

CanvasData :: struct {
	draw_proc: proc(ctx: ^UIContext, this: ^Component, data: rawptr),
	data: rawptr
}

DropDownData :: struct {
	choices: []string,
	binding: ValueBinding,
}

DropDownItemData :: struct {
	owner_id: u32,
	index: int,
	count: int,
	text: string,
	selected: bool,
	binding: ValueBinding,
}

ComponentData :: union {
	PanelData,
	LabelData,
	ButtonData,
	SliderData,
	ToggleData,
	KnobData,
	CanvasData,
	DropDownData,
	DropDownItemData,
}

Component :: struct {
	type: ComponentType,
	id: u32, // zero = doesn't want input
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
	grow_frozen: bool, // grow pass scratch

	parent: ^Component,
	first_child: ^Component,
	last_child: ^Component,
	next_sibling: ^Component,
	theme: ^UITheme, // nil = use ctx.theme

	data: ComponentData,
}

ComponentIterator :: struct {
	current: ^Component,
}

UI_CHUNK_SIZE :: 64
UI_MAX_DEPTH :: 128
UI_MAX_ANIMS :: 128

UIComponentChunk :: struct {
	next: ^UIComponentChunk,
	count: int,
	pool: [UI_CHUNK_SIZE]Component,
}

UIAnimState :: struct {
	id: u32,
	value: f32,
	last_frame_touched: u32,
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
	hovered_id: u32,
	active_id: u32,
	last_clicked_id: u32,
	drag_anchor_mouse_y: f32,
	drag_anchor_norm: f32,
	mouse: MouseState,
	theme: UITheme,
	active_theme: ^UITheme,
	theme_stack: [UI_MAX_DEPTH]UITheme,
	theme_ptr_stack: [UI_MAX_DEPTH]^UITheme,
	theme_depth: int,

	// One popup open at a time. Component construction reads this a frame behind
	// the interact pass that writes it
	open_popup_id: u32,
	open_popup_frame: u32, // suppresses close-on-click-outside on the frame a popup opened
	popup_blocks_mouse: bool,
	needs_redraw: bool, // TODO: unused until we find a better solution than calling the draw callback again

	// Id scoping
	id_seed_stack: [UI_MAX_DEPTH]u32,
	id_seed_count: int,

	// Retained animation state by widget ID
	anims: [UI_MAX_ANIMS]UIAnimState,
	anim_count: int,
	frame_counter: u32,

	plugin: ^PluginController
}

// Salted with the call site, so the same label at two places in the source is
// distinct without manual scoping. Widgets built in a loop share a call site --
// scope those with ui_push_id. Ids change on rebuild since line numbers move
ui_make_id :: proc(ctx: ^UIContext, label: string, loc := #caller_location) -> u32 {
	id := string_hash_u32(label)
	id = (id ~ string_hash_u32(loc.file_path)) * 0x01000193
	id = (id ~ u32(loc.line)) * 0x01000193
	id = (id ~ u32(loc.column)) * 0x01000193
	if ctx.id_seed_count > 0 {
		id = (id ~ ctx.id_seed_stack[ctx.id_seed_count - 1]) * 0x01000193
	}
	return id
}

ui_push_id_raw :: proc(ctx: ^UIContext, value: u32) {
	assert(ctx.id_seed_count < UI_MAX_DEPTH)
	seed := ctx.id_seed_stack[ctx.id_seed_count - 1] if ctx.id_seed_count > 0 else 0
	ctx.id_seed_stack[ctx.id_seed_count] = (seed ~ value) * 0x01000193
	ctx.id_seed_count += 1
}

ui_push_id_string :: proc(ctx: ^UIContext, label: string) {
	ui_push_id_raw(ctx, string_hash_u32(label))
}

ui_push_id_index :: proc(ctx: ^UIContext, index: int) {
	ui_push_id_raw(ctx, u32(index) * 0x9E3779B1)
}

ui_push_id :: proc {ui_push_id_string, ui_push_id_index}

ui_pop_id :: proc(ctx: ^UIContext) {
	assert(ctx.id_seed_count > 0)
	ctx.id_seed_count -= 1
}

@(deferred_in = _ui_id_scope_end)
ui_id_scope :: proc(ctx: ^UIContext, label: string) -> bool {
	ui_push_id_string(ctx, label)
	return true
}
_ui_id_scope_end :: proc(ctx: ^UIContext, label: string) {
	ui_pop_id(ctx)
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

// Exponential approach toward target
ui_animate :: proc(ctx: ^UIContext, id: u32, target: f32, rate: f32 = 14) -> f32 {
	slot: ^UIAnimState
	for &a in ctx.anims[:ctx.anim_count] {
		if a.id == id {
			slot = &a
			break
		}
	}
	if slot == nil {
		if ctx.anim_count < UI_MAX_ANIMS {
			slot = &ctx.anims[ctx.anim_count]
			ctx.anim_count += 1
		} else {
			// Evict the least recently touched entry
			slot = &ctx.anims[0]
			for &a in ctx.anims[1:] {
				if a.last_frame_touched < slot.last_frame_touched do slot = &a
			}
		}
		slot^ = {id = id, value = target}
	}
	slot.last_frame_touched = ctx.frame_counter
	slot.value += (target - slot.value) * (1 - math.exp(-rate * ctx.plugin.frame_dt))
	return slot.value
}

@(deferred_in = ui_frame_end)
ui_frame_scoped :: proc(ctx: ^UIContext) -> bool {
	ui_frame_begin(ctx)
	return true
}

// invisible
@(deferred_in = _ui_panel_close)
ui_panel :: proc(ctx: ^UIContext, layout: Layout) -> bool {
	comp := ui_open_component(ctx)
	comp.layout = layout
	comp.data = PanelData{}
	return true
}
_ui_panel_close :: proc(ctx: ^UIContext, layout: Layout) {
	ui_close_component(ctx)
}

// draws the theme panel background
@(deferred_in = _ui_box_close)
ui_box :: proc(ctx: ^UIContext, layout: Layout) -> bool {
	comp := ui_open_component(ctx)
	comp.layout = layout
	comp.data = PanelData{background = true}
	return true
}
_ui_box_close :: proc(ctx: ^UIContext, layout: Layout) {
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
	comp.data = PanelData{}
	if comp.parent.layout.dir == .Horizontal {
		comp.layout.w = sizing
	} else {
		comp.layout.h = sizing
	}
	ui_close_component(ctx)
}

// grows on both axes by default
ui_canvas :: proc(ctx: ^UIContext, draw_proc: proc(ctx: ^UIContext, this: ^Component, data: rawptr), data: rawptr, loc := #caller_location) {
	comp := ui_open_component(ctx)
	comp.type = .Canvas
	comp.id = ui_make_id(ctx, "canvas", loc)
	comp.data = CanvasData{draw_proc, data}
	comp.layout.w = ui_grow()
	comp.layout.h = ui_grow()
	ui_close_component(ctx)
}

ui_is_hovered :: proc(ctx: ^UIContext, comp: ^Component) -> bool {
	return comp != nil && comp.id != 0 && ctx.hovered_id == comp.id
}

ui_label :: proc(ctx: ^UIContext, text: string, size: f32 = 0, text_align: AlignX = .Left) {
	comp := ui_open_component(ctx)
	comp.type = .Label
	resolved_size := size if size > 0 else ctx.theme.font_size
	text_size := draw_measure_text(ctx.plugin.draw, text, resolved_size)
	comp.layout.w = ui_fixed(text_size.x)
	comp.layout.h = ui_fixed(text_size.y)
	comp.data = LabelData{text = text, size = resolved_size, text_align = text_align}
	ui_close_component(ctx)
}

ui_button :: proc(ctx: ^UIContext, label: string, loc := #caller_location) -> bool {
	id := ui_make_id(ctx, label, loc)
	clicked := ctx.last_clicked_id == id
	if clicked do ctx.last_clicked_id = 0

	comp := ui_open_component(ctx)
	comp.type = .Button
	text_size := draw_measure_text(ctx.plugin.draw, label, ctx.theme.font_size)
	ascent, descent, _ := font_get_vertical_metrics(&ctx.plugin.draw.font_state, ctx.theme.font_size)
	comp.layout.w = ui_fixed(text_size.x + ctx.theme.padding * 2)
	comp.layout.h = ui_fixed((ascent - descent) + ctx.theme.padding * 2)
	comp.id = id
	comp.data = ButtonData{label = label}
	ui_close_component(ctx)
	return clicked
}

ui_slider :: proc(ctx: ^UIContext, label: string, binding: ValueBinding, orientation: SliderOrientation = .Vertical, loc := #caller_location) {
	id := ui_make_id(ctx, label, loc)
	comp := ui_open_component(ctx)
	comp.type = .Slider
	if orientation == .Vertical {
		comp.layout.w = ui_fixed(ctx.theme.slider_width)
		comp.layout.h = ui_grow(min = 200, max = 500)
	} else {
		comp.layout.w = ui_grow(min = 100, max = 500)
		comp.layout.h = ui_fixed(ctx.theme.slider_width)
	}
	comp.id = id
	comp.data = SliderData{orientation, binding}
	ui_close_component(ctx)
}

@(private="file")
ui_open_composite :: proc(ctx: ^UIContext, layout: Layout) {
	comp := ui_open_component(ctx)
	comp.layout = layout
	comp.data = PanelData{}
}

@(private="file")
// name, short_name and labels from the live DLL, the rest from the locked table
ui_param_desc :: proc(ctx: ^UIContext, idx: ParamIndex) -> b.ParamDescriptor {
	live := plugin_api().get_plugin_descriptor().params
	if ctx.plugin == nil || ctx.plugin.host == nil || len(ctx.plugin.host.param_descs) == 0 do return live[idx]
	d := ctx.plugin.host.param_descs[idx]
	if int(idx) < len(live) {
		d.name, d.short_name, d.labels = live[idx].name, live[idx].short_name, live[idx].labels
	}
	return d
}

ui_slider_param_labeled :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := ui_param_desc(ctx, param_idx)
	ui_open_composite(ctx, {dir = .Vertical, h = ui_grow(), gap = 5, align_x = .Center})
	ui_param_value_label(ctx, param_idx)
	ui_slider(ctx, desc.name, ParamBinding{param_idx}, loc = loc)
	ui_label(ctx, desc.name)
	ui_close_component(ctx)
}

ui_slider_h_param_labeled :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := ui_param_desc(ctx, param_idx)
	ui_open_composite(ctx, {w = ui_grow(), gap = 5, align_y = .Center})
	ui_label(ctx, desc.name)
	ui_slider(ctx, desc.name, ParamBinding{param_idx}, orientation = .Horizontal, loc = loc)
	ui_param_value_label(ctx, param_idx, text_align = .Right)
	ui_close_component(ctx)
}

ui_drop_down :: proc(ctx: ^UIContext, label: string, choices: []string, binding: ValueBinding, loc := #caller_location) {
	id := ui_make_id(ctx, label, loc)
	open := ctx.open_popup_id == id

	widest: f32
	for choice in choices {
		widest = math.max(widest, draw_measure_text(ctx.plugin.draw, choice, ctx.theme.font_size).x)
	}
	item_w := widest + ctx.theme.padding * 3

	box := ui_open_component(ctx)
	box.type = .DropDown
	box.id = id
	box.layout.w = ui_fixed(item_w + ctx.theme.chevron_size + ctx.theme.padding)
	box.layout.h = ui_fixed(ctx.theme.menu_item_height)
	box.data = DropDownData{choices = choices, binding = binding}

	if open {
		selected := binding_norm_to_index(ctx, binding, len(choices))
		popup := ui_open_component(ctx)
		popup.type = .Panel
		popup.data = PanelData{popup = true}
		popup.layout = {dir = .Vertical, padding = ui_pad(ctx.theme.menu_gap)}
		popup.floating = true
		popup.float = {anchor = .OutsideBottom, flip = true, offset = {0, ctx.theme.menu_gap}}
		popup.blocks_input = true

		ui_push_id_string(ctx, label)
		for choice, i in choices {
			ui_push_id_index(ctx, i) // choice text may repeat
			item := ui_open_component(ctx)
			item.type = .DropDownItem
			item.id = ui_make_id(ctx, choice)
			item.layout.w = ui_fixed(item_w)
			item.layout.h = ui_fixed(ctx.theme.menu_item_height)
			item.data = DropDownItemData {
				owner_id = id,
				index = i,
				count = len(choices),
				text = choice,
				selected = i == selected,
				binding = binding,
			}
			ui_close_component(ctx)
			ui_pop_id(ctx)
		}
		ui_pop_id(ctx)
		ui_close_component(ctx)
	}
	ui_close_component(ctx)
}

// Choices come from desc.labels or the param's step_count
ui_drop_down_param :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := ui_param_desc(ctx, param_idx)
	if len(desc.labels) > 0 {
		ui_drop_down(ctx, desc.name, desc.labels, ParamBinding{param_idx}, loc = loc)
		return
	}
	count := int(desc.step_count) + 1
	choices := make([]string, count, allocator = ctx.plugin.host.frame_allocator)
	for i in 0 ..< count {
		buf := make([]byte, 40, allocator = ctx.plugin.host.frame_allocator)
		norm := f64(i) / f64(desc.step_count) if desc.step_count > 0 else 0
		choices[i] = b.param_format_value_with_unit(b.normalized_to_param(norm, desc), desc, buf)
	}
	ui_drop_down(ctx, desc.name, choices, ParamBinding{param_idx}, loc = loc)
}

ui_toggle :: proc(ctx: ^UIContext, label: string, binding: ToggleBinding, loc := #caller_location) {
	id := ui_make_id(ctx, label, loc)
	comp := ui_open_component(ctx)
	comp.type = .Toggle
	comp.layout.w = ui_fixed(ctx.theme.toggle_width)
	comp.layout.h = ui_fixed(ctx.theme.toggle_height)
	comp.id = id
	comp.data = ToggleData{binding = binding}
	ui_close_component(ctx)
}

ui_toggle_param_labeled :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := ui_param_desc(ctx, param_idx)
	ui_open_composite(ctx, {gap = 6})
	ui_toggle(ctx, desc.name, ParamBinding{param_idx}, loc = loc)
	ui_label(ctx, desc.name)
	ui_close_component(ctx)
}

ui_knob :: proc(ctx: ^UIContext, label: string, binding: ValueBinding, loc := #caller_location) {
	id := ui_make_id(ctx, label, loc)
	comp := ui_open_component(ctx)
	comp.type = .Knob
	comp.layout.w = ui_fixed(ctx.theme.knob_size)
	comp.layout.h = ui_fixed(ctx.theme.knob_size)
	comp.id = id
	comp.data = KnobData{binding}
	ui_close_component(ctx)
}

ui_knob_param_labeled :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) where intrinsics.type_is_enum(P) {
	param_idx := ParamIndex(param)
	desc := ui_param_desc(ctx, param_idx)
	ui_open_composite(ctx, {dir = .Vertical, gap = 4, align_x = .Center})
	ui_label(ctx, desc.name)
	ui_knob(ctx, desc.name, ParamBinding{param_idx}, loc = loc)
	ui_param_value_label(ctx, param_idx)
	ui_close_component(ctx)
}

// Returns the width of the widest possible formatted value string for a parameter.
// Used to pre-size value labels so they don't change width as the value changes.
ui_slider_param_max_value_width :: proc(ctx: ^UIContext, param_idx: ParamIndex) -> f32 {
	desc := ui_param_desc(ctx, param_idx)
	buf := make([]byte, 40, allocator = ctx.plugin.host.frame_allocator)
	max_width: f32 = 0

	if len(desc.labels) > 0 {
		for label in desc.labels {
			w := draw_measure_text(ctx.plugin.draw, label, ctx.theme.font_size).x
			max_width = math.max(max_width, w)
		}
	} else {
		str := b.param_format_value_with_unit(desc.min, desc, buf)
		max_width = math.max(max_width, draw_measure_text(ctx.plugin.draw, str, ctx.theme.font_size).x)
		str = b.param_format_value_with_unit(desc.max, desc, buf)
		max_width = math.max(max_width, draw_measure_text(ctx.plugin.draw, str, ctx.theme.font_size).x)
	}
	return max_width
}

@(private="file")
ui_param_value_label :: proc(ctx: ^UIContext, param_idx: ParamIndex, text_align: AlignX = .Center) {
	desc := ui_param_desc(ctx, param_idx)
	max_w := ui_slider_param_max_value_width(ctx, param_idx)
	buf := make([]byte, 40, allocator = ctx.plugin.host.frame_allocator)
	str := b.param_format_value_with_unit(ctx.plugin.host.params.values[param_idx], desc, buf)
	// widest value so layout doesn't shift
	w := math.max(max_w, draw_measure_text(ctx.plugin.draw, str, ctx.theme.font_size).x)
	ui_next_w(ctx, ui_fixed(w))
	ui_label(ctx, str, text_align = text_align)
}

@(private="file")
ui_param_get_normalized :: proc(ctx: ^UIContext, idx: ParamIndex) -> f32 {
	inst := ctx.plugin.host
	if inst == nil || inst.params == nil do return 0
	return f32(b.param_to_normalized(inst.params.values[idx], ui_param_desc(ctx, idx)))
}

@(private="file")
ui_param_set_normalized :: proc(ctx: ^UIContext, idx: ParamIndex, norm: f32) {
	inst := ctx.plugin.host
	if inst != nil && inst.params != nil {
		inst.params.values[idx] = b.normalized_to_param(f64(norm), ui_param_desc(ctx, idx))
	}
	if inst != nil && inst.host_api != nil && inst.host_api.param_edit_change != nil {
		inst.host_api.param_edit_change(inst.host_api.ctx, i32(idx), f64(norm))
	}
}

@(private="file")
ui_param_begin_edit :: proc(ctx: ^UIContext, idx: ParamIndex) {
	inst := ctx.plugin.host
	if inst != nil && inst.host_api != nil && inst.host_api.param_edit_start != nil {
		inst.host_api.param_edit_start(inst.host_api.ctx, i32(idx))
	}
}

@(private="file")
ui_param_end_edit :: proc(ctx: ^UIContext, idx: ParamIndex) {
	inst := ctx.plugin.host
	if inst != nil && inst.host_api != nil && inst.host_api.param_edit_end != nil {
		inst.host_api.param_edit_end(inst.host_api.ctx, i32(idx))
	}
}

@(private="file")
binding_get_norm :: proc(ctx: ^UIContext, binding: ValueBinding) -> f32 {
	switch v in binding {
	case FloatBinding: return clamp((v.val^ - v.min) / (v.max - v.min), 0, 1)
	case ParamBinding: return ui_param_get_normalized(ctx, v.param_idx)
	}
	return 0
}

@(private="file")
binding_set_norm :: proc(ctx: ^UIContext, binding: ValueBinding, norm: f32) {
	switch v in binding {
	case FloatBinding: v.val^ = v.min + norm * (v.max - v.min)
	case ParamBinding: ui_param_set_normalized(ctx, v.param_idx, norm)
	}
}

// List params quantize by step_count, float bindings by choice count
@(private="file")
binding_index_to_norm :: proc(ctx: ^UIContext, binding: ValueBinding, index: int, count: int) -> f32 {
	if pb, ok := binding.(ParamBinding); ok {
		desc := ui_param_desc(ctx, pb.param_idx)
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
		desc := ui_param_desc(ctx, pb.param_idx)
		if desc.step_count > 0 do return clamp(int(math.round(norm * f32(desc.step_count))), 0, count - 1)
		return 0
	}
	if count > 1 do return clamp(int(math.round(norm * f32(count - 1))), 0, count - 1)
	return 0
}

@(private="file")
binding_begin_edit :: proc(ctx: ^UIContext, binding: ValueBinding) {
	if pb, ok := binding.(ParamBinding); ok do ui_param_begin_edit(ctx, pb.param_idx)
}

@(private="file")
binding_end_edit :: proc(ctx: ^UIContext, binding: ValueBinding) {
	if pb, ok := binding.(ParamBinding); ok do ui_param_end_edit(ctx, pb.param_idx)
}

@(private="file")
binding_reset_to_default :: proc(ctx: ^UIContext, binding: ValueBinding) {
	if pb, ok := binding.(ParamBinding); ok {
		idx := pb.param_idx
		ui_param_begin_edit(ctx, idx)
		desc := ui_param_desc(ctx, idx)
		default_normalized := f32(b.param_to_normalized(desc.default_value, desc))
		ui_param_set_normalized(ctx, pb.param_idx, default_normalized)
		ui_param_end_edit(ctx, idx)
	}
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
		alloc := ctx.plugin.host.frame_allocator if (ctx.plugin != nil && ctx.plugin.host != nil) else context.temp_allocator
		next := new(UIComponentChunk, alloc)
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

ui_open_component :: proc(ctx: ^UIContext) -> ^Component {
	assert(ctx.override_count < UI_MAX_DEPTH)
	comp := ui_alloc_component(ctx)
	comp.theme = ctx.active_theme
	parent := ctx.current_component
	ui_add_child_component(parent, comp)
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
	ctx.current_component = comp.parent
}

ui_frame_begin :: proc(ctx: ^UIContext) {
	ctx.mouse = ctx.plugin.mouse
	ctx.plugin.mouse.pressed = {}
	ctx.plugin.mouse.released = {}
	ctx.plugin.mouse.double_clicked = {}
	ctx.plugin.mouse.scroll_delta = {}
	ctx.hovered_id = 0
	ctx.first_chunk.count = 0
	ctx.first_chunk.next = nil
	ctx.current_chunk = &ctx.first_chunk
	ctx.component_count = 0
	ctx.id_seed_count = 0
	ctx.override_count = 0
	ctx.theme_depth = 0
	ctx.active_theme = nil
	ctx.next = {}
	ctx.next_pending = false
	ctx.frame_counter += 1
	ctx.root = ui_alloc_component(ctx)
	size := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer)
	ui_set_root_size(ctx, f32(size.logical_width), f32(size.logical_height))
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
	ui_layout_components(ctx)
	ui_snap_components_to_pixels(ctx)
	ui_hover_components(ctx)
	ui_interact_components(ctx)
	ui_generate_draw_calls(ctx)
}

// Endpoint-round to physical pixels so siblings stay flush
ui_snap_components_to_pixels :: proc(ctx: ^UIContext) {
	s := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer).scale_factor
	it := ui_iterate_pre_order(ctx)
	for c in ui_next_pre_order(&it) {
		x0 := math.round(c.calc_bounds.x * s) / s
		y0 := math.round(c.calc_bounds.y * s) / s
		x1 := math.round((c.calc_bounds.x + c.calc_bounds.w) * s) / s
		y1 := math.round((c.calc_bounds.y + c.calc_bounds.h) * s) / s
		c.calc_bounds = {x0, y0, x1 - x0, y1 - y0}
	}
}

ui_hover_components :: proc(ctx: ^UIContext) {
	ctx.popup_blocks_mouse = false
	it := ui_iterate_draw_order(ctx)
	for c in ui_next_draw_order(&it) {
		if c == ctx.root do continue
		mouse_over := collide_vec2_rect(ctx.mouse.pos, c.calc_bounds)
		if c.blocks_input && mouse_over {
			ctx.hovered_id = 0
			ctx.popup_blocks_mouse = true
		}
		if c.id != 0 && mouse_over do ctx.hovered_id = c.id
	}
}

@(private="file")
comp_theme :: proc(ctx: ^UIContext, c: ^Component) -> ^UITheme {
	return c.theme if c.theme != nil else &ctx.theme
}

ui_interact_components :: proc(ctx: ^UIContext) {
	prev_open_popup := ctx.open_popup_id
	prev_clicked := ctx.last_clicked_id
	it := ui_iterate_draw_order(ctx)
	for c in ui_next_draw_order(&it) {
		if c == ctx.root do continue
		theme := comp_theme(ctx, c)
		switch c.type {
			case .Panel, .Label: break
			case .Canvas: break // TODO: Canvas interact callback?
			case .Button: {
				if c.id == ctx.active_id {
					if .Left not_in ctx.mouse.down {
						if ctx.hovered_id == c.id do ctx.last_clicked_id = c.id
						ctx.active_id = 0
					}
				} else if c.id == ctx.hovered_id && .Left in ctx.mouse.pressed {
					ctx.active_id = c.id
				}
			}
			case .Slider: {
				d := c.data.(SliderData) or_continue
				if c.id == ctx.active_id {
					thumb_r := theme.slider_width / 2
					if d.orientation == .Vertical {
						track_range := c.calc_bounds.h - theme.slider_width
						if track_range > 0 {
							mouse_p := clamp(ctx.mouse.pos.y, c.calc_bounds.y + thumb_r, c.calc_bounds.y + c.calc_bounds.h - thumb_r)
							norm := clamp(1.0 - (mouse_p - c.calc_bounds.y - thumb_r) / track_range, 0, 1)
							binding_set_norm(ctx, d.binding, norm)
						}
					} else {
						track_range := c.calc_bounds.w - theme.slider_width
						if track_range > 0 {
							mouse_p := clamp(ctx.mouse.pos.x, c.calc_bounds.x + thumb_r, c.calc_bounds.x + c.calc_bounds.w - thumb_r)
							norm := clamp((mouse_p - c.calc_bounds.x - thumb_r) / track_range, 0, 1)
							binding_set_norm(ctx, d.binding, norm)
						}
					}
					if .Left not_in ctx.mouse.down {
						binding_end_edit(ctx, d.binding)
						ctx.active_id = 0
					}
				} else if c.id == ctx.hovered_id && .Left in ctx.mouse.double_clicked {
					// Reset param to default on double click
					binding_reset_to_default(ctx, d.binding)
				} else if c.id == ctx.hovered_id && .Left in ctx.mouse.pressed {
					ctx.active_id = c.id
					binding_begin_edit(ctx, d.binding)
				}
			}
			case .Knob: {
				d := c.data.(KnobData) or_continue
				if c.id == ctx.active_id {
					norm := clamp(ctx.drag_anchor_norm + (ctx.drag_anchor_mouse_y - ctx.mouse.pos.y) / theme.knob_drag_pixels, 0, 1)
					binding_set_norm(ctx, d.binding, norm)
					if .Left not_in ctx.mouse.down {
						binding_end_edit(ctx, d.binding)
						ctx.active_id = 0
					}
				} else if c.id == ctx.hovered_id && .Left in ctx.mouse.double_clicked {
					// Reset param to default on double click
					binding_reset_to_default(ctx, d.binding)
				} else if c.id == ctx.hovered_id && .Left in ctx.mouse.pressed {
					ctx.active_id = c.id
					ctx.drag_anchor_mouse_y = ctx.mouse.pos.y
					ctx.drag_anchor_norm = binding_get_norm(ctx, d.binding)
					binding_begin_edit(ctx, d.binding)
				}
			}
			case .Toggle: {
				d := c.data.(ToggleData) or_continue
				// Click = press + release while hovered
				if c.id == ctx.active_id {
					if .Left not_in ctx.mouse.down {
						if c.id == ctx.hovered_id {
							switch v in d.binding {
							case ToggleBoolBinding:
								v.val^ = !v.val^
							case ParamBinding:
								cur := ui_param_get_normalized(ctx, v.param_idx)
								new := f32(0) if cur >= 0.5 else f32(1)
								ui_param_begin_edit(ctx, v.param_idx)
								ui_param_set_normalized(ctx, v.param_idx, new)
								ui_param_end_edit(ctx, v.param_idx)
							}
						}
						ctx.active_id = 0
					}
				} else if c.id == ctx.hovered_id && .Left in ctx.mouse.pressed {
					ctx.active_id = c.id
				}
			}
			case .DropDown: {
				if c.id == ctx.hovered_id && .Left in ctx.mouse.pressed {
					if ctx.open_popup_id == c.id {
						ctx.open_popup_id = 0
					} else {
						ctx.open_popup_id = c.id
						ctx.open_popup_frame = ctx.frame_counter
					}
				}
			}
			case .DropDownItem: {
				d := c.data.(DropDownItemData) or_continue
				if c.id == ctx.hovered_id && .Left in ctx.mouse.released {
					binding_begin_edit(ctx, d.binding)
					binding_set_norm(ctx, d.binding, binding_index_to_norm(ctx, d.binding, d.index, d.count))
					binding_end_edit(ctx, d.binding)
					ctx.open_popup_id = 0
				}
			}
		}
	}

	if ctx.open_popup_id != 0 && .Left in ctx.mouse.pressed &&
	   !ctx.popup_blocks_mouse && ctx.open_popup_frame != ctx.frame_counter {
		ctx.open_popup_id = 0
	}

	if ctx.open_popup_id != prev_open_popup || ctx.last_clicked_id != prev_clicked {
		ctx.needs_redraw = true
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

@(private="file")
ui_content_size :: proc(c: ^Component, horiz: bool) -> f32 {
	along := (c.layout.dir == .Horizontal) == horiz
	size: f32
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
	lo, hi := axis_padding(c, horiz)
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
		case .Fit, .Grow: size = clamp_sizing(ui_content_size(c, horiz), s)
		case .Percent: size = s.min
		}
		axis_size(c, horiz)^ = size
	}
}

@(private="file")
ui_size_grow_pass :: proc(ctx: ^UIContext, horiz: bool) {
	it := ui_iterate_pre_order(ctx)
	for comp in ui_next_pre_order(&it) {
		ui_size_children_on_axis(comp, horiz)
	}
}

@(private="file")
ui_size_children_on_axis :: proc(comp: ^Component, horiz: bool) {
	along := (comp.layout.dir == .Horizontal) == horiz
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
	horiz := c.layout.dir == .Horizontal
	free := axis_size(c, horiz)^ - ui_content_size(c, horiz)
	if free <= 0 do return
	if horiz {
		c.cursor.x += free * align_factor(int(c.layout.align_x))
	} else {
		c.cursor.y += free * align_factor(int(c.layout.align_y))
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
		} else if parent.layout.dir == .Horizontal {
			align := c.align_self_y.? or_else parent.layout.align_y
			c.calc_bounds.x = parent.cursor.x
			c.calc_bounds.y = pb.y + pad.top + (content_h - c.calc_bounds.h) * align_factor(int(align))
			parent.cursor.x += c.calc_bounds.w + parent.layout.gap
		} else {
			align := c.align_self_x.? or_else parent.layout.align_x
			c.calc_bounds.y = parent.cursor.y
			c.calc_bounds.x = pb.x + pad.left + (content_w - c.calc_bounds.w) * align_factor(int(align))
			parent.cursor.y += c.calc_bounds.h + parent.layout.gap
		}

		ui_start_cursor(c)
	}
}

ui_generate_draw_calls :: proc(ctx: ^UIContext) {
	it := ui_iterate_draw_order(ctx)

	for c in ui_next_draw_order(&it) {
		if c == ctx.root do continue // Skip root node
		theme := comp_theme(ctx, c)
		switch c.type {
			case .Panel: {
				d := c.data.(PanelData) or_continue
				if !d.background && !d.popup do continue
				draw_rect(ctx.plugin.draw, c.calc_bounds, {
					fill = theme.popup_bg_color if d.popup else theme.panel_bg_color,
					border = theme.popup_border_color if d.popup else theme.panel_border_color,
					border_width = theme.border_width if d.popup else theme.panel_border_width,
				}, theme.corner_radius)
			}
			case .Label: {
				d := c.data.(LabelData) or_continue
				text_size := draw_measure_text(ctx.plugin.draw, d.text, d.size)
				text_x := c.calc_bounds.x
				switch d.text_align {
				case .Left:
				case .Center: text_x = c.calc_bounds.x + (c.calc_bounds.w - text_size.x) * 0.5
				case .Right:  text_x = c.calc_bounds.x + c.calc_bounds.w - text_size.x
				}
				draw_text(ctx.plugin.draw, d.text, {text_x, c.calc_bounds.y}, theme.text_color, d.size)
			}
			case .Button: {
				d := c.data.(ButtonData) or_continue
				hover_t := ui_animate(ctx, c.id, f32(1) if c.id == ctx.hovered_id else f32(0))
				bg_color := color_u8_lerp(theme.button_color, theme.button_hover_color, hover_t)
				if c.id == ctx.active_id do bg_color = theme.button_active_color
				draw_rect(ctx.plugin.draw, c.calc_bounds, {
					fill = bg_color,
					border = theme.border_color,
					border_width = theme.border_width,
				}, theme.corner_radius)
				text_size := draw_measure_text(ctx.plugin.draw, d.label, theme.font_size)
				draw_text(ctx.plugin.draw, d.label, {
					c.calc_bounds.x + (c.calc_bounds.w - text_size.x) * 0.5,
					c.calc_bounds.y + (c.calc_bounds.h - text_size.y) * 0.5,
				}, theme.text_color, theme.font_size)
			}
			case .Slider: {
				bounds := c.calc_bounds
				d := c.data.(SliderData) or_continue
				thumb_r := theme.slider_width / 2

				norm := binding_get_norm(ctx, d.binding)

				hover_t := ui_animate(ctx, c.id, f32(1) if c.id == ctx.hovered_id else f32(0))
				thumb_color := color_u8_lerp(theme.slider_color, theme.slider_hover_color, hover_t)
				if c.id == ctx.active_id do thumb_color = theme.slider_active_color

				if d.orientation == .Vertical {
					track_range := bounds.h - theme.slider_width
					slider_y := norm * track_range

					// Rail background
					draw_rect(ctx.plugin.draw, {
						bounds.x + (bounds.w / 2) - (theme.slider_rail_width / 2),
						bounds.y + thumb_r,
						theme.slider_rail_width,
						track_range,
					}, {
						fill = theme.slider_track_color,
						border = theme.border_color,
						border_width = theme.slider_rail_border_width,
					}, theme.slider_rail_width / 2)
					// Filled portion
					draw_rect(ctx.plugin.draw, {
						bounds.x + (bounds.w / 2) - (theme.slider_rail_width / 2),
						bounds.y + thumb_r + (track_range - slider_y),
						theme.slider_rail_width,
						slider_y,
					}, {fill = theme.slider_color}, theme.slider_rail_width / 2)
					// Thumb circle
					draw_rect(ctx.plugin.draw, {
						bounds.x + (bounds.w / 2) - (theme.slider_width / 2),
						bounds.y + (track_range - slider_y),
						theme.slider_width,
						theme.slider_width,
					}, {
						fill = thumb_color,
						border = theme.slider_active_color,
						border_width = theme.slider_thumb_border_width,
					}, theme.slider_width / 2)
				} else {
					track_range := bounds.w - theme.slider_width
					slider_x := norm * track_range

					// Rail background
					draw_rect(ctx.plugin.draw, {
						bounds.x + thumb_r,
						bounds.y + (bounds.h / 2) - (theme.slider_rail_width / 2),
						track_range,
						theme.slider_rail_width,
					}, {
						fill = theme.slider_track_color,
						border = theme.border_color,
						border_width = theme.slider_rail_border_width,
					}, theme.slider_rail_width / 2)
					// Filled portion
					draw_rect(ctx.plugin.draw, {
						bounds.x + thumb_r,
						bounds.y + (bounds.h / 2) - (theme.slider_rail_width / 2),
						slider_x,
						theme.slider_rail_width,
					}, {fill = theme.slider_color}, theme.slider_rail_width / 2)
					// Thumb circle
					draw_rect(ctx.plugin.draw, {
						bounds.x + slider_x,
						bounds.y + (bounds.h / 2) - (theme.slider_width / 2),
						theme.slider_width,
						theme.slider_width,
					}, {
						fill = thumb_color,
						border = theme.slider_active_color,
						border_width = theme.slider_thumb_border_width,
					}, theme.slider_width / 2)
				}
			}
			case .Toggle: {
				bounds := c.calc_bounds
				d := c.data.(ToggleData) or_continue

				on: bool
				switch v in d.binding {
				case ToggleBoolBinding:
					on = v.val^
				case ParamBinding:
					on = ui_param_get_normalized(ctx, v.param_idx) >= 0.5
				}

				t := ui_animate(ctx, c.id, f32(1) if on else f32(0), 18)
				bg_color := color_u8_lerp(theme.toggle_off_color, theme.toggle_on_color, t)
				pill_rad := bounds.h / 2
				// Pill background
				draw_rect(ctx.plugin.draw, bounds, {fill = bg_color}, pill_rad)
				// Thumb circle
				margin := theme.toggle_thumb_margin
				thumb_r := pill_rad - margin
				thumb_x := bounds.x + margin + thumb_r + (bounds.w - bounds.h) * t
				thumb_y := bounds.y + pill_rad
				draw_circle(ctx.plugin.draw, {thumb_x, thumb_y}, thumb_r, {fill = theme.toggle_thumb_color})
			}
			case .Knob: {
				bounds := c.calc_bounds
				d := c.data.(KnobData) or_continue

				norm := binding_get_norm(ctx, d.binding)

				hover_t := ui_animate(ctx, c.id, f32(1) if c.id == ctx.hovered_id else f32(0))
				arc_color := color_u8_lerp(theme.slider_color, theme.slider_hover_color, hover_t)
				if c.id == ctx.active_id do arc_color = theme.slider_active_color

				center := Vec2f{bounds.x + bounds.w * 0.5, bounds.y + bounds.h * 0.5}
				radius := math.min(bounds.w, bounds.h) * 0.5 - theme.knob_arc_thickness

				// Track arc (full sweep)
				draw_arc(ctx.plugin.draw, center, radius,
					theme.knob_start_angle, theme.knob_start_angle + theme.knob_sweep_angle,
					theme.knob_track_thickness, {fill = theme.slider_track_color})

				end_fill := theme.knob_start_angle + norm * theme.knob_sweep_angle
				if norm > 0.001 {
					draw_arc(ctx.plugin.draw, center, radius,
						theme.knob_start_angle, end_fill,
						theme.knob_arc_thickness, {fill = arc_color})
				}

				// Indicator line + end-cap dot at the current angle
				dir := Vec2f{math.cos(end_fill), math.sin(end_fill)}
				inner := Vec2f{center.x + dir.x * theme.knob_indicator_inset, center.y + dir.y * theme.knob_indicator_inset}
				outer := Vec2f{center.x + dir.x * (radius - theme.knob_arc_thickness - 4), center.y + dir.y * (radius - theme.knob_arc_thickness - 4)}
				draw_line(ctx.plugin.draw, inner, outer, theme.knob_track_thickness, {fill = arc_color})
			}
			case .Canvas: {
				d := c.data.(CanvasData) or_continue
				cb := c.calc_bounds
				draw_push_scissor(ctx.plugin.draw, cb)
				if d.draw_proc != nil do d.draw_proc(ctx, c, d.data)
				draw_pop_scissor(ctx.plugin.draw)
			}
			case .DropDown: {
				bounds := c.calc_bounds
				d := c.data.(DropDownData) or_continue

				hover_t := ui_animate(ctx, c.id, f32(1) if c.id == ctx.hovered_id else f32(0))
				bg_color := color_u8_lerp(theme.button_color, theme.button_hover_color, hover_t)
				if ctx.open_popup_id == c.id do bg_color = theme.button_active_color

				draw_rect(ctx.plugin.draw, bounds, {
					fill = bg_color,
					border = theme.border_color,
					border_width = theme.border_width,
				}, theme.corner_radius)

				idx := binding_norm_to_index(ctx, d.binding, len(d.choices))
				if len(d.choices) > 0 {
					text := d.choices[clamp(idx, 0, len(d.choices) - 1)]
					text_size := draw_measure_text(ctx.plugin.draw, text, theme.font_size)
					draw_text(ctx.plugin.draw, text, {
						bounds.x + theme.padding,
						bounds.y + (bounds.h - text_size.y) * 0.5,
					}, theme.text_color, theme.font_size)
				}

				cs := theme.chevron_size
				cx := bounds.x + bounds.w - theme.padding - cs * 0.5
				cy := bounds.y + bounds.h * 0.5
				flip := f32(-1) if ctx.open_popup_id == c.id else f32(1)
				left := Vec2f{cx - cs * 0.5, cy - cs * 0.25 * flip}
				mid := Vec2f{cx, cy + cs * 0.25 * flip}
				right := Vec2f{cx + cs * 0.5, cy - cs * 0.25 * flip}
				draw_line(ctx.plugin.draw, left, mid, 1.5, {fill = theme.text_color})
				draw_line(ctx.plugin.draw, mid, right, 1.5, {fill = theme.text_color})
			}
			case .DropDownItem: {
				bounds := c.calc_bounds
				d := c.data.(DropDownItemData) or_continue

				if c.id == ctx.hovered_id {
					draw_rect(ctx.plugin.draw, bounds, {fill = theme.menu_item_hover_color}, theme.corner_radius * 0.5)
				}

				text_size := draw_measure_text(ctx.plugin.draw, d.text, theme.font_size)
				text_y := bounds.y + (bounds.h - text_size.y) * 0.5
				draw_text(ctx.plugin.draw, d.text, {bounds.x + theme.padding * 1.5, text_y}, theme.text_color, theme.font_size)

				if d.selected {
					r := theme.font_size * 0.15
					draw_circle(ctx.plugin.draw, {bounds.x + theme.padding * 0.75, bounds.y + bounds.h * 0.5}, r, {fill = theme.text_color})
				}
			}
		}
	}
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

@(test)
test_theme_scope_restores_theme :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	inner: ^Component
	if ui_theme_scope(&ctx, THEME_JQ) {
		testing.expect_value(t, ctx.theme.bg_color, THEME_JQ.bg_color)
		inner = test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	}
	outer := test_leaf(&ctx, ui_fixed(10), ui_fixed(10))
	testing.expect_value(t, ctx.theme.bg_color, DEFAULT_THEME.bg_color)
	testing.expect(t, inner.theme != nil && inner.theme.bg_color == THEME_JQ.bg_color, "scoped component retains pushed theme for draw")
	testing.expect(t, outer.theme == nil, "outer component uses ctx.theme")
}
