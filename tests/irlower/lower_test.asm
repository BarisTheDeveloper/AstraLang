; ============================================================================
;  tests/irlower/lower_test.asm -- driver of the AST-to-IR lowering tests
;
;  lower_test.exe <file.ast>... runs the real lexer, parser and sema, lowers the
;  result and prints the IR. Exit 0 = lowered or cleanly rejected, 2 = the
;  front end refused the source, 3 = a contract of the lowering was broken.
; ============================================================================

default rel
bits 64
%include "astra.inc"
%include "ir.inc"
%include "irlower.inc"

extern ExitProcess, GetStdHandle, WriteFile
extern irl_prog
extern irl_lower, irl_error_name, irl_err_line, irl_err_col, ir_verify
extern ir_funcs, ir_consts, ir_locals, ir_blocks, ir_insts, ir_opnds, ir_nfuncs
extern sys_argc, sys_argv, sys_argv_len
extern ir_globals, ir_nglobals
extern ir_cap_consts, ir_cap_blocks, ir_cap_fnlocals
extern iropt_module
extern ir_nconsts, ir_nlocals, ir_nblocks, ir_ninsts, ir_nopnds, ir_status
extern QueryPerformanceCounter, QueryPerformanceFrequency

global lower_test_entry

section .rdata
s_usage:    db "usage: lower_test [--as-if | --bench] <file.ast>...", 10, 0
s_unstable: db "BROKEN two-lowerings-differ", 10, 0
s_blocks:   db " blocks=", 0
s_insts:    db " insts=", 0
s_ns:       db " ns=", 0
s_bl:       db "b", 0
o_br:       db "br", 0
o_cbr:      db "cbr", 0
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
o_call:     db "call", 0
s_fn:       db "fn", 0
s_gref:     db "global", 0
s_float:    db "Float", 0
s_char:     db "Char", 0
s_string:   db "String", 0
s_ptr:      db "Ptr[", 0
s_struct:   db "Struct", 0
s_global:   db "global ", 0
s_const:    db " const", 0
s_pub:      db "pub ", 0
s_priv:     db "priv ", 0
s_prot:     db "prot ", 0
s_k_fn:     db "process ", 0
s_k_struct: db "struct ", 0
o_div_: db "div", 0
o_mod_: db "mod", 0
o_and_: db "and", 0
o_or_: db "or", 0
o_xor_: db "xor", 0
o_shl_: db "shl", 0
o_shr_: db "shr", 0
o_cmple_: db "cmple", 0
o_neg_: db "neg", 0
o_itof_: db "itof", 0
o_addr_: db "addr", 0
o_field_: db "field", 0
o_index_: db "index", 0
o_nonnull_: db "nonnull", 0
o_ldind_: db "ldind", 0
o_stind_: db "stind", 0
o_copy_: db "copy", 0
o_zero_: db "zero", 0
o_new_: db "new", 0
o_delete_: db "delete", 0
o_print_: db "print", 0

section .data
align 8
opnames:    dq s_other, o_ret, o_br, o_cbr, o_add, o_sub, o_mul
            dq o_cmpeq, o_cmplt, o_load, o_store, o_call
            dq o_div_, o_mod_, o_and_, o_or_, o_xor_, o_shl_, o_shr_, o_cmple_
            dq o_neg_, o_itof_, o_addr_, o_field_, o_index_, o_nonnull_, o_ldind_
            dq o_stind_, o_copy_, o_zero_, o_new_, o_delete_, o_print_

section .bss
g_optmode:   resb 1
progs:      resq 4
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

; put_type(ecx = type id)
put_type:
        ENTER_FN 48
        mov     [rbp-8], ecx
        lea     rax, [s_int]
        cmp     ecx, TY_INT
        je      .name
        lea     rax, [s_bool]
        cmp     ecx, TY_BOOL
        je      .name
        lea     rax, [s_void]
        cmp     ecx, TY_VOID
        je      .name
        lea     rax, [s_float]
        cmp     ecx, TY_FLOAT
        je      .name
        lea     rax, [s_char]
        cmp     ecx, TY_CHAR
        je      .name
        lea     rax, [s_string]
        cmp     ecx, TY_STRING
        je      .name
        call    ty_kind
        cmp     eax, TY_PTR
        je      .pointer
        cmp     eax, TY_ARRAY
        je      .array
        cmp     eax, TY_STRUCT
        je      .struct
        lea     rax, [s_other]
