; ============================================================================
;  tests/ir/ir_test.asm -- tests of the typed IR (storage, builder, validator).
;  Built by tools/build_ir_test.sh and run by tests/run_tests.sh. Each case
;  starts from an empty module, builds it by hand and compares ir_verify()'s
;  code (and for some, the reported place). One line of output per case.
; ============================================================================
default rel
bits 64
%include "astra.inc"
%include "ir.inc"

extern ir_funcs, ir_consts, ir_blocks, ir_insts, ir_opnds
extern ir_nfuncs, ir_ninsts, ir_status
extern ir_reset, ir_func_new, ir_func_param, ir_global_new, ir_const_new
extern ir_body_begin, ir_local_new, ir_block_new, ir_inst_new, ir_operand
extern ir_global_init, ir_const_str
extern ir_verify, ir_error_name, ir_err_func, ir_err_block, ir_err_inst, ir_err_opnd
extern GetStdHandle, WriteFile, ExitProcess
global ir_test_entry

%macro CALL2 2
        mov     ecx, %2
        call    %1
%endmacro
%macro CALL3 3
        mov     ecx, %2
        mov     edx, %3
        call    %1
%endmacro
%macro FUNC 1
        lea     rcx, [fname]
        mov     edx, 1
        mov     r8d, %1
        call    ir_func_new
%endmacro
; a failed expectation inside a case fails the case
%macro EXPECT_EAX 1
        cmp     eax, %1
        je      %%ok
        mov     dword [broken], 1
%%ok:
%endmacro
%macro EXPECT_OK_STATUS 0
        cmp     dword [ir_status], 0
        je      %%ok
        mov     dword [broken], 1
%%ok:
%endmacro
; dword at [%1 + %2] must equal %3
%macro FIELD 3
        lea     rax, [%1]
        cmp     dword [rax+%2], %3
        je      %%ok
        mov     dword [broken], 1
%%ok:
%endmacro

section .rdata
fname:  db "f"
s_ok:   db "ok ", 0
s_fail: db "FAIL ", 0
s_code: db " got: ", 0
s_int:  db " (an expectation inside the case failed)", 0
s_nl:   db 10, 0
s_done: db "done", 10, 0

section .bss
failures:  resd 1
broken:    resd 1
t_struct:  resd 1
t_array:   resd 1
t_ptr:     resd 1
t_pint:    resd 1
t_parr:    resd 1
written:   resq 1

section .text
; print(rcx = NUL-terminated)
print:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     ecx, -11
        call    GetStdHandle
        mov     rdx, [rbp-8]
        xor     r8d, r8d
.len:
        cmp     byte [rdx+r8], 0
        je      .go
        inc     r8d
        jmp     .len
.go:
        mov     rcx, rax
        lea     r9, [written]
        mov     qword [rsp+32], 0
        call    WriteFile
        leave
        ret

; an empty module and a fresh type table
reset:
        sub     rsp, 40
        call    ty_init
        call    ir_reset
        add     rsp, 40
        ret

; Ptr[Int] and Ptr[Int[4]], after make_types
more_types:
        sub     rsp, 40
        mov     ecx, TY_INT
        call    ty_ptr
        mov     [t_pint], eax
        mov     ecx, [t_array]
        call    ty_ptr
        mov     [t_parr], eax
        add     rsp, 40
        ret

make_types:
        sub     rsp, 40
        xor     ecx, ecx
        mov     edx, 16
        call    ty_struct
        mov     [t_struct], eax
        mov     ecx, TY_INT
        mov     edx, 4
        call    ty_array
        mov     [t_array], eax
        mov     ecx, [t_struct]
        call    ty_ptr
        mov     [t_ptr], eax
        add     rsp, 40
        ret

; "return 42" is stored as: one function returning Int, one block, one `ret`
; whose operand is constant 0, an Int of value 42
check_return_42:
        FIELD   ir_funcs, IRF_RET, TY_INT
        FIELD   ir_funcs, IRF_NBLOCK, 1
        FIELD   ir_blocks, IRB_NINST, 1
        FIELD   ir_insts, IRI_OP, IROP_RET
        FIELD   ir_insts, IRI_NOPND, 1
        FIELD   ir_opnds, IRO_KIND, IRK_CONST
        FIELD   ir_opnds, IRO_INDEX, 0
        FIELD   ir_consts, IRC_TYPE, TY_INT
        FIELD   ir_consts, IRC_VALUE, 42
        ret

; report(ecx = got, edx = want, r8 = name)
report:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        mov     [rbp-24], r8
        cmp     dword [broken], 0
        jne     .fail
        mov     eax, [rbp-8]
        cmp     eax, [rbp-16]
        jne     .fail
        lea     rcx, [s_ok]
        call    print
        mov     rcx, [rbp-24]
        call    print
        jmp     .nl
.fail:
        inc     dword [failures]
        lea     rcx, [s_fail]
        call    print
        mov     rcx, [rbp-24]
        call    print
        lea     rcx, [s_code]
        call    print
        mov     ecx, [rbp-8]
        call    ir_error_name
        mov     rcx, rax
        call    print
        cmp     dword [broken], 0
        je      .nl
        lea     rcx, [s_int]
        call    print
.nl:
        lea     rcx, [s_nl]
        call    print
        leave
        ret

ir_test_entry:
        and     rsp, -16
        sub     rsp, 48

; ---- empty_module
case_empty_module:
        mov     dword [broken], 0
        call    reset
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_empty_module]
        call    report

; ---- return_42
case_return_42:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call check_return_42
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_return_42]
        call    report

; ---- void_function
case_void_function:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_void_function]
        call    report

; ---- multiple_instructions_value_refs
case_multiple_instructions_value_refs:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 2
        call ir_const_new
        mov ecx, 1
        mov rdx, 3
        call ir_const_new
        mov ecx, 1
        mov rdx, 4
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_MUL, 1
        CALL3 ir_operand, IRK_CONST, 1
        CALL3 ir_operand, IRK_CONST, 2
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_VALUE, 0
        CALL3 ir_inst_new, IROP_SUB, 1
        CALL3 ir_operand, IRK_VALUE, 1
        CALL3 ir_operand, IRK_VALUE, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 2
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_multiple_instructions_value_refs]
        call    report

