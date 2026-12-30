// rt_win.S (x86-64 Windows): the start, Win32 kernel32 calls, memory and output.
// Keeps our internal SysV-like C ABI (args in rdi, rsi, rdx, rcx, r8, r9; return in rax; callee-saved rbx, rbp, r12-r15)
// and translates to the Windows x64 ABI (args in rcx, rdx, r8, r9 + 32B shadow space + 16B-aligned rsp; rdi/rsi preserved by Win32)
// exclusively at the kernel32 boundary. Names of files are UTF-8 inside and UTF-16 for Windows.
// Functions not yet implemented on Windows return -E_NOSYS (never pretend).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

// Windows constants
#define WIN_MEM_COMMIT               0x00001000
#define WIN_MEM_RESERVE              0x00002000
#define WIN_MEM_RELEASE              0x00008000
#define WIN_PAGE_READONLY            0x00000002
#define WIN_PAGE_READWRITE           0x00000004
#define WIN_FILE_MAP_READ            0x00000004

#define WIN_STD_INPUT_HANDLE         (-10)
#define WIN_STD_OUTPUT_HANDLE        (-11)
#define WIN_STD_ERROR_HANDLE         (-12)

#define WIN_GENERIC_READ             0x80000000
#define WIN_GENERIC_WRITE            0x40000000
#define WIN_FILE_APPEND_DATA         0x00000004
#define WIN_FILE_READ_ATTRIBUTES     0x00000080
#define WIN_FILE_WRITE_ATTRIBUTES    0x00000100
#define WIN_SYNCHRONIZE              0x00100000
#define WIN_FILE_SHARE_ALL           0x00000007

#define WIN_MOVEFILE_REPLACE_EXIST   0x00000001
#define WIN_BCRYPT_SYS_RNG           0x00000002

#define WIN_CREATE_NEW               1
#define WIN_CREATE_ALWAYS            2
#define WIN_OPEN_EXISTING            3
#define WIN_OPEN_ALWAYS              4
#define WIN_TRUNCATE_EXISTING        5

#define WIN_FILE_ATTRIBUTE_READONLY  0x00000001
#define WIN_FILE_ATTRIBUTE_DIRECTORY 0x00000010
#define WIN_FILE_ATTRIBUTE_NORMAL    0x00000080
#define WIN_FILE_ATTRIBUTE_REPARSE   0x00000400
#define WIN_FLAG_OPEN_REPARSE_POINT  0x00200000
#define WIN_FLAG_BACKUP_SEMANTICS    0x02000000

#define WIN_LOCKFILE_FAIL_IMMED      0x00000001
#define WIN_LOCKFILE_EXCLUSIVE       0x00000002

#define WIN_CP_UTF8                  65001
#define WIN_COMMIT_STEP              0x00100000   // 1 MiB demand-commit increment

// FD table slot (64 bytes, 256 slots in .bss$z1 outside rt_state snapshot)
#define FD_CAP          256
#define FD_HANDLE       0
#define FD_HFIND        8
#define FD_PATH         16
#define FD_FLAGS        24
#define FD_FDATA        32
#define FD_SIZE         64

#define FDF_USED        1
#define FDF_DIR         2
#define FDF_FIND_EOF    4
#define FDF_FIND_CUR    8
#define FDF_APPEND      16
#define FDF_NOFOLLOW    32
#define FDF_PIPE        64

#define PROC_CAP        32
#define PROC_PID        0
#define PROC_HANDLE     8
#define PROC_SIZE       16

#define WIN_FILE_TYPE_DISK      1
#define WIN_FILE_TYPE_CHAR      2
#define WIN_FILE_TYPE_PIPE      3
#define WIN_STARTF_USESTDHANDLES 0x00000100
#define WIN_CREATE_UNICODE_ENV  0x00000400
#define WIN_EXT_STARTUPINFO     0x00080000
#define WIN_PROC_ATTR_HLIST     0x00020002
#define WIN_DUP_SAME_ACCESS     2
#define WIN_WAIT_TIMEOUT        0x102

// POSIX mode bits for STAT_MODE_OFF (Linux x86-64 stat offsets from sysdef.h)
#define S_IFREG_RW      0x8180      // 0100600
#define S_IFREG_RO      0x8100      // 0100400
#define S_IFDIR_RWX     0x41C0      // 0040700
#define S_IFLNK_ALL     0xA1FF      // 0120777
#define S_IFCHR_RW      0x2180      // 0020600
#define S_IFIFO_RW      0x1180      // 0010600
#define WIN_UID_VAL     1000

// ---- Grouped BSS for rt_state: all BSS_SYMs + a2x_home live between __br_bss_start and __br_bss_end ----
.section .bss$a,"bw"
__br_bss_start:

.section .bss$m,"bw"
.globl g_ctx
.p2align 6
g_ctx: .zero CTX_SIZE
.globl rt_changed
.p2align 3
rt_changed: .zero 8
.globl rt_files
.p2align 3
rt_files: .zero 8
.globl a2x_home
.p2align 4
a2x_home: .zero 832

.section .bss$z,"bw"
__br_bss_end:

// ---- Runtime-private state (OUTSIDE rt_state so held.S he_anew never clobbers Win32 handles/commits) ----
.section .bss$z1,"bw"
.p2align 4
rtw_arena_commit: .zero 8
rtw_out_commit:   .zero 8
.p2align 6
rtw_fds:          .zero (FD_CAP * FD_SIZE)
.p2align 4
rtw_procs:        .zero (PROC_CAP * PROC_SIZE)
.p2align 4
rtw_codes:        .zero (4 * 64)    // the system's last number for each errno

.macro CHANGES
    lea rax, [rip + SYM(rt_changed)]
    mov [rax], rax
.endm

TEXT

// ============================================================================
// Entry point & process exit
// ============================================================================

// Windows PE console entry point: called with Win64 ABI (rsp % 16 == 8)
FN(mainCRTStartup)
    sub rsp, 40                     // 16-aligned + 32B shadow space
    call SYM(rt_init)
    call SYM(br_main)
    mov rdi, rax
    call SYM(sys_exit)
    ud2
END(mainCRTStartup)

FN(sys_exit)
    and rsp, -16
    sub rsp, 32
    mov ecx, edi
    call qword ptr [rip + __imp_ExitProcess]
    ud2
END(sys_exit)

// ============================================================================
// Win32 error mapping & FILETIME conversion
// ============================================================================

// rtw_err_from_win32(edi = DWORD err) -> rax = -errno. It keeps the number for sys_error_text, and changes no other register
rtw_err_from_win32:
    call rtw_errno_of
    push rcx
    lea rcx, [rip + rtw_codes]
    neg rax
    mov [rcx + 4*rax], edi
    neg rax
    pop rcx
    ret

rtw_errno_of:
    cmp edi, 2                      // ERROR_FILE_NOT_FOUND
    je .Le_noent
    cmp edi, 3                      // ERROR_PATH_NOT_FOUND
    je .Le_noent
    cmp edi, 15                     // ERROR_INVALID_DRIVE
    je .Le_noent
    cmp edi, 5                      // ERROR_ACCESS_DENIED
    je .Le_acces
    cmp edi, 32                     // ERROR_SHARING_VIOLATION
    je .Le_acces
    cmp edi, 33                     // ERROR_LOCK_VIOLATION
    je .Le_wouldblock
    cmp edi, 80                     // ERROR_FILE_EXISTS
    je .Le_exist
    cmp edi, 183                    // ERROR_ALREADY_EXISTS
    je .Le_exist
    cmp edi, 267                    // ERROR_DIRECTORY
    je .Le_notdir
    cmp edi, 87                     // ERROR_INVALID_PARAMETER
    je .Le_inval
    cmp edi, 123                    // ERROR_INVALID_NAME
    je .Le_noent
    cmp edi, 6                      // ERROR_INVALID_HANDLE
    je .Le_badf
    cmp edi, 4                      // ERROR_TOO_MANY_OPEN_FILES
    je .Le_mfile
    cmp edi, 8                      // ERROR_NOT_ENOUGH_MEMORY
    je .Le_nomem
    cmp edi, 14                     // ERROR_OUTOFMEMORY
    je .Le_nomem
    cmp edi, 19                     // ERROR_WRITE_PROTECT
    je .Le_rofs
    cmp edi, 109                    // ERROR_BROKEN_PIPE
    je .Le_pipe
    cmp edi, 232                    // ERROR_NO_DATA: the pipe is being closed
    je .Le_pipe
    cmp edi, 112                    // ERROR_DISK_FULL
    je .Le_nospc
    cmp edi, 206                    // ERROR_FILENAME_EXCED_RANGE
    je .Le_nametoolong
    cmp edi, 1920                   // ERROR_CANT_ACCESS_FILE
    je .Le_loop
    cmp edi, 1921                   // ERROR_CANT_RESOLVE_FILENAME
    je .Le_loop
    mov rax, -5                     // -EIO
    ret
.Le_noent:
    mov rax, -E_NOENT
    ret
.Le_acces:
    mov rax, -E_ACCES
    ret
.Le_wouldblock:
    mov rax, -E_WOULDBLOCK
    ret
.Le_exist:
    mov rax, -E_EXIST
    ret
.Le_notdir:
    mov rax, -E_NOTDIR
    ret
.Le_inval:
    mov rax, -E_INVAL
    ret
.Le_badf:
    mov rax, -9
    ret
.Le_mfile:
    mov rax, -24
    ret
.Le_nomem:
    mov rax, -12
    ret
.Le_rofs:
    mov rax, -30
    ret
.Le_pipe:
    mov rax, -32
    ret
.Le_nospc:
    mov rax, -28
    ret
.Le_nametoolong:
    mov rax, -36
    ret
.Le_loop:
    mov rax, -40
    ret

// rtw_last_errno() -> rax = -errno
rtw_last_errno:
    sub rsp, 40
    call qword ptr [rip + __imp_GetLastError]
    mov edi, eax
    add rsp, 40
    jmp rtw_err_from_win32

// uint64_t sys_error_text(int64_t error, STR *out): the words that the system has for its last error that became this errno, as Rust's
// io::Error shows them, and its number. 0 without words
FN(sys_error_text)
    push rbx
    push r12
    sub rsp, 4168                   // 32 for the call, 24 for its arguments, 16 more, and 2,048 letters. 16-aligned
    mov r12, rsi
    cmp rdi, 63
    ja 8f
    lea rax, [rip + rtw_codes]
    mov ebx, [rax + 4*rdi]
    test ebx, ebx
    jnz 1f
    mov ebx, 2                      // no call has failed with it: the usual one
    cmp edi, E_NOENT
    je 1f
    mov ebx, 5
    cmp edi, E_ACCES
    je 1f
    cmp edi, 21                     // a folder isn't opened there
    je 1f
    mov ebx, 183
    cmp edi, E_EXIST
    je 1f
    mov ebx, 3
    cmp edi, E_NOTDIR
    je 1f
    mov ebx, 87
    cmp edi, E_INVAL
    jne 8f
1:  mov ecx, 0x1200                 // FROM_SYSTEM | IGNORE_INSERTS
    xor edx, edx
    mov r8d, ebx
    xor r9d, r9d
    lea rax, [rsp + 72]
    mov [rsp + 32], rax
    mov qword ptr [rsp + 40], 2048
    mov qword ptr [rsp + 48], 0
    call qword ptr [rip + __imp_FormatMessageW]
    mov esi, eax
2:  test rsi, rsi                   // without the line's end
    jz 8f
    cmp word ptr [rsp + 70 + 2*rsi], 32
    ja 3f
    dec rsi
    jmp 2b
3:  lea rdi, [rsp + 72]
    call rtw_utf16_to_utf8_arena
    mov [r12], rax
    mov [r12 + 8], rdx
    mov eax, ebx
    jmp 9f
8:  xor eax, eax
9:  add rsp, 4168
    pop r12
    pop rbx
    ret
END(sys_error_text)

// rtw_filetime_to_unix(rdi = u64 ft, rsi = u64 out[2]) (leaf)
rtw_filetime_to_unix:
    movabs rax, 116444736000000000  // 100-ns ticks from 1601-01-01 to 1970-01-01
    cmp rdi, rax
    jb 1f
    sub rdi, rax
    mov rax, rdi
    xor edx, edx
    mov rcx, 10000000
    div rcx
    mov [rsi], rax
    imul rdx, rdx, 100
    mov [rsi + 8], rdx
    ret
1:  mov qword ptr [rsi], 0
    mov qword ptr [rsi + 8], 0
    ret

// ============================================================================
// UTF-8 <-> UTF-16 helpers
// ============================================================================

// rtw_utf8_to_wpath(rdi = const char *utf8, rsi = uint16_t *wbuf, rdx = uint64_t wcap) -> rax = wchar_cnt_incl_nul or -errno
// Converts NUL-terminated UTF-8 path to NUL-terminated UTF-16 and normalizes '/' to '\'.
rtw_utf8_to_wpath:
    push rbx
    push r12
    sub rsp, 56                     // 2 pushes (16) + 56 + 8 ret = 80 (16-aligned!)
    test rdi, rdi
    jz 8f
    cmp byte ptr [rdi], 0
    je 8f
    mov rbx, rsi                    // wbuf
    mov r12, rdx                    // wcap
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    mov r8, rdi                     // lpMultiByteStr
    mov r9d, -1                     // NUL-terminated
    mov [rsp + 32], rbx             // lpWideCharStr
    mov [rsp + 40], r12d            // cchWideChar
    call qword ptr [rip + __imp_MultiByteToWideChar]
    test eax, eax
    jz 9f
    // Replace '/' (0x002F) with '\' (0x005C)
    mov ecx, eax
    xor edx, edx
1:  cmp edx, ecx
    jae 2f
    cmp word ptr [rbx + 2*rdx], 0x002F
    jne 15f
    mov word ptr [rbx + 2*rdx], 0x005C
15: inc edx
    jmp 1b
2:  // Normalize bare drive root "X:" -> "X:\\" so CreateFileW opens the drive root, not drive-relative cwd
    cmp ecx, 3
    jne 3f
    cmp word ptr [rbx + 2], 0x003A  // ':'
    jne 3f
    cmp r12, 4
    jb 3f
    mov word ptr [rbx + 4], 0x005C  // '\'
    mov word ptr [rbx + 6], 0
    mov ecx, 4
3:  mov eax, ecx
    jmp 10f
8:  mov rax, -E_NOENT
    jmp 10f
9:  call rtw_last_errno
10: add rsp, 56
    pop r12
    pop rbx
    ret

// rtw_utf16_to_utf8_arena(rdi = const uint16_t *wstr, rsi = int64_t wlen_or_neg1) -> rax = char*, rdx = byte_len (without NUL)
rtw_utf16_to_utf8_arena:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 72                     // 4 pushes (32) + 72 + 8 ret = 112 (16-aligned!)
    mov r12, rdi                    // wstr
    mov r13, rsi                    // wlen
    test r13, r13
    jz 5f
    // Query required UTF-8 byte count
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    mov r8, r12
    mov r9d, r13d
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call qword ptr [rip + __imp_WideCharToMultiByte]
    mov ebx, eax                    // required bytes (includes NUL if wlen == -1)
    test ebx, ebx
    jz 5f
    lea rdi, [rbx + 2]
    call SYM(arena_alloc)
    mov r14, rax                    // dst buf (zeroed -> NUL-terminated)
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    mov r8, r12
    mov r9d, r13d
    mov [rsp + 32], r14
    mov [rsp + 40], ebx
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call qword ptr [rip + __imp_WideCharToMultiByte]
    mov edx, eax
    cmp r13, -1
    jne 4f
    test rdx, rdx
    jz 4f
    dec rdx                         // exclude NUL
4:  mov byte ptr [r14 + rdx], 0
    mov rax, r14
    jmp 9f
5:  mov edi, 1
    call SYM(arena_alloc)
    xor edx, edx
9:  add rsp, 72
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

// ============================================================================
// Virtual memory, arena, output buffer, and rt_state
// ============================================================================