.name:
        mov     rcx, rax
        call    puts
        leave
        ret
.pointer:
        lea     rcx, [s_ptr]
        call    puts
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        call    put_type
        mov     cl, ']'
        call    putc
        leave
        ret
.array:
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        call    put_type
        mov     cl, '['
        call    putc
        mov     ecx, [rbp-8]
        call    ty_len
        mov     rcx, rax
        call    putu
        mov     cl, ']'
        call    putc
        leave
        ret
.struct:
        lea     rcx, [s_struct]
        call    puts
        mov     ecx, [rbp-8]
        call    ty_size
        mov     ecx, eax
        call    putu
        leave
        ret

; put_const(ecx = constant index)
put_const:
        ENTER_FN 64
        mov     eax, ecx
        shl     rax, 4
        lea     rdx, [ir_consts]
        add     rdx, rax
        mov     [rbp-8], rdx
        mov     ecx, [rdx+IRC_TYPE]
        call    put_type
        mov     cl, ':'
        call    putc
        mov     rdx, [rbp-8]
        cmp     dword [rdx+IRC_TYPE], TY_STRING
        je      .string
        mov     rcx, [rdx+IRC_VALUE]
        call    putu
        leave
        ret
.string:                                ; "bytes", control bytes as \n
        mov     cl, '"'
        call    putc
        mov     qword [rbp-16], 0
.byte:
        mov     rdx, [rbp-8]
        mov     eax, [rdx+IRC_SLEN]
        dec     eax
        cmp     [rbp-16], rax
        jae     .closed
        mov     rax, [rdx+IRC_VALUE]
        add     rax, [rbp-16]
        mov     cl, [rax]
        cmp     cl, 32
        jae     .plain
        mov     cl, 92
        call    putc
        mov     cl, 'n'
.plain:
        call    putc
        inc     qword [rbp-16]
        jmp     .byte
.closed:
        mov     cl, '"'
        call    putc
        leave
        ret

; dump_visibility() -- one line per top-level declaration with a visibility
; modifier, read from the AST after sema (the IR does not carry visibility)
dump_visibility:
        ENTER_FN 64
        mov     rax, [irl_prog]
        mov     rax, [rax+NA_A]
.decl:
        mov     [rbp-8], rax
        test    rax, rax
        jz      .done
        mov     edx, [rax+NA_FLAGS]
        lea     rcx, [s_pub]
        test    edx, FL_PUB
        jnz     .marked
        lea     rcx, [s_priv]
        test    edx, FL_PRIV
        jnz     .marked
        lea     rcx, [s_prot]
        test    edx, FL_PROT
        jz      .next
.marked:
        call    puts
        mov     rax, [rbp-8]
        mov     rdx, [rax+NA_B]         ; name; a function keeps it in NA_A
        lea     rcx, [s_k_struct]
        cmp     dword [rax+NA_KIND], N_STRUCT
        je      .kind
        lea     rcx, [s_global]
        cmp     dword [rax+NA_KIND], N_FN
        jne     .kind
        mov     rdx, [rax+NA_A]
        lea     rcx, [s_k_fn]
.kind:
        mov     [rbp-16], rdx
        mov     edx, [rax+NA_LEN]
        add     rdx, [rbp-16]
        mov     [rbp-24], rdx
        call    puts
.char:
        mov     rax, [rbp-16]
        cmp     rax, [rbp-24]
        jae     .end
        mov     cl, [rax]
        inc     qword [rbp-16]
        call    putc
        jmp     .char
.end:
        mov     cl, 10
        call    putc
.next:
        mov     rax, [rbp-8]
        mov     rax, [rax+NA_NEXT]
        jmp     .decl
