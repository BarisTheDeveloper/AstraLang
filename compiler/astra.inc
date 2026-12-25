; ============================================================================
;  compiler/astra.inc -- shared constants and cross-module declarations
;  This header is included by every compiler module.
; ============================================================================

%ifndef ASTRA_INC
%define ASTRA_INC

; ---------------------------------------------------------------- tokens ---
%define TT_EOF          0
%define TT_IDENT        1
%define TT_INTLIT       2
%define TT_FLOATLIT     3
%define TT_STRLIT       4
%define TT_CHARLIT      5
; the pieces of a text with values in it: `"a ${`, `} b ${`, `} c"`
%define TT_TOPEN        6
%define TT_TMID         7
%define TT_TCLOSE       8

%define TT_PROCESS      10
%define TT_TYPE         11
%define TT_INT_T        12
%define TT_FLOAT_T      13
%define TT_BOOL_T       14
%define TT_STRING_T     15
%define TT_CHAR_T       16
%define TT_VOID_T       17
%define TT_ANY_T        18
%define TT_RETURN       19
%define TT_IF           20
%define TT_ELSE         21
%define TT_WHILE        22
%define TT_FOR          23
%define TT_BREAK        24
%define TT_CONTINUE     25
%define TT_CONST        26
%define TT_GLOBAL       27
%define TT_PRIV         28
%define TT_PUB          29
%define TT_PROT         30
%define TT_INLINE       31
%define TT_ASYNC        32
%define TT_AWAIT        33
%define TT_TRUE         34
%define TT_FALSE        35
%define TT_STRUCT       36
%define TT_CLASS        37
%define TT_ENUM         38
%define TT_SWITCH       39
%define TT_CASE         40
%define TT_DEFAULT      41
%define TT_TEST         42
%define TT_ASM          43
%define TT_UNSAFE       44
%define TT_MACRO        45
%define TT_NAMESPACE    46
%define TT_MODULE       47
%define TT_EACH         48
%define TT_INIT         49
%define TT_OVERRIDE     50
%define TT_TYPES        51
%define TT_OPERATOR     52
%define TT_IMPORT       53
%define TT_NULL         54
%define TT_NEW          55
%define TT_DELETE       56

%define TT_LPAREN       60
%define TT_RPAREN       61
%define TT_LBRACE       62
%define TT_RBRACE       63
%define TT_COMMA        64
%define TT_SEMI         65
%define TT_COLON        66
%define TT_ARROW        67
%define TT_FATARROW     68
%define TT_DOT          69
%define TT_QUESTION     70
%define TT_LBRACKET     71
%define TT_RBRACKET     72
%define TT_HASH         73

%define TT_PLUS         80
%define TT_MINUS        81
%define TT_STAR         82
%define TT_SLASH        83
%define TT_PERCENT      84
%define TT_ASSIGN       85
%define TT_EQ           86
%define TT_NE           87
%define TT_SEQ          88
%define TT_SNE          89
%define TT_GT           90
%define TT_LT           91
%define TT_GE           92
%define TT_LE           93
%define TT_ANDAND       94
%define TT_OROR         95
%define TT_BANG         96
%define TT_AMP          97
%define TT_PIPE         98
%define TT_CARET        99
%define TT_TILDE        100
%define TT_SHL          101
%define TT_SHR          102
%define TT_PLUSEQ       103
%define TT_MINUSEQ      104
%define TT_STAREQ       105
%define TT_SLASHEQ      106
%define TT_AMPEQ        107
%define TT_PIPEEQ       108
%define TT_CARETEQ      109
%define TT_SHLEQ        110
%define TT_SHREQ        111
%define TT_PLUSPLUS     112
%define TT_MINUSMINUS   113

; token record (56 bytes)
%define TK_TYPE         0
%define TK_LINE         4
%define TK_COL          8
%define TK_LEN          12
%define TK_PTR          16
%define TK_VAL          24
%define TK_FVAL         32
%define TK_SLEN         40
%define TK_SPTR         48
%define TK_SIZE         56

