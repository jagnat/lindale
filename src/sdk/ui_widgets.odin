package sdk

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import b "../bridge"

// for Theme.toggle
TOGGLE_CHECKBOX :: Painter{paint = paint_toggle_checkbox, size = {18, 18}}
TOGGLE_LED :: Painter{paint = paint_toggle_led, size = {16, 16}}
TOGGLE_POWER :: Painter{paint = paint_toggle_power, size = {30, 30}}

_SEGMENT_INSET :: 2
_DEFAULT_KNOB_SIZE :: Vec2f{64, 64}
_SCROLL_MIN_THUMB :: 24
_METER_HOLD :: 1.5 // seconds
_METER_FALL_DB :: 24 // per second

BINDING_DATA_SIZE :: 64

// data pointers must outlive any open edit (begin/end or momentary hold)
Binding :: struct #align(16) {
	data: [BINDING_DATA_SIZE]u8,
	get: proc(b: ^Binding) -> f32, // normalized 0..1
	set: proc(b: ^Binding, norm: f32),
	begin, end: proc(b: ^Binding),
	format: proc(b: ^Binding, norm: f32, buf: []u8) -> string,
	parse: proc(b: ^Binding, text: string) -> (norm: f32, ok: bool),
	param: Maybe(ParamIndex),
	labels: []string,
	steps: int, // 0 = continuous
	default_value: f32, // normalized 0..1
	bipolar: bool,
	read_only: bool,
}

bind_data :: proc(b: ^Binding, $T: typeid) -> ^T {
	#assert(size_of(T) <= BINDING_DATA_SIZE)
	#assert(align_of(T) <= 16)
	return (^T)(&b.data[0])
}

BindF32Data :: struct {
	val: ^f32,
	min, max: f32,
	curve: ParamCurve,
	skew: f32,
	format: string,
}

BindIntData :: struct {
	val: ^int,
	min, max: int,
}

BindBoolData :: struct {
	val: ^bool,
}

BindParamData :: struct {
	plug: ^PluginController,
	idx: ParamIndex,
}

BindZoomData :: struct {
	plug: ^PluginController,
	levels: []f32,
}

_curve_to_norm :: proc(v, min_v, max_v: f32, curve: ParamCurve, skew: f32) -> f32 {
	if max_v <= min_v do return 0
	switch curve {
	case .Auto, .Linear:
		return clamp((v - min_v) / (max_v - min_v), 0, 1)
	case .Log:
		if min_v <= 0 do return clamp((v - min_v) / (max_v - min_v), 0, 1)
		return clamp(math.ln(clamp(v, min_v, max_v) / min_v) / math.ln(max_v / min_v), 0, 1)
	case .Skew:
		t := clamp((v - min_v) / (max_v - min_v), 0, 1)
		if skew <= 0 do return t
		return math.pow(t, skew)
	}
	return 0
}

_curve_from_norm :: proc(norm, min_v, max_v: f32, curve: ParamCurve, skew: f32) -> f32 {
	n := clamp(norm, 0, 1)
	if max_v <= min_v do return min_v
	switch curve {
	case .Auto, .Linear:
		return min_v + n * (max_v - min_v)
	case .Log:
		if min_v <= 0 do return min_v + n * (max_v - min_v)
		return min_v * math.pow(max_v / min_v, n)
	case .Skew:
		if skew <= 0 do return min_v + n * (max_v - min_v)
		return min_v + math.pow(n, 1 / skew) * (max_v - min_v)
	}
	return min_v
}

_parse_leading_f32 :: proc(text: string) -> (f32, bool) {
	s := strings.trim_space(text)
	if len(s) == 0 do return 0, false
	end := 0
	for end < len(s) {
		ch := s[end]
		if (ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == '+' || ch == 'e' || ch == 'E' {
			end += 1
		} else {
			break
		}
	}
	if end == 0 do return 0, false
	return strconv.parse_f32(s[:end])
}

bind_f32 :: proc(v: ^f32, min, max: f32, default_value: f32 = 0, curve := ParamCurve.Linear, skew: f32 = 1, format := "%.2f") -> Binding {
	out := Binding{
		get = proc(bind: ^Binding) -> f32 {
			d := bind_data(bind, BindF32Data)
			return _curve_to_norm(d.val^, d.min, d.max, d.curve, d.skew)
		},
		set = proc(bind: ^Binding, norm: f32) {
			if bind.read_only do return
			d := bind_data(bind, BindF32Data)
			d.val^ = _curve_from_norm(norm, d.min, d.max, d.curve, d.skew)
		},
		format = proc(bind: ^Binding, norm: f32, buf: []u8) -> string {
			d := bind_data(bind, BindF32Data)
			return fmt.bprintf(buf, d.format, _curve_from_norm(norm, d.min, d.max, d.curve, d.skew))
		},
		parse = proc(bind: ^Binding, text: string) -> (f32, bool) {
			d := bind_data(bind, BindF32Data)
			val, ok := _parse_leading_f32(text)
			if !ok do return 0, false
			return _curve_to_norm(val, d.min, d.max, d.curve, d.skew), true
		},
		default_value = _curve_to_norm(default_value, min, max, curve, skew),
		bipolar = min < 0 && max > 0,
	}
	bind_data(&out, BindF32Data)^ = {val = v, min = min, max = max, curve = curve, skew = skew, format = format}
	return out
}

bind_int :: proc(v: ^int, min, max: int, default_value: int = 0, labels: []string = nil) -> Binding {
	span := max - min if max > min else 0
	out := Binding{
		get = proc(bind: ^Binding) -> f32 {
			d := bind_data(bind, BindIntData)
			if d.max <= d.min do return 0
			return clamp(f32(d.val^ - d.min) / f32(d.max - d.min), 0, 1)
		},
		set = proc(bind: ^Binding, norm: f32) {
			if bind.read_only do return
			d := bind_data(bind, BindIntData)
			if d.max <= d.min {
				d.val^ = d.min
				return
			}
			d.val^ = clamp(d.min + int(math.round(clamp(norm, 0, 1) * f32(d.max - d.min))), d.min, d.max)
		},
		format = proc(bind: ^Binding, norm: f32, buf: []u8) -> string {
			d := bind_data(bind, BindIntData)
			idx := int(math.round(clamp(norm, 0, 1) * f32(d.max - d.min))) if d.max > d.min else 0
			if idx >= 0 && idx < len(bind.labels) do return bind.labels[idx]
			return fmt.bprintf(buf, "%d", d.min + idx)
		},
		parse = proc(bind: ^Binding, text: string) -> (f32, bool) {
			d := bind_data(bind, BindIntData)
			s := strings.trim_space(text)
			for label, i in bind.labels {
				if strings.equal_fold(s, label) {
					return f32(i) / f32(d.max - d.min) if d.max > d.min else 0, true
				}
			}
			val, ok := strconv.parse_int(s)
			if !ok do return 0, false
			if d.max <= d.min do return 0, true
			return clamp(f32(val - d.min) / f32(d.max - d.min), 0, 1), true
		},
		labels = labels,
		steps = span,
		default_value = clamp(f32(default_value - min) / f32(span), 0, 1) if span > 0 else 0,
		bipolar = min < 0 && max > 0,
	}
	bind_data(&out, BindIntData)^ = {val = v, min = min, max = max}
	return out
}

bind_choice :: proc(v: ^int, labels: []string, default_value: int = 0) -> Binding {
	return bind_int(v, 0, max(len(labels) - 1, 0), default_value, labels)
}

bind_bool :: proc(v: ^bool, default_value := false) -> Binding {
	out := Binding{
		get = proc(bind: ^Binding) -> f32 {
			return 1 if bind_data(bind, BindBoolData).val^ else 0
		},
		set = proc(bind: ^Binding, norm: f32) {
			if bind.read_only do return
			bind_data(bind, BindBoolData).val^ = norm >= 0.5
		},
		format = proc(bind: ^Binding, norm: f32, buf: []u8) -> string {
			return "On" if norm >= 0.5 else "Off"
		},
		parse = proc(bind: ^Binding, text: string) -> (f32, bool) {
			s := strings.trim_space(text)
			if strings.equal_fold(s, "on") || strings.equal_fold(s, "true") || s == "1" || strings.equal_fold(s, "yes") do return 1, true
			if strings.equal_fold(s, "off") || strings.equal_fold(s, "false") || s == "0" || strings.equal_fold(s, "no") do return 0, true
			return 0, false
		},
		steps = 1,
		default_value = 1 if default_value else 0,
	}
	bind_data(&out, BindBoolData)^ = {val = v}
	return out
}

bind_enum :: proc(v: ^$E, labels: []string = nil, default_value := E(0)) -> Binding where intrinsics.type_is_enum(E) {
	EnumData :: struct { val: ^E }
	lo :: int(min(E))
	hi :: int(max(E))
	span :: max(hi - lo, 0)
	out := Binding{
		get = proc(bind: ^Binding) -> f32 {
			when span == 0 {
				return 0
			} else {
				return clamp(f32(int(bind_data(bind, EnumData).val^) - lo) / f32(span), 0, 1)
			}
		},
		set = proc(bind: ^Binding, norm: f32) {
			if bind.read_only do return
			when span == 0 {
				bind_data(bind, EnumData).val^ = E(lo)
			} else {
				bind_data(bind, EnumData).val^ = E(clamp(lo + int(math.round(clamp(norm, 0, 1) * f32(span))), lo, hi))
			}
		},
		format = proc(bind: ^Binding, norm: f32, buf: []u8) -> string {
			idx := int(math.round(clamp(norm, 0, 1) * f32(span))) if span > 0 else 0
			if idx >= 0 && idx < len(bind.labels) do return bind.labels[idx]
			return fmt.bprintf(buf, "%v", E(lo + idx))
		},
		parse = proc(bind: ^Binding, text: string) -> (f32, bool) {
			s := strings.trim_space(text)
			for label, i in bind.labels {
				if strings.equal_fold(s, label) {
					return f32(i) / f32(span) if span > 0 else 0, true
				}
			}
			tmp: [64]u8
			for e in E {
				name := fmt.bprintf(tmp[:], "%v", e)
				if strings.equal_fold(s, name) {
					return f32(int(e) - lo) / f32(span) if span > 0 else 0, true
				}
			}
			return 0, false
		},
		labels = labels,
		steps = span,
		default_value = clamp(f32(int(default_value) - lo) / f32(span), 0, 1) if span > 0 else 0,
	}
	bind_data(&out, EnumData)^ = {val = v}
	return out
}

bind_zoom :: proc(plug: ^PluginController) -> Binding {
	nearest_index :: proc(levels: []f32, target: f32) -> int {
		best := 0
		for zl, i in levels {
			if abs(zl - target) < abs(levels[best] - target) do best = i
		}
		return best
	}
	index_to_norm :: proc(i, count: int) -> f32 {
		return f32(i) / f32(count - 1) if count > 1 else 0
	}
	norm_to_index :: proc(norm: f32, count: int) -> int {
		if count <= 1 do return 0
		return clamp(int(math.round(clamp(norm, 0, 1) * f32(count - 1))), 0, count - 1)
	}

	levels := view_zoom_levels(plug)
	alloc := plug.host.frame_allocator if (plug != nil && plug.host != nil) else context.temp_allocator
	labels := make([]string, len(levels), alloc)
	for zl, i in levels {
		labels[i] = fmt.aprintf("%d%%", int(math.round(zl * 100)), allocator = alloc)
	}
	out := Binding{
		get = proc(bind: ^Binding) -> f32 {
			d := bind_data(bind, BindZoomData)
			return index_to_norm(nearest_index(d.levels, view_zoom(d.plug)), len(d.levels))
		},
		set = proc(bind: ^Binding, norm: f32) {
			if bind.read_only do return
			d := bind_data(bind, BindZoomData)
			if len(d.levels) == 0 do return
			view_set_zoom(d.plug, d.levels[norm_to_index(norm, len(d.levels))])
		},
		format = proc(bind: ^Binding, norm: f32, buf: []u8) -> string {
			if len(bind.labels) == 0 do return ""
			return bind.labels[norm_to_index(norm, len(bind.labels))]
		},
		parse = proc(bind: ^Binding, text: string) -> (f32, bool) {
			d := bind_data(bind, BindZoomData)
			if len(d.levels) == 0 do return 0, false
			s := strings.trim_space(text)
			for label, i in bind.labels {
				if strings.equal_fold(s, label) do return index_to_norm(i, len(d.levels)), true
			}
			val, ok := _parse_leading_f32(s)
			if !ok do return 0, false
			if val > 10 do val /= 100
			return index_to_norm(nearest_index(d.levels, val), len(d.levels)), true
		},
		labels = labels,
		steps = max(len(levels) - 1, 0),
		default_value = index_to_norm(nearest_index(levels, 1), len(levels)),
	}
	bind_data(&out, BindZoomData)^ = {plug = plug, levels = levels}
	return out
}

bind_param :: proc(plug: ^PluginController, param: $P) -> Binding where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	desc := param_desc(plug, idx)
	out := Binding{
		get = proc(bind: ^Binding) -> f32 {
			d := bind_data(bind, BindParamData)
			return f32(param_get_normalized(d.plug, d.idx))
		},
		set = proc(bind: ^Binding, norm: f32) {
			if bind.read_only do return
			d := bind_data(bind, BindParamData)
			param_set_normalized(d.plug, d.idx, f64(clamp(norm, 0, 1)))
		},
		begin = proc(bind: ^Binding) {
			d := bind_data(bind, BindParamData)
			param_begin_edit(d.plug, d.idx)
		},
		end = proc(bind: ^Binding) {
			d := bind_data(bind, BindParamData)
			param_end_edit(d.plug, d.idx)
		},
		format = proc(bind: ^Binding, norm: f32, buf: []u8) -> string {
			d := bind_data(bind, BindParamData)
			desc := param_desc(d.plug, d.idx)
			return b.param_format_value_with_unit(b.normalized_to_param(f64(clamp(norm, 0, 1)), desc), desc, buf)
		},
		parse = proc(bind: ^Binding, text: string) -> (f32, bool) {
			d := bind_data(bind, BindParamData)
			desc := param_desc(d.plug, d.idx)
			val, ok := b.param_parse_value(text, desc)
			if !ok do return 0, false
			return f32(b.param_to_normalized(val, desc)), true
		},
		param = idx,
		labels = desc.labels,
		steps = int(desc.step_count),
		default_value = f32(b.param_to_normalized(desc.default_value, desc)),
		bipolar = desc.min < 0 && desc.max > 0,
		read_only = .ReadOnly in desc.flags,
	}
	bind_data(&out, BindParamData)^ = {plug = plug, idx = idx}
	return out
}

// p points into the component's theme
ui_set_painter :: proc(c: ^Component, p: ^Painter, builtin: PaintProc) {
	c.paint = p.paint if p.paint != nil else builtin
	c.paint_args.painter = p
}

// ui_set_next_* targets the next opened component, for composites the outer panel

ui_set_next_w :: proc(ctx: ^UIContext, sizing: AxisSizing) {
	ctx.next.w = sizing
	ctx.next_pending = true
}

ui_set_next_h :: proc(ctx: ^UIContext, sizing: AxisSizing) {
	ctx.next.h = sizing
	ctx.next_pending = true
}

ui_set_next_size :: proc(ctx: ^UIContext, w, h: AxisSizing) {
	ctx.next.w = w
	ctx.next.h = h
	ctx.next_pending = true
}

// cross axis only
ui_set_next_align_x :: proc(ctx: ^UIContext, align: AlignX) {
	ctx.next.align_x = align
	ctx.next_pending = true
}

ui_set_next_align_y :: proc(ctx: ^UIContext, align: AlignY) {
	ctx.next.align_y = align
	ctx.next_pending = true
}

ui_set_next_span :: proc(ctx: ^UIContext, cols: int) {
	ctx.next.span = cols
	ctx.next_pending = true
}

ui_set_next_rect :: proc(ctx: ^UIContext, rect: RectF32) {
	ctx.next.rect = rect
	ctx.next_pending = true
}

