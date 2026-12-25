; ============================================================================
;  compiler/parser.asm -- recursive-descent parser producing an AST
; ============================================================================

default rel
bits 64
%include "astra.inc"

global ps_tok
global ps_ntok
global ps_i
global ps_prog
global ps_errs
global parse_program
global ps_cur
global ps_type
global ps_adv
global ps_accept
global ast_new
global parse_type_at
global tok_text
global ps_sync

section .data
align 8
ps_tok:     dq 0
ps_ntok:    dq 0
ps_i:       dq 0
ps_prog:    dq 0
ps_errs:    dq 0
ps_nsyntax: dq 0                       ; those of ps_err, which end the parser at 20
ps_owner:   dq 0                    ; the name token of the struct a method belongs to
ps_methods: dq 0                    ; the methods of the struct just read, for parse_program
ps_mlast:   dq 0
ps_method:  dd 0                    ; in a method with `self`
ps_err_at:  dq 0                    ; the token of the last error
ps_err_more: dd 0                   ; and how many more there were
ps_panic:   dd 0
ps_vis:     dd 0           ; FL_PUB/FL_PRIV/FL_PROT read before this declaration

section .rdata
kw_use: db "use", 0
t_expected_assign: db "expected '='", 0
t_expected_in: db "expected 'in'", 0
t_heap_array: db "heap arrays are not supported; new allocates one value", 0
t_expected_type: db "expected a type name", 0
t_expected_ident: db "expected an identifier", 0
t_lit_range: db "integer literal out of range (Int holds -9223372036854775808 to 9223372036854775807)", 0
t_too_deep: db "nesting is too deep (limit: 200 nested statements, parentheses or prefix operators)", 0
t_expected_expr: db "expected an expression", 0
t_expected_semi: db "expected ';'", 0
t_expected_lparen: db "expected '('", 0
t_expected_rparen: db "expected ')'", 0
t_expected_lbrace: db "expected '{'", 0
t_expected_lbracket: db "expected '['", 0
t_expected_rbracket: db "expected ']'", 0
t_many_names: db "more than 1024 distinct type names", 0
t_table_full: db "too many distinct types (the type table holds 4096)", 0
t_type_big: db "a type cannot be larger than 16 MiB", 0
t_array_len: db "array length must be an integer literal from 1 to 65536", 0
t_array_gen: db "array length must be an integer literal from 1 to 65536, and what is in front is no generic", 0
t_no_module: db "there is no module with this name here; is a '#use' missing?", 0
t_empty_struct: db "a struct needs at least one field", 0
t_expected_rbrace: db "expected '}'", 0
t_expected_arrow: db "expected '->' and a return type", 0
t_expected_name: db "expected a function name", 0
t_two_vis: db "a declaration takes only one visibility modifier", 0
t_vis_use: db "only a function, struct or global can have a visibility modifier", 0
t_expected_cond: db "expected a condition expression", 0
t_expected_param: db "expected a parameter list", 0
t_assign_target: db "left side of assignment is not assignable", 0
t_unimpl_class: db "classes are not implemented yet (planned: stage 4)", 0
t_unimpl_struct: db "structs are not implemented yet (planned: stage 4)", 0
t_empty_enum: db "an enum needs at least one value", 0
t_expected_int: db "expected an integer", 0
t_enum_end: db "expected ',' or '}'", 0
t_expected_colon: db "expected ':'", 0
t_expected_case: db "expected 'case', 'default' or '}'", 0
t_self_first:   db "only the first parameter of a method can be 'self'", 0
t_vis_field:    db "in a struct only a method can have a visibility modifier", 0
t_inside_fn:    db "a function, struct or enum cannot stand inside a function; is a '}' missing?", 0
t_no_if:        db "there is no 'if' in front of this 'else'", 0
t_no_switch:    db "a case can only stand in a switch", 0
t_two_defaults: db "a switch has only one default", 0
t_unimpl_generic: db "generic parameters are not implemented yet (planned: stage 3)", 0
t_unimpl_ns: db "namespaces are not implemented yet (planned: stage 5)", 0
t_unimpl_module: db "module blocks are not implemented yet (planned: stage 5)", 0
t_unimpl_macro: db "macros are not implemented yet (planned: stage 5)", 0
t_unimpl_unsafe: db "unsafe and asm are not implemented yet", 0
t_unimpl_generic_t: db "generic types (List?Int) are not implemented yet (planned: stage 3)", 0
t_unimpl_async: db "async functions are not implemented yet (planned: stage 6)", 0
t_unimpl_types: db "function type declarations are not implemented yet", 0
t_unimpl_operator: db "operator overloading is not implemented yet (planned: stage 5)", 0
t_unimpl_module_use: db "this module is not available in this build", 0

global ps_names
global ps_name_id
global ast_all
global ps_nest
global ps_panic
global ps_vis
global ps_err
global ps_expect
global tail_cstr
global parse_fn
global parse_struct
global parse_type_nested
extern gn_flag
extern gn_params
extern gn_skip
extern gn_end
extern gn_param
extern gn_find
extern gn_struct
extern gn_primary
extern is_type_word
global ps_path
global t_no_module
extern gn_next
extern mod_own_name
extern mod_qual_at
extern mod_type_name
extern mod_select
extern mod_scan_structs
extern mod_mangle_decl
global ps_nnames

section .bss
ps_names:   resb MAX_NAMES*16
ps_nnames:  resd 1
ast_all:    resq 1                     ; every node, the last one first (NA_ALL)
ps_nest:    resd 1                     ; live parse recursion depth
ps_negok:   resd 1                     ; `-` directly before 9223372036854775808
ps_fatal:   resd 1                     ; set after the depth limit: no more diagnostics

section .rdata
t_stopped:  db "note: parsing stopped after 20 syntax errors; fix these and compile again", 10
t_stopped_len equ $ - t_stopped

section .text

; ---------------------------------------------------------------------------
; ps_cur() -> rax = pointer to current token
; ---------------------------------------------------------------------------
ps_cur:
        mov     rax, [ps_i]
        mov     rcx, [ps_ntok]
        test    rcx, rcx
        jz      .zero
        dec     rcx
        cmp     rax, rcx
        jbe     .ok
        mov     rax, rcx
.ok:
        imul    rax, TK_SIZE
        add     rax, [ps_tok]
        ret
.zero:
        xor     eax, eax
        ret

; ---------------------------------------------------------------------------
; ps_type() -> eax = current token type
; ---------------------------------------------------------------------------
ps_type:
        mov     rax, [ps_i]
        mov     rcx, [ps_ntok]
        test    rcx, rcx
        jz      .eof
        dec     rcx
        cmp     rax, rcx
        jbe     .ok
        mov     eax, TT_EOF
        ret
.ok:
        imul    rax, TK_SIZE
        add     rax, [ps_tok]
        mov     eax, [rax+TK_TYPE]
        ret
.eof:
        mov     eax, TT_EOF
        ret

; ---------------------------------------------------------------------------
; ps_adv() -- advance one token
; ---------------------------------------------------------------------------
ps_adv:
        mov     rax, [ps_ntok]
        dec     rax
        cmp     [ps_i], rax
        jae     .done
        inc     qword [ps_i]
.done:
        ret

; ---------------------------------------------------------------------------
; ps_type_n(ecx = lookahead offset) -> eax = token type at ps_i + ecx
; ---------------------------------------------------------------------------
ps_type_n:
        mov     eax, ecx
        add     rax, [ps_i]
        mov     rcx, [ps_ntok]
        test    rcx, rcx
        jz      .eof
        dec     rcx
        cmp     rax, rcx
        ja      .eof
        imul    rax, TK_SIZE
        add     rax, [ps_tok]
        mov     eax, [rax+TK_TYPE]
        ret
.eof:
        mov     eax, TT_EOF
        ret

; ---------------------------------------------------------------------------
; ps_is_array_decl(ecx = offset of the `[`) -> eax = 1 when `Name[` starts a declaration:
;   after all the balanced [..] groups comes another identifier. An expression
;   such as `a[i] = 1` or `a[i].x++` never has that shape.
; ---------------------------------------------------------------------------
ps_is_array_decl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx                  ; lookahead offset
        mov     dword [rbp-12], 0             ; bracket depth
.scan:
        mov     ecx, [rbp-8]
        call    ps_type_n
        cmp     eax, TT_EOF
        je      .no
        cmp     eax, TT_SEMI
        je      .no
        cmp     eax, TT_LBRACKET
        jne     .not_open
        inc     dword [rbp-12]
        jmp     .next
.not_open:
        cmp     eax, TT_RBRACKET
        jne     .not_close
        dec     dword [rbp-12]
        jmp     .next
.not_close:
        cmp     dword [rbp-12], 0
        jne     .next
        cmp     eax, TT_IDENT
        je      .yes
        jmp     .no
.next:
        inc     dword [rbp-8]
        jmp     .scan
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; ps_starts_decl() -> eax = 1 when the current token begins a declaration
; ---------------------------------------------------------------------------
ps_starts_decl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    ps_type
        cmp     eax, TT_INT_T
        je      .yes
        cmp     eax, TT_FLOAT_T
        je      .yes
        cmp     eax, TT_BOOL_T
        je      .yes
        cmp     eax, TT_STRING_T
        je      .yes
        cmp     eax, TT_CHAR_T
        je      .yes
        cmp     eax, TT_ANY_T
        je      .yes
        cmp     eax, TT_IDENT
        jne     .no
        xor     ecx, ecx
        call    mod_qual_at               ; `math.Point p`
        test    eax, eax
        jnz     .qualified
        call    ps_path                   ; or a module that is not known
.qualified:
        inc     eax
        mov     [rbp-8], eax              ; what follows the name
        lea     ecx, [rax-1]
        call    ps_type_n
        cmp     eax, TT_IDENT
        jne     .no
        mov     ecx, [rbp-8]
        call    ps_type_n
        cmp     eax, TT_IDENT
        je      .yes
        cmp     eax, TT_LBRACKET
        jne     .no
        mov     ecx, [rbp-8]
        call    ps_is_array_decl
        leave
        ret
.yes:
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ps_path() -> eax = the tokens before the last name in `a.b.c`, for a name whose module
; is not known
ps_path:
        push    rbx
        sub     rsp, 32
        xor     ebx, ebx
.one:
        lea     ecx, [rbx+1]
        call    ps_type_n
        cmp     eax, TT_DOT
        jne     .out
        lea     ecx, [rbx+2]
        call    ps_type_n
        cmp     eax, TT_IDENT
        jne     .out
        add     ebx, 2
        jmp     .one
.out:
        mov     eax, ebx
        add     rsp, 32
        pop     rbx
        ret

; ps_skip_brackets() -- past `[...]` with brackets in it, or to the end of the statement
ps_skip_brackets:
        push    rbx
        sub     rsp, 32
        xor     ebx, ebx                  ; depth
.one:
        call    ps_type
        cmp     eax, TT_EOF
        je      .out
        cmp     eax, TT_SEMI
        je      .out
        cmp     eax, TT_LBRACE
        je      .out
        cmp     eax, TT_RBRACE
        je      .out
        cmp     eax, TT_LBRACKET
        jne     .not_open
        inc     ebx
.not_open:
        cmp     eax, TT_RBRACKET
        jne     .next
        dec     ebx
.next:
        call    ps_adv
        test    ebx, ebx
        jg      .one
.out:
        add     rsp, 32
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; ps_at_let() -> eax = 1 at `let name`. `let` is no keyword: a variable may have the name
; ---------------------------------------------------------------------------
ps_at_let:
        sub     rsp, 40
        call    ps_type
        cmp     eax, TT_IDENT
        jne     .no
        mov     ecx, 1
        call    ps_type_n
        cmp     eax, TT_IDENT
        jne     .no
        call    ps_cur
        cmp     dword [rax+TK_LEN], 3
        jne     .no
        mov     rax, [rax+TK_PTR]
        cmp     word [rax], 'le'
        jne     .no
        cmp     byte [rax+2], 't'
        jne     .no
        mov     eax, 1
        add     rsp, 40
        ret
