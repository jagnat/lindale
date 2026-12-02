package dsp

import "base:intrinsics"
import "core:testing"
import "core:thread"

// SPSC (single-producer, single-consumer) lock-free ring buffer.
// Buffer must be power-of-2 sized, externally provided.

RingBuffer :: struct($T: typeid) {
	data: []T,
	mask: int,
	// separate cache lines to avoid false sharing between producer and consumer
	using _: struct #align(64) { write_pos: int },
	using _: struct #align(64) { read_pos: int },
}

ring_init :: proc(r: ^RingBuffer($T), buffer: []T) {
	assert(len(buffer) > 0 && len(buffer) & (len(buffer) - 1) == 0, "ring buffer size must be power of 2")
	r.data = buffer
	r.mask = len(buffer) - 1
	r.write_pos = 0
	r.read_pos = 0
	for &v in buffer do v = {}
}

// Write one sample, overwriting the oldest when full (snapshot/visualization use)
ring_write :: proc(r: ^RingBuffer($T), sample: T) {
	pos := intrinsics.atomic_load_explicit(&r.write_pos, .Relaxed)
	r.data[pos & r.mask] = sample
	intrinsics.atomic_store_explicit(&r.write_pos, pos + 1, .Release)
}

// Write one sample only if there is room, so unread data is never overwritten.
// Use with ring_read for consume-mode queues. Returns false when full
ring_try_write :: proc(r: ^RingBuffer($T), sample: T) -> bool {
	pos := intrinsics.atomic_load_explicit(&r.write_pos, .Relaxed)
	rp := intrinsics.atomic_load_explicit(&r.read_pos, .Acquire)
	if pos - rp >= len(r.data) do return false
	r.data[pos & r.mask] = sample
	intrinsics.atomic_store_explicit(&r.write_pos, pos + 1, .Release)
	return true
}

// Write a block of samples
ring_write_buf :: proc(r: ^RingBuffer($T), samples: []T) {
	pos := intrinsics.atomic_load_explicit(&r.write_pos, .Relaxed)
	for s in samples {
		r.data[pos & r.mask] = s
		pos += 1
	}
	intrinsics.atomic_store_explicit(&r.write_pos, pos, .Release)
}

// How many unread samples are available
ring_available :: proc(r: ^RingBuffer($T)) -> int {
	wp := intrinsics.atomic_load_explicit(&r.write_pos, .Acquire)
	rp := intrinsics.atomic_load_explicit(&r.read_pos, .Relaxed)
	return clamp(wp - rp, 0, len(r.data))
}

// Copy the most recent `count` samples into dest.
// Does NOT advance read_pos — this is a snapshot for visualization.
// Returns number of samples actually copied (may be less than count
// if fewer than count samples have been written total).
ring_read_latest :: proc(r: ^RingBuffer($T), dest: []T) -> int {
	count := len(dest)
	wp := intrinsics.atomic_load_explicit(&r.write_pos, .Acquire)
	available := min(count, wp, len(r.data))
	start := wp - available
	for i in 0 ..< available {
		dest[i] = r.data[(start + i) & r.mask]
	}
	return available
}

// Current write position. Use to align snapshot reads across multiple rings.
ring_get_write_pos :: proc(r: ^RingBuffer($T)) -> int {
	return intrinsics.atomic_load_explicit(&r.write_pos, .Acquire)
}

// Snapshot the latest samples ending at absolute position `end` into dest.
// Like ring_read_latest but with a caller-supplied end boundary so several rings
// can be read against a common point without per-channel write_pos skew.
// Does NOT advance read_pos. Returns number of samples copied.
ring_read_window :: proc(r: ^RingBuffer($T), end: int, dest: []T) -> int {
	available := min(len(dest), end, len(r.data))
	start := end - available
	for i in 0 ..< available {
		dest[i] = r.data[(start + i) & r.mask]
	}
	return available
}

// UI thread: read and consume up to len(dest) samples.
// Advances read_pos. If an overwriting writer lapped read_pos, skips ahead to the oldest valid sample.
// Returns number of samples actually read.
ring_read :: proc(r: ^RingBuffer($T), dest: []T) -> int {
	wp := intrinsics.atomic_load_explicit(&r.write_pos, .Acquire)
	rp := intrinsics.atomic_load_explicit(&r.read_pos, .Relaxed)
	if wp - rp > len(r.data) {
		rp = wp - len(r.data)
	}
	available := min(len(dest), max(wp - rp, 0))
	for i in 0 ..< available {
		dest[i] = r.data[(rp + i) & r.mask]
	}
	intrinsics.atomic_store_explicit(&r.read_pos, rp + available, .Release)
	return available
}

// Tests

@(test)
test_ring_write_read_latest :: proc(t: ^testing.T) {
	buf: [8]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	ring_write(&r, 1)
	ring_write(&r, 2)
	ring_write(&r, 3)

	dest: [4]Sample
	n := ring_read_latest(&r, dest[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, dest[0], Sample(1))
	testing.expect_value(t, dest[1], Sample(2))
	testing.expect_value(t, dest[2], Sample(3))
}

@(test)
test_ring_read_latest_more_than_available :: proc(t: ^testing.T) {
	buf: [8]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	ring_write(&r, 5)
	ring_write(&r, 6)

	dest: [8]Sample
	n := ring_read_latest(&r, dest[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, dest[0], Sample(5))
	testing.expect_value(t, dest[1], Sample(6))
}

@(test)
test_ring_read_latest_is_snapshot :: proc(t: ^testing.T) {
	buf: [8]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	ring_write(&r, 1)
	ring_write(&r, 2)

	// Reading twice gives the same result - read_pos not advanced
	dest1, dest2: [4]Sample
	n1 := ring_read_latest(&r, dest1[:])
	n2 := ring_read_latest(&r, dest2[:])
	testing.expect_value(t, n1, n2)
	for i in 0 ..< n1 {
		testing.expect_value(t, dest1[i], dest2[i])
	}
}

@(test)
test_ring_write_buf :: proc(t: ^testing.T) {
	buf: [8]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	samples := [4]Sample{10, 20, 30, 40}
	ring_write_buf(&r, samples[:])

	dest: [4]Sample
	n := ring_read_latest(&r, dest[:])
	testing.expect_value(t, n, 4)
	for i in 0 ..< 4 {
		testing.expect_value(t, dest[i], samples[i])
	}
}

@(test)
test_ring_wraparound :: proc(t: ^testing.T) {
	buf: [4]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	// Write 6 samples into a 4-slot buffer - wraps around
	for i in 0 ..< 6 {
		ring_write(&r, Sample(i))
	}

	// Latest 4 should be 2, 3, 4, 5
	dest: [4]Sample
	n := ring_read_latest(&r, dest[:])
	testing.expect_value(t, n, 4)
	testing.expect_value(t, dest[0], Sample(2))
	testing.expect_value(t, dest[1], Sample(3))
	testing.expect_value(t, dest[2], Sample(4))
	testing.expect_value(t, dest[3], Sample(5))
}

@(test)
test_ring_read_consume :: proc(t: ^testing.T) {
	buf: [8]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	ring_write(&r, 1)
	ring_write(&r, 2)
	ring_write(&r, 3)

	// Consume 2
	dest: [2]Sample
	n := ring_read(&r, dest[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, dest[0], Sample(1))
	testing.expect_value(t, dest[1], Sample(2))

	// Only 1 left
	testing.expect_value(t, ring_available(&r), 1)

	dest2: [4]Sample
	n2 := ring_read(&r, dest2[:])
	testing.expect_value(t, n2, 1)
	testing.expect_value(t, dest2[0], Sample(3))
}

@(test)
test_ring_empty :: proc(t: ^testing.T) {
	buf: [4]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	testing.expect_value(t, ring_available(&r), 0)

	dest: [4]Sample
	testing.expect_value(t, ring_read_latest(&r, dest[:]), 0)
	testing.expect_value(t, ring_read(&r, dest[:]), 0)
}

@(test)
test_ring_read_after_overrun :: proc(t: ^testing.T) {
	buf: [4]Sample
	r: RingBuffer(Sample)
	ring_init(&r, buf[:])

	// Overwrite several times without consuming
	for i in 0 ..< 14 {
		ring_write(&r, Sample(i))
	}

	testing.expect_value(t, ring_available(&r), 4)

	dest: [4]Sample
	n := ring_read(&r, dest[:])
	testing.expect_value(t, n, 4)
	testing.expect_value(t, dest[0], Sample(10))
	testing.expect_value(t, dest[1], Sample(11))
	testing.expect_value(t, dest[2], Sample(12))
	testing.expect_value(t, dest[3], Sample(13))
	testing.expect_value(t, ring_available(&r), 0)
}

// SPSC torture test. Producer throttles itself so it never overruns the consumer,
// so we can assert every sample arrives exactly once and in order.
// Note: ring_read_latest is intentionally NOT exercised here — it's a deliberate-tear
// snapshot path for visualization and will trip TSan by design.
@(test)
test_ring_spsc_threaded :: proc(t: ^testing.T) {
	BUF_SIZE :: 256
	TOTAL :: 200_000

	Shared :: struct {
		r: RingBuffer(Sample),
		buf: [BUF_SIZE]Sample,
		consumer_ok: bool,
		consumer_count: int,
	}

	s := new(Shared)
	defer free(s)
	ring_init(&s.r, s.buf[:])
	s.consumer_ok = true

	prod := thread.create(proc(t: ^thread.Thread) {
		s := cast(^Shared)t.data
		for i in 1 ..= TOTAL {
			for {
				wp := intrinsics.atomic_load_explicit(&s.r.write_pos, .Relaxed)
				rp := intrinsics.atomic_load_explicit(&s.r.read_pos, .Acquire)
				if wp - rp < BUF_SIZE do break
				thread.yield()
			}
			ring_write(&s.r, Sample(i))
		}
	})
	prod.data = s

	cons := thread.create(proc(t: ^thread.Thread) {
		s := cast(^Shared)t.data
		dest: [32]Sample
		expected: int = 1
		for s.consumer_count < TOTAL {
			n := ring_read(&s.r, dest[:])
			if n == 0 {
				thread.yield()
				continue
			}
			for i in 0 ..< n {
				if int(dest[i]) != expected {
					s.consumer_ok = false
				}
				expected += 1
			}
			s.consumer_count += n
		}
	})
	cons.data = s

	thread.start(prod)
	thread.start(cons)
	thread.join(prod)
	thread.join(cons)
	thread.destroy(prod)
	thread.destroy(cons)

	testing.expect(t, s.consumer_ok, "consumer saw out-of-order sample")
	testing.expect_value(t, s.consumer_count, TOTAL)
}
