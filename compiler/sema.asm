; ============================================================================
;  compiler/sema.asm -- symbol tables, scopes, type checking, AST annotation
;
;  Annotates nodes with NA_TTYPE / NA_SLOT / NA_FLAGS / NA_E so the backend
;  never has to perform a lookup again.
; ============================================================================

default rel
bits 64
%include "astra.inc"

global sm_errs
global sm_nfunc
global sm_main
global sm_locals
global sm_nlocal
global sm_nslot
global sm_curfn
global sm_fns
global sema_run
global sm_lookup_fn
global sm_lookup_local
global sm_lookup_global
global type_name
global types_assignable

%define FN_SIZE     64
%define GLOB_SIZE   48
%define LOC_SIZE    48

%define L_NAME      0
%define L_NLEN      8
%define L_TYPE      16
%define L_SLOT      20
%define L_FLAGS     24
%define L_LINE      28
%define L_NODE      32
%define L_USED      40

%define G_NAME      0
%define G_NLEN      8
%define G_TYPE      16
%define G_FLAGS     20
%define G_NODE      24
%define G_USED      32

%define F_NAME      0
%define F_NLEN      8
%define F_NODE      16
%define F_RET       24
%define F_NPARAM    28
%define F_PTYPES    32
%define F_FLAGS     48

section .data
align 8
sm_errs:    dq 0
sm_nfunc:   dq 0
sm_main:    dq 0
sm_nlocal:  dq 0
sm_nslot:   dq 0
sm_curfn:   dq 0
sm_fns:     dq 0
sm_globals: dq 0
sm_nglobal: dq 0
sm_loopdepth: dd 0
sm_maxlocal: dq 0
sm_fields_full: dd 0
sm_paramcount: dd 0
sm_structs:  dq 0
sm_nstruct:  dq 0
sm_fields:   dq 0
sm_nfield:   dq 0
sm_n2s:      dq 0
sm_nnameid:  dq 0

section .bss
sm_locals:  resb 64*512

section .rdata
tn_int:     db "Int", 0
tn_float:   db "Float", 0
tn_bool:    db "Bool", 0
tn_string:  db "String", 0
tn_char:    db "Char", 0
tn_void:    db "Void", 0
tn_any:     db "AnyType", 0
tn_err:     db "error", 0
tn_struct:  db "struct", 0
tn_array:   db "array", 0
tn_unknown: db "unknown", 0

tx_expected:    db " expected ", 0
tx_found:       db ", found ", 0
tx_unknown_pre: db "unknown type name '", 0
tx_quote:       db "'", 0

t_undef: db "not found in this scope", 0
t_unused:       db "prefix the name with '_' if it is intentional", 0
t_toomany: db "the backend supports at most 4 parameters", 0
t_anytype: db "AnyType needs runtime type info (planned: stage 3)", 0
t_assign_const: db "constants cannot be reassigned", 0
t_redecl: db "a variable with this name already exists in this scope", 0
t_member: db "field and method access needs classes/structs (planned: stage 4)", 0
t_argcount: db "argument count does not match the declaration", 0
t_ret: db "returned value does not match the declared return type", 0
t_cond:         db "conditions must be Bool", 0
t_nomain:       db "every program needs 'process main()'", 0
t_break_out:    db "move it inside a while or for loop", 0
t_many_structs: db "more than 64 structs", 0
t_many_fields:  db "more than 256 struct fields in total", 0
t_type_big:     db "a type cannot be larger than 16 MiB", 0
t_table_full:   db "too many distinct types (the type table holds 256)", 0
t_body_decl:    db "a declaration needs a { } block here", 0
t_not_callable: db "only a function name or io.print can be called", 0
t_not_lvalue:   db "this expression cannot be assigned", 0
t_frame:        db "this function needs more than 3904 bytes of locals", 0
t_dup_struct:   db "a struct with this name already exists", 0
t_dup_field:    db "a field with this name already exists", 0
t_rec_struct:   db "this struct would contain itself", 0
t_unknown_type: db "unknown type name", 0
t_no_field:     db "this struct has no such field", 0
t_not_struct:   db "field access needs a struct value", 0
t_agg_param:    db "struct and array parameters are not supported yet", 0
t_agg_ret:      db "struct and array return types are not supported yet", 0
t_agg_temp:     db "a struct value must be read from a variable or field", 0
t_op_type:      db "this operator is not defined for this type", 0
t_glob_lit:     db "a global initialiser must be a literal", 0
t_glob_struct:  db "global struct initialisers are not supported yet", 0
t_arr_init:     db "array initialisers are not supported yet", 0
t_arr_assign:   db "a whole array cannot be assigned", 0
t_not_array:    db "indexing needs an array", 0
t_index_type:   db "the index must be an Int", 0
t_index_range:  db "index out of bounds", 0
t_agg_print:    db "this value cannot be printed", 0

extern ps_names
extern ps_nnames

section .text

; ---------------------------------------------------------------------------
; type_name(eax = type) -> rax = ptr, rdx = length
; ---------------------------------------------------------------------------
type_name:
        cmp     eax, TY_INT
        je      .int
        cmp     eax, TY_FLOAT
        je      .float
        cmp     eax, TY_BOOL
        je      .bool
        cmp     eax, TY_STRING
        je      .string
        cmp     eax, TY_CHAR
        je      .char
        cmp     eax, TY_VOID
        je      .void
        cmp     eax, TY_ANY
        je      .any
        cmp     eax, TY_ERROR
        je      .err
        sub     rsp, 40
        mov     ecx, eax
        call    ty_kind
        add     rsp, 40
        cmp     eax, TY_STRUCT
        je      .struct
        cmp     eax, TY_ARRAY
        je      .array
        lea     rax, [rel tn_unknown]
        mov     rdx, 7
        ret
.int:
        lea     rax, [rel tn_int]
        mov     rdx, 3
        ret
.float:
        lea     rax, [rel tn_float]
        mov     rdx, 5
        ret
.bool:
        lea     rax, [rel tn_bool]
        mov     rdx, 4
        ret
.string:
        lea     rax, [rel tn_string]
        mov     rdx, 6
        ret
.char:
        lea     rax, [rel tn_char]
        mov     rdx, 4
        ret
.void:
        lea     rax, [rel tn_void]
        mov     rdx, 4
        ret
.any:
        lea     rax, [rel tn_any]
        mov     rdx, 7
        ret
.struct:
        lea     rax, [rel tn_struct]
        mov     rdx, 6
        ret
.array:
        lea     rax, [rel tn_array]
        mov     rdx, 5
        ret
.err:
        lea     rax, [rel tn_err]
        mov     rdx, 5
        ret

; ---------------------------------------------------------------------------
; node_name(rcx = node) -> rax = text ptr, rdx = length
; ---------------------------------------------------------------------------
node_name:
        mov     edx, [rcx+NA_LEN]
        cmp     dword [rcx+NA_KIND], N_FN
        je      .fn
        mov     rax, [rcx+NA_B]
        test    rax, rax
        jz      .none
        ret
.fn:
        mov     rax, [rcx+NA_A]
        test    rax, rax
        jz      .none
        ret
.none:
        xor     eax, eax
        xor     edx, edx
        ret

; ---------------------------------------------------------------------------
; str_len(rcx) -> rax
; ---------------------------------------------------------------------------
slen:
        xor     eax, eax
.l:
        cmp     byte [rcx+rax], 0
        je      .d
        inc     rax
        jmp     .l
.d:
        ret

; ---------------------------------------------------------------------------
; sm_slot_bytes(eax = size) -> eax = base offset of the reserved object
;   Offsets count down from rbp; the object lives at [rbp-offset].
;   Every object is 8-byte aligned. At least 8 bytes are always reserved.
; ---------------------------------------------------------------------------
sm_slot_bytes:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        ; SIGNED compare: an unresolved size is -1, and unsigned 'jae' would
        ; treat it as 0xFFFFFFFF, round it to zero bytes and hand out a
        ; [rbp-0] slot that overwrites the saved frame pointer.
        cmp     eax, 8
        jge     .have
        mov     eax, 8
.have:
        add     eax, 7
        and     eax, -8
        mov     [rbp-8], eax
        mov     ecx, [sm_nslot]
        add     ecx, eax
        mov     [sm_nslot], ecx
        mov     eax, [sm_nslot]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_track_max() -- remember the high-water mark of local slots, so unused
; variable warnings can still see locals after their block was popped.
; ---------------------------------------------------------------------------
sm_track_max:
        mov     rax, [sm_nlocal]
        cmp     rax, [sm_maxlocal]
        jbe     .done
        mov     [sm_maxlocal], rax
.done:
        ret

; ---------------------------------------------------------------------------
; sm_lookup_local(rcx = name, rdx = len) -> rax = entry or 0
; ---------------------------------------------------------------------------
sm_lookup_local:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     [rbp-32], rdx
        xor     rbx, rbx
        mov     r12, [sm_nlocal]
.l:
        cmp     rbx, r12
        jae     .none
        imul    rax, rbx, LOC_SIZE
        lea     rdi, [rel sm_locals]
        add     rdi, rax
        mov     [rbp-40], rdi
        mov     rax, [rdi+L_NLEN]
        cmp     rax, [rbp-32]
        jne     .next
        mov     rcx, [rdi+L_NAME]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        test    r8, r8
        jz      .hit
.cmp_loop:
        mov     al, [rcx]
        cmp     al, [rdx]
        jne     .next
        inc     rcx
        inc     rdx
        dec     r8
        jnz     .cmp_loop
.hit:
        mov     rax, [rbp-40]
        jmp     .out
.next:
        inc     rbx
        jmp     .l
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_lookup_global(rcx = name, rdx = len) -> rax
; ---------------------------------------------------------------------------
sm_lookup_global:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     [rbp-32], rdx
        xor     rbx, rbx
        mov     r12, [sm_nglobal]
        test    r12, r12
        jz      .none
.l:
        cmp     rbx, r12
        jae     .none
        imul    rax, rbx, GLOB_SIZE
        add     rax, [sm_globals]
        mov     [rbp-40], rax
        mov     rcx, [rax+G_NLEN]
        cmp     rcx, [rbp-32]
        jne     .next
        mov     rcx, [rax+G_NAME]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     rax, [rbp-40]
        jmp     .out
