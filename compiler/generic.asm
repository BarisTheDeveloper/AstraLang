; ============================================================================
;  compiler/generic.asm -- generics: `struct List[T]` and `process max[T](...)`
;
;  Where one is used with types, `List[Int]`, its declaration is read once more
;  with T standing for Int: that is an ordinary struct or function with a name of
;  its own, List#Int~ (NASM takes these characters, a source cannot have them),
;  and nothing behind the parser knows more. It is read from a copy of its tokens,
;  as the checker writes into the tokens of names.
;
;  The declaration itself is read too, with T as TY_ERROR, the type of something
;  already reported: what is wrong whatever T is, is said once and also when
;  nothing uses it. No code is made of it (FL_GENERIC). An error that only some
;  types have carries the instance: "(in max[Point])", see dg_ctx.
;
;  Rules: docs/LANGUAGE_SPEC.md. The same in Astra: selfhost/32_generics.ast.
; ============================================================================

default rel
bits 64
%include "astra.inc"

extern ps_tok
extern ps_ntok
extern ps_i
extern ps_nest
extern ps_panic
extern ps_vis
extern ps_errs
extern ps_names
extern ps_name_id
extern ps_err
extern ps_expect
extern ps_token
extern tail_cstr
extern parse_fn
extern parse_struct
extern parse_type_nested
extern dg_count
extern tail_unknown_type
extern text_eq
extern mod_at
extern mod_own_name
extern mod_plain
extern mod_qual_at
extern mod_add_struct
extern mod_first_import
extern import_fits
extern import_next
extern find_struct
extern resolve
extern fatal_limit
extern set_at
extern err_at
extern ps_path
extern t_no_module
global is_type_word
extern at_line
extern at_col
extern at_span
extern mq_len
extern dup_b2
extern k_alloc
extern k_puts
extern k_putc
extern k_cstr
extern k_i64

global gn_recs
global gn_n
global gn_flag
global gn_declare
global gn_find
global gn_params
global gn_skip
global gn_end
global gn_param
global gn_struct
global gn_primary
global gn_next

; ---- one generic. The first four are as in the table of structs of module.asm,
; which looks through both
%define GN_NAME     0           ; as the rest of the compiler knows it: max@3
%define GN_NLEN     8
%define GN_LINE     16
%define GN_FLAGS    20
%define GN_SRC      24          ; as the source has it
%define GN_SLEN     32
%define GN_TOK      40          ; `struct` or `process`
%define GN_END      48          ; the token behind it, once it has been read
%define GN_MOD      56
%define GN_NP       60          ; how many types it has
%define GN_FN       64
%define GN_SIZE     72
%if GN_SIZE != MOD_GEN_SIZE || GN_FN != MOD_GEN_FN
%error the table of generics does not have the layout module.asm expects
%endif
%define MAX_GEN     256
; ---- one instance
%define GI_GEN      0
%define GI_NAME     8           ; List#Int~@3
%define GI_NLEN     16
%define GI_ARGS     24          ; the types
%define GI_SIZE     40
%define MAX_INST    512
%define MAX_NAME    1000       ; NASM takes 4095, and types of types grow fast
%define MAX_ARGS    4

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
; an error at the token in rcx
%macro BAD 2                    ; code, text
        mov     edx, %1
        lea     r8, [%2]
        call    gn_err
%endmacro

section .data
align 8
gn_n:           dq 0
gi_n:           dd 0
gi_next:        dd 0            ; the first one not read yet
gn_flag:        dd 0            ; what is read is a generic (FL_GENERIC) or an instance (FL_INST)
gp_n:           dd 0            ; the names in brackets of the declaration being read
gn_at:          dq 0            ; its first token

section .bss
align 8
gn_recs:        resb MAX_GEN * GN_SIZE
gi_recs:        resb MAX_INST * GI_SIZE
gp_name:        resq MAX_ARGS
gp_len:         resq MAX_ARGS
gp_ty:          resd MAX_ARGS   ; and what they stand for
ta_ty:          resd MAX_ARGS   ; the types read last

