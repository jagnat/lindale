package platform_specific

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:math"
import "core:mem"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import d3dc "vendor:directx/d3d_compiler"
import win "core:sys/windows"

import "../bridge"

// GetModuleHandleExW isn't bound in core:sys/windows
foreign import kernel32 "system:Kernel32.lib"
foreign import user32 "system:User32.lib"
foreign import ole32 "system:Ole32.lib"

@(default_calling_convention="system")
foreign kernel32 {
	GetModuleHandleExW :: proc(flags: win.DWORD, module_name: win.LPCWSTR, module: ^win.HMODULE) -> win.BOOL ---
}

@(default_calling_convention="system")
foreign user32 {
	OpenClipboard :: proc(hwnd: win.HWND) -> win.BOOL ---
	CloseClipboard :: proc() -> win.BOOL ---
	EmptyClipboard :: proc() -> win.BOOL ---
	GetClipboardData :: proc(format: win.UINT) -> win.HANDLE ---
	SetClipboardData :: proc(format: win.UINT, mem: win.HANDLE) -> win.HANDLE ---
	GetLastActivePopup :: proc(hWnd: win.HWND) -> win.HWND ---
	FlashWindowEx :: proc(pfwi: ^FLASHWINFO) -> win.BOOL ---
	GetAncestor :: proc(hwnd: win.HWND, flags: win.UINT) -> win.HWND ---
	SendNotifyMessageW :: proc(hWnd: win.HWND, msg: win.UINT, wParam: win.WPARAM, lParam: win.LPARAM) -> win.BOOL ---
	SetKeyboardState :: proc(lpKeyState: win.PBYTE) -> win.BOOL ---
}

@(default_calling_convention="system")
foreign ole32 {
	OleInitialize :: proc(reserved: rawptr) -> win.HRESULT ---
	OleUninitialize :: proc() ---
	RegisterDragDrop :: proc(hwnd: win.HWND, target: rawptr) -> win.HRESULT ---
	RevokeDragDrop :: proc(hwnd: win.HWND) -> win.HRESULT ---
	CoDisconnectObject :: proc(obj: rawptr, reserved: win.DWORD) -> win.HRESULT ---
	ReleaseStgMedium :: proc(medium: ^STGMEDIUM) ---
}

WIN_HRESULT_CANCELLED :: win.HRESULT(-2147023673) // HRESULT_FROM_WIN32(ERROR_CANCELLED)
WIN_E_NOTIMPL :: win.HRESULT(-2147467263)
WIN_E_NOINTERFACE :: win.HRESULT(-2147467262)

_IID_IUnknown := win.GUID{0x00000000, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
_IID_IFileDialogEvents := win.GUID{0x973510DB, 0x7D7F, 0x452B, {0x89, 0x75, 0x74, 0xA8, 0x58, 0x28, 0xD3, 0x54}}
_IID_IOleWindow := win.GUID{0x00000114, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}

IOleWindow :: struct #raw_union {
	#subtype IUnknown: win.IUnknown,
	using Vtbl: ^IOleWindowVtbl,
}

IOleWindowVtbl :: struct {
	using IUnknownVtbl: win.IUnknownVtbl,
	GetWindow:            proc "system" (this: ^IOleWindow, phwnd: ^win.HWND) -> win.HRESULT,
	ContextSensitiveHelp: proc "system" (this: ^IOleWindow, fEnterMode: win.BOOL) -> win.HRESULT,
}

CF_UNICODETEXT :: 13
GMEM_MOVEABLE :: 0x0002

GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT :: 0x00000002
GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS       :: 0x00000004

shader_source := #load("shader.hlsl", string)

@(private="file")
window_class_atom: win.ATOM

@(private="file")
win_cursors: [bridge.Cursor]win.HCURSOR

TextureSlot :: struct {
	texture: ^d3d11.ITexture2D,
	srv: ^d3d11.IShaderResourceView,
	width: u32,
	height: u32,
	format: bridge.PixelFormat,
	in_use: bool,
}

DX11Renderer :: struct {
	hwnd: win.HWND,        // Our child window
	parent_hwnd: win.HWND,  // DAW's parent window
	device: ^d3d11.IDevice,
	device_context: ^d3d11.IDeviceContext,
	swap_chain: ^dxgi.ISwapChain,

	render_target_view: ^d3d11.IRenderTargetView,

	vertex_shader: ^d3d11.IVertexShader,
	pixel_shader: ^d3d11.IPixelShader,
	input_layout: ^d3d11.IInputLayout,

	instance_buffer: ^d3d11.IBuffer,
	instance_capacity: u32,

	uniform_buffer: ^d3d11.IBuffer,
	uniforms: bridge.UniformBuffer,

	textures: [bridge.MAX_TEXTURES]TextureSlot,
	next_texture_slot: u32,
	sampler: ^d3d11.ISamplerState,

	blend_states: [bridge.BlendMode]^d3d11.IBlendState,
	rasterizer_state: ^d3d11.IRasterizerState,

	// logical = points for UI, physical = actual pixels
	logical_width: i32,
	logical_height: i32,
	scale_factor: f32,
	physical_width: i32,
	physical_height: i32,

	white_texture: bridge.TextureHandle,

	input: ^bridge.InputQueue,
	buttons: bit_set[bridge.MouseButton], // held, for capture
	editing: bool, // keys go to the parent otherwise
	cursor: bridge.Cursor,
	dialogs: ^FileDialogInbox,
	drops: FileDropQueue,
	drop_target: ^WinDropTarget,
	ole_ready: bool,
	prev_focus: win.HWND,
	high_surrogate: u16,
	on_repaint: proc "c" (data: rawptr, force: bool),
	on_repaint_data: rawptr,
	parent_old_wnd_proc: win.WNDPROC,
	key_hook: win.HHOOK,
	ctx: runtime.Context,
}

@(private="file")
prop_renderer: win.LPCWSTR = win.L("LindaleRenderer")

@(private)
parent_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wParam: win.WPARAM, lParam: win.LPARAM) -> win.LRESULT {
	renderer := transmute(^DX11Renderer)win.GetPropW(hwnd, prop_renderer)
	if renderer == nil {
		return win.DefWindowProcW(hwnd, msg, wParam, lParam)
	}

	if msg == win.WM_SIZE {
		if renderer.on_repaint != nil do renderer.on_repaint(renderer.on_repaint_data, true)
	}

	return win.CallWindowProcW(renderer.parent_old_wnd_proc, hwnd, msg, wParam, lParam)
}

// Renderer lifecycle

// The plugin DLL's own module handle. Registering the window class against
// this (rather than the host's, via GetModuleHandleW(nil)) keys the class to
// this module, so Windows unregisters it automatically when the DLL unloads.
// FROM_ADDRESS resolves the module owning any address; window_class_atom is
// just a file-local symbol that lives in this DLL.
@(private="file")
self_module :: proc() -> win.HINSTANCE {
	hmod: win.HMODULE
	GetModuleHandleExW(
		GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
		win.LPCWSTR(rawptr(&window_class_atom)),
		&hmod)
	return win.HINSTANCE(hmod)
}

_win_cursor :: proc "system" (c: bridge.Cursor) -> win.HCURSOR {
	h := win_cursors[c]
	return h if h != nil else win_cursors[.Default]
}

@(private)
register_window_class :: proc() {
	if window_class_atom != 0 do return

	h_instance := self_module()
	win_cursors = {
		.Default = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32512)), // IDC_ARROW
		.Pointer = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32649)), // IDC_HAND
		.ResizeX = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32644)), // IDC_SIZEWE
		.ResizeY = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32645)), // IDC_SIZENS
		.Text    = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32513)), // IDC_IBEAM
		.Grab    = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32649)), // IDC_HAND
	}
	// a Win32 window class is process-global, so two
	// Lindale plugins in one host must not register the same name
	class_name := win.utf8_to_wstring(fmt.tprintf("LindalePlugin_%s\x00", bridge.BUILD_ID))

	wcex := win.WNDCLASSEXW{
		cbSize = size_of(win.WNDCLASSEXW),
		style = win.CS_DBLCLKS,
		lpfnWndProc = lindale_wndproc,
		hInstance = h_instance,
		lpszClassName = class_name,
		hCursor = win_cursors[.Default],
	}

	window_class_atom = win.RegisterClassExW(&wcex)
	//log.infof("Registered window class, atom: %d", window_class_atom)
}

