; ============================================================================
;  compiler/module.asm -- modules: loading, names, visibility
;
;  A module is one source file, read and lexed on its own. Every line number
;  carries the number of its module above bit MOD_SHIFT, so a node or token says
;  where it comes from; only diagnostics.asm takes the two apart. The declaration
;  `f` of module 3 is renamed to `f@3` when it is parsed, and mod_bind renames
;  each use before the expression is checked: later passes see one program with
;  distinct names. Module 0 is the main file and keeps its names.
;
;  Rules: docs/STAGE11.md. The same in Astra: selfhost/25_modules.ast.
; ============================================================================

default rel
bits 64
%include "astra.inc"

extern ExitProcess
extern uc_winpath
%define FINAL_MAX    98304
extern CreateFileA
extern CloseHandle
extern GetFinalPathNameByHandleA
extern mem_eq
extern diag_summary
extern lex_all
extern ps_nest
extern sm_fns
extern sm_globals
extern sm_nglobal
extern sm_lookup_local
extern err_node
extern ty_kind
extern ty_elem
extern ty_sid
extern sm_struct_at
extern sm_find_struct
extern sm_has_method
extern sys_file_exists

global mod_n
global mod_cur
global mod_lexing
global mod_load_program
global mod_select
global mod_show
global mod_scan_structs
global mod_own_name
global mod_qual_at
global mod_type_name
global mod_mangle_decl
global mod_bind
global mod_bad_name
global mod_plain
global mod_put_type
global mod_exposed
global mod_enum
global mod_type
global mod_private
global mod_span
global mod_shown
global mod_typed
global mod_runtime
global mod_add_struct
global mod_first_import
global import_fits
global import_next
global find_struct
global resolve
global fatal_limit
global text_eq
global mod_at
global ps_token
global set_at
global err_at
global at_line
global at_col
global at_span
global mq_len
global dup_b2
global k_alloc
global k_puts
global k_putc
global k_cstr
global k_i64

extern gn_recs
extern gn_n
extern gn_declare
extern dg_inst

; ---- one module
%define MP_PATH     0           ; what it is: std.name or the file's final path
%define MP_PLEN     8
%define MP_REAL     16          ; what to open (NUL-terminated)
%define MP_FILE     24          ; what diagnostics call it (NUL-terminated)
%define MP_SRC      32
%define MP_SLEN     40
%define MP_NS       48          ; the name in front of the dot
%define MP_NLEN     56
%define MP_TOKS     64
%define MP_NTOK     72
%define MP_OPEN     80          ; its imports are being loaded
%define MP_PARENT   88          ; the module that loaded it, and on which line
%define MP_LINE     96
%define MP_IMPS     104         ; head and tail of its imports
%define MP_TAIL     112
%define MP_STD      120
%define MP_SIZE     128
%define MAX_IMPS    4096
; ---- one import: module, next, standard
%define IM_MOD      0
%define IM_NEXT     4
%define IM_STD      8
%define IM_SIZE     16
; ---- one struct name
%define MS_NAME     0
%define MS_NLEN     8
%define MS_LINE     16
%define MS_FLAGS    20
%define MS_SIZE     24
%define MAX_MSTR    4096

%define MAX_CAND    64
%define KD_FN       0
%define KD_VAR      1
%define KD_TYPE     2                   ; KD_GEN is in astra.inc
%define UNKNOWN     0
%define REPORTED    -1

; FN n: a frame with n bytes of locals from [rbp-64] down and 48 bytes for calls;
; every register the callers may hold is saved. RET restores.
%macro FN 1
        push    rbp
        mov     rbp, rsp
        sub     rsp, ((%1 + 56 + 48 + 15) & -16)
        mov     [rbp-8], rbx
        mov     [rbp-16], rsi
        mov     [rbp-24], rdi
        mov     [rbp-32], r12
        mov     [rbp-40], r13
        mov     [rbp-48], r14
        mov     [rbp-56], r15
%endmacro
%macro RET_FN 0
        mov     rbx, [rbp-8]
        mov     rsi, [rbp-16]
        mov     rdi, [rbp-24]
        mov     r12, [rbp-32]
        mov     r13, [rbp-40]
        mov     r14, [rbp-48]
        mov     r15, [rbp-56]
        leave
        ret
%endmacro
%macro TEXT 1
        lea     rcx, [%1]
        call    k_cstr
%endmacro

section .data
align 8
mod_n:          dd 0
mod_cur:        dd 0            ; the module being parsed or checked
mod_lexing:     dd 0            ; lx_src belongs to this one
nimps:          dd 1            ; 0 ends a list
nstructs:       dd 0
ncand:          dd 0
; a qualifier: `math` or, with mq_std, `std.math`; mq_len 0 = none
mq_std:         dd 0
any_type:       dd 0                    ; mod_enum: a struct will do as well
mq_ptr:         dq 0
mq_len:         dq 0
std_root:       dq 0

section .bss
alignb 8
mods:           resb MP_SIZE * MOD_MAX
imps:           resb IM_SIZE * MAX_IMPS
structs:        resb MS_SIZE * MAX_MSTR
c_mod:          resd MAX_CAND   ; declarations with the name that is looked up
c_line:         resd MAX_CAND
c_pub:          resd MAX_CAND
c_nlen:         resd MAX_CAND
c_name:         resq MAX_CAND
at_line:        resd 1          ; where the name or import is written
at_col:         resd 1
at_span:        resd 1
finalbuf:       resb FINAL_MAX

section .rdata
w_use:          db "use"
w_std:          db "std"
w_io:           db "io"
x_empty:        db 0
x_bad:          db "@"
x_stddot:       db "std.", 0
x_stddir:       db "std/", 0
x_modfile:      db "/mod.ast", 0
x_up:           db "..\", 0
x_iofile:       db "std\io\mod.ast", 0
x_quote:        db "'", 0
x_arrow:        db " -> ", 0
x_circle:       db "circular import: ", 0
x_noread:       db "cannot read '", 0
x_badpath:      db "a module path names an .ast file", 0
x_badname:      db "a module is std.name or a file path in quotes", 0
x_nostd:        db "there is no standard module '", 0
x_nolib:        db "the standard library (folder std) is not beside the compiler", 0
x_manymods:     db "more than 250 modules in one program", 0
x_manyimps:     db "more than 4095 imports in one program", 0
x_both:         db "' is public in both '", 0
x_and:          db "' and '", 0
x_nopub:        db "' is declared without 'pub' at ", 0
x_module:       db "module '", 0
x_nofn:         db "' has no function '", 0
x_novar:        db "' has no variable '", 0
x_notype:       db "' has no type '", 0
x_exposed:      db "a public declaration uses the private struct '", 0
x_exposed_enum: db "a public declaration uses the private enum '", 0

section .text

; ------------------------------------------------------------- small things ---
; the helpers of mem.asm use rsi and rdi without saving them
%macro KEEP 2
%1:
        push    rsi
        push    rdi
        sub     rsp, 40
        call    %2
        add     rsp, 40
        pop     rdi
        pop     rsi
        ret
%endmacro
        KEEP    k_puts, b2_puts
        KEEP    k_cstr, b2_cstr
        KEEP    k_putc, b2_putc
        KEEP    k_i64, b2_i64
        KEEP    k_alloc, arena_alloc
        KEEP    k_read, sys_read_file

; text_eq(rcx = a, rdx = its length, r8 = b, r9 = its length) -> eax
text_eq:
        cmp     rdx, r9
        jne     .no
        mov     rax, r8
        mov     r8, rdx
        mov     rdx, rax
        jmp     mem_eq
.no:
        xor     eax, eax
        ret

; mod_at(ecx = module) -> rax
mod_at:
        mov     eax, ecx
        shl     rax, 7
        lea     rdx, [mods]
        add     rax, rdx
        ret

; dup_b2() -> rax = NUL-terminated copy of the text in b2, rdx = length
dup_b2:
        FN      0
        mov     rbx, [b2_len]
        lea     rcx, [rbx+1]
        call    k_alloc
        mov     rdi, rax
        mov     rsi, [b2_ptr]
        mov     rcx, rbx
        rep     movsb
        mov     byte [rdi], 0
        mov     rdx, rbx
        RET_FN

cstr_len:                               ; (rcx) -> rax
        xor     eax, eax
.l:
        cmp     byte [rcx+rax], 0
        je      .d
        inc     rax
        jmp     .l
.d:
        ret

; tail_b2() -- the text in b2 is the label of the next diagnostic
tail_b2:
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        jmp     diag_set_tail

; err_at(ecx = code) -- at at_line, at_col, at_span
err_at:
        mov     edx, [at_line]
        mov     r8d, [at_col]
        mov     r9d, [at_span]
        jmp     diag_error

; put_line(ecx = packed line) -- the line number alone
put_line:
        and     ecx, (1 << MOD_SHIFT) - 1
        jmp     k_i64

; put_file(ecx = module)
put_file:
        call    mod_at
        mov     rcx, [rax+MP_FILE]
        jmp     k_cstr