section .rdata
g_words:        db "__words"
g_main:         db "main"
g_bad:          db "@", 0
g_ident:        db "expected an identifier", 0
g_no_fn:        db "there is no generic function with this name here", 0
g_lparen:       db "expected '('", 0
g_rparen:       db "expected ')'", 0
g_rbracket:     db "expected ']'", 0
g_twice:        db "two types have this name", 0
g_four:         db "a generic has at most 4 types", 0
g_void:         db "Void and AnyType cannot stand for a type", 0
g_number:       db "the number of types is not the one of the declaration", 0
g_struct:       db "this struct needs its types in brackets", 0
g_method:       db "only a struct or a function outside of one can have types in brackets", 0
g_no_main:      db "'main' cannot be generic", 0
g_many:         db "more than 256 generic structs and functions", 0
g_inst:         db "generics are used with more than 512 different types", 0
g_long:         db "a generic and its types have a name of more than 1000 characters", 0
g_ptr:          db "Ptr#", 0
g_int:          db "Int", 0
g_float:        db "Float", 0
g_bool:         db "Bool", 0
g_string:       db "String", 0
g_char:         db "Char", 0

section .text

; gn_err(rcx = token, edx = code, r8 = text)
gn_err:
        FN      0
        mov     rbx, rcx
        mov     esi, edx
        mov     rcx, r8
        call    tail_cstr
        mov     rcx, rbx
        mov     edx, esi
        call    diag_error_tok
        inc     qword [ps_errs]
        RET_FN

; gn_find(rcx = name, rdx = length, r8d = 1 for a function) -> eax = its entry or -1
gn_find:
        FN      0
        mov     rsi, rcx
        mov     rdi, rdx
        mov     r12d, r8d
        lea     rbx, [gn_recs]
        xor     r13d, r13d
.one:
        cmp     r13, [gn_n]
        jae     .none
        cmp     [rbx+GN_FN], r12d
        jne     .next
        mov     rcx, rsi
        mov     rdx, rdi
        mov     r8, [rbx+GN_NAME]
        mov     r9, [rbx+GN_NLEN]
        call    text_eq
        test    eax, eax
        jnz     .hit
.next:
        add     rbx, GN_SIZE
        inc     r13d
        jmp     .one
.none:
        mov     r13d, -1
.hit:
        mov     eax, r13d
        RET_FN

gn_at_index:                            ; (ecx = entry) -> rax = the generic
        imul    eax, ecx, GN_SIZE
        lea     rcx, [gn_recs]
        add     rax, rcx
        ret

; gn_declare(rcx = the token `struct` or `process` in front of a name and a `[`,
; edx = visibility)
gn_declare:
        FN      0
        mov     rsi, rcx
        mov     r14d, edx
        xor     r12d, r12d
        cmp     dword [rsi+TK_TYPE], TT_PROCESS
        sete    r12b
        mov     rcx, [rsi+TK_SIZE+TK_PTR]
        mov     edx, [rsi+TK_SIZE+TK_LEN]
        call    mod_own_name
        mov     rdi, rax
        mov     r13, rdx
        mov     rcx, rax
        mov     r8d, r12d
        call    gn_find
        cmp     eax, -1
        jne     .out
        mov     rax, [gn_n]
        cmp     rax, MAX_GEN
        jb      .room
        lea     rcx, [rsi+TK_SIZE]
        mov     rdx, rcx
        call    set_at
        lea     rcx, [g_many]
        call    fatal_limit
.room:
        inc     qword [gn_n]
        mov     ecx, eax
        call    gn_at_index
        mov     [rax+GN_NAME], rdi
        mov     [rax+GN_NLEN], r13
        mov     ecx, [rsi+TK_SIZE+TK_LINE]
        mov     [rax+GN_LINE], ecx
        mov     [rax+GN_FLAGS], r14d
        mov     rcx, [rsi+TK_SIZE+TK_PTR]
        mov     [rax+GN_SRC], rcx
        mov     ecx, [rsi+TK_SIZE+TK_LEN]
        mov     [rax+GN_SLEN], rcx
        mov     [rax+GN_TOK], rsi
        mov     qword [rax+GN_END], 0
        mov     ecx, [mod_cur]
        mov     [rax+GN_MOD], ecx
        mov     [rax+GN_FN], r12d
        lea     rcx, [rsi+3*TK_SIZE]
        xor     edx, edx
.param:
        cmp     dword [rcx+TK_TYPE], TT_IDENT
        jne     .counted
        inc     edx
        add     rcx, TK_SIZE
        cmp     dword [rcx+TK_TYPE], TT_COMMA
        jne     .param
        add     rcx, TK_SIZE
        jmp     .param
.counted:
        mov     [rax+GN_NP], edx
.out:
        RET_FN