.no:
        xor     eax, eax
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; ps_accept(ecx = type) -> eax = 1 consumed / 0 not
; ---------------------------------------------------------------------------
ps_accept:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        call    ps_type
        cmp     eax, [rbp-8]
        jne     .no
        call    ps_adv
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; tok_text(rcx = token ptr, rdx = out len ptr) -> rax = text ptr
; ---------------------------------------------------------------------------
tok_text:
        mov     rax, [rcx+TK_PTR]
        test    rdx, rdx
        jz      .done
        mov     rcx, [rcx+TK_LEN]
        mov     [rdx], rcx
.done:
        ret

; ---------------------------------------------------------------------------
; tail_cstr(rcx = NUL-terminated) -- set diagnostic detail
; ---------------------------------------------------------------------------
tail_cstr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rax, rcx
.l:
        cmp     byte [rax], 0
        je      .d
        inc     rax
        jmp     .l
.d:
        mov     rdx, rax
        sub     rdx, [rbp-8]
        mov     rcx, [rbp-8]
        call    diag_set_tail
        leave
        ret

; ---------------------------------------------------------------------------
; ps_err(ecx = code, rdx = NUL-terminated tail)
; ---------------------------------------------------------------------------
ps_err:
        cmp     dword [ps_fatal], 0
        je      .live
        ret
.live:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-16], rdx
        call    ps_cur
        mov     [rbp-24], rax
        cmp     dword [rbp-8], E_SYNTAX
        jne     .report
        ; one mistake, one error: what is missing at the same place follows from it
        cmp     rax, [ps_err_at]
        je      .again
.report:
        mov     [ps_err_at], rax
        mov     dword [ps_err_more], 0
        mov     rdx, [rbp-16]
        test    rdx, rdx
        jz      .emit
        mov     rcx, rdx
        call    tail_cstr
.emit:
        mov     rcx, [rbp-24]
        mov     edx, [rbp-8]
        call    diag_error_tok
        inc     qword [ps_errs]
        inc     qword [ps_nsyntax]
        cmp     qword [ps_nsyntax], 20
        jb      .under_limit
        ; stop parsing after 20 errors: say so, report nothing further (the
        ; unwinding parser would otherwise add errors past the limit), jump to EOF
        lea     rcx, [rel t_stopped]
        mov     edx, t_stopped_len
        call    diag_write
        mov     dword [ps_fatal], 1
        mov     rax, [ps_ntok]
        test    rax, rax
        jz      .under_limit
        dec     rax
        mov     [ps_i], rax
.under_limit:
        mov     dword [ps_panic], 1
        leave
        ret
.again:
        inc     dword [ps_err_more]
        cmp     dword [ps_err_more], 100
        jb      .under_limit
        call    ps_adv                    ; whoever asks here does not get on
        jmp     .under_limit

; ---------------------------------------------------------------------------
; ps_expect(ecx = type, rdx = tail) -> eax = 1/0 (consumes on success)
; ---------------------------------------------------------------------------
ps_expect:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-16], rdx
        call    ps_type
        cmp     eax, [rbp-8]
        jne     .fail
        call    ps_adv
        mov     eax, 1
        leave
        ret
.fail:
        mov     ecx, E_SYNTAX
        mov     rdx, [rbp-16]
        call    ps_err
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; ps_sync() -- error recovery: skip to a statement boundary
; ---------------------------------------------------------------------------
ps_sync:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     dword [ps_panic], 1
.loop:
        call    ps_type
        cmp     eax, TT_EOF
        je      .done
        cmp     eax, TT_SEMI
        je      .semi
        cmp     eax, TT_RBRACE
        je      .done
        call    ps_adv
        jmp     .loop
.semi:
        call    ps_adv
        mov     dword [ps_panic], 0
.done:
        leave
        ret

; ps_skip_stmt() -- behind a statement that could not be read at all: to the end of it,
; with the blocks in it
ps_skip_stmt:
        push    rbx
        sub     rsp, 32
        xor     ebx, ebx
.loop:
        call    ps_type
        cmp     eax, TT_EOF
        je      .done
        cmp     eax, TT_RBRACE
        je      .close
        cmp     eax, TT_LBRACE
        jne     .other
        inc     ebx
.next:
        call    ps_adv
        jmp     .loop
.other:
        cmp     eax, TT_SEMI
        jne     .next
        test    ebx, ebx
        jnz     .next
        call    ps_adv
        jmp     .done
.close:
        test    ebx, ebx
        jz      .done
        call    ps_adv
        dec     ebx
        jnz     .loop
.done:
        add     rsp, 32
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; ast_new(ecx = kind) -> rax (line/col from current token)
; ---------------------------------------------------------------------------
ast_new:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     rcx, NA_SIZE
        call    arena_alloc
        test    rax, rax
        jz      .out
        mov     [rbp-16], rax
        mov     rcx, [ast_all]
        mov     [rax+NA_ALL], rcx
        mov     [ast_all], rax
        mov     ecx, [rbp-8]
        mov     [rax+NA_KIND], ecx
        call    ps_cur
        mov     rcx, [rbp-16]
        test    rax, rax
        jz      .ret
        mov     edx, [rax+TK_LINE]
        mov     [rcx+NA_LINE], edx
        mov     edx, [rax+TK_COL]
        mov     [rcx+NA_COL], edx
        mov     edx, [rax+TK_SLEN]
        mov     [rcx+NA_SPAN], edx
.ret:
        mov     rax, rcx
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; ast_bin(ecx = op, rdx = left, r8 = right) -> rax
; ---------------------------------------------------------------------------
ast_bin:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-16], rdx
        mov     [rbp-24], r8
        mov     ecx, N_BINOP
        call    ast_new
        mov     ecx, [rbp-8]
        mov     [rax+NA_OP], ecx
        mov     rdx, [rbp-16]
        mov     [rax+NA_A], rdx
        mov     rdx, [rbp-24]
        mov     [rax+NA_B], rdx
        mov     [rbp-32], rax
        mov     rcx, rax
        mov     rdx, [rbp-16]
        mov     r8, [rbp-24]
        call    ast_span_from
        mov     rax, [rbp-32]
        leave
        ret

; ---------------------------------------------------------------------------
; ast_span_from(rcx = node, rdx = start node, r8 = end node)
;   Gives a compound expression the span of its textual extent, so a caret
;   covers "3 + 4" instead of just the last token.
; ---------------------------------------------------------------------------
ast_span_from:
        mov     eax, [rdx+NA_LINE]
        mov     [rcx+NA_LINE], eax
        mov     eax, [rdx+NA_COL]
        mov     [rcx+NA_COL], eax
        mov     eax, [r8+NA_LINE]
        cmp     eax, [rdx+NA_LINE]
        jne     .simple
        mov     eax, [r8+NA_COL]
        add     eax, [r8+NA_SPAN]
        sub     eax, [rdx+NA_COL]
        jns     .store
.simple:
        mov     eax, [rdx+NA_SPAN]
.store:
        test    eax, eax
        jnz     .ok
        mov     eax, 1
.ok:
        mov     [rcx+NA_SPAN], eax
        ret

; ---------------------------------------------------------------------------
; append_node(rcx = *head, rdx = *tail, r8 = node)
; ---------------------------------------------------------------------------
append_node:
        mov     rax, [rcx]
        test    rax, rax
        jnz     .have
        mov     [rcx], r8
        mov     [rdx], r8
        ret
.have:
        mov     rax, [rdx]
        mov     [rax+NA_NEXT], r8
        mov     [rdx], r8
        ret

; ---------------------------------------------------------------------------
; parse_base_type() -> eax = TY_* of a type without `[N]` suffixes, or -1
;   when the current token does not name a type (already reported).
; ---------------------------------------------------------------------------
parse_base_type:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        call    ps_cur
        mov     [rbp-8], rax
        mov     eax, [rax+TK_TYPE]

        cmp     eax, TT_INT_T
        je      .int
        cmp     eax, TT_FLOAT_T
        je      .float
        cmp     eax, TT_BOOL_T
        je      .bool
        cmp     eax, TT_STRING_T
        je      .string
        cmp     eax, TT_CHAR_T
        je      .char
        cmp     eax, TT_VOID_T
        je      .void
        cmp     eax, TT_ANY_T
        je      .any
        cmp     eax, TT_IDENT
        je      .ident
        jmp     .bad
.int:   mov     dword [rbp-16], TY_INT
        jmp     .prim_take
.float: mov     dword [rbp-16], TY_FLOAT
        jmp     .prim_take
.bool:  mov     dword [rbp-16], TY_BOOL
        jmp     .prim_take
.string:mov     dword [rbp-16], TY_STRING
        jmp     .prim_take
.char:  mov     dword [rbp-16], TY_CHAR
        jmp     .prim_take
.void:  mov     dword [rbp-16], TY_VOID
        jmp     .prim_take
.any:   mov     dword [rbp-16], TY_ANY
        jmp     .prim_take
.prim_take:
        call    ps_adv
        jmp     .done

.ident:
        ; `Ptr[Type]` or a user-defined (struct) type name
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+TK_PTR]
        mov     ecx, [rcx+TK_LEN]
        cmp     ecx, 3
        jne     .named
        cmp     byte [rdx], 'P'
        jne     .named
        cmp     byte [rdx+1], 't'
        jne     .named
        cmp     byte [rdx+2], 'r'
        jne     .named
        call    ps_adv                       ; 'Ptr'
        mov     ecx, TT_LBRACKET
        lea     rdx, [rel t_expected_lbracket]
        call    ps_expect
        call    parse_type_nested
        mov     [rbp-20], eax
        mov     ecx, TT_RBRACKET
        lea     rdx, [rel t_expected_rbracket]
        call    ps_expect
        mov     ecx, [rbp-20]
        call    ty_ptr
        mov     [rbp-16], eax
        jmp     .done
.named:
        mov     rcx, [rbp-8]
        call    gn_param                     ; `T` of a generic
        mov     [rbp-16], eax
        cmp     eax, -1
        jne     .prim_take
        xor     ecx, ecx
        call    mod_qual_at
        test    eax, eax
        jnz     .module
        call    ps_path
        test    eax, eax
        jz      .module
        mov     [rbp-24], eax
        mov     ecx, E_TYPE_NAME
        lea     rdx, [rel t_no_module]
        call    ps_err
        mov     eax, [rbp-24]
        inc     eax
        add     [ps_i], rax
        mov     dword [rbp-16], TY_ERROR
        jmp     .done
.module:
        call    mod_type_name
        cmp     rax, -1
        jne     .resolved
        mov     dword [rbp-16], TY_ERROR     ; reported
        call    ps_adv
        jmp     .done
.resolved:
        mov     [rbp-32], rax
        mov     [rbp-40], rdx
        mov     rcx, rax
        xor     r8d, r8d
        call    gn_find
        cmp     eax, -1
        je      .not_generic
        mov     ecx, eax
        call    gn_struct
        mov     [rbp-16], eax
        jmp     .done
.not_generic:
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        call    ps_name_id                   ; eax = name id, -1 when full
        cmp     eax, -1
        jne     .name_ok
        mov     ecx, E_LIMIT
        lea     rdx, [rel t_many_names]
        call    ps_err
        mov     dword [rbp-16], TY_ERROR
        call    ps_adv
        jmp     .done
.name_ok:
        mov     ecx, eax
        call    ty_named
        mov     [rbp-16], eax
        call    ps_adv
.done:
        mov     eax, [rbp-16]
        leave
        ret
.bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_type]
        call    ps_err
        mov     eax, -1
        leave
        ret

; ---------------------------------------------------------------------------
; parse_type_at() -> eax = TY_*  (consumes the type and its `[N]` suffixes)
; ---------------------------------------------------------------------------
parse_type_at:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        call    ps_cur
        mov     [rbp-8], rax
        call    parse_base_type
        mov     [rbp-16], eax
        cmp     eax, -1
        je      .bad
        ; zero or more `[N]` suffixes; collect first, then build inside-out so
        ; that in `Int[2][3] g` the leftmost bracket is the outermost dimension
        mov     dword [rbp-28], 0             ; number of dimensions
.suffix_loop:
        call    ps_type
        cmp     eax, TT_LBRACKET
        jne     .build
        mov     ecx, 1
        call    ps_type_n
        cmp     eax, TT_INTLIT
        jne     .no_length
        call    ps_adv
        call    ps_cur
        mov     rcx, [rax+TK_VAL]
        mov     [rbp-24], ecx
        cmp     rcx, 1
        jl      .len_bad
        cmp     rcx, 65536
        jle     .len_ok
.len_bad:
        mov     ecx, E_INDEX
        lea     rdx, [rel t_array_len]
        call    ps_err
        mov     dword [rbp-24], 1
.len_ok:
        call    ps_adv
        mov     ecx, TT_RBRACKET
        lea     rdx, [rel t_expected_rbracket]
        call    ps_expect
        test    eax, eax
        jz      .bad
        mov     eax, [rbp-28]
        cmp     eax, 8
        jae     .suffix_bad
        mov     ecx, [rbp-24]
        mov     [rbp-64+rax*4], ecx
        inc     dword [rbp-28]
        jmp     .suffix_loop
.no_length:
        cmp     dword [rbp-16], TY_ERROR      ; it follows from an error in the name
        je      .skip
        call    ps_adv
        call    ps_type
        lea     rdx, [rel t_array_gen]
        cmp     eax, TT_IDENT
        je      .say
        mov     ecx, eax
        call    is_type_word
        lea     rdx, [rel t_array_gen]
        test    eax, eax
        jnz     .say
        lea     rdx, [rel t_array_len]
.say:
        mov     ecx, E_INDEX
        call    ps_err
        dec     qword [ps_i]
        mov     dword [rbp-16], TY_ERROR
.skip:
        call    ps_skip_brackets
        jmp     .suffix_loop
.build:
        cmp     dword [rbp-16], TY_ERROR
        je      .ok
        cmp     dword [rbp-28], 0
        je      .ok
        dec     dword [rbp-28]
        mov     eax, [rbp-28]
        mov     ecx, [rbp-16]
        mov     edx, [rbp-64+rax*4]
        call    ty_array
        mov     [rbp-16], eax
        jmp     .build
.suffix_bad:
        mov     ecx, E_INDEX
        lea     rdx, [rel t_array_len]
        call    ps_err
        call    ps_sync
        mov     eax, TY_ERROR
        leave
        ret

.ok:
        mov     rcx, [rbp-8]
        mov     edx, [rbp-16]
        call    ps_type_limits
        mov     eax, [rbp-16]
        leave
        ret
.bad:
        mov     eax, TY_ERROR
        leave
        ret

; ---------------------------------------------------------------------------
; ps_type_limits(rcx = first token of the type, edx = type)
;   Limits that type.asm can only flag are reported here, at the type.
; ---------------------------------------------------------------------------
ps_type_limits:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        cmp     dword [ty_overflow], 1
        jne     .ok_table
        mov     dword [ty_overflow], 2
        lea     rcx, [rel t_table_full]
        jmp     .limit
.ok_table:
        mov     ecx, [rbp-16]
        call    ty_size
        cmp     eax, TY_MAX_BYTES
        jle     .ok_done
        lea     rcx, [rel t_type_big]
.limit:
        call    tail_cstr
        mov     rcx, [rbp-8]
        mov     edx, E_LIMIT
        call    diag_error_tok
        inc     qword [ps_errs]
.ok_done:
        leave
        ret

; ---------------------------------------------------------------------------
; ps_name_id(rcx = ptr, edx = len) -> eax = stable id for a type name
; ---------------------------------------------------------------------------
ps_name_id:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     [rbp-24], rbx
        mov     [rbp-32], r12
        xor     ebx, ebx
        lea     r12, [rel ps_names]
.loop:
        cmp     ebx, [ps_nnames]
        jae     .add
        mov     rax, rbx
        shl     rax, 4
        cmp     qword [r12+rax], 0
        je      .next
        ; intern by TEXT, not by token pointer: the lexer does not intern
        ; identifiers, so every use of `P` has its own TK_PTR and pointer
        ; identity would mint a fresh type id per use site.
        mov     rax, rbx
        shl     rax, 4
        mov     rcx, [r12+rax+8]              ; stored length
        cmp     rcx, [rbp-16]
        jne     .next
        mov     rcx, [r12+rax]                ; stored text
        mov     rdx, [rbp-8]
        mov     r8, [rbp-16]
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     eax, ebx
        jmp     .out
.next:
        inc     ebx
        jmp     .loop
.add:
        mov     eax, [ps_nnames]
        cmp     eax, MAX_NAMES
        jae     .full
        mov     rdx, rax
        shl     rdx, 4
        mov     rcx, [rbp-8]
        mov     [r12+rdx], rcx
        mov     rcx, [rbp-16]
        mov     [r12+rdx+8], rcx
        inc     dword [ps_nnames]
        jmp     .out
.full:
        mov     eax, -1                    ; never alias another name's id
.out:
        mov     rbx, [rbp-24]
        mov     r12, [rbp-32]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_program()
; ---------------------------------------------------------------------------
parse_program:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     qword [ps_i], 0
        mov     qword [ps_errs], 0
        mov     qword [ps_nsyntax], 0
        mov     qword [ps_err_at], 0
        mov     dword [ps_panic], 0
        mov     dword [ps_nest], 0
        mov     dword [ps_fatal], 0
        mov     dword [ps_negok], 0
        mov     qword [ast_all], 0
        mov     ecx, N_PROGRAM
        call    ast_new
        mov     [ps_prog], rax
        mov     [rbp-32], rax
        xor     r12, r12                  ; head
        xor     r13, r13                  ; tail
        mov     dword [rbp-72], 0         ; at the instances of generics?
        cmp     dword [mod_n], 0
        je      .loop                     ; a test set up ps_tok itself
        call    mod_scan_structs
        xor     ecx, ecx
        call    mod_select
.loop:
        ; the methods of a struct follow it as functions
        mov     rax, [ps_methods]
        test    rax, rax
        jz      .decl
        mov     rcx, [rax+NA_NEXT]
        mov     [ps_methods], rcx
        mov     qword [rax+NA_NEXT], 0
        mov     qword [rbp-40], -1
        jmp     .have_node
.decl:
        call    ps_type
        cmp     eax, TT_EOF
        je      .module_done
        mov     rax, [ps_i]
        mov     [rbp-40], rax             ; token index guard
        call    parse_decl
        test    rax, rax
        jz      .no_node
.have_node:
        mov     [rbp-64], rax
        mov     rcx, rax
        call    mod_mangle_decl
        mov     rax, [rbp-64]
        lea     rcx, [rbp-48]             ; head slot
        mov     [rbp-48], r12
        lea     rdx, [rbp-56]             ; tail slot
        mov     [rbp-56], r13
        mov     r8, rax
        lea     rcx, [rbp-48]
        lea     rdx, [rbp-56]
        call    append_node
        mov     r12, [rbp-48]
        mov     r13, [rbp-56]
.no_node:
        mov     rax, [ps_i]
        cmp     rax, [rbp-40]
        jne     .loop
        ; no progress: force one token to avoid an infinite loop
        call    ps_adv
        jmp     .loop
.module_done:
        cmp     dword [ps_fatal], 0
        jne     .done
        cmp     dword [rbp-72], 0
        jne     .instance
        mov     ecx, [mod_cur]
        inc     ecx
        cmp     ecx, [mod_n]
        jae     .instances
        call    mod_select
        jmp     .loop
.instances:
        mov     dword [rbp-72], 1
.instance:
        call    gn_next
        test    rax, rax
        jz      .done
        mov     qword [rbp-40], -1
        cmp     rax, -1
        je      .instance
        jmp     .have_node
.done:
        mov     rax, [rbp-32]
        mov     [rax+NA_A], r12
        mov     qword [ps_prog], rax
        mov     rax, [ps_errs]
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_decl() -> rax = node or 0
; ---------------------------------------------------------------------------
parse_decl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     dword [ps_vis], 0
.start:
        mov     dword [ps_panic], 0

        call    ps_type
        cmp     eax, TT_HASH
        je      .import
        cmp     eax, TT_PROCESS
        je      .fn
        cmp     eax, TT_TEST
        je      .test_fn
        cmp     eax, TT_CONST
        je      .const
        cmp     eax, TT_GLOBAL
        je      .global
        mov     ecx, FL_PUB
        cmp     eax, TT_PUB
        je      .visibility
        mov     ecx, FL_PRIV
        cmp     eax, TT_PRIV
        je      .visibility
        mov     ecx, FL_PROT
        cmp     eax, TT_PROT
        je      .visibility
        cmp     eax, TT_INLINE
        je      .modifier
        cmp     eax, TT_ASYNC
        je      .modifier
        cmp     eax, TT_CLASS
        je      .unimpl_class
        cmp     eax, TT_STRUCT
        je      .struct_decl
        cmp     eax, TT_ENUM
        je      .enum_decl
        cmp     eax, TT_NAMESPACE
        je      .unimpl_ns
        cmp     eax, TT_MODULE
        je      .unimpl_module
        cmp     eax, TT_MACRO
        je      .unimpl_macro
        cmp     eax, TT_TYPES
        je      .unimpl_types
        cmp     eax, TT_OPERATOR
        je      .unimpl_operator
        ; type keyword -> top-level variable (global storage)
        cmp     eax, TT_INT_T
        je      .toplevel_var
        cmp     eax, TT_FLOAT_T
        je      .toplevel_var
        cmp     eax, TT_BOOL_T
        je      .toplevel_var
        cmp     eax, TT_STRING_T
        je      .toplevel_var
        cmp     eax, TT_CHAR_T
        je      .toplevel_var
        cmp     eax, TT_ANY_T
        je      .toplevel_var
        call    ps_at_let
        test    eax, eax
        jnz     .toplevel_var
        ; anything else at top level. ps_sync stops in front of a '}': step over
        ; it here, as the caller only does so when no modifier was consumed
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_name]
        call    ps_err
        mov     rax, [ps_i]
        mov     [rbp-32], rax
        call    ps_sync
        mov     rax, [ps_i]
        cmp     rax, [rbp-32]
        jne     .junk_skipped
        call    ps_adv
.junk_skipped:
        xor     eax, eax
        jmp     .out

.import:
        cmp     dword [ps_vis], 0
        je      .import_plain
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_vis_use]
        call    ps_err
        mov     dword [ps_vis], 0
.import_plain:
        call    parse_import
        jmp     .out
.fn:
        call    parse_fn
.read:
        mov     [rbp-32], rax
        call    gn_end
        mov     rax, [rbp-32]
        jmp     .out
.test_fn:
        call    ps_adv
        call    parse_fn
        mov     [rbp-32], rax
        call    gn_end
        mov     rax, [rbp-32]
        test    rax, rax
        jz      .out
        or      dword [rax+NA_E], FL_TEST
        jmp     .out
.const:
        call    ps_adv
        call    parse_var_decl2
        test    rax, rax
        jz      .out
        or      dword [rax+NA_FLAGS], FL_CONST | FL_GLOBAL
        jmp     .out
.global:
        call    ps_adv
        call    parse_var_decl2
        test    rax, rax
        jz      .out
        or      dword [rax+NA_FLAGS], FL_GLOBAL
        jmp     .out
.toplevel_var:
        call    parse_var_decl2
        test    rax, rax
        jz      .out
        or      dword [rax+NA_FLAGS], FL_GLOBAL
        jmp     .out
.visibility:
        cmp     dword [ps_vis], 0
        jne     .second_vis
        mov     [ps_vis], ecx
.modifier:
        call    ps_adv
        jmp     .start
.second_vis:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_two_vis]
        call    ps_err
        jmp     .modifier
