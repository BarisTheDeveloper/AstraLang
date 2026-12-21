; ============================================================================
;  compiler/irframe.asm -- where the locals of one IR function live
;
;  irframe_layout(rcx = function record, edx = first instruction, r8d = end,
;                 r9 = bytes already used below rbp)
;    -> rax = bytes used below rbp with the locals, or -1 when over the limit
;  fills local_off: local i occupies [rbp - local_off[i], +size).
;
;  Scalars get a slot each. A struct or array shares space with another whose
;  live range does not overlap, unless its address can outlive the block it was
;  taken in (stored, passed to a call or returned): then it keeps its space, so
;  a stale pointer never reaches another variable.
;
;  The live range runs from the first to the last instruction naming the local,
;  through every use of a pointer derived from it, and to the end of any loop it
;  is live into. Every variable is written where it is declared, so nothing
;  older is ever read from a shared slot.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"

extern ir_blocks, ir_insts, ir_opnds, ir_locals

global irframe_layout, local_off, fr_skip

%define FRAME_MAX   (0x2000000 + 0x12000)   ; 32 MiB and the scalar temporaries
%define NONE        -1
%define SHARE_SCALARS 1024      ; scalars share slots up to this many locals

section .bss
local_off:      resd IR_MAX_FNLOCALS
fr_skip:        resb IR_MAX_FNLOCALS    ; input: 1 = lives in a register, no frame space
l_start:        resd IR_MAX_FNLOCALS
l_end:          resd IR_MAX_FNLOCALS
l_size:         resq IR_MAX_FNLOCALS
l_depth:        resq IR_MAX_FNLOCALS    ; offset of an aggregate in its area
l_flags:        resb IR_MAX_FNLOCALS    ; 1 = aggregate, 2 = escapes
origin:         resd IR_MAX_INSTS       ; local a pointer value points into
loop_start:     resd IR_MAX_BLOCKS
loop_end:       resd IR_MAX_BLOCKS
nloops:         resd 1
fr_func:        resq 1
fr_first:       resd 1
fr_end:         resd 1
fr_base:        resq 1
fr_nlocals:     resd 1
fr_hidden:      resd 1                  ; the result is returned through memory

section .text

; touch(eax = local, ecx = instruction): widen its live range
touch:
        lea     r10, [l_start]
        cmp     ecx, [r10+rax*4]
        jae     .end
        mov     [r10+rax*4], ecx
.end:
        lea     r10, [l_end]
        cmp     dword [r10+rax*4], NONE
        je      .set
        cmp     ecx, [r10+rax*4]
        jbe     .done
.set:
        mov     [r10+rax*4], ecx
.done:
        ret

; sizes and kinds of the locals
measure:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        xor     ebx, ebx
.next:
        cmp     ebx, [fr_nlocals]
        jae     .done
        mov     rax, [fr_func]
        mov     eax, [rax+IRF_LOCAL0]
        add     eax, ebx
        lea     rdx, [ir_locals]
        mov     r12d, [rdx+rax*IRL_SIZE+IRL_TYPE]
        lea     rax, [l_flags]
        mov     byte [rax+rbx], 0
        lea     rax, [l_start]
        mov     dword [rax+rbx*4], NONE
        lea     rax, [l_end]
        mov     dword [rax+rbx*4], NONE
        mov     ecx, r12d
        sub     rsp, 32
        call    ty_kind
        add     rsp, 32
        cmp     eax, TY_STRUCT
        je      .agg
        cmp     eax, TY_ARRAY
        je      .agg
        cmp     dword [fr_nlocals], SHARE_SCALARS
        ja      .size                   ; keep the fit (quadratic) small
.agg:
        lea     rax, [l_flags]
        mov     byte [rax+rbx], 1
.size:
        mov     ecx, r12d
        sub     rsp, 32
        call    ty_size
        add     rsp, 32
        add     rax, 7
        and     rax, -8
        mov     ecx, 8
        cmp     rax, rcx
        cmovb   rax, rcx
        lea     rdx, [l_size]
        mov     [rdx+rbx*8], rax
        inc     ebx
        jmp     .next
.done:
        pop     r12
        pop     rbx
        pop     rbp
        ret

; live ranges, escapes and loops, from one pass over the instructions
ranges:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 24
        mov     dword [nloops], 0
        ; parameters are written on entry
        mov     rax, [fr_func]
        xor     ebx, ebx
.param:
        cmp     ebx, [rax+IRF_NPARAM]
        jae     .params_done
        push    rax
        mov     eax, ebx
        mov     ecx, [fr_first]
        call    touch
        pop     rax
        inc     ebx
        jmp     .param
