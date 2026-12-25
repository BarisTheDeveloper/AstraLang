; ============================================================================
;  compiler/lexer.asm -- hand-written tokenizer for Astra
;
;  Emit rule used everywhere: scan to the end of the token, advance pos/col,
;  THEN call lx_emit.  lx_emit derives the source span from lx_startpos and
;  the current lx_pos, and takes line/col from lx_tstart_*.
; ============================================================================

default rel
bits 64
%include "astra.inc"

%define LX_MAX_ERRORS 100

extern ExitProcess

global lx_src
global lx_len
global lx_pos
global lx_line
global lx_base
global lx_col
global lx_toks
global lx_ntok
global lx_tokcap
global lx_errs
global lex_all
global lx_emit
global kw_lookup
global token_name

section .data
align 8
lx_src:     dq 0
lx_len:     dq 0
lx_pos:     dq 0
lx_line:    dd 1
lx_base:    dd 0                    ; the module, above bit MOD_SHIFT of a line
lx_col:     dd 1
lx_toks:    dq 0
lx_ntok:    dq 0
lx_tokcap:  dq 0
lx_errs:    dq 0
lx_fval:    dq 0
lx_startpos:    dq 0
lx_tstart_line: dd 0
lx_tstart_col:  dd 0
; the `${` that are open: the text's line and column, and the `{` open inside
%define LX_TEXT_MAX 64
lx_tdepth:      dd 0
lx_tline:       times LX_TEXT_MAX dd 0
lx_tcol:        times LX_TEXT_MAX dd 0
lx_tbraces:     times LX_TEXT_MAX dd 0
lx_numovf:      dd 0                 ; a numeric literal overflowed 64 bits

section .rdata
align 8
c_ten:      dq 10.0
lx_text_kinds: db TT_STRLIT, TT_TOPEN, TT_TCLOSE, TT_TMID
t_lit_range: db "integer literal out of range (Int holds -9223372036854775808 to 9223372036854775807)", 0
t_lit_range_len equ $ - t_lit_range - 1
; NASM truncates labels near 4095 characters (two long names would then collide),
; and every emitted label adds a prefix to the source name
t_ident_long: db "identifier is too long (max 1000 bytes)", 0
t_ident_long_len equ $ - t_ident_long - 1
t_text_deep: db "texts are nested in ${} more than 64 deep", 0
t_text_deep_len equ $ - t_text_deep - 1
t_lx_stopped: db "note: lexing stopped after 100 errors; fix these and compile again", 10, 0
t_lx_stopped_len equ $ - t_lx_stopped - 1
t_utf16: db "this file is UTF-16; Astra source files must be UTF-8", 0
t_utf16_len equ $ - t_utf16 - 1
t_flt_range: db "numeric literal has too many digits (the digits must fit in 64 bits)", 0
t_flt_range_len equ $ - t_flt_range - 1
t_esc_allowed: db 'valid escapes are \n \t \r \0 \\ \" \', "'", ' \$', 0
t_esc_allowed_len equ $ - t_esc_allowed - 1

; keyword table: pointer, length, token id (24-byte entries)
kwtab:
        dq k_process, 7,  TT_PROCESS
        dq k_type,    4,  TT_TYPE
        dq k_int,     3,  TT_INT_T
        dq k_float,   5,  TT_FLOAT_T
        dq k_bool,    4,  TT_BOOL_T
        dq k_string,  6,  TT_STRING_T
        dq k_char,    4,  TT_CHAR_T
        dq k_void,    4,  TT_VOID_T
        dq k_any,     7,  TT_ANY_T
        dq k_return,  6,  TT_RETURN
        dq k_if,      2,  TT_IF
        dq k_else,    4,  TT_ELSE
        dq k_while,   5,  TT_WHILE
        dq k_for,     3,  TT_FOR
        dq k_break,   5,  TT_BREAK
        dq k_continue,8,  TT_CONTINUE
        dq k_const,   5,  TT_CONST
        dq k_global,  6,  TT_GLOBAL
        dq k_priv,    4,  TT_PRIV
        dq k_pub,     3,  TT_PUB
        dq k_prot,    4,  TT_PROT
        dq k_inline,  6,  TT_INLINE
        dq k_async,   5,  TT_ASYNC
        dq k_await,   5,  TT_AWAIT
        dq k_true,    4,  TT_TRUE
        dq k_false,   5,  TT_FALSE
        dq k_struct,  6,  TT_STRUCT
        dq k_class,   5,  TT_CLASS
        dq k_enum,    4,  TT_ENUM
        dq k_switch,  6,  TT_SWITCH
        dq k_case,    4,  TT_CASE
        dq k_default, 7,  TT_DEFAULT
        dq k_test,    4,  TT_TEST
        dq k_asm,     3,  TT_ASM
        dq k_unsafe,  6,  TT_UNSAFE
        dq k_macro,   5,  TT_MACRO
        dq k_namespace,9, TT_NAMESPACE
        dq k_module,  6,  TT_MODULE
        dq k_each,    4,  TT_EACH
        dq k_init,    4,  TT_INIT
        dq k_override,8,  TT_OVERRIDE
        dq k_types,   5,  TT_TYPES
        dq k_operator,8,  TT_OPERATOR
        dq k_null,    4,  TT_NULL
        dq k_new,     3,  TT_NEW
        dq k_delete,  6,  TT_DELETE