.next:
        inc     rbx
        jmp     .l
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_lookup_fn(rcx = name, rdx = len) -> rax
; ---------------------------------------------------------------------------
sm_lookup_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     [rbp-32], rdx
        xor     rbx, rbx
        mov     r12, [sm_nfunc]
.l:
        cmp     rbx, r12
        jae     .none
        imul    rax, rbx, FN_SIZE
        add     rax, [sm_fns]
        mov     [rbp-40], rax
        mov     rcx, [rax+F_NLEN]
        cmp     rcx, [rbp-32]
        jne     .next
        mov     rcx, [rax+F_NAME]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     rax, [rbp-40]
        jmp     .out
.next:
        inc     rbx
        jmp     .l
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; tail_type(ecx = expected, edx = found) -> dg_tail " expected X, found Y"
; ---------------------------------------------------------------------------
tail_type:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        call    b2_reset
        lea     rcx, [rel tx_expected]
        call    b2_cstr
        mov     eax, [rbp-8]
        call    type_name
        mov     rcx, rax
        call    b2_puts
        lea     rcx, [rel tx_found]
        call    b2_cstr
        mov     eax, [rbp-16]
        call    type_name
        mov     rcx, rax
        call    b2_puts
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    diag_set_tail
        leave
        ret

; ---------------------------------------------------------------------------
; tail_str(rcx = NUL-terminated static string)
; ---------------------------------------------------------------------------
tail_str:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    slen
        mov     rdx, rax
        mov     rcx, [rbp-8]
        call    diag_set_tail
        leave
        ret

; ---------------------------------------------------------------------------
; err_node(rcx = node, edx = code)
; ---------------------------------------------------------------------------
err_node:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     rax, [rbp-8]
        mov     r10d, [rax+NA_LINE]
        mov     r11d, [rax+NA_COL]
        mov     eax, [rax+NA_SPAN]
        test    eax, eax
        jnz     .have_span
        mov     eax, 1
.have_span:
        mov     [rbp-24], eax
        mov     ecx, [rbp-16]
        mov     edx, r10d
        mov     r8d, r11d
        mov     r9d, [rbp-24]
        call    diag_error
        inc     qword [sm_errs]
        leave
        ret

; ---------------------------------------------------------------------------
; warn_node(rcx = node, edx = code)
; ---------------------------------------------------------------------------
warn_node:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     rax, [rbp-8]
        mov     r10d, [rax+NA_LINE]
        mov     r11d, [rax+NA_COL]
        mov     eax, [rax+NA_SPAN]
        test    eax, eax
        jnz     .wspan
        mov     eax, 1
.wspan:
        mov     [rbp-24], eax
        mov     ecx, [rbp-16]
        mov     edx, r10d
        mov     r8d, r11d
        mov     r9d, [rbp-24]
        call    diag_warn_at
        leave
        ret

; ---------------------------------------------------------------------------
; sema_run(rcx = program node) -> rax = error count
; ---------------------------------------------------------------------------
sema_run:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 160
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     qword [sm_errs], 0
        mov     qword [sm_nfunc], 0
        mov     qword [sm_nlocal], 0
        mov     qword [sm_nslot], 0
        mov     qword [sm_main], 0
        mov     qword [sm_nglobal], 0
        mov     [rbp-32], rcx

        mov     rcx, FN_SIZE*256
        call    arena_alloc
        mov     [sm_fns], rax
        mov     rcx, GLOB_SIZE*256
        call    arena_alloc
        mov     [sm_globals], rax

        mov     rcx, FN_SIZE*256
        call    arena_alloc
        mov     [sm_structs], rax
        mov     rcx, 256*32
        call    arena_alloc
        mov     [sm_fields], rax
        mov     rcx, 64*8
        call    arena_alloc
        mov     [sm_n2s], rax
        mov     qword [sm_nstruct], 0
        mov     qword [sm_nfield], 0
        mov     dword [sm_fields_full], 0
        mov     rcx, [rbp-32]
        mov     rcx, [rcx+NA_A]
        call    sm_collect_structs
        call    sm_resolve_structs
        mov     rcx, [rbp-32]
        mov     rcx, [rcx+NA_A]
        call    sm_check_structs

        mov     r12, [rbp-32]
        mov     r12, [r12+NA_A]
.pass1:
        test    r12, r12
        jz      .pass1_done
        mov     eax, [r12+NA_KIND]
        cmp     eax, N_FN
        je      .p1_fn
        cmp     eax, N_VARDECL
        je      .p1_glob
        jmp     .p1_next
.p1_fn:
        mov     rcx, r12
        call    node_name
        mov     rcx, rax
        call    sm_lookup_fn
        test    rax, rax
        jz      .p1_fn_new
        lea     rcx, [rel t_redecl]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_REDECL
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .p1_next
.p1_fn_new:
        mov     rax, [sm_nfunc]
        imul    rax, FN_SIZE
        add     rax, [sm_fns]
        mov     [rbp-56], rax
        mov     rcx, r12
        call    node_name
        mov     rcx, [rbp-56]
        mov     [rcx+F_NAME], rax
        mov     [rcx+F_NLEN], rdx
        mov     [rcx+F_NODE], r12
        mov     eax, [r12+NA_D]
        mov     [rcx+F_RET], eax
        mov     rdx, rcx
        ; params
        mov     rcx, [r12+NA_B]
        xor     r13d, r13d
        mov     dword [sm_paramcount], 0
.p1_param:
        test    rcx, rcx
        jz      .p1_param_done
        inc     dword [sm_paramcount]
        ; F_PTYPES is four slots (32 bytes) followed by F_FLAGS at +48; record
        ; only what fits. sm_paramcount carries the true count for E0200.
        cmp     r13d, 4
        jae     .p1_param_skip
        mov     eax, [rcx+NA_TTYPE]
        mov     [rdx+F_PTYPES+r13*4], eax
        inc     r13d
.p1_param_skip:
        mov     rcx, [rcx+NA_NEXT]
        jmp     .p1_param
.p1_param_done:
        mov     rdx, [rbp-56]
        mov     eax, [sm_paramcount]
        mov     [rdx+F_NPARAM], eax
        cmp     eax, 4
        jbe     .p1_counted
        lea     rcx, [rel t_toomany]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_TOOMANY
        call    err_node
        mov     rdi, [rbp-40]
.p1_counted:
        inc     qword [sm_nfunc]
        ; main?
        cmp     dword [r12+NA_LEN], 4
        jne     .p1_next
        mov     rax, [r12+NA_A]
        cmp     byte [rax], 'm'
        jne     .p1_next
        cmp     byte [rax+1], 'a'
        jne     .p1_next
        cmp     byte [rax+2], 'i'
        jne     .p1_next
        cmp     byte [rax+3], 'n'
        jne     .p1_next
        mov     [sm_main], r12
        jmp     .p1_next
.p1_glob:
        mov     rcx, r12
        call    node_name
        mov     rcx, rax
        call    sm_lookup_global
        test    rax, rax
        jz      .p1_glob_new
        lea     rcx, [rel t_redecl]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_REDECL
        call    err_node
        jmp     .p1_next
.p1_glob_new:
        mov     rcx, r12
        call    sm_check_global
        mov     rax, [sm_nglobal]
        imul    rax, GLOB_SIZE
        add     rax, [sm_globals]
        mov     [rbp-64], rax
        mov     rcx, r12
        call    node_name
        mov     rcx, [rbp-64]
        mov     [rcx+G_NAME], rax
        mov     [rcx+G_NLEN], rdx
        mov     eax, [r12+NA_TTYPE]
        mov     [rcx+G_TYPE], eax
        mov     eax, [r12+NA_FLAGS]
        mov     [rcx+G_FLAGS], eax
        mov     [rcx+G_NODE], r12
        inc     qword [sm_nglobal]
.p1_next:
        mov     r12, [r12+NA_NEXT]
        jmp     .pass1
.pass1_done:
        cmp     qword [sm_main], 0
        jne     .have_main
        lea     rcx, [rel t_nomain]
        call    tail_str
        mov     ecx, E_NOMAIN
        mov     edx, 1
        mov     r8d, 1
        mov     r9d, 1
        call    diag_error
        inc     qword [sm_errs]
.have_main:
        mov     r12, [rbp-32]
        mov     r12, [r12+NA_A]
.pass2:
        test    r12, r12
        jz      .pass2_done
        cmp     dword [r12+NA_KIND], N_FN
        jne     .p2_next
        mov     rcx, r12
        call    check_fn
.p2_next:
        mov     r12, [r12+NA_NEXT]
        jmp     .pass2
.pass2_done:
        ; a type created during checking must not be lost silently either
        cmp     dword [ty_overflow], 1
        jne     .types_ok
        mov     dword [ty_overflow], 2
        lea     rcx, [rel t_table_full]
        call    tail_str
        mov     ecx, E_LIMIT
        mov     edx, 1
        mov     r8d, 1
        mov     r9d, 1
        call    diag_error
        inc     qword [sm_errs]
.types_ok:
        mov     rax, [sm_errs]
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ===========================================================================
; struct table
;   struct entry (32 bytes): +0 name ptr, +8 name len, +16 size (-1 = unknown),
;                            +24 first field index (i32) / +28 field count (i32)
;   field  entry (32 bytes): +0 name ptr, +8 name len, +16 type idx, +24 offset
; ===========================================================================
%define ST_SIZE     32
%define FLD_SIZE    32
%define MAX_STRUCT  64
%define MAX_FIELDS  256

sm_struct_at:
        ; ecx = struct id -> rax = entry
        mov     eax, ecx
        shl     rax, 5
        add     rax, [sm_structs]
        ret

sm_field_at:
        ; ecx = field index -> rax = entry
        mov     eax, ecx
        shl     rax, 5
        add     rax, [sm_fields]
        ret

sm_find_struct:
        ; rcx = name ptr, rdx = len -> rax = struct id or -1
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     [rbp-32], rdx
        xor     ebx, ebx
