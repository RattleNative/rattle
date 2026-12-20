// Copyright 2026 Anthropic PBC
// SPDX-License-Identifier: Apache-2.0

//! The file with the `unsafe` code, four calls of which term.rs answers for: memory that is reserved whole and committed as it is touched.

use crate::globals::Globals;
use crate::limit::{Limit, Meter, limit, stack_address};
use crate::machine::{Machine, Memory};
use std::cell::Cell;
use std::marker::PhantomData;
use std::ops::Range;
use std::sync::atomic::Ordering::{Relaxed, Release};
use std::sync::atomic::{AtomicU32, AtomicU64, AtomicUsize};
use std::sync::{Arc, Mutex};

#[cfg(test)]
mod tests;

/// Miri has not these three: what the system may do is done here.
#[cfg(miri)]
mod libc {
    pub use ::libc::*;

    pub const MAP_NORESERVE: c_int = 0;

    pub unsafe fn getrlimit(_: __rlimit_resource_t, limit: *mut rlimit) -> c_int {
        // SAFETY: the caller's.
        unsafe { (*limit).rlim_cur = RLIM_INFINITY };
        0
    }

    /// Of pages that are free to be taken, every other one is.
    pub unsafe fn madvise(at: *mut c_void, len: usize, how: c_int) -> c_int {
        let (page, step) = (super::page(), if how == MADV_FREE { 2 } else { 1 });
        for k in (0..len / page)
            .step_by(step)
            .filter(|_| how != MADV_POPULATE_WRITE)
        {
            // SAFETY: the caller's.
            unsafe { at.byte_add(k * page).write_bytes(0, page) };
        }
        0
    }
}

/// The bytes that the process may map, or those that it may write if they are fewer.
#[cfg(unix)]
pub fn address_space() -> usize {
    let [all, written] = [libc::RLIMIT_AS, libc::RLIMIT_DATA].map(|resource| {
        let mut limit = libc::rlimit {
            rlim_cur: 0,
            rlim_max: 0,
        };
        // SAFETY: it writes to `limit` alone.
        unsafe { libc::getrlimit(resource, &mut limit) };
        limit.rlim_cur as usize
    });
    all.min(written)
}

/// Windows has no POSIX `RLIMIT_AS`/`RLIMIT_DATA`; reservations use `MEM_RESERVE` and commit lazily.
#[cfg(windows)]
pub fn address_space() -> usize {
    usize::MAX
}

/// Whether the process may map less than 64 TiB.
pub fn is_short() -> bool {
    (address_space() as u64) < 1 << 46
}

/// One of 2,048 addresses that lie 32 GiB apart. None at 32 bits.
fn roomy(k: usize) -> Option<usize> {
    usize::try_from((1u64 << 45) + ((k as u64 % 2048) << 35)).ok()
}

/// What Linux alone offers: a mapping at one address or none, pages that read as zero once they are given back, and
/// pages asked for ahead.
#[cfg(all(target_os = "linux", not(antt_any_unix)))]
mod os {
    pub const THERE: i32 = libc::MAP_FIXED_NOREPLACE;
    pub const ZEROED: Option<i32> = Some(libc::MADV_DONTNEED);
    pub const AHEAD: Option<i32> = Some(libc::MADV_POPULATE_WRITE);
}

#[cfg(all(unix, not(all(target_os = "linux", not(antt_any_unix)))))]
mod os {
    pub const THERE: i32 = 0;
    pub const ZEROED: Option<i32> = None;
    pub const AHEAD: Option<i32> = None;
}

#[cfg(windows)]
mod os {
    pub const ZEROED: Option<i32> = Some(1);
}

/// Zeroed address space for `len` values of `T`, if there is so much.
fn reserve<T>(len: usize) -> Option<*mut T> {
    map(0, len.checked_mul(size_of::<T>())?).map(<*mut u8>::cast)
}