%define KW_COUNT 46

k_null:      db "null"
k_new:       db "new"
k_delete:    db "delete"
k_process:   db "process"
k_type:      db "type"
k_int:       db "Int"
k_float:     db "Float"
k_bool:      db "Bool"
k_string:    db "String"
k_char:      db "Char"
k_void:      db "Void"
k_any:       db "AnyType"
k_return:    db "return"
k_if:        db "if"
k_else:      db "else"
k_while:     db "while"
k_for:       db "for"
k_break:     db "break"
k_continue:  db "continue"
k_const:     db "const"
k_global:    db "global"
k_priv:      db "priv"
k_pub:       db "pub"
k_prot:      db "prot"
k_inline:    db "inline"
k_async:     db "async"
k_await:     db "await"
k_true:      db "true"
k_false:     db "false"
k_struct:    db "struct"
k_class:     db "class"
k_enum:      db "enum"
k_switch:    db "switch"
k_case:      db "case"
k_default:   db "default"
k_test:      db "test"
k_asm:       db "asm"
k_unsafe:    db "unsafe"
k_macro:     db "macro"
k_namespace: db "namespace"
k_module:    db "module"
k_each:      db "each"
k_init:      db "init"
k_override:  db "override"
k_types:     db "Types"
k_operator:  db "operator"

tn_eof:     db "end of file"
tn_eof_len equ $ - tn_eof
tn_ident:   db "identifier"
tn_ident_len equ $ - tn_ident
tn_int:     db "integer literal"
tn_int_len equ $ - tn_int
tn_float:   db "float literal"
tn_float_len equ $ - tn_float
tn_string:  db "string literal"
tn_string_len equ $ - tn_string
tn_char:    db "char literal"
tn_char_len equ $ - tn_char
tn_other:   db "punctuation"
tn_other_len equ $ - tn_other

section .text

; ---------------------------------------------------------------------------
; kw_lookup(rcx = ptr, rdx = len) -> eax = token id (0 if not a keyword)
; ---------------------------------------------------------------------------
kw_lookup:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     [rbp-32], rdx
        lea     rbx, [rel kwtab]
        mov     r12d, KW_COUNT
.loop:
        mov     rax, [rbx+8]
        cmp     rax, [rbp-32]
        jne     .next
        mov     rcx, [rbx]
        mov     rdx, [rbp-24]
        mov     r8, rax
        call    mem_eq
        test    eax, eax
        jz      .next
        movzx   eax, byte [rbx+16]
        jmp     .out
.next:
        add     rbx, 24
        dec     r12d
        jnz     .loop
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; lx_emit(rcx = type, rdx = value)
; ---------------------------------------------------------------------------
lx_emit:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, [lx_ntok]
        cmp     rax, [lx_tokcap]
        jb      .space
        call    lx_grow
        mov     rax, [lx_ntok]
.space:
        imul    rdi, rax, TK_SIZE
        add     rdi, [lx_toks]
        mov     eax, [rbp-8]
        mov     [rdi+TK_TYPE], eax
        mov     eax, [lx_tstart_line]
        mov     [rdi+TK_LINE], eax
        mov     eax, [lx_tstart_col]
        mov     [rdi+TK_COL], eax
        ; span
        mov     rcx, [lx_pos]
        sub     rcx, [lx_startpos]
        mov     [rdi+TK_SLEN], ecx
        mov     rcx, [lx_src]
        add     rcx, [lx_startpos]
        mov     [rdi+TK_SPTR], rcx
        ; default: text span == source span
        mov     eax, [rdi+TK_SLEN]
        mov     [rdi+TK_LEN], eax
        mov     [rdi+TK_PTR], rcx
        ; value
        mov     rax, [rbp-16]
        mov     [rdi+TK_VAL], rax
        mov     rax, [rel lx_fval]
        mov     [rdi+TK_FVAL], rax
        inc     qword [lx_ntok]
        leave
        ret

; lx_num_error() -- E0203 over the numeric literal (or long identifier) being scanned
lx_num_error:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     ecx, E_LIMIT
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        mov     r9, [lx_pos]
        sub     r9, [lx_startpos]
        call    diag_error_at
        call    lx_count_error
        leave
        ret

; lx_count_error() -- count a lexer error just reported. At LX_MAX_ERRORS the
; compiler says so and exits 1, as the parser stops after its own limit: a file
; of junk bytes would otherwise print one excerpt per byte.
lx_count_error:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        inc     qword [lx_errs]
        cmp     qword [lx_errs], LX_MAX_ERRORS
        jb      .ret
        lea     rcx, [rel t_lx_stopped]
        mov     edx, t_lx_stopped_len
        call    diag_write
        call    diag_summary
        mov     ecx, 1
        call    ExitProcess
.ret:
        leave
        ret

