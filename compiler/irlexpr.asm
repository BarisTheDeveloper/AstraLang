; ============================================================================
;  compiler/irlexpr.asm -- expression lowering (used by irlower.asm)
;
;  A value is one qword: operand kind in the high dword, index in the low one.
;  Scalars (Int, Float, Bool, Char, String, Ptr) are values. A struct or array
;  expression lowers to its address, a value of type Ptr[T].
;
;  Values do not cross blocks, and `&&` / `||` start new ones. A value that has
;  to survive the lowering of another expression is held in a temporary local
;  while that expression splits (hold / release).
;
;  Order of evaluation follows the backend: left operand before right;
;  arguments left to right; plain assignment evaluates the value, then the
;  target's address; compound assignment evaluates the right side, then the
;  target's address (once); an aggregate argument is copied when evaluated.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"
%include "irlower.inc"

extern ir_const_new, ir_const_str, ir_local_new, ir_inst_new, ir_exact, ir_operand, ir_patch
extern ir_line, ir_col, ir_funcs
extern irl_fail, irl_build_fail, vmap, find_item
extern new_block, emit_br, emit_cbr

global lower_expr, lower_value, lower_call, lower_place, position
global emit, emit_opn, emit_value, zero_const
global new_local, store_place, addr_of, type_is_agg, emit_copy

; binary operators: token, opcode, form for Int (or any), form for Float
%define CF_SWAP 1                       ; emit the operands right then left
%define CF_NOT  2                       ; negate the comparison
%define CF_LE   4                       ; use cmple

section .rdata
empty_str: db 0

binops:
        db TT_PLUS, IROP_ADD, 0, 0
        db TT_MINUS, IROP_SUB, 0, 0
        db TT_STAR, IROP_MUL, 0, 0
        db TT_SLASH, IROP_DIV, 0, 0
        db TT_PERCENT, IROP_MOD, 0, 0
        db TT_AMP, IROP_AND, 0, 0
        db TT_PIPE, IROP_OR, 0, 0
        db TT_CARET, IROP_XOR, 0, 0
        db TT_SHL, IROP_SHL, 0, 0
        db TT_SHR, IROP_SHR, 0, 0
        db TT_EQ, IROP_CMPEQ, 0, 0
        db TT_SEQ, IROP_CMPEQ, 0, 0
        db TT_NE, IROP_CMPEQ, CF_NOT, CF_NOT
        db TT_SNE, IROP_CMPEQ, CF_NOT, CF_NOT
        db TT_LT, IROP_CMPLT, 0, 0
        db TT_GT, IROP_CMPLT, CF_SWAP, CF_SWAP
        ; `!(a < b)` is not `a >= b` when a NaN is involved
        db TT_GE, IROP_CMPLT, CF_NOT, CF_LE | CF_SWAP
        db TT_LE, IROP_CMPLT, CF_SWAP | CF_NOT, CF_LE
        ; compound assignments share the opcodes
        db TT_PLUSEQ, IROP_ADD, 0, 0
        db TT_MINUSEQ, IROP_SUB, 0, 0
        db TT_STAREQ, IROP_MUL, 0, 0
        db TT_SLASHEQ, IROP_DIV, 0, 0
        db TT_AMPEQ, IROP_AND, 0, 0
        db TT_PIPEEQ, IROP_OR, 0, 0
        db TT_CARETEQ, IROP_XOR, 0, 0
        db TT_SHLEQ, IROP_SHL, 0, 0
        db TT_SHREQ, IROP_SHR, 0, 0
        db 0, 0, 0, 0

section .bss
val_types:      resd IR_MAX_INSTS       ; type of each instruction, per function
loc_types:      resd IR_MAX_FNLOCALS    ; type of each local, per function

section .text

; position(rcx = node): where the next instructions come from
position:
        mov     eax, [rcx+NA_LINE]
        mov     [ir_line], eax
        mov     eax, [rcx+NA_COL]
        mov     [ir_col], eax
        ret

; emit(ecx = opcode, edx = type, r8 = node) -> eax = instruction index
emit:
        PROLOG  64
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     rcx, r8
        call    position
        mov     ecx, [rbp-8]
        mov     edx, [rbp-16]
        call    ir_inst_new
        BUILT
        mov     ecx, [rbp-16]
        lea     rdx, [val_types]
        mov     [rdx+rax*4], ecx
        leave
        ret

; emit_opn(ecx = kind, edx = index): an operand of the last instruction
emit_opn:
        PROLOG  48
        call    ir_operand
        BUILT
        leave
        ret

; emit_value(rcx = value)
emit_value:
        mov     edx, ecx
        shr     rcx, 32
        cmp     ecx, IRK_HELD           ; a held value was never released
        jne     emit_opn
        mov     ecx, LOW_INTERNAL
        xor     edx, edx
        jmp     irl_fail

; const_of(ecx = type, rdx = bits) -> rax = value
const_of:
        PROLOG  48
        call    ir_const_new
        BUILT
        mov     edx, eax
        mov     rax, IRK_CONST << 32
        or      rax, rdx
        leave
        ret

; const_int(rcx = value) -> rax = an Int constant
const_int:
        mov     rdx, rcx
        mov     ecx, TY_INT
        jmp     const_of

; const_string(rcx = bytes, edx = length) -> rax = value
const_string:
        PROLOG  48
        call    ir_const_str
        BUILT
        mov     edx, eax
        mov     rax, IRK_CONST << 32
        or      rax, rdx
        leave
        ret

; zero_const(ecx = scalar type) -> rax = what an uninitialised variable holds
zero_const:
        cmp     ecx, TY_STRING
        je      .string
        xor     edx, edx
        jmp     const_of
.string:
        lea     rcx, [empty_str]
        xor     edx, edx
        jmp     const_string