; gn_sees(rcx = name token, edx = 1 for a function) -> eax = 1 when the current module
; sees a generic called so, with the qualifier in mq_*
gn_sees:
        FN      0
        mov     rsi, rcx
        mov     r12d, edx
        lea     rbx, [gn_recs]
        mov     r13, [gn_n]
.one:
        test    r13, r13
        jz      .no
        cmp     [rbx+GN_FN], r12d
        jne     .next
        mov     rcx, [rsi+TK_PTR]
        mov     edx, [rsi+TK_LEN]
        mov     r8, [rbx+GN_SRC]
        mov     r9, [rbx+GN_SLEN]
        call    text_eq
        test    eax, eax
        jz      .next
        cmp     qword [mq_len], 0
        jne     .imports
        mov     eax, [mod_cur]
        cmp     eax, [rbx+GN_MOD]
        je      .yes
.imports:
        call    mod_first_import
        mov     edi, eax
.import:
        test    edi, edi
        jz      .next
        mov     ecx, edi
        call    import_fits
        mov     r14d, eax
        mov     ecx, edi
        call    import_next             ; eax = the next one, edx = the module
        mov     edi, eax
        test    r14d, r14d
        jz      .import
        cmp     edx, [rbx+GN_MOD]
        jne     .import
.yes:
        mov     eax, 1
        jmp     .out
.next:
        add     rbx, GN_SIZE
        dec     r13
        jmp     .one
.no:
        xor     eax, eax
.out:
        RET_FN

; gn_use(rcx = token) -> eax: is it a name with types in brackets, used as a value: 1
; `max[Int](...)`, 2 `List[Int].make(...)`? 0: no, it may be an element of an array
gn_use:
        xor     eax, eax
        cmp     dword [rcx+TK_TYPE], TT_IDENT
        jne     .r
        add     rcx, TK_SIZE
        cmp     dword [rcx+TK_TYPE], TT_LBRACKET
        jne     .r
        xor     edx, edx                ; depth
.token:
        mov     r8d, [rcx+TK_TYPE]
        add     rcx, TK_SIZE
        cmp     r8d, TT_EOF
        je      .r
        cmp     r8d, TT_SEMI
        je      .r
        cmp     r8d, TT_LBRACKET
        jne     .not_open
        inc     edx
.not_open:
        cmp     r8d, TT_RBRACKET
        jne     .token
        dec     edx
        jnz     .token
        mov     eax, 1
        cmp     dword [rcx+TK_TYPE], TT_LPAREN
        je      .r
        mov     eax, 2
        cmp     dword [rcx+TK_TYPE], TT_DOT
        je      .r
        xor     eax, eax
.r:
        ret

; gn_params(ecx = 1 when it could be `main`) -- `[T, U]` behind the name of the generic
; declared here
gn_params:
        FN      0
        call    ps_token
        mov     rbx, rax
        sub     rax, 2*TK_SIZE
        mov     [gn_at], rax
        test    ecx, ecx
        jz      .named
        cmp     dword [mod_cur], 0
        jne     .named
        mov     rcx, [rbx-TK_SIZE+TK_PTR]
        mov     edx, [rbx-TK_SIZE+TK_LEN]
        lea     r8, [g_main]
        mov     r9d, 4
        call    text_eq
        test    eax, eax
        jz      .named
        mov     rcx, rbx
        BAD     E_GENERIC, g_no_main
.named:
        call    ps_adv
        mov     dword [gp_n], 0
        mov     dword [gn_flag], FL_GENERIC
.one:
        call    ps_token
        mov     rbx, rax
        cmp     dword [rbx+TK_TYPE], TT_IDENT
        je      .name
        mov     ecx, E_SYNTAX
        lea     rdx, [g_ident]
        call    ps_err
        jmp     .end
.name:
        mov     rcx, rbx
        call    gn_param
        cmp     eax, -1
        je      .new
        mov     rcx, rbx
        BAD     E_GENERIC, g_twice
.new:
        cmp     dword [gp_n], MAX_ARGS
        jne     .room
        mov     rcx, rbx
        BAD     E_GENERIC, g_four
        jmp     .next
.room:
        mov     rcx, rbx
        mov     edx, TY_ERROR
        call    gn_bind
.next:
        call    ps_adv
        mov     ecx, TT_COMMA
        call    ps_accept
        test    eax, eax
        jnz     .one
.end:
        mov     ecx, TT_RBRACKET
        lea     rdx, [g_rbracket]
        call    ps_expect
        RET_FN

