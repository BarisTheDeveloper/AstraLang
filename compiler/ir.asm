; ============================================================================
;  compiler/ir.asm -- storage and builder of the typed IR
;
;  Fixed tables, append only (docs/IR_STORAGE_DESIGN.md). Every routine here is
;  a leaf that uses volatile registers only. A call that fails returns -1,
;  changes nothing and records the first failure in ir_status.
; ============================================================================

default rel
bits 64
%include "ir.inc"
%include "astra.inc"

global ir_funcs, ir_globals, ir_consts, ir_locals, ir_blocks, ir_insts, ir_opnds
global ir_nfuncs, ir_nglobals, ir_nconsts, ir_nlocals, ir_nblocks, ir_ninsts
global ir_nopnds, ir_status, ir_line, ir_col
global ir_reset, ir_func_new, ir_func_param, ir_global_new, ir_const_new
global ir_body_begin, ir_local_new, ir_block_new, ir_inst_new, ir_exact, ir_operand, ir_patch
global ir_global_init, ir_const_str
global ir_cap_consts, ir_cap_fnlocals, ir_cap_blocks

section .data
; the limits the builder enforces; tests lower them to reach a limit with a small
; source. They are never changed by ir_reset.
ir_cap_consts:   dd IR_MAX_CONSTS
ir_cap_fnlocals: dd IR_MAX_FNLOCALS
ir_cap_blocks:   dd IR_MAX_BLOCKS

section .bss
alignb 16
ir_funcs:       resb IR_MAX_FUNCS * IRF_SIZE
ir_globals:     resb IR_MAX_GLOBALS * IRG_SIZE
ir_consts:      resb IR_MAX_CONSTS * IRC_SIZE
ir_locals:      resb IR_MAX_LOCALS * IRL_SIZE
ir_blocks:      resb IR_MAX_BLOCKS * IRB_SIZE
ir_insts:       resb IR_MAX_INSTS * IRI_SIZE
ir_opnds:       resb IR_MAX_OPNDS * IRO_SIZE

ir_nfuncs:      resd 1
ir_nglobals:    resd 1
ir_nconsts:     resd 1
ir_nlocals:     resd 1
ir_nblocks:     resd 1
ir_ninsts:      resd 1
ir_nopnds:      resd 1
ir_status:      resd 1
ir_line:        resd 1          ; source position given to new instructions
ir_col:         resd 1
ir_nbody:       resd 1          ; bodies opened; the next one is this function
ir_cur_blk:     resd 1          ; module index of the open block, -1 = none
ir_cur_ins:     resd 1          ; module index of the open instruction, -1 = none

section .text

; ir_fail(eax = code) -> eax = -1
ir_fail:
        cmp     dword [ir_status], 0
        jne     .kept
        mov     [ir_status], eax
.kept:
        mov     eax, -1
        ret

%macro FAIL 1
        mov     eax, %1
        jmp     ir_fail
%endmacro

; ir_reset() -- an empty module
ir_reset:
        xor     eax, eax
        mov     [ir_nfuncs], eax
        mov     [ir_nglobals], eax
        mov     [ir_nconsts], eax
        mov     [ir_nlocals], eax
        mov     [ir_nblocks], eax
        mov     [ir_ninsts], eax
        mov     [ir_nopnds], eax
        mov     [ir_status], eax
        mov     [ir_line], eax
        mov     [ir_col], eax
        mov     [ir_nbody], eax
        mov     dword [ir_cur_blk], -1
        mov     dword [ir_cur_ins], -1
        ret

; ir_func_new(rcx = name, edx = name length, r8d = return type) -> eax = index
ir_func_new:
        mov     eax, [ir_nfuncs]
        cmp     eax, IR_MAX_FUNCS
        jae     .full
        mov     r9d, eax
        imul    rax, rax, IRF_SIZE
        lea     r10, [ir_funcs]
        add     r10, rax
        xor     eax, eax
%assign off 0
%rep IRF_SIZE / 8
        mov     [r10+off], rax
%assign off off+8
%endrep
        mov     [r10+IRF_NAME], rcx
        mov     [r10+IRF_NLEN], edx
        mov     [r10+IRF_RET], r8d
        inc     dword [ir_nfuncs]
        mov     eax, r9d
        ret
.full:
        FAIL    IRE_LIMIT_FUNCS

; ir_func_param(ecx = function, edx = type) -> eax = parameter number
ir_func_param:
        cmp     ecx, [ir_nfuncs]
        jae     .bad
        mov     eax, ecx
        imul    rax, rax, IRF_SIZE
        lea     r10, [ir_funcs]
        add     r10, rax
        cmp     dword [r10+IRF_BODY], 0
        jne     .bad
        mov     eax, [r10+IRF_NPARAM]
        cmp     eax, IR_MAX_PARAMS
        jae     .full
        mov     [r10+IRF_PTYPES+rax*4], edx
        inc     dword [r10+IRF_NPARAM]
        ret
