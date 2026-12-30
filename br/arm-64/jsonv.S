// jsonv.S (arm64): serde_json::Value DOM, strict parser (depth 128, preserve_order, exact line/col errors),
// canonical writer, and exact IEEE-754 f64 decimal parsing (Eisel-Lemire + 64-bit-limb big-int)
// + shortest round-trip zmij/serde_json float formatting (Schubfach).
// Matches beads_rattle/src/{json,edge_num,changing}.rt and shell/src/jsonlerr.rt (S2.3, S31.6, S46).
#include "asm.h"
#include "layout.h"

#define JV_NULL   0
#define JV_BOOL   1
#define JV_U64    2
#define JV_I64    3
#define JV_F64    4
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7

// JSONV struct (24 bytes)
#define JV_KIND   0
#define JV_A      8
#define JV_B      16
#define JV_SIZE   24

// JSONV_KV struct (40 bytes)
#define JKV_KEY_P 0
#define JKV_KEY_N 8
#define JKV_VAL   16
#define JKV_SIZE  40

// JSONV_ERR struct (32 bytes)
#define JERR_MSG_P 0
#define JERR_MSG_N 8
#define JERR_LINE  16
#define JERR_COL   24
#define JERR_SIZE  32

// Parser state JP (32 bytes on stack)
#define JP_PTR     0
#define JP_LEN     8
#define JP_POS     16
#define JP_ERR     24
#define JP_SIZE    32

// Big-int max 64-bit limbs (64 limbs = 4096 bits = 512 bytes)
#define BI_MAX_LIMBS 64

RODATA
jv_lit_null:       .ascii "null"
jv_lit_true:       .ascii "true"
jv_lit_false:      .ascii "false"
jv_lit_zero:       .asciz "0.0"
jv_lit_neg_zero:   .asciz "-0.0"
jv_lit_dot0:       .ascii ".0"
jv_lit_lbr:        .byte '['
jv_lit_rbr:        .byte ']'
jv_lit_lcu:        .byte '{'
jv_lit_rcu:        .byte '}'
jv_lit_comma:      .byte ','
jv_lit_colon:      .byte ':'
jv_ident_ull:      .ascii "ull"
jv_ident_rue:      .ascii "rue"
jv_ident_alse:     .ascii "alse"

TEXT_LIT jv_e_at_line,     " at line "
TEXT_LIT jv_e_column,      " column "
TEXT_LIT jv_e_eof_val,     "EOF while parsing a value"
TEXT_LIT jv_e_eof_str,     "EOF while parsing a string"
TEXT_LIT jv_e_eof_list,    "EOF while parsing a list"
TEXT_LIT jv_e_eof_obj,     "EOF while parsing an object"
TEXT_LIT jv_e_exp_val,     "expected value"
TEXT_LIT jv_e_exp_ident,   "expected ident"
TEXT_LIT jv_e_exp_colon,   "expected `:`"
TEXT_LIT jv_e_exp_c_arr,   "expected `,` or `]`"
TEXT_LIT jv_e_exp_c_obj,   "expected `,` or `}`"
TEXT_LIT jv_e_trail_comma, "trailing comma"
TEXT_LIT jv_e_trail_chars, "trailing characters"
TEXT_LIT jv_e_key_str,     "key must be a string"
TEXT_LIT jv_e_inv_esc,     "invalid escape"
TEXT_LIT jv_e_inv_num,     "invalid number"
TEXT_LIT jv_e_num_range,   "number out of range"
TEXT_LIT jv_e_ctrl,        "control character (\\u0000-\\u001F) found while parsing a string"
TEXT_LIT jv_e_lone_surr,   "lone leading surrogate in hex escape"
TEXT_LIT jv_e_end_hex,     "unexpected end of hex escape"
TEXT_LIT jv_e_rec_limit,   "recursion limit exceeded"
TEXT_LIT jv_e_bad_utf8,    "invalid unicode code point"

.p2align 3
jv_c_log10_2:      .quad 315653
jv_c_log10_43:     .quad 131008
jv_c_log2_10:      .quad 1741647
jv_c_1e18:         .quad 1000000000000000000
jv_c_u64_div10:    .quad 1844674407370955161   // UINT64_MAX / 10
jv_c_i64_min:      .quad 0x8000000000000000
jv_c_1_sh52:       .quad 0x0010000000000000
jv_c_1_sh53:       .quad 0x0020000000000000
jv_c_mant_mask:    .quad 0x000fffffffffffff
jv_c_mag_mask:     .quad 0x7fffffffffffffff
jv_c_mid_guard:    .quad 0xffffffffffffff00
jv_c_exp_cap:      .quad 1000000000
jv_c_i32_max:      .quad 2147483647
jv_c_pow10_small:
    .quad 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000
    .quad 10000000000, 100000000000, 1000000000000, 10000000000000, 100000000000000
    .quad 1000000000000000, 10000000000000000, 100000000000000000, 1000000000000000000

