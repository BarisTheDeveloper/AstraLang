; ============================================================================
;  tests/irlower/lower_test.asm -- driver of the AST-to-IR lowering tests
;
;  lower_test.exe <file.ast> runs the real lexer, parser and sema, lowers the
;  result and prints the IR. Exit 0 = lowered or cleanly rejected, 2 = the
;  front end refused the source, 3 = a contract of the lowering was broken.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"
%include "irlower.inc"

extern ExitProcess, GetStdHandle, WriteFile
extern irl_lower, irl_error_name, irl_err_line, irl_err_col, ir_verify
extern ir_funcs, ir_consts, ir_locals, ir_blocks, ir_insts, ir_opnds, ir_nfuncs
extern sys_argc, sys_argv

global lower_test_entry

section .rdata
s_usage:    db "usage: lower_test <file.ast>", 10, 0
s_front:    db "frontend-error", 10, 0
s_modified: db "BROKEN ast-modified", 10, 0
s_accepted: db "BROKEN rejected-module-verifies", 10, 0
s_invalid:  db "BROKEN lowered-module-invalid", 10, 0
s_error:    db "error ", 0
s_at:       db " at ", 0
s_func:     db "func ", 0
s_params:   db " params=", 0
s_ret:      db " ret=", 0
s_locals:   db " locals=", 0
s_block:    db "block ", 0
s_ind:      db "  %", 0
s_eq:       db " = ", 0
s_sp:       db " ", 0
s_comma:    db ", ", 0
s_colon:    db ":", 0
s_local:    db "local", 0
s_value:    db "%", 0
s_int:      db "Int", 0
s_bool:     db "Bool", 0
s_void:     db "Void", 0
s_other:    db "?", 0
s_verify:   db "verify ok", 10, 0
o_ret:      db "ret", 0
o_add:      db "add", 0
o_sub:      db "sub", 0
o_mul:      db "mul", 0
o_cmpeq:    db "cmpeq", 0
o_cmplt:    db "cmplt", 0
o_load:     db "load", 0
o_store:    db "store", 0

section .data
align 8
opnames:    dq s_other, o_ret, s_other, s_other, o_add, o_sub, o_mul
            dq o_cmpeq, o_cmplt, o_load, o_store, s_other

section .bss
src_ptr:    resq 1
src_len:    resq 1
hash0:      resq 1
used0:      resq 1
written:    resd 1
outlen:     resd 1
outbuf:     resb 65536

section .text

%macro ENTER_FN 1
        push    rbp
        mov     rbp, rsp
        sub     rsp, %1
%endmacro

; putc(cl)
putc:
        mov     eax, [outlen]
        cmp     eax, 65536
        jae     .full
        lea     rdx, [outbuf]
        mov     [rdx+rax], cl
        inc     dword [outlen]
.full:
        ret

; puts(rcx = cstr)
puts:
        ENTER_FN 48
        mov     [rbp-8], rcx
.next:
        mov     rax, [rbp-8]
        mov     cl, [rax]
        test    cl, cl
        jz      .done
        call    putc
        inc     qword [rbp-8]
        jmp     .next
.done:
        leave
        ret

; putu(rcx = unsigned value)
putu:
        ENTER_FN 64
        mov     rax, rcx
        lea     r8, [rbp-1]
        mov     byte [r8], 0
        mov     r9d, 10
.digit:
        xor     edx, edx
        div     r9
        add     dl, '0'
        dec     r8
        mov     [r8], dl
        test    rax, rax
        jnz     .digit
        mov     rcx, r8
        call    puts
        leave
        ret

flush:
        ENTER_FN 48
        mov     ecx, -11                        ; STD_OUTPUT_HANDLE
        call    GetStdHandle
        mov     rcx, rax
        lea     rdx, [outbuf]
        mov     r8d, [outlen]
        lea     r9, [written]
        mov     qword [rsp+32], 0
        call    WriteFile
        mov     dword [outlen], 0
        leave
        ret

; finish(ecx = exit code)
finish:
        ENTER_FN 48
        mov     [rbp-8], ecx
        call    flush
        mov     ecx, [rbp-8]
        call    ExitProcess

; type_name_of(ecx = type id)
put_type:
        lea     rax, [s_int]
        cmp     ecx, TY_INT
        je      .go
        lea     rax, [s_bool]
        cmp     ecx, TY_BOOL
        je      .go
        lea     rax, [s_void]
        cmp     ecx, TY_VOID
        je      .go
        lea     rax, [s_other]
.go:
        mov     rcx, rax
        jmp     puts