; type_is_agg(ecx = type) -> eax = 1 for a struct or array
type_is_agg:
        PROLOG  48
        call    ty_kind
        xor     ecx, ecx
        cmp     eax, TY_STRUCT
        je      .yes
        cmp     eax, TY_ARRAY
        jne     .done
.yes:
        mov     ecx, 1
.done:
        mov     eax, ecx
        leave
        ret

; pointer_to(ecx = type) -> eax = Ptr[type]
pointer_to:
        PROLOG  48
        call    ty_ptr
        cmp     eax, TY_ERROR           ; the type table is full
        je      irl_build_fail
        leave
        ret

; new_local(ecx = type) -> eax = a new local of the current function
new_local:
        PROLOG  48
        mov     [rbp-8], ecx
        call    ir_local_new
        BUILT
        mov     ecx, [rbp-8]
        lea     rdx, [loc_types]
        mov     [rdx+rax*4], ecx
        leave
        ret

; load_place(ecx = kind, edx = index, r8d = type, r9 = node) -> rax = value
load_place:
        PROLOG  64
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     ecx, IROP_LOAD
        mov     edx, r8d
        mov     r8, r9
        call    emit
        mov     [rbp-24], eax
        mov     ecx, [rbp-8]
        mov     edx, [rbp-16]
        call    emit_opn
        mov     edx, [rbp-24]
        mov     rax, IRK_VALUE << 32
        or      rax, rdx
        leave
        ret

; store_place(ecx = kind, edx = index, r8 = value, r9 = node)
store_place:
        PROLOG  64
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     [rbp-24], r8
        mov     ecx, IROP_STORE
        mov     edx, TY_VOID
        mov     r8, r9
        call    emit
        mov     ecx, [rbp-8]
        mov     edx, [rbp-16]
        call    emit_opn
        mov     rcx, [rbp-24]
        call    emit_value
        leave
        ret

; inst1(ecx = opcode, edx = result type, r8 = node, r9 = value) -> rax = value
inst1:
        PROLOG  64
        mov     [rbp-8], r9
        call    emit
        mov     [rbp-16], eax
        mov     rcx, [rbp-8]
        call    emit_value
        mov     edx, [rbp-16]
        mov     rax, IRK_VALUE << 32
        or      rax, rdx
        leave
        ret

; inst2(ecx = opcode, edx = result type, r8 = node, r9 = first value,
;       stack = second value) -> rax = value. Called through INST2.
inst2:
        PROLOG  64
        mov     [rbp-8], r9
        call    emit
        mov     [rbp-16], eax
        mov     rcx, [rbp-8]
        call    emit_value
        mov     rcx, [rbp+16]
        call    emit_value
        mov     edx, [rbp-16]
        mov     rax, IRK_VALUE << 32
        or      rax, rdx
        leave
        ret

%macro INST2 1                          ; %1 = the second value
        mov     rax, %1
        sub     rsp, 16
        mov     [rsp], rax
        call    inst2
        add     rsp, 16
%endmacro

; addr_of(ecx = kind, edx = index, r8d = type, r9 = node) -> rax = its address
addr_of:
        PROLOG  80
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     [rbp-24], r9
        mov     ecx, r8d
        call    pointer_to
        mov     edx, eax
        mov     ecx, IROP_ADDR
        mov     r8, [rbp-24]
        call    emit
        mov     [rbp-32], eax
        mov     ecx, [rbp-8]
        mov     edx, [rbp-16]
        call    emit_opn
        mov     edx, [rbp-32]
        mov     rax, IRK_VALUE << 32
        or      rax, rdx
        leave
        ret

; emit_copy(rcx = destination address, rdx = source address, r8 = node)
emit_copy:
        PROLOG  64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     ecx, IROP_COPY
        mov     edx, TY_VOID
        call    emit
        mov     rcx, [rbp-8]
        call    emit_value
        mov     rcx, [rbp-16]
        call    emit_value
        leave
        ret

; var_place(rcx = N_IDENT or N_VARDECL) -> eax = IRK_LOCAL or IRK_GLOBAL,
; edx = index
var_place:
        PROLOG  48
        mov     [rbp-8], rcx
        test    dword [rcx+NA_FLAGS], FL_GLOBAL
        jnz     .global
        mov     eax, [rcx+NA_VID]
        cmp     eax, MAX_VIDS
        jae     .internal
        lea     rdx, [vmap]
        mov     edx, [rdx+rax*4]
        dec     edx
        js      .internal
        mov     eax, IRK_LOCAL
        leave
        ret
.global:
        mov     rcx, [rcx+NA_A]         ; the name token
        mov     edx, N_VARDECL
        call    find_item
        cmp     eax, -1
        je      .internal
        mov     edx, eax
        mov     eax, IRK_GLOBAL
        leave
        ret
.internal:
        FAIL_AT LOW_INTERNAL, [rbp-8]

; ---------------------------------------------------------------------------
; splits(rcx = expression or 0) -> eax = 1 if lowering it starts a new block
; ---------------------------------------------------------------------------
splits:
        PROLOG  48
        mov     [rbp-8], rcx
        xor     eax, eax
        test    rcx, rcx
        jz      .done
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_BINOP
        je      .binop
        cmp     eax, N_INDEX
        je      .two
        cmp     eax, N_ASSIGN
        je      .two
        cmp     eax, N_UNOP
        je      .one
        cmp     eax, N_MEMBER
        je      .one
        cmp     eax, N_DEREF
        je      .one
        cmp     eax, N_ADDR
        je      .one
        cmp     eax, N_INCDEC
        je      .one
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_ARRAY
        je      .call
        xor     eax, eax
        jmp     .done
.binop:
        mov     eax, 1
        cmp     dword [rcx+NA_OP], TT_ANDAND
        je      .done
        cmp     dword [rcx+NA_OP], TT_OROR
        je      .done
