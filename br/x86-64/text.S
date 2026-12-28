// text.S (x86-64): JSON string quoting/unescaping, integer printing, and RFC 3339 / chrono date parsing and printing.
// Contracts match beads_rattle/src/{answer,json,dates}.rt and specs/Dates.antt.
#include "asm.h"
#include "layout.h"

RODATA
lit_quote: .byte '"'
lit_esc_q: .ascii "\\\""
lit_esc_bs: .ascii "\\\\"
lit_esc_b: .ascii "\\b"
lit_esc_t: .ascii "\\t"
lit_esc_n: .ascii "\\n"
lit_esc_f: .ascii "\\f"
lit_esc_r: .ascii "\\r"
hex_lower: .ascii "0123456789abcdef"
month_days: .byte 0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31
.p2align 3
sec_to_1970: .quad 74784816000      // 865565 * 86400 (1 March -400 to 1 Jan 1970)

TEXT

// void out_quoted(const uint8_t *p, uint64_t n)
// Appends a JSON string with surrounding quotes, escaped as serde_json writes it.
FN(out_quoted)
    push rbx
    push r12
    sub rsp, 24                     // 16-aligned; [rsp..rsp+5] is \u00XX buffer
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rip + lit_quote]
    mov esi, 1
    call SYM(out_bytes)
.Lq_loop:
    test r12, r12
    jz .Lq_end
    mov rdi, rbx
    mov rsi, r12
    call SYM(k_plain)
    test rax, rax
    jz .Lq_esc
    mov rdi, rbx
    mov rsi, rax
    add rbx, rax
    sub r12, rax
    call SYM(out_bytes)
    test r12, r12
    jz .Lq_end
.Lq_esc:
    movzx eax, byte ptr [rbx]
    inc rbx
    dec r12
    cmp eax, '"'
    je .Lq_quote
    cmp eax, '\\'
    je .Lq_bs
    cmp eax, 8
    je .Lq_b
    cmp eax, 9
    je .Lq_t
    cmp eax, 10
    je .Lq_n
    cmp eax, 12
    je .Lq_f
    cmp eax, 13
    je .Lq_r
    // Control byte < 32: \u00XY (lowercase hex)
    mov byte ptr [rsp], '\\'
    mov byte ptr [rsp + 1], 'u'
    mov byte ptr [rsp + 2], '0'
    mov byte ptr [rsp + 3], '0'
    mov ecx, eax
    shr ecx, 4
    add cl, '0'
    mov [rsp + 4], cl
    and eax, 0xf
    lea rdx, [rip + hex_lower]
    mov al, [rdx + rax]
    mov [rsp + 5], al
    mov rdi, rsp
    mov esi, 6
    call SYM(out_bytes)
    jmp .Lq_loop
.Lq_quote:
    lea rdi, [rip + lit_esc_q]
    jmp .Lq_emit2
.Lq_bs:
    lea rdi, [rip + lit_esc_bs]
    jmp .Lq_emit2
.Lq_b:
    lea rdi, [rip + lit_esc_b]
    jmp .Lq_emit2
.Lq_t:
    lea rdi, [rip + lit_esc_t]
    jmp .Lq_emit2
.Lq_n:
    lea rdi, [rip + lit_esc_n]
    jmp .Lq_emit2
.Lq_f:
    lea rdi, [rip + lit_esc_f]
    jmp .Lq_emit2
.Lq_r:
    lea rdi, [rip + lit_esc_r]
.Lq_emit2:
    mov esi, 2
    call SYM(out_bytes)
    jmp .Lq_loop
.Lq_end:
    lea rdi, [rip + lit_quote]
    mov esi, 1
    call SYM(out_bytes)
    add rsp, 24
    pop r12
    pop rbx
    ret
END(out_quoted)

// void out_u64(uint64_t value)
// Appends unsigned decimal representation of value.
FN(out_u64)
    sub rsp, 40                     // 16-aligned; [rsp..rsp+31] is digit buffer
    lea r8, [rsp + 32]
    mov rcx, r8
    mov r9d, 10
    mov rax, rdi