.done:
        leave
        ret

; dump_globals() -- one line per global
dump_globals:
        ENTER_FN 64
        mov     dword [rbp-8], 0
.next:
        mov     eax, [rbp-8]
        cmp     eax, [ir_nglobals]
        jae     .done
        shl     rax, IRG_SHIFT
        lea     rdx, [ir_globals]
        add     rdx, rax
        mov     [rbp-16], rdx
        lea     rcx, [s_global]
        call    puts
        mov     ecx, [rbp-8]
        call    putu
        mov     cl, ' '
        call    putc
        mov     rdx, [rbp-16]
        mov     ecx, [rdx+IRG_TYPE]
        call    put_type
        mov     rdx, [rbp-16]
        test    dword [rdx+IRG_FLAGS], IR_GF_CONST
        jz      .init
        lea     rcx, [s_const]
        call    puts
.init:
        mov     rdx, [rbp-16]
        cmp     dword [rdx+IRG_INIT], -1
        je      .end
        lea     rcx, [s_eq]
        call    puts
        mov     rdx, [rbp-16]
        mov     ecx, [rdx+IRG_INIT]
        call    put_const
.end:
        mov     cl, 10
        call    putc
        inc     dword [rbp-8]
        jmp     .next
.done:
        leave
        ret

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
        cmp     eax, IRK_BLOCK
        je      .blockref
        cmp     eax, IRK_FUNC
        je      .funcref
        cmp     eax, IRK_GLOBAL
        je      .global
        cmp     eax, IRK_LOCAL
        je      .local
        cmp     eax, IRK_VALUE
        jne     .other
        lea     rcx, [s_value]
        call    puts
        jmp     .number
.funcref:
        lea     rcx, [s_fn]
        call    puts
        jmp     .number
.blockref:
        lea     rcx, [s_bl]
        call    puts
        jmp     .number
.global:
        lea     rcx, [s_gref]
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
        mov     ecx, [rbp-8]
        call    put_const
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
        call    dump_visibility
        call    dump_globals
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

; table_hash() -> rax = FNV-1a over everything a lowering leaves behind
table_hash:
        ENTER_FN 48
        mov     rax, 0xcbf29ce484222325
        mov     [rbp-8], rax
%macro MIX 2                            ; address, byte count in ecx
        lea     r8, [%1]
        mov     ecx, %2
        call    mix
%endmacro
%macro TABLE 3                          ; table, count, record size
        mov     eax, [%2]
        imul    eax, eax, %3
        mov     ecx, eax
        lea     r8, [%1]
        call    mix
        lea     r8, [%2]
        mov     ecx, 4
        call    mix
%endmacro
        TABLE   ir_funcs, ir_nfuncs, IRF_SIZE
        TABLE   ir_consts, ir_nconsts, IRC_SIZE
        TABLE   ir_locals, ir_nlocals, IRL_SIZE
        TABLE   ir_blocks, ir_nblocks, IRB_SIZE
        TABLE   ir_insts, ir_ninsts, IRI_SIZE
        TABLE   ir_opnds, ir_nopnds, IRO_SIZE
        TABLE   ir_globals, ir_nglobals, IRG_SIZE
        MIX     ir_status, 4
        MIX     irl_err_line, 4
        MIX     irl_err_col, 4
        mov     rax, [rbp-8]
        leave
        ret

; mix(r8 = address, ecx = length) into table_hash's running value
mix:
        mov     rax, [rbp-8]
        mov     r10, 0x100000001b3
        xor     r9d, r9d
.byte:
        cmp     r9d, ecx
        jae     .done
        movzx   edx, byte [r8+r9]
        xor     rax, rdx
        imul    rax, r10
        inc     r9d
        jmp     .byte
.done:
        mov     [rbp-8], rax
        ret

; front_end(rcx = path) -> rax = analysed program, or exits with code 2
front_end:
        ENTER_FN 64
        mov     [dg_filename], rcx
        call    sys_read_file
        test    rax, rax
        jz      .usage
        mov     [rbp-8], rax
        mov     [rbp-16], rdx
        call    diag_reset
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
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
        mov     rax, [ps_prog]
        leave
        ret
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

