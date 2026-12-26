// cmd_version.S (arm64): `br --version` and `br -V`. clap prints it and stops, whatever follows.
#include "asm.h"
#include "layout.h"

RODATA
TEXT_LIT version, "br 0.7.6\n"

TEXT

FN(cmd_version_flag)
    ENTER 16
    ADDR x0, version
    mov x1, #version_len
    bl SYM(out_bytes)
    mov x0, #0
    LEAVE 16
END(cmd_version_flag)

NOTE_STACK
