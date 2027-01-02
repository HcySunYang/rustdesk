use std::{
    ffi::c_void,
    ptr,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread,
};

#[repr(C)]
struct VibeMailboxSlotView {
    y_ptr: *const u8,
    y_len: u32,
    u_ptr: *const u8,
    u_len: u32,
    v_ptr: *const u8,
    v_len: u32,
    width: u32,
    height: u32,
    chroma_width: u32,
    chroma_height: u32,
    ycbcr_matrix: u32,
    gamut_mode: u32,
    full_range: bool,
    is_i444: bool,
    frame_seq: u64,
}

impl Default for VibeMailboxSlotView {
    fn default() -> Self {
        Self {
            y_ptr: ptr::null(),
            y_len: 0,
            u_ptr: ptr::null(),
            u_len: 0,
            v_ptr: ptr::null(),
            v_len: 0,
            width: 0,
            height: 0,
            chroma_width: 0,
            chroma_height: 0,
            ycbcr_matrix: 0,
            gamut_mode: 0,
            full_range: false,
            is_i444: false,
            frame_seq: 0,
        }
    }
}

extern "C" {
    fn vibe_test_mailbox_new() -> *mut c_void;
    fn vibe_test_mailbox_free(handle: *mut c_void);
    fn vibe_test_mailbox_publish(
        handle: *mut c_void,
        y_ptr: *const u8,
        y_stride: u32,
        u_ptr: *const u8,
        u_stride: u32,
        v_ptr: *const u8,
        v_stride: u32,
        width: u32,
        height: u32,
        chroma_width: u32,
        chroma_height: u32,
        ycbcr_matrix: u32,
        gamut_mode: u32,
        full_range: bool,
        is_i444: bool,
    ) -> bool;
    fn vibe_test_mailbox_acquire_latest(handle: *mut c_void, out: *mut VibeMailboxSlotView) -> bool;
    fn vibe_test_mailbox_current_reader(handle: *mut c_void, out: *mut VibeMailboxSlotView) -> bool;
    fn vibe_test_mailbox_has_pending(handle: *mut c_void) -> bool;
    fn vibe_test_mailbox_reset(handle: *mut c_void);
}

struct TestMailbox(*mut c_void);
unsafe impl Send for TestMailbox {}
unsafe impl Sync for TestMailbox {}

impl TestMailbox {
    fn new() -> Self {
        let ptr = unsafe { vibe_test_mailbox_new() };
        assert!(!ptr.is_null());
        Self(ptr)
    }

    #[allow(clippy::too_many_arguments)]
    fn publish(
        &self,
        y: &[u8],
        y_stride: u32,
        u: &[u8],
        u_stride: u32,
        v: &[u8],
        v_stride: u32,
        w: u32,
        h: u32,
        cw: u32,
        ch: u32,
        matrix: u32,
        gamut: u32,
        full_range: bool,
        is_i444: bool,
    ) -> bool {
        unsafe {
            vibe_test_mailbox_publish(
                self.0,
                y.as_ptr(),
                y_stride,
                u.as_ptr(),
                u_stride,
                v.as_ptr(),
                v_stride,
                w,
                h,
                cw,
                ch,
                matrix,
                gamut,
                full_range,
                is_i444,
            )
        }
    }

    fn acquire_latest(&self) -> Option<VibeMailboxSlotView> {
        let mut view = VibeMailboxSlotView::default();
        if unsafe { vibe_test_mailbox_acquire_latest(self.0, &mut view) } {
            Some(view)
        } else {
            None
        }
    }

    fn current_reader(&self) -> Option<VibeMailboxSlotView> {
        let mut view = VibeMailboxSlotView::default();
        if unsafe { vibe_test_mailbox_current_reader(self.0, &mut view) } {
            Some(view)
        } else {
            None
        }
    }

    fn has_pending(&self) -> bool {
        unsafe { vibe_test_mailbox_has_pending(self.0) }
    }

    fn reset(&self) {
        unsafe { vibe_test_mailbox_reset(self.0) }
    }
}

