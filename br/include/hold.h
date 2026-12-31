/* hold.h: lock handles, kinds, and file helpers (lane 2: file.S).
 * Usable from both .S (offsets and constants) and .c (struct HOLD and prototypes). */
#ifndef BR_HOLD_H
#define BR_HOLD_H

#include "layout.h"

/* ---- Lock kind bits for hold_take(setup, kind, out)
 * kind == 0 uses the default write lock set:
 *   with --no-db (F_NO_DB): HOLD_WRITE | HOLD_DB | HOLD_JSONL
 *   otherwise:              HOLD_WRITE | HOLD_DB | HOLD_JSONL | HOLD_OPENERS_EX
 */
#define HOLD_WRITE       1    /* .beads/.write.lock (LOCK_EX) */
#define HOLD_DB          2    /* .beads/.br-db-write-<hash>.lock (LOCK_EX) */
#define HOLD_JSONL       4    /* .beads/.br-jsonl-write-<hash>.lock (LOCK_EX) */
#define HOLD_OPENERS_SH  8    /* .beads/.br-db-openers-<hash>.lock (LOCK_SH, 5000ms wait) */
#define HOLD_OPENERS_EX  16   /* .transition.lock + .br-db-openers-<hash>.lock (LOCK_EX, --lock-timeout wait) */
#define HOLD_SYNC        32   /* .beads/.sync.lock (LOCK_EX, symlinks followed per S13.7.2) */
#define HOLD_ADD         64   /* keep already-held fds in *out and acquire additional locks */
#define HOLD_USE_TIMEOUT 128  /* use out->timeout_ms as set by caller instead of argv / default 30000ms */

#ifdef OS_WIN
#define HOLD_OPENERS_TRY 0    /* there every commit is a new file, which needs the lease alone */
#else
#define HOLD_OPENERS_TRY 256  /* with HOLD_OPENERS_EX: if it isn't free at once, HOLD_OPENERS_SH in its place, as br does it. Who has it may be waiting for a lock of ours */
#endif
#define HOLD_TWO         (HOLD_WRITE | HOLD_DB)
#define HOLD_THREE       (HOLD_WRITE | HOLD_DB | HOLD_JSONL)
#define HOLD_NO_DB       (HOLD_WRITE | HOLD_DB | HOLD_JSONL)
#define HOLD_ALL_WRITE   (HOLD_WRITE | HOLD_DB | HOLD_JSONL | HOLD_OPENERS_EX)

/* ---- HOLD struct offsets (128 bytes) */
#define H_FD_WRITE       0    /* int64_t: fd of .write.lock, or -1 */
#define H_FD_DB          8    /* int64_t: fd of .br-db-write-<hash>.lock, or -1 */
#define H_FD_JSONL       16   /* int64_t: fd of .br-jsonl-write-<hash>.lock, or -1 */
#define H_FD_OPENERS     24   /* int64_t: fd of .br-db-openers-<hash>.lock, or -1 */
#define H_FD_TRANSITION  32   /* int64_t: fd of .br-db-openers-<hash>.transition.lock, or -1 */
#define H_FD_SYNC        40   /* int64_t: fd of .sync.lock, or -1 */
#define H_HELD           48   /* uint64_t: bitmask of HOLD_* currently held */
#define H_TIMEOUT_MS     56   /* uint64_t: lock timeout in ms (default 30000) */
#define H_CANON_DIR      64   /* STR (16 bytes): canonical path of .beads (NUL-terminated) */
#define H_OPENERS_PATH   80   /* STR (16 bytes): canonical path of .br-db-openers-<hash>.lock (NUL-terminated) */
#define H_FLAGS          96   /* uint64_t: HF_* */
#define HF_NO_TRANSITION 1    /* the exclusive openers' lock without .transition.lock, where br leaves none behind; set between two calls of hold_take */
#define H_SIZE           128

#ifndef __ASSEMBLER__
#include "api.h"

struct HOLD {
    int64_t fd_write;
    int64_t fd_db;
    int64_t fd_jsonl;
    int64_t fd_openers;
    int64_t fd_transition;
    int64_t fd_sync;
    uint64_t held;
    uint64_t timeout_ms;
    STR canon_dir;
    STR openers_path;
    uint64_t flags;
    uint64_t _pad[3];
};

/* Additional helpers offered by file.S alongside api.h's prototypes */
int64_t file_put_mode(const char *path, const uint8_t *p, uint64_t n, uint64_t mode);
int64_t file_canon_dir(const char *path, STR *out);

#endif /* !__ASSEMBLER__ */
#endif /* BR_HOLD_H */