.unimpl_class:
        mov     [rbp-24], 24
        lea     rdx, [rel t_unimpl_class]
        jmp     .unimpl
.struct_decl:
        call    parse_struct
        jmp     .read
.enum_decl:
        call    parse_enum
        jmp     .out
.unimpl_ns:
        lea     rdx, [rel t_unimpl_ns]
        jmp     .unimpl
.unimpl_module:
        lea     rdx, [rel t_unimpl_module]
        jmp     .unimpl
.unimpl_macro:
        lea     rdx, [rel t_unimpl_macro]
        jmp     .unimpl
.unimpl_types:
        lea     rdx, [rel t_unimpl_types]
        jmp     .unimpl
.unimpl_operator:
        lea     rdx, [rel t_unimpl_operator]
.unimpl:
        mov     ecx, E_UNIMPL
        call    ps_err
        ; skip the declaration (balanced braces or to ';')
        call    skip_decl
        mov     dword [ps_panic], 0
        xor     eax, eax
.out:
        test    rax, rax
        jz      .no_node
        mov     ecx, [ps_vis]
        or      [rax+NA_FLAGS], ecx
.no_node:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; skip_decl() -- consumes a balanced block or up to ';'
; ---------------------------------------------------------------------------
skip_decl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rbx
        xor     ebx, ebx
.loop:
        call    ps_type
        cmp     eax, TT_EOF
        je      .done
        cmp     eax, TT_LBRACE
        jne     .notopen
        inc     ebx
        call    ps_adv
        jmp     .loop
.notopen:
        cmp     eax, TT_RBRACE
        jne     .notclose
        dec     ebx
        call    ps_adv
        cmp     ebx, 0
        jle     .done
        jmp     .loop
.notclose:
        cmp     eax, TT_SEMI
        jne     .adv
        cmp     ebx, 0
        jne     .adv
        call    ps_adv
        jmp     .done
.adv:
        call    ps_adv
        jmp     .loop
.done:
        mov     rbx, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_import() -> rax = N_IMPORT node
; ---------------------------------------------------------------------------
parse_import:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     ecx, N_IMPORT
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv                    ; '#'
        ; expect the literal word "use"
        call    ps_cur
        mov     [rbp-16], rax
        mov     ecx, [rax+TK_TYPE]
        cmp     ecx, TT_IDENT
        jne     .bad
        cmp     dword [rax+TK_LEN], 3
        jne     .bad
        mov     rcx, [rax+TK_PTR]
        lea     rdx, [rel kw_use]
        mov     r8d, 3
        call    mem_eq
        test    eax, eax
        jz      .bad
        call    ps_adv
        call    ps_cur
        mov     [rbp-24], rax
        mov     ecx, [rax+TK_TYPE]
        cmp     ecx, TT_STRLIT
        je      .string_form
        cmp     ecx, TT_IDENT
        jne     .bad
        mov     rax, [rbp-8]
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        call    ps_adv
        ; optional .second
        call    ps_type
        cmp     eax, TT_DOT
        jne     .end
        call    ps_adv
        call    ps_cur
        mov     rax, [rbp-8]
        mov     [rax+NA_B], rcx
        call    ps_adv
        jmp     .end
.string_form:
        mov     rax, [rbp-8]
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     dword [rax+NA_FLAGS], 1
        call    ps_adv
.end:
        mov     rax, [rbp-8]
        leave
        ret
.bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; parse_struct() -> rax = N_STRUCT node (current token is 'struct')
;   struct Name { Type field; ... }
; ---------------------------------------------------------------------------
parse_struct:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 160
        mov     qword [rbp-80], 0            ; field list head
        mov     qword [rbp-88], 0            ; field list tail

        call    ps_adv                       ; 'struct'
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .bad
        mov     [rbp-32], rax                ; name token
        call    ps_adv
        call    ps_type
        cmp     eax, TT_LBRACKET
        jne     .named
        xor     ecx, ecx
        call    gn_params
.named:
        mov     ecx, TT_LBRACE
        lea     rdx, [rel t_expected_lbrace]
        call    ps_expect

.field_loop:
        call    ps_type
        cmp     eax, TT_RBRACE
        je      .fields_done
        cmp     eax, TT_EOF
        je      .fields_done
        mov     dword [rbp-92], 0            ; a method: its visibility
.visibility:
        call    ps_type
        mov     ecx, FL_PUB
        cmp     eax, TT_PUB
        je      .modifier
        mov     ecx, FL_PRIV
        cmp     eax, TT_PRIV
        je      .modifier
        mov     ecx, FL_PROT
        cmp     eax, TT_PROT
        je      .modifier
        cmp     eax, TT_PROCESS
        je      .method
        cmp     dword [rbp-92], 0
        je      .field
        dec     qword [ps_i]                 ; at the modifier
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_vis_field]
        call    ps_err
        inc     qword [ps_i]
        call    ps_type
        cmp     eax, TT_RBRACE
        je      .fields_done
        cmp     eax, TT_EOF
        je      .fields_done
        jmp     .field
.modifier:
        cmp     dword [rbp-92], 0
        jne     .second
        mov     [rbp-92], ecx
.modifier_read:
        call    ps_adv
        jmp     .visibility
.second:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_two_vis]
        call    ps_err
        jmp     .modifier_read
.method:
        mov     rcx, [rbp-32]
        mov     [ps_owner], rcx
        call    parse_fn
        mov     qword [ps_owner], 0
        test    rax, rax
        jz      .field_loop
        ; nobody else can have a value of a private struct
        mov     ecx, [rbp-92]
        cmp     ecx, FL_PUB
        jne     .method_vis
        and     ecx, [ps_vis]
.method_vis:
        or      ecx, FL_METHOD
        or      [rax+NA_FLAGS], ecx
        lea     rcx, [ps_methods]
        lea     rdx, [ps_mlast]
        mov     r8, rax
        call    append_node
        jmp     .field_loop
.field:
        call    parse_type_at
        mov     [rbp-40], eax                ; field type
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .field_bad
        mov     [rbp-48], rax                ; field name token

        mov     ecx, N_FIELD
        call    ast_new
        mov     [rbp-56], rax
        mov     edx, [rbp-40]
        mov     [rax+NA_TTYPE], edx
        mov     rcx, [rbp-48]
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     [rax+NA_A], rcx
        call    ps_adv
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect

        lea     rcx, [rbp-80]
        lea     rdx, [rbp-88]
        mov     r8, [rbp-56]
        call    append_node
        jmp     .field_loop

.fields_done:
        mov     ecx, TT_RBRACE
        lea     rdx, [rel t_expected_rbrace]
        call    ps_expect
        cmp     qword [rbp-80], 0
        jne     .have_fields
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_empty_struct]
        call    ps_err
.have_fields:
        mov     ecx, N_STRUCT
        call    ast_new
        mov     [rbp-56], rax
        mov     rcx, [rbp-32]
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     [rax+NA_A], rcx
        ; diagnostics point at the name, not at the token after '}'
        mov     edx, [rcx+TK_LINE]
        mov     [rax+NA_LINE], edx
        mov     edx, [rcx+TK_COL]
        mov     [rax+NA_COL], edx
        mov     edx, [rcx+TK_SLEN]
        mov     [rax+NA_SPAN], edx
        mov     rdx, [rbp-80]
        mov     [rax+NA_C], rdx
        mov     ecx, [gn_flag]
        or      [rax+NA_FLAGS], ecx
        mov     rax, [rbp-56]
        leave
        ret
.field_bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        jmp     .fields_done
.bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; parse_enum() -> rax = N_STRUCT node with FL_ENUM or 0 (current token is 'enum')
;   `enum Color { Red, Green, Blue = 7 }`: a value without a number has the one
;   after the value before it, the first has 0. NA_C: an N_FIELD for each value.
; ---------------------------------------------------------------------------
parse_enum:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     qword [rbp-8], 0             ; list of values
        mov     qword [rbp-16], 0
        mov     qword [rbp-24], 0            ; the next number
        call    ps_adv                       ; 'enum'
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .bad
        mov     [rbp-32], rax                ; name token
        call    ps_adv
        mov     ecx, TT_LBRACE
        lea     rdx, [rel t_expected_lbrace]
        call    ps_expect
.value:
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_RBRACE
        je      .done
        cmp     dword [rax+TK_TYPE], TT_EOF
        je      .done
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .not_name
        mov     [rbp-40], rax
        mov     ecx, N_FIELD
        call    ast_new
        mov     [rbp-48], rax
        mov     rcx, [rbp-40]
        mov     [rax+NA_A], rcx
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        call    ps_adv
        call    ps_type
        cmp     eax, TT_ASSIGN
        jne     .numbered
        call    ps_adv
        call    ps_type
        cmp     eax, TT_INTLIT
        je      .number
        cmp     eax, TT_MINUS
        jne     .not_number
        mov     ecx, 1
        call    ps_type_n
        cmp     eax, TT_INTLIT
        jne     .not_number
.number:
        call    parse_unary
        mov     rcx, [rax+NA_A]
        cmp     dword [rax+NA_KIND], N_INTLIT
        je      .set
        cmp     dword [rax+NA_KIND], N_UNOP
        jne     .not_number
        cmp     dword [rcx+NA_KIND], N_INTLIT
        jne     .not_number
        mov     rcx, [rcx+NA_A]
        neg     rcx
.set:
        mov     [rbp-24], rcx
.numbered:
        mov     r8, [rbp-48]
        mov     rax, [rbp-24]
        mov     [r8+NA_D], rax
        inc     qword [rbp-24]
        lea     rcx, [rbp-8]
        lea     rdx, [rbp-16]
        call    append_node
        call    ps_type
        cmp     eax, TT_COMMA
        jne     .done
        call    ps_adv
        jmp     .value
.not_number:
        lea     rdx, [rel t_expected_int]
        jmp     .wrong
.not_name:
        lea     rdx, [rel t_expected_ident]
.wrong:
        mov     ecx, E_SYNTAX
        call    ps_err
        call    ps_sync
.done:
        mov     ecx, TT_RBRACE
        lea     rdx, [rel t_enum_end]
        call    ps_expect
        cmp     qword [rbp-8], 0
        jne     .have_values
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_empty_enum]
        call    ps_err
.have_values:
        mov     ecx, N_STRUCT
        call    ast_new
        mov     dword [rax+NA_FLAGS], FL_ENUM
        mov     rcx, [rbp-32]
        mov     [rax+NA_A], rcx
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     edx, [rcx+TK_LINE]
        mov     [rax+NA_LINE], edx
        mov     edx, [rcx+TK_COL]
        mov     [rax+NA_COL], edx
        mov     edx, [rcx+TK_SLEN]
        mov     [rax+NA_SPAN], edx
        mov     rdx, [rbp-8]
        mov     [rax+NA_C], rdx
        leave
        ret
.bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; parse_fn() -> rax = N_FN node (current token is 'process')
; ---------------------------------------------------------------------------
parse_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 160
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     dword [ps_panic], 0
        call    ps_adv                    ; 'process'
        mov     ecx, N_FN
        call    ast_new
        mov     [rbp-32], rax             ; fn node
        ; name
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .noname
        mov     rcx, [rbp-32]
        mov     rdx, [rax+TK_PTR]
        mov     [rcx+NA_A], rdx
        mov     edx, [rax+TK_LEN]
        mov     [rcx+NA_LEN], edx
        cmp     qword [ps_owner], 0
        je      .named
        ; a method is the function `Point.move`
        mov     r12, rax
        mov     rcx, [ps_owner]
        mov     ecx, [rcx+TK_LEN]
        lea     ecx, [rcx+rdx+8]
        call    arena_alloc
        mov     rcx, [rbp-32]
        mov     [rcx+NA_A], rax
        mov     r8, rax
        mov     r9, [ps_owner]
        mov     rdx, [r9+TK_PTR]
        mov     r9d, [r9+TK_LEN]
        call    .copy
        mov     byte [r8], '.'
        inc     r8
        mov     rdx, [r12+TK_PTR]
        mov     r9d, [r12+TK_LEN]
        call    .copy
        sub     r8, [rcx+NA_A]
        mov     [rcx+NA_LEN], r8d