renderer_create :: proc(parent: rawptr, width, height: i32, dialogs: ^FileDialogInbox) -> bridge.Renderer {
	//log.infof("renderer_create called: parent=%p, size=%dx%d", parent, width, height)

	if parent == nil do return nil

	parent_hwnd := win.HWND(parent)
	renderer := new(DX11Renderer)
	renderer.parent_hwnd = parent_hwnd
	renderer.ctx = context

	register_window_class()

	dpi := win.GetDpiForWindow(parent_hwnd)
	renderer.scale_factor = f32(dpi) / 96.0
	renderer.logical_width = width
	renderer.logical_height = height
	renderer.physical_width = i32(math.round(f32(width) * renderer.scale_factor))
	renderer.physical_height = i32(math.round(f32(height) * renderer.scale_factor))

	h_instance := self_module()

	renderer.hwnd = win.CreateWindowExW(
		0,
		transmute(win.LPCWSTR)uintptr(window_class_atom),
		nil,
		win.WS_CHILD | win.WS_VISIBLE,
		0, 0,
		renderer.physical_width, renderer.physical_height,
		parent_hwnd,
		nil,
		h_instance,
		nil,
	)

	if renderer.hwnd == nil {
		log.error("Failed to create child window")
		free(renderer)
		return nil
	}

	// Store renderer pointer in window user data so WndProc can find it
	win.SetWindowLongPtrW(renderer.hwnd, win.GWLP_USERDATA, transmute(win.LONG_PTR)renderer)
	renderer.dialogs = dialogs

	log.infof("Created child HWND: %p, parent: %p, size: %dx%d", renderer.hwnd, parent_hwnd, renderer.physical_width, renderer.physical_height)

	// Subclass parent window to catch resize events
	win.SetPropW(parent_hwnd, prop_renderer, transmute(win.HANDLE)renderer)
	renderer.parent_old_wnd_proc = transmute(win.WNDPROC)win.SetWindowLongPtrW(parent_hwnd, win.GWLP_WNDPROC, transmute(win.LONG_PTR)parent_wndproc)

	feature_levels := []d3d11.FEATURE_LEVEL{._11_0, ._10_1, ._10_0}
	device_flags: d3d11.CREATE_DEVICE_FLAGS = {}
	when ODIN_DEBUG {
		device_flags += {.DEBUG}
	}

	hr := d3d11.CreateDevice(
		nil,
		.HARDWARE,
		nil,
		device_flags,
		raw_data(feature_levels),
		u32(len(feature_levels)),
		d3d11.SDK_VERSION,
		&renderer.device,
		nil,
		&renderer.device_context,
	)
	if hr < 0 {
		free(renderer)
		return nil
	}

	dxgi_device: ^dxgi.IDevice
	hr = renderer.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dxgi_device))
	if hr < 0 {
		renderer.device->Release()
		free(renderer)
		return nil
	}
	defer dxgi_device->Release()

	adapter: ^dxgi.IAdapter
	hr = dxgi_device->GetAdapter(&adapter)
	if hr < 0 {
		renderer.device->Release()
		free(renderer)
		return nil
	}
	defer adapter->Release()

	factory: ^dxgi.IFactory
	hr = adapter->GetParent(dxgi.IFactory_UUID, (^rawptr)(&factory))
	if hr < 0 {
		renderer.device->Release()
		free(renderer)
		return nil
	}
	defer factory->Release()

	swap_chain_desc := dxgi.SWAP_CHAIN_DESC{
		BufferDesc = {
			Width = u32(renderer.physical_width),
			Height = u32(renderer.physical_height),
			RefreshRate = {Numerator = 60, Denominator = 1},
			Format = .B8G8R8A8_UNORM,
		},
		SampleDesc = {Count = 1, Quality = 0},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = 2,
		OutputWindow = renderer.hwnd,
		Windowed = true,
		SwapEffect = .DISCARD,
	}

	hr = factory->CreateSwapChain(renderer.device, &swap_chain_desc, &renderer.swap_chain)
	if hr < 0 {
		renderer.device->Release()
		free(renderer)
		return nil
	}

	if !create_render_target_view(renderer) {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	if !create_pipeline(renderer) {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	if !create_instance_buffer(renderer, bridge.INITIAL_INSTANCE_CAPACITY) {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	uniform_buffer_desc := d3d11.BUFFER_DESC{
		ByteWidth = size_of(bridge.UniformBuffer),
		Usage = .DYNAMIC,
		BindFlags = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	hr = renderer.device->CreateBuffer(&uniform_buffer_desc, nil, &renderer.uniform_buffer)
	if hr < 0 {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	sampler_desc := d3d11.SAMPLER_DESC{
		Filter = .MIN_MAG_MIP_LINEAR,
		AddressU = .CLAMP,
		AddressV = .CLAMP,
		AddressW = .CLAMP,
		ComparisonFunc = .NEVER,
		MinLOD = 0,
		MaxLOD = d3d11.FLOAT32_MAX,
	}
	hr = renderer.device->CreateSamplerState(&sampler_desc, &renderer.sampler)
	if hr < 0 {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	for mode in bridge.BlendMode {
		blend_desc := d3d11.BLEND_DESC{
			RenderTarget = {
				0 = {
					BlendEnable = true,
					SrcBlend = .ONE,
					DestBlend = .INV_SRC_ALPHA,
					BlendOp = .ADD,
					SrcBlendAlpha = .ONE,
					DestBlendAlpha = .INV_SRC_ALPHA,
					BlendOpAlpha = .ADD,
					RenderTargetWriteMask = 0xf,
				},
			},
		}
		rt := &blend_desc.RenderTarget[0]
		switch mode {
		case .Normal:
		case .Additive:
			rt.DestBlend = .ONE
			rt.DestBlendAlpha = .ONE
		case .Multiply:
			rt.SrcBlend = .DEST_COLOR
		case .Max:
			rt.BlendOp = .MAX
			rt.BlendOpAlpha = .MAX
		}
		hr = renderer.device->CreateBlendState(&blend_desc, &renderer.blend_states[mode])
		if hr < 0 {
			renderer_destroy(bridge.Renderer(renderer))
			return nil
		}
	}

	rasterizer_desc := d3d11.RASTERIZER_DESC{
		FillMode = .SOLID,
		CullMode = .NONE,
		FrontCounterClockwise = false,
		DepthClipEnable = false,
		ScissorEnable = true,
		MultisampleEnable = false,
		AntialiasedLineEnable = false,
	}
	hr = renderer.device->CreateRasterizerState(&rasterizer_desc, &renderer.rasterizer_state)
	if hr < 0 {
		renderer_destroy(bridge.Renderer(renderer))
		return nil
	}

	renderer.next_texture_slot = 1
	white_pixel := []u8{255, 255, 255, 255}
	renderer.white_texture = create_texture_internal(renderer, 1, 1, .RGBA8)
	upload_texture_internal(renderer, renderer.white_texture, white_pixel)

	resize_internal(renderer, width, height, renderer.scale_factor)
	_win_drop_register(renderer)

	renderer.key_hook = win.SetWindowsHookExW(win.WH_GETMESSAGE, _win_key_hook, nil, win.GetCurrentThreadId())
	return bridge.Renderer(renderer)
}

renderer_destroy :: proc(r: bridge.Renderer) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return

	if renderer.key_hook != nil do win.UnhookWindowsHookEx(renderer.key_hook)
	_win_cancel_active_dialog(renderer.dialogs)

	// Restore parent wndproc before destroying child
	if renderer.parent_hwnd != nil && renderer.parent_old_wnd_proc != nil {
		win.SetWindowLongPtrW(renderer.parent_hwnd, win.GWLP_WNDPROC, transmute(win.LONG_PTR)renderer.parent_old_wnd_proc)
		win.RemovePropW(renderer.parent_hwnd, prop_renderer)
	}

	_win_drop_unregister(renderer)
	if renderer.hwnd != nil {
		win.DestroyWindow(renderer.hwnd)
	}

	_drop_queue_destroy(&renderer.drops)

	for &slot in renderer.textures {
		if slot.in_use {
			if slot.srv != nil do slot.srv->Release()
			if slot.texture != nil do slot.texture->Release()
		}
	}

	if renderer.rasterizer_state != nil do renderer.rasterizer_state->Release()
	for state in renderer.blend_states do if state != nil do state->Release()
	if renderer.sampler != nil do renderer.sampler->Release()
	if renderer.uniform_buffer != nil do renderer.uniform_buffer->Release()
	if renderer.instance_buffer != nil do renderer.instance_buffer->Release()
	if renderer.input_layout != nil do renderer.input_layout->Release()
	if renderer.pixel_shader != nil do renderer.pixel_shader->Release()
	if renderer.vertex_shader != nil do renderer.vertex_shader->Release()
	if renderer.render_target_view != nil do renderer.render_target_view->Release()
	if renderer.swap_chain != nil do renderer.swap_chain->Release()
	if renderer.device_context != nil do renderer.device_context->Release()
	if renderer.device != nil do renderer.device->Release()

	free(renderer)
}

renderer_set_input :: proc(r: bridge.Renderer, input: ^bridge.InputQueue) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	renderer.input = input
}

renderer_has_keyboard_focus :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^DX11Renderer)r
	return renderer != nil && win.GetFocus() == renderer.hwnd
}

renderer_set_keyboard_focus :: proc(r: bridge.Renderer, focus: bool) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if focus && _dialog_inbox_is_active(renderer.dialogs) do return
	renderer.editing = focus // before focus moves, WM_KILLFOCUS checks it
	if focus {
		prev := win.SetFocus(renderer.hwnd)
		if prev != renderer.hwnd do renderer.prev_focus = prev
	} else {
		if win.GetFocus() == renderer.hwnd {
			win.SetFocus(renderer.prev_focus if win.IsWindow(renderer.prev_focus) else renderer.parent_hwnd)
		}
		renderer.prev_focus = nil
	}
}

renderer_set_repaint_callback :: proc(r: bridge.Renderer, callback: proc "c" (data: rawptr, force: bool), data: rawptr) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	renderer.on_repaint = callback
	renderer.on_repaint_data = data
}

@(private)
get_mouse_pos :: #force_inline proc "contextless" (renderer: ^DX11Renderer, lParam: win.LPARAM) -> bridge.Vec2f {
	x := win.GET_X_LPARAM(lParam)
	y := win.GET_Y_LPARAM(lParam)
	scale := renderer.scale_factor
	return {f32(x) / scale, f32(y) / scale}
}

@(private)
get_modifiers :: proc "contextless" () -> bridge.KeyModifierSet {
	mods: bridge.KeyModifierSet
	if win.GetKeyState(win.VK_SHIFT) < 0 do mods += {.Shift}
	if win.GetKeyState(win.VK_CONTROL) < 0 do mods += {.Ctrl}
	if win.GetKeyState(win.VK_MENU) < 0 do mods += {.Alt}
	if win.GetKeyState(win.VK_LWIN) < 0 || win.GetKeyState(win.VK_RWIN) < 0 do mods += {.Super}
	return mods
}

_vk_to_key :: proc "contextless" (vk: win.WPARAM) -> (bridge.Key, bool) {
	switch vk {
	case win.VK_ESCAPE: return .Escape, true
	case win.VK_RETURN: return .Enter, true
	case win.VK_TAB: return .Tab, true
	case win.VK_BACK: return .Backspace, true
	case win.VK_DELETE: return .Delete, true
	case win.VK_LEFT: return .Left, true
	case win.VK_RIGHT: return .Right, true
	case win.VK_UP: return .Up, true
	case win.VK_DOWN: return .Down, true
	case win.VK_HOME: return .Home, true
	case win.VK_END: return .End, true
	case win.VK_PRIOR: return .PageUp, true
	case win.VK_NEXT: return .PageDown, true
	}
	// lowercase letters are other keys here, 0x61 is numpad 1
	if vk >= 'A' && vk <= 'Z' do return bridge.letter_key(rune(vk))
	return {}, false
}

_win_renderer_of :: proc "contextless" (hwnd: win.HWND) -> ^DX11Renderer {
	// other processes can share our class
	if hwnd == nil || win.GetWindowThreadProcessId(hwnd, nil) != win.GetCurrentThreadId() do return nil
	if win.ATOM(win.GetClassLongPtrW(hwnd, win.GCW_ATOM)) != window_class_atom do return nil
	return transmute(^DX11Renderer)win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)
}

// runs before the host can take Space and Escape as shortcuts
_win_key_hook :: proc "system" (code: i32, wParam: win.WPARAM, lParam: win.LPARAM) -> win.LRESULT {
	if code == win.HC_ACTION && wParam == win.WPARAM(win.PM_REMOVE) {
		msg := (^win.MSG)(uintptr(lParam))
		if _win_take_key(msg^) do msg^ = {message = win.WM_NULL}
	}
	return win.CallNextHookEx(nil, code, wParam, lParam)
}

_win_taken_keys: [256]bool
_win_host_key: win.WPARAM // last key down, if it went to the host

_win_take_key :: proc "contextless" (m: win.MSG) -> bool {
	renderer := _win_renderer_of(m.hwnd)
	switch m.message {
	case win.WM_CHAR, win.WM_DEADCHAR:
		if renderer == nil do return false
		// some hosts beep on leftover characters
		if renderer.editing do lindale_wndproc(m.hwnd, m.message, m.wParam, m.lParam)
		return true

	case win.WM_KEYDOWN, win.WM_KEYUP:
		taken := &_win_taken_keys[m.wParam & 0xFF]
		down := m.message == win.WM_KEYDOWN
		if down && m.lParam & (1 << 30) == 0 do taken^ = _win_wants_key(m)
		if down do _win_host_key = 0 if taken^ else m.wParam
		if !taken^ do return false
		if renderer != nil && renderer.editing {
			msg := m
			win.TranslateMessage(&msg)
			// hosts can subclass our window and eat dispatched keys
			lindale_wndproc(m.hwnd, m.message, m.wParam, m.lParam)
			// characters can get past the hook
			for win.PeekMessageW(&msg, m.hwnd, win.WM_CHAR, win.WM_DEADCHAR, win.PM_REMOVE) {
				if msg.message != win.WM_NULL do lindale_wndproc(msg.hwnd, msg.message, msg.wParam, msg.lParam)
			}
		}
		if !down do taken^ = false
		return true
	}
	return false
}

