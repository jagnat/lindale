package bridge

import "core:math"
import "core:fmt"
import "core:hash"
import "core:strconv"
import "core:strings"
import "core:testing"

ParamUnit :: enum {
	Decibel,
	Hertz,
	Percentage,
	Milliseconds,
	Normalized,
	None,
}

@(rodata) param_unit_strings := [ParamUnit]string {
	.Decibel = "dB",
	.Hertz = "Hz",
	.Percentage = "%",
	.Milliseconds = "ms",
	.Normalized = "",
	.None = "",
}

ParamCurve :: enum {
	Auto, // Log for Hertz (when min > 0), Linear otherwise
	Linear,
	Log,
	Skew, // power curve using skew: norm = t^skew (< 1 expands low end)
}

ParamFlag :: enum {
	Automatable,
	ReadOnly,
	WrapAround,
	List,
	Hidden,
}
ParamFlagSet :: bit_set[ParamFlag]

ParamDescriptor :: struct {
	// id, min/max, step_count, unit, curve, skew and list order should never change after being defined
	id: string,
	name: string,
	short_name: string,
	min: f64,
	max: f64,
	default_value: f64,
	step_count: i32, // number of "steps" in between discrete values.. e.g. for 4 values, step_count = 3
	unit: ParamUnit,
	curve: ParamCurve,
	skew: f64, // used when curve == .Skew
	flags: ParamFlagSet,
	smooth_ms: f32,
	labels: []string, // discrete display labels shared by DAW and UI
	precision: Maybe(u8), // decimal places
	unit_text: string, // overrides unit, e.g. "st"
	display_offset: f64, // 1 shows 0..15 as 1..16
	description: string,
}

param_desc_merge_hot :: proc(host, hot: ParamDescriptor) -> ParamDescriptor {
	d := host
	d.name, d.short_name, d.labels = hot.name, hot.short_name, hot.labels
	d.precision, d.unit_text = hot.precision, hot.unit_text
	d.display_offset, d.description = hot.display_offset, hot.description
	return d
}

param_unit_text :: proc(desc: ParamDescriptor) -> string {
	return desc.unit_text if desc.unit_text != "" else param_unit_strings[desc.unit]
}

// reserved prefix that framework param ids and state keys start with
RESERVED_ID_PREFIX :: "lindale."

// hash with the top bit cleared, because VST3 reserves ids >= 0x80000000
param_host_id :: proc(id: string) -> u32 {
	return hash.fnv32a(transmute([]u8)id) & 0x7FFFFFFF
}

ParamValues :: struct {
	values: []f64, // Plain units, indexed by parameter position
}

@(private="file")
resolve_curve :: proc(desc: ParamDescriptor) -> ParamCurve {
	curve := desc.curve
	if curve == .Auto {
		curve = .Log if desc.unit == .Hertz else .Linear
	}
	if curve == .Log && (desc.min <= 0 || desc.max <= desc.min) {
		return .Linear
	}
	if curve == .Skew && desc.skew <= 0 {
		return .Linear
	}
	return curve
}

param_to_normalized :: proc(value: f64, desc: ParamDescriptor) -> f64 {
	if desc.max <= desc.min do return 0
	clamped := clamp(value, desc.min, desc.max)
	norm: f64
	switch resolve_curve(desc) {
	case .Auto, .Linear:
		norm = (clamped - desc.min) / (desc.max - desc.min)
	case .Log:
		norm = math.remap(math.ln_f64(clamped), math.ln_f64(desc.min), math.ln_f64(desc.max), 0, 1)
	case .Skew:
		t := (clamped - desc.min) / (desc.max - desc.min)
		norm = math.pow_f64(t, desc.skew)
	}
	norm = clamp(norm, 0, 1)
	if desc.step_count > 0 {
		norm = math.round(norm * f64(desc.step_count)) / f64(desc.step_count)
	}
	return norm
}

