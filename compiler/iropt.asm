; ============================================================================
;  compiler/iropt.asm -- IR to IR optimisation
;
;  iropt_module(ecx = enabled) -> eax = 0. Rewrites the verified module in place
;  and leaves a module that passes ir_verify again; with ecx = 0 it does
;  nothing. See docs/STAGE7_OPTIMIZATION.md for each pass and why it is correct.
;
;  Per function, in this order (the first four twice):
;    cfg      reachability, branch threading, merging of a block into its only
;             predecessor (a "chain" is a block and what was merged into it)
;    values   inside one chain: forwarding of stores to loads of locals and
;             globals, common subexpressions, folding, algebraic identities,
;             overwritten stores, a conditional branch on a constant
;    dce      pure instructions nobody reads, stores to locals nobody loads
;    compact  drop what is dead or merged, renumber, rewrite the tables
;
;  Nothing that can trap, call, print, allocate or write through a pointer is
;  ever removed or reordered, and Float values are never folded or simplified.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"

extern ir_funcs, ir_globals, ir_consts, ir_locals, ir_blocks, ir_insts, ir_opnds
extern ir_nfuncs, ir_nblocks, ir_ninsts, ir_nopnds, ir_nconsts, ir_status
extern ir_const_new, ty_kind

global iropt_module, iropt_stats

%define CSE_SLOTS       4096
%define CSE_SHIFT       6               ; 64-byte entries

%macro ENTER 1
        push    rbp
        mov     rbp, rsp
        sub     rsp, %1
%endmacro

; ------------------------------------------------------------------- data ----
section .bss
alignb 16
o_repl:     resq IR_MAX_INSTS           ; replacement operand (IRO layout) or 0
o_dead:     resb IR_MAX_INSTS
o_newidx:   resd IR_MAX_INSTS
o_uses:     resd IR_MAX_INSTS
tmp_insts:  resb IR_MAX_INSTS * IRI_SIZE
tmp_opnds:  resq IR_MAX_OPNDS
tmp_blks:   resb IR_MAX_BLOCKS * IRB_SIZE

b_reach:    resb IR_MAX_BLOCKS
b_merged:   resb IR_MAX_BLOCKS          ; 1 = lives inside its predecessor's chain
b_npred:    resd IR_MAX_BLOCKS
b_after:    resd IR_MAX_BLOCKS          ; block merged after this one, or -1
b_term:     resd IR_MAX_BLOCKS          ; module index of the live terminator
b_redir:    resd IR_MAX_BLOCKS
b_new:      resd IR_MAX_BLOCKS
b_queue:    resd IR_MAX_BLOCKS

l_flag:     resb IR_MAX_FNLOCALS        ; 1 = address taken or an aggregate
l_loads:    resd IR_MAX_FNLOCALS
k_val:      resq IR_MAX_FNLOCALS        ; known contents of a local
k_gen:      resq IR_MAX_FNLOCALS
k_pend:     resq IR_MAX_FNLOCALS        ; last store not yet read + 1
k_pgen:     resq IR_MAX_FNLOCALS
gk_val:     resq IR_MAX_GLOBALS
gk_gen:     resq IR_MAX_GLOBALS
cse_tab:    resb CSE_SLOTS << CSE_SHIFT ; key0 key1 key2 value stamp
cc_tab:     resb 256 * 32               ; constant cache: type value index

vs_i:       resd 1
vs_n:       resd 1
vs_op:      resd 1
vs_ip:      resq 1
vs_ob:      resq 1
cp_newb:    resd 1
cp_newi:    resd 1
cp_fb:      resd 1
cp_bi:      resd 1
cp_ob0:     resq 1
cp_brec:    resq 1
f_rec:      resq 1
f_idx:      resd 1
f_first:    resd 1                      ; module index of its first instruction
f_end:      resd 1
f_b0:       resd 1                      ; module index of its first block
f_nb:       resd 1
f_l0:       resd 1
f_nl:       resd 1
w_inst:     resd 1                      ; where the compacted tables end
w_blk:      resd 1
w_opnd:     resd 1
w_first:    resd 1                      ; first instruction written for this function
c_stamp:    resq 1                      ; chain stamp for local knowledge
d_stamp:    resq 1                      ; changes where an object may be deleted
g_stamp:    resq 1                      ; global knowledge, also bumped by calls
v_i:        resd 1
v_blk:      resd 1






iropt_stats: resd 8
%define st_folded  iropt_stats+0
%define st_forward iropt_stats+4
%define st_cse     iropt_stats+8
%define st_dead    iropt_stats+12
%define st_blocks  iropt_stats+16

section .text

; ---------------------------------------------------------------- helpers ----

; inst_ptr(ecx = module index) -> rax
inst_ptr:
        mov     eax, ecx
        shl     rax, 5
        lea     rdx, [ir_insts]
        add     rax, rdx
        ret

; blk_ptr(ecx = function-relative block) -> rax
blk_ptr:
        mov     eax, [f_b0]
        add     eax, ecx
        shl     rax, 4
        lea     rdx, [ir_blocks]
        add     rax, rdx
        ret

; opnd_ptr(rax = instruction record) -> rax = its first operand
opnd_ptr:
        mov     eax, [rax+IRI_OPND0]
        lea     rdx, [ir_opnds]
        lea     rax, [rdx+rax*8]
        ret

; cint(rcx = operand address) -> CF = 0, rax = value of an Int/Bool/Char
; constant; CF = 1 otherwise. Clobbers rdx.
cint:
        cmp     dword [rcx+IRO_KIND], IRK_CONST
        jne     .no
        mov     edx, [rcx+IRO_INDEX]
        shl     rdx, 4
        lea     rax, [ir_consts]
        add     rdx, rax
        mov     eax, [rdx+IRC_TYPE]
        cmp     eax, TY_INT
        je      .yes
        cmp     eax, TY_BOOL
        je      .yes
        cmp     eax, TY_CHAR
        jne     .no
.yes:
        mov     rax, [rdx+IRC_VALUE]
        clc
        ret
.no:
        stc
        ret

; mk_const(ecx = type, rdx = value) -> rax = operand (IRO layout) or 0
mk_const:
        push    rbx
        push    r12
        sub     rsp, 40
        mov     ebx, ecx
        mov     r12, rdx
        mov     rax, rdx
        mov     rcx, 0x9E3779B97F4A7C15
        imul    rax, rcx
        shr     rax, 56
        add     eax, ebx
        and     eax, 255
        shl     eax, 5
        lea     rcx, [cc_tab]
        add     rcx, rax
        cmp     qword [rcx+16], 0               ; entry holds index + 1
        je      .make
        cmp     [rcx], ebx
        jne     .make
        cmp     [rcx+8], r12
        jne     .make
        mov     rax, [rcx+16]
        dec     rax
        jmp     .pack