.two:
        mov     rcx, [rcx+NA_A]
        call    splits
        test    eax, eax
        jnz     .done
        mov     rcx, [rbp-8]
        mov     rcx, [rcx+NA_B]
        call    splits
        jmp     .done
.one:
        mov     rcx, [rcx+NA_A]
        call    splits
        jmp     .done
.call:
        mov     rcx, [rcx+NA_B]
        call    splits_list
.done:
        leave
        ret

; splits_list(rcx = first argument or 0) -> eax = 1 if any of them splits
splits_list:
        PROLOG  48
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

; spill(rcx = origin node, rdx = value) -> rax = the value, now held in a new
; local. A constant needs no holding.
spill:
        PROLOG  80
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, rdx
        shr     rax, 32
        cmp     eax, IRK_VALUE
        jne     .keep
        mov     eax, edx
        lea     rcx, [val_types]
        mov     ecx, [rcx+rax*4]
        call    new_local
        mov     [rbp-24], eax
        mov     ecx, IRK_LOCAL
        mov     edx, eax
        mov     r8, [rbp-16]
        mov     r9, [rbp-8]
        call    store_place
        mov     edx, [rbp-24]
        mov     rax, IRK_HELD << 32
        or      rax, rdx
        leave
        ret
.keep:
        mov     rax, [rbp-16]
        leave
        ret

; hold(rcx = origin node, rdx = value, r8 = the expression lowered next)
;   -> rax = the value, held if that expression starts a new block
hold:
        PROLOG  64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rcx, r8
        call    splits
        test    eax, eax
        mov     rax, [rbp-16]
        jz      .done
        mov     rcx, [rbp-8]
        mov     rdx, rax
        call    spill
.done:
        leave
        ret

; release(rcx = origin node, rdx = value) -> rax = the value in this block
release:
        PROLOG  48
        mov     rax, rdx
        shr     rax, 32
        cmp     eax, IRK_HELD
        mov     rax, rdx
        jne     .done
        mov     r9, rcx
        mov     eax, edx
        lea     rcx, [loc_types]
        mov     r8d, [rcx+rax*4]
        mov     ecx, IRK_LOCAL
        call    load_place
.done:
        leave
        ret

; lower_value(rcx = node, edx = wanted type) -> rax = value of that type:
; `null` becomes the null of the wanted pointer type, an Int widens to Float
lower_value:
        PROLOG  64
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        test    rcx, rcx
        jz      .unsupported
        cmp     dword [rcx+NA_KIND], N_NULL
        je      .null
        call    lower_expr
        cmp     dword [rbp-16], TY_FLOAT
        jne     .done
        mov     rcx, [rbp-8]
        cmp     dword [rcx+NA_TTYPE], TY_INT
        jne     .done
        mov     r9, rax
        mov     r8, rcx
        mov     ecx, IROP_ITOF
        mov     edx, TY_FLOAT
        call    inst1
.done:
        leave
        ret
.null:
        mov     ecx, edx
        xor     edx, edx
        call    const_of
        leave
        ret
.unsupported:
        FAIL_AT LOW_EXPR, 0

; ---------------------------------------------------------------------------
; lower_place(rcx = an expression with an address) -> rax = the address
; ---------------------------------------------------------------------------
lower_place:
        PROLOG  96
%define P_NODE  qword [rbp-8]
%define P_BASE  qword [rbp-16]
%define P_IDX   qword [rbp-24]
        mov     P_NODE, rcx
        test    rcx, rcx
        jz      .unsupported
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_IDENT
        je      .variable
        cmp     eax, N_VARDECL
        je      .variable
        cmp     eax, N_MEMBER
        je      .member
        cmp     eax, N_INDEX
        je      .index
        cmp     eax, N_DEREF
        je      .deref
        ; a call or assignment of a struct or array already yields an address
        mov     ecx, [rcx+NA_TTYPE]
        call    type_is_agg
        test    eax, eax
        jz      .unsupported
        mov     rcx, P_NODE
        cmp     dword [rcx+NA_KIND], N_CALL
        je      .call
        cmp     dword [rcx+NA_KIND], N_ARRAY
        je      .array
        cmp     dword [rcx+NA_KIND], N_ASSIGN
        jne     .unsupported
        call    lower_assign
        leave
        ret
.array:
        call    lower_array
        leave
        ret
.call:
        call    lower_call
        leave
        ret
.variable:
        call    var_place
        mov     ecx, eax
        mov     rax, P_NODE
        mov     r8d, [rax+NA_TTYPE]
        mov     r9, rax
        call    addr_of
        leave
        ret
.member:
        mov     rcx, [rcx+NA_A]
        call    lower_place
        mov     P_BASE, rax
        mov     rcx, P_NODE
        mov     ecx, [rcx+NA_SLOT]      ; the field's offset
        call    const_int
        mov     P_IDX, rax
        mov     rcx, P_NODE
        mov     ecx, [rcx+NA_TTYPE]
        call    pointer_to
        mov     edx, eax
        mov     ecx, IROP_FIELD
        mov     r8, P_NODE
        mov     r9, P_BASE
        INST2   P_IDX
        leave
        ret
.index:
        mov     rcx, [rcx+NA_A]
        call    lower_place
        mov     rdx, rax
        mov     rcx, P_NODE
        mov     r8, [rcx+NA_B]
        call    hold
        mov     P_BASE, rax
        mov     rcx, P_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_expr
        mov     P_IDX, rax
        mov     rcx, P_NODE
        mov     rdx, P_BASE
        call    release
        mov     P_BASE, rax
        mov     rcx, P_NODE
        mov     ecx, [rcx+NA_TTYPE]
        call    pointer_to
        mov     edx, eax
        mov     ecx, IROP_INDEX
        mov     r8, P_NODE
        mov     r9, P_BASE
        INST2   P_IDX
        leave
        ret
.deref:                                 ; the pointer, checked for null
        mov     rcx, [rcx+NA_A]
        call    lower_expr
        mov     P_BASE, rax
        mov     rcx, P_NODE
        mov     ecx, [rcx+NA_TTYPE]
        call    pointer_to
        mov     edx, eax
        mov     ecx, IROP_NONNULL
        mov     r8, P_NODE
        mov     r9, P_BASE
        call    inst1
        leave
        ret
.unsupported:
        FAIL_AT LOW_EXPR, P_NODE

; ---------------------------------------------------------------------------
; lower_expr(rcx = node) -> rax = value
; ---------------------------------------------------------------------------
lower_expr:
        PROLOG  96
%define E_NODE  qword [rbp-8]
        mov     E_NODE, rcx
        test    rcx, rcx
        jz      .unsupported
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .int
        cmp     eax, N_BOOLLIT
        je      .bool
        cmp     eax, N_CHARLIT
        je      .char
        cmp     eax, N_FLOATLIT
        je      .float
        cmp     eax, N_STRLIT
        je      .string
        cmp     eax, N_NULL
        je      .null
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_BINOP
        je      .binop
        cmp     eax, N_UNOP
        je      .unop
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_ARRAY
        je      .element
        cmp     eax, N_ASSIGN
        je      .assign
        cmp     eax, N_INCDEC
        je      .incdec
        cmp     eax, N_MEMBER
        je      .element
        cmp     eax, N_INDEX
        je      .element
        cmp     eax, N_DEREF
        je      .element
        cmp     eax, N_ADDR
        je      .addr
        cmp     eax, N_NEW
        je      .new
.unsupported:
        FAIL_AT LOW_EXPR, E_NODE

.int:
        mov     rdx, [rcx+NA_A]
        mov     ecx, TY_INT
        jmp     .const
.bool:
        mov     rdx, [rcx+NA_A]
        mov     ecx, TY_BOOL
        jmp     .const
.char:
        mov     rdx, [rcx+NA_A]
        mov     ecx, TY_CHAR
        jmp     .const
.float:
        mov     rdx, [rcx+NA_A]
        mov     ecx, TY_FLOAT
.const:
        call    const_of
        leave
        ret
.string:                                ; the lexer has decoded the escapes
        mov     edx, [rcx+NA_LEN]
        mov     rcx, [rcx+NA_A]
        call    const_string
        leave
        ret
.null:                                  ; with no context: any null pointer
        mov     ecx, TY_INT
        call    pointer_to
        mov     ecx, eax
        xor     edx, edx
        call    const_of
        leave
        ret

.ident:
        mov     ecx, [rcx+NA_TTYPE]
        call    type_is_agg
        test    eax, eax
        mov     rcx, E_NODE
        jnz     .place
        call    var_place
        mov     ecx, eax
        mov     rax, E_NODE
        mov     r8d, [rax+NA_TTYPE]
        mov     r9, rax
        call    load_place
        leave
        ret
.place:
        call    lower_place
        leave
        ret

.element:                               ; field, element, `*p`
        mov     ecx, [rcx+NA_TTYPE]
        call    type_is_agg
        test    eax, eax
        mov     rcx, E_NODE
        jnz     .place
        call    lower_place
        mov     r9, rax
        mov     r8, E_NODE
        mov     ecx, IROP_LDIND
        mov     edx, [r8+NA_TTYPE]
        call    inst1
        leave
        ret

.addr:
        mov     rcx, [rcx+NA_A]
        call    lower_place
        leave
        ret

.new:                                   ; a zeroed block
        mov     r8, rcx
        mov     [rbp-16], r8
        mov     ecx, IROP_NEW
        mov     edx, [r8+NA_TTYPE]
        call    emit
        mov     r8, [rbp-16]
        test    dword [r8+NA_FLAGS], FL_HEAP
        jz      .new_made
        call    ir_exact                ; marks it as one for a variable
.new_made:
        mov     edx, eax
        mov     rax, IRK_VALUE << 32
        or      rax, rdx
        leave
        ret

.call:
        call    lower_call
        leave
        ret
.assign:
        call    lower_assign
        leave
        ret
.incdec:
        call    lower_incdec
        leave
        ret
.unop:
        call    lower_unop
        leave
        ret
.binop:
        cmp     dword [rcx+NA_OP], TT_ANDAND
        je      .logic
        cmp     dword [rcx+NA_OP], TT_OROR
        je      .logic
        call    lower_binop
        leave
        ret
.logic:
        call    lower_logic
        leave
        ret

; find_binop(ecx = token) -> rax = its table row, or 0
find_binop:
        lea     rax, [binops]
.row:
        cmp     byte [rax], 0
        je      .none
        cmp     [rax], cl
        je      .done
        add     rax, 4
        jmp     .row
.none:
        xor     eax, eax
.done:
        ret

; lower_binop(rcx = N_BINOP other than && and ||) -> rax
lower_binop:
        PROLOG  128
%define B_NODE  qword [rbp-8]
%define B_A     qword [rbp-16]
%define B_B     qword [rbp-24]
%define B_OP    dword [rbp-32]
%define B_FORM  dword [rbp-40]
%define B_TYPE  dword [rbp-48]          ; type the operands are brought to
%define B_ROW   qword [rbp-56]
        mov     B_NODE, rcx
        mov     ecx, [rcx+NA_OP]
        call    find_binop
        test    rax, rax
        jz      .unsupported
        mov     B_ROW, rax
        movzx   ecx, byte [rax+1]
        mov     B_OP, ecx

        ; the common operand type
        mov     rcx, B_NODE
        mov     rax, [rcx+NA_A]
        mov     edx, [rax+NA_TTYPE]
        mov     rax, [rcx+NA_B]
        mov     eax, [rax+NA_TTYPE]
        cmp     edx, TY_NULL
        jne     .left_known
        mov     edx, eax
        cmp     edx, TY_NULL
        jne     .typed
        mov     ecx, TY_INT             ; `null == null`
        call    pointer_to
        mov     edx, eax
        jmp     .typed