.Lu64_loop:
    xor edx, edx
    div r9
    add dl, '0'
    dec rcx
    mov [rcx], dl
    test rax, rax
    jnz .Lu64_loop
    mov rdi, rcx
    mov rsi, r8
    sub rsi, rcx
    call SYM(out_bytes)
    add rsp, 40
    ret
END(out_u64)

// void out_i64(int64_t value)
// Appends signed decimal representation of value (handles INT64_MIN cleanly).
FN(out_i64)
    sub rsp, 40                     // 16-aligned; [rsp..rsp+31] is digit buffer
    lea r8, [rsp + 32]
    mov rcx, r8
    mov r9d, 10
    xor r10d, r10d
    mov rax, rdi
    test rax, rax
    jns .Li64_loop
    mov r10d, 1
    neg rax                         // INT64_MIN -> 0x8000000000000000 (unsigned 9223372036854775808)
.Li64_loop:
    xor edx, edx
    div r9
    add dl, '0'
    dec rcx
    mov [rcx], dl
    test rax, rax
    jnz .Li64_loop
    test r10d, r10d
    jz .Li64_emit
    dec rcx
    mov byte ptr [rcx], '-'
.Li64_emit:
    mov rdi, rcx
    mov rsi, r8
    sub rsi, rcx
    call SYM(out_bytes)
    add rsp, 40
    ret
END(out_i64)

// Local helper: parse 4 hex digits at rdi -> eax (0..0xffff), or -1 if invalid.
// Clobbers: eax, ecx, edx, r8d. Preserves r9..r15, rbx, rbp, rdi, rsi.
.Lhex4:
    xor eax, eax
    xor ecx, ecx
.Lhex4_loop:
    movzx edx, byte ptr [rdi + rcx]
    lea r8d, [rdx - '0']
    cmp r8d, 9
    jbe .Lhex4_ok
    or edx, 0x20
    lea r8d, [rdx - 'a']
    cmp r8d, 5
    ja .Lhex4_bad
    add r8d, 10
.Lhex4_ok:
    shl eax, 4
    or eax, r8d
    inc rcx
    cmp rcx, 4
    jb .Lhex4_loop
    ret
.Lhex4_bad:
    mov eax, -1
    ret

// int64_t json_unescape(const uint8_t *p, uint64_t n, STR *out)
// Decodes the inside of a JSON string (short escapes, \uXXXX, surrogate pairs).
// Returns 0 on success, NOT_MINE on malformed escape, control byte, unescaped quote, or lone surrogate.
FN(json_unescape)
    push rbp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                      // 16-aligned
    mov rbx, rdi                    // p
    mov r12, rsi                    // n
    mov r13, rdx                    // out
    call SYM(k_plain)
    cmp rax, r12
    jne .Lju_has_special
    mov [r13], rbx
    mov [r13 + 8], r12
    xor eax, eax
    jmp .Lju_ret
.Lju_has_special:
    mov r14, rax                    // idx of first special
    cmp byte ptr [rbx + r14], '\\'
    jne .Lju_bad
    mov rdi, r12
    call SYM(arena_alloc)
    mov r15, rax                    // buf start
    mov rbp, rax                    // dst cursor
    // Copy initial plain run [0..r14)
    test r14, r14
    jz .Lju_at_bs
    mov rdi, rbp
    mov rsi, rbx
    mov rcx, r14
    rep movsb
    mov rbp, rdi
    jmp .Lju_at_bs
.Lju_loop:
    cmp r14, r12
    jae .Lju_done
    lea rdi, [rbx + r14]
    mov rsi, r12
    sub rsi, r14
    call SYM(k_plain)
    test rax, rax
    jz .Lju_check_bs
    mov rdi, rbp
    lea rsi, [rbx + r14]
    mov rcx, rax
    add r14, rax
    rep movsb
    mov rbp, rdi
    cmp r14, r12
    jae .Lju_done
.Lju_check_bs:
    cmp byte ptr [rbx + r14], '\\'
    jne .Lju_bad
