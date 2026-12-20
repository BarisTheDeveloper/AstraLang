; ============================================================================
;  compiler/irlower.asm -- lower an analysed AST to the typed IR (scalar subset)
;
;  irl_lower(rcx = program node) -> eax = LOW_OK or a LOW_* code, with the
;  place in irl_err_line / irl_err_col. The tree must have passed sema_run
;  without errors; it is only read. Anything outside the subset is rejected:
;  on failure the module is left empty with ir_status set, so ir_verify can
;  never accept it. Not part of astra.exe.
;
;  Subset: functions of up to four Int/Bool parameters returning Int, Bool or
;  Void;
;  bodies of initialised Int/Bool declarations, `x = e;` on locals, if, while,
;  break, continue, call statements and `return e;`; expressions of literals,
;  locals, calls, + - * == != < > <= >= ! && || and unary minus.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"
%include "irlower.inc"

extern ir_reset, ir_func_new, ir_func_param, ir_const_new, ir_body_begin
extern ir_local_new, ir_block_new, ir_inst_new, ir_operand, ir_verify
extern ir_status, ir_line, ir_col, ir_patch, ir_opnds, ir_nopnds

global irl_lower, irl_error_name, irl_err_line, irl_err_col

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
irl_code:       resd 1          ; first failure, LOW_OK while none
irl_nlocals:    resd 1          ; locals of the function being lowered
vmap:           resd MAX_VARS   ; NA_VID -> IR local index + 1, 0 = not mapped
irl_open:       resd 1          ; the newest block has no terminator
irl_ret:        resd 1          ; return type of the function being lowered
irl_prog:       resq 1          ; the program being lowered
loop_depth:     resd 1          ; loops around the current statement
loop_cond:      resd 1          ; block that `continue` branches to
loop_breaks:    resd 1          ; pending `break` targets, -1 = none

section .text

; irl_error_name(ecx = code) -> rax = name
irl_error_name:
        mov     eax, LOW_INTERNAL
        cmp     ecx, LOW_LAST
        cmova   ecx, eax
        lea     rax, [names]
        mov     rax, [rax+rcx*8]
        ret

; irl_fail(ecx = code, rdx = node) -> eax = code. The first failure is kept.
irl_fail:
        cmp     dword [irl_code], LOW_OK
        jne     .kept
        mov     [irl_code], ecx
        test    rdx, rdx
        jz      .kept
        mov     eax, [rdx+NA_LINE]
        mov     [irl_err_line], eax
        mov     eax, [rdx+NA_COL]
        mov     [irl_err_col], eax
.kept:
        mov     eax, [irl_code]
        ret

%macro PROLOG 1
        push    rbp
        mov     rbp, rsp
        sub     rsp, %1
%endmacro

; fail with code %1 at the node in [rbp-8] and leave
%macro REJECT 1
        mov     ecx, %1
        mov     rdx, [rbp-8]
        call    irl_fail
        leave
        ret
%endmacro

; a builder call returned -1: ir_status says which limit
%macro BUILT 0
        cmp     eax, -1
        je      .build
%endmacro

; scalar_type(ecx = type id) -> eax = 1 for Int or Bool. The IR shares the
; compiler's type table, so an accepted id is used unchanged.
scalar_type:
        xor     eax, eax
        cmp     ecx, TY_INT
        je      .yes
        cmp     ecx, TY_BOOL
        jne     .no
.yes:
        mov     eax, 1
.no:
        ret

; position(rcx = node): where the next instructions come from
position:
        mov     eax, [rcx+NA_LINE]
        mov     [ir_line], eax
        mov     eax, [rcx+NA_COL]
        mov     [ir_col], eax
        ret

; lookup(rcx = node with NA_VID) -> eax = IR local index, or -1
lookup:
        mov     eax, [rcx+NA_VID]
        cmp     eax, MAX_VARS
        jae     .none
        lea     rdx, [vmap]
        mov     eax, [rdx+rax*4]
        dec     eax
        ret
.none:
        mov     eax, -1
        ret

; bind(rcx = node with NA_VID, edx = IR local index) -> eax = 0, or -1
bind:
        mov     eax, [rcx+NA_VID]
        cmp     eax, MAX_VARS
        jae     .bad
        lea     r8, [vmap]
        inc     edx
        mov     [r8+rax*4], edx
        xor     eax, eax
        ret
.bad:
        mov     eax, -1
        ret

; ---------------------------------------------------------------------------
; lower_expr(rcx = node) -> eax = LOW_OK, edx = operand kind, r8d = index
;   Instructions are emitted left operand first, as codegen evaluates.
; ---------------------------------------------------------------------------
lower_expr:
        PROLOG  96
%define E_NODE  qword [rbp-8]
%define E_OP    dword [rbp-16]
%define E_AKIND dword [rbp-24]
%define E_AIDX  dword [rbp-32]
%define E_BKIND dword [rbp-40]
%define E_BIDX  dword [rbp-48]
%define E_TYPE  dword [rbp-56]
%define E_LOCAL dword [rbp-64]
%define E_FORM  dword [rbp-72]
%define E_ALOC  dword [rbp-80]          ; left value saved across a split, -1
%define CF_SWAP 1                       ; emit the operands right then left
%define CF_NOT  2                       ; negate the comparison
        mov     E_NODE, rcx
        test    rcx, rcx
        jz      .unsupported
        test    dword [rcx+NA_FLAGS], FL_TOFLOAT
        jnz     .type
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .int
        cmp     eax, N_BOOLLIT
        je      .bool
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_BINOP
        je      .binop
        cmp     eax, N_UNOP
        je      .not
        cmp     eax, N_CALL
        je      .call
.unsupported:
        REJECT  LOW_EXPR

.int:
        mov     rdx, [rcx+NA_A]
        mov     ecx, TY_INT
        jmp     .const
.bool:
        mov     rdx, [rcx+NA_A]
        mov     ecx, TY_BOOL