is_sep:                                 ; (cl) -> ZF set when it ends a folder
        cmp     cl, '\'
        je      .r
        cmp     cl, '/'
        je      .r
        cmp     cl, ':'
.r:
        ret

; set_at(rcx = first token, rdx = last token)
set_at:
        mov     eax, [rcx+TK_LINE]
        mov     [at_line], eax
        mov     r8d, [rcx+TK_COL]
        mov     [at_col], r8d
        mov     r9d, [rcx+TK_SLEN]
        cmp     eax, [rdx+TK_LINE]
        jne     .one
        mov     r9d, [rdx+TK_COL]
        add     r9d, [rdx+TK_SLEN]
        sub     r9d, r8d
.one:
        mov     [at_span], r9d
        ret

; ------------------------------------------------------------------ loading ---
; mod_load_program(rcx = path, rdx = source, r8 = length) -- lex the main file
; and load everything it needs; errors are counted by diagnostics
mod_load_program:
        FN      32
        mov     [rbp-64], rcx
        mov     [rbp-72], rdx
        mov     [rbp-80], r8
        mov     dword [mod_n], 1
        mov     dword [mod_cur], 0
        mov     dword [nimps], 1
        mov     dword [nstructs], 0
        lea     rbx, [mods]
        mov     [rbx+MP_REAL], rcx
        mov     [rbx+MP_FILE], rcx
        mov     [rbx+MP_SRC], rdx
        mov     [rbx+MP_SLEN], r8
        call    canon
        test    rax, rax
        jnz     .path
        mov     rcx, [rbp-64]
        call    cstr_len
        mov     rdx, rax
        mov     rax, [rbp-64]
.path:
        mov     [rbx+MP_PATH], rax
        mov     [rbx+MP_PLEN], rdx
        xor     ecx, ecx
        call    lex_module
        cmp     qword [lx_errs], 0
        jne     .out
        xor     ecx, ecx
        call    load_imports
        mov     ecx, 0
        call    mod_select
.out:
        RET_FN

; lex_module(ecx = module): MP_SRC and MP_SLEN are set
lex_module:
        FN      0
        mov     r12d, ecx
        call    mod_at
        mov     rbx, rax
        mov     [mod_lexing], r12d
        mov     eax, r12d
        shl     eax, MOD_SHIFT
        mov     [lx_base], eax
        mov     rcx, [rbx+MP_SRC]
        mov     rdx, [rbx+MP_SLEN]
        call    lex_all
        mov     rax, [lx_src]           ; a byte order mark is not part of it
        mov     [rbx+MP_SRC], rax
        mov     rax, [lx_len]
        mov     [rbx+MP_SLEN], rax
        mov     rax, [lx_toks]
        mov     [rbx+MP_TOKS], rax
        mov     rax, [lx_ntok]
        mov     [rbx+MP_NTOK], rax
        RET_FN

; load_imports(ecx = module) -- every `#use` in it, in order
load_imports:
        FN      0
        mov     r12d, ecx
        call    mod_at
        mov     rbx, rax
        mov     qword [rbx+MP_OPEN], 1
        mov     rsi, [rbx+MP_TOKS]
        mov     rdi, [rbx+MP_NTOK]
        imul    rdi, TK_SIZE
        lea     rdi, [rsi+rdi-2*TK_SIZE]        ; `#` needs two tokens after it
.token:
        cmp     rsi, rdi
        jae     .done
        cmp     dword [rsi+TK_TYPE], TT_HASH
        jne     .next
        lea     r13, [rsi+TK_SIZE]
        cmp     dword [r13+TK_TYPE], TT_IDENT
        jne     .next
        mov     rcx, [r13+TK_PTR]
        mov     edx, [r13+TK_LEN]
        lea     r8, [w_use]
        mov     r9d, 3
        call    text_eq
        test    eax, eax
        jz      .next
        add     r13, TK_SIZE
        mov     ecx, r12d
        mov     rdx, r13
        cmp     dword [r13+TK_TYPE], TT_STRLIT
        je      .file
        cmp     dword [r13+TK_TYPE], TT_IDENT
        jne     .next
        call    import_std
        jmp     .next
.file:
        call    import_file
.next:
        add     rsi, TK_SIZE
        jmp     .token
.done:
        mov     qword [rbx+MP_OPEN], 0
        RET_FN

; beside(rcx = file, NUL-terminated; rdx, r8 = path) -> rax = the path seen from
; the folder of the file, NUL-terminated
beside:
        FN      0
        mov     rbx, rcx
        mov     rsi, rdx
        mov     rdi, r8
        call    b2_reset
        cmp     byte [rsi], '/'
        je      .path
        cmp     byte [rsi], '\'
        je      .path
        cmp     byte [rsi+1], ':'       ; a path has five characters at least
        je      .path
        mov     rcx, rbx
        call    cstr_len
        mov     r12, rax
.dir:
        test    r12, r12
        jz      .path
        mov     cl, [rbx+r12-1]
        call    is_sep
        je      .cut
        dec     r12
        jmp     .dir
.cut:
        mov     rcx, rbx
        mov     rdx, r12
        call    k_puts
.path:
        mov     rcx, rsi
        mov     rdx, rdi
        call    k_puts
        call    dup_b2
        RET_FN

; canon(rcx = path) -> rax, rdx = the final path of that file, or 0
canon:
        FN      32
        xor     edx, edx                ; no access needed to ask for the name
        mov     r8d, 7
        xor     r9d, r9d
        mov     qword [rsp+32], 3       ; OPEN_EXISTING
        mov     qword [rsp+40], 0x80
        mov     qword [rsp+48], 0
        call    uc_winpath
        call    CreateFileA
        cmp     rax, -1
        je      .fail
        mov     rbx, rax
        mov     rcx, rax
        lea     rdx, [finalbuf]
        mov     r8d, FINAL_MAX
        xor     r9d, r9d
        call    GetFinalPathNameByHandleA
        mov     r12d, eax
        mov     rcx, rbx
        call    CloseHandle
        test    r12d, r12d
        jz      .fail
        cmp     r12d, FINAL_MAX
        jae     .fail
        call    b2_reset
        lea     rcx, [finalbuf]
        mov     edx, r12d
        call    k_puts
        call    dup_b2
        jmp     .out
.fail:
        xor     eax, eax
.out:
        RET_FN

; import_file(ecx = importer, rdx = its string token)
import_file:
        FN      MP_SIZE
%define NEWMOD rbp-64-MP_SIZE
        mov     r12d, ecx
        mov     r13, rdx
        mov     rcx, rdx
        call    set_at
        mov     rsi, [r13+TK_PTR]
        mov     r14d, [r13+TK_LEN]
        ; at least x.ast, and no NUL in it
        cmp     r14, 5
        jb      .invalid
        cmp     dword [rsi+r14-4], '.ast'
        jne     .invalid
        xor     ecx, ecx
.nul:
        cmp     byte [rsi+rcx], 0
        je      .invalid
        inc     rcx
        cmp     rcx, r14
        jb      .nul
        mov     ecx, r12d
        call    mod_at
        mov     rbx, rax
        mov     rcx, [rbx+MP_REAL]
        mov     rdx, rsi
        mov     r8, r14
        call    beside
        mov     [NEWMOD+MP_REAL], rax
        mov     rcx, [rbx+MP_FILE]
        mov     rdx, rsi
        mov     r8, r14
        call    beside
        mov     [NEWMOD+MP_FILE], rax
        mov     rcx, [NEWMOD+MP_REAL]
        call    canon
        test    rax, rax
        jz      .noread
        mov     [NEWMOD+MP_PATH], rax
        mov     [NEWMOD+MP_PLEN], rdx
        ; the base name: after the last separator, up to the last dot
        mov     rdi, r14
.base:
        test    rdi, rdi
        jz      .based
        mov     cl, [rsi+rdi-1]
        call    is_sep
        je      .based
        dec     rdi
        jmp     .base
.based:
        mov     rax, r14
.dot:
        dec     rax
        cmp     rax, rdi
        jle     .nodot
        cmp     byte [rsi+rax], '.'
        jne     .dot
        jmp     .named
.nodot:
        mov     rax, r14
.named:
        sub     rax, rdi
        mov     [NEWMOD+MP_NLEN], rax
        add     rdi, rsi
        mov     [NEWMOD+MP_NS], rdi
        mov     qword [NEWMOD+MP_STD], 0
        mov     ecx, r12d
        lea     rdx, [NEWMOD]
        call    enter_module
        jmp     .out
.noread:
        mov     rcx, [NEWMOD+MP_FILE]
        call    no_read
        jmp     .out
.invalid:
        lea     rcx, [x_badpath]
        call    load_error
.out:
        RET_FN

; no_read(rcx = file)
no_read:
        FN      0
        mov     rbx, rcx
        call    b2_reset
        TEXT    x_noread
        mov     rcx, rbx
        call    k_cstr
        TEXT    x_quote
        call    tail_b2
        mov     ecx, E_MODULE
        call    err_at
        RET_FN

; load_error(rcx = label)
load_error:
        FN      0
        mov     rbx, rcx
        call    cstr_len
        mov     rcx, rbx
        mov     rdx, rax
        call    diag_set_tail
        mov     ecx, E_MODULE
        call    err_at
        RET_FN