.make:
        mov     [rsp+32], rcx
        mov     eax, [ir_status]
        mov     [rsp+24], rax
        mov     ecx, ebx
        mov     rdx, r12
        call    ir_const_new
        cmp     eax, -1
        jne     .made
        mov     rax, [rsp+24]                   ; a full table is not an error here
        mov     [ir_status], eax
        xor     eax, eax
        jmp     .out
.made:
        mov     rcx, [rsp+32]
        mov     [rcx], rbx
        mov     [rcx+8], r12
        lea     rdx, [rax+1]
        mov     [rcx+16], rdx
.pack:
        shl     rax, 32
        or      rax, IRK_CONST
.out:
        add     rsp, 40
        pop     r12
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; iropt_module(ecx = enabled)
; ---------------------------------------------------------------------------
iropt_module:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        sub     rsp, 40
        xor     eax, eax
        test    ecx, ecx
        jz      .out
        lea     rdi, [iropt_stats]
        mov     ecx, 8
        rep     stosd
        lea     rdi, [cc_tab]
        mov     ecx, 256 * 32 / 8
        rep     stosq
        mov     qword [c_stamp], 1
        mov     qword [g_stamp], 1
        mov     dword [w_inst], 0
        mov     dword [w_blk], 0
        mov     dword [w_opnd], 0
        xor     ebx, ebx
.func:
        cmp     ebx, [ir_nfuncs]
        jae     .done
        mov     ecx, ebx
        call    opt_func
        inc     ebx
        jmp     .func
.done:
        mov     eax, [w_inst]
        mov     [ir_ninsts], eax
        mov     eax, [w_blk]
        mov     [ir_nblocks], eax
        mov     eax, [w_opnd]
        mov     [ir_nopnds], eax
        xor     eax, eax
.out:
        add     rsp, 40
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; opt_func(ecx = function)
opt_func:
        push    rbp
        mov     rbp, rsp
        push    rbx
        sub     rsp, 40
        mov     [f_idx], ecx
        mov     eax, ecx
        imul    rax, rax, IRF_SIZE
        lea     rdx, [ir_funcs]
        add     rax, rdx
        mov     [f_rec], rax
        mov     ecx, [rax+IRF_BLOCK0]
        mov     [f_b0], ecx
        mov     edx, [rax+IRF_NBLOCK]
        mov     [f_nb], edx
        mov     ecx, [rax+IRF_LOCAL0]
        mov     [f_l0], ecx
        mov     ecx, [rax+IRF_NLOCAL]
        mov     [f_nl], ecx
        xor     ecx, ecx
        call    blk_ptr
        mov     ecx, [rax+IRB_INST0]
        mov     [f_first], ecx
        mov     ecx, [f_nb]
        dec     ecx
        call    blk_ptr
        mov     ecx, [rax+IRB_INST0]
        add     ecx, [rax+IRB_NINST]
        mov     [f_end], ecx
        ; clear the per-instruction state of this function
        mov     ecx, [f_first]
        mov     edx, [f_end]
        call    clear_insts
        call    scan_locals
        mov     ebx, 2
.round:
        call    cfg
        call    values
        dec     ebx
        jnz     .round
        call    cfg
        call    dce
        call    compact
        add     rsp, 40
        pop     rbx
        pop     rbp
        ret

; clear_insts(ecx = first, edx = end)
clear_insts:
.next:
        cmp     ecx, edx
        jae     .done
        lea     rax, [o_repl]
        mov     qword [rax+rcx*8], 0
        lea     rax, [o_dead]
        mov     byte [rax+rcx], 0
        inc     ecx
        jmp     .next
.done:
        ret

; ---------------------------------------------------------------------------
; scan_locals() -- which locals have their address taken (or are aggregates)
; ---------------------------------------------------------------------------
scan_locals:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        sub     rsp, 40
        xor     ebx, ebx