ui_set_next_float :: proc(ctx: ^UIContext, placement: FloatPlacement) {
	ctx.next.float = placement
	ctx.next_pending = true
}

ui_set_next_paint_user_ptr :: proc(ctx: ^UIContext, user: rawptr) {
	ctx.next.paint_user = user
	ctx.next_pending = true
}

// Copies col_sizes and row_sizes, since literals there may not live until layout at frame end
ui_set_layout :: proc(ctx: ^UIContext, c: ^Component, layout: Layout) {
	l := layout
	if l.dir == .Auto do l.dir = .Horizontal
	l.col_sizes = nil
	if len(layout.col_sizes) > 0 {
		l.col_sizes = make([]AxisSizing, len(layout.col_sizes), ui_frame_allocator(ctx))
		copy(l.col_sizes, layout.col_sizes)
	}
	l.row_sizes = nil
	if len(layout.row_sizes) > 0 {
		l.row_sizes = make([]AxisSizing, len(layout.row_sizes), ui_frame_allocator(ctx))
		copy(l.row_sizes, layout.row_sizes)
	}
	c.layout = l
}

// invisible
@(deferred_in = _ui_container_close)
ui_container :: proc(ctx: ^UIContext, layout: Layout = {}, loc := #caller_location) -> bool {
	comp := ui_open_component(ctx, loc)
	ui_set_layout(ctx, comp, layout)
	return true
}
_ui_container_close :: proc(ctx: ^UIContext, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
}

// draws the theme panel background
@(deferred_in = _ui_panel_close)
ui_panel :: proc(ctx: ^UIContext, layout: Layout = {}, loc := #caller_location) -> bool {
	comp := ui_open_component(ctx, loc)
	ui_set_layout(ctx, comp, layout)
	ui_set_painter(comp, &ui_theme(ctx).panel, paint_panel)
	return true
}
_ui_panel_close :: proc(ctx: ^UIContext, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
}

// spacers run along the parent main axis
ui_spacer_grow :: proc(ctx: ^UIContext, loc := #caller_location) {
	_ui_spacer_on_main_axis(ctx, ui_grow(), loc)
}

ui_spacer_fixed :: proc(ctx: ^UIContext, pixels: f32, loc := #caller_location) {
	_ui_spacer_on_main_axis(ctx, ui_fixed(pixels), loc)
}

ui_spacer :: proc {ui_spacer_grow, ui_spacer_fixed}

_ui_spacer_on_main_axis :: proc(ctx: ^UIContext, sizing: AxisSizing, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	switch comp.parent.layout.dir {
	case .Horizontal, .Auto: comp.layout.w = sizing
	case .Vertical: comp.layout.h = sizing
	case .Stack, .Grid:
	}
	_ui_clear_last(ctx)
	ui_close_component(ctx)
}

ui_separator :: proc(ctx: ^UIContext, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	thick := ui_fixed(math.max(t.border_width, 1))
	if comp.parent.layout.dir == .Horizontal || comp.parent.layout.dir == .Auto {
		comp.layout.w, comp.layout.h = thick, ui_grow()
	} else {
		comp.layout.w, comp.layout.h = ui_grow(), thick
	}
	ui_set_painter(comp, &t.separator, paint_separator)
	_ui_clear_last(ctx)
	ui_close_component(ctx)
}

// a box with a title, w and h size the box and the rest lays out its content
@(deferred_in = _ui_section_close)
ui_section :: proc(ctx: ^UIContext, title: string, layout: Layout = {}, loc := #caller_location) -> bool {
	box := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	ts := theme_text_style(t, .Small)
	title_h := draw_measure_text(ctx.plugin.draw, title, ts).y if title != "" else 0
	box.layout = {dir = .Vertical, w = layout.w, h = layout.h, padding = {t.pad, t.pad + title_h, t.pad, t.pad}}
	box.paint_args = {text = title, text_style = ts}
	ui_set_painter(box, &t.section, paint_section)
	content := ui_open_component(ctx)
	l := layout
	if l.dir == .Auto do l.dir = .Vertical
	l.w, l.h = ui_grow(), ui_grow()
	ui_set_layout(ctx, content, l)
	return true
}
_ui_section_close :: proc(ctx: ^UIContext, title: string, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
	ui_close_component(ctx)
}

// a tab bar over a box, w and h size both and the rest lays out the page
@(deferred_in = _ui_tabs_close)
ui_tabs :: proc(ctx: ^UIContext, page: ^int, labels: []string, layout: Layout = {}, loc := #caller_location) -> bool {
	col := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	col.layout = {dir = .Vertical, w = layout.w, h = layout.h}
	bar := ui_open_component(ctx)
	bar.layout = {w = ui_grow(), gap = t.gap}
	ts := theme_text_style(t, t.default_text_role)
	for label, i in labels {
		tab := ui_open_component(ctx)
		if ui_make_interactive(ctx, tab).clicked do page^ = i
		tab.layout.w = ui_fixed(draw_measure_text(ctx.plugin.draw, label, ts).x + t.pad * 2)
		tab.layout.h = ui_fixed(t.control_h)
		tab.paint_args = {text = label, text_style = ts, index = i, count = len(labels)}
		ui_set_painter(tab, &t.tab, paint_tab)
		ui_close_component(ctx)
	}
	_ui_mark_selected(bar, page^)
	ui_close_component(ctx)
	box := ui_open_component(ctx)
	l := layout
	l.w, l.h = ui_grow(), ui_grow()
	l.padding = {l.padding.left + t.pad, l.padding.top + t.pad, l.padding.right + t.pad, l.padding.bottom + t.pad}
	ui_set_layout(ctx, box, l)
	ui_set_painter(box, &t.panel, paint_panel)
	return true
}
_ui_tabs_close :: proc(ctx: ^UIContext, page: ^int, labels: []string, layout: Layout, loc: runtime.Source_Code_Location) {
	ui_close_component(ctx)
	ui_close_component(ctx)
}

// w and h size the area, the rest lays out the content. Scrolls Y when layout.scroll is empty
// A fit axis grows with the content up to its max, then scrolls
@(deferred_in = _ui_scroll_area_close)
ui_scroll_area :: proc(ctx: ^UIContext, layout: Layout = {}, loc := #caller_location) -> bool {
	area := ui_open_component(ctx, loc)
	area.layout = {dir = .Stack, w = layout.w, h = layout.h}
	content := ui_open_component(ctx)
	l := layout
	if l.dir == .Auto do l.dir = .Vertical
	if l.scroll == {} do l.scroll = {.Y}
	if l.w.type != .Fit do l.w = ui_grow()
	if l.h.type != .Fit do l.h = ui_grow()
	// before the content, so a list builds the rows the bar scrolled to
	s := _ui_scroll_state(ctx, content.id)
	t := ui_theme(ctx)
	thick := _painter_size(&t.scrollbar, DEFAULT_THEME.scrollbar.size).x
	// Un-guttered check breaks mutual X/Y scrollbar latch when content shrinks back to fit
	raw_w := s.content.x - s.gutter.x
	raw_h := s.content.y - s.gutter.y
	both_fit := (!(.X in l.scroll) || raw_w <= s.view.x) && (!(.Y in l.scroll) || raw_h <= s.view.y)
	show_x := !both_fit && .X in l.scroll && s.content.x > s.view.x
	show_y := !both_fit && .Y in l.scroll && s.content.y > s.view.y
	s.gutter = {thick if show_y else 0, thick if show_x else 0}
	l.padding.right += s.gutter.x
	l.padding.bottom += s.gutter.y
	ui_set_layout(ctx, content, l)
	disabled := area.disabled
	for a in l.scroll do _ui_scrollbar_drag(ctx, ui_salt_id(area.id, _SALT_SCROLLBAR + u64(a)), s, a, disabled)
	return true
}
_ui_scroll_area_close :: proc(ctx: ^UIContext, layout: Layout, loc: runtime.Source_Code_Location) {
	content := ctx.current_component
	ui_close_component(ctx)
	area := ctx.current_component
	s := _ui_scroll_state(ctx, content.id)
	t := ui_theme(ctx)
	thick_px := _painter_size(&t.scrollbar, DEFAULT_THEME.scrollbar.size).x
	thick := ui_fixed(thick_px)
	show_y := s.gutter.x > 0
	show_x := s.gutter.y > 0
	for a in content.layout.scroll {
		i := int(a)
		if (a == .Y && !show_y) || (a == .X && !show_x) do continue
		slot: ^Component
		if show_x && show_y {
			slot = ui_open_component(ctx)
			if a == .Y {
				slot.layout = {w = thick, h = ui_grow(), padding = {0, 0, 0, thick_px}}
				slot.align_self_x = .Right
			} else {
				slot.layout = {w = ui_grow(), h = thick, padding = {0, 0, thick_px, 0}}
				slot.align_self_y = .Bottom
			}
		}
		bar := ui_open_component(ctx)
		bar.id = ui_salt_id(area.id, _SALT_SCROLLBAR + u64(a))
		bar.interactive = true
		bar.retained = _ui_retained_get(ctx, bar.id)
		if a == .Y {
			bar.layout.w, bar.layout.h = thick, ui_grow()
			if slot == nil do bar.align_self_x = .Right
		} else {
			bar.layout.w, bar.layout.h = ui_grow(), thick
			if slot == nil do bar.align_self_y = .Bottom
		}
		bar.paint_args = {
			orientation = .Vertical if a == .Y else .Horizontal,
			widget_data = ScrollPaintData{lo = s.offset[i] / s.content[i], hi = (s.offset[i] + s.view[i]) / s.content[i]},
		}
		ui_set_painter(bar, &t.scrollbar, paint_scrollbar)
		ui_close_component(ctx)
		if slot != nil do ui_close_component(ctx)
	}
	ui_close_component(ctx)
}

// key is the bar's, which the area adds after its content when it overflows
_ui_scrollbar_drag :: proc(ctx: ^UIContext, key: Id, s: ^ScrollState, a: Axis, disabled: bool) {
	r := _ui_retained_get(ctx, key).rect
	sig := _ui_signal_rect(ctx, key, r, disabled)
	i := int(a)
	range := s.content[i] - s.view[i]
	if range <= 0 do return
	track := r.w if a == .X else r.h
	pos, length := _scroll_thumb(track, s.offset[i] / s.content[i], (s.offset[i] + s.view[i]) / s.content[i])
	travel := track - length
	if travel <= 0 do return
	if sig.pressed {
		at := sig.mouse_local[i]
		if at < pos || at > pos + length do s.offset[i] = clamp((at - length / 2) / travel, 0, 1) * range
		ctx.drag_anchor_pos[i] = s.offset[i]
	}
	if sig.dragging do s.offset[i] = clamp(ctx.drag_anchor_pos[i] + sig.drag_offset[i] * range / travel, 0, range)
}

// thumb covering lo..hi of the content
_scroll_thumb :: proc(track, lo, hi: f32) -> (pos, length: f32) {
	length = math.max((hi - lo) * track, math.min(_SCROLL_MIN_THUMB, track))
	if hi - lo < 1 do pos = lo / (1 - (hi - lo)) * (track - length)
	return
}

// Rows to build in the open vertical scroll area, each row_h tall. Rows outside become padding
ui_list_get_visible_range :: proc(ctx: ^UIContext, count: int, row_h: f32) -> (first, last: int) {
	c := ctx.current_component
	assert(.Y in c.layout.scroll, "ui_list_get_visible_range needs a vertical scroll area")
	pitch := row_h + c.layout.gap
	if count <= 0 || pitch <= 0 do return 0, 0
	s := _ui_scroll_state(ctx, c.id)
	view := s.view.y if s.view.y > 0 else ctx.root.calc_bounds.h
	pad := c.layout.padding.top
	// layout applies this frame's wheel, so build for it now
	offset := s.offset.y
	if !ctx.wheel_consumed && ctx.scroll_target[.Y] == c.id do offset -= ctx.mouse.scroll_delta.y
	content := pad + f32(count) * pitch - c.layout.gap + c.layout.padding.bottom
	offset = clamp(offset, 0, math.max(content - view, 0))
	first = clamp(int((offset - pad) / pitch), 0, count)
	last = clamp(int(math.ceil((offset + view - pad) / pitch)), first, count)
	c.layout.padding.top += f32(first) * pitch
	c.layout.padding.bottom += f32(count - last) * pitch
	return
}

// Scrolls the nearest enclosing scroll container minimally to bring rect (content coords) into view
ui_scroll_to :: proc(ctx: ^UIContext, rect: RectF32) {
	c := ctx.current_component
	for c != nil && c.layout.scroll == {} do c = c.parent
	if c == nil do return
	s := _ui_scroll_state(ctx, c.id)
	for a in c.layout.scroll {
		i := int(a)
		lo := rect.x if a == .X else rect.y
		sz := rect.w if a == .X else rect.h
		view := s.view[i]
		if view <= 0 {
			s.offset[i] = math.max(lo, 0)
			continue
		}
		if lo < s.offset[i] {
			s.offset[i] = lo
		} else if lo + sz > s.offset[i] + view {
			s.offset[i] = lo + sz - view
		}
		if s.content[i] > 0 do s.offset[i] = clamp(s.offset[i], 0, math.max(s.content[i] - view, 0))
	}
}

ui_list_scroll_to :: proc(ctx: ^UIContext, row: int, row_h: f32) {
	c := ctx.current_component
	for c != nil && !(.Y in c.layout.scroll) do c = c.parent
	if c == nil do return
	pitch := row_h + c.layout.gap
	y := c.layout.padding.top + f32(max(row, 0)) * pitch
	ui_scroll_to(ctx, {0, y, 0, row_h})
}

// grows on both axes by default, paint gets user as p.user_ptr
ui_canvas :: proc(ctx: ^UIContext, paint: PaintProc, user: rawptr = nil, loc := #caller_location) -> Signal {
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	comp.paint = paint
	comp.paint_args.user_ptr = user
	comp.layout.clip = true
	comp.layout.w = ui_grow()
	comp.layout.h = ui_grow()
	ui_close_component(ctx)
	return sig
}

ui_label :: proc(ctx: ^UIContext, text: string, role: Maybe(TextRole) = nil, text_align: AlignX = .Left, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	r := role.? or_else t.default_text_role
	ts := theme_text_style(t, r)
	text_size := draw_measure_text(ctx.plugin.draw, text, ts)
	comp.layout.w = ui_fixed(text_size.x)
	comp.layout.h = ui_fixed(text_size.y)
	comp.paint_args = {text = text, text_style = ts, text_align = text_align}
	ui_set_painter(comp, &t.label, paint_label)
	_ui_clear_last(ctx)
	ui_close_component(ctx)
}

ui_text :: proc(ctx: ^UIContext, text: string, role: Maybe(TextRole) = nil, overflow := TextOverflow.Wrap, text_align: AlignX = .Left, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	r := role.? or_else t.default_text_role
	ts := theme_text_style(t, r)
	line_h := draw_measure_text(ctx.plugin.draw, " ", ts).y
	comp.layout.w = ui_grow()
	comp.layout.h = ui_fixed(line_h)
	comp.paint_args = {
		text = text,
		text_style = ts,
		text_align = text_align,
		widget_data = TextPaintData{overflow = overflow},
	}
	ui_set_painter(comp, &t.label, paint_text)
	_ui_clear_last(ctx)
	ui_close_component(ctx)
}

// icon takes the text color
ui_button :: proc(ctx: ^UIContext, label: string, icon := Icon{}, loc := #caller_location) -> bool {
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	_ui_button_content(ctx, comp, label, icon)
	ui_set_painter(comp, &ui_theme(ctx).button, paint_button)
	ui_close_component(ctx)
	return sig.clicked
}