; import_std(ecx = importer, rdx = the token after `use`)
import_std:
        FN      MP_SIZE
        mov     r12d, ecx
        mov     r13, rdx
        mov     rcx, rdx
        call    set_at
        mov     rcx, [r13+TK_PTR]
        mov     edx, [r13+TK_LEN]
        lea     r8, [w_std]
        mov     r9d, 3
        call    text_eq
        test    eax, eax
        jz      .bad
        cmp     dword [r13+TK_SIZE+TK_TYPE], TT_DOT
        jne     .bad
        lea     r14, [r13+2*TK_SIZE]
        cmp     dword [r14+TK_TYPE], TT_IDENT
        jne     .bad
        mov     rcx, r13
        mov     rdx, r14
        call    set_at
        mov     rsi, [r14+TK_PTR]
        mov     edi, [r14+TK_LEN]
        mov     [NEWMOD+MP_NS], rsi
        mov     [NEWMOD+MP_NLEN], rdi
        mov     qword [NEWMOD+MP_STD], 1
        call    b2_reset
        TEXT    x_stddot
        mov     rcx, rsi
        mov     rdx, rdi
        call    k_puts
        call    dup_b2
        mov     [NEWMOD+MP_PATH], rax
        mov     [NEWMOD+MP_PLEN], rdx
        call    b2_reset
        TEXT    x_stddir
        mov     rcx, rsi
        mov     rdx, rdi
        call    k_puts
        TEXT    x_modfile
        call    dup_b2
        mov     [NEWMOD+MP_FILE], rax
        call    find_std
        mov     rbx, rax                ; 0: no library at all
        call    b2_reset
        mov     rcx, [std_root]
        call    k_cstr
        mov     rcx, [NEWMOD+MP_FILE]
        call    k_cstr
        call    dup_b2
        mov     [NEWMOD+MP_REAL], rax
        mov     rcx, rax
        call    sys_file_exists
        test    eax, eax
        jz      .missing
        mov     ecx, r12d
        lea     rdx, [NEWMOD]
        call    enter_module
        jmp     .out
.missing:
        test    rbx, rbx
        jz      .nolib
        call    b2_reset
        TEXT    x_nostd
        mov     rcx, [NEWMOD+MP_PATH]
        call    k_cstr
        TEXT    x_quote
        call    tail_b2
        mov     ecx, E_MODULE
        call    err_at
        jmp     .out
.nolib:
        lea     rcx, [x_nolib]
        call    load_error
        jmp     .out
.bad:
        lea     rcx, [x_badname]
        call    load_error
.out:
        RET_FN

; find_std() -> rax = 1 when the library was found; std_root = the folder that
; holds std\: the compiler's own, one up, or two up
find_std:
        FN      0
        xor     ebx, ebx                ; levels up
.level:
        call    b2_reset
        call    sys_self_dir
        mov     rcx, rax
        call    k_cstr
        mov     r12d, ebx
.up:
        test    r12d, r12d
        jz      .test
        TEXT    x_up
        dec     r12d
        jmp     .up
.test:
        call    dup_b2
        mov     [std_root], rax
        TEXT    x_iofile
        mov     rcx, [b2_ptr]
        call    sys_file_exists
        test    eax, eax
        jnz     .found
        inc     ebx
        cmp     ebx, 3
        jb      .level
        xor     eax, eax
        jmp     .out
.found:
        mov     eax, 1
.out:
        RET_FN

; enter_module(ecx = importer, rdx = MP_* record with path, real, file, name):
; load it unless it is there, and make it an import of the importer
enter_module:
        FN      0
        mov     r12d, ecx
        mov     rsi, rdx
        xor     r13d, r13d
.known:
        cmp     r13d, [mod_n]
        jae     .new
        mov     ecx, r13d
        call    mod_at
        mov     rbx, rax
        mov     rcx, [rbx+MP_PATH]
        mov     rdx, [rbx+MP_PLEN]
        mov     r8, [rsi+MP_PATH]
        mov     r9, [rsi+MP_PLEN]
        call    text_eq
        test    eax, eax
        jnz     .there
        inc     r13d
        jmp     .known
.there:
        mov     ecx, r12d
        mov     edx, r13d
        cmp     qword [rbx+MP_OPEN], 0
        jne     .cycle
        call    add_import
        jmp     .out
.cycle:
        call    report_cycle
        jmp     .out
.new:
        cmp     dword [mod_n], MOD_MAX
        jae     .full
        mov     rcx, [rsi+MP_REAL]
        call    k_read
        test    rax, rax
        jz      .noread
        mov     [rsi+MP_SRC], rax
        mov     [rsi+MP_SLEN], rdx
        mov     qword [rsi+MP_OPEN], 0
        mov     [rsi+MP_PARENT], r12
        mov     eax, [at_line]
        mov     [rsi+MP_LINE], rax
        mov     qword [rsi+MP_IMPS], 0
        mov     qword [rsi+MP_TAIL], 0
        mov     ecx, r13d
        call    mod_at
        mov     rdi, rax
        mov     ecx, MP_SIZE
        rep     movsb
        inc     dword [mod_n]
        mov     ecx, r12d
        mov     edx, r13d
        call    add_import
        mov     ecx, r13d
        call    lex_module
        cmp     qword [lx_errs], 0
        jne     .stop
        mov     ecx, r13d
        call    load_imports
        jmp     .out
.noread:
        mov     rcx, [rsi+MP_FILE]
        call    no_read
        jmp     .out
.full:
        lea     rcx, [x_manymods]
        call    fatal_limit
.stop:
        call    diag_summary
        mov     ecx, 1
        call    ExitProcess
.out:
        RET_FN

; fatal_limit(rcx = label) -- E0203 at at_*, and stop
fatal_limit:
        FN      0
        mov     rbx, rcx
        call    cstr_len
        mov     rcx, rbx
        mov     rdx, rax
        call    diag_set_tail
        mov     ecx, E_LIMIT
        call    err_at
        call    diag_summary
        mov     ecx, 1
        call    ExitProcess

; add_import(ecx = importer, edx = module)
add_import:
        FN      0
        mov     esi, edx
        call    mod_at
        mov     rbx, rax
        mov     r12d, [nimps]
        cmp     r12d, MAX_IMPS
        jae     .full
        mov     ecx, esi
        call    mod_at
        mov     r8, [rax+MP_STD]
        mov     eax, r12d
        shl     rax, 4
        lea     rdi, [imps]
        mov     [rdi+rax+IM_MOD], esi
        mov     dword [rdi+rax+IM_NEXT], 0
        mov     [rdi+rax+IM_STD], r8d
        cmp     qword [rbx+MP_IMPS], 0
        jne     .link
        mov     [rbx+MP_IMPS], r12
        jmp     .tail
.link:
        mov     rax, [rbx+MP_TAIL]
        shl     rax, 4
        mov     [rdi+rax+IM_NEXT], r12d
.tail:
        mov     [rbx+MP_TAIL], r12
        inc     dword [nimps]
        RET_FN
.full:
        mov     rax, [rbx+MP_TOKS]
        mov     eax, [rax+TK_LINE]
        mov     [at_line], eax
        mov     dword [at_col], 1
        mov     dword [at_span], 1
        lea     rcx, [x_manyimps]
        call    fatal_limit

; report_cycle(ecx = importer, edx = a module still waiting for its imports)
report_cycle:
        FN      MOD_MAX*4
%define CHAIN rbp-64-MOD_MAX*4
        mov     r12d, ecx
        mov     r13d, edx
        xor     ebx, ebx
.walk:
        cmp     ecx, r13d
        je      .walked
        lea     rax, [CHAIN]
        mov     [rax+rbx*4], ecx
        inc     ebx
        call    mod_at
        mov     ecx, [rax+MP_PARENT]
        jmp     .walk
.walked:
        call    b2_reset
        TEXT    x_circle
        mov     ecx, r13d
        call    put_file
.link:
        test    ebx, ebx
        jz      .last
        dec     ebx
        mov     ecx, ':'
        call    k_putc
        lea     rax, [CHAIN]
        mov     r12d, [rax+rbx*4]
        mov     ecx, r12d
        call    mod_at
        mov     ecx, [rax+MP_LINE]
        call    put_line
        TEXT    x_arrow
        mov     ecx, r12d
        call    put_file
        jmp     .link
.last:
        mov     ecx, ':'
        call    k_putc
        mov     ecx, [at_line]
        call    put_line
        TEXT    x_arrow
        mov     ecx, r13d
        call    put_file
        call    tail_b2
        mov     ecx, E_CYCLE
        call    err_at
        RET_FN

; ------------------------------------------------- for the other front ends ---
; mod_select(ecx = module) -- parse this one next
mod_select:
        mov     [mod_cur], ecx
        call    mod_at
        mov     rcx, [rax+MP_TOKS]
        mov     [ps_tok], rcx
        mov     rcx, [rax+MP_NTOK]
        mov     [ps_ntok], rcx
        mov     qword [ps_i], 0
        mov     dword [ps_nest], 0
        ret

