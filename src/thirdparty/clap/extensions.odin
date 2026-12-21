package clap

import "core:c"

// Implementation of extensions I care about

// Begin audio-ports

EXT_AUDIO_PORTS :: "clap.audio-ports"
PORT_MONO :: "mono"
PORT_STEREO :: "stereo"

AudioPortInfoFlags :: enum u32 {
	IS_MAIN,
	SUPPORTS_64BITS,
	PREFERS_64BITS,
	REQUIRES_COMMON_SAMPLE_SIZE,
}
AudioPortInfoFlagSet :: bit_set[AudioPortInfoFlags; u32]

AudioPortInfo :: struct {
	id: ClapId,
	name: [NAME_SIZE]c.char,
	flags: AudioPortInfoFlagSet,
	channel_count: u32,
	port_type: cstring,
	in_place_pair: ClapId,
}

PluginAudioPorts :: struct {
	count: proc "system" (plugin: ^Plugin, is_input: c.bool) -> u32,
	get: proc "system" (plugin: ^Plugin, index: u32, is_input: c.bool, info: ^AudioPortInfo) -> c.bool,
}

AudioPortsRescanFlags :: enum u32 {
	RESCAN_NAMES,
	RESCAN_FLAGS,
	RESCAN_CHANNEL_COUNT,
	RESCAN_PORT_TYPE,
	RESCAN_IN_PLACE_PAIR,
	RESCAN_LIST,
}
AudioPortsRescanFlagSet :: bit_set[AudioPortsRescanFlags; u32]

HostAudioPorts :: struct {
	is_rescan_flag_supported: proc "system" (host: ^Host, flag: AudioPortsRescanFlagSet) -> c.bool,
	rescan: proc "system" (host: ^Host, flags: AudioPortsRescanFlagSet)
}

EXT_AUDIO_PORTS_ACTIVATION :: "clap.audio-ports-activation/2"
EXT_AUDIO_PORTS_ACTIVATION_COMPAT :: "clap.audio-ports-activation/draft-2"

PluginAudioPortsActivation :: struct {
	can_activate_while_processing: proc "system" (plugin: ^Plugin) -> c.bool,
	set_active: proc "system" (plugin: ^Plugin, is_input: c.bool, port_index: u32, is_active: c.bool, sample_size: u32) -> c.bool,
}

EXT_AUDIO_PORTS_CONFIG :: "clap.audio-ports-config"
EXT_AUDIO_PORTS_CONFIG_INFO :: "clap.audio-ports-config-info/1"
EXT_AUDIO_PORTS_CONFIG_INFO_COMPAT :: "clap.audio-ports-config-info/draft-0"

AudioPortsConfig :: struct {
	id: ClapId,
	name: [NAME_SIZE]c.char,
	input_port_count, output_port_count: u32,

	has_main_input: c.bool,
	main_input_channel_count: u32,
	main_input_port_type: cstring,

	has_main_output: c.bool,
	main_output_channel_count: u32,
	main_output_port_type: cstring,
}

PluginAudioPortsConfig :: struct {
	count: proc "system" (plugin: ^Plugin) -> u32,
	get: proc "system" (plugin: ^Plugin, index: u32, config: ^AudioPortsConfig) -> c.bool,
	select: proc "system" (plugin: ^Plugin, config_id: ClapId) -> c.bool,
}

PluginAudioPortsConfigInfo :: struct {
	current_config: proc "system" (plugin: ^Plugin) -> ClapId,
	get: proc "system" (plugin: ^Plugin, config_id: ClapId, port_index: u32, is_input: c.bool, info: ^AudioPortInfo) -> c.bool,
}

HostAudioPortsConfig :: struct {
	rescan: proc "system" (host: ^Host)
}

// End audio-ports

// Begin gui

EXT_GUI :: "clap.gui"

WINDOW_API_WIN32 :: "win32"
WINDOW_API_COCOA :: "cocoa"
WINDOW_API_UIKIT :: "uikit"
WINDOW_API_X11 :: "x11"
WINDOW_API_WAYLAND :: "wayland"