/// The same in bytes, at the address `at` and nowhere else, unless that is 0.
#[cfg(unix)]
fn map(at: usize, bytes: usize) -> Option<*mut u8> {
    let there = if at == 0 { 0 } else { os::THERE };
    let flags = libc::MAP_PRIVATE | libc::MAP_ANON | libc::MAP_NORESERVE | there;
    let hint = std::ptr::without_provenance_mut(at);
    // SAFETY: a fresh anonymous mapping aliases nothing, and this one replaces none.
    let p = unsafe {
        libc::mmap(
            hint,
            bytes,
            libc::PROT_READ | libc::PROT_WRITE,
            flags,
            -1,
            0,
        )
    };
    if p != libc::MAP_FAILED && at != 0 && p != hint {
        // SAFETY: it was made just now, by a system that took the address for a hint.
        unsafe { libc::munmap(p, bytes) };
        return None;
    }
    (p != libc::MAP_FAILED).then_some(p.cast())
}

#[cfg(unix)]
unsafe fn unmap(ptr: *mut u8, bytes: usize) {
    // SAFETY: caller guarantees (ptr, bytes) is a live mapping returned by `map`.
    unsafe { libc::munmap(ptr.cast(), bytes) };
}

#[cfg(unix)]
fn page() -> usize {
    // SAFETY: it reads a number.
    unsafe { libc::sysconf(libc::_SC_PAGESIZE) as usize }
}

/// Windows sparse reservations: `MEM_RESERVE` + a lock-free vectored exception handler that
/// lazily commits 64 KiB chunks on first touch, matching Linux `MAP_NORESERVE`.
#[cfg(windows)]
mod win {
    use std::ffi::c_void;
    use std::sync::atomic::Ordering::{Acquire, Relaxed, Release};
    use std::sync::atomic::{AtomicUsize, fence};
    use std::sync::{Mutex, Once, OnceLock};

    const MEM_COMMIT: u32 = 0x1000;
    const MEM_RESERVE: u32 = 0x2000;
    const MEM_DECOMMIT: u32 = 0x4000;
    const MEM_RELEASE: u32 = 0x8000;
    const PAGE_NOACCESS: u32 = 0x01;
    const PAGE_READWRITE: u32 = 0x04;
    const EXCEPTION_ACCESS_VIOLATION: u32 = 0xC000_0005;
    const EXCEPTION_CONTINUE_EXECUTION: i32 = -1;
    const EXCEPTION_CONTINUE_SEARCH: i32 = 0;
    const COMMIT_CHUNK: usize = 64 * 1024;
    const MAX_RANGES: usize = 8192;

    #[repr(C)]
    struct SystemInfo {
        dw_oem_id: u32,
        dw_page_size: u32,
        lp_minimum_application_address: *mut c_void,
        lp_maximum_application_address: *mut c_void,
        dw_active_processor_mask: usize,
        dw_number_of_processors: u32,
        dw_processor_type: u32,
        dw_allocation_granularity: u32,
        w_processor_level: u16,
        w_processor_revision: u16,
    }

    #[repr(C)]
    struct ExceptionRecord {
        exception_code: u32,
        exception_flags: u32,
        exception_record: *mut ExceptionRecord,
        exception_address: *mut c_void,
        number_parameters: u32,
        exception_information: [usize; 15],
    }

    #[repr(C)]
    struct ExceptionPointers {
        exception_record: *mut ExceptionRecord,
        context_record: *mut c_void,
    }

    unsafe extern "system" {
        fn VirtualAlloc(
            lp_address: *mut c_void,
            dw_size: usize,
            fl_allocation_type: u32,
            fl_protect: u32,
        ) -> *mut c_void;
        fn VirtualFree(lp_address: *mut c_void, dw_size: usize, dw_free_type: u32) -> i32;
        fn GetSystemInfo(lp_system_info: *mut SystemInfo);
        fn AddVectoredExceptionHandler(
            first: u32,
            handler: extern "system" fn(*mut ExceptionPointers) -> i32,
        ) -> *mut c_void;
    }

    struct Slot {
        seq: AtomicUsize,
        start: AtomicUsize,
        end: AtomicUsize,
    }

    const EMPTY: Slot = Slot {
        seq: AtomicUsize::new(0),
        start: AtomicUsize::new(0),
        end: AtomicUsize::new(0),
    };

