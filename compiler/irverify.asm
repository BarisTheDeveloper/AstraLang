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
         db 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 1, 1, 2, 2, 1, 0, 1, 1
op_max:  db 0, 1, 1, 3, 2, 2, 2, 2, 2, 1, 2, 2 + IR_MAX_PARAMS
         db 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 1, 1, 2, 2, 1, 0, 1, 2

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
; check_init(rcx = global with a value) -> eax = 0 fine, 1 no such constant, 2 wrong type
;   An array has one constant for each value, one after the other.
; ---------------------------------------------------------------------------
check_init:
        ENTER_FN
        mov     eax, [rcx+IRG_INIT]
        mov     [rbp-8], rax            ; constant
        mov     ecx, [rcx+IRG_TYPE]
        mov     [rbp-16], ecx
        call    ty_size
        shr     eax, 3
        mov     [rbp-24], eax           ; values
.elem:
        mov     ecx, [rbp-16]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .const
        mov     ecx, [rbp-16]
        call    ty_elem
        mov     [rbp-16], eax
        jmp     .elem
.const:
        mov     rax, [rbp-8]
        cmp     eax, [ir_nconsts]
        jae     .range
        shl     rax, 4
        lea     rcx, [ir_consts]
        mov     ecx, [rcx+rax+IRC_TYPE]
        mov     edx, [rbp-16]
        call    ty_eq
        test    eax, eax
        jz      .type
        inc     qword [rbp-8]
        dec     dword [rbp-24]
        jg      .const
        xor     eax, eax
        leave
        ret
.range:
        mov     eax, 1
        leave
        ret
.type:
        mov     eax, 2
        leave
        ret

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
        mov     ecx, ebx
        shl     rcx, IRG_SHIFT
        mov     ecx, [rax+rcx+IRG_TYPE]
        call    type_class
        cmp     eax, 2
        jb      .type
        inc     ebx
        jmp     .global

        ; ---- constants: scalar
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
        jne     .not_string
        mov     eax, [rsi+IRC_SLEN]     ; length + 1, and bytes if any
        dec     eax
        cmp     eax, TY_MAX_BYTES
        ja      .constval
        test    eax, eax
        jz      .const_ok
        cmp     qword [rsi+IRC_VALUE], 0
        je      .constval
        jmp     .const_ok
.not_string:
        cmp     eax, TY_FLOAT
        je      .const_ok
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
        xor     ebx, ebx
.init:
        cmp     ebx, [ir_nglobals]
        jae     .functions
        mov     eax, ebx
        shl     rax, IRG_SHIFT
        lea     rsi, [ir_globals]
        add     rsi, rax
        mov     eax, [rsi+IRG_INIT]
        cmp     eax, -1
        je      .init_next
        mov     rcx, rsi
        call    check_init
        cmp     eax, 1
        je      .range
        ja      .type
.init_next:
        inc     ebx
        jmp     .init
.functions:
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
        test    eax, eax
        jz      .type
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
        shl     rax, IRG_SHIFT
        mov     r8d, [rcx+rax+IRG_FLAGS]
        mov     edx, [rcx+rax+IRG_TYPE]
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
; ptr_value(ecx = n) -> eax = 0, edx = the pointee type, r8d = the pointer type
;   of value operand n, or an error code
; ---------------------------------------------------------------------------
ptr_value:
        ENTER_FN
        call    value_type
        test    eax, eax
        jnz     .out
        mov     [rbp-8], edx
        mov     ecx, edx
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .type
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     edx, eax
        mov     r8d, [rbp-8]
        xor     eax, eax
.out:
        leave
        ret
.type:
        mov     eax, IRE_OPTYPE
        leave
        ret

; result_points_to(ecx = type) -> eax = 0 when the result is a pointer to it
result_points_to:
        ENTER_FN
        mov     [rbp-8], ecx
        mov     ecx, [r14+IRI_TYPE]
        call    type_class              ; also rejects an unregistered id
        cmp     eax, 2
        jne     .bad
        mov     ecx, [r14+IRI_TYPE]
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .bad
        mov     ecx, [r14+IRI_TYPE]
        call    ty_elem
        mov     ecx, eax
        mov     edx, [rbp-8]
        call    ty_eq
        test    eax, eax
        jz      .bad
        xor     eax, eax
        leave
        ret
.bad:
        mov     eax, IRE_RESULT
        leave
        ret

; agg_local(ecx = n, edx = type) -> eax = 0 when operand n is a local of the
; aggregate type edx
agg_local:
        ENTER_FN
        mov     [rbp-8], edx
        call    operand
        cmp     eax, IRK_LOCAL
        jne     .kind
        cmp     edx, [r12+IRF_NLOCAL]
        jae     .index
        mov     eax, [r12+IRF_LOCAL0]
        add     eax, edx
        lea     rcx, [ir_locals]
        mov     ecx, [rcx+rax*IRL_SIZE+IRL_TYPE]
        mov     edx, [rbp-8]
        call    ty_eq
        test    eax, eax
        jz      .type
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
.type:
        mov     eax, IRE_OPTYPE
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
%define I_B     dword [rbp-32]          ; type kind, or a second type
%define I_BASE  dword [rbp-40]          ; first argument operand of a call
        lea     rax, [op_check]
        mov     rax, [rax+rbx*8]
        jmp     rax

        ; ---- two values of one type
.binary:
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
        cmp     ebx, IROP_CMPEQ         ; any scalar type
        je      .compare
        cmp     eax, TY_INT
        je      .numeric
        cmp     eax, TY_FLOAT
        jne     .optype
        cmp     ebx, IROP_MOD           ; `%`, the bit operators and shifts
        jb      .numeric                ; are Int only
        cmp     ebx, IROP_SHR
        jbe     .optype
.numeric:
        cmp     ebx, IROP_CMPLT
        je      .compare
        cmp     ebx, IROP_CMPLE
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

        ; ---- Float negation, Int to Float
.neg:
        cmp     dword [r14+IRI_TYPE], TY_FLOAT
        jne     .result
        xor     ecx, ecx
        call    value_type
        test    eax, eax
        jnz     .out
        cmp     edx, TY_FLOAT
        jne     .optype
        jmp     .ok
.itof:
        cmp     dword [r14+IRI_TYPE], TY_FLOAT
        jne     .result
        xor     ecx, ecx
        call    value_type
        test    eax, eax
        jnz     .out
        cmp     edx, TY_INT
        jne     .optype
        jmp     .ok

        ; ---- addresses
.addr:                                  ; of a local or global of any type
        xor     ecx, ecx
        call    operand
        cmp     eax, IRK_LOCAL
        je      .addr_local
        cmp     eax, IRK_GLOBAL
        jne     .kind
        cmp     edx, [ir_nglobals]
        jae     .opindex
        mov     eax, edx
        shl     rax, IRG_SHIFT
        lea     rcx, [ir_globals]
        mov     ecx, [rcx+rax+IRG_TYPE]
        jmp     .addr_of
.addr_local:
        cmp     edx, [r12+IRF_NLOCAL]
        jae     .opindex
        mov     eax, [r12+IRF_LOCAL0]
        add     eax, edx
        lea     rcx, [ir_locals]
        mov     ecx, [rcx+rax*IRL_SIZE+IRL_TYPE]
.addr_of:
        call    result_points_to
        jmp     .out
.field:                                 ; pointer to struct, constant offset
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     I_A, edx
        mov     ecx, edx
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .optype
        mov     ecx, 1
        call    operand
        cmp     eax, IRK_CONST
        jne     .kind
        cmp     edx, [ir_nconsts]
        jae     .opindex
        mov     eax, edx
        shl     rax, 4
        lea     rcx, [ir_consts]
        add     rax, rcx
        cmp     dword [rax+IRC_TYPE], TY_INT
        jne     .optype
        mov     rax, [rax+IRC_VALUE]
        mov     ecx, TY_MAX_BYTES
        cmp     rax, rcx                ; unsigned: a negative offset fails too
        ja      .opindex
        mov     I_N, eax
        mov     ecx, [r14+IRI_TYPE]
        call    type_class
        cmp     eax, 2
        jne     .result
        mov     ecx, [r14+IRI_TYPE]
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .result
        mov     ecx, [r14+IRI_TYPE]
        call    ty_elem
        mov     ecx, eax
        call    ty_size
        add     eax, I_N
        mov     I_N, eax                ; end of the field
        mov     ecx, I_A
        call    ty_size
        cmp     I_N, eax
        ja      .opindex
        jmp     .ok
.index:                                 ; pointer to array, Int index
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     I_A, edx
        mov     ecx, edx
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .optype
        mov     ecx, 1
        call    value_type
        test    eax, eax
        jnz     .out
        cmp     edx, TY_INT
        jne     .optype
        mov     ecx, I_A
        call    ty_elem
        mov     ecx, eax
        call    result_points_to
        jmp     .out
.nonnull:
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        cmp     r8d, [r14+IRI_TYPE]
        jne     .result
        jmp     .ok
.ldind:
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     I_A, edx
        mov     ecx, edx
        call    type_class
        cmp     eax, 2
        jne     .optype
        mov     ecx, I_A
        mov     edx, [r14+IRI_TYPE]
        call    ty_eq
        test    eax, eax
        jz      .result
        jmp     .ok
.stind:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     I_A, edx
        mov     ecx, 1
        call    value_type              ; a value is scalar, so the pointee is
        test    eax, eax
        jnz     .out
        mov     ecx, I_A
        call    ty_eq
        test    eax, eax
        jz      .optype
        jmp     .ok
.copy:                                  ; two pointers to one aggregate type
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     I_A, edx
        mov     ecx, 1
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     ecx, I_A
        call    ty_eq
        test    eax, eax
        jz      .optype
        jmp     .aggregate
.zero:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    ptr_value
        test    eax, eax
        jnz     .out
        mov     I_A, edx
.aggregate:
        mov     ecx, I_A
        call    type_class
        cmp     eax, 3
        jne     .optype
        jmp     .ok
.new:                                   ; no operand; Ptr[T] of a complete T
        mov     ecx, [r14+IRI_TYPE]
        call    type_class
        cmp     eax, 2
        jne     .result
        mov     ecx, [r14+IRI_TYPE]
        call    ty_kind
        cmp     eax, TY_PTR
        jne     .result
        mov     ecx, [r14+IRI_TYPE]
        call    ty_elem
        mov     ecx, eax
        call    type_class
        cmp     eax, 2
        jb      .result
        jmp     .ok
.delete:
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    ptr_value
        jmp     .out
.print:                                 ; mode 1..4, then at most one value
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        xor     ecx, ecx
        call    operand
        cmp     eax, IRK_CONST
        jne     .kind
        cmp     edx, [ir_nconsts]
        jae     .opindex
        mov     eax, edx
        shl     rax, 4
        lea     rcx, [ir_consts]
        add     rax, rcx
        cmp     dword [rax+IRC_TYPE], TY_INT
        jne     .optype
        mov     rax, [rax+IRC_VALUE]
        dec     rax
        cmp     rax, 3
        ja      .opindex
        cmp     dword [r14+IRI_NOPND], 2
        jne     .ok
        mov     ecx, 1
        call    value_type
        test    eax, eax
        jnz     .out
        mov     ecx, edx
        call    ty_kind
        cmp     eax, TY_INT
        jb      .optype
        cmp     eax, TY_CHAR
        ja      .optype
        jmp     .ok

        ; ---- control flow, places, calls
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
        mov     ecx, [r12+IRF_RET]
        call    type_class
        cmp     eax, 3
        je      .ret_aggregate
        xor     ecx, ecx
        call    value_type
        test    eax, eax
        jnz     .out
        mov     ecx, [r12+IRF_RET]
        call    ty_eq
        test    eax, eax
        jz      .rettype
        jmp     .ok
.ret_aggregate:                         ; the operand points at the result
        xor     ecx, ecx
        call    ptr_value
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
        cmp     dword [rax+IRF_NPARAM], IR_MAX_PARAMS
        ja      .args
        mov     ecx, [rax+IRF_RET]
        call    type_class
        mov     I_B, eax
        test    eax, eax
        jz      .result
        mov     I_BASE, 1               ; first argument operand
        cmp     eax, 3
        jne     .call_count
        mov     I_BASE, 2               ; operand 1 receives the aggregate
.call_count:
        mov     rax, I_CALLEE
        mov     ecx, [rax+IRF_NPARAM]
        add     ecx, I_BASE
        cmp     [r14+IRI_NOPND], ecx
        jne     .args
        cmp     I_B, 3
        jne     .call_scalar_result
        cmp     dword [r14+IRI_TYPE], TY_VOID
        jne     .result
        mov     ecx, 1
        mov     rax, I_CALLEE
        mov     edx, [rax+IRF_RET]
        call    agg_local
        test    eax, eax
        jnz     .out
        jmp     .call_args
.call_scalar_result:
        mov     rax, I_CALLEE
        mov     ecx, [rax+IRF_RET]
        cmp     ecx, [r14+IRI_TYPE]
        jne     .result
.call_args:
        mov     I_N, 0
.arg:
        mov     rax, I_CALLEE
        mov     ecx, I_N
        cmp     ecx, [rax+IRF_NPARAM]
        jae     .ok
        mov     ecx, [rax+IRF_PTYPES+rcx*4]
        mov     I_A, ecx
        call    type_class
        cmp     eax, 3
        je      .arg_aggregate
        cmp     eax, 2
        jne     .optype
        mov     ecx, I_N
        add     ecx, I_BASE
        call    value_type
        test    eax, eax
        jnz     .out
        mov     ecx, I_A
        call    ty_eq
        test    eax, eax
        jz      .optype
        jmp     .arg_next
.arg_aggregate:                         ; the callee copies this local
        mov     ecx, I_N
        add     ecx, I_BASE
        mov     edx, I_A
        call    agg_local
        test    eax, eax
        jnz     .out
.arg_next:
        inc     I_N
        jmp     .arg

.ok:
        xor     eax, eax
        jmp     .out
.optype:
        mov     eax, IRE_OPTYPE
        jmp     .out
.opindex:
        mov     eax, IRE_OPINDEX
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

section .rdata
align 8
op_check:                               ; by opcode; 0 is rejected earlier
        dq 0, check_inst.ret, check_inst.br, check_inst.cbr
        dq check_inst.binary, check_inst.binary, check_inst.binary      ; add sub mul
        dq check_inst.binary, check_inst.binary                         ; cmpeq cmplt
        dq check_inst.load, check_inst.store, check_inst.call
        dq check_inst.binary, check_inst.binary                         ; div mod
        dq check_inst.binary, check_inst.binary, check_inst.binary      ; and or xor
        dq check_inst.binary, check_inst.binary, check_inst.binary      ; shl shr cmple
        dq check_inst.neg, check_inst.itof, check_inst.addr, check_inst.field
        dq check_inst.index, check_inst.nonnull, check_inst.ldind, check_inst.stind
        dq check_inst.copy, check_inst.zero, check_inst.new, check_inst.delete
        dq check_inst.print
section .text