.left_known:
        cmp     eax, TY_FLOAT
        jne     .typed
        cmp     edx, TY_INT
        jne     .typed
        mov     edx, eax
.typed:
        mov     B_TYPE, edx
        mov     rax, B_ROW
        movzx   ecx, byte [rax+2]
        cmp     edx, TY_FLOAT
        jne     .formed
        movzx   ecx, byte [rax+3]
.formed:
        mov     B_FORM, ecx
        test    ecx, CF_LE
        jz      .operands
        mov     B_OP, IROP_CMPLE
.operands:
        mov     rcx, B_NODE
        mov     rcx, [rcx+NA_A]
        mov     edx, B_TYPE
        call    lower_value
        mov     rdx, rax
        mov     rax, B_NODE
        mov     r8, [rax+NA_B]
        mov     rcx, [rax+NA_A]
        call    hold
        mov     B_A, rax
        mov     rcx, B_NODE
        mov     rcx, [rcx+NA_B]
        mov     edx, B_TYPE
        call    lower_value
        mov     B_B, rax
        mov     rcx, B_NODE
        mov     rcx, [rcx+NA_A]
        mov     rdx, B_A
        call    release
        mov     B_A, rax

        test    B_FORM, CF_SWAP
        jz      .ordered
        mov     rax, B_A
        xchg    rax, B_B
        mov     B_A, rax
.ordered:
        mov     ecx, B_OP
        mov     r8, B_NODE
        mov     edx, [r8+NA_TTYPE]
        mov     r9, B_A
        INST2   B_B
        test    B_FORM, CF_NOT
        jz      .done
        mov     B_A, rax                ; `compare == false`
        mov     ecx, TY_BOOL
        xor     edx, edx
        call    const_of
        mov     B_B, rax
        mov     ecx, IROP_CMPEQ
        mov     edx, TY_BOOL
        mov     r8, B_NODE
        mov     r9, B_A
        INST2   B_B
.done:
        leave
        ret
.unsupported:
        FAIL_AT LOW_EXPR, B_NODE

; lower_unop(rcx = N_UNOP) -> rax. `!a` is `a == false`, `~a` is `a ^ -1`, and
; Int `-a` is `0 - a`, which wraps as `neg` does: the minimum Int gives itself.
lower_unop:
        PROLOG  96
%define U_NODE  qword [rbp-8]
%define U_A     qword [rbp-16]
%define U_C     qword [rbp-24]
        mov     U_NODE, rcx
        mov     rcx, [rcx+NA_A]
        call    lower_expr
        mov     U_A, rax
        mov     rcx, U_NODE
        cmp     dword [rcx+NA_OP], TT_BANG
        je      .not
        cmp     dword [rcx+NA_OP], TT_TILDE
        je      .tilde
        cmp     dword [rcx+NA_OP], TT_MINUS
        jne     .unsupported
        mov     rax, [rcx+NA_A]
        cmp     dword [rax+NA_TTYPE], TY_FLOAT
        je      .negf
        xor     ecx, ecx
        call    const_int
        mov     U_C, rax
        mov     ecx, IROP_SUB
        mov     edx, TY_INT
        mov     r8, U_NODE
        mov     r9, U_C
        INST2   U_A
        mov     rcx, U_NODE             ; the literal -9223372036854775808
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_INTLIT
        jne     .negated
        call    ir_exact
.negated:
        leave
        ret
.negf:
        mov     ecx, IROP_NEG
        mov     edx, TY_FLOAT
        mov     r8, U_NODE
        mov     r9, U_A
        call    inst1
        leave
        ret
.not:
        mov     ecx, TY_BOOL
        xor     edx, edx
        call    const_of
        mov     U_C, rax
        mov     ecx, IROP_CMPEQ
        mov     edx, TY_BOOL
        jmp     .two
.tilde:
        mov     rcx, -1
        call    const_int
        mov     U_C, rax
        mov     ecx, IROP_XOR
        mov     edx, TY_INT
.two:
        mov     r8, U_NODE
        mov     r9, U_A
        INST2   U_C
        leave
        ret
.unsupported:
        FAIL_AT LOW_EXPR, U_NODE

; lower_logic(rcx = `a && b` or `a || b`) -> rax
;   here:   t = a ; cbr a, ...    `&&` goes to rhs when true, `||` when false;
;   rhs:    t = b ; br merge      the other edge goes straight to merge
;   merge:  load t
lower_logic:
        PROLOG  96
%define L_NODE  qword [rbp-8]
%define L_A     qword [rbp-16]
%define L_TMP   dword [rbp-24]
%define L_CBR   dword [rbp-32]          ; operand of the cbr's true target
%define L_BR    dword [rbp-40]          ; operand of the branch ending rhs
%define L_BLK   dword [rbp-48]
        mov     L_NODE, rcx
        mov     rcx, [rcx+NA_A]
        call    lower_expr
        mov     L_A, rax
        mov     ecx, TY_BOOL
        call    new_local               ; the result, if b is skipped
        mov     L_TMP, eax
        mov     ecx, IRK_LOCAL
        mov     edx, eax
        mov     r8, L_A
        mov     r9, L_NODE
        mov     r9, [r9+NA_A]
        call    store_place
        mov     rcx, L_NODE
        mov     rdx, L_A
        call    emit_cbr
        mov     L_CBR, eax

        call    new_block               ; rhs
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
        mov     r8, rax
        mov     ecx, IRK_LOCAL
        mov     edx, L_TMP
        mov     r9, L_NODE
        call    store_place
        mov     rcx, L_NODE
        mov     edx, -1
        call    emit_br
        mov     L_BR, eax

        call    new_block               ; merge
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
        mov     ecx, IRK_LOCAL
        mov     edx, L_TMP
        mov     r8d, TY_BOOL
        mov     r9, L_NODE
        call    load_place
        leave
        ret