lx_grow:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     rax, [lx_tokcap]
        add     rax, rax
        mov     [rbp-8], rax
        mov     rcx, rax
        imul    rcx, TK_SIZE
        call    arena_alloc
        test    rax, rax
        jz      .fail
        mov     [rbp-16], rax
        mov     rsi, [lx_toks]
        mov     rdi, rax
        mov     rcx, [lx_ntok]
        imul    rcx, TK_SIZE
        rep     movsb
        mov     rax, [rbp-16]
        mov     [lx_toks], rax
        mov     rax, [rbp-8]
        mov     [lx_tokcap], rax
        mov     eax, 1
        leave
        ret
.fail:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; lex_all(rcx = source, rdx = length)
; ---------------------------------------------------------------------------
; ---------------------------------------------------------------------------
; lx_escape(ecx = byte after a backslash) -> eax = decoded byte, or -1 when the
; escape is not supported. The ONE escape table for string and char literals:
; \n \t \r \0 \\ \" \' \$.  Preserves ecx.
; ---------------------------------------------------------------------------
lx_escape:
        cmp     cl, 'n'
        je      .nl
        cmp     cl, 't'
        je      .tab
        cmp     cl, 'r'
        je      .cr
        cmp     cl, '0'
        je      .nul
        cmp     cl, '\'
        je      .self
        cmp     cl, '"'
        je      .self
        cmp     cl, 39
        je      .self
        cmp     cl, '$'
        je      .self
        mov     eax, -1
        ret
.nl:    mov     eax, 10
        ret
.tab:   mov     eax, 9
        ret
.cr:    mov     eax, 13
        ret
.nul:   xor     eax, eax
        ret
.self:  movzx   eax, cl
        ret

lex_all:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 192
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], r14

        mov     [lx_src], rcx
        mov     [lx_len], rdx
        mov     qword [lx_pos], 0
        mov     eax, [lx_base]
        inc     eax
        mov     [lx_line], eax
        mov     dword [lx_col], 1
        mov     qword [lx_ntok], 0
        mov     qword [lx_errs], 0
        mov     dword [lx_tdepth], 0
        mov     qword [lx_tokcap], 1024
        mov     rcx, 1024*TK_SIZE
        call    arena_alloc
        mov     [lx_toks], rax

        ; ---- byte order marks (the source is NUL padded, so short files are safe)
        mov     rsi, [lx_src]
        cmp     qword [lx_len], 2
        jb      .main
        cmp     word [rsi], 0xFEFF        ; FF FE: UTF-16 little endian
        je      .utf16
        cmp     word [rsi], 0xFFFE        ; FE FF: UTF-16 big endian
        je      .utf16
        cmp     qword [lx_len], 3
        jb      .main
        cmp     word [rsi], 0xBBEF
        jne     .main
        cmp     byte [rsi+2], 0xBF
        jne     .main
        ; a UTF-8 BOM is not part of the program: move the start of the source
        ; past it, so that columns and excerpts of line 1 are unaffected
        add     qword [lx_src], 3
        sub     qword [lx_len], 3
        jmp     .main
.utf16:
        mov     qword [lx_len], 0         ; nothing to excerpt
        lea     rcx, [rel t_utf16]
        mov     edx, t_utf16_len
        call    diag_set_tail
        mov     ecx, E_CHAR
        mov     edx, 1
        mov     r8d, 1
        mov     r9d, 1
        call    diag_error_at
        call    lx_count_error
        jmp     .done

.main:
        call    lex_skip
        mov     rax, [lx_pos]
        mov     [lx_startpos], rax
        mov     qword [rel lx_fval], 0
        mov     ecx, [lx_line]
        mov     [lx_tstart_line], ecx
        mov     ecx, [lx_col]
        mov     [lx_tstart_col], ecx

        ; a text ends on its line, also inside `${`
        mov     ecx, [lx_tdepth]
        test    ecx, ecx
        jz      .no_text
        lea     rdx, [rel lx_tline]
        mov     edx, [rdx+rcx*4-4]
        lea     r8, [rel lx_tcol]
        mov     r8d, [r8+rcx*4-4]
        mov     [rbp-120], edx
        mov     [rbp-124], r8d
        cmp     rax, [lx_len]
        jae     .str_unterminated
        cmp     edx, [lx_line]
        jne     .str_unterminated
.no_text:
        cmp     rax, [lx_len]
        jb      .have
        mov     ecx, TT_EOF
        xor     edx, edx
        call    lx_emit
        jmp     .done
.have:
        mov     rsi, [lx_src]
        add     rsi, rax
        movzx   eax, byte [rsi]
        cmp     al, '_'
        je      .ident
        mov     ecx, eax
        or      ecx, 0x20
        cmp     cl, 'a'
        jb      .not_alpha
        cmp     cl, 'z'
        jbe     .ident
.not_alpha:
        cmp     al, '0'
        jb      .punct
        cmp     al, '9'
        jbe     .number
.punct:
        cmp     al, '"'
        je      .string
        mov     ecx, [lx_tdepth]
        test    ecx, ecx
        jz      .plain_brace
        lea     rdx, [rel lx_tbraces]
        lea     rdx, [rdx+rcx*4-4]
        cmp     al, '{'
        jne     .not_open
        inc     dword [rdx]
.not_open:
        cmp     al, '}'
        jne     .plain_brace
        dec     dword [rdx]
        js      .string_on                ; the one of `${`
.plain_brace:
        cmp     al, 39
        je      .charlit
        cmp     al, '#'
        je      .hash
        jmp     .operator