_win_wants_key :: proc "contextless" (m: win.MSG) -> bool {
	if renderer := _win_renderer_of(m.hwnd); renderer != nil && renderer.editing {
		context = renderer.ctx
		return !_dialog_inbox_is_active(renderer.dialogs) && _win_is_edit_key(m.wParam, get_modifiers())
	}

	if m.wParam != win.VK_ESCAPE do return false
	GA_ROOT :: 2
	root := GetAncestor(m.hwnd, GA_ROOT)
	if root == nil do return false
	found: ^DX11Renderer
	win.EnumChildWindows(root, proc "system" (hwnd: win.HWND, lParam: win.LPARAM) -> win.BOOL {
		r := _win_renderer_of(hwnd)
		if r == nil || r.input == nil || !r.input.wants_escape do return true
		(^^DX11Renderer)(uintptr(lParam))^ = r
		return false
	}, win.LPARAM(uintptr(&found)))
	if found == nil do return false
	context = found.ctx
	if _dialog_inbox_is_active(found.dialogs) do return false
	bridge.input_push(found.input, bridge.KeyEvent{key = .Escape, down = true})
	_send_input(found, bridge.KeyEvent{key = .Escape})
	return true
}

_win_is_edit_key :: proc "contextless" (vk: win.WPARAM, mods: bridge.KeyModifierSet) -> bool {
	switch vk {
	case win.VK_F1 ..= win.VK_F24, win.VK_BROWSER_BACK ..= win.VK_LAUNCH_APP2: return false
	}
	if .Super in mods do return false
	// Ctrl+Alt is AltGr
	if .Ctrl not_in mods || .Alt in mods do return true
	switch vk {
	case 'A', 'C', 'V', 'X', 'Y', 'Z': return true
	case win.VK_LEFT, win.VK_RIGHT, win.VK_UP, win.VK_DOWN, win.VK_HOME, win.VK_END, win.VK_BACK, win.VK_DELETE: return true
	}
	return false
}

_send_input :: proc "contextless" (renderer: ^DX11Renderer, e: bridge.InputEvent) {
	bridge.input_push(renderer.input, e)
	if renderer.on_repaint != nil do renderer.on_repaint(renderer.on_repaint_data, false)
}

_send_button :: proc "contextless" (renderer: ^DX11Renderer, lParam: win.LPARAM, button: bridge.MouseButton, down: bool, double := false) {
	if down {
		renderer.buttons += {button}
		win.SetCapture(renderer.hwnd)
	} else {
		renderer.buttons -= {button}
		if renderer.buttons == {} do win.ReleaseCapture()
	}
	_send_input(renderer, bridge.MouseButtonEvent{button, down, double, get_mouse_pos(renderer, lParam), get_modifiers()})
}

// wheel messages carry screen coordinates
_wheel_pos :: proc "contextless" (renderer: ^DX11Renderer, lParam: win.LPARAM) -> bridge.Vec2f {
	pt := win.POINT{win.GET_X_LPARAM(lParam), win.GET_Y_LPARAM(lParam)}
	win.ScreenToClient(renderer.hwnd, &pt)
	return {f32(pt.x), f32(pt.y)} / renderer.scale_factor
}

_wheel_pixels :: proc "contextless" (wParam: win.WPARAM, setting: win.UINT) -> f32 {
	DEFAULT_LINES :: 3
	lines: win.UINT = DEFAULT_LINES
	win.SystemParametersInfoW(setting, 0, &lines, 0)
	// set to a page per notch, but the panel height isn't known here
	if lines == win.WHEEL_PAGESCROLL do lines = 4 * DEFAULT_LINES
	return f32(win.GET_WHEEL_DELTA_WPARAM(wParam)) / 120.0 * bridge.SCROLL_LINE_PIXELS * f32(lines) / DEFAULT_LINES
}

DLGC_WANTALLKEYS :: 0x0004
MA_NOACTIVATEANDEAT :: 4
FLASHW_CAPTION :: 1

FLASHWINFO :: struct {
	cbSize: win.UINT,
	hwnd: win.HWND,
	dwFlags: win.DWORD,
	uCount: win.UINT,
	dwTimeout: win.DWORD,
}

@(private)
WM_MOUSEHWHEEL :: 0x020E

@(private)
lindale_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wParam: win.WPARAM, lParam: win.LPARAM) -> win.LRESULT {
	renderer := transmute(^DX11Renderer)win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)
	if renderer == nil || renderer.input == nil {
		return win.DefWindowProcW(hwnd, msg, wParam, lParam)
	}

	dialog_open := false
	if renderer.dialogs != nil {
		context = renderer.ctx
		dialog_open = _dialog_inbox_is_active(renderer.dialogs)
	}

	switch msg {
	// activating would flash us in front of the dialog
	case win.WM_MOUSEACTIVATE:
		if dialog_open {
			context = renderer.ctx
			_win_bring_dialog_front(renderer.dialogs)
			return MA_NOACTIVATEANDEAT
		}

	case win.WM_MOUSEMOVE:
		if dialog_open do return 0
		_send_input(renderer, bridge.MouseMoveEvent{get_mouse_pos(renderer, lParam), get_modifiers()})

	// with CS_DBLCLKS the second press arrives as DBLCLK instead of BUTTONDOWN
	case win.WM_LBUTTONDOWN, win.WM_LBUTTONDBLCLK:
		if dialog_open {
			context = renderer.ctx
			_win_bring_dialog_front(renderer.dialogs)
			return 0
		}
		_send_button(renderer, lParam, .Left, true, msg == win.WM_LBUTTONDBLCLK)
	case win.WM_RBUTTONDOWN, win.WM_RBUTTONDBLCLK:
		if dialog_open {
			context = renderer.ctx
			_win_bring_dialog_front(renderer.dialogs)
			return 0
		}
		_send_button(renderer, lParam, .Right, true, msg == win.WM_RBUTTONDBLCLK)
	case win.WM_MBUTTONDOWN, win.WM_MBUTTONDBLCLK:
		if dialog_open {
			context = renderer.ctx
			_win_bring_dialog_front(renderer.dialogs)
			return 0
		}
		_send_button(renderer, lParam, .Middle, true, msg == win.WM_MBUTTONDBLCLK)
	case win.WM_LBUTTONUP:
		if dialog_open do return 0
		_send_button(renderer, lParam, .Left, false)
	case win.WM_RBUTTONUP:
		if dialog_open do return 0
		_send_button(renderer, lParam, .Right, false)
	case win.WM_MBUTTONUP:
		if dialog_open do return 0
		_send_button(renderer, lParam, .Middle, false)

	case win.WM_MOUSEWHEEL:
		if dialog_open do return 0
		delta := bridge.Vec2f{0, _wheel_pixels(wParam, win.SPI_GETWHEELSCROLLLINES)}
		_send_input(renderer, bridge.MouseWheelEvent{delta, _wheel_pos(renderer, lParam), get_modifiers()})

	case WM_MOUSEHWHEEL:
		if dialog_open do return 0
		delta := bridge.Vec2f{-_wheel_pixels(wParam, win.SPI_GETWHEELSCROLLCHARS), 0}
		_send_input(renderer, bridge.MouseWheelEvent{delta, _wheel_pos(renderer, lParam), get_modifiers()})

	// capture lost mid-drag, so no button up will arrive
	// no repaint here or on focus loss, both can arrive while the window is destroyed
	case win.WM_CAPTURECHANGED:
		if transmute(win.HWND)lParam != hwnd && renderer.buttons != {} {
			renderer.buttons = {}
			bridge.input_push(renderer.input, bridge.FocusLostEvent{})
		}

	// hosts that use dialog navigation would take arrows and tab
	case win.WM_GETDLGCODE:
		if !dialog_open && renderer.editing do return DLGC_WANTALLKEYS

	// key up always, or keys stick
	case win.WM_KEYDOWN, win.WM_SYSKEYDOWN, win.WM_KEYUP, win.WM_SYSKEYUP:
		if dialog_open do break
		down := msg == win.WM_KEYDOWN || msg == win.WM_SYSKEYDOWN
		sys := msg == win.WM_SYSKEYDOWN || msg == win.WM_SYSKEYUP
		key, ok := _vk_to_key(wParam)
		// Alt and a letter is a menu shortcut
		if msg == win.WM_SYSKEYDOWN && wParam >= 'A' && wParam <= 'Z' do ok = false
		host_repeat := lParam & (1 << 30) != 0 && wParam == _win_host_key
		take := _win_taken_keys[wParam & 0xFF] || (down && !host_repeat && renderer.editing && (ok || !sys) && _win_is_edit_key(wParam, get_modifiers()))
		if ok && (take || !down) do _send_input(renderer, bridge.KeyEvent{key, down, down && lParam & (1 << 30) != 0, get_modifiers()})
		if take do return 0
		// posting makes some hosts beep
		if !sys do SendNotifyMessageW(renderer.parent_hwnd, msg, wParam, lParam)

	// surrogate pairs arrive as two messages
	case win.WM_CHAR:
		if dialog_open || !renderer.editing do break
		repeat := lParam & (1 << 30) != 0 && lParam & (1 << 31) == 0
		if repeat && _win_host_key != 0 do return 0
		c := u16(wParam)
		if c >= 0xD800 && c < 0xDC00 {
			renderer.high_surrogate = c
			return 0
		}
		r := rune(c)
		if c >= 0xDC00 && c < 0xE000 {
			if renderer.high_surrogate == 0 do return 0
			r = 0x10000 + (rune(renderer.high_surrogate) - 0xD800) << 10 + (r - 0xDC00)
		}
		renderer.high_surrogate = 0
		_send_input(renderer, bridge.TextEvent{r})
		return 0

	case win.WM_KILLFOCUS:
		renderer.high_surrogate = 0
		// editing is already off when we gave focus away ourselves
		if renderer.editing do bridge.input_push(renderer.input, bridge.FocusLostEvent{})

	case win.WM_SETCURSOR:
		if win.LOWORD(u32(lParam)) == win.HTCLIENT {
			win.SetCursor(_win_cursor(.Default if dialog_open else renderer.cursor))
			return 1
		}
	}

	return win.DefWindowProcW(hwnd, msg, wParam, lParam)
}

renderer_set_cursor :: proc(r: bridge.Renderer, c: bridge.Cursor) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	renderer.cursor = c
	if _dialog_inbox_is_active(renderer.dialogs) {
		win.SetCursor(_win_cursor(.Default))
		return
	}
	win.SetCursor(_win_cursor(c))
}

renderer_clipboard_get :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> string {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return ""
	if !OpenClipboard(renderer.hwnd) do return ""
	defer CloseClipboard()
	h := GetClipboardData(CF_UNICODETEXT)
	if h == nil do return ""
	ptr := win.GlobalLock(win.HGLOBAL(h))
	if ptr == nil do return ""
	defer win.GlobalUnlock(win.HGLOBAL(h))
	s, err := win.wstring_to_utf8(win.wstring(ptr), -1, alloc)
	return s if err == nil else ""
}

renderer_clipboard_set :: proc(r: bridge.Renderer, text: string) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if !OpenClipboard(renderer.hwnd) do return
	defer CloseClipboard()
	EmptyClipboard()
	w := win.utf8_to_utf16(text, context.temp_allocator)
	nbytes := uint(len(w) + 1) * size_of(u16)
	h := win.HGLOBAL(win.GlobalAlloc(GMEM_MOVEABLE, nbytes))
	if h == nil do return
	ptr := win.GlobalLock(h)
	if ptr == nil {
		win.GlobalFree(h)
		return
	}
	if len(w) > 0 do mem.copy(ptr, raw_data(w), len(w) * size_of(u16))
	([^]u16)(ptr)[len(w)] = 0
	win.GlobalUnlock(h)
	if SetClipboardData(CF_UNICODETEXT, win.HANDLE(h)) == nil {
		win.GlobalFree(h)
	}
}

WinDialogFilter :: struct {
	name: string,
	spec: string,
	save_ext: string,
}