; ------------------------------------------------------------- ast nodes ---
%define N_PROGRAM       1
%define N_FN            2
%define N_VARDECL       3
%define N_BLOCK         4
%define N_RETURN        5
%define N_IF            6
%define N_WHILE         7
%define N_FOR           8
%define N_BREAK         9
%define N_CONTINUE      10
%define N_BINOP         11
%define N_UNOP          12
%define N_INTLIT        13
%define N_FLOATLIT      14
%define N_STRLIT        15
%define N_BOOLLIT       16
%define N_IDENT         17
%define N_CALL          18
%define N_ASSIGN        19
%define N_EXPRSTMT      20
%define N_CHARLIT       21
%define N_INCDEC        22
%define N_EMPTY         23
%define N_IMPORT        24
%define N_MEMBER        25
%define N_STRUCT        26
%define N_FIELD         27
%define N_INDEX         28
%define N_ADDR          29
%define N_DEREF         30
%define N_NEW           31
%define N_DELETE        32
%define N_NULL          33
%define N_ARRAY         34  ; [a, b]: the values in NA_B, as the arguments of a call
%define N_TYPE          35  ; an enum in front of a dot; NA_D: its entry or -1
%define N_SWITCH        36  ; NA_A: the value, NA_B: the cases; check_switch makes ifs of it
%define N_CASE          37  ; NA_A: its values, NA_B: the block, NA_D: 1 for `default`

; node record (80 bytes)
%define NA_KIND         0
%define NA_OP           4
%define NA_A            8
%define NA_B            16
%define NA_C            24
%define NA_D            32
%define NA_E            40
%define NA_NEXT         48
%define NA_LINE         56
%define NA_COL          60
%define NA_TTYPE        64
%define NA_FLAGS        68
%define NA_SLOT         72
%define NA_LEN          76
%define NA_SPAN         80
%define NA_TLEN         88
%define NA_VID          96   ; per-function variable id (escape analysis), dword
%define NA_FRAME        100  ; N_FN: bytes of locals, r10 save included, 16-aligned
%define NA_ALL          104  ; the node made before this one (ast_all)
%define NA_SIZE         112

%define FL_CONST        1
%define FL_GLOBAL       2
%define FL_PARAM        4
%define FL_USED         8
%define FL_TEST         16
%define FL_INLINE       32
%define FL_ASYNC        64
%define FL_POSTFIX      128
%define FL_TOFLOAT      256  ; Int value that must be widened to Float
%define FL_BYREF        512  ; the slot holds the address of the value
%define FL_EXTERN       1024 ; N_FN: the body is in the runtime
; visibility as written on a top-level N_VARDECL, N_FN or N_STRUCT (at most one;
; none: no modifier). Recorded for the module system, no effect until then.
%define FL_PUB          2048
%define FL_PRIV         4096
%define FL_PROT         8192
%define FL_LET          16384 ; N_VARDECL: the type comes from the value
%define FL_EACH         32768 ; N_VARDECL: made by `for each`; names in its value are bound,
                              ; and it may be a copy of an array
%define FL_FOUND        65536 ; the same: its values have been looked at
%define FL_ENUM         131072 ; N_STRUCT: an enum; its N_FIELDs have the number in NA_D
%define FL_METHOD       262144 ; N_FN: declared in a struct. N_CALL: made from `a.f(b)`, its
                               ; first argument, the address of a, has been checked
%define FL_HEAP         16777216 ; N_VARDECL: the variable is on the heap. N_ADDR: so is the copy of a
                                 ; call's result it points to. N_NEW: made for one of these (sm_heap_fn)
%define FL_SELF         524288 ; N_FN: its first parameter is `self`
%define FL_GENERIC      1048576 ; N_FN, N_STRUCT: of a generic, read for itself: there is no code
%define FL_INST         2097152 ; the same: of a generic with its types
%define FL_CHECKED      8388608 ; N_FN: an instance is only checked when something calls it (FL_USED)
%define FL_BOUND        4194304 ; N_IDENT: the name of an instance or of a method, not to be
                               ; looked up. N_INTLIT: `__words[T]()`, NA_B = T