.const:
        call    ir_const_new
        BUILT
        mov     r8d, eax
        mov     edx, IRK_CONST
        xor     eax, eax
        leave
        ret

.ident:
        test    dword [rcx+NA_FLAGS], FL_GLOBAL | FL_BYREF
        jnz     .unsupported
        mov     ecx, [rcx+NA_TTYPE]
        call    scalar_type
        test    eax, eax
        jz      .type
        mov     rcx, E_NODE
        call    lookup
        cmp     eax, -1
        je      .internal
        mov     E_LOCAL, eax
        mov     rcx, E_NODE
        call    position
        mov     ecx, IROP_LOAD
        mov     rdx, E_NODE
        mov     edx, [rdx+NA_TTYPE]
        call    ir_inst_new
        BUILT
        mov     E_AIDX, eax
        mov     ecx, IRK_LOCAL
        mov     edx, E_LOCAL
        call    ir_operand
        BUILT
        mov     r8d, E_AIDX
        mov     edx, IRK_VALUE
        xor     eax, eax
        leave
        ret

.call:
        cmp     dword [rcx+NA_TTYPE], TY_VOID
        je      .type                   ; a Void call has no value
        call    lower_call
        leave
        ret

.not:
        call    lower_not
        leave
        ret

.binop:
        cmp     dword [rcx+NA_OP], TT_ANDAND
        je      .logic
        cmp     dword [rcx+NA_OP], TT_OROR
        jne     .simple
.logic:
        call    lower_logic
        leave
        ret
.simple:
        ; There are two comparisons, cmpeq and cmplt. The others are built from
        ; them, exactly for Int and Bool:  a > b  is  b < a ;  a != b,  a >= b
        ; and  a <= b  are the `false ==` of  a == b,  a < b  and  b < a.
        ; Only the emitted operand order changes, never the evaluation order.
        mov     eax, [rcx+NA_OP]
        mov     E_FORM, 0
        mov     E_OP, IROP_ADD
        cmp     eax, TT_PLUS
        je      .operands
        mov     E_OP, IROP_SUB
        cmp     eax, TT_MINUS
        je      .operands
        mov     E_OP, IROP_MUL
        cmp     eax, TT_STAR
        je      .operands
        mov     E_OP, IROP_CMPEQ
        cmp     eax, TT_EQ
        je      .operands
        mov     E_FORM, CF_NOT
        cmp     eax, TT_NE
        je      .operands
        mov     E_OP, IROP_CMPLT
        cmp     eax, TT_GE
        je      .operands
        mov     E_FORM, 0
        cmp     eax, TT_LT
        je      .operands
        mov     E_FORM, CF_SWAP
        cmp     eax, TT_GT
        je      .operands
        mov     E_FORM, CF_SWAP | CF_NOT
        cmp     eax, TT_LE
        jne     .unsupported
.operands:
        ; both operand types must be Int; `==` and `!=` also take two Bools
        mov     rax, [rcx+NA_A]
        mov     edx, [rax+NA_TTYPE]
        mov     rax, [rcx+NA_B]
        cmp     [rax+NA_TTYPE], edx
        jne     .type
        cmp     edx, TY_INT
        je      .typed
        cmp     edx, TY_BOOL
        jne     .type
        cmp     E_OP, IROP_CMPEQ
        jne     .type
.typed:
        mov     ecx, [rcx+NA_TTYPE]
        mov     E_TYPE, ecx
        call    scalar_type
        test    eax, eax
        jz      .type
        mov     rcx, E_NODE
        mov     rcx, [rcx+NA_A]
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     E_AKIND, edx
        mov     E_AIDX, r8d
        mov     E_ALOC, -1
        cmp     E_AKIND, IRK_VALUE
        jne     .right
        mov     rcx, E_NODE
        mov     rcx, [rcx+NA_B]
        call    splits
        test    eax, eax
        jz      .right
        mov     rcx, E_NODE
        mov     rcx, [rcx+NA_A]
        mov     edx, E_AKIND
        mov     r8d, E_AIDX
        call    spill
        BUILT
        mov     E_ALOC, eax
.right:
        mov     rcx, E_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     E_BKIND, edx
        mov     E_BIDX, r8d
        cmp     E_ALOC, -1
        je      .emit
        mov     rcx, E_NODE
        mov     rcx, [rcx+NA_A]
        mov     edx, E_ALOC
        call    reload
        BUILT
        mov     E_AIDX, eax
.emit:
        mov     rcx, E_NODE
        call    position
        mov     ecx, E_OP
        mov     edx, E_TYPE
        call    ir_inst_new
        BUILT
        mov     E_TYPE, eax             ; now the instruction's index
        test    E_FORM, CF_SWAP
        jz      .ordered
        mov     eax, E_AKIND
        xchg    eax, E_BKIND
        mov     E_AKIND, eax
        mov     eax, E_AIDX
        xchg    eax, E_BIDX
        mov     E_AIDX, eax
.ordered:
        mov     ecx, E_AKIND
        mov     edx, E_AIDX
        call    ir_operand
        BUILT
        mov     ecx, E_BKIND
        mov     edx, E_BIDX
        call    ir_operand
        BUILT
        test    E_FORM, CF_NOT
        jz      .result
        mov     ecx, TY_BOOL            ; `compare == false`
        xor     edx, edx
        call    ir_const_new
        BUILT
        mov     E_BIDX, eax
        mov     rcx, E_NODE
        call    position
        mov     ecx, IROP_CMPEQ
        mov     edx, TY_BOOL
        call    ir_inst_new
        BUILT
        mov     ecx, E_TYPE            ; the comparison
        mov     E_AIDX, ecx
        mov     E_TYPE, eax
        mov     ecx, IRK_VALUE
        mov     edx, E_AIDX
        call    ir_operand
        BUILT
        mov     ecx, IRK_CONST
        mov     edx, E_BIDX
        call    ir_operand
        BUILT