FN(rt_state)
    lea rax, [rip + __br_bss_start]
    lea rcx, [rip + __br_bss_end]
    sub rcx, rax
    mov [rdi], rax
    mov [rdi + 8], rcx
    ret
END(rt_state)

// rt_reserve(rdi = size): reserves virtual address space (uncommitted). Returns base or -12.
FN(rt_reserve)
    sub rsp, 40
    xor ecx, ecx                    // lpAddress = NULL
    mov rdx, rdi                    // dwSize
    mov r8d, WIN_MEM_RESERVE
    mov r9d, WIN_PAGE_READWRITE
    call qword ptr [rip + __imp_VirtualAlloc]
    test rax, rax
    jnz 1f
    mov rax, -12                    // -ENOMEM
1:  add rsp, 40
    ret
END(rt_reserve)

// rtw_commit_range(rdi = base, rsi = delta) -> rax = base or exits 70
rtw_commit_range:
    sub rsp, 40
    mov rcx, rdi
    mov rdx, rsi
    mov r8d, WIN_MEM_COMMIT
    mov r9d, WIN_PAGE_READWRITE
    call qword ptr [rip + __imp_VirtualAlloc]
    test rax, rax
    jnz 1f
    mov edi, 70
    call SYM(sys_exit)
1:  add rsp, 40
    ret

// arena_alloc(rdi = size): zeroed memory, aligned to 16. Demand-commits 1 MiB chunks via VirtualAlloc.
FN(arena_alloc)
    lea rcx, [rip + SYM(g_ctx)]
    mov rax, [rcx + CTX_ARENA_CUR]
    add rdi, 15
    and rdi, -16
    add rdi, rax
    cmp rdi, [rcx + CTX_ARENA_END]
    ja .Laa_oom
    cmp rdi, [rip + rtw_arena_commit]
    ja .Laa_grow
    mov [rcx + CTX_ARENA_CUR], rdi
    ret
.Laa_grow:
    push rbx
    push r12
    sub rsp, 40                     // 16-aligned + 32B shadow
    mov rbx, rax                    // old cur (return value)
    mov r12, rdi                    // new cur
    // new_commit = min(CTX_ARENA_END, align_up(new_cur, WIN_COMMIT_STEP))
    lea rax, [r12 + WIN_COMMIT_STEP - 1]
    and rax, -WIN_COMMIT_STEP
    lea rcx, [rip + SYM(g_ctx)]
    mov rdx, [rcx + CTX_ARENA_END]
    cmp rax, rdx
    cmova rax, rdx
    mov rcx, [rip + rtw_arena_commit]
    sub rax, rcx                    // delta
    mov [rip + rtw_arena_commit], rcx
    add [rip + rtw_arena_commit], rax
    mov rdx, rax                    // dwSize
    // rcx = lpAddress (old commit)
    mov r8d, WIN_MEM_COMMIT
    mov r9d, WIN_PAGE_READWRITE
    call qword ptr [rip + __imp_VirtualAlloc]
    test rax, rax
    jz .Laa_oom
    lea rcx, [rip + SYM(g_ctx)]
    mov [rcx + CTX_ARENA_CUR], r12
    mov rax, rbx
    add rsp, 40
    pop r12
    pop rbx
    ret
.Laa_oom:
    mov edi, 70
    jmp SYM(sys_exit)
END(arena_alloc)

// out_bytes(rdi = address, rsi = length): appends to g_ctx out buffer (demand-committing via VirtualAlloc).
FN(out_bytes)
    lea r8, [rip + SYM(g_ctx)]
    mov rcx, [r8 + CTX_OUT_LEN]
    lea rax, [rcx + rsi]
    cmp rax, [r8 + CTX_OUT_CAP]
    ja .Lob_oom
    mov rdx, [r8 + CTX_OUT_PTR]
    lea r9, [rdx + rax]             // new end address
    cmp r9, [rip + rtw_out_commit]
    ja .Lob_grow
.Lob_copy:
    mov [r8 + CTX_OUT_LEN], rax
    add rcx, rdx
    sub rsi, 32
    jb 2f
1:  vmovdqu ymm0, ymmword ptr [rdi]
    vmovdqu ymmword ptr [rcx], ymm0
    add rdi, 32
    add rcx, 32
    sub rsi, 32
    jae 1b
    vzeroupper
2:  add rsi, 32
    je 4f
3:  mov al, [rdi]
    mov [rcx], al
    inc rdi
    inc rcx
    dec rsi
    jne 3b
4:  ret
.Lob_grow:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 40                     // 4 pushes (32) + 40 + 8 = 80 (16-aligned!)
    mov rbx, rdi                    // src
    mov r12, rsi                    // len
    mov r13, rcx                    // old out_len
    mov r14, rax                    // new out_len
    // target_commit = min(out_ptr + out_cap, align_up(r9, WIN_COMMIT_STEP))
    lea rax, [r9 + WIN_COMMIT_STEP - 1]
    and rax, -WIN_COMMIT_STEP
    mov rdx, [r8 + CTX_OUT_PTR]
    add rdx, [r8 + CTX_OUT_CAP]
    cmp rax, rdx
    cmova rax, rdx
    mov rcx, [rip + rtw_out_commit]
    sub rax, rcx                    // delta
    add [rip + rtw_out_commit], rax
    mov rdx, rax
    mov r8d, WIN_MEM_COMMIT
    mov r9d, WIN_PAGE_READWRITE
    call qword ptr [rip + __imp_VirtualAlloc]
    test rax, rax
    jz .Lob_oom
    mov rdi, rbx
    mov rsi, r12
    mov rcx, r13
    mov rax, r14
    lea r8, [rip + SYM(g_ctx)]
    mov rdx, [r8 + CTX_OUT_PTR]
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rbx
    jmp .Lob_copy
.Lob_oom:
    mov edi, 70
    jmp SYM(sys_exit)
END(out_bytes)

// ============================================================================
// Command line (MSVC CRT rules) & Environment initialization
// ============================================================================

// rtw_parse_cmdline(): GetCommandLineW() -> splits per Microsoft C runtime rules -> UTF-8 argc/argv in g_ctx
rtw_parse_cmdline:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                     // 6 pushes (48) + 40 + 8 = 96 (16-aligned!)
    call qword ptr [rip + __imp_GetCommandLineW]
    mov r12, rax                    // p = wcmd
    // Measure wlen
    xor ecx, ecx