.loop:
        cmp     rbx, [sm_nstruct]
        jae     .none
        mov     ecx, ebx
        call    sm_struct_at
        mov     r12, rax
        mov     rax, [r12+8]
        cmp     rax, [rbp-32]
        jne     .next
        mov     rcx, [r12]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     rax, rbx
        jmp     .out
.next:
        inc     ebx
        jmp     .loop
.none:
        mov     rax, -1
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_collect_structs(rcx = first declaration)
;   Registers every N_STRUCT: name, fields (type index, no offsets yet).
; ---------------------------------------------------------------------------
sm_collect_structs:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     r12, rcx
.loop:
        test    r12, r12
        jz      .done
        cmp     dword [r12+NA_KIND], N_STRUCT
        jne     .next
        mov     rax, [r12+NA_B]
        mov     [rbp-32], rax
        mov     eax, [r12+NA_LEN]
        mov     [rbp-40], rax
        mov     rcx, [r12+NA_B]
        mov     edx, [r12+NA_LEN]
        call    sm_find_struct
        cmp     rax, -1
        jne     .dup
        mov     rax, [sm_nstruct]
        cmp     rax, MAX_STRUCT
        jae     .too_many_structs
        mov     ecx, eax
        call    sm_struct_at
        mov     r13, rax
        mov     rax, [rbp-32]
        mov     [r13], rax
        mov     rax, [rbp-40]
        mov     [r13+8], rax
        mov     qword [r13+16], -1        ; size unknown
        mov     eax, [sm_nfield]
        mov     [r13+24], eax
        mov     dword [r13+28], 0
        ; copy fields
        mov     rbx, [r12+NA_C]
.fld:
        test    rbx, rbx
        jz      .fld_done
        ; --- duplicate field name? Look among the fields already accepted for
        ; this struct (id = sm_nstruct, incremented only at .fld_done; +28 is
        ; the count of stored fields, so the lookup sees exactly those).
        mov     ecx, [sm_nstruct]
        mov     rdx, [rbx+NA_B]
        mov     r8d, [rbx+NA_LEN]
        call    sm_field_lookup
        test    rax, rax
        jz      .fld_store
        lea     rcx, [rel t_dup_field]
        call    tail_str
        mov     rcx, rbx                  ; caret on the duplicate field name
        mov     edx, E_REDEF_STRUCT
        call    err_node
        jmp     .fld_next                 ; skip the store: keep count/offsets clean
.fld_store:
        mov     eax, [sm_nfield]
        cmp     eax, MAX_FIELDS
        jae     .too_many_fields
        mov     ecx, eax
        call    sm_field_at
        mov     [rbp-48], rax
        mov     rcx, [rbx+NA_B]
        mov     [rax], rcx
        mov     ecx, [rbx+NA_LEN]
        mov     [rax+8], rcx
        mov     ecx, [rbx+NA_TTYPE]
        mov     [rax+16], ecx
        mov     qword [rax+24], 0
        inc     qword [sm_nfield]
        inc     dword [r13+28]
.fld_next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .fld
.fld_done:
        inc     qword [sm_nstruct]
        jmp     .next
.too_many_fields:
        cmp     dword [sm_fields_full], 0
        jne     .fld_done
        mov     dword [sm_fields_full], 1
        lea     rcx, [rel t_many_fields]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_LIMIT
        call    err_node
        jmp     .fld_done
.too_many_structs:
        lea     rcx, [rel t_many_structs]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_node
        jmp     .done
.dup:
        lea     rcx, [rel t_dup_struct]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_REDEF_STRUCT
        call    err_node
.next:
        mov     r12, [r12+NA_NEXT]
        jmp     .loop
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_pending_size(ecx = type index) -> rax = byte size, or -1 while unknown
;   Used before TY_NAMED entries are rewritten: the size cached on an array
;   type is stale (0) when its element is a struct that is not sized yet.
; ---------------------------------------------------------------------------
sm_pending_size:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        call    ty_kind
        cmp     eax, TY_NAMED
        je      .named
        cmp     eax, TY_ARRAY
        je      .array
        mov     ecx, [rbp-8]
        call    ty_size
        leave
        ret
.named:
        mov     ecx, [rbp-8]
        call    ty_sid
        cmp     eax, 64
        jae     .unknown
        mov     rdx, [sm_n2s]
        mov     rax, [rdx+rax*8]
        cmp     rax, -1
        je      .unknown
        mov     ecx, eax
        call    sm_struct_at
        mov     rax, [rax+16]
        leave
        ret
.array:
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        call    sm_pending_size
        cmp     rax, -1
        je      .unknown
        mov     [rbp-16], rax
        mov     ecx, [rbp-8]
        call    ty_len
        imul    rax, [rbp-16]
        cmp     rax, TY_MAX_BYTES
        jbe     .done
        mov     eax, TY_MAX_BYTES+8
.done:
        leave
        ret
.unknown:
        mov     rax, -1
        leave
        ret

; ---------------------------------------------------------------------------
; sm_resolve_structs()
;   1. map parser name ids -> struct ids
;   2. fixed point over struct sizes (nested structs may be declared later)
;   3. rewrite TY_NAMED entries into TY_STRUCT, recompute array sizes
;   4. assign field offsets
; ---------------------------------------------------------------------------
sm_resolve_structs:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13

        ; --- 1. name id -> struct id
        xor     ebx, ebx
.map:
        cmp     ebx, [ps_nnames]
        jae     .map_done
        mov     eax, ebx
        shl     rax, 4
        lea     rcx, [rel ps_names]
        mov     rcx, [rcx+rax]
        lea     rdx, [rel ps_names]
        mov     rdx, [rdx+rax+8]
        call    sm_find_struct
        mov     ecx, ebx
        mov     rdx, [sm_n2s]
        mov     [rdx+rcx*8], rax
        inc     ebx
        jmp     .map
.map_done:

        ; --- 2/3. fixed point, at most 8 rounds
        mov     dword [rbp-32], 0
.round:
        inc     dword [rbp-32]
        cmp     dword [rbp-32], MAX_STRUCT+1
        ja      .rounds_done
        mov     dword [rbp-36], 0          ; progress flag
        xor     ebx, ebx
.st_loop:
        cmp     rbx, [sm_nstruct]
        jae     .st_done
        mov     ecx, ebx
        call    sm_struct_at
        mov     r12, rax
        cmp     qword [r12+16], -1
        jne     .st_next                   ; already sized
        ; all fields known?
        mov     eax, [r12+24]
        mov     [rbp-40], eax              ; field cursor
        mov     eax, [r12+28]
        mov     [rbp-44], eax              ; fields left
        xor     r13, r13                   ; byte size
.f_loop:
        cmp     dword [rbp-44], 0
        jle     .f_all_known
        mov     ecx, [rbp-40]
        call    sm_field_at
        mov     rax, [rax+16]              ; field type index
        mov     ecx, eax
        call    sm_pending_size
        cmp     rax, -1
        je      .defer_field               ; nested struct not sized yet
        mov     rcx, rax
        add     r13, 7
        and     r13, -8
        mov     rax, rcx
        add     rax, 7
        and     rax, -8
        add     r13, rax
        inc     dword [rbp-40]
        dec     dword [rbp-44]
        jmp     .f_loop
.f_all_known:
        add     r13, 7
        and     r13, -8
        test    r13, r13
        jnz     .store_size
        mov     r13, 8
.store_size:
        cmp     r13, TY_MAX_BYTES
        jbe     .size_fits
        mov     r13, TY_MAX_BYTES+8        ; reported by sm_check_structs
.size_fits:
        mov     [r12+16], r13
        mov     dword [rbp-36], 1
.st_next:
        inc     ebx
        jmp     .st_loop
.st_done:
        cmp     dword [rbp-36], 0
        jne     .round
        jmp     .rounds_done                ; no progress: stop retrying
.defer_field:
        ; this struct needs another round; keep sizing the others
        jmp     .st_next
.defer:
.rounds_done:

        ; --- 4. rewrite named types, then recompute array sizes
        xor     ebx, ebx
.fix:
        cmp     ebx, [ps_nnames]
        jae     .fix_done
        mov     ecx, ebx
        mov     rdx, [sm_n2s]
        mov     rax, [rdx+rcx*8]
        cmp     rax, -1
        je      .fix_next
        mov     [rbp-56], eax
        mov     ecx, eax
        call    sm_struct_at
        mov     rdx, [rax+16]
        mov     ecx, ebx
        mov     r8, rdx
        mov     edx, [rbp-56]
        call    ty_fixup_named
.fix_next:
        inc     ebx
        jmp     .fix
.fix_done:
        call    ty_recount_arrays

        ; --- 5. field offsets
        xor     ebx, ebx
.off_loop:
        cmp     rbx, [sm_nstruct]
        jae     .off_done
        mov     ecx, ebx
        call    sm_struct_at
        mov     r12, rax
        xor     r13, r13
        mov     eax, [r12+24]
        mov     [rbp-40], eax
        mov     eax, [r12+28]
        mov     [rbp-44], eax
.of_field:
        cmp     dword [rbp-44], 0
        jle     .off_next
        mov     ecx, [rbp-40]
        call    sm_field_at
        mov     [rbp-64], rax
        add     r13, 7
        and     r13, -8
        mov     [rax+24], r13
        mov     ecx, [rax+16]
        call    ty_size
        add     rax, 7
        and     rax, -8
        add     r13, rax
        inc     dword [rbp-40]
        dec     dword [rbp-44]
        jmp     .of_field
.off_next:
        inc     ebx
        jmp     .off_loop
.off_done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_field_lookup(ecx = struct id, rdx = name, r8 = len) -> rax = field entry
; ---------------------------------------------------------------------------
sm_field_lookup:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-48], r13
        mov     [rbp-24], rdx
        mov     [rbp-32], r8
        mov     ecx, ecx
        call    sm_struct_at
        mov     r12, rax
        mov     ebx, [r12+24]
        mov     eax, [r12+28]
        mov     [rbp-40], eax