Window :: struct {
	api: cstring,
	using _: struct #raw_union {
		cocoa: rawptr,
		uikit: rawptr,
		x11: c.ulong,
		win32: rawptr,
		ptr: rawptr,
	},
}

GuiResizeHints :: struct {
	can_resize_horizontally: c.bool,
	can_resize_vertically: c.bool,
	preserve_aspect_ratio: c.bool,
	aspect_ratio_width: u32,
	aspect_ratio_height: u32,
}

PluginGui :: struct {
	is_api_supported: proc "system" (plugin: ^Plugin, api: cstring, is_floating: c.bool) -> c.bool,
	get_preferred_api: proc "system" (plugin: ^Plugin, api: ^cstring, is_floating: ^c.bool) -> c.bool,
	create: proc "system" (plugin: ^Plugin, api: cstring, is_floating: c.bool) -> c.bool,
	destroy: proc "system" (plugin: ^Plugin),
	set_scale: proc "system" (plugin: ^Plugin, scale: f64) -> c.bool,
	get_size: proc "system" (plugin: ^Plugin, width, height: ^u32) -> c.bool,
	can_resize: proc "system" (plugin: ^Plugin) -> c.bool,
	get_resize_hints: proc "system" (plugin: ^Plugin, hints: ^GuiResizeHints) -> c.bool,
	adjust_size: proc "system" (plugin: ^Plugin, width, height: ^u32) -> c.bool,
	set_size: proc "system" (plugin: ^Plugin, width, height: u32) -> c.bool,
	set_parent: proc "system" (plugin: ^Plugin, window: ^Window) -> c.bool,
	set_transient: proc "system" (plugin: ^Plugin, window: ^Window) -> c.bool,
	suggest_title: proc "system" (plugin: ^Plugin, title: cstring),
	show: proc "system" (plugin: ^Plugin) -> c.bool,
	hide: proc "system" (plugin: ^Plugin) -> c.bool,
}

HostGui :: struct {
	resize_hints_changed: proc "system" (host: ^Host),
	request_resize: proc "system" (host: ^Host, width, height: u32) -> c.bool,
	request_show: proc "system" (host: ^Host) -> c.bool,
	request_hide: proc "system" (host: ^Host) -> c.bool,
	closed: proc "system" (host: ^Host, was_destroyed: c.bool),
}

// End gui

// Begin params

EXT_PARAMS :: "clap.params"

ParamInfoFlags :: enum u32 {
	IS_STEPPED,
	IS_PERIODIC,
	IS_HIDDEN,
	IS_READONLY,
	IS_BYPASS,
	IS_AUTOMATABLE,
	IS_AUTOMATABLE_PER_NOTE_ID,
	IS_AUTOMATABLE_PER_KEY,
	IS_AUTOMATABLE_PER_CHANNEL,
	IS_AUTOMATABLE_PER_PORT,
	IS_MODULATABLE,
	IS_MODULATABLE_PER_NOTE_ID,
	IS_MODULATABLE_PER_KEY,
	IS_MODULATABLE_PER_CHANNEL,
	IS_MODULATABLE_PER_PORT,
	REQUIRES_PROCESS,
	IS_ENUM,
}
ParamInfoFlagSet :: bit_set[ParamInfoFlags; u32]

ParamInfo :: struct {
	id: ClapId,
	flags: ParamInfoFlagSet,
	cookie: rawptr,
	name: [NAME_SIZE]c.char,
	module: [PATH_SIZE]c.char,
	min_value: f64,
	max_value: f64,
	default_value: f64,
}

PluginParams :: struct {
	count: proc "system" (plugin: ^Plugin) -> u32,
	get_info: proc "system" (plugin: ^Plugin, param_index: u32, param_info: ^ParamInfo) -> c.bool,
	get_value: proc "system" (plugin: ^Plugin, param_id: ClapId, out_value: ^f64) -> c.bool,
	value_to_text: proc "system" (plugin: ^Plugin, param_id: ClapId, value: f64, out_buffer: [^]c.char, out_buffer_capacity: u32) -> c.bool,
	text_to_value: proc "system" (plugin: ^Plugin, param_id: ClapId, param_value_text: cstring, out_value: ^f64) -> c.bool,
	flush: proc "system" (plugin: ^Plugin, in_events: ^InputEvents, out_events: ^OutputEvents),
}