.params_done:
        xor     r15d, r15d              ; block, function relative
.block:
        mov     rax, [fr_func]
        cmp     r15d, [rax+IRF_NBLOCK]
        jae     .done
        mov     ecx, [rax+IRF_BLOCK0]
        add     ecx, r15d
        shl     rcx, 4
        lea     rdx, [ir_blocks]
        add     rdx, rcx
        mov     ebx, [rdx+IRB_INST0]    ; instruction
        mov     r14d, [rdx+IRB_NINST]
        add     r14d, ebx               ; end of the block
.inst:
        cmp     ebx, r14d
        jae     .block_done
        mov     eax, ebx
        shl     rax, 5
        lea     rsi, [ir_insts]
        add     rsi, rax
        lea     rax, [origin]
        mov     dword [rax+rbx*4], NONE
        mov     r12d, [rsi+IRI_OPND0]
        lea     rax, [ir_opnds]
        lea     rdi, [rax+r12*8]        ; operand
        xor     r13d, r13d              ; its number
.operand:
        cmp     r13d, [rsi+IRI_NOPND]
        jae     .operands_done
        mov     eax, [rdi+IRO_INDEX]
        cmp     dword [rdi+IRO_KIND], IRK_LOCAL
        je      .local
        cmp     dword [rdi+IRO_KIND], IRK_BLOCK
        je      .target
        cmp     dword [rdi+IRO_KIND], IRK_VALUE
        jne     .operand_next
        lea     rcx, [origin]
        mov     eax, [rcx+rax*4]
        cmp     eax, NONE
        je      .operand_next
        mov     ecx, ebx                ; the pointer is used here
        call    touch
        ; a pointer into a local: does this use let it get away?
        mov     ecx, [rsi+IRI_OP]
        cmp     ecx, IROP_STORE
        je      .escape                 ; (its only value operand is stored)
        cmp     ecx, IROP_CALL
        je      .escape
        cmp     ecx, IROP_STIND
        jne     .not_stind
        cmp     r13d, 1
        je      .escape
        jmp     .operand_next
.not_stind:
        cmp     ecx, IROP_RET
        jne     .operand_next
        cmp     dword [fr_hidden], 0
        jne     .operand_next           ; an aggregate result is copied out
.escape:
        lea     rcx, [l_flags]
        or      byte [rcx+rax], 2
        jmp     .operand_next
.local:
        mov     ecx, ebx
        call    touch
        cmp     dword [rsi+IRI_OP], IROP_ADDR
        jne     .operand_next
        lea     rcx, [origin]
        mov     [rcx+rbx*4], eax
        jmp     .operand_next
.target:
        cmp     eax, r15d
        ja      .operand_next
        ; a back edge: from this block's end to the target's start
        mov     rcx, [fr_func]
        add     eax, [rcx+IRF_BLOCK0]
        shl     rax, 4
        lea     rcx, [ir_blocks]
        mov     eax, [rcx+rax+IRB_INST0]
        mov     ecx, [nloops]
        cmp     ecx, IR_MAX_BLOCKS
        jae     .operand_next
        lea     rdx, [loop_start]
        mov     [rdx+rcx*4], eax
        lea     rdx, [loop_end]
        lea     eax, [r14-1]
        mov     [rdx+rcx*4], eax
        inc     dword [nloops]
.operand_next:
        add     rdi, IRO_SIZE
        inc     r13d
        jmp     .operand
.operands_done:
        ; a field or element pointer points into the same local as its base
        mov     ecx, [rsi+IRI_OP]
        cmp     ecx, IROP_FIELD
        je      .derive
        cmp     ecx, IROP_INDEX
        je      .derive
        cmp     ecx, IROP_NONNULL
        jne     .inst_next
.derive:
        lea     rax, [ir_opnds]
        lea     rdi, [rax+r12*8]
        cmp     dword [rdi+IRO_KIND], IRK_VALUE
        jne     .inst_next
        mov     eax, [rdi+IRO_INDEX]
        lea     rcx, [origin]
        mov     eax, [rcx+rax*4]
        mov     [rcx+rbx*4], eax
.inst_next:
        inc     ebx
        jmp     .inst
.block_done:
        inc     r15d
        jmp     .block
.done:
        add     rsp, 24
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; extend(): a local live into a loop stays live to the end of that loop
extend:
        xor     r8d, r8d                ; local
.local:
        cmp     r8d, [fr_nlocals]
        jae     .done
        lea     rax, [l_flags]
        cmp     byte [rax+r8], 1        ; only shareable aggregates matter
        jne     .next
.again:
        xor     r9d, r9d                ; loop
        xor     r11d, r11d              ; changed
