; ============================================================================
;  compiler/diagnostics.asm -- error/warning rendering
;
;  Output shape (Rust-inspired):
;
;    error[E0101]: type mismatch
;      --> main.ast:3:13
;       |
;     3 | Int age = "Astra";
;       |             ^^^^^ expected Int, found String
;
;  Callers may preload dg_tail_ptr/len with a short detail string.
; ============================================================================

default rel
bits 64
%include "astra.inc"

extern ExitProcess
extern mod_show
extern mod_shown
extern mod_plain

extern GetStdHandle
extern WriteFile

global dg_count
global dg_warncount
global dg_filename
global dg_tail_ptr
global dg_tail_len
global dg_last_line
global diag_error
global dg_ctx
global dg_inst
global dg_base
global diag_error_at
global diag_error_tok
global diag_warn_tok
global diag_note
global diag_summary
global diag_reset
global diag_show
global diag_lookup
global diag_set_tail
global diag_write
global dg_ice_node
global dg_too_deep
global dg_limit_at

section .data
align 8
dg_count:       dq 0
dg_warncount:   dq 0
dg_filename:    dq 0
dg_tail_ptr:    dq 0
dg_tail_len:    dq 0
dg_last_line:   dd 0
dg_sev:         dd 1
dg_stdout:      dq 0

section .rdata
msg_error:      db "error[", 0
msg_warning:    db "warning[", 0
msg_close:      db "]: ", 0
msg_arrow:      db "  --> ", 0
msg_gutter:     db "   |", 0
msg_sep:        db " | ", 0
msg_note:       db "note: ", 0
msg_compile1:   db "error: could not compile '", 0
msg_compile2:   db "' due to ", 0
msg_prev1:      db " previous error", 0
msg_prev_many:  db "s", 0
msg_ok:         db "compiled successfully", 10, 0
msg_ice:        db "astra: internal compiler error: unknown diagnostic code ", 0
msg_ice_node:   db "astra: internal compiler error: unhandled node kind ", 0
msg_too_deep:  db "error[E0203]: compiler limit exceeded: expression or call nesting is too deep", 0
t_limit_temps: db "expression needs more than 444 temporary values at once (limit: about 444 pending operands, e.g. deeply nested calls, indexes and parenthesised operands)", 0
T_LIMIT_TEMPS_LEN equ $ - t_limit_temps - 1
msg_warn_sum:   db "warning: ", 0
msg_warn_many:  db " warnings emitted", 10, 0
msg_warn_one:   db " warning emitted", 10, 0
msg_semi:       db ": ", 0

