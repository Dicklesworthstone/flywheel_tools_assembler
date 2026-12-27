// cmd_agents.S (arm64): `br agents`, the instructions for agents in AGENTS.md or CLAUDE.md. br: src/cli/commands/agents.rs
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "panel.h"
#include "hold.h"

#define S_IFMT 0xf000
#define S_IFDIR 0x4000
#define S_IFREG 0x8000
#define S_IFLNK 0xa000

// One block of memory. The first words are what the texts below name: an index is a word, and a STR takes two
#define IX_PATH 0                 // STR: the file, or where a new one would be
#define IX_TYPE 2                 // STR: its name, or missing
#define IX_ERR 4                  // STR: why it can't be read, or missing
#define IX_WHERE 6                // STR: where br looked, in one of two ways to say it
#define IX_FROM 8                 // STR: "v0" or "bv (legacy)"
#define IX_BACKUP 10              // STR: the copy, or missing
#define IX_WOULD 12               // STR: what --dry-run would do
#define IX_SHOWN 14               // STR: the path that JSON shows, or missing
#define IX_CWD 16                 // STR
#define IX_ROOT 18                // STR: the project's folder
#define IX_VERSION 20
#define IX_HAS 21
#define IX_LEGACY 22
#define IX_NEEDS 23
#define IX_UPGRADE 24
#define IX_FOUND 25
#define IX_BYTES 26
#define IX_NEW 27
#define IX_VERB 28                // STR: add, remove or update
#define IX_FIRST 30               // STR: the first lines of the instructions
#define IX_BLURB 32               // STR: all of them
#define AG(ix) ((ix) * 8)
#define AG_TEXT AG(34)            // STR: what is in the file
#define AG_NEXT AG(36)            // STR: what will be in it
#define AG_MODE AG(38)            // MODE_*
#define AG_ASKED AG(39)           // ASKS_*
#define AG_HERE AG(40)            // STR
#define AG_STAT AG(42)
#define AG_SETUP (AG_STAT + STAT_STRUCT)
#define AG_HOLD (AG_SETUP + SU_SIZE)
#define AG_LINE (AG_HOLD + H_SIZE)
#define AG_SIZE (AG_LINE + L_SIZE)

#define MODE_PLAIN 0
#define MODE_JSON 1
#define MODE_RICH 2

#define ASKS_ADD 1
#define ASKS_REMOVE 2
#define ASKS_UPDATE 4
#define ASKS_DRY 8
#define ASKS_FORCE 16

// What ag_say reads: text as it stands, T_ARG and T_NUMBER of panel.h, and these
.macro A_QUOTED index             // a STR as JSON: null if it is missing
    .byte 6, (\index) + 8
.endm
.macro A_BOOL index
    .byte 7, (\index) + 8
.endm

RODATA
ag_blurb:
    .ascii "<!-- br-agent-instructions-v1 -->\n"
    .ascii "\n"
    .ascii "---\n"
    .ascii "\n"
    .ascii "## Beads Workflow Integration\n"
    .ascii "\n"
    .ascii "This project uses [beads_rust](https://github.com/Dicklesworthstone/beads_rust) (`br`/`bd`) for issue tracking. Issues are stored in `.beads/` and tracked in git.\n"
    .ascii "\n"
    .ascii "### Essential Commands\n"
    .ascii "\n"
    .ascii "```bash\n"
    .ascii "# View ready issues (open, unblocked, not deferred)\n"
    .ascii "br ready              # or: bd ready\n"
    .ascii "\n"
    .ascii "# List and search\n"
    .ascii "br list --status=open # All open issues\n"
    .ascii "br show <id>          # Full issue details with dependencies\n"
    .ascii "br search \"keyword\"   # Full-text search\n"
    .ascii "\n"
    .ascii "# Create and update\n"
    .ascii "br create --title=\"...\" --description=\"...\" --type=task --priority=2\n"
    .ascii "br update <id> --status=in_progress\n"
    .ascii "br close <id> --reason=\"Completed\"\n"
    .ascii "br close <id1> <id2>  # Close multiple issues at once\n"
    .ascii "\n"
    .ascii "# Sync with git\n"
    .ascii "br sync --flush-only  # Export DB to JSONL\n"
    .ascii "br sync --status      # Check sync status\n"
    .ascii "```\n"
    .ascii "\n"
    .ascii "### Workflow Pattern\n"
    .ascii "\n"
    .ascii "1. **Start**: Run `br ready` to find actionable work\n"
    .ascii "2. **Claim**: Use `br update <id> --status=in_progress`\n"
    .ascii "3. **Work**: Implement the task\n"
    .ascii "4. **Complete**: Use `br close <id>`\n"
    .ascii "5. **Sync**: Always run `br sync --flush-only` at session end\n"
    .ascii "\n"
    .ascii "### Key Concepts\n"
    .ascii "\n"
    .ascii "- **Dependencies**: Issues can block other issues. `br ready` shows only open, unblocked work.\n"
    .ascii "- **Priority**: P0=critical, P1=high, P2=medium, P3=low, P4=backlog (use numbers 0-4, not words)\n"
    .ascii "- **Types**: task, bug, feature, epic, chore, docs, question\n"
    .ascii "- **Blocking**: `br dep add <issue> <depends-on>` to add dependencies\n"
    .ascii "\n"
    .ascii "### Session Protocol\n"
    .ascii "\n"
    .ascii "**Before ending any session, run this checklist:**\n"
    .ascii "\n"
    .ascii "```bash\n"
    .ascii "git status              # Check what changed\n"
    .ascii "git add <files>         # Stage code changes\n"
    .ascii "br sync --flush-only    # Export beads changes to JSONL\n"
    .ascii "git commit -m \"...\"     # Commit everything\n"
    .ascii "git push                # Push to remote\n"
    .ascii "```\n"
    .ascii "\n"
    .ascii "### Best Practices\n"
    .ascii "\n"
    .ascii "- Check `br ready` at session start to find available work\n"
    .ascii "- Update status as you work (in_progress \342\206\222 closed)\n"
    .ascii "- Create new issues with `br create` when you discover tasks\n"
    .ascii "- Use descriptive titles and set appropriate priority/type\n"
    .ascii "- Always sync before ending session\n"
    .ascii "\n"
    .ascii "<!-- end-br-agent-instructions -->"
.set ag_blurb_len, . - ag_blurb
#define FIRST_LINES 318       /* the bytes of the first 12 lines, which the preview shows */

TEXT_LIT ag_br_start, "<!-- br-agent-instructions-v"
TEXT_LIT ag_br_end, "<!-- end-br-agent-instructions -->"
TEXT_LIT ag_bv_start, "<!-- bv-agent-instructions-v"
TEXT_LIT ag_bv_end, "<!-- end-bv-agent-instructions -->"
TEXT_LIT ag_tag_end, " -->"
TEXT_LIT ag_crlf, "\r\n"
TEXT_LIT ag_lf, "\n"
TEXT_LIT ag_link, "symbolic links are not supported for agent instruction files"
TEXT_LIT ag_not_utf8, "stream did not contain valid UTF-8"
TEXT_LIT ag_from_bv, "bv (legacy)"
TEXT_LIT ag_true, "true"
TEXT_LIT ag_false, "false"
TEXT_LIT ag_null, "null"
TEXT_LIT ag_add, "add"
TEXT_LIT ag_remove, "remove"
TEXT_LIT ag_update, "update"
TEXT_LIT ag_create, "create"
TEXT_LIT ag_none, "none"
TEXT_LIT ag_aborted, "Aborted.\n"
TEXT_LIT ag_forced, "--force is required for mutating `br agents` actions in JSON mode"
TEXT_LIT ag_t_check, "Agent Instructions"
TEXT_LIT ag_t_dry, "Dry Run"
TEXT_LIT ag_t_preview, "Blurb Preview"
ag_dot: .asciz "."
ag_f_file: .asciz "AGENTS.md"
ag_f_force: .asciz "force"
ag_git: .ascii ".git"
ag_beads: .ascii ".beads"
ag_beads_too: .ascii "_beads"
ag_names: .ascii "AGENTS.mdCLAUDE.mdagents.mdclaude.md"

// Texts that become a STR or a message
ag_in: .ascii "in "
    T_ARG IX_CWD
    T_END
ag_between: .ascii "between "
    T_ARG IX_CWD
    .ascii " and project root "
    T_ARG IX_ROOT
    T_END
ag_not_in: .ascii "not found in current directory ("
    T_ARG IX_CWD
    .ascii ")"
    T_END
ag_not_between: .ascii "not found between current directory ("
    T_ARG IX_CWD
    .ascii ") and project root ("
    T_ARG IX_ROOT
    .ascii ")"
    T_END
ag_v: .ascii "v"
    T_NUMBER IX_VERSION
    T_END
ag_cannot: .ascii "Cannot "
    T_ARG IX_VERB
    .ascii " instructions: "
    T_ARG IX_TYPE
    .ascii " exists but is unreadable: "
    T_ARG IX_ERR
    T_END
ag_there: .ascii "Agent instruction file already exists: "
    T_ARG IX_PATH
    T_END
ag_bak: T_ARG IX_PATH
    .ascii ".bak"
    T_END
ag_bak_made: .ascii "Backup created: "
    T_ARG IX_BACKUP
    .ascii "\n"
    T_END
ag_bak_link: .ascii "Warning: Could not create backup at "
    T_ARG IX_BACKUP
    .ascii ": Configuration error: Agent instruction file '"
    T_ARG IX_BACKUP
    .ascii "' must not be a symlink\n"
    T_END
ag_bak_odd: .ascii "Warning: Could not create backup at "
    T_ARG IX_BACKUP
    .ascii ": Configuration error: Agent instruction file '"
    T_ARG IX_BACKUP
    .ascii "' must be a regular file\n"
    T_END
ag_bak_error: .ascii "Warning: Could not create backup at "
    T_ARG IX_BACKUP
    .ascii ": I/O error: "
    T_ARG IX_ERR
    .ascii "\n"
    T_END

// What br asks before it writes
ag_q_add: .ascii "This will add beads workflow instructions to: "
    T_ARG IX_PATH
    .ascii "\nContinue? [y/N] "
    T_END
ag_q_new: .ascii "This will create a new AGENTS.md with beads workflow instructions.\nFile: "
    T_ARG IX_PATH
    .ascii "\nContinue? [y/N] "
    T_END
ag_q_remove: .ascii "This will remove beads workflow instructions from: "
    T_ARG IX_PATH
    .ascii "\nContinue? [y/N] "
    T_END
ag_q_update: .ascii "This will update beads workflow instructions from "
    T_ARG IX_FROM
    .ascii " to v1.\nFile: "
    T_ARG IX_PATH
    .ascii "\nContinue? [y/N] "
    T_END

// The answers: for each a plain text, JSON, and what stands at a terminal
.macro FOUND_TO_UPGRADE
    .ascii "\"found\":"
    A_BOOL IX_FOUND
    .ascii ",\"file_path\":"
    A_QUOTED IX_SHOWN
    .ascii ",\"file_type\":"
    A_QUOTED IX_TYPE
    .ascii ",\"has_blurb\":"
    A_BOOL IX_HAS
    .ascii ",\"has_legacy_blurb\":"
    A_BOOL IX_LEGACY
    .ascii ",\"blurb_version\":"
    T_NUMBER IX_VERSION
    .ascii ",\"current_version\":1,\"read_error\":"
    A_QUOTED IX_ERR
    .ascii ",\"needs_blurb\":"
    A_BOOL IX_NEEDS
    .ascii ",\"needs_upgrade\":"
    A_BOOL IX_UPGRADE
.endm
ag_j_check: .ascii "{"
    FOUND_TO_UPGRADE
    .ascii "}\n"
    T_END
ag_j_dry: .ascii "{\"dry_run\":true,"
    FOUND_TO_UPGRADE
    .ascii ",\"would_action\":"
    A_QUOTED IX_WOULD
    .ascii "}\n"
    T_END

.macro FOUND_AT                   // "Found: AGENTS.md at /x/AGENTS.md"
    .ascii "Found: "
    T_ARG IX_TYPE
    .ascii " at "
    T_ARG IX_PATH
    .ascii "\n\nStatus: "
.endm
.macro FILE_AND_PATH
    T_STYLE ST_DIM
    .ascii "File        "
    T_STYLE ST_BOLD
    T_ARG IX_TYPE
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Path        "
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_PLAIN
    .ascii "\n"
.endm
.macro GOOD                       // a check mark
    T_STYLE ST_SUCCESS
    .ascii "\342\234\223 "
    T_PLAIN
.endm
.macro BAD                        // a cross
    T_STYLE ST_WARNING
    .ascii "\342\234\227 "
    T_PLAIN
.endm
.macro WARNS
    T_STYLE ST_WARNING
    .ascii "\342\232\240 "
    T_PLAIN
.endm

ag_p_nothing: .ascii "No AGENTS.md or CLAUDE.md found "
    T_ARG IX_WHERE
    .ascii ".\n\nTo add beads workflow instructions:\n  br agents --add\n"
    T_END
ag_r_nothing:
    BAD
    .ascii "No AGENTS.md or CLAUDE.md found "
    T_STYLE ST_ACCENT
    T_ARG IX_WHERE
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_DIM
    .ascii "To add beads workflow instructions:\n"
    T_STYLE ST_ACCENT
    .ascii "  br agents --add"
    T_END
ag_p_unread:
    FOUND_AT
    .ascii "File is unreadable\nError: "
    T_ARG IX_ERR
    .ascii "\n"
    T_END
ag_r_unread:
    FILE_AND_PATH
    .ascii "\n"
    WARNS
    .ascii "Agent instructions file is unreadable\n\n"
    T_STYLE ST_DIM
    .ascii "Error:\n"
    T_STYLE ST_WARNING
    T_ARG IX_ERR
    T_END
ag_p_legacy:
    FOUND_AT
    .ascii "Contains legacy bv blurb (needs upgrade to br format)\n\nTo upgrade:\n  br agents --update\n"
    T_END
ag_r_legacy:
    FILE_AND_PATH
    .ascii "\n"
    WARNS
    .ascii "Contains legacy bv blurb (needs upgrade to br format)\n\n"
    T_STYLE ST_DIM
    .ascii "To upgrade:\n"
    T_STYLE ST_ACCENT
    .ascii "  br agents --update"
    T_END
ag_p_old:
    FOUND_AT
    .ascii "Contains br blurb v"
    T_NUMBER IX_VERSION
    .ascii " (current: v1)\n\nTo update:\n  br agents --update\n"
    T_END
ag_r_old:
    FILE_AND_PATH
    .ascii "\n"
    WARNS
    .ascii "Contains br blurb v"
    T_NUMBER IX_VERSION
    .ascii " (current: v1)\n\n"
    T_STYLE ST_DIM
    .ascii "To update:\n"
    T_STYLE ST_ACCENT
    .ascii "  br agents --update"
    T_END
ag_p_now:
    FOUND_AT
    .ascii "Contains current br blurb v1\n"
    T_END
ag_r_now:
    FILE_AND_PATH
    .ascii "\n"
    GOOD
    .ascii "Contains current br blurb v1"
    T_END
ag_p_without:
    FOUND_AT
    .ascii "No beads workflow instructions found\n\nTo add:\n  br agents --add\n"
    T_END
ag_r_without:
    FILE_AND_PATH
    .ascii "\n"
    BAD
    .ascii "No beads workflow instructions found\n\n"
    T_STYLE ST_DIM
    .ascii "To add:\n"
    T_STYLE ST_ACCENT
    .ascii "  br agents --add"
    T_END

ag_p_dry_new: .ascii "Dry-run: would create "
    T_ARG IX_PATH
    .ascii " with beads workflow instructions\n\n--- Preview ---\n"
    T_ARG IX_BLURB
    .ascii "\n"
    T_END
ag_r_dry_add:
    T_STYLE ST_DIM
    .ascii "Would add beads workflow instructions to:\n"
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_END
ag_r_preview:
    T_STYLE ST_DIM
    .ascii "Preview of content that would be added:\n\n"
    T_ARG IX_FIRST
    .ascii "\n  ... ("
    T_STYLE ST_BOLD
    .ascii "66 lines total"
    T_STYLE ST_DIM
    .ascii ")\n"
    T_END
ag_p_dry_unread: .ascii "Dry-run: cannot determine action because "
    T_ARG IX_TYPE
    .ascii " at "
    T_ARG IX_PATH
    .ascii " is unreadable: "
    T_ARG IX_ERR
    .ascii "\n"
    T_END
ag_r_dry_unread:
    T_STYLE ST_WARNING
    .ascii "Cannot determine what would happen because the agent file is unreadable.\n\n"
    FILE_AND_PATH
    T_STYLE ST_DIM
    .ascii "Error       "
    T_STYLE ST_WARNING
    T_ARG IX_ERR
    T_END
ag_p_dry_up: .ascii "Dry-run: would update beads workflow instructions from "
    T_ARG IX_FROM
    .ascii " to v1\nFile: "
    T_ARG IX_PATH
    .ascii "\n"
    T_END
ag_r_dry_up:
    T_STYLE ST_DIM
    .ascii "Would update beads workflow instructions from "
    T_STYLE ST_WARNING
    T_ARG IX_FROM
    T_STYLE ST_DIM
    .ascii " to "
    T_STYLE ST_SUCCESS
    .ascii "v1"
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "File: "
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_END
ag_p_dry_add: .ascii "Dry-run: would add beads workflow instructions to "
    T_ARG IX_PATH
    .ascii "\n\n--- Preview ---\n"
    T_ARG IX_BLURB
    .ascii "\n"
    T_END
ag_p_dry_now: .ascii "Dry-run: no changes needed. Beads workflow instructions are up to date (v1).\n"
    T_END

ag_p_add_now: .ascii "AGENTS.md already contains current beads workflow instructions (v1).\n"
    T_END
ag_j_add_now: .ascii "{\"action\":\"add\",\"performed\":false,\"reason\":\"already_current\",\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"current_version\":1}\n"
    T_END
ag_r_add_now:
    GOOD
    .ascii "AGENTS.md already contains current beads workflow instructions (v1)."
    T_END
ag_p_add_dry: .ascii "Would add beads workflow instructions to: "
    T_ARG IX_PATH
    .ascii "\n\n--- Preview ---\n"
    T_ARG IX_BLURB
    .ascii "\n"
    T_END
ag_j_add_dry: .ascii "{\"dry_run\":true,\"action\":\"add\",\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"created_file\":"
    A_BOOL IX_NEW
    .ascii ",\"current_version\":1,\"would_action\":\"add\"}\n"
    T_END
ag_p_added: .ascii "Added beads workflow instructions to: "
    T_ARG IX_PATH
    .ascii "\n"
    T_END
ag_j_added: .ascii "{\"action\":\"add\",\"performed\":true,\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"backup_path\":"
    A_QUOTED IX_BACKUP
    .ascii ",\"created_file\":"
    A_BOOL IX_NEW
    .ascii ",\"bytes_written\":"
    T_NUMBER IX_BYTES
    .ascii ",\"current_version\":1}\n"
    T_END
ag_r_added:
    GOOD
    .ascii "Added beads workflow instructions to: "
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_END

ag_p_remove_no: .ascii "No beads workflow instructions found to remove.\n"
    T_END
ag_j_remove_no: .ascii "{\"action\":\"remove\",\"performed\":false,\"reason\":\"nothing_to_remove\",\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"current_version\":1}\n"
    T_END
ag_r_remove_no:
    GOOD
    .ascii "No beads workflow instructions found to remove."
    T_END
ag_p_remove_dry: .ascii "Would remove beads workflow instructions from: "
    T_ARG IX_PATH
    .ascii "\n"
    T_END
ag_j_remove_dry: .ascii "{\"dry_run\":true,\"action\":\"remove\",\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"current_version\":1,\"would_action\":\"remove\"}\n"
    T_END
ag_r_remove_dry:
    T_STYLE ST_DIM
    .ascii "Would remove beads workflow instructions from:\n"
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_END
ag_p_removed: .ascii "Removed beads workflow instructions from: "
    T_ARG IX_PATH
    .ascii "\n"
    T_END
ag_j_removed: .ascii "{\"action\":\"remove\",\"performed\":true,\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"backup_path\":"
    A_QUOTED IX_BACKUP
    .ascii ",\"bytes_written\":"
    T_NUMBER IX_BYTES
    .ascii ",\"current_version\":1}\n"
    T_END
ag_r_removed:
    GOOD
    .ascii "Removed beads workflow instructions from: "
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_END

ag_p_update_no: .ascii "Beads workflow instructions are already up to date (v1).\n"
    T_END
ag_j_update_no: .ascii "{\"action\":\"update\",\"performed\":false,\"reason\":\"already_up_to_date\",\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"current_version\":1}\n"
    T_END
ag_r_update_no:
    GOOD
    .ascii "Beads workflow instructions are already up to date (v1)."
    T_END
ag_p_update_dry: .ascii "Would update beads workflow instructions from "
    T_ARG IX_FROM
    .ascii " to v1\nFile: "
    T_ARG IX_PATH
    .ascii "\n"
    T_END
ag_j_update_dry: .ascii "{\"dry_run\":true,\"action\":\"update\",\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"from_version\":"
    A_QUOTED IX_FROM
    .ascii ",\"to_version\":1,\"would_action\":\"update\"}\n"
    T_END
ag_p_updated: .ascii "Updated beads workflow instructions to v1 in: "
    T_ARG IX_PATH
    .ascii "\n"
    T_END
ag_j_updated: .ascii "{\"action\":\"update\",\"performed\":true,\"file_path\":"
    A_QUOTED IX_PATH
    .ascii ",\"backup_path\":"
    A_QUOTED IX_BACKUP
    .ascii ",\"from_version\":"
    A_QUOTED IX_FROM
    .ascii ",\"to_version\":1,\"bytes_written\":"
    T_NUMBER IX_BYTES
    .ascii "}\n"
    T_END
ag_r_updated:
    GOOD
    .ascii "Updated beads workflow instructions from "
    T_STYLE ST_WARNING
    T_ARG IX_FROM
    T_PLAIN
    .ascii " to "
    T_STYLE ST_SUCCESS
    .ascii "v1"
    T_PLAIN
    .ascii " in: "
    T_STYLE ST_ACCENT
    T_ARG IX_PATH
    T_END

RELRO
.p2align 3
ag_br: .quad ag_br_start, ag_br_start_len, ag_br_end, ag_br_end_len
ag_bv: .quad ag_bv_start, ag_bv_start_len, ag_bv_end, ag_bv_end_len
// An answer: plain, JSON, at a terminal, and the title of its panel, or 0 for a line without one
.macro ANSWER name, plain, json, rich, title=0, title_len=0
\name: .quad \plain, \json, \rich, \title, \title_len
.endm
    ANSWER ag_nothing, ag_p_nothing, ag_j_check, ag_r_nothing, ag_t_check, ag_t_check_len
    ANSWER ag_unread, ag_p_unread, ag_j_check, ag_r_unread, ag_t_check, ag_t_check_len
    ANSWER ag_legacy, ag_p_legacy, ag_j_check, ag_r_legacy, ag_t_check, ag_t_check_len
    ANSWER ag_old, ag_p_old, ag_j_check, ag_r_old, ag_t_check, ag_t_check_len
    ANSWER ag_now, ag_p_now, ag_j_check, ag_r_now, ag_t_check, ag_t_check_len
    ANSWER ag_without, ag_p_without, ag_j_check, ag_r_without, ag_t_check, ag_t_check_len
    ANSWER ag_dry_new, ag_p_dry_new, ag_j_dry, ag_r_dry_add, ag_t_dry, ag_t_dry_len
    ANSWER ag_preview, 0, 0, ag_r_preview, ag_t_preview, ag_t_preview_len
    ANSWER ag_dry_unread, ag_p_dry_unread, ag_j_dry, ag_r_dry_unread, ag_t_dry, ag_t_dry_len
    ANSWER ag_dry_up, ag_p_dry_up, ag_j_dry, ag_r_dry_up, ag_t_dry, ag_t_dry_len
    ANSWER ag_dry_add, ag_p_dry_add, ag_j_dry, ag_r_dry_add, ag_t_dry, ag_t_dry_len
    ANSWER ag_dry_now, ag_p_dry_now, ag_j_dry, ag_r_update_no
    ANSWER ag_add_now, ag_p_add_now, ag_j_add_now, ag_r_add_now
    ANSWER ag_add_dry, ag_p_add_dry, ag_j_add_dry, ag_r_dry_add, ag_t_dry, ag_t_dry_len
    ANSWER ag_added, ag_p_added, ag_j_added, ag_r_added
    ANSWER ag_remove_no, ag_p_remove_no, ag_j_remove_no, ag_r_remove_no
    ANSWER ag_remove_dry, ag_p_remove_dry, ag_j_remove_dry, ag_r_remove_dry, ag_t_dry, ag_t_dry_len
    ANSWER ag_removed, ag_p_removed, ag_j_removed, ag_r_removed
    ANSWER ag_update_no, ag_p_update_no, ag_j_update_no, ag_r_update_no
    ANSWER ag_update_dry, ag_p_update_dry, ag_j_update_dry, ag_r_dry_up, ag_t_dry, ag_t_dry_len
    ANSWER ag_updated, ag_p_updated, ag_j_updated, ag_r_updated

TEXT

// SAVE and BACK: x19 to x24, for the functions here
.macro SAVE
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
.endm
.macro BACK
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
.endm
// GIVE at, text: a constant text as the STR at x19 + \at. Changes x9 and x10
.macro GIVE at, text
    ADDR x9, \text
    mov x10, #\text\()_len
    stp x9, x10, [x19, #\at]
.endm
// PUT text: a constant text behind the answer
.macro PUT text
    ADDR x0, \text
    mov x1, #\text\()_len
    bl SYM(out_bytes)
.endm
// LOAD_MODE: st_mode of the struct at \base
.macro LOAD_MODE to, base
#ifdef OS_MAC
    ldrh \to, [\base, #STAT_MODE_OFF]
#else
    ldr \to, [\base, #STAT_MODE_OFF]
#endif
.endm

// ag_say(text, words): puts it out
.p2align 2
ag_say:
    SAVE
    mov x19, x0
    mov x20, x1
1:  mov x0, x19
2:  ldrb w21, [x19], #1
    cmp w21, #8
    b.hs 2b
    sub x1, x19, x0
    sub x1, x1, #1
    bl SYM(out_bytes)
    cbz w21, 9f
    ldrb w9, [x19], #1
    sub x9, x9, #8
    add x9, x20, x9, lsl #3
    cmp w21, #4
    b.lo 6f
    b.eq 7f
    cmp w21, #6
    b.hi 4f
    ldp x0, x1, [x9]
    cbz x0, 3f
    bl SYM(out_quoted)
    b 1b
3:  PUT ag_null
    b 1b
4:  ldr x9, [x9]
    cbz x9, 41f
    PUT ag_true
    b 1b
41: PUT ag_false
    b 1b
6:  ldp x0, x1, [x9]
    bl SYM(out_bytes)
    b 1b
7:  ldr x0, [x9]
    bl SYM(out_u64)
    b 1b
9:  BACK

// ag_text(text, words, STR *out): the same as a text of its own
.p2align 2
ag_text:
    SAVE
    mov x20, x2
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    bl ag_say
    mov x0, x19
    mov x1, x20
    bl SYM(out_taken)
    BACK

// ag_tell(ag, answer): in the way that this run prints. 0 or NOT_MINE
.p2align 2
ag_tell:
    SAVE
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #AG_MODE]
    cmp x9, #MODE_JSON
    b.hi 1f
    ldr x0, [x20, x9, lsl #3]
    mov x1, x19
    bl ag_say
    b 3f
1:  mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0
    ldr x1, [x20, #16]
    mov x2, x19
    bl SYM(txt_fmt)
    ldp x1, x2, [x20, #24]
    cbz x1, 2f
    mov x0, #ST_BOLD
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x21
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 4f
2:  mov x0, x21
    bl SYM(txt_print)
3:  mov x0, #0
4:  BACK

// ag_find(p, n, part, m): where the part begins, or -1. The part isn't empty
.p2align 2
ag_find:
    cmp x1, x3
    b.lo 8f
    sub x4, x1, x3
    ldrb w5, [x2]
    mov x6, #0
1:  ldrb w7, [x0, x6]
    cmp w7, w5
    b.eq 3f
2:  add x6, x6, #1
    cmp x6, x4
    b.ls 1b
8:  mov x0, #-1
    ret
3:  add x8, x0, x6
    mov x9, #0
4:  ldrb w10, [x8, x9]
    ldrb w11, [x2, x9]
    cmp w10, w11
    b.ne 2b
    add x9, x9, #1
    cmp x9, x3
    b.lo 4b
    mov x0, x6
    ret

// ag_range(p, n, ag_br or ag_bv, u64 out[2]): from where to where the first complete block of these instructions goes. 1, or 0 if there is none
.p2align 2
ag_range:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0                     // from here on
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23
    sub x1, x20, x23
    ldp x2, x3, [x21]
    bl ag_find
    tbnz x0, #63, 8f
    add x24, x23, x0                // where it begins
    ldp x2, x3, [x21]
    add x23, x24, x3
    add x0, x19, x23
    sub x1, x20, x23
    bl ag_find
    mov x25, x20                    // and where the next one does
    tbnz x0, #63, 2f
    add x25, x23, x0
2:  add x0, x19, x24
    sub x1, x20, x24
    ldp x2, x3, [x21, #16]
    bl ag_find
    tbnz x0, #63, 1b
    ldr x9, [x21, #24]
    add x9, x9, x0
    add x9, x9, x24
    cmp x9, x25
    b.hi 1b
    stp x24, x9, [x22]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// IS_BREAK reg, no: on to \no if the byte in \reg isn't \r or \n
.macro IS_BREAK reg, no
    cmp \reg, #'\n'
    b.eq 77f
    cmp \reg, #'\r'
    b.ne \no
77:
.endm

// ag_cut(const STR *text, ag_br or ag_bv, STR *out): the text without that block, and without the empty lines around it. out may be text
.p2align 2
ag_cut:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]: from where to where
    mov x22, x2
    ldp x19, x20, [x0]
    mov x2, x1
    mov x0, x19
    mov x1, x20
    add x3, sp, #80
    bl ag_range
    mov x9, x19
    mov x10, x20
    cbz x0, 7f
    ldp x21, x23, [sp, #80]
    mov x24, x21                    // what stands before it ends here
1:  cbz x24, 2f
    sub x9, x24, #1
    ldrb w10, [x19, x9]
    IS_BREAK w10, 2f
    mov x24, x9
    b 1b
2:  mov x25, x23                    // and what stands behind it begins here
3:  cmp x25, x20
    b.hs 4f
    ldrb w10, [x19, x25]
    IS_BREAK w10, 4f
    add x25, x25, #1
    b 3b
4:  add x9, x19, x25                // is only one of them there?
    sub x10, x20, x25
    cbz x24, 7f
    cbnz x10, 5f
    mov x9, x19
    mov x10, x24
    b 7f
5:  ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    mov x1, x24
    bl SYM(out_bytes)
    mov x0, x19                     // lines end as they do elsewhere in it
    mov x1, x21
    ADDR x2, ag_crlf
    mov x3, #ag_crlf_len
    bl ag_find
    tbz x0, #63, 51f
    add x0, x19, x23
    sub x1, x20, x23
    ADDR x2, ag_crlf
    mov x3, #ag_crlf_len
    bl ag_find
    tbz x0, #63, 51f
    PUT ag_lf
    PUT ag_lf
    b 52f
51: PUT ag_crlf
    PUT ag_crlf
52: add x0, x19, x25
    sub x1, x20, x25
    bl SYM(out_bytes)
    mov x0, x26
    mov x1, x22
    bl SYM(out_taken)
    b 8f
7:  stp x9, x10, [x22]
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ag_without_any(ag): AG_NEXT, the text without the instructions of bv and then of br
.p2align 2
ag_without_any:
    SAVE
    mov x19, x0
    add x0, x19, #AG_TEXT
    ADDR x1, ag_bv
    add x2, x19, #AG_NEXT
    bl ag_cut
    add x0, x19, #AG_NEXT
    ADDR x1, ag_br
    add x2, x19, #AG_NEXT
    bl ag_cut
    BACK

// ag_append(const STR *text, STR *out): with the instructions behind it. out may be text
.p2align 2
ag_append:
    SAVE
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [x19]
    cbz x1, 2f
    bl SYM(out_bytes)
    ldp x9, x10, [x19]
    add x9, x9, x10
    ldurb w9, [x9, #-1]
    cmp w9, #'\n'
    b.eq 1f
    PUT ag_lf
1:  PUT ag_lf
2:  PUT ag_blurb
    PUT ag_lf
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    BACK

// ag_is(ag, name, its length, a kind of file or 0 for any): 1 if AG_HERE has it, links followed
.p2align 2
ag_is:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x3
    mov x3, x2
    mov x2, x1
    ldp x0, x1, [x19, #AG_HERE]
    add x4, sp, #32
    bl SYM(path_join)
    ldr x0, [sp, #32]
    add x1, x19, #AG_STAT
    bl SYM(sys_stat)
    cbnz x0, 8f
    add x9, x19, #AG_STAT
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    mov x0, #1
    cbz x20, 9f
    cmp w10, w20
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ag_up(ag): AG_HERE becomes the folder above. 1, or 0 if there is none
.p2align 2
ag_up:
    ldp x1, x2, [x0, #AG_HERE]
    cmp x2, #1
    b.ls 8f
1:  sub x2, x2, #1
    ldrb w3, [x1, x2]
    cmp w3, #'/'
    b.eq 2f
    cbnz x2, 1b
8:  mov x0, #0
    ret
2:  cbnz x2, 3f
    mov x2, #1                      // "/" itself
3:  str x2, [x0, #(AG_HERE + 8)]
    mov x0, #1
    ret

// ag_root(ag): AG_ROOT, the first folder upwards with .git, .beads or _beads, else this one
.p2align 2
ag_root:
    SAVE
    mov x19, x0
    ldp x9, x10, [x19, #AG(IX_CWD)]
    stp x9, x10, [x19, #AG_HERE]
    stp x9, x10, [x19, #AG(IX_ROOT)]
1:  mov x0, x19
    ADDR x1, ag_git
    mov x2, #4
    mov x3, #0
    bl ag_is
    cbnz x0, 2f
    mov x0, x19
    ADDR x1, ag_beads
    mov x2, #6
    mov x3, #S_IFDIR
    bl ag_is
    cbnz x0, 2f
    mov x0, x19
    ADDR x1, ag_beads_too
    mov x2, #6
    mov x3, #S_IFDIR
    bl ag_is
    cbnz x0, 2f
    mov x0, x19
    bl ag_up
    cbnz x0, 1b
    b 3f
2:  ldp x9, x10, [x19, #AG_HERE]
    stp x9, x10, [x19, #AG(IX_ROOT)]
3:  BACK

// ag_more(p, its size, how much is in it) -> the same bytes in twice the room. The size is a multiple of 16
.p2align 2
ag_more:
    SAVE
    mov x19, x0
    mov x20, x1
    lsl x0, x1, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  ldr q0, [x19, x9]
    str q0, [x0, x9]
    add x9, x9, #16
    cmp x9, x20
    b.lo 1b
    BACK

// ag_read(ag, path): the file's text into AG_TEXT, or why not into IX_ERR
.p2align 2
ag_read:
    SAVE
    mov x19, x0
    mov x0, x1
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    mov x20, x0
    mov x21, #0x4000                // room
    mov x22, #0                     // what is there
    mov x0, x21
    bl SYM(arena_alloc)
    mov x23, x0
1:  mov x0, x20                     // to its end, whatever its size is said to be
    add x1, x23, x22
    sub x2, x21, x22
    bl SYM(sys_read)
    tbnz x0, #63, 6f
    cbz x0, 4f
    add x22, x22, x0
    cmp x22, x21
    b.lo 1b
    mov x0, x23
    mov x1, x21
    bl ag_more
    mov x23, x0
    lsl x21, x21, #1
    b 1b
4:  mov x0, x20
    bl SYM(sys_close)
    stp x23, x22, [x19, #AG_TEXT]
    cbz x22, 9f
    mov x0, x23
    mov x1, x22
    bl SYM(k_utf8)
    cbnz x0, 9f
    GIVE AG(IX_ERR), ag_not_utf8
    b 9f
6:  mov x24, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x24
7:  add x1, x19, #AG(IX_ERR)
    bl SYM(error_os)
9:  BACK

// ag_look(ag): is there a file, and what is in it
.p2align 2
ag_look:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: a path, and [sp, #64]: from where to where
    mov x19, x0
    ldp x9, x10, [x19, #AG(IX_CWD)]
    stp x9, x10, [x19, #AG_HERE]
1:  ADDR x21, ag_names
    mov x20, #4
2:  ldp x0, x1, [x19, #AG_HERE]
    mov x2, x21
    mov x3, #9
    add x4, sp, #48
    bl SYM(path_join)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, x19, #AG_STAT
    bl SYM(sys_statat)
    mov x22, x0
    cmn x0, #E_NOENT
    b.eq 3f
    cbnz x0, 4f
    add x9, x19, #AG_STAT
    LOAD_MODE w22, x9
    and w22, w22, #S_IFMT
    cmp w22, #S_IFDIR
    b.ne 4f
3:  add x21, x21, #9
    subs x20, x20, #1
    b.ne 2b
    ldr x9, [x19, #(AG_HERE + 8)]
    ldr x10, [x19, #(AG(IX_ROOT) + 8)]
    cmp x9, x10
    b.eq 9f
    mov x0, x19
    bl ag_up
    cbnz x0, 1b
    b 9f
4:  ldp x9, x10, [sp, #48]
    stp x9, x10, [x19, #AG(IX_PATH)]
    stp x9, x10, [x19, #AG(IX_SHOWN)]
    mov x10, #9
    stp x21, x10, [x19, #AG(IX_TYPE)]
    mov x10, #1
    str x10, [x19, #AG(IX_FOUND)]
    tbz x22, #63, 5f
    mov x0, x22
    add x1, x19, #AG(IX_ERR)
    bl SYM(error_os)
    b 9f
5:  cmp w22, #S_IFLNK
    b.ne 6f
    GIVE AG(IX_ERR), ag_link
    b 9f
6:  mov x0, x19
    ldr x1, [sp, #48]
    bl ag_read
    ldr x9, [x19, #AG(IX_ERR)]
    cbnz x9, 9f
    ldp x0, x1, [x19, #AG_TEXT]     // what kind of instructions it has
    ADDR x2, ag_bv
    add x3, sp, #64
    bl ag_range
    str x0, [x19, #AG(IX_LEGACY)]
    str x0, [x19, #AG(IX_HAS)]
    str x0, [x19, #AG(IX_UPGRADE)]
    ldp x0, x1, [x19, #AG_TEXT]
    ADDR x2, ag_br
    add x3, sp, #64
    bl ag_range
    cbz x0, 8f
    str x0, [x19, #AG(IX_HAS)]
    ldr x9, [x19, #AG_TEXT]         // its number: digits and " -->", up to 255. The block's end stands behind them, so the text goes on
    ldr x11, [sp, #64]
    add x9, x9, x11
    mov x11, #ag_br_start_len
    add x9, x9, x11
    mov x11, #0
    mov x12, #0                     // digits
71: ldrb w13, [x9]
    sub w14, w13, #'0'
    cmp w14, #9
    b.hi 72f
    add x9, x9, #1
    add x12, x12, #1
    add x11, x11, x11, lsl #2
    add x11, x14, x11, lsl #1
    cmp x11, #255
    b.ls 71b
    b 73f
72: cbz x12, 73f
    ldr w13, [x9]
    ADDR x14, ag_tag_end
    ldr w14, [x14]
    cmp w13, w14
    b.ne 73f
    str x11, [x19, #AG(IX_VERSION)]
    cbnz x11, 8f
73: mov x9, #1
    str x9, [x19, #AG(IX_UPGRADE)]
8:  ldr x9, [x19, #AG(IX_HAS)]
    eor x9, x9, #1
    str x9, [x19, #AG(IX_NEEDS)]
    ADDR x0, ag_v
    mov x1, x19
    add x2, x19, #AG(IX_FROM)
    bl ag_text
    ldr x9, [x19, #AG(IX_LEGACY)]
    cbz x9, 9f
    GIVE AG(IX_FROM), ag_from_bv
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ag_is_clean(const STR *): 1 if no control character is in it. At a terminal br leaves them out in its own way
.p2align 2
ag_is_clean:
    ldp x1, x2, [x0]
1:  cbz x2, 2f
    ldrb w3, [x1], #1
    sub x2, x2, #1
    cmp w3, #0x7f
    b.eq 3f
    cmp w3, #0x20
    b.hs 1b
3:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// ag_locks(ag): what br locks before a command that changes something, if there is a tracker whose settings can be read.
// 0, a status after br's message, or NOT_MINE before anything is locked
.p2align 2
ag_locks:
    SAVE
    mov x19, x0
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, 8f
    add x0, x19, #AG_SETUP
    bl SYM(setup_open_base)
    cbz x0, 1f
    bl SYM(tracker_missing)
    cbz x0, 8f
    mov x0, #0
    b 9f
1:  bl SYM(setup_db_place)
    cbnz x0, 8f
    mov x20, #HOLD_TWO
    ldr w9, [x19, #(AG_SETUP + SU_HAS_DB)]
    cbz w9, 2f
    add x0, x19, #AG_SETUP
    bl SYM(db_precheck)
    cbnz x0, 8f
    mov x20, #(HOLD_TWO | HOLD_OPENERS_SH)
2:  add x0, x19, #(AG_HOLD + H_TIMEOUT_MS)
    bl SYM(setup_lock_timeout)
    cbz x0, 3f
    orr x20, x20, #HOLD_USE_TIMEOUT
3:  add x0, x19, #AG_SETUP
    mov x1, x20
    add x2, x19, #AG_HOLD
    bl SYM(hold_take)
    b 9f
8:  mov x0, #NOT_MINE
9:  BACK

// ag_yes(ag, question): asks, and reads a line of standard input. 1 yes, 0 no, or 0x100 and br's status after its message
.p2align 2
ag_yes:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: the answer
    mov x9, x0
    mov x0, x1
    mov x1, x9
    bl ag_say
    ADDR x19, SYM(g_ctx)            // it has to be seen before the answer is given
    mov x0, #1
    ldp x1, x2, [x19, #CTX_OUT_PTR]
    bl SYM(write_all)
    str xzr, [x19, #CTX_OUT_LEN]
    mov x20, #0x1000                // room
    mov x21, #0                     // what is there
    mov x0, x20
    bl SYM(arena_alloc)
    mov x22, x0
1:  mov x0, #0
    add x1, x22, x21
    mov x2, #1
    bl SYM(sys_read)
    tbnz x0, #63, 6f
    cbz x0, 3f
    ldrb w9, [x22, x21]
    add x21, x21, #1
    cmp w9, #'\n'
    b.eq 3f
    cmp x21, x20
    b.lo 1b
    mov x0, x22
    mov x1, x20
    bl ag_more
    mov x22, x0
    lsl x20, x20, #1
    b 1b
3:  stp x22, x21, [sp, #48]
    cbz x21, 4f
    mov x0, x22
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 5f
    add x0, sp, #48
    bl SYM(text_trim)
    ldp x9, x10, [sp, #48]
    cmp x10, #1
    b.ne 4f
    ldrb w9, [x9]
    orr w9, w9, #0x20
    cmp w9, #'y'
    cset x0, eq
    b 9f
4:  mov x0, #0
    b 9f
5:  ADDR x0, ag_not_utf8
    mov x1, #ag_not_utf8_len
    b 7f
6:  add x1, sp, #48
    bl SYM(error_os)
    ldp x0, x1, [sp, #48]
7:  bl SYM(error_io)
    orr x0, x0, #0x100
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ag_backup(ag): the file as it is, beside it. If that isn't possible br says so, and goes on
.p2align 2
ag_backup:
    SAVE
    mov x19, x0
    ADDR x0, ag_bak
    mov x1, x19
    add x2, x19, #AG(IX_BACKUP)
    bl ag_text
    mov x0, #AT_FDCWD
    ldr x1, [x19, #AG(IX_BACKUP)]
    add x2, x19, #AG_STAT
    bl SYM(sys_statat)
    mov x3, #0
    cmn x0, #E_NOENT
    b.eq 1f
    cbnz x0, 4f
    add x9, x19, #AG_STAT
    LOAD_MODE w10, x9
    and w3, w10, #0xfff
    and w9, w10, #S_IFMT
    ADDR x20, ag_bak_link
    cmp w9, #S_IFLNK
    b.eq 5f
    ADDR x20, ag_bak_odd
    cmp w9, #S_IFREG
    b.ne 5f
1:  ldr x0, [x19, #AG(IX_BACKUP)]
    ldp x1, x2, [x19, #AG_TEXT]
    bl SYM(file_put_mode)
    cbnz x0, 4f
    ldr x9, [x19, #AG_MODE]
    cbnz x9, 9f                     // MODE_PLAIN says it, the others don't
    ADDR x0, ag_bak_made
    mov x1, x19
    bl ag_say
    b 9f
4:  add x1, x19, #AG(IX_ERR)
    bl SYM(error_os)
    ADDR x20, ag_bak_error
5:  ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    mov x0, x20
    mov x1, x19
    bl ag_say
    mov x0, x21
    bl SYM(out_as_note_first)
    stp xzr, xzr, [x19, #AG(IX_BACKUP)]
9:  BACK

// ag_write(ag): AG_NEXT into the file. 0, or a status after br's message
.p2align 2
ag_write:
    SAVE
    mov x19, x0
    mov x0, #AT_FDCWD
    ldr x1, [x19, #AG(IX_PATH)]
    add x2, x19, #AG_STAT
    bl SYM(sys_statat)
    mov x3, #0
    cbnz x0, 2f
    ldr x9, [x19, #AG(IX_NEW)]
    cbnz x9, 1f
    add x9, x19, #AG_STAT
    LOAD_MODE w10, x9
    and w3, w10, #0xfff
    b 2f
1:  ADDR x0, ag_there               // a folder has this name
    mov x1, x19
    add x2, x19, #AG(IX_ERR)
    bl ag_text
    ldp x0, x1, [x19, #AG(IX_ERR)]
    bl SYM(error_config)
    b 9f
2:  ldr x0, [x19, #AG(IX_PATH)]
    ldp x1, x2, [x19, #AG_NEXT]
    str x2, [x19, #AG(IX_BYTES)]
    bl SYM(file_put_mode)
    cbz x0, 9f
    add x1, x19, #AG(IX_ERR)
    bl SYM(error_os)
    ldp x0, x1, [x19, #AG(IX_ERR)]
    bl SYM(error_io)
9:  BACK

// ag_change(ag, the answer of --dry-run, the question, the answer when it is done). A status or NOT_MINE
.p2align 2
ag_change:
    SAVE
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x23, [x19, #AG_ASKED]
    tbnz x23, #3, 8f                // ASKS_DRY
    tbnz x23, #4, 2f                // ASKS_FORCE
    ldr x9, [x19, #AG_MODE]
    cmp x9, #MODE_JSON
    b.ne 1f
    ADDR x0, ag_f_force
    ADDR x1, ag_forced
    mov x2, #ag_forced_len
    bl SYM(error_validation)
    b 9f
1:  mov x0, x19
    mov x1, x21
    bl ag_yes
    cmp x0, #1
    b.eq 2f
    and x0, x0, #0xff
    cbnz x0, 9f
    PUT ag_aborted
    mov x0, #0
    b 9f
2:  ldr x9, [x19, #AG(IX_NEW)]
    cbnz x9, 3f
    mov x0, x19
    bl ag_backup
3:  mov x0, x19
    bl ag_write
    cbnz x0, 9f
    mov x20, x22
8:  mov x0, x19
    mov x1, x20
    bl ag_tell
9:  BACK

// ag_check(ag): what is there, or with --dry-run what would be done
.p2align 2
ag_check:
    SAVE
    mov x19, x0
    ldr x20, [x19, #AG_ASKED]
    tbnz x20, #3, 4f                // ASKS_DRY
    ADDR x1, ag_nothing
    ldr x9, [x19, #AG(IX_FOUND)]
    cbz x9, 8f
    ADDR x1, ag_unread
    ldr x9, [x19, #AG(IX_ERR)]
    cbnz x9, 8f
    ADDR x1, ag_legacy
    ldr x9, [x19, #AG(IX_LEGACY)]
    cbnz x9, 8f
    ADDR x1, ag_old
    ldr x9, [x19, #AG(IX_UPGRADE)]
    cbnz x9, 8f
    ADDR x1, ag_now
    ldr x9, [x19, #AG(IX_HAS)]
    cbnz x9, 8f
    ADDR x1, ag_without
    b 8f
4:  ldr x9, [x19, #AG(IX_FOUND)]
    cbnz x9, 5f
    ldp x9, x10, [x19, #AG(IX_PATH)]
    stp x9, x10, [x19, #AG(IX_SHOWN)]
    GIVE AG(IX_WOULD), ag_create
    mov x0, x19
    ADDR x1, ag_dry_new
    bl ag_tell
    cbnz x0, 9f
    ldr x9, [x19, #AG_MODE]
    cmp x9, #MODE_RICH
    b.ne 9f
    ADDR x9, ag_blurb
    mov x10, #FIRST_LINES
    stp x9, x10, [x19, #AG(IX_FIRST)]
    ADDR x1, ag_preview
    b 8f
5:  GIVE AG(IX_WOULD), ag_none
    ADDR x1, ag_dry_unread
    ldr x9, [x19, #AG(IX_ERR)]
    cbnz x9, 8f
    ldr x9, [x19, #AG(IX_UPGRADE)]
    cbnz x9, 6f
    ADDR x1, ag_dry_now
    ldr x9, [x19, #AG(IX_HAS)]
    cbnz x9, 8f
    GIVE AG(IX_WOULD), ag_add
    ADDR x1, ag_dry_add
    b 8f
6:  GIVE AG(IX_WOULD), ag_update
    ADDR x1, ag_dry_up
8:  mov x0, x19
    bl ag_tell
9:  BACK

// ASKS option, bit: whether the option is there. x19: ag
.macro ASKS option, bit
    add x0, x19, #AG_LINE
    mov w1, #\option
    bl SYM(line_flag)
    cbz x0, 78f
    ldr x9, [x19, #AG_ASKED]
    orr x9, x9, #\bit
    str x9, [x19, #AG_ASKED]
78:
.endm

// int64_t cmd_agents(void)
FN(cmd_agents)
    SAVE
    mov x0, #AG_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_AGENTS
    add x1, x19, #AG_LINE
    bl SYM(asked_line)
    cbnz x0, .Lag_not_mine
    GIVE AG(IX_BLURB), ag_blurb
    ASKS OPT_ADD, ASKS_ADD
    ASKS OPT_REMOVE, ASKS_REMOVE
    ASKS OPT_UPDATE, ASKS_UPDATE
    ASKS OPT_DRY_RUN, ASKS_DRY
    ASKS OPT_FORCE, ASKS_FORCE

    // How it prints. If the environment asks for TOON, br has plain text here
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tst x10, #F_TOON
    b.eq 1f
    mov x11, #(F_TOON | F_JSON)
    bic x10, x10, x11
    str x10, [x9, #CTX_FLAGS]
    b 3f
1:  mov x20, #MODE_JSON
    tst x10, #F_JSON
    b.ne 2f
    tst x10, #F_QUIET
    b.ne 3f
    bl SYM(rich_mode)
    cbz x0, 3f
    tbnz x0, #63, .Lag_not_mine
    bl SYM(rich_width)
    tbnz x0, #63, .Lag_not_mine
    mov x20, #MODE_RICH
2:  str x20, [x19, #AG_MODE]

3:  ADDR x0, ag_dot
    add x1, x19, #AG(IX_CWD)
    bl SYM(file_canon_dir)
    cbnz x0, .Lag_not_mine
    ldp x0, x1, [x19, #AG(IX_CWD)]
    bl SYM(k_utf8)
    cbz x0, .Lag_not_mine
    ldr x9, [x19, #AG_MODE]
    cmp x9, #MODE_RICH
    b.ne 4f
    add x0, x19, #AG(IX_CWD)
    bl ag_is_clean
    cbz x0, .Lag_not_mine

4:  ldr x20, [x19, #AG_ASKED]
    tbnz x20, #3, 5f                // ASKS_DRY
    tst x20, #(ASKS_ADD | ASKS_REMOVE | ASKS_UPDATE)
    b.eq 5f
    mov x0, x19
    bl ag_locks
    cbnz x0, .Lag_end
5:  mov x0, x19
    bl ag_root
    ldp x0, x1, [x19, #AG(IX_CWD)]
    ADDR x2, ag_names
    mov x3, #9
    add x4, x19, #AG(IX_PATH)
    bl SYM(path_join)
    mov x0, x19
    bl ag_look
    // where br looked: errors say it in another way
    ldr x9, [x19, #(AG(IX_CWD) + 8)]
    ldr x10, [x19, #(AG(IX_ROOT) + 8)]
    ADDR x11, ag_in
    ADDR x12, ag_not_in
    ADDR x13, ag_between
    ADDR x14, ag_not_between
    cmp x9, x10
    csel x11, x11, x13, eq
    csel x12, x12, x14, eq
    tst x20, #(ASKS_ADD | ASKS_REMOVE | ASKS_UPDATE)
    csel x0, x11, x12, eq
    mov x1, x19
    add x2, x19, #AG(IX_WHERE)
    bl ag_text
    tbnz x20, #0, .Lag_add
    tbnz x20, #1, .Lag_remove
    tbnz x20, #2, .Lag_update
    mov x0, x19
    bl ag_check
    b .Lag_end

.Lag_add:
    ldr x9, [x19, #AG(IX_HAS)]
    ldr x20, [x19, #AG(IX_UPGRADE)]
    ADDR x1, ag_add_now
    cmp x9, x20
    b.hi .Lag_tell
    GIVE AG(IX_VERB), ag_add
    ldr x9, [x19, #AG(IX_ERR)]
    cbnz x9, .Lag_unread
    cbnz x20, .Lag_update
    ldr x9, [x19, #AG(IX_FOUND)]
    eor x9, x9, #1
    str x9, [x19, #AG(IX_NEW)]
    add x0, x19, #AG_TEXT
    add x1, x19, #AG_NEXT
    bl ag_append
    ADDR x1, ag_add_dry
    ADDR x3, ag_added
    ADDR x2, ag_q_new
    ldr x9, [x19, #AG(IX_NEW)]
    cbnz x9, .Lag_change
    ADDR x2, ag_q_add
    b .Lag_change

.Lag_remove:
    GIVE AG(IX_VERB), ag_remove
    ldr x9, [x19, #AG(IX_FOUND)]
    cbz x9, .Lag_not_found
    ldr x9, [x19, #AG(IX_ERR)]
    cbnz x9, .Lag_unread
    ADDR x1, ag_remove_no
    ldr x9, [x19, #AG(IX_HAS)]
    cbz x9, .Lag_tell
    mov x0, x19
    bl ag_without_any
    ADDR x1, ag_remove_dry
    ADDR x2, ag_q_remove
    ADDR x3, ag_removed
    b .Lag_change

.Lag_update:
    GIVE AG(IX_VERB), ag_update
    ldr x9, [x19, #AG(IX_FOUND)]
    cbz x9, .Lag_not_found
    ldr x9, [x19, #AG(IX_ERR)]
    cbnz x9, .Lag_unread
    ADDR x1, ag_update_no
    ldr x9, [x19, #AG(IX_UPGRADE)]
    cbz x9, .Lag_tell
    mov x0, x19
    bl ag_without_any
    add x0, x19, #AG_NEXT
    add x1, x19, #AG_NEXT
    bl ag_append
    ADDR x1, ag_update_dry
    ADDR x2, ag_q_update
    ADDR x3, ag_updated
.Lag_change:
    mov x0, x19
    bl ag_change
    b .Lag_end

.Lag_tell:
    mov x0, x19
    bl ag_tell
    b .Lag_end
.Lag_not_found:
    ADDR x0, ag_f_file
    ldp x1, x2, [x19, #AG(IX_WHERE)]
    bl SYM(error_validation)
    b .Lag_end
.Lag_unread:
    ADDR x0, ag_cannot
    mov x1, x19
    add x2, x19, #AG(IX_WHERE)
    bl ag_text
    ldp x0, x1, [x19, #AG(IX_WHERE)]
    bl SYM(error_config)
    b .Lag_end
.Lag_not_mine:
    mov x0, #NOT_MINE
.Lag_end:
    mov x20, x0
    ldr x9, [x19, #(AG_HOLD + H_HELD)]
    cbz x9, 1f
    add x0, x19, #AG_HOLD
    bl SYM(hold_drop)
1:  mov x0, x20
    BACK
END(cmd_agents)

NOTE_STACK
