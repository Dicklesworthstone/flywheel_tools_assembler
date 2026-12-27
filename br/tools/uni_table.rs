// uni_table.rs: prints br/include/uni.h, what uni.S knows about characters. From the sources that br 0.7.6 was built with: the crates
// unicode-width 0.2.3 and regex-syntax 0.8.11, and the standard library of nightly-2026-08-31. With the crates' folders in U and R:
//   U=.../unicode-width-0.2.3 R=.../regex-syntax-0.8.11 rustc +nightly-2026-08-31 --edition 2021 uni_table.rs && ./uni_table > include/uni.h
#![allow(dead_code)]
#![feature(titlecase, case_ignorable)]

mod tables {
    include!(concat!(env!("U"), "/src/gen/tables.rs"));
}
mod width_info {
    #[derive(Clone, Copy, PartialEq, Eq)]
    pub struct WidthInfo(pub u16);
    mod gen {
        include!(concat!(env!("U"), "/src/gen/width_info.rs"));
    }
}
mod props {
    include!(concat!(env!("U"), "/src/gen/props.rs"));
}
mod lookup {
    include!(concat!(env!("U"), "/src/gen/lookup.rs"));
}
mod folding {
    include!(concat!(env!("R"), "/src/unicode_tables/case_folding_simple.rs"));
}
mod word {
    include!(concat!(env!("R"), "/src/unicode_tables/perl_word.rs"));
}

fn has(on: bool, bit: u32) -> u32 {
    if on { 1 << bit } else { 0 }
}

// Everything about a character in one word: the flags UN_* and, in the upper half, the crate's WidthInfo
fn kind(c: char) -> u32 {
    let (width, info) = lookup::lookup_width(c);
    let point = c as u32;
    let number = |b: [u8; 3]| u32::from_le_bytes([b[0], b[1], b[2], 0]);
    let stops = tables::NON_TRANSPARENT_ZERO_WIDTHS.iter().any(|&(lo, hi)| (number(lo)..=number(hi)).contains(&point));
    // Debug writes the character as it is, neither \u{..} nor \n. For the quotes and the backslash that is up to who asks
    let plain = c.escape_debug().len() == 1 || matches!(c, '"' | '\'' | '\\');
    u32::from(width)
        | has(props::starts_emoji_presentation_seq(c), 2)
        | has(props::starts_non_ideographic_text_presentation_seq(c), 3)
        | has(props::is_emoji_modifier_base(c), 4)
        | has(props::is_joining_group_lam(c), 5)
        | has(props::is_ligature_transparent(c), 6)
        | has(width == 0 && !stops, 7)
        | has(plain, 8)
        | has(c.is_cased(), 9)
        | has(c.is_case_ignorable(), 10)
        | has(word::PERL_WORD.iter().any(|&(lo, hi)| (lo..=hi).contains(&c)), 11)
        | u32::from(info.0) << 16
}

fn words(name: &str, all: &[String]) {
    println!(".macro {name}");
    for line in all.chunks(10) {
        println!("    .long {}", line.join(", "));
    }
    println!(".endm");
}

// Characters and what they become, as runs of (first, how many, step 1 or 2) and the distance
fn runs(all: impl Iterator<Item = (u32, u32)>) -> Vec<String> {
    let mut runs: Vec<(u32, u32, u32, i32)> = Vec::new();
    for (c, to) in all {
        let away = to as i32 - c as i32;
        if let Some(run) = runs.last_mut() {
            let step = c - (run.0 + (run.1 - 1) * run.2);
            if run.3 == away && run.1 < 1023 && (step == run.2 || run.1 == 1 && step <= 2) {
                run.2 = step;
                run.1 += 1;
                continue;
            }
        }
        runs.push((c, 1, 1, away));
    }
    runs.iter().map(|r| format!("{:#x}, {}", r.0 << 11 | r.1 << 1 | (r.2 - 1), r.3)).collect()
}

fn main() {
    let mut kinds: Vec<u32> = Vec::new();
    let mut ranges = Vec::new();
    let mut before = None;
    for point in 0..=0x10ffffu32 {
        // Half of a surrogate pair is no character: it goes on with what is before it
        let Some(c) = char::from_u32(point) else { continue };
        let kind = kind(c);
        if before != Some(kind) {
            let index = kinds.iter().position(|&k| k == kind).unwrap_or_else(|| {
                kinds.push(kind);
                kinds.len() - 1
            });
            assert!(index < 256);
            ranges.push(format!("{:#x}", (point as usize) << 8 | index));
            before = Some(kind);
        }
    }
    // The first of the characters that are the same without case, if that is another one
    let folds = runs(folding::CASE_FOLDING_SIMPLE.iter().filter_map(|&(c, others)| {
        let first = others.iter().map(|&o| o as u32).min().unwrap();
        (first < c as u32).then_some((c as u32, first))
    }));
    // Small and capital letters, as char::to_lowercase and to_uppercase have them. More than one character: SPECIAL_*, up to three
    let all = || (128..=0x10ffff).filter_map(char::from_u32);
    let single = |c: char, to: Vec<char>| (to.len() == 1 && to[0] != c).then(|| (c as u32, to[0] as u32));
    let special = |c: char, to: Vec<char>| {
        (to.len() > 1).then(|| format!("{:#x}, {:#x}, {:#x}, {:#x}", c as u32, to[0] as u32, to[1] as u32, to.get(2).map_or(0, |&c| c as u32)))
    };
    let lower = runs(all().filter_map(|c| single(c, c.to_lowercase().collect())));
    let upper = runs(all().filter_map(|c| single(c, c.to_uppercase().collect())));
    let special_lower: Vec<_> = all().filter_map(|c| special(c, c.to_lowercase().collect())).collect();
    let special_upper: Vec<_> = all().filter_map(|c| special(c, c.to_uppercase().collect())).collect();
    assert!(special_lower == ["0x130, 0x69, 0x307, 0x0"]);
    println!("/* uni.h: made by tools/uni_table.rs. Don't edit.");
    println!(" * UNI_RANGES: sorted words of (first code point << 8 | number of the kind). UNI_KINDS: the kinds, UN_* bits and unicode-width's");
    println!(" * WidthInfo in the upper half. UNI_FOLDS: sorted pairs of (first code point << 11 | how many << 1 | step - 1) and the distance to");
    println!(" * the first character that is the same without case. UNI_LOWER, UNI_UPPER: such pairs for the small and the capital letter, from");
    println!(" * U+0080 on. UNI_SPECIAL: a letter whose capital is two or three characters, and those. */");
    println!("#define UNI_NRANGES {}\n#define UNI_NFOLDS {}", ranges.len(), folds.len());
    println!("#define UNI_NLOWER {}\n#define UNI_NUPPER {}\n#define UNI_NSPECIAL {}", lower.len(), upper.len(), special_upper.len());
    words("UNI_RANGES", &ranges);
    words("UNI_KINDS", &kinds.iter().map(|k| format!("{k:#x}")).collect::<Vec<_>>());
    words("UNI_FOLDS", &folds);
    words("UNI_LOWER", &lower);
    words("UNI_UPPER", &upper);
    words("UNI_SPECIAL", &special_upper);
}
