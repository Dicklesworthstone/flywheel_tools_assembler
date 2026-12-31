/* asm.h: names, sections and addresses, the same for ELF and Mach-O. Every .S file includes this first.
 *
 * FN(name) .. END(name)   a global function with the platform's C ABI (SysV on x86-64, AAPCS64 on arm64).
 * SYM(name)               the symbol as the object format spells it. Use it wherever you name a function or a datum.
 * ADDR reg, SYM(name)     the address of a symbol of this program, position-independent.
 * RODATA / DATA / TEXT    switch sections. RELRO is for constants that hold addresses (.quad SYM(name)). BSS_SYM(name, size, align) makes zeroed memory, aligned to 1 << align.
 *
 * A text and its length: TEXT_LIT label, "text" in RODATA *above* the code that uses it makes `label` and the number
 * `label_len`. arm64: mov x1, #label_len. x86-64: mov esi, offset label_len.
 *
 * On Apple's arm64 a `;` begins a comment, so don't write two statements on a line. Comments: // on both.
 */
#ifndef BR_ASM_H
#define BR_ASM_H

/* OS_MAC: the system's own numbers and structs are those of macOS (sysdef.h). Ask for this in a module, not for __APPLE__: a module that
 * a2x.py translates is read as arm64 Linux, with OS_MAC and BR_FOR_X64 set by build.sh for the target. */
#if defined(__APPLE__) && !defined(OS_MAC)
#define OS_MAC 1
#endif
#if defined(_WIN32) && !defined(OS_WIN)
#define OS_WIN 1
#endif

#define TEXT .text
#define DATA .data

#ifdef __APPLE__
#define SYM(name) _##name
#define RELRO .section __DATA,__const
#define RODATA .section __TEXT,__const
#define END(name)
#define NOTE_STACK
#if defined(__aarch64__)
#define FN(name) .globl SYM(name) %% .private_extern SYM(name) %% .p2align 4 %% SYM(name):
#define BSS_SYM(name, bytes, align) .globl SYM(name) %% .private_extern SYM(name) %% .zerofill __DATA,__common,SYM(name),bytes,align
#else
#define FN(name) .globl SYM(name); .private_extern SYM(name); .p2align 4; SYM(name):
#define BSS_SYM(name, bytes, align) .globl SYM(name); .private_extern SYM(name); .zerofill __DATA,__common,SYM(name),bytes,align
#endif
#elif defined(_WIN32)
#define SYM(name) name
#define RELRO .section .rdata,"dr"
#define RODATA .section .rdata,"dr"
#define END(name)
#define NOTE_STACK
#define FN(name) .globl name; .p2align 4; name:
#define BSS_SYM(name, bytes, align) .section .bss$m,"bw"; .globl name; .p2align align; name:; .zero bytes; .text
#else
#define SYM(name) name
#define RELRO .section .data.rel.ro, "aw"
#define RODATA .section .rodata
#define END(name) .size name, . - name
#define NOTE_STACK .section .note.GNU-stack, "", %progbits
#define FN(name) .globl name; .hidden name; .p2align 4; .type name, %function; name:
#define BSS_SYM(name, bytes, align) .bss; .globl name; .hidden name; .p2align align; .type name, %object; name: .zero bytes; .size name, bytes; .text
#endif

/* Paths. SEP and SEP_S stand between two names. `CMP_SEP w9` sets Z if w9 is what separates them, `CMP_ABS x0, w9` if the path at x0, whose first byte is in w9, is a
 * whole one. On Windows that is X:\, \ and / both separate, and w16 and w17 are used up; the text has to have 3 bytes that can be read, as one with a NUL behind it. */
#ifdef OS_WIN
#define SEP 92
#define SEP_S "\\"
.macro CMP_SEP byte
    mov w17, #47
    cmp \byte, #92
    ccmp \byte, w17, #4, ne
.endm
.macro CMP_ABS path, byte
    ldrb w17, [\path, #2]
    mov w16, #92
    cmp w17, #47
    csel w17, w16, w17, eq
    ldrb w16, [\path, #1]
    cmp w17, #92
    mov w17, #58
    ccmp w16, w17, #0, eq
.endm
/* sha256(p, n, digest) of a lock's key: `tag` bytes, and a whole path behind them. br hashes the path there in UTF-16, and in its long form. */
.macro LOCK_SHA256 tag
    mov x3, \tag
    bl SYM(lock_sha256)
.endm
#else
#define SEP 47
#define SEP_S "/"
.macro CMP_SEP byte
    cmp \byte, #47
.endm
.macro CMP_ABS path, byte
    cmp \byte, #47
.endm
.macro LOCK_SHA256 tag
    bl SYM(sha256)
.endm
#endif

.macro TEXT_LIT label, text:vararg
\label: .ascii \text
.set \label\()_len, . - \label
.endm

#if defined(__aarch64__)
#ifdef __APPLE__
.macro ADDR reg, name
    adrp \reg, \name@PAGE
    add \reg, \reg, \name@PAGEOFF
.endm
#else
.macro ADDR reg, name
    adrp \reg, \name
    add \reg, \reg, :lo12:\name
.endm
#endif
/* Any number of 32 bits. The system's own (O_NOFOLLOW ..) don't all fit a mov on every target. */
.macro NUMBER reg, value:vararg
    movz \reg, #((\value) & 0xffff)
    movk \reg, #((\value) >> 16), lsl #16
.endm
/* A frame: x29 and x30 first, then the pairs that you save above them. size is a multiple of 16. */
.macro ENTER size
    stp x29, x30, [sp, #-\size]!
    mov x29, sp
.endm
.macro LEAVE size
    ldp x29, x30, [sp], #\size
    ret
.endm
/* A date to wait for: at a leap second (10^9 nanoseconds and more) it never comes for `ready` (S3, defer_in). ns is a w register. */
.macro LATER_THAN_ALL ns, sec, tmp
    movz \tmp, #0xCA00
    movk \tmp, #0x3B9A, lsl #16
    cmp \tmp, \ns, uxtw
    mov \tmp, #0x7fffffffffffffff
    csel \sec, \tmp, \sec, ls
.endm
/* What SQL sorts issues by, with time and place I_CREATED_SEC and I_CREATED_ORDER, or those of updated_at: the time, or the text's own place if a row
 * holds a form that isn't br's. The nanoseconds decide between equal ones. The flags are lost. */
.macro ISSUE_ORDER sec, issue, time, place, tmp
    ADDR \tmp, SYM(g_dates_raw)
    ldr \tmp, [\tmp]
    ldr \sec, [\issue, #\time]
    cmp \tmp, #0
    ldr \tmp, [\issue, #\place]
    csel \sec, \sec, \tmp, eq
.endm
#elif defined(__x86_64__)
.intel_syntax noprefix
.macro ADDR reg, name
    lea \reg, [rip + \name]
.endm
#else
#error "arm64 and x86-64 only"
#endif

#endif