.loop:
        cmp     dword [rbp-40], 0
        jle     .none
        mov     ecx, ebx
        call    sm_field_at
        mov     r13, rax
        mov     rax, [r13+8]
        cmp     rax, [rbp-32]
        jne     .next
        mov     rcx, [r13]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     rax, r13
        jmp     .out
.next:
        inc     ebx
        dec     dword [rbp-40]
        jmp     .loop
.none:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-48]
        leave
        ret

; ---------------------------------------------------------------------------
; err_struct_name(rcx = N_STRUCT node, edx = code)
;   N_STRUCT's own NA_LINE/NA_COL snapshot the token after '}', but the name
;   token is still in NA_A/TK_*: report on the struct name itself.
; ---------------------------------------------------------------------------
err_struct_name:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], edx
        mov     rax, [rcx+NA_A]
        test    rax, rax
        jz      .fallback
        mov     r10d, [rax+TK_LINE]
        mov     r11d, [rax+TK_COL]
        mov     eax, [rax+TK_SLEN]
        test    eax, eax
        jnz     .span
        mov     eax, 1
.span:
        mov     [rbp-24], eax
        mov     ecx, [rbp-16]
        mov     edx, r10d
        mov     r8d, r11d
        mov     r9d, [rbp-24]
        call    diag_error
        inc     qword [sm_errs]
        leave
        ret
.fallback:
        mov     rcx, [rbp-8]
        mov     edx, [rbp-16]
        leave
        jmp     err_node

; ---------------------------------------------------------------------------
; sm_check_structs(rcx = first declaration)
;   Post-resolution struct validation, run right after sm_resolve_structs:
;     - a field type that is still TY_NAMED after the rewrite names nothing
;       known -> E0111 at the field node;
;     - a struct that can reach itself through inline fields is recursive
;       -> E0118 at the struct name.
;   AST-based on purpose: the caret needs NA_LINE/NA_COL/NA_SPAN and the
;   struct/field tables only store name/type/offset.
; ---------------------------------------------------------------------------
sm_check_structs:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     r12, rcx
.loop:
        test    r12, r12
        jz      .done
        cmp     dword [r12+NA_KIND], N_STRUCT
        jne     .next
        mov     rcx, [r12+NA_B]
        mov     edx, [r12+NA_LEN]
        call    sm_find_struct
        cmp     rax, -1
        je      .next
        mov     [rbp-48], rax             ; struct id
        ; --- unknown field types: walk the AST field nodes for their spans
        mov     rbx, [r12+NA_C]
.uf:
        test    rbx, rbx
        jz      .uf_done
        mov     ecx, [rbx+NA_TTYPE]
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jz      .uf_next
        mov     ecx, [rbx+NA_TTYPE]
        call    tail_unknown_type
        mov     rcx, rbx                  ; caret on the field name
        mov     edx, E_TYPE_NAME
        call    err_node
        jmp     .uf_step
.uf_next:
        mov     ecx, [rbx+NA_TTYPE]
        call    ty_too_big
        test    eax, eax
        jz      .uf_step
        lea     rcx, [rel t_type_big]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_LIMIT
        call    err_node
.uf_step:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .uf
.uf_done:
        mov     ecx, [rbp-48]
        call    sm_struct_at
        cmp     qword [rax+16], TY_MAX_BYTES  ; signed: -1 means unsized
        jle     .size_checked
        lea     rcx, [rel t_type_big]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_struct_name
.size_checked:
        ; --- recursion: walk the inline type graph for a path back to this
        ; struct. Not gated on size == -1: an array of the enclosing type can
        ; be sized from a stale element size, but it still contains itself.
        mov     ecx, [rbp-48]
        call    sm_struct_at
        mov     r13, rax
        mov     eax, [r13+24]
        mov     [rbp-52], eax             ; field cursor
        mov     eax, [r13+28]
        mov     [rbp-56], eax             ; fields left
.rc:
        cmp     dword [rbp-56], 0
        jle     .next
        mov     ecx, [rbp-52]
        call    sm_field_at
        mov     ecx, [rax+16]
        mov     edx, [rbp-48]
        xor     r8d, r8d
        call    sm_ty_reaches
        test    eax, eax
        jnz     .recursive
        inc     dword [rbp-52]
        dec     dword [rbp-56]
        jmp     .rc
.recursive:
        lea     rcx, [rel t_rec_struct]
        call    tail_str
        mov     rcx, r12                  ; caret on the struct name
        mov     edx, E_RECURSIVE
        call    err_struct_name
.next:
        mov     r12, [r12+NA_NEXT]
        jmp     .loop
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; ty_has_unknown(ecx = type index, r8d = depth) -> eax = 1 when an unresolved
;   TY_NAMED entry survives anywhere in the type. Arrays store their element
;   inline, so look through them; PTR is not followed (its target is a
;   separate object). TY_NAMED only survives sm_resolve_structs when the name
;   maps to no struct, so it is a precise signal.
; ---------------------------------------------------------------------------
ty_has_unknown:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-12], r8d
        cmp     r8d, 64
        jae     .no
        call    ty_kind
        cmp     eax, TY_NAMED
        je      .yes
        cmp     eax, TY_ARRAY
        jne     .no
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        mov     r8d, [rbp-12]
        inc     r8d
        call    ty_has_unknown
        jmp     .out
.yes:
        mov     eax, 1
        jmp     .out
.no:
        xor     eax, eax
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_ty_reaches(ecx = type index, edx = target struct id, r8d = depth) -> eax
;   1 when a struct stored inline (directly or through inline arrays) reaches
;   `target`, i.e. the target would contain itself. TY_PTR stops the walk:
;   a pointer to a struct inside that struct is legal. The depth bound keeps
;   termination independent of the field graph.
; ---------------------------------------------------------------------------
sm_ty_reaches:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], ecx             ; type index (dword!)
        mov     [rbp-36], edx             ; target struct id
        mov     [rbp-40], r8d             ; depth
        cmp     r8d, 256
        ja      .no
        call    ty_kind
        cmp     eax, TY_ARRAY
        je      .array
        cmp     eax, TY_STRUCT
        jne     .no                       ; primitives and TY_PTR stop here
        mov     ecx, [rbp-32]
        call    ty_sid
        mov     r13d, eax
        cmp     eax, [rbp-36]
        je      .yes
        mov     ecx, r13d
        call    sm_struct_at
        mov     r12, rax
        mov     eax, [r12+28]
        mov     [rbp-48], eax             ; fields left
        mov     eax, [r12+24]
        mov     [rbp-52], eax             ; field cursor
.fl:
        cmp     dword [rbp-48], 0
        jle     .no
        mov     ecx, [rbp-52]
        call    sm_field_at
        mov     ecx, [rax+16]
        mov     edx, [rbp-36]
        mov     r8d, [rbp-40]
        inc     r8d
        call    sm_ty_reaches
        test    eax, eax
        jnz     .yes
        inc     dword [rbp-52]
        dec     dword [rbp-48]
        jmp     .fl
.array:
        mov     ecx, [rbp-32]
        call    ty_elem
        mov     ecx, eax
        mov     edx, [rbp-36]
        mov     r8d, [rbp-40]
        inc     r8d
        call    sm_ty_reaches
        jmp     .out
.yes:
        mov     eax, 1
        jmp     .out
.no:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; tail_unknown_type(ecx = type index) -> dg_tail "unknown type name 'X'"
; ---------------------------------------------------------------------------
tail_unknown_type:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        ; an array of an unknown name: descend to the element
.descend:
        mov     ecx, [rbp-8]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .named
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     [rbp-8], eax
        jmp     .descend
.named:
        call    b2_reset
        lea     rcx, [rel tx_unknown_pre]
        call    b2_cstr
        mov     ecx, [rbp-8]
        call    ty_sid
        shl     rax, 4
        lea     rdx, [rel ps_names]
        add     rdx, rax
        mov     [rbp-16], rdx
        mov     rcx, [rdx]
        mov     rdx, [rdx+8]
        call    b2_puts
        lea     rcx, [rel tx_quote]
        call    b2_cstr
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    diag_set_tail
        leave
        ret

; ---------------------------------------------------------------------------
; sm_is_agg(ecx = type index) -> eax = 1 for a struct or array
; ---------------------------------------------------------------------------
sm_is_agg:
        sub     rsp, 40
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .yes
        cmp     eax, TY_ARRAY
        je      .yes
        xor     eax, eax
        add     rsp, 40
        ret
.yes:
        mov     eax, 1
        add     rsp, 40
        ret

; ---------------------------------------------------------------------------
; sm_require_place(rcx = struct-valued expression)
;   The backend copies structs by address, so the source must have one: a
;   variable, or a field chain rooted at a variable. Anything else (e.g. the
;   result of an assignment) has no address and would copy from a wild pointer.
;   N_CALL is let through: a struct return type is already E0202 at the
;   declaration, so a second error here would only be noise.
; ---------------------------------------------------------------------------
sm_require_place:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
.walk:
        cmp     dword [rcx+NA_KIND], N_INDEX
        je      .up
        cmp     dword [rcx+NA_KIND], N_MEMBER
        jne     .root
.up:
        mov     rcx, [rcx+NA_A]
        jmp     .walk
.root:
        cmp     dword [rcx+NA_KIND], N_IDENT
        je      .done
        cmp     dword [rcx+NA_KIND], N_CALL
        je      .done
        lea     rcx, [rel t_agg_temp]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_AGGVAL
        call    err_node
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_writable(rcx = assignment / ++ / -- target)
;   A constant stays constant through its fields.
; ---------------------------------------------------------------------------
sm_check_writable:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
.walk:
        cmp     dword [rcx+NA_KIND], N_INDEX
        je      .up
        cmp     dword [rcx+NA_KIND], N_MEMBER
        jne     .root
.up:
        mov     rcx, [rcx+NA_A]
        jmp     .walk