1:  cmp word ptr [r12 + 2*rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  mov rbp, rcx                    // wlen
    // Scratch UTF-16 arg buffer: (wlen + 4) * 2 bytes
    lea rdi, [2*rbp + 8]
    call SYM(arena_alloc)
    mov r13, rax                    // wbuf
    // argv pointer array: (wlen + 4) * 8 bytes
    lea rdi, [8*rbp + 32]
    call SYM(arena_alloc)
    mov r14, rax                    // argv_arr
    xor r15d, r15d                  // argc = 0

    // Empty command line?
    cmp word ptr [r12], 0
    je .Lcl_done

    // ---- argv[0]: program name (no backslash escaping!) ----
    xor ebx, ebx                    // out_wlen = 0
    cmp word ptr [r12], 0x0022      // '"'
    jne .Lcl_a0_unq
    add r12, 2                      // skip opening '"'
.Lcl_a0_q:
    movzx eax, word ptr [r12]
    test eax, eax
    jz .Lcl_a0_emit
    add r12, 2
    cmp eax, 0x0022                 // closing '"'
    je .Lcl_a0_emit
    mov [r13 + 2*rbx], ax
    inc rbx
    jmp .Lcl_a0_q
.Lcl_a0_unq:
    movzx eax, word ptr [r12]
    test eax, eax
    jz .Lcl_a0_emit
    cmp eax, 0x0020                 // ' '
    je .Lcl_a0_emit
    cmp eax, 0x0009                 // '\t'
    je .Lcl_a0_emit
    mov [r13 + 2*rbx], ax
    inc rbx
    add r12, 2
    jmp .Lcl_a0_unq
.Lcl_a0_emit:
    mov word ptr [r13 + 2*rbx], 0
    mov rdi, r13
    mov rsi, rbx
    call rtw_utf16_to_utf8_arena
    mov [r14 + 8*r15], rax
    inc r15

    // ---- argv[1..]: standard MSVC UCRT splitting rules ----
.Lcl_next:
    // Skip spaces and tabs
    movzx eax, word ptr [r12]
    cmp eax, 0x0020
    je .Lcl_skip_ws
    cmp eax, 0x0009
    jne .Lcl_check_end
.Lcl_skip_ws:
    add r12, 2
    jmp .Lcl_next
.Lcl_check_end:
    test eax, eax
    jz .Lcl_done

    xor ebx, ebx                    // out_wlen = 0
    xor ebp, ebp                    // in_quotes = 0
.Lcl_arg_loop:
    movzx eax, word ptr [r12]
    test eax, eax
    jz .Lcl_arg_emit
    test ebp, ebp
    jnz .Lcl_count_bs
    cmp eax, 0x0020
    je .Lcl_arg_emit
    cmp eax, 0x0009
    je .Lcl_arg_emit
.Lcl_count_bs:
    // Count consecutive backslashes ('\\', 0x005C)
    xor ecx, ecx
.Lcl_bs_loop:
    cmp word ptr [r12], 0x005C
    jne .Lcl_after_bs
    inc rcx
    add r12, 2
    jmp .Lcl_bs_loop
.Lcl_after_bs:
    movzx eax, word ptr [r12]
    cmp eax, 0x0022                 // '"'
    jne .Lcl_not_quote
    // Backslashes followed by '"': emit (rcx / 2) backslashes
    mov rdx, rcx
    shr rdx, 1
.Lcl_emit_half_bs:
    test rdx, rdx
    jz .Lcl_quote_parity
    mov word ptr [r13 + 2*rbx], 0x005C
    inc rbx
    dec rdx
    jmp .Lcl_emit_half_bs
.Lcl_quote_parity:
    test ecx, 1
    jnz .Lcl_lit_quote              // odd backslashes -> literal '"'
    // Even backslashes: UCRT doubled '""' inside quotes emits one literal '"'
    test ebp, ebp
    jz .Lcl_toggle_q
    cmp word ptr [r12 + 2], 0x0022
    jne .Lcl_toggle_q
    mov word ptr [r13 + 2*rbx], 0x0022
    inc rbx
    add r12, 4
    jmp .Lcl_arg_loop
.Lcl_toggle_q:
    xor ebp, 1
    add r12, 2
    jmp .Lcl_arg_loop
.Lcl_lit_quote:
    mov word ptr [r13 + 2*rbx], 0x0022
    inc rbx
    add r12, 2
    jmp .Lcl_arg_loop

.Lcl_not_quote:
    // Emit all rcx backslashes verbatim
.Lcl_emit_all_bs:
    test rcx, rcx
    jz .Lcl_after_lit_bs
    mov word ptr [r13 + 2*rbx], 0x005C
    inc rbx
    dec rcx
    jmp .Lcl_emit_all_bs
.Lcl_after_lit_bs:
    test eax, eax
    jz .Lcl_arg_emit
    test ebp, ebp
    jnz .Lcl_take_char
    cmp eax, 0x0020
    je .Lcl_arg_emit
    cmp eax, 0x0009
    je .Lcl_arg_emit
.Lcl_take_char:
    mov [r13 + 2*rbx], ax
    inc rbx
    add r12, 2
    jmp .Lcl_arg_loop

.Lcl_arg_emit:
    mov word ptr [r13 + 2*rbx], 0
    mov rdi, r13
    mov rsi, rbx
    call rtw_utf16_to_utf8_arena
    mov [r14 + 8*r15], rax
    inc r15
    jmp .Lcl_next

.Lcl_done:
    mov qword ptr [r14 + 8*r15], 0
    lea rax, [rip + SYM(g_ctx)]
    mov [rax + CTX_ARGC], r15
    mov [rax + CTX_ARGV], r14
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

// rtw_parse_env(): GetEnvironmentStringsW() -> UTF-8 char** envp in g_ctx
rtw_parse_env:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 40                     // 4 pushes (32) + 40 + 8 = 80 (16-aligned!)
    call qword ptr [rip + __imp_GetEnvironmentStringsW]
    mov r12, rax                    // block
    test r12, r12
    jz .Lenv_empty
    // Pass 1: count entries (skip hidden Windows '=C:=...' entries starting with '=')
    mov rbx, r12
    xor r13d, r13d                  // count
.Lenv_cnt:
    movzx eax, word ptr [rbx]
    test eax, eax
    jz .Lenv_alloc
    cmp eax, 0x003D                 // '='
    je .Lenv_cnt_skip
    inc r13
.Lenv_cnt_skip:
    add rbx, 2
    cmp word ptr [rbx - 2], 0
    jne .Lenv_cnt_skip
    jmp .Lenv_cnt

.Lenv_alloc:
    lea rdi, [8*r13 + 16]
    call SYM(arena_alloc)
    mov r14, rax                    // envp array
    mov rbx, r12
    xor r13d, r13d                  // index
.Lenv_fill:
    movzx eax, word ptr [rbx]
    test eax, eax
    jz .Lenv_finish
    cmp eax, 0x003D                 // skip leading '='
    je .Lenv_fill_next
    mov rdi, rbx
    mov rsi, -1
    call rtw_utf16_to_utf8_arena
    mov [r14 + 8*r13], rax
    inc r13
.Lenv_fill_next:
    add rbx, 2
    cmp word ptr [rbx - 2], 0
    jne .Lenv_fill_next
    jmp .Lenv_fill

.Lenv_finish:
    mov qword ptr [r14 + 8*r13], 0
    lea rax, [rip + SYM(g_ctx)]
    mov [rax + CTX_ENVP], r14
    mov rcx, r12
    call qword ptr [rip + __imp_FreeEnvironmentStringsW]
    jmp .Lenv_ret

.Lenv_empty:
    mov edi, 16
    call SYM(arena_alloc)
    lea rcx, [rip + SYM(g_ctx)]
    mov [rcx + CTX_ENVP], rax
.Lenv_ret:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

// rt_init(): reserves arena + output buffer, binds stdio handles 0/1/2, parses argv & envp.
FN(rt_init)
    push rbx
    push r12
    push r13
    sub rsp, 48                     // 3 pushes (24) + 48 + 8 = 80 (16-aligned!)
    lea rbx, [rip + SYM(g_ctx)]
    mov r12, 1 << 31                // 2 GiB VA (1 GiB arena + 1 GiB output)
1:  mov rdi, r12
    call SYM(rt_reserve)
    test rax, rax
    jns 2f
    shr r12, 2
    cmp r12, 1 << 24
    ja 1b
    mov edi, 70
    call SYM(sys_exit)
2:  mov r13, rax                    // arena_base
    mov [rbx + CTX_ARENA_CUR], r13
    shr r12, 1                      // half = 1 GiB
    lea rax, [r13 + r12]
    mov [rbx + CTX_ARENA_END], rax
    mov [rbx + CTX_OUT_PTR], rax
    mov qword ptr [rbx + CTX_OUT_LEN], 0
    mov [rbx + CTX_OUT_CAP], r12
    // Commit first 1 MiB of arena and first 1 MiB of output buffer
    mov rdi, r13
    mov rsi, WIN_COMMIT_STEP
    call rtw_commit_range
    lea rax, [r13 + WIN_COMMIT_STEP]
    mov [rip + rtw_arena_commit], rax
    mov rdi, [rbx + CTX_OUT_PTR]
    mov rsi, WIN_COMMIT_STEP
    call rtw_commit_range
    mov rax, [rbx + CTX_OUT_PTR]
    add rax, WIN_COMMIT_STEP
    mov [rip + rtw_out_commit], rax

    // Bind stdio fds 0, 1, 2 via GetStdHandle
    lea r12, [rip + rtw_fds]
    mov ecx, WIN_STD_INPUT_HANDLE
    call qword ptr [rip + __imp_GetStdHandle]
    mov [r12 + 0*FD_SIZE + FD_HANDLE], rax
    mov qword ptr [r12 + 0*FD_SIZE + FD_FLAGS], FDF_USED
    mov ecx, WIN_STD_OUTPUT_HANDLE
    call qword ptr [rip + __imp_GetStdHandle]
    mov [r12 + 1*FD_SIZE + FD_HANDLE], rax
    mov qword ptr [r12 + 1*FD_SIZE + FD_FLAGS], FDF_USED
    mov ecx, WIN_STD_ERROR_HANDLE
    call qword ptr [rip + __imp_GetStdHandle]
    mov [r12 + 2*FD_SIZE + FD_HANDLE], rax
    mov qword ptr [r12 + 2*FD_SIZE + FD_FLAGS], FDF_USED

    // Parse argv and envp into arena
    call rtw_parse_cmdline
    call rtw_parse_env
    add rsp, 48
    pop r13
    pop r12
    pop rbx
    ret
END(rt_init)

// ============================================================================
// FD table helpers
// ============================================================================

// rtw_fd_slot(rdi = fd) -> rax = slot ptr or 0 if invalid/unused (leaf)
rtw_fd_slot:
    cmp rdi, FD_CAP
    jae 1f
    shl rdi, 6                      // * 64 (FD_SIZE)
    lea rax, [rip + rtw_fds]
    add rax, rdi
    test qword ptr [rax + FD_FLAGS], FDF_USED
    jz 1f
    ret
1:  xor eax, eax
    ret

// rtw_fd_alloc() -> rax = fd (3..FD_CAP-1) or -24 (-EMFILE) (leaf)
rtw_fd_alloc:
    lea rcx, [rip + rtw_fds]
    mov eax, 3
1:  cmp eax, FD_CAP
    jae 2f
    mov rdx, rax
    shl rdx, 6
    test qword ptr [rcx + rdx + FD_FLAGS], FDF_USED
    jz 3f
    inc eax
    jmp 1b
2:  mov rax, -24
3:  ret

// ============================================================================
// File I/O: open, close, read, write, pread, write_all, mmap, file_map
// ============================================================================

// sys_open(rdi = path, rsi = flags, rdx = mode) -> fd or -errno
FN(sys_open)
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2184                   // 6 pushes(48)+2184+8 = 2240 (16-aligned!)
    // [rsp+0..55]:   shadow + CreateFileW stack args (5, 6, 7)
    // [rsp+64..115]: BY_HANDLE_FILE_INFORMATION (52B)
    // [rsp+128..2175]: wpath[1024] (2048B)
    mov r12, rdi                    // utf8 path
    mov r13, rsi                    // flags
    test r13d, (O_TRUNC | O_EXCL)
    jz 1f
    CHANGES
1:  mov rdi, r12
    lea rsi, [rsp + 128]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lopen_ret

    // Compute dwDesiredAccess -> r14d
    mov eax, r13d
    and eax, 3
    cmp eax, O_RDONLY
    je .Lopen_acc_ro
    cmp eax, O_WRONLY
    je .Lopen_acc_wo
    // O_RDWR
    mov r14d, WIN_GENERIC_READ | WIN_GENERIC_WRITE
    test r13d, O_APPEND
    jz .Lopen_disp
    mov r14d, WIN_GENERIC_READ | WIN_FILE_APPEND_DATA | WIN_FILE_WRITE_ATTRIBUTES | WIN_SYNCHRONIZE
    jmp .Lopen_disp
.Lopen_acc_ro:
    mov r14d, WIN_GENERIC_READ
    jmp .Lopen_disp
.Lopen_acc_wo:
    mov r14d, WIN_GENERIC_WRITE | WIN_FILE_READ_ATTRIBUTES
    test r13d, O_APPEND
    jz .Lopen_disp
    mov r14d, WIN_FILE_APPEND_DATA | WIN_FILE_READ_ATTRIBUTES | WIN_FILE_WRITE_ATTRIBUTES | WIN_SYNCHRONIZE

.Lopen_disp:
    // Compute dwCreationDisposition -> r15d
    mov r15d, WIN_OPEN_EXISTING
    test r13d, O_CREAT
    jz .Lopen_no_creat
    test r13d, O_EXCL
    jnz .Lopen_cnew
    test r13d, O_TRUNC
    jnz .Lopen_calways
    mov r15d, WIN_OPEN_ALWAYS
    jmp .Lopen_attrs
.Lopen_cnew:
    mov r15d, WIN_CREATE_NEW
    jmp .Lopen_attrs
.Lopen_calways:
    mov r15d, WIN_CREATE_ALWAYS
    jmp .Lopen_attrs
.Lopen_no_creat:
    test r13d, O_TRUNC
    jz .Lopen_attrs
    mov r15d, WIN_TRUNCATE_EXISTING

.Lopen_attrs:
    // Compute dwFlagsAndAttributes -> ebx
    mov ebx, WIN_FILE_ATTRIBUTE_NORMAL
    mov eax, r13d
    and eax, 3
    cmp eax, O_RDONLY
    je .Lopen_backup
    test r13d, O_DIRECTORY
    jz .Lopen_chk_nf
.Lopen_backup:
    or ebx, WIN_FLAG_BACKUP_SEMANTICS
.Lopen_chk_nf:
    test r13d, O_NOFOLLOW
    jz .Lopen_call
    or ebx, WIN_FLAG_OPEN_REPARSE_POINT

.Lopen_call:
    lea rcx, [rsp + 128]            // lpFileName
    mov edx, r14d                   // dwDesiredAccess
    mov r8d, WIN_FILE_SHARE_ALL     // dwShareMode
    xor r9d, r9d                    // lpSecurityAttributes
    mov [rsp + 32], r15d            // dwCreationDisposition
    mov [rsp + 40], ebx             // dwFlagsAndAttributes
    mov qword ptr [rsp + 48], 0     // hTemplateFile
    call qword ptr [rip + __imp_CreateFileW]
    cmp rax, -1                     // INVALID_HANDLE_VALUE
    jne .Lopen_got_h
    call rtw_last_errno
    jmp .Lopen_ret

.Lopen_got_h:
    mov rbp, rax                    // HANDLE h
    // Inspect attributes via GetFileInformationByHandle
    mov rcx, rbp
    lea rdx, [rsp + 64]
    call qword ptr [rip + __imp_GetFileInformationByHandle]
    test eax, eax
    jnz .Lopen_chk_info
    // Character devices like NUL fail GetFileInformationByHandle: allow if FILE_TYPE_CHAR and !O_DIRECTORY
    call rtw_last_errno
    mov rbx, rax
    mov rcx, rbp
    call qword ptr [rip + __imp_GetFileType]
    cmp eax, WIN_FILE_TYPE_CHAR
    jne .Lopen_info_err
    test r13d, O_DIRECTORY
    jz 15f
    mov rbx, -E_NOTDIR
    jmp .Lopen_info_err
15: xor r14d, r14d
    jmp .Lopen_alloc
.Lopen_info_err:
    mov rcx, rbp
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, rbx
    jmp .Lopen_ret

.Lopen_chk_info:
    mov r14d, [rsp + 64]            // dwFileAttributes
    // O_NOFOLLOW + reparse point -> -ELOOP (-40)
    test r13d, O_NOFOLLOW
    jz .Lopen_chk_dir
    test r14d, WIN_FILE_ATTRIBUTE_REPARSE
    jz .Lopen_chk_dir
    mov rcx, rbp
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, -40
    jmp .Lopen_ret

.Lopen_chk_dir:
    test r13d, O_DIRECTORY
    jz .Lopen_chk_wdir
    test r14d, WIN_FILE_ATTRIBUTE_DIRECTORY
    jnz .Lopen_alloc
    mov rcx, rbp
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, -E_NOTDIR
    jmp .Lopen_ret

.Lopen_chk_wdir:
    test r14d, WIN_FILE_ATTRIBUTE_DIRECTORY
    jz .Lopen_alloc
    mov eax, r13d
    and eax, 3
    cmp eax, O_RDONLY
    je .Lopen_alloc
    mov rcx, rbp
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, -E_ISDIR
    jmp .Lopen_ret

.Lopen_alloc:
    call rtw_fd_alloc
    test rax, rax
    jns .Lopen_fill
    mov rbx, rax
    mov rcx, rbp
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, rbx
    jmp .Lopen_ret

.Lopen_fill:
    mov rbx, rax                    // fd
    mov r15, rbx
    shl r15, 6
    lea rcx, [rip + rtw_fds]
    add r15, rcx                    // slot ptr
    mov [r15 + FD_HANDLE], rbp
    mov qword ptr [r15 + FD_HFIND], 0
    mov qword ptr [r15 + FD_PATH], 0
    mov qword ptr [r15 + FD_FDATA], 0
    mov eax, FDF_USED
    test r14d, WIN_FILE_ATTRIBUTE_DIRECTORY
    jz 2f
    or eax, FDF_DIR
2:  test r13d, O_APPEND
    jz 3f
    or eax, FDF_APPEND
3:  test r13d, O_NOFOLLOW
    jz 4f
    or eax, FDF_NOFOLLOW
4:  mov [r15 + FD_FLAGS], rax
    // Duplicate UTF-8 path into arena if directory (for sys_statat & sys_entries)
    test eax, FDF_DIR
    jz 6f
    xor ecx, ecx
5:  cmp byte ptr [r12 + rcx], 0
    je 55f
    inc rcx
    jmp 5b
55: lea rdi, [rcx + 2]
    mov r14, rcx
    call SYM(arena_alloc)
    mov [r15 + FD_PATH], rax
    xor ecx, ecx
56: cmp rcx, r14
    jae 6f
    mov dl, [r12 + rcx]
    mov [rax + rcx], dl
    inc rcx
    jmp 56b
6:  cmp rbx, 64
    jae 7f
    bts qword ptr [rip + SYM(rt_files)], rbx
    mov rax, rbx
    jmp .Lopen_ret
7:  CHANGES
    mov rax, rbx
.Lopen_ret:
    add rsp, 2184
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sys_open)

// sys_close(rdi = fd) -> 0 or -errno
FN(sys_close)
    push rbx
    push r12
    sub rsp, 40                     // 16-aligned + 32B shadow
    cmp rdi, 64
    jae 1f
    btr qword ptr [rip + SYM(rt_files)], rdi
1:  call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rbx, rax                    // slot
    mov rcx, [rbx + FD_HFIND]
    test rcx, rcx
    jz 2f
    cmp rcx, -1
    je 2f
    call qword ptr [rip + __imp_FindClose]
2:  mov rcx, [rbx + FD_HANDLE]
    test rcx, rcx
    jz 3f
    cmp rcx, -1
    je 3f
    call qword ptr [rip + __imp_CloseHandle]
3:  mov qword ptr [rbx + FD_HANDLE], 0
    mov qword ptr [rbx + FD_HFIND], 0
    mov qword ptr [rbx + FD_PATH], 0
    mov qword ptr [rbx + FD_FLAGS], 0
    mov qword ptr [rbx + FD_FDATA], 0
    xor eax, eax
    jmp 9f
8:  mov rax, -9                     // -EBADF
9:  add rsp, 40
    pop r12
    pop rbx
    ret
END(sys_close)

// sys_read(rdi = fd, rsi = buf, rdx = n) -> bytes read, 0 on EOF, or -errno
FN(sys_read)
    push rbx
    push r12
    sub rsp, 56                     // 2 pushes(16)+56+8 = 80 (16-aligned!)
    test rdi, rdi
    jnz 1f
    CHANGES
1:  mov rbx, rsi                    // buf
    mov r12, rdx                    // n
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    test r12, r12
    jz 6f
    mov eax, 0x7fffffff
    cmp r12, rax
    cmova r12, rax
    mov dword ptr [rsp + 48], 0
    mov rdx, rbx                    // lpBuffer
    mov r8d, r12d                   // nNumberOfBytesToRead
    lea r9, [rsp + 48]              // lpNumberOfBytesRead
    mov qword ptr [rsp + 32], 0     // lpOverlapped
    call qword ptr [rip + __imp_ReadFile]
    test eax, eax
    jz 5f
    mov eax, [rsp + 48]
    jmp 9f
5:  call qword ptr [rip + __imp_GetLastError]
    cmp eax, 109                    // ERROR_BROKEN_PIPE -> EOF
    je 6f
    cmp eax, 38                     // ERROR_HANDLE_EOF -> EOF
    je 6f
    mov edi, eax
    call rtw_err_from_win32
    jmp 9f
6:  xor eax, eax
    jmp 9f
8:  mov rax, -9
9:  add rsp, 56
    pop r12
    pop rbx
    ret
END(sys_read)

// sys_pread(rdi = fd, rsi = buf, rdx = n, rcx = offset) -> bytes read, 0 on EOF, or -errno
FN(sys_pread)
    push rbx
    push r12
    push r13
    sub rsp, 96                     // 3 pushes(24)+96+8 = 128 (16-aligned!)
    // [rsp+48..79]: OVERLAPPED (32B), [rsp+80]: DWORD got
    mov rbx, rsi                    // buf
    mov r12, rdx                    // n
    mov r13, rcx                    // offset
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    test r12, r12
    jz 6f
    mov eax, 0x7fffffff
    cmp r12, rax
    cmova r12, rax
    mov qword ptr [rsp + 48], 0     // Internal
    mov qword ptr [rsp + 56], 0     // InternalHigh
    mov [rsp + 64], r13             // Offset (lo32) + OffsetHigh (hi32)
    mov qword ptr [rsp + 72], 0     // hEvent
    mov dword ptr [rsp + 80], 0
    mov rdx, rbx
    mov r8d, r12d
    lea r9, [rsp + 80]
    lea rax, [rsp + 48]
    mov [rsp + 32], rax
    call qword ptr [rip + __imp_ReadFile]
    test eax, eax
    jz 5f
    mov eax, [rsp + 80]
    jmp 9f
5:  call qword ptr [rip + __imp_GetLastError]
    cmp eax, 38                     // ERROR_HANDLE_EOF
    je 6f
    mov edi, eax
    call rtw_err_from_win32
    jmp 9f
6:  xor eax, eax
    jmp 9f
8:  mov rax, -9
9:  add rsp, 96
    pop r13
    pop r12
    pop rbx
    ret
END(sys_pread)

// sys_write(rdi = fd, rsi = buf, rdx = n) -> bytes written or -errno
// Uses WriteConsoleW when fd 1/2 is attached to a Windows console; raw WriteFile for pipes and files.
FN(sys_write)
    CHANGES
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2120                   // 6 pushes(48)+2120+8 = 2176 (16-aligned!)
    // [rsp+48]: DWORD mode/written, [rsp+64..2111]: wbuf[1024] (2048B)
    mov r15, rdi                    // fd
    mov r12, rsi                    // buf
    mov r13, rdx                    // n
    call rtw_fd_slot
    test rax, rax
    jz .Lwr_badf
    mov rbx, [rax + FD_HANDLE]      // HANDLE h
    test rbx, rbx
    jz .Lwr_badf
    cmp rbx, -1
    je .Lwr_badf
    test r13, r13
    jz .Lwr_zero

    // For stdout (1) / stderr (2), check if console via GetConsoleMode
    cmp r15, 1
    je .Lwr_chk_con
    cmp r15, 2
    jne .Lwr_raw
.Lwr_chk_con:
    mov rcx, rbx
    lea rdx, [rsp + 48]
    call qword ptr [rip + __imp_GetConsoleMode]
    test eax, eax
    jz .Lwr_raw

    // Console path: take up to 1024 UTF-8 bytes without splitting a multi-byte UTF-8 sequence
    mov r14, r13
    cmp r14, 1024
    jbe .Lwr_con_cvt
    mov r14, 1024
    // Back up at most 3 bytes if buf[r14] is a UTF-8 continuation byte (0x80..0xBF)
    xor ecx, ecx
