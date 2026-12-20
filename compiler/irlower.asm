; ============================================================================
;  compiler/irlower.asm -- lower an analysed AST to the typed IR (scalar subset)
;
;  irl_lower(rcx = program node) -> eax = LOW_OK or a LOW_* code, with the
;  place in irl_err_line / irl_err_col. The tree must have passed sema_run
;  without errors; it is only read. Anything outside the subset is rejected:
;  on failure the module is left empty with ir_status set, so ir_verify can
;  never accept it. Not part of astra.exe.
;
;  Subset: functions of up to four Int/Bool parameters returning Int or Bool;
;  a straight-line body of initialised Int/Bool declarations, `x = e;` on
;  locals and a final `return e;`; expressions of literals, locals, + - * == <.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"
%include "irlower.inc"

extern ir_reset, ir_func_new, ir_func_param, ir_const_new, ir_body_begin
extern ir_local_new, ir_block_new, ir_inst_new, ir_operand, ir_verify
extern ir_status, ir_line, ir_col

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

section .data
align 8
names:  dq n_ok, n_item, n_type, n_stmt, n_expr, n_noret, n_unreach
        dq n_build, n_verify, n_internal

section .bss
irl_err_line:   resd 1
irl_err_col:    resd 1
irl_code:       resd 1          ; first failure, LOW_OK while none
irl_nlocals:    resd 1          ; locals of the function being lowered
vmap:           resd MAX_VARS   ; NA_VID -> IR local index + 1, 0 = not mapped

section .text

; irl_error_name(ecx = code) -> rax = name
irl_error_name:
        mov     eax, LOW_INTERNAL
        cmp     ecx, LOW_INTERNAL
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

.binop:
        mov     eax, [rcx+NA_OP]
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
        mov     E_OP, IROP_CMPLT
        cmp     eax, TT_LT
        jne     .unsupported
.operands:
        ; both operand types must be Int; `==` also takes two Bools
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
        mov     rcx, E_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_expr
        test    eax, eax
        jnz     .out
        mov     E_BKIND, edx
        mov     E_BIDX, r8d
        mov     rcx, E_NODE
        call    position
        mov     ecx, E_OP
        mov     edx, E_TYPE
        call    ir_inst_new
        BUILT
        mov     E_TYPE, eax             ; now the instruction's index
        mov     ecx, E_AKIND
        mov     edx, E_AIDX
        call    ir_operand
        BUILT
        mov     ecx, E_BKIND
        mov     edx, E_BIDX
        call    ir_operand
        BUILT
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

.expr:                                  ; only `local = value;`
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .unsupported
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

.ret:
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .unsupported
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
        xor     eax, eax
        leave
        ret
.type:
        REJECT  LOW_TYPE
.internal:
        REJECT  LOW_INTERNAL
.build:
        REJECT  LOW_BUILD

; ---------------------------------------------------------------------------
; lower_fn(rcx = N_FN node, edx = function index) -> eax = LOW_OK or a code
;   Declares the function and builds its single block.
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

        lea     rdi, [vmap]             ; rdi is restored by irl_lower
        xor     eax, eax
        mov     ecx, MAX_VARS
        rep     stosd

        mov     rcx, F_NODE
        mov     ecx, [rcx+NA_D]
        call    scalar_type
        test    eax, eax
        jz      .type
        mov     rax, F_NODE
        mov     rcx, [rax+NA_A]
        mov     edx, [rax+NA_LEN]
        mov     r8d, [rax+NA_D]
        call    ir_func_new
        BUILT
        cmp     eax, F_INDEX
        jne     .internal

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
        mov     ecx, F_INDEX
        mov     rdx, F_CUR
        mov     edx, [rdx+NA_TTYPE]
        call    ir_func_param
        BUILT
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
        call    ir_block_new
        BUILT

        mov     rax, F_NODE
        mov     rax, [rax+NA_C]         ; the body block
        test    rax, rax
        jz      .noreturn
        mov     rax, [rax+NA_A]
        mov     F_CUR, rax
        mov     F_SEEN, 0
.stmt:
        mov     rcx, F_CUR
        test    rcx, rcx
        jz      .body_done
        cmp     F_SEEN, 0
        jne     .unreachable
        call    lower_stmt
        test    eax, eax
        jnz     .out
        mov     rax, F_CUR
        cmp     dword [rax+NA_KIND], N_RETURN
        jne     .next
        mov     F_SEEN, 1
.next:
        mov     rax, [rax+NA_NEXT]
        mov     F_CUR, rax
        jmp     .stmt
.body_done:
        cmp     F_SEEN, 0
        je      .noreturn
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
.unreachable:
        mov     ecx, LOW_UNREACHABLE
        mov     rdx, F_CUR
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
        mov     rax, [rcx+NA_A]
        mov     L_CUR, rax
        mov     L_INDEX, 0
        mov     dword [irl_code], LOW_OK
        mov     dword [irl_err_line], 0
        mov     dword [irl_err_col], 0
        call    ir_reset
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