_ui_button_content :: proc(ctx: ^UIContext, comp: ^Component, label: string, icon: Icon) {
	t := ui_theme(ctx)
	ts := theme_text_style(t, t.default_text_role)
	text_size := draw_measure_text(ctx.plugin.draw, label, ts)
	ascent, descent, _ := _font_get_vertical_metrics(&ctx.plugin.draw.font_state, ts.size)
	content := Vec2f{text_size.x, ascent - descent if label != "" else 0}
	if icon.image != 0 {
		isz := icon_size(ctx.plugin, icon)
		content.x += isz.x + (t.gap if label != "" else 0)
		content.y = max(content.y, isz.y)
	}
	comp.layout.w = ui_fixed(content.x + t.pad * 2)
	comp.layout.h = ui_fixed(content.y + t.pad * 2)
	comp.paint_args = {text = label, text_style = ts, icon = icon}
}

ui_momentary_button :: proc{ui_momentary_button_label, ui_momentary_button_param, ui_momentary_button_binding}

// on while held, no binding
ui_momentary_button_label :: proc(ctx: ^UIContext, label: string, icon := Icon{}, loc := #caller_location) -> (held: bool) {
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	held = sig.dragging || sig.pressed
	_ui_button_content(ctx, comp, label, icon)
	comp.paint_args.value = 1 if held else 0
	comp.paint_args.value_t = ui_animate(ctx, ui_salt_id(comp.id, _SALT_VALUE_ANIM), comp.paint_args.value, 18)
	ui_set_painter(comp, &ui_theme(ctx).button, paint_momentary_button)
	ui_close_component(ctx)
	return
}

ui_momentary_button_param :: proc(ctx: ^UIContext, param: $P, label := "", icon := Icon{}, loc := #caller_location) -> (held: bool) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(idx))
	defer ui_pop_id(ctx)
	lbl := param_desc(ctx.plugin, idx).name if (label == "" && icon.image == 0) else label
	return ui_momentary_button_binding(ctx, bind_param(ctx.plugin, idx), lbl, icon, loc)
}

ui_momentary_button_binding :: proc(ctx: ^UIContext, bind: Binding, label := "", icon := Icon{}, loc := #caller_location) -> (held: bool) {
	b_val := bind
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	if !b_val.read_only {
		held = sig.dragging || sig.pressed
		if sig.pressed {
			_ui_edit_begin(ctx, b_val, sig.id, reset_to_zero = true)
			b_val.set(&b_val, 1)
		}
		if sig.released {
			_ui_edit_end_owner(ctx, sig.id)
		}
	}
	_ui_button_content(ctx, comp, label, icon)
	if b_val.read_only do comp.paint_args.state += {.ReadOnly}
	comp.paint_args.value = 1 if held else 0
	comp.paint_args.value_t = ui_animate(ctx, ui_salt_id(comp.id, _SALT_VALUE_ANIM), comp.paint_args.value, 18)
	ui_set_painter(comp, &ui_theme(ctx).button, paint_momentary_button)
	ui_close_component(ctx)
	return
}

// selected only changes the look
ui_selectable_item :: proc(ctx: ^UIContext, label: string, selected: bool, loc := #caller_location) -> (clicked: bool) {
	comp := ui_open_component(ctx, loc)
	clicked = ui_make_interactive(ctx, comp).clicked
	t := ui_theme(ctx)
	ts := theme_text_style(t, t.default_text_role)
	comp.layout.w = ui_fixed(draw_measure_text(ctx.plugin.draw, label, ts).x + t.pad * 2)
	comp.layout.h = ui_fixed(t.control_h)
	comp.paint_args = {text = label, text_style = ts}
	if selected do comp.paint_args.state += {.Selected}
	ui_set_painter(comp, &t.list_item, paint_selectable)
	ui_close_component(ctx)
	return
}

ui_slider :: proc{ui_slider_param, ui_slider_binding}

ui_slider_param :: proc(ctx: ^UIContext, param: $P, orientation := Orientation.Vertical, loc := #caller_location) -> (changed: bool) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(idx))
	defer ui_pop_id(ctx)
	return ui_slider_binding(ctx, bind_param(ctx.plugin, idx), orientation, loc)
}

ui_slider_binding :: proc(ctx: ^UIContext, bind: Binding, orientation := Orientation.Vertical, loc := #caller_location) -> (changed: bool) {
	b_val := bind
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	t := ui_theme(ctx)
	sz := _painter_size(&t.slider, DEFAULT_THEME.slider.size)
	thumb_w := sz.x
	length := ui_fixed(sz.y) if sz.y > 0 else ui_grow(min = 60)
	changed = ui_edit_value(ctx, sig, &b_val, {orientation = orientation, drag_mode = .Absolute, thumb_inset = thumb_w * 0.5})
	sig.changed = changed
	if orientation == .Vertical {
		comp.layout.w = ui_fixed(thumb_w)
		comp.layout.h = length
	} else {
		comp.layout.w = length
		comp.layout.h = ui_fixed(thumb_w)
	}
	val := b_val.get(&b_val)
	comp.paint_args.value = val
	comp.paint_args.value_t = ui_animate(ctx, ui_salt_id(comp.id, _SALT_VALUE_ANIM), val, 18)
	if b_val.format != nil {
		buf: [64]u8
		comp.paint_args.text = ui_fmt(ctx, "%s", b_val.format(&b_val, val, buf[:]))
	}
	comp.paint_args.text_style = theme_text_style(t, .Value)
	comp.paint_args.orientation = orientation
	comp.paint_args.steps = b_val.steps
	ui_set_painter(comp, &t.slider, paint_slider)
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = comp
	return
}

PopoverState :: struct {
	was_open: bool,
}

ContextMenuState :: struct {
	pos: Vec2f,
}

// Floating panel anchored to the last widget, closes on outside click or Escape
@(deferred_in_out = _ui_popover_close)
ui_popover :: proc(ctx: ^UIContext, open: ^bool, placement := FloatPlacement{side = .OutsideBottom}, layout := Layout{}, loc := #caller_location) -> bool {
	anchor := ctx.last_comp
	anchor_id := anchor.id if anchor != nil else Id(0)
	popup_id := _ui_make_key(ctx, anchor.id if anchor != nil else ctx.current_component.id, loc)
	st, _ := ui_retained_state(ctx, ui_salt_id(popup_id, _SALT_POPOVER), PopoverState)
	if !open^ || (anchor != nil && anchor.disabled) {
		_ui_popup_close(ctx, popup_id)
		open^ = false
		st.was_open = false
		return false
	}
	if !st.was_open {
		_ui_popup_open(ctx, popup_id, anchor_id)
		st.was_open = true
	} else if !_ui_popup_is_open(ctx, popup_id) {
		open^ = false
		st.was_open = false
		return false
	} else {
		_ui_popup_keep(ctx, popup_id)
	}
	popup := ui_open_component(ctx, loc)
	popup.id = popup_id
	t := ui_theme(ctx)
	ui_set_painter(popup, &t.popup, paint_popup)
	l := layout
	if l.dir == .Auto do l.dir = .Vertical
	if layout.padding == {} && layout.gap == 0 && layout.dir == .Auto && layout.w == {} && layout.h == {} {
		l.padding = ui_pad(t.gap)
		l.gap = t.gap
	}
	ui_set_layout(ctx, popup, l)
	popup.floating = true
	popup.float = placement
	popup.float_anchor = anchor
	popup.blocks_input = true
	return true
}
_ui_popover_close :: proc(ctx: ^UIContext, open: ^bool, placement: FloatPlacement, layout: Layout, loc: runtime.Source_Code_Location, opened: bool) {
	if opened do ui_close_component(ctx)
}

// Right-click menu for the last widget, positioned at the mouse
@(deferred_in_out = _ui_context_menu_close)
ui_context_menu :: proc(ctx: ^UIContext, loc := #caller_location) -> bool {
	anchor := ctx.last_comp
	if anchor == nil do return false
	menu_id := ui_salt_id(anchor.id, _SALT_CONTEXT_MENU)
	st, _ := ui_retained_state(ctx, menu_id, ContextMenuState)
	if anchor.disabled {
		_ui_popup_close(ctx, menu_id)
		return false
	}
	if ctx.last_signal.right_clicked {
		st.pos = ctx.mouse.pos
		_ui_popup_open(ctx, menu_id)
	}
	if !_ui_popup_is_open(ctx, menu_id) do return false
	_ui_popup_keep(ctx, menu_id)
	popup := ui_open_component(ctx, loc)
	popup.id = menu_id
	t := ui_theme(ctx)
	ui_set_painter(popup, &t.popup, paint_popup)
	popup.layout = {dir = .Vertical, padding = ui_pad(t.gap), gap = 2}
	popup.floating = true
	popup.float = {side = .Inside, offset = st.pos}
	popup.float_anchor = ctx.root
	popup.blocks_input = true
	return true
}
_ui_context_menu_close :: proc(ctx: ^UIContext, loc: runtime.Source_Code_Location, opened: bool) {
	if opened do ui_close_component(ctx)
}

ui_menu_item :: proc(ctx: ^UIContext, label: string, icon := Icon{}, loc := #caller_location) -> (clicked: bool) {
	item := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, item)
	t := ui_theme(ctx)
	ts := theme_text_style(t, t.default_text_role)
	text_w := draw_measure_text(ctx.plugin.draw, label, ts).x
	icon_w := (icon_size(ctx.plugin, icon).x + t.gap) if icon.image != 0 else 0
	item.layout.w = ui_grow(min = text_w + icon_w + t.pad * 3)
	item.layout.h = ui_fixed(t.control_h)
	item.paint_args = {text = label, text_style = ts, icon = icon}
	ui_set_painter(item, &t.list_item, paint_menu_item)
	if sig.clicked {
		_ui_close_enclosing_popup(ctx, item.parent)
		clicked = true
	}
	ui_close_component(ctx)
	return
}

ui_menu_separator :: proc(ctx: ^UIContext, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	comp.layout = {w = ui_grow(), h = ui_fixed(math.max(t.border_width, 1) + t.gap * 2), padding = {0, t.gap, 0, t.gap}}
	ui_separator(ctx)
	ui_close_component(ctx)
}

ui_value_menu_items :: proc{ui_value_menu_items_param, ui_value_menu_items_binding}

ui_value_menu_items_param :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) where intrinsics.type_is_enum(P) || P == ParamIndex {
	ui_value_menu_items_binding(ctx, bind_param(ctx.plugin, param), loc)
}

ui_value_menu_items_binding :: proc(ctx: ^UIContext, bind: Binding, loc := #caller_location) {
	b_val := bind
	if b_val.read_only do return
	if ui_menu_item(ctx, "Reset", loc = loc) {
		owner := ctx.last_comp.id if ctx.last_comp != nil else ctx.current_component.id
		_ui_edit_begin(ctx, b_val, owner)
		b_val.set(&b_val, b_val.default_value)
		_ui_edit_end_owner(ctx, owner)
	}
}

_RESET_MOD :: b.KeyModifiers.Super when ODIN_OS == .Darwin else b.KeyModifiers.Ctrl

ui_edit_value :: proc(ctx: ^UIContext, sig: Signal, bind: ^Binding, opts := WidgetEditArgs{}) -> (changed: bool) {
	t := ui_theme(ctx)
	ed := _edit_settings(t)

	if !bind.read_only {
		mod_click := .KeyModClick in ed.reset_gestures && sig.pressed && _RESET_MOD in sig.key_mods
		dbl_click := .DoubleClick in ed.reset_gestures && sig.double_clicked
		if mod_click || dbl_click {
			before := bind.get(bind)
			_ui_edit_begin(ctx, bind^, sig.id)
			bind.set(bind, bind.default_value)
			_ui_edit_end_owner(ctx, sig.id)
			ctx.active_id = 0
			changed = bind.get(bind) != before
		} else {
			mode := opts.drag_mode.? or_else ed.drag_mode
			if sig.pressed {
				_ui_edit_begin(ctx, bind^, sig.id)
				ctx.drag_anchor_norm = bind.get(bind)
				ctx.drag_accum_norm = ctx.drag_anchor_norm
				ctx.drag_last_pos = ctx.mouse.pos
			}
			if sig.dragging {
				before := bind.get(bind)
				target := before
				if mode == .Absolute {
					r_len := sig.size.y if opts.orientation == .Vertical else sig.size.x
					if range := r_len - opts.thumb_inset * 2; range > 0 {
						pos := (1 - (sig.mouse_local.y - opts.thumb_inset) / range) if opts.orientation == .Vertical else ((sig.mouse_local.x - opts.thumb_inset) / range)
						target = clamp(pos, 0, 1)
					}
				} else {
					dp := ctx.mouse.pos - ctx.drag_last_pos
					ctx.drag_last_pos = ctx.mouse.pos
					delta_px := -dp.y if opts.orientation == .Vertical else dp.x
					scale := ed.fine_scale if (ed.fine_key_mod != {} && ed.fine_key_mod <= sig.key_mods) else 1
					ctx.drag_accum_norm = clamp(ctx.drag_accum_norm + delta_px * scale / ed.drag_pixels, 0, 1)
					target = ctx.drag_accum_norm
				}
				if bind.steps > 0 do target = math.round(target * f32(bind.steps)) / f32(bind.steps)
				if target != before {
					bind.set(bind, target)
					changed = true
				}
			}
			if sig.released {
				_ui_edit_end_owner(ctx, sig.id)
			}
		}

		// Wheel editing: hovered control takes the wheel even at its limit, unless a scroll container holds the wheel lock or a mouse button is down
		if wheel := ui_consume_wheel(ctx, sig, {.Y}); wheel.y != 0 {
			before := bind.get(bind)
			dir := f32(1) if wheel.y > 0 else -1
			next := before
			if bind.steps > 0 {
				next = clamp(math.round(before * f32(bind.steps) + dir) / f32(bind.steps), 0, 1)
			} else {
				notches := math.max(abs(wheel.y) / 40, 1) * dir
				scale := ed.fine_scale if (ed.fine_key_mod != {} && ed.fine_key_mod <= sig.key_mods) else 1
				next = clamp(before + notches * ed.wheel_step * scale, 0, 1)
			}
			_ui_edit_begin(ctx, bind^, sig.id, false, ctx.now + f64(ed.gesture_idle_ms) * 0.001)
			if next != before {
				bind.set(bind, next)
				changed = true
			}
		}
	}

	if c := ctx.last_comp; c != nil && c.id == sig.id {
		if bind.read_only do c.paint_args.state += {.ReadOnly}
		if bind.bipolar do c.paint_args.state += {.Bipolar}
		if p, ok := bind.param.?; ok && ctx.plugin != nil {
			if mod := _param_display_mod(ctx.plugin, p); mod != 0 {
				c.paint_args.state += {.Modulated}
				c.paint_args.modulation_value = clamp(bind.get(bind) + mod, 0, 1)
			}
		}
	}
	return
}

ChoiceKind :: enum { DropDown, Segmented, Radio, Grid }
ChoiceStyle :: struct { kind: ChoiceKind, cols: int }
CHOICE_DROP_DOWN :: ChoiceStyle{kind = .DropDown}
CHOICE_SEGMENTED :: ChoiceStyle{kind = .Segmented}
CHOICE_RADIO :: ChoiceStyle{kind = .Radio}
ui_choice_grid :: proc(cols: int) -> ChoiceStyle { return {kind = .Grid, cols = cols} }

ChoiceDropState :: struct {
	open: bool,
}

_binding_choices :: proc(ctx: ^UIContext, bind: ^Binding) -> []string {
	if len(bind.labels) > 0 do return bind.labels
	count := bind.steps + 1
	choices := make([]string, count, allocator = ui_frame_allocator(ctx))
	buf: [64]u8
	for i in 0 ..< count {
		norm := f32(i) / f32(bind.steps) if bind.steps > 0 else 0
		choices[i] = ui_fmt(ctx, "%s", bind.format(bind, norm, buf[:])) if bind.format != nil else ui_fmt(ctx, "%d", i)
	}
	return choices
}

_binding_index :: proc(bind: ^Binding, count: int) -> int {
	if count <= 1 do return 0
	return clamp(int(math.round(bind.get(bind) * f32(count - 1))), 0, count - 1)
}