; unloop(rcx = program) -- the SYNTHETIC case: the LAST `while` among the
; first function's statements becomes an `if`, so that a `break` or `continue`
; in it is outside every loop. sema never lets real source say that.
unloop:
        mov     rax, [rcx+NA_A]         ; first function
        mov     rax, [rax+NA_C]         ; its body
        mov     rax, [rax+NA_A]
        xor     edx, edx                ; the last loop seen
.next:
        test    rax, rax
        jz      .done
        cmp     dword [rax+NA_KIND], N_WHILE
        jne     .step
        mov     rdx, rax
.step:
        mov     rax, [rax+NA_NEXT]
        jmp     .next
.done:
        test    rdx, rdx
        jz      .none
        mov     dword [rdx+NA_KIND], N_IF
.none:
        ret

; lower_one(rcx = program): lower twice, check the contract, print the result
lower_one:
        ENTER_FN 80
        mov     [rbp-8], rcx
        mov     rax, [arena_used]
        mov     [used0], rax
        call    arena_hash
        mov     [hash0], rax
        mov     rcx, [rbp-8]
        call    irl_lower
        mov     [rbp-16], eax
        call    table_hash
        mov     [rbp-24], rax
        mov     rcx, [rbp-8]
        call    irl_lower
        cmp     eax, [rbp-16]
        jne     .unstable
        call    table_hash
        cmp     rax, [rbp-24]
        jne     .unstable
        call    arena_hash
        cmp     rax, [hash0]
        jne     .modified
        mov     rax, [arena_used]
        cmp     rax, [used0]
        jne     .modified

        cmp     dword [rbp-16], LOW_OK
        jne     .rejected
        call    ir_verify
        test    eax, eax
        cmp     byte [g_optmode], 0
        je      .nodump_opt
        mov     ecx, 1
        call    iropt_module
        call    ir_verify
        test    eax, eax
        jnz     .invalid
.nodump_opt:
        jnz     .invalid
        call    dump
        lea     rcx, [s_verify]
        call    puts
        leave
        ret
.rejected:
        call    ir_verify
        test    eax, eax
        jz      .accepted
        cmp     dword [ir_nfuncs], 0
        jne     .accepted
        lea     rcx, [s_error]
        call    puts
        mov     ecx, [rbp-16]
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
        leave
        ret
%macro BROKEN 2
%1:     lea     rcx, [%2]
        call    puts
        mov     ecx, 3
        call    finish
%endmacro
BROKEN .unstable, s_unstable
BROKEN .modified, s_modified
BROKEN .invalid,  s_invalid
BROKEN .accepted, s_accepted

; bench(rcx = program): print the time of one irl_lower, averaged over 200 runs
bench:
        ENTER_FN 80
        mov     [rbp-8], rcx
        call    irl_lower
        mov     [rbp-40], eax
        lea     rcx, [rbp-16]
        call    QueryPerformanceFrequency
        lea     rcx, [rbp-24]
        call    QueryPerformanceCounter
        mov     dword [rbp-32], 200
.run:
        mov     rcx, [rbp-8]
        call    irl_lower
        dec     dword [rbp-32]
        jnz     .run
        lea     rcx, [rbp-48]
        call    QueryPerformanceCounter
        mov     rax, [rbp-48]
        sub     rax, [rbp-24]
        mov     r8, 1000000000 / 200
        imul    rax, r8
        xor     edx, edx
        div     qword [rbp-16]
        mov     [rbp-56], rax
        mov     ecx, [rbp-40]
        call    irl_error_name
        mov     rcx, rax
        call    puts
        lea     rcx, [s_blocks]
        call    puts
        mov     ecx, [ir_nblocks]
        call    putu
        lea     rcx, [s_insts]
        call    puts
        mov     ecx, [ir_ninsts]
        call    putu
        lea     rcx, [s_ns]
        call    puts
        mov     rcx, [rbp-56]
        call    putu
        mov     cl, 10
        call    putc
        leave
        ret

