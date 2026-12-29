"""regex_limit.py: close-reason patterns near br's limit for a compiled pattern, as lines for pairs.py"""
PATTERNS = ["\\w{9}", "\\w{99}", "\\w{400}", "\\w{1000}", "(\\w{10}){9}", "(\\w{10}){99}", "(\\w{100}){100}", "a{1000}", "a{1001}", "a{4000}", "a{9999}", "(a{100}){100}",
            "(a{1000}){1000}", "((a{100}){100}){100}", "[a-z]{1000}", "(?i)a{1000}", "(?i)[k-s]{500}", "x{0,1000}", "x{0,5000}", "(x|y|z){0,700}", ".{2000}", ".{5000}", "(?s).{3000}",
            "[^a]{1000}", "\\d{500}", "\\d{100}", "\\s{500}", "\\W{50}", "\\W{100}", "(abc|def){1000}", "\\b{3}", "(^a){500}", "(){1000}", "(){99999}", "a{0}", "(\\w{99}){0}", "\\w{50}\\w{50}\\w{50}"]
REASONS = ["done it all", "a" * 1200]
out = []
for p in PATTERNS:
    q = p.replace("\\", "\\\\")
    for r in REASONS:
        out.append("--db --put '.beads/policy.yaml=close_policy:\\n  require_close_reason:\\n    enabled: true\\n    min_length: 1\\n    regex: !!str \"%s\"\\n' -- close zz-1 --reason '%s' --json"
                   % (q.replace("\\", "\\\\"), r))
print("\n".join(out))