; entry: code(i32), sev(i32), code_str(ptr), title(ptr)   -- 24 bytes
align 8
codetab:
        dd E_CHAR,      1
        dq cs_char,     ct_char
        dd E_STR,       1
        dq cs_str,      ct_str
        dd E_COMMENT,   1
        dq cs_comment,  ct_comment
        dd E_SYNTAX,    1
        dq cs_syntax,   ct_syntax
        dd E_TYPE,      1
        dq cs_type,     ct_type
        dd E_UNDEF_VAR, 1
        dq cs_undef_var, ct_undef_var
        dd E_UNDEF_FN,  1
        dq cs_undef_fn, ct_undef_fn
        dd E_CONST,     1
        dq cs_const,    ct_const
        dd E_REDECL,    1
        dq cs_redecl,   ct_redecl
        dd E_NOMAIN,    1
        dq cs_nomain,   ct_nomain
        dd E_COND_TYPE, 1
        dq cs_cond,     ct_cond
        dd E_RETTYPE,   1
        dq cs_ret,      ct_ret
        dd E_ARGS,      1
        dq cs_args,     ct_args
        dd E_TOOMANY,   1
        dq cs_toomany,  ct_toomany
        dd E_UNIMPL,    1
        dq cs_unimpl,   ct_unimpl
        dd E_BREAK,     1
        dq cs_break,    ct_break
        dd E_TYPE_NAME, 1
        dq cs_type_name, ct_type_name
        dd E_NOFIELD,   1
        dq cs_nofield,  ct_nofield
        dd E_NOTAGG,    1
        dq cs_notagg,   ct_notagg
        dd E_INDEX,     1
        dq cs_index,    ct_index
        dd E_PTRTYPE,   1
        dq cs_ptrtype,  ct_ptrtype
        dd E_NODEREF,   1
        dq cs_noderef,  ct_noderef
        dd E_REDEF_STRUCT, 1
        dq cs_redef_st, ct_redef_st
        dd E_RECURSIVE, 1
        dq cs_recursive, ct_recursive
        dd E_AGGOP,     1
        dq cs_aggop,    ct_aggop
        dd E_ADDR,      1
        dq cs_addr,     ct_addr
        dd E_ALLOC,     1
        dq cs_alloc,    ct_alloc
        dd E_NULL,      1
        dq cs_null,     ct_null
        dd E_PTROP,     1
        dq cs_ptrop,    ct_ptrop
        dd E_DELETE,    1
        dq cs_delete,   ct_delete
        dd E_SHIFT,     1
        dq cs_shift,    ct_shift
        dd E_ESCAPE,    1
        dq cs_escape,   ct_escape
        dd E_MODULE,    1
        dq cs_module,   ct_module
        dd E_PRIVATE,   1
        dq cs_private,  ct_private
        dd E_CYCLE,     1
        dq cs_cycle,    ct_cycle
        dd E_AMBIG,     1
        dq cs_ambig,    ct_ambig
        dd E_SWITCH,    1
        dq cs_switch,   ct_switch
        dd E_GENERIC,   1
        dq cs_generic,  ct_generic
        dd E_AGGVAL,    1
        dq cs_aggval,   ct_aggval
        dd E_FRAME,     1
        dq cs_frame,    ct_frame
        dd E_LIMIT,     1
        dq cs_limit,    ct_limit
        dd E_UNUSED,    2
        dq cs_unused,   ct_unused
        dd W_NORETURN,  2
        dq cs_noreturn, ct_noreturn
%define CODE_COUNT 43

cs_char:      db "E0001", 0
cs_str:       db "E0002", 0
cs_comment:   db "E0003", 0
cs_syntax:    db "E0100", 0
cs_type:      db "E0101", 0
cs_undef_var: db "E0102", 0
cs_undef_fn:  db "E0103", 0
cs_const:     db "E0104", 0
cs_redecl:    db "E0105", 0
cs_nomain:    db "E0106", 0
cs_cond:      db "E0107", 0
cs_ret:       db "E0108", 0
cs_args:      db "E0109", 0
cs_toomany:   db "E0200", 0
cs_unimpl:    db "E0300", 0
cs_break:     db "E0110", 0
cs_type_name: db "E0111", 0
cs_nofield:   db "E0112", 0
cs_notagg:    db "E0113", 0
cs_index:     db "E0114", 0
cs_ptrtype:   db "E0115", 0
cs_noderef:   db "E0116", 0
cs_redef_st:  db "E0117", 0
cs_recursive: db "E0118", 0
cs_frame:     db "E0201", 0
cs_aggop:     db "E0119", 0
cs_addr:      db "E0120", 0
cs_alloc:     db "E0121", 0
cs_null:      db "E0122", 0
cs_shift:     db "E0125", 0
cs_escape:    db "E0126", 0
cs_ptrop:     db "E0123", 0
cs_delete:    db "E0124", 0
cs_module:    db "E0127", 0
cs_private:   db "E0128", 0
cs_cycle:     db "E0129", 0
cs_ambig:     db "E0130", 0
cs_switch:    db "E0131", 0
cs_generic:   db "E0132", 0
cs_aggval:    db "E0202", 0
cs_limit:     db "E0203", 0
cs_unused:    db "W0001", 0
cs_noreturn:  db "W0002", 0