.Lju_at_bs:
    inc r14
    cmp r14, r12
    jae .Lju_bad
    movzx eax, byte ptr [rbx + r14]
    inc r14
    cmp eax, '"'
    je .Lju_put1
    cmp eax, '\\'
    je .Lju_put1
    cmp eax, '/'
    je .Lju_put1
    cmp eax, 'b'
    je .Lju_esc_b
    cmp eax, 'f'
    je .Lju_esc_f
    cmp eax, 'n'
    je .Lju_esc_n
    cmp eax, 'r'
    je .Lju_esc_r
    cmp eax, 't'
    je .Lju_esc_t
    cmp eax, 'u'
    je .Lju_esc_u
    jmp .Lju_bad
.Lju_esc_b:
    mov eax, 8
    jmp .Lju_put1
.Lju_esc_f:
    mov eax, 12
    jmp .Lju_put1
.Lju_esc_n:
    mov eax, 10
    jmp .Lju_put1
.Lju_esc_r:
    mov eax, 13
    jmp .Lju_put1
.Lju_esc_t:
    mov eax, 9
.Lju_put1:
    mov [rbp], al
    inc rbp
    jmp .Lju_loop
.Lju_esc_u:
    mov rax, r12
    sub rax, r14
    cmp rax, 4
    jb .Lju_bad
    lea rdi, [rbx + r14]
    call .Lhex4
    test eax, eax
    js .Lju_bad
    add r14, 4
    lea ecx, [eax - 0xD800]
    cmp ecx, 0x800
    jb .Lju_surrogate
    // BMP code point in eax
    cmp eax, 0x80
    jb .Lju_utf8_1
    cmp eax, 0x800
    jb .Lju_utf8_2
    // 3-byte UTF-8
    mov ecx, eax
    shr ecx, 12
    or ecx, 0xE0
    mov [rbp], cl
    mov ecx, eax
    shr ecx, 6
    and ecx, 0x3F
    or ecx, 0x80
    mov [rbp + 1], cl
    and eax, 0x3F
    or eax, 0x80
    mov [rbp + 2], al
    add rbp, 3
    jmp .Lju_loop
.Lju_utf8_1:
    mov [rbp], al
    inc rbp
    jmp .Lju_loop
.Lju_utf8_2:
    mov ecx, eax
    shr ecx, 6
    or ecx, 0xC0
    mov [rbp], cl
    and eax, 0x3F
    or eax, 0x80
    mov [rbp + 1], al
    add rbp, 2
    jmp .Lju_loop
.Lju_surrogate:
    cmp ecx, 0x400
    jae .Lju_bad
    mov r9d, ecx                    // high - 0xD800 (preserved across .Lhex4)
    mov rax, r12
    sub rax, r14
    cmp rax, 6
    jb .Lju_bad
    cmp byte ptr [rbx + r14], '\\'
    jne .Lju_bad
    cmp byte ptr [rbx + r14 + 1], 'u'
    jne .Lju_bad
    lea rdi, [rbx + r14 + 2]
    call .Lhex4
    test eax, eax
    js .Lju_bad
    lea ecx, [eax - 0xDC00]
    cmp ecx, 0x400
    jae .Lju_bad
    add r14, 6
    // cp = 0x10000 + (high_off << 10) + low_off
    shl r9d, 10
    lea eax, [r9d + ecx + 0x10000]
    // 4-byte UTF-8
    mov ecx, eax
    shr ecx, 18
    or ecx, 0xF0
    mov [rbp], cl
    mov ecx, eax
    shr ecx, 12
    and ecx, 0x3F
    or ecx, 0x80
    mov [rbp + 1], cl
    mov ecx, eax
    shr ecx, 6
    and ecx, 0x3F
    or ecx, 0x80
    mov [rbp + 2], cl
    and eax, 0x3F
    or eax, 0x80
    mov [rbp + 3], al
    add rbp, 4
    jmp .Lju_loop
.Lju_done:
    sub rbp, r15
    mov [r13], r15
    mov [r13 + 8], rbp
    xor eax, eax
    jmp .Lju_ret
.Lju_bad:
    mov rax, NOT_MINE
.Lju_ret:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
END(json_unescape)