ParamRescanFlags :: enum u32 {
	VALUES,
	TEXT,
	INFO,
	ALL,
}
ParamRescanFlagSet :: bit_set[ParamRescanFlags; u32]

ParamClearFlags :: enum u32 {
	ALL,
	AUTOMATIONS,
	MODULATIONS,
}
ParamClearFlagSet :: bit_set[ParamClearFlags; u32]

HostParams :: struct {
	rescan: proc "system" (host: ^Host, flags: ParamRescanFlagSet),
	clear: proc "system" (host: ^Host, param_id: ClapId, flags: ParamClearFlagSet),
	request_flush: proc "system" (host: ^Host),
}

// End params

// Begin state

EXT_STATE :: "clap.state"

PluginState :: struct {
	save: proc "system" (plugin: ^Plugin, stream: ^OStream) -> c.bool,
	load: proc "system" (plugin: ^Plugin, stream: ^IStream) -> c.bool,
}

HostState :: struct {
	mark_dirty: proc "system" (host: ^Host),
}

// End state

// Begin latency

EXT_LATENCY :: "clap.latency"

PluginLatency :: struct {
	get: proc "system" (plugin: ^Plugin) -> u32,
}

HostLatency :: struct {
	changed: proc "system" (host: ^Host),
}

// End latency

// Begin tail

EXT_TAIL :: "clap.tail"

PluginTail :: struct {
	get: proc "system" (plugin: ^Plugin) -> u32,
}

HostTail :: struct {
	changed: proc "system" (host: ^Host),
}

// End tail

// Begin note-ports

EXT_NOTE_PORTS :: "clap.note-ports"

NoteDialects :: enum u32 {
	CLAP,
	MIDI,
	MIDI_MPE,
	MIDI2,
}
NoteDialectSet :: bit_set[NoteDialects; u32]

NotePortInfo :: struct {
	id: ClapId,
	supported_dialects: NoteDialectSet,
	preferred_dialect: NoteDialectSet,
	name: [NAME_SIZE]c.char,
}

PluginNotePorts :: struct {
	count: proc "system" (plugin: ^Plugin, is_input: c.bool) -> u32,
	get: proc "system" (plugin: ^Plugin, index: u32, is_input: c.bool, info: ^NotePortInfo) -> c.bool,
}

NotePortsRescanFlags :: enum u32 {
	ALL,
	NAMES,
}
NotePortsRescanFlagSet :: bit_set[NotePortsRescanFlags; u32]

HostNotePorts :: struct {
	supported_dialects: proc "system" (host: ^Host) -> NoteDialectSet,
	rescan: proc "system" (host: ^Host, flags: NotePortsRescanFlagSet),
}

// End note-ports

// Begin timer-support

EXT_TIMER_SUPPORT :: "clap.timer-support"

PluginTimerSupport :: struct {
	on_timer: proc "system" (plugin: ^Plugin, timer_id: ClapId),
}

HostTimerSupport :: struct {
	register_timer: proc "system" (host: ^Host, period_ms: u32, timer_id: ^ClapId) -> c.bool,
	unregister_timer: proc "system" (host: ^Host, timer_id: ClapId) -> c.bool,
}

// End timer-support

// Begin posix-fd-support

EXT_POSIX_FD_SUPPORT :: "clap.posix-fd-support"

PosixFdFlags :: enum u32 {
	READ,
	WRITE,
	ERROR,
}
PosixFdFlagSet :: bit_set[PosixFdFlags; u32]

PluginPosixFdSupport :: struct {
	on_fd: proc "system" (plugin: ^Plugin, fd: c.int, flags: PosixFdFlagSet),
}

HostPosixFdSupport :: struct {
	register_fd: proc "system" (host: ^Host, fd: c.int, flags: PosixFdFlagSet) -> c.bool,
	modify_fd: proc "system" (host: ^Host, fd: c.int, flags: PosixFdFlagSet) -> c.bool,
	unregister_fd: proc "system" (host: ^Host, fd: c.int) -> c.bool,
}

// End posix-fd-support