.root:
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .done
        test    dword [rcx+NA_FLAGS], FL_CONST
        jz      .done
        lea     rcx, [rel t_assign_const]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_CONST
        call    err_node
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_global(rcx = top-level N_VARDECL)
;   A global lives in .data, so its initialiser must be a literal (optionally
;   negated). The literal is folded here into its final bit pattern, so the
;   backend only ever sees a plain literal of the declared type.
; ---------------------------------------------------------------------------
sm_check_global:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     r12, rcx
        mov     ecx, [r12+NA_TTYPE]
        call    ty_too_big
        test    eax, eax
        jz      .size_fits
        lea     rcx, [rel t_type_big]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_node
        jmp     .done
.size_fits:
        mov     ecx, [r12+NA_TTYPE]
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jnz     .unknown
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_ANY
        je      .any
        mov     rbx, [r12+NA_C]
        test    rbx, rbx
        jz      .done
        mov     ecx, [r12+NA_TTYPE]
        call    sm_is_agg
        test    eax, eax
        jnz     .struct_init
        mov     dword [rbp-24], 0             ; negated?
        cmp     dword [rbx+NA_KIND], N_UNOP
        jne     .lit
        cmp     dword [rbx+NA_OP], TT_MINUS
        jne     .not_lit
        mov     rbx, [rbx+NA_A]
        mov     dword [rbp-24], 1
        cmp     dword [rbx+NA_KIND], N_INTLIT
        je      .typed
        cmp     dword [rbx+NA_KIND], N_FLOATLIT
        je      .typed
        jmp     .not_lit
.lit:
        mov     eax, [rbx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .typed
        cmp     eax, N_FLOATLIT
        je      .typed
        cmp     eax, N_BOOLLIT
        je      .typed
        cmp     eax, N_CHARLIT
        je      .typed
        cmp     eax, N_STRLIT
        je      .typed
        jmp     .not_lit
.typed:
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, [rbx+NA_TTYPE]
        call    types_assignable
        test    eax, eax
        jz      .mismatch
        cmp     dword [rbp-24], 0
        je      .widen
        cmp     dword [rbx+NA_KIND], N_FLOATLIT
        je      .neg_f
        neg     qword [rbx+NA_A]
        jmp     .widen
.neg_f:
        btc     qword [rbx+NA_A], 63
.widen:
        cmp     dword [r12+NA_TTYPE], TY_FLOAT
        jne     .fold
        cmp     dword [rbx+NA_KIND], N_INTLIT
        jne     .fold
        cvtsi2sd xmm0, qword [rbx+NA_A]
        movq    [rbx+NA_A], xmm0
        mov     dword [rbx+NA_KIND], N_FLOATLIT
        mov     dword [rbx+NA_TTYPE], TY_FLOAT
.fold:
        mov     [r12+NA_C], rbx
        jmp     .done
.unknown:
        lea     rcx, [rel t_unknown_type]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_TYPE_NAME
        call    err_node
        jmp     .done
.any:
        lea     rcx, [rel t_anytype]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
        jmp     .done
.struct_init:
        lea     rcx, [rel t_glob_struct]
        jmp     .unimpl
.not_lit:
        lea     rcx, [rel t_glob_lit]
.unimpl:
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
        jmp     .done
.mismatch:
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, [rbx+NA_TTYPE]
        call    tail_type
        mov     rcx, r12
        mov     edx, E_TYPE
        call    err_node
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; check_fn(rcx = fn node)
; ---------------------------------------------------------------------------
check_fn:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 160
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], rcx
        mov     [sm_curfn], rcx
        mov     qword [sm_nlocal], 0
        mov     qword [sm_nslot], 0
        mov     qword [sm_maxlocal], 0
        mov     dword [sm_loopdepth], 0
        mov     r12, [rcx+NA_B]
.param:
        test    r12, r12
        jz      .params_done
        mov     rax, [sm_nlocal]
        imul    rax, LOC_SIZE
        lea     rdi, [rel sm_locals]
        add     rdi, rax
        mov     [rbp-40], rdi
        mov     rax, [r12+NA_A]
        mov     edx, [rax+TK_LEN]
        mov     rcx, [rax+TK_PTR]
        mov     rdi, [rbp-40]
        mov     [rdi+L_NAME], rcx
        mov     [rdi+L_NLEN], rdx
        mov     eax, [r12+NA_TTYPE]
        mov     ecx, eax
        mov     eax, [r12+NA_TTYPE]
        mov     ecx, eax
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jz      .type_ok
        lea     rcx, [rel t_unknown_type]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_TYPE_NAME
        call    err_node
        mov     rdi, [rbp-40]
.type_ok:
        mov     ecx, [r12+NA_TTYPE]
        call    sm_is_agg
        test    eax, eax
        jz      .by_value_ok
        lea     rcx, [rel t_agg_param]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_AGGVAL
        call    err_node
.by_value_ok:
        mov     rdi, [rbp-40]
        mov     eax, [r12+NA_TTYPE]
        mov     [rdi+L_TYPE], eax
        mov     ecx, eax
        call    ty_size
        call    sm_slot_bytes
        mov     [rdi+L_SLOT], eax
        mov     [r12+NA_SLOT], eax
        mov     eax, [r12+NA_FLAGS]
        mov     [rdi+L_FLAGS], eax
        mov     [rdi+L_NODE], r12
        mov     dword [rdi+L_USED], 0
        inc     qword [sm_nlocal]
        call    sm_track_max
        mov     r12, [r12+NA_NEXT]
        jmp     .param
.params_done:
        ; --- return type: must exist, and must not be an aggregate
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_D]
        call    ty_kind
        cmp     eax, TY_NAMED
        jne     .ret_known
        lea     rcx, [rel t_unknown_type]
        call    tail_str
        mov     rcx, [rbp-32]
        mov     edx, E_TYPE_NAME
        call    err_node
.ret_known:
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_D]
        call    sm_is_agg
        test    eax, eax
        jz      .ret_type_ok
        lea     rcx, [rel t_agg_ret]
        call    tail_str
        mov     rcx, [rbp-32]
        mov     edx, E_AGGVAL
        call    err_node
.ret_type_ok:
        mov     rax, [rbp-32]
        mov     rcx, [rax+NA_C]
        test    rcx, rcx
        jz      .body_done
        call    check_block
.body_done:
        xor     r12, r12
        mov     r13, [sm_maxlocal]
.warn_loop:
        cmp     r12, r13
        jae     .warn_done
        imul    rax, r12, LOC_SIZE
        lea     rdi, [rel sm_locals]
        add     rdi, rax
        cmp     dword [rdi+L_USED], 0
        jne     .warn_next
        mov     rax, [rdi+L_FLAGS]
        test    eax, FL_PARAM
        jnz     .warn_next
        mov     rcx, [rdi+L_NAME]
        cmp     byte [rcx], '_'
        je      .warn_next
        lea     rcx, [rel t_unused]
        call    tail_str
        mov     rcx, [rdi+L_NODE]
        mov     edx, E_UNUSED
        call    warn_node
.warn_next:
        inc     r12
        jmp     .warn_loop
.warn_done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; check_block(rcx = block node)
; ---------------------------------------------------------------------------
check_block:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     r12, [sm_nlocal]
        mov     [rbp-32], r12
        mov     r12, [rcx+NA_A]
.stmt:
        test    r12, r12
        jz      .done
        mov     rcx, r12
        call    check_stmt
        mov     r12, [r12+NA_NEXT]
        jmp     .stmt
.done:
        mov     rax, [rbp-32]
        mov     [sm_nlocal], rax
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; check_stmt(rcx = node)
; ---------------------------------------------------------------------------
check_stmt:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        test    rcx, rcx
        jz      .done
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_BLOCK
        je      .block
        cmp     eax, N_VARDECL
        je      .vardecl
        cmp     eax, N_EXPRSTMT
        je      .expr
        cmp     eax, N_RETURN
        je      .ret
        cmp     eax, N_IF
        je      .if
        cmp     eax, N_WHILE
        je      .while
        cmp     eax, N_FOR
        je      .for
        cmp     eax, N_BREAK
        je      .st_break
        cmp     eax, N_CONTINUE
        je      .st_cont
        mov     ecx, eax
        call    dg_ice_node
.block:
        mov     rcx, [rbp-24]
        call    check_block
        jmp     .done
.vardecl:
        mov     rcx, [rbp-24]
        call    check_vardecl
        jmp     .done
.expr:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    check_expr
        jmp     .done
.ret:
        mov     rcx, [rbp-24]
        mov     r12, [rcx+NA_A]
        mov     rbx, [sm_curfn]
        mov     eax, [rbx+NA_D]
        mov     [rbp-32], eax
        test    r12, r12
        jz      .ret_void
        mov     rcx, r12
        call    check_expr
        mov     [rbp-40], eax
        cmp     dword [rbp-40], TY_ERROR
        je      .done
        cmp     dword [rbp-32], TY_VOID
        je      .ret_value_in_void
        mov     ecx, [rbp-32]
        mov     edx, [rbp-40]
        call    types_assignable
        test    eax, eax
        jz      .ret_mismatch
        cmp     dword [rbp-32], TY_FLOAT
        jne     .done
        cmp     dword [rbp-40], TY_INT
        jne     .done
        or      dword [r12+NA_FLAGS], FL_TOFLOAT
        jmp     .done
.ret_mismatch:
        lea     rcx, [rel t_ret]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_RETTYPE
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.ret_void:
        cmp     dword [rbp-32], TY_VOID
        je      .done
        lea     rcx, [rel t_ret]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_RETTYPE
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.ret_value_in_void:
        lea     rcx, [rel t_ret]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_RETTYPE
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.if:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    check_bool_expr
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_B]
        test    rcx, rcx
        jz      .if_else
        call    sm_check_body
.if_else:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_C]
        test    rcx, rcx
        jz      .done
        call    sm_check_body
        jmp     .done
.while:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    check_bool_expr
        inc     dword [sm_loopdepth]
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_B]
        call    sm_check_body
        dec     dword [sm_loopdepth]
        jmp     .done
.for:
        mov     r12, [sm_nlocal]
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        test    rcx, rcx
        jz      .for_cond
        cmp     dword [rcx+NA_KIND], N_VARDECL
        jne     .for_init_expr
        call    check_vardecl
        jmp     .for_cond
.for_init_expr:
        call    check_expr