; gn_bind(rcx = name token, edx = type) -- the next name of gp_*
gn_bind:
        mov     r8d, [gp_n]
        inc     dword [gp_n]
        mov     rax, [rcx+TK_PTR]
        lea     r9, [gp_name]
        mov     [r9+r8*8], rax
        mov     eax, [rcx+TK_LEN]
        lea     r9, [gp_len]
        mov     [r9+r8*8], rax
        lea     r9, [gp_ty]
        mov     [r9+r8*4], edx
        ret

; gn_skip() -- the brackets behind the name of a method: reported
gn_skip:
        FN      0
        call    ps_token
        mov     rcx, rax
        BAD     E_GENERIC, g_method
.token:
        call    ps_type
        cmp     eax, TT_RBRACKET
        je      .done
        cmp     eax, TT_EOF
        je      .done
        call    ps_adv
        jmp     .token
.done:
        call    ps_adv
        RET_FN

; gn_end() -- the declaration at gn_at has been read
gn_end:
        FN      0
        cmp     dword [gn_flag], FL_GENERIC
        jne     .out
        mov     dword [gn_flag], 0
        mov     dword [gp_n], 0
        call    ps_token
        lea     rbx, [gn_recs]
        mov     r12, [gn_n]
        mov     rcx, [gn_at]
.one:
        test    r12, r12
        jz      .out
        cmp     [rbx+GN_TOK], rcx
        jne     .next
        mov     [rbx+GN_END], rax
.next:
        add     rbx, GN_SIZE
        dec     r12
        jmp     .one
.out:
        RET_FN

; is_type_word(ecx = kind of a token) -> eax = 1 for Int, Float, Bool, String, Char, AnyType
is_type_word:
        mov     eax, 1
        cmp     ecx, TT_INT_T
        je      .r
        cmp     ecx, TT_FLOAT_T
        je      .r
        cmp     ecx, TT_BOOL_T
        je      .r
        cmp     ecx, TT_STRING_T
        je      .r
        cmp     ecx, TT_CHAR_T
        je      .r
        cmp     ecx, TT_ANY_T
        je      .r
        xor     eax, eax
.r:
        ret

; gn_param(rcx = name token) -> eax = the type the name stands for, or -1
gn_param:
        FN      0
        mov     rsi, rcx
        xor     ebx, ebx
.one:
        cmp     ebx, [gp_n]
        jae     .none
        mov     rcx, [rsi+TK_PTR]
        mov     edx, [rsi+TK_LEN]
        lea     r8, [gp_name]
        mov     r8, [r8+rbx*8]
        lea     r9, [gp_len]
        mov     r9, [r9+rbx*8]
        call    text_eq
        test    eax, eax
        jnz     .hit
        inc     ebx
        jmp     .one
.none:
        mov     eax, -1
        jmp     .out
.hit:
        lea     rax, [gp_ty]
        mov     eax, [rax+rbx*4]
.out:
        RET_FN

; gn_peel(ecx = type, edx = 1: through arrays only) -> eax = what it is made of
gn_peel:
        FN      0
        mov     ebx, ecx
        mov     r12d, edx
.one:
        mov     ecx, ebx
        call    ty_kind
        cmp     eax, TY_ARRAY
        je      .down
        cmp     eax, TY_PTR
        jne     .done
        test    r12d, r12d
        jnz     .done
.down:
        mov     ecx, ebx
        call    ty_elem
        mov     ebx, eax
        jmp     .one
.done:
        mov     eax, ebx
        RET_FN

; gn_named(ecx = TY_NAMED) -> rcx, rdx = the name
gn_named:
        sub     rsp, 40
        call    ty_sid
        shl     rax, 4
        lea     rcx, [ps_names]
        add     rax, rcx
        mov     rcx, [rax]
        mov     rdx, [rax+8]
        add     rsp, 40
        ret

; gn_key(ecx = type) -- append it to b2 as it stands in the name of an instance
gn_key:
        FN      0
        mov     ebx, ecx
        lea     rsi, [g_int]
        cmp     ebx, TY_INT
        je      .text
        lea     rsi, [g_float]
        cmp     ebx, TY_FLOAT
        je      .text
        lea     rsi, [g_bool]
        cmp     ebx, TY_BOOL
        je      .text
        lea     rsi, [g_string]
        cmp     ebx, TY_STRING
        je      .text
        lea     rsi, [g_char]
        cmp     ebx, TY_CHAR
        je      .text
        mov     ecx, ebx
        call    ty_kind
        cmp     eax, TY_PTR
        je      .ptr
        cmp     eax, TY_ARRAY
        je      .array
        mov     ecx, ebx
        call    gn_named
        call    k_puts
        jmp     .out