// 673-entry 128-bit normalized power-of-10 table for e in [-348 .. +324] (index = e + 348).
// Each entry is (lo64, hi64) of T(e) = floor(10^e * 2^(127 - floor_log2_pow10(e))).
.p2align 4
jv_pow10_tab:
    .quad 0x1732c869cd60e453, 0xfa8fd5a0081c0288  // e=-348
    .quad 0x0e7fbd42205c8eb4, 0x9c99e58405118195  // e=-347
    .quad 0x521fac92a873b261, 0xc3c05ee50655e1fa  // e=-346
    .quad 0xe6a797b752909ef9, 0xf4b0769e47eb5a78  // e=-345
    .quad 0x9028bed2939a635c, 0x98ee4a22ecf3188b  // e=-344
    .quad 0x7432ee873880fc33, 0xbf29dcaba82fdeae  // e=-343
    .quad 0x113faa2906a13b3f, 0xeef453d6923bd65a  // e=-342
    .quad 0x4ac7ca59a424c507, 0x9558b4661b6565f8  // e=-341
    .quad 0x5d79bcf00d2df649, 0xbaaee17fa23ebf76  // e=-340
    .quad 0xf4d82c2c107973dc, 0xe95a99df8ace6f53  // e=-339
    .quad 0x79071b9b8a4be869, 0x91d8a02bb6c10594  // e=-338
    .quad 0x9748e2826cdee284, 0xb64ec836a47146f9  // e=-337
    .quad 0xfd1b1b2308169b25, 0xe3e27a444d8d98b7  // e=-336
    .quad 0xfe30f0f5e50e20f7, 0x8e6d8c6ab0787f72  // e=-335
    .quad 0xbdbd2d335e51a935, 0xb208ef855c969f4f  // e=-334
    .quad 0xad2c788035e61382, 0xde8b2b66b3bc4723  // e=-333
    .quad 0x4c3bcb5021afcc31, 0x8b16fb203055ac76  // e=-332
    .quad 0xdf4abe242a1bbf3d, 0xaddcb9e83c6b1793  // e=-331
    .quad 0xd71d6dad34a2af0d, 0xd953e8624b85dd78  // e=-330
    .quad 0x8672648c40e5ad68, 0x87d4713d6f33aa6b  // e=-329
    .quad 0x680efdaf511f18c2, 0xa9c98d8ccb009506  // e=-328
    .quad 0x0212bd1b2566def2, 0xd43bf0effdc0ba48  // e=-327
    .quad 0x014bb630f7604b57, 0x84a57695fe98746d  // e=-326
    .quad 0x419ea3bd35385e2d, 0xa5ced43b7e3e9188  // e=-325
    .quad 0x52064cac828675b9, 0xcf42894a5dce35ea  // e=-324
    .quad 0x7343efebd1940993, 0x818995ce7aa0e1b2  // e=-323
    .quad 0x1014ebe6c5f90bf8, 0xa1ebfb4219491a1f  // e=-322
    .quad 0xd41a26e077774ef6, 0xca66fa129f9b60a6  // e=-321
    .quad 0x8920b098955522b4, 0xfd00b897478238d0  // e=-320
    .quad 0x55b46e5f5d5535b0, 0x9e20735e8cb16382  // e=-319
    .quad 0xeb2189f734aa831d, 0xc5a890362fddbc62  // e=-318
    .quad 0xa5e9ec7501d523e4, 0xf712b443bbd52b7b  // e=-317
    .quad 0x47b233c92125366e, 0x9a6bb0aa55653b2d  // e=-316
    .quad 0x999ec0bb696e840a, 0xc1069cd4eabe89f8  // e=-315
    .quad 0xc00670ea43ca250d, 0xf148440a256e2c76  // e=-314
    .quad 0x380406926a5e5728, 0x96cd2a865764dbca  // e=-313
    .quad 0xc605083704f5ecf2, 0xbc807527ed3e12bc  // e=-312
    .quad 0xf7864a44c633682e, 0xeba09271e88d976b  // e=-311
    .quad 0x7ab3ee6afbe0211d, 0x93445b8731587ea3  // e=-310
    .quad 0x5960ea05bad82964, 0xb8157268fdae9e4c  // e=-309
    .quad 0x6fb92487298e33bd, 0xe61acf033d1a45df  // e=-308
    .quad 0xa5d3b6d479f8e056, 0x8fd0c16206306bab  // e=-307
    .quad 0x8f48a4899877186c, 0xb3c4f1ba87bc8696  // e=-306
    .quad 0x331acdabfe94de87, 0xe0b62e2929aba83c  // e=-305
    .quad 0x9ff0c08b7f1d0b14, 0x8c71dcd9ba0b4925  // e=-304
    .quad 0x07ecf0ae5ee44dd9, 0xaf8e5410288e1b6f  // e=-303
    .quad 0xc9e82cd9f69d6150, 0xdb71e91432b1a24a  // e=-302
    .quad 0xbe311c083a225cd2, 0x892731ac9faf056e  // e=-301
    .quad 0x6dbd630a48aaf406, 0xab70fe17c79ac6ca  // e=-300
    .quad 0x092cbbccdad5b108, 0xd64d3d9db981787d  // e=-299
    .quad 0x25bbf56008c58ea5, 0x85f0468293f0eb4e  // e=-298
    .quad 0xaf2af2b80af6f24e, 0xa76c582338ed2621  // e=-297
    .quad 0x1af5af660db4aee1, 0xd1476e2c07286faa  // e=-296
    .quad 0x50d98d9fc890ed4d, 0x82cca4db847945ca  // e=-295
    .quad 0xe50ff107bab528a0, 0xa37fce126597973c  // e=-294
    .quad 0x1e53ed49a96272c8, 0xcc5fc196fefd7d0c  // e=-293
    .quad 0x25e8e89c13bb0f7a, 0xff77b1fcbebcdc4f  // e=-292
    .quad 0x77b191618c54e9ac, 0x9faacf3df73609b1  // e=-291
    .quad 0xd59df5b9ef6a2417, 0xc795830d75038c1d  // e=-290
    .quad 0x4b0573286b44ad1d, 0xf97ae3d0d2446f25  // e=-289
    .quad 0x4ee367f9430aec32, 0x9becce62836ac577  // e=-288
    .quad 0x229c41f793cda73f, 0xc2e801fb244576d5  // e=-287
    .quad 0x6b43527578c1110f, 0xf3a20279ed56d48a  // e=-286
    .quad 0x830a13896b78aaa9, 0x9845418c345644d6  // e=-285
    .quad 0x23cc986bc656d553, 0xbe5691ef416bd60c  // e=-284
    .quad 0x2cbfbe86b7ec8aa8, 0xedec366b11c6cb8f  // e=-283
    .quad 0x7bf7d71432f3d6a9, 0x94b3a202eb1c3f39  // e=-282
    .quad 0xdaf5ccd93fb0cc53, 0xb9e08a83a5e34f07  // e=-281
    .quad 0xd1b3400f8f9cff68, 0xe858ad248f5c22c9  // e=-280
    .quad 0x23100809b9c21fa1, 0x91376c36d99995be  // e=-279
    .quad 0xabd40a0c2832a78a, 0xb58547448ffffb2d  // e=-278
    .quad 0x16c90c8f323f516c, 0xe2e69915b3fff9f9  // e=-277
    .quad 0xae3da7d97f6792e3, 0x8dd01fad907ffc3b  // e=-276
    .quad 0x99cd11cfdf41779c, 0xb1442798f49ffb4a  // e=-275
    .quad 0x40405643d711d583, 0xdd95317f31c7fa1d  // e=-274
    .quad 0x482835ea666b2572, 0x8a7d3eef7f1cfc52  // e=-273
    .quad 0xda3243650005eecf, 0xad1c8eab5ee43b66  // e=-272
    .quad 0x90bed43e40076a82, 0xd863b256369d4a40  // e=-271
    .quad 0x5a7744a6e804a291, 0x873e4f75e2224e68  // e=-270
    .quad 0x711515d0a205cb36, 0xa90de3535aaae202  // e=-269
    .quad 0x0d5a5b44ca873e03, 0xd3515c2831559a83  // e=-268
    .quad 0xe858790afe9486c2, 0x8412d9991ed58091  // e=-267
    .quad 0x626e974dbe39a872, 0xa5178fff668ae0b6  // e=-266
    .quad 0xfb0a3d212dc8128f, 0xce5d73ff402d98e3  // e=-265
    .quad 0x7ce66634bc9d0b99, 0x80fa687f881c7f8e  // e=-264
    .quad 0x1c1fffc1ebc44e80, 0xa139029f6a239f72  // e=-263
    .quad 0xa327ffb266b56220, 0xc987434744ac874e  // e=-262
    .quad 0x4bf1ff9f0062baa8, 0xfbe9141915d7a922  // e=-261
    .quad 0x6f773fc3603db4a9, 0x9d71ac8fada6c9b5  // e=-260
    .quad 0xcb550fb4384d21d3, 0xc4ce17b399107c22  // e=-259
    .quad 0x7e2a53a146606a48, 0xf6019da07f549b2b  // e=-258
    .quad 0x2eda7444cbfc426d, 0x99c102844f94e0fb  // e=-257
    .quad 0xfa911155fefb5308, 0xc0314325637a1939  // e=-256
    .quad 0x793555ab7eba27ca, 0xf03d93eebc589f88  // e=-255
    .quad 0x4bc1558b2f3458de, 0x96267c7535b763b5  // e=-254
    .quad 0x9eb1aaedfb016f16, 0xbbb01b9283253ca2  // e=-253
    .quad 0x465e15a979c1cadc, 0xea9c227723ee8bcb  // e=-252
    .quad 0x0bfacd89ec191ec9, 0x92a1958a7675175f  // e=-251
    .quad 0xcef980ec671f667b, 0xb749faed14125d36  // e=-250
    .quad 0x82b7e12780e7401a, 0xe51c79a85916f484  // e=-249
    .quad 0xd1b2ecb8b0908810, 0x8f31cc0937ae58d2  // e=-248
    .quad 0x861fa7e6dcb4aa15, 0xb2fe3f0b8599ef07  // e=-247
    .quad 0x67a791e093e1d49a, 0xdfbdcece67006ac9  // e=-246
    .quad 0xe0c8bb2c5c6d24e0, 0x8bd6a141006042bd  // e=-245
    .quad 0x58fae9f773886e18, 0xaecc49914078536d  // e=-244
    .quad 0xaf39a475506a899e, 0xda7f5bf590966848  // e=-243
    .quad 0x6d8406c952429603, 0x888f99797a5e012d  // e=-242
    .quad 0xc8e5087ba6d33b83, 0xaab37fd7d8f58178  // e=-241
    .quad 0xfb1e4a9a90880a64, 0xd5605fcdcf32e1d6  // e=-240
    .quad 0x5cf2eea09a55067f, 0x855c3be0a17fcd26  // e=-239
    .quad 0xf42faa48c0ea481e, 0xa6b34ad8c9dfc06f  // e=-238
    .quad 0xf13b94daf124da26, 0xd0601d8efc57b08b  // e=-237
    .quad 0x76c53d08d6b70858, 0x823c12795db6ce57  // e=-236
    .quad 0x54768c4b0c64ca6e, 0xa2cb1717b52481ed  // e=-235
    .quad 0xa9942f5dcf7dfd09, 0xcb7ddcdda26da268  // e=-234
    .quad 0xd3f93b35435d7c4c, 0xfe5d54150b090b02  // e=-233
    .quad 0xc47bc5014a1a6daf, 0x9efa548d26e5a6e1  // e=-232
    .quad 0x359ab6419ca1091b, 0xc6b8e9b0709f109a  // e=-231
    .quad 0xc30163d203c94b62, 0xf867241c8cc6d4c0  // e=-230
    .quad 0x79e0de63425dcf1d, 0x9b407691d7fc44f8  // e=-229
    .quad 0x985915fc12f542e4, 0xc21094364dfb5636  // e=-228
    .quad 0x3e6f5b7b17b2939d, 0xf294b943e17a2bc4  // e=-227
    .quad 0xa705992ceecf9c42, 0x979cf3ca6cec5b5a  // e=-226
    .quad 0x50c6ff782a838353, 0xbd8430bd08277231  // e=-225
    .quad 0xa4f8bf5635246428, 0xece53cec4a314ebd  // e=-224
    .quad 0x871b7795e136be99, 0x940f4613ae5ed136  // e=-223
    .quad 0x28e2557b59846e3f, 0xb913179899f68584  // e=-222
    .quad 0x331aeada2fe589cf, 0xe757dd7ec07426e5  // e=-221
    .quad 0x3ff0d2c85def7621, 0x9096ea6f3848984f  // e=-220
    .quad 0x0fed077a756b53a9, 0xb4bca50b065abe63  // e=-219
    .quad 0xd3e8495912c62894, 0xe1ebce4dc7f16dfb  // e=-218
    .quad 0x64712dd7abbbd95c, 0x8d3360f09cf6e4bd  // e=-217
    .quad 0xbd8d794d96aacfb3, 0xb080392cc4349dec  // e=-216
    .quad 0xecf0d7a0fc5583a0, 0xdca04777f541c567  // e=-215
    .quad 0xf41686c49db57244, 0x89e42caaf9491b60  // e=-214
    .quad 0x311c2875c522ced5, 0xac5d37d5b79b6239  // e=-213
    .quad 0x7d633293366b828b, 0xd77485cb25823ac7  // e=-212
    .quad 0xae5dff9c02033197, 0x86a8d39ef77164bc  // e=-211
    .quad 0xd9f57f830283fdfc, 0xa8530886b54dbdeb  // e=-210
    .quad 0xd072df63c324fd7b, 0xd267caa862a12d66  // e=-209
    .quad 0x4247cb9e59f71e6d, 0x8380dea93da4bc60  // e=-208
    .quad 0x52d9be85f074e608, 0xa46116538d0deb78  // e=-207
    .quad 0x67902e276c921f8b, 0xcd795be870516656  // e=-206
    .quad 0x00ba1cd8a3db53b6, 0x806bd9714632dff6  // e=-205
    .quad 0x80e8a40eccd228a4, 0xa086cfcd97bf97f3  // e=-204
    .quad 0x6122cd128006b2cd, 0xc8a883c0fdaf7df0  // e=-203
    .quad 0x796b805720085f81, 0xfad2a4b13d1b5d6c  // e=-202
    .quad 0xcbe3303674053bb0, 0x9cc3a6eec6311a63  // e=-201
    .quad 0xbedbfc4411068a9c, 0xc3f490aa77bd60fc  // e=-200
    .quad 0xee92fb5515482d44, 0xf4f1b4d515acb93b  // e=-199
    .quad 0x751bdd152d4d1c4a, 0x991711052d8bf3c5  // e=-198
    .quad 0xd262d45a78a0635d, 0xbf5cd54678eef0b6  // e=-197
    .quad 0x86fb897116c87c34, 0xef340a98172aace4  // e=-196
    .quad 0xd45d35e6ae3d4da0, 0x9580869f0e7aac0e  // e=-195
    .quad 0x8974836059cca109, 0xbae0a846d2195712  // e=-194
    .quad 0x2bd1a438703fc94b, 0xe998d258869facd7  // e=-193
    .quad 0x7b6306a34627ddcf, 0x91ff83775423cc06  // e=-192
    .quad 0x1a3bc84c17b1d542, 0xb67f6455292cbf08  // e=-191
    .quad 0x20caba5f1d9e4a93, 0xe41f3d6a7377eeca  // e=-190
    .quad 0x547eb47b7282ee9c, 0x8e938662882af53e  // e=-189
    .quad 0xe99e619a4f23aa43, 0xb23867fb2a35b28d  // e=-188
    .quad 0x6405fa00e2ec94d4, 0xdec681f9f4c31f31  // e=-187
    .quad 0xde83bc408dd3dd04, 0x8b3c113c38f9f37e  // e=-186
    .quad 0x9624ab50b148d445, 0xae0b158b4738705e  // e=-185
    .quad 0x3badd624dd9b0957, 0xd98ddaee19068c76  // e=-184
    .quad 0xe54ca5d70a80e5d6, 0x87f8a8d4cfa417c9  // e=-183
    .quad 0x5e9fcf4ccd211f4c, 0xa9f6d30a038d1dbc  // e=-182
    .quad 0x7647c3200069671f, 0xd47487cc8470652b  // e=-181
    .quad 0x29ecd9f40041e073, 0x84c8d4dfd2c63f3b  // e=-180
    .quad 0xf468107100525890, 0xa5fb0a17c777cf09  // e=-179
    .quad 0x7182148d4066eeb4, 0xcf79cc9db955c2cc  // e=-178
    .quad 0xc6f14cd848405530, 0x81ac1fe293d599bf  // e=-177
    .quad 0xb8ada00e5a506a7c, 0xa21727db38cb002f  // e=-176
    .quad 0xa6d90811f0e4851c, 0xca9cf1d206fdc03b  // e=-175
    .quad 0x908f4a166d1da663, 0xfd442e4688bd304a  // e=-174
    .quad 0x9a598e4e043287fe, 0x9e4a9cec15763e2e  // e=-173
    .quad 0x40eff1e1853f29fd, 0xc5dd44271ad3cdba  // e=-172
    .quad 0xd12bee59e68ef47c, 0xf7549530e188c128  // e=-171
    .quad 0x82bb74f8301958ce, 0x9a94dd3e8cf578b9  // e=-170
    .quad 0xe36a52363c1faf01, 0xc13a148e3032d6e7  // e=-169
    .quad 0xdc44e6c3cb279ac1, 0xf18899b1bc3f8ca1  // e=-168
    .quad 0x29ab103a5ef8c0b9, 0x96f5600f15a7b7e5  // e=-167
    .quad 0x7415d448f6b6f0e7, 0xbcb2b812db11a5de  // e=-166
    .quad 0x111b495b3464ad21, 0xebdf661791d60f56  // e=-165
    .quad 0xcab10dd900beec34, 0x936b9fcebb25c995  // e=-164
    .quad 0x3d5d514f40eea742, 0xb84687c269ef3bfb  // e=-163
    .quad 0x0cb4a5a3112a5112, 0xe65829b3046b0afa  // e=-162
    .quad 0x47f0e785eaba72ab, 0x8ff71a0fe2c2e6dc  // e=-161
    .quad 0x59ed216765690f56, 0xb3f4e093db73a093  // e=-160
    .quad 0x306869c13ec3532c, 0xe0f218b8d25088b8  // e=-159
    .quad 0x1e414218c73a13fb, 0x8c974f7383725573  // e=-158
    .quad 0xe5d1929ef90898fa, 0xafbd2350644eeacf  // e=-157
    .quad 0xdf45f746b74abf39, 0xdbac6c247d62a583  // e=-156
    .quad 0x6b8bba8c328eb783, 0x894bc396ce5da772  // e=-155
    .quad 0x066ea92f3f326564, 0xab9eb47c81f5114f  // e=-154
    .quad 0xc80a537b0efefebd, 0xd686619ba27255a2  // e=-153
    .quad 0xbd06742ce95f5f36, 0x8613fd0145877585  // e=-152
    .quad 0x2c48113823b73704, 0xa798fc4196e952e7  // e=-151
    .quad 0xf75a15862ca504c5, 0xd17f3b51fca3a7a0  // e=-150
    .quad 0x9a984d73dbe722fb, 0x82ef85133de648c4  // e=-149
    .quad 0xc13e60d0d2e0ebba, 0xa3ab66580d5fdaf5  // e=-148
    .quad 0x318df905079926a8, 0xcc963fee10b7d1b3  // e=-147
    .quad 0xfdf17746497f7052, 0xffbbcfe994e5c61f  // e=-146
    .quad 0xfeb6ea8bedefa633, 0x9fd561f1fd0f9bd3  // e=-145
    .quad 0xfe64a52ee96b8fc0, 0xc7caba6e7c5382c8  // e=-144
    .quad 0x3dfdce7aa3c673b0, 0xf9bd690a1b68637b  // e=-143
    .quad 0x06bea10ca65c084e, 0x9c1661a651213e2d  // e=-142
    .quad 0x486e494fcff30a62, 0xc31bfa0fe5698db8  // e=-141
    .quad 0x5a89dba3c3efccfa, 0xf3e2f893dec3f126  // e=-140
    .quad 0xf89629465a75e01c, 0x986ddb5c6b3a76b7  // e=-139
    .quad 0xf6bbb397f1135823, 0xbe89523386091465  // e=-138
    .quad 0x746aa07ded582e2c, 0xee2ba6c0678b597f  // e=-137
    .quad 0xa8c2a44eb4571cdc, 0x94db483840b717ef  // e=-136
    .quad 0x92f34d62616ce413, 0xba121a4650e4ddeb  // e=-135
    .quad 0x77b020baf9c81d17, 0xe896a0d7e51e1566  // e=-134
    .quad 0x0ace1474dc1d122e, 0x915e2486ef32cd60  // e=-133
    .quad 0x0d819992132456ba, 0xb5b5ada8aaff80b8  // e=-132
    .quad 0x10e1fff697ed6c69, 0xe3231912d5bf60e6  // e=-131
    .quad 0xca8d3ffa1ef463c1, 0x8df5efabc5979c8f  // e=-130
    .quad 0xbd308ff8a6b17cb2, 0xb1736b96b6fd83b3  // e=-129
    .quad 0xac7cb3f6d05ddbde, 0xddd0467c64bce4a0  // e=-128
    .quad 0x6bcdf07a423aa96b, 0x8aa22c0dbef60ee4  // e=-127
    .quad 0x86c16c98d2c953c6, 0xad4ab7112eb3929d  // e=-126
    .quad 0xe871c7bf077ba8b7, 0xd89d64d57a607744  // e=-125
    .quad 0x11471cd764ad4972, 0x87625f056c7c4a8b  // e=-124
    .quad 0xd598e40d3dd89bcf, 0xa93af6c6c79b5d2d  // e=-123
    .quad 0x4aff1d108d4ec2c3, 0xd389b47879823479  // e=-122
    .quad 0xcedf722a585139ba, 0x843610cb4bf160cb  // e=-121
    .quad 0xc2974eb4ee658828, 0xa54394fe1eedb8fe  // e=-120
    .quad 0x733d226229feea32, 0xce947a3da6a9273e  // e=-119
    .quad 0x0806357d5a3f525f, 0x811ccc668829b887  // e=-118
    .quad 0xca07c2dcb0cf26f7, 0xa163ff802a3426a8  // e=-117
    .quad 0xfc89b393dd02f0b5, 0xc9bcff6034c13052  // e=-116
    .quad 0xbbac2078d443ace2, 0xfc2c3f3841f17c67  // e=-115
    .quad 0xd54b944b84aa4c0d, 0x9d9ba7832936edc0  // e=-114
    .quad 0x0a9e795e65d4df11, 0xc5029163f384a931  // e=-113
    .quad 0x4d4617b5ff4a16d5, 0xf64335bcf065d37d  // e=-112
    .quad 0x504bced1bf8e4e45, 0x99ea0196163fa42e  // e=-111
    .quad 0xe45ec2862f71e1d6, 0xc06481fb9bcf8d39  // e=-110
    .quad 0x5d767327bb4e5a4c, 0xf07da27a82c37088  // e=-109
    .quad 0x3a6a07f8d510f86f, 0x964e858c91ba2655  // e=-108
    .quad 0x890489f70a55368b, 0xbbe226efb628afea  // e=-107
    .quad 0x2b45ac74ccea842e, 0xeadab0aba3b2dbe5  // e=-106
    .quad 0x3b0b8bc90012929d, 0x92c8ae6b464fc96f  // e=-105
    .quad 0x09ce6ebb40173744, 0xb77ada0617e3bbcb  // e=-104
    .quad 0xcc420a6a101d0515, 0xe55990879ddcaabd  // e=-103
    .quad 0x9fa946824a12232d, 0x8f57fa54c2a9eab6  // e=-102
    .quad 0x47939822dc96abf9, 0xb32df8e9f3546564  // e=-101
    .quad 0x59787e2b93bc56f7, 0xdff9772470297ebd  // e=-100
    .quad 0x57eb4edb3c55b65a, 0x8bfbea76c619ef36  // e=-99
    .quad 0xede622920b6b23f1, 0xaefae51477a06b03  // e=-98
    .quad 0xe95fab368e45eced, 0xdab99e59958885c4  // e=-97
    .quad 0x11dbcb0218ebb414, 0x88b402f7fd75539b  // e=-96
    .quad 0xd652bdc29f26a119, 0xaae103b5fcd2a881  // e=-95
    .quad 0x4be76d3346f0495f, 0xd59944a37c0752a2  // e=-94
    .quad 0x6f70a4400c562ddb, 0x857fcae62d8493a5  // e=-93
    .quad 0xcb4ccd500f6bb952, 0xa6dfbd9fb8e5b88e  // e=-92
    .quad 0x7e2000a41346a7a7, 0xd097ad07a71f26b2  // e=-91
    .quad 0x8ed400668c0c28c8, 0x825ecc24c873782f  // e=-90
    .quad 0x728900802f0f32fa, 0xa2f67f2dfa90563b  // e=-89
    .quad 0x4f2b40a03ad2ffb9, 0xcbb41ef979346bca  // e=-88
    .quad 0xe2f610c84987bfa8, 0xfea126b7d78186bc  // e=-87
    .quad 0x0dd9ca7d2df4d7c9, 0x9f24b832e6b0f436  // e=-86
    .quad 0x91503d1c79720dbb, 0xc6ede63fa05d3143  // e=-85
    .quad 0x75a44c6397ce912a, 0xf8a95fcf88747d94  // e=-84
    .quad 0xc986afbe3ee11aba, 0x9b69dbe1b548ce7c  // e=-83
    .quad 0xfbe85badce996168, 0xc24452da229b021b  // e=-82
    .quad 0xfae27299423fb9c3, 0xf2d56790ab41c2a2  // e=-81
    .quad 0xdccd879fc967d41a, 0x97c560ba6b0919a5  // e=-80
    .quad 0x5400e987bbc1c920, 0xbdb6b8e905cb600f  // e=-79
    .quad 0x290123e9aab23b68, 0xed246723473e3813  // e=-78
    .quad 0xf9a0b6720aaf6521, 0x9436c0760c86e30b  // e=-77
    .quad 0xf808e40e8d5b3e69, 0xb94470938fa89bce  // e=-76
    .quad 0xb60b1d1230b20e04, 0xe7958cb87392c2c2  // e=-75
    .quad 0xb1c6f22b5e6f48c2, 0x90bd77f3483bb9b9  // e=-74
    .quad 0x1e38aeb6360b1af3, 0xb4ecd5f01a4aa828  // e=-73
    .quad 0x25c6da63c38de1b0, 0xe2280b6c20dd5232  // e=-72
    .quad 0x579c487e5a38ad0e, 0x8d590723948a535f  // e=-71
    .quad 0x2d835a9df0c6d851, 0xb0af48ec79ace837  // e=-70
    .quad 0xf8e431456cf88e65, 0xdcdb1b2798182244  // e=-69
    .quad 0x1b8e9ecb641b58ff, 0x8a08f0f8bf0f156b  // e=-68
    .quad 0xe272467e3d222f3f, 0xac8b2d36eed2dac5  // e=-67
    .quad 0x5b0ed81dcc6abb0f, 0xd7adf884aa879177  // e=-66
    .quad 0x98e947129fc2b4e9, 0x86ccbb52ea94baea  // e=-65
    .quad 0x3f2398d747b36224, 0xa87fea27a539e9a5  // e=-64
    .quad 0x8eec7f0d19a03aad, 0xd29fe4b18e88640e  // e=-63
    .quad 0x1953cf68300424ac, 0x83a3eeeef9153e89  // e=-62
    .quad 0x5fa8c3423c052dd7, 0xa48ceaaab75a8e2b  // e=-61
    .quad 0x3792f412cb06794d, 0xcdb02555653131b6  // e=-60
    .quad 0xe2bbd88bbee40bd0, 0x808e17555f3ebf11  // e=-59
    .quad 0x5b6aceaeae9d0ec4, 0xa0b19d2ab70e6ed6  // e=-58
    .quad 0xf245825a5a445275, 0xc8de047564d20a8b  // e=-57
    .quad 0xeed6e2f0f0d56712, 0xfb158592be068d2e  // e=-56
    .quad 0x55464dd69685606b, 0x9ced737bb6c4183d  // e=-55
    .quad 0xaa97e14c3c26b886, 0xc428d05aa4751e4c  // e=-54
    .quad 0xd53dd99f4b3066a8, 0xf53304714d9265df  // e=-53
    .quad 0xe546a8038efe4029, 0x993fe2c6d07b7fab  // e=-52
    .quad 0xde98520472bdd033, 0xbf8fdb78849a5f96  // e=-51
    .quad 0x963e66858f6d4440, 0xef73d256a5c0f77c  // e=-50
    .quad 0xdde7001379a44aa8, 0x95a8637627989aad  // e=-49
    .quad 0x5560c018580d5d52, 0xbb127c53b17ec159  // e=-48
    .quad 0xaab8f01e6e10b4a6, 0xe9d71b689dde71af  // e=-47
    .quad 0xcab3961304ca70e8, 0x9226712162ab070d  // e=-46
    .quad 0x3d607b97c5fd0d22, 0xb6b00d69bb55c8d1  // e=-45
    .quad 0x8cb89a7db77c506a, 0xe45c10c42a2b3b05  // e=-44
    .quad 0x77f3608e92adb242, 0x8eb98a7a9a5b04e3  // e=-43
    .quad 0x55f038b237591ed3, 0xb267ed1940f1c61c  // e=-42
    .quad 0x6b6c46dec52f6688, 0xdf01e85f912e37a3  // e=-41
    .quad 0x2323ac4b3b3da015, 0x8b61313bbabce2c6  // e=-40
    .quad 0xabec975e0a0d081a, 0xae397d8aa96c1b77  // e=-39
    .quad 0x96e7bd358c904a21, 0xd9c7dced53c72255  // e=-38
    .quad 0x7e50d64177da2e54, 0x881cea14545c7575  // e=-37
    .quad 0xdde50bd1d5d0b9e9, 0xaa242499697392d2  // e=-36
    .quad 0x955e4ec64b44e864, 0xd4ad2dbfc3d07787  // e=-35
    .quad 0xbd5af13bef0b113e, 0x84ec3c97da624ab4  // e=-34
    .quad 0xecb1ad8aeacdd58e, 0xa6274bbdd0fadd61  // e=-33
    .quad 0x67de18eda5814af2, 0xcfb11ead453994ba  // e=-32
    .quad 0x80eacf948770ced7, 0x81ceb32c4b43fcf4  // e=-31
    .quad 0xa1258379a94d028d, 0xa2425ff75e14fc31  // e=-30
    .quad 0x096ee45813a04330, 0xcad2f7f5359a3b3e  // e=-29
    .quad 0x8bca9d6e188853fc, 0xfd87b5f28300ca0d  // e=-28
    .quad 0x775ea264cf55347d, 0x9e74d1b791e07e48  // e=-27
    .quad 0x95364afe032a819d, 0xc612062576589dda  // e=-26
    .quad 0x3a83ddbd83f52204, 0xf79687aed3eec551  // e=-25
    .quad 0xc4926a9672793542, 0x9abe14cd44753b52  // e=-24
    .quad 0x75b7053c0f178293, 0xc16d9a0095928a27  // e=-23
    .quad 0x5324c68b12dd6338, 0xf1c90080baf72cb1  // e=-22
    .quad 0xd3f6fc16ebca5e03, 0x971da05074da7bee  // e=-21
    .quad 0x88f4bb1ca6bcf584, 0xbce5086492111aea  // e=-20
    .quad 0x2b31e9e3d06c32e5, 0xec1e4a7db69561a5  // e=-19
    .quad 0x3aff322e62439fcf, 0x9392ee8e921d5d07  // e=-18
    .quad 0x09befeb9fad487c2, 0xb877aa3236a4b449  // e=-17
    .quad 0x4c2ebe687989a9b3, 0xe69594bec44de15b  // e=-16
    .quad 0x0f9d37014bf60a10, 0x901d7cf73ab0acd9  // e=-15
    .quad 0x538484c19ef38c94, 0xb424dc35095cd80f  // e=-14
    .quad 0x2865a5f206b06fb9, 0xe12e13424bb40e13  // e=-13
    .quad 0xf93f87b7442e45d3, 0x8cbccc096f5088cb  // e=-12
    .quad 0xf78f69a51539d748, 0xafebff0bcb24aafe  // e=-11
    .quad 0xb573440e5a884d1b, 0xdbe6fecebdedd5be  // e=-10
    .quad 0x31680a88f8953030, 0x89705f4136b4a597  // e=-9
    .quad 0xfdc20d2b36ba7c3d, 0xabcc77118461cefc  // e=-8
    .quad 0x3d32907604691b4c, 0xd6bf94d5e57a42bc  // e=-7
    .quad 0xa63f9a49c2c1b10f, 0x8637bd05af6c69b5  // e=-6
    .quad 0x0fcf80dc33721d53, 0xa7c5ac471b478423  // e=-5
    .quad 0xd3c36113404ea4a8, 0xd1b71758e219652b  // e=-4
    .quad 0x645a1cac083126e9, 0x83126e978d4fdf3b  // e=-3
    .quad 0x3d70a3d70a3d70a3, 0xa3d70a3d70a3d70a  // e=-2
    .quad 0xcccccccccccccccc, 0xcccccccccccccccc  // e=-1
    .quad 0x0000000000000000, 0x8000000000000000  // e=0
    .quad 0x0000000000000000, 0xa000000000000000  // e=1
    .quad 0x0000000000000000, 0xc800000000000000  // e=2
    .quad 0x0000000000000000, 0xfa00000000000000  // e=3
    .quad 0x0000000000000000, 0x9c40000000000000  // e=4
    .quad 0x0000000000000000, 0xc350000000000000  // e=5
    .quad 0x0000000000000000, 0xf424000000000000  // e=6
    .quad 0x0000000000000000, 0x9896800000000000  // e=7
    .quad 0x0000000000000000, 0xbebc200000000000  // e=8
    .quad 0x0000000000000000, 0xee6b280000000000  // e=9
    .quad 0x0000000000000000, 0x9502f90000000000  // e=10
    .quad 0x0000000000000000, 0xba43b74000000000  // e=11
    .quad 0x0000000000000000, 0xe8d4a51000000000  // e=12
    .quad 0x0000000000000000, 0x9184e72a00000000  // e=13
    .quad 0x0000000000000000, 0xb5e620f480000000  // e=14
    .quad 0x0000000000000000, 0xe35fa931a0000000  // e=15
    .quad 0x0000000000000000, 0x8e1bc9bf04000000  // e=16
    .quad 0x0000000000000000, 0xb1a2bc2ec5000000  // e=17
    .quad 0x0000000000000000, 0xde0b6b3a76400000  // e=18
    .quad 0x0000000000000000, 0x8ac7230489e80000  // e=19
    .quad 0x0000000000000000, 0xad78ebc5ac620000  // e=20
    .quad 0x0000000000000000, 0xd8d726b7177a8000  // e=21
    .quad 0x0000000000000000, 0x878678326eac9000  // e=22
    .quad 0x0000000000000000, 0xa968163f0a57b400  // e=23
    .quad 0x0000000000000000, 0xd3c21bcecceda100  // e=24
    .quad 0x0000000000000000, 0x84595161401484a0  // e=25
    .quad 0x0000000000000000, 0xa56fa5b99019a5c8  // e=26
    .quad 0x0000000000000000, 0xcecb8f27f4200f3a  // e=27
    .quad 0x4000000000000000, 0x813f3978f8940984  // e=28
    .quad 0x5000000000000000, 0xa18f07d736b90be5  // e=29
    .quad 0xa400000000000000, 0xc9f2c9cd04674ede  // e=30
    .quad 0x4d00000000000000, 0xfc6f7c4045812296  // e=31
    .quad 0xf020000000000000, 0x9dc5ada82b70b59d  // e=32
    .quad 0x6c28000000000000, 0xc5371912364ce305  // e=33
    .quad 0xc732000000000000, 0xf684df56c3e01bc6  // e=34
    .quad 0x3c7f400000000000, 0x9a130b963a6c115c  // e=35
    .quad 0x4b9f100000000000, 0xc097ce7bc90715b3  // e=36
    .quad 0x1e86d40000000000, 0xf0bdc21abb48db20  // e=37
    .quad 0x1314448000000000, 0x96769950b50d88f4  // e=38
    .quad 0x17d955a000000000, 0xbc143fa4e250eb31  // e=39
    .quad 0x5dcfab0800000000, 0xeb194f8e1ae525fd  // e=40
    .quad 0x5aa1cae500000000, 0x92efd1b8d0cf37be  // e=41
    .quad 0xf14a3d9e40000000, 0xb7abc627050305ad  // e=42
    .quad 0x6d9ccd05d0000000, 0xe596b7b0c643c719  // e=43
    .quad 0xe4820023a2000000, 0x8f7e32ce7bea5c6f  // e=44
    .quad 0xdda2802c8a800000, 0xb35dbf821ae4f38b  // e=45
    .quad 0xd50b2037ad200000, 0xe0352f62a19e306e  // e=46
    .quad 0x4526f422cc340000, 0x8c213d9da502de45  // e=47
    .quad 0x9670b12b7f410000, 0xaf298d050e4395d6  // e=48
    .quad 0x3c0cdd765f114000, 0xdaf3f04651d47b4c  // e=49
    .quad 0xa5880a69fb6ac800, 0x88d8762bf324cd0f  // e=50
    .quad 0x8eea0d047a457a00, 0xab0e93b6efee0053  // e=51
    .quad 0x72a4904598d6d880, 0xd5d238a4abe98068  // e=52
    .quad 0x47a6da2b7f864750, 0x85a36366eb71f041  // e=53
    .quad 0x999090b65f67d924, 0xa70c3c40a64e6c51  // e=54
    .quad 0xfff4b4e3f741cf6d, 0xd0cf4b50cfe20765  // e=55
    .quad 0xbff8f10e7a8921a4, 0x82818f1281ed449f  // e=56
    .quad 0xaff72d52192b6a0d, 0xa321f2d7226895c7  // e=57
    .quad 0x9bf4f8a69f764490, 0xcbea6f8ceb02bb39  // e=58
    .quad 0x02f236d04753d5b4, 0xfee50b7025c36a08  // e=59
    .quad 0x01d762422c946590, 0x9f4f2726179a2245  // e=60
    .quad 0x424d3ad2b7b97ef5, 0xc722f0ef9d80aad6  // e=61
    .quad 0xd2e0898765a7deb2, 0xf8ebad2b84e0d58b  // e=62
    .quad 0x63cc55f49f88eb2f, 0x9b934c3b330c8577  // e=63
    .quad 0x3cbf6b71c76b25fb, 0xc2781f49ffcfa6d5  // e=64
    .quad 0x8bef464e3945ef7a, 0xf316271c7fc3908a  // e=65
    .quad 0x97758bf0e3cbb5ac, 0x97edd871cfda3a56  // e=66
    .quad 0x3d52eeed1cbea317, 0xbde94e8e43d0c8ec  // e=67
    .quad 0x4ca7aaa863ee4bdd, 0xed63a231d4c4fb27  // e=68
    .quad 0x8fe8caa93e74ef6a, 0x945e455f24fb1cf8  // e=69
    .quad 0xb3e2fd538e122b44, 0xb975d6b6ee39e436  // e=70
    .quad 0x60dbbca87196b616, 0xe7d34c64a9c85d44  // e=71
    .quad 0xbc8955e946fe31cd, 0x90e40fbeea1d3a4a  // e=72
    .quad 0x6babab6398bdbe41, 0xb51d13aea4a488dd  // e=73
    .quad 0xc696963c7eed2dd1, 0xe264589a4dcdab14  // e=74
    .quad 0xfc1e1de5cf543ca2, 0x8d7eb76070a08aec  // e=75
    .quad 0x3b25a55f43294bcb, 0xb0de65388cc8ada8  // e=76
    .quad 0x49ef0eb713f39ebe, 0xdd15fe86affad912  // e=77
    .quad 0x6e3569326c784337, 0x8a2dbf142dfcc7ab  // e=78
    .quad 0x49c2c37f07965404, 0xacb92ed9397bf996  // e=79
    .quad 0xdc33745ec97be906, 0xd7e77a8f87daf7fb  // e=80
    .quad 0x69a028bb3ded71a3, 0x86f0ac99b4e8dafd  // e=81
    .quad 0xc40832ea0d68ce0c, 0xa8acd7c0222311bc  // e=82
    .quad 0xf50a3fa490c30190, 0xd2d80db02aabd62b  // e=83
    .quad 0x792667c6da79e0fa, 0x83c7088e1aab65db  // e=84
    .quad 0x577001b891185938, 0xa4b8cab1a1563f52  // e=85
    .quad 0xed4c0226b55e6f86, 0xcde6fd5e09abcf26  // e=86
    .quad 0x544f8158315b05b4, 0x80b05e5ac60b6178  // e=87
    .quad 0x696361ae3db1c721, 0xa0dc75f1778e39d6  // e=88
    .quad 0x03bc3a19cd1e38e9, 0xc913936dd571c84c  // e=89
    .quad 0x04ab48a04065c723, 0xfb5878494ace3a5f  // e=90
    .quad 0x62eb0d64283f9c76, 0x9d174b2dcec0e47b  // e=91
    .quad 0x3ba5d0bd324f8394, 0xc45d1df942711d9a  // e=92
    .quad 0xca8f44ec7ee36479, 0xf5746577930d6500  // e=93
    .quad 0x7e998b13cf4e1ecb, 0x9968bf6abbe85f20  // e=94
    .quad 0x9e3fedd8c321a67e, 0xbfc2ef456ae276e8  // e=95
    .quad 0xc5cfe94ef3ea101e, 0xefb3ab16c59b14a2  // e=96
    .quad 0xbba1f1d158724a12, 0x95d04aee3b80ece5  // e=97
    .quad 0x2a8a6e45ae8edc97, 0xbb445da9ca61281f  // e=98
    .quad 0xf52d09d71a3293bd, 0xea1575143cf97226  // e=99
    .quad 0x593c2626705f9c56, 0x924d692ca61be758  // e=100
    .quad 0x6f8b2fb00c77836c, 0xb6e0c377cfa2e12e  // e=101
    .quad 0x0b6dfb9c0f956447, 0xe498f455c38b997a  // e=102
    .quad 0x4724bd4189bd5eac, 0x8edf98b59a373fec  // e=103
    .quad 0x58edec91ec2cb657, 0xb2977ee300c50fe7  // e=104
    .quad 0x2f2967b66737e3ed, 0xdf3d5e9bc0f653e1  // e=105
    .quad 0xbd79e0d20082ee74, 0x8b865b215899f46c  // e=106
    .quad 0xecd8590680a3aa11, 0xae67f1e9aec07187  // e=107
    .quad 0xe80e6f4820cc9495, 0xda01ee641a708de9  // e=108
    .quad 0x3109058d147fdcdd, 0x884134fe908658b2  // e=109
    .quad 0xbd4b46f0599fd415, 0xaa51823e34a7eede  // e=110
    .quad 0x6c9e18ac7007c91a, 0xd4e5e2cdc1d1ea96  // e=111
    .quad 0x03e2cf6bc604ddb0, 0x850fadc09923329e  // e=112
    .quad 0x84db8346b786151c, 0xa6539930bf6bff45  // e=113
    .quad 0xe612641865679a63, 0xcfe87f7cef46ff16  // e=114
    .quad 0x4fcb7e8f3f60c07e, 0x81f14fae158c5f6e  // e=115
    .quad 0xe3be5e330f38f09d, 0xa26da3999aef7749  // e=116
    .quad 0x5cadf5bfd3072cc5, 0xcb090c8001ab551c  // e=117
    .quad 0x73d9732fc7c8f7f6, 0xfdcb4fa002162a63  // e=118
    .quad 0x2867e7fddcdd9afa, 0x9e9f11c4014dda7e  // e=119
    .quad 0xb281e1fd541501b8, 0xc646d63501a1511d  // e=120
    .quad 0x1f225a7ca91a4226, 0xf7d88bc24209a565  // e=121
    .quad 0x3375788de9b06958, 0x9ae757596946075f  // e=122
    .quad 0x0052d6b1641c83ae, 0xc1a12d2fc3978937  // e=123
    .quad 0xc0678c5dbd23a49a, 0xf209787bb47d6b84  // e=124
    .quad 0xf840b7ba963646e0, 0x9745eb4d50ce6332  // e=125
    .quad 0xb650e5a93bc3d898, 0xbd176620a501fbff  // e=126
    .quad 0xa3e51f138ab4cebe, 0xec5d3fa8ce427aff  // e=127
    .quad 0xc66f336c36b10137, 0x93ba47c980e98cdf  // e=128
    .quad 0xb80b0047445d4184, 0xb8a8d9bbe123f017  // e=129
    .quad 0xa60dc059157491e5, 0xe6d3102ad96cec1d  // e=130
    .quad 0x87c89837ad68db2f, 0x9043ea1ac7e41392  // e=131
    .quad 0x29babe4598c311fb, 0xb454e4a179dd1877  // e=132
    .quad 0xf4296dd6fef3d67a, 0xe16a1dc9d8545e94  // e=133
    .quad 0x1899e4a65f58660c, 0x8ce2529e2734bb1d  // e=134
    .quad 0x5ec05dcff72e7f8f, 0xb01ae745b101e9e4  // e=135
    .quad 0x76707543f4fa1f73, 0xdc21a1171d42645d  // e=136
    .quad 0x6a06494a791c53a8, 0x899504ae72497eba  // e=137
    .quad 0x0487db9d17636892, 0xabfa45da0edbde69  // e=138
    .quad 0x45a9d2845d3c42b6, 0xd6f8d7509292d603  // e=139
    .quad 0x0b8a2392ba45a9b2, 0x865b86925b9bc5c2  // e=140
    .quad 0x8e6cac7768d7141e, 0xa7f26836f282b732  // e=141
    .quad 0x3207d795430cd926, 0xd1ef0244af2364ff  // e=142
    .quad 0x7f44e6bd49e807b8, 0x8335616aed761f1f  // e=143
    .quad 0x5f16206c9c6209a6, 0xa402b9c5a8d3a6e7  // e=144
    .quad 0x36dba887c37a8c0f, 0xcd036837130890a1  // e=145
    .quad 0xc2494954da2c9789, 0x802221226be55a64  // e=146
    .quad 0xf2db9baa10b7bd6c, 0xa02aa96b06deb0fd  // e=147
    .quad 0x6f92829494e5acc7, 0xc83553c5c8965d3d  // e=148
    .quad 0xcb772339ba1f17f9, 0xfa42a8b73abbf48c  // e=149
    .quad 0xff2a760414536efb, 0x9c69a97284b578d7  // e=150
    .quad 0xfef5138519684aba, 0xc38413cf25e2d70d  // e=151
    .quad 0x7eb258665fc25d69, 0xf46518c2ef5b8cd1  // e=152
    .quad 0xef2f773ffbd97a61, 0x98bf2f79d5993802  // e=153
    .quad 0xaafb550ffacfd8fa, 0xbeeefb584aff8603  // e=154
    .quad 0x95ba2a53f983cf38, 0xeeaaba2e5dbf6784  // e=155
    .quad 0xdd945a747bf26183, 0x952ab45cfa97a0b2  // e=156
    .quad 0x94f971119aeef9e4, 0xba756174393d88df  // e=157
    .quad 0x7a37cd5601aab85d, 0xe912b9d1478ceb17  // e=158
    .quad 0xac62e055c10ab33a, 0x91abb422ccb812ee  // e=159
    .quad 0x577b986b314d6009, 0xb616a12b7fe617aa  // e=160
    .quad 0xed5a7e85fda0b80b, 0xe39c49765fdf9d94  // e=161
    .quad 0x14588f13be847307, 0x8e41ade9fbebc27d  // e=162
    .quad 0x596eb2d8ae258fc8, 0xb1d219647ae6b31c  // e=163
    .quad 0x6fca5f8ed9aef3bb, 0xde469fbd99a05fe3  // e=164
    .quad 0x25de7bb9480d5854, 0x8aec23d680043bee  // e=165
    .quad 0xaf561aa79a10ae6a, 0xada72ccc20054ae9  // e=166
    .quad 0x1b2ba1518094da04, 0xd910f7ff28069da4  // e=167
    .quad 0x90fb44d2f05d0842, 0x87aa9aff79042286  // e=168
    .quad 0x353a1607ac744a53, 0xa99541bf57452b28  // e=169
    .quad 0x42889b8997915ce8, 0xd3fa922f2d1675f2  // e=170
    .quad 0x69956135febada11, 0x847c9b5d7c2e09b7  // e=171
    .quad 0x43fab9837e699095, 0xa59bc234db398c25  // e=172
    .quad 0x94f967e45e03f4bb, 0xcf02b2c21207ef2e  // e=173
    .quad 0x1d1be0eebac278f5, 0x8161afb94b44f57d  // e=174
    .quad 0x6462d92a69731732, 0xa1ba1ba79e1632dc  // e=175
    .quad 0x7d7b8f7503cfdcfe, 0xca28a291859bbf93  // e=176
    .quad 0x5cda735244c3d43e, 0xfcb2cb35e702af78  // e=177
    .quad 0x3a0888136afa64a7, 0x9defbf01b061adab  // e=178
    .quad 0x088aaa1845b8fdd0, 0xc56baec21c7a1916  // e=179
    .quad 0x8aad549e57273d45, 0xf6c69a72a3989f5b  // e=180
    .quad 0x36ac54e2f678864b, 0x9a3c2087a63f6399  // e=181
    .quad 0x84576a1bb416a7dd, 0xc0cb28a98fcf3c7f  // e=182
    .quad 0x656d44a2a11c51d5, 0xf0fdf2d3f3c30b9f  // e=183
    .quad 0x9f644ae5a4b1b325, 0x969eb7c47859e743  // e=184
    .quad 0x873d5d9f0dde1fee, 0xbc4665b596706114  // e=185
    .quad 0xa90cb506d155a7ea, 0xeb57ff22fc0c7959  // e=186
    .quad 0x09a7f12442d588f2, 0x9316ff75dd87cbd8  // e=187
    .quad 0x0c11ed6d538aeb2f, 0xb7dcbf5354e9bece  // e=188
    .quad 0x8f1668c8a86da5fa, 0xe5d3ef282a242e81  // e=189
    .quad 0xf96e017d694487bc, 0x8fa475791a569d10  // e=190
    .quad 0x37c981dcc395a9ac, 0xb38d92d760ec4455  // e=191
    .quad 0x85bbe253f47b1417, 0xe070f78d3927556a  // e=192
    .quad 0x93956d7478ccec8e, 0x8c469ab843b89562  // e=193
    .quad 0x387ac8d1970027b2, 0xaf58416654a6babb  // e=194
    .quad 0x06997b05fcc0319e, 0xdb2e51bfe9d0696a  // e=195
    .quad 0x441fece3bdf81f03, 0x88fcf317f22241e2  // e=196
    .quad 0xd527e81cad7626c3, 0xab3c2fddeeaad25a  // e=197
    .quad 0x8a71e223d8d3b074, 0xd60b3bd56a5586f1  // e=198
    .quad 0xf6872d5667844e49, 0x85c7056562757456  // e=199
    .quad 0xb428f8ac016561db, 0xa738c6bebb12d16c  // e=200
    .quad 0xe13336d701beba52, 0xd106f86e69d785c7  // e=201
    .quad 0xecc0024661173473, 0x82a45b450226b39c  // e=202
    .quad 0x27f002d7f95d0190, 0xa34d721642b06084  // e=203
    .quad 0x31ec038df7b441f4, 0xcc20ce9bd35c78a5  // e=204
    .quad 0x7e67047175a15271, 0xff290242c83396ce  // e=205
    .quad 0x0f0062c6e984d386, 0x9f79a169bd203e41  // e=206
    .quad 0x52c07b78a3e60868, 0xc75809c42c684dd1  // e=207
    .quad 0xa7709a56ccdf8a82, 0xf92e0c3537826145  // e=208
    .quad 0x88a66076400bb691, 0x9bbcc7a142b17ccb  // e=209
    .quad 0x6acff893d00ea435, 0xc2abf989935ddbfe  // e=210
    .quad 0x0583f6b8c4124d43, 0xf356f7ebf83552fe  // e=211
    .quad 0xc3727a337a8b704a, 0x98165af37b2153de  // e=212
    .quad 0x744f18c0592e4c5c, 0xbe1bf1b059e9a8d6  // e=213
    .quad 0x1162def06f79df73, 0xeda2ee1c7064130c  // e=214
    .quad 0x8addcb5645ac2ba8, 0x9485d4d1c63e8be7  // e=215
    .quad 0x6d953e2bd7173692, 0xb9a74a0637ce2ee1  // e=216
    .quad 0xc8fa8db6ccdd0437, 0xe8111c87c5c1ba99  // e=217
    .quad 0x1d9c9892400a22a2, 0x910ab1d4db9914a0  // e=218
    .quad 0x2503beb6d00cab4b, 0xb54d5e4a127f59c8  // e=219
    .quad 0x2e44ae64840fd61d, 0xe2a0b5dc971f303a  // e=220
    .quad 0x5ceaecfed289e5d2, 0x8da471a9de737e24  // e=221
    .quad 0x7425a83e872c5f47, 0xb10d8e1456105dad  // e=222
    .quad 0xd12f124e28f77719, 0xdd50f1996b947518  // e=223
    .quad 0x82bd6b70d99aaa6f, 0x8a5296ffe33cc92f  // e=224
    .quad 0x636cc64d1001550b, 0xace73cbfdc0bfb7b  // e=225
    .quad 0x3c47f7e05401aa4e, 0xd8210befd30efa5a  // e=226
    .quad 0x65acfaec34810a71, 0x8714a775e3e95c78  // e=227
    .quad 0x7f1839a741a14d0d, 0xa8d9d1535ce3b396  // e=228
    .quad 0x1ede48111209a050, 0xd31045a8341ca07c  // e=229
    .quad 0x934aed0aab460432, 0x83ea2b892091e44d  // e=230
    .quad 0xf81da84d5617853f, 0xa4e4b66b68b65d60  // e=231
    .quad 0x36251260ab9d668e, 0xce1de40642e3f4b9  // e=232
    .quad 0xc1d72b7c6b426019, 0x80d2ae83e9ce78f3  // e=233
    .quad 0xb24cf65b8612f81f, 0xa1075a24e4421730  // e=234
    .quad 0xdee033f26797b627, 0xc94930ae1d529cfc  // e=235
    .quad 0x169840ef017da3b1, 0xfb9b7cd9a4a7443c  // e=236
    .quad 0x8e1f289560ee864e, 0x9d412e0806e88aa5  // e=237
    .quad 0xf1a6f2bab92a27e2, 0xc491798a08a2ad4e  // e=238
    .quad 0xae10af696774b1db, 0xf5b5d7ec8acb58a2  // e=239
    .quad 0xacca6da1e0a8ef29, 0x9991a6f3d6bf1765  // e=240
    .quad 0x17fd090a58d32af3, 0xbff610b0cc6edd3f  // e=241
    .quad 0xddfc4b4cef07f5b0, 0xeff394dcff8a948e  // e=242
    .quad 0x4abdaf101564f98e, 0x95f83d0a1fb69cd9  // e=243
    .quad 0x9d6d1ad41abe37f1, 0xbb764c4ca7a4440f  // e=244
    .quad 0x84c86189216dc5ed, 0xea53df5fd18d5513  // e=245
    .quad 0x32fd3cf5b4e49bb4, 0x92746b9be2f8552c  // e=246
    .quad 0x3fbc8c33221dc2a1, 0xb7118682dbb66a77  // e=247
    .quad 0x0fabaf3feaa5334a, 0xe4d5e82392a40515  // e=248
    .quad 0x29cb4d87f2a7400e, 0x8f05b1163ba6832d  // e=249
    .quad 0x743e20e9ef511012, 0xb2c71d5bca9023f8  // e=250
    .quad 0x914da9246b255416, 0xdf78e4b2bd342cf6  // e=251
    .quad 0x1ad089b6c2f7548e, 0x8bab8eefb6409c1a  // e=252
    .quad 0xa184ac2473b529b1, 0xae9672aba3d0c320  // e=253
    .quad 0xc9e5d72d90a2741e, 0xda3c0f568cc4f3e8  // e=254
    .quad 0x7e2fa67c7a658892, 0x8865899617fb1871  // e=255
    .quad 0xddbb901b98feeab7, 0xaa7eebfb9df9de8d  // e=256
    .quad 0x552a74227f3ea565, 0xd51ea6fa85785631  // e=257
    .quad 0xd53a88958f87275f, 0x8533285c936b35de  // e=258
    .quad 0x8a892abaf368f137, 0xa67ff273b8460356  // e=259
    .quad 0x2d2b7569b0432d85, 0xd01fef10a657842c  // e=260
    .quad 0x9c3b29620e29fc73, 0x8213f56a67f6b29b  // e=261
    .quad 0x8349f3ba91b47b8f, 0xa298f2c501f45f42  // e=262
    .quad 0x241c70a936219a73, 0xcb3f2f7642717713  // e=263
    .quad 0xed238cd383aa0110, 0xfe0efb53d30dd4d7  // e=264
    .quad 0xf4363804324a40aa, 0x9ec95d1463e8a506  // e=265
    .quad 0xb143c6053edcd0d5, 0xc67bb4597ce2ce48  // e=266
    .quad 0xdd94b7868e94050a, 0xf81aa16fdc1b81da  // e=267
    .quad 0xca7cf2b4191c8326, 0x9b10a4e5e9913128  // e=268
    .quad 0xfd1c2f611f63a3f0, 0xc1d4ce1f63f57d72  // e=269
    .quad 0xbc633b39673c8cec, 0xf24a01a73cf2dccf  // e=270
    .quad 0xd5be0503e085d813, 0x976e41088617ca01  // e=271
    .quad 0x4b2d8644d8a74e18, 0xbd49d14aa79dbc82  // e=272
    .quad 0xddf8e7d60ed1219e, 0xec9c459d51852ba2  // e=273
    .quad 0xcabb90e5c942b503, 0x93e1ab8252f33b45  // e=274
    .quad 0x3d6a751f3b936243, 0xb8da1662e7b00a17  // e=275
    .quad 0x0cc512670a783ad4, 0xe7109bfba19c0c9d  // e=276
    .quad 0x27fb2b80668b24c5, 0x906a617d450187e2  // e=277
    .quad 0xb1f9f660802dedf6, 0xb484f9dc9641e9da  // e=278
    .quad 0x5e7873f8a0396973, 0xe1a63853bbd26451  // e=279
    .quad 0xdb0b487b6423e1e8, 0x8d07e33455637eb2  // e=280
    .quad 0x91ce1a9a3d2cda62, 0xb049dc016abc5e5f  // e=281
    .quad 0x7641a140cc7810fb, 0xdc5c5301c56b75f7  // e=282
    .quad 0xa9e904c87fcb0a9d, 0x89b9b3e11b6329ba  // e=283
    .quad 0x546345fa9fbdcd44, 0xac2820d9623bf429  // e=284
    .quad 0xa97c177947ad4095, 0xd732290fbacaf133  // e=285
    .quad 0x49ed8eabcccc485d, 0x867f59a9d4bed6c0  // e=286
    .quad 0x5c68f256bfff5a74, 0xa81f301449ee8c70  // e=287
    .quad 0x73832eec6fff3111, 0xd226fc195c6a2f8c  // e=288
    .quad 0xc831fd53c5ff7eab, 0x83585d8fd9c25db7  // e=289
    .quad 0xba3e7ca8b77f5e55, 0xa42e74f3d032f525  // e=290
    .quad 0x28ce1bd2e55f35eb, 0xcd3a1230c43fb26f  // e=291
    .quad 0x7980d163cf5b81b3, 0x80444b5e7aa7cf85  // e=292
    .quad 0xd7e105bcc332621f, 0xa0555e361951c366  // e=293
    .quad 0x8dd9472bf3fefaa7, 0xc86ab5c39fa63440  // e=294
    .quad 0xb14f98f6f0feb951, 0xfa856334878fc150  // e=295
    .quad 0x6ed1bf9a569f33d3, 0x9c935e00d4b9d8d2  // e=296
    .quad 0x0a862f80ec4700c8, 0xc3b8358109e84f07  // e=297
    .quad 0xcd27bb612758c0fa, 0xf4a642e14c6262c8  // e=298
    .quad 0x8038d51cb897789c, 0x98e7e9cccfbd7dbd  // e=299
    .quad 0xe0470a63e6bd56c3, 0xbf21e44003acdd2c  // e=300
    .quad 0x1858ccfce06cac74, 0xeeea5d5004981478  // e=301
    .quad 0x0f37801e0c43ebc8, 0x95527a5202df0ccb  // e=302
    .quad 0xd30560258f54e6ba, 0xbaa718e68396cffd  // e=303
    .quad 0x47c6b82ef32a2069, 0xe950df20247c83fd  // e=304
    .quad 0x4cdc331d57fa5441, 0x91d28b7416cdd27e  // e=305
    .quad 0xe0133fe4adf8e952, 0xb6472e511c81471d  // e=306
    .quad 0x58180fddd97723a6, 0xe3d8f9e563a198e5  // e=307
    .quad 0x570f09eaa7ea7648, 0x8e679c2f5e44ff8f  // e=308
    .quad 0x2cd2cc6551e513da, 0xb201833b35d63f73  // e=309
    .quad 0xf8077f7ea65e58d1, 0xde81e40a034bcf4f  // e=310
    .quad 0xfb04afaf27faf782, 0x8b112e86420f6191  // e=311
    .quad 0x79c5db9af1f9b563, 0xadd57a27d29339f6  // e=312
    .quad 0x18375281ae7822bc, 0xd94ad8b1c7380874  // e=313
    .quad 0x8f2293910d0b15b5, 0x87cec76f1c830548  // e=314
    .quad 0xb2eb3875504ddb22, 0xa9c2794ae3a3c69a  // e=315
    .quad 0x5fa60692a46151eb, 0xd433179d9c8cb841  // e=316
    .quad 0xdbc7c41ba6bcd333, 0x849feec281d7f328  // e=317
    .quad 0x12b9b522906c0800, 0xa5c7ea73224deff3  // e=318
    .quad 0xd768226b34870a00, 0xcf39e50feae16bef  // e=319
    .quad 0xe6a1158300d46640, 0x81842f29f2cce375  // e=320
    .quad 0x60495ae3c1097fd0, 0xa1e53af46f801c53  // e=321
    .quad 0x385bb19cb14bdfc4, 0xca5e89b18b602368  // e=322
    .quad 0x46729e03dd9ed7b5, 0xfcf62c1dee382c42  // e=323
    .quad 0x6c07a2c26a8346d1, 0x9e19db92b4e31ba9  // e=324