.for_cond:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_B]
        test    rcx, rcx
        jz      .for_step
        call    check_bool_expr
.for_step:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_C]
        test    rcx, rcx
        jz      .for_body
        call    check_expr
.for_body:
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_D]
        test    rcx, rcx
        jz      .for_end
        inc     dword [sm_loopdepth]
        call    sm_check_body
        dec     dword [sm_loopdepth]
.for_end:
        mov     [sm_nlocal], r12
        jmp     .done
.st_break:
        cmp     dword [sm_loopdepth], 0
        jne     .done
        lea     rcx, [rel t_break_out]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_BREAK
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.st_cont:
        cmp     dword [sm_loopdepth], 0
        jne     .done
        lea     rcx, [rel t_break_out]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_BREAK
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_check_body(rcx = body of if / else / while / for)
;   A bare declaration there has no scope of its own: when the body does not
;   run, the variable stays visible but uninitialised.
; ---------------------------------------------------------------------------
sm_check_body:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        test    rcx, rcx
        jz      .done
        cmp     dword [rcx+NA_KIND], N_VARDECL
        jne     .check
        lea     rcx, [rel t_body_decl]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_SYNTAX
        call    err_node
.check:
        mov     rcx, [rbp-8]
        call    check_stmt
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; check_bool_expr(rcx = expr)
; ---------------------------------------------------------------------------
check_bool_expr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        call    check_expr
        mov     [rbp-16], eax
        cmp     eax, TY_ERROR
        je      .done
        cmp     eax, TY_BOOL
        je      .done
        lea     rcx, [rel t_cond]
        call    tail_str
        mov     rcx, [rbp-8]
        mov     edx, E_COND_TYPE
        call    err_node
        mov     rdi, [rbp-40]
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; check_vardecl(rcx = node)
; ---------------------------------------------------------------------------
check_vardecl:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     r12, rcx
        mov     rcx, r12
        call    node_name
        mov     rcx, rax
        call    sm_lookup_local
        test    rax, rax
        jz      .notdup
        lea     rcx, [rel t_redecl]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_REDECL
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.notdup:
        mov     ecx, [r12+NA_TTYPE]
        call    ty_too_big
        test    eax, eax
        jz      .size_fits
        lea     rcx, [rel t_type_big]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_LIMIT
        call    err_node
        mov     dword [r12+NA_TTYPE], TY_ERROR  ; no follow-on frame error
.size_fits:
        mov     eax, [r12+NA_TTYPE]
        cmp     eax, TY_ANY
        jne     .no_any
        lea     rcx, [rel t_anytype]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .done
.no_any:
        mov     rcx, [r12+NA_C]
        test    rcx, rcx
        jz      .register
        mov     ecx, [r12+NA_TTYPE]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .has_init
        lea     rcx, [rel t_arr_init]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
        jmp     .register
.has_init:
        mov     rcx, [r12+NA_C]
        call    check_expr
        mov     [rbp-32], eax
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, [rbp-32]
        call    types_assignable
        test    eax, eax
        jz      .bad_init
        mov     ecx, [rbp-32]
        call    sm_is_agg
        test    eax, eax
        jz      .register
        mov     rcx, [r12+NA_C]
        call    sm_require_place
        jmp     .register
.bad_init:
        mov     ecx, [r12+NA_TTYPE]
        mov     edx, [rbp-32]
        call    tail_type
        mov     rcx, [r12+NA_C]           ; report at the initialiser, not the name
        mov     edx, E_TYPE
        call    err_node
        mov     rdi, [rbp-40]
.register:
        mov     rax, [sm_nlocal]
        cmp     rax, 500
        jae     .done
        imul    rax, LOC_SIZE
        lea     rdi, [rel sm_locals]
        add     rdi, rax
        mov     [rbp-40], rdi
        mov     rcx, r12
        call    node_name
        mov     rdi, [rbp-40]
        mov     [rdi+L_NAME], rax
        mov     [rdi+L_NLEN], rdx
        mov     eax, [r12+NA_TTYPE]
        mov     ecx, eax
        xor     r8d, r8d
        call    ty_has_unknown
        test    eax, eax
        jz      .type_ok
        lea     rcx, [rel t_unknown_type]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_TYPE_NAME
        call    err_node
        mov     rdi, [rbp-40]
.type_ok:
        mov     eax, [r12+NA_TTYPE]
        mov     [rdi+L_TYPE], eax
        mov     ecx, eax
        call    ty_size
        call    sm_slot_bytes
        mov     [rdi+L_SLOT], eax
        mov     eax, [r12+NA_FLAGS]
        mov     [rdi+L_FLAGS], eax
        mov     [rdi+L_NODE], r12
        mov     dword [rdi+L_USED], 0
        mov     eax, [rdi+L_SLOT]
        mov     [r12+NA_SLOT], eax
        cmp     dword [sm_nslot], FRAME_LOCAL_MAX
        jbe     .frame_ok
        lea     rcx, [rel t_frame]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_FRAME
        call    err_node
        mov     rdi, [rbp-40]
.frame_ok:
        inc     qword [sm_nlocal]
        call    sm_track_max
.done:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; types_assignable(ecx = target, edx = source) -> eax 1/0
; ---------------------------------------------------------------------------
types_assignable:
        cmp     ecx, edx
        je      .yes
        cmp     ecx, TY_ERROR
        je      .yes
        cmp     edx, TY_ERROR
        je      .yes
        cmp     ecx, TY_FLOAT
        jne     .maybe_agg
        cmp     edx, TY_INT
        jne     .no
        jmp     .yes
.maybe_agg:
        ; two struct types are compatible when they describe the same struct,
        ; even though each mention of the name has its own type index
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .no_f
        mov     ecx, [rbp-16]
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .no_f
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     [rbp-24], eax
        mov     ecx, [rbp-16]
        call    ty_sid
        cmp     eax, [rbp-24]
        jne     .no_f
        mov     eax, 1
        leave
        ret
.no_f:
        xor     eax, eax
        leave
        ret
.yes:
        mov     eax, 1
        ret
.no:
        xor     eax, eax
        ret

; ---------------------------------------------------------------------------
; numeric_result(ecx = left, edx = right) -> eax (0 = not numeric)
; ---------------------------------------------------------------------------
numeric_result:
        cmp     ecx, TY_INT
        je      .l_int
        cmp     ecx, TY_FLOAT
        jne     .bad
        cmp     edx, TY_INT
        je      .f
        cmp     edx, TY_FLOAT
        jne     .bad
.f:
        mov     eax, TY_FLOAT
        ret
.l_int:
        cmp     edx, TY_INT
        je      .i
        cmp     edx, TY_FLOAT
        je      .f
        jmp     .bad
.i:
        mov     eax, TY_INT
        ret
.bad:
        xor     eax, eax
        ret

; ---------------------------------------------------------------------------
; check_expr(rcx = node) -> eax = type
; ---------------------------------------------------------------------------
check_expr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 160
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], rcx
        test    rcx, rcx
        jz      .no_node
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_INTLIT
        je      .lit_int
        cmp     eax, N_FLOATLIT
        je      .lit_float
        cmp     eax, N_BOOLLIT
        je      .lit_bool
        cmp     eax, N_STRLIT
        je      .lit_string
        cmp     eax, N_CHARLIT
        je      .lit_char
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_MEMBER
        je      .member
        cmp     eax, N_INDEX
        je      .index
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
        mov     ecx, eax
        call    dg_ice_node
.no_node:
        xor     ecx, ecx
        call    dg_ice_node
.lit_int:
        mov     eax, TY_INT
        jmp     .store_self
.lit_float:
        mov     eax, TY_FLOAT
        jmp     .store_self
.lit_bool:
        mov     eax, TY_BOOL
        jmp     .store_self
.lit_string:
        mov     eax, TY_STRING
        jmp     .store_self
.lit_char:
        mov     eax, TY_CHAR
.store_self:
        mov     rcx, [rbp-32]
        mov     [rcx+NA_TTYPE], eax
        jmp     .fin
.err:
        mov     eax, TY_ERROR
        jmp     .fin
.ident:
        mov     r12, [rbp-32]
        mov     rcx, r12
        call    node_name
        mov     [rbp-40], rax
        mov     [rbp-48], rdx
        mov     rcx, [rbp-40]
        call    sm_lookup_local
        test    rax, rax
        jz      .id_global
        mov     ecx, [rax+L_TYPE]
        mov     [r12+NA_TTYPE], ecx
        mov     ecx, [rax+L_SLOT]
        mov     [r12+NA_SLOT], ecx
        mov     ecx, [rax+L_FLAGS]
        and     ecx, FL_CONST
        or      [r12+NA_FLAGS], ecx
        mov     dword [rax+L_USED], 1
        mov     eax, [r12+NA_TTYPE]
        jmp     .fin
.id_global:
        mov     rcx, [rbp-40]
        mov     rdx, [rbp-48]
        call    sm_lookup_global
        test    rax, rax
        jz      .id_unknown
        mov     ecx, [rax+G_TYPE]
        mov     [r12+NA_TTYPE], ecx
        mov     ecx, [rax+G_FLAGS]
        and     ecx, FL_CONST
        or      ecx, FL_GLOBAL
        or      [r12+NA_FLAGS], ecx
        mov     dword [rax+G_USED], 1
        mov     eax, [r12+NA_TTYPE]
        jmp     .fin
.id_unknown:
        lea     rcx, [rel t_undef]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNDEF_VAR
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .fin
.member:
        mov     rcx, [rbp-32]
        call    sm_member
        jmp     .fin
.index:
        mov     rcx, [rbp-32]
        call    sm_index
        jmp     .fin
