// damage.S (arm64): br's engine diagnostics for damaged SQLite databases (header, rollback journal,
// B-tree pages & cell pointers, sqlite_master schema reload, sqlite_sequence, metadata/pending-merge).
// Rules: S40, S56, S65 (44-err-conflict); beads_rattle shell/src/conflict.rt, conflict/sqlite.rt, store.rt.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"

// refuse.S flags (matching br/next/refuse.S)
#define REFUSE_KIND_DB       0
#define REFUSE_KIND_CONFLICT 1
#define REFUSE_KIND_CONFIG   2
#define REFUSE_BUSY          4
#define REFUSE_WARN_ONLY     8
#define REFUSE_LOCKED        16
#define REFUSE_FAULT         32
#define REFUSE_NO_LOCK       64
#define RF_DISP_SKIP         0
#define RF_DISP_REFUSE       1
#define RF_DISP_READONLY     2

// damage_open_failed flags:
#define DMG_LOCKED           1      // caller already holds HOLD_TWO
#define DMG_NO_DB            2      // called from --no-db DB precheck
#define DMG_NEED_IMPORT      4      // read-only caller needs auto-import (writable open required)

#define S_IFMT               0170000
#define S_IFREG              0100000
#define S_IFDIR              0040000
#define S_IFLNK              0120000

// DMG_DB struct (112 bytes, arena-allocated)
#define DD_MAIN              0      // STR (16)
#define DD_WAL               16     // STR (16)
#define DD_WAL_TAB           32     // const uint8_t ** (or 0)
#define DD_WAL_CAP           40     // uint64_t (entries in wal_tab)
#define DD_PAGE_SIZE         48     // uint64_t
#define DD_USABLE            56     // uint64_t
#define DD_VIS_PAGES         64     // uint64_t
#define DD_ENCODING          72     // uint32_t
#define DD_LARGEST_ROOT      76     // uint32_t
#define DD_FREELIST          80     // uint32_t: the first page of the free list
#define DD_HDR_UVER          84     // uint32_t
#define DD_EFF_UVER          88     // uint32_t
#define DD_COOKIE            92     // uint32_t
#define DD_FREE_COUNT        96     // uint32_t: how many pages the header says are free
#define DD_SIZE              112

// DMG_ITEM struct (112 bytes, one decoded sqlite_master row)
#define DI_TYPE              0      // STR (16)
#define DI_NAME              16     // STR (16)
#define DI_TBL               32     // STR (16)
#define DI_SQL               48     // STR (16, p==0 if NULL)
#define DI_ROOT              64     // uint64_t
#define DI_PAGE              72     // uint64_t
#define DI_ROWID             80     // uint64_t
#define DI_AUTO_SLOTS        88     // uint64_t (for tables)
#define DI_FOUND_MASK        96     // uint64_t (bitmask of found autoindex slots 1..63)
#define DI_SIZE              112

// Dynamic vector header (24 bytes)
#define DVEC_PTR             0
#define DVEC_LEN             8
#define DVEC_CAP             16
#define DVEC_SIZE            24

// Schema walk context (48 bytes)
#define DSW_DDB              0
#define DSW_VEC              8      // DVEC (24 bytes)
#define DSW_SIZE             32

RODATA
dmg_env_rust_log:    .asciz "RUST_LOG="
dmg_env_trusted:     .asciz "FSQLITE_TRUSTED_UNIX_"
dmg_sqlite_magic:    .ascii "SQLite format 3\0"
dmg_hex_digits:      .ascii "0123456789abcdef"

dmg_suf_journal:     .asciz "-journal"
dmg_suf_wal:         .asciz "-wal"
dmg_suf_shm:         .asciz "-shm"
dmg_suf_ns_gate:     .asciz "-fsqlite-ns-gate"
dmg_suf_ns_use:      .asciz "-fsqlite-ns-use"

TEXT_LIT dmg_s_db_pfx,       "Database error: "
TEXT_LIT dmg_s_mal_pfx,      "Database error: database disk image is malformed: "
TEXT_LIT dmg_s_isdir,        "Database error: I/O error: Is a directory (os error 21)"
TEXT_LIT dmg_s_jtrunc1,      "Database error: database disk image is malformed: rollback journal has a nonzero truncated magic: "
TEXT_LIT dmg_s_bytes,        " bytes"
TEXT_LIT dmg_s_hdr_ps,       "Database error: database disk image is malformed: invalid database header: invalid page size encoding: "
TEXT_LIT dmg_s_hdr_rv1,      "Database error: database disk image is malformed: invalid database header: unsupported read format version: read_version="
TEXT_LIT dmg_s_hdr_rv2,      " max_supported=2"
TEXT_LIT dmg_s_hdr_fr1,      "Database error: database disk image is malformed: invalid database header: invalid payload fractions: max="
TEXT_LIT dmg_s_hdr_fr2,      " min="
TEXT_LIT dmg_s_hdr_fr3,      " leaf="
TEXT_LIT dmg_s_hdr_sf,       "Database error: database disk image is malformed: invalid database header: invalid schema format: "
TEXT_LIT dmg_s_hdr_enc,      "Database error: database disk image is malformed: invalid database header: invalid text encoding: "
TEXT_LIT dmg_s_newer1,       "Database error: this database was written by a newer fsqlite (1 vs "
TEXT_LIT dmg_s_newer2,       "); refusing to open to prevent corruption. Either upgrade fsqlite or restore from a pre-upgrade backup"
TEXT_LIT dmg_s_pend_miss,    "Pending sync-merge state is unknown because the database schema is missing or unreadable"
TEXT_LIT dmg_s_pend_sc1,     "Sync conflict: Pending sync-merge state is unknown because database '"
TEXT_LIT dmg_s_pend_sc2,     "' does not have the current supported schema"

TEXT_LIT dmg_s_pg0,          "Database error: database disk image is malformed: invalid page number 0"
TEXT_LIT dmg_s_short1,       "Database error: database disk image is malformed: short read fetching committed page 1: got "
TEXT_LIT dmg_s_shortn,       "Database error: database disk image is malformed: short read fetching page "
TEXT_LIT dmg_s_short_got,    ": got "
TEXT_LIT dmg_s_snap1,        "Database error: database is busy (snapshot conflict on pages: page "
TEXT_LIT dmg_s_snap2,        " > snapshot db_size "
TEXT_LIT dmg_s_snap3,        " (latest: "
TEXT_LIT dmg_s_snap4,        "))"
TEXT_LIT dmg_s_of,           " of "
TEXT_LIT dmg_s_bt_parse1,    "Database error: database disk image is malformed: failed to parse B-tree page "
TEXT_LIT dmg_s_bt_parse2,    " at header offset "
TEXT_LIT dmg_s_bt_short,     ": database disk image is malformed: page too short"
TEXT_LIT dmg_s_bt_type,      ": database disk image is malformed: invalid B-tree page type flag: 0x"
TEXT_LIT dmg_s_ptr_past1,    "Database error: database disk image is malformed: cell pointer array extends past page: "
TEXT_LIT dmg_s_ptr_past2,    " pointers at offset "
TEXT_LIT dmg_s_cc_out1,      "Database error: database disk image is malformed: non-empty page cell content offset "
TEXT_LIT dmg_s_cc_out2,      " starts outside page of "
TEXT_LIT dmg_s_overlap1,     "Database error: database disk image is malformed: cell pointer array overlaps with cell content area: ptr_end="
TEXT_LIT dmg_s_overlap2,     " > content="
TEXT_LIT dmg_s_ptr_out1,     "Database error: database disk image is malformed: cell pointer outside the cell content area: pointers span ["
TEXT_LIT dmg_s_comma_sp,     ", "
TEXT_LIT dmg_s_ptr_out2,     "], valid range is ["
TEXT_LIT dmg_s_rparen,       ")"
TEXT_LIT dmg_s_cell_past,    "Database error: database disk image is malformed: cell extends past usable page size (payload bytes)"
TEXT_LIT dmg_s_ovf_bad,      "Database error: database disk image is malformed: invalid overflow chain"
TEXT_LIT dmg_s_cycle,        "Database error: database disk image is malformed: B-tree cycle on page "
TEXT_LIT dmg_s_trunc_var,    "Database error: database disk image is malformed: truncated cell varint"
TEXT_LIT dmg_s_trunc_rid,    "Database error: database disk image is malformed: truncated rowid varint"
TEXT_LIT dmg_s_sm_rec1,      "Database error: database disk image is malformed: sqlite_master row "
TEXT_LIT dmg_s_sm_rec2,      " payload is not a valid SQLite record"
TEXT_LIT dmg_s_bad_rec,      "Database error: database disk image is malformed: invalid SQLite record"

TEXT_LIT dmg_s_sm_type1,     "Database error: database disk image is malformed: sqlite_master entry `"
TEXT_LIT dmg_s_sm_type2,     "` has unsupported type `"
TEXT_LIT dmg_s_btick,        "`"
TEXT_LIT dmg_s_sm_tbl1,      "Database error: database disk image is malformed: sqlite_master table `"
TEXT_LIT dmg_s_sm_tbl2,      "` has mismatched tbl_name `"
TEXT_LIT dmg_s_sm_dup1,      "Database error: database disk image is malformed: sqlite_master contains duplicate index entries for `"
TEXT_LIT dmg_s_sm_and,       "` and `"
TEXT_LIT dmg_s_sm_root0,     "` has invalid rootpage 0"
TEXT_LIT dmg_s_sm_root1a,    "Database error: database disk image is malformed: sqlite_master rootpage 1 is shared by sqlite_master and "
TEXT_LIT dmg_s_sp_btick,     " `"
TEXT_LIT dmg_s_sm_gt1,       "Database error: database disk image is malformed: sqlite_master "
TEXT_LIT dmg_s_sm_gt2,       "` has rootpage "
TEXT_LIT dmg_s_sm_gt3,       ", which exceeds the visible database page count "
TEXT_LIT dmg_s_sm_av2,       "` uses auto-vacuum pointer-map rootpage 2"
TEXT_LIT dmg_s_sm_shr1,      "Database error: database disk image is malformed: sqlite_master rootpage "
TEXT_LIT dmg_s_sm_shr2,      " is shared by "
TEXT_LIT dmg_s_sm_shr3,      "` and "
TEXT_LIT dmg_s_idx_miss1,    "Database error: database disk image is malformed: index `"
TEXT_LIT dmg_s_idx_miss2,    "` refers to missing ordinary table `"
TEXT_LIT dmg_s_imp_slot1,    "Database error: database disk image is malformed: implicit index `"
TEXT_LIT dmg_s_imp_slot2,    "` selects nonexistent declaration slot "
TEXT_LIT dmg_s_imp_slot3,    "` does not have a canonical autoindex name for table `"
TEXT_LIT dmg_s_on_tbl,       " on table `"
TEXT_LIT dmg_s_exp_col1,     "Database error: database disk image is malformed: explicit index `"
TEXT_LIT dmg_s_exp_col2,     "` collides with logical implicit index `"
TEXT_LIT dmg_s_ci_parse,     "Database error: database disk image is malformed: could not parse CREATE INDEX SQL for `"
TEXT_LIT dmg_s_ci_decl1,     "Database error: database disk image is malformed: CREATE INDEX SQL for `"
TEXT_LIT dmg_s_ci_decl2,     "` declares index `"
TEXT_LIT dmg_s_ci_decl3,     "` instead of `"
TEXT_LIT dmg_s_ci_col1,      "Database error: database disk image is malformed: invalid explicit index `"
TEXT_LIT dmg_s_ci_col2,      "` during schema reload: column "
TEXT_LIT dmg_s_ci_col3,      " not found in table "
TEXT_LIT dmg_s_miss_slot1,   "Database error: database disk image is malformed: sqlite_master is missing implicit autoindex slot "
TEXT_LIT dmg_s_for_tbl,      " for table `"

TEXT_LIT dmg_s_no_meta,      "Database error: no such table: metadata"
TEXT_LIT dmg_s_openread,     "Database error: internal error: OpenRead failed: could not open storage cursor on root page "
TEXT_LIT dmg_s_trig1,        "schema application refused: persistent trigger \""
TEXT_LIT dmg_s_trig2,        "\" is outside the canonical schema contract"
TEXT_LIT dmg_s_dbfull,       "database is full"

// Pending sync-merge refusal messages (matching conflict.rt::diagnose_pending_rows / pending_rows_state)
TEXT_LIT dmg_s_pm_nodb1,     "Refusing no-DB JSONL mutation while pending sync-merge state is "
TEXT_LIT dmg_s_pm_nodb2,     ": "
TEXT_LIT dmg_s_pm_nodb3,     ". The database saga owns this JSONL generation; rerun `br sync --merge` without `--no-db` to reconcile it first"
TEXT_LIT dmg_s_pm_db1,       "Refusing non-merge mutation while pending sync-merge state is "
TEXT_LIT dmg_s_pm_db2,       " (phase=unknown, receipt=unvalidated): "
TEXT_LIT dmg_s_pm_db3,       ". Run `br sync --merge` to resume and verify artifact reconciliation first"
TEXT_LIT dmg_s_pm_mal,       "malformed"
TEXT_LIT dmg_s_pm_leg,       "legacy"
TEXT_LIT dmg_s_pm_both1,     "Found both legacy ("
TEXT_LIT dmg_s_pm_both2,     ") and current ("
TEXT_LIT dmg_s_pm_both3,     ") pending sync-merge metadata row(s); competing receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT dmg_s_pm_ldup1,     "Found "
TEXT_LIT dmg_s_pm_ldup2,     " legacy pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT dmg_s_pm_cdup2,     " current pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
TEXT_LIT dmg_s_pm_lemp,      "Legacy pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT dmg_s_pm_leg1,      "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation (1 metadata row(s))"
TEXT_LIT dmg_s_pm_cemp,      "Current pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
TEXT_LIT dmg_s_pm_cobj,      "Current pending sync-merge receipt is not valid JSON for schema v2: missing field `schema_version` at line 1 column 2"

// Schema keywords & identifiers
TEXT_LIT dmg_k_table,        "table"
TEXT_LIT dmg_k_index,        "index"
TEXT_LIT dmg_k_view,         "view"
TEXT_LIT dmg_k_trigger,      "trigger"
TEXT_LIT dmg_k_seq,          "sqlite_sequence"
TEXT_LIT dmg_k_meta,         "metadata"
TEXT_LIT dmg_k_exphash,      "export_hashes"
TEXT_LIT dmg_k_idx_meta,     "idx_metadata_key"
TEXT_LIT dmg_k_pend1,        "sync_merge_pending_v1"
TEXT_LIT dmg_k_pend2,        "sync_merge_pending_v2"
TEXT_LIT dmg_k_auto_pfx,     "sqlite_autoindex_"
TEXT_LIT dmg_k_create,       "create"
TEXT_LIT dmg_k_unique,       "unique"
TEXT_LIT dmg_k_if,           "if"
TEXT_LIT dmg_k_not,          "not"
TEXT_LIT dmg_k_exists,       "exists"
TEXT_LIT dmg_k_on,           "on"
TEXT_LIT dmg_k_collate,      "collate"
TEXT_LIT dmg_k_asc,          "asc"
TEXT_LIT dmg_k_desc,         "desc"
TEXT_LIT dmg_k_where,        "where"
TEXT_LIT dmg_k_UNIQUE,       "UNIQUE"
TEXT_LIT dmg_k_PK,           "PRIMARY KEY"
TEXT_LIT dmg_k_INTEGER_SP,   "INTEGER "
TEXT_LIT dmg_k_witness,      "runtime_schema_witness_v1"
TEXT_LIT dmg_s_wit_pfx,      "schema-19.contract-"
TEXT_LIT dmg_s_wit_cook,     ".cookie-"

// Auto-recovery refused & header version mismatch strings
TEXT_LIT dmg_s_rec_dir,      SEP_S ".br_recovery"
TEXT_LIT dmg_s_rec_rel,      ".br_recovery"
TEXT_LIT dmg_s_ar1,          "Automatic database recovery refused because unflushed-state preservation could not be established:\n- the original database could not be opened ("
TEXT_LIT dmg_s_ar2,          "); unflushed tombstones, dirty issues, and their relationships could not be read\nThe database was not replaced. Keep the current database family at '"
TEXT_LIT dmg_s_keep1,        "Automatic database recovery refused because unflushed-state preservation could not be established:"
TEXT_LIT dmg_s_keep2,        "\nThe database was not replaced. Keep the current database family at '"
TEXT_LIT dmg_s_ar3,          "' and any previously retained recovery files in '"
TEXT_LIT dmg_s_ar4,          "'. Run `br doctor` to inspect the damage, then use `br doctor --repair` for explicit best-effort repair and review its preservation warnings. A repair can only preserve state it can read; retained files are not proof that unreadable changes can be recovered."
TEXT_LIT dmg_s_smiss1,       "Database error: database disk image is malformed: table rowid seek on root "
TEXT_LIT dmg_s_smiss2,       " missed scan-visible rowid "
TEXT_LIT dmg_s_smiss3,       " on successor page "
TEXT_LIT dmg_s_car1,         "automatic database recovery failed after comment add write for issue '"
TEXT_LIT dmg_s_car2,         "'; original write error: "
TEXT_LIT dmg_s_lar1,         "automatic database recovery failed after label add write for issue '"
TEXT_LIT dmg_s_dar,          "automatic database recovery failed after defer write; original write error: "
TEXT_LIT dmg_s_art1,         "Automatic database recovery refused because unflushed-state preservation could not be established:\n- the tombstone issue IDs could not be read before the rebuild ("
TEXT_LIT dmg_s_ard1,         "Automatic database recovery refused because unflushed-state preservation could not be established:\n- the dirty-issue markers could not be read before the rebuild ("
TEXT_LIT dmg_s_art2,         "); preservation of unflushed local state could not be established\nThe database was not replaced. Keep the current database family at '"
TEXT_LIT dmg_s_hdr_small1,   "Database error: database disk image is malformed: database file too small for header: "
TEXT_LIT dmg_s_hdr_small2,   " bytes (< 100)"
TEXT_LIT dmg_s_hdr_magic,    "Database error: database disk image is malformed: invalid database header: invalid database header magic"
TEXT_LIT dmg_s_pay1,         "Database error: database disk image is malformed: table `labels` rowid "
TEXT_LIT dmg_s_pay2,         " stores "
TEXT_LIT dmg_s_pay3,         " payload columns but schema allows at most 2"
TEXT_LIT dmg_s_ver_w,        "Database error: database disk image is malformed: database header has incompatible file-format versions: write="
TEXT_LIT dmg_s_ver_r,        ", read="
TEXT_LIT dmg_s_fl1,          "Database error: database disk image is malformed: freelist trunk "
TEXT_LIT dmg_s_fl2,          " leaf_count "
TEXT_LIT dmg_s_fl_loop,      "Database error: database disk image is malformed: freelist loop detected at trunk page "
TEXT_LIT dmg_s_fl3,          " exceeds max "
TEXT_LIT dmg_s_fl_use1,      "Database error: database disk image is malformed: sqlite_master "
TEXT_LIT dmg_s_fl_use2,      " `"
TEXT_LIT dmg_s_fl_use3,      "` uses free rootpage "
TEXT_LIT dmg_s_rt_incomp,    "Configuration error: runtime schema remains incompatible after repair"
TEXT_LIT dmg_s_ns_unsafe1,   "Sync conflict: Refusing unsafe fsqlite namespace sidecar "
TEXT_LIT dmg_s_ns_unsafe2,   ": expected a regular file, not a symlink or special file"
TEXT_LIT dmg_s_unable1,      "Database error: unable to open database file: '"
TEXT_LIT dmg_s_unable2,      "'"
TEXT_LIT dmg_s_perm,         "Database error: I/O error: Permission denied (os error 13)"
TEXT_LIT dmg_s_shm_notreg,   "Sync conflict: Refusing schema preflight because the SHM path is not a regular file"
TEXT_LIT dmg_s_shm_perm,     "Sync conflict: SHM changed before its no-follow schema-preflight handle could be opened: Permission denied (os error 13)"

// All 165 sorted 64-bit SHA-256 prefixes of br 0.7.6 schema rows (store.rt OWN_ROWS)
.p2align 3
dmg_own_rows:
    .quad 0x02d3e160b6b59910, 0x076536f7589e2df2, 0x08d0df0d216f5e15, 0x09b3b5f33ffb3aa1
    .quad 0x0bbef87ad5d4f58d, 0x0d2201fae7fbf252, 0x0dae94744109de08, 0x0f7e3b56b3b48605
    .quad 0x1032218ccb6d900f, 0x117707622e95cb9f, 0x14c796e7b7cfeeff, 0x14f5ce1ff0081ce1
    .quad 0x166c189ae7d1e5b0, 0x16b7830bff8b09d9, 0x19f7f15eb3ea31b9, 0x1c5b395bad4d1651
    .quad 0x21252f3e33aee3ec, 0x21326da3c405f345, 0x22c9ff5e2763044f, 0x2393e75b78574657
    .quad 0x29234d88984a9ad0, 0x2a799049bebcceb8, 0x2a8cd42abace8caa, 0x2ab40b03ec611a7a
    .quad 0x2b0f544aab586d31, 0x2b334d8a26458e16, 0x2e24944442f3d711, 0x2fecb3609efe3828
    .quad 0x315bd799947bc9c9, 0x3196afa63d263f4c, 0x3750e4752d02121d, 0x39640d5e4275182a
    .quad 0x3a3ebb7cdfaf0366, 0x3a946ba1eb2ac43f, 0x3bd6c56c5b9090c0, 0x3c1f31e62354a22b
    .quad 0x3c2b8228bdbfd11e, 0x3ec5c5dede107bd4, 0x400b856e88794b9e, 0x432fa4826369b7e1
    .quad 0x44ee3f580c51b98c, 0x46934d7510cd2781, 0x491a0dc394723c16, 0x494dc8c0cc63fbd2
    .quad 0x49a487c31bf8285a, 0x49bd1c0b0c1304af, 0x4a9bf9c2d45baa0b, 0x4c83c40e31254b2b
    .quad 0x4e46be3648de2539, 0x4eeedb073e74eb54, 0x4eef34e9443356c7, 0x4f64e9204165221b
    .quad 0x501117d7b9c1a6d2, 0x5011d568440b4bdc, 0x5021fae752ae7ddd, 0x5072a14bb59fc4f7
    .quad 0x542dc82156ad51d5, 0x55957f55859d38e9, 0x568b2a11382f4c94, 0x59a375ff2c9197e0
    .quad 0x5c1cc4d99da6bb04, 0x5cb77b7790088faa, 0x60441115447ab2ea, 0x61b09cb0bcc50b5f
    .quad 0x61d6af8a993398bd, 0x623d6b4f0eda99e0, 0x62417268050d02bf, 0x633c6b305ac99c9c
    .quad 0x6676c2aa1a8a5cee, 0x689406a6e3dd6ba8, 0x6897db3e52ab1568, 0x6a603afd2a5e1d0d
    .quad 0x6b3d5047a0e76d23, 0x6f60648fdcded1c8, 0x718da11eb078dc6e, 0x76141740c91da0f3
    .quad 0x7661146032348d2f, 0x768e662bdf9c2d7c, 0x78bf519119302727, 0x78e4a6949b9b1436
    .quad 0x7a0133c3945fdabe, 0x7a8fc71fdaf88d18, 0x7aa2091f0b624e5c, 0x7c7352d89e8a5b85
    .quad 0x7e4bc7ba62a2d679, 0x7f97b40c650ec19b, 0x80266603187040f3, 0x809a59017ecb8073
    .quad 0x8426b20e1d6ba26f, 0x87a7c529aea247be, 0x87d704b3520050c6, 0x8a5a04b3e204c60d
    .quad 0x8d2cbd5bd8b8eb24, 0x8d42b50741725c3f, 0x94a45c3eb850aa24, 0x99b629a01d35352e
    .quad 0x9b6cfd9d9467ba06, 0x9bd94af191d33488, 0x9cf04d114b24d066, 0x9db781ad3cc9bba3
    .quad 0xa0095140767ba453, 0xa035edd15a7f7dfc, 0xa2e440485f271843, 0xa437d2fdb60d4c7e
    .quad 0xa4b8745e79951d5f, 0xa57c9579e3f8cc3a, 0xa67bcd9988052148, 0xa719a6fc629c3a60
    .quad 0xaa843a34b01666fc, 0xaa904d09af12bb9e, 0xaf593763fb7f208b, 0xb061e755a3e12dd1
    .quad 0xb64a0710a0583574, 0xb852cbaeccdadf69, 0xb9d6e9ace1469c1b, 0xba3126f95bb8374a
    .quad 0xbc61fc78c73adbdf, 0xbf468c77a2d28ff5, 0xc0c9a2d9cd1239a7, 0xc2894cc35690738a
    .quad 0xc42bd14a21d4c69f, 0xc69c40c4b48d1652, 0xc6d748062d0b61c7, 0xc8d337deefbdf11c
    .quad 0xc934aade2dafb749, 0xcb3290b1ed286959, 0xcbf82e30873c67bd, 0xcc387827462097fe
    .quad 0xce3a714a827f4024, 0xcf06b55627c35d68, 0xcf67beb14c54e3b7, 0xcfa1d31de798da43
    .quad 0xd0f2f71d83f3b4ec, 0xd1dc96822342eff3, 0xd1f16bba4831bbc9, 0xd2b09efad3ddccb3
    .quad 0xd356aa27c1e04217, 0xd47a621c3afeae5c, 0xd632f2dae6ba0edd, 0xd8146736109d1826
    .quad 0xda51c9fad251ea75, 0xde9bcccb799c398f, 0xdfca425cbbb43cf6, 0xe2bbe61ca8ccba5b
    .quad 0xe47d99f4caa0d3d9, 0xe7191efccbf0628e, 0xe735caf4164dfa6f, 0xe7df8bb89ffff649
    .quad 0xea9bddc58b6bab2f, 0xecb09d545ed49d9d, 0xed2a4e25f7390e6c, 0xed616c3fd6784b37
    .quad 0xed94b882d484bd67, 0xef51dbe5e1ca23ad, 0xf0910e482e6a0122, 0xf1adb7f70f75afbe
    .quad 0xf3c78036e1f29d94, 0xf72529cd346c736d, 0xf780815fd1ae291a, 0xf79b672d6c2c90d8
    .quad 0xf851f4ad214b6f47, 0xfa9fab2f1d6302ae, 0xfdaa440021baf056, 0xfdae4daf2c546ba9
    .quad 0xfde82b12c284ad85

// 58 SQL keywords (NUL-separated, double-NUL terminated) from conflict/sqlite.rt::SQL_KEYWORDS
dmg_sql_keywords:
    .asciz "add","all","alter","and","as","autoincrement","between","case","check","collate","commit"
    .asciz "constraint","create","default","deferrable","delete","distinct","drop","else","escape"
    .asciz "except","exists","foreign","from","group","having","in","index","insert","intersect"
    .asciz "into","is","isnull","join","limit","not","nothing","notnull","null","on","or","order"
    .asciz "primary","references","returning","select","set","table","then","to","transaction"
    .asciz "union","unique","update","using","values","when","where",""

TEXT

// ---- Basic utilities ----

// dmg_copy(x0 = dst, x1 = src, x2 = n) -> x0 = dst + n
.p2align 2
dmg_copy:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// dmg_c_len(x0 = C string) -> x0 = len
.p2align 2
dmg_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// dmg_join_suffix(x0 = p, x1 = n, x2 = suf C str) -> x0 = NUL-terminated path in arena
.p2align 2
dmg_join_suffix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl dmg_c_len
    mov x22, x0
    add x0, x20, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x19
    mov x2, x20
    bl dmg_copy
    mov x1, x21
    mov x2, x22
    bl dmg_copy
    strb wzr, [x0]
    mov x0, x23
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dmg_eq_ci(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> 1 if ASCII case-insensitive equal, else 0
.p2align 2
dmg_eq_ci:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    sub w7, w5, #'A'
    cmp w7, #25
    b.hi 2f
    add w5, w5, #32
2:  sub w7, w6, #'A'
    cmp w7, #25
    b.hi 3f
    add w6, w6, #32
3:  cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dmg_u16_be(x0 = buf, x1 = off) -> w0
.p2align 2
dmg_u16_be:
    ldrb w2, [x0, x1]
    add x1, x1, #1
    ldrb w3, [x0, x1]
    orr w0, w3, w2, lsl #8
    ret

// dmg_u32_be(x0 = buf, x1 = off) -> w0
.p2align 2
dmg_u32_be:
    ldrb w2, [x0, x1]
    add x1, x1, #1
    ldrb w3, [x0, x1]
    add x1, x1, #1
    ldrb w4, [x0, x1]
    add x1, x1, #1
    ldrb w5, [x0, x1]
    orr w0, w5, w4, lsl #8
    orr w0, w0, w3, lsl #16
    orr w0, w0, w2, lsl #24
    ret

// dmg_u32_le(x0 = buf, x1 = off) -> w0
.p2align 2
dmg_u32_le:
    ldrb w2, [x0, x1]
    add x1, x1, #1
    ldrb w3, [x0, x1]
    add x1, x1, #1
    ldrb w4, [x0, x1]
    add x1, x1, #1
    ldrb w5, [x0, x1]
    orr w0, w2, w3, lsl #8
    orr w0, w0, w4, lsl #16
    orr w0, w0, w5, lsl #24
    ret

// dmg_varint(x0 = buf, x1 = len, x2 = start, x3 = uint64_t *val_out) -> next_off (>=1) or 0 on truncated
.p2align 2
dmg_varint:
    mov x4, #0                      // val
    mov x5, #0                      // i
1:  cmp x5, #8
    b.hs 2f
    add x6, x2, x5
    cmp x6, x1
    b.hs 9f
    ldrb w7, [x0, x6]
    and x8, x7, #0x7f
    orr x4, x8, x4, lsl #7
    add x5, x5, #1
    tbz w7, #7, 3f
    b 1b
2:  add x6, x2, #8
    cmp x6, x1
    b.hs 9f
    ldrb w7, [x0, x6]
    orr x4, x7, x4, lsl #8
    mov x5, #9
3:  str x4, [x3]
    add x0, x2, x5
    ret
9:  mov x0, #0
    ret

// dmg_out_hex2(w0 = byte): appends 2 lowercase hex digits to g_ctx out buffer.
.p2align 2
dmg_out_hex2:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ADDR x9, dmg_hex_digits
    ubfx w10, w0, #4, #4
    and w11, w0, #15
    ldrb w10, [x9, x10]
    ldrb w11, [x9, x11]
    strb w10, [sp, #16]
    strb w11, [sp, #17]
    add x0, sp, #16
    mov x1, #2
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #32
    ret

// dmg_vec_push(x0 = DVEC *, x1 = elem_size) -> x0 = ptr to zeroed new slot
.p2align 2
dmg_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #DVEC_PTR]  // ptr, len
    ldr x23, [x19, #DVEC_CAP]
    cmp x22, x23
    b.lo 2f
    lsl x23, x23, #1
    mov x9, #32
    cmp x23, x9
    csel x23, x23, x9, hs
    mul x0, x23, x20
    bl SYM(arena_alloc)
    mov x9, x0
    mul x2, x22, x20
    mov x1, x21
    mov x21, x9
    bl dmg_copy
    str x21, [x19, #DVEC_PTR]
    str x23, [x19, #DVEC_CAP]
2:  mul x9, x22, x20
    add x0, x21, x9
    add x22, x22, #1
    str x22, [x19, #DVEC_LEN]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dmg_wal_checksum(x0 = data, x1 = len, w2 = s1, w3 = s2, w4 = big_endian, x5 = uint32_t out[2])
.p2align 2
dmg_wal_checksum:
    mov x6, #0
1:  add x7, x6, #8
    cmp x7, x1
    b.hi 9f
    cbnz w4, 2f
    ldrb w8, [x0, x6]
    add x9, x6, #1
    ldrb w10, [x0, x9]
    add x9, x6, #2
    ldrb w11, [x0, x9]
    add x9, x6, #3
    ldrb w12, [x0, x9]
    orr w8, w8, w10, lsl #8
    orr w8, w8, w11, lsl #16
    orr w8, w8, w12, lsl #24
    add x9, x6, #4
    ldrb w10, [x0, x9]
    add x9, x6, #5
    ldrb w11, [x0, x9]
    add x9, x6, #6
    ldrb w12, [x0, x9]
    add x9, x6, #7
    ldrb w13, [x0, x9]
    orr w10, w10, w11, lsl #8
    orr w10, w10, w12, lsl #16
    orr w10, w10, w13, lsl #24
    b 3f
2:  ldrb w13, [x0, x6]
    add x9, x6, #1
    ldrb w10, [x0, x9]
    add x9, x6, #2
    ldrb w11, [x0, x9]
    add x9, x6, #3
    ldrb w12, [x0, x9]
    orr w8, w12, w11, lsl #8
    orr w8, w8, w10, lsl #16
    orr w8, w8, w13, lsl #24
    add x9, x6, #4
    ldrb w13, [x0, x9]
    add x9, x6, #5
    ldrb w12, [x0, x9]
    add x9, x6, #6
    ldrb w11, [x0, x9]
    add x9, x6, #7
    ldrb w14, [x0, x9]
    orr w10, w14, w11, lsl #8
    orr w10, w10, w12, lsl #16
    orr w10, w10, w13, lsl #24
3:  add w2, w2, w8
    add w2, w2, w3
    add w3, w3, w10
    add w3, w3, w2
    add x6, x6, #8
    b 1b
9:  str w2, [x5]
    str w3, [x5, #4]
    ret

// dmg_decode_text(x0 = raw_p, x1 = raw_n, w2 = encoding, x3 = STR *out)
// Decodes SQLite text (UTF-8 lossy for enc<=1; UTF-16LE for enc==2; UTF-16BE for enc==3).
.p2align 2
dmg_decode_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // raw_p
    mov x20, x1                     // raw_n
    mov w21, w2                     // encoding
    mov x22, x3                     // out
    cmp w21, #2
    b.eq 10f
    cmp w21, #3
    b.eq 10f
    // UTF-8 (lossy via text_lossy)
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl SYM(text_lossy)
    b 99f
10: // UTF-16LE (enc==2) or UTF-16BE (enc==3): at most 3 bytes per 2 input bytes
    lsr x9, x20, #1
    add x0, x9, x9, lsl #1
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // dst start
    mov x9, x0                      // dst cur
    mov x10, #0                     // i
11: add x11, x10, #2
    cmp x11, x20
    b.hi 15f
    ldrb w12, [x19, x10]
    add x13, x10, #1
    ldrb w13, [x19, x13]
    cmp w21, #2
    b.ne 12f
    orr w14, w12, w13, lsl #8       // LE
    b 13f
12: orr w14, w13, w12, lsl #8       // BE
13: cmp w14, #0x80
    b.hs 131f
    strb w14, [x9], #1
    b 14f
131:
    cmp w14, #0x800
    b.hs 132f
    lsr w15, w14, #6
    orr w15, w15, #0xc0
    strb w15, [x9], #1
    and w15, w14, #0x3f
    orr w15, w15, #0x80
    strb w15, [x9], #1
    b 14f
132:
    lsr w15, w14, #12
    orr w15, w15, #0xe0
    strb w15, [x9], #1
    ubfx w15, w14, #6, #6
    orr w15, w15, #0x80
    strb w15, [x9], #1
    and w15, w14, #0x3f
    orr w15, w15, #0x80
    strb w15, [x9], #1
14: add x10, x10, #2
    b 11b
15: sub x10, x9, x23
    mov x0, x23
    mov x1, x10
    mov x2, x22
    bl SYM(text_lossy)
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Stage 0/1: Environment, Namespace Sidecar, Header, Journal, WAL/SHM ----

// dmg_has_trusted_env() -> 1 if any FSQLITE_TRUSTED_UNIX_* env var is set, else 0.
.p2align 2
dmg_has_trusted_env:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ENVP]
    cbz x9, 9f
1:  ldr x10, [x9], #8
    cbz x10, 9f
    ADDR x11, dmg_env_trusted
2:  ldrb w12, [x11], #1
    cbz w12, 8f
    ldrb w13, [x10], #1
    cmp w12, w13
    b.eq 2b
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dmg_ns_sidecars_safe(x0 = db_p, x1 = db_n) -> 0 if -fsqlite-ns-gate and -fsqlite-ns-use are absent or safe regular files, else 1.
.p2align 2
dmg_ns_sidecars_safe:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // 0 = gate, 1 = use
1:  ADDR x2, dmg_suf_ns_gate
    cbz x21, 2f
    ADDR x2, dmg_suf_ns_use
2:  mov x0, x19
    mov x1, x20
    bl dmg_join_suffix
    mov x22, x0
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 5f
    tbnz x0, #63, 9f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
    ldr w11, [x9, #STAT_LINKS_OFF]
#endif
    and w12, w10, #S_IFMT
    cmp w12, #S_IFREG
    b.ne 9f                         // symlink / dir / fifo -> defer to lane 1
    cmp w11, #1
    b.ne 9f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbz x21, 3f
    cmp x12, #40
    b.hi 9f
3:  mov x0, x22
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    bl SYM(sys_close)
5:  add x21, x21, #1
    cmp x21, #2
    b.lo 1b
    mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// dmg_check_header(x0 = head_p, x1 = head_n, x2 = STR *err_out) -> 1 if header error written, 0 if ok.
.p2align 2
dmg_check_header:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // head_p
    mov x20, x2                     // err_out
    cmp x1, #100
    b.lo 80f

    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]     // saved out_len

    // 1. Page size encoding (bytes 16..17 BE)
    mov x0, x19
    mov x1, #16
    bl dmg_u16_be
    mov w22, w0                     // enc_ps
    cmp w22, #1
    b.ne 1f
    mov w9, #65536
    b 2f
1:  mov w9, w22
2:  cmp w9, #512
    b.lo 10f
    mov w10, #65536
    cmp w9, w10
    b.hi 10f
    sub w10, w9, #1
    tst w9, w10
    b.eq 20f
10: ADDR x0, dmg_s_hdr_ps
    mov x1, #dmg_s_hdr_ps_len
    bl SYM(out_bytes)
    mov w0, w22
    bl SYM(out_u64)
    b 90f

20: // 2. Read format version (byte 19 > 2)
    ldrb w22, [x19, #19]
    cmp w22, #2
    b.ls 30f
    ADDR x0, dmg_s_hdr_rv1
    mov x1, #dmg_s_hdr_rv1_len
    bl SYM(out_bytes)
    mov w0, w22
    bl SYM(out_u64)
    ADDR x0, dmg_s_hdr_rv2
    mov x1, #dmg_s_hdr_rv2_len
    bl SYM(out_bytes)
    b 90f

30: // 3. Payload fractions (bytes 21,22,23 must be 64, 32, 32)
    ldrb w9, [x19, #21]
    ldrb w10, [x19, #22]
    ldrb w11, [x19, #23]
    cmp w9, #64
    b.ne 31f
    cmp w10, #32
    b.ne 31f
    cmp w11, #32
    b.eq 40f
31: ADDR x0, dmg_s_hdr_fr1
    mov x1, #dmg_s_hdr_fr1_len
    bl SYM(out_bytes)
    ldrb w0, [x19, #21]
    bl SYM(out_u64)
    ADDR x0, dmg_s_hdr_fr2
    mov x1, #dmg_s_hdr_fr2_len
    bl SYM(out_bytes)
    ldrb w0, [x19, #22]
    bl SYM(out_u64)
    ADDR x0, dmg_s_hdr_fr3
    mov x1, #dmg_s_hdr_fr3_len
    bl SYM(out_bytes)
    ldrb w0, [x19, #23]
    bl SYM(out_u64)
    b 90f

40: // 4. Schema format (bytes 44..47 BE must be 0 or 4)
    mov x0, x19
    mov x1, #44
    bl dmg_u32_be
    mov w22, w0
    cbz w22, 50f
    cmp w22, #4
    b.eq 50f
    ADDR x0, dmg_s_hdr_sf
    mov x1, #dmg_s_hdr_sf_len
    bl SYM(out_bytes)
    mov w0, w22
    bl SYM(out_u64)
    b 90f

50: // 5. Text encoding (bytes 56..59 BE must be <= 3)
    mov x0, x19
    mov x1, #56
    bl dmg_u32_be
    mov w22, w0
    cmp w22, #3
    b.ls 60f
    ADDR x0, dmg_s_hdr_enc
    mov x1, #dmg_s_hdr_enc_len
    bl SYM(out_bytes)
    mov w0, w22
    bl SYM(out_u64)
    b 90f

60: // 6. Engine version (bytes 72..75 BE must be <= 1)
    mov x0, x19
    mov x1, #72
    bl dmg_u32_be
    mov w22, w0
    cmp w22, #1
    b.ls 80f
    ADDR x0, dmg_s_newer1
    mov x1, #dmg_s_newer1_len
    bl SYM(out_bytes)
    mov w0, w22
    bl SYM(out_u64)
    ADDR x0, dmg_s_newer2
    mov x1, #dmg_s_newer2_len
    bl SYM(out_bytes)
    b 90f

80: mov x0, #0
    b 99f
90: mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    mov x0, #1
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dmg_check_journal(x0 = db_p, x1 = db_n, x2 = STR *err_out) -> 1 error written, 0 ok, -1 defer (NOT_MINE)
.p2align 2
dmg_check_journal:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = 16B read buf
    mov x19, x2                     // err_out
    ADDR x2, dmg_suf_journal
    bl dmg_join_suffix
    mov x20, x0                     // jpath

    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #80
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 80f
    tbnz x0, #63, 85f
    add x9, sp, #80
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.eq 70f
    // If symlink, follow with sys_stat
    cmp w11, #S_IFLNK
    b.ne 10f
    mov x0, x20
    add x1, sp, #80
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 80f                        // dangling link -> br ignores
    tbnz x0, #63, 85f
    add x9, sp, #80
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.eq 70f
10: cmp w11, #S_IFREG
    b.ne 85f
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 85f               // perm denied -> defer to lane 1
    mov x21, x0
    add x1, sp, #48
    mov x2, #16
    bl SYM(sys_read)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    tbnz x22, #63, 85f
    cbz x22, 80f                    // empty journal -> ok
    cmp x22, #8
    b.hs 85f                        // >= 8 bytes real/full journal -> defer
    // Check if any byte in [0..x22) is nonzero
    mov x9, #0
    add x10, sp, #48
11: cmp x9, x22
    b.hs 80f
    ldrb w11, [x10, x9]
    cbnz w11, 12f
    add x9, x9, #1
    b 11b
12: ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_jtrunc1
    mov x1, #dmg_s_jtrunc1_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, dmg_s_bytes
    mov x1, #dmg_s_bytes_len
    bl SYM(out_bytes)
    mov x0, x21
    mov x1, x19
    bl SYM(out_taken)
    mov x0, #1
    b 99f

70: ADDR x9, dmg_s_isdir
    mov x10, #dmg_s_isdir_len
    stp x9, x10, [x19]
    mov x0, #1
    b 99f
80: mov x0, #0
    b 99f
85: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// dmg_take_fd(x0 = fd, x1 = n): read exact n bytes from fd into arena memory and close fd.
// Returns pointer on success, or NOT_MINE (-1) if shorter/error/too large.
// Never maps -wal or -shm so concurrent checkpoints cannot cause SIGBUS.
.p2align 2
dmg_take_fd:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // fd
    mov x20, x1                     // n
    mov x9, #1
    lsl x9, x9, #27                 // 128 MiB cap
    cmp x20, x9
    b.hi 3f
    mov x0, x20
    bl SYM(arena_alloc)
    mov x21, x0                     // buf
    mov x22, #0                     // got
1:  mov x0, x19
    add x1, x21, x22
    sub x2, x20, x22
    bl SYM(sys_read)
    cmp x0, #0
    b.le 2f
    add x22, x22, x0
    cmp x22, x20
    b.lo 1b
2:  mov x0, x19
    bl SYM(sys_close)
    cmp x22, x20
    mov x9, #NOT_MINE
    csel x0, x21, x9, eq
    b 9f
3:  mov x0, x19
    bl SYM(sys_close)
    mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dmg_setup_ddb(x0 = db_p, x1 = db_n, x2 = main_p, x3 = main_n, x4 = DMG_DB *ddb, x5 = STR *err_out)
// -> 0 ok (ddb populated with page_size, usable, visible_pages, optional committed WAL table),
//    1 error written to err_out (-wal is a dir), -1 defer (NOT_MINE: torn/bad WAL, bad SHM, or version mismatch).
.p2align 2
dmg_setup_ddb:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103] = uint32_t csum[2], [sp, #112..127] = STR shm, [sp, #128..] = stat
    mov x19, x0                     // db_p
    mov x20, x1                     // db_n
    mov x21, x4                     // ddb
    mov x22, x5                     // err_out
    stp x2, x3, [x21, #DD_MAIN]

    // Check file-format versions match (1,1) or (2,2); mismatch -> defer
    ldrb w9, [x2, #18]
    ldrb w10, [x2, #19]
    cmp w9, w10
    b.ne .dsd_defer
    cmp w9, #1
    b.eq 1f
    cmp w9, #2
    b.ne .dsd_defer

1:  // Parse page_size and usable from main header
    mov x0, x2
    mov x1, #16
    bl dmg_u16_be
    cmp w0, #1
    b.ne 2f
    mov w0, #65536
2:  mov x23, x0                     // page_size
    str x23, [x21, #DD_PAGE_SIZE]
    ldr x9, [x21, #DD_MAIN]
    ldrb w10, [x9, #20]             // reserved
    cmp x10, x23
    b.hs .dsd_defer
    sub x11, x23, x10
    str x11, [x21, #DD_USABLE]

    // Check -wal
    mov x0, x19
    mov x1, x20
    ADDR x2, dmg_suf_wal
    bl dmg_join_suffix
    mov x24, x0                     // wal_path
    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #128
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .dsd_check_shm_nowal
    tbnz x0, #63, .dsd_defer
    add x9, sp, #128
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.eq .dsd_wal_dir
    cmp w11, #S_IFREG
    b.ne .dsd_defer
    ldr x25, [x9, #STAT_SIZE_OFF]   // wal_size
    cbz x25, .dsd_check_shm_nowal
    cmp x25, #32
    b.lo .dsd_defer                 // 1..31B torn WAL -> lane 3

    // Read -shm BEFORE -wal (never mmap either): must exist, regular, >= 32768, O_RDWR openable
#ifdef OS_WIN
    b .dsd_wal                      // the engine never reads that file there
#endif
    mov x0, x19
    mov x1, x20
    ADDR x2, dmg_suf_shm
    bl dmg_join_suffix
    mov x27, x0                     // shm_path
    mov x0, #AT_FDCWD
    mov x1, x27
    add x2, sp, #128
    bl SYM(sys_statat)
    tbnz x0, #63, .dsd_defer        // missing or error -> lane 3
    add x9, sp, #128
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne .dsd_defer
    ldr x9, [x9, #STAT_SIZE_OFF]
    cmp x9, #32768
    b.lo .dsd_defer
    mov x0, x27
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .dsd_defer
    mov x28, x0                     // shm_fd
    add x1, sp, #128
    bl SYM(sys_fstat)
    tbnz x0, #63, .dsd_close_defer
    add x9, sp, #128
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne .dsd_close_defer
    ldr x9, [x9, #STAT_SIZE_OFF]
    cmp x9, #32768
    b.lo .dsd_close_defer
    mov x0, x28
    mov x1, #136
    bl dmg_take_fd                  // reads header (136 bytes) and closes shm_fd
    tbnz x0, #63, .dsd_defer
    mov x9, #136
    stp x0, x9, [sp, #112]          // save shm_p, shm_n

.dsd_wal: // Open and read -wal AFTER -shm (never mmap)
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .dsd_defer
    mov x28, x0                     // wal_fd
    add x1, sp, #128
    bl SYM(sys_fstat)
    tbnz x0, #63, .dsd_close_defer
    add x9, sp, #128
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne .dsd_close_defer
    ldr x25, [x9, #STAT_SIZE_OFF]   // fresh wal_n
    cmp x25, #32
    b.lo .dsd_close_defer
    mov x0, x28
    mov x1, x25
    bl dmg_take_fd                  // reads wal_n bytes and closes wal_fd
    tbnz x0, #63, .dsd_defer
    mov x24, x0                     // wal_p
    stp x24, x25, [x21, #DD_WAL]

    // Validate WAL header: magic, version 3007000, page_size == db_ps, checksum
    mov x0, x24
    mov x1, #0
    bl dmg_u32_be
    movz w9, #0x0682
    movk w9, #0x377f, lsl #16
    cmp w0, w9
    b.eq 10f
    add w9, w9, #1                  // 0x377f0683 (BE)
    cmp w0, w9
    b.eq 101f
    stp xzr, xzr, [x21, #DD_WAL]    // the engine reads the database without what is no WAL
    b .dsd_finish_hdr
101:
    mov w26, #1                     // big_endian
    b 11f
10: mov w26, #0
11: mov x0, x24
    mov x1, #4
    bl dmg_u32_be
    movz w9, #0xe218
    movk w9, #0x002d, lsl #16       // 3007000 = 0x002de218
    cmp w0, w9
    b.ne .dsd_defer
    mov x0, x24
    mov x1, #8
    bl dmg_u32_be
    cmp x0, x23
    b.ne .dsd_defer
    mov x0, x24
    mov x1, #24
    mov w2, #0
    mov w3, #0
    mov w4, w26
    add x5, sp, #96
    bl dmg_wal_checksum
    mov x0, x24
    mov x1, #24
    bl dmg_u32_be
    ldr w9, [sp, #96]
    cmp w0, w9
    b.ne .dsd_defer
    mov x0, x24
    mov x1, #28
    bl dmg_u32_be
    ldr w9, [sp, #100]
    cmp w0, w9
    b.ne .dsd_defer

#ifdef OS_WIN
    cmp x25, #32
    b.hi .dsd_defer
    b .dsd_finish_hdr
#endif
    // Validate -shm header (already read before -wal)
    ldp x27, x28, [sp, #112]        // shm_p, shm_n
    cmp x28, #136
    b.lo .dsd_defer
    // shm[0..48] == shm[48..96], version==3007000, isInit==1
    mov x0, x27
    add x1, x27, #48
    mov x2, #48
    bl SYM(k_equal)
    cbz x0, .dsd_defer
    mov x0, x27
    mov x1, #0
    bl dmg_u32_le
    movz w9, #0xe218
    movk w9, #0x002d, lsl #16
    cmp w0, w9
    b.ne .dsd_defer
    ldrb w9, [x27, #12]
    cmp w9, #1
    b.ne .dsd_defer
    // Check mx_frame == 0 or build committed WAL table
    mov x0, x27
    mov x1, #16
    bl dmg_u32_le
    mov x28, x0                     // mx_frame
    // Check nBackfill <= mx_frame
    mov x0, x27
    mov x1, #96
    bl dmg_u32_le
    cmp x0, x28
    b.hi .dsd_defer
    // If wal_n == 32 && mx_frame == 0: no WAL frames to overlay
    cbnz x28, 20f
    cmp x25, #32
    b.hi .dsd_defer                 // unindexed WAL frames -> lane 3
    b .dsd_finish_hdr

20: // Verify salt matches wal_hdr[16..24] and shm page_size == db_ps and big_endian matches
    add x0, x27, #32
    add x1, x24, #16
    mov x2, #8
    bl SYM(k_equal)
    cbz x0, .dsd_defer
    ldrb w9, [x27, #13]
    cmp w9, w26
    b.ne .dsd_defer
    // Check mx_frame fits in wal_n
    add x9, x23, #24                // frame_len
    mul x10, x28, x9
    add x10, x10, #32
    cmp x10, x25
    b.hi .dsd_defer
    // Scan frames 0..mx_frame to find max pno and last commit_pages
    mov x26, #0                     // wal_db_pages
    mov x27, #0                     // max_pno
    mov x11, #0                     // idx
21: cmp x11, x28
    b.hs 22f
    add x9, x23, #24
    madd x12, x11, x9, x24
    add x12, x12, #32
    mov x0, x12
    mov x1, #0
    bl dmg_u32_be
    cmp x0, x27
    csel x27, x0, x27, hi
    mov x0, x12
    mov x1, #4
    bl dmg_u32_be
    cbz w0, 215f
    mov x26, x0
215:
    add x11, x11, #1
    b 21b
22: cmp x27, #65536
    b.hi .dsd_defer
    add x0, x27, #1
    str x0, [x21, #DD_WAL_CAP]
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x21, #DD_WAL_TAB]
    mov x27, x0                     // wal_tab
    mov x11, #0
23: cmp x11, x28
    b.hs .dsd_finish_wal
    add x9, x23, #24
    madd x12, x11, x9, x24
    add x12, x12, #32
    mov x0, x12
    mov x1, #0
    bl dmg_u32_be
    cbz w0, 235f
    add x13, x12, #24
    str x13, [x27, x0, lsl #3]
235:
    add x11, x11, #1
    b 23b

.dsd_check_shm_nowal:
    // No WAL (or 0-byte WAL): check -shm if present isn't non-regular/unreadable
    mov x0, x19
    mov x1, x20
    ADDR x2, dmg_suf_shm
    bl dmg_join_suffix
    mov x27, x0
    mov x0, #AT_FDCWD
    mov x1, x27
    add x2, sp, #128
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .dsd_finish_hdr
    tbnz x0, #63, .dsd_defer
    add x9, sp, #128
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne .dsd_defer

.dsd_finish_hdr:
    mov x26, #0                     // wal_db_pages = 0
.dsd_finish_wal:
    // page1_hdr = wal_tab[1] if present else main.p
    ldr x24, [x21, #DD_MAIN]        // default page1_hdr
    ldr x9, [x21, #DD_WAL_TAB]
    cbz x9, 30f
    ldr x10, [x21, #DD_WAL_CAP]
    cmp x10, #1
    b.ls 30f
    ldr x11, [x9, #8]
    cbz x11, 30f
    mov x24, x11
30: // Populate header fields from main & page1_hdr
    ldr x0, [x21, #DD_MAIN]
    mov x1, #60
    bl dmg_u32_be
    str w0, [x21, #DD_HDR_UVER]

    mov x0, x24
    mov x1, #60
    bl dmg_u32_be
    str w0, [x21, #DD_EFF_UVER]
    mov x0, x24
    mov x1, #40
    bl dmg_u32_be
    str w0, [x21, #DD_COOKIE]
    mov x0, x24
    mov x1, #56
    bl dmg_u32_be
    str w0, [x21, #DD_ENCODING]
    mov x0, x24
    mov x1, #52
    bl dmg_u32_be
    str w0, [x21, #DD_LARGEST_ROOT]
    mov x0, x24
    mov x1, #32
    bl dmg_u32_be
    str w0, [x21, #DD_FREELIST]
    mov x0, x24
    mov x1, #36
    bl dmg_u32_be
    str w0, [x21, #DD_FREE_COUNT]

    // Visible page count: the WAL's last commit, or else the file's length in pages. Beside a WAL with a header and no commit
    // it is the larger of that and the header's own count (offset 28; fsqlite-pager 0.4.10, refresh_committed_state_with_mode).
    cbnz x26, 32f
    ldr x9, [x21, #(DD_MAIN + 8)]
    udiv x26, x9, x23
    ldr x9, [x21, #(DD_WAL + 8)]
    cmp x9, #32
    b.lo 32f
    mov x0, x24
    mov x1, #28
    bl dmg_u32_be
    mov w0, w0
    cmp x0, x26
    csel x26, x0, x26, hi
32: str x26, [x21, #DD_VIS_PAGES]
    mov x0, #0
    b .dsd_ret

.dsd_wal_dir:
    ADDR x9, dmg_s_isdir
    mov x10, #dmg_s_isdir_len
    stp x9, x10, [x22]
    mov x0, #1
    b .dsd_ret
.dsd_close_defer:
    mov x0, x28
    bl SYM(sys_close)
.dsd_defer:
    mov x0, #NOT_MINE
.dsd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret

// ---- Stage 2: Page Fetch, B-tree Header Validation, Overflow, Record Decode, Tree Walk ----

// dmg_say_snapshot(x0 = page, x1 = how many the snapshot has, x2 = STR *out): the engine's words for a page behind them
.p2align 2
dmg_say_snapshot:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_snap1
    mov x1, #dmg_s_snap1_len
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_u64)
    ADDR x0, dmg_s_snap2
    mov x1, #dmg_s_snap2_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, dmg_s_snap3
    mov x1, #dmg_s_snap3_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, dmg_s_snap4
    mov x1, #dmg_s_snap4_len
    bl SYM(out_bytes)
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dmg_fetch_page(x0 = DMG_DB *, x1 = pno, x2 = const uint8_t **page_out, x3 = STR *err_out) -> 0 ok, 1 error.
.p2align 2
dmg_fetch_page:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // ddb
    mov x20, x1                     // pno
    mov x21, x2                     // page_out
    mov x22, x3                     // err_out

    cbnz x20, 1f
    ADDR x9, dmg_s_pg0
    mov x10, #dmg_s_pg0_len
    stp x9, x10, [x22]
    mov x0, #1
    b 99f

1:  // Check WAL overlay
    ldr x9, [x19, #DD_WAL_TAB]
    cbz x9, 2f
    ldr x10, [x19, #DD_WAL_CAP]
    cmp x20, x10
    b.hs 2f
    ldr x11, [x9, x20, lsl #3]
    cbz x11, 2f
    str x11, [x21]
    mov x0, #0
    b 99f

2:  // Main file
    ldr x9, [x19, #DD_PAGE_SIZE]
    sub x10, x20, #1
    mul x11, x10, x9                // start
    add x12, x11, x9                // end
    ldp x13, x14, [x19, #DD_MAIN]   // main_p, main_n
    cmp x12, x14
    b.hi 3f
    add x15, x13, x11
    str x15, [x21]
    mov x0, #0
    b 99f

3:  ldr x9, [x19, #DD_VIS_PAGES]
    cmp x20, x9
    b.ls 30f
    mov x0, x20                     // the file ends before it, and no frame of the WAL says otherwise
    mov x1, x9
    mov x2, x22
    bl dmg_say_snapshot
    mov x0, #1
    b 99f
30: // Short read! got = max(0, main_n - start)
    cmp x14, x11
    b.ls 31f
    sub x21, x14, x11               // got
    b 32f
31: mov x21, #0
32: ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    cmp x20, #1
    b.ne 33f
    ADDR x0, dmg_s_short1
    mov x1, #dmg_s_short1_len
    bl SYM(out_bytes)
    b 34f
33: ADDR x0, dmg_s_shortn
    mov x1, #dmg_s_shortn_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, dmg_s_short_got
    mov x1, #dmg_s_short_got_len
    bl SYM(out_bytes)
34: mov x0, x21
    bl SYM(out_u64)
    ADDR x0, dmg_s_of
    mov x1, #dmg_s_of_len
    bl SYM(out_bytes)
    ldr x0, [x19, #DD_PAGE_SIZE]
    bl SYM(out_u64)
    mov x0, x23
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dmg_validate_btree_header(x0 = page_p, x1 = pno, x2 = usable, x3 = is_index, x4 = STR *err_out)
// Returns: >= 0 on ok (low 8 bits = ptype, bits 16..31 = cells, bits 32..47 = hdr_off), or -1 on error (err_out filled).
.p2align 2
dmg_validate_btree_header:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // page_p
    mov x20, x1                     // pno
    mov x21, x2                     // usable
    mov x22, x3                     // is_index
    mov x23, x4                     // err_out

    mov x24, #0
    cmp x20, #1
    b.ne 1f
    mov x24, #100                   // hdr_off
1:  ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]     // saved out_len

    // Check header length >= 8
    add x9, x24, #8
    cmp x21, x9
    b.lo .dvh_short

    ldrb w26, [x19, x24]            // ptype
    cbnz x22, 2f
    // Table: must be 0x05 or 0x0d
    cmp w26, #0x05
    b.eq 3f
    cmp w26, #0x0d
    b.eq 3f
    b .dvh_bad_type
2:  // Index: must be 0x02 or 0x0a
    cmp w26, #0x02
    b.eq 3f
    cmp w26, #0x0a
    b.ne .dvh_bad_type

3:  mov x9, #8
    cmp w26, #0x05
    b.eq 31f
    cmp w26, #0x02
    b.ne 32f
31: mov x9, #12
32: add x27, x24, x9                // ptr_start = hdr_off + hdr_size
    cmp x21, x27
    b.lo .dvh_short

    // cells = u16_be(page, hdr_off + 3)
    mov x0, x19
    add x1, x24, #3
    bl dmg_u16_be
    mov x28, x0                     // cells

    // ptr_end = ptr_start + cells * 2
    add x9, x27, x28, lsl #1
    cmp x9, x21
    b.hi .dvh_ptr_past

    // raw_content = u16_be(page, hdr_off + 5); content = (raw == 0) ? 65536 : raw
    mov x0, x19
    add x1, x24, #5
    bl dmg_u16_be
    cbnz w0, 4f
    mov w0, #65536
4:  mov x10, x0                     // cell_content_offset
    add x9, x27, x28, lsl #1        // ptr_end

    // If cells > 0 && content >= usable -> non-empty page cell content offset
    cbz x28, 5f
    cmp x10, x21
    b.hs .dvh_cc_out
5:  // If ptr_end > content -> cell pointer array overlaps with cell content area
    cmp x9, x10
    b.hi .dvh_overlap

    // If cells > 0: check all pointers in [ptr_end, usable)
    cbz x28, .dvh_ok
    mov x11, #65536                 // min_ptr
    mov x12, #0                     // max_ptr
    mov x13, #0                     // i
    mov x14, #0                     // out_of_range
6:  cmp x13, x28
    b.hs 7f
    add x15, x27, x13, lsl #1
    ldrb w0, [x19, x15]
    add x15, x15, #1
    ldrb w1, [x19, x15]
    orr x0, x1, x0, lsl #8          // p
    cmp x0, x11
    csel x11, x0, x11, lo
    cmp x0, x12
    csel x12, x0, x12, hi
    cmp x0, x9
    b.lo 61f
    cmp x0, x21
    b.lo 62f
61: mov x14, #1
62: add x13, x13, #1
    b 6b
7:  cbnz x14, .dvh_ptr_out

.dvh_ok:
    // Pack: ptype | (cells << 16) | (hdr_off << 32)
    orr x0, x26, x28, lsl #16
    orr x0, x0, x24, lsl #32
    b .dvh_ret

.dvh_short:
    ADDR x0, dmg_s_bt_parse1
    mov x1, #dmg_s_bt_parse1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, dmg_s_bt_parse2
    mov x1, #dmg_s_bt_parse2_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, dmg_s_bt_short
    mov x1, #dmg_s_bt_short_len
    bl SYM(out_bytes)
    b .dvh_err

.dvh_bad_type:
    cmp w26, #2
    ccmp w26, #5, #4, ne
    ccmp w26, #10, #4, ne
    ccmp w26, #13, #4, ne
    b.ne .dvh_no_type
    stp xzr, xzr, [x23]             // a page of another kind of tree: `br` finds that at another place, with other words. None here
    mov x0, #-1
    b .dvh_ret
.dvh_no_type:
    ADDR x0, dmg_s_bt_parse1
    mov x1, #dmg_s_bt_parse1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, dmg_s_bt_parse2
    mov x1, #dmg_s_bt_parse2_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, dmg_s_bt_type
    mov x1, #dmg_s_bt_type_len
    bl SYM(out_bytes)
    mov w0, w26
    bl dmg_out_hex2
    b .dvh_err

.dvh_ptr_past:
    ADDR x0, dmg_s_ptr_past1
    mov x1, #dmg_s_ptr_past1_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    ADDR x0, dmg_s_ptr_past2
    mov x1, #dmg_s_ptr_past2_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    b .dvh_err

.dvh_cc_out:
    mov x26, x10                    // save content
    ADDR x0, dmg_s_cc_out1
    mov x1, #dmg_s_cc_out1_len
    bl SYM(out_bytes)
    mov x0, x26
    bl SYM(out_u64)
    ADDR x0, dmg_s_cc_out2
    mov x1, #dmg_s_cc_out2_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    ADDR x0, dmg_s_bytes
    mov x1, #dmg_s_bytes_len
    bl SYM(out_bytes)
    b .dvh_err

.dvh_overlap:
    mov x26, x9                     // ptr_end
    mov x27, x10                    // content
    ADDR x0, dmg_s_overlap1
    mov x1, #dmg_s_overlap1_len
    bl SYM(out_bytes)
    mov x0, x26
    bl SYM(out_u64)
    ADDR x0, dmg_s_overlap2
    mov x1, #dmg_s_overlap2_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    b .dvh_err

.dvh_ptr_out:
    mov x24, x11                    // min_ptr
    mov x26, x12                    // max_ptr
    mov x28, x9                     // ptr_end
    ADDR x0, dmg_s_ptr_out1
    mov x1, #dmg_s_ptr_out1_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, dmg_s_comma_sp
    mov x1, #dmg_s_comma_sp_len
    bl SYM(out_bytes)
    mov x0, x26
    bl SYM(out_u64)
    ADDR x0, dmg_s_ptr_out2
    mov x1, #dmg_s_ptr_out2_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    ADDR x0, dmg_s_comma_sp
    mov x1, #dmg_s_comma_sp_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    ADDR x0, dmg_s_rparen
    mov x1, #dmg_s_rparen_len
    bl SYM(out_bytes)

.dvh_err:
    mov x0, x25
    mov x1, x23
    bl SYM(out_taken)
    mov x0, #-1
.dvh_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dmg_read_cell_payload(x0 = DMG_DB *, x1 = page_p, x2 = at, x3 = total, x4 = is_index, x5 = STR *out, x6 = STR *err_out) -> 0 ok, 1 err.
// (Note: internal function so >5 args in x0..x6 is allowed by a2x.py; keep clean by packing or using 5 args?
// Wait: let's keep ALL functions <= 5 args so it's super clean! Pack (out, err_out) or store err_out in out[1]!)
// Let's take x0 = DMG_DB *, x1 = page_p, x2 = at, x3 = total | (is_index << 63), x4 = STR out_and_err[2] (out at +0, err at +16).
.p2align 2
dmg_read_payload:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103] = ov_p scratch
    mov x19, x0                     // ddb
    mov x20, x1                     // page_p
    mov x21, x2                     // at
    lsr x22, x3, #63                // is_index
    bic x23, x3, #(1 << 63)         // total
    mov x24, x4                     // out_and_err[2]

    // Reject absurd total > 16 MiB defensively
    mov x9, #16
    lsl x9, x9, #20
    cmp x23, x9
    b.hi .drp_past

    ldr x25, [x19, #DD_USABLE]      // u
    cbnz x22, 1f
    // Table: max_local = u - 35
    cmp x25, #35
    b.ls .drp_past
    sub x9, x25, #35
    b 2f
1:  // Index: max_local = ((u - 12) * 64) / 255 - 23
    cmp x25, #12
    b.ls .drp_past
    sub x9, x25, #12
    lsl x9, x9, #6
    mov x10, #255
    udiv x9, x9, x10
    cmp x9, #23
    b.ls .drp_past
    sub x9, x9, #23
2:  // x9 = max_local
    cmp x23, x9
    b.hi 3f
    mov x26, x23                    // local = total
    b 5f
3:  // min_local = ((u - 12) * 32) / 255 - 23
    sub x10, x25, #12
    lsl x10, x10, #5
    mov x11, #255
    udiv x10, x10, x11
    cmp x10, #23
    b.ls .drp_past
    sub x10, x10, #23               // min_local
    cmp x25, #4
    b.ls .drp_past
    sub x11, x25, #4                // room = u - 4
    sub x12, x23, x10               // total - min_local
    udiv x13, x12, x11
    msub x14, x13, x11, x12         // % room
    add x14, x10, x14               // k
    cmp x14, x9
    csel x26, x14, x10, ls          // local = (k <= max_local) ? k : min_local

5:  add x27, x21, x26               // end = at + local
    cmp x27, x25
    b.hi .drp_past
    cmp x26, x23
    b.ne 6f
    // Inline fast path: no overflow!
    add x9, x20, x21
    stp x9, x23, [x24]
    mov x0, #0
    b .drp_ret

6:  // Overflow chain
    add x9, x27, #4
    cmp x9, x25
    b.hi .drp_past
    mov x0, x23
    bl SYM(arena_alloc)
    mov x28, x0                     // dst_start
    stp x28, x23, [x24]
    add x1, x20, x21
    mov x2, x26
    bl dmg_copy
    mov x21, x0                     // dst_cur (reuse x21)
    mov x0, x20
    mov x1, x27
    bl dmg_u32_be
    mov x20, x0                     // next_pno (reuse x20)
    mov x27, x26                    // copied so far
    mov x26, #0                     // hops
    ldr x22, [x19, #DD_VIS_PAGES]
    add x22, x22, #16               // max_hops
7:  cmp x27, x23
    b.hs 8f
    add x26, x26, #1
    cbz x20, .drp_ovf
    cmp x26, x22
    b.hi .drp_ovf
    mov x0, x19
    mov x1, x20
    add x2, sp, #96                 // &ov_p
    add x3, x24, #16                // err_out
    bl dmg_fetch_page
    cbnz x0, .drp_err_ready
    ldr x28, [sp, #96]              // ov_p
    mov x0, x28
    mov x1, #0
    bl dmg_u32_be
    mov x20, x0                     // next_pno
    sub x10, x23, x27               // need
    sub x11, x25, #4                // u - 4
    cmp x10, x11
    csel x12, x10, x11, lo          // take
    mov x0, x21
    add x1, x28, #4
    mov x2, x12
    bl dmg_copy
    mov x21, x0
    add x27, x27, x12
    b 7b
8:  mov x0, #0
    b .drp_ret

.drp_past:
    ADDR x9, dmg_s_cell_past
    mov x10, #dmg_s_cell_past_len
    stp x9, x10, [x24, #16]
    mov x0, #1
    b .drp_ret
.drp_ovf:
    ADDR x9, dmg_s_ovf_bad
    mov x10, #dmg_s_ovf_bad_len
    stp x9, x10, [x24, #16]
.drp_err_ready:
    mov x0, #1
.drp_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dmg_decode_record(x0 = payload_p, x1 = payload_n, x2 = DB_VAL *vals, x3 = max_cols, x4 = uint64_t *ncols_out)
// Strict SQLite record decoder (exact match to conflict/sqlite.rt::decode_record: rejects serial 10/11,
// truncated header/body, or trailing unconsumed bytes). Returns 0 ok, 1 invalid.
.p2align 2
dmg_decode_record:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103] = varint scratch
    mov x19, x0                     // payload_p
    mov x20, x1                     // payload_n
    mov x21, x2                     // vals
    mov x22, x3                     // max_cols
    mov x23, x4                     // ncols_out

    mov x0, x19
    mov x1, x20
    mov x2, #0
    add x3, sp, #96
    bl dmg_varint
    ldr x24, [sp, #96]              // hdr_len
    cbz x0, .ddr_bad
    mov x25, x0                     // hdr_at
    cmp x24, x25
    b.lo .ddr_bad
    cmp x24, x20
    b.hi .ddr_bad

    // Walk header serial types, simultaneously advancing body_at from hdr_len!
    mov x26, x24                    // body_at = hdr_len
    mov x27, #0                     // col_idx
1:  cmp x25, x24
    b.hs 2f
    mov x0, x19
    mov x1, x24                     // limit to hdr_len
    mov x2, x25
    add x3, sp, #96
    bl dmg_varint
    ldr x28, [sp, #96]              // st (serial type)
    cbz x0, .ddr_bad
    mov x25, x0
    // Determine width & type from serial type x28
    cmp x28, #0
    b.eq .ddr_t_null
    cmp x28, #8
    b.eq .ddr_t_zero
    cmp x28, #9
    b.eq .ddr_t_one
    cmp x28, #7
    b.eq .ddr_t_f64
    cmp x28, #10
    b.eq .ddr_bad
    cmp x28, #11
    b.eq .ddr_bad
    cmp x28, #12
    b.hs .ddr_t_strblob
    // Integer widths: st 1->1, 2->2, 3->3, 4->4, 5->6, 6->8
    mov x9, x28
    cmp x28, #5
    b.ne 11f
    mov x9, #6
    b 12f
11: cmp x28, #6
    b.ne 12f
    mov x9, #8
12: add x10, x26, x9
    cmp x10, x20
    b.hi .ddr_bad
    // Decode signed BE int of x9 bytes at x19 + x26
    ldrsb x11, [x19, x26]
    mov x12, #1
13: cmp x12, x9
    b.hs 14f
    add x13, x26, x12
    ldrb w14, [x19, x13]
    orr x11, x14, x11, lsl #8
    add x12, x12, #1
    b 13b
14: mov x26, x10
    cmp x27, x22
    b.hs 19f
    mov x12, #DV_SIZE
    madd x13, x27, x12, x21
    mov x14, #DB_VAL_INT
    str x14, [x13, #DV_TYPE]
    str x11, [x13, #DV_INT]
    b 19f

.ddr_t_null:
    cmp x27, x22
    b.hs 19f
    mov x12, #DV_SIZE
    madd x13, x27, x12, x21
    str xzr, [x13, #DV_TYPE]
    stp xzr, xzr, [x13, #DV_PTR]
    b 19f
.ddr_t_zero:
    mov x11, #0
    b 15f
.ddr_t_one:
    mov x11, #1
15: cmp x27, x22
    b.hs 19f
    mov x12, #DV_SIZE
    madd x13, x27, x12, x21
    mov x14, #DB_VAL_INT
    str x14, [x13, #DV_TYPE]
    str x11, [x13, #DV_INT]
    b 19f
.ddr_t_f64:
    add x10, x26, #8
    cmp x10, x20
    b.hi .ddr_bad
    mov x26, x10
    cmp x27, x22
    b.hs 19f
    mov x12, #DV_SIZE
    madd x13, x27, x12, x21
    mov x14, #DB_VAL_FLOAT
    str x14, [x13, #DV_TYPE]
    b 19f
.ddr_t_strblob:
    sub x9, x28, #12
    lsr x9, x9, #1                  // width = (st - 12) / 2
    add x10, x26, x9
    cmp x10, x20
    b.hi .ddr_bad
    cmp x27, x22
    b.hs 18f
    mov x12, #DV_SIZE
    madd x13, x27, x12, x21
    mov x14, #DB_VAL_BLOB
    tbz x28, #0, 17f
    mov x14, #DB_VAL_TEXT
17: str x14, [x13, #DV_TYPE]
    add x15, x19, x26
    stp x15, x9, [x13, #DV_PTR]
18: mov x26, x10
19: add x27, x27, #1
    b 1b

2:  cmp x25, x24
    b.ne .ddr_bad
    cmp x26, x20
    b.ne .ddr_bad                   // trailing bytes -> invalid record
    cbz x23, 3f
    str x27, [x23]
3:  mov x0, #0
    b .ddr_ret
.ddr_bad:
    mov x0, #1
.ddr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dmg_walk_table(x0 = DMG_DB *, x1 = root, x2 = is_schema, x3 = cb(rowid, page_no, vals, ncols, ctx), x4 = ctx_and_err)
// ctx_and_err points to { void *cb_ctx; STR err_out; } (24 bytes).
// Callback returns 0 to continue, 1 to stop early, -1 on error (err_out filled).
// Returns 0 ok, 1 error (err_out filled).
.p2align 2
dmg_walk_table:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = is_schema
    // [sp, #104]      = cb
    // [sp, #112]      = ctx_and_err
    // [sp, #120..127] = page_p
    // [sp, #128..159] = STR payload_and_err[2]
    // [sp, #160..167] = plen / rowid scratch
    // [sp, #168..175] = ncols
    // [sp, #176..319] = DB_VAL vals[6] (6 * 24 = 144 bytes)
    // [sp, #320..343] = DVEC stack (u64 pnos)
    // [sp, #344..351] = seen_bitset_ptr (for pno < 65536 -> 8KB)
    mov x19, x0                     // ddb
    mov x20, x1                     // root
    str x2, [sp, #96]
    str x3, [sp, #104]
    str x4, [sp, #112]

    // Allocate 8KB seen bitset (covers pages 0..65535; reject >65535? or check)
    mov x0, #8192
    bl SYM(arena_alloc)
    str x0, [sp, #344]

    stp xzr, xzr, [sp, #320]
    str xzr, [sp, #336]
    add x0, sp, #320
    mov x1, #8
    bl dmg_vec_push
    str x20, [x0]

.dwt_pop:
    ldr x9, [sp, #(320 + DVEC_LEN)]
    cbz x9, .dwt_ok
    sub x9, x9, #1
    str x9, [sp, #(320 + DVEC_LEN)]
    ldr x10, [sp, #(320 + DVEC_PTR)]
    ldr x20, [x10, x9, lsl #3]      // pno

    // Cycle check (if pno < 65536)
    cmp x20, #65536
    b.hs 1f
    ldr x11, [sp, #344]
    lsr x12, x20, #3
    and x13, x20, #7
    mov w14, #1
    lsl w14, w14, w13
    ldrb w15, [x11, x12]
    tst w15, w14
    b.ne .dwt_cycle
    orr w15, w15, w14
    strb w15, [x11, x12]

1:  // Fetch page
    mov x0, x19
    mov x1, x20
    add x2, sp, #120
    ldr x3, [sp, #112]
    add x3, x3, #8                  // err_out
    bl dmg_fetch_page
    cbnz x0, .dwt_err

    // Validate B-tree header (is_index = 0)
    ldr x0, [sp, #120]
    mov x1, x20
    ldr x2, [x19, #DD_USABLE]
    mov x3, #0
    ldr x4, [sp, #112]
    add x4, x4, #8
    bl dmg_validate_btree_header
    tbnz x0, #63, .dwt_err
    and x21, x0, #0xff              // ptype
    ubfx x22, x0, #16, #16          // cells
    ubfx x23, x0, #32, #16          // hdr_off
    ldr x24, [sp, #120]             // page_p

    cmp x21, #0x05
    b.ne .dwt_leaf

    // Interior table page: push right_child, then left_child[cells-1..0]
    mov x0, x24
    add x1, x23, #8
    bl dmg_u32_be
    mov x25, x0
    add x0, sp, #320
    mov x1, #8
    bl dmg_vec_push
    str x25, [x0]

    add x26, x23, #12               // ptr_start
    mov x27, x22                    // i = cells
2:  cbz x27, .dwt_pop
    sub x27, x27, #1
    mov x0, x24
    add x1, x26, x27, lsl #1
    bl dmg_u16_be
    mov x1, x0                      // cp
    ldr x9, [x19, #DD_USABLE]
    add x10, x1, #4
    cmp x10, x9
    b.hi .dwt_cell_past
    mov x0, x24
    bl dmg_u32_be
    mov x25, x0                     // left_child
    add x0, sp, #320
    mov x1, #8
    bl dmg_vec_push
    str x25, [x0]
    b 2b

.dwt_leaf:
    add x26, x23, #8                // ptr_start
    mov x27, #0                     // i = 0
3:  cmp x27, x22
    b.hs .dwt_pop
    mov x0, x24
    add x1, x26, x27, lsl #1
    bl dmg_u16_be
    mov x28, x0                     // cp
    ldr x25, [x19, #DD_USABLE]

    // plen varint
    mov x0, x24
    mov x1, x25
    mov x2, x28
    add x3, sp, #160
    bl dmg_varint
    cbz x0, .dwt_trunc_var
    mov x28, x0                     // next1
    ldr x21, [sp, #160]             // plen

    // rowid varint
    mov x0, x24
    mov x1, x25
    mov x2, x28
    add x3, sp, #160
    bl dmg_varint
    cbz x0, .dwt_trunc_rid
    mov x28, x0                     // next2
    ldr x25, [sp, #160]             // rowid

    // Read payload (inline or overflow)
    mov x0, x19
    mov x1, x24
    mov x2, x28
    mov x3, x21                     // total (is_index=0)
    add x4, sp, #128
    bl dmg_read_payload
    cbnz x0, .dwt_copy_perr

    // Decode SQLite record (up to 6 columns)
    ldp x0, x1, [sp, #128]
    add x2, sp, #176
    mov x3, #6
    add x4, sp, #168
    bl dmg_decode_record
    cbnz x0, .dwt_bad_rec

    // Invoke callback if non-NULL: cb(rowid, page_no, vals, ncols, cb_ctx)
    ldr x9, [sp, #104]
    cbz x9, 4f
    mov x0, x25
    mov x1, x20
    add x2, sp, #176
    ldr x3, [sp, #168]
    ldr x10, [sp, #112]
    ldr x4, [x10]
    blr x9
    cmp x0, #1
    b.eq .dwt_ok
    tbnz x0, #63, .dwt_err
4:  add x27, x27, #1
    b 3b

.dwt_cycle:
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_cycle
    mov x1, #dmg_s_cycle_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    mov x0, x21
    ldr x1, [sp, #112]
    add x1, x1, #8
    bl SYM(out_taken)
    b .dwt_err

.dwt_cell_past:
    ADDR x9, dmg_s_cell_past
    mov x10, #dmg_s_cell_past_len
    ldr x11, [sp, #112]
    stp x9, x10, [x11, #8]
    b .dwt_err

.dwt_trunc_var:
    ADDR x9, dmg_s_trunc_var
    mov x10, #dmg_s_trunc_var_len
    ldr x11, [sp, #112]
    stp x9, x10, [x11, #8]
    b .dwt_err

.dwt_trunc_rid:
    ADDR x9, dmg_s_trunc_rid
    mov x10, #dmg_s_trunc_rid_len
    ldr x11, [sp, #112]
    stp x9, x10, [x11, #8]
    b .dwt_err

.dwt_copy_perr:
    ldp x9, x10, [sp, #144]
    ldr x11, [sp, #112]
    stp x9, x10, [x11, #8]
    b .dwt_err

.dwt_bad_rec:
    ldr x9, [sp, #96]               // is_schema
    cbz x9, 5f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_sm_rec1
    mov x1, #dmg_s_sm_rec1_len
    bl SYM(out_bytes)
    mov x0, x25                     // rowid
    bl SYM(out_u64)
    ADDR x0, dmg_s_sm_rec2
    mov x1, #dmg_s_sm_rec2_len
    bl SYM(out_bytes)
    mov x0, x21
    ldr x1, [sp, #112]
    add x1, x1, #8
    bl SYM(out_taken)
    b .dwt_err
5:  ADDR x9, dmg_s_bad_rec
    mov x10, #dmg_s_bad_rec_len
    ldr x11, [sp, #112]
    stp x9, x10, [x11, #8]
    b .dwt_err

.dwt_ok:
    mov x0, #0
    b .dwt_ret
.dwt_err:
    mov x0, #1
.dwt_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// dmg_idx_has_pending_key(x0 = DMG_DB *, x1 = idx_root) -> 1 if idx_metadata_key contains sync_merge_pending_v1/v2, else 0.
.p2align 2
dmg_idx_has_pending_key:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103]  = page_p
    // [sp, #104..135] = payload_and_err[2]
    // [sp, #136..143] = plen scratch
    // [sp, #144..151] = ncols
    // [sp, #152..199] = DB_VAL vals[2] (48B)
    // [sp, #200..215] = dummy err STR
    // [sp, #216..239] = DVEC stack
    // [sp, #240..247] = seen_bitset
    mov x19, x0                     // ddb
    mov x20, x1                     // root
    mov x0, #8192
    bl SYM(arena_alloc)
    str x0, [sp, #240]
    stp xzr, xzr, [sp, #216]
    str xzr, [sp, #232]
    add x0, sp, #216
    mov x1, #8
    bl dmg_vec_push
    str x20, [x0]

.dip_pop:
    ldr x9, [sp, #(216 + DVEC_LEN)]
    cbz x9, .dip_no
    sub x9, x9, #1
    str x9, [sp, #(216 + DVEC_LEN)]
    ldr x10, [sp, #(216 + DVEC_PTR)]
    ldr x20, [x10, x9, lsl #3]
    cmp x20, #65536
    b.hs .dip_no
    ldr x11, [sp, #240]
    lsr x12, x20, #3
    and x13, x20, #7
    mov w14, #1
    lsl w14, w14, w13
    ldrb w15, [x11, x12]
    tst w15, w14
    b.ne .dip_no
    orr w15, w15, w14
    strb w15, [x11, x12]

    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    add x3, sp, #200
    bl dmg_fetch_page
    cbnz x0, .dip_no
    ldr x0, [sp, #96]
    mov x1, x20
    ldr x2, [x19, #DD_USABLE]
    mov x3, #1                      // is_index
    add x4, sp, #200
    bl dmg_validate_btree_header
    tbnz x0, #63, .dip_no
    and x21, x0, #0xff
    ubfx x22, x0, #16, #16
    ubfx x23, x0, #32, #16
    ldr x24, [sp, #96]

    cmp x21, #0x02
    b.ne .dip_leaf
    mov x0, x24
    add x1, x23, #8
    bl dmg_u32_be
    mov x25, x0
    add x0, sp, #216
    mov x1, #8
    bl dmg_vec_push
    str x25, [x0]
    add x26, x23, #12
    mov x27, x22
1:  cbz x27, .dip_pop
    sub x27, x27, #1
    mov x0, x24
    add x1, x26, x27, lsl #1
    bl dmg_u16_be
    mov x28, x0
    ldr x9, [x19, #DD_USABLE]
    add x10, x28, #4
    cmp x10, x9
    b.hi .dip_no
    mov x0, x24
    mov x1, x28
    bl dmg_u32_be
    mov x25, x0
    add x0, sp, #216
    mov x1, #8
    bl dmg_vec_push
    str x25, [x0]
    add x2, x28, #4
    b 5f

.dip_leaf:
    add x26, x23, #8
    mov x27, #0
2:  cmp x27, x22
    b.hs .dip_pop
    mov x0, x24
    add x1, x26, x27, lsl #1
    bl dmg_u16_be
    mov x2, x0
5:  // Check key at offset x2 in x24
    mov x0, x24
    ldr x1, [x19, #DD_USABLE]
    add x3, sp, #136
    bl dmg_varint
    cbz x0, 6f
    mov x2, x0
    ldr x3, [sp, #136]
    orr x3, x3, #(1 << 63)          // is_index = 1
    mov x0, x19
    mov x1, x24
    add x4, sp, #104
    bl dmg_read_payload
    cbnz x0, 6f
    ldp x0, x1, [sp, #104]
    add x2, sp, #152
    mov x3, #2
    add x4, sp, #144
    bl dmg_decode_record
    cbnz x0, 6f
    ldr x9, [sp, #144]
    cbz x9, 6f
    ldr x9, [sp, #(152 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 6f
    ldp x0, x9, [sp, #(152 + DV_PTR)]
    mov x10, #dmg_k_pend1_len
    cmp x9, x10
    b.ne 6f
    ADDR x1, dmg_k_pend1
    mov x2, #dmg_k_pend1_len
    bl SYM(k_equal)
    cbnz x0, .dip_yes
    ldp x0, x9, [sp, #(152 + DV_PTR)]
    ADDR x1, dmg_k_pend2
    mov x2, #dmg_k_pend2_len
    bl SYM(k_equal)
    cbnz x0, .dip_yes
6:  cmp x21, #0x02
    b.eq 1b
    add x27, x27, #1
    b 2b

.dip_yes:
    mov x0, #1
    b .dip_ret
.dip_no:
    mov x0, #0
.dip_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret


// ---- Stage 3: SQL Lexer, CREATE INDEX Parser, and sqlite_master Validator ----

// dmg_skip_sql_ws(x0 = buf, x1 = len, x2 = at) -> x0 = new at
.p2align 2
dmg_skip_sql_ws:
.dsw_loop:
    cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #' '
    b.eq 1f
    cmp w3, #'\t'
    b.eq 1f
    cmp w3, #'\n'
    b.eq 1f
    cmp w3, #'\r'
    b.eq 1f
    // Check "--" line comment
    cmp w3, #'-'
    b.ne 2f
    add x4, x2, #1
    cmp x4, x1
    b.hs 9f
    ldrb w5, [x0, x4]
    cmp w5, #'-'
    b.ne 9f
    add x2, x2, #2
11: cmp x2, x1
    b.hs .dsw_loop
    ldrb w3, [x0, x2]
    add x2, x2, #1
    cmp w3, #'\n'
    b.ne 11b
    b .dsw_loop
2:  // Check "/*" block comment
    cmp w3, #'/'
    b.ne 9f
    add x4, x2, #1
    cmp x4, x1
    b.hs 9f
    ldrb w5, [x0, x4]
    cmp w5, #'*'
    b.ne 9f
    add x2, x2, #2
21: add x4, x2, #1
    cmp x4, x1
    b.hs 22f
    ldrb w3, [x0, x2]
    ldrb w5, [x0, x4]
    cmp w3, #'*'
    b.ne 23f
    cmp w5, #'/'
    b.ne 23f
    add x2, x2, #2
    b .dsw_loop
23: add x2, x2, #1
    b 21b
22: mov x2, x1
    b 9f
1:  add x2, x2, #1
    b .dsw_loop
9:  mov x0, x2
    ret

// dmg_is_sql_kw(x0 = p, x1 = n) -> 1 if ASCII case-insensitive match to any SQL_KEYWORDS, else 0.
.p2align 2
dmg_is_sql_kw:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, dmg_sql_keywords
1:  ldrb w9, [x21]
    cbz w9, 8f
    mov x0, x21
    bl dmg_c_len
    mov x22, x0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl dmg_eq_ci
    cbnz x0, 9f
    add x21, x21, x22
    add x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dmg_take_sql_word(x0 = buf, x1 = len, x2 = start, x3 = STR *word_out, x4 = uint64_t *quoted_out) -> next_off (>=1) or 0 on fail.
.p2align 2
dmg_take_sql_word:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // buf
    mov x20, x1                     // len
    mov x21, x3                     // word_out
    mov x22, x4                     // quoted_out
    bl dmg_skip_sql_ws
    mov x23, x0                     // at
    cmp x23, x20
    b.hs .dtsw_fail
    ldrb w24, [x19, x23]
    // Quoted identifier: '"', '`', or '['
    cmp w24, #'"'
    b.eq 10f
    cmp w24, #'`'
    b.eq 10f
    cmp w24, #'['
    b.ne 20f
    mov w24, #']'                   // close char
10: add x23, x23, #1                // cur
    // Allocate worst-case len - cur bytes in arena
    sub x0, x20, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x25, x0                     // dst start
    mov x9, x0                      // dst cur
11: cmp x23, x20
    b.hs .dtsw_fail
    ldrb w10, [x19, x23]
    cmp w10, w24
    b.ne 13f
    cmp w24, #']'
    b.eq 12f
    add x11, x23, #1
    cmp x11, x20
    b.hs 12f
    ldrb w12, [x19, x11]
    cmp w12, w24
    b.ne 12f
    strb w24, [x9], #1
    add x23, x23, #2
    b 11b
12: sub x10, x9, x25
    stp x25, x10, [x21]
    mov x9, #1
    cbz x22, 125f
    str x9, [x22]
125:
    add x0, x23, #1
    b .dtsw_ret
13: strb w10, [x9], #1
    add x23, x23, #1
    b 11b

20: // Bare identifier: [A-Za-z_][A-Za-z0-9_]*, rejecting trailing '$'
    sub w9, w24, #'A'
    cmp w9, #25
    b.ls 21f
    sub w9, w24, #'a'
    cmp w9, #25
    b.ls 21f
    cmp w24, #'_'
    b.ne .dtsw_fail
21: mov x25, x23                    // start
    add x23, x23, #1
22: cmp x23, x20
    b.hs 24f
    ldrb w10, [x19, x23]
    sub w9, w10, #'A'
    cmp w9, #25
    b.ls 23f
    sub w9, w10, #'a'
    cmp w9, #25
    b.ls 23f
    sub w9, w10, #'0'
    cmp w9, #9
    b.ls 23f
    cmp w10, #'_'
    b.ne 24f
23: add x23, x23, #1
    b 22b
24: cmp x23, x20
    b.hs 25f
    ldrb w10, [x19, x23]
    cmp w10, #'$'
    b.eq .dtsw_fail
25: add x9, x19, x25
    sub x10, x23, x25
    stp x9, x10, [x21]
    cbz x22, 26f
    str xzr, [x22]
26: mov x0, x23
    b .dtsw_ret

.dtsw_fail:
    mov x0, #0
.dtsw_ret:
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dmg_take_sql_ident(x0 = buf, x1 = len, x2 = start, x3 = STR *ident_out) -> next_off (>=1) or 0 on fail.
.p2align 2
dmg_take_sql_ident:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = quoted
    mov x19, x3
    add x4, sp, #32
    bl dmg_take_sql_word
    cbz x0, 9f
    mov x20, x0
    ldr x9, [sp, #32]
    cbnz x9, 8f                     // quoted -> always valid ident
    ldp x0, x1, [x19]
    bl dmg_is_sql_kw
    cbnz x0, 9f
8:  mov x0, x20
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dmg_parse_create_index(x0 = sql_p, x1 = sql_n, x2 = STR out_idx_tbl[2], x3 = DVEC *cols_out)
// Parses CREATE [UNIQUE] INDEX [IF NOT EXISTS] <idx> ON <tbl> (<cols>) [WHERE ...].
// Returns: 0 ok, 1 definitely invalid CREATE INDEX SQL (emit error), 2 expression/complex index (conservative skip).
.p2align 2
dmg_parse_create_index:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = STR tmp word
    // [sp, #80..87]  = quoted
    // [sp, #88..103] = STR col
    // [sp, #104]     = lparen_pos (after ON tbl '(')
    mov x19, x0                     // sql_p
    mov x20, x1                     // sql_n
    mov x21, x2                     // out_idx_tbl[2]
    mov x22, x3                     // cols_out DVEC
    stp xzr, xzr, [x22, #DVEC_PTR]
    str xzr, [x22, #DVEC_CAP]

    // "CREATE"
    mov x0, x19
    mov x1, x20
    mov x2, #0
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x23, x0
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_create
    mov x3, #dmg_k_create_len
    bl dmg_eq_ci
    cbz x0, .dpci_bad

    // Optional "UNIQUE", then "INDEX"
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x23, x0
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_unique
    mov x3, #dmg_k_unique_len
    bl dmg_eq_ci
    cbz x0, 1f
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x23, x0
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
1:  ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_index
    mov x3, #dmg_k_index_len
    bl dmg_eq_ci
    cbz x0, .dpci_bad

    // Optional "IF NOT EXISTS"
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x24, x0
    ldr x9, [sp, #80]
    cbnz x9, 2f
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_if
    mov x3, #dmg_k_if_len
    bl dmg_eq_ci
    cbz x0, 2f
    // Expect NOT EXISTS
    mov x0, x19
    mov x1, x20
    mov x2, x24
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x24, x0
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_not
    mov x3, #dmg_k_not_len
    bl dmg_eq_ci
    cbz x0, .dpci_bad
    mov x0, x19
    mov x1, x20
    mov x2, x24
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x24, x0
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_exists
    mov x3, #dmg_k_exists_len
    bl dmg_eq_ci
    cbz x0, .dpci_bad
    mov x23, x24

2:  // <idx_name>
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x21                     // out_idx_tbl[0]
    bl dmg_take_sql_ident
    cbz x0, .dpci_bad
    mov x23, x0

    // Optional schema qualifier? If next non-ws is '.', defer conservatively (2)
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    cmp w9, #'.'
    b.eq .dpci_expr

    // "ON"
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    mov x23, x0
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_on
    mov x3, #dmg_k_on_len
    bl dmg_eq_ci
    cbz x0, .dpci_bad

    // <tbl_name>
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, x21, #16                // out_idx_tbl[1]
    bl dmg_take_sql_ident
    cbz x0, .dpci_bad
    mov x23, x0

    // '('
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    cmp w9, #'('
    b.ne .dpci_bad
    add x23, x23, #1
    str x23, [sp, #104]             // save start of column list

    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    cmp w9, #')'
    b.eq .dpci_bad                  // empty ()

.dpci_col_loop:
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    // Numeric literal column (e.g. "1") vs ident
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 30f
    add x23, x23, #1
29: cmp x23, x20
    b.hs 35f
    ldrb w9, [x19, x23]
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 291f
    // Reject 1abc / 1_ / 1$
    sub w10, w9, #'A'
    cmp w10, #25
    b.ls .dpci_bad
    sub w10, w9, #'a'
    cmp w10, #25
    b.ls .dpci_bad
    cmp w9, #'_'
    b.eq .dpci_bad
    cmp w9, #'$'
    b.eq .dpci_bad
    b 35f
291:
    add x23, x23, #1
    b 29b

30: // Column ident
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #88
    bl dmg_take_sql_ident
    cbz x0, .dpci_maybe_expr
    mov x23, x0
    // If immediately followed by '(' or '+' or '-' or '|' -> expression index (e.g. lower(id)) -> conservative 2!
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    cmp w9, #'('
    b.eq .dpci_expr
    cmp w9, #'+'
    b.eq .dpci_expr
    cmp w9, #'-'
    b.eq .dpci_expr
    cmp w9, #'|'
    b.eq .dpci_expr
    // Push column name into cols_out
    mov x0, x22
    mov x1, #16
    bl dmg_vec_push
    ldp x9, x10, [sp, #88]
    stp x9, x10, [x0]

35: // Optional COLLATE <ident> and ASC|DESC
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, 38f
    mov x24, x0
    ldr x9, [sp, #80]
    cbnz x9, 38f
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_collate
    mov x3, #dmg_k_collate_len
    bl dmg_eq_ci
    cbz x0, 36f
    mov x0, x19
    mov x1, x20
    mov x2, x24
    add x3, sp, #64
    bl dmg_take_sql_ident
    cbz x0, .dpci_bad
    mov x23, x0
    // Check ASC/DESC after COLLATE
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, 38f
    mov x24, x0
    ldr x9, [sp, #80]
    cbnz x9, 38f
36: ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_asc
    mov x3, #dmg_k_asc_len
    bl dmg_eq_ci
    cbnz x0, 37f
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_desc
    mov x3, #dmg_k_desc_len
    bl dmg_eq_ci
    cbz x0, 38f
37: mov x23, x24

38: mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    cmp w9, #','
    b.ne 39f
    add x23, x23, #1
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_bad
    ldrb w9, [x19, x23]
    cmp w9, #')'
    b.eq .dpci_bad                  // trailing comma
    b .dpci_col_loop
39: cmp w9, #')'
    b.ne .dpci_bad
    add x23, x23, #1

    // Tail: optional ';' or WHERE ...
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs .dpci_ok
    ldrb w9, [x19, x23]
    cmp w9, #';'
    b.ne 40f
    add x23, x23, #1
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    cmp x0, x20
    b.hs .dpci_ok
    b .dpci_bad
40: mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #64
    add x4, sp, #80
    bl dmg_take_sql_word
    cbz x0, .dpci_bad
    ldr x9, [sp, #80]
    cbnz x9, .dpci_bad
    ldp x0, x1, [sp, #64]
    ADDR x2, dmg_k_where
    mov x3, #dmg_k_where_len
    bl dmg_eq_ci
    cbnz x0, .dpci_ok
    b .dpci_bad

.dpci_maybe_expr:
    // If starts with '(' or '\'' (expression / string literal in index) -> conservative 2
    ldrb w9, [x19, x23]
    cmp w9, #'('
    b.eq .dpci_expr
    cmp w9, #'\''
    b.eq .dpci_expr
    b .dpci_bad

.dpci_ok:
    mov x0, #0
    b .dpci_ret
.dpci_bad:
    mov x0, #1
    b .dpci_ret
.dpci_expr:
    mov x0, #2
.dpci_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// dmg_table_has_column(x0 = tbl_sql_p, x1 = tbl_sql_n, x2 = col_p, x3 = col_n) -> 1 if found, 0 else.
.p2align 2
dmg_table_has_column:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #72..87] = STR word
    mov x19, x0                     // sql_p
    mov x20, x1                     // sql_n
    mov x21, x2                     // col_p
    mov x22, x3                     // col_n
    mov x23, #0                     // at
1:  cmp x23, x20
    b.hs 90f
    ldrb w9, [x19, x23]
    cmp w9, #'('
    b.eq 2f
    add x23, x23, #1
    b 1b
2:  mov x24, #0                     // depth
    mov x25, #0                     // expect_col
3:  cmp x23, x20
    b.hs 90f
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl dmg_skip_sql_ws
    mov x23, x0
    cmp x23, x20
    b.hs 90f
    ldrb w9, [x19, x23]
    cbz w9, 90f
    cmp w9, #'('
    b.ne 4f
    add x24, x24, #1
    add x23, x23, #1
    cmp x24, #1
    b.ne 3b
    mov x25, #1
    b 3b
4:  cmp w9, #')'
    b.ne 5f
    cbz x24, 90f
    sub x24, x24, #1
    add x23, x23, #1
    cbz x24, 90f
    b 3b
5:  cmp w9, #','
    b.ne 6f
    cmp x24, #1
    b.ne 6f
    add x23, x23, #1
    mov x25, #1
    b 3b
6:  cmp w9, #'\''
    b.ne 7f
    add x23, x23, #1
61: cmp x23, x20
    b.hs 3b
    ldrb w9, [x19, x23]
    add x23, x23, #1
    cmp w9, #'\''
    b.ne 61b
    cmp x23, x20
    b.hs 3b
    ldrb w9, [x19, x23]
    cmp w9, #'\''
    b.ne 3b
    add x23, x23, #1
    b 61b
7:  cmp x24, #1
    b.ne 8f
    cbz x25, 8f
    mov x25, #0
    mov x0, x19
    mov x1, x20
    mov x2, x23
    add x3, sp, #72
    mov x4, #0
    bl dmg_take_sql_word
    cbz x0, 8f
    mov x23, x0
    ldp x0, x1, [sp, #72]
    mov x2, x21
    mov x3, x22
    bl dmg_eq_ci
    cbnz x0, 80f
    b 3b
8:  add x23, x23, #1
    b 3b
80: mov x0, #1
    b 99f
90: mov x0, #0
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dmg_count_autoindexes(x0 = sql_p, x1 = sql_n) -> x0 = count (exact match to conflict/sqlite.rt::count_table_autoindexes)
.p2align 2
dmg_count_autoindexes:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sql_p
    mov x20, x1                     // sql_n
    mov x21, #0                     // count
    mov x22, #0                     // at
1:  cmp x22, x20
    b.hs 9f
    sub x9, x20, x22
    cmp x9, #6
    b.lo 2f
    add x0, x19, x22
    ADDR x1, dmg_k_UNIQUE
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 2f
    add x21, x21, #1
    b 3f
2:  sub x9, x20, x22
    cmp x9, #11
    b.lo 3f
    add x0, x19, x22
    ADDR x1, dmg_k_PK
    mov x2, #11
    bl SYM(k_equal)
    cbz x0, 3f
    // Check if preceded by "INTEGER " (8 bytes)
    cmp x22, #8
    b.lo 21f
    add x0, x19, x22
    sub x0, x0, #8
    ADDR x1, dmg_k_INTEGER_SP
    mov x2, #8
    bl SYM(k_equal)
    cbnz x0, 3f
21: add x21, x21, #1
3:  add x22, x22, #1
    b 1b
9:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dmg_parse_autoindex_slot(x0 = idx_p, x1 = idx_n, x2 = tbl_p, x3 = tbl_n) -> x0 = slot (>=0) or -1 if not autoindex name
.p2align 2
dmg_parse_autoindex_slot:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // idx_p
    mov x20, x1                     // idx_n
    mov x21, x2                     // tbl_p
    mov x22, x3                     // tbl_n
    // Prefix: "sqlite_autoindex_" (17) + tbl_name + "_" (1) + digits (>=1)
    add x9, x22, #19
    cmp x20, x9
    b.lo 9f
    mov x0, x19
    mov x1, #17
    ADDR x2, dmg_k_auto_pfx
    mov x3, #17
    bl dmg_eq_ci
    cbz x0, 9f
    add x0, x19, #17
    mov x1, x22
    mov x2, x21
    mov x3, x22
    bl dmg_eq_ci
    cbz x0, 9f
    add x9, x22, #17
    ldrb w10, [x19, x9]
    cmp w10, #'_'
    b.ne 9f
    add x9, x9, #1                  // start of digits
    ldrb w12, [x19, x9]
    cmp w12, #'0'                   // the engine takes none that begins with 0
    b.eq 9f
    mov x10, #0                     // val
    mov x11, #10
1:  cmp x9, x20
    b.hs 8f
    ldrb w12, [x19, x9]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 9f
    mul x10, x10, x11
    add x10, x10, x12
    add x9, x9, #1
    b 1b
8:  mov x0, x10
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dmg_schema_row_cb(x0 = rowid, x1 = page_no, x2 = DB_VAL *vals, x3 = ncols, x4 = DSW *) -> 0 ok.
.p2align 2
dmg_schema_row_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // rowid
    mov x20, x1                     // page_no
    mov x21, x2                     // vals
    mov x22, x3                     // ncols
    mov x23, x4                     // dsw
    ldr x24, [x23, #DSW_DDB]        // ddb

    add x0, x23, #DSW_VEC
    mov x1, #DI_SIZE
    bl dmg_vec_push
    mov x25, x0                     // DMG_ITEM *it
    str x19, [x25, #DI_ROWID]
    str x20, [x25, #DI_PAGE]

    // col 0: type
    cmp x22, #1
    b.lo 1f
    ldr x9, [x21, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x0, x1, [x21, #DV_PTR]
    ldr w2, [x24, #DD_ENCODING]
    add x3, x25, #DI_TYPE
    bl dmg_decode_text
1:  // col 1: name
    cmp x22, #2
    b.lo 2f
    ldr x9, [x21, #(1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    ldp x0, x1, [x21, #(1 * DV_SIZE + DV_PTR)]
    ldr w2, [x24, #DD_ENCODING]
    add x3, x25, #DI_NAME
    bl dmg_decode_text
2:  // col 2: tbl_name
    cmp x22, #3
    b.lo 3f
    ldr x9, [x21, #(2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 3f
    ldp x0, x1, [x21, #(2 * DV_SIZE + DV_PTR)]
    ldr w2, [x24, #DD_ENCODING]
    add x3, x25, #DI_TBL
    bl dmg_decode_text
3:  // col 3: rootpage
    cmp x22, #4
    b.lo 4f
    ldr x9, [x21, #(3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 4f
    ldr x9, [x21, #(3 * DV_SIZE + DV_INT)]
    str x9, [x25, #DI_ROOT]
4:  // col 4: sql
    cmp x22, #5
    b.lo 5f
    ldr x9, [x21, #(4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 5f
    ldp x0, x1, [x21, #(4 * DV_SIZE + DV_PTR)]
    ldr w2, [x24, #DD_ENCODING]
    add x3, x25, #DI_SQL
    bl dmg_decode_text
5:  mov x0, #0
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dmg_is_type(x0 = DMG_ITEM *, x1 = lit_p, x2 = lit_n) -> 1 or 0
.p2align 2
dmg_is_type:
    ldp x9, x10, [x0, #DI_TYPE]
    cmp x10, x2
    b.ne 9f
    mov x0, x9
    b SYM(k_equal)
9:  mov x0, #0
    ret

// dmg_validate_sqlite_master(x0 = DMG_DB *, x1 = DMG_ITEM *items, x2 = nitems, x3 = STR *err_out)
// Exact port of conflict/sqlite.rt::validate_sqlite_master.
// Returns: 0 ok, 1 error written to err_out, 2 conservative skip (expression index).
.p2align 2
dmg_validate_sqlite_master:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = saved out_len
    // [sp, #104..135] = STR decl_idx_tbl[2] (32B)
    // [sp, #136..159] = DVEC cols (24B)
    // [sp, #160..167] = scratch
    mov x19, x0                     // ddb
    mov x20, x1                     // items
    mov x21, x2                     // nitems
    mov x22, x3                     // err_out

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]

    // ---- Pass 1: check_schema_basics ----
    mov x23, #0                     // i
.dvsm_p1:
    cmp x23, x21
    b.hs .dvsm_p2_init
    mov x9, #DI_SIZE
    madd x24, x23, x9, x20          // it = &items[i]

    // Check type is table | index | view | trigger
    mov x0, x24
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    bl dmg_is_type
    mov x25, x0                     // is_table
    cbnz x25, 10f
    mov x0, x24
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    bl dmg_is_type
    mov x26, x0                     // is_index
    cbnz x26, 11f
    mov x0, x24
    ADDR x1, dmg_k_view
    mov x2, #dmg_k_view_len
    bl dmg_is_type
    cbnz x0, .dvsm_p1_next
    mov x0, x24
    ADDR x1, dmg_k_trigger
    mov x2, #dmg_k_trigger_len
    bl dmg_is_type
    cbnz x0, .dvsm_p1_next
    // Unsupported type
    ADDR x0, dmg_s_sm_type1
    mov x1, #dmg_s_sm_type1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_type2
    mov x1, #dmg_s_sm_type2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

10: // Table: check name eq_ci tbl_name
    mov x26, #0
    ldp x0, x1, [x24, #DI_NAME]
    ldp x2, x3, [x24, #DI_TBL]
    bl dmg_eq_ci
    cbnz x0, 12f
    ADDR x0, dmg_s_sm_tbl1
    mov x1, #dmg_s_sm_tbl1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_tbl2
    mov x1, #dmg_s_sm_tbl2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

11: // Index: check duplicate index name among items[0..i)
    mov x27, #0
111:
    cmp x27, x23
    b.hs 12f
    mov x9, #DI_SIZE
    madd x28, x27, x9, x20
    mov x0, x28
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    bl dmg_is_type
    cbz x0, 112f
    ldp x0, x1, [x28, #DI_NAME]
    ldp x2, x3, [x24, #DI_NAME]
    bl dmg_eq_ci
    cbz x0, 112f
    ADDR x0, dmg_s_sm_dup1
    mov x1, #dmg_s_sm_dup1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x28, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_and
    mov x1, #dmg_s_sm_and_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err
112:
    add x27, x27, #1
    b 111b

12: // Table or Index rootpage checks
    ldr x27, [x24, #DI_ROOT]
    cbnz x27, 13f
    ADDR x0, dmg_s_sm_type1
    mov x1, #dmg_s_sm_type1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_root0
    mov x1, #dmg_s_sm_root0_len
    bl SYM(out_bytes)
    b .dvsm_err

13: cmp x27, #1
    b.ne 14f
    ADDR x0, dmg_s_sm_root1a
    mov x1, #dmg_s_sm_root1a_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sp_btick
    mov x1, #dmg_s_sp_btick_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

14: ldr x9, [x19, #DD_VIS_PAGES]
    cmp x27, x9
    b.ls 15f
    ADDR x0, dmg_s_sm_gt1
    mov x1, #dmg_s_sm_gt1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sp_btick
    mov x1, #dmg_s_sp_btick_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_gt2
    mov x1, #dmg_s_sm_gt2_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    ADDR x0, dmg_s_sm_gt3
    mov x1, #dmg_s_sm_gt3_len
    bl SYM(out_bytes)
    ldr x0, [x19, #DD_VIS_PAGES]
    bl SYM(out_u64)
    b .dvsm_err

15: ldr w9, [x19, #DD_LARGEST_ROOT]
    cbz w9, 16f
    cmp x27, #2
    b.ne 16f
    ADDR x0, dmg_s_sm_gt1
    mov x1, #dmg_s_sm_gt1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sp_btick
    mov x1, #dmg_s_sp_btick_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_av2
    mov x1, #dmg_s_sm_av2_len
    bl SYM(out_bytes)
    b .dvsm_err

16: // Check shared rootpage among items[0..i) (tables & indexes)
    mov x28, #0
161:
    cmp x28, x23
    b.hs .dvsm_p1_next
    mov x9, #DI_SIZE
    madd x25, x28, x9, x20
    ldr x9, [x25, #DI_ROOT]
    cmp x9, x27
    b.ne 162f
    mov x0, x25
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    bl dmg_is_type
    cbnz x0, 163f
    mov x0, x25
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    bl dmg_is_type
    cbz x0, 162f
163:
    ADDR x0, dmg_s_sm_shr1
    mov x1, #dmg_s_sm_shr1_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    ADDR x0, dmg_s_sm_shr2
    mov x1, #dmg_s_sm_shr2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sp_btick
    mov x1, #dmg_s_sp_btick_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sm_shr3
    mov x1, #dmg_s_sm_shr3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_sp_btick
    mov x1, #dmg_s_sp_btick_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err
162:
    add x28, x28, #1
    b 161b

.dvsm_p1_next:
    add x23, x23, #1
    b .dvsm_p1

    // ---- Pass 2: compute autoindex_slots for each table ----
.dvsm_p2_init:
    mov x23, #0
20: cmp x23, x21
    b.hs .dvsm_p3_init
    mov x9, #DI_SIZE
    madd x24, x23, x9, x20
    mov x0, x24
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    bl dmg_is_type
    cbz x0, 21f
    ldp x0, x1, [x24, #DI_SQL]
    cbz x0, 21f
    bl dmg_count_autoindexes
    str x0, [x24, #DI_AUTO_SLOTS]
21: add x23, x23, #1
    b 20b

    // ---- Pass 3: validate every index against its table ----
.dvsm_p3_init:
    mov x23, #0
.dvsm_p3:
    cmp x23, x21
    b.hs .dvsm_p4_init
    mov x9, #DI_SIZE
    madd x24, x23, x9, x20          // idx item
    mov x0, x24
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    bl dmg_is_type
    cbz x0, .dvsm_p3_next

    // Find matching table item (last table item with eq_ci(name, idx->tbl_name))
    mov x25, #0                     // found table item *
    mov x26, #0
30: cmp x26, x21
    b.hs 31f
    mov x9, #DI_SIZE
    madd x27, x26, x9, x20
    mov x0, x27
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    bl dmg_is_type
    cbz x0, 305f
    ldp x0, x1, [x27, #DI_NAME]
    ldp x2, x3, [x24, #DI_TBL]
    bl dmg_eq_ci
    cbz x0, 305f
    mov x25, x27
305:
    add x26, x26, #1
    b 30b
31: cbnz x25, 32f
    // Index refers to missing ordinary table
    ADDR x0, dmg_s_idx_miss1
    mov x1, #dmg_s_idx_miss1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_idx_miss2
    mov x1, #dmg_s_idx_miss2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

32: // Check implicit (sql == NULL) vs explicit (sql != NULL)
    ldp x0, x1, [x24, #DI_SQL]
    cbnz x0, 34f
    // Implicit index
    ldp x0, x1, [x24, #DI_NAME]
    ldp x2, x3, [x24, #DI_TBL]
    bl dmg_parse_autoindex_slot
    tbz x0, #63, 321f
    ADDR x0, dmg_s_imp_slot1
    mov x1, #dmg_s_imp_slot1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_imp_slot3
    mov x1, #dmg_s_imp_slot3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err
321:
    mov x26, x0                     // slot
    ldr x9, [x25, #DI_AUTO_SLOTS]
    cbz x26, 33f
    cmp x26, x9
    b.hi 33f
    cmp x26, #64
    b.hs .dvsm_p3_next
    mov x10, #1
    lsl x10, x10, x26
    ldr x11, [x25, #DI_FOUND_MASK]
    orr x11, x11, x10
    str x11, [x25, #DI_FOUND_MASK]
    b .dvsm_p3_next
33: ADDR x0, dmg_s_imp_slot1
    mov x1, #dmg_s_imp_slot1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_imp_slot2
    mov x1, #dmg_s_imp_slot2_len
    bl SYM(out_bytes)
    mov x0, x26
    bl SYM(out_u64)
    ADDR x0, dmg_s_on_tbl
    mov x1, #dmg_s_on_tbl_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

34: // Explicit index: check collision with implicit slot
    ldp x0, x1, [x24, #DI_NAME]
    ldp x2, x3, [x24, #DI_TBL]
    bl dmg_parse_autoindex_slot
    tbnz x0, #63, 35f
    cbz x0, 35f
    ldr x9, [x25, #DI_AUTO_SLOTS]
    cmp x0, x9
    b.hi 35f
    ADDR x0, dmg_s_exp_col1
    mov x1, #dmg_s_exp_col1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_exp_col2
    mov x1, #dmg_s_exp_col2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

35: // Parse CREATE INDEX SQL
    ldp x0, x1, [x24, #DI_SQL]
    add x2, sp, #104                // decl_idx_tbl[2]
    add x3, sp, #136                // cols DVEC
    bl dmg_parse_create_index
    cmp x0, #2
    b.eq .dvsm_p3_next              // expression/complex index -> valid in br
    cbz x0, 36f
    ADDR x0, dmg_s_ci_parse
    mov x1, #dmg_s_ci_parse_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

36: // Check decl_idx == idx->name and decl_tbl == idx->tbl_name (case-insensitive)
    ldp x0, x1, [sp, #104]
    ldp x2, x3, [x24, #DI_NAME]
    bl dmg_eq_ci
    cbz x0, 361f
    ldp x0, x1, [sp, #120]
    ldp x2, x3, [x24, #DI_TBL]
    bl dmg_eq_ci
    cbnz x0, 37f
361:
    ADDR x0, dmg_s_ci_decl1
    mov x1, #dmg_s_ci_decl1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ci_decl2
    mov x1, #dmg_s_ci_decl2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #104]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    ADDR x0, dmg_s_on_tbl
    mov x1, #dmg_s_on_tbl_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #120]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ci_decl3
    mov x1, #dmg_s_ci_decl3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err

37: // Check each indexed column exists in table SQL
    ldp x26, x27, [sp, #(136 + DVEC_PTR)]  // cols ptr, count
    mov x28, #0
371:
    cmp x28, x27
    b.hs .dvsm_p3_next
    ldp x0, x1, [x25, #DI_SQL]
    add x9, x26, x28, lsl #4
    ldp x2, x3, [x9]
    bl dmg_table_has_column
    cbnz x0, 372f
    ADDR x0, dmg_s_ci_col1
    mov x1, #dmg_s_ci_col1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    ADDR x0, dmg_s_on_tbl
    mov x1, #dmg_s_on_tbl_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ci_col2
    mov x1, #dmg_s_ci_col2_len
    bl SYM(out_bytes)
    add x9, x26, x28, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ci_col3
    mov x1, #dmg_s_ci_col3_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_TBL]
    bl SYM(out_bytes)
    b .dvsm_err
372:
    add x28, x28, #1
    b 371b

.dvsm_p3_next:
    add x23, x23, #1
    b .dvsm_p3

    // ---- Pass 4: verify every table has all its implicit autoindex slots 1..autoindex_slots ----
.dvsm_p4_init:
    mov x23, #0
40: cmp x23, x21
    b.hs .dvsm_ok
    mov x9, #DI_SIZE
    madd x24, x23, x9, x20
    mov x0, x24
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    bl dmg_is_type
    cbz x0, 42f
    ldr x25, [x24, #DI_AUTO_SLOTS]
    ldr x26, [x24, #DI_FOUND_MASK]
    mov x27, #1
41: cmp x27, x25
    b.hi 42f
    cmp x27, #64
    b.hs 42f
    mov x9, #1
    lsl x9, x9, x27
    tst x26, x9
    b.ne 415f
    ADDR x0, dmg_s_miss_slot1
    mov x1, #dmg_s_miss_slot1_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    ADDR x0, dmg_s_for_tbl
    mov x1, #dmg_s_for_tbl_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    b .dvsm_err
415:
    add x27, x27, #1
    b 41b
42: add x23, x23, #1
    b 40b

.dvsm_ok:
    mov x0, #0
    b .dvsm_ret
.dvsm_err:
    ldr x0, [sp, #96]
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
.dvsm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dmg_find_root(x0 = DMG_ITEM *items, x1 = nitems, x2 = type_p, x3 = type_n, x4 = STR *name) -> x0 = root or 0
.p2align 2
dmg_find_root:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // items
    mov x20, x1                     // nitems
    mov x21, x2                     // type_p
    mov x22, x3                     // type_n
    mov x23, x4                     // name STR *
    mov x24, #0
1:  cmp x24, x20
    b.hs 9f
    mov x9, #DI_SIZE
    madd x0, x24, x9, x19
    mov x1, x21
    mov x2, x22
    bl dmg_is_type
    cbz x0, 2f
    mov x9, #DI_SIZE
    madd x9, x24, x9, x19
    ldp x0, x1, [x9, #DI_NAME]
    ldp x2, x3, [x23]
    bl dmg_eq_ci
    cbz x0, 2f
    mov x9, #DI_SIZE
    madd x9, x24, x9, x19
    ldr x0, [x9, #DI_ROOT]
    b 10f
2:  add x24, x24, #1
    b 1b
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Pending-merge scan context (80 bytes)
#define DPM_DDB        0
#define DPM_CURR_CNT   8
#define DPM_LEG_CNT    16
#define DPM_CURR_VAL   24   // STR (first current value; p==0 if NULL)
#define DPM_LEG_VAL    40   // STR (first legacy value; p==0 if NULL)
#define DPM_WIT_VAL    56   // STR (runtime_schema_witness_v1 value; p==0 if absent/NULL)
#define DPM_SIZE       80

// dmg_meta_pend_cb(x0 = rowid, x1 = page_no, x2 = DB_VAL *vals, x3 = ncols, x4 = DPM *) -> 0
.p2align 2
dmg_meta_pend_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR key
    mov x19, x2                     // vals
    mov x20, x3                     // ncols
    mov x21, x4                     // dpm
    cmp x20, #1
    b.lo 9f
    ldr x9, [x19, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x22, [x21, #DPM_DDB]
    ldp x0, x1, [x19, #DV_PTR]
    ldr w2, [x22, #DD_ENCODING]
    add x3, sp, #48
    bl dmg_decode_text

    ldp x0, x9, [sp, #48]
    mov x10, #dmg_k_witness_len
    cmp x9, x10
    b.ne 05f
    ADDR x1, dmg_k_witness
    mov x2, #dmg_k_witness_len
    bl SYM(k_equal)
    cbz x0, 05f
    cmp x20, #2
    b.lo 9f
    ldr x10, [x19, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x19, #(DV_SIZE + DV_PTR)]
    ldr w2, [x22, #DD_ENCODING]
    add x3, x21, #DPM_WIT_VAL
    bl dmg_decode_text
    b 9f

05: ldp x0, x9, [sp, #48]
    mov x10, #dmg_k_pend2_len
    cmp x9, x10
    b.ne 9f
    ADDR x1, dmg_k_pend2
    mov x2, #dmg_k_pend2_len
    bl SYM(k_equal)
    cbz x0, 2f
    // sync_merge_pending_v2
    ldr x9, [x21, #DPM_CURR_CNT]
    cbnz x9, 1f
    cmp x20, #2
    b.lo 1f
    ldr x10, [x19, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 1f
    ldp x0, x1, [x19, #(DV_SIZE + DV_PTR)]
    ldr w2, [x22, #DD_ENCODING]
    add x3, x21, #DPM_CURR_VAL
    bl dmg_decode_text
1:  ldr x9, [x21, #DPM_CURR_CNT]
    add x9, x9, #1
    str x9, [x21, #DPM_CURR_CNT]
    b 9f

2:  ldp x0, x9, [sp, #48]
    ADDR x1, dmg_k_pend1
    mov x2, #dmg_k_pend1_len
    bl SYM(k_equal)
    cbz x0, 9f
    // sync_merge_pending_v1
    ldr x9, [x21, #DPM_LEG_CNT]
    cbnz x9, 3f
    cmp x20, #2
    b.lo 3f
    ldr x10, [x19, #(DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 3f
    ldp x0, x1, [x19, #(DV_SIZE + DV_PTR)]
    ldr w2, [x22, #DD_ENCODING]
    add x3, x21, #DPM_LEG_VAL
    bl dmg_decode_text
3:  ldr x9, [x21, #DPM_LEG_CNT]
    add x9, x9, #1
    str x9, [x21, #DPM_LEG_CNT]
9:  mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dmg_trim_ascii_empty(x0 = p, x1 = n, x2 = STR *trimmed_out) -> 1 if empty/NULL/whitespace-only, else 0.
.p2align 2
dmg_trim_ascii_empty:
    cbz x0, 9f
    cbz x1, 9f
1:  cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 11f
    cmp w9, #'\t'
    b.eq 11f
    cmp w9, #'\n'
    b.eq 11f
    cmp w9, #'\r'
    b.ne 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 9f
    sub x10, x1, #1
    ldrb w9, [x0, x10]
    cmp w9, #' '
    b.eq 21f
    cmp w9, #'\t'
    b.eq 21f
    cmp w9, #'\n'
    b.eq 21f
    cmp w9, #'\r'
    b.ne 3f
21: sub x1, x1, #1
    b 2b
3:  stp x0, x1, [x2]
    mov x0, #0
    ret
9:  stp xzr, xzr, [x2]
    mov x0, #1
    ret

// dmg_emit_pending_refusal(x0 = SETUP *, x1 = DPM *, x2 = flags) -> 0 if emitted via fault_keep, NOT_MINE if none/unhandled.
.p2align 2
dmg_emit_pending_refusal:
    sub sp, sp, #(112 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR trimmed
    // [sp, #80..95] = STR diag
    // [sp, #96..103] = saved out_len
    // [sp, #112..]  = HOLD
    mov x19, x0                     // setup
    mov x20, x1                     // dpm
    mov x21, x2                     // flags

    ldr x22, [x20, #DPM_CURR_CNT]
    ldr x23, [x20, #DPM_LEG_CNT]
    orr x9, x22, x23
    cbz x9, .depr_none

    // Only emit refusal for mutating commands (RF_DISP_REFUSE)
    bl SYM(open_refused_disposition)
    cmp x0, #RF_DISP_REFUSE
    b.ne .depr_none

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]

    // Classify (cond_ptr/len in x24/x25 -> save via flag w24: 0=malformed, 1=legacy) and diag in [sp, #80..95]
    cbz x22, 20f
    cbz x23, 30f
    // Both legacy and current
    mov x24, #0                     // malformed
    ADDR x0, dmg_s_pm_both1
    mov x1, #dmg_s_pm_both1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, dmg_s_pm_both2
    mov x1, #dmg_s_pm_both2_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, dmg_s_pm_both3
    mov x1, #dmg_s_pm_both3_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]
    add x1, sp, #80
    bl SYM(out_taken)
    b 50f

20: // current == 0, legacy > 0
    cmp x23, #1
    b.ls 21f
    mov x24, #0                     // malformed
    ADDR x0, dmg_s_pm_ldup1
    mov x1, #dmg_s_pm_ldup1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, dmg_s_pm_ldup2
    mov x1, #dmg_s_pm_ldup2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]
    add x1, sp, #80
    bl SYM(out_taken)
    b 50f
21: ldp x0, x1, [x20, #DPM_LEG_VAL]
    add x2, sp, #64
    bl dmg_trim_ascii_empty
    cbz x0, 22f
    mov x24, #0                     // malformed
    ADDR x9, dmg_s_pm_lemp
    mov x10, #dmg_s_pm_lemp_len
    stp x9, x10, [sp, #80]
    b 50f
22: mov x24, #1                     // legacy
    ADDR x9, dmg_s_pm_leg1
    mov x10, #dmg_s_pm_leg1_len
    stp x9, x10, [sp, #80]
    b 50f

30: // current > 0, legacy == 0
    cmp x22, #1
    b.ls 31f
    mov x24, #0                     // malformed
    ADDR x0, dmg_s_pm_ldup1
    mov x1, #dmg_s_pm_ldup1_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, dmg_s_pm_cdup2
    mov x1, #dmg_s_pm_cdup2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]
    add x1, sp, #80
    bl SYM(out_taken)
    b 50f
31: ldp x0, x1, [x20, #DPM_CURR_VAL]
    add x2, sp, #64
    bl dmg_trim_ascii_empty
    cbz x0, 32f
    mov x24, #0                     // malformed
    ADDR x9, dmg_s_pm_cemp
    mov x10, #dmg_s_pm_cemp_len
    stp x9, x10, [sp, #80]
    b 50f
32: ldp x9, x10, [sp, #64]
    cmp x10, #2
    b.ne .depr_none
    ldrb w11, [x9]
    ldrb w12, [x9, #1]
    cmp w11, #'{'
    b.ne .depr_none
    cmp w12, #'}'
    b.ne .depr_none
    mov x24, #0                     // malformed
    ADDR x9, dmg_s_pm_cobj
    mov x10, #dmg_s_pm_cobj_len
    stp x9, x10, [sp, #80]

50: // Take & drop HOLD_TWO unless DMG_LOCKED
    tbnz x21, #0, 51f               // DMG_LOCKED
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #112
    bl SYM(hold_take)
    cbnz x0, 55f
    add x0, sp, #112
    bl SYM(hold_drop)

51: // Check no_db (CTX_FLAGS & F_NO_DB or OPT_NO_DB or setup_no_db)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tst x10, #F_NO_DB
    b.ne 60f
    mov w0, #OPT_NO_DB
    bl SYM(line_global)
    cbnz x0, 60f
    bl SYM(setup_no_db)
    cbnz x0, 60f

    // DB mutation refusal
    ADDR x0, dmg_s_pm_db1
    mov x1, #dmg_s_pm_db1_len
    bl SYM(out_bytes)
    cbnz x24, 52f
    ADDR x0, dmg_s_pm_mal
    mov x1, #dmg_s_pm_mal_len
    b 53f
52: ADDR x0, dmg_s_pm_leg
    mov x1, #dmg_s_pm_leg_len
53: bl SYM(out_bytes)
    ADDR x0, dmg_s_pm_db2
    mov x1, #dmg_s_pm_db2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_pm_db3
    mov x1, #dmg_s_pm_db3_len
    bl SYM(out_bytes)
    b 70f

60: // no-DB mutation refusal
    ADDR x0, dmg_s_pm_nodb1
    mov x1, #dmg_s_pm_nodb1_len
    bl SYM(out_bytes)
    cbnz x24, 62f
    ADDR x0, dmg_s_pm_mal
    mov x1, #dmg_s_pm_mal_len
    b 63f
62: ADDR x0, dmg_s_pm_leg
    mov x1, #dmg_s_pm_leg_len
63: bl SYM(out_bytes)
    ADDR x0, dmg_s_pm_nodb2
    mov x1, #dmg_s_pm_nodb2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_pm_nodb3
    mov x1, #dmg_s_pm_nodb3_len
    bl SYM(out_bytes)

70: ldr x0, [sp, #96]
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl SYM(error_sync_conflict)
55: cmn x0, #1
    b.eq .depr_none
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)
    mov x0, #0
    b .depr_ret

.depr_none:
    mov x0, #NOT_MINE
.depr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + H_SIZE)
    ret

// ---- Wave 4A Helpers: Canonical Path & Auto-Recovery Refusal ----

// dmg_canon_db_path(x0 = SETUP *, x1 = STR *dir_out, x2 = STR *db_out):
// Resolves canonical parent directory of SU_DB (falling back to raw parent) and builds canonical db_path.
.p2align 2
dmg_canon_db_path:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1                     // dir_out
    mov x20, x2                     // db_out
    ldp x21, x22, [x0, #SU_DB]      // db_p, db_n

    // Find last '/' in db_p[0..db_n]
    mov x23, x22
1:  cbz x23, 2f
    sub x23, x23, #1
    ldrb w9, [x21, x23]
    CMP_SEP w9
    b.eq 3f
    b 1b
2:  // No slash: parent = ".", base = db_p[0..db_n]
    mov x0, #2
    bl SYM(arena_alloc)
    mov w9, #'.'
    strb w9, [x0]
    strb wzr, [x0, #1]
    mov x24, x0                     // parent_cstr
    mov x25, x21                    // base_p
    mov x26, x22                    // base_n
    b 4f
3:  // Slash at x23: parent = db_p[0..max(1,x23)], base = db_p[x23+1..db_n]
    mov x9, #1
    cmp x23, #0
    csel x25, x9, x23, eq           // parent_len (callee-saved across arena_alloc)
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x21
    mov x2, x25
    bl dmg_copy
    strb wzr, [x0]
    add x25, x21, x23
    add x25, x25, #1
    sub x26, x22, x23
    sub x26, x26, #1
4:  mov x0, x24
    mov x1, x19
    bl SYM(file_canon_dir)
    cbz x0, 5f
    // Fallback to raw parent
    mov x0, x24
    bl dmg_c_len
    stp x24, x0, [x19]
5:  // db_out = dir_out + "/" + base (unless dir_out ends with '/')
    ldp x21, x22, [x19]             // dir_p, dir_n
    mov x23, #1                     // need_slash
    cbz x22, 6f
    sub x9, x22, #1
    ldrb w10, [x21, x9]
    CMP_SEP w10
    cset x23, ne
6:  add x9, x22, x23
    add x9, x9, x26
    add x0, x9, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x21
    mov x2, x22
    bl dmg_copy
    cbz x23, 7f
    mov w9, #SEP
    strb w9, [x0], #1
7:  mov x1, x25
    mov x2, x26
    bl dmg_copy
    strb wzr, [x0]
    sub x9, x0, x24
    stp x24, x9, [x20]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dmg_emit_auto_recovery_open_err(x0 = SETUP *, x1 = err_p, x2 = err_n, x3 = flags) -> void (sets CTX_FAULT via fault_keep)
// Acquires & drops HOLD_TWO unless DMG_LOCKED, then formats Automatic database recovery refused (conflict.rt:252-274).
.p2align 2
dmg_emit_auto_recovery_open_err:
    cbnz x2, .dea_words
    ret                             // broken in a way that this port has no words for
.dea_words:
    sub sp, sp, #(128 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = STR canon_dir
    // [sp, #80..95]  = STR canon_db
    // [sp, #96..111] = STR msg
    // [sp, #112..119]= saved out_len
    // [sp, #128..]   = HOLD
    mov x19, x0                     // setup
    mov x20, x1                     // err_p
    mov x21, x2                     // err_n
    mov x22, x3                     // flags

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 99f
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #112]
    bl SYM(line_never_opens)        // so it doesn't come to a recovery
    cbnz x0, 99f

    // Acquire & drop HOLD_TWO unless DMG_LOCKED
    tbnz x22, #0, 1f
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_SH)
    add x2, sp, #128
    bl SYM(hold_take)
    cbnz x0, 55f
    add x0, sp, #128
    bl SYM(hold_drop)

1:  mov x0, x19
    add x1, sp, #64
    add x2, sp, #80
    bl dmg_canon_db_path

    ADDR x0, dmg_s_ar1
    mov x1, #dmg_s_ar1_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ar2
    mov x1, #dmg_s_ar2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]           // canon_db
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ar3
    mov x1, #dmg_s_ar3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]           // canon_dir
    cbz x1, 2f
    bl SYM(out_bytes)
    ADDR x0, dmg_s_rec_dir
    mov x1, #dmg_s_rec_dir_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, dmg_s_rec_rel
    mov x1, #dmg_s_rec_rel_len
    bl SYM(out_bytes)
3:  ADDR x0, dmg_s_ar4
    mov x1, #dmg_s_ar4_len
    bl SYM(out_bytes)

    ldr x0, [sp, #112]
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl SYM(error_sync_conflict)
55: cmn x0, #1
    b.eq 99f
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + H_SIZE)
    ret

// void recovery_refused(SETUP *, const STR *why): br's words for a database that it can't open, and so doesn't make anew either (fault_keep)
FN(recovery_refused)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldp x1, x2, [x1]
    mov x3, #0
    bl dmg_emit_auto_recovery_open_err
    ldp x29, x30, [sp], #16
    ret
END(recovery_refused)

// dmg_validate_freelist(x0 = DMG_DB *, x1 = DMG_ITEM *items, x2 = nitems, x3 = STR *err_out) -> 0 ok, 1 error.
// Exact match for conflict/sqlite.rt::validate_freelist.
.p2align 2
dmg_validate_freelist:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103] = page_p scratch, [sp, #104..111] = how many free pages are still to be found
    mov x19, x0                     // ddb
    mov x20, x1                     // items
    mov x21, x2                     // nitems
    mov x22, x3                     // err_out

    ldr w23, [x19, #DD_FREELIST]    // trunk
    cbz w23, .dvf_ok
    ldr w9, [x19, #DD_FREE_COUNT]   // the engine looks at no more pages than the header counts (fsqlite pager.rs, load_freelist_from_disk)
    cbz w9, .dvf_ok
    str x9, [sp, #104]
    ldr x24, [x19, #DD_VIS_PAGES]
    cbz x24, .dvf_ok
    mov x9, #1
    lsl x9, x9, #20
    cmp x24, x9
    b.hi .dvf_ok

    // Allocate two bitmaps of (vis_pages + 8) >> 3 bytes: seen_trunks (x25), free_set (x26)
    add x27, x24, #8
    lsr x27, x27, #3
    mov x0, x27
    bl SYM(arena_alloc)
    mov x25, x0                     // seen_trunks
    mov x0, x27
    bl SYM(arena_alloc)
    mov x26, x0                     // free_set

    // max_leaves = (usable - 8) / 4
    ldr x27, [x19, #DD_USABLE]
    cmp x27, #8
    b.lo .dvf_ok
    sub x27, x27, #8
    lsr x27, x27, #2                // max_leaves

1:  cbz x23, 5f
    ldr x9, [sp, #104]
    cbz x9, 5f
    cmp x23, x24
    b.hi 5f
    // Check seen_trunks[trunk]
    lsr x9, x23, #3
    and x10, x23, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x25, x9]
    tst w12, w11
    b.ne 7f
    orr w12, w12, w11
    strb w12, [x25, x9]
    // Fetch trunk page
    mov x0, x19
    mov x1, x23
    add x2, sp, #96
    mov x3, x22
    bl dmg_fetch_page
    cbnz x0, 5f
    // Mark trunk in free_set
    lsr x9, x23, #3
    and x10, x23, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x26, x9]
    orr w12, w12, w11
    strb w12, [x26, x9]
    ldr x9, [sp, #104]
    sub x9, x9, #1
    str x9, [sp, #104]

    ldr x28, [sp, #96]              // page_p
    mov x0, x28
    mov x1, #4
    bl dmg_u32_be                   // leaf_count
    cmp x0, x27
    b.ls 2f
    // leaf_count > max_leaves!
    mov x28, x0
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_fl1
    mov x1, #dmg_s_fl1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, dmg_s_fl2
    mov x1, #dmg_s_fl2_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    ADDR x0, dmg_s_fl3
    mov x1, #dmg_s_fl3_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    mov x0, x24
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
    b .dvf_ret

7:  ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_fl_loop
    mov x1, #dmg_s_fl_loop_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    mov x0, x24
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
    b .dvf_ret

2:  // Mark leaf_count leaf pages in free_set (inline BE u32 load — no call inside loop)
    mov x13, x0                     // leaf_count
    mov x14, #0
3:  cmp x14, x13
    b.hs 4f
    ldr x9, [sp, #104]
    cbz x9, 4f
    add x15, x14, #2
    lsl x15, x15, #2                // 8 + i*4
    add x15, x28, x15
    ldrb w9, [x15]
    ldrb w10, [x15, #1]
    ldrb w11, [x15, #2]
    ldrb w12, [x15, #3]
    orr w0, w12, w11, lsl #8
    orr w0, w0, w10, lsl #16
    orr w0, w0, w9, lsl #24
    cbz x0, 35f
    cmp x0, x24
    b.hi 35f
    lsr x9, x0, #3
    and x10, x0, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x26, x9]
    orr w12, w12, w11
    strb w12, [x26, x9]
    ldr x9, [sp, #104]
    sub x9, x9, #1
    str x9, [sp, #104]
35: add x14, x14, #1
    b 3b

4:  mov x0, x28
    mov x1, #0
    bl dmg_u32_be                   // next_trunk
    mov x23, x0
    b 1b

5:  // Check if any table or index in sqlite_master uses a rootpage in free_set
    mov x23, #0
6:  cmp x23, x21
    b.hs .dvf_ok
    mov x9, #DI_SIZE
    madd x25, x23, x9, x20          // item
    ldp x0, x1, [x25, #DI_TYPE]
    cmp x1, #5
    b.ne 62f
    ADDR x1, dmg_k_table
    mov x2, #5
    bl SYM(k_equal)
    cbnz x0, 65f
    ldp x0, x1, [x25, #DI_TYPE]
    ADDR x1, dmg_k_index
    mov x2, #5
    bl SYM(k_equal)
    cbnz x0, 65f
62: add x23, x23, #1
    b 6b
65: ldr x27, [x25, #DI_ROOT]
    cbz x27, 62b
    cmp x27, x24
    b.hi 62b
    lsr x9, x27, #3
    and x10, x27, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x26, x9]
    tst w12, w11
    b.eq 62b
    // Found sqlite_master table/index using free rootpage!
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_fl_use1
    mov x1, #dmg_s_fl_use1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #DI_TYPE]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_fl_use2
    mov x1, #dmg_s_fl_use2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x25, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_fl_use3
    mov x1, #dmg_s_fl_use3_len
    bl SYM(out_bytes)
    mov x0, x27
    bl SYM(out_u64)
    mov x0, x24
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
    b .dvf_ret

.dvf_ok:
    mov x0, #0
.dvf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dmg_bsearch_own(x0 = u64 hash64) -> 1 if in dmg_own_rows (165 entries), else 0.
.p2align 2
dmg_bsearch_own:
    ADDR x1, dmg_own_rows
    mov x2, #0
    mov x3, #165
1:  cmp x2, x3
    b.hs 9f
    add x4, x2, x3
    lsr x4, x4, #1
    ldr x5, [x1, x4, lsl #3]
    cmp x0, x5
    b.eq 8f
    b.lo 2f
    add x2, x4, #1
    b 1b
2:  mov x3, x4
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// dmg_plain(x0 = text, x1 = len) -> x0 = the text of an index in small letters without spaces, quotes and "if not exists", x1 its length.
// x0 0 where it has "asc" or "collate", which may say nothing
//   x19 text  x20 len  x21 what comes out
.p2align 2
dmg_plain:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x1, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x10, #0                     // length of what comes out
    cbz x20, 6f
1:  ldrb w9, [x19], #1
    cmp w9, #' '
    b.ls 5f
    cmp w9, #'"'
    b.eq 5f
    cmp w9, #'`'
    b.eq 5f
    cmp w9, #'['
    b.eq 5f
    cmp w9, #']'
    b.eq 5f
    cmp w9, #39
    b.eq 5f
    sub w11, w9, #'A'
    cmp w11, #26
    b.hs 2f
    add w9, w9, #32
2:  strb w9, [x21, x10]
    add x10, x10, #1
    ADDR x11, dmg_p_exists          // ends here one of the words?
    mov x12, #dmg_p_exists_len
    mov x13, #1
3:  cmp x10, x12
    b.lo 45f
    sub x14, x10, x12
    add x14, x21, x14
    mov x15, #0
4:  ldrb w16, [x14, x15]
    ldrb w17, [x11, x15]
    cmp w16, w17
    b.ne 45f
    add x15, x15, #1
    cmp x15, x12
    b.lo 4b
    cbz x13, 7f
    sub x10, x10, x12
    b 5f
45: cmp x13, #0
    b.eq 46f
    ADDR x11, dmg_p_asc
    mov x12, #dmg_p_asc_len
    mov x13, #0
    b 3b
46: cmp x12, #3                    // that was "asc"
    b.ne 5f
    ADDR x11, dmg_p_collate
    mov x12, #dmg_p_collate_len
    b 3b
5:  sub x20, x20, #1
    cbnz x20, 1b
6:  mov x0, x21
    mov x1, x10
    b 9f
7:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
RODATA
TEXT_LIT dmg_p_exists,  "ifnotexists"
TEXT_LIT dmg_p_asc,     "asc"
TEXT_LIT dmg_p_collate, "collate"
TEXT

// int64_t row_spoils(const DMG_ITEM *): dmg_spoils for other modules. Only its four texts are looked at
FN(row_spoils)
    b dmg_spoils
END(row_spoils)

// dmg_spoils(x0 = const DMG_ITEM *, a row that isn't br's own) -> 1 `br` can't work with it, and can't mend it. 0 it's nothing to br, for it
// touches none of its tables. -1 `br` mends it, or has other words for it
//   x19 the row  x20 br's own line for the table
.p2align 2
dmg_spoils:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x0, x1, [x19, #DI_TBL]
    mov x2, #0
    bl SYM(newdb_own_row)
    cbz x0, 9f
    mov x20, x0
    ldp x0, x1, [x19, #DI_TYPE]
    cmp x1, #5
    b.ne 7f
    ldrb w9, [x0]
    cmp w9, #'t'
    b.eq 1f
    ldp x0, x1, [x19, #DI_NAME]     // an index. One of br's own name is the same in other letters, or one that br doesn't take
    mov x2, #1
    bl SYM(newdb_own_row)
    cbz x0, 8f
    ldr x20, [x0, #24]
    cbz x20, 7f
    mov x0, x20
    bl SYM(c_length)
    mov x1, x0
    mov x0, x20
    bl dmg_plain
    mov x20, x0
    mov x21, x1
    ldp x0, x1, [x19, #DI_SQL]
    bl dmg_plain
    cbz x0, 7f
    cmp x1, x21
    b.ne 8f
    mov x2, x1
    mov x1, x20
    bl SYM(k_equal)
    cbnz x0, 7f
    b 8f
1:  ADDR x21, dmg_mended
2:  ldr x0, [x21], #8
    cbz x0, 3f
    bl SYM(c_length)
    ldr x9, [x19, #(DI_NAME + 8)]
    cmp x0, x9
    b.ne 2b
    mov x2, x0
    ldur x0, [x21, #-8]
    ldr x1, [x19, #DI_NAME]
    bl SYM(k_equal)
    cbz x0, 2b
    b 7f
3:  ldr x21, [x20, #24]             // more columns than br knows: its own text, and somewhere in it more, with a comma in front
    cbz x21, 7f
    mov x0, x21
    bl SYM(c_length)
    ldp x1, x9, [x19, #DI_SQL]
    cmp x9, x0
    b.ls 7f
    mov x10, #0                     // what both begin with
4:  ldrb w11, [x21, x10]
    ldrb w12, [x1, x10]
    cmp w11, w12
    b.ne 5f
    add x10, x10, #1
    cmp x10, x0
    b.lo 4b
    b 7f
5:  cbz x10, 7f
    cmp w12, #','
    b.eq 6f
    sub x11, x10, #1
    ldrb w11, [x21, x11]
    cmp w11, #','
    b.ne 7f
6:  sub x2, x0, x10                 // and the rest of its own is the end of this one
    add x0, x21, x10
    add x1, x1, x9
    sub x1, x1, x2
    bl SYM(k_equal)
    cbz x0, 7f
8:  mov x0, #1
    b 9f
7:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

RELRO
.p2align 3
dmg_mended:                         // the first one is made anew by br, for the others it says what is wrong with them
    .quad dmg_n_issues, dmg_n_close, dmg_n_gate, dmg_n_cap1, dmg_n_cap2, dmg_n_cap3, 0
RODATA
dmg_n_issues: .asciz "issues"
dmg_n_close:  .asciz "close_metadata"
dmg_n_gate:   .asciz "gate_results"
dmg_n_cap1:   .asciz "capacity_exemptions"
dmg_n_cap2:   .asciz "capacity_exemption_history"
dmg_n_cap3:   .asciz "capacity_occupancy"
TEXT

// dmg_is_runtime_schema_incompatible(x0 = DMG_DB *, x1 = DMG_ITEM *items, x2 = nitems, x3 = DPM *) -> 1 if incompatible, else 0.
// Exact match for conflict/sqlite.rt::is_runtime_schema_incompatible.
.p2align 2
dmg_is_runtime_schema_incompatible:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111] = 32B sha256 digest
    // [sp, #112..143] = 32B expected ".cookie-<N>" suffix
    mov x19, x0                     // ddb
    mov x20, x1                     // items
    mov x21, x2                     // nitems
    mov x22, x3                     // dpm

    ldr w9, [x19, #DD_EFF_UVER]
    cmp w9, #19
    b.ne .drsi_no

    mov x23, #0                     // has_extra = 0
    mov x24, #0                     // idx
1:  cmp x24, x21
    b.hs 4f
    mov x9, #DI_SIZE
    madd x25, x24, x9, x20          // item
    // Any trigger -> return 0 (handled by dmg_check_triggers)
    ldp x0, x1, [x25, #DI_TYPE]
    mov x2, #dmg_k_trigger_len
    cmp x1, x2
    b.ne 2f
    ADDR x1, dmg_k_trigger
    bl SYM(k_equal)
    cbnz x0, .drsi_no
2:  cbnz x23, 3f                    // already found an extra row, keep checking for triggers
    // Compute SHA-256 of (u64_le(len) + bytes) for type, name, tbl, sql
    ldr x9, [x25, #(DI_TYPE + 8)]
    ldr x10, [x25, #(DI_NAME + 8)]
    add x9, x9, x10
    ldr x10, [x25, #(DI_TBL + 8)]
    add x9, x9, x10
    ldr x10, [x25, #(DI_SQL + 8)]
    add x9, x9, x10
    add x26, x9, #32                // total hash input len
    mov x0, x26
    bl SYM(arena_alloc)
    str x0, [sp, #128]
    // Push 4 fields
    ldr x2, [x25, #(DI_TYPE + 8)]
    str x2, [x0], #8
    ldr x1, [x25, #DI_TYPE]
    bl dmg_copy
    ldr x2, [x25, #(DI_NAME + 8)]
    str x2, [x0], #8
    ldr x1, [x25, #DI_NAME]
    bl dmg_copy
    ldr x2, [x25, #(DI_TBL + 8)]
    str x2, [x0], #8
    ldr x1, [x25, #DI_TBL]
    bl dmg_copy
    ldr x2, [x25, #(DI_SQL + 8)]
    str x2, [x0], #8
    cbz x2, 25f
    ldr x1, [x25, #DI_SQL]
    bl dmg_copy
25: ldr x0, [sp, #128]
    mov x1, x26
    add x2, sp, #80
    bl SYM(sha256)
    ldr x0, [sp, #80]
    rev x0, x0
    bl dmg_bsearch_own
    cbnz x0, 3f
    mov x0, x25
    bl dmg_spoils
    tbnz x0, #63, .drsi_no
    mov x23, x0
3:  add x24, x24, #1
    b 1b

4:  cbz x23, .drsi_no
    // Has extra row: check if metadata witness starts with "schema-19.contract-" and ends with ".cookie-<cookie>"
    ldp x24, x25, [x22, #DPM_WIT_VAL]
    cbz x24, .drsi_yes
    mov x9, #dmg_s_wit_pfx_len
    cmp x25, x9
    b.lo .drsi_yes
    mov x0, x24
    ADDR x1, dmg_s_wit_pfx
    mov x2, #dmg_s_wit_pfx_len
    bl SYM(k_equal)
    cbz x0, .drsi_yes
    // Format ".cookie-<cookie>" into output scratch via out_taken
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_wit_cook
    mov x1, #dmg_s_wit_cook_len
    bl SYM(out_bytes)
    ldr w0, [x19, #DD_COOKIE]
    bl SYM(out_u64)
    mov x0, x26
    add x1, sp, #112
    bl SYM(out_taken)
    ldp x1, x2, [sp, #112]          // expected suffix p, n
    cmp x25, x2
    b.lo .drsi_yes
    sub x9, x25, x2
    add x0, x24, x9
    bl SYM(k_equal)
    cbnz x0, .drsi_no

.drsi_yes:
    mov x0, #1
    b .drsi_ret
.drsi_no:
    mov x0, #0
.drsi_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// dmg_walk_index_err(x0 = DMG_DB *, x1 = root_pno, x2 = STR *err_out) -> 0 ok, 1 error in err_out.
.p2align 2
dmg_walk_index_err:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  = DVEC stack (24B)
    // [sp, #104..111] = visited bitmap ptr
    // [sp, #112..119] = vis_cap
    // [sp, #120..127] = page_p scratch
    mov x19, x0                     // ddb
    mov x20, x1                     // root
    mov x21, x2                     // err_out

    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    ldr x9, [x19, #DD_VIS_PAGES]
    add x9, x9, #64
    cmp x9, #65536
    mov x10, #65536
    csel x9, x10, x9, hi
    str x9, [sp, #112]
    add x0, x9, #8
    lsr x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #104]

    add x0, sp, #80
    mov x1, #8
    bl dmg_vec_push
    str x20, [x0]

1:  ldr x9, [sp, #88]
    cbz x9, 8f
    sub x9, x9, #1
    str x9, [sp, #88]
    ldr x10, [sp, #80]
    ldr x22, [x10, x9, lsl #3]      // pno
    cbnz x22, 2f
    ADDR x9, dmg_s_pg0
    mov x10, #dmg_s_pg0_len
    stp x9, x10, [x21]
    b 9f
2:  ldr x9, [sp, #112]
    cmp x22, x9
    b.hs 25f
    ldr x10, [sp, #104]
    lsr x11, x22, #3
    and x12, x22, #7
    mov w13, #1
    lsl w13, w13, w12
    ldrb w14, [x10, x11]
    tst w14, w13
    b.eq 22f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_cycle
    mov x1, #dmg_s_cycle_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    mov x0, x23
    mov x1, x21
    bl SYM(out_taken)
    b 9f
22: orr w14, w14, w13
    strb w14, [x10, x11]
25: mov x0, x19
    mov x1, x22
    add x2, sp, #120
    mov x3, x21
    bl dmg_fetch_page
    cbnz x0, 9f
    ldr x23, [sp, #120]             // page_p
    mov x0, x23
    mov x1, x22
    ldr x2, [x19, #DD_USABLE]
    mov x3, #1                      // is_index
    mov x4, x21
    bl dmg_validate_btree_header
    tbnz x0, #63, 9f
    and x24, x0, #0xff
    cmp x24, #0x02
    b.ne 1b
    ubfx x25, x0, #16, #16          // cells
    ubfx x26, x0, #32, #16          // hdr_off
    mov x0, x23
    add x1, x26, #8
    bl dmg_u32_be
    mov x24, x0
    add x0, sp, #80
    mov x1, #8
    bl dmg_vec_push
    str x24, [x0]
    add x26, x26, #12
3:  cbz x25, 1b
    sub x25, x25, #1
    mov x0, x23
    add x1, x26, x25, lsl #1
    bl dmg_u16_be
    mov x1, x0
    ldr x9, [x19, #DD_USABLE]
    add x10, x1, #4
    cmp x10, x9
    b.ls 35f
    ADDR x9, dmg_s_cell_past
    mov x10, #dmg_s_cell_past_len
    stp x9, x10, [x21]
    b 9f
35: mov x0, x23
    bl dmg_u32_be
    mov x24, x0
    add x0, sp, #80
    mov x1, #8
    bl dmg_vec_push
    str x24, [x0]
    b 3b

8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// dmg_nodb_ns_pre(x0 = SETUP *, x1 = db_p, x2 = db_n, x3 = STR *err_out) -> 0 ok, 1 error written to err_out.
// Checks unsafe (non-regular/symlink) -fsqlite-ns-gate / -fsqlite-ns-use under --no-db (runs BEFORE db_len < 100).
.p2align 2
dmg_nodb_ns_pre:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = STR canon_dir
    // [sp, #80..95]  = STR canon_db
    // [sp, #96..103] = saved out_len
    // [sp, #112..]   = STAT_STRUCT
    mov x19, x0                     // setup
    mov x20, x1                     // db_p
    mov x21, x2                     // db_n
    mov x22, x3                     // err_out

    mov x23, #0                     // 0 = gate, 1 = use
1:  cmp x23, #2
    b.hs 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, dmg_suf_ns_gate
    ADDR x9, dmg_suf_ns_use
    cbz x23, 11f
    mov x2, x9
11: bl dmg_join_suffix
    mov x24, x0                     // raw sidecar path
    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 2f                // absent or error -> skip
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 2f
    // Non-regular or symlink namespace sidecar!
    mov x0, x19
    add x1, sp, #64
    add x2, sp, #80
    bl dmg_canon_db_path
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]
    ADDR x0, dmg_s_ns_unsafe1
    mov x1, #dmg_s_ns_unsafe1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]           // canon_db
    bl SYM(out_bytes)
    ADDR x0, dmg_suf_ns_gate
    ADDR x9, dmg_suf_ns_use
    cbz x23, 12f
    mov x0, x9
12: mov x24, x0
    bl dmg_c_len
    mov x1, x0
    mov x0, x24
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ns_unsafe2
    mov x1, #dmg_s_ns_unsafe2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
    b 9f
2:  add x23, x23, #1
    b 1b
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// dmg_nodb_ns_post(x0 = SETUP *, x1 = db_p, x2 = db_n, x3 = STR *err_out) -> 0 ok, 1 error written to err_out.
// Checks namespace_cannot_open_path (-fsqlite-ns-gate/use EACCES, or -fsqlite-ns-use > 40B) under --no-db (AFTER db_len >= 100).
.p2align 2
dmg_nodb_ns_post:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // setup
    mov x20, x1                     // db_p
    mov x21, x2                     // db_n
    mov x22, x3                     // err_out

    mov x23, #0                     // 0 = gate, 1 = use
1:  cmp x23, #2
    b.hs 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, dmg_suf_ns_gate
    ADDR x9, dmg_suf_ns_use
    cbz x23, 11f
    mov x2, x9
11: bl dmg_join_suffix
    mov x24, x0
    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 4f
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 4f
    // Test O_RDONLY open for EACCES
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 2f
    bl SYM(sys_close)
    // If -fsqlite-ns-use and size > 40 -> unable to open <canon_db>
    cbz x23, 4f
    add x9, sp, #112
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #40
    b.ls 4f
    mov x0, x19
    add x1, sp, #64
    add x2, sp, #80
    bl dmg_canon_db_path
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]
    ADDR x0, dmg_s_unable1
    mov x1, #dmg_s_unable1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_unable2
    mov x1, #dmg_s_unable2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
    b 9f
2:  cmn x0, #E_ACCES
    b.ne 4f
    mov x0, x19
    add x1, sp, #64
    add x2, sp, #80
    bl dmg_canon_db_path
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]
    ADDR x0, dmg_s_unable1
    mov x1, #dmg_s_unable1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ADDR x0, dmg_suf_ns_gate
    ADDR x9, dmg_suf_ns_use
    cbz x23, 21f
    mov x0, x9
21: mov x24, x0
    bl dmg_c_len
    mov x1, x0
    mov x0, x24
    bl SYM(out_bytes)
    ADDR x0, dmg_s_unable2
    mov x1, #dmg_s_unable2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #1
    b 9f
4:  add x23, x23, #1
    b 1b
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// dmg_nodb_wal_shm(x0 = db_p, x1 = db_n, x2 = STR *err_out) -> 0 ok, 1 error written to err_out.
// Checks -journal EACCES, -wal EACCES (R or RW), -shm non-regular / EACCES (R vs RW) under --no-db (conflict.rt:990-1018).
.p2align 2
dmg_nodb_wal_shm:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db_p
    mov x20, x1                     // db_n
    mov x21, x2                     // err_out

    // 1. -journal: EACCES on O_RDONLY -> Permission denied
    mov x0, x19
    mov x1, x20
    ADDR x2, dmg_suf_journal
    bl dmg_join_suffix
    mov x22, x0
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #64
    bl SYM(sys_statat)
    tbnz x0, #63, 20f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 20f
    mov x0, x22
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 11f
    bl SYM(sys_close)
    b 20f
11: cmn x0, #E_ACCES
    b.eq .dnws_perm

20: // 2. -wal: EACCES on O_RDONLY -> Permission denied (read-only pending inspection never opens -wal O_RDWR)
    mov x0, x19
    mov x1, x20
    ADDR x2, dmg_suf_wal
    bl dmg_join_suffix
    mov x22, x0
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #64
    bl SYM(sys_statat)
    tbnz x0, #63, 30f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 30f
    mov x0, x22
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 21f
    bl SYM(sys_close)
    b 30f
21: cmn x0, #E_ACCES
    b.eq .dnws_perm

30: // 3. -shm: non-regular -> Refusing schema preflight; EACCES O_RDONLY -> SHM changed; EACCES O_RDWR -> Permission denied
    mov x0, x19
    mov x1, x20
    ADDR x2, dmg_suf_shm
    bl dmg_join_suffix
    mov x22, x0
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #64
    bl SYM(sys_statat)
    tbnz x0, #63, 80f
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne .dnws_shm_notreg
    mov x0, x22
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 31f
    bl SYM(sys_close)
    mov x0, x22
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 32f
    bl SYM(sys_close)
    b 80f
31: cmn x0, #E_ACCES
    b.ne 80f
    ADDR x9, dmg_s_shm_perm
    mov x10, #dmg_s_shm_perm_len
    stp x9, x10, [x21]
    mov x0, #1
    b 99f
32: cmn x0, #E_ACCES
    b.eq .dnws_perm
    b 80f

.dnws_shm_notreg:
    ADDR x9, dmg_s_shm_notreg
    mov x10, #dmg_s_shm_notreg_len
    stp x9, x10, [x21]
    mov x0, #1
    b 99f
.dnws_perm:
    ADDR x9, dmg_s_perm
    mov x10, #dmg_s_perm_len
    stp x9, x10, [x21]
    mov x0, #1
    b 99f
80: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// ---- Public Entry Points ----

// int64_t damage_open_failed(SETUP *setup, uint64_t flags):
// Called from rows_open / w_check_nodb_db / write_ready / cmd_sync when db_open or store_ready failed
// on an existing beads.db. Diagnoses header, rollback journal, -wal dir, sqlite_master schema reload,
// sqlite_sequence, and metadata/pending-merge damage, and emits br's exact error/warning via open_refused
// (and fault_keep).
// Always returns NOT_MINE (with CTX_FAULT populated if diagnosed, or CTX_FAULT untouched if outside scope).
FN(damage_open_failed)
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR err_out
    // [sp, #112..127] = STR main_file
    // [sp, #128..151] = ctx_and_err { void *cb_ctx; STR err_out; } (24B)
    // [sp, #152..183] = DSW (32B: ddb, DVEC items)
    // [sp, #184..199] = STR name scratch
    // [sp, #200..207] = page_p scratch
    // [sp, #208..215] = refuse_lock_flag (0 or REFUSE_LOCKED)
    // [sp, #224..]    = STAT_STRUCT
    mov x19, x0                     // setup
    mov x20, x1                     // flags
    mov x9, #0
    tbz x20, #0, 1f
    mov x9, #REFUSE_LOCKED
1:  str x9, [sp, #208]

    // Already have a fault? Do not overwrite
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .dof_ret

    // Refuse non-empty RUST_LOG or FSQLITE_TRUSTED_UNIX_* env vars
    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, .dof_ret
2:  bl dmg_has_trusted_env
    cbnz x0, .dof_ret

    // Check disposition (skip doctor / sync --merge)
    bl SYM(open_refused_disposition)
    cbz x0, .dof_ret
    mov x21, x0                     // disposition (1=REFUSE, 2=READONLY)
    mov x0, x19
    bl SYM(refused_elsewhere)
    cbnz x0, .dof_ret
    mov x0, x19
    mov x1, x20
    bl SYM(copy_refused)
    cbnz x0, .dof_ret

    // Stat main DB: must exist as regular file with nlink == 1
    ldp x22, x23, [x19, #SU_DB]     // db_p, db_n
    cbz x22, .dof_ret
    cbz x23, .dof_ret
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, .dof_ret
    add x9, sp, #224
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
    ldr w11, [x9, #STAT_LINKS_OFF]
#endif
    and w12, w10, #S_IFMT
    cmp w12, #S_IFREG
    b.ne .dof_ret
    cmp w11, #1
    b.ne .dof_ret

    // On mutating commands, require beads.db to be O_RDWR openable (defer EACCES to perm.S)
    cmp x21, #RF_DISP_REFUSE
    b.ne 3f
    mov x0, x22
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .dof_ret
    bl SYM(sys_close)
3:
    // Check namespace sidecars are safe (for non---no-db, defer unsafe sidecars to lane 1; --no-db checks after SQLite magic)
    tbnz x20, #1, 35f
    mov x0, x22
    mov x1, x23
    bl dmg_ns_sidecars_safe
    cbnz x0, .dof_ret

35: // Map main DB
    mov x0, x22
    add x1, sp, #112
    bl SYM(file_map)
    cbnz x0, .dof_ret
    ldp x24, x25, [sp, #112]        // main_p, main_n

    // Must start with "SQLite format 3\0" (non-SQLite handled below for mutating auto-recovery refusal when -wal absent)
    cmp x25, #16
    b.lo 355f
    mov x0, x24
    ADDR x1, dmg_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbnz x0, 359f
355: // Non-SQLite non-empty main DB on mutating command with JSONL & absent -wal -> auto_recovery_refused!
    cbz x25, .dof_ret
    tbnz x20, #1, .dof_ret          // skip under --no-db
    cmp x21, #RF_DISP_REFUSE
    b.ne .dof_ret
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .dof_ret
    mov x0, x22
    mov x1, x23
    ADDR x2, dmg_suf_wal
    bl dmg_join_suffix
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #224
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne .dof_ret                   // -wal present -> defer to wal.S
    cmp x25, #100
    b.hs 356f
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_hdr_small1
    mov x1, #dmg_s_hdr_small1_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, dmg_s_hdr_small2
    mov x1, #dmg_s_hdr_small2_len
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #96
    bl SYM(out_taken)
    b 357f
356: ADDR x9, dmg_s_hdr_magic
    mov x10, #dmg_s_hdr_magic_len
    stp x9, x10, [sp, #96]
357: mov x0, x19
    ldp x1, x2, [sp, #96]
    mov x3, x20
    bl dmg_emit_auto_recovery_open_err
    b .dof_ret
359:

    // Under --no-db: unsafe namespace sidecar refusal runs BEFORE db_len < 100 (conflict.rt:1291)
    tbz x20, #1, 36f
    mov x0, x19
    mov x1, x22
    mov x2, x23
    add x3, sp, #96
    bl dmg_nodb_ns_pre
    cbnz x0, .dof_refuse_db

36: // Short SQLite file (16 <= len < 100): Pending sync-merge state is unknown...
    cmp x25, #100
    b.hs 10f
    cmp x21, #RF_DISP_REFUSE
    b.ne .dof_ret                   // read-only short SQLite needs WAL/SHM stale-index guard first -> defer
    ADDR x9, dmg_s_pend_miss
    mov x10, #dmg_s_pend_miss_len
    stp x9, x10, [sp, #96]
    mov x0, x19
    ldr x1, [sp, #208]
    mov x9, #(REFUSE_KIND_CONFLICT | REFUSE_FAULT)
    orr x1, x1, x9
    add x2, sp, #96
    bl SYM(open_refused)
    b .dof_ret

10: // Under --no-db: namespace_cannot_open_path (-fsqlite-ns-gate/use EACCES, -fsqlite-ns-use > 40B)
    tbz x20, #1, 101f
    mov x0, x19
    mov x1, x22
    mov x2, x23
    add x3, sp, #96
    bl dmg_nodb_ns_post
    cbnz x0, .dof_refuse_db

101: // Stage 1a: SQLite 100-byte header checks
    mov x0, x24
    mov x1, x25
    add x2, sp, #96
    bl dmg_check_header
    cbnz x0, .dof_refuse_db

    // Stage 1b: Rollback journal checks (-journal dir or nonzero truncated magic < 8B)
    mov x0, x22
    mov x1, x23
    add x2, sp, #96
    bl dmg_check_journal
    cmp x0, #1
    b.eq .dof_refuse_db
    tbz x0, #63, 102f
    // Under --no-db, check EACCES on -journal / -wal / -shm before deferring
    tbz x20, #1, .dof_ret
    mov x0, x22
    mov x1, x23
    add x2, sp, #96
    bl dmg_nodb_wal_shm
    cbnz x0, .dof_refuse_db
    b .dof_ret

102: // Under --no-db: check -wal / -shm non-regular or EACCES before dmg_setup_ddb
    tbz x20, #1, 103f
    mov x0, x22
    mov x1, x23
    add x2, sp, #96
    bl dmg_nodb_wal_shm
    cbnz x0, .dof_refuse_db
    b 104f

103: // Cluster A1: incompatible file-format versions (write_ver, read_ver) -> Automatic database recovery refused (conflict.rt:1021, 1429)
    tbnz x20, #1, 104f              // skip under --no-db
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 104f
    ldrb w27, [x24, #18]            // write_ver
    ldrb w28, [x24, #19]            // read_ver (<= 2 since dmg_check_header passed)
    cmp w27, w28
    b.ne 1031f
    cmp w27, #1
    b.eq 104f
    cmp w27, #2
    b.eq 104f
1031:
    cmp x21, #RF_DISP_READONLY
    b.ne 1032f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.eq 104f                       // sync --status is read_only_open -> do not refuse on version mismatch
1032:
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_ver_w
    mov x1, #dmg_s_ver_w_len
    bl SYM(out_bytes)
    mov w0, w27
    bl SYM(out_u64)
    ADDR x0, dmg_s_ver_r
    mov x1, #dmg_s_ver_r_len
    bl SYM(out_bytes)
    mov w0, w28
    bl SYM(out_u64)
    mov x0, x26
    add x1, sp, #96
    bl SYM(out_taken)
    mov x0, x19
    ldp x1, x2, [sp, #96]
    mov x3, x20
    bl dmg_emit_auto_recovery_open_err
    b .dof_ret

104: // Stage 1c: WAL / SHM setup (-wal dir -> refuse; bad/torn WAL or bad SHM -> defer to lane 3)
    mov x0, #DD_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // DMG_DB *ddb
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, x25
    mov x4, x26
    add x5, sp, #96
    bl dmg_setup_ddb
    cmp x0, #1
    b.eq .dof_refuse_db
    tbnz x0, #63, .dof_ret          // defer to lane 3

    // Stage 1d: Walk sqlite_master (page 1, is_schema = 1)
    str x26, [sp, #(152 + DSW_DDB)]
    stp xzr, xzr, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    str xzr, [sp, #(152 + DSW_VEC + DVEC_CAP)]
    add x9, sp, #152
    str x9, [sp, #128]              // ctx_and_err.cb_ctx = &dsw
    stp xzr, xzr, [sp, #136]
    mov x0, x26
    mov x1, #1
    mov x2, #1                      // is_schema
    ADDR x3, dmg_schema_row_cb
    add x4, sp, #128
    bl dmg_walk_table
    cbz x0, 20f
    ldp x9, x10, [sp, #136]
    stp x9, x10, [sp, #96]
    b .dof_refuse_db

20: ldp x27, x28, [sp, #(152 + DSW_VEC + DVEC_PTR)]
201: cbz x28, 202f
    ldp x0, x1, [x27, #DI_NAME]
    mov x2, #-1
    bl SYM(newdb_own_row)
    cbnz x0, 2015f
    ldp x0, x1, [x27, #DI_SQL]
    bl SYM(schema_text_odd)
    cbnz x0, .dof_ret
2015:
    add x27, x27, #DI_SIZE
    sub x28, x28, #1
    b 201b
202: // Stage 1e: Validate sqlite_master items
    mov x0, x26
    ldp x1, x2, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    add x3, sp, #96
    bl dmg_validate_sqlite_master
    cmp x0, #1
    b.eq .dof_refuse_db
    cbnz x0, .dof_ret

    // Stage 1f: Validate sqlite_sequence B-tree (fsqlite loads it during schema reload!)
    ADDR x9, dmg_k_seq
    mov x10, #dmg_k_seq_len
    stp x9, x10, [sp, #184]
    ldp x0, x1, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    ADDR x2, dmg_k_table
    mov x3, #dmg_k_table_len
    add x4, sp, #184
    bl dmg_find_root
    cbz x0, 30f
    str xzr, [sp, #128]
    stp xzr, xzr, [sp, #136]
    mov x1, x0
    mov x0, x26
    mov x2, #0                      // not schema
    mov x3, #0                      // no row callback needed
    add x4, sp, #128
    bl dmg_walk_table
    cbz x0, 30f
    ldp x9, x10, [sp, #136]
    stp x9, x10, [sp, #96]
    b .dof_refuse_db

30: // Stage 1g: metadata & idx_metadata_key pending sync-merge check
    ADDR x9, dmg_k_meta
    mov x10, #dmg_k_meta_len
    stp x9, x10, [sp, #184]
    ldp x0, x1, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    ADDR x2, dmg_k_table
    mov x3, #dmg_k_table_len
    add x4, sp, #184
    bl dmg_find_root
    mov x27, x0                     // mroot
    cbnz x27, 31f
    ldr w9, [x26, #DD_EFF_UVER]
    cmp w9, #19
    b.ne .dof_ret
    ADDR x9, dmg_s_no_meta
    mov x10, #dmg_s_no_meta_len
    stp x9, x10, [sp, #96]
    b .dof_refuse_db

31: // Check if metadata root first byte == 0x00 -> OpenRead failed
    mov x0, x26
    mov x1, x27
    add x2, sp, #200
    add x3, sp, #96
    bl dmg_fetch_page
    cbnz x0, 32f
    ldr x9, [sp, #200]
    ldrb w10, [x9]
    cbnz w10, 32f
    mov x28, x27
    b .dof_openread

32: // Check idx_metadata_key root first byte == 0x00 -> OpenRead failed
    ADDR x9, dmg_k_idx_meta
    mov x10, #dmg_k_idx_meta_len
    stp x9, x10, [sp, #184]
    ldp x0, x1, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    ADDR x2, dmg_k_index
    mov x3, #dmg_k_index_len
    add x4, sp, #184
    bl dmg_find_root
    mov x28, x0                     // ikroot
    cbz x28, 34f
    mov x0, x26
    mov x1, x28
    add x2, sp, #200
    add x3, sp, #96
    bl dmg_fetch_page
    cbnz x0, 34f
    ldr x0, [sp, #200]
    ldrb w10, [x0]
    cbz w10, .dof_openread
    cmp w10, #2
    ccmp w10, #10, #4, ne
    b.ne 34f
    mov x1, x28                     // an index whose head can't be right
    ldr x2, [x26, #DD_USABLE]
    mov x3, #1
    add x4, sp, #96
    bl dmg_validate_btree_header
    tbz x0, #63, 34f
    b .dof_refuse_db

34: // Check pending sync-merge rows in metadata (and if metadata walk fails while idx_metadata_key has a pending key -> refuse)
    mov x0, #DPM_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // DPM *
    str x26, [x25, #DPM_DDB]
    str x25, [sp, #128]
    stp xzr, xzr, [sp, #136]
    mov x0, x26
    mov x1, x27                     // mroot
    mov x2, #0
    ADDR x3, dmg_meta_pend_cb
    add x4, sp, #128
    bl dmg_walk_table
    cbz x0, 35f
    // Reading metadata failed: only wrap as pending-inspection failure if idx_metadata_key actually has a pending key!
    cbz x28, 345f
    mov x0, x26
    mov x1, x28
    bl dmg_idx_has_pending_key
    cbz x0, 345f
    ldp x9, x10, [sp, #136]
    stp x9, x10, [sp, #96]
    b .dof_refuse_db
345: // Cluster A4a: writable open with corrupt metadata table & JSONL -> Automatic database recovery refused (conflict.rt:1158)
    cmp x21, #RF_DISP_REFUSE
    b.ne .dof_ret
    tbnz x20, #1, .dof_ret
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .dof_ret
    mov x0, x19
    ldp x1, x2, [sp, #136]
    mov x3, x20
    bl dmg_emit_auto_recovery_open_err
    b .dof_ret

35: // Metadata read cleanly: check if malformed/legacy pending sync-merge rows exist
    mov x0, x19
    mov x1, x25
    mov x2, x20
    bl dmg_emit_pending_refusal
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .dof_ret
    // Check for persistent triggers outside canonical schema contract (non---no-db only)
    mov x0, x19
    ldp x1, x2, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    mov x3, x20
    mov x4, x21
    bl dmg_check_triggers
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .dof_ret

    // Stage 2 (non---no-db, has_jsonl): freelist validation
    tbnz x20, #1, .dof_ret
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .dof_ret

    // Cluster A2: freelist validation (mutating or read needing auto-import; conflict.rt:1153, 1471)
    cmp x21, #RF_DISP_REFUSE
    b.eq 36f
    tbz x20, #2, 37f                // DMG_NEED_IMPORT
36: mov x0, x26
    ldp x1, x2, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    add x3, sp, #96
    bl dmg_validate_freelist
    cbz x0, 365f
    mov x0, x19
    ldp x1, x2, [sp, #96]
    mov x3, x20
    bl dmg_emit_auto_recovery_open_err
    b .dof_ret

365: // Cluster A4b: idx_metadata_key B-tree check on mutating open (conflict.rt:1162)
    cmp x21, #RF_DISP_REFUSE
    b.ne 37f
    cbz x28, 37f
    mov x0, x26
    mov x1, x28
    add x2, sp, #96
    bl dmg_walk_index_err
    cbz x0, 37f
    mov x0, x19
    ldp x1, x2, [sp, #96]
    mov x3, x20
    bl dmg_emit_auto_recovery_open_err
    b .dof_ret

37: // Cluster A3: runtime schema incompatibility (extra row in sqlite_master + stale witness; conflict.rt:1169, 1475)
    mov x0, x26
    ldp x1, x2, [sp, #(152 + DSW_VEC + DVEC_PTR)]
    mov x3, x25                     // DPM *
    bl dmg_is_runtime_schema_incompatible
    cbz x0, .dof_ret
    mov x0, x19
    ADDR x1, dmg_s_rt_incomp
    mov x2, #dmg_s_rt_incomp_len
    mov x3, x20
    bl dmg_emit_auto_recovery_open_err
    b .dof_ret

.dof_openread:
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_openread
    mov x1, #dmg_s_openread_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    mov x0, x25
    add x1, sp, #96
    bl SYM(out_taken)

.dof_refuse_db:
    ldr x9, [sp, #104]
    cbz x9, .dof_ret                // broken in a way that this port has no words for
    mov x0, x19
    ldr x1, [sp, #208]
    orr x1, x1, #(REFUSE_KIND_DB | REFUSE_FAULT)
    add x2, sp, #96
    bl SYM(open_refused)

.dof_ret:
    mov x0, #NOT_MINE
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret
END(damage_open_failed)

// int64_t damage_btree_page_err(const DB *db, uint32_t pno, uint64_t is_index):
// Called from db.S when a read-only command hits a corrupt B-tree page while walking a table/index
// AFTER db_open succeeded. Emits the exact DATABASE_ERROR via fault_keep(2, out_len_before) without
// emitting sync_merge_pending_unknown or taking locks. Always returns NOT_MINE.
FN(damage_btree_page_err)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR err_out
    mov x19, x0                     // db
    mov w20, w1                     // pno
    mov x21, x2                     // is_index

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .dbpe_ret

    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .dbpe_ret
1:  // Only emit directly for read-only commands (writes may auto-recover or take locks first)
    bl SYM(open_refused_disposition)
    cmp x0, #RF_DISP_READONLY
    b.ne .dbpe_ret

    mov x0, x19
    mov w1, w20
    bl SYM(db_page)
    cbz x0, .dbpe_ret

    // Validate page header
    mov x1, x20
    ldr x2, [x19, #DB_USABLE]
    mov x3, x21
    add x4, sp, #48
    bl dmg_validate_btree_header
    tbz x0, #63, .dbpe_ret          // header was valid -> different error (keep NOT_MINE)

    // Strip leading "Database error: " (16 bytes) and emit error_database via fault_keep
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #48]
    mov x9, #dmg_s_db_pfx_len
    cmp x1, x9
    b.lo .dbpe_ret
    add x0, x0, x9
    sub x1, x1, x9
    bl SYM(error_database)
    cmn x0, #1
    b.eq .dbpe_ret
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)

.dbpe_ret:
    mov x0, #NOT_MINE
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(damage_btree_page_err)

// dmg_check_triggers(x0 = SETUP *, x1 = DMG_ITEM *items, x2 = count, x3 = flags, x4 = disposition) -> 0 emitted, -1 none.
// Emits CONFIG_ERROR "schema application refused: persistent trigger \"<name>\" is outside the canonical schema contract"
// for the first trigger in sqlite_master when not in --no-db mode. Takes HOLD_TWO on mutating commands & sync --status.
.p2align 2
dmg_check_triggers:
    sub sp, sp, #(112 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR msg
    // [sp, #80..87] = saved out_len
    // [sp, #88..95] = flags
    // [sp, #96..103] = disposition
    // [sp, #112..]  = HOLD (H_SIZE)
    mov x19, x0                     // setup
    mov x20, x1                     // items
    mov x21, x2                     // count
    str x3, [sp, #88]               // flags
    str x4, [sp, #96]               // disposition

    // --no-db never applies schema -> never refuses on triggers
    tbnz x3, #1, .dct_none          // DMG_NO_DB

    // Find first item with DI_TYPE == "trigger"
    mov x22, #0
    mov x23, #DI_SIZE
1:  cmp x22, x21
    b.hs .dct_none
    madd x24, x22, x23, x20
    ldp x0, x9, [x24, #DI_TYPE]
    mov x10, #dmg_k_trigger_len
    cmp x9, x10
    b.ne 2f
    ADDR x1, dmg_k_trigger
    mov x2, #dmg_k_trigger_len
    bl SYM(k_equal)
    cbnz x0, 3f
2:  add x22, x22, #1
    b 1b

3:  // Found trigger at x24! Check whether br acquires HOLD_TWO before emitting schema application refused
    ldr x9, [sp, #88]               // flags
    tbnz x9, #0, 5f                 // DMG_LOCKED -> already held
    ldr x10, [sp, #96]              // disposition
    cmp x10, #RF_DISP_REFUSE
    b.eq 4f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.ne 5f
4:  mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #112
    bl SYM(hold_take)
    cbnz x0, .dct_none
    add x0, sp, #112
    bl SYM(hold_drop)

5:  // Format: schema application refused: persistent trigger "<escaped>" is outside the canonical schema contract
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_OUT_LEN]
    str x9, [sp, #80]
    ADDR x0, dmg_s_trig1
    mov x1, #dmg_s_trig1_len
    bl SYM(out_bytes)
    ldp x20, x21, [x24, #DI_NAME]
    mov x22, #0
6:  cmp x22, x21
    b.hs 8f
    ldrb w23, [x20, x22]
    cmp w23, #'"'
    b.eq 7f
    cmp w23, #'\\'
    b.ne 75f
7:  mov w9, #'\\'
    strb w9, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
75: strb w23, [sp, #64]
    add x0, sp, #64
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 6b
8:  ADDR x0, dmg_s_trig2
    mov x1, #dmg_s_trig2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #80]
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl SYM(error_config)
    cmn x0, #1
    b.eq .dct_none
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)
    mov x0, #0
    b .dct_ret
.dct_none:
    mov x0, #NOT_MINE
.dct_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + H_SIZE)
    ret

// uint64_t damage_pages_seen(const DB *db): how many pages the engine takes the database to have. Beside a WAL with a header and no commit
// that is the larger of the file's length and its header's count, as in dmg_setup_ddb
FN(damage_pages_seen)
    ldr x1, [x0, #DB_PAGE_COUNT]
    ldr x9, [x0, #DB_WAL_TABLE]
    cbnz x9, 9f
    ldr x9, [x0, #(DB_WAL + 8)]
    cmp x9, #32
    b.lo 9f
    ldr w9, [x0, #DB_FLAGS]
    tst w9, #DBF_IGNORED_WAL
    b.ne 9f
    ldr x9, [x0, #DB_MAIN]
    ldr w9, [x9, #28]
    rev w9, w9
    cmp x9, x1
    csel x1, x9, x1, hi
9:  mov x0, x1
    ret
END(damage_pages_seen)

// int64_t damage_page_tree_err(const DB *db, uint32_t root, uint64_t is_index):
// Walks the table (is_index==0) or index (is_index==1) B-tree rooted at `root` in an already-opened DB
// for a read-only command, diagnosing corrupt headers, cell pointer bounds/overlaps, cycles, or short reads.
// Emits DATABASE_ERROR directly via error_database + fault_keep (no warning, no locks). Always returns NOT_MINE.
FN(damage_page_tree_err)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov w20, w1
    mov x21, x2
    bl SYM(open_refused_disposition)
    cmp x0, #RF_DISP_READONLY
    b.ne 9f
    mov x0, x19
    mov w1, w20
    mov x2, x21
    bl dmg_page_tree_err_any
9:  mov x0, #NOT_MINE
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(damage_page_tree_err)

// dmg_page_tree_err_any(x0 = const DB *db, x1 = uint32_t root, x2 = uint64_t is_index):
// Walks the B-tree rooted at `root` and emits br's exact DATABASE_ERROR on the first structural fault (any disposition).
.p2align 2
dmg_page_tree_err_any:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR err_out
    // [sp, #112..135] = DVEC stack (u64 pnos)
    // [sp, #136..143] = seen_bitset (8KB)
    // [sp, #144..151] = saved out_len
    // [sp, #152..159] = is_index
    mov x19, x0                     // db
    mov w20, w1                     // root
    str x2, [sp, #152]              // is_index

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .dpte_ret

    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .dpte_ret
1:  // Check if tree_seek recorded a scan-visible successor-page corruption on (db, root)
    ldr x9, [sp, #152]
    cbnz x9, 15f
    mov x0, x19
    mov w1, w20
    add x2, sp, #112                // int64_t rowid
    add x3, sp, #120                // uint64_t succ_pg
    bl SYM(db_get_seek_miss)
    cbz x0, 15f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_smiss1
    mov x1, #dmg_s_smiss1_len
    bl SYM(out_bytes)
    uxtw x0, w20
    bl SYM(out_u64)
    ADDR x0, dmg_s_smiss2
    mov x1, #dmg_s_smiss2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #112]
    bl SYM(out_i64)
    ADDR x0, dmg_s_smiss3
    mov x1, #dmg_s_smiss3_len
    bl SYM(out_bytes)
    ldr x0, [sp, #120]
    bl SYM(out_u64)
    mov x0, x21
    add x1, sp, #96
    bl SYM(out_taken)
    b .dpte_emit
15: cmp w20, #1
    b.eq 16f
    mov x0, x19
    mov w1, w20
    bl SYM(damage_is_zero_page)
    cbz x0, 16f
    mov x0, x19
    mov w1, w20
    bl SYM(damage_openread_err)     // it says so for a command that only reads
    b .dpte_ret
16: ldr w9, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
    cmp w9, w20
    b.ne 17f
    mov x0, x19
    mov w1, w20
    bl SYM(db_page)
    cbz x0, 17f
    ldrb w9, [x0]
    cmp w9, #2
    ccmp w9, #10, #4, ne
    b.ne 17f
    mov x1, x20
    ldr x2, [x19, #DB_USABLE]
    mov x3, #1
    add x4, sp, #96
    bl dmg_validate_btree_header
    tbnz x0, #63, .dpte_ret
17: mov x0, #8192
    bl SYM(arena_alloc)
    str x0, [sp, #136]
    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    add x0, sp, #112
    mov x1, #8
    bl dmg_vec_push
    str x20, [x0]

.dpte_pop:
    ldr x9, [sp, #(112 + DVEC_LEN)]
    cbz x9, .dpte_ret
    sub x9, x9, #1
    str x9, [sp, #(112 + DVEC_LEN)]
    ldr x10, [sp, #(112 + DVEC_PTR)]
    ldr x20, [x10, x9, lsl #3]      // pno

    // Cycle check
    cmp x20, #65536
    b.hs 2f
    ldr x11, [sp, #136]
    lsr x12, x20, #3
    and x13, x20, #7
    mov w14, #1
    lsl w14, w14, w13
    ldrb w15, [x11, x12]
    tst w15, w14
    b.ne .dpte_cycle
    orr w15, w15, w14
    strb w15, [x11, x12]

2:  cbz x20, .dpte_pg0
    mov x0, x19
    mov x1, x20
    bl SYM(db_page)
    cbz x0, .dpte_short
    mov x24, x0                     // page_p

    mov x1, x20
    ldr x2, [x19, #DB_USABLE]
    ldr x3, [sp, #152]              // is_index
    add x4, sp, #96                 // err_out
    bl dmg_validate_btree_header
    tbnz x0, #63, .dpte_emit

    and x21, x0, #0xff              // ptype
    ubfx x22, x0, #16, #16          // cells
    ubfx x23, x0, #32, #16          // hdr_off
    cmp x21, #0x05
    b.eq 3f
    cmp x21, #0x02
    b.ne .dpte_pop

3:  // Interior page: push right_child, then left_child[cells-1..0]
    mov x0, x24
    add x1, x23, #8
    bl dmg_u32_be
    mov x25, x0
    add x0, sp, #112
    mov x1, #8
    bl dmg_vec_push
    str x25, [x0]

    add x26, x23, #12               // ptr_start
    mov x27, x22                    // i = cells
4:  cbz x27, .dpte_pop
    sub x27, x27, #1
    mov x0, x24
    add x1, x26, x27, lsl #1
    bl dmg_u16_be
    mov x1, x0
    ldr x9, [x19, #DB_USABLE]
    add x10, x1, #4
    cmp x10, x9
    b.hi .dpte_cell_past
    mov x0, x24
    bl dmg_u32_be
    mov x25, x0
    add x0, sp, #112
    mov x1, #8
    bl dmg_vec_push
    str x25, [x0]
    b 4b

.dpte_pg0:
    ADDR x9, dmg_s_pg0
    mov x10, #dmg_s_pg0_len
    stp x9, x10, [sp, #96]
    b .dpte_emit

.dpte_cell_past:
    ADDR x9, dmg_s_cell_past
    mov x10, #dmg_s_cell_past_len
    stp x9, x10, [sp, #96]
    b .dpte_emit

.dpte_cycle:
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_cycle
    mov x1, #dmg_s_cycle_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    mov x0, x21
    add x1, sp, #96
    bl SYM(out_taken)
    b .dpte_emit

.dpte_short:
    mov x0, x19
    bl SYM(damage_pages_seen)
    mov x1, x0
    cmp x20, x1
    b.ls 4f
    mov x0, x20
    add x2, sp, #96
    bl dmg_say_snapshot
    b .dpte_emit
4:  ldr x25, [x19, #DB_PAGE_SIZE]
    sub x9, x20, #1
    mul x10, x9, x25
    ldr x11, [x19, #(DB_MAIN + 8)]
    cmp x11, x10
    b.ls 5f
    sub x21, x11, x10
    b 6f
5:  mov x21, #0
6:  ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    cmp x20, #1
    b.ne 7f
    ADDR x0, dmg_s_short1
    mov x1, #dmg_s_short1_len
    bl SYM(out_bytes)
    b 8f
7:  ADDR x0, dmg_s_shortn
    mov x1, #dmg_s_shortn_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, dmg_s_short_got
    mov x1, #dmg_s_short_got_len
    bl SYM(out_bytes)
8:  mov x0, x21
    bl SYM(out_u64)
    ADDR x0, dmg_s_of
    mov x1, #dmg_s_of_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    mov x0, x22
    add x1, sp, #96
    bl SYM(out_taken)

.dpte_emit:
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #96]
    mov x9, #dmg_s_db_pfx_len
    cmp x1, x9
    b.lo .dpte_ret
    add x0, x0, x9
    sub x1, x1, x9
    bl SYM(error_database)
    cmn x0, #1
    b.eq .dpte_ret
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)

.dpte_ret:
    mov x0, #NOT_MINE
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// dmg_find_root_cb(x0 = DB_ROW *row, x1 = {STR type, STR name, u32 root_out} *ctx):
// Generic sqlite_master walk callback to locate any table/index rootpage by (type, name).
.p2align 2
dmg_find_root_cb:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..127] = DB_VAL[4] (96B)
    mov x19, x1
    add x1, sp, #32
    mov x2, #4
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ldp x1, x10, [x19, #0]
    cmp x9, x10
    b.ne 8f
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, 8f
    ldp x0, x9, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ldp x1, x10, [x19, #16]
    cmp x9, x10
    b.ne 8f
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19, #32]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// dmg_find_schema_root(x0 = DB *db, x1 = type_p, x2 = type_n, x3 = name_p, x4 = name_n) -> w0 = rootpage (0 if absent)
.p2align 2
dmg_find_schema_root:
    sub sp, sp, #64
    stp x29, x30, [sp]
    mov x29, sp
    stp x1, x2, [sp, #16]
    stp x3, x4, [sp, #32]
    str wzr, [sp, #48]
    mov w1, #1
    ADDR x2, dmg_find_root_cb
    add x3, sp, #16
    bl SYM(tree_walk)
    ldr w0, [sp, #48]
    ldp x29, x30, [sp]
    add sp, sp, #64
    ret

RODATA
TEXT_LIT dmg_k_occ,         "capacity_occupancy"
TEXT_LIT dmg_k_idx_ev_type, "idx_events_type"
TEXT_LIT dmg_k_idx_ev_iss,  "idx_events_issue"
TEXT_LIT dmg_k_idx_ev_cr,   "idx_events_created_at"
TEXT_LIT dmg_k_idx_ev_act,  "idx_events_actor"
TEXT_LIT dmg_k_idx_iss_upd, "idx_issues_updated_at"
#define DMG_ROOT_EXPHASH_SCHEMA    0xfffe
#define DMG_ROOT_OCC_SCHEMA        0xfffd
#define DMG_ROOT_EV_TYPE_SCHEMA    0xfffc
#define DMG_ROOT_ISS_UPD_SCHEMA    0xfffb
#define DMG_ROOT_DIRTY_AUTO_COND   0xfffa
#define DMG_ROOT_EV_ISS_SCHEMA     0xfff9
#define DMG_ROOT_EV_CR_SCHEMA      0xfff8
#define DMG_ROOT_EV_ACT_SCHEMA     0xfff7
.p2align 1
dmg_imp_roots:
    .hword DB_ROOT_ISSUES, 0
    .hword DB_ROOT_IDX_ISSUES_ID, 1
    .hword DB_ROOT_IDX_ISSUES_STATUS, 1
    .hword DB_ROOT_METADATA, 0
    .hword DB_ROOT_IDX_METADATA_KEY, 1
    .hword DB_ROOT_DIRTY, 0
    .hword DMG_ROOT_EXPHASH_SCHEMA, 0
    .hword DB_ROOT_BLOCKED, 0
    .hword DB_ROOT_EVENTS, 0
    .hword DB_ROOT_DEPS, 0
    .hword DB_ROOT_IDX_DEPS_TARGET, 1
    .hword DB_ROOT_LABELS, 0
    .hword DB_ROOT_IDX_LABELS_AUTO, 1
    .hword DB_ROOT_COMMENTS, 0
    .hword DB_ROOT_IDX_COMMENTS_ISSUE, 1
    .hword 0, 0
.p2align 1
dmg_add_roots:
    .hword DB_ROOT_ISSUES, 0
    .hword DB_ROOT_LABELS, 0
    .hword DB_ROOT_DEPS, 0
    .hword DB_ROOT_COMMENTS, 0
    .hword DB_ROOT_EVENTS, 0
    .hword DB_ROOT_DIRTY, 0
    .hword DMG_ROOT_DIRTY_AUTO_COND, 1
    .hword DMG_ROOT_EXPHASH_SCHEMA, 0
    .hword DB_ROOT_BLOCKED, 0
    .hword DMG_ROOT_OCC_SCHEMA, 0
    .hword 0, 0
.p2align 1
dmg_q_roots:
    .hword DB_ROOT_ISSUES, 0
    .hword DMG_ROOT_ISS_UPD_SCHEMA, 1
    .hword DB_ROOT_EVENTS, 0
    .hword DMG_ROOT_EV_TYPE_SCHEMA, 1
    .hword 0, 0
.p2align 1
dmg_so_roots:
    .hword DB_ROOT_ISSUES, 0
    .hword DMG_ROOT_ISS_UPD_SCHEMA, 1
    .hword DB_ROOT_EVENTS, 0
    .hword DMG_ROOT_EV_TYPE_SCHEMA, 1
    .hword DB_ROOT_DIRTY, 0
    .hword 0, 0
.p2align 1
dmg_rec_add_roots:
    .hword DB_ROOT_IDX_COMMENTS_DATE, 1
    .hword DB_ROOT_IDX_COMMENTS_ISSUE, 1
    .hword DMG_ROOT_DIRTY_AUTO_COND, 1
    .hword DMG_ROOT_EV_ACT_SCHEMA, 1
    .hword DMG_ROOT_EV_CR_SCHEMA, 1
    .hword DMG_ROOT_EV_ISS_SCHEMA, 1
    .hword DMG_ROOT_EV_TYPE_SCHEMA, 1
    .hword DB_ROOT_IDX_ISSUES_ACTIVE, 1
    .hword DB_ROOT_IDX_ISSUES_READY, 1
    .hword DMG_ROOT_ISS_UPD_SCHEMA, 1
    .hword 0, 0
.p2align 1
dmg_rec_def_roots:
    .hword DMG_ROOT_ISS_UPD_SCHEMA, 1
    .hword DMG_ROOT_EV_TYPE_SCHEMA, 1
    .hword 0, 0
.p2align 1
dmg_rec_lab_roots:
    .hword DB_ROOT_LABELS, 0
    .hword DMG_ROOT_ISS_UPD_SCHEMA, 1
    .hword DMG_ROOT_EV_TYPE_SCHEMA, 1
    .hword 0, 0
TEXT

// dmg_scan_root_table(x0 = const DB *db, x1 = const uint16_t *tbl, x2 = uint64_t any_disp) -> NOT_MINE
.p2align 2
dmg_scan_root_table:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // tbl
    mov x21, x2                     // any_disp
1:  ldrh w9, [x20], #2
    ldrh w22, [x20], #2             // is_index
    cbz w9, 9f
    mov w10, #DMG_ROOT_EXPHASH_SCHEMA
    cmp w9, w10
    b.eq 21f
    mov w10, #DMG_ROOT_OCC_SCHEMA
    cmp w9, w10
    b.eq 22f
    mov w10, #DMG_ROOT_EV_TYPE_SCHEMA
    cmp w9, w10
    b.eq 23f
    mov w10, #DMG_ROOT_ISS_UPD_SCHEMA
    cmp w9, w10
    b.eq 24f
    mov w10, #DMG_ROOT_DIRTY_AUTO_COND
    cmp w9, w10
    b.eq 25f
    ldr w1, [x19, x9]
    b 3f
21: mov x0, x19
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    ADDR x3, dmg_k_exphash
    mov x4, #dmg_k_exphash_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
22: mov x0, x19
    ADDR x1, dmg_k_table
    mov x2, #dmg_k_table_len
    ADDR x3, dmg_k_occ
    mov x4, #dmg_k_occ_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
23: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_ev_type
    mov x4, #dmg_k_idx_ev_type_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
24: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_iss_upd
    mov x4, #dmg_k_idx_iss_upd_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
25: bl SYM(setup_no_auto_import)
    cbnz x0, 1b                     // --no-auto-import -> br hits dirty_issues during write -> recovery (leave NOT_MINE)
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 1b
    ldr w1, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
3:  cbz w1, 1b
    mov x0, x19
    mov x2, x22
    cbnz x21, 31f
    bl SYM(damage_page_tree_err)
    b 32f
31: bl dmg_page_tree_err_any
32: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 1b
9:  mov x0, #NOT_MINE
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

FN(damage_import_page_err)
    ADDR x1, dmg_imp_roots
    mov x2, #0
    b dmg_scan_root_table
END(damage_import_page_err)

FN(damage_import_page_err_any)
    ADDR x1, dmg_imp_roots
    mov x2, #1
    b dmg_scan_root_table
END(damage_import_page_err_any)

FN(damage_write_page_err)
    cmp x1, #CMD_COMMENTS_ADD
    b.eq 1f
    cmp x1, #CMD_Q
    b.eq 2f
    mov x0, #NOT_MINE
    ret
1:  ADDR x1, dmg_add_roots
    mov x2, #1
    b dmg_scan_root_table
2:  ADDR x1, dmg_q_roots
    mov x2, #1
    b dmg_scan_root_table
END(damage_write_page_err)

// int64_t damage_is_single_opener_root_bad(const DB *db):
// Returns 1 if any root in dmg_so_roots (issues, idx_issues_updated, events, idx_events_type, dirty_issues)
// fails root_check (matching beads_rattle doctordb.rt::tables_of_write("create") for single-opener recovery), else 0.
FN(damage_is_single_opener_root_bad)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // db
    ADDR x20, dmg_so_roots
1:  ldrh w9, [x20], #2
    ldrh w21, [x20], #2             // is_index
    cbz w9, 8f
    mov w10, #DMG_ROOT_EV_TYPE_SCHEMA
    cmp w9, w10
    b.eq 21f
    mov w10, #DMG_ROOT_ISS_UPD_SCHEMA
    cmp w9, w10
    b.eq 22f
    ldr w1, [x19, x9]
    b 3f
21: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_ev_type
    mov x4, #dmg_k_idx_ev_type_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
22: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_iss_upd
    mov x4, #dmg_k_idx_iss_upd_len
    bl dmg_find_schema_root
    mov w1, w0
3:  cbz w1, 1b
    mov x0, x19
    mov w2, w21
    bl SYM(root_check)
    cbz x0, 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(damage_is_single_opener_root_bad)

// int64_t damage_find_root_err(const DB *db, uint32_t root, uint64_t is_index, STR *cause_body_out):
// Checks B-tree rooted at `root` (without emitting CTX_FAULT); if corrupt, writes the error text WITHOUT
// "Database error: " prefix into *cause_body_out and returns 1, else 0.
FN(damage_find_root_err)
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR full_err
    mov x19, x0                     // db
    mov w20, w1                     // root
    mov x21, x2                     // is_index
    mov x22, x3                     // cause_body_out
    stp xzr, xzr, [x22]
    cbz w20, 8f
    mov x0, x19
    mov w1, w20
    bl SYM(db_page)
    cbz x0, 8f
    mov x1, x20
    ldr x2, [x19, #DB_USABLE]
    mov x3, x21
    add x4, sp, #64
    bl dmg_validate_btree_header
    tbz x0, #63, 8f
    ldp x9, x10, [sp, #64]
    mov x11, #dmg_s_db_pfx_len
    cmp x10, x11
    b.lo 7f
    add x9, x9, x11
    sub x10, x10, x11
7:  stp x9, x10, [x22]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret
END(damage_find_root_err)

// int64_t damage_autoflush_idx_err(const DB *db, STR *err_out):
// Checks idx_dependencies_depends_on and sqlite_autoindex_labels_1 for CMD_COMMENTS_ADD auto-flush.
// If corrupt (0x00 zero page -> OpenRead failed, else B-tree header malformed), writes full
// "Database error: ..." string into *err_out and returns 1, else 0.
FN(damage_autoflush_idx_err)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // err_out
    stp xzr, xzr, [x20]
    ldr w21, [x19, #DB_ROOT_IDX_DEPS_TARGET]
    mov w22, #0                     // phase 0=deps_target, 1=labels_auto
1:  cbz w21, 5f
    mov x0, x19
    mov w1, w21
    bl SYM(damage_is_zero_page)
    cbz x0, 2f
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_openread
    mov x1, #dmg_s_openread_len
    bl SYM(out_bytes)
    uxtw x0, w21
    bl SYM(out_u64)
    mov x0, x22
    mov x1, x20
    bl SYM(out_taken)
    mov x0, #1
    b 9f
2:  mov x0, x19
    mov w1, w21
    bl SYM(db_page)
    cbz x0, 5f
    mov x1, x21
    ldr x2, [x19, #DB_USABLE]
    mov x3, #1                      // is_index
    mov x4, x20
    bl dmg_validate_btree_header
    tbz x0, #63, 5f
    mov x0, #1
    b 9f
5:  cbnz w22, 8f
    mov w22, #1
    ldr w21, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    b 1b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(damage_autoflush_idx_err)

// int64_t damage_find_write_recovery_err(const DB *db, uint64_t cmd_id, STR *cause_body_out):
// Scans multi-opener write-recovery roots for CMD_COMMENTS_ADD, CMD_DEFER, or CMD_LABEL_ADD.
// Returns 1 with *cause_body_out (no "Database error: " prefix) if a recovery root is corrupt, else 0.
FN(damage_find_write_recovery_err)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x21, x2                     // cause_body_out
    stp xzr, xzr, [x21]
    cmp x1, #CMD_COMMENTS_ADD
    b.eq 10f
    cmp x1, #CMD_DEFER
    b.eq 11f
    cmp x1, #CMD_LABEL_ADD
    b.eq 12f
    b 8f
10: ADDR x20, dmg_rec_add_roots
    b 1f
11: ADDR x20, dmg_rec_def_roots
    b 1f
12: ADDR x20, dmg_rec_lab_roots
1:  ldrh w9, [x20], #2
    ldrh w22, [x20], #2             // is_index
    cbz w9, 8f
    mov w10, #DMG_ROOT_EV_TYPE_SCHEMA
    cmp w9, w10
    b.eq 21f
    mov w10, #DMG_ROOT_ISS_UPD_SCHEMA
    cmp w9, w10
    b.eq 22f
    mov w10, #DMG_ROOT_EV_ISS_SCHEMA
    cmp w9, w10
    b.eq 23f
    mov w10, #DMG_ROOT_EV_CR_SCHEMA
    cmp w9, w10
    b.eq 24f
    mov w10, #DMG_ROOT_EV_ACT_SCHEMA
    cmp w9, w10
    b.eq 25f
    mov w10, #DMG_ROOT_DIRTY_AUTO_COND
    cmp w9, w10
    b.eq 26f
    ldr w1, [x19, x9]
    b 3f
21: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_ev_type
    mov x4, #dmg_k_idx_ev_type_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
22: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_iss_upd
    mov x4, #dmg_k_idx_iss_upd_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
23: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_ev_iss
    mov x4, #dmg_k_idx_ev_iss_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
24: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_ev_cr
    mov x4, #dmg_k_idx_ev_cr_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
25: mov x0, x19
    ADDR x1, dmg_k_index
    mov x2, #dmg_k_index_len
    ADDR x3, dmg_k_idx_ev_act
    mov x4, #dmg_k_idx_ev_act_len
    bl dmg_find_schema_root
    mov w1, w0
    b 3f
26: bl SYM(setup_no_auto_import)
    cbnz x0, 265f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 1b
265: ldr w1, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
3:  cbz w1, 1b
    mov x0, x19
    mov x2, x22
    mov x3, x21
    bl SYM(damage_find_root_err)
    cbz x0, 1b
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(damage_find_write_recovery_err)

// int64_t damage_flush_page_err(SETUP *setup, const DB *db):
// Called from cmd_sync.S when sync --flush-only fails sy_check_db_trees with CTX_FAULT==0.
// Diagnoses corrupt DB_ROOT_IDX_ISSUES_ID / DB_ROOT_ISSUES and takes+drops HOLD_TWO|HOLD_JSONL iff CTX_FAULT is set.
#define DFPE_HOLD 48
#define DFPE_FRAME (((DFPE_HOLD + H_SIZE) + 15) & ~15)
FN(damage_flush_page_err)
    sub sp, sp, #DFPE_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // setup
    mov x20, x1                     // db
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_ISSUES_ID]
    mov x2, #1
    bl dmg_page_tree_err_any
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 1f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_ISSUES]
    mov x2, #0
    bl dmg_page_tree_err_any
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, 9f
1:  mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_JSONL)
    add x2, sp, #DFPE_HOLD
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #DFPE_HOLD
    bl SYM(hold_drop)
9:  mov x0, #NOT_MINE
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #DFPE_FRAME
    ret
END(damage_flush_page_err)

// Helper callback for damage_schema_alias_err(mode=2): records first row's (rowid, ncols) if ncols > 2.
.p2align 2
dmg_labels_width_cb:
    sub sp, sp, #(48 + 16 * DV_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // DB_ROW *
    mov x20, x1                     // u64 out[3]: [found, rowid, ncols]
    add x1, sp, #48
    mov x2, #16
    add x3, sp, #32                 // ncols
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #2
    b.ls 8f
    mov x10, #1
    ldr x11, [x19, #DR_ROWID]
    stp x10, x11, [x20]
    str x9, [x20, #16]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + 16 * DV_SIZE)
    ret

// int64_t damage_schema_alias_err(SETUP *setup, const DB *db, uint64_t mode):
// Emits exact DATABASE_ERROR / auto_recovery_refused when DBF_LABELS_ALIAS is set:
//   mode 0: CMD_SHOW auto-import -> bare DATABASE_ERROR "index `<name>` refers to missing ordinary table `<tbl>`"
//   mode 1: CMD_COMMENTS_ADD auto-import (DMG_LOCKED) -> auto_recovery_refused wrapping same index-missing-table error
//   mode 2: CMD_COMMENTS_ADD same -> bare DATABASE_ERROR "table `labels` rowid R stores K payload columns but schema allows at most 2"
FN(damage_schema_alias_err)
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103]  = u64 width_out[3] / STR err_out [80..95]
    // [sp, #112..143] = DSW (32B)
    // [sp, #144..175] = ctx_and_err (32B)
    // [sp, #176..255] = ... (DMG_DB arena-allocated)
    mov x19, x0                     // setup
    mov x20, x1                     // db
    mov x21, x2                     // mode

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f
1:  cmp x21, #2
    b.ne 20f

    // Mode 2: walk DB_ROOT_LABELS and find first row with > 2 payload columns
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_LABELS]
    ADDR x2, dmg_labels_width_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    ldr x9, [sp, #80]
    cbz x9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_pay1
    mov x1, #dmg_s_pay1_len
    bl SYM(out_bytes)
    ldr x0, [sp, #88]               // rowid
    bl SYM(out_i64)
    ADDR x0, dmg_s_pay2
    mov x1, #dmg_s_pay2_len
    bl SYM(out_bytes)
    ldr x0, [sp, #96]               // ncols
    bl SYM(out_u64)
    ADDR x0, dmg_s_pay3
    mov x1, #dmg_s_pay3_len
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #80
    bl SYM(out_taken)
    ldp x0, x1, [sp, #80]
    mov x9, #dmg_s_db_pfx_len
    add x0, x0, x9
    sub x1, x1, x9
    bl SYM(error_database)
    cmn x0, #1
    b.eq 9f
    mov x1, #0
    bl SYM(fault_keep)
    b 9f

20: // Mode 0 / Mode 1: build DMG_DB from DB *db, walk sqlite_master, run check_schema_page_alias!
    mov x0, #DD_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // ddb
    ldp x9, x10, [x20, #DB_MAIN]
    stp x9, x10, [x22, #DD_MAIN]
    ldp x9, x10, [x20, #DB_WAL]
    stp x9, x10, [x22, #DD_WAL]
    ldr x9, [x20, #DB_WAL_TABLE]
    str x9, [x22, #DD_WAL_TAB]
    ldr x9, [x20, #DB_PAGE_COUNT]
    add x10, x9, #1
    str x10, [x22, #DD_WAL_CAP]
    str x9, [x22, #DD_VIS_PAGES]
    ldr x9, [x20, #DB_PAGE_SIZE]
    str x9, [x22, #DD_PAGE_SIZE]
    ldr x9, [x20, #DB_USABLE]
    str x9, [x22, #DD_USABLE]
    mov w9, #1
    str w9, [x22, #DD_ENCODING]

    str x22, [sp, #(112 + DSW_DDB)]
    stp xzr, xzr, [sp, #(112 + DSW_VEC + DVEC_PTR)]
    str xzr, [sp, #(112 + DSW_VEC + DVEC_CAP)]
    add x9, sp, #112
    str x9, [sp, #144]
    stp xzr, xzr, [sp, #152]
    mov x0, x22
    mov x1, #1
    mov x2, #1
    ADDR x3, dmg_schema_row_cb
    add x4, sp, #144
    bl dmg_walk_table
    cbnz x0, 9f

    ldp x23, x24, [sp, #(112 + DSW_VEC + DVEC_PTR)]   // items, nitems
    // Find aliased page ap: first table with DI_ROOT > 1 equal to some item's DI_PAGE
    mov x25, #0                     // ap = 0
    mov x9, #0                      // i
21: cmp x9, x24
    b.hs 9f
    mov x10, #DI_SIZE
    mul x10, x9, x10
    add x11, x23, x10
    ldr x12, [x11, #DI_ROOT]
    cmp x12, #1
    b.ls 219f
    ldp x0, x1, [x11, #DI_TYPE]
    ADDR x2, dmg_k_table
    mov x3, #dmg_k_table_len
    stp x9, x12, [sp, #-16]!
    bl dmg_eq_ci
    ldp x9, x12, [sp], #16
    cbz x0, 219f
    // Check if any item has DI_PAGE == x12
    mov x13, #0
212: cmp x13, x24
    b.hs 219f
    mov x14, #DI_SIZE
    mul x14, x13, x14
    ldr x15, [x23, x14]             // dummy
    add x14, x23, x14
    ldr x15, [x14, #DI_PAGE]
    cmp x15, x12
    b.eq 22f
    add x13, x13, #1
    b 212b
219: add x9, x9, #1
    b 21b

22: mov x25, x12                    // x25 = ap
    // Find first index with DI_PAGE != ap whose DI_TBL matches (ci) any table with DI_PAGE == ap
    mov x26, #0                     // k
23: cmp x26, x24
    b.hs 9f
    mov x10, #DI_SIZE
    mul x10, x26, x10
    add x22, x23, x10               // it = &items[k]
    ldr x9, [x22, #DI_PAGE]
    cmp x9, x25
    b.eq 239f
    ldp x0, x1, [x22, #DI_TYPE]
    ADDR x2, dmg_k_index
    mov x3, #dmg_k_index_len
    bl dmg_eq_ci
    cbz x0, 239f
    // Search for table with DI_PAGE == ap and DI_NAME ==ci it.DI_TBL
    mov x9, #0                      // j
24: cmp x9, x24
    b.hs 239f
    mov x10, #DI_SIZE
    mul x10, x9, x10
    add x11, x23, x10
    ldr x12, [x11, #DI_PAGE]
    cmp x12, x25
    b.ne 249f
    stp x9, x11, [sp, #-16]!
    ldp x0, x1, [x11, #DI_TYPE]
    ADDR x2, dmg_k_table
    mov x3, #dmg_k_table_len
    bl dmg_eq_ci
    ldp x9, x11, [sp], #16
    cbz x0, 249f
    stp x9, x11, [sp, #-16]!
    ldp x0, x1, [x11, #DI_NAME]
    ldp x2, x3, [x22, #DI_TBL]
    bl dmg_eq_ci
    ldp x9, x11, [sp], #16
    cbnz x0, 25f
249: add x9, x9, #1
    b 24b
239: add x26, x26, #1
    b 23b

25: // Found it = x22! Format dmg_s_idx_miss1 + it.name + dmg_s_idx_miss2 + it.tbl + "`"
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_idx_miss1
    mov x1, #dmg_s_idx_miss1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #DI_NAME]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_idx_miss2
    mov x1, #dmg_s_idx_miss2_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #DI_TBL]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_btick
    mov x1, #dmg_s_btick_len
    bl SYM(out_bytes)
    mov x0, x25
    add x1, sp, #80
    bl SYM(out_taken)

    cbnz x21, 26f
    // Mode 0 (CMD_SHOW): bare DATABASE_ERROR
    ldp x0, x1, [sp, #80]
    mov x9, #dmg_s_db_pfx_len
    add x0, x0, x9
    sub x1, x1, x9
    bl SYM(error_database)
    cmn x0, #1
    b.eq 9f
    mov x1, #0
    bl SYM(fault_keep)
    b 9f
26: // Mode 1 (auto-import on write): auto_recovery_refused under DMG_LOCKED
    mov x0, x19
    ldp x1, x2, [sp, #80]
    mov x3, #DMG_LOCKED
    bl dmg_emit_auto_recovery_open_err

9:  mov x0, #NOT_MINE
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret
END(damage_schema_alias_err)

// int64_t damage_add_precheck_err(SETUP *setup):
// Called from cmd_comments.S when ca_resolve_id failed before write_one.
// Runs damage_open_failed first (freelist/schema/header), then checks DBF_LABELS_ALIAS or corrupt write roots;
// acquires+drops HOLD_TWO ONLY when CTX_FAULT was emitted (zero files touched on NOT_MINE).
#define DAPE_HOLD  48
#define DAPE_DB    (DAPE_HOLD + H_SIZE)
#define DAPE_FRAME (((DAPE_DB + DB_SIZE) + 15) & ~15)
FN(damage_add_precheck_err)
    sub sp, sp, #DAPE_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // setup
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ldr x10, [x9, #CTX_FLAGS]
    tbnz x10, #1, 9f                // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 9f
    mov x0, x19
    mov x1, #0
    bl SYM(damage_open_failed)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #DAPE_DB
    bl SYM(db_open)
    cbnz x0, 9f
    ldr w9, [sp, #(DAPE_DB + DB_FLAGS)]
    tbz w9, #5, 2f                  // DBF_LABELS_ALIAS?
    mov x0, x19
    add x1, sp, #DAPE_DB
    mov x2, #2
    bl SYM(damage_schema_alias_err)
    b 3f
2:  add x0, sp, #DAPE_DB
    mov x1, #CMD_COMMENTS_ADD
    bl SYM(damage_write_page_err)
3:  ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, 9f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #DAPE_HOLD
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #DAPE_HOLD
    bl SYM(hold_drop)
9:  mov x0, #NOT_MINE
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #DAPE_FRAME
    ret
END(damage_add_precheck_err)

// int64_t damage_is_phantom_empty(const DB *db, uint32_t root):
// Returns 1 if `root` has a non-zero page-type byte that is not a valid SQLite B-tree page type
// (0x02, 0x05, 0x0a, 0x0d), matching fsqlite-vdbe open_storage_cursor phantom-empty behavior; else 0.
FN(damage_is_phantom_empty)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov w19, w1
    cbz w19, 9f
    bl SYM(db_page)
    cbz x0, 9f
    cmp w19, #1
    mov x9, #100
    csel x9, x9, xzr, eq
    ldrb w10, [x0, x9]
    cbz w10, 9f
    cmp w10, #0x02
    b.eq 9f
    cmp w10, #0x05
    b.eq 9f
    cmp w10, #0x0a
    b.eq 9f
    cmp w10, #0x0d
    b.eq 9f
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(damage_is_phantom_empty)

// int64_t damage_is_zero_page(const DB *db, uint32_t root):
// Returns 1 if `root` is readable and its B-tree page-type byte is 0x00 (causes OpenRead failed); else 0.
FN(damage_is_zero_page)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov w19, w1
    cbz w19, 9f
    bl SYM(db_page)
    cbz x0, 9f
    cmp w19, #1
    mov x9, #100
    csel x9, x9, xzr, eq
    ldrb w10, [x0, x9]
    cmp w10, #0
    cset x0, eq
    b 10f
9:  mov x0, #0
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(damage_is_zero_page)

// int64_t damage_openread_err(const DB *db, uint32_t root):
// Emits DATABASE_ERROR "internal error: OpenRead failed: could not open storage cursor on root page <root>"
// via error_database + fault_keep for read-only commands. Always returns NOT_MINE.
FN(damage_openread_err)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR msg
    mov w19, w1
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f
1:  bl SYM(open_refused_disposition)
    cmp x0, #RF_DISP_READONLY
    b.ne 9f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_openread
    mov x9, #dmg_s_db_pfx_len
    add x0, x0, x9
    mov x1, #dmg_s_openread_len
    sub x1, x1, x9
    bl SYM(out_bytes)
    uxtw x0, w19
    bl SYM(out_u64)
    mov x0, x20
    add x1, sp, #32
    bl SYM(out_taken)
    ldp x0, x1, [sp, #32]
    bl SYM(error_database)
    cmn x0, #1
    b.eq 9f
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(damage_openread_err)

// int64_t damage_seq_full_err(void):
// Emits DATABASE_ERROR "database is full" via error_database + fault_keep. Always returns NOT_MINE.
FN(damage_seq_full_err)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f
1:  ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_dbfull
    mov x1, #dmg_s_dbfull_len
    bl SYM(error_database)
    cmn x0, #1
    b.eq 9f
    mov x1, #0                      // error_put_retry resets CTX_OUT_LEN = 0 before emitting
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(damage_seq_full_err)

// int64_t damage_comment_add_seek_miss_err(SETUP *setup, const uint8_t *id_p, uint64_t id_n, uint32_t root, int64_t rowid, uint64_t succ_pg):
// Emits br's exact wrapped SYNC_CONFLICT for comment add tombstone recovery refusal on table rowid seek miss.
// Returns exit status (6) or NOT_MINE.
FN(damage_comment_add_seek_miss_err)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR canon_dir
    // [sp, #96..111]  = STR canon_db
    // [sp, #112..127] = STR inner
    // [sp, #128..143] = STR wrap
    // [sp, #144..159] = STR msg
    mov x19, x0                     // setup
    mov x20, x1                     // id_p
    mov x21, x2                     // id_n
    mov w22, w3                     // root
    mov x23, x4                     // rowid
    mov x24, x5                     // succ_pg

    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f
1:  mov x0, x19
    add x1, sp, #80
    add x2, sp, #96
    bl dmg_canon_db_path

    ADDR x25, SYM(g_ctx)
    // 1. inner = "Database error: database disk image is malformed: table rowid seek on root <root> missed scan-visible rowid <rowid> on successor page <succ_pg>"
    ldr x26, [x25, #CTX_OUT_LEN]
    ADDR x0, dmg_s_smiss1
    mov x1, #dmg_s_smiss1_len
    bl SYM(out_bytes)
    uxtw x0, w22
    bl SYM(out_u64)
    ADDR x0, dmg_s_smiss2
    mov x1, #dmg_s_smiss2_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_i64)
    ADDR x0, dmg_s_smiss3
    mov x1, #dmg_s_smiss3_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    mov x0, x26
    add x1, sp, #112
    bl SYM(out_taken)

    // 2. wrap = "automatic database recovery failed after comment add write for issue '<id>'; original write error: <inner>"
    ldr x26, [x25, #CTX_OUT_LEN]
    ADDR x0, dmg_s_car1
    mov x1, #dmg_s_car1_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    ADDR x0, dmg_s_car2
    mov x1, #dmg_s_car2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #128
    bl SYM(out_taken)

    // 3. msg = dmg_s_art1 + inner + dmg_s_art2 + canon_db + dmg_s_ar3 + canon_rec + dmg_s_ar4
    ldr x26, [x25, #CTX_OUT_LEN]
    ADDR x0, dmg_s_art1
    mov x1, #dmg_s_art1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_art2
    mov x1, #dmg_s_art2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ar3
    mov x1, #dmg_s_ar3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    cbz x1, 2f
    bl SYM(out_bytes)
    ADDR x0, dmg_s_rec_dir
    mov x1, #dmg_s_rec_dir_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, dmg_s_rec_rel
    mov x1, #dmg_s_rec_rel_len
    bl SYM(out_bytes)
3:  ADDR x0, dmg_s_ar4
    mov x1, #dmg_s_ar4_len
    bl SYM(out_bytes)
    mov x0, x26
    add x1, sp, #144
    bl SYM(out_taken)

    ldp x0, x1, [sp, #128]          // wrap
    ldp x2, x3, [sp, #144]          // msg
    bl SYM(error_sync_conflict_wrapped)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(damage_comment_add_seek_miss_err)

// int64_t damage_unkept(const SETUP *setup, const STR *what): `br` won't make the database anew, as it can't read all that would have to come along. what: a line for each of these, with
// "\n- " in front. The status of that error, or NOT_MINE
//   x19 STR *what  x20 where the text begins  [sp, #32] the folder, [sp, #48] the database, [sp, #64] the text
FN(damage_unkept)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    str x0, [sp, #64]
    ADDR x0, dmg_env_rust_log       // it logs each of them, too
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  ldr x0, [sp, #64]
    add x1, sp, #32
    add x2, sp, #48
    bl dmg_canon_db_path
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_s_keep1
    mov x1, #dmg_s_keep1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_keep2
    mov x1, #dmg_s_keep2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ar3
    mov x1, #dmg_s_ar3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #32]
    cbz x1, 2f
    bl SYM(out_bytes)
    ADDR x0, dmg_s_rec_dir
    mov x1, #dmg_s_rec_dir_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, dmg_s_rec_rel
    mov x1, #dmg_s_rec_rel_len
    bl SYM(out_bytes)
3:  ADDR x0, dmg_s_ar4
    mov x1, #dmg_s_ar4_len
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl SYM(error_sync_conflict)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(damage_unkept)

// ---- One table or index whose first page is no page of a tree (g_hurt), and a command that writes ----
//
// A write leaves an index alone that it has nothing to say to: `br` doesn't notice then. It comes to one that has to change, and its engine ends the
// write; `create`, `update` and `close` make the database anew of issues.jsonl then and write once more. A command that is given ids has all the
// tables loaded before it looks for them, and one that is hurt ends it there.
#define HUF_IDS    1               // given ids: a hurt table is an error at once
#define HUF_STALE  8               // asks first by its index whether something is unsaved (and not so with --no-auto-import or --allow-stale)
#define HUF_ANEW   4               // an index that has to change: the database is made anew, and the command runs once more
#define HUF_NEW    2               // and so with a table
#define HUF_PLAIN  16              // an index that has to change: the engine's error
#define HUF_ANY    32              // writes no database
#define HUF_FAILS  64              // an index that has to change: `br` begins to make the database anew, and can't, since it has it open twice

RODATA
.p2align 1
dmg_hurt_cmds:
    .hword CMD_CLOSE,         HUF_IDS | HUF_STALE | HUF_ANEW
    .hword CMD_UPDATE,        HUF_IDS | HUF_STALE | HUF_ANEW
    .hword CMD_CREATE,        HUF_NEW | HUF_ANEW
    .hword CMD_Q,             HUF_PLAIN
    .hword CMD_COMMENTS_ADD,  HUF_IDS | HUF_STALE | HUF_FAILS
    .hword CMD_LABEL_ADD,     HUF_IDS | HUF_STALE | HUF_FAILS
    .hword CMD_LABEL_REMOVE,  HUF_IDS | HUF_STALE
    .hword CMD_DEP_ADD,       HUF_IDS | HUF_STALE
    .hword CMD_DEP_REMOVE,    HUF_IDS | HUF_STALE
    .hword CMD_REOPEN,        HUF_IDS | HUF_STALE
    .hword CMD_DEFER,         HUF_IDS | HUF_STALE | HUF_FAILS
    .hword CMD_UNDEFER,       HUF_IDS | HUF_STALE
    .hword CMD_DELETE,        HUF_IDS
    .hword CMD_CONFIG_SET,    HUF_ANY
    .hword 0, 0
TEXT_LIT dmg_h_config,       "config"
TEXT_LIT dmg_h_metadata,     "metadata"
TEXT_LIT dmg_h_sequence,     "sqlite_sequence"
TEXT_LIT dmg_h_iss_auto,     "sqlite_autoindex_issues_1"
TEXT_LIT dmg_h_updated,      "idx_issues_updated_at"
TEXT_LIT dmg_h_meta_key,     "idx_metadata_key"
TEXT_LIT dmg_h_dirty_auto,   "sqlite_autoindex_dirty_issues_1"
TEXT_LIT dmg_h_blocked_at,   "idx_blocked_cache_blocked_at"
TEXT_LIT dmg_h_occ_auto,     "sqlite_autoindex_capacity_occupancy_1"
TEXT_LIT dmg_h_index,        "index"
TEXT_LIT dmg_h_events,       "events"
TEXT_LIT dmg_h_capacity,     "capacity"
TEXT_LIT dmg_h_close,        "close_metadata"
TEXT_LIT dmg_h_gate,         "gate_result"
TEXT_LIT dmg_h_child,        "child_counters"
TEXT_LIT dmg_h_blocked,      "blocked"
TEXT_LIT dmg_h_occupancy,    "capacity_occupancy"
TEXT_LIT dmg_h_dirty_table,  "dirty_issues"
TEXT_LIT dmg_h_issues,       "issues"
TEXT_LIT dmg_h_comments,     "comments"
TEXT_LIT dmg_h_labels,       "labels"
TEXT_LIT dmg_h_deps,         "dependencies"
TEXT_LIT dmg_h_hashes,       "export_hashes"
TEXT_LIT dmg_h_dirty_at,     "idx_dirty_issues_marked_at"
TEXT_LIT dmg_h_dep_on,       "idx_dependencies_depends_on"
TEXT_LIT dmg_h_lab_auto,     "sqlite_autoindex_labels_1"
TEXT_LIT dmg_h_hash_auto,    "sqlite_autoindex_export_hashes_1"
TEXT_LIT dmg_h_failed,       "automatic database recovery failed after "
TEXT_LIT dmg_h_write,        " write; original write error: "
TEXT_LIT dmg_h_dirty,        "Automatic database recovery refused because unflushed-state preservation could not be established:\n- the dirty-issue markers could not be read before the rebuild ("
TEXT

.macro HURT_IS sym
    ADDR x0, \sym
    mov x1, #\sym\()_len
    bl dmg_hurt_is
.endm

.macro HURT_HAS sym
    ADDR x0, \sym
    mov x1, #\sym\()_len
    bl dmg_hurt_has
.endm

// dmg_hurt_has(x0 = text, x1 = length) -> 1 if the hurt tree's name has it in it, else 0
.p2align 2
dmg_hurt_has:
    ADDR x9, SYM(g_hurt)
    ldp x10, x11, [x9, #HU_NAME]
1:  cmp x11, x1
    b.lo 8f
    mov x12, #0
2:  cmp x12, x1
    b.hs 7f
    ldrb w13, [x10, x12]
    ldrb w14, [x0, x12]
    add x12, x12, #1
    cmp w13, w14
    b.eq 2b
    add x10, x10, #1
    sub x11, x11, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// dmg_hurt_is(x0 = text, x1 = length) -> 1 if the hurt tree has this name, else 0
.p2align 2
dmg_hurt_is:
    ADDR x9, SYM(g_hurt)
    ldp x10, x11, [x9, #HU_NAME]
    cmp x1, x11
    b.ne 8f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x2, x1
    mov x1, x10
    bl SYM(k_equal)
    ldp x29, x30, [sp], #16
    ret
8:  mov x0, #0
    ret

// dmg_hurt_flags() -> HUF_* of the command, or 0
.p2align 2
dmg_hurt_flags:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x9, dmg_hurt_cmds
1:  ldrh w10, [x9], #2
    ldrh w11, [x9], #2
    cbz w10, 8f
    cmp x10, x0
    b.ne 1b
    tst w11, #HUF_FAILS
    b.eq 2f
    str x11, [sp, #16]
    bl SYM(opens_twice)
    ldr x11, [sp, #16]
    cbnz x0, 2f
    orr w11, w11, #HUF_ANEW         // open only once, it can be made anew
2:  uxtw x0, w11
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// dmg_hurt_says(x0 = const DB *, x1 = STR *out) -> 1 and the engine's words for the hurt page, with "Database error: ", or 0
.p2align 2
dmg_hurt_says:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_hurt)
    ldr x1, [x9, #HU_PAGE]
    bl SYM(db_page)
    cbz x0, 9f
    ADDR x9, SYM(g_hurt)
    ldp x1, x3, [x9, #HU_PAGE]      // and whether it is an index
    ldr x2, [x19, #DB_USABLE]
    mov x4, x20
    bl dmg_validate_btree_header
    lsr x0, x0, #63
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dmg_hurt_error(): that as br's error, given out when the command ends with NOT_MINE
.p2align 2
dmg_hurt_error:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_DB]
    add x1, sp, #16
    bl dmg_hurt_says
    cbz x0, 9f
    ldp x0, x1, [sp, #16]
    mov x9, #dmg_s_db_pfx_len
    add x0, x0, x9
    sub x1, x1, x9
    bl SYM(error_database)
    cmn x0, #1
    b.eq 9f
    mov x1, #0
    bl SYM(fault_keep)
9:  ldp x29, x30, [sp], #32
    ret

// uint64_t hurt_not_here(const SETUP *setup or 0) -> 1 if this is the line's own tracker and an id leads to another one: `br` loads the other's tables then, and not these
.p2align 2
FN(hurt_not_here)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    cbz x0, 8f
    bl SYM(part_is_abroad)
    cbnz x0, 8f
    mov x0, x19
    bl SYM(routes_elsewhere)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_not_here)

// uint64_t hurt_any(const SETUP *setup): 1 if a tree of its database is hurt, or that can't be told, else 0. It says nothing
FN(hurt_any)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl dmg_hurt_look
    cbz x0, 8f
    mov x1, #TREES_NOTE
    bl SYM(trees_check)
    cbnz x0, 8f
    ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_COUNT]
    cbnz x10, 8f
    mov x0, #0
    b 9f
8:  ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_COUNT]
    mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_any)

// uint64_t hurt_config_ends(const DB *db): 1 if table config begins with a page of zeros, or with one of an index. `br` ends with an error where it reads that one;
// beside other damage it makes the database anew. Else 0
FN(hurt_config_ends)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr w1, [x0, #DB_ROOT_CONFIG]
    cbz w1, 8f
    bl SYM(db_page)
    cbz x0, 8f
    ldrb w9, [x0]
    cbz w9, 7f
    cmp w9, #2
    b.eq 7f
    cmp w9, #10
    b.eq 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(hurt_config_ends)

// dmg_word_is_id(x0 = DB *) -> 1 if the line's first word is the whole id of an issue, in small letters or capital ones, 0 if not, or NOT_MINE
//   x19 DB  x20 the word  x21 its length  x22 CTX_FLAGS
.p2align 2
dmg_word_is_id:
    stp x29, x30, [sp, #-(64 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR the word in small letters  [sp, #64]: LINE
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FLAGS]
    bl SYM(line_cmd_id)
    add x1, sp, #64
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    ldr w9, [sp, #(64 + L_NWORDS)]
    cbz w9, 8f
    ldr x9, [sp, #(64 + L_WORDS)]
    ldr x20, [x9]
    mov x0, x20
    bl SYM(c_length)
    mov x21, x0
    cbz x21, 8f
    bl SYM(arena_alloc)
    stp x0, x21, [sp, #48]
    mov x9, #0
1:  ldrb w10, [x20, x9]
    tbnz w10, #7, 8f
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 2f
    add w10, w10, #32
2:  strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x21
    b.lo 1b
    mov x0, x19
    add x1, sp, #48
    bl SYM(issue_row_of)
    cmp x0, #1                      // two of them: not known
    b.ls 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + L_SIZE)
    ret

// int64_t hurt_decide(SETUP *setup, DB *db): under the locks, behind trees_check(db, TREES_NOTE): 0 if the command goes on, or NOT_MINE, perhaps with br's error
//   x19 g_hurt  x20 HUF_*  x21 DB
FN(hurt_decide)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x1
    ADDR x19, SYM(g_hurt)
    str x0, [x19, #HU_SETUP]
    ldr x9, [x19, #HU_COUNT]
    cbz x9, 8f
    cmp x9, #1
    b.ne 9f
    ldr x0, [x19, #HU_SETUP]
    bl SYM(hurt_not_here)
    cbnz x0, 9f
    bl dmg_hurt_flags
    mov x20, x0
    tst x20, #HUF_ANY
    b.ne 8f
    cbz x20, 9f
    ldr x9, [x19, #HU_INDEX]
    cbnz x9, 5f
    HURT_IS dmg_h_config
    cbnz x0, 9f
    HURT_IS dmg_h_metadata
    cbnz x0, 9f
    HURT_IS dmg_h_sequence
    cbnz x0, 9f
    tst x20, #HUF_NEW
    b.eq 3f
    bl dmg_hurt_ask
    b 9f
3:  tst x20, #HUF_PLAIN
    b.eq 33f
    HURT_IS dmg_h_occupancy         // these it writes, and the engine loads the others only for the export
    cbnz x0, 4f
    HURT_IS dmg_h_dirty_table
    cbnz x0, 4f
    HURT_IS dmg_h_events
    cbnz x0, 4f
    HURT_IS dmg_h_issues
    cbnz x0, 9f
    b 8f
33: tst x20, #HUF_IDS
    b.eq 9f
    ldr x0, [x19, #HU_SETUP]        // its settings come first
    bl SYM(config_refused)
    cbnz x0, 9f
4:  bl dmg_hurt_error
    b 9f
5:  HURT_IS dmg_h_updated           // a change of an issue is one of its time, whatever a clock says
    cbz x0, 51f
    mov x9, #1
    str x9, [x19, #HU_PARTIAL]
51: bl SYM(line_cmd_id)             // where `br` reads through the hurt index, and finds nothing there
    cmp x0, #CMD_CLOSE
    b.eq 52f
    cmp x0, #CMD_DELETE
    b.eq 53f
    cmp x0, #CMD_UPDATE
    b.ne 56f
    HURT_IS dmg_h_status
    cbz x0, 56f
    mov w0, #OPT_CLAIM
    bl SYM(line_global)
    cbnz x0, 9f
    b 56f
52: HURT_IS dmg_h_dep_type
    b 54f
53: HURT_IS dmg_h_dep_on
    cbnz x0, 55f
    HURT_IS dmg_h_dep_auto
54: cbz x0, 56f
55: mov x0, x21
    ldr w1, [x21, #DB_ROOT_DEPS]
    ADDR x2, dmg_any_row
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 9f
56: HURT_IS dmg_h_iss_auto
    cbz x0, 57f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD       // it writes all but the issue's own row, which it doesn't find
    b.ne 9f
    mov x0, x21
    bl dmg_word_is_id
    tbnz x0, #63, 9f
    cbz x0, 4b                      // else `br` looks for it in that index
57:
    HURT_IS dmg_h_meta_key
    cbnz x0, 9f
    tst x20, #HUF_STALE
    b.eq 8f
    HURT_IS dmg_h_dirty_auto
    cbz x0, 8f
    bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 4b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldr x21, [sp, #32]
    ldp x29, x30, [sp], #48
    ret
END(hurt_decide)

// dmg_hurt_ask() -> 1, and heal_startup makes the database anew when the command runs once more; or 0 if it has done so already, or can't
.p2align 2
dmg_hurt_ask:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_hurt_anew)
    ldr x9, [x9]
    cmp x9, #4
    b.eq 8f
    bl SYM(part_is_abroad)          // heal_startup takes the first tracker that the command opens, and that is the line's own
    cbnz x0, 8f
    HURT_HAS dmg_h_events           // `br` asks none of these what is deleted or unsaved
    cbnz x0, 1f
    HURT_HAS dmg_h_capacity
    cbnz x0, 1f
    HURT_HAS dmg_h_close
    cbnz x0, 1f
    HURT_HAS dmg_h_gate
    cbnz x0, 1f
    HURT_HAS dmg_h_child
    cbnz x0, 1f
    HURT_HAS dmg_h_blocked
    cbnz x0, 1f
    HURT_HAS dmg_h_hashes
1:  cmp x0, #0
    mov x9, #1
    mov x10, #3
    csel x9, x9, x10, ne
    ADDR x0, SYM(g_hurt_anew)
    str x9, [x0]
    mov x1, #8
    bl SYM(run_keep)
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// dmg_hurt_look(x0 = SETUP *) -> DB *, just opened, or 0
.p2align 2
dmg_hurt_look:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, x0
    ldr x0, [x19, #SU_DB]
    bl SYM(db_open)
    cmp x0, #0
    csel x0, x20, xzr, eq
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t hurt_seen(SETUP *setup): under the locks: what write_ready says of the trees. 1 if the database has to be made anew, else 0
FN(hurt_seen)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl dmg_hurt_look
    cbz x0, 9f
    mov x20, x0
    ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_READ]
    mov x1, x19
    bl SYM(store_ready)
    cbz x0, 1f
    ldr w9, [x20, #DB_ROOT_DIRTY]   // it asks this table whether something is unsaved
    ADDR x10, SYM(g_hurt)
    ldr x10, [x10, #HU_READ]
    cmp x9, x10
    b.ne 8f
1:  mov x0, x19
    mov x1, x20
    bl SYM(write_ready)
8:  ADDR x9, SYM(g_hurt_anew)
    ldr x9, [x9]
    and x0, x9, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_seen)

// int64_t hurt_index_rows(const DB *db, uint32_t root, const uint8_t *key, uint64_t n, db_row_cb cb, void *ctx): index_seek for an index whose first
// page is hurt. For a command that writes, `br` has the tables in memory and finds an issue's labels, links and comments without their index: here
// each row of the table is asked. NOT_MINE for another index or command
//   x19 DB
FN(hurt_index_rows)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] the key  [sp, #48] cb, ctx  [sp, #64] the column  [sp, #72] 1 if the label is in it, too  [sp, #80] the label before
    mov x19, x0
    stp x2, x3, [sp, #32]
    stp x4, x5, [sp, #48]
    stp xzr, xzr, [sp, #80]
    bl SYM(hurt_index_table)
    cbz x0, 8f
    uxtw x1, w0
    ubfx x9, x0, #32, #1
    ubfx x10, x0, #33, #1
    stp x9, x10, [sp, #64]
    mov x0, x19
    ADDR x2, dmg_hurt_row
    add x3, sp, #32
    bl SYM(tree_walk)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(hurt_index_rows)

// uint64_t hurt_index_table(const DB *db, uint32_t root): the first page of the table whose rows stand in for this index beside a command that writes, with bit
// 32 for its second column, and bit 33 if the index has the label, too. Or 0
//   x19 DB  x20 the index
FN(hurt_index_table)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    uxtw x20, w1
    bl dmg_hurt_flags
    cbz x0, 8f
    tst x0, #HUF_ANY
    b.ne 8f
    ldr w0, [x19, #DB_ROOT_LABELS]
    ldr w9, [x19, #DB_ROOT_IDX_LABELS_ISSUE]
    cmp w9, w20
    b.eq 9f
    ldr w9, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    cmp w9, w20
    b.ne 1f
    orr x0, x0, #0x200000000
    b 9f
1:  ldr w0, [x19, #DB_ROOT_DEPS]
    ldr w9, [x19, #DB_ROOT_IDX_DEPS_ISSUE]
    cmp w9, w20
    b.eq 9f
    ldr w0, [x19, #DB_ROOT_COMMENTS]
    ldr w9, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    cmp w9, w20
    b.ne 8f
    orr x0, x0, #0x100000000
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_index_table)

// dmg_hurt_row(x0 = const DB_ROW *, x1 = {STR key, cb, ctx, column, is_label, STR before}): gives the cb the entry that the index would have for this
// row. The labels have to come in their order
//   x19 the row  x20 the second argument
.p2align 2
dmg_hurt_row:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = DB_VAL[3]  [sp, #112] = DB_ROW
    mov x19, x0
    mov x20, x1
    ldr x1, [x20, #32]
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x2, [sp, #(32 + DV_PTR)]
    ldp x1, x3, [x20]
    cmp x2, x3
    b.ne 8f
    bl SYM(k_equal)
    cbz x0, 8f
    mov x9, #DB_VAL_INT
    ldr x10, [x19, #DR_ROWID]
    stp x9, x10, [sp, #(32 + DV_SIZE)]
    str xzr, [sp, #(32 + DV_SIZE + 16)]
    ldr x9, [x20, #40]
    cbz x9, 5f
    ldp x9, x10, [sp, #(32 + DV_SIZE)]
    stp x9, x10, [sp, #(32 + 2 * DV_SIZE)]
    str xzr, [sp, #(32 + 2 * DV_SIZE + 16)]
    mov x0, x19
    mov x1, #1
    add x2, sp, #(32 + DV_SIZE)
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [x20, #48]
    cbz x9, 4f
    add x0, x20, #48
    add x1, sp, #(32 + DV_SIZE + DV_PTR)
    bl SYM(k_compare)
    cmp x0, #0
    b.ge 9f
4:  ldp x9, x10, [sp, #(32 + DV_SIZE + DV_PTR)]
    stp x9, x10, [x20, #48]
    mov x1, #3
    b 6f
5:  mov x1, #2
6:  add x0, sp, #32
    add x2, sp, #112
    bl SYM(record_make)
    str xzr, [sp, #(112 + DR_ROWID)]
    ldp x9, x1, [x20, #16]
    add x0, sp, #112
    blr x9
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- A hurt page and a command that only reads: `br` comes to it, or it doesn't, and which it is depends on the command, and for some trees on the rows

#define HT_CONFIG   0x1
#define HT_DEPS     0x2
#define HT_DEP_ON   0x4
#define HT_DEP_OF   0x8
#define HT_ISSUES   0x10
#define HT_LABELS   0x20
#define HT_COMMENTS 0x40
#define HT_A_ISSUES 0x80
#define HT_A_LABELS 0x100
#define HT_A_DEPS   0x200
#define HT_A_DIRTY  0x400
#define HT_BLOCKED  0x800
#define HT_META     0x1000
#define HT_META_KEY 0x2000
#define HT_EVENTS   0x4000
#define HT_DIRTY    0x8000
#define HT_DIRTY_AT 0x10000
#define HT_STATUS   0x20000
#define HT_DEP_TYPE 0x40000
#define HT_DEP_ONT  0x80000
#define HT_A_HASHES 0x100000
#define HT_A_GATES  0x200000
#define HT_OTHER    0x400000            // another table
#define HT_EV_ISSUE 0x800000
#define HT_SEQUENCE 0x1000000
#define HT_ASSIGNEE 0x2000000
#define HT_COM_OF   0x4000000
#define HT_A_EXEMPT 0x8000000
#define HT_LOADS    (HT_DEPS | HT_ISSUES | HT_LABELS | HT_COMMENTS | HT_BLOCKED | HT_EVENTS | HT_DIRTY | HT_OTHER | HT_A_DIRTY) // that a look for an id loads
#define HT_KEYS     (HT_META | HT_META_KEY)
#define HT_L        (HT_LABELS | HT_A_LABELS)
#define HT_PAIR     (HT_DEP_ON | HT_DEP_OF)

#define HRW_ID      1                   // with a word behind the command
#define HRW_BARE    2                   // without one
#define HRW_CALM    4                   // with --no-activity
#define HRW_APART   8                   // with both --no-auto-import and --no-auto-flush
#define HRW_REC     16                  // with --reconcile
#define HRW_JSON    32                  // and a program reads the answer
#define HRW_FULL    64                  // `list`: LW_FULL
#define HRW_NAMES   128                 // `list`: LW_NAMES
#define HRW_PART    256                 // `list`: LW_PART
#define HRW_ANY     512                 // `list`: LW_ANY

#define HRR_CMD     0                   // u16
#define HRR_WHEN    2                   // u16: HRW_*
#define HRR_REFUSE  4                   // u32, HT_*: `br` ends with the engine's error
#define HRR_SOME    8                   // u32: and with these, if there is an issue
#define HRR_SIX     12                  // u32: it opens the database to write, and refuses to make it anew
#define HRR_UNSURE  16                  // u32: that depends on more
#define HRR_SPARE   20                  // u32: it never comes to them
#define HRR_PLAIN   24                  // u32: nor to these without an option that names labels
#define HRR_LINKED  28                  // u32: only if an issue has a link
#define HRR_FOUND   32                  // u32: only if there is an issue with this id
#define HRR_OPTIONS 36                  // u32: it depends on more, with other options than --json, --all and --no-activity
#define HRR_HITS    40                  // u32: only for an issue that it found and shows as JSON (hurt_found)
#define HRR_LONELY  44                  // u32: it depends on more, if an issue has a link
#define HRR_SIZE    48

RODATA
.p2align 2
.macro HURT_READS cmd, when, refuse, some, six, unsure, spare, plain, linked=0, found=0, options=0, hits=0, lonely=0
    .hword \cmd, \when
    .word \refuse, \some, \six, \unsure, \spare, \plain, \linked, \found, \options, \hits, \lonely
.endm
dmg_reads:
    HURT_READS CMD_LIST,         HRW_APART, 0, 0, 0, (HT_DEPS | HT_A_LABELS | HT_KEYS), 0, 0
    HURT_READS CMD_LIST,         (HRW_JSON | HRW_PART), 0, 0, 0, (HT_DEPS | HT_L), HT_ASSIGNEE, 0
    HURT_READS CMD_LIST,         (HRW_JSON | HRW_ANY), 0, 0, 0, HT_L, HT_ASSIGNEE, 0, 0, 0, 0, HT_DEPS
    HURT_READS CMD_LIST,         (HRW_JSON | HRW_FULL), 0, 0, 0, 0, HT_ASSIGNEE, 0
    HURT_READS CMD_LIST,         (HRW_JSON | HRW_NAMES), 0, 0, 0, 0, HT_ASSIGNEE, 0, 0, 0, 0, HT_DEPS
    HURT_READS CMD_LIST,         HRW_JSON, 0, 0, 0, 0, HT_ASSIGNEE, 0, 0, 0, 0, (HT_DEPS | HT_L)
    HURT_READS CMD_LIST,         HRW_ANY,  0, 0, 0, HT_L, (HT_DEPS | HT_ASSIGNEE), 0
    HURT_READS CMD_LIST,         HRW_PART, 0, 0, 0, HT_L, (HT_DEPS | HT_ASSIGNEE), 0
    HURT_READS CMD_LIST,         HRW_NAMES, 0, 0, 0, 0, (HT_DEPS | HT_ASSIGNEE), 0
    HURT_READS CMD_LIST,         0,        0, 0, 0, 0, (HT_DEPS | HT_ASSIGNEE | HT_L), 0
    HURT_READS CMD_SHOW,         0,        (HT_CONFIG | HT_PAIR | HT_A_ISSUES), 0, 0, HT_DEP_ONT, 0, 0, 0, (HT_DEPS | HT_ISSUES), 0, 0, HT_A_DEPS
    HURT_READS CMD_READY,        0,        HT_PAIR, 0, 0, 0, HT_BLOCKED, 0, HT_DEPS, 0, (HT_CONFIG | HT_A_ISSUES)
    HURT_READS CMD_STATS,        (HRW_CALM | HRW_JSON), 0, HT_PAIR, 0, 0, HT_BLOCKED, HT_L, HT_DEPS
    HURT_READS CMD_STATS,        HRW_CALM, HT_CONFIG, HT_PAIR, 0, 0, HT_BLOCKED, HT_L, HT_DEPS
    HURT_READS CMD_STATUS,       (HRW_CALM | HRW_JSON), 0, HT_PAIR, 0, 0, HT_BLOCKED, HT_L, HT_DEPS
    HURT_READS CMD_STATUS,       HRW_CALM, HT_CONFIG, HT_PAIR, 0, 0, HT_BLOCKED, HT_L, HT_DEPS
    HURT_READS CMD_STATS,        0,        0, HT_PAIR, HT_KEYS, 0, HT_BLOCKED, HT_L, HT_DEPS
    HURT_READS CMD_STATUS,       0,        0, HT_PAIR, HT_KEYS, 0, HT_BLOCKED, HT_L, HT_DEPS
    HURT_READS CMD_BLOCKED,      0,        HT_DEP_ON, 0, 0, HT_DEP_OF, HT_BLOCKED, HT_L, HT_DEPS, 0, HT_A_ISSUES
    HURT_READS CMD_SCHEDULER,    0,        0, 0, 0, (HT_DEPS | HT_PAIR | HT_L | HT_A_GATES | HT_A_ISSUES), HT_BLOCKED, 0
    HURT_READS CMD_COORDINATION_STATUS, 0, 0, 0, 0, (HT_DEPS | HT_COMMENTS | HT_COM_OF | HT_L | HT_A_DIRTY | HT_A_HASHES | HT_A_GATES | HT_A_ISSUES), HT_BLOCKED, 0
    HURT_READS CMD_COUNT,        0,        0, 0, 0, 0, HT_DEPS, HT_L
    HURT_READS CMD_STALE,        0,        0, 0, 0, 0, HT_DEPS, HT_L
    HURT_READS CMD_LINT,         HRW_BARE, 0, 0, 0, 0, HT_DEPS, HT_L
    HURT_READS CMD_LINT,         HRW_ID,   HT_LOADS, 0, HT_KEYS, HT_A_ISSUES, 0, 0
    HURT_READS CMD_LABEL_LIST,   HRW_ID,   HT_LOADS, 0, HT_KEYS, (HT_A_ISSUES | HT_A_LABELS), 0, 0
    HURT_READS CMD_LABEL_LIST,   0,        0, 0, 0, HT_ISSUES, HT_DEPS, 0
    HURT_READS CMD_LABEL_LIST_ALL, 0,      0, 0, 0, HT_ISSUES, HT_DEPS, 0
    HURT_READS CMD_AUDIT_LOG,    HRW_ID,   HT_LOADS, 0, HT_KEYS, HT_A_ISSUES, 0, 0
    HURT_READS CMD_GATE_LIST,    0,        (HT_DEPS | HT_ISSUES | HT_LABELS | HT_COMMENTS | HT_BLOCKED | HT_EVENTS | HT_DIRTY | HT_OTHER), 0, HT_KEYS, HT_A_ISSUES, 0, 0
    HURT_READS CMD_CAPACITY_EXEMPTIONS, 0, HT_A_EXEMPT, 0, HT_KEYS, (HT_DEPS | HT_ISSUES | HT_OTHER), 0, 0
    HURT_READS CMD_QUERY_RUN,    0,        0, 0, 0, (HT_LOADS | HT_L | HT_A_ISSUES | HT_ASSIGNEE | HT_STATUS | HT_PAIR | HT_A_DEPS | HT_CONFIG), 0, 0
    HURT_READS CMD_AUDIT_SUMMARY, 0,       HT_EVENTS, 0, HT_KEYS, 0, 0, 0
    HURT_READS CMD_ORPHANS,      0,        (HT_ISSUES | HT_A_DIRTY), 0, HT_KEYS, 0, HT_DEPS, HT_L
    HURT_READS CMD_COMMENTS,     0,        (HT_CONFIG | HT_A_ISSUES), 0, 0, 0, 0, 0, 0, HT_ISSUES
    HURT_READS CMD_COMMENTS_LIST, 0,       (HT_CONFIG | HT_A_ISSUES), 0, 0, 0, 0, 0, 0, HT_ISSUES
    HURT_READS CMD_DEP_CYCLES,   0,        0, 0, 0, 0, 0, 0
    HURT_READS CMD_DEP_LIST,     0,        (HT_CONFIG | HT_PAIR | HT_A_ISSUES), 0, 0, 0, 0, HT_L, 0, (HT_DEPS | HT_ISSUES)
    HURT_READS CMD_DEP_TREE,     0,        (HT_CONFIG | HT_PAIR | HT_A_ISSUES), 0, 0, 0, 0, HT_L, 0, (HT_DEPS | HT_ISSUES)
    HURT_READS CMD_GRAPH,        HRW_ID,   (HT_CONFIG | HT_A_ISSUES), 0, 0, (HT_COMMENTS | HT_DEP_OF), 0, HT_L, 0, (HT_DEPS | HT_ISSUES)
    HURT_READS CMD_GRAPH,        HRW_BARE, HT_CONFIG, HT_A_DEPS, 0, 0, 0, HT_L, HT_DEPS
    HURT_READS CMD_EPIC_STATUS,  0,        HT_CONFIG, 0, 0, (HT_DEPS | HT_DEP_TYPE | HT_A_ISSUES), 0, HT_L
    HURT_READS CMD_QUERY_LIST,   0,        HT_CONFIG, 0, 0, HT_ISSUES, HT_DEPS, HT_L
    HURT_READS CMD_CHANGELOG,    0,        0, 0, 0, (HT_ISSUES | HT_STATUS), HT_DEPS, HT_L
    HURT_READS CMD_SEARCH,       0,        0, 0, 0, 0, 0, HT_STATUS, 0, 0, (HT_COMMENTS | HT_DEPS | HT_L), (HT_DEPS | HT_A_LABELS)
    HURT_READS CMD_SYNC,         HRW_REC,  (HT_EVENTS | HT_EV_ISSUE | HT_KEYS | HT_ISSUES | HT_A_ISSUES), 0, 0, HT_SEQUENCE, 0, 0
    .hword 0, 0
TEXT_LIT dmg_h_dep_of,       "idx_dependencies_issue"
TEXT_LIT dmg_h_dep_auto,     "sqlite_autoindex_dependencies_1"
TEXT_LIT dmg_h_blocked_all,  "blocked_issues_cache"
TEXT_LIT dmg_h_status,       "idx_issues_status"
TEXT_LIT dmg_h_dep_type,     "idx_dependencies_type"
TEXT_LIT dmg_h_dep_ont,      "idx_dependencies_depends_on_type"
TEXT_LIT dmg_h_gate_auto,    "sqlite_autoindex_gate_results_1"
TEXT_LIT dmg_h_ev_issue,     "idx_events_issue"
TEXT_LIT dmg_h_assignee,     "idx_issues_assignee"
TEXT_LIT dmg_h_com_of,       "idx_comments_issue"
TEXT_LIT dmg_h_exempt_auto,  "sqlite_autoindex_capacity_exemptions_1"
RELRO
.p2align 3
dmg_ht_names:
    .quad dmg_h_config,      dmg_h_config_len,      HT_CONFIG
    .quad dmg_h_deps,        dmg_h_deps_len,        HT_DEPS
    .quad dmg_h_dep_on,      dmg_h_dep_on_len,      HT_DEP_ON
    .quad dmg_h_dep_of,      dmg_h_dep_of_len,      HT_DEP_OF
    .quad dmg_h_issues,      dmg_h_issues_len,      HT_ISSUES
    .quad dmg_h_labels,      dmg_h_labels_len,      HT_LABELS
    .quad dmg_h_comments,    dmg_h_comments_len,    HT_COMMENTS
    .quad dmg_h_iss_auto,    dmg_h_iss_auto_len,    HT_A_ISSUES
    .quad dmg_h_lab_auto,    dmg_h_lab_auto_len,    HT_A_LABELS
    .quad dmg_h_dep_auto,    dmg_h_dep_auto_len,    HT_A_DEPS
    .quad dmg_h_dirty_auto,  dmg_h_dirty_auto_len,  HT_A_DIRTY
    .quad dmg_h_blocked_all, dmg_h_blocked_all_len, HT_BLOCKED
    .quad dmg_h_metadata,    dmg_h_metadata_len,    HT_META
    .quad dmg_h_meta_key,    dmg_h_meta_key_len,    HT_META_KEY
    .quad dmg_h_events,      dmg_h_events_len,      HT_EVENTS
    .quad dmg_h_dirty_table, dmg_h_dirty_table_len, HT_DIRTY
    .quad dmg_h_dirty_at,    dmg_h_dirty_at_len,    HT_DIRTY_AT
    .quad dmg_h_status,      dmg_h_status_len,      HT_STATUS
    .quad dmg_h_dep_type,    dmg_h_dep_type_len,    HT_DEP_TYPE
    .quad dmg_h_dep_ont,     dmg_h_dep_ont_len,     HT_DEP_ONT
    .quad dmg_h_hash_auto,   dmg_h_hash_auto_len,   HT_A_HASHES
    .quad dmg_h_gate_auto,   dmg_h_gate_auto_len,   HT_A_GATES
    .quad dmg_h_ev_issue,    dmg_h_ev_issue_len,    HT_EV_ISSUE
    .quad dmg_h_assignee,    dmg_h_assignee_len,    HT_ASSIGNEE
    .quad dmg_h_com_of,      dmg_h_com_of_len,      HT_COM_OF
    .quad dmg_h_sequence,    dmg_h_sequence_len,    HT_SEQUENCE
    .quad dmg_h_exempt_auto, dmg_h_exempt_auto_len, HT_A_EXEMPT
    .quad 0
TEXT
.p2align 2

// dmg_hurt_bit() -> HT_* of the hurt tree, or 0
//   x19 the row of dmg_ht_names
dmg_hurt_bit:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x19, dmg_ht_names
1:  ldp x0, x1, [x19]
    cbz x0, 2f
    bl dmg_hurt_is
    cbnz x0, 3f
    add x19, x19, #24
    b 1b
2:  ADDR x19, SYM(g_hurt)
    ldr x9, [x19, #HU_INDEX]
    mov x0, #HT_OTHER
    cbz x9, 9f
    mov x0, #0
    b 9f
3:  ldr x0, [x19, #16]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dmg_hurt_for(x0 = the row of dmg_reads) -> how many of the hurt trees this command comes to. If that is 1, g_hurt has that one, as if no other were hurt
//   x19 all that the row has  x20 the first that counts, or 0  x21 which is looked at  x22 how many  x23 how many count
dmg_hurt_for:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64] = the first one, while the others take its place
    mov x9, #HRR_REFUSE
    mov x19, #0
1:  ldr w10, [x0, x9]
    orr w19, w19, w10
    add x9, x9, #4
    cmp x9, #HRR_SIZE
    b.lo 1b
    ldr w10, [x0, #HRR_SIX]
    cbnz w10, 7f                    // it opens the database to write: then br may make it anew
    orr x19, x19, #HT_CONFIG        // most texts ask for the settings
    ADDR x9, SYM(g_hurt)
    ldr x22, [x9, #HU_COUNT]
    cmp x22, #4
    b.hi 7f
    mov x20, #0
    mov x23, #0
    ldp x10, x11, [x9, #HU_PAGE]
    stp x10, x11, [sp, #64]
    ldp x10, x11, [x9, #HU_NAME]
    stp x10, x11, [sp, #80]
    ldr x10, [x9, #HU_PARTIAL]
    str x10, [sp, #96]
    mov x21, #0
2:  add x9, sp, #64
    cbz x21, 3f
    ADDR x9, SYM(g_hurt)
    sub x10, x21, #1
    mov x11, #HU_MORE_SIZE
    madd x9, x10, x11, x9
    add x9, x9, #HU_MORE
3:  str x9, [sp, #104]
    bl dmg_hurt_put
    bl dmg_hurt_bit
    tst w0, w19
    b.eq 4f
    add x23, x23, #1
    ldr x20, [sp, #104]
4:  add x21, x21, #1
    cmp x21, x22
    b.lo 2b
    add x9, sp, #64
    cmp x23, #1
    csel x9, x20, x9, eq
    bl dmg_hurt_put
    cmp x23, #1
    b.ne 6f
    ADDR x9, SYM(g_hurt)
    mov x10, #1
    str x10, [x9, #HU_COUNT]
6:  mov x0, x23
    b 9f
7:  mov x0, #2
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// uint64_t hurt_hides_marks(DB *db): 1 if a tree is hurt through which br finds what the database has and issues.jsonl not: the marks of what is unsaved, and the ids of what was
// deleted. It doesn't make such a database anew. Else 0
//   x19 how many are hurt  x20 which is looked at
FN(hurt_hides_marks)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = the first one, while the others take its place
    mov x1, #TREES_NOTE
    bl SYM(trees_check)
    ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_KIND]
    cbnz x10, 8f                    // that is told elsewhere
    ldr x19, [x9, #HU_COUNT]
    cbz x19, 8f
    ldp x10, x11, [x9, #HU_PAGE]
    stp x10, x11, [sp, #32]
    ldp x10, x11, [x9, #HU_NAME]
    stp x10, x11, [sp, #48]
    ldr x10, [x9, #HU_PARTIAL]
    str x10, [sp, #64]
    mov x20, #0
1:  add x9, sp, #32
    cbz x20, 2f
    ADDR x9, SYM(g_hurt)
    sub x10, x20, #1
    mov x11, #HU_MORE_SIZE
    madd x9, x10, x11, x9
    add x9, x9, #HU_MORE
2:  bl dmg_hurt_put
    HURT_IS dmg_h_dirty_at
    cbnz x0, 7f
    HURT_IS dmg_h_iss_auto
    cbnz x0, 7f
    HURT_IS dmg_h_meta_key
    cbnz x0, 7f
    add x20, x20, #1
    cmp x20, #4
    b.hs 7f                         // there are more, and nobody has written down which
    cmp x20, x19
    b.lo 1b
    add x9, sp, #32
    bl dmg_hurt_put
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(hurt_hides_marks)

// dmg_hurt_put(x9 = one of the hurt trees): it takes the first one's place in g_hurt
dmg_hurt_put:
    ADDR x10, SYM(g_hurt)
    ldp x11, x12, [x9]
    stp x11, x12, [x10, #HU_PAGE]
    ldp x11, x12, [x9, #16]
    stp x11, x12, [x10, #HU_NAME]
    ldr x11, [x9, #32]
    str x11, [x10, #HU_PARTIAL]
    ret

// dmg_reads_when(x0 = HRW_*, or 0) -> 1 if this line is all of these
//   x19 HRW_*
.p2align 2
dmg_reads_when:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = LINE
    mov x19, x0
    cbz x19, 7f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    bl SYM(line_cmd_id)
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]       // line_command has set them back to those of the line alone
    cbnz x0, 8f
    ldr w9, [sp, #(32 + L_NWORDS)]
    tbz x19, #0, 1f
    cbz w9, 8f
1:  tbz x19, #1, 2f
    cbnz w9, 8f
2:  tbz x19, #5, 21f
    mov x9, #(F_JSON | F_TOON)
    tst x20, x9
    b.eq 8f
21: tbz x19, #2, 3f
    add x0, sp, #32
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    cbz x0, 8f
3:  tbz x19, #4, 4f
    add x0, sp, #32
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    cbz x0, 8f
4:  mov x9, #(HRW_FULL | HRW_NAMES | HRW_PART | HRW_ANY)
    tst x19, x9
    b.eq 41f
    ADDR x9, SYM(g_list_way)
    ldr x9, [x9]
    tbz x19, #6, 401f
    tst x9, #LW_FULL
    b.eq 8f
401: tbz x19, #7, 402f
    tst x9, #LW_NAMES
    b.eq 8f
402: tbz x19, #8, 403f
    tst x9, #LW_PART
    b.eq 8f
403: tbz x19, #9, 41f
    tst x9, #LW_ANY
    b.eq 8f
41: tbz x19, #3, 7f
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 8f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dmg_reads_plain() -> 1 if the line has no other options than --json, --all, --no-activity and the port's own --now
//   x19 how many it has of these
.p2align 2
dmg_reads_plain:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = LINE
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    bl SYM(line_cmd_id)
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x19, x0
    add x0, sp, #32
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    add x19, x19, x0
    add x0, sp, #32
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    add x19, x19, x0
    add x0, sp, #32
    mov w1, #OPT_NOW
    bl SYM(line_value)
    cmp x0, #0
    cinc x19, x19, ne
    ldr w9, [sp, #(32 + L_NOPTIONS)]
    cmp x9, x19
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dmg_words_found(x0 = const DB *) -> 1 if each word of the line is an issue's whole id, else 0
//   x19 DB  x20 the word  x21 how many are left
.p2align 2
dmg_words_found:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = LINE
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    bl SYM(line_cmd_id)
    add x1, sp, #48
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    ldr w21, [sp, #(48 + L_NWORDS)]
    ldr x20, [sp, #(48 + L_WORDS)]
    cbz x21, 8f
1:  ldr x0, [x20]
    bl SYM(c_length)
    mov x3, x0
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    ldr x2, [x20], #8
    ADDR x4, dmg_any_row
    mov x5, #0
    bl SYM(index_seek)
    cmp x0, #1
    b.ne 8f
    sub x21, x21, #1
    cbnz x21, 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dmg_any_row(...) -> 1, for tree_walk
.p2align 2
dmg_any_row:
    mov x0, #1
    ret

// int64_t hurt_key_seen(const DB *db): NOT_MINE if `br` can't tell from this database whether a merge waits, since idx_metadata_key begins with a page of zeros, or with one whose head can't
// be right. It warns then, and goes on. Else 0, also for a page of another kind: a command that leaves metadata alone never comes to that
//   x19 DB
FN(hurt_key_seen)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    cbz w1, 8f
    bl SYM(db_page)
    cbz x0, 9f
    ldrb w9, [x0]
    cbz w9, 9f
    cmp w9, #2
    ccmp w9, #10, #4, ne
    b.ne 8f
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    ldr x2, [x19, #DB_USABLE]
    mov x3, #1
    add x4, sp, #32
    bl dmg_validate_btree_header
    tbnz x0, #63, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(hurt_key_seen)

// uint64_t hurt_spares(uint32_t root): 1 if this tree is hurt, and `br` never comes to it for this command
FN(hurt_spares)
    ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_SPARE]
    cbz x10, 8f
    ldr x10, [x9, #HU_PAGE]
    uxtw x0, w0
    cmp x0, x10
    cset x0, eq
    ret
8:  mov x0, #0
    ret
END(hurt_spares)

// uint64_t hurt_hides_none(void): 1 if the index of the states is hurt, and this command goes on all the same: `br` counts the closed issues that it hides through it, and finds none
FN(hurt_hides_none)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_SPARE]
    cbz x0, 9f
    HURT_IS dmg_h_status
9:  ldp x29, x30, [sp], #16
    ret
END(hurt_hides_none)

RODATA
.p2align 3
dmg_reads_abroad:                   // another tracker than the line's own (routes.jsonl)
    HURT_READS 1, 0, HT_LOADS, 0, HT_KEYS, (HT_A_ISSUES | HT_CONFIG), 0, 0
TEXT
.p2align 2
// int64_t hurt_reads(SETUP *setup, DB *db, uint64_t waits): for a command that only reads, behind the opening. 0 if it goes on, or NOT_MINE, and br's error may be there
//   x19 SETUP  x20 DB  x21 the command  x22 its row  x23 waits  x24 HT_*
FN(hurt_reads)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = STR
    mov x19, x0
    mov x20, x1
    mov x23, x2
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 9f
    bl SYM(part_is_abroad)
    cbz x0, 11f
    mov x0, x20                     // br opens that tracker to write, also for a command that only reads
    mov x1, #TREES_NOTE
    bl SYM(trees_check)
    cbnz x0, 9f
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_COUNT]
    cbz x9, 8f
    cmp x9, #1
    b.ne 9f
    bl dmg_hurt_bit
    mov x24, x0
    tst x24, #HT_COM_OF
    b.eq 35f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SHOW
    b.eq 9f                         // it finds the comments there all the same, and not in the line's own tracker
35: ADDR x22, dmg_reads_abroad
    ldp w9, w10, [x22, #HRR_REFUSE]
    ldr w11, [x22, #HRR_SIX]
    orr w9, w9, w10
    ldr w10, [x22, #HRR_UNSURE]
    orr w9, w9, w11
    orr w9, w9, w10
    tst x24, x9
    b.ne 33f
11: bl SYM(line_cmd_id)
    mov x21, x0
    ADDR x22, dmg_reads
1:  ldrh w9, [x22, #HRR_CMD]
    cbz w9, 8f
    cmp x9, x21
    b.ne 2f
    ldrh w0, [x22, #HRR_WHEN]
    bl dmg_reads_when
    cbnz x0, 3f
2:  add x22, x22, #HRR_SIZE
    b 1b
3:  ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_DB]
    cmp x9, x20
    b.eq 31f                        // it has looked at this one
    mov x0, x20
    mov x1, #TREES_NOTE
    bl SYM(trees_check)
    cbz x0, 31f
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_KIND]
    cbz x9, 8f
31: ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_KIND]
    cbz x10, 37f
    cmp x10, #2
    b.ne 9f
    cmp x23, #1                     // one of zeros. The import would come to all of them
    b.eq 9f
    mov x0, x19
    bl SYM(hurt_not_here)
    cbnz x0, 9f
    bl dmg_hurt_bit
    cbz x0, 8f                      // an index that no command here reads
    NUMBER w10, (HT_OTHER | HT_DIRTY | HT_DIRTY_AT | HT_EVENTS | HT_A_HASHES | HT_A_GATES | HT_A_DIRTY)
    cmp x21, #CMD_SHOW
    b.ne 36f
    NUMBER w9, (HT_A_LABELS | HT_COM_OF)
    orr w10, w10, w9
36: ldp w9, w11, [x22, #HRR_REFUSE]
    orr w9, w9, w11
    ldp w11, w12, [x22, #HRR_SIX]   // and HRR_UNSURE
    orr w9, w9, w11
    orr w9, w9, w12
    bic w10, w10, w9
    tst w0, w10
    b.ne 8f
    b 9f
37: ldr x9, [x9, #HU_COUNT]
    cbz x9, 8f
    cmp x9, #1
    b.eq 38f
    mov x0, x19
    bl SYM(hurt_not_here)
    cbnz x0, 9f
    cmp x23, #1                     // the import would come to all of them
    b.eq 9f
    mov x0, x22
    bl dmg_hurt_for
    cmp x0, #1
    b.lo 8f                         // it comes to none of them
    b.hi 9f
38:
    mov x0, x19
    bl SYM(hurt_not_here)
    cbz x0, 34f
    bl dmg_hurt_bit
    tst x0, #HT_KEYS
    b.ne 9f                         // it opens this one all the same, and looks into metadata
    b 8f                            // and leaves the rest as it is
34:
    bl dmg_hurt_bit
    mov x24, x0
    tst x24, #HT_ASSIGNEE
    b.eq 33f
    cmp x21, #CMD_LIST
    b.ne 33f
    ADDR x9, SYM(g_list_way)
    ldr x9, [x9]
    tst x9, #LW_OF
    b.ne 9f                         // br looks for them there, and says nothing
33: cmp x23, #2
    b.ne 32f
    tst x24, #HT_KEYS
    b.eq 8f
32:
    ldr w9, [x22, #HRR_SPARE]
    tst x24, x9
    b.ne 7f
    ldr w9, [x22, #HRR_PLAIN]
    tst x24, x9
    b.eq 4f
    bl dmg_reads_plain
    cbz x0, 9f
    b 7f
4:  ldr w9, [x22, #HRR_UNSURE]
    tst x24, x9
    b.ne 9f
    ldr w9, [x22, #HRR_OPTIONS]
    tst x24, x9
    b.eq 40f
    bl dmg_reads_plain
    cbz x0, 9f
40: ldr w9, [x22, #HRR_HITS]
    tst x24, x9
    b.eq 401f
    cmp x23, #1
    b.eq 9f                         // the import would come to it first
    mov x9, #1
    ADDR x10, SYM(g_hurt)
    str x9, [x10, #HU_HITS]
    b 7f
401: ldr w9, [x22, #HRR_LONELY]
    tst x24, x9
    b.eq 402f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_DEPS_ISSUE]
    ADDR x2, dmg_any_row
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 9f
402:
    ldr w9, [x22, #HRR_LINKED]
    tst x24, x9
    b.eq 41f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_DEPS_ISSUE]
    ADDR x2, dmg_any_row
    mov x3, #0
    bl SYM(tree_walk)
    cbz x0, 7f
    tbnz x0, #63, 9f
    b 8f
41: ldr w9, [x22, #HRR_FOUND]
    tst x24, x9
    b.eq 42f
    mov x0, x20
    bl dmg_words_found
    cbz x0, 9f
    b 8f
42:
    ldp w9, w10, [x22, #HRR_REFUSE]
    ldr w11, [x22, #HRR_SIX]
    orr w9, w9, w10
    orr w9, w9, w11
    tst x24, x9
    b.eq 8f
    cmp x23, #1
    b.eq 9f                         // the import would come to it first
    bl SYM(setup_no_auto_import)
    cbnz x0, 9f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 9f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbnz x0, 9f
    ldr w9, [x22, #HRR_SIX]
    tst x24, x9
    b.ne 6f
    ldr w9, [x22, #HRR_REFUSE]
    tst x24, x9
    b.ne 5f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_ISSUES]
    ADDR x2, dmg_any_row
    mov x3, #0
    bl SYM(tree_walk)
    cmp x0, #1
    b.ne 9f
5:  bl dmg_hurt_error
    b 9f
6:  mov x0, x20
    add x1, sp, #64
    bl dmg_hurt_says
    cbz x0, 9f
    mov x0, x19
    ldp x1, x2, [sp, #64]
    mov x3, #0
    bl dmg_emit_auto_recovery_open_err
    b 9f
7:  mov x9, #1
    ADDR x10, SYM(g_hurt)
    str x9, [x10, #HU_SPARE]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(hurt_reads)

// int64_t hurt_dry_run(const SETUP *setup): NOT_MINE if this line only says what it would do, and br comes to a tree that is hurt there: it opens to write, and exports at the end. Else 0
//   x19 SETUP, then DB  x20 the command
FN(hurt_dry_run)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = LINE (32 bytes), [sp, #64] = the flags, which it sets anew
    mov x19, x0
    bl SYM(line_cmd_id)
    mov x20, x0
    cmp x20, #CMD_CREATE
    b.eq 1f
    cmp x20, #CMD_DELETE
    b.eq 1f
    cmp x20, #CMD_EPIC_CLOSE_ELIGIBLE
    b.ne 8f
1:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    str x9, [sp, #64]
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #64]
    str x10, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbz x0, 8f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    ldr x0, [x19, #SU_DB]
    mov x19, x1
    bl SYM(db_open)
    cbnz x0, 8f                     // that is told elsewhere
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_DIRTY_AUTO]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(hurt_dry_run)

// int64_t hurt_found(void): a command that hurt_reads let through has found an issue that it shows as JSON. 0, or NOT_MINE and br's error is kept: there it
// comes to the hurt page
FN(hurt_found)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_HITS]
    cbz x0, 9f
    bl dmg_hurt_error
    mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #16
    ret
END(hurt_found)

// uint64_t hurt_keys(const SETUP *setup): 1 if metadata or its index is hurt in its database, or that can't be told, else 0. It says nothing
FN(hurt_keys)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl dmg_hurt_look
    cbz x0, 8f
    mov x1, #TREES_NOTE
    bl SYM(trees_check)
    cbnz x0, 8f
    mov x19, #0
    ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_COUNT]
    cbz x10, 7f
    mov x19, #1
    cmp x10, #1
    b.ne 7f
    bl dmg_hurt_bit
    tst x0, #HT_KEYS
    cset x19, ne
7:  mov x0, x19
    b 9f
8:  mov x0, #1
9:  ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_COUNT]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_keys)


// int64_t hurt_none_unsaved(const DB *db): 1 if the index that names the unsaved issues in their order has no entry
FN(hurt_none_unsaved)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, dmg_h_index
    mov x2, #dmg_h_index_len
    ADDR x3, dmg_h_dirty_at
    mov x4, #dmg_h_dirty_at_len
    bl dmg_find_schema_root
    cmp x0, #0
    b.le 8f
    mov x1, x0
    mov x0, x19
    bl SYM(db_page)
    cbz x0, 9f
    ldrb w9, [x0]
    cmp w9, #10
    b.ne 8f
    ldrh w9, [x0, #3]
    cmp w9, #0
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_none_unsaved)

// int64_t hurt_touched(SETUP *setup): for a command that ends with NOT_MINE, and has read this tracker (or 0). 1 if a hurt page is the reason, and the
// database has to be made anew before the command runs once more. 2 if the command met a hurt table before it had its locks: hurt_seen says the
// rest behind them. Else 0, and br's error may be there
//   x19 g_hurt  x20 HUF_*  x21 SETUP
FN(hurt_touched)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x0
    bl SYM(part_is_abroad)
    cbz x0, 11f
    bl SYM(elsewhere_dir)
    cbz x0, 8f
11:
    ADDR x9, SYM(parts_failed)
    ldr x9, [x9]
    cbnz x9, 8f                     // whose tracker that was isn't known any more
    ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_SETUP]
    ldr x9, [x9, #HU_READ]
    orr x9, x9, x10
    cbz x9, 8f
    mov x0, x21
    bl SYM(hurt_not_here)
    cbnz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 8f
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    cbnz x9, 8f
    ADDR x9, SYM(g_hurt_anew)
    ldr x9, [x9]
    tst x9, #1
    b.ne 9f
    ADDR x19, SYM(g_hurt)
    ldr x9, [x19, #HU_SETUP]
    cbnz x9, 1f
    ldr x9, [x19, #HU_READ]
    cbz x9, 8f
    cbz x21, 8f
    bl SYM(setup_no_db)
    cbnz x0, 8f
    bl dmg_hurt_flags
    tst x0, #(HUF_IDS | HUF_NEW)
    b.eq 8f
    mov x0, x21
    bl dmg_hurt_look
    cbz x0, 8f
    mov x1, #TREES_NOTE
    bl SYM(trees_check)
    cbnz x0, 8f
    ldr x9, [x19, #HU_COUNT]
    cmp x9, #1
    b.ne 8f
    ldr x10, [x19, #HU_INDEX]
    cbnz x10, 8f
    mov x0, #2
    b 10f
1:  ldr x9, [x19, #HU_COUNT]
    cmp x9, #1
    b.ne 8f
    ldp x9, x10, [x19, #HU_PAGE]
    cbz x10, 8f                     // hurt_decide has answered for a table
    ldr x10, [x19, #HU_TOUCHED]
    cmp x9, x10
    b.eq 2f
    ldr x10, [x19, #HU_READ]
    cmp x9, x10
    b.ne 8f
    HURT_IS dmg_h_occ_auto          // only a change asks these two for a row
    cbnz x0, 2f
    HURT_IS dmg_h_dirty_auto
    cbz x0, 8f
2:  ldr x9, [x19, #HU_SETUP]
    cbz x9, 8f
    ldr x9, [x19, #HU_FLUSHES]
    cbnz x9, 8f                     // the export came to it, not a change
    bl dmg_hurt_flags
    mov x20, x0
    tst x20, #HUF_PLAIN
    b.ne 5f
    tst x20, #HUF_ANEW
    b.eq 8f
    HURT_IS dmg_h_dirty_at
    cbnz x0, 6f
    HURT_IS dmg_h_blocked_at        // `br` leaves rows alone there that this port writes anew
    cbnz x0, 8f
    bl dmg_hurt_ask
    cbz x0, 8f
    b 9f
5:  bl dmg_hurt_error
    b 8f
6:  bl dmg_hurt_dirty
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(hurt_touched)

// uint64_t hurt_ids(void): 1 if the one hurt tree is the index of the issues' ids
FN(hurt_ids)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_COUNT]
    cmp x0, #1
    b.ne 8f
    HURT_IS dmg_h_iss_auto
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(hurt_ids)

// uint64_t hurt_ends_write(STR *cause): behind a change that came to an end, under the locks: 1 if that is because the one hurt index has to change, and `br` can't make the
// database anew for this command; then `cause` has the engine's words behind "Database error: ". 2 if it is the index that names the unsaved issues in their order. Else 0
FN(hurt_ends_write)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR
    mov x20, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
    ADDR x19, SYM(g_hurt)
    ldr x9, [x19, #HU_COUNT]
    cmp x9, #1
    b.ne 8f
    ldr x9, [x19, #HU_SETUP]
    cbz x9, 8f
    ldr x9, [x19, #HU_INDEX]
    cbz x9, 8f
    ldr x9, [x19, #HU_FLUSHES]
    cbnz x9, 8f
    ldr x9, [x19, #HU_PAGE]
    ldr x10, [x19, #HU_TOUCHED]
    cmp x9, x10
    b.eq 1f
    ldr x10, [x19, #HU_READ]
    cmp x9, x10
    b.ne 8f
    HURT_IS dmg_h_occ_auto          // only a change asks these for a row
    cbnz x0, 1f
    HURT_IS dmg_h_dirty_auto
    cbz x0, 8f
1:  bl dmg_hurt_flags
    tst x0, #HUF_FAILS
    b.eq 8f
    HURT_IS dmg_h_blocked_at        // `br` leaves rows alone there that this port writes anew
    cbnz x0, 8f
    ldr x0, [x19, #HU_DB]
    add x1, sp, #32
    bl dmg_hurt_says
    cbz x0, 8f
    ldp x9, x10, [sp, #32]
    mov x11, #dmg_s_db_pfx_len
    add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [x20]
    HURT_IS dmg_h_dirty_at
    cbnz x0, 2f
    bl SYM(opens_twice)             // else hurt_touched has it made anew
    b 9f
2:  mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(hurt_ends_write)

// int64_t hurt_left(void): behind a change of the tables: 0, or NOT_MINE where the hurt index would have to lose an entry
FN(hurt_left)
    ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #(HU_LEFT + 8)]
    cbz x10, 8f
    ldr x10, [x9, #HU_PAGE]
    str x10, [x9, #HU_TOUCHED]
    mov x0, #NOT_MINE
    ret
8:  mov x0, #0
    ret
END(hurt_left)

// dmg_hurt_dirty(): the index that names the unsaved issues in their order is hurt: `br` doesn't dare to make the database anew then
//   x19 how much was put out  x20 the engine's words
.p2align 2
dmg_hurt_dirty:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] the folder  [sp, #48] the database  [sp, #64] the engine's words  [sp, #80] the write's  [sp, #96] the message
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_SETUP]
    add x1, sp, #32
    add x2, sp, #48
    bl dmg_canon_db_path
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_DB]
    add x1, sp, #64
    bl dmg_hurt_says
    cbz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, dmg_h_failed
    mov x1, #dmg_h_failed_len
    bl SYM(out_bytes)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_ARGV]
    ldr x9, [x9, #CTX_CMD]
    ldr x20, [x10, x9, lsl #3]      // create, update, close: as they are typed
    mov x0, x20
    bl SYM(c_length)
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    ADDR x0, dmg_h_write
    mov x1, #dmg_h_write_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    mov x0, x19
    add x1, sp, #80
    bl SYM(out_taken)
    ADDR x0, dmg_h_dirty
    mov x1, #dmg_h_dirty_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_art2
    mov x1, #dmg_s_art2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ar3
    mov x1, #dmg_s_ar3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #32]
    cbz x1, 2f
    bl SYM(out_bytes)
    ADDR x0, dmg_s_rec_dir
    mov x1, #dmg_s_rec_dir_len
    b 3f
2:  ADDR x0, dmg_s_rec_rel
    mov x1, #dmg_s_rec_rel_len
3:  bl SYM(out_bytes)
    ADDR x0, dmg_s_ar4
    mov x1, #dmg_s_ar4_len
    bl SYM(out_bytes)
    mov x0, x19
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [sp, #96]
    bl SYM(error_sync_conflict_wrapped)
    cmn x0, #1
    b.eq 9f
    mov x1, #0
    bl SYM(fault_keep)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t hurt_export(const DB *view, STR *said): 0, 1 if `br` can't write issues.jsonl for a hurt index and says this, or NOT_MINE
FN(hurt_export)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_COUNT]
    cbz x9, 8f
    HURT_IS dmg_h_comments
    cbnz x0, 1f
    HURT_IS dmg_h_labels
    cbnz x0, 1f
    HURT_IS dmg_h_deps
    cbnz x0, 1f
    HURT_IS dmg_h_hashes            // the file is written before `br` comes to these
    cbnz x0, 9f
    HURT_IS dmg_h_dep_on
    cbnz x0, 1f
    HURT_IS dmg_h_lab_auto
    cbnz x0, 1f
    HURT_IS dmg_h_hash_auto
    cbz x0, 8f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 8f
    b 9f
1:  ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_DB]
    mov x1, x19
    bl dmg_hurt_says
    cbnz x0, 10f
9:  mov x0, #NOT_MINE
    b 10f
8:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_export)

// int64_t hurt_unsaved(STR *said): behind a command that changed nothing: 0, or 1 if `br` can't tell for a hurt index whether anything is unsaved, and says this
FN(hurt_unsaved)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_COUNT]
    cmp x9, #1
    b.ne 8f
    HURT_IS dmg_h_dirty_auto
    cbz x0, 8f
    ADDR x9, SYM(g_hurt)
    ldr x0, [x9, #HU_DB]
    mov x1, x19
    bl dmg_hurt_says
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(hurt_unsaved)

// int64_t damage_comment_add_dirty_marked_err(SETUP *setup, const STR *issue_id, const STR *cause_body):
// Emits br's wrapped SYNC_CONFLICT when comments add tries JSONL recovery and idx_dirty_issues_marked_at is unreadable.
// Stores error via fault_keep(6, 0) and returns NOT_MINE.
FN(damage_comment_add_dirty_marked_err)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #80..95]   = STR canon_dir
    // [sp, #96..111]  = STR canon_db
    // [sp, #112..127] = STR inner ("Database error: <cause_body>")
    // [sp, #128..143] = STR wrap
    // [sp, #144..159] = STR msg
    mov x19, x0                     // setup
    mov x20, x1                     // const STR *issue_id
    mov x21, x2                     // const STR *cause_body

    ADDR x0, dmg_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f
1:  mov x0, x19
    add x1, sp, #80
    add x2, sp, #96
    bl dmg_canon_db_path

    ADDR x23, SYM(g_ctx)
    // 1. inner = "Database error: " + cause_body
    ldr x24, [x23, #CTX_OUT_LEN]
    ADDR x0, dmg_s_db_pfx
    mov x1, #dmg_s_db_pfx_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21]
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #112
    bl SYM(out_taken)

    // 2. wrap = dmg_s_car1 + issue_id + dmg_s_car2 + inner; for `defer`, which names none, without it
    ldr x24, [x23, #CTX_OUT_LEN]
    bl SYM(line_cmd_id)
    cmp x0, #CMD_DEFER
    b.ne 11f
    ADDR x0, dmg_s_dar
    mov x1, #dmg_s_dar_len
    bl SYM(out_bytes)
    b 13f
11: cmp x0, #CMD_LABEL_ADD
    ADDR x0, dmg_s_car1
    mov x1, #dmg_s_car1_len
    b.ne 12f
    ADDR x0, dmg_s_lar1
    mov x1, #dmg_s_lar1_len
12: bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_car2
    mov x1, #dmg_s_car2_len
    bl SYM(out_bytes)
13:
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #128
    bl SYM(out_taken)

    // 3. msg = dmg_s_ard1 + inner + dmg_s_art2 + canon_db + dmg_s_ar3 + canon_rec + dmg_s_ar4
    ldr x24, [x23, #CTX_OUT_LEN]
    ADDR x0, dmg_s_ard1
    mov x1, #dmg_s_ard1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_art2
    mov x1, #dmg_s_art2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    ADDR x0, dmg_s_ar3
    mov x1, #dmg_s_ar3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    cbz x1, 2f
    bl SYM(out_bytes)
    ADDR x0, dmg_s_rec_dir
    mov x1, #dmg_s_rec_dir_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, dmg_s_rec_rel
    mov x1, #dmg_s_rec_rel_len
    bl SYM(out_bytes)
3:  ADDR x0, dmg_s_ar4
    mov x1, #dmg_s_ar4_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #144
    bl SYM(out_taken)

    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #144]
    bl SYM(error_sync_conflict_wrapped)
    cmp x0, #0
    b.le 9f
    mov x1, #0
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(damage_comment_add_dirty_marked_err)

// ---- An index that lacks entries of its table: `br` reads some things through the index, and then it doesn't see these rows, and others from the table

BSS_SYM(dmg_entry_pages, 8, 3)          // how many pages may still be looked at
BSS_SYM(dmg_gap_last, 32, 3)            // what index_gap was asked last: the database, the index, and what it said
BSS_SYM(dmg_gap_roots, 16, 3)
BSS_SYM(dmg_gaps_seen, 8, 3)            // the database that indexes_ready looked at last

// Where the two read differently: the command, a table, an index that has an entry for each of its rows
RODATA
.p2align 1
dmg_gap_uses:
    .hword CMD_SEARCH,              DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_STATUS
    .hword CMD_CHANGELOG,           DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_STATUS
    .hword CMD_SHOW,                DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_SHOW,                DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_TARGET
    .hword CMD_SHOW,                DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_TARGET_TYPE
    .hword CMD_GRAPH,               DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_AUTO
    .hword CMD_DEP_TREE,            DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_ISSUE
    .hword CMD_DEP_TREE,            DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_TARGET
    .hword CMD_INFO,                DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_BLOCKED,             DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_EPIC_STATUS,         DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_EPIC_CLOSE_ELIGIBLE, DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_SYNC,                DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_CLOSE,               DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_CLOSE,               DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_ISSUE
    .hword CMD_CLOSE,               DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_TARGET
    .hword CMD_UPDATE,              DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_UPDATE,              DB_ROOT_LABELS, DB_ROOT_IDX_LABELS_ISSUE
    .hword CMD_UPDATE,              DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_ISSUE
    .hword CMD_DELETE,              DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_TARGET
    .hword CMD_DEP_REMOVE,          DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_ISSUE
    .hword CMD_SHOW,                DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_AUTO
    .hword CMD_SHOW,                DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_ISSUE
    .hword CMD_DEP_LIST,            DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_DEP_TREE,            DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_DEP_ADD,             DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_AUTO
    .hword CMD_LABEL_REMOVE,        DB_ROOT_LABELS, DB_ROOT_IDX_LABELS_ISSUE
    .hword CMD_UPDATE,              DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_TARGET
    .hword CMD_DELETE,              DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
    .hword CMD_DELETE,              DB_ROOT_DEPS,   DB_ROOT_IDX_DEPS_ISSUE
    .hword CMD_DELETE,              DB_ROOT_LABELS, DB_ROOT_IDX_LABELS_ISSUE
    .hword CMD_DELETE,              DB_ROOT_COMMENTS, DB_ROOT_IDX_COMMENTS_ISSUE
    .hword CMD_AUDIT_LOG,           DB_ROOT_ISSUES, DB_ROOT_IDX_ISSUES_ID
dmg_gap_uses_end:
// and the commands that don't ask the metadata, or tell what is wrong with them
dmg_gap_free:
    .hword CMD_DOCTOR, CMD_DOCTOR_CAPABILITIES, CMD_DOCTOR_ROBOT_DOCS, CMD_DOCTOR_HEALTH, CMD_DOCTOR_LS, CMD_DOCTOR_UNDO, CMD_DOCTOR_MIGRATE_SCHEMA, CMD_DOCTOR_EXPLAIN
    .hword CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER, CMD_DOCTOR_MIGRATE_SCHEMA_PLAN, CMD_DOCTOR_MIGRATE_SCHEMA_APPLY, CMD_DOCTOR_MIGRATE_SCHEMA_UNDO, CMD_DOCTOR_MIGRATE_SCHEMA_HEAL
    .hword CMD_INFO, CMD_WHERE, CMD_INIT, CMD_CONFIG_LIST, CMD_CONFIG_GET, CMD_HISTORY, CMD_HISTORY_LIST, CMD_HISTORY_DIFF
dmg_gap_free_end:
TEXT_LIT dmg_gap_refs, "idx_issues_external_ref_unique"
dmg_gap_index: .ascii "index"
TEXT

// int64_t tree_entries(const DB *db, uint32_t root): how many rows a table's tree has, or entries an index's; or NOT_MINE where a page isn't one of a tree
FN(tree_entries)
    ADDR x9, SYM(dmg_entry_pages)
    ldr x10, [x0, #DB_PAGE_COUNT]
    str x10, [x9]
    mov x2, #0
    b dmg_entries
END(tree_entries)

// dmg_entries(x0 = DB *, w1 = page, x2 = depth) -> how many below it, or NOT_MINE
//   x19 DB  x20 the page  x21 i  x22 its cells  x23 the sum
.p2align 2
dmg_entries:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x2, [sp, #48]
    mov x19, x0
    cmp x2, #12
    b.hi 9f
    ADDR x9, SYM(dmg_entry_pages)
    ldr x10, [x9]
    cbz x10, 9f
    sub x10, x10, #1
    str x10, [x9]
    uxtw x1, w1
    bl SYM(db_page)
    cbz x0, 9f
    mov x20, x0
    ldrb w9, [x20, #3]
    ldrb w22, [x20, #4]
    orr w22, w22, w9, lsl #8
    ldr x9, [x19, #DB_PAGE_SIZE]
    cmp x9, x22, lsl #1
    b.ls 9f
    mov x21, #0
    mov x23, #0
    ldrb w9, [x20]
    cmp w9, #13
    b.eq 7f
    cmp w9, #10
    b.eq 7f
    cmp w9, #5
    b.eq 1f
    cmp w9, #2
    b.ne 9f
    mov x23, x22                    // an index has entries here, too
1:  cmp x21, x22
    b.hs 3f
    add x9, x20, x21, lsl #1
    ldrb w10, [x9, #12]
    ldrb w11, [x9, #13]
    orr w10, w11, w10, lsl #8
    ldr x11, [x19, #DB_PAGE_SIZE]
    sub x11, x11, #4
    cmp x10, x11
    b.hi 9f
    add x21, x21, #1
    ldr w1, [x20, x10]
    b 4f
3:  b.hi 6f
    add x21, x21, #1
    ldr w1, [x20, #8]
4:  rev w1, w1
    mov x0, x19
    ldr x2, [sp, #56]
    add x2, x2, #1
    bl dmg_entries
    tbnz x0, #63, 9f
    add x23, x23, x0
    b 1b
6:  mov x0, x23
    b 10f
7:  mov x0, x22
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// uint64_t index_gap(const DB *db, uint64_t table, uint64_t index): 1 if this index has another number of entries than the table has rows, 0 if not, or if that can't be told
//   x19 DB  x20 the index  x21 the rows
FN(index_gap)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x2
    ldr x10, [x19, #DB_MAIN]
    ADDR x9, SYM(dmg_gap_last)
    ldp x11, x12, [x9]
    cmp x10, x11
    ccmp x20, x12, #0, eq
    b.ne 1f
    ldr x0, [x9, #16]
    b 9f
1:  ldr w1, [x19, x1]
    cbz w1, 8f
    ldr w9, [x19, x20]
    cbz w9, 8f
    bl SYM(tree_entries)
    tbnz x0, #63, 8f
    mov x21, x0
    mov x0, x19
    ldr w1, [x19, x20]
    bl SYM(tree_entries)
    tbnz x0, #63, 8f
    cmp x0, x21
    cset x0, ne
    b 2f
8:  mov x0, #0
2:  ADDR x9, SYM(dmg_gap_last)
    ldr x10, [x19, #DB_MAIN]
    stp x10, x20, [x9]
    str x0, [x9, #16]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(index_gap)

// dmg_gap_hash_cb(x0 = a row of the schema, x1 = u64[2]): the first pages of export_hashes and of its index
//   x19 the row  x20 the two
.p2align 2
dmg_gap_hash_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] DB_VAL
    mov x19, x0
    mov x20, x1
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldp x0, x2, [sp, #(32 + DV_PTR)]
    mov x9, #dmg_h_hashes_len
    cmp x2, x9
    b.eq 1f
    mov x9, #dmg_h_hash_auto_len
    cmp x2, x9
    b.ne 8f
    add x20, x20, #8
    ADDR x1, dmg_h_hash_auto
    b 2f
1:  ADDR x1, dmg_h_hashes
2:  bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #3
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr w9, [sp, #(32 + DV_INT)]
    str x9, [x20]
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dmg_gap_ref_cb(x0 = a row of `issues`, x1 = the last look): counts those with an external reference
#define ISSUES_EXTERNAL_REF 21
.p2align 2
dmg_gap_ref_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x1, [sp, #16]
    // [sp, #32] DB_VAL
    mov x1, #ISSUES_EXTERNAL_REF
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_NULL
    b.eq 8f
    ldr x10, [sp, #16]
    ldr x9, [x10, #24]
    add x9, x9, #1
    str x9, [x10, #24]
8:  mov x0, #0
9:  ldp x29, x30, [sp], #64
    ret

// void indexes_ready(const DB *db): behind each opening of the tracker's own database: ends the command as not ported where an index lacks entries and `br` and this port would
// then read different rows
//   x19 DB  x20 the command  x21 the next entry
FN(indexes_ready)
    ADDR x9, SYM(dmg_gaps_seen)
    ldr x10, [x0, #DB_MAIN]
    ldr x11, [x9]
    cmp x10, x11
    b.ne 1f
    ret
1:  str x10, [x9]
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    bl SYM(line_cmd_id)
    mov x20, x0
    ADDR x9, dmg_gap_free
    ADDR x10, dmg_gap_free_end
2:  ldrh w11, [x9], #2
    cmp w11, w20
    b.eq 3f
    cmp x9, x10
    b.lo 2b
    mov x0, x19
    bl SYM(db_meta_gap)
    cmp x0, #1
    b.eq 8f
3:  bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.eq 35f
    mov x0, x19                     // a change writes the issue out again, and the links that are missing here would be missing there
    mov x1, #DB_ROOT_DEPS
    mov x2, #DB_ROOT_IDX_DEPS_ISSUE
    bl SYM(index_gap)
    cbnz x0, 8f
    mov x0, x19
    mov x1, #DB_ROOT_DEPS
    mov x2, #DB_ROOT_IDX_DEPS_TARGET
    bl SYM(index_gap)
    cbnz x0, 8f
35: ADDR x21, dmg_gap_uses
4:  ldrh w11, [x21], #6
    cmp w11, w20
    b.ne 5f
    mov x0, x19
    ldurh w1, [x21, #-4]
    ldurh w2, [x21, #-2]
    bl SYM(index_gap)
    cbnz x0, 8f
5:  ADDR x10, dmg_gap_uses_end
    cmp x21, x10
    b.lo 4b
    cmp w20, #CMD_DELETE            // and the hashes of the last export, whose first page no DB_ROOT_* has: `br` stops behind an export that can't write them
    b.eq 55f
    cmp w20, #CMD_SYNC
    b.ne 6f
    mov w0, #OPT_FLUSH_ONLY
    bl SYM(line_global)
    cbz x0, 6f
55:
    ADDR x3, SYM(dmg_gap_roots)
    stp xzr, xzr, [x3]
    mov x0, x19
    mov w1, #1
    ADDR x2, dmg_gap_hash_cb
    bl SYM(tree_walk)
    cbnz x0, 6f
    ADDR x9, SYM(dmg_gap_roots)
    ldp x1, x21, [x9]
    cbz x1, 6f
    cbz x21, 6f
    mov x0, x19
    bl SYM(tree_entries)
    mov w1, w21
    mov x21, x0
    tbnz x0, #63, 6f
    mov x0, x19
    bl SYM(tree_entries)
    tbnz x0, #63, 6f
    cmp x0, x21
    b.ne 8f
6:  cmp w20, #CMD_CREATE            // `br` finds another issue with the same reference by their index
    b.eq 7f
    cmp w20, #CMD_UPDATE
    b.ne 75f
7:  mov w0, #OPT_EXTERNAL_REF
    bl SYM(line_global)
    cbz x0, 75f
    ldr w1, [x19, #DB_ROOT_ISSUES]
    cbz w1, 75f
    mov x0, x19
    ADDR x1, dmg_gap_index
    mov x2, #5
    ADDR x3, dmg_gap_refs
    mov x4, #dmg_gap_refs_len
    bl dmg_find_schema_root
    mov w1, w0
    cbz w1, 75f
    mov x0, x19
    bl SYM(tree_entries)
    tbnz x0, #63, 75f
    mov x21, x0
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ADDR x2, dmg_gap_ref_cb
    ADDR x3, SYM(dmg_gap_last)
    str xzr, [x3, #24]
    bl SYM(tree_walk)
    cbnz x0, 75f
    ADDR x9, SYM(dmg_gap_last)
    ldr x9, [x9, #24]
    cmp x9, x21
    b.ne 8f
75: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
8:  bl SYM(command_ends)
END(indexes_ready)

NOTE_STACK