ct_char:      db "unexpected character", 0
ct_module:    db "cannot load module", 0
ct_private:   db "private declaration", 0
ct_cycle:     db "circular import", 0
ct_ambig:     db "ambiguous name", 0
ct_switch:    db "switch and its cases do not fit", 0
ct_generic:   db "generic and its types do not fit", 0
ct_str:       db "unterminated literal", 0
ct_comment:   db "unterminated block comment", 0
ct_syntax:    db "syntax error", 0
ct_type:      db "type mismatch", 0
ct_undef_var: db "undefined variable", 0
ct_undef_fn:  db "undefined function", 0
ct_const:     db "assignment to a constant", 0
ct_redecl:    db "duplicate declaration", 0
ct_nomain:    db "missing entry point", 0
ct_cond:      db "type error in condition", 0
ct_ret:       db "return type mismatch", 0
ct_args:      db "wrong number of arguments", 0
ct_toomany:   db "unsupported: too many parameters", 0
ct_unimpl:    db "not implemented in this build", 0
ct_break:     db "break/continue outside of a loop", 0
ct_type_name: db "unknown type name", 0
ct_nofield:   db "no such field or value", 0
ct_notagg:    db "wrong kind of value for field or index access", 0
ct_index:     db "invalid index expression", 0
ct_ptrtype:   db "pointer type mismatch", 0
ct_noderef:   db "dereference of a non-pointer", 0
ct_redef_st:  db "duplicate struct or field name", 0
ct_recursive: db "recursive struct type", 0
ct_frame:     db "too many local bytes in one function", 0
ct_aggop:     db "operation not defined for this type", 0
ct_addr:      db "invalid address-of", 0
ct_alloc:     db "invalid allocation or pointee type", 0
ct_null:      db "invalid use of null", 0
ct_shift:     db "shift count out of range", 0
ct_escape:    db "invalid escape sequence", 0
ct_ptrop:     db "unsupported pointer operation", 0
ct_delete:    db "delete needs a pointer", 0
ct_aggval:    db "unsupported: struct used by value", 0
ct_limit:     db "compiler limit exceeded", 0
ct_unused:    db "unused variable", 0
ct_noreturn:  db "missing return", 0

msg_in:       db " (in )"

%define MAX_SAID   2048
%define MAX_LABEL  8192
section .bss
align 8
dg_inst:    resd 1                 ; an instance of a generic is being checked
dg_base:    resd 1                 ; or a generic itself
dg_name:    resq 1
dg_nlen:    resq 1
dg_nsaid:   resd 1
dg_places:  resd 2 * MAX_SAID      ; line; column * 2 + 1 for an error
dg_label:   resb MAX_LABEL

section .text

; ---------------------------------------------------------------------------
; strlen(rcx) -> rax
; ---------------------------------------------------------------------------
strlen_:
        xor     eax, eax
.l:
        cmp     byte [rcx+rax], 0
        je      .d
        inc     rax
        jmp     .l
.d:
        ret

; ---------------------------------------------------------------------------
; out(rcx = ptr, rdx = len)
; ---------------------------------------------------------------------------
out:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        test    rdx, rdx
        jz      .done
        cmp     qword [dg_stdout], 0
        jne     .have
        mov     rcx, -11
        call    GetStdHandle
        mov     [dg_stdout], rax
.have:
        mov     rcx, [dg_stdout]
        mov     rdx, [rbp-8]
        mov     r8, [rbp-16]
        lea     r9, [rbp-24]
        mov     qword [rsp+32], 0
        call    WriteFile
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; out_cstr(rcx = NUL-terminated)
; ---------------------------------------------------------------------------
out_cstr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    strlen_
        mov     rdx, rax
        mov     rcx, [rbp-8]
        call    out
        leave
        ret

; ---------------------------------------------------------------------------
; sb_cstrn(rcx = NUL-terminated) -- put a C string into sb
; ---------------------------------------------------------------------------
sb_cstrn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    strlen_
        mov     rdx, rax
        mov     rcx, [rbp-8]
        call    sb_puts
        leave
        ret

; ---------------------------------------------------------------------------
; diag_write(rcx = ptr, rdx = len) -- public raw writer for the CLI
; ---------------------------------------------------------------------------
diag_write:
        jmp     out

; ---------------------------------------------------------------------------
; diag_reset()
; ---------------------------------------------------------------------------
diag_reset:
        mov     qword [dg_count], 0
        mov     qword [dg_warncount], 0
        mov     qword [dg_tail_ptr], 0
        mov     qword [dg_tail_len], 0
        ret

; ---------------------------------------------------------------------------
; diag_set_tail(rcx = ptr, rdx = len)
; ---------------------------------------------------------------------------
diag_set_tail:
        mov     [dg_tail_ptr], rcx
        mov     [dg_tail_len], rdx
        ret

; ---------------------------------------------------------------------------
; diag_lookup(ecx = code) -> rax = entry or 0
; ---------------------------------------------------------------------------
diag_lookup:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     [rbp-32], ecx
        lea     rbx, [rel codetab]
        mov     r12d, CODE_COUNT
.l:
        mov     eax, [rbx]
        cmp     eax, [rbp-32]
        je      .hit
        add     rbx, 24
        dec     r12d
        jnz     .l
        xor     eax, eax
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret
.hit:
        mov     rax, rbx
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; find_line(ecx = 1-based line) -> rax = start, rdx = length
; ---------------------------------------------------------------------------
find_line:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     r8d, ecx
        mov     rcx, [lx_src]
        mov     r9, [lx_len]
        add     r9, rcx
        mov     rax, rcx
        mov     edx, 1
.next:
        cmp     edx, r8d
        jae     .found
        cmp     rax, r9
        jae     .found
.scan:
        cmp     rax, r9
        jae     .found
        cmp     byte [rax], 10
        je      .advance
        cmp     byte [rax], 13            ; a lone CR ends a line, as in lex_skip
        jne     .keep
        cmp     byte [rax+1], 10          ; the source is NUL padded
        jne     .advance
.keep:
        inc     rax
        jmp     .scan
.advance:
        inc     rax
        inc     edx
        jmp     .next
.found:
        mov     rsi, rax
.len:
        cmp     rsi, r9
        jae     .len_done
        cmp     byte [rsi], 10
        je      .len_done
        cmp     byte [rsi], 13
        je      .len_done
        inc     rsi
        jmp     .len
.len_done:
        mov     rdx, rsi
        sub     rdx, rax
        leave
        ret

; ---------------------------------------------------------------------------
; diag_header(ecx = code) -- writes "error[E0101]: type mismatch\n" into sb
; ---------------------------------------------------------------------------
diag_header:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        call    diag_lookup
        test    rax, rax
        jz      .none
        mov     [rbp-16], rax
        cmp     dword [dg_sev], 2
        jne     .err
        lea     rcx, [rel msg_warning]
        call    sb_cstrn
        jmp     .code
.err:
        lea     rcx, [rel msg_error]
        call    sb_cstrn
.code:
        mov     rax, [rbp-16]
        mov     rcx, [rax+8]
        call    sb_cstrn
        lea     rcx, [rel msg_close]
        call    sb_cstrn
        mov     rax, [rbp-16]
        mov     rcx, [rax+16]
        call    sb_cstrn
        mov     ecx, 10
        call    sb_putc
        mov     eax, 1
        leave
        ret
.none:
        ; Unknown diagnostic code: this is a compiler bug, not a user error.
        ; Never fall through silently -- an uncounted error lets codegen run on
        ; a rejected AST.
        mov     ecx, [rbp-8]
        call    dg_ice

; ---------------------------------------------------------------------------
; dg_ice(ecx = unknown code) -- fatal internal compiler error, exit 3
; ---------------------------------------------------------------------------
dg_ice:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        call    sb_reset
        lea     rcx, [rel msg_ice]
        call    sb_cstr
        mov     ecx, [rbp-8]
        call    sb_i64
        mov     ecx, 10
        call    sb_putc
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    diag_write
        mov     ecx, 3
        call    ExitProcess

; ---------------------------------------------------------------------------
; dg_ice_node(ecx = node kind, 0 for a missing node) -- a pass met a node it
;   has no case for. Carrying on would compile it to nothing, so stop: exit 3.
; ---------------------------------------------------------------------------
dg_ice_node:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        call    sb_reset
        lea     rcx, [rel msg_ice_node]
        call    sb_cstr
        mov     ecx, [rbp-8]
        call    sb_i64
        mov     ecx, 10
        call    sb_putc
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    diag_write
        mov     ecx, 3
        call    ExitProcess

; ---------------------------------------------------------------------------
; dg_too_deep() -- codegen ran out of expression temporaries: exit 1, no output
; ---------------------------------------------------------------------------
dg_too_deep:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        call    sb_reset
        lea     rcx, [rel msg_too_deep]
        call    sb_cstr
        mov     ecx, 10
        call    sb_putc
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    diag_write
        mov     ecx, 1
        call    ExitProcess

; ---------------------------------------------------------------------------
; dg_limit_at(rcx = node) -- codegen ran out of temporaries: spanned E0203 on the
; node, summary, exit 1 (an unspanned fallback when there is no node)
; ---------------------------------------------------------------------------
dg_limit_at:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        test    rcx, rcx
        jz      dg_too_deep
        mov     [rbp-8], rcx
        lea     rcx, [rel t_limit_temps]
        mov     edx, T_LIMIT_TEMPS_LEN
        call    diag_set_tail
        mov     rax, [rbp-8]
        mov     edx, [rax+NA_LINE]
        mov     r8d, [rax+NA_COL]
        mov     r9d, [rax+NA_SPAN]
        test    r9d, r9d
        jnz     .sp
        mov     r9d, 1
.sp:
        mov     ecx, E_LIMIT
        call    diag_error
        call    diag_summary
        mov     ecx, 1
        call    ExitProcess

; ---------------------------------------------------------------------------
; diag_emit_block(ecx = line, edx = col, r8d = span)
; Appends location + source excerpt + caret + tail to sb, then flushes.
; col and span arrive in bytes; what is printed counts UTF-8 characters, and a
; tab before the caret is repeated in the caret line so that both line up.
; ---------------------------------------------------------------------------
diag_emit_block:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-16], rdx
        mov     [rbp-24], r8
        ; the line says which module it is in: show that one's source
        mov     eax, ecx
        and     eax, (1 << MOD_SHIFT) - 1
        mov     [rbp-8], rax
        mov     rax, [lx_src]
        mov     [rbp-72], rax
        mov     rax, [lx_len]
        mov     [rbp-80], rax
        mov     rax, [dg_filename]
        mov     [rbp-88], rax
        shr     ecx, MOD_SHIFT
        call    mod_show

        mov     ecx, [rbp-8]
        call    find_line
        mov     [rbp-32], rax
        mov     [rbp-40], rdx

        ; [rbp-56] = continuation bytes before the column
        mov     qword [rbp-56], 0
        mov     r8, [rbp-32]
        mov     r9, [rbp-40]
        xor     ecx, ecx
        mov     rdx, [rbp-16]
        dec     rdx
.cont:
        cmp     rcx, rdx
        jge     .cont_done
        cmp     rcx, r9
        jae     .cont_done
        call    utf8_tail
        add     [rbp-56], rax
        inc     rcx
        jmp     .cont
.cont_done:
        ; [rbp-48] = caret width: the characters that start inside the span
        mov     rcx, rdx                  ; col - 1
        test    rcx, rcx
        jns     .from
        xor     ecx, ecx
.from:
        mov     rdx, rcx
        add     rdx, [rbp-24]             ; end of the span
        xor     r10d, r10d
.width:
        cmp     rcx, rdx
        jge     .width_done
        cmp     r10, 200
        jae     .width_done
        call    utf8_tail
        xor     rax, 1
        add     r10, rax
        inc     rcx
        jmp     .width
.width_done:
        test    r10, r10
        jnz     .width_ok
        mov     r10, 1
.width_ok:
        mov     [rbp-48], r10

        lea     rcx, [rel msg_arrow]
        call    sb_cstrn
        mov     rcx, [dg_filename]
        test    rcx, rcx
        jz      .noname
        call    sb_cstrn
.noname:
        mov     ecx, ':'
        call    sb_putc
        mov     rcx, [rbp-8]
        call    sb_i64
        mov     ecx, ':'
        call    sb_putc
        mov     rcx, [rbp-16]
        sub     rcx, [rbp-56]
        call    sb_i64
        mov     ecx, 10
        call    sb_putc
        lea     rcx, [rel msg_gutter]
        call    sb_cstrn
        mov     ecx, 10
        call    sb_putc

        mov     ecx, ' '
        call    sb_putc
        mov     rcx, [rbp-8]
        call    sb_i64
        lea     rcx, [rel msg_sep]
        call    sb_cstrn
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        cmp     rdx, 400
        jbe     .lok
        mov     rdx, 400
.lok:
        call    sb_puts
        mov     ecx, 10
        call    sb_putc

        lea     rcx, [rel msg_gutter]
        call    sb_cstrn
        mov     ecx, ' '
        call    sb_putc
        mov     qword [rbp-64], 0         ; byte index on the source line
.pad:
        mov     rcx, [rbp-64]
        mov     rax, [rbp-16]
        dec     rax
        cmp     rcx, rax
        jge     .padded
        mov     r8, [rbp-32]
        mov     r9, [rbp-40]
        call    utf8_tail
        test    eax, eax
        jnz     .pad_next
        mov     edx, ' '
        cmp     rcx, r9
        jae     .pad_put
        cmp     byte [r8+rcx], 9
        jne     .pad_put
        mov     edx, 9
.pad_put:
        mov     ecx, edx
        call    sb_putc
.pad_next:
        inc     qword [rbp-64]
        jmp     .pad
.padded:
.caret:
        mov     ecx, '^'
        call    sb_putc
        dec     qword [rbp-48]
        jnz     .caret
        cmp     qword [dg_tail_len], 0
        je      .notail
        mov     ecx, ' '
        call    sb_putc
        mov     rcx, [dg_tail_ptr]
        mov     rdx, [dg_tail_len]
        call    sb_puts
.notail:
        mov     ecx, 10
        call    sb_putc
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    out
        mov     qword [dg_tail_len], 0
        mov     rax, [rbp-72]
        mov     [lx_src], rax
        mov     rax, [rbp-80]
        mov     [lx_len], rax
        mov     rax, [rbp-88]
        mov     [dg_filename], rax
        leave
        ret

; ---------------------------------------------------------------------------
; utf8_tail(rcx = index, r8 = line, r9 = length) -> rax = 1 when that byte
; continues a UTF-8 sequence (a stray one after ASCII counts as a character).
; Clobbers rax only.
; ---------------------------------------------------------------------------
utf8_tail:
        xor     eax, eax
        test    rcx, rcx
        jz      .d
        cmp     rcx, r9
        jae     .d
        cmp     byte [r8+rcx-1], 0x80
        jb      .d
        mov     al, [r8+rcx]
        and     al, 0xC0
        cmp     al, 0x80
        sete    al
        movzx   eax, al
.d:
        ret

; ---------------------------------------------------------------------------
; diag_error_tok(rcx = token ptr, edx = code)
; ---------------------------------------------------------------------------
diag_error_tok:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        test    rcx, rcx
        jz      .new
        mov     edx, [rcx+TK_COL]
        mov     ecx, [rcx+TK_LINE]
        mov     r8d, 1
        call    dg_said
        test    eax, eax
        jnz     .skip
.new:
        mov     dword [dg_sev], 1
        call    sb_reset
        mov     ecx, [rbp-16]
        call    diag_header
        test    eax, eax
        jz      .skip
        mov     rax, [rbp-8]
        test    rax, rax
        jz      .noloc
        mov     ecx, [rax+TK_LINE]
        mov     edx, [rax+TK_COL]
        mov     r8d, [rax+TK_SLEN]
        test    r8d, r8d
        jnz     .span
        mov     r8d, 1
.span:
        call    diag_emit_block
        jmp     .count
.noloc:
        mov     ecx, [dg_last_line]
        mov     edx, 1
        mov     r8d, 1
        call    diag_emit_block
.count:
        inc     qword [dg_count]
.skip:
        leave
        ret

; ---------------------------------------------------------------------------
; diag_error(ecx = code, edx = line, r8d = col, r9d = span)
; ---------------------------------------------------------------------------
diag_error:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], ecx
        mov     eax, edx
        mov     [rbp-16], rax
        mov     eax, r8d
        mov     [rbp-24], rax
        mov     eax, r9d
        mov     [rbp-32], rax
        mov     eax, edx
        mov     [dg_last_line], eax
        mov     ecx, edx
        mov     edx, r8d
        mov     r8d, 1
        call    dg_said
        test    eax, eax
        jnz     .done
        mov     dword [dg_sev], 1
        call    sb_reset
        mov     ecx, [rbp-8]
        call    diag_header
        test    eax, eax
        jz      .done
        mov     rcx, [rbp-16]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        test    r8, r8
        jnz     .span
        mov     r8, 1
.span:
        call    diag_emit_block
        inc     qword [dg_count]
.done:
        leave
        ret

diag_error_at:
        jmp     diag_error

; ---------------------------------------------------------------------------
; dg_ctx(ecx = flags of a declaration, rdx = its name, r8 = length) -- the checker goes
; over it. While that is an instance of a generic (dg_inst), what was said about the
; generic itself or about an instance before it is not said again.
; ---------------------------------------------------------------------------
dg_ctx:
        mov     eax, ecx
        and     eax, FL_INST
        mov     [dg_inst], eax
        and     ecx, FL_GENERIC
        mov     [dg_base], ecx
        mov     [dg_name], rdx
        mov     [dg_nlen], r8
        ret

; ---------------------------------------------------------------------------
; dg_said(ecx = line, edx = col, r8d = 1 for an error) -> eax = 1: leave it out. Otherwise
; the label gets the name of the instance: "(in max[Point])"
; ---------------------------------------------------------------------------
dg_said:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rsi
        mov     [rbp-16], rdi
        shl     rdx, 1
        or      edx, r8d                  ; column and what it was
        mov     r9d, [dg_nsaid]
        lea     r10, [dg_places]
.one:
        test    r9d, r9d
        jz      .new
        mov     eax, [r10+4]
        cmp     [r10], ecx
        jne     .next
        xor     eax, edx
        test    eax, -2
        jnz     .next
        test    r8d, r8d                  ; a warning does not stand for an error
        jz      .hit
        test    eax, eax
        jz      .hit
.next:
        add     r10, 8
        dec     r9d
        jmp     .one
.hit:
        mov     eax, 1
        cmp     dword [dg_inst], 0
        jne     .out
        jmp     .name
.new:
        cmp     dword [dg_nsaid], MAX_SAID
        jae     .name
        inc     dword [dg_nsaid]
        mov     [r10], ecx
        mov     [r10+4], edx
.name:
        xor     eax, eax
        cmp     dword [dg_inst], 0
        je      .out
        lea     rdi, [dg_label]
        mov     rcx, [dg_tail_ptr]
        mov     rdx, [dg_tail_len]
        call    .put
        lea     rcx, [msg_in]
        mov     edx, 5
        call    .put
        mov     rcx, [dg_name]
        mov     rdx, [dg_nlen]
        call    mod_plain
        call    mod_shown
        call    .put
        lea     rcx, [msg_in+5]
        mov     edx, 1
        call    .put
        lea     rcx, [dg_label]
        mov     rdx, rdi
        sub     rdx, rcx
        call    diag_set_tail
        xor     eax, eax
.out:
        mov     rsi, [rbp-8]
        mov     rdi, [rbp-16]
        leave
        ret
; (rcx = text, rdx = length) -> behind rdi
.put:
        lea     rax, [dg_label+MAX_LABEL]
        sub     rax, rdi
        cmp     rdx, rax
        cmova   rdx, rax
        mov     rsi, rcx
        mov     rcx, rdx
        rep     movsb
        ret

; ---------------------------------------------------------------------------
; diag_warn_at(ecx = code, edx = line, r8d = col, r9d = span)
; ---------------------------------------------------------------------------
diag_warn_at:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], ecx
        mov     eax, edx
        mov     [rbp-16], rax
        mov     eax, r8d
        mov     [rbp-24], rax
        mov     eax, r9d
        mov     [rbp-32], rax
        mov     ecx, [rbp-16]
        mov     edx, [rbp-24]
        xor     r8d, r8d
        call    dg_said
        test    eax, eax
        jnz     .done
        mov     dword [dg_sev], 2
        call    sb_reset
        mov     ecx, [rbp-8]
        call    diag_header
        test    eax, eax
        jz      .done
        mov     rcx, [rbp-16]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        test    r8, r8
        jnz     .span
        mov     r8, 1
.span:
        call    diag_emit_block
        inc     qword [dg_warncount]
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; diag_warn_tok(rcx = token ptr, edx = code)
; ---------------------------------------------------------------------------
diag_warn_tok:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     dword [dg_sev], 2
        call    sb_reset
        mov     ecx, [rbp-16]
        call    diag_header
        test    eax, eax
        jz      .skip
        mov     rax, [rbp-8]
        mov     ecx, [rax+TK_LINE]
        mov     edx, [rax+TK_COL]
        mov     r8d, [rax+TK_SLEN]
        test    r8d, r8d
        jnz     .span
        mov     r8d, 1
.span:
        call    diag_emit_block
        inc     qword [dg_warncount]
.skip:
        leave
        ret

; ---------------------------------------------------------------------------
; diag_note(rcx = ptr, rdx = len)
; ---------------------------------------------------------------------------
diag_note:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        call    sb_reset
        lea     rcx, [rel msg_note]
        call    sb_cstrn
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    sb_puts
        mov     ecx, 10
        call    sb_putc
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    out
        leave
        ret

; ---------------------------------------------------------------------------
; diag_summary()
; ---------------------------------------------------------------------------
diag_summary:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        cmp     qword [dg_count], 0
        jne     .errors
        cmp     qword [dg_warncount], 0
        jne     .warns
        leave
        ret
.warns:
        call    sb_reset
        lea     rcx, [rel msg_warn_sum]
        call    sb_cstrn
        mov     rcx, [dg_warncount]
        call    sb_i64
        cmp     qword [dg_warncount], 1
        jne     .plural
        lea     rcx, [rel msg_warn_one]
        jmp     .emit
.plural:
        lea     rcx, [rel msg_warn_many]
.emit:
        call    sb_cstrn
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    out
        leave
        ret
.errors:
        call    sb_reset
        lea     rcx, [rel msg_compile1]
        call    sb_cstrn
        mov     rcx, [dg_filename]
        test    rcx, rcx
        jz      .noname
        call    sb_cstrn
.noname:
        lea     rcx, [rel msg_compile2]
        call    sb_cstrn
        mov     rcx, [dg_count]
        call    sb_i64
        lea     rcx, [rel msg_prev1]
        call    sb_cstrn
        cmp     qword [dg_count], 1
        je      .nl
        lea     rcx, [rel msg_prev_many]
        call    sb_cstrn
.nl:
        mov     ecx, 10
        call    sb_putc
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    out
        leave
        ret

; ---------------------------------------------------------------------------
; diag_show() -- success line
; ---------------------------------------------------------------------------
diag_show:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        lea     rcx, [rel msg_ok]
        call    out_cstr
        leave
        ret