; ---------------------------------------------------------------- types ---
%define TY_UNKNOWN      0
%define TY_INT          1
%define TY_FLOAT        2
%define TY_BOOL         3
%define TY_STRING       4
%define TY_CHAR         5
%define TY_VOID         6
%define TY_ANY          7
%define TY_ERROR        8
%define TY_NULL         9    ; the type of `null`; assignable to any Ptr[T]
%define TY_STRUCT       10
%define TY_ARRAY        11
%define TY_PTR          12
%define TY_NAMED        13
%define TY_ENUM         14   ; only in the front end: sm_erase makes Int of it
%define TY_MAX          4096        ; types the front end may create
%define TY_CAP          8192        ; table size; lowering adds pointer types
; largest type in bytes; a bigger one is stored as TY_MAX_BYTES+8 so that every
; later size check can still see that it was too big
%define IDENT_MAX      1000        ; longest identifier, in bytes
%define TY_MAX_BYTES    0x1000000

; Stack frame (sema.asm sm_slot_bytes, codegen.asm emit_fn):
;   [rbp-8]            saved r10 (hidden aggregate-result destination)
;   rbp-8 .. rbp-L     parameters, locals, call blocks, snapshots (L <= FRAME_LOCAL_MAX)
;   [rbp-L-8*(i+1)]    temporary i
;   [rsp .. rsp+31]    shadow space; rsp = rbp - align16(L + 8*temps + 32)
%define FRAME_LOCAL_MAX 0x2000008   ; 32 MiB of locals + the 8-byte r10 save (E0201)
%define MAX_VARS        8192        ; variables per function (E0201)
%define MAX_VIDS        8208        ; and the parameters that are moved to the heap

; ------------------------------------------------------- error codes ------
%define E_CHAR          1    ; E0001
%define E_STR           2    ; E0002
%define E_COMMENT       3    ; E0003
%define E_SYNTAX        100  ; E0100
%define E_TYPE          101  ; E0101
%define E_UNDEF_VAR     102  ; E0102
%define E_UNDEF_FN      103  ; E0103
%define E_CONST         104  ; E0104
%define E_REDECL        105  ; E0105
%define E_NOMAIN        106  ; E0106
%define E_COND_TYPE     107  ; E0107
%define E_RETTYPE       108  ; E0108
%define E_ARGS          109  ; E0109
%define E_TOOMANY       200  ; E0200
%define E_UNIMPL        300  ; E0300
%define E_BREAK         110  ; E0110 (break/continue outside a loop)
%define E_FRAME         201  ; E0201 (too many local bytes)
%define E_TYPE_NAME     111  ; E0111 (unknown type name)
%define E_NOFIELD       112  ; E0112 (no such field)
%define E_NOTAGG        113  ; E0113 (field/index on a non-aggregate)
%define E_INDEX         114  ; E0114 (invalid index expression)
%define E_PTRTYPE       115  ; E0115 (pointer type mismatch)
%define E_NODEREF       116  ; E0116 (dereference of a non-pointer)
%define E_REDEF_STRUCT  117  ; E0117 (duplicate struct/field)
%define E_RECURSIVE     118  ; E0118 (recursive struct type)
%define E_AGGOP         119  ; E0119 (operation not defined for a struct)
%define E_ADDR          120  ; E0120 (invalid address-of)
%define E_ALLOC         121  ; E0121 (invalid allocation or pointee type)
%define E_NULL          122  ; E0122 (invalid use of null)
%define E_PTROP         123  ; E0123 (unsupported pointer operation)
%define E_DELETE        124  ; E0124 (delete of a non-pointer)
%define E_SHIFT         125  ; E0125 (shift count out of range)
%define E_ESCAPE        126  ; E0126 (invalid escape sequence)
%define E_MODULE        127  ; E0127 (a module cannot be loaded)
%define E_PRIVATE       128  ; E0128 (a private declaration of another module)
%define E_CYCLE         129  ; E0129 (circular import)
%define E_AMBIG         130  ; E0130 (two imports have the name)
%define E_GENERIC       132  ; E0132 (a generic and its types do not fit)
%define E_SWITCH        131  ; E0131 (a switch and its cases do not fit)
%define E_AGGVAL        202  ; E0202 (struct passed or used by value)
%define E_LIMIT         203  ; E0203 (a fixed compiler limit was exceeded)
%define E_UNUSED        901  ; W0001
%define W_NORETURN      902  ; W0002