; ---- float_arithmetic
case_float_arithmetic:
        mov     dword [broken], 0
        call    reset
        mov ecx, 2
        mov rdx, 0
        call ir_const_new
        FUNC 2
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 2
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_float_arithmetic]
        call    report

; ---- local_store_load
case_local_store_load:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 7
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 1
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_local_store_load]
        call    report

; ---- global_store_load
case_global_store_load:
        mov     dword [broken], 0
        call    reset
        CALL3 ir_global_new, 1, 0
        mov ecx, 1
        mov rdx, 7
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_GLOBAL, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_GLOBAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_global_store_load]
        call    report

; ---- parameters_are_locals
case_parameters_are_locals:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL3 ir_func_param, 0, 1
        CALL3 ir_func_param, 0, 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 1
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_VALUE, 0
        CALL3 ir_operand, IRK_VALUE, 1
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 2
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_parameters_are_locals]
        call    report

; ---- loop_with_branches
case_loop_with_branches:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 0
        call ir_const_new
        mov ecx, 1
        mov rdx, 10
        call ir_const_new
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 1
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_BR, 6
        CALL3 ir_operand, IRK_BLOCK, 1
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_CMPLT, 3
        CALL3 ir_operand, IRK_VALUE, 2
        CALL3 ir_operand, IRK_CONST, 1
        CALL3 ir_inst_new, IROP_CBR, 6
        CALL3 ir_operand, IRK_VALUE, 3
        CALL3 ir_operand, IRK_BLOCK, 2
        CALL3 ir_operand, IRK_BLOCK, 3
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_VALUE, 5
        CALL3 ir_operand, IRK_CONST, 2
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_operand, IRK_VALUE, 6
        CALL3 ir_inst_new, IROP_BR, 6
        CALL3 ir_operand, IRK_BLOCK, 1
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 9
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_loop_with_branches]
        call    report

; ---- forward_call
case_forward_call:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        FUNC 1
        CALL3 ir_func_param, 1, 1
        mov ecx, 1
        mov rdx, 5
        call ir_const_new
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CALL, 1
        CALL3 ir_operand, IRK_FUNC, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        CALL2 ir_body_begin, 1
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 2
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_forward_call]
        call    report

; ---- void_call
case_void_call:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CALL, 6
        CALL3 ir_operand, IRK_FUNC, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_void_call]
        call    report

; ---- aggregate_and_pointer_locals
case_aggregate_and_pointer_locals:
        mov     dword [broken], 0
        call    reset
        call make_types
        mov ecx, 1
        mov rdx, 0
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, [t_struct]
        CALL2 ir_local_new, [t_array]
        CALL2 ir_local_new, [t_ptr]
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_aggregate_and_pointer_locals]
        call    report

; ---- pointer_compare_null
case_pointer_compare_null:
        mov     dword [broken], 0
        call    reset
        call make_types
        mov ecx, [t_ptr]
        xor edx, edx
        call ir_const_new
        FUNC 3
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, [t_ptr]
        CALL3 ir_inst_new, IROP_LOAD, [t_ptr]
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_CMPEQ, 3
        CALL3 ir_operand, IRK_VALUE, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_pointer_compare_null]
        call    report

; ---- invalid_block_reference
case_invalid_block_reference:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_BR, 6
        CALL3 ir_operand, IRK_BLOCK, 5
        call    ir_verify
        mov     [rsp+32], eax
        FIELD   ir_err_func, 0, 0
        FIELD   ir_err_block, 0, 0
        FIELD   ir_err_inst, 0, 0
        FIELD   ir_err_opnd, 0, 0
        mov     ecx, [rsp+32]
        mov     edx, IRE_BLOCKREF
        lea     r8, [n_invalid_block_reference]
        call    report

; ---- invalid_cbr_false_target
case_invalid_cbr_false_target:
        mov     dword [broken], 0
        call    reset
        mov ecx, 3
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CBR, 6
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_BLOCK, 0
        CALL3 ir_operand, IRK_BLOCK, 1
        call    ir_verify
        mov     [rsp+32], eax
        FIELD   ir_err_func, 0, 0
        FIELD   ir_err_block, 0, 0
        FIELD   ir_err_inst, 0, 0
        FIELD   ir_err_opnd, 0, 2
        mov     ecx, [rsp+32]
        mov     edx, IRE_BLOCKREF
        lea     r8, [n_invalid_cbr_false_target]
        call    report

; ---- value_refers_to_itself
case_value_refers_to_itself:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_VALUE, 0
        CALL3 ir_operand, IRK_VALUE, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPINDEX
        lea     r8, [n_value_refers_to_itself]
        call    report

; ---- value_from_other_block
case_value_from_other_block:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_BR, 6
        CALL3 ir_operand, IRK_BLOCK, 1
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPINDEX
        lea     r8, [n_value_from_other_block]
        call    report

; ---- value_of_void_instruction
case_value_of_void_instruction:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 1
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_value_of_void_instruction]
        call    report

; ---- invalid_const_index
case_invalid_const_index:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPINDEX
        lea     r8, [n_invalid_const_index]
        call    report

; ---- invalid_local_index
case_invalid_local_index:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPINDEX
        lea     r8, [n_invalid_local_index]
        call    report

; ---- invalid_global_index
case_invalid_global_index:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_GLOBAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPINDEX
        lea     r8, [n_invalid_global_index]
        call    report

; ---- invalid_function_reference
case_invalid_function_reference:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CALL, 6
        CALL3 ir_operand, IRK_FUNC, 9
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_FUNCREF
        lea     r8, [n_invalid_function_reference]
        call    report