.loop:
        cmp     r9d, [nloops]
        jae     .looped
        lea     rax, [loop_start]
        mov     ecx, [rax+r9*4]
        lea     rax, [loop_end]
        mov     edx, [rax+r9*4]
        lea     rax, [l_start]
        cmp     [rax+r8*4], ecx
        jae     .loop_next              ; declared inside (or after) the loop
        lea     rax, [l_end]
        cmp     [rax+r8*4], ecx
        jb      .loop_next
        cmp     [rax+r8*4], edx
        jae     .loop_next
        mov     [rax+r8*4], edx
        mov     r11d, 1
.loop_next:
        inc     r9d
        jmp     .loop
.looped:
        test    r11d, r11d
        jnz     .again
.next:
        inc     r8d
        jmp     .local
.done:
        ret

; place() -> rax = bytes used below rbp, or -1
place:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 8
        ; ---- scalars, and aggregates that keep their space
        mov     r12, [fr_base]
        xor     ebx, ebx
.own:
        cmp     ebx, [fr_nlocals]
        jae     .shared
        lea     rax, [l_flags]
        lea     rcx, [fr_skip]
        cmp     byte [rcx+rbx], 0
        jne     .own_next
        cmp     byte [rax+rbx], 1
        je      .own_next
        lea     rax, [l_size]
        add     r12, [rax+rbx*8]
        cmp     r12, FRAME_MAX
        ja      .large
        lea     rax, [local_off]
        mov     [rax+rbx*4], r12d
.own_next:
        inc     ebx
        jmp     .own
        ; ---- shareable aggregates, first fit below them
.shared:
        mov     r13, r12                ; lowest byte used
        xor     ebx, ebx
.fit:
        cmp     ebx, [fr_nlocals]
        jae     .done
        lea     rax, [fr_skip]          ; in a register: no space
        cmp     byte [rax+rbx], 0
        jne     .fit_next
        lea     rax, [l_flags]
        cmp     byte [rax+rbx], 1
        jne     .fit_next
        lea     rax, [l_size]
        mov     r14, [rax+rbx*8]
        mov     r15, r12                ; candidate depth
.retry:
        xor     ecx, ecx                ; earlier aggregate
        xor     r8d, r8d                ; moved
.other:
        cmp     ecx, ebx
        jae     .others_done
        lea     rax, [fr_skip]
        cmp     byte [rax+rcx], 0
        jne     .other_next
        lea     rax, [l_flags]
        cmp     byte [rax+rcx], 1
        jne     .other_next
        lea     rax, [l_end]
        mov     edx, [rax+rcx*4]
        lea     rax, [l_start]
        cmp     [rax+rbx*4], edx
        ja      .other_next             ; starts after it ended
        lea     rax, [l_start]
        mov     edx, [rax+rcx*4]
        lea     rax, [l_end]
        cmp     [rax+rbx*4], edx
        jb      .other_next             ; ends before it starts
        lea     rax, [l_depth]
        mov     r9, [rax+rcx*8]         ; its first byte
        lea     rax, [l_size]
        mov     r10, r9
        add     r10, [rax+rcx*8]        ; its end
        cmp     r15, r10
        jae     .other_next
        lea     r11, [r15+r14]
        cmp     r11, r9
        jbe     .other_next
        mov     r15, r10
        mov     r8d, 1
.other_next:
        inc     ecx
        jmp     .other
.others_done:
        test    r8d, r8d
        jnz     .retry
        lea     rax, [l_depth]
        mov     [rax+rbx*8], r15
        add     r15, r14
        cmp     r15, FRAME_MAX
        ja      .large
        lea     rax, [local_off]
        mov     [rax+rbx*4], r15d
        cmp     r15, r13
        jbe     .fit_next
        mov     r13, r15
.fit_next:
        inc     ebx
        jmp     .fit
.done:
        mov     rax, r13
        jmp     .out
.large:
        mov     rax, -1
.out:
        add     rsp, 8
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

irframe_layout:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [fr_func], rcx
        mov     [fr_first], edx
        mov     [fr_end], r8d
        mov     [fr_base], r9
        mov     eax, [rcx+IRF_NLOCAL]
        mov     [fr_nlocals], eax
        mov     ecx, [rcx+IRF_RET]
        call    ty_kind
        xor     ecx, ecx
        cmp     eax, TY_STRUCT
        je      .hidden
        cmp     eax, TY_ARRAY
        jne     .kind
.hidden:
        mov     ecx, 1
.kind:
        mov     [fr_hidden], ecx
        call    measure
        call    ranges
        call    extend
        call    place
        leave
        ret