; lower_assign(rcx = N_ASSIGN) -> rax = the assigned value (for a struct or
; array, the target's address)
lower_assign:
        PROLOG  128
%define S_NODE  qword [rbp-8]
%define S_VAL   qword [rbp-16]
%define S_ADDR  qword [rbp-24]
%define S_OLD   qword [rbp-32]
%define S_TYPE  dword [rbp-40]          ; of the target
%define S_KIND  dword [rbp-48]          ; variable target: kind, else 0
%define S_IDX   dword [rbp-56]
%define S_TMP   dword [rbp-64]
        mov     S_NODE, rcx
        mov     rax, [rcx+NA_A]
        mov     eax, [rax+NA_TTYPE]
        mov     S_TYPE, eax
        mov     S_KIND, 0
        cmp     dword [rcx+NA_OP], TT_ASSIGN
        jne     .compound
        mov     ecx, eax
        call    type_is_agg
        test    eax, eax
        jnz     .aggregate

        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_B]
        mov     edx, S_TYPE
        call    lower_value
        mov     S_VAL, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .through
        call    var_place
        mov     ecx, eax
        mov     r8, S_VAL
        mov     r9, S_NODE
        call    store_place
        mov     rax, S_VAL
        leave
        ret
.through:
        mov     rax, S_NODE
        mov     r8, [rax+NA_A]
        mov     rcx, [rax+NA_B]
        mov     rdx, S_VAL
        call    hold
        mov     S_VAL, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        call    lower_place
        mov     S_ADDR, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_B]
        mov     rdx, S_VAL
        call    release
        mov     S_VAL, rax
        call    .stind
        mov     rax, S_VAL
        leave
        ret

        ; ---- a copy; sema asks for a snapshot (NA_SLOT) when evaluating the
        ; destination could change the source
.aggregate:
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_B]
        call    lower_place
        mov     S_VAL, rax
        mov     rcx, S_NODE
        cmp     dword [rcx+NA_SLOT], 0
        je      .direct
        mov     ecx, S_TYPE
        call    new_local
        mov     S_TMP, eax
        call    .tmp_address
        mov     rcx, rax
        mov     rdx, S_VAL
        mov     r8, S_NODE
        call    emit_copy
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        call    lower_place
        mov     S_ADDR, rax
        call    .tmp_address
        mov     S_VAL, rax
        jmp     .copy
.direct:
        mov     rax, S_NODE
        mov     r8, [rax+NA_A]
        mov     rcx, [rax+NA_B]
        mov     rdx, S_VAL
        call    hold
        mov     S_VAL, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        call    lower_place
        mov     S_ADDR, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_B]
        mov     rdx, S_VAL
        call    release
        mov     S_VAL, rax
.copy:
        mov     rcx, S_ADDR
        mov     rdx, S_VAL
        mov     r8, S_NODE
        call    emit_copy
        mov     rax, S_ADDR
        leave
        ret

        ; ---- `a op= b`
.compound:
        mov     rcx, [rcx+NA_B]
        mov     edx, TY_INT
        cmp     S_TYPE, TY_FLOAT
        jne     .rhs
        mov     edx, TY_FLOAT
.rhs:
        call    lower_value
        mov     S_VAL, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .compound_through
        call    var_place
        mov     S_KIND, eax
        mov     S_IDX, edx
        mov     ecx, eax
        mov     r8d, S_TYPE
        mov     r9, S_NODE
        mov     r9, [r9+NA_A]
        call    load_place
        mov     S_OLD, rax
        jmp     .apply
.compound_through:
        mov     rax, S_NODE
        mov     r8, [rax+NA_A]
        mov     rcx, [rax+NA_B]
        mov     rdx, S_VAL
        call    hold
        mov     S_VAL, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_A]
        call    lower_place
        mov     S_ADDR, rax
        mov     rcx, S_NODE
        mov     rcx, [rcx+NA_B]
        mov     rdx, S_VAL
        call    release
        mov     S_VAL, rax
        mov     ecx, IROP_LDIND
        mov     edx, S_TYPE
        mov     r8, S_NODE
        mov     r9, S_ADDR
        call    inst1
        mov     S_OLD, rax
.apply:
        mov     rcx, S_NODE
        mov     ecx, [rcx+NA_OP]
        call    find_binop
        test    rax, rax
        jz      .unsupported
        movzx   ecx, byte [rax+1]
        mov     edx, S_TYPE
        mov     r8, S_NODE
        mov     r9, S_OLD
        INST2   S_VAL
        mov     S_VAL, rax
        cmp     S_KIND, 0
        je      .compound_stind
        mov     ecx, S_KIND
        mov     edx, S_IDX
        mov     r8, rax
        mov     r9, S_NODE
        call    store_place
        mov     rax, S_VAL
        leave
        ret
.compound_stind:
        call    .stind
        mov     rax, S_VAL
        leave
        ret
.unsupported:
        FAIL_AT LOW_EXPR, S_NODE

        ; -- these two share lower_assign's frame
.stind:
        sub     rsp, 40
        mov     ecx, IROP_STIND
        mov     edx, TY_VOID
        mov     r8, S_NODE
        call    emit
        mov     rcx, S_ADDR
        call    emit_value
        mov     rcx, S_VAL
        call    emit_value
        add     rsp, 40
        ret
.tmp_address:
        sub     rsp, 40
        mov     ecx, IRK_LOCAL
        mov     edx, S_TMP
        mov     r8d, S_TYPE
        mov     r9, S_NODE
        call    addr_of
        add     rsp, 40
        ret

; lower_incdec(rcx = N_INCDEC) -> rax. The new value is stored; a postfix form
; then steps it back by one, as the backend does (so for Float it is
; `(x + 1.0) - 1.0`).
lower_incdec:
        PROLOG  128
%define I_NODE  qword [rbp-8]
%define I_ADDR  qword [rbp-16]
%define I_ONE   qword [rbp-24]
%define I_VAL   qword [rbp-32]
%define I_TYPE  dword [rbp-40]
%define I_OP    dword [rbp-48]
%define I_BACK  dword [rbp-56]
%define I_KIND  dword [rbp-64]
%define I_IDX   dword [rbp-72]
        mov     I_NODE, rcx
        mov     I_OP, IROP_ADD
        mov     I_BACK, IROP_SUB
        cmp     dword [rcx+NA_OP], TT_MINUSMINUS
        jne     .directed
        mov     I_OP, IROP_SUB
        mov     I_BACK, IROP_ADD
.directed:
        mov     rcx, [rcx+NA_A]
        mov     eax, [rcx+NA_TTYPE]
        mov     I_TYPE, eax
        mov     I_KIND, 0
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .through
        call    var_place
        mov     I_KIND, eax
        mov     I_IDX, edx
        mov     ecx, eax
        mov     r8d, I_TYPE
        mov     r9, I_NODE
        mov     r9, [r9+NA_A]
        call    load_place
        jmp     .loaded
.through:
        call    lower_place
        mov     I_ADDR, rax
        mov     ecx, IROP_LDIND
        mov     edx, I_TYPE
        mov     r8, I_NODE
        mov     r9, rax
        call    inst1
.loaded:
        mov     I_VAL, rax
        mov     ecx, I_TYPE
        mov     edx, 1
        cmp     ecx, TY_FLOAT
        jne     .one
        mov     rdx, 0x3FF0000000000000 ; 1.0
.one:
        call    const_of
        mov     I_ONE, rax
        mov     ecx, I_OP
        mov     edx, I_TYPE
        mov     r8, I_NODE
        mov     r9, I_VAL
        INST2   I_ONE
        mov     I_VAL, rax
        cmp     I_KIND, 0
        je      .stind
        mov     ecx, I_KIND
        mov     edx, I_IDX
        mov     r8, rax
        mov     r9, I_NODE
        call    store_place
        jmp     .stored
.stind:
        mov     ecx, IROP_STIND
        mov     edx, TY_VOID
        mov     r8, I_NODE
        call    emit
        mov     rcx, I_ADDR
        call    emit_value
        mov     rcx, I_VAL
        call    emit_value
.stored:
        mov     rcx, I_NODE
        mov     rax, I_VAL
        test    dword [rcx+NA_FLAGS], FL_POSTFIX
        jz      .done
        mov     ecx, I_BACK
        mov     edx, I_TYPE
        mov     r8, I_NODE
        mov     r9, I_VAL
        INST2   I_ONE
        call    ir_exact                ; back to where it was: that fits
.done:
        leave
        ret

; lower_array(rcx = N_ARRAY) -> rax = the address of a temporary with the values
lower_array:
        PROLOG  112
%define Y_NODE  qword [rbp-8]
%define Y_TMP   dword [rbp-16]
%define Y_TYPE  dword [rbp-24]          ; of a value
%define Y_CUR   qword [rbp-32]
%define Y_VAL   qword [rbp-40]
%define Y_ADDR  qword [rbp-48]
%define Y_I     qword [rbp-56]
%define Y_AGG   dword [rbp-64]
%define Y_IDX   qword [rbp-72]
        mov     Y_NODE, rcx
        mov     rax, [rcx+NA_B]
        mov     Y_CUR, rax
        mov     Y_I, 0
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_elem
        mov     Y_TYPE, eax
        mov     ecx, eax
        call    type_is_agg
        mov     Y_AGG, eax
        mov     rcx, Y_NODE
        mov     ecx, [rcx+NA_TTYPE]
        call    new_local
        mov     Y_TMP, eax
.value:
        mov     rcx, Y_CUR
        test    rcx, rcx
        jz      .done
        cmp     Y_AGG, 0
        jne     .place
        mov     edx, Y_TYPE
        call    lower_value
        jmp     .have
.place:
        call    lower_place
.have:
        mov     Y_VAL, rax
        call    .address
        mov     Y_ADDR, rax
        mov     rcx, Y_I
        call    const_int
        mov     Y_IDX, rax
        mov     ecx, Y_TYPE
        call    pointer_to
        mov     edx, eax
        mov     ecx, IROP_INDEX
        mov     r8, Y_CUR
        mov     r9, Y_ADDR
        INST2   Y_IDX
        mov     Y_ADDR, rax
        cmp     Y_AGG, 0
        jne     .copy
        mov     ecx, IROP_STIND
        mov     edx, TY_VOID
        mov     r8, Y_CUR
        call    emit
        mov     rcx, Y_ADDR
        call    emit_value
        mov     rcx, Y_VAL
        call    emit_value
        jmp     .next
.copy:
        mov     rcx, rax
        mov     rdx, Y_VAL
        mov     r8, Y_CUR
        call    emit_copy
.next:
        inc     Y_I
        mov     rax, Y_CUR
        mov     rax, [rax+NA_NEXT]
        mov     Y_CUR, rax
        jmp     .value
.done:
        call    .address
        leave
        ret
.address:
        sub     rsp, 40
        mov     ecx, IRK_LOCAL
        mov     edx, Y_TMP
        mov     rax, Y_NODE
        mov     r8d, [rax+NA_TTYPE]
        mov     r9, rax
        call    addr_of
        add     rsp, 40
        ret

; lower_call(rcx = N_CALL) -> rax = the result (the address of a temporary for
; a struct or array; 0 for none). Arguments are lowered left to right, once
; each, then the call is emitted. A struct or array argument is copied into a
; temporary as it is evaluated.
lower_call:
        PROLOG  160+8*IR_MAX_PARAMS