; ---- identifier ----------------------------------------------------------
.ident:
        mov     r12, rsi
        mov     r13, [lx_pos]
.id_loop:
        cmp     r13, [lx_len]
        jae     .id_done
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+r13]
        cmp     al, '_'
        je      .id_take
        mov     ecx, eax
        or      ecx, 0x20
        cmp     cl, 'a'
        jb      .id_digit
        cmp     cl, 'z'
        jbe     .id_take
.id_digit:
        cmp     al, '0'
        jb      .id_done
        cmp     al, '9'
        ja      .id_done
.id_take:
        inc     r13
        jmp     .id_loop
.id_done:
        mov     r14, r13
        sub     r14, [lx_pos]
        ; advance
        mov     [lx_pos], r13
        mov     eax, r14d
        add     [lx_col], eax
        cmp     r14, IDENT_MAX
        jbe     .id_len_ok
        lea     rcx, [rel t_ident_long]
        mov     edx, t_ident_long_len
        call    diag_set_tail
        push    r12                       ; the name is still needed below
        push    r14
        call    lx_num_error              ; E0203 over the token being scanned
        pop     r14
        pop     r12
.id_len_ok:
        ; keyword?
        mov     rcx, r12
        mov     rdx, r14
        call    kw_lookup
        test    eax, eax
        jz      .id_plain
        mov     ecx, eax
        xor     edx, edx
        cmp     ecx, TT_TRUE
        jne     .id_false_chk
        mov     edx, 1
        jmp     .id_emit
.id_false_chk:
        cmp     ecx, TT_FALSE
        jne     .id_emit
        xor     edx, edx
.id_emit:
        call    lx_emit
        jmp     .main
.id_plain:
        mov     ecx, TT_IDENT
        mov     rdx, r12
        call    lx_emit
        jmp     .main

; ---- number --------------------------------------------------------------
.number:
        xor     r12, r12
        xor     r14, r14
        mov     dword [lx_numovf], 0
.num_int:
        mov     rax, [lx_pos]
        cmp     rax, [lx_len]
        jae     .num_after_int
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+rax]
        cmp     al, '0'
        jb      .num_after_int
        cmp     al, '9'
        ja      .num_after_int
        sub     eax, '0'
        mov     rcx, rax
        mov     rax, r12
        mov     edx, 10
        mul     rdx
        jno     .mul_ok_1
        mov     dword [lx_numovf], 1
.mul_ok_1:
        add     rax, rcx
        jnc     .add_ok_1
        mov     dword [lx_numovf], 1
.add_ok_1:
        mov     r12, rax
        inc     qword [lx_pos]
        inc     dword [lx_col]
        jmp     .num_int
.num_after_int:
        mov     rax, [lx_pos]
        lea     rcx, [rax+1]
        cmp     rcx, [lx_len]
        jae     .num_int_done
        mov     rsi, [lx_src]
        cmp     byte [rsi+rax], '.'
        jne     .num_int_done
        movzx   eax, byte [rsi+rcx]
        cmp     al, '0'
        jb      .num_int_done
        cmp     al, '9'
        ja      .num_int_done
        inc     qword [lx_pos]
        inc     dword [lx_col]
.num_frac:
        mov     rax, [lx_pos]
        cmp     rax, [lx_len]
        jae     .num_frac_done
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+rax]
        cmp     al, '0'
        jb      .num_frac_done
        cmp     al, '9'
        ja      .num_frac_done
        sub     eax, '0'
        mov     rcx, rax
        mov     rax, r12
        mov     edx, 10
        mul     rdx
        jno     .mul_ok_2
        mov     dword [lx_numovf], 1
.mul_ok_2:
        add     rax, rcx
        jnc     .add_ok_2
        mov     dword [lx_numovf], 1
.add_ok_2:
        mov     r12, rax
        inc     r14
        inc     qword [lx_pos]
        inc     dword [lx_col]
        jmp     .num_frac
.num_frac_done:
        cmp     dword [lx_numovf], 0
        je      .frac_in_range
        lea     rcx, [rel t_flt_range]
        mov     edx, t_flt_range_len
        call    diag_set_tail
        call    lx_num_error
.frac_in_range:
        cvtsi2sd xmm0, r12
        test    r14, r14
        jz      .num_float_ready
.num_scale:
        divsd   xmm0, [rel c_ten]
        dec     r14
        jnz     .num_scale
.num_float_ready:
        movq    rax, xmm0
        mov     [rel lx_fval], rax
        mov     ecx, TT_FLOATLIT
        xor     edx, edx
        call    lx_emit
        jmp     .main
.num_int_done:
        cmp     dword [lx_numovf], 0
        je      .int_in_range
        lea     rcx, [rel t_lit_range]
        mov     edx, t_lit_range_len
        call    diag_set_tail
        call    lx_num_error
.int_in_range:
        mov     ecx, TT_INTLIT
        mov     rdx, r12
        call    lx_emit
        jmp     .main

; ---- string --------------------------------------------------------------
; [rbp-104] = 1 for a piece behind a `}`, [rbp-112] = 1 when it ends in `${`,
; [rbp-120], [rbp-124] = line and column of the text's first quote
.string_on:
        dec     dword [lx_tdepth]
        mov     dword [rbp-104], 1
        jmp     .str_begin