impl Drop for TestMailbox {
    fn drop(&mut self) {
        unsafe { vibe_test_mailbox_free(self.0) }
    }
}

#[test]
fn stride_padded_i444_tight_copy_strips_padding_and_prevents_uaf() {
    let mb = TestMailbox::new();
    let w = 64u32;
    let h = 32u32;
    let stride = 96u32; // 32 bytes padding per row
    let mut y = vec![0xEEu8; (stride * h) as usize];
    let mut u = vec![0xDDu8; (stride * h) as usize];
    let mut v = vec![0xCCu8; (stride * h) as usize];

    for r in 0..h {
        for c in 0..w {
            let idx = (r * stride + c) as usize;
            y[idx] = ((r + c) & 0xFF) as u8;
            u[idx] = ((r * 3 + c) & 0xFF) as u8;
            v[idx] = ((r * 5 + c) & 0xFF) as u8;
        }
    }

    assert!(mb.publish(&y, stride, &u, stride, &v, stride, w, h, w, h, 0, 1, true, true));

    // Immediately clobber & drop source planes to verify zero UAF / no dangling pointers.
    y.fill(0);
    u.fill(0);
    v.fill(0);
    drop((y, u, v));

    let slot = mb.acquire_latest().expect("expected published I444 slot");
    assert_eq!(slot.width, w);
    assert_eq!(slot.height, h);
    assert_eq!(slot.chroma_width, w);
    assert_eq!(slot.chroma_height, h);
    assert_eq!(slot.y_len, w * h);
    assert_eq!(slot.u_len, w * h);
    assert_eq!(slot.v_len, w * h);
    assert_eq!(slot.ycbcr_matrix, 0);
    assert_eq!(slot.gamut_mode, 1);
    assert!(slot.full_range);
    assert!(slot.is_i444);

    let y_out = unsafe { std::slice::from_raw_parts(slot.y_ptr, slot.y_len as usize) };
    let u_out = unsafe { std::slice::from_raw_parts(slot.u_ptr, slot.u_len as usize) };
    let v_out = unsafe { std::slice::from_raw_parts(slot.v_ptr, slot.v_len as usize) };
    for r in 0..h {
        for c in 0..w {
            let idx = (r * w + c) as usize;
            assert_eq!(y_out[idx], ((r + c) & 0xFF) as u8);
            assert_eq!(u_out[idx], ((r * 3 + c) & 0xFF) as u8);
            assert_eq!(v_out[idx], ((r * 5 + c) & 0xFF) as u8);
        }
    }
}

#[test]
fn latest_frame_wins_zero_queue_buildup_and_reset_clears_state() {
    let mb = TestMailbox::new();
    let w = 16u32;
    let h = 8u32;
    let cw = 8u32;
    let ch = 4u32;

    for tag in 1u8..=5u8 {
        let y = vec![tag; (w * h) as usize];
        let u = vec![tag.wrapping_add(10); (cw * ch) as usize];
        let v = vec![tag.wrapping_add(20); (cw * ch) as usize];
        assert!(mb.publish(&y, w, &u, cw, &v, cw, w, h, cw, ch, 1, 1, false, false));
    }

    assert!(mb.has_pending());
    let slot = mb.acquire_latest().expect("latest slot should exist");
    assert_eq!(slot.frame_seq, 5);
    assert!(!slot.is_i444);
    assert_eq!(slot.chroma_width, cw);
    assert_eq!(slot.chroma_height, ch);
    let y_out = unsafe { std::slice::from_raw_parts(slot.y_ptr, slot.y_len as usize) };
    assert!(y_out.iter().all(|&b| b == 5));

    // Second acquire without new publish returns None; current_reader retains slot for redraw.
    assert!(mb.acquire_latest().is_none());
    let current = mb.current_reader().expect("currentReaderSlot should persist");
    assert_eq!(current.frame_seq, 5);

    mb.reset();
    assert!(!mb.has_pending());
    assert!(mb.acquire_latest().is_none());
    assert!(mb.current_reader().is_none());
}

#[test]
fn invalid_dimensions_strides_and_null_planes_are_rejected() {
    let mb = TestMailbox::new();
    let buf = [0u8; 64];
    unsafe {
        // Null plane
        assert!(!vibe_test_mailbox_publish(
            mb.0,
            ptr::null(),
            8,
            buf.as_ptr(),
            8,
            buf.as_ptr(),
            8,
            8,
            8,
            8,
            8,
            1,
            1,
            false,
            true
        ));
    }
    // Stride smaller than width
    assert!(!mb.publish(&buf, 4, &buf, 8, &buf, 8, 8, 4, 8, 4, 1, 1, false, true));
    // Zero dimension
    assert!(!mb.publish(&buf, 8, &buf, 8, &buf, 8, 0, 4, 0, 4, 1, 1, false, true));
    // Oversized dimension (> 8192)
    assert!(!mb.publish(&buf, 9000, &buf, 9000, &buf, 9000, 9000, 1, 9000, 1, 1, 1, false, true));
    assert!(!mb.has_pending());
}

#[test]
fn concurrent_producer_consumer_stress_has_zero_tearing_and_monotonic_seq() {
    const TOTAL_FRAMES: u32 = 8_000;
    let mb = Arc::new(TestMailbox::new());
    let done = Arc::new(AtomicBool::new(false));
    let w = 128u32;
    let h = 64u32;
    let stride = 160u32;

    let mb_prod = Arc::clone(&mb);
    let done_prod = Arc::clone(&done);
    let producer = thread::spawn(move || {
        let mut y = vec![0u8; (stride * h) as usize];
        let mut u = vec![0u8; (stride * h) as usize];
        let mut v = vec![0u8; (stride * h) as usize];
        for f in 1..=TOTAL_FRAMES {
            let tag = (f & 0xFF) as u8;
            y.fill(tag);
            u.fill(tag ^ 0x5A);
            v.fill(tag ^ 0xA5);
            assert!(mb_prod.publish(
                &y,
                stride,
                &u,
                stride,
                &v,
                stride,
                w,
                h,
                w,
                h,
                1,
                1,
                (f & 1) != 0,
                true,
            ));
        }
        done_prod.store(true, Ordering::Release);
    });

    let mb_cons = Arc::clone(&mb);
    let done_cons = Arc::clone(&done);
    let consumer = thread::spawn(move || {
        let mut last_seq = 0u64;
        let mut consumed = 0u64;
        while !done_cons.load(Ordering::Acquire) || mb_cons.has_pending() {
            let Some(slot) = mb_cons.acquire_latest() else {
                thread::yield_now();
                continue;
            };
            assert!(
                slot.frame_seq > last_seq,
                "frame_seq must be strictly monotonic"
            );
            last_seq = slot.frame_seq;
            let y_out = unsafe { std::slice::from_raw_parts(slot.y_ptr, slot.y_len as usize) };
            let u_out = unsafe { std::slice::from_raw_parts(slot.u_ptr, slot.u_len as usize) };
            let v_out = unsafe { std::slice::from_raw_parts(slot.v_ptr, slot.v_len as usize) };
            let expected_y = y_out[0];
            let expected_u = expected_y ^ 0x5A;
            let expected_v = expected_y ^ 0xA5;
            assert!(
                y_out.iter().all(|&b| b == expected_y),
                "torn Y plane at seq {}",
                slot.frame_seq
            );
            assert!(
                u_out.iter().all(|&b| b == expected_u),
                "torn U plane at seq {}",
                slot.frame_seq
            );
            assert!(
                v_out.iter().all(|&b| b == expected_v),
                "torn V plane at seq {}",
                slot.frame_seq
            );
            consumed += 1;
        }
        (consumed, last_seq)
    });

    producer.join().expect("producer thread panicked");
    let (consumed, last_seq) = consumer.join().expect("consumer thread panicked");
    assert!(consumed > 0);
    assert_eq!(last_seq, TOTAL_FRAMES as u64);
}