%define C_NODE  qword [rbp-8]
%define C_FN    dword [rbp-16]
%define C_N     dword [rbp-24]
%define C_ARG   qword [rbp-32]
%define C_INST  dword [rbp-40]
%define C_I     dword [rbp-48]
%define C_OUT   dword [rbp-56]          ; local receiving an aggregate, or -1
%define C_TYPE  dword [rbp-64]
%define C_TMP   dword [rbp-72]
%define C_PTYPE dword [rbp-80]
%define C_SRC   qword [rbp-88]
%define C_VALS  rbp-96-8*IR_MAX_PARAMS   ; their values
        mov     C_NODE, rcx
        cmp     dword [rcx+NA_OP], 0
        jne     .builtin
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .unsupported
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .unsupported
        mov     rcx, [rcx+NA_A]         ; the callee's name token
        mov     edx, N_FN
        call    find_item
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
        mov     eax, C_FN               ; the parameter's declared type
        imul    rax, rax, IRF_SIZE
        lea     rdx, [ir_funcs]
        add     rax, rdx
        mov     ecx, C_N
        cmp     ecx, [rax+IRF_NPARAM]
        jae     .internal
        mov     ecx, [rax+IRF_PTYPES+rcx*4]
        mov     C_PTYPE, ecx
        call    type_is_agg
        test    eax, eax
        jnz     .arg_copy
        mov     rcx, C_ARG
        mov     edx, C_PTYPE
        call    lower_value
        mov     ecx, C_N
        mov     [C_VALS+rcx*8], rax
        mov     rcx, C_ARG
        mov     rcx, [rcx+NA_NEXT]
        call    splits_list             ; does a later argument split?
        test    eax, eax
        jz      .kept
        mov     ecx, C_N
        mov     rdx, [C_VALS+rcx*8]
        mov     rcx, C_ARG
        call    spill
        mov     ecx, C_N
        mov     [C_VALS+rcx*8], rax
        jmp     .kept
.arg_copy:
        mov     rcx, C_ARG
        call    lower_place
        mov     C_SRC, rax
        mov     ecx, C_PTYPE
        call    new_local
        mov     C_TMP, eax
        mov     ecx, IRK_LOCAL
        mov     edx, eax
        mov     r8d, C_PTYPE
        mov     r9, C_ARG
        call    addr_of
        mov     rcx, rax
        mov     rdx, C_SRC
        mov     r8, C_ARG
        call    emit_copy
        mov     edx, C_TMP              ; the operand is the local itself
        mov     rax, IRK_LOCAL << 32
        or      rax, rdx
        mov     ecx, C_N
        mov     [C_VALS+rcx*8], rax
.kept:
        inc     C_N
        mov     rax, C_ARG
        mov     rax, [rax+NA_NEXT]
        mov     C_ARG, rax
        jmp     .arg
.emit:
        mov     rax, C_NODE             ; bring the held arguments back
        mov     rax, [rax+NA_B]
        mov     C_ARG, rax
        mov     C_I, 0
.back:
        mov     eax, C_I
        cmp     eax, C_N
        jae     .result
        mov     rdx, [C_VALS+rax*8]
        mov     rcx, C_ARG
        call    release
        mov     ecx, C_I
        mov     [C_VALS+rcx*8], rax
        mov     rax, C_ARG
        mov     rax, [rax+NA_NEXT]
        mov     C_ARG, rax
        inc     C_I
        jmp     .back
.result:
        mov     rcx, C_NODE
        mov     ecx, [rcx+NA_TTYPE]
        mov     C_TYPE, ecx
        mov     C_OUT, -1
        call    type_is_agg
        test    eax, eax
        jz      .call
        mov     ecx, C_TYPE
        call    new_local
        mov     C_OUT, eax
.call:
        mov     ecx, IROP_CALL
        mov     edx, C_TYPE
        cmp     C_OUT, -1
        je      .typed
        mov     edx, TY_VOID
.typed:
        mov     r8, C_NODE
        call    emit
        mov     C_INST, eax
        mov     ecx, IRK_FUNC
        mov     edx, C_FN
        call    emit_opn
        cmp     C_OUT, -1
        je      .operands
        mov     ecx, IRK_LOCAL
        mov     edx, C_OUT
        call    emit_opn
.operands:
        mov     C_I, 0
.operand:
        mov     eax, C_I
        cmp     eax, C_N
        jae     .emitted
        mov     rcx, [C_VALS+rax*8]
        call    emit_value
        inc     C_I
        jmp     .operand
.emitted:
        cmp     C_OUT, -1
        jne     .aggregate
        xor     eax, eax
        cmp     C_TYPE, TY_VOID
        je      .done
        mov     edx, C_INST
        mov     rax, IRK_VALUE << 32
        or      rax, rdx
.done:
        leave
        ret
.aggregate:
        mov     ecx, IRK_LOCAL
        mov     edx, C_OUT
        mov     r8d, C_TYPE
        mov     r9, C_NODE
        call    addr_of
        leave
        ret

        ; ---- io.print, println, eprint, eprintln (NA_OP 1..4)
.builtin:
        mov     C_SRC, 0
        mov     rcx, [rcx+NA_B]
        test    rcx, rcx
        jz      .print
        call    lower_expr
        mov     C_SRC, rax
.print:
        mov     rcx, C_NODE
        mov     ecx, [rcx+NA_OP]
        call    const_int
        mov     [C_VALS], rax
        mov     ecx, IROP_PRINT
        mov     edx, TY_VOID
        mov     r8, C_NODE
        call    emit
        mov     rcx, [C_VALS]
        call    emit_value
        mov     rcx, C_SRC
        test    rcx, rcx
        jz      .printed
        call    emit_value
.printed:
        xor     eax, eax
        leave
        ret
.unsupported:
        FAIL_AT LOW_EXPR, C_NODE
.internal:
        FAIL_AT LOW_INTERNAL, C_NODE