WinDialogJob :: struct {
	inbox: ^FileDialogInbox,
	id: u32,
	mode: bridge.FileDialogMode,
	title: string,
	directory: string,
	file_name: string,
	filters: []WinDialogFilter,
	pick_folders: bool,
	skip_overwrite_prompt: bool,
	hmod: win.HMODULE,
	logger: runtime.Logger,
}

WinDialogEvents :: struct {
	vtbl: ^win.IFileDialogEventsVtbl,
	inbox: ^FileDialogInbox,
	job: ^WinDialogJob,
}

_win_events_qi :: proc "system" (this: ^win.IUnknown, riid: win.REFIID, ppv: ^rawptr) -> win.HRESULT {
	if ppv == nil do return WIN_E_NOINTERFACE
	if riid != nil && (riid^ == _IID_IUnknown || riid^ == _IID_IFileDialogEvents) {
		ppv^ = this
		return win.S_OK
	}
	ppv^ = nil
	return WIN_E_NOINTERFACE
}

_win_events_addref :: proc "system" (this: ^win.IUnknown) -> win.ULONG {
	return 1
}

_win_events_release :: proc "system" (this: ^win.IUnknown) -> win.ULONG {
	return 1
}

_win_events_folder_change :: proc "system" (this: ^win.IFileDialogEvents, pfd: ^win.IFileDialog) -> win.HRESULT {
	ev := (^WinDialogEvents)(this)
	if ev == nil || ev.inbox == nil || pfd == nil do return win.S_OK
	context = runtime.default_context()
	ole_win: ^IOleWindow
	if pfd->QueryInterface(&_IID_IOleWindow, (^rawptr)(&ole_win)) >= 0 && ole_win != nil {
		hwnd: win.HWND
		if ole_win->GetWindow(&hwnd) >= 0 && hwnd != nil {
			sync.mutex_lock(&ev.inbox.mu)
			ev.inbox.win_hwnd = rawptr(hwnd)
			cancel := ev.inbox.cancel_requested || !ev.inbox.alive
			sync.mutex_unlock(&ev.inbox.mu)
			if cancel {
				pfd->Close(WIN_HRESULT_CANCELLED)
			}
		}
		ole_win->Release()
	}
	return win.S_OK
}

// the dialog's own prompt can ask about a different name than it returns, so ask about ours
_win_events_file_ok :: proc "system" (this: ^win.IFileDialogEvents, pfd: ^win.IFileDialog) -> win.HRESULT {
	ev := (^WinDialogEvents)(this)
	if ev.job.mode != .Save || ev.job.skip_overwrite_prompt do return win.S_OK
	context = runtime.default_context()
	path, ok := _win_save_path(pfd, ev.job)
	if !ok do return win.S_OK // reported after Show
	defer delete(path)
	if win.GetFileAttributesW(win.utf8_to_wstring(path, context.temp_allocator)) == win.INVALID_FILE_ATTRIBUTES do return win.S_OK

	sync.mutex_lock(&ev.inbox.mu)
	hwnd := win.HWND(ev.inbox.win_hwnd)
	sync.mutex_unlock(&ev.inbox.mu)
	name := path[strings.last_index_byte(path, '\\') + 1:]
	msg := _dialog_overwrite_message(name)
	title := ev.job.title if ev.job.title != "" else name
	answer := win.MessageBoxW(
		hwnd,
		win.utf8_to_wstring(msg, context.temp_allocator),
		win.utf8_to_wstring(title, context.temp_allocator),
		win.MB_YESNO | win.MB_ICONWARNING | win.MB_DEFBUTTON2,
	)
	return win.S_OK if answer == win.IDYES else win.S_FALSE
}

_win_events_noop_fd :: proc "system" (this: ^win.IFileDialogEvents, pfd: ^win.IFileDialog) -> win.HRESULT {
	return WIN_E_NOTIMPL
}

_win_events_noop_folder :: proc "system" (this: ^win.IFileDialogEvents, pfd: ^win.IFileDialog, psi: ^win.IShellItem) -> win.HRESULT {
	return WIN_E_NOTIMPL
}

_win_events_noop_resp :: proc "system" (this: ^win.IFileDialogEvents, pfd: ^win.IFileDialog, psi: ^win.IShellItem, resp: ^win.FDE_SHAREVIOLATION_RESPONSE) -> win.HRESULT {
	return WIN_E_NOTIMPL
}

_win_dialog_events_vtbl := win.IFileDialogEventsVtbl{
	QueryInterface    = _win_events_qi,
	AddRef            = _win_events_addref,
	Release           = _win_events_release,
	OnFileOk          = _win_events_file_ok,
	OnFolderChanging  = _win_events_noop_folder,
	OnFolderChange    = _win_events_folder_change,
	OnSelectionChange = _win_events_noop_fd,
	OnShareViolation  = _win_events_noop_resp,
	OnTypeChange      = _win_events_noop_fd,
	OnOverwrite       = _win_events_noop_resp,
}

_win_bring_dialog_front :: proc(inbox: ^FileDialogInbox) {
	if inbox == nil do return
	sync.mutex_lock(&inbox.mu)
	hwnd_raw := inbox.win_hwnd
	sync.mutex_unlock(&inbox.mu)
	if hwnd_raw == nil do return
	hwnd := win.HWND(hwnd_raw)
	if !win.IsWindow(hwnd) do return
	target := GetLastActivePopup(hwnd)
	if target == nil || !win.IsWindow(target) do target = hwnd
	win.SetForegroundWindow(target)
	// what windows does for a click behind a modal dialog
	win.MessageBeep(win.MB_OK)
	FlashWindowEx(&{size_of(FLASHWINFO), target, FLASHW_CAPTION, 6, 60})
}

_win_cancel_active_dialog :: proc(inbox: ^FileDialogInbox) {
	active, hwnd_raw := _dialog_inbox_request_cancel(inbox)
	if !active do return
	IDCANCEL :: 2
	IDNO :: 7
	TDM_CLICK_BUTTON :: 0x0466 // WM_USER + 102, dismisses TaskDialog prompts like Confirm Save As
	deadline := time.tick_now()
	for _dialog_inbox_is_active(inbox) {
		_, hwnd_raw = _dialog_inbox_request_cancel(inbox)
		if hwnd_raw != nil {
			hwnd := win.HWND(hwnd_raw)
			if win.IsWindow(hwnd) {
				popup := GetLastActivePopup(hwnd)
				if popup != nil && popup != hwnd && win.IsWindow(popup) {
					win.PostMessageW(popup, TDM_CLICK_BUTTON, IDNO, 0)
					win.PostMessageW(popup, TDM_CLICK_BUTTON, IDCANCEL, 0)
					win.PostMessageW(popup, win.WM_COMMAND, IDNO, 0)
					win.PostMessageW(popup, win.WM_COMMAND, IDCANCEL, 0)
					win.PostMessageW(popup, win.WM_CLOSE, 0, 0)
				}
				win.PostMessageW(hwnd, win.WM_COMMAND, IDCANCEL, 0)
				win.PostMessageW(hwnd, win.WM_CLOSE, 0, 0)
			}
		}
		if time.duration_milliseconds(time.tick_since(deadline)) >= 1500 do break
		time.sleep(15 * time.Millisecond)
	}
}

_win_clone_filters :: proc(filters: []bridge.FileFilter) -> []WinDialogFilter {
	if len(filters) == 0 do return nil
	out := make([]WinDialogFilter, len(filters))
	for f, i in filters {
		b := strings.builder_make(context.temp_allocator)
		if len(f.extensions) == 0 {
			strings.write_string(&b, "*.*")
		} else {
			for ext, j in f.extensions {
				if j > 0 do strings.write_byte(&b, ';')
				clean := _dialog_clean_ext(ext)
				if clean == "" {
					strings.write_string(&b, "*.*")
				} else {
					strings.write_string(&b, "*.")
					strings.write_string(&b, clean)
				}
			}
		}
		spec := strings.to_string(b)
		label := f.name if f.name != "" else spec
		out[i] = {
			name = strings.clone(label),
			spec = strings.clone(spec),
			save_ext = strings.clone(_dialog_save_default_ext(filters[i:i + 1])),
		}
	}
	return out
}

_win_free_job :: proc(job: ^WinDialogJob) {
	delete(job.title)
	delete(job.directory)
	delete(job.file_name)
	for f in job.filters {
		delete(f.name)
		delete(f.spec)
		delete(f.save_ext)
	}
	delete(job.filters)
	free(job)
}

_win_shell_item_path :: proc(item: ^win.IShellItem) -> (path: string, ok: bool) {
	wpath: win.LPWSTR
	hr := item->GetDisplayName(.FILESYSPATH, &wpath)
	if hr < 0 || wpath == nil do return "", false
	defer win.CoTaskMemFree(wpath)
	s, err := win.wstring_to_utf8(win.wstring(wpath), -1, context.allocator)
	if err != nil do return "", false
	return s, true
}

_win_save_path :: proc(dlg: ^win.IFileDialog, job: ^WinDialogJob) -> (path: string, ok: bool) {
	item: ^win.IShellItem
	if dlg->GetResult(&item) < 0 || item == nil do return "", false
	defer item->Release()
	typed := _win_shell_item_path(item) or_return
	defer delete(typed)
	ext := ""
	index: win.UINT // from 1
	if dlg->GetFileTypeIndex(&index) >= 0 && index > 0 && int(index) <= len(job.filters) {
		ext = job.filters[index - 1].save_ext
	}
	path, _ = _dialog_apply_save_ext(typed, ext)
	return path, true
}

