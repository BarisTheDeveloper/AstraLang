; ============================================================================
;  compiler/iropt.asm -- optional, local optimisation of verified IR
;
;  iropt_run(ecx = first instruction, edx = one past the last, r8d = enabled)
;  fills, for the instructions of one function:
;    opt_const[i] = 1  the value is the constant opt_value[i]
;    opt_dead[i]  = 1  the instruction is pure and its value is never used
;  The IR itself is not changed. Anything that can trap, call or write memory
;  is never removed. Float and String operations are not folded.
;  With r8d = 0 both tables are cleared.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"

extern ir_insts, ir_opnds, ir_consts

global iropt_run, opt_const, opt_dead, opt_value

section .bss
opt_value:  resq IR_MAX_INSTS
opt_uses:   resd IR_MAX_INSTS
opt_const:  resb IR_MAX_INSTS
opt_dead:   resb IR_MAX_INSTS

section .text

; known(r9 = operand address) -> CF = 0 and rax = the Int/Bool/Char constant,
; or CF = 1. Clobbers rax, rdx.
known:
        mov     edx, [r9+IRO_INDEX]
        cmp     dword [r9+IRO_KIND], IRK_CONST
        je      .const
        cmp     dword [r9+IRO_KIND], IRK_VALUE
        jne     .no
        lea     rax, [opt_const]
        cmp     byte [rax+rdx], 0
        je      .no
        lea     rax, [opt_value]
        mov     rax, [rax+rdx*8]
        clc
        ret
.const:
        shl     rdx, 4                          ; IRC_SIZE
        lea     rax, [ir_consts]
        add     rdx, rax
        mov     eax, [rdx+IRC_TYPE]
        cmp     eax, TY_INT
        je      .take
        cmp     eax, TY_BOOL
        je      .take
        cmp     eax, TY_CHAR
        jne     .no
.take:
        mov     rax, [rdx+IRC_VALUE]
        clc
        ret
.no:
        stc
        ret

iropt_run:
        push    rbx
        push    r12
        push    r13
        mov     r12d, ecx               ; first
        mov     r13d, edx               ; end
        mov     ebx, r8d

        mov     ecx, r12d
.clear:
        cmp     ecx, r13d
        jae     .cleared
        lea     rax, [opt_const]
        mov     byte [rax+rcx], 0
        lea     rax, [opt_dead]
        mov     byte [rax+rcx], 0
        lea     rax, [opt_uses]
        mov     dword [rax+rcx*4], 0
        inc     ecx
        jmp     .clear
.cleared:
        test    ebx, ebx
        jz      .done

        ; ---- forward: fold integer operations on constants
        mov     ecx, r12d
.fold:
        cmp     ecx, r13d
        jae     .uses
        mov     eax, ecx
        shl     rax, 5
        lea     r10, [ir_insts]
        add     r10, rax
        mov     r11d, [r10+IRI_OP]
        cmp     dword [r10+IRI_NOPND], 2
        jne     .fold_next
        mov     r9d, [r10+IRI_OPND0]
        lea     rax, [ir_opnds]
        lea     r9, [rax+r9*8]
        call    known
        jc      .fold_next
        mov     r8, rax
        add     r9, IRO_SIZE
        call    known
        jc      .fold_next
        cmp     r11d, IROP_ADD
        jne     .f_sub
        add     r8, rax
        jmp     .folded
.f_sub:
        cmp     r11d, IROP_SUB
        jne     .f_mul
        sub     r8, rax
        jmp     .folded
.f_mul:
        cmp     r11d, IROP_MUL
        jne     .f_and
        imul    r8, rax
        jmp     .folded
.f_and:
        cmp     r11d, IROP_AND
        jne     .f_or
        and     r8, rax
        jmp     .folded
.f_or:
        cmp     r11d, IROP_OR
        jne     .f_xor
        or      r8, rax
        jmp     .folded
.f_xor:
        cmp     r11d, IROP_XOR
        jne     .f_eq
        xor     r8, rax
        jmp     .folded
.f_eq:
        xor     edx, edx
        cmp     r11d, IROP_CMPEQ
        jne     .f_lt
        cmp     r8, rax
        sete    dl
        jmp     .flag
.f_lt:
        cmp     r11d, IROP_CMPLT
        jne     .f_le
        cmp     r8, rax
        setl    dl
        jmp     .flag
.f_le:
        cmp     r11d, IROP_CMPLE
        jne     .fold_next
        cmp     r8, rax
        setle   dl
.flag:
        mov     r8, rdx
.folded:
        lea     rax, [opt_value]
        mov     [rax+rcx*8], r8
        lea     rax, [opt_const]
        mov     byte [rax+rcx], 1
.fold_next:
        inc     ecx
        jmp     .fold

        ; ---- count the uses left by instructions that will be emitted
.uses:
        mov     ecx, r13d
.back:
        cmp     ecx, r12d
        jbe     .done
        dec     ecx
        mov     eax, ecx
        shl     rax, 5
        lea     r10, [ir_insts]
        add     r10, rax
        lea     rax, [opt_const]
        cmp     byte [rax+rcx], 0
        jne     .back                   ; folded: its operands are not read
        mov     eax, [r10+IRI_OP]
        lea     rdx, [opt_uses]
        cmp     dword [rdx+rcx*4], 0
        jne     .count
        ; unused: drop it when it cannot trap or touch anything
        cmp     eax, IROP_ADD
        je      .dead
        cmp     eax, IROP_SUB
        je      .dead
        cmp     eax, IROP_MUL
        je      .dead
        cmp     eax, IROP_AND
        je      .dead
        cmp     eax, IROP_OR
        je      .dead
        cmp     eax, IROP_XOR
        je      .dead
        cmp     eax, IROP_CMPEQ
        je      .dead
        cmp     eax, IROP_CMPLT
        je      .dead
        cmp     eax, IROP_CMPLE
        je      .dead
        cmp     eax, IROP_NEG
        je      .dead
        cmp     eax, IROP_ITOF
        je      .dead
        cmp     eax, IROP_LOAD
        je      .dead
        cmp     eax, IROP_ADDR
        je      .dead
.count:
        mov     r8d, [r10+IRI_OPND0]
        mov     r9d, [r10+IRI_NOPND]
        lea     r11, [ir_opnds]
        lea     r8, [r11+r8*8]
.operand:
        test    r9d, r9d
        jz      .back
        cmp     dword [r8+IRO_KIND], IRK_VALUE
        jne     .skip
        mov     eax, [r8+IRO_INDEX]
        inc     dword [rdx+rax*4]
.skip:
        add     r8, IRO_SIZE
        dec     r9d
        jmp     .operand
.dead:
        lea     rax, [opt_dead]
        mov     byte [rax+rcx], 1
        jmp     .back

.done:
        pop     r13
        pop     r12
        pop     rbx
        ret
