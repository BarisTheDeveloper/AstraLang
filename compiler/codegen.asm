; ============================================================================
;  compiler/codegen.asm -- AST -> NASM x86-64 (Windows x64 ABI)
;
;  Calling convention for generated code (internal, documented in
;  docs/COMPILER_ARCHITECTURE.md):
;      Int/Bool/Char/String value  -> rax
;      Float value                 -> xmm0
;      argument registers          -> rcx, rdx, r8, r9   (integer class)
;                                     xmm0..xmm3          (float class)
;                                     past the four of its class, parameter i is
;                                     at [rsp+8*i] of the caller, [rbp+16+8*i] here
;
;  Every function reserves a fixed 8 KiB frame:
;      [rbp-8 .. rbp-3200]    locals (400 slots)
;      [rbp-4096-8*k]         expression temporaries
;  A fixed frame keeps rsp 16-byte aligned at every call and makes the
;  backend a single pass.  It is deliberate and documented, not accidental.
; ============================================================================

default rel
bits 64
%include "astra.inc"
extern mod_runtime

global cg_errs
global codegen_run

; 8-byte temporaries live below the sema-sized locals (cg_framel); the frame
; size is only known after the body, so it is emitted as an equ
%define TEMP_MAX    444
%define STR_CAP     16384                 ; string literals (sema STR_MAX)

section .data
align 8
cg_errs:    dq 0
cg_nstr:    dq 0
cg_label:   dq 0
cg_temp:    dq 0
cg_framel:  dq 0               ; bytes of locals (r10 save included), 16-aligned
cg_maxout:  dq 0               ; bytes of outgoing arguments, the shadow space included
cg_maxtemp: dq 0               ; temporaries used by the current function
cg_cur_node: dq 0              ; innermost node being generated (span for limit errors)
cg_loop:    dq 0
cg_retlab:  dq 0
cg_curret:  dq 0
cg_curfn:   dq 0
cg_pin_node: dq 0              ; lvalue whose address is held in a temporary
cg_pin_off:  dq 0

section .bss
strtab:     resb 32*STR_CAP
globs:      resq 1024
cg_breaklab:    resq 256
cg_rest:    resd 1                      ; 1: emit_divseq is for %
cg_continuelab: resq 256

section .rdata
hdr1:       db "default rel", 10, "bits 64", 10, 10, 0
hdr2:       db "global astra_main", 10
            db "extern astra_print_str", 10
            db "extern astra_print_int", 10
            db "extern astra_print_bool", 10
            db "extern astra_print_char", 10
            db "extern astra_print_float", 10
            db "extern astra_print_nl", 10
            db "extern astra_str_eq", 10
            db "extern astra_set_target", 10
            db "extern astra_div_zero", 10, "extern astra_overflow", 10
            db "extern astra_shift_range", 10
            db "extern astra_dead", 10, "extern astra_shadow", 10
            db "extern astra_halloc", 10, "extern astra_hvar", 10
            db "extern astra_hfree", 10
            db "extern astra_chkstk", 10
            db "extern astra_bounds_fail", 10, 10, 0
hdr_rdata:  db "section .rdata", 10, 0
s_c_empty:  db "astra_str_empty: dq 0", 10, 0
hdr_data:   db "section .data", 10, 0
hdr_text:   db "section .text", 10, 0
s_c_one:    db "astra_c_one: dq 1.0", 10, 0
s_c_half:   db "astra_c_zero: dq 0.0", 10, 0

t_lea:      db "    lea rax, [rel ", 0
t_leaend:   db "]", 10, 0
t_load_g:   db "    mov rax, [rel ", 0
t_loadsd_g: db "    movsd xmm0, [rel ", 0
t_store_g:  db "    mov [rel ", 0
t_storesd_g: db "    movsd [rel ", 0
t_closeb:   db "], rax", 10, 0
t_closebsd: db "], xmm0", 10, 0

t_mov_i:    db "    mov rax, ", 0
t_movq_x:   db "    movq xmm0, rax", 10, 0
t_mov_q:    db "    movq rax, xmm0", 10, 0

t_test:     db "    test rax, rax", 10, 0
t_jz:       db "    jz .L", 0
t_jnz:      db "    jnz .L", 0
t_jmp:      db "    jmp .L", 0
t_lab:      db ".L", 0
t_retlab:   db ".Lret", 0

t_fn:       db 10, "astra_fn_", 0
t_extern_fn: db 10, "extern astra_fn_", 0
; the frame is larger than a guard page: touch each page in order first
t_prol1:    db "    push rbp", 10, "    mov rbp, rsp", 10, "    mov eax, astra_frame_", 0
t_prol2:    db 10, "    call astra_chkstk", 10, "    sub rsp, astra_frame_", 0
t_prol3:    db 10, 0
t_frame_a:  db "astra_frame_", 0
t_frame_b:  db " equ ", 0
t_epi_zero: db "    xor eax, eax", 10, 0
t_epi_zero_f: db "    xorpd xmm0, xmm0", 10, 0
t_epi:      db "    leave", 10, "    ret", 10, 0
t_call:     db "    call ", 0
t_call_f:   db "    call astra_fn_", 0

t_st_i:     db "    mov [rbp-", 0
t_st_f:     db "    movsd [rbp-", 0
t_st_z:     db "    mov qword [rbp-", 0
t_zfill:    db "    lea rdi, [rbp-", 0
t_zfill2:   db "]", 10, "    xor eax, eax", 10, "    mov ecx, ", 0
t_st_end:   db "], rax", 10, 0
t_st_end_f: db "], xmm0", 10, 0
t_st_end_z: db "], 0", 10, 0
t_ld_i:     db "    mov rax, [rbp-", 0
t_ld_f:     db "    movsd xmm0, [rbp-", 0
t_ld_end:   db "]", 10, 0
t_st_out:   db "    mov [rsp+", 0

t_mov_rcx:  db "    mov rcx, rax", 10, 0
t_mov_r8:   db "    mov r8, rax", 10, 0
t_mov_r9:   db "    mov r9, rax", 10, 0
t_ld_rcx_t: db "    mov rcx, [rbp-", 0
t_ld_rdx_t: db "    mov rdx, [rbp-", 0
t_ld_r8_t:  db "    mov r8, [rbp-", 0
t_ld_r9_t:  db "    mov r9, [rbp-", 0
t_ld_x0_t:  db "    movsd xmm0, [rbp-", 0
t_ld_x1_t:  db "    movsd xmm1, [rbp-", 0
t_ld_x2_t:  db "    movsd xmm2, [rbp-", 0
t_ld_x3_t:  db "    movsd xmm3, [rbp-", 0

t_add:      db "    add rax, rcx", 10, 0
t_sub:      db "    sub rax, rcx", 10, 0
t_imul:     db "    imul rax, rcx", 10, 0
t_jo:       db "    jo astra_overflow", 10, 0
t_cqo:      db "    cqo", 10, "    idiv rcx", 10, 0
t_mod:      db "    mov rax, rdx", 10, 0
t_and:      db "    and rax, rcx", 10, 0
t_or:       db "    or rax, rcx", 10, 0
t_xor:      db "    xor rax, rcx", 10, 0
t_shl:      db "    shl rax, cl", 10, 0
t_sar:      db "    sar rax, cl", 10, 0
t_neg:      db "    neg rax", 10, 0
t_not:      db "    not rax", 10, 0
t_inc:      db "    add rax, 1", 10, 0
t_movrcx:   db "    mov rcx, rax", 10, 0

t_cmp:      db "    cmp rax, rcx", 10, 0
t_setl:     db "    setl al", 10, 0
t_setg:     db "    setg al", 10, 0
t_setle:    db "    setle al", 10, 0
t_setge:    db "    setge al", 10, 0
t_sete:     db "    sete al", 10, 0
t_setne:    db "    setne al", 10, 0
t_setzx:    db "    movzx eax, al", 10, 0

t_addsd:    db "    addsd xmm0, xmm1", 10, 0
t_subsd:    db "    subsd xmm0, xmm1", 10, 0
t_mulsd:    db "    mulsd xmm0, xmm1", 10, 0
t_divsd:    db "    divsd xmm0, xmm1", 10, 0
t_movapd:   db "    movapd xmm1, xmm0", 10, 0
t_movapd2:  db "    movapd xmm0, xmm1", 10, 0
t_comisd:   db "    comisd xmm0, xmm1", 10, 0
t_comisd_rev: db "    comisd xmm1, xmm0", 10, 0
t_sete_ord: db "    sete al", 10, "    setnp cl", 10, "    and al, cl", 10, 0
t_setne_unord: db "    setne al", 10, "    setp cl", 10, "    or al, cl", 10, 0
t_seta:     db "    seta al", 10, 0
t_setae:    db "    setae al", 10, 0
t_cvtsi:    db "    cvtsi2sd xmm0, rax", 10, 0
t_cvtsi1:   db "    cvtsi2sd xmm1, rax", 10, 0
t_movsd_t:  db "    movsd [rbp-", 0
t_movsd_e:  db "], xmm0", 10, 0

t_negf:     db "    movq rax, xmm0", 10, "    btc rax, 63", 10, "    movq xmm0, rax", 10, 0
t_sete_nz:  db "    test rax, rax", 10, "    sete al", 10, "    movzx eax, al", 10, 0

t_prni:     db "    mov rcx, rax", 10, "    call astra_print_int", 10, 0
t_prnb:     db "    mov rcx, rax", 10, "    call astra_print_bool", 10, 0
t_prnc:     db "    mov rcx, rax", 10, "    call astra_print_char", 10, 0
t_prns:     db "    lea rcx, [rel astra_str_empty]", 10, "    test rax, rax", 10, "    cmovz rax, rcx", 10, "    mov rdx, [rax]", 10, "    lea rcx, [rax+8]", 10, "    call astra_print_str", 10, 0
t_prnf:     db "    call astra_print_float", 10, 0
t_nl:       db "    call astra_print_nl", 10, 0

t_streq1:   db "    lea rcx, [rel astra_str_empty]", 10, "    test rax, rax", 10, "    cmovz rax, rcx", 10, "    mov r8, rax", 10, "    mov r9, [r8]", 10, "    add r8, 8", 10, 0
t_streq2:   db "    mov rcx, [rbp-", 0
t_streq3:   db "]", 10, "    lea rax, [rel astra_str_empty]", 10, "    test rcx, rcx", 10, "    cmovz rcx, rax", 10, "    mov rdx, [rcx]", 10, "    add rcx, 8", 10, "    call astra_str_eq", 10, 0

t_mainw1:   db 10, "astra_main:", 10, "    sub rsp, 40", 10, "    call astra_fn_main", 10, 0
t_mainw2:   db "    add rsp, 40", 10, "    ret", 10, 0

t_dq:       db "    dq ", 0
t_bss:      db "section .bss", 10, "alignb 8", 10, 0
t_resb:     db "    resb ", 0
t_resb_tail: db 10, "section .data", 0
t_db:       db "    db ", 0
t_comma:    db ",", 0

s_globals_head: db 0, 0

section .text

; ---------------------------------------------------------------------------
; E(rcx = NUL) -- append text to the function buffer
; ---------------------------------------------------------------------------
E:
        sub     rsp, 40
        push    rcx
        call    b2_cstr
        pop     rcx
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; EI(rcx = value)
; ---------------------------------------------------------------------------
EI:
        sub     rsp, 40
        push    rcx
        call    b2_i64
        pop     rcx
        add     rsp, 40
        ret

EN:
        sub     rsp, 40
        mov     ecx, 10
        call    b2_putc
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; newlabel() -> ecx
; ---------------------------------------------------------------------------
newlabel:
        mov     rax, [cg_label]
        inc     qword [cg_label]
        mov     ecx, eax
        ret