.Lwr_utf8_cut:
    cmp ecx, 3
    jae .Lwr_con_cvt
    movzx eax, byte ptr [r12 + r14]
    and eax, 0xC0
    cmp eax, 0x80
    jne .Lwr_con_cvt
    dec r14
    inc ecx
    jmp .Lwr_utf8_cut
.Lwr_con_cvt:
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    mov r8, r12
    mov r9d, r14d
    lea rax, [rsp + 64]
    mov [rsp + 32], rax
    mov dword ptr [rsp + 40], 1024
    call qword ptr [rip + __imp_MultiByteToWideChar]
    test eax, eax
    jz .Lwr_raw                     // fallback to WriteFile if conversion returned 0
    mov ebp, eax                    // total wchars remaining
    lea r15, [rsp + 64]             // current wchar ptr
.Lwr_con_loop:
    test ebp, ebp
    jz .Lwr_con_done
    mov dword ptr [rsp + 48], 0
    mov rcx, rbx                    // hConsoleOutput
    mov rdx, r15                    // lpBuffer
    mov r8d, ebp                    // nNumberOfCharsToWrite
    lea r9, [rsp + 48]              // lpNumberOfCharsWritten
    mov qword ptr [rsp + 32], 0     // lpReserved
    call qword ptr [rip + __imp_WriteConsoleW]
    test eax, eax
    jz .Lwr_err
    mov eax, [rsp + 48]
    test eax, eax
    jz .Lwr_con_done
    lea r15, [r15 + 2*rax]
    sub ebp, eax
    jmp .Lwr_con_loop
.Lwr_con_done:
    mov rax, r14                    // return UTF-8 bytes consumed
    jmp .Lwr_ret

.Lwr_raw:
    mov eax, 0x7fffffff
    cmp r13, rax
    cmova r13, rax
    mov dword ptr [rsp + 48], 0
    mov rcx, rbx
    mov rdx, r12
    mov r8d, r13d
    lea r9, [rsp + 48]
    mov qword ptr [rsp + 32], 0
    call qword ptr [rip + __imp_WriteFile]
    test eax, eax
    jz .Lwr_err
    mov eax, [rsp + 48]
    jmp .Lwr_ret
.Lwr_err:
    call rtw_last_errno
    jmp .Lwr_ret
.Lwr_zero:
    xor eax, eax
    jmp .Lwr_ret
.Lwr_badf:
    mov rax, -9
.Lwr_ret:
    add rsp, 2120
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sys_write)

// write_all(rdi = fd, rsi = address, rdx = length): 0 or -errno
FN(write_all)
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
1:  test r13, r13
    je 2f
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call SYM(sys_write)
    cmp rax, -E_INTR
    je 1b
    test rax, rax
    js 3f
    add r12, rax
    sub r13, rax
    jmp 1b
2:  xor eax, eax
3:  pop r13
    pop r12
    pop rbx
    ret
END(write_all)

// sys_mmap(rdi = length, rsi = prot, rdx = flags, rcx = fd) -> ptr or -errno
// File mappings (all PROT_READ|MAP_PRIVATE in br) snapshot into VirtualAlloc via ReadFile so no Windows
// section object locks target files against subsequent MoveFileExW(REPLACE_EXISTING) / SetEndOfFile.
FN(sys_mmap)
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 88                     // 6 pushes(48)+88+8 = 144 (16-aligned!)
    // [rsp+40..71]: OVERLAPPED (32B), [rsp+72]: DWORD got
    mov r12, rdi                    // length
    test r12, r12
    jz .Lmmap_inval
    test edx, MAP_ANON
    jz .Lmmap_file
    xor ecx, ecx
    mov rdx, r12
    mov r8d, WIN_MEM_COMMIT | WIN_MEM_RESERVE
    mov r9d, WIN_PAGE_READWRITE
    call qword ptr [rip + __imp_VirtualAlloc]
    test rax, rax
    jnz .Lmmap_ret
    mov rax, -12
    jmp .Lmmap_ret

.Lmmap_file:
    mov rdi, rcx                    // fd
    call rtw_fd_slot
    test rax, rax
    jz .Lmmap_badf
    mov r13, [rax + FD_HANDLE]
    test r13, r13
    jz .Lmmap_badf
    cmp r13, -1
    je .Lmmap_badf
    xor ecx, ecx
    mov rdx, r12
    mov r8d, WIN_MEM_COMMIT | WIN_MEM_RESERVE
    mov r9d, WIN_PAGE_READWRITE
    call qword ptr [rip + __imp_VirtualAlloc]
    test rax, rax
    jnz 1f
    mov rax, -12
    jmp .Lmmap_ret
1:  mov r14, rax                    // buf
    xor r15d, r15d                  // off = 0
2:  cmp r15, r12
    jae .Lmmap_ok
    mov rbx, r12
    sub rbx, r15
    mov eax, 0x40000000             // 1 GiB max chunk
    cmp rbx, rax
    cmova rbx, rax
    mov qword ptr [rsp + 40], 0     // Internal
    mov qword ptr [rsp + 48], 0     // InternalHigh
    mov [rsp + 56], r15             // Offset (lo32) + OffsetHigh (hi32)
    mov qword ptr [rsp + 64], 0     // hEvent
    mov dword ptr [rsp + 72], 0
    mov rcx, r13                    // hFile
    lea rdx, [r14 + r15]            // lpBuffer
    mov r8d, ebx                    // nNumberOfBytesToRead
    lea r9, [rsp + 72]              // lpNumberOfBytesRead
    lea rax, [rsp + 40]
    mov [rsp + 32], rax             // lpOverlapped
    call qword ptr [rip + __imp_ReadFile]
    test eax, eax
    jz 3f
    mov eax, [rsp + 72]
    test eax, eax
    jz .Lmmap_ok
    add r15, rax
    jmp 2b
3:  call qword ptr [rip + __imp_GetLastError]
    cmp eax, 38                     // ERROR_HANDLE_EOF
    je .Lmmap_ok
    mov edi, eax
    call rtw_err_from_win32
    mov rbx, rax                    // saved -errno
    mov rcx, r14
    xor edx, edx
    mov r8d, WIN_MEM_RELEASE
    call qword ptr [rip + __imp_VirtualFree]
    mov rax, rbx
    jmp .Lmmap_ret
.Lmmap_ok:
    mov rax, r14
    jmp .Lmmap_ret
.Lmmap_inval:
    mov rax, -E_INVAL
    jmp .Lmmap_ret
.Lmmap_badf:
    mov rax, -9
.Lmmap_ret:
    add rsp, 88
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sys_mmap)

// file_map(rdi = path with NUL, rsi = STR *out): read-only mapping. 0 or -errno. Empty file -> {0, 0}.
FN(file_map)
    push rbx
    push r12
    push r13
    sub rsp, STAT_STRUCT            // 3 pushes(24) + 144 + 8 = 176 (16-aligned!)
    mov rbx, rsi
    mov qword ptr [rbx], 0
    mov qword ptr [rbx + 8], 0
    mov esi, O_RDONLY | O_NONBLOCK
    xor edx, edx
    call SYM(sys_open)
    test rax, rax
    js 9f
    mov r12, rax
    mov rdi, rax
    mov rsi, rsp
    call SYM(sys_fstat)
    test rax, rax
    js 8f
    // Directory -> -E_ISDIR (matching Linux/macOS mmap refusal)
    mov eax, [rsp + STAT_MODE_OFF]
    and eax, 0xF000
    cmp eax, 0x4000
    jne 1f
    mov rax, -E_ISDIR
    jmp 8f
1:  mov r13, [rsp + STAT_SIZE_OFF]
    xor eax, eax
    test r13, r13
    je 8f
    mov rdi, r13
    mov esi, PROT_READ
    mov edx, MAP_PRIVATE
    mov rcx, r12
    call SYM(sys_mmap)
    test rax, rax
    js 8f
    mov [rbx], rax
    mov [rbx + 8], r13
    xor eax, eax
8:  mov r13, rax
    mov rdi, r12
    call SYM(sys_close)
    mov rax, r13
9:  add rsp, STAT_STRUCT
    pop r13
    pop r12
    pop rbx
    ret
END(file_map)

// ============================================================================
// Stat, directory entries, realpath, getcwd, readlink
// ============================================================================

// rtw_fill_stat(rdi = BY_HANDLE_FILE_INFORMATION *, rsi = void *stat_buf, rdx = nofollow) (leaf)
rtw_fill_stat:
    // Zero 144 bytes of stat_buf
    xor eax, eax
    mov ecx, STAT_STRUCT / 8
1:  mov [rsi + 8*rcx - 8], rax
    dec rcx
    jnz 1b
    // st_dev at +0
    mov eax, [rdi + 28]
    mov [rsi], rax
    // st_ino at +8
    mov eax, [rdi + 44]
    shl rax, 32
    mov ecx, [rdi + 48]
    or rax, rcx
    mov [rsi + STAT_INO_OFF], rax
    // st_nlink at +16
    mov eax, [rdi + 40]
    test eax, eax
    mov ecx, 1
    cmove eax, ecx
    mov [rsi + STAT_LINKS_OFF], rax
    // st_mode at +24
    mov eax, [rdi]                  // dwFileAttributes
    test rdx, rdx
    jz 2f
    test eax, WIN_FILE_ATTRIBUTE_REPARSE
    jz 2f
    mov ecx, S_IFLNK_ALL
    jmp 5f
2:  test eax, WIN_FILE_ATTRIBUTE_DIRECTORY
    jz 3f
    mov ecx, S_IFDIR_RWX
    jmp 5f
3:  test eax, WIN_FILE_ATTRIBUTE_READONLY
    jz 4f
    mov ecx, S_IFREG_RO
    jmp 5f
4:  mov ecx, S_IFREG_RW
5:  mov [rsi + STAT_MODE_OFF], ecx
    mov dword ptr [rsi + STAT_UID_OFF], WIN_UID_VAL
    mov dword ptr [rsi + STAT_GID_OFF], WIN_UID_VAL
    // st_size at +48
    mov eax, [rdi + 32]
    shl rax, 32
    mov ecx, [rdi + 36]
    or rax, rcx
    mov [rsi + STAT_SIZE_OFF], rax
    // mtime at +88, ctime at +104
    push rdi
    push rsi
    mov rdi, [rdi + 20]
    add rsi, STAT_MTIME_OFF
    call rtw_filetime_to_unix
    pop rsi
    pop rdi
    mov rdi, [rdi + 4]
    add rsi, STAT_CTIME_OFF
    jmp rtw_filetime_to_unix

// sys_fstat(rdi = fd, rsi = stat_buf) -> 0 or -errno
FN(sys_fstat)
    push rbx
    push r12
    sub rsp, 104                    // 2 pushes(16)+104+8 = 128 (16-aligned!), bhfi at [rsp+40]
    mov rbx, rsi                    // stat_buf
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    mov r12, [rax + FD_FLAGS]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    mov [rsp + 32], rcx             // save handle across call
    lea rdx, [rsp + 40]
    call qword ptr [rip + __imp_GetFileInformationByHandle]
    test eax, eax
    jz 6f
    lea rdi, [rsp + 40]
    mov rsi, rbx
    mov edx, r12d
    and edx, FDF_NOFOLLOW
    call rtw_fill_stat
    xor eax, eax
    jmp 9f
6:  // Console & pipe handles fail GetFileInformationByHandle: classify via GetFileType
    call rtw_last_errno
    mov r12, rax                    // saved -errno
    mov rcx, [rsp + 32]
    call qword ptr [rip + __imp_GetFileType]
    cmp eax, WIN_FILE_TYPE_CHAR
    je 61f
    cmp eax, WIN_FILE_TYPE_PIPE
    je 62f
    mov rax, r12
    jmp 9f
61: mov edx, S_IFCHR_RW
    jmp 65f
62: mov edx, S_IFIFO_RW
65: xor eax, eax
    mov ecx, STAT_STRUCT / 8
66: mov [rbx + 8*rcx - 8], rax
    dec rcx
    jnz 66b
    mov qword ptr [rbx + STAT_LINKS_OFF], 1
    mov dword ptr [rbx + STAT_MODE_OFF], edx
    mov dword ptr [rbx + STAT_UID_OFF], WIN_UID_VAL
    mov dword ptr [rbx + STAT_GID_OFF], WIN_UID_VAL
    xor eax, eax
    jmp 9f
8:  mov rax, -9
9:  add rsp, 104
    pop r12
    pop rbx
    ret
END(sys_fstat)

// rtw_stat_path(rdi = utf8_path, rsi = stat_buf, rdx = nofollow) -> 0 or -errno
rtw_stat_path:
    push rbx
    push r12
    push r13
    sub rsp, 2176                   // 3 pushes(24)+2176+8 = 2208 (16-aligned!)
    // [rsp+64..115]: bhfi, [rsp+128..2175]: wpath[1024]
    mov r12, rsi                    // stat_buf
    mov r13, rdx                    // nofollow
    lea rsi, [rsp + 128]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    mov ebx, WIN_FLAG_BACKUP_SEMANTICS
    test r13, r13
    jz 1f
    or ebx, WIN_FLAG_OPEN_REPARSE_POINT
1:  lea rcx, [rsp + 128]
    xor edx, edx                    // 0 = metadata-only access!
    mov r8d, WIN_FILE_SHARE_ALL
    xor r9d, r9d
    mov dword ptr [rsp + 32], WIN_OPEN_EXISTING
    mov [rsp + 40], ebx
    mov qword ptr [rsp + 48], 0
    call qword ptr [rip + __imp_CreateFileW]
    cmp rax, -1
    je 7f
    mov rbx, rax
    mov rcx, rbx
    lea rdx, [rsp + 64]
    call qword ptr [rip + __imp_GetFileInformationByHandle]
    test eax, eax
    jz 6f
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    lea rdi, [rsp + 64]
    mov rsi, r12
    mov rdx, r13
    call rtw_fill_stat
    xor eax, eax
    jmp 9f
6:  call rtw_last_errno
    mov r12, rax
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, r12
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 2176
    pop r13
    pop r12
    pop rbx
    ret

FN(sys_stat)
    xor edx, edx
    jmp rtw_stat_path
END(sys_stat)

// sys_statat(rdi = dirfd, rsi = name, rdx = stat_buf): no symlink followed
FN(sys_statat)
    push rbx
    push r12
    push r13
    sub rsp, 1072                   // 3 pushes(24)+1072+8 = 1104 (16-aligned!), joined at [rsp+40..1063]
    mov r12, rsi                    // name
    mov r13, rdx                    // stat_buf
    cmp rdi, AT_FDCWD
    je 5f
    cmp byte ptr [r12], '/'
    je 5f
    cmp byte ptr [r12], '\\'
    je 5f
    cmp byte ptr [r12], 0
    je 5f
    cmp byte ptr [r12 + 1], ':'
    je 5f
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rbx, [rax + FD_PATH]
    test rbx, rbx
    jz 8f
    // Join dir_path + "/" + name into [rsp+40..1063]
    lea rdi, [rsp + 40]
    xor ecx, ecx
1:  mov al, [rbx + rcx]
    test al, al
    jz 2f
    cmp ecx, 1000
    jae 7f
    mov [rdi + rcx], al
    inc ecx
    jmp 1b
2:  test ecx, ecx
    jz 3f
    cmp byte ptr [rdi + rcx - 1], '/'
    je 3f
    cmp byte ptr [rdi + rcx - 1], '\\'
    je 3f
    mov byte ptr [rdi + rcx], '/'
    inc ecx
3:  xor edx, edx
4:  mov al, [r12 + rdx]
    cmp ecx, 1022
    jae 7f
    mov [rdi + rcx], al
    inc ecx
    inc edx
    test al, al
    jnz 4b
    mov rsi, r13
    mov edx, 1                      // nofollow
    call rtw_stat_path
    jmp 9f
5:  mov rdi, r12
    mov rsi, r13
    mov edx, 1                      // nofollow
    call rtw_stat_path
    jmp 9f
7:  mov rax, -36                    // -ENAMETOOLONG
    jmp 9f
8:  mov rax, -9
9:  add rsp, 1072
    pop r13
    pop r12
    pop rbx
    ret
END(sys_statat)

// sys_entries(rdi = dirfd, rsi = buf, rdx = cap): packs Linux getdents64-layout entries via FindFirstFileW/FindNextFileW
FN(sys_entries)
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2120                   // 6 pushes(48)+2120+8 = 2176 (16-aligned!)
    // [rsp+64..2111]: scratch 2048B (pattern UTF-16 or UTF-8 filename)
    mov r12, rsi                    // buf
    mov r13, rdx                    // cap
    call rtw_fd_slot
    test rax, rax
    jz .Lent_badf
    mov rbx, rax                    // slot
    test qword ptr [rbx + FD_FLAGS], FDF_DIR
    jz .Lent_notdir
    test qword ptr [rbx + FD_FLAGS], FDF_FIND_EOF
    jnz .Lent_zero

    xor r14d, r14d                  // bytes written to buf = 0
    cmp qword ptr [rbx + FD_HFIND], 0
    jne .Lent_loop

    // First call on this dirfd: allocate 592B WIN32_FIND_DATAW & call FindFirstFileW(path + "\\*")
    mov edi, 608
    call SYM(arena_alloc)
    mov [rbx + FD_FDATA], rax
    mov rdi, [rbx + FD_PATH]
    test rdi, rdi
    jz .Lent_badf
    lea rsi, [rsp + 64]
    mov edx, 1016
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lent_ret
    // Append "\*" before NUL (rax = wchar count including NUL)
    lea ecx, [eax - 1]
    lea rdx, [rsp + 64]
    test ecx, ecx
    jz 1f
    cmp word ptr [rdx + 2*rcx - 2], 0x005C
    je 2f
1:  mov word ptr [rdx + 2*rcx], 0x005C
    inc ecx
2:  mov word ptr [rdx + 2*rcx], 0x002A      // '*'
    mov word ptr [rdx + 2*rcx + 2], 0
    mov rcx, rdx
    mov rdx, [rbx + FD_FDATA]
    call qword ptr [rip + __imp_FindFirstFileW]
    cmp rax, -1
    jne 3f
    call qword ptr [rip + __imp_GetLastError]
    cmp eax, 2                      // ERROR_FILE_NOT_FOUND (empty)
    je .Lent_set_eof
    mov edi, eax
    call rtw_err_from_win32
    jmp .Lent_ret
3:  mov [rbx + FD_HFIND], rax
    or qword ptr [rbx + FD_FLAGS], FDF_FIND_CUR

.Lent_loop:
    test qword ptr [rbx + FD_FLAGS], FDF_FIND_CUR
    jz .Lent_done
    mov r15, [rbx + FD_FDATA]       // WIN32_FIND_DATAW*
    // Convert cFileName (at +44) to UTF-8 into [rsp+64..1023]
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    lea r8, [r15 + 44]
    mov r9d, -1
    lea rax, [rsp + 64]
    mov [rsp + 32], rax
    mov dword ptr [rsp + 40], 960
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call qword ptr [rip + __imp_WideCharToMultiByte]
    test eax, eax
    jz .Lent_next
    mov ebp, eax                    // name_len + 1 (includes NUL)
    // reclen = (DE_NAME (19) + ebp + 7) & ~7
    lea ecx, [ebp + DE_NAME + 7]
    and ecx, -8
    lea rax, [r14 + rcx]
    cmp rax, r13
    ja .Lent_full
    // Pack dirent at [r12 + r14]
    lea rdi, [r12 + r14]
    mov qword ptr [rdi + DE_INO], 1
    mov qword ptr [rdi + 8], 0
    mov word ptr [rdi + DE_LENGTH], cx
    // DE_TYPE: DT_DIR(4) if dir, 0 if reparse, else DT_REG(8)
    mov eax, [r15]                  // dwFileAttributes
    xor edx, edx
    test eax, WIN_FILE_ATTRIBUTE_REPARSE
    jnz 4f
    mov dl, DT_DIR
    test eax, WIN_FILE_ATTRIBUTE_DIRECTORY
    jnz 4f
    mov dl, DT_REG
4:  mov byte ptr [rdi + DE_TYPE], dl
    // Copy name bytes (ebp bytes including NUL)
    xor edx, edx
5:  cmp edx, ebp
    jae 6f
    mov al, [rsp + 64 + rdx]
    mov [rdi + DE_NAME + rdx], al
    inc edx
    jmp 5b
6:  add r14, rcx
    and qword ptr [rbx + FD_FLAGS], ~FDF_FIND_CUR

.Lent_next:
    mov rcx, [rbx + FD_HFIND]
    mov rdx, [rbx + FD_FDATA]
    call qword ptr [rip + __imp_FindNextFileW]
    test eax, eax
    jz .Lent_eof
    or qword ptr [rbx + FD_FLAGS], FDF_FIND_CUR
    jmp .Lent_loop

.Lent_eof:
    mov rcx, [rbx + FD_HFIND]
    call qword ptr [rip + __imp_FindClose]
    mov qword ptr [rbx + FD_HFIND], 0
.Lent_set_eof:
    or qword ptr [rbx + FD_FLAGS], FDF_FIND_EOF
.Lent_done:
    mov rax, r14
    jmp .Lent_ret
.Lent_full:
    test r14, r14
    jnz .Lent_done
    mov rax, -E_INVAL
    jmp .Lent_ret
.Lent_zero:
    xor eax, eax
    jmp .Lent_ret
.Lent_notdir:
    mov rax, -E_NOTDIR
    jmp .Lent_ret
.Lent_badf:
    mov rax, -9
.Lent_ret:
    add rsp, 2120
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sys_entries)

// sys_realpath(rdi = path, rsi = char out[1024]) -> 0 or -errno
// Uses GetFinalPathNameByHandleW, strips \\?\ prefix, normalizes '\' -> '/'.
FN(sys_realpath)
    push rbx
    push r12
    push r13
    sub rsp, 2144                   // 3 pushes(24)+2144+8 = 2176 (16-aligned!)
    // [rsp+64..2111]: wbuf[1024] (2048B)
    mov r12, rsi                    // out[1024]
    lea rsi, [rsp + 64]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lrp_ret
    lea rcx, [rsp + 64]
    xor edx, edx
    mov r8d, WIN_FILE_SHARE_ALL
    xor r9d, r9d
    mov dword ptr [rsp + 32], WIN_OPEN_EXISTING
    mov dword ptr [rsp + 40], WIN_FLAG_BACKUP_SEMANTICS
    mov qword ptr [rsp + 48], 0
    call qword ptr [rip + __imp_CreateFileW]
    cmp rax, -1
    je .Lrp_err
    mov rbx, rax
    mov rcx, rbx
    lea rdx, [rsp + 64]
    mov r8d, 1023
    xor r9d, r9d                    // VOLUME_NAME_DOS
    call qword ptr [rip + __imp_GetFinalPathNameByHandleW]
    mov r13d, eax                   // wlen (0 on fail, >=1023 if too small)
    test r13d, r13d
    jnz 0f
    call rtw_last_errno
    mov r13, rax                    // saved -errno (negative)
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, r13
    jmp .Lrp_ret
0:  mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    cmp r13d, 1023
    jae .Lrp_long
    // Strip leading "\\?\" if present (and map "\\?\UNC\" -> "\\")
    lea r8, [rsp + 64]
    cmp r13d, 4
    jb .Lrp_cvt
    cmp word ptr [r8 + 0], 0x005C
    jne .Lrp_cvt
    cmp word ptr [r8 + 2], 0x005C
    jne .Lrp_cvt
    cmp word ptr [r8 + 4], 0x003F   // '?'
    jne .Lrp_cvt
    cmp word ptr [r8 + 6], 0x005C
    jne .Lrp_cvt
    cmp r13d, 8
    jb .Lrp_strip4
    cmp word ptr [r8 + 8], 0x0055   // 'U'
    jne .Lrp_strip4
    cmp word ptr [r8 + 10], 0x004E  // 'N'
    jne .Lrp_strip4
    cmp word ptr [r8 + 12], 0x0043  // 'C'
    jne .Lrp_strip4
    cmp word ptr [r8 + 14], 0x005C
    jne .Lrp_strip4
    // "\\?\UNC\host\share" -> "\\host\share"
    mov word ptr [r8 + 12], 0x005C
    add r8, 12
    sub r13d, 6
    jmp .Lrp_cvt
.Lrp_strip4:
    add r8, 8
    sub r13d, 4
.Lrp_cvt:
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    // r8 = wchar ptr
    mov r9d, r13d
    mov [rsp + 32], r12
    mov dword ptr [rsp + 40], 1023
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call qword ptr [rip + __imp_WideCharToMultiByte]
    test eax, eax
    jz .Lrp_err
    mov byte ptr [r12 + rax], 0
    // Keep Windows '\\' separators; strip trailing '\\' if len > 3 (preserve "C:\\")
    cmp eax, 3
    jbe 3f
    cmp byte ptr [r12 + rax - 1], '\\'
    jne 3f
    mov byte ptr [r12 + rax - 1], 0
3:  xor eax, eax
    jmp .Lrp_ret
.Lrp_long:
    mov rax, -36
    jmp .Lrp_ret
.Lrp_err:
    call rtw_last_errno
.Lrp_ret:
    add rsp, 2144
    pop r13
    pop r12
    pop rbx
    ret
END(sys_realpath)

// sys_getcwd(rdi = buf, rsi = cap) -> length including NUL, or -errno
FN(sys_getcwd)
    push rbx
    push r12
    sub rsp, 2136                   // 2 pushes(16)+2136+8 = 2160 (16-aligned!)
    mov rbx, rdi                    // buf
    mov r12, rsi                    // cap
    cmp r12, 2
    jb 7f
    mov ecx, 1023
    lea rdx, [rsp + 64]
    call qword ptr [rip + __imp_GetCurrentDirectoryW]
    test eax, eax
    jz 8f
    cmp eax, 1023
    jae 7f
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    lea r8, [rsp + 64]
    mov r9d, eax
    mov [rsp + 32], rbx
    lea eax, [r12d - 1]
    mov [rsp + 40], eax
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call qword ptr [rip + __imp_WideCharToMultiByte]
    test eax, eax
    jz 8f
    mov byte ptr [rbx + rax], 0
    inc eax                         // length including NUL (Linux getcwd contract)
    jmp 9f
7:  mov rax, -34                    // -ERANGE
    jmp 9f
8:  call rtw_last_errno
9:  add rsp, 2136
    pop r12
    pop rbx
    ret
END(sys_getcwd)

// sys_readlink(rdi = path, rsi = buf, rdx = cap): -E_INVAL for non-symlink, -E_NOSYS for actual reparse point
FN(sys_readlink)
    push rbx
    sub rsp, 2176                   // 1 push(8)+2176+8 = 2192 (16-aligned!)
    // [rsp+64..115]: bhfi, [rsp+128..2175]: wpath[1024]
    lea rsi, [rsp + 128]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    lea rcx, [rsp + 128]
    xor edx, edx
    mov r8d, WIN_FILE_SHARE_ALL
    xor r9d, r9d
    mov dword ptr [rsp + 32], WIN_OPEN_EXISTING
    mov dword ptr [rsp + 40], WIN_FLAG_BACKUP_SEMANTICS | WIN_FLAG_OPEN_REPARSE_POINT
    mov qword ptr [rsp + 48], 0
    call qword ptr [rip + __imp_CreateFileW]
    cmp rax, -1
    je 7f
    mov rbx, rax
    mov rcx, rbx
    lea rdx, [rsp + 64]
    call qword ptr [rip + __imp_GetFileInformationByHandle]
    test eax, eax
    jnz 1f
    call rtw_last_errno
    push rax
    sub rsp, 40
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    add rsp, 40
    pop rax
    jmp 9f
1:  mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    test dword ptr [rsp + 64], WIN_FILE_ATTRIBUTE_REPARSE
    jnz 6f
    mov rax, -E_INVAL               // exists, not a symlink (POSIX EINVAL)
    jmp 9f
6:  mov rax, -E_NOSYS               // reparse target read not yet ported
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 2176
    pop rbx
    ret
END(sys_readlink)

// ============================================================================
// Time, locks, console, process IDs
// ============================================================================

// sys_clock(rdi = uint64_t now[2]): UTC seconds and nanoseconds since 1970-01-01
FN(sys_clock)
    push rbx
    sub rsp, 48                     // 1 push(8)+48+8 = 64 (16-aligned!), ft at [rsp+32]
    mov rbx, rdi
    lea rcx, [rsp + 32]
    call qword ptr [rip + __imp_GetSystemTimePreciseAsFileTime]
    mov rdi, [rsp + 32]
    mov rsi, rbx
    call rtw_filetime_to_unix
    xor eax, eax
    add rsp, 48
    pop rbx
    ret
END(sys_clock)

// sys_flock(rdi = fd, rsi = how): LOCK_SH/EX/NB/UN via LockFileEx / UnlockFileEx
FN(sys_flock)
    push rbx
    sub rsp, 80                     // 1 push(8)+80+8 = 96 (16-aligned!), OVERLAPPED at [rsp+48..79]
    mov rbx, rsi                    // how
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov qword ptr [rsp + 64], 0
    mov qword ptr [rsp + 72], 0
    test ebx, LOCK_UN
    jnz 5f
    xor edx, edx
    test ebx, LOCK_EX
    jz 1f
    or edx, WIN_LOCKFILE_EXCLUSIVE
1:  test ebx, LOCK_NB
    jz 2f
    or edx, WIN_LOCKFILE_FAIL_IMMED
2:  xor r8d, r8d                    // dwReserved = 0
    mov r9d, 0xFFFFFFFF             // nNumberOfBytesToLockLow
    mov dword ptr [rsp + 32], 0xFFFFFFFF
    lea rax, [rsp + 48]
    mov [rsp + 40], rax             // lpOverlapped
    call qword ptr [rip + __imp_LockFileEx]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
5:  xor edx, edx                    // dwReserved = 0
    mov r8d, 0xFFFFFFFF
    mov r9d, 0xFFFFFFFF
    lea rax, [rsp + 48]
    mov [rsp + 32], rax
    mov [rsp + 40], rcx             // save handle across first unlock
    call qword ptr [rip + __imp_UnlockFileEx]
    test eax, eax
    jz 55f
    // Unlock a second time (ignoring ERROR_NOT_LOCKED=158) matching Rust std File::unlock
    mov rcx, [rsp + 40]
    xor edx, edx
    mov r8d, 0xFFFFFFFF
    mov r9d, 0xFFFFFFFF
    lea rax, [rsp + 48]
    mov [rsp + 32], rax
    call qword ptr [rip + __imp_UnlockFileEx]
    test eax, eax
    jnz 54f
    call qword ptr [rip + __imp_GetLastError]
    cmp eax, 158                    // ERROR_NOT_LOCKED
    jne 56f
54: xor eax, eax
    jmp 9f
55: call qword ptr [rip + __imp_GetLastError]
    cmp eax, 158                    // ERROR_NOT_LOCKED -> ok
    je 54b
56: mov edi, eax
    call rtw_err_from_win32
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -9
9:  add rsp, 80
    pop rbx
    ret
END(sys_flock)

// sys_range_lock(rdi = fd, rsi = kind (F_RDLCK/F_WRLCK/F_UNLCK), rdx = from, rcx = n) -> 0 or -errno
// Non-blocking byte-range LockFileEx / UnlockFileEx. Supports (from=u64::MAX, n=1) matching advisory-lock 0.3.0.
FN(sys_range_lock)
    push rbx
    push r12
    push r13
    sub rsp, 96                     // 3 pushes(24)+96+8 = 128 (16-aligned!), OVERLAPPED at [rsp+48..79]
    mov rbx, rsi                    // kind
    mov r12, rdx                    // from
    mov r13, rcx                    // n
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov [rsp + 64], r12             // Offset (lo32) + OffsetHigh (hi32)
    mov qword ptr [rsp + 72], 0
    cmp ebx, F_UNLCK
    je 5f
    mov edx, WIN_LOCKFILE_FAIL_IMMED
    cmp ebx, F_WRLCK
    jne 1f
    or edx, WIN_LOCKFILE_EXCLUSIVE
1:  xor r8d, r8d                    // dwReserved = 0
    mov r9d, r13d                   // nNumberOfBytesToLockLow
    mov rax, r13
    shr rax, 32
    mov [rsp + 32], eax             // nNumberOfBytesToLockHigh
    lea rax, [rsp + 48]
    mov [rsp + 40], rax             // lpOverlapped
    call qword ptr [rip + __imp_LockFileEx]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
5:  xor edx, edx                    // dwReserved = 0
    mov r8d, r13d                   // nNumberOfBytesToUnlockLow
    mov rax, r13
    shr rax, 32
    mov r9d, eax                    // nNumberOfBytesToUnlockHigh
    lea rax, [rsp + 48]
    mov [rsp + 32], rax             // lpOverlapped
    call qword ptr [rip + __imp_UnlockFileEx]
    test eax, eax
    jnz 6f
    call qword ptr [rip + __imp_GetLastError]
    cmp eax, 158                    // ERROR_NOT_LOCKED
    je 6f
    mov edi, eax
    call rtw_err_from_win32
    jmp 9f
6:  xor eax, eax
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -9
9:  add rsp, 96
    pop r13
    pop r12
    pop rbx
    ret
END(sys_range_lock)

// sys_win_file_id(rdi = const char *path, rsi = uint8_t out[25]) -> 0 or -errno
// Encodes FrankenSQLite FileIdentity::to_namespace_bytes() for Windows:
//   tag 2 (WindowsFileId128): [2, be64(VolumeSerialNumber), FileId[16]] via GetFileInformationByHandleEx(FileIdInfo=18)
//   fallback tag 3 (WindowsFileIndex64): [3, be64(dwVolumeSerialNumber), be64(FileIndex), 0[8]]
FN(sys_win_file_id)
    push rbx
    push r12
    sub rsp, 2184                   // 2 pushes(16)+2184+8 = 2208 (16-aligned!)
    // [rsp+64..115]: FILE_ID_INFO(24B) / BHFI(52B), [rsp+128..2175]: wpath[1024]
    mov r12, rsi                    // out[25]
    lea rsi, [rsp + 128]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    lea rcx, [rsp + 128]
    xor edx, edx
    mov r8d, WIN_FILE_SHARE_ALL
    xor r9d, r9d
    mov dword ptr [rsp + 32], WIN_OPEN_EXISTING
    mov dword ptr [rsp + 40], WIN_FLAG_BACKUP_SEMANTICS
    mov qword ptr [rsp + 48], 0
    call qword ptr [rip + __imp_CreateFileW]
    cmp rax, -1
    je 7f
    mov rbx, rax
    // Try GetFileInformationByHandleEx(h, FileIdInfo=18, [rsp+64], 24)
    mov rcx, rbx
    mov edx, 18                     // FileIdInfo
    lea r8, [rsp + 64]
    mov r9d, 24
    call qword ptr [rip + __imp_GetFileInformationByHandleEx]
    test eax, eax
    jz 3f
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    mov byte ptr [r12], 2           // FileIdentityKind::WindowsFileId128
    mov rax, [rsp + 64]             // VolumeSerialNumber (u64)
    bswap rax
    mov [r12 + 1], rax
    mov rax, [rsp + 72]             // FileId[0..7]
    mov [r12 + 9], rax
    mov rax, [rsp + 80]             // FileId[8..15]
    mov [r12 + 17], rax
    xor eax, eax
    jmp 9f
3:  // Fallback to GetFileInformationByHandle (WindowsFileIndex64, tag 3)
    mov rcx, rbx
    lea rdx, [rsp + 64]
    call qword ptr [rip + __imp_GetFileInformationByHandle]
    test eax, eax
    jz 6f
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    mov byte ptr [r12], 3           // FileIdentityKind::WindowsFileIndex64
    mov eax, [rsp + 64 + 28]        // dwVolumeSerialNumber (u32 -> u64)
    bswap rax
    mov [r12 + 1], rax
    mov eax, [rsp + 64 + 44]        // nFileIndexHigh
    shl rax, 32
    mov ecx, [rsp + 64 + 48]        // nFileIndexLow
    or rax, rcx
    bswap rax
    mov [r12 + 9], rax
    mov qword ptr [r12 + 17], 0
    xor eax, eax
    jmp 9f
6:  call rtw_last_errno
    mov r12, rax
    mov rcx, rbx
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, r12
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 2184
    pop r12
    pop rbx
    ret
END(sys_win_file_id)

// sys_zone_of_year(rdi = year, 1601 to 30827, rsi = TIME_ZONE_INFORMATION *out, 172 bytes) -> 0 or -errno: the local zone's rules in that year
FN(sys_zone_of_year)
    sub rsp, 40
    mov ecx, edi
    xor edx, edx                    // the zone that is set
    mov r8, rsi
    call qword ptr [rip + __imp_GetTimeZoneInformationForYear]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 40
    ret
END(sys_zone_of_year)

// sys_isatty(rdi = fd) -> 1 if console, 0 otherwise
FN(sys_isatty)
    sub rsp, 56                     // 56+8 = 64 (16-aligned!), mode at [rsp+40]
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    lea rdx, [rsp + 40]
    call qword ptr [rip + __imp_GetConsoleMode]
    test eax, eax
    setne al
    movzx eax, al
    jmp 9f
8:  xor eax, eax
9:  add rsp, 56
    ret
END(sys_isatty)

// sys_columns(rdi = fd) -> console window width in columns, or -E_INVAL
FN(sys_columns)
    sub rsp, 72                     // 72+8 = 80 (16-aligned!), CSBI(22B) at [rsp+40..61]
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    lea rdx, [rsp + 40]
    call qword ptr [rip + __imp_GetConsoleScreenBufferInfo]
    test eax, eax
    jz 8f
    // srWindow: Left at +10 (i16), Right at +14 (i16)
    movsx eax, word ptr [rsp + 40 + 14]
    movsx ecx, word ptr [rsp + 40 + 10]
    sub eax, ecx
    inc eax
    cmp eax, 1
    jl 8f
    jmp 9f
8:  mov rax, -E_INVAL
9:  add rsp, 72
    ret
END(sys_columns)
// sys_rows(rdi = fd) -> and how many rows its window has
FN(sys_rows)
    sub rsp, 72
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    lea rdx, [rsp + 40]
    call qword ptr [rip + __imp_GetConsoleScreenBufferInfo]
    test eax, eax
    jz 8f
    // srWindow: Top at +12 (i16), Bottom at +16 (i16)
    movsx eax, word ptr [rsp + 40 + 16]
    movsx ecx, word ptr [rsp + 40 + 12]
    sub eax, ecx
    inc eax
    cmp eax, 1
    jl 8f
    jmp 9f
8:  mov rax, -E_INVAL
9:  add rsp, 72
    ret
END(sys_rows)

FN(sys_getpid)
    sub rsp, 40
    call qword ptr [rip + __imp_GetCurrentProcessId]
    mov eax, eax
    add rsp, 40
    ret
END(sys_getpid)

FN(sys_geteuid)
    mov eax, WIN_UID_VAL
    ret
END(sys_geteuid)

FN(sys_sleep)
    sub rsp, 40
    mov ecx, edi
    call qword ptr [rip + __imp_Sleep]
    xor eax, eax
    add rsp, 40
    ret
END(sys_sleep)

// ============================================================================
// Write, durability, filesystem mutations, self_exe, and OS randomness
// ============================================================================

// sys_pwrite(rdi = fd, rsi = buf, rdx = n, rcx = offset) -> bytes written or -errno
FN(sys_pwrite)
    CHANGES
    push rbx
    push r12
    push r13
    sub rsp, 96                     // 3 pushes(24)+96+8 = 128 (16-aligned!)
    // [rsp+48..79]: OVERLAPPED (32B), [rsp+80]: DWORD written
    mov rbx, rsi                    // buf
    mov r12, rdx                    // n
    mov r13, rcx                    // offset
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    test r12, r12
    jz 6f
    mov eax, 0x7fffffff
    cmp r12, rax
    cmova r12, rax
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    mov [rsp + 64], r13             // Offset (lo32) + OffsetHigh (hi32)
    mov qword ptr [rsp + 72], 0
    mov dword ptr [rsp + 80], 0
    mov rdx, rbx
    mov r8d, r12d
    lea r9, [rsp + 80]
    lea rax, [rsp + 48]
    mov [rsp + 32], rax
    call qword ptr [rip + __imp_WriteFile]
    test eax, eax
    jz 7f
    mov eax, [rsp + 80]
    jmp 9f
6:  xor eax, eax
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -9
9:  add rsp, 96
    pop r13
    pop r12
    pop rbx
    ret
END(sys_pwrite)

// sys_fsync(rdi = fd) -> 0 or -errno (directory handles are a no-op on Windows)
FN(sys_fsync)
    sub rsp, 40                     // 40+8 = 48 (16-aligned!)
    call rtw_fd_slot
    test rax, rax
    jz 8f
    test qword ptr [rax + FD_FLAGS], FDF_DIR
    jnz 6f
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz 8f
    cmp rcx, -1
    je 8f
    call qword ptr [rip + __imp_FlushFileBuffers]
    test eax, eax
    jz 7f
6:  xor eax, eax
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -9
9:  add rsp, 40
    ret
END(sys_fsync)

// sys_ftruncate(rdi = fd, rsi = size) -> 0 or -errno
FN(sys_ftruncate)
    CHANGES
    push rbx
    push r12
    sub rsp, 40                     // 2 pushes(16)+40+8 = 64 (16-aligned!)
    mov r12, rsi                    // size
    call rtw_fd_slot
    test rax, rax
    jz 8f
    mov rbx, [rax + FD_HANDLE]
    test rbx, rbx
    jz 8f
    cmp rbx, -1
    je 8f
    mov rcx, rbx
    mov rdx, r12                    // liDistanceToMove
    xor r8d, r8d                    // lpNewFilePointer = NULL
    xor r9d, r9d                    // FILE_BEGIN = 0
    call qword ptr [rip + __imp_SetFilePointerEx]
    test eax, eax
    jz 7f
    mov rcx, rbx
    call qword ptr [rip + __imp_SetEndOfFile]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -9
9:  add rsp, 40
    pop r12
    pop rbx
    ret
END(sys_ftruncate)

// rtw_move_file(rdi = old, rsi = new, edx = dwFlags) -> 0 or -errno
rtw_move_file:
    push rbx
    push r12
    sub rsp, 4152                   // 2 pushes(16)+4152+8 = 4176 (16-aligned!)
    // [rsp+48..2095]: wold[1024], [rsp+2096..4143]: wnew[1024]
    mov r12, rsi                    // new
    mov ebx, edx                    // dwFlags
    lea rsi, [rsp + 48]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    mov rdi, r12
    lea rsi, [rsp + 2096]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    lea rcx, [rsp + 48]
    lea rdx, [rsp + 2096]
    mov r8d, ebx
    call qword ptr [rip + __imp_MoveFileExW]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 4152
    pop r12
    pop rbx
    ret

FN(sys_rename)
    CHANGES
    mov edx, WIN_MOVEFILE_REPLACE_EXIST
    jmp rtw_move_file
END(sys_rename)

FN(sys_rename_ex)
    cmp rdx, RENAME_F_NOREPLACE
    jne 1f
    CHANGES
    xor edx, edx
    jmp rtw_move_file
1:  mov rax, -E_NOSYS
    ret
END(sys_rename_ex)

FN(sys_unlink)
    CHANGES
    sub rsp, 2104                   // 2104+8 = 2112 (16-aligned!), wpath at [rsp+48..2095]
    lea rsi, [rsp + 48]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    lea rcx, [rsp + 48]
    call qword ptr [rip + __imp_DeleteFileW]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 2104
    ret
END(sys_unlink)

FN(sys_mkdir)
    CHANGES
    sub rsp, 2104                   // 2104+8 = 2112 (16-aligned!), wpath at [rsp+48..2095]
    lea rsi, [rsp + 48]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    lea rcx, [rsp + 48]
    xor edx, edx                    // lpSecurityAttributes = NULL
    call qword ptr [rip + __imp_CreateDirectoryW]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 2104
    ret
END(sys_mkdir)

FN(sys_chmod)
    CHANGES
    push rbx
    sub rsp, 2112                   // 1 push(8)+2112+8 = 2128 (16-aligned!), wpath at [rsp+48..2095]
    mov rbx, rsi                    // mode
    lea rsi, [rsp + 48]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 9f
    lea rcx, [rsp + 48]
    call qword ptr [rip + __imp_GetFileAttributesW]
    cmp eax, -1                     // INVALID_FILE_ATTRIBUTES
    je 7f
    test ebx, 0200                  // owner writable?
    jz 1f
    and eax, ~WIN_FILE_ATTRIBUTE_READONLY
    jmp 2f
1:  or eax, WIN_FILE_ATTRIBUTE_READONLY
2:  lea rcx, [rsp + 48]
    mov edx, eax
    call qword ptr [rip + __imp_SetFileAttributesW]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 2112
    pop rbx
    ret
END(sys_chmod)

// sys_self_exe(rdi = buf, rsi = cap) -> byte length (NUL-terminated) or -errno
FN(sys_self_exe)
    push rbx
    push r12
    sub rsp, 2136                   // 2 pushes(16)+2136+8 = 2160 (16-aligned!), wbuf at [rsp+64..2111]
    mov rbx, rdi
    mov r12, rsi
    cmp r12, 2
    jb 6f
    xor ecx, ecx                    // hModule = NULL (current exe)
    lea rdx, [rsp + 64]
    mov r8d, 1024
    call qword ptr [rip + __imp_GetModuleFileNameW]
    test eax, eax
    jz 8f
    cmp eax, 1024
    jae 7f
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    lea r8, [rsp + 64]
    mov r9d, eax
    mov [rsp + 32], rbx
    lea eax, [r12d - 1]
    mov [rsp + 40], eax
    mov qword ptr [rsp + 48], 0
    mov qword ptr [rsp + 56], 0
    call qword ptr [rip + __imp_WideCharToMultiByte]
    test eax, eax
    jz 8f
    mov byte ptr [rbx + rax], 0
    jmp 9f
6:  mov rax, -E_INVAL
    jmp 9f
7:  mov rax, -36                    // -ENAMETOOLONG
    jmp 9f
8:  call rtw_last_errno
9:  add rsp, 2136
    pop r12
    pop rbx
    ret
END(sys_self_exe)

// sys_random(rdi = buf, rsi = n) -> 0 on success or -errno
FN(sys_random)
    sub rsp, 40                     // 40+8 = 48 (16-aligned!)
    test rsi, rsi
    jz 1f
    xor ecx, ecx                    // hAlgorithm = NULL
    mov rdx, rdi                    // pbBuffer
    mov r8d, esi                    // cbBuffer
    mov r9d, WIN_BCRYPT_SYS_RNG     // BCRYPT_USE_SYSTEM_PREFERRED_RNG
    call qword ptr [rip + __imp_BCryptGenRandom]
    test eax, eax
    jz 1f
    mov rax, -5                     // -EIO
    jmp 2f
1:  xor eax, eax
2:  add rsp, 40
    ret
END(sys_random)

// ============================================================================
// Pipes, polling, subprocesses (CreateProcessW with handle list, wait, kill)
// ============================================================================

// sys_pipe(rdi = int32_t fds[2]) -> 0 or -errno (non-inheritable anonymous pipe)
FN(sys_pipe)
    push rbx
    push r12
    push r13
    sub rsp, 64                     // 3 pushes(24)+64+8 = 96 (16-aligned!)
    // [rsp+32]: hRead, [rsp+40]: hWrite
    mov rbx, rdi                    // fds[2]
    lea rcx, [rsp + 32]             // hReadPipe
    lea rdx, [rsp + 40]             // hWritePipe
    xor r8d, r8d                    // lpPipeAttributes = NULL (not inheritable)
    mov r9d, 65536                  // nSize = 64 KiB (fits RUN_GIVE_MOST without blocking)
    call qword ptr [rip + __imp_CreatePipe]
    test eax, eax
    jz 7f
    call rtw_fd_alloc
    test rax, rax
    js 6f
    mov r12, rax                    // fd0 (read)
    mov rcx, r12
    shl rcx, 6
    lea rdx, [rip + rtw_fds]
    add rdx, rcx
    mov rax, [rsp + 32]
    mov [rdx + FD_HANDLE], rax
    mov qword ptr [rdx + FD_HFIND], 0
    mov qword ptr [rdx + FD_PATH], 0
    mov qword ptr [rdx + FD_FDATA], 0
    mov qword ptr [rdx + FD_FLAGS], FDF_USED | FDF_PIPE
    call rtw_fd_alloc
    test rax, rax
    js 5f
    mov r13, rax                    // fd1 (write)
    mov rcx, r13
    shl rcx, 6
    lea rdx, [rip + rtw_fds]
    add rdx, rcx
    mov rax, [rsp + 40]
    mov [rdx + FD_HANDLE], rax
    mov qword ptr [rdx + FD_HFIND], 0
    mov qword ptr [rdx + FD_PATH], 0
    mov qword ptr [rdx + FD_FDATA], 0
    mov qword ptr [rdx + FD_FLAGS], FDF_USED | FDF_PIPE
    cmp r12, 64
    jae 1f
    bts qword ptr [rip + SYM(rt_files)], r12
1:  cmp r13, 64
    jae 2f
    bts qword ptr [rip + SYM(rt_files)], r13
2:  mov [rbx], r12d
    mov [rbx + 4], r13d
    xor eax, eax
    jmp 9f
5:  mov r13, rax
    mov rcx, r12
    shl rcx, 6
    lea rdx, [rip + rtw_fds]
    mov qword ptr [rdx + rcx + FD_FLAGS], 0
    mov rax, r13
6:  mov r12, rax
    mov rcx, [rsp + 32]
    call qword ptr [rip + __imp_CloseHandle]
    mov rcx, [rsp + 40]
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, r12
    jmp 9f
7:  call rtw_last_errno
9:  add rsp, 64
    pop r13
    pop r12
    pop rbx
    ret
END(sys_pipe)

// sys_poll(rdi = struct pollfd *fds, rsi = uint64_t n, rdx = int64_t timeout_ms) -> ready count, 0 on timeout, or -errno
FN(sys_poll)
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 72                     // 6 pushes(48)+72+8 = 128 (16-aligned!)
    // [rsp+56]: DWORD avail, [rsp+64]: u64 deadline
    mov r12, rdi                    // fds
    mov r13, rsi                    // n
    mov r14, rdx                    // timeout_ms
    mov qword ptr [rsp + 64], 0
    test r14, r14
    jle .Lpl_loop
    call qword ptr [rip + __imp_GetTickCount64]
    add rax, r14
    mov [rsp + 64], rax

.Lpl_loop:
    xor r15d, r15d                  // ready = 0
    xor ebx, ebx                    // i = 0
.Lpl_each:
    cmp rbx, r13
    jae .Lpl_after
    lea rbp, [r12 + 8*rbx]          // &fds[i]
    mov word ptr [rbp + 6], 0       // revents = 0
    movsxd rdi, dword ptr [rbp]
    test rdi, rdi
    js .Lpl_next
    call rtw_fd_slot
    test rax, rax
    jz .Lpl_nval
    mov rcx, [rax + FD_HANDLE]
    test rcx, rcx
    jz .Lpl_nval
    cmp rcx, -1
    je .Lpl_nval
    mov [rsp + 48], rcx             // save handle
    call qword ptr [rip + __imp_GetFileType]
    cmp eax, WIN_FILE_TYPE_PIPE
    je .Lpl_pipe
    cmp eax, WIN_FILE_TYPE_CHAR
    je .Lpl_char
    // Disk / unknown: always ready
    mov word ptr [rbp + 6], 1       // POLLIN
    inc r15
    jmp .Lpl_next
.Lpl_pipe:
    mov dword ptr [rsp + 56], 0
    mov rcx, [rsp + 48]             // hNamedPipe
    xor edx, edx                    // lpBuffer = NULL
    xor r8d, r8d                    // nBufferSize = 0
    xor r9d, r9d                    // lpBytesRead = NULL
    lea rax, [rsp + 56]
    mov [rsp + 32], rax             // lpTotalBytesAvail
    mov qword ptr [rsp + 40], 0     // lpBytesLeftThisMessage
    call qword ptr [rip + __imp_PeekNamedPipe]
    test eax, eax
    jz .Lpl_pipe_err
    cmp dword ptr [rsp + 56], 0
    je .Lpl_next
    mov word ptr [rbp + 6], 1       // POLLIN
    inc r15
    jmp .Lpl_next
.Lpl_pipe_err:
    call qword ptr [rip + __imp_GetLastError]
    cmp eax, 109                    // ERROR_BROKEN_PIPE -> EOF
    je 1f
    cmp eax, 233                    // ERROR_PIPE_NOT_CONNECTED -> EOF
    je 1f
    mov word ptr [rbp + 6], 8       // POLLERR
    inc r15
    jmp .Lpl_next
1:  mov word ptr [rbp + 6], 16      // POLLHUP
    inc r15
    jmp .Lpl_next
.Lpl_char:
    mov rcx, [rsp + 48]
    xor edx, edx                    // timeout 0
    call qword ptr [rip + __imp_WaitForSingleObject]
    test eax, eax                   // WAIT_OBJECT_0
    jnz .Lpl_next
    mov word ptr [rbp + 6], 1       // POLLIN
    inc r15
    jmp .Lpl_next
.Lpl_nval:
    mov word ptr [rbp + 6], 32      // POLLNVAL
    inc r15
.Lpl_next:
    inc rbx
    jmp .Lpl_each

.Lpl_after:
    test r15, r15
    jnz .Lpl_ret
    test r14, r14
    jz .Lpl_ret                     // timeout_ms == 0 -> done
    js .Lpl_sleep                   // timeout_ms < 0 -> wait forever
    call qword ptr [rip + __imp_GetTickCount64]
    cmp rax, [rsp + 64]
    jae .Lpl_ret                    // expired
.Lpl_sleep:
    mov ecx, 1
    call qword ptr [rip + __imp_Sleep]
    jmp .Lpl_loop

.Lpl_ret:
    mov rax, r15
    add rsp, 72
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sys_poll)

// rtw_probe_wbuf(rdi = uint16_t *wbuf) -> rax = arena-copied uint16_t * if existing non-directory file, else 0
rtw_probe_wbuf:
    push rbx
    push r12
    sub rsp, 40                     // 2 pushes(16)+40+8 = 64 (16-aligned!)
    mov rbx, rdi
    mov rcx, rbx
    call qword ptr [rip + __imp_GetFileAttributesW]
    cmp eax, -1
    je 8f
    test eax, WIN_FILE_ATTRIBUTE_DIRECTORY
    jnz 8f
    xor ecx, ecx
1:  cmp word ptr [rbx + 2*rcx], 0
    je 2f
    inc rcx
    jmp 1b
2:  lea r12, [rcx + 1]
    lea rdi, [2*r12 + 2]
    call SYM(arena_alloc)
    xor ecx, ecx
3:  cmp rcx, r12
    jae 9f
    mov dx, [rbx + 2*rcx]
    mov [rax + 2*rcx], dx
    inc rcx
    jmp 3b
8:  xor eax, eax
9:  add rsp, 40
    pop r12
    pop rbx
    ret

// rtw_find_exe(rdi = const char *name, rsi = const char *const *envp) -> rax = uint16_t *wexe (arena) or -E_NOENT
// Searches explicit path or case-insensitive PATH= in envp (';'-separated), preferring .exe.
rtw_find_exe:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 3144                   // 6 pushes(48)+3144+8 = 3200 (16-aligned!)
    // [rsp+64..2111]: wbuf[1024], [rsp+2112..3135]: cand[1024]
    mov r12, rdi                    // name
    mov r13, rsi                    // envp
    test r12, r12
    jz .Lfe_noent
    cmp byte ptr [r12], 0
    je .Lfe_noent

    // Measure name; check has_sep (rbx bit 0) and has_dot_in_base (rbx bit 1)
    xor ebx, ebx
    xor r15d, r15d                  // name_len
1:  movzx eax, byte ptr [r12 + r15]
    test eax, eax
    jz 2f
    cmp eax, '/'
    je 11f
    cmp eax, '\\'
    je 11f
    cmp eax, ':'
    je 12f
    cmp eax, '.'
    jne 13f
    or ebx, 2
    jmp 13f
11: or ebx, 1
    and ebx, ~2
    jmp 13f
12: cmp r15, 1
    jne 13f
    or ebx, 1
    and ebx, ~2
13: inc r15
    jmp 1b

2:  test ebx, 1
    jz .Lfe_search_path
    // Explicit path: try verbatim, then + ".exe" if no dot in base
    mov rdi, r12
    lea rsi, [rsp + 64]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lfe_noent
    lea rdi, [rsp + 64]
    call rtw_probe_wbuf
    test rax, rax
    jnz .Lfe_ret
    test ebx, 2
    jnz .Lfe_noent
    cmp r15, 1015
    jae .Lfe_noent
    lea rdi, [rsp + 2112]
    xor ecx, ecx
21: cmp rcx, r15
    jae 22f
    mov al, [r12 + rcx]
    mov [rdi + rcx], al
    inc rcx
    jmp 21b
22: mov dword ptr [rdi + r15], 0x6578652E  // ".exe"
    mov byte ptr [rdi + r15 + 4], 0
    lea rsi, [rsp + 64]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lfe_noent
    lea rdi, [rsp + 64]
    call rtw_probe_wbuf
    test rax, rax
    jnz .Lfe_ret
    jmp .Lfe_noent

.Lfe_search_path:
    // Find case-insensitive "PATH=" in envp (fallback g_ctx.CTX_ENVP)
    test r13, r13
    jnz 3f
    lea rax, [rip + SYM(g_ctx)]
    mov r13, [rax + CTX_ENVP]
    test r13, r13
    jz .Lfe_noent
3:  mov r14, [r13]
    test r14, r14
    jz .Lfe_noent
    add r13, 8
    movzx eax, byte ptr [r14]
    or eax, 0x20
    cmp eax, 'p'
    jne 3b
    movzx eax, byte ptr [r14 + 1]
    or eax, 0x20
    cmp eax, 'a'
    jne 3b
    movzx eax, byte ptr [r14 + 2]
    or eax, 0x20
    cmp eax, 't'
    jne 3b
    movzx eax, byte ptr [r14 + 3]
    or eax, 0x20
    cmp eax, 'h'
    jne 3b
    cmp byte ptr [r14 + 4], '='
    jne 3b
    add r14, 5                      // p = PATH value

.Lfe_dir_loop:
    movzx eax, byte ptr [r14]
    test eax, eax
    jz .Lfe_noent
    // Extract segment up to ';' or NUL
    mov rbp, r14                    // seg start
    xor ecx, ecx                    // seg len
4:  movzx eax, byte ptr [r14 + rcx]
    test eax, eax
    jz 41f
    cmp eax, ';'
    je 41f
    inc rcx
    jmp 4b
41: lea r14, [r14 + rcx]
    cmp byte ptr [r14], ';'
    jne 42f
    inc r14
42: // Strip optional quotes around PATH segment
    test rcx, rcx
    jz .Lfe_dir_loop
    cmp byte ptr [rbp], '"'
    jne 43f
    inc rbp
    dec rcx
    test rcx, rcx
    jz .Lfe_dir_loop
43: cmp byte ptr [rbp + rcx - 1], '"'
    jne 44f
    dec rcx
    test rcx, rcx
    jz .Lfe_dir_loop
44: // Check cand length fits
    lea rax, [rcx + r15 + 8]
    cmp rax, 1020
    jae .Lfe_dir_loop
    // Build cand = dir + "\\" + name in [rsp+2112]
    lea rdi, [rsp + 2112]
    xor edx, edx
45: cmp rdx, rcx
    jae 46f
    mov al, [rbp + rdx]
    mov [rdi + rdx], al
    inc rdx
    jmp 45b
46: mov al, [rdi + rdx - 1]
    cmp al, '\\'
    je 47f
    cmp al, '/'
    je 47f
    mov byte ptr [rdi + rdx], '\\'
    inc rdx
47: xor ecx, ecx
48: cmp rcx, r15
    jae 49f
    mov al, [r12 + rcx]
    mov [rdi + rdx], al
    inc rdx
    inc rcx
    jmp 48b
49: mov byte ptr [rdi + rdx], 0
    mov rbp, rdx                    // base cand len (without .exe)
    // If name already has a dot, try verbatim first
    test ebx, 2
    jz 50f
    lea rdi, [rsp + 2112]
    lea rsi, [rsp + 64]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js 50f
    lea rdi, [rsp + 64]
    call rtw_probe_wbuf
    test rax, rax
    jnz .Lfe_ret
50: // Try + ".exe"
    lea rdi, [rsp + 2112]
    mov dword ptr [rdi + rbp], 0x6578652E  // ".exe"
    mov byte ptr [rdi + rbp + 4], 0
    lea rsi, [rsp + 64]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lfe_dir_loop
    lea rdi, [rsp + 64]
    call rtw_probe_wbuf
    test rax, rax
    jnz .Lfe_ret
    jmp .Lfe_dir_loop

.Lfe_noent:
    mov rax, -E_NOENT
.Lfe_ret:
    add rsp, 3144
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

// rtw_build_cmdline(rdi = const char *const *argv) -> rax = uint16_t *wcmd (arena), MSVC UCRT quoting rules
rtw_build_cmdline:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56                     // 6 pushes(48)+56+8 = 112 (16-aligned!)
    // [rsp+48]: max_arg_len + 4
    mov r12, rdi                    // argv
    xor ebx, ebx                    // argc
    xor ebp, ebp                    // sum_bytes
    xor r15d, r15d                  // max_bytes
1:  mov rcx, [r12 + 8*rbx]
    test rcx, rcx
    jz 2f
    xor edx, edx
11: cmp byte ptr [rcx + rdx], 0
    je 12f
    inc rdx
    jmp 11b
12: add ebp, edx
    cmp rdx, r15
    cmova r15, rdx
    inc rbx
    jmp 1b
2:  lea rax, [r15 + 4]
    mov [rsp + 48], rax
    // Allocate temp warg buf: (max_bytes + 4) * 2
    lea rdi, [2*rax + 8]
    call SYM(arena_alloc)
    mov r13, rax                    // warg
    // Allocate output wcmd buf: (sum*2 + argc*4 + 32) * 2
    lea rdi, [rbp + 2*rbx + 16]
    shl rdi, 2
    call SYM(arena_alloc)
    mov r14, rax                    // wcmd_base
    xor r15d, r15d                  // out_idx (in wchars)

    xor ebp, ebp                    // arg_i = 0
.Lbc_arg:
    cmp rbp, rbx
    jae .Lbc_done
    test rbp, rbp
    jz 3f
    mov word ptr [r14 + 2*r15], 0x0020  // ' '
    inc r15
3:  mov r8, [r12 + 8*rbp]
    cmp byte ptr [r8], 0
    je .Lbc_empty
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    // r8 = argv[i]
    mov r9d, -1
    mov [rsp + 32], r13
    mov rax, [rsp + 48]
    mov [rsp + 40], eax
    call qword ptr [rip + __imp_MultiByteToWideChar]
    test eax, eax
    jz .Lbc_empty
    lea ecx, [eax - 1]              // wlen (without NUL)
    jmp 4f
.Lbc_empty:
    xor ecx, ecx