.result:
        mov     r8d, E_TYPE
        mov     edx, IRK_VALUE
        xor     eax, eax
.out:
        leave
        ret
.type:
        REJECT  LOW_TYPE
.internal:
        REJECT  LOW_INTERNAL
.build:
        REJECT  LOW_BUILD

; find_fn(rcx = name token) -> eax = IR function index, or -1. Functions are
; numbered in program order, so a later one can be called.
find_fn:
        PROLOG  48
        mov     r8, [rcx+TK_PTR]
        mov     [rbp-8], r8
        mov     r9d, [rcx+TK_LEN]
        mov     [rbp-16], r9
        mov     rax, [irl_prog]
        mov     rax, [rax+NA_A]
        mov     dword [rbp-24], 0       ; index of the next function
.item:
        test    rax, rax
        jz      .none
        cmp     dword [rax+NA_KIND], N_FN
        jne     .next
        mov     [rbp-32], rax
        mov     r8d, [rax+NA_LEN]
        cmp     r8, [rbp-16]
        jne     .other
        mov     rcx, [rax+NA_A]
        mov     rdx, [rbp-8]
        xor     r9d, r9d
.byte:
        cmp     r9, [rbp-16]
        jae     .found
        mov     al, [rcx+r9]
        cmp     al, [rdx+r9]
        jne     .other
        inc     r9
        jmp     .byte
.other:
        inc     dword [rbp-24]
        mov     rax, [rbp-32]
.next:
        mov     rax, [rax+NA_NEXT]
        jmp     .item
.found:
        mov     eax, [rbp-24]
        leave
        ret
.none:
        mov     eax, -1
        leave
        ret

; is_user_call(rcx = N_CALL) -> eax = 1 for a call of a named function, 0 for
; a builtin such as io.println
is_user_call:
        xor     eax, eax
        cmp     dword [rcx+NA_OP], 0
        jne     .no
        mov     rdx, [rcx+NA_A]
        test    rdx, rdx
        jz      .no
        cmp     dword [rdx+NA_KIND], N_IDENT
        jne     .no
        mov     eax, 1
.no:
        ret

; ---------------------------------------------------------------------------
; Values do not cross blocks, and `&&` / `||` start new ones. What has to
; survive a split goes through a temporary local.
; ---------------------------------------------------------------------------

; splits(rcx = expression or 0) -> eax = 1 if lowering it starts a new block
splits:
        xor     eax, eax
        test    rcx, rcx
        jz      .done
        cmp     dword [rcx+NA_KIND], N_UNOP
        je      .unary
        cmp     dword [rcx+NA_KIND], N_CALL
        je      .call
        cmp     dword [rcx+NA_KIND], N_BINOP
        jne     .done
        cmp     dword [rcx+NA_OP], TT_ANDAND
        je      .yes
        cmp     dword [rcx+NA_OP], TT_OROR
        je      .yes
        PROLOG  16
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        call    splits
        test    eax, eax
        jnz     .both
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    splits
.both:
        leave
        ret
.unary:
        mov     rcx, [rcx+NA_A]
        jmp     splits
.call:
        mov     rcx, [rcx+NA_B]
        jmp     splits_list
.yes:
        mov     eax, 1
.done:
        ret

; splits_list(rcx = first argument or 0) -> eax = 1 if any of them splits
splits_list:
        PROLOG  16
        mov     [rbp-8], rcx
.next:
        xor     eax, eax
        mov     rcx, [rbp-8]
        test    rcx, rcx
        jz      .done
        call    splits
        test    eax, eax
        jnz     .done
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-8], rax
        jmp     .next
.done:
        leave
        ret

; spill(rcx = node the value came from, edx = kind, r8d = index)
;   -> eax = a new local holding it, or -1
spill:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     [rbp-24], r8d
        mov     ecx, [rcx+NA_TTYPE]
        call    ir_local_new
        cmp     eax, -1
        je      .done
        mov     [rbp-32], eax
        mov     ecx, eax
        mov     edx, [rbp-16]
        mov     r8d, [rbp-24]
        mov     r9, [rbp-8]
        call    store_local
        test    eax, eax
        mov     eax, -1
        jnz     .done
        mov     eax, [rbp-32]
.done:
        leave
        ret

; reload(rcx = node giving type and position, edx = local) -> eax = the loaded
; value's instruction, or -1
reload:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        call    position
        mov     ecx, IROP_LOAD
        mov     rdx, [rbp-8]
        mov     edx, [rdx+NA_TTYPE]
        call    ir_inst_new
        cmp     eax, -1
        je      .done
        mov     [rbp-24], eax
        mov     ecx, IRK_LOCAL
        mov     edx, [rbp-16]
        call    ir_operand
        cmp     eax, -1
        je      .done
        mov     eax, [rbp-24]
.done:
        leave
        ret

; emit_cbr(rcx = node, edx = kind, r8d = index) -> eax = operand number of the
; true target (the false one follows it), or -1. Both are placeholders.
emit_cbr:
        PROLOG  48
        mov     [rbp-8], edx
        mov     [rbp-16], r8d
        call    position
        mov     ecx, IROP_CBR
        mov     edx, TY_VOID
        call    ir_inst_new
        cmp     eax, -1
        je      .done
        mov     ecx, [rbp-8]
        mov     edx, [rbp-16]
        call    ir_operand
        cmp     eax, -1
        je      .done
        mov     ecx, IRK_BLOCK
        mov     edx, -1
        call    ir_operand
        cmp     eax, -1
        je      .done
        mov     ecx, IRK_BLOCK
        mov     edx, -1
        call    ir_operand
        cmp     eax, -1
        je      .done
        mov     dword [irl_open], 0
        mov     eax, [ir_nopnds]
        sub     eax, 2
.done:
        leave
        ret