TEXT

// ============================================================================
// SECTION 1: Small pure helpers
// ============================================================================

// jv_memcpy(x0=dst, x1=src, x2=n) -> x0=dst+n
jv_memcpy:
    cbz x2, 4f
    subs x2, x2, #16
    b.lo 2f
1:  ldp x9, x10, [x1], #16
    stp x9, x10, [x0], #16
    subs x2, x2, #16
    b.hs 1b
2:  adds x2, x2, #16
    b.eq 4f
3:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 3b
4:  ret

// jv_put_dec(x0=dst, x1=u64 val) -> x0=dst+digits. Clobbers x9-x15.
jv_put_dec:
    mov x9, x0
    mov x10, x1
    mov x11, #10
    cbnz x10, 1f
    mov w12, #'0'
    strb w12, [x9], #1
    mov x0, x9
    ret
1:  mov x12, x9
2:  cbz x10, 3f
    udiv x13, x10, x11
    msub x14, x13, x11, x10
    add w14, w14, #'0'
    strb w14, [x9], #1
    mov x10, x13
    b 2b
3:  mov x0, x9
    sub x13, x9, #1
4:  cmp x12, x13
    b.hs 5f
    ldrb w14, [x12]
    ldrb w15, [x13]
    strb w15, [x12], #1
    strb w14, [x13], #-1
    b 4b