; ---- invalid_operand_kind
case_invalid_operand_kind:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, 99, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPKIND
        lea     r8, [n_invalid_operand_kind]
        call    report

; ---- block_where_value_expected
case_block_where_value_expected:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_BLOCK, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPKIND
        lea     r8, [n_block_where_value_expected]
        call    report

; ---- constant_as_place
case_constant_as_place:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_LOAD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPKIND
        lea     r8, [n_constant_as_place]
        call    report

; ---- invalid_type_unregistered
case_invalid_type_unregistered:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 200
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_TYPE
        lea     r8, [n_invalid_type_unregistered]
        call    report

; ---- invalid_type_huge
case_invalid_type_huge:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 0x7FFFFFFF
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_TYPE
        lea     r8, [n_invalid_type_huge]
        call    report

; ---- invalid_type_any
case_invalid_type_any:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 7
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_TYPE
        lea     r8, [n_invalid_type_any]
        call    report

; ---- void_local
case_void_local:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 6
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_TYPE
        lea     r8, [n_void_local]
        call    report

; ---- invalid_signature_type
case_invalid_signature_type:
        mov     dword [broken], 0
        call    reset
        FUNC 99
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_TYPE
        lea     r8, [n_invalid_signature_type]
        call    report

; ---- aggregate_return_of_no_value
case_aggregate_return_of_no_value:
        mov     dword [broken], 0
        call    reset
        call make_types
        FUNC [t_struct]
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RETTYPE
        lea     r8, [n_aggregate_return_of_no_value]
        call    report

; ---- aggregate_load_rejected
case_aggregate_load_rejected:
        mov     dword [broken], 0
        call    reset
        call make_types
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, [t_struct]
        CALL3 ir_inst_new, IROP_LOAD, [t_struct]
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_aggregate_load_rejected]
        call    report

; ---- mixed_operand_types
case_mixed_operand_types:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        mov ecx, 2
        mov rdx, 0
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 1
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_mixed_operand_types]
        call    report

; ---- arithmetic_on_bool
case_arithmetic_on_bool:
        mov     dword [broken], 0
        call    reset
        mov ecx, 3
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 3
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_arithmetic_on_bool]
        call    report

; ---- ordering_on_bool
case_ordering_on_bool:
        mov     dword [broken], 0
        call    reset
        mov ecx, 3
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CMPLT, 3
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_ordering_on_bool]
        call    report

; ---- compare_typed_int
case_compare_typed_int:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CMPEQ, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RESULT
        lea     r8, [n_compare_typed_int]
        call    report

; ---- garbage_result_type
case_garbage_result_type:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 123456
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RESULT
        lea     r8, [n_garbage_result_type]
        call    report

; ---- condition_not_bool
case_condition_not_bool:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CBR, 6
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_BLOCK, 0
        CALL3 ir_operand, IRK_BLOCK, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_condition_not_bool]
        call    report

; ---- store_wrong_type
case_store_wrong_type:
        mov     dword [broken], 0
        call    reset
        mov ecx, 2
        mov rdx, 0
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL2 ir_local_new, 1
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_LOCAL, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_store_wrong_type]
        call    report

; ---- store_to_const_global
case_store_to_const_global:
        mov     dword [broken], 0
        call    reset
        CALL3 ir_global_new, 1, 1
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_STORE, 6
        CALL3 ir_operand, IRK_GLOBAL, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPKIND
        lea     r8, [n_store_to_const_global]
        call    report

; ---- bool_constant_two
case_bool_constant_two:
        mov     dword [broken], 0
        call    reset
        mov ecx, 3
        mov rdx, 2
        call ir_const_new
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_CONSTVAL
        lea     r8, [n_bool_constant_two]
        call    report

; ---- char_constant_256
case_char_constant_256:
        mov     dword [broken], 0
        call    reset
        mov ecx, 5
        mov rdx, 256
        call ir_const_new
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_CONSTVAL
        lea     r8, [n_char_constant_256]
        call    report

; ---- string_constant_deferred
case_string_constant_deferred:
        mov     dword [broken], 0
        call    reset
        mov ecx, 4
        mov rdx, 0
        call ir_const_new
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_CONSTVAL
        lea     r8, [n_string_constant_deferred]
        call    report

; ---- nonnull_pointer_constant
case_nonnull_pointer_constant:
        mov     dword [broken], 0
        call    reset
        call make_types
        mov ecx, [t_ptr]
        mov rdx, 8
        call ir_const_new
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_CONSTVAL
        lea     r8, [n_nonnull_pointer_constant]
        call    report

; ---- return_type_mismatch
case_return_type_mismatch:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 2
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        FIELD   ir_err_func, 0, 0
        FIELD   ir_err_block, 0, 0
        FIELD   ir_err_inst, 0, 0
        FIELD   ir_err_opnd, 0, 0
        mov     ecx, [rsp+32]
        mov     edx, IRE_RETTYPE
        lea     r8, [n_return_type_mismatch]
        call    report

; ---- void_returns_value
case_void_returns_value:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RETTYPE
        lea     r8, [n_void_returns_value]
        call    report

; ---- int_returns_nothing
case_int_returns_nothing:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RETTYPE
        lea     r8, [n_int_returns_nothing]
        call    report

; ---- call_argument_count
case_call_argument_count:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL3 ir_func_param, 0, 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CALL, 6
        CALL3 ir_operand, IRK_FUNC, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_ARGS
        lea     r8, [n_call_argument_count]
        call    report

; ---- call_argument_type
case_call_argument_type:
        mov     dword [broken], 0
        call    reset
        mov ecx, 2
        mov rdx, 0
        call ir_const_new
        FUNC 6
        CALL3 ir_func_param, 0, 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CALL, 6
        CALL3 ir_operand, IRK_FUNC, 0
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPTYPE
        lea     r8, [n_call_argument_type]
        call    report

; ---- call_result_type
case_call_result_type:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_CALL, 3
        CALL3 ir_operand, IRK_FUNC, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RESULT
        lea     r8, [n_call_result_type]
        call    report