; lower_logic(rcx = `a && b` or `a || b`) -> eax, edx, r8d as lower_expr.
;   here:   t = a ; cbr a, ...    `&&` goes to rhs when true, `||` when false;
;   rhs:    t = b ; br merge      the other edge goes straight to merge
;   merge:  load t
lower_logic:
        PROLOG  80
%define L_NODE  qword [rbp-8]
%define L_TMP   dword [rbp-16]
%define L_KIND  dword [rbp-24]
%define L_IDX   dword [rbp-32]
%define L_CBR   dword [rbp-40]          ; operand of the cbr's true target
%define L_BR    dword [rbp-48]          ; operand of the branch ending rhs
%define L_BLK   dword [rbp-56]
        mov     L_NODE, rcx
        cmp     dword [rcx+NA_TTYPE], TY_BOOL
        jne     .type
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_TTYPE], TY_BOOL
        jne     .type
        mov     rax, [rcx+NA_B]
        cmp     dword [rax+NA_TTYPE], TY_BOOL
        jne     .type
        mov     rcx, [rcx+NA_A]
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     L_KIND, edx
        mov     L_IDX, r8d
        mov     rcx, L_NODE
        mov     rcx, [rcx+NA_A]
        call    spill                   ; the result, if b is skipped
        BUILT
        mov     L_TMP, eax
        mov     rcx, L_NODE
        mov     edx, L_KIND
        mov     r8d, L_IDX
        call    emit_cbr
        BUILT
        mov     L_CBR, eax

        call    new_block               ; rhs
        BUILT
        mov     edx, eax
        mov     ecx, L_CBR
        mov     rax, L_NODE
        cmp     dword [rax+NA_OP], TT_OROR
        jne     .enter
        inc     ecx                     ; `||` evaluates b on the false edge
.enter:
        call    ir_patch
        BUILT
        mov     rcx, L_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     ecx, L_TMP
        mov     r9, L_NODE
        call    store_local
        test    eax, eax
        jnz     .out
        mov     rcx, L_NODE
        mov     edx, -1
        call    emit_br
        BUILT
        mov     L_BR, eax

        call    new_block               ; merge
        BUILT
        mov     L_BLK, eax
        mov     edx, eax
        mov     ecx, L_CBR
        mov     rax, L_NODE
        cmp     dword [rax+NA_OP], TT_OROR
        je      .skip
        inc     ecx                     ; `&&` skips b on the false edge
.skip:
        call    ir_patch
        BUILT
        mov     ecx, L_BR
        mov     edx, L_BLK
        call    ir_patch
        BUILT
        mov     rcx, L_NODE
        mov     edx, L_TMP
        call    reload
        BUILT
        mov     r8d, eax
        mov     edx, IRK_VALUE
        xor     eax, eax
.out:
        leave
        ret
.type:
        REJECT  LOW_TYPE
.build:
        REJECT  LOW_BUILD

; lower_neg(rcx = `-a` on an Int) -> eax, edx, r8d as lower_expr. It is
; `0 - a`, which wraps as `neg` does: the minimum Int gives itself.
lower_neg:
        PROLOG  48
%define M_NODE  qword [rbp-8]
%define M_KIND  dword [rbp-16]
%define M_IDX   dword [rbp-24]
%define M_ZERO  dword [rbp-32]
%define M_RES   dword [rbp-40]
        mov     M_NODE, rcx
        cmp     dword [rcx+NA_TTYPE], TY_INT
        jne     .type
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_TTYPE], TY_INT
        jne     .type
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     M_KIND, edx
        mov     M_IDX, r8d
        mov     ecx, TY_INT
        xor     edx, edx
        call    ir_const_new
        BUILT
        mov     M_ZERO, eax
        mov     rcx, M_NODE
        call    position
        mov     ecx, IROP_SUB
        mov     edx, TY_INT
        call    ir_inst_new
        BUILT
        mov     M_RES, eax
        mov     ecx, IRK_CONST
        mov     edx, M_ZERO
        call    ir_operand
        BUILT
        mov     ecx, M_KIND
        mov     edx, M_IDX
        call    ir_operand
        BUILT
        mov     r8d, M_RES
        mov     edx, IRK_VALUE
        xor     eax, eax
.out:
        leave
        ret
.type:
        REJECT  LOW_TYPE
.build:
        REJECT  LOW_BUILD

; lower_not(rcx = N_UNOP) -> eax, edx, r8d as lower_expr. `!a` is `a == false`;
; unary minus goes to lower_neg.
lower_not:
        cmp     dword [rcx+NA_OP], TT_MINUS
        je      lower_neg
        PROLOG  48
%define N_NODE  qword [rbp-8]
%define N_KIND  dword [rbp-16]
%define N_IDX   dword [rbp-24]
%define N_FALSE dword [rbp-32]
        mov     N_NODE, rcx
        cmp     dword [rcx+NA_OP], TT_BANG
        jne     .unsupported
        cmp     dword [rcx+NA_TTYPE], TY_BOOL
        jne     .type
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_TTYPE], TY_BOOL
        jne     .type
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     N_KIND, edx
        mov     N_IDX, r8d
        mov     ecx, TY_BOOL
        xor     edx, edx
        call    ir_const_new
        BUILT
        mov     N_FALSE, eax
        mov     rcx, N_NODE
        call    position
        mov     ecx, IROP_CMPEQ
        mov     edx, TY_BOOL
        call    ir_inst_new
        BUILT
        xchg    eax, N_KIND             ; N_KIND now holds the result
        mov     ecx, eax
        mov     edx, N_IDX
        call    ir_operand
        BUILT
        mov     ecx, IRK_CONST
        mov     edx, N_FALSE
        call    ir_operand
        BUILT
        mov     r8d, N_KIND
        mov     edx, IRK_VALUE
        xor     eax, eax
.out:
        leave
        ret
.unsupported:
        REJECT  LOW_EXPR