.text:
        mov     rcx, rsi
        call    k_cstr
        jmp     .out
.ptr:
        TEXT    g_ptr
        mov     ecx, ebx
        call    ty_elem
        mov     ecx, eax
        call    gn_key
        mov     ecx, '~'
        call    k_putc
        jmp     .out
.array:
        mov     ecx, ebx
        mov     edx, 1
        call    gn_peel
        mov     ecx, eax
        call    gn_key
.dim:
        mov     ecx, ebx
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .out
        mov     ecx, '#'
        call    k_putc
        mov     ecx, ebx
        call    ty_len
        mov     ecx, eax
        call    k_i64
        mov     ecx, '~'
        call    k_putc
        mov     ecx, ebx
        call    ty_elem
        mov     ebx, eax
        jmp     .dim
.out:
        RET_FN

; gn_types(ecx = how many there should be, 0 = not known; rdx = name token) -- the types in
; brackets at the current token go to ta_ty. eax = 0: one of them is not known, because
; of an error or in the declaration of a generic
gn_types:
        FN      40
        mov     r12d, ecx
        mov     r13, rdx
        xor     ebx, ebx                ; how many so far
        mov     r14d, 1
        call    ps_adv
.one:
        call    ps_token
        mov     [rbp-88], rax
        call    parse_type_nested
        mov     edi, eax
        mov     ecx, eax
        xor     edx, edx
        call    gn_peel
        cmp     eax, TY_ERROR
        je      .not_known
        cmp     eax, TY_VOID
        je      .void
        cmp     eax, TY_ANY
        je      .void
        mov     r15d, eax
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_NAMED
        jne     .known
        mov     ecx, r15d
        call    gn_named
        call    find_struct
        test    rax, rax
        jnz     .known
        mov     ecx, edi
        call    tail_unknown_type       ; clobbers rsi and rdi
        mov     edi, TY_ERROR
        mov     rcx, [rbp-88]
        mov     edx, E_TYPE_NAME
        call    diag_error_tok
        inc     qword [ps_errs]
        jmp     .not_known
.void:
        mov     rcx, [rbp-88]
        BAD     E_GENERIC, g_void
.not_known:
        xor     r14d, r14d
.known:
        cmp     ebx, MAX_ARGS
        jae     .kept
        mov     [rbp-80+rbx*4], edi
.kept:
        inc     ebx
        mov     ecx, TT_COMMA
        call    ps_accept
        test    eax, eax
        jnz     .one
        mov     ecx, TT_RBRACKET
        lea     rdx, [g_rbracket]
        call    ps_expect
        test    r12d, r12d
        jz      .counted
        cmp     ebx, r12d
        je      .counted
        mov     rcx, r13
        BAD     E_GENERIC, g_number
        xor     r14d, r14d
.counted:
        mov     rax, [rbp-80]
        mov     [ta_ty], rax
        mov     rax, [rbp-72]
        mov     [ta_ty+8], rax
        mov     eax, r14d
        RET_FN

; gn_name(rcx = generic) -> rax, rdx = its name with the types in ta_ty: List#Int~@3
gn_name:
        FN      0
        mov     rbx, rcx
        call    b2_reset
        mov     rcx, [rbx+GN_SRC]
        mov     rdx, [rbx+GN_SLEN]
        call    k_puts
        mov     ecx, '#'
        xor     r12d, r12d
.arg:
        call    k_putc
        lea     rax, [ta_ty]
        mov     ecx, [rax+r12*4]
        call    gn_key
        inc     r12d
        mov     ecx, '?'
        cmp     r12d, MAX_ARGS
        jae     .done
        cmp     r12d, [rbx+GN_NP]
        jb      .arg
.done:
        mov     ecx, '~'
        call    k_putc
        cmp     dword [rbx+GN_MOD], 0
        je      .named
        mov     ecx, '@'
        call    k_putc
        mov     ecx, [rbx+GN_MOD]
        call    k_i64
.named:
        call    dup_b2
        cmp     rdx, MAX_NAME
        jbe     .out
        call    ps_token
        lea     rcx, [rax-TK_SIZE]
        mov     rdx, rcx
        call    set_at
        lea     rcx, [g_long]
        call    fatal_limit
.out:
        RET_FN

