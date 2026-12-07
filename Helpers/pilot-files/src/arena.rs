//! D6 try (pilot-memory-map, throwaway branch): the index's allocations off the malloc heap.
//!
//! While `Loading` is held (the cache read or a walk, and a rescan), every allocation of 1 MB or less with an alignment
//! of 16 or less comes from a file-backed shared map (an unlinked temp file in TMPDIR, as Cardinal's slab-mmap does),
//! not malloc. A file-backed page is not in the phys footprint Activity Monitor shows; it is still resident RAM, written
//! back to its file under pressure instead of compressed. Frees of arena blocks go to a free list per size class, reused
//! by later arena allocations; the rest of the program allocates from malloc as before.
use std::alloc::{GlobalAlloc, Layout, System};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

/// Reserved address space: a sparse file, pages made only as they are touched.
const RESERVE: usize = 4 << 30;
const SMALL_STEP: usize = 16;
const SMALL_MAX: usize = 1024;
const LARGE_MAX: usize = 1 << 20;
const SMALL_CLASSES: usize = SMALL_MAX / SMALL_STEP; // 16..=1024 by 16
const LARGE_CLASSES: usize = 10; // 2 KB..=1 MB by powers of two
const CLASSES: usize = SMALL_CLASSES + LARGE_CLASSES;

pub struct Arena;

static BASE: AtomicUsize = AtomicUsize::new(0);
static TOP: AtomicUsize = AtomicUsize::new(0);
static ON: AtomicBool = AtomicBool::new(false);
static LOCK: AtomicBool = AtomicBool::new(false);
static mut FREE: [usize; CLASSES] = [0; CLASSES];
static mut BUMP: usize = 0;

/// Maps the arena; called once before the first `Loading`. Without it (no TMPDIR room), nothing changes.
pub fn init() {
    let Ok(file) = tempfile::tempfile() else { return };
    if file.set_len(RESERVE as u64).is_err() {
        return;
    }
    let Ok(map) = (unsafe { memmap2::MmapMut::map_mut(&file) }) else { return };
    let base = map.as_ptr() as usize;
    std::mem::forget(map);
    unsafe { BUMP = base };
    TOP.store(base + RESERVE, Ordering::Release);
    BASE.store(base, Ordering::Release);
}

/// Allocations made while it lives come from the arena.
pub struct Loading;
impl Loading {
    pub fn new() -> Self {
        ON.store(true, Ordering::Release);
        Loading
    }
}
impl Drop for Loading {
    fn drop(&mut self) {
        ON.store(false, Ordering::Release);
    }
}

/// Bytes handed out from the arena so far (high-water, free lists included).
pub fn used() -> usize {
    let base = BASE.load(Ordering::Acquire);
    if base == 0 { 0 } else { unsafe { BUMP - base } }
}

fn class(size: usize) -> Option<(usize, usize)> {
    if size <= SMALL_MAX {
        let n = size.max(1).div_ceil(SMALL_STEP);
        Some((n - 1, n * SMALL_STEP))
    } else if size <= LARGE_MAX {
        let rounded = size.next_power_of_two();
        Some((SMALL_CLASSES + rounded.trailing_zeros() as usize - 11, rounded))
    } else {
        None
    }
}

fn lock() {
    while LOCK.compare_exchange_weak(false, true, Ordering::Acquire, Ordering::Relaxed).is_err() {
        std::hint::spin_loop();
    }
}
fn unlock() {
    LOCK.store(false, Ordering::Release);
}

fn owns(ptr: *mut u8) -> bool {
    let base = BASE.load(Ordering::Acquire);
    base != 0 && (ptr as usize) >= base && (ptr as usize) < TOP.load(Ordering::Acquire)
}

unsafe fn take(layout: Layout) -> *mut u8 {
    let Some((c, bytes)) = class(layout.size()) else { return null_mut() };
    if layout.align() > SMALL_STEP {
        return null_mut();
    }
    lock();
    let ptr = unsafe {
        let head = FREE[c];
        if head != 0 {
            FREE[c] = *(head as *const usize);
            head as *mut u8
        } else if BUMP + bytes <= TOP.load(Ordering::Relaxed) {
            let p = BUMP;
            BUMP += bytes;
            p as *mut u8
        } else {
            null_mut()
        }
    };
    unlock();
    ptr
}

unsafe fn give(ptr: *mut u8, size: usize) {
    let (c, _) = class(size).expect("an arena block is 1 MB or less");
    lock();
    unsafe {
        *(ptr as *mut usize) = FREE[c];
        FREE[c] = ptr as usize;
    }
    unlock();
}

unsafe impl GlobalAlloc for Arena {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        if ON.load(Ordering::Relaxed) && BASE.load(Ordering::Relaxed) != 0 {
            let p = unsafe { take(layout) };
            if !p.is_null() {
                return p;
            }
        }
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        if ON.load(Ordering::Relaxed) && BASE.load(Ordering::Relaxed) != 0 {
            let p = unsafe { take(layout) };
            if !p.is_null() {
                unsafe { std::ptr::write_bytes(p, 0, layout.size()) };
                return p;
            }
        }
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        if owns(ptr) {
            unsafe { give(ptr, layout.size()) }
        } else {
            unsafe { System.dealloc(ptr, layout) }
        }
    }

    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        let into_arena = ON.load(Ordering::Relaxed) && BASE.load(Ordering::Relaxed) != 0;
        if !owns(ptr) && !into_arena {
            return unsafe { System.realloc(ptr, layout, new_size) };
        }
        if owns(ptr) && class(layout.size()).map(|c| c.1) >= Some(new_size) && new_size <= LARGE_MAX {
            return ptr; // still fits its block
        }
        let new_layout = unsafe { Layout::from_size_align_unchecked(new_size, layout.align()) };
        let fresh = unsafe { self.alloc(new_layout) };
        if !fresh.is_null() {
            unsafe {
                std::ptr::copy_nonoverlapping(ptr, fresh, layout.size().min(new_size));
                self.dealloc(ptr, layout);
            }
        }
        fresh
    }
}
