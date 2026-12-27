/* handlers.h: the commands that are native, for both machines. One line each: HANDLER(id, "first word", function).
 * The function takes nothing (g_ctx has the line), and returns a status or NOT_MINE. */
HANDLER(version_flag, "--version", cmd_version_flag)
HANDLER(version_short, "-V", cmd_version_flag)
#if defined(__aarch64__)   /* x86-64 has none of these yet */
HANDLER(ready, "ready", cmd_ready)
HANDLER(blocked, "blocked", cmd_blocked)
HANDLER(show, "show", cmd_show)
HANDLER(list, "list", cmd_list)
HANDLER(dep, "dep", cmd_dep)
HANDLER(search,"search", cmd_search)
HANDLER(comments,"comments", cmd_comments)
HANDLER(comment, "comment", cmd_comments)
#endif