; gn_note(ecx = generic, rdx = name, r8 = length) -- it is read when everything else has been
gn_note:
        FN      0
        mov     r12d, ecx
        mov     rsi, rdx
        mov     rdi, r8
        lea     rbx, [gi_recs]
        mov     r13d, [gi_n]
.one:
        test    r13d, r13d
        jz      .new
        cmp     [rbx+GI_GEN], r12d
        jne     .next
        mov     rcx, rsi
        mov     rdx, rdi
        mov     r8, [rbx+GI_NAME]
        mov     r9, [rbx+GI_NLEN]
        call    text_eq
        test    eax, eax
        jnz     .out
.next:
        add     rbx, GI_SIZE
        dec     r13d
        jmp     .one
.new:
        cmp     dword [gi_n], MAX_INST
        jb      .room
        call    ps_token
        lea     rcx, [rax-TK_SIZE]
        mov     rdx, rcx
        call    set_at
        lea     rcx, [g_inst]
        call    fatal_limit
.room:
        inc     dword [gi_n]
        mov     [rbx+GI_GEN], r12d
        mov     [rbx+GI_NAME], rsi
        mov     [rbx+GI_NLEN], rdi
        mov     rax, [ta_ty]
        mov     [rbx+GI_ARGS], rax
        mov     rax, [ta_ty+8]
        mov     [rbx+GI_ARGS+8], rax
.out:
        RET_FN

; gn_struct(ecx = generic) -> eax = the type `List[Int]`; the current token is its name
gn_struct:
        FN      0
        mov     r12d, ecx
        call    gn_at_index
        mov     rbx, rax
        call    ps_token
        mov     rsi, rax
        call    ps_adv
        call    ps_type
        cmp     eax, TT_LBRACKET
        je      .types
        mov     rcx, rsi
        BAD     E_GENERIC, g_struct
        jmp     .error
.types:
        mov     ecx, [rbx+GN_NP]
        mov     rdx, rsi
        call    gn_types
        mov     rcx, [rbx+GN_NAME]
        mov     rdx, [rbx+GN_NLEN]
        test    eax, eax
        jnz     .known
        cmp     dword [gn_flag], FL_GENERIC
        je      .type
.error:
        mov     eax, TY_ERROR
        jmp     .out
.known:
        mov     rcx, rbx
        call    gn_name
        mov     rsi, rax
        mov     rdi, rdx
        mov     rcx, rax
        call    find_struct
        test    rax, rax
        jnz     .there
        mov     ecx, r12d
        mov     rdx, rsi
        mov     r8, rdi
        call    gn_note
        mov     rcx, rsi
        mov     rdx, rdi
        mov     r8d, [rbx+GN_LINE]
        mov     r9d, [rbx+GN_FLAGS]
        call    mod_add_struct
.there:
        mov     rcx, rsi
        mov     rdx, rdi
.type:
        call    ps_name_id
        cmp     eax, -1
        je      .error
        mov     ecx, eax
        call    ty_named
.out:
        RET_FN

; gn_primary() -> rax = N_IDENT of the function in `max[Int](...)`, N_TYPE for the struct in
; `List[Int].make(...)`, N_INTLIT for `__words[T]()`, or 0 when the current name is none
gn_primary:
        FN      16
        xor     ecx, ecx
        call    mod_qual_at
        mov     [rbp-64], rax
        call    ps_token
        mov     rbx, rax                ; where it begins
        imul    r12, [rbp-64], TK_SIZE
        add     r12, rbx                ; the name
        mov     rcx, r12
        call    gn_use
        test    eax, eax
        jz      .plain
        cmp     eax, 1
        jne     .type
        cmp     qword [rbp-64], 0
        jne     .function
        mov     rcx, [r12+TK_PTR]
        mov     edx, [r12+TK_LEN]
        lea     r8, [g_words]
        mov     r9d, 7
        call    text_eq
        test    eax, eax
        jnz     .words
.function:
        mov     rcx, r12
        mov     edx, 1
        call    gn_sees
        test    eax, eax
        jnz     .seen
        mov     ecx, [r12+2*TK_SIZE+TK_TYPE]
        call    is_type_word
        test    eax, eax
        jz      .out
        mov     rcx, rbx
        mov     rdx, r12
        call    set_at
        lea     rcx, [g_no_fn]
        call    tail_cstr
        mov     ecx, E_UNDEF_FN
        call    err_at
        inc     qword [ps_errs]
        mov     rax, [rbp-64]
        add     [ps_i], rax
.unseen:
        mov     r13d, -1
        xor     r14d, r14d
        jmp     .looked
