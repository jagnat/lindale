package platform_specific

import "core:sys/darwin/CoreFoundation"
import "core:sys/darwin/Foundation"

MacTimer :: struct {
	callback: CoreFoundation.RunLoopTimerCallBack,
	timer: CoreFoundation.RunLoopTimerRef,
}

mac_timer_callback :: proc "c" (timer_ref: CoreFoundation.RunLoopTimerRef, info: rawptr) {
	timer := cast(^Timer)info
	context = timer.ctx

	timer->callback()
}

timer_create :: proc (period_ms: u32, callback: proc (timer: ^Timer), data: rawptr) -> ^Timer {
	timer := new(Timer)
	timer.time_period_ms = period_ms
	timer.callback = callback
	timer.data = data
	timer.ctx = context
	#assert(size_of(MacTimer) <= size_of(timer.platform_timer_mem))
	mac_timer: ^MacTimer = cast(^MacTimer)&timer.platform_timer_mem
	mac_timer.callback = mac_timer_callback
	return timer
}

timer_start :: proc (timer: ^Timer) -> bool {
	mac_timer: ^MacTimer = cast(^MacTimer)&timer.platform_timer_mem
	if mac_timer.timer != nil do return false

	timer_ctx: CoreFoundation.RunLoopTimerContext
	timer_ctx.info = timer
	current_time := CoreFoundation.AbsoluteTimeGetCurrent()
	mac_timer.timer = CoreFoundation.RunLoopTimerCreate(
		nil,
		current_time + f64(timer.time_period_ms) * 0.001,
		f64(timer.time_period_ms) * 0.001,
		0,
		0,
		mac_timer.callback,
		&timer_ctx
	)
	if mac_timer.timer != nil {
		CoreFoundation.RunLoopAddTimer(CoreFoundation.RunLoopGetCurrent(), mac_timer.timer, CoreFoundation.kRunLoopCommonModes)
		return true
	}

	return false
}

timer_running :: proc(timer: ^Timer) -> bool {
	mac_timer: ^MacTimer = cast(^MacTimer)&timer.platform_timer_mem
	return mac_timer.timer != nil
}

timer_stop :: proc (timer: ^Timer) {
	mac_timer: ^MacTimer = cast(^MacTimer)&timer.platform_timer_mem
	if mac_timer.timer != nil {
		CoreFoundation.RunLoopTimerInvalidate(mac_timer.timer)
		CoreFoundation.Release(cast(CoreFoundation.TypeRef)mac_timer.timer)
		mac_timer.timer = nil
	}
}