    static RANGES: [Slot; MAX_RANGES] = [EMPTY; MAX_RANGES];
    static HIGH_WATER: AtomicUsize = AtomicUsize::new(0);
    static REG_LOCK: Mutex<()> = Mutex::new(());
    static VEH_INIT: Once = Once::new();
    static PAGE_SIZE: OnceLock<usize> = OnceLock::new();

    /// Lock-free vectored exception handler: commits 64 KiB chunks inside registered reservations.
    extern "system" fn veh_handler(info: *mut ExceptionPointers) -> i32 {
        if info.is_null() {
            return EXCEPTION_CONTINUE_SEARCH;
        }
        // SAFETY: Windows passes a valid `EXCEPTION_POINTERS` to the vectored exception handler.
        let rec = unsafe { (*info).exception_record };
        if rec.is_null() {
            return EXCEPTION_CONTINUE_SEARCH;
        }
        // SAFETY: `rec` was checked non-null and is populated by the OS before invoking the VEH.
        let (code, nparams, fault_addr) = unsafe {
            (
                (*rec).exception_code,
                (*rec).number_parameters,
                (*rec).exception_information[1],
            )
        };
        if code != EXCEPTION_ACCESS_VIOLATION || nparams < 2 {
            return EXCEPTION_CONTINUE_SEARCH;
        }
        let limit = HIGH_WATER.load(Acquire);
        for slot in &RANGES[..limit] {
            let seq1 = slot.seq.load(Acquire);
            if seq1 & 1 != 0 {
                continue;
            }
            let s = slot.start.load(Relaxed);
            let e = slot.end.load(Relaxed);
            fence(Acquire);
            let seq2 = slot.seq.load(Relaxed);
            if seq1 != seq2 || s == 0 || fault_addr < s || fault_addr >= e {
                continue;
            }
            let chunk_start = (fault_addr & !(COMMIT_CHUNK - 1)).max(s);
            let chunk_end = chunk_start.saturating_add(COMMIT_CHUNK).min(e);
            // SAFETY: `[chunk_start, chunk_end)` lies within the registered `MEM_RESERVE` region.
            let p = unsafe {
                VirtualAlloc(
                    std::ptr::without_provenance_mut(chunk_start),
                    chunk_end - chunk_start,
                    MEM_COMMIT,
                    PAGE_READWRITE,
                )
            };
            return if p.is_null() {
                EXCEPTION_CONTINUE_SEARCH
            } else {
                EXCEPTION_CONTINUE_EXECUTION
            };
        }
        EXCEPTION_CONTINUE_SEARCH
    }

    fn ensure_veh() {
        VEH_INIT.call_once(|| {
            // SAFETY: `veh_handler` has the required Win32 signature and takes no locks.
            let h = unsafe { AddVectoredExceptionHandler(1, veh_handler) };
            assert!(!h.is_null(), "AddVectoredExceptionHandler failed");
        });
    }

    fn register(start: usize, end: usize) -> bool {
        let _guard = REG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for (i, slot) in RANGES.iter().enumerate() {
            if slot.start.load(Relaxed) == 0 {
                let seq = slot.seq.load(Relaxed);
                slot.seq.store(seq.wrapping_add(1), Release);
                slot.start.store(start, Relaxed);
                slot.end.store(end, Relaxed);
                slot.seq.store(seq.wrapping_add(2), Release);
                if i + 1 > HIGH_WATER.load(Relaxed) {
                    HIGH_WATER.store(i + 1, Release);
                }
                return true;
            }
        }
        false
    }

    fn unregister(start: usize) {
        let _guard = REG_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for slot in &RANGES {
            if slot.start.load(Relaxed) == start {
                let seq = slot.seq.load(Relaxed);
                slot.seq.store(seq.wrapping_add(1), Release);
                slot.start.store(0, Relaxed);
                slot.end.store(0, Relaxed);
                slot.seq.store(seq.wrapping_add(2), Release);
                return;
            }
        }
    }