.seen:
        mov     rax, [rbp-64]
        add     [ps_i], rax
        mov     rax, [r12+TK_PTR]
        mov     edx, [r12+TK_LEN]
        cmp     dword [mod_n], 1
        jbe     .resolved
        mov     rcx, rbx
        mov     rdx, r12
        call    set_at
        mov     ecx, KD_GEN
        mov     rdx, [r12+TK_PTR]
        mov     r8d, [r12+TK_LEN]
        call    resolve
.resolved:
        mov     r13d, -1                ; the generic
        xor     r14d, r14d              ; and how many types it has
        cmp     rax, -1                 ; an error
        je      .looked
        mov     rcx, rax
        mov     r8d, 1
        call    gn_find
        mov     r13d, eax
        mov     ecx, eax
        call    gn_at_index
        mov     r15, rax
        mov     r14d, [rax+GN_NP]
.looked:
        call    ps_adv
        mov     ecx, r14d
        mov     rdx, r12
        call    gn_types
        lea     rsi, [g_bad]
        mov     edi, 1
        cmp     r13d, -1
        je      .named
        test    eax, eax
        jz      .not_known
        mov     rcx, r15
        call    gn_name
        mov     rsi, rax
        mov     rdi, rdx
        mov     ecx, r13d
        mov     rdx, rax
        mov     r8, rdi
        call    gn_note
        jmp     .named
.not_known:
        cmp     dword [gn_flag], FL_GENERIC
        jne     .named
        mov     rsi, [r15+GN_NAME]
        mov     rdi, [r15+GN_NLEN]
.named:
        mov     ecx, TK_SIZE
        call    k_alloc
        mov     r13, rax
        mov     dword [r13+TK_TYPE], TT_IDENT
        mov     ecx, [r12+TK_LINE]
        mov     [r13+TK_LINE], ecx
        mov     ecx, [r12+TK_COL]
        mov     [r13+TK_COL], ecx
        mov     ecx, [r12+TK_SLEN]
        mov     [r13+TK_SLEN], ecx
        mov     [r13+TK_PTR], rsi
        mov     [r13+TK_LEN], edi
        mov     ecx, N_IDENT
        call    ast_new
        mov     [rax+NA_A], r13
        mov     [rax+NA_B], rsi
        mov     [rax+NA_LEN], edi
        mov     dword [rax+NA_FLAGS], FL_BOUND
        mov     r14, rax
        jmp     .place
.type:
        mov     rcx, r12
        xor     edx, edx
        call    gn_sees
        test    eax, eax
        jnz     .a_type
        mov     ecx, [r12+2*TK_SIZE+TK_TYPE]
        call    is_type_word
        test    eax, eax
        jz      .out
.a_type:
        call    parse_type_at
        mov     esi, eax
        mov     ecx, N_TYPE
        call    ast_new
        mov     r14, rax
        mov     [r14+NA_TTYPE], esi
        mov     rax, -2                 ; not looked up yet
        mov     rcx, -1                 ; reported
        cmp     esi, TY_ERROR
        cmove   rax, rcx
        mov     [r14+NA_D], rax
        jmp     .place
.plain:                                  ; `T.make()` in a generic
        cmp     qword [rbp-64], 0
        jne     .none
        cmp     dword [rbx+TK_SIZE+TK_TYPE], TT_DOT
        jne     .none
        mov     rcx, rbx
        call    gn_param
        cmp     eax, -1
        jne     .a_type
        ; `math.max[Int](1, 2)` without the '#use'
        call    ps_path
        test    eax, eax
        jz      .none
        mov     [rbp-64], rax
        imul    r12, rax, TK_SIZE
        add     r12, rbx
        mov     ecx, [r12+2*TK_SIZE+TK_TYPE]
        call    is_type_word
        test    eax, eax
        jz      .none
        mov     rcx, r12
        call    gn_use
        test    eax, eax
        jz      .none
        cmp     eax, 2
        je      .a_type
        mov     ecx, E_TYPE_NAME
        lea     rdx, [t_no_module]
        call    ps_err
        mov     rax, [rbp-64]
        add     [ps_i], rax
        jmp     .unseen
.none:
        xor     eax, eax
        jmp     .out