.named:
        call    ps_adv
        jmp     .params
; (r8 = where to, rdx = from, r9d = length) -> r8 behind it
.copy:
        test    r9d, r9d
        jz      .copied
        mov     al, [rdx]
        mov     [r8], al
        inc     rdx
        inc     r8
        dec     r9d
        jmp     .copy
.copied:
        ret
.noname:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_name]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        jmp     .out
.params:
        call    ps_type
        cmp     eax, TT_LBRACKET
        jne     .plain
        cmp     qword [ps_owner], 0
        je      .generic
        call    gn_skip
        jmp     .plain
.generic:
        mov     ecx, 1
        call    gn_params
.plain:
        ; optional generic parameter list: type(T, U)
        call    ps_type
        cmp     eax, TT_TYPE
        jne     .no_generics
        mov     ecx, E_UNIMPL
        lea     rdx, [rel t_unimpl_generic]
        call    ps_err
        call    ps_adv
        call    ps_accept
        mov     ecx, TT_LPAREN
        call    ps_accept
        mov     r12d, 1
.gen_skip:
        test    r12d, r12d
        jz      .no_generics
        call    ps_type
        cmp     eax, TT_EOF
        je      .no_generics
        cmp     eax, TT_RPAREN
        je      .gen_end
        call    ps_adv
        jmp     .gen_skip
.gen_end:
        call    ps_adv
.no_generics:
        mov     ecx, TT_LPAREN
        lea     rdx, [rel t_expected_lparen]
        call    ps_expect
        ; parameters
        xor     r12, r12                  ; head
        xor     r13, r13                  ; tail
        cmp     qword [ps_owner], 0
        je      .ploop
        call    ps_at_self
        test    eax, eax
        jz      .ploop
        ; `self`: a pointer to the struct
        mov     ecx, N_VARDECL
        call    ast_new
        mov     r12, rax
        mov     r13, rax
        call    ps_cur
        mov     [r12+NA_A], rax
        mov     rdx, [rax+TK_PTR]
        mov     [r12+NA_B], rdx
        mov     edx, [rax+TK_LEN]
        mov     [r12+NA_LEN], edx
        mov     dword [r12+NA_FLAGS], FL_PARAM
        mov     rax, [ps_owner]
        mov     rcx, [rax+TK_PTR]
        mov     edx, [rax+TK_LEN]
        call    mod_own_name
        mov     rcx, rax
        call    ps_name_id
        cmp     eax, -1
        je      .self_typed               ; reported where the struct is used
        mov     ecx, eax
        call    ty_named
.self_typed:
        mov     ecx, eax
        call    ty_ptr
        mov     [r12+NA_TTYPE], eax
        mov     dword [ps_method], 1
        mov     rax, [rbp-32]
        or      dword [rax+NA_FLAGS], FL_SELF
        call    ps_adv
        mov     ecx, TT_COMMA
        call    ps_accept
        jmp     .ploop
.pself:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_self_first]
        call    ps_err
        call    ps_adv
        mov     ecx, TT_COMMA
        call    ps_accept
.ploop:
        call    ps_type
        cmp     eax, TT_RPAREN
        je      .pdone
        cmp     eax, TT_EOF
        je      .pdone
        call    ps_at_self
        test    eax, eax
        jnz     .pself
        call    parse_type_at
        mov     [rbp-40], eax             ; param type
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .pbad
        mov     [rbp-48], rax             ; name token
        mov     ecx, N_VARDECL
        call    ast_new
        mov     rcx, [rbp-48]
        mov     [rax+NA_A], rcx
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     edx, [rbp-40]
        mov     [rax+NA_TTYPE], edx
        mov     dword [rax+NA_FLAGS], FL_PARAM
        lea     rcx, [rbp-56]
        mov     [rbp-56], r12
        lea     rdx, [rbp-64]
        mov     [rbp-64], r13
        mov     r8, rax
        lea     rcx, [rbp-56]
        lea     rdx, [rbp-64]
        call    append_node
        mov     r12, [rbp-56]
        mov     r13, [rbp-64]
        call    ps_adv
        call    ps_type
        cmp     eax, TT_COMMA
        jne     .pdone
        call    ps_adv
        jmp     .ploop
.pbad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
.pdone:
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        mov     rax, [rbp-32]
        mov     [rax+NA_B], r12
        ; return type
        mov     dword [rbp-72], TY_VOID
        call    ps_type
        cmp     eax, TT_ARROW
        jne     .noret
        call    ps_adv
        call    parse_type_at
        mov     [rbp-72], eax
.noret:
        mov     rax, [rbp-32]
        mov     edx, [rbp-72]
        mov     [rax+NA_D], edx
        ; body
        call    ps_type
        cmp     eax, TT_LBRACE
        jne     .nobody
        call    parse_block
        mov     rcx, [rbp-32]
        mov     [rcx+NA_C], rax
        mov     rax, [rbp-32]
        jmp     .out
.nobody:
        ; `process __name(...) -> T;` -- the runtime supplies the function
        cmp     eax, TT_SEMI
        jne     .nobody_err
        cmp     qword [ps_owner], 0
        jne     .nobody_err
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_A]
        cmp     dword [rax+NA_LEN], 3
        jb      .nobody_err
        cmp     word [rcx], 0x5F5F          ; "__"
        jne     .nobody_err
        mov     ecx, N_BLOCK
        call    ast_new
        mov     rcx, [rbp-32]
        mov     [rcx+NA_C], rax
        or      dword [rcx+NA_FLAGS], FL_EXTERN
        call    ps_adv
        mov     rax, [rbp-32]
        jmp     .out
.nobody_err:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_lbrace]
        call    ps_err
        call    ps_sync
        xor     eax, eax
.out:
        mov     dword [ps_method], 0
        test    rax, rax
        jz      .no_node
        mov     ecx, [gn_flag]
        or      [rax+NA_FLAGS], ecx
.no_node:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ps_is_self(rcx = token) -> eax = 1 when it is `self`
ps_is_self:
        xor     eax, eax
        cmp     dword [rcx+TK_TYPE], TT_IDENT
        jne     .r
        cmp     dword [rcx+TK_LEN], 4
        jne     .r
        mov     rcx, [rcx+TK_PTR]
        cmp     dword [rcx], 'self'
        sete    al
.r:
        ret

; ps_at_self() -> eax = 1 at `self` with a ',' or ')' behind it
ps_at_self:
        sub     rsp, 40
        call    ps_cur
        mov     [rsp+32], rax
        mov     rcx, rax
        call    ps_is_self
        test    eax, eax
        jz      .r
        mov     rcx, [rsp+32]
        cmp     dword [rcx+TK_SIZE+TK_TYPE], TT_COMMA
        je      .r
        cmp     dword [rcx+TK_SIZE+TK_TYPE], TT_RPAREN
        je      .r
        xor     eax, eax
.r:
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; Recursion guard. Statements, expressions and prefix operators nest through
; the parser's own stack; PS_NEST_MAX of them is far below the point where the
; 1 MiB stack runs out (parentheses crash near 500), and the AST depth check in
; sema (SM_DEPTH_MAX) bounds what the later passes recurse over. Past the limit
; the parser reports E0203 once, jumps to end of input and stays silent.
; ---------------------------------------------------------------------------
%define PS_NEST_MAX 200

; ps_enter() -> eax = 1 when the limit was exceeded (caller must not recurse)
ps_enter:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        inc     dword [ps_nest]
        cmp     dword [ps_nest], PS_NEST_MAX
        jbe     .ok
        cmp     dword [ps_fatal], 0
        jne     .deep
        mov     ecx, E_LIMIT
        lea     rdx, [rel t_too_deep]
        call    ps_err
        mov     dword [ps_fatal], 1
        mov     rax, [ps_ntok]
        test    rax, rax
        jz      .deep
        dec     rax
        mov     [ps_i], rax
.deep:
        mov     eax, 1
        leave
        ret
.ok:
        xor     eax, eax
        leave
        ret

; parse_type_nested() -- the recursive step of `Ptr[Ptr[...]]`, depth-guarded
parse_type_nested:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    ps_enter
        test    eax, eax
        jnz     .deep
        call    parse_type_at
        dec     dword [ps_nest]
        leave
        ret
.deep:
        dec     dword [ps_nest]
        mov     eax, TY_ERROR
        leave
        ret

parse_stmt:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    ps_enter
        test    eax, eax
        jnz     .deep
        call    parse_stmt_inner
        dec     dword [ps_nest]
        leave
        ret
.deep:
        dec     dword [ps_nest]
        xor     eax, eax
        leave
        ret

parse_expr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    ps_enter
        test    eax, eax
        jnz     .deep
        call    parse_expr_inner
        dec     dword [ps_nest]
        leave
        ret
.deep:
        dec     dword [ps_nest]
        mov     ecx, N_EMPTY
        call    ast_new
        leave
        ret

parse_unary_nested:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    ps_enter
        test    eax, eax
        jnz     .deep
        call    parse_unary_inner
        dec     dword [ps_nest]
        leave
        ret
.deep:
        dec     dword [ps_nest]
        mov     ecx, N_EMPTY
        call    ast_new
        leave
        ret

; parse_unary() -- the entry parse_bin uses; prefix operators nest through
; parse_unary_nested
parse_unary:
        jmp     parse_unary_inner

; ---------------------------------------------------------------------------
; parse_block() -> rax = N_BLOCK
; ---------------------------------------------------------------------------
parse_block:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     ecx, N_BLOCK
        call    ast_new
        mov     [rbp-8], rax
        mov     ecx, TT_LBRACE
        lea     rdx, [rel t_expected_lbrace]
        call    ps_expect
        mov     rcx, [rbp-8]
        xor     edx, edx
        call    parse_statements
        mov     ecx, TT_RBRACE
        lea     rdx, [rel t_expected_rbrace]
        call    ps_expect
        mov     rax, [rbp-8]
        leave
        ret

; ps_at_case() -> eax = 1 at `case` or `default`
ps_at_case:
        sub     rsp, 40
        call    ps_type
        cmp     eax, TT_CASE
        je      .yes
        cmp     eax, TT_DEFAULT
        je      .yes
        xor     eax, eax
        add     rsp, 40
        ret
.yes:
        mov     eax, 1
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; parse_statements(rcx = N_BLOCK, edx = 1 in a case) -- what is in the block: up to
;   the '}', or in a `switch` up to the next case
; ---------------------------------------------------------------------------
parse_statements:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], r12
        mov     [rbp-16], r13
        mov     [rbp-24], rcx
        mov     [rbp-44], edx
        xor     r12, r12
        xor     r13, r13
.loop:
        call    ps_type
        cmp     eax, TT_RBRACE
        je      .done
        cmp     eax, TT_EOF
        je      .done
        cmp     dword [rbp-44], 0
        je      .statement
        call    ps_at_case
        test    eax, eax
        jnz     .done
.statement:
        mov     rax, [ps_i]
        mov     [rbp-56], rax
        call    parse_stmt
        test    rax, rax
        jz      .skip
        lea     rcx, [rbp-32]
        mov     [rbp-32], r12
        lea     rdx, [rbp-40]
        mov     [rbp-40], r13
        mov     r8, rax
        lea     rcx, [rbp-32]
        lea     rdx, [rbp-40]
        call    append_node
        mov     r12, [rbp-32]
        mov     r13, [rbp-40]
.skip:
        mov     rax, [ps_i]
        cmp     rax, [rbp-56]
        jne     .loop
        call    ps_skip_stmt
        jmp     .loop
.done:
        mov     rax, [rbp-24]
        mov     [rax+NA_A], r12
        mov     r12, [rbp-8]
        mov     r13, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_switch() -> rax = N_SWITCH