.type:
        REJECT  LOW_TYPE
.build:
        REJECT  LOW_BUILD

; lower_call(rcx = N_CALL) -> eax = LOW_OK, edx = IRK_VALUE, r8d = index.
; Arguments are lowered left to right, once each, then the call is emitted.
; Signatures were checked by sema and are checked again by ir_verify.
lower_call:
        PROLOG  160
%define C_NODE  qword [rbp-8]
%define C_FN    dword [rbp-16]
%define C_N     dword [rbp-24]
%define C_ARG   qword [rbp-32]
%define C_INST  dword [rbp-40]
%define C_I     dword [rbp-48]
%define C_VALS  rbp-112                 ; IR_MAX_PARAMS pairs of kind, index
%define C_SAVE  rbp-144                 ; local holding each argument, or -1
        mov     C_NODE, rcx
        call    is_user_call
        test    eax, eax
        jz      .unsupported
        mov     rcx, C_NODE
        mov     ecx, [rcx+NA_TTYPE]
        cmp     ecx, TY_VOID            ; allowed as a statement only
        je      .typed
        call    scalar_type
        test    eax, eax
        jz      .type
.typed:
        mov     rcx, C_NODE
        mov     rcx, [rcx+NA_A]
        mov     rcx, [rcx+NA_A]         ; the callee's name token
        call    find_fn
        cmp     eax, -1
        je      .internal
        mov     C_FN, eax
        mov     rcx, C_NODE
        mov     rax, [rcx+NA_B]
        mov     C_ARG, rax
        mov     C_N, 0
.arg:
        mov     rcx, C_ARG
        test    rcx, rcx
        jz      .emit
        cmp     C_N, IR_MAX_PARAMS
        jae     .unsupported
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     ecx, C_N
        mov     [C_VALS+rcx*8], edx
        mov     [C_VALS+4+rcx*8], r8d
        mov     dword [C_SAVE+rcx*4], -1
        cmp     edx, IRK_VALUE
        jne     .kept
        mov     rcx, C_ARG
        mov     rcx, [rcx+NA_NEXT]
        call    splits_list             ; does a later argument split?
        test    eax, eax
        jz      .kept
        mov     ecx, C_N
        mov     edx, [C_VALS+rcx*8]
        mov     r8d, [C_VALS+4+rcx*8]
        mov     rcx, C_ARG
        call    spill
        BUILT
        mov     ecx, C_N
        mov     [C_SAVE+rcx*4], eax
.kept:
        inc     C_N
        mov     rax, C_ARG
        mov     rax, [rax+NA_NEXT]
        mov     C_ARG, rax
        jmp     .arg
.emit:
        mov     rax, C_NODE             ; bring the saved arguments back
        mov     rax, [rax+NA_B]
        mov     C_ARG, rax
        mov     C_I, 0
.back:
        mov     eax, C_I
        cmp     eax, C_N
        jae     .call
        mov     edx, [C_SAVE+rax*4]
        cmp     edx, -1
        je      .there
        mov     rcx, C_ARG
        call    reload
        BUILT
        mov     ecx, C_I
        mov     [C_VALS+4+rcx*8], eax
.there:
        mov     rax, C_ARG
        mov     rax, [rax+NA_NEXT]
        mov     C_ARG, rax
        inc     C_I
        jmp     .back
.call:
        mov     rcx, C_NODE
        call    position
        mov     ecx, IROP_CALL
        mov     rdx, C_NODE
        mov     edx, [rdx+NA_TTYPE]
        call    ir_inst_new
        BUILT
        mov     C_INST, eax
        mov     ecx, IRK_FUNC
        mov     edx, C_FN
        call    ir_operand
        BUILT
        mov     C_I, 0
.operand:
        mov     eax, C_I
        cmp     eax, C_N
        jae     .done
        mov     ecx, [C_VALS+rax*8]
        mov     edx, [C_VALS+4+rax*8]
        call    ir_operand
        BUILT
        inc     C_I
        jmp     .operand
.done:
        mov     r8d, C_INST
        mov     edx, IRK_VALUE
        xor     eax, eax
.out:
        leave
        ret
.unsupported:
        REJECT  LOW_EXPR
.type:
        REJECT  LOW_TYPE
.internal:
        REJECT  LOW_INTERNAL
.build:
        REJECT  LOW_BUILD

; declare_fn(rcx = N_FN) -> eax = LOW_OK or a code. Only the signature, as
; written: lower_fn rejects what is not scalar, in program order.
declare_fn:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     edx, [rcx+NA_LEN]
        mov     r8d, [rcx+NA_D]
        mov     rcx, [rcx+NA_A]
        call    ir_func_new
        BUILT
        mov     [rbp-16], eax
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
        xor     eax, eax
        leave
        ret
.build:
        REJECT  LOW_BUILD

; ---------------------------------------------------------------------------
; store_local(ecx = local, edx = value kind, r8d = value index, r9 = node)
;   -> eax = LOW_OK or a code
; ---------------------------------------------------------------------------
store_local:
        PROLOG  64
        mov     [rbp-8], r9
        mov     [rbp-16], ecx
        mov     [rbp-24], edx
        mov     [rbp-32], r8d
        mov     rcx, r9
        call    position
        mov     ecx, IROP_STORE
        mov     edx, TY_VOID
        call    ir_inst_new
        BUILT
        mov     ecx, IRK_LOCAL
        mov     edx, [rbp-16]
        call    ir_operand
        BUILT
        mov     ecx, [rbp-24]
        mov     edx, [rbp-32]
        call    ir_operand
        BUILT
        xor     eax, eax
        leave
        ret
.build:
        REJECT  LOW_BUILD