    pub fn map(at: usize, bytes: usize) -> Option<*mut u8> {
        ensure_veh();
        if bytes == 0 {
            return None;
        }
        let hint = std::ptr::without_provenance_mut(at);
        // SAFETY: fresh `MEM_RESERVE` region aliases nothing; VEH commits pages lazily on touch.
        let p = unsafe { VirtualAlloc(hint, bytes, MEM_RESERVE, PAGE_NOACCESS) };
        if p.is_null() {
            return None;
        }
        if at != 0 && p.addr() != at {
            // SAFETY: freshly reserved above; dwSize must be 0 with MEM_RELEASE.
            unsafe { VirtualFree(p, 0, MEM_RELEASE) };
            return None;
        }
        if !register(p.addr(), p.addr().checked_add(bytes)?) {
            // SAFETY: registration failed; release the reservation made above.
            unsafe { VirtualFree(p, 0, MEM_RELEASE) };
            return None;
        }
        Some(p.cast())
    }

    pub unsafe fn unmap(ptr: *mut u8) {
        unregister(ptr.addr());
        // SAFETY: caller guarantees `ptr` is the base address returned by `map`; dwSize must be 0.
        unsafe { VirtualFree(ptr.cast(), 0, MEM_RELEASE) };
    }

    pub fn decommit(ptr: *mut u8, len: usize) -> bool {
        // SAFETY: caller guarantees `[ptr, ptr + len)` is a page-aligned range inside its mapping.
        unsafe { VirtualFree(ptr.cast(), len, MEM_DECOMMIT) != 0 }
    }

    pub fn page_size() -> usize {
        *PAGE_SIZE.get_or_init(|| {
            let mut info = std::mem::MaybeUninit::<SystemInfo>::zeroed();
            // SAFETY: GetSystemInfo initializes the provided SYSTEM_INFO buffer.
            unsafe { GetSystemInfo(info.as_mut_ptr()) };
            // SAFETY: initialized by GetSystemInfo above.
            let p = unsafe { info.assume_init() }.dw_page_size;
            usize::try_from(p).ok().filter(|&p| p > 0).unwrap_or(4096)
        })
    }
}

#[cfg(windows)]
fn map(at: usize, bytes: usize) -> Option<*mut u8> {
    win::map(at, bytes)
}

#[cfg(windows)]
unsafe fn unmap(ptr: *mut u8, _bytes: usize) {
    // SAFETY: forwarded to `win::unmap` with the same caller contract.
    unsafe { win::unmap(ptr) };
}

#[cfg(windows)]
fn page() -> usize {
    win::page_size()
}

/// What threads write, on cache lines of its own.
#[derive(Default)]
#[repr(align(128))]
pub struct Apart<T>(pub T);

/// An array of `u32` that threads extend, each through a [`Chunk`] of its own. A word is written before anyone else
/// learns its place, and not again unless no one else has; but for [`Words::cell`]s, which are atomic from then on.
pub struct Words {
    base: *mut u32,
    /// A power of two, less one. So many words are mapped, as many again, or `LONGEST` if that is less, and 2¹⁴ more.
    mask: AtomicUsize,
    /// to how many it may grow
    most: usize,
    /// low places lie below this
    low: usize,
    /// the first place that no chunk holds, in the low part and above
    next: Apart<[AtomicUsize; 2]>,
    /// the words that were asked for in the low part
    asked: AtomicUsize,
    growing: Mutex<()>,
}

// SAFETY: chunks are disjoint, a place is handed to others only after its run was written, and cells are atomic.
unsafe impl Sync for Words {}
// SAFETY: it owns its mapping.
unsafe impl Send for Words {}

/// A part of [`Words`] that one thread may write.
#[derive(Default)]
pub struct Chunk {
    /// what was written from here on may be taken back
    mark: usize,
    next: usize,
    end: usize,
}

impl Chunk {
    pub fn room(&self) -> usize {
        self.end - self.next
    }

    pub fn mark(&mut self) {
        self.mark = self.next;
    }

    pub fn take_back(&mut self) {
        self.next = self.mark;
    }

    pub fn since_mark(&self, at: usize) -> bool {
        (self.mark..self.next).contains(&at)
    }
}

/// The longest run.
pub const LONGEST: usize = 1 << 23;
const CHUNK: usize = 1 << 16;
const FEW: usize = 1 << 19;

/// The bytes that are mapped for so many words.
fn mapped(len: usize) -> usize {
    4 * (len + len.min(LONGEST) + (1 << 14))
}