; ------------------------------------------------------------ globals -----
extern arena_base
extern arena_used
extern arena_cap

extern lx_src
extern lx_len
extern lx_pos
extern lx_line
extern lx_col
extern lx_toks
extern lx_ntok
extern lx_tokcap
extern lx_errs

extern ps_tok
extern ps_ntok
extern ps_i
extern ps_prog
extern ps_errs

extern sm_errs
extern sm_nfunc
extern sm_main

extern cg_errs

extern dg_count
extern dg_filename
extern dg_last_line

extern sb_ptr
extern sb_len
extern sb_cap
extern b2_ptr
extern b2_len
extern b2_cap

; ------------------------------------------------------------ routines ----
extern arena_init
extern arena_alloc
extern sb_init
extern sb_reset
extern sb_putc
extern sb_puts
extern sb_cstr
extern sb_i64
extern sb_space
extern sb_hex
extern b2_init
extern b2_reset
extern b2_putc
extern b2_puts
extern b2_cstr
extern b2_i64
extern b2_space

; ------------------------------------------------------------ modules ----
; module.asm: a line number carries its module above bit MOD_SHIFT
%define MAX_NAMES       1024 ; names of types
%define MOD_SHIFT       24
%define MOD_MAX         250
%define MAX_PARAMS      16   ; parameters of a function; the first four arrive in registers
%define MOD_FN_SIZE     136  ; records of the tables in sema.asm, and where
%define MOD_GLOB_SIZE   48   ; their node is
%define MOD_GEN_SIZE    72   ; the same in generic.asm
%define MOD_GEN_FN      64
%define KD_GEN          3    ; resolve(): a generic function
%define MOD_FN_NPARAM   28
%define MOD_FN_NODE     16
%define MOD_GLOB_NODE   24
extern lx_base
extern mod_n
extern mod_cur

extern sys_read_file
extern sys_write_file
extern sys_mkdir
extern sys_run
extern sys_self_dir
extern sys_args
extern sys_argc
extern sys_argv
extern sys_argv_len
extern sys_file_exists
extern sys_delete
extern sys_remove_wait
extern sys_lock

extern mem_eq

extern lex_all
extern lx_emit
extern kw_lookup
extern token_name
extern parse_program
extern ps_cur
extern ps_type
extern ps_adv
extern ps_accept
extern ps_sync
extern ast_new
extern ast_all
extern parse_type_at
extern tok_text
extern sema_run
extern ty_init
extern ty_add
extern ty_find
extern ty_kind
extern ty_size
extern ty_elem
extern ty_len
extern ty_sid
extern ty_eq
extern ty_is_agg
extern ty_ptr
extern ty_array
extern ty_struct
extern ty_named
extern ty_fixup_named
extern ty_erase
extern ty_erased
extern ty_recount_arrays
extern ty_total
extern ty_overflow
extern ty_too_big
extern dg_ice_node
extern dg_too_deep
extern dg_limit_at

extern sm_lookup_fn
extern sm_lookup_local
extern sm_lookup_global
extern sm_nfunc
extern sm_fns
extern sm_main
extern sm_nlocal
extern sm_nslot
extern sm_curfn
extern sm_locals
extern codegen_run
extern diag_error
extern diag_error_at
extern diag_error_tok
extern diag_warn_at
extern diag_warn_tok
extern diag_note
extern diag_summary
extern diag_reset
extern diag_show
extern diag_lookup
extern diag_set_tail
extern diag_write
extern dg_count
extern dg_warncount
extern dg_filename
extern dg_tail_ptr
extern dg_tail_len
extern dg_last_line
extern types_assignable
extern node_name
extern type_name

%endif