.words:
        call    ps_adv
        mov     ecx, 1
        mov     rdx, r12
        call    gn_types
        mov     esi, eax
        mov     ecx, N_INTLIT
        call    ast_new
        mov     r14, rax
        mov     qword [r14+NA_A], 1
        mov     dword [r14+NA_TTYPE], TY_INT
        test    esi, esi
        jz      .no_type
        mov     eax, [ta_ty]
        mov     [r14+NA_B], rax
        mov     dword [r14+NA_FLAGS], FL_BOUND
.no_type:
        mov     ecx, TT_LPAREN
        lea     rdx, [g_lparen]
        call    ps_expect
        mov     ecx, TT_RPAREN
        lea     rdx, [g_rparen]
        call    ps_expect
        mov     rdx, rbx
        jmp     .at
; the node covers everything read so far
.place:
        call    ps_token
        lea     rdx, [rax-TK_SIZE]
.at:
        mov     rcx, rbx
        call    set_at
        mov     eax, [at_line]
        mov     [r14+NA_LINE], eax
        mov     eax, [at_col]
        mov     [r14+NA_COL], eax
        mov     eax, [at_span]
        mov     [r14+NA_SPAN], eax
        mov     rax, r14
.out:
        RET_FN

; gn_next() -> rax = the declaration of the next instance, -1 when there was an error in it,
; 0 when there is no other one. Reading one can ask for more.
gn_next:
        FN      16
        xor     eax, eax
        cmp     qword [dg_count], 0
        jne     .out
        mov     ecx, [gi_next]
        cmp     ecx, [gi_n]
        jae     .out
        inc     dword [gi_next]
        imul    ecx, ecx, GI_SIZE
        lea     r12, [gi_recs]
        add     r12, rcx
        mov     ecx, [r12+GI_GEN]
        call    gn_at_index
        mov     rbx, rax
        mov     eax, [rbx+GN_MOD]
        mov     [mod_cur], eax
        ; the types
        mov     dword [gp_n], 0
        mov     rsi, [rbx+GN_TOK]
        add     rsi, 3*TK_SIZE
        xor     r13d, r13d
.type:
        cmp     r13d, [rbx+GN_NP]
        jae     .types_done
        cmp     r13d, MAX_ARGS
        jae     .types_done
        mov     rcx, rsi
        mov     edx, [r12+GI_ARGS+r13*4]
        call    gn_bind
        add     rsi, 2*TK_SIZE
        inc     r13d
        jmp     .type
.types_done:
        ; a copy of its tokens, without the names in brackets
        mov     rsi, [rbx+GN_TOK]
        mov     r14, [rbx+GN_END]
        mov     rcx, r14
        sub     rcx, rsi
        add     rcx, TK_SIZE
        call    k_alloc
        mov     [rbp-64], rax
        mov     rdi, rax
        mov     ecx, 2*TK_SIZE
        rep     movsb
.bracket:
        mov     eax, [rsi+TK_TYPE]
        add     rsi, TK_SIZE
        cmp     eax, TT_RBRACKET
        jne     .bracket
        mov     rcx, r14
        sub     rcx, rsi
        rep     movsb
        mov     ecx, TK_SIZE            ; and the end of the text
        rep     movsb
        mov     dword [rdi-TK_SIZE+TK_TYPE], TT_EOF
        mov     rax, rdi
        mov     rsi, [rbp-64]
        sub     rax, rsi
        xor     edx, edx
        mov     ecx, TK_SIZE
        div     rcx
        mov     [ps_ntok], rax
        mov     [ps_tok], rsi
        mov     qword [ps_i], 0
        mov     dword [ps_nest], 0
        mov     dword [ps_panic], 0
        ; its name; the module comes back in mod_mangle_decl
        mov     rcx, [r12+GI_NAME]
        mov     rdx, [r12+GI_NLEN]
        call    mod_plain
        mov     [rsi+TK_SIZE+TK_PTR], rcx
        mov     [rsi+TK_SIZE+TK_LEN], edx
        mov     eax, [rbx+GN_FLAGS]
        mov     [ps_vis], eax
        mov     dword [gn_flag], FL_INST
        cmp     dword [rbx+GN_FN], 0
        je      .struct
        call    parse_fn
        jmp     .read
.struct:
        call    parse_struct
.read:
        mov     dword [gn_flag], 0
        mov     dword [gp_n], 0
        mov     rcx, [ps_ntok]
        dec     rcx
        mov     [ps_i], rcx
        test    rax, rax
        jz      .nothing
        mov     ecx, [rbx+GN_FLAGS]
        or      [rax+NA_FLAGS], ecx
        jmp     .out
.nothing:
        mov     rax, -1
.out:
        RET_FN
