; ============================================================================
;  compiler/irverify.asm -- validator of the typed IR
;
;  ir_verify() -> eax = IRE_OK or the first problem in table order, with the
;  place in ir_err_func / _block / _inst / _opnd (-1 = not applicable).
;  Nothing in the tables is trusted: counts are bounded before any table is
;  read, and every index and run length is bounded before it is used. Run
;  lengths are compared by subtraction so that no sum can wrap. No recursion.
;
;  Registers in ir_verify and its helpers:
;     r12 = function record    r13 = block record    r14 = instruction record
;     r15d = module index of the instruction
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"

extern ir_funcs, ir_globals, ir_consts, ir_locals, ir_blocks, ir_insts, ir_opnds
extern ir_nfuncs, ir_nglobals, ir_nconsts, ir_nlocals, ir_nblocks, ir_ninsts
extern ir_nopnds, ir_status

global ir_verify, ir_error_name
global ir_err_func, ir_err_block, ir_err_inst, ir_err_opnd

section .rdata
; minimum and maximum operand count, by opcode
op_min:  db 0, 0, 1, 3, 2, 2, 2, 2, 2, 1, 2, 1
op_max:  db 0, 1, 1, 3, 2, 2, 2, 2, 2, 1, 2, 1 + IR_MAX_PARAMS

%macro NAME 2
%1:     db %2, 0
%endmacro
NAME n0,  "ok"
NAME n1,  "function limit exceeded"
NAME n2,  "global limit exceeded"
NAME n3,  "constant limit exceeded"
NAME n4,  "local limit exceeded"
NAME n5,  "locals-per-function limit exceeded"
NAME n6,  "basic block limit exceeded"
NAME n7,  "instruction limit exceeded"
NAME n8,  "operand limit exceeded"
NAME n9,  "parameter limit exceeded"
NAME n10, "builder called out of order"
NAME n11, "table count over capacity"
NAME n12, "function without a body"
NAME n13, "inconsistent record range"
NAME n14, "function without a block"
NAME n15, "invalid type"
NAME n16, "malformed constant"
NAME n17, "invalid opcode"
NAME n18, "wrong operand count"
NAME n19, "wrong operand kind"
NAME n20, "operand index out of range"
NAME n21, "operand type mismatch"
NAME n22, "wrong result type"
NAME n23, "block without a terminator"
NAME n24, "terminator inside a block"
NAME n25, "branch to a missing block"
NAME n26, "call of a missing function"
NAME n27, "wrong argument count"
NAME n28, "return type mismatch"
n_unknown: db "unknown IR error", 0
align 8
names:
%assign i 0
%rep IRE_LAST + 1
        dq n %+ i
%assign i i+1
%endrep

section .bss
ir_err_func:    resd 1
ir_err_block:   resd 1
ir_err_inst:    resd 1
ir_err_opnd:    resd 1
v_local:        resd 1          ; running totals: the next run must start here
v_block:        resd 1
v_inst:         resd 1
v_opnd:         resd 1

section .text

; ir_error_name(ecx = code) -> rax = NUL-terminated message
ir_error_name:
        lea     rax, [n_unknown]
        cmp     ecx, IRE_LAST
        ja      .done
        mov     ecx, ecx
        lea     rdx, [names]
        mov     rax, [rdx+rcx*8]
.done:
        ret

; every helper keeps rsp 16-byte aligned at its own calls
%macro ENTER_FN 0
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
%endmacro

; ---------------------------------------------------------------------------
; type_class(ecx = type id) -> eax = 0 invalid, 1 Void, 2 scalar, 3 aggregate
; ---------------------------------------------------------------------------
type_class:
        ENTER_FN
        mov     [rbp-8], ecx
        call    ty_total
        cmp     [rbp-8], eax
        jae     .bad
        mov     ecx, [rbp-8]
        call    ty_kind
        cmp     eax, TY_VOID
        je      .void
        cmp     eax, TY_INT
        jb      .bad
        cmp     eax, TY_CHAR
        jbe     .scalar
        cmp     eax, TY_STRUCT
        je      .agg
        cmp     eax, TY_ARRAY
        je      .agg
        cmp     eax, TY_PTR
        jne     .bad
        ; a pointer needs a registered, complete pointee
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     [rbp-16], eax
        call    ty_total
        cmp     [rbp-16], eax
        jae     .bad
        mov     ecx, [rbp-16]
        call    ty_kind
        cmp     eax, TY_UNKNOWN
        je      .bad
        cmp     eax, TY_ERROR
        je      .bad
        cmp     eax, TY_NAMED
        je      .bad
.scalar:
        mov     eax, 2
        leave
        ret
.agg:
        mov     ecx, [rbp-8]
        call    ty_size
        test    eax, eax
        jle     .bad
        cmp     eax, TY_MAX_BYTES
        jg      .bad
        mov     eax, 3
        leave
        ret
.void:
        mov     eax, 1
        leave
        ret
.bad:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; ir_verify()
; ---------------------------------------------------------------------------
ir_verify:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 72                 ; [rbp-64..] function, block counters
%define V_FN    dword [rbp-64]
%define V_BLK   dword [rbp-68]
%define V_INS   dword [rbp-72]
        mov     dword [ir_err_func], -1
        mov     dword [ir_err_block], -1
        mov     dword [ir_err_inst], -1
        mov     dword [ir_err_opnd], -1
        mov     dword [v_local], 0
        mov     dword [v_block], 0
        mov     dword [v_inst], 0
        mov     dword [v_opnd], 0

        mov     eax, [ir_status]
        test    eax, eax
        jnz     .out

%macro BOUND 2
        cmp     dword [%1], %2
        ja      .count
%endmacro
        BOUND   ir_nfuncs, IR_MAX_FUNCS
        BOUND   ir_nglobals, IR_MAX_GLOBALS
        BOUND   ir_nconsts, IR_MAX_CONSTS
        BOUND   ir_nlocals, IR_MAX_LOCALS
        BOUND   ir_nblocks, IR_MAX_BLOCKS
        BOUND   ir_ninsts, IR_MAX_INSTS
        BOUND   ir_nopnds, IR_MAX_OPNDS

        ; ---- globals: any complete type
        xor     ebx, ebx
.global:
        cmp     ebx, [ir_nglobals]
        jae     .consts
        lea     rax, [ir_globals]
        mov     ecx, [rax+rbx*IRG_SIZE+IRG_TYPE]
        call    type_class
        cmp     eax, 2
        jb      .type
        inc     ebx
        jmp     .global

        ; ---- constants: scalar; no String constants yet
.consts:
        xor     ebx, ebx
.const:
        cmp     ebx, [ir_nconsts]
        jae     .funcs
        mov     eax, ebx
        shl     rax, 4
        lea     rsi, [ir_consts]
        add     rsi, rax
        mov     ecx, [rsi+IRC_TYPE]
        call    type_class
        cmp     eax, 2
        jne     .type
        mov     ecx, [rsi+IRC_TYPE]
        call    ty_kind
        cmp     eax, TY_STRING
        je      .constval
        cmp     eax, TY_BOOL
        jne     .not_bool
        cmp     qword [rsi+IRC_VALUE], 1
        ja      .constval
.not_bool:
        cmp     eax, TY_CHAR
        jne     .not_char
        cmp     qword [rsi+IRC_VALUE], 255
        ja      .constval
.not_char:
        cmp     eax, TY_PTR
        jne     .const_ok
        cmp     qword [rsi+IRC_VALUE], 0
        jne     .constval
.const_ok:
        inc     ebx
        jmp     .const

        ; ---- functions
.funcs:
        mov     V_FN, 0
.func:
        mov     eax, V_FN
        cmp     eax, [ir_nfuncs]
        jae     .totals
        mov     [ir_err_func], eax
        mov     dword [ir_err_block], -1
        mov     dword [ir_err_inst], -1
        imul    rax, rax, IRF_SIZE
        lea     r12, [ir_funcs]
        add     r12, rax
        cmp     dword [r12+IRF_BODY], 1
        jne     .nobody
        mov     ecx, [r12+IRF_RET]
        call    type_class
        cmp     eax, 1
        je      .ret_ok
        cmp     eax, 2
        jne     .type
.ret_ok:
        cmp     dword [r12+IRF_NPARAM], IR_MAX_PARAMS
        ja      .range
        ; locals
        mov     eax, [r12+IRF_LOCAL0]
        cmp     eax, [v_local]
        jne     .range
        mov     edx, [r12+IRF_NLOCAL]
        cmp     edx, IR_MAX_FNLOCALS
        ja      .range
        cmp     edx, [r12+IRF_NPARAM]
        jb      .range
        mov     ecx, [ir_nlocals]
        sub     ecx, eax                        ; v_local <= nlocals always
        cmp     edx, ecx
        ja      .range
        add     [v_local], edx
        xor     ebx, ebx
.local:
        cmp     ebx, [r12+IRF_NLOCAL]
        jae     .blocks
        mov     eax, [r12+IRF_LOCAL0]
        add     eax, ebx
        lea     rcx, [ir_locals]
        mov     esi, [rcx+rax*IRL_SIZE+IRL_TYPE]
        mov     ecx, esi
        call    type_class
        cmp     eax, 2
        jb      .type
        cmp     ebx, [r12+IRF_NPARAM]
        jae     .local_ok
        cmp     eax, 2                          ; parameters are scalar
        jne     .type
        cmp     esi, [r12+IRF_PTYPES+rbx*4]
        jne     .type
.local_ok:
        inc     ebx
        jmp     .local
.blocks:
        mov     eax, [r12+IRF_BLOCK0]
        cmp     eax, [v_block]
        jne     .range
        mov     edx, [r12+IRF_NBLOCK]
        test    edx, edx
        jz      .empty
        mov     ecx, [ir_nblocks]
        sub     ecx, eax
        cmp     edx, ecx
        ja      .range
        mov     V_BLK, 0
.block:
        mov     eax, V_BLK
        cmp     eax, [r12+IRF_NBLOCK]
        jae     .func_next
        mov     [ir_err_block], eax
        mov     dword [ir_err_inst], -1
        mov     eax, [v_block]
        shl     rax, 4
        lea     r13, [ir_blocks]
        add     r13, rax
        inc     dword [v_block]
        mov     eax, V_FN
        cmp     [r13+IRB_FUNC], eax
        jne     .range
        mov     eax, [r13+IRB_INST0]
        cmp     eax, [v_inst]
        jne     .range
        mov     edx, [r13+IRB_NINST]
        test    edx, edx
        jz      .noterm
        mov     ecx, [ir_ninsts]
        sub     ecx, eax
        cmp     edx, ecx
        ja      .range
        mov     V_INS, 0
.inst:
        mov     eax, V_INS
        cmp     eax, [r13+IRB_NINST]
        jae     .block_next
        mov     r15d, [v_inst]
        inc     dword [v_inst]
        mov     [ir_err_inst], r15d
        mov     dword [ir_err_opnd], -1
        mov     eax, r15d
        shl     rax, 5
        lea     r14, [ir_insts]
        add     r14, rax
        mov     ebx, [r14+IRI_OP]
        test    ebx, ebx
        jz      .opcode
        cmp     ebx, IROP_COUNT
        jae     .opcode
        mov     eax, [r14+IRI_OPND0]
        cmp     eax, [v_opnd]
        jne     .range
        mov     edx, [r14+IRI_NOPND]
        mov     ecx, [ir_nopnds]
        sub     ecx, eax
        cmp     edx, ecx
        ja      .range
        add     [v_opnd], edx
        ; terminators only, and always, last
        mov     eax, V_INS
        inc     eax
        cmp     eax, [r13+IRB_NINST]
        je      .is_last
        cmp     ebx, IROP_CBR
        jbe     .midterm
        jmp     .counted
.is_last:
        cmp     ebx, IROP_CBR
        ja      .noterm
.counted:
        lea     rcx, [op_min]
        movzx   eax, byte [rcx+rbx]
        cmp     edx, eax
        jb      .bad_count
        lea     rcx, [op_max]
        movzx   eax, byte [rcx+rbx]
        cmp     edx, eax
        ja      .bad_count
        call    check_inst
        test    eax, eax
        jnz     .out
        inc     V_INS
        jmp     .inst
.bad_count:
        ; a wrong count on `ret` is a return type problem
        cmp     ebx, IROP_RET
        je      .rettype
        mov     eax, IRE_NOPNDS
        jmp     .out
.block_next:
        inc     V_BLK
        jmp     .block
.func_next:
        inc     V_FN
        jmp     .func

        ; ---- nothing may be left over
.totals:
        mov     dword [ir_err_func], -1
        mov     dword [ir_err_block], -1
        mov     dword [ir_err_inst], -1
        mov     dword [ir_err_opnd], -1
%macro TOTAL 2
        mov     eax, [%1]
        cmp     eax, [%2]
        jne     .range
%endmacro
        TOTAL   v_local, ir_nlocals
        TOTAL   v_block, ir_nblocks
        TOTAL   v_inst, ir_ninsts
        TOTAL   v_opnd, ir_nopnds
        xor     eax, eax
        jmp     .out

%macro CODE 2
%1:     mov     eax, %2
        jmp     .out
%endmacro
CODE .count,    IRE_COUNT
CODE .type,     IRE_TYPE
CODE .constval, IRE_CONSTVAL
CODE .nobody,   IRE_NOBODY
CODE .range,    IRE_RANGE
CODE .empty,    IRE_EMPTY
CODE .noterm,   IRE_NOTERM
CODE .midterm,  IRE_MIDTERM
CODE .opcode,   IRE_OPCODE
CODE .rettype,  IRE_RETTYPE
.out:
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

; ---------------------------------------------------------------------------
; operand(ecx = n) -> eax = kind, edx = index of operand n of instruction r14.
; n is below the already bounded operand count.
; ---------------------------------------------------------------------------
operand:
        mov     eax, [r14+IRI_OPND0]
        add     eax, ecx
        mov     [ir_err_opnd], eax
        lea     rdx, [ir_opnds]
        lea     rdx, [rdx+rax*IRO_SIZE]
        mov     eax, [rdx+IRO_KIND]
        mov     edx, [rdx+IRO_INDEX]
        ret

; ---------------------------------------------------------------------------
; value_type(ecx = n) -> eax = 0 and edx = type id of value operand n, or
;   eax = an error code. A value is a constant or an earlier result in this block.
; ---------------------------------------------------------------------------
value_type:
        ENTER_FN
        call    operand
        cmp     eax, IRK_CONST
        je      .const
        cmp     eax, IRK_VALUE
        jne     .kind
        cmp     edx, [r13+IRB_INST0]
        jb      .index
        cmp     edx, r15d
        jae     .index
        mov     eax, edx
        shl     rax, 5
        lea     rcx, [ir_insts]
        mov     edx, [rcx+rax+IRI_TYPE]         ; validated: it came earlier
        mov     [rbp-8], edx
        mov     ecx, edx
        call    type_class
        cmp     eax, 2
        jne     .optype
        mov     edx, [rbp-8]
        xor     eax, eax
        leave
        ret
.const:
        cmp     edx, [ir_nconsts]
        jae     .index
        mov     eax, edx
        shl     rax, 4
        lea     rcx, [ir_consts]
        mov     edx, [rcx+rax+IRC_TYPE]         ; validated with the constants
        xor     eax, eax
        leave
        ret
.kind:
        mov     eax, IRE_OPKIND
        leave
        ret
.index:
        mov     eax, IRE_OPINDEX
        leave
        ret
.optype:
        mov     eax, IRE_OPTYPE
        leave
        ret

; ---------------------------------------------------------------------------
; place_type(ecx = n) -> eax = 0, edx = type id, r8d = global flags, or an error
; ---------------------------------------------------------------------------
place_type:
        ENTER_FN
        call    operand
        xor     r8d, r8d
        cmp     eax, IRK_LOCAL
        je      .local
        cmp     eax, IRK_GLOBAL
        jne     .kind
        cmp     edx, [ir_nglobals]
        jae     .index
        mov     eax, edx
        lea     rcx, [ir_globals]
        mov     r8d, [rcx+rax*IRG_SIZE+IRG_FLAGS]
        mov     edx, [rcx+rax*IRG_SIZE+IRG_TYPE]
        jmp     .scalar
.local:
        cmp     edx, [r12+IRF_NLOCAL]
        jae     .index
        mov     eax, [r12+IRF_LOCAL0]
        add     eax, edx
        lea     rcx, [ir_locals]
        mov     edx, [rcx+rax*IRL_SIZE+IRL_TYPE]
.scalar:
        mov     [rbp-8], edx
        mov     [rbp-16], r8d
        mov     ecx, edx
        call    type_class
        cmp     eax, 2
        jne     .optype
        mov     edx, [rbp-8]
        mov     r8d, [rbp-16]
        xor     eax, eax
        leave
        ret
.kind:
        mov     eax, IRE_OPKIND
        leave
        ret
.index:
        mov     eax, IRE_OPINDEX
        leave
        ret
.optype:
        mov     eax, IRE_OPTYPE
        leave
        ret

; ---------------------------------------------------------------------------
; block_ref(ecx = n) -> eax = 0 when operand n names a block of the function
; ---------------------------------------------------------------------------
block_ref:
        ENTER_FN
        call    operand
        cmp     eax, IRK_BLOCK
        jne     .kind
        cmp     edx, [r12+IRF_NBLOCK]
        jae     .missing
        xor     eax, eax
        leave
        ret
.kind:
        mov     eax, IRE_OPKIND
        leave
        ret
.missing:
        mov     eax, IRE_BLOCKREF
        leave
        ret

; ---------------------------------------------------------------------------
; check_inst() -> eax = 0 or a code. ebx = valid opcode, operand count in range.
; ---------------------------------------------------------------------------
check_inst:
        ENTER_FN
%define I_A     dword [rbp-8]           ; type of the first operand
%define I_N     dword [rbp-16]          ; argument number
%define I_CALLEE qword [rbp-24]
        cmp     ebx, IROP_RET
        je      .ret
        cmp     ebx, IROP_BR
        je      .br
        cmp     ebx, IROP_CBR
        je      .cbr
        cmp     ebx, IROP_LOAD
        je      .load
        cmp     ebx, IROP_STORE
        je      .store
        cmp     ebx, IROP_CALL
        je      .call
        ; ---- add sub mul cmpeq cmplt: two values of one type
        xor     ecx, ecx
        call    value_type
        test    eax, eax
        jnz     .out
        mov     I_A, edx
        mov     ecx, 1
        call    value_type
        test    eax, eax
        jnz     .out
        mov     ecx, I_A
        call    ty_eq
        test    eax, eax
        jz      .optype
        mov     ecx, I_A
        call    ty_kind
        cmp     ebx, IROP_CMPEQ
        je      .compare
        cmp     eax, TY_INT
        je      .numeric
        cmp     eax, TY_FLOAT
        jne     .optype
.numeric:
        cmp     ebx, IROP_CMPLT
        je      .compare
        mov     ecx, I_A
        mov     edx, [r14+IRI_TYPE]
        call    ty_eq
        test    eax, eax
        jz      .result
        jmp     .ok
.compare:
        cmp     dword [r14+IRI_TYPE], TY_BOOL
        jne     .result
        jmp     .ok
.ret:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        cmp     dword [r12+IRF_RET], TY_VOID
        jne     .ret_value
        cmp     dword [r14+IRI_NOPND], 0
        jne     .rettype
        jmp     .ok
.ret_value:
        cmp     dword [r14+IRI_NOPND], 1
        jne     .rettype
        xor     ecx, ecx
        call    value_type
        test    eax, eax
        jnz     .out
        mov     ecx, [r12+IRF_RET]
        call    ty_eq
        test    eax, eax
        jz      .rettype
        jmp     .ok
.br:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    block_ref
        jmp     .out
.cbr:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    value_type
        test    eax, eax
        jnz     .out
        cmp     edx, TY_BOOL
        jne     .optype
        mov     ecx, 1
        call    block_ref
        test    eax, eax
        jnz     .out
        mov     ecx, 2
        call    block_ref
        jmp     .out
.load:
        xor     ecx, ecx
        call    place_type
        test    eax, eax
        jnz     .out
        mov     ecx, edx
        mov     edx, [r14+IRI_TYPE]
        call    ty_eq
        test    eax, eax
        jz      .result
        jmp     .ok
.store:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    place_type
        test    eax, eax
        jnz     .out
        test    r8d, IR_GF_CONST
        jnz     .kind
        mov     I_A, edx
        mov     ecx, 1
        call    value_type
        test    eax, eax
        jnz     .out
        mov     ecx, I_A
        call    ty_eq
        test    eax, eax
        jz      .optype
        jmp     .ok
.call:
        xor     ecx, ecx
        call    operand
        cmp     eax, IRK_FUNC
        jne     .kind
        cmp     edx, [ir_nfuncs]
        jae     .funcref
        mov     eax, edx
        imul    rax, rax, IRF_SIZE
        lea     rcx, [ir_funcs]
        add     rax, rcx
        mov     I_CALLEE, rax
        ; the callee may not have been verified yet
        mov     ecx, [rax+IRF_NPARAM]
        cmp     ecx, IR_MAX_PARAMS
        ja      .args
        inc     ecx
        cmp     [r14+IRI_NOPND], ecx
        jne     .args
        mov     ecx, [rax+IRF_RET]
        mov     edx, [r14+IRI_TYPE]
        cmp     ecx, edx
        jne     .result
        call    type_class
        cmp     eax, 1
        je      .call_args
        cmp     eax, 2
        jne     .result
.call_args:
        mov     I_N, 0
.arg:
        mov     rax, I_CALLEE
        mov     ecx, I_N
        cmp     ecx, [rax+IRF_NPARAM]
        jae     .ok
        inc     ecx
        call    value_type
        test    eax, eax
        jnz     .out
        mov     rax, I_CALLEE
        mov     ecx, I_N
        mov     ecx, [rax+IRF_PTYPES+rcx*4]
        call    ty_eq
        test    eax, eax
        jz      .optype
        inc     I_N
        jmp     .arg
.ok:
        xor     eax, eax
        jmp     .out
.optype:
        mov     eax, IRE_OPTYPE
        jmp     .out
.result:
        mov     eax, IRE_RESULT
        jmp     .out
.rettype:
        mov     eax, IRE_RETTYPE
        jmp     .out
.kind:
        mov     eax, IRE_OPKIND
        jmp     .out
.funcref:
        mov     eax, IRE_FUNCREF
        jmp     .out
.args:
        mov     eax, IRE_ARGS
.out:
        leave
        ret