// Local helper: skip Unicode whitespace as defined in specs/Text.antt `white_at`.
// In/Out: rdi = ptr, rsi = rem. Clobbers: eax, ecx, edx.
.Lskip_ws:
    test rsi, rsi
    jz .Lws_done
    movzx eax, byte ptr [rdi]
    cmp eax, 32
    je .Lws_1
    lea ecx, [eax - 9]
    cmp ecx, 4                      // 9..13
    jbe .Lws_1
    cmp eax, 194                    // 0xC2
    je .Lws_c2
    cmp eax, 225                    // 0xE1
    je .Lws_e1
    cmp eax, 226                    // 0xE2
    je .Lws_e2
    cmp eax, 227                    // 0xE3
    je .Lws_e3
    ret
.Lws_1:
    inc rdi
    dec rsi
    jmp .Lskip_ws
.Lws_c2:
    cmp rsi, 2
    jb .Lws_done
    movzx ecx, byte ptr [rdi + 1]
    cmp ecx, 133                    // 0x85
    je .Lws_2
    cmp ecx, 160                    // 0xA0
    jne .Lws_done
.Lws_2:
    add rdi, 2
    sub rsi, 2
    jmp .Lskip_ws
.Lws_e1:
    cmp rsi, 3
    jb .Lws_done
    cmp byte ptr [rdi + 1], 154     // 0x9A
    jne .Lws_done
    cmp byte ptr [rdi + 2], 128     // 0x80
    jne .Lws_done
    jmp .Lws_3
.Lws_e2:
    cmp rsi, 3
    jb .Lws_done
    movzx ecx, byte ptr [rdi + 1]
    movzx edx, byte ptr [rdi + 2]
    cmp ecx, 128                    // 0x80
    je .Lws_e2_80
    cmp ecx, 129                    // 0x81
    jne .Lws_done
    cmp edx, 159                    // 0x9F
    jne .Lws_done
    jmp .Lws_3
.Lws_e2_80:
    lea ecx, [edx - 128]            // 128..138
    cmp ecx, 10
    jbe .Lws_3
    lea ecx, [edx - 168]            // 168..169
    cmp ecx, 1
    jbe .Lws_3
    cmp edx, 175                    // 175
    jne .Lws_done
    jmp .Lws_3
.Lws_e3:
    cmp rsi, 3
    jb .Lws_done
    cmp byte ptr [rdi + 1], 128
    jne .Lws_done
    cmp byte ptr [rdi + 2], 128
    jne .Lws_done
.Lws_3:
    add rdi, 3
    sub rsi, 3
    jmp .Lskip_ws
.Lws_done:
    ret

// Local helper: parse consecutive ASCII digits at (rdi, rsi); eax = value of first 2, ecx = total count.
// Clobbers: eax, ecx, edx.
.Lread_u2:
    xor eax, eax
    xor ecx, ecx
.Lru2_loop:
    test rsi, rsi
    jz .Lru2_done
    movzx edx, byte ptr [rdi]
    sub edx, '0'
    cmp edx, 9
    ja .Lru2_done
    inc rdi
    dec rsi
    inc ecx
    cmp ecx, 2
    ja .Lru2_loop
    imul eax, eax, 10
    add eax, edx
    jmp .Lru2_loop
.Lru2_done:
    ret

// int64_t date_read(const uint8_t *p, uint64_t n, DATE *out)
// Parses chrono::DateTime<Utc>::from_str dates as defined in specs/Dates.antt `date`.
// Writes sec (since 1970-01-01T00:00:00Z), ns (1e9 + frac for leap second :60), zero=0.
// Returns 0 on success, NOT_MINE on invalid input.
FN(date_read)
    push rbp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                      // [rsp] holds frac_nanos
    mov r12, rdx                    // DATE *out
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    movzx r13d, byte ptr [rdi]      // first byte (sign if '+'/'-')
    cmp r13d, '+'
    je .Ldr_signed
    cmp r13d, '-'
    jne .Ldr_year_digits
.Ldr_signed:
    inc rdi
    dec rsi
.Ldr_year_digits:
    xor eax, eax                    // year value (clamped at 10000)
    xor ecx, ecx                    // digit count