normalized_to_param :: proc(norm: f64, desc: ParamDescriptor) -> f64 {
	if desc.max <= desc.min do return desc.min
	n := clamp(norm, 0, 1)
	if desc.step_count > 0 {
		n = math.round(n * f64(desc.step_count)) / f64(desc.step_count)
	}
	switch resolve_curve(desc) {
	case .Auto, .Linear:
		return desc.min + n * (desc.max - desc.min)
	case .Log:
		return math.exp_f64(math.remap(n, 0, 1, math.ln_f64(desc.min), math.ln_f64(desc.max)))
	case .Skew:
		t := math.pow_f64(n, 1.0 / desc.skew)
		return desc.min + t * (desc.max - desc.min)
	}
	return desc.min + n * (desc.max - desc.min)
}

param_label_for_value :: proc(value: f64, desc: ParamDescriptor) -> (string, bool) {
	if len(desc.labels) == 0 do return "", false
	idx: int
	if desc.step_count > 0 {
		idx = int(math.round(param_to_normalized(value, desc) * f64(desc.step_count)))
	} else {
		idx = int(math.round(value - desc.min))
	}
	return desc.labels[clamp(idx, 0, len(desc.labels) - 1)], true
}

param_format_value :: proc(value: f64, desc: ParamDescriptor, buf: []u8) -> string {
	if label, ok := param_label_for_value(value, desc); ok {
		return fmt.bprintf(buf, "%s", label)
	}
	return fmt.bprintf(buf, "%.*f", _param_precision(desc), value + desc.display_offset)
}

param_format_value_with_unit :: proc(value: f64, desc: ParamDescriptor, buf: []u8) -> string {
	unit := param_unit_text(desc)
	if len(desc.labels) > 0 || unit == "" do return param_format_value(value, desc, buf)
	return fmt.bprintf(buf, "%.*f %s", _param_precision(desc), value + desc.display_offset, unit)
}

_param_precision :: proc(desc: ParamDescriptor) -> int {
	if p, ok := desc.precision.?; ok do return int(p)
	switch desc.unit {
	case .Decibel, .Normalized, .None: return 2
	case .Hertz, .Percentage, .Milliseconds: return 0
	}
	return 2
}

param_parse_value :: proc(str: string, desc: ParamDescriptor) -> (f64, bool) {
	trimmed := strings.trim_space(str)
	if len(desc.labels) > 0 {
		for label, i in desc.labels {
			if strings.equal_fold(trimmed, label) {
				if desc.step_count > 0 {
					return normalized_to_param(f64(i) / f64(desc.step_count), desc), true
				}
				return desc.min + f64(i), true
			}
		}
	}
	n, _, ok := strconv.parse_f64_prefix(trimmed)
	if !ok do return 0, false
	return clamp(n - desc.display_offset, desc.min, desc.max), true
}

@test
test_param_host_id_pinned :: proc(t: ^testing.T) {
	// changing these breaks saved automation
	testing.expect_value(t, param_host_id("gain"), 0x1b5426fe)
	testing.expect_value(t, param_host_id("lindale.bypass"), 0x742ac08a)
	testing.expect_value(t, param_host_id("delay_time"), 0x72a2f2a4)
}

@test
test_param_to_norm_and_back_hertz :: proc(t: ^testing.T) {
	desc := ParamDescriptor{
		min = 20.0,
		max = 20000.0,
		unit = .Hertz,
	}

	test_values := [?]f64{20.0, 100.0, 500, 1000.0, 5000.0, 10000.0, 20000.0}
	tolerance := 1e-9

	for val in test_values {
		norm := param_to_normalized(val, desc)
		back := normalized_to_param(norm, desc)
		diff := math.abs(val - back)
		testing.expect(t, diff <= tolerance)
	}

	test_norms := [?]f64{0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0}

	for val in test_norms {
		norm := normalized_to_param(val, desc)
		back := param_to_normalized(norm, desc)
		diff := math.abs(val - back)
		testing.expect(t, diff <= tolerance)
	}
}

@test
test_param_percentage_respects_bounds :: proc(t: ^testing.T) {
	desc := ParamDescriptor{
		min = 0.0,
		max = 99.0,
		unit = .Percentage,
	}
	testing.expect_value(t, normalized_to_param(1.0, desc), 99.0)
	testing.expect_value(t, param_to_normalized(99.0, desc), 1.0)
	testing.expect(t, math.abs(normalized_to_param(0.5, desc) - 49.5) < 1e-9)
}