; ---------------------------------------------------------------------------
; emit_lab(ecx = id)
; ---------------------------------------------------------------------------
emit_lab:
        sub     rsp, 40
        push    rcx
        lea     rcx, [rel t_lab]
        call    E
        pop     rcx
        mov     ecx, ecx
        call    EI
        lea     rcx, [rel colonstr]
        call    E
        call    EN
        add     rsp, 40
        ret

section .rdata
colonstr: db ":", 0
section .text

; ---------------------------------------------------------------------------
; emit_jmp_id(ecx)
; ---------------------------------------------------------------------------
emit_jmp_id:
        sub     rsp, 40
        push    rcx
        lea     rcx, [rel t_jmp]
        call    E
        pop     rcx
        mov     ecx, ecx
        call    EI
        call    EN
        add     rsp, 40
        ret

emit_jz_id:
        sub     rsp, 40
        push    rcx
        lea     rcx, [rel t_jz]
        call    E
        pop     rcx
        mov     ecx, ecx
        call    EI
        call    EN
        add     rsp, 40
        ret

emit_jnz_id:
        sub     rsp, 40
        push    rcx
        lea     rcx, [rel t_jnz]
        call    E
        pop     rcx
        mov     ecx, ecx
        call    EI
        call    EN
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; str_register(rcx = ptr, rdx = len) -> eax = id
; ---------------------------------------------------------------------------
str_register:
        mov     rax, [cg_nstr]
        cmp     rax, STR_CAP              ; sema (STR_MAX) rejects more; never overrun
        jae     .full
        mov     r8, rax
        shl     r8, 5
        lea     rdi, [rel strtab]
        add     rdi, r8
        mov     [rdi], rcx
        mov     [rdi+8], rdx
        inc     qword [cg_nstr]
        ret
.full:
        and     rsp, -16
        sub     rsp, 32
        call    dg_too_deep

; ---------------------------------------------------------------------------
; temp_off(ecx = temp index) -> eax = byte offset from rbp
; ---------------------------------------------------------------------------
temp_off:
        cmp     ecx, TEMP_MAX
        jae     .too_deep
        mov     eax, ecx
        inc     eax                       ; temporaries used so far
        cmp     rax, [cg_maxtemp]
        jbe     .known
        mov     [cg_maxtemp], rax
.known:
        shl     eax, 3
        add     eax, [cg_framel]          ; temp i sits at rbp-(locals + 8*(i+1))
        ret
.too_deep:
        and     rsp, -16
        sub     rsp, 32
        mov     rcx, [cg_cur_node]
        call    dg_limit_at

; ---------------------------------------------------------------------------
; slot_off(ecx = slot) -> eax = byte offset from rbp
; ---------------------------------------------------------------------------
slot_off:
        ; sema stores the rbp-relative byte offset directly
        mov     eax, ecx
        ret

; ---------------------------------------------------------------------------
; cg_addr(rcx = node) -- leaves the address of an lvalue in rax
;   N_IDENT (local/global), N_MEMBER, N_INDEX, N_DEREF. Any other node is an
;   internal error: emitting nothing would leave a stale rax as the address.
; ---------------------------------------------------------------------------
cg_addr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], r12
        mov     [rbp-16], rcx
        test    rcx, rcx
        jz      .cur_skip
        mov     [cg_cur_node], rcx
.cur_skip:
        test    rcx, rcx
        jz      .no_node
        cmp     rcx, [cg_pin_node]
        je      .pinned
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INDEX
        je      .index
        cmp     eax, N_MEMBER
        je      .member
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_VARDECL             ; destination of `P b = a;`
        je      .ident
        cmp     eax, N_DEREF
        je      .deref
        cmp     eax, N_CALL
        je      .result
        cmp     eax, N_ARRAY
        je      .result
        cmp     eax, N_ASSIGN
        je      .assigned
        mov     ecx, eax
        call    dg_ice_node
.assigned:
        ;   `a = b` as a value is its target; the copy has left rdi behind it
        call    cg_expr
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_size
        mov     [rbp-24], eax
        lea     rcx, [rel t_lea_behind]
        call    E
        mov     ecx, [rbp-24]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     rax, [rbp-16]
        jmp     .done
.no_node:
        xor     ecx, ecx
        call    dg_ice_node
.result:
        ;   a struct-valued call or `[a, b]` leaves the address of its temporary in rax
        mov     rcx, [rbp-16]
        call    cg_expr
        mov     rax, [rbp-16]
        jmp     .done
.deref:
        ;   the pointer value is the address; it is checked here (null, deleted),
        ;   before any field or element offset is added to it
        mov     rax, [rbp-16]
        mov     rcx, [rax+NA_A]
        call    cg_expr
        call    newlabel
        mov     [rbp-24], ecx
        lea     rcx, [rel t_alive]
        call    E
        lea     rcx, [rel t_jg]
        mov     edx, [rbp-24]
        call    emit_jl
        lea     rcx, [rel t_call_dead]
        call    E
        mov     ecx, [rbp-24]
        call    emit_lab
        mov     rax, [rbp-16]
        jmp     .done
.pinned:
        lea     rcx, [rel t_ld_i]
        call    E
        mov     rcx, [cg_pin_off]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        jmp     .done
.index:
        ;   base address -> temp; index in rax; unsigned bounds check;
        ;   rax = base + index * stride
        mov     rax, [rbp-16]
        mov     rcx, [rax+NA_A]
        call    cg_addr
        mov     ecx, [cg_temp]
        inc     qword [cg_temp]
        call    temp_off
        mov     [rbp-24], rax
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-24]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        mov     rax, [rbp-16]
        mov     rcx, [rax+NA_B]
        call    cg_expr
        mov     rax, [rbp-16]
        mov     rax, [rax+NA_A]
        mov     ecx, [rax+NA_TTYPE]          ; array type of the base
        call    ty_len
        mov     [rbp-32], rax
        call    newlabel
        mov     [rbp-40], ecx
        lea     rcx, [rel t_cmp_rax]
        call    E
        mov     rcx, [rbp-32]
        call    EI
        call    EN
        lea     rcx, [rel t_jb_lbl]
        mov     edx, [rbp-40]
        call    emit_jl
        lea     rcx, [rel t_oob_args]
        call    E
        mov     rcx, [rbp-32]
        call    EI
        call    EN
        lea     rcx, [rel t_call_oob]
        call    E
        mov     ecx, [rbp-40]
        call    emit_lab
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_TTYPE]          ; element type
        call    ty_size
        mov     [rbp-32], rax
        lea     rcx, [rel t_imul_rax]
        call    E
        mov     rcx, [rbp-32]
        call    EI
        call    EN
        lea     rcx, [rel t_add_temp]
        call    E
        mov     rcx, [rbp-24]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        dec     qword [cg_temp]
        mov     rax, [rbp-16]
        jmp     .done
.ident:
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_FLAGS]
        test    ecx, FL_GLOBAL
        jnz     .global
        test    ecx, FL_BYREF
        jz      .local
        lea     rcx, [rel t_ld_i]           ; the slot holds the address
        call    E
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_SLOT]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     rax, [rbp-16]
        jmp     .done
.local:
        lea     rcx, [rel t_lea_local]
        call    E
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_SLOT]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     rax, [rbp-16]
        jmp     .done
.global:
        lea     rcx, [rel t_lea_global]
        call    E
        mov     rax, [rbp-16]
        mov     rcx, [rax+NA_B]
        mov     edx, [rax+NA_LEN]
        call    b2_puts
        lea     rcx, [rel t_leag_end]
        call    E
        mov     rax, [rbp-16]
        jmp     .done
.member:
        mov     rax, [rbp-16]
        mov     rcx, [rax+NA_A]
        call    cg_addr                     ; rax = base address
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_SLOT]          ; field offset
        test    ecx, ecx
        jz      .mem_done
        lea     rdx, [rel t_add_rax]
        mov     rcx, rdx
        call    E
        mov     rax, [rbp-16]
        mov     ecx, [rax+NA_SLOT]
        call    EI
        call    EN                          ; end of the "add rax, N" line
.mem_done:
        mov     rax, [rbp-16]
.done:
        mov     r12, [rbp-8]
        leave
        ret

; ---------------------------------------------------------------------------
; emit_agg_copy(rcx = destination node, rdx = source node, r8d = snapshot)
;   A non-zero snapshot is a local that takes the source bytes before the
;   destination is evaluated.
;   Copies the whole struct by value. Both sides must be addressable; the
;   value convention for aggregates is "address in rax", never a pointer copy.
; ---------------------------------------------------------------------------
emit_agg_copy:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     [rbp-40], r8d
        mov     rcx, [rbp-16]
        call    cg_addr                      ; rax = source address
        cmp     dword [rbp-40], 0
        je      .source_ready
        mov     rcx, [rbp-8]
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_size
        mov     [rbp-24], eax
        lea     rcx, [rel t_mov_rsi]
        call    E
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [rbp-40]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_mov_rdi]
        call    E
        cmp     dword [rbp-24], 0
        jle     .snap_copied
        lea     rcx, [rel t_mov_ecx]
        call    E
        mov     ecx, [rbp-24]
        call    EI
        call    EN
        lea     rcx, [rel t_rep]
        call    E
.snap_copied:
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [rbp-40]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
.source_ready:
        mov     ecx, [cg_temp]
        inc     qword [cg_temp]
        call    temp_off
        mov     [rbp-32], rax
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-32]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        mov     rcx, [rbp-8]
        call    cg_addr                      ; rax = destination address
        lea     rcx, [rel t_mov_rdi]
        call    E
        lea     rcx, [rel t_ld_rsi_t]
        call    E
        mov     rcx, [rbp-32]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        dec     qword [cg_temp]
        mov     rcx, [rbp-8]
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_size
        test    eax, eax
        jle     .done                        ; never rep movsb with size <= 0
        mov     [rbp-24], eax                ; E clobbers rax; keep the size
        lea     rcx, [rel t_mov_ecx]
        call    E
        mov     ecx, [rbp-24]
        call    EI
        call    EN
        lea     rcx, [rel t_rep]
        call    E
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; store_to(rcx = node) -- store rax (or xmm0 for Float) into a variable node
; ---------------------------------------------------------------------------
store_to:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     eax, [rcx+NA_TTYPE]
        mov     [rbp-16], eax
        cmp     dword [rcx+NA_KIND], N_MEMBER
        je      .mem
        cmp     dword [rcx+NA_KIND], N_INDEX
        je      .mem
        cmp     dword [rcx+NA_KIND], N_DEREF
        je      .mem
        cmp     dword [rcx+NA_KIND], N_IDENT
        je      .variable
        cmp     dword [rcx+NA_KIND], N_VARDECL
        je      .variable
        mov     ecx, [rcx+NA_KIND]
        call    dg_ice_node
.variable:
        mov     eax, [rcx+NA_FLAGS]
        test    eax, FL_GLOBAL
        jnz     .global
        mov     ecx, [rcx+NA_SLOT]
        mov     [rbp-24], ecx
        cmp     dword [rbp-16], TY_FLOAT
        je      .local_f
        lea     rcx, [rel t_st_i]
        call    E
        mov     ecx, [rbp-24]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        jmp     .done
.local_f:
        lea     rcx, [rel t_st_f]
        call    E
        mov     ecx, [rbp-24]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_st_end_f]
        call    E
        jmp     .done
.mem:
        ; value in rax (or xmm0): park it in a temporary, compute the address,
        ; then store. rax/xmm0 still hold the stored value afterwards.
        mov     ecx, [cg_temp]
        inc     qword [cg_temp]
        call    temp_off
        mov     [rbp-24], rax
        lea     rcx, [rel t_st_i]
        cmp     dword [rbp-16], TY_FLOAT
        jne     .mem_save
        lea     rcx, [rel t_movsd_t]
.mem_save:
        call    E
        mov     rcx, [rbp-24]
        call    EI
        lea     rcx, [rel t_st_end]
        cmp     dword [rbp-16], TY_FLOAT
        jne     .mem_saved
        lea     rcx, [rel t_movsd_e]
.mem_saved:
        call    E
        mov     rcx, [rbp-8]
        call    cg_addr
        lea     rcx, [rel t_ld_rcx_t]
        call    E
        mov     rcx, [rbp-24]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_st_rax_ptr]
        call    E
        lea     rcx, [rel t_mov_rax_rcx]
        cmp     dword [rbp-16], TY_FLOAT
        jne     .mem_result
        lea     rcx, [rel t_movq_x0_rcx]
.mem_result:
        call    E
        dec     qword [cg_temp]
        jmp     .done
.global:
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_A]           ; token
        mov     edx, [rax+TK_LEN]
        mov     rsi, [rax+TK_PTR]
        mov     [rbp-32], rsi
        mov     [rbp-40], rdx
        cmp     dword [rbp-16], TY_FLOAT
        je      .global_f
        lea     rcx, [rel t_store_g]
        call    E
        jmp     .gname
.global_f:
        lea     rcx, [rel t_storesd_g]
        call    E
.gname:
        lea     rcx, [rel gname_prefix]
        call    E
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        call    b2_puts
        cmp     dword [rbp-16], TY_FLOAT
        je      .gend_f
        lea     rcx, [rel t_closeb]
        call    E
        jmp     .done
.gend_f:
        lea     rcx, [rel t_closebsd]
        call    E
.done:
        leave
        ret

section .rdata
gname_prefix: db "astra_g_", 0
section .text

; ---------------------------------------------------------------------------
; pin_addr(rcx = lvalue) -- for a field or element target of `+=`, `++` etc.
;   compute the address once and make later cg_addr calls reuse it, so that
;   `a[i++] += 1` runs `i++` once. Plain variables need no pinning.
;   The temporary stays reserved until unpin_addr.
; ---------------------------------------------------------------------------
pin_addr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        cmp     dword [rcx+NA_KIND], N_IDENT
        je      .done
        call    cg_addr
        mov     ecx, [cg_temp]
        inc     qword [cg_temp]
        call    temp_off
        mov     [rbp-16], rax
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-16]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        mov     rax, [rbp-8]
        mov     [cg_pin_node], rax
        mov     rax, [rbp-16]
        mov     [cg_pin_off], rax
.done:
        leave
        ret

unpin_addr:
        cmp     qword [cg_pin_node], 0
        je      .done
        mov     qword [cg_pin_node], 0
        dec     qword [cg_temp]
.done:
        ret

; ---------------------------------------------------------------------------
; cg_expr(rcx = node) -- value in rax (or xmm0 for Float)
; ---------------------------------------------------------------------------
cg_expr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 192
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], rcx
        test    rcx, rcx
        jz      .cur_skip
        mov     [cg_cur_node], rcx
.cur_skip:
        test    rcx, rcx
        jz      .no_node
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .intlit
        cmp     eax, N_BOOLLIT
        je      .intlit
        cmp     eax, N_CHARLIT
        je      .intlit
        cmp     eax, N_FLOATLIT
        je      .floatlit
        cmp     eax, N_STRLIT
        je      .strlit
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_BINOP
        je      .binop
        cmp     eax, N_UNOP
        je      .unop
        cmp     eax, N_ASSIGN
        je      .assign
        cmp     eax, N_INCDEC
        je      .incdec
        cmp     eax, N_CALL
        je      .call
        cmp     eax, N_MEMBER
        je      .member
        cmp     eax, N_INDEX
        je      .member
        cmp     eax, N_DEREF
        je      .member
        cmp     eax, N_ADDR
        je      .addr
        cmp     eax, N_NULL
        je      .zero
        cmp     eax, N_NEW
        je      .new
        cmp     eax, N_ARRAY
        je      .array
        mov     ecx, eax
        call    dg_ice_node
.no_node:
        xor     ecx, ecx
        call    dg_ice_node
; ---- [a, b]: the values go to its block one after the other, whose address is the value
.array:
        mov     r12, [rbp-32]
        mov     eax, [r12+NA_SLOT]
        mov     [rbp-88], eax             ; where the next value goes
        mov     ecx, [r12+NA_TTYPE]
        call    ty_elem
        mov     [rbp-92], eax
        mov     ecx, eax
        call    ty_size
        mov     [rbp-96], eax
        mov     rbx, [r12+NA_B]
.arr_value:
        test    rbx, rbx
        jz      .arr_done
        mov     rcx, rbx
        call    cg_expr
        mov     ecx, [rbp-92]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .arr_copy
        cmp     eax, TY_ARRAY
        je      .arr_copy
        cmp     eax, TY_FLOAT
        je      .arr_float
        lea     rcx, [rel t_st_i]
        call    E
        mov     ecx, [rbp-88]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        jmp     .arr_next
.arr_float:
        test    dword [rbx+NA_FLAGS], FL_TOFLOAT
        jz      .arr_store_f
        lea     rcx, [rel t_cvtsi]
        call    E
.arr_store_f:
        lea     rcx, [rel t_st_f]
        call    E
        mov     ecx, [rbp-88]
        call    EI
        lea     rcx, [rel t_st_end_f]
        call    E
        jmp     .arr_next
.arr_copy:
        lea     rcx, [rel t_mov_rsi]
        call    E
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [rbp-88]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_mov_rdi]
        call    E
        lea     rcx, [rel t_mov_ecx]
        call    E
        mov     ecx, [rbp-96]
        call    EI
        call    EN
        lea     rcx, [rel t_rep]
        call    E
.arr_next:
        mov     eax, [rbp-96]
        sub     [rbp-88], eax
        mov     rbx, [rbx+NA_NEXT]
        jmp     .arr_value
.arr_done:
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [r12+NA_SLOT]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        jmp     .done
; ---- new T: a zeroed heap block; the runtime never returns null -------------
.new:
        mov     rcx, [rbp-32]
        mov     ecx, [rcx+NA_C]
        call    ty_size
        mov     [rbp-40], eax
        lea     rcx, [rel t_mov_rcx_imm]
        call    E
        mov     ecx, [rbp-40]
        call    EI
        call    EN
        lea     rcx, [rel t_call_halloc]
        mov     rax, [rbp-32]
        test    dword [rax+NA_FLAGS], FL_HEAP
        jz      .new_plain
        lea     rcx, [rel t_call_hvar]
.new_plain:
        call    E
        jmp     .done
; ---- address-of: the address of the operand is the value --------------------
.addr:
        mov     rcx, [rbp-32]
        mov     rcx, [rcx+NA_A]
        call    cg_addr
        jmp     .done
; ---- member, element, dereference ----------------------------------------
.member:
        mov     rcx, [rbp-32]
        call    cg_addr
        mov     rcx, [rbp-32]
        mov     ecx, [rcx+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_FLOAT
        je      .mem_f
        cmp     eax, TY_STRUCT
        je      .done
        cmp     eax, TY_ARRAY
        je      .done
        lea     rcx, [rel t_ld_rax_ptr]
        call    E
        jmp     .done
.mem_f:
        lea     rcx, [rel t_ld_f_ptr]
        call    E
        jmp     .done

.intlit:
        lea     rcx, [rel t_mov_i]
        call    E
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_A]
        call    EI
        call    EN
        jmp     .done
.floatlit:
        lea     rcx, [rel t_mov_i]
        call    E
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_A]
        call    EI
        call    EN
        lea     rcx, [rel t_movq_x]
        call    E
        jmp     .done
.strlit:
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_A]
        mov     edx, [rax+NA_LEN]
        call    str_register
        mov     [rbp-40], eax
        lea     rcx, [rel t_lea]
        call    E
        lea     rcx, [rel sname]
        call    E
        mov     ecx, [rbp-40]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        jmp     .done
.ident:
        ; the value of a struct or array is its address, never its first word
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .addr_self
        cmp     eax, TY_ARRAY
        je      .addr_self
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_FLAGS]
        test    ecx, FL_GLOBAL
        jnz     .id_global
        mov     ecx, [rax+NA_SLOT]
        mov     [rbp-40], ecx
        mov     edx, [rax+NA_TTYPE]
        cmp     edx, TY_FLOAT
        je      .id_local_f
        lea     rcx, [rel t_ld_i]
        call    E
        mov     ecx, [rbp-40]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        jmp     .done
.id_local_f:
        lea     rcx, [rel t_ld_f]
        call    E
        mov     ecx, [rbp-40]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        jmp     .done
.id_global:
        mov     rax, [rbp-32]
        mov     rax, [rax+NA_A]
        mov     edx, [rax+TK_LEN]
        mov     rsi, [rax+TK_PTR]
        mov     [rbp-44], rsi
        mov     [rbp-56], rdx
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_TTYPE]
        cmp     ecx, TY_FLOAT
        je      .idg_f
        lea     rcx, [rel t_load_g]
        call    E
        jmp     .idg_name
.idg_f:
        lea     rcx, [rel t_loadsd_g]
        call    E
.idg_name:
        lea     rcx, [rel gname_prefix]
        call    E
        mov     rcx, [rbp-44]
        mov     rdx, [rbp-56]
        call    b2_puts
        lea     rcx, [rel t_closeb2]
        call    E
        jmp     .done

.addr_self:
        mov     rcx, [rbp-32]
        call    cg_addr
        jmp     .done

; ---- binary ---------------------------------------------------------------
.binop:
        mov     r12, [rbp-32]
        mov     [cg_curfn], r12
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_ANDAND
        je      .land
        cmp     eax, TT_OROR
        je      .lor
        ; string equality uses a descriptor pair instead of a numeric op
        mov     rax, [r12+NA_A]
        cmp     dword [rax+NA_TTYPE], TY_STRING
        je      .streq
        ; reserve one frame temporary for this nesting level
        mov     rax, [cg_temp]
        mov     [rbp-72], rax
        ; the temp is claimed only after the left operand is evaluated (see below)
        mov     rax, [r12+NA_A]
        mov     eax, [rax+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .a_float
        mov     dword [rbp-40], 0
        jmp     .check_b
.a_float:
        mov     dword [rbp-40], 1
.check_b:
        mov     rax, [r12+NA_B]
        mov     eax, [rax+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .b_float
        mov     dword [rbp-44], 0
        jmp     .dispatch
.b_float:
        mov     dword [rbp-44], 1
.dispatch:
        mov     eax, [rbp-40]
        add     eax, [rbp-44]
        cmp     eax, 0
        je      .int_int
        cmp     eax, 2
        je      .float_float
        jmp     .mixed

; ---- int op int -----------------------------------------------------------
.int_int:
        mov     rcx, [r12+NA_A]
        call    cg_expr
        inc     qword [cg_temp]           ; claim the temp now: the left operand is done
        mov     ecx, [rbp-72]
        call    temp_off
        mov     [rbp-80], rax
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        mov     rcx, [r12+NA_B]
        call    cg_expr
        lea     rcx, [rel t_movrcx]
        call    E
        lea     rcx, [rel t_ld_i]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     edx, [r12+NA_OP]
        cmp     edx, TT_SHL
        je      .int_shchk
        cmp     edx, TT_SHR
        jne     .int_nosh
.int_shchk:
        mov     rcx, [r12+NA_B]
        call    emit_shiftchk
.int_nosh:
        mov     edx, [r12+NA_OP]
        call    int_op
        dec     qword [cg_temp]
        jmp     .done

; ---- float op float -------------------------------------------------------
.float_float:
        mov     rcx, [r12+NA_A]
        call    cg_expr
        inc     qword [cg_temp]
        mov     ecx, [rbp-72]
        call    temp_off
        mov     [rbp-80], rax
        lea     rcx, [rel t_movsd_t]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_movsd_e]
        call    E
        mov     rcx, [r12+NA_B]
        call    cg_expr
        lea     rcx, [rel t_movapd]
        call    E
        lea     rcx, [rel t_ld_f]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     edx, [r12+NA_OP]
        call    float_op
        dec     qword [cg_temp]
        jmp     .done

; ---- mixed int/float ------------------------------------------------------
.mixed:
        mov     rcx, [r12+NA_A]
        call    cg_expr
        inc     qword [cg_temp]
        mov     ecx, [rbp-72]
        call    temp_off
        mov     [rbp-80], rax
        cmp     dword [rbp-40], 1
        jne     .mix_a_int
        lea     rcx, [rel t_movsd_t]
        call    E
        jmp     .mix_a_emit
.mix_a_int:
        lea     rcx, [rel t_st_i]
        call    E
.mix_a_emit:
        mov     rcx, [rbp-80]
        call    EI
        cmp     dword [rbp-40], 1
        jne     .mix_a_end
        lea     rcx, [rel t_movsd_e]
        call    E
        jmp     .mix_b
.mix_a_end:
        lea     rcx, [rel t_st_end]
        call    E
.mix_b:
        mov     rcx, [r12+NA_B]
        call    cg_expr
        cmp     dword [rbp-40], 1
        je      .mix_a_float
        ; a is Int, b is Float: xmm1 = b, xmm0 = (double) a
        lea     rcx, [rel t_movapd]
        call    E
        lea     rcx, [rel t_ld_i]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_cvtsi]
        call    E
        mov     edx, [r12+NA_OP]
        call    float_op
        dec     qword [cg_temp]
        jmp     .done
.mix_a_float:
        lea     rcx, [rel t_cvtsi1]
        call    E
        lea     rcx, [rel t_ld_f]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     edx, [r12+NA_OP]
        call    float_op
        dec     qword [cg_temp]
        jmp     .done

; ---- string equality ------------------------------------------------------
.streq:
        mov     rax, [cg_temp]
        mov     [rbp-72], rax
        mov     rcx, [r12+NA_A]
        call    cg_expr
        inc     qword [cg_temp]
        mov     ecx, [rbp-72]
        call    temp_off
        mov     [rbp-80], rax
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        mov     rcx, [r12+NA_B]
        call    cg_expr
        lea     rcx, [rel t_streq1]
        call    E
        lea     rcx, [rel t_streq2]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_streq3]
        call    E
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_NE
        je      .streq_neg
        cmp     eax, TT_SNE
        jne     .streq_end
.streq_neg:
        lea     rcx, [rel t_invert]
        call    E
.streq_end:
        dec     qword [cg_temp]
        jmp     .done

; ---- short circuit logical ------------------------------------------------
.land:
        call    newlabel
        mov     [rbp-52], ecx
        call    newlabel
        mov     [rbp-56], ecx
        mov     rcx, [r12+NA_A]
        call    cg_expr
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-52]
        call    emit_jz_id
        mov     rcx, [r12+NA_B]
        call    cg_expr
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-52]
        call    emit_jz_id
        lea     rcx, [rel t_mov_one]
        call    E
        mov     ecx, [rbp-56]
        call    emit_jmp_id
        mov     ecx, [rbp-52]
        call    emit_lab
        lea     rcx, [rel t_mov_zero]
        call    E
        mov     ecx, [rbp-56]
        call    emit_lab
        jmp     .done
.lor:
        call    newlabel
        mov     [rbp-52], ecx
        call    newlabel
        mov     [rbp-56], ecx
        mov     rcx, [r12+NA_A]
        call    cg_expr
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-52]
        call    emit_jnz_id
        mov     rcx, [r12+NA_B]
        call    cg_expr
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-52]
        call    emit_jnz_id
        lea     rcx, [rel t_mov_zero]
        call    E
        mov     ecx, [rbp-56]
        call    emit_jmp_id
        mov     ecx, [rbp-52]
        call    emit_lab
        lea     rcx, [rel t_mov_one]
        call    E
        mov     ecx, [rbp-56]
        call    emit_lab
        jmp     .done


; ---- unary ----------------------------------------------------------------
.unop:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    cg_expr
        mov     r12, [rbp-32]
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_BANG
        je      .u_not
        cmp     eax, TT_TILDE
        je      .u_tilde
        ; negation
        mov     rax, [r12+NA_A]
        mov     eax, [rax+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .u_negf
        lea     rcx, [rel t_neg]
        call    E
        mov     r12, [rbp-32]
        mov     rax, [r12+NA_A]
        cmp     dword [rax+NA_KIND], N_INTLIT   ; -9223372036854775808 fits
        je      .done
        lea     rcx, [rel t_jo]
        call    E
        jmp     .done
.u_negf:
        lea     rcx, [rel t_negf]
        call    E
        jmp     .done
.u_not:
        lea     rcx, [rel t_sete_nz]
        call    E
        jmp     .done
.u_tilde:
        lea     rcx, [rel t_not]
        call    E
        jmp     .done

;; ---- assignment -----------------------------------------------------------
.assign:
        mov     r12, [rbp-32]
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_ASSIGN
        je      .as_plain
        mov     rax, [r12+NA_A]
        cmp     dword [rax+NA_TTYPE], TY_FLOAT
        je      .as_float
        ; Int compound assignment
        mov     rax, [cg_temp]
        mov     [rbp-72], rax
        inc     qword [cg_temp]
        mov     rcx, [r12+NA_B]
        call    cg_expr
        mov     ecx, [rbp-72]
        call    temp_off
        mov     [rbp-80], rax
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        mov     rcx, [r12+NA_A]
        call    pin_addr
        mov     rcx, [r12+NA_A]
        call    cg_expr                    ; rax = old value
        lea     rcx, [rel t_ld_rcx_t]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E                          ; rcx = rhs value
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_SHLEQ
        je      .as_shchk
        cmp     eax, TT_SHREQ
        jne     .as_nosh
.as_shchk:
        mov     rcx, [r12+NA_B]
        call    emit_shiftchk
.as_nosh:
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_PLUSEQ
        je      .as_add
        cmp     eax, TT_MINUSEQ
        je      .as_sub
        cmp     eax, TT_STAREQ
        je      .as_mul
        cmp     eax, TT_SLASHEQ
        je      .as_div
        cmp     eax, TT_AMPEQ
        je      .as_and
        cmp     eax, TT_PIPEEQ
        je      .as_or
        cmp     eax, TT_CARETEQ
        je      .as_xor
        cmp     eax, TT_SHLEQ
        je      .as_shl
        jmp     .as_shr
.as_add:
        lea     rcx, [rel t_add]
        call    E
        jmp     .as_check
.as_sub:
        lea     rcx, [rel t_sub]
        call    E
        jmp     .as_check
.as_mul:
        lea     rcx, [rel t_imul]
        call    E
.as_check:
        lea     rcx, [rel t_jo]
        call    E
        jmp     .as_store
.as_div:
        call    emit_divseq
        jmp     .as_store
.as_and:
        lea     rcx, [rel t_and]
        call    E
        jmp     .as_store
.as_or:
        lea     rcx, [rel t_or]
        call    E
        jmp     .as_store
.as_xor:
        lea     rcx, [rel t_xor]
        call    E
        jmp     .as_store
.as_shl:
        lea     rcx, [rel t_shl]
        call    E
        jmp     .as_store
.as_shr:
        lea     rcx, [rel t_sar]
        call    E
        jmp     .as_store
.as_float:
        ; xmm0 = old value, xmm1 = right-hand side
        mov     rax, [cg_temp]
        mov     [rbp-72], rax
        inc     qword [cg_temp]
        mov     rcx, [r12+NA_B]
        call    cg_expr
        mov     rax, [r12+NA_B]
        cmp     dword [rax+NA_TTYPE], TY_INT
        jne     .asf_save
        lea     rcx, [rel t_cvtsi]
        call    E
.asf_save:
        mov     ecx, [rbp-72]
        call    temp_off
        mov     [rbp-80], rax
        lea     rcx, [rel t_movsd_t]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_movsd_e]
        call    E
        mov     rcx, [r12+NA_A]
        call    pin_addr
        mov     rcx, [r12+NA_A]
        call    cg_expr
        lea     rcx, [rel t_ld_x1_t]
        call    E
        mov     rcx, [rbp-80]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     eax, [r12+NA_OP]
        mov     edx, TT_PLUS
        cmp     eax, TT_PLUSEQ
        je      .asf_op
        mov     edx, TT_MINUS
        cmp     eax, TT_MINUSEQ
        je      .asf_op
        mov     edx, TT_STAR
        cmp     eax, TT_STAREQ
        je      .asf_op
        mov     edx, TT_SLASH
.asf_op:
        call    float_op
        jmp     .as_store

.as_plain:
        ; struct-to-struct assignment copies the value
        mov     rax, [r12+NA_A]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg0
        cmp     eax, TY_ARRAY
        jne     .as_scalar
.agg0:
        mov     rcx, [r12+NA_A]
        mov     rdx, [r12+NA_B]
        mov     r8d, [r12+NA_SLOT]
        call    emit_agg_copy
        jmp     .done
.as_scalar:
        mov     rcx, [r12+NA_B]
        call    cg_expr
        ; Int -> Float widening
        mov     rax, [r12+NA_A]
        cmp     dword [rax+NA_TTYPE], TY_FLOAT
        jne     .as_store
        mov     rax, [r12+NA_B]
        cmp     dword [rax+NA_TTYPE], TY_INT
        jne     .as_store
        lea     rcx, [rel t_cvtsi]
        call    E
.as_store:
        mov     rcx, [r12+NA_A]
        call    store_to
        ; release the temporary if this was a compound assignment
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_ASSIGN
        je      .done
        dec     qword [cg_temp]
        call    unpin_addr
        jmp     .done


; ---- increment / decrement ------------------------------------------------
;   Store the new value; a postfix form then steps rax/xmm0 back by one.
.incdec:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    pin_addr
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    cg_expr
        mov     r12, [rbp-32]
        mov     rax, [r12+NA_A]
        cmp     dword [rax+NA_TTYPE], TY_FLOAT
        je      .inc_f
        lea     rcx, [rel t_inc]
        cmp     dword [r12+NA_OP], TT_MINUSMINUS
        jne     .inc_emit
        lea     rcx, [rel t_dec]
.inc_emit:
        call    E
        lea     rcx, [rel t_jo]
        call    E
        mov     rcx, [r12+NA_A]
        call    store_to
        call    unpin_addr
        test    dword [r12+NA_FLAGS], FL_POSTFIX
        jz      .done
        lea     rcx, [rel t_dec]
        cmp     dword [r12+NA_OP], TT_MINUSMINUS
        jne     .inc_back
        lea     rcx, [rel t_inc]
.inc_back:
        call    E
        jmp     .done
.inc_f:
        lea     rcx, [rel t_add_one_f]
        cmp     dword [r12+NA_OP], TT_MINUSMINUS
        jne     .incf_emit
        lea     rcx, [rel t_sub_one_f]
.incf_emit:
        call    E
        mov     rcx, [r12+NA_A]
        call    store_to
        call    unpin_addr
        test    dword [r12+NA_FLAGS], FL_POSTFIX
        jz      .done
        lea     rcx, [rel t_sub_one_f]
        cmp     dword [r12+NA_OP], TT_MINUSMINUS
        jne     .incf_back
        lea     rcx, [rel t_add_one_f]
.incf_back:
        call    E
        jmp     .done

; ---- call -----------------------------------------------------------------
.call:
        mov     r12, [rbp-32]
        mov     eax, [r12+NA_OP]
        test    eax, eax
        jnz     .builtin
        ; user function
        xor     r13d, r13d                ; arg index
        mov     rbx, [r12+NA_B]
        mov     rax, [cg_temp]
        mov     [rbp-72], rax             ; first of this call's temporaries: four or more
        mov     rax, [r12+NA_E]
        mov     eax, [rax+MOD_FN_NPARAM]
        mov     ecx, 4
        cmp     eax, ecx
        cmovb   eax, ecx
        mov     [rbp-104], eax
        add     [cg_temp], rax
        shl     eax, 3
        cmp     rax, [cg_maxout]
        jbe     .out_known
        mov     [cg_maxout], rax
.out_known:
        mov     eax, [r12+NA_SLOT]
        mov     [rbp-88], eax             ; where the next struct copy goes
        mov     dword [rbp-100], 0        ; size of a struct result, else 0
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg1
        cmp     eax, TY_ARRAY
        jne     .argloop_start
.agg1:
        mov     ecx, [r12+NA_TTYPE]
        call    ty_size
        cmp     eax, 8
        jge     .res_round
        mov     eax, 8
.res_round:
        add     eax, 7
        and     eax, -8
        mov     [rbp-100], eax
        sub     [rbp-88], eax             ; the copies follow the result
.argloop_start:
.argloop:
        test    rbx, rbx
        jz      .argdone
        mov     rcx, rbx
        call    cg_expr
        test    dword [rbx+NA_FLAGS], FL_TOFLOAT
        jz      .arg_nowiden
        lea     rcx, [rel t_cvtsi]
        call    E
.arg_nowiden:
        ; a struct is copied now, before the next argument can change it
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg2
        cmp     eax, TY_ARRAY
        jne     .arg_store
.agg2:
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_size
        mov     [rbp-96], eax
        lea     rcx, [rel t_mov_rsi]
        call    E
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [rbp-88]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_mov_rdi]
        call    E
        cmp     dword [rbp-96], 0
        jle     .arg_copied               ; never rep movsb with size <= 0
        lea     rcx, [rel t_mov_ecx]
        call    E
        mov     ecx, [rbp-96]
        call    EI
        call    EN
        lea     rcx, [rel t_rep]
        call    E
.arg_copied:
        ; the copy's address is the argument value
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [rbp-88]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        mov     eax, [rbp-96]
        cmp     eax, 8
        jge     .arg_round
        mov     eax, 8
.arg_round:
        add     eax, 7
        and     eax, -8
        sub     [rbp-88], eax
.arg_store:
        ; store into argument slot r13
        mov     ecx, [rbp-72]
        add     ecx, r13d
        call    temp_off
        mov     [rbp-64], rax
        test    dword [rbx+NA_FLAGS], FL_TOFLOAT
        jnz     .argf
        mov     eax, [rbx+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .argf
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-64]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        jmp     .argnext
.argf:
        lea     rcx, [rel t_movsd_t]
        call    E
        mov     rcx, [rbp-64]
        call    EI
        lea     rcx, [rel t_movsd_e]
        call    E
.argnext:
        inc     r13d
        mov     rbx, [rbx+NA_NEXT]
        jmp     .argloop
.argdone:
        ; load registers in ABI order
        xor     r13d, r13d                ; arg index
        xor     r10d, r10d                ; int position
        xor     r11d, r11d                ; float position
        mov     rbx, [r12+NA_B]
.regloop:
        test    rbx, rbx
        jz      .regdone
        test    dword [rbx+NA_FLAGS], FL_TOFLOAT
        jnz     .regf
        mov     eax, [rbx+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .regf
        mov     ecx, [rbp-72]
        add     ecx, r13d
        call    temp_off
        mov     [rbp-64], rax
        cmp     r10d, 0
        jne     .ri1
        lea     rcx, [rel t_ld_rcx_t]
        jmp     .riemit
.ri1:
        cmp     r10d, 1
        jne     .ri2
        lea     rcx, [rel t_ld_rdx_t]
        jmp     .riemit
.ri2:
        cmp     r10d, 3
        ja      .to_stack
        je      .ri3
        lea     rcx, [rel t_ld_r8_t]
        jmp     .riemit
.ri3:
        lea     rcx, [rel t_ld_r9_t]
.riemit:
        call    E
        mov     rcx, [rbp-64]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        inc     r10d
        jmp     .regnext
.regf:
        mov     ecx, [rbp-72]
        add     ecx, r13d
        call    temp_off
        mov     [rbp-64], rax
        cmp     r11d, 0
        jne     .rf1
        lea     rcx, [rel t_ld_x0_t]
        jmp     .rfemit
.rf1:
        cmp     r11d, 1
        jne     .rf2
        lea     rcx, [rel t_ld_x1_t]
        jmp     .rfemit
.rf2:
        cmp     r11d, 3
        ja      .to_stack
        je      .rf3
        lea     rcx, [rel t_ld_x2_t]
        jmp     .rfemit
.rf3:
        lea     rcx, [rel t_ld_x3_t]
.rfemit:
        call    E
        mov     rcx, [rbp-64]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        inc     r11d
        jmp     .regnext
.to_stack:
        ; either class: eight bytes, from the temporary to where the callee looks
        lea     rcx, [rel t_ld_i]
        call    E
        mov     rcx, [rbp-64]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_st_out]
        call    E
        lea     ecx, [r13*8]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
.regnext:
        inc     r13d
        mov     rbx, [rbx+NA_NEXT]
        jmp     .regloop
.regdone:
        mov     eax, [rbp-104]
        sub     [cg_temp], rax
        cmp     dword [rbp-100], 0
        je      .do_call
        lea     rcx, [rel t_lea_r10]
        call    E
        mov     ecx, [r12+NA_SLOT]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
.do_call:
        lea     rcx, [rel t_call_f]
        call    E
        mov     rax, [r12+NA_A]
        mov     rax, [rax+NA_A]           ; callee token
        mov     edx, [rax+TK_LEN]
        mov     rcx, [rax+TK_PTR]
        mov     rax, [r12+NA_E]
        mov     rax, [rax+MOD_FN_NODE]
        test    dword [rax+NA_FLAGS], FL_EXTERN
        jz      .callee
        call    mod_runtime               ; the runtime has one, for every module
.callee:
        call    b2_puts
        call    EN
        cmp     dword [rbp-100], 0
        je      .done
        lea     rcx, [rel t_lea_local]
        call    E
        mov     ecx, [r12+NA_SLOT]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        jmp     .done
.builtin:
        ; eprint switches the target only after the argument has been evaluated,
        ; so that output produced by the argument goes to its own stream
        mov     rbx, [r12+NA_B]
        test    rbx, rbx
        jnz     .bi_go
        cmp     dword [r12+NA_OP], 3
        jb      .bi_nl
        lea     rcx, [rel t_set_err]
        call    E
        jmp     .bi_nl
.bi_go:
        mov     rcx, rbx
        call    cg_expr
        cmp     dword [r12+NA_OP], 3
        jb      .bi_print
        ; the switch is a call: keep the value in a temporary across it
        mov     ecx, [cg_temp]
        inc     qword [cg_temp]
        call    temp_off
        mov     [rbp-88], rax
        cmp     dword [rbx+NA_TTYPE], TY_FLOAT
        je      .bi_save_f
        lea     rcx, [rel t_st_i]
        call    E
        mov     rcx, [rbp-88]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        lea     rcx, [rel t_set_err]
        call    E
        lea     rcx, [rel t_ld_i]
        jmp     .bi_reload
.bi_save_f:
        lea     rcx, [rel t_movsd_t]
        call    E
        mov     rcx, [rbp-88]
        call    EI
        lea     rcx, [rel t_movsd_e]
        call    E
        lea     rcx, [rel t_set_err]
        call    E
        lea     rcx, [rel t_ld_f]
.bi_reload:
        call    E
        mov     rcx, [rbp-88]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        dec     qword [cg_temp]
.bi_print:
        mov     rbx, [rbp-32]
        mov     rbx, [rbx+NA_B]
        mov     eax, [rbx+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .bi_f
        cmp     eax, TY_BOOL
        je      .bi_b
        cmp     eax, TY_CHAR
        je      .bi_c
        cmp     eax, TY_STRING
        je      .bi_s
        lea     rcx, [rel t_prni]
        call    E
        jmp     .bi_nl
.bi_f:
        lea     rcx, [rel t_prnf]
        call    E
        jmp     .bi_nl
.bi_b:
        lea     rcx, [rel t_prnb]
        call    E
        jmp     .bi_nl
.bi_c:
        lea     rcx, [rel t_prnc]
        call    E
        jmp     .bi_nl
.bi_s:
        lea     rcx, [rel t_prns]
        call    E
.bi_nl:
        mov     eax, [r12+NA_OP]
        cmp     eax, 2
        je      .bi_do_nl
        cmp     eax, 4
        jne     .bi_restore
.bi_do_nl:
        lea     rcx, [rel t_nl]
        call    E
.bi_restore:
        mov     eax, [r12+NA_OP]
        cmp     eax, 3
        jb      .done
        lea     rcx, [rel t_set_out]
        call    E
        jmp     .done
.zero:
        lea     rcx, [rel t_mov_zero]
        call    E
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        jmp     .fin

.fin:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

section .rdata
sname:      db "astra_str_", 0
t_closeb2:  db "]", 10, 0
t_invert:   db "    xor eax, 1", 10, 0
t_mov_one:  db "    mov eax, 1", 10, 0
t_mov_zero: db "    xor eax, eax", 10, 0
t_dec:      db "    sub rax, 1", 10, 0
t_mov_rax_rcx: db "    mov rax, rcx", 10, 0
t_add_one_f: db "    movsd xmm1, [rel astra_c_one]", 10, "    addsd xmm0, xmm1", 10, 0
t_sub_one_f: db "    movsd xmm1, [rel astra_c_one]", 10, "    subsd xmm0, xmm1", 10, 0

; division guard pieces
t_test_rcx:  db "    test rcx, rcx", 10, 0
t_cmp_m1:    db "    cmp rcx, -1", 10, 0
t_jz_lbl:    db "    jz .L", 0
t_je_lbl:    db "    je .L", 0
t_jmp_lbl:   db "    jmp .L", 0
t_do_idiv:   db "    cqo", 10, "    idiv rcx", 10, 0
t_negdiv:    db "    neg rax", 10, 0
t_no_rest:   db "    xor edx, edx", 10, 0
t_call_dz:   db "    call astra_div_zero", 10, 0
t_cmp_63:    db "    cmp rcx, 63", 10, 0
t_jbe_lbl:   db "    jbe .L", 0
t_call_sr:   db "    call astra_shift_range", 10, 0
t_alive:    db "    mov rcx, rax", 10, "    shr rcx, 4", 10
            db "    add rcx, [rel astra_shadow]", 10, "    cmp byte [rcx], 0", 10, 0
t_jg:       db "    jg .L", 0
t_call_dead: db "    call astra_dead", 10, 0
t_mov_rcx_imm: db "    mov rcx, ", 0
t_call_halloc: db "    call astra_halloc", 10, 0
t_call_hvar: db "    call astra_hvar", 10, 0
t_hfree:     db "    mov rcx, rax", 10, "    call astra_hfree", 10, 0
t_set_err:   db "    mov ecx, 2", 10, "    call astra_set_target", 10, 0
t_ld_rax_ptr: db "    mov rax, [rax]", 10, 0
t_ld_f_ptr:  db "    movsd xmm0, [rax]", 10, 0
t_lea_local: db "    lea rax, [rbp-", 0
t_lea_r10:   db "    lea r10, [rbp-", 0
t_save_r10:  db "    mov [rbp-8], r10", 10, 0
t_ret_copy:  db "    mov rsi, rax", 10, "    mov rdi, [rbp-8]", 10, "    mov ecx, ", 0
t_ret_zero:  db "    mov rdi, [rbp-8]", 10, "    xor eax, eax", 10, "    mov ecx, ", 0
t_stos:      db "    rep stosb", 10, 0
t_lea_global: db "    lea rax, [rel astra_g_", 0
t_leag_end: db "]", 10, 0
t_add_rax:   db "    add rax, ", 0
t_cmp_rax:   db "    cmp rax, ", 0
t_jb_lbl:    db "    jb .L", 0
t_oob_args:  db "    mov rcx, rax", 10, "    mov rdx, ", 0
t_call_oob:  db "    call astra_bounds_fail", 10, 0
t_imul_rax:  db "    imul rax, rax, ", 0
t_add_temp:  db "    add rax, [rbp-", 0
t_ld_rsi_t:  db "    mov rsi, [rbp-", 0
t_mov_rdi:   db "    mov rdi, rax", 10, 0
t_lea_behind: db "    lea rax, [rdi-", 0
t_mov_rsi:   db "    mov rsi, rax", 10, 0
t_mov_ecx:   db "    mov ecx, ", 0
t_rep:       db "    rep movsb", 10, 0
t_mov_rcx_rax: db "    mov rcx, rax", 10, 0
t_movq_x0_rcx: db "    movq xmm0, rcx", 10, 0
t_movq_rcx:  db "    movq rcx, xmm0", 10, 0
t_st_rax_ptr: db "    mov [rax], rcx", 10, 0
t_set_out:   db "    mov ecx, 1", 10, "    call astra_set_target", 10, 0

section .text

; int_op -- rax = a, rcx = b
; ---------------------------------------------------------------------------
; emit_jl(rcx = jump prefix such as "    jz .L", edx = label id)
; ---------------------------------------------------------------------------
emit_jl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     eax, edx
        mov     [rbp-16], rax
        call    E
        mov     rcx, [rbp-16]
        call    EI
        call    EN
        leave
        ret

; ---------------------------------------------------------------------------
; emit_shiftchk(rcx = count node) -- run-time range check of a shift count.
;   Generated rcx holds the count. A literal count needs no check (sema has
;   already rejected the ones outside 0..63). Anything else gets
;       cmp rcx, 63 / jbe ok / call astra_shift_range
;   one unsigned compare, so negative counts fail too.
; ---------------------------------------------------------------------------
emit_shiftchk:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     rax, rcx
        cmp     dword [rax+NA_KIND], N_INTLIT
        je      .none
        cmp     dword [rax+NA_KIND], N_UNOP
        jne     .need
        cmp     dword [rax+NA_OP], TT_MINUS
        jne     .need
        mov     rax, [rax+NA_A]
        cmp     dword [rax+NA_KIND], N_INTLIT
        je      .none
.need:
        call    newlabel
        mov     [rbp-8], ecx
        lea     rcx, [rel t_cmp_63]
        call    E
        lea     rcx, [rel t_jbe_lbl]
        mov     edx, [rbp-8]
        call    emit_jl
        lea     rcx, [rel t_call_sr]
        call    E
        mov     ecx, [rbp-8]
        call    emit_lab
.none:
        leave
        ret

; ---------------------------------------------------------------------------
; emit_divseq() -- guarded signed division.
;   rax = dividend, rcx = divisor (runtime values in the *generated* code)
;
;   divisor == 0        -> astra_div_zero (message on stderr, exit 101)
;   divisor == -1       -> negate instead of idiv (avoids the INT64_MIN trap)
;   otherwise           -> cqo / idiv
;
; Leaves the quotient in rax and the remainder in rdx.
; ---------------------------------------------------------------------------
emit_divseq:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        call    newlabel
        mov     [rbp-16], ecx             ; zero divisor label
        call    newlabel
        mov     [rbp-20], ecx             ; minus one label
        call    newlabel
        mov     [rbp-24], ecx             ; done label

        lea     rcx, [rel t_test_rcx]
        call    E
        lea     rcx, [rel t_jz_lbl]
        mov     edx, [rbp-16]
        call    emit_jl

        lea     rcx, [rel t_cmp_m1]
        call    E
        lea     rcx, [rel t_je_lbl]
        mov     edx, [rbp-20]
        call    emit_jl

        lea     rcx, [rel t_do_idiv]
        call    E
        lea     rcx, [rel t_jmp_lbl]
        mov     edx, [rbp-24]
        call    emit_jl

        mov     ecx, [rbp-20]
        call    emit_lab
        lea     rcx, [rel t_negdiv]
        call    E
        cmp     dword [cg_rest], 0      ; the minimum / -1; its % is 0
        jne     .fits
        lea     rcx, [rel t_jo]
        call    E
.fits:
        lea     rcx, [rel t_no_rest]
        call    E
        lea     rcx, [rel t_jmp_lbl]
        mov     edx, [rbp-24]
        call    emit_jl

        mov     ecx, [rbp-16]
        call    emit_lab
        lea     rcx, [rel t_call_dz]
        call    E

        mov     ecx, [rbp-24]
        call    emit_lab
        mov     rbx, [rbp-8]
        leave
        ret

int_op:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rax
        mov     [rbp-32], rcx
        mov     [rbp-40], edx
        cmp     edx, TT_PLUS
        jne     .n_add
        lea     rcx, [rel t_add]
        call    E
        jmp     .check
.n_add:
        cmp     edx, TT_MINUS
        jne     .n_sub
        lea     rcx, [rel t_sub]
        call    E
        jmp     .check
.n_sub:
        cmp     edx, TT_STAR
        jne     .n_mul
        lea     rcx, [rel t_imul]
        call    E
.check:
        lea     rcx, [rel t_jo]
        call    E
        jmp     .out
.n_mul:
        cmp     edx, TT_SLASH
        jne     .n_div
        call    emit_divseq
        jmp     .out
.n_div:
        cmp     edx, TT_PERCENT
        jne     .n_mod
        mov     dword [cg_rest], 1
        call    emit_divseq
        mov     dword [cg_rest], 0
        lea     rcx, [rel t_mod]
        call    E
        jmp     .out
.n_mod:
        cmp     edx, TT_AMP
        jne     .n_and
        lea     rcx, [rel t_and]
        call    E
        jmp     .out
.n_and:
        cmp     edx, TT_PIPE
        jne     .n_or
        lea     rcx, [rel t_or]
        call    E
        jmp     .out
.n_or:
        cmp     edx, TT_CARET
        jne     .n_xor
        lea     rcx, [rel t_xor]
        call    E
        jmp     .out
.n_xor:
        cmp     edx, TT_SHL
        jne     .n_shl
        lea     rcx, [rel t_shl]
        call    E
        jmp     .out
.n_shl:
        cmp     edx, TT_SHR
        jne     .n_shr
        lea     rcx, [rel t_sar]
        call    E
        jmp     .out
.n_shr:
        lea     rcx, [rel t_cmp]
        call    E
        mov     rbx, 0
.scan:
        lea     rax, [rel int_cmp_tab]
        mov     r12, [rax+rbx]
        test    r12, r12
        jz      .fallback
        mov     ecx, [rbp-40]
        cmp     r12d, ecx
        je      .emit_set
        add     rbx, 16
        jmp     .scan
.emit_set:
        lea     rax, [rel int_cmp_tab]
        mov     rcx, [rax+rbx+8]
        call    E
        jmp     .tail
.fallback:
        lea     rcx, [rel t_setl]
        call    E
.tail:
        lea     rcx, [rel t_setzx]
        call    E
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

section .rdata
align 8
int_cmp_tab:
        dq TT_LT, t_setl
        dq TT_GT, t_setg
        dq TT_LE, t_setle
        dq TT_GE, t_setge
        dq TT_EQ, t_sete
        dq TT_SEQ, t_sete
        dq TT_NE, t_setne
        dq TT_SNE, t_setne
        dq 0, 0
section .text

; float_op -- xmm0 = a, xmm1 = b
float_op:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-24], rdx
        mov     eax, [rbp-24]
        cmp     eax, TT_PLUS
        je      .add
        cmp     eax, TT_MINUS
        je      .sub
        cmp     eax, TT_STAR
        je      .mul
        cmp     eax, TT_SLASH
        je      .div
        jmp     .cmp
.add:
        lea     rcx, [rel t_addsd]
        call    E
        jmp     .out
.sub:
        lea     rcx, [rel t_subsd]
        call    E
        jmp     .out
.mul:
        lea     rcx, [rel t_mulsd]
        call    E
        jmp     .out
.div:
        lea     rcx, [rel t_divsd]
        call    E
        jmp     .out
.cmp:
        ; unordered (NaN) sets ZF, PF and CF, so only seta/setae are false on
        ; their own: < and <= compare with the operands swapped, and == / !=
        ; also look at PF
        lea     rcx, [rel t_comisd]
        mov     eax, [rbp-24]
        cmp     eax, TT_LT
        je      .swapped
        cmp     eax, TT_LE
        jne     .compare
.swapped:
        lea     rcx, [rel t_comisd_rev]
.compare:
        call    E
        mov     eax, [rbp-24]
        cmp     eax, TT_LT
        je      .c_lt
        cmp     eax, TT_GT
        je      .c_gt
        cmp     eax, TT_LE
        je      .c_le
        cmp     eax, TT_GE
        je      .c_ge
        cmp     eax, TT_EQ
        je      .c_eq
        cmp     eax, TT_SEQ
        je      .c_eq
        cmp     eax, TT_NE
        je      .c_ne
        cmp     eax, TT_SNE
        je      .c_ne
        jmp     .c_lt
.c_lt:
        lea     rcx, [rel t_seta]
        jmp     .set
.c_gt:
        lea     rcx, [rel t_seta]
        jmp     .set
.c_le:
        lea     rcx, [rel t_setae]
        jmp     .set
.c_ge:
        lea     rcx, [rel t_setae]
        jmp     .set
.c_eq:
        lea     rcx, [rel t_sete_ord]
        jmp     .set
.c_ne:
        lea     rcx, [rel t_setne_unord]
.set:
        call    E
        lea     rcx, [rel t_setzx]
        call    E
.out:
        leave
        ret

; ===========================================================================
;  statements
; ===========================================================================
section .rdata
t_st_rcx:   db "    mov [rbp-", 0
t_st_rdx:   db "    mov [rbp-", 0
t_st_r8:    db "    mov [rbp-", 0
t_st_r9:    db "    mov [rbp-", 0
t_end_rcx:  db "], rcx", 10, 0
t_end_rdx:  db "], rdx", 10, 0
t_end_r8:   db "], r8", 10, 0
t_end_r9:   db "], r9", 10, 0
t_x0:       db "    movsd [rbp-", 0
t_x1:       db "    movsd [rbp-", 0
t_x2:       db "    movsd [rbp-", 0
t_x3:       db "    movsd [rbp-", 0
t_end_x0:   db "], xmm0", 10, 0
t_end_x1:   db "], xmm1", 10, 0
t_end_x2:   db "], xmm2", 10, 0
t_end_x3:   db "], xmm3", 10, 0
t_jmp_ret:  db "    jmp .Lret", 0
section .text

; ---------------------------------------------------------------------------
; zero_var(rcx = node)
; ---------------------------------------------------------------------------
zero_var:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     [rbp-16], rbx
        mov     eax, [rcx+NA_TTYPE]
        mov     ecx, eax
        call    ty_size
        add     eax, 7
        and     eax, -8
        mov     [rbp-24], eax              ; bytes to zero
        cmp     eax, 256
        jbe     .z_unrolled
        ; a large object is cleared with one rep stosb (an unrolled store per
        ; word would make a 16 MiB array 50 MB of assembly text)
        lea     rcx, [rel t_zfill]
        call    E
        mov     rax, [rbp-8]
        mov     ecx, [rax+NA_SLOT]
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_zfill2]
        call    E
        mov     ecx, [rbp-24]
        call    EI
        call    EN
        lea     rcx, [rel t_stos]
        call    E
        jmp     .z_done
.z_unrolled:
        xor     ebx, ebx                   ; bytes done
.z_loop:
        mov     eax, [rbp-24]
        cmp     ebx, eax
        jae     .z_done
        lea     rcx, [rel t_st_z]
        call    E
        mov     rax, [rbp-8]
        mov     ecx, [rax+NA_SLOT]
        sub     ecx, ebx
        call    slot_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_st_end_z]
        call    E
        add     ebx, 8
        jmp     .z_loop
.z_done:
        mov     rbx, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; jmp_ret()
; ---------------------------------------------------------------------------
jmp_ret:
        sub     rsp, 40
        lea     rcx, [rel t_jmp_ret]
        call    E
        mov     rcx, [cg_curret]
        call    EI
        call    EN
        add     rsp, 40
        ret

cg_stmt:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 144
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], rcx
        test    rcx, rcx
        jz      .done
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_BLOCK
        je      .block
        cmp     eax, N_VARDECL
        je      .vardecl
        cmp     eax, N_EXPRSTMT
        je      .exprstmt
        cmp     eax, N_RETURN
        je      .ret
        cmp     eax, N_IF
        je      .if
        cmp     eax, N_WHILE
        je      .while
        cmp     eax, N_FOR
        je      .for
        cmp     eax, N_BREAK
        je      .break
        cmp     eax, N_CONTINUE
        je      .continue
        cmp     eax, N_DELETE
        je      .delete
        mov     ecx, eax
        call    dg_ice_node
.delete:
        mov     rcx, [rcx+NA_A]
        call    cg_expr
        lea     rcx, [rel t_hfree]
        call    E
        jmp     .done
.block:
        mov     r12, [rcx+NA_A]
        mov     [rbp-64], r12
.bloop:
        mov     r12, [rbp-64]
        test    r12, r12
        jz      .done
        mov     rcx, r12
        call    cg_stmt
        mov     r12, [rbp-32]
        mov     r12, [rbp-64]
        mov     r12, [r12+NA_NEXT]
        mov     [rbp-64], r12
        jmp     .bloop
.vardecl:
        mov     r12, rcx
        mov     rcx, [r12+NA_C]
        test    rcx, rcx
        jz      .vd_zero
        ; a struct initialiser copies the value, it does not alias the address
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg3
        cmp     eax, TY_ARRAY
        jne     .vd_expr
.agg3:
        mov     rcx, r12
        mov     rdx, [r12+NA_C]
        xor     r8d, r8d                  ; a new variable: nothing to protect
        call    emit_agg_copy
        jmp     .done
.vd_expr:
        mov     rcx, [r12+NA_C]
        call    cg_expr
        mov     r12, [rbp-32]
        mov     rax, [r12+NA_TTYPE]
        mov     [rbp-40], eax
        cmp     dword [rbp-40], TY_FLOAT
        jne     .vd_store
        mov     rax, [r12+NA_C]
        cmp     dword [rax+NA_TTYPE], TY_INT
        jne     .vd_store
        lea     rcx, [rel t_cvtsi]
        call    E
.vd_store:
        mov     rcx, r12
        call    store_to
        jmp     .done
.vd_zero:
        mov     rcx, r12
        call    zero_var
        jmp     .done
.exprstmt:
        mov     rcx, [rcx+NA_A]
        call    cg_expr
        mov     r12, [rbp-32]
        jmp     .done
.ret:
        mov     r12, [rcx+NA_A]
        test    r12, r12
        jz      .ret_void
        mov     rcx, r12
        call    cg_expr
        mov     r12, [rbp-32]
        mov     rax, [r12+NA_A]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg4
        cmp     eax, TY_ARRAY
        jne     .ret_scalar
.agg4:
        mov     rax, [r12+NA_A]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_size
        test    eax, eax
        jle     .ret_jump                 ; never rep movsb with size <= 0
        mov     [rbp-40], eax
        lea     rcx, [rel t_ret_copy]
        call    E
        mov     ecx, [rbp-40]
        call    EI
        call    EN
        lea     rcx, [rel t_rep]
        call    E
        jmp     .ret_jump
.ret_scalar:
        mov     rax, [r12+NA_A]
        test    dword [rax+NA_FLAGS], FL_TOFLOAT
        jz      .ret_jump
        lea     rcx, [rel t_cvtsi]
        call    E
        jmp     .ret_jump
.ret_void:
        lea     rcx, [rel t_epi_zero]     ; the exit code, if this is main
        call    E
.ret_jump:
        call    jmp_ret
        jmp     .done
.if:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    cg_expr
        mov     r12, [rbp-32]
        call    newlabel
        mov     [rbp-48], ecx
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-48]
        call    emit_jz_id
        mov     rcx, [r12+NA_B]
        call    cg_stmt
        mov     r12, [rbp-32]
        call    newlabel
        mov     [rbp-52], ecx
        mov     ecx, [rbp-52]
        call    emit_jmp_id
        mov     ecx, [rbp-48]
        call    emit_lab
        mov     rcx, [r12+NA_C]
        test    rcx, rcx
        jz      .if_end
        call    cg_stmt
        mov     r12, [rbp-32]
.if_end:
        mov     ecx, [rbp-52]
        call    emit_lab
        jmp     .done
.while:
        mov     r12, [rbp-32]
        call    newlabel
        mov     [rbp-48], ecx
        mov     ecx, [rbp-48]
        call    emit_lab
        mov     rcx, [r12+NA_A]
        call    cg_expr
        mov     r12, [rbp-32]
        call    newlabel
        mov     [rbp-52], ecx
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-52]
        call    emit_jz_id
        mov     rax, [cg_loop]
        lea     rdi, [rel cg_breaklab]
        mov     ecx, [rbp-52]
        mov     [rdi+rax*8], rcx
        lea     rdi, [rel cg_continuelab]
        mov     ecx, [rbp-48]
        mov     [rdi+rax*8], rcx
        inc     qword [cg_loop]
        mov     rcx, [r12+NA_B]
        call    cg_stmt
        mov     r12, [rbp-32]
        dec     qword [cg_loop]
        mov     ecx, [rbp-48]
        call    emit_jmp_id
        mov     ecx, [rbp-52]
        call    emit_lab
        jmp     .done
.for:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        test    rcx, rcx
        jz      .for_cond
        cmp     dword [rcx+NA_KIND], N_VARDECL
        jne     .for_init_expr
        call    cg_stmt
        mov     r12, [rbp-32]
        jmp     .for_cond
.for_init_expr:
        call    cg_expr
        mov     r12, [rbp-32]
.for_cond:
        call    newlabel
        mov     [rbp-48], ecx
        mov     ecx, [rbp-48]
        call    emit_lab
        call    newlabel
        mov     [rbp-52], ecx
        mov     rcx, [r12+NA_B]
        test    rcx, rcx
        jz      .for_body
        call    cg_expr
        mov     r12, [rbp-32]
        lea     rcx, [rel t_test]
        call    E
        mov     ecx, [rbp-52]
        call    emit_jz_id
.for_body:
        call    newlabel
        mov     [rbp-56], ecx
        mov     rax, [cg_loop]
        lea     rdi, [rel cg_breaklab]
        mov     ecx, [rbp-52]
        mov     [rdi+rax*8], rcx
        lea     rdi, [rel cg_continuelab]
        mov     ecx, [rbp-56]
        mov     [rdi+rax*8], rcx
        inc     qword [cg_loop]
        mov     rcx, [r12+NA_D]
        test    rcx, rcx
        jz      .for_step
        call    cg_stmt
        mov     r12, [rbp-32]
.for_step:
        mov     ecx, [rbp-56]
        call    emit_lab
        mov     rcx, [r12+NA_C]
        test    rcx, rcx
        jz      .for_back
        call    cg_expr
        mov     r12, [rbp-32]
.for_back:
        dec     qword [cg_loop]
        mov     ecx, [rbp-48]
        call    emit_jmp_id
        mov     ecx, [rbp-52]
        call    emit_lab
        jmp     .done
.break:
        mov     rax, [cg_loop]
        test    rax, rax
        jz      .done
        dec     rax
        lea     rdi, [rel cg_breaklab]
        mov     ecx, [rdi+rax*8]
        call    emit_jmp_id
        jmp     .done
.continue:
        mov     rax, [cg_loop]
        test    rax, rax
        jz      .done
        dec     rax
        lea     rdi, [rel cg_continuelab]
        mov     ecx, [rdi+rax*8]
        call    emit_jmp_id
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

section .data
sm_curfn_slot: dq -1
section .text

; ===========================================================================
;  function emission
; ===========================================================================
section .rdata
t_pst_rcx:  db "    mov [rbp-", 0
t_ld_in:    db "    mov rax, [rbp+", 0
t_pend_rcx: db "], rcx", 10, 0
t_pend_rdx: db "], rdx", 10, 0
t_pend_r8:  db "], r8", 10, 0
t_pend_r9:  db "], r9", 10, 0
t_pend_x0:  db "], xmm0", 10, 0
t_pend_x1:  db "], xmm1", 10, 0
t_pend_x2:  db "], xmm2", 10, 0
t_pend_x3:  db "], xmm3", 10, 0
section .text

; ---------------------------------------------------------------------------
; emit_fn(rcx = function node)
; ---------------------------------------------------------------------------
emit_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 176
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], rcx
        test    dword [rcx+NA_FLAGS], FL_EXTERN
        jz      .defined
        lea     rcx, [rel t_extern_fn]
        call    E
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_A]
        mov     edx, [rax+NA_LEN]
        call    mod_runtime
        call    b2_puts
        call    EN
        mov     rbx, [rbp-8]
        leave
        ret
.defined:
        ; fresh return label
        mov     rax, [cg_label]
        inc     qword [cg_label]
        mov     [cg_curret], rax
        ; label
        lea     rcx, [rel t_fn]
        call    E
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_A]
        mov     edx, [rax+NA_LEN]
        call    b2_puts
        lea     rcx, [rel colon2]
        call    E
        call    EN

        ; prologue
        mov     rax, [rbp-32]
        mov     eax, [rax+NA_FRAME]
        mov     [cg_framel], rax
        mov     qword [cg_maxtemp], 0
        mov     qword [cg_maxout], 32
        lea     rcx, [rel t_prol1]
        call    E
        mov     rcx, [cg_curret]
        call    EI
        lea     rcx, [rel t_prol2]
        call    E
        mov     rcx, [cg_curret]
        call    EI
        lea     rcx, [rel t_prol3]
        call    E

        ; a struct result goes where the caller's r10 points
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_D]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg5
        cmp     eax, TY_ARRAY
        jne     .no_dest
.agg5:
        lea     rcx, [rel t_save_r10]
        call    E
.no_dest:

        ; parameters -> slots
        mov     dword [rbp-64], 0         ; which
        xor     r12d, r12d
        xor     r13d, r13d
        mov     rbx, [rbp-32]
        mov     rbx, [rbx+NA_B]