4:  // Decide need_quote (dl): 1 if wlen == 0 or contains ' ', '\t', '"'
    xor edx, edx
    test ecx, ecx
    jnz 41f
    mov dl, 1
    jmp 45f
41: xor eax, eax
42: cmp eax, ecx
    jae 45f
    movzx r8d, word ptr [r13 + 2*rax]
    cmp r8d, 0x0020
    je 43f
    cmp r8d, 0x0009
    je 43f
    cmp r8d, 0x0022
    je 43f
    inc eax
    jmp 42b
43: mov dl, 1
45: test dl, dl
    jz 46f
    mov word ptr [r14 + 2*r15], 0x0022  // '"'
    inc r15
46: xor eax, eax                    // j = 0
    xor r9d, r9d                    // backslashes = 0
47: cmp eax, ecx
    jae 55f
    movzx r8d, word ptr [r13 + 2*rax]
    cmp r8d, 0x005C                 // '\\'
    jne 48f
    inc r9d
    mov word ptr [r14 + 2*r15], 0x005C
    inc r15
    jmp 54f
48: cmp r8d, 0x0022                 // '"'
    jne 52f
    // Emit r9d more '\\', then '\\', then '"'
49: test r9d, r9d
    jz 50f
    mov word ptr [r14 + 2*r15], 0x005C
    inc r15
    dec r9d
    jmp 49b
50: mov word ptr [r14 + 2*r15], 0x005C
    mov word ptr [r14 + 2*r15 + 2], 0x0022
    add r15, 2
    jmp 54f
52: xor r9d, r9d
    mov [r14 + 2*r15], r8w
    inc r15
54: inc eax
    jmp 47b
55: test dl, dl
    jz 58f
    // Double trailing backslashes before closing '"'
56: test r9d, r9d
    jz 57f
    mov word ptr [r14 + 2*r15], 0x005C
    inc r15
    dec r9d
    jmp 56b
57: mov word ptr [r14 + 2*r15], 0x0022
    inc r15
58: inc rbp
    jmp .Lbc_arg

.Lbc_done:
    mov word ptr [r14 + 2*r15], 0
    mov rax, r14
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

// rtw_build_env(rdi = const char *const *envp) -> rax = uint16_t *wenv (arena, double-NUL) or 0
rtw_build_env:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48                     // 5 pushes(40)+48+8 = 96 (16-aligned!)
    test rdi, rdi
    jz .Lbe_null
    mov r12, rdi                    // envp
    xor r13d, r13d                  // total bytes incl NULs
    xor ebx, ebx
1:  mov rcx, [r12 + 8*rbx]
    test rcx, rcx
    jz 2f
    xor edx, edx
11: inc rdx
    cmp byte ptr [rcx + rdx - 1], 0
    jne 11b
    add r13, rdx
    inc rbx
    jmp 1b
2:  lea rdi, [2*r13 + 8]
    call SYM(arena_alloc)
    mov r14, rax                    // base
    mov r15, rax                    // cur dst
    mov rbx, r13
    add rbx, 2                      // rem wchars
3:  mov r8, [r12]
    test r8, r8
    jz 4f
    add r12, 8
    mov ecx, WIN_CP_UTF8
    xor edx, edx
    mov r9d, -1
    mov [rsp + 32], r15
    mov [rsp + 40], ebx
    call qword ptr [rip + __imp_MultiByteToWideChar]
    test eax, eax
    jz 3b
    lea r15, [r15 + 2*rax]
    sub rbx, rax
    jmp 3b
4:  mov word ptr [r15], 0
    mov rax, r14
    jmp .Lbe_ret
.Lbe_null:
    xor eax, eax
.Lbe_ret:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

// sys_spawn(rdi = name, rsi = argv, rdx = envp, rcx = folder, r8 = const int32_t fds[3]) -> pid or -errno
FN(sys_spawn)
    CHANGES
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2488                   // 6 pushes(48)+2488+8 = 2544 (16-aligned!)
    // [rsp+0..79]:     Win64 shadow + CreateProcessW stack args 5..10
    // [rsp+80..191]:   STARTUPINFOEXW (112B)
    // [rsp+192..215]:  PROCESS_INFORMATION (24B)
    // [rsp+216..239]:  HANDLE dup_h[3]
    // [rsp+240..263]:  HANDLE hlist[3]
    // [rsp+264..271]:  SIZE_T attr_size
    // [rsp+272..279]:  void *attr_list
    // [rsp+280..287]:  wexe
    // [rsp+288..295]:  wcmd
    // [rsp+296..303]:  wenv
    // [rsp+304..311]:  wcwd
    // [rsp+312..319]:  fds ptr
    // [rsp+320..327]:  hlist_cnt
    // [rsp+328..335]:  proc_slot ptr
    // [rsp+336..2383]: wcwd_buf[1024]
    mov r12, rdi                    // name
    mov r13, rsi                    // argv
    mov r14, rdx                    // envp
    mov r15, rcx                    // folder
    mov [rsp + 312], r8             // fds
    mov qword ptr [rsp + 216], 0
    mov qword ptr [rsp + 224], 0
    mov qword ptr [rsp + 232], 0
    mov qword ptr [rsp + 272], 0
    mov qword ptr [rsp + 304], 0
    mov qword ptr [rsp + 320], 0

    // Reserve a free slot in rtw_procs
    lea rax, [rip + rtw_procs]
    xor ecx, ecx
1:  cmp ecx, PROC_CAP
    jae .Lsp_mproc
    cmp qword ptr [rax + PROC_HANDLE], 0
    je 2f
    add rax, PROC_SIZE
    inc ecx
    jmp 1b
2:  mov [rsp + 328], rax

    // 1. Resolve executable via PATH
    mov rdi, r12
    mov rsi, r14
    call rtw_find_exe
    test rax, rax
    js .Lsp_ret
    mov [rsp + 280], rax

    // 2. Build MSVC-quoted UTF-16 command line and UTF-16 environment block
    mov rdi, r13
    call rtw_build_cmdline
    mov [rsp + 288], rax
    mov rdi, r14
    call rtw_build_env
    mov [rsp + 296], rax

    // 3. Optional working directory
    test r15, r15
    jz 3f
    cmp byte ptr [r15], 0
    je 3f
    mov rdi, r15
    lea rsi, [rsp + 336]
    mov edx, 1024
    call rtw_utf8_to_wpath
    test rax, rax
    js .Lsp_ret
    lea rax, [rsp + 336]
    mov [rsp + 304], rax

3:  // 4. Duplicate only the three standard handles as inheritable into dup_h[0..2] & hlist[]
    xor ebx, ebx                    // k = 0..2
    xor ebp, ebp                    // hlist_cnt = 0
.Lsp_dup_loop:
    cmp ebx, 3
    jae .Lsp_init_si
    mov rax, [rsp + 312]
    movsxd rdi, dword ptr [rax + 4*rbx]
    test rdi, rdi
    cmovs rdi, rbx                  // -1 (RUN_SAME) -> inherit our stdio k
    call rtw_fd_slot
    test rax, rax
    jz .Lsp_dup_next
    mov rdx, [rax + FD_HANDLE]
    test rdx, rdx
    jz .Lsp_dup_next
    cmp rdx, -1
    je .Lsp_dup_next
    mov rcx, -1                     // GetCurrentProcess()
    // rdx = src_h
    mov r8, -1                      // GetCurrentProcess()
    lea r9, [rsp + 216 + 8*rbx]     // &dup_h[k]
    mov dword ptr [rsp + 32], 0     // dwDesiredAccess
    mov dword ptr [rsp + 40], 1     // bInheritHandle = TRUE
    mov dword ptr [rsp + 48], WIN_DUP_SAME_ACCESS
    call qword ptr [rip + __imp_DuplicateHandle]
    test eax, eax
    jz .Lsp_dup_next
    mov rax, [rsp + 216 + 8*rbx]
    mov [rsp + 240 + 8*rbp], rax    // hlist[hlist_cnt++]
    inc rbp
.Lsp_dup_next:
    inc ebx
    jmp .Lsp_dup_loop

.Lsp_init_si:
    mov [rsp + 320], rbp
    // Zero STARTUPINFOEXW (112B) + PROCESS_INFORMATION (24B) = 136B (17 qwords)
    xor eax, eax
    mov ecx, 17
4:  mov [rsp + 80 + 8*rcx - 8], rax
    dec ecx
    jnz 4b
    mov dword ptr [rsp + 80], 112   // cb = sizeof(STARTUPINFOEXW)
    mov dword ptr [rsp + 140], WIN_STARTF_USESTDHANDLES
    mov rax, [rsp + 216]
    mov [rsp + 160], rax            // hStdInput
    mov rax, [rsp + 224]
    mov [rsp + 168], rax            // hStdOutput
    mov rax, [rsp + 232]
    mov [rsp + 176], rax            // hStdError

    // 5. Build PROC_THREAD_ATTRIBUTE_HANDLE_LIST if hlist_cnt > 0
    test rbp, rbp
    jz .Lsp_create
    mov qword ptr [rsp + 264], 0
    xor ecx, ecx
    mov edx, 1
    xor r8d, r8d
    lea r9, [rsp + 264]
    call qword ptr [rip + __imp_InitializeProcThreadAttributeList]
    mov rdi, [rsp + 264]
    test rdi, rdi
    jz .Lsp_err_clean
    call SYM(arena_alloc)
    mov [rsp + 272], rax            // attr_list
    mov rcx, rax
    mov edx, 1
    xor r8d, r8d
    lea r9, [rsp + 264]
    call qword ptr [rip + __imp_InitializeProcThreadAttributeList]
    test eax, eax
    jz .Lsp_err_clean
    mov rcx, [rsp + 272]
    xor edx, edx
    mov r8d, WIN_PROC_ATTR_HLIST
    lea r9, [rsp + 240]             // &hlist[0]
    lea rax, [8*rbp]
    mov [rsp + 32], rax             // cbSize
    mov qword ptr [rsp + 40], 0
    mov qword ptr [rsp + 48], 0
    call qword ptr [rip + __imp_UpdateProcThreadAttribute]
    test eax, eax
    jz .Lsp_err_clean
    mov rax, [rsp + 272]
    mov [rsp + 184], rax            // siex.lpAttributeList

.Lsp_create:
    mov rcx, [rsp + 280]            // lpApplicationName = wexe
    mov rdx, [rsp + 288]            // lpCommandLine = wcmd
    xor r8d, r8d                    // lpProcessAttributes
    xor r9d, r9d                    // lpThreadAttributes
    xor eax, eax
    mov r10d, WIN_CREATE_UNICODE_ENV
    cmp qword ptr [rsp + 320], 0
    je 5f
    mov eax, 1                      // bInheritHandles = TRUE
    or r10d, WIN_EXT_STARTUPINFO
5:  mov [rsp + 32], eax
    mov [rsp + 40], r10d            // dwCreationFlags
    mov rax, [rsp + 296]
    mov [rsp + 48], rax             // lpEnvironment
    mov rax, [rsp + 304]
    mov [rsp + 56], rax             // lpCurrentDirectory
    lea rax, [rsp + 80]
    mov [rsp + 64], rax             // lpStartupInfo
    lea rax, [rsp + 192]
    mov [rsp + 72], rax             // lpProcessInformation
    call qword ptr [rip + __imp_CreateProcessW]
    test eax, eax
    jz .Lsp_err_clean

    // Record child process & close thread handle
    mov rcx, [rsp + 200]            // hThread
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, [rsp + 328]            // proc_slot
    mov ecx, [rsp + 208]            // dwProcessId
    mov [rax + PROC_PID], rcx
    mov rdx, [rsp + 192]            // hProcess
    mov [rax + PROC_HANDLE], rdx
    mov rbx, rcx                    // return value = pid (> 0)
    jmp .Lsp_cleanup

.Lsp_err_clean:
    call rtw_last_errno
    mov rbx, rax
.Lsp_cleanup:
    mov rcx, [rsp + 272]
    test rcx, rcx
    jz 6f
    call qword ptr [rip + __imp_DeleteProcThreadAttributeList]
6:  xor ebp, ebp
61: cmp ebp, 3
    jae 63f
    mov rcx, [rsp + 216 + 8*rbp]
    test rcx, rcx
    jz 62f
    call qword ptr [rip + __imp_CloseHandle]
62: inc ebp
    jmp 61b
63: mov rax, rbx
    jmp .Lsp_ret
.Lsp_mproc:
    mov rax, -11                    // -EAGAIN
.Lsp_ret:
    add rsp, 2488
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sys_spawn)

// rtw_proc_slot(rdi = pid) -> rax = slot ptr or 0 (leaf)
rtw_proc_slot:
    test rdi, rdi
    jle 2f
    lea rax, [rip + rtw_procs]
    xor ecx, ecx
1:  cmp ecx, PROC_CAP
    jae 2f
    cmp qword ptr [rax + PROC_HANDLE], 0
    je 15f
    cmp [rax + PROC_PID], rdi
    je 3f
15: add rax, PROC_SIZE
    inc ecx
    jmp 1b
2:  xor eax, eax
3:  ret

// sys_wait(rdi = pid, rsi = int32_t *status, rdx = how) -> pid, 0 if WAIT_NOHANG & running, or -errno
FN(sys_wait)
    push rbx
    push r12
    push r13
    sub rsp, 48                     // 3 pushes(24)+48+8 = 80 (16-aligned!), [rsp+36]: DWORD code
    mov r12, rsi                    // status ptr
    mov r13, rdx                    // how
    call rtw_proc_slot
    test rax, rax
    jz 8f
    mov rbx, rax                    // slot
    mov rcx, [rbx + PROC_HANDLE]
    mov edx, 0xFFFFFFFF             // INFINITE
    test r13d, WAIT_NOHANG
    jz 1f
    xor edx, edx                    // 0 ms
1:  call qword ptr [rip + __imp_WaitForSingleObject]
    cmp eax, WIN_WAIT_TIMEOUT
    je 5f
    test eax, eax                   // WAIT_OBJECT_0
    jnz 7f
    mov dword ptr [rsp + 36], 0
    mov rcx, [rbx + PROC_HANDLE]
    lea rdx, [rsp + 36]
    call qword ptr [rip + __imp_GetExitCodeProcess]
    test r12, r12
    jz 3f
    mov eax, [rsp + 36]
    test eax, eax
    jz 2f
    and eax, 0xFF
    mov ecx, 1
    cmove eax, ecx
    shl eax, 8
2:  mov [r12], eax
3:  mov rcx, [rbx + PROC_HANDLE]
    call qword ptr [rip + __imp_CloseHandle]
    mov rax, [rbx + PROC_PID]
    mov qword ptr [rbx + PROC_HANDLE], 0
    mov qword ptr [rbx + PROC_PID], 0
    jmp 9f
5:  xor eax, eax
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -10                    // -ECHILD
9:  add rsp, 48
    pop r13
    pop r12
    pop rbx
    ret
END(sys_wait)

// sys_kill(rdi = pid, rsi = signal) -> 0 or -errno
FN(sys_pipe_signal)                // there is no such signal: a write that nobody reads gives -EPIPE
    ret
END(sys_pipe_signal)

FN(sys_kill)
    sub rsp, 40                     // 40+8 = 48 (16-aligned!)
    call rtw_proc_slot
    test rax, rax
    jz 8f
    mov rcx, [rax + PROC_HANDLE]
    mov edx, 1                      // uExitCode = 1
    call qword ptr [rip + __imp_TerminateProcess]
    test eax, eax
    jz 7f
    xor eax, eax
    jmp 9f
7:  call rtw_last_errno
    jmp 9f
8:  mov rax, -3                     // -ESRCH
9:  add rsp, 40
    ret
END(sys_kill)

// ============================================================================
// Not yet ported on Windows: return -E_NOSYS (never pretend!)
// ============================================================================
.macro STUB_NOSYS name
FN(\name)
    mov rax, -E_NOSYS
    ret
END(\name)
.endm

STUB_NOSYS sys_symlink

NOTE_STACK