.Ldr_yloop:
    test rsi, rsi
    jz .Ldr_yend
    movzx edx, byte ptr [rdi]
    sub edx, '0'
    cmp edx, 9
    ja .Ldr_yend
    inc rdi
    dec rsi
    inc rcx
    cmp rax, 9999
    ja .Ldr_yloop
    imul rax, rax, 10
    add rax, rdx
    cmp rax, 9999
    jbe .Ldr_yloop
    mov eax, 10000
    jmp .Ldr_yloop
.Ldr_yend:
    test rcx, rcx
    jz .Ldr_bad
    cmp r13d, '+'
    je .Ldr_y_plus
    cmp r13d, '-'
    je .Ldr_y_minus
    cmp rcx, 4
    ja .Ldr_bad
    cmp rax, 9999
    ja .Ldr_bad
    jmp .Ldr_y_ok
.Ldr_y_plus:
    cmp rax, 9999
    ja .Ldr_bad
    jmp .Ldr_y_ok
.Ldr_y_minus:
    test rax, rax
    jnz .Ldr_bad
.Ldr_y_ok:
    mov r13d, eax                   // r13d = year (0..9999)
    // Expect '-' (chrono allows whitespace before and after '-')
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    cmp byte ptr [rdi], '-'
    jne .Ldr_bad
    inc rdi
    dec rsi
    call .Lskip_ws
    // Month: 1..2 digits, 1..12
    call .Lread_u2
    cmp ecx, 1
    jb .Ldr_bad
    cmp ecx, 2
    ja .Ldr_bad
    cmp eax, 1
    jb .Ldr_bad
    cmp eax, 12
    ja .Ldr_bad
    mov r14d, eax                   // r14d = month (1..12)
    // Expect '-'
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    cmp byte ptr [rdi], '-'
    jne .Ldr_bad
    inc rdi
    dec rsi
    call .Lskip_ws
    // Day: 1..2 digits, 1..days_in(year, month)
    call .Lread_u2
    cmp ecx, 1
    jb .Ldr_bad
    cmp ecx, 2
    ja .Ldr_bad
    cmp eax, 1
    jb .Ldr_bad
    mov r15d, eax                   // r15d = day
    lea rdx, [rip + month_days]
    movzx r8d, byte ptr [rdx + r14]
    cmp r14d, 2
    jne .Ldr_chk_day
    test r13d, 3
    jnz .Ldr_chk_day
    mov eax, r13d
    xor edx, edx
    mov ecx, 100
    div ecx
    test edx, edx
    jnz .Ldr_leap
    test eax, 3
    jnz .Ldr_chk_day
.Ldr_leap:
    mov r8d, 29
.Ldr_chk_day:
    cmp r15d, r8d
    ja .Ldr_bad
    // Separator: 'T', 't', or ' '
    test rsi, rsi
    jz .Ldr_bad
    movzx eax, byte ptr [rdi]
    cmp eax, 'T'
    je .Ldr_sep_ok
    cmp eax, 't'
    je .Ldr_sep_ok
    cmp eax, ' '
    jne .Ldr_bad
.Ldr_sep_ok:
    inc rdi
    dec rsi
    call .Lskip_ws
    // Hour: 1..2 digits, 0..23
    call .Lread_u2
    cmp ecx, 1
    jb .Ldr_bad
    cmp ecx, 2
    ja .Ldr_bad
    cmp eax, 23
    ja .Ldr_bad
    mov ebx, eax                    // hour
    // Expect ':' (chrono allows whitespace before and after ':')
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    cmp byte ptr [rdi], ':'
    jne .Ldr_bad
    inc rdi
    dec rsi
    call .Lskip_ws
    // Minute: 1..2 digits, 0..59
    call .Lread_u2
    cmp ecx, 1
    jb .Ldr_bad
    cmp ecx, 2
    ja .Ldr_bad
    cmp eax, 59
    ja .Ldr_bad
    imul ebx, ebx, 60
    add ebx, eax                    // ebx = local_minutes (0..1439)
    // Expect ':'
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    cmp byte ptr [rdi], ':'
    jne .Ldr_bad
    inc rdi
    dec rsi
    call .Lskip_ws
    // Second: 1..2 digits, 0..60
    call .Lread_u2
    cmp ecx, 1
    jb .Ldr_bad
    cmp ecx, 2
    ja .Ldr_bad
    cmp eax, 60
    ja .Ldr_bad
    mov ebp, eax                    // ebp = second (0..60)
    // Optional fractional seconds: '.' followed by at least one digit
    xor r8d, r8d                    // frac_nanos
    cmp rsi, 2
    jb .Ldr_zone
    cmp byte ptr [rdi], '.'
    jne .Ldr_zone
    movzx eax, byte ptr [rdi + 1]
    sub eax, '0'
    cmp eax, 9
    ja .Ldr_zone
    inc rdi
    dec rsi
    mov r9d, 100000000
    mov r10d, 10
.Ldr_frac_loop:
    test rsi, rsi
    jz .Ldr_zone
    movzx ecx, byte ptr [rdi]
    sub ecx, '0'
    cmp ecx, 9
    ja .Ldr_zone
    inc rdi
    dec rsi
    mov rax, rcx
    imul rax, r9
    add r8, rax
    mov rax, r9
    xor edx, edx
    div r10
    mov r9, rax
    jmp .Ldr_frac_loop
.Ldr_zone:
    mov [rsp], r8                   // save frac_nanos
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    movzx eax, byte ptr [rdi]
    mov ecx, eax
    or ecx, 0x20
    cmp ecx, 'z'
    jne .Ldr_chk_utc
    inc rdi
    dec rsi
    call .Lskip_ws
    test rsi, rsi
    jnz .Ldr_bad
    add ebx, 1440
    jmp .Ldr_compute
.Ldr_chk_utc:
    cmp rsi, 3
    jb .Ldr_chk_off
    cmp ecx, 'u'
    jne .Ldr_chk_off
    movzx edx, byte ptr [rdi + 1]
    or edx, 0x20
    cmp edx, 't'
    jne .Ldr_chk_off
    movzx edx, byte ptr [rdi + 2]
    or edx, 0x20
    cmp edx, 'c'
    jne .Ldr_chk_off
    add rdi, 3
    sub rsi, 3
    call .Lskip_ws
    test rsi, rsi
    jnz .Ldr_bad
    add ebx, 1440
    jmp .Ldr_compute
.Ldr_chk_off:
    xor r11d, r11d                  // is_plus
    cmp eax, '+'
    je .Ldr_off_plus
    cmp eax, '-'
    je .Ldr_off_minus
    cmp rsi, 3
    jb .Ldr_bad
    cmp eax, 0xE2
    jne .Ldr_bad
    cmp byte ptr [rdi + 1], 0x88
    jne .Ldr_bad
    cmp byte ptr [rdi + 2], 0x92
    jne .Ldr_bad
    add rdi, 3
    sub rsi, 3
    jmp .Ldr_off_hm
.Ldr_off_plus:
    mov r11d, 1
.Ldr_off_minus:
    inc rdi
    dec rsi
.Ldr_off_hm:
    cmp rsi, 2
    jb .Ldr_bad
    movzx eax, byte ptr [rdi]
    movzx edx, byte ptr [rdi + 1]
    sub eax, '0'
    sub edx, '0'
    cmp eax, 9
    ja .Ldr_bad
    cmp edx, 9
    ja .Ldr_bad
    imul r8d, eax, 10
    add r8d, edx                    // oh
    cmp r8d, 23
    ja .Ldr_bad
    add rdi, 2
    sub rsi, 2
    // Optional colons and Unicode whitespace between offset hours and minutes (dates.rt skip_gap)
.Ldr_off_gap:
    call .Lskip_ws
    test rsi, rsi
    jz .Ldr_bad
    cmp byte ptr [rdi], ':'
    jne .Ldr_off_min
    inc rdi
    dec rsi
    jmp .Ldr_off_gap
.Ldr_off_min:
    cmp rsi, 2
    jb .Ldr_bad
    movzx eax, byte ptr [rdi]
    movzx edx, byte ptr [rdi + 1]
    sub eax, '0'
    sub edx, '0'
    cmp eax, 9
    ja .Ldr_bad
    cmp edx, 9
    ja .Ldr_bad
    imul r9d, eax, 10
    add r9d, edx                    // om
    cmp r9d, 59
    ja .Ldr_bad
    add rdi, 2
    sub rsi, 2
    call .Lskip_ws
    test rsi, rsi
    jnz .Ldr_bad
    imul r8d, r8d, 60
    add r8d, r9d                    // off = oh * 60 + om
    add ebx, 1440
    test r11d, r11d
    jz .Ldr_off_add
    sub ebx, r8d                    // '+' -> 1440 + local - off
    jmp .Ldr_compute
.Ldr_off_add:
    add ebx, r8d                    // '-' -> 1440 + local + off
.Ldr_compute:
    // shift = ebx / 1440 (0, 1, or 2)
    mov eax, ebx
    xor edx, edx
    mov ecx, 1440
    div ecx
    test eax, eax
    jnz .Ldr_chk_hi
    test r13d, r13d
    jnz .Ldr_in_range
    cmp r14d, 1
    jne .Ldr_in_range
    cmp r15d, 1
    je .Ldr_bad
    jmp .Ldr_in_range
.Ldr_chk_hi:
    cmp eax, 2
    jne .Ldr_in_range
    cmp r13d, 9999
    jne .Ldr_in_range
    cmp r14d, 12
    jne .Ldr_in_range
    cmp r15d, 31
    je .Ldr_bad
.Ldr_in_range:
    // days_to(y, m, d)
    mov ecx, r13d
    mov r8d, r14d
    cmp r14d, 3
    jb .Ldr_m_lt3
    add rcx, 400
    sub r8, 3
    jmp .Ldr_days
.Ldr_m_lt3:
    add rcx, 399
    add r8, 9
.Ldr_days:
    imul r9, rcx, 365
    mov rax, rcx
    shr rax, 2
    add r9, rax
    mov rax, rcx
    xor edx, edx
    mov r10d, 100
    div r10
    sub r9, rax
    shr rax, 2
    add r9, rax
    imul r8, r8, 153
    add r8, 2
    mov rax, r8
    xor edx, edx
    mov r10d, 5
    div r10
    add r9, rax
    lea rax, [r15 - 1]
    add r9, rax                     // days_to(y, m, d)
    dec r9                          // days - 1
    imul r9, r9, 86400
    mov eax, ebx
    imul rax, rax, 60
    add r9, rax
    mov r8, [rsp]                   // frac_nanos
    cmp ebp, 60
    jne .Ldr_no_leap_sec
    add r9, 59
    add r8, 1000000000
    jmp .Ldr_store
.Ldr_no_leap_sec:
    mov eax, ebp
    add r9, rax
.Ldr_store:
    sub r9, [rip + sec_to_1970]
    mov [r12], r9                   // out->sec
    mov [r12 + 8], r8d              // out->ns
    mov dword ptr [r12 + 12], 0     // out->zero = 0
    xor eax, eax
    jmp .Ldr_ret
.Ldr_bad:
    mov rax, NOT_MINE
.Ldr_ret:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
END(date_read)

// Local helpers: write 3 or 2 decimal digits of eax to [rdi], advancing rdi.
// Clobbers: eax, ecx, edx. Preserves all other registers.
.Lput3:
    xor edx, edx
    mov ecx, 100
    div ecx
    add al, '0'
    mov [rdi], al
    inc rdi
    mov eax, edx
.Lput2:
    xor edx, edx
    mov ecx, 10
    div ecx
    add al, '0'
    add dl, '0'
    mov [rdi], al
    mov [rdi + 1], dl
    add rdi, 2
    ret

// void out_date(const DATE *date)
// Appends RFC 3339 UTC timestamp without quotes as specs/Dates.antt `shown`.
FN(out_date)
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48                     // 16-aligned; [rsp..rsp+31] is output buffer (max 30 bytes)
    mov rax, [rdi]                  // sec
    mov ebx, [rdi + 8]              // ns
    add rax, [rip + sec_to_1970]    // t = seconds since 1 March -400
    xor edx, edx
    mov ecx, 86400
    div rcx                         // rax = days, rdx = tod
    mov r15, rdx                    // save tod
    // Civil date from days (Hinnant)
    xor edx, edx
    mov ecx, 146097
    div rcx                         // rax = era, rdx = doe
    mov r8, rax                     // era
    mov r9, rdx                     // doe
    mov rax, r9
    xor edx, edx
    mov ecx, 1460
    div rcx
    mov r10, rax                    // doe / 1460
    mov rax, r9
    xor edx, edx
    mov ecx, 36524
    div rcx
    mov r11, rax                    // doe / 36524
    xor ecx, ecx
    cmp r9, 146096
    sete cl                         // doe / 146096
    mov rax, r9
    sub rax, r10
    add rax, r11
    sub rax, rcx
    xor edx, edx
    mov ecx, 365
    div rcx
    mov r10, rax                    // yoe
    imul r12, r8, 400
    add r12, r10                    // y = march_year
    imul r8, r10, 365
    mov rax, r10
    shr rax, 2
    add r8, rax
    mov rax, r10
    xor edx, edx
    mov ecx, 100
    div rcx
    sub r8, rax
    mov r11, r9
    sub r11, r8                     // doy
    lea rax, [r11 + 4*r11 + 2]
    xor edx, edx
    mov ecx, 153
    div rcx
    mov r8, rax                     // mp
    imul rax, r8, 153
    add rax, 2
    xor edx, edx
    mov ecx, 5
    div rcx
    mov r14, r11
    sub r14, rax
    inc r14                         // day
    cmp r8, 10
    jb .Lod_m_ge3
    lea r13, [r8 - 9]               // month = 1 or 2
    sub r12, 399                    // year
    jmp .Lod_tod
.Lod_m_ge3:
    lea r13, [r8 + 3]               // month = 3..12
    sub r12, 400                    // year
.Lod_tod:
    mov rax, r15
    xor edx, edx
    mov ecx, 3600
    div rcx
    mov r8, rax                     // hour
    mov rax, rdx
    xor edx, edx
    mov ecx, 60
    div rcx
    mov r9, rax                     // minute
    mov r10, rdx                    // second
    cmp ebx, 1000000000
    jb .Lod_fmt
    sub ebx, 1000000000
    inc r10d                        // leap second :60
.Lod_fmt:
    mov rdi, rsp
    // YYYY
    mov eax, r12d
    xor edx, edx
    mov ecx, 100
    div ecx
    mov r12d, edx                   // year % 100
    call .Lput2                     // year / 100
    mov eax, r12d
    call .Lput2
    mov byte ptr [rdi], '-'
    inc rdi
    mov eax, r13d                   // month
    call .Lput2
    mov byte ptr [rdi], '-'
    inc rdi
    mov eax, r14d                   // day
    call .Lput2
    mov byte ptr [rdi], 'T'
    inc rdi
    mov eax, r8d                    // hour
    call .Lput2
    mov byte ptr [rdi], ':'
    inc rdi
    mov eax, r9d                    // minute
    call .Lput2
    mov byte ptr [rdi], ':'
    inc rdi
    mov eax, r10d                   // second
    call .Lput2
    // Fractional seconds: 0, 3, 6, or 9 digits
    test ebx, ebx
    jz .Lod_z
    mov byte ptr [rdi], '.'
    inc rdi
    mov eax, ebx
    xor edx, edx
    mov ecx, 1000000
    div ecx
    mov ebx, edx                    // rem_us_ns
    call .Lput3                     // ms
    test ebx, ebx
    jz .Lod_z
    mov eax, ebx
    xor edx, edx
    mov ecx, 1000
    div ecx
    mov ebx, edx                    // ns_rem
    call .Lput3                     // us
    test ebx, ebx
    jz .Lod_z
    mov eax, ebx
    call .Lput3                     // ns
.Lod_z:
    mov byte ptr [rdi], 'Z'
    inc rdi
    mov rsi, rdi
    mov rdi, rsp
    sub rsi, rdi
    call SYM(out_bytes)
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
END(out_date)

NOTE_STACK