.agg:                                   ; aggregates and the table reset
        cmp     ebx, [f_nl]
        jae     .insts
        lea     rax, [l_flag]
        mov     byte [rax+rbx], 0
        mov     eax, ebx
        add     eax, [f_l0]
        lea     rdx, [ir_locals]
        mov     ecx, [rdx+rax*IRL_SIZE+IRL_TYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .escapes
        cmp     eax, TY_ARRAY
        jne     .agg_next
.escapes:
        lea     rax, [l_flag]
        mov     byte [rax+rbx], 1
.agg_next:
        inc     ebx
        jmp     .agg
.insts:
        mov     ebx, [f_first]
.inst:
        cmp     ebx, [f_end]
        jae     .out
        mov     ecx, ebx
        call    inst_ptr
        mov     r12, rax
        mov     r13d, [r12+IRI_NOPND]
        mov     rax, r12
        call    opnd_ptr
        xor     ecx, ecx                ; operand number
.op:
        cmp     ecx, r13d
        jae     .inst_next
        cmp     dword [rax+IRO_KIND], IRK_LOCAL
        jne     .op_next
        test    ecx, ecx
        jnz     .mark
        mov     edx, [r12+IRI_OP]
        cmp     edx, IROP_LOAD
        je      .op_next
        cmp     edx, IROP_STORE
        je      .op_next
.mark:
        mov     edx, [rax+IRO_INDEX]
        lea     r8, [l_flag]
        mov     byte [r8+rdx], 1
.op_next:
        add     rax, IRO_SIZE
        inc     ecx
        jmp     .op
.inst_next:
        inc     ebx
        jmp     .inst
.out:
        add     rsp, 40
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; cfg() -- reachability, threading through empty blocks, merging
;   b_reach, b_npred, b_after, b_merged, b_term
; ---------------------------------------------------------------------------
%define BLK_EMPTY_NONE  -1

; live_term(ecx = block) -> eax = module index of its last live instruction, or -1
live_term:
        push    rbx
        push    r12
        sub     rsp, 40
        mov     ebx, ecx
        call    blk_ptr
        mov     ecx, [rax+IRB_INST0]
        mov     edx, [rax+IRB_NINST]
        lea     r12d, [rcx+rdx]
.back:
        dec     r12d
        cmp     r12d, ecx
        jl      .none
        lea     rax, [o_dead]
        cmp     byte [rax+r12], 0
        jne     .back
        mov     eax, r12d
        jmp     .out
.none:
        mov     eax, -1
.out:
        add     rsp, 40
        pop     r12
        pop     rbx
        ret

; live_count(ecx = block) -> eax = live instructions (stops counting at 2)
live_count:
        push    rbx
        push    r12
        sub     rsp, 40
        call    blk_ptr
        mov     ebx, [rax+IRB_INST0]
        mov     r12d, [rax+IRB_NINST]
        add     r12d, ebx
        xor     ecx, ecx
.next:
        cmp     ebx, r12d
        jae     .out
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .skip
        inc     ecx
        cmp     ecx, 2
        jae     .out
.skip:
        inc     ebx
        jmp     .next
.out:
        mov     eax, ecx
        add     rsp, 40
        pop     r12
        pop     rbx
        ret

cfg:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 40

        ; ---- terminators, redirections through blocks holding only `br X`
        xor     ebx, ebx
.term:
        cmp     ebx, [f_nb]
        jae     .redir
        mov     ecx, ebx
        call    live_term
        lea     rdx, [b_term]
        mov     [rdx+rbx*4], eax
        lea     rdx, [b_redir]
        mov     [rdx+rbx*4], ebx
        lea     rdx, [b_after]
        mov     dword [rdx+rbx*4], -1
        lea     rdx, [b_merged]
        mov     byte [rdx+rbx], 0
        lea     rdx, [b_reach]
        mov     byte [rdx+rbx], 0
        lea     rdx, [b_npred]
        mov     dword [rdx+rbx*4], 0
        inc     ebx
        jmp     .term
.redir:
        mov     ebx, 1                  ; block 0 stays the entry
.redir_next:
        cmp     ebx, [f_nb]
        jae     .follow
        mov     ecx, ebx
        call    live_count
        cmp     eax, 1
        jne     .redir_skip
        lea     rdx, [b_term]
        mov     ecx, [rdx+rbx*4]
        call    inst_ptr
        cmp     dword [rax+IRI_OP], IROP_BR
        jne     .redir_skip
        mov     r12, rax
        call    opnd_ptr
        mov     eax, [rax+IRO_INDEX]
        cmp     eax, ebx
        je      .redir_skip
        lea     rdx, [b_redir]
        mov     [rdx+rbx*4], eax
.redir_skip:
        inc     ebx
        jmp     .redir_next

        ; ---- final target of every redirect; a cycle of empty blocks stays put
.follow:
        xor     ebx, ebx
.fnext:
        cmp     ebx, [f_nb]
        jae     .retarget
        mov     eax, ebx
        xor     r12d, r12d              ; steps
.fstep:
        lea     rdx, [b_redir]
        mov     ecx, [rdx+rax*4]
        cmp     ecx, eax
        je      .fdone
        mov     eax, ecx
        inc     r12d
        cmp     r12d, [f_nb]
        jbe     .fstep
        mov     eax, ebx                ; cycle: no redirect
.fdone:
        lea     rdx, [b_new]            ; scratch: final target
        mov     [rdx+rbx*4], eax
        inc     ebx
        jmp     .fnext
.retarget:                              ; every terminator goes to the final target
        xor     ebx, ebx
.rt_next:
        cmp     ebx, [f_nb]
        jae     .reach
        lea     rdx, [b_term]
        mov     ecx, [rdx+rbx*4]
        cmp     ecx, -1
        je      .rt_skip
        call    inst_ptr
        mov     r12, rax
        mov     r13d, [rax+IRI_OP]
        call    opnd_ptr
        mov     r14, rax
        cmp     r13d, IROP_BR
        je      .rt_br
        cmp     r13d, IROP_CBR
        jne     .rt_skip
        lea     rdx, [b_new]
        mov     ecx, [r14+IRO_SIZE+IRO_INDEX]
        mov     ecx, [rdx+rcx*4]
        mov     [r14+IRO_SIZE+IRO_INDEX], ecx
        mov     ecx, [r14+2*IRO_SIZE+IRO_INDEX]
        mov     ecx, [rdx+rcx*4]
        mov     [r14+2*IRO_SIZE+IRO_INDEX], ecx
        mov     eax, [r14+IRO_SIZE+IRO_INDEX]
        cmp     eax, [r14+2*IRO_SIZE+IRO_INDEX]
        jne     .rt_skip
        mov     dword [r12+IRI_OP], IROP_BR     ; both ways the same place
        mov     dword [r12+IRI_NOPND], 1
        mov     [r14+IRO_INDEX], eax
        mov     dword [r14+IRO_KIND], IRK_BLOCK
        jmp     .rt_skip
.rt_br:
        lea     rdx, [b_new]
        mov     ecx, [r14+IRO_INDEX]
        mov     ecx, [rdx+rcx*4]
        mov     [r14+IRO_INDEX], ecx
.rt_skip:
        inc     ebx
        jmp     .rt_next

        ; ---- reachability from block 0, predecessor counts
.reach:
        lea     rdx, [b_queue]
        mov     dword [rdx], 0
        lea     rdx, [b_reach]
        mov     byte [rdx], 1
        lea     rdx, [b_npred]
        mov     dword [rdx], 1          ; the function entry
        xor     r12d, r12d              ; head
        mov     r13d, 1                 ; tail
.bfs:
        cmp     r12d, r13d
        jae     .merge
        lea     rdx, [b_queue]
        mov     ebx, [rdx+r12*4]
        inc     r12d
        lea     rdx, [b_term]
        mov     ecx, [rdx+rbx*4]
        cmp     ecx, -1
        je      .bfs
        call    inst_ptr
        mov     r14d, [rax+IRI_OP]
        call    opnd_ptr
        mov     r15, rax
        cmp     r14d, IROP_BR
        je      .succ1
        cmp     r14d, IROP_CBR
        jne     .bfs
        lea     rax, [r15+IRO_SIZE]
        call    .edge
        lea     rax, [r15+2*IRO_SIZE]
        call    .edge
        jmp     .bfs
.succ1:
        mov     rax, r15
        call    .edge
        jmp     .bfs
.edge:                                  ; rax = block operand
        mov     eax, [rax+IRO_INDEX]
        lea     rdx, [b_npred]
        inc     dword [rdx+rax*4]
        lea     rdx, [b_reach]
        cmp     byte [rdx+rax], 0
        jne     .edge_done
        mov     byte [rdx+rax], 1
        lea     rdx, [b_queue]
        mov     [rdx+r13*4], eax
        inc     r13d
.edge_done:
        ret

        ; ---- merge a block into its only predecessor when that one just `br`s to it
.merge:
        xor     ebx, ebx
.mg_next:
        cmp     ebx, [f_nb]
        jae     .out
        lea     rdx, [b_reach]
        cmp     byte [rdx+rbx], 0
        je      .mg_skip
        lea     rdx, [b_term]
        mov     ecx, [rdx+rbx*4]
        cmp     ecx, -1
        je      .mg_skip
        call    inst_ptr
        cmp     dword [rax+IRI_OP], IROP_BR
        jne     .mg_skip
        call    opnd_ptr
        mov     eax, [rax+IRO_INDEX]    ; the successor
        test    eax, eax
        jz      .mg_skip
        cmp     eax, ebx
        je      .mg_skip
        lea     rdx, [b_npred]
        cmp     dword [rdx+rax*4], 1
        jne     .mg_skip
        lea     rdx, [b_after]
        mov     [rdx+rbx*4], eax
        lea     rdx, [b_merged]
        mov     byte [rdx+rax], 1
.mg_skip:
        inc     ebx
        jmp     .mg_next
.out:
        add     rsp, 40
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; values() -- per chain: forwarding, CSE, folding, identities, overwritten stores
; ---------------------------------------------------------------------------
values:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        sub     rsp, 40
        xor     ebx, ebx
.block:
        cmp     ebx, [f_nb]
        jae     .out
        lea     rdx, [b_reach]
        cmp     byte [rdx+rbx], 0
        je      .next
        lea     rdx, [b_merged]
        cmp     byte [rdx+rbx], 0
        jne     .next
        inc     qword [c_stamp]         ; a new chain knows nothing
        inc     qword [g_stamp]
        mov     r12d, ebx
.chain:                                 ; the blocks of this chain, in order
        mov     ecx, r12d
        call    vp_block
        lea     rdx, [b_after]
        mov     r12d, [rdx+r12*4]
        cmp     r12d, -1
        jne     .chain
.next:
        inc     ebx
        jmp     .block
.out:
        add     rsp, 40
        pop     r12
        pop     rbx
        pop     rbp
        ret

; vp_block(ecx = block): its live instructions, but not a `br` that was merged
vp_block:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 40
        mov     [v_blk], ecx
        mov     r13d, ecx
        call    blk_ptr
        mov     ebx, [rax+IRB_INST0]
        mov     r12d, [rax+IRB_NINST]
        add     r12d, ebx
.inst:
        cmp     ebx, r12d
        jae     .out
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .skip
        mov     ecx, ebx
        call    vp_inst
.skip:
        inc     ebx
        jmp     .inst
.out:
        add     rsp, 40
        pop     r13
        pop     r12
        pop     rbx
        ret

; packed operand helpers: an operand is the qword [kind | index << 32]
%define PK_VALUE(i)  (IRK_VALUE | (i << 32))

; vp_inst(ecx = instruction)
%define V_I     dword [vs_i]
%define V_IP    qword [vs_ip]
%define V_OB    qword [vs_ob]
%define V_N     dword [vs_n]
%define V_OP    dword [vs_op]
vp_inst:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 56
        mov     V_I, ecx
        call    inst_ptr
        mov     V_IP, rax
        mov     ecx, [rax+IRI_NOPND]
        mov     V_N, ecx
        mov     ecx, [rax+IRI_OP]
        mov     V_OP, ecx
        call    opnd_ptr
        mov     V_OB, rax
        ; ---- operands that name an instruction that was replaced
        xor     ecx, ecx
        mov     r8, rax
.res:
        cmp     ecx, V_N
        jae     .resolved
        cmp     dword [r8+IRO_KIND], IRK_VALUE
        jne     .res_next
.res_again:
        mov     eax, [r8+IRO_INDEX]
        lea     rdx, [o_repl]
        mov     rax, [rdx+rax*8]
        test    rax, rax
        jz      .res_next
        mov     [r8], rax
        cmp     dword [r8+IRO_KIND], IRK_VALUE
        je      .res_again
.res_next:
        add     r8, IRO_SIZE
        inc     ecx
        jmp     .res
.resolved:
        mov     eax, V_OP
        cmp     eax, IROP_LOAD
        je      .load
        cmp     eax, IROP_STORE
        je      .store
        cmp     eax, IROP_CBR
        je      .cbr
        cmp     eax, IROP_CALL
        je      .deletes
        cmp     eax, IROP_DELETE
        je      .deletes
        cmp     eax, IROP_STIND
        je      .clobber
        cmp     eax, IROP_COPY
        je      .clobber
        cmp     eax, IROP_ZERO
        je      .clobber
        cmp     eax, IROP_ADD
        jb      .out                    ; ret, br
        cmp     eax, IROP_LDIND
        jae     .out                    ; ldind, stind
        jmp     .pure

.deletes:                               ; an object may be gone: what was checked is not now
        inc     qword [d_stamp]
.clobber:                               ; memory may change: globals are unknown
        inc     qword [g_stamp]
        jmp     .out

; ---- load of a local or global: the value stored or loaded before
.load:
        mov     r8, V_OB
        mov     eax, [r8+IRO_INDEX]
        cmp     dword [r8+IRO_KIND], IRK_GLOBAL
        je      .load_global
        lea     rdx, [l_flag]
        cmp     byte [rdx+rax], 0
        jne     .out
        lea     rdx, [k_gen]
        mov     rcx, [c_stamp]
        cmp     [rdx+rax*8], rcx
        jne     .load_first
        lea     rdx, [k_val]
        mov     rcx, [rdx+rax*8]
        jmp     .forward
.load_first:
        lea     rdx, [k_gen]
        mov     rcx, [c_stamp]
        mov     [rdx+rax*8], rcx
        mov     ecx, V_I
        shl     rcx, 32
        or      rcx, IRK_VALUE
        lea     rdx, [k_val]
        mov     [rdx+rax*8], rcx
        lea     rdx, [k_pgen]            ; the store before is read by this load
        mov     qword [rdx+rax*8], 0
        jmp     .out
.load_global:
        lea     rdx, [gk_gen]
        mov     rcx, [g_stamp]
        cmp     [rdx+rax*8], rcx
        jne     .gload_first
        lea     rdx, [gk_val]
        mov     rcx, [rdx+rax*8]
        jmp     .forward
.gload_first:
        mov     [rdx+rax*8], rcx
        mov     ecx, V_I
        shl     rcx, 32
        or      rcx, IRK_VALUE
        lea     rdx, [gk_val]
        mov     [rdx+rax*8], rcx
        jmp     .out

.forward:                               ; rcx = the operand this instruction equals
        mov     eax, V_I
        lea     rdx, [o_repl]
        mov     [rdx+rax*8], rcx
        lea     rdx, [o_dead]
        mov     byte [rdx+rax], 1
        inc     dword [st_forward]
        jmp     .out

; ---- store: it becomes what the place holds; an unread store before it dies
.store:
        mov     r8, V_OB
        mov     r9, [r8+IRO_SIZE]       ; the value, resolved
        mov     eax, [r8+IRO_INDEX]
        cmp     dword [r8+IRO_KIND], IRK_GLOBAL
        je      .store_global
        lea     rdx, [l_flag]
        cmp     byte [rdx+rax], 0
        jne     .out
        mov     rcx, [c_stamp]
        lea     rdx, [k_gen]
        cmp     [rdx+rax*8], rcx
        jne     .store_set
        lea     rdx, [k_val]
        cmp     [rdx+rax*8], r9
        jne     .store_set
        mov     eax, V_I                ; the place already holds it
        lea     rdx, [o_dead]
        mov     byte [rdx+rax], 1
        inc     dword [st_dead]
        jmp     .out
.store_set:
        lea     rdx, [k_pgen]
        cmp     [rdx+rax*8], rcx
        jne     .store_note
        lea     rdx, [k_pend]
        mov     rcx, [rdx+rax*8]
        test    rcx, rcx
        jz      .store_note
        lea     rdx, [o_dead]           ; overwritten before anything read it
        mov     byte [rdx+rcx-1], 1
        inc     dword [st_dead]
.store_note:
        mov     rcx, [c_stamp]
        lea     rdx, [k_gen]
        mov     [rdx+rax*8], rcx
        lea     rdx, [k_pgen]
        mov     [rdx+rax*8], rcx
        lea     rdx, [k_val]
        mov     [rdx+rax*8], r9
        mov     ecx, V_I
        inc     rcx
        lea     rdx, [k_pend]
        mov     [rdx+rax*8], rcx
        jmp     .out
.store_global:
        mov     rcx, [g_stamp]
        lea     rdx, [gk_gen]
        mov     [rdx+rax*8], rcx
        lea     rdx, [gk_val]
        mov     [rdx+rax*8], r9
        jmp     .out

; ---- a branch on a constant
.cbr:
        mov     r8, V_OB
        mov     rcx, r8
        call    cint
        jc      .out
        mov     r8, V_OB
        test    rax, rax
        jnz     .cbr_pick
        add     r8, IRO_SIZE
.cbr_pick:
        mov     rax, [r8+IRO_SIZE]
        mov     r9, V_OB
        mov     [r9], rax
        mov     rax, V_IP
        mov     dword [rax+IRI_OP], IROP_BR
        mov     dword [rax+IRI_NOPND], 1
        inc     dword [st_folded]
        jmp     .out

; ---- pure instructions: fold, simplify, share
.pure:
        call    simplify
        test    rax, rax
        jz      .cse
        mov     rcx, rax
        jmp     .forward_fold
.forward_fold:
        mov     eax, V_I
        lea     rdx, [o_repl]
        mov     [rdx+rax*8], rcx
        lea     rdx, [o_dead]
        mov     byte [rdx+rax], 1
        inc     dword [st_folded]
        jmp     .out
.cse:
        call    cse
.out:
        add     rsp, 56
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; simplify() -> rax = operand the instruction equals, or 0. Reads the frame of
; vp_inst (V_IP, V_OB, V_N, V_OP). Integer arithmetic only.
; ---------------------------------------------------------------------------
simplify:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 56
        mov     r14, V_OB
        mov     r13, V_IP
        mov     r12d, V_OP
        mov     ebx, [r13+IRI_TYPE]     ; result type
        cmp     V_N, 2
        jb      .unary

        ; ---- two operands
        mov     rcx, r14
        call    cint
        setnc   byte [rsp+0]
        mov     [rsp+8], rax            ; value a
        lea     rcx, [r14+IRO_SIZE]
        call    cint
        setnc   byte [rsp+1]
        mov     [rsp+16], rax           ; value b
        movzx   eax, byte [rsp+0]
        and     al, [rsp+1]
        jnz     .fold

        ; ---- identities, Int arithmetic only
        cmp     ebx, TY_INT
        jne     .same
        cmp     byte [rsp+1], 0
        je      .ca
        mov     rax, [rsp+16]           ; b is the constant
        cmp     r12d, IROP_ADD
        je      .b_zero_a
        cmp     r12d, IROP_SUB
        je      .b_zero_a
        cmp     r12d, IROP_OR
        je      .b_zero_a
        cmp     r12d, IROP_XOR
        je      .b_zero_a
        cmp     r12d, IROP_SHL
        je      .b_zero_a
        cmp     r12d, IROP_SHR
        je      .b_zero_a
        cmp     r12d, IROP_MUL
        je      .b_mul
        cmp     r12d, IROP_AND
        je      .b_and
        cmp     r12d, IROP_DIV
        je      .b_div
        cmp     r12d, IROP_MOD
        je      .b_mod
        cmp     r12d, IROP_OR
        je      .b_or
        jmp     .ca
.b_zero_a:                              ; x op 0 = x   (add sub or xor shl shr)
        test    rax, rax
        jnz     .b_or_chk
        mov     rax, [r14]
        jmp     .done
.b_or_chk:
        cmp     r12d, IROP_OR
        jne     .ca
.b_or:
        cmp     rax, -1
        jne     .ca
        mov     ecx, TY_INT
        mov     rdx, -1
        call    mk_const
        jmp     .done
.b_mul:
        cmp     rax, 1
        je      .a_is_result
        test    rax, rax
        jnz     .ca
        xor     edx, edx
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.b_and:
        test    rax, rax
        jnz     .b_and_m1
        xor     edx, edx
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.b_and_m1:
        cmp     rax, -1
        je      .a_is_result
        jmp     .ca
.b_div:
        cmp     rax, 1
        je      .a_is_result
        jmp     .ca
.b_mod:
        cmp     rax, 1
        jne     .ca
        xor     edx, edx
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.a_is_result:
        mov     rax, [r14]
        jmp     .done
.ca:                                    ; a is the constant: commutative ones
        cmp     byte [rsp+0], 0
        je      .same
        mov     rax, [rsp+8]
        cmp     r12d, IROP_ADD
        je      .a_zero_b
        cmp     r12d, IROP_OR
        je      .a_zero_b
        cmp     r12d, IROP_XOR
        je      .a_zero_b
        cmp     r12d, IROP_MUL
        je      .a_mul
        cmp     r12d, IROP_AND
        je      .a_and
        jmp     .same
.a_zero_b:
        test    rax, rax
        jnz     .same
        mov     rax, [r14+IRO_SIZE]
        jmp     .done
.a_mul:
        cmp     rax, 1
        jne     .a_mul0
        mov     rax, [r14+IRO_SIZE]
        jmp     .done
.a_mul0:
        test    rax, rax
        jnz     .same
        xor     edx, edx
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.a_and:
        test    rax, rax
        jnz     .a_and_m1
        xor     edx, edx
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.a_and_m1:
        cmp     rax, -1
        jne     .same
        mov     rax, [r14+IRO_SIZE]
        jmp     .done

        ; ---- the same value on both sides
.same:
        mov     rax, [r14]
        cmp     rax, [r14+IRO_SIZE]
        jne     .none
        cmp     dword [r14+IRO_KIND], IRK_VALUE
        jne     .none
        cmp     r12d, IROP_CMPEQ
        je      .s_cmp
        cmp     r12d, IROP_CMPLE
        je      .s_cmp
        cmp     r12d, IROP_CMPLT
        je      .s_cmp
        cmp     ebx, TY_INT
        jne     .none
        cmp     r12d, IROP_SUB
        je      .s_zero
        cmp     r12d, IROP_XOR
        je      .s_zero
        cmp     r12d, IROP_AND
        je      .s_a
        cmp     r12d, IROP_OR
        je      .s_a
        jmp     .none
.s_a:
        mov     rax, [r14]
        jmp     .done
.s_zero:
        xor     edx, edx
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.s_cmp:                                 ; x == x, x <= x, x < x (not for Float: NaN)
        mov     eax, [r14+IRO_INDEX]
        shl     rax, 5
        lea     rdx, [ir_insts]
        cmp     dword [rdx+rax+IRI_TYPE], TY_FLOAT
        je      .none
        xor     edx, edx
        cmp     r12d, IROP_CMPLT
        setne   dl
        mov     ecx, TY_BOOL
        call    mk_const
        jmp     .done

        ; ---- both constant
.fold:
        mov     rax, [rsp+8]
        mov     rcx, [rsp+16]
        cmp     r12d, IROP_CMPEQ
        je      .f_eq
        cmp     r12d, IROP_CMPLT
        je      .f_lt
        cmp     r12d, IROP_CMPLE
        je      .f_le
        cmp     ebx, TY_INT
        jne     .none
        cmp     r12d, IROP_ADD
        je      .f_add
        cmp     r12d, IROP_SUB
        je      .f_sub
        cmp     r12d, IROP_MUL
        je      .f_mul
        cmp     r12d, IROP_AND
        je      .f_and
        cmp     r12d, IROP_OR
        je      .f_or
        cmp     r12d, IROP_XOR
        je      .f_xor
        cmp     r12d, IROP_SHL
        je      .f_shl
        cmp     r12d, IROP_SHR
        je      .f_shr
        cmp     r12d, IROP_DIV
        je      .f_div
        cmp     r12d, IROP_MOD
        je      .f_mod
        jmp     .none
.f_add: add     rax, rcx
        jo      .none                   ; it stops the program when it runs
        jmp     .f_int
.f_sub: sub     rax, rcx
        jo      .none
        jmp     .f_int
.f_mul: imul    rax, rcx
        jo      .none
        jmp     .f_int
.f_and: and     rax, rcx
        jmp     .f_int
.f_or:  or      rax, rcx
        jmp     .f_int
.f_xor: xor     rax, rcx
        jmp     .f_int
.f_shl:
        cmp     rcx, 63
        ja      .none                   ; the trap stays
        shl     rax, cl
        jmp     .f_int
.f_shr:
        cmp     rcx, 63
        ja      .none
        sar     rax, cl
        jmp     .f_int
.f_div:
        test    rcx, rcx
        jz      .none
        cmp     rcx, -1
        jne     .f_idiv
        neg     rax
        jo      .none
        jmp     .f_int
.f_idiv:
        cqo
        idiv    rcx
        jmp     .f_int
.f_mod:
        test    rcx, rcx
        jz      .none
        cmp     rcx, -1
        jne     .f_imod
        xor     eax, eax
        jmp     .f_int
.f_imod:
        cqo
        idiv    rcx
        mov     rax, rdx
.f_int:
        mov     rdx, rax
        mov     ecx, TY_INT
        call    mk_const
        jmp     .done
.f_eq:  cmp     rax, rcx
        sete    al
        jmp     .f_bool
.f_lt:  cmp     rax, rcx
        setl    al
        jmp     .f_bool
.f_le:  cmp     rax, rcx
        setle   al
.f_bool:
        movzx   edx, al
        mov     ecx, TY_BOOL
        call    mk_const
        jmp     .done

        ; ---- one operand
.unary:
        cmp     V_N, 1
        jne     .none
        cmp     r12d, IROP_ITOF
        jne     .none
        mov     rcx, r14
        call    cint
        jc      .none
        cvtsi2sd xmm0, rax
        movq    rdx, xmm0
        mov     ecx, TY_FLOAT
        call    mk_const
        jmp     .done
.none:
        xor     eax, eax
.done:
        add     rsp, 56
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; cse() -- an identical pure instruction earlier in the chain stands for this
; one. Same frame trick as simplify.
; ---------------------------------------------------------------------------
cse:
        push    rbp
        mov     rbp, rsp
        push    rbx
        sub     rsp, 56
        mov     r8, V_OB
        mov     r9, V_IP
        mov     r10d, V_OP
        mov     r11d, V_I
        mov     ecx, V_N
        ; key0 = op | type << 32, key1 = first operand, key2 = second or 0
        mov     edx, [r9+IRI_TYPE]
        shl     rdx, 32
        or      rdx, r10
        mov     [rsp+0], rdx
        xor     eax, eax
        test    ecx, ecx
        jz      .k1
        mov     rax, [r8]
.k1:
        mov     [rsp+8], rax
        xor     eax, eax
        cmp     ecx, 2
        jb      .k2
        mov     rax, [r8+IRO_SIZE]
.k2:
        cmp     r10d, IROP_NONNULL
        jne     .k2_set
        mov     rax, [d_stamp]
.k2_set:
        mov     [rsp+16], rax
        ; hash
        mov     rax, [rsp+0]
        mov     rcx, 0x9E3779B97F4A7C15
        imul    rax, rcx
        mov     rdx, [rsp+8]
        add     rax, rdx
        imul    rax, rcx
        mov     rdx, [rsp+16]
        add     rax, rdx
        imul    rax, rcx
        shr     rax, 52                 ; 12 bits
        shl     rax, CSE_SHIFT
        lea     rbx, [cse_tab]
        add     rbx, rax
        mov     rax, [c_stamp]
        cmp     [rbx+32], rax
        jne     .insert
        mov     rax, [rsp+0]
        cmp     [rbx], rax
        jne     .insert
        mov     rax, [rsp+8]
        cmp     [rbx+8], rax
        jne     .insert
        mov     rax, [rsp+16]
        cmp     [rbx+16], rax
        jne     .insert
        mov     rcx, [rbx+24]           ; the earlier value
        mov     eax, r11d
        lea     rdx, [o_repl]
        mov     [rdx+rax*8], rcx
        lea     rdx, [o_dead]
        mov     byte [rdx+rax], 1
        inc     dword [st_cse]
        jmp     .out
.insert:
        mov     rax, [rsp+0]
        mov     [rbx], rax
        mov     rax, [rsp+8]
        mov     [rbx+8], rax
        mov     rax, [rsp+16]
        mov     [rbx+16], rax
        mov     eax, r11d
        shl     rax, 32
        or      rax, IRK_VALUE
        mov     [rbx+24], rax
        mov     rax, [c_stamp]
        mov     [rbx+32], rax
.out:
        add     rsp, 56
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; dce() -- pure instructions nobody reads, stores to locals nobody loads
; ---------------------------------------------------------------------------
; removable(ecx = instruction) -> eax = 1 when it can go if its value is unused
removable:
        mov     eax, ecx
        shl     rax, 5
        lea     rdx, [ir_insts]
        add     rdx, rax
        mov     eax, [rdx+IRI_OP]
        cmp     eax, IROP_ADD
        je      .sum
        cmp     eax, IROP_SUB
        je      .sum
        cmp     eax, IROP_MUL
        je      .sum
        cmp     eax, IROP_CMPEQ
        je      .yes
        cmp     eax, IROP_CMPLT
        je      .yes
        cmp     eax, IROP_CMPLE
        je      .yes
        cmp     eax, IROP_LOAD
        je      .yes
        cmp     eax, IROP_AND
        je      .yes
        cmp     eax, IROP_OR
        je      .yes
        cmp     eax, IROP_XOR
        je      .yes
        cmp     eax, IROP_NEG
        je      .yes
        cmp     eax, IROP_ITOF
        je      .yes
        cmp     eax, IROP_ADDR
        je      .yes
        cmp     eax, IROP_FIELD
        je      .yes
        cmp     eax, IROP_DIV
        jne     .no
        jmp     .float
.sum:
        test    dword [rdx+IRI_FLAGS], IRIF_EXACT
        jnz     .yes
.float:
        cmp     dword [rdx+IRI_TYPE], TY_FLOAT  ; Float arithmetic cannot trap
        je      .yes
.no:
        xor     eax, eax
        ret
.yes:
        mov     eax, 1
        ret

; use_delta(ecx = instruction, edx = +1 or -1): adjust the uses its operands add
use_delta:
        push    rbx
        push    r12
        push    r13
        sub     rsp, 40
        mov     r13d, edx
        call    inst_ptr
        mov     r12d, [rax+IRI_NOPND]
        mov     rbx, rax
        call    opnd_ptr
        xor     ecx, ecx
.op:
        cmp     ecx, r12d
        jae     .out
        mov     edx, [rax+IRO_KIND]
        cmp     edx, IRK_VALUE
        je      .value
        cmp     edx, IRK_LOCAL
        jne     .next
        cmp     dword [rbx+IRI_OP], IROP_LOAD   ; a load reads its local
        jne     .next
        test    ecx, ecx
        jnz     .next
        mov     edx, [rax+IRO_INDEX]
        lea     r8, [l_loads]
        add     [r8+rdx*4], r13d
        jmp     .next
.value:
        mov     edx, [rax+IRO_INDEX]
        lea     r8, [o_uses]
        add     [r8+rdx*4], r13d
.next:
        add     rax, IRO_SIZE
        inc     ecx
        jmp     .op
.out:
        add     rsp, 40
        pop     r13
        pop     r12
        pop     rbx
        ret

dce:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        sub     rsp, 40
        mov     r13d, 6                 ; rounds at most
.round:
        ; ---- uses
        xor     ebx, ebx
.zero:
        cmp     ebx, [f_nl]
        jae     .zero_i
        lea     rax, [l_loads]
        mov     dword [rax+rbx*4], 0
        inc     ebx
        jmp     .zero
.zero_i:
        mov     ebx, [f_first]
.zero_u:
        cmp     ebx, [f_end]
        jae     .count
        lea     rax, [o_uses]
        mov     dword [rax+rbx*4], 0
        inc     ebx
        jmp     .zero_u
.count:
        mov     ebx, [f_first]
.count_i:
        cmp     ebx, [f_end]
        jae     .sweep
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .count_next
        mov     ecx, ebx
        mov     edx, 1
        call    use_delta
.count_next:
        inc     ebx
        jmp     .count_i
.sweep:
        xor     r12d, r12d              ; changed
        mov     ebx, [f_end]
.back:
        dec     ebx
        cmp     ebx, [f_first]
        jl      .stores
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .back
        lea     rax, [o_uses]
        cmp     dword [rax+rbx*4], 0
        jne     .back
        mov     ecx, ebx
        call    removable
        test    eax, eax
        jz      .back
        lea     rax, [o_dead]
        mov     byte [rax+rbx], 1
        mov     ecx, ebx
        mov     edx, -1
        call    use_delta
        inc     dword [st_dead]
        mov     r12d, 1
        jmp     .back
.stores:                                ; local never loaded: its stores go
        mov     ebx, [f_first]
.st:
        cmp     ebx, [f_end]
        jae     .again
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .st_next
        mov     ecx, ebx
        call    inst_ptr
        cmp     dword [rax+IRI_OP], IROP_STORE
        jne     .st_next
        mov     r8, rax
        call    opnd_ptr
        cmp     dword [rax+IRO_KIND], IRK_LOCAL
        jne     .st_next
        mov     edx, [rax+IRO_INDEX]
        lea     r9, [l_flag]
        cmp     byte [r9+rdx], 0
        jne     .st_next
        lea     r9, [l_loads]
        cmp     dword [r9+rdx*4], 0
        jne     .st_next
        lea     rax, [o_dead]
        mov     byte [rax+rbx], 1
        mov     ecx, ebx
        mov     edx, -1
        call    use_delta
        inc     dword [st_dead]
        mov     r12d, 1
.st_next:
        inc     ebx
        jmp     .st
.again:
        test    r12d, r12d
        jz      .out
        dec     r13d
        jnz     .round
.out:
        add     rsp, 40
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; compact() -- write the function's live instructions, blocks and operands at
; the compaction cursors
; ---------------------------------------------------------------------------
%define C_NEWB  dword [cp_newb]
%define C_NEWI  dword [cp_newi]
%define C_OB0   qword [cp_ob0]
compact:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        push    rsi
        push    rdi
        sub     rsp, 56
        ; ---- old data into the scratch tables
        mov     eax, [f_first]
        shl     rax, 5
        lea     rsi, [ir_insts]
        add     rsi, rax
        lea     rdi, [tmp_insts]
        mov     ecx, [f_end]
        sub     ecx, [f_first]
        shl     ecx, 5
        rep     movsb
        mov     eax, [f_b0]
        shl     rax, 4
        lea     rsi, [ir_blocks]
        add     rsi, rax
        lea     rdi, [tmp_blks]
        mov     ecx, [f_nb]
        shl     ecx, 4
        rep     movsb
        ; operand span: from the first instruction's run to the end of the last
        lea     rax, [tmp_insts]
        mov     ecx, [rax+IRI_OPND0]
        mov     C_OB0, rcx
        mov     edx, [f_end]
        sub     edx, [f_first]
        dec     edx
        shl     edx, 5
        mov     r8d, [rax+rdx+IRI_OPND0]
        add     r8d, [rax+rdx+IRI_NOPND]
        sub     r8d, ecx
        lea     rsi, [ir_opnds]
        lea     rsi, [rsi+rcx*8]
        lea     rdi, [tmp_opnds]
        mov     ecx, r8d
        rep     movsq

        ; ---- numbering: blocks and instructions in output order
        mov     eax, [w_inst]
        mov     [w_first], eax
        mov     dword C_NEWB, 0
        mov     dword C_NEWI, 0
        xor     ebx, ebx
.num:
        cmp     ebx, [f_nb]
        jae     .emit
        lea     rdx, [b_reach]
        cmp     byte [rdx+rbx], 0
        je      .num_next
        lea     rdx, [b_merged]
        cmp     byte [rdx+rbx], 0
        jne     .num_next
        mov     eax, C_NEWB
        lea     rdx, [b_new]
        mov     [rdx+rbx*4], eax
        inc     dword C_NEWB
        mov     r12d, ebx
.num_chain:
        mov     ecx, r12d
        mov     r8d, C_NEWI
        call    number_block
        mov     C_NEWI, r8d
        lea     rdx, [b_after]
        mov     r12d, [rdx+r12*4]
        cmp     r12d, -1
        jne     .num_chain
.num_next:
        inc     ebx
        jmp     .num

        ; ---- copy, with operands renumbered
.emit:
        mov     eax, [w_blk]
        mov     [cp_fb], eax           ; this function's first block
        mov     dword C_NEWB, 0
        xor     ebx, ebx
.em_block:
        cmp     ebx, [f_nb]
        jae     .finish
        lea     rdx, [b_reach]
        cmp     byte [rdx+rbx], 0
        je      .em_next
        lea     rdx, [b_merged]
        cmp     byte [rdx+rbx], 0
        jne     .em_next
        ; the block record
        mov     eax, [cp_fb]
        add     eax, C_NEWB
        shl     rax, 4
        lea     rdx, [ir_blocks]
        add     rdx, rax
        mov     eax, [w_inst]
        mov     [rdx+IRB_INST0], eax
        mov     [cp_bi], eax
        mov     eax, [f_idx]
        mov     [rdx+IRB_FUNC], eax
        mov     dword [rdx+12], 0
        mov     qword [cp_brec], rdx
        mov     r12d, ebx
.em_chain:
        mov     ecx, r12d
        call    emit_block
        lea     rdx, [b_after]
        mov     r12d, [rdx+r12*4]
        cmp     r12d, -1
        jne     .em_chain
        mov     rdx, qword [cp_brec]
        mov     eax, [w_inst]
        sub     eax, [cp_bi]
        mov     [rdx+IRB_NINST], eax
        inc     dword C_NEWB
.em_next:
        inc     ebx
        jmp     .em_block
.finish:
        mov     rax, [f_rec]
        mov     ecx, [cp_fb]
        mov     [rax+IRF_BLOCK0], ecx
        mov     ecx, C_NEWB
        mov     [rax+IRF_NBLOCK], ecx
        add     [w_blk], ecx
        mov     eax, [f_nb]
        sub     eax, ecx
        add     [st_blocks], eax
        add     rsp, 56
        pop     rdi
        pop     rsi
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; number_block(ecx = block, r8d = next output instruction index) -> r8d
; Assigns o_newidx to the instructions that stay. The cursor counts from
; w_first, the module index where this function's output starts.
number_block:
        push    rbx
        push    r12
        push    r13
        push    r14
        sub     rsp, 40
        mov     r14d, ecx
        call    blk_ptr
        mov     ebx, [rax+IRB_INST0]
        mov     r12d, [rax+IRB_NINST]
        add     r12d, ebx
        lea     rdx, [b_after]
        mov     r13d, [rdx+r14*4]
        lea     rdx, [b_term]
        mov     r9d, [rdx+r14*4]
.next:
        cmp     ebx, r12d
        jae     .out
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .skip
        cmp     r13d, -1
        je      .keep
        cmp     ebx, r9d
        je      .skip                   ; the `br` into the merged block
.keep:
        mov     eax, [w_first]
        add     eax, r8d
        lea     rdx, [o_newidx]
        mov     [rdx+rbx*4], eax
        inc     r8d
.skip:
        inc     ebx
        jmp     .next
.out:
        add     rsp, 40
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; emit_block(ecx = block): copy its kept instructions to ir_insts[w_inst..]
emit_block:
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        push    rsi
        push    rdi
        sub     rsp, 56
        mov     r14d, ecx
        call    blk_ptr
        lea     rdx, [tmp_blks]
        mov     ecx, r14d
        shl     ecx, 4
        mov     ebx, [rdx+rcx+IRB_INST0]
        mov     r12d, [rdx+rcx+IRB_NINST]
        add     r12d, ebx
        lea     rdx, [b_after]
        mov     r13d, [rdx+r14*4]
        lea     rdx, [b_term]
        mov     r15d, [rdx+r14*4]
.next:
        cmp     ebx, r12d
        jae     .out
        lea     rax, [o_dead]
        cmp     byte [rax+rbx], 0
        jne     .skip
        cmp     r13d, -1
        je      .keep
        cmp     ebx, r15d
        je      .skip
.keep:
        ; old record in tmp_insts
        mov     eax, ebx
        sub     eax, [f_first]
        shl     rax, 5
        lea     rsi, [tmp_insts]
        add     rsi, rax
        mov     eax, [w_inst]
        shl     rax, 5
        lea     rdi, [ir_insts]
        add     rdi, rax
        mov     ecx, 4
        rep     movsq
        sub     rdi, IRI_SIZE
        sub     rsi, IRI_SIZE
        mov     r8d, [w_opnd]
        mov     r9d, [rsi+IRI_OPND0]
        mov     [rdi+IRI_OPND0], r8d
        mov     r10d, [rsi+IRI_NOPND]
        sub     r9, [cp_ob0]
        lea     rsi, [tmp_opnds]
        lea     rsi, [rsi+r9*8]
        mov     eax, [w_opnd]
        lea     rdi, [ir_opnds]
        lea     rdi, [rdi+rax*8]
        xor     ecx, ecx
.op:
        cmp     ecx, r10d
        jae     .ops_done
        mov     rax, [rsi]
        mov     edx, eax                ; kind
        cmp     edx, IRK_VALUE
        je      .o_value
        cmp     edx, IRK_BLOCK
        je      .o_block
.o_store:
        mov     [rdi], rax
        add     rsi, IRO_SIZE
        add     rdi, IRO_SIZE
        inc     ecx
        jmp     .op
.o_value:
        shr     rax, 32
        lea     rdx, [o_newidx]
        mov     eax, [rdx+rax*4]
        shl     rax, 32
        or      rax, IRK_VALUE
        jmp     .o_store
.o_block:
        shr     rax, 32
        lea     rdx, [b_new]
        mov     eax, [rdx+rax*4]
        shl     rax, 32
        or      rax, IRK_BLOCK
        jmp     .o_store
.ops_done:
        add     [w_opnd], r10d
        inc     dword [w_inst]
.skip:
        inc     ebx
        jmp     .next
.out:
        add     rsp, 56
        pop     rdi
        pop     rsi
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret
