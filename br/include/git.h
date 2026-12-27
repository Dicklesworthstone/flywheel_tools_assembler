/* git.h: for git.S, and what git says of a tracker's history. */
#ifndef BR_GIT_H
#define BR_GIT_H

/* How git_run starts git: as Rust's Command does it for */
#define GIT_SPAWN 0        /* spawn: it has our standard input, and what it writes is read */
#define GIT_OUTPUT 1       /* output: it has none */
#define GIT_STATUS 2       /* status: it has ours, and what it writes is lost */

/* ACTIVITY: what `br stats` says of the last hours. u64 each, in the order of its JSON */
#define AC_HOURS 0
#define AC_COMMITS 8
#define AC_CREATED 16
#define AC_CLOSED 24
#define AC_UPDATED 32
#define AC_REOPENED 40
#define AC_TOTAL 48
#define AC_SIZE 64

#endif