_binding_commit_index :: proc(ctx: ^UIContext, sig_key: Id, bind: ^Binding, index, count: int) -> bool {
	if bind.read_only || count <= 0 do return false
	norm := f32(index) / f32(count - 1) if count > 1 else 0
	before := bind.get(bind)
	_ui_edit_begin(ctx, bind^, sig_key)
	bind.set(bind, norm)
	_ui_edit_end_owner(ctx, sig_key)
	return bind.get(bind) != before
}

_segmented_inset :: proc(t: ^Theme) -> f32 {
	if s, ok := t.segmented_frame.params.(SegmentedStyle); ok do return s.inset
	return _SEGMENT_INSET
}

ui_choice :: proc{ui_choice_param, ui_choice_binding}

ui_choice_param :: proc(ctx: ^UIContext, param: $P, style := CHOICE_DROP_DOWN, loc := #caller_location) -> (changed: bool) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(idx))
	defer ui_pop_id(ctx)
	return ui_choice_binding(ctx, bind_param(ctx.plugin, idx), style, loc)
}

ui_choice_binding :: proc(ctx: ^UIContext, bind: Binding, style := CHOICE_DROP_DOWN, loc := #caller_location) -> (changed: bool) {
	b_val := bind
	choices := _binding_choices(ctx, &b_val)

	ctrl: ^Component
	sig: Signal

	switch style.kind {
	case .DropDown:
		box := ui_open_component(ctx, loc)
		sig = ui_make_interactive(ctx, box)
		ctrl = box
		t := ui_theme(ctx)
		ts := theme_text_style(t, t.default_text_role)
		widest: f32
		for choice in choices do widest = math.max(widest, draw_measure_text(ctx.plugin.draw, choice, ts).x)
		st, _ := ui_retained_state(ctx, ui_salt_id(box.id, _SALT_CHOICE_DROP), ChoiceDropState)
		if !b_val.read_only && sig.pressed {
			st.open = !st.open
			ctx.active_id = 0
		}
		if box.disabled || b_val.read_only do st.open = false
		item_w := widest + t.pad * 3
		box.layout.w = ui_fixed(item_w + t.control_h / 3 + t.pad)
		box.layout.h = ui_fixed(t.control_h)
		selected := _binding_index(&b_val, len(choices))
		if len(choices) > 0 do box.paint_args.text = choices[selected]
		box.paint_args.text_style = ts
		if b_val.read_only do box.paint_args.state += {.ReadOnly}
		ui_set_painter(box, &t.drop_down, paint_drop_down)
		ui_close_component(ctx)

		ctx.last_signal = sig
		ctx.last_comp = box
		if box.theme != nil do _ui_push_theme_ptr(ctx, box.theme)
		if ui_popover(ctx, &st.open, {side = .OutsideBottom, offset = {0, t.gap}}, {dir = .Vertical, padding = ui_pad(t.gap)}) {
			for choice, i in choices {
				item := ui_open_component(ctx)
				item_sig := ui_make_interactive(ctx, item)
				if item_sig.pressed do ctx.active_id = 0
				if item_sig.hovered && .Left in ctx.mouse.released {
					changed = _binding_commit_index(ctx, box.id, &b_val, i, len(choices))
					st.open = false
					_ui_close_enclosing_popup(ctx, item.parent)
				}
				item.layout.w = ui_fixed(item_w)
				item.layout.h = ui_fixed(t.control_h)
				item.paint_args = {text = choice, text_style = ts, index = i, count = len(choices)}
				if i == selected do item.paint_args.state += {.Selected}
				ui_set_painter(item, &t.list_item, paint_menu_item)
				ui_close_component(ctx)
			}
		}
		if box.theme != nil do ui_pop_theme(ctx)
		if st.open do box.paint_args.state += {.Open}
		if len(choices) > 0 do box.paint_args.text = choices[_binding_index(&b_val, len(choices))]

	case .Segmented:
		row := ui_open_component(ctx, loc)
		sig = ui_make_interactive(ctx, row)
		ctrl = row
		t := ui_theme(ctx)
		ts := theme_text_style(t, t.default_text_role)
		widest: f32
		for choice in choices do widest = math.max(widest, draw_measure_text(ctx.plugin.draw, choice, ts).x)
		inset := _segmented_inset(t)
		row.layout.padding = ui_pad(inset)
		ui_set_painter(row, &t.segmented_frame, paint_segmented)
		for choice, i in choices {
			item := ui_open_component(ctx)
			item_sig := ui_make_interactive(ctx, item)
			sig.hovered ||= item_sig.hovered
			sig.right_clicked ||= item_sig.right_clicked
			if item_sig.clicked do changed = _binding_commit_index(ctx, row.id, &b_val, i, len(choices))
			item.layout.w = ui_grow(min = widest + t.pad * 2)
			item.layout.h = ui_fixed(t.control_h - inset * 2)
			item.paint_args = {text = choice, text_style = ts, index = i, count = len(choices)}
			if b_val.read_only do item.paint_args.state += {.ReadOnly}
			ui_set_painter(item, &t.segment, paint_segment)
			ui_close_component(ctx)
		}
		_ui_mark_selected(row, _binding_index(&b_val, len(choices)))
		ui_close_component(ctx)

	case .Radio:
		col := ui_open_component(ctx, loc)
		sig = ui_make_interactive(ctx, col)
		ctrl = col
		t := ui_theme(ctx)
		ts := theme_text_style(t, t.default_text_role)
		col.layout = {dir = .Vertical, gap = t.gap}
		for choice, i in choices {
			item := ui_open_component(ctx)
			item_sig := ui_make_interactive(ctx, item)
			sig.hovered ||= item_sig.hovered
			sig.right_clicked ||= item_sig.right_clicked
			if item_sig.clicked do changed = _binding_commit_index(ctx, col.id, &b_val, i, len(choices))
			item.layout.w = ui_fixed(t.control_h + draw_measure_text(ctx.plugin.draw, choice, ts).x)
			item.layout.h = ui_fixed(t.control_h)
			item.paint_args = {text = choice, text_style = ts, index = i, count = len(choices)}
			if b_val.read_only do item.paint_args.state += {.ReadOnly}
			ui_set_painter(item, &t.radio, paint_radio)
			ui_close_component(ctx)
		}
		_ui_mark_selected(col, _binding_index(&b_val, len(choices)))
		ui_close_component(ctx)

	case .Grid:
		grid := ui_open_component(ctx, loc)
		sig = ui_make_interactive(ctx, grid)
		ctrl = grid
		t := ui_theme(ctx)
		ts := theme_text_style(t, t.default_text_role)
		widest: f32
		for choice in choices do widest = math.max(widest, draw_measure_text(ctx.plugin.draw, choice, ts).x)
		cols := style.cols if style.cols > 0 else 2
		inset := _segmented_inset(t)
		grid.layout = {dir = .Grid, cols = cols, gap = t.gap, padding = ui_pad(inset)}
		ui_set_painter(grid, &t.segmented_frame, paint_segmented)
		for choice, i in choices {
			item := ui_open_component(ctx)
			item_sig := ui_make_interactive(ctx, item)
			sig.hovered ||= item_sig.hovered
			sig.right_clicked ||= item_sig.right_clicked
			if item_sig.clicked do changed = _binding_commit_index(ctx, grid.id, &b_val, i, len(choices))
			item.layout.w = ui_grow(min = widest + t.pad * 2)
			item.layout.h = ui_fixed(t.control_h - inset * 2)
			item.paint_args = {text = choice, text_style = ts, index = i, count = len(choices)}
			if b_val.read_only do item.paint_args.state += {.ReadOnly}
			ui_set_painter(item, &t.segment, paint_segment)
			ui_close_component(ctx)
		}
		_ui_mark_selected(grid, _binding_index(&b_val, len(choices)))
		ui_close_component(ctx)
	}

	sig.changed = changed
	ctx.last_signal = sig
	ctx.last_comp = ctrl
	return
}

_ui_mark_selected :: proc(parent: ^Component, index: int) {
	i := 0
	it := _ui_iterate_children(parent)
	for c in _ui_next_child(&it) {
		if i == index do c.paint_args.state += {.Selected}
		i += 1
	}
}

view_zoom_levels :: proc(plug: ^PluginController) -> []f32 {
	levels := resolve_view_config(plugin_api().get_plugin_descriptor().view).zoom_levels
	count := 0
	for l in levels {
		if l <= 0 do break
		count += 1
	}
	alloc := plug.host.frame_allocator if (plug != nil && plug.host != nil) else context.temp_allocator
	out := make([]f32, count, alloc)
	copy(out, levels[:count])
	return out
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
	_ui_clear_last(ctx)
	ui_close_component(ctx)
}

_paint_image :: proc(d: ^DrawContext, p: ^PaintArgs) {
	draw_icon(d, p.icon, {0, 0, p.size.x, p.size.y}, {255, 255, 255, 255})
}

MeterState :: struct {
	bar, peak, hold: f32,
	clipped: bool,
}

// levels are linear amplitudes per channel, drawn on a shared dB scale with held peaks and click-to-reset clip latch
ui_meter :: proc(ctx: ^UIContext, levels: []f32, min_db: f32 = -60, max_db: f32 = 0, orientation := Orientation.Vertical, loc := #caller_location) -> (clip_reset: bool) {
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	t := ui_theme(ctx)
	n := len(levels)
	sz := _painter_size(&t.meter, DEFAULT_THEME.meter.size)
	ch_thick := sz.x
	length := ui_fixed(sz.y) if sz.y > 0 else ui_grow(min = 60)
	ch_gap :: f32(2)
	total_thick := ch_thick * f32(max(n, 1)) + ch_gap * f32(max(n - 1, 0))
	if orientation == .Vertical {
		comp.layout.w = ui_fixed(total_thick)
		comp.layout.h = length
	} else {
		comp.layout.w = length
		comp.layout.h = ui_fixed(total_thick)
	}
	bars := make([]f32, n, ui_frame_allocator(ctx))
	peaks := make([]f32, n, ui_frame_allocator(ctx))
	clipped := make([]bool, n, ui_frame_allocator(ctx))
	db_span := math.max(max_db - min_db, 1)
	fall := _METER_FALL_DB / db_span
	dt := ui_frame_dt(ctx)
	any_clipped := false
	max_bar: f32
	for lvl, i in levels {
		s, _ := ui_retained_state(ctx, ui_salt_id(comp.id, _SALT_METER + u64(i)), MeterState)
		if sig.clicked && s.clipped {
			s.clipped = false
			clip_reset = true
		}
		db := 20 * math.log10(math.max(lvl, 1e-9))
		if db >= 0 do s.clipped = true
		_meter_update(s, clamp((db - min_db) / db_span, 0, 1), dt, fall)
		bars[i] = s.bar
		peaks[i] = s.peak
		clipped[i] = s.clipped
		if s.clipped do any_clipped = true
		max_bar = math.max(max_bar, s.bar)
	}
	comp.paint_args = {
		value = max_bar,
		orientation = orientation,
		widget_data = MeterPaintData{levels = bars, peaks = peaks, clipped = clipped, min_db = min_db, max_db = max_db},
	}
	if any_clipped do comp.paint_args.state += {.Clipped}
	ui_set_painter(comp, &t.meter, paint_meter)
	ui_close_component(ctx)
	return
}

// the bar falls right away, the peak after the hold
_meter_update :: proc(s: ^MeterState, norm, dt, fall: f32) {
	s.bar = math.max(norm, s.bar - fall * dt)
	if norm >= s.peak {
		s.peak = norm
		s.hold = _METER_HOLD
	} else if s.hold > 0 {
		s.hold -= dt
	} else {
		s.peak = math.max(norm, s.peak - fall * dt)
	}
}

// lights at once, fades when off
ui_led :: proc(ctx: ^UIContext, on: bool, loc := #caller_location) {
	comp := ui_open_component(ctx, loc)
	t := ui_theme(ctx)
	v, _ := ui_retained_state(ctx, ui_salt_id(comp.id, _SALT_LED), f32)
	if on {
		v^ = 1
	} else {
		_approach(v, 0, 10, ctx.plugin.frame_dt)
	}
	size := _painter_size(&t.led, TOGGLE_LED.size)
	comp.layout.w = ui_fixed(size.x)
	comp.layout.h = ui_fixed(size.y)
	comp.paint_args.value = 1 if on else 0
	comp.paint_args.value_t = v^
	ui_set_painter(comp, &t.led, paint_toggle_led)
	_ui_clear_last(ctx)
	ui_close_component(ctx)
}

ui_toggle :: proc{ui_toggle_param, ui_toggle_binding}

ui_toggle_param :: proc(ctx: ^UIContext, param: $P, label := "", loc := #caller_location) -> (changed: bool) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(idx))
	defer ui_pop_id(ctx)
	return ui_toggle_binding(ctx, bind_param(ctx.plugin, idx), label, loc)
}

ui_toggle_binding :: proc(ctx: ^UIContext, bind: Binding, label := "", loc := #caller_location) -> (changed: bool) {
	b_val := bind
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	t := ui_theme(ctx)
	size := _painter_size(&t.toggle, DEFAULT_THEME.toggle.size)
	on := b_val.get(&b_val) >= 0.5
	if !b_val.read_only && sig.clicked {
		on = !on
		next := f32(1) if on else 0
		_ui_edit_begin(ctx, b_val, sig.id)
		b_val.set(&b_val, next)
		_ui_edit_end_owner(ctx, sig.id)
		changed = true
		sig.changed = true
	}
	val_t := ui_animate(ctx, ui_salt_id(comp.id, _SALT_VALUE_ANIM), 1 if on else 0, 18)
	if label != "" {
		comp.layout = {dir = .Horizontal, gap = t.gap * 1.5, align_y = .Center}
		sw := ui_open_component(ctx)
		sw.layout.w = ui_fixed(size.x)
		sw.layout.h = ui_fixed(size.y)
		sw.paint_args.value = 1 if on else 0
		sw.paint_args.value_t = val_t
		sw.paint_args.hover_t = comp.retained.hover_t
		sw.paint_args.active_t = comp.retained.active_t
		if sig.hovered do sw.paint_args.state += {.Hover}
		if sig.dragging do sw.paint_args.state += {.Active}
		if b_val.read_only do sw.paint_args.state += {.ReadOnly}
		ui_set_painter(sw, &t.toggle, paint_toggle)
		ui_close_component(ctx)
		ui_label(ctx, label)
	} else {
		comp.layout.w = ui_fixed(size.x)
		comp.layout.h = ui_fixed(size.y)
		comp.paint_args.value = 1 if on else 0
		comp.paint_args.value_t = val_t
		if b_val.read_only do comp.paint_args.state += {.ReadOnly}
		ui_set_painter(comp, &t.toggle, paint_toggle)
	}
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = comp
	return
}

ui_knob :: proc{ui_knob_param, ui_knob_binding}

ui_knob_param :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) -> (changed: bool) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(idx))
	defer ui_pop_id(ctx)
	return ui_knob_binding(ctx, bind_param(ctx.plugin, idx), loc)
}

ui_knob_binding :: proc(ctx: ^UIContext, bind: Binding, loc := #caller_location) -> (changed: bool) {
	b_val := bind
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	t := ui_theme(ctx)
	changed = ui_edit_value(ctx, sig, &b_val)
	sig.changed = changed
	comp.paint_args.steps = b_val.steps
	size := t.knob.size
	if fs, ok := t.knob.params.(Filmstrip); ok && size == {} && fs.frames > 0 {
		size = image_size(ctx.plugin, fs.image)
		if fs.horizontal {
			size.x /= f32(fs.frames)
		} else {
			size.y /= f32(fs.frames)
		}
	}
	if size == {} do size = _DEFAULT_KNOB_SIZE
	comp.layout.w = ui_fixed(size.x)
	comp.layout.h = ui_fixed(size.y)
	val := b_val.get(&b_val)
	comp.paint_args.value = val
	comp.paint_args.value_t = ui_animate(ctx, ui_salt_id(comp.id, _SALT_VALUE_ANIM), val, 18)
	if b_val.format != nil {
		buf: [64]u8
		comp.paint_args.text = ui_fmt(ctx, "%s", b_val.format(&b_val, val, buf[:]))
	}
	comp.paint_args.text_style = theme_text_style(t, .Value)
	ui_set_painter(comp, &t.knob, paint_knob)
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = comp
	return
}

ui_value_readout :: proc{ui_value_readout_param, ui_value_readout_binding, ui_value_readout_f32}

ui_value_readout_param :: proc(ctx: ^UIContext, param: $P, text_align: AlignX = .Center, loc := #caller_location) where intrinsics.type_is_enum(P) || P == ParamIndex {
	ui_value_readout_binding(ctx, bind_param(ctx.plugin, param), text_align, loc)
}

ui_value_readout_binding :: proc(ctx: ^UIContext, bind: Binding, text_align: AlignX = .Center, loc := #caller_location) {
	b_val := bind
	if b_val.format == nil do return
	t := ctx.next.theme if ctx.next.theme != nil else ui_theme(ctx)
	ts := theme_text_style(t, .Value)
	buf: [64]u8
	str := ui_fmt(ctx, "%s", b_val.format(&b_val, b_val.get(&b_val), buf[:]))
	max_w := draw_measure_text(ctx.plugin.draw, str, ts).x
	if len(b_val.labels) > 0 {
		for l in b_val.labels do max_w = math.max(max_w, draw_measure_text(ctx.plugin.draw, l, ts).x)
	} else {
		max_w = math.max(max_w, draw_measure_text(ctx.plugin.draw, b_val.format(&b_val, 0, buf[:]), ts).x)
		max_w = math.max(max_w, draw_measure_text(ctx.plugin.draw, b_val.format(&b_val, 1, buf[:]), ts).x)
	}
	if ctx.next.w == nil do ui_set_next_w(ctx, ui_fixed(max_w))
	ui_label(ctx, str, .Value, text_align, loc)
}

ui_value_readout_f32 :: proc(ctx: ^UIContext, val: f32, format := "%.2f", text_align: AlignX = .Center, loc := #caller_location) {
	ui_label(ctx, ui_fmt(ctx, format, val), .Value, text_align, loc)
}

ui_number_box :: proc{ui_number_box_param, ui_number_box_binding}

ui_number_box_param :: proc(ctx: ^UIContext, param: $P, loc := #caller_location) -> (changed: bool) where intrinsics.type_is_enum(P) || P == ParamIndex {
	idx := ParamIndex(param)
	_ui_push_key_raw(ctx, u64(idx))
	defer ui_pop_id(ctx)
	return ui_number_box_binding(ctx, bind_param(ctx.plugin, idx), loc)
}

ui_number_box_binding :: proc(ctx: ^UIContext, bind: Binding, loc := #caller_location) -> (changed: bool) {
	b_val := bind
	comp := ui_open_component(ctx, loc)
	sig := ui_make_interactive(ctx, comp)
	t := ui_theme(ctx)
	changed = ui_edit_value(ctx, sig, &b_val)
	sig.changed = changed
	ts := theme_text_style(t, .Value)
	buf: [64]u8
	str := ui_fmt(ctx, "%s", b_val.format(&b_val, b_val.get(&b_val), buf[:])) if b_val.format != nil else ""
	w := draw_measure_text(ctx.plugin.draw, str, ts).x
	if len(b_val.labels) > 0 {
		for l in b_val.labels do w = math.max(w, draw_measure_text(ctx.plugin.draw, l, ts).x)
	} else if b_val.format != nil {
		w = math.max(w, draw_measure_text(ctx.plugin.draw, b_val.format(&b_val, 0, buf[:]), ts).x)
		w = math.max(w, draw_measure_text(ctx.plugin.draw, b_val.format(&b_val, 1, buf[:]), ts).x)
	}
	comp.layout.w = ui_fixed(w + t.pad * 2)
	comp.layout.h = ui_fixed(t.control_h)
	comp.paint_args.text = str
	comp.paint_args.text_style = ts
	ui_set_painter(comp, &t.input, paint_number_box)
	ui_close_component(ctx)
	ctx.last_signal = sig
	ctx.last_comp = comp
	return
}

// Last frame's size of the open container, for switching layout by size
ui_current_container_size :: proc(ctx: ^UIContext) -> (size: Vec2f, ok: bool) {
	c := ctx.current_component
	if c == ctx.root do return {c.calc_bounds.w, c.calc_bounds.h}, true
	c.measured = true
	r, found := ctx.retained_map[c.id]
	if !found || !r.has_rect do return {}, false
	return {r.rect.w, r.rect.h}, true
}

_painter_size :: proc(p: ^Painter, default: Vec2f) -> Vec2f {
	return p.size if p.size != {} else default
}

paint_panel :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_box(d, p, p.theme.surface, p.theme.border_dim)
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
	tint := _paint_image_tint(p)
	for j in 0..<3 {
		for i in 0..<3 {
			r := RectF32{xs[i], ys[j], xs[i + 1] - xs[i], ys[j + 1] - ys[j]}
			if r.w <= 0 || r.h <= 0 do continue
			draw_image(d, ns.image, r, {us[i], vs[j], us[i + 1] - us[i], vs[j + 1] - vs[j]}, tint)
		}
	}
}

paint_popup :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_box(d, p, p.theme.popup_bg)
}

_paint_box :: proc(d: ^DrawContext, p: ^PaintArgs, fill: ColorU8, border: ColorU8 = {}) {
	t := p.theme
	b := border if border != {} else t.border
	if p.painter != nil do b = p.painter.colors[.Border].? or_else b
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = paint_get_color(t, p.painter, .Fill, fill),
		border = b,
		border_width = t.border_width,
	}, t.radius)
}

// Fill eased toward FillHover, then FillActive
_paint_state_fill :: proc(p: ^PaintArgs, fill: ColorU8) -> ColorU8 {
	t, pt := p.theme, p.painter
	c := color_u8_lerp(paint_get_color(t, pt, .Fill, fill), paint_get_color(t, pt, .FillHover, fill), p.hover_t)
	at := f32(1) if .Open in p.state else p.active_t
	return color_u8_lerp(c, paint_get_color(t, pt, .FillActive, fill), at)
}

_paint_image_tint :: proc(p: ^PaintArgs) -> ColorU8 {
	white := ColorU8{255, 255, 255, 255}
	pt := p.painter
	if pt == nil do return white
	if pt.colors[.Fill] != nil || pt.colors[.FillHover] != nil || pt.colors[.FillActive] != nil {
		return _paint_state_fill(p, white)
	}
	return white
}

_text_ellipsize :: proc(d: ^DrawContext, text: string, style: TextStyle, max_w: f32, alloc: runtime.Allocator) -> string {
	ELLIPSIS :: "..."
	ew := draw_measure_text(d, ELLIPSIS, style).x
	if max_w <= ew do return ELLIPSIS
	budget := max_w - ew
	// Collect UTF-8 rune end offsets so binary search never splits a multibyte rune
	ends := make([dynamic]int, 0, len(text), alloc)
	for i := 0; i < len(text); {
		_, size := utf8.decode_rune_in_string(text[i:])
		if size <= 0 do size = 1
		i += size
		append(&ends, i)
	}
	lo, hi := 0, len(ends)
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if draw_measure_text(d, text[:ends[mid - 1]], style).x <= budget {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	if lo == 0 do return ELLIPSIS
	return fmt.aprintf("%s%s", strings.trim_right_space(text[:ends[lo - 1]]), ELLIPSIS, allocator = alloc)
}

_text_wrap_lines :: proc(d: ^DrawContext, text: string, style: TextStyle, max_w: f32, alloc: runtime.Allocator) -> []string {
	lines := make([dynamic]string, 0, 4, alloc)
	if text == "" {
		append(&lines, "")
		return lines[:]
	}
	rest := text
	for {
		nl := strings.index_byte(rest, '\n')
		para := rest if nl < 0 else rest[:nl]
		if max_w <= 0 || para == "" || draw_measure_text(d, para, style).x <= max_w {
			append(&lines, para)
		} else {
			line_start := 0
			line_end := 0
			i := 0
			for i < len(para) {
				// Skip leading spaces at start of a wrapped line
				if line_end == line_start {
					for i < len(para) && para[i] == ' ' do i += 1
					line_start = i
					line_end = i
					if i >= len(para) do break
				}
				word_start := i
				for i < len(para) && para[i] != ' ' do i += 1
				word_end := i
				candidate := para[line_start:word_end]
				if draw_measure_text(d, candidate, style).x <= max_w {
					line_end = word_end
					for i < len(para) && para[i] == ' ' do i += 1
				} else if line_end > line_start {
					append(&lines, para[line_start:line_end])
					line_start = word_start
					line_end = word_start
					i = word_start
				} else {
					// Single word wider than max_w: break on rune boundaries
					cut := word_start
					for cut < word_end {
						_, rsz := utf8.decode_rune_in_string(para[cut:word_end])
						if rsz <= 0 do rsz = 1
						next := cut + rsz
						if cut > word_start && draw_measure_text(d, para[word_start:next], style).x > max_w do break
						cut = next
					}
					append(&lines, para[word_start:cut])
					line_start = cut
					line_end = cut
					i = cut
				}
			}
			if line_end > line_start do append(&lines, para[line_start:line_end])
		}
		if nl < 0 do break
		rest = rest[nl + 1:]
	}
	return lines[:]
}

_draw_text_fitted :: proc(d: ^DrawContext, text: string, rect: RectF32, style: TextStyle, align: AlignX, overflow: TextOverflow) {
	if text == "" || rect.w <= 0 do return
	sz := draw_measure_text(d, text, style)
	if sz.x <= rect.w {
		x := rect.x + (rect.w - sz.x) * _align_factor(int(align))
		draw_text(d, text, {x, rect.y}, style)
		return
	}
	draw_push_scissor(d, rect)
	if overflow == .Ellipsis {
		alloc := d.plugin.host.frame_allocator if (d.plugin != nil && d.plugin.host != nil) else context.temp_allocator
		shown := _text_ellipsize(d, text, style, rect.w, alloc)
		draw_text(d, shown, {rect.x, rect.y}, style)
	} else {
		draw_text(d, text, {rect.x, rect.y}, style)
	}
	draw_pop_scissor(d)
}

paint_label :: proc(d: ^DrawContext, p: ^PaintArgs) {
	style := p.text_style
	if p.painter != nil {
		if pinned, ok := p.painter.colors[.Text].?; ok do style.color = pinned
	}
	_draw_text_fitted(d, p.text, {0, 0, p.size.x, p.size.y}, style, p.text_align, p.theme.text_overflow)
}

paint_text :: proc(d: ^DrawContext, p: ^PaintArgs) {
	style := p.text_style
	if p.painter != nil {
		if pinned, ok := p.painter.colors[.Text].?; ok do style.color = pinned
	}
	td, has_td := p.widget_data.(TextPaintData)
	if !has_td || td.overflow != .Wrap {
		ov := td.overflow if has_td else p.theme.text_overflow
		_draw_text_fitted(d, p.text, {0, 0, p.size.x, p.size.y}, style, p.text_align, ov)
		return
	}
	line_h := draw_measure_text(d, " ", style).y
	y: f32
	for line in td.lines {
		if line != "" {
			w := draw_measure_text(d, line, style).x
			x := math.max(p.size.x - w, 0) * _align_factor(int(p.text_align))
			draw_text(d, line, {x, y}, style)
		}
		y += line_h
	}
}

paint_button :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_button(d, p, p.theme.control_bg)
}

paint_momentary_button :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_button(d, p, color_u8_lerp(p.theme.control_bg, p.theme.accent, p.value_t))
}

// nothing until hovered, FillSelected when selected
paint_selectable :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	fill: ColorU8
	if .Selected in p.state {
		fill = _hovered(p, paint_get_color(t, pt, .FillSelected, t.popup_bg))
	} else {
		fill = paint_get_color(t, pt, .FillHover, t.popup_bg)
		fill.a = u8(f32(fill.a) * p.hover_t)
	}
	if fill.a > 0 do draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = fill}, t.radius * 0.5)
	text_h := draw_measure_text(d, p.text, p.text_style).y
	style := p.text_style
	style.color = paint_get_color(t, pt, .Text, t.popup_bg)
	_draw_text_fitted(d, p.text, {t.pad, (p.size.y - text_h) * 0.5, p.size.x - t.pad * 2, text_h}, style, .Left, t.text_overflow)
}

_hovered :: proc(p: ^PaintArgs, base: ColorU8) -> ColorU8 {
	return color_u8_lerp(base, _mix(base, p.theme.text, p.theme.hover_mix), p.hover_t)
}

_paint_button :: proc(d: ^DrawContext, p: ^PaintArgs, fill: ColorU8) {
	t, pt := p.theme, p.painter
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = _paint_state_fill(p, fill),
		border = paint_get_color(t, pt, .Border, fill),
		border_width = t.border_width,
	}, t.radius)
	text_color := paint_get_color(t, pt, .Text, fill)
	style := p.text_style
	style.color = text_color
	text_size := draw_measure_text(d, p.text, style)
	if p.icon.image == 0 {
		_draw_text_fitted(d, p.text, {t.pad, (p.size.y - text_size.y) * 0.5, p.size.x - t.pad * 2, text_size.y}, style, .Center, t.text_overflow)
		return
	}
	isz := icon_size(d.plugin, p.icon)
	gap := t.gap if p.text != "" else 0
	avail := p.size.x - t.pad * 2
	if isz.x + gap + text_size.x <= avail {
		x := (p.size.x - isz.x - gap - text_size.x) * 0.5
		draw_icon(d, p.icon, {x, (p.size.y - isz.y) * 0.5, isz.x, isz.y}, text_color)
		draw_text(d, p.text, {x + isz.x + gap, (p.size.y - text_size.y) * 0.5}, style)
	} else {
		x := t.pad
		draw_icon(d, p.icon, {x, (p.size.y - isz.y) * 0.5, isz.x, isz.y}, text_color)
		_draw_text_fitted(d, p.text, {x + isz.x + gap, (p.size.y - text_size.y) * 0.5, avail - isz.x - gap, text_size.y}, style, .Left, t.text_overflow)
	}
}

// lo is along the value axis from the zero end, thick is centered across it
_slider_rect :: proc(p: ^PaintArgs, lo, length, thick: f32) -> RectF32 {
	if p.orientation == .Vertical do return {(p.size.x - thick) / 2, p.size.y - lo - length, thick, length}
	return {lo, (p.size.y - thick) / 2, length, thick}
}

paint_slider :: proc(d: ^DrawContext, p: ^PaintArgs) {
	RAIL_W :: 4
	t, pt := p.theme, p.painter
	length := p.size.y if p.orientation == .Vertical else p.size.x
	thumb := math.min(_painter_size(pt, DEFAULT_THEME.slider.size).x, length)
	travel := length - thumb
	pos := p.value * travel
	draw_rect(d, _slider_rect(p, thumb / 2, travel, RAIL_W), {
		fill = paint_get_color(t, pt, .Track, t.accent),
		border = paint_get_color(t, pt, .Border, t.accent),
		border_width = 0.8,
	}, RAIL_W / 2)
	fill := paint_get_color(t, pt, .Fill, t.accent)
	if .Bipolar in p.state {
		mid := travel * 0.5
		lo, hi := min(mid, pos), max(mid, pos)
		if hi - lo > 0.5 do draw_rect(d, _slider_rect(p, thumb / 2 + lo, hi - lo, RAIL_W), {fill = fill}, RAIL_W / 2)
	} else if pos > 0 {
		draw_rect(d, _slider_rect(p, thumb / 2, pos, RAIL_W), {fill = fill}, RAIL_W / 2)
	}
	if .Modulated in p.state {
		mpos := p.modulation_value * travel
		lo, hi := min(pos, mpos), max(pos, mpos)
		if hi - lo > 0.5 do draw_rect(d, _slider_rect(p, thumb / 2 + lo, hi - lo, RAIL_W), {fill = t.text}, RAIL_W / 2)
	}
	draw_rect(d, _slider_rect(p, pos, thumb, thumb), {
		fill = _paint_state_fill(p, t.accent),
		border = paint_get_color(t, pt, .FillActive, t.accent),
		border_width = 0.5,
	}, thumb / 2)
}

paint_knob :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	arc := pt.params.(KnobArc) or_else DEFAULT_KNOB_ARC
	color := _paint_state_fill(p, t.accent)
	center := p.size * 0.5
	radius := min(p.size.x, p.size.y) * 0.5 - arc.arc_width
	draw_arc(d, center, radius, arc.start_angle, arc.start_angle + arc.sweep, arc.track_width, {fill = paint_get_color(t, pt, .Track, t.accent)})
	angle := arc.start_angle + p.value * arc.sweep
	if .Bipolar in p.state {
		mid := arc.start_angle + arc.sweep * 0.5
		if abs(angle - mid) > 0.005 do draw_arc(d, center, radius, min(mid, angle), max(mid, angle), arc.arc_width, {fill = color})
	} else if p.value > 0.001 {
		draw_arc(d, center, radius, arc.start_angle, angle, arc.arc_width, {fill = color})
	}
	if .Modulated in p.state {
		mod_angle := arc.start_angle + p.modulation_value * arc.sweep
		if abs(mod_angle - angle) > 0.005 do draw_arc(d, center, radius, min(angle, mod_angle), max(angle, mod_angle), arc.arc_width * 0.65, {fill = t.text})
	}
	dir := Vec2f{math.cos(angle), math.sin(angle)}
	draw_line(d, center + dir * 2, center + dir * (radius - arc.arc_width - 4), arc.track_width, {fill = color})
	if p.steps < 1 || p.steps > 24 || radius <= arc.arc_width do return
	for i in 0..=p.steps {
		a := arc.start_angle + f32(i) / f32(p.steps) * arc.sweep
		draw_circle(d, center + Vec2f{math.cos(a), math.sin(a)} * (radius - arc.arc_width), 1.2, {fill = paint_get_color(t, pt, .Track, t.accent)})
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
	draw_image(d, fs.image, {0, 0, p.size.x, p.size.y}, uv, _paint_image_tint(p))
}

paint_number_box :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = _paint_state_fill(p, t.inset_bg),
		border = paint_get_color(t, pt, .Border, t.control_bg),
		border_width = t.border_width,
	}, t.radius)
	style := p.text_style
	style.color = paint_get_color(t, pt, .Text, t.text)
	text_h := draw_measure_text(d, p.text, style).y
	_draw_text_fitted(d, p.text, {t.pad * 0.5, (p.size.y - text_h) * 0.5, p.size.x - t.pad, text_h}, style, .Center, t.text_overflow)
}

paint_toggle :: proc(d: ^DrawContext, p: ^PaintArgs) {
	MARGIN :: 3
	t, pt := p.theme, p.painter
	r := p.size.y / 2
	fill := color_u8_lerp(paint_get_color(t, pt, .Track, t.accent), paint_get_color(t, pt, .Fill, t.accent), p.value_t)
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = fill}, r)
	if r > MARGIN do draw_circle(d, {r + math.max(p.size.x - p.size.y, 0) * p.value_t, r}, r - MARGIN, {fill = t.text_on_accent})
}

paint_toggle_checkbox :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	s := math.min(p.size.x, p.size.y)
	o := Vec2f{0, (p.size.y - s) * 0.5}
	on := paint_get_color(t, pt, .Fill, t.accent)
	draw_rect(d, {o.x, o.y, s, s}, {
		fill = color_u8_lerp(_hovered(p, t.inset_bg), on, p.value_t),
		border = color_u8_lerp(paint_get_color(t, pt, .Border, t.inset_bg), on, p.value_t),
		border_width = t.border_width,
	}, s * 0.2)
	mark := t.text_on_accent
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
	on := paint_get_color(t, pt, .Fill, t.accent)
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
	fill := color_u8_lerp(_hovered(p, t.control_bg), paint_get_color(t, pt, .Fill, t.accent), p.value_t)
	draw_circle(d, c, r, {fill = fill, border = paint_get_color(t, pt, .Border, t.control_bg), border_width = t.border_width})
	sym := color_u8_lerp(t.text_dim, t.text_on_accent, p.value_t)
	sr, w := r * 0.45, math.max(r * 0.12, 1)
	top := f32(3 * math.PI / 2)
	draw_arc(d, c, sr, top + GAP, top + 2 * math.PI - GAP, w, {fill = sym})
	draw_line(d, c - Vec2f{0, sr * 1.25}, c - Vec2f{0, sr * 0.25}, w, {fill = sym})
}

paint_drop_down :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	fill := t.control_bg
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {
		fill = _paint_state_fill(p, fill),
		border = paint_get_color(t, pt, .Border, fill),
		border_width = t.border_width,
	}, t.radius)
	text_color := paint_get_color(t, pt, .Text, fill)
	style := p.text_style
	style.color = text_color
	text_h := draw_measure_text(d, p.text, style).y
	cs := t.control_h / 3
	_draw_text_fitted(d, p.text, {t.pad, (p.size.y - text_h) * 0.5, p.size.x - t.pad * 2 - cs - t.gap, text_h}, style, .Left, t.text_overflow)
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
		draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = paint_get_color(t, pt, .FillSelected, t.popup_bg)}, t.radius * 0.5)
	}
	text_color := paint_get_color(t, pt, .Text, t.popup_bg)
	style := p.text_style
	style.color = text_color
	text_h := draw_measure_text(d, p.text, style).y
	x := t.pad * 1.5
	if p.icon.image != 0 {
		isz := icon_size(d.plugin, p.icon)
		draw_icon(d, p.icon, {t.pad * 0.75, (p.size.y - isz.y) * 0.5, isz.x, isz.y}, text_color)
		x = t.pad * 0.75 + isz.x + t.gap
	} else if .Selected in p.state {
		draw_circle(d, {t.pad * 0.75, p.size.y * 0.5}, style.size * 0.15, {fill = text_color})
	}
	_draw_text_fitted(d, p.text, {x, (p.size.y - text_h) * 0.5, p.size.x - x - t.pad, text_h}, style, .Left, t.text_overflow)
}

paint_segmented :: proc(d: ^DrawContext, p: ^PaintArgs) {
	_paint_box(d, p, p.theme.inset_bg)
}

// Fill when selected
paint_segment :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	selected := .Selected in p.state
	fill := _paint_state_fill(p, t.accent) if selected else _hovered(p, t.inset_bg)
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = fill}, math.max(t.radius - _segmented_inset(t), 0))
	style := p.text_style
	style.color = t.text_on_accent if selected else paint_get_color(t, pt, .Text, t.inset_bg)
	text_h := draw_measure_text(d, p.text, style).y
	_draw_text_fitted(d, p.text, {t.pad * 0.5, (p.size.y - text_h) * 0.5, p.size.x - t.pad, text_h}, style, .Center, t.text_overflow)
}

paint_radio :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	c := Vec2f{p.size.y, p.size.y} * 0.5
	r := p.size.y * 0.3
	ring := color_u8_lerp(t.text_dim, paint_get_color(t, pt, .Border, t.popup_bg), p.hover_t)
	draw_circle(d, c, r, {border = ring, border_width = t.border_width})
	if .Selected in p.state do draw_circle(d, c, r * 0.5, {fill = paint_get_color(t, pt, .Fill, t.accent)})
	style := p.text_style
	style.color = paint_get_color(t, pt, .Text, t.popup_bg)
	text_h := draw_measure_text(d, p.text, style).y
	_draw_text_fitted(d, p.text, {p.size.y, (p.size.y - text_h) * 0.5, p.size.x - p.size.y, text_h}, style, .Left, t.text_overflow)
}

paint_separator :: proc(d: ^DrawContext, p: ^PaintArgs) {
	color := p.theme.border_dim
	if p.painter != nil do color = p.painter.colors[.Border].? or_else color
	draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = color})
}

// title at the top left, Text recolors it
paint_section :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t := p.theme
	_paint_box(d, p, t.surface, t.border_dim)
	color := t.text_dim
	if p.painter != nil do color = p.painter.colors[.Text].? or_else color
	style := p.text_style
	style.color = color
	text_h := draw_measure_text(d, p.text, style).y
	_draw_text_fitted(d, p.text, {t.pad, t.pad * 0.5, p.size.x - t.pad * 2, text_h}, style, .Left, t.text_overflow)
}

paint_tab :: proc(d: ^DrawContext, p: ^PaintArgs) {
	t, pt := p.theme, p.painter
	hover := paint_get_color(t, pt, .FillHover, t.popup_bg)
	hover.a = u8(f32(hover.a) * p.hover_t)
	if hover.a > 0 do draw_rect(d, {0, 0, p.size.x, p.size.y}, {fill = hover}, t.radius * 0.5)
	text := paint_get_color(t, pt, .Text, t.popup_bg)
	if .Selected in p.state {
		draw_rect(d, {0, p.size.y - 2, p.size.x, 2}, {fill = paint_get_color(t, pt, .Fill, t.accent)})
	} else {
		text = color_u8_lerp(t.text_dim, text, p.hover_t)
	}
	style := p.text_style
	style.color = text
	text_h := draw_measure_text(d, p.text, style).y
	_draw_text_fitted(d, p.text, {t.pad * 0.5, (p.size.y - text_h) * 0.5, p.size.x - t.pad, text_h}, style, .Center, t.text_overflow)
}

// thumb from lo to hi of the track
paint_scrollbar :: proc(d: ^DrawContext, p: ^PaintArgs) {
	sd, ok := p.widget_data.(ScrollPaintData)
	if !ok do return
	vert := p.orientation == .Vertical
	length := p.size.y if vert else p.size.x
	thick := p.size.x if vert else p.size.y
	pos, thumb := _scroll_thumb(length, sd.lo, sd.hi)
	r := RectF32{0, pos, thick, thumb} if vert else RectF32{pos, 0, thumb, thick}
	draw_rect(d, r, {fill = _paint_state_fill(p, p.theme.text_dim)}, thick / 2)
}

// Multi-channel meter with dB ticks, held peaks, and clip latch indicator
paint_meter :: proc(d: ^DrawContext, p: ^PaintArgs) {
	md, ok := p.widget_data.(MeterPaintData)
	if !ok || len(md.levels) == 0 do return
	t, pt := p.theme, p.painter
	vert := p.orientation == .Vertical
	length := p.size.y if vert else p.size.x
	total_thick := p.size.x if vert else p.size.y
	n := len(md.levels)
	ch_gap :: f32(2)
	ch_thick := math.max((total_thick - ch_gap * f32(n - 1)) / f32(n), 1)
	fill := paint_get_color(t, pt, .Fill, t.accent)
	track := t.inset_bg
	if pt != nil do track = pt.colors[.Track].? or_else track
	border := paint_get_color(t, pt, .Border, t.inset_bg)
	clip_color := t.danger if t.danger.a > 0 else DEFAULT_THEME.danger
	db_span := md.max_db - md.min_db

	ch_rect :: proc(vert: bool, size: Vec2f, cross_lo, cross_w, main_lo, main_len: f32) -> RectF32 {
		if vert do return {cross_lo, size.y - main_lo - main_len, cross_w, main_len}
		return {main_lo, cross_lo, main_len, cross_w}
	}

	for i in 0 ..< n {
		cross := f32(i) * (ch_thick + ch_gap)
		draw_rect(d, ch_rect(vert, p.size, cross, ch_thick, 0, length), {fill = track, border = border, border_width = 0.5}, 2)
		if db_span > 0 {
			for db := math.ceil(md.min_db / 12) * 12; db < md.max_db; db += 12 {
				if db <= md.min_db do continue
				pos := (db - md.min_db) / db_span * length
				draw_rect(d, ch_rect(vert, p.size, cross, ch_thick, pos, 1), {fill = t.border_dim})
			}
		}
		level := md.levels[i]
		peak := md.peaks[i] if i < len(md.peaks) else 0
		clipped := md.clipped[i] if i < len(md.clipped) else false
		if level > 0 do draw_rect(d, ch_rect(vert, p.size, cross, ch_thick, 0, level * length), {fill = fill}, 2)
		if peak > 0 do draw_rect(d, ch_rect(vert, p.size, cross, ch_thick, math.max(peak * length - 2, 0), 2), {fill = clip_color if clipped else fill})
		if clipped do draw_rect(d, ch_rect(vert, p.size, cross, ch_thick, math.max(length - 4, 0), 4), {fill = clip_color}, 1)
	}
}

// Tests

@(test)
test_separator_crosses_its_parent :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fixed(200), ui_fixed(40))
	ui_separator(&ctx)
	_test_close_comp(&ctx)
	col := _test_open_comp(&ctx, ui_fixed(100), ui_fixed(80), .Vertical)
	ui_separator(&ctx)
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	v, h := row.first_child.calc_bounds, col.first_child.calc_bounds
	testing.expect(t, _approx(v.w, 1) && _approx(v.h, 40), "vertical line in a row")
	testing.expect(t, _approx(h.w, 100) && _approx(h.h, 1), "horizontal line in a column")
}

@(test)
test_section_pads_its_content :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.theme = DEFAULT_THEME
	content: ^Component
	if ui_section(&ctx, "", {w = ui_fixed(200)}) {
		content = ctx.current_component
		_test_leaf(&ctx, ui_fixed(50), ui_fixed(30))
	}

	_ui_layout_components(&ctx)

	box := content.parent.calc_bounds
	testing.expect(t, _approx(box.w, 200) && _approx(box.h, 50), "fixed width, fit height")
	testing.expect(t, _approx(content.calc_bounds.x - box.x, 10) && _approx(content.calc_bounds.w, 180), "content fills the box inside its padding")
}

@(test)
test_list_builds_only_visible_rows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	list := _test_open_comp(&ctx, ui_fixed(100), ui_fixed(100), .Vertical)
	list.layout.scroll = {.Y}
	s := _ui_scroll_state(&ctx, list.id)
	s.offset.y, s.view.y = 250, 100
	first, last := ui_list_get_visible_range(&ctx, 100, 20)
	rows: [dynamic]^Component
	defer delete(rows)
	for _ in first ..< last do append(&rows, _test_leaf(&ctx, ui_fixed(100), ui_fixed(20)))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, first == 12 && last == 18, "rows 12 to 17 cover 250 to 350")
	testing.expect_value(t, s.content.y, 2000)
	testing.expect_value(t, rows[0].calc_bounds.y, -10)
}

@(test)
test_scroll_thumb_keeps_a_minimum :: proc(t: ^testing.T) {
	pos, length := _scroll_thumb(100, 0.5, 0.75)
	testing.expect(t, _approx(pos, 50) && _approx(length, 25), "a quarter of the content halfway down")
	pos, length = _scroll_thumb(100, 0.99, 1)
	testing.expect(t, _approx(pos, 100 - _SCROLL_MIN_THUMB) && _approx(length, _SCROLL_MIN_THUMB), "short thumbs grow and still reach the end")
}

@(test)
test_meter_holds_its_peak :: proc(t: ^testing.T) {
	s: MeterState
	_meter_update(&s, 1, 0.1, 0.5)
	for _ in 0 ..< 10 do _meter_update(&s, 0, 0.1, 0.5)
	testing.expect(t, _approx(s.bar, 0.5) && s.peak == 1, "bar falls, peak holds")
	for _ in 0 ..< 10 do _meter_update(&s, 0, 0.1, 0.5)
	testing.expect(t, s.bar == 0 && s.peak < 1, "peak falls after the hold")
}