; ---------------------------------------------------------------------------
; lower_stmt(rcx = node) -> eax = LOW_OK or a code
; emit_ret_void(rcx = node) -> eax = -1 on failure. `ret` without an operand,
; in a Void function only.
emit_ret_void:
        PROLOG  32
        call    position
        mov     ecx, IROP_RET
        mov     edx, TY_VOID
        call    ir_inst_new
        cmp     eax, -1
        je      .done
        mov     dword [irl_open], 0
        xor     eax, eax
.done:
        leave
        ret

; ---------------------------------------------------------------------------
lower_stmt:
        PROLOG  96
%define S_NODE  qword [rbp-8]
%define S_KIND  dword [rbp-16]
%define S_IDX   dword [rbp-24]
%define S_LOCAL dword [rbp-32]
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
        cmp     eax, N_BREAK
        je      .jump
        cmp     eax, N_CONTINUE
        je      .jump
.unsupported:
        REJECT  LOW_STMT

.decl:
        mov     ecx, [rcx+NA_TTYPE]
        call    scalar_type
        test    eax, eax
        jz      .type
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_C]
        test    rcx, rcx
        jz      .unsupported            ; no initialiser
        mov     rax, S_NODE
        mov     eax, [rax+NA_TTYPE]
        cmp     [rcx+NA_TTYPE], eax
        jne     .type
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     S_KIND, edx
        mov     S_IDX, r8d
        mov     rcx, S_NODE
        mov     ecx, [rcx+NA_TTYPE]
        call    ir_local_new
        BUILT
        mov     S_LOCAL, eax
        inc     dword [irl_nlocals]
        mov     rcx, S_NODE
        mov     edx, S_LOCAL
        call    bind
        test    eax, eax
        jnz     .internal
        mov     ecx, S_LOCAL
        jmp     .store

.expr:                                  ; `local = value;` or a call
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .unsupported
        cmp     dword [rcx+NA_KIND], N_CALL
        je      .discard
        cmp     dword [rcx+NA_KIND], N_ASSIGN
        jne     .unsupported
        cmp     dword [rcx+NA_OP], TT_ASSIGN
        jne     .unsupported
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .unsupported
        test    dword [rax+NA_FLAGS], FL_GLOBAL | FL_BYREF
        jnz     .unsupported
        mov     rcx, [rcx+NA_B]
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     S_KIND, edx
        mov     S_IDX, r8d
        mov     rax, S_NODE
        mov     rax, [rax+NA_A]
        mov     rcx, [rax+NA_A]         ; the target
        mov     rdx, [rax+NA_B]
        mov     eax, [rcx+NA_TTYPE]
        cmp     [rdx+NA_TTYPE], eax
        jne     .type
        call    lookup
        cmp     eax, -1
        je      .internal
        mov     ecx, eax
.store:
        mov     edx, S_KIND
        mov     r8d, S_IDX
        mov     r9, S_NODE
        call    store_local
.out:
        leave
        ret

.discard:                               ; the result of a call statement is unused
        call    is_user_call
        test    eax, eax
        jz      .unsupported
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        call    lower_call
        leave
        ret

.ret:
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .ret_empty
        cmp     dword [irl_ret], TY_VOID
        je      .type                   ; a Void function returns no value
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     S_KIND, edx
        mov     S_IDX, r8d
        mov     rcx, S_NODE
        call    position
        mov     ecx, IROP_RET
        mov     edx, TY_VOID
        call    ir_inst_new
        BUILT
        mov     ecx, S_KIND
        mov     edx, S_IDX
        call    ir_operand
        BUILT
        mov     dword [irl_open], 0
        xor     eax, eax
        leave
        ret
.ret_empty:
        cmp     dword [irl_ret], TY_VOID
        jne     .type
        mov     rcx, S_NODE
        call    emit_ret_void
        BUILT
        leave
        ret
.if:
        call    lower_if
        leave
        ret
.while:
        call    lower_while
        leave
        ret
.jump:
        call    lower_jump
        leave
        ret
.type:
        REJECT  LOW_TYPE
.internal:
        REJECT  LOW_INTERNAL
.build:
        REJECT  LOW_BUILD

; ---------------------------------------------------------------------------
; Basic blocks. The builder appends to the newest block only, so a block is
; created when its first instruction is due, and a branch to a block that does
; not exist yet is emitted with a placeholder and patched afterwards. irl_open
; is 1 while the newest block has no terminator. A placeholder that was never
; patched is -1, which ir_verify rejects.
; ---------------------------------------------------------------------------

; new_block() -> eax = index within the function, or -1
new_block:
        PROLOG  32
        call    ir_block_new
        cmp     eax, -1
        je      .done
        mov     dword [irl_open], 1
.done:
        leave
        ret

; emit_br(rcx = node, edx = target) -> eax = the target's operand number, or -1
emit_br:
        PROLOG  48
        mov     [rbp-8], edx
        call    position
        mov     ecx, IROP_BR
        mov     edx, TY_VOID
        call    ir_inst_new
        cmp     eax, -1
        je      .done
        mov     ecx, IRK_BLOCK
        mov     edx, [rbp-8]
        call    ir_operand
        cmp     eax, -1
        je      .done
        mov     dword [irl_open], 0
        mov     eax, [ir_nopnds]
        dec     eax
.done:
        leave
        ret

; lower_cbr(rcx = node whose NA_A is the condition) -> eax = LOW_OK or a code,
;   r8d = operand number of the true target; the false target is r8d + 1
lower_cbr:
        PROLOG  48
        mov     [rbp-8], rcx
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .expr
        cmp     dword [rcx+NA_TTYPE], TY_BOOL
        jne     .type
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     rcx, [rbp-8]
        call    emit_cbr
        BUILT
        mov     r8d, eax
        xor     eax, eax
.out:
        leave
        ret
.expr:
        REJECT  LOW_EXPR
.type:
        REJECT  LOW_TYPE
.build:
        REJECT  LOW_BUILD

; lower_body(rcx = body of a function, if or while; 0 = empty) -> eax
lower_body:
        PROLOG  32
        test    rcx, rcx
        jz      .empty
        cmp     dword [rcx+NA_KIND], N_BLOCK
        jne     .one
        mov     rcx, [rcx+NA_A]
        call    lower_list
        leave
        ret
.one:
        call    lower_stmt
        leave
        ret
.empty:
        xor     eax, eax
        leave
        ret

; lower_list(rcx = first statement) -> eax. Nothing may follow a terminator.
lower_list:
        PROLOG  48
        mov     [rbp-8], rcx
.stmt:
        mov     rcx, [rbp-8]
        test    rcx, rcx
        jz      .done
        cmp     dword [irl_open], 0
        je      .unreachable
        call    lower_stmt
        test    eax, eax
        jnz     .out
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        mov     [rbp-8], rax
        jmp     .stmt
.done:
        xor     eax, eax
.out:
        leave
        ret
.unreachable:
        REJECT  LOW_UNREACHABLE

; lower_if(rcx = N_IF) -> eax. Blocks: then, [else], [merge]. The merge block
; exists only when some path reaches it.
lower_if:
        PROLOG  96
%define I_NODE  qword [rbp-8]
%define I_THEN  dword [rbp-16]          ; placeholders of the cbr
%define I_ELSE  dword [rbp-24]
%define I_M1    dword [rbp-32]          ; placeholders that lead to the merge
%define I_M2    dword [rbp-40]
%define I_BLK   dword [rbp-48]
        mov     I_NODE, rcx
        mov     I_M1, -1
        mov     I_M2, -1
        call    lower_cbr
        test    eax, eax
        jnz     .out
        mov     I_THEN, r8d
        inc     r8d
        mov     I_ELSE, r8d

        call    new_block
        BUILT
        mov     edx, eax
        mov     ecx, I_THEN
        call    ir_patch
        BUILT
        mov     rcx, I_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_body
        test    eax, eax
        jnz     .out
        cmp     dword [irl_open], 0
        je      .else
        mov     rcx, I_NODE
        mov     edx, -1
        call    emit_br
        BUILT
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
        BUILT
        mov     edx, eax
        mov     ecx, I_ELSE
        call    ir_patch
        BUILT
        mov     rcx, I_NODE
        mov     rcx, [rcx+NA_C]
        call    lower_body
        test    eax, eax
        jnz     .out
        cmp     dword [irl_open], 0
        je      .merge
        mov     rcx, I_NODE
        mov     edx, -1
        call    emit_br
        BUILT
        mov     I_M2, eax
.merge:
        cmp     I_M1, -1
        jne     .make
        cmp     I_M2, -1
        je      .closed                 ; both branches ended: nothing follows
.make:
        call    new_block
        BUILT
        mov     I_BLK, eax
        cmp     I_M1, -1
        je      .second
        mov     ecx, I_M1
        mov     edx, I_BLK
        call    ir_patch
        BUILT
.second:
        cmp     I_M2, -1
        je      .closed
        mov     ecx, I_M2
        mov     edx, I_BLK
        call    ir_patch
        BUILT
.closed:
        xor     eax, eax
.out:
        leave
        ret
.build:
        REJECT  LOW_BUILD

; lower_while(rcx = N_WHILE) -> eax. Blocks: condition, body, exit.
; The loop context is (loop_depth, loop_cond, loop_breaks); each frame keeps
; its parent's. loop_breaks heads a chain of unpatched `break` targets, linked
; through the placeholder operands themselves.
lower_while:
        PROLOG  96
%define W_NODE   qword [rbp-8]
%define W_TRUE   dword [rbp-16]
%define W_PCOND  dword [rbp-24]         ; the parent's context
%define W_PBRK   dword [rbp-32]
%define W_COND   dword [rbp-40]
%define W_LINK   dword [rbp-48]
%define W_EXIT   dword [rbp-56]
        mov     W_NODE, rcx
        mov     edx, -1
        call    emit_br
        BUILT
        mov     W_LINK, eax
        call    new_block
        BUILT
        mov     W_COND, eax
        mov     ecx, W_LINK
        mov     edx, eax
        call    ir_patch
        BUILT
        mov     rcx, W_NODE
        call    lower_cbr
        test    eax, eax
        jnz     .out
        mov     W_TRUE, r8d

        call    new_block
        BUILT
        mov     edx, eax
        mov     ecx, W_TRUE
        call    ir_patch
        BUILT
        mov     eax, [loop_cond]
        mov     W_PCOND, eax
        mov     eax, [loop_breaks]
        mov     W_PBRK, eax
        mov     eax, W_COND
        mov     [loop_cond], eax
        mov     dword [loop_breaks], -1
        inc     dword [loop_depth]
        mov     rcx, W_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_body
        test    eax, eax
        jnz     .out                    ; the next function resets the context
        dec     dword [loop_depth]
        cmp     dword [irl_open], 0
        je      .exit
        mov     rcx, W_NODE
        mov     edx, W_COND
        call    emit_br                 ; the back edge
        BUILT
.exit:
        call    new_block
        BUILT
        mov     W_EXIT, eax
        mov     ecx, W_TRUE
        inc     ecx
        mov     edx, eax
        call    ir_patch
        BUILT
        mov     eax, [loop_breaks]
.break:
        cmp     eax, -1
        je      .restore
        lea     rdx, [ir_opnds]
        mov     ecx, eax
        mov     eax, [rdx+rcx*IRO_SIZE+IRO_INDEX]
        mov     W_LINK, eax             ; the next in the chain
        mov     edx, W_EXIT
        call    ir_patch
        BUILT
        mov     eax, W_LINK
        jmp     .break
.restore:
        mov     eax, W_PCOND
        mov     [loop_cond], eax
        mov     eax, W_PBRK
        mov     [loop_breaks], eax
        xor     eax, eax
.out:
        leave
        ret
.build:
        REJECT  LOW_BUILD

