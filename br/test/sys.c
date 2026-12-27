/* sys.c: the system calls of rt.S that a write needs, on a file in the folder that is the first argument. Prints what is wrong, and ends with how many.
 * Linked with rt.S in place of a libc: br_main is the start. */
#include "api.h"
#include "sysdef.h"

static uint64_t bad;
static void want(const char *what, int64_t got, int64_t wanted) {
    if (got == wanted) return;
    uint64_t n = 0;
    while (what[n]) n++;
    write_all(2, (const uint8_t *)what, n);
    write_all(2, (const uint8_t *)" is wrong\n", 10);
    bad++;
}
static uint32_t mode_of(const uint8_t *st) { return *(const uint16_t *)(st + STAT_MODE_OFF) & 0777; }

int64_t br_main(void) {
    extern uint8_t g_ctx[];
    const char *folder = (*(char ***)(g_ctx + CTX_ARGV))[1];
    char a[512], b[512], d[512];
    uint64_t n = 0;
    for (; folder[n]; n++) a[n] = b[n] = d[n] = folder[n];
    a[n] = b[n] = d[n] = '/';
    a[n + 1] = 'a', b[n + 1] = 'b', d[n + 1] = 'd';
    a[n + 2] = b[n + 2] = d[n + 2] = 0;
    _Alignas(16) uint8_t st[256], p[64], q[64];
    want("stat of nothing", sys_stat(a, st), -E_NOENT);
    int64_t one = sys_open(a, O_RDWR | O_CREAT | O_EXCL, 0600), two;
    want("open anew", one >= 0, 1);
    want("open anew again", sys_open(a, O_RDWR | O_CREAT | O_EXCL, 0600), -E_EXIST);
    want("random", sys_random(p, 64), 0);
    want("pwrite", sys_pwrite(one, p, 64, 5000000000), 64);
    want("pread", sys_pread(one, q, 64, 5000000000), 64);
    for (int i = 0; i < 64; i++) if (p[i] != q[i]) { want("what pread gives", 1, 0); break; }
    want("fstat", sys_fstat(one, st), 0);
    want("size", *(int64_t *)(st + STAT_SIZE_OFF), 5000000064);
    want("ftruncate", sys_ftruncate(one, 100), 0);
    want("fsync", sys_fsync(one), 0);
    want("chmod", sys_chmod(a, 0640), 0);
    want("stat", sys_stat(a, st), 0);
    want("size after ftruncate", *(int64_t *)(st + STAT_SIZE_OFF), 100);
    want("mode", mode_of(st), 0640);
    two = sys_open(a, O_RDWR, 0);
    want("flock", sys_flock(one, LOCK_EX | LOCK_NB), 0);
    want("flock of another", sys_flock(two, LOCK_SH | LOCK_NB), -E_WOULDBLOCK);
    want("flock given back", sys_flock(one, LOCK_UN), 0);
    want("flock of another then", sys_flock(two, LOCK_SH | LOCK_NB), 0);
    want("flock given back too", sys_flock(two, LOCK_UN), 0);      /* on macOS a flock and a range lock of one file see each other */
    want("range lock", sys_range_lock(one, F_WRLCK, 120, 8), 0);
    want("range lock given back", sys_range_lock(one, F_UNLCK, 120, 8), 0);
    want("range lock without a file", sys_range_lock(99, F_RDLCK, 0, 1), -9);
    want("rename", sys_rename(a, b), 0);
    want("rename of nothing", sys_rename(a, b), -E_NOENT);
    want("mkdir", sys_mkdir(d, 0755), 0);
    want("mkdir again", sys_mkdir(d, 0755), -E_EXIST);
    want("readlink of a file", sys_readlink(b, (char *)q, 64), -22);
    want("unlink", sys_unlink(b), 0);
    want("unlink again", sys_unlink(b), -E_NOENT);
    want("getpid", sys_getpid() > 1, 1);
    uint64_t from[2], to[2];
    sys_clock(from);
    want("sleep", sys_sleep(1100), 0);
    sys_clock(to);
    int64_t ms = (int64_t)(to[0] - from[0]) * 1000 + ((int64_t)to[1] - (int64_t)from[1]) / 1000000;
    want("how long it slept", ms >= 1100 && ms < 3000, 1);
    return (int64_t)bad;
}