.string:
        mov     dword [rbp-104], 0
        mov     ecx, [lx_tstart_line]
        mov     [rbp-120], ecx
        mov     ecx, [lx_tstart_col]
        mov     [rbp-124], ecx
.str_begin:
        mov     dword [rbp-112], 0
        inc     qword [lx_pos]
        inc     dword [lx_col]
        mov     rax, [lx_pos]
        mov     [rbp-48], rax
        mov     r13, rax
.str_scan:
        cmp     r13, [lx_len]
        jae     .str_unterminated
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+r13]
        cmp     al, '"'
        je      .str_close
        cmp     al, '$'
        jne     .str_no_value
        lea     rcx, [r13+1]
        cmp     rcx, [lx_len]
        jae     .str_no_value
        cmp     byte [rsi+rcx], '{'
        jne     .str_no_value
        mov     dword [rbp-112], 1
        jmp     .str_close
.str_no_value:
        cmp     al, 10
        je      .str_unterminated
        cmp     al, 13                    ; a lone CR ends a line too
        je      .str_unterminated
        cmp     al, '\'
        jne     .str_next
        ; a backslash consumes the byte after it, so `\"` never closes the
        ; literal; a backslash before the line end or EOF is unterminated
        inc     r13
        cmp     r13, [lx_len]
        jae     .str_unterminated
        mov     rsi, [lx_src]
        cmp     byte [rsi+r13], 10
        je      .str_unterminated
        cmp     byte [rsi+r13], 13
        je      .str_unterminated
.str_next:
        inc     r13
        jmp     .str_scan
.str_close:
        mov     r14, r13
        sub     r14, [rbp-48]
        lea     rcx, [r14+8]
        call    arena_alloc
        mov     [rbp-56], rax
        xor     r12, r12
        mov     rbx, [rbp-48]
.str_copy:
        cmp     rbx, r13
        jae     .str_copy_done
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+rbx]
        inc     rbx
        cmp     al, '\'
        jne     .str_put
        movzx   eax, byte [rsi+rbx]
        inc     rbx
        mov     ecx, eax
        call    lx_escape
        test    eax, eax
        jns     .str_put
        ; invalid escape: spanned E0126 at the backslash (column of the
        ; opening quote + offset of the backslash within the literal + 1)
        mov     [rbp-72], rbx
        mov     [rbp-80], r12
        mov     [rbp-88], r13
        mov     [rbp-96], ecx
        lea     rcx, [rel t_esc_allowed]
        mov     edx, t_esc_allowed_len
        call    diag_set_tail
        mov     eax, [lx_tstart_col]
        mov     rdx, [rbp-72]
        sub     rdx, [rbp-48]
        sub     rdx, 2                    ; index of the backslash
        lea     r8d, [rax+rdx+1]
        mov     ecx, E_ESCAPE
        mov     edx, [lx_tstart_line]
        mov     r9d, 2
        call    diag_error_at
        call    lx_count_error
        mov     rbx, [rbp-72]
        mov     r12, [rbp-80]
        mov     r13, [rbp-88]
        mov     eax, [rbp-96]
.str_put:
        mov     rdi, [rbp-56]
        mov     [rdi+r12], al
        inc     r12
        jmp     .str_copy
.str_copy_done:
        mov     rdi, [rbp-56]
        mov     byte [rdi+r12], 0
        ; advance past the closing quote or `${`, then emit
        mov     eax, [rbp-112]
        lea     rax, [rax+r13+1]
        mov     rcx, rax
        sub     rcx, [lx_pos]
        mov     [lx_pos], rax
        add     [lx_col], ecx
        mov     eax, [rbp-104]
        mov     edx, [rbp-112]
        lea     eax, [rax*2+rdx]
        lea     rcx, [rel lx_text_kinds]
        movzx   ecx, byte [rcx+rax]
        xor     edx, edx
        call    lx_emit
        ; patch decoded payload
        mov     rax, [lx_ntok]
        dec     rax
        imul    rdi, rax, TK_SIZE
        add     rdi, [lx_toks]
        mov     rax, [rbp-56]
        mov     [rdi+TK_PTR], rax
        mov     [rdi+TK_LEN], r12d
        cmp     dword [rbp-112], 0
        je      .main
        mov     ecx, [lx_tdepth]
        cmp     ecx, LX_TEXT_MAX
        jae     .str_deep
        inc     dword [lx_tdepth]
        lea     rdx, [rel lx_tline]
        mov     eax, [rbp-120]
        mov     [rdx+rcx*4], eax
        lea     rdx, [rel lx_tcol]
        mov     eax, [rbp-124]
        mov     [rdx+rcx*4], eax
        lea     rdx, [rel lx_tbraces]
        mov     dword [rdx+rcx*4], 0
        jmp     .main
.str_deep:
        lea     rcx, [rel t_text_deep]
        mov     edx, t_text_deep_len
        call    diag_set_tail
        mov     ecx, E_LIMIT
        jmp     .str_report
.str_unterminated:
        mov     ecx, E_STR
.str_report:
        mov     edx, [rbp-120]
        mov     r8d, [rbp-124]
        mov     r9d, 1
        call    diag_error_at
        call    lx_count_error
        jmp     .done

; ---- char ----------------------------------------------------------------
.charlit:
        inc     qword [lx_pos]
        inc     dword [lx_col]
        mov     rsi, [lx_src]
        mov     rax, [lx_pos]
        movzx   eax, byte [rsi+rax]
        inc     qword [lx_pos]
        inc     dword [lx_col]
        ; a literal never spans lines (it would also shift every later line)
        cmp     al, 10
        je      .ch_error
        cmp     al, 13
        je      .ch_error
        cmp     al, '\'
        jne     .ch_ready
        mov     rsi, [lx_src]
        mov     rax, [lx_pos]
        movzx   eax, byte [rsi+rax]
        inc     qword [lx_pos]
        inc     dword [lx_col]
        mov     ecx, eax
        ; a backslash before the line end or EOF is an unterminated literal
        cmp     cl, 10
        je      .ch_error
        cmp     cl, 13
        je      .ch_error
        mov     rax, [lx_pos]
        cmp     rax, [lx_len]
        ja      .ch_error
        call    lx_escape
        test    eax, eax
        jns     .ch_ready
        ; invalid escape: spanned E0126 at the backslash (col of quote + 1)
        mov     [rbp-96], ecx
        lea     rcx, [rel t_esc_allowed]
        mov     edx, t_esc_allowed_len
        call    diag_set_tail
        mov     ecx, E_ESCAPE
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        inc     r8d
        mov     r9d, 2
        call    diag_error_at
        call    lx_count_error
        mov     eax, [rbp-96]
.ch_ready:
        mov     [rbp-64], rax
        mov     rsi, [lx_src]
        mov     rax, [lx_pos]
        movzx   eax, byte [rsi+rax]
        cmp     al, 39
        jne     .ch_error
        inc     qword [lx_pos]
        inc     dword [lx_col]
        mov     ecx, TT_CHARLIT
        mov     rdx, [rbp-64]
        call    lx_emit
        jmp     .main
.ch_error:
        mov     ecx, E_STR
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        mov     r9d, 1
        call    diag_error_at
        call    lx_count_error
        jmp     .done

; ---- '#' -----------------------------------------------------------------
.hash:
        inc     qword [lx_pos]
        inc     dword [lx_col]
        mov     ecx, TT_HASH
        xor     edx, edx
        call    lx_emit
        jmp     .main

; ---- operators -----------------------------------------------------------
.operator:
        movzx   eax, byte [rsi]
        mov     r14d, 1                   ; length
        cmp     al, '+'
        je      .op_plus
        cmp     al, '-'
        je      .op_minus
        cmp     al, '*'
        je      .op_star
        cmp     al, '/'
        je      .op_slash
        cmp     al, '%'
        je      .op_pct
        cmp     al, '='
        je      .op_eq
        cmp     al, '!'
        je      .op_bang
        cmp     al, '<'
        je      .op_lt
        cmp     al, '>'
        je      .op_gt
        cmp     al, '&'
        je      .op_amp
        cmp     al, '|'
        je      .op_pipe
        cmp     al, '^'
        je      .op_caret
        cmp     al, '~'
        je      .op_tilde
        cmp     al, '('
        je      .op_lparen
        cmp     al, ')'
        je      .op_rparen
        cmp     al, '{'
        je      .op_lbrace
        cmp     al, '}'
        je      .op_rbrace
        cmp     al, ','
        je      .op_comma
        cmp     al, ';'
        je      .op_semi
        cmp     al, ':'
        je      .op_colon
        cmp     al, '.'
        je      .op_dot
        cmp     al, '?'
        je      .op_question
        cmp     al, '['
        je      .op_lbracket
        cmp     al, ']'
        je      .op_rbracket
        jmp     .bad_char

.op_plus:
        cmp     byte [rsi+1], '+'
        jne     .op_plus_eq
        mov     ecx, TT_PLUSPLUS
        mov     r14d, 2
        jmp     .op_finish
.op_plus_eq:
        cmp     byte [rsi+1], '='
        jne     .op_plus_p
        mov     ecx, TT_PLUSEQ
        mov     r14d, 2
        jmp     .op_finish
.op_plus_p:
        mov     ecx, TT_PLUS
        jmp     .op_finish
.op_minus:
        cmp     byte [rsi+1], '-'
        jne     .op_minus_eq
        mov     ecx, TT_MINUSMINUS
        mov     r14d, 2
        jmp     .op_finish
.op_minus_eq:
        cmp     byte [rsi+1], '='
        jne     .op_minus_arrow
        mov     ecx, TT_MINUSEQ
        mov     r14d, 2
        jmp     .op_finish
.op_minus_arrow:
        cmp     byte [rsi+1], '>'
        jne     .op_minus_p
        mov     ecx, TT_ARROW
        mov     r14d, 2
        jmp     .op_finish
.op_minus_p:
        mov     ecx, TT_MINUS
        jmp     .op_finish
.op_star:
        mov     ecx, TT_STAR
        cmp     byte [rsi+1], '='
        jne     .op_finish
        mov     ecx, TT_STAREQ
        mov     r14d, 2
        jmp     .op_finish
.op_slash:
        mov     ecx, TT_SLASH
        cmp     byte [rsi+1], '='
        jne     .op_finish
        mov     ecx, TT_SLASHEQ
        mov     r14d, 2
        jmp     .op_finish
.op_pct:
        mov     ecx, TT_PERCENT
        jmp     .op_finish
.op_eq:
        cmp     byte [rsi+1], '='
        jne     .op_eq_arrow
        cmp     byte [rsi+2], '='
        jne     .op_eq_two
        mov     ecx, TT_SEQ
        mov     r14d, 3
        jmp     .op_finish
.op_eq_two:
        mov     ecx, TT_EQ
        mov     r14d, 2
        jmp     .op_finish
.op_eq_arrow:
        cmp     byte [rsi+1], '>'
        jne     .op_assign
        mov     ecx, TT_FATARROW
        mov     r14d, 2
        jmp     .op_finish
.op_assign:
        mov     ecx, TT_ASSIGN
        jmp     .op_finish
.op_bang:
        cmp     byte [rsi+1], '='
        jne     .op_bang_p
        cmp     byte [rsi+2], '='
        jne     .op_bang_ne
        mov     ecx, TT_SNE
        mov     r14d, 3
        jmp     .op_finish
.op_bang_ne:
        mov     ecx, TT_NE
        mov     r14d, 2
        jmp     .op_finish
.op_bang_p:
        mov     ecx, TT_BANG
        jmp     .op_finish
.op_lt:
        cmp     byte [rsi+1], '<'
        jne     .op_lt_eq
        cmp     byte [rsi+2], '='
        jne     .op_shl
        mov     ecx, TT_SHLEQ
        mov     r14d, 3
        jmp     .op_finish
.op_shl:
        mov     ecx, TT_SHL
        mov     r14d, 2
        jmp     .op_finish
.op_lt_eq:
        cmp     byte [rsi+1], '='
        jne     .op_lt_p
        mov     ecx, TT_LE
        mov     r14d, 2
        jmp     .op_finish
.op_lt_p:
        mov     ecx, TT_LT
        jmp     .op_finish
.op_gt:
        cmp     byte [rsi+1], '>'
        jne     .op_gt_eq
        cmp     byte [rsi+2], '='
        jne     .op_shr
        mov     ecx, TT_SHREQ
        mov     r14d, 3
        jmp     .op_finish
.op_shr:
        mov     ecx, TT_SHR
        mov     r14d, 2
        jmp     .op_finish
.op_gt_eq:
        cmp     byte [rsi+1], '='
        jne     .op_gt_p
        mov     ecx, TT_GE
        mov     r14d, 2
        jmp     .op_finish
.op_gt_p:
        mov     ecx, TT_GT
        jmp     .op_finish
.op_amp:
        cmp     byte [rsi+1], '&'
        jne     .op_amp_eq
        mov     ecx, TT_ANDAND
        mov     r14d, 2
        jmp     .op_finish
.op_amp_eq:
        cmp     byte [rsi+1], '='
        jne     .op_amp_p
        mov     ecx, TT_AMPEQ
        mov     r14d, 2
        jmp     .op_finish
.op_amp_p:
        mov     ecx, TT_AMP
        jmp     .op_finish
.op_pipe:
        cmp     byte [rsi+1], '|'
        jne     .op_pipe_eq
        mov     ecx, TT_OROR
        mov     r14d, 2
        jmp     .op_finish
.op_pipe_eq:
        cmp     byte [rsi+1], '='
        jne     .op_pipe_p
        mov     ecx, TT_PIPEEQ
        mov     r14d, 2
        jmp     .op_finish
.op_pipe_p:
        mov     ecx, TT_PIPE
        jmp     .op_finish
.op_caret:
        mov     ecx, TT_CARET
        cmp     byte [rsi+1], '='
        jne     .op_finish
        mov     ecx, TT_CARETEQ
        mov     r14d, 2
        jmp     .op_finish
.op_tilde:
        mov     ecx, TT_TILDE
        jmp     .op_finish
.op_lparen:
        mov     ecx, TT_LPAREN
        jmp     .op_finish
.op_rparen:
        mov     ecx, TT_RPAREN
        jmp     .op_finish
.op_lbrace:
        mov     ecx, TT_LBRACE
        jmp     .op_finish
.op_rbrace:
        mov     ecx, TT_RBRACE
        jmp     .op_finish
.op_comma:
        mov     ecx, TT_COMMA
        jmp     .op_finish
.op_semi:
        mov     ecx, TT_SEMI
        jmp     .op_finish
.op_colon:
        mov     ecx, TT_COLON
        jmp     .op_finish
.op_dot:
        mov     ecx, TT_DOT
        jmp     .op_finish
.op_question:
        mov     ecx, TT_QUESTION
        jmp     .op_finish
.op_lbracket:
        mov     ecx, TT_LBRACKET
        jmp     .op_finish
.op_rbracket:
        mov     ecx, TT_RBRACKET
.op_finish:
        mov     [rbp-72], rcx
        mov     eax, r14d
        add     [lx_pos], rax
        add     [lx_col], r14d
        mov     ecx, [rbp-72]
        xor     edx, edx
        call    lx_emit
        jmp     .main

