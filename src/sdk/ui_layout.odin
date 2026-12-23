package sdk

import "base:intrinsics"
import "core:math"
import "core:testing"

// zero values are the defaults
Axis :: enum { X, Y }
LayoutDirection :: enum { Auto, Horizontal, Vertical, Stack, Grid } // auto resolves per container; stack overlaps children
LayoutDistribution :: enum { Packed, SpaceBetween, SpaceEvenly } // main axis, packed uses align
Orientation :: enum { Vertical, Horizontal }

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
	col_gap, row_gap: f32, // grid, 0 falls back to gap
	align_x: AlignX,
	align_y: AlignY,
	distribute: LayoutDistribution,
	wrap: bool, // horizontal containers wrap children into rows against solved width
	clip: bool, // scissors itself and its children, for drawing and hit testing
	scroll: bit_set[Axis], // wheel scrolls the content, clips like clip
	cols: int, // grid, filled row by row
	col_sizes: []AxisSizing, // grid, missing columns fit their widest child
	row_sizes: []AxisSizing, // grid, missing rows fit their tallest child
}

// inside aligns it within the anchor's padding, like an overlay
// outside places it past one edge of the anchor, like a popup aligned along that edge
FloatAnchor :: enum {
	Inside,
	OutsideBottom,
	OutsideTop,
	OutsideLeft,
	OutsideRight,
}

// placement of floating component relative to anchor
FloatPlacement :: struct {
	side: FloatAnchor,
	offset: Vec2f, // inside: nudge. outside: gap from the edge, plus nudge along it
	align_x: AlignX,
	align_y: AlignY,
	keep_side: bool, // outside: stay on side instead of flipping when clipped by root
	anchor_to_last: bool, // anchor to the previous interactive widget instead of parent
}

// set through ui_set_next_*, nil fields keep the widget's own values
ComponentOverrides :: struct {
	w, h: Maybe(AxisSizing),
	align_x: Maybe(AlignX),
	align_y: Maybe(AlignY),
	span: int,
	rect: Maybe(RectF32),
	float: Maybe(FloatPlacement),
	theme: ^Theme,
	paint_user: rawptr,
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
ui_aspect_height :: proc(ratio: f32, min: f32 = 0, max: f32 = 0) -> AxisSizing {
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

// Endpoint-round to physical pixels so siblings stay flush
_ui_snap_components_to_pixels :: proc(ctx: ^UIContext) {
	s := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer).scale_factor * view_zoom(ctx.plugin)
	it := _ui_iterate_pre_order(ctx)
	for c in _ui_next_pre_order(&it) {
		x0 := math.round(c.calc_bounds.x * s) / s
		y0 := math.round(c.calc_bounds.y * s) / s
		x1 := math.round((c.calc_bounds.x + c.calc_bounds.w) * s) / s
		y1 := math.round((c.calc_bounds.y + c.calc_bounds.h) * s) / s
		c.calc_bounds = {x0, y0, x1 - x0, y1 - y0}
	}
}

// Floating components escape their ancestors' clip
_ui_resolve_clips :: proc(ctx: ^UIContext) {
	it := _ui_iterate_pre_order(ctx)
	for c in _ui_next_pre_order(&it) {
		c.clip_rect = ctx.root.calc_bounds if c.parent == nil || c.floating else c.parent.clip_rect
		if c.layout.clip || c.layout.scroll != {} do c.clip_rect = rect_intersect(c.clip_rect, c.calc_bounds)
	}
}

// widths before heights so height can depend on width
_ui_layout_components :: proc(ctx: ^UIContext) {
	_ui_size_fit_pass(ctx, true)
	_ui_size_grow_pass(ctx, true)
	_ui_wrap_pass(ctx)
	_ui_size_fit_pass(ctx, false)
	_ui_size_grow_pass(ctx, false)
	_ui_position_components(ctx)
}

_out_of_flow :: proc(c: ^Component) -> bool {
	return c.floating || c.explicit_rect != nil
}

_ui_wrap_pass :: proc(ctx: ^UIContext) {
	d := ctx.plugin.draw if ctx.plugin != nil else nil
	alloc := ui_frame_allocator(ctx)
	it := _ui_iterate_pre_order(ctx)
	for c in _ui_next_pre_order(&it) {
		if d != nil {
			if td, ok := &c.paint_args.widget_data.(TextPaintData); ok && td.overflow == .Wrap {
				style := c.paint_args.text_style
				td.lines = _text_wrap_lines(d, c.paint_args.text, style, c.calc_bounds.w, alloc)
				line_h := draw_measure_text(d, " ", style).y
				c.layout.h = ui_fixed(f32(max(len(td.lines), 1)) * line_h)
			}
		}
		if c.layout.wrap && (c.layout.dir == .Horizontal || c.layout.dir == .Auto) {
			lo, hi := _axis_padding(c, true)
			avail_w := c.calc_bounds.w - lo - hi
			gap := _grid_gap(c, true)
			row_idx := 0
			row_w: f32
			has_child := false
			cit := _ui_iterate_children(c)
			for child in _ui_next_child(&cit) {
				if _out_of_flow(child) do continue
				cw := child.calc_bounds.w
				if has_child && row_w > 0 && row_w + gap + cw > avail_w {
					row_idx += 1
					row_w = cw
				} else {
					row_w += (gap if row_w > 0 else 0) + cw
				}
				child.wrap_row = row_idx
				has_child = true
			}
			c.wrap_row_count = row_idx + 1 if has_child else 0
		}
	}
}

_axis_sizing :: proc(c: ^Component, horiz: bool) -> AxisSizing {
	return c.layout.w if horiz else c.layout.h
}

_axis_size :: proc(c: ^Component, horiz: bool) -> ^f32 {
	return &c.calc_bounds.w if horiz else &c.calc_bounds.h
}

_axis_padding :: proc(c: ^Component, horiz: bool) -> (lo, hi: f32) {
	if horiz do return c.layout.padding.left, c.layout.padding.right
	return c.layout.padding.top, c.layout.padding.bottom
}

_clamp_sizing :: proc(size: f32, s: AxisSizing) -> f32 {
	size := size
	if s.min > 0 do size = math.max(size, s.min)
	if s.max > 0 do size = math.min(size, s.max)
	return size
}

_grow_weight :: proc(s: AxisSizing) -> f32 {
	return s.weight if s.weight > 0 else 1
}

_along :: proc(c: ^Component, horiz: bool) -> bool {
	if c.layout.dir == .Stack || c.layout.dir == .Grid do return false
	return (c.layout.dir == .Horizontal || c.layout.dir == .Auto) == horiz
}

_flow_count :: proc(c: ^Component) -> (n: int) {
	it := _ui_iterate_children(c)
	for child in _ui_next_child(&it) {
		if !_out_of_flow(child) do n += 1
	}
	return
}

// cols 0 takes the col_sizes count
_grid_cols :: proc(c: ^Component) -> int {
	return c.layout.cols if c.layout.cols > 0 else max(len(c.layout.col_sizes), 1)
}

_grid_gap :: proc(c: ^Component, horiz: bool) -> f32 {
	g := c.layout.col_gap if horiz else c.layout.row_gap
	return g if g != 0 else c.layout.gap
}

_grid_child_span :: proc(c: ^Component, cols: int) -> int {
	return clamp(c.col_span, 1, cols) if c.col_span > 1 else 1
}

_grid_next_cell :: proc(col, row: ^int, span, cols: int) -> (c_col, c_row: int) {
	if col^ > 0 && col^ + span > cols {
		col^ = 0
		row^ += 1
	}
	c_col, c_row = col^, row^
	col^ += span
	if col^ >= cols {
		col^ = 0
		row^ += 1
	}
	return
}

_grid_track_count :: proc(c: ^Component, horiz: bool) -> int {
	cols := _grid_cols(c)
	if horiz do return cols
	col, row, rows := 0, 0, 0
	it := _ui_iterate_children(c)
	for child in _ui_next_child(&it) {
		if _out_of_flow(child) do continue
		_, c_row := _grid_next_cell(&col, &row, _grid_child_span(child, cols), cols)
		rows = max(rows, c_row + 1)
	}
	return rows
}

_grid_track_sizing :: proc(c: ^Component, horiz: bool, t: int) -> AxisSizing {
	sizes := c.layout.col_sizes if horiz else c.layout.row_sizes
	return sizes[t] if t < len(sizes) else {}
}

// Reference row height for .Aspect in col_sizes (used before heights are solved)
_grid_aspect_col_ref_h :: proc(c: ^Component, col_idx: int) -> f32 {
	if len(c.layout.row_sizes) > 0 && c.layout.row_sizes[0].type == .Fixed do return c.layout.row_sizes[0].value
	if c.layout.h.type == .Fixed {
		rows := max(_grid_track_count(c, false), 1)
		lo, hi := _axis_padding(c, false)
		avail := c.layout.h.value - lo - hi - _grid_gap(c, false) * f32(rows - 1)
		return math.max(avail / f32(rows), 0)
	}
	cols := _grid_cols(c)
	col, row := 0, 0
	best: f32
	it := _ui_iterate_children(c)
	for child in _ui_next_child(&it) {
		if _out_of_flow(child) do continue
		span := _grid_child_span(child, cols)
		c_col, _ := _grid_next_cell(&col, &row, span, cols)
		if col_idx >= c_col && col_idx < c_col + span && child.layout.h.type == .Fixed {
			best = math.max(best, child.layout.h.value)
		}
	}
	return best
}

// Largest child in column or row t, or the track's fixed/aspect size
_grid_fit_track :: proc(ctx: ^UIContext, c: ^Component, horiz: bool, t: int) -> (size: f32) {
	s := _grid_track_sizing(c, horiz, t)
	if s.type == .Fixed do return s.value
	if s.type == .Percent do return s.min
	if s.type == .Aspect {
		if horiz {
			ref_h := _grid_aspect_col_ref_h(c, t)
			return _clamp_sizing(ref_h * s.value if s.value > 0 else 0, s)
		}
		col_w := _grid_tracks(ctx, c, true)
		ref_w := col_w[0] if len(col_w) > 0 else 0
		return _clamp_sizing(ref_w / s.value if s.value > 0 else 0, s)
	}
	cols := _grid_cols(c)
	col, row := 0, 0
	it := _ui_iterate_children(c)
	for child in _ui_next_child(&it) {
		if _out_of_flow(child) do continue
		span := _grid_child_span(child, cols)
		c_col, c_row := _grid_next_cell(&col, &row, span, cols)
		if horiz {
			if span == 1 && c_col == t do size = math.max(size, _axis_size(child, true)^)
		} else {
			if c_row == t do size = math.max(size, _axis_size(child, false)^)
		}
	}
	return _clamp_sizing(size, s)
}

// Columns or rows at the grid's current size. Grow tracks share what fixed and fit ones leave
_grid_tracks :: proc(ctx: ^UIContext, c: ^Component, horiz: bool) -> []f32 {
	tracks := make([]f32, _grid_track_count(c, horiz), ui_frame_allocator(ctx))
	lo, hi := _axis_padding(c, horiz)
	content := _axis_size(c, horiz)^ - lo - hi
	free := content - _grid_gap(c, horiz) * f32(max(len(tracks) - 1, 0))
	weights: f32
	for &size, t in tracks {
		s := _grid_track_sizing(c, horiz, t)
		size = _grid_fit_track(ctx, c, horiz, t)
		if s.type == .Percent do size = _clamp_sizing(s.value * content, s)
		if s.type == .Grow {
			weights += _grow_weight(s)
		} else {
			free -= size
		}
	}
	if weights == 0 do return tracks
	// pin at floor or max, then re-split
	frozen := make([]bool, len(tracks), ui_frame_allocator(ctx))
	for {
		space, weight_sum := free, f32(0)
		for size, t in tracks {
			s := _grid_track_sizing(c, horiz, t)
			if s.type != .Grow do continue
			if frozen[t] {
				space -= size
			} else {
				weight_sum += _grow_weight(s)
			}
		}
		if weight_sum == 0 do return tracks
		pinned := false
		for &size, t in tracks {
			s := _grid_track_sizing(c, horiz, t)
			if s.type != .Grow || frozen[t] do continue
			share := space * _grow_weight(s) / weight_sum
			if share < size {
				frozen[t], pinned = true, true
			} else if s.max > 0 && share > s.max {
				size = s.max
				frozen[t], pinned = true, true
			}
		}
		if pinned do continue
		for &size, t in tracks {
			s := _grid_track_sizing(c, horiz, t)
			if s.type == .Grow && !frozen[t] do size = space * _grow_weight(s) / weight_sum
		}
		return tracks
	}
}

_ui_content_size :: proc(ctx: ^UIContext, c: ^Component, horiz: bool) -> f32 {
	size: f32
	lo, hi := _axis_padding(c, horiz)
	if c.layout.dir == .Grid {
		n := _grid_track_count(c, horiz)
		gap := _grid_gap(c, horiz)
		for t in 0 ..< n do size += _grid_fit_track(ctx, c, horiz, t)
		if n > 1 do size += gap * f32(n - 1)
		if horiz {
			cols := _grid_cols(c)
			col, row := 0, 0
			it := _ui_iterate_children(c)
			for child in _ui_next_child(&it) {
				if _out_of_flow(child) do continue
				span := _grid_child_span(child, cols)
				_grid_next_cell(&col, &row, span, cols)
				if span > 1 do size = math.max(size, _axis_size(child, true)^)
			}
		}
		return size + lo + hi
	}
	if !horiz && c.layout.wrap && c.wrap_row_count > 0 {
		row_gap := _grid_gap(c, false)
		for r in 0 ..< c.wrap_row_count {
			rh: f32
			it := _ui_iterate_children(c)
			for child in _ui_next_child(&it) {
				if _out_of_flow(child) || child.wrap_row != r do continue
				rh = math.max(rh, child.calc_bounds.h)
			}
			size += rh
		}
		if c.wrap_row_count > 1 do size += row_gap * f32(c.wrap_row_count - 1)
		return size + lo + hi
	}
	along := _along(c, horiz)
	fit_parent := _axis_sizing(c, horiz).type == .Fit
	if horiz && c.layout.wrap && !fit_parent do along = false
	count: int
	it := _ui_iterate_children(c)
	for child in _ui_next_child(&it) {
		if _out_of_flow(child) do continue
		count += 1
		child_size := _axis_size(child, horiz)^
		if fit_parent {
			cs := _axis_sizing(child, horiz)
			scrolled := (Axis.X if horiz else .Y) in child.layout.scroll
			if cs.type == .Grow && scrolled {
				child_size = _clamp_sizing(_ui_content_size(ctx, child, horiz), cs)
			}
		}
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
_ui_size_fit_pass :: proc(ctx: ^UIContext, horiz: bool) {
	it := _ui_iterate_post_order(ctx)
	for c in _ui_next_post_order(&it) {
		if c == ctx.root do continue
		s := _axis_sizing(c, horiz)
		size: f32
		switch s.type {
		case .Fixed: size = s.value
		case .Fit: size = _clamp_sizing(_ui_content_size(ctx, c, horiz), s)
		case .Grow:
			// a scrolled axis grows to the space, not the content
			scrolled := (Axis.X if horiz else .Y) in c.layout.scroll
			size = _clamp_sizing(0 if scrolled else _ui_content_size(ctx, c, horiz), s)
		case .Percent: size = s.min
		case .Aspect:
			assert(!horiz, "aspect sizing is height only")
			size = _clamp_sizing(c.calc_bounds.w / s.value if s.value > 0 else 0, s)
		}
		_axis_size(c, horiz)^ = size
	}
}

_ui_size_grow_pass :: proc(ctx: ^UIContext, horiz: bool) {
	it := _ui_iterate_pre_order(ctx)
	for comp in _ui_next_pre_order(&it) {
		if comp.layout.dir == .Grid {
			_ui_size_grid_children(ctx, comp, horiz)
		} else {
			_ui_size_children_on_axis(comp, horiz)
		}
	}
}

// Growing children fill their cell (or spanned cells), floating ones the whole grid
_ui_size_grid_children :: proc(ctx: ^UIContext, comp: ^Component, horiz: bool) {
	tracks := _grid_tracks(ctx, comp, horiz)
	if horiz {
		comp.grid_col_w = tracks
	} else {
		comp.grid_row_h = tracks
	}
	lo, hi := _axis_padding(comp, horiz)
	content := _axis_size(comp, horiz)^ - lo - hi
	cols := _grid_cols(comp)
	gap := _grid_gap(comp, true)
	col, row := 0, 0
	it := _ui_iterate_children(comp)
	for c in _ui_next_child(&it) {
		if c.explicit_rect != nil do continue
		space := content
		if !c.floating {
			span := _grid_child_span(c, cols)
			c_col, c_row := _grid_next_cell(&col, &row, span, cols)
			if horiz {
				space = gap * f32(span - 1)
				for w in tracks[c_col : c_col + span] do space += w
			} else {
				space = tracks[c_row]
			}
		}
		s := _axis_sizing(c, horiz)
		if s.type == .Percent {
			_axis_size(c, horiz)^ = _clamp_sizing(s.value * space, s)
		} else if s.type == .Grow {
			_axis_size(c, horiz)^ = math.max(_axis_size(c, horiz)^, _clamp_sizing(space, s))
		}
	}
}

ScrollState :: struct {
	offset: Vec2f,
	content, view: Vec2f, // last layout
	gutter: Vec2f, // reserved scrollbar thickness from last frame (x = right for Y bar, y = bottom for X bar)
}

_ui_scroll_state :: proc(ctx: ^UIContext, id: Id) -> ^ScrollState {
	s, _ := ui_retained_state(ctx, ui_salt_id(id, _SALT_SCROLL), ScrollState)
	return s
}

_ui_find_component_by_id :: proc(ctx: ^UIContext, id: Id) -> ^Component {
	if id == 0 do return nil
	it := _ui_iterate_pre_order(ctx)
	for c in _ui_next_pre_order(&it) {
		if c.id == id do return c
	}
	return nil
}

// Updates scroll content/view metrics and chains wheel delta from innermost hovered scroll container outward
_ui_apply_wheel_scroll :: proc(ctx: ^UIContext) {
	it := _ui_iterate_pre_order(ctx)
	for c in _ui_next_pre_order(&it) {
		if c.layout.scroll == {} do continue
		s := _ui_scroll_state(ctx, c.id)
		for a in c.layout.scroll {
			i, horiz := int(a), a == .X
			s.content[i] = _ui_content_size(ctx, c, horiz)
			s.view[i] = _axis_size(c, horiz)^
		}
	}
	if !ctx.wheel_consumed && ctx.mouse.scroll_delta != {} {
		for a in Axis {
			i := int(a)
			rem := ctx.mouse.scroll_delta[i]
			if rem == 0 do continue
			target := _ui_find_component_by_id(ctx, ctx.scroll_target[a])
			for c := target; c != nil && rem != 0; c = c.parent {
				if !(a in c.layout.scroll) || c.disabled do continue
				s := _ui_scroll_state(ctx, c.id)
				max_off := math.max(s.content[i] - s.view[i], 0)
				old := clamp(s.offset[i], 0, max_off)
				next := clamp(old - rem, 0, max_off)
				used := old - next
				if used != 0 {
					s.offset[i] = next
					rem -= used
					ctx.wheel_scroll_id = c.id
					ctx.wheel_scroll_pos = ctx.mouse.pos
					ctx.wheel_scroll_until = ctx.now + _WHEEL_SCROLL_LOCK_S
				}
			}
		}
	}
	it = _ui_iterate_pre_order(ctx)
	for c in _ui_next_pre_order(&it) {
		if c.layout.scroll == {} do continue
		s := _ui_scroll_state(ctx, c.id)
		for a in c.layout.scroll {
			i := int(a)
			s.offset[i] = clamp(s.offset[i], 0, math.max(s.content[i] - s.view[i], 0))
		}
		c.scroll = s.offset
	}
}

// Each child aligned within its cell (or spanned cells)
_ui_place_grid_children :: proc(ctx: ^UIContext, comp: ^Component) {
	col_w := comp.grid_col_w
	row_h := comp.grid_row_h
	col_gap := _grid_gap(comp, true)
	row_gap := _grid_gap(comp, false)
	cols := len(col_w)
	col, row := 0, 0
	it := _ui_iterate_children(comp)
	for c in _ui_next_child(&it) {
		if _out_of_flow(c) do continue
		span := _grid_child_span(c, cols)
		c_col, c_row := _grid_next_cell(&col, &row, span, cols)
		x := comp.calc_bounds.x + comp.layout.padding.left
		y := comp.calc_bounds.y + comp.layout.padding.top
		for w in col_w[:c_col] do x += w + col_gap
		for h in row_h[:c_row] do y += h + row_gap
		cell_w := col_gap * f32(span - 1)
		for w in col_w[c_col : c_col + span] do cell_w += w
		cell_h := row_h[c_row]
		align_x := c.align_self_x.? or_else comp.layout.align_x
		align_y := c.align_self_y.? or_else comp.layout.align_y
		dx := cell_w - c.calc_bounds.w
		dy := cell_h - c.calc_bounds.h
		if .X in comp.layout.scroll do dx = math.max(dx, 0)
		if .Y in comp.layout.scroll do dy = math.max(dy, 0)
		c.calc_bounds.x = x + dx * _align_factor(int(align_x))
		c.calc_bounds.y = y + dy * _align_factor(int(align_y))
	}
}

_ui_place_wrap_children :: proc(ctx: ^UIContext, comp: ^Component) {
	col_gap := _grid_gap(comp, true)
	row_gap := _grid_gap(comp, false)
	pb := comp.calc_bounds
	pad := comp.layout.padding
	content_w := pb.w - pad.left - pad.right
	content_h := pb.h - pad.top - pad.bottom

	row_heights := make([]f32, comp.wrap_row_count, ui_frame_allocator(ctx))
	row_widths := make([]f32, comp.wrap_row_count, ui_frame_allocator(ctx))
	row_counts := make([]int, comp.wrap_row_count, ui_frame_allocator(ctx))
	it := _ui_iterate_children(comp)
	for c in _ui_next_child(&it) {
		if _out_of_flow(c) do continue
		r := c.wrap_row
		row_heights[r] = math.max(row_heights[r], c.calc_bounds.h)
		if row_counts[r] > 0 do row_widths[r] += col_gap
		row_widths[r] += c.calc_bounds.w
		row_counts[r] += 1
	}

	total_h: f32
	for rh in row_heights do total_h += rh
	if comp.wrap_row_count > 1 do total_h += row_gap * f32(comp.wrap_row_count - 1)
	dy := content_h - total_h
	if .Y in comp.layout.scroll do dy = math.max(dy, 0)
	y := pb.y + pad.top + math.max(dy, 0) * _align_factor(int(comp.layout.align_y))

	for r in 0 ..< comp.wrap_row_count {
		free := content_w - row_widths[r]
		if .X in comp.layout.scroll do free = math.max(free, 0)
		x := pb.x + pad.left
		spread: f32
		if free > 0 {
			switch comp.layout.distribute {
			case .Packed: x += free * _align_factor(int(comp.layout.align_x))
			case .SpaceBetween:
				if row_counts[r] > 1 do spread = free / f32(row_counts[r] - 1)
			case .SpaceEvenly:
				n := row_counts[r]
				even := (free + col_gap * f32(max(n - 1, 0))) / f32(n + 1)
				spread = math.max(even - col_gap, 0)
				x += even if even >= col_gap else free / 2
			}
		}
		cit := _ui_iterate_children(comp)
		for c in _ui_next_child(&cit) {
			if _out_of_flow(c) || c.wrap_row != r do continue
			align_y := c.align_self_y.? or_else comp.layout.align_y
			c.calc_bounds.x = x
			c.calc_bounds.y = y + (row_heights[r] - c.calc_bounds.h) * _align_factor(int(align_y))
			x += c.calc_bounds.w + col_gap + spread
		}
		y += row_heights[r] + row_gap
	}
}

_ui_size_children_on_axis :: proc(comp: ^Component, horiz: bool) {
	along := _along(comp, horiz)
	lo, hi := _axis_padding(comp, horiz)
	content := _axis_size(comp, horiz)^ - lo - hi

	it := _ui_iterate_children(comp)
	for c in _ui_next_child(&it) {
		if c.explicit_rect != nil do continue
		s := _axis_sizing(c, horiz)
		if s.type == .Percent {
			_axis_size(c, horiz)^ = _clamp_sizing(s.value * content, s)
		} else if s.type == .Grow && (c.floating || !along) {
			_axis_size(c, horiz)^ = math.max(_axis_size(c, horiz)^, _clamp_sizing(content, s))
		}
	}
	if !along || (horiz && comp.layout.wrap) do return

	// split leftover by weight, pin anything outside floor or max and re-split
	free := content
	count: int
	it = _ui_iterate_children(comp)
	for c in _ui_next_child(&it) {
		if _out_of_flow(c) do continue
		count += 1
		c.grow_frozen = false
		if _axis_sizing(c, horiz).type != .Grow do free -= _axis_size(c, horiz)^
	}
	if count > 1 do free -= comp.layout.gap * f32(count - 1)

	for {
		space := free
		weight_sum: f32
		it = _ui_iterate_children(comp)
		for c in _ui_next_child(&it) {
			s := _axis_sizing(c, horiz)
			if _out_of_flow(c) || s.type != .Grow do continue
			if c.grow_frozen {
				space -= _axis_size(c, horiz)^
			} else {
				weight_sum += _grow_weight(s)
			}
		}
		if weight_sum == 0 do return

		// unfrozen children still hold their floor
		pinned := false
		it = _ui_iterate_children(comp)
		for c in _ui_next_child(&it) {
			s := _axis_sizing(c, horiz)
			if _out_of_flow(c) || s.type != .Grow || c.grow_frozen do continue
			share := space * _grow_weight(s) / weight_sum
			if share < _axis_size(c, horiz)^ {
				c.grow_frozen = true
				pinned = true
			} else if s.max > 0 && share > s.max {
				_axis_size(c, horiz)^ = s.max
				c.grow_frozen = true
				pinned = true
			}
		}
		if pinned do continue

		it = _ui_iterate_children(comp)
		for c in _ui_next_child(&it) {
			s := _axis_sizing(c, horiz)
			if _out_of_flow(c) || s.type != .Grow || c.grow_frozen do continue
			_axis_size(c, horiz)^ = space * _grow_weight(s) / weight_sum
		}
		return
	}
}

_align_factor :: proc(align: int) -> f32 {
	return f32(align) * 0.5
}

// overflow stays pinned to the start
_ui_start_cursor :: proc(ctx: ^UIContext, c: ^Component) {
	c.cursor = {c.calc_bounds.x + c.layout.padding.left, c.calc_bounds.y + c.layout.padding.top}
	c.spread = 0
	if c.layout.dir == .Stack || c.layout.dir == .Grid do return
	horiz := c.layout.dir == .Horizontal || c.layout.dir == .Auto
	free := _axis_size(c, horiz)^ - _ui_content_size(ctx, c, horiz)
	if free <= 0 do return
	offset: f32
	switch c.layout.distribute {
	case .Packed:
		offset = free * _align_factor(int(c.layout.align_x) if horiz else int(c.layout.align_y))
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

_ui_position_components :: proc(ctx: ^UIContext) {
	_ui_apply_wheel_scroll(ctx)
	_ui_start_cursor(ctx, ctx.root)
	ctx.max_float_depth = 0
	it := _ui_iterate_pre_order(ctx)

	for c in _ui_next_pre_order(&it) {
		if c == ctx.root do continue
		parent := c.parent
		c.float_depth = parent.float_depth + 1 if c.floating else parent.float_depth
		ctx.max_float_depth = max(ctx.max_float_depth, c.float_depth)
		pb := parent.calc_bounds
		pad := parent.layout.padding
		content_w := pb.w - pad.left - pad.right
		content_h := pb.h - pad.top - pad.bottom

		if c.floating {
			anchor := c.float_anchor if c.float_anchor != nil else parent
			ab := anchor.calc_bounds
			apad := anchor.layout.padding
			acontent_w := ab.w - apad.left - apad.right
			acontent_h := ab.h - apad.top - apad.bottom
			f := c.float
			switch f.side {
			case .Inside: {
				c.calc_bounds.x = ab.x + apad.left + (acontent_w - c.calc_bounds.w) * _align_factor(int(f.align_x)) + f.offset.x
				c.calc_bounds.y = ab.y + apad.top + (acontent_h - c.calc_bounds.h) * _align_factor(int(f.align_y)) + f.offset.y
			}
			case .OutsideBottom, .OutsideTop, .OutsideLeft, .OutsideRight: {
				root := ctx.root.calc_bounds
				vertical := f.side == .OutsideBottom || f.side == .OutsideTop

				main_lo := ab.y if vertical else ab.x
				main_size := ab.h if vertical else ab.w
				self_size := c.calc_bounds.h if vertical else c.calc_bounds.w
				root_lo := root.y if vertical else root.x
				root_size := root.h if vertical else root.w
				gap := f.offset.y if vertical else f.offset.x

				pos_after := main_lo + main_size + gap
				pos_before := main_lo - self_size - gap
				fits_after := pos_after + self_size <= root_lo + root_size
				fits_before := pos_before >= root_lo
				prefer_after := f.side == .OutsideBottom || f.side == .OutsideRight

				pos := pos_after if prefer_after else pos_before
				if !f.keep_side {
					if prefer_after && !fits_after && fits_before do pos = pos_before
					if !prefer_after && !fits_before && fits_after do pos = pos_after
				}

				cross_lo := ab.x if vertical else ab.y
				cross_parent := ab.w if vertical else ab.h
				cross_self := c.calc_bounds.w if vertical else c.calc_bounds.h
				cross_align := int(f.align_x) if vertical else int(f.align_y)
				cross := cross_lo + (cross_parent - cross_self) * _align_factor(cross_align)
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
		} else if r, has_rect := c.explicit_rect.?; has_rect {
			c.calc_bounds.x = pb.x + pad.left + r.x
			c.calc_bounds.y = pb.y + pad.top + r.y
		} else if parent.layout.dir == .Grid || (parent.layout.wrap && parent.wrap_row_count > 0) {
			// placed with its siblings by _ui_place_grid_children or _ui_place_wrap_children
		} else if parent.layout.dir == .Stack {
			align_x := c.align_self_x.? or_else parent.layout.align_x
			align_y := c.align_self_y.? or_else parent.layout.align_y
			dx := content_w - c.calc_bounds.w
			dy := content_h - c.calc_bounds.h
			if .X in parent.layout.scroll do dx = math.max(dx, 0)
			if .Y in parent.layout.scroll do dy = math.max(dy, 0)
			c.calc_bounds.x = pb.x + pad.left + dx * _align_factor(int(align_x))
			c.calc_bounds.y = pb.y + pad.top + dy * _align_factor(int(align_y))
		} else if parent.layout.dir == .Horizontal || parent.layout.dir == .Auto {
			align := c.align_self_y.? or_else parent.layout.align_y
			dy := content_h - c.calc_bounds.h
			if .Y in parent.layout.scroll do dy = math.max(dy, 0)
			c.calc_bounds.x = parent.cursor.x
			c.calc_bounds.y = pb.y + pad.top + dy * _align_factor(int(align))
			parent.cursor.x += c.calc_bounds.w + parent.layout.gap + parent.spread
		} else {
			align := c.align_self_x.? or_else parent.layout.align_x
			dx := content_w - c.calc_bounds.w
			if .X in parent.layout.scroll do dx = math.max(dx, 0)
			c.calc_bounds.y = parent.cursor.y
			c.calc_bounds.x = pb.x + pad.left + dx * _align_factor(int(align))
			parent.cursor.y += c.calc_bounds.h + parent.layout.gap + parent.spread
		}
		if !c.floating {
			c.calc_bounds.x -= parent.scroll.x
			c.calc_bounds.y -= parent.scroll.y
		}

		_ui_start_cursor(ctx, c)
		if c.layout.dir == .Grid {
			_ui_place_grid_children(ctx, c)
		} else if c.layout.wrap && c.wrap_row_count > 0 {
			_ui_place_wrap_children(ctx, c)
		}
	}
}

// Tests

@(test)
test_fixed_children_horizontal :: proc(t: ^testing.T) {
	// Two fixed-size children in a horizontal parent
	ctx: UIContext
	_test_init_ctx(&ctx)
	parent := _test_open_comp(&ctx, {type = .Fit}, {type = .Fit}, .Horizontal, child_gaps = 10)
	a := _test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	b := _test_leaf(&ctx, {type = .Fixed, value = 80}, {type = .Fixed, value = 50})
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// Fit parent should wrap children: 100 + 10 gap + 80 = 190
	testing.expect(t, _approx(parent.calc_bounds.w, 190), "parent width")
	testing.expect(t, _approx(parent.calc_bounds.h, 50), "parent height")

	// Children positioned left to right
	testing.expect(t, _approx(a.calc_bounds.x, 0), "a.x")
	testing.expect(t, _approx(b.calc_bounds.x, 110), "b.x") // 100 + 10 gap
}

@(test)
test_grow_fills_parent :: proc(t: ^testing.T) {
	// One Grow child should fill the parent
	ctx: UIContext
	_test_init_ctx(&ctx)
	child := _test_leaf(&ctx, {type = .Grow}, {type = .Grow})

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(child.calc_bounds.w, 400), "child width")
	testing.expect(t, _approx(child.calc_bounds.h, 300), "child height")
}

@(test)
test_grow_distributes_evenly :: proc(t: ^testing.T) {
	// Two Grow children split parent evenly
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	a := _test_leaf(&ctx, {type = .Grow}, {type = .Fixed, value = 50})
	b := _test_leaf(&ctx, {type = .Grow}, {type = .Fixed, value = 50})

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 200), "a width")
	testing.expect(t, _approx(b.calc_bounds.w, 200), "b width")
	testing.expect(t, _approx(a.calc_bounds.x, 0), "a.x")
	testing.expect(t, _approx(b.calc_bounds.x, 200), "b.x")
}

@(test)
test_grow_with_fixed_sibling :: proc(t: ^testing.T) {
	// Fixed child + Grow child, Grow takes remaining space
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	ctx.root.layout.gap = 10
	fixed := _test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	grow := _test_leaf(&ctx, {type = .Grow}, {type = .Fixed, value = 50})

	_ui_layout_components(&ctx)

	// 400 - 100 fixed - 10 gap = 290
	testing.expect(t, _approx(fixed.calc_bounds.w, 100), "fixed width")
	testing.expect(t, _approx(grow.calc_bounds.w, 290), "grow width")
}

@(test)
test_padding :: proc(t: ^testing.T) {
	// Parent with padding, child positioned inset
	ctx: UIContext
	_test_init_ctx(&ctx)
	parent := _test_open_comp(&ctx, {type = .Fit}, {type = .Fit}, .Horizontal)
	parent.layout.padding = ui_pad(15)
	child := _test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// Fit + padding: 100 + 30 = 130
	testing.expect(t, _approx(parent.calc_bounds.w, 130), "parent width with padding")
	testing.expect(t, _approx(parent.calc_bounds.h, 80), "parent height with padding")
	// Child offset by padding
	testing.expect(t, _approx(child.calc_bounds.x, parent.calc_bounds.x + 15), "child x offset by padding")
	testing.expect(t, _approx(child.calc_bounds.y, parent.calc_bounds.y + 15), "child y offset by padding")
}

@(test)
test_vertical_layout :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Vertical
	ctx.root.layout.gap = 5
	a := _test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 30})
	b := _test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 40})

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.y, 0), "a.y")
	testing.expect(t, _approx(b.calc_bounds.y, 35), "b.y") // 30 + 5 gap
}

