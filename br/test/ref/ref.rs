//! beads_rattle's own functions behind the C ABI, as the reference for the kernels. build.sh compiles it to libref.a.
use beads_rattle::{Token, answer, dates, edgetext, fast, json, saidshow, text};
use std::slice::from_raw_parts;

unsafe fn take<'a>(p: *const u8, n: u64) -> &'a [u8] {
    if n == 0 { &[] } else { unsafe { from_raw_parts(p, n as usize) } }
}

/// The bytes go to `out`, which the caller made large enough, and their number comes back.
unsafe fn give(bytes: &[u8], out: *mut u8) -> i64 {
    unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), out, bytes.len()) };
    bytes.len() as i64
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_plain(p: *const u8, n: u64) -> u64 {
    fast::plain(unsafe { take(p, n) }) as u64
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_ascii(p: *const u8, n: u64) -> u64 {
    fast::ascii(unsafe { take(p, n) }) as u64
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_line(p: *const u8, n: u64) -> u64 {
    fast::inside(unsafe { take(p, n) }) as u64
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_utf8(p: *const u8, n: u64) -> u64 {
    text::is_utf8(unsafe { take(p, n) }) as u64
}

/// `part` is in small letters already.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_has(p: *const u8, n: u64, part: *const u8, m: u64) -> u64 {
    text::contains(unsafe { take(part, m) }, &text::lowered(unsafe { take(p, n) })) as u64
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_less(p: *const u8, n: u64, q: *const u8, m: u64) -> u64 {
    text::is_less(unsafe { take(p, n) }, unsafe { take(q, m) }) as u64
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_quoted(p: *const u8, n: u64, out: *mut u8) -> i64 {
    let mut made = Vec::new();
    answer::push_quoted(&mut made, unsafe { take(p, n) });
    unsafe { give(&made, out) }
}

/// The inside of a JSON string, or -1 if `"` + it + `"` isn't one text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_unescape(p: *const u8, n: u64, out: *mut u8) -> i64 {
    let mut line = vec![34u8];
    line.extend_from_slice(unsafe { take(p, n) });
    line.push(34);
    match json::scan(&line).as_deref() {
        Some([Token::Text(it)]) => unsafe { give(it, out) },
        _ => -1,
    }
}

/// Seconds since 1970 and nanoseconds, and the date as it is printed. -1 if it is none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_date(p: *const u8, n: u64, sec: *mut i64, nanos: *mut u32, out: *mut u8) -> i64 {
    let Some(epoch) = dates::date(b"1970-01-01T00:00:00Z") else { return -2 };
    match dates::date(unsafe { take(p, n) }) {
        Some(it) => unsafe {
            *sec = it.at as i64 - epoch.at as i64;
            *nanos = it.nanos;
            give(&it.shown, out)
        },
        None => -1,
    }
}

/// How many columns a text takes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_width(p: *const u8, n: u64) -> u64 {
    edgetext::str_width(unsafe { take(p, n) })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_white(p: *const u8, n: u64) -> u64 {
    text::white_at(unsafe { take(p, n) }) as u64
}

/// A text cleaned of control characters and broken into lines, as `show` prints a description.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ref_wrapped(p: *const u8, n: u64, width: u64, out: *mut u8) -> i64 {
    let mut made = Vec::new();
    saidshow::push_wrapped(&mut made, width as usize, unsafe { take(p, n) });
    unsafe { give(&made, out) }
}