.bad:
        FAIL    IRE_BUILD
.full:
        FAIL    IRE_LIMIT_PARAMS

; ir_global_new(ecx = type, edx = flags) -> eax = index
ir_global_new:
        mov     eax, [ir_nglobals]
        cmp     eax, IR_MAX_GLOBALS
        jae     .full
        lea     r10, [ir_globals]
        mov     r9d, eax
        shl     rax, IRG_SHIFT
        add     r10, rax
        mov     [r10+IRG_TYPE], ecx
        mov     [r10+IRG_FLAGS], edx
        mov     dword [r10+IRG_INIT], -1
        mov     dword [r10+12], 0
        inc     dword [ir_nglobals]
        mov     eax, r9d
        ret
.full:
        FAIL    IRE_LIMIT_GLOBALS

; ir_const_new(ecx = type, rdx = value bits) -> eax = index
ir_const_new:
        mov     eax, [ir_nconsts]
        cmp     eax, [ir_cap_consts]
        jae     .full
        mov     r9d, eax
        shl     rax, 4                          ; IRC_SIZE
        lea     r10, [ir_consts]
        add     r10, rax
        mov     qword [r10], 0
        mov     [r10+IRC_TYPE], ecx
        mov     [r10+IRC_VALUE], rdx
        inc     dword [ir_nconsts]
        mov     eax, r9d
        ret
.full:
        FAIL    IRE_LIMIT_CONSTS

; ir_const_str(rcx = bytes, edx = length) -> eax = index of a String constant.
; The bytes are borrowed from the source, as function names are.
ir_const_str:
        mov     r8, rcx
        mov     r11d, edx
        mov     ecx, TY_STRING
        mov     rdx, r8
        call    ir_const_new
        cmp     eax, -1
        je      .done
        mov     r9d, eax
        shl     rax, 4
        lea     r10, [ir_consts]
        inc     r11d
        mov     [r10+rax+IRC_SLEN], r11d
        mov     eax, r9d
.done:
        ret

; ir_global_init(ecx = global, edx = constant) -> eax = 0
ir_global_init:
        cmp     ecx, [ir_nglobals]
        jae     .bad
        mov     eax, ecx
        shl     rax, IRG_SHIFT
        lea     r10, [ir_globals]
        mov     [r10+rax+IRG_INIT], edx
        xor     eax, eax
        ret
.bad:
        FAIL    IRE_BUILD

; ir_body_begin(ecx = function) -> eax = 0. Bodies are built in function order;
; the parameters become locals 0 .. n-1.
ir_body_begin:
        cmp     ecx, [ir_nfuncs]
        jae     .bad
        cmp     ecx, [ir_nbody]
        jne     .bad
        mov     eax, ecx
        imul    rax, rax, IRF_SIZE
        lea     r10, [ir_funcs]
        add     r10, rax
        mov     r8d, [r10+IRF_NPARAM]
        cmp     r8d, IR_MAX_PARAMS
        ja      .bad
        mov     eax, [ir_nlocals]
        mov     r9d, IR_MAX_LOCALS
        sub     r9d, eax
        cmp     r8d, r9d
        ja      .full
        mov     [r10+IRF_LOCAL0], eax
        mov     [r10+IRF_NLOCAL], r8d
        mov     edx, [ir_nblocks]
        mov     [r10+IRF_BLOCK0], edx
        mov     dword [r10+IRF_NBLOCK], 0
        mov     dword [r10+IRF_BODY], 1
        lea     r11, [ir_locals]
        xor     ecx, ecx
.param:
        cmp     ecx, r8d
        jae     .done
        mov     edx, [r10+IRF_PTYPES+rcx*4]
        mov     [r11+rax*IRL_SIZE+IRL_TYPE], edx
        mov     dword [r11+rax*IRL_SIZE+IRL_FLAGS], 0
        inc     eax
        inc     ecx
        jmp     .param
.done:
        mov     [ir_nlocals], eax
        inc     dword [ir_nbody]
        mov     dword [ir_cur_blk], -1
        mov     dword [ir_cur_ins], -1
        xor     eax, eax
        ret
.bad:
        FAIL    IRE_BUILD
.full:
        FAIL    IRE_LIMIT_LOCALS

; the open function's record in r10; jumps to %1 when no body is open
%macro CUR_FUNC 1
        mov     eax, [ir_nbody]
        test    eax, eax
        jz      %1
        dec     eax
        imul    rax, rax, IRF_SIZE
        lea     r10, [ir_funcs]
        add     r10, rax
%endmacro

; ir_local_new(ecx = type) -> eax = index within the function
ir_local_new:
        CUR_FUNC .bad
        mov     r9d, [r10+IRF_NLOCAL]
        cmp     r9d, [ir_cap_fnlocals]
        jae     .fnfull
        mov     eax, [ir_nlocals]
        cmp     eax, IR_MAX_LOCALS
        jae     .full
        lea     r11, [ir_locals]
        mov     [r11+rax*IRL_SIZE+IRL_TYPE], ecx
        mov     dword [r11+rax*IRL_SIZE+IRL_FLAGS], 0
        inc     dword [ir_nlocals]
        inc     dword [r10+IRF_NLOCAL]
        mov     eax, r9d
        ret
.bad:
        FAIL    IRE_BUILD
.fnfull:
        FAIL    IRE_LIMIT_FNLOCALS
.full:
        FAIL    IRE_LIMIT_LOCALS

; ir_block_new() -> eax = index within the function
ir_block_new:
        CUR_FUNC .bad
        mov     eax, [ir_nblocks]
        cmp     eax, [ir_cap_blocks]
        jae     .full
        mov     [ir_cur_blk], eax
        mov     dword [ir_cur_ins], -1
        shl     rax, 4                          ; IRB_SIZE
        lea     r11, [ir_blocks]
        add     r11, rax
        mov     eax, [ir_ninsts]
        mov     [r11+IRB_INST0], eax
        mov     dword [r11+IRB_NINST], 0
        mov     eax, [ir_nbody]
        dec     eax
        mov     [r11+IRB_FUNC], eax
        mov     dword [r11+12], 0
        inc     dword [ir_nblocks]
        mov     eax, [r10+IRF_NBLOCK]
        inc     dword [r10+IRF_NBLOCK]
        ret
.bad:
        FAIL    IRE_BUILD
.full:
        FAIL    IRE_LIMIT_BLOCKS

; ir_exact() -- the newest instruction, an add, sub or mul, cannot overflow; or a
; `new`, for a variable (astra_hvar). Keeps rax.
ir_exact:
        mov     edx, [ir_cur_ins]
        shl     rdx, 5
        lea     rcx, [ir_insts]
        or      dword [rcx+rdx+IRI_FLAGS], IRIF_EXACT
        ret

; ir_inst_new(ecx = opcode, edx = result type) -> eax = module index
ir_inst_new:
        mov     r9d, [ir_cur_blk]
        cmp     r9d, -1
        je      .bad
        mov     eax, [ir_ninsts]
        cmp     eax, IR_MAX_INSTS
        jae     .full
        mov     r8d, eax
        shl     rax, 5                          ; IRI_SIZE
        lea     r10, [ir_insts]
        add     r10, rax
        xor     eax, eax
        mov     [r10+16], rax
        mov     [r10+24], rax
        mov     [r10+IRI_OP], ecx
        mov     [r10+IRI_TYPE], edx
        mov     eax, [ir_nopnds]
        mov     [r10+IRI_OPND0], eax
        mov     dword [r10+IRI_NOPND], 0
        mov     eax, [ir_line]
        mov     [r10+IRI_LINE], eax
        mov     eax, [ir_col]
        mov     [r10+IRI_COL], eax
        shl     r9, 4
        lea     r11, [ir_blocks]
        inc     dword [r11+r9+IRB_NINST]
        inc     dword [ir_ninsts]
        mov     [ir_cur_ins], r8d
        mov     eax, r8d
        ret
.bad:
        FAIL    IRE_BUILD
.full:
        FAIL    IRE_LIMIT_INSTS

; ir_operand(ecx = kind, edx = index) -> eax = 0, appended to the last instruction
ir_operand:
        mov     r9d, [ir_cur_ins]
        cmp     r9d, -1
        je      .bad
        mov     eax, [ir_nopnds]
        cmp     eax, IR_MAX_OPNDS
        jae     .full
        lea     r10, [ir_opnds]
        mov     [r10+rax*IRO_SIZE+IRO_KIND], ecx
        mov     [r10+rax*IRO_SIZE+IRO_INDEX], edx
        inc     dword [ir_nopnds]
        shl     r9, 5
        lea     r11, [ir_insts]
        inc     dword [r11+r9+IRI_NOPND]
        xor     eax, eax
        ret
.bad:
        FAIL    IRE_BUILD
.full:
        FAIL    IRE_LIMIT_OPNDS

; ir_patch(ecx = operand number, edx = block) -> eax = 0. Fills in a branch
; target that was not yet known; only a BLOCK operand can be changed.
ir_patch:
        cmp     ecx, [ir_nopnds]
        jae     .bad
        lea     r10, [ir_opnds]
        mov     eax, ecx
        cmp     dword [r10+rax*IRO_SIZE+IRO_KIND], IRK_BLOCK
        jne     .bad
        mov     [r10+rax*IRO_SIZE+IRO_INDEX], edx
        xor     eax, eax
        ret
.bad:
        FAIL    IRE_BUILD