/// A place in [`Words`]. Its readers take `k` modulo 16, so they go at most 15 words past what `get` reaches.
#[derive(Clone, Copy)]
pub struct Near<'a>(*const u32, usize, PhantomData<&'a Words>);

impl<'a> Near<'a> {
    #[inline(always)]
    pub fn word(self, k: usize) -> u32 {
        // SAFETY: `mapped` maps 2¹⁴ words past all that `get` reaches, and the writers' callers see to it that it is not being written.
        unsafe { self.0.add(k % 16).read() }
    }

    #[inline(always)]
    pub fn fetch(self) {
        fetch(self.0);
    }

    /// The `len` words from the k-th on.
    #[inline(always)]
    pub fn run(self, k: usize, len: usize) -> &'a [u32] {
        // SAFETY: the same.
        unsafe { std::slice::from_raw_parts(self.0.add(k % 16), (len % LONGEST) & self.1) }
    }
}

impl Words {
    /// At most `most` words, a power of two. Unless address space is free, they begin as a few, at an address with
    /// much room behind it, and more are mapped there on need.
    pub fn new(most: usize) -> Words {
        Words::begin(most, is_short() && most > FEW)
    }

    fn begin(most: usize, short: bool) -> Words {
        let first = (stack_address() >> 20) * 61;
        let few = |k: usize| Some((FEW, most, map(roomy(first + k)?, mapped(FEW))?));
        let fits = |k: u32| Some((most >> k, most >> k, map(0, mapped(most >> k))?));
        let (len, most, base) = (short.then(|| (0..2048).find_map(few)).flatten())
            .or_else(|| (2 * u32::from(short)..most.ilog2()).find_map(fits))
            .unwrap_or_else(|| limit(Limit::Memory));
        let low = (len / 4).min(1 << 23);
        Words {
            base: base.cast(),
            mask: AtomicUsize::new(len - 1),
            most,
            low,
            next: Apart([AtomicUsize::new(low), AtomicUsize::new(8)]),
            asked: AtomicUsize::new(0),
            growing: Mutex::default(),
        }
    }

    /// Whether the places below `end` are there.
    fn reach(&self, end: usize) -> bool {
        let _alone = self.growing.lock();
        let (len, wider) = (self.mask.load(Relaxed) + 1, end.next_power_of_two());
        if len < wider {
            let from = self.base.addr() + mapped(len);
            if wider > self.most || map(from, mapped(wider) - mapped(len)).is_none() {
                return false;
            }
            self.mask.store(wider - 1, Release);
        }
        true
    }

    /// No place has been given from here on.
    #[cfg(test)]
    pub fn top(&self) -> usize {
        self.next.0[0].load(Relaxed)
    }

    /// All places are given that 31 bits can name.
    pub fn ended(&self) -> bool {
        self.next.0[0].load(Relaxed) >= 1 << 31
    }

    pub fn low_taken(&self) -> usize {
        self.asked.load(Relaxed)
    }

    /// Room for `need` words or more; `low`: beside the other lists, while there is room.
    pub fn chunk(&self, low: bool, need: usize) -> Option<Chunk> {
        let size = need.max(if low { 1 << 10 } else { CHUNK });
        let low = low && self.asked.fetch_add(size, Relaxed) + size < self.low / 2;
        // (a request that is refused moves `next` too, which must not wrap at 32 bits)
        if self.next.0[usize::from(low)].load(Relaxed) > self.most {
            return None;
        }
        let next = self.next.0[usize::from(low)].fetch_add(size, Relaxed);
        let end = next + size;
        let there = if low {
            end <= self.low
        } else {
            self.reach(end)
        };
        there.then_some(Chunk {
            mark: next,
            next,
            end,
        })
    }

    /// Gives back the pages of a chunk's free part.
    ///
    /// # Safety
    /// No one reads that part, or holds a borrow of it.
    pub unsafe fn recycle(&self, chunk: &mut Chunk) {
        let at = |place: usize| self.base.addr() + 4 * place;
        give_back(self.base, pages(at(chunk.next), at(chunk.end)));
    }

