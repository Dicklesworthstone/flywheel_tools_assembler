"""environment.py SEED COUNT FILE..: lines of other files again, each with one to three variables set that br, its libraries or its settings look at"""
import random, shlex, sys
R = random.Random(int(sys.argv[1])); L = []
V = {"NO_COLOR": ["1", "", "0"], "TERM": ["dumb", "xterm-256color", "", "linux"], "COLORTERM": ["truecolor", "24bit", ""], "CLICOLOR": ["0", "1"], "CLICOLOR_FORCE": ["1", "0"], "FORCE_COLOR": ["1", "0", "3"],
     "COLUMNS": ["60", "30", "abc", "0", "200"], "LINES": ["5"], "LANG": ["C", "de_DE.UTF-8"], "LC_ALL": ["C", "tr_TR.UTF-8"], "TZ": ["America/New_York", "Asia/Kolkata", "UTC", "nonsense", ""], "TOON_STATS": ["1", ""],
     "TOON_DEFAULT_FORMAT": ["toon", "json", "x"], "BR_OUTPUT_FORMAT": ["json", "toon", "text", "JSON", "bad", "", "csv"], "BR_SESSION": ["s1", ""], "BR_HISTORY_MIN_INTERVAL_SECS": ["0", "x", "100000"],
     "BR_HISTORY_MAX_BYTES": ["10", "x", "0"], "BR_HARNESS": ["cc", ""], "BR_MODEL": ["m1", ""], "BR_AGENT_NAME": ["Ann", ""], "BR_DISABLE_READ_ONLY_FAST_OPEN": ["1", "0"], "BR_DISABLE_PARALLEL_JSONL_EXPORT": ["1"],
     "BR_STARTUP_CACHE": ["1", "0"], "BR_DOCTOR_STALE_LOCK_THRESHOLD_SECS": ["1", "x"], "BEADS_FLUSH_DEBOUNCE": ["5s", "x"], "BEADS_AUTO_START_DAEMON": ["false", "1"], "BEADS_IDENTITY": ["joe", ""],
     "BEADS_REMOTE_SYNC_INTERVAL": ["1m"], "BEADS_NO_DB": ["1", "false"], "BD_NO_DB": ["1", "true", "0", "x"], "BD_JSON": ["1", "true"], "BD_NO_AUTO_FLUSH": ["true", "1", "no"], "BD_NO_AUTO_IMPORT": ["true"],
     "BD_NO_DAEMON": ["1"], "BD_LOCK_TIMEOUT": ["10", "x", "-1"], "BD_DEFAULT_PRIORITY": ["1", "P0", "9", "x"], "BD_DEFAULT_TYPE": ["bug", "Zz", ""], "BD_ACTOR": ["", "  ", "Ann Lee", "a\tb"], "BEADS_ACTOR": ["eve"],
     "BD_ISSUE_PREFIX": ["yy", "Q_q", ""], "BD_PREFIX": ["yy"], "USER": ["", "carl"], "PAGER": ["cat", "less"], "CI": ["true"], "RUST_BACKTRACE": ["1"], "RUST_LOG": ["error", "off", ""], "FRANKENSQLITE_SKIP_MIGRATION": ["1", "0"],
     "XDG_CONFIG_HOME": ["HERE/cfg"], "XDG_CACHE_HOME": ["HERE/cache"], "GIT_DIR": ["/nowhere"], "GIT_PAGER": ["cat"], "HOME": ["", "HERE", "/nowhere"], "SOURCE_DATE_EPOCH": ["0"], "EDITOR": ["true", ""], "VISUAL": ["true"],
     "BD_ALLOW_STALE": ["1"], "BD_DISPLAY_COLOR": ["false"], "BD_SYNC_BRANCH": ["x"], "BD_CLAIM_EXCLUSIVE": ["true"], "BD_ROUTING_MODE": ["auto"], "BEADS_DB": [""], "BEADS_DIR": [""], "BEADS_JSONL": [""], "BD_DB": [""], "BD_DATABASE": [""]}
for f in sys.argv[3:]: L += [x for x in open(f).read().splitlines() if x.strip() and not x.startswith(("#", "@")) and " @" not in x and "--env" not in x and "config edit" not in x and len(x) < 3000]
def whole(x):
    try: return "--" in shlex.split(x)
    except ValueError: return False
L = [x for x in L if whole(x)]
R.shuffle(L)
for x in L[:int(sys.argv[2])]:
    for k in R.sample(sorted(V), R.choice((1, 1, 2, 3))): x = "--env %s %s" % (shlex.quote("%s=%s" % (k, R.choice(V[k]))), x)
    print(x)