; lower_jump(rcx = N_BREAK or N_CONTINUE) -> eax
lower_jump:
        PROLOG  48
        mov     [rbp-8], rcx
        cmp     dword [loop_depth], 0
        je      .outside
        cmp     dword [rcx+NA_KIND], N_CONTINUE
        je      .continue
        mov     edx, [loop_breaks]
        call    emit_br
        BUILT
        mov     [loop_breaks], eax
        xor     eax, eax
        leave
        ret
.continue:
        mov     edx, [loop_cond]
        call    emit_br
        BUILT
        xor     eax, eax
        leave
        ret
.outside:
        REJECT  LOW_LOOP
.build:
        REJECT  LOW_BUILD

; ---------------------------------------------------------------------------
; lower_fn(rcx = N_FN node, edx = function index) -> eax = LOW_OK or a code
;   Declares the function and builds its blocks.
; ---------------------------------------------------------------------------
lower_fn:
        PROLOG  96
%define F_NODE  qword [rbp-8]
%define F_INDEX dword [rbp-16]
%define F_CUR   qword [rbp-24]
%define F_SEEN  dword [rbp-32]          ; a `return` was lowered
%define F_PNUM  dword [rbp-40]
        mov     F_NODE, rcx
        mov     F_INDEX, edx
        mov     dword [loop_depth], 0
        mov     dword [loop_cond], -1
        mov     dword [loop_breaks], -1

        lea     rdi, [vmap]             ; rdi is restored by irl_lower
        xor     eax, eax
        mov     ecx, MAX_VARS
        rep     stosd

        mov     rcx, F_NODE
        mov     ecx, [rcx+NA_D]
        mov     [irl_ret], ecx
        cmp     ecx, TY_VOID
        je      .ret_typed
        call    scalar_type
        test    eax, eax
        jz      .type
.ret_typed:

        mov     rax, F_NODE
        mov     rax, [rax+NA_B]
        mov     F_CUR, rax
        mov     F_PNUM, 0
.param:
        mov     rcx, F_CUR
        test    rcx, rcx
        jz      .params_done
        mov     ecx, [rcx+NA_TTYPE]
        call    scalar_type
        test    eax, eax
        jz      .param_type
        mov     rcx, F_CUR              ; parameter n is local n
        mov     edx, F_PNUM
        call    bind
        test    eax, eax
        jnz     .internal
        inc     F_PNUM
        mov     rax, F_CUR
        mov     rax, [rax+NA_NEXT]
        mov     F_CUR, rax
        jmp     .param
.params_done:
        mov     eax, F_PNUM
        mov     [irl_nlocals], eax
        mov     ecx, F_INDEX
        call    ir_body_begin
        BUILT
        call    new_block
        BUILT

        mov     rax, F_NODE
        mov     rcx, [rax+NA_C]         ; the body block
        call    lower_body
        test    eax, eax
        jnz     .out
        cmp     dword [irl_open], 0     ; a path reaches the end of the function
        je      .done
        cmp     dword [irl_ret], TY_VOID
        jne     .noreturn
        mov     rcx, F_NODE             ; falling off the end of a Void function returns
        call    emit_ret_void
        BUILT
.done:
        xor     eax, eax
.out:
        leave
        ret
.noreturn:
        mov     ecx, LOW_NORETURN
        mov     rdx, F_NODE
        call    irl_fail
        leave
        ret
.param_type:
        mov     ecx, LOW_TYPE
        mov     rdx, F_CUR
        call    irl_fail
        leave
        ret
.type:
        REJECT  LOW_TYPE
.internal:
        REJECT  LOW_INTERNAL
.build:
        REJECT  LOW_BUILD

; ---------------------------------------------------------------------------
; irl_lower(rcx = program node) -> eax = LOW_OK or a code
; ---------------------------------------------------------------------------
irl_lower:
        push    rbp
        mov     rbp, rsp
        push    rdi
        sub     rsp, 56
%define L_CUR   qword [rbp-24]
%define L_INDEX dword [rbp-32]
        mov     [irl_prog], rcx
        mov     rax, [rcx+NA_A]
        mov     L_CUR, rax
        mov     L_INDEX, 0
        mov     dword [irl_code], LOW_OK
        mov     dword [irl_err_line], 0
        mov     dword [irl_err_col], 0
        call    ir_reset

        ; every signature first, so a call may refer forward
.declare:
        mov     rax, L_CUR
        test    rax, rax
        jz      .declared
        cmp     dword [rax+NA_KIND], N_FN
        jne     .declare_next
        mov     rcx, rax
        call    declare_fn
        test    eax, eax
        jnz     .fail
.declare_next:
        mov     rax, L_CUR
        mov     rax, [rax+NA_NEXT]
        mov     L_CUR, rax
        jmp     .declare
.declared:
        mov     rax, [irl_prog]
        mov     rax, [rax+NA_A]
        mov     L_CUR, rax
.item:
        mov     rcx, L_CUR
        test    rcx, rcx
        jz      .verify
        cmp     dword [rcx+NA_KIND], N_FN
        jne     .bad_item
        mov     edx, L_INDEX
        call    lower_fn
        test    eax, eax
        jnz     .fail
        inc     L_INDEX
        mov     rax, L_CUR
        mov     rax, [rax+NA_NEXT]
        mov     L_CUR, rax
        jmp     .item
.bad_item:
        mov     rdx, rcx
        mov     ecx, LOW_ITEM
        call    irl_fail
        jmp     .fail
.verify:
        call    ir_verify
        test    eax, eax
        jz      .done
        mov     ecx, LOW_VERIFY
        xor     edx, edx
        call    irl_fail
.fail:
        ; no partial module survives, and the empty one must not verify either
        call    ir_reset
        mov     dword [ir_status], IRE_BUILD
        mov     eax, [irl_code]
.done:
        add     rsp, 56
        pop     rdi
        pop     rbp
        ret