    /// Writes `head` and `tail`, and gives the place of `head`.
    ///
    /// # Safety
    /// No one reads the chunk's free part, or holds a borrow of it.
    #[inline]
    pub unsafe fn push<const N: usize>(&self, c: &mut Chunk, head: &[u32; N], tail: &[u32]) -> u32 {
        let at = c.next;
        assert!(N + tail.len() <= c.room() && c.end <= self.mask() + 1);
        c.next = at + N + tail.len();
        // SAFETY: at..c.next lies in that part, which is mapped.
        unsafe {
            self.base.add(at).cast::<[u32; N]>().write(*head);
            (tail.iter().zip(at + N..)).for_each(|(&word, k)| self.base.add(k).write(word));
        }
        at as u32
    }

    /// Writes a word again.
    ///
    /// # Safety
    /// No one reads it meanwhile, or holds a borrow of it.
    pub unsafe fn mend(&self, c: &mut Chunk, at: usize, word: u32) {
        assert!(c.since_mark(at));
        // SAFETY: it is mapped, and the rest is the caller's.
        unsafe { self.base.add(at & self.mask()).write(word) }
    }

    /// # Safety
    /// While the borrow lasts, and once others know its place, the word is used in this way alone.
    #[inline(always)]
    pub unsafe fn cell(&self, at: usize) -> &AtomicU32 {
        // SAFETY: it is mapped and aligned, and the rest is the caller's.
        unsafe { AtomicU32::from_ptr(self.base.add(at & self.mask())) }
    }

    #[inline(always)]
    fn mask(&self) -> usize {
        self.mask.load(Relaxed)
    }

    /// The `len` words from place `at` on.
    #[inline(always)]
    pub fn get(&self, at: usize, len: usize) -> &[u32] {
        let mask = self.mask();
        // SAFETY: every such range is mapped, and the writers' callers see to it that it is not written meanwhile.
        unsafe { std::slice::from_raw_parts(self.base.add(at & mask), (len % LONGEST) & mask) }
    }

    #[inline(always)]
    pub fn near(&self, at: usize) -> Near<'_> {
        let mask = self.mask();
        Near(self.base.wrapping_add(at & mask), mask, PhantomData)
    }

    #[inline(always)]
    pub fn word(&self, at: usize) -> u32 {
        // SAFETY: as above.
        unsafe { self.base.add(at & self.mask()).read() }
    }
}

/// For the tests, in which Miri judges each call.
#[cfg(test)]
impl Words {
    fn pushed<const N: usize>(&self, c: &mut Chunk, head: &[u32; N], tail: &[u32]) -> u32 {
        // SAFETY: the test's.
        unsafe { self.push(c, head, tail) }
    }

    fn mended(&self, c: &mut Chunk, at: usize, word: u32) {
        // SAFETY: the same.
        unsafe { self.mend(c, at, word) }
    }

    fn recycled(&self, c: &mut Chunk) {
        // SAFETY: the same.
        unsafe { self.recycle(c) }
    }

    fn link(&self, at: usize) -> &AtomicU32 {
        // SAFETY: the same.
        unsafe { self.cell(at) }
    }
}

impl Drop for Words {
    fn drop(&mut self) {
        // SAFETY: the mapping is this value's own, and no borrow of it is left.
        unsafe { unmap(self.base.cast(), mapped(self.mask() + 1)) };
    }
}

/// So many words of a room, and of what is mapped past its end, that no `u16` lies outside.
pub type Window = [Cell<u64>; 1 << 16];

/// Words for one thread at a time, zero at first; a power of two of them.
pub struct Cells(*mut Cell<u64>, usize);

// SAFETY: it owns its mapping, and a `Room` cannot leave the thread that borrows it.
unsafe impl Send for Cells {}

/// A borrow of them, in which a place is cut to their number.
#[derive(Clone, Copy)]
pub struct Room<'h> {
    base: *const Cell<u64>,
    /// their number, less one
    mask: usize,
    of: PhantomData<&'h Cell<u64>>,
}

impl Cells {
    /// None: the address space is not to be had.
    pub fn new(len: usize) -> Option<Cells> {
        assert!(len.is_power_of_two());
        reserve(len + size_of::<Window>() / 8).map(|base| Cells(base, len))
    }