@(test)
test_stepped_drag_snaps_by_total_distance :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx := UIContext{theme = DEFAULT_THEME}
	v: f32
	bind := bind_f32(&v, 0, 1)
	bind.steps = 4
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	ui_edit_value(&ctx, s, &bind)
	for y in ([]f32{13, 11, 9, 7, 5, 3}) {
		s = _test_signal_frame(&ctx, {pos = {15, y}, down = {.Left}})
		ui_edit_value(&ctx, s, &bind)
	}
	testing.expect_value(t, v, 0)
	s = _test_signal_frame(&ctx, {pos = {15, -15}, down = {.Left}})
	ui_edit_value(&ctx, s, &bind)
	testing.expect_value(t, v, 0.25)
}

@(test)
test_meter_multi_channel_and_clip_reset :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug := PluginController{frame_dt = 0.05}
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}
	frame :: proc(ctx: ^UIContext, mouse: MouseState, levels: []f32) -> (comp: ^Component, reset: bool) {
		ctx.mouse = mouse
		_ui_hit_test(ctx)
		_test_init_ctx(ctx)
		reset = ui_meter(ctx, levels)
		comp = ctx.root.first_child
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	lvls := [2]f32{0.5, 1.2}
	comp, _ := frame(&ctx, {}, lvls[:])
	md := comp.paint_args.widget_data.(MeterPaintData)
	testing.expect(t, len(md.levels) == 2 && !md.clipped[0] && md.clipped[1] && .Clipped in comp.paint_args.state, "channel 1 latches clip")

	// Drop level below 0 dB: clip stays latched until clicked
	lvls = {0.25, 0.25}
	comp, _ = frame(&ctx, {}, lvls[:])
	testing.expect(t, .Clipped in comp.paint_args.state, "clip latch persists")

	// Click meter to reset clip latch
	frame(&ctx, {pos = {4, 10}, down = {.Left}, pressed = {.Left}}, lvls[:])
	reset: bool
	comp, reset = frame(&ctx, {pos = {4, 10}, released = {.Left}}, lvls[:])
	testing.expect(t, reset && .Clipped not_in comp.paint_args.state, "click resets clip latch")
}

@(test)
test_ui_size_reads_last_frame :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	sizes: [2]Vec2f
	oks: [2]bool
	for i in 0 ..< 2 {
		_test_init_ctx(&ctx)
		_test_open_comp(&ctx, ui_fixed(120), ui_fixed(40))
		sizes[i], oks[i] = ui_current_container_size(&ctx)
		_test_close_comp(&ctx)
		_ui_layout_components(&ctx)
		_ui_update_retained(&ctx)
	}
	testing.expect(t, !oks[0] && sizes[0] == {}, "first frame size is unknown")
	testing.expect(t, oks[1] && sizes[1] == {120, 40}, "second frame reports last frame size")
}

@(test)
test_popover_anchors_nests_and_dismisses :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	outer_open, inner_open: bool
	outer_pop, inner_pop: ^Component
	frame :: proc(ctx: ^UIContext, mouse: MouseState, keys: KeyState, outer_open, inner_open: ^bool) -> (btn, outer_pop, inner_pop: ^Component) {
		ctx.mouse = mouse
		ctx.keys = keys
		_ui_hit_test(ctx)
		_ui_update_popups(ctx)
		_test_init_ctx(ctx)
		btn = _test_open_comp(ctx, ui_fixed(60), ui_fixed(20))
		ui_make_interactive(ctx, btn)
		_test_close_comp(ctx)
		if ui_popover(ctx, outer_open, {side = .OutsideBottom}, {dir = .Vertical, w = ui_fixed(100), h = ui_fixed(80)}) {
			outer_pop = ctx.current_component
			inner_btn := _test_open_comp(ctx, ui_fixed(50), ui_fixed(20))
			ui_make_interactive(ctx, inner_btn)
			_test_close_comp(ctx)
			if ui_popover(ctx, inner_open, {side = .OutsideRight}, {dir = .Vertical, w = ui_fixed(60), h = ui_fixed(40)}) {
				inner_pop = ctx.current_component
			}
		}
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	// Open outer popover and verify it anchors below the sibling button
	outer_open = true
	btn: ^Component
	btn, outer_pop, _ = frame(&ctx, {}, {}, &outer_open, &inner_open)
	testing.expect(t, outer_open && outer_pop != nil, "outer popover opens")
	testing.expect(t, _approx(outer_pop.calc_bounds.x, btn.calc_bounds.x) && _approx(outer_pop.calc_bounds.y, btn.calc_bounds.y + btn.calc_bounds.h), "anchored below button")

	// Clicking inside outer popover keeps it open
	_, outer_pop, _ = frame(&ctx, {pos = {20, 40}, pressed = {.Left}}, {}, &outer_open, &inner_open)
	testing.expect(t, outer_open && outer_pop != nil, "click inside keeps popover open")

	// Open nested popover; clicking inside outer (outside inner) closes only inner
	inner_open = true
	_, outer_pop, inner_pop = frame(&ctx, {}, {}, &outer_open, &inner_open)
	testing.expect(t, outer_open && inner_open && inner_pop != nil && inner_pop.float_depth == 2, "nested popover opens one depth higher")
	_, outer_pop, inner_pop = frame(&ctx, {pos = {20, 80}, pressed = {.Left}}, {}, &outer_open, &inner_open)
	testing.expect(t, outer_open && !inner_open && inner_pop == nil, "clicking outer closes inner only")

	// Escape closes the remaining popover
	_, outer_pop, _ = frame(&ctx, {}, {pressed = {.Escape}}, &outer_open, &inner_open)
	testing.expect(t, !outer_open && outer_pop == nil, "escape closes popover")
}

@(test)
test_context_menu_opens_on_right_click_and_closes_on_item_click :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	frame :: proc(ctx: ^UIContext, mouse: MouseState) -> (menu: ^Component, item: ^Component, item_clicked: bool) {
		ctx.mouse = mouse
		_ui_hit_test(ctx)
		_ui_update_popups(ctx)
		_test_init_ctx(ctx)
		target := _test_open_comp(ctx, ui_fixed(100), ui_fixed(100))
		ui_make_interactive(ctx, target)
		_test_close_comp(ctx)
		if ui_context_menu(ctx) {
			menu = ctx.current_component
			item = _test_open_comp(ctx, ui_fixed(80), ui_fixed(24))
			if ui_make_interactive(ctx, item).clicked {
				_ui_close_enclosing_popup(ctx, item.parent)
				item_clicked = true
			}
			_test_close_comp(ctx)
		}
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	// Warm up target hitbox, then right-click at (40, 50)
	frame(&ctx, {})
	menu, item, _ := frame(&ctx, {pos = {40, 50}, pressed = {.Right}})
	testing.expect(t, menu != nil && _approx(menu.calc_bounds.x, 40) && _approx(menu.calc_bounds.y, 50), "context menu opens at mouse pos")

	// Press and release on item inside the menu
	ix := item.calc_bounds.x + 10
	iy := item.calc_bounds.y + 10
	menu, _, _ = frame(&ctx, {pos = {ix, iy}, down = {.Left}, pressed = {.Left}})
	testing.expect(t, menu != nil, "press on item keeps menu open")
	_, _, clicked := frame(&ctx, {pos = {ix, iy}, released = {.Left}})
	testing.expect(t, clicked, "release clicks item")
	menu, _, _ = frame(&ctx, {pos = {ix, iy}})
	testing.expect(t, menu == nil, "menu closed after item click")
}

@(test)
test_bindings_non_param :: proc(t: ^testing.T) {
	buf: [64]u8

	// f32 linear + bipolar
	val: f32 = 0
	bf := bind_f32(&val, -10, 10, default_value = 0, format = "%.1f")
	testing.expect(t, bf.bipolar && _approx(bf.default_value, 0.5), "linear bipolar default")
	testing.expect(t, _approx(bf.get(&bf), 0.5), "linear get")
	bf.set(&bf, 0.75)
	testing.expect(t, _approx(val, 5), "linear set")
	testing.expect_value(t, bf.format(&bf, 0, buf[:]), "-10.0")
	testing.expect_value(t, bf.format(&bf, 1, buf[:]), "10.0")
	n, ok := bf.parse(&bf, " -5.0 dB ")
	testing.expect(t, ok && _approx(n, 0.25), "parse leading float with trailing unit")
	_, ok = bf.parse(&bf, "abc")
	testing.expect(t, !ok, "invalid parse fails")

	// f32 log + skew curves
	freq: f32 = 200
	blog := bind_f32(&freq, 20, 2000, curve = .Log)
	blog.set(&blog, 0.5)
	testing.expect(t, _approx(freq, 200), "log midpoint is geometric mean")
	testing.expect(t, _approx(blog.get(&blog), 0.5), "log round-trip")

	db: f32 = -60
	bdb := bind_f32(&db, -60, 0, curve = .Skew, skew = 2)
	bdb.set(&bdb, 0.25)
	testing.expect(t, _approx(db, -30), "skew=2 taper at 0.25 is halfway")
	testing.expect(t, _approx(bdb.get(&bdb), 0.25), "skew round-trip")

	// int + choice
	iv := 2
	bi := bind_int(&iv, -2, 2, default_value = 0)
	testing.expect(t, bi.bipolar && bi.steps == 4 && _approx(bi.default_value, 0.5), "int metadata")
	bi.set(&bi, 0.25)
	testing.expect_value(t, iv, -1)
	testing.expect_value(t, bi.format(&bi, 0, buf[:]), "-2")
	n, ok = bi.parse(&bi, "1")
	testing.expect(t, ok && _approx(n, 0.75), "int parse")

	ch := 0
	labels := []string{"Clean", "Warm", "Drive"}
	bc := bind_choice(&ch, labels, default_value = 1)
	testing.expect(t, bc.steps == 2 && _approx(bc.default_value, 0.5), "choice metadata")
	bc.set(&bc, 1)
	testing.expect_value(t, ch, 2)
	testing.expect_value(t, bc.format(&bc, 0.5, buf[:]), "Warm")
	n, ok = bc.parse(&bc, "drive")
	testing.expect(t, ok && _approx(n, 1), "choice case-insensitive parse")

	// bool
	flag := false
	bb := bind_bool(&flag, default_value = true)
	testing.expect(t, bb.steps == 1 && bb.default_value == 1, "bool metadata")
	bb.set(&bb, 0.8)
	testing.expect(t, flag && bb.get(&bb) == 1, "bool set/get")
	testing.expect_value(t, bb.format(&bb, 0, buf[:]), "Off")
	testing.expect_value(t, bb.format(&bb, 1, buf[:]), "On")
	n, ok = bb.parse(&bb, "true")
	testing.expect(t, ok && n == 1, "bool parse true")
	n, ok = bb.parse(&bb, "off")
	testing.expect(t, ok && n == 0, "bool parse off")

	// enum
	Mode :: enum { Low, Mid, High }
	m := Mode.Low
	be := bind_enum(&m, default_value = .Mid)
	testing.expect(t, be.steps == 2 && _approx(be.default_value, 0.5), "enum metadata")
	be.set(&be, 1)
	testing.expect_value(t, m, Mode.High)
	testing.expect_value(t, be.format(&be, 0.5, buf[:]), "Mid")
	n, ok = be.parse(&be, "high")
	testing.expect(t, ok && _approx(n, 1), "enum parse by name")
}

@(test)
test_bind_param :: proc(t: ^testing.T) {
	TestParam :: enum { Gain, Mode, Locked }
	descs := [TestParam]b.ParamDescriptor{
		.Gain = {id = "gain", name = "Gain", min = -12, max = 12, default_value = 0, unit = .Decibel},
		.Mode = {id = "mode", name = "Mode", min = 0, max = 2, default_value = 1, step_count = 2, labels = {"A", "B", "C"}},
		.Locked = {id = "locked", name = "Locked", min = 0, max = 1, default_value = 0.5, flags = {.ReadOnly}},
	}
	vals := [3]f64{0, 1, 0.5}
	pv := b.ParamValues{values = vals[:]}

	EditLog :: struct {
		begins, ends, changes: int,
	}
	elog: EditLog
	api := b.HostApi{
		ctx = b.HostHandle(&elog),
		param_edit_start = proc(h: b.HostHandle, id: i32) { (^EditLog)(h).begins += 1 },
		param_edit_change = proc(h: b.HostHandle, id: i32, norm: f64) { (^EditLog)(h).changes += 1 },
		param_edit_end = proc(h: b.HostHandle, id: i32) { (^EditLog)(h).ends += 1 },
	}
	host := b.HostContext{param_descs = param_table(&descs), params = &pv, host_api = &api}
	plug := PluginController{host = &host}
	buf: [64]u8

	bg := bind_param(&plug, TestParam.Gain)
	testing.expect(t, bg.bipolar && !bg.read_only && bg.steps == 0 && _approx(bg.default_value, 0.5), "gain metadata")
	testing.expect_value(t, bg.param.?, ParamIndex(TestParam.Gain))
	bg.begin(&bg)
	bg.set(&bg, 0.75)
	bg.end(&bg)
	testing.expect(t, _approx(f32(vals[TestParam.Gain]), 6) && _approx(bg.get(&bg), 0.75), "gain set/get")
	testing.expect(t, elog.begins == 1 && elog.changes == 1 && elog.ends == 1, "edit gesture forwarded to host")
	testing.expect_value(t, bg.format(&bg, 0.75, buf[:]), "6.00 dB")
	n, ok := bg.parse(&bg, "-6 dB")
	testing.expect(t, ok && _approx(n, 0.25), "gain parse")

	bm := bind_param(&plug, TestParam.Mode)
	testing.expect(t, bm.steps == 2 && len(bm.labels) == 3, "list param metadata")
	testing.expect_value(t, bm.format(&bm, 1, buf[:]), "C")
	n, ok = bm.parse(&bm, "b")
	testing.expect(t, ok && _approx(n, 0.5), "list param parse")

	bl := bind_param(&plug, TestParam.Locked)
	testing.expect(t, bl.read_only, "read_only flag carried")
	bl.set(&bl, 1)
	testing.expect(t, _approx(f32(vals[TestParam.Locked]), 0.5), "read_only binding ignores set")
}

@(test)
test_edit_value_relative_fine_stepped_and_reset :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx := UIContext{theme = DEFAULT_THEME}
	val: f32 = 0.5
	bind := bind_f32(&val, 0, 1, default_value = 0.25)

	// Relative drag up 100px of 200px -> +0.5
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}})
	ui_edit_value(&ctx, s, &bind)
	s = _test_signal_frame(&ctx, {pos = {15, -85}, down = {.Left}})
	testing.expect(t, ui_edit_value(&ctx, s, &bind) && _approx(val, 1.0), "relative drag moves value")

	// Fine drag down 100px with Shift (0.1x) -> -0.05
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, modifiers = {.Shift}})
	testing.expect(t, ui_edit_value(&ctx, s, &bind) && _approx(val, 0.95), "fine modifier scales delta")
	s = _test_signal_frame(&ctx, {pos = {15, 15}, released = {.Left}})
	ui_edit_value(&ctx, s, &bind)

	// Double-click resets to default
	s = _test_signal_frame(&ctx, {pos = {15, 15}, double_clicked = {.Left}})
	testing.expect(t, ui_edit_value(&ctx, s, &bind) && _approx(val, 0.25), "double click resets")

	// ModClick resets to default
	val = 0.8
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Left}, pressed = {.Left}, modifiers = {_RESET_MOD}})
	testing.expect(t, ui_edit_value(&ctx, s, &bind) && _approx(val, 0.25), "mod click resets")

	// Read-only ignores drag and reset
	bind.read_only = true
	val = 0.6
	s = _test_signal_frame(&ctx, {pos = {15, 15}, double_clicked = {.Left}})
	testing.expect(t, !ui_edit_value(&ctx, s, &bind) && _approx(val, 0.6), "read_only ignores edits")
}

@(test)
test_edit_value_absolute_and_in_progress_edits_cleanup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	TestParam :: enum { Mix }
	descs := [TestParam]b.ParamDescriptor{
		.Mix = {id = "mix", name = "Mix", min = 0, max = 1, default_value = 0.5, description = "Wet/dry mix"},
	}
	vals := [1]f64{0.5}
	pv := b.ParamValues{values = vals[:]}
	EditLog :: struct { begins, ends: int }
	elog: EditLog
	api := b.HostApi{
		ctx = b.HostHandle(&elog),
		param_edit_start = proc(h: b.HostHandle, id: i32) { (^EditLog)(h).begins += 1 },
		param_edit_end = proc(h: b.HostHandle, id: i32) { (^EditLog)(h).ends += 1 },
	}
	host := b.HostContext{param_descs = param_table(&descs), params = &pv, host_api = &api, session_allocator = context.temp_allocator, frame_allocator = context.temp_allocator}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}
	bind := bind_param(&plug, TestParam.Mix)

	// Absolute horizontal slider over 10..110 (width 100, inset 10 -> travel 80)
	_ui_retained_get(&ctx, 1)^ = {key = 1, rect = {10, 10, 100, 20}, clip = {0, 0, 200, 200}, z = 1, interactive = true}
	ctx.mouse = {pos = {60, 15}, down = {.Left}, pressed = {.Left}}
	_ui_hit_test(&ctx)
	s := _ui_signal_rect(&ctx, 1, {10, 10, 100, 20}, false)
	ui_edit_value(&ctx, s, &bind, {orientation = .Horizontal, drag_mode = .Absolute, thumb_inset = 10})
	testing.expect(t, elog.begins == 1 && elog.ends == 0 && _approx(f32(vals[0]), 0.5), "absolute press begins edit at midpoint")

	// Move to right inset edge -> 1.0
	ctx.mouse = {pos = {100, 15}, down = {.Left}}
	_ui_hit_test(&ctx)
	s = _ui_signal_rect(&ctx, 1, {10, 10, 100, 20}, false)
	testing.expect(t, ui_edit_value(&ctx, s, &bind, {orientation = .Horizontal, drag_mode = .Absolute, thumb_inset = 10}) && _approx(f32(vals[0]), 1.0), "absolute drag reaches 1")

	// Owner disappears -> _ui_update_retained closes open edit
	_test_init_ctx(&ctx)
	_ui_layout_components(&ctx)
	_ui_update_retained(&ctx)
	testing.expect(t, elog.ends == 1 && len(ctx.in_progress_edits) == 0, "disappearing owner ends open edit")
}

@(test)
test_edit_value_wheel_and_scroll_arbitration :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	TestParam :: enum { Gain }
	descs := [TestParam]b.ParamDescriptor{
		.Gain = {id = "gain", name = "Gain", min = -12, max = 12, default_value = 0, description = "Output gain"},
	}
	vals := [1]f64{12} // already at upper limit
	pv := b.ParamValues{values = vals[:]}
	EditLog :: struct { begins, ends: int }
	elog: EditLog
	api := b.HostApi{
		ctx = b.HostHandle(&elog),
		param_edit_start = proc(h: b.HostHandle, id: i32) { (^EditLog)(h).begins += 1 },
		param_edit_end = proc(h: b.HostHandle, id: i32) { (^EditLog)(h).ends += 1 },
	}
	host := b.HostContext{param_descs = param_table(&descs), params = &pv, host_api = &api, session_allocator = context.temp_allocator, frame_allocator = context.temp_allocator}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}
	bind := bind_param(&plug, TestParam.Gain)

	// Hovered control at limit still consumes wheel
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, scroll_delta = {0, 40}})
	ui_edit_value(&ctx, s, &bind)
	testing.expect(t, ctx.wheel_consumed && elog.begins == 1 && elog.ends == 0, "hovered control consumes wheel even at limit")

	// Idle timeout closes wheel gesture
	ctx.now += 0.6
	_ui_edit_expire(&ctx)
	testing.expect(t, elog.ends == 1 && len(ctx.in_progress_edits) == 0, "idle timeout ends wheel gesture")

	// Wheel ignored while mouse button is held
	ctx.wheel_consumed = false
	vals[0] = 0
	s = _test_signal_frame(&ctx, {pos = {15, 15}, down = {.Right}, scroll_delta = {0, 40}})
	testing.expect(t, !ui_edit_value(&ctx, s, &bind) && !ctx.wheel_consumed, "wheel ignored while mouse button held")

	// Active scroll container holds wheel lock until pointer moves past threshold or 0.7s elapses
	ctx.wheel_scroll_id = 99
	ctx.wheel_scroll_pos = {15, 15}
	ctx.wheel_scroll_until = ctx.now + _WHEEL_SCROLL_LOCK_S
	s = _test_signal_frame(&ctx, {pos = {17, 15}, scroll_delta = {0, -40}})
	_ui_update_wheel_lock(&ctx)
	testing.expect(t, !ui_edit_value(&ctx, s, &bind) && !ctx.wheel_consumed, "scroll lock blocks control wheel")

	ctx.mouse.pos = {30, 15} // moved > 6px
	_ui_update_wheel_lock(&ctx)
	testing.expect_value(t, ctx.wheel_scroll_id, 0)

	// Auto paint wiring: Bipolar + Modulated + modulation_value
	param_set_display_modulation(&plug, TestParam.Gain, 0.25)
	_test_init_ctx(&ctx)
	comp := _test_open_comp(&ctx, ui_fixed(40), ui_fixed(40))
	cs := ui_make_interactive(&ctx, comp)
	ui_edit_value(&ctx, cs, &bind)
	_test_close_comp(&ctx)
	testing.expect(t, .Bipolar in comp.paint_args.state && .Modulated in comp.paint_args.state, "auto paint flags wired")
	testing.expect(t, _approx(comp.paint_args.modulation_value, 0.75), "modulation_value = norm + offset")
}

@(test)
test_last_widget_passive_and_popover_restore :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	open := true

	_test_init_ctx(&ctx)
	btn := _test_open_comp(&ctx, ui_fixed(60), ui_fixed(20))
	ui_make_interactive(&ctx, btn)
	_test_close_comp(&ctx)
	testing.expect(t, ctx.last_comp == btn, "interactive widget sets last_comp")

	if ui_popover(&ctx, &open, {side = .OutsideBottom}, {w = ui_fixed(80), h = ui_fixed(40)}) {
		inner := _test_open_comp(&ctx, ui_fixed(30), ui_fixed(20))
		ui_make_interactive(&ctx, inner)
		_test_close_comp(&ctx)
		testing.expect(t, ctx.last_comp == inner, "inside popover, last_comp is inner widget")
	}
	testing.expect(t, ctx.last_comp == btn, "closing popover restores anchor as last_comp")

	ui_set_next_float(&ctx, {side = .OutsideTop, anchor_to_last = true})
	if ui_panel(&ctx, {w = ui_fixed(60), h = ui_fixed(20)}) {
		inner := _test_open_comp(&ctx, ui_fixed(20), ui_fixed(20))
		ui_make_interactive(&ctx, inner)
		_test_close_comp(&ctx)
		testing.expect(t, ctx.last_comp == inner, "inside floating panel, last_comp is inner widget")
	}
	testing.expect(t, ctx.last_comp == btn, "closing floating panel restores outer last_comp")

	ui_set_next_float(&ctx, {align_x = .Right})
	fbtn := _test_open_comp(&ctx, ui_fixed(40), ui_fixed(20))
	ui_make_interactive(&ctx, fbtn)
	_test_close_comp(&ctx)
	testing.expect(t, ctx.last_comp == fbtn, "floating interactive leaf stays last_comp")

	ui_separator(&ctx)
	testing.expect(t, ctx.last_comp == nil && ctx.last_signal.id == 0, "passive widget clears last_comp")
}

@(test)
test_non_param_binding_edit_cleanup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	host := b.HostContext{session_allocator = context.temp_allocator, frame_allocator = context.temp_allocator}
	plug := PluginController{host = &host}
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}

	HookState :: struct { val: f32, begins, ends: int }
	hs: HookState
	bind := Binding{
		get = proc(bind: ^Binding) -> f32 { return (^HookState)(bind_data(bind, ^HookState)^).val },
		set = proc(bind: ^Binding, norm: f32) { (^HookState)(bind_data(bind, ^HookState)^).val = norm },
		begin = proc(bind: ^Binding) { (^HookState)(bind_data(bind, ^HookState)^).begins += 1 },
		end = proc(bind: ^Binding) { (^HookState)(bind_data(bind, ^HookState)^).ends += 1 },
	}
	bind_data(&bind, ^HookState)^ = &hs

	_ui_retained_get(&ctx, 1)^ = {key = 1, rect = {10, 10, 40, 40}, clip = {0, 0, 200, 200}, z = 1, interactive = true}
	ctx.mouse = {pos = {20, 20}, down = {.Left}, pressed = {.Left}}
	_ui_hit_test(&ctx)
	s := _ui_signal_rect(&ctx, 1, {10, 10, 40, 40}, false)
	ui_edit_value(&ctx, s, &bind)
	testing.expect(t, hs.begins == 1 && hs.ends == 0 && len(ctx.in_progress_edits) == 1, "non-param binding tracked")

	// Owner disappears -> cleanup calls end
	_test_init_ctx(&ctx)
	_ui_layout_components(&ctx)
	_ui_update_retained(&ctx)
	testing.expect(t, hs.ends == 1 && len(ctx.in_progress_edits) == 0, "disappearing owner ends non-param binding edit")
}

@(test)
test_label_explicit_body_overrides_default_role :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	draw: DrawContext
	_font_init(&draw.font_state, _font_ttf, context.temp_allocator)
	plug := PluginController{draw = &draw}
	draw.plugin = &plug
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}
	ctx.theme.default_text_role = .Small
	_test_init_ctx(&ctx)
	ui_label(&ctx, "Default")
	c_default := ctx.root.last_child
	ui_label(&ctx, "Explicit Body", .Body)
	c_body := ctx.root.last_child
	testing.expect_value(t, c_default.paint_args.text_style.size, theme_text_style(&ctx.theme, .Small).size)
	testing.expect_value(t, c_body.paint_args.text_style.size, theme_text_style(&ctx.theme, .Body).size)
}

@(test)
test_choice_segmented_aggregates_child_signals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	draw: DrawContext
	_font_init(&draw.font_state, _font_ttf, context.temp_allocator)
	plug := PluginController{draw = &draw}
	draw.plugin = &plug
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}
	val := 0
	labels := []string{"A", "B", "C"}
	frame :: proc(ctx: ^UIContext, val: ^int, labels: []string) {
		_test_init_ctx(ctx)
		ui_choice(ctx, bind_choice(val, labels), CHOICE_SEGMENTED)
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
	}

	// First frame builds layout & retained hitboxes
	frame(&ctx, &val, labels)

	// Right-click on the second segment
	row := ctx.root.first_child
	seg1 := row.first_child.next_sibling
	mid := Vec2f{seg1.calc_bounds.x + seg1.calc_bounds.w * 0.5, seg1.calc_bounds.y + seg1.calc_bounds.h * 0.5}
	ctx.mouse = {pos = mid, pressed = {.Right}}
	_ui_hit_test(&ctx)
	frame(&ctx, &val, labels)
	sig := ui_last_signal(&ctx)
	testing.expect(t, sig.hovered && sig.right_clicked, "segmented choice aggregates child hover and right_clicked")
}

@(test)
test_bind_zoom :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	prev := _active_plugin
	defer _active_plugin = prev
	_active_plugin.get_plugin_descriptor = proc() -> PluginDescriptor {
		return {view = {zoom_levels = {0 = 0.75, 1 = 1.0, 2 = 1.5, 3 = 2.0}}}
	}
	host := b.HostContext{frame_allocator = context.temp_allocator}
	plug := PluginController{host = &host, zoom = 1.0}
	bz := bind_zoom(&plug)
	testing.expect(t, bz.steps == 3 && len(bz.labels) == 4, "4 zoom levels -> 3 steps")
	testing.expect_value(t, bz.labels[1], "100%")
	testing.expect(t, _approx(bz.default_value, f32(1) / 3), "100% is default")
	testing.expect(t, _approx(bz.get(&bz), f32(1) / 3), "get matches current zoom")
	bz.set(&bz, 1)
	testing.expect(t, _approx(plug.pending_zoom, 2.0), "set queues pending zoom")
	n, ok := bz.parse(&bz, "150%")
	testing.expect(t, ok && _approx(n, f32(2) / 3), "parse label")
}

@(test)
test_wheel_consume_respects_axes_and_sibling_popovers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}

	// Horizontal wheel is not consumed by ui_edit_value (which only consumes Y)
	v: f32 = 0.5
	bind := bind_f32(&v, 0, 1)
	_test_signal_frame(&ctx, {pos = {15, 15}})
	s := _test_signal_frame(&ctx, {pos = {15, 15}, scroll_delta = {40, 0}})
	ui_edit_value(&ctx, s, &bind)
	testing.expect(t, !ctx.wheel_consumed && _approx(v, 0.5), "horizontal wheel left unconsumed for scroll containers")

	// Two sibling popovers on the same anchor do not collide
	open_a, open_b := true, false
	frame :: proc(ctx: ^UIContext, open_a, open_b: ^bool) -> (pop_a, pop_b: ^Component) {
		_ui_hit_test(ctx)
		_ui_update_popups(ctx)
		_test_init_ctx(ctx)
		btn := _test_open_comp(ctx, ui_fixed(60), ui_fixed(20))
		ui_make_interactive(ctx, btn)
		_test_close_comp(ctx)
		if ui_popover(ctx, open_a, {side = .OutsideBottom}, {w = ui_fixed(80), h = ui_fixed(40)}) {
			pop_a = ctx.current_component
		}
		if ui_popover(ctx, open_b, {side = .OutsideTop}, {w = ui_fixed(80), h = ui_fixed(40)}) {
			pop_b = ctx.current_component
		}
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}
	pop_a, pop_b := frame(&ctx, &open_a, &open_b)
	testing.expect(t, open_a && pop_a != nil && pop_b == nil && ctx.open_popup_count == 1, "closed sibling popover does not clear open popover from popup stack")
	ctx.keys = {pressed = {.Escape}}
	pop_a, pop_b = frame(&ctx, &open_a, &open_b)
	testing.expect(t, !open_a && pop_a == nil && pop_b == nil && ctx.open_popup_count == 0, "escape dismisses open popover instead of closed sibling resetting its state")
}

@(test)
test_text_ellipsize_and_wrap :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	draw: DrawContext
	_font_init(&draw.font_state, _font_ttf, context.temp_allocator)
	plug := PluginController{draw = &draw}
	draw.plugin = &plug
	ctx := UIContext{plugin = &plug, theme = DEFAULT_THEME}
	style := theme_text_style(&ctx.theme, .Small)

	// Ellipsis fits within budget and ends with "..."
	full := "A very long control label that must truncate cleanly"
	budget := draw_measure_text(&draw, "A very long...", style).x
	el := _text_ellipsize(&draw, full, style, budget, context.temp_allocator)
	testing.expect(t, strings.has_suffix(el, "...") && len(el) < len(full), "ellipsize shortens and appends ...")
	testing.expect(t, draw_measure_text(&draw, el, style).x <= budget + 0.5, "ellipsized text fits in budget")

	// ui_text wraps in _ui_wrap_pass and expands parent Fit height
	_test_init_ctx(&ctx)
	col := _test_open_comp(&ctx, ui_fixed(120), ui_fit(), .Vertical)
	ui_text(&ctx, "The quick brown fox jumps over the lazy dog\nSecond paragraph", .Small)
	tc := col.first_child
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	td := tc.paint_args.widget_data.(TextPaintData)
	line_h := draw_measure_text(&draw, " ", style).y
	testing.expect(t, len(td.lines) >= 3, "wraps into multiple lines plus explicit newline")
	testing.expect(t, _approx(tc.calc_bounds.h, f32(len(td.lines)) * line_h), "text height matches wrapped line count")
	testing.expect(t, _approx(col.calc_bounds.h, tc.calc_bounds.h), "fit parent grows to wrapped text height")
	for line in td.lines {
		testing.expect(t, draw_measure_text(&draw, line, style).x <= 120.5, "every wrapped line fits width")
	}
}
