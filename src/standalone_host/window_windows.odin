package standalone_host

import "base:runtime"
import "core:math"
import win "core:sys/windows"

import "../sdk"

PlatformWindow :: struct {
	hwnd: win.HWND,
	parent_view: rawptr,
}

WINDOW_CLASS_NAME :: "LindaleStandaloneWindow"

_window_min, _window_max: [2]i32

standalone_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	switch msg {
	case win.WM_DESTROY:
		win.PostQuitMessage(0)
		return 0
	case win.WM_GETMINMAXINFO:
		context = runtime.default_context()
		info := (^win.MINMAXINFO)(uintptr(lparam))
		style := u32(win.GetWindowLongW(hwnd, win.GWL_STYLE))
		dpi := win.GetDpiForWindow(hwnd)
		lo := _window_rect(_window_min.x, _window_min.y, style, dpi)
		info.ptMinTrackSize.x = max(info.ptMinTrackSize.x, lo.right - lo.left)
		info.ptMinTrackSize.y = max(info.ptMinTrackSize.y, lo.bottom - lo.top)
		hi := _window_rect(_window_max.x, _window_max.y, style, dpi)
		if _window_max.x > 0 do info.ptMaxTrackSize.x = hi.right - hi.left
		if _window_max.y > 0 do info.ptMaxTrackSize.y = hi.bottom - hi.top
		return 0
	}
	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

window_create :: proc(title: string, cfg: sdk.ViewConfig) -> PlatformWindow {
	instance := win.HINSTANCE(win.GetModuleHandleW(nil))

	wcex := win.WNDCLASSEXW {
		cbSize = size_of(win.WNDCLASSEXW),
		style = win.CS_HREDRAW | win.CS_VREDRAW,
		lpfnWndProc = standalone_wndproc,
		hInstance = instance,
		hCursor = win.LoadCursorW(nil, transmute(win.LPCWSTR)uintptr(32512)), // IDC_ARROW
		lpszClassName = win.L(WINDOW_CLASS_NAME),
	}
	win.RegisterClassExW(&wcex)

	style := win.WS_OVERLAPPED | win.WS_CAPTION | win.WS_SYSMENU | win.WS_MINIMIZEBOX
	if cfg.resizable do style |= win.WS_THICKFRAME | win.WS_MAXIMIZEBOX

	// grow the window rect so the client area matches the view size
	rect := _window_rect(cfg.default_width, cfg.default_height, style, win.GetDpiForSystem())

	hwnd := win.CreateWindowExW(
		0,
		win.L(WINDOW_CLASS_NAME),
		win.utf8_to_wstring(title),
		style,
		win.CW_USEDEFAULT, win.CW_USEDEFAULT,
		rect.right - rect.left, rect.bottom - rect.top,
		nil, nil, instance, nil)

	win.ShowWindow(hwnd, win.SW_SHOW)

	return {
		hwnd = hwnd,
		parent_view = rawptr(hwnd),
	}
}

window_set_size :: proc(w: ^PlatformWindow, width, height: i32) {
	if w.hwnd == nil do return
	rect := _window_rect(width, height, u32(win.GetWindowLongW(w.hwnd, win.GWL_STYLE)), win.GetDpiForWindow(w.hwnd))
	win.SetWindowPos(w.hwnd, nil, 0, 0, rect.right - rect.left, rect.bottom - rect.top, win.SWP_NOMOVE | win.SWP_NOZORDER)
}

window_set_constraints :: proc(w: ^PlatformWindow, cfg: sdk.ViewConfig) {
	_window_min, _window_max = {}, {}
	if !cfg.resizable do return
	_window_min = {cfg.min_width, cfg.min_height}
	_window_max = {cfg.max_width, cfg.max_height}
}

// the renderer divides by the same dpi
_window_rect :: proc(width, height: i32, style: u32, dpi: u32) -> win.RECT {
	s := f32(dpi) / 96
	rect := win.RECT{0, 0, i32(math.round(f32(width) * s)), i32(math.round(f32(height) * s))}
	win.AdjustWindowRectExForDpi(&rect, style, false, 0, dpi)
	return rect
}

window_run_event_loop :: proc(host: ^StandaloneHost) {
	msg: win.MSG
	for win.GetMessageW(&msg, nil, 0, 0) > 0 {
		win.TranslateMessage(&msg)
		win.DispatchMessageW(&msg)
	}
}