    pub fn room(&self) -> Room<'_> {
        Room {
            base: self.0,
            mask: self.1 - 1,
            of: PhantomData,
        }
    }
}

impl<'h> Room<'h> {
    #[inline(always)]
    pub fn at(self, place: usize) -> &'h Cell<u64> {
        &self.window(place)[0]
    }

    #[inline(always)]
    pub fn all(self) -> &'h [Cell<u64>] {
        // SAFETY: the mapping lives as long as the borrow, and all zeros is a value.
        unsafe { std::slice::from_raw_parts(self.base, self.mask + 1) }
    }

    #[inline(always)]
    fn window(self, place: usize) -> &'h Window {
        // SAFETY: the same; the place is cut to the room, and a window more is mapped.
        unsafe { &*self.base.add(place & self.mask).cast() }
    }

    /// From a place that needs no cutting, unless the caller is wrong.
    #[inline(always)]
    pub fn from(self, place: usize) -> &'h Window {
        assert!(place <= self.mask);
        self.window(place)
    }

    /// Where the window begins.
    #[inline(always)]
    pub fn place(self, it: &Window) -> usize {
        it.as_ptr().addr().wrapping_sub(self.base.addr()) / 8
    }
}

/// The whole pages between two addresses.
fn pages(from: usize, to: usize) -> Range<usize> {
    let page = page();
    from.next_multiple_of(page).min(to)..(to / page * page).max(from.next_multiple_of(page).min(to))
}

/// Whether they were given back, of the memory to which `among` points. On Linux they then read as zero; elsewhere
/// only if they were zero before.
#[cfg(unix)]
fn give_back<T>(among: *const T, pages: Range<usize>) -> bool {
    let (from, how) = (
        among.with_addr(pages.start).cast_mut().cast(),
        os::ZEROED.unwrap_or(libc::MADV_FREE),
    );
    // SAFETY: each caller names memory that it alone holds and may set to zero.
    pages.is_empty() || unsafe { libc::madvise(from, pages.len(), how) } == 0
}

#[cfg(windows)]
fn give_back<T>(among: *const T, pages: Range<usize>) -> bool {
    let from = among.with_addr(pages.start).cast_mut().cast();
    pages.is_empty() || win::decommit(from, pages.len())
}

/// Asks for the pages at once, which are about to be written. (An older system refuses, and nothing is lost.)
pub fn commit(words: &[Cell<u64>]) {
    #[cfg(unix)]
    if let Some(how) = os::AHEAD {
        let all = words.as_ptr_range();
        let whole = pages(all.start.addr(), all.end.addr());
        let from = all.start.with_addr(whole.start).cast_mut().cast();
        // SAFETY: it changes no content.
        unsafe { libc::madvise(from, whole.len(), how) };
    }
    #[cfg(not(unix))]
    let _ = words;
}

/// Sets the words to zero, and gives their whole pages back.
pub fn release(words: &[Cell<u64>]) {
    let all = words.as_ptr_range();
    let whole = pages(all.start.addr(), all.end.addr());
    let [from, to] = [whole.start, whole.end].map(|at| (at - all.start.addr()) / 8);
    if os::ZEROED.is_none() {
        words[from..to].iter().for_each(|w| w.set(0));
    }
    let gone = if give_back(all.start, whole) {
        to
    } else {
        from
    };
    words[..from]
        .iter()
        .chain(&words[gone..])
        .for_each(|w| w.set(0));
}

impl Drop for Cells {
    fn drop(&mut self) {
        // SAFETY: the mapping is this value's own, and no borrow of it is left.
        unsafe { unmap(self.0.cast(), self.1 * 8 + size_of::<Window>()) };
    }
}

/// A zeroed table whose pages are committed as they are touched.
pub struct Table<T>(*mut T, usize);

// SAFETY: it holds atomics.
unsafe impl<T: Atomic> Sync for Table<T> {}
// SAFETY: it owns its mapping.
unsafe impl<T: Atomic> Send for Table<T> {}

/// # Safety
/// All zeros is a value of the type, which threads may share.
pub unsafe trait Atomic {}
// SAFETY: it is so.
unsafe impl Atomic for AtomicU64 {}