; mod_show(ecx = module) -- lx_src, lx_len and dg_filename are that module's
mod_show:
        cmp     ecx, [mod_n]
        jae     .same                   ; tests lex without modules
        mov     r8d, ecx
        call    mod_at
        mov     rcx, [rax+MP_FILE]
        mov     [dg_filename], rcx
        cmp     r8d, [mod_lexing]
        je      .same                   ; its table entry may not be complete
        mov     rcx, [rax+MP_SRC]
        mov     [lx_src], rcx
        mov     rcx, [rax+MP_SLEN]
        mov     [lx_len], rcx
.same:
        ret

; ------------------------------------------------------------------- names ---
; mod_plain(rcx = name, rdx = length) -> the same without the `@N` at its end
mod_plain:
        mov     rax, rdx
.back:
        cmp     rax, 1
        jle     .r
        dec     rax
        cmp     byte [rcx+rax], '@'
        je      .hit
        cmp     byte [rcx+rax], '0'
        jb      .r
        cmp     byte [rcx+rax], '9'
        jbe     .back
.r:
        ret
.hit:
        mov     rdx, rax
        ret

; mod_runtime(rcx = name, rdx = length) -> the name of a function of the runtime, of which
; `__mem_new[Point]` is one use
mod_runtime:
        sub     rsp, 8
        call    mod_plain
        add     rsp, 8
        xor     eax, eax
.one:
        cmp     rax, rdx
        jae     .r
        cmp     byte [rcx+rax], '#'
        je      .hit
        inc     rax
        jmp     .one
.hit:
        mov     rdx, rax
.r:
        ret

; mod_shown(rcx = name, rdx = length) -> rcx, rdx = as the source would have it: `List[Int]`
; for List#Int~, see generic.asm
mod_shown:
        xor     eax, eax
.look:
        cmp     rax, rdx
        jae     .same
        cmp     byte [rcx+rax], '#'
        je      .go
        inc     rax
        jmp     .look
.same:
        ret
.go:
        FN      0
        mov     rsi, rcx
        mov     rbx, rdx
        lea     rcx, [rdx+rdx+8]
        xor     eax, eax
.room:                                  ; a module's name may come in front of every type
        cmp     byte [rsi+rax], '@'
        jne     .counted
        add     rcx, IDENT_MAX+1
.counted:
        inc     rax
        cmp     rax, rdx
        jb      .room
        call    k_alloc
        mov     r12, rax
        mov     rdi, rax
        add     rbx, rsi                ; its end
.one:
        cmp     rsi, rbx
        jae     .done
        lodsb
        cmp     al, '#'
        je      .open
        cmp     al, '~'
        je      .close
        cmp     al, '?'
        je      .comma
        cmp     al, '@'
        je      .module
        stosb
        jmp     .one
.open:
        mov     al, '['
        stosb
        jmp     .owner
.close:
        mov     al, ']'
        stosb
        jmp     .one
.comma:
        mov     ax, ', '
        stosw
.owner:                                 ; the module of the name that begins here
        mov     rcx, rsi
        xor     edx, edx                ; depth
.find:
        cmp     rcx, rbx
        jae     .one
        mov     al, [rcx]
        inc     rcx
        cmp     al, '#'
        jne     .not_open
        inc     edx
        jmp     .find
.not_open:
        cmp     al, '?'
        je      .may_end
        cmp     al, '~'
        jne     .not_close
        dec     edx
        jns     .find
        jmp     .one
.may_end:
        test    edx, edx
        jz      .one
        jmp     .find
.not_close:
        cmp     al, '@'
        jne     .find
        test    edx, edx
        jnz     .find
        xor     eax, eax
.digit:
        cmp     rcx, rbx
        jae     .number
        movzx   r8d, byte [rcx]
        sub     r8d, '0'
        cmp     r8d, 9
        ja      .number
        imul    eax, 10
        add     eax, r8d
        inc     rcx
        jmp     .digit
.number:
        cmp     eax, [mod_n]
        jae     .one
        mov     ecx, eax
        call    mod_at
        mov     rcx, [rax+MP_NLEN]
        mov     r8, rsi
        mov     rsi, [rax+MP_NS]
        rep     movsb
        mov     rsi, r8
        mov     al, '.'
        stosb
        jmp     .one
.module:
        cmp     rsi, rbx
        jae     .done
        cmp     byte [rsi], '0'
        jb      .one
        cmp     byte [rsi], '9'
        ja      .one
        inc     rsi
        jmp     .module
.done:
        mov     rcx, r12
        mov     rdx, rdi
        sub     rdx, r12
        RET_FN

; mod_own_name(rcx = name, rdx = length) -> rax, rdx = what the declaration is
; called when the current module makes it
mod_own_name:
        cmp     dword [mod_cur], 0
        jne     .make
        mov     rax, rcx
        ret
.make:
        FN      0
        mov     rbx, rcx
        mov     rsi, rdx
        call    b2_reset
        mov     rcx, rbx
        mov     rdx, rsi
        call    k_puts
        mov     ecx, '@'
        call    k_putc
        mov     ecx, [mod_cur]
        call    k_i64
        call    dup_b2
        RET_FN

; mod_mangle_decl(rcx = top-level node of the current module)
mod_mangle_decl:
        cmp     dword [mod_cur], 0
        jne     .go
        ret
.go:
        FN      0
        mov     rbx, rcx
        mov     eax, [rbx+NA_KIND]
        cmp     eax, N_FN
        je      .fn
        cmp     eax, N_VARDECL
        je      .named
        cmp     eax, N_STRUCT
        jne     .out
.named:
        mov     rcx, [rbx+NA_B]
        mov     edx, [rbx+NA_LEN]
        call    mod_own_name
        mov     [rbx+NA_B], rax
        mov     [rbx+NA_LEN], edx
        mov     rcx, [rbx+NA_A]         ; the token, for the backends
        mov     [rcx+TK_PTR], rax
        mov     [rcx+TK_LEN], edx
        jmp     .out
.fn:
        mov     rcx, [rbx+NA_A]
        mov     edx, [rbx+NA_LEN]
        call    mod_own_name
        mov     [rbx+NA_A], rax
        mov     [rbx+NA_LEN], edx
.out:
        RET_FN

; mod_put_type(rcx = struct name, rdx = length, r8 = where to write text(rcx, rdx))
; -- `math.Point` for a struct of an imported module
mod_put_type:
        FN      0
        mov     rbx, rcx
        mov     r13, r8
        mov     r12, rdx
        call    mod_plain
        mov     r14, rdx
        cmp     rdx, r12
        je      .name
        lea     rax, [rdx+1]            ; the number after the @
        xor     ecx, ecx
.digit:
        cmp     rax, r12
        jae     .number
        movzx   edx, byte [rbx+rax]
        imul    ecx, ecx, 10
        lea     ecx, [rcx+rdx-'0']
        inc     rax
        jmp     .digit
.number:
        test    ecx, ecx
        jz      .name
        call    mod_at
        mov     rcx, [rax+MP_NS]
        mov     rdx, [rax+MP_NLEN]
        call    r13
        lea     rcx, [x_stddot+3]
        mov     edx, 1
        call    r13
.name:
        mov     rcx, rbx
        mov     rdx, r14
        call    mod_shown
        call    r13
        RET_FN

; mod_add_struct(rcx = name, rdx = length, r8d = line, r9d = flags) -- List[Int]
mod_add_struct:
        mov     eax, [nstructs]
        cmp     eax, MAX_MSTR           ; there are not so many instances
        jae     .r
        inc     dword [nstructs]
        imul    eax, eax, MS_SIZE
        lea     r10, [structs]
        add     rax, r10
        mov     [rax+MS_NAME], rcx
        mov     [rax+MS_NLEN], rdx
        mov     [rax+MS_LINE], r8d
        mov     [rax+MS_FLAGS], r9d
.r:
        ret

; mod_first_import() -> eax = the first import of the current module, 0 = none
mod_first_import:
        sub     rsp, 40
        mov     ecx, [mod_cur]
        call    mod_at
        mov     eax, [rax+MP_IMPS]
        add     rsp, 40
        ret

; import_next(ecx = import) -> eax = the next one or 0, edx = the module of this one
import_next:
        shl     rcx, 4
        lea     rax, [imps]
        mov     edx, [rax+rcx+IM_MOD]
        mov     eax, [rax+rcx+IM_NEXT]
        ret

; written_vis(rcx = token of a declaration, rdx = first token of the module) -> eax = FL_PUB
; when `pub` is in front of it
written_vis:
        xor     eax, eax
.modifier:
        sub     rcx, TK_SIZE
        cmp     rcx, rdx
        jb      .r
        mov     r8d, [rcx+TK_TYPE]
        cmp     r8d, TT_PRIV
        je      .modifier
        cmp     r8d, TT_PROT
        je      .modifier
        cmp     r8d, TT_INLINE
        je      .modifier
        cmp     r8d, TT_ASYNC
        je      .modifier
        cmp     r8d, TT_PUB
        jne     .r
        mov     eax, FL_PUB
        jmp     .modifier
.r:
        ret

; mod_scan_structs() -- every struct name of every module, before anything is
; parsed: a type can be used before its declaration. Also the generic functions, to tell
; `max[Int](1)` from an element of an array
mod_scan_structs:
        FN      8
        xor     r12d, r12d
.module:
        cmp     r12d, [mod_n]
        jae     .done
        mov     [mod_cur], r12d
        mov     ecx, r12d
        call    mod_at
        mov     r13, [rax+MP_TOKS]
        mov     rsi, r13
        mov     r14, [rax+MP_NTOK]
        imul    r14, TK_SIZE
        lea     r14, [rsi+r14-TK_SIZE]
        mov     dword [rbp-64], 0       ; depth of braces
.token:
        cmp     rsi, r14
        jae     .next_module
        mov     eax, [rsi+TK_TYPE]
        cmp     eax, TT_STRUCT
        je      .type
        cmp     eax, TT_ENUM
        je      .type
        cmp     eax, TT_PROCESS
        je      .function
        cmp     eax, TT_LBRACE
        jne     .not_open
        inc     dword [rbp-64]
.not_open:
        cmp     eax, TT_RBRACE
        jne     .next
        dec     dword [rbp-64]
        jmp     .next
.function:
        cmp     dword [rbp-64], 0
        jg      .next
        cmp     dword [rsi+TK_SIZE+TK_TYPE], TT_IDENT
        jne     .next
        cmp     dword [rsi+2*TK_SIZE+TK_TYPE], TT_LBRACKET
        jne     .next
        mov     rcx, rsi
        mov     rdx, r13
        call    written_vis
        mov     rcx, rsi
        mov     edx, eax
        call    gn_declare
        jmp     .next
.type:
        cmp     dword [rsi+TK_SIZE+TK_TYPE], TT_IDENT
        jne     .next
        mov     ebx, [nstructs]
        cmp     ebx, MAX_MSTR           ; sema reports a limit far below
        jae     .next
        mov     rcx, [rsi+TK_SIZE+TK_PTR]
        mov     edx, [rsi+TK_SIZE+TK_LEN]
        call    mod_own_name
        mov     r15, rax
        mov     rdi, rdx
        mov     rcx, rax
        call    find_struct
        test    rax, rax
        jnz     .next
        imul    ebx, ebx, MS_SIZE
        lea     rax, [structs]
        add     rbx, rax
        inc     dword [nstructs]
        mov     [rbx+MS_NAME], r15
        mov     [rbx+MS_NLEN], rdi
        mov     eax, [rsi+TK_SIZE+TK_LINE]
        mov     [rbx+MS_LINE], eax
        xor     eax, eax
        mov     ecx, FL_ENUM
        cmp     dword [rsi+TK_TYPE], TT_ENUM
        cmove   eax, ecx
        mov     [rbx+MS_FLAGS], eax
        mov     rcx, rsi
        mov     rdx, r13
        call    written_vis
        or      [rbx+MS_FLAGS], eax
        cmp     dword [rsi+TK_TYPE], TT_STRUCT
        jne     .next
        cmp     dword [rsi+2*TK_SIZE+TK_TYPE], TT_LBRACKET
        jne     .next
        mov     rcx, rsi
        mov     edx, eax
        call    gn_declare
.next:
        add     rsi, TK_SIZE
        jmp     .token
.next_module:
        inc     r12d
        jmp     .module
.done:
        mov     dword [mod_cur], 0
        RET_FN

; find_struct(rcx = name, rdx = length) -> rax = MS_* record or 0
find_struct:
        FN      0
        mov     rdi, rcx
        mov     r12, rdx
        lea     rbx, [structs]
        mov     esi, [nstructs]
.one:
        test    esi, esi
        jz      .none
        mov     rcx, rdi
        mov     rdx, r12
        mov     r8, [rbx+MS_NAME]
        mov     r9, [rbx+MS_NLEN]
        call    text_eq
        test    eax, eax
        jnz     .hit
        add     rbx, MS_SIZE
        dec     esi
        jmp     .one
.none:
        xor     eax, eax
        jmp     .out
.hit:
        mov     rax, rbx
.out:
        RET_FN

; -------------------------------------------------------------- resolution ---
; imports(ecx = import) -> eax = 1 when the qualifier fits it (or there is none)
import_fits:
        cmp     qword [mq_len], 0
        jne     .go
        mov     eax, 1
        ret
.go:
        FN      0
        mov     eax, ecx
        shl     rax, 4
        lea     rbx, [imps]
        add     rbx, rax
        cmp     dword [mq_std], 0
        je      .name
        cmp     dword [rbx+IM_STD], 0
        je      .no
.name:
        mov     ecx, [rbx+IM_MOD]
        call    mod_at
        mov     rcx, [rax+MP_NS]
        mov     rdx, [rax+MP_NLEN]
        mov     r8, [mq_ptr]
        mov     r9, [mq_len]
        call    text_eq
        jmp     .out
.no:
        xor     eax, eax
.out:
        RET_FN

; is_import() -> eax = 1 when the current module imports something the qualifier
; (mq_*) names
is_import:
        FN      0
        cmp     qword [mq_len], 0
        je      .no
        mov     ecx, [mod_cur]
        call    mod_at
        mov     ebx, [rax+MP_IMPS]
.one:
        test    ebx, ebx
        jz      .no
        mov     ecx, ebx
        call    import_fits
        test    eax, eax
        jnz     .out
        shl     rbx, 4
        lea     rax, [imps]
        mov     ebx, [rax+rbx+IM_NEXT]
        jmp     .one
.no:
        xor     eax, eax
.out:
        RET_FN

; find_all(ecx = kind, rdx = name, r8 = length) -- fill the c_* tables with every
; declaration of that name, whatever its module
find_all:
        FN      32
        mov     [rbp-64], ecx
        mov     rsi, rdx
        mov     rdi, r8
        mov     dword [ncand], 0
        test    r8, r8
        jz      .done
        mov     rbx, [sm_fns]
        mov     r12, [sm_nfunc]
        mov     r13d, MOD_FN_SIZE
        cmp     ecx, KD_FN
        je      .one
        mov     rbx, [sm_globals]
        mov     r12, [sm_nglobal]
        mov     r13d, MOD_GLOB_SIZE
        cmp     ecx, KD_VAR
        je      .one
        lea     rbx, [structs]
        mov     r12d, [nstructs]
        mov     r13d, MS_SIZE
        cmp     ecx, KD_GEN
        jne     .one
        lea     rbx, [gn_recs]
        mov     r12, [gn_n]
        mov     r13d, MOD_GEN_SIZE
.one:
        test    r12, r12
        jz      .done
        cmp     dword [rbp-64], KD_GEN
        jne     .name
        cmp     dword [rbx+MOD_GEN_FN], 0
        je      .next
.name:
        ; every table starts with name, length
        mov     r14, [rbx+8]
        cmp     r14, rdi
        jb      .next
        mov     rax, [rbx]
        je      .text
        cmp     byte [rax+rdi], '@'
        jne     .next
.text:
        mov     rcx, rax
        mov     rdx, rsi
        mov     r8, rdi
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     r15d, [ncand]
        cmp     r15d, MAX_CAND
        jae     .done
        inc     dword [ncand]
        lea     rdx, [c_name]
        mov     rax, [rbx]
        mov     [rdx+r15*8], rax
        lea     rdx, [c_nlen]
        mov     [rdx+r15*4], r14d
        mov     eax, [rbx+MS_LINE]
        mov     ecx, [rbx+MS_FLAGS]
        cmp     dword [rbp-64], KD_TYPE
        jae     .where
        mov     r8, [rbx+MOD_FN_NODE]
        cmp     dword [rbp-64], KD_FN
        je      .node
        mov     r8, [rbx+MOD_GLOB_NODE]
.node:
        mov     eax, [r8+NA_LINE]
        mov     ecx, [r8+NA_FLAGS]
.where:
        lea     rdx, [c_line]
        mov     [rdx+r15*4], eax
        shr     eax, MOD_SHIFT
        lea     rdx, [c_mod]
        mov     [rdx+r15*4], eax
        and     ecx, FL_PUB
        lea     rdx, [c_pub]
        mov     [rdx+r15*4], ecx
.next:
        add     rbx, r13
        dec     r12
        jmp     .one
.done:
        RET_FN

; cand_of(ecx = module) -> eax = its entry in the c_* tables, or -1
cand_of:
        xor     eax, eax
        lea     rdx, [c_mod]
.l:
        cmp     eax, [ncand]
        jae     .none
        cmp     [rdx+rax*4], ecx
        je      .r
        inc     eax
        jmp     .l
.none:
        mov     eax, -1
.r:
        ret

; resolve(ecx = kind, rdx = name, r8 = length) -> rax, rdx = the declaration's
; name, or rax = UNKNOWN or REPORTED. mq_* is the qualifier, at_* the position.
resolve:
        FN      64
        mov     [rbp-64], ecx
        mov     [rbp-72], rdx
        mov     [rbp-80], r8
        call    find_all
        cmp     qword [mq_len], 0
        jne     .imports
        mov     ecx, [mod_cur]
        call    cand_of
        cmp     eax, -1
        jne     .take
.imports:
        mov     r12d, -1                ; the public one
        mov     r13d, -1                ; the first private one
        mov     ecx, [mod_cur]
        call    mod_at
        mov     ebx, [rax+MP_IMPS]
.one:
        test    ebx, ebx
        jz      .looked
        mov     ecx, ebx
        call    import_fits
        test    eax, eax
        jz      .next
        mov     eax, ebx
        shl     rax, 4
        lea     rcx, [imps]
        mov     ecx, [rcx+rax+IM_MOD]
        call    cand_of
        cmp     eax, -1
        je      .next
        lea     rcx, [c_pub]
        cmp     dword [rcx+rax*4], 0
        jne     .public
        cmp     r13d, -1
        jne     .next
        mov     r13d, eax
        jmp     .next
.public:
        cmp     r12d, -1
        jne     .second
        mov     r12d, eax
        jmp     .next
.second:
        cmp     r12d, eax
        je      .next
        mov     r14d, eax
        jmp     .ambiguous
.next:
        shl     rbx, 4
        lea     rax, [imps]
        mov     ebx, [rax+rbx+IM_NEXT]
        jmp     .one
.looked:
        mov     eax, r12d
        cmp     eax, -1
        jne     .take
        cmp     r13d, -1
        jne     .private
        cmp     qword [mq_len], 0
        jne     .missing
        xor     eax, eax
        jmp     .out
.take:
        lea     rcx, [c_nlen]
        mov     edx, [rcx+rax*4]
        lea     rcx, [c_name]
        mov     rax, [rcx+rax*8]
        jmp     .out
.ambiguous:
        call    .quoted
        TEXT    x_both
        lea     rcx, [c_mod]
        mov     ecx, [rcx+r12*4]
        call    put_title
        TEXT    x_and
        lea     rcx, [c_mod]
        mov     ecx, [rcx+r14*4]
        call    put_title
        TEXT    x_quote
        mov     ebx, E_AMBIG
        jmp     .report
.private:
        call    .quoted
        TEXT    x_nopub
        lea     rcx, [c_line]
        mov     ebx, [rcx+r13*4]
        mov     ecx, ebx
        shr     ecx, MOD_SHIFT
        call    put_file
        mov     ecx, ':'
        call    k_putc
        mov     ecx, ebx
        call    put_line
        mov     ebx, E_PRIVATE
        jmp     .report
.missing:
        call    b2_reset
        TEXT    x_module
        cmp     dword [mq_std], 0
        je      .short
        TEXT    x_stddot
.short:
        mov     rcx, [mq_ptr]
        mov     rdx, [mq_len]
        call    k_puts
        lea     rcx, [x_nofn]
        mov     ebx, E_UNDEF_FN
        cmp     dword [rbp-64], KD_FN
        je      .kind
        lea     rcx, [x_novar]
        mov     ebx, E_UNDEF_VAR
        cmp     dword [rbp-64], KD_VAR
        je      .kind
        lea     rcx, [x_notype]
        mov     ebx, E_TYPE_NAME
.kind:
        call    k_cstr
        mov     rcx, [rbp-72]
        mov     rdx, [rbp-80]
        call    k_puts
        TEXT    x_quote
.report:
        call    tail_b2
        mov     ecx, ebx
        call    err_at
        mov     rax, REPORTED
.out:
        RET_FN
; b2 = 'name (the closing quote belongs to what follows)
.quoted:
        sub     rsp, 40
        call    b2_reset
        TEXT    x_quote
        mov     rcx, [rbp-72]
        mov     rdx, [rbp-80]
        call    k_puts
        add     rsp, 40
        ret

; put_title(ecx = module) -- std.name, or the file
put_title:
        sub     rsp, 40
        call    mod_at
        mov     rcx, [rax+MP_FILE]
        cmp     qword [rax+MP_STD], 0
        je      .put
        mov     rcx, [rax+MP_PATH]
.put:
        call    k_cstr
        add     rsp, 40
        ret

; ------------------------------------------------------ written qualifiers ---
; mod_qual_at(ecx = offset from ps_i) -> eax = 4 when `std.name.` is there and
; std.name is imported, 2 for an imported `name.`, else 0; sets mq_*
mod_qual_at:
        cmp     dword [mod_n], 1
        ja      .go
        mov     qword [mq_len], 0
        xor     eax, eax
        ret
.go:
        FN      0
        mov     qword [mq_len], 0
        mov     eax, ecx
        add     rax, [ps_i]
        lea     rcx, [rax+4]            ; the longest one and the name after it
        mov     r12d, 1
        cmp     rcx, [ps_ntok]
        jb      .room
        xor     r12d, r12d
        lea     rcx, [rax+2]
        cmp     rcx, [ps_ntok]
        jae     .no
.room:
        imul    rbx, rax, TK_SIZE
        add     rbx, [ps_tok]
        cmp     dword [rbx+TK_TYPE], TT_IDENT
        jne     .no
        cmp     dword [rbx+TK_SIZE+TK_TYPE], TT_DOT
        jne     .no
        test    r12d, r12d
        jz      .short
        cmp     dword [rbx+2*TK_SIZE+TK_TYPE], TT_IDENT
        jne     .short
        cmp     dword [rbx+3*TK_SIZE+TK_TYPE], TT_DOT
        jne     .short
        mov     rcx, rbx
        call    is_std
        test    eax, eax
        jz      .short
        mov     dword [mq_std], 1
        lea     rcx, [rbx+2*TK_SIZE]
        call    set_qual
        call    is_import
        test    eax, eax
        jz      .short
        mov     eax, 4
        jmp     .out
.short:
        mov     dword [mq_std], 0
        mov     rcx, rbx
        call    set_qual
        call    is_import
        test    eax, eax
        jz      .no
        mov     eax, 2
        jmp     .out
.no:
        mov     qword [mq_len], 0
        xor     eax, eax
.out:
        RET_FN

set_qual:                               ; (rcx = token)
        mov     rax, [rcx+TK_PTR]
        mov     [mq_ptr], rax
        mov     eax, [rcx+TK_LEN]
        mov     [mq_len], rax
        ret

is_std:                                 ; (rcx = token) -> eax
        mov     edx, [rcx+TK_LEN]
        mov     rcx, [rcx+TK_PTR]
        lea     r8, [w_std]
        mov     r9d, 3
        jmp     text_eq

; mod_type_name() -> rax, rdx = the struct named at ps_i, which may be another
; module's, or rax = REPORTED; ps_i stops at the last token of the name
mod_type_name:
        FN      0
        call    ps_token
        mov     r12, rax
        cmp     dword [mod_n], 1
        jbe     .plain
        xor     ecx, ecx
        call    mod_qual_at
        test    eax, eax
        jz      .here
        mov     ecx, eax
        imul    rcx, TK_SIZE
        cmp     dword [r12+rcx+TK_TYPE], TT_IDENT
        jne     .unqualified
        add     [ps_i], rax
        jmp     .here
.unqualified:
        mov     qword [mq_len], 0
.here:
        call    ps_token
        mov     rbx, rax
        mov     rcx, r12
        mov     rdx, rbx
        call    set_at
        mov     ecx, KD_TYPE
        mov     rdx, [rbx+TK_PTR]
        mov     r8d, [rbx+TK_LEN]
        call    resolve
        cmp     rax, UNKNOWN
        jne     .out
        ; not known here; the main file may have one, which is not meant
        mov     rcx, [rbx+TK_PTR]
        mov     edx, [rbx+TK_LEN]
        call    find_struct
        test    rax, rax
        mov     r12, rbx
        jz      .plain
        call    b2_reset
        mov     rcx, [rbx+TK_PTR]
        mov     edx, [rbx+TK_LEN]
        call    k_puts
        mov     ecx, '@'
        call    k_putc
        call    dup_b2
        jmp     .out
.plain:
        mov     rax, [r12+TK_PTR]
        mov     edx, [r12+TK_LEN]
.out:
        RET_FN

ps_token:
        mov     rax, [ps_i]
        imul    rax, TK_SIZE
        add     rax, [ps_tok]
        ret

; ---------------------------------------------------------- names in bodies ---
; mod_bad_name(rcx = name, rdx = length) -> eax = 1 when its error was reported
mod_bad_name:
        xor     eax, eax
        cmp     rdx, 1
        jne     .r
        cmp     byte [rcx], '@'
        sete    al
.r:
        ret

; set_name(rcx = N_IDENT node, rax, rdx = result of resolve)
set_name:
        cmp     rax, UNKNOWN
        jne     .known
        lea     rax, [x_empty]
        xor     edx, edx
.known:
        cmp     rax, REPORTED
        jne     .set
        lea     rax, [x_bad]
        mov     edx, 1
.set:
        mov     [rcx+NA_B], rax
        mov     [rcx+NA_LEN], edx
        mov     rcx, [rcx+NA_A]
        mov     [rcx+TK_PTR], rax
        mov     [rcx+TK_LEN], edx
        ret

; node_at(rcx = node) -- at_* is its position
node_at:
        mov     eax, [rcx+NA_LINE]
        mov     [at_line], eax
        mov     eax, [rcx+NA_COL]
        mov     [at_col], eax
        mov     eax, [rcx+NA_SPAN]
        mov     [at_span], eax
        ret

; is_hidden(rcx = token) -> eax = 1 when a variable of the scope or of the
; module has that name: it comes before a module
is_hidden:
        FN      0
        mov     rbx, rcx
        mov     edx, [rbx+TK_LEN]
        mov     rcx, [rbx+TK_PTR]
        call    sm_lookup_local
        test    rax, rax
        jnz     .yes
        mov     ecx, KD_VAR
        mov     rdx, [rbx+TK_PTR]
        mov     r8d, [rbx+TK_LEN]
        call    find_all
        mov     ecx, [mod_cur]
        call    cand_of
        cmp     eax, -1
        jne     .yes
        xor     eax, eax
        jmp     .out
.yes:
        mov     eax, 1
.out:
        RET_FN

; qualifier_of(rcx = expression, edx = 1 when variables come first) -> eax = 1
; when it names an imported module; sets mq_*
qualifier_of:
        FN      0
        mov     rbx, rcx
        mov     r12d, edx
        mov     qword [mq_len], 0
        cmp     dword [rbx+NA_KIND], N_IDENT
        je      .name
        cmp     dword [rbx+NA_KIND], N_MEMBER
        jne     .no
        mov     rcx, [rbx+NA_A]
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .no
        mov     rsi, [rcx+NA_A]
        mov     rcx, rsi
        call    is_std
        test    eax, eax
        jz      .no
        test    r12d, r12d
        jz      .std
        mov     rcx, rsi
        call    is_hidden
        test    eax, eax
        jnz     .no
.std:
        mov     dword [mq_std], 1
        mov     rcx, [rbx+NA_B]
        jmp     .test
.name:
        mov     rsi, [rbx+NA_A]
        test    r12d, r12d
        jz      .short
        mov     rcx, rsi
        call    is_hidden
        test    eax, eax
        jnz     .no
.short:
        mov     dword [mq_std], 0
        mov     rcx, rsi
.test:
        call    set_qual
        call    is_import
        test    eax, eax
        jnz     .out
.no:
        mov     qword [mq_len], 0
        xor     eax, eax
.out:
        RET_FN

; is_print(rcx = N_MEMBER callee) -> eax = 1 for io.print and its kin, 2 for
; std.io.print with std.io imported
is_print:
        FN      0
        mov     rbx, rcx
        mov     rdi, [rbx+NA_B]
        mov     rcx, [rdi+TK_PTR]
        mov     edx, [rdi+TK_LEN]
        call    print_name
        test    eax, eax
        jz      .out
        mov     rsi, [rbx+NA_A]
        mov     r12d, 1
        mov     r13, [rsi+NA_A]         ; N_IDENT: the token
        cmp     dword [rsi+NA_KIND], N_IDENT
        je      .io
        mov     r12d, 2
        mov     r13, [rsi+NA_B]
        cmp     dword [rsi+NA_KIND], N_MEMBER
        jne     .no
        mov     rcx, rsi
        xor     edx, edx
        call    qualifier_of
        test    eax, eax
        jz      .no
.io:
        mov     rcx, [r13+TK_PTR]
        mov     edx, [r13+TK_LEN]
        lea     r8, [w_io]
        mov     r9d, 2
        call    text_eq
        test    eax, eax
        jz      .out
        mov     eax, r12d
        jmp     .out
.no:
        xor     eax, eax
.out:
        RET_FN

; print_name(rcx = text, rdx = length) -> eax
print_name:
        cmp     rdx, 5
        je      .print
        cmp     rdx, 7
        je      .print
        cmp     rdx, 6
        je      .err
        cmp     rdx, 8
        jne     .no
.err:
        cmp     byte [rcx], 'e'
        jne     .no
        inc     rcx
        dec     rdx
.print:
        cmp     dword [rcx], 'prin'
        jne     .no
        cmp     byte [rcx+4], 't'
        jne     .no
        cmp     rdx, 5
        je      .yes
        cmp     word [rcx+5], 'ln'
        jne     .no
.yes:
        mov     eax, 1
        ret
.no:
        xor     eax, eax
        ret

; to_ident(rcx = N_MEMBER node) -- make it an N_IDENT at base .. member, and at_*
; that position; what the name stands for is set by set_name
to_ident:
        mov     rdx, [rcx+NA_A]
        cmp     dword [rdx+NA_KIND], N_MEMBER
        jne     .base
        mov     rdx, [rdx+NA_A]
.base:
        mov     eax, [rdx+NA_LINE]
        mov     r8d, [rdx+NA_COL]
        mov     r9d, [rdx+NA_SPAN]
        cmp     eax, [rcx+NA_LINE]
        jne     .span
        mov     r9d, [rcx+NA_COL]
        add     r9d, [rcx+NA_SPAN]
        sub     r9d, r8d
.span:
        mov     [rcx+NA_LINE], eax
        mov     [rcx+NA_COL], r8d
        mov     [rcx+NA_SPAN], r9d
        mov     [at_line], eax
        mov     [at_col], r8d
        mov     [at_span], r9d
        mov     dword [rcx+NA_KIND], N_IDENT
        mov     rax, [rcx+NA_B]
        mov     [rcx+NA_A], rax
        mov     rdx, [rax+TK_PTR]
        mov     [rcx+NA_B], rdx
        mov     edx, [rax+TK_LEN]
        mov     [rcx+NA_LEN], edx
        ret

; mod_span(rcx = node, rdx = an earlier one): from there to the end of the node
mod_span:
        mov     r9d, [rdx+NA_SPAN]
        mov     eax, [rdx+NA_LINE]
        cmp     eax, [rcx+NA_LINE]
        jne     .set
        mov     r8d, [rcx+NA_COL]
        add     r8d, [rcx+NA_SPAN]
        sub     r8d, [rdx+NA_COL]
        js      .set
        mov     r9d, r8d
.set:
        mov     r8d, 1
        test    r9d, r9d
        cmovz   r9d, r8d
        mov     [rcx+NA_LINE], eax
        mov     eax, [rdx+NA_COL]
        mov     [rcx+NA_COL], eax
        mov     [rcx+NA_SPAN], r9d
        ret

; mod_typed(rcx = N_TYPE) -- look up a struct or enum of which the parser only knew the
; name; NA_D = -1: reported, -3: it is neither
mod_typed:
        cmp     qword [rcx+NA_D], -2
        je      .go
        ret
.go:
        FN      0
        mov     rbx, rcx
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_kind
        mov     rcx, -1
        cmp     eax, TY_NAMED
        je      .known
        mov     rcx, -3
        cmp     eax, TY_STRUCT
        je      .struct
        cmp     eax, TY_ENUM
        jne     .known
.struct:
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_sid
        mov     ecx, eax
.known:
        mov     [rbx+NA_D], rcx
        RET_FN

; mod_type(rcx = N_MEMBER) -> eax = 1: as mod_enum, but a struct will do as well
mod_type:
        mov     dword [any_type], 1
        jmp     mod_enum.look_at
; mod_enum(rcx = N_MEMBER) -> eax = 1 when it is a value of an enum, as `Color.Red` or
; `paint.Color.Red`: then what is in front of the dot becomes an N_TYPE. A variable of
; that name comes first.
mod_enum:
        mov     dword [any_type], 0
.look_at:
        FN      0
        mov     rbx, [rcx+NA_A]         ; in front of the dot
        cmp     dword [rbx+NA_KIND], N_TYPE
        je      .typed
        mov     qword [mq_len], 0
        mov     dword [mq_std], 0
        cmp     dword [rbx+NA_KIND], N_IDENT
        je      .plain
        cmp     dword [rbx+NA_KIND], N_MEMBER
        jne     .no
        mov     rcx, [rbx+NA_A]
        mov     edx, 1
        call    qualifier_of
        test    eax, eax
        jz      .no
        mov     r12, [rbx+NA_B]         ; the name of the type
        jmp     .look
.plain:
        mov     r12, [rbx+NA_A]
        mov     rcx, r12
        call    is_hidden
        test    eax, eax
        jnz     .no
.look:
        mov     ecx, KD_TYPE
        mov     rdx, [r12+TK_PTR]
        mov     r8d, [r12+TK_LEN]
        call    find_all
        cmp     qword [mq_len], 0
        jne     .imports
        mov     ecx, [mod_cur]
        call    cand_of
        cmp     eax, -1
        je      .imports
        call    .is_enum
        jnz     .found
        jmp     .no
.imports:
        mov     ecx, [mod_cur]
        call    mod_at
        mov     esi, [rax+MP_IMPS]
.one:
        test    esi, esi
        jz      .no
        mov     ecx, esi
        call    import_fits
        test    eax, eax
        jz      .next
        mov     eax, esi
        shl     rax, 4
        lea     rcx, [imps]
        mov     ecx, [rcx+rax+IM_MOD]
        call    cand_of
        cmp     eax, -1
        je      .next
        call    .is_enum
        jnz     .found
.next:
        shl     rsi, 4
        lea     rax, [imps]
        mov     esi, [rax+rsi+IM_NEXT]
        jmp     .one
; (eax = candidate) -> flags: nz when it is an enum
.is_enum:
        sub     rsp, 40
        lea     rcx, [c_nlen]
        mov     edx, [rcx+rax*4]
        lea     rcx, [c_name]
        mov     rcx, [rcx+rax*8]
        call    find_struct
        mov     eax, [rax+MS_FLAGS]
        and     eax, FL_ENUM
        or      eax, [any_type]
        lea     rsp, [rsp+40]           ; the flags stay
        ret
.found:
        cmp     dword [rbx+NA_KIND], N_MEMBER
        jne     .resolve
        mov     rdx, [rbx+NA_A]
        cmp     dword [rdx+NA_KIND], N_MEMBER
        jne     .first
        mov     rdx, [rdx+NA_A]
.first:
        mov     rcx, rbx
        call    mod_span
.resolve:
        mov     rcx, rbx
        call    node_at
        mov     ecx, KD_TYPE
        mov     rdx, [r12+TK_PTR]
        mov     r8d, [r12+TK_LEN]
        call    resolve
        mov     dword [rbx+NA_KIND], N_TYPE
        mov     qword [rbx+NA_D], -1
        cmp     rax, UNKNOWN
        je      .yes
        cmp     rax, REPORTED
        je      .yes
        mov     rcx, rax
        call    sm_find_struct
        mov     [rbx+NA_D], rax
        jmp     .yes
.typed:
        mov     rcx, rbx
        call    mod_typed
.yes:
        mov     eax, 1
        jmp     .out
.no:
        xor     eax, eax
.out:
        RET_FN

; mod_bind(rcx = expression or 0) -- give its names their meaning, before it is
; checked: the variables in scope are known then. Follows NA_NEXT.
mod_bind:
        cmp     dword [mod_n], 1
        ja      .go
        ret
.go:
        FN      0
        mov     rbx, rcx
.node:
        test    rbx, rbx
        jz      .out
        mov     eax, [rbx+NA_KIND]
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_ARRAY
        je      .args
        cmp     eax, N_MEMBER
        je      .member
        cmp     eax, N_BINOP
        je      .two
        cmp     eax, N_INDEX
        je      .two
        cmp     eax, N_ASSIGN
        je      .two
        cmp     eax, N_UNOP
        je      .single
        cmp     eax, N_INCDEC
        je      .single
        cmp     eax, N_ADDR
        je      .single
        cmp     eax, N_DEREF
        je      .single
        jmp     .next
.two:
        mov     rcx, [rbx+NA_A]
        call    mod_bind
        mov     rcx, [rbx+NA_B]
        call    mod_bind
        jmp     .next
.single:
        mov     rcx, [rbx+NA_A]
        call    mod_bind
        ; `&m.f()` covers the call, whose length was not known to the parser
        cmp     dword [rbx+NA_KIND], N_MEMBER
        je      .next
        test    dword [rbx+NA_FLAGS], FL_POSTFIX
        jnz     .next
        mov     rcx, [rbx+NA_A]
        test    rcx, rcx
        jz      .next
        cmp     dword [rcx+NA_KIND], N_CALL
        jne     .next
        mov     eax, [rcx+NA_LINE]
        cmp     eax, [rbx+NA_LINE]
        jne     .next
        mov     eax, [rcx+NA_COL]
        add     eax, [rcx+NA_SPAN]
        sub     eax, [rbx+NA_COL]
        cmp     eax, 1
        jl      .next
        mov     [rbx+NA_SPAN], eax
        jmp     .next
.ident:
        mov     rcx, [rbx+NA_B]
        mov     edx, [rbx+NA_LEN]
        call    sm_lookup_local
        test    rax, rax
        jnz     .next
        mov     qword [mq_len], 0
        mov     rcx, rbx
        call    node_at
        mov     ecx, KD_VAR
        jmp     .set
.member:
        mov     rcx, rbx
        call    mod_enum
        test    eax, eax
        jnz     .next
        mov     rcx, [rbx+NA_A]
        mov     edx, 1
        call    qualifier_of
        test    eax, eax
        jz      .single
        mov     rcx, rbx
        call    to_ident
        mov     ecx, KD_VAR
.set:
        mov     rdx, [rbx+NA_B]
        mov     r8d, [rbx+NA_LEN]
        call    resolve
        mov     rcx, rbx
        call    set_name
        jmp     .next
.call:
        mov     rsi, [rbx+NA_A]
        mov     qword [mq_len], 0
        mov     rcx, rbx
        call    node_at
        cmp     dword [rsi+NA_KIND], N_IDENT
        je      .callee
        cmp     dword [rsi+NA_KIND], N_MEMBER
        jne     .next                   ; not callable; its arguments are not looked at
        mov     rcx, rsi
        call    is_print
        test    eax, eax
        jz      .not_print
        cmp     eax, 1
        je      .args
        mov     rcx, [rsi+NA_A]         ; std.io.print is io.print
        call    to_ident
        jmp     .args
.not_print:
        mov     rcx, [rsi+NA_A]
        xor     edx, edx
        call    qualifier_of
        test    eax, eax
        jz      .method
        mov     rcx, rsi                ; a variable of that name with such a method
        call    sm_has_method
        test    eax, eax
        jnz     .variable
        mov     rcx, rsi
        call    to_ident
        mov     eax, [at_span]
        mov     [rbx+NA_SPAN], eax
.callee:
        test    dword [rsi+NA_FLAGS], FL_BOUND
        jnz     .args
        mov     ecx, KD_FN
        mov     rdx, [rsi+NA_B]
        mov     r8d, [rsi+NA_LEN]
        call    resolve
        mov     rcx, rsi
        call    set_name
.args:
        mov     rcx, [rbx+NA_B]
        call    mod_bind
        jmp     .next
.variable:
        mov     eax, [rsi+NA_LINE]
        cmp     eax, [rbx+NA_LINE]
        jne     .method
        mov     eax, [rsi+NA_COL]
        add     eax, [rsi+NA_SPAN]
        sub     eax, [rbx+NA_COL]
        mov     [rbx+NA_SPAN], eax
.method:
        mov     rcx, rsi
        call    mod_type
        test    eax, eax
        jnz     .args
        mov     rcx, [rsi+NA_A]
        call    mod_bind
        jmp     .args
.next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .node
.out:
        RET_FN

; mod_private(rcx = name, rdx = length, r8 = its N_FN, r9 = node to blame) -- a method
; without `pub` that another module calls
mod_private:
        FN      0
        mov     rbx, r8
        mov     r12, rcx
        mov     r13, rdx
        mov     rsi, r9
        call    b2_reset
        TEXT    x_quote
        mov     rcx, r12
        mov     rdx, r13
        call    mod_plain
        call    mod_shown
        call    k_puts
        TEXT    x_nopub
        mov     ebx, [rbx+NA_LINE]
        mov     ecx, ebx
        shr     ecx, MOD_SHIFT
        call    put_file
        mov     ecx, ':'
        call    k_putc
        mov     ecx, ebx
        call    put_line
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    diag_set_tail
        mov     rcx, rsi
        mov     edx, E_PRIVATE
        call    err_node
        RET_FN

; mod_exposed(rcx = node to blame, edx = type, r8d = flags of the declaration)
; -- a public declaration of an imported module that needs a private struct
mod_exposed:
        FN      0
        mov     rbx, rcx
        mov     esi, edx
        test    r8d, FL_PUB
        jz      .out
        cmp     dword [dg_inst], 0      ; it was said about the generic
        jne     .out
        cmp     dword [rbx+NA_LINE], 1 << MOD_SHIFT
        jb      .out
.peel:
        mov     ecx, esi
        call    ty_kind
        mov     r12d, eax
        cmp     eax, TY_STRUCT
        je      .struct
        cmp     eax, TY_ENUM
        je      .struct
        cmp     eax, TY_PTR
        je      .elem
        cmp     eax, TY_ARRAY
        jne     .out
.elem:
        mov     ecx, esi
        call    ty_elem
        mov     esi, eax
        jmp     .peel
.struct:
        mov     ecx, esi
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     rdi, rax
        mov     rcx, [rdi]
        mov     rdx, [rdi+8]
        call    find_struct
        test    rax, rax
        jz      .out
        test    dword [rax+MS_FLAGS], FL_PUB
        jnz     .out
        call    b2_reset
        lea     rcx, [x_exposed]
        lea     rax, [x_exposed_enum]
        cmp     r12d, TY_ENUM
        cmove   rcx, rax
        call    k_cstr
        mov     rcx, [rdi]
        mov     rdx, [rdi+8]
        call    mod_plain
        call    mod_shown
        call    k_puts
        TEXT    x_quote
        call    tail_b2
        mov     rcx, rbx
        mov     edx, E_PRIVATE
        call    err_node
.out:
        RET_FN