; lower_test.exe [--as-if | --bench] <file.ast>...
; Every file goes through the front end first; then each is lowered in turn, so
; one lowering can be seen not to disturb the next.
lower_test_entry:
        cld
        and     rsp, -16
        sub     rsp, 112
%define M_I     qword [rsp+48]
%define M_N     qword [rsp+56]
%define M_MODE  qword [rsp+64]
        call    ty_init
        mov     rcx, 128*1024*1024
        call    arena_init
        call    sb_init
        call    b2_init
        call    sys_args
        mov     M_MODE, 0
        mov     M_I, 1
        mov     M_N, 0
        ; --capc=N, --capb=N, --capl=N lower the builder's limit on constants,
        ; blocks and locals of a function, so that a small source reaches it
.caps:
        mov     rcx, M_I
        cmp     rcx, [sys_argc]
        jae     .nocaps
        mov     rax, [sys_argv]
        mov     rax, [rax+rcx*8]
        cmp     dword [rax], 0x61632D2D       ; "--ca"
        jne     .nocaps
        cmp     byte [rax+4], 'p'
        jne     .nocaps
        cmp     byte [rax+6], '='
        jne     .nocaps
        movzx   edx, byte [rax+5]
        lea     r8, [rax+7]
        xor     r9d, r9d
.digit:
        movzx   eax, byte [r8]
        sub     eax, '0'
        cmp     eax, 9
        ja      .digits_done
        imul    r9d, r9d, 10
        add     r9d, eax
        inc     r8
        jmp     .digit
.digits_done:
        lea     rax, [ir_cap_consts]
        cmp     edx, 'c'
        je      .set_cap
        lea     rax, [ir_cap_blocks]
        cmp     edx, 'b'
        je      .set_cap
        lea     rax, [ir_cap_fnlocals]
.set_cap:
        mov     [rax], r9d
        inc     M_I
        jmp     .caps
.nocaps:
        cmp     qword [sys_argc], 2
        jb      .usage
        mov     rax, [sys_argv]
        mov     rax, [rax+8]
        cmp     word [rax], '--'
        jne     .args
        movzx   eax, byte [rax+2]
        mov     M_MODE, rax             ; 'a' or 'b'
        cmp     eax, 0x6F               ; --opt: optimise before the dump
        sete    byte [g_optmode]
        mov     M_I, 2
.args:
        ; arguments come with lengths, not terminators: terminate them in place
        mov     ecx, 1
.terminate:
        cmp     rcx, [sys_argc]
        jae     .terminated
        mov     rax, [sys_argv]
        mov     rax, [rax+rcx*8]
        mov     rdx, [sys_argv_len]
        mov     rdx, [rdx+rcx*8]
        mov     byte [rax+rdx], 0
        inc     rcx
        jmp     .terminate
.terminated:
.load:
        mov     rcx, M_I
        cmp     rcx, [sys_argc]
        jae     .loaded
        cmp     M_N, 4
        jae     .usage
        mov     rax, [sys_argv]
        mov     rcx, [rax+rcx*8]
        call    front_end
        mov     rcx, M_N
        lea     rdx, [progs]
        mov     [rdx+rcx*8], rax
        inc     M_N
        inc     M_I
        jmp     .load
.loaded:
        cmp     M_N, 0
        je      .usage
        mov     M_I, 0
.lower:
        mov     rax, M_I
        cmp     rax, M_N
        jae     .end
        lea     rdx, [progs]
        mov     rcx, [rdx+rax*8]
        cmp     M_MODE, 'b'
        je      .bench
        cmp     M_MODE, 'a'
        jne     .plain
        mov     [rsp+72], rcx
        call    unloop
        mov     rcx, [rsp+72]
.plain:
        call    lower_one
        jmp     .step
.bench:
        call    bench
.step:
        inc     M_I
        jmp     .lower
.end:
        xor     ecx, ecx
        call    finish
.usage:
        lea     rcx, [s_usage]
        call    puts
        mov     ecx, 3
        call    finish