@test
test_param_skew_and_log_safety :: proc(t: ^testing.T) {
	skew_desc := ParamDescriptor{
		min = 1.0,
		max = 10000.0,
		unit = .Milliseconds,
		curve = .Skew,
		skew = 0.3,
	}
	for n in ([?]f64{0, 0.25, 0.5, 0.75, 1.0}) {
		plain := normalized_to_param(n, skew_desc)
		back := param_to_normalized(plain, skew_desc)
		testing.expect(t, math.abs(back - n) < 1e-9)
	}
	// midpoint is shifted toward the low end when skew < 1
	testing.expect(t, normalized_to_param(0.5, skew_desc) < 2000.0)

	// Log curve with min <= 0 falls back cleanly without NaN
	bad_log := ParamDescriptor{min = 0.0, max = 1000.0, unit = .Hertz, curve = .Log}
	testing.expect(t, !math.is_nan(param_to_normalized(500.0, bad_log)))
	testing.expect(t, !math.is_nan(normalized_to_param(0.5, bad_log)))
}

@test
test_param_labels_format_and_parse :: proc(t: ^testing.T) {
	labels := [?]string{"1/4", "1/8", "1/8T", "1/8Q"}
	desc := ParamDescriptor{
		min = 0,
		max = 3,
		step_count = 3,
		unit = .None,
		flags = {.List},
		labels = labels[:],
	}
	buf: [64]u8
	testing.expect_value(t, param_format_value(2, desc, buf[:]), "1/8T")
	testing.expect_value(t, param_format_value_with_unit(3, desc, buf[:]), "1/8Q")

	val, ok := param_parse_value("1/8t", desc)
	testing.expect(t, ok)
	testing.expect_value(t, val, 2.0)
}

@test
test_param_display_fields :: proc(t: ^testing.T) {
	buf: [64]u8
	db := ParamDescriptor{min = -60, max = 12, unit = .Decibel}
	testing.expect_value(t, param_format_value(-6.5, db, buf[:]), "-6.50")
	testing.expect_value(t, param_format_value_with_unit(-6.5, db, buf[:]), "-6.50 dB")
	hz := ParamDescriptor{min = 20, max = 20000, unit = .Hertz}
	testing.expect_value(t, param_format_value_with_unit(440.4, hz, buf[:]), "440 Hz")
	hz.precision = 1
	testing.expect_value(t, param_format_value_with_unit(440.4, hz, buf[:]), "440.4 Hz")

	tune := ParamDescriptor{min = -24, max = 24, unit = .None, precision = 0, unit_text = "st"}
	testing.expect_value(t, param_format_value(7, tune, buf[:]), "7")
	testing.expect_value(t, param_format_value_with_unit(7, tune, buf[:]), "7 st")
	val, ok := param_parse_value("-12 st", tune)
	testing.expect(t, ok && val == -12)

	channel := ParamDescriptor{min = 0, max = 15, step_count = 15, unit = .None, precision = 0, display_offset = 1}
	testing.expect_value(t, param_format_value_with_unit(0, channel, buf[:]), "1")
	for shown in ([?][2]f64{{16, 15}, {1, 0}, {0, 0}, {99, 15}}) {
		val, ok = param_parse_value(fmt.bprintf(buf[:], "%v", shown[0]), channel)
		testing.expect(t, ok)
		testing.expect_value(t, val, shown[1])
	}

	labels := [?]string{"Off", "On"}
	toggle := ParamDescriptor{max = 1, step_count = 1, labels = labels[:], unit_text = "x", display_offset = 1}
	testing.expect_value(t, param_format_value_with_unit(1, toggle, buf[:]), "On")
}

@test
test_param_desc_merge_hot :: proc(t: ^testing.T) {
	host := ParamDescriptor{id = "a", name = "Old", max = 1, unit = .None}
	hot := ParamDescriptor{id = "b", name = "New", short_name = "N", max = 5, unit = .Hertz, precision = 3, unit_text = "st", display_offset = 1, description = "help"}
	d := param_desc_merge_hot(host, hot)
	testing.expect(t, d.id == "a" && d.max == 1 && d.unit == .None, "host fields kept")
	testing.expect(t, d.name == "New" && d.short_name == "N" && d.precision == 3 && d.unit_text == "st" && d.display_offset == 1 && d.description == "help", "display fields from hot")
}