; arena_hash() -> rax = FNV-1a over the used part of the arena (the AST)
arena_hash:
        mov     r8, [arena_base]
        mov     r9, [arena_used]
        mov     rax, 0xcbf29ce484222325
        mov     r10, 0x100000001b3
        xor     ecx, ecx
.byte:
        cmp     rcx, r9
        jae     .done
        movzx   edx, byte [r8+rcx]
        xor     rax, rdx
        imul    rax, r10
        inc     rcx
        jmp     .byte
.done:
        ret

; put_operand(ecx = module operand number)
put_operand:
        ENTER_FN 64
        lea     rax, [ir_opnds]
        mov     edx, [rax+rcx*8+IRO_INDEX]
        mov     eax, [rax+rcx*8+IRO_KIND]
        mov     [rbp-8], edx
        cmp     eax, IRK_CONST
        je      .const
        cmp     eax, IRK_LOCAL
        je      .local
        cmp     eax, IRK_VALUE
        jne     .other
        lea     rcx, [s_value]
        call    puts
        jmp     .number
.local:
        lea     rcx, [s_local]
        call    puts
.number:
        mov     ecx, [rbp-8]
        call    putu
        leave
        ret
.const:
        mov     eax, [rbp-8]
        shl     rax, 4
        lea     rdx, [ir_consts]
        add     rdx, rax
        mov     [rbp-16], rdx
        mov     ecx, [rdx+IRC_TYPE]
        call    put_type
        mov     cl, ':'
        call    putc
        mov     rdx, [rbp-16]
        mov     rcx, [rdx+IRC_VALUE]
        call    putu
        leave
        ret
.other:
        lea     rcx, [s_other]
        call    puts
        leave
        ret

; dump() -- every function, block and instruction of the module
dump:
        ENTER_FN 112
%define D_F     dword [rbp-8]
%define D_FREC  qword [rbp-16]
%define D_B     dword [rbp-24]
%define D_BREC  qword [rbp-32]
%define D_I     dword [rbp-40]
%define D_IREC  qword [rbp-48]
%define D_O     dword [rbp-56]
%define D_L     dword [rbp-64]
        mov     D_F, 0
.func:
        mov     eax, D_F
        cmp     eax, [ir_nfuncs]
        jae     .done
        imul    rax, rax, IRF_SIZE
        lea     rdx, [ir_funcs]
        add     rdx, rax
        mov     D_FREC, rdx
        lea     rcx, [s_func]
        call    puts
        ; the name is borrowed from the source and not terminated
        mov     D_L, 0
.name:
        mov     rdx, D_FREC
        mov     eax, D_L
        cmp     eax, [rdx+IRF_NLEN]
        jae     .named
        mov     rdx, [rdx+IRF_NAME]
        mov     cl, [rdx+rax]
        call    putc
        inc     D_L
        jmp     .name
.named:
        lea     rcx, [s_params]
        call    puts
        mov     rdx, D_FREC
        mov     ecx, [rdx+IRF_NPARAM]
        call    putu
        lea     rcx, [s_ret]
        call    puts
        mov     rdx, D_FREC
        mov     ecx, [rdx+IRF_RET]
        call    put_type
        lea     rcx, [s_locals]
        call    puts
        mov     D_L, 0
.local:
        mov     rdx, D_FREC
        mov     eax, D_L
        cmp     eax, [rdx+IRF_NLOCAL]
        jae     .blocks
        test    eax, eax
        jz      .first
        mov     cl, ','
        call    putc
.first:
        mov     rdx, D_FREC
        mov     eax, [rdx+IRF_LOCAL0]
        add     eax, D_L
        lea     rdx, [ir_locals]
        mov     ecx, [rdx+rax*IRL_SIZE+IRL_TYPE]
        call    put_type
        inc     D_L
        jmp     .local
.blocks:
        mov     cl, 10
        call    putc
        mov     D_B, 0
.block:
        mov     rdx, D_FREC
        mov     eax, D_B
        cmp     eax, [rdx+IRF_NBLOCK]
        jae     .func_next
        add     eax, [rdx+IRF_BLOCK0]
        shl     rax, 4
        lea     rdx, [ir_blocks]
        add     rdx, rax
        mov     D_BREC, rdx
        lea     rcx, [s_block]
        call    puts
        mov     ecx, D_B
        call    putu
        mov     cl, 10
        call    putc
        mov     D_I, 0
.inst:
        mov     rdx, D_BREC
        mov     eax, D_I
        cmp     eax, [rdx+IRB_NINST]
        jae     .block_next
        add     eax, [rdx+IRB_INST0]
        mov     D_L, eax                        ; module index
        shl     rax, 5
        lea     rdx, [ir_insts]
        add     rdx, rax
        mov     D_IREC, rdx
        lea     rcx, [s_ind]
        call    puts
        mov     ecx, D_L
        call    putu
        lea     rcx, [s_eq]
        call    puts
        mov     rdx, D_IREC
        mov     eax, [rdx+IRI_OP]
        lea     rdx, [opnames]
        mov     rcx, [rdx+rax*8]
        call    puts
        mov     cl, ':'
        call    putc
        mov     rdx, D_IREC
        mov     ecx, [rdx+IRI_TYPE]
        call    put_type
        mov     D_O, 0
.opnd:
        mov     rdx, D_IREC
        mov     eax, D_O
        cmp     eax, [rdx+IRI_NOPND]
        jae     .inst_end
        test    eax, eax
        lea     rcx, [s_sp]
        jz      .sep
        lea     rcx, [s_comma]
.sep:
        call    puts
        mov     rdx, D_IREC
        mov     ecx, [rdx+IRI_OPND0]
        add     ecx, D_O
        call    put_operand
        inc     D_O
        jmp     .opnd
.inst_end:
        ; source position of the node the instruction came from
        lea     rcx, [s_at]
        call    puts
        mov     rdx, D_IREC
        mov     ecx, [rdx+IRI_LINE]
        call    putu
        mov     cl, ':'
        call    putc
        mov     rdx, D_IREC
        mov     ecx, [rdx+IRI_COL]
        call    putu
        mov     cl, 10
        call    putc
        inc     D_I
        jmp     .inst
.block_next:
        inc     D_B
        jmp     .block
.func_next:
        inc     D_F
        jmp     .func
.done:
        leave
        ret

lower_test_entry:
        cld
        and     rsp, -16
        sub     rsp, 64
        call    ty_init
        mov     rcx, 128*1024*1024
        call    arena_init
        call    sb_init
        call    b2_init
        call    sys_args
        cmp     qword [sys_argc], 2
        jne     .usage
        mov     rax, [sys_argv]
        mov     rcx, [rax+8]
        mov     [dg_filename], rcx
        call    sys_read_file
        test    rax, rax
        jz      .usage
        mov     [src_ptr], rax
        mov     [src_len], rdx
        call    diag_reset
        mov     rcx, [src_ptr]
        mov     rdx, [src_len]
        call    lex_all
        cmp     qword [lx_errs], 0
        jne     .front
        mov     rax, [lx_toks]
        mov     [ps_tok], rax
        mov     rax, [lx_ntok]
        mov     [ps_ntok], rax
        call    parse_program
        cmp     qword [dg_count], 0
        jne     .front
        mov     rcx, [ps_prog]
        call    sema_run
        cmp     qword [dg_count], 0
        jne     .front

        mov     rax, [arena_used]
        mov     [used0], rax
        call    arena_hash
        mov     [hash0], rax
        mov     rcx, [ps_prog]
        call    irl_lower
        mov     [rsp+48], eax
        call    arena_hash
        cmp     rax, [hash0]
        jne     .modified
        mov     rax, [arena_used]
        cmp     rax, [used0]
        jne     .modified

        cmp     dword [rsp+48], LOW_OK
        jne     .rejected
        call    ir_verify
        test    eax, eax
        jnz     .invalid
        call    dump
        lea     rcx, [s_verify]
        call    puts
        xor     ecx, ecx
        call    finish
.rejected:
        call    ir_verify
        test    eax, eax
        jz      .accepted
        cmp     dword [ir_nfuncs], 0
        jne     .accepted
        lea     rcx, [s_error]
        call    puts
        mov     ecx, [rsp+48]
        call    irl_error_name
        mov     rcx, rax
        call    puts
        lea     rcx, [s_at]
        call    puts
        mov     ecx, [irl_err_line]
        call    putu
        mov     cl, ':'
        call    putc
        mov     ecx, [irl_err_col]
        call    putu
        mov     cl, 10
        call    putc
        xor     ecx, ecx
        call    finish
.usage:
        lea     rcx, [s_usage]
        call    puts
        mov     ecx, 3
        call    finish
.front:
        lea     rcx, [s_front]
        call    puts
        mov     ecx, 2
        call    finish
.modified:
        lea     rcx, [s_modified]
        call    puts
        mov     ecx, 3
        call    finish
.invalid:
        lea     rcx, [s_invalid]
        call    puts
        mov     ecx, 3
        call    finish
.accepted:
        lea     rcx, [s_accepted]
        call    puts
        mov     ecx, 3
        call    finish