_win_dialog_run :: proc(job: ^WinDialogJob) {
	inbox := job.inbox
	id := job.id
	defer {
		_win_free_job(job)
		_dialog_inbox_release(inbox)
	}

	if _dialog_inbox_is_cancelled(inbox) {
		_dialog_inbox_finish(inbox, id, nil, .Cancelled)
		return
	}

	com_hr := win.CoInitializeEx(nil, .APARTMENTTHREADED | .DISABLE_OLE1DDE)
	if com_hr < 0 {
		if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog CoInitializeEx failed: 0x%08x", u32(com_hr))
		_dialog_inbox_finish(inbox, id, nil, .Failed)
		return
	}
	defer win.CoUninitialize()

	dlg: ^win.IFileDialog
	open_dlg: ^win.IFileOpenDialog
	hr: win.HRESULT
	if job.mode == .Save {
		hr = win.CoCreateInstance(win.CLSID_FileSaveDialog, nil, win.CLSCTX_INPROC_SERVER, win.IID_IFileDialog, (^rawptr)(&dlg))
	} else {
		hr = win.CoCreateInstance(win.CLSID_FileOpenDialog, nil, win.CLSCTX_INPROC_SERVER, win.IID_IFileOpenDialog, (^rawptr)(&open_dlg))
		if hr >= 0 && open_dlg != nil do dlg = &open_dlg.IFileDialog
	}
	if hr < 0 || dlg == nil {
		if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog CoCreateInstance failed: 0x%08x", u32(hr))
		_dialog_inbox_finish(inbox, id, nil, .Failed)
		return
	}
	defer dlg->Release()

	opts: win.FILEOPENDIALOGOPTIONS
	if hr = dlg->GetOptions(&opts); hr < 0 {
		if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog GetOptions failed: 0x%08x", u32(hr))
		_dialog_inbox_finish(inbox, id, nil, .Failed)
		return
	}
	opts |= win.FOS_NOCHANGEDIR | win.FOS_FORCEFILESYSTEM
	switch job.mode {
	case .Open:
		opts |= win.FOS_PATHMUSTEXIST | win.FOS_FILEMUSTEXIST
		opts &~= win.FOS_ALLOWMULTISELECT
		if job.pick_folders do opts |= win.FOS_PICKFOLDERS
	case .OpenMultiple:
		opts |= win.FOS_PATHMUSTEXIST | win.FOS_FILEMUSTEXIST | win.FOS_ALLOWMULTISELECT
		if job.pick_folders do opts |= win.FOS_PICKFOLDERS
	case .Save:
		opts |= win.FOS_PATHMUSTEXIST
		opts &~= win.FOS_OVERWRITEPROMPT // see _win_events_file_ok
	}
	if hr = dlg->SetOptions(opts); hr < 0 {
		if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog SetOptions failed: 0x%08x", u32(hr))
		_dialog_inbox_finish(inbox, id, nil, .Failed)
		return
	}

	if job.title != "" {
		dlg->SetTitle(win.utf8_to_wstring(job.title, context.temp_allocator))
	}
	if job.directory != "" {
		norm, _ := strings.replace_all(job.directory, "/", "\\", context.temp_allocator)
		wdir := win.utf8_to_wstring(norm, context.temp_allocator)
		folder: ^win.IShellItem
		if win.SHCreateItemFromParsingName(wdir, nil, win.IID_IShellItem, (^rawptr)(&folder)) >= 0 && folder != nil {
			dlg->SetFolder(folder)
			folder->Release()
		}
	}
	if !job.pick_folders && job.file_name != "" {
		dlg->SetFileName(win.utf8_to_wstring(job.file_name, context.temp_allocator))
	}
	if !job.pick_folders && len(job.filters) > 0 {
		specs := make([]win.COMDLG_FILTERSPEC, len(job.filters), context.temp_allocator)
		for f, i in job.filters {
			specs[i] = {
				pszName = win.utf8_to_wstring(f.name, context.temp_allocator),
				pszSpec = win.utf8_to_wstring(f.spec, context.temp_allocator),
			}
		}
		if hr = dlg->SetFileTypes(u32(len(specs)), raw_data(specs)); hr >= 0 {
			dlg->SetFileTypeIndex(1)
		}
	} else if job.mode == .Save {
		// the type box is blank without this
		spec := win.COMDLG_FILTERSPEC{pszName = win.L("*.*"), pszSpec = win.L("*.*")}
		dlg->SetFileTypes(1, &spec)
	}

	events := WinDialogEvents{
		vtbl = &_win_dialog_events_vtbl,
		inbox = inbox,
		job = job,
	}
	cookie: win.DWORD
	if hr = dlg->Advise((^win.IFileDialogEvents)(&events), &cookie); hr < 0 {
		if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog Advise failed: 0x%08x", u32(hr))
		_dialog_inbox_finish(inbox, id, nil, .Failed)
		return
	}
	defer dlg->Unadvise(cookie)

	if _dialog_inbox_is_cancelled(inbox) {
		_dialog_inbox_finish(inbox, id, nil, .Cancelled)
		return
	}

	// nil owner so the DAW is never disabled or cross-thread input-attached
	show_hr := dlg->Show(nil)
	if _dialog_inbox_is_cancelled(inbox) || show_hr == WIN_HRESULT_CANCELLED {
		_dialog_inbox_finish(inbox, id, nil, .Cancelled)
		return
	}
	if show_hr < 0 {
		if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog Show failed: 0x%08x", u32(show_hr))
		_dialog_inbox_finish(inbox, id, nil, .Failed)
		return
	}

	paths := make([dynamic]string)
	if job.mode == .OpenMultiple {
		items: ^win.IShellItemArray
		if hr = open_dlg->GetResults(&items); hr < 0 || items == nil {
			if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog GetResults failed: 0x%08x", u32(hr))
			_dialog_inbox_finish(inbox, id, paths, .Failed)
			return
		}
		defer items->Release()
		count: win.DWORD
		if hr = items->GetCount(&count); hr < 0 {
			if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog GetCount failed: 0x%08x", u32(hr))
			_dialog_inbox_finish(inbox, id, paths, .Failed)
			return
		}
		for i in 0 ..< count {
			item: ^win.IShellItem
			if items->GetItemAt(i, &item) < 0 || item == nil do continue
			if s, ok := _win_shell_item_path(item); ok do append(&paths, s)
			item->Release()
		}
	} else if job.mode == .Save {
		path, ok := _win_save_path(dlg, job)
		if !ok {
			if _dialog_inbox_is_alive(inbox) do log.error("file dialog failed to read the save path")
			_dialog_inbox_finish(inbox, id, paths, .Failed)
			return
		}
		append(&paths, path)
	} else {
		item: ^win.IShellItem
		if hr = dlg->GetResult(&item); hr < 0 || item == nil {
			if _dialog_inbox_is_alive(inbox) do log.errorf("file dialog GetResult failed: 0x%08x", u32(hr))
			_dialog_inbox_finish(inbox, id, paths, .Failed)
			return
		}
		defer item->Release()
		if s, ok := _win_shell_item_path(item); ok {
			append(&paths, s)
		} else {
			if _dialog_inbox_is_alive(inbox) do log.error("file dialog failed to read filesystem path")
			_dialog_inbox_finish(inbox, id, paths, .Failed)
			return
		}
	}
	_dialog_inbox_finish(inbox, id, paths, .Accepted)
}

_win_dialog_thread :: proc "system" (raw: rawptr) -> win.DWORD {
	job := (^WinDialogJob)(raw)
	hmod := job.hmod
	{
		context = runtime.default_context()
		context.logger = job.logger
		defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		defer runtime.run_thread_local_cleaners()
		_win_dialog_run(job)
	}
	if hmod != nil do win.FreeLibraryAndExitThread(hmod, 0)
	return 0
}

renderer_file_dialog_open :: proc(r: bridge.Renderer, id: u32, req: bridge.FileDialogRequest) -> bool {
	renderer := cast(^DX11Renderer)r
	if renderer == nil || (req.mode == .Save && req.pick_folders) do return false
	if !_dialog_inbox_try_begin(renderer.dialogs, id) do return false

	// keeps our code mapped while the dialog thread runs
	hmod: win.HMODULE
	if !GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, win.LPCWSTR(rawptr(&window_class_atom)), &hmod) {
		_dialog_inbox_abort(renderer.dialogs)
		return false
	}

	job := new(WinDialogJob)
	job^ = {
		inbox = renderer.dialogs,
		id = id,
		mode = req.mode,
		title = strings.clone(req.title),
		directory = strings.clone(req.directory),
		file_name = strings.clone(req.file_name),
		filters = _win_clone_filters(req.filters) if !req.pick_folders else nil,
		pick_folders = req.pick_folders,
		skip_overwrite_prompt = req.skip_overwrite_prompt,
		hmod = hmod,
		logger = renderer.ctx.logger,
	}
	h := win.CreateThread(nil, 0, _win_dialog_thread, job, 0, nil)
	if h == nil {
		_win_free_job(job)
		_dialog_inbox_abort(renderer.dialogs)
		win.FreeLibrary(hmod)
		return false
	}
	win.CloseHandle(h)

	if renderer.buttons != {} {
		renderer.buttons = {}
		if win.GetCapture() == renderer.hwnd do win.ReleaseCapture()
	}
	if renderer.editing do renderer_set_keyboard_focus(r, false)
	renderer.high_surrogate = 0
	win.SetCursor(_win_cursor(.Default))
	if renderer.input != nil do bridge.input_push(renderer.input, bridge.FocusLostEvent{})
	return true
}

renderer_file_dialog_poll :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> (id: u32, paths: []string, status: bridge.FileDialogStatus, ok: bool) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return 0, nil, {}, false
	return _dialog_inbox_poll(renderer.dialogs, alloc)
}

renderer_file_dialog_active :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return false
	return _dialog_inbox_is_active(renderer.dialogs)
}

renderer_file_drop_poll :: proc(r: bridge.Renderer, alloc: mem.Allocator) -> (paths: []string, pos: bridge.Vec2f, ok: bool) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return nil, {}, false
	return _drop_queue_poll(&renderer.drops, alloc)
}

renderer_file_drop_hover :: proc(r: bridge.Renderer) -> (pos: bridge.Vec2f, hovering: bool) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return {}, false
	return renderer.drops.hover_pos, renderer.drops.hovering
}

renderer_file_drop_accept :: proc(r: bridge.Renderer, accept: bool) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	renderer.drops.accept = accept
}

_IID_IDropTarget := win.GUID{0x00000122, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}

DROPEFFECT_COPY :: 1
DROPEFFECT_LINK :: 4
DVASPECT_CONTENT :: 1
TYMED_HGLOBAL :: 1

FORMATETC :: struct {
	cfFormat: win.WORD,
	ptd: rawptr,
	dwAspect: win.DWORD,
	lindex: win.LONG,
	tymed: win.DWORD,
}

STGMEDIUM :: struct {
	tymed: win.DWORD,
	hGlobal: win.HGLOBAL,
	pUnkForRelease: ^win.IUnknown,
}

IDataObject :: struct {
	using Vtbl: ^IDataObjectVtbl,
}

// the rest of the vtable is unused
IDataObjectVtbl :: struct {
	using IUnknownVtbl: win.IUnknownVtbl,
	GetData:      proc "system" (this: ^IDataObject, format: ^FORMATETC, medium: ^STGMEDIUM) -> win.HRESULT,
	GetDataHere:  proc "system" (this: ^IDataObject, format: ^FORMATETC, medium: ^STGMEDIUM) -> win.HRESULT,
	QueryGetData: proc "system" (this: ^IDataObject, format: ^FORMATETC) -> win.HRESULT,
}

IDropTargetVtbl :: struct {
	using IUnknownVtbl: win.IUnknownVtbl,
	DragEnter: proc "system" (this: ^WinDropTarget, data: ^IDataObject, keys: win.DWORD, pt: win.POINT, effect: ^win.DWORD) -> win.HRESULT,
	DragOver:  proc "system" (this: ^WinDropTarget, keys: win.DWORD, pt: win.POINT, effect: ^win.DWORD) -> win.HRESULT,
	DragLeave: proc "system" (this: ^WinDropTarget) -> win.HRESULT,
	Drop:      proc "system" (this: ^WinDropTarget, data: ^IDataObject, keys: win.DWORD, pt: win.POINT, effect: ^win.DWORD) -> win.HRESULT,
}

// COM can hold this longer than the view lives
WinDropTarget :: struct {
	vtbl: ^IDropTargetVtbl,
	refs: win.ULONG,
	renderer: ^DX11Renderer, // nil after the view closes
	has_files: bool,
	allocator: mem.Allocator,
}

_win_hdrop_format := FORMATETC{
	cfFormat = win.CF_HDROP,
	dwAspect = DVASPECT_CONTENT,
	lindex = -1,
	tymed = TYMED_HGLOBAL,
}

_win_drop_qi :: proc "system" (this: ^win.IUnknown, riid: win.REFIID, ppv: ^rawptr) -> win.HRESULT {
	if ppv == nil do return WIN_E_NOINTERFACE
	if riid != nil && (riid^ == _IID_IUnknown || riid^ == _IID_IDropTarget) {
		_win_drop_addref(this)
		ppv^ = this
		return win.S_OK
	}
	ppv^ = nil
	return WIN_E_NOINTERFACE
}

_win_drop_addref :: proc "system" (this: ^win.IUnknown) -> win.ULONG {
	target := (^WinDropTarget)(this)
	return sync.atomic_add(&target.refs, 1) + 1
}