@(test)
test_grow_min_max_clamp :: proc(t: ^testing.T) {
	// Grow with min/max clamping
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	child := _test_leaf(&ctx, {type = .Grow, min = 50, max = 150}, {type = .Fixed, value = 50})

	_ui_layout_components(&ctx)

	// Parent is 400, but max clamps to 150
	testing.expect(t, _approx(child.calc_bounds.w, 150), "clamped to max")
}

@(test)
test_percent_of_parent :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	a := _test_leaf(&ctx, {type = .Percent, value = 0.5}, {type = .Percent, value = 0.25})

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 200), "50 percent of 400")
	testing.expect(t, _approx(a.calc_bounds.h, 75), "25 percent of 300")
}

@(test)
test_grow_weights :: proc(t: ^testing.T) {
	// Weighted Grow children split 1:3
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Horizontal
	a := _test_leaf(&ctx, {type = .Grow, weight = 1}, {type = .Fixed, value = 50})
	b := _test_leaf(&ctx, {type = .Grow, weight = 3}, {type = .Fixed, value = 50})

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 100), "weight 1 of 4")
	testing.expect(t, _approx(b.calc_bounds.w, 300), "weight 3 of 4")
}

@(test)
test_floating_skips_flow :: proc(t: ^testing.T) {
	// Floating child doesn't affect Fit sizing or flow, positions from parent origin
	ctx: UIContext
	_test_init_ctx(&ctx)
	parent := _test_open_comp(&ctx, {type = .Fit}, {type = .Fit}, .Horizontal, child_gaps = 10)
	a := _test_leaf(&ctx, {type = .Fixed, value = 100}, {type = .Fixed, value = 50})
	f := _test_open_comp(&ctx, {type = .Fixed, value = 30}, {type = .Fixed, value = 30})
	f.floating = true
	f.float.offset = {5, 6}
	_test_close_comp(&ctx)
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(parent.calc_bounds.w, 100), "fit parent ignores floating child")
	testing.expect(t, _approx(a.calc_bounds.x, 0), "in-flow child position unchanged")
	testing.expect(t, _approx(f.calc_bounds.x, 5), "floating x from parent origin plus offset")
	testing.expect(t, _approx(f.calc_bounds.y, 6), "floating y from parent origin plus offset")
}

// The anchor itself floats Inside so its position survives the positioning pass
_test_anchored_float :: proc(ctx: ^UIContext, side: FloatAnchor, keep_side: bool, anchor_bounds: RectF32, w, h: f32) -> ^Component {
	parent := _test_open_comp(ctx, {type = .Fixed, value = anchor_bounds.w}, {type = .Fixed, value = anchor_bounds.h})
	parent.floating = true
	parent.float.offset = {anchor_bounds.x, anchor_bounds.y}
	f := _test_open_comp(ctx, {type = .Fixed, value = w}, {type = .Fixed, value = h})
	f.floating = true
	f.float.side = side
	f.float.keep_side = keep_side
	_test_close_comp(ctx)
	_test_close_comp(ctx)

	_ui_layout_components(ctx)
	return f
}

@(test)
test_float_outside_bottom :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	f := _test_anchored_float(&ctx, .OutsideBottom, true, {50, 40, 100, 20}, 80, 60)

	testing.expect(t, _approx(f.calc_bounds.y, 60), "sits below the anchor")
	testing.expect(t, _approx(f.calc_bounds.x, 50), "left-aligned to the anchor border box")
}

@(test)
test_float_flips_up_when_clipped :: proc(t: ^testing.T) {
	// anchor near the bottom of a 300-tall root, popup too tall to fit below
	ctx: UIContext
	_test_init_ctx(&ctx)
	f := _test_anchored_float(&ctx, .OutsideBottom, false, {50, 260, 100, 20}, 80, 60)

	testing.expect(t, _approx(f.calc_bounds.y, 200), "flipped above the anchor")
}

@(test)
test_float_no_flip_stays_and_clamps :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	f := _test_anchored_float(&ctx, .OutsideBottom, true, {50, 260, 100, 20}, 80, 60)

	// 280 would overflow a 300-tall root, so the clamp pulls it back to 240
	testing.expect(t, _approx(f.calc_bounds.y, 240), "clamped into the root instead of flipping")
}

@(test)
test_float_outside_right_flips_left :: proc(t: ^testing.T) {
	// anchor near the right edge of a 400-wide root
	ctx: UIContext
	_test_init_ctx(&ctx)
	f := _test_anchored_float(&ctx, .OutsideRight, false, {330, 40, 40, 20}, 120, 50)

	testing.expect(t, _approx(f.calc_bounds.x, 210), "flipped to the left of the anchor")
	testing.expect(t, _approx(f.calc_bounds.y, 40), "top-aligned to the anchor on the cross axis")
}

@(test)
test_float_oversized_clamps_to_root_origin :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	f := _test_anchored_float(&ctx, .OutsideBottom, false, {50, 40, 100, 20}, 500, 400)

	testing.expect(t, _approx(f.calc_bounds.x, 0), "oversized float pinned to root x")
	testing.expect(t, _approx(f.calc_bounds.y, 0), "oversized float pinned to root y")
}

@(test)
test_zero_layout_fits_children_in_a_row :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	panel := ui_open_component(&ctx)
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	_test_leaf(&ctx, ui_fixed(60), ui_fixed(30))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(panel.calc_bounds.w, 100), "zero layout is a horizontal fit")
	testing.expect(t, _approx(panel.calc_bounds.h, 30), "fit height is the tallest child")
}

@(test)
test_parent_aligns_children_on_both_axes :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fixed(200), ui_fixed(100), .Horizontal, child_gaps = 10)
	row.layout.align_x = .Right
	row.layout.align_y = .Center
	a := _test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	b := _test_leaf(&ctx, ui_fixed(50), ui_fixed(60))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// 200 - (40 + 10 + 50) = 100 free on the main axis
	testing.expect(t, _approx(a.calc_bounds.x, 100), "main axis pushed to the end")
	testing.expect(t, _approx(b.calc_bounds.x, 150), "gap kept between aligned children")
	testing.expect(t, _approx(a.calc_bounds.y, 40), "cross axis centered")
	testing.expect(t, _approx(b.calc_bounds.y, 20), "cross axis centered per child")
}

@(test)
test_distribute_spreads_free_space :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	between := _test_open_comp(&ctx, ui_fixed(200), ui_fixed(20), child_gaps = 10)
	between.layout.distribute = .SpaceBetween
	a := _test_leaf(&ctx, ui_fixed(20), ui_fixed(20))
	_test_leaf(&ctx, ui_fixed(20), ui_fixed(20))
	c := _test_leaf(&ctx, ui_fixed(20), ui_fixed(20))
	_test_close_comp(&ctx)
	evenly := _test_open_comp(&ctx, ui_fixed(200), ui_fixed(20))
	evenly.layout.distribute = .SpaceEvenly
	d := _test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	e := _test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.x, 0) && _approx(c.calc_bounds.x, 180), "between: ends touch the edges")
	// 120 free over 3 slots
	x := evenly.calc_bounds.x
	testing.expect(t, _approx(d.calc_bounds.x - x, 40) && _approx(e.calc_bounds.x - x, 120), "evenly: equal space around")
}

@(test)
test_stack_overlaps_and_aligns :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	stack := _test_open_comp(&ctx, ui_fit(), ui_fit(), .Stack)
	stack.layout.align_x = .Center
	stack.layout.align_y = .Bottom
	big := _test_leaf(&ctx, ui_fixed(100), ui_fixed(60))
	small := _test_leaf(&ctx, ui_fixed(20), ui_fixed(10))
	fill := _test_leaf(&ctx, ui_grow(), ui_grow())
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(stack.calc_bounds.w, 100) && _approx(stack.calc_bounds.h, 60), "fits the largest child")
	testing.expect(t, _approx(big.calc_bounds.x, 0) && _approx(big.calc_bounds.y, 0), "big at origin")
	testing.expect(t, _approx(small.calc_bounds.x, 40) && _approx(small.calc_bounds.y, 50), "small aligned")
	testing.expect(t, _approx(fill.calc_bounds.w, 100) && _approx(fill.calc_bounds.h, 60), "grow fills both axes")
}

@(test)
test_aspect_height_follows_width :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fixed(300), ui_fit())
	a := _test_leaf(&ctx, ui_grow(), ui_aspect_height(2))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.h, 150), "300 wide at 2:1")
	testing.expect(t, _approx(row.calc_bounds.h, 150), "parent fits it")
}

@(test)
test_clip_limits_children_and_hit_test :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	clipper := _test_open_comp(&ctx, ui_fixed(50), ui_fixed(50))
	clipper.layout.clip = true
	inner := _test_leaf(&ctx, ui_fixed(80), ui_fixed(80))
	ui_set_next_float(&ctx, {})
	popup := _test_leaf(&ctx, ui_fixed(80), ui_fixed(80))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)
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
	_test_init_ctx(&ctx)
	grid := _test_open_comp(&ctx, ui_fit(), ui_fit(), .Grid, child_gaps = 10)
	grid.layout.cols = 2
	_test_leaf(&ctx, ui_fixed(30), ui_fixed(10))
	_test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(15))
	d := _test_leaf(&ctx, ui_fixed(20), ui_fixed(30))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// columns 40 and 50, rows 20 and 30
	testing.expect(t, _approx(grid.calc_bounds.w, 100) && _approx(grid.calc_bounds.h, 60), "fits its tracks")
	testing.expect(t, _approx(d.calc_bounds.x, 50) && _approx(d.calc_bounds.y, 30), "last cell")
}

@(test)
test_grid_grow_column_and_cell_align :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	grid := _test_open_comp(&ctx, ui_fixed(200), ui_fit(), .Grid)
	ui_set_layout(&ctx, grid, {dir = .Grid, w = ui_fixed(200), cols = 2, col_sizes = {ui_fit(), ui_grow()}, align_y = .Center})
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	a := _test_leaf(&ctx, ui_grow(), ui_fixed(10))
	_test_leaf(&ctx, ui_fixed(60), ui_fixed(20))
	b := _test_leaf(&ctx, ui_grow(), ui_fixed(10))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.x, 60) && _approx(a.calc_bounds.w, 140), "grow column takes the rest")
	testing.expect(t, _approx(a.calc_bounds.y, 5) && _approx(b.calc_bounds.y, 25), "centered in its row")
}

@(test)
test_grid_grow_columns_redistribute :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	grid := _test_open_comp(&ctx, ui_fixed(200), ui_fit(), .Grid)
	ui_set_layout(&ctx, grid, {dir = .Grid, w = ui_fixed(200), col_sizes = {ui_grow(max = 20), ui_grow(), ui_grow()}})
	a := _test_leaf(&ctx, ui_grow(), ui_fixed(10))
	b := _test_leaf(&ctx, ui_fixed(120), ui_fixed(10))
	c := _test_leaf(&ctx, ui_grow(), ui_fixed(10))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 20), "capped column")
	testing.expect(t, _approx(b.calc_bounds.x, 20) && _approx(c.calc_bounds.x, 140), "wide column keeps its content")
	testing.expect(t, _approx(c.calc_bounds.w, 60), "the rest goes to the last column")
}

@(test)
test_grow_scroll_takes_the_space_not_the_content :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	_test_open_comp(&ctx, ui_fixed(100), ui_fixed(100), .Horizontal)
	col := _test_open_comp(&ctx, ui_fixed(50), ui_grow(), .Vertical)
	col.layout.scroll = {.Y}
	_test_leaf(&ctx, ui_fixed(50), ui_fixed(300))
	_test_close_comp(&ctx)
	_test_close_comp(&ctx)
	_ui_layout_components(&ctx)
	testing.expect_value(t, col.calc_bounds.h, 100)
}

@(test)
test_scroll_clamps_to_content :: proc(t: ^testing.T) {
	ctx: UIContext
	frame :: proc(ctx: ^UIContext, delta: f32) -> (list, first: ^Component) {
		_test_init_ctx(ctx)
		list = _test_open_comp(ctx, ui_fixed(50), ui_fixed(100), .Vertical)
		list.layout.scroll = {.Y}
		first = _test_leaf(ctx, ui_fixed(50), ui_fixed(60))
		_test_leaf(ctx, ui_fixed(50), ui_fixed(60))
		_test_leaf(ctx, ui_fixed(50), ui_fixed(60))
		_test_close_comp(ctx)
		ctx.scroll_target[.Y] = list.id
		ctx.mouse.scroll_delta = {0, delta}
		_ui_layout_components(ctx)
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
	_test_init_ctx(&ctx)
	col := _test_open_comp(&ctx, ui_fixed(100), ui_fixed(200), .Vertical)
	col.layout.align_y = .Center
	col.layout.padding = {0, 20, 0, 0}
	a := _test_leaf(&ctx, ui_fixed(10), ui_fixed(80))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// content box is 180 tall starting at 20, child 80 tall
	testing.expect(t, _approx(a.calc_bounds.y, 70), "centered within the padded content box")
}

@(test)
test_overflow_stays_pinned_to_start :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fixed(50), ui_fixed(20))
	row.layout.align_x = .Center
	a := _test_leaf(&ctx, ui_fixed(80), ui_fixed(20))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.x, 0), "overflowing child not shifted before the start")
}

@(test)
test_next_overrides_win_over_widget_defaults :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	_test_open_comp(&ctx, ui_fixed(200), ui_fixed(200), .Vertical)
	ui_set_next_w(&ctx, ui_fixed(120))
	ui_set_next_align_x(&ctx, .Right)
	// widget writes its defaults after opening
	w := ui_open_component(&ctx)
	w.layout.w = ui_fixed(30)
	w.layout.h = ui_fixed(30)
	_test_close_comp(&ctx)
	plain := _test_leaf(&ctx, ui_fixed(30), ui_fixed(30))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(w.calc_bounds.w, 120), "next width replaces the widget default")
	testing.expect(t, _approx(w.calc_bounds.x, 80), "next align overrides the parent cross axis")
	testing.expect(t, _approx(plain.calc_bounds.x, 0), "override consumed by one component only")
	testing.expect(t, !ctx.next_pending, "nothing left pending")
}

@(test)
test_next_targets_outermost_of_composite :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	ui_set_next_h(&ctx, ui_fixed(90))
	outer := _test_open_comp(&ctx, ui_fit(), ui_fit(), .Vertical)
	inner := _test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(outer.calc_bounds.h, 90), "outer panel takes the override")
	testing.expect(t, _approx(inner.calc_bounds.h, 20), "inner parts keep their own sizing")
}

@(test)
test_next_float_takes_widget_out_of_flow :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	_test_open_comp(&ctx, ui_fixed(300), ui_fixed(100))
	_test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	ui_set_next_float(&ctx, {align_x = .Right, align_y = .Bottom, offset = {-5, -5}})
	f := _test_leaf(&ctx, ui_fixed(30), ui_fixed(30))
	b := _test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(f.calc_bounds.x, 265), "floated to the right edge plus offset")
	testing.expect(t, _approx(f.calc_bounds.y, 65), "floated to the bottom edge plus offset")
	testing.expect(t, _approx(b.calc_bounds.x, 50), "floated widget takes no flow space")
}

@(test)
test_grow_cross_axis_stretches_to_tallest_sibling :: proc(t: ^testing.T) {
	// two sections in a fit row, one taller, both grow vertically
	ctx: UIContext
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fit(), ui_fit(), .Horizontal, child_gaps = 10)
	short := _test_open_comp(&ctx, ui_fit(), ui_grow(), .Vertical)
	short.layout.align_y = .Bottom
	knob := _test_leaf(&ctx, ui_fixed(40), ui_fixed(60))
	_test_close_comp(&ctx)
	tall := _test_open_comp(&ctx, ui_fit(), ui_grow(), .Vertical)
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(60))
	_test_close_comp(&ctx)
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(row.calc_bounds.h, 80), "fit row counts grow children content")
	testing.expect(t, _approx(short.calc_bounds.h, 80), "short section stretched to the row")
	testing.expect(t, _approx(tall.calc_bounds.h, 80), "tall section keeps its content")
	testing.expect(t, _approx(knob.calc_bounds.y, 20), "level with the tall section last child")
}

@(test)
test_grow_floor_pins_and_redistributes :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	big := _test_open_comp(&ctx, ui_grow(), ui_fixed(10))
	_test_leaf(&ctx, ui_fixed(300), ui_fixed(10))
	_test_close_comp(&ctx)
	a := _test_leaf(&ctx, ui_grow(), ui_fixed(10))
	b := _test_leaf(&ctx, ui_grow(), ui_fixed(10))

	_ui_layout_components(&ctx)

	// even share 133 is below the 300 floor
	testing.expect(t, _approx(big.calc_bounds.w, 300), "pinned at its content")
	testing.expect(t, _approx(a.calc_bounds.w, 50), "rest split evenly")
	testing.expect(t, _approx(b.calc_bounds.w, 50), "rest split evenly")
	testing.expect(t, _approx(b.calc_bounds.x, 350), "positions follow")
}

@(test)
test_grow_max_pins_and_redistributes :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	a := _test_leaf(&ctx, ui_grow(max = 50), ui_fixed(10))
	b := _test_leaf(&ctx, ui_grow(), ui_fixed(10))
	c := _test_leaf(&ctx, ui_grow(), ui_fixed(10))

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 50), "capped at max")
	testing.expect(t, _approx(b.calc_bounds.w, 175), "remaining space re-split")
	testing.expect(t, _approx(c.calc_bounds.w, 175), "remaining space re-split")
}

@(test)
test_equal_grow_weights_split_evenly_despite_content :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	a := _test_open_comp(&ctx, ui_grow(), ui_fixed(10))
	_test_leaf(&ctx, ui_fixed(120), ui_fixed(10))
	_test_close_comp(&ctx)
	b := _test_leaf(&ctx, ui_grow(), ui_fixed(10))

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 200), "content below the share doesn't skew the split")
	testing.expect(t, _approx(b.calc_bounds.w, 200), "content below the share doesn't skew the split")
}

@(test)
test_spacers :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fixed(300), ui_fixed(20))
	_test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	ui_spacer(&ctx, 25)
	b := _test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	ui_spacer(&ctx)
	c := _test_leaf(&ctx, ui_fixed(50), ui_fixed(20))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(b.calc_bounds.x, 75), "fixed spacer on the main axis")
	testing.expect(t, _approx(c.calc_bounds.x, 250), "grow spacer pushes the rest to the end")
	testing.expect(t, _approx(row.calc_bounds.h, 20), "spacers add nothing on the cross axis")
}

@(test)
test_width_resolves_before_height :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	ctx.root.layout.dir = .Vertical
	p := _test_open_comp(&ctx, ui_grow(), ui_percent(0.5))
	c := _test_leaf(&ctx, ui_percent(0.25), ui_grow())
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(p.calc_bounds.w, 400), "parent grows across")
	testing.expect(t, _approx(p.calc_bounds.h, 150), "parent half the root height")
	testing.expect(t, _approx(c.calc_bounds.w, 100), "child percent of the grown width")
	testing.expect(t, _approx(c.calc_bounds.h, 150), "child grows on the cross axis")
}

@(test)
test_scroll_cross_axis_align_clamps_to_zero :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	col := _test_open_comp(&ctx, ui_fixed(100), ui_fixed(100), .Vertical)
	col.layout.scroll = {.X, .Y}
	col.layout.align_x = .Center
	wide := _test_leaf(&ctx, ui_fixed(200), ui_fixed(30))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(wide.calc_bounds.x, 0), "oversized child in scrolled container does not shift negative")
}

@(test)
test_scrolled_grow_inside_fit_uses_available_space :: proc(t: ^testing.T) {
	ctx: UIContext
	_test_init_ctx(&ctx)
	outer := _test_open_comp(&ctx, ui_fixed(100), ui_fit(max = 180), .Vertical)
	inner := _test_open_comp(&ctx, ui_grow(), ui_grow(min = 40), .Vertical)
	inner.layout.scroll = {.Y}
	_test_leaf(&ctx, ui_fixed(80), ui_fixed(500))
	_test_close_comp(&ctx)
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect_value(t, outer.calc_bounds.h, 180)
	testing.expect_value(t, inner.calc_bounds.h, 180)
}

@(test)
test_spacer_zero_in_stack_and_grid :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	stack := _test_open_comp(&ctx, ui_fit(), ui_fit(), .Stack)
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	ui_spacer(&ctx, 80)
	_test_close_comp(&ctx)

	grid := _test_open_comp(&ctx, ui_fit(), ui_fit(), .Grid)
	grid.layout.cols = 2
	_test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	ui_spacer(&ctx, 80)
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect_value(t, stack.calc_bounds.h, 20)
	testing.expect_value(t, grid.calc_bounds.h, 20)
}

@(test)
test_popup_closes_when_anchor_scrolls_away :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	plug: PluginController
	ctx := UIContext{plugin = &plug}
	open := true
	frame :: proc(ctx: ^UIContext, open: ^bool, scroll_delta: f32) -> (list, pop: ^Component) {
		ctx.mouse.scroll_delta = {0, scroll_delta}
		_ui_hit_test(ctx)
		_ui_update_popups(ctx)
		_test_init_ctx(ctx)
		list = _test_open_comp(ctx, ui_fixed(100), ui_fixed(60), .Vertical)
		list.layout.scroll = {.Y}
		btn := _test_open_comp(ctx, ui_fixed(60), ui_fixed(20))
		ui_make_interactive(ctx, btn)
		_test_close_comp(ctx)
		if ui_popover(ctx, open, {side = .OutsideBottom}, {w = ui_fixed(80), h = ui_fixed(40)}) {
			pop = ctx.current_component
		}
		_test_leaf(ctx, ui_fixed(60), ui_fixed(200))
		_test_close_comp(ctx)
		ctx.scroll_target[.Y] = list.id
		_ui_layout_components(ctx)
		_ui_resolve_clips(ctx)
		_ui_update_retained(ctx)
		return
	}

	_, pop := frame(&ctx, &open, 0)
	testing.expect(t, open && pop != nil, "popover opens while anchor is visible")
	// Scroll anchor (height 20) completely above the 60px viewport
	frame(&ctx, &open, -50)
	_, pop = frame(&ctx, &open, 0)
	testing.expect(t, !open && pop == nil, "popover closes once anchor scrolls out of clip rect")
}

@(test)
test_grid_row_sizes_and_separate_gaps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	grid := _test_open_comp(&ctx, ui_fixed(212), ui_fixed(104), .Grid)
	ui_set_layout(&ctx, grid, {
		dir = .Grid, w = ui_fixed(212), h = ui_fixed(104),
		cols = 2, col_gap = 12, row_gap = 4,
		col_sizes = {ui_grow(), ui_grow()},
		row_sizes = {ui_fixed(30), ui_grow()},
	})
	a := _test_leaf(&ctx, ui_grow(), ui_grow())
	b := _test_leaf(&ctx, ui_grow(), ui_grow())
	c := _test_leaf(&ctx, ui_grow(), ui_grow())
	d := _test_leaf(&ctx, ui_grow(), ui_grow())
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(a.calc_bounds.w, 100) && _approx(b.calc_bounds.x, 112), "col_gap = 12")
	testing.expect(t, _approx(a.calc_bounds.h, 30) && _approx(c.calc_bounds.y, 34), "fixed row 30 + row_gap 4")
	testing.expect(t, _approx(c.calc_bounds.h, 70) && _approx(d.calc_bounds.h, 70), "grow row takes remaining 70")
}

@(test)
test_grid_aspect_col_and_row :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	// Aspect column width from fixed row height
	g1 := _test_open_comp(&ctx, ui_fixed(200), ui_fit(), .Grid)
	ui_set_layout(&ctx, g1, {
		dir = .Grid, w = ui_fixed(200),
		col_sizes = {ui_aspect_height(1), ui_grow()},
		row_sizes = {ui_fixed(40)},
	})
	c0 := _test_leaf(&ctx, ui_grow(), ui_grow())
	c1 := _test_leaf(&ctx, ui_grow(), ui_grow())
	_test_close_comp(&ctx)

	// Aspect row height from solved column width
	g2 := _test_open_comp(&ctx, ui_fixed(200), ui_fit(), .Grid)
	ui_set_layout(&ctx, g2, {
		dir = .Grid, w = ui_fixed(200),
		col_sizes = {ui_grow(), ui_grow()},
		row_sizes = {ui_aspect_height(2)},
	})
	r0 := _test_leaf(&ctx, ui_grow(), ui_grow())
	_test_leaf(&ctx, ui_grow(), ui_grow())
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(c0.calc_bounds.w, 40) && _approx(c1.calc_bounds.w, 160), "1:1 aspect col matches 40px row")
	testing.expect(t, _approx(r0.calc_bounds.w, 100) && _approx(r0.calc_bounds.h, 50), "2:1 aspect row is half of 100px col")
}

@(test)
test_grid_col_span_and_wrap :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	grid := _test_open_comp(&ctx, ui_fixed(320), ui_fit(), .Grid)
	ui_set_layout(&ctx, grid, {
		dir = .Grid, w = ui_fixed(320), cols = 3, col_gap = 10, row_gap = 6,
		col_sizes = {ui_fixed(100), ui_fixed(100), ui_fixed(100)},
	})
	ui_set_next_span(&ctx, 2)
	hdr := _test_leaf(&ctx, ui_grow(), ui_fixed(20))
	// span 2 does not fit in remaining 1 col of row 0 -> wraps to row 1
	ui_set_next_span(&ctx, 2)
	wide := _test_leaf(&ctx, ui_grow(), ui_fixed(30))
	tail := _test_leaf(&ctx, ui_grow(), ui_fixed(30))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(hdr.calc_bounds.x, 0) && _approx(hdr.calc_bounds.w, 210), "span 2 covers 2 cols + col_gap")
	testing.expect(t, _approx(wide.calc_bounds.x, 0) && _approx(wide.calc_bounds.y, 26) && _approx(wide.calc_bounds.w, 210), "wraps to row 1")
	testing.expect(t, _approx(tail.calc_bounds.x, 220) && _approx(tail.calc_bounds.y, 26) && _approx(tail.calc_bounds.w, 100), "fills col 2 of row 1")

	// Asymmetric weighted columns with full-width spanned header stay within grid bounds
	_test_init_ctx(&ctx)
	g2 := _test_open_comp(&ctx, ui_fixed(546), ui_fixed(200), .Grid)
	ui_set_layout(&ctx, g2, {
		dir = .Grid, w = ui_fixed(546), h = ui_fixed(200),
		cols = 3, col_gap = 12, row_gap = 6,
		col_sizes = {ui_aspect_height(1), ui_grow(1), ui_grow(2)},
		row_sizes = {ui_fixed(34), ui_grow()},
	})
	ui_set_next_span(&ctx, 3)
	_test_leaf(&ctx, ui_grow(), ui_grow())
	_test_leaf(&ctx, ui_grow(), ui_grow())
	_test_leaf(&ctx, ui_grow(), ui_grow())
	last := _test_leaf(&ctx, ui_grow(), ui_grow())
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	testing.expect(t, _approx(last.calc_bounds.x + last.calc_bounds.w, 546), "right edge of last column matches grid width")
}

@(test)
test_layout_wrap_breaks_rows_and_expands_fit_height :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	box := _test_open_comp(&ctx, ui_fixed(150), ui_fit(), .Horizontal, child_gaps = 10)
	box.layout.wrap = true
	a := _test_leaf(&ctx, ui_fixed(60), ui_fixed(20))
	b := _test_leaf(&ctx, ui_fixed(60), ui_fixed(30))
	c := _test_leaf(&ctx, ui_fixed(60), ui_fixed(25))
	d := _test_leaf(&ctx, ui_fixed(40), ui_fixed(25))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// Row 0: a (60) + 10 + b (60) = 130 <= 150, height 30
	// Row 1: c (60) + 10 + d (40) = 110 <= 150, height 25
	// Total height: 30 + 10 + 25 = 65
	testing.expect_value(t, box.wrap_row_count, 2)
	testing.expect(t, _approx(box.calc_bounds.h, 65), "fit height sums wrapped rows + row gap")
	testing.expect(t, _approx(a.calc_bounds.x, 0) && _approx(b.calc_bounds.x, 70), "row 0 items")
	testing.expect(t, _approx(c.calc_bounds.x, 0) && _approx(c.calc_bounds.y, 40), "row 1 starts below row 0")
	testing.expect(t, _approx(d.calc_bounds.x, 70) && _approx(d.calc_bounds.y, 40), "row 1 second item")

	// Grow wrap container shrinks below unwrapped width to share space with a fixed sibling
	_test_init_ctx(&ctx)
	row := _test_open_comp(&ctx, ui_fixed(250), ui_fit(), .Horizontal, child_gaps = 10)
	wrap_box := _test_open_comp(&ctx, ui_grow(), ui_fit(), .Horizontal, child_gaps = 10)
	wrap_box.layout.wrap = true
	for _ in 0 ..< 4 do _test_leaf(&ctx, ui_fixed(60), ui_fixed(20))
	_test_close_comp(&ctx)
	side := _test_leaf(&ctx, ui_fixed(100), ui_fixed(20))
	_test_close_comp(&ctx)

	_ui_layout_components(&ctx)

	// 250 - 100 - 10 = 140 for wrap_box -> 2 items per row (60+10+60=130 <= 140), 2 rows
	testing.expect(t, _approx(wrap_box.calc_bounds.w, 140) && _approx(side.calc_bounds.x, 150), "wrap grow shrinks to fit sibling")
	testing.expect_value(t, wrap_box.wrap_row_count, 2)
}

@(test)
test_scroll_area_reserves_gutter_and_cleans_corner :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	ctx.theme = DEFAULT_THEME
	frame :: proc(ctx: ^UIContext, child_w, child_h: f32) -> (content, y_bar, x_bar: ^Component) {
		_test_init_ctx(ctx)
		if ui_scroll_area(ctx, {w = ui_fixed(100), h = ui_fixed(100), scroll = {.X, .Y}}) {
			content = ctx.current_component
			_test_leaf(ctx, ui_fixed(child_w), ui_fixed(child_h))
		}
		area := ctx.root.first_child
		_ui_layout_components(ctx)
		it := _ui_iterate_children(area)
		for ch in _ui_next_child(&it) {
			if ch == content do continue
			bar := ch.first_child if ch.first_child != nil else ch
			if bar.paint_args.orientation == .Vertical do y_bar = bar
			if bar.paint_args.orientation == .Horizontal do x_bar = bar
		}
		return
	}

	// Frame 1 measures overflow; Frame 2 reserves both gutters and shortens both bars at the corner
	frame(&ctx, 200, 200)
	content, y_bar, x_bar := frame(&ctx, 200, 200)
	thick := DEFAULT_THEME.scrollbar.size.x
	testing.expect(t, y_bar != nil && x_bar != nil, "both scrollbars appear")
	testing.expect(t, _approx(content.layout.padding.right, thick) && _approx(content.layout.padding.bottom, thick), "gutters reserved in content padding")
	testing.expect(t, _approx(y_bar.calc_bounds.h, 100 - thick) && _approx(x_bar.calc_bounds.w, 100 - thick), "corner left clean")

	// Shrinking content to 95x95 (fits un-guttered 100x100) clears both bars without mutual latch
	frame(&ctx, 95, 95)
	_, y_bar, x_bar = frame(&ctx, 95, 95)
	testing.expect(t, y_bar == nil && x_bar == nil, "both bars clear when content fits un-guttered viewport")
}

@(test)
test_next_rect_clips_and_scrolls_unlike_float :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	_test_init_ctx(&ctx)
	box := _test_open_comp(&ctx, ui_fixed(100), ui_fixed(80), .Vertical)
	box.layout.scroll = {.Y}
	box.layout.padding = ui_pad(10)
	_test_leaf(&ctx, ui_fixed(80), ui_fixed(200))
	ui_set_next_rect(&ctx, {15, 50, 40, 20})
	pinned := _test_leaf(&ctx, ui_fixed(1), ui_fixed(1))
	ui_set_next_float(&ctx, {align_x = .Right, align_y = .Bottom, offset = {10, 10}})
	floated := _test_leaf(&ctx, ui_fixed(40), ui_fixed(20))
	_test_close_comp(&ctx)

	ctx.scroll_target[.Y] = box.id
	ctx.mouse.scroll_delta = {0, -20}
	_ui_layout_components(&ctx)
	_ui_resolve_clips(&ctx)

	// pinned is placed at parent content (10,10) + (15,50) - scroll (0,20) = (25, 40), clipped to box
	testing.expect(t, _approx(pinned.calc_bounds.x, 25) && _approx(pinned.calc_bounds.y, 40), "explicit rect offset by padding and scroll")
	testing.expect(t, _approx(pinned.calc_bounds.w, 40) && _approx(pinned.calc_bounds.h, 20), "explicit rect sets size")
	testing.expect_value(t, pinned.clip_rect, box.calc_bounds)
	testing.expect_value(t, floated.clip_rect, ctx.root.calc_bounds)
}

@(test)
test_scroll_chaining_and_scroll_to :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ctx: UIContext
	frame :: proc(ctx: ^UIContext, delta: f32) -> (outer, inner: ^Component) {
		_test_init_ctx(ctx)
		outer = _test_open_comp(ctx, ui_fixed(100), ui_fixed(100), .Vertical)
		outer.layout.scroll = {.Y}
		inner = _test_open_comp(ctx, ui_fixed(100), ui_fixed(60), .Vertical)
		inner.layout.scroll = {.Y}
		_test_leaf(ctx, ui_fixed(80), ui_fixed(100)) // 40px scroll range
		_test_close_comp(ctx)
		_test_leaf(ctx, ui_fixed(80), ui_fixed(200)) // outer has 160px scroll range
		_test_close_comp(ctx)
		ctx.scroll_target[.Y] = inner.id
		ctx.mouse.scroll_delta = {0, delta}
		_ui_layout_components(ctx)
		return
	}

	// Scroll down 70px on inner (max 40px): inner consumes 40px, outer chains leftover 30px
	outer, inner := frame(&ctx, -70)
	testing.expect(t, _approx(inner.scroll.y, 40) && _approx(outer.scroll.y, 30), "leftover wheel chains to outer scroll")

	// ui_list_scroll_to brings row 8 (row_h = 20 -> y = 160..180) into 100px viewport -> offset = 80
	_test_init_ctx(&ctx)
	list := _test_open_comp(&ctx, ui_fixed(100), ui_fixed(100), .Vertical)
	list.layout.scroll = {.Y}
	s := _ui_scroll_state(&ctx, list.id)
	s.content.y, s.view.y = 400, 100
	ui_list_scroll_to(&ctx, 8, 20)
	_test_close_comp(&ctx)
	testing.expect(t, _approx(s.offset.y, 80), "ui_list_scroll_to scrolls minimally to show row 8")
}