; ---- invalid_opcode_zero
case_invalid_opcode_zero:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, 0, 6
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPCODE
        lea     r8, [n_invalid_opcode_zero]
        call    report

; ---- invalid_opcode_high
case_invalid_opcode_high:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, 999, 6
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPCODE
        lea     r8, [n_invalid_opcode_high]
        call    report

; ---- operand_count_low
case_operand_count_low:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_VALUE, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_NOPNDS
        lea     r8, [n_operand_count_low]
        call    report

; ---- operand_count_high
case_operand_count_high:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_BR, 6
        CALL3 ir_operand, IRK_BLOCK, 0
        CALL3 ir_operand, IRK_BLOCK, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_NOPNDS
        lea     r8, [n_operand_count_high]
        call    report

; ---- return_two_values
case_return_two_values:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RETTYPE
        lea     r8, [n_return_two_values]
        call    report

; ---- missing_terminator
case_missing_terminator:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        FIELD   ir_err_func, 0, 0
        FIELD   ir_err_block, 0, 0
        FIELD   ir_err_inst, 0, 0
        FIELD   ir_err_opnd, 0, -1
        mov     ecx, [rsp+32]
        mov     edx, IRE_NOTERM
        lea     r8, [n_missing_terminator]
        call    report

; ---- empty_block
case_empty_block:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_NOTERM
        lea     r8, [n_empty_block]
        call    report

; ---- terminator_inside_block
case_terminator_inside_block:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_inst_new, IROP_RET, 6
        call    ir_verify
        mov     [rsp+32], eax
        FIELD   ir_err_func, 0, 0
        FIELD   ir_err_block, 0, 0
        FIELD   ir_err_inst, 0, 0
        FIELD   ir_err_opnd, 0, -1
        mov     ecx, [rsp+32]
        mov     edx, IRE_MIDTERM
        lea     r8, [n_terminator_inside_block]
        call    report

; ---- function_without_blocks
case_function_without_blocks:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_EMPTY
        lea     r8, [n_function_without_blocks]
        call    report

; ---- function_without_body
case_function_without_body:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_NOBODY
        lea     r8, [n_function_without_body]
        call    report

; ---- count_over_capacity
case_count_over_capacity:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_ninsts]
        mov dword [rax+0], IR_MAX_INSTS+1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_COUNT
        lea     r8, [n_count_over_capacity]
        call    report

; ---- count_all_ones
case_count_all_ones:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_nfuncs]
        mov dword [rax+0], 0xFFFFFFFF
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_COUNT
        lea     r8, [n_count_all_ones]
        call    report

; ---- orphan_instruction
case_orphan_instruction:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_ninsts]
        mov dword [rax+0], 2
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_orphan_instruction]
        call    report

; ---- block_run_too_long
case_block_run_too_long:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_blocks]
        mov dword [rax+4], 0xFFFFFFFF
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_block_run_too_long]
        call    report

; ---- block_run_wrong_start
case_block_run_wrong_start:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_blocks]
        mov dword [rax+0], 1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_block_run_wrong_start]
        call    report

; ---- block_wrong_owner
case_block_wrong_owner:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_blocks]
        mov dword [rax+8], 3
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_block_wrong_owner]
        call    report

; ---- operand_run_too_long
case_operand_run_too_long:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_insts]
        mov dword [rax+12], 0x80000000
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_operand_run_too_long]
        call    report

; ---- local_run_too_long
case_local_run_too_long:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_funcs]
        mov dword [rax+40], 8192
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_local_run_too_long]
        call    report

; ---- block_count_too_long
case_block_count_too_long:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_funcs]
        mov dword [rax+48], 0xFFFFFFFF
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_block_count_too_long]
        call    report

; ---- parameter_count_corrupt
case_parameter_count_corrupt:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        lea rax, [ir_funcs]
        mov dword [rax+16], 5
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_RANGE
        lea     r8, [n_parameter_count_corrupt]
        call    report

; ---- instruction_outside_block
case_instruction_outside_block:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        CALL3 ir_inst_new, IROP_RET, 6
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_BUILD
        lea     r8, [n_instruction_outside_block]
        call    report

; ---- operand_without_instruction
case_operand_without_instruction:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_operand, IRK_BLOCK, 0
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_BUILD
        lea     r8, [n_operand_without_instruction]
        call    report

; ---- local_without_body
case_local_without_body:
        mov     dword [broken], 0
        call    reset
        CALL2 ir_local_new, 1
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_BUILD
        lea     r8, [n_local_without_body]
        call    report

; ---- bodies_out_of_order
case_bodies_out_of_order:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        FUNC 6
        CALL2 ir_body_begin, 1
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_BUILD
        lea     r8, [n_bodies_out_of_order]
        call    report

; ---- parameter_after_body
case_parameter_after_body:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_func_param, 0, 1
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_BUILD
        lea     r8, [n_parameter_after_body]
        call    report

; ---- limit_functions
case_limit_functions:
        mov     dword [broken], 0
        call    reset
        mov ebx, IR_MAX_FUNCS
.a:
        FUNC 6
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        FUNC 6
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_FUNCS
        lea     r8, [n_limit_functions]
        call    report

; ---- limit_parameters
case_limit_parameters:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        mov ebx, IR_MAX_PARAMS
.a:
        CALL3 ir_func_param, 0, 1
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        CALL3 ir_func_param, 0, 1
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_PARAMS
        lea     r8, [n_limit_parameters]
        call    report

; ---- limit_globals
case_limit_globals:
        mov     dword [broken], 0
        call    reset
        mov ebx, IR_MAX_GLOBALS
.a:
        CALL3 ir_global_new, 1, 0
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        CALL3 ir_global_new, 1, 0
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_GLOBALS
        lea     r8, [n_limit_globals]
        call    report

; ---- limit_constants
case_limit_constants:
        mov     dword [broken], 0
        call    reset
        mov ebx, IR_MAX_CONSTS