pub fn zeroed<T: Atomic>(len: usize) -> Option<Table<T>> {
    reserve(len).map(|base| Table(base, len))
}

impl<T: Atomic> std::ops::Deref for Table<T> {
    type Target = [T];
    #[inline(always)]
    fn deref(&self) -> &[T] {
        // SAFETY: the mapping lives as long as `self`, and all zeros is such a value.
        unsafe { std::slice::from_raw_parts(self.0, self.1) }
    }
}

impl<T> Drop for Table<T> {
    fn drop(&mut self) {
        // SAFETY: the mapping is this value's own, and no borrow of it is left.
        unsafe { unmap(self.0.cast(), self.1 * size_of::<T>()) };
    }
}

#[inline(always)]
pub fn prefetch<T>(it: &T) {
    fetch(std::ptr::from_ref(it));
}

#[inline(always)]
fn fetch<T>(_at: *const T) {
    #[cfg(target_arch = "x86_64")]
    // SAFETY: a hint, which reads nothing.
    unsafe {
        use std::arch::x86_64::{_MM_HINT_T0, _mm_prefetch};
        _mm_prefetch::<_MM_HINT_T0>(_at.cast())
    }
}

/// Words read as a type that is one word.
///
/// # Safety
/// The type is `repr(transparent)` over `u32`.
pub unsafe trait Word: Copy {}
// SAFETY: `ids!` makes it so.
unsafe impl Word for crate::term::Tm {}
// SAFETY: the same.
unsafe impl Word for crate::term::Name {}
// SAFETY: the same.
unsafe impl Word for crate::term::Level {}

#[inline(always)]
pub fn words_as<T: Word>(w: &[u32]) -> &[T] {
    // SAFETY: the layouts are the same.
    unsafe { std::slice::from_raw_parts(w.as_ptr().cast(), w.len()) }
}

#[inline(always)]
pub fn as_words<T: Word>(w: &[T]) -> &[u32] {
    // SAFETY: the layouts are the same.
    unsafe { std::slice::from_raw_parts(w.as_ptr().cast(), w.len()) }
}

/// A machine, kept together with what it borrows, which is dropped after it.
pub struct Tied(
    Box<Machine<'static>>,
    #[expect(dead_code)] Box<Memory>,
    Arc<Globals>,
    /// the words of its heap
    usize,
);

// SAFETY: the machine and the memory, which it alone borrows, move together; the tables are `Sync`.
unsafe impl Send for Tied {}

impl Tied {
    /// With a heap of so many words. None: the address space is not to be had, or the session's machines would take
    /// more than half of it. For a heap past 2³² words it counts as 128 TiB at most, which is what systems give.
    pub fn new(g: Arc<Globals>, words: usize) -> Option<Tied> {
        let bits = if words as u64 > 1 << 32 { 47 } else { 63 };
        let space = (address_space() as u64).min(1 << bits);
        let fits = |all: usize| words <= 1 << 20 || (all + words) as u64 <= space / 2 / 14;
        (g.rooms
            .try_update(Relaxed, Relaxed, |all| fits(all).then_some(all + words)))
        .ok()?;
        let Some(memory) = Memory::new(words).map(Box::new) else {
            g.rooms.fetch_sub(words, Relaxed);
            return None;
        };
        // SAFETY: neither moves, both outlive the machine, and no borrow of them leaves `with`.
        let machine = unsafe { Machine::new(&*Arc::as_ptr(&g), &*std::ptr::from_ref(&*memory)) };
        Some(Tied(Box::new(machine), memory, g, words))
    }

    /// Another over the same tables, which takes this one's room among the terms.
    pub fn another(&mut self, words: usize) -> Option<Tied> {
        let mut other = Tied::new(self.2.clone(), words)?;
        std::mem::swap(&mut other.0.pen, &mut self.0.pen);
        Some(other)
    }

    pub fn with<R>(&mut self, f: impl for<'a> FnOnce(&mut Machine<'a>) -> R) -> R {
        f(&mut self.0)
    }

    pub fn meter(&mut self) -> &mut Meter {
        &mut self.0.meter
    }
}

impl Drop for Tied {
    fn drop(&mut self) {
        self.2.rooms.fetch_sub(self.3, Relaxed);
    }
}