_win_drop_release :: proc "system" (this: ^win.IUnknown) -> win.ULONG {
	target := (^WinDropTarget)(this)
	left := sync.atomic_sub(&target.refs, 1) - 1
	if left == 0 {
		context = runtime.default_context()
		free(target, target.allocator)
	}
	return left
}

_win_drop_hover :: proc(target: ^WinDropTarget, pt: win.POINT, effect: ^win.DWORD) {
	allowed := effect^
	effect^ = 0
	r := target.renderer
	if r == nil do return
	r.drops.hovering = target.has_files && !_dialog_inbox_is_active(r.dialogs)
	if !r.drops.hovering do return
	client := pt
	win.ScreenToClient(r.hwnd, &client)
	r.drops.hover_pos = bridge.Vec2f{f32(client.x), f32(client.y)} / r.scale_factor
	if !r.drops.accept do return
	effect^ = DROPEFFECT_COPY if allowed & DROPEFFECT_COPY != 0 else allowed & DROPEFFECT_LINK
}

_win_drop_enter :: proc "system" (this: ^WinDropTarget, data: ^IDataObject, keys: win.DWORD, pt: win.POINT, effect: ^win.DWORD) -> win.HRESULT {
	context = runtime.default_context()
	this.has_files = data != nil && data->QueryGetData(&_win_hdrop_format) == win.S_OK
	_win_drop_hover(this, pt, effect)
	return win.S_OK
}

_win_drop_over :: proc "system" (this: ^WinDropTarget, keys: win.DWORD, pt: win.POINT, effect: ^win.DWORD) -> win.HRESULT {
	context = runtime.default_context()
	_win_drop_hover(this, pt, effect)
	return win.S_OK
}

_win_drop_leave :: proc "system" (this: ^WinDropTarget) -> win.HRESULT {
	if this.renderer != nil do this.renderer.drops.hovering = false
	return win.S_OK
}

_win_drop_drop :: proc "system" (this: ^WinDropTarget, data: ^IDataObject, keys: win.DWORD, pt: win.POINT, effect: ^win.DWORD) -> win.HRESULT {
	r := this.renderer
	if r == nil {
		effect^ = 0
		return win.S_OK
	}
	context = r.ctx
	allowed := effect^
	_win_drop_hover(this, pt, effect)
	// a fresh answer for where it was dropped
	if r.on_repaint != nil do r.on_repaint(r.on_repaint_data, true)
	effect^ = allowed
	_win_drop_hover(this, pt, effect)
	r.drops.hovering = false
	if effect^ == 0 do return win.S_OK

	medium: STGMEDIUM
	if data->GetData(&_win_hdrop_format, &medium) < 0 {
		effect^ = 0
		return win.S_OK
	}
	defer ReleaseStgMedium(&medium)
	hdrop := win.HDROP(medium.hGlobal)
	count := win.DragQueryFileW(hdrop, 0xFFFFFFFF, nil, 0)
	paths := make([dynamic]string, 0, int(count))
	for i in 0 ..< count {
		n := win.DragQueryFileW(hdrop, i, nil, 0)
		if n == 0 do continue
		wbuf := make([]u16, n + 1, context.temp_allocator)
		win.DragQueryFileW(hdrop, i, raw_data(wbuf), n + 1)
		if s, err := win.wstring_to_utf8(win.wstring(raw_data(wbuf)), int(n), context.allocator); err == nil {
			append(&paths, s)
		}
	}
	if len(paths) == 0 {
		delete(paths)
		effect^ = 0
		return win.S_OK
	}
	_drop_queue_push(&r.drops, paths, r.drops.hover_pos)
	if r.on_repaint != nil do r.on_repaint(r.on_repaint_data, false)
	return win.S_OK
}

_win_drop_target_vtbl := IDropTargetVtbl{
	QueryInterface = _win_drop_qi,
	AddRef = _win_drop_addref,
	Release = _win_drop_release,
	DragEnter = _win_drop_enter,
	DragOver = _win_drop_over,
	DragLeave = _win_drop_leave,
	Drop = _win_drop_drop,
}

_win_drop_register :: proc(renderer: ^DX11Renderer) {
	// RegisterDragDrop needs this even if the host already set up COM
	if hr := OleInitialize(nil); hr < 0 {
		log.warnf("file drop is off, OleInitialize failed: 0x%08x", u32(hr))
		return
	}
	renderer.ole_ready = true
	target := new(WinDropTarget)
	target^ = {vtbl = &_win_drop_target_vtbl, refs = 1, renderer = renderer, allocator = context.allocator}
	if hr := RegisterDragDrop(renderer.hwnd, target); hr < 0 {
		log.warnf("file drop is off, RegisterDragDrop failed: 0x%08x", u32(hr))
		free(target)
		return
	}
	renderer.drop_target = target
}

_win_drop_unregister :: proc(renderer: ^DX11Renderer) {
	if target := renderer.drop_target; target != nil {
		target.renderer = nil
		RevokeDragDrop(renderer.hwnd)
		// a drag can be over us now, so cut its calls before our code unloads
		CoDisconnectObject(target, 0)
		_win_drop_release((^win.IUnknown)(target))
		renderer.drop_target = nil
	}
	if renderer.ole_ready do OleUninitialize()
	renderer.ole_ready = false
}

HostLoopKind :: enum {
	Plain,
	Dialog, // Escape closes it, characters skip the hook
	Subclass, // takes keys sent to our window
}

@(test)
test_win_keys_in_hosts :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Host :: struct {
		kind: HostLoopKind,
		parent, child: win.HWND,
		child_proc: win.WNDPROC,
		seen: [dynamic]int, // ups are negative
		chars: int,
		cancels: int,
		ui: ^FakeUI,
		hook: win.HHOOK,
	}
	FakeUI :: struct {
		renderer: DX11Renderer,
		input: bridge.InputQueue,
		log: [dynamic]string,
	}
	see :: proc "contextless" (h: ^Host, msg: win.UINT, wParam: win.WPARAM) {
		context = h.ui.renderer.ctx
		switch msg {
		case win.WM_KEYDOWN: append(&h.seen, int(wParam))
		case win.WM_KEYUP: append(&h.seen, -int(wParam))
		case win.WM_COMMAND: if wParam == win.WPARAM(win.IDCANCEL) do h.cancels += 1
		}
	}
	host_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wParam: win.WPARAM, lParam: win.LPARAM) -> win.LRESULT {
		if h := (^Host)(win.GetPropW(hwnd, win.L("TestHost"))); h != nil do see(h, msg, wParam)
		return win.DefWindowProcW(hwnd, msg, wParam, lParam)
	}
	subclass_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wParam: win.WPARAM, lParam: win.LPARAM) -> win.LRESULT {
		h := (^Host)(win.GetPropW(hwnd, win.L("TestHost")))
		if msg == win.WM_KEYDOWN || msg == win.WM_KEYUP {
			see(h, msg, wParam)
			return 0
		}
		return win.CallWindowProcW(h.child_proc, hwnd, msg, wParam, lParam)
	}
	fake_frame :: proc "c" (data: rawptr, force: bool) {
		ui := (^FakeUI)(data)
		context = ui.renderer.ctx
		for ui.input.count > 0 {
			e := ui.input.events[ui.input.head]
			ui.input.head = (ui.input.head + 1) % len(ui.input.events)
			ui.input.count -= 1
			#partial switch v in e {
			case bridge.TextEvent: append(&ui.log, fmt.tprintf("%q", v.r))
			case bridge.KeyEvent:
				append(&ui.log, fmt.tprintf("%v %s", v.key, "down" if v.down else "up"))
				if v.down && (v.key == .Escape || v.key == .Enter) {
					ui.renderer.editing = false
					ui.input.wants_escape = false
				}
			}
		}
	}
	post :: proc(h: ^Host, to: win.HWND, vk: win.WPARAM, down: bool, repeat := false) {
		l := win.LPARAM(win.MapVirtualKeyW(u32(vk), 0) << 16 | 1)
		if repeat || !down do l |= 1 << 30
		if !down do l |= 1 << 31
		win.PostMessageW(to, win.WM_KEYDOWN if down else win.WM_KEYUP, vk, l)
		msg: win.MSG
		for win.PeekMessageW(&msg, nil, 0, 0, win.PM_REMOVE) {
			if msg.message == win.WM_CHAR do h.chars += 1
			if h.kind != .Dialog {
				win.TranslateMessage(&msg)
				win.DispatchMessageW(&msg)
				continue
			}
			win.TranslateMessage(&msg)
			win.UnhookWindowsHookEx(h.hook)
			char: win.MSG
			for win.PeekMessageW(&char, nil, win.WM_CHAR, win.WM_CHAR, win.PM_REMOVE) {
				h.chars += 1
				if char.hwnd == h.child do win.DispatchMessageW(&char)
			}
			h.hook = win.SetWindowsHookExW(win.WH_GETMESSAGE, _win_key_hook, nil, win.GetCurrentThreadId())
			if msg.message == win.WM_KEYDOWN && msg.wParam == win.VK_ESCAPE do h.cancels += 1
			win.DispatchMessageW(&msg)
		}
	}
	press :: proc(h: ^Host, to: win.HWND, vk: win.WPARAM) {
		post(h, to, vk, true)
		post(h, to, vk, false)
	}
	expect :: proc(t: ^testing.T, h: ^Host, what: string, ui: []string, host: []int = {}, loc := #caller_location) {
		testing.expectf(t, slice.equal(h.ui.log[:], ui), "%v, %s: plugin got %v, want %v", h.kind, what, h.ui.log, ui, loc = loc)
		testing.expectf(t, slice.equal(h.seen[:], host), "%v, %s: host got %v, want %v", h.kind, what, h.seen, host, loc = loc)
		testing.expectf(t, h.chars == 0 && h.cancels == 0, "%v, %s: host got %d chars and %d cancels", h.kind, what, h.chars, h.cancels, loc = loc)
		clear(&h.ui.log)
		clear(&h.seen)
		h.chars, h.cancels = 0, 0
	}

	register_window_class()
	wc := win.WNDCLASSEXW{cbSize = size_of(win.WNDCLASSEXW), lpfnWndProc = host_proc, hInstance = self_module(), lpszClassName = win.L("LindaleTestHost")}
	win.RegisterClassExW(&wc)
	for kind in HostLoopKind {
		ui: FakeUI
		ui.log.allocator = context.temp_allocator
		h := Host{kind = kind, ui = &ui}
		h.seen.allocator = context.temp_allocator
		h.hook = win.SetWindowsHookExW(win.WH_GETMESSAGE, _win_key_hook, nil, win.GetCurrentThreadId())
		defer win.UnhookWindowsHookEx(h.hook)
		h.parent = win.CreateWindowExW(0, wc.lpszClassName, nil, win.WS_OVERLAPPED, 0, 0, 10, 10, nil, nil, wc.hInstance, nil)
		h.child = win.CreateWindowExW(0, transmute(win.LPCWSTR)uintptr(window_class_atom), nil, win.WS_CHILD, 0, 0, 10, 10, h.parent, nil, wc.hInstance, nil)
		defer win.DestroyWindow(h.parent)
		ui.renderer = {hwnd = h.child, parent_hwnd = h.parent, input = &ui.input, on_repaint = fake_frame, on_repaint_data = &ui, ctx = context}
		win.SetWindowLongPtrW(h.child, win.GWLP_USERDATA, transmute(win.LONG_PTR)&ui.renderer)
		win.SetPropW(h.parent, win.L("TestHost"), win.HANDLE(&h))
		win.SetPropW(h.child, win.L("TestHost"), win.HANDLE(&h))
		h.child_proc = lindale_wndproc
		if kind == .Subclass do win.SetWindowLongPtrW(h.child, win.GWLP_WNDPROC, transmute(win.LONG_PTR)win.WNDPROC(subclass_proc))

		keys: [256]win.BYTE
		SetKeyboardState(&keys[0])
		ui.renderer.editing = true
		press(&h, h.child, 'A')
		expect(t, &h, "letter", {"A down", "'a'", "A up"})
		press(&h, h.child, win.VK_SPACE)
		expect(t, &h, "Space", {"' '"})
		press(&h, h.child, win.VK_LEFT)
		expect(t, &h, "Left", {"Left down", "Left up"})
		press(&h, h.child, win.VK_F5)
		expect(t, &h, "F5 while editing", {}, {win.VK_F5, -win.VK_F5})

		press(&h, h.child, win.VK_RETURN)
		expect(t, &h, "Enter ends the edit", {"Enter down"})

		ui.renderer.editing = true
		post(&h, h.child, win.VK_ESCAPE, true)
		post(&h, h.parent, win.VK_ESCAPE, true, repeat = true)
		post(&h, h.parent, win.VK_ESCAPE, true, repeat = true)
		post(&h, h.parent, win.VK_ESCAPE, false)
		expect(t, &h, "holding Escape ends the edit only", {"Escape down"})

		ui.input.wants_escape = true
		post(&h, h.parent, win.VK_ESCAPE, true)
		post(&h, h.parent, win.VK_ESCAPE, true, repeat = true)
		post(&h, h.parent, win.VK_ESCAPE, false)
		expect(t, &h, "holding Escape closes one popup only", {"Escape down", "Escape up"})

		ui.renderer.editing = false
		post(&h, h.parent, 'Q', true)
		ui.renderer.editing = true
		post(&h, h.child, 'Q', true, repeat = true)
		post(&h, h.child, 'Q', true, repeat = true)
		post(&h, h.child, 'Q', false)
		testing.expectf(t, h.chars <= 3, "%v: host got %d chars from 3 key downs", kind, h.chars)
		h.chars = 0
		expect(t, &h, "key held before the edit stays with the host", {}, {'Q', 'Q', 'Q', -'Q'})
		post(&h, h.child, 'Q', true)
		post(&h, h.child, 'Q', true, repeat = true)
		post(&h, h.child, 'Q', false)
		expect(t, &h, "our own key repeats", {"'q'", "'q'"})

		keys[win.VK_CONTROL] = 0x80
		SetKeyboardState(&keys[0])
		press(&h, h.child, win.VK_LEFT)
		expect(t, &h, "Ctrl+Left", {"Left down", "Left up"})
		press(&h, h.child, 'S')
		h.chars = 0
		expect(t, &h, "Ctrl+S while editing", {}, {'S', -'S'})
	}
}

@(test)
test_win_drop_target :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	DropFiles :: struct {
		offset: win.DWORD,
		pt: win.POINT,
		nc, wide: win.BOOL,
		names: [16]u16,
	}
	fake_vtbl := IDataObjectVtbl{
		GetData = proc "system" (this: ^IDataObject, format: ^FORMATETC, medium: ^STGMEDIUM) -> win.HRESULT {
			h := win.HGLOBAL(win.GlobalAlloc(GMEM_MOVEABLE, size_of(DropFiles)))
			files := (^DropFiles)(win.GlobalLock(h))
			files^ = {offset = u32(offset_of(DropFiles, names)), wide = true}
			for c, i in "C:\\a.wav" do files.names[i] = u16(c)
			for c, i in "C:\\b" do files.names[9 + i] = u16(c)
			win.GlobalUnlock(h)
			medium^ = {tymed = TYMED_HGLOBAL, hGlobal = h}
			return win.S_OK
		},
		QueryGetData = proc "system" (this: ^IDataObject, format: ^FORMATETC) -> win.HRESULT {
			return win.S_OK if format.cfFormat == win.CF_HDROP else win.S_FALSE
		},
	}
	data := IDataObject{Vtbl = &fake_vtbl}

	r := DX11Renderer{scale_factor = 2, ctx = context}
	r.hwnd = win.CreateWindowExW(0, win.L("STATIC"), nil, win.WS_POPUP, 100, 50, 300, 200, nil, nil, nil, nil)
	defer win.DestroyWindow(r.hwnd)
	defer _drop_queue_destroy(&r.drops)
	_win_drop_register(&r)
	target := r.drop_target
	if !testing.expect(t, target != nil, "registered") do return

	pt := win.POINT{120, 90}
	effect: win.DWORD = DROPEFFECT_COPY | DROPEFFECT_LINK
	target.vtbl.DragEnter(target, &data, 0, pt, &effect)
	testing.expect(t, effect == 0 && r.drops.hovering && r.drops.hover_pos == {10, 20}, "refused until the ui accepts")

	r.drops.accept = true
	effect = DROPEFFECT_COPY | DROPEFFECT_LINK
	target.vtbl.DragOver(target, 0, pt, &effect)
	testing.expect(t, effect == DROPEFFECT_COPY, "accepted")

	target.vtbl.DragLeave(target)
	testing.expect(t, !r.drops.hovering, "leave ends the hover")

	r.drops.accept = false
	r.on_repaint_data = &r
	r.on_repaint = proc "c" (data: rawptr, force: bool) {
		(^DX11Renderer)(data).drops.accept = true
	}
	effect = DROPEFFECT_COPY
	target.vtbl.Drop(target, &data, 0, pt, &effect)
	paths, pos, ok := _drop_queue_poll(&r.drops, context.temp_allocator)
	testing.expect(t, ok && effect == DROPEFFECT_COPY && pos == {10, 20} && !r.drops.hovering)
	testing.expectf(t, len(paths) == 2 && paths[0] == "C:\\a.wav" && paths[1] == "C:\\b", "%v", paths)

	// a drag still holding the target when the view closes
	target.vtbl.AddRef((^win.IUnknown)(target))
	_win_drop_unregister(&r)
	effect = DROPEFFECT_COPY
	target.vtbl.DragOver(target, 0, pt, &effect)
	testing.expect(t, effect == 0, "closed view refuses")
	testing.expect_value(t, target.vtbl.Release((^win.IUnknown)(target)), 0)
}

renderer_resize :: proc(r: bridge.Renderer, width, height: i32) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return

	dpi := win.GetDpiForWindow(renderer.hwnd)
	scale_factor := f32(dpi) / 96.0
	physical_width := i32(math.round(f32(width) * scale_factor))
	physical_height := i32(math.round(f32(height) * scale_factor))

	win.SetWindowPos(renderer.hwnd, nil, 0, 0, physical_width, physical_height, win.SWP_NOZORDER | win.SWP_NOMOVE)
	renderer.device_context->OMSetRenderTargets(0, nil, nil)

	if renderer.render_target_view != nil {
		renderer.render_target_view->Release()
		renderer.render_target_view = nil
	}

	renderer.swap_chain->ResizeBuffers(0, u32(physical_width), u32(physical_height), .UNKNOWN, {})

	create_render_target_view(renderer)

	resize_internal(renderer, width, height, scale_factor)
}

@(private)
resize_internal :: proc(renderer: ^DX11Renderer, logical_width, logical_height: i32, scale_factor: f32) {
	renderer.logical_width = logical_width
	renderer.logical_height = logical_height
	renderer.scale_factor = scale_factor
	renderer.physical_width = i32(math.round(f32(logical_width) * scale_factor))
	renderer.physical_height = i32(math.round(f32(logical_height) * scale_factor))

	renderer.uniforms.proj_matrix = linalg.matrix_ortho3d_f32(0, f32(logical_width), f32(logical_height), 0, -1, 1)
	renderer.uniforms.dims = {f32(logical_width), f32(logical_height)}
}

renderer_get_size :: proc(r: bridge.Renderer) -> bridge.RendererSize {
	renderer := cast(^DX11Renderer)r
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
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return bridge.INVALID_TEXTURE
	return create_texture_internal(renderer, width, height, format)
}

@(private)
create_texture_internal :: proc(renderer: ^DX11Renderer, width, height: u32, format: bridge.PixelFormat) -> bridge.TextureHandle {
	slot: u32 = 0
	for i in 1..<u32(bridge.MAX_TEXTURES) {
		if !renderer.textures[i].in_use {
			slot = i
			break
		}
	}
	if slot == 0 do return bridge.INVALID_TEXTURE

	dxgi_format: dxgi.FORMAT
	switch format {
	case .RGBA8:
		dxgi_format = .R8G8B8A8_UNORM
	case .R8:
		dxgi_format = .R8_UNORM
	}

	texture_desc := d3d11.TEXTURE2D_DESC{
		Width = width,
		Height = height,
		MipLevels = 1,
		ArraySize = 1,
		Format = dxgi_format,
		SampleDesc = {Count = 1, Quality = 0},
		Usage = .DEFAULT,
		BindFlags = {.SHADER_RESOURCE},
		CPUAccessFlags = {},
	}

	texture: ^d3d11.ITexture2D
	hr := renderer.device->CreateTexture2D(&texture_desc, nil, &texture)
	if hr < 0 do return bridge.INVALID_TEXTURE

	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format = dxgi_format,
		ViewDimension = .TEXTURE2D,
		Texture2D = {MostDetailedMip = 0, MipLevels = 1},
	}

	srv: ^d3d11.IShaderResourceView
	hr = renderer.device->CreateShaderResourceView(texture, &srv_desc, &srv)
	if hr < 0 {
		texture->Release()
		return bridge.INVALID_TEXTURE
	}

	renderer.textures[slot] = TextureSlot{
		texture = texture,
		srv = srv,
		width = width,
		height = height,
		format = format,
		in_use = true,
	}

	return bridge.TextureHandle(slot)
}

renderer_destroy_texture :: proc(r: bridge.Renderer, handle: bridge.TextureHandle) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if handle == bridge.INVALID_TEXTURE do return
	if u32(handle) >= bridge.MAX_TEXTURES do return

	slot := &renderer.textures[handle]
	if slot.in_use {
		if slot.srv != nil do slot.srv->Release()
		if slot.texture != nil do slot.texture->Release()
		slot^ = {}
	}
}

renderer_upload_texture :: proc(r: bridge.Renderer, handle: bridge.TextureHandle, pixels: []u8) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	upload_texture_internal(renderer, handle, pixels)
}

@(private)
upload_texture_internal :: proc(renderer: ^DX11Renderer, handle: bridge.TextureHandle, pixels: []u8) {
	if handle == bridge.INVALID_TEXTURE do return
	if u32(handle) >= bridge.MAX_TEXTURES do return

	slot := &renderer.textures[handle]
	if !slot.in_use || slot.texture == nil do return

	bytes_per_pixel: u32 = slot.format == .RGBA8 ? 4 : 1
	bytes_per_row := slot.width * bytes_per_pixel

	box := d3d11.BOX{
		left = 0,
		top = 0,
		front = 0,
		right = slot.width,
		bottom = slot.height,
		back = 1,
	}

	renderer.device_context->UpdateSubresource(slot.texture, 0, &box, raw_data(pixels), bytes_per_row, 0)
}

renderer_get_white_texture :: proc(r: bridge.Renderer) -> bridge.TextureHandle {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return bridge.INVALID_TEXTURE
	return renderer.white_texture
}

// Frame rendering

// Sync parent window size and DPI before UI layout/draw
renderer_poll :: proc(r: bridge.Renderer) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return

	parent_rect: win.RECT
	win.GetClientRect(renderer.parent_hwnd, &parent_rect)
	parent_width := i32(parent_rect.right - parent_rect.left)
	parent_height := i32(parent_rect.bottom - parent_rect.top)
	if parent_width > 0 && parent_height > 0 {
		dpi := win.GetDpiForWindow(renderer.hwnd)
		scale_factor := f32(dpi) / 96.0

		if parent_width != renderer.physical_width || parent_height != renderer.physical_height || scale_factor != renderer.scale_factor {
			win.SetWindowPos(renderer.hwnd, nil, 0, 0, parent_width, parent_height, win.SWP_NOZORDER | win.SWP_NOMOVE)

			renderer.device_context->OMSetRenderTargets(0, nil, nil)
			if renderer.render_target_view != nil {
				renderer.render_target_view->Release()
				renderer.render_target_view = nil
			}
			renderer.swap_chain->ResizeBuffers(0, u32(parent_width), u32(parent_height), .UNKNOWN, {})
			create_render_target_view(renderer)

			logical_width := i32(math.round(f32(parent_width) / scale_factor))
			logical_height := i32(math.round(f32(parent_height) / scale_factor))
			resize_internal(renderer, logical_width, logical_height, scale_factor)
			renderer.physical_width = parent_width
			renderer.physical_height = parent_height
		}
	}
}

renderer_begin_frame :: proc(r: bridge.Renderer) -> bool {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return false
	return true
}

renderer_end_frame :: proc(r: bridge.Renderer) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if renderer.swap_chain == nil do return

	// Avoid blocking the host UI thread on VSync when multiple plugin windows are open
	renderer.swap_chain->Present(0, {})
}

renderer_upload_instances :: proc(r: bridge.Renderer, instances: []bridge.DrawInstance) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if len(instances) == 0 do return
	if u32(len(instances)) > renderer.instance_capacity {
		capacity := renderer.instance_capacity
		for capacity < u32(len(instances)) do capacity *= 2
		if !create_instance_buffer(renderer, capacity) {
			log.errorf("failed to grow instance buffer to %d instances", capacity)
			return
		}
	}

	mapped_resource: d3d11.MAPPED_SUBRESOURCE
	hr := renderer.device_context->Map(renderer.instance_buffer, 0, .WRITE_DISCARD, {}, &mapped_resource)
	if hr < 0 do return

	mem.copy(mapped_resource.pData, raw_data(instances), len(instances) * size_of(bridge.DrawInstance))
	renderer.device_context->Unmap(renderer.instance_buffer, 0)
}

renderer_begin_pass :: proc(r: bridge.Renderer, clear_color: bridge.ColorF32) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if renderer.render_target_view == nil do return

	clear_color_array := clear_color
	renderer.device_context->ClearRenderTargetView(renderer.render_target_view, &clear_color_array)

	renderer.device_context->OMSetRenderTargets(1, &renderer.render_target_view, nil)

	// physical pixels
	viewport := d3d11.VIEWPORT{
		TopLeftX = 0,
		TopLeftY = 0,
		Width = f32(renderer.physical_width),
		Height = f32(renderer.physical_height),
		MinDepth = 0,
		MaxDepth = 1,
	}
	renderer.device_context->RSSetViewports(1, &viewport)

	renderer.device_context->VSSetShader(renderer.vertex_shader, nil, 0)
	renderer.device_context->PSSetShader(renderer.pixel_shader, nil, 0)
	renderer.device_context->IASetInputLayout(renderer.input_layout)

	stride := u32(size_of(bridge.DrawInstance))
	offset: u32 = 0
	renderer.device_context->IASetVertexBuffers(0, 1, &renderer.instance_buffer, &stride, &offset)

	renderer.device_context->IASetPrimitiveTopology(.TRIANGLESTRIP)

	renderer.device_context->RSSetState(renderer.rasterizer_state)
}

renderer_end_pass :: proc(r: bridge.Renderer) {
	// Nothing needed for immediate context
}

renderer_draw :: proc(r: bridge.Renderer, cmd: bridge.DrawCommand) {
	renderer := cast(^DX11Renderer)r
	if renderer == nil do return
	if cmd.instance_count == 0 do return

	if cmd.scissor.w > 0 && cmd.scissor.h > 0 {
		scissor_rect := d3d11.RECT{
			left = cmd.scissor.x,
			top = cmd.scissor.y,
			right = cmd.scissor.x + cmd.scissor.w,
			bottom = cmd.scissor.y + cmd.scissor.h,
		}
		renderer.device_context->RSSetScissorRects(1, &scissor_rect)
	} else {
		scissor_rect := d3d11.RECT{
			left = 0,
			top = 0,
			right = renderer.physical_width,
			bottom = renderer.physical_height,
		}
		renderer.device_context->RSSetScissorRects(1, &scissor_rect)
	}

	blend_factor := [4]f32{0, 0, 0, 0}
	renderer.device_context->OMSetBlendState(renderer.blend_states[cmd.blend], &blend_factor, 0xffffffff)

	renderer.uniforms.single_channel_texture = cmd.single_channel_texture ? 1 : 0

	mapped_resource: d3d11.MAPPED_SUBRESOURCE
	hr := renderer.device_context->Map(renderer.uniform_buffer, 0, .WRITE_DISCARD, {}, &mapped_resource)
	if hr >= 0 {
		mem.copy(mapped_resource.pData, &renderer.uniforms, size_of(bridge.UniformBuffer))
		renderer.device_context->Unmap(renderer.uniform_buffer, 0)
	}

	renderer.device_context->VSSetConstantBuffers(0, 1, &renderer.uniform_buffer)
	renderer.device_context->PSSetConstantBuffers(0, 1, &renderer.uniform_buffer)

	texture_handle := cmd.texture
	if texture_handle == bridge.INVALID_TEXTURE {
		texture_handle = renderer.white_texture
	}

	if u32(texture_handle) < bridge.MAX_TEXTURES {
		slot := &renderer.textures[texture_handle]
		if slot.in_use && slot.srv != nil {
			renderer.device_context->PSSetShaderResources(0, 1, &slot.srv)
			renderer.device_context->PSSetSamplers(0, 1, &renderer.sampler)
		}
	}

	// 4 vertices per instance (triangle strip quad)
	renderer.device_context->DrawInstanced(4, cmd.instance_count, 0, cmd.instance_offset)
}

// Pipeline creation

// Replaces the current buffer, which is only released once the new one exists
@(private)
create_instance_buffer :: proc(renderer: ^DX11Renderer, capacity: u32) -> bool {
	desc := d3d11.BUFFER_DESC{
		ByteWidth = capacity * size_of(bridge.DrawInstance),
		Usage = .DYNAMIC,
		BindFlags = {.VERTEX_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	buffer: ^d3d11.IBuffer
	if renderer.device->CreateBuffer(&desc, nil, &buffer) < 0 do return false

	if renderer.instance_buffer != nil do renderer.instance_buffer->Release()
	renderer.instance_buffer = buffer
	renderer.instance_capacity = capacity
	return true
}

@(private)
create_render_target_view :: proc(renderer: ^DX11Renderer) -> bool {
	back_buffer: ^d3d11.ITexture2D
	hr := renderer.swap_chain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&back_buffer))
	if hr < 0 do return false
	defer back_buffer->Release()

	hr = renderer.device->CreateRenderTargetView(back_buffer, nil, &renderer.render_target_view)
	return hr >= 0
}

@(private)
create_pipeline :: proc(renderer: ^DX11Renderer) -> bool {
	vs_blob: ^d3dc.ID3DBlob
	error_blob: ^d3dc.ID3DBlob
	defer if vs_blob != nil do vs_blob->Release()
	defer if error_blob != nil do error_blob->Release()

	shader_defines := []d3dc.SHADER_MACRO{
		{Name = "VERTEX", Definition = "1"},
		{},
	}

	hr := d3dc.Compile(
		raw_data(shader_source),
		len(shader_source),
		"shader.hlsl",
		raw_data(shader_defines),
		nil,
		"VSMain",
		"vs_5_0",
		transmute(u32)d3dc.D3DCOMPILE{.ENABLE_STRICTNESS},
		0,
		&vs_blob,
		&error_blob,
	)
	if hr < 0 {
		if error_blob != nil {
			error_size := error_blob->GetBufferSize()
			error_data := ([^]byte)(error_blob->GetBufferPointer())[:error_size]
			fmt.println("VS compile error:", string(error_data))
		}
		return false
	}

	hr = renderer.device->CreateVertexShader(
		vs_blob->GetBufferPointer(),
		vs_blob->GetBufferSize(),
		nil,
		&renderer.vertex_shader,
	)
	if hr < 0 do return false

	ps_blob: ^d3dc.ID3DBlob
	defer if ps_blob != nil do ps_blob->Release()

	ps_defines := []d3dc.SHADER_MACRO{
		{},
	}

	hr = d3dc.Compile(
		raw_data(shader_source),
		len(shader_source),
		"shader.hlsl",
		raw_data(ps_defines),
		nil,
		"PSMain",
		"ps_5_0",
		transmute(u32)d3dc.D3DCOMPILE{.ENABLE_STRICTNESS},
		0,
		&ps_blob,
		&error_blob,
	)
	if hr < 0 {
		if error_blob != nil {
			error_size := error_blob->GetBufferSize()
			error_data := ([^]byte)(error_blob->GetBufferPointer())[:error_size]
			fmt.println("PS compile error:", string(error_data))
		}
		return false
	}

	hr = renderer.device->CreatePixelShader(
		ps_blob->GetBufferPointer(),
		ps_blob->GetBufferSize(),
		nil,
		&renderer.pixel_shader,
	)
	if hr < 0 do return false

	input_elements := []d3d11.INPUT_ELEMENT_DESC{
		// Attribute 0: pos0
		{SemanticName = "TEXCOORD", SemanticIndex = 0, Format = .R32G32_FLOAT,        InputSlot = 0, AlignedByteOffset = 0,  InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 1: pos1
		{SemanticName = "TEXCOORD", SemanticIndex = 1, Format = .R32G32_FLOAT,        InputSlot = 0, AlignedByteOffset = 8,  InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 2: uv0
		{SemanticName = "TEXCOORD", SemanticIndex = 2, Format = .R32G32_FLOAT,        InputSlot = 0, AlignedByteOffset = 16, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 3: uv1
		{SemanticName = "TEXCOORD", SemanticIndex = 3, Format = .R32G32_FLOAT,        InputSlot = 0, AlignedByteOffset = 24, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 4: color
		{SemanticName = "TEXCOORD", SemanticIndex = 4, Format = .R8G8B8A8_UNORM,      InputSlot = 0, AlignedByteOffset = 32, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 5: border_color
		{SemanticName = "TEXCOORD", SemanticIndex = 5, Format = .R8G8B8A8_UNORM,      InputSlot = 0, AlignedByteOffset = 36, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 6: params - border_width, shape_param
		{SemanticName = "TEXCOORD", SemanticIndex = 6, Format = .R32G32_FLOAT, InputSlot = 0, AlignedByteOffset = 40, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 7: extras - extra0, extra1
		{SemanticName = "TEXCOORD", SemanticIndex = 7, Format = .R32G32_FLOAT, InputSlot = 0, AlignedByteOffset = 48, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		// Attribute 8: mode, flags, 2 spare bytes
		{SemanticName = "TEXCOORD", SemanticIndex = 8, Format = .R8G8B8A8_UINT, InputSlot = 0, AlignedByteOffset = 56, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
	}

	hr = renderer.device->CreateInputLayout(
		raw_data(input_elements),
		u32(len(input_elements)),
		vs_blob->GetBufferPointer(),
		vs_blob->GetBufferSize(),
		&renderer.input_layout,
	)
	if hr < 0 do return false

	return true
}