.binop:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    check_expr
        mov     [rbp-40], eax
        mov     rcx, [r12+NA_B]
        call    check_expr
        mov     [rbp-48], eax
        mov     eax, [r12+NA_OP]
        mov     [rbp-56], eax
        cmp     dword [rbp-40], TY_ERROR
        je      .bin_err
        cmp     dword [rbp-48], TY_ERROR
        je      .bin_err
        mov     eax, [rbp-56]
        cmp     eax, TT_PLUS
        je      .arith
        cmp     eax, TT_MINUS
        je      .arith
        cmp     eax, TT_STAR
        je      .arith
        cmp     eax, TT_SLASH
        je      .arith
        cmp     eax, TT_PERCENT
        je      .arith
        cmp     eax, TT_AMP
        je      .bitwise
        cmp     eax, TT_PIPE
        je      .bitwise
        cmp     eax, TT_CARET
        je      .bitwise
        cmp     eax, TT_SHL
        je      .bitwise
        cmp     eax, TT_SHR
        je      .bitwise
        cmp     eax, TT_ANDAND
        je      .logical
        cmp     eax, TT_OROR
        je      .logical
        cmp     eax, TT_EQ
        je      .compare
        cmp     eax, TT_NE
        je      .compare
        cmp     eax, TT_SEQ
        je      .compare
        cmp     eax, TT_SNE
        je      .compare
        cmp     eax, TT_GT
        je      .compare
        cmp     eax, TT_LT
        je      .compare
        cmp     eax, TT_GE
        je      .compare
        cmp     eax, TT_LE
        je      .compare
        mov     ecx, N_BINOP               ; an operator with no typing rule
        call    dg_ice_node
.arith:
        cmp     dword [rbp-56], TT_PERCENT
        jne     .arith_ok
        cmp     dword [rbp-40], TY_INT
        jne     .bin_bad_types
        cmp     dword [rbp-48], TY_INT
        jne     .bin_bad_types
        mov     eax, TY_INT
        jmp     .bin_store
.arith_ok:
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    numeric_result
        cmp     eax, 0
        je      .bin_bad_types
        jmp     .bin_store
.bitwise:
        cmp     dword [rbp-40], TY_INT
        jne     .bin_bad_types
        cmp     dword [rbp-48], TY_INT
        jne     .bin_bad_types
        mov     eax, TY_INT
        jmp     .bin_store
.logical:
        cmp     dword [rbp-40], TY_BOOL
        jne     .bin_bad_types
        cmp     dword [rbp-48], TY_BOOL
        jne     .bin_bad_types
        mov     eax, TY_BOOL
        jmp     .bin_store
.compare:
        cmp     dword [rbp-40], TY_STRING
        jne     .cmp_numeric
        cmp     dword [rbp-48], TY_STRING
        jne     .bin_bad_types
        mov     eax, [rbp-56]
        cmp     eax, TT_EQ
        je      .cmp_ok
        cmp     eax, TT_NE
        je      .cmp_ok
        cmp     eax, TT_SEQ
        je      .cmp_ok
        cmp     eax, TT_SNE
        je      .cmp_ok
        jmp     .bin_bad_types
.cmp_numeric:
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    numeric_result
        cmp     eax, 0
        je      .bin_bad_types
.cmp_ok:
        mov     eax, TY_BOOL
        jmp     .bin_store
.bin_store:
        mov     [rbp-64], eax
        mov     rcx, [rbp-32]
        mov     edx, [rbp-64]
        mov     [rcx+NA_TTYPE], edx
        mov     eax, edx
        jmp     .fin
.bin_bad_types:
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    tail_type
        mov     rcx, [rbp-32]
        mov     edx, E_TYPE
        call    err_node
        mov     rdi, [rbp-40]
.bin_err:
        mov     eax, TY_ERROR
        jmp     .fin
.unop:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    check_expr
        mov     [rbp-40], eax
        cmp     eax, TY_ERROR
        je      .bin_err
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_BANG
        jne     .un_not
        cmp     dword [rbp-40], TY_BOOL
        jne     .un_bad
        mov     eax, TY_BOOL
        jmp     .un_store
.un_not:
        cmp     eax, TT_TILDE
        jne     .un_minus
        cmp     dword [rbp-40], TY_INT
        jne     .un_bad
        mov     eax, TY_INT
        jmp     .un_store
.un_minus:
        mov     eax, [rbp-40]
        cmp     eax, TY_INT
        je      .un_store
        cmp     eax, TY_FLOAT
        je      .un_store
        jmp     .un_bad
.un_bad:
        mov     ecx, [rbp-40]
        mov     edx, [rbp-40]
        call    tail_type
        mov     rcx, r12
        mov     edx, E_TYPE
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .fin
.un_store:
        mov     ecx, eax
        mov     [r12+NA_TTYPE], ecx
        jmp     .fin
.assign:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    check_lvalue
        mov     [rbp-40], eax
        mov     rcx, [r12+NA_A]
        call    sm_check_writable
        mov     rcx, [r12+NA_B]
        call    check_expr
        mov     [rbp-48], eax
        cmp     dword [rbp-40], TY_ERROR
        je      .as_err
        cmp     dword [rbp-48], TY_ERROR
        je      .as_err
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    types_assignable
        test    eax, eax
        jnz     .as_typed
        mov     ecx, [rbp-40]
        mov     edx, [rbp-48]
        call    tail_type
        mov     rcx, [r12+NA_B]           ; underline the offending value
        mov     edx, E_TYPE
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .as_err
.as_typed:
        mov     ecx, [rbp-40]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .as_not_array
        lea     rcx, [rel t_arr_assign]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_AGGOP
        call    err_node
        jmp     .as_err
.as_not_array:
        ; compound operators exist for Int (all) and Float (+= -= *= /=)
        mov     eax, [r12+NA_OP]
        cmp     eax, TT_ASSIGN
        je      .as_ok
        cmp     dword [rbp-40], TY_INT
        je      .as_ok
        cmp     dword [rbp-40], TY_FLOAT
        jne     .as_bad_op
        cmp     eax, TT_PLUSEQ
        je      .as_ok
        cmp     eax, TT_MINUSEQ
        je      .as_ok
        cmp     eax, TT_STAREQ
        je      .as_ok
        cmp     eax, TT_SLASHEQ
        je      .as_ok
.as_bad_op:
        lea     rcx, [rel t_op_type]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_TYPE
        call    err_node
        jmp     .as_err
.as_ok:
        mov     ecx, [rbp-48]
        call    sm_is_agg
        test    eax, eax
        jz      .as_done
        mov     rcx, [r12+NA_B]
        call    sm_require_place
.as_done:
        mov     ecx, [rbp-40]
        mov     [r12+NA_TTYPE], ecx
        mov     eax, ecx
        jmp     .fin
.as_err:
        mov     eax, TY_ERROR
        jmp     .fin
.incdec:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        call    check_lvalue
        mov     [rbp-40], eax
        mov     rcx, [r12+NA_A]
        call    sm_check_writable
        mov     eax, [rbp-40]
        cmp     eax, TY_ERROR              ; already reported
        je      .bin_err
        cmp     eax, TY_INT
        je      .inc_ok
        cmp     eax, TY_FLOAT
        jne     .inc_bad
.inc_ok:
        mov     ecx, eax
        mov     [r12+NA_TTYPE], ecx
        jmp     .fin
.inc_bad:
        mov     ecx, eax
        mov     edx, eax
        call    tail_type
        mov     rcx, r12
        mov     edx, E_TYPE
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .fin
.call:
        mov     r12, [rbp-32]
        mov     rcx, [r12+NA_A]
        cmp     dword [rcx+NA_KIND], N_MEMBER
        je      .call_member
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .call_bad
        mov     rcx, [rcx+NA_A]           ; token
        mov     edx, [rcx+TK_LEN]
        mov     r8, [rcx+TK_PTR]
        mov     rcx, r8
        call    sm_lookup_fn
        test    rax, rax
        jz      .call_undef
        mov     [r12+NA_E], rax
        mov     ecx, [rax+F_RET]
        mov     [r12+NA_TTYPE], ecx
        mov     rbx, [r12+NA_B]
        xor     r13d, r13d
.argc:
        test    rbx, rbx
        jz      .argc_done
        mov     rcx, rbx
        call    check_expr
        mov     [rbp-40], eax
        mov     rdx, [r12+NA_E]
        cmp     r13d, [rdx+F_NPARAM]
        jae     .argc_next
        ; F_PTYPES only holds the four parameters the backend supports; a
        ; declaration with more was already rejected with E0200, so never read
        ; past the recorded slots (that read used to land in the next record).
        cmp     r13d, 4
        jae     .argc_next
        mov     ecx, [rdx+F_PTYPES+r13*4]
        mov     edx, [rbp-40]
        call    types_assignable
        test    eax, eax
        jz      .argc_bad
        cmp     dword [rbp-40], TY_INT
        jne     .argc_next
        mov     rdx, [r12+NA_E]
        cmp     dword [rdx+F_PTYPES+r13*4], TY_FLOAT
        jne     .argc_next
        or      dword [rbx+NA_FLAGS], FL_TOFLOAT
        jmp     .argc_next
.argc_bad:
        mov     rdx, [r12+NA_E]
        mov     ecx, [rdx+F_PTYPES+r13*4]
        mov     edx, [rbp-40]
        call    tail_type
        mov     rcx, rbx
        mov     edx, E_TYPE
        call    err_node
        mov     rdi, [rbp-40]
.argc_next:
        inc     r13d
        mov     rbx, [rbx+NA_NEXT]
        jmp     .argc
.argc_done:
        mov     rdx, [r12+NA_E]
        cmp     r13d, [rdx+F_NPARAM]
        je      .call_ok
        lea     rcx, [rel t_argcount]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_ARGS
        call    err_node
        mov     rdi, [rbp-40]
.call_ok:
        mov     eax, [r12+NA_TTYPE]
        jmp     .fin
.call_undef:
        lea     rcx, [rel t_undef]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNDEF_FN
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .fin
.call_bad:
        lea     rcx, [rel t_not_callable]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNDEF_FN
        call    err_node
        mov     eax, TY_ERROR
        jmp     .fin