;   `switch (x) { case 1, 2: ... default: ... }`; cases that follow each other
;   directly share what comes behind the last of them.
; ---------------------------------------------------------------------------
parse_switch:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     ecx, N_SWITCH
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv
        mov     ecx, TT_LPAREN
        lea     rdx, [rel t_expected_lparen]
        call    ps_expect
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        mov     ecx, TT_LBRACE
        lea     rdx, [rel t_expected_lbrace]
        call    ps_expect
        mov     qword [rbp-16], 0         ; the cases
        mov     qword [rbp-24], 0
        mov     dword [rbp-60], 0         ; was there a `default`?
.case:
        call    ps_at_case
        test    eax, eax
        jz      .cases_done
        mov     ecx, N_CASE
        call    ast_new
        mov     [rbp-32], rax
        mov     qword [rbp-40], 0         ; its values
        mov     qword [rbp-48], 0
.label:
        call    ps_type
        cmp     eax, TT_CASE
        je      .value
        cmp     eax, TT_DEFAULT
        jne     .labels_done
        cmp     dword [rbp-60], 0
        je      .default
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_two_defaults]
        call    ps_err
.default:
        mov     dword [rbp-60], 1
        mov     rcx, [rbp-32]
        mov     dword [rcx+NA_D], 1
        call    ps_adv
        jmp     .colon
.value:
        call    ps_adv                    ; 'case' or ','
        call    parse_expr
        mov     r8, rax
        lea     rcx, [rbp-40]
        lea     rdx, [rbp-48]
        call    append_node
        call    ps_type
        cmp     eax, TT_COMMA
        je      .value
.colon:
        mov     ecx, TT_COLON
        lea     rdx, [rel t_expected_colon]
        call    ps_expect
        jmp     .label
.labels_done:
        mov     rax, [rbp-32]
        mov     rcx, [rbp-40]
        mov     [rax+NA_A], rcx
        mov     ecx, N_BLOCK
        call    ast_new
        mov     rcx, [rbp-32]
        mov     [rcx+NA_B], rax
        mov     rcx, rax
        mov     edx, 1
        call    parse_statements
        mov     r8, [rbp-32]
        lea     rcx, [rbp-16]
        lea     rdx, [rbp-24]
        call    append_node
        jmp     .case
.cases_done:
        mov     rax, [rbp-8]
        mov     rcx, [rbp-16]
        mov     [rax+NA_B], rcx
        call    ps_type
        cmp     eax, TT_RBRACE
        jne     .wrong
        call    ps_adv
        jmp     .out
.wrong:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_case]
        call    ps_err
        mov     dword [rbp-60], 1         ; one mistake, one error
.skip_rest:
        call    ps_type
        cmp     eax, TT_EOF
        je      .out
        cmp     eax, TT_LBRACE
        jne     .not_open
        inc     dword [rbp-60]
.not_open:
        cmp     eax, TT_RBRACE
        jne     .step
        dec     dword [rbp-60]
.step:
        call    ps_adv
        cmp     dword [rbp-60], 0
        jne     .skip_rest
.out:
        mov     rax, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_stmt() -> rax = node or 0
; ---------------------------------------------------------------------------
parse_stmt_inner:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        call    ps_type
        lea     rdx, [rel t_inside_fn]
        cmp     eax, TT_PROCESS
        je      .not_here
        cmp     eax, TT_STRUCT
        je      .not_here
        cmp     eax, TT_ENUM
        je      .not_here
        lea     rdx, [rel t_no_if]
        cmp     eax, TT_ELSE
        je      .not_here
        lea     rdx, [rel t_no_switch]
        cmp     eax, TT_CASE
        je      .not_here
        cmp     eax, TT_DEFAULT
        jne     .may_be_here
.not_here:
        mov     ecx, E_SYNTAX
        call    ps_err
        xor     eax, eax
        leave
        ret
.may_be_here:
        cmp     eax, TT_LBRACE
        je      .block
        cmp     eax, TT_INT_T
        je      .var
        cmp     eax, TT_FLOAT_T
        je      .var
        cmp     eax, TT_BOOL_T
        je      .var
        cmp     eax, TT_STRING_T
        je      .var
        cmp     eax, TT_CHAR_T
        je      .var
        cmp     eax, TT_ANY_T
        je      .var
        cmp     eax, TT_IDENT
        jne     .not_ident_decl
        call    ps_starts_decl
        test    eax, eax
        jnz     .var
        mov     eax, TT_IDENT
        jmp     .not_ident_decl_expr
.not_ident_decl:
        cmp     eax, TT_CONST
        je      .const
        cmp     eax, TT_RETURN
        je      .ret
        cmp     eax, TT_IF
        je      .if
        cmp     eax, TT_WHILE
        je      .while
        cmp     eax, TT_FOR
        je      .for
        cmp     eax, TT_BREAK
        je      .break
        cmp     eax, TT_CONTINUE
        je      .continue
        cmp     eax, TT_DELETE
        je      .delete
        cmp     eax, TT_SWITCH
        je      .switch
        cmp     eax, TT_ASYNC
        je      .async_unimpl
        cmp     eax, TT_UNSAFE
        je      .unsafe_unimpl
        cmp     eax, TT_ASM
        je      .asm_unimpl
.not_ident_decl_expr:
        ; expression statement
        jmp     .expr
.block:
        call    parse_block
        leave
        ret
.var:
        call    parse_var_decl2
        leave
        ret
.const:
        call    ps_adv
        call    parse_var_decl2
        test    rax, rax
        jz      .const_bad               ; already reported and skipped
        or      dword [rax+NA_FLAGS], FL_CONST
        leave
        ret
.const_bad:
        xor     eax, eax
        leave
        ret
.delete:
        mov     ecx, N_DELETE
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv                    ; 'delete'
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        mov     rax, [rbp-8]
        leave
        ret
.ret:
        mov     ecx, N_RETURN
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv                    ; 'return'
        call    ps_type
        cmp     eax, TT_SEMI
        je      .ret_done
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
.ret_done:
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        mov     rax, [rbp-8]
        leave
        ret
.if:
        call    parse_if
        leave
        ret
.while:
        call    parse_while
        leave
        ret
.for:
        call    parse_for
        leave
        ret
.break:
        mov     ecx, N_BREAK
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        mov     rax, [rbp-8]
        leave
        ret
.continue:
        mov     ecx, N_CONTINUE
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        mov     rax, [rbp-8]
        leave
        ret
.switch:
        call    parse_switch
        leave
        ret
.async_unimpl:
        mov     ecx, E_UNIMPL
        lea     rdx, [rel t_unimpl_async]
        call    ps_err
        call    skip_decl
        mov     dword [ps_panic], 0
        xor     eax, eax
        leave
        ret
.unsafe_unimpl:
        mov     ecx, E_UNIMPL
        lea     rdx, [rel t_unimpl_unsafe]
        call    ps_err
        call    skip_decl
        mov     dword [ps_panic], 0
        xor     eax, eax
        leave
        ret
.asm_unimpl:
        mov     ecx, E_UNIMPL
        lea     rdx, [rel t_unimpl_unsafe]
        call    ps_err
        call    skip_decl
        mov     dword [ps_panic], 0
        xor     eax, eax
        leave
        ret
.expr:
        call    parse_expr
        mov     [rbp-16], rax
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        mov     ecx, N_EXPRSTMT
        call    ast_new
        mov     rcx, [rbp-16]
        mov     [rax+NA_A], rcx
        leave
        ret

; ---------------------------------------------------------------------------
; parse_var_decl2() -> rax (no leading keyword; may be const/global already)
; ---------------------------------------------------------------------------
parse_var_decl2:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        ; `let x = 1`, and behind `const` or `global` also `x = 1`: sema finds the type
        mov     dword [rbp-40], FL_LET
        mov     dword [rbp-16], TY_INT
        call    ps_at_let
        test    eax, eax
        jz      .no_let
        call    ps_adv
        jmp     .name
.no_let:
        call    ps_type
        cmp     eax, TT_IDENT
        jne     .typed
        mov     ecx, 1
        call    ps_type_n
        cmp     eax, TT_ASSIGN
        je      .name
.typed:
        mov     dword [rbp-40], 0
        call    parse_type_at
        mov     [rbp-16], eax
.name:
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .noname
        mov     [rbp-24], rax
        mov     ecx, N_VARDECL
        call    ast_new
        mov     [rbp-32], rax
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     edx, [rbp-16]
        mov     [rax+NA_TTYPE], edx
        mov     edx, [rbp-40]
        mov     [rax+NA_FLAGS], edx
        call    ps_adv
        call    ps_type
        cmp     eax, TT_ASSIGN
        je      .init
        cmp     dword [rbp-40], 0
        je      .noinit
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_assign]
        call    ps_err
        jmp     .noinit
.init:
        call    ps_adv
        call    parse_expr
        mov     rcx, [rbp-32]
        mov     [rcx+NA_C], rax
.noinit:
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        mov     rax, [rbp-32]
        mov     rbx, [rbp-8]
        leave
        ret
.noname:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        mov     rbx, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_if()
; ---------------------------------------------------------------------------
parse_if:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     ecx, N_IF
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv
        mov     ecx, TT_LPAREN
        lea     rdx, [rel t_expected_lparen]
        call    ps_expect
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        call    parse_stmt
        mov     rcx, [rbp-8]
        mov     [rcx+NA_B], rax
        call    ps_type
        cmp     eax, TT_ELSE
        jne     .noelse
        call    ps_adv
        call    parse_stmt
        mov     rcx, [rbp-8]
        mov     [rcx+NA_C], rax
.noelse:
        mov     rax, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_while()
; ---------------------------------------------------------------------------
parse_while:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     ecx, N_WHILE
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv
        mov     ecx, TT_LPAREN
        lea     rdx, [rel t_expected_lparen]
        call    ps_expect
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        call    parse_stmt
        mov     rcx, [rbp-8]
        mov     [rcx+NA_B], rax
        mov     rax, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_for()
; ---------------------------------------------------------------------------
parse_for:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     ecx, N_FOR
        call    ast_new
        mov     [rbp-8], rax
        call    ps_adv
        ; optional 'each' form
        call    ps_type
        cmp     eax, TT_EACH
        jne     .classic
        call    ps_adv
        mov     rcx, [rbp-8]
        call    parse_each
        leave
        ret
.classic:
        mov     ecx, TT_LPAREN
        lea     rdx, [rel t_expected_lparen]
        call    ps_expect
        ; init
        call    ps_type
        cmp     eax, TT_SEMI
        je      .noinit
        call    ps_starts_decl
        test    eax, eax
        jnz     .init_var
        ; expression init
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        jmp     .init_end
.init_var:
        call    parse_var_decl2
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        jmp     .after_init_semi
.noinit:
        call    ps_adv
        jmp     .cond
.init_end:
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        jmp     .cond
.after_init_semi:
.cond:
        call    ps_type
        cmp     eax, TT_SEMI
        je      .nocond
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_B], rax
.nocond:
        mov     ecx, TT_SEMI
        lea     rdx, [rel t_expected_semi]
        call    ps_expect
        ; step
        call    ps_type
        cmp     eax, TT_RPAREN
        je      .nostep
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_C], rax
.nostep:
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        call    parse_stmt
        mov     rcx, [rbp-8]
        mov     [rcx+NA_D], rax
        mov     rax, [rbp-8]
        leave
        ret

; ps_at_in(ecx = k) -> eax = 1 when the word `in` stands k tokens ahead; it is no keyword
ps_at_in:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        call    ps_type_n
        cmp     eax, TT_IDENT
        jne     .no
        mov     eax, [rbp-8]
        add     rax, [ps_i]
        imul    rax, TK_SIZE
        add     rax, [ps_tok]
        cmp     dword [rax+TK_LEN], 2
        jne     .no
        mov     rax, [rax+TK_PTR]
        cmp     word [rax], 'in'
        jne     .no
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; parse_each(rcx = N_FOR) -> rax: `for each (x in xs)`, also with a type, and with `, i`
; behind the name for the position. The variable goes into NA_A, the values into NA_B, the
; position into NA_C, the body into NA_D, until check_each makes an ordinary loop of it.
parse_each:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     ecx, TT_LPAREN
        lea     rdx, [rel t_expected_lparen]
        call    ps_expect
        mov     dword [rbp-16], TY_INT
        mov     dword [rbp-20], FL_EACH | FL_LET
        call    ps_type
        cmp     eax, TT_IDENT
        jne     .typed
        mov     ecx, 1
        call    ps_type_n
        cmp     eax, TT_COMMA
        je      .name
        mov     ecx, 1
        call    ps_at_in
        test    eax, eax
        jnz     .name
        call    ps_at_let
        test    eax, eax
        jz      .typed
        call    ps_adv
        jmp     .name
.typed:
        mov     dword [rbp-20], FL_EACH
        call    parse_type_at
        mov     [rbp-16], eax
.name:
        mov     ecx, [rbp-16]
        mov     edx, [rbp-20]
        call    .variable
        test    rax, rax
        jz      .out
        mov     rcx, [rbp-8]
        mov     [rcx+NA_A], rax
        call    ps_type
        cmp     eax, TT_COMMA
        jne     .in
        call    ps_adv
        mov     ecx, TY_INT
        mov     edx, FL_EACH
        call    .variable
        test    rax, rax
        jz      .out
        mov     rcx, [rbp-8]
        mov     [rcx+NA_C], rax
.in:
        xor     ecx, ecx
        call    ps_at_in
        test    eax, eax
        jz      .no_in
        call    ps_adv
        call    parse_expr
        mov     rcx, [rbp-8]
        mov     [rcx+NA_B], rax
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        call    parse_stmt
        mov     rcx, [rbp-8]
        mov     [rcx+NA_D], rax
        mov     rax, rcx
.out:
        leave
        ret
.no_in:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_in]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        leave
        ret
; .variable(ecx = type, edx = flags) -> rax = its declaration, 0: there is no name here
.variable:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-12], edx
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .no_name
        mov     [rbp-24], rax
        mov     ecx, N_VARDECL
        call    ast_new
        mov     [rbp-32], rax
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     edx, [rbp-8]
        mov     [rax+NA_TTYPE], edx
        mov     edx, [rbp-12]
        mov     [rax+NA_FLAGS], edx
        call    ps_adv
        mov     rax, [rbp-32]
        leave
        ret
.no_name:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; expression parsing
; ---------------------------------------------------------------------------
parse_expr_inner:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        xor     ecx, ecx                   ; start at the lowest precedence
        call    parse_bin
        mov     [rbp-8], rax
        call    ps_type
        mov     ecx, eax
        cmp     eax, TT_ASSIGN
        je      .assign
        cmp     eax, TT_PLUSEQ
        je      .assign
        cmp     eax, TT_MINUSEQ
        je      .assign
        cmp     eax, TT_STAREQ
        je      .assign
        cmp     eax, TT_SLASHEQ
        je      .assign
        cmp     eax, TT_AMPEQ
        je      .assign
        cmp     eax, TT_PIPEEQ
        je      .assign
        cmp     eax, TT_CARETEQ
        je      .assign
        cmp     eax, TT_SHLEQ
        je      .assign
        cmp     eax, TT_SHREQ
        je      .assign
        jmp     .done
.assign:
        mov     [rbp-16], eax
        ; validate target
        mov     rax, [rbp-8]
        mov     ecx, [rax+NA_KIND]
        cmp     ecx, N_IDENT
        je      .ok_target
        cmp     ecx, N_MEMBER
        je      .ok_target
        cmp     ecx, N_INDEX
        je      .ok_target
        cmp     ecx, N_DEREF
        je      .ok_target
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_assign_target]
        call    ps_err
        call    ps_sync
        ; never null: an enclosing assignment reads the node it gets
        mov     rax, [rbp-8]
        leave
        ret
.ok_target:
        call    ps_adv
        call    parse_expr
        mov     [rbp-24], rax
        mov     ecx, N_ASSIGN
        call    ast_new
        mov     ecx, [rbp-16]
        mov     [rax+NA_OP], ecx
        mov     rcx, [rbp-8]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbp-24]
        mov     [rax+NA_B], rcx
        mov     [rbp-32], rax
        mov     rcx, rax
        mov     rdx, [rbp-8]
        mov     r8, [rbp-24]
        call    ast_span_from
        mov     rax, [rbp-32]
        mov     [rbp-8], rax              ; the right side took every other `=`
.done:
        mov     rax, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_bin(ecx = level) -- table driven precedence climbing
; ---------------------------------------------------------------------------
%define BINLEVELS 10

parse_bin:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], ecx
        cmp     ecx, BINLEVELS
        jb      .recurse_ok
        call    parse_unary
        jmp     .out
.recurse_ok:
        mov     ecx, [rbp-32]
        inc     ecx
        call    parse_bin
        mov     [rbp-40], rax             ; left
.level_loop:
        mov     ecx, [rbp-32]
        lea     rax, [rel leveltab]
        mov     rax, [rax+rcx*8]
        mov     [rbp-48], rax             ; token list
        call    ps_type
        mov     [rbp-56], eax
        mov     rbx, [rbp-48]
.seek:
        mov     ecx, [rbx]
        test    ecx, ecx
        jz      .done
        cmp     ecx, [rbp-56]
        je      .match
        add     rbx, 4
        jmp     .seek
.match:
        mov     eax, [rbp-56]
        mov     [rbp-64], eax             ; op
        call    ps_adv
        mov     ecx, [rbp-32]
        inc     ecx
        call    parse_bin
        mov     r8, rax
        mov     ecx, [rbp-64]
        mov     rdx, [rbp-40]
        call    ast_bin
        mov     [rbp-40], rax
        jmp     .level_loop
.done:
        mov     rax, [rbp-40]
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_unary()
; ---------------------------------------------------------------------------
parse_unary_inner:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        call    ps_type
        cmp     eax, TT_BANG
        je      .un
        cmp     eax, TT_MINUS
        je      .un
        cmp     eax, TT_TILDE
        je      .un
        cmp     eax, TT_AMP
        je      .addr
        cmp     eax, TT_STAR
        je      .deref
        cmp     eax, TT_PLUSPLUS
        je      .incdec
        cmp     eax, TT_MINUSMINUS
        je      .incdec
        call    parse_postfix
        leave
        ret
.un:
        mov     [rbp-8], eax
        call    ps_adv
        cmp     dword [rbp-8], TT_MINUS
        jne     .un_go
        call    ps_cur
        test    rax, rax
        jz      .un_go
        cmp     dword [rax+TK_TYPE], TT_INTLIT
        jne     .un_go
        mov     rcx, 0x8000000000000000
        cmp     [rax+TK_VAL], rcx
        jne     .un_go
        mov     dword [ps_negok], 1       ; -9223372036854775808 is Int's minimum
.un_go:
        call    parse_unary_nested
        mov     [rbp-16], rax
        mov     ecx, N_UNOP
        call    ast_new
        mov     ecx, [rbp-8]
        mov     [rax+NA_OP], ecx
        mov     rcx, [rbp-16]
        mov     [rax+NA_A], rcx
        leave
        ret
; `&x` / `*p`: the node is positioned at the operator, not at what follows
.addr:
        mov     dword [rbp-8], N_ADDR
        jmp     .prefix
.deref:
        mov     dword [rbp-8], N_DEREF
.prefix:
        call    ps_cur
        mov     edx, [rax+TK_LINE]
        mov     [rbp-24], edx
        mov     edx, [rax+TK_COL]
        mov     [rbp-28], edx
        call    ps_adv
        call    parse_unary_nested
        mov     [rbp-16], rax
        mov     ecx, [rbp-8]
        call    ast_new
        mov     rcx, [rbp-16]
        mov     [rax+NA_A], rcx
        mov     edx, [rbp-24]
        mov     [rax+NA_LINE], edx
        mov     r8d, [rbp-28]
        mov     [rax+NA_COL], r8d
        mov     r9d, 1                     ; span: operator .. end of operand
        test    rcx, rcx
        jz      .prefix_span
        cmp     [rcx+NA_LINE], edx
        jne     .prefix_span
        mov     edx, [rcx+NA_COL]
        add     edx, [rcx+NA_SPAN]
        sub     edx, r8d
        cmp     edx, 1
        jl      .prefix_span
        mov     r9d, edx
.prefix_span:
        mov     [rax+NA_SPAN], r9d
        leave
        ret
.incdec:
        mov     [rbp-8], eax
        call    ps_adv
        call    parse_unary_nested
        mov     [rbp-16], rax
        mov     ecx, N_INCDEC
        call    ast_new
        mov     ecx, [rbp-8]
        mov     [rax+NA_OP], ecx
        mov     rcx, [rbp-16]
        mov     [rax+NA_A], rcx
        leave
        ret

; ---------------------------------------------------------------------------
; parse_postfix()
; ---------------------------------------------------------------------------
parse_postfix:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], r12
        mov     [rbp-16], r13
        call    parse_primary
        mov     [rbp-24], rax
.loop:
        call    ps_type
        cmp     eax, TT_LPAREN
        je      .call
        cmp     eax, TT_DOT
        je      .member
        cmp     eax, TT_LBRACKET
        je      .index
        cmp     eax, TT_PLUSPLUS
        je      .post_inc
        cmp     eax, TT_MINUSMINUS
        je      .post_inc
        jmp     .done
.member:
        call    ps_adv
        call    ps_cur
        cmp     dword [rax+TK_TYPE], TT_IDENT
        jne     .member_bad
        mov     [rbp-32], rax
        mov     ecx, N_MEMBER
        call    ast_new
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     rcx, [rbp-32]
        mov     [rax+NA_B], rcx
        mov     [rbp-24], rax
        call    ps_adv
        jmp     .loop
.member_bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_ident]
        call    ps_err
        call    ps_sync
        jmp     .done
.index:
        call    ps_adv                       ; '['
        call    parse_expr
        mov     [rbp-32], rax                ; index expression
        mov     ecx, N_INDEX
        call    ast_new                      ; positioned at ']'
        mov     [rbp-56], rax
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     rdx, [rbp-32]
        mov     [rax+NA_B], rdx
        mov     rcx, rax                     ; span: base .. ']'
        mov     rdx, [rbp-24]
        mov     r8, rax
        call    ast_span_from
        mov     rax, [rbp-56]
        mov     [rbp-24], rax
        mov     ecx, TT_RBRACKET
        lea     rdx, [rel t_expected_rbracket]
        call    ps_expect
        jmp     .loop
.call:
        call    ps_adv
        xor     r12, r12
        xor     r13, r13
.arg_loop:
        call    ps_type
        cmp     eax, TT_RPAREN
        je      .args_done
        call    parse_expr
        lea     rcx, [rbp-40]
        mov     [rbp-40], r12
        lea     rdx, [rbp-48]
        mov     [rbp-48], r13
        mov     r8, rax
        lea     rcx, [rbp-40]
        lea     rdx, [rbp-48]
        call    append_node
        mov     r12, [rbp-40]
        mov     r13, [rbp-48]
        call    ps_type
        cmp     eax, TT_COMMA
        jne     .args_done
        call    ps_adv
        jmp     .arg_loop
.args_done:
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        mov     ecx, N_CALL
        call    ast_new
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     [rax+NA_B], r12
        mov     [rbp-24], rax
        ; report the call where it starts, not at the token after ')'
.callee_start:
        cmp     dword [rcx+NA_KIND], N_MEMBER
        jne     .take_pos
        mov     rcx, [rcx+NA_A]
        jmp     .callee_start
.take_pos:
        mov     edx, [rcx+NA_LINE]
        mov     [rax+NA_LINE], edx
        mov     edx, [rcx+NA_COL]
        mov     [rax+NA_COL], edx
        mov     edx, [rcx+NA_SPAN]
        mov     [rax+NA_SPAN], edx
        jmp     .loop
.post_inc:
        mov     [rbp-32], eax
        call    ps_adv
        mov     ecx, N_INCDEC
        call    ast_new
        mov     ecx, [rbp-32]
        mov     [rax+NA_OP], ecx
        mov     rcx, [rbp-24]
        mov     [rax+NA_A], rcx
        mov     dword [rax+NA_FLAGS], FL_POSTFIX
        mov     [rbp-24], rax
        jmp     .loop
.done:
        mov     rax, [rbp-24]
        mov     r12, [rbp-8]
        mov     r13, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; ps_text() -> rax = N_STRLIT of the current token, a text or a piece of one
; ---------------------------------------------------------------------------
ps_text:
        push    rbx
        sub     rsp, 32
        call    ps_cur
        mov     rbx, rax
        mov     ecx, N_STRLIT
        call    ast_new
        mov     rdx, [rbx+TK_PTR]
        mov     [rax+NA_A], rdx
        mov     edx, [rbx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     dword [rax+NA_TTYPE], TY_STRING
        add     rsp, 32
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; ps_template() -> rax = the text with values in it at TT_TOPEN as a chain of `+`:
;   `"a ${x} b"` is "a " + x + " b"
; ---------------------------------------------------------------------------
ps_template:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        call    ps_cur
        mov     [rbp-8], rax
        ; the piece that closes it; the lexer saw to that
        mov     rcx, [ps_i]
        mov     edx, 1
.seek:
        inc     rcx
        cmp     rcx, [ps_ntok]
        jae     .sought
        imul    rax, rcx, TK_SIZE
        add     rax, [ps_tok]
        mov     eax, [rax+TK_TYPE]
        cmp     eax, TT_TOPEN
        jne     .seek_close
        inc     edx
.seek_close:
        cmp     eax, TT_TCLOSE
        jne     .seek
        dec     edx
        jnz     .seek
.sought:
        mov     [rbp-32], rcx
        call    ps_text
        mov     [rbp-16], rax
.value:
        call    ps_adv
        call    parse_expr
        mov     rdx, [rbp-16]
        mov     r8, rax
        mov     ecx, TT_PLUS
        call    ast_bin
        mov     dword [rax+NA_D], 1       ; sema: the right side stands in `${}`
        mov     [rbp-16], rax
        call    ps_cur
        mov     [rbp-24], rax
        mov     ecx, [rax+TK_TYPE]
        cmp     ecx, TT_TMID
        je      .piece
        cmp     ecx, TT_TCLOSE
        je      .piece
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_rbrace]
        call    ps_err
        ; one error is enough: go on behind the text
        mov     rcx, [rbp-32]
        cmp     rcx, [ps_ntok]
        jae     .out
        cmp     [ps_i], rcx
        ja      .out
        inc     rcx
        mov     [ps_i], rcx
        jmp     .out
.piece:
        cmp     dword [rax+TK_LEN], 0
        je      .joined
        call    ps_text
        mov     rdx, [rbp-16]
        mov     r8, rax
        mov     ecx, TT_PLUS
        call    ast_bin
        mov     [rbp-16], rax
.joined:
        mov     rax, [rbp-24]
        cmp     dword [rax+TK_TYPE], TT_TMID
        je      .value
        ; an error about the whole text underlines all of it
        mov     ecx, [rax+TK_COL]
        add     ecx, [rax+TK_SLEN]
        mov     rax, [rbp-8]
        sub     ecx, [rax+TK_COL]
        mov     rax, [rbp-16]
        mov     [rax+NA_SPAN], ecx
        call    ps_adv
.out:
        mov     rax, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; parse_primary()
; ---------------------------------------------------------------------------
parse_primary:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        call    ps_cur
        mov     [rbp-8], rax
        mov     eax, [rax+TK_TYPE]
        cmp     eax, TT_INTLIT
        je      .intlit
        cmp     eax, TT_FLOATLIT
        je      .floatlit
        cmp     eax, TT_STRLIT
        je      .strlit
        cmp     eax, TT_TOPEN
        je      .template
        cmp     eax, TT_CHARLIT
        je      .charlit
        cmp     eax, TT_TRUE
        je      .true
        cmp     eax, TT_FALSE
        je      .false
        cmp     eax, TT_IDENT
        je      .ident
        cmp     eax, TT_LPAREN
        je      .paren
        cmp     eax, TT_NULL
        je      .null
        cmp     eax, TT_NEW
        je      .new
        cmp     eax, TT_LBRACKET
        je      .array
        jmp     .bad
; `[a, b, c]`, a comma behind the last value is fine
.array:
        mov     ecx, N_ARRAY
        call    ast_new
        mov     [rbp-16], rax
        mov     qword [rbp-24], 0         ; head
        mov     qword [rbp-32], 0         ; tail
.array_value:
        call    ps_adv
        call    parse_expr
        mov     r8, rax
        lea     rcx, [rbp-24]
        lea     rdx, [rbp-32]
        call    append_node
        call    ps_type
        cmp     eax, TT_COMMA
        jne     .array_end
        mov     ecx, 1
        call    ps_type_n
        cmp     eax, TT_RBRACKET
        jne     .array_value
        call    ps_adv
.array_end:
        mov     ecx, TT_RBRACKET
        lea     rdx, [rel t_expected_rbracket]
        call    ps_expect
        mov     rcx, [rbp-16]
        mov     rax, [rbp-24]
        mov     [rcx+NA_B], rax
        jmp     .ret
; `new T`: NA_C = T, NA_TTYPE = Ptr[T]. T takes no `[N]` suffix.
.new:
        mov     ecx, N_NEW
        call    ast_new
        mov     [rbp-16], rax
        call    ps_adv                    ; 'new'
        call    ps_cur
        mov     [rbp-24], rax             ; first token of T
        call    parse_base_type
        cmp     eax, -1
        je      .new_bad
        mov     rcx, [rbp-16]
        mov     [rcx+NA_C], rax
        cmp     eax, TY_ERROR
        je      .new_error
        mov     ecx, eax
        call    ty_ptr
        mov     rcx, [rbp-16]
        mov     [rcx+NA_TTYPE], eax
        mov     edx, eax
        mov     rcx, [rbp-24]
        call    ps_type_limits
        jmp     .new_span
.new_error:
        mov     dword [rcx+NA_TTYPE], TY_ERROR
.new_span:
        ; the node covers `new` .. the last token of T
        mov     rax, [ps_i]
        dec     rax
        imul    rax, TK_SIZE
        add     rax, [ps_tok]
        mov     rcx, [rbp-16]
        mov     edx, [rax+TK_LINE]
        cmp     edx, [rcx+NA_LINE]
        jne     .new_suffix
        mov     edx, [rax+TK_COL]
        add     edx, [rax+TK_SLEN]
        sub     edx, [rcx+NA_COL]
        mov     [rcx+NA_SPAN], edx
.new_suffix:
        call    ps_type
        cmp     eax, TT_LBRACKET
        jne     .ret
        mov     ecx, E_ALLOC
        lea     rdx, [rel t_heap_array]
        call    ps_err
        ; skip the brackets so that one mistake is one diagnostic
        mov     dword [rbp-32], 0
.new_skip:
        call    ps_type
        cmp     eax, TT_EOF
        je      .ret
        cmp     eax, TT_SEMI
        je      .ret
        cmp     eax, TT_LBRACKET
        jne     .new_not_open
        inc     dword [rbp-32]
.new_not_open:
        cmp     eax, TT_RBRACKET
        jne     .new_step
        dec     dword [rbp-32]
.new_step:
        call    ps_adv
        cmp     dword [rbp-32], 0
        jne     .new_skip
        jmp     .new_suffix
.new_bad:
        mov     rcx, [rbp-16]
        mov     dword [rcx+NA_TTYPE], TY_ERROR
        mov     qword [rcx+NA_C], TY_ERROR
        jmp     .ret
.null:
        mov     ecx, N_NULL
        call    ast_new
        mov     [rbp-16], rax
        mov     dword [rax+NA_TTYPE], TY_NULL
        call    ps_adv
        jmp     .ret
.intlit:
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+TK_VAL]
        test    rdx, rdx
        jns     .lit_ok                   ; below 2^63
        mov     rax, 0x8000000000000000
        cmp     rdx, rax
        jne     .lit_bad
        cmp     dword [ps_negok], 0
        jne     .lit_ok
.lit_bad:
        mov     ecx, E_LIMIT
        lea     rdx, [rel t_lit_range]
        call    ps_err
.lit_ok:
        mov     dword [ps_negok], 0
        mov     ecx, N_INTLIT
        call    ast_new
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+TK_VAL]
        mov     [rax+NA_A], rdx
        mov     dword [rax+NA_TTYPE], TY_INT
        call    ps_adv
        jmp     .ret
.floatlit:
        mov     ecx, N_FLOATLIT
        call    ast_new
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+TK_FVAL]
        mov     [rax+NA_A], rdx
        mov     dword [rax+NA_TTYPE], TY_FLOAT
        call    ps_adv
        jmp     .ret
.template:
        call    ps_template
        mov     [rbp-16], rax
        jmp     .ret
.strlit:
        call    ps_text
        mov     [rbp-16], rax
        call    ps_adv
        jmp     .ret
.charlit:
        mov     ecx, N_CHARLIT
        call    ast_new
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        mov     rdx, [rcx+TK_VAL]
        mov     [rax+NA_A], rdx
        mov     dword [rax+NA_TTYPE], TY_CHAR
        call    ps_adv
        jmp     .ret
.true:
        mov     ecx, N_BOOLLIT
        call    ast_new
        mov     [rbp-16], rax
        mov     qword [rax+NA_A], 1
        mov     dword [rax+NA_TTYPE], TY_BOOL
        call    ps_adv
        jmp     .ret
.false:
        mov     ecx, N_BOOLLIT
        call    ast_new
        mov     [rbp-16], rax
        mov     qword [rax+NA_A], 0
        mov     dword [rax+NA_TTYPE], TY_BOOL
        call    ps_adv
        jmp     .ret
.ident:
        call    gn_primary                ; `max[Int](...)`
        mov     [rbp-16], rax
        test    rax, rax
        jnz     .ret
        mov     ecx, N_IDENT
        call    ast_new
        mov     [rbp-16], rax
        mov     rcx, [rbp-8]
        mov     [rax+NA_A], rcx
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        cmp     dword [ps_method], 0
        je      .ident_read
        call    ps_is_self
        test    eax, eax
        jz      .ident_read
        ; in a method `self` is the struct; what is passed is its address
        mov     ecx, N_DEREF
        call    ast_new
        mov     rcx, [rbp-16]
        mov     [rax+NA_A], rcx
        mov     [rbp-16], rax
.ident_read:
        call    ps_adv
        jmp     .ret
.paren:
        call    ps_adv
        call    parse_expr
        mov     [rbp-16], rax
        mov     ecx, TT_RPAREN
        lea     rdx, [rel t_expected_rparen]
        call    ps_expect
        jmp     .ret
.bad:
        mov     ecx, E_SYNTAX
        lea     rdx, [rel t_expected_expr]
        call    ps_err
        mov     ecx, N_EMPTY
        call    ast_new
        mov     [rbp-16], rax
.ret:
        mov     rax, [rbp-16]
        leave
        ret

section .rdata
align 8
leveltab:
        dq lv0, lv1, lv2, lv3, lv4, lv5, lv6, lv7, lv8, lv9
lv0:    dd TT_OROR, 0
lv1:    dd TT_ANDAND, 0
lv2:    dd TT_PIPE, 0
lv3:    dd TT_CARET, 0
lv4:    dd TT_AMP, 0
lv5:    dd TT_EQ, TT_NE, TT_SEQ, TT_SNE, 0
lv6:    dd TT_GT, TT_LT, TT_GE, TT_LE, 0
lv7:    dd TT_SHL, TT_SHR, 0
lv8:    dd TT_PLUS, TT_MINUS, 0
lv9:    dd TT_STAR, TT_SLASH, TT_PERCENT, 0