5:  ret

// ============================================================================
// SECTION 2: f64_format (Schubfach shortest round-trip + zmij / serde_json layout)
// ============================================================================

// jv_rop(x0=g0, x1=g1, x2=cp) -> x0 = rop(g, cp). Clobbers x3-x8.
// Exact Giulietti rop: x1 = umulh(g0, cp); y = g1*cp + x1; return (y >> 63) | ((y & ((1<<63)-1)) != 0).
jv_rop:
    umulh x3, x0, x2                // x1_part
    mul x4, x1, x2                  // y_lo
    umulh x5, x1, x2                // y_hi
    adds x4, x4, x3
    cinc x5, x5, hs
    lsr x6, x4, #63
    orr x6, x6, x5, lsl #1          // y >> 63
    lsl x7, x4, #1                  // non-zero iff low 63 bits of y != 0
    cmp x7, #0
    cset x8, ne
    orr x0, x6, x8
    ret

// uint64_t f64_format(uint64_t bits, uint8_t *buf)
// Formats any finite IEEE-754 f64 bit pattern into buf (up to 32 bytes, NUL-terminated) matching serde_json/zmij.
// Returns byte length (excluding NUL), or 0 if bits is NaN or Infinity.
FN(f64_format)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]: 24-byte decimal digits scratch (sig has <= 17 digits)
    mov x19, x1                     // buf start
    lsr x20, x0, #63                // is_neg (0 or 1)
    ADDR x9, jv_c_mag_mask
    ldr x9, [x9]
    and x21, x0, x9                 // mag
    lsr x22, x21, #52               // exp2 (0..2047)
    cmp x22, #2047
    b.eq .Lff_nan
    cbnz x21, .Lff_nz
    // +/-0.0
    mov x8, x19
    cbz x20, 1f
    mov w9, #'-'
    strb w9, [x8], #1
1:  mov w9, #'0'
    strb w9, [x8], #1
    mov w9, #'.'
    strb w9, [x8], #1
    mov w9, #'0'
    strb w9, [x8], #1
    strb wzr, [x8]
    sub x0, x8, x19
    b .Lff_ret

.Lff_nz:
    ADDR x9, jv_c_mant_mask
    ldr x9, [x9]
    and x23, x21, x9                // mant
    cbz x22, .Lff_sub
    // Normal: c = (1<<52) | mant, q = exp2 - 1075, regular = (mant != 0 || exp2 == 1)
    ADDR x9, jv_c_1_sh52
    ldr x9, [x9]
    orr x24, x23, x9                // c
    sub x25, x22, #1075             // q (signed)
    cmp x23, #0
    cset x9, ne
    cmp x22, #1
    cset x10, eq
    orr x26, x9, x10                // regular (0 or 1)
    b .Lff_have_cq
.Lff_sub:
    mov x24, x23                    // c = mant
    mov x25, #-1074                 // q
    mov x26, #1                     // regular = 1

.Lff_have_cq:
    // out_incl = ((c & 1) == 0)
    and x9, x24, #1
    eor x27, x9, #1                 // x27 = out_incl (1 if even, 0 if odd)
    lsl x21, x24, #2                // x21 = cb = 4*c
    add x22, x21, #2                // x22 = c_hi = cb + 2
    ADDR x9, jv_c_log10_2
    ldr x9, [x9]
    mul x10, x25, x9                // q * LOG10_2_NUM
    cbz x26, 2f
    sub x23, x21, #2                // c_lo = cb - 2
    asr x26, x10, #20               // x26 = k = floor_log10_pow2(q)
    b 3f
2:  sub x23, x21, #1                // c_lo = cb - 1
    ADDR x9, jv_c_log10_43
    ldr x9, [x9]
    sub x10, x10, x9
    asr x26, x10, #20               // x26 = k = floor_log10_pow2_minus_log10_4_over_3(q)

3:  // h = q + floor_log2_pow10(-k) + 1  (in 1..4)
    neg x9, x26                     // e = -k (in -292..+324)
    ADDR x10, jv_c_log2_10
    ldr x10, [x10]
    mul x11, x9, x10
    asr x11, x11, #19               // fl2
    add x28, x25, x11
    add x28, x28, #1                // x28 = h (1..4)

    // Load T(e) from jv_pow10_tab[(e + 348) * 16] and compute g = (T >> 1) + 1
    add x9, x9, #348
    lsl x9, x9, #4
    ADDR x10, jv_pow10_tab
    add x10, x10, x9
    ldp x11, x12, [x10]             // t_lo, t_hi
    lsr x24, x11, #1
    orr x24, x24, x12, lsl #63      // g0
    lsr x25, x12, #1                // g1
    adds x24, x24, #1
    cinc x25, x25, hs               // (x24, x25) = (g0, g1)

    // vb = rop(g, cb << h), vbl = rop(g, c_lo << h), vbr = rop(g, c_hi << h)
    mov x0, x24
    mov x1, x25
    lsl x2, x21, x28
    bl jv_rop
    mov x21, x0                     // x21 = vb

    mov x0, x24
    mov x1, x25
    lsl x2, x23, x28
    bl jv_rop
    mov x23, x0                     // x23 = vbl

    mov x0, x24
    mov x1, x25
    lsl x2, x22, x28
    bl jv_rop
    mov x22, x0                     // x22 = vbr

    // lower = vbl + (1 - out_incl), upper = vbr - (1 - out_incl)
    eor x9, x27, #1
    add x23, x23, x9                // x23 = lower
    sub x22, x22, x9                // x22 = upper

    lsr x24, x21, #2                // x24 = s = vb >> 2
    cmp x24, #100
    b.lo 4f
    mov x9, #10
    udiv x10, x24, x9
    mul x10, x10, x9                // sp10 = 10 * (s / 10)
    add x11, x10, #10               // tp10 = sp10 + 10
    lsl x12, x10, #2
    cmp x23, x12
    cset x13, ls                    // upin = (lower <= 4*sp10)
    lsl x12, x11, #2
    cmp x12, x22
    cset x14, ls                    // wpin = (4*tp10 <= upper)
    cmp x13, x14
    b.eq 4f
    cmp x13, #0
    csel x24, x10, x11, ne          // sig = upin ? sp10 : tp10
    b 5f

4:  add x10, x24, #1                // t = s + 1
    lsl x12, x24, #2
    cmp x23, x12
    cset x13, ls                    // uin = (lower <= 4*s)
    lsl x12, x10, #2
    cmp x12, x22
    cset x14, ls                    // win = (4*t <= upper)
    cmp x13, x14
    b.eq 45f
    cmp x13, #0
    csel x24, x24, x10, ne
    b 5f
45: add x11, x24, x10               // s + t
    lsl x11, x11, #1                // 2*(s+t)
    subs x12, x21, x11              // vb - 2*(s+t)
    b.lt 5f
    b.gt 46f
    tst x24, #1
    b.eq 5f
46: mov x24, x10                    // sig = t

5:  // Strip trailing zeros from x24 (sig), incrementing x26 (k)
    mov x9, #10
51: udiv x10, x24, x9
    msub x11, x10, x9, x24
    cbnz x11, 6f
    mov x24, x10
    add x26, x26, #1
    b 51b

6:  // Convert sig (x24) into ASCII digits at [sp, #96..], length x25 (1..17)
    add x0, sp, #96
    mov x1, x24
    bl jv_put_dec
    add x9, sp, #96
    sub x25, x0, x9                 // x25 = ndigits
    // Scientific exponent p = k + ndigits - 1
    add x26, x26, x25
    sub x26, x26, #1                // x26 = signed p

    // Format zmij into x19 (buf), cursor x8
    mov x8, x19
    cbz x20, 61f
    mov w10, #'-'
    strb w10, [x8], #1
61: // Fixed notation iff -5 <= p <= 15
    cmp x26, #-5
    b.lt .Lff_sci
    cmp x26, #15
    b.gt .Lff_sci
    cmp x26, #0
    b.lt .Lff_fix_neg
    // 0 <= p <= 15
    add x10, x26, #1                // int_digits = p + 1
    cmp x25, x10
    b.hi .Lff_fix_split
    // ndigits <= p + 1: emit ds, then (p+1-ndigits) zeros, then ".0"
    mov x11, #0
62: cmp x11, x25
    b.hs 63f
    ldrb w12, [x9, x11]
    strb w12, [x8], #1
    add x11, x11, #1
    b 62b
63: sub x11, x10, x25
    mov w12, #'0'
64: cbz x11, 65f
    strb w12, [x8], #1
    sub x11, x11, #1
    b 64b
65: mov w12, #'.'
    strb w12, [x8], #1
    mov w12, #'0'
    strb w12, [x8], #1
    b .Lff_done

.Lff_fix_split:
    // ndigits > p + 1: emit ds[0..p+1], '.', ds[p+1..ndigits]
    mov x11, #0
66: cmp x11, x10
    b.hs 67f
    ldrb w12, [x9, x11]
    strb w12, [x8], #1
    add x11, x11, #1
    b 66b
67: mov w12, #'.'
    strb w12, [x8], #1
68: cmp x11, x25
    b.hs .Lff_done
    ldrb w12, [x9, x11]
    strb w12, [x8], #1
    add x11, x11, #1
    b 68b

.Lff_fix_neg:
    // -5 <= p <= -1: emit "0.", (-1 - p) zeros, ds
    mov w12, #'0'
    strb w12, [x8], #1
    mov w12, #'.'
    strb w12, [x8], #1
    mov x11, #-1
    sub x11, x11, x26               // leading zeros after '.'
    mov w12, #'0'
71: cbz x11, 72f
    strb w12, [x8], #1
    sub x11, x11, #1
    b 71b
72: mov x11, #0
73: cmp x11, x25
    b.hs .Lff_done
    ldrb w12, [x9, x11]
    strb w12, [x8], #1
    add x11, x11, #1
    b 73b

.Lff_sci:
    // Scientific: ds[0] + (if ndigits>1: '.' + ds[1..]) + ('e+' or 'e-') + |p|
    ldrb w12, [x9]
    strb w12, [x8], #1
    cmp x25, #1
    b.ls 82f
    mov w12, #'.'
    strb w12, [x8], #1
    mov x11, #1
81: cmp x11, x25
    b.hs 82f
    ldrb w12, [x9, x11]
    strb w12, [x8], #1
    add x11, x11, #1
    b 81b
82: mov w12, #'e'
    strb w12, [x8], #1
    cmp x26, #0
    b.lt 83f
    mov w12, #'+'
    strb w12, [x8], #1
    mov x1, x26
    b 84f
83: mov w12, #'-'
    strb w12, [x8], #1
    neg x1, x26
84: mov x0, x8
    bl jv_put_dec
    mov x8, x0

.Lff_done:
    strb wzr, [x8]
    sub x0, x8, x19
    b .Lff_ret
.Lff_nan:
    mov x0, #0
.Lff_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(f64_format)

// ============================================================================
// SECTION 3: f64_parse (Eisel-Lemire 128-bit fast path + exact 64-bit-limb fallback)
// ============================================================================

// Big-int helpers on uint64_t limbs[0..len-1] (little-endian, normalized: limbs[len-1] != 0).

// bi_mul_add(x0=limbs, x1=len, x2=mult, x3=add_carry) -> x0=new_len. Clobbers x4-x10.
bi_mul_add:
    mov x4, #0                      // i
    mov x5, x3                      // carry
1:  cmp x4, x1
    b.hs 2f
    ldr x6, [x0, x4, lsl #3]
    mul x7, x6, x2                  // lo
    umulh x8, x6, x2                // hi
    adds x7, x7, x5
    cinc x5, x8, hs                 // new carry = hi + carry_out
    str x7, [x0, x4, lsl #3]
    add x4, x4, #1
    b 1b
2:  cbz x5, 3f
    str x5, [x0, x1, lsl #3]
    add x1, x1, #1
3:  mov x0, x1
    ret

// bi_mul_pow10(x0=limbs, x1=len, x2=exp) -> x0=new_len.
bi_mul_pow10:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x20, 9f
1:  cmp x21, #18
    b.lo 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, jv_c_1e18
    ldr x2, [x2]
    mov x3, #0
    bl bi_mul_add
    mov x20, x0
    sub x21, x21, #18
    b 1b
2:  cbz x21, 9f
    mov x0, x19
    mov x1, x20
    ADDR x9, jv_c_pow10_small
    ldr x2, [x9, x21, lsl #3]
    mov x3, #0
    bl bi_mul_add
    mov x20, x0
9:  mov x0, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// bi_shl(x0=limbs, x1=len, x2=bits) -> x0=new_len. Clobbers x3-x11.
bi_shl:
    cbz x1, 9f
    cbz x2, 9f
    lsr x3, x2, #6                  // word shift = bits / 64
    and x4, x2, #63                 // bit shift = bits % 64
    cbz x4, 5f
    // Non-zero bit shift: walk from top down
    mov x5, #64
    sub x5, x5, x4                  // 64 - bit_shift
    sub x6, x1, #1
    ldr x7, [x0, x6, lsl #3]
    lsr x8, x7, x5                  // top overflow limb
    add x9, x1, x3                  // base new_len
    cbz x8, 1f
    str x8, [x0, x9, lsl #3]
    add x9, x9, #1
1:  mov x6, x1
2:  sub x6, x6, #1
    ldr x7, [x0, x6, lsl #3]
    lsl x10, x7, x4
    cbz x6, 3f
    sub x11, x6, #1
    ldr x11, [x0, x11, lsl #3]
    lsr x11, x11, x5
    orr x10, x10, x11
3:  add x11, x6, x3
    str x10, [x0, x11, lsl #3]
    cbnz x6, 2b
    // Zero low x3 words
    mov x6, #0
4:  cmp x6, x3
    b.hs 8f
    str xzr, [x0, x6, lsl #3]
    add x6, x6, #1
    b 4b
5:  // Pure word shift (x4 == 0, x3 > 0)
    add x9, x1, x3
    mov x6, x1
6:  sub x6, x6, #1
    ldr x7, [x0, x6, lsl #3]
    add x11, x6, x3
    str x7, [x0, x11, lsl #3]
    cbnz x6, 6b
    mov x6, #0
7:  cmp x6, x3
    b.hs 8f
    str xzr, [x0, x6, lsl #3]
    add x6, x6, #1
    b 7b
8:  mov x0, x9
    ret
9:  mov x0, x1
    ret

// bi_bitlen(x0=limbs, x1=len) -> x0=bit length (0 if len==0). Clobbers x2, x3.
bi_bitlen:
    cbz x1, 9f
    sub x2, x1, #1
    ldr x3, [x0, x2, lsl #3]
    clz x3, x3
    mov x0, #64
    sub x0, x0, x3
    add x0, x0, x2, lsl #6
    ret
9:  mov x0, #0
    ret

// bi_cmp(x0=a, x1=alen, x2=b, x3=blen) -> x0: -1 if a<b, 0 if a==b, 1 if a>b. Clobbers x4-x6.
bi_cmp:
    cmp x1, x3
    b.lo 7f
    b.hi 8f
    mov x4, x1
1:  cbz x4, 6f
    sub x4, x4, #1
    ldr x5, [x0, x4, lsl #3]
    ldr x6, [x2, x4, lsl #3]
    cmp x5, x6
    b.lo 7f
    b.hi 8f
    b 1b
6:  mov x0, #0
    ret
7:  mov x0, #-1
    ret
8:  mov x0, #1
    ret

// bi_sub(x0=a, x1=alen, x2=b, x3=blen): computes a -= b in place (assumes a >= b). Returns new alen.
// Clobbers x4-x9.
bi_sub:
    mov x4, #0                      // i
    mov x5, #0                      // borrow (0 or 1)
1:  cmp x4, x1
    b.hs 4f
    ldr x6, [x0, x4, lsl #3]
    mov x7, #0
    cmp x4, x3
    b.hs 2f
    ldr x7, [x2, x4, lsl #3]
2:  // diff = a[i] - b[i] - borrow
    subs x8, x6, x7
    cset x9, lo                     // borrow1
    subs x8, x8, x5
    cset x5, lo                     // borrow2
    orr x5, x5, x9
    str x8, [x0, x4, lsl #3]
    add x4, x4, #1
    b 1b
4:  // Normalize trailing zero limbs
    cbz x1, 5f
    sub x4, x1, #1
    ldr x6, [x0, x4, lsl #3]
    cbnz x6, 5f
    mov x1, x4
    b 4b
5:  mov x0, x1
    ret

// bi_cmp_shl(x0=a, x1=alen, x2=b, x3=blen, x4=shift_bits): compares a vs (b << shift_bits) without copying b!
// Returns -1 (a < b<<s), 0 (==), 1 (a > b<<s). Clobbers x5-x13.
bi_cmp_shl:
    cbz x3, 8f
    // Compute virtual top bit length of (b << shift_bits) vs a
    lsr x5, x4, #6                  // wsh
    and x6, x4, #63                 // bsh
    sub x7, x3, #1
    ldr x8, [x2, x7, lsl #3]
    clz x9, x8
    mov x10, #64
    sub x10, x10, x9
    add x10, x10, x7, lsl #6
    add x10, x10, x4                // b_sh_bits
    // Compute a_bits
    cbz x1, 7f
    sub x7, x1, #1
    ldr x8, [x0, x7, lsl #3]
    clz x9, x8
    mov x11, #64
    sub x11, x11, x9
    add x11, x11, x7, lsl #6        // a_bits
    cmp x11, x10
    b.lo 7f
    b.hi 8f
    // Same bit length -> same limb count alen; compare limb by limb from alen-1 down to 0
    mov x7, x1                      // i
    mov x12, #64
    sub x12, x12, x6                // 64 - bsh
1:  cbz x7, 6f
    sub x7, x7, #1
    ldr x8, [x0, x7, lsl #3]        // a[i]
    // Virtual limb (b << shift)[i]:
    mov x9, #0
    cmp x7, x5
    b.lo 3f
    sub x10, x7, x5                 // idx = i - wsh
    cmp x10, x3
    b.hs 2f
    ldr x11, [x2, x10, lsl #3]
    lsl x9, x11, x6
2:  cbz x6, 3f
    cbz x10, 3f
    sub x10, x10, #1
    cmp x10, x3
    b.hs 3f
    ldr x11, [x2, x10, lsl #3]
    lsr x11, x11, x12
    orr x9, x9, x11
3:  cmp x8, x9
    b.lo 7f
    b.hi 8f
    b 1b
6:  mov x0, #0
    ret
7:  mov x0, #-1
    ret
8:  mov x0, #1
    ret

// bi_sub_shl(x0=a, x1=alen, x2=b, x3=blen, x4=shift_bits): computes a -= (b << shift_bits) in place (assumes a >= b<<s).
// Returns new alen. Clobbers x5-x14.
bi_sub_shl:
    lsr x5, x4, #6                  // wsh
    and x6, x4, #63                 // bsh
    mov x12, #64
    sub x12, x12, x6                // 64 - bsh
    mov x7, #0                      // i
    mov x13, #0                     // borrow
1:  cmp x7, x1
    b.hs 4f
    ldr x8, [x0, x7, lsl #3]        // a[i]
    mov x9, #0
    cmp x7, x5
    b.lo 3f
    sub x10, x7, x5                 // idx = i - wsh
    cmp x10, x3
    b.hs 2f
    ldr x11, [x2, x10, lsl #3]
    lsl x9, x11, x6
2:  cbz x6, 3f
    cbz x10, 3f
    sub x10, x10, #1
    cmp x10, x3
    b.hs 3f
    ldr x11, [x2, x10, lsl #3]
    lsr x11, x11, x12
    orr x9, x9, x11
3:  subs x14, x8, x9
    cset x10, lo
    subs x14, x14, x13
    cset x13, lo
    orr x13, x13, x10
    str x14, [x0, x7, lsl #3]
    add x7, x7, #1
    b 1b
4:  cbz x1, 5f
    sub x7, x1, #1
    ldr x8, [x0, x7, lsl #3]
    cbnz x8, 5f
    mov x1, x7
    b 4b
5:  mov x0, x1
    ret

// jv_f64_parse_bigint(x0=p, x1=n, x2=is_neg, x3=sci_exp, x4=bits_out) -> 0 or -1.
// Exact big-int decimal-to-f64 fallback (matching edge_num.rt::dec_to_f64_nonzero).
// Reads up to 770 significant digits (+ 1 sticky '1' if any later nonzero digit) from p[0..n).
jv_f64_parse_bigint:
    sub sp, sp, #1152               // 128 locals + 512 num[64] + 512 den[64]
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = is_neg
    // [sp, #104] = sci_exp
    // [sp, #112] = bits_out
    // [sp, #128..639]:  num[64]
    // [sp, #640..1151]: den[64]
    str x2, [sp, #96]
    str x3, [sp, #104]
    str x4, [sp, #112]
    mov x19, x0                     // p
    mov x20, x1                     // n

    // Walk p[0..n) up to 'e'/'E', extracting significant digits (skipping leading '0' and '.')
    // Accumulate chunks of up to 18 digits into num (x21 = num ptr, x22 = num_len)
    add x21, sp, #128
    mov x22, #0                     // num_len
    mov x23, #0                     // total sig_len (capped at 770 + sticky)
    mov x24, #0                     // started (seen non-zero)
    mov x25, #0                     // chunk_val
    mov x26, #0                     // chunk_digits (0..18)
    mov x27, #0                     // sticky_nz (nonzero digit after 770th)
    mov x28, #0                     // idx
1:  cmp x28, x20
    b.hs 2f
    ldrb w9, [x19, x28]
    add x28, x28, #1
    cmp w9, #'e'
    b.eq 2f
    cmp w9, #'E'
    b.eq 2f
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 1b                         // skip '-', '.'
    cbnz x24, 11f
    cbz w10, 1b                     // skip leading zeros
    mov x24, #1
11: cmp x23, #770
    b.hs 15f
    mov x11, #10
    madd x25, x25, x11, x10
    add x26, x26, #1
    add x23, x23, #1
    cmp x26, #18
    b.lo 1b
    // Flush 18-digit chunk into num
    mov x0, x21
    mov x1, x22
    ADDR x2, jv_c_1e18
    ldr x2, [x2]
    mov x3, x25
    bl bi_mul_add
    mov x22, x0
    mov x25, #0
    mov x26, #0
    b 1b
15: cbz w10, 1b
    mov x27, #1
    b 1b

2:  // Flush remaining chunk_digits
    cbz x26, 21f
    mov x0, x21
    mov x1, x22
    ADDR x9, jv_c_pow10_small
    ldr x2, [x9, x26, lsl #3]
    mov x3, x25
    bl bi_mul_add
    mov x22, x0
21: // If sticky_nz, append digit '1' (num = num*10 + 1, sig_len += 1)
    cbz x27, 22f
    mov x0, x21
    mov x1, x22
    mov x2, #10
    mov x3, #1
    bl bi_mul_add
    mov x22, x0
    add x23, x23, #1

22: // Initialize den = 1 at [sp, #640]
    add x24, sp, #640               // den ptr
    mov x9, #1
    str x9, [x24]
    mov x25, #1                     // den_len = 1

    // p10 = sci_exp - (sig_len - 1)
    ldr x9, [sp, #104]
    sub x9, x9, x23
    add x9, x9, #1                  // signed p10
    cmp x9, #0
    b.lt 23f
    // num *= 10^p10
    mov x0, x21
    mov x1, x22
    mov x2, x9
    bl bi_mul_pow10
    mov x22, x0
    b 24f
23: // den *= 10^(-p10)
    neg x2, x9
    mov x0, x24
    mov x1, x25
    bl bi_mul_pow10
    mov x25, x0

24: // Compute raw_exp2 = floor(log2(num / den)):
    // est = bitlen(num) - bitlen(den)
    mov x0, x21
    mov x1, x22
    bl bi_bitlen
    mov x26, x0
    mov x0, x24
    mov x1, x25
    bl bi_bitlen
    sub x26, x26, x0                // est (signed)
    // Check if num < den * 2^est -> if so, raw_exp2 = est - 1
    cmp x26, #0
    b.lt 25f
    // Compare num vs (den << est)
    mov x0, x21
    mov x1, x22
    mov x2, x24
    mov x3, x25
    mov x4, x26
    bl bi_cmp_shl
    cmp x0, #0
    b.ge 26f
    sub x26, x26, #1
    b 26f
25: // est < 0: compare (num << -est) vs den -> compare den vs (num << -est) (negated!)
    mov x0, x24
    mov x1, x25
    mov x2, x21
    mov x3, x22
    neg x4, x26
    bl bi_cmp_shl
    cmp x0, #0
    b.le 26f                        // den <= num << -est <-> num << -est >= den
    sub x26, x26, #1

26: // Now raw_exp2 is in x26 (true floor(log2(val)))!
    // Check overflow (>= 1024) or deep subnormal underflow (< -1075)
    cmp x26, #1024
    b.ge .Lbi_ovf
    cmp x26, #-1075
    b.lt .Lbi_zero

    // Scale num/den so floor(num / den) is the exact target significand (53 bits if normal, 52 bits if subnormal)
    cmp x26, #-1022
    b.lt .Lbi_sub
    // Normal: exp2 = raw_exp2 + 1023 (1..2046), bits = 53, shift_diff = 52 - raw_exp2
    add x27, x26, #1023             // ieee_exp
    mov x28, #53                    // nbits
    mov x9, #52
    sub x9, x9, x26                 // signed shift = 52 - raw_exp2
    cmp x9, #0
    b.lt 27f
    mov x0, x21
    mov x1, x22
    mov x2, x9
    bl bi_shl
    mov x22, x0
    b 30f
27: mov x0, x24
    mov x1, x25
    neg x2, x9
    bl bi_shl
    mov x25, x0
    b 30f

.Lbi_sub:
    // Subnormal: ieee_exp = 0, bits = 52, num <<= 1074
    mov x27, #0
    mov x28, #52
    mov x0, x21
    mov x1, x22
    mov x2, #1074
    bl bi_shl
    mov x22, x0

30: // Extract exact x28-bit quotient q (x19) and remainder in num (x21, x22) via shift-subtract!
    mov x19, #0                     // q
    mov x20, x28                    // remaining bits (53 or 52)
31: cbz x20, 35f
    sub x20, x20, #1
    mov x0, x21
    mov x1, x22
    mov x2, x24
    mov x3, x25
    mov x4, x20
    bl bi_cmp_shl
    lsl x19, x19, #1
    cmp x0, #0
    b.lt 31b
    orr x19, x19, #1
    mov x0, x21
    mov x1, x22
    mov x2, x24
    mov x3, x25
    mov x4, x20
    bl bi_sub_shl
    mov x22, x0
    b 31b

35: // Round to nearest even: compare (rem << 1) vs den -> compare den vs (rem << 1)
    mov x0, x21
    mov x1, x22
    mov x2, #1
    bl bi_shl
    mov x22, x0
    mov x0, x21
    mov x1, x22
    mov x2, x24
    mov x3, x25
    bl bi_cmp
    cmp x0, #0
    b.lt 37f
    b.gt 36f
    tst x19, #1
    b.eq 37f
36: add x19, x19, #1
37: // Handle carry out of mantissa
    cbnz x27, 38f
    ADDR x9, jv_c_1_sh52
    ldr x9, [x9]
    cmp x19, x9
    b.ne 39f
    mov x27, #1                     // subnormal rounded up to smallest normal!
    b 39f
38: ADDR x9, jv_c_1_sh53
    ldr x9, [x9]
    cmp x19, x9
    b.ne 39f
    lsr x19, x19, #1
    add x27, x27, #1
    cmp x27, #2047
    b.hs .Lbi_ovf
39: // Pack IEEE-754 bits
    ldr x9, [sp, #96]               // is_neg
    lsl x9, x9, #63
    orr x9, x9, x27, lsl #52
    ADDR x10, jv_c_mant_mask
    ldr x10, [x10]
    and x19, x19, x10
    orr x9, x9, x19
    ldr x10, [sp, #112]
    str x9, [x10]
    mov x0, #0
    b .Lbi_ret

.Lbi_zero:
    ldr x9, [sp, #96]
    lsl x9, x9, #63
    ldr x10, [sp, #112]
    str x9, [x10]
    mov x0, #0
    b .Lbi_ret
.Lbi_ovf:
    mov x0, #-1
.Lbi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1152
    ret

// int64_t f64_parse(const uint8_t *p, uint64_t n, uint64_t *bits_out)
// Exact decimal-to-IEEE-754 f64 parser (Eisel-Lemire 128-bit fast path + exact big-int fallback).
// Returns 0 on success (*bits_out filled), -1 on invalid syntax or non-finite overflow.
FN(f64_parse)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // bits_out
    cbz x20, .Lfp_bad
    mov x9, #0                      // cursor
    mov x22, #0                     // is_neg
    ldrb w10, [x19]
    cmp w10, #'-'
    b.ne 1f
    mov x22, #1
    mov x9, #1
1:  cmp x9, x20
    b.hs .Lfp_bad
    // Parse integer & fractional digits into sig (x23, up to 19 sig digits), sig_cnt (x24),
    // truncated (x25), frac_shift (x26: exponent adjustment from decimal point & truncated int digits)
    mov x23, #0                     // sig
    mov x24, #0                     // sig_cnt (0..19)
    mov x25, #0                     // truncated (0 or 1)
    mov x26, #0                     // exp_adj (signed)
    mov x11, #0                     // seen_nz (0 or 1)
    mov x12, #10

    // Leading integer digit(s)
    ldrb w10, [x19, x9]
    cmp w10, #'0'
    b.ne 12f
    add x9, x9, #1
    cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    sub w13, w10, #'0'
    cmp w13, #9
    b.ls .Lfp_bad                   // leading zero like 01
    b 2f
12: sub w13, w10, #'1'
    cmp w13, #8
    b.hi .Lfp_bad
13: cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    sub w13, w10, #'0'
    cmp w13, #9
    b.hi 2f
    add x9, x9, #1
    mov x11, #1
    cmp x24, #19
    b.hs 14f
    madd x23, x23, x12, x13
    add x24, x24, #1
    b 13b
14: add x26, x26, #1
    cbz w13, 13b
    mov x25, #1
    b 13b

2:  // Optional '.' + fractional digits
    cmp x9, x20
    b.hs 3f
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    b.ne 3f
    add x9, x9, #1
    mov x14, #0                     // any frac digit
21: cmp x9, x20
    b.hs 25f
    ldrb w10, [x19, x9]
    sub w13, w10, #'0'
    cmp w13, #9
    b.hi 25f
    add x9, x9, #1
    mov x14, #1
    cbnz x11, 22f
    cbz w13, 23f                    // leading fractional zero
    mov x11, #1
22: cmp x24, #19
    b.hs 24f
    madd x23, x23, x12, x13
    add x24, x24, #1
23: sub x26, x26, #1
    b 21b
24: cbz w13, 21b
    mov x25, #1
    b 21b
25: cbz x14, .Lfp_bad

3:  // Optional 'e'/'E' + [+-] + exponent digits
    mov x14, #0                     // parsed exp
    mov x15, #0                     // exp_neg
    cmp x9, x20
    b.hs 4f
    ldrb w10, [x19, x9]
    cmp w10, #'e'
    b.eq 31f
    cmp w10, #'E'
    b.ne .Lfp_bad
31: add x9, x9, #1
    cmp x9, x20
    b.hs .Lfp_bad
    ldrb w10, [x19, x9]
    cmp w10, #'+'
    b.eq 32f
    cmp w10, #'-'
    b.ne 33f
    mov x15, #1
32: add x9, x9, #1
33: mov x0, #0                      // any exp digit
    ADDR x1, jv_c_exp_cap
    ldr x1, [x1]
34: cmp x9, x20
    b.hs 36f
    ldrb w10, [x19, x9]
    sub w13, w10, #'0'
    cmp w13, #9
    b.hi .Lfp_bad
    add x9, x9, #1
    mov x0, #1
    cmp x14, x1
    b.hs 34b
    madd x14, x14, x12, x13
    b 34b
36: cbz x0, .Lfp_bad
    cbz x15, 4f
    neg x14, x14

4:  // Must consume all n bytes
    cmp x9, x20
    b.ne .Lfp_bad
    // Zero?
    cbnz x11, 41f
    lsl x9, x22, #63
    str x9, [x21]
    mov x0, #0
    b .Lfp_ret

41: // Total exp10 = exp_adj + parsed_exp; sci = exp10 + sig_cnt - 1
    add x14, x14, x26               // x14 = exp10 (signed)
    add x15, x14, x24
    sub x15, x15, #1                // x15 = sci (signed)
    cmp x15, #308
    b.gt .Lfp_bad                   // overflow -> Inf
    cmp x15, #-325
    b.ge 42f
    // Deep underflow -> +/-0.0
    lsl x9, x22, #63
    str x9, [x21]
    mov x0, #0
    b .Lfp_ret

42: // Eisel-Lemire 128-bit fast path: requires !truncated and -348 <= exp10 <= 324
    cbnz x25, .Lfp_bigint
    cmp x14, #-348
    b.lt .Lfp_bigint
    cmp x14, #324
    b.gt .Lfp_bigint
    // Normalize sig (x23) to MSB at bit 63
    clz x9, x23                     // lz
    lsl x10, x23, x9                // m (MSB at bit 63)
    // Load T(exp10) from jv_pow10_tab[(exp10 + 348) * 16]
    add x11, x14, #348
    lsl x11, x11, #4
    ADDR x12, jv_pow10_tab
    add x12, x12, x11
    ldp x0, x1, [x12]               // t_lo, t_hi
    // Compute top 128 bits of m * T(exp10): (hi=x3, mid=x2)
    umulh x4, x10, x0               // umulh(m, t_lo)
    mul x2, x10, x1                 // mul(m, t_hi)
    umulh x3, x10, x1               // umulh(m, t_hi)
    adds x2, x2, x4
    cinc x3, x3, hs
    // Guard against carry from truncated t_lo
    ADDR x4, jv_c_mid_guard
    ldr x4, [x4]
    cmp x2, x4
    b.hs .Lfp_bigint
    // Compute biased IEEE exponent: fl2 = (exp10 * 1741647) >> 19; e2 = fl2 - lz + 63 + msb; ieee_exp = e2 + 1023
    lsr x4, x3, #63                 // msb (0 or 1)
    ADDR x5, jv_c_log2_10
    ldr x5, [x5]
    mul x5, x14, x5
    asr x5, x5, #19                 // fl2
    sub x5, x5, x9                  // fl2 - lz
    add x5, x5, x4                  // + msb
    add x5, x5, #1086               // + 63 + 1023 = ieee_exp
    // Only take fast path for normal range [1 .. 2045]
    cmp x5, #1
    b.lt .Lfp_bigint
    cmp x5, #2045
    b.gt .Lfp_bigint
    // shift = 10 + msb (10 or 11)
    add x6, x4, #10
    mov x7, #1
    lsl x7, x7, x6
    sub x8, x7, #1                  // mask = (1 << shift) - 1
    and x8, x3, x8                  // rem
    lsr x7, x7, #1                  // half = 1 << (shift - 1)
    cmp x8, x7
    b.eq .Lfp_bigint                // exact halfway -> let exact big-int decide tie-to-even!
    lsr x3, x3, x6                  // q (53 bits, bit 52 == 1)
    cmp x8, x7
    b.lo 43f
    add x3, x3, #1
    ADDR x7, jv_c_1_sh53
    ldr x7, [x7]
    cmp x3, x7
    b.ne 43f
    lsr x3, x3, #1
    add x5, x5, #1
43: lsl x9, x22, #63
    orr x9, x9, x5, lsl #52
    ADDR x7, jv_c_mant_mask
    ldr x7, [x7]
    and x3, x3, x7
    orr x9, x9, x3
    str x9, [x21]
    mov x0, #0
    b .Lfp_ret

.Lfp_bigint:
    mov x0, x19
    mov x1, x20
    mov x2, x22
    mov x3, x15                     // sci
    mov x4, x21
    bl jv_f64_parse_bigint
    b .Lfp_ret

.Lfp_bad:
    mov x0, #-1
.Lfp_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(f64_parse)

// ============================================================================
// SECTION 4: Strict serde_json::Value parser (depth 128, preserve_order, exact errors)
// ============================================================================

// jp_set_err(x0=JP *jp, x1=err_pos, x2=msg_ptr, x3=msg_len) -> x0 = 1 (error).
jp_set_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldr x19, [x0, #JP_ERR]
    cbz x19, 9f
    mov x20, x2                     // msg_ptr
    mov x21, x3                     // msg_len
    // Clamp err_pos <= len and compute 1-based line, byte col (matching jsonlerr.rt::pos_line_col)
    ldp x9, x10, [x0, #JP_PTR]      // input, len
    cmp x1, x10
    csel x10, x1, x10, lo           // end
    mov x22, #1                     // line
    mov x23, #0                     // col
    mov x11, #0                     // i
1:  cmp x11, x10
    b.hs 2f
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.ne 11f
    add x22, x22, #1
    mov x23, #0
    b 12f
11: add x23, x23, #1
12: add x11, x11, #1
    b 1b
2:  str x22, [x19, #JERR_LINE]
    str x23, [x19, #JERR_COL]
    // Allocate msg_len + 64 bytes in arena for "<msg> at line <L> column <C>"
    add x0, x21, #64
    bl SYM(arena_alloc)
    mov x24, x0                     // dst start
    mov x1, x20
    mov x2, x21
    bl jv_memcpy
    ADDR x1, jv_e_at_line
    mov x2, #jv_e_at_line_len
    bl jv_memcpy
    mov x1, x22
    bl jv_put_dec
    ADDR x1, jv_e_column
    mov x2, #jv_e_column_len
    bl jv_memcpy
    mov x1, x23
    bl jv_put_dec
    strb wzr, [x0]
    sub x9, x0, x24
    stp x24, x9, [x19, #JERR_MSG_P]
9:  mov x0, #1
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jp_err(x0=JP*, x1=msg_ptr, x2=msg_len) -> 1 (at jp->pos)
jp_err:
    mov x3, x2
    mov x2, x1
    ldr x1, [x0, #JP_POS]
    b jp_set_err

// jp_peek_err(x0=JP*, x1=msg_ptr, x2=msg_len) -> 1 (at min(jp->pos + 1, jp->len))
jp_peek_err:
    mov x3, x2
    mov x2, x1
    ldr x1, [x0, #JP_POS]
    ldr x9, [x0, #JP_LEN]
    cmp x1, x9
    cinc x1, x1, lo
    b jp_set_err

// jp_skip_ws(x0=JP*) -> w0 = peek byte (0..255), or -1 if EOF. Advances jp->pos past JSON whitespace.
jp_skip_ws:
    ldp x1, x2, [x0, #JP_PTR]       // input, len
    ldr x3, [x0, #JP_POS]
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    cmp w4, #' '
    b.eq 11f
    cmp w4, #10
    b.eq 11f
    cmp w4, #9
    b.eq 11f
    cmp w4, #13
    b.ne 3f
11: add x3, x3, #1
    b 1b
2:  str x3, [x0, #JP_POS]
    mov w0, #-1
    ret
3:  str x3, [x0, #JP_POS]
    mov w0, w4
    ret

// jp_parse_ident(x0=JP*, x1=expected_bytes, x2=len) -> 0 ok, 1 err.
jp_parse_ident:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldp x9, x10, [x19, #JP_PTR]
    ldr x11, [x19, #JP_POS]
    mov x12, #0
1:  cmp x12, x2
    b.hs 8f
    cmp x11, x10
    b.hs 6f
    ldrb w13, [x9, x11]
    add x11, x11, #1
    ldrb w14, [x1, x12]
    cmp w13, w14
    b.ne 7f
    add x12, x12, #1
    b 1b
6:  str x11, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_eof_val
    mov x2, #jv_e_eof_val_len
    bl jp_err
    b 9f
7:  str x11, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_exp_ident
    mov x2, #jv_e_exp_ident_len
    bl jp_err
    b 9f
8:  str x11, [x19, #JP_POS]
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jp_decode_hex4(x0=JP*, x1=uint32_t *out) -> 0 ok, 1 err (exact serde_json hex4 consumption & error).
jp_decode_hex4:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19, #JP_PTR]
    ldr x11, [x19, #JP_POS]
    mov w12, #0                     // acc
    mov x13, #0                     // i = 0..3
1:  cmp x13, #4
    b.hs 8f
    cmp x11, x10
    b.hs 6f
    ldrb w14, [x9, x11]
    add x11, x11, #1
    sub w15, w14, #'0'
    cmp w15, #9
    b.ls 2f
    orr w14, w14, #0x20
    sub w15, w14, #'a'
    cmp w15, #5
    b.hi 5f
    add w15, w15, #10
2:  lsl w12, w12, #4
    orr w12, w12, w15
    add x13, x13, #1
    b 1b
5:  // Bad hex digit: consume remaining chars of 4-hex sequence (EOF wins over invalid escape!)
    add x13, x13, #1
51: cmp x13, #4
    b.hs 52f
    cmp x11, x10
    b.hs 6f
    add x11, x11, #1
    add x13, x13, #1
    b 51b
52: str x11, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_inv_esc
    mov x2, #jv_e_inv_esc_len
    bl jp_err
    b 9f
6:  str x11, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_eof_str
    mov x2, #jv_e_eof_str_len
    bl jp_err
    b 9f
8:  str x11, [x19, #JP_POS]
    str w12, [x20]
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jp_parse_str_body(x0=JP*, x1=STR *out): opening '"' already consumed. Returns 0 ok, 1 err.
jp_parse_str_body:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = hex1 u32, [sp, #84] = hex2 u32
    mov x19, x0                     // jp
    mov x20, x1                     // out
    ldp x21, x22, [x19, #JP_PTR]    // input, len
    ldr x23, [x19, #JP_POS]         // start_pos

    // Fast path: scan plain run via k_plain; if next byte is '"', zero-copy!
    add x0, x21, x23
    sub x1, x22, x23
    bl SYM(k_plain)
    add x24, x23, x0                // first special pos
    cmp x24, x22
    b.hs .Ljs_eof
    ldrb w9, [x21, x24]
    cmp w9, #'"'
    b.ne .Ljs_slow
    add x9, x21, x23
    sub x10, x24, x23
    stp x9, x10, [x20]
    add x24, x24, #1
    str x24, [x19, #JP_POS]
    mov x0, #0
    b .Ljs_ret

.Ljs_slow:
    // Control byte before any escape -> immediate error at x24 + 1
    cmp w9, #0x20
    b.lo .Ljs_ctrl_at_x24
    // Has backslash escape: scan end of raw string first? No, growable buffer or upper bound!
    // Unescaped UTF-8 is ALWAYS <= raw string bytes! Scan upper bound up to next unescaped '"' (or remaining len capped).
    // Even simpler: compute raw scan length to closing '"' (or EOF) to allocate exact upper bound in arena!
    mov x9, x24
1:  cmp x9, x22
    b.hs 15f
    ldrb w10, [x21, x9]
    cmp w10, #'"'
    b.eq 15f
    cmp w10, #'\\'
    b.ne 11f
    add x9, x9, #1
    cmp x9, x22
    b.hs 15f
11: add x9, x9, #1
    b 1b
15: sub x0, x9, x23
    add x0, x0, #4                  // safe upper bound for unescaped bytes
    bl SYM(arena_alloc)
    mov x25, x0                     // buf start
    mov x26, x0                     // dst cursor
    // Copy initial plain run [x23..x24)
    add x1, x21, x23
    sub x2, x24, x23
    bl jv_memcpy
    mov x26, x0
    str x24, [x19, #JP_POS]

.Ljs_loop:
    ldr x24, [x19, #JP_POS]
    cmp x24, x22
    b.hs .Ljs_eof
    // Copy plain chunk via k_plain
    add x0, x21, x24
    sub x1, x22, x24
    bl SYM(k_plain)
    cbz x0, 2f
    mov x2, x0
    add x1, x21, x24
    add x24, x24, x0
    str x24, [x19, #JP_POS]
    mov x0, x26
    bl jv_memcpy
    mov x26, x0
    cmp x24, x22
    b.hs .Ljs_eof
2:  ldrb w9, [x21, x24]
    add x24, x24, #1
    str x24, [x19, #JP_POS]
    cmp w9, #'"'
    b.eq .Ljs_done
    cmp w9, #0x20
    b.lo .Ljs_ctrl
    cmp w9, #'\\'
    b.ne .Ljs_put1                  // unreachable after k_plain, defensive
    // Escape sequence
    cmp x24, x22
    b.hs .Ljs_eof
    ldrb w9, [x21, x24]
    add x24, x24, #1
    str x24, [x19, #JP_POS]
    cmp w9, #'"'
    b.eq .Ljs_put1
    cmp w9, #'\\'
    b.eq .Ljs_put1
    cmp w9, #'/'
    b.eq .Ljs_put1
    cmp w9, #'b'
    b.eq 31f
    cmp w9, #'f'
    b.eq 32f
    cmp w9, #'n'
    b.eq 33f
    cmp w9, #'r'
    b.eq 34f
    cmp w9, #'t'
    b.eq 35f
    cmp w9, #'u'
    b.eq .Ljs_esc_u
    mov x0, x19
    ADDR x1, jv_e_inv_esc
    mov x2, #jv_e_inv_esc_len
    bl jp_err
    b .Ljs_ret
31: mov w9, #8
    b .Ljs_put1
32: mov w9, #12
    b .Ljs_put1
33: mov w9, #10
    b .Ljs_put1
34: mov w9, #13
    b .Ljs_put1
35: mov w9, #9
.Ljs_put1:
    strb w9, [x26], #1
    b .Ljs_loop

.Ljs_esc_u:
    mov x0, x19
    add x1, sp, #80
    bl jp_decode_hex4
    cbnz x0, .Ljs_ret
    ldr w9, [sp, #80]               // n1 (0..0xFFFF)
    mov w10, #0xDC00
    sub w11, w9, w10
    cmp w11, #0x400
    b.lo .Ljs_lone_surr
    mov w10, #0xD800
    sub w11, w9, w10
    cmp w11, #0x400
    b.lo .Ljs_high_surr
    // BMP code point in w9
    cmp w9, #0x80
    b.lo .Ljs_put1
    cmp w9, #0x800
    b.lo 41f
    lsr w10, w9, #12
    orr w10, w10, #0xE0
    strb w10, [x26], #1
    ubfx w10, w9, #6, #6
    orr w10, w10, #0x80
    strb w10, [x26], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x26], #1
    b .Ljs_loop
41: lsr w10, w9, #6
    orr w10, w10, #0xC0
    strb w10, [x26], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x26], #1
    b .Ljs_loop

.Ljs_high_surr:
    // Expect '\' then 'u' then low surrogate \uDC00..\uDFFF
    ldr x24, [x19, #JP_POS]
    cmp x24, x22
    b.hs .Ljs_eof
    ldrb w10, [x21, x24]
    add x24, x24, #1
    str x24, [x19, #JP_POS]
    cmp w10, #'\\'
    b.ne .Ljs_end_hex
    cmp x24, x22
    b.hs .Ljs_eof
    ldrb w10, [x21, x24]
    add x24, x24, #1
    str x24, [x19, #JP_POS]
    cmp w10, #'u'
    b.ne .Ljs_end_hex
    mov x0, x19
    add x1, sp, #84
    bl jp_decode_hex4
    cbnz x0, .Ljs_ret
    ldr w9, [sp, #80]               // hi
    ldr w10, [sp, #84]              // lo
    mov w11, #0xDC00
    sub w12, w10, w11
    cmp w12, #0x400
    b.hs .Ljs_lone_surr
    mov w11, #0xD800
    sub w9, w9, w11
    mov w11, #0x10000
    add w9, w11, w9, lsl #10
    add w9, w9, w12                 // cp (0x10000..0x10FFFF)
    lsr w10, w9, #18
    orr w10, w10, #0xF0
    strb w10, [x26], #1
    ubfx w10, w9, #12, #6
    orr w10, w10, #0x80
    strb w10, [x26], #1
    ubfx w10, w9, #6, #6
    orr w10, w10, #0x80
    strb w10, [x26], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x26], #1
    b .Ljs_loop

.Ljs_done:
    sub x9, x26, x25
    stp x25, x9, [x20]
    mov x0, #0
    b .Ljs_ret
.Ljs_ctrl_at_x24:
    add x24, x24, #1
    str x24, [x19, #JP_POS]
.Ljs_ctrl:
    mov x0, x19
    ADDR x1, jv_e_ctrl
    mov x2, #jv_e_ctrl_len
    bl jp_err
    b .Ljs_ret
.Ljs_lone_surr:
    mov x0, x19
    ADDR x1, jv_e_lone_surr
    mov x2, #jv_e_lone_surr_len
    bl jp_err
    b .Ljs_ret
.Ljs_end_hex:
    mov x0, x19
    ADDR x1, jv_e_end_hex
    mov x2, #jv_e_end_hex_len
    bl jp_err
    b .Ljs_ret
.Ljs_eof:
    str x22, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_eof_str
    mov x2, #jv_e_eof_str_len
    bl jp_err
.Ljs_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// jp_parse_number(x0=JP*, x1=positive [1 or 0; if 0, '-' already consumed], x2=JSONV *out) -> 0 ok, 1 err.
// Exact match to jsonlerr.rt::parse_number_strict + serde_json::Value number typing!
jp_parse_number:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]: f64 bits scratch
    mov x19, x0                     // jp
    mov x20, x1                     // positive
    mov x21, x2                     // out
    ldp x22, x23, [x19, #JP_PTR]    // input, len
    ldr x24, [x19, #JP_POS]         // pos
    sub x25, x24, #1
    cmp x20, #0
    csel x25, x24, x25, ne          // x25 = num_start

    cmp x24, x23
    b.hs .Ljn_eof_val
    ldrb w9, [x22, x24]
    add x24, x24, #1
    mov x26, #0                     // significand (u64)
    mov x10, #0                     // is_float
    mov x11, #0                     // nonzero_sig
    cmp w9, #'0'
    b.ne 1f
    // Leading '0': next char cannot be '0'..'9'
    cmp x24, x23
    b.hs 2f
    ldrb w12, [x22, x24]
    sub w12, w12, #'0'
    cmp w12, #9
    b.ls .Ljn_peek_inv
    b 2f
1:  sub w12, w9, #'1'
    cmp w12, #8
    b.hi .Ljn_inv
    sub x26, x9, #'0'
    mov x11, #1
    ADDR x13, jv_c_u64_div10
    ldr x13, [x13]
    mov x14, #10
11: cmp x24, x23
    b.hs 2f
    ldrb w12, [x22, x24]
    sub w12, w12, #'0'
    cmp w12, #9
    b.hi 2f
    add x24, x24, #1
    cbnz x10, 11b
    cmp x26, x13
    b.hi 12f
    b.lo 115f
    cmp w12, #5
    b.hi 12f
115:
    madd x26, x26, x14, x12
    b 11b
12: mov x10, #1                     // overflowed u64 -> float
    b 11b

2:  // Optional '.' + digits
    cmp x24, x23
    b.hs 3f
    ldrb w9, [x22, x24]
    cmp w9, #'.'
    b.ne 3f
    mov x10, #1
    add x24, x24, #1
    mov x13, #0                     // any frac digit
21: cmp x24, x23
    b.hs 22f
    ldrb w9, [x22, x24]
    sub w12, w9, #'0'
    cmp w12, #9
    b.hi 22f
    cbz w12, 215f
    mov x11, #1
215:
    add x24, x24, #1
    mov x13, #1
    b 21b
22: cbnz x13, 3f
    cmp x24, x23
    b.hs .Ljn_peek_eof_val
    b .Ljn_peek_inv

3:  // Optional 'e'/'E' + [+-] + digits (checking i32 exp overflow on nonzero_sig && pos_exp)
    cmp x24, x23
    b.hs 4f
    ldrb w9, [x22, x24]
    cmp w9, #'e'
    b.eq 31f
    cmp w9, #'E'
    b.ne 4f
31: mov x10, #1
    add x24, x24, #1
    mov x12, #1                     // pos_exp = 1
    cmp x24, x23
    b.hs .Ljn_peek_eof_val
    ldrb w9, [x22, x24]
    cmp w9, #'+'
    b.eq 32f
    cmp w9, #'-'
    b.ne 33f
    mov x12, #0                     // pos_exp = 0
32: add x24, x24, #1
33: mov x13, #0                     // exp (i32 tracked in u64)
    mov x14, #0                     // any exp digit
    ADDR x15, jv_c_i32_max
    ldr x15, [x15]
34: cmp x24, x23
    b.hs 38f
    ldrb w9, [x22, x24]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 38f
    mov x14, #1
    mov x0, #10
    madd x0, x13, x0, x9
    cmp x0, x15
    b.hi 35f
    mov x13, x0
    add x24, x24, #1
    b 34b
35: // i32 exponent overflow!
    cbz x11, 36f
    cbnz x12, .Ljn_peek_range       // nonzero_sig && pos_exp -> peek_err("number out of range")!
36: // Drain remaining exp digits
    add x24, x24, #1
37: cmp x24, x23
    b.hs 38f
    ldrb w9, [x22, x24]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 38f
    add x24, x24, #1
    b 37b
38: cbnz x14, 4f
    cmp x24, x23
    b.hs .Ljn_peek_eof_val
    b .Ljn_peek_inv

4:  str x24, [x19, #JP_POS]
    cbnz x10, 5f
    // Exact integer without '.' or 'e'/'E'
    cbz x20, 41f
    // Positive -> JV_U64
    mov x9, #JV_U64
    str x9, [x21, #JV_KIND]
    str x26, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    mov x0, #0
    b .Ljn_ret
41: // Negative integer: -0 -> JV_F64(-0.0); 1..2^63 -> JV_I64; >2^63 -> JV_F64!
    cbnz x26, 42f
    mov x9, #JV_F64
    str x9, [x21, #JV_KIND]
    ADDR x10, jv_c_i64_min
    ldr x10, [x10]                  // 0x8000000000000000 = -0.0
    str x10, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    mov x0, #0
    b .Ljn_ret
42: ADDR x10, jv_c_i64_min
    ldr x10, [x10]                  // 2^63
    cmp x26, x10
    b.hi 5f                         // magnitude > 2^63 -> f64
    mov x9, #JV_I64
    str x9, [x21, #JV_KIND]
    neg x26, x26                    // works for 2^63 too -> 0x8000000000000000 == INT64_MIN!
    str x26, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    mov x0, #0
    b .Ljn_ret

5:  // Float: exact f64_parse on raw [x25..x24)
    add x0, x22, x25
    sub x1, x24, x25
    add x2, sp, #80
    bl SYM(f64_parse)
    tbnz x0, #63, .Ljn_range
    mov x9, #JV_F64
    str x9, [x21, #JV_KIND]
    ldr x10, [sp, #80]
    str x10, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    mov x0, #0
    b .Ljn_ret

.Ljn_eof_val:
    str x24, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_eof_val
    mov x2, #jv_e_eof_val_len
    bl jp_err
    b .Ljn_ret
.Ljn_inv:
    str x24, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_inv_num
    mov x2, #jv_e_inv_num_len
    bl jp_err
    b .Ljn_ret
.Ljn_peek_eof_val:
    str x24, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_eof_val
    mov x2, #jv_e_eof_val_len
    bl jp_peek_err
    b .Ljn_ret
.Ljn_peek_inv:
    str x24, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_inv_num
    mov x2, #jv_e_inv_num_len
    bl jp_peek_err
    b .Ljn_ret
.Ljn_peek_range:
    str x24, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_e_num_range
    mov x2, #jv_e_num_range_len
    bl jp_peek_err
    b .Ljn_ret
.Ljn_range:
    mov x0, x19
    ADDR x1, jv_e_num_range
    mov x2, #jv_e_num_range_len
    bl jp_err
.Ljn_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// The keys of an object: up to KEYS_PLAIN of them are looked through one by one. A larger array has an index behind its last place: twice as many u32,
// the number of a key + 1, or 0. How many places there are is a power of two
#define KEYS_PLAIN 32

// jp_key_find(x0 = the keys, x1 = how many, x2 = the places, x3 = const STR *key) -> its JKV *, or 0
//   x19 keys  x20 how many, or the mask of the index  x21 key  x22 a place, there or here  x23 the index
.p2align 2
jp_key_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x3
    cmp x2, #KEYS_PLAIN
    b.hi 4f
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    mov x9, #JKV_SIZE
    madd x10, x22, x9, x19
    ldp x1, x2, [x21]
    ldp x0, x11, [x10, #JKV_KEY_P]
    cmp x11, x2
    b.ne 2f
    bl SYM(k_equal)
    cbnz x0, 7f
2:  add x22, x22, #1
    b 1b
4:  mov x9, #JKV_SIZE
    madd x23, x2, x9, x19
    lsl x20, x2, #1
    sub x20, x20, #1
    ldp x0, x1, [x21]
    bl SYM(k_hash)
    and x22, x0, x20
5:  ldr w9, [x23, x22, lsl #2]
    cbz w9, 8f
    sub w9, w9, #1
    mov x10, #JKV_SIZE
    madd x10, x9, x10, x19
    ldp x1, x2, [x21]
    ldp x0, x11, [x10, #JKV_KEY_P]
    cmp x11, x2
    b.ne 6f
    bl SYM(k_equal)
    cbz x0, 6f
    ldr w22, [x23, x22, lsl #2]
    sub w22, w22, #1
    b 7f
6:  add x22, x22, #1
    and x22, x22, x20
    b 5b
7:  mov x9, #JKV_SIZE
    madd x0, x22, x9, x19
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jp_key_enter(x0 = the keys, x1 = the number of one, x2 = the places): into the index, if there is one
//   x19 the number  x20 the index  x21 its mask
.p2align 2
jp_key_enter:
    cmp x2, #KEYS_PLAIN
    b.hi 1f
    ret
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    mov x9, #JKV_SIZE
    madd x20, x2, x9, x0
    lsl x21, x2, #1
    sub x21, x21, #1
    madd x10, x1, x9, x0
    ldp x0, x1, [x10, #JKV_KEY_P]
    bl SYM(k_hash)
2:  and x0, x0, x21
    ldr w9, [x20, x0, lsl #2]
    cbz w9, 3f
    add x0, x0, #1
    b 2b
3:  add w9, w19, #1
    str w9, [x20, x0, lsl #2]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// jp_key_room(x0 = the keys, x1 = how many, x2 = how many places there have to be) -> the same keys there
//   x19 the keys  x20 how many  x21 the places  x22 the new ones  x23 a number
.p2align 2
jp_key_room:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x9, #(JKV_SIZE + 8)
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x19
    mov x9, #JKV_SIZE
    mul x2, x20, x9
    bl jv_memcpy
    cmp x21, #KEYS_PLAIN
    b.ls 2f
    mov x23, #0
1:  cmp x23, x20
    b.hs 2f
    mov x0, x22
    mov x1, x23
    mov x2, x21
    bl jp_key_enter
    add x23, x23, #1
    b 1b
2:  mov x0, x22
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jp_parse_value(x0=JP*, x1=rem_depth, x2=JSONV *out) -> 0 ok, 1 err.
jp_parse_value:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR key / scratch
    // [sp, #112..135]: JSONV elem scratch (24 bytes)
    mov x19, x0                     // jp
    mov x20, x1                     // rem_depth
    mov x21, x2                     // out
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_val

    cmp w0, #'n'
    b.eq .Ljv_null
    cmp w0, #'t'
    b.eq .Ljv_true
    cmp w0, #'f'
    b.eq .Ljv_false
    cmp w0, #'"'
    b.eq .Ljv_str
    cmp w0, #'['
    b.eq .Ljv_arr
    cmp w0, #'{'
    b.eq .Ljv_obj
    cmp w0, #'-'
    b.eq .Ljv_neg_num
    sub w9, w0, #'0'
    cmp w9, #9
    b.ls .Ljv_pos_num
    // Unexpected byte -> peek_err("expected value")
    mov x0, x19
    ADDR x1, jv_e_exp_val
    mov x2, #jv_e_exp_val_len
    bl jp_peek_err
    b .Ljv_ret

.Ljv_null:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_ident_ull
    mov x2, #3
    bl jp_parse_ident
    cbnz x0, .Ljv_ret
    str xzr, [x21, #JV_KIND]
    str xzr, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    b .Ljv_ret

.Ljv_true:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_ident_rue
    mov x2, #3
    bl jp_parse_ident
    cbnz x0, .Ljv_ret
    mov x9, #JV_BOOL
    mov x10, #1
    str x9, [x21, #JV_KIND]
    str x10, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    b .Ljv_ret

.Ljv_false:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    ADDR x1, jv_ident_alse
    mov x2, #4
    bl jp_parse_ident
    cbnz x0, .Ljv_ret
    mov x9, #JV_BOOL
    str x9, [x21, #JV_KIND]
    str xzr, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    b .Ljv_ret

.Ljv_neg_num:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    mov x1, #0
    mov x2, x21
    bl jp_parse_number
    b .Ljv_ret

.Ljv_pos_num:
    mov x0, x19
    mov x1, #1
    mov x2, x21
    bl jp_parse_number
    b .Ljv_ret

.Ljv_str:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    add x1, sp, #96
    bl jp_parse_str_body
    cbnz x0, .Ljv_ret
    mov x9, #JV_STR
    ldp x10, x11, [sp, #96]
    str x9, [x21, #JV_KIND]
    str x10, [x21, #JV_A]
    str x11, [x21, #JV_B]
    mov x0, #0
    b .Ljv_ret

.Ljv_arr:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    cbz x20, .Ljv_rec_limit
    sub x22, x20, #1                // next_depth
    mov x0, x19
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_list
    cmp w0, #']'
    b.ne 10f
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x9, #JV_ARRAY
    str x9, [x21, #JV_KIND]
    str xzr, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    mov x0, #0
    b .Ljv_ret
10: // Non-empty array: growable arena array (x23=items, x24=count, x25=cap)
    mov x25, #8
    mov x0, #(8 * JV_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
11: cmp x24, x25
    b.lo 12f
    lsl x25, x25, #1
    mov x9, #JV_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x23
    mov x9, #JV_SIZE
    mul x2, x24, x9
    bl jv_memcpy
    mov x23, x26
12: mov x0, x19
    mov x1, x22
    mov x9, #JV_SIZE
    madd x2, x24, x9, x23
    bl jp_parse_value
    cbnz x0, .Ljv_ret
    add x24, x24, #1
    mov x0, x19
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_list
    cmp w0, #']'
    b.eq 15f
    cmp w0, #','
    b.ne .Ljv_exp_c_arr
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    bl jp_skip_ws
    cmp w0, #']'
    b.eq .Ljv_trail_comma
    b 11b
15: ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x9, #JV_ARRAY
    str x9, [x21, #JV_KIND]
    str x23, [x21, #JV_A]
    str x24, [x21, #JV_B]
    mov x0, #0
    b .Ljv_ret

.Ljv_obj:
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    cbz x20, .Ljv_rec_limit
    sub x22, x20, #1                // next_depth
    mov x0, x19
    bl jp_skip_ws
    cmp w0, #'}'
    b.ne 20f
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x9, #JV_OBJECT
    str x9, [x21, #JV_KIND]
    str xzr, [x21, #JV_A]
    str xzr, [x21, #JV_B]
    mov x0, #0
    b .Ljv_ret
20: // Non-empty object: growable arena KV array (x23=kvs, x24=count, x25=cap)
    mov x25, #8
    mov x0, #(8 * JKV_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
21: mov x0, x19
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_obj
    cmp w0, #'"'
    b.ne .Ljv_key_str
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    add x1, sp, #96                 // key STR
    bl jp_parse_str_body
    cbnz x0, .Ljv_ret
    mov x0, x19
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_obj
    cmp w0, #':'
    b.ne .Ljv_exp_colon
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    // Parse value into scratch [sp, #112..135]
    mov x0, x19
    mov x1, x22
    add x2, sp, #112
    bl jp_parse_value
    cbnz x0, .Ljv_ret

    // a key that is there already keeps its place and gets the new value (IndexMap)
    mov x0, x23
    mov x1, x24
    mov x2, x25
    add x3, sp, #96
    bl jp_key_find
    cbnz x0, 25f
    cmp x24, x25
    b.lo 24f
    lsl x25, x25, #1
    mov x0, x23
    mov x1, x24
    mov x2, x25
    bl jp_key_room
    mov x23, x0
24: mov x9, #JKV_SIZE
    madd x10, x24, x9, x23
    ldp x11, x12, [sp, #96]
    stp x11, x12, [x10, #JKV_KEY_P]
    mov x26, x10
    mov x0, x23
    mov x1, x24
    mov x2, x25
    bl jp_key_enter
    add x24, x24, #1
    mov x0, x26
25: ldp x11, x12, [sp, #112]
    ldr x13, [sp, #128]
    stp x11, x12, [x0, #JKV_VAL]
    str x13, [x0, #(JKV_VAL + 16)]

26: mov x0, x19
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_obj
    cmp w0, #'}'
    b.eq 27f
    cmp w0, #','
    b.ne .Ljv_exp_c_obj
    ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x0, x19
    bl jp_skip_ws
    tbnz w0, #31, .Ljv_eof_val
    cmp w0, #'}'
    b.eq .Ljv_trail_comma
    b 21b
27: ldr x9, [x19, #JP_POS]
    add x9, x9, #1
    str x9, [x19, #JP_POS]
    mov x9, #JV_OBJECT
    str x9, [x21, #JV_KIND]
    str x23, [x21, #JV_A]
    str x24, [x21, #JV_B]
    mov x0, #0
    b .Ljv_ret

.Ljv_eof_val:
    mov x0, x19
    ADDR x1, jv_e_eof_val
    mov x2, #jv_e_eof_val_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_eof_list:
    mov x0, x19
    ADDR x1, jv_e_eof_list
    mov x2, #jv_e_eof_list_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_eof_obj:
    mov x0, x19
    ADDR x1, jv_e_eof_obj
    mov x2, #jv_e_eof_obj_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_rec_limit:
    mov x0, x19
    ADDR x1, jv_e_rec_limit
    mov x2, #jv_e_rec_limit_len
    bl jp_err
    b .Ljv_ret
.Ljv_exp_c_arr:
    mov x0, x19
    ADDR x1, jv_e_exp_c_arr
    mov x2, #jv_e_exp_c_arr_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_exp_c_obj:
    mov x0, x19
    ADDR x1, jv_e_exp_c_obj
    mov x2, #jv_e_exp_c_obj_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_trail_comma:
    mov x0, x19
    ADDR x1, jv_e_trail_comma
    mov x2, #jv_e_trail_comma_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_key_str:
    mov x0, x19
    ADDR x1, jv_e_key_str
    mov x2, #jv_e_key_str_len
    bl jp_peek_err
    b .Ljv_ret
.Ljv_exp_colon:
    mov x0, x19
    ADDR x1, jv_e_exp_colon
    mov x2, #jv_e_exp_colon_len
    bl jp_peek_err
.Ljv_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// int64_t jsonv_parse(const uint8_t *p, uint64_t n, JSONV *out, JSONV_ERR *err)
// Returns 0 on success, 1 on JSON error (*err populated if non-NULL).
FN(jsonv_parse)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: JP state (32 bytes)
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    mov x22, x3                     // err
    str x19, [sp, #(48 + JP_PTR)]
    str x20, [sp, #(48 + JP_LEN)]
    str xzr, [sp, #(48 + JP_POS)]
    str x22, [sp, #(48 + JP_ERR)]
    cbz x22, 1f
    stp xzr, xzr, [x22, #0]
    stp xzr, xzr, [x22, #16]
1:  // Validate UTF-8 first
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbnz x0, 2f
    add x0, sp, #48
    ADDR x1, jv_e_bad_utf8
    mov x2, #jv_e_bad_utf8_len
    bl jp_peek_err
    b 9f
2:  add x0, sp, #48
    mov x1, #127                    // serde_json recursion limit 128 (127 nested containers OK, 128th fails)
    mov x2, x21
    bl jp_parse_value
    cbnz x0, 9f
    add x0, sp, #48
    bl jp_skip_ws
    tbnz w0, #31, 8f
    add x0, sp, #48
    ADDR x1, jv_e_trail_chars
    mov x2, #jv_e_trail_chars_len
    bl jp_peek_err
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(jsonv_parse)

// ============================================================================
// SECTION 5: jsonv_write, jsonv_canonical, jsonv_get
// ============================================================================

// void jsonv_write(const JSONV *v)
FN(jsonv_write)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: 32-byte f64 format buf
    mov x19, x0
    ldr x9, [x19, #JV_KIND]
    cbz x9, .Ljw_null
    cmp x9, #JV_BOOL
    b.eq .Ljw_bool
    cmp x9, #JV_U64
    b.eq .Ljw_u64
    cmp x9, #JV_I64
    b.eq .Ljw_i64
    cmp x9, #JV_F64
    b.eq .Ljw_f64
    cmp x9, #JV_STR
    b.eq .Ljw_str
    cmp x9, #JV_ARRAY
    b.eq .Ljw_arr
    cmp x9, #JV_OBJECT
    b.eq .Ljw_obj
    b .Ljw_ret

.Ljw_null:
    ADDR x0, jv_lit_null
    mov x1, #4
    bl SYM(out_bytes)
    b .Ljw_ret

.Ljw_bool:
    ldr x9, [x19, #JV_A]
    cbz x9, 1f
    ADDR x0, jv_lit_true
    mov x1, #4
    bl SYM(out_bytes)
    b .Ljw_ret
1:  ADDR x0, jv_lit_false
    mov x1, #5
    bl SYM(out_bytes)
    b .Ljw_ret

.Ljw_u64:
    ldr x0, [x19, #JV_A]
    bl SYM(out_u64)
    b .Ljw_ret

.Ljw_i64:
    ldr x0, [x19, #JV_A]
    bl SYM(out_i64)
    b .Ljw_ret

.Ljw_f64:
    ldr x0, [x19, #JV_A]
    add x1, sp, #48
    bl SYM(f64_format)
    mov x1, x0
    add x0, sp, #48
    bl SYM(out_bytes)
    b .Ljw_ret

.Ljw_str:
    ldp x0, x1, [x19, #JV_A]
    bl SYM(out_quoted)
    b .Ljw_ret

.Ljw_arr:
    ADDR x0, jv_lit_lbr
    mov x1, #1
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #JV_A]      // items, count
    mov x22, #0
2:  cmp x22, x21
    b.hs 25f
    cbz x22, 21f
    ADDR x0, jv_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
21: mov x9, #JV_SIZE
    madd x0, x22, x9, x20
    bl SYM(jsonv_write)
    add x22, x22, #1
    b 2b
25: ADDR x0, jv_lit_rbr
    mov x1, #1
    bl SYM(out_bytes)
    b .Ljw_ret

.Ljw_obj:
    ADDR x0, jv_lit_lcu
    mov x1, #1
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #JV_A]      // kvs, count
    mov x22, #0
3:  cmp x22, x21
    b.hs 35f
    cbz x22, 31f
    ADDR x0, jv_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
31: mov x9, #JKV_SIZE
    madd x19, x22, x9, x20
    ldp x0, x1, [x19, #JKV_KEY_P]
    bl SYM(out_quoted)
    ADDR x0, jv_lit_colon
    mov x1, #1
    bl SYM(out_bytes)
    add x0, x19, #JKV_VAL
    bl SYM(jsonv_write)
    add x22, x22, #1
    b 3b
35: ADDR x0, jv_lit_rcu
    mov x1, #1
    bl SYM(out_bytes)

.Ljw_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(jsonv_write)

// int64_t jsonv_canonical(const uint8_t *p, uint64_t n, STR *out, JSONV_ERR *err)
FN(jsonv_canonical)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87]: JSONV root (24 bytes)
    mov x19, x2                     // STR *out
    add x2, sp, #64
    // x3 = err already
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]    // saved out_len
    add x0, sp, #64
    bl SYM(jsonv_write)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21                // emitted len
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // copy dst (callee-saved across jv_memcpy!)
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl jv_memcpy
    strb wzr, [x0]
    str x21, [x20, #CTX_OUT_LEN]
    stp x23, x22, [x19]
    mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(jsonv_canonical)

// const JSONV *jsonv_get(const JSONV *obj, const uint8_t *key, uint64_t key_n)
FN(jsonv_get)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cbz x0, 8f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 8f
    ldp x19, x20, [x0, #JV_A]       // kvs, count
    mov x21, x1                     // key
    mov x22, x2                     // key_n
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    mov x9, #JKV_SIZE
    madd x10, x23, x9, x19
    ldr x11, [x10, #JKV_KEY_N]
    cmp x11, x22
    b.ne 2f
    ldr x0, [x10, #JKV_KEY_P]
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbz x0, 2f
    mov x9, #JKV_SIZE
    madd x10, x23, x9, x19
    add x0, x10, #JKV_VAL
    b 7f
2:  add x23, x23, #1
    b 1b
8:  mov x0, #0
7:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(jsonv_get)

NOTE_STACK