.call_member:
        ; io.print / io.println / io.eprint / io.eprintln
        mov     rcx, [r12+NA_A]
        mov     rax, [rcx+NA_B]
        mov     ecx, [rax+TK_LEN]
        mov     rdx, [rax+TK_PTR]
        mov     [rbp-40], rdx
        mov     [rbp-48], rcx
        mov     rax, [r12+NA_A]
        mov     rax, [rax+NA_A]           ; base ident node
        cmp     dword [rax+NA_KIND], N_IDENT
        jne     .call_bad
        mov     rax, [rax+NA_A]           ; base token
        cmp     dword [rax+TK_LEN], 2
        jne     .call_ns_bad
        mov     rdx, [rax+TK_PTR]
        cmp     byte [rdx], 'i'
        jne     .call_ns_bad
        cmp     byte [rdx+1], 'o'
        jne     .call_ns_bad
        mov     rcx, [rbp-40]
        mov     rdx, [rbp-48]
        cmp     rdx, 5
        je      .try_print
        cmp     rdx, 7
        je      .try_println
        cmp     rdx, 6
        je      .try_eprint
        cmp     rdx, 8
        je      .try_eprintln
        jmp     .call_ns_bad
.try_print:
        mov     rcx, [rbp-40]
        lea     rdx, [rel nm_print]
        mov     r8d, 5
        call    mem_eq
        test    eax, eax
        jz      .call_ns_bad
        mov     dword [r12+NA_OP], 1
        jmp     .builtin_args
.try_println:
        mov     rcx, [rbp-40]
        lea     rdx, [rel nm_println]
        mov     r8d, 7
        call    mem_eq
        test    eax, eax
        jz      .call_ns_bad
        mov     dword [r12+NA_OP], 2
        jmp     .builtin_args
.try_eprint:
        mov     rcx, [rbp-40]
        lea     rdx, [rel nm_eprint]
        mov     r8d, 6
        call    mem_eq
        test    eax, eax
        jz      .call_ns_bad
        mov     dword [r12+NA_OP], 3
        jmp     .builtin_args
.try_eprintln:
        mov     rcx, [rbp-40]
        lea     rdx, [rel nm_eprintln]
        mov     r8d, 8
        call    mem_eq
        test    eax, eax
        jz      .call_ns_bad
        mov     dword [r12+NA_OP], 4
.builtin_args:
        mov     rbx, [r12+NA_B]
        test    rbx, rbx
        jz      .bi_done
        mov     rcx, rbx
        call    check_expr
        mov     [rbp-40], eax
        cmp     eax, TY_VOID
        je      .bi_unprintable
        mov     ecx, eax
        call    sm_is_agg
        test    eax, eax
        jz      .bi_printable
.bi_unprintable:
        lea     rcx, [rel t_agg_print]
        call    tail_str
        mov     rcx, rbx
        mov     edx, E_AGGOP
        call    err_node
.bi_printable:
        mov     rbx, [rbx+NA_NEXT]
        cmp     rbx, 0
        je      .bi_done
        ; only one argument supported for the printers in this build
        mov     rcx, rbx
        call    check_expr
        lea     rcx, [rel t_argcount]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_ARGS
        call    err_node
        mov     rdi, [rbp-40]
.bi_done:
        mov     dword [r12+NA_TTYPE], TY_VOID
        mov     eax, TY_VOID
        jmp     .fin
.call_ns_bad:
        lea     rcx, [rel t_undef]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNDEF_FN
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .fin

.fin:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; check_lvalue(rcx = node) -> eax = type
; ---------------------------------------------------------------------------
; ---------------------------------------------------------------------------
; sm_member(rcx = N_MEMBER node) -> eax = field type
;   Annotates the node with NA_TTYPE (field type) and NA_SLOT (byte offset).
; ---------------------------------------------------------------------------
sm_member:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        mov     rcx, [rcx+NA_A]
        call    check_expr
        mov     [rbp-32], eax
        cmp     eax, TY_ERROR
        je      .err
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .not_struct
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_A]
        call    sm_require_place
        mov     ecx, [rbp-32]
        call    ty_sid
        mov     [rbp-36], eax
        mov     rcx, [rbp-24]
        mov     rcx, [rcx+NA_B]
        mov     rdx, [rcx+TK_PTR]
        mov     r8d, [rcx+TK_LEN]
        mov     ecx, [rbp-36]
        call    sm_field_lookup
        test    rax, rax
        jz      .no_field
        mov     r12, rax
        mov     rcx, [rbp-24]
        mov     edx, [r12+16]
        mov     [rcx+NA_TTYPE], edx
        mov     edx, [r12+24]
        mov     [rcx+NA_SLOT], edx
        mov     eax, [rcx+NA_TTYPE]
        jmp     .out
.not_struct:
        lea     rcx, [rel t_not_struct]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_NOTAGG
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .out
.no_field:
        lea     rcx, [rel t_no_field]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_NOFIELD
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
        jmp     .out
.err:
        mov     eax, TY_ERROR
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

; ---------------------------------------------------------------------------
; sm_index(rcx = N_INDEX node) -> eax = element type
;   Annotates NA_TTYPE (element type); the backend reads length and stride
;   from the base node's array type.
; ---------------------------------------------------------------------------
sm_index:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     r12, rcx
        mov     rcx, [r12+NA_A]
        call    check_expr
        mov     [rbp-24], eax                 ; base type
        mov     rcx, [r12+NA_B]
        call    check_expr
        mov     [rbp-28], eax                 ; index type
        cmp     dword [rbp-24], TY_ERROR
        je      .err
        mov     ecx, [rbp-24]
        call    ty_kind
        cmp     eax, TY_ARRAY
        jne     .not_array
        mov     rcx, [r12+NA_A]
        call    sm_require_place
        cmp     dword [rbp-28], TY_ERROR
        je      .err
        cmp     dword [rbp-28], TY_INT
        jne     .bad_index
        ; a literal index is checked now; anything else at run time
        mov     rbx, [r12+NA_B]
        xor     eax, eax
        cmp     dword [rbx+NA_KIND], N_INTLIT
        je      .literal
        cmp     dword [rbx+NA_KIND], N_UNOP
        jne     .ok
        cmp     dword [rbx+NA_OP], TT_MINUS
        jne     .ok
        mov     rbx, [rbx+NA_A]
        cmp     dword [rbx+NA_KIND], N_INTLIT
        jne     .ok
        cmp     qword [rbx+NA_A], 0
        jne     .out_of_range
        jmp     .ok
.literal:
        mov     ecx, [rbp-24]
        call    ty_len
        cmp     [rbx+NA_A], rax               ; unsigned: negative is huge
        jae     .out_of_range
.ok:
        mov     ecx, [rbp-24]
        call    ty_elem
        mov     [r12+NA_TTYPE], eax
        jmp     .out
.not_array:
        lea     rcx, [rel t_not_array]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_NOTAGG
        call    err_node
        jmp     .err
.bad_index:
        lea     rcx, [rel t_index_type]
        call    tail_str
        mov     rcx, [r12+NA_B]
        mov     edx, E_INDEX
        call    err_node
        jmp     .err
.out_of_range:
        lea     rcx, [rel t_index_range]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_INDEX
        call    err_node
.err:
        mov     eax, TY_ERROR
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

check_lvalue:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], rcx
        test    rcx, rcx
        jz      .bad
        cmp     dword [rcx+NA_KIND], N_MEMBER
        je      .member
        cmp     dword [rcx+NA_KIND], N_INDEX
        je      .index
        cmp     dword [rcx+NA_KIND], N_IDENT
        jne     .not_ident
        mov     r12, rcx
        mov     rcx, r12
        call    node_name
        mov     [rbp-32], rax
        mov     [rbp-40], rdx
        mov     rcx, rax
        call    sm_lookup_local
        test    rax, rax
        jz      .glob
        mov     ecx, [rax+L_TYPE]
        mov     [r12+NA_TTYPE], ecx
        mov     ecx, [rax+L_SLOT]
        mov     [r12+NA_SLOT], ecx
        mov     ecx, [rax+L_FLAGS]
        and     ecx, FL_CONST
        or      [r12+NA_FLAGS], ecx
        mov     dword [rax+L_USED], 1
        mov     eax, [r12+NA_TTYPE]
        jmp     .out
.glob:
        mov     rcx, [rbp-32]
        mov     rdx, [rbp-40]
        call    sm_lookup_global
        test    rax, rax
        jz      .bad
        mov     ecx, [rax+G_TYPE]
        mov     [r12+NA_TTYPE], ecx
        mov     ecx, [rax+G_FLAGS]
        and     ecx, FL_CONST
        or      [r12+NA_FLAGS], ecx
        or      dword [r12+NA_FLAGS], FL_GLOBAL
        mov     dword [rax+G_USED], 1
        mov     eax, [r12+NA_TTYPE]
        jmp     .out
.member:
        mov     rcx, [rbp-24]
        call    sm_member
        jmp     .out
.index:
        mov     rcx, [rbp-24]
        call    sm_index
        jmp     .out
.not_ident:
        ; `++1`, `f()++`: a real expression that has no address
        mov     eax, [rcx+NA_KIND]
        cmp     eax, N_BINOP
        je      .not_place
        cmp     eax, N_UNOP
        je      .not_place
        cmp     eax, N_INTLIT
        je      .not_place
        cmp     eax, N_FLOATLIT
        je      .not_place
        cmp     eax, N_STRLIT
        je      .not_place
        cmp     eax, N_BOOLLIT
        je      .not_place
        cmp     eax, N_CHARLIT
        je      .not_place
        cmp     eax, N_CALL
        je      .not_place
        cmp     eax, N_ASSIGN
        je      .not_place
        cmp     eax, N_INCDEC
        je      .not_place
        mov     ecx, eax
        call    dg_ice_node
.not_place:
        lea     rcx, [rel t_not_lvalue]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_SYNTAX
        call    err_node
        mov     eax, TY_ERROR
        jmp     .out
.bad:
        lea     rcx, [rel t_undef]
        call    tail_str
        mov     rcx, [rbp-24]
        mov     edx, E_UNDEF_VAR
        call    err_node
        mov     rdi, [rbp-40]
        mov     eax, TY_ERROR
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        leave
        ret

section .rdata
nm_print: db "print", 0
nm_println: db "println", 0
nm_eprint: db "eprint", 0
nm_eprintln: db "eprintln", 0

section .rdata

section .rdata



section .text