.bad_char:
        mov     ecx, E_CHAR
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        mov     r9d, 1
        call    diag_error_at
        call    lx_count_error
        inc     qword [lx_pos]
        inc     dword [lx_col]
        jmp     .main

.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        mov     r14, [rbp-32]
        leave
        ret

; ---------------------------------------------------------------------------
; lex_skip -- whitespace and comments
; ---------------------------------------------------------------------------
lex_skip:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
.loop:
        mov     rax, [lx_pos]
        cmp     rax, [lx_len]
        jae     .done
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+rax]
        cmp     al, ' '
        je      .ws
        cmp     al, 9
        je      .ws
        ; a line ends at LF, CRLF or a lone CR (find_line agrees): the CR of a
        ; CRLF pair is plain whitespace, so the pair counts once
        cmp     al, 13
        je      .cr
        cmp     al, 10
        je      .nl
        cmp     al, '/'
        jne     .done
        mov     rax, [lx_pos]
        inc     rax
        cmp     rax, [lx_len]
        jae     .done
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+rax]
        cmp     al, '/'
        je      .line_comment
        cmp     al, '*'
        je      .block_comment
        jmp     .done
.cr:
        mov     rax, [lx_pos]
        cmp     byte [rsi+rax+1], 10      ; the source is NUL padded
        jne     .nl
.ws:
        inc     qword [lx_pos]
        inc     dword [lx_col]
        jmp     .loop
.nl:
        inc     qword [lx_pos]
        inc     dword [lx_line]
        mov     dword [lx_col], 1
        jmp     .loop
.line_comment:
        add     qword [lx_pos], 2
        add     dword [lx_col], 2
.lc_loop:
        mov     rax, [lx_pos]
        cmp     rax, [lx_len]
        jae     .done
        mov     rsi, [lx_src]
        cmp     byte [rsi+rax], 10
        je      .loop
        cmp     byte [rsi+rax], 13
        je      .loop
        inc     qword [lx_pos]
        inc     dword [lx_col]
        jmp     .lc_loop
.block_comment:
        mov     eax, [lx_line]            ; where the '/*' is, for E0003
        mov     [rbp-8], eax
        mov     eax, [lx_col]
        mov     [rbp-16], eax
        add     qword [lx_pos], 2
        add     dword [lx_col], 2
.bc_loop:
        mov     rax, [lx_pos]
        cmp     rax, [lx_len]
        jae     .bc_unterminated
        mov     rsi, [lx_src]
        movzx   eax, byte [rsi+rax]
        cmp     al, '*'
        jne     .bc_adv
        mov     rcx, [lx_pos]
        inc     rcx
        cmp     rcx, [lx_len]
        jae     .bc_adv
        cmp     byte [rsi+rcx], '/'
        jne     .bc_adv
        add     qword [lx_pos], 2
        add     dword [lx_col], 2
        jmp     .loop
.bc_adv:
        inc     qword [lx_pos]
        inc     dword [lx_col]
        cmp     al, 10
        je      .bc_line
        cmp     al, 13
        jne     .bc_loop
        mov     rcx, [lx_pos]             ; already past the CR
        cmp     byte [rsi+rcx], 10
        je      .bc_loop                  ; CRLF: the LF counts it
.bc_line:
        inc     dword [lx_line]
        mov     dword [lx_col], 1
        jmp     .bc_loop
.bc_unterminated:
        mov     ecx, E_COMMENT
        mov     edx, [rbp-8]
        mov     r8d, [rbp-16]
        mov     r9d, 1
        call    diag_error_at
        call    lx_count_error
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; token_name(eax = token type) -> rax = ptr, rdx = length
; ---------------------------------------------------------------------------
token_name:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], eax
        cmp     eax, TT_EOF
        je      .eof
        cmp     eax, TT_IDENT
        je      .ident
        cmp     eax, TT_INTLIT
        je      .int
        cmp     eax, TT_FLOATLIT
        je      .flt
        cmp     eax, TT_STRLIT
        je      .str
        cmp     eax, TT_TOPEN
        jb      .not_piece
        cmp     eax, TT_TCLOSE
        jbe     .str
.not_piece:
        cmp     eax, TT_CHARLIT
        je      .chr
        lea     rbx, [rel kwtab]
        mov     r12d, KW_COUNT
.tl:
        movzx   eax, byte [rbx+16]
        cmp     eax, [rbp-24]
        je      .found
        add     rbx, 24
        dec     r12d
        jnz     .tl
        lea     rax, [rel tn_other]
        mov     rdx, tn_other_len
        jmp     .out
.found:
        mov     rax, [rbx]
        mov     rdx, [rbx+8]
        jmp     .out
.eof:
        lea     rax, [rel tn_eof]
        mov     rdx, tn_eof_len
        jmp     .out
.ident:
        lea     rax, [rel tn_ident]
        mov     rdx, tn_ident_len
        jmp     .out
.int:
        lea     rax, [rel tn_int]
        mov     rdx, tn_int_len
        jmp     .out
.flt:
        lea     rax, [rel tn_float]
        mov     rdx, tn_float_len
        jmp     .out
.str:
        lea     rax, [rel tn_string]
        mov     rdx, tn_string_len
        jmp     .out
.chr:
        lea     rax, [rel tn_char]
        mov     rdx, tn_char_len
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret
