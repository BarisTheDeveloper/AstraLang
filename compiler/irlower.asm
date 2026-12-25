; ============================================================================
;  compiler/irlower.asm -- lower an analysed AST to the typed IR: program,
;  functions and statements. Expressions are in irlexpr.asm.
;
;  irl_lower(rcx = program node) -> eax = LOW_OK or a LOW_* code, with the
;  place in irl_err_line / irl_err_col. The tree must have passed sema_run
;  without errors; it is only read. A failure unwinds from any depth to
;  irl_lower, which leaves the module empty with ir_status set, so ir_verify
;  can never accept it. Not part of astra.exe.
;
;  Internal routines use volatile registers and their own frames only, so
;  unwinding by restoring rsp loses nothing.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"
%include "irlower.inc"

extern ir_funcs
extern ir_reset, ir_func_new, ir_func_param, ir_body_begin, ir_block_new
extern ir_global_new, ir_global_init, ir_const_new, ir_const_str, ir_verify
extern ir_nconsts, ir_status, ir_patch, ir_opnds, ir_nopnds, ir_line, ir_col
extern ty_limit

extern lower_expr, lower_value, lower_call, lower_place
extern emit, emit_opn, emit_value, zero_const
extern new_local, store_place, addr_of, type_is_agg, emit_copy

global irl_lower, irl_error_name, irl_err_line, irl_err_col, irl_fail
global irl_build_fail, irl_prog, irl_open, irl_ret, vmap, irl_fnidx, find_item
global new_block, emit_br, emit_cbr

section .rdata
n_ok:       db "ok", 0
n_item:     db "unsupported-item", 0
n_type:     db "unsupported-type", 0
n_stmt:     db "unsupported-statement", 0
n_expr:     db "unsupported-expression", 0
n_noret:    db "missing-return", 0
n_unreach:  db "unreachable-statement", 0
n_build:    db "builder-limit", 0
n_verify:   db "verify-failed", 0
n_internal: db "internal", 0
n_loop:     db "outside-loop", 0

section .data
align 8
names:  dq n_ok, n_item, n_type, n_stmt, n_expr, n_noret, n_unreach
        dq n_build, n_verify, n_internal, n_loop

section .bss
irl_err_line:   resd 1
irl_err_col:    resd 1
irl_code:       resd 1          ; why the lowering failed
irl_open:       resd 1          ; the newest block has no terminator
irl_ret:        resd 1          ; return type of the function being lowered
irl_fnidx:      resd 1          ; IR index of that function
irl_prog:       resq 1          ; the program being lowered
fail_rsp:       resq 1          ; stack of irl_lower, for unwinding
loop_depth:     resd 1          ; loops around the current statement
loop_cond:      resd 1          ; `continue` target, -1 when it is patched later
loop_breaks:    resd 1          ; pending `break` targets, -1 = none
loop_conts:     resd 1          ; pending `continue` targets, -1 = none
vmap:           resd MAX_VARS   ; NA_VID -> IR local index + 1, 0 = not mapped

section .text

; irl_error_name(ecx = code) -> rax = name
irl_error_name:
        mov     eax, LOW_INTERNAL
        cmp     ecx, LOW_LAST
        cmova   ecx, eax
        lea     rax, [names]
        mov     rax, [rax+rcx*8]
        ret

; irl_build_fail() -- a table is full
irl_build_fail:
        mov     ecx, LOW_BUILD
        mov     eax, [ir_line]          ; the instruction being built
        mov     [irl_err_line], eax
        mov     eax, [ir_col]
        mov     [irl_err_col], eax
        xor     edx, edx
; irl_fail(ecx = code, rdx = node or 0). Never returns to the caller.
irl_fail:
        mov     [irl_code], ecx
        test    rdx, rdx
        jz      .unwind
        mov     eax, [rdx+NA_LINE]
        mov     [irl_err_line], eax
        mov     eax, [rdx+NA_COL]
        mov     [irl_err_col], eax
.unwind:
        mov     rsp, [fail_rsp]
        jmp     irl_lower.fail

; ---------------------------------------------------------------------------
; Basic blocks. The builder appends to the newest block only, so a block is
; created when its first instruction is due, and a branch to a block that does
; not exist yet is emitted with a placeholder and patched afterwards. irl_open
; is 1 while the newest block has no terminator. A placeholder that was never
; patched is -1, which ir_verify rejects.
; ---------------------------------------------------------------------------

; new_block() -> eax = index within the function
new_block:
        PROLOG  32
        call    ir_block_new
        BUILT
        mov     dword [irl_open], 1
        leave
        ret

; emit_br(rcx = node, edx = target) -> eax = the target's operand number
emit_br:
        PROLOG  48
        mov     [rbp-8], edx
        mov     r8, rcx
        mov     ecx, IROP_BR
        mov     edx, TY_VOID
        call    emit
        mov     ecx, IRK_BLOCK
        mov     edx, [rbp-8]
        call    emit_opn
        mov     dword [irl_open], 0
        mov     eax, [ir_nopnds]
        dec     eax
        leave
        ret

; emit_cbr(rcx = node, rdx = condition value) -> eax = operand number of the
; true target (the false one follows it). Both are placeholders.
emit_cbr:
        PROLOG  48
        mov     [rbp-8], rdx
        mov     r8, rcx
        mov     ecx, IROP_CBR
        mov     edx, TY_VOID
        call    emit
        mov     rcx, [rbp-8]
        call    emit_value
        mov     ecx, IRK_BLOCK
        mov     edx, -1
        call    emit_opn
        mov     ecx, IRK_BLOCK
        mov     edx, -1
        call    emit_opn
        mov     dword [irl_open], 0
        mov     eax, [ir_nopnds]
        sub     eax, 2
        leave
        ret

; patch(ecx = operand, edx = block)
patch:
        PROLOG  32
        call    ir_patch
        BUILT
        leave
        ret

; patch_chain(ecx = head of a chain of placeholders or -1, edx = block)
patch_chain:
        PROLOG  48
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
.next:
        mov     ecx, [rbp-8]
        cmp     ecx, -1
        je      .done
        lea     rax, [ir_opnds]
        mov     eax, [rax+rcx*IRO_SIZE+IRO_INDEX]   ; the next in the chain
        mov     [rbp-8], eax
        mov     edx, [rbp-16]
        call    patch
        jmp     .next
.done:
        leave
        ret

; lower_cond(rcx = condition, rdx = node for the position)
;   -> eax = operand number of the true target
lower_cond:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        test    rcx, rcx
        jz      .expr
        cmp     dword [rcx+NA_TTYPE], TY_BOOL
        jne     .type
        call    lower_expr
        mov     rdx, rax
        mov     rcx, [rbp-16]
        call    emit_cbr
        leave
        ret
.expr:
        FAIL_AT LOW_EXPR, [rbp-16]
.type:
        FAIL_AT LOW_TYPE, [rbp-16]

; lower_body(rcx = body of a function, if or loop; 0 = empty)
lower_body:
        PROLOG  32
        test    rcx, rcx
        jz      .done
        cmp     dword [rcx+NA_KIND], N_BLOCK
        jne     .one
        mov     rcx, [rcx+NA_A]
        call    lower_list
        leave
        ret
.one:
        mov     [rbp-8], rcx
        cmp     dword [irl_open], 0
        jne     .open
        call    new_block               ; dead code still has to be in a block
.open:
        mov     rcx, [rbp-8]
        call    lower_stmt
.done:
        leave
        ret

; lower_list(rcx = first statement)
lower_list:
        PROLOG  32
        mov     [rbp-8], rcx
.stmt:
        cmp     qword [rbp-8], 0
        je      .done
        cmp     dword [irl_open], 0
        jne     .open
        call    new_block               ; after `return`, `break` or `continue`
.open:
        mov     rcx, [rbp-8]
        call    lower_stmt
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-8], rax
        jmp     .stmt
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; lower_stmt(rcx = node), into the open block
; ---------------------------------------------------------------------------
lower_stmt:
        PROLOG  96
%define S_NODE  qword [rbp-8]
%define S_VAL   qword [rbp-16]
%define S_LOCAL dword [rbp-24]
%define S_TYPE  dword [rbp-32]
        mov     S_NODE, rcx
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_VARDECL
        je      .decl
        cmp     eax, N_EXPRSTMT
        je      .expr
        cmp     eax, N_RETURN
        je      .ret
        cmp     eax, N_IF
        je      .if
        cmp     eax, N_WHILE
        je      .while
        cmp     eax, N_FOR
        je      .for
        cmp     eax, N_BREAK
        je      .jump
        cmp     eax, N_CONTINUE
        je      .jump
        cmp     eax, N_BLOCK
        je      .block
        cmp     eax, N_DELETE
        je      .delete
        cmp     eax, N_EMPTY
        je      .done
        FAIL_AT LOW_STMT, S_NODE

.block:
        call    lower_body
        jmp     .done

        ; a declaration: the initialiser is lowered before the local exists
.decl:
        mov     ecx, [rcx+NA_TTYPE]
        mov     S_TYPE, ecx
        call    type_is_agg
        test    eax, eax
        jnz     .decl_agg
        mov     rax, S_NODE
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .decl_zero
        mov     edx, S_TYPE
        call    lower_value
        jmp     .decl_store
.decl_zero:
        mov     ecx, S_TYPE
        call    zero_const
.decl_store:
        mov     S_VAL, rax
        mov     ecx, S_TYPE
        call    new_local
        mov     S_LOCAL, eax
        call    bind_decl
        mov     ecx, IRK_LOCAL
        mov     edx, S_LOCAL
        mov     r8, S_VAL
        mov     r9, S_NODE
        call    store_place
        jmp     .done
.decl_agg:                              ; `P a = f();`, `P b = a;` or zeroed
        mov     rax, S_NODE
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .agg_new
        call    lower_place             ; no new block can follow this value
        mov     S_VAL, rax
.agg_new:
        mov     ecx, S_TYPE
        call    new_local
        mov     S_LOCAL, eax
        call    bind_decl
        mov     ecx, IRK_LOCAL
        mov     edx, S_LOCAL
        mov     r8d, S_TYPE
        mov     r9, S_NODE
        call    addr_of
        mov     rdx, S_NODE
        cmp     qword [rdx+NA_C], 0
        je      .agg_zero
        mov     rcx, rax
        mov     rdx, S_VAL
        mov     r8, S_NODE
        call    emit_copy
        jmp     .done
.agg_zero:
        mov     S_VAL, rax
        mov     ecx, IROP_ZERO
        mov     edx, TY_VOID
        mov     r8, S_NODE
        call    emit
        mov     rcx, S_VAL
        call    emit_value
        jmp     .done

.expr:                                  ; any expression, its value unused
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .done
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_NULL             ; `null;` does nothing
        je      .done
        call    lower_expr
        jmp     .done
.call:
        call    lower_call
        jmp     .done

.delete:
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .done
        cmp     dword [rcx+NA_KIND], N_NULL
        je      .done                   ; `delete null;` does nothing
        call    lower_expr
        mov     S_VAL, rax
        mov     ecx, IROP_DELETE
        mov     edx, TY_VOID
        mov     r8, S_NODE
        call    emit
        mov     rcx, S_VAL
        call    emit_value
        jmp     .done

.ret:
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .ret_empty
        cmp     dword [irl_ret], TY_VOID
        je      .type                   ; a Void function returns no value
        mov     ecx, [irl_ret]
        call    type_is_agg
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        test    eax, eax
        jnz     .ret_agg
        mov     edx, [irl_ret]
        call    lower_value
        jmp     .ret_emit
.ret_agg:
        call    lower_place
.ret_emit:
        mov     S_VAL, rax
        mov     ecx, IROP_RET
        mov     edx, TY_VOID
        mov     r8, S_NODE
        call    emit
        mov     rcx, S_VAL
        call    emit_value
        mov     dword [irl_open], 0
        jmp     .done
.ret_empty:
        cmp     dword [irl_ret], TY_VOID
        jne     .type
        mov     rcx, S_NODE
        call    emit_ret_void
        jmp     .done

.if:
        call    lower_if
        jmp     .done
.while:
        call    lower_while
        jmp     .done
.for:
        call    lower_for
        jmp     .done
.jump:
        call    lower_jump
.done:
        leave
        ret
.type:
        FAIL_AT LOW_TYPE, S_NODE

; bind_decl() -- map the caller's declaration (S_NODE) to its local (S_LOCAL);
; shares the caller's frame
bind_decl:
        mov     rcx, [rbp-8]
        mov     eax, [rcx+NA_VID]
        cmp     eax, MAX_VARS
        jae     .bad
        mov     edx, [rbp-24]
        inc     edx
        lea     r8, [vmap]
        mov     [r8+rax*4], edx
        ret
.bad:
        FAIL_AT LOW_INTERNAL, rcx

; emit_ret_void(rcx = node) -- `ret` without an operand
emit_ret_void:
        PROLOG  32
        mov     r8, rcx
        mov     ecx, IROP_RET
        mov     edx, TY_VOID
        call    emit
        mov     dword [irl_open], 0
        leave
        ret

; lower_if(rcx = N_IF). Blocks: then, [else], [merge]. The merge block exists
; only when some path reaches it.
lower_if:
        PROLOG  96
%define I_NODE  qword [rbp-8]
%define I_THEN  dword [rbp-16]          ; placeholders of the cbr
%define I_ELSE  dword [rbp-24]
%define I_M1    dword [rbp-32]          ; placeholders that lead to the merge
%define I_M2    dword [rbp-40]
        mov     I_NODE, rcx
        mov     I_M1, -1
        mov     I_M2, -1
        mov     rdx, rcx
        mov     rcx, [rcx+NA_A]
        call    lower_cond
        mov     I_THEN, eax
        inc     eax
        mov     I_ELSE, eax

        call    new_block
        mov     edx, eax
        mov     ecx, I_THEN
        call    patch
        mov     rcx, I_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_body
        cmp     dword [irl_open], 0
        je      .else
        mov     rcx, I_NODE
        mov     edx, -1
        call    emit_br
        mov     I_M1, eax
.else:
        mov     rcx, I_NODE
        cmp     qword [rcx+NA_C], 0
        jne     .has_else
        mov     eax, I_ELSE             ; the false edge goes to the merge
        mov     I_M2, eax
        jmp     .merge
.has_else:
        call    new_block
        mov     edx, eax
        mov     ecx, I_ELSE
        call    patch
        mov     rcx, I_NODE
        mov     rcx, [rcx+NA_C]
        call    lower_body
        cmp     dword [irl_open], 0
        je      .merge
        mov     rcx, I_NODE
        mov     edx, -1
        call    emit_br
        mov     I_M2, eax
.merge:
        mov     eax, I_M1
        and     eax, I_M2
        cmp     eax, -1
        je      .closed                 ; both branches ended: nothing follows
        call    new_block
        mov     [rbp-48], eax
        cmp     I_M1, -1
        je      .second
        mov     ecx, I_M1
        mov     edx, [rbp-48]
        call    patch
.second:
        cmp     I_M2, -1
        je      .closed
        mov     ecx, I_M2
        mov     edx, [rbp-48]
        call    patch
.closed:
        leave
        ret

; The loop context is (loop_depth, loop_cond, loop_breaks, loop_conts); each
; loop's frame keeps its parent's. Pending targets are chained through the
; placeholder operands themselves.
%macro LOOP_SAVE 0
        mov     eax, [loop_cond]
        mov     [rbp-64], eax
        mov     eax, [loop_breaks]
        mov     [rbp-72], eax
        mov     eax, [loop_conts]
        mov     [rbp-80], eax
        mov     dword [loop_breaks], -1
        mov     dword [loop_conts], -1
        inc     dword [loop_depth]
%endmacro
%macro LOOP_RESTORE 0
        dec     dword [loop_depth]
        mov     eax, [rbp-64]
        mov     [loop_cond], eax
        mov     eax, [rbp-72]
        mov     [loop_breaks], eax
        mov     eax, [rbp-80]
        mov     [loop_conts], eax
%endmacro

; lower_while(rcx = N_WHILE). Blocks: condition, body, exit.
lower_while:
        PROLOG  128
%define W_NODE   qword [rbp-8]
%define W_TRUE   dword [rbp-16]
%define W_HEADER dword [rbp-24]
        mov     W_NODE, rcx
        mov     edx, -1
        call    emit_br
        mov     [rbp-32], eax
        call    new_block
        mov     W_HEADER, eax
        mov     edx, eax
        mov     ecx, [rbp-32]
        call    patch
        mov     rdx, W_NODE
        mov     rcx, [rdx+NA_A]
        call    lower_cond
        mov     W_TRUE, eax

        LOOP_SAVE
        mov     eax, W_HEADER
        mov     [loop_cond], eax
        call    new_block
        mov     edx, eax
        mov     ecx, W_TRUE
        call    patch
        mov     rcx, W_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_body
        cmp     dword [irl_open], 0
        je      .exit
        mov     rcx, W_NODE
        mov     edx, W_HEADER
        call    emit_br
.exit:
        call    new_block
        mov     [rbp-40], eax
        mov     edx, eax
        mov     ecx, W_TRUE
        inc     ecx
        call    patch
        mov     ecx, [loop_breaks]
        mov     edx, [rbp-40]
        call    patch_chain
        LOOP_RESTORE
        leave
        ret

; lower_for(rcx = N_FOR: NA_A init, NA_B condition, NA_C step, NA_D body).
; Blocks: condition, body, step, exit. `continue` goes to the step.
lower_for:
        PROLOG  128
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .header
        cmp     dword [rcx+NA_KIND], N_VARDECL
        jne     .init_expr
        call    lower_stmt
        jmp     .header
.init_expr:
        call    lower_expr
.header:
        mov     rcx, [rbp-8]
        mov     edx, -1
        call    emit_br
        mov     [rbp-32], eax
        call    new_block
        mov     W_HEADER, eax
        mov     edx, eax
        mov     ecx, [rbp-32]
        call    patch
        mov     rdx, [rbp-8]
        mov     rcx, [rdx+NA_B]
        test    rcx, rcx
        jz      .forever
        call    lower_cond
        mov     W_TRUE, eax
        mov     dword [rbp-48], 1       ; there is a false edge to patch
        jmp     .body
.forever:
        mov     rcx, rdx
        mov     edx, -1
        call    emit_br
        mov     W_TRUE, eax
        mov     dword [rbp-48], 0
.body:
        LOOP_SAVE
        mov     dword [loop_cond], -1
        call    new_block
        mov     edx, eax
        mov     ecx, W_TRUE
        call    patch
        mov     rax, [rbp-8]
        mov     rcx, [rax+NA_D]
        call    lower_body
        cmp     dword [irl_open], 0
        je      .step
        mov     rcx, [rbp-8]
        mov     edx, -1
        call    emit_br
        mov     ecx, [loop_conts]       ; chain it with the `continue`s
        mov     [loop_conts], eax
        lea     rdx, [ir_opnds]
        mov     [rdx+rax*IRO_SIZE+IRO_INDEX], ecx
.step:
        call    new_block
        mov     edx, eax
        mov     ecx, [loop_conts]
        call    patch_chain
        mov     rax, [rbp-8]
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .back
        call    lower_expr
.back:
        mov     rcx, [rbp-8]
        mov     edx, W_HEADER
        call    emit_br
        call    new_block
        mov     [rbp-40], eax
        cmp     dword [rbp-48], 0
        je      .breaks
        mov     edx, eax
        mov     ecx, W_TRUE
        inc     ecx
        call    patch
.breaks:
        mov     ecx, [loop_breaks]
        mov     edx, [rbp-40]
        call    patch_chain
        LOOP_RESTORE
        leave
        ret

; lower_jump(rcx = N_BREAK or N_CONTINUE)
lower_jump:
        PROLOG  32
        mov     [rbp-8], rcx
        cmp     dword [loop_depth], 0
        je      .outside
        mov     edx, -1
        cmp     dword [rcx+NA_KIND], N_BREAK
        je      .emit
        mov     edx, [loop_cond]
        cmp     edx, -1
        je      .emit
        call    emit_br                 ; a `while`: the condition is known
        leave
        ret
.emit:
        call    emit_br                 ; rax = the new placeholder
        mov     rcx, [rbp-8]
        lea     r8, [loop_breaks]
        cmp     dword [rcx+NA_KIND], N_BREAK
        je      .chain
        lea     r8, [loop_conts]
.chain:
        mov     ecx, [r8]
        mov     [r8], eax
        lea     rdx, [ir_opnds]
        mov     [rdx+rax*IRO_SIZE+IRO_INDEX], ecx
        leave
        ret
.outside:
        FAIL_AT LOW_LOOP, [rbp-8]

; find_item(rcx = name token, edx = N_FN or N_VARDECL) -> eax = index among the
; top-level items of that kind, or -1. Functions and globals are numbered in
; program order, so a later one can be named.
find_item:
        PROLOG  64
        mov     rax, [rcx+TK_PTR]
        mov     [rbp-8], rax
        mov     eax, [rcx+TK_LEN]
        mov     [rbp-16], rax
        mov     [rbp-24], edx
        mov     rax, [irl_prog]
        mov     rax, [rax+NA_A]
        mov     dword [rbp-32], 0       ; index of the next item of the kind
.item:
        test    rax, rax
        jz      .none
        mov     ecx, [rax+NA_KIND]
        cmp     ecx, [rbp-24]
        jne     .next
        mov     rdx, [rax+NA_A]         ; N_FN: the name; N_VARDECL: its token
        cmp     ecx, N_FN
        je      .function
        mov     r8d, [rdx+TK_LEN]
        mov     rdx, [rdx+TK_PTR]
        jmp     .compare
.function:
        mov     r8d, [rax+NA_LEN]
.compare:
        cmp     r8, [rbp-16]
        jne     .other
        mov     r9, [rbp-8]
        xor     ecx, ecx
.byte:
        cmp     rcx, [rbp-16]
        jae     .found
        mov     r10b, [rdx+rcx]
        cmp     r10b, [r9+rcx]
        jne     .other
        inc     rcx
        jmp     .byte
.other:
        inc     dword [rbp-32]
.next:
        mov     rax, [rax+NA_NEXT]
        jmp     .item
.found:
        mov     eax, [rbp-32]
        leave
        ret
.none:
        mov     eax, -1
        leave
        ret

; declare_fn(rcx = N_FN): its signature
declare_fn:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     edx, [rcx+NA_LEN]
        mov     r8d, [rcx+NA_D]
        mov     rcx, [rcx+NA_A]
        call    ir_func_new
        BUILT
        mov     [rbp-16], eax
        mov     rcx, [rbp-8]
        test    dword [rcx+NA_FLAGS], FL_EXTERN
        setnz   cl
        movzx   ecx, cl
        mov     edx, eax
        imul    rdx, rdx, IRF_SIZE
        lea     r8, [ir_funcs]
        mov     [r8+rdx+IRF_EXTERN], ecx
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_B]
.param:
        mov     [rbp-24], rax
        test    rax, rax
        jz      .done
        mov     ecx, [rbp-16]
        mov     edx, [rax+NA_TTYPE]
        call    ir_func_param
        BUILT
        mov     rax, [rbp-24]
        mov     rax, [rax+NA_NEXT]
        jmp     .param
.done:
        leave
        ret

; declare_global(rcx = top-level N_VARDECL). Sema folded the initialiser to a
; literal holding the final bits.
declare_global:
        PROLOG  48
        mov     [rbp-8], rcx
        xor     edx, edx
        test    dword [rcx+NA_FLAGS], FL_CONST
        jz      .new
        mov     edx, IR_GF_CONST
.new:
        mov     ecx, [rcx+NA_TTYPE]
        call    ir_global_new
        BUILT
        mov     [rbp-16], eax
        mov     rax, [rbp-8]
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .done                   ; zero
        cmp     dword [rcx+NA_KIND], N_NULL
        je      .done
        cmp     dword [rcx+NA_KIND], N_ARRAY
        je      .array
        mov     edx, [rax+NA_TTYPE]
        call    literal_const
        jmp     .set
.array:                                 ; the first of as many constants as it has values
        mov     eax, [ir_nconsts]
        mov     [rbp-24], eax
        call    array_consts
        mov     eax, [rbp-24]
.set:
        mov     edx, eax
        mov     ecx, [rbp-16]
        call    ir_global_init
        BUILT
.done:
        leave
        ret

; array_consts(rcx = N_ARRAY of literals)
array_consts:
        PROLOG  48
        mov     rax, [rcx+NA_B]
        mov     edx, [rcx+NA_TTYPE]
        mov     [rbp-16], edx
.value:
        mov     [rbp-8], rax
        test    rax, rax
        jz      .done
        mov     rcx, rax
        cmp     dword [rcx+NA_KIND], N_ARRAY
        jne     .single
        call    array_consts
        jmp     .next
.single:
        mov     ecx, [rbp-16]
        call    ty_elem
        mov     edx, eax
        mov     rcx, [rbp-8]
        call    literal_const
.next:
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        jmp     .value
.done:
        leave
        ret

; literal_const(rcx = literal, edx = type) -> eax = constant
literal_const:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_NULL
        je      .null
        cmp     eax, N_STRLIT
        je      .string
        cmp     eax, N_INTLIT
        je      .bits
        cmp     eax, N_FLOATLIT
        je      .bits
        cmp     eax, N_BOOLLIT
        je      .bits
        cmp     eax, N_CHARLIT
        je      .bits
        FAIL_AT LOW_INTERNAL, [rbp-8]
.string:
        mov     edx, [rcx+NA_LEN]
        mov     rcx, [rcx+NA_A]
        call    ir_const_str
        BUILT
        leave
        ret
.null:
        xor     edx, edx
        jmp     .const
.bits:
        mov     rdx, [rcx+NA_A]
.const:
        mov     ecx, [rbp-16]
        call    ir_const_new
        BUILT
        leave
        ret

; lower_fn(rcx = N_FN, edx = IR function index)
lower_fn:
        PROLOG  96
%define F_NODE  qword [rbp-8]
%define F_CUR   qword [rbp-16]
%define F_PNUM  dword [rbp-24]
        mov     F_NODE, rcx
        mov     [irl_fnidx], edx
        mov     dword [loop_depth], 0
        mov     dword [loop_cond], -1
        mov     dword [loop_breaks], -1
        mov     dword [loop_conts], -1

        lea     rdi, [vmap]             ; rdi is restored by irl_lower
        xor     eax, eax
        mov     ecx, MAX_VARS
        rep     stosd

        mov     rcx, F_NODE
        mov     eax, [rcx+NA_D]
        mov     [irl_ret], eax
        mov     rax, [rcx+NA_B]
        mov     F_CUR, rax
        mov     F_PNUM, 0
.param:
        mov     rcx, F_CUR
        test    rcx, rcx
        jz      .params_done
        mov     eax, [rcx+NA_VID]       ; parameter n is local n
        cmp     eax, MAX_VARS
        jae     .internal
        mov     edx, F_PNUM
        inc     edx
        lea     r8, [vmap]
        mov     [r8+rax*4], edx
        inc     F_PNUM
        mov     rax, [rcx+NA_NEXT]
        mov     F_CUR, rax
        jmp     .param
.params_done:
        mov     ecx, [irl_fnidx]
        call    ir_body_begin
        BUILT
        call    new_block

        mov     rax, F_NODE
        mov     rcx, [rax+NA_C]         ; the body block
        call    lower_body
        cmp     dword [irl_open], 0     ; a path reaches the end of the function
        je      .done
        call    fall_off
.done:
        leave
        ret
.internal:
        FAIL_AT LOW_INTERNAL, F_NODE

; fall_off() -- the end of the function (lower_fn's frame): as the backend, a
; `Void` function returns and any other returns zero
fall_off:
        PROLOG  48
        mov     ecx, [irl_ret]
        cmp     ecx, TY_VOID
        jne     .value
        mov     rax, [rbp]
        mov     rcx, [rax-8]
        call    emit_ret_void
        leave
        ret
.value:
        call    type_is_agg
        test    eax, eax
        jnz     .aggregate
        mov     ecx, [irl_ret]
        call    zero_const
        jmp     .ret
.aggregate:                             ; a zeroed temporary is the result
        mov     ecx, [irl_ret]
        call    new_local
        mov     edx, eax
        mov     ecx, IRK_LOCAL
        mov     r8d, [irl_ret]
        mov     rax, [rbp]
        mov     r9, [rax-8]
        call    addr_of
        mov     [rbp-8], rax
        mov     rax, [rbp]
        mov     r8, [rax-8]
        mov     ecx, IROP_ZERO
        mov     edx, TY_VOID
        call    emit
        mov     rcx, [rbp-8]
        call    emit_value
        mov     rax, [rbp-8]
.ret:
        mov     [rbp-8], rax
        mov     rax, [rbp]
        mov     r8, [rax-8]
        mov     ecx, IROP_RET
        mov     edx, TY_VOID
        call    emit
        mov     rcx, [rbp-8]
        call    emit_value
        mov     dword [irl_open], 0
        leave
        ret

; ---------------------------------------------------------------------------
; irl_lower(rcx = program node) -> eax = LOW_OK or a code
; ---------------------------------------------------------------------------
irl_lower:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 72
%define L_CUR   qword [rbp-64]
%define L_INDEX dword [rbp-72]
        mov     [fail_rsp], rsp
        mov     [irl_prog], rcx
        mov     dword [irl_code], LOW_OK
        mov     dword [irl_err_line], 0
        mov     dword [irl_err_col], 0
        mov     dword [ty_limit], TY_CAP ; room for the pointer types added here
        call    ir_reset

        ; globals and signatures first, so that any body may name them
        mov     rax, [irl_prog]
        mov     rax, [rax+NA_A]
.declare:
        mov     L_CUR, rax
        test    rax, rax
        jz      .declared
        mov     rcx, rax
        mov     eax, [rax+NA_KIND]
        cmp     eax, N_FN
        je      .function
        cmp     eax, N_VARDECL
        je      .global
        cmp     eax, N_STRUCT           ; types are already in the type table
        je      .declare_next
        cmp     eax, N_IMPORT
        je      .declare_next
        cmp     eax, N_EMPTY
        je      .declare_next
        FAIL_AT LOW_ITEM, rcx
.function:
        call    declare_fn
        jmp     .declare_next
.global:
        call    declare_global
.declare_next:
        mov     rax, L_CUR
        mov     rax, [rax+NA_NEXT]
        jmp     .declare
.declared:
        mov     L_INDEX, 0
        mov     rax, [irl_prog]
        mov     rax, [rax+NA_A]
.item:
        mov     L_CUR, rax
        test    rax, rax
        jz      .verify
        cmp     dword [rax+NA_KIND], N_FN
        jne     .item_next
        mov     rcx, rax
        mov     edx, L_INDEX
        call    lower_fn
        inc     L_INDEX
.item_next:
        mov     rax, L_CUR
        mov     rax, [rax+NA_NEXT]
        jmp     .item
.verify:
        call    ir_verify
        test    eax, eax
        jz      .done
        mov     dword [irl_code], LOW_VERIFY
.fail:
        ; no partial module survives, and the empty one must not verify either
        call    ir_reset
        mov     dword [ir_status], IRE_BUILD
        mov     eax, [irl_code]
.done:
        add     rsp, 72
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret
