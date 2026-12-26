// cmd_version.S (x86-64): `br --version` and `br -V`. clap prints it and stops, whatever follows.
#include "asm.h"
#include "layout.h"

RODATA
TEXT_LIT version, "br 0.7.6\n"

TEXT

FN(cmd_version_flag)
    sub rsp, 8
    lea rdi, [rip + version]
    mov esi, offset version_len
    call SYM(out_bytes)
    xor eax, eax
    add rsp, 8
    ret
END(cmd_version_flag)

NOTE_STACK
