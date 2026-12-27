/* spawn.c: run_program of spawn.S, with sh and a few of its friends. The first argument is a new folder. Prints what is wrong, and ends with how many.
 * Linked with rt.S and spawn.S in place of a libc: br_main is the start. */
#include "api.h"
#include "layout.h"
#include "sysdef.h"

typedef struct {
    const char *name;
    const char *const *argv, *const *envp;
    const char *folder;
    uint32_t in, out, err, pad;
    uint64_t limit;
    const uint8_t *said;
    uint64_t nsaid, room;
    const uint8_t *complained;
    uint64_t ncomplained, room2;
    int64_t status, why, pad2;
} RUNS;
_Static_assert(sizeof(RUNS) == RUN_SIZE && __builtin_offsetof(RUNS, limit) == RUN_LIMIT && __builtin_offsetof(RUNS, said) == RUN_SAID
               && __builtin_offsetof(RUNS, complained) == RUN_COMPLAINED && __builtin_offsetof(RUNS, why) == RUN_WHY, "layout.h");

void *memset(void *p, int c, unsigned long n) { for (unsigned long i = 0; i < n; i++) ((volatile uint8_t *)p)[i] = (uint8_t)c; return p; }
void *memcpy(void *p, const void *q, unsigned long n) { for (unsigned long i = 0; i < n; i++) ((volatile uint8_t *)p)[i] = ((const uint8_t *)q)[i]; return p; }
const char *env_find(const char *name) {             /* as in main.S */
    extern uint8_t g_ctx[];
    for (const char *const *v = *(const char *const **)(g_ctx + CTX_ENVP); *v; v++) {
        uint64_t i = 0;
        while (name[i] && name[i] == (*v)[i]) i++;
        if (!name[i]) return *v + i;
    }
    return 0;
}
void log_given(void) {}                              /* as in a program that nobody asked for a log */

static uint64_t bad;
static uint64_t length(const char *p) {
    uint64_t n = 0;
    while (p[n]) n++;
    return n;
}
static void want(const char *what, int64_t got, int64_t wanted) {
    if (got == wanted) return;
    write_all(2, (const uint8_t *)what, length(what));
    write_all(2, (const uint8_t *)" is wrong\n", 10);
    bad++;
}
static int same(const uint8_t *p, uint64_t n, const char *text) {
    if (n != length(text)) return 0;
    for (uint64_t i = 0; i < n; i++) if (p[i] != (uint8_t)text[i]) return 0;
    return 1;
}

static RUNS run;
static int64_t shell(const char *line) {
    static const char *argv[4];
    argv[0] = "sh", argv[1] = "-c", argv[2] = line, argv[3] = 0;
    run = (RUNS){"sh", argv, 0, 0, RUN_NOTHING, RUN_READ, RUN_READ, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    return run_program(&run);
}

int64_t br_main(void) {
    extern uint8_t g_ctx[];
    const char *folder = (*(char ***)(g_ctx + CTX_ARGV))[1];
    want("echo", shell("echo one; echo two >&2; exit 3"), 0);
    want("echo's output", same(run.said, run.nsaid, "one\n"), 1);
    want("echo's complaint", same(run.complained, run.ncomplained, "two\n"), 1);
    want("echo's status", run.status, 3);

    want("much on both", shell("head -c 3000000 /dev/zero >&2 & head -c 5000001 /dev/zero; wait"), 0);
    want("much: output", run.nsaid, 5000001);
    want("much: complaint", run.ncomplained, 3000000);
    uint64_t sum = 0;
    for (uint64_t i = 0; i < run.nsaid; i++) sum |= run.said[i];
    want("much: what", sum, 0);
    want("numbers", shell("i=0; while [ $i -lt 40000 ]; do echo $i; i=$((i+1)); done"), 0);
    uint64_t at = 0;
    for (uint64_t i = 0; i < 40000; i++) {
        uint64_t v = 0;
        while (at < run.nsaid && run.said[at] != '\n') v = v * 10 + run.said[at++] - '0';
        at++;
        if (v != i) { want("numbers: one of them", 1, 0); break; }
    }
    want("numbers: how many", at, run.nsaid);

    want("a signal", shell("kill -9 $$"), 0);
    want("a signal's status", run.status, -9);
    want("nothing to read", shell("cat; exit 0"), 0);
    want("nothing to read: output", run.nsaid, 0);
    want("a closed pipe ends it", shell("sh -c 'sleep 0.2; echo x; echo x; exit 7' | true; sh -c 'kill -13 $$; exit 8'; echo $?"), 0);
    want("a closed pipe: status", same(run.said, run.nsaid, "141\n"), 1);

    static const char *argv[] = {"x", 0};
    run = (RUNS){"no-such-program-here", argv, 0, 0, 1, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    want("no program", run_program(&run), 1);
    want("no program: why", run.why, E_NOENT);
    run.name = "/etc/hosts";
    want("not to be run", run_program(&run), 1);
    want("not to be run: why", run.why, E_ACCES);
    run.name = "/etc/hosts/x";
    want("no folder in the path", run_program(&run), 1);
    want("no folder in the path: why", run.why, E_NOTDIR);
    run.name = "";
    want("no name", run_program(&run), 1);
    want("no name: why", run.why, E_NOENT);

    static const char *pwd[] = {"sh", "-c", "pwd", 0};
    run = (RUNS){"/bin/sh", pwd, 0, folder, 1, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    want("in a folder", run_program(&run), 0);
    want("in a folder: which", run.nsaid && run.said[run.nsaid - 1] == '\n' && run.nsaid == length(folder) + 1, 1);
    run.folder = "/no/such/folder";
    want("in no folder", run_program(&run), 1);
    want("in no folder: why", run.why, E_NOENT);

    static const char *envp[] = {"PATH=/nowhere", "A=b c", 0}, *echo[] = {"sh", "-c", "echo \"$A,$B\"", 0};
    run = (RUNS){"sh", echo, envp, 0, 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    want("other variables, and our PATH", run_program(&run), 0);
    want("other variables: output", same(run.said, run.nsaid, "b c,\n"), 1);

    want("files", shell("ls /dev/fd"), 0);           /* the same ones, whatever we opened since */
    const uint8_t *files = run.said;
    uint64_t nfiles = run.nsaid;
    int64_t open = sys_open("/dev/null", O_RDONLY, 0);
    int32_t ends[2];
    want("a pipe", sys_pipe(ends), 0);
    want("files again", shell("ls /dev/fd"), 0);
    want("our files aren't there", nfiles == run.nsaid && nfiles, 1);
    for (uint64_t i = 0; i < nfiles && i < run.nsaid; i++) if (files[i] != run.said[i]) { want("our files", 1, 0); break; }
    want("open", open >= 3, 1);

    static const char *slow[] = {"sleep", "20", 0}, *fast[] = {"sleep", "0.05", 0};
    uint64_t from[2], to[2];
    run = (RUNS){"sleep", slow, 0, 0, 1, 2, 2, 0, 200, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    sys_clock(from);
    want("too slow", run_program(&run), 2);
    sys_clock(to);
    want("too slow: soon over", to[0] - from[0] <= 2, 1);
    run.argv = fast, run.limit = 10000;
    want("fast enough", run_program(&run), 0);
    want("fast enough: status", run.status, 0);
    run.out = run.err = 1, run.limit = 200, run.argv = slow;
    want("too slow without pipes", run_program(&run), 2);
    for (int i = 0; i < 60; i++) if (shell("exit 5") || run.status != 5) { want("many", 1, 0); break; }
    return (int64_t)bad;
}