.a:
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_CONSTS
        lea     r8, [n_limit_constants]
        call    report

; ---- limit_locals_per_function
case_limit_locals_per_function:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        mov ebx, IR_MAX_FNLOCALS
.a:
        CALL2 ir_local_new, 1
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        CALL2 ir_local_new, 1
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_FNLOCALS
        lea     r8, [n_limit_locals_per_function]
        call    report

; ---- limit_locals_total
case_limit_locals_total:
        mov     dword [broken], 0
        call    reset
        mov ebx, IR_MAX_LOCALS / IR_MAX_FNLOCALS + 1
.f:
        FUNC 6
        dec ebx
        jnz .f
        xor r12d, r12d
.next:
        mov ecx, r12d
        call ir_body_begin
        mov ebx, IR_MAX_FNLOCALS
.a:
        CALL2 ir_local_new, 1
        dec ebx
        jnz .a
        inc r12d
        cmp r12d, IR_MAX_LOCALS / IR_MAX_FNLOCALS
        jb .next
        EXPECT_OK_STATUS
        CALL2 ir_body_begin, IR_MAX_LOCALS / IR_MAX_FNLOCALS
        CALL2 ir_local_new, 1
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_LOCALS
        lea     r8, [n_limit_locals_total]
        call    report

; ---- limit_blocks
case_limit_blocks:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        mov ebx, IR_MAX_BLOCKS
.a:
        call ir_block_new
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        call ir_block_new
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_BLOCKS
        lea     r8, [n_limit_blocks]
        call    report

; ---- limit_instructions
case_limit_instructions:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        mov ebx, IR_MAX_INSTS
.a:
        CALL3 ir_inst_new, IROP_RET, 6
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        CALL3 ir_inst_new, IROP_RET, 6
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_INSTS
        lea     r8, [n_limit_instructions]
        call    report

; ---- limit_operands
case_limit_operands:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        mov ebx, IR_MAX_OPNDS
.a:
        CALL3 ir_operand, IRK_BLOCK, 0
        dec ebx
        jnz .a
        EXPECT_OK_STATUS
        CALL3 ir_operand, IRK_BLOCK, 0
        EXPECT_EAX -1
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_LIMIT_OPNDS
        lea     r8, [n_limit_operands]
        call    report

; ---- largest_valid_module
case_largest_valid_module:
        mov     dword [broken], 0
        call    reset
        mov ecx, 1
        mov rdx, 1
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        mov ebx, IR_MAX_INSTS - 1
.a:
        CALL3 ir_inst_new, IROP_ADD, 1
        CALL3 ir_operand, IRK_CONST, 0
        CALL3 ir_operand, IRK_CONST, 0
        dec ebx
        jnz .a
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_largest_valid_module]
        call    report

; ---- reset_clears_failure_and_contents
case_reset_clears_failure_and_contents:
        mov     dword [broken], 0
        call    reset
        FUNC 6
        CALL3 ir_inst_new, IROP_RET, 6
        call reset
        mov ecx, 1
        mov rdx, 42
        call ir_const_new
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OK
        lea     r8, [n_reset_clears_failure_and_contents]
        call    report

; ---- first_failure_is_kept
case_first_failure_is_kept:
        mov     dword [broken], 0
        call    reset
        CALL2 ir_local_new, 1
        mov ebx, 257
.a:
        FUNC 6
        dec ebx
        jnz .a
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_BUILD
        lea     r8, [n_first_failure_is_kept]
        call    report

; ---- verify_is_repeatable
case_verify_is_repeatable:
        mov     dword [broken], 0
        call    reset
        FUNC 1
        CALL2 ir_body_begin, 0
        call ir_block_new
        CALL3 ir_inst_new, IROP_RET, 6
        CALL3 ir_operand, IRK_CONST, 0
        call ir_verify
        EXPECT_EAX IRE_OPINDEX
        call    ir_verify
        mov     [rsp+32], eax
        mov     ecx, [rsp+32]
        mov     edx, IRE_OPINDEX
        lea     r8, [n_verify_is_repeatable]
        call    report


; ============================================================================
;  Stage 5: the operations on Float, addresses, aggregates and builtins. Each
;  rejection is the accepted module of `every_new_operation` in miniature with
;  one thing wrong.
; ============================================================================
%macro TCASE 0
        mov     dword [broken], 0
        call    reset
        call    make_types
        call    more_types
%endmacro
%macro TEND 2
        call    ir_verify
        mov     ecx, eax
        mov     edx, %2
section .rdata
%%name: db %1, 0
section .text
        lea     r8, [%%name]
        call    report
%endmacro
%macro BODY 1-2 0                       ; return type, function number
        FUNC    %1
        CALL2   ir_body_begin, %2
        call    ir_block_new
%endmacro
%macro LOCAL 1
        CALL2   ir_local_new, %1
%endmacro
%macro CONSTV 2
        mov     ecx, %1
        mov     rdx, %2
        call    ir_const_new
%endmacro
%macro INS 2
        CALL3   ir_inst_new, %1, %2
%endmacro
%macro OPN 2
        CALL3   ir_operand, %1, %2
%endmacro
%macro RETV 0
        INS     IROP_RET, TY_VOID
%endmacro

; a Void function with a struct, an Int[4], an Int and a Ptr[Int] local, and
; three instructions: %0 = &struct, %1 = &array, %2 = load the Int
%macro PLACES 0
        BODY    TY_VOID
        LOCAL   [t_struct]
        LOCAL   [t_array]
        LOCAL   TY_INT
        LOCAL   [t_pint]
        INS     IROP_ADDR, [t_ptr]
        OPN     IRK_LOCAL, 0
        INS     IROP_ADDR, [t_parr]
        OPN     IRK_LOCAL, 1
        INS     IROP_LOAD, TY_INT
        OPN     IRK_LOCAL, 2
%endmacro

TCASE
        CONSTV  TY_INT, 8               ; const 0: a field offset
        CONSTV  TY_INT, 1               ; const 1: print mode
        PLACES
        INS     IROP_FIELD, [t_pint]    ; %3
        OPN     IRK_VALUE, 0
        OPN     IRK_CONST, 0
        INS     IROP_LDIND, TY_INT      ; %4
        OPN     IRK_VALUE, 3
        INS     IROP_STIND, TY_VOID
        OPN     IRK_VALUE, 3
        OPN     IRK_VALUE, 4
        INS     IROP_INDEX, [t_pint]    ; %6
        OPN     IRK_VALUE, 1
        OPN     IRK_VALUE, 2
        INS     IROP_NONNULL, [t_pint]
        OPN     IRK_VALUE, 6
        INS     IROP_ZERO, TY_VOID
        OPN     IRK_VALUE, 0
        INS     IROP_COPY, TY_VOID
        OPN     IRK_VALUE, 0
        OPN     IRK_VALUE, 0
        INS     IROP_NEW, [t_ptr]       ; %10
        INS     IROP_DELETE, TY_VOID
        OPN     IRK_VALUE, 10
        INS     IROP_PRINT, TY_VOID
        OPN     IRK_CONST, 1
        OPN     IRK_VALUE, 2
        INS     IROP_PRINT, TY_VOID
        OPN     IRK_CONST, 1
        INS     IROP_ITOF, TY_FLOAT     ; %14
        OPN     IRK_VALUE, 2
        INS     IROP_NEG, TY_FLOAT      ; %15
        OPN     IRK_VALUE, 14
%assign op IROP_DIV
%rep IROP_SHR - IROP_DIV + 1
        INS     op, TY_INT
        OPN     IRK_VALUE, 2
        OPN     IRK_VALUE, 2
%assign op op+1
%endrep
        INS     IROP_DIV, TY_FLOAT
        OPN     IRK_VALUE, 15
        OPN     IRK_VALUE, 14
        INS     IROP_CMPLE, TY_BOOL
        OPN     IRK_VALUE, 15
        OPN     IRK_VALUE, 14
        RETV
TEND "every_new_operation", IRE_OK

; one wrong instruction after PLACES: its operand 2 value is %2 (an Int)
%macro BAD1 5                           ; name, code, opcode, type, operand value
TCASE
        PLACES
        INS     %3, %4
        OPN     IRK_VALUE, %5
        RETV
TEND %1, %2
%endmacro
%macro BAD2 6                           ; two value operands
TCASE
        PLACES
        INS     %3, %4
        OPN     IRK_VALUE, %5
        OPN     IRK_VALUE, %6
        RETV
TEND %1, %2
%endmacro

BAD1 "neg_of_an_int", IRE_OPTYPE, IROP_NEG, TY_FLOAT, 2
BAD1 "neg_result_not_float", IRE_RESULT, IROP_NEG, TY_INT, 2
BAD1 "itof_of_a_pointer", IRE_OPTYPE, IROP_ITOF, TY_FLOAT, 0
BAD1 "nonnull_of_an_int", IRE_OPTYPE, IROP_NONNULL, TY_INT, 2
BAD1 "nonnull_changes_type", IRE_RESULT, IROP_NONNULL, [t_pint], 0
BAD1 "ldind_of_an_aggregate", IRE_OPTYPE, IROP_LDIND, TY_INT, 0
BAD1 "ldind_of_an_int", IRE_OPTYPE, IROP_LDIND, TY_INT, 2
BAD1 "delete_of_an_int", IRE_OPTYPE, IROP_DELETE, TY_VOID, 2
BAD1 "zero_of_an_int", IRE_OPTYPE, IROP_ZERO, TY_VOID, 2
BAD1 "delete_with_a_result", IRE_RESULT, IROP_DELETE, TY_INT, 0
BAD2 "copy_between_types", IRE_OPTYPE, IROP_COPY, TY_VOID, 0, 1
BAD2 "copy_of_scalars", IRE_OPTYPE, IROP_COPY, TY_VOID, 2, 2
BAD2 "index_of_a_struct", IRE_OPTYPE, IROP_INDEX, [t_pint], 0, 2
BAD2 "index_not_int", IRE_OPTYPE, IROP_INDEX, [t_pint], 1, 0
BAD2 "index_wrong_result", IRE_RESULT, IROP_INDEX, [t_parr], 1, 2
BAD2 "stind_value_type", IRE_OPTYPE, IROP_STIND, TY_VOID, 0, 2
BAD2 "mod_of_pointers", IRE_OPTYPE, IROP_MOD, [t_ptr], 0, 0

; Float has no `%`, bit operators or shifts
%macro BADF 2
TCASE
        CONSTV  TY_FLOAT, 0
        BODY    TY_VOID
        INS     %2, TY_FLOAT
        OPN     IRK_CONST, 0
        OPN     IRK_CONST, 0
        RETV
TEND %1, IRE_OPTYPE
%endmacro
BADF "float_mod", IROP_MOD
BADF "float_and", IROP_AND
BADF "float_shl", IROP_SHL
BADF "float_shr", IROP_SHR

TCASE
        CONSTV  TY_BOOL, 1
        BODY    TY_VOID
        INS     IROP_CMPLE, TY_BOOL
        OPN     IRK_CONST, 0
        OPN     IRK_CONST, 0
        RETV
TEND "cmple_on_bool", IRE_OPTYPE

%macro BADFIELD 4                       ; name, code, offset, result type
TCASE
        CONSTV  TY_INT, %3
        PLACES
        INS     IROP_FIELD, %4
        OPN     IRK_VALUE, 0
        OPN     IRK_CONST, 0
        RETV
TEND %1, %2
%endmacro
BADFIELD "field_past_the_struct", IRE_OPINDEX, 16, [t_pint]
BADFIELD "field_offset_negative", IRE_OPINDEX, -8, [t_pint]
BADFIELD "field_result_not_pointer", IRE_RESULT, 0, TY_INT

TCASE
        PLACES
        INS     IROP_FIELD, [t_pint]
        OPN     IRK_VALUE, 0
        OPN     IRK_VALUE, 2            ; the offset must be a constant
        RETV
TEND "field_offset_not_constant", IRE_OPKIND

TCASE
        PLACES
        INS     IROP_ADDR, [t_pint]     ; a struct's address is not Ptr[Int]
        OPN     IRK_LOCAL, 0
        RETV
TEND "addr_wrong_pointee", IRE_RESULT

TCASE
        PLACES
        INS     IROP_ADDR, [t_pint]
        OPN     IRK_LOCAL, 9
        RETV
TEND "addr_missing_local", IRE_OPINDEX

TCASE
        BODY    TY_VOID
        INS     IROP_ADDR, [t_pint]
        OPN     IRK_GLOBAL, 0
        RETV
TEND "addr_missing_global", IRE_OPINDEX

TCASE
        BODY    TY_VOID
        INS     IROP_NEW, TY_INT
        RETV
TEND "new_without_pointer_type", IRE_RESULT

%macro BADPRINT 3                       ; name, code, mode
TCASE
        CONSTV  TY_INT, %3
        BODY    TY_VOID
        INS     IROP_PRINT, TY_VOID
        OPN     IRK_CONST, 0
        RETV
TEND %1, %2
%endmacro
BADPRINT "print_mode_zero", IRE_OPINDEX, 0
BADPRINT "print_mode_five", IRE_OPINDEX, 5

TCASE
        CONSTV  TY_INT, 2
        PLACES
        INS     IROP_PRINT, TY_VOID
        OPN     IRK_CONST, 0
        OPN     IRK_VALUE, 0            ; a pointer is not printable
        RETV
TEND "print_of_a_pointer", IRE_OPTYPE

; ---- constants and global initialisers
TCASE
        lea     rcx, [fname]
        mov     edx, 1
        call    ir_const_str
        lea     rcx, [fname]
        xor     edx, edx
        call    ir_const_str
        BODY    TY_STRING
        INS     IROP_RET, TY_VOID
        OPN     IRK_CONST, 0
TEND "string_constants", IRE_OK

TCASE
        xor     ecx, ecx                ; no bytes, but a length of 1
        mov     edx, 1
        call    ir_const_str
TEND "string_constant_without_bytes", IRE_CONSTVAL

TCASE
        CONSTV  TY_INT, 7
        CALL3   ir_global_new, TY_INT, 0
        CALL3   ir_global_init, 0, 0
TEND "global_initialiser", IRE_OK

TCASE
        CONSTV  TY_BOOL, 1
        CALL3   ir_global_new, TY_INT, 0
        CALL3   ir_global_init, 0, 0
TEND "global_initialiser_type", IRE_TYPE

TCASE
        CALL3   ir_global_new, TY_INT, 0
        CALL3   ir_global_init, 0, 3
TEND "global_initialiser_missing", IRE_RANGE

; ---- aggregate parameters and results
; fn0: struct take(struct) returns its parameter; fn1: two struct locals and an
; Int local
%macro TAKE 0
        FUNC    [t_struct]
        CALL3   ir_func_param, 0, [t_struct]
        FUNC    TY_VOID
        CALL2   ir_body_begin, 0
        call    ir_block_new
        INS     IROP_ADDR, [t_ptr]      ; %0
        OPN     IRK_LOCAL, 0
        INS     IROP_RET, TY_VOID
        OPN     IRK_VALUE, 0
        CALL2   ir_body_begin, 1
        call    ir_block_new
        LOCAL   [t_struct]
        LOCAL   [t_struct]
        LOCAL   TY_INT
        INS     IROP_CALL, TY_VOID      ; %2
        OPN     IRK_FUNC, 0
%endmacro
TCASE
        TAKE
        OPN     IRK_LOCAL, 0
        OPN     IRK_LOCAL, 1
        RETV
TEND "aggregate_call_and_return", IRE_OK
TCASE
        TAKE
        OPN     IRK_LOCAL, 1
        RETV
TEND "aggregate_call_without_result_place", IRE_ARGS
TCASE
        TAKE
        OPN     IRK_LOCAL, 2            ; an Int cannot receive the struct
        OPN     IRK_LOCAL, 1
        RETV
TEND "aggregate_call_result_type", IRE_OPTYPE
TCASE
        TAKE
        OPN     IRK_LOCAL, 0
        OPN     IRK_LOCAL, 2
        RETV
TEND "aggregate_argument_type", IRE_OPTYPE
TCASE
        TAKE
        OPN     IRK_LOCAL, 0
        OPN     IRK_VALUE, 0
        RETV
TEND "aggregate_argument_not_a_local", IRE_OPKIND

TCASE
        FUNC    [t_struct]
        CALL2   ir_body_begin, 0
        call    ir_block_new
        LOCAL   [t_array]
        INS     IROP_ADDR, [t_parr]
        OPN     IRK_LOCAL, 0
        INS     IROP_RET, TY_VOID
        OPN     IRK_VALUE, 0
TEND "aggregate_return_pointer_type", IRE_RETTYPE

BAD1 "itof_result_not_float", IRE_RESULT, IROP_ITOF, TY_INT, 2
TCASE
        PLACES
        INS     IROP_LOAD, [t_pint]     ; %3
        OPN     IRK_LOCAL, 3
        INS     IROP_LDIND, TY_BOOL
        OPN     IRK_VALUE, 3
        RETV
TEND "ldind_wrong_result", IRE_RESULT
BAD1 "zero_with_a_result", IRE_RESULT, IROP_ZERO, TY_INT, 0
BAD2 "stind_with_a_result", IRE_RESULT, IROP_STIND, TY_INT, 0, 2
BAD2 "copy_with_a_result", IRE_RESULT, IROP_COPY, TY_INT, 0, 0
BAD2 "index_of_an_int", IRE_OPTYPE, IROP_INDEX, [t_pint], 2, 2

TCASE
        CONSTV  TY_INT, 0
        PLACES
        INS     IROP_ADDR, [t_pint]
        OPN     IRK_CONST, 0
        RETV
TEND "addr_of_a_constant", IRE_OPKIND

TCASE
        CONSTV  TY_INT, 0
        PLACES
        INS     IROP_FIELD, [t_pint]
        OPN     IRK_VALUE, 1            ; a pointer to an array
        OPN     IRK_CONST, 0
        RETV
TEND "field_of_an_array", IRE_OPTYPE

TCASE
        PLACES
        INS     IROP_PRINT, TY_VOID
        OPN     IRK_VALUE, 2
        RETV
TEND "print_mode_not_constant", IRE_OPKIND
        lea     rcx, [s_done]
        call    print
        mov     ecx, [failures]
        call    ExitProcess

section .rdata
n_empty_module: db "empty_module", 0
n_return_42: db "return_42", 0
n_void_function: db "void_function", 0
n_multiple_instructions_value_refs: db "multiple_instructions_value_refs", 0
n_float_arithmetic: db "float_arithmetic", 0
n_local_store_load: db "local_store_load", 0
n_global_store_load: db "global_store_load", 0
n_parameters_are_locals: db "parameters_are_locals", 0
n_loop_with_branches: db "loop_with_branches", 0
n_forward_call: db "forward_call", 0
n_void_call: db "void_call", 0
n_aggregate_and_pointer_locals: db "aggregate_and_pointer_locals", 0
n_pointer_compare_null: db "pointer_compare_null", 0
n_invalid_block_reference: db "invalid_block_reference", 0
n_invalid_cbr_false_target: db "invalid_cbr_false_target", 0
n_value_refers_to_itself: db "value_refers_to_itself", 0
n_value_from_other_block: db "value_from_other_block", 0
n_value_of_void_instruction: db "value_of_void_instruction", 0
n_invalid_const_index: db "invalid_const_index", 0
n_invalid_local_index: db "invalid_local_index", 0
n_invalid_global_index: db "invalid_global_index", 0
n_invalid_function_reference: db "invalid_function_reference", 0
n_invalid_operand_kind: db "invalid_operand_kind", 0
n_block_where_value_expected: db "block_where_value_expected", 0
n_constant_as_place: db "constant_as_place", 0
n_invalid_type_unregistered: db "invalid_type_unregistered", 0
n_invalid_type_huge: db "invalid_type_huge", 0
n_invalid_type_any: db "invalid_type_any", 0
n_void_local: db "void_local", 0
n_invalid_signature_type: db "invalid_signature_type", 0
n_aggregate_return_of_no_value: db "aggregate_return_of_no_value", 0
n_aggregate_load_rejected: db "aggregate_load_rejected", 0
n_mixed_operand_types: db "mixed_operand_types", 0
n_arithmetic_on_bool: db "arithmetic_on_bool", 0
n_ordering_on_bool: db "ordering_on_bool", 0
n_compare_typed_int: db "compare_typed_int", 0
n_garbage_result_type: db "garbage_result_type", 0
n_condition_not_bool: db "condition_not_bool", 0
n_store_wrong_type: db "store_wrong_type", 0
n_store_to_const_global: db "store_to_const_global", 0
n_bool_constant_two: db "bool_constant_two", 0
n_char_constant_256: db "char_constant_256", 0
n_string_constant_deferred: db "string_constant_deferred", 0
n_nonnull_pointer_constant: db "nonnull_pointer_constant", 0
n_return_type_mismatch: db "return_type_mismatch", 0
n_void_returns_value: db "void_returns_value", 0
n_int_returns_nothing: db "int_returns_nothing", 0
n_call_argument_count: db "call_argument_count", 0
n_call_argument_type: db "call_argument_type", 0
n_call_result_type: db "call_result_type", 0
n_invalid_opcode_zero: db "invalid_opcode_zero", 0
n_invalid_opcode_high: db "invalid_opcode_high", 0
n_operand_count_low: db "operand_count_low", 0
n_operand_count_high: db "operand_count_high", 0
n_return_two_values: db "return_two_values", 0
n_missing_terminator: db "missing_terminator", 0
n_empty_block: db "empty_block", 0
n_terminator_inside_block: db "terminator_inside_block", 0
n_function_without_blocks: db "function_without_blocks", 0
n_function_without_body: db "function_without_body", 0
n_count_over_capacity: db "count_over_capacity", 0
n_count_all_ones: db "count_all_ones", 0
n_orphan_instruction: db "orphan_instruction", 0
n_block_run_too_long: db "block_run_too_long", 0
n_block_run_wrong_start: db "block_run_wrong_start", 0
n_block_wrong_owner: db "block_wrong_owner", 0
n_operand_run_too_long: db "operand_run_too_long", 0
n_local_run_too_long: db "local_run_too_long", 0
n_block_count_too_long: db "block_count_too_long", 0
n_parameter_count_corrupt: db "parameter_count_corrupt", 0
n_instruction_outside_block: db "instruction_outside_block", 0
n_operand_without_instruction: db "operand_without_instruction", 0
n_local_without_body: db "local_without_body", 0
n_bodies_out_of_order: db "bodies_out_of_order", 0
n_parameter_after_body: db "parameter_after_body", 0
n_limit_functions: db "limit_functions", 0
n_limit_parameters: db "limit_parameters", 0
n_limit_globals: db "limit_globals", 0
n_limit_constants: db "limit_constants", 0
n_limit_locals_per_function: db "limit_locals_per_function", 0
n_limit_locals_total: db "limit_locals_total", 0
n_limit_blocks: db "limit_blocks", 0
n_limit_instructions: db "limit_instructions", 0
n_limit_operands: db "limit_operands", 0
n_largest_valid_module: db "largest_valid_module", 0
n_reset_clears_failure_and_contents: db "reset_clears_failure_and_contents", 0
n_first_failure_is_kept: db "first_failure_is_kept", 0
n_verify_is_repeatable: db "verify_is_repeatable", 0