.param:
        test    rbx, rbx
        jz      .pdone
        mov     rax, rbx
        mov     ecx, [rax+NA_SLOT]
        call    slot_off
        mov     [rbp-56], eax
        mov     eax, [rbx+NA_TTYPE]
        cmp     eax, TY_FLOAT
        je      .pf
        cmp     r12d, 4
        jae     .pstack
        lea     rcx, [rel t_pst_rcx]
        call    E
        mov     ecx, [rbp-56]
        call    EI
        cmp     r12d, 0
        jne     .pi1
        lea     rcx, [rel t_pend_rcx]
        jmp     .piemit
.pi1:
        cmp     r12d, 1
        jne     .pi2
        lea     rcx, [rel t_pend_rdx]
        jmp     .piemit
.pi2:
        cmp     r12d, 2
        jne     .pi3
        lea     rcx, [rel t_pend_r8]
        jmp     .piemit
.pi3:
        lea     rcx, [rel t_pend_r9]
.piemit:
        call    E
        inc     r12d
        jmp     .pnext
.pstack:
        lea     rcx, [rel t_ld_in]
        call    E
        mov     ecx, [rbp-64]
        lea     ecx, [rcx*8+16]
        call    EI
        lea     rcx, [rel t_ld_end]
        call    E
        lea     rcx, [rel t_st_i]
        call    E
        mov     ecx, [rbp-56]
        call    EI
        lea     rcx, [rel t_st_end]
        call    E
        jmp     .pnext
.pf:
        cmp     r13d, 4
        jae     .pstack
        lea     rcx, [rel t_x0]             ; "movsd [rbp-" (mov cannot take xmm)
        call    E
        mov     ecx, [rbp-56]
        call    EI
        cmp     r13d, 0
        jne     .pf1
        lea     rcx, [rel t_pend_x0]
        jmp     .pfemit
.pf1:
        cmp     r13d, 1
        jne     .pf2
        lea     rcx, [rel t_pend_x1]
        jmp     .pfemit
.pf2:
        cmp     r13d, 2
        jne     .pf3
        lea     rcx, [rel t_pend_x2]
        jmp     .pfemit
.pf3:
        lea     rcx, [rel t_pend_x3]
.pfemit:
        call    E
        inc     r13d
.pnext:
        inc     dword [rbp-64]
        mov     rbx, [rbx+NA_NEXT]
        jmp     .param
.pdone:
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .body_done
        call    cg_stmt
.body_done:
        ; falling off the end returns zero, in xmm0 for a Float function and
        ; in the caller's destination for a struct
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_D]
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg6
        cmp     eax, TY_ARRAY
        jne     .scalar_zero
.agg6:
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_D]
        call    ty_size
        test    eax, eax
        jle     .scalar_zero
        mov     [rbp-56], eax
        lea     rcx, [rel t_ret_zero]
        call    E
        mov     ecx, [rbp-56]
        call    EI
        call    EN
        lea     rcx, [rel t_stos]
        call    E
.scalar_zero:
        mov     rax, [rbp-32]
        lea     rcx, [rel t_epi_zero]
        cmp     dword [rax+NA_D], TY_FLOAT
        jne     .zero_result
        lea     rcx, [rel t_epi_zero_f]
.zero_result:
        call    E
        ; .Lret<id>:
        lea     rcx, [rel t_retlab]
        call    E
        mov     rcx, [cg_curret]
        call    EI
        lea     rcx, [rel colonstr]
        call    E
        call    EN
        lea     rcx, [rel t_epi]
        call    E
        ; astra_frame_<id> equ align16(locals + 8*temporaries + outgoing arguments)
        lea     rcx, [rel t_frame_a]
        call    E
        mov     rcx, [cg_curret]
        call    EI
        lea     rcx, [rel t_frame_b]
        call    E
        mov     rcx, [cg_maxtemp]
        lea     rcx, [rcx*8+15]
        add     rcx, [cg_maxout]
        add     rcx, [cg_framel]
        and     rcx, -16
        call    EI
        call    EN
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ===========================================================================
;  final assembly (sb buffer)
; ===========================================================================
; FS(rcx = NUL)
F_STR:
        sub     rsp, 40
        push    rcx
        call    sb_cstr
        pop     rcx
        add     rsp, 40
        ret

F_INT:
        sub     rsp, 40
        push    rcx
        call    sb_i64
        pop     rcx
        add     rsp, 40
        ret

F_NL:
        sub     rsp, 40
        mov     ecx, 10
        call    sb_putc
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; emit_strings()
; ---------------------------------------------------------------------------
emit_strings:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        xor     r12, r12
.sloop:
        cmp     r12, [cg_nstr]
        jae     .done
        mov     rax, r12
        shl     rax, 5
        lea     rdi, [rel strtab]
        add     rdi, rax
        mov     [rbp-24], rdi
        lea     rcx, [rel sname]
        call    F_STR
        mov     rcx, r12
        call    F_INT
        lea     rcx, [rel colonstr]
        call    F_STR
        call    F_NL
        lea     rcx, [rel t_dq]
        call    F_STR
        mov     rdi, [rbp-24]
        mov     rcx, [rdi+8]
        call    F_INT
        call    F_NL
        lea     rcx, [rel t_db]
        call    F_STR
        mov     rdi, [rbp-24]
        mov     rbx, [rdi+8]
        test    rbx, rbx
        jnz     .bytes
        xor     ecx, ecx
        call    F_INT
        jmp     .bend
.bytes:
        xor     r13, r13
.bloop:
        cmp     r13, rbx
        jae     .bend
        mov     rdi, [rbp-24]
        mov     rax, [rdi]
        movzx   ecx, byte [rax+r13]
        call    F_INT
        inc     r13
        cmp     r13, rbx
        jae     .bend
        lea     rcx, [rel t_comma]
        call    F_STR
        jmp     .bloop
.bend:
        call    F_NL
        inc     r12
        jmp     .sloop
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; emit_globals(rcx = first decl)
; ---------------------------------------------------------------------------
emit_globals:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     r12, rcx
.gloop:
        test    r12, r12
        jz      .done
        cmp     dword [r12+NA_KIND], N_VARDECL
        jne     .gnext
        mov     eax, [r12+NA_FLAGS]
        test    eax, FL_GLOBAL
        jz      .gnext
        ; an aggregate global without values is zeroed: it goes to .bss
        mov     rax, [r12+NA_C]
        test    rax, rax
        jz      .gplain
        cmp     dword [rax+NA_KIND], N_ARRAY
        je      .glabel
.gplain:
        mov     ecx, [r12+NA_TTYPE]
        call    ty_size
        cmp     eax, 8
        jle     .glabel
        lea     rcx, [rel t_bss]
        call    F_STR
.glabel:
        ; label
        lea     rcx, [rel gname_prefix]
        call    F_STR
        mov     rax, [r12+NA_A]
        mov     edx, [rax+TK_LEN]
        mov     rsi, [rax+TK_PTR]
        mov     [rbp-24], rsi
        mov     [rbp-32], rdx
        mov     rcx, [rbp-24]
        mov     rdx, [rbp-32]
        call    sb_puts
        lea     rcx, [rel colonstr]
        call    F_STR
        call    F_NL
        ; value -- a scalar keeps its dq so an initialiser survives; an
        ; aggregate reserves its real byte size, otherwise field 2+ of a
        ; multi-word struct would overwrite the next .data object.
        mov     rcx, [r12+NA_C]
        test    rcx, rcx
        jz      .gsize
        cmp     dword [rcx+NA_KIND], N_ARRAY
        jne     .gsize
        call    emit_values
        jmp     .gnext
.gsize:
        mov     eax, [r12+NA_TTYPE]
        mov     ecx, eax
        call    ty_size
        cmp     eax, 8
        jg      .gsized
        mov     rcx, [r12+NA_C]
        call    emit_literal
        jmp     .gnext
.gsized:
        mov     [rbp-40], eax
        lea     rcx, [rel t_resb]
        call    F_STR
        mov     ecx, [rbp-40]
        call    F_INT
        lea     rcx, [rel t_resb_tail]
        call    F_STR
        call    F_NL
.gnext:
        mov     r12, [r12+NA_NEXT]
        jmp     .gloop
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; emit_values(rcx = N_ARRAY of literals) -- one after the other
emit_values:
        push    rbx
        sub     rsp, 32
        mov     rbx, [rcx+NA_B]
.value:
        test    rbx, rbx
        jz      .done
        mov     rcx, rbx
        cmp     dword [rbx+NA_KIND], N_ARRAY
        jne     .single
        call    emit_values
        jmp     .next
.single:
        call    emit_literal
.next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .value
.done:
        add     rsp, 32
        pop     rbx
        ret

; emit_literal(rcx = literal, or 0 for zero) -- its eight bytes
emit_literal:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        lea     rcx, [rel t_dq]
        call    F_STR
        mov     rcx, [rbp-8]
        test    rcx, rcx
        jz      .gzero
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .glit
        cmp     eax, N_BOOLLIT
        je      .glit
        cmp     eax, N_CHARLIT
        je      .glit
        cmp     eax, N_FLOATLIT
        je      .glit
        cmp     eax, N_STRLIT
        je      .gstr
        cmp     eax, N_NULL
        je      .gzero
        mov     ecx, eax
        call    dg_ice_node
.gstr:
        mov     edx, [rcx+NA_LEN]
        mov     rcx, [rcx+NA_A]
        call    str_register
        mov     [rbp-40], eax
        lea     rcx, [rel sname]
        call    F_STR
        mov     ecx, [rbp-40]
        call    F_INT
        jmp     .gend
.glit:
        mov     rcx, [rcx+NA_A]
        call    F_INT
        jmp     .gend
.gzero:
        xor     ecx, ecx
        call    F_INT
.gend:
        call    F_NL
        leave
        ret

; ---------------------------------------------------------------------------
; codegen_run(rcx = program) -> eax = 0
; ---------------------------------------------------------------------------
codegen_run:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     qword [cg_errs], 0
        mov     qword [cg_nstr], 0
        mov     qword [cg_label], 0
        mov     qword [cg_temp], 0
        mov     qword [cg_loop], 0
        mov     qword [cg_pin_node], 0
        mov     [rbp-24], rcx
        call    b2_reset
        ; ---- functions
        mov     rcx, [rbp-24]
        mov     r12, [rcx+NA_A]
        mov     r12, [rcx+NA_A]
.floop:
        test    r12, r12
        jz      .fdone
        cmp     dword [r12+NA_KIND], N_FN
        jne     .fnext
        mov     rcx, r12
        call    emit_fn
.fnext:
        mov     r12, [r12+NA_NEXT]
        jmp     .floop
.fdone:
        ; ---- assemble the final module
        call    sb_reset
        lea     rcx, [rel hdr1]
        call    F_STR
        lea     rcx, [rel hdr2]
        call    F_STR
        lea     rcx, [rel hdr_data]
        call    F_STR
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    emit_globals                ; may register string literals
        lea     rcx, [rel hdr_rdata]
        call    F_STR
        lea     rcx, [rel s_c_empty]
        call    F_STR
        lea     rcx, [rel s_c_one]
        call    F_STR
        lea     rcx, [rel s_c_half]
        call    F_STR
        call    emit_strings
        lea     rcx, [rel hdr_text]
        call    F_STR
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    sb_puts
        lea     rcx, [rel t_mainw1]
        call    F_STR
        lea     rcx, [rel t_mainw2]
        call    F_STR
        xor     eax, eax
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

section .rdata

section .rdata

section .text
section .rdata
colon2: db ":", 0

section .text
diag_write1:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], cl
        lea     rcx, [rbp-8]
        mov     rdx, 1
        call    diag_write
        leave
        ret


section .rdata

section .rdata
