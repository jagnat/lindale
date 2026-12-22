package sdk

import "core:fmt"
import "core:image/png"
import "core:log"
import "core:math"
import "core:slice"
import "core:math/rand"
import "core:math/linalg"

DRAW_CHUNK_COUNT :: 128
SCISSOR_STACK_DEPTH :: 32
TRANSFORM_STACK_DEPTH :: 64

RectDrawChunk :: struct {
	next: ^RectDrawChunk,
	instance_count: u32,
	instance_pool: [DRAW_CHUNK_COUNT]DrawInstance,
}

RectDrawBatchParams :: struct {
	scissor: RectI32,
	texture: TextureHandle,
	single_channel_texture: bool,
	blend: BlendMode,
}

RectDrawBatch :: struct {
	chunk_first: ^RectDrawChunk,
	chunk_last:  ^RectDrawChunk,
	total_instance_count: u32,
	params: RectDrawBatchParams,
	next: ^RectDrawBatch,
}

RectDrawBatchIterator :: struct {
	current_chunk: ^RectDrawChunk,
	batch: ^RectDrawBatch,
}

// Border is inset, never grows the shape
DrawStyle :: struct {
	fill: ColorU8,
	border: ColorU8,
	border_width: f32,
}

TextStyle :: struct {
	size: f32,
	color: Maybe(ColorU8),
}

// screen = origin + (local * scale)
DrawTransform :: struct {
	origin: Vec2f,
	scale: f32,
	alpha: f32,
}

ImageId :: distinct u32 // 0 is none

// on the plugin so reloads reuse the texture
ImageTexture :: struct {
	key: u64,
	handle: TextureHandle,
	w, h: i32,
}

ImagePixels :: struct {
	w, h: i32,
	pixels: []u8, // premultiplied RGBA8
}

Image :: struct {
	slot: int, // into plug.image_textures
	size: Vec2f,
	variants: [2]ImagePixels, // 1x, 2x
	uploaded: int, // variant + 1, 0 = not uploaded this session
}

DrawContext :: struct {
	plugin: ^PluginController,
	initialized: bool,
	font_state: FontState,
	batches_first: ^RectDrawBatch,
	batches_last: ^RectDrawBatch,
	total_instance_count: u32,
	clear_color: ColorF32,
	scissor_stack: [SCISSOR_STACK_DEPTH]RectF32,
	scissor_depth: int,
	transform: DrawTransform,
	transform_stack: [TRANSFORM_STACK_DEPTH]DrawTransform,
	transform_depth: int,
	images: [dynamic]Image,
}

_draw_push_transform :: proc(ctx: ^DrawContext, t: DrawTransform) {
	assert(ctx.transform_depth < TRANSFORM_STACK_DEPTH)
	ctx.transform_stack[ctx.transform_depth] = ctx.transform
	ctx.transform_depth += 1
	ctx.transform = t
}

// offset is in the current local space
draw_push_offset :: proc(ctx: ^DrawContext, offset: Vec2f) {
	t := ctx.transform
	t.origin += offset * t.scale
	_draw_push_transform(ctx, t)
}

draw_push_scale :: proc(ctx: ^DrawContext, scale: f32) {
	assert(scale > 0)
	t := ctx.transform
	t.scale *= scale
	_draw_push_transform(ctx, t)
}

draw_push_alpha :: proc(ctx: ^DrawContext, alpha: f32) {
	t := ctx.transform
	t.alpha *= clamp(alpha, 0, 1)
	_draw_push_transform(ctx, t)
}

// pops the last draw_push_offset, draw_push_scale or draw_push_alpha
draw_pop_transform :: proc(ctx: ^DrawContext) {
	assert(ctx.transform_depth > 0)
	ctx.transform_depth -= 1
	ctx.transform = ctx.transform_stack[ctx.transform_depth]
}

_to_screen :: #force_inline proc(ctx: ^DrawContext, p: Vec2f) -> Vec2f {
	return ctx.transform.origin + p * ctx.transform.scale
}

_rect_to_screen :: proc(ctx: ^DrawContext, r: RectF32) -> RectF32 {
	p := _to_screen(ctx, {r.x, r.y})
	s := ctx.transform.scale
	return {p.x, p.y, r.w * s, r.h * s}
}

_fade :: #force_inline proc(ctx: ^DrawContext, c: ColorU8) -> ColorU8 {
	return {c.r, c.g, c.b, u8(f32(c.a) * ctx.transform.alpha + 0.5)}
}

draw_set_clear_color_f32 :: proc(ctx: ^DrawContext, color: ColorF32) {
	ctx.clear_color = color
}

draw_set_clear_color_u8 :: proc(ctx: ^DrawContext, color: ColorU8) {
	ctx.clear_color = color_f32_from_color_u8(color)
}

draw_set_clear_color :: proc {draw_set_clear_color_f32, draw_set_clear_color_u8}

_draw_default_params :: proc(ctx: ^DrawContext) -> RectDrawBatchParams {
	return RectDrawBatchParams{
		scissor = {0, 0, 0, 0},
		texture = ctx.plugin.host.font_atlas,
		single_channel_texture = true,
	}
}

_draw_get_current_batch :: proc(ctx: ^DrawContext) -> ^RectDrawBatch {
	if ctx.batches_last == nil {
		_draw_create_new_batch(ctx, _draw_default_params(ctx))
	}
	return ctx.batches_last
}

_draw_create_new_batch :: proc(ctx: ^DrawContext, params: RectDrawBatchParams) -> ^RectDrawBatch {
	new_batch := new(RectDrawBatch, allocator = ctx.plugin.host.frame_allocator)
	new_batch.params = params
	if ctx.batches_last != nil {
		ctx.batches_last.next = new_batch
	}
	ctx.batches_last = new_batch
	if ctx.batches_first == nil {
		ctx.batches_first = ctx.batches_last
	}
	return new_batch
}

_draw_add_instance_to_batch :: proc(ctx: ^DrawContext, batch: ^RectDrawBatch, instance: DrawInstance) {
	last_chunk := batch.chunk_last
	if last_chunk == nil || last_chunk.instance_count >= len(last_chunk.instance_pool) {
		new_chunk := new(RectDrawChunk, allocator = ctx.plugin.host.frame_allocator)
		if last_chunk != nil do last_chunk.next = new_chunk
		batch.chunk_last = new_chunk
		if batch.chunk_first == nil do batch.chunk_first = new_chunk
		last_chunk = new_chunk
	}
	last_chunk.instance_pool[last_chunk.instance_count] = instance
	last_chunk.instance_count += 1
	batch.total_instance_count += 1
	ctx.total_instance_count += 1
}

draw_set_texture :: proc(ctx: ^DrawContext, texture: TextureHandle, single_channel := false) {
	cur_batch := _draw_get_current_batch(ctx)

	if cur_batch.params.texture == texture || cur_batch.total_instance_count == 0 {
		cur_batch.params.texture = texture
		cur_batch.params.single_channel_texture = single_channel
		return
	}

	params := cur_batch.params
	params.texture = texture
	params.single_channel_texture = single_channel

	_draw_create_new_batch(ctx, params)
}

draw_set_blend_mode :: proc(ctx: ^DrawContext, blend: BlendMode) {
	cur_batch := _draw_get_current_batch(ctx)

	if cur_batch.params.blend == blend || cur_batch.total_instance_count == 0 {
		cur_batch.params.blend = blend
		return
	}

	params := cur_batch.params
	params.blend = blend

	_draw_create_new_batch(ctx, params)
}

_draw_set_scissor :: proc(ctx: ^DrawContext, rect: RectF32) {
	s := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer).scale_factor
	x0 := i32(math.round(rect.x * s))
	y0 := i32(math.round(rect.y * s))
	x1 := i32(math.round((rect.x + rect.w) * s))
	y1 := i32(math.round((rect.y + rect.h) * s))
	scissor := RectI32{x0, y0, x1 - x0, y1 - y0}

	cur_batch := _draw_get_current_batch(ctx)

	if cur_batch.params.scissor == scissor || cur_batch.total_instance_count == 0 {
		cur_batch.params.scissor = scissor
		return
	}

	params := cur_batch.params
	params.scissor = scissor

	_draw_create_new_batch(ctx, params)
}

_draw_remove_scissor :: proc(ctx: ^DrawContext) {
	_draw_set_scissor(ctx, RectF32{0, 0, 0, 0})
}

draw_push_scissor :: proc(ctx: ^DrawContext, rect: RectF32) {
	assert(ctx.scissor_depth < SCISSOR_STACK_DEPTH)
	clipped := _rect_to_screen(ctx, rect)
	if ctx.scissor_depth > 0 {
		prev := ctx.scissor_stack[ctx.scissor_depth - 1]
		x0 := max(clipped.x, prev.x)
		y0 := max(clipped.y, prev.y)
		x1 := min(clipped.x + clipped.w, prev.x + prev.w)
		y1 := min(clipped.y + clipped.h, prev.y + prev.h)
		clipped = {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
	}
	ctx.scissor_stack[ctx.scissor_depth] = clipped
	ctx.scissor_depth += 1
	_draw_set_scissor(ctx, clipped)
}

draw_pop_scissor :: proc(ctx: ^DrawContext) {
	assert(ctx.scissor_depth > 0)
	ctx.scissor_depth -= 1
	if ctx.scissor_depth > 0 {
		_draw_set_scissor(ctx, ctx.scissor_stack[ctx.scissor_depth - 1])
	} else {
		_draw_remove_scissor(ctx)
	}
}

draw_rect :: proc(ctx: ^DrawContext, rect: RectF32, style: DrawStyle, corner_radius: f32 = 0) {
	r := _rect_to_screen(ctx, rect)
	s := ctx.transform.scale
	draw_instance(ctx, DrawInstance{
		pos0 = {r.x, r.y},
		pos1 = {r.x + r.w, r.y + r.h},
		color = _fade(ctx, style.fill),
		border_color = _fade(ctx, style.border),
		border_width = style.border_width * s,
		shape_param = corner_radius * s,
		mode = ShaderMode.Rect,
	})
}

draw_circle :: proc(ctx: ^DrawContext, center: Vec2f, radius: f32, style: DrawStyle) {
	draw_rect(ctx, {center.x - radius, center.y - radius, radius * 2, radius * 2}, style, radius)
}

// Pill from p0 to p1
draw_line :: proc(ctx: ^DrawContext, p0, p1: Vec2f, thickness: f32, style: DrawStyle) {
	s := ctx.transform.scale
	p0, p1 := _to_screen(ctx, p0), _to_screen(ctx, p1)
	thickness := thickness * s
	r := thickness * 0.5 + 1.0
	draw_instance(ctx, DrawInstance{
		pos0 = {min(p0.x, p1.x) - r, min(p0.y, p1.y) - r},
		pos1 = {max(p0.x, p1.x) + r, max(p0.y, p1.y) + r},
		uv0 = p0,
		uv1 = p1,
		color = _fade(ctx, style.fill),
		border_color = _fade(ctx, style.border),
		border_width = style.border_width * s,
		shape_param = thickness,
		mode = ShaderMode.Pill,
	})
}

draw_polyline :: proc(ctx: ^DrawContext, pts: []Vec2f, thickness: f32, style: DrawStyle) {
	if len(pts) < 2 do return
	for i in 1 ..< len(pts) {
		draw_line(ctx, pts[i - 1], pts[i], thickness, style)
	}
}

// Angles in radians, 0 = east, increasing clockwise
draw_arc :: proc(ctx: ^DrawContext, center: Vec2f, radius: f32, start_angle, end_angle: f32, thickness: f32, style: DrawStyle) {
	s := ctx.transform.scale
	center := _to_screen(ctx, center)
	radius := radius * s
	thickness := thickness * s
	margin := radius + thickness * 0.5 + 1.0
	draw_instance(ctx, DrawInstance{
		pos0 = {center.x - margin, center.y - margin},
		pos1 = {center.x + margin, center.y + margin},
		uv0 = center,
		uv1 = {start_angle, end_angle},
		color = _fade(ctx, style.fill),
		border_color = _fade(ctx, style.border),
		border_width = style.border_width * s,
		shape_param = thickness,
		mode = ShaderMode.Arc,
		extra0 = radius,
	})
}

draw_instance :: proc(ctx: ^DrawContext, instance: DrawInstance) {
	batch := _draw_get_current_batch(ctx)
	if ctx.scissor_depth > 0 && (batch.params.scissor.w <= 0 || batch.params.scissor.h <= 0) do return
	_draw_add_instance_to_batch(ctx, batch, instance)
}

_draw_clear :: proc(ctx: ^DrawContext) {
	ctx.batches_first = nil
	ctx.batches_last = nil
	ctx.total_instance_count = 0
	ctx.scissor_depth = 0
	ctx.transform = {scale = view_zoom(ctx.plugin), alpha = 1}
	ctx.transform_depth = 0

	size := ctx.plugin.host.platform.get_size(ctx.plugin.host.renderer)
	_font_set_scale(&ctx.font_state, size.scale_factor, view_zoom(ctx.plugin))
}

_draw_submit :: proc(ctx: ^DrawContext) {
	assert(ctx.transform_depth == 0, "draw transform left pushed at submit")
	assert(ctx.scissor_depth == 0, "draw scissor left pushed at submit")
	p := ctx.plugin.host.platform
	r := ctx.plugin.host.renderer

	if !p.begin_frame(r) do return

	if _font_is_texture_dirty(&ctx.font_state) {
		p.upload_texture(r, ctx.plugin.host.font_atlas, _font_get_atlas(&ctx.font_state))
		_font_reset_dirty_flag(&ctx.font_state)
	}

	if ctx.batches_first != nil {
		instances := make([]DrawInstance, ctx.total_instance_count, ctx.plugin.host.frame_allocator)
		idx: u32 = 0
		for batch := ctx.batches_first; batch != nil; batch = batch.next {
			for chunk := batch.chunk_first; chunk != nil; chunk = chunk.next {
				copy(instances[idx:], chunk.instance_pool[:chunk.instance_count])
				idx += chunk.instance_count
			}
		}
		p.upload_instances(r, instances)
	}

	p.begin_pass(r, ctx.clear_color)

	offset: u32 = 0
	for batch := ctx.batches_first; batch != nil; batch = batch.next {
		p.draw(r, DrawCommand{
			instance_offset = offset,
			instance_count = batch.total_instance_count,
			texture = batch.params.texture,
			single_channel_texture = batch.params.single_channel_texture,
			scissor = batch.params.scissor,
			blend = batch.params.blend,
		})
		offset += batch.total_instance_count
	}

	p.end_pass(r)
	p.end_frame(r)
}

// pos is the top-left of the text box
draw_text_simple :: proc(ctx: ^DrawContext, text: string, pos: Vec2f, color: ColorU8 = {255, 255, 255, 255}, size: f32 = DEFAULT_FONT_SIZE) {
	draw_text_style(ctx, text, pos, {size = size, color = color})
}

draw_text_style :: proc(ctx: ^DrawContext, text: string, pos: Vec2f, style: TextStyle) {
	pos := _to_screen(ctx, pos)
	size := (style.size if style.size > 0 else DEFAULT_FONT_SIZE) * ctx.transform.scale
	color := _fade(ctx, style.color.? or_else ColorU8{255, 255, 255, 255})
	buf := make([]DrawInstance, len(text), ctx.plugin.host.frame_allocator)

	ascent, _, _ := _font_get_vertical_metrics(&ctx.font_state, size)

	count := _font_get_text_quads(&ctx.font_state, text, pos.x, pos.y + ascent, size, buf)

	draw_set_texture(ctx, ctx.plugin.host.font_atlas, true)

	for &rect in buf[:count] {
		rect.color = color
		draw_instance(ctx, rect)
	}
}

draw_text :: proc{draw_text_simple, draw_text_style}

// Call in setup_controller. The 2x variant is drawn when OS scale x zoom is above 1
image_load_png :: proc(plug: ^PluginController, key: string, png_1x: []u8, png_2x: []u8 = nil) -> ImageId {
	d := plug.draw
	hash := string_hash_u64(key)
	hash = hash if hash != 0 else 1
	for other, i in d.images {
		if plug.image_textures[other.slot].key == hash {
			log.errorf("image %q: key used twice", key)
			return ImageId(i + 1)
		}
	}
	img := Image{slot = -1}
	ok: bool
	if img.variants[0], ok = _image_decode(plug, key, png_1x); !ok do return 0
	if png_2x != nil {
		if img.variants[1], ok = _image_decode(plug, key, png_2x); !ok do return 0
	}
	img.size = {f32(img.variants[0].w), f32(img.variants[0].h)}

	for t, i in plug.image_textures {
		if t.key == hash {
			img.slot = i
			break
		}
		if t.key == 0 && img.slot < 0 do img.slot = i
	}
	if img.slot < 0 {
		img.slot = len(plug.image_textures)
		append(&plug.image_textures, ImageTexture{})
	}
	plug.image_textures[img.slot].key = hash
	append(&d.images, img)
	return ImageId(len(d.images))
}

// only the pixels outlive the frame
_image_decode :: proc(plug: ^PluginController, key: string, data: []u8) -> (ImagePixels, bool) {
	img, err := png.load_from_bytes(data, {.alpha_add_if_missing, .alpha_premultiply}, plug.host.frame_allocator)
	if err != nil || img.depth != 8 || img.channels != 4 {
		log.errorf("image %q: not an 8 bit PNG (%v)", key, err)
		return {}, false
	}
	return {i32(img.width), i32(img.height), slice.clone(img.pixels[:], plug.host.session_allocator)}, true
}

// design units
image_size :: proc(plug: ^PluginController, id: ImageId) -> Vec2f {
	if id == 0 || int(id) > len(plug.draw.images) do return {}
	return plug.draw.images[id - 1].size
}

_image_texture :: proc(ctx: ^DrawContext, id: ImageId) -> TextureHandle {
	if id == 0 || int(id) > len(ctx.images) do return INVALID_TEXTURE
	plug := ctx.plugin
	p, r := plug.host.platform, plug.host.renderer
	img := &ctx.images[id - 1]
	v := 1 if img.variants[1].pixels != nil && p.get_size(r).scale_factor * view_zoom(plug) > 1 else 0
	tex := &plug.image_textures[img.slot]
	if img.uploaded != v + 1 {
		px := img.variants[v]
		if tex.handle == INVALID_TEXTURE || tex.w != px.w || tex.h != px.h {
			if tex.handle != INVALID_TEXTURE do p.destroy_texture(r, tex.handle)
			tex.handle = p.create_texture(r, u32(px.w), u32(px.h), .RGBA8)
			tex.w, tex.h = px.w, px.h
		}
		p.upload_texture(r, tex.handle, px.pixels)
		img.uploaded = v + 1
	}
	return tex.handle
}

// uv is normalized
draw_image :: proc(ctx: ^DrawContext, id: ImageId, rect: RectF32, uv := RectF32{0, 0, 1, 1}, tint := ColorU8{255, 255, 255, 255}) {
	tex := _image_texture(ctx, id)
	if tex == INVALID_TEXTURE do return
	r := _rect_to_screen(ctx, rect)
	draw_set_texture(ctx, tex)
	draw_instance(ctx, DrawInstance{
		pos0 = {r.x, r.y},
		pos1 = {r.x + r.w, r.y + r.h},
		uv0 = {uv.x, uv.y},
		uv1 = {uv.x + uv.w, uv.y + uv.h},
		color = _fade(ctx, tint),
		mode = ShaderMode.Rect,
		flags = {.Textured},
	})
}

// cell in 1x pixels, zero for the whole image
Icon :: struct {
	image: ImageId,
	cell: RectF32,
}

icon_size :: proc(plug: ^PluginController, icon: Icon) -> Vec2f {
	if icon.cell.w > 0 do return {icon.cell.w, icon.cell.h}
	return image_size(plug, icon.image)
}

draw_icon :: proc(ctx: ^DrawContext, icon: Icon, rect: RectF32, tint: ColorU8) {
	uv := RectF32{0, 0, 1, 1}
	if icon.cell.w > 0 {
		sz := image_size(ctx.plugin, icon.image)
		if sz.x <= 0 || sz.y <= 0 do return
		uv = {icon.cell.x / sz.x, icon.cell.y / sz.y, icon.cell.w / sz.x, icon.cell.h / sz.y}
	}
	draw_image(ctx, icon.image, rect, uv, tint)
}

draw_measure_text_size :: proc(ctx: ^DrawContext, text: string, size: f32 = DEFAULT_FONT_SIZE) -> Vec2f {
	z := view_zoom(ctx.plugin)
	return _font_measure_bounds(&ctx.font_state, text, size * z) / z
}

draw_measure_text_style :: proc(ctx: ^DrawContext, text: string, style: TextStyle) -> Vec2f {
	size := style.size if style.size > 0 else DEFAULT_FONT_SIZE
	return draw_measure_text_size(ctx, text, size)
}

draw_measure_text :: proc{draw_measure_text_size, draw_measure_text_style}
